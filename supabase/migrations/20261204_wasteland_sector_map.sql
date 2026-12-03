-- Rebel Wasteland Stage 3b: server-decided daily sector map + paid sweeps.
-- Target: TEST Supabase project first. Idempotent (safe to re-run).
-- Spec: supabase/STAGE_3B_CONTRACT.md
--
-- !! This migration does NOT change perform_gacha_roll(). The old live site keeps using it until launch.
-- !! It only ADDS new wasteland_* tables and functions.
--
-- Contents
--   1. wasteland_heat_levels       heat 0..5: name, cost, odds (seeded; each row's odds sum to 100)
--   2. wasteland_map_settings      single row: shift_tz (default 'America/Cancun')
--   3. wasteland_daily_maps        one stored layout per shift day (created lazily, then the truth)
--   4. internal helpers (NOT callable by clients):
--        wasteland_map_tz(), wasteland_generate_map_layout(), wasteland_ensure_daily_map(date)
--   5. wasteland_get_daily_map()                          RPC (client grant in the GRANTS file)
--   6. wasteland_sweep(p_target, p_expected_cost)         RPC (client grant in the GRANTS file)
--
-- !! NO CLIENT GRANTS IN THIS FILE. Every object is created locked (revoked from public/anon/authenticated),
-- !! so a stray run on LIVE creates things nobody can call. The client-facing grants and the heat-levels
-- !! read policy live in 20261204b_wasteland_sector_map_GRANTS.sql:
-- !!   TEST: run that file right after this one.
-- !!   LIVE: run it ONLY at the Wasteland 3 launch.
--
-- Ops notes
--   - Re-running this migration RESETS wasteland_heat_levels to the approved values below (upsert).
--     Any manual tuning of costs/odds is overwritten.
--   - Re-running this migration also re-runs its revokes, i.e. it re-locks the RPCs and the heat table.
--     Where the GRANTS file had been applied, run the GRANTS file again afterwards.
--   - Do NOT change wasteland_map_settings.shift_tz mid-day: "today" jumps to the other zone's date at once
--     (a new map may be generated, or yesterday's/tomorrow's row used) and next_shift_at moves. Change it
--     right after a Shift, if ever.
--
-- "Today" = (now() at time zone shift_tz)::date. The Shift (next_shift_at) = next midnight in shift_tz.
--
-- Stored layout shape (wasteland_daily_maps.layout). Costs and odds are NOT stored; both RPCs read them from
-- wasteland_heat_levels by heat, so the displayed cost and the charged cost always agree:
--   { "sectors":   [ { "id", "heat", "quarantined", ["reason_idx", "lifts_idx"] }, ...8 in fixed order ],
--     "anomalies": [ { "id", "heat": 5 }, ...0..2 ] }
--
-- Error codes returned in {success:false, error:'...', map_day}:
--   not_authenticated, player_not_found, unknown_target, quarantined, price_changed (+ cost: real cost),
--   not_enough_rp, no_items
--   (nothing is ever charged on an error)
--
-- Site calls (supabase-js):
--   const { data } = await supabase.rpc('wasteland_get_daily_map')
--   const { data } = await supabase.rpc('wasteland_sweep', { p_target: 'harbor', p_expected_cost: 22 })
--   (p_expected_cost may be omitted/null = no price guard; if given and different from the real cost the
--    sweep returns price_changed with the real cost and charges nothing)
--
-- Rollback: see the commented-out drop block at the bottom of this file.

begin;

set local lock_timeout = '5s';
set local statement_timeout = '60s';

-- ---------------------------------------------------------------------------
-- 1. Heat levels (public info: cost + odds per heat)
-- ---------------------------------------------------------------------------
create table if not exists public.wasteland_heat_levels (
  heat          smallint primary key check (heat between 0 and 5),
  name          text    not null,
  cost          int     not null check (cost > 0),
  pct_legendary numeric not null check (pct_legendary >= 0),
  pct_rare      numeric not null check (pct_rare >= 0),
  pct_uncommon  numeric not null check (pct_uncommon >= 0),
  pct_common    numeric not null check (pct_common >= 0),
  constraint wasteland_heat_levels_pct_sum_100
    check (pct_legendary + pct_rare + pct_uncommon + pct_common = 100)
);

-- Approved table (2026-12-02). Re-running this migration resets the rows to these values.
insert into public.wasteland_heat_levels (heat, name, cost, pct_legendary, pct_rare, pct_uncommon, pct_common) values
  (0, 'Silent',    10,  1,  4, 13, 82),
  (1, 'Ticking',   12,  2,  6, 16, 76),
  (2, 'Crackling', 15,  4,  8, 18, 70),
  (3, 'Hissing',   18,  6, 10, 20, 64),
  (4, 'Screaming', 22,  8, 12, 21, 59),
  (5, 'Redline',   25, 11, 13, 22, 54)
on conflict (heat) do update
  set name          = excluded.name,
      cost          = excluded.cost,
      pct_legendary = excluded.pct_legendary,
      pct_rare      = excluded.pct_rare,
      pct_uncommon  = excluded.pct_uncommon,
      pct_common    = excluded.pct_common;

alter table public.wasteland_heat_levels enable row level security;
revoke all on public.wasteland_heat_levels from anon, authenticated;
-- read policy + grant select for authenticated: see 20261204b_wasteland_sector_map_GRANTS.sql

-- ---------------------------------------------------------------------------
-- 2. Map settings (exactly one row)
-- ---------------------------------------------------------------------------
create table if not exists public.wasteland_map_settings (
  id       boolean primary key default true check (id),   -- only "true" allowed -> at most one row
  shift_tz text not null default 'America/Cancun'
    -- rejects unknown zone names ("time zone ... not recognized")
    check ((timestamptz '2000-01-01 00:00:00+00' at time zone shift_tz) is not null)
);
insert into public.wasteland_map_settings (id, shift_tz)
values (true, 'America/Cancun')
on conflict (id) do nothing;

alter table public.wasteland_map_settings enable row level security;
revoke all on public.wasteland_map_settings from anon, authenticated;
-- no policies: only SECURITY DEFINER functions / service role read it.

-- ---------------------------------------------------------------------------
-- 3. Daily maps (one row per shift day; never readable by clients directly)
-- ---------------------------------------------------------------------------
create table if not exists public.wasteland_daily_maps (
  day        date primary key,
  layout     jsonb not null,
  created_at timestamptz not null default now()
);

alter table public.wasteland_daily_maps enable row level security;
revoke all on public.wasteland_daily_maps from anon, authenticated;
-- no policies on purpose: clients must never read future (or any stored) layouts directly.

-- ---------------------------------------------------------------------------
-- 4. Internal helpers (not granted to clients)
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_map_tz()
returns text
language sql
stable
set search_path = public, pg_temp
as $$
  select coalesce((select s.shift_tz from public.wasteland_map_settings s where s.id), 'America/Cancun');
$$;
revoke all on function public.wasteland_map_tz() from public, anon, authenticated;

-- Random layout (ported from the 3a client generator). Volatile: every call is a new roll.
create or replace function public.wasteland_generate_map_layout()
returns jsonb
language plpgsql
volatile
set search_path = public, pg_temp
as $$
declare
  c_sectors  constant text[] := array['borderline','harbor','industrial','district5','midtown','deep','iris','outlands'];
  c_anoms    constant text[] := array['sinkhole','ghost','bunker','airship'];
  v_order    text[];          -- sectors in random order; the first v_nq are quarantined
  v_nq       int;
  v_heat     int[] := array[]::int[];   -- heat by position in v_order
  v_max_open int := -1;
  v_i        int;
  v_id       text;
  v_r        double precision;
  v_na       int;
  v_sectors  jsonb := '[]'::jsonb;
  v_anoms    jsonb := '[]'::jsonb;
begin
  select array_agg(s order by random()) into v_order from unnest(c_sectors) as s;

  -- 1 or 2 quarantined sectors (50/50)
  v_nq := case when random() < 0.5 then 1 else 2 end;

  -- heat 0..5, skewed slightly low
  for v_i in 1 .. array_length(v_order, 1) loop
    v_heat[v_i] := least(5, floor(power(random(), 1.1::float8) * 6))::int;
    if v_i > v_nq then
      v_max_open := greatest(v_max_open, v_heat[v_i]);
    end if;
  end loop;

  -- at least one NON-quarantined sector with heat >= 4 (v_order is shuffled, so position v_nq+1 is random)
  if v_max_open < 4 then
    v_heat[v_nq + 1] := 4 + floor(random() * 2)::int;
  end if;

  -- emit in the fixed sector order
  foreach v_id in array c_sectors loop
    v_i := array_position(v_order, v_id);
    if v_i <= v_nq then
      v_sectors := v_sectors || jsonb_build_array(jsonb_build_object(
        'id', v_id, 'heat', v_heat[v_i], 'quarantined', true,
        'reason_idx', floor(random() * 100)::int,
        'lifts_idx',  floor(random() * 100)::int));
    else
      v_sectors := v_sectors || jsonb_build_array(jsonb_build_object(
        'id', v_id, 'heat', v_heat[v_i], 'quarantined', false));
    end if;
  end loop;

  -- anomalies: ~67% of days none, ~25% one, ~8% two
  v_r := random();
  v_na := case when v_r < 0.08 then 2 when v_r < 0.33 then 1 else 0 end;
  if v_na > 0 then
    select coalesce(jsonb_agg(jsonb_build_object('id', x.a, 'heat', 5) order by array_position(c_anoms, x.a)), '[]'::jsonb)
      into v_anoms
    from (select a from unnest(c_anoms) as a order by random() limit v_na) x;
  end if;

  return jsonb_build_object('sectors', v_sectors, 'anomalies', v_anoms);
end;
$$;
revoke all on function public.wasteland_generate_map_layout() from public, anon, authenticated;

-- Returns the stored layout for p_day, creating it once if missing.
-- Race-safe: two concurrent first calls both INSERT ... ON CONFLICT DO NOTHING; the loser waits for the
-- winner's commit, inserts nothing, and the following SELECT (new snapshot in READ COMMITTED) reads the
-- winner's row. Both callers therefore return the same layout.
create or replace function public.wasteland_ensure_daily_map(p_day date)
returns jsonb
language plpgsql
volatile
set search_path = public, pg_temp
as $$
declare
  v_layout jsonb;
begin
  select m.layout into v_layout from public.wasteland_daily_maps m where m.day = p_day;
  if found then
    return v_layout;
  end if;

  insert into public.wasteland_daily_maps (day, layout)
  values (p_day, public.wasteland_generate_map_layout())
  on conflict (day) do nothing;

  select m.layout into v_layout from public.wasteland_daily_maps m where m.day = p_day;
  return v_layout;
end;
$$;
revoke all on function public.wasteland_ensure_daily_map(date) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5. RPC: today's map
-- ---------------------------------------------------------------------------
create or replace function public.wasteland_get_daily_map()
returns jsonb
language plpgsql
volatile            -- may create today's row
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid       uuid := auth.uid();
  v_tz        text := public.wasteland_map_tz();
  v_day       date;
  v_next      timestamptz;
  v_layout    jsonb;
  v_sectors   jsonb;
  v_anoms     jsonb;
  v_levels    jsonb;
begin
  v_day  := (now() at time zone v_tz)::date;
  v_next := ((v_day + 1)::timestamp at time zone v_tz);

  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_authenticated', 'map_day', v_day);
  end if;

  v_layout := public.wasteland_ensure_daily_map(v_day);

  select coalesce(jsonb_agg(
           case when coalesce((e.elem->>'quarantined')::boolean, false) then
             jsonb_build_object('id', e.elem->>'id', 'heat', (e.elem->>'heat')::int, 'cost', h.cost,
                                'quarantined', true,
                                'reason_idx', (e.elem->>'reason_idx')::int,
                                'lifts_idx',  (e.elem->>'lifts_idx')::int)
           else
             jsonb_build_object('id', e.elem->>'id', 'heat', (e.elem->>'heat')::int, 'cost', h.cost,
                                'quarantined', false)
           end
           order by e.ord), '[]'::jsonb)
    into v_sectors
  from jsonb_array_elements(v_layout->'sectors') with ordinality as e(elem, ord)
  left join public.wasteland_heat_levels h on h.heat = (e.elem->>'heat')::int;

  select coalesce(jsonb_agg(
           jsonb_build_object('id', e.elem->>'id',
                              'heat', coalesce((e.elem->>'heat')::int, 5),
                              'cost', h.cost)
           order by e.ord), '[]'::jsonb)
    into v_anoms
  from jsonb_array_elements(coalesce(v_layout->'anomalies', '[]'::jsonb)) with ordinality as e(elem, ord)
  left join public.wasteland_heat_levels h on h.heat = coalesce((e.elem->>'heat')::int, 5);

  select coalesce(jsonb_agg(
           jsonb_build_object('heat', hl.heat, 'name', hl.name, 'cost', hl.cost,
                              'odds', jsonb_build_object('legendary', hl.pct_legendary,
                                                         'rare',      hl.pct_rare,
                                                         'uncommon',  hl.pct_uncommon,
                                                         'common',    hl.pct_common))
           order by hl.heat), '[]'::jsonb)
    into v_levels
  from public.wasteland_heat_levels hl;

  return jsonb_build_object(
    'success',       true,
    'day',           v_day,
    'next_shift_at', to_char(v_next at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'sectors',       v_sectors,
    'anomalies',     v_anoms,
    'heat_levels',   v_levels
  );
end;
$$;
revoke all on function public.wasteland_get_daily_map() from public, anon, authenticated;
-- grant execute to authenticated: see 20261204b_wasteland_sector_map_GRANTS.sql

-- ---------------------------------------------------------------------------
-- 6. RPC: sweep a sector / anomaly on today's map
-- ---------------------------------------------------------------------------
-- old one-argument signature (from an earlier draft of this file), if present
drop function if exists public.wasteland_sweep(text);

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
  );
end;
$$;
revoke all on function public.wasteland_sweep(text, int) from public, anon, authenticated;
-- grant execute to authenticated: see 20261204b_wasteland_sector_map_GRANTS.sql

commit;

-- ---------------------------------------------------------------------------
-- ROLLBACK (manual; run only if you want to remove Stage 3b completely).
-- Does not touch perform_gacha_roll, collectibles, players or player_inventory.
-- ---------------------------------------------------------------------------
-- begin;
-- drop function if exists public.wasteland_sweep(text, int);
-- drop function if exists public.wasteland_sweep(text);
-- drop function if exists public.wasteland_get_daily_map();
-- drop function if exists public.wasteland_ensure_daily_map(date);
-- drop function if exists public.wasteland_generate_map_layout();
-- drop function if exists public.wasteland_map_tz();
-- drop table if exists public.wasteland_daily_maps;
-- drop table if exists public.wasteland_map_settings;
-- drop table if exists public.wasteland_heat_levels;
-- commit;
