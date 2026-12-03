-- Rebel Wasteland Stage 5: launch raid, launch-week recovery, launch-week gift.
-- Target: TEST Supabase project first. Idempotent (safe to re-run).
-- Spec: supabase/STAGE_5_RAID_CONTRACT.md
-- REQUIRES 20261203 (unique (player_id, collectible_id) on player_inventory) and 20261204 (wasteland_sweep);
-- a preflight below stops with a clear error if they are missing.
--
-- !! This file does NOT run the raid and does NOT insert the gift item. Both happen on launch night through a
-- !! separate paste kept outside the repo. The gift item is referenced ONLY via wasteland_launch_settings.event_item_id.
-- !! NO CLIENT GRANTS IN THIS FILE. The three client RPCs are opened by 20261206b_wasteland_launch_GRANTS.sql:
-- !!   TEST: run that file right after this one.
-- !!   LIVE: run it ONLY at the Wasteland 3 launch.
-- !! The admin functions wasteland_run_raid() / wasteland_undo_raid() are never granted to anyone: run them from
-- !! the SQL editor (postgres).
--
-- Contents
--   1. wasteland_launch_settings   single row: launch_at, recovery_until, recovery_chance_pct, raid_share_pct,
--                                  event_item_id (null until launch night), event_claim_until
--   2. raid tables: wasteland_raid_runs (single row), wasteland_raid_backup, wasteland_raid_log,
--                   wasteland_raid_reports, wasteland_event_claims
--   3. wasteland_run_raid()        ADMIN. one-time; full backup first; takes only extras of active items
--   4. wasteland_undo_raid()       ADMIN. gives back taken - recovered (recreates deleted rows); once
--   5. wasteland_get_raid_report() / wasteland_mark_raid_report_seen() / wasteland_claim_event_item()   client RPCs
--   6. wasteland_sweep(text, int)  replaced: identical to 20261204 except launch-week recovery after the roll
--
-- Raid math (per player_inventory row with quantity > 1 and collectibles.is_active = true):
--   taken = floor((quantity - 1) * raid_share_pct / 100); applied only if taken > 0. Since raid_share_pct <= 100,
--   taken <= quantity - 1, so the last copy is never taken (asserted anyway). Inactive (limited) items untouched.
--
-- Settings defaults: launch_at 2026-12-12T01:00:00Z; recovery_until and event_claim_until default to launch_at
-- + 7 days written as the literal 2026-12-19T01:00:00Z (a column default cannot refer to another column).
-- If launch_at is moved, move those two as well.
--
-- Locking: the raid takes EXCLUSIVE on player_inventory (sweeps, gacha rolls, sells wait; reads keep
-- working) with lock_timeout 5s, so no inventory write interleaves. It never touches players.
-- After an undo, the raid is over: reports read as raided:false and sweeps no longer recover.
--
-- Error codes:
--   admin:  already_ran, leftover_data, no_settings, no_raid, already_undone
--   client: not_authenticated, player_not_found, not_open, already_claimed (returns the item too)
--
-- Rollback (manual; only BEFORE the raid ran, or after an undo):
--   begin;
--   drop function if exists public.wasteland_claim_event_item();
--   drop function if exists public.wasteland_mark_raid_report_seen();
--   drop function if exists public.wasteland_get_raid_report();
--   drop function if exists public.wasteland_undo_raid();
--   drop function if exists public.wasteland_run_raid();
--   drop table if exists public.wasteland_event_claims;
--   drop table if exists public.wasteland_raid_reports;
--   drop table if exists public.wasteland_raid_log;
--   drop table if exists public.wasteland_raid_backup;
--   drop table if exists public.wasteland_raid_runs;
--   drop table if exists public.wasteland_launch_settings;
--   commit;
--   then re-run section 6 of 20261204_wasteland_sector_map.sql (sweep without recovery).

begin;

set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ---------------------------------------------------------------------------
-- 0. Preflight
-- ---------------------------------------------------------------------------
do $$
begin
  if to_regprocedure('public.wasteland_sweep(text, integer)') is null
     or to_regprocedure('public.wasteland_ensure_daily_map(date)') is null then
    raise exception 'Run 20261204_wasteland_sector_map.sql first: wasteland_sweep(text, int) missing';
  end if;
  if not exists (select 1 from pg_constraint
                 where conrelid = 'public.player_inventory'::regclass
                   and conname = 'player_inventory_player_collectible_key') then
    raise exception 'Run 20261203_wasteland_inventory_integrity.sql first: unique (player_id, collectible_id) missing';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 1. Launch settings (exactly one row)
-- ---------------------------------------------------------------------------
create table if not exists public.wasteland_launch_settings (
  id                  boolean primary key default true check (id),
  launch_at           timestamptz not null default '2026-12-12T01:00:00Z',
  recovery_until      timestamptz not null default '2026-12-19T01:00:00Z',   -- launch_at + 7 days
  recovery_chance_pct numeric not null default 25 check (recovery_chance_pct between 0 and 100),
  raid_share_pct      numeric not null default 30 check (raid_share_pct between 0 and 100),
  event_item_id       text references public.collectibles(id) on delete set null,   -- null until launch night
  event_claim_until   timestamptz not null default '2026-12-19T01:00:00Z'    -- launch_at + 7 days
);
insert into public.wasteland_launch_settings (id) values (true) on conflict (id) do nothing;

alter table public.wasteland_launch_settings enable row level security;
revoke all on public.wasteland_launch_settings from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Raid tables (no client access at all; clients read through the RPCs)
-- ---------------------------------------------------------------------------
create table if not exists public.wasteland_raid_runs (
  id             boolean primary key default true check (id),   -- one raid, ever
  raided_at      timestamptz not null default now(),
  raid_share_pct numeric not null,
  players_raided int not null,
  rows_hit       int not null,
  units_taken    bigint not null,
  undone_at      timestamptz,
  units_returned bigint
);

-- full copy of player_inventory taken by the raid, same columns + backed_up_at
create table if not exists public.wasteland_raid_backup (
  like public.player_inventory,
  backed_up_at timestamptz not null default now()
);

create table if not exists public.wasteland_raid_log (
  player_id      uuid not null references public.players(id) on delete cascade,
  collectible_id text not null,
  taken          int  not null check (taken > 0),
  recovered      int  not null default 0,
  primary key (player_id, collectible_id),
  constraint wasteland_raid_log_recovered_range check (recovered between 0 and taken)
);

create table if not exists public.wasteland_raid_reports (
  player_id        uuid primary key references public.players(id) on delete cascade,
  items_taken      int not null,
  distinct_items   int not null,
  last_seen_sector text,
  raided_at        timestamptz not null,
  seen_at          timestamptz
);

create table if not exists public.wasteland_event_claims (
  player_id      uuid primary key references public.players(id) on delete cascade,
  collectible_id text not null,
  claimed_at     timestamptz not null default now()
);

alter table public.wasteland_raid_runs    enable row level security;
alter table public.wasteland_raid_backup  enable row level security;
alter table public.wasteland_raid_log     enable row level security;
alter table public.wasteland_raid_reports enable row level security;
alter table public.wasteland_event_claims enable row level security;
revoke all on public.wasteland_raid_runs    from anon, authenticated;
revoke all on public.wasteland_raid_backup  from anon, authenticated;
revoke all on public.wasteland_raid_log     from anon, authenticated;
revoke all on public.wasteland_raid_reports from anon, authenticated;
revoke all on public.wasteland_event_claims from anon, authenticated;
-- no policies: only SECURITY DEFINER functions / postgres read them.

-- ---------------------------------------------------------------------------
-- 3. ADMIN: run the raid (once)
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_run_raid()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  c_sectors  constant text[] := array['borderline','harbor','industrial','district5','midtown','deep','iris','outlands'];
  v_now      timestamptz := now();
  v_share    numeric;
  v_ran_at   timestamptz;
  v_backup   bigint;
  v_rows     int;
  v_players  int;
  v_units    bigint;
begin
  perform set_config('lock_timeout', '5s', true);

  -- serialise raid / undo; refuse a second run
  lock table public.wasteland_raid_runs in exclusive mode;
  select r.raided_at into v_ran_at from public.wasteland_raid_runs r;
  if found then
    return jsonb_build_object('success', false, 'error', 'already_ran', 'raided_at', v_ran_at);
  end if;
  if exists (select 1 from public.wasteland_raid_log)
     or exists (select 1 from public.wasteland_raid_reports)
     or exists (select 1 from public.wasteland_raid_backup) then
    return jsonb_build_object('success', false, 'error', 'leftover_data');
  end if;

  select s.raid_share_pct into v_share from public.wasteland_launch_settings s where s.id;
  if v_share is null then
    return jsonb_build_object('success', false, 'error', 'no_settings');
  end if;

  -- no inventory write may interleave from here to commit (reads keep working)
  lock table public.player_inventory in exclusive mode;

  -- 1. full backup, same transaction
  insert into public.wasteland_raid_backup
  select pi.*, v_now from public.player_inventory pi;
  get diagnostics v_backup = row_count;

  -- 2. take extras of active items only
  with hit as (
    select pi.id, pi.player_id, pi.collectible_id,
           floor((pi.quantity - 1) * v_share / 100)::int as taken
    from public.player_inventory pi
    join public.collectibles c on c.id = pi.collectible_id
    where pi.quantity > 1
      and c.is_active = true
  ), upd as (
    update public.player_inventory pi
       set quantity = pi.quantity - h.taken
      from hit h
     where pi.id = h.id
       and h.taken > 0
    returning pi.player_id, pi.collectible_id, h.taken
  )
  insert into public.wasteland_raid_log (player_id, collectible_id, taken)
  select u.player_id, u.collectible_id, u.taken from upd u;

  if exists (select 1 from public.player_inventory where quantity < 1) then
    raise exception 'wasteland_run_raid: a quantity would drop below 1 (raid_share_pct %); nothing applied', v_share;
  end if;

  -- 3. one report per raided player
  insert into public.wasteland_raid_reports (player_id, items_taken, distinct_items, last_seen_sector, raided_at)
  select l.player_id, sum(l.taken)::int, count(*)::int,
         c_sectors[1 + floor(random() * array_length(c_sectors, 1))::int], v_now
  from public.wasteland_raid_log l
  group by l.player_id;

  select count(distinct l.player_id), count(*), coalesce(sum(l.taken), 0)
    into v_players, v_rows, v_units
  from public.wasteland_raid_log l;

  insert into public.wasteland_raid_runs (id, raided_at, raid_share_pct, players_raided, rows_hit, units_taken)
  values (true, v_now, v_share, v_players, v_rows, v_units);

  return jsonb_build_object(
    'success', true,
    'raided_at', v_now,
    'raid_share_pct', v_share,
    'backup_rows', v_backup,
    'players_raided', v_players,
    'rows_hit', v_rows,
    'units_taken', v_units
  );
end;
$$;
revoke all on function public.wasteland_run_raid() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. ADMIN: undo the raid (once)
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_undo_raid()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_run     public.wasteland_raid_runs;
  v_rows    bigint;
  v_units   bigint;
begin
  perform set_config('lock_timeout', '5s', true);

  lock table public.wasteland_raid_runs in exclusive mode;
  select * into v_run from public.wasteland_raid_runs r;
  if not found then
    return jsonb_build_object('success', false, 'error', 'no_raid');
  end if;
  if v_run.undone_at is not null then
    return jsonb_build_object('success', false, 'error', 'already_undone', 'undone_at', v_run.undone_at);
  end if;

  lock table public.player_inventory in exclusive mode;
  -- freeze recovery bookkeeping while we read it
  lock table public.wasteland_raid_log in exclusive mode;

  with give as (
    select l.player_id, l.collectible_id, l.taken - l.recovered as back
    from public.wasteland_raid_log l
    where l.taken > l.recovered
  ), ins as (
    insert into public.player_inventory (player_id, collectible_id, quantity)
    select g.player_id, g.collectible_id, g.back from give g
    on conflict (player_id, collectible_id)
    do update set quantity = player_inventory.quantity + excluded.quantity
    returning 1
  )
  select (select count(*) from ins), (select coalesce(sum(g.back), 0) from give g)
    into v_rows, v_units;

  update public.wasteland_raid_runs
     set undone_at = now(), units_returned = v_units
   where id;

  return jsonb_build_object('success', true, 'rows_restored', v_rows, 'units_returned', v_units);
end;
$$;
revoke all on function public.wasteland_undo_raid() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5. Client RPCs
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_get_raid_report()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid  uuid := auth.uid();
  v_rep  public.wasteland_raid_reports;
  v_top  jsonb;
  v_rec  bigint;
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_authenticated');
  end if;

  select * into v_rep from public.wasteland_raid_reports r where r.player_id = v_uid;

  if not found or exists (select 1 from public.wasteland_raid_runs where undone_at is not null) then
    return jsonb_build_object('success', true, 'raided', false, 'items_taken', 0, 'distinct_items', 0,
                              'last_seen_sector', null, 'seen', false, 'top', '[]'::jsonb, 'recovered_total', 0);
  end if;

  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'name', x.name, 'rarity', x.rarity, 'taken', x.taken)
                            order by x.rank desc, x.taken desc, x.id), '[]'::jsonb)
    into v_top
  from (
    select l.collectible_id as id, c.name, c.rarity, l.taken,
           case c.rarity::text when 'legendary' then 4 when 'rare' then 3 when 'uncommon' then 2
                               when 'common' then 1 else 0 end as rank
    from public.wasteland_raid_log l
    left join public.collectibles c on c.id = l.collectible_id
    where l.player_id = v_uid
    order by rank desc, l.taken desc, l.collectible_id
    limit 5
  ) x;

  select coalesce(sum(l.recovered), 0) into v_rec from public.wasteland_raid_log l where l.player_id = v_uid;

  return jsonb_build_object(
    'success', true,
    'raided', true,
    'items_taken', v_rep.items_taken,
    'distinct_items', v_rep.distinct_items,
    'last_seen_sector', v_rep.last_seen_sector,
    'seen', v_rep.seen_at is not null,
    'top', v_top,
    'recovered_total', v_rec
  );
end;
$$;
revoke all on function public.wasteland_get_raid_report() from public, anon, authenticated;

create or replace function public.wasteland_mark_raid_report_seen()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid  uuid := auth.uid();
  v_seen timestamptz;
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_authenticated');
  end if;

  update public.wasteland_raid_reports
     set seen_at = coalesce(seen_at, now())
   where player_id = v_uid
  returning seen_at into v_seen;

  return jsonb_build_object('success', true, 'raided', v_seen is not null, 'seen_at', v_seen);
end;
$$;
revoke all on function public.wasteland_mark_raid_report_seen() from public, anon, authenticated;

create or replace function public.wasteland_claim_event_item()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid     uuid := auth.uid();
  v_set     public.wasteland_launch_settings;
  v_claimed text;
  v_item    public.collectibles%rowtype;
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_authenticated');
  end if;

  -- lock the player row first (same order as every other inventory writer)
  perform 1 from public.players p where p.id = v_uid for update;
  if not found then
    return jsonb_build_object('success', false, 'error', 'player_not_found');
  end if;

  -- already claimed: answer with the item so the client can stay quiet (checked before the window)
  select ec.collectible_id into v_claimed from public.wasteland_event_claims ec where ec.player_id = v_uid;
  if found then
    select * into v_item from public.collectibles c where c.id = v_claimed;
    return jsonb_build_object('success', false, 'error', 'already_claimed',
      'item', case when v_item.id is null then null else jsonb_build_object(
        'id', v_item.id, 'name', v_item.name, 'description', v_item.description,
        'rarity', v_item.rarity, 'type', v_item.type, 'image_url', v_item.image_url) end);
  end if;

  select * into v_set from public.wasteland_launch_settings s where s.id;
  if v_set.event_item_id is null or now() < v_set.launch_at or now() >= v_set.event_claim_until then
    return jsonb_build_object('success', false, 'error', 'not_open');
  end if;

  select * into v_item from public.collectibles c where c.id = v_set.event_item_id;
  if v_item.id is null then
    return jsonb_build_object('success', false, 'error', 'not_open');
  end if;

  insert into public.wasteland_event_claims (player_id, collectible_id)
  values (v_uid, v_item.id);

  insert into public.player_inventory (player_id, collectible_id, quantity)
  values (v_uid, v_item.id, 1)
  on conflict (player_id, collectible_id)
  do update set quantity = player_inventory.quantity + 1;

  return jsonb_build_object(
    'success', true,
    'claimed', true,
    'item', jsonb_build_object(
      'id', v_item.id,
      'name', v_item.name,
      'description', v_item.description,
      'rarity', v_item.rarity,
      'type', v_item.type,
      'image_url', v_item.image_url
    )
  );
end;
$$;
revoke all on function public.wasteland_claim_event_item() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 6. wasteland_sweep: 20261204 version + launch-week recovery (marked RECOVERY below; nothing else changed)
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_sweep(p_target text, p_expected_cost int default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid        uuid := auth.uid();
  v_tz         text := public.wasteland_map_tz();
  v_day        date;
  v_target     text := lower(btrim(coalesce(p_target, '')));
  v_layout     jsonb;
  v_entry      jsonb;
  v_heat       int;
  v_cost       int;
  v_pl         numeric;
  v_pr         numeric;
  v_pu         numeric;
  v_roll       numeric;
  v_rarity     public.collectible_rarity;
  v_item       public.collectibles%rowtype;
  v_rp         int;
  v_xp         int;
  v_level      int;
  v_xp_gained  int;
  v_new_xp     int;
  v_new_level  int;
  v_xp_needed  int;
  -- RECOVERY
  v_rec_until  timestamptz;
  v_rec_pct    numeric;
  v_rec_id     text;
  v_rec_item   public.collectibles%rowtype;
  v_recovered  jsonb;
begin
  v_day := (now() at time zone v_tz)::date;

  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_authenticated', 'map_day', v_day);
  end if;

  -- lock the player row first (serialises all RP spending for this player)
  select p.rebel_points, p.xp, p.level
    into v_rp, v_xp, v_level
  from public.players p
  where p.id = v_uid
  for update;

  if not found then
    return jsonb_build_object('success', false, 'error', 'player_not_found', 'map_day', v_day);
  end if;

  -- current server day's map (created here if this is the first call of the day)
  v_layout := public.wasteland_ensure_daily_map(v_day);

  select t.elem into v_entry
  from jsonb_array_elements(v_layout->'sectors') as t(elem)
  where t.elem->>'id' = v_target
  limit 1;

  if v_entry is not null then
    if coalesce((v_entry->>'quarantined')::boolean, false) then
      return jsonb_build_object('success', false, 'error', 'quarantined', 'map_day', v_day);
    end if;
    v_heat := (v_entry->>'heat')::int;
  else
    select t.elem into v_entry
    from jsonb_array_elements(coalesce(v_layout->'anomalies', '[]'::jsonb)) as t(elem)
    where t.elem->>'id' = v_target
    limit 1;

    if v_entry is null then
      -- not a sector, or an anomaly that is not on today's map
      return jsonb_build_object('success', false, 'error', 'unknown_target', 'map_day', v_day);
    end if;
    v_heat := coalesce((v_entry->>'heat')::int, 5);   -- anomalies = Redline
  end if;

  select hl.cost, hl.pct_legendary, hl.pct_rare, hl.pct_uncommon
    into v_cost, v_pl, v_pr, v_pu
  from public.wasteland_heat_levels hl
  where hl.heat = v_heat;

  if not found then
    -- stored heat has no row in the heat table (should never happen); treat as a stale target
    return jsonb_build_object('success', false, 'error', 'unknown_target', 'map_day', v_day);
  end if;

  -- price guard: the client says what it thinks it pays; refuse if that is stale
  if p_expected_cost is not null and p_expected_cost <> v_cost then
    return jsonb_build_object('success', false, 'error', 'price_changed', 'map_day', v_day, 'cost', v_cost);
  end if;

  if v_rp < v_cost then
    return jsonb_build_object('success', false, 'error', 'not_enough_rp', 'map_day', v_day);
  end if;

  -- rarity by cumulative percentages, roll in [0, 100)
  v_roll := (random() * 100)::numeric;
  if v_roll < v_pl then
    v_rarity := 'legendary';
  elsif v_roll < v_pl + v_pr then
    v_rarity := 'rare';
  elsif v_roll < v_pl + v_pr + v_pu then
    v_rarity := 'uncommon';
  else
    v_rarity := 'common';
  end if;

  select * into v_item
  from public.collectibles c
  where c.rarity = v_rarity and c.is_active = true
  order by random()
  limit 1;

  if v_item.id is null then
    return jsonb_build_object('success', false, 'error', 'no_items', 'map_day', v_day);
  end if;

  -- XP / level: identical to perform_gacha_roll
  v_xp_gained := case v_rarity
    when 'legendary' then 20
    when 'rare' then 10
    when 'uncommon' then 5
    else 1
  end;

  v_new_xp := v_xp + v_xp_gained;
  v_new_level := v_level;
  loop
    v_xp_needed := v_new_level * 100;
    exit when v_new_xp < v_xp_needed;
    v_new_xp := v_new_xp - v_xp_needed;
    v_new_level := v_new_level + 1;
  end loop;

  perform set_config('rebel.trusted_write', 'on', true);
  update public.players
     set rebel_points = v_rp - v_cost,
         xp = v_new_xp,
         level = v_new_level
   where id = v_uid;
  perform set_config('rebel.trusted_write', 'off', true);

  -- same race-free upsert as perform_gacha_roll
  insert into public.player_inventory (player_id, collectible_id, quantity)
  values (v_uid, v_item.id, 1)
  on conflict (player_id, collectible_id)
  do update set quantity = player_inventory.quantity + 1;

  -- RECOVERY (launch week): maybe give back one of THIS player's stolen units, free, same transaction.
  -- Only while a raid is in effect (ran, not undone) and now() < recovery_until.
  select s.recovery_until, s.recovery_chance_pct into v_rec_until, v_rec_pct
  from public.wasteland_launch_settings s where s.id;
  if v_rec_until is not null and now() < v_rec_until
     and exists (select 1 from public.wasteland_raid_runs rr where rr.undone_at is null) then
    select l.collectible_id into v_rec_id
    from public.wasteland_raid_log l
    where l.player_id = v_uid and l.taken > l.recovered
    order by random()
    limit 1
    for update;
    if v_rec_id is not null and (random() * 100)::numeric < v_rec_pct then
      update public.wasteland_raid_log
         set recovered = recovered + 1
       where player_id = v_uid and collectible_id = v_rec_id;
      insert into public.player_inventory (player_id, collectible_id, quantity)
      values (v_uid, v_rec_id, 1)
      on conflict (player_id, collectible_id)
      do update set quantity = player_inventory.quantity + 1;
      select * into v_rec_item from public.collectibles c where c.id = v_rec_id;
      v_recovered := jsonb_build_object('id', v_rec_id, 'name', v_rec_item.name,
                                        'rarity', v_rec_item.rarity, 'image_url', v_rec_item.image_url);
    end if;
  end if;

  return jsonb_build_object(
    'success', true,
    'item', jsonb_build_object(
      'id', v_item.id,
      'name', v_item.name,
      'description', v_item.description,
      'rarity', v_item.rarity,
      'type', v_item.type,
      'image_url', v_item.image_url
    ),
    'target', v_target,
    'heat', v_heat,
    'rp_spent', v_cost,
    'xp_gained', v_xp_gained,
    'new_xp', v_new_xp,
    'new_level', v_new_level,
    'new_rebel_points', v_rp - v_cost,
    'map_day', v_day
  ) || case when v_recovered is null then '{}'::jsonb
            else jsonb_build_object('recovered', v_recovered) end;   -- RECOVERY
end;
$$;
-- create or replace keeps the existing ACL; the revoke re-locks it like every other file. Re-opened by
-- 20261206b (and 20261204b), both of which grant execute on wasteland_sweep(text, int) to authenticated.
revoke all on function public.wasteland_sweep(text, int) from public, anon, authenticated;

commit;
