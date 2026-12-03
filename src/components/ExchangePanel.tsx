import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import type { KeyboardEvent } from 'react';
import { sfx } from '../lib/sfx';
import { supabase } from '../lib/supabase';
import { startKickLink } from '../lib/kickLink';
import { RARITY_LABELS } from '../map/names';
import { X, TALLOW, fill } from '../exchange/names';
import type { TallowKind } from '../exchange/names';
import type { InventoryItem } from '../types';

interface ExchangePanelProps {
  kickId: string | null;
  kickUsername: string | null;
  discordId: string | null;
  rebelPoints: number;
  /** False until the player row has loaded once (RP then shows a placeholder and trading waits). */
  playerLoaded: boolean;
  inventory: InventoryItem[];
  active: boolean;
  /** Server confirmed a trade: App applies the new RP balance. */
  onRpChange: (newRp: number) => void;
  /** Anything uncertain, or a hand-over: App re-reads the player row and the inventory. */
  onRefresh: () => void;
  onOpenAccount: () => void;
}

const PORTRAIT_URL = `${import.meta.env.BASE_URL || '/'}art/trader.webp`;
const MAX_FP_PER_CALL = 10000;
const CONFIRM_FROM_FP = 10;
const TYPE_MS = 16;
const RARITY_COLOR: Record<string, string> = { common: '#8A8378', uncommon: '#D97A34', rare: '#3FB8AF', legendary: '#E8B23D' };

interface RpcReply {
  success?: boolean;
  error?: string;
  [key: string]: unknown;
}
interface DailyReq {
  item: { id: string; name: string; description?: string; image_url?: string; rarity: string };
  rewardFp: number;
  doneToday: boolean;
}
type ReqState = { s: 'loading' } | { s: 'none' } | { s: 'error' } | { s: 'ok'; req: DailyReq };

const num = (v: unknown): number | null => (typeof v === 'number' && Number.isFinite(v) ? v : null);
const fmt = (n: number) => n.toLocaleString('en-US');

function reducedMotion(): boolean {
  return typeof window !== 'undefined' && typeof window.matchMedia === 'function' && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
}

export function ExchangePanel({
  kickId, kickUsername, discordId, rebelPoints, playerLoaded, inventory, active, onRpChange, onRefresh, onOpenAccount,
}: ExchangePanelProps) {
  const hasKick = Boolean(kickId);
  const hasDiscord = Boolean(discordId);
  const unlocked = hasKick && hasDiscord;
  const mode = unlocked ? 'open' : hasKick ? 'discord' : 'kick';

  const [imgOk, setImgOk] = useState(false);
  const [linking, setLinking] = useState(false);
  const [linkError, setLinkError] = useState<string | null>(null);

  // ---------- Tallow's dialogue (typing effect) ----------
  const [text, setText] = useState('');
  const [shown, setShown] = useState(0);
  const lastIdx = useRef<Record<string, number>>({});
  const typing = shown < text.length;

  const say = useCallback((kind: TallowKind) => {
    const list = TALLOW[kind];
    let i = Math.floor(Math.random() * list.length);
    if (list.length > 1 && i === lastIdx.current[kind]) i = (i + 1) % list.length;
    lastIdx.current[kind] = i;
    setText(list[i]);
    setShown(0);
  }, []);

  useEffect(() => {
    if (!text) return;
    if (reducedMotion()) { setShown(text.length); return; }
    const id = window.setInterval(() => {
      setShown(n => {
        if (n >= text.length) { window.clearInterval(id); return n; }
        return n + 1;
      });
    }, TYPE_MS);
    return () => window.clearInterval(id);
  }, [text]);

  const skip = () => { if (typing) setShown(text.length); };
  const onSayKey = (e: KeyboardEvent<HTMLDivElement>) => {
    if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); skip(); }
  };

  useEffect(() => {
    say(mode === 'open' ? 'greeting' : mode === 'discord' ? 'lockedDiscord' : 'locked');
  }, [mode, say]);

  // ---------- link kick ----------
  const handleLink = async () => {
    if (linking) return;
    sfx.click();
    setLinkError(null);
    setLinking(true);
    try {
      await startKickLink('exchange');
    } catch {
      setLinking(false);
      setLinkError(X.kickStartFailed);
    }
  };

  // ---------- data ----------
  const alive = useRef(true);
  useEffect(() => { alive.current = true; return () => { alive.current = false; }; }, []);

  const [pendingFp, setPendingFp] = useState<number | null>(null);
  const [pendingErr, setPendingErr] = useState(false);
  const [reqState, setReqState] = useState<ReqState>({ s: 'loading' });
  const pendSeq = useRef(0);
  const reqSeq = useRef(0);

  const fetchPending = useCallback(async () => {
    const seq = ++pendSeq.current;
    try {
      const { data, error } = await supabase.rpc('wasteland_get_my_pending_fp');
      if (!alive.current || seq !== pendSeq.current) return;
      const r = data as RpcReply | null;
      const n = !error && r && r.success === true ? num(r.pending_fp) : null;
      if (n === null) { setPendingErr(true); return; }
      setPendingErr(false);
      setPendingFp(n);
    } catch {
      if (alive.current && seq === pendSeq.current) setPendingErr(true);
    }
  }, []);

  const fetchRequest = useCallback(async () => {
    const seq = ++reqSeq.current;
    try {
      const { data, error } = await supabase.rpc('wasteland_get_daily_request');
      if (!alive.current || seq !== reqSeq.current) return;
      const r = data as (RpcReply & { item?: DailyReq['item']; reward_fp?: unknown; done_today?: unknown }) | null;
      if (error || !r) { setReqState({ s: 'error' }); return; }
      if (r.success !== true) { setReqState(r.error === 'no_request_today' ? { s: 'none' } : { s: 'error' }); return; }
      const reward = num(r.reward_fp);
      if (!r.item || typeof r.item.id !== 'string' || typeof r.item.name !== 'string' || reward === null) { setReqState({ s: 'error' }); return; }
      setReqState({ s: 'ok', req: { item: r.item, rewardFp: reward, doneToday: r.done_today === true } });
    } catch {
      if (alive.current && seq === reqSeq.current) setReqState({ s: 'error' });
    }
  }, []);

  // exchange settings from the server (rate, per-trade max, optional daily cap, next reset)
  // null until the server has told us the price: trading stays disabled until then
  const [rate, setRate] = useState<number | null>(null);
  const [infoErr, setInfoErr] = useState(false);
  const [maxPerTrade, setMaxPerTrade] = useState(MAX_FP_PER_CALL);
  const [dailyCap, setDailyCap] = useState<number | null>(null);
  const [resetAt, setResetAt] = useState<number | null>(null); // epoch ms of the next daily reset (The Shift); null = unknown

  const fetchInfo = useCallback(async () => {
    setInfoErr(false);
    try {
      const { data, error } = await supabase.rpc('wasteland_get_exchange_info');
      if (!alive.current) return;
      const r = data as RpcReply | null;
      if (error || !r || r.success !== true) { setInfoErr(true); return; }
      const rpf = num(r.rp_per_fp);
      if (rpf === null || rpf < 1 || !Number.isInteger(rpf)) { setInfoErr(true); return; }
      setRate(rpf);
      const mx = num(r.max_fp_per_trade);
      if (mx !== null && mx >= 1) setMaxPerTrade(Math.min(MAX_FP_PER_CALL, Math.floor(mx)));
      const cap = num(r.daily_cap_fp);
      setDailyCap(cap !== null && cap > 0 ? cap : null);
      const t = typeof r.next_reset_at === 'string' ? Date.parse(r.next_reset_at) : NaN;
      setResetAt(Number.isFinite(t) ? t : null);
    } catch {
      if (alive.current) setInfoErr(true);
    }
  }, []);

  useEffect(() => {
    if (!unlocked || !active) return;
    void fetchInfo();
    void fetchPending();
    void fetchRequest();
  }, [unlocked, active, fetchInfo, fetchPending, fetchRequest]);

  // ---------- exchange ----------
  const [qtyText, setQtyText] = useState('1');
  const [busy, setBusy] = useState<null | 'trade' | 'hand'>(null);
  const busyRef = useRef(false);
  const [confirm, setConfirm] = useState<null | 'trade' | 'hand'>(null);
  const [msg, setMsg] = useState<{ text: string; bad: boolean } | null>(null);

  const maxFp = rate === null ? 1 : Math.max(1, Math.min(maxPerTrade, Math.floor(rebelPoints / rate)));
  const parsed = parseInt(qtyText.replace(/\D/g, ''), 10);
  const qty = Math.min(maxFp, Math.max(1, Number.isFinite(parsed) ? parsed : 1));
  const qtyValid = qtyText !== '';
  const cost = rate === null ? 0 : qty * rate;
  const canAfford = playerLoaded && rate !== null && qtyValid && rebelPoints >= cost;
  const costText = rate === null ? '—' : `${fmt(cost)} RP`;

  // the box must never show a different number than the one that would be traded
  useEffect(() => {
    if (qtyText !== '' && String(qty) !== qtyText) setQtyText(String(qty));
  }, [qty, qtyText]);

  const tradeBtnRef = useRef<HTMLButtonElement>(null);
  const handBtnRef = useRef<HTMLButtonElement>(null);
  const tradeCancelRef = useRef<HTMLButtonElement>(null);
  const handCancelRef = useRef<HTMLButtonElement>(null);

  useEffect(() => {
    if (confirm === 'trade') tradeCancelRef.current?.focus();
    if (confirm === 'hand') handCancelRef.current?.focus();
  }, [confirm]);

  const onConfirmKey = (which: 'trade' | 'hand') => (e: KeyboardEvent<HTMLDivElement>) => {
    if (e.key === 'Escape') { e.stopPropagation(); closeConfirm(which); }
  };

  const closeConfirm = (which: 'trade' | 'hand') => {
    setConfirm(null);
    window.setTimeout(() => (which === 'trade' ? tradeBtnRef : handBtnRef).current?.focus(), 0);
  };

  const uncertain = (kind: TallowKind = 'trouble') => {
    setMsg({ text: X.errGeneric, bad: true });
    say(kind);
    onRefresh();
    void fetchPending();
    void fetchRequest();
  };

  const doTrade = async () => {
    if (busyRef.current || rate === null) return;
    busyRef.current = true;
    setBusy('trade');
    setConfirm(null);
    setMsg(null);
    const fp = qty;
    try {
      const { data, error } = await supabase.rpc('wasteland_exchange_rp_for_fp', { p_fp: fp, p_expected_rp_per_fp: rate });
      if (!alive.current) return;
      const r = data as RpcReply | null;
      if (error || !r) { sfx.error(); uncertain(); return; }
      if (r.success === true) {
        const spent = num(r.rp_spent);
        const got = num(r.fp);
        const newRp = num(r.new_rebel_points);
        if (newRp !== null) onRpChange(newRp); else onRefresh();
        sfx.success();
        setMsg({ text: fill(X.traded, { rp: fmt(spent ?? cost), fp: fmt(got ?? fp) }), bad: false });
        say('afterTrade');
        void fetchPending();
        return;
      }
      sfx.error();
      switch (r.error) {
        case 'insufficient_rp':
          setMsg({ text: X.exNotEnough, bad: true });
          say('notEnoughRp');
          onRefresh();
          break;
        case 'rate_changed': {
          // show the new price and let the player decide; never retry automatically
          const nr = num(r.rp_per_fp);
          if (nr !== null && nr >= 1 && Number.isInteger(nr)) setRate(nr); else void fetchInfo();
          setMsg({ text: X.exRateChanged, bad: true });
          say('rateChanged');
          break;
        }
        case 'link_required':
          setMsg({ text: X.errLink, bad: true });
          say('linkLost');
          onRefresh();
          break;
        case 'daily_cap_reached':
          setMsg({ text: X.errCap, bad: true });
          say('cap');
          break;
        case 'invalid_amount':
        case 'not_authenticated':
        case 'player_not_found':
        default:
          uncertain();
      }
    } catch {
      if (alive.current) { sfx.error(); uncertain(); }
    } finally {
      busyRef.current = false;
      if (alive.current) setBusy(null);
    }
  };

  const onTradeClick = () => {
    if (busyRef.current || !canAfford) return;
    sfx.click();
    // the confirm text below shows exactly what will be sent
    if (qty >= CONFIRM_FROM_FP) setConfirm('trade');
    else void doTrade();
  };

  // ---------- daily request ----------
  const req = reqState.s === 'ok' ? reqState.req : null;
  const ownedQty = useMemo(() => {
    if (!req) return 0;
    const row = inventory.find(i => i.collectible.id === req.item.id);
    return row ? row.quantity : 0;
  }, [inventory, req]);

  const [now, setNow] = useState(() => Date.now());
  const done = req?.doneToday === true;

  // At the server's next reset (The Shift), always re-read the request, the settings and pending FP (done or not).
  // Only scheduled while the reset is still in the future, so a stale value cannot loop.
  useEffect(() => {
    if (!unlocked || !active || resetAt === null) return;
    const delay = resetAt - Date.now();
    if (delay <= 0) return;
    const id = window.setTimeout(() => {
      void fetchInfo(); void fetchRequest(); void fetchPending();
    }, Math.min(delay + 1000, 2147483000));
    return () => window.clearTimeout(id);
  }, [unlocked, active, resetAt, fetchInfo, fetchRequest, fetchPending]);

  // countdown display tick (only while the request is done and a reset time is known)
  useEffect(() => {
    if (!done || !active || resetAt === null) return;
    setNow(Date.now());
    const id = window.setInterval(() => setNow(Date.now()), 30000);
    return () => window.clearInterval(id);
  }, [done, active, resetAt]);

  const leftMs = resetAt !== null ? resetAt - now : 0;
  const doneText = resetAt === null || leftMs <= 0
    ? X.reqDonePlain
    : leftMs < 60000
      ? X.reqDoneSoon
      : fill(X.reqDone, { h: Math.floor(leftMs / 3600000), m: Math.floor((leftMs % 3600000) / 60000) });

  const doHandOver = async () => {
    if (busyRef.current || !req) return;
    busyRef.current = true;
    setBusy('hand');
    setConfirm(null);
    setMsg(null);
    const itemName = req.item.name;
    try {
      const { data, error } = await supabase.rpc('wasteland_hand_over_daily_request', { p_item_id: req.item.id });
      if (!alive.current) return;
      const r = data as RpcReply | null;
      if (error || !r) { sfx.error(); uncertain(); return; }
      if (r.success === true) {
        sfx.success();
        setMsg({ text: fill(X.handedOver, { item: itemName, fp: fmt(num(r.fp) ?? req.rewardFp) }), bad: false });
        say('afterHandOver');
        setReqState(s => (s.s === 'ok' ? { s: 'ok', req: { ...s.req, doneToday: true } } : s));
        onRefresh();
        void fetchPending();
        void fetchRequest();
        return;
      }
      sfx.error();
      switch (r.error) {
        case 'already_done':
          setMsg({ text: X.reqAlready, bad: true });
          say('alreadyDone');
          void fetchRequest();
          break;
        case 'not_owned':
          setMsg({ text: X.reqNotOwned, bad: true });
          say('notOwned');
          onRefresh();
          break;
        case 'link_required':
          setMsg({ text: X.errLink, bad: true });
          say('linkLost');
          onRefresh();
          break;
        case 'no_request_today':
          setMsg({ text: X.reqNone, bad: true });
          void fetchRequest();
          break;
        case 'request_changed':
          setMsg({ text: X.reqChanged, bad: true });
          say('requestChanged');
          void fetchRequest();
          break;
        default:
          uncertain();
      }
    } catch {
      if (alive.current) { sfx.error(); uncertain(); }
    } finally {
      busyRef.current = false;
      if (alive.current) setBusy(null);
    }
  };

  const onHandClick = () => {
    if (busyRef.current || !req || done || ownedQty < 1) return;
    sfx.click();
    setConfirm('hand');
  };

  const bumpQty = (d: number) => {
    sfx.click();
    setQtyText(String(Math.min(maxFp, Math.max(1, qty + d))));
  };

  // ---------- render ----------
  const kickChip = (
    <span className="g-kchip">{X.kickChip}{kickUsername ? `: @${kickUsername}` : ''}</span>
  );

  return (
    <div className="g-exStage">
      <section className="g-panel g-exPort" aria-label={X.portraitAria}>
        <div className={`g-exFrame${unlocked ? '' : ' locked'}`}>
          <img
            className={imgOk ? '' : 'g-off'}
            src={PORTRAIT_URL}
            alt={X.portraitAlt}
            decoding="async"
            onLoad={() => setImgOk(true)}
            onError={() => setImgOk(false)}
          />
          {!imgOk && (
            <div className="g-exPh" aria-hidden="true">
              <svg viewBox="0 0 300 400" preserveAspectRatio="xMidYMid slice">
                <path d="M30 400C34 330 80 300 150 290C220 300 266 330 270 400Z" fill="#0b0908" />
                <path d="M118 270C118 290 130 296 150 296C170 296 182 290 182 270L180 240L120 240Z" fill="#0b0908" />
                <ellipse cx="150" cy="190" rx="46" ry="58" fill="#0b0908" />
                <path d="M82 148C100 138 200 138 218 148L230 156C200 150 100 150 70 156Z" fill="#0b0908" />
                <path d="M104 150C104 100 126 84 150 84C174 84 196 100 196 150Z" fill="#0b0908" />
              </svg>
              <span>{X.portraitPending}</span>
            </div>
          )}
          {!unlocked && <div className="g-exGrate" aria-hidden="true" />}
        </div>
        <div className="g-exName">
          <b>{X.traderName}</b>
          <small>{X.traderTag}</small>
        </div>
      </section>

      <div className="g-exRight">
        <section className="g-panel" aria-label={X.dialogueAria}>
          <div className="g-phead">
            <span>{X.postHeading}</span>
            {hasKick && kickChip}
          </div>
          <div
            className={`g-exSay${typing ? ' typing' : ''}`}
            onClick={skip}
            onKeyDown={onSayKey}
            tabIndex={0}
            role={typing ? 'button' : 'group'}
            aria-label={typing ? X.skipAria : X.traderName}
          >
            <span className="g-who" aria-hidden="true">{X.traderName}</span>
            <span className="g-txt" aria-hidden="true">
              {text.slice(0, shown)}
              {typing && <span className="g-exCaret" />}
            </span>
            {typing && <span className="g-exSkip" aria-hidden="true">{X.skipHint}</span>}
          </div>
          <span className="sr" role="status" aria-live="polite">{X.traderName}: {text}</span>
        </section>

        {mode === 'kick' && (
          <section className="g-panel g-exLock" aria-label={X.lockKickAria}>
            <div className="g-phead">
              <span>{X.lockKickHead}</span>
              <small>{X.lockKickSub}</small>
            </div>
            <div className="g-sbody">
              <h3>{X.lockKickTitleA}<b>{X.lockKickTitleB}</b>{X.lockKickTitleC}</h3>
              <p>{X.lockKickP1}</p>
              <p className="dim">{X.lockKickP2}</p>
              {!hasDiscord && <p className="dim">{X.lockKickNeedsDiscord}</p>}
              <div className="g-tease" aria-hidden="true">
                <b>{X.teaseTitle}</b>
                <i>{X.teaseText}</i>
              </div>
              <button
                type="button"
                className="g-btn kick"
                onClick={handleLink}
                onMouseEnter={() => sfx.hover()}
                disabled={linking}
                aria-busy={linking}
              >
                {linking ? X.redirecting : X.linkKick}
              </button>
              <div className="g-kickSt" role="status" aria-live="polite">
                {linkError ? <span className="g-kickErr">{linkError}</span> : linking ? X.openingKick : ''}
              </div>
            </div>
          </section>
        )}

        {mode === 'discord' && (
          <section className="g-panel g-exLock" aria-label={X.lockDiscordAria}>
            <div className="g-phead">
              <span>{X.lockDiscordHead}</span>
              <small>{X.lockDiscordSub}</small>
            </div>
            <div className="g-sbody">
              <h3>{X.lockDiscordTitleA}<b>{X.lockDiscordTitleB}</b>{X.lockDiscordTitleC}</h3>
              <p>{X.lockDiscordP1}</p>
              <p className="dim">{X.lockDiscordP2}</p>
              <div className="g-tease" aria-hidden="true">
                <b>{X.teaseTitle}</b>
                <i>{X.teaseText}</i>
              </div>
              <button type="button" className="g-btn" onClick={() => { sfx.click(); onOpenAccount(); }} onMouseEnter={() => sfx.hover()}>
                {X.openAccount}
              </button>
            </div>
          </section>
        )}

        {mode === 'open' && (
          <>
            <section className="g-panel g-exSec" aria-label={X.exAria}>
              <div className="g-phead">
                <span>{X.exHead}</span>
                <small>{rate === null ? '' : fill(X.exRate, { rp: fmt(rate) })}</small>
              </div>
              <div className="g-exBody">
                <p className="g-exFlav">{X.exFlav}</p>
                <div className="g-exStep" role="group" aria-label={X.exQtyAria}>
                  <button type="button" className="g-btn alt g-exPm" onClick={() => bumpQty(-1)} disabled={busy !== null || qty <= 1} aria-label={X.exMinus}>&minus;</button>
                  <label className="g-exQty">
                    <span className="sr">{X.exQtyInput}</span>
                    <input
                      type="text"
                      inputMode="numeric"
                      autoComplete="off"
                      value={qtyText}
                      disabled={busy !== null}
                      onChange={e => {
                        const digits = e.target.value.replace(/\D/g, '').slice(0, 6);
                        if (digits === '') { setQtyText(''); return; }
                        setQtyText(String(Math.min(maxFp, Math.max(1, parseInt(digits, 10)))));
                      }}
                      onBlur={() => setQtyText(String(qty))}
                    />
                    <em aria-hidden="true">{X.exFp}</em>
                  </label>
                  <button type="button" className="g-btn alt g-exPm" onClick={() => bumpQty(1)} disabled={busy !== null || qty >= maxFp} aria-label={X.exPlus}>+</button>
                </div>
                <dl className="g-exRows">
                  <div><dt>{X.exCost}</dt><dd className={canAfford ? '' : 'bad'}>{costText}</dd></div>
                  <div><dt>{X.exBal}</dt><dd>{playerLoaded ? `${fmt(rebelPoints)} RP` : '—'}</dd></div>
                  {dailyCap !== null && <div><dt>{X.exCap}</dt><dd>{fill(X.exCapFp, { fp: fmt(dailyCap) })}</dd></div>}
                </dl>

                {confirm === 'trade' ? (
                  <div className="g-exConfirm" role="group" aria-label={X.exConfirmGroup} onKeyDown={onConfirmKey('trade')}>
                    <p>{fill(X.exConfirmText, { rp: fmt(cost), fp: fmt(qty) })}</p>
                    <div className="g-exBtns">
                      <button type="button" className="g-btn" onClick={() => void doTrade()}>{X.confirmYes}</button>
                      <button type="button" className="g-btn alt" ref={tradeCancelRef} onClick={() => { sfx.click(); closeConfirm('trade'); }}>{X.confirmCancel}</button>
                    </div>
                  </div>
                ) : (
                  <button
                    type="button"
                    ref={tradeBtnRef}
                    className="g-btn full"
                    onClick={onTradeClick}
                    onMouseEnter={() => sfx.hover()}
                    disabled={busy !== null || !canAfford}
                    aria-busy={busy === 'trade'}
                  >
                    {busy === 'trade'
                      ? X.exBuying
                      : rate === null
                        ? X.exRateChecking
                        : !qtyValid || canAfford
                          ? fill(X.exBuy, { rp: fmt(cost), fp: fmt(qty) })
                          : fill(X.exBuyNeed, { rp: fmt(cost) })}
                  </button>
                )}
                {rate === null && infoErr && (
                  <p className="g-exPend">
                    {X.exRateFailed}{' '}
                    <button type="button" className="g-exLink" onClick={() => void fetchInfo()}>{X.exRateRetry}</button>
                  </p>
                )}

                <p className="g-exPend">
                  {pendingErr && pendingFp === null ? (
                    <>
                      {X.pendingUnknown}{' '}
                      <button type="button" className="g-exLink" onClick={() => void fetchPending()}>{X.pendingRetry}</button>
                    </>
                  ) : pendingFp !== null && pendingFp > 0 ? (
                    fill(X.pendingSome, { fp: fmt(pendingFp) })
                  ) : (
                    X.pendingNone
                  )}
                </p>
                <div className={`g-exMsg${msg?.bad ? ' bad' : ''}`} role="status" aria-live="polite">{msg?.text ?? ''}</div>
              </div>
            </section>

            <section className="g-panel g-exSec" aria-label={X.reqAria}>
              <div className="g-phead">
                <span>{X.reqHead}</span>
                <small>{X.reqSub}</small>
              </div>
              <div className="g-exBody">
                {reqState.s === 'loading' && <p className="g-exFlav">{X.reqLoading}</p>}
                {reqState.s === 'none' && <p className="g-exFlav">{X.reqNone}</p>}
                {reqState.s === 'error' && (
                  <p className="g-exFlav">
                    {X.reqError}{' '}
                    <button type="button" className="g-exLink" onClick={() => { setReqState({ s: 'loading' }); void fetchRequest(); }}>{X.reqRetry}</button>
                  </p>
                )}
                {req && (
                  <>
                    <div className="g-exReq" style={{ borderColor: RARITY_COLOR[req.item.rarity] ?? RARITY_COLOR.common }}>
                      <div className="g-exImg">
                        {req.item.image_url && <img src={req.item.image_url} alt="" loading="lazy" decoding="async" />}
                      </div>
                      <div className="g-exInfo">
                        <b>{req.item.name}</b>
                        <span className="g-exRar" style={{ color: RARITY_COLOR[req.item.rarity] ?? RARITY_COLOR.common }}>
                          {(RARITY_LABELS as Record<string, string>)[req.item.rarity] ?? req.item.rarity}
                        </span>
                        <span className="g-exReward">{X.reqReward}: <strong>{fill(X.reqRewardFp, { fp: fmt(req.rewardFp) })}</strong></span>
                        <span className={`g-exOwn${ownedQty > 0 ? ' yes' : ''}`}>
                          {ownedQty > 0 ? `${X.reqOwned} ${fill(X.reqOwnedN, { n: ownedQty })}` : X.reqNotOwned}
                        </span>
                      </div>
                    </div>

                    {done ? (
                      <p className="g-exDone">{doneText}</p>
                    ) : confirm === 'hand' ? (
                      <div className="g-exConfirm" role="group" aria-label={X.handOverConfirmGroup} onKeyDown={onConfirmKey('hand')}>
                        <p>{fill(X.handOverConfirmText, { item: req.item.name })}</p>
                        <div className="g-exBtns">
                          <button type="button" className="g-btn" onClick={() => void doHandOver()}>{X.handOverYes}</button>
                          <button type="button" className="g-btn alt" ref={handCancelRef} onClick={() => { sfx.click(); closeConfirm('hand'); }}>{X.confirmCancel}</button>
                        </div>
                      </div>
                    ) : (
                      <button
                        type="button"
                        ref={handBtnRef}
                        className="g-btn full"
                        onClick={onHandClick}
                        onMouseEnter={() => sfx.hover()}
                        disabled={busy !== null || ownedQty < 1}
                        aria-busy={busy === 'hand'}
                      >
                        {busy === 'hand' ? X.handingOver : X.handOver}
                      </button>
                    )}
                  </>
                )}
              </div>
            </section>
          </>
        )}
      </div>
    </div>
  );
}
