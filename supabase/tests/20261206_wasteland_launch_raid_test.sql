-- Test for 20261206_wasteland_launch_raid.sql (+ 20261206b GRANTS).
-- TEST PROJECT ONLY - NEVER run this against the live project (a guard below stops it anywhere else).
-- Run order in the TEST project's SQL editor (skip what is already applied):
--   20261202, 20261203, 20261204, 20261204b GRANTS, 20261205, 20261205b GRANTS,
--   20261206_wasteland_launch_raid.sql, 20261206b_wasteland_launch_GRANTS.sql, then this test.
-- The script ends by raising an exception on purpose, which rolls back EVERYTHING (the raid on all TEST
-- inventories, the throwaway collectibles, settings changes). A red error reading
-- "ALL TESTS PASSED (rolled back)" means SUCCESS. Any other error message names the failing step.
-- The gift item is a throwaway collectible created here ('test-gift-...'); no real item is referenced.

do $$
declare
  u_a      uuid := gen_random_uuid();   -- q=1 / q=2 / q=11 / q=1001 / inactive q=50
  u_b      uuid := gen_random_uuid();   -- top ordering by rarity; recreated row on undo
  u_c      uuid := gen_random_uuid();   -- nothing to take
  c_sectors constant text[] := array['borderline','harbor','industrial','district5','midtown','deep','iris','outlands'];
  v_tag    text := replace(gen_random_uuid()::text, '-', '');
  v_lim    text;
  v_gift   text;
  v_com    text; v_unc text; v_rare text; v_leg text;
  v_day    date;
  r        jsonb;
  v_n      bigint;
  v_n2     bigint;
  v_rows   bigint;
  v_units  bigint;
  v_back   bigint;
  v_q_leg  int;
  v_q_rare int;
  v_q_com  int;
  v_q_unc  int;
  v_rp     int;
  v_seen   timestamptz;
begin
  -- TEST-PROJECT GUARD: TestScav's id exists only on wasteland-test. Anywhere else, stop before touching anything.
  if not exists (select 1 from auth.users where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a') then
    raise exception 'STOPPED: this is not the wasteland-test project. Nothing was changed.';
  end if;

  -- ---------------------------------------------------------------- fixtures
  select id into v_com  from public.collectibles where is_active is true and rarity = 'common'    order by id limit 1;
  select id into v_unc  from public.collectibles where is_active is true and rarity = 'uncommon'  order by id limit 1;
  select id into v_rare from public.collectibles where is_active is true and rarity = 'rare'      order by id limit 1;
  select id into v_leg  from public.collectibles where is_active is true and rarity = 'legendary' order by id limit 1;
  assert v_com is not null and v_unc is not null and v_rare is not null and v_leg is not null,
    'fixture: need one is_active collectible of each rarity';

  v_lim  := 'test-limited-' || v_tag;
  v_gift := 'test-gift-' || v_tag;
  insert into public.collectibles (id, name, description, image_url, rarity, type, is_active) values
    (v_lim,  'Test limited', 'test only', 'https://example.invalid/limited.png', 'rare',      'limited', false),
    (v_gift, 'Test gift',    'test only', 'https://example.invalid/gift.png',    'legendary', 'limited', false);

  insert into auth.users (id, email)
  select x, 'raid-' || x || '@test.invalid' from unnest(array[u_a, u_b, u_c]) as x;
  assert (select count(*) from public.players where id in (u_a, u_b, u_c)) = 3, 'fixture: players not created';

  insert into public.player_inventory (player_id, collectible_id, quantity) values
    (u_a, v_com, 1), (u_a, v_unc, 2), (u_a, v_rare, 11), (u_a, v_leg, 1001), (u_a, v_lim, 50),
    (u_b, v_com, 101), (u_b, v_unc, 21), (u_b, v_rare, 8), (u_b, v_leg, 5),
    (u_c, v_com, 1), (u_c, v_rare, 1), (u_c, v_lim, 9);

  -- start from a clean slate inside this transaction (in case a raid was ever committed on TEST)
  delete from public.wasteland_event_claims;
  delete from public.wasteland_raid_reports;
  delete from public.wasteland_raid_log;
  delete from public.wasteland_raid_backup;
  delete from public.wasteland_raid_runs;
  raise notice 'fixtures ok';

  -- ================================================================ 1. settings
  assert (select launch_at = '2026-12-12T01:00:00Z'::timestamptz
             and recovery_until = '2026-12-19T01:00:00Z'::timestamptz
             and event_claim_until = '2026-12-19T01:00:00Z'::timestamptz
             and recovery_chance_pct = 25 and raid_share_pct = 30 and event_item_id is null
          from public.wasteland_launch_settings where id),
    'FAIL: launch settings are not the contract defaults (or event_item_id already set on TEST)';
  begin
    insert into public.wasteland_launch_settings (id) values (false);
    raise exception 'FAIL: second settings row accepted';
  exception when check_violation then null;
  end;
  begin
    update public.wasteland_launch_settings set raid_share_pct = 101 where id;
    raise exception 'FAIL: raid_share_pct 101 accepted';
  exception when check_violation then null;
  end;
  begin
    update public.wasteland_launch_settings set recovery_chance_pct = -1 where id;
    raise exception 'FAIL: recovery_chance_pct -1 accepted';
  exception when check_violation then null;
  end;
  raise notice 'PASS settings defaults and checks';

  -- ================================================================ 2. permissions
  set local role anon;
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  begin perform public.wasteland_run_raid();  raise exception 'FAIL: anon could run the raid';
  exception when insufficient_privilege then null; end;
  begin perform public.wasteland_undo_raid(); raise exception 'FAIL: anon could undo the raid';
  exception when insufficient_privilege then null; end;
  begin perform public.wasteland_get_raid_report(); raise exception 'FAIL: anon could get the raid report';
  exception when insufficient_privilege then null; end;
  begin perform public.wasteland_mark_raid_report_seen(); raise exception 'FAIL: anon could mark seen';
  exception when insufficient_privilege then null; end;
  begin perform public.wasteland_claim_event_item(); raise exception 'FAIL: anon could claim the gift';
  exception when insufficient_privilege then null; end;
  reset role;

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  begin perform public.wasteland_run_raid();  raise exception 'FAIL: authenticated could run the raid';
  exception when insufficient_privilege then null; end;
  begin perform public.wasteland_undo_raid(); raise exception 'FAIL: authenticated could undo the raid';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.wasteland_raid_log limit 1; raise exception 'FAIL: authenticated could read raid_log';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.wasteland_raid_backup limit 1; raise exception 'FAIL: authenticated could read raid_backup';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.wasteland_raid_reports limit 1; raise exception 'FAIL: authenticated could read raid_reports';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.wasteland_launch_settings limit 1; raise exception 'FAIL: authenticated could read launch settings';
  exception when insufficient_privilege then null; end;
  begin perform 1 from public.wasteland_event_claims limit 1; raise exception 'FAIL: authenticated could read event claims';
  exception when insufficient_privilege then null; end;
  -- client RPCs work (needs 20261206b)
  r := public.wasteland_get_raid_report();
  assert (r->>'success')::boolean and not (r->>'raided')::boolean, 'FAIL: report before the raid: ' || r::text;
  reset role;
  raise notice 'PASS admin functions + tables closed to anon/authenticated; client RPCs open to authenticated';

  -- ================================================================ 3. undo without a raid
  r := public.wasteland_undo_raid();
  assert not (r->>'success')::boolean and r->>'error' = 'no_raid', 'FAIL: undo before raid: ' || r::text;
  raise notice 'PASS undo refused when no raid ran';

  -- ================================================================ 4. the raid
  select count(*), sum(quantity) into v_rows, v_units from public.player_inventory;
  r := public.wasteland_run_raid();
  assert (r->>'success')::boolean, 'FAIL: raid failed: ' || r::text;
  assert (r->>'backup_rows')::bigint = v_rows and (select count(*) from public.wasteland_raid_backup) = v_rows,
    'FAIL: backup should hold every inventory row (' || v_rows || '): ' || r::text;
  assert (select quantity from public.wasteland_raid_backup where player_id = u_a and collectible_id = v_leg) = 1001,
    'FAIL: backup holds post-raid values';
  assert (select count(*) from public.player_inventory) = v_rows, 'FAIL: the raid deleted rows';

  -- crafted rows
  assert (select quantity from public.player_inventory where player_id = u_a and collectible_id = v_com)  = 1,   'FAIL: q=1 touched';
  assert (select quantity from public.player_inventory where player_id = u_a and collectible_id = v_unc)  = 2,   'FAIL: q=2 should stay 2 (floor(0.3)=0)';
  assert (select quantity from public.player_inventory where player_id = u_a and collectible_id = v_rare) = 8,   'FAIL: q=11 should lose 3';
  assert (select quantity from public.player_inventory where player_id = u_a and collectible_id = v_leg)  = 701, 'FAIL: q=1001 should lose 300';
  assert (select quantity from public.player_inventory where player_id = u_a and collectible_id = v_lim)  = 50,  'FAIL: inactive item touched';
  assert (select quantity from public.player_inventory where player_id = u_c and collectible_id = v_lim)  = 9,   'FAIL: inactive item touched (u_c)';
  assert (select string_agg(collectible_id || ':' || taken || ':' || recovered, ',' order by taken)
          from public.wasteland_raid_log where player_id = u_a) = v_rare || ':3:0,' || v_leg || ':300:0',
    'FAIL: u_a raid log should be rare 3, legendary 300';
  assert (select array_agg(taken order by taken) from public.wasteland_raid_log where player_id = u_b) = array[1,2,6,30],
    'FAIL: u_b raid log should be 1,2,6,30';
  assert not exists (select 1 from public.wasteland_raid_log where player_id = u_c)
     and not exists (select 1 from public.wasteland_raid_reports where player_id = u_c),
    'FAIL: u_c had nothing to take but got a log/report';

  -- every row in the table follows the rule exactly (also checks other TEST players)
  assert not exists (
    select 1
    from public.wasteland_raid_backup b
    join public.player_inventory pi on pi.id = b.id
    left join public.collectibles c on c.id = b.collectible_id
    left join public.wasteland_raid_log l on l.player_id = b.player_id and l.collectible_id = b.collectible_id
    where pi.quantity <> b.quantity - coalesce(l.taken, 0)
       or coalesce(l.taken, 0) <> case when c.is_active = true and b.quantity > 1
                                       then floor((b.quantity - 1) * 30 / 100.0)::int else 0 end),
    'FAIL: some inventory row does not match taken = floor((q-1)*30%) on active items only';
  assert not exists (select 1 from public.player_inventory where quantity < 1), 'FAIL: a quantity dropped below 1';

  -- reports + totals
  assert (select items_taken = 303 and distinct_items = 2 and last_seen_sector = any (c_sectors)
                 and raided_at is not null and seen_at is null
          from public.wasteland_raid_reports where player_id = u_a), 'FAIL: u_a report row';
  assert (select items_taken = 39 and distinct_items = 4 from public.wasteland_raid_reports where player_id = u_b),
    'FAIL: u_b report row';
  assert (r->>'units_taken')::bigint = (select sum(taken) from public.wasteland_raid_log)
     and (r->>'rows_hit')::bigint = (select count(*) from public.wasteland_raid_log)
     and (r->>'players_raided')::bigint = (select count(distinct player_id) from public.wasteland_raid_log)
     and (r->>'players_raided')::bigint = (select count(*) from public.wasteland_raid_reports),
    'FAIL: raid totals do not match the log: ' || r::text;
  assert (select sum(quantity) from public.player_inventory) = v_units - (r->>'units_taken')::bigint,
    'FAIL: total units after raid';

  -- run twice: refused, nothing changes
  select sum(quantity) into v_n from public.player_inventory;
  r := public.wasteland_run_raid();
  assert not (r->>'success')::boolean and r->>'error' = 'already_ran', 'FAIL: second raid should be already_ran: ' || r::text;
  assert (select sum(quantity) from public.player_inventory) = v_n, 'FAIL: refused raid changed inventory';
  raise notice 'PASS raid: math on crafted rows + whole table, backup, reports, totals, run-twice refused';

  -- ================================================================ 5. report RPCs
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_get_raid_report();
  assert (r->>'success')::boolean and (r->>'raided')::boolean and (r->>'items_taken')::int = 303
     and (r->>'distinct_items')::int = 2 and (r->>'last_seen_sector') = any (c_sectors)
     and not (r->>'seen')::boolean and (r->>'recovered_total')::int = 0,
    'FAIL: u_a report: ' || r::text;
  assert jsonb_array_length(r->'top') = 2
     and r->'top'->0 @> jsonb_build_object('id', v_leg, 'rarity', 'legendary', 'taken', 300)
     and r->'top'->1 @> jsonb_build_object('id', v_rare, 'rarity', 'rare', 'taken', 3)
     and r->'top'->0 ? 'name',
    'FAIL: u_a top: ' || (r->'top')::text;
  r := public.wasteland_mark_raid_report_seen();
  assert (r->>'raided')::boolean and r->>'seen_at' is not null, 'FAIL: mark seen: ' || r::text;
  v_seen := (r->>'seen_at')::timestamptz;
  r := public.wasteland_mark_raid_report_seen();
  assert (r->>'seen_at')::timestamptz = v_seen, 'FAIL: mark seen not idempotent: ' || r::text;
  r := public.wasteland_get_raid_report();
  assert (r->>'seen')::boolean, 'FAIL: report should be seen now: ' || r::text;

  -- highest rarity first even when a lower rarity lost more
  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  r := public.wasteland_get_raid_report();
  assert (select array_agg(e->>'id' order by o) from jsonb_array_elements(r->'top') with ordinality as t(e, o))
         = array[v_leg, v_rare, v_unc, v_com],
    'FAIL: u_b top should be legendary, rare, uncommon, common: ' || (r->'top')::text;

  perform set_config('request.jwt.claims', json_build_object('sub', u_c, 'role', 'authenticated')::text, true);
  r := public.wasteland_get_raid_report();
  assert (r->>'success')::boolean and not (r->>'raided')::boolean and r->'top' = '[]'::jsonb,
    'FAIL: u_c should not be raided: ' || r::text;
  r := public.wasteland_mark_raid_report_seen();
  assert (r->>'success')::boolean and not (r->>'raided')::boolean, 'FAIL: u_c mark seen: ' || r::text;
  perform set_config('request.jwt.claims', '{"role":"authenticated"}', true);
  r := public.wasteland_get_raid_report();
  assert r->>'error' = 'not_authenticated', 'FAIL: report without uid: ' || r::text;
  reset role;
  raise notice 'PASS raid report (fields, top ordering, seen idempotent, not raided, not_authenticated)';

  -- ================================================================ 6. recovery inside sweeps
  v_day := (now() at time zone public.wasteland_map_tz())::date;
  perform public.wasteland_ensure_daily_map(v_day);
  update public.wasteland_daily_maps
     set layout = '{"sectors":[
        {"id":"borderline","heat":0,"quarantined":false},
        {"id":"harbor","heat":4,"quarantined":false},
        {"id":"industrial","heat":1,"quarantined":false},
        {"id":"district5","heat":2,"quarantined":true,"reason_idx":1,"lifts_idx":2},
        {"id":"midtown","heat":3,"quarantined":false},
        {"id":"deep","heat":5,"quarantined":false},
        {"id":"iris","heat":2,"quarantined":false},
        {"id":"outlands","heat":0,"quarantined":false}],
        "anomalies":[]}'::jsonb
   where day = v_day;
  perform set_config('rebel.trusted_write', 'on', true);
  update public.players set rebel_points = 10000 where id in (u_a, u_b, u_c);
  perform set_config('rebel.trusted_write', 'off', true);

  -- chance 0: never
  update public.wasteland_launch_settings set recovery_chance_pct = 0, recovery_until = now() + interval '1 day' where id;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  for i in 1 .. 10 loop
    r := public.wasteland_sweep('borderline');
    assert (r->>'success')::boolean and not (r ? 'recovered'), 'FAIL: recovery at 0%: ' || r::text;
  end loop;
  reset role;
  -- chance 100 but recovery_until = now(): window closed (now() < recovery_until is false)
  update public.wasteland_launch_settings set recovery_chance_pct = 100, recovery_until = now() where id;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  for i in 1 .. 3 loop
    r := public.wasteland_sweep('borderline');
    assert (r->>'success')::boolean and not (r ? 'recovered'), 'FAIL: recovery after recovery_until: ' || r::text;
  end loop;
  reset role;
  assert (select sum(recovered) from public.wasteland_raid_log where player_id = u_a) = 0, 'FAIL: recovered without a recovery';

  -- chance 100, window open: every sweep recovers one unit, free
  update public.wasteland_launch_settings set recovery_until = now() + interval '1 day' where id;
  for i in 1 .. 3 loop
    select sum(quantity) into v_n from public.player_inventory where player_id = u_a;
    select rebel_points into v_rp from public.players where id = u_a;
    set local role authenticated;
    perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
    r := public.wasteland_sweep('borderline');
    reset role;
    assert (r->>'success')::boolean and r ? 'recovered' and r->'recovered' ?& array['id','name','rarity','image_url']
       and r->'recovered'->>'id' in (v_rare, v_leg), 'FAIL: recovery at 100%: ' || r::text;
    assert (r->>'rp_spent')::int = 10 and (select rebel_points from public.players where id = u_a) = v_rp - 10,
      'FAIL: recovery must not cost extra';
    assert (select sum(quantity) from public.player_inventory where player_id = u_a) = v_n + 2,
      'FAIL: sweep with recovery should add 2 units (item + recovered)';
  end loop;
  assert (select sum(recovered) from public.wasteland_raid_log where player_id = u_a) = 3, 'FAIL: 3 recoveries not logged';
  assert (select sum(recovered) from public.wasteland_raid_log where player_id = u_b) = 0, 'FAIL: recovery touched another player';

  -- a player without stolen items never gets "recovered"
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_c, 'role', 'authenticated')::text, true);
  r := public.wasteland_sweep('borderline');
  assert (r->>'success')::boolean and not (r ? 'recovered'), 'FAIL: u_c recovered something: ' || r::text;
  reset role;

  -- exhaustion: only rare has 1 unit left -> it comes back, then nothing more
  update public.wasteland_raid_log set recovered = taken where player_id = u_a and collectible_id = v_leg;
  update public.wasteland_raid_log set recovered = 2     where player_id = u_a and collectible_id = v_rare;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_sweep('borderline');
  assert r->'recovered'->>'id' = v_rare, 'FAIL: last stolen unit should be the rare: ' || r::text;
  r := public.wasteland_sweep('borderline');
  assert (r->>'success')::boolean and not (r ? 'recovered'), 'FAIL: recovered beyond what was taken: ' || r::text;
  r := public.wasteland_get_raid_report();
  assert (r->>'recovered_total')::int = 303, 'FAIL: recovered_total should be 303: ' || r::text;
  reset role;
  -- leave something for undo to give back on u_a: pretend only 5 legendary were recovered
  update public.wasteland_raid_log set recovered = 5 where player_id = u_a and collectible_id = v_leg;
  raise notice 'PASS recovery: never at 0%%, never at/after recovery_until, always at 100%% (free, own rows only), stops when exhausted';

  -- ================================================================ 7. undo
  delete from public.player_inventory where player_id = u_b and collectible_id = v_com;   -- player "sold" it all
  select quantity into v_q_leg  from public.player_inventory where player_id = u_a and collectible_id = v_leg;
  select quantity into v_q_rare from public.player_inventory where player_id = u_a and collectible_id = v_rare;
  select quantity into v_q_com  from public.player_inventory where player_id = u_a and collectible_id = v_com;
  select quantity into v_q_unc  from public.player_inventory where player_id = u_a and collectible_id = v_unc;
  select coalesce(sum(taken - recovered), 0) into v_back from public.wasteland_raid_log;

  r := public.wasteland_undo_raid();
  assert (r->>'success')::boolean and (r->>'units_returned')::bigint = v_back, 'FAIL: undo: ' || r::text;
  -- u_a: + (taken - recovered) per row: legendary 300-5, rare 3-3
  assert (select quantity from public.player_inventory where player_id = u_a and collectible_id = v_leg)  = v_q_leg + 295,
    'FAIL: undo legendary on u_a';
  assert (select quantity from public.player_inventory where player_id = u_a and collectible_id = v_rare) = v_q_rare,
    'FAIL: undo gave back a fully recovered row';
  assert (select quantity from public.player_inventory where player_id = u_a and collectible_id = v_com) = v_q_com
     and (select quantity from public.player_inventory where player_id = u_a and collectible_id = v_unc) = v_q_unc,
    'FAIL: undo touched unraided rows';
  -- u_b never swept: back to the backup exactly; the deleted row is recreated with taken - recovered = 30
  assert (select quantity from public.player_inventory where player_id = u_b and collectible_id = v_com) = 30,
    'FAIL: deleted row not recreated with 30';
  assert not exists (select 1 from public.wasteland_raid_backup b
                     left join public.player_inventory pi on pi.player_id = b.player_id and pi.collectible_id = b.collectible_id
                     where b.player_id = u_b and b.collectible_id <> v_com and pi.quantity is distinct from b.quantity),
    'FAIL: u_b not restored to its backup';
  -- everyone else on TEST: exactly the backup again
  assert not exists (select 1 from public.wasteland_raid_backup b
                     left join public.player_inventory pi on pi.id = b.id
                     where b.player_id not in (u_a, u_b, u_c) and pi.quantity is distinct from b.quantity),
    'FAIL: other players not restored exactly to the backup';

  r := public.wasteland_undo_raid();
  assert r->>'error' = 'already_undone', 'FAIL: second undo: ' || r::text;
  r := public.wasteland_run_raid();
  assert r->>'error' = 'already_ran', 'FAIL: raid after undo must still be refused: ' || r::text;

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  r := public.wasteland_get_raid_report();
  assert not (r->>'raided')::boolean, 'FAIL: report after undo should be raided:false: ' || r::text;
  r := public.wasteland_sweep('borderline');   -- u_b still has unrecovered log rows, chance 100
  assert (r->>'success')::boolean and not (r ? 'recovered'), 'FAIL: recovery after undo: ' || r::text;
  reset role;
  raise notice 'PASS undo: taken - recovered given back (row recreated), others exact, once only, raid over afterwards';

  -- ================================================================ 8. launch-week gift
  insert into public.player_inventory (player_id, collectible_id, quantity) values (u_b, v_gift, 1);   -- upsert path
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_claim_event_item();
  assert r->>'error' = 'not_open', 'FAIL: claim with no event_item_id should be not_open: ' || r::text;
  reset role;

  update public.wasteland_launch_settings
     set event_item_id = v_gift, launch_at = now() + interval '1 hour', event_claim_until = now() + interval '2 hours'
   where id;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_claim_event_item();
  assert r->>'error' = 'not_open', 'FAIL: claim before launch_at should be not_open: ' || r::text;
  reset role;

  update public.wasteland_launch_settings set launch_at = now(), event_claim_until = now() + interval '1 hour' where id;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_claim_event_item();
  assert (r->>'success')::boolean and (r->>'claimed')::boolean and r->'item'->>'id' = v_gift
     and r->'item' ?& array['id','name','description','rarity','type','image_url'],
    'FAIL: claim at launch_at should succeed: ' || r::text;
  r := public.wasteland_claim_event_item();
  assert not (r->>'success')::boolean and r->>'error' = 'already_claimed' and r->'item'->>'id' = v_gift,
    'FAIL: second claim should be already_claimed with the item: ' || r::text;
  perform set_config('request.jwt.claims', json_build_object('sub', u_b, 'role', 'authenticated')::text, true);
  r := public.wasteland_claim_event_item();
  assert (r->>'success')::boolean, 'FAIL: u_b claim: ' || r::text;
  perform set_config('request.jwt.claims', '{"role":"authenticated"}', true);
  r := public.wasteland_claim_event_item();
  assert r->>'error' = 'not_authenticated', 'FAIL: claim without uid: ' || r::text;
  reset role;
  assert (select quantity from public.player_inventory where player_id = u_a and collectible_id = v_gift) = 1,
    'FAIL: u_a should own exactly 1 gift';
  assert (select quantity from public.player_inventory where player_id = u_b and collectible_id = v_gift) = 2,
    'FAIL: u_b gift should be upserted to 2';
  assert (select count(*) from public.wasteland_event_claims where player_id in (u_a, u_b)) = 2, 'FAIL: claim rows';

  update public.wasteland_launch_settings set event_claim_until = now() where id;   -- window closed
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_c, 'role', 'authenticated')::text, true);
  r := public.wasteland_claim_event_item();
  assert r->>'error' = 'not_open', 'FAIL: claim at event_claim_until should be not_open: ' || r::text;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_claim_event_item();
  assert r->>'error' = 'already_claimed', 'FAIL: claimed player should stay already_claimed after the window: ' || r::text;
  reset role;
  assert not exists (select 1 from public.player_inventory where player_id = u_c and collectible_id = v_gift),
    'FAIL: closed window still gave the gift';
  raise notice 'PASS gift: not_open (unset / before launch_at / at event_claim_until), once, already_claimed + item, upsert';

  raise exception 'ALL TESTS PASSED (rolled back) - sections: settings, permissions, raid, report, recovery, undo, gift';
end $$;
