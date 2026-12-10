// تكامل المجتمع مع المحرك (Node): node test_world/society_engine_test.js
const fs = require('fs'), path = require('path');
const dir = path.join(__dirname, '..', 'assets', 'world');
const E = require(path.join(dir, 'world_engine.js')), L = E.layout, Soc = E.society;
const seed = JSON.parse(fs.readFileSync(path.join(dir, 'robots_seed.json'), 'utf8'));
let pass = 0, fail = 0;
function ok(c, m) { if (c) { pass++; console.log('  ok  -', m); } else { fail++; console.log('  FAIL-', m); } }

const w = new E.World(JSON.parse(JSON.stringify(seed)), { minutesPerSecond: 1.2 });
const evs = []; w.on(e => { if (['match_call', 'match_start', 'goal', 'match_end', 'match_released', 'study', 'shop'].includes(e.type)) evs.push(e); });
let trespass = 0, sawClock = new Set(), sawGather = false, userCallDuringMatch = null, maxBadNaN = 0, sawFlash = false;
const dt = 0.1, DAYS = 3, steps = Math.floor(DAYS * 1440 / 1.2 / dt);
for (let i = 0; i < steps; i++) {
  w.update(dt);
  const mv = w.matchView();
  if (mv) {
    if (mv.phase === 'gather') sawGather = true;
    if (mv.clock) sawClock.add(mv.clock);
    if (mv.flash) sawFlash = true;
    if (mv.phase === 'play' && userCallDuringMatch === null && mv.clock < '04:30') userCallDuringMatch = w.userCall('nemo', 0, 0);
  }
  for (const r of w.robots) {
    if (!isFinite(r.x) || !isFinite(r.z)) maxBadNaN++;
    for (const h of L.houses) if (h.lockId !== r.rec.identity.keyId && E.pointInRect(r.x, r.z, h.rect, 0.05)) trespass++;
  }
}
const soc = w.society, ms = soc.matches;
console.log('   matches:', ms.length, 'univLog:', soc.univLog.length, 'marketLog:', soc.marketLog.length, 'aborted:', soc.abortedMatches);
ok(maxBadNaN === 0 && trespass === 0, 'لا NaN ولا تعدٍّ على المنازل أثناء المجتمع');
ok(ms.length >= 2, 'جرت مباريات مجدولة يومياً: ' + ms.length);
ok(evs.some(e => e.type === 'match_call') && sawGather, 'مرحلة الاستدعاء إلى الملعب');
ok(ms.every(m => m.teams[0].players.length === 5 && m.teams[1].players.length === 5 && m.duration === 120), 'كل مباراة 5×5 ومدتها 120 ثانية (دقيقتان)');
ok(ms.every(m => m.teams[0].color !== m.teams[1].color), 'لون مختلف لكل فريق');
ok(ms.length < 2 || JSON.stringify(ms[0].teams.map(t => t.name + t.players.map(p => p.id).join())) !== JSON.stringify(ms[1].teams.map(t => t.name + t.players.map(p => p.id).join())), 'تشكيل الفرق/الألوان يتغير بين المباريات');
ok(sawClock.has('02:00') || sawClock.has('01:59'), 'العداد يبدأ من 02:00 (120 ثانية)'); ok(sawClock.has('00:00'), 'العداد ينتهي عند 00:00');
ok(ms.every(m => m.score.length === 2 && ['A', 'B', 'D'].includes(m.result)), 'نتيجة نهائية (فوز أو تعادل) لكل مباراة');
ok(ms.every(m => m.score[0] + m.score[1] === m.events.filter(e => e.type === 'goal').length), 'عدد الأحداث = مجموع الأهداف');
ok(evs.filter(e => e.type === 'goal').length === ms.reduce((a, m) => a + m.score[0] + m.score[1], 0), 'كل أهداف السجلات النهائية بُثّت كأحداث');
ok(userCallDuringMatch === false, 'اللاعب في المباراة لا يُستدعى (المحادثة العادية غير متأثرة)');
ok(w.robots.every(r => !r.mt) && !w.match, 'يُفرج عن الجميع بعد المباراة وتستأنف الحياة');
w.robots.forEach(r => {
  ok(r.rec.sport.matches.length === ms.length, r.id + ': ' + r.rec.sport.matches.length + ' مباراة في سجله', true);
});
ok(w.robots.every(r => r.rec.memory.private.some(m => m.kind === 'match')), 'كل وكيل يتذكر مبارياته (ذكرى kind=match)');
const m0 = ms[0], nm = w.byId.nemo.rec;
ok(nm.memory.private.some(x => x.kind === 'match' && x.source.ref == m0.no && x.text.indexOf('المباراة رقم ' + m0.no) >= 0), 'ذكرى Nemo تحمل رقم المباراة والمصدر');
ok(new Set(w.robots.map(r => r.rec.memory.private.map(x => x.id).join())).size === 10, 'ذكريات كل وكيل مستقلة');
// الجامعة والسوق
const studied = w.robots.filter(r => r.rec.univ.history.some(h => h.type === 'lesson'));
ok(studied.length >= 5, 'درس وكلاء فعلاً في الجامعة: ' + studied.length);
ok(w.robots.some(r => r.rec.knowledge.some(k => k.source && k.source.type === 'lesson')), 'معارف من الدروس بمصادرها');
ok(soc.marketLog.length > 5 && w.robots.filter(r => r.rec.wallet.log.some(l => l.type === 'buy')).length >= 4, 'مشتريات فعلية من السوق');
ok(Object.keys(soc.market.shops).length === 12, 'مخزون 12 محلاً محفوظ');
ok(w.robots.every(r => r.rec.wallet.log.some(l => l.type === 'income')), 'مصروف يومي لكل وكيل');
// الاستمرارية بعد إعادة التشغيل
const recs = w.collect(true), sj = JSON.parse(JSON.stringify(w.collectSociety(true)));
const w2 = new E.World(Object.keys(recs).map(k => JSON.parse(JSON.stringify(recs[k]))), { minutesPerSecond: 1.2, society: sj, startMinutes: w.clock.minutes });
ok(w2.society.matches.length === ms.length && w2.society.nextMatchNo === ms.length + 1, 'السجلات تُستعاد بعد إعادة التشغيل (مباريات)');
ok(w2.byId.nemo.rec.sport.matches.length === nm.sport.matches.length && w2.byId.nemo.rec.univ.history.length === nm.univ.history.length, 'سجل Nemo الشخصي مستعاد');
const k1 = nm.knowledge.length; w2.update(0.1); ok(w2.byId.nemo.rec.knowledge.length >= k1, 'لا فقد ولا تكرار عند الاستعادة');
// ترقية سجل قديم (قبل المجتمع) بلا حذف بياناته
const old = JSON.parse(JSON.stringify(seed)); old[2].knowledge.push({ id: 'oldk', topic: 'قديم', text: 'معلومة قديمة', public: false, from: 'self', learnedAt: 3 }); old[2].memory.private.push({ id: 'met_zayd', text: 'التقيتُ زيد', t: 5, importance: 0.4 });
const w3 = new E.World(old, { minutesPerSecond: 1.2 });
const n3 = w3.byId.nemo.rec; ok(n3.knowledge.some(k => k.id === 'oldk') && n3.memory.private.some(m => m.id === 'met_zayd') && n3.profile && n3.univ, 'سجل قديم يُرقّى دون حذف بياناته');
// تقاطع: بدء مباراة يدوي
const w4 = new E.World(JSON.parse(JSON.stringify(seed)), { minutesPerSecond: 1.2, startMinutes: 12 * 60 });
const sres = w4.startMatch({ trigger: 'manual' }); ok(sres.ok, 'بدء مباراة يدوي');
ok(w4.startMatch().ok === false, 'لا مباراتان معاً');
for (let i = 0; i < 8000 && w4.society.matches.length < 1; i++) w4.update(0.1);
ok(w4.society.matches.length === 1 && w4.society.matches[0].trigger === 'manual', 'المباراة اليدوية تنتهي وتُسجَّل');
const w5 = new E.World(JSON.parse(JSON.stringify(seed)), { minutesPerSecond: 1.2, startMinutes: 23 * 60 }); ok(w5.startMatch().ok === false, 'الملعب مغلق ليلاً: لا مباراة');
console.log('\n' + pass + ' passed, ' + fail + ' failed'); process.exit(fail ? 1 : 0);
