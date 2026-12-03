-- give_testscav_daily_item_TEST_ONLY.sql
-- TEST PROJECT ONLY (wasteland-test). NEVER run on the live project.
-- Gives the dev test player "TestScav" one copy of TODAY's Uncle Tallow request item,
-- so the HAND OVER button can be tested. COMMITS (meant to stay on TEST).

do $$
declare
  v_uid  uuid;
  v_item public.collectibles;
begin
  -- TEST-PROJECT GUARD: TestScav's id exists only on wasteland-test. Anywhere else, stop before touching anything.
  if not exists (select 1 from auth.users where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a') then
    raise exception 'STOPPED: this is not the wasteland-test project. Nothing was changed.';
  end if;
  select id into v_uid from public.players where id = 'c6ea7ab9-21cb-4636-b3ef-a346cd08227a' and username = 'TestScav';
  if v_uid is null then
    raise exception 'No player named TestScav on this project';
  end if;

  v_item := public.wasteland_daily_item(public.wasteland_today());
  if v_item.id is null then
    raise exception 'No daily request item today';
  end if;

  insert into public.player_inventory (player_id, collectible_id, quantity)
  values (v_uid, v_item.id, 1)
  on conflict (player_id, collectible_id) do update
    set quantity = public.player_inventory.quantity + 1;
end $$;

select c.name as todays_request_item, pi.quantity as testscav_owns
  from public.player_inventory pi
  join public.players p on p.id = pi.player_id
  join public.collectibles c on c.id = pi.collectible_id
 where p.username = 'TestScav'
   and c.id = (public.wasteland_daily_item(public.wasteland_today())).id;
