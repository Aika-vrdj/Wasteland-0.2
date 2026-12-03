-- Rebel Wasteland Stage 3b: client-facing grants for the sector map.
-- Run on TEST right after 20261204_wasteland_sector_map.sql.
-- On LIVE run ONLY at the Wasteland 3 launch.
--
-- 20261204_wasteland_sector_map.sql creates everything locked (no client access). This file is what opens it:
--   - authenticated may SELECT wasteland_heat_levels (public info: names, costs, odds)
--   - authenticated may call wasteland_get_daily_map() and wasteland_sweep(text, int)
-- anon gets nothing. wasteland_daily_maps and wasteland_map_settings stay closed to clients for good.
-- Idempotent (safe to re-run). Re-run it after any re-run of 20261204 (that file re-applies its revokes).
--
-- Undo (re-lock):
--   revoke execute on function public.wasteland_get_daily_map() from authenticated;
--   revoke execute on function public.wasteland_sweep(text, int) from authenticated;
--   revoke select on public.wasteland_heat_levels from authenticated;
--   drop policy if exists "Authenticated can read heat levels" on public.wasteland_heat_levels;

begin;

set local lock_timeout = '5s';
set local statement_timeout = '60s';

drop policy if exists "Authenticated can read heat levels" on public.wasteland_heat_levels;
create policy "Authenticated can read heat levels" on public.wasteland_heat_levels
  as permissive for select to authenticated
  using (true);
grant select on public.wasteland_heat_levels to authenticated;

grant execute on function public.wasteland_get_daily_map() to authenticated;
grant execute on function public.wasteland_sweep(text, int) to authenticated;

commit;
