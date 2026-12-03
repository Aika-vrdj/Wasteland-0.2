-- exchange_unlock_testscav_TEST_ONLY.sql
-- TEST PROJECT ONLY (wasteland-test). NEVER run on the live project.
-- Links the dev test player "TestScav" to FAKE Kick + Discord ids so the EXCHANGE tab unlocks,
-- and tops it up to 2,000 RP so trades can be tested. COMMITS (meant to stay on TEST).
-- The fake Kick id is not a real account, so Pizza Brain will never pay these tickets.
-- Undo: the commented block at the bottom.

do $$
declare
  v_n int;
begin
  -- TEST-PROJECT GUARD: TestScav's id exists only on wasteland-test. Anywhere else, stop before touching anything.
  if not exists (select 1 from auth.users where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a') then
    raise exception 'STOPPED: this is not the wasteland-test project. Nothing was changed.';
  end if;
  perform set_config('rebel.trusted_write', 'on', true);
  update public.players
     set kick_id = 'test-kick-testscav', kick_username = 'testscav_kick',
         discord_id = coalesce(discord_id, 'test-discord-testscav'),
         discord_username = coalesce(discord_username, 'testscav'),
         rebel_points = greatest(rebel_points, 2000)
   where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a' and username = 'TestScav';
  get diagnostics v_n = row_count;
  perform set_config('rebel.trusted_write', 'off', true);
  if v_n <> 1 then
    raise exception 'Expected exactly 1 player named TestScav, found %', v_n;
  end if;
end $$;

select username, rebel_points, kick_username, discord_username
  from public.players where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a' and username = 'TestScav';

-- Undo (TEST only):
-- do $$ begin
--   perform set_config('rebel.trusted_write', 'on', true);
--   update public.players set kick_id = null, kick_username = null where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a' and username = 'TestScav';
--   perform set_config('rebel.trusted_write', 'off', true);
-- end $$;
