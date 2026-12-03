import { useRef } from 'react';
import type { KeyboardEvent } from 'react';
import { sfx } from '../lib/sfx';

export type TabId = 'map' | 'stash' | 'exchange' | 'leaderboard';

export const TAB_IDS: readonly TabId[] = ['map', 'stash', 'exchange', 'leaderboard'];

export function isTabId(v: string | null | undefined): v is TabId {
  return !!v && (TAB_IDS as readonly string[]).includes(v);
}

interface TabDef {
  id: TabId;
  long: string;
  short: string;
}

const TABS: TabDef[] = [
  { id: 'map', long: 'MAP', short: 'MAP' },
  { id: 'stash', long: 'STASH', short: 'STASH' },
  { id: 'exchange', long: 'EXCHANGE', short: 'TRADE' },
  { id: 'leaderboard', long: 'LEADERBOARD', short: 'RANKS' },
];

interface GameTabsProps {
  tab: TabId;
  onChange: (tab: TabId) => void;
  exchangeLocked: boolean;
}

export function GameTabs({ tab, onChange, exchangeLocked }: GameTabsProps) {
  const refs = useRef<Partial<Record<TabId, HTMLButtonElement | null>>>({});

  const onKeyDown = (e: KeyboardEvent<HTMLDivElement>) => {
    const i = TAB_IDS.indexOf(tab);
    let next = -1;
    if (e.key === 'ArrowRight') next = (i + 1) % TAB_IDS.length;
    else if (e.key === 'ArrowLeft') next = (i - 1 + TAB_IDS.length) % TAB_IDS.length;
    else if (e.key === 'Home') next = 0;
    else if (e.key === 'End') next = TAB_IDS.length - 1;
    if (next < 0) return;
    e.preventDefault();
    const id = TAB_IDS[next];
    onChange(id);
    refs.current[id]?.focus();
  };

  return (
    <div className="g-tabs" role="tablist" aria-label="Main sections" onKeyDown={onKeyDown}>
      {TABS.map(t => {
        const selected = t.id === tab;
        const locked = t.id === 'exchange' && exchangeLocked;
        return (
          <button
            key={t.id}
            ref={el => { refs.current[t.id] = el; }}
            type="button"
            role="tab"
            id={`g-tab-${t.id}`}
            className="g-tab"
            aria-selected={selected}
            aria-controls={`g-panel-${t.id}`}
            aria-label={locked ? `${t.long} (locked, link Kick and Discord to trade)` : t.long}
            tabIndex={selected ? 0 : -1}
            onClick={() => { if (!selected) { sfx.click(); onChange(t.id); } }}
            onMouseEnter={() => sfx.hover()}
          >
            <span className="g-long" aria-hidden="true">{t.long}</span>
            <span className="g-short" aria-hidden="true">{t.short}</span>
            {locked && (
              <span className="g-lk" aria-hidden="true">
                <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round">
                  <rect x="3" y="7" width="10" height="7" rx="1" />
                  <path d="M5 7V5a3 3 0 0 1 6 0v2" />
                </svg>
              </span>
            )}
          </button>
        );
      })}
    </div>
  );
}
