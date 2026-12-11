/* eslint-disable */
/**
 * world_lab.js — «مخبر الأبحاث» داخل الجامعة: مشاريع الوكلاء على مراحل زمنية محفوظة، ومكتبة دائمة، ومنع تكرار الأفكار.
 *
 * صدق مهم (لا ادّعاء بما لا يوجد):
 *  - هذه الوحدة تدير الدورة والجدولة والحالة فقط. كتابة المحتوى الفعلي (بحث/فكرة/فصول/مراجعة) وتوليد الملفات (PDF/PNG/ZIP)
 *    يتمان في الخادم (backend/world_lab.py) عبر طلب `lab_request` يرسله العالم إلى Flutter ثم الخادم. لا يوجد توليد محلي.
 *  - إن لم يتوفر الخادم/النموذج/الشبكة تبقى المرحلة «بانتظار الخادم» مع سبب ظاهر وموعد المحاولة التالية؛ لا يُختلق شيء.
 *  - لا يعمل الوكلاء في الخلفية: تُنفَّذ خطوة واحدة فقط عند زيارة الوكيل للجامعة والعالم مفتوح؛ الواجهة تعرض آخر تنفيذ والتالي.
 *  - لا يوجد APK ما لم يُبنَ فعلاً؛ حالة المنتج تُسجَّل بدقة (فكرة/نموذج تصميم/نموذج أولي/ملف برمجي/منتج اختُبر).
 * التخزين: society.lab (يُحفظ مع society.json بكتابة ذرّية) + ملفات المنتجات على الجهاز (Dart) ومساراتها في السجل.
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory(require('./world_society.js'), require('./world_economy.js'));
  else root.WorldLab = factory(root.WorldSociety, root.WorldEconomy);
})(typeof self !== 'undefined' ? self : this, function (Soc, Econ) {
  'use strict';

  var STAGES = [
    { id: 'spot', ar: 'رصد مشكلة أو فرصة', cost: 4, cat: 'research' },
    { id: 'propose', ar: 'اقتراح موضوع مختلف', cost: 4, cat: 'research' },
    { id: 'research', ar: 'البحث وجمع المصادر', cost: 12, cat: 'research' },
    { id: 'plan', ar: 'الخطة والمهام والأهداف', cost: 6, cat: 'work' },
    { id: 'develop', ar: 'الدراسة والتطوير', cost: 10, cat: 'work' },
    { id: 'review', ar: 'المراجعة والتحقق', cost: 8, cat: 'work' },
    { id: 'produce', ar: 'إنشاء الملف النهائي', cost: 15, cat: 'work' },
    { id: 'lessons', ar: 'الدروس المستفادة', cost: 2, cat: 'work' }
  ];
  var STAGE_BY = {}; STAGES.forEach(function (s, i) { s.idx = i; STAGE_BY[s.id] = s; });
  var STATUS_AR = { idea: 'فكرة', research: 'بحث', development: 'تطوير', review: 'مراجعة', done: 'مكتمل', stopped: 'متوقف', failed: 'فشل' };
  var STATE_AR = { idea: 'فكرة', design: 'نموذج تصميم', prototype: 'نموذج أولي', code: 'ملف برمجي', tested: 'منتج اختُبر', draft: 'مسودة', document: 'وثيقة', artwork: 'عمل فني' };

  var MIN_GAP = 120;            // أدنى فاصل بين خطوتين لنفس الوكيل (دقائق العالم)
  var DAILY_CAP = 6;            // أقصى طلبات خادم يومياً لكل وكيل (حد تكلفة)
  var GLOBAL_PENDING_CAP = 3;   // أقصى طلبات معلقة معاً في العالم
  var PENDING_TIMEOUT = 1800;   // لا نحكم على طلب مخبر بطيء بالفشل بعد دقائق قليلة؛ 30 دقيقة عالم حقيقية
  var MAX_RETRIES = 4;
  var BACKOFF = [60, 120, 240, 480];
  var SIM_REJECT = 0.55, SIM_EXTEND = 0.3;

  // أنواع المنتجات لكل وكيل. chunks = عدد خطوات التطوير؛ ext = الملفات الناتجة؛ state = حالة المنتج الصادقة.
  var KINDS = {
    zayd: [['training_program', 'برنامج تدريب أو تحسين أداء', 3, ['pdf'], 'document'], ['sports_tool_design', 'تصميم أداة/منتج رياضي', 3, ['pdf'], 'design'], ['nutrition_guide', 'دليل تغذية/لياقة عام', 3, ['pdf'], 'document'], ['performance_analysis', 'تحليل أداء وخطة قابلة للقياس', 3, ['pdf'], 'document']],
    lina: [['market_report', 'تقرير سوق موثق', 3, ['pdf'], 'document'], ['custody_security_guide', 'دليل أمان المحافظ والحفظ', 3, ['pdf'], 'document'], ['edu_token_design', 'تصميم عملة تعليمية غير قابلة للتداول', 3, ['pdf'], 'design'], ['portfolio_simulation', 'محاكاة محفظة افتراضية', 3, ['pdf'], 'document'], ['regulation_review', 'مراجعة تنظيمية وفرص دخل قانونية', 3, ['pdf'], 'document']],
    nemo: [['paper', 'ورقة بحثية', 4, ['pdf'], 'draft']],
    rakan: [['trade_report', 'تقرير فكرة تجارية قابلة للاختبار', 3, ['pdf'], 'document']],
    maya: [['comms_plan', 'خطة اتصال/محتوى', 3, ['pdf'], 'document']],
    tariq: [['app_project', 'تطبيق (مصدر واختبارات)', 6, ['zip'], 'code']],
    noor: [['novel', 'رواية/كتاب كامل', 10, ['pdf', 'md'], 'document']],
    hadi: [['security_guide', 'دليل دفاعي في الأمن السيبراني', 3, ['pdf'], 'document']],
    salma: [['painting', 'لوحة تشكيلية أصلية', 1, ['png', 'jpg', 'pdf'], 'artwork']],
    omar: [['startup_guide', 'دليل مشروع إنترنت', 3, ['pdf'], 'document']]
  };
  var PAPER_FIELDS = ['Artificial Intelligence', 'Data Mining', 'Deep Learning', 'Image Processing', 'Agentic AI', 'Generative AI', 'Large Language Models', 'Cloud Computing'];
  var EXT_MIME = { pdf: 'application/pdf', png: 'image/png', jpg: 'image/jpeg', zip: 'application/zip', md: 'text/markdown', apk: 'application/vnd.android.package-archive' };

  function round(v, n) { var p = Math.pow(10, n == null ? 1 : n); return Math.round(v * p) / p; }
  function clone(o) { return JSON.parse(JSON.stringify(o)); }
  function norm(s) { return String(s || '').replace(/[\u064B-\u0652\u0640]/g, '').replace(/[إأآ]/g, 'ا').replace(/ى/g, 'ي').replace(/ة/g, 'ه').toLowerCase(); }
  function tokens(s) { return norm(s).split(/[^a-z0-9\u0621-\u064A]+/).filter(function (t) { return t.length >= 3; }); }
  function gramSet(s) { var t = tokens(s), g = {}; t.forEach(function (x) { g[x] = 1; }); for (var i = 0; i + 1 < t.length; i++) g[t[i] + ' ' + t[i + 1]] = 1; return g; }
  /** تشابه جاكارد على الكلمات وأزواجها (0..1). */
  function similarity(a, b) { var A = gramSet(a), B = gramSet(b), inter = 0, uni = 0, k; for (k in A) { uni++; if (B[k]) inter++; } for (k in B) if (!A[k]) uni++; return uni ? inter / uni : 0; }
  function workText(w) { return [w.title, w.description, (w.keywords || []).join(' ')].join(' '); }

  function ensureLab(society) {
    var L = society.lab; if (!L || typeof L !== 'object') L = society.lab = {};
    L.v = 1; L.library = L.library || []; L.agents = L.agents || {}; L.seq = L.seq || 0; L.log = L.log || [];
    return L;
  }
  function agentState(world, id) {
    var L = ensureLab(world.society), a = L.agents[id];
    if (!a) a = L.agents[id] = { active: null, lastRun: -1e9, nextRunAt: 0, lessons: [], requests: { day: -1, n: 0 }, kindCount: {}, fieldCount: {}, stats: { done: 0, failed: 0, requests: 0 } };
    a.lessons = a.lessons || []; a.kindCount = a.kindCount || {}; a.fieldCount = a.fieldCount || {}; a.requests = a.requests || { day: -1, n: 0 };
    return a;
  }
  function worksOf(world, id) { return ensureLab(world.society).library.filter(function (w) { return w.agentId === id; }); }
  function byId(world, wid) { var l = ensureLab(world.society).library; for (var i = 0; i < l.length; i++) if (l[i].id === wid) return l[i]; return null; }
  function logEv(world, text, id) { var L = ensureLab(world.society); L.log.push({ t: round(world.clock.minutes, 1), agent: id || null, text: text }); while (L.log.length > 400) L.log.shift(); }
  function touch(world, id) { world.societyDirty = true; if (id && world.dirty) world.dirty[id] = true; }

  function pickKind(world, rec) {
    var list = KINDS[rec.id] || KINDS.nemo, a = agentState(world, rec.id), best = null;
    list.forEach(function (k) { var n = a.kindCount[k[0]] || 0; if (!best || n < best.n) best = { k: k, n: n }; });
    return best.k;
  }
  function pickField(world, rec) {
    if (rec.id !== 'nemo') return null; var a = agentState(world, rec.id), best = null;
    PAPER_FIELDS.forEach(function (f) { var n = a.fieldCount[f] || 0; if (!best || n < best.n) best = { f: f, n: n }; }); return best.f;
  }

  /** ينشئ مشروعاً جديداً (مرحلة الرصد) للوكيل إن لم يكن عنده مشروع نشط. */
  function startProject(world, rec) {
    var a = agentState(world, rec.id), L = ensureLab(world.society); if (a.active) return null;
    var k = pickKind(world, rec), field = pickField(world, rec);
    var w = { id: 'w' + (++L.seq) + '_' + rec.id, agentId: rec.id, agentName: rec.identity.fullNameAr || rec.identity.nameAr, specialty: rec.identity.specialty || (rec.profile && rec.profile.specialty) || '',
      title: '', description: '', summary: '', keywords: [], kind: k[0], kindAr: k[1], field: field, exts: k[3].slice(), ext: k[3][0], productState: 'idea',
      createdAt: round(world.clock.minutes, 1), startedAt: round(world.clock.minutes, 1), finishedAt: null, status: 'idea', stage: 'spot', progress: 0,
      sources: [], sourcesStatus: 'none', review: null, issues: [], lessons: [], version: 1, prevVersionId: null, relatedIds: [], similarity: null, file: null, files: [], stageLog: [], origin: null,
      run: { stageIdx: 0, chunk: 0, chunksTotal: k[2], revisions: 0, retries: 0, nextRunAt: 0, pending: null, content: [], spot: null, plan: null, proposeTries: 0, avoid: [], blocked: null, lastError: null } };
    L.library.push(w); a.active = w.id; logEv(world, 'بدأ مشروعاً جديداً (' + k[1] + ')', rec.id); touch(world, rec.id); return w;
  }

  function progressOf(w) {
    var r = w.run, n = STAGES.length, base = r.stageIdx;
    if (STAGES[Math.min(r.stageIdx, n - 1)].id === 'develop') base = 4 + (r.chunk / Math.max(1, r.chunksTotal)) * 1;
    else if (r.stageIdx > 4) base = r.stageIdx - 1 + 1;
    return w.status === 'done' ? 1 : round(Math.min(0.97, base / (n - 1 + 0.001) * 0.97), 2);
  }
  function statusFor(w) { var s = w.run.stageIdx; return s <= 1 ? 'idea' : s === 2 ? 'research' : (s === 3 || s === 4) ? 'development' : 'review'; }

  /** بناء طلب الخادم للمرحلة الحالية. */
  function buildRequest(world, rec, w) {
    var a = agentState(world, rec.id), r = w.run, st = STAGES[r.stageIdx];
    var prev = worksOf(world, rec.id).filter(function (x) { return x.id !== w.id && x.title; }).map(function (x) { return { id: x.id, title: x.title, description: x.description, keywords: x.keywords, version: x.version }; });
    var req = { reqId: w.id + ':' + st.id + ':' + r.chunk + ':' + r.revisions + ':' + (r.retries + r.proposeTries * 10), workId: w.id, agentId: rec.id, stage: st.id, chunk: r.chunk, chunksTotal: r.chunksTotal,
      agent: { id: rec.id, name: rec.identity.fullNameAr, specialty: rec.identity.specialty, personality: rec.personality && rec.personality.summary, style: rec.personality && rec.personality.speechStyle, values: rec.personality && rec.personality.values, skills: (rec.skills || []).map(function (s) { return s.id + ':' + round(s.level, 2); }) },
      kind: w.kind, kindAr: w.kindAr, field: w.field, exts: w.exts, version: w.version,
      work: { title: w.title, description: w.description, keywords: w.keywords, spot: r.spot, plan: r.plan, sources: w.sources, issues: w.issues, extendsId: w.prevVersionId },
      previous: prev, avoid: r.avoid.slice(), lessons: a.lessons.slice(-8), at: round(world.clock.minutes, 1) };
    if (st.id === 'develop' || st.id === 'review' || st.id === 'produce') req.content = r.content.slice();
    return req;
  }

  /** يُستدعى عند زيارة الوكيل للجامعة؛ ينفّذ خطوة واحدة بالأكثر إن حان موعدها. يعيد الطلب المرسل أو null. */
  function onUniVisit(world, r) {
    var rec = r.rec; if (!world.labHost) return null;
    if (world.labOfflineUntil && world.clock.minutes < world.labOfflineUntil) return null; // الخادم غير متاح مؤخراً: لا بدء ولا صرف
    var a = agentState(world, rec.id), now = world.clock.minutes, day = Math.floor(now / 1440);
    // طلب معلق منتهٍ → فشل بإعادة محاولة
    var w = a.active ? byId(world, a.active) : null;
    if (w && w.run.pending && now - w.run.pending.at > PENDING_TIMEOUT) fail(world, w, 'timeout');
    if (!w && (serverMode(world) || serverBusy(world, rec.id))) return null; // الخادم الدائم هو مصدر الحقيقة للمشاريع الجديدة: لا مشروع محلي منافس
    if (!w) { if (a.stats.done + a.stats.failed >= 0) w = startProject(world, rec); if (!w) return null; }
    var run = w.run;
    if (w.status === 'stopped' || w.status === 'failed' || w.status === 'done') { a.active = null; return null; }
    if (run.pending) return null;
    if (now < run.nextRunAt || now - a.lastRun < MIN_GAP) return null;
    if (a.requests.day !== day) { a.requests.day = day; a.requests.n = 0; }
    if (a.requests.n >= DAILY_CAP) { run.blocked = 'daily_cap'; return null; }
    var pend = 0; Object.keys(ensureLab(world.society).agents).forEach(function (k) { var x = ensureLab(world.society).agents[k]; if (x.active) { var ww = byId(world, x.active); if (ww && ww.run.pending) pend++; } });
    if (pend >= GLOBAL_PENDING_CAP) { run.blocked = 'global_cap'; return null; }
    var st = STAGES[run.stageIdx];
    var sp = Econ.spend(world, rec, st.cat, st.cost, 'مخبر الأبحاث — ' + st.ar, 'lab:' + w.id + ':' + st.id + ':' + run.chunk + ':' + run.revisions + ':' + (run.retries + run.proposeTries * 10));
    if (!sp.ok && sp.reason !== 'dup') { run.blocked = 'budget'; run.nextRunAt = now + 180; touch(world, rec.id); return null; }
    var req = buildRequest(world, rec, w);
    run.pending = { reqId: req.reqId, stage: st.id, at: round(now, 1) }; run.blocked = null; a.lastRun = now; a.requests.n++; a.stats.requests++;
    touch(world, rec.id);
    if (world._emit) world._emit('lab_request', { id: rec.id, request: req });
    return req;
  }

  // أخطاء بنية تحتية (لا ذنب للمشروع): تُستردّ التكلفة ويُؤجَّل التنفيذ بلا احتساب فشل. أخطاء المحتوى تُحتسب.
  var INFRA = { no_connection: 1, no_server: 1, timeout: 1, provider_error: 1, font_missing: 1, runtime: 1, server_error: 1, too_large: 0 };
  function fail(world, w, reason, detail) {
    var run = w.run, a = agentState(world, w.agentId), now = world.clock.minutes, rec = world.byId[w.agentId] && world.byId[w.agentId].rec, st = STAGES[run.stageIdx];
    var pendingKey = run.pending ? 'lab:' + w.id + ':' + st.id + ':' + run.chunk + ':' + run.revisions + ':' + (run.retries + run.proposeTries * 10) : null;
    run.pending = null; run.lastError = { reason: reason, detail: String(detail || '').slice(0, 200), at: round(now, 1) };
    if (INFRA[reason]) {
      if (rec && pendingKey) Econ.refund(world, rec, pendingKey);
      run.infra = Math.min((run.infra || 0) + 1, 6); run.nextRunAt = now + BACKOFF[Math.min(run.infra - 1, BACKOFF.length - 1)];
      if (reason === 'no_connection' || reason === 'no_server') world.labOfflineUntil = now + 240;
      run.blocked = 'waiting_server'; touch(world, w.agentId); return;
    }
    run.retries++;
    if (run.retries >= MAX_RETRIES) { w.status = 'failed'; w.finishedAt = round(now, 1); a.active = null; a.stats.failed++; logEv(world, 'فشل المشروع «' + (w.title || w.kindAr) + '» بعد ' + run.retries + ' محاولات: ' + reason, w.agentId); }
    else run.nextRunAt = now + BACKOFF[Math.min(run.retries - 1, BACKOFF.length - 1)];
    touch(world, w.agentId);
  }
  function advance(world, w, label) {
    var run = w.run, a = agentState(world, w.agentId), now = world.clock.minutes;
    run.pending = null; run.retries = 0; run.infra = 0; run.lastError = null; run.blocked = null; world.labOfflineUntil = 0; run.nextRunAt = now + MIN_GAP;
    w.stageLog.push({ stage: STAGES[run.stageIdx].id, chunk: run.chunk, at: round(now, 1), origin: w.origin, note: label || '' });
    if (w.stageLog.length > 60) w.stageLog.shift();
    w.progress = progressOf(w); touch(world, w.agentId);
  }

  /** نتيجة الخادم لمرحلة: res = { reqId, ok, data, error, origin }. */
  function applyResult(world, res) {
    if (!res || !res.reqId) return { ok: false, reason: 'bad_result' };
    var wid = String(res.reqId).split(':')[0], w = byId(world, wid); if (!w) return { ok: false, reason: 'unknown_work' };
    var run = w.run; if (!run.pending || run.pending.reqId !== res.reqId) return { ok: false, reason: 'stale' }; // نتيجة قديمة/مكررة تُتجاهل
    var st = STAGES[run.stageIdx], rec = world.byId[w.agentId] && world.byId[w.agentId].rec, a = agentState(world, w.agentId), d = res.data || {};
    if (!res.ok) { fail(world, w, res.error && res.error.code || 'server_error', res.error && res.error.message); return { ok: false, reason: 'failed' }; }
    w.origin = res.origin || 'server';
    if (st.id === 'spot') { if (!d.problem) return failBad(world, w, 'empty_spot'); run.spot = { problem: String(d.problem).slice(0, 600), opportunity: String(d.opportunity || '').slice(0, 600) }; run.stageIdx++; advance(world, w, 'رصد'); }
    else if (st.id === 'propose') {
      var title = String(d.title || '').trim(); if (!title || !d.description) return failBad(world, w, 'empty_proposal');
      var cand = { title: title, description: String(d.description), keywords: (d.keywords || []).map(String).slice(0, 10) }, prev = worksOf(world, w.agentId).filter(function (x) { return x.id !== w.id && x.title; }), best = { s: 0, id: null };
      prev.forEach(function (x) { var s = similarity(workText(cand), workText(x)); if (s > best.s) best = { s: s, id: x.id }; });
      var ext = d.extendsId && prev.some(function (x) { return x.id === d.extendsId; }) ? d.extendsId : null, decision;
      if (best.s >= SIM_REJECT && !(ext && ext === best.id)) decision = 'rejected_duplicate';
      else if (ext) decision = 'extension'; else if (best.s >= SIM_EXTEND && best.id) { ext = best.id; decision = 'extension'; } else decision = 'new';
      w.similarity = { score: round(best.s, 2), comparedWith: best.id, decision: decision, differsFrom: String(d.differsFrom || '').slice(0, 300), at: round(world.clock.minutes, 1) };
      logEv(world, 'مراجعة التشابه لـ«' + title + '»: ' + decision + ' (' + w.similarity.score + ')', w.agentId);
      if (decision === 'rejected_duplicate') {
        run.avoid.push(title); run.proposeTries++; run.pending = null; run.nextRunAt = world.clock.minutes + 30;
        if (run.proposeTries >= 3) { w.status = 'failed'; w.finishedAt = round(world.clock.minutes, 1); a.active = null; a.stats.failed++; logEv(world, 'تعذر اقتراح فكرة جديدة مختلفة بعد 3 محاولات', w.agentId); }
        touch(world, w.agentId); return { ok: true, rejected: true };
      }
      w.title = title; w.description = cand.description; w.keywords = cand.keywords; w.summary = String(d.summary || cand.description).slice(0, 400);
      if (ext) { var p = byId(world, ext); w.prevVersionId = ext; w.version = (p.version || 1) + 1; w.relatedIds = [ext]; }
      run.stageIdx++; advance(world, w, decision);
    }
    else if (st.id === 'research') {
      var srcs = (d.sources || []).filter(function (s) { return s && s.title && s.url; }).slice(0, 12).map(function (s) { return { title: String(s.title), author: String(s.author || ''), url: String(s.url), publishedAt: s.publishedAt || null, accessedAt: s.accessedAt || null, verified: !!s.verified, via: s.via || null }; });
      w.sources = srcs; w.sourcesStatus = srcs.length ? (srcs.every(function (s) { return s.verified; }) ? 'verified' : 'partly_verified') : 'unverified';
      run.researchNotes = String(d.notes || '').slice(0, 2000); run.stageIdx++; advance(world, w, w.sourcesStatus);
    }
    else if (st.id === 'plan') { run.plan = { tasks: (d.tasks || []).slice(0, 14).map(function (t, i) { return { id: 't' + i, text: String(t.text || t), done: false }; }), goals: (d.goals || []).map(String).slice(0, 6) }; run.stageIdx++; advance(world, w, 'خطة'); }
    else if (st.id === 'develop') {
      var text = String(d.text || ''); if (text.length < 40) return failBad(world, w, 'empty_chunk');
      run.content.push(text.slice(0, 60000)); run.chunk++;
      if (run.plan && run.plan.tasks[run.chunk - 1]) run.plan.tasks[run.chunk - 1].done = true;
      if (run.chunk >= run.chunksTotal) run.stageIdx++; advance(world, w, 'تطوير ' + run.chunk + '/' + run.chunksTotal);
    }
    else if (st.id === 'review') {
      var score = Number(d.score); score = isFinite(score) ? Math.max(0, Math.min(1, score)) : 0;
      w.review = { score: round(score, 2), verdict: d.verdict === 'revise' ? 'revise' : 'pass', notes: (d.issues || []).map(String).slice(0, 10), improve: (d.improve || []).map(String).slice(0, 10), at: round(world.clock.minutes, 1) };
      w.issues = w.review.notes;
      if (w.review.verdict === 'revise' && run.revisions < 2) { run.revisions++; run.chunksTotal++; run.stageIdx = 4; advance(world, w, 'مراجعة: يحتاج تحسيناً'); }
      else { run.stageIdx++; advance(world, w, 'مراجعة ' + w.review.score); }
    }
    else if (st.id === 'produce') {
      var f = d.file; if (!f || !f.path || !(f.size > 0) || f.valid !== true) return failBad(world, w, 'invalid_file');
      w.file = { path: String(f.path), size: f.size, ext: f.ext || w.ext, mime: EXT_MIME[f.ext || w.ext] || 'application/octet-stream', sha256: f.sha256 || null, valid: true, checkedAt: round(world.clock.minutes, 1), pages: f.pages || null };
      w.files = (d.files || []).filter(function (x) { return x && x.path && x.size > 0 && x.valid === true; }).map(function (x) { return { path: String(x.path), size: x.size, ext: x.ext, role: x.role || null, sha256: x.sha256 || null, valid: true }; });
      w.files.unshift({ path: w.file.path, size: w.file.size, ext: w.file.ext, role: 'main', sha256: w.file.sha256, valid: true });
      var kd = (KINDS[w.agentId] || []).filter(function (k) { return k[0] === w.kind; })[0];
      w.productState = d.productState || (kd ? kd[4] : 'document'); w.apk = d.apk || null; w.notes = d.notes || null; if (d.title) w.title = String(d.title);
      run.content = []; // المصدر القابل للتحرير محفوظ ضمن files (إن طلبه النوع)؛ لا نبقي النص في society
      run.stageIdx++; advance(world, w, 'ملف');
    }
    else if (st.id === 'lessons') {
      var ls = (d.lessons || []).map(String).filter(Boolean).slice(0, 5); if (!ls.length && w.review) ls = w.review.improve.slice(0, 3);
      w.lessons = ls; ls.forEach(function (l) { a.lessons.push(l); }); a.lessons = a.lessons.slice(-30);
      if (rec) ls.forEach(function (l) { Soc.Mind.learnFact(world, rec, { topic: 'درس من مخبر الأبحاث', text: l, public: false, from: 'self', trust: 'experienced', source: Soc.util.source('lab', w.id) }); });
      w.status = 'done'; w.stage = 'done'; w.progress = 1; w.finishedAt = round(world.clock.minutes, 1); a.active = null; a.stats.done++; a.kindCount[w.kind] = (a.kindCount[w.kind] || 0) + 1; if (w.field) a.fieldCount[w.field] = (a.fieldCount[w.field] || 0) + 1;
      run.pending = null; logEv(world, 'أنجز «' + w.title + '» وحُفظ في المكتبة', w.agentId);
      if (rec) Soc.Mind.remember(world, rec, { kind: 'work', importance: 0.7, place: 'univ', text: 'أنجزت في مخبر الأبحاث «' + w.title + '» (' + w.kindAr + ').', source: Soc.util.source('lab', w.id), key: 'lab:' + w.id });
      if (world._emit) world._emit('lab_done', { id: w.agentId, workId: w.id }); touch(world, w.agentId); return { ok: true, done: true };
    }
    if (w.status !== 'done') { w.status = statusFor(w); w.stage = STAGES[Math.min(run.stageIdx, STAGES.length - 1)].id; w.progress = progressOf(w); }
    return { ok: true };
  }
  function failBad(world, w, code) { fail(world, w, code); return { ok: false, reason: code }; }

  function stop(world, wid) { var w = byId(world, wid); if (!w || w.status === 'done') return false; w.status = 'stopped'; var a = agentState(world, w.agentId); if (a.active === w.id) a.active = null; w.run.pending = null; touch(world, w.agentId); return true; }
  /** إعادة محاولة مشروع فاشل/متوقف من آخر مرحلة (بلا فقد). */
  function resume(world, wid) { var w = byId(world, wid); if (!w || w.status === 'done') return false; var a = agentState(world, w.agentId); if (a.active && a.active !== w.id) return false; w.status = statusFor(w); w.run.retries = 0; w.run.pending = null; w.run.nextRunAt = 0; w.run.proposeTries = 0; w.finishedAt = null; a.active = w.id; touch(world, w.agentId); return true; }

  /** عرض الحالة للواجهة (يُقرأ مباشرة من السجل). */
  function view(world) {
    var L = ensureLab(world.society), now = world.clock.minutes;
    return { library: L.library, agents: world.robots.map(function (r) { var a = agentState(world, r.id), w = a.active ? byId(world, a.active) : null; var next = w ? Math.max(w.run.nextRunAt, a.lastRun + MIN_GAP) : 0;
      return { id: r.id, name: r.rec.identity.fullNameAr, specialty: r.rec.identity.specialty, active: w ? { id: w.id, title: w.title || '(قيد الاقتراح)', kindAr: w.kindAr, stage: w.stage, stageAr: STAGES[Math.min(w.run.stageIdx, STAGES.length - 1)].ar, progress: w.progress, status: w.status, pending: !!w.run.pending, blocked: w.run.blocked, error: w.run.lastError, lastRun: a.lastRun > -1e8 ? a.lastRun : null, nextRunAt: next, nextInMin: Math.max(0, round(next - now, 0)) } : null, stats: a.stats }; }),
      hostAvailable: !!world.labHost, log: L.log.slice(-60) };
  }
  function filter(world, q) {
    q = q || {}; var s = q.search ? norm(q.search) : '';
    return ensureLab(world.society).library.filter(function (w) {
      if (q.agent && w.agentId !== q.agent) return false; if (q.specialty && w.specialty !== q.specialty) return false; if (q.ext && !w.files.concat(w.file ? [w.file] : []).some(function (f) { return f.ext === q.ext; })) return false;
      if (q.status && w.status !== q.status) return false; if (q.fromT != null && w.createdAt < q.fromT) return false; if (q.toT != null && w.createdAt > q.toT) return false;
      if (s && norm(w.title + ' ' + w.description).indexOf(s) < 0) return false; return true;
    }).sort(function (a, b) { return b.createdAt - a.createdAt; });
  }
  /** كل إصدارات عمل (السلسلة عبر prevVersionId) دون حذف أي منها. */
  function versionsOf(world, wid) {
    var L = ensureLab(world.society).library, w = byId(world, wid), root = w; while (root && root.prevVersionId) root = byId(world, root.prevVersionId);
    if (!root) return []; var out = [root], cur = root, guard = 0;
    while (guard++ < 50) { var nx = L.filter(function (x) { return x.prevVersionId === cur.id; })[0]; if (!nx) break; out.push(nx); cur = nx; } return out;
  }


  // ====================================================================================================================
  // الخادم الدائم (backend/world_server.py): مصدر الحقيقة للمشاريع الجديدة والمنتجات والرواتب والساعة.
  // Flutter ينقل JSON الخادم كما هو (GET state/salaries/lab/jobs/library) إلى serverSync؛ هذه الدوال تتحقق وتدمج دون حذف أي شيء محلي.
  //  - لا ساعة خادمية تتقدم (لا عامل/cron) ⇒ mode='idle_server' ويستمر المخبر المحلي القديم كما كان.
  //  - الخادم يتقدم ⇒ mode='server': لا تبدأ مشاريع محلية جديدة (المشاريع المحلية الجارية تُكمل ولا تُفقد).
  //  - منتج الخادم يُدمج مرة واحدة (المفتاح serverProductId)، ومنتج رفعه الهاتف يُربط بعمله المحلي (workId) فلا يتكرر.
  // ====================================================================================================================
  var SERVER_FRESH_S = 600;       // آخر نبضة خادمية أقدم من هذا ⇒ العامل غير نشط
  var UPLOAD_MAX_TRIES = 4;
  var UPLOAD_PERMANENT = { duplicate_product: 1, idempotency_conflict: 1, bad_payload: 1, bad_file: 1, bad_base64: 1, sha256_mismatch: 1, invalid_file: 1, local_missing: 1, local_mismatch: 1 };
  var JOB_STATE_AR = { running: 'جارية', paused: 'متوقفة مؤقتاً', stopped: 'متوقفة', failed: 'فاشلة', done: 'مكتملة' };

  function srvRec(world) { var L = ensureLab(world.society); if (!L.server || typeof L.server !== 'object') L.server = { mode: 'unknown', ok: false, at: null, jobs: [], wallets: {}, lastError: null, failedSyncs: 0, prevMinutes: null }; return L.server; }
  function serverMode(world) { var L = world && world.society && world.society.lab; return !!(L && L.server && L.server.mode === 'server'); }
  /** هل للوكيل مهمة خادمية غير منتهية (تمنع بدء مشروع محلي حتى لو انقطع الخادم الآن)؟ */
  function serverBusy(world, agentId) {
    var L = world && world.society && world.society.lab; if (!L || !L.server || !Array.isArray(L.server.jobs)) return false;
    return L.server.jobs.some(function (j) { return j && j.agentId === agentId && (j.state === 'running' || j.state === 'paused'); });
  }
  function fin(v) { return typeof v === 'number' && isFinite(v); }
  function str(v, n) { return typeof v === 'string' ? v.slice(0, n) : ''; }
  function safeJob(j) {
    if (!j || typeof j !== 'object' || typeof j.id !== 'string' || typeof j.agentId !== 'string') return null;
    return { id: str(j.id, 160), agentId: str(j.agentId, 40), kind: str(j.kind, 60), state: str(j.state, 20), stage: str(j.stage, 20), stageIdx: fin(j.stageIdx) ? j.stageIdx : 0, chunk: fin(j.chunk) ? j.chunk : 0, retries: fin(j.retries) ? j.retries : 0,
      title: str(j.title, 200) || null, lastError: j.lastError ? str(String(j.lastError), 200) : null, productId: typeof j.productId === 'string' ? str(j.productId, 160) : null, version: fin(j.version) ? j.version : 1, nextRunAt: fin(j.nextRunAt) ? j.nextRunAt : 0 };
  }
  function safeSources(list) {
    return (Array.isArray(list) ? list : []).filter(function (x) { return x && typeof x === 'object'; }).slice(0, 20).map(function (x) {
      return { title: str(x.title, 200), author: x.author ? str(String(x.author), 120) : '', publishedAt: x.publishedAt ? str(String(x.publishedAt), 40) : '', url: str(x.url, 400), accessedAt: x.accessedAt ? str(String(x.accessedAt), 40) : '', verified: x.verified === true };
    });
  }
  function safeFile(f) {
    if (!f || typeof f !== 'object' || typeof f.name !== 'string' || typeof f.ext !== 'string' || !/^[a-f0-9]{64}$/.test(String(f.sha256 || ''))) return null;
    return { name: str(f.name, 120), ext: str(f.ext, 6).toLowerCase(), role: f.role ? str(String(f.role), 20) : 'main', size: fin(f.size) && f.size >= 0 ? f.size : 0, sha256: f.sha256, pages: fin(f.pages) ? f.pages : null };
  }

  /** يدمج منتجات الخادم في المكتبة المحلية. لا حذف ولا استبدال لملف محلي؛ يعيد {added, updated, linked, skipped}. */
  function mergeProducts(world, products) {
    var L = ensureLab(world.society), out = { added: 0, updated: 0, linked: 0, skipped: 0 };
    (Array.isArray(products) ? products : []).forEach(function (pr) {
      if (!pr || typeof pr !== 'object' || typeof pr.id !== 'string' || pr.id.length > 160 || typeof pr.agentId !== 'string' || !world.byId[pr.agentId] || typeof pr.title !== 'string' || !pr.title.trim()) { out.skipped++; return; }
      var files = (Array.isArray(pr.files) ? pr.files : []).map(safeFile).filter(Boolean);
      if (!files.length) { out.skipped++; return; }
      var ex = null, i;
      for (i = 0; i < L.library.length; i++) { var c = L.library[i]; if (c.serverProductId === pr.id || c.id === 'srv:' + pr.id) { ex = c; break; } }
      if (!ex && typeof pr.workId === 'string' && pr.origin === 'client_sync') { var lw = byId(world, pr.workId); if (lw && lw.agentId === pr.agentId && !lw.serverProductId) ex = lw; }
      var srcs = safeSources(pr.sources), status = pr.verification === 'sources_verified' ? 'verified' : (srcs.length ? 'unverified' : 'none');
      if (ex && ex.origin !== 'server') { // عمل محلي أُرسل إلى الخادم: نربطه فقط ونحفظ ملفاته ومساراتها كما هي
        ex.serverProductId = pr.id; ex.serverSyncedAt = world.clock.minutes; ex.evidenceLevel = str(pr.evidenceLevel, 30) || ex.evidenceLevel || null; ex.serverVerification = str(pr.verification, 30) || null;
        delete ex.uploadError; out.linked++; touch(world, ex.agentId); return;
      }
      var rec = world.byId[pr.agentId].rec, ident = rec.identity || {};
      var prev = typeof pr.supersedes === 'string' && pr.supersedes ? 'srv:' + pr.supersedes : null;
      var base = { id: 'srv:' + pr.id, serverProductId: pr.id, origin: 'server', agentId: pr.agentId, agentName: ident.fullNameAr || ident.nameAr || pr.agentId, specialty: ident.specialty || '', title: str(pr.title, 200), description: str(pr.description, 2000), summary: str(pr.summary, 600),
        keywords: [], kind: str(pr.kind, 60), kindAr: str(pr.kindAr, 80) || str(pr.kind, 60), field: null, exts: files.map(function (f) { return f.ext; }), ext: files[0].ext, productState: str(pr.productState, 30) || 'document', evidenceLevel: str(pr.evidenceLevel, 30) || 'draft', serverVerification: str(pr.verification, 30) || null,
        status: 'done', stage: 'done', progress: 1, version: fin(pr.version) && pr.version >= 1 ? pr.version : 1, prevVersionId: prev && byId(world, prev) ? prev : null, relatedIds: [], similarity: null,
        sources: srcs, sourcesStatus: status, review: null, issues: [], lessons: [], notes: pr.notes ? str(String(pr.notes), 600) : '', apk: pr.apk && typeof pr.apk === 'object' ? { built: pr.apk.built === true, reason: str(String(pr.apk.reason || ''), 200) } : null,
        createdAt: fin(pr.worldMinutes) ? round(pr.worldMinutes, 1) : round(world.clock.minutes, 1), startedAt: fin(pr.worldMinutes) ? round(pr.worldMinutes, 1) : round(world.clock.minutes, 1), finishedAt: fin(pr.worldMinutes) ? round(pr.worldMinutes, 1) : round(world.clock.minutes, 1),
        stageLog: [], run: { stageIdx: STAGES.length - 1, chunk: 0, chunksTotal: 0, revisions: 0, retries: 0, nextRunAt: 0, pending: null, content: [], spot: null, plan: null, proposeTries: 0, avoid: [], blocked: null, lastError: null } };
      var prevFiles = ex ? (ex.file ? [ex.file] : []).concat(ex.files || []) : [];
      base.files = files.map(function (f) { // نحتفظ بمسار نسخة سبق تنزيلها والتحقق منها (نفس البصمة فقط)
        var old = prevFiles.filter(function (o) { return o.name === f.name && o.sha256 === f.sha256 && o.path; })[0];
        return { name: f.name, ext: f.ext, role: f.role, size: f.size, sha256: f.sha256, pages: f.pages, path: old ? old.path : null, remote: !old };
      });
      var main = base.files.filter(function (f) { return f.role === 'main'; })[0] || base.files[0];
      base.file = main; base.files = base.files.filter(function (f) { return f !== main; });
      if (ex) { var k; for (k in base) if (k !== 'id') ex[k] = base[k]; out.updated++; touch(world, ex.agentId); }
      else { L.library.push(base); out.added++; touch(world, base.agentId); }
    });
    return out;
  }

  /** يطبّق نتيجة جلب الخادم. payload = {ok, at, state, salaries, jobs, products, error}. يعيد ملخصاً + uploads (أعمال محلية تنتظر الرفع). */
  function applyServerSync(world, p) {
    var S = srvRec(world), L = ensureLab(world.society);
    if (!p || typeof p !== 'object' || p.ok !== true || !p.state || typeof p.state !== 'object' || !fin(p.state.worldMinutes)) {
      S.ok = false; S.failedSyncs = (S.failedSyncs || 0) + 1; S.mode = 'offline';
      S.lastError = { code: str(p && p.error && p.error.code, 40) || 'bad_payload', message: str(p && p.error && p.error.message, 200), at: round(world.clock.minutes, 1) };
      touch(world, null); return { ok: false, mode: S.mode, error: S.lastError };
    }
    var st = p.state, info = st.server && typeof st.server === 'object' ? st.server : null, alive;
    if (info && fin(info.tickAgeSeconds)) alive = info.tickAgeSeconds <= SERVER_FRESH_S;
    else alive = fin(S.prevMinutes) && st.worldMinutes > S.prevMinutes; // خادم أقدم بلا حقل العمر: نقارن تقدّم الساعة بين مزامنتين
    S.prevMinutes = st.worldMinutes;
    S.ok = true;
    S.lastError = p.partialErrors && typeof p.partialErrors === 'object'
      ? { code: 'partial_sync', message: Object.keys(p.partialErrors).map(function (k) { return k + ': ' + str(p.partialErrors[k], 100); }).join(' · '), at: round(world.clock.minutes, 1) }
      : null;
    S.at = fin(p.at) ? p.at : null; S.mode = alive ? 'server' : 'idle_server';
    S.worldMinutes = st.worldMinutes; S.nextPayday = st.nextPayday && typeof st.nextPayday === 'object' ? { period: str(st.nextPayday.period, 10), inWorldDays: fin(st.nextPayday.inWorldDays) ? st.nextPayday.inWorldDays : null, approxRealHours: fin(st.nextPayday.approxRealHours) ? st.nextPayday.approxRealHours : null } : null;
    S.tickAgeSeconds = info && fin(info.tickAgeSeconds) ? info.tickAgeSeconds : null; S.canGenerate = info ? info.canGenerate === true : null;
    if (p.jobsOk === true || Array.isArray(p.jobs)) {
      S.jobs = (Array.isArray(p.jobs) ? p.jobs : []).map(safeJob).filter(Boolean).slice(-200);
    }
    var wl = {}; if (st.wallets && typeof st.wallets === 'object') Object.keys(st.wallets).forEach(function (k) { var x = st.wallets[k]; if (world.byId[k] && x && fin(x.balance) && fin(x.work) && fin(x.research) && fin(x.savings)) wl[k] = { balance: x.balance, work: x.work, research: x.research, savings: x.savings }; });
    S.wallets = wl;
    var sum = { ok: true, mode: S.mode, salaries: 0, mirrored: 0 };
    world.robots.forEach(function (r) {
      var rec = r.rec; Econ.ensure(world, rec);
      var ap = (p.salariesOk === true || Array.isArray(p.salaries))
        ? Econ.applyServerSalaries(world, rec, Array.isArray(p.salaries) ? p.salaries : [])
        : { applied: [] };
      if (ap.applied.length) { sum.salaries += ap.applied.length; touch(world, r.id); }
      var w = wl[r.id], a = agentState(world, r.id);
      // ميزانيتا العمل/البحث تُصرفان من محفظة الخادم للمشاريع الخادمية: تُعكس محلياً فقط حين لا مشروع محلي جارٍ (حتى لا تُمحى مصروفات محلية)
      if (S.mode === 'server' && w && !a.active) {
        var e = rec.econ;
        if (Math.abs(e.budgets.work - w.work) > 0.05 || Math.abs(e.budgets.research - w.research) > 0.05) { e.budgets.work = round(w.work, 1); e.budgets.research = round(w.research, 1); sum.mirrored++; touch(world, r.id); }
      }
    });
    sum.products = (p.libraryOk === true || Array.isArray(p.products))
      ? mergeProducts(world, p.products) : { added: 0, updated: 0, linked: 0, skipped: 0 };
    sum.uploads = (S.mode === 'server' || S.mode === 'idle_server') && p.libraryOk !== false ? uploadCandidates(world, 2) : [];
    logEv(world, 'مزامنة الخادم: ' + (S.mode === 'server' ? 'نشط' : 'متصل لكن بلا عامل') + ' · رواتب ' + sum.salaries + ' · منتجات جديدة ' + sum.products.added + ' · مرتبطة ' + sum.products.linked);
    world.societyDirty = true; return sum;
  }

  /** أعمال محلية منجزة لم تصل الخادم بعد (ملفاتها على الجهاز بالبصمة المسجّلة). حدّ أقصى n لكل دورة. */
  function uploadCandidates(world, n) {
    var L = ensureLab(world.society), out = [];
    for (var i = 0; i < L.library.length && out.length < n; i++) {
      var w = L.library[i];
      if (!w || w.origin === 'server' || w.serverProductId || w.status !== 'done' || w.uploadBlocked || (w.uploadTries || 0) >= UPLOAD_MAX_TRIES || !w.title) continue;
      var fl = (w.file ? [w.file] : []).concat(w.files || []).filter(function (f) { return f && f.path && /^[a-f0-9]{64}$/.test(String(f.sha256 || '')) && f.size > 0; });
      if (!fl.length || !/^[A-Za-z0-9_:.\-]{1,120}$/.test(w.id)) continue;
      var prevW = w.prevVersionId ? byId(world, w.prevVersionId) : null;
      out.push({ workId: w.id, agentId: w.agentId, title: w.title, description: w.description || '', summary: w.summary || '', version: w.version || 1, kind: w.kind || 'other', kindAr: w.kindAr || '', productState: w.productState || 'document',
        sources: safeSources(w.sources), extendsId: prevW && prevW.serverProductId ? prevW.serverProductId : null,
        files: fl.map(function (f) { return { path: f.path, ext: f.ext, role: f.role || 'main', pages: f.pages == null ? null : f.pages, sha256: f.sha256, size: f.size }; }) });
    }
    return out;
  }
  /** نتيجة رفع عمل محلي. نجاح/تكرار ⇒ ربط؛ رفض دائم ⇒ لا إعادة؛ فشل عابر ⇒ عدّاد محاولات. */
  function applyUploadResult(world, r) {
    if (!r || typeof r.workId !== 'string') return false; var w = byId(world, r.workId); if (!w || w.origin === 'server') return false;
    if (r.ok === true && typeof r.productId === 'string') { w.serverProductId = str(r.productId, 160); w.serverSyncedAt = round(world.clock.minutes, 1); delete w.uploadError; delete w.uploadBlocked; }
    else { var code = str(r.error && r.error.code, 40) || 'upload_failed'; w.uploadError = code; if (UPLOAD_PERMANENT[code]) w.uploadBlocked = code; else w.uploadTries = (w.uploadTries || 0) + 1; }
    touch(world, w.agentId); world.societyDirty = true; return true;
  }
  /** نتيجة تنزيل ملف منتج خادمي: تُسجَّل نسخة محلية فقط بعد أن تحقق Flutter من SHA-256. */
  function applyFileResult(world, r) {
    if (!r || typeof r.productId !== 'string' || typeof r.name !== 'string') return { ok: false };
    var w = null, L = ensureLab(world.society); for (var i = 0; i < L.library.length; i++) if (L.library[i].serverProductId === r.productId) { w = L.library[i]; break; } if (!w) return { ok: false };
    if (r.ok !== true || typeof r.path !== 'string' || !/^world\/library\/[A-Za-z0-9_\-]{1,64}\/[A-Za-z0-9_\-]+\.[A-Za-z0-9]{1,5}$/.test(r.path)) return { ok: false, error: r.error || { code: 'download_failed' } };
    var fl = (w.file ? [w.file] : []).concat(w.files || []), f = fl.filter(function (x) { return x.name === r.name; })[0];
    if (!f || f.sha256 !== r.sha256) return { ok: false, error: { code: 'sha256_mismatch' } };
    f.path = r.path; f.remote = false; touch(world, w.agentId); world.societyDirty = true; return { ok: true, path: r.path };
  }
  function serverView(world) {
    var S = srvRec(world); return { mode: S.mode, ok: S.ok, at: S.at, worldMinutes: S.worldMinutes == null ? null : S.worldMinutes, nextPayday: S.nextPayday || null, tickAgeSeconds: S.tickAgeSeconds == null ? null : S.tickAgeSeconds, canGenerate: S.canGenerate == null ? null : S.canGenerate,
      lastError: S.lastError || null, failedSyncs: S.failedSyncs || 0, jobs: S.jobs || [], wallets: S.wallets || {}, jobStateAr: JOB_STATE_AR };
  }

  return { STAGES: STAGES, KINDS: KINDS, PAPER_FIELDS: PAPER_FIELDS, STATUS_AR: STATUS_AR, STATE_AR: STATE_AR, MIN_GAP: MIN_GAP, DAILY_CAP: DAILY_CAP, SIM_REJECT: SIM_REJECT,
    similarity: similarity, ensureLab: ensureLab, agentState: agentState, startProject: startProject, onUniVisit: onUniVisit, applyResult: applyResult, fail: fail, stop: stop, resume: resume, view: view, filter: filter, versionsOf: versionsOf, byId: byId, buildRequest: buildRequest,
    serverMode: serverMode, serverBusy: serverBusy, applyServerSync: applyServerSync, mergeProducts: mergeProducts, uploadCandidates: uploadCandidates, applyUploadResult: applyUploadResult, applyFileResult: applyFileResult, serverView: serverView, SERVER_FRESH_S: SERVER_FRESH_S };
});
