-- wasteland_mail_seed_TEST_ONLY.sql
-- TEST PROJECT ONLY (wasteland-test). NEVER run on the live project.
-- Creates (or reuses) a fake player "wmail-test" linked to YOUR Kick account id, gives it 300 RP,
-- and buys 2 FP through the real wasteland_exchange_rp_for_fp -> leaves ONE unpaid 2 FP ticket.
-- Unlike the self-test, this one COMMITS (the ticket must stay so Pizza Brain can pay it).
--
-- BEFORE RUNNING: replace PASTE_KICK_ID_HERE below with your numeric Kick user id
-- (the value of KICK_BROADCASTER_USER_ID in Streambrain\.env). Keep the quotes.
-- Safe to run again: each run adds another unpaid 2 FP ticket.

do $$
declare
  v_kick_id text := 'PASTE_KICK_ID_HERE';
  v_uid uuid;
  r jsonb;
begin
  -- TEST-PROJECT GUARD: TestScav's id exists only on wasteland-test. Anywhere else, stop before touching anything.
  if not exists (select 1 from auth.users where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a') then
    raise exception 'STOPPED: this is not the wasteland-test project. Nothing was changed.';
  end if;
  if v_kick_id !~ '^[0-9]+$' then
    raise exception 'Put your numeric Kick id in v_kick_id first (got %)', v_kick_id;
  end if;

  select id into v_uid from auth.users where email = 'wmail-test@test.invalid';
  if v_uid is null then
    v_uid := gen_random_uuid();
    insert into auth.users (id, email) values (v_uid, 'wmail-test@test.invalid');
  end if;

  -- free the Kick id if another test row holds it (kick_id is unique)
  perform set_config('rebel.trusted_write', 'on', true);
  update public.players set kick_id = null, kick_username = null
   where kick_id = v_kick_id and id <> v_uid;
  update public.players
     set kick_id = v_kick_id, kick_username = 'aika_vrdj',
         discord_id = 'wmail-test-discord', discord_username = 'wmail-test',
         rebel_points = greatest(rebel_points, 300)
   where id = v_uid;
  perform set_config('rebel.trusted_write', 'off', true);

  -- buy 2 FP as that player, through the real website function
  set local role authenticated;
  perform set_config('request.jwt.claims',
    json_build_object('sub', v_uid, 'role', 'authenticated')::text, true);
  r := public.wasteland_exchange_rp_for_fp(2);
  reset role;

  if not coalesce((r->>'success')::boolean, false) then
    raise exception 'exchange failed: %', r;
  end if;
  raise notice 'seeded: %', r;
end $$;

-- what is waiting for Pizza Brain (should show a 2 FP row with paid_at empty)
select t.id, t.fp, t.source, t.created_at, t.claimed_at, t.paid_at
  from public.wasteland_fp_tickets t
  join auth.users u on u.id = t.player_id
 where u.email = 'wmail-test@test.invalid'
 order by t.id desc;
