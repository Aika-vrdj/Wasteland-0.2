// @ts-nocheck
/*
  Painted parallax world, ported from mockups/sector-map.html (world stack only).
  Framework-free. mountWorld(container) builds the DOM, runs ONE rAF loop and returns
  { nudge, destroy }. Everything it creates (DOM, listeners, timers, rAF) is undone by destroy(),
  so mount -> destroy -> mount (React StrictMode) leaves exactly one world and one loop.
  The file is JS-style with @ts-nocheck on purpose: it is a near-verbatim port of the mockup's ES5 code.

  URL dev aids (dev build only; players always get their local clock): ?tod=golden|dusk|night|0..1   ?clock=1   ?atmo=0   ?fps=1   ?perf=1
*/

export interface WorldHandle {
  /** Shift the camera target (camera units, ~1 = 5% of viewport width). Absolute: nudge(0,0) returns to rest. */
  nudge(dx: number, dy: number): void;
  destroy(): void;
}

const ART_NAMES = ['sky', 'skyline', 'buildings', 'overpass', 'foreground'];

/* World CSS, scoped under .rw-world. Ready/fallback state classes live on the world root (not <html>). */
const CSS = `
.rw-world{position:absolute;inset:0;overflow:hidden;background:#000}
.rw-world *{box-sizing:border-box}
.rw-world .stack{position:absolute;inset:0;overflow:hidden}
.rw-world .layer{position:absolute;will-change:transform;pointer-events:none}
/* fallback (art failed / >8 s): plain dark gradient, no art needed */
.rw-world .rw-fb{position:absolute;inset:0;opacity:0;transition:opacity 1.4s ease;
  background:linear-gradient(180deg,#1a1420 0%,#3a2630 48%,#2a1c18 78%,#120F0D 100%)}
.rw-world.rw-fallback .rw-fb{opacity:1}
.rw-world.rw-ready .rw-fb{visibility:hidden;transition:visibility 0s linear 1.7s}
/* painted stack fades in from black once all art is loaded */
.rw-world .rw-paint{opacity:0;visibility:hidden;transition:opacity 1.6s ease,visibility 0s linear 1.6s;pointer-events:none}
.rw-world.rw-ready .rw-paint{opacity:1;visibility:visible;transition:opacity 1.6s ease,visibility 0s}
.rw-world .rw-dust{position:absolute;inset:0;width:100%;height:100%;pointer-events:none;opacity:0;transition:opacity 1.4s ease}
.rw-world.rw-ready .rw-dust,.rw-world.rw-fallback .rw-dust{opacity:1}
.rw-world .layer.pl{left:0;top:0;width:100%;height:100%;transform-origin:60% 60%;transform:translate3d(0,0,0) scale(var(--s,1.08))}
/* painted layer = image + ONE merged tint canvas (painting + dusk + night drawn together on tod change, shown only while tod != golden) */
.rw-world .pl .im,.rw-world .pl .tn{position:absolute;inset:0;width:100%;height:100%;display:block;background-repeat:no-repeat;background-size:cover;background-position:60% 100%;
  object-fit:cover;object-position:60% 100%}
.rw-world .pl .im{background-image:var(--img)}
.rw-world .pl .tn{display:none}
.rw-world .pl .anc{position:absolute;pointer-events:none}
@media (max-aspect-ratio:1/1){.rw-world .layer.pl{transform-origin:66% 60%}.rw-world .pl .im,.rw-world .pl .tn{background-position:66% 100%;object-position:66% 100%}}
.rw-world .rw-shafts{opacity:0}
.rw-world .rw-shafts canvas{position:absolute;inset:0;width:100%;height:100%;display:block}
.rw-world .rw-skybg,.rw-world .rw-skyfx{position:absolute;inset:0;width:100%;height:100%;display:block;opacity:0}
.rw-world .rw-atmo{position:absolute;inset:0;width:100%;height:100%;pointer-events:none}
.rw-world .fogL .fs{position:absolute;left:0;opacity:0;display:none;background-repeat:repeat-x}
.rw-world .win{position:absolute;border-radius:2px;opacity:0;will-change:opacity;
  background:radial-gradient(ellipse at 50% 50%,rgba(255,226,150,.95) 0%,rgba(255,170,70,.75) 45%,rgba(255,140,40,0) 100%)}
.rw-world .fireG{position:absolute;opacity:0;will-change:transform,opacity;border-radius:50%;
  background:radial-gradient(circle,rgba(255,190,100,.85) 0%,rgba(255,130,40,.45) 28%,rgba(255,100,20,.14) 58%,rgba(255,90,10,0) 100%)}
.rw-world .fireS{position:absolute;opacity:0;will-change:opacity;border-radius:50%;
  background:radial-gradient(ellipse,rgba(255,150,60,.35) 0%,rgba(255,120,30,.12) 50%,rgba(255,100,20,0) 100%)}
.rw-world .rw-vig{position:absolute;inset:0;pointer-events:none;background:radial-gradient(ellipse at 50% 45%,transparent 45%,rgba(8,5,3,.62) 100%)}
/* grain: ONE static pre-rendered alpha noise tile, normal blend, nudged by transform in steps */
.rw-world .rw-grain{position:absolute;inset:-60px;pointer-events:none;opacity:.07;will-change:transform;animation:rwGrain 1.4s steps(4) infinite;background-repeat:repeat}
.rw-world.rw-rm .rw-grain{animation:none}
@keyframes rwGrain{0%{transform:translate3d(0,0,0)}25%{transform:translate3d(-30px,20px,0)}50%{transform:translate3d(25px,-35px,0)}75%{transform:translate3d(-15px,-20px,0)}100%{transform:translate3d(0,0,0)}}
`;

export function mountWorld(container: HTMLElement): WorldHandle {
  /* ---------- DOM ---------- */
  Array.prototype.forEach.call(container.querySelectorAll('.rw-world'), function (e) { e.remove(); });   // defensive: never two worlds in one container
  var base = import.meta.env.BASE_URL || '/';
  var mqCoarse = matchMedia('(pointer: coarse)');
  function isSmall() { return mqCoarse.matches || innerWidth < 760; }     // touch / small screen
  var SMALL = isSmall(), small0 = SMALL;                                  // SMALL: re-checked on resize; small0 (fixed at mount) picks art size + particle pool sizes
  var artUrl = function (n) { return base + (small0 ? 'art/day-sm/' : 'art/day/') + 'day-' + n + '.webp'; };
  var root = document.createElement('div');
  root.className = 'rw-world';
  root.setAttribute('aria-hidden', 'true');
  root.innerHTML =
    '<style>' + CSS + '</style>' +
    '<div class="rw-fb"></div>' +
    '<div class="stack rw-paint">' +
    '<div class="layer pl" data-depth="0.05" data-scale="1.07" data-art="sky" style="--img:url(' + artUrl('sky') + ')"><b class="im"></b><canvas class="rw-skybg"></canvas><canvas class="rw-skyfx"></canvas></div>' +
    '<div class="layer pl" data-depth="0.15" data-scale="1.07" data-art="skyline" style="--img:url(' + artUrl('skyline') + ')"><b class="im"></b></div>' +
    '<div class="layer pl fogL" data-depth="0.22" data-scale="1.04" data-fog="0"></div>' +
    '<div class="layer pl fogL" data-depth="0.3" data-scale="1.04" data-fog="1"></div>' +
    '<div class="layer pl" data-depth="0.35" data-scale="1.08" data-art="buildings" style="--img:url(' + artUrl('buildings') + ')"><b class="im"></b><div class="anc" data-anc="buildings"></div></div>' +
    '<div class="layer pl fogL" data-depth="0.45" data-scale="1.05" data-fog="2"></div>' +
    '<div class="layer pl" data-depth="0.55" data-scale="1.09" data-art="overpass" style="--img:url(' + artUrl('overpass') + ')"><b class="im"></b><div class="anc" data-anc="overpass"></div></div>' +
    '<div class="layer pl rw-shafts" data-depth="0.5" data-scale="1.06"></div>' +
    '<canvas class="rw-atmo"></canvas>' +
    '<div class="layer pl" data-depth="1" data-scale="1.1" data-art="foreground" style="--img:url(' + artUrl('foreground') + ')"><b class="im"></b></div>' +
    '</div>' +
    '<canvas class="rw-dust"></canvas>' +
    '<div class="rw-vig"></div>' +
    '<div class="rw-grain"></div>';
  container.appendChild(root);

  /* Teardown state lives above the try so a failure midway through construction can still be cleaned up. */
  var dead = false, stopped = false, raf = 0, tFall = 0, tRs = 0;
  var off = [];                                                       // cleanup callbacks (listeners, extra DOM)
  var imgs = [];
  function on(target, type, fn, opts) { target.addEventListener(type, fn, opts); off.push(function () { target.removeEventListener(type, fn, opts); }); }
  function destroy() {
    if (dead) return;
    dead = true;
    cancelAnimationFrame(raf); clearTimeout(tFall); clearTimeout(tRs);
    imgs.forEach(function (im) { im.onload = null; im.onerror = null; im.src = ''; });   // abort pending downloads
    off.forEach(function (fn) { fn(); }); off.length = 0;
    root.remove();
  }
  try {

  /* ---------- helpers / environment ---------- */
  var $ = function (s) { return root.querySelector(s); };
  var clamp = function (v, a, b) { return Math.min(b, Math.max(a, v)); };
  var lerp = function (a, b, t) { return a + (b - a) * t; };
  function mulberry32(a) {
    return function () {
      a |= 0; a = a + 0x6D2B79F5 | 0;
      var t = Math.imul(a ^ a >>> 15, 1 | a);
      t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t;
      return ((t ^ t >>> 14) >>> 0) / 4294967296;
    };
  }
  var mqRM = matchMedia('(prefers-reduced-motion: reduce)');
  var RM = mqRM.matches;                                              // no camera sway / particle drift
  root.classList.toggle('rw-rm', RM);
  var qs = new URLSearchParams(location.search);
  var DEV = !!import.meta.env.DEV;                                    // ?fps=1 / ?perf=1 are dev-only
  var PERF = { layers: 1, tints: 1, skyBg: 1, skyFx: 1, fog: 1, atmo: 1, shafts: 1, grain: 1, vignette: 1, lights: 1, cam: 1 };

  /* ---------- art preload + black-until-ready ---------- */
  var ART = {}, left = ART_NAMES.length, failed = false, artReady = false;
  imgs = ART_NAMES.map(function (n) {
    var im = new Image();
    im.onload = function () {
      if (dead) return;
      ART[n] = im;
      if (--left === 0 && !failed) { root.classList.add('rw-ready'); onArt(); }
    };
    im.onerror = function () { if (!dead) { failed = true; fallback(); } };   // art unavailable: show the gradient fallback
    im.src = artUrl(n);
    return im;
  });
  function fallback() { if (!root.classList.contains('rw-ready')) root.classList.add('rw-fallback'); }
  tFall = setTimeout(function () { if (left > 0) fallback(); }, 8000);       // not ready after 8 s: fallback in (art still takes over if it arrives later)

  /* ---------- PARALLAX CAMERA ---------- */
  /* One camera {x, y, zoom} drives every layer: offset = camera * depth * pan, scale = base * (1 + (zoom - 1) * depth).
     x / y in "camera units": 1 unit = panX * viewport width of travel on a depth-1 layer. */
  var CAM = {
    panX: 0.05, panY: 0.04,
    look: { x: 1.0, y: 0.7, omega: 4.2 },        // mouse: units at the screen edge, spring stiffness
    idle: { x: 0.25, y: 0.15 },                  // breathing drift, units
    nudge: { omega: 2.6 },                       // nudge() glide stiffness
    shake: { amp: 0.14 },                        // kept only so layer oversize matches the mockup exactly
    maxX: 1.2, maxY: 0.9                         // soft limits on the summed camera, units
  };
  var layers = [].slice.call(root.querySelectorAll('.layer')).map(function (el) {
    return { el: el, art: el.dataset.art || '', cs: 1, tx: 0, ty: 0, d: parseFloat(el.dataset.depth) || 0, floor: el.dataset.scale ? parseFloat(el.dataset.scale) : 1, s0: 1, x0: 0, x1: 0, y0: 0, y1: 0, ox: 0, oy: 0, last: '' };
  });
  var inX = 0, inY = 0, ptrActive = false, camW = innerWidth, camH = innerHeight;
  on(window, 'pointermove', function (e) {
    if (e.pointerType === 'touch' || SMALL || RM) return;                    // no mouse parallax on touch / small screens / reduced motion
    ptrActive = true; inX = (e.clientX / innerWidth - 0.5) * 2; inY = (e.clientY / innerHeight - 0.5) * 2;
  });
  on(document.documentElement, 'mouseleave', function () { ptrActive = false; inX = inY = 0; });
  /* critically damped spring (exact, stable for any dt) */
  function Spring(v) { this.v = v || 0; this.vel = 0; }
  Spring.prototype.to = function (target, omega, dt) {
    var x = omega * dt, e = 1 / (1 + x + 0.48 * x * x + 0.235 * x * x * x), ch = this.v - target, tmp = (this.vel + omega * ch) * dt;
    this.vel = (this.vel - omega * tmp) * e; this.v = target + (ch + tmp) * e;
  };
  on(mqRM, 'change', function (e) {                                          // live reduced-motion toggle
    RM = e.matches; MK = RM ? 0 : 1; root.classList.toggle('rw-rm', RM);
    if (RM) { ptrActive = false; inX = inY = 0; }
  });
  var spIX = new Spring(), spIY = new Spring(), spNX = new Spring(), spNY = new Spring();
  var nTx = 0, nTy = 0;                                                      // nudge() targets
  function soft(v, m) { return m * Math.tanh(v / m); }

  /* Per layer: measure box + transform-origin and derive the base scale so the camera can never expose an edge. Re-run on resize. */
  function measureLayers() {
    var W = camW = innerWidth, H = camH = innerHeight;
    var ex = (CAM.maxX + CAM.shake.amp) * CAM.panX * W, ey = (CAM.maxY + CAM.shake.amp) * CAM.panY * H;
    layers.forEach(function (L) {
      var el = L.el, o = getComputedStyle(el).transformOrigin.split(' ');
      L.x0 = el.offsetLeft; L.y0 = el.offsetTop; L.x1 = L.x0 + el.offsetWidth; L.y1 = L.y0 + el.offsetHeight;
      L.ox = L.x0 + (parseFloat(o[0]) || el.offsetWidth / 2); L.oy = L.y0 + (parseFloat(o[1]) || el.offsetHeight / 2);
      var nx = ex * L.d + 6, ny = ey * L.d + 6, s = L.floor;
      if (L.ox > L.x0) s = Math.max(s, (L.ox + nx) / (L.ox - L.x0));
      if (L.x1 > L.ox) s = Math.max(s, (W + nx - L.ox) / (L.x1 - L.ox));
      if (L.oy > L.y0) s = Math.max(s, (L.oy + ny) / (L.oy - L.y0));
      if (L.y1 > L.oy) s = Math.max(s, (H + ny - L.oy) / (L.y1 - L.oy));
      L.s0 = Math.ceil(s * 200) / 200; L.last = '';
    });
  }
  function applyCam(cx, cy, z) {
    var W = camW, H = camH, i, L, s, tx, ty, lo, hi, str;
    for (i = 0; i < layers.length; i++) {
      L = layers[i];
      s = L.s0 * (1 + (z - 1) * L.d);
      tx = -cx * CAM.panX * W * L.d; ty = -cy * CAM.panY * H * L.d;
      /* backstop clamp: keep the scaled box covering the viewport */
      lo = W - (L.ox + (L.x1 - L.ox) * s); hi = -(L.ox + (L.x0 - L.ox) * s); tx = lo > hi ? (lo + hi) / 2 : clamp(tx, lo, hi);
      lo = H - (L.oy + (L.y1 - L.oy) * s); hi = -(L.oy + (L.y0 - L.oy) * s); ty = lo > hi ? (lo + hi) / 2 : clamp(ty, lo, hi);
      L.cs = s; L.tx = tx; L.ty = ty;
      str = 'translate3d(' + tx.toFixed(2) + 'px,' + ty.toFixed(2) + 'px,0) scale(' + s.toFixed(4) + ')';
      if (str !== L.last) { L.last = str; L.el.style.transform = str; }
    }
  }
  var CAMS = { x: 0, y: 0, z: 1 };                                           // last camera state, read by the atmosphere canvases
  function camera(t, dt) {
    var px = 0, py = 0;
    if (ptrActive) { px = inX; py = inY; }
    var Kc = RM ? 0 : 1;                                                    // reduced motion: no look input, no idle drift
    spIX.to(px * CAM.look.x * Kc, CAM.look.omega, dt); spIY.to(py * CAM.look.y * Kc, CAM.look.omega, dt);
    var idleX = RM ? 0 : CAM.idle.x * (Math.sin(t / 9000) + 0.25 * Math.sin(t / 3700)), idleY = RM ? 0 : CAM.idle.y * Math.cos(t / 11000);
    if (RM) { spNX.v = nTx; spNX.vel = 0; spNY.v = nTy; spNY.vel = 0; }       // reduced motion: nudge jumps instead of gliding
    else { spNX.to(nTx, CAM.nudge.omega, dt); spNY.to(nTy, CAM.nudge.omega, dt); }
    var cx = soft(spIX.v + idleX + spNX.v, CAM.maxX), cy = soft(spIY.v + idleY + spNY.v, CAM.maxY);
    CAMS.x = cx; CAMS.y = cy; CAMS.z = 1;
    applyCam(cx, cy, 1);
  }
  measureLayers();

  /* ---------- TIME OF DAY ---------- */
  /* One continuous value tod 0..1 (0 golden hour = the painting as-is, .5 dusk, 1 night) drives everything below.
     No CSS filter / blend / mask / backdrop-filter on anything that moves: dusk and night are pre-baked tint canvases. */
  var ATMO = {
    enabled: !(DEV && qs.get('atmo') === '0'),                                       // ?atmo=0: atmosphere pack off (motes, bokeh, fog, seed, fireflies, embers)
    res: 0.6,                                                                // backing-store scale of the two particle canvases
    tweenSec: 2.5,
    sky:    { stars: small0 ? 120 : 260, starAlpha: 0.75, clouds: 4, cloudAlpha: 1, moon: 0.05 },
    lights: { windowAlpha: 0.85, flicker: 0.18, fireAlpha: 0.9, fireSize: 0.15, spillAlpha: 0.8 },
    motes:  { count: small0 ? 32 : 80, alpha: 0.85, shade: 0.05, size: [2.5, 6], drift: 8, thermal: 7, beamWidth: 1.7 },
    bokeh:  { count: small0 ? 3 : 7, alpha: [0.04, 0.12], radius: [45, 120], drift: 6, depth: 1.25 },
    fog:    { alpha: 1, sheets: [ { layer: 0, top: 0.34, h: 0.34, speed: 5, alpha: 0.20, seed: 0 },
                                  { layer: 1, top: 0.45, h: 0.28, speed: -8, alpha: 0.16, seed: 1 },
                                  { layer: 2, top: 0.55, h: 0.30, speed: 11, alpha: 0.18, seed: 0 } ] },
    seed:   { every: [6, 15], speed: [22, 38], alpha: 0.75, size: [18, 28] },
    flies:  { count: small0 ? 8 : 20, alpha: 0.9, speed: 16, size: [14, 22] },
    embers: { perFire: small0 ? 5 : 9, rate: 2.6, alpha: 0.85 }
  };
  var DPRC = ATMO.res, SFQ = 0.5, AW = innerWidth, AH = innerHeight, SKY_Q = 0.6, MK = RM ? 0 : 1;   // MK: particle/fog drift multiplier
  var ASEC = 0;
  function easeIO(p) { return p < 0.5 ? 4 * p * p * p : 1 - Math.pow(-2 * p + 2, 3) / 2; }
  function smooth(a, b, x) { var t = clamp((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t); }
  function rnd(a, b) { return a + Math.random() * (b - a); }
  function mkSpr(w, h, draw) { var c = document.createElement('canvas'); c.width = w; c.height = h; draw(c.getContext('2d'), w, h); return c; }
  function radSpr(sz, rgb, stops) {
    return mkSpr(sz, sz, function (g) {
      var gr = g.createRadialGradient(sz / 2, sz / 2, 0, sz / 2, sz / 2, sz / 2);
      stops.forEach(function (s) { gr.addColorStop(s[0], 'rgba(' + rgb + ',' + s[1] + ')'); });
      g.fillStyle = gr; g.fillRect(0, 0, sz, sz);
    });
  }
  var SP = {
    gold: radSpr(32, '255,226,170', [[0, 1], [0.25, 0.55], [1, 0]]), rose: radSpr(32, '255,190,190', [[0, 1], [0.25, 0.55], [1, 0]]),
    fly: radSpr(32, '200,255,120', [[0, 1], [0.2, 0.6], [1, 0]]), ember: radSpr(32, '255,150,50', [[0, 1], [0.3, 0.55], [1, 0]]),
    star: radSpr(16, '215,228,255', [[0, 1], [0.35, 0.5], [1, 0]]),
    cloudD: radSpr(128, '255,150,130', [[0, 0.6], [0.5, 0.25], [1, 0]]), cloudN: radSpr(128, '110,140,200', [[0, 0.6], [0.5, 0.25], [1, 0]]),
    bokW: radSpr(128, '255,206,140', [[0, 0.5], [0.7, 0.6], [0.92, 0.85], [1, 0]]), bokT: radSpr(128, '110,210,210', [[0, 0.5], [0.7, 0.6], [0.92, 0.85], [1, 0]]),
    moon: mkSpr(256, 256, function (g) {
      var gl = g.createRadialGradient(128, 128, 0, 128, 128, 128); gl.addColorStop(0, 'rgba(170,200,255,.38)'); gl.addColorStop(0.2, 'rgba(150,185,255,.22)'); gl.addColorStop(1, 'rgba(120,160,255,0)');
      g.fillStyle = gl; g.fillRect(0, 0, 256, 256);
      var d = g.createRadialGradient(124, 124, 0, 128, 128, 24); d.addColorStop(0, '#f6f8ff'); d.addColorStop(0.85, '#d6e0f4'); d.addColorStop(1, 'rgba(214,224,244,0)');
      g.fillStyle = d; g.beginPath(); g.arc(128, 128, 24, 0, 6.2832); g.fill();
      g.fillStyle = 'rgba(140,158,196,.22)'; [[120, 122, 6], [136, 132, 5], [128, 138, 4]].forEach(function (m) { g.beginPath(); g.arc(m[0], m[1], m[2], 0, 6.2832); g.fill(); });
    }),
    seed: mkSpr(64, 64, function (g) {
      g.strokeStyle = 'rgba(235,225,195,.8)'; g.lineWidth = 1; g.beginPath(); g.moveTo(32, 24); g.lineTo(32, 54); g.stroke();
      g.strokeStyle = 'rgba(255,255,245,.85)'; g.fillStyle = 'rgba(255,255,250,.95)';
      for (var i = 0; i < 16; i++) { var a = i / 16 * 6.2832, x = 32 + Math.cos(a) * 19, y = 24 + Math.sin(a) * 19; g.beginPath(); g.moveTo(32, 24); g.lineTo(x, y); g.stroke(); g.beginPath(); g.arc(x, y, 1.6, 0, 6.2832); g.fill(); }
      g.beginPath(); g.arc(32, 24, 2.6, 0, 6.2832); g.fill();
    }),
    leaf: mkSpr(48, 48, function (g) {
      g.translate(24, 24); g.rotate(-0.6); g.fillStyle = 'rgba(214,120,52,.92)'; g.beginPath(); g.ellipse(0, 0, 17, 8, 0, 0, 6.2832); g.fill();
      g.strokeStyle = 'rgba(110,50,20,.8)'; g.lineWidth = 1.2; g.beginPath(); g.moveTo(-17, 0); g.lineTo(17, 0); g.stroke();
    })
  };

  /* ---- tod state ---- */
  function parseTod(v) { if (v == null) return 0; if (v === 'golden') return 0; if (v === 'dusk') return 0.5; if (v === 'night') return 1; var f = parseFloat(v); return isNaN(f) ? 0 : clamp(f, 0, 1); }
  /* Players: time of day always follows their local clock. ?tod= / ?clock= overrides exist only in the dev build. */
  var tod = DEV ? parseTod(qs.get('tod')) : 0, todFrom = tod, todTo = tod, todP = 1, todApplied = -1,
      clockMode = DEV ? (qs.get('clock') === '1' || qs.get('tod') == null) : true, clockT = 99;
  var TK = { day: 1, fire: 0, flies: 0, stars: 0, shaft: 1, moon: 0 };      // per-tod factors
  function clockTod() {
    var d = new Date(), h = d.getHours() + d.getMinutes() / 60;
    if (h >= 7 && h < 17) return 0; if (h >= 17 && h < 19.5) return (h - 17) / 2.5 * 0.5; if (h >= 19.5 && h < 21.5) return 0.5 + (h - 19.5) / 2 * 0.5;
    if (h >= 21.5 || h < 5) return 1; return 1 - (h - 5) / 2;
  }
  function todTween(v) { todFrom = tod; todTo = v; todP = 0; }
  if (clockMode) { tod = todFrom = todTo = clockTod(); }

  /* ---- layer lookups ---- */
  var layerBy = {}, Lsh = null;
  layers.forEach(function (l) { if (l.art) layerBy[l.art] = l; if (l.el.classList.contains('rw-shafts')) Lsh = l; });

  /* ---- pre-baked tint canvases (dusk / night) per painted layer ---- */
  var TINT = {   // [fill rgba, rim rgba]: fill alpha = how far the layer is pulled toward the tint; farther layers get more haze
    sky:        { d: ['rgba(96,44,96,.55)', null], n: ['rgba(4,9,22,.92)', null] },
    skyline:    { d: ['rgba(150,70,120,.40)', 'rgba(255,150,120,.35)'], n: ['rgba(24,44,92,.72)', 'rgba(130,180,255,.45)'] },
    buildings:  { d: ['rgba(120,56,106,.38)', 'rgba(255,140,110,.28)'], n: ['rgba(16,32,72,.76)', 'rgba(120,170,250,.28)'] },
    overpass:   { d: ['rgba(100,48,96,.38)', 'rgba(255,130,105,.22)'], n: ['rgba(14,28,64,.78)', 'rgba(110,160,240,.22)'] },
    foreground: { d: ['rgba(60,28,70,.42)', 'rgba(255,120,95,.16)'], n: ['rgba(8,16,40,.82)', 'rgba(100,150,235,.16)'] }
  };
  function bakeTint(img, spec) {
    var s = Math.min(1, (SMALL ? 800 : 1280) / img.naturalWidth), w = Math.round(img.naturalWidth * s), h = Math.round(img.naturalHeight * s);
    var c = document.createElement('canvas'); c.width = w; c.height = h;
    var g = c.getContext('2d'); g.drawImage(img, 0, 0, w, h);
    g.globalCompositeOperation = 'source-in'; g.fillStyle = spec[0]; g.fillRect(0, 0, w, h);          // tint colour, keeping the painting's alpha
    if (spec[1]) {                                                                                  // rim light from the sun / moon side (right)
      var gr = g.createLinearGradient(w, 0, w * 0.4, h * 0.25); gr.addColorStop(0, spec[1]); gr.addColorStop(1, 'rgba(0,0,0,0)');
      g.globalCompositeOperation = 'source-atop'; g.fillStyle = gr; g.fillRect(0, 0, w, h);
    }
    return c;
  }
  /* The baked silhouettes are only SOURCES (never in the DOM). Per layer ONE visible canvas holds painting + dusk + night tint,
     redrawn only when tod changes and hidden at golden hour (the plain <b class="im"> shows). */
  function bakeAll() {
    layers.forEach(function (L) {
      if (!L.art || !TINT[L.art] || L.srcD) return;
      var img = ART[L.art], im = L.el.querySelector('.im'); if (!img || !im) return;
      L.srcD = bakeTint(img, TINT[L.art].d); L.srcN = bakeTint(img, TINT[L.art].n); L.imEl = im; L.mg = null; L.mgG = null; L.mgOn = false;
    });
  }
  function setLayerTint(L, dOp, nOp, imOp) {
    var need = PERF.tints && (dOp > 0.003 || nOp > 0.003 || imOp < 0.997), im = L.imEl;
    if (!need) {
      if (L.mgOn) { L.mg.style.display = 'none'; L.mgOn = false; }
      im.style.visibility = ''; im.style.opacity = L.art === 'sky' && imOp < 0.997 ? imOp.toFixed(3) : ''; return;
    }
    var img = ART[L.art];
    if (!L.mg) {
      var s = Math.min(1, (SMALL ? 1280 : 2560) / img.naturalWidth), c = document.createElement('canvas'); c.width = Math.round(img.naturalWidth * s); c.height = Math.round(img.naturalHeight * s); c.className = 'tn';
      im.parentNode.insertBefore(c, im.nextSibling); L.mg = c; L.mgG = c.getContext('2d');
    }
    var g = L.mgG, w = L.mg.width, h = L.mg.height;
    g.globalCompositeOperation = 'source-over'; g.clearRect(0, 0, w, h);
    g.globalAlpha = imOp; g.drawImage(img, 0, 0, w, h);
    if (dOp > 0.003) { g.globalAlpha = dOp; g.drawImage(L.srcD, 0, 0, w, h); }
    if (nOp > 0.003) { g.globalAlpha = nOp; g.drawImage(L.srcN, 0, 0, w, h); }
    g.globalAlpha = 1;
    if (!L.mgOn) { L.mg.style.display = 'block'; L.mgOn = true; }
    im.style.visibility = 'hidden';
  }

  /* ---- sky canvases ---- */
  var skyBg = $('.rw-skybg'), skyFx = $('.rw-skyfx'), skyG = skyBg.getContext('2d'), fxG = skyFx.getContext('2d');
  var TOPC = [[150, 125, 128], [38, 30, 72], [3, 6, 14]], MIDC = [[236, 176, 112], [140, 62, 100], [9, 22, 42]], HORC = [[255, 214, 150], [244, 138, 86], [24, 52, 78]];
  function col3(arr, t) {
    var i = t < 0.5 ? 0 : 1, f = t < 0.5 ? t * 2 : (t - 0.5) * 2, a = arr[i], b = arr[i + 1];
    return [Math.round(lerp(a[0], b[0], f)), Math.round(lerp(a[1], b[1], f)), Math.round(lerp(a[2], b[2], f))];
  }
  function rgbS(c, a) { return 'rgba(' + c[0] + ',' + c[1] + ',' + c[2] + ',' + (a == null ? 1 : a.toFixed(3)) + ')'; }
  function paintedSun() {
    var im = ART.sky; if (!im) return { x: AW * 0.6, y: AH * 0.3 };
    var s = Math.max(AW / im.naturalWidth, AH / im.naturalHeight), w = im.naturalWidth * s, h = im.naturalHeight * s, px = matchMedia('(max-aspect-ratio:1/1)').matches ? 0.66 : 0.6;
    return { x: (AW - w) * px + 0.612 * w, y: (AH - h) + 0.29 * h };
  }
  var STARS = [], CLOUDS = [];
  (function () {
    var r = mulberry32(5), i;
    for (i = 0; i < ATMO.sky.stars; i++) STARS.push({ u: r(), v: Math.pow(r(), 0.8) * 0.68, a: 0.35 + r() * 0.65, s: 3 + r() * 4.5, f: 0.6 + r() * 2.2, p: r() * 6.28 });
    for (i = 0; i < ATMO.sky.clouds; i++) CLOUDS.push({ x0: r() * 2000, y: 0.12 + r() * 0.34, w: 0.5 + r() * 0.4, h: 0.05 + r() * 0.04, sp: 2 + r() * 5, a: 0.6 + r() * 0.4 });
  })();
  function drawSkyBg() {
    var q = SKY_Q, g = skyG; g.setTransform(q, 0, 0, q, 0, 0); g.globalAlpha = 1; g.clearRect(0, 0, AW, AH);
    var hy = AH * 0.72, gr = g.createLinearGradient(0, 0, 0, hy), hc = col3(HORC, tod);
    gr.addColorStop(0, rgbS(col3(TOPC, tod))); gr.addColorStop(0.55, rgbS(col3(MIDC, tod))); gr.addColorStop(1, rgbS(hc));
    g.fillStyle = gr; g.fillRect(0, 0, AW, hy); g.fillStyle = rgbS(hc); g.fillRect(0, hy - 1, AW, AH - hy + 1);
    var sk = 1 - smooth(0.4, 0.62, tod);
    if (sk > 0.01) {                                              // sun starts where the painted one is, sinks and reddens
      var p0 = paintedSun(), e = smooth(0, 0.55, tod), sx = lerp(p0.x, AW * 0.68, e), sy = lerp(p0.y, AH * 0.585, e);
      var c = [255, Math.round(lerp(240, 110, smooth(0, 0.5, tod))), Math.round(lerp(205, 60, smooth(0, 0.5, tod)))], R = AH * (0.55 - 0.15 * e);
      var gg = g.createRadialGradient(sx, sy, 0, sx, sy, R); gg.addColorStop(0, rgbS(c, 0.6 * sk)); gg.addColorStop(0.35, rgbS(c, 0.22 * sk)); gg.addColorStop(1, rgbS(c, 0));
      g.fillStyle = gg; g.fillRect(sx - R, sy - R, R * 2, R * 2);
      var dr = AH * 0.032 * (1 + 0.25 * e), dg = g.createRadialGradient(sx, sy, 0, sx, sy, dr);
      dg.addColorStop(0, 'rgba(255,248,225,' + sk.toFixed(3) + ')'); dg.addColorStop(0.75, rgbS(c, sk * 0.95)); dg.addColorStop(1, rgbS(c, 0));
      g.fillStyle = dg; g.fillRect(sx - dr, sy - dr, dr * 2, dr * 2);
    }
    TK.moon = smooth(0.55, 0.92, tod);
    if (TK.moon > 0.01) {                                         // moon: soft disc + glow, upper right
      var mr = AH * ATMO.sky.moon, half = mr / 0.1875;
      g.globalAlpha = TK.moon; g.drawImage(SP.moon, AW * 0.78 - half, AH * 0.2 - half, half * 2, half * 2); g.globalAlpha = 1;
    }
  }
  var skyAcc = 0;
  function drawSkyFx(sec) {
    var g = fxG; g.setTransform(SFQ, 0, 0, SFQ, 0, 0); g.globalAlpha = 1; g.globalCompositeOperation = 'source-over'; g.clearRect(0, 0, AW, AH);   // reduced-res canvas, CSS-px drawing coords
    var vis = smooth(0.05, 0.5, tod); if (vis < 0.01) return;
    var i, a, sz, c, x;
    g.globalCompositeOperation = 'lighter';
    if (TK.stars > 0.01) for (i = 0; i < STARS.length; i++) {
      c = STARS[i]; a = c.a * TK.stars * ATMO.sky.starAlpha * (1 - smooth(0.3, 0.68, c.v)) * (RM ? 0.85 : 0.65 + 0.35 * Math.sin(sec * c.f + c.p)); if (a < 0.01) continue;
      g.globalAlpha = a; sz = c.s; g.drawImage(SP.star, c.u * AW - sz / 2, c.v * AH - sz / 2, sz, sz);
    }
    var wn = smooth(0.5, 0.9, tod), wd = 1 - wn, ca = 0.1 * ATMO.sky.cloudAlpha * smooth(0.1, 0.4, tod);
    for (i = 0; i < CLOUDS.length; i++) {
      c = CLOUDS[i]; var cw = c.w * AW; x = ((c.x0 + sec * c.sp * MK) % (AW + cw * 2)) - cw;
      if (wd > 0.01) { g.globalAlpha = ca * c.a * wd; g.drawImage(SP.cloudD, x, c.y * AH, cw, c.h * AW); }
      if (wn > 0.01) { g.globalAlpha = ca * c.a * wn; g.drawImage(SP.cloudN, x, c.y * AH, cw, c.h * AW); }
    }
    g.globalAlpha = 1; g.globalCompositeOperation = 'source-over';
  }

  /* ---- light shafts: ONE pre-blurred canvas, drawn once; only its opacity changes ---- */
  var SHAFTS = [[0.48, 110, 30], [0.58, 80, 36], [0.66, 140, 27], [0.76, 100, 33], [0.86, 70, 38]], shG = null, shGeo = [];
  function drawShafts() {
    var host = $('.rw-shafts'), cv = host.querySelector('canvas');
    if (!cv) { cv = document.createElement('canvas'); host.appendChild(cv); shG = cv.getContext('2d'); }
    var q = 0.5, g = shG; cv.width = Math.ceil(AW * q); cv.height = Math.ceil(AH * q); g.setTransform(q, 0, 0, q, 0, 0); g.clearRect(0, 0, AW, AH);
    var sc = AW / 1440, len = AH * 1.35 * 0.82;
    var spr = mkSpr(64, 256, function (s, w, h) {
      var hg = s.createLinearGradient(0, 0, w, 0); hg.addColorStop(0, 'rgba(255,224,165,0)'); hg.addColorStop(0.3, 'rgba(255,224,165,.9)'); hg.addColorStop(0.7, 'rgba(255,224,165,.9)'); hg.addColorStop(1, 'rgba(255,224,165,0)');
      s.fillStyle = hg; s.fillRect(0, 0, w, h); s.globalCompositeOperation = 'destination-in';
      var vg = s.createLinearGradient(0, 0, 0, h); vg.addColorStop(0, 'rgba(0,0,0,1)'); vg.addColorStop(1, 'rgba(0,0,0,0)'); s.fillStyle = vg; s.fillRect(0, 0, w, h);
    });
    shGeo = [];
    SHAFTS.forEach(function (c) {
      var w = c[1] * sc, cx = c[0] * AW + w / 2, ty = -0.08 * AH, th = c[2] * Math.PI / 180;
      g.save(); g.translate(cx, ty); g.rotate(th); g.drawImage(spr, -w / 2, 0, w, len); g.restore();
      shGeo.push({ x: cx, y: ty, sin: Math.sin(th), cos: Math.cos(th), hw: w / 2 * ATMO.motes.beamWidth, len: len });
    });
  }
  function shaftAt(X, Y) {                                         // 0..1: how deep inside a beam is this screen point (uses the shaft layer's live camera transform)
    if (!Lsh || !shGeo.length) return 0.35;                       // no beam geometry (fallback): keep motes gently visible
    var xw = Lsh.ox + (X - Lsh.tx - Lsh.ox) / Lsh.cs, yw = Lsh.oy + (Y - Lsh.ty - Lsh.oy) / Lsh.cs, best = 0, i, s, dx, dy, al, pp, f, q, w;
    for (i = 0; i < shGeo.length; i++) {
      s = shGeo[i]; dx = xw - s.x; dy = yw - s.y; al = -dx * s.sin + dy * s.cos; if (al < 0 || al > s.len) continue;
      pp = Math.abs(dx * s.cos + dy * s.sin); q = pp / s.hw; if (q >= 1) continue;
      w = q < 0.4 ? 1 : 1 - (q - 0.4) / 0.6; f = (1 - al / s.len) * w; if (f > best) best = f;
    }
    return best;
  }

  /* ---- fog sheets: tileable fbm value noise generated ONCE (3 tints each), scrolled by transform only ---- */
  var FOG = [];
  function fogTextures(seed) {
    var w = 256, h = 96, r = mulberry32(900 + seed * 31), oct = 4, lat = [], o, i, j, x, y;
    for (o = 0; o < oct; o++) { var cx = 4 << o, cy = 3 << o, L = []; for (j = 0; j <= cy; j++) { L.push([]); for (i = 0; i < cx; i++) L[j].push(r()); } lat.push(L); }
    var A = new Float32Array(w * h);
    for (y = 0; y < h; y++) for (x = 0; x < w; x++) {
      var v = 0, amp = 0.5, tot = 0;
      for (o = 0; o < oct; o++) {
        var cx2 = 4 << o, cy2 = 3 << o, fx = x / w * cx2, fy = y / h * cy2, ix = Math.floor(fx), iy = Math.floor(fy), tx = fx - ix, ty = fy - iy, L2 = lat[o];
        tx = tx * tx * (3 - 2 * tx); ty = ty * ty * (3 - 2 * ty);
        var a0 = L2[iy][ix % cx2], a1 = L2[iy][(ix + 1) % cx2], b0 = L2[iy + 1][ix % cx2], b1 = L2[iy + 1][(ix + 1) % cx2];
        v += amp * lerp(lerp(a0, a1, tx), lerp(b0, b1, tx), ty); tot += amp; amp *= 0.5;
      }
      v /= tot; var env = Math.pow(Math.sin(Math.PI * (y + 0.5) / h), 1.3);
      A[y * w + x] = smooth(0.38, 0.78, v) * env;
    }
    return [[255, 208, 150], [214, 118, 150], [78, 108, 150]].map(function (c) {
      var cv = document.createElement('canvas'); cv.width = w; cv.height = h; var g = cv.getContext('2d'), id = g.createImageData(w, h), k;
      for (k = 0; k < w * h; k++) { id.data[k * 4] = c[0]; id.data[k * 4 + 1] = c[1]; id.data[k * 4 + 2] = c[2]; id.data[k * 4 + 3] = Math.round(A[k] * 255); }
      g.putImageData(id, 0, 0); return cv.toDataURL();
    });
  }
  (function () {
    if (!ATMO.enabled) return;
    var texCache = {};
    ATMO.fog.sheets.forEach(function (sh) {
      var host = root.querySelector('.fogL[data-fog="' + sh.layer + '"]'); if (!host) return;
      var tx = texCache[sh.seed] || (texCache[sh.seed] = fogTextures(sh.seed));
      var wrap = document.createElement('div'); wrap.style.cssText = 'position:absolute;left:0;will-change:transform'; wrap.className = 'fw';
      var vs = tx.map(function (u) { var d = document.createElement('div'); d.className = 'fs'; d.style.backgroundImage = 'url(' + u + ')'; wrap.appendChild(d); return d; });
      host.appendChild(wrap); FOG.push({ sh: sh, wrap: wrap, vs: vs, off: Math.random() * 400, tile: 1, last: 1e9 });
    });
  })();
  function layoutFog() {
    FOG.forEach(function (f) {
      var tile = Math.round(AW * 0.9), top = f.sh.top * AH, h = f.sh.h * AH;
      f.tile = tile; f.wrap.style.top = top + 'px'; f.wrap.style.height = h + 'px'; f.wrap.style.width = (AW * 1.12 + tile) + 'px';
      f.vs.forEach(function (d) { d.style.width = '100%'; d.style.height = '100%'; d.style.backgroundSize = tile + 'px 100%'; });
      f.last = 1e9;
    });
  }
  function applyFog() {
    var f1 = tod < 0.5 ? tod * 2 : 0, f2 = tod < 0.5 ? 0 : (tod - 0.5) * 2, w = [tod < 0.5 ? 1 - f1 : 0, tod < 0.5 ? f1 : 1 - f2, f2];
    FOG.forEach(function (f) {
      var a = f.sh.alpha * ATMO.fog.alpha;
      for (var i = 0; i < 3; i++) { var d = f.vs[i].style; d.display = w[i] > 0.004 ? 'block' : 'none'; d.opacity = (a * w[i]).toFixed(3); }   // zero-weight tints are not rendered at all
    });
  }

  /* ---- night lights: windows on the buildings layer, two campfires on the overpass layer (image-relative so they track the parallax) ---- */
  var WINS = [], FIRES = [{ u: 0.56, v: 0.60, ph: 0, g: null, s: null }, { u: 0.30, v: 0.615, ph: 2.3, g: null, s: null }];
  (function () {
    var ancB = $('.anc[data-anc="buildings"]'), ancO = $('.anc[data-anc="overpass"]'), r = mulberry32(31);
    [[262, 50], [246, 135], [265, 215], [340, 330], [1740, 70], [1795, 140], [1765, 205], [1545, 265], [1600, 330]].forEach(function (p, i) {
      var e = document.createElement('i'); e.className = 'win'; e.style.cssText = 'left:' + (p[0] / 1920 * 100).toFixed(2) + '%;top:' + (p[1] / 1072 * 100).toFixed(2) + '%;width:.95%;height:2.1%';
      ancB.appendChild(e); WINS.push({ e: e, on: 0.5 + (i % 5) * 0.05, ph: r() * 6.28, fr: 0.8 + r() * 1.6, base: 0.6 + r() * 0.35, last: -1 });
    });
    FIRES.forEach(function (f) {
      f.s = document.createElement('i'); f.s.className = 'fireS'; f.g = document.createElement('i'); f.g.className = 'fireG'; ancO.appendChild(f.s); ancO.appendChild(f.g);
    });
  })();
  function layoutAnchors() {
    var port = matchMedia('(max-aspect-ratio:1/1)').matches, px = port ? 0.66 : 0.6;
    ['buildings', 'overpass'].forEach(function (nm) {
      var L = layerBy[nm], im = ART[nm]; if (!L || !im) return;
      var bw = L.el.offsetWidth, bh = L.el.offsetHeight, s = Math.max(bw / im.naturalWidth, bh / im.naturalHeight), w = im.naturalWidth * s, h = im.naturalHeight * s;
      L.anc = { x: (bw - w) * px, y: bh - h, w: w, h: h };
      var a = L.el.querySelector('.anc'); a.style.left = L.anc.x + 'px'; a.style.top = L.anc.y + 'px'; a.style.width = w + 'px'; a.style.height = h + 'px';
      if (nm === 'overpass') FIRES.forEach(function (f) {
        var sz = w * ATMO.lights.fireSize, sw = sz * 2.6, sh = sz * 0.7;
        f.g.style.cssText = 'left:' + (f.u * w - sz / 2) + 'px;top:' + (f.v * h - sz / 2) + 'px;width:' + sz + 'px;height:' + sz + 'px';
        f.s.style.cssText = 'left:' + (f.u * w - sw / 2) + 'px;top:' + ((f.v + 0.012) * h - sh / 2) + 'px;width:' + sw + 'px;height:' + sh + 'px';
      });
    });
  }
  function layerPt(L, u, v, out) {                                  // image-fraction point on a painted layer -> current screen px
    var a = L.anc; if (!a) { out.x = -999; out.y = -999; return; }
    var xw = L.x0 + a.x + u * a.w, yw = L.y0 + a.y + v * a.h;
    out.x = L.ox + (xw - L.ox) * L.cs + L.tx; out.y = L.oy + (yw - L.oy) * L.cs + L.ty;
  }
  var FPT = { x: 0, y: 0 };
  function updLights(sec) {
    var i, w, f, op, sc;
    for (i = 0; i < WINS.length; i++) {
      w = WINS[i]; f = RM ? 0.92 : 1 - ATMO.lights.flicker * (0.5 + 0.5 * Math.sin(sec * w.fr + w.ph) * Math.sin(sec * w.fr * 0.37 + w.ph * 2));
      op = smooth(w.on, w.on + 0.15, tod) * w.base * f * ATMO.lights.windowAlpha;
      if (Math.abs(op - w.last) > 0.008) { w.last = op; w.e.style.opacity = op.toFixed(3); }
    }
    var fk = TK.fire;
    for (i = 0; i < FIRES.length; i++) {
      f = FIRES[i];
      if (fk < 0.004) { if (f.lastO !== 0) { f.lastO = 0; f.g.style.opacity = 0; f.s.style.opacity = 0; } continue; }
      sc = RM ? 1 : 1 + 0.06 * Math.sin(sec * 9.1 + f.ph) + 0.05 * Math.sin(sec * 15.7 + f.ph * 1.7) + 0.04 * Math.sin(sec * 5.3 + f.ph * 0.6);
      op = fk * ATMO.lights.fireAlpha * (0.88 + (sc - 1) * 1.1);
      f.g.style.opacity = op.toFixed(3); f.g.style.transform = 'translate3d(0,0,0) scale(' + sc.toFixed(3) + ')';
      f.s.style.opacity = (fk * ATMO.lights.spillAlpha * (0.9 + (sc - 1))).toFixed(3); f.lastO = op;
    }
  }

  /* ---- apply tod (only when it changes: runs every frame of a tween, never while static) ---- */
  function applyTod() {
    todApplied = tod;
    TK.day = 1 - smooth(0.55, 0.8, tod); TK.fire = smooth(0.45, 0.8, tod); TK.flies = smooth(0.65, 0.95, tod); TK.stars = smooth(0.55, 0.95, tod); TK.shaft = 1 - smooth(0.4, 0.85, tod);
    applyFog();
    if (!artReady) return;
    if (tod > 0.003) bakeAll();                                   // dusk/night tint sources are baked lazily, the first time they are needed
    var dOp =tod < 0.5 ? tod / 0.5 : Math.max(0, 1 - (tod - 0.5) / 0.35), nOp = smooth(0.3, 1, tod);
    layers.forEach(function (L) {
      if (!L.srcD) return;
      setLayerTint(L, dOp, nOp, L.art === 'sky' ? 1 - smooth(0.18, 0.62, tod) : 1);
    });
    var sk = smooth(0.05, 0.5, tod);
    skyBg.style.opacity = sk.toFixed(3); skyBg.style.display = sk > 0.01 && PERF.skyBg ? 'block' : 'none';
    skyFx.style.display = sk > 0.01 && PERF.skyFx ? 'block' : 'none'; skyFx.style.opacity = 1;
    if (sk > 0.01 && PERF.skyBg) drawSkyBg(); else skyG.clearRect(0, 0, AW, AH);
    if (PERF.skyFx) drawSkyFx(ASEC); else fxG.clearRect(0, 0, AW, AH);
  }
  function onArt() {
    artReady = true; layoutAnchors(); drawShafts(); layoutFog(); todApplied = -1; applyTod();
  }

  /* ---- particle canvases: 'back' sits under the foreground layer, 'top' above everything. Additive sprites, no shadowBlur ---- */
  var cvTop = $('.rw-dust'), cvBack = $('.rw-atmo'), gTop = cvTop.getContext('2d'), gBack = cvBack.getContext('2d'), prevDrew = [0, 0];
  function sizeCanvases() {
    var wasSmall = SMALL; SMALL = isSmall();
    if (SMALL && !wasSmall) { ptrActive = false; inX = inY = 0; }  // became small: drop any mouse parallax
    AW = innerWidth; AH = innerHeight; DPRC = SMALL ? 0.4 : ATMO.res; SKY_Q = SMALL ? 0.4 : 0.6; SFQ = SMALL ? 0.35 : 0.5;   // touch / small screens: lower resolution
    [cvTop, cvBack].forEach(function (c) { c.width = Math.round(AW * DPRC); c.height = Math.round(AH * DPRC); });
    skyBg.width = Math.ceil(AW * SKY_Q); skyBg.height = Math.ceil(AH * SKY_Q); skyFx.width = Math.ceil(AW * SFQ); skyFx.height = Math.ceil(AH * SFQ);
    if (!ATMO.enabled) { cvTop.style.display = 'none'; cvBack.style.display = 'none'; }
  }
  sizeCanvases();
  function dpt(x, y, d, o) {                                        // canvas-space point -> screen, at camera depth d (same maths as the layers)
    var s = 1 + (CAMS.z - 1) * d; o.s = s;
    o.x = AW * 0.6 + (x - AW * 0.6) * s - CAMS.x * CAM.panX * AW * d; o.y = AH * 0.6 + (y - AH * 0.6) * s - CAMS.y * CAM.panY * AH * d;
  }
  var DP = { x: 0, y: 0, s: 1 };
  var MOTES = [], BOKEH = [], FLIES = [], EMBERS = [], SEED = { on: false, t: rnd(3, 6) };
  (function () {
    var i, M = ATMO.motes, B = ATMO.bokeh, F = ATMO.flies;
    for (i = 0; i < M.count; i++) { var d = 0.2 + Math.pow(Math.random(), 1.2) * 0.9; MOTES.push({ x: rnd(-0.1, 1.1) * AW, y: rnd(-0.1, 1.1) * AH, d: d, vx: 0, vy: 0, sz: lerp(M.size[0], M.size[1], clamp((d - 0.2) / 0.9, 0, 1)), ph: Math.random() * 6.28, sp: 0.4 + Math.random() * 1.2 }); }
    for (i = 0; i < B.count; i++) BOKEH.push({ x: Math.random() * AW, y: Math.random() * AH, r: rnd(B.radius[0], B.radius[1]), a: rnd(B.alpha[0], B.alpha[1]), vx: rnd(-1, 1) * B.drift, vy: rnd(-1, 1) * B.drift * 0.6, d: B.depth * rnd(0.92, 1.12), ph: Math.random() * 6.28 });
    for (i = 0; i < F.count; i++) FLIES.push({ x: Math.random() * AW, y: rnd(0.62, 0.96) * AH, d: rnd(0.55, 0.95), a: Math.random() * 6.28, sp: rnd(0.6, 1.3) * F.speed, ph: Math.random() * 6.28, fr: rnd(0.6, 1.4), sz: rnd(F.size[0], F.size[1]) });
    for (i = 0; i < ATMO.embers.perFire * FIRES.length; i++) EMBERS.push({ life: 0, age: 0, f: i % FIRES.length, dx: 0, dy: 0, vx: 0, vy: 0, sz: 0, ph: 0 });
  })();
  var emberAcc = [0, 0], DREW = [0, 0];                              // DREW: per-frame draw counters, hoisted to avoid a per-frame allocation
  function spawnSeed() {
    var S = ATMO.seed, d = rnd(0.25, 1.15);
    SEED.on = true; SEED.d = d; SEED.x = AW + 50; SEED.y = rnd(0.22, 0.7) * AH; SEED.vx = -rnd(S.speed[0], S.speed[1]) * (0.55 + d * 0.5); SEED.t = 0; SEED.ph = Math.random() * 6.28;
    SEED.leaf = tod > 0.3 && tod < 0.75; SEED.sz = rnd(S.size[0], S.size[1]);
  }
  function drawAtmo(sec, dt) {
    if (!ATMO.enabled) return;
    var mdt = dt * MK, i, p, a, s, M = ATMO.motes, drew = DREW, useBack = artReady;
    drew[0] = 0; drew[1] = 0;
    var gT = gTop, gB = gBack;
    if (prevDrew[0]) { gB.setTransform(1, 0, 0, 1, 0, 0); gB.clearRect(0, 0, cvBack.width, cvBack.height); }
    if (prevDrew[1]) { gT.setTransform(1, 0, 0, 1, 0, 0); gT.clearRect(0, 0, cvTop.width, cvTop.height); }
    gB.setTransform(DPRC, 0, 0, DPRC, 0, 0); gT.setTransform(DPRC, 0, 0, DPRC, 0, 0);
    gB.globalCompositeOperation = 'lighter'; gT.globalCompositeOperation = 'lighter';
    var mar = AW * 0.12, sz;
    /* dust motes: bright only inside the beams, near-invisible in shade; Brownian drift + upward thermals */
    if (TK.day > 0.01) {
      var wg = 1 - smooth(0.15, 0.5, tod), shk = 0.5 + 0.5 * TK.shaft;
      for (i = 0; i < MOTES.length; i++) {
        p = MOTES[i];
        p.vx += ((-M.drift - p.vx) * 0.5 + (Math.random() - 0.5) * 60) * mdt; p.vy += ((-M.thermal * (0.5 + 0.5 * Math.sin(sec * 0.2 + p.ph)) - p.vy) * 0.5 + (Math.random() - 0.5) * 60) * mdt;
        s = 0.4 + p.d * 0.6; p.x += p.vx * mdt * s; p.y += p.vy * mdt * s;
        if (p.x < -mar) p.x = AW + mar; else if (p.x > AW + mar) p.x = -mar; if (p.y < -mar) p.y = AH + mar; else if (p.y > AH + mar) p.y = -mar;
        dpt(p.x, p.y, p.d, DP);
        if (DP.x < -10 || DP.x > AW + 10 || DP.y < -10 || DP.y > AH + 10) continue;
        var bm = shaftAt(DP.x, DP.y) * shk;
        a = M.alpha * TK.day * (M.shade + (1 - M.shade) * bm) * (RM ? 0.9 : 0.75 + 0.25 * Math.sin(sec * p.sp + p.ph)); if (a < 0.012) continue;
        var tg = useBack && p.d < 0.75 ? 0 : 1, g = tg ? gT : gB; sz = p.sz * (0.8 + DP.s * 0.2); drew[tg]++;
        if (wg > 0.02) { g.globalAlpha = a * wg; g.drawImage(SP.gold, DP.x - sz, DP.y - sz, sz * 2, sz * 2); }
        if (wg < 0.98) { g.globalAlpha = a * (1 - wg); g.drawImage(SP.rose, DP.x - sz, DP.y - sz, sz * 2, sz * 2); }
      }
    }
    /* fireflies (night): behind the foreground grass */
    if (TK.flies > 0.01) {
      var Fz = ATMO.flies, tgF = useBack ? 0 : 1, gF = tgF ? gT : gB;
      for (i = 0; i < FLIES.length; i++) {
        p = FLIES[i];
        if (!RM) {
          p.a += (Math.sin(sec * 0.7 + p.ph) * 1.4 + Math.sin(sec * 1.9 + p.ph * 2) * 0.8) * dt; p.x += Math.cos(p.a) * p.sp * dt; p.y += Math.sin(p.a) * p.sp * 0.5 * dt;
          if (p.y < AH * 0.6) { p.y = AH * 0.6; p.a = Math.abs(p.a) % 3.14; } if (p.y > AH * 0.97) { p.y = AH * 0.97; p.a = -(Math.abs(p.a) % 3.14); }
          if (p.x < -mar) p.x = AW + mar; else if (p.x > AW + mar) p.x = -mar;
        }
        dpt(p.x, p.y, p.d, DP);
        a = RM ? 0.3 : Math.pow(Math.max(0, Math.sin(sec * p.fr + p.ph)), 3); a *= Fz.alpha * TK.flies; if (a < 0.015) continue;
        sz = p.sz * (0.8 + p.d * 0.3); gF.globalAlpha = a; gF.drawImage(SP.fly, DP.x - sz / 2, DP.y - sz / 2, sz, sz); drew[tgF]++;
      }
    }
    /* campfire embers */
    var Lo = layerBy.overpass, E = ATMO.embers;
    if (TK.fire > 0.02 || prevDrew.ember) {
      var k, e, any = false;
      if (!RM && Lo && Lo.anc && TK.fire > 0.05) for (k = 0; k < FIRES.length; k++) {
        emberAcc[k] += E.rate * TK.fire * dt;
        while (emberAcc[k] >= 1) {
          emberAcc[k] -= 1;
          for (i = k; i < EMBERS.length; i += FIRES.length) if (EMBERS[i].life <= 0) { e = EMBERS[i]; e.life = rnd(1.6, 3.2); e.age = 0; e.dx = rnd(-6, 6); e.dy = 0; e.vx = rnd(-8, 8); e.vy = -rnd(26, 52); e.sz = rnd(6, 11); e.ph = Math.random() * 6.28; break; }
        }
      }
      var tgE = useBack ? 0 : 1, gE = tgE ? gT : gB, sc2 = Lo ? Lo.cs * AW / 1440 : 1;
      for (i = 0; i < EMBERS.length; i++) {
        e = EMBERS[i]; if (e.life <= 0) continue; any = true;
        e.age += dt; if (e.age >= e.life) { e.life = 0; continue; }
        e.dx += (e.vx + Math.sin(e.age * 3 + e.ph) * 7) * dt; e.dy += e.vy * dt; e.vy *= 1 - 0.12 * dt;
        layerPt(Lo, FIRES[e.f].u, FIRES[e.f].v, FPT);
        a = Math.pow(1 - e.age / e.life, 1.3) * Math.min(1, e.age / 0.15) * E.alpha * TK.fire; if (a < 0.01) continue;
        sz = e.sz * (1 - 0.4 * e.age / e.life) * Math.max(0.6, sc2);
        gE.globalAlpha = a; gE.drawImage(SP.ember, FPT.x + e.dx * sc2 - sz / 2, FPT.y + e.dy * sc2 - sz / 2, sz, sz); drew[tgE]++;
      }
      prevDrew.ember = any;
    }
    /* foreground bokeh: closer than the foreground layer, very low alpha, warm by day / teal by night */
    var nk = smooth(0.5, 0.9, tod);
    for (i = 0; i < BOKEH.length; i++) {
      p = BOKEH[i];
      p.x += p.vx * mdt; p.y += p.vy * mdt; var bm2 = p.r + 40;
      if (p.x < -bm2) p.x = AW + bm2; else if (p.x > AW + bm2) p.x = -bm2; if (p.y < -bm2) p.y = AH + bm2; else if (p.y > AH + bm2) p.y = -bm2;
      dpt(p.x, p.y, p.d, DP); sz = p.r * 2 * DP.s * Math.max(0.7, AW / 1440);
      a = p.a * (RM ? 1 : 0.8 + 0.2 * Math.sin(sec * 0.3 + p.ph));
      if (nk < 0.98) { gT.globalAlpha = a * (1 - nk); gT.drawImage(SP.bokW, DP.x - sz / 2, DP.y - sz / 2, sz, sz); }
      if (nk > 0.02) { gT.globalAlpha = a * nk; gT.drawImage(SP.bokT, DP.x - sz / 2, DP.y - sz / 2, sz, sz); }
      drew[1]++;
    }
    /* drifting seed / leaf: one at a time, every 6-15 s, sinusoidal flutter + slight rotation */
    gB.globalCompositeOperation = 'source-over'; gT.globalCompositeOperation = 'source-over';
    if (!RM && TK.day > 0.1) {
      if (!SEED.on) { SEED.t -= dt; if (SEED.t <= 0) spawnSeed(); }
      if (SEED.on) {
        SEED.t += dt; SEED.x += SEED.vx * dt; SEED.y += (Math.sin(SEED.t * 1.7 + SEED.ph) * 16 + 3) * dt;
        var sx = SEED.x + Math.sin(SEED.t * 0.9 + SEED.ph) * 14;
        if (SEED.x < -60) { SEED.on = false; SEED.t = rnd(ATMO.seed.every[0], ATMO.seed.every[1]); }   // countdown to the next one
        else {
          dpt(sx, SEED.y, SEED.d, DP); var rot = 0.5 * Math.sin(SEED.t * 1.3 + SEED.ph) + (SEED.leaf ? SEED.t * 1.2 : 0), cc = Math.cos(rot) * DPRC, ss = Math.sin(rot) * DPRC;
          sz = SEED.sz * (0.6 + SEED.d * 0.5); var tgS = useBack && SEED.d < 0.7 ? 0 : 1, gS = tgS ? gT : gB;
          gS.setTransform(cc, ss, -ss, cc, DP.x * DPRC, DP.y * DPRC); gS.globalAlpha = ATMO.seed.alpha * TK.day * (1 - smooth(AW - 80, AW + 40, SEED.x));
          gS.drawImage(SEED.leaf ? SP.leaf : SP.seed, -sz / 2, -sz / 2, sz, sz); gS.setTransform(DPRC, 0, 0, DPRC, 0, 0); drew[tgS]++;
        }
      }
    }
    gB.globalAlpha = 1; gT.globalAlpha = 1;
    prevDrew[0] = drew[0]; prevDrew[1] = drew[1];
  }

  /* ---- per-frame driver (called from the one rAF loop) ---- */
  var pShOp = -1, pShEl = $('.rw-shafts');
  function atmo(now, dt) {
    ASEC += dt; var sec = ASEC;
    if (clockMode) { clockT += dt; if (clockT > 20) { clockT = 0; var ct = clockTod(); if (Math.abs(ct - todTo) > 0.004) todTween(ct); } }
    if (todP < 1) { todP = Math.min(1, todP + dt / (RM ? 0.3 : ATMO.tweenSec)); tod = todFrom + (todTo - todFrom) * easeIO(todP); }
    if (Math.abs(tod - todApplied) > 0.0004) applyTod();
    if (artReady) {
      if (!RM && tod > 0.05 && PERF.skyFx) { skyAcc += dt; if (skyAcc > 0.08) { skyAcc = 0; drawSkyFx(sec); } }   // stars/clouds ~12 Hz on a reduced canvas; static under reduced motion (drawn on tod change)
      var so = 0.3 * TK.shaft * (RM ? 1 : 0.88 + 0.12 * Math.sin(sec * 0.45));
      if (PERF.shafts && Math.abs(so - pShOp) > 0.006) { pShOp = so; pShEl.style.opacity = so.toFixed(3); }
      if (PERF.lights) updLights(sec);
    }
    for (var i = 0; PERF.fog && i < FOG.length; i++) {                  // fog scroll
      var f = FOG[i]; f.off = (f.off + Math.abs(f.sh.speed) * dt * MK) % f.tile;
      var x = f.sh.speed > 0 ? -f.off : f.off - f.tile;
      if (Math.abs(x - f.last) > 0.1) { f.last = x; f.wrap.style.transform = 'translate3d(' + x.toFixed(1) + 'px,0,0)'; }
    }
    if (PERF.atmo) drawAtmo(sec, dt);
  }
  /* resize: debounced ~100 ms. Same width and height change < 15% (mobile URL bar) = camera re-measure only. */
  var rsW = innerWidth, rsH = innerHeight;
  function doResize() {
    tRs = 0; if (dead) return;
    var w = innerWidth, h = innerHeight;
    measureLayers();
    if (w === rsW && Math.abs(h - rsH) / rsH < 0.15) return;
    rsW = w; rsH = h;
    sizeCanvases();
    if (artReady) { layoutAnchors(); drawShafts(); } layoutFog(); todApplied = -1; skyAcc = 1;
  }
  on(window, 'resize', function () { clearTimeout(tRs); tRs = setTimeout(doResize, 100); });
  layoutFog();
  (function () {                                                    // grain: one static noise tile, made once
    var c = document.createElement('canvas'); c.width = c.height = 128; var g = c.getContext('2d'), id = g.createImageData(128, 128), k, v;
    for (k = 0; k < 128 * 128; k++) { v = Math.random() < 0.5 ? 0 : 255; id.data[k * 4] = id.data[k * 4 + 1] = id.data[k * 4 + 2] = v; id.data[k * 4 + 3] = Math.random() * 150; }
    g.putImageData(id, 0, 0); var gr = $('.rw-grain'); gr.style.backgroundImage = 'url(' + c.toDataURL() + ')'; gr.style.backgroundSize = '128px 128px';
  })();
  applyTod();

  /* ---------- dev aids: ?fps=1 overlay, ?perf=1 toggles (both URL-gated, appended to <body>, removed on destroy) ---------- */
  var FPSM = null;
  if (DEV && (qs.get('fps') === '1' || qs.get('perf') === '1')) {
    FPSM = { el: document.createElement('div'), buf: [], shown: 0, js: 0, jn: 0 };
    FPSM.el.style.cssText = 'position:fixed;left:8px;top:8px;z-index:200;padding:4px 8px;background:rgba(0,0,0,.8);color:#9f9;font:12px/1.3 Consolas,monospace;pointer-events:none;white-space:pre';
    FPSM.el.textContent = 'fps ...'; document.body.appendChild(FPSM.el);
    off.push(function () { FPSM.el.remove(); });
  }
  if (DEV && qs.get('perf') === '1') (function () {
    var box = document.createElement('div');
    box.style.cssText = 'position:fixed;left:8px;top:84px;z-index:300;padding:6px 8px;background:rgba(0,0,0,.85);color:#cfe;font:12px/1.5 Consolas,monospace;border:1px solid #3a5';
    var ITEMS = [
      ['layers', 'parallax layers (painted art)'], ['tints', 'tint canvases (dusk/night)'], ['skyBg', 'sky canvas'], ['skyFx', 'sky fx (stars/clouds)'],
      ['fog', 'fog'], ['atmo', 'atmosphere particles'], ['shafts', 'light shafts'], ['grain', 'grain'], ['vignette', 'vignette'],
      ['lights', 'windows / fires'], ['cam', 'camera motion']
    ];
    box.innerHTML = '<b style="display:block;color:#9f9;margin-bottom:2px">PERF toggles</b>' + ITEMS.map(function (it) { return '<label style="display:flex;gap:6px;align-items:center;cursor:pointer;white-space:nowrap"><input type="checkbox" data-k="' + it[0] + '" checked>' + it[1] + '</label>'; }).join('');
    document.body.appendChild(box);
    off.push(function () { box.remove(); });
    function vis(sel, o) { [].forEach.call(root.querySelectorAll(sel), function (e) { e.style.visibility = o ? '' : 'hidden'; }); }
    function disp(sel, o) { [].forEach.call(root.querySelectorAll(sel), function (e) { e.style.display = o ? '' : 'none'; }); }
    box.addEventListener('change', function (e) {
      var k = e.target.dataset.k, o = e.target.checked; if (!k) return; PERF[k] = o ? 1 : 0;
      if (k === 'layers') vis('.rw-paint', o);
      else if (k === 'tints' || k === 'skyBg' || k === 'skyFx') todApplied = -1;
      else if (k === 'fog') vis('.fogL', o);
      else if (k === 'atmo') { if (ATMO.enabled) disp('.rw-dust,.rw-atmo', o); }
      else if (k === 'shafts') vis('.rw-shafts', o);
      else if (k === 'grain') disp('.rw-grain', o);
      else if (k === 'vignette') disp('.rw-vig', o);
      else if (k === 'lights') disp('.anc', o);
    });
  })();
  function fpsTick(now, raw) {                                      // average FPS + worst frame over the last 2 s
    var b = FPSM.buf, i, worst = 0;
    if (raw < 1000) b.push([now, raw]);
    while (b.length && now - b[0][0] > 2000) b.shift();
    if (now - FPSM.shown < 500 || b.length < 2) return;
    FPSM.shown = now; for (i = 0; i < b.length; i++) if (b[i][1] > worst) worst = b[i][1];
    var span = b[b.length - 1][0] - b[0][0];
    FPSM.el.textContent = 'avg ' + ((b.length - 1) / span * 1000).toFixed(1) + ' fps\nworst ' + worst.toFixed(1) + ' ms (' + (1000 / worst).toFixed(0) + ' fps)\njs ' + (FPSM.jn ? (FPSM.js / FPSM.jn).toFixed(2) : '0') + ' ms/frame';
    FPSM.js = 0; FPSM.jn = 0;
  }

  /* ---------- the ONE rAF loop ---------- */
  var last = performance.now();
  on(document, 'visibilitychange', function () { last = performance.now(); });
  function frame(now) {
    if (dead || stopped) return;
    raf = requestAnimationFrame(frame);
    var raw = now - last; last = now;
    if (document.hidden) return;                                    // tab hidden: all motion (camera, tween, particles) is paused
    try {
      var dt = Math.min(0.05, raw / 1000);
      if (FPSM) fpsTick(now, raw);
      var j0 = FPSM ? performance.now() : 0;
      if (PERF.cam) camera(now, dt);
      atmo(now, dt);
      if (FPSM) { FPSM.js += performance.now() - j0; FPSM.jn++; }
    } catch (err) {                                                 // never keep throwing every frame: stop the loop, show the gradient
      stopped = true; cancelAnimationFrame(raf); fallback();
      console.warn('[world] loop stopped after an error', err);
    }
  }
  raf = requestAnimationFrame(frame);

  /* ---------- public handle ---------- */
  return {
    nudge: function (dx, dy) { nTx = +dx || 0; nTy = +dy || 0; },
    destroy: destroy
  };
  } catch (err) {                                                   // construction failed midway: undo what was added, then let the caller decide
    destroy();
    throw err;
  }
}
