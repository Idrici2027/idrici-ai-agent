/* eslint-disable */
// مطابقة رواتب الخادم مع العميل: لا صرف مزدوج مهما تكرر التطبيق أو تقاطع مع الصرف المحلي. تشغيل: node android_app/test_world/economy_sync_test.js
'use strict';
const fs = require('fs'), path = require('path'), E = require('../assets/world/world_engine.js');
const seed = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'assets', 'world', 'robots_seed.json'), 'utf8'));
let pass = 0, fail = 0; const ok = (c, m) => { if (c) pass++; else { fail++; console.log('  FAIL- ' + m); } };
const Ec = E.economy, w = new E.World(JSON.parse(JSON.stringify(seed)), { minutesPerSecond: 1.2, startMinutes: 8 * 60 }), rec = w.byId.zayd.rec; Ec.ensure(w, rec);
const server = [{ agentId: 'zayd', period: '2026-12', amount: 1500 }, { agentId: 'zayd', period: '2027-01', amount: 1500 }, { agentId: 'lina', period: '2026-12', amount: 1700 }, { agentId: 'zayd', period: 'bad' }, null];
const before = rec.wallet.balance, r1 = Ec.applyServerSalaries(w, rec, server);
ok(r1.applied.join() === '2026-12,2027-01' && r1.skipped === 3, 'يطبّق فترتي zayd فقط ويتجاهل وكيلاً آخر وفترة تالفة');
ok(Math.abs(rec.wallet.balance - before - 2 * 750) < 0.01 && rec.econ.savings >= 300 - 0.01, 'الحصص نفسها: 750 معيشة + 150 ادخار + 300 عمل + 300 بحث لكل راتب');
const bal = rec.wallet.balance, r2 = Ec.applyServerSalaries(w, rec, server);
ok(r2.applied.length === 0 && rec.wallet.balance === bal, 'إعادة التطبيق لا تضيف شيئاً');
w.clock.minutes = Ec.paydayMinutes(0) + 5; const loc = Ec.payrollTick(w);
ok(rec.wallet.balance === bal && !Ec.due(w, rec).length, 'الصرف المحلي لا يكرر فترة دفعها الخادم');
ok(rec.econ.ledger.filter(x => x.cat === 'salary').length === 2, 'سجل واحد لكل راتب');
console.log(pass + ' passed, ' + fail + ' failed'); process.exit(fail ? 1 : 0);
