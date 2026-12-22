import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { KeyboardEvent, RefObject } from 'react';
import { sfx } from '../lib/sfx';
import { supabase } from '../lib/supabase';
import { dayIndex } from '../map/aikaLook';
import { A, ASK_LINES, DONE_LINES, fill } from '../map/aikaNames';
import { RARITY_LABELS, sectorName } from '../map/names';
import { RARITY_COLOR } from '../lib/rarity';
import type { InventoryItem } from '../types';
import { ScavengerAika } from './ScavengerAika';

// The daily request, asked by Aika on the MAP tab. The server decides the item, the reward and whether
// it is done: wasteland_get_daily_request() / wasteland_hand_over_daily_request().

interface AikaRequestProps {
  /** The map day; null until the map is in (or if it failed). A change means the Shift happened. */
  dayKey: string | null;
  nextShiftAt: number | null;
  /** True while the MAP tab is shown. */
  active: boolean;
  /** Kick and Discord both linked. */
  linked: boolean;
  playerLoaded: boolean;
  inventory: InventoryItem[];
  /** After a hand-over or anything uncertain: App re-reads the player row and the inventory. */
  onRefresh: () => void;
  onOpenAccount: () => void;
  /** The request card, so the phone strip can scroll to it. */
  cardRef: RefObject<HTMLElement>;
  /** Reports the open request (null when there is none to show). Must be stable. */
  onNeed: (need: AikaNeed | null) => void;
}

export interface AikaNeed {
  name: string;
  fp: number;
}

interface RpcReply {
  success?: boolean;
  error?: string;
  [key: string]: unknown;
}
interface DailyReq {
  item: { id: string; name: string; description?: string; image_url?: string; rarity: string };
  rewardFp: number;
  doneToday: boolean;
  /** Name of the sector the item belongs to, if the server says. */
  homeName: string | null;
}
type ReqState = { s: 'loading' } | { s: 'none' } | { s: 'error' } | { s: 'ok'; req: DailyReq };

const num = (v: unknown): number | null => (typeof v === 'number' && Number.isFinite(v) ? v : null);
const fmt = (n: number) => n.toLocaleString('en-US');

export function AikaRequest({ dayKey, nextShiftAt, active, linked, playerLoaded, inventory, onRefresh, onOpenAccount, cardRef, onNeed }: AikaRequestProps) {
  const alive = useRef(true);
  useEffect(() => { alive.current = true; return () => { alive.current = false; }; }, []);

  const [reqState, setReqState] = useState<ReqState>({ s: 'loading' });
  const reqSeq = useRef(0);
  const [busy, setBusy] = useState(false);
  const busyRef = useRef(false);
  const [confirm, setConfirm] = useState(false);
  const [msg, setMsg] = useState<{ text: string; bad: boolean } | null>(null);

  const fetchRequest = useCallback(async () => {
    const seq = ++reqSeq.current;
    try {
      const { data, error } = await supabase.rpc('wasteland_get_daily_request');
      if (!alive.current || seq !== reqSeq.current) return;
      const r = data as (RpcReply & { item?: DailyReq['item']; reward_fp?: unknown; done_today?: unknown; home_sector?: unknown }) | null;
      if (error || !r) { setReqState({ s: 'error' }); return; }
      if (r.success !== true) { setReqState(r.error === 'no_request_today' ? { s: 'none' } : { s: 'error' }); return; }
      const reward = num(r.reward_fp);
      if (!r.item || typeof r.item.id !== 'string' || typeof r.item.name !== 'string' || reward === null) { setReqState({ s: 'error' }); return; }
      setReqState({ s: 'ok', req: { item: r.item, rewardFp: reward, doneToday: r.done_today === true, homeName: sectorName(r.home_sector) } });
    } catch {
      if (alive.current && seq === reqSeq.current) setReqState({ s: 'error' });
    }
  }, []);

  // on the MAP tab, and again after the Shift (the old item stays on screen while this runs)
  useEffect(() => {
    if (active) void fetchRequest();
  }, [active, dayKey, fetchRequest]);

  // a new day: yesterday's confirm and message no longer apply
  const prevDay = useRef(dayKey);
  useEffect(() => {
    if (prevDay.current !== null && prevDay.current !== dayKey) { setConfirm(false); setMsg(null); }
    prevDay.current = dayKey;
  }, [dayKey]);

  const req = reqState.s === 'ok' ? reqState.req : null;
  // a confirm only ever counts for the item it was opened for
  const reqId = req?.item.id;
  useEffect(() => { setConfirm(false); }, [reqId]);

  const ownedQty = useMemo(() => {
    if (!req) return 0;
    const row = inventory.find(i => i.collectible.id === req.item.id);
    return row ? row.quantity : 0;
  }, [inventory, req]);

  const [now, setNow] = useState(() => Date.now());
  const done = req?.doneToday === true;

  const needName = req && !done ? req.item.name : null;
  const needFp = req?.rewardFp ?? 0;
  useEffect(() => {
    onNeed(needName === null ? null : { name: needName, fp: needFp });
  }, [needName, needFp, onNeed]);

  // countdown display tick (only while the request is done and a reset time is known)
  useEffect(() => {
    if (!done || !active || nextShiftAt === null) return;
    setNow(Date.now());
    const id = window.setInterval(() => setNow(Date.now()), 30000);
    return () => window.clearInterval(id);
  }, [done, active, nextShiftAt]);

  const leftMs = nextShiftAt !== null ? nextShiftAt - now : 0;
  const doneText = nextShiftAt === null || leftMs <= 0
    ? A.donePlain
    : leftMs < 60000
      ? A.doneSoon
      : fill(A.done, { h: Math.floor(leftMs / 3600000), m: Math.floor((leftMs % 3600000) / 60000) });

  // ---------- confirm step ----------
  const handBtnRef = useRef<HTMLButtonElement>(null);
  const cancelRef = useRef<HTMLButtonElement>(null);

  useEffect(() => {
    if (confirm) cancelRef.current?.focus();
  }, [confirm]);

  const closeConfirm = () => {
    setConfirm(false);
    window.setTimeout(() => handBtnRef.current?.focus(), 0);
  };

  const onConfirmKey = (e: KeyboardEvent<HTMLDivElement>) => {
    if (e.key === 'Escape') { e.stopPropagation(); closeConfirm(); }
  };

  // ---------- hand over ----------
  const uncertain = () => {
    setMsg({ text: A.errGeneric, bad: true });
    onRefresh();
    void fetchRequest();
  };

  const doHandOver = async () => {
    if (busyRef.current || !req) return;
    busyRef.current = true;
    setBusy(true);
    setConfirm(false);
    setMsg(null);
    const itemName = req.item.name;
    try {
      const { data, error } = await supabase.rpc('wasteland_hand_over_daily_request', { p_item_id: req.item.id });
      if (!alive.current) return;
      const r = data as RpcReply | null;
      if (error || !r) { sfx.error(); uncertain(); return; }
      if (r.success === true) {
        sfx.success();
        setMsg({ text: fill(A.handedOver, { item: itemName, fp: fmt(num(r.fp) ?? req.rewardFp) }), bad: false });
        setReqState(s => (s.s === 'ok' ? { s: 'ok', req: { ...s.req, doneToday: true } } : s));
        onRefresh();
        void fetchRequest();
        return;
      }
      sfx.error();
      switch (r.error) {
        case 'already_done':
          setMsg({ text: A.errAlready, bad: true });
          void fetchRequest();
          break;
        case 'not_owned':
          setMsg({ text: A.errNotOwned, bad: true });
          onRefresh();
          break;
        case 'link_required':
          setMsg({ text: A.errLink, bad: true });
          onRefresh();
          break;
        case 'no_request_today':
          setMsg({ text: A.none, bad: true });
          void fetchRequest();
          break;
        case 'request_changed':
          setMsg({ text: A.errChanged, bad: true });
          void fetchRequest();
          break;
        default:
          uncertain();
      }
    } catch {
      if (alive.current) { sfx.error(); uncertain(); }
    } finally {
      busyRef.current = false;
      if (alive.current) setBusy(false);
    }
  };

  const onHandClick = () => {
    if (busyRef.current || !req || done || ownedQty < 1) return;
    sfx.click();
    setMsg(null);
    setConfirm(true);
  };

  // ---------- render ----------
  const lines = done ? DONE_LINES : ASK_LINES;
  const line = reqState.s === 'loading' ? A.loading
    : reqState.s === 'none' ? A.none
    : reqState.s === 'error' ? A.error
    : lines[dayIndex(dayKey, lines.length)];
  const color = req ? RARITY_COLOR[req.item.rarity] ?? RARITY_COLOR.common : RARITY_COLOR.common;

  const renderAction = (r: DailyReq) => {
    if (!playerLoaded) return null;
    if (!linked) {
      return (
        <>
          <p className="sm-reqnote">{A.linkText}</p>
          <button type="button" className="g-btn full" onClick={() => { sfx.click(); onOpenAccount(); }} onMouseEnter={() => sfx.hover()}>
            {A.openAccount}
          </button>
        </>
      );
    }
    if (done) return <p className="sm-reqdone">{doneText}</p>;
    if (confirm) {
      return (
        <div className="g-exConfirm" role="group" aria-label={A.confirmGroup} onKeyDown={onConfirmKey}>
          <p>{fill(A.confirmText, { item: r.item.name })}</p>
          <div className="g-exBtns">
            <button type="button" className="g-btn" onClick={() => void doHandOver()}>{A.confirmYes}</button>
            <button type="button" className="g-btn alt" ref={cancelRef} onClick={() => { sfx.click(); closeConfirm(); }}>{A.confirmCancel}</button>
          </div>
        </div>
      );
    }
    return (
      <button
        type="button"
        ref={handBtnRef}
        className="g-btn full"
        onClick={onHandClick}
        onMouseEnter={() => sfx.hover()}
        disabled={busy || ownedQty < 1}
        aria-busy={busy}
      >
        {busy ? A.handingOver : A.handOver}
      </button>
    );
  };

  return (
    <div className="sm-aika">
      <ScavengerAika dayKey={dayKey} />
      <section ref={cardRef} className="g-panel sm-req" aria-label={A.cardAria} tabIndex={-1}>
        <i className="sm-tail" aria-hidden="true" />
        <h2>{A.heading}</h2>
        <p className="sm-say">
          &ldquo;{line}&rdquo;
          {reqState.s === 'error' && (
            <>
              {' '}
              <button type="button" className="g-exLink" onClick={() => { setReqState({ s: 'loading' }); void fetchRequest(); }}>{A.retry}</button>
            </>
          )}
        </p>
        {req && (
          <>
            <div className="sm-reqitem" style={{ borderColor: color }}>
              <div className="sm-reqimg">
                {req.item.image_url && <img src={req.item.image_url} alt="" width={56} height={56} loading="lazy" decoding="async" />}
              </div>
              <div className="sm-reqinfo">
                <b>{req.item.name}</b>
                <span className="sm-reqrar" style={{ color }}>
                  {(RARITY_LABELS as Record<string, string>)[req.item.rarity] ?? req.item.rarity}
                </span>
                <span>{A.reward}: <strong>{fill(A.rewardFp, { fp: fmt(req.rewardFp) })}</strong></span>
                {playerLoaded && (
                  <span className={`sm-reqown${ownedQty > 0 ? ' yes' : ''}`}>
                    {ownedQty > 0 ? fill(A.owned, { n: ownedQty }) : A.notInStash}
                  </span>
                )}
              </div>
            </div>
            {playerLoaded && !done && ownedQty === 0 && req.homeName && (
              <p className="sm-reqhint">{fill(A.hint, { name: req.homeName })}</p>
            )}
            {renderAction(req)}
          </>
        )}
        <div className={`sm-reqmsg${msg?.bad ? ' bad' : ''}`} role="status" aria-live="polite">{msg?.text ?? ''}</div>
      </section>
    </div>
  );
}
