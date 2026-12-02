// اختبار المُصيِّر بواجهة WebGL/DOM وهمية: يتأكد من عدم وجود أخطاء برمجية في مسار
// الإنشاء/التحميل/الرسم/اللمس/الكاميرا. (لا يتحقق من المظهر البصري الفعلي.)
const fs = require('fs'), path = require('path');
const dir = path.join(__dirname, '..', 'assets', 'world');
const R = require(path.join(dir, 'world_render.js'));
const seed = JSON.parse(fs.readFileSync(path.join(dir, 'robots_seed.json'), 'utf8'));
let pass = 0, fail = 0;
function ok(c, m) { if (c) { pass++; console.log('  ok  -', m); } else { fail++; console.log('  FAIL-', m); } }

// ---- math
const M = R.math, cam = new R.Camera();
const asp = 1.2, W = 360, H = 300;
const vp = cam.matrix(asp);
const c = M.project(vp, cam.tx, 0, cam.tz, W, H);
ok(c && Math.abs(c.x - W / 2) < 1 && Math.abs(c.y - H / 2) < 1, 'camera target projects to screen centre');
const g = cam.groundHit(W / 2, H / 2, W, H);
ok(g && Math.abs(g.x - cam.tx) < 0.01 && Math.abs(g.z - cam.tz) < 0.01, 'groundHit at centre returns the target');
// round trip: project a ground point and unproject
[[10, 5], [-20, 20], [30, 0]].forEach(p => {
  const s = M.project(vp, p[0], 0, p[1], W, H); const gh = cam.groundHit(s.x, s.y, W, H);
  ok(gh && Math.hypot(gh.x - p[0], gh.z - p[1]) < 0.05, `ground point (${p}) unprojects back`);
});
// whole neighbourhood visible in overview
const Lx = require(path.join(dir, 'world_layout.js'));
let allVisible = true;
for (const h of Lx.houses) { const s = M.project(vp, h.cx, 0, h.cz, W, H); if (!s || s.x < 0 || s.x > W || s.y < 0 || s.y > H) allVisible = false; }
for (const k in Lx.places) { const pl = Lx.places[k]; const s = M.project(vp, pl.labelPos.x, 0, pl.labelPos.z, W, H); if (!s || s.x < 0 || s.x > W || s.y < 0 || s.y > H) allVisible = false; }
ok(allVisible, 'overview camera frames all 10 houses and 3 public places in a 360x300 viewport');
const sd = R.buildStatic(Lx.boxes); ok(sd.length === Lx.boxes.length * 36 * 9 && sd.every(Number.isFinite), 'static mesh finite (' + Lx.boxes.length + ' boxes, ' + (sd.length / 9) + ' vertices)');

// ---- fake GL + DOM
const calls = {};
const gl = new Proxy({}, { get(t, k) {
  if (k === 'getShaderParameter' || k === 'getProgramParameter') return () => true;
  if (k === 'getAttribLocation') return (p, n) => ({ aPos: 0, aNor: 1, aCol: 2 }[n]);
  if (typeof k === 'string' && /^[A-Z_0-9]+$/.test(k)) return 1;
  return (...a) => { calls[k] = (calls[k] || 0) + 1; return {}; };
} });
function el() { const o = { style: { setProperty() {} }, children: [], className: '', textContent: '', classList: { toggle() {} }, appendChild(c) { this.children.push(c); }, addEventListener(t, f) { (this.l = this.l || {})[t] = f; }, getBoundingClientRect() { return { left: 0, top: 0 }; }, clientWidth: 360, clientHeight: 300, width: 0, height: 0, setPointerCapture() {} }; return o; }
const ids = {}; ['overlay', 'clock', 'card', 'cardName', 'cardAct', 'cardSub', 'bOver', 'bNemo', 'bHouse', 'bIn', 'bOut', 'cFollow', 'cHouse', 'cClose'].forEach(i => ids[i] = el());
const canvas = el(); canvas.getContext = () => gl;
const doc = { getElementById: i => ids[i], createElement: () => el() };
let rafCb = null; const win = { devicePixelRatio: 3, requestAnimationFrame: f => { rafCb = f; }, performance: { now: () => 0 } };
const posts = [];
const app = R.create({ document: doc, window: win, canvas, bridge: m => posts.push(m) });
app.load(JSON.stringify({ records: seed, clockMinutes: 9 * 60 }));
ok(posts.includes('ready'), 'load() reports ready to the host');
ok(app._state().world.robots.length === 10, 'world built from 10 records');
app.setActive(true);
let t = 1000;
for (let i = 0; i < 400; i++) { t += 40; rafCb(t); }
ok(calls.drawArrays > 400 * 10, 'frames drew geometry (' + calls.drawArrays + ' draw calls over 400 frames)');
ok(canvas.width === Math.round(360 * 1.5), 'canvas resolution capped at DPR 1.5 even on DPR 3 screens');
const perFrame = calls.drawArrays / (calls.clear || 1); ok(perFrame < 200, 'draw calls per frame ' + perFrame.toFixed(0) + ' (< 200)');
// follow Nemo
ids.bNemo.l.click(); const st = app._state();
ok(st.cam.mode === 'follow' && st.cam.followId === 'nemo', 'follow-Nemo button enters follow mode');
const nemo = st.world.byId.nemo;
for (let i = 0; i < 300; i++) { t += 40; rafCb(t); }
ok(Math.hypot(st.cam.tx - nemo.x, st.cam.tz - nemo.z) < 6, 'camera target tracks Nemo (' + Math.hypot(st.cam.tx - nemo.x, st.cam.tz - nemo.z).toFixed(2) + ')');
// touch: drag rotates, pinch zooms, tap picks
const yaw0 = st.cam.gyaw;
canvas.l.pointerdown({ pointerId: 1, clientX: 100, clientY: 100 }); canvas.l.pointermove({ pointerId: 1, clientX: 140, clientY: 100 }); canvas.l.pointerup({ pointerId: 1, clientX: 140, clientY: 100 });
ok(st.cam.gyaw !== yaw0, 'one-finger drag rotates camera');
const d0 = st.cam.gdist;
canvas.l.pointerdown({ pointerId: 1, clientX: 100, clientY: 100 }); canvas.l.pointerdown({ pointerId: 2, clientX: 200, clientY: 100 });
canvas.l.pointermove({ pointerId: 2, clientX: 220, clientY: 100 }); canvas.l.pointermove({ pointerId: 2, clientX: 260, clientY: 100 });
canvas.l.pointerup({ pointerId: 1, clientX: 100, clientY: 100 }); canvas.l.pointerup({ pointerId: 2, clientX: 260, clientY: 100 });
ok(st.cam.gdist < d0, 'pinch-out zooms in');
// tap on Nemo's projected position selects him
ids.bOver.l.click(); for (let i = 0; i < 200; i++) { t += 40; rafCb(t); }
const vp2 = st.cam.matrix(canvas.width / canvas.height); const s2 = M.project(vp2, nemo.x, 1.0, nemo.z, 360, 300);
app._pick(s2.x, s2.y); ok(app._state().selected === 'nemo', 'tapping a robot selects it');
app._pick(2, 2); ok(app._state().selected === null || app._state().selected !== 'nemo', 'tapping empty ground deselects/moves selection');
ids.bOver.l.click(); ok(app._state().cam.mode === 'overview', 'overview button returns to whole-neighbourhood view');
// summon via bridge API
app.nemoCall(); for (let i = 0; i < 20; i++) { t += 40; rafCb(t); }
ok(nemo.summoned && nemo.bubble && nemo.bubble.kind === 'thinking', 'nemoCall puts Nemo into listening state');
app.nemoReply('أهلاً بك'); ok(nemo.bubble.kind === 'ai', 'nemoReply shows an AI-marked bubble');
// pause / save
posts.length = 0; app.setActive(false);
const saved = posts.find(m => m.startsWith('save:')); ok(!!saved, 'pausing flushes a save to the host');
const payload = JSON.parse(saved.slice(5)); ok(Object.keys(payload.robots).length === 10 && isFinite(payload.clockMinutes), 'save payload has 10 independent robot records + clock');
const before = calls.drawArrays; for (let i = 0; i < 10; i++) { t += 40; rafCb && rafCb(t); } ok(calls.drawArrays === before, 'render loop is fully stopped while inactive (battery)');
console.log(`\n${pass} passed, ${fail} failed`); process.exit(fail ? 1 : 0);
