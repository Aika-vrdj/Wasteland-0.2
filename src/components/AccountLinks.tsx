import { useState } from 'react';
import { Link2, CheckCircle2 } from 'lucide-react';
import { supabase } from '../lib/supabase';
import { sfx } from '../lib/sfx';
import { startKickLink } from '../lib/kickLink';

interface AccountLinksProps {
  discordId: string | null;
  discordUsername: string | null;
  kickId: string | null;
  kickUsername: string | null;
}

export function AccountLinks({ discordUsername, kickUsername }: AccountLinksProps) {
  const [linkingKick, setLinkingKick] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const handleConnectDiscord = async () => {
    sfx.click();
    setError(null);
    // Supabase handles the whole OAuth dance and redirects the browser to
    // Discord and back. There's nothing for us to verify — Supabase already
    // did that — App.tsx's identity-sync effect picks up the result on return.
    const { error } = await supabase.auth.linkIdentity({
      provider: 'discord',
      options: { redirectTo: window.location.origin + window.location.pathname }
    });
    if (error) setError(error.message);
  };

  const handleConnectKick = async () => {
    sfx.click();
    setError(null);
    setLinkingKick(true);
    try {
      await startKickLink(new URLSearchParams(window.location.search).get('tab') ?? undefined);
    } catch (err) {
      setLinkingKick(false);
      setError('Could not start Kick connect flow');
    }
  };

  return (
    <div className="terminal-border bg-void p-6 rounded">
      <div className="flex items-center gap-2 mb-4">
        <Link2 className="text-ash" />
        <h2 className="text-xl font-bold text-ash">LINKED ACCOUNTS</h2>
      </div>

      <div className="flex items-center justify-between py-2 border-b border-ash-dim/20">
        <span className="text-ash/80">Discord</span>
        {discordUsername ? (
          <span className="flex items-center gap-1 text-gold text-sm">
            <CheckCircle2 size={16} /> {discordUsername}
          </span>
        ) : (
          <button onClick={handleConnectDiscord} onMouseEnter={() => sfx.hover()} className="terminal-button px-3 py-1 rounded text-sm">
            Connect
          </button>
        )}
      </div>

      <div className="flex items-center justify-between py-2">
        <span className="text-ash/80">Kick</span>
        {kickUsername ? (
          <span className="flex items-center gap-1 text-gold text-sm">
            <CheckCircle2 size={16} /> {kickUsername}
          </span>
        ) : (
          <button
            onClick={handleConnectKick}
            onMouseEnter={() => sfx.hover()}
            disabled={linkingKick}
            className="terminal-button px-3 py-1 rounded text-sm"
          >
            {linkingKick ? 'Redirecting...' : 'Connect'}
          </button>
        )}
      </div>

      {error && <p className="mt-3 text-ember text-sm font-mono">{error}</p>}
    </div>
  );
}
