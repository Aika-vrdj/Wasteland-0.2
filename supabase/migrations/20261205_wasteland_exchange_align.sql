-- Rebel Wasteland Stage 4: Exchange aligned with The Shift, price/rate/item guards, batched bot claims.
-- Target: TEST Supabase project first. Idempotent (safe to re-run).
-- REQUIRES 20261202_wasteland_exchange.sql and 20261204_wasteland_sector_map.sql (uses wasteland_map_tz());
-- a preflight below stops with a clear error if either is missing.
--
-- !! NO CLIENT GRANTS IN THIS FILE. Every client-facing Exchange object is (re-)locked here: revoked from
-- !! public/anon/authenticated, tables included. The client grants live in 20261205b_wasteland_exchange_GRANTS.sql:
-- !!   TEST: run that file right after this one.
-- !!   LIVE: run it ONLY at the Wasteland 3 launch.
-- !! Bot functions (claim / mark paid / release) keep their service_role grant (granted in 20261202).
--
-- Contents
--   0. preflight
--   1. wasteland_today()                    now the shift day (was the UTC date); still internal
--   2. wasteland_exchange_settings.max_fp_per_trade   int not null default 5000, 1..5000
--   3. wasteland_get_exchange_info()        RPC
--   4. wasteland_exchange_rp_for_fp(p_fp int, p_expected_rp_per_fp int default null)
--        replaces (int): per-trade max from settings, rate guard, daily cap counted per shift day
--   5. wasteland_hand_over_daily_request(p_item_id text default null)
--        replaces (): item guard
--   6. wasteland_claim_fp_tickets(text)     same signature + response shape; claims in batches of <= 5000 FP
--   7. lock client access (revoke-only)
--
-- Day boundary (section 1): everything that uses wasteland_today() (daily request item, hand-in
-- "already_done", hand-over, daily FP cap) now rolls over at The Shift (midnight in wasteland_map_settings.shift_tz,
-- default America/Cancun) instead of UTC midnight.
--   - Hand-ins already recorded under a UTC day stay valid as they are (rows keep their stored day).
--   - On the day of switching, a player who handed in after 19:00 Cancun time (= after UTC midnight, stored
--     under the NEXT UTC date) may see the request offered again for the current Cancun day. Accepted.
--   - The daily FP cap counts tickets by (created_at at time zone wasteland_map_tz())::date = wasteland_today(),
--     i.e. the same window. (daily_cap_fp stays NULL = no cap, Aika's decision; the code path is kept correct.)
--
-- Payout cap (sections 2, 4, 6): Pizza Brain (Streambrain/wasteland_mail.py) never auto-credits a claim above
-- MAX_CLAIM_FP = 5000; it releases it for hand review. Because a claim used to sum ALL unpaid tickets, one
-- big backlog would be stuck forever. Now:
--   - one trade is at most max_fp_per_trade FP (default 5000, check 1..5000), so no new ticket exceeds 5000;
--   - wasteland_claim_fp_tickets takes the oldest unpaid tickets in id order and stops BEFORE the running total
--     would exceed 5000 (always at least the first ticket). The rest is paid on the player's next chat.
--   Keep c_max_claim_fp in section 6 equal to MAX_CLAIM_FP in wasteland_mail.py.
--   A legacy ticket above 5000 (only possible from before this file) is still claimed alone and refused by
--   Pizza Brain: hand review, as before.
--
-- Error codes added: rate_changed (+ rp_per_fp), request_changed (+ day).
--   rate_changed:    p_expected_rp_per_fp given and different from the real rate; checked before charging.
--   request_changed: p_item_id given and different from today's requested item; checked before any change.
--   invalid_amount now means p_fp < 1 or p_fp > max_fp_per_trade.
--
-- wasteland_get_exchange_info() returns (authenticated, once 20261205b is applied):
--   { success: true, rp_per_fp, daily_cap_fp (null = no cap), max_fp_per_trade, day,
--     next_reset_at ('YYYY-MM-DDTHH:MI:SSZ', UTC; same formula as next_shift_at in wasteland_get_daily_map) }
--   or { success:false, error:'not_authenticated' }.
--
-- Re-running notes:
--   - Re-running THIS file re-locks client access: run 20261205b again afterwards where it had been applied.
--   - Re-running 20261202 AFTER this file re-creates the old signatures exchange_rp_for_fp(int) and
--     hand_over_daily_request() next to the new ones (ambiguous calls!) and reverts wasteland_today() and the
--     claim function. If you ever re-run 20261202, re-run this file (and 20261205b) right after it.
--
-- Rollback (manual; afterwards re-run 20261202_wasteland_exchange.sql to restore its versions):
--   begin;
--   drop function if exists public.wasteland_get_exchange_info();
--   drop function if exists public.wasteland_exchange_rp_for_fp(int, int);
--   drop function if exists public.wasteland_hand_over_daily_request(text);
--   alter table public.wasteland_exchange_settings drop column if exists max_fp_per_trade;
--   commit;

begin;

set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ---------------------------------------------------------------------------
-- 0. Preflight
-- ---------------------------------------------------------------------------
do $$
begin
  if to_regprocedure('public.wasteland_map_tz()') is null then
    raise exception 'Run 20261204_wasteland_sector_map.sql first: public.wasteland_map_tz() does not exist';
  end if;
  if to_regprocedure('public.wasteland_today()') is null
     or to_regclass('public.wasteland_exchange_settings') is null
     or to_regclass('public.wasteland_fp_tickets') is null then
    raise exception 'Run 20261202_wasteland_exchange.sql first: wasteland_today() / exchange tables missing';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 1. Exchange day = shift day
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_today()
returns date
language sql
stable
set search_path = public, pg_temp
as $$
  -- DAY BOUNDARY: The Shift (midnight in wasteland_map_settings.shift_tz, default America/Cancun).
  select (now() at time zone public.wasteland_map_tz())::date;
$$;
revoke all on function public.wasteland_today() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Per-trade maximum (payout safety: no ticket above Pizza Brain's 5000 FP claim cap)
-- ---------------------------------------------------------------------------
alter table public.wasteland_exchange_settings
  add column if not exists max_fp_per_trade int not null default 5000
    check (max_fp_per_trade between 1 and 5000);

-- ---------------------------------------------------------------------------
-- 3. Exchange info
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_get_exchange_info()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid   uuid := auth.uid();
  v_tz    text := public.wasteland_map_tz();
  v_day   date;
  v_next  timestamptz;
  v_ratio int;
  v_cap   int;
  v_max   int;
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_authenticated');
  end if;

  v_day  := public.wasteland_today();
  v_next := ((v_day + 1)::timestamp at time zone v_tz);

  select s.rp_per_fp, s.daily_cap_fp, s.max_fp_per_trade into v_ratio, v_cap, v_max
  from public.wasteland_exchange_settings s where s.id;

  return jsonb_build_object(
    'success',          true,
    'rp_per_fp',        coalesce(v_ratio, 100),   -- same fallbacks as wasteland_exchange_rp_for_fp
    'daily_cap_fp',     v_cap,                    -- null = no cap
    'max_fp_per_trade', coalesce(v_max, 5000),
    'day',              v_day,
    'next_reset_at',    to_char(v_next at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')
  );
end;
$$;
revoke all on function public.wasteland_get_exchange_info() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Exchange RP -> FP (replaces the one-argument version)
-- ---------------------------------------------------------------------------
-- Changes vs 20261202: max per trade from settings (was hard-coded 10000), rate guard, settings read before the
-- player lock (read-only, needed for the amount check), daily cap counted per shift day. Rest identical.
drop function if exists public.wasteland_exchange_rp_for_fp(int);

create or replace function public.wasteland_exchange_rp_for_fp(p_fp int, p_expected_rp_per_fp int default null)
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
  v_max       int;
  v_bought    int;
  v_cost      int;
  v_ticket    bigint;
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_authenticated');
  end if;

  select s.rp_per_fp, s.daily_cap_fp, s.max_fp_per_trade into v_ratio, v_cap, v_max
  from public.wasteland_exchange_settings s where s.id;
  v_ratio := coalesce(v_ratio, 100);
  v_max   := coalesce(v_max, 5000);

  if p_fp is null or p_fp < 1 or p_fp > v_max then
    return jsonb_build_object('success', false, 'error', 'invalid_amount');
  end if;

  -- rate guard: the client says which rate it showed; refuse if stale (nothing charged)
  if p_expected_rp_per_fp is not null and p_expected_rp_per_fp <> v_ratio then
    return jsonb_build_object('success', false, 'error', 'rate_changed', 'rp_per_fp', v_ratio);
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

  v_cost := p_fp * v_ratio;

  if coalesce(v_rp, 0) < v_cost then
    return jsonb_build_object('success', false, 'error', 'insufficient_rp',
                              'needed', v_cost, 'rebel_points', coalesce(v_rp, 0));
  end if;

  if v_cap is not null then
    select coalesce(sum(fp), 0) into v_bought
    from public.wasteland_fp_tickets
    where player_id = v_uid and source = 'exchange'
      and (created_at at time zone public.wasteland_map_tz())::date = public.wasteland_today();   -- shift day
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
revoke all on function public.wasteland_exchange_rp_for_fp(int, int) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5. Hand over today's requested item (replaces the zero-argument version)
-- ---------------------------------------------------------------------------
-- Change vs 20261202: optional item guard checked before anything else is touched. Rest identical.
drop function if exists public.wasteland_hand_over_daily_request();

create or replace function public.wasteland_hand_over_daily_request(p_item_id text default null)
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

  v_item := public.wasteland_daily_item(v_day);

  -- item guard: the client says which request it showed; refuse if the day's request is a different one
  if p_item_id is not null and v_item.id is not null and p_item_id is distinct from v_item.id then
    return jsonb_build_object('success', false, 'error', 'request_changed', 'day', v_day);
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
revoke all on function public.wasteland_hand_over_daily_request(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 6. Bot claim in batches of <= 5000 FP (SERVICE ROLE ONLY; signature + response shape unchanged)
-- ---------------------------------------------------------------------------
-- Change vs 20261202: of the claimable tickets (oldest first), only the longest prefix whose running total is
-- <= c_max_claim_fp is claimed; the first ticket is always taken. Response keys unchanged:
--   success, claim_token (null when count = 0), total_fp, count, ticket_ids, tickets [{id, fp}], kick_username
create or replace function public.wasteland_claim_fp_tickets(p_kick_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  c_max_claim_fp constant int := 5000;   -- = MAX_CLAIM_FP in Streambrain/wasteland_mail.py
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
    select id, fp
    from public.wasteland_fp_tickets
    where player_id = v_player_id
      and paid_at is null
      and (claim_token is null or claimed_at < now() - interval '1 hour')
    order by id
    for update skip locked
  ), run as (
    select id,
           sum(fp) over (order by id rows between unbounded preceding and current row) as running,
           row_number() over (order by id) as rn
    from cand
  ), pick as (
    -- fp > 0 (check constraint), so running only grows: this is a prefix, stopping before the total
    -- would exceed the cap; rn = 1 guarantees progress
    select id from run where rn = 1 or running <= c_max_claim_fp
  ), upd as (
    update public.wasteland_fp_tickets t
    set claim_token = v_token, claimed_at = now()
    from pick
    where t.id = pick.id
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

-- ---------------------------------------------------------------------------
-- 7. Lock all client access to the Exchange (opened again by 20261205b at launch)
-- ---------------------------------------------------------------------------
-- RLS read-own policies on wasteland_fp_tickets / wasteland_daily_handins stay as created in 20261202: without
-- the table grant they give nobody access.
revoke all on public.wasteland_fp_tickets    from anon, authenticated;
revoke all on public.wasteland_daily_handins from anon, authenticated;
revoke all on function public.wasteland_get_daily_request() from public, anon, authenticated;
revoke all on function public.wasteland_get_my_pending_fp() from public, anon, authenticated;

commit;
