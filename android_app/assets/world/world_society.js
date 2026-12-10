/* eslint-disable */
/**
 * world_society.js — منطق المجتمع الافتراضي (بيانات + قواعد، بلا رسم):
 *   Mind    : عقل الوكيل (تسجيل/تمييز/استرجاع/إجابة/إدارة) فوق سجله هو فقط.
 *   Uni     : الجامعة (منهج، دروس، اختبارات، ترقّي، سجلات).
 *   Market  : السوق (محلات، مخزون، شراء، ميزانية، سجلات).
 *   Match   : مباراة 5×5 مدتها دقيقتان (120 ثانية) فعليتان (محاكاة + سجلات).
 *   Society : سجلات المجتمع المشتركة + ترقية سجلات الوكلاء القديمة.
 *
 * صدق مهم: لا شيء هنا يدرّب أوزان نموذج عصبي. "التعلم" = تسجيل ذكريات ومعارف
 * ومهارات مع مصدرها وتاريخها ثم استرجاعها بالكلمات المفتاحية. "اتخاذ القرار"
 * قواعد وأوزان تتأثر بما في السجل. الإجابات في لوحة الوكلاء مبنية بقوالب من
 * عناصر الذاكرة الفعلية، وإن لم يوجد شيء تقول إنه لا يتذكر ولا تخترع.
 *
 * العزل: كل دالة تكتب في سجل (rec) واحد تُمرَّر إليها. لا تنتقل ذكرى خاصة بين
 * وكيلين؛ المشترك فقط ما وُسم public وما يُكتب في society (سجلات عامة).
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory(require('./world_curriculum.js'));
  else root.WorldSociety = factory(root.WorldCurriculum);
})(typeof self !== 'undefined' ? self : this, function (C) {
  'use strict';

  var CAP = { memory: 400, knowledge: 500, experience: 300, word: 600, skillLog: 30, uniLog: 4000, marketLog: 3000, matches: 2000, relLog: 200 };

  /* ---------------------------------------------------------------- utils */
  function clamp(v, a, b) { return v < a ? a : v > b ? b : v; }
  function clone(o) { return JSON.parse(JSON.stringify(o)); }
  function round(v, p) { var m = Math.pow(10, p || 0); return Math.round(v * m) / m; }
  function mkRng(seed) { var a = (seed | 0) || 12345; return function () { a = (a + 0x6D2B79F5) | 0; var t = Math.imul(a ^ (a >>> 15), 1 | a); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }
  function hashStr(s) { var h = 2166136261; s = String(s); for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); } return h | 0; }
  function nowIso() { try { return new Date().toISOString(); } catch (e) { return ''; } }
  function pick(rnd, arr) { return arr[Math.floor(rnd() * arr.length) % arr.length]; }
  function shuffle(rnd, arr) { var a = arr.slice(); for (var i = a.length - 1; i > 0; i--) { var j = Math.floor(rnd() * (i + 1)); var t = a[i]; a[i] = a[j]; a[j] = t; } return a; }

  // تطبيع عربي للبحث: بلا تشكيل، توحيد الألف والياء والتاء المربوطة، بلا «ال» التعريف.
  function norm(s) {
    s = String(s == null ? '' : s).toLowerCase()
      .replace(/[\u064B-\u0652\u0640]/g, '').replace(/[إأآٱ]/g, 'ا').replace(/ى/g, 'ي').replace(/ة/g, 'ه').replace(/ؤ/g, 'و').replace(/ئ/g, 'ي')
      .replace(/[^\u0621-\u064Aa-z0-9\s]/g, ' ');
    return s.replace(/\s+/g, ' ').trim();
  }
  var STOP = {}; ('في من على الى عن ما ماذا هل كان كنت انت انا هو هي هذا هذه ذلك لم لا نعم و او ثم كل مع بين الذي التي اي كيف لماذا متي اين قد كم لقد اليوم').split(' ').forEach(function (w) { STOP[w] = 1; });
  function stem(w) { if (w.length > 4 && w.indexOf('ال') === 0) w = w.slice(2); if (w.length > 4 && /^[وفبلك]/.test(w) && w.indexOf('ال') === 1) w = w.slice(3); return w; }
  function tokens(s) { return norm(s).split(' ').map(stem).filter(function (w) { return w.length > 1 && !STOP[w]; }); }

  function dayOf(minutes) { return Math.floor(minutes / 1440); }
  function clockStr(minutes) { var h = Math.floor((minutes % 1440) / 60), m = Math.floor(minutes % 60); return (h < 10 ? '0' : '') + h + ':' + (m < 10 ? '0' : '') + m; }

  /* ===================================================================== */
  /*                                  MIND                                 */
  /* ===================================================================== */
  var KIND_IMPORTANCE = { visit: 0.3, meet: 0.45, chat: 0.5, discovery: 0.55, lesson: 0.6, exam: 0.75, match: 0.85, purchase: 0.5, work: 0.5, goal: 0.7, milestone: 0.9, interest: 0.6 };
  var MEMORY_THRESHOLD = 0.4; // ما دونها يُعدّ حدثاً عابراً: لا يُحفظ ذكرى.

  function ensureMind(rec) {
    var m = rec.mind;
    if (!m || typeof m !== 'object') m = rec.mind = {};
    m.v = 1; m.seq = m.seq || 0; m.skipped = m.skipped || 0; m.deleted = m.deleted || []; m.dayVisits = m.dayVisits || {};
    rec.memory = rec.memory || { source: 'local', private: [] };
    rec.memory.private = rec.memory.private || [];
    rec.knowledge = rec.knowledge || []; rec.experiences = rec.experiences || []; rec.skills = rec.skills || [];
    rec.words = rec.words || [];
    return m;
  }
  function nextId(rec, p) { var m = ensureMind(rec); m.seq++; return p + m.seq; }
  function source(type, ref, extra) { var s = { type: type, ref: ref == null ? null : String(ref) }; if (extra) for (var k in extra) s[k] = extra[k]; return s; }

  function emit(world, rec, op, kind, item) {
    if (world && world._emit) world._emit('mind', { id: rec.id, op: op, kind: kind, item: item });
  }
  function capList(list, cap) { while (list.length > cap) { // أقل العناصر أهمية وأقدمها يُسقط أولاً (لا الدروس/المباريات المهمة)
      var wi = 0, ws = 1e9; for (var i = 0; i < list.length; i++) { var sc = (list[i].importance || 0.4) * 1000 + (list[i].t || 0) / 1e6; if (sc < ws) { ws = sc; wi = i; } }
      list.splice(wi, 1); } }

  var Mind = {
    ensure: ensureMind,

    /** يسجّل حدثاً: يقرر هل هو ذكرى (مهم) أم يبقى حدثاً عابراً في سجل النشاط فقط. */
    remember: function (world, rec, ev) {
      ensureMind(rec);
      var imp = ev.importance != null ? ev.importance : (KIND_IMPORTANCE[ev.kind] || 0.4);
      var t = ev.t != null ? ev.t : (world ? world.clock.minutes : 0);
      if (imp < MEMORY_THRESHOLD) { rec.mind.skipped++; return null; }
      var key = ev.key || (ev.kind + ':' + (ev.place || '') + ':' + norm(ev.text).slice(0, 40));
      // لا تكرار لنفس الذكرى في اليوم نفسه
      var list = rec.memory.private, d = dayOf(t);
      for (var i = list.length - 1; i >= 0 && i > list.length - 40; i--) if (list[i].key === key && list[i].day === d) return null;
      var it = { id: nextId(rec, 'm'), kind: ev.kind, text: ev.text, place: ev.place || null, with: ev.with || [], t: round(t, 1), day: d, at: nowIso(),
        importance: round(imp, 2), tags: ev.tags || [], source: ev.source || source('world_event', null), links: ev.links || [], key: key, status: 'active' };
      list.push(it); capList(list, CAP.memory);
      emit(world, rec, 'add', 'memory', it);
      return it;
    },
    learnFact: function (world, rec, f) {
      ensureMind(rec);
      var tn = norm(f.topic), exists = null;
      rec.knowledge.forEach(function (k) { if (norm(k.topic) === tn && norm(k.text) === norm(f.text)) exists = k; });
      if (exists) { exists.seen = (exists.seen || 1) + 1; exists.lastSeenAt = nowIso(); return exists; }
      var t = world ? world.clock.minutes : 0;
      var it = { id: nextId(rec, 'k'), topic: f.topic, text: f.text, public: !!f.public, from: f.from || 'self', learnedAt: round(t, 1), at: nowIso(), day: dayOf(t),
        source: f.source || source('world_event', null), trust: f.trust || 'experienced', links: f.links || [], status: 'active', seen: 1 };
      rec.knowledge.push(it); capList(rec.knowledge, CAP.knowledge);
      emit(world, rec, 'add', 'knowledge', it);
      return it;
    },
    learnWord: function (world, rec, w, def, src) {
      ensureMind(rec);
      var n = norm(w);
      for (var i = 0; i < rec.words.length; i++) if (norm(rec.words[i].w) === n) { rec.words[i].uses = (rec.words[i].uses || 1) + 1; return rec.words[i]; }
      var t = world ? world.clock.minutes : 0;
      var it = { id: nextId(rec, 'w'), w: w, def: def || '', t: round(t, 1), at: nowIso(), source: src || source('world_event', null), uses: 1, status: 'active' };
      rec.words.push(it); capList(rec.words, CAP.word);
      emit(world, rec, 'add', 'word', it);
      return it;
    },
    addExperience: function (world, rec, e) {
      ensureMind(rec);
      var t = world ? world.clock.minutes : 0;
      var it = { id: nextId(rec, 'e'), t: round(t, 1), day: dayOf(t), at: nowIso(), type: e.type, text: e.text, place: e.place || null, outcome: e.outcome || 'neutral',
        lesson: e.lesson || null, source: e.source || source('world_event', null), links: e.links || [], importance: e.importance != null ? e.importance : 0.5, status: 'active' };
      rec.experiences.push(it); capList(rec.experiences, CAP.experience);
      emit(world, rec, 'add', 'experience', it);
      return it;
    },
    skill: function (rec, id) {
      ensureMind(rec);
      for (var i = 0; i < rec.skills.length; i++) if (rec.skills[i].id === id) return rec.skills[i];
      var s = { id: id, level: 0.05, log: [] }; rec.skills.push(s); return s;
    },
    trainSkill: function (world, rec, id, delta, src, why) {
      var s = Mind.skill(rec, id), before = s.level;
      s.level = round(clamp(s.level + delta, 0, 1), 3);
      s.log = s.log || [];
      s.log.push({ t: world ? round(world.clock.minutes, 1) : 0, at: nowIso(), delta: round(s.level - before, 3), source: src || null, why: why || '' });
      while (s.log.length > CAP.skillLog) s.log.shift();
      emit(world, rec, 'update', 'skill', s);
      return s;
    },
    link: function (a, b) { if (!a || !b) return; a.links = a.links || []; b.links = b.links || []; if (a.links.indexOf(b.id) < 0) a.links.push(b.id); if (b.links.indexOf(a.id) < 0) b.links.push(a.id); },

    /** كل عناصر العقل في قائمة موحدة للعرض والبحث (قراءة فقط، من السجل نفسه). */
    all: function (rec, opts) {
      ensureMind(rec); opts = opts || {};
      var out = [];
      rec.memory.private.forEach(function (x) { if (typeof x === 'object') out.push({ cat: 'memory', item: x }); });
      rec.knowledge.forEach(function (x) { out.push({ cat: 'knowledge', item: x }); });
      rec.experiences.forEach(function (x) { out.push({ cat: 'experience', item: x }); });
      rec.words.forEach(function (x) { out.push({ cat: 'word', item: x }); });
      rec.skills.forEach(function (x) { out.push({ cat: 'skill', item: x }); });
      if (!opts.includeDisabled) out = out.filter(function (e) { return e.item.status !== 'disabled'; });
      return out;
    },
    textOf: function (e) {
      var it = e.item;
      if (e.cat === 'word') return it.w + ' ' + it.def;
      if (e.cat === 'skill') return it.id + ' مهارة';
      if (e.cat === 'knowledge') return (it.topic || '') + ' ' + (it.text || '');
      return (it.text || '') + ' ' + (it.place || '') + ' ' + (it.tags || []).join(' ');
    },
    /** استرجاع بالكلمات المفتاحية + الأهمية + الحداثة. يُرجع عناصر حقيقية فقط. */
    recall: function (rec, query, opts) {
      opts = opts || {};
      var q = tokens(query), res = [], now = opts.now || 0;
      if (!q.length) return res;
      Mind.all(rec).forEach(function (e) {
        var tt = tokens(Mind.textOf(e)), hit = 0;
        q.forEach(function (w) { for (var i = 0; i < tt.length; i++) { if (tt[i] === w || (w.length > 3 && (tt[i].indexOf(w) === 0 || w.indexOf(tt[i]) === 0 && tt[i].length > 3))) { hit++; break; } } });
        if (!hit) return;
        var imp = e.item.importance != null ? e.item.importance : 0.5;
        var tm = e.item.t != null ? e.item.t : e.item.learnedAt || 0;
        var rec_ = now && tm ? 1 / (1 + Math.max(0, now - tm) / 2880) : 0.3;
        res.push({ cat: e.cat, item: e.item, score: hit / q.length * 2 + imp * 0.6 + rec_ * 0.4 });
      });
      res.sort(function (a, b) { return b.score - a.score; });
      return res.slice(0, opts.k || 6);
    },

    /** إدارة العناصر: disable/enable (تراجعيّ) أو delete (نهائي مع شاهد حذف). */
    manage: function (world, rec, itemId, op) {
      ensureMind(rec);
      var lists = [rec.memory.private, rec.knowledge, rec.experiences, rec.words, rec.skills];
      for (var li = 0; li < lists.length; li++) {
        var L = lists[li];
        for (var i = 0; i < L.length; i++) {
          if (L[i] && L[i].id === itemId) {
            if (op === 'disable') { L[i].status = 'disabled'; emit(world, rec, 'disable', 'item', { id: itemId }); return true; }
            if (op === 'enable') { L[i].status = 'active'; emit(world, rec, 'enable', 'item', { id: itemId }); return true; }
            if (op === 'delete') {
              L.splice(i, 1); rec.mind.deleted.push({ id: itemId, at: nowIso() });
              while (rec.mind.deleted.length > 500) rec.mind.deleted.shift();
              emit(world, rec, 'delete', 'item', { id: itemId }); return true;
            }
            return false;
          }
        }
      }
      return false;
    },
    find: function (rec, itemId) {
      var all = Mind.all(rec, { includeDisabled: true });
      for (var i = 0; i < all.length; i++) if (all[i].item.id === itemId) return all[i];
      return null;
    },

    /** مكان يُزار: ذكرى واحدة لكل مكان في اليوم (الزيارة العابرة المتكررة لا تُحفظ). */
    visit: function (world, rec, placeId, placeAr) {
      var m = ensureMind(rec), d = dayOf(world.clock.minutes), k = d + ':' + placeId;
      if (m.dayVisits[k]) return null;
      Object.keys(m.dayVisits).forEach(function (x) { if (parseInt(x, 10) < d - 1) delete m.dayVisits[x]; });
      m.dayVisits[k] = 1;
      return Mind.remember(world, rec, { kind: 'visit', importance: 0.45, place: placeId, text: 'زرت ' + placeAr + ' في اليوم ' + (d + 1) + ' الساعة ' + clockStr(world.clock.minutes) + '.', key: 'visit:' + placeId, source: source('world_event', 'visit:' + placeId) });
    },

    /* --------------------------------------------------------- الإجابة */
    INTENTS: [
      ['identity', ['اسمك', 'من انت', 'عمرك', 'كم عمرك', 'مهنتك', 'تعمل', 'وظيفتك', 'تخصصك', 'لقبك']],
      ['today', ['اليوم', 'فعلت', 'صباح', 'مساء']],
      ['match', ['مباراه', 'مباريات', 'لعبت', 'فاز', 'فزت', 'خسرت', 'هدف', 'ملعب', 'فريقك', 'فريق', 'كره']],
      ['uni', ['جامعه', 'درست', 'تدرس', 'درس', 'دروس', 'محاضره', 'اختبار', 'امتحان', 'ماده', 'سنه', 'تخصص', 'علامه', 'نتيجه الاختبار']],
      ['market', ['سوق', 'اشتريت', 'تشتري', 'سعر', 'اسعار', 'محل', 'تسوق', 'ميزانيه', 'مال', 'رصيد', 'منتج']],
      ['dream', ['تحلم', 'حلم', 'احلام', 'تصبح', 'طموح', 'مستقبل', 'اهداف', 'تتمني', 'هدفك']],
      ['people', ['قابلت', 'صديق', 'اصدقاء', 'تعرف', 'علاقه', 'جيران', 'تحدثت']],
      ['skills', ['مهاره', 'مهارات', 'تتقن', 'تجيد']],
      ['words', ['كلمات', 'كلمه', 'مفردات']]
    ],
    intentOf: function (q) {
      var nq = norm(q), tq = tokens(q), best = null, bs = 0;
      Mind.INTENTS.forEach(function (it) {
        var sc = 0;
        it[1].forEach(function (w) {
          var nw = norm(w);
          if (nw.indexOf(' ') >= 0) { if (nq.indexOf(nw) >= 0) sc += 3; return; }
          var sw = stem(nw);
          for (var i = 0; i < tq.length; i++) if (tq[i] === sw || (sw.length >= 4 && tq[i].indexOf(sw) === 0)) { sc += 2; break; }
        });
        if (sc > bs) { bs = sc; best = it[0]; }
      });
      return best;
    },
    ago: function (world, t) { var d = dayOf(world.clock.minutes) - dayOf(t); return d <= 0 ? 'اليوم' : d === 1 ? 'أمس' : 'قبل ' + d + ' أيام'; },

    /** إجابة من الذاكرة الفعلية فقط. لا اختلاق: إن لم يوجد شيء يقول ذلك صراحة. */
    answer: function (world, rec, question) {
      ensureMind(rec);
      var intent = Mind.intentOf(question), used = [], lines = [];
      var name = rec.identity.nameAr, now = world ? world.clock.minutes : 0;
      function useItems(arr) { arr.forEach(function (x) { if (x && x.id) used.push(x.id); }); }
      var P = rec.profile || {};
      if (intent === 'identity') {
        lines.push('أنا ' + name + (P.surname ? ' ' + P.surname : '') + (P.age ? '، عمري ' + P.age + ' سنة' : '') + (P.profession ? '، ومهنتي ' + P.profession : '') + (P.specialty ? ' (تخصصي: ' + P.specialty + ')' : '') + '.');
        if (P.interests && P.interests.length) lines.push('أحب: ' + P.interests.join('، ') + '.');
        lines.push('أعيش في عالم افتراضي، وكل ما أحكيه هنا عشته داخل هذا العالم.');
      } else if (intent === 'today') {
        var d = dayOf(now), mems = rec.memory.private.filter(function (x) { return x.day === d && x.status !== 'disabled'; });
        var log = (rec.activityLog || []).filter(function (x) { return dayOf(x.t) === d && x.k === 'activity'; });
        if (mems.length) { lines.push('اليوم (اليوم ' + (d + 1) + ' في عالمي) أتذكر:'); mems.slice(-5).forEach(function (m) { lines.push('• ' + m.text); }); useItems(mems.slice(-5)); }
        else if (log.length) { lines.push('لم يحدث اليوم ما يستحق أن أحفظه كذكرى، لكني كنت أمارس أنشطتي المعتادة (' + log.length + ' نشاطاً).'); }
        else lines.push('بدأ يومي للتو ولا أتذكر شيئاً مهماً حتى الآن.');
      } else if (intent === 'match') {
        var ms = (rec.sport && rec.sport.matches) || [];
        if (!ms.length) lines.push('لم ألعب أي مباراة بعد في عالمي.');
        else {
          var s = rec.sport.stats, last = ms[ms.length - 1];
          lines.push('آخر مباراة لعبتها رقم ' + last.no + ' (' + Mind.ago(world, last.t) + '): فريقي «' + last.teamName + '» ' + (last.result === 'W' ? 'فاز' : last.result === 'L' ? 'خسر' : 'تعادل') + ' ' + last.gf + '–' + last.ga + ' أمام «' + last.oppName + '»، و' + (last.goals ? 'سجلت ' : '') + goalsAr(last.goals) + '.');
          lines.push('إجمالاً لعبت ' + s.played + ' مباراة: فزت ' + s.won + '، تعادلت ' + s.drawn + '، خسرت ' + s.lost + '، وسجلت في المجموع ' + s.goals + ' من الأهداف.');
          used.push('match:' + last.no);
        }
      } else if (intent === 'uni') {
        var u = rec.univ;
        if (!u) lines.push('لم أبدأ الدراسة بعد.');
        else {
          var st = Uni.status(rec);
          lines.push('أدرس ' + (P.specialty || '') + ' في السنة ' + u.year + '، الفصل ' + u.semester + '.' + (st.subjectName ? ' مادتي الحالية: ' + st.subjectName + '.' : ''));
          var lessons = rec.memory.private.filter(function (x) { return (x.kind === 'lesson' || x.kind === 'exam') && x.status !== 'disabled'; }).slice(-3);
          lessons.forEach(function (m) { lines.push('• ' + m.text); }); useItems(lessons);
          if (st.done) lines.push('أنهيت ' + st.done + ' درساً من ' + st.total + ' في هذا الفصل.');
          if (!lessons.length) lines.push('لم أحضر درساً مكتملاً بعد.');
        }
      } else if (intent === 'market') {
        var ps = rec.memory.private.filter(function (x) { return x.kind === 'purchase' && x.status !== 'disabled'; }).slice(-4);
        if (rec.wallet) lines.push('رصيدي الافتراضي الآن ' + round(rec.wallet.balance, 1) + ' عملة.');
        if (ps.length) { lines.push('من تجاربي في السوق:'); ps.forEach(function (m) { lines.push('• ' + m.text); }); useItems(ps); }
        else lines.push('لم أشترِ شيئاً من السوق بعد.');
        var pk = rec.knowledge.filter(function (k) { return k.source && k.source.type === 'market' && k.status !== 'disabled'; }).slice(-3);
        if (pk.length) { lines.push('ومما عرفته عن الأسعار:'); pk.forEach(function (k) { lines.push('• ' + k.text); }); useItems(pk); }
      } else if (intent === 'dream') {
        var dr = rec.dreams || [];
        if (dr.length) lines.push('أحلم بأن: ' + dr.map(function (x) { return x.text; }).join('، وأيضاً ') + '.');
        (rec.goals || []).slice(0, 3).forEach(function (g) { lines.push('• هدفي «' + g.text + '» وصلت فيه إلى ' + Math.round((g.progress || 0) * 100) + '%.'); });
        if (!dr.length && !(rec.goals || []).length) lines.push('لم أحدد أحلاماً بعد.');
      } else if (intent === 'people') {
        var rl = rec.relations || {}, ks = Object.keys(rl);
        if (!ks.length) lines.push('لم أتعرف على أحد بعد.');
        else {
          ks.sort(function (a, b) { return (rl[b].affinity || 0) - (rl[a].affinity || 0); });
          lines.push('أكثر من أرتاح لهم: ' + ks.slice(0, 3).map(function (k) { var o = world && world.byId[k]; return o ? o.rec.identity.nameAr : k; }).join('، ') + '.');
        }
        var mm = rec.memory.private.filter(function (x) { return x.kind === 'meet' || x.kind === 'chat'; }).slice(-3);
        mm.forEach(function (m) { lines.push('• ' + m.text); }); useItems(mm);
      } else if (intent === 'skills') {
        var sk = rec.skills.filter(function (x) { return x.level > 0.06; }).sort(function (a, b) { return b.level - a.level; }).slice(0, 4);
        if (sk.length) lines.push('مهاراتي: ' + sk.map(function (x) { return (SKILL_AR[x.id] || x.id) + ' (' + Math.round(x.level * 100) + '%)'; }).join('، ') + '.');
        else lines.push('لم أكتسب مهارات تُذكر بعد.');
      } else if (intent === 'words') {
        var ws = rec.words.filter(function (w) { return w.status !== 'disabled'; }).slice(-5);
        if (ws.length) { lines.push('من الكلمات التي تعلمتها مؤخراً:'); ws.forEach(function (w) { lines.push('• ' + w.w + ': ' + w.def); }); useItems(ws); } else lines.push('لم أتعلم كلمات جديدة بعد.');
      }
      if (!lines.length || (intent && !used.length && intent !== 'identity' && intent !== 'dream' && intent !== 'match' && intent !== 'uni' && intent !== 'market' && intent !== 'skills' && intent !== 'people' && intent !== 'words' && intent !== 'today')) {
        lines = [];
      }
      if (!lines.length) {
        var hits = Mind.recall(rec, question, { k: 4, now: now });
        if (hits.length) {
          lines.push('هذا ما أتذكره عن ذلك:');
          hits.forEach(function (h) { var it = h.item; lines.push('• ' + (h.cat === 'knowledge' ? it.topic + ': ' + it.text : h.cat === 'word' ? it.w + ': ' + it.def : h.cat === 'skill' ? 'مهارة ' + (SKILL_AR[it.id] || it.id) : it.text)); used.push(it.id); });
        } else {
          lines.push('لا أتذكر شيئاً عن ذلك في حياتي هنا، فلا أريد أن أختلق إجابة.');
        }
      }
      return { text: lines.join('\n'), used: used, intent: intent, source: 'memory' };
    }
  };
  function goalsAr(n) { return n === 0 ? 'ولم أسجل' : n === 1 ? 'هدفاً واحداً' : n === 2 ? 'هدفين' : n <= 10 ? n + ' أهداف' : n + ' هدفاً'; }
  var SKILL_AR = { football: 'كرة القدم', fitness: 'اللياقة', reading: 'القراءة', math: 'الرياضيات', trading: 'التجارة', negotiation: 'التفاوض', drawing: 'الرسم', observation: 'الملاحظة', cooking: 'الطبخ', patience: 'الصبر', conversation: 'المحادثة', humor: 'الدعابة', navigation: 'التنقل والخرائط', science: 'العلوم', analysis: 'التحليل', gaming: 'الألعاب', learning: 'التعلّم', programming: 'البرمجة', finance: 'المالية الرقمية', appdev: 'تطوير التطبيقات', writing: 'الكتابة والتأليف', security: 'الأمن السيبراني', entrepreneurship: 'ريادة الأعمال' };

  /* ===================================================================== */
  /*                               UNIVERSITY                              */
  /* ===================================================================== */
  var YEAR_AR = ['', 'الأولى', 'الثانية', 'الثالثة', 'الرابعة'];
  var Uni = {
    PASS_LESSON: 0.67, PASS_EXAM: 0.6, YEARS: 4,

    ensure: function (rec) {
      var P = rec.profile || {};
      var u = rec.univ;
      if (!u || typeof u !== 'object') u = rec.univ = {};
      u.major = u.major || P.major || 'ai'; u.year = u.year || 1; u.semester = u.semester || 1;
      u.subj = u.subj || {}; u.history = u.history || []; u.certs = u.certs || []; u.graduated = !!u.graduated;
      return u;
    },
    major: function (rec) { return C.MAJORS[Uni.ensure(rec).major]; },
    subjectId: function (major, y, i) { return major + '.y' + y + '.s' + i; },
    subjectsOf: function (rec, society, year, sem) {
      var u = Uni.ensure(rec), M = C.MAJORS[u.major], out = [];
      if (year === 1) { M.y1[sem - 1].forEach(function (s) { out.push({ id: s.id, name: s.name, lessons: s.lessons, waiting: false }); }); return out; }
      var names = (M.later[year - 2] || []).slice((sem - 1) * 2, (sem - 1) * 2 + 2);
      names.forEach(function (n, i) {
        var idx = (sem - 1) * 2 + i, id = Uni.subjectId(u.major, year, idx), imported = (society.lessons && society.lessons[id]) || [];
        var adv = C.advSubject ? C.advSubject(u.major, year, idx) : null;   // دروس مُعدَّة داخل التطبيق (curated) تسبق المستورد وتُكمَّل به
        var ls = adv ? adv.lessons.map(function (l, k) { return { id: id + '.C' + (k + 1), title: l.title, text: l.text, terms: l.terms, trust: 'curated' }; }).concat(imported) : imported;
        out.push({ id: id, name: n, lessons: ls, waiting: !ls.length });
      });
      return out;
    },
    sstate: function (rec, sid) { var u = Uni.ensure(rec); return u.subj[sid] || (u.subj[sid] = { best: {}, attempts: {}, passed: {}, exam: null, state: 'open' }); },
    subjectMastery: function (rec, sub) {
      var st = Uni.sstate(rec, sub.id), n = sub.lessons.length; if (!n) return 0;
      var s = 0; sub.lessons.forEach(function (l) { s += st.best[l.id] || 0; });
      var lm = s / n; return round(st.exam ? lm * 0.5 + st.exam.score * 0.5 : lm * 0.5, 2);
    },
    /** المهمة التالية للوكيل (درس / اختبار / انتظار محتوى) أو null إذا تخرّج. */
    nextTask: function (rec, society) {
      var u = Uni.ensure(rec);
      for (var guard = 0; guard < 3; guard++) {
        if (u.graduated) return null;
        var subs = Uni.subjectsOf(rec, society, u.year, u.semester), waiting = null;
        for (var i = 0; i < subs.length; i++) {
          var sub = subs[i], st = Uni.sstate(rec, sub.id);
          if (sub.waiting) { waiting = waiting || sub; continue; }
          if (st.exam && st.exam.passed) continue;
          for (var j = 0; j < sub.lessons.length; j++) if (!st.passed[sub.lessons[j].id]) return { type: 'lesson', subject: sub, lesson: sub.lessons[j] };
          return { type: 'exam', subject: sub };
        }
        if (waiting) return { type: 'waiting', subject: waiting };
        Uni._promote(rec, society);
      }
      return null;
    },
    status: function (rec, society) {
      var u = Uni.ensure(rec), subs = Uni.subjectsOf(rec, society || { lessons: {} }, Math.min(u.year, 4), u.semester), done = 0, total = 0, cur = null;
      subs.forEach(function (s) { var st = Uni.sstate(rec, s.id); total += s.lessons.length; s.lessons.forEach(function (l) { if (st.passed[l.id]) done++; }); if (!cur && !(st.exam && st.exam.passed)) cur = s; });
      return { year: u.year, semester: u.semester, subjectName: cur ? cur.name : '', done: done, total: total, graduated: u.graduated };
    },
    progressFraction: function (rec, society) {
      var u = Uni.ensure(rec), per = 1 / (Uni.YEARS * 2), base = ((u.year - 1) * 2 + (u.semester - 1)) * per;
      if (u.graduated) return 1;
      var s = Uni.status(rec, society); return clamp(base + (s.total ? s.done / s.total : 0) * per, 0, 1);
    },
    _log: function (world, society, rec, type, data) {
      var e = { t: world ? round(world.clock.minutes, 1) : 0, at: nowIso(), agent: rec.id, type: type };
      for (var k in data) e[k] = data[k];
      society.univLog.push(e); while (society.univLog.length > CAP.uniLog) society.univLog.shift();
      rec.univ.history.push(e);
      return e;
    },
    _promote: function (rec, society, world) {
      var u = rec.univ, tag = 'السنة ' + YEAR_AR[u.year] + ' الفصل ' + u.semester;
      Uni._log(world, society, rec, 'semester_done', { year: u.year, semester: u.semester, label: tag });
      if (u.semester === 1) { u.semester = 2; return; }
      var cert = { id: 'cert_y' + u.year, label: 'شهادة إتمام السنة الجامعية ' + YEAR_AR[u.year], year: u.year, at: nowIso(), t: world ? round(world.clock.minutes, 1) : 0 };
      u.certs.push(cert); Uni._log(world, society, rec, 'certificate', { year: u.year, label: cert.label });
      if (world) Mind.remember(world, rec, { kind: 'milestone', importance: 0.95, text: 'حصلت على «' + cert.label + '» بعد إنهاء كل مواد السنة واختباراتها.', source: source('university', cert.id), key: cert.id });
      if (u.year >= Uni.YEARS) { u.graduated = true; u.certs.push({ id: 'cert_grad', label: 'شهادة التخرج في ' + C.MAJORS[u.major].name, year: 4, at: nowIso() }); return; }
      u.year++; u.semester = 1;
    },

    /* ------- الأسئلة: من مصطلحات الدرس (اختيار من متعدد) أو إكمال جملة للدروس المستوردة. */
    _pool: function (society, major) {
      var out = [];
      Object.keys(C.MAJORS).forEach(function (k) { C.MAJORS[k].y1.forEach(function (sem) { sem.forEach(function (s) { s.lessons.forEach(function (l) { l.terms.forEach(function (t) { out.push({ t: t[0], d: t[1] }); }); }); }); }); });
      return out;
    },
    makeQuestions: function (society, lesson, rnd) {
      var qs = [], pool = Uni._pool(society);
      function opts(correct, others) { var o = [correct]; shuffle(rnd, others).some(function (x) { if (o.indexOf(x) < 0) o.push(x); return o.length >= 4; }); return shuffle(rnd, o); }
      if (lesson.terms && lesson.terms.length) {
        lesson.terms.forEach(function (t) {
          var others = pool.filter(function (p) { return p.t !== t[0]; }).map(function (p) { return p.d; });
          qs.push({ q: 'ما معنى «' + t[0] + '»؟', correct: t[1], options: opts(t[1], others), term: t[0] });
        });
      } else {
        var sents = String(lesson.text || '').split(/[.!؟\n]/).map(function (s) { return s.trim(); }).filter(function (s) { return s.split(' ').length >= 5; });
        sents = shuffle(rnd, sents).slice(0, 3);
        var words = []; sents.forEach(function (s) { s.split(' ').forEach(function (w) { if (w.length >= 4) words.push(w); }); });
        sents.forEach(function (s) {
          var ws = s.split(' ').filter(function (w) { return w.length >= 4 && !STOP[norm(w)]; }); if (!ws.length) return;
          ws.sort(function (a, b) { return b.length - a.length; }); var c = ws[0];
          qs.push({ q: 'أكمل: ' + s.replace(c, '____'), correct: c, options: opts(c, words.filter(function (w) { return w !== c; })), term: null });
        });
      }
      return qs;
    },
    /** احتمال الإجابة الصحيحة: يعتمد على ما في عقل الوكيل فعلاً (هل المصطلح محفوظ ومفعّل؟) وعلى طباعه. */
    _pCorrect: function (rec, q, attempts, skillLevel) {
      var T = (rec.personality && rec.personality.traits) || {}, known = true;
      if (q.term) { known = false; rec.knowledge.forEach(function (k) { if (norm(k.topic) === norm(q.term) && k.status !== 'disabled') known = true; }); }
      if (!known) return 0.25;
      return clamp(0.42 + 0.28 * (T.discipline || 0.5) + 0.18 * (T.curiosity || 0.5) + 0.07 * attempts + 0.1 * skillLevel, 0.2, 0.97);
    },

    /** درس كامل: يدرس، يستخرج كلمات/معارف، يجيب، يُقيَّم، يُحفظ في العقل والسجلات. */
    doLesson: function (world, society, rec, task, rnd) {
      var u = Uni.ensure(rec), sub = task.subject, les = task.lesson, st = Uni.sstate(rec, sub.id);
      var trust = les.trust || 'imported', src = source('lesson', les.id, { subject: sub.id, subjectName: sub.name, url: les.url || null, trust: trust, fetchedAt: les.fetchedAt || null });
      (les.terms || []).forEach(function (t) {
        Mind.learnFact(world, rec, { topic: t[0], text: t[1], from: 'university', source: src, trust: trust, public: true });
        Mind.learnWord(world, rec, t[0], t[1], src);
      });
      if (!(les.terms || []).length) Mind.learnFact(world, rec, { topic: les.title, text: String(les.text || '').slice(0, 280), from: 'university', source: src, trust: trust });
      var attempts = st.attempts[les.id] || 0, sk = Mind.skill(rec, C.MAJORS[u.major].skill).level;
      var qs = Uni.makeQuestions(society, les, rnd), ok = 0, detail = [];
      qs.forEach(function (q) { var good = rnd() < Uni._pCorrect(rec, q, attempts, sk); if (good) ok++; detail.push({ q: q.q, correct: q.correct, answeredRight: good }); });
      var score = qs.length ? ok / qs.length : 0.5;
      st.attempts[les.id] = attempts + 1;
      st.best[les.id] = Math.max(st.best[les.id] || 0, round(score, 2));
      var passed = score >= Uni.PASS_LESSON; if (passed) st.passed[les.id] = true;
      var e = Uni._log(world, society, rec, 'lesson', { subject: sub.id, subjectName: sub.name, lesson: les.id, lessonTitle: les.title, score: round(score, 2), right: ok, total: qs.length, passed: passed, trust: trust, url: les.url || null, attempt: attempts + 1, quiz: detail });
      var m = Mind.remember(world, rec, { kind: passed ? 'lesson' : 'exam', importance: passed ? 0.62 : 0.68, place: 'univ',
        text: (passed ? 'درست «' + les.title + '» في مادة «' + sub.name + '» وأجبت ' + ok + ' من ' + qs.length + ' فنجحت.' : 'درست «' + les.title + '» في «' + sub.name + '» لكني أجبت ' + ok + ' من ' + qs.length + ' فقط وسأراجعه.'),
        source: src, key: 'lesson:' + les.id + ':' + (attempts + 1) });
      var ex = Mind.addExperience(world, rec, { type: 'study', text: (passed ? 'أتممت ' : 'لم أتقن ') + les.title, place: 'univ', outcome: passed ? 'success' : 'failure', lesson: passed ? 'المذاكرة المركزة تنفع' : 'أحتاج إعادة الدرس', source: src, importance: 0.55 });
      if (m) Mind.link(m, ex);
      Mind.trainSkill(world, rec, C.MAJORS[u.major].skill, 0.01 + 0.02 * score, src, 'درس ' + les.title);
      Mind.trainSkill(world, rec, 'learning', 0.004 + 0.006 * score, src, 'دراسة');
      return { kind: 'lesson', score: score, passed: passed, entry: e, memory: m };
    },
    doExam: function (world, society, rec, task, rnd) {
      var u = Uni.ensure(rec), sub = task.subject, st = Uni.sstate(rec, sub.id), n = 0, ok = 0, detail = [];
      var terms = []; sub.lessons.forEach(function (l) { (l.terms || []).forEach(function (t) { terms.push({ t: t[0], d: t[1], l: l.id }); }); });
      var qs = terms.length ? shuffle(rnd, terms).slice(0, 6).map(function (t) { return { term: t.t, l: t.l }; }) : shuffle(rnd, sub.lessons).slice(0, 4).map(function (l) { return { term: null, l: l.id }; });
      qs.forEach(function (q) {
        var mastery = st.best[q.l] || 0.3, known = true;
        if (q.term) { known = false; rec.knowledge.forEach(function (k) { if (norm(k.topic) === norm(q.term) && k.status !== 'disabled') known = true; }); }
        var p = known ? clamp(0.3 + 0.62 * mastery + 0.06 * ((rec.personality.traits || {}).discipline || 0.5), 0.2, 0.97) : 0.25;
        var good = rnd() < p; n++; if (good) ok++; detail.push({ term: q.term, lesson: q.l, right: good });
      });
      var score = n ? ok / n : 0, passed = score >= Uni.PASS_EXAM;
      st.exam = { score: round(score, 2), passed: passed, t: round(world.clock.minutes, 1), at: nowIso(), right: ok, total: n, tries: ((st.exam && st.exam.tries) || 0) + 1 };
      var src = source('exam', sub.id, { subjectName: sub.name });
      if (!passed) sub.lessons.forEach(function (l) { if ((st.best[l.id] || 0) < 0.8) st.passed[l.id] = false; }); // إعادة دراسة الضعيف
      var e = Uni._log(world, society, rec, 'exam', { subject: sub.id, subjectName: sub.name, score: st.exam.score, right: ok, total: n, passed: passed, tries: st.exam.tries, detail: detail });
      var m = Mind.remember(world, rec, { kind: 'exam', importance: 0.78, place: 'univ', text: 'أجريت اختبار مادة «' + sub.name + '»: ' + ok + ' من ' + n + (passed ? ' — نجحت.' : ' — لم أنجح وسأعيد دروس الضعف.'), source: src, key: 'exam:' + sub.id + ':' + st.exam.tries });
      Mind.addExperience(world, rec, { type: 'exam', text: 'اختبار ' + sub.name + ' ' + (passed ? 'نجاح' : 'رسوب'), place: 'univ', outcome: passed ? 'success' : 'failure', lesson: passed ? 'الدراسة المنتظمة تثمر' : 'يجب أن أراجع قبل الاختبار', source: src, importance: 0.7 });
      Mind.trainSkill(world, rec, C.MAJORS[u.major].skill, passed ? 0.02 : 0.006, src, 'اختبار');
      if (passed) { var next = Uni.nextTask(rec, society); /* يرقّي الفصل/السنة عند اكتمال المواد */ if (!next || next.type !== 'lesson' || next.subject.id !== sub.id) { /* no-op */ } }
      return { kind: 'exam', score: score, passed: passed, entry: e, memory: m };
    },
    /** تنفيذ المهمة التالية. يُرجع null إن لا توجد مهمة (تخرج/انتظار محتوى). */
    session: function (world, society, rec, rnd) {
      var t = Uni.nextTask(rec, society);
      if (!t) return null;
      if (t.type === 'waiting') return { kind: 'waiting', subject: t.subject };
      var out = t.type === 'lesson' ? Uni.doLesson(world, society, rec, t, rnd) : Uni.doExam(world, society, rec, t, rnd);
      Uni.nextTask(rec, society); // يُنجز أي ترقية معلّقة
      return out;
    },
    importLessons: function (society, payload) {
      society.lessons = society.lessons || {};
      var n = 0;
      (payload.items || []).forEach(function (it) {
        var sid = it.subject; if (!sid || !it.lessons) return;
        var list = society.lessons[sid] = society.lessons[sid] || [];
        it.lessons.forEach(function (l) {
          if (!l.text && !(l.terms && l.terms.length)) return;
          for (var i = 0; i < list.length; i++) if ((l.url && list[i].url === l.url) || list[i].title === l.title) return;
          list.push({ id: sid + '.I' + (list.length + 1), title: l.title, text: l.text || '', terms: l.terms || [], url: l.url || null, fetchedAt: l.fetchedAt || nowIso(), trust: l.trust || 'imported', provider: l.provider || payload.provider || null });
          n++;
        });
      });
      return n;
    },
    verifyLesson: function (society, lessonId) { // اعتماد يدوي من المستخدم فقط
      var ok = false;
      Object.keys(society.lessons || {}).forEach(function (sid) { society.lessons[sid].forEach(function (l) { if (l.id === lessonId) { l.trust = 'verified'; l.verifiedAt = nowIso(); ok = true; } }); });
      return ok;
    },
    /** بيانات سجلات الجامعة للعرض (من الحالة الفعلية). */
    registry: function (rec, society) {
      var u = Uni.ensure(rec), M = C.MAJORS[u.major], rows = [], st = Uni.status(rec, society);
      for (var y = 1; y <= Math.min(u.year, 4); y++) for (var s = 1; s <= 2; s++) {
        if (y === u.year && s > u.semester) continue;
        Uni.subjectsOf(rec, society, y, s).forEach(function (sub) {
          var ss = Uni.sstate(rec, sub.id), done = 0; sub.lessons.forEach(function (l) { if (ss.passed[l.id]) done++; });
          rows.push({ year: y, semester: s, id: sub.id, name: sub.name, lessons: sub.lessons.length, done: done, waiting: sub.waiting, exam: ss.exam, mastery: Uni.subjectMastery(rec, sub), passed: !!(ss.exam && ss.exam.passed) });
        });
      }
      return { major: M.name, year: u.year, yearLabel: 'السنة ' + (YEAR_AR[u.year] || u.year), semester: u.semester, level: u.graduated ? 'خريج' : 'السنة ' + YEAR_AR[u.year] + ' / الفصل ' + u.semester, subjects: rows, certs: u.certs, history: u.history, done: st.done, total: st.total, graduated: u.graduated, progress: round(Uni.progressFraction(rec, society), 3) };
    }
  };

  /* ===================================================================== */
  /*                                 MARKET                                */
  /* ===================================================================== */
  var FOOD_SHOPS = { veg: 1, fruit: 1, meat: 1, fish: 1, grain: 1, grocery: 1, bakery: 1, sweets: 1, drinks: 1 };
  var Market = {
    init: function (society) {
      var m = society.market;
      if (!m || !m.shops) m = society.market = { shops: {}, lastDay: -1 };
      C.SHOPS.forEach(function (s) {
        var sh = m.shops[s.id] = m.shops[s.id] || { items: {} };
        s.items.forEach(function (it) { if (!sh.items[it[0]]) sh.items[it[0]] = { name: it[1], base: it[2], price: it[2], stock: it[3], cap: it[3], sold: 0, soldToday: 0 }; });
      });
      return m;
    },
    shopDef: function (id) { for (var i = 0; i < C.SHOPS.length; i++) if (C.SHOPS[i].id === id) return C.SHOPS[i]; return null; },
    /** عند بدء يوم جديد: إعادة تموين، تغيّر أسعار بحسب الطلب، مصروف يومي. */
    daily: function (world, society, day) {
      var m = Market.init(society); if (m.lastDay === day) return; m.lastDay = day;
      var rnd = mkRng(day * 7919 + 13);
      Object.keys(m.shops).forEach(function (sid) {
        var sh = m.shops[sid];
        Object.keys(sh.items).forEach(function (pid) {
          var it = sh.items[pid], demand = it.soldToday / Math.max(4, it.cap * 0.3);
          it.price = Math.max(1, round(it.base * (1 + clamp(demand * 0.15, -0.1, 0.25) + (rnd() - 0.5) * 0.12), 1));
          it.stock = Math.min(it.cap, it.stock + Math.ceil(it.cap * (0.35 + rnd() * 0.25)));
          it.soldToday = 0;
        });
      });
      // المصروف اليومي القديم أُلغي: الدخل الآن راتب شهري بمعرّف صرف فريد (world_economy.js). الرصيد الابتدائي (allowance×2) يبقى.
    },
    chooseShop: function (world, society, rec, rnd) {
      var m = Market.init(society), likes = C.SHOP_LIKES[rec.id] || {}, needs = (rec.state && rec.state.needs) || {}, ws = [];
      C.SHOPS.forEach(function (s) {
        var w = (likes[s.id] || 0.5) * (FOOD_SHOPS[s.id] && (needs.hunger || 0) > 0.55 ? 1.8 : 1);
        var cheapest = 1e9; Object.keys(m.shops[s.id].items).forEach(function (p) { var it = m.shops[s.id].items[p]; if (it.stock > 0) cheapest = Math.min(cheapest, it.price); });
        if (cheapest > rec.wallet.balance) w *= 0.1;
        if (cheapest === 1e9) w = 0.02;
        var hasGoal = (rec.profile && rec.profile.major === 'health' && { veg: 1, meat: 1, fish: 1, grain: 1, grocery: 1 }[s.id]) ? 1.4 : 1;
        ws.push([s.id, w * hasGoal]);
      });
      var tot = 0; ws.forEach(function (x) { tot += x[1]; }); var r = rnd() * tot;
      for (var i = 0; i < ws.length; i++) { r -= ws[i][1]; if (r <= 0) return ws[i][0]; }
      return ws[0][0];
    },
    /** زيارة محل: اختيار منتج، شراء/بيع، تسجيل في السجلات وفي عقل الوكيل. */
    visitShop: function (world, society, rec, shopId, rnd) {
      var m = Market.init(society), sh = m.shops[shopId], def = Market.shopDef(shopId), P = rec.profile || {}, W = rec.wallet;
      var t = world.clock.minutes, day = dayOf(t), T = (rec.personality && rec.personality.traits) || {};
      Mind.learnWord(world, rec, def.nameAr, 'محل في السوق يبيع ' + def.items.map(function (x) { return x[1]; }).join('، '), source('market', shopId));
      // بيع بسيط: ميزانية منخفضة ومخزون في الحقيبة → يبيع قطعة بـ 60٪ من السعر
      if (W.balance < 12) {
        var inv = Object.keys(W.items || {}).filter(function (k) { return W.items[k] > 0 && sh.items[k]; })[0];
        if (inv) {
          var it0 = sh.items[inv], gain = round(it0.price * 0.6, 1); W.items[inv]--; it0.stock++; W.balance = round(W.balance + gain, 1);
          Market._record(world, society, rec, { type: 'sell', shop: shopId, shopName: def.nameAr, pid: inv, name: it0.name, qty: 1, price: it0.price, total: gain });
          Mind.remember(world, rec, { kind: 'purchase', importance: 0.55, place: 'market', text: 'بعت ' + it0.name + ' لـ' + def.nameAr + ' بـ ' + gain + ' لأن ميزانيتي كانت منخفضة.', source: source('market', shopId + ':' + inv), key: 'sell:' + inv });
          return { type: 'sell', pid: inv };
        }
      }
      var cand = Object.keys(sh.items).map(function (pid) { var it = sh.items[pid]; return { pid: pid, it: it }; });
      // يتعلم الأسعار وإن لم يشترِ
      cand.forEach(function (c) { Market._learnPrice(world, rec, shopId, def, c.pid, c.it); });
      var reserve = (P.allowance || 40) * 0.25;
      var aff = cand.filter(function (c) { return c.it.stock > 0 && c.it.price <= W.balance - (T.discipline > 0.6 ? reserve : 0); });
      if (!aff.length) {
        var sold = cand.filter(function (c) { return c.it.stock <= 0; })[0];
        Mind.addExperience(world, rec, { type: 'shop', text: sold ? 'وجدت ' + sold.it.name + ' قد نفد من ' + def.nameAr : 'لم تكفِ ميزانيتي للشراء من ' + def.nameAr, place: 'market', outcome: 'failure', lesson: sold ? 'قد ينفد المخزون فأحتاج أن أبكّر' : 'يجب أن أدخر وأخطط', source: source('market', shopId), importance: 0.5 });
        return { type: 'none' };
      }
      aff.sort(function (a, b) { return a.it.price - b.it.price; });
      var ch = (T.discipline || 0.5) > 0.6 && rnd() < 0.6 ? aff[0] : aff[Math.floor(rnd() * aff.length)];
      var qty = Math.max(1, Math.min(ch.it.stock, Math.floor(rnd() * 3) + 1, Math.floor((W.balance) / ch.it.price) || 1));
      var total = round(ch.it.price * qty, 1); if (total > W.balance) { qty = 1; total = ch.it.price; }
      ch.it.stock -= qty; ch.it.sold += qty; ch.it.soldToday += qty; W.balance = round(W.balance - total, 1); W.items = W.items || {}; W.items[ch.pid] = (W.items[ch.pid] || 0) + qty;
      Market._record(world, society, rec, { type: 'buy', shop: shopId, shopName: def.nameAr, pid: ch.pid, name: ch.it.name, qty: qty, price: ch.it.price, total: total });
      var src = source('market', shopId + ':' + ch.pid, { shopName: def.nameAr });
      var mem = Mind.remember(world, rec, { kind: 'purchase', importance: 0.55, place: 'market', text: 'اشتريت ' + qty + ' من ' + ch.it.name + ' من ' + def.nameAr + ' بسعر ' + ch.it.price + ' للواحد (المجموع ' + total + ')، وبقي معي ' + W.balance + '.', source: src, key: 'buy:' + ch.pid + ':' + day });
      Mind.trainSkill(world, rec, 'trading', 0.004, src, 'شراء');
      if (rec.profile && rec.profile.major === 'biz') Mind.trainSkill(world, rec, 'negotiation', 0.004, src, 'مراقبة الأسعار');
      return { type: 'buy', pid: ch.pid, qty: qty, total: total, memory: mem };
    },
    _learnPrice: function (world, rec, shopId, def, pid, it) {
      var topic = 'سعر ' + it.name, text = it.name + ' في ' + def.nameAr + ' بسعر ' + it.price + ' للواحد (اليوم ' + (dayOf(world.clock.minutes) + 1) + ').';
      var ex = null; rec.knowledge.forEach(function (k) { if (k.topic === topic && k.source && k.source.type === 'market') ex = k; });
      if (ex) { if (ex.text !== text) { ex.text = text; ex.learnedAt = round(world.clock.minutes, 1); ex.at = nowIso(); ex.seen = (ex.seen || 1) + 1; if (world._emit) world._emit('mind', { id: rec.id, op: 'update', kind: 'knowledge', item: ex }); } return ex; }
      Mind.learnWord(world, rec, it.name, 'منتج يُباع في ' + def.nameAr, source('market', shopId + ':' + pid));
      return Mind.learnFact(world, rec, { topic: topic, text: text, from: 'market', source: source('market', shopId + ':' + pid, { shopName: def.nameAr }), trust: 'experienced', public: true });
    },
    _record: function (world, society, rec, e) {
      var row = { t: round(world.clock.minutes, 1), day: dayOf(world.clock.minutes), at: nowIso(), agent: rec.id, type: e.type, shop: e.shop, shopName: e.shopName, pid: e.pid, name: e.name, qty: e.qty, price: e.price, total: e.total };
      society.marketLog.push(row); while (society.marketLog.length > CAP.marketLog) society.marketLog.shift();
      rec.wallet.log.push({ t: row.t, day: row.day, type: e.type, shop: e.shopName, name: e.name, qty: e.qty, price: e.price, amount: e.type === 'buy' ? -e.total : e.total }); while (rec.wallet.log.length > 500) rec.wallet.log.shift();
    }
  };

  /* ===================================================================== */
  /*                         MATCH — محاكاة كرة قدم 5×5                     */
  /* ===================================================================== */
  var FORMATIONS = {
    '2-1-1': { roles: ['GK', 'DF', 'DF', 'MF', 'FW'], uv: [[0.05, 0.5], [0.22, 0.28], [0.22, 0.72], [0.5, 0.5], [0.76, 0.5]] },
    '1-2-1': { roles: ['GK', 'DF', 'MF', 'MF', 'FW'], uv: [[0.05, 0.5], [0.22, 0.5], [0.5, 0.28], [0.5, 0.72], [0.78, 0.5]] },
    '1-1-2': { roles: ['GK', 'DF', 'MF', 'FW', 'FW'], uv: [[0.05, 0.5], [0.22, 0.5], [0.48, 0.5], [0.76, 0.3], [0.76, 0.7]] }
  };
  var TEAM_COLORS = [['#d9382e', 'الأحمر'], ['#2a62c9', 'الأزرق'], ['#f2c230', 'الأصفر'], ['#2fa84f', 'الأخضر'], ['#8e44ad', 'البنفسجي'], ['#f08a24', 'البرتقالي'], ['#f2f2f2', 'الأبيض'], ['#2b2b2b', 'الأسود']];

  /* مدة المباراة بالثواني الحقيقية (زمن المحاكاة dt لا ساعة العالم الافتراضية ولا معدل الإطار). */
  var MATCH_SECONDS = 120;

  function MatchSim(o) {
    var P = this.pitch = o.pitch || { x0: 18, x1: 36, z0: 28.5, z1: 40 };
    this.cz = (P.z0 + P.z1) / 2; this.gh = 1.65;
    this.rnd = mkRng(o.seed || 1); this.dur = o.duration || MATCH_SECONDS; this.remaining = this.dur; this.elapsed = 0;
    /* مباراة أقصر = إيقاع هجوم أسرع كي تبقى النتائج ذات معنى (المرجع: 300 ث). */
    this.tempo = Math.max(1, 300 / this.dur);
    this.finished = false; this.freeze = 0; this.setup = o.setup || 0; this.events = [];
    this.teams = []; this.players = [];
    var self = this;
    o.teams.forEach(function (td, ti) {
      var F = FORMATIONS[td.formation] || FORMATIONS['2-1-1'];
      self.teams.push({ name: td.name, color: td.color, score: 0, formation: td.formation, idx: ti });
      td.members.forEach(function (m, i) {
        var uv = F.uv[i], p = { id: m.id, name: m.name, team: ti, idx: i, role: F.roles[i], num: i + 1, sk: m.sk, spd: 3.0 + 1.4 * m.energy * (0.7 + 0.5 * m.sk), calm: m.calm,
          u: uv[0], v: uv[1], x: 0, z: 0, face: ti === 0 ? 0 : Math.PI, moving: 0, cd: 0, think: 0, hold: 0, dest: null,
          stats: { goals: 0, assists: 0, shots: 0, passes: 0, passesOk: 0, tackles: 0, saves: 0, touches: 0, ownGoals: 0 } };
        var h = self._home(p), st = o.starts && o.starts[m.id]; p.x = st ? st.x : h.x; p.z = st ? st.z : h.z; self.players.push(p);
      });
    });
    this.ball = { x: (P.x0 + P.x1) / 2, z: this.cz, vx: 0, vz: 0, owner: null, flight: null, lastKicker: null, lastKickT: -9, lastTouch: null, assist: null };
    this._kickoff(this.rnd() < 0.5 ? 0 : 1, true);
  }
  MatchSim.prototype._dir = function (team) { return team === 0 ? 1 : -1; };
  MatchSim.prototype._goalX = function (team) { return team === 0 ? this.pitch.x1 : this.pitch.x0; }; // المرمى الذي يهاجمه الفريق
  MatchSim.prototype._home = function (p) {
    var P = this.pitch, w = P.x1 - P.x0, d = P.z1 - P.z0;
    return { x: p.team === 0 ? P.x0 + p.u * w : P.x1 - p.u * w, z: P.z0 + (p.team === 0 ? p.v : 1 - p.v) * d };
  };
  MatchSim.prototype._kickoff = function (team, first) {
    var b = this.ball; b.x = (this.pitch.x0 + this.pitch.x1) / 2; b.z = this.cz; b.vx = b.vz = 0; b.flight = null;
    var ps = this.players.filter(function (p) { return p.team === team && p.role !== 'GK'; });
    var k = ps.sort(function (a, b2) { return b2.u - a.u; })[0]; // أقرب لاعب هجوم يبدأ
    b.owner = k; k.hold = 0; k.think = 0.6; k.x = b.x - this._dir(team) * 0.4; k.z = b.z;
    if (!first) this.freeze = 2.2;
  };
  MatchSim.prototype._teamOf = function (t) { return this.players.filter(function (p) { return p.team === t; }); };
  function dist(a, b) { var dx = a.x - b.x, dz = a.z - b.z; return Math.sqrt(dx * dx + dz * dz); }
  MatchSim.prototype._move = function (p, tx, tz, sp, h) {
    var dx = tx - p.x, dz = tz - p.z, d = Math.sqrt(dx * dx + dz * dz);
    if (d < 0.05) { p.moving = 0; return; }
    var st = Math.min(d, sp * h); p.x += dx / d * st; p.z += dz / d * st; p.face = Math.atan2(dz, dx); p.moving = st / h;
    var P = this.pitch; p.x = clamp(p.x, P.x0 + 0.3, P.x1 - 0.3); p.z = clamp(p.z, P.z0 + 0.3, P.z1 - 0.3);
  };
  MatchSim.prototype.step = function (dt) {
    if (this.finished) return;
    var n = Math.max(1, Math.ceil(dt / 0.05)), h = dt / n;
    for (var i = 0; i < n && !this.finished; i++) this._tick(h);
  };
  MatchSim.prototype._tick = function (h) {
    if (this.setup > 0) { this.setup -= h; var sf = this; this.players.forEach(function (p) { var hm = sf._home(p); sf._move(p, hm.x, hm.z, 4.2, h); }); this._carry(); return; }
    this.elapsed += h; this.remaining -= h;
    if (this.remaining <= 0) { this.remaining = 0; this._end(); return; }
    if (this.freeze > 0) { this.freeze -= h; var self = this; this.players.forEach(function (p) { var hm = self._home(p); self._move(p, hm.x, hm.z, 5, h); p.cd = Math.max(0, p.cd - h); }); this._carry(); return; }
    this._ballStep(h); if (this.finished || this.freeze > 0) return;
    this._playersStep(h);
    this._separate();
  };
  MatchSim.prototype._carry = function () { var b = this.ball; if (b.owner) { var o = b.owner; b.x = o.x + Math.cos(o.face) * 0.45; b.z = o.z + Math.sin(o.face) * 0.45; } };
  MatchSim.prototype._separate = function () {
    var ps = this.players;
    for (var i = 0; i < ps.length; i++) for (var j = i + 1; j < ps.length; j++) {
      var a = ps[i], b = ps[j], dx = b.x - a.x, dz = b.z - a.z, d = Math.sqrt(dx * dx + dz * dz);
      if (d < 0.55 && d > 0.001) { var push = (0.55 - d) / 2; a.x -= dx / d * push; a.z -= dz / d * push; b.x += dx / d * push; b.z += dz / d * push; }
    }
  };
  MatchSim.prototype._touch = function (p) { p.stats.touches++; this.ball.lastTouch = p; };
  MatchSim.prototype._take = function (p) { var b = this.ball; b.owner = p; b.flight = null; b.vx = b.vz = 0; p.hold = 0; p.think = 0.25; this._touch(p); };

  MatchSim.prototype._ballStep = function (h) {
    var b = this.ball, P = this.pitch, self = this;
    if (b.owner) { this._carry(); return; }
    b.x += b.vx * h; b.z += b.vz * h;
    var k = b.flight ? (b.flight.type === 'shot' ? 0.3 : 0.55) : 1.7, f = Math.exp(-k * h); b.vx *= f; b.vz *= f;
    var sp = Math.sqrt(b.vx * b.vx + b.vz * b.vz);
    if (b.flight && sp < 1.2) b.flight = null;
    if (b.z < P.z0) { b.z = P.z0; b.vz = Math.abs(b.vz) * 0.7; } else if (b.z > P.z1) { b.z = P.z1; b.vz = -Math.abs(b.vz) * 0.7; }
    // خط المرمى
    if (b.x < P.x0 || b.x > P.x1) {
      var left = b.x < P.x0, attackTeam = left ? 1 : 0;
      if (Math.abs(b.z - this.cz) < this.gh) { this.goalKinds = this.goalKinds || {}; var gk_ = b.flight ? b.flight.type : 'loose'; this.goalKinds[gk_] = (this.goalKinds[gk_] || 0) + 1; if (gk_ !== 'pass') { this._goal(attackTeam); return; } }
      // كرة خارج: ركلة مرمى للمدافع
      var def = this.players.filter(function (p) { return p.team === (left ? 0 : 1) && p.role === 'GK'; })[0];
      b.x = clamp(b.x, P.x0 + 0.5, P.x1 - 0.5); b.vx = b.vz = 0; b.flight = null; this._take(def); def.hold = 0; def.think = 0.3; return;
    }
    // تدخلات أثناء الطيران
    if (b.flight) {
      var fl = b.flight;
      if (fl.type === 'pass') {
        var tp = fl.target;
        if (dist(tp, b) < 0.7) { fl.passer.stats.passesOk++; b.assist = { from: fl.passer, to: tp, t: this.elapsed }; this._take(tp); return; }
        for (var i = 0; i < this.players.length; i++) { var o = this.players[i]; if (o.team !== fl.team && dist(o, b) < 0.75 && this.rnd() < (0.05 + 0.1 * o.sk) * (h / 0.05)) { o.stats.tackles++; b.assist = null; this._take(o); return; } }
      } else if (fl.type === 'shot') {
        var gk = this.players.filter(function (p) { return p.team !== fl.team && p.role === 'GK'; })[0];
        if (!fl.rolled && Math.abs(b.x - gk.x) < 0.9 && Math.abs(b.z - gk.z) < 1.35) {
          fl.rolled = true;
          if (this.rnd() < 0.52 + 0.3 * gk.sk) { gk.stats.saves++; b.assist = null; this._take(gk); gk.think = 0.4; return; }
        }
        for (var j = 0; j < this.players.length; j++) { var d2 = this.players[j]; if (d2.team !== fl.team && d2.role !== 'GK' && dist(d2, b) < 0.6 && this.rnd() < 0.05 * (h / 0.05)) { b.assist = null; this._take(d2); return; } }
      }
      return;
    }
    // كرة سائبة: أقرب لاعب يلتقطها
    var best = null, bd = 0.6;
    for (var m = 0; m < this.players.length; m++) { var pp = this.players[m]; if (pp === b.lastKicker && this.elapsed - b.lastKickT < 0.45) continue; var dd = dist(pp, b); if (dd < bd) { bd = dd; best = pp; } }
    if (best) { b.assist = null; this._take(best); }
  };

  MatchSim.prototype._goal = function (attackTeam) {
    var b = this.ball, sc = b.lastTouch, own = false, assist = null;
    if (!sc) sc = this.players.filter(function (p) { return p.team === attackTeam && p.role === 'FW'; })[0];
    if (sc.team !== attackTeam) { own = true; sc.stats.ownGoals++; } else {
      sc.stats.goals++;
      if (b.assist && b.assist.to === sc && this.elapsed - b.assist.t < 6 && b.assist.from !== sc && b.assist.from.team === attackTeam) { assist = b.assist.from; assist.stats.assists++; }
    }
    this.teams[attackTeam].score++;
    var sec = Math.floor(this.elapsed);
    this.events.push({ type: 'goal', sec: sec, minute: Math.floor(sec / 60), team: attackTeam, scorer: sc.id, own: own, assist: assist ? assist.id : null, score: [this.teams[0].score, this.teams[1].score] });
    this.lastGoal = { team: attackTeam, scorer: sc.id, own: own, at: this.elapsed };
    b.assist = null; b.owner = null; b.flight = null;
    this._kickoff(attackTeam === 0 ? 1 : 0, false);
  };

  MatchSim.prototype._passTarget = function (o) {
    var self = this, dir = this._dir(o.team), best = null, bs = -1e9;
    this.players.forEach(function (t) {
      if (t.team !== o.team || t === o) return;
      var d = dist(o, t); if (d < 1.8 || d > 11) return;
      var open = 9; self.players.forEach(function (q) { if (q.team !== o.team) open = Math.min(open, dist(q, t)); });
      var prog = (t.x - o.x) * dir, s = prog * 0.5 + open * 0.8 - d * 0.1 + (t.role === 'GK' ? -3 : 0) + (self.rnd() - 0.5) * 2;
      if (s > bs) { bs = s; best = t; }
    });
    return best;
  };
  MatchSim.prototype._shoot = function (o) {
    var b = this.ball, gx = this._goalX(o.team), spread = 2.6 - 1.1 * o.sk;
    var tz = this.cz + (this.rnd() - 0.5) * 2 * spread, dx = gx - o.x, dz = tz - o.z, d = Math.sqrt(dx * dx + dz * dz) || 1;
    b.owner = null; b.vx = dx / d * 12; b.vz = dz / d * 12; b.flight = { type: 'shot', team: o.team, shooter: o, rolled: false };
    b.lastKicker = o; b.lastKickT = this.elapsed; b.lastTouch = o; o.stats.shots++; o.cd = 0.5; o.hold = 0;
  };
  MatchSim.prototype._pass = function (o, t) {
    var b = this.ball, lead = 0.35, tx = t.x + Math.cos(t.face) * t.moving * lead, tz = t.z + Math.sin(t.face) * t.moving * lead;
    var ang = Math.atan2(tz - o.z, tx - o.x) + (this.rnd() - 0.5) * (0.55 - 0.4 * o.sk), sp = 9.5;
    b.owner = null; b.vx = Math.cos(ang) * sp; b.vz = Math.sin(ang) * sp; b.flight = { type: 'pass', team: o.team, passer: o, target: t };
    b.lastKicker = o; b.lastKickT = this.elapsed; b.lastTouch = o; o.stats.passes++; o.hold = 0;
  };

  MatchSim.prototype._playersStep = function (h) {
    var self = this, b = this.ball, ps = this.players, owner = b.owner;
    // أقرب لاعب ملاحق لكل فريق
    var chaser = [null, null];
    if (!owner || true) {
      [0, 1].forEach(function (t) {
        var ref = owner && owner.team !== t ? owner : (!owner ? b : null); if (!ref) return;
        var bd = 1e9; ps.forEach(function (p) { if (p.team === t && p.role !== 'GK') { var d = dist(p, ref); if (d < bd) { bd = d; chaser[t] = p; } } });
      });
    }
    ps.forEach(function (p) {
      p.cd = Math.max(0, p.cd - h);
      var dir = self._dir(p.team), hm = self._home(p), tx = hm.x, tz = hm.z, sp = p.spd;
      if (p === owner) { self._ownerAI(p, h); return; }
      if (p.role === 'GK') {
        var line = p.team === 0 ? self.pitch.x0 + 0.9 : self.pitch.x1 - 0.9;
        tx = line + dir * 0.8; tz = clamp(b.z, self.cz - self.gh * 0.9, self.cz + self.gh * 0.9);
        if (!owner && !b.flight && Math.abs(b.x - line) < 4 && dist(p, b) < 4) { tx = b.x; tz = b.z; }
        if (b.flight && b.flight.type === 'shot' && b.flight.team !== p.team) { tz = clamp(b.z + b.vz * 0.15, self.cz - self.gh, self.cz + self.gh); }
        self._move(p, tx, tz, sp * 0.95, h); return;
      }
      if (chaser[p.team] === p) { tx = owner && owner.team !== p.team ? owner.x : b.x; tz = owner && owner.team !== p.team ? owner.z : b.z; sp *= 1.12; }
      else if (owner && owner.team === p.team) { // فريقي يملك الكرة: المهاجمون يتقدمون
        var adv = p.role === 'FW' ? 3.2 : p.role === 'MF' ? 1.6 : 0.3; tx = clamp(hm.x + dir * adv, self.pitch.x0 + 1, self.pitch.x1 - 1); tz = hm.z + (b.z - self.cz) * 0.25;
      } else { tx = hm.x + (b.x - hm.x) * 0.35; tz = hm.z + (b.z - hm.z) * 0.3; }
      self._move(p, tx, tz, sp, h);
    });
    if (!owner) return;
    // محاولات الاستخلاص
    ps.forEach(function (p) {
      if (p.team === owner.team || p.cd > 0 || p.role === 'GK') return;
      if (dist(p, owner) < 0.9) {
        p.cd = 0.7; var pr = clamp(0.3 + 0.25 * (p.sk - owner.sk), 0.12, 0.5);
        if (self.rnd() < pr) { p.stats.tackles++; self.ball.assist = null; owner.cd = 0.6; self._take(p); }
      }
    });
  };
  MatchSim.prototype._ownerAI = function (o, h) {
    var self = this, b = this.ball, dir = this._dir(o.team), gx = this._goalX(o.team);
    o.hold += h; o.think -= h;
    if (o.role === 'GK') { if (o.hold > 0.9) { var t = this._passTarget(o); if (t) this._pass(o, t); else this._shoot(o); } return; }
    var press = 9; this.players.forEach(function (q) { if (q.team !== o.team) press = Math.min(press, dist(q, o)); });
    if (o.think <= 0) {
      o.think = 0.3; var dg = Math.abs(gx - o.x), zoff = Math.abs(o.z - this.cz);
      if (o.cd <= 0 && o.hold > 0.5 && dg < 5.8 && zoff < 3.6 && this.rnd() < Math.min(0.9, (0.1 + 0.14 * o.sk) * this.tempo)) { this._shoot(o); return; }
      if (o.cd <= 0 && ((press < 1.6 && this.rnd() < 0.6) || (o.hold > 1.5 && this.rnd() < 0.5) || this.rnd() < 0.05)) { var t2 = this._passTarget(o); if (t2) { this._pass(o, t2); return; } }
      var avoid = 0; this.players.forEach(function (q) { if (q.team !== o.team && dist(q, o) < 3.2 && Math.abs(q.x - o.x) < 3) avoid += (o.z > q.z ? 1 : -1); });
      o.dest = { x: gx - dir * 1.2, z: clamp(this.cz + avoid * 2.2 + (o.z - this.cz) * 0.4, this.pitch.z0 + 1, this.pitch.z1 - 1) };
    }
    var d = o.dest || { x: gx - dir * 1.2, z: this.cz };
    this._move(o, d.x, d.z, o.spd * 0.88, h);
  };
  MatchSim.prototype._end = function () {
    this.finished = true; var b = this.ball; b.owner = null; b.vx = b.vz = 0; b.flight = null;
    this.players.forEach(function (p) { p.moving = 0; });
  };
  MatchSim.prototype.result = function () { var a = this.teams[0].score, c = this.teams[1].score; return a > c ? 0 : c > a ? 1 : -1; };
  MatchSim.prototype.clockStr = function () { var s = Math.ceil(this.remaining), m = Math.floor(s / 60), r = s % 60; return (m < 10 ? '0' : '') + m + ':' + (r < 10 ? '0' : '') + r; };

  var Match = {
    Sim: MatchSim, FORMATIONS: FORMATIONS, DURATION: MATCH_SECONDS,
    footballSk: function (rec) { var s = Mind.skill(rec, 'football').level, e = ((rec.personality && rec.personality.traits) || {}).energy || 0.5; return clamp(0.12 + s * 0.78 + e * 0.1, 0.1, 1); },
    /** تقسيم عشرة وكلاء إلى فريقين متوازنين مع تنويع بين المباريات (بذرة = رقم المباراة). */
    buildTeams: function (robots, matchNo, seed) {
      var rnd = mkRng(seed || (matchNo * 977 + 11));
      var list = robots.map(function (r) { var T = (r.rec.personality && r.rec.personality.traits) || {}; return { id: r.id, name: r.rec.identity.nameAr, sk: Match.footballSk(r.rec), energy: T.energy || 0.5, calm: T.calm || 0.5, disc: T.discipline || 0.5, noise: rnd() }; });
      list.sort(function (a, b) { return (b.sk + (b.noise - 0.5) * 0.25) - (a.sk + (a.noise - 0.5) * 0.25); });
      var snake = [0, 1, 1, 0, 0, 1, 1, 0, 0, 1], A = [], B = [];
      list.forEach(function (m, i) { (snake[i % 10] === 0 ? A : B).push(m); });
      // ضمان 5 + 5 مهما كان العدد
      while (A.length > 5) B.push(A.pop()); while (B.length > 5) A.push(B.pop());
      var cols = shuffle(rnd, TEAM_COLORS.slice()), fk = Object.keys(FORMATIONS);
      function mk(arr, c, formation) {
        var F = FORMATIONS[formation], gk = arr.slice().sort(function (a, b) { return (b.calm * 0.6 + b.disc * 0.4) - (a.calm * 0.6 + a.disc * 0.4); })[0];
        var rest = arr.filter(function (m) { return m !== gk; }).sort(function (a, b) { return (a.sk * 0.6 + a.energy * 0.4) - (b.sk * 0.6 + b.energy * 0.4); });
        return { name: c[1], color: c[0], formation: formation, members: [gk].concat(rest) };
      }
      return [mk(A, cols[0], pick(rnd, fk)), mk(B, cols[1], pick(rnd, fk))];
    },
    /** سجل المباراة النهائي + توزيع الأثر على عقول اللاعبين وسجلات المجتمع. */
    finalize: function (world, society, sim, meta) {
      var res = sim.result(), T = sim.teams;
      var rec = { no: meta.no, t: round(meta.t, 1), day: dayOf(meta.t), at: nowIso(), duration: sim.dur, formation: [T[0].formation, T[1].formation], aborted: false,
        teams: T.map(function (tm, ti) { return { name: tm.name, color: tm.color, score: tm.score, players: sim.players.filter(function (p) { return p.team === ti; }).map(function (p) { return { id: p.id, name: p.name, num: p.num, role: p.role, stats: clone(p.stats) }; }) }; }),
        score: [T[0].score, T[1].score], result: res === 0 ? 'A' : res === 1 ? 'B' : 'D', winner: res < 0 ? null : T[res].name, events: sim.events.slice(), lateWarp: meta.lateWarp || [], trigger: meta.trigger || 'schedule' };
      var best = null, bs = -1; sim.players.forEach(function (p) { var s = p.stats.goals * 3 + p.stats.assists * 2 + p.stats.saves + p.stats.tackles * 0.5 + p.stats.shots * 0.2; if (s > bs) { bs = s; best = p; } });
      rec.mvp = best ? { id: best.id, name: best.name } : null;
      society.matches.push(rec); while (society.matches.length > CAP.matches) society.matches.shift();
      sim.players.forEach(function (p) {
        var r = world.byId[p.id]; if (!r) return; var rc = r.rec, tm = T[p.team], op = T[1 - p.team], gf = tm.score, ga = op.score;
        var out = gf > ga ? 'W' : gf < ga ? 'L' : 'D';
        rc.sport = rc.sport || { matches: [], stats: { played: 0, won: 0, drawn: 0, lost: 0, goals: 0, assists: 0, saves: 0, tackles: 0 } };
        rc.sport.matches.push({ no: rec.no, t: rec.t, day: rec.day, at: rec.at, teamName: tm.name, color: tm.color, oppName: op.name, gf: gf, ga: ga, result: out, goals: p.stats.goals, assists: p.stats.assists, shots: p.stats.shots, saves: p.stats.saves, tackles: p.stats.tackles, role: p.role });
        var S = rc.sport.stats; S.played++; if (out === 'W') S.won++; else if (out === 'L') S.lost++; else S.drawn++; S.goals += p.stats.goals; S.assists += p.stats.assists; S.saves += p.stats.saves; S.tackles += p.stats.tackles;
        var src = source('match', rec.no, { teamName: tm.name });
        var roleAr = { GK: 'حارس مرمى', DF: 'مدافع', MF: 'لاعب وسط', FW: 'مهاجم' }[p.role];
        var mate = sim.players.filter(function (q) { return q.team === p.team && q !== p; }).map(function (q) { return q.name; });
        var txt = 'لعبت المباراة رقم ' + rec.no + ' مع فريق «' + tm.name + '» (' + roleAr + ' مع ' + mate.slice(0, 3).join(' و') + ') ضد «' + op.name + '». انتهت ' + gf + '–' + ga + (out === 'W' ? ' بفوزنا' : out === 'L' ? ' بخسارتنا' : ' بالتعادل') + '. ' + (p.stats.goals ? 'سجلت ' : '') + goalsAr(p.stats.goals) + (p.stats.assists ? ' وصنعت ' + p.stats.assists : '') + (p.role === 'GK' ? ' وتصديت لـ ' + p.stats.saves + ' كرة' : '') + '.';
        var m = Mind.remember(world, rc, { kind: 'match', importance: 0.85 + (p.stats.goals ? 0.05 : 0), place: 'stadium', with: mate.map(function (n) { return null; }).filter(Boolean), text: txt, source: src, key: 'match:' + rec.no, tags: ['كرة القدم', 'مباراة'] });
        var ex = Mind.addExperience(world, rc, { type: 'match', text: (out === 'W' ? 'فزت' : out === 'L' ? 'خسرت' : 'تعادلت') + ' في المباراة ' + rec.no + ' (' + gf + '–' + ga + ')', place: 'stadium', outcome: out === 'W' ? 'success' : out === 'L' ? 'failure' : 'neutral', lesson: out === 'L' ? 'الدفاع الجماعي والتمرير يصنعان الفرق' : out === 'W' ? 'التعاون مع الفريق ينتصر' : 'تقارب المستوى يجعل كل فرصة مهمة', source: src, importance: 0.7 });
        if (m) Mind.link(m, ex);
        var sk = Mind.trainSkill(world, rc, 'football', 0.006 + 0.008 * p.stats.goals + 0.005 * (out === 'W' ? 1 : 0) + 0.002 * p.stats.tackles + 0.003 * p.stats.saves, src, 'مباراة ' + rec.no);
        if (m && sk) Mind.link(m, { id: 'skill:football' });
        Mind.trainSkill(world, rc, 'fitness', 0.004, src, 'مباراة');
        if (p.stats.goals >= 2) Mind.remember(world, rc, { kind: 'milestone', importance: 0.9, place: 'stadium', text: 'سجلت ' + p.stats.goals + ' أهداف في مباراة واحدة (رقم ' + rec.no + ')!', source: src, key: 'brace:' + rec.no });
        // تفاعل اجتماعي بعد المباراة
        sim.players.forEach(function (q) { if (q !== p && world._bumpRel) world._bumpRel(rc, q.id, q.team === p.team ? 0.03 : 0.01, 'stadium'); });
      });
      return rec;
    }
  };

  /* ===================================================================== */
  /*                         SOCIETY — الحالة المشتركة                      */
  /* ===================================================================== */
  var PROFESSION_WEIGHTS = { sports: { stadium_play: 1.8, stadium_watch: 1.3 }, biz: { market: 1.8 }, design: { observe: 1.5, stroll: 1.2 }, health: { market: 1.4, home_cook_eat: 1.4 }, media: { meet: 1.6 }, eng: { stroll: 1.5, observe: 1.2 }, sci: { univ: 1.3, observe: 1.2 }, games: { home_chill: 1.2, stadium_watch: 1.1 }, ai: { univ: 1.3 }, edu: { univ: 1.3, meet: 1.2 },
    crypto: { univ: 1.2, market: 1.1 }, apps: { univ: 1.2, home_chill: 1.3 }, writing: { home_chill: 1.4, observe: 1.3, univ: 1.1 }, cyber: { univ: 1.3, home_chill: 1.2, observe: 1.2 }, startup: { market: 1.4, meet: 1.3 } };

  var Society = {
    CAP: CAP,
    ensureSociety: function (s) {
      s = s && typeof s === 'object' ? s : {};
      s.v = 1; s.matches = s.matches || []; s.univLog = s.univLog || []; s.marketLog = s.marketLog || []; s.lessons = s.lessons || {};
      s.nextMatchNo = Math.max(s.nextMatchNo || 1, s.matches.length ? s.matches[s.matches.length - 1].no + 1 : 1);
      s.lastScheduledDay = s.lastScheduledDay == null ? -1 : s.lastScheduledDay; s.abortedMatches = s.abortedMatches || 0;
      Market.init(s);
      return s;
    },

    /**
     * ترحيل الهوية (إصدار C.IDENTITY_VERSION): يطبّق الاسم واللقب والعمر والتخصص وتاريخ الميلاد الخيالي
     * ورقم البطاقة على أي سجل (جديد أو قديم) دون المساس بالمعرّف وhouseId وkeyId وisOwnerRobot والذكريات
     * والعلاقات والخبرات. قابل لإعادة التنفيذ (idempotent): لا يضاعف شيئاً ولا يمسح شيئاً.
     * السجلات القديمة (لها profile قبل الإصدار) تُدمج فيها أيضاً بيانات الشخصية من البذرة (إن وُصلت) بشكل إضافي.
     */
    migrateIdentity: function (world, rec) {
      var D = C.IDENTITY[rec.id]; if (!D) return false;
      var I = rec.identity = rec.identity || {};
      var done = (I.identityVersion || 0) >= C.IDENTITY_VERSION;
      var legacy = !done;
      var seed = world && world.seedById ? world.seedById[rec.id] : null;
      if (!done) {
        if (I.nameAr && I.nameAr !== D.first) { I.formerNames = I.formerNames || []; if (I.formerNames.indexOf(I.nameAr) < 0) I.formerNames.push(I.nameAr); }
        I.nameAr = D.first; I.firstNameAr = D.first; I.lastNameAr = D.last; I.surname = D.last; I.fullNameAr = D.fullName;
        I.age = D.age; I.specialty = D.specialty; I.birthDate = D.birthDate; I.birthDateNote = 'تاريخ ميلاد خيالي مولَّد للعالم الافتراضي فقط وليس حقيقة شخصية';
        I.cardNo = D.cardNo; I.cardIssued = C.CARD_ISSUED; I.identityVersion = C.IDENTITY_VERSION;
      }
      if (!legacy) return done ? false : true;
      var P = C.PROFILES[rec.id], oldMajor = rec.profile ? rec.profile.major : null, at = nowIso();
      // الملف التعريفي: يُحدَّث ما يخص الهوية فقط (المظهر والبدل والتاريخ يبقيان). سجل بلا profile يُنشأ له لاحقاً في ensureAgent.
      if (rec.profile) {
        ['surname', 'age', 'major', 'profession', 'specialty'].forEach(function (k) { rec.profile[k] = P[k]; });
        rec.profile.interests = P.interests.slice(); rec.profile.hobbies = P.hobbies.slice();
      }
      if (rec.profile && rec.career) { rec.career.profession = P.profession; rec.career.specialty = P.specialty; rec.career.history = rec.career.history || []; rec.career.history.push({ at: at, t: world && world.clock ? round(world.clock.minutes, 1) : 0, event: 'تحديث الهوية: التخصص الجديد «' + P.specialty + '»' }); }
      // الجامعة: إن تغيّر التخصص يُؤرشَف مسار الدراسة القديم كاملاً ولا يُحذف، ويبدأ مسار التخصص الجديد.
      if (rec.univ && oldMajor && oldMajor !== P.major && (rec.univ.major || oldMajor) !== P.major) {
        rec.univArchive = rec.univArchive || [];
        rec.univArchive.push({ major: rec.univ.major || oldMajor, archivedAt: at, reason: 'identity_v' + C.IDENTITY_VERSION, univ: clone(rec.univ) });
        rec.univ = null;
      }
      if (rec.profile) Uni.ensure(rec);
      // الأحلام والأهداف والمعارف: إضافة فقط (بلا حذف)
      rec.dreams = rec.dreams || [];
      P.dreams.forEach(function (d, i) { if (!rec.dreams.some(function (x) { return norm(x.text) === norm(d); })) rec.dreams.push({ id: 'v2d' + i, text: d, at: at }); });
      rec.goals = rec.goals || [];
      P.goals.forEach(function (g, i) {
        if (rec.goals.some(function (x) { return norm(x.text) === norm(g[0]); })) return;
        rec.goals.push({ id: 'v2p' + i, text: g[0], progress: 0, steps: g[1].slice(), kind: i === 0 ? 'study' : 'skill', skill: C.MAJORS[P.major].skill, milestones: [] });
      });
      if (rec.profile) rec.goalsSeeded = true;
      // الشخصية والروتين من البذرة الجديدة إن وُجدت (تضاف المهارات والمعارف ولا تُستبدل)
      if (seed) {
        rec.personality = rec.personality || {};
        ['summary', 'speechStyle', 'values'].forEach(function (k) { if (seed.personality && seed.personality[k] != null) rec.personality[k] = clone(seed.personality[k]); });
        if (seed.personality && seed.personality.traits) rec.personality.traits = clone(seed.personality.traits);
        rec.routine = rec.routine || {}; rec.routine.wakeHour = seed.routine.wakeHour; rec.routine.sleepHour = seed.routine.sleepHour; rec.routine.weights = clone(seed.routine.weights);
        rec.weightsApplied = false;
        rec.skills = rec.skills || [];
        (seed.skills || []).forEach(function (sk) { if (!rec.skills.some(function (x) { return x.id === sk.id; })) rec.skills.push(clone(sk)); });
        rec.knowledge = rec.knowledge || [];
        (seed.knowledge || []).forEach(function (k) { if (!rec.knowledge.some(function (x) { return x.id === k.id; })) rec.knowledge.push(clone(k)); });
        if (seed.dialogue) rec.dialogue = clone(seed.dialogue);
      } else if (rec.routine && rec.routine.weights && rec.weightsApplied) {
        var ow = PROFESSION_WEIGHTS[oldMajor] || {}; Object.keys(ow).forEach(function (k) { if (rec.routine.weights[k]) rec.routine.weights[k] = round(rec.routine.weights[k] / ow[k], 2); });
        rec.weightsApplied = false;
      }
      // «مهنتي» القديمة تبقى محفوظة تاريخاً لكن تُعطَّل كي لا تتعارض مع الهوية الجديدة عند الاسترجاع
      (rec.knowledge || []).forEach(function (k) { if (k.topic === 'مهنتي' && k.trust === 'identity' && k.status !== 'disabled') { k.status = 'disabled'; k.disabledReason = 'superseded_by_identity_v' + C.IDENTITY_VERSION; } });
      rec.mind = rec.mind || {}; rec.mind.seeded = false; // تُسجَّل «مهنتي» الجديدة كمعرفة هوية
      return true;
    },
    /** ترقية سجل وكيل (قديم أو جديد) بلا حذف أي بيانات سابقة. */
    ensureAgent: function (world, rec) {
      var def = C.PROFILES[rec.id]; Mind.ensure(rec);
      Society.migrateIdentity(world, rec);
      if (def && !rec.profile) {
        rec.profile = { surname: def.surname, age: def.age, major: def.major, profession: def.profession, specialty: def.specialty, interests: def.interests.slice(), hobbies: def.hobbies.slice(), look: clone(def.look), allowance: def.allowance, createdAt: nowIso() };
        rec.identity.surname = def.surname; rec.identity.fullNameAr = rec.identity.nameAr + ' ' + def.surname;
      }
      if (!rec.profile) rec.profile = { surname: '', age: 25, major: 'ai', profession: 'غير محدد', specialty: '', interests: [], hobbies: [], look: {}, allowance: 40 };
      var P = rec.profile;
      rec.career = rec.career || { profession: P.profession, specialty: P.specialty, history: [{ at: nowIso(), t: 0, event: 'اختار مهنة «' + P.profession + '» لتناسب اهتماماته: ' + P.interests.join('، ') }], interestXp: {} };
      if (!rec.dreams) { rec.dreams = (def ? def.dreams : []).map(function (d, i) { return { id: 'd' + i, text: d, at: nowIso() }; }); }
      rec.goals = rec.goals || [];
      if (def && !rec.goalsSeeded) {
        def.goals.forEach(function (g, i) {
          if (rec.goals.some(function (x) { return norm(x.text) === norm(g[0]); })) { rec.goals.forEach(function (x) { if (norm(x.text) === norm(g[0])) { x.kind = i === 0 ? 'study' : 'skill'; x.skill = C.MAJORS[P.major].skill; x.steps = g[1].slice(); x.milestones = x.milestones || []; } }); return; }
          rec.goals.push({ id: 'p' + i, text: g[0], progress: 0, steps: g[1].slice(), kind: i === 0 ? 'study' : 'skill', skill: C.MAJORS[P.major].skill, milestones: [] });
        });
        rec.goalsSeeded = true;
      }
      rec.wallet = rec.wallet || { balance: Math.round(P.allowance * 2), items: {}, log: [] };
      rec.sport = rec.sport || { matches: [], stats: { played: 0, won: 0, drawn: 0, lost: 0, goals: 0, assists: 0, saves: 0, tackles: 0 } };
      Uni.ensure(rec);
      Mind.skill(rec, 'football'); Mind.skill(rec, C.MAJORS[P.major].skill);
      if (!rec.weightsApplied && rec.routine && rec.routine.weights) {
        var pw = PROFESSION_WEIGHTS[P.major] || {}; Object.keys(pw).forEach(function (k) { if (rec.routine.weights[k] != null) rec.routine.weights[k] = round(rec.routine.weights[k] * pw[k], 2); });
        rec.weightsApplied = true;
      }
      if (!rec.mind.seeded) { // هوية الوكيل كمعرفة مصدرها «الهوية» (لا تُحسب تجربة)
        rec.mind.seeded = true;
        var src = source('identity', 'profile');
        Mind.learnFact(world, rec, { topic: 'مهنتي', text: 'أعمل ' + P.profession + ' وتخصصي ' + P.specialty + '.', from: 'self', source: src, trust: 'identity' });
        (rec.dreams || []).forEach(function (d) { Mind.learnFact(world, rec, { topic: 'حلمي', text: d.text, from: 'self', source: src, trust: 'identity' }); });
        Mind.learnFact(world, rec, { topic: 'عالمي', text: 'أعيش في عالم افتراضي فيه جامعة وسوق وملعب ومنازل، وكل ما أعيشه فيه هو حياتي الافتراضية وليس العالم الحقيقي.', from: 'self', source: src, trust: 'identity' });
      }
      return rec;
    },
    updateGoals: function (world, society, rec) {
      (rec.goals || []).forEach(function (g) {
        var prev = g.progress || 0, now = prev;
        if (g.kind === 'study') now = Uni.progressFraction(rec, society);
        else if (g.kind === 'skill') now = clamp(Mind.skill(rec, g.skill || 'football').level / 0.8, 0, 1);
        else return;
        g.progress = round(Math.max(prev, now), 3); g.milestones = g.milestones || [];
        [0.25, 0.5, 0.75, 1].forEach(function (m) {
          if (g.progress >= m && g.milestones.indexOf(m) < 0) {
            g.milestones.push(m);
            Mind.remember(world, rec, { kind: 'goal', importance: m >= 1 ? 0.95 : 0.72, text: 'تقدمت في هدفي «' + g.text + '» حتى ' + Math.round(m * 100) + '٪.', source: source('goal', g.id), key: 'goal:' + g.id + ':' + m });
          }
        });
      });
    },
    /** تكتشف اهتماماً جديداً عندما يكثر النشاط في مجال خارج اهتماماتها (يغيّر الهدف تبعاً للتجربة). */
    noteInterest: function (world, rec, tag, label) {
      var cx = rec.career.interestXp; cx[tag] = (cx[tag] || 0) + 1;
      var P = rec.profile;
      if (cx[tag] === 12 && P.interests.indexOf(label) < 0) {
        P.interests.push(label);
        rec.career.history.push({ at: nowIso(), t: world.clock.minutes, event: 'اكتشف اهتماماً جديداً: ' + label });
        Mind.remember(world, rec, { kind: 'interest', importance: 0.7, text: 'اكتشفت أني أحب ' + label + ' بعد تجارب كثيرة فيه.', source: source('self', 'interest:' + tag), key: 'int:' + tag });
        rec.goals.push({ id: 'i_' + tag, text: 'أن أتعمّق في ' + label, progress: 0, steps: [], kind: 'free' });
      }
    }
  };

  return { Curriculum: C, Mind: Mind, Uni: Uni, Market: Market, Match: Match, Society: Society, util: { source: source, norm: norm, tokens: tokens, mkRng: mkRng, hashStr: hashStr, dayOf: dayOf, clockStr: clockStr, clone: clone }, SKILL_AR: SKILL_AR };
});
