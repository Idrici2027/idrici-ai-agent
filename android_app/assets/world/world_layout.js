/* eslint-disable */
/**
 * world_layout.js — تخطيط العالم الافتراضي (بيانات فقط، بلا رسم ولا DOM).
 *
 * يستهلكه كلٌّ من محرك الروبوتات (world_engine.js) لبناء الرسم البياني للحركة
 * والأماكن، ومن المُصيِّر (world_render.js) لرسم المجسمات الثابتة. لذلك فخريطة
 * الحي المرسومة هي نفسها الخريطة التي تتحرك عليها الروبوتات.
 *
 * الإحداثيات: x شرقاً، z جنوباً، y للأعلى. الوحدة تقريباً متر.
 *
 *  - شارع 1 على z=0 (عرضه 4). صف شمالي من 5 منازل (الواجهة جنوباً)،
 *    وصف جنوبي من 5 منازل (الواجهة شمالاً).
 *  - شارع 2 على z=19. تحته الجامعة والسوق والملعب على الخريطة نفسها.
 *  - المنزل مرسوم بنمط «بيت الدمية» (جدران منخفضة بلا سقف) ليُرى داخله من الأعلى.
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.WorldLayout = factory();
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';

  var HOUSE_W = 12; // x
  var HOUSE_D = 10; // z
  var WALL_H = 1.5;
  var WALL_T = 0.22;

  var COL = {
    asphalt: 0x3b4049, lane: 0xe9e4c8, walk: 0xc4c7cd, grass: 0x82c98a,
    grass2: 0x72bb7b, path: 0xd9d2c3, wood: 0xd9b98a, tile: 0xece6d6,
    bathTile: 0xcfe3ea, bedFloor: 0xd8cfe6, deck: 0xb58863, wallOut: 0xf3efe6,
    wallIn: 0xfaf7f0, glass: 0x9fd3ee, door: 0x8a5a36, sofa: 0x6d8fb8,
    sofaDark: 0x547299, tv: 0x20242b, rug: 0xe3a6a1, table: 0x9a6b43,
    fridge: 0xdfe6ea, counter: 0xcdbfa8, counterTop: 0x59616b, steel: 0xaab4bc,
    stove: 0x2b2f36, bed: 0xf2f0f7, bedBlanket: 0x8aa6d6, wardrobe: 0xa9794f,
    white: 0xffffff, plant: 0x4aa564, pot: 0xc9794a, trunk: 0x8a6a4a,
    leaf: 0x58b36a, leaf2: 0x4aa05c, red: 0xe05a47, yellow: 0xf1c94b,
    green: 0x6cbf5a, tan: 0xe3c28f, pan: 0x3a3d44, stone: 0xb9b2a5,
    brick: 0xc7795a, board: 0x2f4a3f, shelf: 0x8c6a4a, bookA: 0xd35d5d,
    bookB: 0x5d8fd3, bookC: 0xe0c04b, pitch: 0x5fb85f, pitch2: 0x56ae56,
    line: 0xffffff, stand: 0xa5adc2, stand2: 0x8b93aa, awnA: 0xe85b5b,
    awnB: 0xf4efe6, crate: 0xb88a56, fence: 0xe8e2d3
  };

  var boxes = []; // ثابتة: [x,y,z,w,h,d,color]
  var nodes = {};
  var edges = [];
  var places = {};
  var houses = [];
  var labels = [];
  var benches = [];

  function add(x, y, z, w, h, d, c) { boxes.push([x, y, z, w, h, d, c]); }

  function node(id, x, z, owner, kind) {
    nodes[id] = { id: id, x: x, z: z, owner: owner == null ? null : owner, kind: kind || 'street' };
    return id;
  }
  function edge(a, b) { edges.push([a, b]); }
  function chain(ids) { for (var i = 0; i + 1 < ids.length; i++) edge(ids[i], ids[i + 1]); }

  /* ---------------------------------------------------------------- terrain */
  var BOUNDS = { x0: -52, x1: 52, z0: -22, z1: 50 };

  function buildTerrain() {
    // الأرض العامة
    add(0, -0.4, 14, 120, 0.4, 100, COL.grass2);
    // الشارع 1 + الرصيفان
    add(0, 0, 0, 92, 0.06, 4, COL.asphalt);
    add(0, 0, -2.6, 92, 0.1, 1.2, COL.walk);
    add(0, 0, 2.6, 92, 0.1, 1.2, COL.walk);
    // الشارع 2
    add(0, 0, 19, 92, 0.06, 4, COL.asphalt);
    add(0, 0, 16.4, 92, 0.1, 1.2, COL.walk);
    add(0, 0, 21.6, 92, 0.1, 1.2, COL.walk);
    // الجادتان الجانبيتان
    add(-42, 0, 9.5, 4, 0.06, 21, COL.asphalt);
    add(42, 0, 9.5, 4, 0.06, 21, COL.asphalt);
    // خطوط الشارع
    var x;
    for (x = -44; x <= 44; x += 6) {
      add(x, 0.07, 0, 2.4, 0.02, 0.18, COL.lane);
      add(x, 0.07, 19, 2.4, 0.02, 0.18, COL.lane);
    }
    var z;
    for (z = 3; z <= 17; z += 4) {
      add(-42, 0.07, z, 0.18, 0.02, 2, COL.lane);
      add(42, 0.07, z, 0.18, 0.02, 2, COL.lane);
    }
  }

  function tree(x, z, s) {
    s = s || 1;
    add(x, 0, z, 0.35 * s, 1.1 * s, 0.35 * s, COL.trunk);
    add(x, 1.0 * s, z, 1.7 * s, 1.1 * s, 1.7 * s, COL.leaf);
    add(x, 1.9 * s, z, 1.1 * s, 0.9 * s, 1.1 * s, COL.leaf2);
  }

  /* ----------------------------------------------------------------- houses */
  // الأصناف: تحويل من إحداثيات المنزل المحلية (الواجهة +z) إلى العالم.
  function H(h, lx, y, lz, w, hh, d, c) {
    if (h.rot === 0) add(h.cx + lx, y, h.cz + lz, w, hh, d, c);
    else add(h.cx - lx, y, h.cz - lz, w, hh, d, c);
  }
  function HP(h, lx, lz) {
    return h.rot === 0 ? { x: h.cx + lx, z: h.cz + lz } : { x: h.cx - lx, z: h.cz - lz };
  }
  function HF(h, fx, fz) { return h.rot === 0 ? { x: fx, z: fz } : { x: -fx, z: -fz }; }

  // جدار على المحور x عند z ثابت، من x0 إلى x1، وفيه فتحات أبواب ونوافذ.
  function wallX(h, z, x0, x1, doors, wins, color, topColor) {
    var cuts = [];
    var i;
    for (i = 0; i < doors.length; i++) cuts.push({ a: doors[i][0] - doors[i][1] / 2, b: doors[i][0] + doors[i][1] / 2, t: 'door' });
    for (i = 0; i < (wins || []).length; i++) cuts.push({ a: wins[i][0] - wins[i][1] / 2, b: wins[i][0] + wins[i][1] / 2, t: 'win' });
    cuts.sort(function (p, q) { return p.a - q.a; });
    var cur = x0;
    for (i = 0; i <= cuts.length; i++) {
      var c = cuts[i];
      var end = c ? c.a : x1;
      if (end > cur + 0.001) {
        H(h, (cur + end) / 2, 0, z, end - cur, WALL_H, WALL_T, color);
        if (topColor) H(h, (cur + end) / 2, WALL_H, z, end - cur, 0.07, WALL_T + 0.04, topColor);
      }
      if (c) {
        if (c.t === 'win') {
          H(h, (c.a + c.b) / 2, 0, z, c.b - c.a, 0.45, WALL_T, color);
          H(h, (c.a + c.b) / 2, 0.45, z, c.b - c.a, 0.7, WALL_T * 0.5, COL.glass);
          H(h, (c.a + c.b) / 2, 1.15, z, c.b - c.a, WALL_H - 1.15, WALL_T, color);
          if (topColor) H(h, (c.a + c.b) / 2, WALL_H, z, c.b - c.a, 0.07, WALL_T + 0.04, topColor);
        } else {
          // عتبة الباب
          H(h, (c.a + c.b) / 2, 0, z, c.b - c.a, 0.12, WALL_T + 0.1, COL.door);
        }
        cur = c.b;
      }
    }
  }
  function wallZ(h, x, z0, z1, doors, wins, color, topColor) {
    var cuts = [];
    var i;
    for (i = 0; i < doors.length; i++) cuts.push({ a: doors[i][0] - doors[i][1] / 2, b: doors[i][0] + doors[i][1] / 2, t: 'door' });
    for (i = 0; i < (wins || []).length; i++) cuts.push({ a: wins[i][0] - wins[i][1] / 2, b: wins[i][0] + wins[i][1] / 2, t: 'win' });
    cuts.sort(function (p, q) { return p.a - q.a; });
    var cur = z0;
    for (i = 0; i <= cuts.length; i++) {
      var c = cuts[i];
      var end = c ? c.a : z1;
      if (end > cur + 0.001) {
        H(h, x, 0, (cur + end) / 2, WALL_T, WALL_H, end - cur, color);
        if (topColor) H(h, x, WALL_H, (cur + end) / 2, WALL_T + 0.04, 0.07, end - cur, topColor);
      }
      if (c) {
        if (c.t === 'win') {
          H(h, x, 0, (c.a + c.b) / 2, WALL_T, 0.45, c.b - c.a, color);
          H(h, x, 0.45, (c.a + c.b) / 2, WALL_T * 0.5, 0.7, c.b - c.a, COL.glass);
          H(h, x, 1.15, (c.a + c.b) / 2, WALL_T, WALL_H - 1.15, c.b - c.a, color);
          if (topColor) H(h, x, WALL_H, (c.a + c.b) / 2, WALL_T + 0.04, 0.07, c.b - c.a, topColor);
        } else {
          H(h, x, 0, (c.a + c.b) / 2, WALL_T + 0.1, 0.12, c.b - c.a, COL.door);
        }
        cur = c.b;
      }
    }
  }

  // أبواب/نقاط المنزل المحلية (الواجهة +z). كل الأرقام بإحداثيات محلية.
  var HOUSE_LOCAL = {
    porch: [-2, 6.3], frontDoor: [-2, 5], livingC: [-0.6, 2.6], livingN: [-1.0, 0.8], livingS: [-0.9, 4.1],
    sofaSeat: [-2.2, 2.5], tvSpot: [-4.4, 4.0], livingStand: [-4.2, 1.2],
    dKit: [2, 2.5], kitIn: [3.6, 2.5], stove: [4.6, 1.2], table: [4.5, 3.5], fridge: [2.65, 3.75],
    dBed: [-3.75, 0], bedIn: [-3.75, -1.5], bed: [-4.7, -3.6], bedside: [-3.0, -2.6],
    dBath: [0, 0], bathIn: [0, -1.4], toilet: [-0.9, -3.4],
    dBal: [4, 0], balIn: [4, -1.6], balChair: [5.0, -3.4], balRail: [3.2, -4.2]
  };

  function buildHouse(h) {
    var k = h.idx;
    var tint = h.color;
    // الأرض والمسار
    H(h, 0, 0, 0.5, 14, 0.04, 12.2, COL.grass);
    H(h, -2, 0, 6.1, 1.6, 0.08, 2.4, COL.path);

    // الأرضيات
    H(h, -2, 0, 2.5, 8, 0.1, 5, COL.wood);          // الصالة
    H(h, 4, 0, 2.5, 4, 0.1, 5, COL.tile);           // المطبخ
    H(h, -3.75, 0, -2.5, 4.5, 0.1, 5, COL.bedFloor); // غرفة النوم
    H(h, 0, 0, -2.5, 3, 0.1, 5, COL.bathTile);      // الحمام
    H(h, 3.75, 0, -2.5, 4.5, 0.1, 5, COL.deck);     // الشرفة

    // الجدران الخارجية (الغطاء العلوي بلون صاحب المنزل)
    wallX(h, 5, -6, 6, [[-2, 1.6]], [[-4.6, 1.8], [0.2, 1.8], [4, 2]], COL.wallOut, tint);
    wallZ(h, -6, -5, 5, [], [[3, 2], [-3, 2]], COL.wallOut, tint);
    wallZ(h, 6, 0, 5, [], [[2.5, 2]], COL.wallOut, tint);
    wallX(h, -5, -6, 1.5, [], [[-3.75, 2]], COL.wallOut, tint);
    // سياج الشرفة (الخلفي والجانبي)
    var rx;
    for (rx = 1.9; rx <= 6; rx += 0.9) H(h, rx, 0, -5, 0.1, 0.8, 0.1, COL.fence);
    H(h, 3.75, 0.8, -5, 4.5, 0.07, 0.1, tint);
    var rz;
    for (rz = -4.6; rz <= 0; rz += 0.9) H(h, 6, 0, rz, 0.1, 0.8, 0.1, COL.fence);
    H(h, 6, 0.8, -2.5, 0.1, 0.07, 5, tint);

    // الجدران الداخلية: لكل غرفة بابها المنفصل
    wallX(h, 0, -6, 6, [[-3.75, 1.2], [0, 1.2], [4, 1.2]], [], COL.wallIn, null);
    wallZ(h, -1.5, -5, 0, [], [], COL.wallIn, null);
    wallZ(h, 1.5, -5, 0, [], [], COL.wallIn, null);
    wallZ(h, 2, 0, 5, [[2.5, 1.4]], [], COL.wallIn, null);

    // الصالة: تلفزيون + جلوس
    H(h, -5.6, 0, 2.5, 0.5, 0.5, 2.0, COL.table);
    H(h, -5.66, 0.55, 2.5, 0.12, 0.8, 1.6, COL.tv);
    H(h, -3.4, 0.1, 2.5, 3.4, 0.02, 3.2, COL.rug);
    H(h, -2.2, 0.1, 2.5, 1.0, 0.45, 2.6, COL.sofa);
    H(h, -1.7, 0.1, 2.5, 0.3, 0.95, 2.6, COL.sofaDark);
    H(h, -2.2, 0.55, 1.35, 1.0, 0.3, 0.25, COL.sofaDark);
    H(h, -2.2, 0.55, 3.65, 1.0, 0.3, 0.25, COL.sofaDark);
    H(h, -3.9, 0.1, 2.5, 0.9, 0.35, 1.2, COL.table);
    H(h, -5.4, 0.1, 4.4, 0.5, 0.5, 0.5, COL.pot);
    H(h, -5.4, 0.6, 4.4, 0.7, 0.8, 0.7, COL.plant);
    H(h, 0.8, 0.1, 4.5, 0.9, 1.1, 0.5, COL.shelf);
    H(h, 0.8, 0.65, 4.5, 0.7, 0.14, 0.4, COL.bookA);
    H(h, 0.8, 0.9, 4.5, 0.7, 0.14, 0.4, COL.bookB);

    // المطبخ: مكونات وأدوات
    H(h, 5.45, 0.1, 2.5, 0.8, 0.9, 4.2, COL.counter);
    H(h, 5.45, 1.0, 2.5, 0.86, 0.07, 4.2, COL.counterTop);
    H(h, 5.45, 1.07, 1.2, 0.7, 0.05, 0.9, COL.stove);
    H(h, 5.45, 1.12, 1.0, 0.45, 0.28, 0.45, COL.pan);           // قدر
    H(h, 5.45, 1.07, 3.3, 0.7, 0.14, 0.9, COL.steel);           // حوض
    H(h, 5.5, 1.07, 2.3, 0.4, 0.07, 0.5, COL.crate);            // لوح تقطيع
    H(h, 5.55, 1.14, 2.2, 0.2, 0.2, 0.2, COL.red);              // طماطم
    H(h, 5.5, 1.14, 2.5, 0.2, 0.14, 0.3, COL.tan);              // خبز
    H(h, 5.6, 1.14, 4.1, 0.22, 0.2, 0.22, COL.green);           // خس
    H(h, 5.3, 1.14, 4.3, 0.2, 0.12, 0.2, COL.yellow);           // جبن
    H(h, 2.6, 0.1, 4.45, 0.9, 1.4, 0.8, COL.fridge);
    H(h, 2.6, 1.0, 4.04, 0.8, 0.04, 0.04, COL.steel);
    H(h, 3.6, 0.1, 3.6, 0.9, 0.65, 0.9, COL.table);             // طاولة الطعام
    H(h, 3.6, 0.75, 3.6, 1.0, 0.07, 1.0, COL.tan);
    H(h, 3.6, 0.82, 3.6, 0.22, 0.14, 0.22, COL.red);

    // غرفة النوم
    H(h, -4.7, 0.1, -3.6, 2.2, 0.35, 1.7, COL.bed);
    H(h, -5.55, 0.45, -3.6, 0.5, 0.2, 1.4, COL.white);
    H(h, -4.3, 0.45, -3.6, 1.4, 0.12, 1.6, COL.bedBlanket);
    H(h, -3.0, 0.1, -4.5, 0.5, 0.5, 0.5, COL.table);
    H(h, -3.0, 0.6, -4.5, 0.2, 0.3, 0.2, COL.yellow);
    H(h, -2.0, 0.1, -4.55, 1.4, 1.75, 0.7, COL.wardrobe);

    // الحمام (مرحاض)
    H(h, -0.9, 0.1, -4.4, 0.55, 0.45, 0.8, COL.white);
    H(h, -0.9, 0.5, -4.7, 0.5, 0.6, 0.25, COL.white);
    H(h, 0.9, 0.1, -4.5, 0.6, 0.8, 0.5, COL.white);
    H(h, 0.9, 0.9, -4.5, 0.5, 0.05, 0.4, COL.steel);
    H(h, 0.9, 0.1, -2.2, 0.9, 0.5, 1.8, COL.bathTile);
    H(h, 0.9, 0.55, -2.2, 0.7, 0.05, 1.6, COL.glass);

    // الشرفة
    H(h, 5.0, 0.1, -3.6, 0.7, 0.45, 0.7, COL.sofa);
    H(h, 4.2, 0.1, -3.6, 0.6, 0.5, 0.6, COL.table);
    H(h, 5.6, 0.1, -0.8, 0.5, 0.45, 0.5, COL.pot);
    H(h, 5.6, 0.55, -0.8, 0.6, 0.6, 0.6, COL.plant);

    // قفل المنزل بلون صاحبه (نظام الملكية المرئي)
    H(h, -0.7, 0.9, 5, 0.22, 0.22, 0.3, tint);
    // حاجز أمامي منخفض
    H(h, -4.6, 0.04, 6.6, 3.8, 0.45, 0.15, COL.fence);
    H(h, 2.6, 0.04, 6.6, 7.6, 0.45, 0.15, COL.fence);
    // شجرة في الفراغ بين المنزلين
    var t1 = HP(h, 8, 1.5), t2 = HP(h, 8, -3.5);
    tree(t1.x, t1.z, 0.85);
    tree(t2.x, t2.z, 0.7);

    // ---- العُقَد والأماكن ----
    var pre = 'h' + k + ':';
    function hn(name, ln, kind) {
      var p = HP(h, ln[0], ln[1]);
      return node(pre + name, p.x, p.z, name === 'porch' ? null : k, kind || 'house');
    }
    var L = HOUSE_LOCAL;
    hn('porch', L.porch, 'porch');
    hn('door', L.frontDoor);
    hn('livingC', L.livingC); hn('livingN', L.livingN); hn('livingS', L.livingS);
    hn('dKit', L.dKit); hn('kitIn', L.kitIn);
    hn('dBed', L.dBed); hn('bedIn', L.bedIn);
    hn('dBath', L.dBath); hn('bathIn', L.bathIn);
    hn('dBal', L.dBal); hn('balIn', L.balIn);
    // نقاط الأنشطة
    var spotDefs = [
      { id: 'sofa', ln: L.sofaSeat, f: [-1, 0], act: 'sit_tv', room: 'living', via: 'livingC' },
      { id: 'tv', ln: L.tvSpot, f: [-1, -0.6], act: 'watch_tv', room: 'living', via: 'livingS' },
      { id: 'stand', ln: L.livingStand, f: [0, 1], act: 'stand', room: 'living', via: 'livingN' },
      { id: 'stove', ln: L.stove, f: [1, 0], act: 'cook', room: 'kitchen', via: 'kitIn' },
      { id: 'table', ln: L.table, f: [-1, 0], act: 'eat', room: 'kitchen', via: 'kitIn' },
      { id: 'fridge', ln: L.fridge, f: [0, 1], act: 'fridge', room: 'kitchen', via: 'kitIn' },
      { id: 'bed', ln: L.bed, f: [0, 1], act: 'sleep', room: 'bedroom', via: 'bedIn' },
      { id: 'bedside', ln: L.bedside, f: [-1, 0], act: 'stand', room: 'bedroom', via: 'bedIn' },
      { id: 'toilet', ln: L.toilet, f: [0, -1], act: 'wash', room: 'bath', via: 'bathIn' },
      { id: 'balChair', ln: L.balChair, f: [0, -1], act: 'balcony_sit', room: 'balcony', via: 'balIn' },
      { id: 'balRail', ln: L.balRail, f: [0, -1], act: 'observe', room: 'balcony', via: 'balIn' }
    ];
    var spots = [];
    spotDefs.forEach(function (s) {
      var nid = hn('s_' + s.id, s.ln);
      edge(nid, pre + s.via);
      var f = HF(h, s.f[0], s.f[1]);
      var p = nodes[nid];
      spots.push({ id: pre + s.id, node: nid, x: p.x, z: p.z, fx: f.x, fz: f.z, act: s.act, room: s.room });
    });
    chain([pre + 'porch', pre + 'door', pre + 'livingC']);
    edge(pre + 'livingC', pre + 'dKit'); edge(pre + 'dKit', pre + 'kitIn');
    edge(pre + 'livingC', pre + 'livingN'); edge(pre + 'livingC', pre + 'livingS');
    edge(pre + 'livingN', pre + 'dBed'); edge(pre + 'dBed', pre + 'bedIn');
    edge(pre + 'livingN', pre + 'dBath'); edge(pre + 'dBath', pre + 'bathIn');
    edge(pre + 'kitIn', pre + 'dBal'); edge(pre + 'dBal', pre + 'balIn');

    // الجسر إلى الشارع
    var porch = nodes[pre + 'porch'];
    var streetId = 'st1:' + Math.round(porch.x * 10);
    node(streetId, porch.x, h.rot === 0 ? 0 : 0, null, 'street');
    edge(pre + 'porch', streetId);
    h.streetNode = streetId;
    h.porchNode = pre + 'porch';
    h.spots = spots;
    h.rect = { x0: h.cx - 6, x1: h.cx + 6, z0: h.cz - 5, z1: h.cz + 5 };
    h.labelPos = { x: h.cx, y: 2.8, z: h.cz };
    h.center = { x: h.cx, z: h.cz };
  }

  var HOUSE_COLORS = [0xe8795a, 0x4f9fd9, 0x7cc47f, 0xf0b13d, 0xb07cd8, 0xe36f9a, 0x45b8ac, 0xd6c04a, 0x8a95e6, 0xc6674d];

  function buildHouses() {
    var i;
    for (i = 0; i < 10; i++) {
      var north = i < 5;
      var col = i % 5;
      houses.push({
        idx: i, id: 'house_' + i, lockId: 'key_house_' + i,
        cx: -32 + 16 * col, cz: north ? -9 : 9, rot: north ? 0 : Math.PI,
        color: HOUSE_COLORS[i]
      });
    }
    houses.forEach(buildHouse);
  }

  /* --------------------------------------------------------- street network */
  function buildStreets() {
    var xs = [-42, 42];
    houses.forEach(function (h) { xs.push(nodes[h.streetNode].x); });
    xs.sort(function (a, b) { return a - b; });
    var prev = null;
    xs.forEach(function (x) {
      var id = 'st1:' + Math.round(x * 10);
      if (!nodes[id]) node(id, x, 0, null, 'street');
      if (prev) edge(prev, id);
      prev = id;
    });
    // الجادة الغربية والشرقية
    node('avW1', -42, 10, null, 'street'); node('avE1', 42, 10, null, 'street');
    node('st2:-420', -42, 19, null, 'street'); node('st2:420', 42, 19, null, 'street');
    chain(['st1:-420', 'avW1', 'st2:-420']);
    chain(['st1:420', 'avE1', 'st2:420']);
    // الشارع الثاني
    var x2 = [-42, -30, -26, -12, 0, 12, 27, 30, 42];
    var p2 = null;
    x2.forEach(function (x) {
      var id = 'st2:' + Math.round(x * 10);
      if (!nodes[id]) node(id, x, 19, null, 'street');
      if (p2) edge(p2, id);
      p2 = id;
    });
    // المقاعد العامة على العشب بين الصف الجنوبي والشارع الثاني
    [-30, -12, 12, 30].forEach(function (x, i) {
      var nid = node('bench' + i, x, 15.8, null, 'street');
      edge(nid, 'st2:' + Math.round(x * 10));
      add(x, 0.1, 15.8, 1.8, 0.4, 0.55, COL.table);
      add(x, 0.5, 15.4, 1.8, 0.5, 0.12, COL.table);
      benches.push({ id: 'bench' + i, node: nid, x: x, z: 15.8, fx: 0, fz: -1 });
    });
    // أشجار على الأرصفة
    [-46, -38, -22, -8, 8, 22, 38, 46].forEach(function (x) { tree(x, 17.4 - 3.4, 0.8); });
    [-46, -20, -8, 8, 22, 46].forEach(function (x) { tree(x, 22.9, 0.8); });
  }

  /* ------------------------------------------------------------- facilities */
  function lowWall(x0, z0, x1, z1, gaps, c, h) {
    // جدار منخفض: أفقي إن z0==z1، رأسي إن x0==x1
    h = h || WALL_H;
    var i, cur;
    if (z0 === z1) {
      cur = x0;
      gaps = (gaps || []).slice().sort(function (a, b) { return a[0] - b[0]; });
      for (i = 0; i <= gaps.length; i++) {
        var e = gaps[i] ? gaps[i][0] : x1;
        if (e > cur + 0.01) add((cur + e) / 2, 0, z0, e - cur, h, WALL_T, c);
        if (gaps[i]) cur = gaps[i][1];
      }
    } else {
      add(x0, 0, (z0 + z1) / 2, WALL_T, h, z1 - z0, c);
    }
  }

  function addSpot(place, id, x, z, fx, fz, act, via) {
    var nid = node(place.id + ':' + id, x, z, null, 'spot');
    if (via) edge(nid, via);
    place.spots.push({ id: place.id + ':' + id, node: nid, x: x, z: z, fx: fx, fz: fz, act: act });
    return nid;
  }

  function buildUniversity() {
    var P = { id: 'univ', nameAr: 'الجامعة', kind: 'public', open: [8, 17], spots: [], icon: '🎓' };
    places.univ = P;
    var x0 = -36, x1 = -16, z0 = 26, z1 = 40;
    add(-26, 0, 33, 20, 0.1, 14, 0xe9e2d2);
    lowWall(x0, z0, x1, z0, [[-27.8, -24.2]], 0xd8c9ab);
    lowWall(x0, z0, x0, z1, null, 0xd8c9ab);
    lowWall(x1, z0, x1, z1, null, 0xd8c9ab);
    lowWall(x0, z1, x1, z1, null, 0xd8c9ab);
    // واجهة بأعمدة وجملون بسيط
    [-35, -29.5, -22.5, -17].forEach(function (x) { add(x, 0, z0 - 0.4, 0.7, 3.4, 0.7, 0xf1ead9); });
    add(-26, 3.4, z0 - 0.4, 20, 0.5, 1.0, 0xc86f58);
    add(-26, 3.9, z0 - 0.4, 10, 0.6, 0.8, 0xc86f58);
    add(-26, 0.0, z1 - 0.2, 12, 2.2, 0.15, COL.board); // السبورة
    // مدخل
    node('univ:gate', -26, 24.2, null, 'spot');
    node('univ:hall0', -26, 27.5, null, 'spot');
    node('univ:yard', -26, 22.8, null, 'street');
    // الواجهة تمر عبر الرصيف
    edge('st2:-260', 'univ:yard'); edge('univ:yard', 'univ:gate'); edge('univ:gate', 'univ:hall0');
    var rows = [0, 1, 2];
    var prev = 'univ:hall0';
    rows.forEach(function (r) {
      var zd = 31 + r * 3;
      var zs = zd - 1.2;
      var hub = node('univ:aisle' + r, -26, zs, null, 'spot');
      edge(prev, hub); prev = hub;
      [-34, -32, -30, -28.2].forEach(function (x, i) {
        add(x, 0, zd, 1.5, 0.85, 0.7, COL.table);         // مكتب
        add(x, 0, zs, 0.55, 0.45, 0.55, COL.sofaDark);     // مقعد
        addSpot(P, 'seat' + r + i, x, zs, 0, 1, 'learn', hub);
      });
    });
    var lib = node('univ:lib', -22.5, 33, null, 'spot');
    edge('univ:aisle1', lib);
    add(-18, 0, 36.5, 0.5, 2.0, 5.4, COL.shelf);
    add(-18.3, 1.0, 36.5, 0.2, 0.2, 5.0, COL.bookA);
    add(-18.3, 1.5, 36.5, 0.2, 0.2, 5.0, COL.bookB);
    add(-18.3, 0.5, 36.5, 0.2, 0.2, 5.0, COL.bookC);
    add(-21, 0, 32.4, 2.2, 0.75, 1.2, COL.table);
    addSpot(P, 'read0', -22.4, 31.0, 1, 0, 'read', lib);
    addSpot(P, 'read1', -22.4, 34.5, 1, 0, 'read', lib);
    addSpot(P, 'read2', -19.5, 34.4, 1, 0, 'read', lib);
    // مقاعد الفناء أمام الجامعة
    [-31, -21].forEach(function (x, i) {
      add(x, 0.1, 24.0, 1.8, 0.4, 0.55, COL.table);
      add(x, 0.5, 23.7, 1.8, 0.5, 0.12, COL.table);
      var nid = node('univ:yb' + i, x, 23.4, null, 'spot');
      edge(nid, 'univ:yard');
      P.spots.push({ id: 'univ:yb' + i, node: nid, x: x, z: 23.4, fx: 0, fz: 1, act: 'chat_sit' });
    });
    P.entry = 'univ:gate';
    P.rect = { x0: x0, x1: x1, z0: z0, z1: z1 };
    P.labelPos = { x: -26, y: 4.6, z: z0 - 0.4 };
    tree(-37.5, 25, 0.9); tree(-14.5, 25, 0.9);
  }

  var MARKET_SHOPS = [
    { id: 'clothes', nameAr: 'محل الملابس', icon: '👕', col: 0x4f9fd9 }, { id: 'shoes', nameAr: 'محل الأحذية', icon: '👟', col: 0x8a5a3c },
    { id: 'veg', nameAr: 'محل الخضروات', icon: '🥕', col: 0x58a85a }, { id: 'fruit', nameAr: 'محل الفواكه', icon: '🍎', col: 0xe85b5b },
    { id: 'meat', nameAr: 'محل اللحوم', icon: '🥩', col: 0xb04a4a }, { id: 'fish', nameAr: 'محل الأسماك', icon: '🐟', col: 0x4a90b8 },
    { id: 'grain', nameAr: 'محل الحبوب والبقوليات', icon: '🌾', col: 0xd9b45a }, { id: 'grocery', nameAr: 'محل المواد الغذائية', icon: '🧂', col: 0xe9923b },
    { id: 'bakery', nameAr: 'المخبز', icon: '🍞', col: 0xc98a4a }, { id: 'sweets', nameAr: 'محل الحلويات', icon: '🍰', col: 0xe36f9a },
    { id: 'drinks', nameAr: 'محل المشروبات', icon: '🥤', col: 0x45b8ac }, { id: 'home', nameAr: 'محل مستلزمات المنزل', icon: '🧹', col: 0xb07cd8 }
  ];
  var shopLabels = [];
  function shade(c, f) {
    var r = Math.min(255, Math.round(((c >> 16) & 255) * f)), g = Math.min(255, Math.round(((c >> 8) & 255) * f)), b = Math.min(255, Math.round((c & 255) * f));
    return (r << 16) | (g << 8) | b;
  }

  function buildMarket() {
    var P = { id: 'market', nameAr: 'السوق', kind: 'public', open: [9, 20], spots: [], icon: '🛒' };
    places.market = P;
    add(0, 0, 32.5, 22, 0.08, 15, 0xded6c3);
    node('mk:yard', 0, 22.8, null, 'street');
    node('mk:gate', 0, 25.4, null, 'spot');
    node('mk:aisleMid', 0, 32.2, null, 'spot');
    edge('st2:0', 'mk:yard'); edge('mk:yard', 'mk:gate'); edge('mk:gate', 'mk:aisleMid');
    // 12 محلاً (صفّان × 6): الترتيب = ترتيب SHOPS في world_curriculum.js (معرّف المحل يربط المخزون والأسعار).
    var stallX = [-9, -5.4, -1.8, 1.8, 5.4, 9];
    var prevL = 'mk:aisleMid', prevR = 'mk:aisleMid';
    stallX.forEach(function (x, i) {
      var hub = node('mk:aisle' + i, x, 32.2, null, 'spot');
      if (x < 0) { if (i === 2) edge('mk:aisleMid', hub); else edge('mk:aisle' + (i + 1), hub); }
      else { if (i === 3) edge('mk:aisleMid', hub); else edge('mk:aisle' + (i - 1), hub); }
    });
    stallX.forEach(function (x, i) {
      var hub = 'mk:aisle' + i;
      [[28.4, 30.3, 1], [36.2, 34.2, -1]].forEach(function (rowDef, ri) {
        var zs = rowDef[0], zc = rowDef[1], dir = rowDef[2], idx = ri * 6 + i, sh = MARKET_SHOPS[idx];
        var c = sh.col, back = zs - dir * 0.95;
        add(x, 0, zs, 3.0, 0.95, 1.1, COL.crate);                 // طاولة البيع
        add(x - 1.35, 0, zs, 0.14, 2.3, 0.14, COL.trunk);
        add(x + 1.35, 0, zs, 0.14, 2.3, 0.14, COL.trunk);
        add(x, 2.3, zs, 3.3, 0.14, 1.9, c);                       // مظلة بلون المحل
        add(x, 2.46, zs + dir * 0.98, 2.7, 0.5, 0.08, c);         // لافتة الاسم
        add(x, 0, back, 3.0, 1.9, 0.22, COL.shelf);               // رف خلفي
        for (var tier = 0; tier < 3; tier++) for (var k = 0; k < 4; k++) {
          add(x - 1.05 + k * 0.7, 0.35 + tier * 0.55, back + dir * 0.22, 0.42, 0.3, 0.3, shade(c, 0.75 + ((k + tier) % 3) * 0.22));
        }
        for (var q = 0; q < 3; q++) {                                // منتجات على الطاولة + بطاقات أسعار
          add(x - 0.9 + q * 0.9, 0.95, zs, 0.55, 0.3, 0.55, shade(c, 0.8 + q * 0.2));
          add(x - 0.9 + q * 0.9, 0.78, zs + dir * 0.58, 0.4, 0.16, 0.04, 0xfffbe6);
        }
        shopLabels.push({ id: sh.id, nameAr: sh.nameAr, icon: sh.icon, x: x, y: 3.3, z: zs + dir * 0.98 });
        addSpot(P, 'stall' + idx, x, zc, 0, dir, 'shop', hub);
        P.spots[P.spots.length - 1].shop = sh.id;
      });
    });
    // براميل وصناديق زينة
    add(-10, 0, 25.5, 0.8, 0.9, 0.8, COL.crate); add(10, 0, 25.5, 0.8, 0.9, 0.8, COL.crate);
    add(-9.5, 0, 38.5, 1.1, 0.8, 1.1, COL.brick); add(9.5, 0, 38.5, 1.1, 0.8, 1.1, COL.brick);
    lowWall(-11, 25, 11, 25, [[-2.4, 2.4]], COL.fence, 0.6);
    P.entry = 'mk:gate';
    P.rect = { x0: -11, x1: 11, z0: 25, z1: 40 };
    P.labelPos = { x: 0, y: 3.6, z: 25.5 };
  }

  function buildStadium() {
    var P = { id: 'stadium', nameAr: 'ملعب كرة القدم', kind: 'public', open: [10, 22], spots: [], icon: '⚽', pitch: { x0: 18, x1: 36, z0: 28.5, z1: 40 } };
    places.stadium = P;
    add(27, 0, 34.5, 24, 0.08, 19, 0xcfd8cf);
    add(27, 0.04, 34.25, 18, 0.04, 11.5, COL.pitch);
    var i;
    for (i = 0; i < 6; i++) add(18 + 1.5 + i * 3, 0.07, 34.25, 1.5, 0.02, 11.5, COL.pitch2);
    // خطوط الملعب
    add(27, 0.09, 28.6, 18, 0.02, 0.15, COL.line); add(27, 0.09, 39.9, 18, 0.02, 0.15, COL.line);
    add(18.1, 0.09, 34.25, 0.15, 0.02, 11.4, COL.line); add(35.9, 0.09, 34.25, 0.15, 0.02, 11.4, COL.line);
    add(27, 0.09, 34.25, 0.15, 0.02, 11.4, COL.line);
    add(27, 0.09, 34.25, 2.6, 0.02, 0.15, COL.line); add(27, 0.09, 33.0, 2.6, 0.02, 0.15, COL.line); add(27, 0.09, 35.5, 2.6, 0.02, 0.15, COL.line);
    // المرميان
    [[17.6, 1], [36.4, -1]].forEach(function (g) {
      add(g[0], 0, 32.6, 0.12, 1.7, 0.12, COL.white); add(g[0], 0, 35.9, 0.12, 1.7, 0.12, COL.white);
      add(g[0], 1.7, 34.25, 0.12, 0.12, 3.4, COL.white);
      add(g[0] + g[1] * 0.6, 0.0, 34.25, 0.05, 1.5, 3.2, 0xdfe5ea);
    });
    // المدرجات (على طول الجهة الشمالية)
    [0, 1, 2].forEach(function (s) {
      add(21.75, 0, 26.7 - s * 0.75, 7.5, 0.5 + s * 0.45, 0.8, s % 2 ? COL.stand2 : COL.stand);
      add(32.25, 0, 26.7 - s * 0.75, 7.5, 0.5 + s * 0.45, 0.8, s % 2 ? COL.stand2 : COL.stand);
    });
    // فتحة مدخل بين المدرجات (عرض 4)
    // نقاط التنقل
    node('sd:yard', 27, 22.8, null, 'street');
    node('sd:gate', 27, 24.4, null, 'spot');
    node('sd:walk', 27, 27.9, null, 'spot');
    edge('st2:270', 'sd:yard'); edge('sd:yard', 'sd:gate'); edge('sd:gate', 'sd:walk');
    // ممر المدرجات الأمامي: النقاط خلف الصف الأول من المدرجات
    var hubDefs = [['swm4', -4, 'sd:walk'], ['swm8', -8, 'sd:swm4'], ['swp4', 4, 'sd:walk'], ['swp8', 8, 'sd:swp4']];
    hubDefs.forEach(function (d) {
      node('sd:' + d[0], 27 + d[1], 27.9, null, 'spot');
      edge(d[2], 'sd:' + d[0]);
    });
    // شبكة الملعب 3×3
    var gx = [21, 27, 33], gz = [30.5, 34.25, 38.5];
    gz.forEach(function (z, zi) {
      gx.forEach(function (x, xi) {
        node('sd:p' + zi + xi, x, z, null, 'spot');
        if (xi > 0) edge('sd:p' + zi + (xi - 1), 'sd:p' + zi + xi);
        if (zi > 0) edge('sd:p' + (zi - 1) + xi, 'sd:p' + zi + xi);
      });
    });
    edge('sd:walk', 'sd:p01');
    P.pitchNodes = [];
    gz.forEach(function (z, zi) { gx.forEach(function (x, xi) { P.pitchNodes.push('sd:p' + zi + xi); P.spots.push({ id: 'sd:play' + zi + xi, node: 'sd:p' + zi + xi, x: x, z: z, fx: 0, fz: 1, act: 'play' }); }); });
    // مقاعد المشاهدة أمام المدرجات (تُربط بأقرب نقطة في الممر)
    [-8, -6, -4, 4, 6, 8].forEach(function (dx, i) {
      var hubName = dx === -8 ? 'swm8' : dx === -6 ? 'swm4' : dx === -4 ? 'swm4' : dx === 4 ? 'swp4' : dx === 6 ? 'swp4' : 'swp8';
      var nid = node('sd:watch' + i, 27 + dx, 28.1, null, 'spot');
      edge(nid, 'sd:' + hubName);
      P.spots.push({ id: 'sd:watch' + i, node: nid, x: 27 + dx, z: 28.1, fx: 0, fz: 1, act: 'watch_game' });
    });
    P.entry = 'sd:gate';
    P.rect = { x0: 15, x1: 39, z0: 24.5, z1: 43 };
    P.labelPos = { x: 27, y: 4.2, z: 25 };
    P.center = { x: 27, z: 34.25 };
    lowWall(15, 24.5, 39, 24.5, [[25, 29]], COL.fence, 0.6);
    lowWall(15, 24.5, 15, 43, null, COL.fence, 0.6);
    lowWall(39, 24.5, 39, 43, null, COL.fence, 0.6);
    lowWall(15, 43, 39, 43, null, COL.fence, 0.6);
    tree(14, 44, 0.9); tree(40.2, 44, 0.9);
  }

  // «دار الثقافة»: مكتبة/قاعة قراءة غرب الجامعة. يربطها نقطة شارع بالشارع الثاني (st2:-420). الوكلاء يقرؤون هنا ما جلبه الخادم.
  function buildCulture() {
    var P = { id: 'culture', nameAr: 'دار الثقافة', kind: 'public', open: [9, 21], spots: [], icon: '🏛️' };
    places.culture = P;
    var x0 = -51, x1 = -38.5, z0 = 26, z1 = 40, cx = (x0 + x1) / 2, STONE = 0xe6dccb, ROOF = 0x7a5c8a;
    add(cx, 0, 33, x1 - x0, 0.1, z1 - z0, STONE);
    lowWall(x0, z0, x1, z0, [[cx - 1.4, cx + 1.4]], 0xd6c9b0);
    lowWall(x0, z0, x0, z1, null, 0xd6c9b0); lowWall(x1, z0, x1, z1, null, 0xd6c9b0); lowWall(x0, z1, x1, z1, null, 0xd6c9b0);
    [x0 + 0.8, cx - 2.2, cx + 2.2, x1 - 0.8].forEach(function (x) { add(x, 0, z0 - 0.4, 0.6, 3.2, 0.6, 0xf1ead9); });
    add(cx, 3.2, z0 - 0.4, x1 - x0, 0.45, 1.0, ROOF); add(cx, 3.65, z0 - 0.4, 7, 0.55, 0.8, ROOF);
    // رفوف الكتب على الجدار الخلفي والجانبين
    [[cx, z1 - 0.9, 10, 0.5], [x0 + 0.7, 33, 0.5, 9], [x1 - 0.7, 33, 0.5, 9]].forEach(function (b, bi) {
      add(b[0], 0, b[1], b[2], 2.2, b[3], COL.shelf);
      for (var t = 0; t < 3; t++) for (var k = 0; k < (bi === 0 ? 10 : 8); k++) {
        var bx = bi === 0 ? b[0] - 4.5 + k * 0.95 : b[0], bz = bi === 0 ? b[1] - 0.05 : 29.5 + k * 1.05;
        add(bx, 0.3 + t * 0.62, bz, bi === 0 ? 0.6 : 0.35, 0.45, bi === 0 ? 0.35 : 0.6, [COL.bookA, COL.bookB, COL.bookC][(k + t) % 3]);
      }
    });
    // طاولات القراءة (4) مع مقاعدها
    var seats = [[cx - 3.2, 30.6], [cx + 3.2, 30.6], [cx - 3.2, 35.2], [cx + 3.2, 35.2]];
    seats.forEach(function (q) { add(q[0], 0, q[1], 2.6, 0.8, 1.2, COL.table); add(q[0], 0.8, q[1], 0.5, 0.05, 0.4, COL.bookB); });
    node('cu:yard', cx, 22.8, null, 'street'); node('cu:gate', cx, 24.4, null, 'spot'); node('cu:hall', cx, 28.2, null, 'spot');
    edge('st2:-420', 'cu:yard'); edge('cu:yard', 'cu:gate'); edge('cu:gate', 'cu:hall');
    seats.forEach(function (q, i) { addSpot(P, 'read' + i, q[0], q[1] - 1.15, 0, 1, 'read_culture', 'cu:hall'); });
    addSpot(P, 'shelf0', cx - 2.5, z1 - 2.2, 0, 1, 'observe', 'cu:hall'); addSpot(P, 'shelf1', cx + 2.5, z1 - 2.2, 0, 1, 'observe', 'cu:hall');
    P.entry = 'cu:gate'; P.rect = { x0: x0, x1: x1, z0: 25, z1: 40.5 }; P.labelPos = { x: cx, y: 4.3, z: 25.5 };
    tree(x1 + 1.2, 44, 0.9); tree(x0 - 0.2, 44, 0.9);
  }

  /* ------------------------------------------------------------------ build */
  buildTerrain();
  buildHouses();
  buildStreets();
  buildUniversity();
  buildMarket();
  buildStadium();
  buildCulture();

  houses.forEach(function (h) {
    labels.push({ id: h.id, x: h.labelPos.x, y: h.labelPos.y, z: h.labelPos.z });
  });

  // تحقق مبدئي: كل حافة تشير إلى عقدتين موجودتين.
  edges.forEach(function (e) {
    if (!nodes[e[0]] || !nodes[e[1]]) throw new Error('layout: edge to missing node ' + e.join('->'));
  });

  var ACT_ICON = {
    sit_tv: '📺', watch_tv: '📺', cook: '🍳', eat: '🍽️', fridge: '🧊', sleep: '😴', wash: '🚿',
    balcony_sit: '🌤️', observe: '👀', learn: '📚', read: '📖', shop: '🛒', play: '⚽',
    watch_game: '🏟️', read_culture: '📖', chat_sit: '💬', rest: '🪑', stand: '', walk: ''
  };

  return {
    BOUNDS: BOUNDS, HOUSE_W: HOUSE_W, HOUSE_D: HOUSE_D, WALL_H: WALL_H,
    boxes: boxes, nodes: nodes, edges: edges, places: places, houses: houses,
    labels: labels, shopLabels: shopLabels, marketShops: MARKET_SHOPS, benches: benches, ACT_ICON: ACT_ICON, COL: COL
  };
});
