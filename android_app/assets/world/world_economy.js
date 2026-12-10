/* eslint-disable */
/**
 * world_economy.js — اقتصاد العالم الافتراضي: رواتب شهرية، ميزانيات، ادخار، سجل عمليات دائم.
 *
 * العملة «وحدة العالم» داخلية وخيالية: لا تقابل مالاً حقيقياً ولا تُسحب ولا تُحوَّل ولا تُشترى بمال حقيقي.
 * المصدر الزمني الوحيد هو ساعة العالم المحفوظة مع بيانات العالم (meta.json) — لا ساعة جهاز المستخدم، فلا يمكن
 * التلاعب بالراتب بتغيير تاريخ الهاتف. تقويم العالم: 12 شهراً × 30 يوماً يبدأ بالشهر 2026-12 (يوم العالم 0).
 * الراتب يُصرف مرة واحدة لكل (وكيل + شهر) بمعرّف `salary:<id>:<YYYY-MM>`؛ العلامة والرصيد والسجل تُكتب في
 * الدالة نفسها دفعة واحدة على سجل الوكيل نفسه، والسجل يُحفظ كاملاً بكتابة ذرّية (world_store.dart)، فلا يمكن أن
 * يُحفظ الرصيد دون علامة الصرف أو العكس. إعادة التشغيل أو تكرار الاستدعاء لا يصرف مرتين.
 * خادمياً: لا يوجد مصدر وقت خادمي في هذا التطبيق (التخزين محلي فقط)، لذا لا تُدّعى مزامنة بين الأجهزة.
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.WorldEconomy = factory();
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  var CURRENCY = { id: 'wu', nameAr: 'وحدة العالم', symbol: 'و.ع', virtual: true, note: 'عملة داخلية خيالية للعالم الافتراضي فقط؛ لا تقابل مالاً حقيقياً ولا تُسحب ولا تُحوَّل.' };
  var CAL = { epochYear: 2026, epochMonth: 12, monthDays: 30, payHour: 9 };
  // رواتب شهرية افتراضية موازنة بأسعار السوق (1–60 للسلعة) واستهلاك الوكلاء الفعلي (~20–60 يومياً).
  var SALARY = { zayd: 1500, lina: 1700, nemo: 1600, rakan: 1900, maya: 1550, tariq: 1650, noor: 1500, hadi: 1700, salma: 1500, omar: 1600 };
  var SPLIT = { work: 0.2, research: 0.2, savings: 0.1 }; // الباقي (50٪) = المعيشة → رصيد الوكيل المتاح للسوق
  var CAT_AR = { salary: 'راتب شهري', living: 'معيشة', work: 'ميزانية العمل', research: 'ميزانية البحث', savings: 'ادخار', topup: 'سحب من الادخار', refund: 'استرداد', lab: 'مخبر الأبحاث', other: 'أخرى' };
  var LEDGER_CAP = 5000, LEDGER_TRIM = 500;
  var LOW_BALANCE = 25, TOPUP = 100;

  function round(v, n) { var p = Math.pow(10, n == null ? 1 : n); return Math.round(v * p) / p; }
  function dayOf(world) { return Math.floor(world.clock.minutes / 1440); }

  /** فترة الراتب الموافقة ليوم العالم. */
  function periodOfDay(day) {
    var idx = Math.max(0, Math.floor(day / CAL.monthDays)), base = CAL.epochYear * 12 + (CAL.epochMonth - 1) + idx;
    var y = Math.floor(base / 12), m = base % 12 + 1;
    return { index: idx, id: y + '-' + (m < 10 ? '0' : '') + m, year: y, month: m, startDay: idx * CAL.monthDays, endDay: (idx + 1) * CAL.monthDays - 1 };
  }
  function periodById(id) { for (var i = 0; i < 600; i++) { var p = periodOfDay(i * CAL.monthDays); if (p.id === id) return p; } return null; }
  function paydayMinutes(idx) { return idx * CAL.monthDays * 1440 + CAL.payHour * 60; }

  function ensure(world, rec) {
    if (!rec.wallet) rec.wallet = { balance: 0, items: {}, log: [] };
    var e = rec.econ;
    if (!e || typeof e !== 'object') e = rec.econ = {};
    e.v = 1; e.currency = CURRENCY.id;
    if (typeof e.salary !== 'number') e.salary = SALARY[rec.id] || 1200;
    e.budgets = e.budgets || {}; if (typeof e.budgets.work !== 'number') e.budgets.work = 0; if (typeof e.budgets.research !== 'number') e.budgets.research = 0;
    if (typeof e.savings !== 'number') e.savings = 0;
    e.paid = e.paid || {}; e.ledger = e.ledger || []; e.monthly = e.monthly || {}; e.seq = e.seq || 0; e.archived = e.archived || { count: 0, income: 0, expense: 0 };
    if (typeof e.startPeriod !== 'number') e.startPeriod = periodOfDay(world ? dayOf(world) : 0).index;
    return e;
  }

  function monthSlot(e, pid) { return e.monthly[pid] || (e.monthly[pid] = { income: 0, expense: 0, byCat: {} }); }
  function push(world, rec, entry) {
    var e = rec.econ, t = world ? round(world.clock.minutes, 1) : 0, day = Math.floor(t / 1440);
    entry.id = entry.id || ('tx' + (++e.seq)); entry.t = t; entry.day = day; entry.period = periodOfDay(day).id; entry.balanceAfter = round(rec.wallet.balance, 1);
    e.ledger.push(entry);
    var ms = monthSlot(e, entry.period); if (entry.type === 'income') ms.income = round(ms.income + entry.amount, 1); else ms.expense = round(ms.expense + entry.amount, 1);
    ms.byCat[entry.cat] = round((ms.byCat[entry.cat] || 0) + entry.amount, 1);
    if (e.ledger.length > LEDGER_CAP) { // ضغط: الأقدم يُلخَّص في archived (الأرصدة الشهرية تبقى كاملة في monthly)
      var cut = e.ledger.splice(0, LEDGER_TRIM); cut.forEach(function (x) { e.archived.count++; if (x.type === 'income') e.archived.income = round(e.archived.income + x.amount, 1); else e.archived.expense = round(e.archived.expense + x.amount, 1); });
    }
    return entry;
  }
  function hasKey(e, key) { if (!key) return false; for (var i = e.ledger.length - 1; i >= 0; i--) if (e.ledger[i].key === key) return true; return false; }

  /** يصرف راتب فترة واحدة مرة واحدة فقط. */
  function pay(world, rec, period) {
    var e = ensure(world, rec), id = 'salary:' + rec.id + ':' + period.id;
    if (e.paid[period.id] || hasKey(e, id)) return { ok: false, dup: true, id: id };
    var sal = e.salary, w = round(sal * SPLIT.work, 1), rs = round(sal * SPLIT.research, 1), sv = round(sal * SPLIT.savings, 1), living = round(sal - w - rs - sv, 1);
    rec.wallet.balance = round(rec.wallet.balance + living, 1); e.budgets.work = round(e.budgets.work + w, 1); e.budgets.research = round(e.budgets.research + rs, 1); e.savings = round(e.savings + sv, 1);
    var tx = push(world, rec, { id: id, key: id, type: 'income', cat: 'salary', amount: sal, alloc: { living: living, work: w, research: rs, savings: sv }, note: 'راتب ' + period.id });
    e.paid[period.id] = tx.id; e.lastPaid = period.id;
    rec.wallet.log.push({ t: tx.t, day: tx.day, type: 'income', amount: living, note: 'راتب ' + period.id + ' (حصة المعيشة)' }); while (rec.wallet.log.length > 500) rec.wallet.log.shift();
    return { ok: true, id: id, amount: sal, alloc: tx.alloc };
  }

  /** يطبّق رواتب سجّلها الخادم (GET /world/server/salaries) على سجل الوكيل: لكل فترة مرة واحدة فقط (نفس مفتاح salary:<id>:<period> لـ pay). لا يلمس ساعة العالم المحلية؛ يتجاهل فترات غير معروفة أو لوكيل آخر. */
  function applyServerSalaries(world, rec, list) {
    var applied = [], skipped = 0;
    (list || []).forEach(function (x) {
      if (!x || x.agentId !== rec.id || !/^\d{4}-\d{2}$/.test(String(x.period))) { skipped++; return; }
      var p = periodById(x.period); if (!p) { skipped++; return; }
      var r = pay(world, rec, p); if (r.ok) applied.push(x.period); else skipped++;
    });
    return { applied: applied, skipped: skipped };
  }

  /** الفترات المستحقة الآن ولم تُصرف. */
  function due(world, rec) {
    var e = ensure(world, rec), now = world.clock.minutes, cur = periodOfDay(dayOf(world)).index, out = [];
    for (var i = e.startPeriod; i <= cur; i++) if (now >= paydayMinutes(i)) { var p = periodOfDay(i * CAL.monthDays); if (!e.paid[p.id]) out.push(p); }
    return out;
  }
  function topUp(world, rec) {
    var e = rec.econ, day = dayOf(world);
    if (rec.wallet.balance < LOW_BALANCE && e.savings >= TOPUP && !hasKey(e, 'topup:' + rec.id + ':' + day)) {
      e.savings = round(e.savings - TOPUP, 1); rec.wallet.balance = round(rec.wallet.balance + TOPUP, 1);
      push(world, rec, { key: 'topup:' + rec.id + ':' + day, type: 'income', cat: 'topup', amount: TOPUP, note: 'سحب من الادخار لتغطية المعيشة' });
      return true;
    }
    return false;
  }
  /** نداء دوري من المحرك (كل ساعة عالم). يعيد قائمة معرّفات الوكلاء الذين تغيّر سجلهم. */
  function payrollTick(world) {
    var changed = [];
    world.robots.forEach(function (r) {
      var rec = r.rec, ch = false; ensure(world, rec);
      due(world, rec).forEach(function (p) { if (pay(world, rec, p).ok) { ch = true; if (world._emit) world._emit('salary', { id: r.id, period: p.id }); } });
      if (topUp(world, rec)) ch = true;
      if (ch) changed.push(r.id);
    });
    return changed;
  }
  /** صرف من ميزانية (work/research) أو من الادخار أو من المعيشة. key يمنع التكرار عند إعادة المحاولة. */
  function spend(world, rec, cat, amount, note, key) {
    var e = ensure(world, rec);
    if (!(amount > 0) || !isFinite(amount)) return { ok: false, reason: 'invalid' };
    if (key && hasKey(e, key)) return { ok: false, reason: 'dup' };
    amount = round(amount, 1);
    if (cat === 'living') { if (rec.wallet.balance < amount) return { ok: false, reason: 'insufficient' }; rec.wallet.balance = round(rec.wallet.balance - amount, 1); }
    else if (cat === 'work' || cat === 'research') { if (e.budgets[cat] < amount) return { ok: false, reason: 'insufficient' }; e.budgets[cat] = round(e.budgets[cat] - amount, 1); }
    else if (cat === 'savings') { if (e.savings < amount) return { ok: false, reason: 'insufficient' }; e.savings = round(e.savings - amount, 1); }
    else return { ok: false, reason: 'bad_category' };
    var tx = push(world, rec, { key: key || null, type: 'expense', cat: cat, amount: amount, note: note || '' });
    return { ok: true, tx: tx };
  }
  /** يردّ مصروفاً سبق صرفه (مفتاحه key) مرة واحدة: مثلاً عند فشل خادم لا ذنب للوكيل فيه. */
  function refund(world, rec, key) {
    var e = ensure(world, rec), rk = 'refund:' + key; if (hasKey(e, rk)) return { ok: false, dup: true };
    var orig = null; for (var i = e.ledger.length - 1; i >= 0; i--) if (e.ledger[i].key === key && e.ledger[i].type === 'expense') { orig = e.ledger[i]; break; }
    if (!orig) return { ok: false, reason: 'not_found' };
    if (orig.cat === 'living') rec.wallet.balance = round(rec.wallet.balance + orig.amount, 1); else if (orig.cat === 'savings') e.savings = round(e.savings + orig.amount, 1); else e.budgets[orig.cat] = round((e.budgets[orig.cat] || 0) + orig.amount, 1);
    push(world, rec, { key: rk, type: 'income', cat: 'refund', amount: orig.amount, note: 'استرداد: ' + (orig.note || key), refundOf: orig.id });
    return { ok: true };
  }
  function canSpend(rec, cat, amount) { var e = rec.econ; if (!e) return false; if (cat === 'living') return rec.wallet.balance >= amount; if (cat === 'savings') return e.savings >= amount; return (e.budgets[cat] || 0) >= amount; }

  /** كشف حساب موحد: سجل الاقتصاد + مشتريات/مبيعات السوق من سجل المحفظة (دون ازدواج الراتب). */
  function statement(rec, limit) {
    var rows = [], e = rec.econ || { ledger: [] };
    e.ledger.forEach(function (x) { rows.push({ t: x.t, type: x.type, cat: x.cat, amount: x.amount, note: x.note || CAT_AR[x.cat] || '', src: 'ledger' }); });
    ((rec.wallet && rec.wallet.log) || []).forEach(function (x) {
      if (x.type === 'buy') rows.push({ t: x.t, type: 'expense', cat: 'living', amount: Math.abs(x.amount), note: 'شراء ' + x.qty + ' ' + x.name + ' من ' + x.shop, src: 'market' });
      else if (x.type === 'sell') rows.push({ t: x.t, type: 'income', cat: 'living', amount: Math.abs(x.amount), note: 'بيع ' + x.qty + ' ' + x.name, src: 'market' });
    });
    rows.sort(function (a, b) { return b.t - a.t; });
    return limit ? rows.slice(0, limit) : rows;
  }
  function summary(world, rec) {
    var e = ensure(world, rec), day = dayOf(world), cur = periodOfDay(day), nextIdx = world.clock.minutes >= paydayMinutes(cur.index) && e.paid[cur.id] ? cur.index + 1 : cur.index;
    var next = periodOfDay(nextIdx * CAL.monthDays), minsLeft = Math.max(0, paydayMinutes(nextIdx) - world.clock.minutes), mps = world.minutesPerSecond || 1.2;
    return { currency: CURRENCY, balance: round(rec.wallet.balance, 1), salary: e.salary, savings: e.savings, budgets: { work: e.budgets.work, research: e.budgets.research }, lastPaid: e.lastPaid || null,
      thisMonth: e.monthly[cur.id] || { income: 0, expense: 0, byCat: {} }, nextPay: { period: next.id, worldDay: Math.floor(paydayMinutes(nextIdx) / 1440), inWorldDays: round(minsLeft / 1440, 1), approxRealHours: round(minsLeft / mps / 3600, 1), onlyWhileWorldOpen: true }, period: cur };
  }

  return { CURRENCY: CURRENCY, CAL: CAL, SALARY: SALARY, SPLIT: SPLIT, CAT_AR: CAT_AR, periodOfDay: periodOfDay, periodById: periodById, paydayMinutes: paydayMinutes,
    ensure: ensure, pay: pay, applyServerSalaries: applyServerSalaries, due: due, payrollTick: payrollTick, spend: spend, refund: refund, canSpend: canSpend, statement: statement, summary: summary, topUp: topUp, LEDGER_CAP: LEDGER_CAP };
});
