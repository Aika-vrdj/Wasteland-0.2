import { memo, useCallback, useDeferredValue, useEffect, useMemo, useRef, useState } from 'react';
import { InventoryItem } from '../types';
import { supabase } from '../lib/supabase';
import { sfx } from '../lib/sfx';
import { mergeInventory } from '../lib/inventory';
import { cssVars } from '../lib/cssVars';
import { RedeemCodeModal } from './RedeemCodeModal';
import { MissingCard } from './MissingCard';
import { RARITY_COLOR } from '../lib/rarity';
import { MISSING_STATUS, SELL_FAILED_MSG, SHOW_MISSING } from '../stash/names';

interface SellResult {
  success: boolean;
  error?: string;
  rp_gained?: number;
  new_rebel_points?: number;
  remaining_quantity?: number;
  units_sold?: number;
}

interface StashPanelProps {
  items: InventoryItem[];
  /** False until the inventory has been read once: nothing counts as missing before that. */
  itemsLoaded: boolean;
  onSellResult: (collectibleId: string, result: SellResult) => void;
  /** Called after wasteland_sell_all_extras succeeded; the app applies the RP and re-fetches the stash. */
  onSellExtrasResult: (newRebelPoints: number) => void;
  /** True while the STASH tab is shown (closes the mobile item sheet on tab change). */
  active: boolean;
}

const RARITIES = ['common', 'uncommon', 'rare', 'legendary'] as const;
type Rarity = typeof RARITIES[number];
const RARITY_RANK: Record<string, number> = { common: 0, uncommon: 1, rare: 2, legendary: 3 };
const GLOW: Record<string, number> = { common: 0, uncommon: 8, rare: 12, legendary: 20 };

const TYPES = ['food', 'gear', 'useless', 'cupon', 'limited'] as const;
type ItemType = typeof TYPES[number];
const TYPE_LABEL: Record<string, string> = { food: 'food', gear: 'gear', useless: 'useless', cupon: 'coupon', limited: 'limited' };

// Display-only (the real payout is looked up server-side by the RPCs).
const SELL_PRICE: Record<string, number> = { legendary: 100, rare: 50, uncommon: 10, common: 5 };

type SortKey = 'rarity' | 'newest' | 'qty' | 'name';

interface Stack {
  id: string;
  name: string;
  nameLc: string;
  description: string;
  imageUrl: string;
  rarity: string;
  type: string;
  qty: number;
  acquired: number;
  item: InventoryItem;
}

interface CatalogRow { id: string; rarity: string; type: string; is_active?: boolean | null }

const fmt = (n: number) => n.toLocaleString();

const MISSING_KEY = 'rw_show_missing';
function readShowMissing(): boolean {
  try { return window.localStorage.getItem(MISSING_KEY) === '1'; } catch { return false; }
}

const StackCard = memo(function StackCard({ s, selected, onSelect }: { s: Stack; selected: boolean; onSelect: (id: string) => void }) {
  const col = RARITY_COLOR[s.rarity] ?? RARITY_COLOR.common;
  return (
    <button
      type="button"
      className="g-icard"
      data-sid={s.id}
      aria-pressed={selected}
      aria-label={`${s.name}, ${s.rarity}, ${TYPE_LABEL[s.type] ?? s.type}, quantity ${s.qty}`}
      style={cssVars({ '--rc': col, '--gb': `${GLOW[s.rarity] ?? 0}px` })}
      onClick={() => onSelect(s.id)}
    >
      <span className="g-qty" aria-hidden="true">x{fmt(s.qty)}</span>
      <img src={s.imageUrl} alt="" width={64} height={64} loading="lazy" decoding="async" />
      <span className="g-nm">{s.name}</span>
      <span className="g-meta" aria-hidden="true">
        <i className="rt">{s.rarity}</i>
        <i>{TYPE_LABEL[s.type] ?? s.type}</i>
      </span>
    </button>
  );
});

export function StashPanel({ items, itemsLoaded, onSellResult, onSellExtrasResult, active }: StashPanelProps) {
  const [extrasConfirm, setExtrasConfirm] = useState(false);
  const [extrasBusy, setExtrasBusy] = useState(false);
  const [visR, setVisR] = useState<Set<string>>(() => new Set<string>(RARITIES));
  const [visT, setVisT] = useState<Set<string>>(() => new Set<string>(TYPES));
  const [query, setQuery] = useState('');
  const [sortBy, setSortBy] = useState<SortKey>('rarity');
  const [selId, setSelId] = useState<string | null>(null);
  const [sheetOpen, setSheetOpen] = useState(false);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [confirmAllId, setConfirmAllId] = useState<string | null>(null);
  const [msg, setMsg] = useState('');
  const [codeModalFor, setCodeModalFor] = useState<{ id: string; name: string } | null>(null);
  const [catalog, setCatalog] = useState<CatalogRow[] | null>(null);
  const [showMissing, setShowMissing] = useState(readShowMissing);
  /** id -> image url, never for coupons; fetched only once the toggle is on. */
  const [art, setArt] = useState<Record<string, string> | null>(null);

  const deferredQuery = useDeferredValue(query);
  const sheetCloseRef = useRef<HTMLButtonElement>(null);

  // Mobile bottom sheet: close it and give focus back to the selected card.
  const closeSheet = useCallback((returnFocus: boolean) => {
    setSheetOpen(false);
    if (!returnFocus || !selIdRef.current) return;
    const card = document.querySelector<HTMLElement>(`[data-sid="${CSS.escape(selIdRef.current)}"]`);
    card?.focus();
  }, []);
  const selIdRef = useRef<string | null>(null);
  selIdRef.current = selId;

  // Focus CLOSE when the sheet opens (no-op on desktop, where the button is hidden).
  useEffect(() => {
    if (sheetOpen) sheetCloseRef.current?.focus();
  }, [sheetOpen, selId]);

  // Escape closes the sheet (only matters at <=980px, where it is a modal-style sheet).
  useEffect(() => {
    if (!sheetOpen || codeModalFor) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key !== 'Escape') return;
      if (!window.matchMedia('(max-width: 980px)').matches) return;
      closeSheet(true);
    };
    document.addEventListener('keydown', onKey);
    return () => document.removeEventListener('keydown', onKey);
  }, [sheetOpen, codeModalFor, closeSheet]);

  // Leaving the STASH tab closes the sheet.
  useEffect(() => {
    if (!active) setSheetOpen(false);
  }, [active]);

  // One stack per distinct collectible. Duplicate DB rows are merged by summing quantity.
  const stacks = useMemo<Stack[]>(() => {
    return mergeInventory(items).map(it => ({
      id: it.collectible.id,
      name: it.collectible.name ?? '',
      nameLc: (it.collectible.name ?? '').toLowerCase(),
      description: it.collectible.description ?? '',
      imageUrl: it.collectible.image_url,
      rarity: it.collectible.rarity,
      type: it.collectible.type,
      qty: it.quantity,
      acquired: it.acquiredAt.getTime() || 0,
      item: it,
    }));
  }, [items]);

  const byId = useMemo(() => {
    const m = new Map<string, Stack>();
    for (const s of stacks) m.set(s.id, s);
    return m;
  }, [stacks]);

  const totalUnits = useMemo(() => stacks.reduce((n, s) => n + s.qty, 0), [stacks]);

  // Catalogue (for "owned / total"). Same data CollectionChecker used: collectibles id/rarity/type.
  useEffect(() => {
    let cancelled = false;
    (async () => {
      const first: any = await supabase.from('collectibles').select('id, rarity, type, is_active');
      // If the is_active column is not readable for some reason, retry without it.
      const res: any = first.error ? await supabase.from('collectibles').select('id, rarity, type') : first;
      if (cancelled) return;
      if (res.error) {
        console.error('Error fetching collectibles:', res.error.message);
        return;
      }
      setCatalog((res.data ?? []) as CatalogRow[]);
    })();
    return () => { cancelled = true; };
  }, []);

  // Progress: catalogue = currently obtainable (is_active) items, plus anything the player owns
  // (so event / limited-edition items they hold count toward both numbers).
  const progress = useMemo(() => {
    const own: Record<string, number> = { common: 0, uncommon: 0, rare: 0, legendary: 0 };
    for (const s of stacks) if (s.rarity in own) own[s.rarity] += 1;
    if (!catalog) return { owned: stacks.length, total: null as number | null, own, tot: null as Record<string, number> | null };
    const tot: Record<string, number> = { common: 0, uncommon: 0, rare: 0, legendary: 0 };
    const counted = new Set<string>();
    for (const c of catalog) {
      if (c.is_active === false || (c.is_active === null)) {
        // not active: only counts if the player owns it
        if (!byId.has(c.id)) continue;
      }
      counted.add(c.id);
      if (c.rarity in tot) tot[c.rarity] += 1;
    }
    for (const s of stacks) {
      if (!counted.has(s.id)) {
        counted.add(s.id);
        if (s.rarity in tot) tot[s.rarity] += 1;
      }
    }
    return { owned: stacks.length, total: counted.size, own, tot };
  }, [catalog, stacks, byId]);

  const visible = useMemo(() => {
    const q = deferredQuery.trim().toLowerCase();
    const list = stacks.filter(s =>
      (visR.has(s.rarity) || !(s.rarity in RARITY_RANK)) &&
      (visT.has(s.type) || !(TYPES as readonly string[]).includes(s.type)) &&
      (q === '' || s.nameLc.includes(q) || s.description.toLowerCase().includes(q))
    );
    const byName = (a: Stack, b: Stack) => a.nameLc.localeCompare(b.nameLc);
    list.sort((a, b) => {
      switch (sortBy) {
        case 'name': return byName(a, b);
        case 'qty': return (b.qty - a.qty) || byName(a, b);
        case 'newest': return (b.acquired - a.acquired) || byName(a, b);
        default: return ((RARITY_RANK[b.rarity] ?? 0) - (RARITY_RANK[a.rarity] ?? 0)) || byName(a, b);
      }
    });
    return list;
  }, [stacks, visR, visT, deferredQuery, sortBy]);

  // Active catalogue items the player does not have. Only id, rarity and type are known about them.
  const missing = useMemo(() => {
    if (!itemsLoaded) return [];
    const last = (c: CatalogRow) => (c.type === 'cupon' ? 1 : 0); // no silhouette to show: at the end
    return (catalog ?? [])
      .filter(c => c.is_active !== false && c.is_active !== null && !byId.has(c.id))
      .sort((a, b) => (last(a) - last(b)) || ((RARITY_RANK[b.rarity] ?? 0) - (RARITY_RANK[a.rarity] ?? 0)) || String(a.type).localeCompare(String(b.type)));
  }, [catalog, byId, itemsLoaded]);

  // Search never matches (or hints at) a missing item.
  const missingShown = useMemo(() => {
    if (!showMissing || deferredQuery.trim() !== '') return [];
    return missing.filter(c =>
      (visR.has(c.rarity) || !(c.rarity in RARITY_RANK)) &&
      (visT.has(c.type) || !(TYPES as readonly string[]).includes(c.type)));
  }, [missing, showMissing, deferredQuery, visR, visT]);

  // Coupon pictures carry their download code: they are excluded in the query itself.
  useEffect(() => {
    if (!showMissing || art) return;
    let cancelled = false;
    (async () => {
      const { data, error } = await supabase.from('collectibles').select('id, image_url').neq('type', 'cupon');
      if (cancelled) return;
      if (error) {
        console.error('Error fetching item art:', error.message);
        return; // the cards keep the generic glyph
      }
      const map: Record<string, string> = {};
      for (const row of (data ?? []) as { id: string; image_url: string | null }[]) {
        const url = row.image_url?.trim();
        if (url) map[row.id] = url;
      }
      setArt(map);
    })();
    return () => { cancelled = true; };
  }, [showMissing, art]);

  const toggleMissing = () => {
    sfx.click();
    const next = !showMissing;
    setShowMissing(next);
    try { window.localStorage.setItem(MISSING_KEY, next ? '1' : '0'); } catch { /* ignore */ }
  };

  const toggle = (set: Set<string>, setter: (s: Set<string>) => void, key: string) => {
    sfx.click();
    const next = new Set(set);
    if (next.has(key)) next.delete(key);
    else next.add(key);
    setter(next);
  };

  const onSelect = useCallback((id: string) => {
    sfx.click();
    setSelId(id);
    setSheetOpen(true);
    setConfirmAllId(null);
  }, []);

  const sel = selId ? byId.get(selId) ?? null : null;

  const handleSell = async (s: Stack) => {
    if (busyId) return;
    setBusyId(s.id);
    setConfirmAllId(null);
    sfx.click();
    try {
      // The payout is looked up server-side from the collectibles table —
      // the client never supplies the RP amount it expects to receive.
      const { data, error } = await supabase.rpc('sell_collectible', { p_collectible_id: s.id });
      if (error || !data) {
        console.error('sell_collectible failed:', error ?? 'empty response');
        onSellResult(s.id, { success: false, error: error?.message ?? 'empty response' });
        setMsg(SELL_FAILED_MSG);
        sfx.error();
        return;
      }
      onSellResult(s.id, data.success ? { ...data, units_sold: 1 } : data);
      if (data.success) setMsg(`Sold 1 ${s.name} for ${fmt(data.rp_gained ?? 0)} RP.`);
      else {
        console.error('sell_collectible rejected:', data.error);
        setMsg(SELL_FAILED_MSG);
      }
    } catch (err) {
      console.error('sell_collectible threw:', err);
      setMsg(SELL_FAILED_MSG);
      sfx.error();
    } finally {
      setBusyId(null);
    }
  };

  const handleSellAll = async (s: Stack) => {
    if (busyId) return;
    setBusyId(s.id);
    setConfirmAllId(null);
    sfx.click();
    try {
      // Same server-side pricing as a single sell, just multiplied by
      // however many duplicates exist — computed in Postgres, not here.
      const { data, error } = await supabase.rpc('sell_all_duplicates', { p_collectible_id: s.id });
      if (error || !data) {
        console.error('sell_all_duplicates failed:', error ?? 'empty response');
        onSellResult(s.id, { success: false, error: error?.message ?? 'empty response' });
        setMsg(SELL_FAILED_MSG);
        sfx.error();
        return;
      }
      if (!data.success) {
        console.error('sell_all_duplicates rejected:', data.error);
        onSellResult(s.id, data);
        setMsg(SELL_FAILED_MSG);
        sfx.error();
        return;
      }
      // sell_all_duplicates always keeps exactly 1 copy.
      onSellResult(s.id, {
        success: true,
        rp_gained: data.rp_gained,
        new_rebel_points: data.new_rebel_points,
        remaining_quantity: 1,
        units_sold: Number(data.units_sold) > 0 ? Number(data.units_sold) : Math.max(0, s.qty - 1),
      });
      setMsg(`Sold all duplicates of ${s.name} for ${fmt(data.rp_gained ?? 0)} RP. One copy kept.`);
      sfx.success();
    } catch (err) {
      console.error('sell_all_duplicates threw:', err);
      setMsg(SELL_FAILED_MSG);
      sfx.error();
    } finally {
      setBusyId(null);
    }
  };

  // Sell all extras: keeps one of each. N and the RP estimate are client-side (display only).
  const extras = useMemo(() => {
    let units = 0;
    let rp = 0;
    for (const s of stacks) {
      const n = s.qty - 1;
      if (n > 0) {
        units += n;
        rp += n * (SELL_PRICE[s.rarity] ?? 5);
      }
    }
    return { units, rp };
  }, [stacks]);

  const handleSellExtras = async () => {
    if (extrasBusy) return;
    setExtrasBusy(true);
    setExtrasConfirm(false);
    sfx.click();
    try {
      const { data, error } = await supabase.rpc('wasteland_sell_all_extras');
      if (error) {
        // Most likely the DB function is not deployed yet: stay calm.
        setMsg('Sell all extras is not available yet.');
        return;
      }
      if (!data?.success) {
        setMsg(data?.error === 'nothing_to_sell'
          ? 'Nothing to sell: you only have one of each.'
          : 'Could not sell extras right now.');
        return;
      }
      onSellExtrasResult(data.new_rebel_points);
      setMsg(`Sold ${fmt(data.units_sold ?? 0)} extra items for ${fmt(data.rp_gained ?? 0)} RP. One of each kept.`);
      sfx.success();
    } catch {
      setMsg('Sell all extras is not available yet.');
    } finally {
      setExtrasBusy(false);
    }
  };

  const filtersActive = visR.size < RARITIES.length || visT.size < TYPES.length || query.trim() !== '';

  return (
    <div className="g-stage">
      <section className="g-panel" aria-label="Inventory database">
        <div className="g-phead">
          <span>INVENTORY DATABASE</span>
          <small>{fmt(stacks.length)} DISTINCT &middot; {fmt(totalUnits)} ITEMS</small>
        </div>
        <div className="g-stbody">
          <div>
            <div className="g-pgTop">
              <div className="g-pgBig">
                COLLECTED <b>{progress.owned}</b>{progress.total !== null ? ` / ${progress.total}` : ''}
              </div>
              {progress.total !== null && progress.total > 0 && (
                <div
                  className="g-pgBar"
                  role="img"
                  aria-label={`${progress.owned} of ${progress.total} collected`}
                >
                  <i style={{ width: `${Math.min(100, (progress.owned / progress.total) * 100).toFixed(1)}%` }} />
                </div>
              )}
            </div>
            <div className="g-pgRar">
              {RARITIES.map(r => {
                const o = progress.own[r];
                const t = progress.tot ? progress.tot[r] : null;
                return (
                  <div key={r} className={`g-pr${t !== null && t > 0 && o >= t ? ' done' : ''}`} style={cssVars({ '--c': RARITY_COLOR[r] })}>
                    <span>{r}</span>
                    {t !== null && t > 0 && (
                      <div className="g-pb" role="img" aria-label={`${r} ${o} of ${t}`}>
                        <i style={{ width: `${Math.min(100, (o / t) * 100).toFixed(1)}%` }} />
                      </div>
                    )}
                    <em>{t !== null ? `${o} / ${t}` : o}</em>
                  </div>
                );
              })}
            </div>
          </div>

          <div className="g-tools">
            <label className="sr" htmlFor="g-stSearch">Search items</label>
            <input
              id="g-stSearch"
              type="search"
              placeholder="Search items..."
              autoComplete="off"
              value={query}
              onChange={e => setQuery(e.target.value)}
            />
            <label className="sr" htmlFor="g-stSort">Sort by</label>
            <select id="g-stSort" value={sortBy} onChange={e => setSortBy(e.target.value as SortKey)}>
              <option value="rarity">Sort: rarity</option>
              <option value="newest">Sort: newest</option>
              <option value="qty">Sort: quantity</option>
              <option value="name">Sort: name</option>
            </select>
            <button
              type="button"
              className="g-btn alt"
              disabled={extrasBusy || extras.units < 1}
              onClick={() => { sfx.click(); setExtrasConfirm(true); }}
              onMouseEnter={() => sfx.hover()}
              aria-expanded={extrasConfirm}
            >
              {extrasBusy ? '...' : 'Sell all extras'}
            </button>
          </div>
          {extrasConfirm && (
            <div className="g-extrasConfirm" role="group" aria-label="Confirm selling all extras">
              <span>Sell {fmt(extras.units)} extra items for ~{fmt(extras.rp)} RP? One of each is kept.</span>
              <span className="g-crow">
                <button type="button" className="g-btn alt" onClick={() => { sfx.click(); setExtrasConfirm(false); }}>Cancel</button>
                <button type="button" className="g-btn" onClick={handleSellExtras}>Sell</button>
              </span>
            </div>
          )}

          <div className="g-chips" role="group" aria-label="Filter by rarity">
            {RARITIES.map((r: Rarity) => (
              <button
                key={r}
                type="button"
                className="g-fchip"
                aria-pressed={visR.has(r)}
                style={cssVars({ '--c': RARITY_COLOR[r] })}
                onClick={() => toggle(visR, setVisR, r)}
              >
                {r}
              </button>
            ))}
          </div>
          <div className="g-chips" role="group" aria-label="Filter by type">
            {TYPES.map((t: ItemType) => (
              <button
                key={t}
                type="button"
                className="g-fchip"
                aria-pressed={visT.has(t)}
                style={cssVars({ '--c': '#C9C2B8' })}
                onClick={() => toggle(visT, setVisT, t)}
              >
                {TYPE_LABEL[t]}
              </button>
            ))}
          </div>

          {missing.length > 0 && (
            <div className="g-chips">
              <button type="button" className="g-fchip" aria-pressed={showMissing} style={cssVars({ '--c': '#E8B23D' })} onClick={toggleMissing}>
                {SHOW_MISSING.replace('{n}', fmt(missing.length))}
              </button>
            </div>
          )}

          <div className="g-stinfo" role="status" aria-live="polite">
            {msg || (stacks.length > 0 ? `Showing ${visible.length} of ${stacks.length}${filtersActive ? ' (filtered)' : ''}${missingShown.length > 0 ? MISSING_STATUS.replace('{n}', fmt(missingShown.length)) : ''}` : '')}
          </div>

          <div className="g-igrid">
            {stacks.length === 0 ? (
              <div className="g-none">DATABASE EMPTY. ACQUIRE ITEMS VIA LOOTING.</div>
            ) : visible.length === 0 && missingShown.length === 0 ? (
              <div className="g-none">No items match the current filter.</div>
            ) : (
              visible.map(s => <StackCard key={s.id} s={s} selected={s.id === selId} onSelect={onSelect} />)
            )}
            {missingShown.map(c => (
              <MissingCard key={c.id} rarity={c.rarity} typeLabel={TYPE_LABEL[c.type] ?? c.type} artUrl={c.type === 'cupon' ? null : art?.[c.id] ?? null} />
            ))}
          </div>
        </div>
      </section>

      <aside className={`g-panel g-side${sheetOpen ? ' open' : ''}`} aria-label="Item details">
        <div className="g-phead">
          <span>ITEM FILE</span>
          <button ref={sheetCloseRef} type="button" className="g-close" onClick={() => closeSheet(true)}>CLOSE</button>
        </div>
        <div className="g-sbody">
          {!sel ? (
            <div className="g-empty">Select an item to see its file.<br />Sell extras, claim coupon codes.</div>
          ) : (
            <ItemFile
              s={sel}
              busy={busyId === sel.id}
              confirmAll={confirmAllId === sel.id}
              onSell={() => handleSell(sel)}
              onAskSellAll={() => { sfx.click(); setConfirmAllId(sel.id); }}
              onCancelSellAll={() => { sfx.click(); setConfirmAllId(null); }}
              onSellAll={() => handleSellAll(sel)}
              onClaim={() => { sfx.click(); setCodeModalFor({ id: sel.id, name: sel.name }); }}
            />
          )}
        </div>
      </aside>

      {codeModalFor && (
        <RedeemCodeModal
          collectibleId={codeModalFor.id}
          itemName={codeModalFor.name}
          onClose={() => setCodeModalFor(null)}
        />
      )}
    </div>
  );
}

interface ItemFileProps {
  s: Stack;
  busy: boolean;
  confirmAll: boolean;
  onSell: () => void;
  onAskSellAll: () => void;
  onCancelSellAll: () => void;
  onSellAll: () => void;
  onClaim: () => void;
}

function ItemFile({ s, busy, confirmAll, onSell, onAskSellAll, onCancelSellAll, onSellAll, onClaim }: ItemFileProps) {
  const col = RARITY_COLOR[s.rarity] ?? RARITY_COLOR.common;
  const dup = s.qty - 1;
  const price = SELL_PRICE[s.rarity] ?? 5;
  return (
    <div style={cssVars({ '--rc': col })}>
      <div className="g-dglyph">
        <img src={s.imageUrl} alt="" width={72} height={72} decoding="async" />
        <h2>{s.name}</h2>
      </div>
      <div>
        <span className="g-tag" style={{ color: col, borderColor: col }}>{s.rarity}</span>
        <span className="g-tag">{TYPE_LABEL[s.type] ?? s.type}</span>
      </div>
      {s.description && <div className="g-flav">{s.description}</div>}
      <div className="g-row"><span>Owned</span><b>{fmt(s.qty)}</b></div>
      <div className="g-row"><span>Duplicates</span><b>{fmt(Math.max(0, dup))}</b></div>
      {s.acquired > 0 && <div className="g-row"><span>Acquired</span><b>{new Date(s.acquired).toLocaleDateString()}</b></div>}

      {s.type === 'cupon' && (
        <button type="button" className="g-btn alt" onClick={onClaim} onMouseEnter={() => sfx.hover()}>
          Claim code
        </button>
      )}

      {dup >= 1 ? (
        confirmAll ? (
          <>
            <div className="g-note">Sell {fmt(dup)} duplicate{dup === 1 ? '' : 's'} and keep 1 copy?</div>
            <div className="g-crow">
              <button type="button" className="g-btn alt" onClick={onCancelSellAll}>Cancel</button>
              <button type="button" className="g-btn" disabled={busy} onClick={onSellAll}>{busy ? '...' : 'Sell'}</button>
            </div>
          </>
        ) : (
          <>
            <button type="button" className="g-btn" disabled={busy} onClick={onSell} onMouseEnter={() => sfx.hover()}>
              {busy ? '...' : `Sell 1 (${price} RP)`}
            </button>
            {dup > 1 && (
              <button
                type="button"
                className="g-btn alt"
                disabled={busy}
                onClick={onAskSellAll}
                onMouseEnter={() => sfx.hover()}
                title={`Sells all ${fmt(dup)} duplicates, keeps 1 copy`}
              >
                {busy ? '...' : `Sell all duplicates (${fmt(dup)})`}
              </button>
            )}
          </>
        )
      ) : (
        <div className="g-note">Your last copy is always kept. Only duplicates can be sold.</div>
      )}
    </div>
  );
}
