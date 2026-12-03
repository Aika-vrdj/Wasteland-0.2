import { Trophy } from 'lucide-react';
import { PlayerStats } from '../types';

interface LevelProgressProps {
  stats: PlayerStats;
  /** Header style (game layout). Default is the original panel. */
  compact?: boolean;
  /** False until the player row has loaded once: the compact header shows a neutral placeholder. */
  loaded?: boolean;
}

export function LevelProgress({ stats, compact = false, loaded = true }: LevelProgressProps) {
  const progressPercentage = stats.xpNeeded > 0 && loaded
    ? Math.max(0, Math.min(100, (stats.xp / stats.xpNeeded) * 100))
    : 0;

  if (compact && !loaded) {
    return (
      <div className="g-lvl" role="group" aria-label="Level and XP loading">
        <span className="g-lvlnum" aria-hidden="true">LV <b>&mdash;</b></span>
        <div className="g-lvlbar" aria-hidden="true"><i style={{ width: '0%' }} /></div>
        <span className="g-lvlxp" aria-hidden="true">&mdash; XP</span>
      </div>
    );
  }

  if (compact) {
    return (
      <div className="g-lvl" role="group" aria-label={`Level ${stats.level}, ${stats.xp} of ${stats.xpNeeded} XP`}>
        <span className="g-lvlnum" aria-hidden="true">LV <b>{stats.level}</b></span>
        <div
          className="g-lvlbar"
          role="progressbar"
          aria-label="XP to next level"
          aria-valuemin={0}
          aria-valuemax={stats.xpNeeded}
          aria-valuenow={stats.xp}
        >
          <i style={{ width: `${progressPercentage}%` }} />
        </div>
        <span className="g-lvlxp" aria-hidden="true">{stats.xp} / {stats.xpNeeded} XP</span>
      </div>
    );
  }

  return (
    <div className="terminal-border bg-void p-4 rounded">
      <div className="flex items-center gap-2 mb-4">
        <Trophy className="text-ash" />
        <div>
          <h2 className="text-xl font-bold text-ash">LEVEL {stats.level}</h2>
          <p className="text-sm text-ash-dim">
            {stats.xp} / {stats.xpNeeded} XP
          </p>
        </div>
      </div>

      <div className="w-full h-4 progress-bar rounded-full overflow-hidden">
        <div
          className="h-full progress-bar-fill transition-all duration-500"
          style={{ width: `${progressPercentage}%` }}
        />
      </div>
    </div>
  );
}
