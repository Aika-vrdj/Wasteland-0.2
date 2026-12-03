-- Rebel Wasteland launch prep: inventory integrity, discord backfill, last_sign_in, sell-all-extras.
-- Target: TEST Supabase project first. Idempotent (safe to re-run).
--
-- !! NOTE: this migration REPLACES a LIVE function used by the current site: public.perform_gacha_roll().
-- !! Behaviour is otherwise IDENTICAL to the version in test_setup.sql (same signature, json return
-- !! shape, odds, XP/level curve, 10 RP cost, trusted_write, grants). The ONLY logic change is the
-- !! inventory write: read-then-update/insert became INSERT ... ON CONFLICT DO UPDATE (race-free).
-- !! Two non-behavioural additions: "set search_path = public, pg_temp" (hardening) and the now-unused
-- !! variable existing_qty was removed.
--
-- Contents
--   1. wasteland_merge_duplicate_inventory()  merge duplicate (player_id, collectible_id) rows, then run it
--   2. unique constraint player_inventory_player_collectible_key
--   3. perform_gacha_roll()                   ON CONFLICT inventory write
--   4. review notes for sell_collectible / sell_all_duplicates / wasteland_hand_over_daily_request (no change)
--   5. wasteland_backfill_discord_identities() + run it
--   6. wasteland_touch_last_sign_in() + backfill from auth.users
--   7. wasteland_rarity_sell_rp() + wasteland_sell_all_extras()
--
-- Error codes returned in {success:false, error:'...'}:
--   not_authenticated, player_not_found, nothing_to_sell   (new functions)
--
-- Site call for last_sign_in (supabase-js, once after the session is known, ignore the result):
--   supabase.rpc('wasteland_touch_last_sign_in')
-- Site call for the new sell button:
--   const { data } = await supabase.rpc('wasteland_sell_all_extras')
--   -> { success, units_sold, rp_gained, new_rebel_points, items_affected }
--
-- Locking / failure mode: the migration takes an EXCLUSIVE lock on player_inventory (reads continue, writes
-- such as gacha rolls and sells wait) with lock_timeout 5s and statement_timeout 60s. If the lock cannot be
-- had within 5s the migration fails fast and rolls back completely (nothing half-applied) instead of stalling
-- the live site; just run it again. Because writers are blocked, no duplicate can slip in between the merge
-- and the constraint.
--
-- Not verifiable from the export: the body of trigger function don_guard_member_flags() (it is commented out in
-- test_setup.sql). If it references an unqualified object from the extensions schema, its search_path must
-- include extensions. The backfill and last_sign_in updates on players fire that trigger.

begin;

set local lock_timeout = '5s';
set local statement_timeout = '60s';
-- EXCLUSIVE: concurrent SELECTs keep working; INSERT/UPDATE/DELETE (and row locks) wait. Fails after 5s, not forever.
lock table public.player_inventory in exclusive mode;

-- ---------------------------------------------------------------------------
-- 1. Merge duplicate inventory rows
-- ---------------------------------------------------------------------------
-- Keeper per (player_id, collectible_id): earliest created_at, then earliest acquired_at, then lowest id.
-- Keeper quantity = SUM of all rows; keeper gets the earliest acquired_at / created_at of the group.
-- Other rows are deleted. Total units across the table must be unchanged (asserted).
create or replace function public.wasteland_merge_duplicate_inventory()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_pairs         int;
  v_removed       int;
  v_units_before  bigint;
  v_units_after   bigint;
begin
  -- lock order: players first (same as gacha / exchange), then the inventory rows
  perform 1
  from public.players p
  where p.id in (
    select player_id from public.player_inventory
    group by player_id, collectible_id
    having count(*) > 1
  )
  order by p.id
  for update;

  perform 1
  from public.player_inventory pi
  where exists (
    select 1 from public.player_inventory x
    where x.player_id = pi.player_id
      and x.collectible_id = pi.collectible_id
      and x.id <> pi.id
  )
  order by pi.id
  for update;

  select coalesce(sum(quantity), 0) into v_units_before from public.player_inventory;

  with grp as (
    select player_id,
           collectible_id,
           (array_agg(id order by created_at asc nulls last, acquired_at asc nulls last, id asc))[1] as keep_id,
           sum(quantity)::int  as total_qty,
           min(acquired_at)    as first_acquired,
           min(created_at)     as first_created
    from public.player_inventory
    group by player_id, collectible_id
    having count(*) > 1
  ), upd as (
    update public.player_inventory pi
       set quantity    = g.total_qty,
           acquired_at = coalesce(g.first_acquired, pi.acquired_at),
           created_at  = coalesce(g.first_created,  pi.created_at)
      from grp g
     where pi.id = g.keep_id
    returning 1
  ), del as (
    delete from public.player_inventory pi
     using grp g
     where pi.player_id = g.player_id
       and pi.collectible_id = g.collectible_id
       and pi.id <> g.keep_id
    returning 1
  )
  -- (upd and del are data-modifying CTEs: they always run to completion even though only del is counted)
  select (select count(*) from grp), (select count(*) from del)
    into v_pairs, v_removed;

  select coalesce(sum(quantity), 0) into v_units_after from public.player_inventory;

  if v_units_after <> v_units_before then
    raise exception 'wasteland_merge_duplicate_inventory would change total units (% -> %)', v_units_before, v_units_after;
  end if;

  return jsonb_build_object('success', true, 'pairs_merged', v_pairs, 'rows_removed', v_removed,
                            'total_units', v_units_after);
end;
$$;
revoke all on function public.wasteland_merge_duplicate_inventory() from public, anon, authenticated;

do $$
declare r jsonb;
begin
  r := public.wasteland_merge_duplicate_inventory();
  raise notice 'inventory merge: % duplicate pairs merged, % extra rows removed, % total units (unchanged)',
    r->>'pairs_merged', r->>'rows_removed', r->>'total_units';
end $$;

-- ---------------------------------------------------------------------------
-- 2. Unique (player_id, collectible_id)
-- ---------------------------------------------------------------------------
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.player_inventory'::regclass
      and conname = 'player_inventory_player_collectible_key'
  ) then
    alter table public.player_inventory
      add constraint player_inventory_player_collectible_key unique (player_id, collectible_id);
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 3. perform_gacha_roll: race-free inventory write (everything else unchanged)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.perform_gacha_roll()
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path = public, pg_temp
AS $function$
DECLARE
  p_id uuid := auth.uid();
  roll_cost CONSTANT integer := 10;
  current_rp integer;
  current_xp integer;
  current_level integer;
  rand double precision;
  chosen_rarity collectible_rarity;
  chosen_item collectibles%ROWTYPE;
  xp_gained integer;
  new_xp integer;
  new_level integer;
  xp_needed integer;
BEGIN
  IF p_id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Not authenticated');
  END IF;

  SELECT rebel_points, xp, level
  INTO current_rp, current_xp, current_level
  FROM players
  WHERE id = p_id
  FOR UPDATE;

  IF current_rp IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'Player not found');
  END IF;

  IF current_rp < roll_cost THEN
    RETURN json_build_object('success', false, 'error', 'Not enough Rebel Points');
  END IF;

  rand := random();
  IF rand < 0.03 THEN
    chosen_rarity := 'legendary';
  ELSIF rand < 0.10 THEN
    chosen_rarity := 'rare';
  ELSIF rand < 0.25 THEN
    chosen_rarity := 'uncommon';
  ELSE
    chosen_rarity := 'common';
  END IF;

  SELECT * INTO chosen_item
  FROM collectibles
  WHERE rarity = chosen_rarity AND is_active = true
  ORDER BY random()
  LIMIT 1;

  IF chosen_item.id IS NULL THEN
    RETURN json_build_object('success', false, 'error', 'No collectibles available for that rarity right now');
  END IF;

  xp_gained := CASE chosen_rarity
    WHEN 'legendary' THEN 20
    WHEN 'rare' THEN 10
    WHEN 'uncommon' THEN 5
    ELSE 1
  END;

  new_xp := current_xp + xp_gained;
  new_level := current_level;
  LOOP
    xp_needed := new_level * 100;
    EXIT WHEN new_xp < xp_needed;
    new_xp := new_xp - xp_needed;
    new_level := new_level + 1;
  END LOOP;

  PERFORM set_config('rebel.trusted_write', 'on', true);

  UPDATE players
  SET rebel_points = current_rp - roll_cost,
      xp = new_xp,
      level = new_level
  WHERE id = p_id;

  -- CHANGED (only change): atomic upsert instead of read-then-update/insert
  INSERT INTO player_inventory (player_id, collectible_id, quantity)
  VALUES (p_id, chosen_item.id, 1)
  ON CONFLICT (player_id, collectible_id)
  DO UPDATE SET quantity = player_inventory.quantity + 1;

  RETURN json_build_object(
    'success', true,
    'item', json_build_object(
      'id', chosen_item.id,
      'name', chosen_item.name,
      'description', chosen_item.description,
      'image_url', chosen_item.image_url,
      'rarity', chosen_item.rarity,
      'type', chosen_item.type
    ),
    'xp_gained', xp_gained,
    'new_rebel_points', current_rp - roll_cost,
    'new_level', new_level,
    'new_xp', new_xp
  );
END;
$function$
;
-- grants exactly as in the current setup (authenticated + public, as exported)
revoke all on function public.perform_gacha_roll() from public, anon, authenticated;
grant execute on function public.perform_gacha_roll() to authenticated;
grant execute on function public.perform_gacha_roll() to public;

-- ---------------------------------------------------------------------------
-- 4. Review notes (no code change)
-- ---------------------------------------------------------------------------
-- sell_collectible / sell_all_duplicates: both do "SELECT * INTO inv_record ... WHERE player_id AND
--   collectible_id FOR UPDATE" and then act on that one row by id. Before the constraint that only saw one
--   of several duplicate rows (the bug). With the unique constraint there is exactly one row, so they are
--   correct as they are; nothing in them conflicts with the constraint (they only UPDATE quantity or
--   DELETE by id). Left untouched.
--   Known, pre-existing, not changed: they lock the inventory row BEFORE the players row, while gacha /
--   exchange lock players first. A sell racing a roll for the SAME player can deadlock; Postgres aborts one
--   statement with 40P01 and the client can retry. The new wasteland_sell_all_extras locks players first.
-- wasteland_hand_over_daily_request: reads "order by quantity desc limit 1 for update" on the single
--   (player, item) row; with the constraint that is the only row, so the logic is correct. Left untouched.

-- ---------------------------------------------------------------------------
-- 5. Discord backfill
-- ---------------------------------------------------------------------------
-- Same source fields as sync_discord_identity(): latest auth.identities row with provider = 'discord',
--   id       = coalesce(identity_data->>'provider_id', identity_data->>'sub')
--   username = coalesce(identity_data->>'global_name', 'full_name', 'name', 'preferred_username')
-- Only players whose discord_id is null are touched. If the discord id is already used by another player
-- (unique index players_discord_id_key) the player is skipped and counted.
create or replace function public.wasteland_backfill_discord_identities()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  r            record;
  v_candidates int := 0;
  v_done       int := 0;
  v_skipped    int := 0;
begin
  perform set_config('rebel.trusted_write', 'on', true);

  for r in
    select p.id as player_id, i.discord_id, i.discord_username
    from public.players p
    cross join lateral (
      select
        coalesce(ai.identity_data->>'provider_id', ai.identity_data->>'sub') as discord_id,
        coalesce(ai.identity_data->>'global_name', ai.identity_data->>'full_name',
                 ai.identity_data->>'name', ai.identity_data->>'preferred_username') as discord_username
      from auth.identities ai
      where ai.user_id = p.id and ai.provider = 'discord'
      order by ai.created_at desc
      limit 1
    ) i
    where p.discord_id is null
      and coalesce(btrim(i.discord_id), '') <> ''
    order by p.created_at asc nulls last, p.id
  loop
    v_candidates := v_candidates + 1;
    begin
      update public.players
         set discord_id = r.discord_id,
             discord_username = r.discord_username
       where id = r.player_id and discord_id is null;
      if found then
        v_done := v_done + 1;
      else
        v_skipped := v_skipped + 1;
      end if;
    exception when unique_violation then
      v_skipped := v_skipped + 1;   -- discord id already linked to another player
    end;
  end loop;

  perform set_config('rebel.trusted_write', 'off', true);

  return jsonb_build_object('success', true, 'candidates', v_candidates,
                            'backfilled', v_done, 'skipped', v_skipped);
end;
$$;
revoke all on function public.wasteland_backfill_discord_identities() from public, anon, authenticated;

do $$
declare r jsonb;
begin
  r := public.wasteland_backfill_discord_identities();
  raise notice 'discord backfill: % candidates, % backfilled, % skipped (discord id already used by another player)',
    r->>'candidates', r->>'backfilled', r->>'skipped';
end $$;

-- ---------------------------------------------------------------------------
-- 6. last_sign_in maintenance
-- ---------------------------------------------------------------------------
-- players.last_sign_in is NOT guarded by protect_player_economy (only rp/xp/level/discord/kick fields are),
-- so no trusted_write is needed. One atomic conditional UPDATE = rate limit of once per 10 minutes.
create or replace function public.wasteland_touch_last_sign_in()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid  uuid := auth.uid();
  v_last timestamptz;
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_authenticated');
  end if;

  update public.players
     set last_sign_in = now()
   where id = v_uid
     and (last_sign_in is null or last_sign_in < now() - interval '10 minutes')
  returning last_sign_in into v_last;

  if found then
    return jsonb_build_object('success', true, 'updated', true, 'last_sign_in', v_last);
  end if;

  select last_sign_in into v_last from public.players where id = v_uid;
  if not found then
    return jsonb_build_object('success', false, 'error', 'player_not_found');
  end if;
  return jsonb_build_object('success', true, 'updated', false, 'last_sign_in', v_last);
end;
$$;
revoke all on function public.wasteland_touch_last_sign_in() from public, anon, authenticated;
grant execute on function public.wasteland_touch_last_sign_in() to authenticated;

-- one-off backfill from the auth record
do $$
declare v_n int;
begin
  update public.players p
     set last_sign_in = u.last_sign_in_at
    from auth.users u
   where u.id = p.id
     and p.last_sign_in is null
     and u.last_sign_in_at is not null;
  get diagnostics v_n = row_count;
  raise notice 'last_sign_in backfill: % players updated from auth.users.last_sign_in_at', v_n;
end $$;

-- ---------------------------------------------------------------------------
-- 7. Sell all extras (every unit above 1, every collectible)
-- ---------------------------------------------------------------------------
-- Sell values are the ones sell_all_duplicates / sell_collectible use: legendary 100, rare 50,
-- uncommon 10, everything else (common) 5. sell_all_duplicates has NO restriction on collectible type
-- (coupon 'cupon' / 'limited' items are sold like any other), so neither does this function.
create or replace function public.wasteland_rarity_sell_rp(p_rarity text)
returns int
language sql
immutable
set search_path = public, pg_temp
as $$
  select case p_rarity
    when 'legendary' then 100
    when 'rare'      then 50
    when 'uncommon'  then 10
    else 5
  end;
$$;
revoke all on function public.wasteland_rarity_sell_rp(text) from public, anon, authenticated;

create or replace function public.wasteland_sell_all_extras()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid    uuid := auth.uid();
  v_rp     int;
  v_items  int;
  v_units  bigint;
  v_gain   bigint;
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_authenticated');
  end if;

  -- lock the player row first, then the inventory rows
  select rebel_points into v_rp
  from public.players
  where id = v_uid
  for update;

  if not found then
    return jsonb_build_object('success', false, 'error', 'player_not_found');
  end if;

  perform 1
  from public.player_inventory
  where player_id = v_uid and quantity > 1
  order by id
  for update;

  select count(*),
         coalesce(sum(pi.quantity - 1), 0),
         coalesce(sum((pi.quantity - 1) * public.wasteland_rarity_sell_rp(c.rarity::text)), 0)
    into v_items, v_units, v_gain
  from public.player_inventory pi
  join public.collectibles c on c.id = pi.collectible_id
  where pi.player_id = v_uid and pi.quantity > 1;

  if v_items = 0 then
    return jsonb_build_object('success', false, 'error', 'nothing_to_sell', 'new_rebel_points', v_rp);
  end if;

  update public.player_inventory
     set quantity = 1
   where player_id = v_uid and quantity > 1;

  perform set_config('rebel.trusted_write', 'on', true);
  update public.players
     set rebel_points = v_rp + v_gain::int
   where id = v_uid;
  perform set_config('rebel.trusted_write', 'off', true);

  return jsonb_build_object(
    'success', true,
    'units_sold', v_units,
    'rp_gained', v_gain,
    'new_rebel_points', v_rp + v_gain::int,
    'items_affected', v_items
  );
end;
$$;
revoke all on function public.wasteland_sell_all_extras() from public, anon, authenticated;
grant execute on function public.wasteland_sell_all_extras() to authenticated;

commit;
