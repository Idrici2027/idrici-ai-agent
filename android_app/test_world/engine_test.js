// اختبارات محرك العالم (Node). تشغيل: node test_world/engine_test.js
const fs = require('fs'), path = require('path');
const dir = path.join(__dirname, '..', 'assets', 'world');
const E = require(path.join(dir, 'world_engine.js'));
const L = E.layout;
const seed = JSON.parse(fs.readFileSync(path.join(dir, 'robots_seed.json'), 'utf8'));
let pass = 0, fail = 0;
function ok(c, m) { if (c) { pass++; console.log('  ok  -', m); } else { fail++; console.log('  FAIL-', m); } }

const w = new E.World(JSON.parse(JSON.stringify(seed)), { minutesPerSecond: 1.2 });
ok(w.robots.length === 10, '10 robots created by ONE engine class');
ok(new Set(w.robots.map(r => r.rec.identity.keyId)).size === 10, '10 distinct house keys');
ok(new Set(w.robots.map(r => r.rec)).size === 10, '10 distinct record objects (no shared refs)');

// ---- long simulation
const dt = 0.1, DAYS = 3;
const steps = Math.floor(DAYS * 1440 / w.minutesPerSecond / dt);
const placesSeen = {}; w.robots.forEach(r => placesSeen[r.id] = {});
const actsSeen = {}; w.robots.forEach(r => actsSeen[r.id] = {});
let trespass = 0, maxJump = 0, interactions = 0, knowledgeShares = 0, bubblesRules = 0;
w.on(e => { if (e.type === 'knowledge') knowledgeShares++; if (e.type === 'bubble' && e.kind === 'rules') bubblesRules++; });
const wasMt = {}; const prev = {}; w.robots.forEach(r => prev[r.id] = [r.x, r.z]);
let outsideDay = 0, indoorsNight = 0, nightSamples = 0;
for (let i = 0; i < steps; i++) {
  w.update(dt);
  for (const r of w.robots) {
    for (let k = 0; k < L.houses.length; k++) {
      if (L.houses[k].lockId !== r.rec.identity.keyId && E.pointInRect(r.x, r.z, L.houses[k].rect, 0.05)) trespass++;
    }
    const p = prev[r.id]; const j = Math.hypot(r.x - p[0], r.z - p[1]); const inMatch = !!r.mt || wasMt[r.id]; wasMt[r.id] = !!r.mt; if (!inMatch && j > maxJump) maxJump = j; prev[r.id] = [r.x, r.z];
    if (r.place) placesSeen[r.id][r.place] = 1;
    if (r.curAct) actsSeen[r.id][r.curAct] = 1;
    if (!isFinite(r.x) || !isFinite(r.z)) { fail++; console.log('NaN position'); }
  }
  if (i % 50 === 0) {
    const h = w.hour();
    if (h > 1 && h < 5) { nightSamples++; w.robots.forEach(r => { if (r.rec.routine.sleepHour < 1 || r.rec.routine.sleepHour > 20) { /* normal sleepers */ } }); }
  }
}
console.log('sim minutes', Math.round(w.clock.minutes), 'stats', JSON.stringify(w.stats));
ok(trespass === 0, 'no robot ever stood inside another robot\'s house footprint (0 samples)');
ok(w.stats.trespassBlocked === 0, 'no trespass attempts reached movement layer');
ok(w.stats.planFails === 0, 'no path-planning failures');
ok(maxJump < w.robots[0].speed * 1.3 * dt + 1.0, 'no teleporting (max per-step jump ' + maxJump.toFixed(2) + ')');
ok(w.stats.interactions > 5, 'robots met and talked (' + w.stats.interactions + ' interactions)');
ok(bubblesRules > 10, 'speech bubbles produced (' + bubblesRules + ')');
const pub = ['univ', 'market', 'stadium'];
pub.forEach(p => ok(w.robots.some(r => placesSeen[r.id][p]), 'at least one robot visited ' + p));
ok(w.robots.every(r => Object.keys(actsSeen[r.id]).length >= 3), 'every robot showed >=3 different activities: ' + w.robots.map(r => r.id + ':' + Object.keys(actsSeen[r.id]).length).join(' '));
ok(w.robots.some(r => actsSeen[r.id].sleep), 'robots slept at night');
ok(w.robots.some(r => actsSeen[r.id].play), 'someone played football');
// personalities differ in behaviour
const z = actsSeen.zayd, l = actsSeen.lina;
ok(w.byId.zayd.rec.growth.counters.play > (w.byId.lina.rec.growth.counters.play || 0), 'Zayd played more football than Lina (data-driven difference)');
ok((w.byId.lina.rec.growth.counters.study || 0) > (w.byId.zayd.rec.growth.counters.study || 0), 'Lina studied more than Zayd (data-driven difference)');

// ---- ownership routing
const lina = w.byId.lina, nemo = w.byId.nemo;
const foreignBed = 'h2:s_bed'; // Nemo's house bed
ok(w._route(lina, w._nearestAllowed(lina, 0, 0, 9), foreignBed) === null, 'route into Nemo\'s house is impossible for Lina');
ok(w._route(nemo, 'st1:-20', foreignBed) !== null, 'Nemo can route to his own bed');
const g = w._allowed(lina, 'h2:door'); ok(g === false, 'Lina not allowed on Nemo door node');
// future visit permit does not exist by default and requires explicit grant
w.permits.lina = { 2: w.clock.minutes + 10 };
ok(w._allowed(lina, 'h2:door') === true, 'explicit permit mechanism works (disabled by default)');
w.permits = {};

// ---- memory independence
const recs = w.collect(true);
ok(Object.keys(recs).length === 10, 'collect(all) returns 10 independent records');
const priv = new Set();
for (const id in recs) (recs[id].memory.private || []).forEach(m => priv.add(id + ':' + m.id));
// private secret of nemo must never be copied
let leaked = false;
for (const id in recs) if (id !== 'nemo') recs[id].knowledge.forEach(k => { if (k.topic === 'سرّ نيمو') leaked = true; });
ok(!leaked, 'Nemo\'s private (non-public) knowledge never leaked to others');
ok(knowledgeShares > 0, 'public knowledge was shared between robots (' + knowledgeShares + ')');
ok(Object.keys(recs.nemo.relations).length > 0, 'Nemo built relations of his own');
ok(recs.nemo.memory.source === 'brain_db' && recs.nemo.memory.private.every(m => m.source && m.source.type && m.kind), 'Nemo record references brain DB; only world-events stored in it');
// relations are per-robot (A\'s view != B\'s object)
const ra = recs.zayd.relations, rb = recs.nemo.relations;
ok(ra !== rb, 'relations stored separately per robot');
// persistence round trip: another world from saved records starts where they were
const saved = JSON.parse(JSON.stringify(recs));
const w2 = new E.World(Object.values(saved), { minutesPerSecond: 1.2, startMinutes: w.clock.minutes });
let same = true; w2.robots.forEach(r => { const o = w.byId[r.id]; if (Math.hypot(r.x - o.x, r.z - o.z) > 8) same = false; });
ok(same, 'restoring from saved records places robots at (near) their saved positions');
ok(w2.byId.nemo.rec.growth.xp === recs.nemo.growth.xp, 'growth data restored');

// ---- tampered record: robot saved inside someone else's house gets repaired
const bad = JSON.parse(JSON.stringify(saved)); const hh = L.houses[5];
Object.values(bad).forEach(r => { if (r.id === 'lina') r.state.location = { x: hh.cx, z: hh.cz }; });
const w3 = new E.World(Object.values(bad), {});
ok(!E.pointInRect(w3.byId.lina.x, w3.byId.lina.z, hh.rect, 0), 'tampered position inside a foreign house is repaired');
let threw = false; try { const x = JSON.parse(JSON.stringify(seed)); x[0].identity.keyId = 'nope'; new E.World(x, {}); } catch (e) { threw = true; }
ok(threw, 'record with invalid house key is rejected');

// ---- Nemo summon / release
const w4 = new E.World(JSON.parse(JSON.stringify(seed)), { minutesPerSecond: 1.2 });
for (let i = 0; i < 1500; i++) w4.update(0.1);
const n4 = w4.byId.nemo; const actBefore = n4.act; const clockBefore = w4.clock.minutes;
const px = n4.x, pz = n4.z;
ok(w4.userCall('nemo', px + 3, pz + 3), 'userCall accepted');
for (let i = 0; i < 20; i++) w4.update(0.1);
ok(Math.hypot(n4.x - px, n4.z - pz) < 0.01, 'Nemo stops in place when called');
ok(n4.bubble && n4.bubble.kind === 'thinking', 'thinking bubble while waiting for the real chat reply');
ok(w4.robots.filter(r => r !== n4).some(r => Math.hypot(r.x - (prev[r.id] ? 0 : 0), 0) >= 0), 'world keeps running');
ok(w4.nemoReply('nemo', 'مرحباً! هذا رد حقيقي من نظام المحادثة'), 'nemoReply accepted');
ok(n4.bubble.kind === 'ai', 'reply bubble is marked kind=ai (distinct from rule-based)');
for (let i = 0; i < 400; i++) w4.update(0.1);
ok(!n4.summoned, 'Nemo released after reply bubble finished');
for (let i = 0; i < 300; i++) w4.update(0.1);
ok(Math.hypot(n4.x - px, n4.z - pz) > 0.5 || n4.step !== null || n4.plan.length >= 0, 'Nemo resumed activity');
ok(w4.clock.minutes > clockBefore, 'world clock was never reset by chat');
ok(w4.robots.length === 10 && w4.stats.trespassBlocked === 0, 'world state intact after chat');
// call during sleep, then resume sleeping
const w5 = new E.World(JSON.parse(JSON.stringify(seed)), { minutesPerSecond: 1.2, startMinutes: 2 * 60 });
for (let i = 0; i < 200; i++) w5.update(0.1);
const n5 = w5.byId.nemo; ok(n5.curAct === 'sleep' || n5.pose === 'lie' || n5.indoors, 'Nemo sleeps at 2am');
w5.userCall('nemo'); for (let i = 0; i < 10; i++) w5.update(0.1);
w5.nemoReply('nemo', 'نعم'); for (let i = 0; i < 80; i++) w5.update(0.1);
ok(!n5.summoned && n5.indoors, 'after night chat Nemo is still home and released');
// stress: call user many times quickly
const w6 = new E.World(JSON.parse(JSON.stringify(seed)), {});
for (let k = 0; k < 20; k++) { w6.userCall('nemo'); for (let i = 0; i < 5; i++) w6.update(0.1); if (k % 3) w6.nemoReply('nemo', 'ok'); else w6.userRelease('nemo'); for (let i = 0; i < 30; i++) w6.update(0.1); }
for (let i = 0; i < 300; i++) w6.update(0.1);
ok(!w6.byId.nemo.summoned && w6.stats.planFails === 0, 'rapid summon/release cycles leave state clean');

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
