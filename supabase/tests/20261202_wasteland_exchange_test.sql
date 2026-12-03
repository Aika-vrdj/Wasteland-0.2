-- Test for 20261202_wasteland_exchange.sql.
-- TEST PROJECT ONLY - NEVER run this against the live project.
-- Run in the TEST project's SQL editor AFTER all of these (the test calls the RPCs as a client, so it NEEDS
-- the GRANTS files):
--   20261202_wasteland_exchange.sql, 20261204_wasteland_sector_map.sql, 20261204b_..._GRANTS.sql,
--   20261205_wasteland_exchange_align.sql, 20261205b_wasteland_exchange_GRANTS.sql
-- (exchange_rp_for_fp(n) and hand_over_daily_request() calls below resolve to the 20261205 versions via
--  their default arguments.)
-- The script ends by raising an exception on purpose, which rolls back EVERYTHING (nothing is left behind).
-- A red error reading "ALL TESTS PASSED (rolled back)" means SUCCESS.
-- Any other error message names the failing step.

do $$
declare
  v_tok3     uuid := gen_random_uuid();
  u_unlinked uuid := gen_random_uuid();
  u_linked   uuid := gen_random_uuid();
  u_dup      uuid := gen_random_uuid();
  v_kick_id  text := 'test-kick-' || replace(gen_random_uuid()::text, '-', '');
  v_kick_nm  text := 'TestKicker_' || substr(md5(random()::text), 1, 8);
  v_item_id  text;
  v_reward   int;
  r          jsonb;
  v_tok1     uuid;
  v_tok2     uuid;
  v_n        int;
  v_rp       int;
begin
  -- TEST-PROJECT GUARD: TestScav's id exists only on wasteland-test. Anywhere else, stop before touching anything.
  if not exists (select 1 from auth.users where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a') then
    raise exception 'STOPPED: this is not the wasteland-test project. Nothing was changed.';
  end if;

  -- ---------------------------------------------------------------- fixtures
  -- handle_new_user trigger creates the players rows (100 RP each)
  insert into auth.users (id, email) values
    (u_unlinked, 'unlinked-' || u_unlinked || '@test.invalid'),
    (u_linked,   'linked-'   || u_linked   || '@test.invalid'),
    (u_dup,      'dup-'      || u_dup      || '@test.invalid');
  assert (select count(*) from public.players where id in (u_unlinked, u_linked, u_dup)) = 3,
    'fixture: handle_new_user did not create players';

  perform set_config('rebel.trusted_write', 'on', true);
  update public.players
     set kick_id = v_kick_id, kick_username = v_kick_nm,
         discord_id = 'test-discord-' || u_linked, discord_username = 'tester',
         rebel_points = 250
   where id = u_linked;
  -- second linked player (used for the delete-at-zero hand-over and cross-player checks)
  update public.players
     set kick_id = v_kick_id || '-dup', kick_username = v_kick_nm || '_two',
         discord_id = 'test-discord-' || u_dup
   where id = u_dup;
  perform set_config('rebel.trusted_write', 'off', true);
  raise notice 'fixtures ok';

  -- ---------------------------------------------------------------- as authenticated: unlinked user
  set local role authenticated;
  perform set_config('request.jwt.claims',
    json_build_object('sub', u_unlinked, 'role', 'authenticated')::text, true);

  r := public.wasteland_exchange_rp_for_fp(1);
  assert r->>'error' = 'link_required', 'unlinked exchange should be link_required, got ' || r::text;
  r := public.wasteland_hand_over_daily_request();
  assert r->>'error' = 'link_required', 'unlinked hand-over should be link_required, got ' || r::text;
  raise notice 'PASS link_required (exchange + hand-over)';

  -- clients cannot call bot functions
  begin
    perform public.wasteland_claim_fp_tickets(v_kick_id);
    raise exception 'authenticated could call wasteland_claim_fp_tickets';
  exception when insufficient_privilege then
    raise notice 'PASS authenticated cannot call wasteland_claim_fp_tickets';
  end;

  -- clients cannot write tickets directly
  begin
    insert into public.wasteland_fp_tickets (player_id, kick_id, fp, source)
    values (u_unlinked, 'x', 1, 'exchange');
    raise exception 'authenticated could insert tickets';
  exception when insufficient_privilege then
    raise notice 'PASS authenticated cannot insert tickets';
  end;

  -- ---------------------------------------------------------------- as authenticated: linked user
  perform set_config('request.jwt.claims',
    json_build_object('sub', u_linked, 'role', 'authenticated')::text, true);

  r := public.wasteland_exchange_rp_for_fp(0);
  assert r->>'error' = 'invalid_amount', 'fp=0 should be invalid_amount, got ' || r::text;
  r := public.wasteland_exchange_rp_for_fp(10001);
  assert r->>'error' = 'invalid_amount', 'fp=10001 should be invalid_amount, got ' || r::text;

  r := public.wasteland_exchange_rp_for_fp(2);   -- 200 RP of 250
  assert (r->>'success')::boolean, 'exchange(2) failed: ' || r::text;
  assert (r->>'fp')::int = 2 and (r->>'rp_spent')::int = 200 and (r->>'new_rebel_points')::int = 50,
    'exchange(2) wrong numbers: ' || r::text;
  assert (r->>'ticket_id') is not null, 'exchange ticket_id missing';
  raise notice 'PASS exchange 2 FP for 200 RP';

  r := public.wasteland_exchange_rp_for_fp(1);   -- needs 100, has 50
  assert r->>'error' = 'insufficient_rp', 'expected insufficient_rp, got ' || r::text;
  raise notice 'PASS insufficient_rp';

  r := public.wasteland_get_my_pending_fp();
  assert (r->>'pending_fp')::int = 2, 'pending_fp should be 2, got ' || r::text;

  -- daily request (also works for anon)
  r := public.wasteland_get_daily_request();
  assert (r->>'success')::boolean, 'wasteland_get_daily_request failed (no eligible collectibles?): ' || r::text;
  v_item_id := r->'item'->>'id';
  v_reward  := (r->>'reward_fp')::int;
  assert v_item_id is not null and v_reward in (2, 4, 8, 20), 'bad daily item: ' || r::text;
  assert (r->>'owned_qty')::int = 0 and not (r->>'done_today')::boolean, 'daily owned/done wrong: ' || r::text;
  assert r->'item'->>'type' not in ('cupon', 'limited'), 'daily item has excluded type';
  raise notice 'daily item = % (reward % FP, rarity %)', v_item_id, v_reward, r->'item'->>'rarity';

  -- same answer for another caller (deterministic)
  perform set_config('request.jwt.claims',
    json_build_object('sub', u_unlinked, 'role', 'authenticated')::text, true);
  r := public.wasteland_get_daily_request();
  assert r->'item'->>'id' = v_item_id, 'another player sees a different daily item';
  -- since 20261205b the daily request is authenticated-only
  set local role anon;
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  begin
    perform public.wasteland_get_daily_request();
    raise exception 'anon could call wasteland_get_daily_request';
  exception when insufficient_privilege then null;
  end;
  raise notice 'PASS daily request deterministic; anon rejected';

  set local role authenticated;
  perform set_config('request.jwt.claims',
    json_build_object('sub', u_linked, 'role', 'authenticated')::text, true);

  r := public.wasteland_hand_over_daily_request();
  assert r->>'error' = 'not_owned', 'expected not_owned, got ' || r::text;
  raise notice 'PASS not_owned';

  -- give the item (as the owner role), twice, to test quantity decrement + delete-at-zero
  reset role;
  insert into public.player_inventory (player_id, collectible_id, quantity)
  values (u_linked, v_item_id, 2);
  set local role authenticated;
  perform set_config('request.jwt.claims',
    json_build_object('sub', u_linked, 'role', 'authenticated')::text, true);

  r := public.wasteland_hand_over_daily_request();
  assert (r->>'success')::boolean, 'hand-over failed: ' || r::text;
  assert (r->>'fp')::int = v_reward, 'hand-over fp mismatch: ' || r::text;
  raise notice 'PASS hand-over success (% FP, item %)', r->>'fp', r->>'item_name';

  r := public.wasteland_hand_over_daily_request();
  assert r->>'error' = 'already_done', 'expected already_done, got ' || r::text;
  raise notice 'PASS already_done';

  r := public.wasteland_get_daily_request();
  assert (r->>'done_today')::boolean and (r->>'owned_qty')::int = 1,
    'after hand-over done_today/owned_qty wrong: ' || r::text;

  r := public.wasteland_get_my_pending_fp();
  assert (r->>'pending_fp')::int = 2 + v_reward, 'pending_fp should be ' || (2 + v_reward) || ', got ' || r::text;
  assert jsonb_array_length(r->'tickets') = 2, 'expected 2 tickets in list';

  -- ---------------------------------------------------------------- back to owner: verify DB state
  reset role;
  select rebel_points into v_rp from public.players where id = u_linked;
  assert v_rp = 50, 'RP should be 50 after exchange, is ' || v_rp;
  select quantity into v_n from public.player_inventory where player_id = u_linked and collectible_id = v_item_id;
  assert v_n = 1, 'inventory qty should be 1 after hand-over, is ' || coalesce(v_n::text, 'null');
  assert (select count(*) from public.wasteland_daily_handins where player_id = u_linked) = 1, 'handin row missing';
  raise notice 'PASS db state (RP 50, qty 1, 1 handin, 2 tickets)';

  -- second player holds exactly 1 of today's item: hand-over must delete the inventory row (qty 1 -> gone)
  insert into public.player_inventory (player_id, collectible_id, quantity) values (u_dup, v_item_id, 1);
  set local role authenticated;
  perform set_config('request.jwt.claims',
    json_build_object('sub', u_dup, 'role', 'authenticated')::text, true);
  r := public.wasteland_hand_over_daily_request();
  assert (r->>'success')::boolean, 'second user hand-over failed: ' || r::text;
  reset role;
  assert not exists (select 1 from public.player_inventory where player_id = u_dup and collectible_id = v_item_id),
    'qty-1 hand-over should delete the inventory row';
  raise notice 'PASS delete-at-zero branch';

  -- unlinked user cannot SEE other players'' tickets (RLS) and cannot modify tickets / call bot functions
  set local role authenticated;
  perform set_config('request.jwt.claims',
    json_build_object('sub', u_unlinked, 'role', 'authenticated')::text, true);
  select count(*) into v_n from public.wasteland_fp_tickets;
  assert v_n = 0, 'unlinked user can see other players tickets: ' || v_n;
  begin
    update public.wasteland_fp_tickets set paid_at = now();
    raise exception 'authenticated could update tickets';
  exception when insufficient_privilege then
    raise notice 'PASS authenticated cannot update tickets';
  end;
  begin
    perform public.wasteland_mark_fp_tickets_paid(v_tok3);
    raise exception 'authenticated could call mark_paid';
  exception when insufficient_privilege then
    raise notice 'PASS authenticated cannot call mark_paid';
  end;
  begin
    perform public.wasteland_release_fp_tickets(v_tok3);
    raise exception 'authenticated could call release';
  exception when insufficient_privilege then
    raise notice 'PASS authenticated cannot call release';
  end;
  begin
    perform public.wasteland_claim_fp_tickets(v_kick_id);
    raise exception 'authenticated could call claim';
  exception when insufficient_privilege then
    raise notice 'PASS authenticated cannot call claim';
  end;

  -- anon cannot exchange
  set local role anon;
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  begin
    perform public.wasteland_exchange_rp_for_fp(1);
    raise exception 'anon could call exchange';
  exception when insufficient_privilege then
    raise notice 'PASS anon cannot call exchange';
  end;
  reset role;

  -- ---------------------------------------------------------------- service role: bot flow
  set local role service_role;

  r := public.wasteland_claim_fp_tickets(null);
  assert r->>'error' = 'missing_identifier', 'expected missing_identifier, got ' || r::text;

  r := public.wasteland_claim_fp_tickets('no-such-kick-id');
  assert r->>'error' = 'not_found', 'expected not_found, got ' || r::text;

  r := public.wasteland_claim_fp_tickets(v_kick_id);   -- by id
  assert (r->>'success')::boolean and (r->>'count')::int = 2 and (r->>'total_fp')::int = 2 + v_reward,
    'first claim wrong: ' || r::text;
  v_tok1 := (r->>'claim_token')::uuid;
  assert v_tok1 is not null, 'claim_token missing';
  assert jsonb_typeof(r->'ticket_ids') = 'array' and jsonb_array_length(r->'ticket_ids') = 2, 'ticket_ids wrong: ' || r::text;
  assert (r->'ticket_ids'->>0)::bigint < (r->'ticket_ids'->>1)::bigint, 'ticket_ids not ordered';
  assert jsonb_typeof(r->'tickets') = 'array' and jsonb_array_length(r->'tickets') = 2, 'tickets wrong: ' || r::text;
  assert (r->'tickets'->0->>'id')::bigint = (r->'ticket_ids'->>0)::bigint
     and (r->'tickets'->1->>'id')::bigint = (r->'ticket_ids'->>1)::bigint, 'tickets ids do not match ticket_ids: ' || r::text;
  assert (r->'tickets'->0->>'fp')::int + (r->'tickets'->1->>'fp')::int = (r->>'total_fp')::int
     and (r->'tickets'->0->>'fp')::int > 0 and (r->'tickets'->1->>'fp')::int > 0, 'tickets fp do not sum to total_fp: ' || r::text;
  raise notice 'PASS claim #1 -> % tickets, % FP', r->>'count', r->>'total_fp';

  r := public.wasteland_claim_fp_tickets(v_kick_id);
  assert (r->>'count')::int = 0 and (r->>'total_fp')::int = 0, 'second claim should be empty: ' || r::text;
  raise notice 'PASS claim #2 empty (already claimed)';

  r := public.wasteland_mark_fp_tickets_paid(v_tok1);
  assert (r->>'count')::int = 2, 'mark paid should hit 2: ' || r::text;
  r := public.wasteland_mark_fp_tickets_paid(v_tok1);
  assert (r->>'count')::int = 0, 'mark paid twice should hit 0: ' || r::text;
  assert (r->>'paid')::int = 2, 'mark paid twice should report paid=2: ' || r::text;

  r := public.wasteland_claim_fp_tickets(v_kick_id);
  assert (r->>'count')::int = 0, 'claim after paid should be empty: ' || r::text;
  raise notice 'PASS mark paid, then claim empty';

  -- release path: new ticket, claim, release, claim again
  reset role;
  insert into public.wasteland_fp_tickets (player_id, kick_id, kick_username_at_create, fp, source, ref)
  values (u_linked, v_kick_id, v_kick_nm, 5, 'exchange', '500');
  set local role service_role;

  r := public.wasteland_claim_fp_tickets(null);   -- no identifier again, just to be sure it stays an error
  assert r->>'error' = 'missing_identifier';

  r := public.wasteland_claim_fp_tickets(v_kick_id);
  assert (r->>'count')::int = 1 and (r->>'total_fp')::int = 5, 'claim of new ticket wrong: ' || r::text;
  v_tok2 := (r->>'claim_token')::uuid;
  assert v_tok2 <> v_tok1, 'tokens should differ';

  r := public.wasteland_claim_fp_tickets(v_kick_id);
  assert (r->>'count')::int = 0, 'claimed ticket should not be claimable: ' || r::text;

  r := public.wasteland_release_fp_tickets(v_tok2);
  assert (r->>'count')::int = 1, 'release should hit 1: ' || r::text;

  r := public.wasteland_claim_fp_tickets(v_kick_id);
  assert (r->>'count')::int = 1 and (r->>'total_fp')::int = 5, 'claim after release wrong: ' || r::text;
  v_tok2 := (r->>'claim_token')::uuid;
  raise notice 'PASS release then re-claim';

  -- stale claim (older than 1 hour) becomes claimable again; releasing a paid token does nothing
  reset role;
  update public.wasteland_fp_tickets set claimed_at = now() - interval '61 minutes'
   where claim_token = v_tok2;
  set local role service_role;
  r := public.wasteland_claim_fp_tickets(v_kick_id || '-nope');
  assert r->>'error' = 'not_found', 'unknown kick_id should be not_found: ' || r::text;
  r := public.wasteland_claim_fp_tickets(v_kick_id);
  assert (r->>'count')::int = 1, 'stale claim should be re-claimable: ' || r::text;
  v_tok1 := (r->>'claim_token')::uuid;
  r := public.wasteland_mark_fp_tickets_paid(v_tok1);
  assert (r->>'count')::int = 1;
  r := public.wasteland_release_fp_tickets(v_tok1);
  assert (r->>'count')::int = 0, 'release of paid tickets must do nothing: ' || r::text;
  raise notice 'PASS stale claim reclaim, paid tickets immune to release';

  reset role;
  assert (select count(*) from public.wasteland_fp_tickets
           where player_id = u_linked and paid_at is null) = 0, 'all tickets should be paid at the end';

  raise exception 'ALL TESTS PASSED (rolled back)';
end $$;
