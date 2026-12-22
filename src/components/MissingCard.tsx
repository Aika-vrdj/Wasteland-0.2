import { memo, useEffect, useRef, useState } from 'react';
import { cssVars } from '../lib/cssVars';
import { RARITY_COLOR } from '../lib/rarity';
import { MISSING_ARIA, MISSING_NAME } from '../stash/names';

interface MissingCardProps {
  rarity: string;
  typeLabel: string;
  /** Item art for the silhouette. Never given for coupons: their covers are plain rectangles, so they get the "?" card. */
  artUrl: string | null;
}

/** An item the player has not found: rarity and type only. The art loads when the card comes near the screen. */
export const MissingCard = memo(function MissingCard({ rarity, typeLabel, artUrl }: MissingCardProps) {
  const ref = useRef<HTMLDivElement>(null);
  const [loaded, setLoaded] = useState<string | null>(null); // the url that loaded; otherwise the glyph stays

  useEffect(() => {
    const el = ref.current;
    if (!artUrl || !el) return;
    let img: HTMLImageElement | null = null;
    const load = () => {
      img = new Image();
      img.crossOrigin = 'anonymous'; // mask images are fetched with CORS: preload the same way
      img.onload = () => setLoaded(artUrl);
      img.src = artUrl;
    };
    if (!('IntersectionObserver' in window)) {
      load();
      return () => { if (img) img.onload = null; };
    }
    const io = new IntersectionObserver(entries => {
      if (entries.some(e => e.isIntersecting)) { io.disconnect(); load(); }
    }, { rootMargin: '200px' });
    io.observe(el);
    return () => { io.disconnect(); if (img) img.onload = null; };
  }, [artUrl]);

  const mask = artUrl && loaded === artUrl ? `url("${artUrl.replace(/["\\\s]/g, c => encodeURIComponent(c))}")` : null;

  return (
    <div
      ref={ref}
      className="g-icard g-missing"
      role="img"
      aria-label={`${MISSING_ARIA}, ${rarity} ${typeLabel}`}
      style={cssVars({ '--rc': RARITY_COLOR[rarity] ?? RARITY_COLOR.common })}
    >
      <span className="g-miss">
        {mask ? (
          <i style={{ WebkitMaskImage: mask, maskImage: mask }} />
        ) : (
          <svg viewBox="0 0 100 100">
            <polygon points="50,6 90,28 90,72 50,94 10,72 10,28" fill="#050403" />
            <text x="50" y="67" textAnchor="middle" fontSize="48" fill="#8A8378">?</text>
          </svg>
        )}
      </span>
      <span className="g-nm">{MISSING_NAME}</span>
      <span className="g-meta">
        <i className="rt">{rarity}</i>
        <i>{typeLabel}</i>
      </span>
    </div>
  );
});
