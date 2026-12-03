-- Test for 20261204_wasteland_sector_map.sql.
-- TEST PROJECT ONLY - NEVER run this against the live project.
-- Order, in the TEST project's SQL editor:
--   1. supabase/migrations/20261204_wasteland_sector_map.sql
--   2. supabase/migrations/20261204b_wasteland_sector_map_GRANTS.sql
--   3. this test
-- (Without step 2 the permission section fails: authenticated cannot read heat levels / call the RPCs.)
-- The script ends by raising an exception on purpose, which rolls back EVERYTHING (nothing is left behind,
-- including the forced map layout and any map row created while testing).
-- A red error reading "ALL TESTS PASSED (rolled back)" means SUCCESS.
-- Any other error message names the failing step.
--
-- now() is fixed for the whole transaction, so "today" cannot change while this runs.

do $$
declare
  u_a        uuid := gen_random_uuid();   -- main sweeper, owns 1 of every active item
  u_fresh    uuid := gen_random_uuid();   -- empty inventory (insert path)
  u_stats    uuid := gen_random_uuid();   -- 2000 Redline sweeps
  c_sectors  constant text[] := array['borderline','harbor','industrial','district5','midtown','deep','iris','outlands'];
  c_anoms    constant text[] := array['sinkhole','ghost','bunker','airship'];
  v_tz       text;
  v_day      date;
  v_next     timestamptz;
  v_l        jsonb;
  r          jsonb;
  r2         jsonb;
  v_target   text;
  v_item     text;
  v_rarity   text;
  v_n        int;
  v_n2       int;
  v_cnt      int;
  v_distinct int;
  v_badid    int;
  v_badheat  int;
  v_quar     int;
  v_hot      int;
  v_badidx   int;
  v_q2_days  int := 0;
  v_an_days  int := 0;
  v_an2_days int := 0;
  v_rp       int;
  v_xp       int;
  v_level    int;
  v_exp_xp   int;
  v_exp_lvl  int;
  v_gain     int;
  v_need     int;
  v_rows     int;
  v_units    bigint;
  v_units2   bigint;
  v_active   text[];
  v_leg      int := 0;
  v_com      int := 0;
  v_ok       int := 0;
begin
  -- TEST-PROJECT GUARD: TestScav's id exists only on wasteland-test. Anywhere else, stop before touching anything.
  if not exists (select 1 from auth.users where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a') then
    raise exception 'STOPPED: this is not the wasteland-test project. Nothing was changed.';
  end if;

  -- ---------------------------------------------------------------- fixtures
  assert (select count(distinct rarity) from public.collectibles where is_active is true) = 4,
    'fixture: need at least one is_active collectible of EACH rarity (common, uncommon, rare, legendary)';

  insert into auth.users (id, email)
  select x, 'map-' || x || '@test.invalid' from unnest(array[u_a, u_fresh, u_stats]) as x;
  assert (select count(*) from public.players where id in (u_a, u_fresh, u_stats)) = 3,
    'fixture: handle_new_user did not create players';

  select shift_tz into v_tz from public.wasteland_map_settings where id;
  assert v_tz = 'America/Cancun', 'FAIL: shift_tz should default to America/Cancun, is ' || coalesce(v_tz, 'NULL');
  v_day  := (now() at time zone v_tz)::date;
  v_next := ((v_day + 1)::timestamp at time zone v_tz);
  raise notice 'fixtures ok (day %, next shift %)', v_day, v_next;

  -- ================================================================ 1. heat table
  assert (select count(*) from public.wasteland_heat_levels) = 6, 'FAIL: heat table should have 6 rows';
  assert not exists (select 1 from public.wasteland_heat_levels
                     where pct_legendary + pct_rare + pct_uncommon + pct_common <> 100),
    'FAIL: a heat row does not sum to 100';
  assert (select array_agg(cost order by heat) from public.wasteland_heat_levels) = array[10,12,15,18,22,25],
    'FAIL: heat costs should be 10/12/15/18/22/25';
  assert (select string_agg(format('%s|%s|%s|%s|%s|%s|%s', heat, name, cost,
                                   pct_legendary, pct_rare, pct_uncommon, pct_common), ';' order by heat)
          from public.wasteland_heat_levels)
         = '0|Silent|10|1|4|13|82;1|Ticking|12|2|6|16|76;2|Crackling|15|4|8|18|70;'
           '3|Hissing|18|6|10|20|64;4|Screaming|22|8|12|21|59;5|Redline|25|11|13|22|54',
    'FAIL: heat table differs from the approved contract table';
  begin
    update public.wasteland_heat_levels set pct_common = pct_common + 1 where heat = 0;
    raise exception 'FAIL: heat row summing to 101 was accepted';
  exception when check_violation then
    raise notice 'PASS heat check constraint rejects sums <> 100';
  end;
  begin
    insert into public.wasteland_heat_levels values (6, 'Too hot', 30, 25, 25, 25, 25);
    raise exception 'FAIL: heat 6 was accepted';
  exception when check_violation then
    raise notice 'PASS heat must be 0..5';
  end;
  raise notice 'PASS heat table: 6 rows, sums 100, costs 10/12/15/18/22/25, exact contract values';

  -- ================================================================ 2. settings: single row, valid tz
  begin
    insert into public.wasteland_map_settings (id, shift_tz) values (false, 'UTC');
    raise exception 'FAIL: second settings row (id=false) accepted';
  exception when check_violation then null;
  end;
  begin
    insert into public.wasteland_map_settings (id, shift_tz) values (true, 'UTC');
    raise exception 'FAIL: duplicate settings row accepted';
  exception when unique_violation then null;
  end;
  begin
    update public.wasteland_map_settings set shift_tz = 'Mars/Olympus_Mons' where id;
    raise exception 'FAIL: invalid shift_tz accepted';
  exception when others then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
  assert (select count(*) from public.wasteland_map_settings) = 1, 'FAIL: settings must have exactly one row';
  raise notice 'PASS settings single row, invalid time zone rejected';

  -- ================================================================ 3. permissions
  set local role anon;
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  begin
    perform public.wasteland_get_daily_map();
    raise exception 'FAIL: anon could call wasteland_get_daily_map';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.wasteland_sweep('harbor');
    raise exception 'FAIL: anon could call wasteland_sweep';
  exception when insufficient_privilege then null;
  end;
  begin
    perform 1 from public.wasteland_daily_maps limit 1;
    raise exception 'FAIL: anon could read wasteland_daily_maps';
  exception when insufficient_privilege then null;
  end;
  reset role;
  raise notice 'PASS anon rejected (both RPCs, daily maps table)';

  assert to_regprocedure('public.wasteland_sweep(text)') is null
     and to_regprocedure('public.wasteland_sweep(text, integer)') is not null,
    'FAIL: wasteland_sweep should exist only as (text, int)';

  -- authenticated but no user id
  set local role authenticated;
  perform set_config('request.jwt.claims', '{"role":"authenticated"}', true);
  r := public.wasteland_get_daily_map();
  assert r->>'error' = 'not_authenticated', 'FAIL: get_daily_map without uid: ' || r::text;
  r := public.wasteland_sweep('harbor');
  assert r->>'error' = 'not_authenticated' and not (r->>'success')::boolean, 'FAIL: sweep without uid: ' || r::text;

  -- real player: may read heat levels, nothing else directly
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  assert (select count(*) from public.wasteland_heat_levels) = 6, 'FAIL: authenticated cannot read heat levels';
  begin
    perform 1 from public.wasteland_daily_maps limit 1;
    raise exception 'FAIL: authenticated could read wasteland_daily_maps (future maps would leak)';
  exception when insufficient_privilege then null;
  end;
  begin
    perform 1 from public.wasteland_map_settings limit 1;
    raise exception 'FAIL: authenticated could read wasteland_map_settings';
  exception when insufficient_privilege then null;
  end;
  begin
    update public.wasteland_heat_levels set cost = 1 where heat = 5;
    raise exception 'FAIL: authenticated could update heat levels';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.wasteland_generate_map_layout();
    raise exception 'FAIL: authenticated could call wasteland_generate_map_layout';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.wasteland_ensure_daily_map(v_day + 1);
    raise exception 'FAIL: authenticated could call wasteland_ensure_daily_map';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.wasteland_map_tz();
    raise exception 'FAIL: authenticated could call wasteland_map_tz';
  exception when insufficient_privilege then null;
  end;
  reset role;
  raise notice 'PASS not_authenticated; authenticated reads heat levels only; helpers + tables closed';

  -- ================================================================ 4. generator properties (500 layouts)
  for i in 1 .. 500 loop
    v_l := public.wasteland_generate_map_layout();

    select count(*), count(distinct t.e->>'id'),
           count(*) filter (where (t.e->>'id') <> all (c_sectors)),
           count(*) filter (where not coalesce((t.e->>'heat')::int between 0 and 5, false)),
           count(*) filter (where (t.e->>'quarantined')::boolean),
           count(*) filter (where not (t.e->>'quarantined')::boolean and (t.e->>'heat')::int >= 4),
           count(*) filter (where (t.e->>'quarantined')::boolean
                              and not coalesce((t.e->>'reason_idx')::int between 0 and 99
                                           and (t.e->>'lifts_idx')::int between 0 and 99, false))
      into v_cnt, v_distinct, v_badid, v_badheat, v_quar, v_hot, v_badidx
    from jsonb_array_elements(v_l->'sectors') as t(e);

    if v_cnt <> 8 or v_distinct <> 8 or v_badid <> 0 or v_badheat <> 0 or v_quar not between 1 and 2
       or v_hot < 1 or v_badidx <> 0 then
      raise exception 'FAIL: generated layout breaks a sector rule (n % distinct % badid % badheat % quar % hot % badidx %): %',
        v_cnt, v_distinct, v_badid, v_badheat, v_quar, v_hot, v_badidx, v_l::text;
    end if;
    if v_quar = 2 then v_q2_days := v_q2_days + 1; end if;

    select count(*), count(distinct t.e->>'id'),
           count(*) filter (where (t.e->>'id') <> all (c_anoms)),
           count(*) filter (where (t.e->>'heat')::int is distinct from 5)
      into v_cnt, v_distinct, v_badid, v_badheat
    from jsonb_array_elements(v_l->'anomalies') as t(e);

    if v_cnt > 2 or v_distinct <> v_cnt or v_badid <> 0 or v_badheat <> 0 then
      raise exception 'FAIL: generated layout breaks an anomaly rule: %', v_l::text;
    end if;
    if v_cnt >= 1 then v_an_days := v_an_days + 1; end if;
    if v_cnt = 2 then v_an2_days := v_an2_days + 1; end if;
  end loop;
  -- expected: 2 quarantined ~50%, any anomaly ~33%, two anomalies ~8% (bounds are ~5 standard deviations)
  assert v_q2_days between 190 and 310, 'FAIL: 2-quarantine days ' || v_q2_days || '/500 (expected ~250)';
  assert v_an_days between 100 and 230, 'FAIL: anomaly days ' || v_an_days || '/500 (expected ~165)';
  assert v_an2_days between 10 and 75,  'FAIL: two-anomaly days ' || v_an2_days || '/500 (expected ~40)';
  raise notice 'PASS generator x500 (2-quarantine days %, anomaly days %, two-anomaly days %)',
    v_q2_days, v_an_days, v_an2_days;

  -- ensure helper keeps an existing row (the ON CONFLICT / re-read path)
  insert into public.wasteland_daily_maps (day, layout)
  values (v_day + 30, '{"sectors":[],"anomalies":[],"sentinel":true}'::jsonb)
  on conflict (day) do update set layout = excluded.layout;
  v_l := public.wasteland_ensure_daily_map(v_day + 30);
  assert (v_l->>'sentinel')::boolean, 'FAIL: ensure_daily_map replaced an existing layout: ' || v_l::text;
  raise notice 'PASS ensure_daily_map returns the stored row when one exists';

  -- ================================================================ 5. get_daily_map
  delete from public.wasteland_daily_maps where day = v_day;   -- prove lazy creation (rolled back)

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r  := public.wasteland_get_daily_map();
  r2 := public.wasteland_get_daily_map();
  reset role;

  assert (r->>'success')::boolean, 'FAIL: get_daily_map failed: ' || r::text;
  assert r ?& array['day','next_shift_at','sectors','anomalies','heat_levels'], 'FAIL: map keys missing: ' || r::text;
  assert (select count(*) from public.wasteland_daily_maps where day = v_day) = 1,
    'FAIL: first call of the day did not store a map row';
  assert r->'sectors' = r2->'sectors' and r->'anomalies' = r2->'anomalies' and r->>'day' = r2->>'day',
    'FAIL: two calls on the same day returned different layouts';
  assert r->>'day' = v_day::text, 'FAIL: day should be ' || v_day || ', got ' || (r->>'day');
  assert (r->>'next_shift_at')::timestamptz = v_next,
    'FAIL: next_shift_at should be ' || v_next || ', got ' || (r->>'next_shift_at');
  assert (r->>'next_shift_at') like '____-__-__T__:__:__Z', 'FAIL: next_shift_at format: ' || (r->>'next_shift_at');
  assert v_next > now() and v_next <= now() + interval '25 hours', 'FAIL: next_shift_at not within the next day';

  select count(*), count(distinct t.e->>'id'),
         count(*) filter (where (t.e->>'id') <> all (c_sectors)),
         count(*) filter (where not coalesce((t.e->>'heat')::int between 0 and 5, false)
                             or h.cost is distinct from (t.e->>'cost')::int),
         count(*) filter (where (t.e->>'quarantined')::boolean),
         count(*) filter (where not (t.e->>'quarantined')::boolean and (t.e->>'heat')::int >= 4),
         count(*) filter (where (t.e->>'quarantined')::boolean
                            and not coalesce((t.e->>'reason_idx')::int between 0 and 99
                                         and (t.e->>'lifts_idx')::int between 0 and 99, false))
    into v_cnt, v_distinct, v_badid, v_badheat, v_quar, v_hot, v_badidx
  from jsonb_array_elements(r->'sectors') as t(e)
  left join public.wasteland_heat_levels h on h.heat = (t.e->>'heat')::int;
  assert v_cnt = 8 and v_distinct = 8 and v_badid = 0, 'FAIL: map must list the 8 sectors once each: ' || r::text;
  assert v_badheat = 0, 'FAIL: sector heat/cost invalid: ' || r::text;
  assert v_quar between 1 and 2, 'FAIL: expected 1-2 quarantined sectors: ' || r::text;
  assert v_hot >= 1, 'FAIL: expected a non-quarantined sector with heat >= 4: ' || r::text;
  assert v_badidx = 0, 'FAIL: quarantined sector without valid reason_idx/lifts_idx: ' || r::text;

  select count(*), count(distinct t.e->>'id'),
         count(*) filter (where (t.e->>'id') <> all (c_anoms)),
         count(*) filter (where (t.e->>'heat')::int is distinct from 5 or (t.e->>'cost')::int is distinct from 25)
    into v_cnt, v_distinct, v_badid, v_badheat
  from jsonb_array_elements(r->'anomalies') as t(e);
  assert v_cnt between 0 and 2 and v_distinct = v_cnt and v_badid = 0 and v_badheat = 0,
    'FAIL: anomalies must be 0-2 distinct known ids at heat 5 / cost 25: ' || r::text;

  assert jsonb_array_length(r->'heat_levels') = 6, 'FAIL: heat_levels should list 6 levels';
  assert r->'heat_levels'->0 = '{"heat":0,"name":"Silent","cost":10,"odds":{"legendary":1,"rare":4,"uncommon":13,"common":82}}'::jsonb,
    'FAIL: heat_levels[0] shape: ' || (r->'heat_levels'->0)::text;
  assert r->'heat_levels'->5 = '{"heat":5,"name":"Redline","cost":25,"odds":{"legendary":11,"rare":13,"uncommon":22,"common":54}}'::jsonb,
    'FAIL: heat_levels[5] shape: ' || (r->'heat_levels'->5)::text;
  raise notice 'PASS get_daily_map: lazy create, stable on repeat, 8 sectors, 1-2 quarantined, hot sector, anomalies ok';

  -- sweep also creates the day's map if nobody opened it yet (and charges nothing on an error)
  delete from public.wasteland_daily_maps where day = v_day;
  select rebel_points into v_rp from public.players where id = u_a;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_sweep('nowhere');
  reset role;
  assert r->>'error' = 'unknown_target' and r->>'map_day' = v_day::text, 'FAIL: sweep nowhere: ' || r::text;
  assert (select count(*) from public.wasteland_daily_maps where day = v_day) = 1, 'FAIL: sweep did not create the day map';
  assert (select rebel_points from public.players where id = u_a) = v_rp, 'FAIL: error path charged RP';
  raise notice 'PASS sweep creates the day map when missing';

  -- ================================================================ 6. force a known layout for today
  update public.wasteland_daily_maps
     set layout = '{"sectors":[
        {"id":"borderline","heat":0,"quarantined":false},
        {"id":"harbor","heat":4,"quarantined":false},
        {"id":"industrial","heat":1,"quarantined":false},
        {"id":"district5","heat":2,"quarantined":true,"reason_idx":37,"lifts_idx":81},
        {"id":"midtown","heat":3,"quarantined":false},
        {"id":"deep","heat":5,"quarantined":false},
        {"id":"iris","heat":2,"quarantined":true,"reason_idx":5,"lifts_idx":6},
        {"id":"outlands","heat":0,"quarantined":false}],
        "anomalies":[{"id":"ghost","heat":5}]}'::jsonb
   where day = v_day;
  assert found, 'FAIL: could not force today''s layout';

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_get_daily_map();
  reset role;
  assert r->'sectors'->1 = '{"id":"harbor","heat":4,"cost":22,"quarantined":false}'::jsonb,
    'FAIL: forced harbor not reflected: ' || (r->'sectors'->1)::text;
  assert r->'sectors'->3 = '{"id":"district5","heat":2,"cost":15,"quarantined":true,"reason_idx":37,"lifts_idx":81}'::jsonb,
    'FAIL: forced district5 not reflected: ' || (r->'sectors'->3)::text;
  assert r->'anomalies' = '[{"id":"ghost","heat":5,"cost":25}]'::jsonb, 'FAIL: forced anomalies: ' || (r->'anomalies')::text;
  raise notice 'PASS forced layout is what get_daily_map returns';

  -- ================================================================ 7. sweep: success (upsert path)
  insert into public.player_inventory (player_id, collectible_id, quantity)
  select u_a, id, 1 from public.collectibles where is_active = true;
  perform set_config('rebel.trusted_write', 'on', true);
  update public.players set rebel_points = 1000, xp = 99, level = 1 where id = u_a;
  perform set_config('rebel.trusted_write', 'off', true);
  select count(*), sum(quantity) into v_rows, v_units from public.player_inventory where player_id = u_a;

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_sweep('harbor');
  reset role;

  assert (r->>'success')::boolean, 'FAIL: harbor sweep failed: ' || r::text;
  assert r ?& array['success','item','target','heat','rp_spent','xp_gained','new_xp','new_level','new_rebel_points','map_day'],
    'FAIL: sweep response keys missing: ' || r::text;
  assert r->'item' ?& array['id','name','description','rarity','type','image_url'], 'FAIL: item keys missing: ' || r::text;
  assert r->>'target' = 'harbor' and (r->>'heat')::int = 4 and (r->>'rp_spent')::int = 22
     and (r->>'new_rebel_points')::int = 978 and r->>'map_day' = v_day::text,
    'FAIL: harbor sweep numbers: ' || r::text;
  v_item := r->'item'->>'id';
  v_rarity := r->'item'->>'rarity';
  assert exists (select 1 from public.collectibles where id = v_item and rarity::text = v_rarity and is_active is true),
    'FAIL: swept item is not an active collectible of the reported rarity: ' || r::text;
  v_gain := case v_rarity when 'legendary' then 20 when 'rare' then 10 when 'uncommon' then 5 else 1 end;
  -- from xp 99 / level 1, any gain (>= 1) levels up once: new_xp = 99 + gain - 100
  assert (r->>'xp_gained')::int = v_gain and (r->>'new_level')::int = 2 and (r->>'new_xp')::int = v_gain - 1,
    'FAIL: XP/level rule (rarity ' || v_rarity || '): ' || r::text;
  select rebel_points, xp, level into v_rp, v_xp, v_level from public.players where id = u_a;
  assert v_rp = 978 and v_xp = v_gain - 1 and v_level = 2,
    'FAIL: players row after sweep: rp ' || v_rp || ' xp ' || v_xp || ' level ' || v_level;
  select count(*), sum(quantity) into v_n, v_units2 from public.player_inventory where player_id = u_a;
  assert v_n = v_rows, 'FAIL: sweep on an owned item added a row (' || v_rows || ' -> ' || v_n || ')';
  assert v_units2 = v_units + 1, 'FAIL: sweep must add exactly 1 unit (' || v_units || ' -> ' || v_units2 || ')';
  assert (select quantity from public.player_inventory where player_id = u_a and collectible_id = v_item) = 2,
    'FAIL: swept item should now have quantity 2';
  assert coalesce(current_setting('rebel.trusted_write', true), '') <> 'on', 'FAIL: sweep left trusted_write on';
  raise notice 'PASS sweep harbor: 22 RP, +1 unit on existing row, XP/level rule (got %, +% xp)', v_rarity, v_gain;

  -- anomaly on the map, with sloppy case/whitespace
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_sweep(' Ghost ');
  reset role;
  assert (r->>'success')::boolean and r->>'target' = 'ghost' and (r->>'heat')::int = 5
     and (r->>'rp_spent')::int = 25 and (r->>'new_rebel_points')::int = 953,
    'FAIL: ghost anomaly sweep: ' || r::text;
  assert (select rebel_points from public.players where id = u_a) = 953, 'FAIL: RP after ghost sweep';
  raise notice 'PASS anomaly sweep (Redline cost 25)';

  -- ================================================================ 7b. price guard (p_expected_cost)
  select rebel_points, xp, level into v_rp, v_xp, v_level from public.players where id = u_a;
  select sum(quantity) into v_units from public.player_inventory where player_id = u_a;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_sweep('harbor', 15);      -- real cost 22
  assert not (r->>'success')::boolean and r->>'error' = 'price_changed'
     and (r->>'cost')::int = 22 and r->>'map_day' = v_day::text,
    'FAIL: wrong expected cost should be price_changed with cost 22: ' || r::text;
  r := public.wasteland_sweep('ghost', 22);       -- real cost 25
  assert r->>'error' = 'price_changed' and (r->>'cost')::int = 25, 'FAIL: ghost price guard: ' || r::text;
  -- stale target wins over price (no cost to report)
  r := public.wasteland_sweep('district5', 15);
  assert r->>'error' = 'quarantined', 'FAIL: quarantined + expected cost should be quarantined: ' || r::text;
  reset role;
  assert (select rebel_points from public.players where id = u_a) = v_rp
     and (select xp from public.players where id = u_a) = v_xp
     and (select level from public.players where id = u_a) = v_level
     and (select sum(quantity) from public.player_inventory where player_id = u_a) = v_units,
    'FAIL: price_changed charged something';

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_sweep('harbor', 22);      -- correct expected cost
  assert (r->>'success')::boolean and (r->>'rp_spent')::int = 22 and (r->>'new_rebel_points')::int = v_rp - 22,
    'FAIL: correct expected cost should succeed: ' || r::text;
  r := public.wasteland_sweep('harbor', null);    -- explicit null = no guard (backwards compatible)
  assert (r->>'success')::boolean and (r->>'new_rebel_points')::int = v_rp - 44,
    'FAIL: null expected cost should succeed: ' || r::text;
  r := public.wasteland_sweep(p_target => 'ghost'); -- named arg, omitted cost (how old clients call it)
  assert (r->>'success')::boolean and (r->>'new_rebel_points')::int = v_rp - 69,
    'FAIL: omitted expected cost should succeed: ' || r::text;
  reset role;
  assert (select rebel_points from public.players where id = u_a) = v_rp - 69, 'FAIL: RP after price-guard sweeps';
  assert (select sum(quantity) from public.player_inventory where player_id = u_a) = v_units + 3,
    'FAIL: units after price-guard sweeps';
  raise notice 'PASS price guard: wrong -> price_changed (nothing charged); correct / null / omitted -> success';

  -- ================================================================ 8. error paths: nothing charged
  select rebel_points, xp, level into v_rp, v_xp, v_level from public.players where id = u_a;
  select sum(quantity) into v_units from public.player_inventory where player_id = u_a;

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  foreach v_target in array array['district5', 'iris'] loop
    r := public.wasteland_sweep(v_target);
    assert not (r->>'success')::boolean and r->>'error' = 'quarantined' and r->>'map_day' = v_day::text,
      'FAIL: quarantined ' || v_target || ': ' || r::text;
  end loop;
  -- unknown ids, an anomaly that is NOT on today's map, empty, null
  foreach v_target in array array['nowhere', 'sinkhole', 'bunker', '', 'harbor2'] loop
    r := public.wasteland_sweep(v_target);
    assert not (r->>'success')::boolean and r->>'error' = 'unknown_target' and r->>'map_day' = v_day::text,
      'FAIL: unknown target ' || quote_literal(v_target) || ': ' || r::text;
  end loop;
  r := public.wasteland_sweep(null);
  assert r->>'error' = 'unknown_target', 'FAIL: null target: ' || r::text;
  reset role;

  assert (select rebel_points from public.players where id = u_a) = v_rp
     and (select xp from public.players where id = u_a) = v_xp
     and (select level from public.players where id = u_a) = v_level,
    'FAIL: an error path changed rp/xp/level';
  assert (select sum(quantity) from public.player_inventory where player_id = u_a) = v_units,
    'FAIL: an error path changed inventory';
  raise notice 'PASS quarantined / unknown_target / off-map anomaly: nothing charged';

  -- not enough RP
  perform set_config('rebel.trusted_write', 'on', true);
  update public.players set rebel_points = 21 where id = u_a;
  perform set_config('rebel.trusted_write', 'off', true);
  select xp, level into v_xp, v_level from public.players where id = u_a;

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_sweep('harbor');   -- 22
  assert not (r->>'success')::boolean and r->>'error' = 'not_enough_rp' and r->>'map_day' = v_day::text,
    'FAIL: 21 RP vs 22 should be not_enough_rp: ' || r::text;
  r := public.wasteland_sweep('ghost');    -- 25
  assert r->>'error' = 'not_enough_rp', 'FAIL: 21 RP vs 25 should be not_enough_rp: ' || r::text;
  reset role;
  assert (select rebel_points from public.players where id = u_a) = 21, 'FAIL: not_enough_rp charged RP';
  assert (select sum(quantity) from public.player_inventory where player_id = u_a) = v_units,
    'FAIL: not_enough_rp changed inventory';

  -- cheaper sector still works with the same 21 RP, XP follows the loop rule
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_sweep('borderline');   -- heat 0, cost 10
  reset role;
  assert (r->>'success')::boolean and (r->>'rp_spent')::int = 10 and (r->>'new_rebel_points')::int = 11
     and (r->>'heat')::int = 0, 'FAIL: borderline sweep with 21 RP: ' || r::text;
  v_gain := case r->'item'->>'rarity' when 'legendary' then 20 when 'rare' then 10 when 'uncommon' then 5 else 1 end;
  v_exp_xp := v_xp + v_gain; v_exp_lvl := v_level;
  loop
    v_need := v_exp_lvl * 100;
    exit when v_exp_xp < v_need;
    v_exp_xp := v_exp_xp - v_need;
    v_exp_lvl := v_exp_lvl + 1;
  end loop;
  assert (r->>'xp_gained')::int = v_gain and (r->>'new_xp')::int = v_exp_xp and (r->>'new_level')::int = v_exp_lvl,
    'FAIL: borderline XP rule: ' || r::text;
  assert (select xp from public.players where id = u_a) = v_exp_xp
     and (select level from public.players where id = u_a) = v_exp_lvl, 'FAIL: borderline XP not stored';
  assert (select sum(quantity) from public.player_inventory where player_id = u_a) = v_units + 1,
    'FAIL: borderline sweep should add 1 unit';

  -- exact balance: 22 RP on a 22 sector -> 0, then not_enough_rp
  perform set_config('rebel.trusted_write', 'on', true);
  update public.players set rebel_points = 22 where id = u_a;
  perform set_config('rebel.trusted_write', 'off', true);
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_sweep('harbor');
  assert (r->>'success')::boolean and (r->>'new_rebel_points')::int = 0, 'FAIL: exact-balance sweep: ' || r::text;
  r := public.wasteland_sweep('harbor');
  assert r->>'error' = 'not_enough_rp', 'FAIL: sweep at 0 RP: ' || r::text;
  reset role;
  assert (select rebel_points from public.players where id = u_a) = 0, 'FAIL: RP after exact-balance sweep';
  raise notice 'PASS not_enough_rp charges nothing; cheaper sector works; exact balance reaches 0';

  -- fresh player: insert path creates one row with qty 1
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_fresh, 'role', 'authenticated')::text, true);
  r := public.wasteland_sweep('outlands');   -- heat 0, cost 10; new players start with 100 RP
  reset role;
  assert (r->>'success')::boolean, 'FAIL: fresh player sweep: ' || r::text;
  assert (select count(*) from public.player_inventory where player_id = u_fresh) = 1
     and (select quantity from public.player_inventory where player_id = u_fresh and collectible_id = r->'item'->>'id') = 1,
    'FAIL: fresh sweep should create exactly one row with qty 1';
  assert (select rebel_points from public.players where id = u_fresh) = (r->>'new_rebel_points')::int,
    'FAIL: fresh player RP in DB differs from response';
  raise notice 'PASS fresh player sweep (insert path)';

  -- no_items: no active collectibles at all -> error, nothing charged
  select array_agg(id) into v_active from public.collectibles where is_active is true;
  update public.collectibles set is_active = false where id = any (v_active);
  select rebel_points into v_rp from public.players where id = u_fresh;
  select sum(quantity) into v_units from public.player_inventory where player_id = u_fresh;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_fresh, 'role', 'authenticated')::text, true);
  r := public.wasteland_sweep('outlands');
  reset role;
  update public.collectibles set is_active = true where id = any (v_active);
  assert not (r->>'success')::boolean and r->>'error' = 'no_items' and r->>'map_day' = v_day::text,
    'FAIL: expected no_items: ' || r::text;
  assert (select rebel_points from public.players where id = u_fresh) = v_rp
     and (select sum(quantity) from public.player_inventory where player_id = u_fresh) = v_units,
    'FAIL: no_items charged something';
  raise notice 'PASS no_items charges nothing';

  -- the economy guard is still in force after all those sweeps
  assert coalesce(current_setting('rebel.trusted_write', true), '') <> 'on', 'FAIL: trusted_write left on';
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  begin
    update public.players set rebel_points = rebel_points + 1 where id = u_a;
    raise exception 'FAIL: client could edit rebel_points directly';
  exception when raise_exception then
    if sqlerrm not like 'rebel_points, xp, level%' then raise; end if;
  end;
  reset role;
  raise notice 'PASS direct rebel_points edit still blocked';

  -- ================================================================ 9. statistics: 2000 Redline sweeps ('deep', heat 5)
  perform set_config('rebel.trusted_write', 'on', true);
  update public.players set rebel_points = 100000 where id = u_stats;
  perform set_config('rebel.trusted_write', 'off', true);

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_stats, 'role', 'authenticated')::text, true);
  for i in 1 .. 2000 loop
    r := public.wasteland_sweep('deep');
    if (r->>'success')::boolean then
      v_ok := v_ok + 1;
      if r->'item'->>'rarity' = 'legendary' then v_leg := v_leg + 1; end if;
      if r->'item'->>'rarity' = 'common'    then v_com := v_com + 1; end if;
    end if;
  end loop;
  reset role;
  assert v_ok = 2000, 'FAIL: only ' || v_ok || '/2000 Redline sweeps succeeded';
  assert (select rebel_points from public.players where id = u_stats) = 100000 - 2000 * 25,
    'FAIL: RP after 2000 Redline sweeps';
  assert (select sum(quantity) from public.player_inventory where player_id = u_stats) = 2000,
    'FAIL: units after 2000 sweeps';
  assert v_leg between 120 and 320, 'FAIL: legendary rate ' || v_leg || '/2000 outside 6%-16% (expected 11%)';
  assert v_com between 960 and 1200, 'FAIL: common rate ' || v_com || '/2000 outside 48%-60% (expected 54%)';
  raise notice 'PASS Redline x2000: legendary % (% pct), common %', v_leg, round(v_leg / 20.0, 1), v_com;

  raise exception 'ALL TESTS PASSED (rolled back) - sections: heat table, settings, permissions, generator, get_daily_map, forced layout, sweep, price guard, errors, stats (legendary %/2000)', v_leg;
end $$;
