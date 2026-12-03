-- Rebel Wasteland "Exchange": RP -> Fire Points (FP) tickets + daily hand-in request.
-- Target: TEST Supabase project first. Idempotent (safe to re-run).
--
-- !! REVOKE-ONLY for client roles (launch gating): this file grants nothing to anon/authenticated. Client
-- !! grants are in 20261205b_wasteland_exchange_GRANTS.sql (TEST: after 20261205; LIVE: only at the Wasteland 3
-- !! launch). Bot functions keep their service_role grants here.
-- !! 20261205 replaces wasteland_today(), wasteland_exchange_rp_for_fp(int) -> (int, int),
-- !! wasteland_hand_over_daily_request() -> (text) and wasteland_claim_fp_tickets (batched). If this file is
-- !! re-run after 20261205, the old versions come back next to the new ones: re-run 20261205 and 20261205b
-- !! right after it.
--
-- Flow: the site creates FP "tickets" (wasteland_fp_tickets). The Kick bot (service role)
-- claims unpaid tickets for a chatter, credits the FP on its side, then marks them paid
-- (or releases the claim if crediting failed).
--
-- Error codes returned in {success:false, error:'...'}:
--   not_authenticated, player_not_found, link_required, invalid_amount, insufficient_rp,
--   daily_cap_reached, no_request_today, already_done, not_owned          (site functions)
--   not_found, missing_identifier                              (bot functions)

begin;

-- ---------------------------------------------------------------------------
-- 1. Tickets
-- ---------------------------------------------------------------------------
create table if not exists public.wasteland_fp_tickets (
  id                   bigint generated always as identity primary key,
  player_id            uuid not null references public.players(id) on delete cascade,
  kick_id              text not null,            -- same type as players.kick_id (text)
  kick_username_at_create text,
  fp                   int  not null check (fp > 0),
  source               text not null check (source in ('exchange', 'request')),
  ref                  text,                     -- collectible id (request) or rp spent (exchange)
  created_at           timestamptz not null default now(),
  claim_token          uuid,
  claimed_at           timestamptz,
  paid_at              timestamptz
);

create index if not exists idx_wasteland_fp_tickets_unpaid_player
  on public.wasteland_fp_tickets (player_id) where paid_at is null;
create index if not exists idx_wasteland_fp_tickets_player
  on public.wasteland_fp_tickets (player_id, created_at desc);
create index if not exists idx_wasteland_fp_tickets_claim_token
  on public.wasteland_fp_tickets (claim_token) where claim_token is not null;

alter table public.wasteland_fp_tickets enable row level security;

drop policy if exists "Users can read own fp tickets" on public.wasteland_fp_tickets;
create policy "Users can read own fp tickets" on public.wasteland_fp_tickets
  as permissive for select to authenticated
  using (player_id = (select auth.uid()));

revoke all on public.wasteland_fp_tickets from anon, authenticated;
-- client grant (select to authenticated): 20261205b_wasteland_exchange_GRANTS.sql

-- ---------------------------------------------------------------------------
-- 2. Daily hand-ins (one per player per UTC day)
-- ---------------------------------------------------------------------------
create table if not exists public.wasteland_daily_handins (
  player_id      uuid not null references public.players(id) on delete cascade,
  day            date not null,
  collectible_id text not null,
  created_at     timestamptz not null default now(),
  primary key (player_id, day)
);

alter table public.wasteland_daily_handins enable row level security;

drop policy if exists "Users can read own daily handins" on public.wasteland_daily_handins;
create policy "Users can read own daily handins" on public.wasteland_daily_handins
  as permissive for select to authenticated
  using (player_id = (select auth.uid()));

revoke all on public.wasteland_daily_handins from anon, authenticated;
-- client grant (select to authenticated): 20261205b_wasteland_exchange_GRANTS.sql

-- identity sequence: no client access either
do $$
declare s text := pg_get_serial_sequence('public.wasteland_fp_tickets', 'id');
begin
  if s is not null then
    execute format('revoke all on sequence %s from public, anon, authenticated', s);
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 3. Config
-- ---------------------------------------------------------------------------
-- Single-row settings table (rp_per_fp, daily_cap_fp). daily_cap_fp NULL = no cap.
-- If set, it caps the FP a player can BUY through wasteland_exchange_rp_for_fp per UTC day.
create table if not exists public.wasteland_exchange_settings (
  id            boolean primary key default true check (id),
  rp_per_fp     int not null default 100 check (rp_per_fp between 1 and 100000),
  daily_cap_fp  int check (daily_cap_fp is null or daily_cap_fp > 0)
);
insert into public.wasteland_exchange_settings (id, rp_per_fp, daily_cap_fp)
values (true, 100, null)
on conflict (id) do nothing;

alter table public.wasteland_exchange_settings enable row level security;
revoke all on public.wasteland_exchange_settings from anon, authenticated;
-- no policies: only SECURITY DEFINER functions / service role read it.

-- FP reward for handing over an item of a given rarity.
create or replace function public.wasteland_rarity_reward_fp(p_rarity text)
returns int
language sql
immutable
set search_path = public, pg_temp
as $$
  select case p_rarity
    when 'common'    then 2
    when 'uncommon'  then 4
    when 'rare'      then 8
    when 'legendary' then 20
    else 0
  end;
$$;
revoke all on function public.wasteland_rarity_reward_fp(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Link check helper (both Kick and Discord must be linked)
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_is_linked(p_kick_id text, p_discord_id text)
returns boolean
language sql
immutable
set search_path = public, pg_temp
as $$
  select coalesce(btrim(p_kick_id), '') <> '' and coalesce(btrim(p_discord_id), '') <> '';
$$;
revoke all on function public.wasteland_is_linked(text, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5. Daily request (same for everyone; day boundary = UTC, change here if needed)
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_today()
returns date
language sql
stable
set search_path = public, pg_temp
as $$
  -- DAY BOUNDARY: UTC midnight. To switch (e.g. Europe/Madrid) change the zone here only.
  select (now() at time zone 'utc')::date;
$$;
revoke all on function public.wasteland_today() from public, anon, authenticated;

-- Deterministic item for a given day. Internal helper.
create or replace function public.wasteland_daily_item(p_day date)
returns public.collectibles
language plpgsql
stable
set search_path = public, pg_temp
as $$
declare
  v_roll   int;
  v_rarity text;
  v_item   public.collectibles;
begin
  -- 0..99 from the date hash
  v_roll := (('x' || substr(md5('wasteland-rarity:' || p_day::text), 1, 8))::bit(32)::bigint % 100)::int;
  v_rarity := case
    when v_roll < 50 then 'common'      -- 50%
    when v_roll < 80 then 'uncommon'    -- 30%
    when v_roll < 95 then 'rare'        -- 15%
    else 'legendary'                    --  5%
  end;

  select * into v_item
  from public.collectibles c
  where c.rarity = v_rarity::public.collectible_rarity
    and c.is_active is true
    and c.type not in ('cupon', 'limited')
  order by md5(p_day::text || c.id)
  limit 1;

  if v_item.id is null then
    -- chosen rarity has no eligible items: fall back to any eligible item, still deterministic
    select * into v_item
    from public.collectibles c
    where c.is_active is true
      and c.type not in ('cupon', 'limited')
    order by md5(p_day::text || c.id)
    limit 1;
  end if;

  return v_item;
end;
$$;
revoke all on function public.wasteland_daily_item(date) from public, anon, authenticated;

create or replace function public.wasteland_get_daily_request()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid  uuid := auth.uid();
  v_day  date := public.wasteland_today();
  v_item public.collectibles;
  v_out  jsonb;
  v_qty  int;
begin
  v_item := public.wasteland_daily_item(v_day);

  if v_item.id is null then
    return jsonb_build_object('success', false, 'error', 'no_request_today', 'day', v_day);
  end if;

  v_out := jsonb_build_object(
    'success', true,
    'day', v_day,
    'item', jsonb_build_object(
      'id', v_item.id,
      'name', v_item.name,
      'description', v_item.description,
      'image_url', v_item.image_url,
      'rarity', v_item.rarity,
      'type', v_item.type
    ),
    'reward_fp', public.wasteland_rarity_reward_fp(v_item.rarity::text)
  );

  if v_uid is not null then
    select coalesce(sum(quantity), 0) into v_qty
    from public.player_inventory
    where player_id = v_uid and collectible_id = v_item.id;

    v_out := v_out || jsonb_build_object(
      'owned_qty', v_qty,
      'done_today', exists (
        select 1 from public.wasteland_daily_handins h
        where h.player_id = v_uid and h.day = v_day
      )
    );
  end if;

  return v_out;
end;
$$;
revoke all on function public.wasteland_get_daily_request() from public, anon, authenticated;
-- client grant (execute to authenticated only, no anon): 20261205b_wasteland_exchange_GRANTS.sql

-- ---------------------------------------------------------------------------
-- 6. Exchange RP -> FP
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_exchange_rp_for_fp(p_fp int)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid       uuid := auth.uid();
  v_rp        int;
  v_kick_id   text;
  v_kick_name text;
  v_discord   text;
  v_ratio     int;
  v_cap       int;
  v_bought    int;
  v_cost      int;
  v_ticket    bigint;
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_authenticated');
  end if;

  if p_fp is null or p_fp < 1 or p_fp > 10000 then
    return jsonb_build_object('success', false, 'error', 'invalid_amount');
  end if;

  -- lock the player row first (serialises all RP spending for this player)
  select rebel_points, kick_id, kick_username, discord_id
    into v_rp, v_kick_id, v_kick_name, v_discord
  from public.players
  where id = v_uid
  for update;

  if not found then
    return jsonb_build_object('success', false, 'error', 'player_not_found');
  end if;

  if not public.wasteland_is_linked(v_kick_id, v_discord) then
    return jsonb_build_object('success', false, 'error', 'link_required');
  end if;

  select rp_per_fp, daily_cap_fp into v_ratio, v_cap
  from public.wasteland_exchange_settings where id;
  v_ratio := coalesce(v_ratio, 100);

  v_cost := p_fp * v_ratio;

  if coalesce(v_rp, 0) < v_cost then
    return jsonb_build_object('success', false, 'error', 'insufficient_rp',
                              'needed', v_cost, 'rebel_points', coalesce(v_rp, 0));
  end if;

  if v_cap is not null then
    select coalesce(sum(fp), 0) into v_bought
    from public.wasteland_fp_tickets
    where player_id = v_uid and source = 'exchange'
      and (created_at at time zone 'utc')::date = public.wasteland_today();
    if v_bought + p_fp > v_cap then
      return jsonb_build_object('success', false, 'error', 'daily_cap_reached',
                                'cap', v_cap, 'bought_today', v_bought);
    end if;
  end if;

  perform set_config('rebel.trusted_write', 'on', true);

  update public.players
  set rebel_points = v_rp - v_cost
  where id = v_uid;
  perform set_config('rebel.trusted_write', 'off', true);

  insert into public.wasteland_fp_tickets (player_id, kick_id, kick_username_at_create, fp, source, ref)
  values (v_uid, v_kick_id, v_kick_name, p_fp, 'exchange', v_cost::text)
  returning id into v_ticket;

  return jsonb_build_object(
    'success', true,
    'fp', p_fp,
    'rp_spent', v_cost,
    'new_rebel_points', v_rp - v_cost,
    'ticket_id', v_ticket
  );
end;
$$;
revoke all on function public.wasteland_exchange_rp_for_fp(int) from public, anon, authenticated;
-- client grant: 20261205b_wasteland_exchange_GRANTS.sql (for the (int, int) version from 20261205)

-- ---------------------------------------------------------------------------
-- 7. Hand over today's requested item
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_hand_over_daily_request()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid       uuid := auth.uid();
  v_day       date := public.wasteland_today();
  v_kick_id   text;
  v_kick_name text;
  v_discord   text;
  v_item      public.collectibles;
  v_inv       public.player_inventory;
  v_fp        int;
  v_ticket    bigint;
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_authenticated');
  end if;

  -- lock player row first (same order as wasteland_exchange_rp_for_fp), then inventory row
  select kick_id, kick_username, discord_id
    into v_kick_id, v_kick_name, v_discord
  from public.players
  where id = v_uid
  for update;

  if not found then
    return jsonb_build_object('success', false, 'error', 'player_not_found');
  end if;

  if not public.wasteland_is_linked(v_kick_id, v_discord) then
    return jsonb_build_object('success', false, 'error', 'link_required');
  end if;

  if exists (select 1 from public.wasteland_daily_handins where player_id = v_uid and day = v_day) then
    return jsonb_build_object('success', false, 'error', 'already_done');
  end if;

  v_item := public.wasteland_daily_item(v_day);
  if v_item.id is null then
    return jsonb_build_object('success', false, 'error', 'no_request_today');
  end if;

  select * into v_inv
  from public.player_inventory
  where player_id = v_uid and collectible_id = v_item.id
  order by quantity desc
  limit 1
  for update;

  if v_inv.id is null or v_inv.quantity < 1 then
    return jsonb_build_object('success', false, 'error', 'not_owned',
                              'item_id', v_item.id, 'item_name', v_item.name);
  end if;

  -- same quantity handling as sell_collectible
  if v_inv.quantity <= 1 then
    delete from public.player_inventory where id = v_inv.id;
  else
    update public.player_inventory set quantity = quantity - 1 where id = v_inv.id;
  end if;

  v_fp := public.wasteland_rarity_reward_fp(v_item.rarity::text);

  insert into public.wasteland_daily_handins (player_id, day, collectible_id)
  values (v_uid, v_day, v_item.id);

  insert into public.wasteland_fp_tickets (player_id, kick_id, kick_username_at_create, fp, source, ref)
  values (v_uid, v_kick_id, v_kick_name, v_fp, 'request', v_item.id)
  returning id into v_ticket;

  return jsonb_build_object(
    'success', true,
    'fp', v_fp,
    'item_name', v_item.name,
    'ticket_id', v_ticket
  );
end;
$$;
revoke all on function public.wasteland_hand_over_daily_request() from public, anon, authenticated;
-- client grant: 20261205b_wasteland_exchange_GRANTS.sql (for the (text) version from 20261205)

-- ---------------------------------------------------------------------------
-- 8. My pending FP
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_get_my_pending_fp()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_authenticated');
  end if;

  return jsonb_build_object(
    'success', true,
    'pending_fp', (select coalesce(sum(fp), 0) from public.wasteland_fp_tickets
                   where player_id = v_uid and paid_at is null),
    'tickets', coalesce((
      select jsonb_agg(t order by t.id desc) from (
        select id, fp, source, ref, created_at, paid_at,
               case
                 when paid_at is not null then 'paid'
                 when claim_token is not null and claimed_at >= now() - interval '1 hour' then 'claimed'
                 else 'pending'
               end as status
        from public.wasteland_fp_tickets
        where player_id = v_uid
        order by id desc
        limit 20
      ) t
    ), '[]'::jsonb)
  );
end;
$$;
revoke all on function public.wasteland_get_my_pending_fp() from public, anon, authenticated;
-- client grant: 20261205b_wasteland_exchange_GRANTS.sql

-- ---------------------------------------------------------------------------
-- 9. Bot functions (SERVICE ROLE ONLY)
-- ---------------------------------------------------------------------------
-- p_kick_id is text (matches players.kick_id). The Kick chat webhook gives a numeric user id;
-- pass it as text. No username fallback. Tickets are found by player_id (kick_id on the ticket is audit only).
create or replace function public.wasteland_claim_fp_tickets(p_kick_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_player_id uuid;
  v_kick_name text;
  v_token     uuid := gen_random_uuid();
  v_total     bigint;
  v_count     bigint;
  v_ids       jsonb;
  v_tickets   jsonb;
begin
  if coalesce(btrim(p_kick_id), '') = '' then
    return jsonb_build_object('success', false, 'error', 'missing_identifier');
  end if;

  select id, kick_username into v_player_id, v_kick_name
  from public.players where kick_id = btrim(p_kick_id);
  if v_player_id is null then
    return jsonb_build_object('success', false, 'error', 'not_found');
  end if;

  with cand as (
    select id
    from public.wasteland_fp_tickets
    where player_id = v_player_id
      and paid_at is null
      and (claim_token is null or claimed_at < now() - interval '1 hour')
    order by id
    for update skip locked
  ), upd as (
    update public.wasteland_fp_tickets t
    set claim_token = v_token, claimed_at = now()
    from cand
    where t.id = cand.id
    returning t.id, t.fp
  )
  select coalesce(sum(fp), 0), count(*), coalesce(jsonb_agg(id order by id), '[]'::jsonb),
         coalesce(jsonb_agg(jsonb_build_object('id', id, 'fp', fp) order by id), '[]'::jsonb)
    into v_total, v_count, v_ids, v_tickets
  from upd;

  return jsonb_build_object(
    'success', true,
    'claim_token', case when v_count > 0 then v_token else null end,
    'total_fp', v_total,
    'count', v_count,
    'ticket_ids', v_ids,
    'tickets', v_tickets,
    'kick_username', v_kick_name
  );
end;
$$;
revoke all on function public.wasteland_claim_fp_tickets(text) from public, anon, authenticated;
grant execute on function public.wasteland_claim_fp_tickets(text) to service_role;

create or replace function public.wasteland_mark_fp_tickets_paid(p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_count bigint;
  v_paid  bigint;
begin
  if p_claim_token is null then
    return jsonb_build_object('success', false, 'error', 'missing_identifier');
  end if;
  with u as (
    update public.wasteland_fp_tickets
    set paid_at = now()
    where claim_token = p_claim_token and paid_at is null
    returning 1
  )
  select count(*) into v_count from u;
  -- 'paid' = all tickets of this token that are paid (idempotent: still correct if an earlier reply was lost)
  select count(*) into v_paid from public.wasteland_fp_tickets
  where claim_token = p_claim_token and paid_at is not null;
  return jsonb_build_object('success', true, 'count', v_count, 'paid', v_paid);
end;
$$;
revoke all on function public.wasteland_mark_fp_tickets_paid(uuid) from public, anon, authenticated;
grant execute on function public.wasteland_mark_fp_tickets_paid(uuid) to service_role;

create or replace function public.wasteland_release_fp_tickets(p_claim_token uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_count bigint;
begin
  if p_claim_token is null then
    return jsonb_build_object('success', false, 'error', 'missing_identifier');
  end if;
  with u as (
    update public.wasteland_fp_tickets
    set claim_token = null, claimed_at = null
    where claim_token = p_claim_token and paid_at is null
    returning 1
  )
  select count(*) into v_count from u;
  return jsonb_build_object('success', true, 'count', v_count);
end;
$$;
revoke all on function public.wasteland_release_fp_tickets(uuid) from public, anon, authenticated;
grant execute on function public.wasteland_release_fp_tickets(uuid) to service_role;

commit;
