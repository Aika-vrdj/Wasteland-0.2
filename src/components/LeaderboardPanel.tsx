import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { supabase } from '../lib/supabase';
import { sfx } from '../lib/sfx';

interface LeaderboardRow {
  player_id: string;
  username: string;
  level: number;
  xp: number;
  total_items: number;
  medal_food: boolean;
  medal_gear: boolean;
  medal_useless: boolean;
  medal_common: boolean;
  medal_uncommon: boolean;
  medal_rare: boolean;
  medal_legendary: boolean;
}

interface LeaderboardPanelProps {
  /** True while the tab is shown. Rankings are (re)fetched each time it becomes active. */
  active: boolean;
  playerId: string | null;
}

const MEDALS: { key: keyof LeaderboardRow; label: string; title: string; color: string }[] = [
  { key: 'medal_food', label: 'FOOD', title: 'All food cataloged', color: '#D97A34' },
  { key: 'medal_gear', label: 'GEAR', title: 'All gear cataloged', color: '#D97A34' },
  { key: 'medal_useless', label: 'JUNK', title: 'All junk cataloged', color: '#D97A34' },
  { key: 'medal_common', label: 'C', title: 'All common cataloged', color: '#8A8378' },
  { key: 'medal_uncommon', label: 'U', title: 'All uncommon cataloged', color: '#D97A34' },
  { key: 'medal_rare', label: 'R', title: 'All rare cataloged', color: '#3FB8AF' },
  { key: 'medal_legendary', label: 'L', title: 'All legendary cataloged', color: '#E8B23D' },
];

const PAGE = 100;
const fmt = (n: number) => (Number(n) || 0).toLocaleString();

function Medals({ row }: { row: LeaderboardRow }) {
  const earned = MEDALS.filter(m => Boolean(row[m.key]));
  return (
    <div className="g-medals" role="img" aria-label={earned.length ? `Medals: ${earned.map(m => m.label).join(', ')}` : 'No medals yet'}>
      {MEDALS.map(m => {
        const got = Boolean(row[m.key]);
        return (
          <span
            key={m.label}
            title={m.title}
            className="g-medal"
            style={{ color: got ? m.color : '#4a4038', borderColor: got ? m.color : '#2A2320', opacity: got ? 1 : 0.4 }}
          >
            {m.label}
          </span>
        );
      })}
    </div>
  );
}

export function LeaderboardPanel({ active, playerId }: LeaderboardPanelProps) {
  const [rows, setRows] = useState<LeaderboardRow[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [limit, setLimit] = useState(PAGE);
  const [youVisible, setYouVisible] = useState(true);
  const rootRef = useRef<HTMLDivElement>(null);
  const scrollToYou = useRef(false);

  useEffect(() => {
    if (!active) return;
    let cancelled = false;
    supabase
      .from('player_leaderboard')
      .select('*')
      .then(({ data, error: err }) => {
        if (cancelled) return;
        if (err) setError(err.message);
        else {
          setError(null);
          setRows((data ?? []) as LeaderboardRow[]);
        }
        setLoading(false);
      });
    return () => { cancelled = true; };
  }, [active]);

  // Ranked by level, then XP (stable, so the view's own order breaks any remaining ties).
  const ranked = useMemo(() => {
    const copy = rows.slice();
    copy.sort((a, b) => (b.level - a.level) || (b.xp - a.xp));
    return copy;
  }, [rows]);

  const youIdx = useMemo(
    () => (playerId ? ranked.findIndex(r => r.player_id === playerId) : -1),
    [ranked, playerId]
  );
  const you = youIdx >= 0 ? ranked[youIdx] : null;

  const podium = ranked.slice(0, 3);
  const rest = ranked.slice(3, Math.max(3, limit));

  // Is the player's own row on screen? If not, a sticky "you" bar is shown.
  useEffect(() => {
    if (!active || youIdx < 0) { setYouVisible(true); return; }
    const el = rootRef.current?.querySelector('[data-you="1"]');
    if (!el || typeof IntersectionObserver === 'undefined') { setYouVisible(false); return; }
    const io = new IntersectionObserver(entries => {
      for (const e of entries) setYouVisible(e.isIntersecting);
    });
    io.observe(el);
    return () => io.disconnect();
  }, [active, youIdx, limit, ranked]);

  useEffect(() => {
    if (!scrollToYou.current) return;
    const el = rootRef.current?.querySelector('[data-you="1"]');
    if (el) {
      scrollToYou.current = false;
      el.scrollIntoView({ block: 'center', behavior: window.matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
    }
  }, [limit, ranked]);

  const jumpToYou = useCallback(() => {
    sfx.click();
    scrollToYou.current = true;
    if (youIdx + 1 > limit) setLimit(youIdx + 1);
    else {
      const el = rootRef.current?.querySelector('[data-you="1"]');
      if (el) {
        scrollToYou.current = false;
        el.scrollIntoView({ block: 'center', behavior: window.matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
      }
    }
  }, [youIdx, limit]);

  const podiumOrder = [1, 0, 2].filter(i => i < podium.length); // 2nd, 1st, 3rd

  return (
    <div className="g-lb" ref={rootRef}>
      <section className="g-panel" aria-label="Scavenger rankings">
        <div className="g-phead">
          <span>SCAVENGER RANKINGS</span>
          <small>{ranked.length ? `${fmt(ranked.length)} RANKED` : ''}</small>
        </div>
        <div className="g-lbbody">
          <p className="g-lbhint">ranked by level, then XP &middot; medals mark a fully cataloged type or rarity</p>

          {loading && <p className="g-empty" role="status">loading rankings...</p>}
          {error && <p className="g-empty" role="alert" style={{ color: '#C81E3A' }}>{error}</p>}
          {!loading && !error && ranked.length === 0 && <p className="g-empty">no scavengers ranked yet</p>}

          {!error && podium.length > 0 && (
            <div className="g-pod">
              {podiumOrder.map(i => {
                const r = podium[i];
                const isYou = r.player_id === playerId;
                return (
                  <div
                    key={r.player_id}
                    className={`g-podcard p${i + 1}${isYou ? ' me' : ''}`}
                    data-you={isYou ? '1' : undefined}
                    role="group"
                    aria-label={`Rank ${i + 1}: ${r.username}${isYou ? ' (you)' : ''}, level ${r.level}`}
                  >
                    <span className="g-podrank" aria-hidden="true">#{i + 1}</span>
                    <span className="g-podname" title={r.username}>{r.username}{isYou ? ' (you)' : ''}</span>
                    <span className="g-podlv">LEVEL {r.level}</span>
                    <span className="g-podst"><b>{fmt(r.xp)}</b> XP &middot; <b>{fmt(r.total_items)}</b> items</span>
                    <Medals row={r} />
                  </div>
                );
              })}
            </div>
          )}

          {!error && ranked.length > 3 && (
            <>
              <div className="g-lbhead" aria-hidden="true">
                <span>Rank</span><span>Scavenger</span><span>Level</span><span>XP</span><span>Items</span><span>Medals</span>
              </div>
              <ol className="g-lblist" start={4}>
                {rest.map((r, i) => {
                  const rank = i + 4;
                  const isYou = r.player_id === playerId;
                  return (
                    <li key={r.player_id} className={`g-lbrow${isYou ? ' me' : ''}`} data-you={isYou ? '1' : undefined}>
                      <span className="g-lbrank"><span className="sr">Rank </span>#{rank}</span>
                      <span className="g-lbname" title={r.username}>{r.username}{isYou && <em>YOU</em>}</span>
                      <span className="g-lbnum g-lblv"><span className="sr">Level </span><b>{r.level}</b><span aria-hidden="true"> LV</span></span>
                      <span className="g-lbstats">
                        <span className="g-lbnum"><b>{fmt(r.xp)}</b> XP</span>
                        <span className="g-lbnum"><b>{fmt(r.total_items)}</b> items</span>
                      </span>
                      <Medals row={r} />
                    </li>
                  );
                })}
              </ol>
              {limit < ranked.length && (
                <button
                  type="button"
                  className="g-btn alt full"
                  onClick={() => { sfx.click(); setLimit(l => l + PAGE); }}
                >
                  Show more ({fmt(ranked.length - limit)} left)
                </button>
              )}
            </>
          )}

          {you && !youVisible && (
            <button type="button" className="g-you" onClick={jumpToYou} aria-label={`You are rank ${youIdx + 1}. Jump to your row.`}>
              <span className="g-lbrank">#{youIdx + 1}</span>
              <span className="g-lbname">{you.username} <em>YOU</em></span>
              <span className="g-lbnum">LV <b>{you.level}</b> &middot; <b>{fmt(you.xp)}</b> XP</span>
              <small>jump</small>
            </button>
          )}
        </div>
      </section>
    </div>
  );
}
