# Stage 5 contract: the launch raid, recovery and the launch-week gift

Decided by Aika (2026-12-02):
- At launch the Wasteland is "raided". Raiders take ONLY EXTRAS: never a player's last copy of an item.
- Limited-edition items (`collectibles.is_active` not true) are untouchable.
- Stolen, not destroyed: during launch week, sweeps can recover your own stolen items.
- Each raided player sees a raid report on first login after launch.
- Launch-week gift: every player who logs in during launch week gets one event item, free.
- The event's name must NOT appear in code, SQL or docs. The gift item row is inserted only on launch night, by a separate paste kept outside the repo. Code refers to it only through `event_item_id` in settings.

Times: launch = `2026-12-12T01:00:00Z` (Fri 11 Dec, 8 pm Cancún). Launch week ends 7 days later.

## Settings: `wasteland_launch_settings` (single row, same pattern as `wasteland_exchange_settings`)
- `launch_at timestamptz` default `2026-12-12T01:00:00Z`
- `recovery_until timestamptz` default `launch_at + 7 days`
- `recovery_chance_pct numeric` default `25`, check 0..100
- `raid_share_pct numeric` default `30`, check 0..100. This is the share of EXTRAS taken.
- `event_item_id text null`. It stays null until launch night.
- `event_claim_until timestamptz` default `launch_at + 7 days`

## Raid (one-time, admin only, never granted to clients)
`wasteland_run_raid()` returns jsonb:
- **Refuses** to run twice: it records a `raided_at` row in a `wasteland_raid_runs` table.
- **Backs up first:** copies `player_inventory` in full into `wasteland_raid_backup` (with `backed_up_at`) inside the same transaction.
- **For each inventory row** with `quantity > 1` whose collectible has `is_active = true`:
  `taken = floor((quantity - 1) * raid_share_pct / 100)`
  - If `taken > 0`: subtract it from quantity. The result is always at least 1.
  - Write `wasteland_raid_log(player_id, collectible_id, taken, recovered default 0, pk(player_id, collectible_id))`.
- **Per raided player:** `wasteland_raid_reports(player_id pk, items_taken int, distinct_items int, last_seen_sector text, raided_at, seen_at null)`. `last_seen_sector` is a random sector id from the map list.
- **Returns totals:** players raided, rows hit, units taken.

`wasteland_undo_raid()` (admin only):
- Gives back `taken - recovered` for every log row.
- Recreates rows if they were deleted (upsert).
- Marks the run as undone.

## Client RPCs (authenticated only; grants go in a separate GRANTS file for launch night)
- `wasteland_get_raid_report()` returns `{success, raided:bool, items_taken, distinct_items, last_seen_sector, seen:bool, top:[{id,name,rarity,taken}] (up to 5, highest rarity first, then most taken), recovered_total}`.
- `wasteland_mark_raid_report_seen()` sets `seen_at`. It is idempotent.
- `wasteland_claim_event_item()`:
  - Requires `event_item_id` to be set and `now()` to be between `launch_at` and `event_claim_until`.
  - Gives each player the item once: `wasteland_event_claims(player_id pk, collectible_id, claimed_at)`, with the inventory upsert `ON CONFLICT DO UPDATE quantity + 1`.
  - Returns `{success, claimed:true, item:{id,name,description,rarity,type,image_url}}`, or `{success:false, error:'not_open'|'already_claimed'|'not_authenticated'}`. `already_claimed` also returns the item, so the client can stay quiet.

## Recovery inside `wasteland_sweep(text, int)`
Same signature. After a successful roll, if `now() < recovery_until`, the player has log rows with `taken > recovered`, and `random()*100 < recovery_chance_pct`:
- Pick one such row at random.
- Add +1 to inventory (upsert) and +1 to `recovered`.
- Add `"recovered": {id,name,rarity,image_url}` to the success JSON.

This comes on top of the normal item, at no extra cost. Everything else in the sweep is unchanged.

## Files
- `supabase/migrations/20261206_wasteland_launch_raid.sql`: creates the tables and functions above. Revoke-only for clients. It does NOT run the raid.
- `supabase/migrations/20261206b_wasteland_launch_GRANTS.sql`: client grants for the three RPCs. Run on LIVE only at launch.
- `supabase/tests/20261206_wasteland_launch_raid_test.sql`: TEST guard, ends `ALL TESTS PASSED (rolled back)`.
- The launch-night paste that runs the raid, inserts the gift item and sets `event_item_id` is written later and kept in the office folder, not the repo.
