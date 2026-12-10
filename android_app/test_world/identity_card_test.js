/* eslint-disable */
// اختبار بطاقة الهوية الاحترافية لكل الوكلاء العشرة: وجود الحقول وترتيبها، RTL، تنسيق التواريخ، التوقيع، التنويه، وعدم فقدان أي هوية.
// تشغيل: node android_app/test_world/identity_card_test.js
'use strict';
const fs = require('fs'), path = require('path');
const E = require('../assets/world/world_engine.js');
const Soc = require('../assets/world/world_society.js');
const C = require('../assets/world/world_curriculum.js');
const seed = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'assets', 'world', 'robots_seed.json'), 'utf8'));
let pass = 0, fail = 0;
const ok = (c, m) => { if (c) { pass++; console.log('  ok  - ' + m); } else { fail++; console.log('  FAIL- ' + m); } };

function mkEl(tag) { const el = { tag, children: [], style: {}, attrs: {}, listeners: {}, _text: '', value: '', classList: { add() {}, remove() {} },
  appendChild(c) { this.children.push(c); return c; }, setAttribute(k, v) { this.attrs[k] = v; }, addEventListener(t, f) { (this.listeners[t] = this.listeners[t] || []).push(f); }, removeChild(c) { this.children = this.children.filter(x => x !== c); }, get firstChild() { return this.children[0] || null; },
  set textContent(v) { this._text = String(v); this.children = []; }, get textContent() { return this._text + this.children.map(c => c.textContent).join(' '); }, set innerHTML(v) { this._text = ''; this.children = []; }, get innerHTML() { return ''; }, set className(v) { this.attrs.class = v; }, get className() { return this.attrs.class || ''; } };
  return el; }
const hud = mkEl('div'), doc = { head: mkEl('head'), createElement: mkEl, createElementNS: (n, t) => mkEl(t), getElementById: id => id === 'hud' ? hud : mkEl('div'), createTextNode: t => ({ textContent: t }) };
global.document = doc; global.self = global; global.WorldSociety = Soc; global.WorldCurriculum = C; global.WorldEconomy = E.economy; global.WorldLab = E.lab;
require('../assets/world/world_agents_ui.js');
const UI = global.WorldAgentsUI;
const w = new E.World(JSON.parse(JSON.stringify(seed)), { minutesPerSecond: 1.2, startMinutes: 8 * 60 });
const all = el => [el].concat(...el.children.map(all));
const SPEC = { zayd: ['زيد', 'سالم', 21, 'الرياضة'], lina: ['لينا', 'يماني', 20, 'بنوك العملات الرقمية'], nemo: ['أحمد', 'الإدريسي', 22, 'الذكاء الاصطناعي'], rakan: ['راكان', 'مهداوي', 20, 'التجارة'], maya: ['مايا', 'مقداد', 21, 'الإعلام والاتصال'],
  tariq: ['طارق', 'ناظري', 20, 'برمجة التطبيقات'], noor: ['نور', 'دوسري', 20, 'تأليف الكتب'], hadi: ['هادي', 'جميلي', 20, 'الأمن السيبراني والهكر الأخلاقي'], salma: ['سلمى', 'طلال', 21, 'الرسم التشكيلي'], omar: ['عمر', 'شادلي', 20, 'ريادة الأعمال'] };

console.log('# نموذج البطاقة (cardModel)');
ok(UI.dateEn('2026-11-20') === '20 November 2026' && UI.dateEn('2026-01-05') === '5 January 2026' && UI.dateEn('') === '—' && UI.dateEn('2026-13-01') === '—', 'تنسيق تاريخ الإصدار: «20 November 2026» (بلا صفر بادئ، وقيمة غير صالحة → —)');
ok(seed.length === 10 && Object.keys(SPEC).every(id => seed.some(r => r.id === id)) && seed.some(r => r.id === 'nemo') && !seed.some(r => r.id === 'ahmed'), 'المعرّفات الأصلية محفوظة وnemo لم يتغير ولا وكيل مكرر');
const seen = new Set();
seed.forEach(r => {
  const rec = w.byId[r.id].rec, M = UI.cardModel(rec), S = SPEC[r.id];
  ok(Object.keys(M).join() === 'header,issued,body,signature,disclaimer', r.id + ': ترتيب أقسام البطاقة (رقم ← إصدار ← جسم ← توقيع ← تنويه)');
  ok(M.header.label === 'رقم بطاقة التعريف' && /^IDR-W26-\d{6}$/.test(M.header.number) && !seen.has(M.header.number), r.id + ': تسمية «رقم بطاقة التعريف» ثم رقم فريد'); seen.add(M.header.number);
  ok(M.issued.label === 'تاريخ الإصدار' && M.issued.value === '20 November 2026', r.id + ': تاريخ الإصدار 20 November 2026');
  ok(M.body.name === S[0] && M.body.surname === S[1] && M.body.age === S[2] + ' سنة' && M.body.specialty === S[3] && /^\d{2} \/ \d{2} \/ \d{4}$/.test(M.body.birth) && M.body.photo === true, r.id + ': الاسم واللقب والعمر والتخصص وتاريخ الميلاد يوم/شهر/سنة والصورة');
  ok(M.signature.label === 'التوقيع' && M.signature.text === S[0] + ' ' + S[1] && /ليس توقيعاً قانونياً/.test(M.signature.note), r.id + ': خانة التوقيع بالاسم دون ادعاء قانوني');
  ok(/ليست وثيقة حقيقية/.test(M.disclaimer) && /العالم الافتراضي فقط/.test(M.disclaimer) && /خيالي|افتراضي/.test(M.body.birthNote), r.id + ': تنويه أنها افتراضية وتاريخ الميلاد مولَّد لا حقيقي');
});
ok(seen.size === 10, 'عشر بطاقات بأرقام فريدة');
ok(UI.cardModel({ identity: { nameAr: 'س' } }).body.birth === '—' && UI.cardModel({ identity: {} }).header.number === '—', 'سجل ناقص الحقول لا ينهار ويعرض —');

console.log('# عرض البطاقة (DOM)');
const ui = UI.create({ document: doc, bridge: () => {}, getWorld: () => w });
ui.open();
seed.forEach(r => {
  ui.showAgent(r.id, 'id');
  const card = all(hud).find(e => e.attrs && e.attrs['data-card'] === 'identity'), S = SPEC[r.id];
  ok(!!card && card.attrs.dir === 'rtl', r.id + ': البطاقة موجودة واتجاهها rtl');
  const cls = n => all(card).find(e => (e.attrs.class || '').split(' ').indexOf(n) >= 0), T = n => (cls(n) ? cls(n).textContent : '');
  const order = ['cn', 'cb', 'sg'].map(n => all(card).indexOf(cls(n)));
  ok(order.every(i => i > 0) && order[0] < order[1] && order[1] < order[2], r.id + ': ترتيب الأقسام في الشاشة: الرأس ← الجسم ← التوقيع');
  const head = cls('cn').textContent; ok(head.indexOf('رقم بطاقة التعريف') < head.indexOf('IDR-W26-') && head.indexOf('IDR-W26-') < head.indexOf('تاريخ الإصدار: 20 November 2026'), r.id + ': الرقم أعلى البطاقة والإصدار تحته مباشرة');
  const body = cls('cb').textContent; ok([S[0], S[1], S[2] + ' سنة', S[3]].every(x => body.indexOf(x) >= 0) && /\d{2} \/ \d{2} \/ \d{4}/.test(body) && cls('ph') && cls('inf'), r.id + ': الصورة بجانب الاسم واللقب والميلاد والعمر والتخصص');
  ok(T('sg').indexOf('التوقيع') >= 0 && T('sg').indexOf(S[0] + ' ' + S[1]) >= 0, r.id + ': خانة «التوقيع» وتوقيع باسم الوكيل');
  ok(/ليست وثيقة حقيقية/.test(card.textContent), r.id + ': عبارة افتراضية/ليست وثيقة محفوظة');
});

console.log('# CSS (RTL ومتجاوب)');
const css = all(doc.head).map(e => e.textContent).join('\n') + fs.readFileSync(path.join(__dirname, '..', 'assets', 'world', 'world_agents_ui.js'), 'utf8');
ok(/#agp \.idc\{direction:rtl/.test(css) && /\.idc \.cb\{display:flex;flex-wrap:wrap/.test(css) && /\.idc \.inf\{flex:1 1 150px;min-width:0\}/.test(css), 'RTL + التفاف مرن + min-width:0 (لا قص على الشاشات الضيقة)');
ok(/\.idc \.ph\{flex:0 0 auto;width:92px;height:92px/.test(css) && /overflow-wrap:anywhere/.test(css), 'صورة بحجم ثابت لا تنضغط، والنص الطويل يلتف');
console.log('\n' + pass + ' passed, ' + fail + ' failed'); process.exit(fail ? 1 : 0);
