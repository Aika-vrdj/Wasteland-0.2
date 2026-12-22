import { useCallback, useEffect, useRef, useState } from 'react';
import type { Session } from '@supabase/supabase-js';
import { SectorMap } from './components/SectorMap';
import { StashPanel } from './components/StashPanel';
import { ExchangePanel } from './components/ExchangePanel';
import { LeaderboardPanel } from './components/LeaderboardPanel';
import { GameHeader } from './components/GameHeader';
import { GameTabs, TabId, isTabId } from './components/GameTabs';
import { AccountDrawer } from './components/AccountDrawer';
import { AdBanner } from './components/AdBanner';
import { Auth } from './components/Auth';
import { WastelandWorld, nudgeWorld } from './components/WastelandWorld';
import { UserSetupModal } from './components/UserSetupModal';
import { LaunchEvents } from './components/LaunchEvents';
import { supabase } from './lib/supabase';
import { mergeInventory } from './lib/inventory';
import { Collectible, InventoryItem, PlayerStats } from './types';

// Camera nudge per tab (camera units, ~1 = 5% of viewport width; +x looks right, -y looks up).
// MAP rests, STASH drifts right, EXCHANGE drifts left, LEADERBOARD tilts gently up/back.
const TAB_NUDGE: Record<TabId, [number, number]> = {
  map: [0, 0],
  stash: [1.2, 0],
  exchange: [-1.2, 0],
  leaderboard: [0, -0.8],
};

function readInitialTab(): TabId {
  try {
    const params = new URLSearchParams(window.location.search);
    const t = params.get('tab');
    if (isTabId(t)) return t;
    // Coming back from Kick's OAuth screen: land on the tab the link flow started from.
    if (params.get('code') && params.get('state')) {
      const r = sessionStorage.getItem('rw_return_tab');
      if (isTabId(r)) return r;
    }
  } catch {
    // storage / URL access can fail in odd embeds; fall through to the default tab
  }
  return 'map';
}

function tabQuery(tab: TabId): string {
  return tab === 'map' ? '' : `?tab=${tab}`;
}

export default function App() {
  const [session, setSession] = useState<Session | null>(null);
  const [recovering, setRecovering] = useState(false);
  const [rebelPoints, setRebelPoints] = useState(100);
  const [playerLoaded, setPlayerLoaded] = useState(false); // header/exchange show "—" until the player row has loaded once
  const [inventory, setInventory] = useState<InventoryItem[]>([]);
  const [inventoryLoaded, setInventoryLoaded] = useState(false); // until then nothing may count as "not owned"
  const [lastSignIn, setLastSignIn] = useState<string | null>(null);
  const [discordId, setDiscordId] = useState<string | null>(null);
  const [discordUsername, setDiscordUsername] = useState<string | null>(null);
  const [kickId, setKickId] = useState<string | null>(null);
  const [kickUsername, setKickUsername] = useState<string | null>(null);

  // --- ESTADOS PARA EL PERFIL ---
  const [showSetup, setShowSetup] = useState(false);
  const [fullPlayerData, setFullPlayerData] = useState<any>(null);
  const [accountOpen, setAccountOpen] = useState(false);

  // --- TABS (selected tab lives in ?tab= so it survives a reload) ---
  const [tab, setTab] = useState<TabId>(readInitialTab);
  const [visited, setVisited] = useState<Set<TabId>>(() => new Set<TabId>(['map', 'stash']));
  const tabRef = useRef<TabId>(tab);
  tabRef.current = tab;

  const [stats, setStats] = useState<PlayerStats>({
    level: 1,
    xp: 0,
    xpNeeded: 100
  });

  const selectTab = useCallback((next: TabId) => {
    setTab(next);
    setVisited(v => (v.has(next) ? v : new Set<TabId>(v).add(next)));
  }, []);

  // A deep-linked tab (e.g. ?tab=leaderboard) has to be mounted too.
  useEffect(() => {
    setVisited(v => (v.has(tab) ? v : new Set<TabId>(v).add(tab)));
    try { sessionStorage.removeItem('rw_return_tab'); } catch { /* ignore */ }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  useEffect(() => {
    const url = new URL(window.location.href);
    if (tab === 'map') url.searchParams.delete('tab');
    else url.searchParams.set('tab', tab);
    window.history.replaceState(window.history.state, '', url.pathname + url.search + url.hash);
  }, [tab]);

  useEffect(() => {
    const [dx, dy] = session ? TAB_NUDGE[tab] : TAB_NUDGE.map;
    nudgeWorld(dx, dy);
  }, [tab, session]);

  // Logged out: forget the previous account's numbers so a second login never flashes them.
  useEffect(() => {
    if (session) return;
    setPlayerLoaded(false);
    setRebelPoints(100);
    setStats({ level: 1, xp: 0, xpNeeded: 100 });
    setInventory([]);
    setInventoryLoaded(false);
    setDiscordId(null);
    setDiscordUsername(null);
    setKickId(null);
    setKickUsername(null);
    setFullPlayerData(null);
  }, [session]);

  const handleSignOut = async () => {
    const { error } = await supabase.auth.signOut();
    if (error) {
      console.error('Error signing out:', error.message);
    } else {
      setAccountOpen(false);
      setSession(null);
      console.log('Signed out successfully');
    }
  };

  useEffect(() => {
    supabase.auth.getSession().then(({ data: { session } }) => {
      setSession(session);
    });

    const {
      data: { subscription },
    } = supabase.auth.onAuthStateChange((event, session) => {
      if (event === 'PASSWORD_RECOVERY') setRecovering(true);
      setSession(session);
    });

    return () => subscription.unsubscribe();
  }, []);

  // Función para recargar datos (la sacamos para poder usarla tras el update del modal)
  const loadPlayerData = async () => {
    if (!session?.user?.id) return;

    try {
      const { data: playerData } = await supabase
        .from('players')
        .select('*')
        .eq('id', session.user.id)
        .single();

      if (playerData) {
        setFullPlayerData(playerData); // Guardamos todo para el modal
        setRebelPoints(playerData.rebel_points);
        setPlayerLoaded(true);
        setStats({
          level: playerData.level,
          xp: playerData.xp,
          xpNeeded: playerData.level * 100
        });
        setLastSignIn(playerData.last_sign_in);
        setDiscordId(playerData.discord_id);
        setDiscordUsername(playerData.discord_username);
        setKickId(playerData.kick_id);
        setKickUsername(playerData.kick_username);

        // --- LÓGICA DE ACTIVACIÓN DEL POPUP ---
        // Si no tiene username, obligamos a que abra la terminal de identidad
        if (!playerData.username) {
          setShowSetup(true);
        }
      }

      await loadInventory();
    } catch (error) {
      console.error('Error loading player data:', error);
    }
  };

  const loadInventory = async () => {
    if (!session?.user?.id) return;
    const { data: inventoryData, error: inventoryError } = await supabase
      .from('player_inventory')
      .select(`
        quantity,
        acquired_at,
        collectible:collectible_id (
          id,
          name,
          description,
          image_url,
          rarity,
          type
        )
      `)
      .eq('player_id', session.user.id);

    if (inventoryError) {
      // Keep whatever is on screen (including optimistic values); nothing scary for the player.
      console.error('Error loading inventory:', inventoryError.message);
      return;
    }

    if (inventoryData) {
      const items = inventoryData.map((item: any) => ({
        collectible: item.collectible,
        quantity: item.quantity,
        acquiredAt: new Date(item.acquired_at)
      }));
      // The live DB has some duplicate (player_id, collectible_id) rows: merge them here so
      // local state only ever holds one entry per collectible.
      setInventory(mergeInventory(items));
      setInventoryLoaded(true);
    }
  };

  const touchedSignIn = useRef(false);
  useEffect(() => {
    loadPlayerData().then(() => {
      // Once per page load, after the player row (and its old last_sign_in) has been read.
      // The function only exists after a DB migration: errors are ignored silently.
      if (!session?.user?.id || touchedSignIn.current) return;
      touchedSignIn.current = true;
      supabase.rpc('wasteland_touch_last_sign_in').then(() => undefined, () => undefined);
    });
  }, [session]);

  // If the browser just came back from a Discord linkIdentity() redirect,
  // Supabase has already created the verified identity — this just copies
  // it onto the player row via the server-side RPC (never trusts the
  // client for the actual Discord id/username).
  useEffect(() => {
    if (!session?.user?.id || discordUsername) return;

    supabase.auth.getUserIdentities().then(({ data }) => {
      const hasDiscord = data?.identities?.some(i => i.provider === 'discord');
      if (!hasDiscord) return;

      supabase.rpc('sync_discord_identity').then(({ data: result, error }) => {
        if (error) {
          console.error('Error syncing Discord identity:', error.message);
          return;
        }
        if (result?.success) {
          setDiscordId(result.discord_id);
          setDiscordUsername(result.discord_username);
        }
      });
    });
  }, [session, discordId]);

  // Handles the redirect back from Kick's OAuth screen. The actual token
  // exchange happens on Cerebro (needs the client secret, can't live in
  // the browser) — this just forwards the code/verifier and reflects
  // whatever Cerebro reports back.
  useEffect(() => {
    const url = new URL(window.location.href);
    const code = url.searchParams.get('code');
    const state = url.searchParams.get('state');
    if (!code || !state || !session?.access_token) return;

    const expectedState = sessionStorage.getItem('kick_oauth_state');
    const verifier = sessionStorage.getItem('kick_pkce_verifier');
    sessionStorage.removeItem('kick_oauth_state');
    sessionStorage.removeItem('kick_pkce_verifier');

    // Always strip the OAuth params from the URL, success or not, so a
    // refresh doesn't replay a used code. (The selected tab is kept.)
    window.history.replaceState({}, '', window.location.pathname + tabQuery(tabRef.current));

    if (state !== expectedState || !verifier) {
      console.error('Kick OAuth state mismatch — ignoring callback');
      return;
    }

    fetch(`${import.meta.env.VITE_SUPABASE_URL}/functions/v1/kick-link`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${session.access_token}`
      },
      body: JSON.stringify({ code, code_verifier: verifier })
    })
      .then(res => res.json())
      .then(result => {
        if (result?.success) {
          setKickId(result.kick_id);
          setKickUsername(result.kick_username);
        } else {
          console.error('Error linking Kick account:', result?.error);
        }
      })
      .catch(err => console.error('Error linking Kick account:', err));
  }, [session]);

  const handleCodeRedeem = (amount: number) => {
    setRebelPoints(current => current + amount);
  };

  // perform_gacha_roll() already did everything server-side: validated the
  // cost, rolled the rarity/item, updated rebel_points/xp/level, and wrote
  // the inventory row. This just reflects that result into local state —
  // it never computes or trusts a client-side outcome.
  const handleGachaRollResult = (result: {
    success: boolean;
    error?: string;
    item?: Collectible;
    new_rebel_points?: number;
    new_level?: number;
    new_xp?: number;
  }) => {
    if (!result.success) return;

    // Only apply values that really are numbers. If anything is missing (or the roll came back
    // without an item), re-read the player row and inventory from the server instead of guessing.
    const { new_rebel_points: rp, new_level: level, new_xp: xp } = result;
    const item = result.item;
    let incomplete = !item;

    if (typeof rp === 'number') setRebelPoints(rp);
    else incomplete = true;

    if (typeof level === 'number' && typeof xp === 'number') {
      setStats({ level, xp, xpNeeded: level * 100 });
    } else {
      incomplete = true;
    }

    if (item) {
      setInventory(current => {
        const existing = current.find(i => i.collectible.id === item.id);
        if (existing) {
          return current.map(i =>
            i.collectible.id === item.id
              ? { ...i, quantity: i.quantity + 1 }
              : i
          );
        }
        return [...current, {
          collectible: item,
          quantity: 1,
          acquiredAt: new Date()
        }];
      });
    }

    // loadPlayerData() also reloads the inventory (it ends with loadInventory()).
    if (incomplete) loadPlayerData().catch(err => console.error('Error refreshing after roll:', err));
  };

  // sell_collectible() already validated ownership and looked up the real
  // payout server-side. This just reflects the result.
  // remaining_quantity is NOT trusted for the stack: the RPCs touch one arbitrary row when the DB
  // holds duplicate (player, collectible) rows, so the inventory is re-fetched and merged instead.
  const handleSellResult = (collectibleId: string, result: {
    success: boolean;
    error?: string;
    rp_gained?: number;
    new_rebel_points?: number;
    remaining_quantity?: number;
    units_sold?: number;
  }) => {
    if (!result.success) {
      console.error('Error selling item:', result.error);
      return;
    }

    if (typeof result.new_rebel_points === 'number' && Number.isFinite(result.new_rebel_points)) {
      setRebelPoints(result.new_rebel_points);
    } else {
      loadPlayerData().catch(err => console.error('Error refreshing after sell:', err));
    }

    // Optimistic delta (qty - units_sold, stack removed at <= 0), then reconcile with a re-fetch.
    const sold = result.units_sold ?? 0;
    if (sold > 0) {
      setInventory(current =>
        current.flatMap(i => {
          if (i.collectible.id !== collectibleId) return [i];
          const q = i.quantity - sold;
          return q > 0 ? [{ ...i, quantity: q }] : [];
        })
      );
    }
    loadInventory().catch(err => console.error('Error reloading inventory:', err));
  };

  // wasteland_sell_all_extras(): the server did the selling; just reflect RP and re-fetch the stash.
  const handleSellExtrasResult = (newRebelPoints: number) => {
    setRebelPoints(newRebelPoints);
    loadInventory().catch(err => console.error('Error reloading inventory:', err));
  };

  const closeAccount = useCallback(() => setAccountOpen(false), []);

  if (recovering) {
    return (
      <>
        <WastelandWorld />
        <Auth key="reset" initialMode="reset-password" onDone={() => setRecovering(false)} />
      </>
    );
  }

  if (!session) {
    return (
      <>
        <WastelandWorld />
        <Auth />
      </>
    );
  }

  const panelProps = (id: TabId) => ({
    id: `g-panel-${id}`,
    role: 'tabpanel' as const,
    'aria-labelledby': `g-tab-${id}`,
    tabIndex: -1,
    hidden: tab !== id,
    className: 'g-panelwrap',
  });

  // WastelandWorld is always the first child, so React keeps it mounted across login/logout
  return (
    <>
    <WastelandWorld />
    <div className="g-ui">
      {/* --- EL POPUP DE IDENTIFICACIÓN ---
          key: remount whenever it opens (or the stored codename changes) so the field starts from the current username */}
      <UserSetupModal
        key={showSetup ? `open-${fullPlayerData?.username ?? ''}` : 'closed'}
        isOpen={showSetup}
        onClose={() => setShowSetup(false)}
        initialData={fullPlayerData}
        onUpdate={loadPlayerData} // Recargamos datos al guardar
      />

      {/* Launch raid report, then the launch gift. Silent when the RPCs are missing; waits for the codename popup. */}
      <LaunchEvents
        playerId={session?.user?.id ?? null}
        loaded={playerLoaded && !showSetup}
        onGoMap={() => selectTab('map')}
        onInventoryChange={() => { void loadInventory(); }}
      />

      <GameHeader
        rebelPoints={rebelPoints}
        stats={stats}
        username={fullPlayerData?.username ?? null}
        accountOpen={accountOpen}
        loaded={playerLoaded}
        onOpenAccount={() => setAccountOpen(true)}
      />

      <main>
        <GameTabs tab={tab} onChange={selectTab} exchangeLocked={!(kickId && discordId)} />

        <div {...panelProps('map')}>
          {/* Stage 3b sector map (server-decided, sweeps through wasteland_sweep). GachaSystem.tsx is kept but no longer mounted. */}
          <SectorMap
            rebelPoints={rebelPoints}
            onRollResult={handleGachaRollResult}
            onSweepUncertain={() => { void loadPlayerData(); }}
            active={tab === 'map'}
            linked={Boolean(kickId && discordId)}
            playerLoaded={playerLoaded && inventoryLoaded}
            inventory={inventory}
            onOpenAccount={() => setAccountOpen(true)}
          />
        </div>

        <div {...panelProps('stash')}>
          <StashPanel items={inventory} itemsLoaded={inventoryLoaded} onSellResult={handleSellResult} onSellExtrasResult={handleSellExtrasResult} active={tab === 'stash'} />
        </div>

        <div {...panelProps('exchange')}>
          {visited.has('exchange') && (
            <ExchangePanel
              kickId={kickId}
              kickUsername={kickUsername}
              discordId={discordId}
              rebelPoints={rebelPoints}
              playerLoaded={playerLoaded}
              active={tab === 'exchange'}
              onRpChange={setRebelPoints}
              onRefresh={() => { void loadPlayerData(); }}
              onOpenAccount={() => setAccountOpen(true)}
              onGoMap={() => selectTab('map')}
            />
          )}
        </div>

        <div {...panelProps('leaderboard')}>
          {visited.has('leaderboard') && (
            <LeaderboardPanel active={tab === 'leaderboard'} playerId={session.user?.id ?? null} />
          )}
        </div>

        <div className="g-adwrap">
          <AdBanner />
        </div>
      </main>

      <AccountDrawer
        open={accountOpen}
        onClose={closeAccount}
        username={fullPlayerData?.username ?? null}
        lastSignIn={lastSignIn}
        discordId={discordId}
        discordUsername={discordUsername}
        kickId={kickId}
        kickUsername={kickUsername}
        onEditProfile={() => { setAccountOpen(false); setShowSetup(true); }}
        onRedeem={handleCodeRedeem}
        onSignOut={handleSignOut}
      />
    </div>
    </>
  );
}
