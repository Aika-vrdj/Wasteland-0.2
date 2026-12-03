import { useEffect, useRef, useState } from 'react';
import type { KeyboardEvent } from 'react';
import { supabase } from '../lib/supabase';
import { sfx } from '../lib/sfx';
import { cssVars } from '../lib/cssVars';
import { SECTOR_NAMES, fill } from '../map/names';
import { L } from '../launch/names';

const RARITY_COLOR: Record<string, string> = { common: '#8A8378', uncommon: '#D97A34', rare: '#3FB8AF', legendary: '#E8B23D' };
const FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]), select, textarea, [tabindex]:not([tabindex="-1"])';

interface TopItem { id: string; name: string; rarity: string; taken: number }
interface RaidReport { itemsTaken: number; distinct: number; sector: string | null; top: TopItem[] }
interface GiftItem { id: string; name: string; description?: string; rarity: string; image_url?: string }

interface LaunchEventsProps {
  playerId: string | null;
  /** True once the player row has loaded (the raid report and gift run after that). */
  loaded: boolean;
  /** "Back to the hunt": switch to the MAP tab. */
  onGoMap: () => void;
  /** The gift changed the inventory: re-read it. */
  onInventoryChange: () => void;
}

const num = (v: unknown): number | null => (typeof v === 'number' && Number.isFinite(v) ? v : null);

/** Returns the report only when the player was raided and has not seen it. Any error or odd shape: null (silently). */
async function fetchRaidReport(): Promise<RaidReport | null> {
  try {
    const { data, error } = await supabase.rpc('wasteland_get_raid_report');
    if (error || !data || typeof data !== 'object') return null;
    const r = data as Record<string, unknown>;
    if (r.success !== true || r.raided !== true || r.seen === true) return null;
    const taken = num(r.items_taken);
    if (taken === null || taken < 1) return null;
    const top: TopItem[] = Array.isArray(r.top)
      ? (r.top as unknown[]).flatMap(t => {
          const o = t as Record<string, unknown> | null;
          if (!o || typeof o.name !== 'string') return [];
          return [{ id: String(o.id ?? o.name), name: o.name, rarity: typeof o.rarity === 'string' ? o.rarity : 'common', taken: num(o.taken) ?? 0 }];
        })
      : [];
    return {
      itemsTaken: taken,
      distinct: num(r.distinct_items) ?? top.length,
      sector: typeof r.last_seen_sector === 'string' ? (SECTOR_NAMES[r.last_seen_sector] ?? null) : null,
      top,
    };
  } catch {
    return null;
  }
}

async function claimGift(): Promise<GiftItem | null> {
  try {
    const { data, error } = await supabase.rpc('wasteland_claim_event_item');
    if (error || !data || typeof data !== 'object') return null;
    const r = data as Record<string, unknown>;
    if (r.success !== true || r.claimed !== true) return null;
    const it = r.item as Record<string, unknown> | null;
    if (!it || typeof it.name !== 'string') return null;
    return {
      id: String(it.id ?? it.name),
      name: it.name,
      description: typeof it.description === 'string' ? it.description : undefined,
      rarity: typeof it.rarity === 'string' ? it.rarity : 'common',
      image_url: typeof it.image_url === 'string' ? it.image_url : undefined,
    };
  } catch {
    return null;
  }
}

function RaidDialog({ report, onClose }: { report: RaidReport; onClose: () => void }) {
  const panelRef = useRef<HTMLDivElement>(null);
  const closeRef = useRef<HTMLButtonElement>(null);

  useEffect(() => {
    const opener = document.activeElement as HTMLElement | null;
    closeRef.current?.focus();
    return () => { opener?.focus?.(); };
  }, []);

  useEffect(() => {
    const onDocKey = (e: globalThis.KeyboardEvent) => { if (e.key === 'Escape') onClose(); };
    document.addEventListener('keydown', onDocKey);
    return () => document.removeEventListener('keydown', onDocKey);
  }, [onClose]);

  const onKeyDown = (e: KeyboardEvent<HTMLDivElement>) => {
    if (e.key !== 'Tab') return;
    const nodes = panelRef.current?.querySelectorAll<HTMLElement>(FOCUSABLE);
    if (!nodes || nodes.length === 0) return;
    const first = nodes[0];
    const last = nodes[nodes.length - 1];
    if (e.shiftKey && document.activeElement === first) { e.preventDefault(); last.focus(); }
    else if (!e.shiftKey && document.activeElement === last) { e.preventDefault(); first.focus(); }
  };

  return (
    <div className="lr-ov" onKeyDown={onKeyDown}>
      <div ref={panelRef} className="lr-card" role="dialog" aria-modal="true" aria-labelledby="lr-title" aria-describedby="lr-intro">
        <div className="lr-kicker">{L.raidKicker}</div>
        <h2 id="lr-title" className="lr-title">{L.raidTitle}</h2>
        <p id="lr-intro" className="lr-p">{L.raidIntro}</p>
        <div className="lr-big">
          <b>{report.itemsTaken.toLocaleString('en-US')}</b>
          <span>{L.raidTaken}</span>
        </div>
        {report.top.length > 0 && (
          <>
            <h3 className="lr-h">{L.raidTop}</h3>
            <ul className="lr-list">
              {report.top.map(t => (
                <li key={t.id} style={cssVars({ '--rc': RARITY_COLOR[t.rarity] ?? RARITY_COLOR.common })}>
                  <span className="lr-dot" aria-hidden="true" />
                  <span>{fill(L.raidTopRow, { n: t.taken, name: t.name })}</span>
                  <i>{t.rarity}</i>
                </li>
              ))}
            </ul>
          </>
        )}
        {report.sector && <p className="lr-p">{fill(L.raidSeen, { sector: report.sector })}</p>}
        <p className="lr-p lr-hope">{L.raidHope}</p>
        <button ref={closeRef} type="button" className="g-btn full" onClick={onClose}>{L.raidClose}</button>
      </div>
    </div>
  );
}

function GiftCard({ item, onClose }: { item: GiftItem; onClose: () => void }) {
  const [imgOk, setImgOk] = useState(true);
  const color = RARITY_COLOR[item.rarity] ?? RARITY_COLOR.common;
  return (
    <div className="lr-gift" role="status" style={cssVars({ '--rc': color })}>
      {item.image_url && imgOk && (
        <img src={item.image_url} alt="" width={64} height={64} decoding="async" onError={() => setImgOk(false)} />
      )}
      <div className="lr-gtxt">
        <div className="lr-kicker">{L.giftKicker}</div>
        <b>{item.name}</b>
        <span className="lr-grar">{item.rarity}</span>
        <p>{L.giftText}</p>
      </div>
      <button type="button" className="g-btn alt" onClick={() => { sfx.click(); onClose(); }}>{L.giftClose}</button>
    </div>
  );
}

export function LaunchEvents({ playerId, loaded, onGoMap, onInventoryChange }: LaunchEventsProps) {
  const [report, setReport] = useState<RaidReport | null>(null);
  const [gift, setGift] = useState<GiftItem | null>(null);
  const startedFor = useRef<string | null>(null);
  const alive = useRef(true);
  const invRef = useRef(onInventoryChange);
  invRef.current = onInventoryChange;

  useEffect(() => { alive.current = true; return () => { alive.current = false; }; }, []);

  const runGift = async () => {
    const item = await claimGift();
    if (!alive.current || !item) return;
    invRef.current();
    sfx.success();
    setGift(item);
  };

  useEffect(() => {
    if (!playerId) {
      startedFor.current = null;
      setReport(null);
      setGift(null);
      return;
    }
    if (!loaded || startedFor.current === playerId) return;
    startedFor.current = playerId;
    const id = playerId;
    void (async () => {
      const r = await fetchRaidReport();
      if (!alive.current || startedFor.current !== id) return;
      if (r) setReport(r); // the gift follows once the report is closed
      else await runGift();
    })();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [playerId, loaded]);

  const closeReport = () => {
    setReport(null);
    sfx.click();
    onGoMap();
    supabase.rpc('wasteland_mark_raid_report_seen').then(() => undefined, () => undefined);
    void runGift();
  };

  return (
    <>
      {report && <RaidDialog report={report} onClose={closeReport} />}
      {gift && !report && <GiftCard item={gift} onClose={() => setGift(null)} />}
    </>
  );
}
