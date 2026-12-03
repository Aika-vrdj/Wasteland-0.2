-- raid_rehearsal_start_TEST_ONLY.sql
-- TEST PROJECT ONLY (wasteland-test). NEVER run on the live project.
-- Sets up a browser rehearsal of the launch raid on TEST. COMMITS (stays on TEST until the reset script runs).
--   1. Gives TestScav 6 copies of three active items, so the raiders have extras to take.
--   2. Runs the raid on all TEST inventories (backup + log + reports, as on launch night).
--   3. Opens the launch window now: launch started 1 hour ago, recovery + gift open for 1 day.
--   4. Recovery chance 100% so the very first sweep shows "Recovered from the raiders".
--   5. Adds a throwaway gift item 'rehearsal-gift' and points event_item_id at it.
-- Undo all of it with raid_rehearsal_reset_TEST_ONLY.sql.

do $$
declare
  v_uid uuid;
  v_img text;
begin
  -- TEST-PROJECT GUARD
  if not exists (select 1 from auth.users where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a') then
    raise exception 'STOPPED: this is not the wasteland-test project. Nothing was changed.';
  end if;
  select id into v_uid from public.players where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a' and username = 'TestScav';
  if v_uid is null then
    raise exception 'No player named TestScav on this project';
  end if;

  -- 1. extras for TestScav (one legendary, one rare, one common if available)
  insert into public.player_inventory (player_id, collectible_id, quantity)
  select v_uid, c.id, 6
    from (select distinct on (rarity) id, rarity from public.collectibles
           where is_active and rarity::text in ('legendary', 'rare', 'common')
           order by rarity, id) c
  on conflict (player_id, collectible_id) do update
    set quantity = greatest(public.player_inventory.quantity, 6);

  -- 2. the raid
  raise notice 'raid: %', public.wasteland_run_raid();

  -- 5. throwaway gift item (borrows an existing picture)
  select image_url into v_img from public.collectibles where is_active and rarity::text = 'legendary' order by id limit 1;
  insert into public.collectibles (id, name, description, image_url, rarity, type, is_active)
  values ('rehearsal-gift', 'Rehearsal Gift', 'Test only: rehearsal gift', v_img, 'legendary', 'limited', false)
  on conflict (id) do nothing;

  -- 3 + 4. open the window now
  update public.wasteland_launch_settings
     set launch_at = now() - interval '1 hour',
         recovery_until = now() + interval '1 day',
         event_claim_until = now() + interval '1 day',
         recovery_chance_pct = 100,
         event_item_id = 'rehearsal-gift';
end $$;
