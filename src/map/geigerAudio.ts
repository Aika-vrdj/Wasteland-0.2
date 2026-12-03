// Geiger/metal-detector beeps for the SCRAPTRAK probe (ported from the mockup).
// Own AudioContext, created lazily from a user gesture (unlock()), so nothing makes a sound
// or touches audio before the player turns sound on. Default is OFF (see readSoundPref).

const PREF_KEY = 'rw_map_sound';

export function readSoundPref(): boolean {
  try { return window.localStorage.getItem(PREF_KEY) === '1'; } catch { return false; }
}
export function writeSoundPref(on: boolean): void {
  try { window.localStorage.setItem(PREF_KEY, on ? '1' : '0'); } catch { /* storage blocked: stays session-only */ }
}

interface Bus { ctx: AudioContext; master: GainNode; bus: BiquadFilterNode; noise: AudioBuffer }
let bus: Bus | null = null;

/** Create/resume the audio context. Call from a pointer/keyboard handler. Returns true if audio is running. */
export function unlock(): boolean {
  if (typeof window === 'undefined') return false;
  if (!bus) {
    const Ctor: typeof AudioContext | undefined = window.AudioContext ?? (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
    if (!Ctor) return false;
    const ctx = new Ctor();
    const master = ctx.createGain();
    master.gain.value = 0.45;
    const comp = ctx.createDynamicsCompressor(); // soft limiter so fast beeps never spike
    comp.threshold.value = -20; comp.knee.value = 20; comp.ratio.value = 6; comp.attack.value = 0.003; comp.release.value = 0.12;
    master.connect(comp);
    comp.connect(ctx.destination);
    const lp = ctx.createBiquadFilter(); // warm, not screechy
    lp.type = 'lowpass'; lp.frequency.value = 1500; lp.Q.value = 0.8;
    lp.connect(master);
    const len = Math.floor(ctx.sampleRate * 0.09);
    const noise = ctx.createBuffer(1, len, ctx.sampleRate);
    const d = noise.getChannelData(0);
    for (let i = 0; i < len; i++) d[i] = (Math.random() * 2 - 1) * Math.exp(-i / (ctx.sampleRate * 0.025));
    bus = { ctx, master, bus: lp, noise };
  }
  if (bus.ctx.state === 'suspended') void bus.ctx.resume();
  return bus.ctx.state === 'running';
}

/** True once the browser lets us play (after a gesture). */
export function isAudible(): boolean {
  return !!bus && bus.ctx.state === 'running';
}

function voice(type: OscillatorType, vol: number, dur: number, shape: (o: OscillatorNode, t0: number) => void, toBus = true): void {
  if (!bus || bus.ctx.state !== 'running') return;
  const { ctx } = bus;
  const t0 = ctx.currentTime;
  const o = ctx.createOscillator();
  const g = ctx.createGain();
  o.type = type;
  shape(o, t0);
  g.gain.setValueAtTime(0.0001, t0);
  g.gain.linearRampToValueAtTime(vol, t0 + 0.01);
  g.gain.exponentialRampToValueAtTime(0.0001, t0 + dur);
  o.connect(g);
  g.connect(toBus ? bus.bus : bus.master);
  o.start(t0);
  o.stop(t0 + dur + 0.02);
  o.onended = () => g.disconnect();
}

/** One soft blip, pitch and length depend on heat 0..5. */
export function beep(h: number): void {
  const f = 720 + h * 32;
  const dur = 0.058 - 0.016 * (h / 5);
  voice(h >= 3 ? 'triangle' : 'sine', 0.3 + 0.03 * h, dur, (o, t0) => {
    o.frequency.setValueAtTime(f, t0);
    o.frequency.linearRampToValueAtTime(f * 1.02, t0 + dur);
  });
}

/** Mystery signal: slow two-tone warble. */
export function warble(): void {
  voice('triangle', 0.26, 0.32, (o, t0) => {
    o.frequency.setValueAtTime(620, t0);
    o.frequency.setValueAtTime(930, t0 + 0.07);
    o.frequency.setValueAtTime(620, t0 + 0.14);
    o.frequency.setValueAtTime(930, t0 + 0.21);
  });
}

/** Closed zone: low dull tone, every third one followed by a short burst of static. */
export function deadTone(withStatic: boolean): void {
  voice('triangle', 0.26, 0.3, o => { o.frequency.value = 130; });
  if (withStatic && bus && bus.ctx.state === 'running') {
    const { ctx, noise, master } = bus;
    const s = ctx.createBufferSource();
    const sg = ctx.createGain();
    s.buffer = noise;
    sg.gain.value = 0.12;
    s.connect(sg);
    sg.connect(master);
    s.start(ctx.currentTime + 0.34);
  }
}

/** Rising tone under the sweep animation. */
export function sweepTone(seconds: number): void {
  voice('triangle', 0.08, seconds, (o, t0) => {
    o.frequency.setValueAtTime(140, t0);
    o.frequency.exponentialRampToValueAtTime(520, t0 + seconds);
  }, false);
}
