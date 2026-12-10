/* eslint-disable */
// دروس السنوات 2–4: اكتمال كل المواد للتخصصات العشرة، جودة البنية، وعدم التكرار، ومسار الامتحان والترقّي. تشغيل: node android_app/test_world/curriculum_adv_test.js
'use strict';
const C = require('../assets/world/world_curriculum.js'), S = require('../assets/world/world_society.js');
let pass = 0, fail = 0; const ok = (c, m) => { if (c) { pass++; } else { fail++; console.log('  FAIL- ' + m); } };
const MAJ = Object.keys(C.PROFILES).map(k => C.PROFILES[k].major);
let n = 0; const texts = new Set(), titles = new Set();
MAJ.forEach(m => [2, 3, 4].forEach(y => (C.MAJORS[m].later[y - 2] || []).forEach((name, i) => {
  const a = C.advSubject(m, y, i); ok(!!a && a.name === name, `${m} س${y} م${i}: مادة معدّة بنفس اسم المنهج (${name})`); if (!a) return;
  ok(a.lessons.length >= 2, `${m}.${y}.${i}: درسان على الأقل`);
  a.lessons.forEach(l => { n++; ok(l.title && l.text.length > 40 && l.terms.length >= 3 && l.terms.every(t => t[0] && t[1] && t[1] !== t[0]), `${m}.${y}.${i} «${l.title}»: عنوان ونص ومصطلحات كاملة`);
    ok(!texts.has(l.text), `${m}.${y}.${i}: نص غير مكرر`); texts.add(l.text); ok(!/lorem|TODO|TBD|سيأتي|لاحقاً/.test(l.text), `${m}.${y}.${i}: لا نص حشو`); });
})));
ok(MAJ.length === 10 && n >= 200, 'عدد الدروس المعدة = ' + n);
// السلسلة الكاملة: كل وكيل يمر بالسنوات الأربع بلا «waiting»
const fs = require('fs'), seed = JSON.parse(fs.readFileSync(__dirname + '/../assets/world/robots_seed.json', 'utf8'));
seed.forEach(r => { const rec = JSON.parse(JSON.stringify(r)); const society = { lessons: {} }; S.Uni.ensure(rec);
  for (let y = 1; y <= 4; y++) for (let s = 1; s <= 2; s++) { const subs = S.Uni.subjectsOf(rec, society, y, s); ok(subs.length === 2 && subs.every(x => !x.waiting && x.lessons.length >= 2), `${r.id} س${y} ف${s}: مواد كاملة بلا انتظار`);
    subs.forEach(x => x.lessons.forEach(l => ok(!titles.has(x.id + l.id) && /^\w+\.\w+/.test(l.id) || y === 1, 'معرّف درس صالح'))); } });
console.log(pass + ' passed, ' + fail + ' failed'); process.exit(fail ? 1 : 0);
