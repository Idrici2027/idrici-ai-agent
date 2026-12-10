// اختبارات وحدة المجتمع (Node): node test_world/society_test.js
const fs = require('fs'), path = require('path');
const dir = path.join(__dirname, '..', 'assets', 'world');
const S = require(path.join(dir, 'world_society.js')), C = require(path.join(dir, 'world_curriculum.js'));
const { Mind, Uni, Market, Match, Society, util } = S;
const seed = JSON.parse(fs.readFileSync(path.join(dir, 'robots_seed.json'), 'utf8'));
let pass = 0, fail = 0;
function ok(c, m) { if (c) { pass++; console.log('  ok  -', m); } else { fail++; console.log('  FAIL-', m); } }

function mkWorld() {
  const w = { clock: { minutes: 8 * 60 }, robots: [], byId: {}, events: [], _emit(t, d) { this.events.push([t, d]); }, _bumpRel() {} };
  seed.forEach(s => { const rec = JSON.parse(JSON.stringify(s)); const r = { id: rec.id, rec }; w.robots.push(r); w.byId[r.id] = r; });
  return w;
}
const soc = Society.ensureSociety(null);
const w = mkWorld(); w.robots.forEach(r => Society.ensureAgent(w, r.rec));

// ---------- الهويات
ok(w.robots.every(r => r.rec.profile.age >= 20 && r.rec.profile.age <= 22 && r.rec.profile.age === r.rec.identity.age), 'أعمار الوكلاء 20–22 وتطابق جدول الهوية الجديد (مصدر واحد)');
ok(new Set(w.robots.map(r => r.rec.profile.profession)).size === 10, '10 مهن مختلفة');
ok(new Set(w.robots.map(r => r.rec.profile.major)).size === 10, '10 تخصصات مختلفة');
ok(w.robots.every(r => r.rec.dreams.length >= 2 && r.rec.goals.length >= 2), 'أحلام وأهداف لكل وكيل');
const before = JSON.stringify(w.robots[2].rec.knowledge.length);
Society.ensureAgent(w, w.robots[2].rec); ok(JSON.stringify(w.robots[2].rec.knowledge.length) === before, 'ensureAgent idempotent (لا تكرار)');

// ---------- العقل: تمييز العابر عن الذكرى
const nemo = w.byId.nemo.rec;
ok(Mind.remember(w, nemo, { kind: 'visit', importance: 0.1, text: 'مررت بجانب شجرة' }) === null, 'حدث عابر لا يُحفظ ذكرى');
const m1 = Mind.remember(w, nemo, { kind: 'discovery', text: 'اكتشفت مقعداً قرب النافورة', place: 'street' });
ok(m1 && m1.source && m1.at && m1.t != null, 'الذكرى تحمل مصدراً وتاريخاً');
ok(Mind.remember(w, nemo, { kind: 'discovery', text: 'اكتشفت مقعداً قرب النافورة', place: 'street' }) === null, 'لا تكرار في اليوم نفسه');
ok(w.events.some(e => e[0] === 'mind' && e[1].op === 'add'), 'يُبثّ حدث mind عند الإضافة');
const zayd = w.byId.zayd.rec;
ok(!zayd.memory.private.some(m => m.id === m1.id && m.text === m1.text), 'ذكرى Nemo لم تتسرب إلى زيد');

// ---------- الجامعة: سنة أولى كاملة
const rnd = util.mkRng(7), rn = w.byId.nemo.rec;
let guard = 0, lessons = 0, exams = 0;
while (guard++ < 400) { w.clock.minutes += 120; const r = Uni.session(w, soc, rn, rnd); if (!r) break; if (r.kind === 'waiting') break; if (r.kind === 'lesson') lessons++; else exams++; }
ok(rn.univ.year >= 2, 'أنهى السنة الأولى وانتقل للسنوات التالية بعد الدروس والاختبارات (year=' + rn.univ.year + ')');
ok(rn.univ.certs.some(c => c.year === 1), 'شهادة السنة الأولى مسجلة');
ok(lessons >= 8 && exams >= 4, 'تقدم مرتبط بدروس واختبارات: ' + lessons + ' درساً، ' + exams + ' اختباراً');
ok((Uni.nextTask(rn, soc) || {}).type !== 'waiting', 'السنوات 2–4 لها دروس مُعدّة داخل التطبيق فلا انتظار للخادم');
const bare = JSON.parse(JSON.stringify(rn)); bare.univ.major = 'health'; bare.univ.graduated = false; bare.univ.year = 2; bare.univ.semester = 1; ok(Uni.subjectsOf(bare, { lessons: {} }, 2, 1).every(x => x.waiting), 'تخصص بلا دروس مُعدّة وبلا مستورد ينتظر الخادم (لا اختلاق محتوى)');
ok(soc.univLog.length >= lessons && rn.univ.history.length >= lessons, 'سجلات الجامعة محفوظة ولا تُحذف عند الترقية');
ok(rn.knowledge.some(k => k.source && k.source.type === 'lesson' && k.source.trust === 'curated'), 'معارف الدروس تحمل المصدر ودرجة الثقة');
ok(rn.words.length >= 20, 'كلمات جديدة من الدروس: ' + rn.words.length);
ok(Mind.skill(rn, 'programming').level > 0.15, 'مهارة التخصص ارتفعت بالدراسة');
const imp = Uni.importLessons(soc, { provider: 'test', items: [{ subject: Uni.subjectId('health', 2, 0), lessons: [{ title: 'هياكل البيانات', text: 'هيكل البيانات طريقة لتنظيم المعلومات داخل الذاكرة. المصفوفة تخزن عناصر متتالية. القائمة المرتبطة تربط العناصر بمؤشرات. الشجرة تنظم العناصر هرمياً.', url: 'https://ar.wikipedia.org/wiki/x', fetchedAt: '2026-12-01T00:00:00Z' }] }] });
ok(imp === 1 && Uni.nextTask(bare, soc).type === 'lesson', 'استيراد درس من الخادم يفتح مهمة جديدة');
const r2 = Uni.session(w, soc, bare, rnd); ok(r2 && r2.kind === 'lesson' && soc.univLog.slice(-1)[0].trust === 'imported', 'الدرس المستورد يُسجَّل trust=imported (غير موثّق)');
ok(Uni.importLessons(soc, { items: [{ subject: Uni.subjectId('health', 2, 0), lessons: [{ title: 'هياكل البيانات', text: 'x y z w q' }] }] }) === 0, 'لا تكرار للدرس المستورد');
// الترقية ليست بالزمن: وكيل لم يدرس يبقى في السنة 1
ok(w.byId.zayd.rec.univ.year === 1, 'من لم يدرس لا يترقى مهما مرّ الوقت');
// فشل → إعادة
const hadi = w.byId.hadi.rec; hadi.knowledge.forEach(k => { k.status = 'disabled'; }); // عقل بلا معارف
let low = 0; for (let i = 0; i < 12; i++) { const r = Uni.session(w, soc, hadi, util.mkRng(100 + i)); if (r && r.kind === 'lesson' && !r.passed) low++; }
ok(low >= 1, 'نتيجة التقييم تتأثر بما في العقل فعلاً (معارف معطلة → رسوب أكثر)');

// ---------- السوق
Market.daily(w, soc, 0);
const tariq = w.byId.tariq.rec; const bal0 = tariq.wallet.balance;
const mr = util.mkRng(3); let bought = 0;
for (let i = 0; i < 12; i++) { w.clock.minutes += 30; const sid = Market.chooseShop(w, soc, tariq, mr); const o = Market.visitShop(w, soc, tariq, sid, mr); if (o.type === 'buy') bought++; }
ok(bought > 0 && tariq.wallet.balance < bal0 + 1, 'شراء فعلي يخصم من الميزانية');
ok(soc.marketLog.length > 0 && tariq.wallet.log.length > 0, 'سجل السوق وسجل الوكيل');
ok(tariq.knowledge.some(k => k.source && k.source.type === 'market' && /سعر/.test(k.topic)), 'يتعلم أسعار المنتجات');
ok(tariq.memory.private.some(m => m.kind === 'purchase'), 'ذكرى شراء في عقله');
const totalStock = Object.values(soc.market.shops).reduce((a, s) => a + Object.values(s.items).reduce((b, i) => b + i.stock, 0), 0);
Market.daily(w, soc, 1); ok(Object.keys(soc.market.shops).length === 12, '12 محلاً بمخزون وأسعار');
const poor = w.byId.omar.rec; poor.wallet.balance = 0; const o2 = Market.visitShop(w, soc, poor, 'bakery', mr); ok(o2.type === 'none' && poor.experiences.some(e => e.outcome === 'failure'), 'لا مال = لا شراء وتجربة فشل محفوظة');

// ---------- المباراة
const mk = (n, seedv) => { const teams = Match.buildTeams(w.robots, n, seedv); return new Match.Sim({ seed: seedv || n, teams, duration: 120 }); };
let tot = 0, draws = 0, wins = [0, 0], stuck = 0, nan = 0, N = 60, shots = 0, passes = 0, okpass = 0, gks = 0, ownG = 0, maxG = 0;
const t0 = Date.now();
for (let n = 1; n <= N; n++) {
  const sim = mk(n, n * 31 + 5);
  if (sim.players.length !== 10 || sim.teams[0].formation === undefined) throw new Error('bad sim');
  let lastBall = null, still = 0;
  while (!sim.finished) {
    sim.step(0.1);
    for (const p of sim.players) if (!isFinite(p.x) || !isFinite(p.z)) nan++;
    if (!isFinite(sim.ball.x) || !isFinite(sim.ball.z)) nan++;
  }
  const sc = sim.teams[0].score + sim.teams[1].score; tot += sc; maxG = Math.max(maxG, sc);
  const r = sim.result(); if (r < 0) draws++; else wins[r]++;
  sim.players.forEach(p => { shots += p.stats.shots; passes += p.stats.passes; okpass += p.stats.passesOk; ownG += p.stats.ownGoals; });
  if (sim.remaining !== 0) stuck++;
}
console.log('   sim:', N, 'matches in', Date.now() - t0, 'ms; avg goals', (tot / N).toFixed(2), 'max', maxG, 'draws', draws, 'wins', wins, 'shots/m', (shots / N).toFixed(1), 'passes/m', (passes / N).toFixed(1), 'ok%', (okpass / Math.max(1, passes)).toFixed(2));
ok(nan === 0 && stuck === 0, 'لا قيم NaN وكل مباراة تنتهي عند 00:00');
ok(tot / N >= 2 && tot / N <= 14, 'متوسط الأهداف معقول: ' + (tot / N).toFixed(2));
ok(draws < N * 0.5 && wins[0] > 0 && wins[1] > 0, 'نتائج متنوعة (فوز للفريقين وتعادل أحياناً)');
ok(passes / N > 8, 'تمريرات فعلية في المباراة');
// تسجيل
const sim = mk(99, 4242); sim.step(300.5); ok(sim.finished && sim.clockStr() === '00:00', 'العداد يصل 00:00 وتتوقف المباراة');
const rec = Match.finalize(w, soc, sim, { no: soc.nextMatchNo++, t: w.clock.minutes });
ok(soc.matches.length === 1 && rec.teams[0].players.length === 5 && rec.teams[1].players.length === 5, 'سجل المباراة: فريقان × 5 لاعبين');
ok(w.robots.every(r => r.rec.sport.matches.length === 1 && r.rec.memory.private.some(m => m.kind === 'match' && m.source.ref == rec.no)), 'كل لاعب يتذكر المباراة بمصدرها');
const zq = Mind.answer(w, w.byId.zayd.rec, 'هل لعبت مباراة؟ ومن فاز؟'); console.log('   >', zq.text.replace(/\n/g, ' | '));
ok(/مباراة/.test(zq.text) && /\d–\d/.test(zq.text), 'الإجابة عن المباراة تأتي من السجل');
ok(w.robots.every(r => Mind.skill(r.rec, 'football').log.some(l => l.source && l.source.type === 'match')), 'مهارة كرة القدم تتطور بالمباراة مع مصدرها');

// ---------- الإجابة بلا اختلاق
const fresh = mkWorld(); Society.ensureAgent(fresh, fresh.byId.maya.rec);
const a1 = Mind.answer(fresh, fresh.byId.maya.rec, 'هل لعبت مباراة؟'); ok(/لم ألعب/.test(a1.text), 'لم تلعب → تقول ذلك ولا تخترع');
const a2 = Mind.answer(fresh, fresh.byId.maya.rec, 'ما هي عاصمة فرنسا؟'); ok(/لا أتذكر/.test(a2.text), 'سؤال خارج حياتها → "لا أتذكر"');
const a3 = Mind.answer(fresh, fresh.byId.maya.rec, 'ماذا تحلم أن تصبح؟'); console.log('   >', a3.text.replace(/\n/g, ' | ')); ok(/أحلم/.test(a3.text) && /أحلام|الحي|معرض|خطة اتصال|حملة/.test(a3.text), 'الحلم من الأهداف المحفوظة');
const a4 = Mind.answer(w, rn, 'ماذا درست في الجامعة؟'); console.log('   >', a4.text.replace(/\n/g, ' | ')); ok(/السنة/.test(a4.text) && a4.used.length > 0, 'الدراسة من الدروس المحفوظة');
const a5 = Mind.answer(w, tariq, 'ماذا تعلمت من السوق؟'); console.log('   >', a5.text.replace(/\n/g, ' | ')); ok(/اشتريت|سعر/.test(a5.text), 'السوق من التجارب المحفوظة');
const a6 = Mind.answer(w, rn, 'ماذا فعلت اليوم؟'); ok(typeof a6.text === 'string' && a6.text.length > 5, 'سؤال اليوم يجاب');
// إدارة
const km = Mind.find(rn, rn.knowledge[0].id); ok(Mind.manage(w, rn, km.item.id, 'disable') && km.item.status === 'disabled', 'تعطيل عنصر');
ok(!Mind.recall(rn, km.item.topic).some(h => h.item.id === km.item.id), 'العنصر المعطل لا يُسترجع');
ok(Mind.manage(w, rn, km.item.id, 'enable'), 'إعادة التفعيل');
const del = rn.words[0].id; ok(Mind.manage(w, rn, del, 'delete') && !rn.words.some(x => x.id === del) && rn.mind.deleted.length === 1, 'حذف عنصر مع أثر الحذف');
console.log('\n' + pass + ' passed, ' + fail + ' failed'); process.exit(fail ? 1 : 0);
