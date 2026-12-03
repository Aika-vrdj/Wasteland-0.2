import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { supabase } from '../lib/supabase';
import { getDailyLayout, localDayNumber, localToMapLayout } from './dailyLayout';
import { parseServerMap } from './serverMap';
import type { MapLayout } from './serverMap';

// STAGE 3b: production shows ONLY the server's map (wasteland_get_daily_map). It never falls back to the
// local generator. The local generator (dailyLayout.ts) is reachable only when import.meta.env.DEV is true
// ("local preview" / "Simulate tomorrow"); those branches are removed from production builds.
const DEV = import.meta.env.DEV;

const SHIFT_JITTER_MS = 2000; // refetch a few seconds after the Shift so the server has rolled over
const RETRY_MS = 30000;

export type MapStatus = 'loading' | 'ready' | 'error';

export interface DailyLayoutState {
  /** null while loading for the first time or after a failed first load. */
  layout: MapLayout | null;
  status: MapStatus;
  /** Fetch again now (retry button; after the server says the map changed). */
  reload: () => void;
  /** DEV only: the layout comes from the local generator and sweeping must stay disabled. Always false in production. */
  previewing: boolean;
  togglePreview: () => void;
  dayOffset: number;
  simulateTomorrow: () => void;
  resetDay: () => void;
}

export function useDailyLayout(): DailyLayoutState {
  const [server, setServer] = useState<MapLayout | null>(null);
  const [status, setStatus] = useState<MapStatus>('loading');
  const serverRef = useRef<MapLayout | null>(null);
  serverRef.current = server;
  const seq = useRef(0);
  const retryTimer = useRef<number>(0);
  const aliveRef = useRef(true);

  // URL params are read only inside `if (import.meta.env.DEV)`, so none of this is in the production bundle.
  const [preview, setPreview] = useState<boolean>(() => {
    if (import.meta.env.DEV) {
      const p = new URLSearchParams(window.location.search);
      return p.get('local') === '1' || p.has('day') || p.get('mystery') === 'all';
    }
    return false;
  });
  const [dayOffset, setDayOffset] = useState<number>(() => {
    if (import.meta.env.DEV) {
      return parseInt(new URLSearchParams(window.location.search).get('day') ?? '0', 10) || 0;
    }
    return 0;
  });

  const load: () => Promise<void> = useCallback(async (): Promise<void> => {
    const mine = ++seq.current;
    window.clearTimeout(retryTimer.current);
    let parsed: MapLayout | null = null;
    try {
      const { data, error } = await supabase.rpc('wasteland_get_daily_map');
      if (!error) parsed = parseServerMap(data);
    } catch {
      parsed = null;
    }
    if (!aliveRef.current || mine !== seq.current) return;
    if (parsed) {
      setServer(parsed);
      setStatus('ready');
      // Same day again although our clock says the Shift has passed (client clock ahead of the server):
      // look again later instead of leaving a stale map on screen.
      if (parsed.nextShiftAt !== null && Date.now() >= parsed.nextShiftAt && serverRef.current?.key === parsed.key) {
        retryTimer.current = window.setTimeout(() => { void load(); }, RETRY_MS);
      }
    } else if (serverRef.current) {
      // We still have a (possibly stale) map: keep it and try again quietly.
      retryTimer.current = window.setTimeout(() => { void load(); }, RETRY_MS);
    } else {
      setStatus('error');
    }
  }, []);

  useEffect(() => {
    aliveRef.current = true;
    void load();
    return () => { aliveRef.current = false; window.clearTimeout(retryTimer.current); };
  }, [load]);

  // Refetch just after the next Shift, and when a sleeping tab comes back past it.
  const nextShiftAt = server?.nextShiftAt ?? null;
  useEffect(() => {
    if (nextShiftAt === null) return;
    const wait = Math.max(1000, nextShiftAt - Date.now() + SHIFT_JITTER_MS + Math.random() * 3000);
    const timer = window.setTimeout(() => { void load(); }, wait);
    const onVisible = () => {
      if (document.visibilityState === 'visible' && Date.now() >= nextShiftAt) void load();
    };
    document.addEventListener('visibilitychange', onVisible);
    return () => {
      window.clearTimeout(timer);
      document.removeEventListener('visibilitychange', onVisible);
    };
  }, [nextShiftAt, load]);

  const reload = useCallback(() => {
    setStatus(s => (serverRef.current ? s : 'loading'));
    void load();
  }, [load]);

  // ---- DEV only: local preview (never reached in production)
  const previewing = DEV && preview;
  const previewLayout = useMemo<MapLayout | null>(() => {
    if (!DEV || !preview) return null;
    const d = new Date();
    if (dayOffset) d.setDate(d.getDate() + dayOffset);
    const dn = localDayNumber(d);
    const today = localDayNumber(new Date());
    const l = getDailyLayout(d, {
      allMystery: new URLSearchParams(window.location.search).get('mystery') === 'all',
      forceMystery: (((dn - today) % 4) + 4) % 4 === 2,
    });
    return localToMapLayout(l, d);
  }, [preview, dayOffset]);

  const togglePreview = useCallback(() => { if (DEV) setPreview(p => !p); }, []);
  const simulateTomorrow = useCallback(() => { if (DEV) { setPreview(true); setDayOffset(o => o + 1); } }, []);
  const resetDay = useCallback(() => { if (DEV) setDayOffset(0); }, []);

  if (previewing && previewLayout) {
    return { layout: previewLayout, status: 'ready', reload, previewing: true, togglePreview, dayOffset, simulateTomorrow, resetDay };
  }
  return { layout: server, status, reload, previewing: false, togglePreview, dayOffset: 0, simulateTomorrow, resetDay };
}
