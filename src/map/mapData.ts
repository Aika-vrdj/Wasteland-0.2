// Static geography for the sector map (ported from mockups/sector-map.html).
// Nothing in here changes per day: the per-day state (closed zones, heat, mystery
// signals) lives in dailyLayout.ts. Player-facing NAMES live in names.ts only.
//
// Geography: The Outlands (top-left corner) and Borderline Borough (left edge, by the walls);
// Midtown and District 5 across the top-centre; The Deep sits under the centre; Iris Meadow on the
// right edge; Harbor Heights and Industrial Isle along the water (the teal line / bay).

import { CLOSURE_REASONS, MYSTERY_NAMES, SECTOR_NAMES } from './names';

/** mulberry32: tiny seeded PRNG. Same sequence for the same seed on every machine. */
export function mulberry32(seed: number): () => number {
  let a = seed | 0;
  return () => {
    a |= 0;
    a = (a + 0x6D2B79F5) | 0;
    let t = Math.imul(a ^ (a >>> 15), 1 | a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

export interface Zone {
  id: string;
  /** From names.ts. For mystery signals this is the real name, only revealed after a sweep. */
  name: string;
  cx: number;
  cy: number;
  rx: number;
  ry: number;
  flavor: string;
  /** Short hints at the sector's own loot (shown as "Rumoured: ..."). The server decides what is found. */
  loot: string[];
  mystery: boolean;
  /** Drawn with the dark "underground" look. */
  underground: boolean;
  /** Shown instead of `flavor` while a mystery signal is still unidentified. */
  teaser?: string;
  /** Stable index (drives the outline shape and animation phase). */
  index: number;
  /** Irregular outline, "x,y x,y ..." for an SVG polygon. */
  pts: string;
}

interface ZoneSeed {
  id: string;
  cx: number;
  cy: number;
  rx: number;
  ry: number;
  flavor: string;
  loot: string[];
  teaser?: string;
  underground?: boolean;
}

function outline(z: ZoneSeed, seed: number, n: number, lo: number, span: number): string {
  const r = mulberry32(seed);
  const pts: string[] = [];
  for (let k = 0; k < n; k++) {
    const a = (k / n) * Math.PI * 2;
    const f = lo + r() * span;
    pts.push(`${(z.cx + Math.cos(a) * z.rx * f).toFixed(1)},${(z.cy + Math.sin(a) * z.ry * f).toFixed(1)}`);
  }
  return pts.join(' ');
}

// Order matters: it drives each sector's outline seed and animation phase (kept from the mockup's order).
const SECTOR_SEEDS: ZoneSeed[] = [
  { id: 'industrial', cx: 230, cy: 465, rx: 95, ry: 62, flavor: 'Smokestacks, conveyor belts, and a siren that goes off every time you touch something important.', loot: ['Heavy parts', 'Pipes & wire'] },
  { id: 'district5', cx: 570, cy: 115, rx: 100, ry: 68, flavor: 'The neon still works, the bouncers do not. Somewhere a bass line keeps a promise the party never did.', loot: ['Nightlife leftovers', 'Neon scrap'] },
  { id: 'midtown', cx: 330, cy: 88, rx: 78, ry: 60, flavor: 'Office towers stacked like bad teeth. Half the screens still show a screensaver nobody got to close.', loot: ['Office junk', 'Old tech'] },
  { id: 'iris', cx: 700, cy: 262, rx: 80, ry: 74, flavor: 'Gorgeous fields of irises, and gangs who noticed. Smell the flowers at your own risk.', loot: ['Wild blooms', 'Stray loot'] },
  { id: 'deep', cx: 400, cy: 290, rx: 108, ry: 66, underground: true, flavor: 'Robot city under the streets. The lights are on, the hum is polite, and nobody upstairs was ever invited.', loot: ['Machine parts', 'Chips'] },
  { id: 'borderline', cx: 150, cy: 292, rx: 92, ry: 78, flavor: 'Rowhouses hugging the city walls, where curfew is a suggestion and graffiti is load-bearing.', loot: ['Wall salvage', 'Household goods'] },
  { id: 'harbor', cx: 565, cy: 450, rx: 98, ry: 68, flavor: 'Cranes frozen mid-lift over a bay full of ships that gave up. The gulls have unionised.', loot: ['Cargo', 'Dock gear'] },
  { id: 'outlands', cx: 105, cy: 108, rx: 82, ry: 68, flavor: 'Dust, fence posts and one very confident crow. If something barks out here, it is probably not a dog.', loot: ['Road rations', 'Old relics'] },
];

/** Mystery signals ("Anomalies"): visual only in stage 3a. Sweeping one behaves like any other sector. */
const MYSTERY_SEEDS: ZoneSeed[] = [
  { id: 'sinkhole', cx: 455, cy: 190, rx: 30, ry: 24, teaser: 'The ground here is humming. Something below is answering.',
    flavor: 'A perfect round hole where a street used to be. The signal comes from the bottom.', loot: ['Odd signal'] },
  { id: 'ghost', cx: 258, cy: 352, rx: 30, ry: 24, teaser: 'A carrier wave with no tower. It repeats a name nobody remembers.',
    flavor: 'A dead relay box broadcasting to nobody, every night, for years.', loot: ['Odd signal', 'Old broadcasts'] },
  { id: 'bunker', cx: 655, cy: 368, rx: 30, ry: 24, teaser: 'A pulse behind concrete. Regular. Patient. Not a machine you know.',
    flavor: 'A hatch under the weeds, warm to the touch. Someone sealed it from the inside.', loot: ['Odd signal'] },
  { id: 'airship', cx: 742, cy: 105, rx: 30, ry: 24, teaser: 'Something large came down out of the clouds. Its beacon is still blinking.',
    flavor: 'A gondola the size of a barn, hull-skin still rippling in the wind.', loot: ['Odd signal', 'Salvage'] },
];

export const SECTORS: Zone[] = SECTOR_SEEDS.map((s, i) => ({
  ...s, name: SECTOR_NAMES[s.id] ?? s.id, mystery: false, underground: !!s.underground, index: i, pts: outline(s, 1000 + i * 37, 9, 0.74, 0.36),
}));

export const MYSTERY: Zone[] = MYSTERY_SEEDS.map((m, i) => ({
  ...m, name: MYSTERY_NAMES[m.id] ?? m.id, mystery: true, underground: false, index: 20 + i, pts: outline(m, 5000 + i * 53, 8, 0.75, 0.35),
}));

export const ZONE_BY_ID: Record<string, Zone> = {};
for (const z of SECTORS) ZONE_BY_ID[z.id] = z;
for (const z of MYSTERY) ZONE_BY_ID[z.id] = z;

const LINKS: [string, string][] = [
  ['outlands', 'midtown'], ['midtown', 'district5'], ['outlands', 'borderline'], ['midtown', 'deep'], ['district5', 'iris'], ['district5', 'deep'],
  ['borderline', 'deep'], ['borderline', 'industrial'], ['deep', 'harbor'], ['deep', 'industrial'], ['industrial', 'harbor'], ['iris', 'harbor'],
];

/** Road path "d" strings, computed once (fixed seed, so they never move). */
export const ROAD_PATHS: string[] = (() => {
  const r = mulberry32(5);
  return LINKS.map(([from, to]) => {
    const a = ZONE_BY_ID[from];
    const b = ZONE_BY_ID[to];
    const mx = (a.cx + b.cx) / 2 + (r() - 0.5) * 60;
    const my = (a.cy + b.cy) / 2 + (r() - 0.5) * 60;
    return `M${a.cx},${a.cy} Q${mx.toFixed(0)},${my.toFixed(0)} ${b.cx},${b.cy}`;
  });
})();

/** Closure flavor lines, same order as CLOSURE_REASONS in names.ts (the reason is the player-facing name). */
const CLOSURE_FLAVOR: string[] = [
  'Support beams gave way overnight. Dust is still settling.',
  'A yellow haze rolled in off the river. Masks will not help.',
  'A crew moved in with barricades, dogs and bad manners.',
  'A main burst under the street. Waist deep and rising.',
  'Old-world barricades, newly staffed. Turn back.',
  'Sweet smell, no birds. Not today.',
  'Burning since dawn. Nobody is going in.',
  'A dust front with a hot core is passing overhead.',
];

export const CLOSURES: { reason: string; flavor: string }[] = CLOSURE_REASONS.map((reason, i) => ({
  reason, flavor: CLOSURE_FLAVOR[i] ?? '',
}));

/** "Word on the street" per heat level (0..5): pure atmosphere. It says nothing about risk or loss. */
export const STREET_TALK: string[] = [
  'Quiet. Even the crows have stopped gossiping.',
  'Calm. A few old tracks in the dust.',
  'Other scavengers have been through. They left a mess.',
  'Busy. Rival crews trade rumours at the corners.',
  'Loud. Every rival crew in the wasteland is talking about this place.',
  'Redline. The whole wasteland has its ears pointed here.',
];
