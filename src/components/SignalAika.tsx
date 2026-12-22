import { useEffect, useRef, useState } from 'react';
import { LN } from '../landing/names';

// The landing page figure. Once per browser session she arrives as a weak signal: coloured ASCII on a canvas
// over the <img>, which then locks on to the real picture. Any problem: just the picture.

const SRC = '/art/landing/last-dj-large.webp';
const SEEN_KEY = 'rw_signal_seen';
const RAMP = ' :-=+ixaokIAK#@'; // light to dense
const BACKING = 'rgba(12,9,8,.86)'; // dark tile behind each letter, so they read on the bright sky
const ARRIVE_MS = 900;
const LOCK_MS = 1500;
const END_MS = 2600;
const FRAME_MS = 1000 / 30;
// reduced motion: the letters stand still, then fade into the picture (no flicker, no sweep)
const CALM_HOLD_MS = 1300;
const CALM_FADE_MS = 900; // = the .ln-fade transition in landing.css

interface Cell {
  x: number;
  y: number;
  color: string;
  glyph: string; // '' = nearly transparent: no letter, only its picture tile
  inAt: number;
  lockAt: number;
  locked: boolean;
}

const forced = () => import.meta.env.DEV && new URLSearchParams(window.location.search).get('signal') === '1';

function isCalm(): boolean {
  return !forced() && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
}

function shouldPlay(): boolean {
  try {
    if (document.hidden) return false;
    if (forced()) return true;
  } catch {
    return false;
  }
  try {
    return !window.sessionStorage.getItem(SEEN_KEY);
  } catch {
    return true; // no storage: play it
  }
}

const randomGlyph = () => RAMP[1 + Math.floor(Math.random() * (RAMP.length - 1))];

export function SignalAika() {
  const [play, setPlay] = useState(shouldPlay);
  const [fading, setFading] = useState(false);
  const [failed, setFailed] = useState(false);
  const imgRef = useRef<HTMLImageElement>(null);
  const canvasRef = useRef<HTMLCanvasElement>(null);

  useEffect(() => {
    const img = imgRef.current;
    const canvas = canvasRef.current;
    if (!play || !img || !canvas) return;
    let raf = 0;
    const timers: number[] = [];

    const start = () => {
      try {
        const w = img.offsetWidth;
        const h = img.offsetHeight;
        const ctx = canvas.getContext('2d');
        if (!w || !h || !ctx) { setPlay(false); return; }
        const dpr = Math.min(window.devicePixelRatio || 1, 2);
        canvas.width = Math.round(w * dpr);
        canvas.height = Math.round(h * dpr);

        const cols = w < 220 ? 38 : 48;
        const cw = canvas.width / cols;
        const rows = Math.max(1, Math.round(canvas.height / (cw / 0.6)));
        const ch = canvas.height / rows;

        // one pixel per cell
        const small = document.createElement('canvas');
        small.width = cols;
        small.height = rows;
        const sctx = small.getContext('2d');
        // the parts of the real picture that are already locked on
        const layer = document.createElement('canvas');
        layer.width = canvas.width;
        layer.height = canvas.height;
        const lctx = layer.getContext('2d');
        if (!sctx || !lctx) { setPlay(false); return; }
        sctx.drawImage(img, 0, 0, cols, rows);
        const data = sctx.getImageData(0, 0, cols, rows).data;

        const cells: Cell[] = [];
        for (let y = 0; y < rows; y++) {
          for (let x = 0; x < cols; x++) {
            const i = (y * cols + x) * 4;
            const [r, g, b, a] = [data[i], data[i + 1], data[i + 2], data[i + 3]];
            if (a < 8) continue;
            const lum = 0.299 * r + 0.587 * g + 0.114 * b;
            // same hue, but never darker than a lit screen
            const k = Math.max(1.15, 165 / Math.max(r, g, b, 1));
            const lift = (v: number) => Math.min(255, Math.round(v * k + 12));
            cells.push({
              x, y,
              color: `rgb(${lift(r)},${lift(g)},${lift(b)})`,
              glyph: a < 80 ? '' : RAMP[1 + Math.floor(Math.sqrt(lum / 256) * (RAMP.length - 1))],
              inAt: Math.random() * ARRIVE_MS,
              // bottom to top, ragged edge
              lockAt: LOCK_MS + (1 - y / rows) * 800 + Math.random() * 250,
              locked: false,
            });
          }
        }

        ctx.font = `bold ${Math.ceil(ch * 1.12)}px Consolas, Menlo, monospace`;
        ctx.textAlign = 'center';
        ctx.textBaseline = 'middle';
        const sx = img.naturalWidth / canvas.width;
        const sy = img.naturalHeight / canvas.height;
        try { window.sessionStorage.setItem(SEEN_KEY, '1'); } catch { /* ignore */ }

        const drawBacking = (c: Cell) => {
          const x0 = Math.round(c.x * cw);
          const y0 = Math.round(c.y * ch);
          ctx.fillRect(x0, y0, Math.round((c.x + 1) * cw) - x0, Math.round((c.y + 1) * ch) - y0);
        };
        const drawGlyph = (c: Cell, glyph: string) => {
          ctx.fillStyle = c.color;
          ctx.fillText(glyph, (c.x + 0.5) * cw, (c.y + 0.5) * ch);
        };

        if (isCalm()) {
          ctx.fillStyle = BACKING;
          for (const c of cells) if (c.glyph) drawBacking(c);
          for (const c of cells) if (c.glyph) drawGlyph(c, c.glyph);
          timers.push(
            window.setTimeout(() => setFading(true), CALM_HOLD_MS),
            window.setTimeout(() => setPlay(false), CALM_HOLD_MS + CALM_FADE_MS),
          );
          return;
        }

        let t0 = -1;
        let last = 0;
        const frame = (now: number) => {
          try {
            if (t0 < 0) t0 = now;
            const t = now - t0;
            if (t >= END_MS) { setPlay(false); return; }
            raf = requestAnimationFrame(frame);
            if (now - last < FRAME_MS - 2) return;
            last = now;
            ctx.clearRect(0, 0, canvas.width, canvas.height);
            for (const c of cells) {
              if (c.locked || t < c.lockAt) continue;
              c.locked = true;
              const x0 = Math.round(c.x * cw);
              const y0 = Math.round(c.y * ch);
              const dw = Math.round((c.x + 1) * cw) - x0;
              const dh = Math.round((c.y + 1) * ch) - y0;
              lctx.drawImage(img, x0 * sx, y0 * sy, dw * sx, dh * sy, x0, y0, dw, dh);
            }
            ctx.drawImage(layer, 0, 0);
            ctx.fillStyle = BACKING;
            for (const c of cells) if (!c.locked && c.glyph && t >= c.inAt) drawBacking(c);
            for (const c of cells) {
              if (c.locked || !c.glyph || t < c.inAt) continue;
              const noise = Math.random();
              if (noise < 0.015) continue; // dropout
              const scramble = noise > 0.975 || t - c.inAt < 160;
              drawGlyph(c, scramble ? randomGlyph() : c.glyph);
            }
          } catch {
            setPlay(false);
          }
        };
        raf = requestAnimationFrame(frame);
      } catch {
        setPlay(false);
      }
    };

    if (img.complete && img.naturalWidth) start();
    else img.addEventListener('load', start, { once: true });
    return () => {
      img.removeEventListener('load', start);
      cancelAnimationFrame(raf);
      timers.forEach(id => window.clearTimeout(id));
    };
  }, [play]);

  if (failed) return null;
  return (
    <div className="ln-fig">
      <div className={`ln-stack${fading ? ' ln-fade' : ''}`}>
        <img
          ref={imgRef}
          className={play ? 'ln-hidden' : ''}
          src={SRC}
          alt={LN.aikaAlt}
          width={455}
          height={1264}
          decoding="async"
          draggable={false}
          onError={() => setFailed(true)}
        />
        {play && <canvas ref={canvasRef} aria-hidden="true" />}
      </div>
    </div>
  );
}
