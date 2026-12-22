-- Rebel Wasteland: every sector has its own loot, plus "strays" (a small chance of anything anywhere).
-- TEST project first. Safe to re-run. Needs 20261202..20261206b. No client grants change.
--
-- * wasteland_item_zones: home sector of an item. An item WITHOUT a row can be found everywhere
--   (limited / seasonal items, and new items until they get a home), at 1/8 weight: there are 8 sectors,
--   so it stays about as rare as it was in the one big pool.
-- * wasteland_map_settings.stray_pct (15): percent of sweeps that ignore the home sector.
-- * wasteland_sweep: rarity odds, costs and XP are untouched; only the item pool changes. New optional
--   reply key 'stray_from' (sector id) when the item's home is another sector. Anomalies hold anything.
-- * daily request: never an item whose home is quarantined today. New reply key 'home_sector' (id or null).
--
-- The three functions are patched in place (exact text, each change checked), so everything else in them,
-- and who may call them, stays as it is.
--
-- Switch off at once:  update public.wasteland_map_settings set stray_pct = 100;     (odds as before; finds still say where they strayed from)
-- Full switch off:     delete from public.wasteland_item_zones;                       (requests as before too)

begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

create table if not exists public.wasteland_item_zones (
  collectible_id text primary key references public.collectibles(id) on delete cascade,
  sector_id      text not null check (sector_id in
    ('borderline','harbor','industrial','district5','midtown','deep','iris','outlands'))
);
alter table public.wasteland_item_zones enable row level security;
revoke all on public.wasteland_item_zones from public, anon, authenticated;

alter table public.wasteland_map_settings
  add column if not exists stray_pct numeric not null default 15 check (stray_pct between 0 and 100);

insert into public.wasteland_item_zones (collectible_id, sector_id)
select c.id, v.sector
from (values
  ('borderline', 'c7 c13 w3-spork w3-deck-of-51 u7 u9 w3-kazoo r8 r16 w3-roller-skates l10 l14 w3-golden-toilet-seat p5 p19 p25'),
  ('harbor', 'c1 w3-rubber-ducky w3-flip-flop w3-bent-umbrella u4 u12 u13 u20 r3 r11 r20 l1 l2 l17 p2 p7'),
  ('industrial', 'c8 c12 c14 c20 u8 u11 u21 r5 r15 r19 l4 l13 w3-working-toaster p18 p22'),
  ('district5', 'c4 c6 c10 w3-fuzzy-dice u16 u18 w3-whoopee-cushion r7 w3-disco-ball w3-karaoke-mic l5 l16 p3 p11 p12 p16'),
  ('midtown', 'c3 c21 w3-tv-remote w3-survivor-mug u3 u14 w3-snow-globe r10 r14 r18 l9 l12 p10 p24 p26'),
  ('deep', 'c5 c15 c16 c22 u5 u10 u19 r6 r9 r12 l3 l6 l15 p6 p9'),
  ('iris', 'c9 c18 c23 w3-plastic-flamingo u15 u17 w3-garden-gnome r2 r4 r13 l11 l18 p1 p4 p17'),
  ('outlands', 'c2 c11 c17 c19 u1 u2 u6 w3-cowboy-hat r1 r17 w3-magic-eight-ball l7 l8 p8 p23 p27')
) as v(sector, ids)
cross join lateral regexp_split_to_table(v.ids, ' ') as i(id)
join public.collectibles c on c.id = i.id
on conflict (collectible_id) do update set sector_id = excluded.sector_id;

-- replaces p_old by p_new in a function's definition; stops everything if p_old is not there exactly p_times
create or replace function pg_temp.patch_fn(p_fn regprocedure, p_old text[], p_new text[], p_times int[])
returns void language plpgsql as $patch$
declare d text := replace(pg_get_functiondef(p_fn), chr(13), ''); n int;
begin
  if position('wasteland_item_zones' in d) > 0 then
    raise notice '% is already patched', p_fn;
    return;
  end if;
  for k in 1 .. array_length(p_old, 1) loop
    p_old[k] := replace(p_old[k], chr(13), '');
    p_new[k] := replace(p_new[k], chr(13), '');
    n := (length(d) - length(replace(d, p_old[k], ''))) / length(p_old[k]);
    if n <> p_times[k] then
      raise exception 'patch % of %: found % times, expected %', k, p_fn, n, p_times[k];
    end if;
    d := replace(d, p_old[k], p_new[k]);
  end loop;
  execute d;
end;
$patch$;

select pg_temp.patch_fn('public.wasteland_sweep(text,int)'::regprocedure,
array[
'  v_recovered  jsonb;
',
'  select * into v_item
  from public.collectibles c
  where c.rarity = v_rarity and c.is_active = true
  order by random()
  limit 1;
',
'    ''map_day'', v_day
  ) || case when v_recovered'],
array[
'  v_recovered  jsonb;
  -- ZONE LOOT
  v_is_sector  boolean;
  v_home       text;
',
'  -- ZONE LOOT: items of this sector (or without a home); strays and anomalies: any item
  v_is_sector := exists (select 1 from jsonb_array_elements(v_layout->''sectors'') as s(elem)
                         where s.elem->>''id'' = v_target);
  if v_is_sector and (random() * 100)::numeric >=
     coalesce((select ms.stray_pct from public.wasteland_map_settings ms where ms.id), 15) then
    select c.* into v_item
    from public.collectibles c
    left join public.wasteland_item_zones z on z.collectible_id = c.id
    where c.rarity = v_rarity and c.is_active = true
      and (z.sector_id = v_target or z.sector_id is null)
    order by -ln(1 - random()) * case when z.sector_id is null then 8 else 1 end   -- no home: 1/8 weight
    limit 1;
  end if;
  if v_item.id is null then
    select * into v_item
    from public.collectibles c
    where c.rarity = v_rarity and c.is_active = true
    order by random()
    limit 1;
  end if;
  select z.sector_id into v_home from public.wasteland_item_zones z where z.collectible_id = v_item.id;
',
'    ''map_day'', v_day
  ) || case when v_is_sector and v_home <> v_target
            then jsonb_build_object(''stray_from'', v_home) else ''{}''::jsonb end   -- ZONE LOOT
    || case when v_recovered'],
array[1,1,1]);

select pg_temp.patch_fn('public.wasteland_daily_item(date)'::regprocedure,
array[
'  v_item   public.collectibles;
begin
',
'and c.type not in (''cupon'', ''limited'')'],
array[
'  v_item   public.collectibles;
  v_closed text[];   -- sectors quarantined that day
begin
  select coalesce(array_agg(s.elem->>''id''), array[]::text[]) into v_closed
  from jsonb_array_elements(public.wasteland_ensure_daily_map(p_day)->''sectors'') as s(elem)
  where coalesce((s.elem->>''quarantined'')::boolean, false);

',
'and c.type not in (''cupon'', ''limited'')
    and not exists (select 1 from public.wasteland_item_zones z
                    where z.collectible_id = c.id and z.sector_id = any (v_closed))'],
array[1,2]);

select pg_temp.patch_fn('public.wasteland_get_daily_request()'::regprocedure,
array['''reward_fp'', public.wasteland_rarity_reward_fp(v_item.rarity::text)'],
array['''reward_fp'', public.wasteland_rarity_reward_fp(v_item.rarity::text),
    ''home_sector'', (select z.sector_id from public.wasteland_item_zones z where z.collectible_id = v_item.id)'],
array[1]);

-- both may now create today's map row
alter function public.wasteland_daily_item(date)      volatile;
alter function public.wasteland_get_daily_request()   volatile;

notify pgrst, 'reload schema';

commit;
