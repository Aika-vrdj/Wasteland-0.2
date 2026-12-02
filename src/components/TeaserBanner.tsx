import { useEffect, useState } from 'react';

// Everything player-facing lives here. Never name the event: Aika reveals it on stream.
const T = {
  start: Date.parse('2026-12-12T01:00:00Z'), // Fri 11 Dec, 8 pm Cancun
  hideAt: Date.parse('2026-12-13T01:00:00Z'), // banner removes itself 24 h after the start
  kickUrl: 'https://kick.com/aika_vrdj',
  ariaLabel: 'Announcement: something is coming to the Wasteland',
  title: 'Something is stirring in the Wasteland…',
  date: 'Friday 11 December',
  yourTime: 'Your time:',
  days: 'days',
  hours: 'hrs',
  mins: 'min',
  secs: 'sec',
  begins: 'It begins.',
  watch: 'Watch live on Kick',
  dismiss: 'Dismiss announcement',
  storageKey: 'rw_teaser_dismissed',
};

const pad = (n: number) => String(n).padStart(2, '0');

function wasDismissed(): boolean {
  try { return sessionStorage.getItem(T.storageKey) === '1'; } catch { return false; }
}

interface TeaserBannerProps {
  /** Login screen: float at the top of the viewport. In the game it sits in the normal flow above the page. */
  floating?: boolean;
}

export function TeaserBanner({ floating = false }: TeaserBannerProps) {
  const [now, setNow] = useState(() => Date.now());
  const [dismissed, setDismissed] = useState(wasDismissed);

  useEffect(() => {
    if (dismissed || now >= T.hideAt) return;
    const id = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(id);
  }, [dismissed, now >= T.hideAt]);

  if (dismissed || now >= T.hideAt) return null;

  const left = Math.max(0, T.start - now);
  const begun = now >= T.start;
  const d = Math.floor(left / 86400000);
  const h = Math.floor((left % 86400000) / 3600000);
  const m = Math.floor((left % 3600000) / 60000);
  const s = Math.floor((left % 60000) / 1000);

  const localTime = new Date(T.start).toLocaleString('en-US', {
    weekday: 'long', day: 'numeric', month: 'long', hour: 'numeric', minute: '2-digit', timeZoneName: 'short',
  });

  const close = () => {
    try { sessionStorage.setItem(T.storageKey, '1'); } catch { /* ignore */ }
    setDismissed(true);
  };

  return (
    <aside className={`rw-teaser${floating ? ' rw-teaser-float' : ''}`} aria-label={T.ariaLabel}>
      <div className="rw-teaser-main">
        <p className="rw-teaser-title">{begun ? T.begins : T.title}</p>
        {begun ? (
          <a className="rw-teaser-link" href={T.kickUrl} target="_blank" rel="noopener noreferrer">{T.watch}</a>
        ) : (
          <>
            <p className="rw-teaser-date">{T.date}</p>
            {/* Visual only: no live region, so screen readers are not interrupted every second. */}
            <div className="rw-teaser-count" aria-hidden="true">
              <span><b>{d}</b>{T.days}</span>
              <span><b>{pad(h)}</b>{T.hours}</span>
              <span><b>{pad(m)}</b>{T.mins}</span>
              <span><b>{pad(s)}</b>{T.secs}</span>
            </div>
            <p className="rw-teaser-local">{T.yourTime} {localTime}</p>
          </>
        )}
      </div>
      <button type="button" className="rw-teaser-x" onClick={close} aria-label={T.dismiss}>&times;</button>
    </aside>
  );
}
