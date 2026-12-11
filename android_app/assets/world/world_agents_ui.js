/* eslint-disable */
/**
 * world_agents_ui.js — لوحة الوكلاء (HTML داخل صفحة العالم نفسها، فلا تُعاد تحميلها).
 * كل ما يُعرض يُقرأ مباشرة من سجلات الوكلاء ومن society (لا بيانات تجميلية).
 * الإدارة (تعطيل/تفعيل/حذف) تمرّ عبر Mind.manage على سجل الوكيل نفسه.
 */
(function (root, factory) { root.WorldAgentsUI = factory(root.WorldSociety, root.WorldCurriculum, root.WorldEconomy, root.WorldLab); })(typeof self !== 'undefined' ? self : this, function (Soc, C, Econ, Lab) {
  'use strict';
  var Mind = Soc.Mind, Uni = Soc.Uni, util = Soc.util;
  var CSS = '#agp{position:absolute;inset:0;background:rgba(10,16,26,.97);color:#e9f1fb;display:none;flex-direction:column;pointer-events:auto;z-index:20;font-size:13.5px;direction:rtl}' +
    '#agp *{box-sizing:border-box}#agp .hd{display:flex;align-items:center;gap:8px;padding:10px 10px 8px;border-bottom:1px solid #fff2;flex:0 0 auto}' +
    '#agp .hd h2{margin:0;font-size:15px;flex:1}#agp .bd{flex:1;overflow:auto;padding:10px;-webkit-overflow-scrolling:touch}' +
    '#agp .idc{direction:rtl;text-align:right;background-color:#e8f3ec;background-image:repeating-linear-gradient(135deg,rgba(26,111,75,.045) 0 2px,transparent 2px 10px),radial-gradient(circle at 80% 30%,rgba(255,255,255,.9),transparent 42%);color:#173f30;border:2px solid #2f8060;border-radius:10px;padding:14px;margin:0 0 8px;position:relative;overflow:hidden;box-sizing:border-box;max-width:100%;box-shadow:inset 0 0 0 4px rgba(47,128,96,.12)}' +
    '#agp .idc .cn{text-align:center;border-bottom:2px solid rgba(35,111,78,.35);padding:2px 0 10px;position:relative}#agp .idc .cn .lb{font-size:18px;font-weight:900;letter-spacing:.3px;color:#17613f}#agp .idc .no{font-family:monospace;font-size:18px;font-weight:900;letter-spacing:1.5px;direction:ltr;unicode-bidi:isolate;margin-top:5px;overflow-wrap:anywhere;color:#173f30}#agp .idc .iss{display:none}' +
    '#agp .idc .cb{display:flex;flex-wrap:wrap;gap:12px;align-items:flex-start;margin-top:12px}#agp .idc .ph{flex:0 0 auto;width:118px;height:142px;border-radius:4px;background:#d4e5da;border:2px solid #2f8060;display:flex;align-items:center;justify-content:center;overflow:hidden}#agp .idc .ph img{width:100%;height:100%;object-fit:cover;display:block}' +
    '#agp .idc .inf{flex:1 1 170px;min-width:0}#agp .idc .inf .nm{font-size:18px;font-weight:800;overflow-wrap:anywhere}#agp .idc .inf .kv{border-bottom:1px solid rgba(30,100,70,.17);padding:7px 0}#agp .idc .inf .kv span:first-child{color:#39775c;opacity:1;min-width:88px;font-weight:700}#agp .idc .inf .kv span:last-child{overflow-wrap:anywhere;color:#173f30;font-weight:700}' +
    '#agp .idc .sg{margin-top:12px;border-top:1px solid rgba(30,100,70,.3);padding-top:8px}#agp .idc .sg .lb{font-size:12px;color:#39775c;font-weight:700}#agp .idc .sg .bx{height:62px;margin-top:4px;border:0;border-bottom:1px solid rgba(30,100,70,.35);border-radius:0;background:transparent;display:flex;align-items:center;justify-content:center;padding:0 10px;overflow:hidden;white-space:nowrap;text-overflow:ellipsis;font:italic 800 30px/1.2 "Segoe Script","Brush Script MT",cursive,serif;color:#123f2b;transform:rotate(-3deg);text-shadow:1px 1px 0 rgba(18,63,43,.12)}' +
    '#agp .idc .sg small,#agp .idc .fk{display:none}' +
    '#agp .st{display:inline-block;border-radius:9px;padding:1px 8px;font-size:11px;background:#26344a;margin-inline-start:4px}#agp .st.ok{background:#1d5c43}#agp .st.warn{background:#6b5a1b}#agp .st.bad{background:#7d2b2b}' +
    '#agp button{font-family:inherit}#agp .b{border:0;border-radius:12px;padding:8px 12px;font-weight:700;font-size:12.5px;color:#e9f1fb;background:#26344a}' +
    '#agp .b.on{background:#2fb8a6;color:#04201c}#agp .b.red{background:#7d2b2b}#agp .row{position:static;inset:auto;display:flex;gap:6px;flex-wrap:wrap;margin:6px 0;pointer-events:auto}' +
    '#agp .ag{display:flex;align-items:center;gap:10px;width:100%;background:#17233a;border:1px solid #fff1;border-radius:14px;padding:8px 10px;margin:0 0 7px;color:inherit;text-align:right}' +
    '#agp .ag b{display:block;font-size:14px}#agp .ag small{opacity:.7;font-size:11.5px}#agp .card{background:#17233a;border-radius:14px;padding:10px 12px;margin:0 0 8px;border:1px solid #fff1}' +
    '#agp .kv{display:flex;gap:8px;padding:4px 0;border-bottom:1px dashed #fff1}#agp .kv span:first-child{opacity:.65;min-width:84px}#agp .kv span:last-child{flex:1}' +
    '#agp .chip{border:0;border-radius:999px;padding:5px 10px;font-size:11.5px;background:#26344a;color:#cfe1f5}#agp .chip.on{background:#2fb8a6;color:#04201c;font-weight:700}' +
    '#agp input[type=text]{width:100%;border:1px solid #fff3;border-radius:12px;padding:9px 11px;background:#0f1a2b;color:#fff;font-family:inherit;font-size:13px}' +
    '#agp .it{background:#17233a;border-radius:12px;padding:8px 10px;margin:0 0 6px;border:1px solid #fff1;width:100%;text-align:right;color:inherit;display:block}' +
    '#agp .it small{display:block;opacity:.6;font-size:11px;margin-top:3px}#agp .it.dis{opacity:.45}' +
    '#agp .bar{height:7px;border-radius:5px;background:#26344a;overflow:hidden;margin-top:4px}#agp .bar i{display:block;height:100%;background:#2fb8a6}' +
    '#agp .msg{max-width:88%;padding:7px 10px;border-radius:13px;margin:4px 0;line-height:1.45;white-space:pre-wrap}#agp .msg.me{background:#2fb8a6;color:#04201c;margin-inline-start:auto}#agp .msg.ag{background:#26344a}' +
    '#agp .tag{display:inline-block;padding:1px 7px;border-radius:8px;font-size:10.5px;background:#26344a;margin-inline-end:4px}#agp .tag.w{background:#5b4a1d;color:#ffe08a}#agp .tag.g{background:#1d4a3c;color:#9ff0cf}' +
    '#agp .sc{font-size:22px;font-weight:800;text-align:center}#agp .dot{display:inline-block;width:10px;height:10px;border-radius:50%;margin-inline-end:5px;vertical-align:middle}' +
    '#agm{position:absolute;inset:0;background:rgba(0,0,0,.6);display:none;align-items:center;justify-content:center;z-index:30;pointer-events:auto;padding:14px}#agm .box{background:#17233a;color:#e9f1fb;border-radius:16px;padding:14px;max-height:86%;overflow:auto;width:100%;max-width:420px;direction:rtl;font-size:13px}';

  function h(tag, attrs, kids) {
    var e = document.createElement(tag);
    if (attrs) for (var k in attrs) { if (k === 'text') e.textContent = attrs[k]; else if (k === 'class') e.className = attrs[k]; else if (k === 'on') { for (var ev in attrs.on) e.addEventListener(ev, attrs.on[ev]); } else if (k === 'style') e.style.cssText = attrs[k]; else e.setAttribute(k, attrs[k]); }
    (kids || []).forEach(function (c) { if (c == null) return; e.appendChild(typeof c === 'string' ? document.createTextNode(c) : c); });
    return e;
  }
  function svgAvatar(rec, size) {
    var c = rec.identity.color || '#2fb8a6', L = (rec.profile && rec.profile.look) || {}, hc = L.hairColor || '#333', S = size || 44;
    var hair = { short: '<rect x="15" y="9" width="34" height="9" rx="3" fill="' + hc + '"/>', long: '<rect x="13" y="9" width="38" height="10" rx="4" fill="' + hc + '"/><rect x="11" y="14" width="6" height="26" rx="3" fill="' + hc + '"/><rect x="47" y="14" width="6" height="26" rx="3" fill="' + hc + '"/>', bun: '<rect x="15" y="9" width="34" height="8" rx="3" fill="' + hc + '"/><circle cx="32" cy="6" r="6" fill="' + hc + '"/>', tuft: '<rect x="27" y="4" width="10" height="9" rx="3" fill="' + hc + '"/>', ponytail: '<rect x="15" y="9" width="34" height="8" rx="3" fill="' + hc + '"/><rect x="48" y="12" width="7" height="22" rx="3" fill="' + hc + '"/>', bob: '<rect x="12" y="9" width="40" height="12" rx="5" fill="' + hc + '"/><rect x="11" y="14" width="7" height="16" rx="3" fill="' + hc + '"/><rect x="46" y="14" width="7" height="16" rx="3" fill="' + hc + '"/>', messy: '<rect x="15" y="8" width="34" height="8" rx="3" fill="' + hc + '"/><rect x="14" y="3" width="8" height="8" fill="' + hc + '"/><rect x="28" y="2" width="8" height="9" fill="' + hc + '"/><rect x="42" y="4" width="8" height="7" fill="' + hc + '"/>' }[L.hair] || '';
    var acc = { glasses: '<rect x="19" y="26" width="11" height="8" rx="2" fill="none" stroke="#111" stroke-width="2"/><rect x="34" y="26" width="11" height="8" rx="2" fill="none" stroke="#111" stroke-width="2"/>', cap: '<rect x="14" y="6" width="36" height="9" rx="4" fill="#d9382e"/><rect x="38" y="13" width="16" height="4" rx="2" fill="#a82a22"/>', headband: '<rect x="14" y="15" width="36" height="5" fill="#d9382e"/>', beret: '<ellipse cx="30" cy="9" rx="17" ry="6" fill="#7a2f4e"/>', chef: '<rect x="18" y="-2" width="28" height="14" rx="6" fill="#fff"/><rect x="16" y="10" width="32" height="5" fill="#fff"/>', helmet: '<path d="M14 18 Q32 -4 50 18Z" fill="#f2c230"/>', goggles: '<rect x="15" y="14" width="34" height="6" rx="3" fill="#2f6f8f"/>', mic: '<rect x="48" y="40" width="4" height="12" rx="2" fill="#555"/><circle cx="50" cy="38" r="4" fill="#333"/>', headset: '<path d="M13 28 Q13 8 32 8 Q51 8 51 28" fill="none" stroke="#333" stroke-width="3"/><rect x="9" y="26" width="6" height="12" rx="2" fill="#333"/>', antenna: '<rect x="30" y="-2" width="4" height="9" fill="#222"/><circle cx="32" cy="-3" r="4" fill="' + c + '"/>' }[L.acc] || '';
    return '<svg xmlns="http://www.w3.org/2000/svg" width="' + S + '" height="' + S + '" viewBox="0 -8 64 72"><circle cx="32" cy="32" r="34" fill="' + c + '" opacity=".25"/><rect x="14" y="48" width="36" height="16" rx="5" fill="' + c + '"/><rect x="14" y="14" width="36" height="32" rx="8" fill="#f3f6fa"/><rect x="18" y="22" width="28" height="18" rx="5" fill="#16202e"/><rect x="23" y="27" width="6" height="6" rx="1" fill="#74ffee"/><rect x="35" y="27" width="6" height="6" rx="1" fill="#74ffee"/>' + hair + acc + '</svg>';
  }
  function av(rec, size) { var d = document.createElement('span'); d.innerHTML = svgAvatar(rec, size); d.style.cssText = 'display:inline-flex;flex:0 0 auto'; return d; }
  function cardPhoto(id) { var img = document.createElement('img'); img.src = 'id_photos/' + String(id || 'zayd') + '.jpg'; img.alt = 'صورة الوكيل'; img.loading = 'eager'; return img; }
  function dmy(iso) { if (!iso) return '—'; var p = String(iso).split('-'); return p.length === 3 ? p[2] + ' / ' + p[1] + ' / ' + p[0] : String(iso); }
  var MONTHS_EN = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
  /** «20 November 2026» (اسم الشهر بالإنجليزية بصيغة ثابتة لا تتأثر بلغة الجهاز). */
  function dateEn(iso) { var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(iso || '')); if (!m || +m[2] < 1 || +m[2] > 12) return '—'; return (+m[3]) + ' ' + MONTHS_EN[+m[2] - 1] + ' ' + m[1]; }
  /** بطاقة تعريف الوكيل بتصميم أخضر، دون بيانات ميلاد أو تنويهات شكلية. */
  function cardModel(rec) {
    var I = rec.identity || {}, P = rec.profile || {}, age = I.age || P.age;
    var first = I.firstNameAr || I.nameAr || '', last = I.lastNameAr || P.surname || '';
    var full = I.fullNameAr || (first + (last ? ' ' + last : ''));
    return {
      header: { label: 'بطاقة التعريف', number: I.cardNo || '—' },
      body: {
        name: first || '—', surname: last || '—', fullName: full || '—',
        age: age ? age + ' سنة' : '—',
        specialty: I.specialty || P.specialty || '—',
        height: '1.70 م'
      },
      signature: { label: 'التوقيع', text: full || '—' }
    };
  }
  function durLabel(sec) { sec = Math.round(sec || 0); if (sec % 60 !== 0) return sec + ' ثانية'; var n = sec / 60; return n === 1 ? 'دقيقة' : n === 2 ? 'دقيقتان' : n + ' دقائق'; }
  function dayTime(t) { return 'اليوم ' + (util.dayOf(t) + 1) + ' · ' + util.clockStr(t); }
  var CAT_AR = { memory: 'ذكرى', knowledge: 'معرفة', experience: 'تجربة', word: 'كلمة', skill: 'مهارة' };
  var KIND_AR = { visit: 'زيارة مكان', meet: 'لقاء شخص', chat: 'محادثة', discovery: 'اكتشاف', lesson: 'درس', exam: 'اختبار', match: 'مباراة', purchase: 'تجربة سوق', work: 'عمل', goal: 'هدف', milestone: 'إنجاز', interest: 'اهتمام جديد' };
  var SRC_AR = { world_event: 'حدث في العالم', lesson: 'درس جامعي', exam: 'اختبار', match: 'مباراة', market: 'السوق', conversation: 'محادثة مع وكيل', encounter: 'لقاء', identity: 'هوية الوكيل', university: 'الجامعة', goal: 'هدف', chat: 'محادثة مع صاحب العالم', self: 'ذاتي' };
  var TRUST_AR = { curated: 'مادة مُعدّة داخل التطبيق', imported: 'مستورد من الإنترنت — غير موثّق', verified: 'موثّق بموافقتك', experienced: 'من تجربتي', told: 'أخبرني به وكيل آخر', identity: 'هوية' };
  var PLACE_AR = { univ: 'الجامعة', market: 'السوق', stadium: 'الملعب', street: 'الشارع', house: 'المنزل' };
  var PROF_SKILL = Soc.SKILL_AR;

  function create(env) {
    var doc = env.document, getWorld = env.getWorld, bridge = env.bridge || function () {};
    var st = document.createElement('style'); st.textContent = CSS; doc.head.appendChild(st);
    var root = h('div', { id: 'agp' }), modal = h('div', { id: 'agm' });
    doc.getElementById('hud').appendChild(root); doc.getElementById('hud').appendChild(modal);
    var stack = [], open = false, live = null, timer = null;

    function W() { return getWorld(); }
    function clear(el) { while (el.firstChild) el.removeChild(el.firstChild); }
    function header(title, back) {
      return h('div', { class: 'hd' }, [
        back ? h('button', { class: 'b', text: '← رجوع', on: { click: back } }) : null,
        h('h2', { text: title }),
        h('button', { class: 'b red', text: '✕ إغلاق', on: { click: close } })]);
    }
    function screen(title, back, body, liveFn) { live = liveFn || null; clear(root); root.appendChild(header(title, back)); var bd = h('div', { class: 'bd' }); root.appendChild(bd); body(bd); return bd; }
    function showModal(kids) { clear(modal); var box = h('div', { class: 'box' }, kids); modal.appendChild(box); modal.style.display = 'flex'; modal.onclick = function (e) { if (e.target === modal) modal.style.display = 'none'; }; }
    function hideModal() { modal.style.display = 'none'; }
    function kv(k, v) { return h('div', { class: 'kv' }, [h('span', { text: k }), h('span', { text: v == null || v === '' ? '—' : String(v) })]); }
    function bar(p) { return h('div', { class: 'bar' }, [h('i', { style: 'width:' + Math.round(Math.max(0, Math.min(1, p)) * 100) + '%' })]); }
    function nameOf(id) { var w = W(), r = w && w.byId[id]; return r ? r.rec.identity.nameAr : id; }
    function fullOf(id) { var w = W(), r = w && w.byId[id]; return r ? (r.rec.identity.fullNameAr || r.rec.identity.nameAr) : id; }
    function money(v) { return (Math.round((v || 0) * 10) / 10) + ' و.ع'; }
    function dateAr(iso) { if (!iso) return '—'; var p = String(iso).split('-'); return p.length === 3 ? p[2] + ' / ' + p[1] + ' / ' + p[0] : iso; }
    function sizeAr(n) { return n > 1048576 ? (n / 1048576).toFixed(1) + ' MB' : Math.max(1, Math.round(n / 1024)) + ' KB'; }

    function openPanel() { open = true; root.style.display = 'flex'; showList(); bridge('ui:agents_open'); if (!timer) timer = setInterval(function () { if (open && live) live(); }, 1000); }
    function close() { open = false; root.style.display = 'none'; hideModal(); live = null; bridge('ui:agents_closed'); }

    /* ------------------------------------------------------- الشاشة الرئيسية */
    function showList() {
      screen('👥 سكان الحي', null, function (bd) {
        var w = W(); if (!w) { bd.appendChild(h('div', { class: 'card', text: 'العالم لم يُحمَّل بعد.' })); return; }
        var row = h('div', { class: 'row' }, [
          h('button', { class: 'b', text: '🎓 سجلات الجامعة', on: { click: showUniversity } }),
          h('button', { class: 'b', text: '⚽ سجلات الملعب', on: { click: showStadium } }),
          h('button', { class: 'b', text: '🛒 سجلات السوق', on: { click: showMarket } }),
          h('button', { class: 'b', text: '💰 الاقتصاد والرواتب', on: { click: showEconomy } }),
          h('button', { class: 'b', text: '🔬 مخبر الأبحاث', on: { click: showLab } }),
          h('button', { class: 'b', text: '📚 مكتبة الأعمال', on: { click: showLibrary } }),
          h('button', { class: 'b', text: '📒 السجل العام', on: { click: showCommunity } })]);
        bd.appendChild(row);
        var mb = h('div', { class: 'card' }); bd.appendChild(mb);
        function paintMatch() {
          clear(mb); var mv = w.matchView();
          if (mv && mv.teams) mb.appendChild(h('div', { text: '⚽ مباراة جارية #' + mv.no + ' — ' + mv.teams[0].name + ' ' + mv.teams[0].score + ' : ' + mv.teams[1].score + ' ' + mv.teams[1].name + ' (' + mv.clock + ')' }));
          else if (mv) mb.appendChild(h('div', { text: '⚽ الوكلاء يتجهون إلى الملعب (' + mv.ready + '/10)…' }));
          else mb.appendChild(h('div', { class: 'row' }, [h('span', { text: 'المباراة القادمة تُجدول يومياً ٣ عصراً.' }), h('button', { class: 'b', text: 'ابدأ مباراة الآن', on: { click: function () { var r = w.startMatch({ trigger: 'manual' }); if (!r.ok) showModal([h('div', { text: r.reason === 'closed' ? 'الملعب مغلق الآن (10 صباحاً – 10 مساءً).' : 'هناك مباراة قائمة.' }), h('button', { class: 'b', text: 'حسناً', on: { click: hideModal } })]); else paintMatch(); } } })]));
        }
        paintMatch();
        w.robots.forEach(function (r) {
          var rec = r.rec, P = rec.profile || {};
          bd.appendChild(h('button', { class: 'ag', on: { click: function () { showAgent(r.id, 'id'); } } }, [av(rec, 46), h('div', { style: 'flex:1' }, [h('b', { text: (rec.identity.fullNameAr || rec.identity.nameAr) + (P.surname ? ' ' + P.surname : '') }), h('small', { text: (P.profession || '') + ' · ' + (P.age || '') + ' سنة' })])]));
        });
      }, function () { /* تحديث بطاقة المباراة فقط */ });
    }

    /* ------------------------------------------------------------ صفحة وكيل */
    var TABS = [['id', 'بطاقة الهوية'], ['fin', 'المالية'], ['mind', 'المخ'], ['rec', 'السجلات'], ['chat', 'محادثة']];
    function showAgent(id, tab, opt) {
      var w = W(), r = w.byId[id], rec = r.rec, P = rec.profile || {};
      screen(rec.identity.fullNameAr || (rec.identity.nameAr + (P.surname ? ' ' + P.surname : '')), showList, function (bd) {
        bd.appendChild(h('div', { class: 'row' }, TABS.map(function (t) { return h('button', { class: 'chip' + (t[0] === tab ? ' on' : ''), text: t[1], on: { click: function () { showAgent(id, t[0]); } } }); })));
        if (tab === 'id') idTab(bd, r); else if (tab === 'fin') finTab(bd, r); else if (tab === 'mind') mindTab(bd, r, opt || {}); else if (tab === 'rec') recTab(bd, r, opt || {}); else chatTab(bd, r);
      });
    }
    function idTab(bd, r) {
      var rec = r.rec, P = rec.profile || {}, w = W();
      var I = rec.identity;
      var M = cardModel(rec);
      bd.appendChild(h('div', { class: 'idc', dir: 'rtl', 'data-card': 'identity' }, [
        h('div', { class: 'cn' }, [
          h('div', { class: 'lb', text: M.header.label }),
          h('div', { class: 'no', text: M.header.number })
        ]),
        h('div', { class: 'cb' }, [
          h('div', { class: 'ph' }, [cardPhoto(r.id)]),
          h('div', { class: 'inf' }, [
            kv('الاسم', M.body.name), kv('اللقب', M.body.surname),
            kv('العمر', M.body.age), kv('الطول', M.body.height),
            kv('التخصص', M.body.specialty)
          ])
        ]),
        h('div', { class: 'sg' }, [
          h('div', { class: 'lb', text: M.signature.label }),
          h('div', { class: 'bx', text: M.signature.text })
        ])
      ]));
      var c = h('div', { class: 'card' });
      var st = rec.univ && Uni.status(rec, w.society);
      [['المهنة', P.profession], ['الشخصية', rec.personality.summary], ['طريقة الكلام', rec.personality.speechStyle], ['الاهتمامات', (P.interests || []).join('، ')], ['الهوايات', (P.hobbies || []).join('، ')],
        ['الدراسة', st ? 'السنة ' + st.year + ' / الفصل ' + st.semester + (st.graduated ? ' (خريج)' : '') : ''], ['الرصيد', rec.wallet ? money(rec.wallet.balance) : ''], ['المنزل', 'بيت ' + rec.identity.nameAr]].forEach(function (x) { c.appendChild(kv(x[0], x[1])); });
      bd.appendChild(c);
      var d = h('div', { class: 'card' }, [h('b', { text: '✨ الأحلام' })]); (rec.dreams || []).forEach(function (x) { d.appendChild(h('div', { text: '• ' + x.text })); }); bd.appendChild(d);
      var g = h('div', { class: 'card' }, [h('b', { text: '🎯 الأهداف (التقدم محسوب من الدراسة والمهارات)' })]);
      (rec.goals || []).forEach(function (x) { g.appendChild(h('div', { style: 'margin-top:6px' }, [h('div', { text: x.text + ' — ' + Math.round((x.progress || 0) * 100) + '٪' }), bar(x.progress || 0), x.steps && x.steps.length ? h('small', { style: 'opacity:.65', text: 'الخطوات: ' + x.steps.join(' ← ') }) : null])); }); bd.appendChild(g);
      var rl = rec.relations || {}, ks = Object.keys(rl).sort(function (a, b) { return rl[b].affinity - rl[a].affinity; });
      var s = h('div', { class: 'card' }, [h('b', { text: '🤝 العلاقات الاجتماعية' })]);
      if (!ks.length) s.appendChild(h('div', { style: 'opacity:.7', text: 'لم يتعرف على أحد بعد.' }));
      ks.forEach(function (k) { s.appendChild(h('div', { class: 'kv' }, [h('span', { text: nameOf(k) }), h('span', { text: 'ألفة ' + Math.round(rl[k].familiarity * 100) + '٪ · ود ' + Math.round(rl[k].affinity * 100) + '٪ · لقاءات ' + rl[k].meets })])); });
      bd.appendChild(s);
      var cr = rec.career && rec.career.history || []; var t = h('div', { class: 'card' }, [h('b', { text: '🌱 تطور الشخصية والمهنة' })]); cr.slice(-6).forEach(function (x) { t.appendChild(h('div', { text: '• ' + x.event })); }); bd.appendChild(t);
    }

    /* ---------------------------------------------------------------- المخ */
    var CHIPS = [['all', 'الكل'], ['memory', 'ذكريات'], ['visit', 'أماكن'], ['meet', 'أشخاص'], ['chat', 'محادثات'], ['knowledge', 'معارف'], ['word', 'كلمات'], ['skill', 'مهارات'], ['experience', 'تجارب'], ['lesson', 'دروس'], ['exam', 'اختبارات'], ['match', 'رياضة'], ['purchase', 'السوق'], ['dreams', 'أحلام وأهداف'], ['events', 'أحداث عابرة']];
    function chipFilter(e, f) {
      var it = e.item;
      switch (f) { case 'all': return true; case 'memory': case 'knowledge': case 'word': case 'skill': case 'experience': return e.cat === f;
        case 'visit': case 'meet': case 'chat': case 'lesson': case 'exam': case 'match': case 'purchase': return e.cat === 'memory' && it.kind === f || (f === 'lesson' && e.cat === 'knowledge' && it.source && it.source.type === 'lesson') || (f === 'match' && e.cat === 'experience' && it.type === 'match') || (f === 'match' && e.cat === 'skill' && it.id === 'football') || (f === 'purchase' && e.cat === 'knowledge' && it.source && it.source.type === 'market');
      }
      return false;
    }
    function mindTab(bd, r, opt) {
      var rec = r.rec, w = W(), f = opt.f || 'all', q = opt.q || '';
      Mind.ensure(rec);
      var cnt = h('div', { class: 'card' }, [h('div', { text: 'ذكريات ' + rec.memory.private.length + ' · معارف ' + rec.knowledge.length + ' · تجارب ' + rec.experiences.length + ' · كلمات ' + rec.words.length + ' · مهارات ' + rec.skills.length }), h('small', { style: 'opacity:.65', text: 'هذه محتويات سجل الوكيل المحفوظ فعلاً. ما لم يبلغ حدّ الأهمية عُدّ حدثاً عابراً ولم يُحفظ ذكرى (' + (rec.mind.skipped || 0) + ' حدثاً تجاوزه).' })]);
      if (rec.id === 'nemo') cnt.appendChild(h('small', { style: 'display:block;opacity:.65;margin-top:3px', text: 'ذكريات Nemo هنا تُنسخ أيضاً إلى عقله المحلي الرئيسي ليستخدمها في المحادثة.' }));
      bd.appendChild(cnt);
      var inp = h('input', { type: 'text', placeholder: 'ابحث في المخ…', value: q }); inp.value = q; bd.appendChild(inp);
      bd.appendChild(h('div', { class: 'row' }, CHIPS.map(function (c) { return h('button', { class: 'chip' + (c[0] === f ? ' on' : ''), text: c[1], on: { click: function () { showAgent(r.id, 'mind', { f: c[0], q: inp.value }); } } }); })));
      var list = h('div'); bd.appendChild(list);
      function paint() {
        clear(list);
        if (f === 'dreams') {
          (rec.dreams || []).forEach(function (x) { list.appendChild(h('div', { class: 'it' }, [h('div', { text: '✨ ' + x.text }), h('small', { text: 'حلم — مصدره هوية الوكيل' })])); });
          (rec.goals || []).forEach(function (x) { list.appendChild(h('div', { class: 'it' }, [h('div', { text: '🎯 ' + x.text + ' (' + Math.round((x.progress || 0) * 100) + '٪)' }), bar(x.progress || 0), h('small', { text: (x.steps || []).join(' ← ') })])); });
          return;
        }
        if (f === 'events') {
          list.appendChild(h('div', { class: 'card', style: 'opacity:.8', text: 'أحداث عابرة من سجل النشاط (آخر 40): لا تُعدّ ذكريات ولا معارف.' }));
          (rec.activityLog || []).slice().reverse().forEach(function (x) { list.appendChild(h('div', { class: 'it' }, [h('div', { text: x.k + ' · ' + (x.x || '') }), h('small', { text: dayTime(x.t) + (x.p ? ' · ' + (PLACE_AR[x.p] || x.p) : '') })])); });
          return;
        }
        var items = Mind.all(rec, { includeDisabled: true }), qq = inp.value.trim();
        if (qq) { var hits = Mind.recall(rec, qq, { k: 60, now: w.clock.minutes }), ids = {}; hits.forEach(function (x) { ids[x.item.id] = x.score; }); items = items.filter(function (e) { return ids[e.item.id] != null; }); items.sort(function (a, b) { return ids[b.item.id] - ids[a.item.id]; }); }
        else items = items.filter(function (e) { return chipFilter(e, f); }).sort(function (a, b) { return (b.item.t != null ? b.item.t : b.item.learnedAt || 0) - (a.item.t != null ? a.item.t : a.item.learnedAt || 0); });
        if (!items.length) list.appendChild(h('div', { class: 'card', style: 'opacity:.75', text: 'لا يوجد شيء محفوظ هنا بعد.' }));
        items.slice(0, 80).forEach(function (e) {
          var it = e.item, title = e.cat === 'knowledge' ? it.topic + ': ' + it.text : e.cat === 'word' ? it.w + ' — ' + it.def : e.cat === 'skill' ? 'مهارة ' + (PROF_SKILL[it.id] || it.id) + ' — ' + Math.round(it.level * 100) + '٪' : it.text;
          var when = it.t != null ? dayTime(it.t) : it.learnedAt != null ? dayTime(it.learnedAt) : '';
          list.appendChild(h('button', { class: 'it' + (it.status === 'disabled' ? ' dis' : ''), on: { click: function () { itemDetail(r, e); } } }, [h('div', { text: title }), h('small', { text: CAT_AR[e.cat] + (it.kind ? ' · ' + (KIND_AR[it.kind] || it.kind) : '') + (when ? ' · ' + when : '') + (it.source ? ' · ' + (SRC_AR[it.source.type] || it.source.type) : '') + (it.status === 'disabled' ? ' · معطّل' : '') })]));
        });
      }
      inp.addEventListener('input', paint);
      paint();
    }
    function itemDetail(r, e) {
      var rec = r.rec, it = e.item, w = W(), kids = [];
      kids.push(h('h3', { style: 'margin:0 0 8px', text: CAT_AR[e.cat] + (it.kind ? ' · ' + (KIND_AR[it.kind] || it.kind) : '') }));
      kids.push(h('div', { style: 'margin-bottom:8px;line-height:1.5', text: e.cat === 'knowledge' ? it.topic + ': ' + it.text : e.cat === 'word' ? it.w + ' — ' + it.def : e.cat === 'skill' ? 'مهارة ' + (PROF_SKILL[it.id] || it.id) + ' (' + Math.round(it.level * 100) + '٪)' : it.text }));
      var s = it.source || {};
      kids.push(kv('المصدر', (SRC_AR[s.type] || s.type || '—') + (s.ref ? ' (' + s.ref + ')' : '') + (s.subjectName ? ' · مادة ' + s.subjectName : '') + (s.shopName ? ' · ' + s.shopName : '') + (s.fromName ? ' · من ' + s.fromName : '')));
      if (it.trust || s.trust) kids.push(kv('درجة الثقة', TRUST_AR[it.trust || s.trust] || it.trust || s.trust));
      if (s.url) kids.push(kv('الرابط', s.url)); if (s.fetchedAt) kids.push(kv('تاريخ الجلب', s.fetchedAt));
      var t = it.t != null ? it.t : it.learnedAt; if (t != null) kids.push(kv('وقت العالم', dayTime(t)));
      if (it.at) kids.push(kv('تاريخ الحفظ', it.at)); if (it.place) kids.push(kv('المكان', PLACE_AR[it.place] || it.place));
      if (it.with && it.with.length) kids.push(kv('مع', it.with.map(nameOf).join('، '))); if (it.importance != null) kids.push(kv('الأهمية', Math.round(it.importance * 100) + '٪'));
      if (it.lesson) kids.push(kv('الدرس المستفاد', it.lesson)); if (it.outcome) kids.push(kv('النتيجة', { success: 'نجاح', failure: 'إخفاق', neutral: 'محايدة' }[it.outcome]));
      if (e.cat === 'skill' && it.log && it.log.length) { var lg = h('div', { style: 'margin-top:6px' }, [h('b', { text: 'سجل التدريب' })]); it.log.slice(-8).reverse().forEach(function (x) { lg.appendChild(h('div', { text: '+' + Math.round(x.delta * 1000) / 10 + '٪ · ' + (x.why || '') + ' · ' + dayTime(x.t) })); }); kids.push(lg); }
      if (it.links && it.links.length) { var ln = h('div', { style: 'margin-top:6px' }, [h('b', { text: 'مرتبط بـ' })]); it.links.forEach(function (id) { var o = Mind.find(rec, id); ln.appendChild(h('div', { text: '↳ ' + (o ? (o.item.text || o.item.topic || o.item.w || id) : id) })); }); kids.push(ln); }
      var row = h('div', { class: 'row', style: 'margin-top:10px' });
      row.appendChild(h('button', { class: 'b', text: it.status === 'disabled' ? 'تفعيل' : 'تعطيل', on: { click: function () { Mind.manage(w, rec, it.id, it.status === 'disabled' ? 'enable' : 'disable'); w.dirty[rec.id] = true; hideModal(); showAgent(rec.id, 'mind'); } } }));
      row.appendChild(h('button', { class: 'b red', text: 'حذف نهائي', on: { click: function () { showModal([h('div', { text: 'حذف هذا العنصر نهائياً من عقل ' + rec.identity.nameAr + '؟ لا يمكن التراجع.' }), h('div', { class: 'row' }, [h('button', { class: 'b red', text: 'نعم، احذف', on: { click: function () { Mind.manage(w, rec, it.id, 'delete'); w.dirty[rec.id] = true; hideModal(); showAgent(rec.id, 'mind'); } } }), h('button', { class: 'b', text: 'إلغاء', on: { click: hideModal } })])]); } } }));
      row.appendChild(h('button', { class: 'b', text: 'إغلاق', on: { click: hideModal } })); kids.push(row);
      if (e.cat === 'skill') row.firstChild.style.display = 'none';
      showModal(kids);
    }

    /* ------------------------------------------------------------- السجلات */
    function recTab(bd, r, opt) {
      var rec = r.rec, w = W(), f = opt.f || 'life';
      var CH = [['life', 'سجل الحياة'], ['study', 'الدراسة'], ['sport', 'الرياضة'], ['market', 'السوق'], ['social', 'الاجتماعي']];
      bd.appendChild(h('div', { class: 'row' }, CH.map(function (c) { return h('button', { class: 'chip' + (c[0] === f ? ' on' : ''), text: c[1], on: { click: function () { showAgent(r.id, 'rec', { f: c[0] }); } } }); })));
      function row(t, title, sub) { return h('div', { class: 'it' }, [h('div', { text: title }), h('small', { text: (t != null ? dayTime(t) : '') + (sub ? ' · ' + sub : '') })]); }
      if (f === 'life') {
        var all = []; rec.memory.private.forEach(function (m) { if (typeof m === 'object' && m.status !== 'disabled') all.push([m.t, (KIND_AR[m.kind] || m.kind) + ': ' + m.text, m.source && SRC_AR[m.source.type]]); }); rec.experiences.forEach(function (e) { if (e.status !== 'disabled') all.push([e.t, 'تجربة: ' + e.text, e.outcome]); });
        all.sort(function (a, b) { return b[0] - a[0]; }); all.slice(0, 80).forEach(function (a) { bd.appendChild(row(a[0], a[1], a[2])); }); if (!all.length) bd.appendChild(h('div', { class: 'card', text: 'لا سجل بعد.' }));
      } else if (f === 'study') {
        var rg = Uni.registry(rec, w.society);
        bd.appendChild(h('div', { class: 'card' }, [kv('التخصص', rg.major), kv('المستوى', rg.level), kv('تقدم الجامعة', Math.round(rg.progress * 100) + '٪'), bar(rg.progress)]));
        rg.certs.forEach(function (c) { bd.appendChild(h('div', { class: 'it' }, [h('div', { text: '🎓 ' + c.label }), h('small', { text: c.at || '' })])); });
        rg.subjects.forEach(function (s) { bd.appendChild(h('div', { class: 'it' }, [h('div', { text: 'السنة ' + s.year + ' / فصل ' + s.semester + ' — ' + s.name }), h('small', { text: s.waiting ? 'بانتظار دروس من الخادم' : 'دروس ' + s.done + '/' + s.lessons + (s.exam ? ' · الاختبار ' + Math.round(s.exam.score * 100) + '٪ ' + (s.exam.passed ? '✔' : '✘') : ' · لم يُختبر') + ' · إتقان ' + Math.round(s.mastery * 100) + '٪' }), bar(s.mastery)])); });
        rg.history.slice(-40).reverse().forEach(function (x) { bd.appendChild(h('button', { class: 'it', on: { click: function () { uniEntry(x); } } }, [h('div', { text: (x.type === 'lesson' ? '📚 ' + x.lessonTitle + ' (' + x.subjectName + ')' : x.type === 'exam' ? '📝 اختبار ' + x.subjectName : x.label || x.type) + (x.score != null ? ' — ' + Math.round(x.score * 100) + '٪' : '') }), h('small', { text: dayTime(x.t) })])); });
      } else if (f === 'sport') {
        var sp = rec.sport, S = sp.stats; bd.appendChild(h('div', { class: 'card' }, [kv('المباريات', S.played), kv('فوز / تعادل / خسارة', S.won + ' / ' + S.drawn + ' / ' + S.lost), kv('الأهداف', S.goals), kv('التمريرات الحاسمة', S.assists), kv('تصديات', S.saves), kv('مهارة كرة القدم', Math.round(Mind.skill(rec, 'football').level * 100) + '٪'), bar(Mind.skill(rec, 'football').level)]));
        sp.matches.slice().reverse().forEach(function (m) { bd.appendChild(h('button', { class: 'it', on: { click: function () { var mm = w.society.matches.filter(function (x) { return x.no === m.no; })[0]; if (mm) matchDetail(mm); } } }, [h('div', { text: '#' + m.no + ' ' + m.teamName + ' ' + m.gf + '–' + m.ga + ' ' + m.oppName + ' — ' + (m.result === 'W' ? 'فوز' : m.result === 'L' ? 'خسارة' : 'تعادل') + ' · أهدافي ' + m.goals }), h('small', { text: dayTime(m.t) })])); });
      } else if (f === 'market') {
        var wl = rec.wallet; bd.appendChild(h('div', { class: 'card' }, [kv('الرصيد', Math.round(wl.balance * 10) / 10), kv('المخزون الشخصي', Object.keys(wl.items || {}).filter(function (k) { return wl.items[k] > 0; }).map(function (k) { return k + '×' + wl.items[k]; }).join('، '))]));
        wl.log.slice().reverse().slice(0, 60).forEach(function (x) { bd.appendChild(row(x.t, (x.type === 'income' ? '+ ' + x.amount + ' ' + (x.note || '') : (x.type === 'buy' ? 'شراء ' : 'بيع ') + x.qty + ' ' + x.name + ' من ' + x.shop + ' (' + x.amount + ')'))); });
      } else {
        var rl = rec.relations || {}; Object.keys(rl).forEach(function (k) { bd.appendChild(h('div', { class: 'it' }, [h('div', { text: nameOf(k) + ' — ألفة ' + Math.round(rl[k].familiarity * 100) + '٪ · ود ' + Math.round(rl[k].affinity * 100) + '٪' }), h('small', { text: 'لقاءات ' + rl[k].meets + (rl[k].lastMet ? ' · آخرها ' + dayTime(rl[k].lastMet) : '') })])); });
        if (!Object.keys(rl).length) bd.appendChild(h('div', { class: 'card', text: 'لا علاقات مسجلة بعد.' }));
      }
    }
    function uniEntry(x) {
      var kids = [h('h3', { style: 'margin:0 0 8px', text: x.type === 'lesson' ? x.lessonTitle : x.type === 'exam' ? 'اختبار ' + x.subjectName : x.label || x.type })];
      kids.push(kv('الوقت', dayTime(x.t))); if (x.subjectName) kids.push(kv('المادة', x.subjectName)); if (x.score != null) kids.push(kv('النتيجة', x.right + ' من ' + x.total + ' (' + Math.round(x.score * 100) + '٪) — ' + (x.passed ? 'نجاح' : 'لم ينجح')));
      if (x.trust) kids.push(kv('درجة الثقة', TRUST_AR[x.trust] || x.trust)); if (x.url) kids.push(kv('المصدر', x.url));
      if (x.quiz) x.quiz.forEach(function (q) { kids.push(h('div', { class: 'kv' }, [h('span', { text: q.answeredRight ? '✔' : '✘' }), h('span', { text: q.q })])); });
      kids.push(h('div', { class: 'row' }, [h('button', { class: 'b', text: 'إغلاق', on: { click: hideModal } })])); showModal(kids);
    }

    /* ---------------------------------------------------------------- محادثة */
    var chats = {};
    function chatTab(bd, r) {
      var w = W(), rec = r.rec, log = chats[r.id] = chats[r.id] || [];
      bd.appendChild(h('div', { class: 'card', style: 'opacity:.8;font-size:12px', text: 'ردود ' + rec.identity.nameAr + ' هنا تُبنى من ذاكرته الفعلية بقوالب محلية (وليست نموذجاً لغوياً). إن لم يتذكر شيئاً يقول ذلك ولا يخترع.' + (rec.id === 'nemo' ? ' محادثة Nemo الذكية الرئيسية تبقى في شاشة المحادثة.' : '') }));
      var box = h('div'); bd.appendChild(box);
      var inp = h('input', { type: 'text', placeholder: 'اسأله: ماذا فعلت اليوم؟ ماذا درست؟ هل لعبت مباراة؟' });
      var send = h('button', { class: 'b on', text: 'إرسال', style: 'margin-top:6px', on: { click: go } });
      function paint() { clear(box); log.forEach(function (m) { box.appendChild(h('div', { class: 'msg ' + m.who, text: m.text })); }); }
      function go() { var q = inp.value.trim(); if (!q) return; inp.value = ''; log.push({ who: 'me', text: q }); var a = w.askAgent(r.id, q); log.push({ who: 'ag', text: a ? a.text : '…' }); paint(); }
      inp.addEventListener('keydown', function (e) { if (e.key === 'Enter') go(); });
      bd.appendChild(inp); bd.appendChild(send);
      ['ماذا فعلت اليوم؟', 'ماذا درست في الجامعة؟', 'هل لعبت مباراة؟ ومن فاز؟', 'ماذا تحلم أن تصبح؟', 'ماذا تعلمت من السوق؟'].forEach(function (s) { bd.appendChild(h('button', { class: 'chip', style: 'margin:4px 4px 0 0', text: s, on: { click: function () { inp.value = s; go(); } } })); });
      paint();
    }

    /* ------------------------------------------------------------ سجلات الجامعة */
    function showUniversity() {
      screen('🎓 سجلات الجامعة', showList, function (bd) {
        var w = W(), soc = w.society;
        bd.appendChild(h('div', { class: 'row' }, [h('button', { class: 'b', text: '🌐 جلب دروس من خادم Idrici', on: { click: function () { bridge('uni:sync'); showModal([h('div', { text: 'طُلب الجلب من الخادم. تُسجَّل روابط المصادر وتاريخ الجلب وتُعلَّم الدروس «مستورد — غير موثّق».' }), h('button', { class: 'b', text: 'حسناً', on: { click: hideModal } })]); } } }), h('button', { class: 'b', text: 'الدروس المستوردة', on: { click: showImported } }), h('button', { class: 'b', text: 'السجل العام', on: { click: showUniLog } })]));
        w.robots.forEach(function (r) {
          var rg = Uni.registry(r.rec, soc), P = r.rec.profile;
          bd.appendChild(h('button', { class: 'ag', on: { click: function () { showAgent(r.id, 'rec', { f: 'study' }); } } }, [av(r.rec, 40), h('div', { style: 'flex:1' }, [h('b', { text: r.rec.identity.nameAr + ' — ' + rg.major }), h('small', { text: rg.level + ' · دروس هذا الفصل ' + rg.done + '/' + rg.total + ' · شهادات ' + rg.certs.length }), bar(rg.progress)])]));
        });
      });
    }
    function showImported() {
      screen('الدروس المستوردة من الخادم', showUniversity, function (bd) {
        var w = W(), n = 0; Object.keys(w.society.lessons || {}).forEach(function (sid) { w.society.lessons[sid].forEach(function (l) { n++; bd.appendChild(h('div', { class: 'it' }, [h('div', { text: l.title }), h('small', { text: sid + ' · ' + (TRUST_AR[l.trust] || l.trust) + ' · جُلب ' + (l.fetchedAt || '') }), h('small', { text: l.url || '' }), l.trust !== 'verified' ? h('button', { class: 'b', style: 'margin-top:6px', text: 'اعتماد الدرس (موثّق)', on: { click: function () { Uni.verifyLesson(w.society, l.id); w.societyDirty = true; showImported(); } } }) : null])); }); });
        if (!n) bd.appendChild(h('div', { class: 'card', text: 'لا دروس مستوردة بعد. الدروس المتاحة الآن هي دروس السنة الأولى المُعدّة داخل التطبيق، ودروس السنوات التالية تنتظر الخادم.' }));
      });
    }
    function showUniLog() {
      screen('سجل الجامعة العام', showUniversity, function (bd) { var w = W(); w.society.univLog.slice().reverse().slice(0, 150).forEach(function (x) { bd.appendChild(h('button', { class: 'it', on: { click: function () { uniEntry(x); } } }, [h('div', { text: nameOf(x.agent) + ' — ' + (x.type === 'lesson' ? 'درس ' + x.lessonTitle : x.type === 'exam' ? 'اختبار ' + x.subjectName : x.label || x.type) + (x.score != null ? ' (' + Math.round(x.score * 100) + '٪)' : '') }), h('small', { text: dayTime(x.t) })])); }); if (!w.society.univLog.length) bd.appendChild(h('div', { class: 'card', text: 'لا نشاط بعد.' })); });
    }

    /* ------------------------------------------------------------- سجلات الملعب */
    function showStadium() {
      screen('⚽ سجلات الملعب', showList, function (bd) {
        var w = W(), ms = w.society.matches;
        var tbl = h('div', { class: 'card' }, [h('b', { text: 'مهارة كرة القدم لكل وكيل (تتطور بالتدريب والمباريات)' })]);
        w.robots.slice().sort(function (a, b) { return Mind.skill(b.rec, 'football').level - Mind.skill(a.rec, 'football').level; }).forEach(function (r) { var S = r.rec.sport.stats; tbl.appendChild(h('div', { style: 'margin-top:5px' }, [h('div', { text: r.rec.identity.nameAr + ' — ' + Math.round(Mind.skill(r.rec, 'football').level * 100) + '٪ · ' + S.played + ' مباراة · ' + S.goals + ' هدف' }), bar(Mind.skill(r.rec, 'football').level)])); });
        bd.appendChild(tbl);
        if (!ms.length) bd.appendChild(h('div', { class: 'card', text: 'لم تُلعب مباريات بعد. تُجدول مباراة يومياً وتستطيع بدء واحدة من قائمة الوكلاء.' }));
        ms.slice().reverse().forEach(function (m) { bd.appendChild(h('button', { class: 'it', on: { click: function () { matchDetail(m); } } }, [h('div', { text: '#' + m.no + ' — ' + m.teams[0].name + ' ' + m.score[0] + ' : ' + m.score[1] + ' ' + m.teams[1].name }), h('small', { text: dayTime(m.t) + ' · ' + (m.winner ? 'الفائز: ' + m.winner : 'تعادل') })])); });
      });
    }
    function matchDetail(m) {
      var kids = [h('h3', { style: 'margin:0 0 6px', text: 'المباراة رقم ' + m.no }), h('div', { class: 'sc', text: m.teams[0].name + ' ' + m.score[0] + ' : ' + m.score[1] + ' ' + m.teams[1].name }), h('div', { style: 'text-align:center;opacity:.8;margin-bottom:6px', text: (m.winner ? 'الفائز: ' + m.winner : 'تعادل') + ' · ' + dayTime(m.t) + ' · ' + durLabel(m.duration) })];
      m.teams.forEach(function (t) {
        kids.push(h('div', { style: 'margin-top:8px' }, [h('span', { class: 'dot', style: 'background:' + t.color }), h('b', { text: 'فريق ' + t.name })]));
        t.players.forEach(function (p) { var s = p.stats; kids.push(h('div', { class: 'kv' }, [h('span', { text: p.num + '. ' + p.name }), h('span', { text: (p.role === 'GK' ? 'حارس' : p.role === 'DF' ? 'مدافع' : p.role === 'MF' ? 'وسط' : 'مهاجم') + ' · أهداف ' + s.goals + ' · صناعة ' + s.assists + ' · تسديد ' + s.shots + ' · تمرير ' + s.passesOk + '/' + s.passes + ' · استخلاص ' + s.tackles + (p.role === 'GK' ? ' · تصدٍّ ' + s.saves : '') })])); });
      });
      kids.push(h('div', { style: 'margin-top:8px' }, [h('b', { text: 'الأهداف' })]));
      var nm = {}; m.teams.forEach(function (t) { t.players.forEach(function (p) { nm[p.id] = p.name; }); });
      if (!m.events.length) kids.push(h('div', { text: 'لا أهداف.' })); m.events.forEach(function (e) { kids.push(h('div', { text: "⚽ " + Math.floor(e.sec / 60) + ':' + ('0' + (e.sec % 60)).slice(-2) + ' — ' + nm[e.scorer] + (e.own ? ' (عكسي)' : '') + (e.assist ? ' (صناعة ' + nm[e.assist] + ')' : '') + ' ' + e.score[0] + '–' + e.score[1] })); });
      if (m.mvp) kids.push(h('div', { style: 'margin-top:6px', text: '⭐ أفضل لاعب: ' + m.mvp.name }));
      if (m.lateWarp && m.lateWarp.length) kids.push(h('small', { style: 'opacity:.6;display:block;margin-top:6px', text: 'تأخر عن الملعب فوُضع عند حدوده: ' + m.lateWarp.map(nameOf).join('، ') }));
      kids.push(h('div', { class: 'row', style: 'margin-top:8px' }, [h('button', { class: 'b', text: 'إغلاق', on: { click: hideModal } })])); showModal(kids);
    }

    /* --------------------------------------------------------------- السوق */
    function showMarket() {
      screen('🛒 سجلات السوق', showList, function (bd) {
        var w = W(), mk = w.society.market;
        C.SHOPS.forEach(function (s) {
          var sh = mk.shops[s.id], card = h('div', { class: 'card' }, [h('b', { text: s.icon + ' ' + s.nameAr })]);
          Object.keys(sh.items).forEach(function (pid) { var it = sh.items[pid]; card.appendChild(h('div', { class: 'kv' }, [h('span', { text: it.name }), h('span', { text: 'السعر ' + it.price + ' · المخزون ' + it.stock + ' · بيع ' + it.sold })])); });
          bd.appendChild(card);
        });
        bd.appendChild(h('div', { class: 'card' }, [h('b', { text: 'ميزانيات الوكلاء' })].concat(w.robots.map(function (r) { return h('div', { class: 'kv' }, [h('span', { text: r.rec.identity.nameAr }), h('span', { text: Math.round(r.rec.wallet.balance * 10) / 10 + ' عملة' })]); }))));
        bd.appendChild(h('div', { style: 'margin:8px 0 4px' }, [h('b', { text: 'سجل العمليات' })]));
        w.society.marketLog.slice().reverse().slice(0, 100).forEach(function (x) { bd.appendChild(h('div', { class: 'it' }, [h('div', { text: nameOf(x.agent) + ' ' + (x.type === 'buy' ? 'اشترى' : 'باع') + ' ' + x.qty + ' ' + x.name + ' من ' + x.shopName + ' (' + x.total + ')' }), h('small', { text: dayTime(x.t) })])); });
      });
    }
    function showCommunity() {
      screen('📒 السجل العام للمجتمع', showList, function (bd) {
        var w = W(), s = w.society, feed = [];
        s.matches.forEach(function (m) { feed.push([m.t, '⚽ المباراة #' + m.no + ': ' + m.teams[0].name + ' ' + m.score[0] + '–' + m.score[1] + ' ' + m.teams[1].name]); });
        s.univLog.forEach(function (x) { if (x.type !== 'semester_done') feed.push([x.t, '🎓 ' + nameOf(x.agent) + ': ' + (x.type === 'lesson' ? 'درس ' + x.lessonTitle : x.type === 'exam' ? 'اختبار ' + x.subjectName : x.label)]); });
        s.marketLog.forEach(function (x) { feed.push([x.t, '🛒 ' + nameOf(x.agent) + ' ' + (x.type === 'buy' ? 'اشترى ' : 'باع ') + x.name]); });
        w.robots.forEach(function (r) { (r.rec.memory.private || []).forEach(function (m) { if (m.kind === 'milestone' || m.kind === 'interest') feed.push([m.t, '🏅 ' + r.rec.identity.nameAr + ': ' + m.text]); }); });
        feed.sort(function (a, b) { return b[0] - a[0]; }); feed.slice(0, 150).forEach(function (f) { bd.appendChild(h('div', { class: 'it' }, [h('div', { text: f[1] }), h('small', { text: dayTime(f[0]) })])); });
        if (!feed.length) bd.appendChild(h('div', { class: 'card', text: 'لم يحدث شيء بعد.' }));
      });
    }

    /* ------------------------------------------------------------ المالية */
    function finTab(bd, r) {
      var w = W(), rec = r.rec, sm = Econ.summary(w, rec);
      bd.appendChild(h('div', { class: 'card' }, [h('b', { text: '💰 المالية — ' + sm.currency.nameAr }), h('small', { style: 'display:block;opacity:.7;margin:2px 0 6px', text: sm.currency.note }),
        kv('الرصيد المتاح (معيشة)', money(sm.balance)), kv('الراتب الشهري', money(sm.salary)), kv('ميزانية العمل', money(sm.budgets.work)), kv('ميزانية البحث', money(sm.budgets.research)), kv('الادخار', money(sm.savings)),
        kv('آخر راتب مصروف', sm.lastPaid || 'لم يُصرف بعد'), kv('الراتب التالي', sm.nextPay.period + ' بعد ' + sm.nextPay.inWorldDays + ' يوم عالم (≈ ' + sm.nextPay.approxRealHours + ' ساعة تشغيل فعلي)'),
        h('small', { style: 'opacity:.65;display:block;margin-top:4px', text: 'الزمن يتقدم فقط والعالم مفتوح. توزيع الراتب: 50٪ معيشة، 20٪ عمل، 20٪ بحث، 10٪ ادخار.' })]));
      bd.appendChild(h('div', { class: 'card' }, [h('b', { text: 'هذا الشهر (' + sm.period.id + ')' }), kv('الدخل', money(sm.thisMonth.income)), kv('المصروف', money(sm.thisMonth.expense))].concat(Object.keys(sm.thisMonth.byCat || {}).map(function (k) { return kv(' · ' + (Econ.CAT_AR[k] || k), money(sm.thisMonth.byCat[k])); }))));
      var months = Object.keys(rec.econ.monthly).sort().reverse();
      if (months.length > 1) bd.appendChild(h('div', { class: 'card' }, [h('b', { text: 'ملخص الأشهر (محفوظ دائماً)' })].concat(months.map(function (m) { var x = rec.econ.monthly[m]; return kv(m, 'دخل ' + money(x.income) + ' · مصروف ' + money(x.expense)); }))));
      bd.appendChild(h('div', { style: 'margin:8px 0 4px' }, [h('b', { text: 'سجل العمليات' })]));
      Econ.statement(rec, 80).forEach(function (x) { bd.appendChild(h('div', { class: 'it' }, [h('div', { text: (x.type === 'income' ? '＋ ' : '－ ') + money(x.amount) + ' — ' + x.note }), h('small', { text: dayTime(x.t) + ' · ' + (Econ.CAT_AR[x.cat] || x.cat) })])); });
    }
    function showEconomy() {
      screen('💰 اقتصاد العالم', showList, function (bd) {
        var w = W(); bd.appendChild(h('div', { class: 'card' }, [h('b', { text: Econ.CURRENCY.nameAr + ' (' + Econ.CURRENCY.symbol + ')' }), h('small', { style: 'display:block;opacity:.75;margin-top:3px', text: Econ.CURRENCY.note + ' التقويم: 12 شهراً × 30 يوماً من 2026-12؛ الراتب يُصرف مرة لكل وكيل في كل شهر عالم عند 09:00.' })]));
        w.robots.forEach(function (r) { var sm = Econ.summary(w, r.rec); bd.appendChild(h('button', { class: 'ag', on: { click: function () { showAgent(r.id, 'fin'); } } }, [av(r.rec, 40), h('div', { style: 'flex:1' }, [h('b', { text: fullOf(r.id) }), h('small', { text: 'رصيد ' + money(sm.balance) + ' · راتب ' + money(sm.salary) + ' · ادخار ' + money(sm.savings) + ' · بحث ' + money(sm.budgets.research) })])])); });
      });
    }

    /* ------------------------------------------------------ مخبر الأبحاث والمكتبة */
    var libF = { agent: '', status: '', ext: '', q: '' };
    function stBadge(w) { var c = w.status === 'done' ? 'ok' : (w.status === 'failed' || w.status === 'stopped') ? 'bad' : 'warn'; return h('span', { class: 'st ' + c, text: Lab.STATUS_AR[w.status] || w.status }); }
    function showLab() {
      screen('🔬 مخبر الأبحاث', showList, function (bd) {
        var w = W(), v = Lab.view(w);
        bd.appendChild(h('div', { class: 'card' }, [h('b', { text: 'كيف يعمل؟' }), h('small', { style: 'display:block;opacity:.8;line-height:1.6;margin-top:3px', text: 'يعمل الوكيل على مشروعه خطوة واحدة في كل زيارة للجامعة (رصد ← اقتراح ← بحث ← خطة ← تطوير ← مراجعة ← ملف ← دروس) بينما العالم مفتوح. كتابة المحتوى وتوليد الملفات يتمّان في خادم Idrici؛ بدون اتصال تبقى المرحلة «بانتظار الخادم» ولا يُختلق شيء.' }), kv('الخادم', v.hostAvailable ? 'مُهيّأ (النجاح الفعلي يظهر في سجل كل مشروع)' : 'غير مُهيّأ')]));
        var sv = Lab.serverView(w); bridge('srv:sync');
        var modeAr = { server: 'نشط: الساعة الخادمية تتقدم فعلاً، فالمشاريع الجديدة تعمل على الخادم حتى والتطبيق مغلق.', idle_server: 'متصل، لكن لا عامل ولا cron يحرّك الساعة الخادمية (تحتاج إعداد الاستضافة). يستمر المخبر المحلي القديم كما كان.', offline: 'تعذّر الاتصال بالخادم الدائم' + (sv.lastError ? ' (' + sv.lastError.code + ')' : '') + '. تبقى بياناتك المحلية كما هي.', unknown: 'لم تتم مزامنة بعد.' };
        var sc = h('div', { class: 'card' }, [h('b', { text: '🖥️ الخادم الدائم' }), kv('الحالة', modeAr[sv.mode] || sv.mode)]);
        if (sv.ok) { sc.appendChild(kv('ساعة الخادم', 'يوم ' + Math.floor((sv.worldMinutes || 0) / 1440) + (sv.tickAgeSeconds != null ? ' · آخر نبضة قبل ' + Math.round(sv.tickAgeSeconds) + ' ث' : ''))); if (sv.nextPayday) sc.appendChild(kv('الراتب القادم (ساعة الخادم)', sv.nextPayday.period + (sv.nextPayday.approxRealHours != null ? ' · بعد ≈ ' + sv.nextPayday.approxRealHours + ' ساعة حقيقية' : ''))); }
        sc.appendChild(h('div', { class: 'row', style: 'margin-top:6px' }, [h('button', { class: 'b', text: '🔄 مزامنة الآن', on: { click: function () { bridge('srv:sync:force'); notify('طُلبت المزامنة مع الخادم…'); } } })]));
        bd.appendChild(sc);
        bd.appendChild(h('div', { class: 'row' }, [h('button', { class: 'b on', text: '📚 مكتبة الأعمال (' + v.library.length + ')', on: { click: function () { showLibrary(); } } })]));
        v.agents.forEach(function (a) {
          var card = h('div', { class: 'card' }, [h('b', { text: a.name + ' — ' + a.specialty })]);
          if (!a.active) card.appendChild(h('div', { style: 'opacity:.7;margin-top:4px', text: 'لا مشروع نشط الآن؛ يبدأ مشروعاً عند زيارته الجامعة التالية. أنجز ' + a.stats.done + ' · فشل ' + a.stats.failed }));
          else { var x = a.active;
            card.appendChild(h('div', { style: 'margin-top:4px', text: x.title + ' · ' + x.kindAr })); card.appendChild(bar(x.progress));
            card.appendChild(kv('المرحلة', x.stageAr + (x.pending ? ' — بانتظار رد الخادم…' : '')));
            card.appendChild(kv('آخر تنفيذ', x.lastRun != null ? dayTime(x.lastRun) : 'لم يبدأ بعد')); card.appendChild(kv('التالي', x.nextInMin > 0 ? 'بعد ≈ ' + x.nextInMin + ' دقيقة عالم (عند زيارة الجامعة)' : 'عند زيارته الجامعة'));
            if (x.blocked) card.appendChild(h('small', { style: 'color:#ffcf7a;display:block', text: { waiting_server: 'بانتظار الخادم/الاتصال', budget: 'ميزانية البحث/العمل لا تكفي الآن', daily_cap: 'بلغ حد الطلبات اليومي', global_cap: 'بانتظار دور في الطابور' }[x.blocked] || x.blocked }));
            if (x.error) card.appendChild(h('small', { style: 'color:#ff9a9a;display:block', text: 'آخر خطأ: ' + x.error.reason + (x.error.detail ? ' — ' + x.error.detail : '') })); }
          var mine = sv.jobs.filter(function (j) { return j.agentId === a.id; }), live = mine.filter(function (j) { return j.state === 'running' || j.state === 'paused'; })[0] || mine.filter(function (j) { return j.state === 'failed'; }).slice(-1)[0] || null;
          if (live) {
            card.appendChild(h('div', { style: 'margin-top:6px;border-top:1px solid #ffffff22;padding-top:4px' }, [h('b', { text: 'مشروع على الخادم' }), kv('العنوان', live.title || '(قيد الاقتراح)'), kv('الحالة', (sv.jobStateAr[live.state] || live.state) + ' · المرحلة: ' + live.stage + ' · محاولات: ' + live.retries)]));
            if (live.lastError) card.appendChild(h('small', { style: 'color:#ff9a9a;display:block', text: 'آخر خطأ: ' + live.lastError }));
            var jr = h('div', { class: 'row' });
            [['running', 'pause', 'إيقاف مؤقت'], ['paused', 'resume', 'استئناف'], ['failed', 'resume', 'إعادة المحاولة'], ['running', 'stop', 'إيقاف نهائي'], ['paused', 'stop', 'إيقاف نهائي'], ['failed', 'stop', 'إيقاف نهائي']].forEach(function (c) {
              if (live.state === c[0]) jr.appendChild(h('button', { class: 'b' + (c[1] === 'stop' ? ' red' : ''), text: c[2], on: { click: function () { bridge('srvctl:' + JSON.stringify({ jobId: live.id, action: c[1] })); notify('أُرسل الأمر إلى الخادم…'); } } }));
            });
            card.appendChild(jr);
          } else if (sv.mode === 'server' && sv.canGenerate !== false) {
            card.appendChild(h('div', { class: 'row', style: 'margin-top:6px' }, [h('button', { class: 'b', text: 'ابدأ مشروعاً على الخادم', on: { click: function () { bridge('srvstart:' + JSON.stringify({ agentId: a.id, key: 'ph-' + a.id + '-' + Date.now().toString(36) + '-' + Math.floor(Math.random() * 1e6).toString(36) })); notify('أُرسل طلب بدء المشروع إلى الخادم…'); } } })]));
          }
          bd.appendChild(card);
        });
        bd.appendChild(h('div', { style: 'margin:8px 0 4px' }, [h('b', { text: 'سجل المخبر' })]));
        v.log.slice().reverse().forEach(function (x) { bd.appendChild(h('div', { class: 'it' }, [h('div', { text: (x.agent ? nameOf(x.agent) + ': ' : '') + x.text }), h('small', { text: dayTime(x.t) })])); });
      });
    }
    function showLibrary() {
      screen('📚 مكتبة الأعمال', showLab, function (bd) {
        var w = W(), box = h('div');
        var q = h('input', { type: 'text', placeholder: 'ابحث في العناوين والأوصاف…' }); q.value = libF.q;
        var selA = h('select', {}, [h('option', { value: '', text: 'كل الوكلاء' })].concat(w.robots.map(function (r) { return h('option', { value: r.id, text: fullOf(r.id) }); }))); selA.value = libF.agent;
        var selS = h('select', {}, [['', 'كل الحالات']].concat(Object.keys(Lab.STATUS_AR).map(function (k) { return [k, Lab.STATUS_AR[k]]; })).map(function (x) { return h('option', { value: x[0], text: x[1] }); })); selS.value = libF.status;
        var selE = h('select', {}, [['', 'كل الملفات'], ['pdf', 'PDF'], ['png', 'صورة PNG'], ['jpg', 'صورة JPG'], ['zip', 'ZIP'], ['md', 'نص MD']].map(function (x) { return h('option', { value: x[0], text: x[1] }); })); selE.value = libF.ext;
        [q, selA, selS, selE].forEach(function (el) { el.style.cssText = 'width:100%;margin:3px 0;padding:8px;border-radius:10px;border:1px solid #fff2;background:#10192a;color:inherit;font-family:inherit'; bd.appendChild(el); }); bd.appendChild(box);
        function paint() {
          libF = { agent: selA.value, status: selS.value, ext: selE.value, q: q.value }; clear(box);
          var list = Lab.filter(w, { agent: libF.agent, status: libF.status, ext: libF.ext, search: libF.q });
          box.appendChild(h('small', { style: 'opacity:.7', text: list.length + ' عمل' }));
          if (!list.length) box.appendChild(h('div', { class: 'card', style: 'opacity:.75', text: 'لا أعمال بعد. تظهر هنا عندما يقترح الوكلاء مشاريعهم وينجزونها (يتطلب خادم Idrici).' }));
          list.forEach(function (x) { box.appendChild(h('button', { class: 'it', on: { click: function () { workDetail(x.id); } } }, [h('div', {}, [h('b', { text: (x.title || '(قيد الاقتراح)') + (x.version > 1 ? ' — إصدار ' + x.version : '') }), stBadge(x)]), h('small', { text: fullOf(x.agentId) + ' · ' + x.kindAr + ' · ' + dayTime(x.createdAt) })])); });
        }
        [q, selA, selS, selE].forEach(function (el) { el.addEventListener(el === q ? 'input' : 'change', paint); }); paint();
      });
    }
    function workDetail(id) {
      var w = W(), x = Lab.byId(w, id); if (!x) return; var kids = [];
      kids.push(h('h3', { style: 'margin:0 0 6px', text: (x.title || '(قيد الاقتراح)') + (x.version > 1 ? ' — إصدار ' + x.version : '') }));
      kids.push(h('div', { style: 'margin-bottom:6px;line-height:1.6', text: x.description || 'لم يُقترح موضوع بعد.' }));
      [['الوكيل', fullOf(x.agentId) + ' — ' + x.specialty], ['النوع', x.kindAr + (x.field ? ' · ' + x.field : '')], ['الحالة', (Lab.STATUS_AR[x.status] || x.status) + ' · المرحلة: ' + x.stage + ' · ' + Math.round(x.progress * 100) + '٪'],
        ['حالة المنتج', Lab.STATE_AR[x.productState] || x.productState], ['بدأ', dayTime(x.startedAt)], ['انتهى', x.finishedAt != null ? dayTime(x.finishedAt) : '—'],
        ['التشابه مع أعماله', x.similarity ? x.similarity.decision + ' (' + x.similarity.score + ')' + (x.similarity.differsFrom ? ' — ' + x.similarity.differsFrom : '') : '—'],
        ['المراجعة', x.review ? 'درجة ' + Math.round(x.review.score * 100) + '٪' + (x.review.notes.length ? ' — ' + x.review.notes.join('، ') : '') : '—'],
        ['مصدر المحتوى', x.origin || '—']].concat(x.serverProductId ? [['الخادم الدائم', (x.origin === 'server' ? 'أُنتج على الخادم' : 'مزامَن مع الخادم') + (x.evidenceLevel ? ' · مستوى الدليل: ' + ({ literature_review: 'مراجعة أدبية', draft: 'مسودة' }[x.evidenceLevel] || x.evidenceLevel) : '')]] : (x.uploadError ? [['الخادم الدائم', 'لم يُرسل بعد: ' + x.uploadError]] : [])).forEach(function (p) { kids.push(kv(p[0], p[1])); });
      if (x.apk) kids.push(kv('APK', x.apk.built ? 'مبني' : 'غير مبني — ' + x.apk.reason));
      if (x.notes) kids.push(h('small', { style: 'display:block;opacity:.75;margin:4px 0', text: x.notes }));
      var sg = h('div', { style: 'margin-top:6px' }, [h('b', { text: 'المصادر (' + ({ none: 'لم تُجمع', unverified: 'غير متحقق منها', partly_verified: 'بعضها متحقق', verified: 'متحقق من وجودها' }[x.sourcesStatus] || x.sourcesStatus) + ')' })]);
      if (!x.sources.length) sg.appendChild(h('small', { style: 'display:block;opacity:.7', text: x.status === 'done' ? 'لا مصادر موثقة: يُعامل العمل كمسودة غير موثقة.' : 'لم تُجمع بعد.' }));
      x.sources.forEach(function (s) { sg.appendChild(h('small', { style: 'display:block;opacity:.85;margin-top:2px', text: '• ' + s.title + (s.author ? ' — ' + s.author : '') + (s.publishedAt ? ' (' + s.publishedAt + ')' : '') + ' · ' + s.url + ' · اطّلع: ' + (s.accessedAt || '—') + ' · ' + (s.verified ? 'موجود فعلاً' : 'غير متحقق') })); }); kids.push(sg);
      if (x.lessons && x.lessons.length) kids.push(h('div', { style: 'margin-top:6px' }, [h('b', { text: 'الدروس المستفادة' })].concat(x.lessons.map(function (l) { return h('small', { style: 'display:block', text: '• ' + l }); }))));
      var vs = Lab.versionsOf(w, x.id); if (vs.length > 1) kids.push(h('div', { style: 'margin-top:6px' }, [h('b', { text: 'الإصدارات (كلها محفوظة)' })].concat(vs.map(function (o) { return h('button', { class: 'chip', text: 'v' + o.version + (o.id === x.id ? ' ◀' : ''), on: { click: function () { workDetail(o.id); } } }); }))));
      var files = x.files && x.files.length ? x.files : (x.file ? [x.file] : []);
      var fr = h('div', { class: 'row', style: 'margin-top:8px' });
      files.forEach(function (f) { fr.appendChild(h('button', { class: 'b on', text: '📄 فتح ' + f.ext.toUpperCase() + (f.role && f.role !== 'main' ? ' (' + f.role + ')' : '') + ' · ' + sizeAr(f.size), on: { click: function () { if (f.path) bridge('libopen:' + f.path); else if (x.serverProductId) { bridge('srvfile:' + JSON.stringify({ productId: x.serverProductId, name: f.name, sha256: f.sha256, ext: f.ext, size: f.size })); notify('جارٍ تنزيل الملف من الخادم والتحقق من سلامته (SHA-256)…'); } } } })); });
      if (!files.length) fr.appendChild(h('small', { style: 'opacity:.7', text: 'لا ملف بعد — يظهر زر الفتح فقط بعد إنشاء ملف صالح والتحقق منه.' }));
      kids.push(fr);
      var ctl = h('div', { class: 'row' });
      if (x.status !== 'done' && x.status !== 'stopped' && x.status !== 'failed') ctl.appendChild(h('button', { class: 'b red', text: 'إيقاف المشروع', on: { click: function () { Lab.stop(w, x.id); hideModal(); showLibrary(); } } }));
      if (x.status === 'stopped' || x.status === 'failed') ctl.appendChild(h('button', { class: 'b', text: 'استئناف من آخر مرحلة', on: { click: function () { var ok = Lab.resume(w, x.id); hideModal(); if (!ok) notify('لا يمكن الاستئناف: لدى الوكيل مشروع نشط آخر.'); else showLibrary(); } } }));
      ctl.appendChild(h('button', { class: 'b', text: 'إغلاق', on: { click: hideModal } })); kids.push(ctl);
      showModal(kids);
    }

    function notify(t) { showModal([h('div', { style: 'line-height:1.6', text: t }), h('div', { class: 'row' }, [h('button', { class: 'b', text: 'حسناً', on: { click: hideModal } })])]); }
    return { notify: notify, open: openPanel, close: close, isOpen: function () { return open; }, showAgent: function (id, tab) { if (!open) { open = true; root.style.display = 'flex'; } showAgent(id, tab || 'id'); } };
  }
  return { create: create, svgAvatar: svgAvatar, cardModel: cardModel, dateEn: dateEn };
});
