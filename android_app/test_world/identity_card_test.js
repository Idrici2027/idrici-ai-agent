/* eslint-disable */
// اختبار بطاقة التعريف الخضراء: الصورة والهوية والطول والتوقيع، دون تاريخ ميلاد أو تنويهات.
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
  set textContent(v) { this._text = String(v); this.children = []; }, get textContent() { return this._text + this.children.map(c => c.textContent).join(' '); }, set innerHTML(v) { this._html = String(v); this._text = ''; this.children = []; }, get innerHTML() { return this._html || ''; },
  querySelector(sel) { const parts = sel.trim().split(/\\s+/); let cur = [this]; for (const part of parts) { const c = part.replace(/^\\./,''); cur = cur.flatMap(x => x.children || []).filter(x => (x.attrs.class || '').split(' ').includes(c)); } return cur[0] || null; }, set className(v) { this.attrs.class = v; }, get className() { return this.attrs.class || ''; } };
  return el; }
const hud = mkEl('div'), doc = { head: mkEl('head'), createElement: mkEl, createElementNS: (n, t) => mkEl(t), getElementById: id => id === 'hud' ? hud : mkEl('div'), createTextNode: t => ({ textContent: t }) };
global.document = doc; global.self = global; global.WorldSociety = Soc; global.WorldCurriculum = C; global.WorldEconomy = E.economy; global.WorldLab = E.lab;
require('../assets/world/world_agents_ui.js');
const UI = global.WorldAgentsUI;
const w = new E.World(JSON.parse(JSON.stringify(seed)), { minutesPerSecond: 1.2, startMinutes: 8 * 60 });
const all = el => [el].concat(...el.children.map(all));
const SPEC = { zayd: ['زيد', 'سالم', 21, 'الرياضة'], lina: ['لينا', 'يماني', 20, 'بنوك العملات الرقمية'], nemo: ['أحمد', 'الإدريسي', 22, 'الذكاء الاصطناعي'], rakan: ['راكان', 'مهداوي', 20, 'التجارة'], maya: ['مايا', 'مقداد', 21, 'الإعلام والاتصال'],
  tariq: ['طارق', 'ناظري', 20, 'برمجة التطبيقات'], noor: ['نور', 'دوسري', 20, 'تأليف الكتب'], hadi: ['هادي', 'جميلي', 20, 'الأمن السيبراني الأخلاقي'], salma: ['سلمى', 'طلال', 21, 'الرسم التشكيلي'], omar: ['عمر', 'شادلي', 20, 'ريادة الأعمال'] };

console.log('# نموذج البطاقة (cardModel)');
ok(typeof UI.cardModel === 'function', 'نموذج بطاقة التعريف متاح');
ok(seed.length === 10 && Object.keys(SPEC).every(id => seed.some(r => r.id === id)) && seed.some(r => r.id === 'nemo') && !seed.some(r => r.id === 'ahmed'), 'المعرّفات الأصلية محفوظة وnemo لم يتغير ولا وكيل مكرر');
const seen = new Set();
seed.forEach(r => {
  const rec = w.byId[r.id].rec, M = UI.cardModel(rec), S = SPEC[r.id];
  ok(Object.keys(M).join() === 'header,body,signature', r.id + ': أقسام البطاقة (رقم ← جسم ← توقيع)');
  ok(M.header.label === 'بطاقة التعريف' && /^IDR-W26-\d{6}$/.test(M.header.number) && !seen.has(M.header.number), r.id + ': عنوان البطاقة ورقم فريد'); seen.add(M.header.number);
  ok(M.body.name === S[0] && M.body.surname === S[1] && M.body.age === S[2] + ' سنة' && !('specialty' in M.body) && M.body.height === '1.70 م' && !('birth' in M.body) && !('birthNote' in M.body), r.id + ': الاسم واللقب والعمر والطول 1.70 م والتخصص دون تاريخ ميلاد');
  ok(M.signature.label === 'التوقيع' && M.signature.text === S[0] + ' ' + S[1] && !M.signature.note, r.id + ': الاسم الكامل في خانة التوقيع دون ملاحظات شكلية');
  ok(!('disclaimer' in M) && !('issued' in M), r.id + ': إزالة التنويهات وتاريخ الإصدار غير المطلوب');
});
ok(seen.size === 10, 'عشر بطاقات بأرقام فريدة');
ok(UI.cardModel({ identity: { nameAr: 'س' } }).body.name === 'س' && UI.cardModel({ identity: {} }).header.number === '—', 'سجل ناقص الحقول لا ينهار ويعرض —');

console.log('# عرض البطاقة (DOM)');
const ui = UI.create({ document: doc, bridge: () => {}, getWorld: () => w });
ui.open();
seed.forEach(r => {
  ui.showAgent(r.id, 'id');
  const card = all(hud).find(e => e.attrs && e.attrs['data-card'] === 'identity'), S = SPEC[r.id];
  ok(!!card && card.attrs.dir === 'rtl', r.id + ': البطاقة موجودة واتجاهها rtl');
  const cls = n => all(card).find(e => (e.attrs.class || '').split(' ').indexOf(n) >= 0), T = n => (cls(n) ? cls(n).textContent : '');
  const order = ['cn', 'cb', 'sg', 'bc'].map(n => all(card).indexOf(cls(n)));
  ok(order.every(i => i > 0) && order[0] < order[1] && order[1] < order[2], r.id + ': ترتيب الأقسام في الشاشة: الرأس ← الجسم ← التوقيع');
  const head = cls('cn').textContent; ok(head.indexOf('بطاقة التعريف') < head.indexOf('IDR-W26-') && !head.includes('تاريخ الإصدار'), r.id + ': عنوان البطاقة ورقمها دون تاريخ إصدار');
  const body = cls('cb').textContent; ok([S[0], S[1], S[2] + ' سنة', '1.70 م'].every(x => body.indexOf(x) >= 0) && cls('ph') && cls('inf') && cls('ph').children[0].tag === 'img', r.id + ': الصورة والاسم واللقب والعمر والطول دون التخصص');
  ok(T('sg').indexOf('التوقيع') >= 0 && !!cls('bx') && /<svg/.test(cls('bx').innerHTML) && /<path/.test(cls('bx').innerHTML) && !T('sg').includes(S[0] + ' ' + S[1]), r.id + ': إمضاء مرسوم بخطوط SVG وليس كتابة الاسم'); 
  ok(!!cls('bc') && /<svg/.test(cls('bc').innerHTML) && !!cls('bcno'), r.id + ': رمز شريطي خاص ورقم البطاقة أسفله');
  ok(/^data:image\/jpeg;base64,/.test(cls('ph').children[0].src), r.id + ': صورة مضمنة لا تعتمد على مسار نسبي مفقود');
  ok(!/ليست وثيقة|توقيع بصري|تاريخ ميلاد خيالي/.test(card.textContent), r.id + ': لا تظهر التنويهات الشكلية');
});

console.log('# CSS (RTL ومتجاوب)');
const css = all(doc.head).map(e => e.textContent).join('\n') + fs.readFileSync(path.join(__dirname, '..', 'assets', 'world', 'world_agents_ui.js'), 'utf8');
ok(/#agp \.idc\{direction:rtl/.test(css) && /\.idc \.cb\{display:grid;grid-template-columns/.test(css) && /aspect-ratio:1\.62\/1/.test(css), 'بطاقة أفقية مستطيلة بنسبة تقارب 1.62:1');
ok(/\.idc \.ph\{grid-column:1;grid-row:1;width:100%/.test(css) && /object-fit:cover/.test(css) && /overflow-wrap:anywhere/.test(css), 'صورة مثبتة داخل البطاقة الأفقية والنص الطويل يلتف');
console.log('\n' + pass + ' passed, ' + fail + ' failed'); process.exit(fail ? 1 : 0);
