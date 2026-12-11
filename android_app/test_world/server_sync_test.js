/* eslint-disable */
// ربط الهاتف بالخادم الدائم: دمج الحالة/الرواتب/المنتجات، منع التكرار، وضع الخادم، الرفع، تنزيل ملف بالتحقق.
// تشغيل: node android_app/test_world/server_sync_test.js
'use strict';
const fs = require('fs'), path = require('path'), E = require('../assets/world/world_engine.js');
const seed = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'assets', 'world', 'robots_seed.json'), 'utf8'));
let pass = 0, fail = 0; const ok = (c, m) => { if (c) pass++; else { fail++; console.log('  FAIL- ' + m); } };
const Lab = E.lab, Ec = E.economy;
const mk = () => { const w = new E.World(JSON.parse(JSON.stringify(seed)), { minutesPerSecond: 1.2, startMinutes: 8 * 60 }); w.labHost = true; return w; };
const H = 'a'.repeat(64), H2 = 'b'.repeat(64);
const state = (over) => Object.assign({ ok: true, worldMinutes: 5000, nextPayday: { period: '2027-01', inWorldDays: 3.2, approxRealHours: 1.1 }, wallets: { zayd: { balance: 100, work: 55.5, research: 44.5, savings: 10 } }, server: { now: 1e9, lastTickAt: 1e9 - 30, tickAgeSeconds: 30, canGenerate: true } }, over || {});
const prod = (over) => Object.assign({ id: 'p:job:zayd:1:ab12:v1', agentId: 'zayd', workId: 'job:zayd:1:ab12', title: 'برنامج تدريب القوة', kind: 'training_program', kindAr: 'برنامج تدريب', version: 1, supersedes: null, productState: 'document', evidenceLevel: 'draft', verification: 'unverified', origin: 'server', sources: [{ title: 'مرجع', url: 'https://example.org/a', verified: false }], description: 'وصف', summary: 'ملخص', worldMinutes: 4000, createdAt: 1e9 - 100, files: [{ name: 'prog.pdf', ext: 'pdf', role: 'main', size: 1234, sha256: H, pages: 3 }] }, over || {});
const payload = (over) => Object.assign({ ok: true, at: 1, state: state(), salaries: [], jobs: [], products: [] }, over || {});

// 1) فشل الاتصال: لا ادّعاء مزامنة، والوضع offline، ولا تغيير في المكتبة
let w = mk(); let r = Lab.applyServerSync(w, { ok: false, error: { code: 'no_connection', message: 'x' } });
ok(r.ok === false && Lab.serverView(w).mode === 'offline' && Lab.serverView(w).failedSyncs === 1, 'فشل الشبكة يُسجَّل offline بصدق');
ok(Lab.applyServerSync(w, { ok: true, state: {} }).ok === false && Lab.applyServerSync(w, null).ok === false, 'حمولة تالفة تُرفض ولا ترمي');

// 1b) فشل خدمة فرعية لا يمحو الخدمات التي نجحت في الدورة نفسها.
w = mk();
r = Lab.applyServerSync(w, payload({
  salariesOk: false, jobsOk: true, jobs: [{ id: 'job:lina:1:x', agentId: 'lina', state: 'running', stage: 'research' }],
  libraryOk: false, partialErrors: { salaries: 'timeout', library: 'timeout' }
}));
ok(r.ok && Lab.serverView(w).mode === 'server', 'فشل الرواتب/المكتبة لا يحوّل حالة الساعة إلى offline');
ok(Lab.serverView(w).jobs.length === 1 && Lab.serverView(w).jobs[0].agentId === 'lina', 'تُدمج المهام الناجحة رغم فشل المكتبة');
ok(Lab.serverView(w).lastError && Lab.serverView(w).lastError.code === 'partial_sync', 'يظهر فشل جزئي دون إسقاط بقية المزامنة');

// 2) وضع الخادم: نبضة حديثة ⇒ server؛ قديمة ⇒ idle_server
w = mk(); r = Lab.applyServerSync(w, payload());
ok(r.ok && r.mode === 'server' && Lab.serverMode(w), 'نبضة حديثة ⇒ mode=server');
r = Lab.applyServerSync(w, payload({ state: state({ server: { tickAgeSeconds: 99999, canGenerate: true } }) }));
ok(r.mode === 'idle_server' && !Lab.serverMode(w), 'نبضة قديمة (لا عامل) ⇒ idle_server ولا ادّعاء استقلالية');
// خادم قديم بلا حقل العمر: يُقارن تقدّم الساعة بين مزامنتين
w = mk(); const noInfo = (m) => payload({ state: { ok: true, worldMinutes: m, wallets: {} } });
ok(Lab.applyServerSync(w, noInfo(100)).mode === 'idle_server' && Lab.applyServerSync(w, noInfo(100)).mode === 'idle_server' && Lab.applyServerSync(w, noInfo(160)).mode === 'server', 'بلا حقل العمر: الساعة الثابتة = لا عامل، المتقدمة = عامل');

// 3) المشروع المحلي الجديد يُمنع في وضع الخادم (لا مصدران للحقيقة) ويُسمح في idle_server
w = mk(); Lab.applyServerSync(w, payload()); const zr = w.byId.zayd;
w.clock.minutes = 9 * 60; ok(Lab.onUniVisit(w, zr) === null && !Lab.agentState(w, 'zayd').active, 'وضع الخادم: لا مشروع محلي جديد');
w = mk(); Lab.applyServerSync(w, payload({ state: state({ server: { tickAgeSeconds: 99999 } }) }));
Ec.ensure(w, w.byId.zayd.rec); w.byId.zayd.rec.econ.budgets.research = 100; w.byId.zayd.rec.econ.budgets.work = 100;
const q = Lab.onUniVisit(w, w.byId.zayd); ok(q && q.stage === 'spot', 'idle_server: يستمر المخبر المحلي كما كان');
// مهمة خادمية جارية تمنع المحلي حتى بعد الانقطاع
w = mk(); Lab.applyServerSync(w, payload({ jobs: [{ id: 'job:zayd:1:ab', agentId: 'zayd', kind: 'training_program', state: 'running', stage: 'research', stageIdx: 2, chunk: 0, retries: 0 }] }));
Lab.applyServerSync(w, { ok: false, error: { code: 'no_connection' } });
ok(Lab.onUniVisit(w, w.byId.zayd) === null, 'مهمة خادمية جارية + انقطاع: لا بدء مشروع محلي منافس');

// 4) الرواتب: مرة واحدة لكل فترة مهما تكررت المزامنة، ولا تلمس وكيلاً آخر
w = mk(); const sal = [{ agentId: 'zayd', period: '2026-12', amount: 1500 }, { agentId: 'lina', period: '2026-12', amount: 1700 }, { agentId: 'zayd', period: 'bad' }];
const b0 = w.byId.zayd.rec.wallet.balance; Ec.ensure(w, w.byId.zayd.rec);
r = Lab.applyServerSync(w, payload({ salaries: sal })); const b1 = w.byId.zayd.rec.wallet.balance;
ok(r.salaries === 2 && Math.abs(b1 - b0 - 750) < 0.01, 'راتب كل وكيل مرة: +750 معيشة لزيد');
Lab.applyServerSync(w, payload({ salaries: sal })); ok(w.byId.zayd.rec.wallet.balance === b1, 'إعادة المزامنة لا تصرف مرتين');
ok(w.byId.zayd.rec.econ.ledger.filter(x => x.cat === 'salary').length === 1, 'سجل واحد للراتب');

// 5) انعكاس ميزانية الخادم على العمل/البحث في وضع الخادم فقط وحين لا مشروع محلي جارٍ
w = mk(); Lab.applyServerSync(w, payload());
ok(w.byId.zayd.rec.econ.budgets.work === 55.5 && w.byId.zayd.rec.econ.budgets.research === 44.5, 'ميزانيتا العمل والبحث تطابقان محفظة الخادم');
w = mk(); Lab.agentState(w, 'zayd').active = 'wX'; Ec.ensure(w, w.byId.zayd.rec); w.byId.zayd.rec.econ.budgets.work = 3;
Lab.applyServerSync(w, payload()); ok(w.byId.zayd.rec.econ.budgets.work === 3, 'مشروع محلي جارٍ: لا تُمحى مصروفاته المحلية');
w = mk(); Ec.ensure(w, w.byId.zayd.rec); w.byId.zayd.rec.econ.budgets.work = 3; Lab.applyServerSync(w, payload({ state: state({ server: { tickAgeSeconds: 99999 } }) }));
ok(w.byId.zayd.rec.econ.budgets.work === 3, 'idle_server: لا انعكاس');
// قيم مالية تالفة لا تُقبل
w = mk(); Lab.applyServerSync(w, payload({ state: state({ wallets: { zayd: { balance: -1, work: NaN, research: 1, savings: 1 }, lina: { balance: 1, work: Infinity, research: 1, savings: 1 } } }) }));
ok(Object.keys(Lab.serverView(w).wallets).length === 0 || Lab.serverView(w).wallets.zayd === undefined, 'قيم NaN/Infinity لا تدخل المحافظ');

// 6) المنتجات: دمج مرة واحدة، تحديث بلا تكرار، حفظ مسار الملف المحلي المتحقَّق منه
w = mk(); r = Lab.applyServerSync(w, payload({ products: [prod()] }));
const L = Lab.ensureLab(w.society); ok(r.products.added === 1 && L.library.length === 1, 'منتج خادمي واحد أُضيف');
const x = L.library[0]; ok(x.id === 'srv:p:job:zayd:1:ab12:v1' && x.origin === 'server' && x.status === 'done' && x.file.remote === true && x.file.path === null && x.file.sha256 === H, 'سجل صالح بملف بعيد غير منزَّل ببصمة');
ok(Lab.byId(w, x.id) === x && Lab.filter(w, { agent: 'zayd' }).length === 1 && Lab.view(w).library.length === 1, 'يظهر في البحث والعرض');
Lab.applyServerSync(w, payload({ products: [prod()] })); ok(L.library.length === 1, 'مزامنة ثانية لا تكرر المنتج');
// تنزيل: بصمة غير مطابقة تُرفض؛ المطابقة تُسجَّل
ok(Lab.applyFileResult(w, { ok: true, productId: x.serverProductId, name: 'prog.pdf', path: 'world/library/srv_abc/prog.pdf', sha256: H2 }).ok === false && x.file.path === null, 'بصمة مختلفة تُرفض ولا يُسجَّل مسار');
ok(Lab.applyFileResult(w, { ok: true, productId: x.serverProductId, name: 'prog.pdf', path: '../../etc/x.pdf', sha256: H }).ok === false, 'مسار غير آمن يُرفض');
ok(Lab.applyFileResult(w, { ok: true, productId: x.serverProductId, name: 'prog.pdf', path: 'world/library/srv_abc/prog.pdf', sha256: H }).ok === true && x.file.path === 'world/library/srv_abc/prog.pdf' && x.file.remote === false, 'تنزيل متحقَّق منه يُسجَّل');
Lab.applyServerSync(w, payload({ products: [prod({ evidenceLevel: 'literature_review', verification: 'sources_verified' })] }));
ok(x.file.path === 'world/library/srv_abc/prog.pdf' && x.evidenceLevel === 'literature_review' && x.sourcesStatus === 'verified', 'التحديث يحفظ النسخة المنزَّلة (نفس البصمة) ويحدّث مستوى الدليل');
Lab.applyServerSync(w, payload({ products: [prod({ files: [{ name: 'prog.pdf', ext: 'pdf', role: 'main', size: 9, sha256: H2, pages: 1 }] })] }));
ok(x.file.path === null && x.file.remote === true, 'ملف تغيّرت بصمته على الخادم لا يُعدّ منزَّلاً');
// منتجات تالفة تُتخطى
w = mk(); r = Lab.applyServerSync(w, payload({ products: [null, { id: 1 }, prod({ agentId: 'ghost' }), prod({ files: [] }), prod({ files: [{ name: 'a.pdf', ext: 'pdf', sha256: 'zz' }] })] }));
ok(r.products.added === 0 && r.products.skipped === 5, 'منتجات تالفة أو لوكيل غير موجود تُتخطى كلها');
// إصدار لاحق يشير لسابقه
w = mk(); Lab.applyServerSync(w, payload({ products: [prod(), prod({ id: 'p:job:zayd:1:ab12:v2', version: 2, supersedes: 'p:job:zayd:1:ab12:v1', workId: 'job:zayd:1:ab12', files: [{ name: 'v2.pdf', ext: 'pdf', role: 'main', size: 5, sha256: H2, pages: 1 }] })] }));
ok(Lab.versionsOf(w, 'srv:p:job:zayd:1:ab12:v2').length === 2, 'سلسلة الإصدارات محفوظة');

// 7) عزل المالكين: منتج وكيل لا يدخل سجل وكيل آخر
w = mk(); Lab.applyServerSync(w, payload({ products: [prod()] }));
ok(Lab.filter(w, { agent: 'lina' }).length === 0 && Lab.filter(w, { agent: 'zayd' }).length === 1, 'لا تسرب بين الوكلاء');

// 8) الرفع: عمل محلي منجز بملف ببصمة يُرشَّح مرة، ويُربط بلا تكرار عند عودته من الخادم
w = mk(); const lib = Lab.ensureLab(w.society).library;
lib.push({ id: 'w7_noor', agentId: 'noor', title: 'رواية قديمة', description: 'd', summary: 's', kind: 'novel', kindAr: 'رواية', productState: 'document', version: 1, status: 'done', origin: 'ai', sources: [], file: { name: 'a.pdf', ext: 'pdf', role: 'main', size: 500, sha256: H, path: 'world/library/w7_noor/a.pdf', pages: 2 }, files: [] });
lib.push({ id: 'w8_noor', agentId: 'noor', title: 'بلا ملف', status: 'done', file: null, files: [] });
lib.push({ id: 'w9_noor', agentId: 'noor', title: 'قيد التنفيذ', status: 'development', file: null, files: [] });
const cands = Lab.uploadCandidates(w, 5); ok(cands.length === 1 && cands[0].workId === 'w7_noor' && cands[0].files[0].sha256 === H && cands[0].extendsId === null, 'مرشَّح واحد فقط: منجز وله ملف محلي ببصمة');
r = Lab.applyServerSync(w, payload()); ok(r.uploads.length === 1 && r.uploads[0].workId === 'w7_noor', 'نتيجة المزامنة تتضمن ما يجب رفعه (حدّ 2 لكل دورة)');
Lab.applyUploadResult(w, { workId: 'w7_noor', ok: false, error: { code: 'no_connection' } });
ok(lib[0].uploadTries === 1 && !lib[0].uploadBlocked && Lab.uploadCandidates(w, 5).length === 1, 'فشل شبكة: عدّاد محاولات ويُعاد لاحقاً');
Lab.applyUploadResult(w, { workId: 'w7_noor', ok: false, error: { code: 'duplicate_product' } });
ok(lib[0].uploadBlocked === 'duplicate_product' && Lab.uploadCandidates(w, 5).length === 0, 'رفض دائم: لا إعادة إرسال');
lib[0].uploadBlocked = null; delete lib[0].uploadBlocked; lib[0].uploadTries = 0;
Lab.applyUploadResult(w, { workId: 'w7_noor', ok: true, productId: 'p:w7_noor:v1' });
ok(lib[0].serverProductId === 'p:w7_noor:v1' && Lab.uploadCandidates(w, 5).length === 0, 'بعد الرفع لا يُرشَّح ثانية');
r = Lab.applyServerSync(w, payload({ products: [prod({ id: 'p:w7_noor:v1', workId: 'w7_noor', agentId: 'noor', origin: 'client_sync', title: 'رواية قديمة' })] }));
ok(r.products.linked === 1 && r.products.added === 0 && lib.filter(x => x.agentId === 'noor').length === 3 && lib[0].file.path === 'world/library/w7_noor/a.pdf', 'عودة المنتج من الخادم تُربط بالعمل المحلي: لا نسخة مكررة ولا فقد للمسار المحلي');
// عمل خادمي لا يُعاد رفعه
w = mk(); Lab.applyServerSync(w, payload({ products: [prod()] })); ok(Lab.uploadCandidates(w, 5).length === 0, 'المنتج الخادمي لا يُرفع');

// 9) الحفظ/الاستعادة: كل شيء داخل society.lab يُسلسل ويعود بلا فقد
w = mk(); Lab.applyServerSync(w, payload({ products: [prod()], jobs: [{ id: 'job:zayd:2:x', agentId: 'zayd', state: 'paused', stage: 'plan', retries: 1, lastError: 'e' }] }));
const rt = JSON.parse(JSON.stringify(w.society.lab)); ok(rt.server.mode === 'server' && rt.library.length === 1 && rt.server.jobs[0].state === 'paused', 'الحالة تُسلسل وتُستعاد');
ok(Lab.serverView(w).jobs.length === 1 && Lab.serverBusy(w, 'zayd') && !Lab.serverBusy(w, 'lina'), 'serverBusy يخص الوكيل صاحب المهمة');

// 10) ربط ثابت (لا يغني عن الاختبار الفعلي أعلاه): كل رسالة جسر ترسلها الواجهة يعالجها Flutter، وكل مسار يطلبه Dart موجود فعلاً في الراوتر
const rd = (...p) => fs.readFileSync(path.join(__dirname, '..', ...p), 'utf8');
const ui = rd('assets', 'world', 'world_agents_ui.js'), ctl = rd('lib', 'world', 'world_controller.dart'), api = rd('lib', 'chat_api.dart'), srv = rd('..', 'backend', 'world_server.py'), html = rd('assets', 'world', 'world.html'), home = rd('lib', 'home_screen.dart');
['srv:sync', 'srvctl:', 'srvstart:', 'srvfile:'].forEach(m => ok(ui.indexOf("bridge('" + m) >= 0 && ctl.indexOf("'" + m) >= 0, 'رسالة الجسر ' + m + ' مُرسَلة من الواجهة ومعالَجة في WorldController'));
const routes = [['/world/server/state', 'GET'], ['/world/server/salaries', 'GET'], ['/world/lab/jobs', 'GET'], ['/world/lab/jobs', 'POST'], ['/world/library', 'GET'], ['/world/library/file', 'GET'], ['/world/library/upload', 'POST']];
routes.forEach(([r, m]) => ok(api.indexOf("'" + r + "'") >= 0 && srv.indexOf('@router.' + m.toLowerCase() + '("' + r + '")') >= 0, 'مسار ' + m + ' ' + r + ' مستعمل في ChatApi وموجود في world_server.py'));
ok(api.indexOf("/world/lab/jobs/$jobId/$action") >= 0 && srv.indexOf('"/world/lab/jobs/{jid}/{action}"') >= 0, 'مسار تحكم المهام مطابق');
ok(api.indexOf('/world/server/tick') >= 0 && api.indexOf("'/world/server/tick'") < 0, 'الهاتف لا يستدعي tick (مفتاح العامل سرّي)');
['serverSync', 'serverUploadResult', 'serverFileResult', 'serverNote'].forEach(f => ok(html.indexOf(f + ':') >= 0 && ctl.indexOf('window.world.' + f) >= 0, 'window.world.' + f + ' معرَّفة في الصفحة ومستدعاة من Flutter'));
ok(home.indexOf('serverLink: WorldServerLink(') >= 0 && ['worldServerState', 'worldServerSalaries', 'worldLabJobs', 'worldLibrary(', 'worldLabStartJob', 'worldLabJobAction', 'worldLibraryUpload', 'worldLibraryFile'].every(n => home.indexOf(n) >= 0), 'home_screen يمرّر كل دوال الخادم الدائم');
ok(/_syncTimer\?\.cancel\(\)/.test(ctl) && /_stopServerSync\(\); \/\/ لا مؤقت/.test(ctl), 'مؤقت المزامنة يُلغى عند إغلاق العالم/التخلص منه');

console.log(pass + ' passed, ' + fail + ' failed'); process.exit(fail ? 1 : 0);
