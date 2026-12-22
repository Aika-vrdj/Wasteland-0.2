// ALL player-facing names and labels of the sector map live in this file, as plain constants,
// so the final names can be swapped in one place. Components and data files import from here;
// nothing else under src/map/ or src/components/SectorMap.tsx should contain these strings.
// (Flavor paragraphs and the item data returned by the server are not names and stay where they are.)
// Placeholders written as {n} / {name} / {rp} are filled by fill() below.
//
// NOTE: the Stage 5 launch event name is deliberately kept out of the code until launch,
// so it cannot be read in the production bundle before it is announced.

/** Sector names by sector id (see mapData.ts for the ids). */
export const SECTOR_NAMES: Record<string, string> = {
  borderline: 'Borderline Borough', // the neighborhood next to the city walls
  harbor: 'Harbor Heights',          // the docks overlooking the bay
  industrial: 'Industrial Isle',     // industrial zone
  district5: 'District 5',           // commercial district with nightlife
  midtown: 'Midtown',
  deep: 'The Deep',                  // robot city under the city
  iris: 'Iris Meadow',               // beautiful, dangerous for gang activity
  outlands: 'The Outlands',          // desolate, rural, outside the city
};

/** Sector name for an id from the server; null for a missing or unknown id. */
export function sectorName(id: unknown): string | null {
  return typeof id === 'string' && Object.prototype.hasOwnProperty.call(SECTOR_NAMES, id) ? SECTOR_NAMES[id] : null;
}

/** Mystery signal names by id. Shown only after a signal has been swept (until then: unidentifiedSignal). */
export const MYSTERY_NAMES: Record<string, string> = {
  sinkhole: 'The Sinkhole',
  ghost: 'Ghost Signal',
  bunker: 'Sealed Bunker',
  airship: 'Crashed Airship',
};

/** Group name for the mystery signals. */
export const ANOMALIES = 'Anomalies';
/** Group name for zones that are shut for the day (replaces "closed" in player-facing text). */
export const QUARANTINED = 'Quarantined';
/** Stream boost zone name. The feature is not built; nothing shows this yet. */
export const LIVE_WIRE = 'Live Wire';
/** Name of the daily map reshuffle. */
export const THE_SHIFT = 'The Shift';
/** Fallback heat level names 0..5 (the server's heat table has the same names and is preferred). */
export const HEAT_NAMES: string[] = ['Silent', 'Ticking', 'Crackling', 'Hissing', 'Screaming', 'Redline'];

/** Rarity labels for the odds read-out. */
export const RARITY_LABELS = { common: 'Common', uncommon: 'Uncommon', rare: 'Rare', legendary: 'Legendary' };

/** Closure reasons for quarantined zones (the server sends an index; it is mapped with modulo). Order must match CLOSURES in mapData.ts. */
export const CLOSURE_REASONS: string[] = [
  'Collapsed tunnel',
  'Toxic fog',
  'Raider camp',
  'Flooded',
  'Military cordon',
  'Gas leak',
  'Structure fire',
  'Rad storm',
];

/** "Lifts" estimates (the server sends an index; it is mapped with modulo). */
export const REOPEN_TEXT: string[] = ['unknown', 'est. 1-3 days', 'unknown', 'est. 2-4 days', 'est. 1-2 days'];

/** Everything else the map shows. */
export const N = {
  // device + headings
  device: 'SCRAPTRAK™ MK. II',
  mapHeading: 'SECTOR GRID',
  mapHint: 'HOVER / TAP A ZONE TO PROBE',
  mapAria: 'Sector map',
  mapSvgAria: 'Map of sectors',
  sideHeading: 'SECTOR FILE',
  sideAria: 'Sector details',
  closeSheet: 'CLOSE',
  shiftLabel: 'THE SHIFT',
  shiftNext: 'next in {h}h {m}m',
  shiftSoon: 'next in <1m',

  // zone types
  zoneSector: 'sector',
  zoneClosed: 'quarantined',
  zoneMystery: 'anomaly',
  unidentifiedSignal: 'Unidentified signal',
  signalsToday: 'SIGNALS TODAY',
  closedCount: 'QUARANTINED',
  acquiring: 'acquiring signal',

  // map status (loading / error)
  acquiringStatus: 'Acquiring signal...',
  mapError: 'The map could not be reached. Check your connection and try again.',
  retry: 'Retry',

  // side panel
  emptySide: 'NO SECTOR SELECTED',
  emptySideHelp: 'Probe zones with the SCRAPTRAK. Each zone has its own loot. Hotter zones cost more and turn up rarer finds.',
  sideAcquiring: 'Acquiring signal. The sector file opens when the grid is in.',
  rumouredTag: 'Rumoured: {tag}',
  entryCost: 'Entry cost',
  heatRow: 'Heat',
  oddsRow: 'Loot odds',
  streetRow: 'Word on the street',
  reasonRow: 'Reason',
  reopensRow: 'Lifts',
  closedBanner: 'QUARANTINED',
  closedNote: 'SCRAPTRAK returns a dead flat tone. This zone cannot be swept until the quarantine lifts.',
  mysteryBanner: 'Anomaly: unidentified signal. It is only on the grid today.',
  anomalyNote: 'Anomalies use Redline readings.',

  // buttons
  sweepBtn: 'Sweep this sector',
  sweepSignalBtn: 'Sweep the signal',
  sweepingBtn: 'Sweeping...',
  closedBtn: 'Zone quarantined',
  acquiringBtn: 'Acquiring signal...',
  needRpBtn: 'Need {rp} RP',
  soundOn: 'Sound: on',
  soundOff: 'Sound: off',

  // probe readout (live region)
  probeIdle: 'AWAITING PROBE',
  probeAcquiring: 'ACQUIRING SIGNAL',
  probeClosed: 'PROBING: {name}  |  ZONE QUARANTINED, no return signal',
  probeMystery: 'PROBING: {name}  |  anomaly, heat {heat}',
  probeSectorHeat: 'PROBING: {name}  |  {heat} ({n} / 5)',
  hintSoundOff: 'Sound is off. Use the sound button to hear the probe.',
  hintSoundOn: 'Faster beeps = hotter zone. Flat tone = quarantined. Warble = anomaly.',

  // errors / notes
  notEnoughRp: 'Not enough RP. A sweep here costs {rp} RP.',
  mapShifted: 'The map just shifted. Check the new readings.',
  noItems: 'The sweep turned up nothing. Nothing was charged. Try again.',
  sweepFailed: 'The sweep did not go through. Try again.',
  priceShifted: 'Prices just shifted. Check the new readings.',
  zoneClosedNote: 'Zone quarantined: {name}.',

  // sweep overlay
  sweepAria: 'Sweep result',
  sweepStatus: 'sweeping...',
  sweepLocked: 'locked: {name}',
  cardLimited: 'limited edition',
  collect: 'Collect',
  collectAuto: 'Got it',
  claimCode: 'Claim code',
  rpChange: 'RP',
  xpChange: 'XP',
  levelRow: 'Level',
  balanceRow: 'Balance',
  foundHeat: 'Found at',
  mapFoundIn: 'found in {name}',
  strayFrom: 'Strayed from {name}',
  anomalyCard: 'Anomaly: read at Redline.',
};

/** Dev-only strings. Empty in production builds (the ternary is resolved at build time), so they are not shipped. */
export const DEV_N: Partial<Record<'devSimTomorrow' | 'devReset' | 'devLocalPreview' | 'previewBanner' | 'previewBtn', string>> = import.meta.env.DEV
  ? {
      previewBtn: 'Preview only',
      devSimTomorrow: 'Simulate tomorrow',
      devReset: 'Reset day',
      devLocalPreview: 'local preview (no server, no sweep)',
      previewBanner: 'DEV: local preview layout. Sweeping is off.',
    }
  : {};

/** Replace {key} placeholders. */
export function fill(text: string, vars: Record<string, string | number>): string {
  return text.replace(/\{(\w+)\}/g, (_m, k: string) => (k in vars ? String(vars[k]) : ''));
}
