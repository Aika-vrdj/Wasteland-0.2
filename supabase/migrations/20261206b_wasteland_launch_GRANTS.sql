-- Rebel Wasteland Stage 5: client-facing grants for the raid report and the launch-week gift.
-- Run on TEST right after 20261206_wasteland_launch_raid.sql.
-- On LIVE run ONLY at the Wasteland 3 launch.
--
-- Opens, to authenticated only (anon gets nothing):
--   wasteland_get_raid_report(), wasteland_mark_raid_report_seen(), wasteland_claim_event_item()
-- and re-grants wasteland_sweep(text, int), because 20261206 replaced it and re-applied its revoke
-- (same grant as 20261204b; harmless if that already ran).
-- NEVER granted to anyone: wasteland_run_raid(), wasteland_undo_raid() (admin, SQL editor only), and every
-- raid / launch table (clients read through the RPCs).
-- Idempotent (safe to re-run). Re-run it after any re-run of 20261206.
--
-- Undo (re-lock):
--   begin;
--   revoke execute on function public.wasteland_get_raid_report()       from authenticated;
--   revoke execute on function public.wasteland_mark_raid_report_seen() from authenticated;
--   revoke execute on function public.wasteland_claim_event_item()      from authenticated;
--   revoke execute on function public.wasteland_sweep(text, int)        from authenticated;
--   commit;

begin;

set local lock_timeout = '5s';
set local statement_timeout = '60s';

grant execute on function public.wasteland_get_raid_report()       to authenticated;
grant execute on function public.wasteland_mark_raid_report_seen() to authenticated;
grant execute on function public.wasteland_claim_event_item()      to authenticated;
grant execute on function public.wasteland_sweep(text, int)        to authenticated;

commit;
