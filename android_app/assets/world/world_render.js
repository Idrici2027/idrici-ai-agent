/* eslint-disable */
/**
 * world_render.js — رسم العالم (WebGL خام بلا مكتبات، مثل avatar.html) + الكاميرا
 * + الاختيار + واجهة المشاهدة. لا منطق سلوك هنا: يقرأ حالة المحرك فقط.
 *
 * الأداء: هندسة المباني الثابتة في مخزن واحد يُرسم بنداء واحد؛ الروبوتات من
 * مكعب وحدة واحد بمصفوفات (≈15 نداء رسم للروبوت). سقف 30 إطاراً/ث، ودقة
 * الشاشة مقيّدة بـ1.5، وتتوقف الحلقة كلياً عند setActive(false).
 */
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory(require('./world_layout.js'), require('./world_engine.js'));
  else root.WorldRender = factory(root.WorldLayout, root.WorldEngine);
})(typeof self !== 'undefined' ? self : this, function (L, E) {
  'use strict';
  var Cul = (typeof module === 'object' && module.exports) ? require('./world_culture_client.js') : (typeof self !== 'undefined' ? self.WorldCulture : null);

  /* ---------------------------------------------------------------- math */
  function m4() { return new Float32Array(16); }
  function ident(o) { o = o || m4(); o.fill(0); o[0] = o[5] = o[10] = o[15] = 1; return o; }
  function mul(a, b, o) {
    o = o || m4();
    var r = new Float32Array(16);
    for (var c = 0; c < 4; c++) for (var rr = 0; rr < 4; rr++) {
      r[c * 4 + rr] = a[rr] * b[c * 4] + a[4 + rr] * b[c * 4 + 1] + a[8 + rr] * b[c * 4 + 2] + a[12 + rr] * b[c * 4 + 3];
    }
    o.set(r); return o;
  }
  function perspective(fovy, aspect, n, f) {
    var t = 1 / Math.tan(fovy / 2), o = m4();
    o[0] = t / aspect; o[5] = t; o[10] = (f + n) / (n - f); o[11] = -1; o[14] = 2 * f * n / (n - f);
    return o;
  }
  function lookAt(ex, ey, ez, tx, ty, tz) {
    var fx = tx - ex, fy = ty - ey, fz = tz - ez, fl = Math.hypot(fx, fy, fz); fx /= fl; fy /= fl; fz /= fl;
    var sx = -fz, sy = 0, sz = fx; // f × up(0,1,0)
    var sl = Math.hypot(sx, sy, sz); sx /= sl; sz /= sl;
    var ux = sy * fz - sz * fy, uy = sz * fx - sx * fz, uz = sx * fy - sy * fx;
    var o = m4();
    o[0] = sx; o[4] = sy; o[8] = sz; o[1] = ux; o[5] = uy; o[9] = uz; o[2] = -fx; o[6] = -fy; o[10] = -fz;
    o[12] = -(sx * ex + sy * ey + sz * ez); o[13] = -(ux * ex + uy * ey + uz * ez); o[14] = (fx * ex + fy * ey + fz * ez);
    o[15] = 1;
    return o;
  }
  function translate(x, y, z) { var o = ident(); o[12] = x; o[13] = y; o[14] = z; return o; }
  function scale(x, y, z) { var o = ident(); o[0] = x; o[5] = y; o[10] = z; return o; }
  function rotY(a) { var o = ident(), c = Math.cos(a), s = Math.sin(a); o[0] = c; o[2] = -s; o[8] = s; o[10] = c; return o; }
  function rotX(a) { var o = ident(), c = Math.cos(a), s = Math.sin(a); o[5] = c; o[6] = s; o[9] = -s; o[10] = c; return o; }
  function project(vp, x, y, z, w, h) {
    var cx = vp[0] * x + vp[4] * y + vp[8] * z + vp[12], cy = vp[1] * x + vp[5] * y + vp[9] * z + vp[13];
    var cw = vp[3] * x + vp[7] * y + vp[11] * z + vp[15];
    if (cw <= 0.01) return null;
    return { x: (cx / cw * 0.5 + 0.5) * w, y: (1 - (cy / cw * 0.5 + 0.5)) * h, w: cw };
  }
  function hex(c) { return [((c >> 16) & 255) / 255, ((c >> 8) & 255) / 255, (c & 255) / 255]; }
  function hexStr(s) { var n = parseInt(String(s).replace('#', ''), 16); return hex(isNaN(n) ? 0x4f9fd9 : n); }

  /* --------------------------------------------------------------- camera */
  var FOV = 50 * Math.PI / 180;
  function Camera() {
    this.yaw = 0.0; this.pitch = 0.95; this.dist = 88;
    this.tx = 0; this.ty = 0; this.tz = 12;
    this.gyaw = 0.0; this.gpitch = 0.95; this.gdist = 88;
    this.gx = 0; this.gy = 0; this.gz = 12;
    this.mode = 'overview'; this.followId = null; this.houseIdx = null;
    this.userDist = null;
  }
  Camera.prototype.eye = function () {
    var cp = Math.cos(this.pitch);
    return [this.tx + this.dist * Math.sin(this.yaw) * cp, this.ty + this.dist * Math.sin(this.pitch), this.tz + this.dist * Math.cos(this.yaw) * cp];
  };
  Camera.prototype.smooth = function (dt) {
    var k = 1 - Math.exp(-dt * 5);
    this.tx += (this.gx - this.tx) * k; this.ty += (this.gy - this.ty) * k; this.tz += (this.gz - this.tz) * k;
    this.dist += (this.gdist - this.dist) * k; this.pitch += (this.gpitch - this.pitch) * k;
    var dy = this.gyaw - this.yaw; while (dy > Math.PI) dy -= Math.PI * 2; while (dy < -Math.PI) dy += Math.PI * 2;
    this.yaw += dy * k;
  };
  Camera.prototype.matrix = function (aspect) {
    var e = this.eye();
    return mul(perspective(FOV, aspect, 1, 400), lookAt(e[0], e[1], e[2], this.tx, this.ty, this.tz));
  };
  // شعاع من نقطة على الشاشة (بالبكسل) إلى المستوى y=0
  Camera.prototype.groundHit = function (px, py, w, h) {
    var e = this.eye();
    var fx = this.tx - e[0], fy = this.ty - e[1], fz = this.tz - e[2], fl = Math.hypot(fx, fy, fz); fx /= fl; fy /= fl; fz /= fl;
    var sx = -fz, sz = fx, sl = Math.hypot(sx, sz); sx /= sl; sz /= sl;
    var ux = -sz * fy, uy = sz * fx - sx * fz, uz = sx * fy;
    var th = Math.tan(FOV / 2), asp = w / h;
    var nx = (px / w) * 2 - 1, ny = 1 - (py / h) * 2;
    var dx = fx + sx * nx * th * asp + ux * ny * th, dy = fy + uy * ny * th, dz = fz + sz * nx * th * asp + uz * ny * th;
    if (dy >= -1e-4) return null;
    var t = -e[1] / dy;
    return { x: e[0] + dx * t, z: e[2] + dz * t };
  };

  /* ----------------------------------------------------------- mesh build */
  var FACES = [
    [[1, 0, 0], [[.5, -.5, -.5], [.5, .5, -.5], [.5, .5, .5], [.5, -.5, .5]]],
    [[-1, 0, 0], [[-.5, -.5, .5], [-.5, .5, .5], [-.5, .5, -.5], [-.5, -.5, -.5]]],
    [[0, 1, 0], [[-.5, .5, -.5], [-.5, .5, .5], [.5, .5, .5], [.5, .5, -.5]]],
    [[0, -1, 0], [[-.5, -.5, .5], [-.5, -.5, -.5], [.5, -.5, -.5], [.5, -.5, .5]]],
    [[0, 0, 1], [[-.5, -.5, .5], [.5, -.5, .5], [.5, .5, .5], [-.5, .5, .5]]],
    [[0, 0, -1], [[.5, -.5, -.5], [-.5, -.5, -.5], [-.5, .5, -.5], [.5, .5, -.5]]]
  ];
  var QUAD = [0, 1, 2, 0, 2, 3];

  function buildStatic(boxes) {
    var out = new Float32Array(boxes.length * 36 * 9), o = 0;
    for (var i = 0; i < boxes.length; i++) {
      var b = boxes[i], c = hex(b[6]);
      for (var f = 0; f < 6; f++) {
        var n = FACES[f][0], v = FACES[f][1];
        for (var q = 0; q < 6; q++) {
          var p = v[QUAD[q]];
          out[o++] = b[0] + p[0] * b[3]; out[o++] = b[1] + b[4] / 2 + p[1] * b[4]; out[o++] = b[2] + p[2] * b[5];
          out[o++] = n[0]; out[o++] = n[1]; out[o++] = n[2];
          out[o++] = c[0]; out[o++] = c[1]; out[o++] = c[2];
        }
      }
    }
    return out;
  }
  function buildCube() {
    var out = new Float32Array(36 * 6), o = 0;
    for (var f = 0; f < 6; f++) {
      var n = FACES[f][0], v = FACES[f][1];
      for (var q = 0; q < 6; q++) { var p = v[QUAD[q]]; out[o++] = p[0]; out[o++] = p[1]; out[o++] = p[2]; out[o++] = n[0]; out[o++] = n[1]; out[o++] = n[2]; }
    }
    return out;
  }
  function buildSphere(seg, ring) {
    var verts = [];
    function P(a, b) { var th = a / seg * Math.PI * 2, ph = b / ring * Math.PI; return [Math.sin(ph) * Math.cos(th) * .5, Math.cos(ph) * .5, Math.sin(ph) * Math.sin(th) * .5]; }
    for (var b = 0; b < ring; b++) for (var a = 0; a < seg; a++) {
      var p00 = P(a, b), p10 = P(a + 1, b), p01 = P(a, b + 1), p11 = P(a + 1, b + 1);
      [p00, p10, p11, p00, p11, p01].forEach(function (p) { verts.push(p[0], p[1], p[2], p[0] * 2, p[1] * 2, p[2] * 2); });
    }
    return new Float32Array(verts);
  }

  /* --------------------------------------------------------------- strings */
  var ACT_AR = {
    idle: 'يفكر', sleep: 'نائم', home_chill: 'يسترخي في البيت', home_cook_eat: 'يطبخ ويأكل', home_balcony: 'في الشرفة',
    home_wander: 'يتجول في البيت', stroll: 'يتجول في الشوارع', observe: 'يراقب المحيط', rest: 'يستريح على مقعد',
    univ: 'في الجامعة', culture: 'في دار الثقافة', market: 'في السوق', stadium_play: 'يلعب كرة القدم', stadium_watch: 'يشاهد المباراة', meet: 'يبحث عن صديق',
    talking: 'يتحدث مع روبوت آخر', chat_with_user: 'يتحدث معك'
  };
  var DO_AR = {
    sleep: 'نائم', sit_tv: 'يشاهد التلفاز', watch_tv: 'يشاهد التلفاز', cook: 'يطبخ', eat: 'يأكل', fridge: 'عند الثلاجة', wash: 'في الحمام',
    balcony_sit: 'يجلس في الشرفة', observe: 'يراقب', learn: 'يتعلم', read: 'يقرأ', read_culture: 'يقرأ في دار الثقافة', shop: 'يتسوق', play: 'يلعب الكرة',
    watch_game: 'يشاهد المباراة', chat_sit: 'يجلس ويتحدث', rest: 'يستريح', stand: 'واقف'
  };

  /* ------------------------------------------------------------------ app */
  function create(env) {
    var doc = env.document, win = env.window, canvas = env.canvas, bridge = env.bridge || function () {};
    var $ = function (id) { return doc.getElementById(id); };
    var gl = canvas.getContext('webgl', { antialias: true, alpha: false, powerPreference: 'low-power' }) ||
      canvas.getContext('experimental-webgl');
    if (!gl) throw new Error('webgl');

    function sh(type, src) {
      var s = gl.createShader(type); gl.shaderSource(s, src); gl.compileShader(s);
      if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error('shader: ' + gl.getShaderInfoLog(s));
      return s;
    }
    var prog = gl.createProgram();
    gl.attachShader(prog, sh(gl.VERTEX_SHADER,
      'attribute vec3 aPos;attribute vec3 aNor;attribute vec3 aCol;uniform mat4 uVP;uniform mat4 uM;varying vec3 vN;varying vec3 vC;varying float vH;' +
      'void main(){vec4 wp=uM*vec4(aPos,1.0);vN=mat3(uM)*aNor;vC=aCol;vH=wp.y;gl_Position=uVP*wp;}'));
    gl.attachShader(prog, sh(gl.FRAGMENT_SHADER,
      'precision mediump float;varying vec3 vN;varying vec3 vC;varying float vH;uniform vec3 uLD;uniform vec3 uLC;uniform vec3 uAmb;uniform float uAlpha;' +
      'void main(){vec3 n=normalize(vN);float d=max(dot(n,uLD),0.0);vec3 l=uAmb+uLC*d;vec3 c=vC*l*(0.92+0.08*clamp(vH*0.4,0.0,1.0));gl_FragColor=vec4(c,uAlpha);}'));
    gl.linkProgram(prog);
    if (!gl.getProgramParameter(prog, gl.LINK_STATUS)) throw new Error('link: ' + gl.getProgramInfoLog(prog));
    gl.useProgram(prog);
    var aPos = gl.getAttribLocation(prog, 'aPos'), aNor = gl.getAttribLocation(prog, 'aNor'), aCol = gl.getAttribLocation(prog, 'aCol');
    var uVP = gl.getUniformLocation(prog, 'uVP'), uM = gl.getUniformLocation(prog, 'uM'), uLD = gl.getUniformLocation(prog, 'uLD'),
      uLC = gl.getUniformLocation(prog, 'uLC'), uAmb = gl.getUniformLocation(prog, 'uAmb'), uAlpha = gl.getUniformLocation(prog, 'uAlpha');

    function buf(data) { var b = gl.createBuffer(); gl.bindBuffer(gl.ARRAY_BUFFER, b); gl.bufferData(gl.ARRAY_BUFFER, data, gl.STATIC_DRAW); return b; }
    var staticData = buildStatic(L.boxes), staticBuf = buf(staticData), staticCount = staticData.length / 9;
    var cubeBuf = buf(buildCube()), sphereData = buildSphere(12, 8), sphereBuf = buf(sphereData), sphereCount = sphereData.length / 6;

    gl.enable(gl.DEPTH_TEST); gl.enable(gl.CULL_FACE); gl.cullFace(gl.BACK);
    gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);

    var IDENT = ident();
    function drawStatic() {
      gl.bindBuffer(gl.ARRAY_BUFFER, staticBuf);
      gl.enableVertexAttribArray(aPos); gl.enableVertexAttribArray(aNor); gl.enableVertexAttribArray(aCol);
      gl.vertexAttribPointer(aPos, 3, gl.FLOAT, false, 36, 0);
      gl.vertexAttribPointer(aNor, 3, gl.FLOAT, false, 36, 12);
      gl.vertexAttribPointer(aCol, 3, gl.FLOAT, false, 36, 24);
      gl.uniformMatrix4fv(uM, false, IDENT); gl.uniform1f(uAlpha, 1);
      gl.drawArrays(gl.TRIANGLES, 0, staticCount);
    }
    function bindUnit(b) {
      gl.bindBuffer(gl.ARRAY_BUFFER, b);
      gl.enableVertexAttribArray(aPos); gl.enableVertexAttribArray(aNor); gl.disableVertexAttribArray(aCol);
      gl.vertexAttribPointer(aPos, 3, gl.FLOAT, false, 24, 0);
      gl.vertexAttribPointer(aNor, 3, gl.FLOAT, false, 24, 12);
    }
    function part(base, px, py, pz, sx, sy, sz, col, count) {
      var m = mul(base, mul(translate(px, py, pz), scale(sx, sy, sz)));
      gl.uniformMatrix4fv(uM, false, m); gl.vertexAttrib3f(aCol, col[0], col[1], col[2]);
      gl.drawArrays(gl.TRIANGLES, 0, count || 36);
    }
    function limb(base, px, py, pz, ang, len, w, col) {
      var m = mul(base, mul(translate(px, py, pz), mul(rotX(ang), mul(translate(0, -len / 2, 0), scale(w, len, w)))));
      gl.uniformMatrix4fv(uM, false, m); gl.vertexAttrib3f(aCol, col[0], col[1], col[2]);
      gl.drawArrays(gl.TRIANGLES, 0, 36);
    }

    /* ------------------------------------------------------------ state */
    var world = null, cam = new Camera(), W = 1, Hh = 1, dpr = 1;
    var scAcc = 0, selected = null, active = true, running = false, lastT = 0, accum = 0, lastSave = 0, fpsEma = 30;
    // حلقة الرسم: «جيل» لكل تشغيل؛ أي نداء rAF من جيل قديم يموت بصمت، فلا تتضاعف الحلقات أبداً
    // حتى لو تبادل setActive(false/true) بسرعة قبل أن يُنفَّذ النداء المعلّق (كان ذلك يسرّع العالم ويكرر التحديث).
    var loopGen = 0, framesRun = 0, lastFrameWall = 0, loopStarts = 0;
    function wallNow() { return win.performance && win.performance.now ? win.performance.now() : 0; }
    var vp = m4();
    var els = { houses: {}, places: {}, names: {}, bubbles: {}, badges: {} };
    var overlay = $('overlay');

    function mk(tag, cls, parent) { var e = doc.createElement(tag); e.className = cls; (parent || overlay).appendChild(e); return e; }

    function setupLabels() {
      L.houses.forEach(function (h) {
        var e = mk('div', 'tag house'); e.style.setProperty('--c', '#' + ('000000' + h.color.toString(16)).slice(-6));
        els.houses[h.id] = e;
      });
      Object.keys(L.places).forEach(function (id) {
        var p = L.places[id], e = mk('div', 'tag place'); e.textContent = p.icon + ' ' + p.nameAr; els.places[id] = e;
      });
    }

    function setupShopLabels() {
      els.shops = {};
      (L.shopLabels || []).forEach(function (sl) { var e = mk('div', 'tag shop'); e.textContent = sl.icon + ' ' + sl.nameAr; els.shops[sl.id] = e; });
    }
    function load(payload) {
      var recs = payload.records || [];
      world = new E.World(recs, { minutesPerSecond: payload.minutesPerSecond || 1.2, startMinutes: payload.clockMinutes, society: payload.society || null, seeds: payload.seeds || null });
      // استدراك محدود للوقت الذي كان التطبيق فيه مغلقاً: لا ندّعي محاكاة خادمية كاملة،
      // لكن لا يعود العالم متجمداً تماماً عند الرجوع. 15 دقيقة حقيقية كحد أقصى لكل تحميل.
      var offline = Number(payload.offlineSeconds || 0);
      if (isFinite(offline) && offline > 0) {
        var steps = Math.min(3600, Math.ceil(Math.min(900, offline) / 0.25));
        for (var oi = 0; oi < steps; oi++) world.update(0.25);
      }
      mindQ = [];
      // مخبر الأبحاث والحوار: الخادم يكتب المحتوى؛ Flutter يتصل به ويحفظ الملفات ويرجع النتيجة (labResult/dialogueResult).
      world.labHost = true; world.dialogueHost = true;
      world.on(function (e) {
        if (e.type === 'lab_request') bridge('lab:' + JSON.stringify(e.request));
        else if (e.type === 'dialogue_request') bridge('dlg:' + JSON.stringify(e.request));
      });
      world.on(function (e) { if (e.type === 'mind' && e.id === 'nemo') mindQ.push({ op: e.op, kind: e.kind, item: e.item }); });
      queueNemoAll();
      world.robots.forEach(function (r) {
        var n = mk('div', 'tag name'); n.style.setProperty('--c', r.rec.identity.color); n.textContent = r.rec.identity.nameAr;
        els.names[r.id] = n;
        var h = L.houses[r.houseIdx], he = els.houses[h.id];
        he.textContent = '🔑 بيت ' + r.rec.identity.nameAr;
        he.style.setProperty('--c', r.rec.identity.color);
      });
      world.markAllDirty();
      goOverview(true);
      bridge('ready');
    }

    // يُرسَل كل ما في سجل Nemo من حياة العالم إلى جسر Dart ليُنسخ إلى عقله المحلي (Dart يتجاهل المكرر).
    function queueNemoAll() {
      var r = world && world.byId.nemo; if (!r) return;
      var S = E.society.Mind;
      S.all(r.rec, { includeDisabled: false }).forEach(function (e) { if (e.cat !== 'skill') mindQ.push({ op: 'add', kind: e.cat, item: e.item }); });
      r.rec.skills.forEach(function (sk) { mindQ.push({ op: 'update', kind: 'skill', item: sk }); });
    }
    function flushMind(force) {
      if (!mindQ.length) return;
      while (mindQ.length) bridge('mind:' + JSON.stringify(mindQ.splice(0, 60)));
    }

    /* ------------------------------------------------------------- views */
    function goOverview(instant) {
      cam.mode = 'overview'; cam.followId = null; cam.houseIdx = null; cam.userDist = null;
      cam.gx = 0; cam.gz = 12; cam.gy = 0; cam.gdist = 88; cam.gpitch = 0.95; cam.gyaw = 0;
      if (instant) { cam.tx = cam.gx; cam.tz = cam.gz; cam.dist = cam.gdist; cam.pitch = cam.gpitch; cam.yaw = cam.gyaw; }
      refreshHud();
    }
    function follow(id) {
      if (!world || !world.byId[id]) return;
      cam.mode = 'follow'; cam.followId = id; cam.houseIdx = null; selected = id; refreshHud();
    }
    function houseView(idx) {
      cam.mode = 'house'; cam.houseIdx = idx; cam.followId = null;
      var h = L.houses[idx];
      cam.gx = h.cx; cam.gz = h.cz; cam.gy = 0; cam.gdist = 17; cam.gpitch = 1.2; cam.gyaw = h.rot === 0 ? 0 : Math.PI;
      refreshHud();
    }
    function updateCameraGoals() {
      if (cam.mode === 'follow' && world) {
        var r = world.byId[cam.followId];
        if (r) {
          cam.gx = r.x; cam.gz = r.z; cam.gy = 0.6;
          var d = cam.userDist != null ? cam.userDist : 20;
          if (r.indoors && cam.userDist == null) { d = 13; cam.gpitch = 1.15; } else { cam.gpitch = cam.userPitch != null ? cam.userPitch : 0.95; }
          cam.gdist = d;
        }
      }
    }

    /* --------------------------------------------------------------- HUD */
    var hud = {
      clock: $('clock'), card: $('card'), cardName: $('cardName'), cardAct: $('cardAct'), cardSub: $('cardSub'),
      bOver: $('bOver'), bNemo: $('bNemo'), bHouse: $('bHouse'), bIn: $('bIn'), bOut: $('bOut'),
      cFollow: $('cFollow'), cHouse: $('cHouse'), cClose: $('cClose'),
      score: $('score'), scT: $('scT'), scS: $('scS'), scP: $('scP'), scG: $('scG'), bExp: $('bExp'), bCol: $('bCol'), bAg: $('bAg')
    };
    var mindQ = [], mindT = 0, expanded = false, scKey = '';
    function refreshHud() {
      if (!hud.bOver) return;
      hud.bOver.classList.toggle('on', cam.mode === 'overview');
      hud.bNemo.classList.toggle('on', cam.mode === 'follow' && cam.followId === 'nemo');
      hud.bHouse.classList.toggle('on', cam.mode === 'house' && world && world.byId.nemo && cam.houseIdx === world.byId.nemo.houseIdx);
      hud.card.style.display = selected && world ? 'block' : 'none';
    }
    function two(n) { return (n < 10 ? '0' : '') + n; }
    function updateScore() {
      if (!hud.score || !world) return;
      var mv = world.matchView(), key = mv ? JSON.stringify([mv.phase, mv.clock, mv.teams && mv.teams.map(function (t) { return t.score; }), mv.flash && mv.flash.scorer, mv.ready, mv.finished]) : '';
      if (key === scKey) return; scKey = key;
      if (doc.body && doc.body.classList) doc.body.classList.toggle('mlive', !!mv);
      if (!mv) { hud.score.style.display = 'none'; return; }
      hud.score.style.display = 'block';
      function clr(el) { while (el.firstChild) el.removeChild(el.firstChild); }
      clr(hud.scT); clr(hud.scS); clr(hud.scP); clr(hud.scG);
      if (!mv.teams) { hud.scT.textContent = '⚽ المباراة #' + mv.no; hud.scS.textContent = 'الوكلاء يتجهون إلى الملعب (' + mv.ready + '/10)'; return; }
      function team(t) { var d = doc.createElement('span'); d.className = 'tm'; d.textContent = t.name; d.style.setProperty('--c', t.color); return d; }
      hud.scT.textContent = '⚽ المباراة #' + mv.no + (mv.finished ? ' — انتهت' : '');
      var line = doc.createElement('span'); line.className = 'ln';
      line.appendChild(team(mv.teams[0])); var sc = doc.createElement('b'); sc.textContent = mv.teams[0].score + ' : ' + mv.teams[1].score; line.appendChild(sc); line.appendChild(team(mv.teams[1])); hud.scS.appendChild(line);
      var tm = doc.createElement('div'); tm.className = 'clk'; tm.textContent = mv.clock; hud.scS.appendChild(tm);
      mv.teams.forEach(function (t) { var p = doc.createElement('div'); p.className = 'pl'; p.style.setProperty('--c', t.color); p.textContent = t.players.map(function (x) { return x.num + '.' + x.name + (x.goals ? '⚽' + x.goals : ''); }).join('  '); hud.scP.appendChild(p); });
      if (mv.finished) hud.scG.textContent = mv.winner ? '🏆 الفائز: ' + mv.winner : '🤝 تعادل';
      else if (mv.flash) hud.scG.textContent = '⚽ هدف! ' + mv.flash.scorer;
      else if (mv.goals.length) hud.scG.textContent = 'الأهداف: ' + mv.goals.map(function (g) { return g.scorer + ' ' + g.minute + "'" ; }).join(' · ');
    }
    function updateHud() {
      if (!world) return;
      var h = world.hour(), hh = Math.floor(h), mm = Math.floor((h - hh) * 60);
      hud.clock.textContent = '🕒 ' + two(hh) + ':' + two(mm) + ' · اليوم ' + (world.dayNumber() + 1);
      if (selected && world.byId[selected]) {
        var r = world.byId[selected], rec = r.rec;
        hud.cardName.textContent = rec.identity.nameAr + (rec.identity.name === 'Nemo' ? ' · روبوتك' : '');
        hud.cardName.style.setProperty('--c', rec.identity.color);
        var a = r.summoned ? ACT_AR.chat_with_user : r.inter ? ACT_AR.talking : (r.curAct && DO_AR[r.curAct]) || ACT_AR[r.act] || '';
        hud.cardAct.textContent = a;
        var mood = rec.state.mood > 0.66 ? '🙂' : rec.state.mood > 0.33 ? '😐' : '😕';
        hud.cardSub.textContent = mood + ' المستوى ' + rec.growth.level + ' · ' + rec.personality.summary;
      }
    }

    /* --------------------------------------------------------------- loop */
    function resize() {
      var cw = canvas.clientWidth || 320, ch = canvas.clientHeight || 240;
      dpr = Math.min(win.devicePixelRatio || 1, 1.5);
      W = Math.max(2, Math.round(cw * dpr)); Hh = Math.max(2, Math.round(ch * dpr));
      if (canvas.width !== W || canvas.height !== Hh) { canvas.width = W; canvas.height = Hh; }
      gl.viewport(0, 0, W, Hh);
    }

    function lighting() {
      var h = world ? world.hour() : 12;
      var s = Math.max(0, Math.sin((h - 6) / 12 * Math.PI));
      var amb = [0.30 + 0.34 * s, 0.33 + 0.31 * s, 0.46 + 0.14 * s];
      var lc = [0.16 + 0.44 * s, 0.17 + 0.42 * s, 0.26 + 0.28 * s];
      gl.uniform3f(uAmb, amb[0], amb[1], amb[2]); gl.uniform3f(uLC, lc[0], lc[1], lc[2]);
      gl.uniform3f(uLD, 0.42, 0.86, 0.3);
      gl.clearColor(0.10 + 0.65 * s, 0.14 + 0.72 * s, 0.26 + 0.64 * s, 1);
    }

    function drawRobot(r, sel) {
      var rec = r.rec, col = hexStr(r.matchColor || rec.identity.color), t = r.anim, look = (rec.profile && rec.profile.look) || null;
      var dark = [0.16, 0.18, 0.22], light = [0.95, 0.96, 0.98], eye = [0.45, 1, 0.95];
      var sc = rec.id === 'nemo' ? 1.18 : (look && look.height ? look.height : 1);
      var base = mul(translate(r.x, Math.max(0, r.poseY) * 0, r.z), mul(rotY(r.heading), scale(sc, sc, sc)));
      var pose = r.pose, swing = 0, arm = 0, yoff = 0;
      if (pose === 'walk') { swing = Math.sin(t * 9) * 0.7; arm = -swing * 0.7; yoff = Math.abs(Math.sin(t * 9)) * 0.05; }
      else if (pose === 'run') { swing = Math.sin(t * 12) * 0.95; arm = -swing; yoff = Math.abs(Math.sin(t * 12)) * 0.08; }
      var kick = r.kick > 0 ? Math.sin(Math.min(1, r.kick / 0.35) * Math.PI) * 1.0 : 0;
      var legAng = swing, legAng2 = -swing;
      var armL = arm, armR = -arm;
      if (pose === 'talk') { armR = -0.6 + Math.sin(t * 4) * 0.5; armL = Math.sin(t * 3.1) * 0.15; }
      if (pose === 'cook') { armL = -0.9 + Math.sin(t * 7) * 0.35; armR = -0.9 + Math.cos(t * 6) * 0.35; }
      if (pose === 'shop') { armR = -0.7 + Math.sin(t * 2.4) * 0.3; }
      if (r.kick > 0) legAng = -kick;
      if (pose === 'sit') { legAng = -1.45; legAng2 = -1.45; armL = -0.5; armR = -0.5; yoff = r.poseY; }
      var lying = pose === 'lie';
      var m = base;
      if (lying) {
        m = mul(base, mul(translate(0, 0.55, 0), mul(rotX(-Math.PI / 2), translate(0, -0.6, 0))));
        legAng = legAng2 = armL = armR = 0;
      } else m = mul(base, translate(0, yoff, 0));
      // أرجل
      limb(m, -0.14, 0.5, 0, legAng, 0.5, 0.17, dark); limb(m, 0.14, 0.5, 0, legAng2, 0.5, 0.17, dark);
      // جذع + صدر مضيء
      part(m, 0, 0.78, 0, 0.56, 0.5, 0.34, col);
      part(m, 0, 0.8, 0.18, 0.22, 0.16, 0.03, light);
      // أذرع
      limb(m, -0.36, 0.98, 0, armL, 0.46, 0.14, col); limb(m, 0.36, 0.98, 0, armR, 0.46, 0.14, col);
      // رأس + واجهة + عينان + هوائي
      part(m, 0, 1.24, 0, 0.52, 0.38, 0.44, light);
      part(m, 0, 1.25, 0.225, 0.4, 0.22, 0.03, dark);
      part(m, -0.09, 1.26, 0.245, 0.08, 0.08, 0.02, eye); part(m, 0.09, 1.26, 0.245, 0.08, 0.08, 0.02, eye);
      part(m, 0, 1.5, 0, 0.04, 0.14, 0.04, dark);
      part(m, 0, 1.6, 0, 0.1, 0.1, 0.1, hexStr(rec.identity.color));
      if (look) drawLook(m, look, r);
    }

    // تفاصيل مميِّزة لكل وكيل (إضافات فقط؛ مجسم الروبوت الأصلي كما هو)
    function drawLook(m, look, r) {
      var hc = hexStr(look.hairColor || '#333333'), RED = [0.85, 0.22, 0.18], BLK = [0.08, 0.08, 0.1];
      switch (look.hair) {
        case 'short': part(m, 0, 1.45, 0, 0.54, 0.07, 0.46, hc); break;
        case 'long': part(m, 0, 1.45, 0, 0.54, 0.07, 0.46, hc); part(m, 0, 1.2, -0.23, 0.54, 0.4, 0.06, hc); part(m, -0.28, 1.22, 0, 0.05, 0.34, 0.44, hc); part(m, 0.28, 1.22, 0, 0.05, 0.34, 0.44, hc); break;
        case 'bun': part(m, 0, 1.45, 0, 0.54, 0.07, 0.46, hc); part(m, 0, 1.56, -0.08, 0.18, 0.16, 0.18, hc); break;
        case 'tuft': part(m, 0, 1.47, 0.02, 0.16, 0.12, 0.16, hc); break;
        case 'ponytail': part(m, 0, 1.45, 0, 0.54, 0.07, 0.46, hc); part(m, 0, 1.15, -0.3, 0.12, 0.42, 0.1, hc); break;
        case 'bob': part(m, 0, 1.45, 0, 0.56, 0.09, 0.48, hc); part(m, -0.29, 1.28, 0, 0.06, 0.3, 0.44, hc); part(m, 0.29, 1.28, 0, 0.06, 0.3, 0.44, hc); break;
        case 'messy': part(m, 0, 1.45, 0, 0.54, 0.07, 0.46, hc); part(m, -0.18, 1.52, 0, 0.12, 0.1, 0.12, hc); part(m, 0.02, 1.55, 0.04, 0.12, 0.13, 0.12, hc); part(m, 0.2, 1.5, -0.04, 0.12, 0.09, 0.12, hc); break;
      }
      switch (look.acc) {
        case 'glasses': part(m, -0.1, 1.27, 0.236, 0.15, 0.13, 0.012, BLK); part(m, 0.1, 1.27, 0.236, 0.15, 0.13, 0.012, BLK); part(m, -0.09, 1.26, 0.25, 0.08, 0.08, 0.02, [0.45, 1, 0.95]); part(m, 0.09, 1.26, 0.25, 0.08, 0.08, 0.02, [0.45, 1, 0.95]); break;
        case 'cap': part(m, 0, 1.48, 0, 0.56, 0.09, 0.48, RED); part(m, 0, 1.45, 0.3, 0.4, 0.03, 0.16, [0.6, 0.14, 0.12]); break;
        case 'headband': part(m, 0, 1.39, 0, 0.55, 0.06, 0.46, RED); break;
        case 'beret': part(m, 0.05, 1.48, 0, 0.5, 0.07, 0.46, [0.48, 0.18, 0.3]); break;
        case 'chef': part(m, 0, 1.46, 0, 0.5, 0.06, 0.44, [1, 1, 1]); part(m, 0, 1.62, 0, 0.42, 0.28, 0.38, [1, 1, 1]); break;
        case 'helmet': part(m, 0, 1.5, 0, 0.58, 0.14, 0.5, [0.95, 0.76, 0.19]); break;
        case 'goggles': part(m, 0, 1.4, 0.19, 0.5, 0.07, 0.1, [0.18, 0.44, 0.56]); break;
        case 'mic': part(m, 0.4, 0.8, 0.22, 0.05, 0.2, 0.05, BLK); part(m, 0.4, 0.93, 0.22, 0.1, 0.1, 0.1, [0.5, 0.5, 0.55]); break;
        case 'headset': part(m, -0.28, 1.25, 0, 0.06, 0.18, 0.12, BLK); part(m, 0.28, 1.25, 0, 0.06, 0.18, 0.12, BLK); part(m, 0, 1.46, 0, 0.5, 0.04, 0.06, BLK); break;
      }
      if (r.mt && r.mt.num && r.mt.phase !== 'gather') part(m, 0, 0.8, -0.18, 0.22, 0.22, 0.03, [1, 1, 1]); // لوحة رقم اللاعب على الظهر
    }

    function drawShadowsAndRings() {
      gl.enable(gl.BLEND); gl.depthMask(false);
      bindUnit(cubeBuf);
      world.robots.forEach(function (r) {
        if (r.indoors && r.pose === 'lie') return;
        var m = mul(translate(r.x, 0.12, r.z), scale(0.8, 0.01, 0.8));
        gl.uniformMatrix4fv(uM, false, m); gl.vertexAttrib3f(aCol, 0, 0, 0); gl.uniform1f(uAlpha, 0.28);
        gl.drawArrays(gl.TRIANGLES, 0, 36);
        if (r.id === selected || r.id === 'nemo') {
          var c = hexStr(r.rec.identity.color), pulse = 1 + Math.sin(world.time * 3) * 0.06;
          var rs = r.id === selected ? 1.5 : 1.15;
          m = mul(translate(r.x, 0.13, r.z), scale(rs * pulse, 0.012, rs * pulse));
          gl.uniformMatrix4fv(uM, false, m); gl.vertexAttrib3f(aCol, c[0], c[1], c[2]); gl.uniform1f(uAlpha, r.id === selected ? 0.55 : 0.32);
          gl.drawArrays(gl.TRIANGLES, 0, 36);
        }
      });
      gl.depthMask(true); gl.disable(gl.BLEND); gl.uniform1f(uAlpha, 1);
    }

    function drawDynamic() {
      bindUnit(cubeBuf);
      world.robots.forEach(function (r) { drawRobot(r, r.id === selected); });
      // الكرة
      bindUnit(sphereBuf);
      var b = world.ball;
      var m = mul(translate(b.x, b.y, b.z), scale(0.45, 0.45, 0.45));
      gl.uniformMatrix4fv(uM, false, m); gl.vertexAttrib3f(aCol, 0.98, 0.98, 0.98);
      gl.drawArrays(gl.TRIANGLES, 0, sphereCount);
    }

    function place(el, p, dx, dy) {
      if (!p || p.x < -80 || p.x > W / dpr + 80 || p.y < -60 || p.y > Hh / dpr + 60) { el.style.display = 'none'; return false; }
      el.style.display = 'block';
      el.style.transform = 'translate3d(' + Math.round(p.x + (dx || 0)) + 'px,' + Math.round(p.y + (dy || 0)) + 'px,0) translate(-50%,-100%)';
      return true;
    }

    function updateOverlay() {
      var cw = W / dpr, ch = Hh / dpr;
      var near = cam.dist < 46;
      L.houses.forEach(function (h) {
        var e = els.houses[h.id];
        var p = project(vp, h.labelPos.x, h.labelPos.y, h.labelPos.z, cw, ch);
        if (e) { if (place(e, p)) e.style.opacity = cam.dist > 30 ? 0.95 : 0.6; }
      });
      Object.keys(L.places).forEach(function (id) {
        var pl = L.places[id], e = els.places[id];
        var p = project(vp, pl.labelPos.x, pl.labelPos.y, pl.labelPos.z, cw, ch);
        place(e, p);
      });
      (L.shopLabels || []).forEach(function (sl) {
        var e = els.shops && els.shops[sl.id]; if (!e) return;
        if (cam.dist > 34) { e.style.display = 'none'; return; }
        place(e, project(vp, sl.x, sl.y, sl.z, cw, ch));
      });
      world.robots.forEach(function (r) {
        var head = project(vp, r.x, 2.0 * (r.id === 'nemo' ? 1.18 : 1) + (r.pose === 'lie' ? -0.4 : 0), r.z, cw, ch);
        var n = els.names[r.id];
        var showName = r.id === 'nemo' || r.id === selected || near;
        if (n) { if (showName) place(n, head, 0, -2); else n.style.display = 'none'; }
        // فقاعة الكلام
        var bub = r.bubble, be = els.bubbles[r.id];
        if (bub) {
          if (!be) { be = els.bubbles[r.id] = mk('div', 'bubble'); be._seq = -1; }
          if (be._seq !== bub.seq) {
            be._seq = bub.seq; be.className = 'bubble ' + bub.kind;
            be.textContent = ''; var tx = doc.createElement('span'); tx.textContent = bub.text; be.appendChild(tx);
            if (bub.kind !== 'thinking') { var tg = doc.createElement('i'); tg.textContent = bub.kind === 'ai' ? '✦' : '⚙'; be.appendChild(tg); }
          }
          var fade = bub.kind === 'thinking' ? 1 : Math.min(1, bub.ttl / 0.6);
          if (place(be, head, 0, -(n && n.style.display !== 'none' ? 24 : 6))) be.style.opacity = String(fade);
        } else if (be) { be.style.display = 'none'; be._seq = -1; }
        // شارة النشاط
        var ic = r.summoned || r.inter || bub ? '' : (L.ACT_ICON[r.curAct] || '');
        var bd = els.badges[r.id];
        if (ic && near) {
          if (!bd) bd = els.badges[r.id] = mk('div', 'badge');
          if (bd._ic !== ic) { bd.textContent = ic; bd._ic = ic; }
          place(bd, head, 0, -(n && n.style.display !== 'none' ? 24 : 4));
        } else if (bd) bd.style.display = 'none';
      });
    }

    function makeFrame(gen) {
      var f = function (now) {
        if (!running || gen !== loopGen) return; // حلقة قديمة أو متوقفة
        win.requestAnimationFrame(f);
        frame(now);
      };
      return f;
    }

    function startLoop() {
      loopGen++; loopStarts++; running = true;
      lastT = wallNow(); lastFrameWall = lastT;
      win.requestAnimationFrame(makeFrame(loopGen));
    }

    function frame(now) {
      lastFrameWall = wallNow(); framesRun++;
      var dt = (now - lastT) / 1000;
      if (dt < 1 / 32) return; // سقف ~30 إطاراً/ث لتوفير البطارية
      lastT = now; if (dt > 0.25) dt = 0.25;
      if (world) {
        world.update(dt);
        updateCameraGoals(); cam.smooth(dt);
        resize();
        lighting();
        gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
        vp = cam.matrix(W / Hh);
        gl.uniformMatrix4fv(uVP, false, vp);
        drawStatic();
        drawShadowsAndRings();
        drawDynamic();
        updateOverlay();
        scAcc += dt; if (scAcc > 0.2) { scAcc = 0; updateScore(); }
        mindT += dt; if (mindT > 1.5) { mindT = 0; flushMind(); }
        accum += dt;
        if (accum > 0.5) { accum = 0; updateHud(); }
        lastSave += dt;
        if (lastSave > 20) { lastSave = 0; save(false); }
      }
    }

    function save(all) {
      if (!world) return;
      var recs = world.collect(!!all);
      if (!Object.keys(recs).length && !all && !world.societyDirty) return;
      var soc = world.collectSociety(!!all);
      bridge('save:' + JSON.stringify({ clockMinutes: Math.round(world.clock.minutes * 10) / 10, robots: recs, society: soc }));
    }

    function setActive(v) {
      active = !!v;
      if (active) { if (!running) startLoop(); }
      else { running = false; loopGen++; flushMind(); save(true); }
    }

    // حارس الاستئناف: يُستدعى من الصفحة/Flutter. إن كان المطلوب «نشطاً» ولا حلقة حيّة (أو توقفت الإطارات
    // أكثر من staleMs رغم أن الصفحة ظاهرة) تُعاد الحلقة بجيل جديد دون إنشاء عالم جديد ولا فقد حالة.
    function ensureRunning(staleMs) {
      active = true;
      if (!running) { startLoop(); return 'started'; }
      var lim = staleMs > 0 ? staleMs : 2500;
      if (wallNow() - lastFrameWall > lim) { startLoop(); return 'restarted'; }
      return 'ok';
    }

    /* ---------------------------------------------------------- picking */
    function pick(px, py) {
      if (!world) return;
      var cw = W / dpr, ch = Hh / dpr, best = null, bd = 40;
      world.robots.forEach(function (r) {
        var p = project(vp, r.x, 1.0, r.z, cw, ch);
        if (!p) return;
        var d = Math.hypot(p.x - px, p.y - py);
        if (d < bd) { bd = d; best = r.id; }
      });
      if (!best) {
        var g = cam.groundHit(px, py, cw, ch);
        if (g) world.robots.forEach(function (r) { var h = L.houses[r.houseIdx]; if (E.pointInRect(g.x, g.z, h.rect, 0.5)) best = r.id; });
      }
      selected = best;
      if (best && cam.mode === 'follow' && cam.followId !== best) cam.followId = best;
      refreshHud(); updateHud();
    }

    /* ------------------------------------------------------------ input */
    var ptrs = {}, tap = null, lastPinch = 0, lastMid = null;
    function pts() { return Object.keys(ptrs).map(function (k) { return ptrs[k]; }); }
    canvas.addEventListener('pointerdown', function (e) {
      ptrs[e.pointerId] = { x: e.clientX, y: e.clientY };
      if (canvas.setPointerCapture) { try { canvas.setPointerCapture(e.pointerId); } catch (_) {} }
      var p = pts();
      tap = p.length === 1 ? { x: e.clientX, y: e.clientY, t: Date.now(), moved: 0 } : null;
      lastPinch = 0; lastMid = null;
    });
    canvas.addEventListener('pointermove', function (e) {
      var o = ptrs[e.pointerId]; if (!o) return;
      var dx = e.clientX - o.x, dy = e.clientY - o.y;
      o.x = e.clientX; o.y = e.clientY;
      var p = pts();
      if (p.length === 1) {
        if (tap) tap.moved += Math.abs(dx) + Math.abs(dy);
        cam.gyaw -= dx * 0.008; cam.yaw = cam.gyaw;
        cam.gpitch = Math.max(0.35, Math.min(1.45, cam.gpitch + dy * 0.006));
        cam.pitch = cam.gpitch; cam.userPitch = cam.gpitch;
      } else if (p.length >= 2) {
        var d = Math.hypot(p[0].x - p[1].x, p[0].y - p[1].y), mx = (p[0].x + p[1].x) / 2, my = (p[0].y + p[1].y) / 2;
        if (lastPinch) { zoomBy(lastPinch / d); }
        if (lastMid && cam.mode !== 'follow') pan(mx - lastMid.x, my - lastMid.y);
        lastPinch = d; lastMid = { x: mx, y: my }; tap = null;
      }
    });
    function endPtr(e) {
      var wasOne = Object.keys(ptrs).length === 1;
      delete ptrs[e.pointerId];
      if (wasOne && tap && tap.moved < 8 && Date.now() - tap.t < 400) {
        var r = canvas.getBoundingClientRect ? canvas.getBoundingClientRect() : { left: 0, top: 0 };
        pick(e.clientX - r.left, e.clientY - r.top);
      }
      tap = null; lastPinch = 0; lastMid = null;
    }
    canvas.addEventListener('pointerup', endPtr);
    canvas.addEventListener('pointercancel', endPtr);
    canvas.addEventListener('wheel', function (e) { zoomBy(e.deltaY > 0 ? 1.12 : 0.89); if (e.preventDefault) e.preventDefault(); });

    function zoomBy(f) {
      var lo = 7, hi = 120;
      cam.gdist = Math.max(lo, Math.min(hi, cam.gdist * f));
      cam.userDist = cam.gdist;
      if (cam.mode === 'overview') cam.mode = 'free';
      refreshHud();
    }
    function pan(dx, dy) {
      var s = cam.dist * 0.0016;
      var sx = Math.cos(cam.yaw), sz = -Math.sin(cam.yaw), fx = -Math.sin(cam.yaw), fz = -Math.cos(cam.yaw);
      cam.gx = Math.max(-50, Math.min(50, cam.gx - dx * s * sx + dy * s * fx));
      cam.gz = Math.max(-20, Math.min(46, cam.gz - dx * s * sz + dy * s * fz));
      cam.tx = cam.gx; cam.tz = cam.gz;
      if (cam.mode === 'overview' || cam.mode === 'house') cam.mode = 'free';
      refreshHud();
    }

    function bind(el, fn) { if (el) el.addEventListener('click', fn); }
    bind(hud.bOver, function () { selected = null; goOverview(false); });
    bind(hud.bNemo, function () { follow('nemo'); });
    bind(hud.bHouse, function () { if (world && world.byId.nemo) { selected = 'nemo'; houseView(world.byId.nemo.houseIdx); } });
    bind(hud.bIn, function () { zoomBy(0.75); });
    bind(hud.bOut, function () { zoomBy(1.33); });
    bind(hud.cFollow, function () { if (selected) follow(selected); });
    bind(hud.cHouse, function () { if (selected && world.byId[selected]) houseView(world.byId[selected].houseIdx); });
    bind(hud.cClose, function () { selected = null; refreshHud(); });
    bind(hud.bExp, function () { api.setExpanded(true); bridge('ui:expand'); });
    bind(hud.bCol, function () { api.setExpanded(false); bridge('ui:collapse'); });
    bind(hud.bAg, function () { if (api.onOpenAgents) api.onOpenAgents(); });

    /* ------------------------------------------------------------ public */
    var api = {
      load: function (json) { try { load(typeof json === 'string' ? JSON.parse(json) : json); } catch (e) { bridge('error:load:' + (e && e.message)); } },
      setActive: setActive,
      ensureRunning: ensureRunning,
      loopInfo: function () { return { gen: loopGen, running: running, active: active, frames: framesRun, starts: loopStarts }; },
      flush: function () { flushMind(); save(true); },
      universityNeeds: function () {
        if (!world) return '[]';
        var U = E.society.Uni, CC = E.society.Curriculum, needs = {};
        world.robots.forEach(function (r) { var u = U.ensure(r.rec); if (u.graduated) return; U.subjectsOf(r.rec, world.society, u.year, u.semester).forEach(function (s) { if (s.waiting && !needs[s.id]) needs[s.id] = { id: s.id, name: s.name, major: CC.MAJORS[u.major].name, year: u.year }; }); });
        return JSON.stringify(Object.keys(needs).map(function (k) { return needs[k]; }));
      },
      nemoCall: function () { if (!world) return; var e = cam.eye(); world.userCall('nemo', e[0], e[2]); },
      nemoReply: function (t) { if (world) world.nemoReply('nemo', t); },
      nemoRelease: function () { if (world) world.userRelease('nemo'); },
      follow: follow, overview: function () { goOverview(false); }, houseView: houseView,
      setExpanded: function (v) { expanded = !!v; if (hud.bExp) hud.bExp.style.display = expanded ? 'none' : ''; if (hud.bCol) hud.bCol.style.display = expanded ? '' : 'none'; },
      importLessons: function (json) { if (!world) return 0; var n = E.society.Uni.importLessons(world.society, typeof json === 'string' ? JSON.parse(json) : json); world.societyDirty = true; return n; },
      startMatch: function () { return world ? world.startMatch({ trigger: 'manual' }) : null; },
      labResult: function (json) { try { var r = typeof json === 'string' ? JSON.parse(json) : json; if (world) { var out = E.lab.applyResult(world, r); world.societyDirty = true; return JSON.stringify(out); } } catch (e) { bridge('error:lab:' + (e && e.message)); } return '{}'; },
      dialogueResult: function (json) { try { var r = typeof json === 'string' ? JSON.parse(json) : json; if (world && world.dialogueResult) world.dialogueResult(r); } catch (e) { bridge('error:dlg:' + (e && e.message)); } },
      openFile: function (rel) { bridge('libopen:' + rel); },
      // الخادم الدائم: Flutter يجلب JSON الخادم ويمرّره هنا؛ الدمج والتحقق في E.lab (قابل للاختبار بلا WebView)
      serverSync: function (json) { try { var p = typeof json === 'string' ? JSON.parse(json) : json; if (world) return JSON.stringify(E.lab.applyServerSync(world, p)); } catch (e) { bridge('error:srv:' + (e && e.message)); } return '{}'; },
      simSync: function (json) { try { var p = typeof json === 'string' ? JSON.parse(json) : json; if (world) return JSON.stringify(world.applyServerSim(p)); } catch (e) { bridge('error:simsync:' + (e && e.message)); } return '{}'; },
      cultureResult: function (json) { try { var r = typeof json === 'string' ? JSON.parse(json) : json; if (world && Cul) return JSON.stringify(Cul.apply(world, r)); } catch (e) { bridge('error:culture:' + (e && e.message)); } return '{}'; },
      serverUploadResult: function (json) { try { var r = typeof json === 'string' ? JSON.parse(json) : json; if (world) return E.lab.applyUploadResult(world, r); } catch (e) { bridge('error:srvup:' + (e && e.message)); } return false; },
      serverFileResult: function (json) { try { var r = typeof json === 'string' ? JSON.parse(json) : json; if (world) return JSON.stringify(E.lab.applyFileResult(world, r)); } catch (e) { bridge('error:srvfile:' + (e && e.message)); } return '{}'; },
      labView: function () { return world ? E.lab.view(world) : null; },
      flushMind: flushMind,
      _state: function () { return { world: world, cam: cam, selected: selected }; },
      _pick: pick
    };
    setupLabels(); setupShopLabels();
    resize();
    canvas.addEventListener('webglcontextlost', function (e) { if (e.preventDefault) e.preventDefault(); running = false; loopGen++; bridge('error:contextlost'); });
    return api;
  }

  return {
    create: create, ACT_AR: ACT_AR, DO_AR: DO_AR,
    math: { mul: mul, perspective: perspective, lookAt: lookAt, project: project, translate: translate, scale: scale, rotY: rotY, rotX: rotX, ident: ident },
    Camera: Camera, buildStatic: buildStatic, buildCube: buildCube, buildSphere: buildSphere
  };
});
