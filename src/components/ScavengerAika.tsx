import { useState } from 'react';
import { AIKA_LOOKS, aikaLook } from '../map/aikaLook';
import { A } from '../map/aikaNames';

// Aika's picture, cropped by CSS (.sm-aikafig). Decoration only: it never takes clicks.

function Figure({ src }: { src: string }) {
  const [failed, setFailed] = useState(false);
  if (failed) return null;
  return (
    <div className="sm-aikafig">
      <img src={src} alt={A.alt} decoding="async" draggable={false} onError={() => setFailed(true)} />
    </div>
  );
}

export function ScavengerAika({ dayKey }: { dayKey: string | null }) {
  if (dayKey === null) return null; // the day isn't known yet
  const src = AIKA_LOOKS[aikaLook(dayKey)];
  // keyed by look: a failed load is forgotten when the look changes
  return <Figure key={src} src={src} />;
}
