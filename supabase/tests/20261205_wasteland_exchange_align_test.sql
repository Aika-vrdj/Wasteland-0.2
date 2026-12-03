-- Test for 20261205_wasteland_exchange_align.sql (+ 20261205b GRANTS).
-- TEST PROJECT ONLY - NEVER run this against the live project (a guard below stops it anywhere else).
-- Run order in the TEST project's SQL editor:
--   1. 20261205_wasteland_exchange_align.sql
--   2. 20261205b_wasteland_exchange_GRANTS.sql
--   3. this test
-- (20261202, 20261204 and 20261204b must already be applied.)
-- The script ends by raising an exception on purpose, which rolls back EVERYTHING (nothing is left behind).
-- A red error reading "ALL TESTS PASSED (rolled back)" means SUCCESS.
-- Any other error message names the failing step.
-- Assumes the TEST project still has the default settings (shift_tz America/Cancun, rp_per_fp 100, no cap,
-- max_fp_per_trade 5000). Settings changed below are changed inside this transaction only.

do $$
declare
  u_a     uuid := gen_random_uuid();   -- trade max + rate guard
  u_c     uuid := gen_random_uuid();   -- daily cap
  u_h     uuid := gen_random_uuid();   -- hand-over guard
  u_h2    uuid := gen_random_uuid();   -- hand-over without argument
  u_d     uuid := gen_random_uuid();   -- bot claim batching
  v_tag   text := replace(gen_random_uuid()::text, '-', '');
  v_kick_d text;
  v_tz    text := 'America/Cancun';
  v_day   date := (now() at time zone 'America/Cancun')::date;
  v_next  timestamptz := ((now() at time zone 'America/Cancun')::date + 1)::timestamp at time zone 'America/Cancun';
  v_mid   timestamptz := ((now() at time zone 'America/Cancun')::date)::timestamp at time zone 'America/Cancun';
  r       jsonb;
  v_item  text;
  v_rp    int;
  v_n     int;
  t1 bigint; t2 bigint; t3 bigint; t4 bigint; t5 bigint; t6 bigint;
  v_tok1  uuid;
  v_tok2  uuid;
  v_tok3  uuid;
begin
  -- TEST-PROJECT GUARD: TestScav's id exists only on wasteland-test. Anywhere else, stop before touching anything.
  if not exists (select 1 from auth.users where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a') then
    raise exception 'STOPPED: this is not the wasteland-test project. Nothing was changed.';
  end if;

  -- ---------------------------------------------------------------- fixtures
  insert into auth.users (id, email)
  select x, 'xalign-' || x || '@test.invalid' from unnest(array[u_a, u_c, u_h, u_h2, u_d]) as x;
  assert (select count(*) from public.players where id in (u_a, u_c, u_h, u_h2, u_d)) = 5,
    'fixture: handle_new_user did not create the players';
  assert (select shift_tz from public.wasteland_map_settings where id) = v_tz,
    'fixture: shift_tz is not America/Cancun in this project';
  assert (select rp_per_fp = 100 and daily_cap_fp is null and max_fp_per_trade = 5000
          from public.wasteland_exchange_settings where id),
    'fixture: exchange settings are not the defaults (100 RP/FP, no cap, 5000 per trade)';

  v_kick_d := 'test-kick-d-' || v_tag;
  perform set_config('rebel.trusted_write', 'on', true);
  update public.players p
     set kick_id = 'test-kick-' || replace(p.id::text, '-', ''), kick_username = 'k' || left(replace(p.id::text, '-', ''), 16),
         discord_id = 'test-discord-' || p.id, discord_username = 'tester'
   where p.id in (u_a, u_c, u_h, u_h2);
  update public.players set kick_id = v_kick_d, kick_username = 'claimer' || left(v_tag, 8), discord_id = 'test-discord-' || u_d
   where id = u_d;
  update public.players set rebel_points = 600000 where id = u_a;
  update public.players set rebel_points = 1000   where id = u_c;
  perform set_config('rebel.trusted_write', 'off', true);
  raise notice 'fixtures ok (day %)', v_day;

  -- ================================================================ 1. wasteland_today = Cancun date
  assert public.wasteland_today() = v_day,
    'FAIL: wasteland_today() should be the Cancun date ' || v_day || ', got ' || public.wasteland_today();
  update public.wasteland_map_settings set shift_tz = 'Asia/Tokyo' where id;
  assert public.wasteland_today() = (now() at time zone 'Asia/Tokyo')::date,
    'FAIL: wasteland_today() does not follow wasteland_map_settings.shift_tz';
  update public.wasteland_map_settings set shift_tz = v_tz where id;
  raise notice 'PASS wasteland_today() = shift day';

  -- ================================================================ 2. exchange info
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_get_exchange_info();
  reset role;
  assert (r->>'success')::boolean, 'FAIL: info failed: ' || r::text;
  assert (r->>'rp_per_fp')::int = 100, 'FAIL: rp_per_fp should be 100: ' || r::text;
  assert r->'daily_cap_fp' = 'null'::jsonb, 'FAIL: daily_cap_fp should be null: ' || r::text;
  assert (r->>'max_fp_per_trade')::int = 5000, 'FAIL: max_fp_per_trade should be 5000: ' || r::text;
  assert r->>'day' = v_day::text, 'FAIL: day: ' || r::text;
  assert (r->>'next_reset_at')::timestamptz = v_next, 'FAIL: next_reset_at should be ' || v_next || ': ' || r::text;
  assert (r->>'next_reset_at') like '____-__-__T05:00:00Z', 'FAIL: next_reset_at format / Cancun 05:00Z: ' || r::text;

  set local role authenticated;
  perform set_config('request.jwt.claims', '{"role":"authenticated"}', true);
  r := public.wasteland_get_exchange_info();
  reset role;
  assert r->>'error' = 'not_authenticated', 'FAIL: info without uid: ' || r::text;
  raise notice 'PASS exchange info (100, no cap, 5000, next reset %)', v_next;

  -- ================================================================ 3. signatures, settings check, permissions
  assert to_regprocedure('public.wasteland_exchange_rp_for_fp(integer)') is null
     and to_regprocedure('public.wasteland_exchange_rp_for_fp(integer, integer)') is not null,
    'FAIL: exchange_rp_for_fp should exist only as (int, int)';
  assert to_regprocedure('public.wasteland_hand_over_daily_request()') is null
     and to_regprocedure('public.wasteland_hand_over_daily_request(text)') is not null,
    'FAIL: hand_over_daily_request should exist only as (text)';
  begin
    update public.wasteland_exchange_settings set max_fp_per_trade = 5001 where id;
    raise exception 'FAIL: max_fp_per_trade 5001 accepted';
  exception when check_violation then null;
  end;
  begin
    update public.wasteland_exchange_settings set max_fp_per_trade = 0 where id;
    raise exception 'FAIL: max_fp_per_trade 0 accepted';
  exception when check_violation then null;
  end;

  set local role anon;
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  begin
    perform public.wasteland_get_exchange_info();
    raise exception 'FAIL: anon could call wasteland_get_exchange_info';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.wasteland_get_daily_request();
    raise exception 'FAIL: anon could call wasteland_get_daily_request';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.wasteland_exchange_rp_for_fp(1);
    raise exception 'FAIL: anon could call wasteland_exchange_rp_for_fp';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.wasteland_hand_over_daily_request();
    raise exception 'FAIL: anon could call wasteland_hand_over_daily_request';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.wasteland_get_my_pending_fp();
    raise exception 'FAIL: anon could call wasteland_get_my_pending_fp';
  exception when insufficient_privilege then null;
  end;
  reset role;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  begin
    perform public.wasteland_today();
    raise exception 'FAIL: authenticated could call wasteland_today';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.wasteland_claim_fp_tickets(v_kick_d);
    raise exception 'FAIL: authenticated could call wasteland_claim_fp_tickets';
  exception when insufficient_privilege then null;
  end;
  reset role;
  raise notice 'PASS old signatures gone, max_fp_per_trade 1..5000, anon locked out, internals closed';

  -- ================================================================ 4. per-trade max + rate guard
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_exchange_rp_for_fp(5001);
  assert r->>'error' = 'invalid_amount', 'FAIL: 5001 FP should be invalid_amount: ' || r::text;
  r := public.wasteland_exchange_rp_for_fp(5000, 99);
  assert not (r->>'success')::boolean and r->>'error' = 'rate_changed' and (r->>'rp_per_fp')::int = 100,
    'FAIL: wrong expected rate should be rate_changed with rp_per_fp 100: ' || r::text;
  reset role;
  assert (select rebel_points from public.players where id = u_a) = 600000, 'FAIL: invalid_amount/rate_changed charged RP';
  assert not exists (select 1 from public.wasteland_fp_tickets where player_id = u_a), 'FAIL: error path created a ticket';

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_exchange_rp_for_fp(5000, 100);
  assert (r->>'success')::boolean and (r->>'rp_spent')::int = 500000 and (r->>'new_rebel_points')::int = 100000,
    'FAIL: 5000 FP at the correct rate should succeed: ' || r::text;
  r := public.wasteland_exchange_rp_for_fp(1, null);
  assert (r->>'success')::boolean and (r->>'new_rebel_points')::int = 99900, 'FAIL: null rate guard: ' || r::text;
  r := public.wasteland_exchange_rp_for_fp(p_fp => 1);
  assert (r->>'success')::boolean and (r->>'new_rebel_points')::int = 99800, 'FAIL: omitted rate guard: ' || r::text;
  reset role;

  -- both limits follow the settings
  update public.wasteland_exchange_settings set max_fp_per_trade = 10, rp_per_fp = 120 where id;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_a, 'role', 'authenticated')::text, true);
  r := public.wasteland_get_exchange_info();
  assert (r->>'max_fp_per_trade')::int = 10 and (r->>'rp_per_fp')::int = 120, 'FAIL: info does not follow settings: ' || r::text;
  r := public.wasteland_exchange_rp_for_fp(11);
  assert r->>'error' = 'invalid_amount', 'FAIL: 11 FP with max 10 should be invalid_amount: ' || r::text;
  r := public.wasteland_exchange_rp_for_fp(10, 100);
  assert r->>'error' = 'rate_changed' and (r->>'rp_per_fp')::int = 120, 'FAIL: stale rate 100 vs 120: ' || r::text;
  r := public.wasteland_exchange_rp_for_fp(10, 120);
  assert (r->>'success')::boolean and (r->>'rp_spent')::int = 1200, 'FAIL: 10 FP at 120: ' || r::text;
  reset role;
  update public.wasteland_exchange_settings set max_fp_per_trade = 5000, rp_per_fp = 100 where id;
  assert (select rebel_points from public.players where id = u_a) = 99800 - 1200, 'FAIL: RP after trades';
  raise notice 'PASS max per trade (5001 invalid, 5000 ok, follows settings), rate guard (rate_changed / ok / null / omitted)';

  -- ================================================================ 5. daily cap per shift day
  update public.wasteland_exchange_settings set daily_cap_fp = 3 where id;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_c, 'role', 'authenticated')::text, true);
  for i in 1 .. 3 loop
    r := public.wasteland_exchange_rp_for_fp(1);
    assert (r->>'success')::boolean and (r->>'new_rebel_points')::int = 1000 - 100 * i,
      'FAIL: buy #' || i || ' under the cap: ' || r::text;
  end loop;
  r := public.wasteland_exchange_rp_for_fp(1);
  assert not (r->>'success')::boolean and r->>'error' = 'daily_cap_reached'
     and (r->>'cap')::int = 3 and (r->>'bought_today')::int = 3,
    'FAIL: 4th FP should be daily_cap_reached (bought_today 3): ' || r::text;
  reset role;
  assert (select rebel_points from public.players where id = u_c) = 700, 'FAIL: cap error charged RP';
  assert (select sum(fp) from public.wasteland_fp_tickets where player_id = u_c) = 3, 'FAIL: cap error created a ticket';

  -- edge: a ticket at exactly 00:00:00 Cancun today counts for today
  update public.wasteland_fp_tickets set created_at = v_mid where player_id = u_c;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_c, 'role', 'authenticated')::text, true);
  r := public.wasteland_exchange_rp_for_fp(1);
  assert r->>'error' = 'daily_cap_reached' and (r->>'bought_today')::int = 3,
    'FAIL: tickets at 00:00:00 Cancun today must count today: ' || r::text;
  reset role;
  -- edge: one microsecond earlier (23:59:59.999999 yesterday) does not count
  update public.wasteland_fp_tickets set created_at = v_mid - interval '1 microsecond' where player_id = u_c;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_c, 'role', 'authenticated')::text, true);
  r := public.wasteland_exchange_rp_for_fp(3);
  assert (r->>'success')::boolean, 'FAIL: tickets from 23:59:59.999999 Cancun yesterday must not count: ' || r::text;
  reset role;
  update public.wasteland_exchange_settings set daily_cap_fp = null where id;
  raise notice 'PASS daily cap: 3 ok, 4th daily_cap_reached (nothing charged); 00:00:00 counts, 1 us earlier does not';

  -- ================================================================ 6. hand-over item guard
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_h, 'role', 'authenticated')::text, true);
  r := public.wasteland_get_daily_request();
  reset role;
  assert (r->>'success')::boolean, 'fixture: no daily request today (no eligible collectibles?): ' || r::text;
  v_item := r->'item'->>'id';
  insert into public.player_inventory (player_id, collectible_id, quantity) values (u_h, v_item, 1), (u_h2, v_item, 1);

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_h, 'role', 'authenticated')::text, true);
  r := public.wasteland_hand_over_daily_request('not-' || v_item);
  assert not (r->>'success')::boolean and r->>'error' = 'request_changed' and r->>'day' = v_day::text,
    'FAIL: wrong item should be request_changed with day: ' || r::text;
  reset role;
  assert (select quantity from public.player_inventory where player_id = u_h and collectible_id = v_item) = 1,
    'FAIL: request_changed touched the inventory';
  assert not exists (select 1 from public.wasteland_daily_handins where player_id = u_h)
     and not exists (select 1 from public.wasteland_fp_tickets where player_id = u_h),
    'FAIL: request_changed recorded a hand-in or ticket';

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_h, 'role', 'authenticated')::text, true);
  r := public.wasteland_hand_over_daily_request(v_item);
  assert (r->>'success')::boolean, 'FAIL: hand-over with the correct item: ' || r::text;
  perform set_config('request.jwt.claims', json_build_object('sub', u_h2, 'role', 'authenticated')::text, true);
  r := public.wasteland_hand_over_daily_request();
  assert (r->>'success')::boolean, 'FAIL: hand-over without argument (backwards compatible): ' || r::text;
  reset role;
  assert (select count(*) from public.wasteland_daily_handins where player_id in (u_h, u_h2) and day = v_day) = 2,
    'FAIL: hand-ins not recorded under the shift day';
  raise notice 'PASS hand-over guard: request_changed (nothing changed), correct item ok, no argument ok';

  -- ================================================================ 7. bot claim batching (<= 5000 FP)
  insert into public.wasteland_fp_tickets (player_id, kick_id, fp, source) values (u_d, v_kick_d, 3000, 'exchange') returning id into t1;
  insert into public.wasteland_fp_tickets (player_id, kick_id, fp, source) values (u_d, v_kick_d, 2500, 'exchange') returning id into t2;
  insert into public.wasteland_fp_tickets (player_id, kick_id, fp, source) values (u_d, v_kick_d,  100, 'exchange') returning id into t3;
  insert into public.wasteland_fp_tickets (player_id, kick_id, fp, source) values (u_d, v_kick_d, 2400, 'exchange') returning id into t4;

  set local role service_role;
  -- 3000 + 2500 would exceed 5000: stop after 3000 (the 100 behind it is NOT skipped ahead)
  r := public.wasteland_claim_fp_tickets(v_kick_d);
  assert (r->>'success')::boolean and (r->>'count')::int = 1 and (r->>'total_fp')::int = 3000
     and r->'ticket_ids' = jsonb_build_array(t1) and r->'tickets' = jsonb_build_array(jsonb_build_object('id', t1, 'fp', 3000)),
    'FAIL: claim #1 should be [3000] only: ' || r::text;
  assert r ?& array['success','claim_token','total_fp','count','ticket_ids','tickets','kick_username']
     and r->>'kick_username' = 'claimer' || left(v_tag, 8),'FAIL: claim response shape changed: ' || r::text;
  v_tok1 := (r->>'claim_token')::uuid;
  -- 2500 + 100 + 2400 = exactly 5000: allowed
  r := public.wasteland_claim_fp_tickets(v_kick_d);
  assert (r->>'count')::int = 3 and (r->>'total_fp')::int = 5000
     and r->'ticket_ids' = jsonb_build_array(t2, t3, t4)
     and r->'tickets' = jsonb_build_array(jsonb_build_object('id', t2, 'fp', 2500),
                                          jsonb_build_object('id', t3, 'fp', 100),
                                          jsonb_build_object('id', t4, 'fp', 2400)),
    'FAIL: claim #2 should be [2500, 100, 2400] = 5000: ' || r::text;
  v_tok2 := (r->>'claim_token')::uuid;
  assert v_tok2 <> v_tok1, 'FAIL: tokens should differ';
  r := public.wasteland_claim_fp_tickets(v_kick_d);
  assert (r->>'count')::int = 0 and (r->>'total_fp')::int = 0 and r->'claim_token' = 'null'::jsonb,
    'FAIL: claim #3 should be empty: ' || r::text;

  -- release / re-claim / mark paid still work
  r := public.wasteland_release_fp_tickets(v_tok1);
  assert (r->>'count')::int = 1, 'FAIL: release tok1: ' || r::text;
  r := public.wasteland_claim_fp_tickets(v_kick_d);
  assert (r->>'count')::int = 1 and r->'ticket_ids' = jsonb_build_array(t1), 'FAIL: re-claim after release: ' || r::text;
  v_tok3 := (r->>'claim_token')::uuid;
  r := public.wasteland_mark_fp_tickets_paid(v_tok2);
  assert (r->>'count')::int = 3 and (r->>'paid')::int = 3, 'FAIL: mark tok2 paid: ' || r::text;
  r := public.wasteland_mark_fp_tickets_paid(v_tok3);
  assert (r->>'count')::int = 1, 'FAIL: mark tok3 paid: ' || r::text;
  r := public.wasteland_claim_fp_tickets(v_kick_d);
  assert (r->>'count')::int = 0, 'FAIL: nothing left to claim: ' || r::text;
  reset role;
  assert not exists (select 1 from public.wasteland_fp_tickets where player_id = u_d and paid_at is null),
    'FAIL: all claim-test tickets should be paid';

  -- legacy oversize ticket: always claimed alone (first ticket is always taken)
  insert into public.wasteland_fp_tickets (player_id, kick_id, fp, source) values (u_d, v_kick_d, 6000, 'exchange') returning id into t5;
  insert into public.wasteland_fp_tickets (player_id, kick_id, fp, source) values (u_d, v_kick_d,   10, 'exchange') returning id into t6;
  set local role service_role;
  r := public.wasteland_claim_fp_tickets(v_kick_d);
  assert (r->>'count')::int = 1 and r->'ticket_ids' = jsonb_build_array(t5), 'FAIL: oversize first ticket alone: ' || r::text;
  r := public.wasteland_claim_fp_tickets(v_kick_d);
  assert (r->>'count')::int = 1 and r->'ticket_ids' = jsonb_build_array(t6), 'FAIL: next claim gets the 10: ' || r::text;
  reset role;
  raise notice 'PASS claim batching: [3000] then [2500,100,2400]=5000, empty, release/mark paid ok, oversize alone';

  raise exception 'ALL TESTS PASSED (rolled back) - sections: wasteland_today, info, permissions, trade max + rate guard, daily cap edges, hand-over guard, claim batching';
end $$;
