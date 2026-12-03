import { useEffect, useRef } from 'react';
import { mountWorld } from '../world/mountWorld';
import type { WorldHandle } from '../world/mountWorld';

// The currently mounted world (at most one). Tabs call nudgeWorld() to move the camera.
let currentWorld: WorldHandle | null = null;
let pendingNudge: [number, number] = [0, 0];

/** Shift the painted-world camera. Absolute: nudgeWorld(0, 0) returns to rest.
 *  Safe to call before the world has mounted (the last value is applied on mount) or after it failed. */
export function nudgeWorld(dx: number, dy: number): void {
  pendingNudge = [dx, dy];
  currentWorld?.nudge(dx, dy);
}

// Fixed full-viewport painted world behind the whole app.
// z-index -1 puts it above the html background but below all normal page content,
// so the existing UI panels simply sit on top of it.
export function WastelandWorld() {
  const ref = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    try {
      const world = mountWorld(el);
      currentWorld = world;
      world.nudge(pendingNudge[0], pendingNudge[1]);
      // StrictMode runs mount -> cleanup -> mount in dev; destroy() fully undoes a mount.
      return () => {
        if (currentWorld === world) currentWorld = null;
        world.destroy();
      };
    } catch (err) {
      // A world failure must never blank the site: leave the plain html background.
      console.warn('[world] failed to start', err);
      el.textContent = '';
      return;
    }
  }, []);

  return (
    <div
      ref={ref}
      aria-hidden="true"
      style={{ position: 'fixed', inset: 0, zIndex: -1, pointerEvents: 'none', overflow: 'hidden' }}
    />
  );
}
