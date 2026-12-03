import { useEffect, useRef } from 'react';
import type { KeyboardEvent } from 'react';
import { AccountLinks } from './AccountLinks';
import { CodeRedemption } from './CodeRedemption';
import { sfx } from '../lib/sfx';

interface AccountDrawerProps {
  open: boolean;
  onClose: () => void;
  username: string | null;
  lastSignIn: string | null;
  discordId: string | null;
  discordUsername: string | null;
  kickId: string | null;
  kickUsername: string | null;
  onEditProfile: () => void;
  onRedeem: (amount: number) => void;
  onSignOut: () => void;
}

const FOCUSABLE = 'a[href], button:not([disabled]), input:not([disabled]), select, textarea, [tabindex]:not([tabindex="-1"])';

export function AccountDrawer({
  open, onClose, username, lastSignIn, discordId, discordUsername, kickId, kickUsername,
  onEditProfile, onRedeem, onSignOut,
}: AccountDrawerProps) {
  const panelRef = useRef<HTMLDivElement>(null);
  const closeRef = useRef<HTMLButtonElement>(null);

  // Focus the close button on open; give focus back to whatever opened the drawer on close.
  useEffect(() => {
    if (!open) return;
    const opener = document.activeElement as HTMLElement | null;
    closeRef.current?.focus();
    return () => { opener?.focus?.(); };
  }, [open]);

  // Escape closes the drawer even if focus has drifted to <body>.
  useEffect(() => {
    if (!open) return;
    const onDocKey = (e: globalThis.KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    document.addEventListener('keydown', onDocKey);
    return () => document.removeEventListener('keydown', onDocKey);
  }, [open, onClose]);

  if (!open) return null;

  const onKeyDown = (e: KeyboardEvent<HTMLDivElement>) => {
    if (e.key !== 'Tab') return;
    const nodes = panelRef.current?.querySelectorAll<HTMLElement>(FOCUSABLE);
    if (!nodes || nodes.length === 0) return;
    const first = nodes[0];
    const last = nodes[nodes.length - 1];
    if (e.shiftKey && document.activeElement === first) {
      e.preventDefault();
      last.focus();
    } else if (!e.shiftKey && document.activeElement === last) {
      e.preventDefault();
      first.focus();
    }
  };

  return (
    <div className="g-accOv" onMouseDown={e => { if (e.target === e.currentTarget) onClose(); }} onKeyDown={onKeyDown}>
      <div ref={panelRef} className="g-acc" role="dialog" aria-modal="true" aria-labelledby="g-acc-title">
        <div className="g-phead">
          <span id="g-acc-title">ACCOUNT</span>
          <button ref={closeRef} type="button" className="g-close" onClick={onClose}>CLOSE</button>
        </div>

        <div className="g-accSec">
          <h3>CODENAME</h3>
          <div className="g-accname">{username || 'Unnamed rebel'}</div>
          {lastSignIn && (
            <p className="text-ash-dim text-sm mt-1">Last sign-in: {new Date(lastSignIn).toLocaleDateString()}</p>
          )}
          <button
            type="button"
            className="g-btn alt"
            style={{ marginTop: 10 }}
            onClick={() => { sfx.click(); onEditProfile(); }}
            onMouseEnter={() => sfx.hover()}
          >
            [ EDIT_PROFILE_TERMINAL ]
          </button>
        </div>

        <div className="g-accSec">
          <h3>LINKED ACCOUNTS</h3>
          <AccountLinks
            discordId={discordId}
            discordUsername={discordUsername}
            kickId={kickId}
            kickUsername={kickUsername}
          />
        </div>

        <div className="g-accSec">
          <h3>SUPPLY DROP CODES</h3>
          <CodeRedemption onRedeem={onRedeem} />
        </div>

        <div className="g-accSec g-acclinks">
          <p>
            Join our{' '}
            <a href="https://discord.com/invite/uqkvuMDTkf" target="_blank" rel="noopener noreferrer">discord community</a>
            {' '}for codes.
          </p>
          <p>
            by Aika Ioka, version 2.0 &mdash;{' '}
            <a href="https://aikavrdj.com" target="_blank" rel="noopener noreferrer">aikavrdj.com</a>
            {' | '}
            <a href="https://aikavrdj.com/pages/donate" target="_blank" rel="noopener noreferrer">donate</a>
          </p>
        </div>

        <div className="g-accSec">
          <button type="button" className="g-signout" onClick={() => { sfx.click(); onSignOut(); }}>
            Sign Out
          </button>
        </div>
      </div>
    </div>
  );
}
