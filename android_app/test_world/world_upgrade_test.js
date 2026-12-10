/* eslint-disable */
// اختبارات ترقية العالم (الهوية، الترحيل، مدة المباراة، ...). تشغيل: node android_app/test_world/world_upgrade_test.js
'use strict';
const fs = require('fs'), path = require('path');
const E = require('../assets/world/world_engine.js');
const Soc = require('../assets/world/world_society.js');
const C = require('../assets/world/world_curriculum.js');
const ASSET = path.join(__dirname, '..', 'assets', 'world');
const seed = JSON.parse(fs.readFileSync(path.join(ASSET, 'robots_seed.json'), 'utf8'));
// لقطة حفظ حقيقية أنتجها كود rp1 الأصلي بعد يوم ونصف (سجلات قديمة بهوية قديمة وذكريات وعلاقات وتقدم دراسة)
const legacySaved = JSON.parse(fs.readFileSync(path.join(__dirname, 'fixtures', 'legacy_saved_rp1.json'), 'utf8'));
const legacy = legacySaved.records;
const clone = o => JSON.parse(JSON.stringify(o));

let pass = 0, fail = 0;
function ok(c, m) { if (c) { pass++; console.log('  ok  - ' + m); } else { fail++; console.log('  FAIL- ' + m); } }

// ---------------------------------------------------------------- 1) الهويات (الجدول المعتمد مكتوب هنا يدوياً كمرجع مستقل)
const SPEC = {
  zayd: ['زيد سالم', 'زيد', 'سالم', 21, 'الرياضة'], lina: ['لينا يماني', 'لينا', 'يماني', 20, 'بنوك العملات الرقمية'],
  nemo: ['أحمد الإدريسي', 'أحمد', 'الإدريسي', 22, 'الذكاء الاصطناعي'], rakan: ['راكان مهداوي', 'راكان', 'مهداوي', 20, 'التجارة'],
  maya: ['مايا مقداد', 'مايا', 'مقداد', 21, 'الإعلام والاتصال'], tariq: ['طارق ناظري', 'طارق', 'ناظري', 20, 'برمجة التطبيقات'],
  noor: ['نور دوسري', 'نور', 'دوسري', 20, 'تأليف الكتب'], hadi: ['هادي جميلي', 'هادي', 'جميلي', 20, 'الأمن السيبراني الأخلاقي'],
  salma: ['سلمى طلال', 'سلمى', 'طلال', 21, 'الرسم التشكيلي'], omar: ['عمر شادلي', 'عمر', 'شادلي', 20, 'ريادة الأعمال']
};
console.log('# الهويات');
ok(seed.length === 10 && Object.keys(SPEC).every(id => seed.some(r => r.id === id)), 'الوكلاء العشرة بمعرّفاتهم الأصلية في البذرة');
const idsOk = seed.every(r => { const s = SPEC[r.id], I = r.identity; return I.fullNameAr === s[0] && I.nameAr === s[1] && I.lastNameAr === s[2] && I.age === s[3] && I.specialty === s[4]; });
ok(idsOk, 'البذرة: الاسم الكامل والاسم واللقب والعمر والتخصص مطابقة للجدول المعتمد');
ok(seed.every(r => C.IDENTITY[r.id].fullName === SPEC[r.id][0] && C.PROFILES[r.id].surname === SPEC[r.id][2] && C.PROFILES[r.id].age === SPEC[r.id][3] && C.PROFILES[r.id].specialty === SPEC[r.id][4]), 'ملفات PROFILES في المنهج تطابق نفس الجدول (لا مصادر متعارضة)');
ok(seed.every(r => { const o = legacy.find(x => x.id === r.id).identity; return r.identity.houseId === o.houseId && r.identity.keyId === o.keyId; }), 'houseId/keyId كما كانت');
ok(seed.filter(r => r.identity.isOwnerRobot).map(r => r.id).join() === 'nemo' && seed.find(r => r.id === 'nemo').identity.name === 'Nemo' && seed.find(r => r.id === 'nemo').memory.source === 'brain_db', 'nemo ما زال المالك (isOwnerRobot) والمعرّف nemo وذاكرته في قاعدة العقل');
ok(seed.every(r => legacy.find(x => x.id === r.id).identity.color === r.identity.color), 'ألوان الوكلاء لم تتغير');
ok(new Set(seed.map(r => r.identity.cardNo)).size === 10 && seed.every(r => /^IDR-W26-\d{6}$/.test(r.identity.cardNo)), 'رقم بطاقة التعريف فريد وثابت لكل وكيل');
ok(seed.every(r => r.identity.cardIssued === '2026-11-20'), 'تاريخ إصدار البطاقة 20 نوفمبر 2026 لكل الوكلاء');
ok(seed.every(r => { const [y, m, d] = r.identity.birthDate.split('-').map(Number); return m === 11 && d === 20 && 2026 - y === r.identity.age; }), 'تاريخ الميلاد (خيالي) يعطي العمر المحدد عند تاريخ الإصدار');
ok(seed.every(r => /خيالي/.test(r.identity.birthDateNote)), 'بيانات النظام توضح أن تاريخ الميلاد خيالي للعالم');
ok(new Set(seed.map(r => r.personality.summary)).size === 10 && new Set(seed.map(r => r.personality.speechStyle)).size === 10, 'الشخصيات وأساليب الكلام مختلفة');
ok(seed.every(r => C.MAJORS[C.PROFILES[r.id].major]) && new Set(seed.map(r => C.PROFILES[r.id].major)).size === 10, 'لكل وكيل تخصص جامعي مختلف وموجود');

// ---------------------------------------------------------------- 2) ترحيل سجلات قديمة (rp1) إلى الهوية الجديدة
console.log('# ترحيل السجلات القديمة');
const old = {}; legacy.forEach(r => { old[r.id] = clone(r); });
const soc = clone(legacySaved.society);
// ضع ذكرى خاصة معروفة لكل وكيل لنتحقق أنها لا تضيع ولا تتسرب
Object.keys(old).forEach(id => { old[id].memory.private.push({ id: 'secret_' + id, kind: 'note', text: 'سر ' + id, day: 0, importance: 0.9, status: 'active', source: { type: 'self' } }); });
ok(legacy.length === 10 && old.nemo.identity.nameAr === 'نيمو' && old.nemo.profile.age === 26 && old.lina.profile.major === 'edu' && !old.nemo.identity.identityVersion, 'التهيئة: السجلات المحفوظة قديمة فعلاً (نيمو/26/edu) قبل الترحيل');
ok(legacy.every(r => r.memory.private.length + r.knowledge.length > 5 && Object.keys(r.relations).length > 0 && r.experiences.length > 0), 'السجلات القديمة فيها ذكريات وعلاقات وخبرات حقيقية');
const oldNemoName = old.nemo.identity.nameAr;
const oldUniv = {}; Object.keys(old).forEach(id => { oldUniv[id] = clone(old[id].univ); });
const w2 = new E.World(Object.values(clone(old)), { minutesPerSecond: 1.2, startMinutes: legacySaved.clockMinutes, society: clone(soc), seeds: clone(seed) });
const rec2 = {}; w2.robots.forEach(r => { rec2[r.id] = r.rec; });
ok(Object.keys(SPEC).every(id => rec2[id] && rec2[id].identity.fullNameAr === SPEC[id][0] && rec2[id].identity.nameAr === SPEC[id][1] && rec2[id].identity.lastNameAr === SPEC[id][2] && rec2[id].identity.age === SPEC[id][3] && rec2[id].identity.specialty === SPEC[id][4]), 'بعد الترحيل: الاسم/اللقب/العمر/التخصص الجديدة على السجلات القديمة');
ok(rec2.nemo.identity.nameAr === 'أحمد' && rec2.nemo.id === 'nemo' && rec2.nemo.identity.isOwnerRobot === true && rec2.nemo.identity.keyId === old.nemo.identity.keyId && rec2.nemo.identity.houseId === old.nemo.identity.houseId, 'nemo: الاسم الظاهر «أحمد» مع بقاء المعرّف والملكية والمفتاح والمنزل');
ok(oldNemoName && rec2.nemo.identity.formerNames.indexOf(oldNemoName) >= 0, 'الاسم القديم محفوظ في formerNames كتاريخ');
ok(Object.keys(old).every(id => rec2[id].identity.houseId === old[id].identity.houseId && rec2[id].identity.keyId === old[id].identity.keyId && rec2[id].identity.color === old[id].identity.color), 'الترحيل لم يغيّر houseId/keyId/الألوان');
ok(Object.keys(old).every(id => rec2[id].memory.private.some(m => m.id === 'secret_' + id) && rec2[id].memory.private.length >= old[id].memory.private.length), 'الذكريات الخاصة محفوظة بعد الترحيل');
ok(Object.keys(old).every(id => Object.keys(old[id].relations).every(k => rec2[id].relations[k])), 'العلاقات محفوظة');
ok(Object.keys(old).every(id => rec2[id].experiences.length >= old[id].experiences.length && rec2[id].activityLog.length >= Math.min(old[id].activityLog.length, 1)), 'الخبرات وسجل الأنشطة محفوظة');
ok(Object.keys(old).every(id => (old[id].goals || []).every(g => rec2[id].goals.some(x => x.id === g.id && x.text === g.text && x.progress >= g.progress))), 'الأهداف القديمة وتقدمها محفوظة (والجديدة تُضاف فقط)');
ok(Object.keys(old).every(id => rec2[id].skills.some(s => s.id === (C.MAJORS[C.PROFILES[id].major]).skill)), 'كل وكيل يملك مهارة تخصصه الجديد');
ok(Object.keys(old).every(id => rec2[id].profile.major === C.PROFILES[id].major && rec2[id].univ.major === C.PROFILES[id].major), 'مسار الجامعة يتبع التخصص الجديد');
const changed = Object.keys(old).filter(id => oldUniv[id].major !== C.PROFILES[id].major);
ok(changed.length >= 6 && changed.every(id => rec2[id].univArchive && rec2[id].univArchive.some(a => a.major === oldUniv[id].major && JSON.stringify(a.univ) === JSON.stringify(oldUniv[id]))), 'تغيّر التخصص يؤرشف مسار الدراسة القديم كاملاً (لا يُحذف)');
ok(Object.keys(old).filter(id => oldUniv[id].major === C.PROFILES[id].major).every(id => !rec2[id].univArchive), 'من لم يتغير تخصصه لا يُؤرشف ولا يُعاد مساره');
ok(Object.keys(old).every(id => rec2[id].knowledge.filter(k => k.topic === 'مهنتي' && k.status !== 'disabled').length === 1), 'مهنة واحدة فعّالة فقط (القديمة معطّلة كتاريخ لا محذوفة)');
ok(Object.keys(old).every(id => rec2[id].knowledge.some(k => k.topic === 'مهنتي' && k.text.indexOf(C.PROFILES[id].specialty) >= 0 && k.status !== 'disabled')), 'المعرفة الفعّالة عن المهنة تذكر التخصص الجديد');
ok(rec2.hadi.personality.summary === seed.find(r => r.id === 'hadi').personality.summary && rec2.omar.routine.wakeHour === seed.find(r => r.id === 'omar').routine.wakeHour, 'الشخصية والروتين تُحدَّث من البذرة الجديدة');
// idempotent
const before = JSON.stringify(Object.values(rec2).map(r => [r.identity, r.knowledge.length, r.goals.length, r.dreams.length, r.skills.length, (r.univArchive || []).length, r.routine.weights]));
w2.robots.forEach(r => Soc.Society.ensureAgent(w2, r.rec)); w2.robots.forEach(r => Soc.Society.ensureAgent(w2, r.rec));
ok(before === JSON.stringify(Object.values(rec2).map(r => [r.identity, r.knowledge.length, r.goals.length, r.dreams.length, r.skills.length, (r.univArchive || []).length, r.routine.weights])), 'الترحيل قابل لإعادة التنفيذ بلا تكرار أو فقد');
// بلا بذور: الهوية تُرحَّل مع ذلك
const w3 = new E.World(Object.values(clone(old)), { minutesPerSecond: 1.2, society: clone(soc) });
ok(w3.robots.every(r => r.rec.identity.fullNameAr === SPEC[r.id][0]), 'بلا بذور يُرحَّل الاسم واللقب والعمر والتخصص أيضاً');
// الخصوصية: لا تسرب بعد الترحيل
let leak = false; w2.robots.forEach(a => w2.robots.forEach(b => { if (a !== b && JSON.stringify(a.rec.memory.private.concat(a.rec.knowledge.filter(k => !k.public))).indexOf('سر ' + b.id) >= 0) leak = true; }));
ok(!leak, 'لا تسرب لذاكرة وكيل إلى وكيل آخر بعد الترحيل');
// بعد الترحيل يستمر العالم
for (let i = 0; i < 2000; i++) w2.update(0.25);
ok(w2.stats.trespassBlocked >= 0 && w2.robots.every(r => isFinite(r.x) && isFinite(r.z)), 'العالم يستمر بعد الترحيل بلا أخطاء');
let intrusions = 0; // لا دخول لمنزل غير مملوك
w2.robots.forEach(r => E.layout.houses.forEach(h => { if (h.lockId !== r.rec.identity.keyId && E.pointInRect(r.x, r.z, h.rect, 0.05)) intrusions++; }));
ok(intrusions === 0, 'لا يدخل وكيل منزلاً لا يملكه بعد ترقية السجل');

// ---------------------------------------------------------------- 3) مدة المباراة 120 ثانية
console.log('# المباراة');
ok(Soc.Match.DURATION === 120, 'ثابت مدة المباراة 120 ثانية');
function runMatch(dt) { const w = new E.World(clone(seed), { minutesPerSecond: 1.2, startMinutes: 15 * 60 }); const m0 = w.clock.minutes; w.startMatch({ trigger: 'manual' });
  let t = 0, kick = null, end = null;
  while (t < 600 && end === null) { w.update(dt); t += dt; const mm = w.match; if (mm && mm.sim && kick === null && mm.sim.setup <= 0 && mm.phase === 'play') kick = t; if (mm && mm.sim && mm.sim.finished && end === null) end = t; }
  return { w, kick, end, dur: kick !== null && end !== null ? end - kick : null, rec: w.society.matches.slice(-1)[0], clockDelta: w.clock.minutes - m0, tEnd: end }; }
const a = runMatch(0.05), b = runMatch(1 / 60), c = runMatch(0.25);
ok(a.rec && a.rec.duration === 120 && b.rec.duration === 120 && c.rec.duration === 120, 'سجل المباراة يحمل المدة 120 ثانية');
ok([a, b, c].every(x => x.dur !== null && Math.abs(x.dur - 120) < 1.0), 'المباراة تنتهي بعد 120 ثانية فعلية (' + [a, b, c].map(x => x.dur && x.dur.toFixed(2)).join(' / ') + ') بصرف النظر عن معدل الإطار');
ok(a.w.society.matches.length === 1 && a.rec.score && a.rec.score.length === 2 && a.w.society.matchInProgress === null, 'تُسجَّل النتيجة عند النهاية ولا تبقى مباراة قيد التنفيذ');
ok(Math.abs(a.clockDelta - (a.tEnd * 1.2)) < 3, 'ساعة العالم لم تتأثر بمدة المباراة (تسير بمعدلها المعتاد 1.2 د/ث)');
// إيقاف مؤقت/استئناف: عدم استدعاء update لا يستهلك وقت المباراة
{ const w = new E.World(clone(seed), { minutesPerSecond: 1.2, startMinutes: 15 * 60 }); w.startMatch({ trigger: 'manual' }); let g = 0; while ((!w.match.sim || w.match.phase !== 'play' || w.match.sim.setup > 0) && g++ < 8000) w.update(0.1);
  for (let i = 0; i < 100; i++) w.update(0.1); const e1 = w.match.sim.elapsed; /* إيقاف: لا تحديثات إطلاقاً */ const e2 = w.match.sim.elapsed; for (let i = 0; i < 100; i++) w.update(0.1); const e3 = w.match.sim.elapsed;
  ok(Math.abs(e1 - 10) < 0.3 && e2 === e1 && Math.abs(e3 - 20) < 0.5, 'الإيقاف المؤقت يجمّد العدّاد والاستئناف يكمل من حيث توقف'); }
const uiSrc = fs.readFileSync(path.join(ASSET, 'world_agents_ui.js'), 'utf8');
ok(/function durLabel/.test(uiSrc) && !/duration \/ 60\) \+ ' دقائق'/.test(uiSrc), 'الواجهة تعرض «دقيقتان» لا «5 دقائق»');
ok(!/duration:\s*300/.test(fs.readFileSync(path.join(ASSET, 'world_engine.js'), 'utf8')), 'لا قيمة 300 ثانية متبقية في المحرك');


// ---------------------------------------------------------------- 4) الرواتب والميزانيات
console.log('# الرواتب');
const Econ = E.economy;
ok(Econ.CURRENCY.virtual === true && !/دينار|دولار/.test(Econ.CURRENCY.nameAr), 'العملة داخلية افتراضية وليست ديناراً أو دولاراً');
{
  const w = new E.World(clone(seed), { minutesPerSecond: 1.2, startMinutes: 8 * 60 });
  for (let i = 0; i < 400; i++) w.update(0.25); // تجاوز 09:00 من اليوم 0
  const p0 = Econ.periodOfDay(0);
  ok(w.robots.every(r => r.rec.econ.paid[p0.id] === 'salary:' + r.id + ':' + p0.id), 'صُرف راتب الشهر الأول لكل وكيل بمعرّف agentId+YYYY-MM (' + p0.id + ')');
  ok(w.robots.every(r => r.rec.econ.ledger.filter(x => x.cat === 'salary').length === 1), 'راتب واحد فقط لكل وكيل بعد عدة ساعات من التكرار');
  const bal = {}; w.robots.forEach(r => { bal[r.id] = r.rec.wallet.balance; });
  // إعادة التشغيل: نحفظ السجلات ونبني عالماً جديداً بنفس الساعة وبنفس الدفعة
  const saved = w.robots.map(r => clone(r.rec));
  const w2 = new E.World(saved, { minutesPerSecond: 1.2, startMinutes: w.clock.minutes, society: clone(w.society), seeds: clone(seed) });
  for (let i = 0; i < 400; i++) w2.update(0.25);
  ok(w2.robots.every(r => r.rec.econ.ledger.filter(x => x.cat === 'salary').length === 1), 'إعادة تشغيل التطبيق لا تصرف الراتب مرة ثانية');
  ok(w2.robots.every(r => Econ.pay(w2, r.rec, p0).dup === true) && w2.robots.every(r => Econ.pay(w2, r.rec, p0).ok === false), 'تكرار طلب الصرف يُرفض (dup)');
  // الشهر التالي
  const w3 = new E.World(w2.robots.map(r => clone(r.rec)), { minutesPerSecond: 1.2, startMinutes: 30 * 1440 + 8 * 60, society: clone(w2.society) });
  for (let i = 0; i < 400; i++) w3.update(0.25);
  const p1 = Econ.periodOfDay(30);
  ok(p1.id !== p0.id && w3.robots.every(r => r.rec.econ.paid[p0.id] && r.rec.econ.paid[p1.id] && r.rec.econ.ledger.filter(x => x.cat === 'salary').length === 2), 'الشهر الجديد يصرف راتباً جديداً والسجلات القديمة تبقى (' + p1.id + ')');
  const r0 = w3.robots[0].rec, a = r0.econ.ledger.find(x => x.cat === 'salary');
  ok(Math.abs(a.alloc.living + a.alloc.work + a.alloc.research + a.alloc.savings - a.amount) < 0.11, 'توزيع الراتب (معيشة/عمل/بحث/ادخار) يساوي الراتب');
  ok(r0.econ.budgets.work > 0 && r0.econ.budgets.research > 0 && r0.econ.savings > 0, 'ميزانية العمل والبحث والادخار تتجدد');
  const sm = Econ.summary(w3, r0); ok(sm.nextPay.period && sm.nextPay.onlyWhileWorldOpen === true && sm.salary === Econ.SALARY[r0.id], 'ملخص الشاشة: الراتب وموعد التالي وأنه يتقدم أثناء فتح العالم فقط');
  // صرف من الميزانية
  const e1 = Econ.spend(w3, r0, 'research', 10, 'اختبار', 'k1'), e2 = Econ.spend(w3, r0, 'research', 10, 'اختبار', 'k1'), e3 = Econ.spend(w3, r0, 'research', 1e9, 'x');
  ok(e1.ok && e2.reason === 'dup' && e3.reason === 'insufficient', 'الصرف من الميزانية: مرة واحدة لكل مفتاح ويرفض الزائد عن الرصيد');
  ok(Econ.statement(r0).some(x => x.cat === 'salary') && Econ.statement(r0, 3).length === 3, 'كشف الحساب يعرض الدخل والمصروفات');
  // سحب من الادخار عند نفاد الرصيد
  r0.wallet.balance = 5; r0.econ.savings = 300; w3.update(0.25); for (let i = 0; i < 300; i++) w3.update(0.25);
  ok(r0.wallet.balance >= 100 && r0.econ.ledger.some(x => x.cat === 'topup'), 'عند نفاد الرصيد يُسحب من الادخار (مرة يومياً بالأكثر)');
  // لا اعتماد على ساعة الجهاز
  const realNow = Date.now; Date.now = () => 4102444800000; const w4 = new E.World(clone(saved), { minutesPerSecond: 1.2, startMinutes: w.clock.minutes }); for (let i = 0; i < 100; i++) w4.update(0.25); Date.now = realNow;
  ok(w4.robots.every(r => r.rec.econ.ledger.filter(x => x.cat === 'salary').length === 1), 'تغيير ساعة الجهاز لا يصرف رواتب إضافية (ساعة العالم هي المرجع)');
}
{ // سجلات قديمة (rp1) تحصل على راتبها مرة واحدة بعد الترحيل
  const w = new E.World(Object.values(clone(old)), { minutesPerSecond: 1.2, startMinutes: legacySaved.clockMinutes, society: clone(soc), seeds: clone(seed) });
  for (let i = 0; i < 300; i++) w.update(0.25);
  ok(w.robots.every(r => r.rec.econ.ledger.filter(x => x.cat === 'salary').length === 1) && w.robots.every(r => r.rec.wallet.log.length >= old[r.id].wallet.log.length), 'السجلات القديمة: راتب واحد وسجل المحفظة القديم محفوظ');
}


// ---------------------------------------------------------------- 5) مخبر الأبحاث (الخادم الفعلي وهمي هنا: يختبر الدورة والحفظ والتكرار فقط)
console.log('# مخبر الأبحاث');
const Lab = E.lab;
function mockServer(world, opts) {
  opts = opts || {}; const sent = [];
  world.labHost = true;
  world.listeners.push(ev => {
    if (ev.type !== 'lab_request') return; const q = ev.request; sent.push(q);
    let d;
    if (opts.offline) { Lab.applyResult(world, { reqId: q.reqId, ok: false, error: { code: 'no_connection', message: 'offline' } }); return; }
    const n = (q.previous || []).length;
    if (q.stage === 'spot') d = { problem: 'مشكلة ' + q.agentId + ' رقم ' + n, opportunity: 'فرصة' };
    else if (q.stage === 'propose') d = opts.dup && (q.avoid || []).length < 2 && n > 0 ? { title: q.previous[0].title, description: q.previous[0].description, keywords: q.previous[0].keywords } : { title: 'عمل ' + q.agentId + ' ' + ['ألف', 'باء', 'جيم', 'دال'][n % 4] + ' ' + Math.random().toString(36).slice(2, 8) + ' موضوع ' + ['الشمس', 'القمر', 'البحر', 'الجبل'][n % 4] + ' ' + (q.field || ''), description: 'وصف مختلف تماماً للعمل رقم ' + n + ' بخصوص ' + ['الطاقة', 'الماء', 'الهواء', 'التربة'][n % 4], keywords: ['k' + n, q.agentId, 'x' + Math.random().toString(36).slice(2, 5)], differsFrom: 'يختلف' };
    else if (q.stage === 'research') d = { sources: [{ title: 'مصدر', author: 'مؤلف', url: 'https://example.org/a', publishedAt: '2024', accessedAt: '2026-12-08', verified: false }], notes: 'ملاحظات' };
    else if (q.stage === 'plan') d = { tasks: Array.from({ length: q.chunksTotal }, (_, i) => ({ text: 'مهمة ' + i })), goals: ['هدف'] };
    else if (q.stage === 'develop') d = { text: 'نص الجزء ' + q.chunk + ' من العمل ' + q.workId + ' '.padEnd(80, 'ن') };
    else if (q.stage === 'review') d = { score: 0.8, verdict: opts.revise && q.work.issues.length === 0 && !q._rev ? 'revise' : 'pass', issues: ['ملاحظة'], improve: ['تحسين'] };
    else if (q.stage === 'produce') d = { file: { path: 'world/library/' + q.workId + '/v' + q.version + '.' + q.exts[0], size: 1234, ext: q.exts[0], valid: true, sha256: 'abc', pages: 3 }, files: [] };
    else if (q.stage === 'lessons') d = { lessons: ['درس من ' + q.workId] };
    Lab.applyResult(world, { reqId: q.reqId, ok: true, data: d, origin: 'mock' });
  });
  return sent;
}
function labWorld(recs, o) { const w = new E.World(recs || clone(seed), Object.assign({ minutesPerSecond: 1.2, startMinutes: 8 * 60 }, o || {})); w.robots.forEach(r => { r.rec.econ.budgets.research = 5000; r.rec.econ.budgets.work = 5000; }); return w; }
function runDays(w, days) { for (let i = 0; i < days * 1440 / 1.2 / 0.25; i++) w.update(0.25); }
{
  const w = labWorld(); const sent = mockServer(w); runDays(w, 14);
  const L = Lab.ensureLab(w.society), done = L.library.filter(x => x.status === 'done');
  ok(sent.length > 20 && L.library.length >= 8, 'الوكلاء يبدؤون مشاريع ويرسلون طلبات مراحل فعلية (' + sent.length + ' طلباً، ' + L.library.length + ' مشروعاً)');
  ok(done.length >= 1 && done.every(x => x.file && x.file.valid && x.file.size > 0 && x.progress === 1), 'المشاريع المكتملة لها ملف صالح وتقدم 100٪ (' + done.length + ' مكتملاً)');
  const order = {}; sent.forEach(q => { (order[q.workId] = order[q.workId] || []).push(q.stage); });
  const ST = ['spot', 'propose', 'research', 'plan', 'develop', 'review', 'produce', 'lessons'];
  ok(Object.values(order).every(l => { const first = l.map(x => ST.indexOf(x)); for (let i = 1; i < first.length; i++) if (first[i] < first[i - 1] && !(ST[first[i]] === 'develop')) return false; return true; }), 'المراحل تتقدم بترتيبها (رصد ← اقتراح ← بحث ← خطة ← تطوير ← مراجعة ← ملف ← دروس)');
  const gaps = {}; let minGap = 1e9; sent.forEach(q => { if (gaps[q.agentId] != null) minGap = Math.min(minGap, q.at - gaps[q.agentId]); gaps[q.agentId] = q.at; });
  ok(minGap >= Lab.MIN_GAP - 0.5, 'لا خطوتان لنفس الوكيل أقرب من ' + Lab.MIN_GAP + ' دقيقة عالم (أدنى فاصل ' + minGap.toFixed(0) + ')');
  ok(Object.keys(order).every(k => order[k].filter(s => s === 'spot').length === 1) , 'لا يُعاد رصد المشروع نفسه (لا تكرار مراحل)');
  // لا تكرار أفكار
  let dupe = 0; const lib = L.library.filter(x => x.title); lib.forEach((a, i) => lib.forEach((b, j) => { if (j > i && a.agentId === b.agentId && Lab.similarity(a.title + ' ' + a.description, b.title + ' ' + b.description) >= Lab.SIM_REJECT) dupe++; }));
  ok(dupe === 0, 'لا عملان متشابهان جداً لنفس الوكيل في المكتبة');
  ok(w.robots.every(r => { const a = Lab.agentState(w, r.id); return !a.active || L.library.some(x => x.id === a.active); }), 'كل مشروع نشط له سجل في المكتبة');
  const noorWorks = L.library.filter(x => x.agentId === 'noor'); ok(noorWorks.every(x => x.kind === 'novel' && x.run.chunksTotal >= 10), 'نور تؤلف كتباً/روايات بعدة فصول (10 خطوات تطوير)');
  // التكلفة تُخصم من الميزانية بمفتاح فريد
  const r = w.byId.hadi.rec; ok(r.econ.ledger.some(x => x.cat === 'research' && /مخبر/.test(x.note)) && r.econ.ledger.filter(x => x.key && /^lab:/.test(x.key)).length === new Set(r.econ.ledger.filter(x => x.key && /^lab:/.test(x.key)).map(x => x.key)).size, 'كل مرحلة تخصم من ميزانية البحث/العمل مرة واحدة');
  // الحفظ وإعادة التشغيل: المكتبة والمشاريع الجارية تستمر
  const snapRecs = w.robots.map(x => clone(x.rec)), snapSoc = clone(w.society), nL = snapSoc.lab.library.length, before = clone(snapSoc);
  const w2 = labWorld(snapRecs, { society: snapSoc, startMinutes: w.clock.minutes, seeds: clone(seed) }); const sent2 = mockServer(w2); runDays(w2, 3);
  ok(w2.society.lab.library.length >= nL && snapSoc.lab.library.every(a => w2.society.lab.library.some(b => b.id === a.id && b.createdAt === a.createdAt)), 'بعد إعادة التشغيل: المكتبة كاملة والمشاريع تكمل من آخر مرحلة');
  ok(sent2.every(q => !before.lab.library.some(x => x.id === q.workId && x.run.stageIdx > ST.indexOf(q.stage) && q.stage !== 'develop')), 'لا يُعاد تنفيذ مرحلة اكتملت قبل إعادة التشغيل');
  // إعادة تسليم نتيجة قديمة/مكررة تُتجاهل
  const q0 = sent[0]; ok(Lab.applyResult(w, { reqId: q0.reqId, ok: true, data: { problem: 'x' } }).reason === 'stale', 'نتيجة مكررة/قديمة للطلب نفسه تُتجاهل');
  // الحالات للواجهة والتصفية
  const v = Lab.view(w); ok(v.agents.length === 10 && v.hostAvailable && v.agents.every(a => a.stats), 'view(): حالة 10 وكلاء مع آخر/تالي تنفيذ وإحصاءات');
  ok(Lab.filter(w, { agent: 'noor' }).every(x => x.agentId === 'noor') && Lab.filter(w, { status: 'done' }).length === done.length && Lab.filter(w, { search: 'عمل' }).length > 0, 'البحث والتصفية في المكتبة تعمل');
  const doneW = done[0]; ok(w.byId[doneW.agentId].rec.knowledge.some(k => k.topic === 'درس من مخبر الأبحاث') && w.byId[doneW.agentId].rec.memory.private.some(m => m.kind === 'work' && /مخبر الأبحاث/.test(m.text)), 'الدروس المستفادة تدخل معرفة الوكيل وذاكرته');
}
{ // بلا خادم: لا اختلاق ولا خسارة ميزانية
  const w = labWorld(); const budget0 = w.byId.hadi.rec.econ.budgets.research; mockServer(w, { offline: true }); runDays(w, 6); const L = Lab.ensureLab(w.society);
  ok(L.library.length >= 1 && L.library.every(x => x.status !== 'done' && !x.file), 'بلا اتصال: لا يُنتج أي ملف ولا يُدّعى إنجاز');
  ok(L.library.every(x => x.status !== 'failed') && L.library.some(x => x.run.lastError && x.run.lastError.reason === 'no_connection' && x.run.blocked === 'waiting_server'), 'انقطاع الخادم لا يُفشل المشروع: يبقى «بانتظار الخادم» مع السبب');
  ok(w.robots.some(r => r.rec.econ.ledger.some(x => /^lab:/.test(x.key || ''))) && w.robots.every(r => r.rec.econ.ledger.filter(x => /^lab:/.test(x.key || '')).every(x => r.rec.econ.ledger.some(y => y.key === 'refund:' + x.key))), 'تكلفة كل طلب فاشل بسبب الاتصال تُسترد كاملة (لا خسارة للميزانية)');
  ok(L.library.length <= 10, 'لا تتكاثر المشاريع أثناء الانقطاع (' + L.library.length + ')');
  const w2 = new E.World(clone(seed), { minutesPerSecond: 1.2, startMinutes: 8 * 60 }); runDays(w2, 3); ok(!w2.labHost && !(w2.society.lab && w2.society.lab.library.length), 'بلا مضيف خادم لا يُنشأ مشروع ولا يُرسل شيء');
  // أخطاء المحتوى (إخراج نموذج غير صالح) تُحتسب وتُفشل بعد 4 محاولات ثم تُستأنف يدوياً
  const w3 = labWorld(); w3.labHost = true; w3.listeners.push(ev => { if (ev.type === 'lab_request') Lab.applyResult(w3, { reqId: ev.request.reqId, ok: false, error: { code: 'bad_model_output', message: 'x' } }); }); runDays(w3, 10);
  const f = Lab.ensureLab(w3.society).library.find(x => x.status === 'failed'); ok(!!f && f.run.retries >= 4, 'إخراج نموذج غير صالح يُفشل المشروع بعد 4 محاولات (' + (f ? f.id : '-') + ')');
  { const act = Lab.agentState(w3, f.agentId).active; if (act) Lab.stop(w3, act); } ok(Lab.resume(w3, f.id) && f.status !== 'failed' && f.run.retries === 0, 'يمكن استئناف المشروع الفاشل يدوياً من مرحلته');
}
{ // منع التكرار
  const w = labWorld(); w.robots.forEach(r => { const o = Lab.startProject(w, r.rec); o.title = 'عمل قديم'; o.description = 'وصف قديم للعمل'; o.keywords = ['قديم']; o.status = 'done'; Lab.agentState(w, r.id).active = null; }); const sent = mockServer(w, { dup: true }); runDays(w, 6); const L = Lab.ensureLab(w.society);
  ok(L.library.some(x => x.similarity && x.similarity.decision === 'rejected_duplicate') || sent.some(q => q.stage === 'propose' && q.avoid.length), 'فكرة مكررة تُرفض ويُطلب بديل مع قائمة avoid');
  const lib = L.library.filter(x => x.title && x.similarity && x.similarity.decision !== 'rejected_duplicate');
  ok(lib.every(x => x.similarity.score < Lab.SIM_REJECT || x.similarity.decision === 'extension'), 'كل عمل مقبول إما جديد أو امتداد معلن للأصل');
}
{ // نسخ/إصدارات
  const w = labWorld(); mockServer(w); const L = Lab.ensureLab(w.society); const a = Lab.startProject(w, w.byId.zayd.rec); a.title = 'أ'; a.description = 'نص'; a.status = 'done';
  const b = Lab.startProject(w, w.byId.zayd.rec) || null; ok(b === null || b.id !== a.id, 'لا مشروعان نشطان لوكيل واحد');
}
ok(Lab.similarity('تصميم دراجة تدريب للأطفال', 'تصميم دراجة تدريب للأطفال') === 1 && Lab.similarity('تصميم دراجة تدريب', 'رواية عن البحر والعاصفة') < 0.1, 'مقياس التشابه سليم (مطابق=1، مختلف<0.1)');


// ---------------------------------------------------------------- 6) واجهات الهوية والمالية والمخبر (DOM وهمي يفحص عدم الانهيار والمحتوى)
console.log('# الواجهات');
{
  function mkEl(tag) { const el = { tag, children: [], style: {}, attrs: {}, listeners: {}, _text: '', value: '', classList: { add() {}, remove() {} },
    appendChild(c) { this.children.push(c); return c; }, setAttribute(k, v) { this.attrs[k] = v; }, addEventListener(t, f) { (this.listeners[t] = this.listeners[t] || []).push(f); }, removeChild(c) { this.children = this.children.filter(x => x !== c); }, get firstChild() { return this.children[0] || null; },
    set textContent(v) { this._text = String(v); this.children = []; }, get textContent() { return this._text + this.children.map(c => c.textContent).join(' '); }, set innerHTML(v) { this._text = ''; this.children = []; }, get innerHTML() { return ''; }, set className(v) { this.attrs.class = v; } };
    return el; }
  const hud = mkEl('div'), doc = { head: mkEl('head'), createElement: mkEl, createElementNS: (n, t) => mkEl(t), getElementById: id => id === 'hud' ? hud : mkEl('div'), createTextNode: t => ({ textContent: t }) };
  global.document = doc; global.self = global; global.WorldSociety = Soc; global.WorldCurriculum = C; global.WorldEconomy = E.economy; global.WorldLab = E.lab;
  delete require.cache[require.resolve('../assets/world/world_agents_ui.js')]; require('../assets/world/world_agents_ui.js');
  const w = labWorld(); mockServer(w); runDays(w, 8);
  const bridged = []; const ui = global.WorldAgentsUI.create({ document: doc, bridge: m => bridged.push(m), getWorld: () => w });
  const all = el => [el].concat(...el.children.map(all)); const txt = () => hud.textContent;
  function click(label) { const el = all(hud).find(e => e.listeners.click && e.textContent.indexOf(label) >= 0); if (!el) throw new Error('زر غير موجود: ' + label); el.listeners.click[0]({ target: el }); }
  let err = null; try {
    ui.open(); ok(/سكان الحي/.test(txt()) && /مخبر الأبحاث/.test(txt()) && /الاقتصاد والرواتب/.test(txt()) && /مكتبة الأعمال/.test(txt()), 'الشاشة الرئيسية فيها الاقتصاد والمخبر والمكتبة');
    ok(/أحمد الإدريسي/.test(txt()), 'القائمة تعرض الاسم الكامل الجديد (أحمد الإدريسي)');
    ui.showAgent('nemo', 'id'); ok(/IDR-W26-731842/.test(txt()) && /22 سنة/.test(txt()) && /الذكاء الاصطناعي/.test(txt()) && /20 \/ 11 \/ 2004/.test(txt()) && /تاريخ الإصدار: 20 November 2026/.test(txt()) && /ليست وثيقة حقيقية/.test(txt()), 'بطاقة الهوية: الاسم والرقم والعمر والتخصص وتاريخ الميلاد (خيالي) والإصدار (20 November 2026)');
    ui.showAgent('nemo', 'fin'); ok(/وحدة العالم/.test(txt()) && /الراتب الشهري/.test(txt()) && /1600/.test(txt()) && /سجل العمليات/.test(txt()), 'تبويب المالية: الراتب والرصيد والميزانيات والسجل');
  } catch (e) { err = e; }
  ok(!err, 'تنقل الواجهة بلا أخطاء' + (err ? ': ' + err.message : ''));
  try { ui.open(); click('الاقتصاد والرواتب'); ok(/اقتصاد العالم/.test(txt()) && /هادي جميلي/.test(txt()), 'شاشة الاقتصاد تعرض كل الوكلاء بأسمائهم الكاملة');
    ui.open(); click('مخبر الأبحاث'); ok(/كيف يعمل/.test(txt()) && /سجل المخبر/.test(txt()) && /نور دوسري/.test(txt()), 'شاشة المخبر: الحالة والمرحلة وآخر/تالي تنفيذ لكل وكيل');
    ui.open(); click('مكتبة الأعمال'); ok(/عمل/.test(txt()), 'المكتبة تعرض الأعمال');
    const L = Lab.ensureLab(w.society), dn = L.library.find(x => x.status === 'done'), item = all(hud).find(e => e.listeners.click && dn && e.textContent.indexOf(dn.title) >= 0);
    if (item) { item.listeners.click[0]({ target: item }); const modal = all(hud).find(e => e.attrs.id === 'agm') || hud; ok(/المصادر/.test(hud.textContent) && /فتح PDF/.test(hud.textContent) && /حالة المنتج/.test(hud.textContent), 'تفاصيل عمل مكتمل: المصادر وحالة المنتج وزر فتح الملف'); const b = all(hud).find(e => e.listeners.click && /فتح PDF/.test(e.textContent)); b.listeners.click[0]({}); ok(bridged.some(m => /^libopen:world\/library\//.test(m)), 'زر الفتح يرسل مسار الملف إلى Flutter'); }
    else ok(!dn, 'لا عمل مكتمل بعد لعرضه'); } catch (e) { ok(false, 'واجهة المخبر: ' + e.message); }
  delete global.document;
}


// ---------------------------------------------------------------- 7) حوار الوكلاء عبر الخادم + بديل محلي
console.log('# الحوار');
{
  function dlgWorld(mode) {
    const w = new E.World(clone(seed), { minutesPerSecond: 1.2, startMinutes: 8 * 60 }); w.dialogueHost = true; const reqs = [], said = [];
    w.robots.forEach(r => { r.rec.memory.private.push({ id: 'sec_' + r.id, kind: 'note', text: 'سرٌّ خاص جداً ' + r.id, day: 0, importance: 0.9, status: 'active', source: { type: 'self' }, key: 'k' }); });
    w.on(ev => { if (ev.type === 'bubble') said.push(ev.text); if (ev.type !== 'dialogue_request') return; reqs.push(ev.request);
      ev.request.testAtWorldMinutes = w.clock.minutes;
      if (mode === 'offline') w.dialogueResult({ dialogueId: ev.request.dialogueId, ok: false, error: { code: 'no_connection' } });
      else w.dialogueResult({ dialogueId: ev.request.dialogueId, ok: true, lines: [{ who: 'a', text: 'سطر خادم أول ' + reqs.length }, { who: 'b', text: 'سطر خادم ثانٍ ' + reqs.length }, { who: 'a', text: 'سطر خادم ثالث ' + reqs.length }], learnedA: 'تعلمت أمراً من المحادثة ' + reqs.length, learnedB: '' }); });
    for (let i = 0; i < 2 * 1440 / 1.2 / 0.25; i++) w.update(0.25); return { w, reqs, said };
  }
  const on = dlgWorld('ok');
  ok(on.reqs.length >= 1 && on.w.stats.serverDialogues >= 1, 'طلبات حوار أُرسلت وطُبِّق ردّها (' + on.reqs.length + ')');
  ok(on.said.some(t => /سطر خادم/.test(t)), 'جمل الخادم تظهر فعلاً في فقاعات الوكلاء');
  ok(on.reqs.every(q => q.a.name && q.b.name && q.a.personality && q.b.personality && q.a.style !== q.b.style), 'الطلب يحمل شخصية كل طرف وأسلوبه (مختلفين)');
  ok(on.reqs.every(q => JSON.stringify(q).indexOf('سرٌّ خاص') < 0), 'الذكريات الخاصة والأسرار لا تُرسل أبداً في طلب الحوار');
  ok(on.reqs.every(q => q.turns <= 6 && q.a.knows.length <= 6), 'حدود التكلفة: أدوار ≤ 6 ومعارف عامة ≤ 6');
  const gaps = {}, perDay = {}; on.reqs.forEach(q => { const k = [q.a.id, q.b.id].sort().join('|'); (gaps[k] = gaps[k] || []).push(q.testAtWorldMinutes); const day = Math.floor(q.testAtWorldMinutes / 1440); perDay[day] = (perDay[day] || 0) + 1; });
  const cooldownOk = Object.values(gaps).every(ts => ts.sort((a, b) => a - b).every((t, i, xs) => i === 0 || t - xs[i - 1] >= 360));
  ok(cooldownOk, 'الفاصل بين طلبي الخادم للزوج نفسه لا يقل عن 360 دقيقة عالمية');
  ok(Object.values(perDay).every(n => n <= 40), 'حد طلبات الحوار اليومية لا يتجاوز 40 لكل يوم عالم');
  ok(on.w.robots.some(r => r.rec.knowledge.some(k => /^محادثة مع/.test(k.topic) && k.trust === 'told')), 'ما تعلّمه الوكيل من المحادثة يدخل معرفته بوسم «أخبرني به وكيل آخر»');
  ok(on.w.robots.some(r => r.rec.memory.private.some(m => m.kind === 'chat' && /سطر خادم/.test(m.text))), 'ذكرى المحادثة تعكس ما قيل فعلاً');
  const off = dlgWorld('offline');
  ok(off.reqs.length >= 1 && off.reqs.length < on.reqs.length + 10 && off.w.stats.interactions > 0 && off.said.length > 10 && !off.said.some(t => /سطر خادم/.test(t)), 'بلا خادم: يستمر الحوار بجمل محلية محدودة ولا ينهار');
  ok(off.reqs.length <= 2 * 1440 / 180 + 1, 'عند الفشل تتوقف الطلبات 180 دقيقة عالم (لا إغراق للخادم: ' + off.reqs.length + ')');
  const noHost = new E.World(clone(seed), { minutesPerSecond: 1.2, startMinutes: 8 * 60 }); let c0 = 0; noHost.on(ev => { if (ev.type === 'dialogue_request') c0++; }); for (let i = 0; i < 3000; i++) noHost.update(0.25); ok(c0 === 0 && noHost.stats.interactions > 0, 'بلا مضيف حوار لا يُرسل شيء والمحادثات المحلية تعمل');
}

console.log('\n' + pass + ' passed, ' + fail + ' failed');
process.exit(fail ? 1 : 0);
