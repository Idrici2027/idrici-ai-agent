/* eslint-disable */
/**
 * world_engine.js — محرك الروبوتات المشترك (نسخة واحدة من الكود لكل الروبوتات).
 *
 * لا يوجد هنا أي شيء خاص بروبوت بعينه: كل ما يميّز روبوتاً عن آخر موجود في
 * سجلّه (record) — الهوية، السمات، الروتين، الذكريات، المعارف، العلاقات،
 * ومفردات الحوار. المحرك يقرأ السجل ويحرّك صاحبه ويكتب عليه.
 *
 * صدق مهم: السلوك هنا قائم على قواعد (آلة حالات + أوزان + جدولة بسيطة) وليس
 * ذكاءً اصطناعياً. حوارات الروبوتات التسعة وبعضهم مع بعض قوالب محلية من
 * بياناتهم وتُوسَم `source: 'rules'`. وحده ردّ Nemo على المستخدم يأتي من نظام
 * المحادثة الحالي للتطبيق ويُوسَم `source: 'ai'` (انظر nemoReply).
 *
 * الخصوصية: لا يدخل روبوت منزل روبوت آخر. الملكية بمفتاح: لكل منزل
 * `lockId`، ولكل روبوت `identity.keyId`؛ لا تُسمح عقدة منزل إلا لمن
 * يطابق مفتاحه قفل المنزل (يُفحص عند التخطيط وعند كل خطوة).
 * ذاكرة كل روبوت الخاصة لا تُنسخ إلى غيره؛ يُتبادل فقط ما وُسم `public: true`.
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory(require('./world_layout.js'), require('./world_society.js'), require('./world_economy.js'), require('./world_lab.js'));
  else root.WorldEngine = factory(root.WorldLayout, root.WorldSociety, root.WorldEconomy, root.WorldLab);
})(typeof self !== 'undefined' ? self : this, function (L, Soc, Econ, Lab) {
  'use strict';

  var SCHEMA = 1;
  var LOG_CAP = 40;
  var EXP_CAP = 300;
  var MEM_CAP = 400;

  /* --------------------------------------------------------------- helpers */
  function rngFrom(seed) { return { a: (seed | 0) || 123456789 }; }
  function rnd(g) {
    g.a = (g.a + 0x6D2B79F5) | 0;
    var t = Math.imul(g.a ^ (g.a >>> 15), 1 | g.a);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  }
  function clamp(v, a, b) { return v < a ? a : v > b ? b : v; }
  function dist(ax, az, bx, bz) { var dx = ax - bx, dz = az - bz; return Math.sqrt(dx * dx + dz * dz); }
  function clone(o) { return JSON.parse(JSON.stringify(o)); }
  function angleDiff(a, b) { var d = (b - a) % (Math.PI * 2); if (d > Math.PI) d -= Math.PI * 2; if (d < -Math.PI) d += Math.PI * 2; return d; }
  function pointInRect(x, z, r, pad) { pad = pad || 0; return x > r.x0 - pad && x < r.x1 + pad && z > r.z0 - pad && z < r.z1 + pad; }

  var SIT_ACTS = { sit_tv: 1, eat: 1, learn: 1, read: 1, read_culture: 1, chat_sit: 1, balcony_sit: 1, rest: 1 };

  /* ------------------------------------------------------------ the record */
  // يكمل أي حقول ناقصة في السجل (ترقية/تلف) دون أن يمس ما هو موجود.
  function normalizeRecord(rec, fallbackId) {
    rec = rec && typeof rec === 'object' ? rec : {};
    rec.schema = SCHEMA;
    rec.id = rec.id || fallbackId;
    rec.identity = rec.identity || {};
    rec.identity.name = rec.identity.name || rec.id;
    rec.identity.nameAr = rec.identity.nameAr || rec.identity.name;
    rec.identity.color = rec.identity.color || '#4f9fd9';
    rec.personality = rec.personality || {};
    var t = rec.personality.traits = rec.personality.traits || {};
    ['curiosity', 'sociability', 'energy', 'discipline', 'calm', 'humor'].forEach(function (k) {
      if (typeof t[k] !== 'number') t[k] = 0.5;
    });
    rec.routine = rec.routine || {};
    if (typeof rec.routine.wakeHour !== 'number') rec.routine.wakeHour = 7;
    if (typeof rec.routine.sleepHour !== 'number') rec.routine.sleepHour = 23;
    rec.routine.weights = rec.routine.weights || {};
    rec.memory = rec.memory || { source: 'local', private: [] };
    rec.memory.private = rec.memory.private || [];
    rec.knowledge = rec.knowledge || [];
    rec.experiences = rec.experiences || [];
    rec.skills = rec.skills || [];
    rec.relations = rec.relations || {};
    rec.goals = rec.goals || [];
    rec.dialogue = rec.dialogue || {};
    rec.state = rec.state || {};
    rec.state.mood = typeof rec.state.mood === 'number' ? rec.state.mood : 0.6;
    rec.state.needs = rec.state.needs || { energy: 0.8, hunger: 0.3, social: 0.6 };
    rec.state.rng = rec.state.rng || (hashStr(rec.id) | 0);
    rec.state.recent = rec.state.recent || [];
    rec.activityLog = rec.activityLog || [];
    rec.growth = rec.growth || { xp: 0, level: 1, counters: {} };
    rec.growth.counters = rec.growth.counters || {};
    rec.meta = rec.meta || { createdAt: 0, updatedAt: 0 };
    return rec;
  }
  function hashStr(s) { var h = 2166136261; for (var i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 16777619); } return h | 0; }

  /* ----------------------------------------------------------------- graph */
  var ADJ = {};
  function buildAdj() {
    Object.keys(L.nodes).forEach(function (id) { ADJ[id] = []; });
    L.edges.forEach(function (e) {
      var a = L.nodes[e[0]], b = L.nodes[e[1]];
      var w = dist(a.x, a.z, b.x, b.z);
      ADJ[e[0]].push({ to: e[1], w: w });
      ADJ[e[1]].push({ to: e[0], w: w });
    });
  }
  buildAdj();

  function houseOfNode(nid) { var n = L.nodes[nid]; return n && n.owner != null ? L.houses[n.owner] : null; }

  /* ------------------------------------------------------------- the world */
  function World(records, opts) {
    opts = opts || {};
    this.layout = L;
    this.opts = opts;
    this.minutesPerSecond = opts.minutesPerSecond || 1.2;
    this.clock = { minutes: typeof opts.startMinutes === 'number' ? opts.startMinutes : 8 * 60 + 30 };
    this.permits = {};           // آلية زيارة مستقبلية: غير مفعّلة افتراضياً (لا تلغي الملكية)
    this.listeners = [];
    this.robots = [];
    this.byId = {};
    this.pairCool = {};
    this.stats = { trespassBlocked: 0, interactions: 0, bubbles: 0, planFails: 0, repaired: 0 };
    this.ball = { x: 27, z: 34.25, y: 0.2, state: 'rest', owner: null, t: 0, from: null, to: null, next: 0, kick: 0 };
    this.dirty = {};
    this.time = 0;
    this.saveTimer = 0;
    // حالة المجتمع المشتركة (مباريات، سجلات الجامعة والسوق، مخزون، دروس مستوردة)
    this.society = Soc.Society.ensureSociety(opts.society);
    this.societyDirty = false;
    this.match = null;
    this.matchHour = typeof opts.matchHour === 'number' ? opts.matchHour : 14.75;
    this.dayState = { lastDay: -1, lastHour: -1 };
    if (this.society.matchInProgress) { this.society.abortedMatches++; this.society.matchInProgress = null; this.societyDirty = true; }
    var self = this;
    // بذور الشخصيات الحالية (اختيارية): تُستعمل لترحيل السجلات القديمة إلى الهوية الجديدة دون مسح بياناتها.
    this.seedById = {};
    (opts.seeds || []).forEach(function (sd) { if (sd && sd.id) self.seedById[sd.id] = sd; });
    (records || []).forEach(function (rec, i) { self._addRobot(rec, i); });
  }

  World.prototype.on = function (fn) { this.listeners.push(fn); };
  World.prototype._emit = function (type, data) {
    data = data || {}; data.type = type;
    for (var i = 0; i < this.listeners.length; i++) { try { this.listeners[i](data); } catch (e) {} }
  };
  World.prototype.hour = function () { return (this.clock.minutes / 60) % 24; };
  World.prototype.dayNumber = function () { return Math.floor(this.clock.minutes / 1440); };

  World.prototype._house = function (r) { return L.houses[r.houseIdx]; };
  World.prototype._allowed = function (r, nid) {
    var n = L.nodes[nid];
    if (!n) return false;
    if (n.owner == null) return true;
    var h = L.houses[n.owner];
    if (r.rec.identity.keyId === h.lockId) return true;
    var p = this.permits[r.id];
    return !!(p && p[n.owner] && p[n.owner] > this.clock.minutes);
  };

  World.prototype._addRobot = function (rec, idx) {
    rec = normalizeRecord(rec, 'robot_' + idx);
    var houseIdx = -1;
    for (var i = 0; i < L.houses.length; i++) if (L.houses[i].lockId === rec.identity.keyId) houseIdx = i;
    if (houseIdx < 0) {
      // سجل بلا مفتاح صالح: لا يُعطى منزلاً لا يملكه؛ يُستخدم منزله المصرَّح في identity.houseId إن وُجد مفتاحه.
      throw new Error('record ' + rec.id + ' has no valid house key');
    }
    if (this.byId[rec.id]) throw new Error('duplicate robot id ' + rec.id);
    var r = {
      rec: rec, id: rec.id, houseIdx: houseIdx,
      x: 0, z: 0, heading: 0, targetHeading: 0, speed: 2.2,
      nodeA: null, nodeB: null, path: [], pi: 0,
      plan: [], step: null, act: 'idle', place: null, spot: null, indoors: false,
      pose: 'stand', poseY: 0, bubble: null, bubbleSeq: 0,
      rng: { a: rec.state.rng | 0 }, until: 0, inter: null, resume: null, summoned: null,
      anim: Math.random() * 6, tilt: 0, playT: 0, kick: 0, lastAct: null, cool: 0, lineIdx: {}
    };
    r.speed = 2.0 + rec.personality.traits.energy * 1.0;
    this.robots.push(r);
    this.byId[r.id] = r;
    Soc.Society.ensureAgent(this, rec);
    Econ.ensure(this, rec);
    this._place(r);
    return r;
  };

  // يضع الروبوت في موقعه المحفوظ إن كان صالحاً، وإلا عند منزله.
  World.prototype._place = function (r) {
    var loc = r.rec.state.location;
    var ok = loc && isFinite(loc.x) && isFinite(loc.z) &&
      loc.x > L.BOUNDS.x0 && loc.x < L.BOUNDS.x1 && loc.z > L.BOUNDS.z0 && loc.z < L.BOUNDS.z1;
    if (ok) {
      // موقع داخل منزل غيره = تلف أو تلاعب: يُصلَح.
      for (var i = 0; i < L.houses.length; i++) {
        if (i !== r.houseIdx && pointInRect(loc.x, loc.z, L.houses[i].rect, 0.1)) { ok = false; this.stats.repaired++; }
      }
    }
    var nid = null;
    if (ok) {
      r.x = loc.x; r.z = loc.z;
      nid = this._nearestAllowed(r, r.x, r.z, 6);
      if (!nid) ok = false;
    }
    if (!ok) {
      var h = this._house(r);
      var bedSpot = null;
      h.spots.forEach(function (s) { if (s.act === 'sleep') bedSpot = s; });
      r.x = bedSpot.x; r.z = bedSpot.z; nid = bedSpot.node;
    }
    r.nodeA = r.nodeB = nid;
    r.heading = r.targetHeading = typeof r.rec.state.heading === 'number' ? r.rec.state.heading : 0;
    r.indoors = L.nodes[nid].owner != null;
    r.act = 'idle'; r.step = null; r.plan = [];
  };

  World.prototype._nearestAllowed = function (r, x, z, maxD) {
    var best = null, bd = maxD == null ? 1e9 : maxD;
    var ids = Object.keys(L.nodes);
    for (var i = 0; i < ids.length; i++) {
      var n = L.nodes[ids[i]];
      if (!this._allowed(r, n.id)) continue;
      var d = dist(x, z, n.x, n.z);
      if (d < bd) { bd = d; best = n.id; }
    }
    return best;
  };

  /* ------------------------------------------------------------ pathfinding */
  // Dijkstra يحترم الملكية: لا يمرّ عبر عقدة منزل لا يملك الروبوت مفتاحه.
  World.prototype._route = function (r, from, to) {
    if (from === to) return [from];
    var distv = {}, prev = {}, done = {}, open = [from];
    distv[from] = 0;
    while (open.length) {
      var bi = 0;
      for (var i = 1; i < open.length; i++) if (distv[open[i]] < distv[open[bi]]) bi = i;
      var u = open.splice(bi, 1)[0];
      if (done[u]) continue;
      done[u] = true;
      if (u === to) break;
      var adj = ADJ[u];
      for (var k = 0; k < adj.length; k++) {
        var v = adj[k].to;
        if (done[v] || !this._allowed(r, v)) continue;
        var nd = distv[u] + adj[k].w;
        if (distv[v] === undefined || nd < distv[v]) { distv[v] = nd; prev[v] = u; open.push(v); }
      }
    }
    if (!done[to]) return null;
    var out = [to], c = to;
    while (c !== from) { c = prev[c]; out.push(c); }
    out.reverse();
    return out;
  };

  // يخطط من الموضع الحالي (قد يكون وسط حافة) إلى عقدة هدف.
  World.prototype._planTo = function (r, target) {
    var cands = r.nodeA === r.nodeB ? [r.nodeA] : [r.nodeA, r.nodeB];
    var best = null, bc = 1e9, self = this;
    cands.forEach(function (c) {
      if (!c || !self._allowed(r, c)) return;
      var rt = self._route(r, c, target);
      if (!rt) return;
      var len = dist(r.x, r.z, L.nodes[c].x, L.nodes[c].z);
      for (var i = 0; i + 1 < rt.length; i++) len += dist(L.nodes[rt[i]].x, L.nodes[rt[i]].z, L.nodes[rt[i + 1]].x, L.nodes[rt[i + 1]].z);
      if (len < bc) { bc = len; best = rt; }
    });
    if (!best) {
      // الروبوت محاصَر على عقدة غير مسموحة (تلف): يُعاد لأقرب عقدة مسموحة.
      var na = this._nearestAllowed(r, r.x, r.z, 1e9);
      if (na && na !== r.nodeA) { r.nodeA = r.nodeB = na; var n2 = L.nodes[na]; r.x = n2.x; r.z = n2.z; this.stats.repaired++; return this._planTo(r, target); }
      this.stats.planFails++;
      return null;
    }
    return best;
  };

  /* ------------------------------------------------------------- activities */
  function spotsOf(world, place, act) {
    return place.spots.filter(function (s) { return !act || s.act === act; });
  }
  World.prototype._houseSpot = function (r, id) {
    var h = this._house(r), full = 'h' + h.idx + ':' + id, out = null;
    h.spots.forEach(function (s) { if (s.id === full) out = s; });
    return out;
  };
  World.prototype._pick = function (r, list) { return list[Math.floor(rnd(r.rng) * list.length) % list.length]; };
  World.prototype._range = function (r, a, b) { return a + rnd(r.rng) * (b - a); };

  function G(spot) { return { t: 'goto', node: spot.node, spot: spot }; }
  function D(act, minutes, spot, extra) { var s = { t: 'do', act: act, minutes: minutes, spot: spot || null }; if (extra) for (var k in extra) s[k] = extra[k]; return s; }

  World.prototype._buildPlan = function (r, id) {
    var self = this, h = this._house(r), P = L.places, plan = [], s;
    function hs(n) { return self._houseSpot(r, n); }
    switch (id) {
      case 'sleep': {
        s = hs('bed');
        plan = [G(s), D('sleep', 0, s, { untilWake: true })];
        break;
      }
      case 'home_chill': {
        s = this._pick(r, [hs('sofa'), hs('sofa'), hs('tv')]);
        plan = [G(s), D(s.act, this._range(r, 40, 90), s)];
        break;
      }
      case 'home_cook_eat': {
        var st = hs('stove'), tb = hs('table');
        plan = [G(hs('fridge')), D('fridge', this._range(r, 3, 6), hs('fridge')), G(st), D('cook', this._range(r, 15, 25), st), G(tb), D('eat', this._range(r, 20, 30), tb, { feed: true })];
        break;
      }
      case 'home_balcony': {
        var br = hs('balRail'), bc = hs('balChair');
        plan = [G(br), D('observe', this._range(r, 8, 18), br), G(bc), D('balcony_sit', this._range(r, 20, 45), bc)];
        break;
      }
      case 'home_wander': {
        var rooms = ['stand', 'bedside', 'sofa', 'fridge', 'balRail'];
        var n = 2 + Math.floor(rnd(r.rng) * 2);
        for (var i = 0; i < n; i++) { s = hs(this._pick(r, rooms)); plan.push(G(s)); plan.push(D(s.act === 'sit_tv' ? 'stand' : s.act, this._range(r, 4, 14), s)); }
        if (rnd(r.rng) < 0.35) { s = hs('toilet'); plan.push(G(s)); plan.push(D('wash', this._range(r, 3, 6), s)); }
        break;
      }
      case 'stroll': {
        var nodes = this._strollNodes(r, 2 + Math.floor(rnd(r.rng) * 2));
        nodes.forEach(function (nid) {
          plan.push({ t: 'goto', node: nid, spot: null });
          plan.push(D('observe', self._range(r, 2, 6), null, { look: true }));
        });
        break;
      }
      case 'observe': {
        plan = [D('observe', this._range(r, 8, 18), null, { look: true })];
        break;
      }
      case 'rest': {
        var b = this._pick(r, L.benches);
        s = { id: b.id, node: b.node, x: b.x, z: b.z, fx: b.fx, fz: b.fz, act: 'rest' };
        plan = [G(s), D('rest', this._range(r, 25, 50), s, { restore: true })];
        break;
      }
      case 'univ': {
        var seats = spotsOf(this, P.univ, 'learn'), reads = spotsOf(this, P.univ, 'read');
        s = this._pick(r, seats);
        plan = [G(s), D('learn', this._range(r, 70, 120), s)];
        if (rnd(r.rng) < 0.5) { var rd = this._pick(r, reads); plan.push(G(rd)); plan.push(D('read', this._range(r, 25, 45), rd)); }
        if (rnd(r.rng) < 0.4) { var yb = this._pick(r, P.univ.spots.filter(function (q) { return q.act === 'chat_sit'; })); plan.push(G(yb)); plan.push(D('chat_sit', this._range(r, 10, 20), yb)); }
        break;
      }
      case 'culture': {
        var cs = spotsOf(this, P.culture, 'read_culture'), sh = spotsOf(this, P.culture, 'observe');
        s = this._pick(r, cs);
        plan = [G(s), D('read_culture', this._range(r, 30, 60), s)];
        if (sh.length && rnd(r.rng) < 0.4) { var bs = this._pick(r, sh); plan.push(G(bs)); plan.push(D('observe', this._range(r, 4, 9), bs, { look: true })); }
        break;
      }
      case 'market': {
        var stalls = spotsOf(this, P.market, 'shop');
        var k = 2 + Math.floor(rnd(r.rng) * 2);
        var rf = function () { return rnd(r.rng); };
        for (var j = 0; j < k; j++) {
          var sid = Soc.Market.chooseShop(this, this.society, r.rec, rf);
          var cands = stalls.filter(function (q) { return q.shop === sid; });
          s = cands.length ? cands[0] : this._pick(r, stalls);
          plan.push(G(s)); plan.push(D('shop', this._range(r, 6, 14), s, { shopId: s.shop || sid }));
        }
        break;
      }
      case 'stadium_play': {
        var pn = this._pick(r, P.stadium.spots.filter(function (q) { return q.act === 'play'; }));
        plan = [G(pn), D('play', this._range(r, 40, 80), pn, { play: true })];
        break;
      }
      case 'stadium_watch': {
        var w = this._pick(r, P.stadium.spots.filter(function (q) { return q.act === 'watch_game'; }));
        plan = [G(w), D('watch_game', this._range(r, 30, 70), w)];
        break;
      }
      case 'meet': {
        var tgt = this._meetTarget(r);
        if (!tgt) return null;
        plan = [{ t: 'goto', node: tgt, spot: null, meet: true }, D('observe', 4, null, { look: true })];
        break;
      }
      default: return null;
    }
    return plan;
  };

  World.prototype._strollNodes = function (r, n) {
    var pool = Object.keys(L.nodes).filter(function (id) { return L.nodes[id].kind === 'street' && /^(st1|st2|avW|avE)/.test(id); });
    var out = [];
    for (var i = 0; i < n; i++) out.push(this._pick(r, pool));
    return out;
  };
  World.prototype._meetTarget = function (r) {
    var cands = this.robots.filter(function (o) { return o !== r && !o.indoors && !o.summoned && o.act !== 'sleep'; });
    if (!cands.length) return null;
    var o = this._pick(r, cands);
    var nid = this._nearestAllowed(r, o.x, o.z, 8);
    return nid;
  };

  var OPEN = { univ: [8, 17], market: [9, 20], stadium: [10, 22], culture: [9, 21] };

  World.prototype._isNight = function (r) {
    var h = this.hour(), s = r.rec.routine.sleepHour, w = r.rec.routine.wakeHour;
    return s > w ? (h >= s || h < w) : (h >= s && h < w);
  };
  World.prototype._open = function (placeId, margin) {
    var h = this.hour(), o = OPEN[placeId];
    return h >= o[0] && h < o[1] - (margin || 0);
  };

  World.prototype._choose = function (r) {
    var rec = r.rec, w = rec.routine.weights, needs = rec.state.needs, t = rec.personality.traits;
    if (this._isNight(r)) return 'sleep';
    var cand = {
      home_chill: w.home_chill, home_cook_eat: w.home_cook_eat, home_balcony: w.home_balcony,
      home_wander: w.home_wander, stroll: w.stroll, observe: w.observe, rest: w.rest,
      univ: this._open('univ', 1.5) ? w.univ : 0,
      market: this._open('market', 1) ? w.market : 0,
      stadium_play: this._open('stadium', 1.5) ? w.stadium_play : 0,
      stadium_watch: this._open('stadium', 1) ? w.stadium_watch : 0,
      meet: w.meet,
      culture: this._open('culture', 1) ? (w.culture != null ? w.culture : Math.max(0.4, 0.5 * (w.univ || 0))) : 0
    };
    var hour = this.hour();
    this._serverBias(r, cand);
    if (cand.univ) {
      var nt = Soc.Uni.nextTask(rec, this.society);
      if (!nt || nt.type === 'waiting') cand.univ *= 0.25;
      else if (rec.mind.lastStudyDay !== this.dayNumber() && hour >= 9) cand.univ *= 6; // حصة دراسية يومية على الأقل ما دام عنده مهمة
    }
    if (needs.hunger > 0.7) { cand.home_cook_eat = (cand.home_cook_eat || 1) * 5; cand.market = (cand.market || 0) * 1.5; }
    else if (needs.hunger < 0.35) cand.home_cook_eat = (cand.home_cook_eat || 0) * 0.15;
    if (needs.energy < 0.3) { cand.rest = (cand.rest || 1) * 4; cand.home_chill = (cand.home_chill || 1) * 3; cand.stadium_play = 0; cand.stroll = (cand.stroll || 0) * 0.3; }
    if (needs.social < 0.35) { cand.meet = (cand.meet || 0.4) * 4; cand.market = (cand.market || 0) * 1.5; cand.stadium_watch = (cand.stadium_watch || 0) * 1.5; }
    // قرب موعد النوم: العودة للمنزل
    var toSleep = (rec.routine.sleepHour - hour + 24) % 24;
    if (toSleep < 2) { ['univ', 'market', 'stadium_play', 'stadium_watch', 'stroll', 'meet', 'culture'].forEach(function (k) { cand[k] = 0; }); cand.home_chill = (cand.home_chill || 1) * 2; }
    // لا نكرر نشاطاً متتالياً
    var rec3 = rec.state.recent || [];
    var total = 0, keys = Object.keys(cand);
    keys.forEach(function (k) {
      var v = cand[k] || 0;
      if (rec3[rec3.length - 1] === k) v *= 0.2;
      else if (rec3.indexOf(k) >= 0) v *= 0.6;
      cand[k] = v; total += v;
    });
    if (total <= 0) return 'home_chill';
    var pickv = rnd(r.rng) * total, acc = 0;
    for (var i = 0; i < keys.length; i++) { acc += cand[keys[i]]; if (pickv <= acc) return keys[i]; }
    return 'home_chill';
  };

  World.prototype._startActivity = function (r, id) {
    var plan = this._buildPlan(r, id);
    if (!plan) { plan = this._buildPlan(r, 'home_chill'); id = 'home_chill'; }
    r.plan = plan; r.step = null; r.act = id;
    var rc = r.rec.state.recent; rc.push(id); while (rc.length > 4) rc.shift();
    this._log(r, 'activity', id);
    this._emit('activity', { id: r.id, activity: id });
    this.dirty[r.id] = true;
  };

  /* ------------------------------------------------------------- logging etc */
  World.prototype._log = function (r, kind, text, place) {
    var log = r.rec.activityLog;
    log.push({ t: Math.round(this.clock.minutes), k: kind, x: text, p: place || r.place || null });
    while (log.length > LOG_CAP) log.shift();
  };
  World.prototype._xp = function (r, n, counter) {
    var g = r.rec.growth;
    g.xp += n; g.level = 1 + Math.floor(g.xp / 100);
    if (counter) { g.counters[counter] = (g.counters[counter] || 0) + 1; var IL = { play: ['football', 'كرة القدم'], meetings: ['people', 'الحديث مع الناس'], shopping: ['shopping', 'التسوق'] }[counter]; if (IL) Soc.Society.noteInterest(this, r.rec, IL[0], IL[1]); }
    this.dirty[r.id] = true;
  };
  World.prototype._addExp = function (r, type, text, place) {
    Soc.Mind.addExperience(this, r.rec, { type: type, text: text, place: place || null, importance: 0.4 });
    this.dirty[r.id] = true;
  };
  World.prototype._say = function (r, text, kind, ttl) {
    ttl = ttl || clamp(2.6 + text.length * 0.07, 3.2, 9);
    r.bubble = { text: text, kind: kind || 'rules', ttl: ttl, total: ttl, seq: ++r.bubbleSeq };
    this.stats.bubbles++;
    this._emit('bubble', { id: r.id, text: text, kind: r.bubble.kind });
  };
  World.prototype._line = function (r, key, place) {
    var d = r.rec.dialogue, list = null;
    if (key === 'talk') list = (d.talk && (d.talk[place] || d.talk.street)) || null;
    else list = d[key];
    if (!list || !list.length) list = DEFAULT_LINES[key === 'talk' ? 'talk' : key] || ['…'];
    var last = r.lineIdx[key + ':' + place];
    var idx = Math.floor(rnd(r.rng) * list.length);
    if (list.length > 1 && idx === last) idx = (idx + 1) % list.length;
    r.lineIdx[key + ':' + place] = idx;
    return list[idx];
  };
  var DEFAULT_LINES = {
    greet: ['مرحباً!'], reply: ['أهلاً بك'], talk: ['الجو لطيف اليوم'], farewell: ['إلى اللقاء']
  };

  /* -------------------------------------------------------------- main step */
  World.prototype.update = function (dt) {
    if (dt <= 0) return;
    if (dt > 0.25) dt = 0.25;
    this.time += dt;
    this.clock.minutes += dt * this.minutesPerSecond;
    var i;
    this._societyTick(dt);
    this._pumpServerQueue(dt);
    for (i = 0; i < this.robots.length; i++) this._stepRobot(this.robots[i], dt);
    this._checkEncounters(dt);
    this._updateBall(dt);
    for (i = 0; i < this.robots.length; i++) {
      var r = this.robots[i];
      if (r.bubble) { r.bubble.ttl -= dt; if (r.bubble.ttl <= 0 && r.bubble.kind !== 'thinking') r.bubble = null; }
      if (r.cool > 0) r.cool -= dt;
      this._needs(r, dt);
    }
  };

  World.prototype._needs = function (r, dt) {
    var n = r.rec.state.needs, m = dt * this.minutesPerSecond;
    n.hunger = clamp(n.hunger + 0.0016 * m, 0, 1);
    n.social = clamp(n.social - 0.0007 * m, 0, 1);
    var resting = r.pose === 'sit' || r.pose === 'lie';
    var gain = r.pose === 'lie' ? 0.006 : resting ? 0.003 : 0;
    var loss = r.pose === 'walk' || r.pose === 'run' ? 0.0009 : 0;
    n.energy = clamp(n.energy + (gain - loss) * m, 0, 1);
  };

  World.prototype._stepRobot = function (r, dt) {
    r.anim += dt;
    if (r.mt) {
      if (r.mt.phase === 'play' || r.mt.phase === 'over') return this._stepMatchRobot(r, dt);
      if (r.mt.ready) { r.pose = 'stand'; r.poseY = 0; this._turn(r, dt, 6); return; }
      if (!r.step && !r.plan.length) { r.mt.ready = true; return; }
    } else
    if (r.inter) return this._stepInteraction(r, dt);
    if (r.summoned) return this._stepSummoned(r, dt);

    // انتهاء النشاط الحالي أو بدء جديد
    if (!r.step) {
      if (!r.plan.length) {
        // الليل يقطع أي نشاط: عودة وتنويم
        if (r.act !== 'sleep' || !this._isNight(r)) this._startActivity(r, this._choose(r));
        else this._startActivity(r, 'sleep');
      }
      r.step = r.plan.shift();
      if (!r.step) return;
      if (r.step.t === 'goto') {
        var path = this._planTo(r, r.step.node);
        if (!path) { r.step = null; r.plan = []; r.act = 'idle'; return; }
        r.path = path; r.pi = 0;
        // أول عقدة قد تكون خلفنا إن كنا على عقدتها
        this._advancePastReached(r);
      } else if (r.step.t === 'do') {
        var sp = r.step.spot;
        if (sp && dist(r.x, r.z, sp.x, sp.z) > 0.35) {
          // لا نقفز إلى النقطة (مثلاً عند استئناف لعب بعد حوار): نمشي إليها أولاً.
          r.plan.unshift(r.step);
          r.step = G(sp);
          var path2 = this._planTo(r, sp.node);
          if (!path2) { r.step = null; r.plan = []; r.act = 'idle'; return; }
          r.path = path2; r.pi = 0;
          this._advancePastReached(r);
        } else {
          this._beginDo(r, r.step);
        }
      }
    }
    var st = r.step;
    if (!st) return;
    if (st.t === 'goto') this._walk(r, dt);
    else if (st.t === 'do') this._doing(r, st, dt);
    // نوم يُقطع إن تغيّر الوقت (الاستيقاظ)
  };

  World.prototype._advancePastReached = function (r) {
    // لو الروبوت واقف تماماً على العقدة الأولى نتجاوزها.
    while (r.pi < r.path.length) {
      var n = L.nodes[r.path[r.pi]];
      if (dist(r.x, r.z, n.x, n.z) < 0.05) { r.nodeA = r.nodeB = n.id; r.pi++; } else break;
    }
    if (r.pi >= r.path.length) this._arrive(r);
  };

  World.prototype._walk = function (r, dt) {
    if (r.pi >= r.path.length) { this._arrive(r); return; }
    var nid = r.path[r.pi], n = L.nodes[nid];
    // دفاع إضافي: لا نخطو نحو عقدة منزل لا نملك مفتاحها
    if (!this._allowed(r, nid)) {
      this.stats.trespassBlocked++;
      this._emit('trespass_blocked', { id: r.id, node: nid });
      r.step = null; r.plan = []; r.path = []; return;
    }
    r.nodeB = nid;
    var dx = n.x - r.x, dz = n.z - r.z, d = Math.sqrt(dx * dx + dz * dz);
    var sp = r.speed * (r.step && r.step.meet ? 1.1 : 1);
    var move = sp * dt;
    r.pose = 'walk'; r.poseY = 0;
    if (d > 0.001) r.targetHeading = Math.atan2(dx, dz);
    this._turn(r, dt, 9);
    if (move >= d) {
      r.x = n.x; r.z = n.z; r.nodeA = nid; r.pi++;
      this._onNode(r, n);
      if (r.pi >= r.path.length) this._arrive(r);
    } else {
      r.x += dx / d * move; r.z += dz / d * move;
      if (d - move < 0) r.nodeA = nid;
      // أول مسافة بعد مغادرة العقدة: نحافظ على nodeA السابق كبداية الحافة
    }
  };

  World.prototype._onNode = function (r, n) {
    var was = r.indoors;
    r.indoors = n.owner != null;
    if (!was && r.indoors) { this._emit('enter_home', { id: r.id, house: n.owner }); this._log(r, 'enter', 'house_' + n.owner); }
    else if (was && !r.indoors) { this._emit('exit_home', { id: r.id, house: r.houseIdx }); this._log(r, 'exit', 'house_' + r.houseIdx); }
    // تحديد المكان العام الحالي
    var pl = null;
    if (n.id.indexOf('univ:') === 0) pl = 'univ'; else if (n.id.indexOf('mk:') === 0) pl = 'market'; else if (n.id.indexOf('sd:') === 0) pl = 'stadium'; else if (n.id.indexOf('cu:') === 0) pl = 'culture';
    else if (n.owner != null) pl = 'house'; else pl = 'street';
    if (pl !== r.place) { r.place = pl; if (pl === 'univ' || pl === 'market' || pl === 'stadium' || pl === 'culture') { this._log(r, 'arrive', pl, pl); this._addExpOnce(r, pl); Soc.Mind.visit(this, r.rec, pl, { univ: 'الجامعة', market: 'السوق', stadium: 'الملعب', culture: 'دار الثقافة' }[pl]); } }
  };
  World.prototype._addExpOnce = function (r, pl) {
    var c = r.rec.growth.counters, key = 'visit_' + pl;
    c[key] = (c[key] || 0) + 1;
    if (c[key] === 1) {
      var names = { univ: 'الجامعة', market: 'السوق', stadium: 'الملعب', culture: 'دار الثقافة' };
      this._addExp(r, 'visited', 'زرتُ ' + names[pl] + ' لأول مرة في هذا العالم', pl);
    }
  };

  World.prototype._arrive = function (r) {
    var st = r.step;
    r.step = null; r.path = [];
    r.nodeB = r.nodeA;
    if (st && st.t === 'goto' && st.spot) {
      var s = st.spot;
      r.x = s.x; r.z = s.z;
      r.targetHeading = Math.atan2(s.fx, s.fz);
    }
  };

  World.prototype._turn = function (r, dt, rate) {
    var d = angleDiff(r.heading, r.targetHeading);
    var k = clamp(rate * dt, 0, 1);
    r.heading += d * k;
  };

  World.prototype._beginDo = function (r, st) {
    var s = st.spot;
    if (s) { r.x = s.x; r.z = s.z; r.targetHeading = Math.atan2(s.fx, s.fz); r.nodeA = r.nodeB = s.node; }
    var mins = st.minutes;
    if (st.untilWake) {
      var h = this.hour(), w = r.rec.routine.wakeHour;
      mins = ((w - h + 24) % 24) * 60;
      if (mins < 1) mins = 1;
    }
    // الأماكن العامة تُغلق: لا نبقى بعد الإغلاق
    var cap = this._closeCap(r, st.act);
    if (cap != null && mins > cap) mins = Math.max(2, cap);
    st.left = mins;
    r.act = st.act === 'observe' || st.act === 'stand' ? r.act : r.act;
    r.curAct = st.act;
    r.spot = s ? s.id : null;
    r.pose = SIT_ACTS[st.act] ? 'sit' : st.act === 'sleep' ? 'lie' : st.act === 'play' ? 'run' : st.act === 'cook' ? 'cook' : st.act === 'shop' ? 'shop' : st.act === 'fridge' ? 'cook' : 'stand';
    r.poseY = r.pose === 'sit' ? -0.28 : r.pose === 'lie' ? 0.35 : 0;
    r.playT = 0;
    st.lookT = 0;
    this._emit('do', { id: r.id, act: st.act });
    if (st.act === 'sleep') { this._log(r, 'sleep', ''); }
  };

  World.prototype._closeCap = function (r, act) {
    var pid = act === 'learn' || act === 'read' || act === 'chat_sit' ? 'univ' : act === 'read_culture' ? 'culture' : act === 'shop' ? 'market' : act === 'play' || act === 'watch_game' ? 'stadium' : null;
    if (!pid) return null;
    var h = this.hour(), close = OPEN[pid][1];
    var left = (close - h) * 60;
    return left > 0 ? left : 1;
  };

  World.prototype._doing = function (r, st, dt) {
    var m = dt * this.minutesPerSecond;
    st.left -= m;
    var needs = r.rec.state.needs;
    if (st.feed) needs.hunger = clamp(needs.hunger - 0.02 * m, 0, 1);
    if (st.act === 'cook') needs.hunger = clamp(needs.hunger - 0.004 * m, 0, 1);
    if (st.act === 'shop') needs.hunger = clamp(needs.hunger - 0.002 * m, 0, 1);
    if (st.act === 'learn' || st.act === 'read' || st.act === 'read_culture') {
      st.xpT = (st.xpT || 0) + m;
      if (st.xpT >= 20) { st.xpT = 0; this._xp(r, 2, 'study'); this._skillUp(r, st.act === 'read' ? 'reading' : null); }
    }
    if (st.act === 'play') { st.xpT = (st.xpT || 0) + m; if (st.xpT >= 25) { st.xpT = 0; this._xp(r, 2, 'play'); this._skillUp(r, 'football'); } }
    this._turn(r, dt, 6);
    if (st.act === 'observe' || st.look) {
      // التفات هادئ حول المكان
      st.lookT = (st.lookT || 0) + dt;
      r.targetHeading = r.heading + Math.sin(st.lookT * 0.9 + r.anim) * 0.02 + (Math.floor(st.lookT / 2.5) % 2 ? 0.014 : -0.014);
    }
    if (st.act === 'play') this._stepPlay(r, st, dt);
    if (st.act === 'watch_game') {
      var b = this.ball;
      r.targetHeading = Math.atan2(b.x - r.x, b.z - r.z);
    }
    // التوقف عند استدعاء أو لقاء يتم في مكان آخر
    if (st.act === 'sleep' && !this._isNight(r) && st.left > 3) st.left = 0;
    if (st.left <= 0) {
      if (st.restore) r.rec.state.needs.energy = clamp(r.rec.state.needs.energy + 0.25, 0, 1);
      if (st.act === 'learn') this._finishStudy(r, st);
      if (st.act === 'shop' && st.shopId) this._finishShop(r, st);
      r.step = null;
      r.pose = 'stand'; r.poseY = 0; r.spot = null; r.curAct = null;
      if (st.act === 'sleep') this._log(r, 'wake', '');
      this.dirty[r.id] = true;
    }
  };

  World.prototype._skillUp = function (r, preferred) {
    var sk = r.rec.skills;
    if (!sk.length) return;
    var s = null, i;
    if (preferred) for (i = 0; i < sk.length; i++) if (sk[i].id === preferred) s = sk[i];
    if (!s) s = sk[Math.floor(rnd(r.rng) * sk.length) % sk.length];
    s.level = Math.round(clamp(s.level + 0.01, 0, 1) * 1000) / 1000;
    this.dirty[r.id] = true;
  };

  /* ---------------------------------------------------------------- football */
  World.prototype._stepPlay = function (r, st, dt) {
    r.playT += dt;
    r.pose = 'run';
    if (!st.playTo || r.playT > st.nextMove) {
      var P = L.places.stadium;
      var near = P.pitchNodes.filter(function (nid) { return nid !== r.nodeA; });
      var pickNode = this._pick(r, near);
      var path = this._planTo(r, pickNode);
      if (path) { r.path = path; r.pi = 0; st.playTo = pickNode; st.nextMove = r.playT + this._range(r, 2.5, 5); }
      else st.nextMove = r.playT + 2;
    }
    // نتحرك عبر المسار الحالي (قصير داخل الملعب)
    if (r.path && r.pi < r.path.length) {
      var n = L.nodes[r.path[r.pi]];
      var dx = n.x - r.x, dz = n.z - r.z, d = Math.sqrt(dx * dx + dz * dz);
      var mv = r.speed * 1.15 * dt;
      if (d > 0.01) r.targetHeading = Math.atan2(dx, dz);
      if (mv >= d) { r.x = n.x; r.z = n.z; r.nodeA = r.nodeB = n.id; r.pi++; }
      else { r.x += dx / d * mv; r.z += dz / d * mv; r.nodeB = n.id; }
    } else { r.pose = 'stand'; }
  };

  World.prototype._players = function () {
    return this.robots.filter(function (r) { return r.step && r.step.t === 'do' && r.step.act === 'play' && !r.inter && !r.summoned; });
  };

  World.prototype._updateBall = function (dt) {
    if (this.match && this.match.sim) return;
    var b = this.ball, ps = this._players(), P = L.places.stadium;
    var cx = P.center.x, cz = P.center.z;
    if (b.kick > 0) b.kick -= dt;
    if (!ps.length) {
      b.owner = null; b.state = 'rest';
      b.x += (cx - b.x) * Math.min(1, dt * 1.5); b.z += (cz - b.z) * Math.min(1, dt * 1.5); b.y = 0.2;
      return;
    }
    var i, owner = b.owner ? this.byId[b.owner] : null;
    if (owner && ps.indexOf(owner) < 0) { owner = null; b.owner = null; b.state = 'rest'; }
    if (b.state === 'flight') {
      b.t += dt / 0.9;
      var to = this.byId[b.to];
      var tx = to ? to.x + Math.sin(to.heading) * 0.6 : cx, tz = to ? to.z + Math.cos(to.heading) * 0.6 : cz;
      var tt = clamp(b.t, 0, 1);
      b.x = b.fx + (tx - b.fx) * tt; b.z = b.fz + (tz - b.fz) * tt; b.y = 0.25 + Math.sin(tt * Math.PI) * 1.0;
      if (b.t >= 1) { b.state = 'carried'; b.owner = b.to; b.next = this.time + this._rr(1.4, 3); b.y = 0.2; }
      return;
    }
    if (!owner) {
      // أقرب لاعب يستلم الكرة
      var best = null, bd = 1e9;
      for (i = 0; i < ps.length; i++) { var dd = dist(ps[i].x, ps[i].z, b.x, b.z); if (dd < bd) { bd = dd; best = ps[i]; } }
      if (bd < 1.4 || ps.length === 1) { b.owner = best.id; b.state = 'carried'; b.next = this.time + this._rr(1.4, 3); owner = best; }
      else { b.x += (best.x - b.x) * Math.min(1, dt * 2); b.z += (best.z - b.z) * Math.min(1, dt * 2); return; }
    }
    // الكرة عند قدم المالك
    var ox = owner.x + Math.sin(owner.heading) * 0.7, oz = owner.z + Math.cos(owner.heading) * 0.7;
    b.x += (ox - b.x) * Math.min(1, dt * 10); b.z += (oz - b.z) * Math.min(1, dt * 10); b.y = 0.2 + Math.abs(Math.sin(this.time * 6)) * 0.12;
    if (ps.length > 1 && this.time >= b.next) {
      var others = ps.filter(function (p) { return p !== owner; });
      var tgt = others[Math.floor(Math.random() * others.length) % others.length];
      b.state = 'flight'; b.t = 0; b.fx = b.x; b.fz = b.z; b.to = tgt.id; owner.kick = 0.35; b.kick = 0.35;
      owner.targetHeading = Math.atan2(tgt.x - owner.x, tgt.z - owner.z);
      this._emit('pass', { from: owner.id, to: tgt.id });
    }
  };
  World.prototype._rr = function (a, b) { return a + Math.random() * (b - a); };

  /* ------------------------------------------------------------ interactions */
  World.prototype._canMeet = function (r) {
    return !r.mt && !r.inter && !r.summoned && !r.indoors && r.cool <= 0 && r.curAct !== 'sleep' && r.act !== 'sleep';
  };

  World.prototype._checkEncounters = function (dt) {
    var rs = this.robots;
    for (var i = 0; i < rs.length; i++) {
      var a = rs[i];
      if (!this._canMeet(a)) continue;
      for (var j = i + 1; j < rs.length; j++) {
        var b = rs[j];
        if (!this._canMeet(b)) continue;
        if (dist(a.x, a.z, b.x, b.z) > 2.3) continue;
        var key = a.id < b.id ? a.id + '|' + b.id : b.id + '|' + a.id;
        var last = this.pairCool[key];
        var seeking = (a.step && a.step.meet) || (b.step && b.step.meet);
        if (last !== undefined && this.clock.minutes - last < 90 && !seeking) continue;
        var sa = a.rec.personality.traits.sociability, sb = b.rec.personality.traits.sociability;
        var rate = 0.25 + (sa + sb) * 0.7;
        if (Math.random() < 1 - Math.exp(-rate * dt)) {
          this.pairCool[key] = this.clock.minutes;
          this._beginInteraction(a, b);
          break;
        }
      }
    }
  };

  World.prototype._suspend = function (r) {
    r.resume = { step: r.step, plan: r.plan, act: r.act, pose: r.pose, poseY: r.poseY };
    r.step = null; r.plan = []; r.path = [];
  };
  World.prototype._resumeRobot = function (r) {
    var s = r.resume;
    r.resume = null;
    r.pose = 'stand'; r.poseY = 0;
    if (!s) return;
    r.act = s.act;
    // خطوة التنقل تُعاد حسابها من الموضع الحالي؛ خطوة النشاط تُستأنف
    r.plan = s.plan || [];
    r.step = null;
    if (s.step) {
      if (s.step.t === 'goto' || s.step.t === 'do') r.plan.unshift(s.step.t === 'do' && s.step.left != null && s.step.left > 0 ? D(s.step.act, s.step.left, s.step.spot, { shopId: s.step.shopId, feed: s.step.feed, restore: s.step.restore, play: s.step.play, look: s.step.look, untilWake: false }) : s.step);
    }
  };

  World.prototype._beginInteraction = function (a, b) {
    var place = a.place === b.place ? a.place : (a.place || b.place);
    var ctx = place === 'univ' || place === 'market' || place === 'stadium' ? place : 'street';
    this._suspend(a); this._suspend(b);
    var script = [
      [a, this._line(a, 'greet', ctx), 'greet'],
      [b, this._line(b, 'reply', ctx), 'reply'],
      [a, this._line(a, 'talk', ctx), 'talk'],
      [b, this._line(b, 'talk', ctx), 'talk'],
      [a, this._line(a, 'farewell', ctx), 'farewell']
    ];
    var inter = { a: a.id, b: b.id, ctx: ctx, script: script, idx: 0, t: 0, started: false, source: 'local' };
    a.inter = inter; b.inter = inter;
    this._requestDialogue(a, b, inter); // حوار من الخادم يحل محل الجمل المحلية إن وصل في الوقت المناسب
    a.pose = b.pose = 'talk'; a.poseY = b.poseY = 0;
    a.targetHeading = Math.atan2(b.x - a.x, b.z - a.z);
    b.targetHeading = Math.atan2(a.x - b.x, a.z - b.z);
    this.stats.interactions++;
    this._emit('interact_start', { a: a.id, b: b.id, place: ctx });
    this._log(a, 'meet', b.id, ctx); this._log(b, 'meet', a.id, ctx);
  };

  /* ------------------------------------------------------------------ حوار الخادم (اختياري) */
  var DLG = { PAIR_COOLDOWN: 360, DAILY_CAP: 40, OFFLINE_BACKOFF: 180, MAX_TURNS: 6 };
  function relWord(rel) { if (!rel) return 'غريبان'; return rel.affinity > 0.5 ? 'صديقان مقرّبان' : rel.affinity > 0.2 ? 'متعارفان بودّ' : rel.familiarity > 0.3 ? 'متعارفان' : 'تعارفا حديثاً'; }
  World.prototype._dlgSide = function (r, other) {
    var rec = r.rec, P = rec.profile || {};
    return { id: r.id, name: rec.identity.fullNameAr, specialty: rec.identity.specialty, personality: rec.personality.summary, style: rec.personality.speechStyle,
      mood: rec.state.mood > 0.7 ? 'مرتاح' : rec.state.mood < 0.4 ? 'متعب' : 'عادي', interests: (P.interests || []).slice(0, 4),
      knows: (rec.knowledge || []).filter(function (k) { return k.public && k.status !== 'disabled'; }).slice(-6).map(function (k) { return k.topic + ': ' + k.text; }) }; // معارف عامة فقط — لا ذكريات خاصة ولا أسرار
  };
  World.prototype._requestDialogue = function (a, b, inter) {
    if (!this.dialogueHost) return;
    var now = this.clock.minutes, day = Math.floor(now / 1440); this._dlg = this._dlg || { pending: null, day: -1, n: 0, pair: {}, offlineUntil: 0, seq: 0 };
    var d = this._dlg;
    if (d.pending || now < d.offlineUntil) return;
    if (d.day !== day) { d.day = day; d.n = 0; } if (d.n >= DLG.DAILY_CAP) return;
    var key = a.id < b.id ? a.id + '|' + b.id : b.id + '|' + a.id; if (d.pair[key] != null && now - d.pair[key] < DLG.PAIR_COOLDOWN) return;
    var last = null; (a.rec.memory.private || []).forEach(function (m) { if (m.kind === 'chat' && m.with && m.with.indexOf(b.id) >= 0) last = m.text; });
    var id = 'd' + (++d.seq) + '_' + Math.floor(now);
    d.pending = { id: id, inter: inter, at: now }; d.n++; d.pair[key] = now; inter.dlgId = id;
    this._emit('dialogue_request', { id: a.id, request: { dialogueId: id, turns: DLG.MAX_TURNS, a: this._dlgSide(a, b), b: this._dlgSide(b, a),
      context: { place: { univ: 'الجامعة', market: 'السوق', stadium: 'الملعب', street: 'الشارع' }[inter.ctx], time: Soc.util.clockStr(now), relation: relWord(a.rec.relations[b.id]), last: last },
      recent: inter.script.map(function (l) { return l[1]; }) } });
  };
  /** نتيجة الخادم: تستبدل ما تبقى من النص بجمل الحوار إن كان اللقاء ما زال في بدايته؛ وإلا تُهمل. الفشل يوقف الطلبات مؤقتاً. */
  World.prototype.dialogueResult = function (res) {
    var d = this._dlg; if (!d || !d.pending || !res || d.pending.id !== res.dialogueId) return false;
    var inter = d.pending.inter; d.pending = null;
    if (!res.ok || !res.lines || res.lines.length < 2) { d.offlineUntil = this.clock.minutes + DLG.OFFLINE_BACKOFF; return false; }
    var a = this.byId[inter.a], b = this.byId[inter.b];
    if (a.inter !== inter || inter.idx > 2) return false; // انتهى أو تقدّم كثيراً
    var rest = res.lines.slice(0, DLG.MAX_TURNS).map(function (l) { return [l.who === 'a' ? a : b, String(l.text).slice(0, 240), 'talk', 'server']; });
    inter.script = inter.script.slice(0, inter.idx).concat(rest, [[a, this._line(a, 'farewell', inter.ctx), 'farewell']]); inter.source = 'server';
    var self = this;
    if (res.learnedA) Soc.Mind.learnFact(this, a.rec, { topic: 'محادثة مع ' + b.rec.identity.nameAr, text: String(res.learnedA).slice(0, 200), public: false, from: b.id, trust: 'told', source: Soc.util.source('conversation', b.id) });
    if (res.learnedB) Soc.Mind.learnFact(this, b.rec, { topic: 'محادثة مع ' + a.rec.identity.nameAr, text: String(res.learnedB).slice(0, 200), public: false, from: a.id, trust: 'told', source: Soc.util.source('conversation', a.id) });
    this.stats.serverDialogues = (this.stats.serverDialogues || 0) + 1; return true;
  };

  World.prototype._stepInteraction = function (r, dt) {
    r.pose = 'talk';
    this._turn(r, dt, 8);
    var it = r.inter;
    if (it.driver !== r.id && it.driver) return;          // طرف واحد يقود الجدول
    if (!it.driver) it.driver = r.id;
    it.t -= dt;
    if (!it.started || it.t <= 0) {
      if (it.idx >= it.script.length) { this._endInteraction(it); return; }
      var line = it.script[it.idx++];
      this._say(line[0], line[1], 'rules');
      it.t = line[0].bubble ? line[0].bubble.total + 0.35 : 3;
      it.started = true;
    }
  };

  World.prototype._endInteraction = function (it) {
    var a = this.byId[it.a], b = this.byId[it.b];
    a.inter = null; b.inter = null;
    a.cool = b.cool = 6;
    this._relate(a, b, it.ctx);
    this._relate(b, a, it.ctx);
    this._chatMemory(a, b, it); this._chatMemory(b, a, it);
    if (it.ctx === 'univ' || (it.ctx !== 'street' && Math.random() < 0.4)) this._shareKnowledge(a, b, it.ctx);
    a.rec.state.needs.social = clamp(a.rec.state.needs.social + 0.25, 0, 1);
    b.rec.state.needs.social = clamp(b.rec.state.needs.social + 0.25, 0, 1);
    this._xp(a, 1, 'meetings'); this._xp(b, 1, 'meetings');
    this._emit('interact_end', { a: a.id, b: b.id, place: it.ctx });
    this._resumeRobot(a); this._resumeRobot(b);
    this.dirty[a.id] = this.dirty[b.id] = true;
  };

  World.prototype._chatMemory = function (me, other, it) {
    var CN = { univ: 'في الجامعة', market: 'في السوق', stadium: 'في الملعب', street: 'في الشارع' };
    var said = null; it.script.forEach(function (l) { if (l[0] === other && l[2] === 'talk') said = l[1]; });
    Soc.Mind.remember(this, me.rec, { kind: 'chat', importance: 0.45, place: it.ctx, with: [other.id], text: 'تحدثت مع ' + other.rec.identity.nameAr + ' ' + (CN[it.ctx] || '') + (said ? ' فقال لي: «' + said + '»' : '') + '.', source: Soc.util.source('conversation', other.id), key: 'chat:' + other.id + ':' + said });
  };
  World.prototype._bumpRel = function (rec, otherId, d, ctx) {
    var rel = rec.relations[otherId]; if (!rel) rel = rec.relations[otherId] = { familiarity: 0, affinity: 0, meets: 0, lastMet: 0, lastPlace: null };
    rel.affinity = Math.round(clamp(rel.affinity + d, -1, 1) * 1000) / 1000; rel.familiarity = Math.round(clamp(rel.familiarity + d, 0, 1) * 1000) / 1000;
  };
  World.prototype._relate = function (me, other, ctx) {
    var rel = me.rec.relations[other.id];
    var first = !rel;
    if (!rel) rel = me.rec.relations[other.id] = { familiarity: 0, affinity: 0, meets: 0, lastMet: 0, lastPlace: null };
    rel.meets++;
    rel.familiarity = Math.round(clamp(rel.familiarity + 0.07 * (1 - rel.familiarity), 0, 1) * 1000) / 1000;
    var ta = me.rec.personality.traits, tb = other.rec.personality.traits;
    var compat = 1 - Math.abs(ta.sociability - tb.sociability) - Math.abs(ta.calm - tb.calm) * 0.5;
    rel.affinity = Math.round(clamp(rel.affinity + 0.04 * compat, -1, 1) * 1000) / 1000;
    rel.lastMet = Math.round(this.clock.minutes);
    rel.lastPlace = ctx;
    if (first) {
      var CN = { univ: 'في الجامعة', market: 'في السوق', stadium: 'في الملعب', street: 'في الشارع' };
      Soc.Mind.remember(this, me.rec, { kind: 'meet', importance: 0.6, place: ctx, with: [other.id], text: 'التقيت ' + other.rec.identity.nameAr + (other.rec.profile && other.rec.profile.profession ? ' (' + other.rec.profile.profession + ')' : '') + ' لأول مرة ' + (CN[ctx] || '') + '.', source: Soc.util.source('encounter', other.id), key: 'first:' + other.id });
      this._addExp(me, 'met', 'تعرّفتُ على ' + other.rec.identity.nameAr, ctx);
    }
  };

  // تبادل المعارف: يُنسخ فقط ما وُسم public === true؛ الذكريات الخاصة لا تُنسخ أبداً.
  World.prototype._shareKnowledge = function (a, b, ctx) {
    var self = this;
    function give(from, to) {
      var have = {};
      to.rec.knowledge.forEach(function (k) { have[k.topic] = true; });
      if (to.rec.id === from.rec.id) return false;
      var cands = from.rec.knowledge.filter(function (k) { return k.public === true && !have[k.topic]; });
      if (!cands.length) return false;
      var k = cands[Math.floor(rnd(from.rng) * cands.length) % cands.length];
      Soc.Mind.learnFact(self, to.rec, { topic: k.topic, text: k.text, public: true, from: from.id, trust: 'told', source: Soc.util.source('conversation', from.id, { fromName: from.rec.identity.nameAr, originalSource: k.source || null }) });
      to.rec.growth.counters.learned = (to.rec.growth.counters.learned || 0) + 1;
      self._addExp(to, 'learned', 'تعلّمتُ من ' + from.rec.identity.nameAr + ': ' + k.topic, ctx);
      self._xp(to, 3);
      self._emit('knowledge', { from: from.id, to: to.id, topic: k.topic });
      return true;
    }
    give(a, b); give(b, a);
  };

  /* ---------------------------------------------------- user ↔ Nemo (chat) */
  // لا عقل منفصل هنا: الرد الفعلي يأتي من نظام المحادثة الحالي للتطبيق (Dart)
  // ويُمرَّر إلى nemoReply. هنا فقط يتوقف الروبوت وينتظر ثم يستأنف.
  World.prototype.userCall = function (id, faceX, faceZ) {
    var r = this.byId[id || 'nemo'];
    if (!r) return false;
    if (r.mt) return false; // اللاعب في المباراة: المحادثة تعمل عبر النظام الحالي دون استدعائه إلى الكاميرا
    if (r.inter) { var it = r.inter, other = this.byId[it.a === r.id ? it.b : it.a]; r.inter = null; other.inter = null; this._resumeRobot(other); r.resume = r.resume; }
    if (!r.summoned) { if (!r.resume) this._suspend(r); r.summoned = { t: 0, phase: 'wait', timeout: 75 }; }
    else { r.summoned.t = 0; r.summoned.phase = 'wait'; r.summoned.timeout = 75; }
    r.pose = 'talk'; r.poseY = 0;
    if (typeof faceX === 'number') r.targetHeading = Math.atan2(faceX - r.x, faceZ - r.z);
    r.bubble = { text: '…', kind: 'thinking', ttl: 1e9, total: 1e9, seq: ++r.bubbleSeq };
    this._emit('summon', { id: r.id });
    return true;
  };
  World.prototype.nemoReply = function (id, text) {
    var r = this.byId[id || 'nemo'];
    if (!r || !r.summoned) return false;
    var clean = String(text || '').replace(/\s+/g, ' ').trim();
    var shown = clean.length > 150 ? clean.slice(0, 147) + '…' : clean;
    var ttl = clamp(4 + shown.length * 0.06, 5, 14);
    r.bubble = { text: shown, kind: 'ai', ttl: ttl, total: ttl, seq: ++r.bubbleSeq };
    r.summoned.phase = 'reply'; r.summoned.t = ttl + 0.4;
    this._emit('bubble', { id: r.id, text: shown, kind: 'ai' });
    this._log(r, 'chat', 'user');
    this._xp(r, 2, 'user_chats');
    return true;
  };
  World.prototype.userRelease = function (id) {
    var r = this.byId[id || 'nemo'];
    if (!r || !r.summoned) return false;
    if (r.summoned.phase === 'reply') return true; // الرد وصل بالفعل: لا نقطع فقاعته
    r.summoned.phase = 'reply'; r.summoned.t = 0.3;
    if (r.bubble && r.bubble.kind === 'thinking') r.bubble = null;
    return true;
  };
  World.prototype._stepSummoned = function (r, dt) {
    var s = r.summoned;
    r.pose = 'talk';
    this._turn(r, dt, 7);
    if (s.phase === 'wait') {
      s.t += dt;
      if (s.t > s.timeout) this.userRelease(r.id);
      return;
    }
    s.t -= dt;
    if (s.t <= 0) {
      r.summoned = null;
      if (r.bubble && r.bubble.kind === 'thinking') r.bubble = null;
      this._resumeRobot(r);
      this._emit('release', { id: r.id });
    }
  };

  /* ---------------------------------------------------------- society / match */
  World.prototype._finishStudy = function (r, st) {
    var rf = function () { return rnd(r.rng); };
    Lab.onUniVisit(this, r); // مخبر الأبحاث: خطوة واحدة بالأكثر عند كل زيارة للجامعة (إن حان موعدها وتوفر الخادم)
    var out = Soc.Uni.session(this, this.society, r.rec, rf);
    if (out && out.kind !== 'waiting' && st && st.minutes >= 85) { var o2 = Soc.Uni.session(this, this.society, r.rec, rf); if (o2 && o2.kind !== 'waiting') this._emit('study', { id: r.id, result: o2.kind, score: o2.score, passed: o2.passed }); }
    if (!out || out.kind === 'waiting') return;
    this.societyDirty = true; this.dirty[r.id] = true; r.rec.mind.lastStudyDay = this.dayNumber();
    this._xp(r, out.kind === 'lesson' ? 4 : 6, 'lessons');
    Soc.Society.updateGoals(this, this.society, r.rec);
    this._emit('study', { id: r.id, result: out.kind, score: out.score, passed: out.passed });
  };
  World.prototype._finishShop = function (r, st) {
    var out = Soc.Market.visitShop(this, this.society, r.rec, st.shopId, function () { return rnd(r.rng); });
    this.societyDirty = true; this.dirty[r.id] = true;
    this._xp(r, 1, 'shopping');
    this._emit('shop', { id: r.id, result: out.type, shop: st.shopId });
  };
  World.prototype._societyTick = function (dt) {
    var day = this.dayNumber(), hr = Math.floor(this.clock.minutes / 60), self = this;
    if (day !== this.dayState.lastDay) { this.dayState.lastDay = day; Soc.Market.daily(this, this.society, day); this.societyDirty = true; this.markAllDirty(); }
    if (hr !== this.dayState.lastHour) { this.dayState.lastHour = hr; this.robots.forEach(function (r) { Soc.Society.updateGoals(self, self.society, r.rec); }); Econ.payrollTick(this).forEach(function (id) { self.dirty[id] = true; }); }
    if (!this.match && this.hour() >= this.matchHour && this.hour() < 20 && this.society.lastScheduledDay < day && this._open('stadium', 0.5)) {
      this.society.lastScheduledDay = day; this.societyDirty = true; this.startMatch({ trigger: 'schedule' });
    }
    if (this.match) this._matchUpdate(dt);
  };
  World.prototype.startMatch = function (opts) {
    opts = opts || {};
    if (this.match) return { ok: false, reason: 'busy' };
    if (!this._open('stadium', 0.5)) return { ok: false, reason: 'closed' };
    var self = this, P = L.places.stadium, no = this.society.nextMatchNo;
    this.match = { no: no, phase: 'gather', called: this.clock.minutes, trigger: opts.trigger || 'manual', sim: null, over: 0, record: null, flash: null };
    this.society.matchInProgress = no; this.societyDirty = true;
    var nodes = P.pitchNodes.slice();
    this.robots.forEach(function (r, i) {
      if (r.summoned) { r.summoned = null; if (r.bubble && r.bubble.kind === 'thinking') r.bubble = null; r.resume = null; }
      if (r.inter) { var it = r.inter, o = self.byId[it.a === r.id ? it.b : it.a]; r.inter = null; if (o) { o.inter = null; self._resumeRobot(o); } }
      r.resume = null; r.step = null; r.plan = []; r.path = []; r.act = 'match'; r.curAct = null; r.pose = 'stand'; r.poseY = 0; r.spot = null;
      r.mt = { phase: 'gather', ready: false };
      var nid = nodes[i % nodes.length], sp = { id: 'match' + i, node: nid, x: L.nodes[nid].x, z: L.nodes[nid].z, fx: 0, fz: 1, act: 'stand' };
      r.plan = [G(sp)];
    });
    this._emit('match_call', { no: no });
    return { ok: true, no: no };
  };
  World.prototype._matchUpdate = function (dt) {
    var m = this.match, self = this;
    if (m.phase === 'gather') {
      var all = this.robots.every(function (r) { return r.mt && r.mt.ready; });
      if (all || this.clock.minutes - m.called >= 90) this._kickoff();
      return;
    }
    var sim = m.sim, b = this.ball;
    if (m.phase === 'play') {
      var ng = sim.events.length;
      sim.step(dt);
      if (sim.events.length > ng) { var ev = sim.events[sim.events.length - 1]; m.flash = { t: this.time, ev: ev }; this._emit('goal', { no: m.no, team: ev.team, scorer: ev.scorer, score: ev.score }); }
      if (sim.finished) {
        m.record = Soc.Match.finalize(this, this.society, sim, { no: m.no, t: this.clock.minutes, lateWarp: m.late, trigger: m.trigger });
        this.society.nextMatchNo = m.no + 1; this.society.matchInProgress = null; this.societyDirty = true;
        this.robots.forEach(function (r) { r.mt.phase = 'over'; self.dirty[r.id] = true; });
        m.phase = 'over'; m.over = 9;
        this._emit('match_end', { no: m.no, score: m.record.score, winner: m.record.winner });
      }
    } else if (m.phase === 'over') {
      m.over -= dt;
      if (m.over <= 0) this._endMatch();
    }
    var sb = sim.ball;
    b.x = sb.x; b.z = sb.z; b.y = 0.2 + (sb.flight ? 0.28 : 0) + (sb.owner ? Math.abs(Math.sin(this.time * 9)) * 0.08 : 0); b.state = sb.owner ? 'carried' : 'roll'; b.owner = sb.owner ? sb.owner.id : null;
  };
  World.prototype._kickoff = function () {
    var m = this.match, self = this;
    var teams = Soc.Match.buildTeams(this.robots, m.no);
    var P = L.places.stadium.pitch;
    var pitch = { x0: P.x0, x1: P.x1, z0: P.z0 + 0.4, z1: P.z1 - 0.4 }, starts = {};
    this.robots.forEach(function (r) { starts[r.id] = { x: clamp(r.x, pitch.x0 + 0.3, pitch.x1 - 0.3), z: clamp(r.z, pitch.z0 + 0.3, pitch.z1 - 0.3), out: !(r.x >= pitch.x0 && r.x <= pitch.x1 && r.z >= pitch.z0 && r.z <= pitch.z1) }; });
    var sim = new Soc.Match.Sim({ seed: Soc.util.hashStr('match' + m.no + ':' + Math.floor(this.clock.minutes)), teams: teams, pitch: pitch, duration: Soc.Match.DURATION, setup: 4, starts: starts });
    m.sim = sim; m.phase = 'play'; m.late = [];
    sim.players.forEach(function (p) {
      var r = self.byId[p.id]; if (!r) return;
      if (starts[p.id] && starts[p.id].out) m.late.push(r.id);
      r.mt = { phase: 'play', warped: !!(starts[p.id] && starts[p.id].out), team: p.team, color: teams[p.team].color, num: p.num, role: p.role, p: p }; r.matchColor = teams[p.team].color;
      r.step = null; r.plan = []; r.path = []; r.pose = 'stand'; r.place = 'stadium'; r.indoors = false; self._log(r, 'match', String(m.no), 'stadium');
    });
    this._emit('match_start', { no: m.no, teams: teams.map(function (t) { return { name: t.name, color: t.color }; }) });
  };
  World.prototype._stepMatchRobot = function (r, dt) {
    var p = r.mt.p, m = this.match;
    if (!p || !m || !m.sim) return;
    r.x = p.x; r.z = p.z; r.targetHeading = Math.PI / 2 - p.face; this._turn(r, dt, 12);
    if (r.mt.phase === 'over') { r.pose = 'stand'; return; }
    r.pose = p.moving > 0.6 ? 'run' : 'stand'; r.poseY = 0;
    var sb = m.sim.ball; if (sb.lastKicker === p && m.sim.elapsed - sb.lastKickT < 0.25) r.kick = 0.3;
    r.playT = (r.playT || 0) + dt;
  };
  World.prototype._endMatch = function () {
    var self = this, P = L.places.stadium;
    this.robots.forEach(function (r) {
      if (!r.mt) return;
      var best = null, bd = 1e9; P.pitchNodes.forEach(function (nid) { var n = L.nodes[nid], d = dist(n.x, n.z, r.x, r.z); if (d < bd) { bd = d; best = n; } });
      r.mt = null; r.matchColor = null; r.x = best.x; r.z = best.z; r.nodeA = r.nodeB = best.id; r.act = 'idle'; r.step = null; r.plan = []; r.path = []; r.pose = 'stand'; r.cool = 4; r.place = 'stadium';
      self.dirty[r.id] = true;
    });
    this.ball.state = 'rest'; this.ball.owner = null;
    this.match = null; this.societyDirty = true;
    this._emit('match_released', {});
  };
  // بيانات العرض المباشر (لوحة النتيجة)
  World.prototype.matchView = function () {
    var m = this.match; if (!m) return null;
    if (m.phase === 'gather') return { no: m.no, phase: 'gather', clock: '05:00', teams: null, ready: this.robots.filter(function (r) { return r.mt && r.mt.ready; }).length };
    var s = m.sim, names = {}; s.players.forEach(function (p) { names[p.id] = p.name; });
    return { no: m.no, phase: m.phase, clock: s.clockStr(), teams: s.teams.map(function (t, i) { return { name: t.name, color: t.color, score: t.score, players: s.players.filter(function (p) { return p.team === i; }).map(function (p) { return { id: p.id, name: p.name, num: p.num, goals: p.stats.goals }; }) }; }),
      goals: s.events.filter(function (e) { return e.type === 'goal'; }).map(function (e) { return { minute: e.minute, sec: e.sec, team: e.team, scorer: names[e.scorer], own: e.own }; }),
      flash: m.flash && this.time - m.flash.t < 3 ? { team: m.flash.ev.team, scorer: names[m.flash.ev.scorer] } : null,
      winner: m.record ? m.record.winner : undefined, result: m.record ? m.record.result : null, finished: s.finished };
  };
  // محادثة مع وكيل داخل لوحة الوكلاء: إجابة من ذاكرته الفعلية فقط (قوالب محلية بلا نموذج لغوي)
  World.prototype.askAgent = function (id, text) {
    var r = this.byId[id]; if (!r) return null;
    var ans = Soc.Mind.answer(this, r.rec, text);
    Soc.Mind.remember(this, r.rec, { kind: 'chat', importance: 0.45, text: 'تحدثت مع صاحب العالم اليوم (اليوم ' + (this.dayNumber() + 1) + ').', source: Soc.util.source('chat', 'user'), key: 'userchat:' + this.dayNumber() });
    this.dirty[id] = true;
    return ans;
  };

  /* ------------------------------------------------------------- persistence */
  World.prototype._snapshot = function (r) {
    var s = r.rec.state;
    s.location = { x: Math.round(r.x * 100) / 100, z: Math.round(r.z * 100) / 100, place: r.place || null, indoors: !!r.indoors, nodeId: r.nodeA };
    s.heading = Math.round(r.heading * 1000) / 1000;
    s.activity = r.summoned ? 'chat_with_user' : (r.inter ? 'talking' : (r.curAct || r.act));
    s.rng = r.rng.a;
    r.rec.meta.updatedAt = Math.round(this.clock.minutes);
    return r.rec;
  };
  // يُرجع السجلات التي تغيّرت منذ آخر استدعاء (أو الكل مع all=true).
  /* ------------------------------------------------------------ خطة الخادم (server-authoritative)
     الخادم يقرّر نشاط/مكان كل وكيل بخطوات 15 دقيقة عالَم ويستمر والتطبيق مغلق. المحرك المحلي هنا يُنفّذ ويرسم: حين تكون خطة الخادم «حديثة»
     يُضخَّم وزن النشاط الموافق لها في _choose (فيتبعها الوكيل بحركة حقيقية)، وحين تتقادم (انقطاع/عامل متوقف) يعود القرار المحلي كما كان. */
  var SERVER_ACT_TO_LOCAL = { study: 'univ', practice: 'stadium_play', exercise: 'stadium_play', watch: 'stadium_watch', market: 'market', social: 'meet', culture: 'culture', project: 'home_chill', routine: 'home_cook_eat', meal: 'home_cook_eat', rest: 'rest' };
  World.prototype._serverBias = function (r, cand) {
    var sp = this.serverPlan; if (!sp || !sp.fresh) return;
    var a = sp.agents[r.id]; if (!a) return;
    var k = SERVER_ACT_TO_LOCAL[a.activity];
    if (k && cand[k] !== undefined && cand[k] > 0) { cand[k] *= 8; this.stats.serverSteered = (this.stats.serverSteered || 0) + 1; }
  };
  /* يستقبل {ok, snapshot, events, health, stale}. آمن للتكرار (cursor) ولا يُنشئ عالماً جديداً ولا يمسح حالة محلية. */
  World.prototype.applyServerSim = function (p) {
    var S = this.serverSim = this.serverSim || { cursor: 0, ring: [], stale: true, ok: false, fails: 0, at: null, health: null, queue: [] };
    if (!p || p.ok !== true || !p.snapshot || !Array.isArray(p.snapshot.agents)) {
      S.ok = false; S.stale = true; S.fails++; if (this.serverPlan) this.serverPlan.fresh = false;
      return { ok: false, stale: true };
    }
    var h = p.health || null, down = h && h.state === 'down';
    S.ok = true; S.health = h; S.at = p.snapshot.worldMinutes; S.stale = !!(p.stale || down); S.fails = 0;
    var agents = {}; var self = this;
    p.snapshot.agents.forEach(function (a) { if (a && self.byId[a.id]) agents[a.id] = { activity: String(a.activity), place: String(a.place), mood: a.mood, energy: a.energy, goals: a.goals || [], why: a.why || [], studyMinutes: a.studyMinutes }; });
    this.serverPlan = { fresh: !S.stale, agents: agents, minutes: p.snapshot.worldMinutes, lastMatch: p.snapshot.lastMatch || null };
    var evs = Array.isArray(p.events) ? p.events.filter(function (e) { return e && typeof e.seq === 'number' && e.seq > S.cursor; }).sort(function (a, b) { return a.seq - b.seq; }) : [];
    var applied = 0;
    evs.forEach(function (e, i) {
      S.cursor = e.seq; S.ring.push({ seq: e.seq, kind: e.kind, text: String(e.text || '').slice(0, 200), agentId: e.agentId || null, otherId: e.otherId || null, minutes: e.minutes });
      if (S.ring.length > 300) S.ring.shift(); applied++;
      var ra = e.agentId && self.byId[e.agentId], rb = e.otherId && self.byId[e.otherId], recent = i >= evs.length - 4;
      if (e.kind === 'dialogue' && ra && rb && recent && e.payload && Array.isArray(e.payload.lines)) {
        e.payload.lines.slice(0, 3).forEach(function (ln, j) { var sp = self.byId[ln.speaker]; if (sp) S.queue.push({ t: 1.2 + j * 3.4, id: sp.id, text: String(ln.text || '').slice(0, 160) }); });
        self._addExp(ra, 'chat', 'تحدثت مع ' + rb.rec.identity.fullNameAr + ' (من الخادم)', null); self._addExp(rb, 'chat', 'تحدثت مع ' + ra.rec.identity.fullNameAr + ' (من الخادم)', null);
      } else if ((e.kind === 'reading' || e.kind === 'product' || e.kind === 'project_done' || e.kind === 'match') && ra) { self._addExp(ra, 'server_event', String(e.text || '').slice(0, 140), null); }
    });
    if (S.queue.length > 12) S.queue.splice(0, S.queue.length - 12);
    return { ok: true, stale: S.stale, applied: applied, cursor: S.cursor };
  };
  World.prototype._pumpServerQueue = function (dt) {
    var S = this.serverSim; if (!S || !S.queue.length) return;
    for (var i = S.queue.length - 1; i >= 0; i--) {
      var q = S.queue[i]; q.t -= dt;
      if (q.t <= 0) { var r = this.byId[q.id]; if (r && !r.summoned && !r.inter && !(r.bubble && r.bubble.kind === 'thinking')) this._say(r, q.text, 'ai'); S.queue.splice(i, 1); }
    }
  };

  World.prototype.collect = function (all) {
    var out = {}, self = this;
    this.robots.forEach(function (r) {
      if (all || self.dirty[r.id]) { out[r.id] = clone(self._snapshot(r)); }
    });
    this.dirty = {};
    return out;
  };
  World.prototype.markAllDirty = function () { var d = this.dirty, s = this; this.robots.forEach(function (r) { d[r.id] = true; }); this.societyDirty = true; };
  World.prototype.collectSociety = function (force) { if (!force && !this.societyDirty) return null; this.societyDirty = false; return clone(this.society); };
  World.prototype.tickSave = function (dt, every) {
    this.saveTimer += dt;
    if (this.saveTimer >= (every || 20)) { this.saveTimer = 0; this.markAllDirty(); return true; }
    return false;
  };

  return {
    World: World, normalizeRecord: normalizeRecord, SCHEMA: SCHEMA, rnd: rnd, rngFrom: rngFrom,
    pointInRect: pointInRect, OPEN: OPEN, layout: L, society: Soc, economy: Econ, lab: Lab
  };
});
