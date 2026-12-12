// دار الثقافة على الخريطة + ربط المحرك المحلي بخطة الخادم (server-authoritative) + حالة الثقافة. node test_world/server_sim_test.js
const fs = require('fs'), path = require('path');
const dir = path.join(__dirname, '..', 'assets', 'world');
const E = require(path.join(dir, 'world_engine.js')), Cul = require(path.join(dir, 'world_culture_client.js'));
const L = E.layout;
const seed = JSON.parse(fs.readFileSync(path.join(dir, 'robots_seed.json'), 'utf8'));
let pass = 0, fail = 0;
function ok(c, m) { if (c) { pass++; console.log('  ok  -', m); } else { fail++; console.log('  FAIL-', m); } }
const mk = () => new E.World(JSON.parse(JSON.stringify(seed)), { minutesPerSecond: 1.2 });
const plan = (w, act, fresh = true, ids) => ({ ok: true, stale: !fresh, health: { state: fresh ? 'ok' : 'down', reasons: [] }, snapshot: { worldMinutes: w.clock.minutes, agents: w.robots.filter(r => !ids || ids.includes(r.id)).map(r => ({ id: r.id, activity: act, place: 'culture', mood: 0.6, energy: 0.8, goals: [], why: [] })) }, events: [] });

// 1) المبنى على الخريطة ومتصل بالشارع وضمن الحدود
const P = L.places.culture;
ok(!!P && P.nameAr === 'دار الثقافة' && P.kind === 'public', 'دار الثقافة موجودة كمكان عام');
ok(P.spots.filter(s => s.act === 'read_culture').length === 4 && P.spots.some(s => s.act === 'observe'), '4 مقاعد قراءة + نقاط تصفح الرفوف');
ok(P.labelPos.x > L.BOUNDS.x0 && P.labelPos.x < L.BOUNDS.x1 && P.labelPos.z > L.BOUNDS.z0 && P.labelPos.z < L.BOUNDS.z1, 'الملصق داخل حدود العالم');
const adj = {}; L.edges.forEach(e => { const a = e.a || e[0], b = e.b || e[1]; (adj[a] = adj[a] || []).push(b); (adj[b] = adj[b] || []).push(a); });
const seen = new Set(['st2:-420']), q = ['st2:-420']; while (q.length) { const n = q.pop(); (adj[n] || []).forEach(t => { if (!seen.has(t)) { seen.add(t); q.push(t); } }); }
ok(P.spots.every(s => seen.has(s.node)) && seen.has('cu:gate'), 'كل نقاط دار الثقافة قابلة للوصول من الشارع');
const overlaps = (a, b) => !(a.x1 < b.x0 || b.x1 < a.x0 || a.z1 < b.z0 || b.z1 < a.z0);
ok(!overlaps(P.rect, L.places.univ.rect) && !overlaps(P.rect, L.places.market.rect) && !overlaps(P.rect, L.places.stadium.rect), 'لا تداخل مع الجامعة والسوق والملعب');

// 2) خطة خادم حديثة تقود الوكلاء فعلاً إلى دار الثقافة (حركة حقيقية لا تغيير نص)
let w = mk(); w.clock.minutes = 24 * 60 * 2 + 10 * 60;            // يوم عمل 10:00
const free = {}; w.robots.forEach(r => free[r.id] = 1);
let res = w.applyServerSim(plan(w, 'culture')); ok(res.ok && !res.stale, 'تطبيق خطة خادم حديثة');
const visited = {}, acts = {}; let steered0 = w.stats.serverSteered || 0;
for (let i = 0; i < 9000; i++) { w.update(0.1); if (i % 900 === 0) w.applyServerSim(plan(w, 'culture')); w.robots.forEach(r => { if (r.place === 'culture') visited[r.id] = 1; if (r.curAct === 'read_culture') acts[r.id] = 1; }); }
ok(Object.keys(visited).length >= 4, 'وكلاء كثيرون زاروا دار الثقافة فعلاً (' + Object.keys(visited).length + ')');
ok(Object.keys(acts).length >= 3, 'وكلاء قرؤوا على مقاعد القراءة (read_culture) (' + Object.keys(acts).length + ')');
ok((w.stats.serverSteered || 0) > steered0, 'القرار صدر من تضخيم خطة الخادم (serverSteered=' + w.stats.serverSteered + ')');
ok(w.stats.planFails === 0 && w.stats.trespassBlocked === 0, 'بلا فشل مسار ولا تعدٍّ على المنازل');

// 3) خادم متوقف/قديم → لا توجيه (قرار محلي) ويُعلَن stale
w = mk(); w.clock.minutes = 2 * 1440 + 10 * 60; res = w.applyServerSim(plan(w, 'culture', false));
ok(res.stale === true && w.serverPlan.fresh === false, 'خطة قديمة تُعلَن stale');
for (let i = 0; i < 6000; i++) w.update(0.1);
ok(!(w.stats.serverSteered > 0), 'بلا توجيه من خطة قديمة (القرار محلي)');
res = w.applyServerSim({ ok: false, error: { code: 'network' } }); ok(res.ok === false && w.serverSim.stale && w.serverSim.fails >= 1, 'فشل المزامنة يُعلَّم stale ولا يمسح الحالة');
ok(w.robots.length === 10, 'لم يُفقد أي وكيل');

// 4) الأحداث: cursor idempotent، حوارات تصل كفقاعات متتابعة، وتجارب تُسجَّل
w = mk(); w.clock.minutes = 2 * 1440 + 10 * 60; const a = w.robots[0].id, b = w.robots[1].id;
const ev = [{ seq: 5, kind: 'dialogue', agentId: a, otherId: b, minutes: w.clock.minutes, text: 'x', payload: { lines: [{ speaker: a, text: 'مرحباً يا صديقي، قرأت اليوم شيئاً مفيداً' }, { speaker: b, text: 'أخبرني المزيد عنه' }] } }, { seq: 6, kind: 'reading', agentId: a, minutes: w.clock.minutes, text: 'قرأ «ورقة» في دار الثقافة' }];
const p1 = Object.assign(plan(w, 'rest'), { events: ev }); const r1 = w.applyServerSim(p1); const r2 = w.applyServerSim(p1);
ok(r1.applied === 2 && r2.applied === 0 && w.serverSim.cursor === 6, 'cursor يمنع تكرار الأحداث (2 ثم 0)');
const bubbles = []; w.on(e => { if (e.type === 'bubble') bubbles.push(e); }); for (let i = 0; i < 120; i++) w.update(0.1);
ok(bubbles.length >= 2 && bubbles[0].id === a && bubbles.some(x => x.id === b), 'سطرا الحوار ظهرا بالتتابع للمتحدثين الصحيحين');
ok(w.serverSim.ring.length === 2, 'سجل الأحداث محفوظ');
const big = Array.from({ length: 400 }, (_, i) => ({ seq: 100 + i, kind: 'move', agentId: a, minutes: 1, text: 't' + i })); w.applyServerSim(Object.assign(plan(w, 'rest'), { events: big })); ok(w.serverSim.ring.length <= 300, 'سقف سجل الأحداث 300');
ok(w.applyServerSim(plan(w, 'rest', true, ['ghost'])).ok, 'وكيل غير معروف في اللقطة لا يكسر المحرك');

// 5) حالة الثقافة
const C = {}; let r;
r = Cul.apply(C, { type: 'status', ok: true, data: { auto: true, providers: { openalex: { configured: true }, google_cse: { configured: false, note: 'x' } }, agents: [{ agentId: 'nemo', sources: 2, learnings: 1, dailyCap: 6, usedToday: 1 }] } });
ok(r.ok && C.culture.agents.nemo.status.sources === 2 && C.culture.providers.google_cse.configured === false, 'حالة الثقافة تُحفظ كما أرسلها الخادم');
r = Cul.apply(C, { type: 'search', agentId: 'nemo', ok: true, data: { provider: 'arxiv', query: 'q', found: 1, sources: [{ id: 'cs:1', title: 'T', url: 'https://arxiv.org/abs/1', verification: 'metadata_verified' }], learnings: [{ id: 'cl:1', text: 'تعلّم' }] } });
ok(C.culture.agents.nemo.sources[0].id === 'cs:1' && C.culture.agents.nemo.learnings.length === 1 && C.culture.busy.nemo === false, 'نتيجة بحث تُضاف وتُنهي حالة الانشغال');
r = Cul.apply(C, { type: 'search', agentId: 'nemo', ok: false, error: { code: 'daily_cap', message: 'بلغ السقف' } });
ok(r.ok === false && C.culture.error.code === 'daily_cap' && C.culture.agents.nemo.sources.length === 1, 'الخطأ يُعرض ولا يمسح المعرفة المحفوظة');
ok(Cul.apply({}, null).ok === false && Cul.apply({}, { type: 'x', ok: true }).ok === true, 'حمولة فاسدة لا تكسر');

console.log('\n' + pass + ' passed, ' + fail + ' failed'); process.exit(fail ? 1 : 0);
