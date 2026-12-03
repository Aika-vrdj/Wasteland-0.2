// Today's layout of the map: which sectors are closed, how hot each one is, which mystery
// signals are on the grid. STAGE 3a: generated on the client from the player's LOCAL calendar
// date, so everyone on the same calendar date sees the same map.
//
// STAGE 3b: this local generator is DEV-ONLY now (the "local preview" toggle and "Simulate tomorrow").
// Production reads the server's map (wasteland_get_daily_map, see useDailyLayout.ts / serverMap.ts) and
// never uses anything from here at runtime. Do not use it for anything a player can reach.

import { MYSTERY, SECTORS, CLOSURES, mulberry32 } from './mapData';
import { HEAT_NAMES, REOPEN_TEXT } from './names';
import type { HeatLevel, MapLayout } from './serverMap';

export interface ClosureInfo {
  reason: string;
  flavor: string;
  reopen: string;
}

export interface DailyLayout {
  /** Days since 1970-01-01 of the LOCAL calendar date (the seed). */
  dayNumber: number;
  /** Closed sector id -> why. 1 or 2 sectors per day. */
  closed: Record<string, ClosureInfo>;
  /** Heat 0..5 per sector id (and per visible mystery id). COSMETIC in 3a: it does not change odds or cost. */
  heat: Record<string, number>;
  /** Mystery signals on the grid today (0, 1 or sometimes 2). */
  mysteryIds: string[];
}

export interface LayoutOptions {
  /** DEV only: show every mystery signal. */
  allMystery?: boolean;
  /** DEV only: guarantee at least one mystery signal that day. */
  forceMystery?: boolean;
}

/** Whole days since the epoch for the LOCAL calendar date of `d` (DST safe: built from y/m/d). */
export function localDayNumber(d: Date): number {
  return Math.floor(Date.UTC(d.getFullYear(), d.getMonth(), d.getDate()) / 864e5);
}

function seedFor(dn: number, salt: number): () => number {
  const r = mulberry32(((dn * 2246822519) ^ salt) >>> 0);
  r(); r(); r();
  return r;
}

function shuffle<T>(arr: T[], r: () => number): T[] {
  const a = arr.slice();
  for (let i = a.length - 1; i > 0; i--) {
    const k = Math.floor(r() * (i + 1));
    const t = a[i]; a[i] = a[k]; a[k] = t;
  }
  return a;
}

function genClosed(dn: number): Record<string, ClosureInfo> {
  const r = seedFor(dn, 0x51ed270b);
  const ids = shuffle(SECTORS.map(s => s.id), r);
  const why = shuffle(CLOSURES, r);
  const n = r() < 0.5 ? 1 : 2;
  const out: Record<string, ClosureInfo> = {};
  for (let i = 0; i < n; i++) {
    out[ids[i]] = { reason: why[i].reason, flavor: why[i].flavor, reopen: REOPEN_TEXT[Math.floor(r() * REOPEN_TEXT.length)] };
  }
  return out;
}

function genHeat(dn: number, closed: Record<string, ClosureInfo>): Record<string, number> {
  const out: Record<string, number> = {};
  let best: string | null = null;
  for (const s of SECTORS) {
    const r = mulberry32(((dn * 73856093) ^ ((s.index + 1) * 19349663)) >>> 0);
    r(); r(); r();
    const h = Math.min(5, Math.floor(Math.pow(r(), 1.1) * 6));
    out[s.id] = h;
    if (!closed[s.id] && (best === null || h > out[best])) best = s.id;
  }
  if (best !== null && out[best] < 4) out[best] = 4; // always at least one hot zone (never a closed one)
  return out;
}

function genMystery(dn: number, opts: LayoutOptions): Record<string, number> {
  const r = seedFor(dn, 0x2c1b3c6d);
  let n = (opts.forceMystery || r() < 0.22) ? (r() < 0.2 ? 2 : 1) : 0;
  if (opts.allMystery) n = MYSTERY.length;
  const out: Record<string, number> = {};
  shuffle(MYSTERY.map(m => m.id), r).slice(0, n).forEach(id => { out[id] = 2 + Math.floor(r() * 4); });
  return out;
}

/** Same numbers as the approved heat table in STAGE_3B_CONTRACT.md (preview only; the real table comes from the server). */
const PREVIEW_TABLE: [number, number, number, number, number][] = [
  [10, 1, 4, 13, 82], [12, 2, 6, 16, 76], [15, 4, 8, 18, 70], [18, 6, 10, 20, 64], [22, 8, 12, 21, 59], [25, 11, 13, 22, 54],
];
const PREVIEW_LEVELS: HeatLevel[] = PREVIEW_TABLE.map(([cost, legendary, rare, uncommon, common], heat) => ({
  heat, name: HEAT_NAMES[heat] ?? '', cost, odds: { legendary, rare, uncommon, common },
}));

/** DEV preview: the local layout in the shape the map renders. Sweeping is disabled for it. */
export function localToMapLayout(l: DailyLayout, date: Date): MapLayout {
  const cost: Record<string, number> = {};
  for (const id of Object.keys(l.heat)) cost[id] = PREVIEW_LEVELS[l.heat[id]]?.cost ?? 10;
  return {
    key: `local-${l.dayNumber}`,
    dayLabel: date.toLocaleDateString('en-GB', { day: '2-digit', month: 'short', year: 'numeric' }).toUpperCase(),
    nextShiftAt: null,
    heat: l.heat,
    cost,
    closed: l.closed,
    mysteryIds: l.mysteryIds,
    levels: PREVIEW_LEVELS,
  };
}

/** The layout for the calendar date of `date` (local time). Pure and deterministic. */
export function getDailyLayout(date: Date, opts: LayoutOptions = {}): DailyLayout {
  const dn = localDayNumber(date);
  const closed = genClosed(dn);
  const heat = genHeat(dn, closed);
  const myst = genMystery(dn, opts);
  const mysteryIds = Object.keys(myst);
  for (const id of mysteryIds) heat[id] = myst[id];
  return { dayNumber: dn, closed, heat, mysteryIds };
}
