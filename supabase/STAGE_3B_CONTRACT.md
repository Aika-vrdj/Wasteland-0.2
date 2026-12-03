# Stage 3b contract: server-decided sector map

Decided by Aika (2026-12-02):
- Heat is real and VISIBLE to everyone. It changes cost and odds. No Deep scan for now.
- The Shift = midnight in `America/Cancun` (Aika's time zone), the same moment for all players. The time zone is a setting, not hard-coded.
- Heat table (approved; every level pays back < 100% so nobody can farm RP -> FP):

| heat | name       | cost | legendary | rare | uncommon | common |
|------|------------|------|-----------|------|----------|--------|
| 0    | Silent     | 10   | 1         | 4    | 13       | 82     |
| 1    | Ticking    | 12   | 2         | 6    | 16       | 76     |
| 2    | Crackling  | 15   | 4         | 8    | 18       | 70     |
| 3    | Hissing    | 18   | 6         | 10   | 20       | 64     |
| 4    | Screaming  | 22   | 8         | 12   | 21       | 59     |
| 5    | Redline    | 25   | 11        | 13   | 22       | 54     |

Anomalies use heat 5 (Redline) cost and odds for now.
Sell prices (unchanged): common 5, uncommon 10, rare 50, legendary 100.

Sector ids: `borderline, harbor, industrial, district5, midtown, deep, iris, outlands`.
Anomaly ids: `sinkhole, ghost, bunker, airship`.

## Database objects (all `wasteland_` prefixed)

- `wasteland_heat_levels(heat smallint pk 0..5, name text, cost int, pct_legendary, pct_rare, pct_uncommon, pct_common numeric)`. Seeded with the table above. Each row's four percentages must sum to 100 (check constraint).
- `wasteland_map_settings` (single row): `shift_tz text default 'America/Cancun'`.
- `wasteland_daily_maps(day date pk, layout jsonb, created_at)`. Created lazily, once per day, by the first call of `wasteland_get_daily_map()`. Use INSERT ... ON CONFLICT DO NOTHING, then re-read so concurrent first calls agree. After that, the stored row is the truth.

Generation rules (ported from the 3a client generator):
- 1 or 2 quarantined sectors (50/50). Each gets a `reason_idx` and a `lifts_idx` (random ints 0..99; the client maps them with modulo onto its text lists).
- Each sector gets a heat of 0..5, skewed slightly low (e.g. `floor(power(random(), 1.1) * 6)`, capped at 5).
- At least one NON-quarantined sector has heat >= 4.
- Anomalies: 0 on most days. About 25% of days have 1, about 8% have 2, picked from the 4 anomaly ids.

## RPC 1: `wasteland_get_daily_map()` returns jsonb (authenticated only)

```json
{
  "day": "2026-12-02",
  "next_shift_at": "2026-12-03T05:00:00Z",
  "sectors": [
    { "id": "harbor", "heat": 4, "cost": 22, "quarantined": false },
    { "id": "district5", "heat": 2, "cost": 15, "quarantined": true, "reason_idx": 37, "lifts_idx": 81 }
  ],
  "anomalies": [ { "id": "ghost", "heat": 5, "cost": 25 } ],
  "heat_levels": [ { "heat": 0, "name": "Silent", "cost": 10, "odds": { "legendary": 1, "rare": 4, "uncommon": 13, "common": 82 } } ]
}
```

## RPC 2: `wasteland_sweep(p_target text, p_expected_cost int default null)` returns jsonb (authenticated only)

`p_target` is a sector id or an anomaly id that is on today's map.
`p_expected_cost` is the cost the client showed the player. Optional: null or omitted = no price guard.

The function:
1. Uses the CURRENT server day's map.
2. Rejects:
   - unknown target: `error: 'unknown_target'`
   - quarantined sector: `error: 'quarantined'`
   - anomaly not on today's map: `error: 'unknown_target'`
   - `p_expected_cost` given and different from the real cost: `error: 'price_changed'`, plus `cost: <real cost>` (checked after the target checks, before the RP check)
   - not enough RP: `error: 'not_enough_rp'`
   - no active items for the rolled rarity: `error: 'no_items'`
   - Every error is returned as `{success:false, error, map_day}` with nothing charged. The client refreshes the map on `unknown_target` or `quarantined` (the day may have just shifted).
3. Rolls rarity from that heat's percentages, then picks a random `is_active = true` collectible of that rarity.
4. XP and level work exactly like `perform_gacha_roll`: legendary 20, rare 10, uncommon 5, common 1; `level*100` per level.
5. Inventory write: `INSERT ... ON CONFLICT (player_id, collectible_id) DO UPDATE SET quantity = quantity + 1`.
6. Style:
   - SECURITY DEFINER
   - `set search_path = public, pg_temp`
   - `auth.uid()`
   - lock the player row FOR UPDATE first
   - `rebel.trusted_write` on, then off
   - explicit revoke/grant (authenticated only, NOT public/anon)

## Grants live in a separate file

The main migration `20261204_wasteland_sector_map.sql` only REVOKES: every object is created locked, so a
stray run on LIVE creates things nobody can call. The client-facing grants (execute on both RPCs, select +
read policy on `wasteland_heat_levels`, all to `authenticated`) are in
`20261204b_wasteland_sector_map_GRANTS.sql`: run on TEST right after the main migration; on LIVE run ONLY
at the Wasteland 3 launch. Test order: main migration, GRANTS file, then the test.

Ops: re-running the main migration resets `wasteland_heat_levels` to the approved values and re-locks the
grants (run the GRANTS file again). Do not change `shift_tz` mid-day.

Success response:

```json
{ "success": true, "item": { "id","name","description","rarity","type","image_url" },
  "target": "harbor", "heat": 4, "rp_spent": 22, "xp_gained": 5,
  "new_xp": 40, "new_level": 2, "new_rebel_points": 118, "map_day": "2026-12-02" }
```

`perform_gacha_roll` is NOT changed. The old live site keeps using it until launch.
