import { forwardRef } from 'react';
import { LevelProgress } from './LevelProgress';
import { PlayerStats } from '../types';
import { sfx } from '../lib/sfx';

interface GameHeaderProps {
  rebelPoints: number;
  stats: PlayerStats;
  username: string | null;
  accountOpen: boolean;
  onOpenAccount: () => void;
  /** False until player data has loaded once; RP and XP show a placeholder meanwhile. */
  loaded?: boolean;
}

export const GameHeader = forwardRef<HTMLButtonElement, GameHeaderProps>(function GameHeader(
  { rebelPoints, stats, username, accountOpen, onOpenAccount, loaded = true },
  ref
) {
  return (
    <header className="g-top">
      <div className="g-brand">
        <h1>REBEL <b>WASTELAND</b></h1>
        <div className="g-byline">
          <div className="g-sig">
            <span>by</span>
            <img src="/art/aika-logo.svg" alt="Aika" width={96} height={24} />
          </div>
          <div className="g-sub">{username ? `Scavenger ${username}` : 'Scavenger outpost'}</div>
        </div>
      </div>

      <div className="g-stats">
        <div className="g-rp" role="group" aria-label={loaded ? `Salvage: ${rebelPoints} Rebel Points` : 'Salvage: loading'}>
          <span className="g-lab" aria-hidden="true">SALVAGE</span>
          <b aria-hidden="true">{loaded ? rebelPoints.toLocaleString() : '—'}</b>
          <span aria-hidden="true">RP</span>
        </div>
        <LevelProgress stats={stats} compact loaded={loaded} />
      </div>

      <button
        ref={ref}
        type="button"
        className="g-chip"
        aria-haspopup="dialog"
        aria-expanded={accountOpen}
        onClick={() => { sfx.click(); onOpenAccount(); }}
        onMouseEnter={() => sfx.hover()}
      >
        <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.6" aria-hidden="true">
          <circle cx="8" cy="5.5" r="3" />
          <path d="M2.5 14c.6-3 2.7-4.5 5.5-4.5s4.9 1.5 5.5 4.5" />
        </svg>
        Account
      </button>
    </header>
  );
});
