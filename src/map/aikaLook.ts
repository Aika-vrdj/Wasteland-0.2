// Daily Aika on the map tab: one look per map day, the same for every player.
// Keys are 'YYYY-MM-DD' (server) or 'local-<number>' (dev preview). Consecutive days step to the next look.

export const AIKA_LOOKS = [
  '/art/aika/last-dj.webp',
  '/art/aika/road-rebel.webp',
  '/art/aika/signal-hunter.webp',
] as const;

function dayNumberOf(dayKey: string): number | null {
  const iso = /^(\d{4})-(\d{2})-(\d{2})$/.exec(dayKey);
  if (iso) return Date.UTC(Number(iso[1]), Number(iso[2]) - 1, Number(iso[3])) / 86400000;
  const local = /^local-(-?\d+)$/.exec(dayKey);
  return local ? Number(local[1]) : null;
}

/** Steps through a list of len entries, one per day; no key or an unknown format gives 0. */
export function dayIndex(dayKey: string | null, len: number): number {
  const n = dayKey === null ? null : dayNumberOf(dayKey);
  return n === null ? 0 : ((n % len) + len) % len;
}

/** Index into AIKA_LOOKS. */
export function aikaLook(dayKey: string): number {
  return dayIndex(dayKey, AIKA_LOOKS.length);
}
