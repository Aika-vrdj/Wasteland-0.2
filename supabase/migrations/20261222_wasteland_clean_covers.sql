-- Clean covers for the 22 song and book items: the old pictures had the download code printed on them.
-- The code now only comes from the popup (get_redeem_code, owners only).
-- The covers are website files (public/covers), so the site must be deployed BEFORE this runs.
-- Also trims stray spaces and line breaks around the stored codes. Safe to run again.
begin;
set local lock_timeout = '5s';

do $$
declare n int;
begin
  update public.collectibles
  set image_url = 'https://rebelwasteland.com/covers/' || id || '.webp'
  where type = 'cupon'
    and id in ('p1','p2','p3','p4','p5','p6','p7','p8','p9','p10','p11','p12','p16','p17','p18','p19',
               'p22','p23','p24','p25','p26','p27');
  get diagnostics n = row_count;
  if n <> 22 then raise exception 'expected 22 items, found %', n; end if;

  update public.collectibles
  set redeem_code = btrim(redeem_code, E' \n\r\t')
  where type = 'cupon' and redeem_code <> btrim(redeem_code, E' \n\r\t');
end $$;

commit;
