/* eslint-disable */
/**
 * world_culture_client.js — حالة «دار الثقافة» في الهاتف. لا بحث هنا ولا اختلاق: كل ما يظهر جاء من الخادم عبر Flutter
 * (/world/culture/*). الخادم هو من يجلب المصادر (قائمة سماح + حماية SSRF)؛ هذه الوحدة تحفظ آخر ردّ وتعرض الأخطاء بصدق.
 * apply(world, result): result = {type:'status'|'sources'|'search'|'project', agentId?, ok, error?, data?}.
 */
(function (root, factory) {
  var api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  var E = root.WorldEngineNS = root.WorldEngineNS || {};
  root.WorldCulture = api;
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';
  function st(world) {
    return world.culture = world.culture || { agents: {}, providers: null, auto: null, busy: {}, error: null, lastProject: null, updatedAt: null };
  }
  function errOf(r) { return r && r.error ? { code: String(r.error.code || 'error').slice(0, 40), message: String(r.error.message || '').slice(0, 200) } : { code: 'bad_payload', message: '' }; }
  function apply(world, r) {
    var C = st(world);
    if (!r || typeof r !== 'object' || typeof r.type !== 'string') { C.error = { code: 'bad_payload', message: '' }; return { ok: false }; }
    var id = typeof r.agentId === 'string' ? r.agentId : null;
    if (id) C.busy[id] = false;
    if (r.ok !== true) { C.error = Object.assign(errOf(r), { agentId: id, type: r.type }); return { ok: false, error: C.error }; }
    C.error = null; var d = r.data || {};
    if (r.type === 'status') {
      C.providers = d.providers || C.providers; C.auto = d.auto === true;
      (Array.isArray(d.agents) ? d.agents : []).forEach(function (a) { if (a && a.agentId) { var x = C.agents[a.agentId] = C.agents[a.agentId] || { sources: [], learnings: [] }; x.status = a; } });
    } else if (r.type === 'sources' && id) {
      var x = C.agents[id] = C.agents[id] || { sources: [], learnings: [] };
      x.sources = Array.isArray(d.sources) ? d.sources.slice(0, 60) : []; x.learnings = Array.isArray(d.learnings) ? d.learnings.slice(0, 60) : [];
    } else if (r.type === 'search' && id) {
      var y = C.agents[id] = C.agents[id] || { sources: [], learnings: [] };
      (d.sources || []).forEach(function (s) { y.sources.unshift(s); }); (d.learnings || []).forEach(function (l) { y.learnings.unshift(l); });
      y.lastRun = { provider: d.provider, query: d.query, found: d.found, saved: (d.sources || []).length };
    } else if (r.type === 'project') { C.lastProject = { agentId: id, jobId: d.jobId || null }; }
    C.updatedAt = world.clock ? world.clock.minutes : null;
    return { ok: true };
  }
  function view(world) { var C = st(world); return C; }
  return { apply: apply, view: view };
});
