import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { KeyboardEvent as ReactKeyboardEvent, PointerEvent as ReactPointerEvent, RefObject } from 'react';
import { supabase } from '../lib/supabase';
import { sfx } from '../lib/sfx';
import { cssVars } from '../lib/cssVars';
import { RARITY_COLOR } from '../lib/rarity';
import { Collectible, InventoryItem } from '../types';
import { ParticleBurst } from './ParticleBurst';
import { RedeemCodeModal } from './RedeemCodeModal';
import { AikaRequest } from './AikaRequest';
import type { AikaNeed } from './AikaRequest';
import { nudgeWorld } from './WastelandWorld';
import { MYSTERY, ROAD_PATHS, SECTORS, ZONE_BY_ID, STREET_TALK } from '../map/mapData';
import type { Zone } from '../map/mapData';
import { N, DEV_N, HEAT_NAMES, RARITY_LABELS, fill, sectorName } from '../map/names';
import { A } from '../map/aikaNames';
import { L } from '../launch/names';
import { useDailyLayout } from '../map/useDailyLayout';
import { beep, deadTone, isAudible, readSoundPref, sweepTone, unlock, warble, writeSoundPref } from '../map/geigerAudio';

// Stage 3b sector map. The server decides everything: wasteland_get_daily_map() gives today's heat, cost,
// quarantines and anomalies; wasteland_sweep(p_target) charges the cost and rolls the item from that heat's odds.
// The client only displays what it is told (contract: supabase/STAGE_3B_CONTRACT.md).
// There is no "Deep scan" any more: heat is visible to everyone.

const DEV = import.meta.env.DEV;

const RARITY_POS: Record<string, number> = { common: 14, uncommon: 40, rare: 64, legendary: 90 };
const AUTO_CLOSE_MS = 2500; // result card hold time
const AUTO_CLOSE_LONG_MS = 4000; // legendary or recovered item: more to read
const ODDS_ORDER = ['common', 'uncommon', 'rare', 'legendary'] as const;

interface GachaRollResult {
  success: boolean;
  error?: string;
  item?: Collectible;
  xp_gained?: number;
  new_rebel_points?: number;
  new_level?: number;
  new_xp?: number;
}

/** What wasteland_sweep() returns (on top of the fields App's handler uses). */
interface SweepResult extends GachaRollResult {
  target?: string;
  heat?: number;
  rp_spent?: number;
  map_day?: string;
  /** Launch week: one of the player's own stolen items won back on top of the normal find. */
  recovered?: { id?: string; name?: string; rarity?: string; image_url?: string } | null;
  /** Sector id the item wandered in from; missing when it is local (or on an older server). */
  stray_from?: string | null;
}

interface SectorMapProps {
  rebelPoints: number;
  onRollResult: (result: GachaRollResult) => void;
  /** The outcome of a sweep is unclear (transport error, or the server says our RP is short): re-read the player row. */
  onSweepUncertain: () => void;
  /** True while the MAP tab is shown (pauses the probe loop, closes the mobile sheet on tab change). */
  active: boolean;
  /** Passed through to Aika's daily request. */
  linked: boolean;
  playerLoaded: boolean;
  inventory: InventoryItem[];
  onOpenAccount: () => void;
}

type Phase = 'idle' | 'sweeping' | 'result';

interface SweepOutcome {
  item: Collectible;
  rpSpent: number | null;
  rpAfter: number | null;
  xpGained: number | null;
  level: number | null;
  heat: number | null;
  anomaly: boolean;
  zoneName: string;
  recovered: { name: string; imageUrl: string | null } | null;
  /** Name of the sector a stray came from. */
  strayFrom: string | null;
}

const SHEET_QUERY = '(max-width: 980px)';
const isSheetMode = () => window.matchMedia(SHEET_QUERY).matches;
const prefersReducedMotion = () => window.matchMedia('(prefers-reduced-motion: reduce)').matches;
const sleep = (ms: number) => new Promise<void>(res => window.setTimeout(res, ms));

function heatKind(h: number): 'hot' | 'cold' | 'mid' {
  return h >= 4 ? 'hot' : h <= 1 ? 'cold' : 'mid';
}

// ---------------------------------------------------------------- SCRAPTRAK dial

function pol(a: number, r: number): string {
  const t = (a * Math.PI) / 180;
  return `${(110 + r * Math.sin(t)).toFixed(2)},${(108 - r * Math.cos(t)).toFixed(2)}`;
}

const DIAL_COLORS = ['#3FB8AF', '#6fa66a', '#E8B23D', '#D97A34', '#C81E3A'];

function Dial({ needleRef, ledRef }: { needleRef: RefObject<SVGGElement>; ledRef: RefObject<SVGCircleElement> }) {
  const arcs = [];
  for (let i = 0; i < 5; i++) {
    const a0 = -70 + i * 28;
    arcs.push(<path key={i} d={`M${pol(a0, 80)} A80,80 0 0 1 ${pol(a0 + 26, 80)}`} fill="none" stroke={DIAL_COLORS[i]} strokeWidth={5} opacity={0.75} />);
  }
  const ticks = [];
  for (let k = 0; k <= 30; k++) {
    const a = -70 + k * (140 / 30);
    const big = k % 5 === 0;
    ticks.push(<path key={k} d={`M${pol(a, 74)} L${pol(a, big ? 62 : 67)}`} stroke={big ? '#8A8378' : '#45392f'} strokeWidth={big ? 2 : 1} />);
  }
  return (
    <svg className="sm-dial" viewBox="0 0 220 130" role="img" aria-label="SCRAPTRAK dial">
      <defs>
        <linearGradient id="sm-face" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stopColor="#1B1613" /><stop offset="1" stopColor="#0a0808" /></linearGradient>
      </defs>
      <rect x="2" y="2" width="216" height="126" rx="6" fill="url(#sm-face)" stroke="#2A2320" strokeWidth={2} />
      {arcs}
      {ticks}
      <text x="110" y="58" textAnchor="middle" fontSize="9" letterSpacing="3" fill="#8A8378" fontFamily="monospace">SCRAPTRAK</text>
      <circle ref={ledRef} cx="200" cy="18" r="5" fill="#C81E3A" opacity={0.15} />
      <g ref={needleRef} transform="rotate(-66 110 108)">
        <line x1="110" y1="108" x2="110" y2="30" stroke="#C81E3A" strokeOpacity={0.3} strokeWidth={6} strokeLinecap="round" />
        <line x1="110" y1="108" x2="110" y2="30" stroke="#C81E3A" strokeWidth={2.4} />
      </g>
      <circle cx="110" cy="108" r="8" fill="#3a322c" stroke="#8A8378" />
      <circle cx="110" cy="108" r="3" fill="#120F0D" />
    </svg>
  );
}

// ---------------------------------------------------------------- map decorations

function Wire({ z }: { z: Zone }) {
  const x0 = z.cx - z.rx * 0.78;
  const x1 = z.cx + z.rx * 0.78;
  return (
    <g className="sm-cwire">
      {([[-0.3, 0.28, 1], [0.12, -0.32, -1]] as const).map(([a, b, dir], i) => {
        const y0 = z.cy + z.ry * a;
        const y1 = z.cy + z.ry * b;
        const qx = (x0 + x1) / 2;
        const qy = (y0 + y1) / 2 + 12 * dir;
        let barbs = '';
        for (let k = 1; k < 9; k++) {
          const t = k / 9;
          const u = 1 - t;
          const x = u * u * x0 + 2 * u * t * qx + t * t * x1;
          const y = u * u * y0 + 2 * u * t * qy + t * t * y1;
          barbs += `M${(x - 3).toFixed(1)},${(y - 3).toFixed(1)}l6,6m0,-6l-6,6`;
        }
        return (
          <g key={i}>
            <path d={`M${x0.toFixed(1)},${y0.toFixed(1)} Q${qx.toFixed(1)},${qy.toFixed(1)} ${x1.toFixed(1)},${y1.toFixed(1)}`} fill="none" stroke="#b9b2a7" strokeOpacity={0.75} strokeWidth={1.3} />
            <path d={barbs} stroke="#b9b2a7" strokeOpacity={0.8} strokeWidth={1} fill="none" />
          </g>
        );
      })}
    </g>
  );
}

/** Zone label: multi-word names wrap onto two lines so they stay inside their shape (bigger text on phones, see CSS). */
function ZoneLabel({ z }: { z: Zone }) {
  const words = z.name.split(' ');
  if (words.length < 2 || z.name.length <= 11) {
    return <text className="sm-lbl" x={z.cx} y={z.cy - 2}>{z.name}</text>;
  }
  // split at the space that balances the two lines best
  let best = 1;
  let bestDiff = Infinity;
  for (let i = 1; i < words.length; i++) {
    const diff = Math.abs(words.slice(0, i).join(' ').length - words.slice(i).join(' ').length);
    if (diff < bestDiff) { bestDiff = diff; best = i; }
  }
  return (
    <text className="sm-lbl" x={z.cx} y={z.cy - 9}>
      <tspan x={z.cx}>{words.slice(0, best).join(' ')}</tspan>
      <tspan x={z.cx} dy="1.1em">{words.slice(best).join(' ')}</tspan>
    </text>
  );
}

function Lock({ z }: { z: Zone }) {
  return (
    <g className="sm-cwire" transform={`translate(${z.cx},${z.cy + 32})`}>
      <circle r="13" fill="rgba(12,9,8,.85)" stroke="#E8B23D" strokeWidth={1.4} />
      <rect x="-6" y="-2" width="12" height="9" rx="1.5" fill="#E8B23D" />
      <path d="M-3.5,-2V-5a3.5,3.5 0 0 1 7,0V-2" fill="none" stroke="#E8B23D" strokeWidth={1.8} />
      <rect x="-1" y="1.5" width="2" height="3.5" fill="#120F0D" />
    </g>
  );
}

/** Five pips: filled count = heat (0 shows five empty rings). Plain circles, no filters. */
function HeatPips({ z, h }: { z: Zone; h: number }) {
  const col = h >= 4 ? '#C81E3A' : h >= 2 ? '#E8B23D' : '#3FB8AF';
  const pips = [];
  for (let k = 0; k < 5; k++) {
    pips.push(<circle key={k} cx={z.cx - 26 + k * 13} cy={z.cy + 32} r={4.5} fill={k < h ? col : 'none'} stroke="rgba(201,194,184,.65)" strokeWidth={1} />);
  }
  return <g className="sm-pips" aria-hidden="true">{pips}</g>;
}

// ---------------------------------------------------------------- component

export function SectorMap({ rebelPoints, onRollResult, onSweepUncertain, active, linked, playerLoaded, inventory, onOpenAccount }: SectorMapProps) {
  const { layout, status, reload, previewing, togglePreview, dayOffset, simulateTomorrow, resetDay } = useDailyLayout();

  const [selected, setSelected] = useState<string | null>(null);
  const [hover, setHover] = useState<string | null>(null);
  const [focusId, setFocusId] = useState<string | null>(null);
  const [sheetOpen, setSheetOpen] = useState(false);
  const [phase, setPhase] = useState<Phase>('idle');
  const [lockedRarity, setLockedRarity] = useState<string | null>(null);
  const [outcome, setOutcome] = useState<SweepOutcome | null>(null);
  const [note, setNote] = useState('');
  const [burstTrigger, setBurstTrigger] = useState(0);
  const [claimOpen, setClaimOpen] = useState(false);
  const [imgFailed, setImgFailed] = useState(false);
  const [soundOn, setSoundOn] = useState<boolean>(() => readSoundPref());
  // Aika's open request, reported by AikaRequest, for the phone strip at the top
  const [need, setNeed] = useState<AikaNeed | null>(null);
  const reqCardRef = useRef<HTMLElement>(null);
  const goToRequest = () => {
    const card = reqCardRef.current;
    if (!card) return;
    sfx.click();
    card.scrollIntoView({ behavior: prefersReducedMotion() ? 'auto' : 'smooth', block: 'start' });
    card.focus({ preventScroll: true });
  };
  const [identified, setIdentified] = useState<Set<string>>(() => new Set<string>());

  const mapRef = useRef<SVGGElement>(null);
  const needleRef = useRef<SVGGElement>(null);
  const ledRef = useRef<SVGCircleElement>(null);
  const sheetCloseRef = useRef<HTMLButtonElement>(null);
  const dlgRef = useRef<HTMLDivElement>(null);
  const collectRef = useRef<HTMLButtonElement>(null);
  const openerRef = useRef<HTMLElement | null>(null);
  const wantFocusBack = useRef(false);
  const downOnOverlay = useRef(false);
  const noteTimer = useRef<number>(0);
  const nudgeTimer = useRef<number>(0);
  const aliveRef = useRef(true);
  useEffect(() => {
    aliveRef.current = true;
    return () => { aliveRef.current = false; window.clearTimeout(nudgeTimer.current); };
  }, []);
  const phaseRef = useRef<Phase>('idle');
  phaseRef.current = phase;
  const activeRef = useRef(active);
  activeRef.current = active;
  const soundRef = useRef(soundOn);
  soundRef.current = soundOn;
  const selectedRef = useRef<string | null>(null);
  selectedRef.current = selected;

  const zones: Zone[] = useMemo(
    () => (layout ? SECTORS.concat(MYSTERY.filter(m => layout.mysteryIds.includes(m.id))) : SECTORS),
    [layout],
  );

  const heatName = (h: number): string => layout?.levels.find(l => l.heat === h)?.name ?? HEAT_NAMES[h] ?? '';
  const heatOf = (id: string): number => layout?.heat[id] ?? 0;

  // Time until the next Shift (the server's next_shift_at). Refreshed once a minute.
  const [clock, setClock] = useState(() => Date.now());
  useEffect(() => {
    if (!active) return;
    setClock(Date.now());
    const id = window.setInterval(() => setClock(Date.now()), 60000);
    return () => window.clearInterval(id);
  }, [active]);
  const shiftText = useMemo(() => {
    if (!layout || layout.nextShiftAt === null) return '';
    const mins = Math.ceil((layout.nextShiftAt - clock) / 60000);
    // under a minute: "<1m" (never "0h 0m")
    return mins < 1 ? N.shiftSoon : fill(N.shiftNext, { h: Math.floor(mins / 60), m: mins % 60 });
  }, [layout, clock]);

  // A new day can remove an anomaly: drop a selection that no longer exists; anomaly names re-veil.
  useEffect(() => {
    if (selected && !zones.some(z => z.id === selected)) { setSelected(null); setSheetOpen(false); }
    setIdentified(new Set<string>());
  }, [layout?.key]); // eslint-disable-line react-hooks/exhaustive-deps

  const showNote = useCallback((text: string) => {
    window.clearTimeout(noteTimer.current);
    setNote(text);
    if (text) noteTimer.current = window.setTimeout(() => setNote(''), 4500);
  }, []);
  useEffect(() => () => window.clearTimeout(noteTimer.current), []);

  const zoneLabel = (z: Zone) => (z.mystery && !identified.has(z.id) ? N.unidentifiedSignal : z.name);

  // ---- probe (what the dial / readout currently look at)
  const probeId = hover ?? focusId ?? selected;
  const probe = useMemo(() => {
    if (!layout || !probeId || !ZONE_BY_ID[probeId]) return { key: '', mode: 0, heat: 0 };
    if (layout.closed[probeId]) return { key: probeId, mode: 1, heat: 0 };
    if (ZONE_BY_ID[probeId].mystery) return { key: probeId, mode: 2, heat: layout.heat[probeId] ?? 5 };
    return { key: probeId, mode: 3, heat: layout.heat[probeId] ?? 0 };
  }, [probeId, layout]);
  const probeRef = useRef(probe);
  probeRef.current = probe;

  const describeProbe = (id: string | null): string => {
    if (!id || !ZONE_BY_ID[id]) return N.probeIdle;
    if (!layout) return N.probeAcquiring;
    const z = ZONE_BY_ID[id];
    const name = zoneLabel(z).toUpperCase();
    const h = layout.heat[id] ?? 0;
    if (layout.closed[id]) return fill(N.probeClosed, { name });
    if (z.mystery) return fill(N.probeMystery, { name, heat: heatName(h) });
    return fill(N.probeSectorHeat, { name, n: h, heat: heatName(h) });
  };
  const probeText = describeProbe(probeId);
  // Screen readers hear focus/selection changes only, not every mouse hover.
  const liveText = describeProbe(focusId ?? selected);

  // ---- geiger loop: needle + LED always, beeps only when sound is on. Runs only while the MAP tab is shown and idle.
  useEffect(() => {
    if (!active || phase !== 'idle') return;
    const rm = prefersReducedMotion();
    let raf = 0;
    let last = performance.now();
    let angle = -66, kick = 0, ledV = 0, beepAcc = 0, deadN = 0;
    let lastKey = '', lastNA = '', lastLO = '';
    const frame = (now: number) => {
      const dt = Math.min(0.1, (now - last) / 1000);
      last = now;
      const p = probeRef.current;
      const h = p.heat;
      const rate = p.mode === 0 ? 0 : p.mode === 1 ? 0.8 : p.mode === 2 ? 1.4 : 0.6 + Math.pow(h / 5, 1.6) * 7.4;
      const base = p.mode === 0 ? -66 : p.mode === 1 ? -68 : p.mode === 2 ? -10 : -60 + h * 24;
      let amp = p.mode === 0 ? 0.6 : p.mode === 1 ? 0.3 : p.mode === 2 ? 5 : 1.5 + h * 2.4;
      if (rm) amp *= 0.3;
      if (p.key !== lastKey) { lastKey = p.key; beepAcc = 0.9; } // react quickly when the target changes
      beepAcc += rate * dt;
      if (beepAcc >= 1) {
        beepAcc -= 1;
        kick += (Math.random() - 0.5) * amp * 2;
        ledV = 1;
        if (soundRef.current) {
          if (p.mode === 1) { deadN++; deadTone(deadN % 3 === 0); }
          else if (p.mode === 2) warble();
          else if (p.mode === 3) beep(h);
        }
      }
      kick *= Math.exp(-dt * 10);
      angle += (base + kick - angle) * Math.min(1, dt * 9);
      const na = `rotate(${angle.toFixed(1)} 110 108)`;
      if (na !== lastNA && needleRef.current) { lastNA = na; needleRef.current.setAttribute('transform', na); }
      ledV = Math.max(0, ledV - dt * 9);
      const lo = (0.15 + ledV * 0.85).toFixed(2);
      if (lo !== lastLO && ledRef.current) { lastLO = lo; ledRef.current.setAttribute('opacity', lo); }
      raf = requestAnimationFrame(frame);
    };
    raf = requestAnimationFrame(frame);
    return () => cancelAnimationFrame(raf);
  }, [active, phase]);

  // ---- selection / mobile sheet
  const select = useCallback((id: string) => {
    sfx.click();
    setSelected(id);
    setSheetOpen(true);
    setNote('');
  }, []);

  const closeSheet = useCallback((returnFocus: boolean) => {
    setSheetOpen(false);
    const id = selectedRef.current;
    if (!returnFocus || !id) return;
    mapRef.current?.querySelector<SVGGElement>(`[data-id="${id}"]`)?.focus({ preventScroll: true });
  }, []);

  // Mobile sheet: move focus to CLOSE when it opens (the button is hidden, so this is a no-op, on desktop).
  useEffect(() => {
    if (sheetOpen && isSheetMode() && phase === 'idle') sheetCloseRef.current?.focus();
  }, [sheetOpen, selected]); // eslint-disable-line react-hooks/exhaustive-deps

  // Escape closes the sheet (only a modal-style sheet at <= 980px).
  useEffect(() => {
    if (!sheetOpen || phase !== 'idle') return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== 'Escape' || !isSheetMode()) return;
      closeSheet(true);
    };
    document.addEventListener('keydown', onKey);
    return () => document.removeEventListener('keydown', onKey);
  }, [sheetOpen, phase, closeSheet]);

  // Leaving the MAP tab closes the sheet and drops hover/focus probing.
  useEffect(() => {
    if (!active) { setSheetOpen(false); setHover(null); setFocusId(null); }
  }, [active]);

  // ---- keyboard on sectors: Enter/Space select, arrows jump to the nearest zone in that direction
  const onZoneKey = (e: ReactKeyboardEvent<SVGGElement>, z: Zone) => {
    if (e.key === 'Enter' || e.key === ' ') {
      e.preventDefault();
      select(z.id);
      return;
    }
    const dir: Record<string, [number, number]> = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] };
    const d = dir[e.key];
    if (!d) return;
    e.preventDefault();
    let best: Zone | null = null;
    let bestScore = Infinity;
    for (const o of zones) {
      if (o.id === z.id) continue;
      const dx = o.cx - z.cx;
      const dy = o.cy - z.cy;
      const along = dx * d[0] + dy * d[1];
      if (along <= 0) continue;
      const across = Math.abs(dx * d[1] - dy * d[0]);
      const score = along + across * 2;
      if (score < bestScore) { bestScore = score; best = o; }
    }
    if (best) mapRef.current?.querySelector<SVGGElement>(`[data-id="${best.id}"]`)?.focus({ preventScroll: true });
  };

  // ---- sound toggle (default off, remembered)
  const toggleSound = () => {
    const next = !soundOn;
    setSoundOn(next);
    writeSoundPref(next);
    if (next) { unlock(); window.setTimeout(() => beep(2), 80); }
  };
  // Browsers only let audio start after a gesture: a remembered "on" is resumed by the first tap/key on the map.
  const gesture = () => { if (soundRef.current && !isAudible()) unlock(); };

  // ---- sweep
  const finishOverlay = useCallback(() => {
    wantFocusBack.current = true;
    setClaimOpen(false);
    setOutcome(null);
    setLockedRarity(null);
    setPhase('idle');
  }, []);

  // After the overlay is gone (and the sweep button is enabled again) give focus back.
  useEffect(() => {
    if (phase !== 'idle' || !wantFocusBack.current) return;
    wantFocusBack.current = false;
    const el = openerRef.current;
    if (el && el.isConnected && !(el as HTMLButtonElement).disabled) el.focus({ preventScroll: true });
    else if (selectedRef.current) mapRef.current?.querySelector<SVGGElement>(`[data-id="${selectedRef.current}"]`)?.focus({ preventScroll: true });
  }, [phase]);

  const selZone = selected ? ZONE_BY_ID[selected] ?? null : null;

  const sweep = async () => {
    if (phaseRef.current !== 'idle' || !selZone || !layout || previewing) return;
    const zone = selZone;
    const cost = layout.cost[zone.id];
    if (layout.closed[zone.id]) { showNote(fill(N.zoneClosedNote, { name: layout.closed[zone.id].reason })); return; }
    if (typeof cost !== 'number') return;
    if (rebelPoints < cost) { showNote(fill(N.notEnoughRp, { rp: cost })); return; }

    const rm = prefersReducedMotion();
    openerRef.current = document.activeElement instanceof HTMLElement ? document.activeElement : null;
    phaseRef.current = 'sweeping';
    setPhase('sweeping');
    setLockedRarity(null);
    setNote('');
    setImgFailed(false);
    sfx.click();
    sfx.sweep();
    if (soundRef.current) sweepTone(rm ? 0.5 : 1.8);

    let data: SweepResult | null = null;
    let errText: string | null = null;
    try {
      // The roll (heat, cost, rarity, item, XP/level) is decided server-side by wasteland_sweep().
      // The client names the target and the cost the player saw (p_expected_cost, so the server can refuse
      // if the price moved); it never supplies odds, or point/XP values.
      const [res] = await Promise.all([
        supabase.rpc('wasteland_sweep', { p_target: zone.id, p_expected_cost: cost }),
        sleep(rm ? 400 : 1800),
      ]);
      if (res.error) { errText = N.sweepFailed; onSweepUncertain(); }
      else if (!res.data || typeof res.data !== 'object') { errText = N.sweepFailed; onSweepUncertain(); }
      else {
        data = res.data as SweepResult;
        if (!data.success) {
          const code = data.error;
          if (code === 'unknown_target' || code === 'quarantined') { errText = N.mapShifted; reload(); }
          else if (code === 'price_changed') { errText = N.priceShifted; reload(); }
          else if (code === 'not_enough_rp') { errText = fill(N.notEnoughRp, { rp: cost }); onSweepUncertain(); }
          else if (code === 'no_items') errText = N.noItems;
          else errText = N.sweepFailed;
        }
      }
    } catch {
      errText = N.sweepFailed;
      onSweepUncertain();
    }

    if (!aliveRef.current) return; // unmounted while the sweep was in flight: touch nothing

    if (errText !== null || !data) {
      sfx.error();
      wantFocusBack.current = true;
      phaseRef.current = 'idle';
      setPhase('idle');
      showNote(errText ?? N.sweepFailed);
      return;
    }

    onRollResult(data);
    const rec = data.recovered && typeof data.recovered.name === 'string'
      ? { name: data.recovered.name, imageUrl: typeof data.recovered.image_url === 'string' ? data.recovered.image_url : null }
      : null;
    if (rec) onSweepUncertain(); // the recovered copy is not in local state: re-read the inventory
    if (data.map_day && data.map_day !== layout.key) reload(); // the Shift happened while we were sweeping
    const item = data.item;
    if (!item) {
      // success without an item should not happen; do not leave the overlay hanging
      wantFocusBack.current = true;
      phaseRef.current = 'idle';
      setPhase('idle');
      return;
    }
    setLockedRarity(item.rarity);
    await sleep(rm ? 100 : 650);
    if (!aliveRef.current) return;

    setIdentified(prev => (zone.mystery ? new Set<string>(prev).add(zone.id) : prev));
    setOutcome({
      item,
      rpSpent: typeof data.rp_spent === 'number' ? data.rp_spent : null,
      rpAfter: typeof data.new_rebel_points === 'number' ? data.new_rebel_points : null,
      xpGained: typeof data.xp_gained === 'number' ? data.xp_gained : null,
      level: typeof data.new_level === 'number' ? data.new_level : null,
      heat: typeof data.heat === 'number' ? data.heat : null,
      anomaly: zone.mystery,
      zoneName: zone.name,
      recovered: rec,
      strayFrom: sectorName(data.stray_from),
    });
    phaseRef.current = 'result';
    setPhase('result');
    sfx.reveal(item.rarity);
    if (!rm) {
      setBurstTrigger(t => t + 1);
      nudgeWorld(0, item.rarity === 'legendary' ? -1 : -0.5);
      window.clearTimeout(nudgeTimer.current);
      nudgeTimer.current = window.setTimeout(() => { if (aliveRef.current && activeRef.current) nudgeWorld(0, 0); }, 900);
    }
  };

  // ---- overlay: focus, Tab trap, Escape
  useEffect(() => {
    if (phase === 'sweeping') dlgRef.current?.focus({ preventScroll: true });
    if (phase === 'result') collectRef.current?.focus({ preventScroll: true });
  }, [phase]);

  useEffect(() => {
    if (phase !== 'result' || claimOpen || !active) return;
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') finishOverlay(); };
    document.addEventListener('keydown', onKey);
    return () => document.removeEventListener('keydown', onKey);
  }, [phase, claimOpen, active, finishOverlay]);

  // Auto-close of the result card (UI only: the item is already in the stash). Coupons keep the manual button.
  const [hoverPause, setHoverPause] = useState(false);
  const [kbPause, setKbPause] = useState(false); // set by a real keypress in the card, never by the programmatic focus
  const [docHidden, setDocHidden] = useState(() => document.hidden); // browser tab in the background: don't close unseen
  useEffect(() => {
    const onVis = () => setDocHidden(document.hidden);
    document.addEventListener('visibilitychange', onVis);
    return () => document.removeEventListener('visibilitychange', onVis);
  }, []);
  const holdLeft = useRef(-1); // ms left on the current card; -1 = not started
  const resItem = outcome?.item ?? null;
  const autoClose = phase === 'result' && active && !claimOpen && !!resItem && resItem.type !== 'cupon';
  // reduced motion has no draining bar, so it gets the long hold
  const holdMs = resItem?.rarity === 'legendary' || outcome?.recovered || outcome?.strayFrom || prefersReducedMotion() ? AUTO_CLOSE_LONG_MS : AUTO_CLOSE_MS;
  const paused = hoverPause || kbPause || docHidden;
  useEffect(() => {
    if (!autoClose) { holdLeft.current = -1; setHoverPause(false); setKbPause(false); return; }
    if (holdLeft.current < 0) holdLeft.current = holdMs; // fresh card: full hold for this item
    if (paused) return; // remaining time was saved by the previous cleanup
    const t0 = Date.now();
    const id = window.setTimeout(finishOverlay, holdLeft.current);
    return () => { window.clearTimeout(id); holdLeft.current = Math.max(0, holdLeft.current - (Date.now() - t0)); };
  }, [autoClose, holdMs, paused, finishOverlay]);

  // Tab trap for the sweep dialog.
  const trapTab = (e: ReactKeyboardEvent<HTMLElement>, root: HTMLElement | null) => {
    // any reading/navigation key pauses the auto-close (Tab, arrows for screen readers); Enter/Space/Escape act instead
    if (phaseRef.current === 'result' && !['Enter', ' ', 'Escape'].includes(e.key)) setKbPause(true);
    if (e.key !== 'Tab' || !root) return;
    const f = Array.from(root.querySelectorAll<HTMLElement>('button:not([disabled])'));
    if (f.length === 0) { e.preventDefault(); root.focus(); return; }
    const first = f[0];
    const lastEl = f[f.length - 1];
    if (e.shiftKey && (document.activeElement === first || document.activeElement === root)) { e.preventDefault(); lastEl.focus(); }
    else if (!e.shiftKey && document.activeElement === lastEl) { e.preventDefault(); first.focus(); }
  };

  // ---------------------------------------------------------------- render helpers

  const closedCount = layout ? Object.keys(layout.closed).length : 0;
  const signalCount = layout ? layout.mysteryIds.length : 0;

  const zoneAria = (z: Zone): string => {
    if (!layout) return `${z.name} ${N.zoneSector}, ${N.acquiring}`;
    if (z.mystery) return `${zoneLabel(z)}, ${N.zoneMystery}, ${heatName(heatOf(z.id))}, ${layout.cost[z.id] ?? ''} RP`;
    const c = layout.closed[z.id];
    if (c) return `${z.name} ${N.zoneSector}, ${N.zoneClosed}: ${c.reason}`;
    return `${z.name} ${N.zoneSector}, ${heatName(heatOf(z.id))}, ${layout.cost[z.id] ?? ''} RP`;
  };

  const renderZone = (z: Zone) => {
    const sel = selected === z.id;
    const common = {
      'data-id': z.id,
      role: 'button' as const,
      tabIndex: 0,
      'aria-label': zoneAria(z),
      'aria-pressed': sel,
      onClick: () => select(z.id),
      onKeyDown: (e: ReactKeyboardEvent<SVGGElement>) => onZoneKey(e, z),
      onFocus: () => setFocusId(z.id),
      onBlur: () => setFocusId(cur => (cur === z.id ? null : cur)),
      onPointerEnter: (e: ReactPointerEvent<SVGGElement>) => { if (e.pointerType !== 'touch') setHover(z.id); },
      onPointerLeave: () => setHover(cur => (cur === z.id ? null : cur)),
    };

    // Not loaded yet: neutral shapes, no heat, nothing to sweep.
    if (!layout) {
      return (
        <g key={z.id} className={`sm-zone sm-acq${sel ? ' sel' : ''}`} {...common}>
          <polygon className="sm-body" points={z.pts} />
          <ZoneLabel z={z} />
        </g>
      );
    }

    if (z.mystery) {
      return (
        <g key={`${layout.key}-${z.id}`} className={`sm-zone sm-mystery sm-glitchin${sel ? ' sel' : ''}`} {...common}>
          <circle cx={z.cx} cy={z.cy} r={38} fill="transparent" />
          <circle className="sm-aura" cx={z.cx} cy={z.cy} r={40} fill="url(#sm-mystGrad)" />
          <polygon className="sm-body" points={z.pts} />
          <circle className="sm-halo" cx={z.cx} cy={z.cy} r={26} />
          <text className="sm-q sm-qc" x={z.cx + 2} y={z.cy + 11}>?</text>
          <text className="sm-q sm-qb" x={z.cx - 2} y={z.cy + 11}>?</text>
          <text className="sm-q sm-qa" x={z.cx} y={z.cy + 11}>?</text>
          {identified.has(z.id) && <text className="sm-mlbl" x={z.cx} y={z.cy + 42}>{z.name}</text>}
        </g>
      );
    }

    const closedInfo = layout.closed[z.id];
    if (closedInfo) {
      return (
        <g key={z.id} className={`sm-zone sm-closed${sel ? ' sel' : ''}`} {...common}>
          <polygon className="sm-body" points={z.pts} />
          <polygon className="sm-fx" points={z.pts} fill="url(#sm-hazard)" opacity={0.5} />
          <Wire z={z} />
          <ZoneLabel z={z} />
          <Lock z={z} />
        </g>
      );
    }

    const h = heatOf(z.id);
    const kind = heatKind(h);
    return (
      <g key={z.id} className={`sm-zone sm-h${h}${z.underground ? ' sm-deep' : ''}${sel ? ' sel' : ''}`} {...common}>
        <polygon className="sm-body" points={z.pts} />
        {z.underground && (
          <>
            <ellipse className="sm-strata" cx={z.cx} cy={z.cy} rx={z.rx * 0.72} ry={z.ry * 0.62} />
            <ellipse className="sm-strata" cx={z.cx} cy={z.cy} rx={z.rx * 0.42} ry={z.ry * 0.36} />
          </>
        )}
        {kind === 'hot' && <polygon className={`sm-fx sm-fx-hot${h === 5 ? ' h5' : ''}`} style={{ animationDelay: `-${(z.index * 0.7).toFixed(1)}s` }} points={z.pts} fill="url(#sm-heatGrad)" />}
        {kind === 'cold' && <polygon className="sm-fx sm-fx-cold" style={{ animationDelay: `-${(z.index * 0.3).toFixed(1)}s` }} points={z.pts} fill="url(#sm-frost)" />}
        <ZoneLabel z={z} />
        <HeatPips z={z} h={h} />
      </g>
    );
  };

  // ---- side panel body
  const renderSide = () => {
    if (!selZone) {
      return <div className="g-empty">{N.emptySide}<br />{N.emptySideHelp}</div>;
    }
    const z = selZone;
    if (!layout) {
      return (
        <div>
          <h2 className="sm-zname">{z.name}</h2>
          <div className="g-flav">&ldquo;{z.flavor}&rdquo;</div>
          <div className="g-note">{N.sideAcquiring}</div>
          <button type="button" className="g-btn" disabled>{N.acquiringBtn}</button>
        </div>
      );
    }
    const closedInfo = layout.closed[z.id];
    const veiled = z.mystery && !identified.has(z.id);
    const h = heatOf(z.id);
    const cost = layout.cost[z.id];
    const lv = layout.levels.find(l => l.heat === h);
    const sweeping = phase !== 'idle';
    const afford = typeof cost === 'number' && rebelPoints >= cost;

    return (
      <div>
        <h2 className="sm-zname">{veiled ? N.unidentifiedSignal : z.name}</h2>
        <div className="g-flav">&ldquo;{closedInfo ? closedInfo.flavor : veiled ? z.teaser : z.flavor}&rdquo;</div>

        {closedInfo && (
          <>
            <div className="sm-closedban" role="status">
              <svg width="22" height="22" viewBox="-13 -13 26 26" aria-hidden="true"><rect x="-6" y="-2" width="12" height="9" rx="1.5" fill="#E8B23D" /><path d="M-3.5,-2V-5a3.5,3.5 0 0 1 7,0V-2" fill="none" stroke="#E8B23D" strokeWidth="1.8" /></svg>
              {N.closedBanner}
            </div>
            <div className="g-row sm-danger sm-hi"><span>{N.reasonRow}</span><b>{closedInfo.reason}</b></div>
            <div className="g-row"><span>{N.reopensRow}</span><b>{closedInfo.reopen}</b></div>
            <div className="g-row"><span>{N.entryCost}</span><b>&mdash;</b></div>
            <div className="g-note">{N.closedNote}</div>
            <button type="button" className="g-btn" disabled>{N.closedBtn}</button>
          </>
        )}

        {!closedInfo && (
          <>
            {z.mystery && <div className="sm-sigban" role="status">{N.mysteryBanner}</div>}
            <div>
              {!veiled && z.loot.map(t => <span key={t} className="g-tag">{fill(N.rumouredTag, { tag: t })}</span>)}
            </div>
            <div className="g-row"><span>{N.heatRow}</span><b>{`${heatName(h)} (${h} / 5)`}</b></div>
            <div className="g-row"><span>{N.entryCost}</span><b>{typeof cost === 'number' ? `${cost} RP` : '—'}</b></div>
            {!z.mystery && <div className="g-row"><span>{N.streetRow}</span><b>{STREET_TALK[h] ?? ''}</b></div>}
            {lv && (
              <div className="sm-odds">
                <div className="g-row sm-oddshead"><span>{N.oddsRow}</span></div>
                <div className="sm-bar" aria-hidden="true">
                  {ODDS_ORDER.map(r => <i key={r} style={{ width: `${lv.odds[r]}%`, background: RARITY_COLOR[r] }} />)}
                </div>
                <div className="sm-legend">
                  {ODDS_ORDER.map(r => <span key={r} style={cssVars({ '--c': RARITY_COLOR[r] })}>{RARITY_LABELS[r]}<em>{`${lv.odds[r]}%`}</em></span>)}
                </div>
              </div>
            )}
            {z.mystery && <div className="g-note">{N.anomalyNote}</div>}
            <div className="g-note sm-note" role="status" aria-live="polite">{note}</div>
            <button
              type="button"
              className="g-btn"
              disabled={sweeping || previewing || !afford}
              onClick={sweep}
              onMouseEnter={() => sfx.hover()}
            >
              {sweeping ? N.sweepingBtn
                : previewing ? (DEV_N.previewBtn ?? '')
                : !afford ? fill(N.needRpBtn, { rp: typeof cost === 'number' ? cost : '?' })
                : z.mystery ? N.sweepSignalBtn : N.sweepBtn}
            </button>
          </>
        )}
        {closedInfo && <div className="g-note sm-note" role="status" aria-live="polite">{note}</div>}
      </div>
    );
  };

  const item = outcome?.item ?? null;
  const itemColor = item ? RARITY_COLOR[item.rarity] ?? RARITY_COLOR.common : RARITY_COLOR.common;
  const limited = !!item && 'is_active' in item && item.is_active !== true;

  return (
    <div className="g-stage sm-stage" onPointerDown={gesture} onKeyDown={gesture}>
      {need && (
        <button type="button" className="sm-need" onClick={goToRequest}>
          <b>{A.stripLead}</b>
          <span>{need.name}</span>
          <em>{fill(A.stripFp, { n: need.fp.toLocaleString('en-US') })}</em>
        </button>
      )}
      <section className="g-panel" aria-label={N.mapAria}>
        <div className="g-phead">
          <span>
            {N.mapHeading}
            {layout && (
              <span aria-live="polite">
                <em className={`sm-sig ${signalCount > 0 ? 'on' : 'off'}`}>{N.signalsToday}: {signalCount}</em>
                <em className="sm-sig cl">{N.closedCount}: {closedCount}</em>
              </span>
            )}
          </span>
          <small>{N.mapHint}</small>
        </div>

        {status === 'loading' && !layout && <div className="sm-status" role="status">{N.acquiringStatus}</div>}
        {status === 'error' && !layout && (
          <div className="sm-status sm-status-err" role="alert">
            <span>{N.mapError}</span>
            <button type="button" className="g-btn alt" onClick={reload}>{N.retry}</button>
          </div>
        )}
        {DEV && previewing && <div className="sm-status">{DEV_N.previewBanner}</div>}

        <div className="sm-mapwrap">
          <svg className="sm-map" viewBox="0 0 800 560" role="group" aria-label={N.mapSvgAria} onPointerLeave={() => setHover(null)}>
            <defs>
              <pattern id="sm-hazard" width="14" height="14" patternUnits="userSpaceOnUse" patternTransform="rotate(45)"><rect width="7" height="14" fill="#E8B23D" opacity=".42" /><rect x="7" width="7" height="14" fill="#120F0D" opacity=".55" /></pattern>
              <radialGradient id="sm-mystGrad"><stop offset="0" stopColor="#5ff2e3" stopOpacity=".85" /><stop offset=".5" stopColor="#7a5cff" stopOpacity=".5" /><stop offset="1" stopColor="#7a5cff" stopOpacity="0" /></radialGradient>
              <pattern id="sm-grid" width="40" height="40" patternUnits="userSpaceOnUse"><path d="M40 0H0V40" fill="none" stroke="rgba(201,194,184,.06)" strokeWidth="1" /></pattern>
              <radialGradient id="sm-heatGrad"><stop offset="0" stopColor="#E8B23D" /><stop offset=".55" stopColor="#D97A34" /><stop offset="1" stopColor="#C81E3A" stopOpacity=".2" /></radialGradient>
              <pattern id="sm-frost" width="7" height="7" patternUnits="userSpaceOnUse" patternTransform="rotate(35)">
                <line x1="0" y1="0" x2="0" y2="7" stroke="#bfeee9" strokeWidth="1.2" opacity=".55" /><circle cx="4" cy="3" r=".7" fill="#fff" opacity=".7" />
              </pattern>
            </defs>
            <rect width="800" height="560" fill="url(#sm-grid)" />
            <g fill="none" stroke="rgba(201,194,184,.05)">
              <ellipse cx="400" cy="280" rx="380" ry="250" /><ellipse cx="400" cy="280" rx="300" ry="190" /><ellipse cx="400" cy="280" rx="210" ry="120" />
            </g>
            <path className="sm-river" d="M-10,380 C120,350 180,420 300,400 S470,330 560,340 S720,420 810,380" />
            <g>{ROAD_PATHS.map((d, i) => <path key={i} className="sm-road" d={d} />)}</g>
            <g ref={mapRef}>{zones.map(renderZone)}</g>
            <g transform="translate(760,520)" fill="none" stroke="rgba(201,194,184,.4)" strokeWidth="1.2"><circle r="16" /><path d="M0,-22V22M-22,0H22" /><path d="M0,-16L4,0L0,16L-4,0Z" fill="rgba(217,122,52,.6)" /></g>
            <text x="22" y="542" fill="rgba(201,194,184,.35)" fontSize="10" letterSpacing="2" fontFamily="monospace">1 SQ = 200 M  //  GRID 7</text>
          </svg>
        </div>

        <div className="sm-scrap">
          <Dial needleRef={needleRef} ledRef={ledRef} />
          <div className="sm-sinfo">
            <h2>{N.device}</h2>
            {layout && <div className="sm-date">{N.shiftLabel}: {layout.dayLabel}{shiftText ? ` · ${shiftText}` : ''}</div>}
            <div className="sm-probe" aria-hidden="true">{probeText}</div>
            <div className="sr" role="status" aria-live="polite">{liveText}</div>
            <div className="sm-hint">{soundOn ? N.hintSoundOn : N.hintSoundOff}</div>
            <button type="button" className="g-btn alt sm-snd" aria-pressed={soundOn} onClick={toggleSound}>{soundOn ? N.soundOn : N.soundOff}</button>
            {DEV && (
              <div className="sm-dev" role="group" aria-label="Dev controls (not in production)">
                <span>DEV</span>
                <button type="button" className="g-btn alt" onClick={simulateTomorrow}>{dayOffset === 0 ? DEV_N.devSimTomorrow : `Day +${dayOffset}`}</button>
                {dayOffset !== 0 && <button type="button" className="g-btn alt" onClick={resetDay}>{DEV_N.devReset}</button>}
                <label><input type="checkbox" checked={previewing} onChange={togglePreview} /> {DEV_N.devLocalPreview}</label>
              </div>
            )}
          </div>
        </div>
      </section>

      <aside className={`g-panel g-side${sheetOpen ? ' open' : ''}`} aria-label={N.sideAria}>
        <div className="g-phead">
          <span>{N.sideHeading}</span>
          <button ref={sheetCloseRef} type="button" className="g-close" onClick={() => closeSheet(true)}>{N.closeSheet}</button>
        </div>
        <div className="g-sbody">{renderSide()}</div>
      </aside>

      <AikaRequest
        dayKey={layout?.key ?? null}
        nextShiftAt={layout?.nextShiftAt ?? null}
        active={active}
        linked={linked}
        playerLoaded={playerLoaded}
        inventory={inventory}
        onRefresh={onSweepUncertain}
        onOpenAccount={onOpenAccount}
        cardRef={reqCardRef}
        onNeed={setNeed}
      />

      {phase !== 'idle' && (
        <div
          className="sm-ov"
          onPointerDown={e => { downOnOverlay.current = e.target === e.currentTarget; }}
          onClick={e => { if (phase === 'result' && !claimOpen && downOnOverlay.current && e.target === e.currentTarget) finishOverlay(); downOnOverlay.current = false; }}
        >
          <div
            ref={dlgRef}
            className="g-panel sm-sweepbox"
            role="dialog"
            aria-modal="true"
            aria-label={N.sweepAria}
            aria-describedby={phase === 'result' ? `sm-res-rar sm-res-name${outcome?.strayFrom ? ' sm-res-stray' : ''}` : undefined}
            tabIndex={-1}
            onKeyDown={e => trapTab(e, dlgRef.current)}
          >
            {phase === 'sweeping' && (
              <div role="status">
                <h3>{N.device}</h3>
                <div className="sm-ldial" aria-hidden="true">
                  <div className="sm-lticks">{Array.from({ length: 41 }).map((_, i) => <span key={i} />)}</div>
                  <div
                    className={`sm-lneedle${lockedRarity ? ' locked' : ''}`}
                    style={lockedRarity ? { transform: `translateX(${RARITY_POS[lockedRarity] ?? 50}%)` } : undefined}
                  />
                </div>
                <div className="sm-lst">{lockedRarity ? fill(N.sweepLocked, { name: lockedRarity }) : N.sweepStatus}</div>
              </div>
            )}
            {phase === 'result' && item && outcome && (
              <div
                className="sm-card"
                style={cssVars({ '--rc': itemColor, '--hold': `${holdMs}ms` })}
                // pause only when the mouse actually moves over the card (a resting cursor must not freeze it)
                onPointerMove={e => { if (e.pointerType === 'mouse' && (e.movementX || e.movementY) && !hoverPause) setHoverPause(true); }}
                onPointerLeave={() => setHoverPause(false)}
              >
                <ParticleBurst trigger={burstTrigger} color={itemColor} />
                <div className="sm-rar" id="sm-res-rar">{item.rarity}</div>
                {item.image_url && !imgFailed ? (
                  <img className="sm-cimg" src={item.image_url} alt={item.name} width={96} height={96} decoding="async" onError={() => setImgFailed(true)} />
                ) : (
                  <svg className="sm-cimg" viewBox="0 0 100 100" role="img" aria-label={item.name}>
                    <polygon points="50,6 90,28 90,72 50,94 10,72 10,28" fill="rgba(0,0,0,.35)" stroke={itemColor} strokeWidth="3" />
                  </svg>
                )}
                <h4 id="sm-res-name">{item.name}</h4>
                <div>
                  <span className="g-tag" style={{ color: itemColor, borderColor: itemColor }}>{item.rarity}</span>
                  <span className="g-tag">{item.type === 'cupon' ? 'coupon' : item.type}</span>
                  {limited && <span className="g-tag sm-tag-lim">{N.cardLimited}</span>}
                </div>
                {item.description && <p>{item.description}</p>}
                <p className="sm-found">{fill(N.mapFoundIn, { name: outcome.zoneName })}</p>
                {outcome.strayFrom && <p className="sm-stray" id="sm-res-stray">{fill(N.strayFrom, { name: outcome.strayFrom })}</p>}
                {outcome.anomaly && <p className="sm-found">{N.anomalyCard}</p>}
                {outcome.recovered && (
                  <div className="sm-recov">
                    {outcome.recovered.imageUrl && <img src={outcome.recovered.imageUrl} alt="" width={40} height={40} decoding="async" />}
                    <div><span>{L.recoveredRow}</span><b>{outcome.recovered.name}</b></div>
                  </div>
                )}
                <div className="sm-crows">
                  {outcome.heat !== null && <div className="g-row"><span>{N.foundHeat}</span><b>{heatName(outcome.heat)}</b></div>}
                  {outcome.rpSpent !== null && <div className="g-row"><span>{N.rpChange}</span><b>{`-${outcome.rpSpent}`}</b></div>}
                  {outcome.rpAfter !== null && <div className="g-row"><span>{N.balanceRow}</span><b>{outcome.rpAfter} RP</b></div>}
                  {outcome.xpGained !== null && <div className="g-row"><span>{N.xpChange}</span><b>{`+${outcome.xpGained}`}</b></div>}
                  {outcome.level !== null && <div className="g-row"><span>{N.levelRow}</span><b>{outcome.level}</b></div>}
                </div>
                {item.type === 'cupon' && (
                  <button type="button" className="g-btn alt" onClick={() => { sfx.click(); setClaimOpen(true); }} onMouseEnter={() => sfx.hover()}>{N.claimCode}</button>
                )}
                <button ref={collectRef} type="button" className="g-btn" onClick={finishOverlay}>{item.type === 'cupon' ? N.collect : N.collectAuto}</button>
                {autoClose && <div className={`sm-hold${paused ? ' paused' : ''}`} aria-hidden="true" />}
              </div>
            )}
          </div>
        </div>
      )}

      {claimOpen && item && (
        <RedeemCodeModal collectibleId={item.id} itemName={item.name} onClose={() => setClaimOpen(false)} />
      )}
    </div>
  );
}
