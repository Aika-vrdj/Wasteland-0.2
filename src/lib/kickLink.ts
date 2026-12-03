// The real Kick link flow (PKCE redirect to Kick's OAuth screen). Used by AccountLinks and the
// Exchange tab. The return leg is handled by the kick-callback effect in App.tsx.

// These come from your deployment env, not hardcoded, since the redirect
// URI and client id differ between local dev and production.
const KICK_CLIENT_ID = import.meta.env.VITE_KICK_CLIENT_ID as string;
const KICK_REDIRECT_URI = import.meta.env.VITE_KICK_REDIRECT_URI as string;

function base64UrlEncode(bytes: Uint8Array) {
  let str = '';
  for (const b of bytes) str += String.fromCharCode(b);
  return btoa(str).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

async function generatePkcePair() {
  const verifierBytes = crypto.getRandomValues(new Uint8Array(32));
  const verifier = base64UrlEncode(verifierBytes);
  const digestBuffer = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier));
  const challenge = base64UrlEncode(new Uint8Array(digestBuffer));
  return { verifier, challenge };
}

/** Starts the Kick OAuth redirect. Resolves only if the redirect could not be started (it throws then);
 *  on success the browser navigates away. `returnTab` is remembered so the player lands back on that tab. */
export async function startKickLink(returnTab?: string): Promise<void> {
  const { verifier, challenge } = await generatePkcePair();
  const state = crypto.randomUUID();
  // Read back after the redirect completes — see the kick-callback
  // handling in App.tsx's mount effect.
  sessionStorage.setItem('kick_pkce_verifier', verifier);
  sessionStorage.setItem('kick_oauth_state', state);
  if (returnTab) sessionStorage.setItem('rw_return_tab', returnTab);

  const params = new URLSearchParams({
    client_id: KICK_CLIENT_ID,
    redirect_uri: KICK_REDIRECT_URI,
    response_type: 'code',
    scope: 'user:read',
    code_challenge: challenge,
    code_challenge_method: 'S256',
    state
  });

  window.location.href = `https://id.kick.com/oauth/authorize?${params.toString()}`;
}
