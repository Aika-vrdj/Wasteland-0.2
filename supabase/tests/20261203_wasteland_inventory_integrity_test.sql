-- Test for 20261203_wasteland_inventory_integrity.sql.
-- TEST PROJECT ONLY - NEVER run this against the live project.
-- Run in the TEST project's SQL editor AFTER the migration has been applied.
-- The script ends by raising an exception on purpose, which rolls back EVERYTHING (nothing is left behind).
-- A red error reading "ALL TESTS PASSED (rolled back)" means SUCCESS.
-- Any other error message names the failing step.
--
-- Ordering: the migration already added the unique constraint, so step 1 drops it INSIDE this transaction
-- (rolled back at the end), builds duplicates for fake players, runs the merge, then re-adds the constraint
-- so the gacha / sell / upsert tests run against the real post-migration schema.

do $$
declare
  u_dup     uuid := gen_random_uuid();   -- duplicate-merge fixture
  u_roll    uuid := gen_random_uuid();   -- owns every active item, rolls repeatedly
  u_fresh   uuid := gen_random_uuid();   -- empty inventory, first roll
  u_sell    uuid := gen_random_uuid();   -- sell_all_extras
  u_sell2   uuid := gen_random_uuid();   -- same layout, sold with sell_all_duplicates (price cross-check)
  u_touch   uuid := gen_random_uuid();   -- last_sign_in
  d_ok      uuid := gen_random_uuid();   -- discord: free id (provider_id)
  d_taken   uuid := gen_random_uuid();   -- discord: id already used by d_owner
  d_owner   uuid := gen_random_uuid();
  d_race_a  uuid := gen_random_uuid();   -- discord: two players, same identity id
  d_race_b  uuid := gen_random_uuid();
  d_sub     uuid := gen_random_uuid();   -- discord: only identity_data.sub
  d_keep    uuid := gen_random_uuid();   -- discord: already has an id, must stay unchanged
  v_tag     text := replace(gen_random_uuid()::text, '-', '');
  v_common  text; v_uncommon text; v_rare text; v_legendary text;
  r         jsonb;
  j         json;
  v_n       int;
  v_n2      int;
  v_units   bigint;
  v_units2  bigint;
  v_rp      int;
  v_ts      timestamptz;
  v_ts2     timestamptz;
  v_early_acq timestamptz := now() - interval '10 days';
  v_early_cr  timestamptz := now() - interval '20 days';
  v_rows_before int;
  v_ok      int;
  v_ident   boolean := true;
  v_skip    text;
  v_item    text;
begin
  -- ---------------------------------------------------------------- fixtures
  select id into v_common    from public.collectibles where is_active is true and rarity = 'common'    order by id limit 1;
  select id into v_uncommon  from public.collectibles where is_active is true and rarity = 'uncommon'  order by id limit 1;
  select id into v_rare      from public.collectibles where is_active is true and rarity = 'rare'      order by id limit 1;
  select id into v_legendary from public.collectibles where is_active is true and rarity = 'legendary' order by id limit 1;
  assert v_common is not null and v_uncommon is not null and v_rare is not null and v_legendary is not null,
    'fixture: need at least one is_active collectible of EACH rarity (common, uncommon, rare, legendary) in the test DB';
  assert (select count(distinct rarity) from public.collectibles where is_active is true) >= 4,
    'fixture: every rarity must have at least one is_active collectible (gacha rolls only pick active items)';

  insert into auth.users (id, email)
  select x, 'inv-' || x || '@test.invalid'
  from unnest(array[u_dup, u_roll, u_fresh, u_sell, u_sell2, u_touch,
                    d_ok, d_taken, d_owner, d_race_a, d_race_b, d_sub, d_keep]) as x;
  assert (select count(*) from public.players where id in
            (u_dup, u_roll, u_fresh, u_sell, u_sell2, u_touch, d_ok, d_taken, d_owner, d_race_a, d_race_b, d_sub, d_keep)) = 13,
    'fixture: handle_new_user did not create all players';
  raise notice 'fixtures ok';

  -- ================================================================ 1. merge duplicates
  alter table public.player_inventory drop constraint player_inventory_player_collectible_key;

  -- item A: 3 rows (qty 2,3,4), the qty-3 row is the oldest
  insert into public.player_inventory (player_id, collectible_id, quantity, acquired_at, created_at) values
    (u_dup, v_common, 2, now() - interval '1 day',  now() - interval '2 days'),
    (u_dup, v_common, 3, v_early_acq,               v_early_cr),
    (u_dup, v_common, 4, now() - interval '5 days', now() - interval '6 days');
  -- item B: 2 rows (1,1)
  insert into public.player_inventory (player_id, collectible_id, quantity) values
    (u_dup, v_rare, 1), (u_dup, v_rare, 1);
  -- item C: single row, must stay untouched
  insert into public.player_inventory (player_id, collectible_id, quantity) values (u_dup, v_legendary, 5);
  -- another player's duplicate pair, to prove pairs are merged independently
  insert into public.player_inventory (player_id, collectible_id, quantity) values
    (u_sell2, v_common, 1), (u_sell2, v_common, 1);

  select sum(quantity) into v_units from public.player_inventory where player_id in (u_dup, u_sell2);
  assert v_units = 9 + 2 + 5 + 2, 'fixture units wrong: ' || v_units;

  r := public.wasteland_merge_duplicate_inventory();
  assert (r->>'success')::boolean, 'merge failed: ' || r::text;
  assert (r->>'pairs_merged')::int >= 3 and (r->>'rows_removed')::int >= 4,
    'merge counts too low (expected >=3 pairs, >=4 rows): ' || r::text;

  select count(*), sum(quantity) into v_n, v_units2 from public.player_inventory where player_id = u_dup;
  assert v_n = 3, 'u_dup should have 3 rows after merge, has ' || v_n;
  assert v_units2 = 16, 'u_dup units must stay 16, is ' || v_units2;
  select quantity, acquired_at, created_at into v_n, v_ts, v_ts2
    from public.player_inventory where player_id = u_dup and collectible_id = v_common;
  assert v_n = 9, 'merged common qty should be 9, is ' || v_n;
  assert v_ts = v_early_acq and v_ts2 = v_early_cr, 'merged row must keep the earliest acquired_at/created_at';
  assert (select quantity from public.player_inventory where player_id = u_dup and collectible_id = v_rare) = 2,
    'merged rare qty should be 2';
  assert (select quantity from public.player_inventory where player_id = u_dup and collectible_id = v_legendary) = 5,
    'untouched legendary row changed';
  assert (select quantity from public.player_inventory where player_id = u_sell2 and collectible_id = v_common) = 2
     and (select count(*) from public.player_inventory where player_id = u_sell2) = 1,
    'second player pair not merged correctly';
  raise notice 'PASS merge: sums preserved, earliest dates kept, single rows untouched';

  r := public.wasteland_merge_duplicate_inventory();
  assert (r->>'pairs_merged')::int = 0 and (r->>'rows_removed')::int = 0, 'merge must be idempotent: ' || r::text;
  raise notice 'PASS merge idempotent';

  -- put the constraint back for the rest of the test
  alter table public.player_inventory
    add constraint player_inventory_player_collectible_key unique (player_id, collectible_id);
  begin
    insert into public.player_inventory (player_id, collectible_id, quantity) values (u_dup, v_common, 1);
    raise exception 'duplicate insert was accepted';
  exception when unique_violation then
    raise notice 'PASS unique constraint rejects duplicates';
  end;
  -- reset sell fixture: u_sell2 no longer needed with 2 common; leave it, rebuilt below
  delete from public.player_inventory where player_id in (u_dup, u_sell2);

  -- clients cannot call the maintenance functions
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_dup, 'role', 'authenticated')::text, true);
  begin
    perform public.wasteland_merge_duplicate_inventory();
    raise exception 'authenticated could call merge';
  exception when insufficient_privilege then
    raise notice 'PASS authenticated cannot call merge';
  end;
  begin
    perform public.wasteland_backfill_discord_identities();
    raise exception 'authenticated could call discord backfill';
  exception when insufficient_privilege then
    raise notice 'PASS authenticated cannot call discord backfill';
  end;
  reset role;

  -- ================================================================ 2. gacha upsert
  -- u_roll owns 1 of EVERY active collectible, so every roll must hit an existing row.
  insert into public.player_inventory (player_id, collectible_id, quantity)
  select u_roll, id, 1 from public.collectibles where is_active = true;
  select count(*), sum(quantity) into v_rows_before, v_units from public.player_inventory where player_id = u_roll;
  assert v_rows_before > 0, 'fixture: no active collectibles';

  perform set_config('rebel.trusted_write', 'on', true);
  update public.players set rebel_points = 1000 where id = u_roll;
  update public.players set rebel_points = 100  where id = u_fresh;
  perform set_config('rebel.trusted_write', 'off', true);

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_roll, 'role', 'authenticated')::text, true);

  j := public.perform_gacha_roll();
  r := j::jsonb;
  assert (r->>'success')::boolean, 'single roll failed: ' || r::text;
  assert (r->>'new_rebel_points')::int = 990, 'roll should cost 10 RP: ' || r::text;
  v_item := r->'item'->>'id';
  reset role;
  select count(*), sum(quantity) into v_n, v_units2 from public.player_inventory where player_id = u_roll;
  assert v_n = v_rows_before, 'roll on existing item must not add a row (rows ' || v_rows_before || ' -> ' || v_n || ')';
  assert v_units2 = v_units + 1, 'roll must add exactly 1 unit (' || v_units || ' -> ' || v_units2 || ')';
  assert (select quantity from public.player_inventory where player_id = u_roll and collectible_id = v_item) = 2,
    'rolled item should now have quantity 2';
  raise notice 'PASS gacha increments exactly one unit on an existing item (item %)', v_item;

  -- 20 more rolls: totals must track successes exactly, never a duplicate row or error
  v_ok := 0;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_roll, 'role', 'authenticated')::text, true);
  for i in 1..20 loop
    r := public.perform_gacha_roll()::jsonb;
    if (r->>'success')::boolean then v_ok := v_ok + 1; end if;
  end loop;
  reset role;
  select count(*), sum(quantity) into v_n, v_units2 from public.player_inventory where player_id = u_roll;
  assert v_ok > 0, 'no roll succeeded in 20 tries';
  assert v_n = v_rows_before and v_units2 = v_units + 1 + v_ok,
    'after 20 rolls: rows ' || v_n || ' units ' || v_units2 || ' expected units ' || (v_units + 1 + v_ok);
  select rebel_points into v_rp from public.players where id = u_roll;
  assert v_rp = 1000 - 10 * (1 + v_ok), 'RP after rolls wrong: ' || v_rp;
  raise notice 'PASS 20 further rolls (% ok): units and RP consistent, one row per item', v_ok;

  -- fresh player: first roll creates exactly one row with qty 1
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_fresh, 'role', 'authenticated')::text, true);
  r := public.perform_gacha_roll()::jsonb;
  assert (r->>'success')::boolean, 'fresh roll failed: ' || r::text;
  assert r ? 'xp_gained' and r ? 'new_level' and r ? 'new_xp' and r ? 'item', 'roll return shape changed: ' || r::text;
  reset role;
  assert (select count(*) from public.player_inventory where player_id = u_fresh) = 1
     and (select quantity from public.player_inventory where player_id = u_fresh) = 1,
    'fresh roll should create one row with qty 1';
  assert (select rebel_points from public.players where id = u_fresh) = 90, 'fresh roll RP wrong';

  -- not enough RP
  perform set_config('rebel.trusted_write', 'on', true);
  update public.players set rebel_points = 9 where id = u_fresh;
  perform set_config('rebel.trusted_write', 'off', true);
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_fresh, 'role', 'authenticated')::text, true);
  r := public.perform_gacha_roll()::jsonb;
  assert not (r->>'success')::boolean and r->>'error' = 'Not enough Rebel Points', 'low RP roll should fail: ' || r::text;
  reset role;
  raise notice 'PASS fresh-player roll, return shape, insufficient RP';

  -- ================================================================ 3. sell_all_extras
  -- u_sell: common x4 (3 extra * 5), uncommon x3 (2 * 10), rare x1 (0), legendary x2 (1 * 100) = 6 units, 135 RP, 3 items
  insert into public.player_inventory (player_id, collectible_id, quantity) values
    (u_sell, v_common, 4), (u_sell, v_uncommon, 3), (u_sell, v_rare, 1), (u_sell, v_legendary, 2);
  -- u_sell2: identical layout, sold the old way for a price cross-check
  insert into public.player_inventory (player_id, collectible_id, quantity) values
    (u_sell2, v_common, 4), (u_sell2, v_uncommon, 3), (u_sell2, v_rare, 1), (u_sell2, v_legendary, 2);
  perform set_config('rebel.trusted_write', 'on', true);
  update public.players set rebel_points = 50 where id in (u_sell, u_sell2);
  perform set_config('rebel.trusted_write', 'off', true);
  select sum(quantity) into v_units from public.player_inventory where player_id = u_roll;   -- bystander

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_sell, 'role', 'authenticated')::text, true);
  r := public.wasteland_sell_all_extras();
  assert (r->>'success')::boolean, 'sell_all_extras failed: ' || r::text;
  assert (r->>'units_sold')::int = 6 and (r->>'rp_gained')::int = 135
     and (r->>'new_rebel_points')::int = 185 and (r->>'items_affected')::int = 3,
    'sell_all_extras wrong numbers: ' || r::text;

  r := public.wasteland_sell_all_extras();
  assert not (r->>'success')::boolean and r->>'error' = 'nothing_to_sell', 'second call should be nothing_to_sell: ' || r::text;

  -- price cross-check with the existing per-item function
  perform set_config('request.jwt.claims', json_build_object('sub', u_sell2, 'role', 'authenticated')::text, true);
  v_n := 0; v_n2 := 0;
  foreach v_item in array array[v_common, v_uncommon, v_legendary] loop
    j := public.sell_all_duplicates(v_item);
    r := j::jsonb;
    assert (r->>'success')::boolean, 'sell_all_duplicates failed for ' || v_item || ': ' || r::text;
    v_n := v_n + (r->>'rp_gained')::int;
    v_n2 := v_n2 + (r->>'units_sold')::int;
  end loop;
  assert v_n = 135 and v_n2 = 6, 'sell_all_duplicates totals differ from sell_all_extras: rp ' || v_n || ' units ' || v_n2;
  reset role;

  assert (select rebel_points from public.players where id = u_sell) = 185, 'u_sell RP wrong in DB';
  assert (select rebel_points from public.players where id = u_sell2) = 185, 'u_sell2 RP wrong in DB';
  assert (select count(*) from public.player_inventory where player_id = u_sell) = 4
     and (select sum(quantity) from public.player_inventory where player_id = u_sell) = 4
     and not exists (select 1 from public.player_inventory where player_id = u_sell and quantity <> 1),
    'after selling every item must remain with qty 1 (4 rows, 4 units)';
  assert (select sum(quantity) from public.player_inventory where player_id = u_roll) = v_units, 'bystander inventory changed';
  raise notice 'PASS sell_all_extras (6 units, 135 RP, 3 items) matches sell_all_duplicates; keeps 1 of each';

  -- anon cannot call it
  set local role anon;
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  begin
    perform public.wasteland_sell_all_extras();
    raise exception 'anon could call sell_all_extras';
  exception when insufficient_privilege then
    raise notice 'PASS anon cannot call sell_all_extras';
  end;
  begin
    perform public.wasteland_touch_last_sign_in();
    raise exception 'anon could call touch_last_sign_in';
  exception when insufficient_privilege then
    raise notice 'PASS anon cannot call touch_last_sign_in';
  end;
  reset role;

  -- ================================================================ 4. touch_last_sign_in
  -- earlier calls to the (unchanged) sell/gacha functions leave rebel.trusted_write on for the rest of the transaction;
  -- switch it off so the touch function is proven to work WITHOUT trusted_write
  perform set_config('rebel.trusted_write', 'off', true);
  assert (select last_sign_in from public.players where id = u_touch) is null, 'fixture: last_sign_in should start null';
  select rebel_points into v_rp from public.players where id = u_touch;

  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_touch, 'role', 'authenticated')::text, true);
  r := public.wasteland_touch_last_sign_in();
  assert (r->>'success')::boolean and (r->>'updated')::boolean, 'first touch should update: ' || r::text;
  r := public.wasteland_touch_last_sign_in();
  assert (r->>'success')::boolean and not (r->>'updated')::boolean, 'immediate second touch must be rate limited: ' || r::text;
  reset role;
  select last_sign_in into v_ts from public.players where id = u_touch;
  assert v_ts is not null, 'last_sign_in not set';

  -- 5 minutes ago: still limited, value unchanged
  update public.players set last_sign_in = now() - interval '5 minutes' where id = u_touch;
  select last_sign_in into v_ts from public.players where id = u_touch;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_touch, 'role', 'authenticated')::text, true);
  r := public.wasteland_touch_last_sign_in();
  assert not (r->>'updated')::boolean, '5 minute old value must not update: ' || r::text;
  reset role;
  assert (select last_sign_in from public.players where id = u_touch) = v_ts, 'rate-limited touch changed the value';

  -- 11 minutes ago: updates again
  update public.players set last_sign_in = now() - interval '11 minutes' where id = u_touch;
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_touch, 'role', 'authenticated')::text, true);
  r := public.wasteland_touch_last_sign_in();
  assert (r->>'updated')::boolean, '11 minute old value should update: ' || r::text;
  reset role;
  assert (select last_sign_in from public.players where id = u_touch) > now() - interval '1 minute', 'last_sign_in not refreshed';
  assert (select rebel_points from public.players where id = u_touch) = v_rp, 'touch must not change rebel_points';
  raise notice 'PASS touch_last_sign_in (set, rate limit at <10 min, refresh after >10 min)';

  -- ================================================================ 5. discord backfill
  -- fixture identities; skipped gracefully if this project's auth.identities has a different shape
  begin
    insert into auth.identities (provider_id, user_id, identity_data, provider) values
      ('tdisc-ok-'    || v_tag, d_ok,     jsonb_build_object('provider_id', 'tdisc-ok-' || v_tag, 'global_name', 'OkName', 'name', 'ignored'), 'discord'),
      ('tdisc-taken-' || v_tag, d_taken,  jsonb_build_object('provider_id', 'tdisc-taken-' || v_tag, 'global_name', 'TakenName'), 'discord'),
      ('tdisc-race-'  || v_tag, d_race_a, jsonb_build_object('provider_id', 'tdisc-race-' || v_tag, 'global_name', 'RaceA'), 'discord'),
      ('tdisc-raceb-' || v_tag, d_race_b, jsonb_build_object('provider_id', 'tdisc-race-' || v_tag, 'global_name', 'RaceB'), 'discord'),
      ('tdisc-sub-'   || v_tag, d_sub,    jsonb_build_object('sub', 'tdisc-sub-' || v_tag, 'name', 'SubName'), 'discord'),
      ('tdisc-new-'   || v_tag, d_keep,   jsonb_build_object('provider_id', 'tdisc-new-' || v_tag, 'global_name', 'ShouldNotApply'), 'discord');
  exception when others then
    v_ident := false;
    v_skip := sqlerrm;
    raise notice 'SKIPPED discord backfill test: cannot insert into auth.identities here (%)', sqlerrm;
  end;

  if v_ident then
    perform set_config('rebel.trusted_write', 'on', true);
    update public.players set discord_id = 'tdisc-taken-' || v_tag, discord_username = 'Owner' where id = d_owner;
    update public.players set discord_id = 'tdisc-keep-' || v_tag, discord_username = 'KeepName' where id = d_keep;
    perform set_config('rebel.trusted_write', 'off', true);

    r := public.wasteland_backfill_discord_identities();
    assert (r->>'success')::boolean, 'backfill failed: ' || r::text;
    -- d_ok, d_sub, one of the race pair = 3 filled; d_taken + the other race player = 2 skipped (>= because other
    -- real players in the test DB may also qualify)
    assert (r->>'backfilled')::int >= 3 and (r->>'skipped')::int >= 2, 'backfill counts too low: ' || r::text;

    assert (select discord_id || '|' || discord_username from public.players where id = d_ok)
           = 'tdisc-ok-' || v_tag || '|OkName', 'd_ok not backfilled with provider_id/global_name';
    assert (select discord_id || '|' || discord_username from public.players where id = d_sub)
           = 'tdisc-sub-' || v_tag || '|SubName', 'd_sub not backfilled with sub/name fallback';
    assert (select discord_id from public.players where id = d_taken) is null, 'd_taken must be skipped (id used by d_owner)';
    assert (select discord_id from public.players where id = d_owner) = 'tdisc-taken-' || v_tag, 'owner changed';
    assert (select count(*) from public.players where id in (d_race_a, d_race_b)
              and discord_id = 'tdisc-race-' || v_tag) = 1, 'exactly one of the race pair must get the id';
    assert (select discord_id || '|' || discord_username from public.players where id = d_keep)
           = 'tdisc-keep-' || v_tag || '|KeepName', 'player with existing discord_id must stay unchanged';

    r := public.wasteland_backfill_discord_identities();
    assert (r->>'backfilled')::int = 0, 'second backfill run should change nothing: ' || r::text;
    raise notice 'PASS discord backfill (fill, sub fallback, taken-id skip, race pair, existing untouched, idempotent)';
  end if;

  -- trusted_write must not be left on by the maintenance functions: a direct client-style RP edit still fails
  assert coalesce(current_setting('rebel.trusted_write', true), '') <> 'on', 'trusted_write left on';
  set local role authenticated;
  perform set_config('request.jwt.claims', json_build_object('sub', u_touch, 'role', 'authenticated')::text, true);
  begin
    update public.players set rebel_points = rebel_points + 1 where id = u_touch;
    raise exception 'client could edit rebel_points directly';
  exception when raise_exception then
    if sqlerrm not like 'rebel_points, xp, level%' then raise; end if;
    raise notice 'PASS direct rebel_points edit still blocked';
  end;
  reset role;

  if not v_ident then
    raise exception 'TESTS PASSED EXCEPT DISCORD BACKFILL - SKIPPED: % (rolled back)', v_skip;
  end if;

  raise exception 'ALL TESTS PASSED (rolled back) - sections: merge, constraint, gacha, sell_all_extras, touch_last_sign_in, discord backfill';
end $$;
