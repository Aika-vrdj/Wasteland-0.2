-- Rebel Wasteland Exchange: client-facing grants.
-- Run on TEST right after 20261205_wasteland_exchange_align.sql.
-- On LIVE run ONLY at the Wasteland 3 launch.
--
-- 20261202 and 20261205 create / re-lock every Exchange object with no client access. This file opens it,
-- to authenticated only (anon gets nothing; the daily request is no longer anon-readable):
--   - select on wasteland_fp_tickets and wasteland_daily_handins. Row scope comes from the "read own" RLS
--     policies, which stay in 20261202 (harmless without this grant).
--   - execute on wasteland_get_daily_request(), wasteland_exchange_rp_for_fp(int, int),
--     wasteland_hand_over_daily_request(text), wasteland_get_my_pending_fp(), wasteland_get_exchange_info().
-- Bot functions (claim / mark paid / release) are service_role only and are not touched here.
-- Idempotent (safe to re-run). Re-run it after any re-run of 20261202 or 20261205 (those re-apply revokes).
--
-- Undo (re-lock):
--   begin;
--   revoke select on public.wasteland_fp_tickets    from authenticated;
--   revoke select on public.wasteland_daily_handins from authenticated;
--   revoke execute on function public.wasteland_get_daily_request()             from authenticated;
--   revoke execute on function public.wasteland_exchange_rp_for_fp(int, int)    from authenticated;
--   revoke execute on function public.wasteland_hand_over_daily_request(text)   from authenticated;
--   revoke execute on function public.wasteland_get_my_pending_fp()             from authenticated;
--   revoke execute on function public.wasteland_get_exchange_info()             from authenticated;
--   commit;

begin;

set local lock_timeout = '5s';
set local statement_timeout = '60s';

grant select on public.wasteland_fp_tickets    to authenticated;
grant select on public.wasteland_daily_handins to authenticated;

-- anon was allowed on the daily request in the original 20261202; make sure it is not
revoke all on function public.wasteland_get_daily_request() from public, anon;

grant execute on function public.wasteland_get_daily_request()           to authenticated;
grant execute on function public.wasteland_exchange_rp_for_fp(int, int)  to authenticated;
grant execute on function public.wasteland_hand_over_daily_request(text) to authenticated;
grant execute on function public.wasteland_get_my_pending_fp()           to authenticated;
grant execute on function public.wasteland_get_exchange_info()           to authenticated;

commit;
