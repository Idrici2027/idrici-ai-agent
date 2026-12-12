// النقطة 1: العالم لا يتوقف عند فتح/إغلاق الجامعة والسوق والمكتبة ودار الثقافة، ولا تتضاعف حلقات الرسم.
// يختبر المحرك الفعلي (world_render.js) بطابور rAF حقيقي الشكل (قابل للإفلات والتأخير) وساعة جدار قابلة للتحكم.
const fs = require('fs'), path = require('path');
const dir = path.join(__dirname, '..', 'assets', 'world');
const R = require(path.join(dir, 'world_render.js'));
const seed = JSON.parse(fs.readFileSync(path.join(dir, 'robots_seed.json'), 'utf8'));
let pass = 0, fail = 0;
function ok(c, m) { if (c) { pass++; console.log('  ok  -', m); } else { fail++; console.log('  FAIL-', m); } }

function el() { const o = { style: { setProperty() {} }, children: [], className: '', textContent: '', classList: { toggle() {} }, appendChild(c) { this.children.push(c); }, addEventListener(t, f) { (this.l = this.l || {})[t] = f; }, getBoundingClientRect() { return { left: 0, top: 0, width: 360, height: 300 }; }, setAttribute() {}, clientWidth: 360, clientHeight: 300 }; return o; }
function build() {
  const gl = new Proxy({}, { get(t, k) {
    if (k === 'getShaderParameter' || k === 'getProgramParameter') return () => true;
    if (k === 'getAttribLocation') return (p, n) => ({ aPos: 0, aNor: 1, aCol: 2 }[n]);
    if (typeof k === 'string' && /^[A-Z_0-9]+$/.test(k)) return 1;
    return () => ({});
  } });
  const ids = {}; ['overlay', 'clock', 'card', 'cardName', 'cardAct', 'cardSub', 'bOver', 'bNemo', 'bHouse', 'bIn', 'bOut', 'cFollow', 'cHouse', 'cClose'].forEach(i => ids[i] = el());
  const canvas = el(); canvas.getContext = () => gl;
  const doc = { getElementById: i => ids[i], createElement: () => el() };
  const env = { wall: 0, queue: [] };
  const win = { devicePixelRatio: 2, requestAnimationFrame: f => { env.queue.push(f); return env.queue.length; }, performance: { now: () => env.wall } };
  const posts = [];
  const app = R.create({ document: doc, window: win, canvas, bridge: m => posts.push(m) });
  app.load(JSON.stringify({ records: seed, clockMinutes: 9 * 60 }));
  env.app = app; env.posts = posts;
  // «إطار» متصفح: ينفّذ كل النداءات المعلّقة وقتها (ما سيُضاف أثناء التنفيذ ينتظر الإطار التالي)
  env.step = function (ms) { env.wall += ms || 40; const q = env.queue; env.queue = []; q.forEach(f => f(env.wall)); return q.length; };
  env.frames = function (n, ms) { for (let i = 0; i < n; i++) env.step(ms || 40); };
  env.clock = () => app._state().world.clock.minutes;
  return env;
}

// 1) تشغيل عادي: حلقة واحدة، والساعة تتقدم
let e = build();
e.app.setActive(true); e.frames(50);
let c0 = e.clock(); e.frames(50); let c1 = e.clock();
ok(c1 > c0, 'الساعة تتقدم أثناء التشغيل (' + c0.toFixed(2) + ' → ' + c1.toFixed(2) + ')');
ok(e.step(40) === 1, 'حلقة رسم واحدة فقط مجدولة');

// 2) تبديل سريع false/true قبل تنفيذ النداء المعلّق لا يضاعف الحلقات (كان يضاعف التحديث)
e = build(); e.app.setActive(true); e.frames(10);
for (let i = 0; i < 25; i++) { e.app.setActive(false); e.app.setActive(true); }
const pending = e.queue.length; e.step(40);
ok(e.queue.length === 1, 'بعد 25 تبديلاً سريعاً بقيت حلقة واحدة فقط (المعلّق قبل التنفيذ=' + pending + '، بعده=' + e.queue.length + ')');
const cA = e.clock(); e.frames(100); const cB = e.clock();
const mpsExpected = 100 * 0.04; // ثواني حقيقية
const rate = (cB - cA) / mpsExpected;
e.app.setActive(false); e.app.setActive(true); e.frames(1);
const e2 = build(); e2.app.setActive(true); e2.frames(5); const d0 = e2.clock(); e2.frames(100); const rate2 = (e2.clock() - d0) / mpsExpected;
ok(Math.abs(rate - rate2) / rate2 < 0.05, 'سرعة الساعة بعد التبديلات السريعة = سرعتها الطبيعية (' + rate.toFixed(3) + ' مقابل ' + rate2.toFixed(3) + ' د/ث)');

// 3) فتح/إغلاق لوحات العالم (رسائل ui:agents_* لا تمس المحرك) ثم استمرار الساعة دون إعادة إنشاء عالم
e = build(); e.app.setActive(true); e.frames(20);
const worldRef = e.app._state().world, startsBefore = e.app.loopInfo().starts;
['الجامعة', 'السوق', 'المكتبة', 'دار الثقافة', 'الاقتصاد', 'مخبر الأبحاث'].forEach(function (panel) {
  const before = e.clock();
  e.posts.push('ui:agents_open'); e.frames(30); // اللوحة مفتوحة: العالم يعمل خلفها
  ok(e.clock() > before, 'الساعة تتقدم والعالم يعمل خلف لوحة ' + panel);
  e.posts.push('ui:agents_closed'); e.frames(10);
});
ok(e.app._state().world === worldRef, 'نفس كائن العالم بعد فتح/إغلاق كل اللوحات (لا عالم جديد ولا فقد حالة)');
ok(e.app.loopInfo().starts === startsBefore, 'لم تُنشأ حلقة جديدة عند فتح/إغلاق اللوحات');

// 4) إعادة تركيب الـWebView: «مخفي» ثم ضياع حدث «ظاهر» → الحارس يستأنف دون عالم جديد
e = build(); e.app.setActive(true); e.frames(20);
const wr = e.app._state().world; e.app.setActive(false); // visibilitychange: hidden
const cf = e.clock(); e.frames(30);
ok(e.clock() === cf, 'أثناء الإخفاء الفعلي لا رسم ولا تحديث');
ok(e.app.ensureRunning() === 'started', 'ensureRunning يعيد تشغيل حلقة متوقفة (الحدث «ظاهر» ضاع)');
e.frames(30);
ok(e.clock() > cf && e.app._state().world === wr, 'الساعة تعاود التقدم من حيث توقفت بنفس العالم');
ok(e.app.ensureRunning() === 'ok', 'ensureRunning لا يضاعف حلقة تعمل');

// 5) إطارات متوقفة بصمت (نداء rAF ضاع) مع بقاء running=true → الحارس يعيد حلقة بجيل جديد
e = build(); e.app.setActive(true); e.frames(10);
e.queue = []; // ضاع النداء المعلّق
const cs = e.clock(); e.wall += 5000;
ok(e.app.ensureRunning(2500) === 'restarted', 'الحارس يكتشف تجمد الإطارات (>2.5ث) ويعيد الحلقة');
e.frames(30); ok(e.clock() > cs, 'الساعة تتقدم بعد إعادة الحلقة');
ok(e.step(40) === 1, 'حلقة واحدة بعد الاستعادة');

// 6) تكرار activate() من Flutter (setActive(true) متكرر) لا ينشئ حلقات
e = build(); for (let i = 0; i < 40; i++) e.app.setActive(true);
ok(e.queue.length === 1 && e.app.loopInfo().starts === 1, '40 استدعاء setActive(true) = حلقة واحدة');

// 7) الخروج الحقيقي يوقف كل شيء ويحفظ
e = build(); e.app.setActive(true); e.frames(10); const pn = e.posts.length;
e.app.setActive(false); e.frames(10);
ok(e.posts.slice(pn).some(m => m.indexOf('save:') === 0), 'الخروج الحقيقي يحفظ الحالة');
ok(e.step(40) === 0 || e.queue.length === 0, 'الخروج الحقيقي يوقف حلقة الرسم تماماً');

console.log('\n' + pass + ' passed, ' + fail + ' failed'); process.exit(fail ? 1 : 0);
