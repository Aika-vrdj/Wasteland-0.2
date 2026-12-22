import React, { useState } from 'react';
import { Lock, Mail, ArrowRight } from 'lucide-react';
import { FaDiscord } from 'react-icons/fa'; // Import Discord icon
import { supabase } from '../lib/supabase';
import { devLoginEnabled, getDevLoginCreds } from '../lib/devLogin';
import { LN } from '../landing/names';
import { SignalAika } from './SignalAika';
import '../landing.css';

type AuthMode = 'login' | 'email-login' | 'forgot-password' | 'reset-password';

// block-letter WASTELAND (decoration; the real heading is the hidden h1)
const WASTELAND = `██╗    ██╗ █████╗ ███████╗████████╗███████╗██╗      █████╗ ███╗   ██╗██████╗
██║    ██║██╔══██╗██╔════╝╚══██╔══╝██╔════╝██║     ██╔══██╗████╗  ██║██╔══██╗
██║ █╗ ██║███████║███████╗   ██║   █████╗  ██║     ███████║██╔██╗ ██║██║  ██║
██║███╗██║██╔══██║╚════██║   ██║   ██╔══╝  ██║     ██╔══██║██║╚██╗██║██║  ██║
╚███╔███╔╝██║  ██║███████║   ██║   ███████╗███████╗██║  ██║██║ ╚████║██████╔╝
 ╚══╝╚══╝ ╚═╝  ╚═╝╚══════╝   ╚═╝   ╚══════╝╚══════╝╚═╝  ╚═╝╚═╝  ╚═══╝╚═════╝ `;

export function Auth({ initialMode, onDone }: { initialMode?: AuthMode; onDone?: () => void } = {}) {
  const [mode, setMode] = useState<AuthMode>(initialMode ?? 'login');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [confirmPassword, setConfirmPassword] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [message, setMessage] = useState<string | null>(null);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    setError(null);
    setMessage(null);

    try {
      switch (mode) {
        case 'email-login':
          const { error: loginError } = await supabase.auth.signInWithPassword({
            email,
            password,
          });
          if (loginError) throw loginError;
          break;

        case 'forgot-password':
          const { error: resetError } = await supabase.auth.resetPasswordForEmail(email, {
            redirectTo: window.location.origin + '/',
          });
          if (resetError) throw resetError;
          setMessage('Password reset instructions have been sent to your email.');
          break;

        case 'reset-password':
          if (password !== confirmPassword) {
            setError('Passwords do not match');
            return;
          }
          const { error: updateError } = await supabase.auth.updateUser({
            password: password,
          });
          if (updateError) throw updateError;
          setMessage('Password has been reset successfully!');
          // show the message for 2 s, then drop into the game (no full reload, so the world keeps running)
          setTimeout(() => {
            if (onDone) onDone();
            else window.location.href = '/';
          }, 2000);
          break;
      }
    } catch (err: any) {
      setError(err.message);
    }
  };

  // Local test only; the success path is the same as normal login (auth state listener picks up the session).
  const handleDevLogin = async () => {
    if (!import.meta.env.DEV) return;
    const creds = getDevLoginCreds();
    if (!creds) return;
    setError(null);
    setMessage(null);
    try {
      const { error: devError } = await supabase.auth.signInWithPassword(creds);
      if (devError) throw devError;
    } catch (err: any) {
      setError(err.message);
    }
  };

  return (
    <div className="ln-page">
      <main className="ln-main">
        {/* first in the DOM: on phones she is on top; on desktop CSS puts her in the right column */}
        <div className="ln-art"><SignalAika /></div>

        <div className="ln-col">
          <header className="ln-head">
            <h1 className="sr">{LN.title}</h1>
            <div className="ln-rebel" aria-hidden="true">{LN.rebel}</div>
            <div className="ln-art-title">
              <pre className="ln-pre" aria-hidden="true">{WASTELAND}</pre>
            </div>
            <div className="ln-by">
              <span>{LN.by}</span>
              <img src="/art/aika-logo.svg" alt={LN.logoAlt} width={96} height={24} />
            </div>
            <p className="ln-tag">{LN.tagline}</p>
            <p className="ln-sub">{LN.sub}</p>
          </header>

          {/* Authentication Section */}
          <section className="g-panel ln-panel">
            <h2>
              {(mode === 'login' || mode === 'email-login') && LN.headLogin}
              {mode === 'forgot-password' && LN.headForgot}
              {mode === 'reset-password' && LN.headReset}
            </h2>

            {mode === 'login' && (
              <div>
                {error && (
                  <div className="ln-error" role="alert">
                    {LN.errorPrefix}{error}
                  </div>
                )}
                <button
                  type="button"
                  onClick={async () => {
                    setError(null);
                    const { error } = await supabase.auth.signInWithOAuth({ provider: 'discord' });
                    if (error) setError(error.message);
                  }}
                  className="ln-btn ln-discord"
                >
                  <FaDiscord size={22} aria-hidden="true" />
                  {LN.discord}
                </button>
              </div>
            )}

            {mode !== 'login' && (
              <form onSubmit={handleSubmit} className="ln-form">
                {mode === 'email-login' && (
                  <p className="ln-note">{LN.linkNote}</p>
                )}

                {mode !== 'reset-password' && (
                  <div>
                    <label className="ln-label" htmlFor="ln-email">
                      <Mail size={16} aria-hidden="true" />
                      <span>{LN.email}</span>
                    </label>
                    <input
                      id="ln-email"
                      type="email"
                      autoComplete="email"
                      value={email}
                      onChange={(e) => setEmail(e.target.value)}
                      className="ln-input"
                      required
                    />
                  </div>
                )}

                {mode !== 'forgot-password' && (
                  <div>
                    <label className="ln-label" htmlFor="ln-password">
                      <Lock size={16} aria-hidden="true" />
                      <span>{LN.password}</span>
                    </label>
                    <input
                      id="ln-password"
                      type="password"
                      autoComplete={mode === 'reset-password' ? 'new-password' : 'current-password'}
                      value={password}
                      onChange={(e) => setPassword(e.target.value)}
                      className="ln-input"
                      required
                    />
                  </div>
                )}

                {mode === 'reset-password' && (
                  <div>
                    <label className="ln-label" htmlFor="ln-confirm">
                      <Lock size={16} aria-hidden="true" />
                      <span>{LN.confirm}</span>
                    </label>
                    <input
                      id="ln-confirm"
                      type="password"
                      autoComplete="new-password"
                      value={confirmPassword}
                      onChange={(e) => setConfirmPassword(e.target.value)}
                      className="ln-input"
                      required
                    />
                  </div>
                )}

                {error && (
                  <div className="ln-error" role="alert">
                    {LN.errorPrefix}{error}
                  </div>
                )}

                {message && (
                  <div className="ln-msg" role="status">
                    {message}
                  </div>
                )}

                <button type="submit" className="ln-btn ln-submit">
                  <ArrowRight size={16} aria-hidden="true" />
                  {mode === 'email-login' && LN.submitEmail}
                  {mode === 'forgot-password' && LN.submitForgot}
                  {mode === 'reset-password' && LN.submitReset}
                </button>
              </form>
            )}

            <div className="ln-links">
              {mode === 'login' && (
                <button
                  type="button"
                  onClick={() => { setError(null); setMessage(null); setMode('email-login'); }}
                  className="ln-link"
                >
                  {LN.oldEmail}
                </button>
              )}
              {mode === 'email-login' && (
                <button
                  type="button"
                  onClick={() => { setError(null); setMessage(null); setMode('forgot-password'); }}
                  className="ln-link"
                >
                  {LN.forgot}
                </button>
              )}
              {mode !== 'login' && mode !== 'reset-password' && (
                <button
                  type="button"
                  onClick={() => { setError(null); setMessage(null); setMode('login'); }}
                  className="ln-link"
                >
                  {LN.back}
                </button>
              )}
            </div>

            {import.meta.env.DEV && devLoginEnabled && (
              <div className="ln-dev">
                <button type="button" onClick={handleDevLogin}>
                  DEV LOGIN (local test only)
                </button>
              </div>
            )}
          </section>

          <a className="ln-site" href={LN.siteUrl} target="_blank" rel="noopener noreferrer">{LN.site}</a>
        </div>
      </main>
    </div>
  );
}
