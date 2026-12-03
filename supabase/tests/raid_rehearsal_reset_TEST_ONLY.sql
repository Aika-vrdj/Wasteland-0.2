-- raid_rehearsal_reset_TEST_ONLY.sql
-- TEST PROJECT ONLY (wasteland-test). NEVER run on the live project.
-- Undoes raid_rehearsal_start_TEST_ONLY.sql: gives the raided items back (wasteland_undo_raid), clears the raid
-- tables so the raid can be rehearsed again, removes the rehearsal gift, and puts the launch settings back to the
-- real defaults. COMMITS. TestScav keeps the 6 extra copies from the start script (harmless on TEST).

do $$
begin
  -- TEST-PROJECT GUARD
  if not exists (select 1 from auth.users where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a') then
    raise exception 'STOPPED: this is not the wasteland-test project. Nothing was changed.';
  end if;

  if exists (select 1 from public.wasteland_raid_runs where undone_at is null) then
    raise notice 'undo: %', public.wasteland_undo_raid();
  end if;

  delete from public.wasteland_raid_reports;
  delete from public.wasteland_raid_log;
  delete from public.wasteland_raid_backup;
  delete from public.wasteland_raid_runs;

  update public.wasteland_launch_settings
     set launch_at = '2026-12-12T01:00:00Z',
         recovery_until = '2026-12-19T01:00:00Z',
         event_claim_until = '2026-12-19T01:00:00Z',
         recovery_chance_pct = 25,
         raid_share_pct = 30,
         event_item_id = null;

  delete from public.wasteland_event_claims where collectible_id = 'rehearsal-gift';
  delete from public.player_inventory where collectible_id = 'rehearsal-gift';
  delete from public.collectibles where id = 'rehearsal-gift';
end $$;
