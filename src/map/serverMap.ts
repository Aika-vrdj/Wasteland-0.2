// Stage 3b: the map the component renders, and the parser for wasteland_get_daily_map().
// Contract: supabase/STAGE_3B_CONTRACT.md. The server decides heat, cost, quarantines and anomalies;
// the client only maps what it receives. Nothing in here generates a layout.

import { CLOSURES, MYSTERY, ZONE_BY_ID } from './mapData';
import { REOPEN_TEXT } from './names';
import type { ClosureInfo } from './dailyLayout';

export interface HeatLevel {
  heat: number;
  name: string;
  cost: number;
  /** Percent per rarity (sums to 100). */
  odds: { legendary: number; rare: number; uncommon: number; common: number };
}

export interface MapLayout {
  /** Changes when the day (the Shift) changes. */
  key: string;
  /** "02 DEC 2026" */
  dayLabel: string;
  /** Epoch ms of the next Shift. null for the dev-only local preview. */
  nextShiftAt: number | null;
  /** Heat 0..5 per sector id and per anomaly id on the map today. */
  heat: Record<string, number>;
  /** Sweep cost in RP per sector id and per anomaly id. */
  cost: Record<string, number>;
  /** Quarantined sector ids, with their reason and when the quarantine lifts. */
  closed: Record<string, ClosureInfo>;
  /** Anomalies on the grid today. */
  mysteryIds: string[];
  /** The heat table (names, cost, odds). */
  levels: HeatLevel[];
}

const isObj = (v: unknown): v is Record<string, unknown> => typeof v === 'object' && v !== null;
const num = (v: unknown): number | null => (typeof v === 'number' && Number.isFinite(v) ? v : null);
const idx = (v: unknown, len: number): number => {
  const n = num(v);
  return n === null ? 0 : Math.abs(Math.trunc(n)) % len;
};

export function formatDay(y: number, m: number, d: number): string {
  return new Date(Date.UTC(y, m - 1, d))
    .toLocaleDateString('en-GB', { day: '2-digit', month: 'short', year: 'numeric', timeZone: 'UTC' })
    .toUpperCase();
}

/** Returns null when the payload does not look like the contract (the caller shows the error state). */
export function parseServerMap(data: unknown): MapLayout | null {
  if (!isObj(data)) return null;

  const day = typeof data.day === 'string' ? /^(\d{4})-(\d{2})-(\d{2})/.exec(data.day) : null;
  const next = typeof data.next_shift_at === 'string' ? Date.parse(data.next_shift_at) : NaN;
  if (!day || Number.isNaN(next)) return null;
  if (!Array.isArray(data.sectors) || !Array.isArray(data.heat_levels)) return null;

  const levels: HeatLevel[] = [];
  for (const l of data.heat_levels) {
    if (!isObj(l) || !isObj(l.odds)) continue;
    const heat = num(l.heat), cost = num(l.cost);
    const lg = num(l.odds.legendary), ra = num(l.odds.rare), un = num(l.odds.uncommon), co = num(l.odds.common);
    if (heat === null || cost === null || lg === null || ra === null || un === null || co === null || typeof l.name !== 'string') continue;
    levels.push({ heat, name: l.name, cost, odds: { legendary: lg, rare: ra, uncommon: un, common: co } });
  }
  if (levels.length === 0) return null;
  levels.sort((a, b) => a.heat - b.heat);

  const heat: Record<string, number> = {};
  const cost: Record<string, number> = {};
  const closed: Record<string, ClosureInfo> = {};
  const mysteryIds: string[] = [];

  for (const s of data.sectors) {
    if (!isObj(s) || typeof s.id !== 'string') continue;
    const z = ZONE_BY_ID[s.id];
    if (!z || z.mystery) continue;
    const h = num(s.heat), c = num(s.cost);
    if (h === null || c === null) continue;
    heat[z.id] = Math.min(5, Math.max(0, Math.round(h)));
    cost[z.id] = c;
    if (s.quarantined === true) {
      const closure = CLOSURES[idx(s.reason_idx, CLOSURES.length)];
      closed[z.id] = { reason: closure.reason, flavor: closure.flavor, reopen: REOPEN_TEXT[idx(s.lifts_idx, REOPEN_TEXT.length)] };
    }
  }

  if (Array.isArray(data.anomalies)) {
    for (const a of data.anomalies) {
      if (!isObj(a) || typeof a.id !== 'string') continue;
      const z = ZONE_BY_ID[a.id];
      if (!z || !z.mystery || !MYSTERY.includes(z)) continue;
      const h = num(a.heat), c = num(a.cost);
      if (h === null || c === null) continue;
      heat[z.id] = Math.min(5, Math.max(0, Math.round(h)));
      cost[z.id] = c;
      mysteryIds.push(z.id);
    }
  }

  return {
    key: String(data.day),
    dayLabel: formatDay(Number(day[1]), Number(day[2]), Number(day[3])),
    nextShiftAt: next,
    heat, cost, closed, mysteryIds, levels,
  };
}
