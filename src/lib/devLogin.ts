// Local-test-only one-click login. Everything is gated on import.meta.env.DEV so
// a production build (vite build) folds this to constants and drops the branch.

const LIVE_HOST = 'twyfuamtvdbtbnvbalbe.supabase.co';

function isLiveHost(url: unknown): boolean {
  try {
    return new URL(String(url)).hostname === LIVE_HOST;
  } catch {
    return true; // unparseable URL: fail closed
  }
}

export function getDevLoginCreds(): { email: string; password: string } | null {
  if (!import.meta.env.DEV) return null;
  if (isLiveHost(import.meta.env.VITE_SUPABASE_URL)) return null;
  const email = import.meta.env.VITE_DEV_LOGIN_EMAIL;
  const password = import.meta.env.VITE_DEV_LOGIN_PASSWORD;
  if (!email || !password) return null;
  return { email, password };
}

export const devLoginEnabled: boolean = import.meta.env.DEV ? getDevLoginCreds() !== null : false;
