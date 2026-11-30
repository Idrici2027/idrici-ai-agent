"""تاريخ تطور المهارات ومقارنة إصداراتها بنتائج التنفيذ المسجّلة (B95).

قراءة فقط، فوق البنية الحالية ودون جدول جديد ولا نظام موازٍ: السجل التاريخي
**يُشتق** عند الطلب من جداول موجودة أصلاً، فلا يتكرر تخزين شيء ولا يختلف
عنها أبداً:

* `skill_versions` (B83): الإصدارات المفعّلة ونصوصها وأسباب إنشائها.
* `skill_proposals` (B93): المقترحات (المعلّقة والمرفوضة والمُهمَلة والمقبولة).
* `skill_activations` (B94): التفعيلات والرجوعات: الموافقة والتواريخ والمصدر.
* `skill_run_log` (B83): نتائج التشغيل الفعلية لكل إصدار.
* `execution_failures` (B87) و`experiences` و`recommendation_outcomes` (B92):
  الإخفاقات والتجارب والتوصيات وأثرها.

لا يكتب هذا الملف في أي جدول، ولا يغيّر التفعيل ولا الموافقة ولا الرجوع.

قاعدة الأدلة: لا تُنشأ أي أرقام. كل رقم أداء مأخوذ من `skill_run_log` كما
سُجّل، والتشغيل الذي أوقفه المستخدم لا يُحسب. ولا يُعدّ إصدار «الأفضل» إلا
بدليل كافٍ: ثلاثة تشغيلات محسوبة فأكثر لكل من الإصدارين المقارَنين، وفرق في
نسبة النجاح لا يقل عن `CLEAR_MARGIN`. دون ذلك يكون الحكم `insufficient_evidence`
أو `no_clear_best` ولا يُسمّى أي إصدار أفضل. تطابق نص إصدارين (مثل الرجوع)
يُذكر في `same_text_as` ولا تُدمج نتائجهما.
"""
from __future__ import annotations

import hashlib
import json
import re

from app.agent.skill_quality import SkillQuality, reliability_level

MIN_COUNTED = 3          # أقل تشغيلات محسوبة لاعتبار إصدار مُقارَناً
CLEAR_MARGIN = 0.15      # أقل فرق في نسبة النجاح ليُعدّ واضحاً
MAX_VERSIONS = 50        # أقصى إصدارات في الرد (الأحدث)
MAX_PROPOSALS = 20
MAX_EVENTS = 100
MAX_REFS = 10
MAX_HOTSPOTS = 3
MAX_SUMMARY_TEXT = 600

_ROLLBACK_RE = re.compile(r"^Rollback to version (\d+)")


def _sha(text: str) -> str:
    return hashlib.sha256((text or "").encode("utf-8")).hexdigest()


def _json(text, default):
    try:
        value = json.loads(text)
    except (TypeError, ValueError):
        return default
    return value if isinstance(value, type(default)) else default


def _stats(rows: list[dict]) -> dict:
    """إحصاءات تشغيلات إصدار واحد (الأقدم أولاً) كما سُجّلت، بلا افتراض."""
    counted = [r for r in rows if r["status"] != "stopped"]
    done = sum(1 for r in counted if r["status"] == "done")
    total_steps = sum(r["total_steps"] for r in counted)
    ok_steps = sum(r["ok_steps"] for r in counted)
    return {
        "runs": len(rows), "counted_runs": len(counted), "done": done,
        "failed": len(counted) - done,
        "stopped_by_user": len(rows) - len(counted),
        "success_rate": round(done / len(counted), 3) if counted else None,
        "step_success_rate": (round(ok_steps / total_steps, 3)
                              if total_steps else None),
        "reliability": reliability_level([r["status"] for r in counted]),
        "first_run": rows[0]["created"] if rows else None,
        "last_run": rows[-1]["created"] if rows else None}


class SkillHistory:
    def __init__(self, store) -> None:
        self.store = store
        self.quality = SkillQuality(store)

    # ------------------------------------------------------------ تجميع
    def _collect(self, owner_id: str, skill_id: int) -> dict | None:
        """يقرأ كل ما يخص المهارة من الجداول القائمة. None إن لم توجد."""
        owner_id = self.store._validate_owner_id(owner_id)
        skill = self.store.get_skill(owner_id, skill_id)
        if skill is None:
            return None
        sid = int(skill_id)
        conn = self.store._conn()
        try:
            def rows(sql, *args):
                return [dict(r) for r in conn.execute(sql, args).fetchall()]

            versions = rows(
                "SELECT version, name, description, content, reason, summary,"
                " created FROM skill_versions WHERE owner_id = ? AND "
                "skill_id = ? ORDER BY version", owner_id, sid)
            if not versions:        # حُفظت قبل B83 ولم تتغيّر
                versions = [{"version": 1, "name": skill["name"],
                             "description": skill["description"],
                             "content": skill["content"],
                             "reason": "Initial version", "summary": "",
                             "created": skill["created"]}]
            data = {
                "skill": skill, "versions": versions,
                "proposals": rows(
                    "SELECT * FROM skill_proposals WHERE owner_id = ? AND "
                    "skill_id = ? ORDER BY id", owner_id, sid),
                "activations": rows(
                    "SELECT * FROM skill_activations WHERE owner_id = ? AND "
                    "skill_id = ? ORDER BY id", owner_id, sid),
                "runs": rows(
                    "SELECT skill_version, run_id, status, ok_steps, "
                    "total_steps, failures, created FROM skill_run_log "
                    "WHERE owner_id = ? AND skill_id = ? ORDER BY id",
                    owner_id, sid),
                "failures": rows(
                    "SELECT id, skill_version, step, tool, kind, cause, "
                    "experience_id, source_id, created FROM "
                    "execution_failures WHERE owner_id = ? AND skill_id = ?"
                    " ORDER BY id", owner_id, sid),
                "outcomes": rows(
                    "SELECT rec_key, verdict, source_id FROM "
                    "recommendation_outcomes WHERE owner_id = ? AND "
                    "skill_id = ? AND source = 'skill_run'", owner_id, sid),
            }
            data["lookup"] = self._lookup(conn, owner_id, data)
        finally:
            conn.close()
        return data

    @staticmethod
    def _lookup(conn, owner_id: str, data: dict) -> dict:
        """تفاصيل الإخفاقات والتجارب التي استند إليها كل مقترح أو رجوع
        (حسب أرقامها المسجّلة فقط، ومقصورة على المالك)."""
        fids, eids = set(), set()
        evidences = [_json(p["evidence"], {}) for p in data["proposals"]]
        evidences += [_json(a["source"], {}).get("evidence") or {}
                      for a in data["activations"]]
        for ev in evidences:
            fids.update(i for i in ev.get("failure_ids", [])
                        if isinstance(i, int))
            eids.update(i for i in ev.get("experience_ids", [])
                        if isinstance(i, int))
        out = {"failures": {}, "experiences": {}}
        if fids:
            marks = ",".join("?" * len(fids))
            for r in conn.execute(
                    "SELECT id, skill_version, step, tool, cause, created "
                    f"FROM execution_failures WHERE owner_id = ? AND id IN "
                    f"({marks})", (owner_id, *sorted(fids))).fetchall():
                out["failures"][r["id"]] = dict(r)
        if eids:
            marks = ",".join("?" * len(eids))
            for r in conn.execute(
                    "SELECT id, title, category, outcome, created FROM "
                    f"experiences WHERE owner_id = ? AND id IN ({marks})",
                    (owner_id, *sorted(eids))).fetchall():
                out["experiences"][r["id"]] = dict(r)
        return out

    # ------------------------------------------------------------ بناء الإصدارات
    def _origin(self, v: dict, act: dict | None, prop: dict | None) -> dict:
        if act is not None:
            if act["kind"] == "accept":
                return {"origin": "proposal", "proposal_id": act["proposal_id"]}
            return {"origin": "rollback",
                    "restored_version": act["restored_version"]}
        if prop is not None:      # قُبل قبل B94 فلا صف تفعيل له
            return {"origin": "proposal", "proposal_id": prop["id"]}
        m = _ROLLBACK_RE.match(v["reason"] or "")
        if m:
            return {"origin": "rollback", "restored_version": int(m.group(1))}
        if v["version"] == 1:
            return {"origin": "initial"}
        return {"origin": "manual"}

    def _led_by(self, data: dict, version: int, act: dict | None,
                prop: dict | None) -> dict:
        """ما أدّى إلى الإصدار كما سُجّل وقت إنشائه: إخفاقات وتجارب وتشغيلات
        وتوصيات (للمقترح)، أو مصدر الرجوع. فارغ إن لم يُسجَّل شيء."""
        src = _json(act["source"], {}) if act else {}
        ev = (_json(prop["evidence"], {}) if prop
              else src.get("evidence") or {})
        runs = {r["run_id"]: r for r in data["runs"]}
        look = data["lookup"]
        failures = [look["failures"][i] for i in ev.get("failure_ids", [])
                    if i in look["failures"]][:MAX_REFS]
        exps = [look["experiences"][i] for i in ev.get("experience_ids", [])
                if i in look["experiences"]][:MAX_REFS]
        run_ids = [i for i in ev.get("run_ids", []) if isinstance(i, str)]
        out = {
            "basis": ("proposal" if ev else
                      "rollback" if src.get("origin") == "rollback"
                      else "none"),
            "failures": failures, "experiences": exps,
            "runs": [{"run_id": i, "version": runs[i]["skill_version"],
                      "status": runs[i]["status"]}
                     for i in run_ids if i in runs][:MAX_REFS],
            "recommendations": [
                {k: r.get(k) for k in ("key", "level", "successes",
                                       "counted", "sources")}
                for r in ev.get("recommendations", [])
                if isinstance(r, dict)][:MAX_REFS]}
        if src.get("origin") == "rollback":
            out["rollback"] = {k: src.get(k) for k in (
                "restored_version", "trigger", "failed_version", "level",
                "failed_run_ids") if k in src}
        return out

    def _results(self, data: dict, version: int) -> dict:
        rows = [r for r in data["runs"] if r["skill_version"] == version]
        out = _stats(rows)
        spots: dict[tuple, int] = {}
        for r in rows:
            for f in _json(r["failures"], []):
                if isinstance(f, dict):
                    key = (f.get("step"), f.get("tool"), f.get("kind"))
                    spots[key] = spots.get(key, 0) + 1
        out["hotspots"] = [
            {"step": k[0], "tool": k[1], "kind": k[2], "count": n}
            for k, n in sorted(spots.items(),
                               key=lambda kv: (-kv[1], str(kv[0])))
        ][:MAX_HOTSPOTS]
        logged = [f for f in data["failures"]
                  if f["skill_version"] == version]
        causes: dict[str, int] = {}
        for f in logged:
            causes[f["cause"]] = causes.get(f["cause"], 0) + 1
        exp_ids = list(dict.fromkeys(
            f["experience_id"] for f in reversed(logged)
            if f["experience_id"] is not None))[:5]
        out["failures_logged"] = {"count": len(logged), "by_cause": causes,
                                  "experience_ids": exp_ids}
        run_ids = {r["run_id"] for r in rows}
        recs: dict[str, dict] = {}
        for o in data["outcomes"]:
            if o["source_id"] in run_ids:
                d = recs.setdefault(o["rec_key"], {})
                d[o["verdict"]] = d.get(o["verdict"], 0) + 1
        out["recommendations_exercised"] = [
            {"key": k, **v} for k, v in sorted(recs.items())]
        return out

    def _version_records(self, data: dict) -> list[dict]:
        cur = data["skill"]["version"]
        acts = {a["to_version"]: a for a in data["activations"]}
        props = {p["resulting_version"]: p for p in data["proposals"]
                 if p["status"] == "accepted"
                 and p["resulting_version"] is not None}
        first: dict[str, int] = {}
        out = []
        for v in data["versions"]:
            h = _sha(v["content"])
            same = first.get(h)
            first.setdefault(h, v["version"])
            act, prop = acts.get(v["version"]), props.get(v["version"])
            rec = {"version": v["version"], "created": v["created"],
                   "current": v["version"] == cur, "reason": v["reason"],
                   "summary": v["summary"],
                   "same_text_as": same if same != v["version"] else None,
                   **self._origin(v, act, prop)}
            rec["activation"] = ({k: act[k] for k in (
                "id", "kind", "from_version", "restored_version",
                "approval_note", "approved_at", "activated_at", "status")}
                if act else None)
            rec["proposal"] = ({k: prop[k] for k in (
                "id", "status", "created", "decided", "decision_note",
                "summary")} if prop else None)
            rec["led_by"] = self._led_by(data, v["version"], act, prop)
            rec["results"] = self._results(data, v["version"])
            out.append(rec)
        return out

    # ------------------------------------------------------------ 1 + 2 + 3
    def history(self, owner_id: str, skill_id: int,
                limit: int = MAX_VERSIONS) -> dict | None:
        """تاريخ تطور المهارة: إصداراتها (الأقدم أولاً، والأحدث عند التقييد)
        مربوطة بنتائج التنفيذ والتجارب والتوصيات التي أدّت إليها، والمقترحات
        (ومنها غير المفعَّلة)، وخط زمني بالأحداث. قراءة فقط."""
        data = self._collect(owner_id, skill_id)
        if data is None:
            return None
        try:
            limit = max(1, min(int(limit), MAX_VERSIONS))
        except (TypeError, ValueError):
            limit = MAX_VERSIONS
        records = self._version_records(data)
        proposals = [{
            "id": p["id"], "status": p["status"],
            "base_version": p["base_version"], "created": p["created"],
            "decided": p["decided"], "decision_note": p["decision_note"],
            "resulting_version": p["resulting_version"],
            "summary": p["summary"], "reason": p["reason"],
            "evidence_counts": {k: len(v) for k, v in
                                _json(p["evidence"], {}).items()
                                if isinstance(v, list)}}
            for p in reversed(data["proposals"])][:MAX_PROPOSALS]
        return {"skill_id": int(skill_id), "name": data["skill"]["name"],
                "current_version": data["skill"]["version"],
                "total_versions": len(records),
                "versions": records[-limit:], "proposals": proposals,
                "timeline": self._timeline(data, records)}

    @staticmethod
    def _timeline(data: dict, records: list[dict]) -> list[dict]:
        events = []
        for p in data["proposals"]:
            events.append({"at": p["created"], "type": "proposal_created",
                           "proposal_id": p["id"],
                           "base_version": p["base_version"]})
            if p["status"] != "pending" and p["decided"] is not None:
                events.append({"at": p["decided"],
                               "type": f"proposal_{p['status']}",
                               "proposal_id": p["id"]})
        for r in records:
            events.append({"at": r["created"], "type": (
                "version_created" if r["origin"] == "initial"
                else "version_activated"),
                "version": r["version"], "origin": r["origin"]})
        for a in data["activations"]:
            if a["status"] != "active" and a["status_changed"] is not None:
                events.append({"at": a["status_changed"],
                               "type": f"activation_{a['status']}",
                               "activation_id": a["id"],
                               "version": a["to_version"]})
        events.sort(key=lambda e: e["at"])   # الفرز مستقر: ترتيب الإدراج عند التساوي
        return events[-MAX_EVENTS:]

    # ------------------------------------------------------------ 4
    def compare(self, owner_id: str, skill_id: int) -> dict | None:
        """مقارنة أداء الإصدارات من `skill_run_log` وحده. لا يُسمّى إصدار
        أفضل إلا بدليل كافٍ (انظر وثيقة الملف). قراءة فقط."""
        data = self._collect(owner_id, skill_id)
        return None if data is None else self._compare(
            data, self._version_records(data))

    @staticmethod
    def _compare(data: dict, records: list[dict]) -> dict:
        cur = data["skill"]["version"]
        listed = [{"version": r["version"], "current": r["current"],
                   "origin": r["origin"], "same_text_as": r["same_text_as"],
                   **{k: r["results"][k] for k in (
                       "runs", "counted_runs", "done", "failed",
                       "stopped_by_user", "success_rate",
                       "step_success_rate", "reliability", "last_run")}}
                  for r in records
                  if r["results"]["runs"] or r["current"]]
        eligible = [e for e in listed if e["counted_runs"] >= MIN_COUNTED]
        ranked = sorted(eligible, key=lambda e: (
            -e["success_rate"], -e["counted_runs"], -e["version"]))
        best, verdict = None, "insufficient_evidence"
        note = (f"Fewer than two versions have {MIN_COUNTED} counted runs "
                f"or more; no version is called best.")
        if len(ranked) >= 2:
            lead = round(ranked[0]["success_rate"]
                         - ranked[1]["success_rate"], 3)
            if lead >= CLEAR_MARGIN:
                best, verdict = ranked[0]["version"], "clear_best"
                note = (f"Version {best} leads the next best by {lead} in "
                        f"success rate over recorded runs.")
            else:
                verdict = "no_clear_best"
                note = (f"The top two versions differ by {lead}, below the "
                        f"{CLEAR_MARGIN} margin; no version is called best.")
        by_v = {e["version"]: e for e in listed}
        prev = next((v for v in sorted(by_v, reverse=True)
                     if v < cur and by_v[v]["counted_runs"] >= 1), None)
        vs = {"current": cur, "previous": prev, "trend": "no_previous_runs"}
        if prev is not None:
            c, p = by_v.get(cur), by_v[prev]
            cr = c["success_rate"] if c else None
            vs.update(current_rate=cr, previous_rate=p["success_rate"],
                      delta=(round(cr - p["success_rate"], 3)
                             if cr is not None else None))
            comparable = bool(c) and c["counted_runs"] >= MIN_COUNTED \
                and p["counted_runs"] >= MIN_COUNTED
            if not comparable:
                vs["trend"] = "insufficient_evidence"
            elif vs["delta"] >= CLEAR_MARGIN:
                vs["trend"] = "improved"
            elif vs["delta"] <= -CLEAR_MARGIN:
                vs["trend"] = "declined"
            else:
                vs["trend"] = "no_clear_difference"
        return {"skill_id": data["skill"]["id"], "current_version": cur,
                "min_counted_runs": MIN_COUNTED, "clear_margin": CLEAR_MARGIN,
                "versions": listed, "verdict": verdict, "best_version": best,
                "current_vs_previous": vs, "note": note}

    # ------------------------------------------------------------ 5
    def summary(self, owner_id: str, skill_id: int) -> dict | None:
        """ملخص مضغوط لتطور المهارة للعقل (المحدِّد والتخطيط): حقائق مسجّلة
        فقط. حقل `text` فارغ للمهارة ذات الإصدار الواحد كي لا يُضاف ضجيج."""
        data = self._collect(owner_id, skill_id)
        if data is None:
            return None
        records = self._version_records(data)
        comp = self._compare(data, records)
        cur = next(r for r in records if r["current"])
        res, vs = cur["results"], comp["current_vs_previous"]
        prev = next((r for r in records
                     if r["version"] == vs["previous"]), None)
        rolled = sum(1 for a in data["activations"]
                     if a["status"] == "rolled_back")
        pending = sum(1 for p in data["proposals"]
                      if p["status"] == "pending")
        recurring = [h for h in res["hotspots"] if h["count"] >= 2]
        out = {
            "skill_id": data["skill"]["id"], "current_version": cur["version"],
            "total_versions": len(records), "current_origin": cur["origin"],
            "current_results": {k: res[k] for k in (
                "counted_runs", "done", "failed", "success_rate",
                "reliability")},
            "previous_version": (
                {"version": prev["version"],
                 **{k: prev["results"][k] for k in (
                     "counted_runs", "done", "failed", "success_rate",
                     "reliability")}} if prev else None),
            "trend": vs["trend"], "verdict": comp["verdict"],
            "best_version": comp["best_version"],
            "rolled_back_activations": rolled, "pending_proposals": pending,
            "recurring_failures": recurring}
        out["text"] = self._text(out, cur) if len(records) > 1 else ""
        return out

    @staticmethod
    def _text(s: dict, cur: dict) -> str:
        """نص قصير للنموذج (بالإنجليزية كبقية تعليماته): حقائق مسجّلة لا نصائح."""
        origin = {"proposal": " (activated from a user-approved improvement "
                              "proposal)",
                  "rollback": f" (restores the text of version "
                              f"{cur.get('restored_version')})",
                  "manual": " (edited manually)",
                  "initial": ""}[s["current_origin"]]
        r = s["current_results"]
        parts = [f"Version {s['current_version']} of {s['total_versions']}"
                 f"{origin}."]
        parts.append(
            f"This version: {r['done']}/{r['counted_runs']} counted runs "
            f"succeeded ({r['reliability']})." if r["counted_runs"]
            else "This version: no recorded runs yet.")
        p = s["previous_version"]
        if p:
            parts.append(f"Version {p['version']}: {p['done']}/"
                         f"{p['counted_runs']} ({p['reliability']}).")
            parts.append({
                "improved": f"Recorded results improved over version "
                            f"{p['version']}.",
                "declined": f"Recorded results are worse than version "
                            f"{p['version']}.",
                "no_clear_difference": f"No clear difference from version "
                                       f"{p['version']} in recorded results.",
                "insufficient_evidence": "Too few recorded runs to compare "
                                         "versions."}[s["trend"]])
        if s["best_version"] not in (None, s["current_version"]):
            parts.append(f"Best recorded version so far: "
                         f"{s['best_version']}.")
        if s["rolled_back_activations"]:
            parts.append("An earlier activation was rolled back after "
                         "failing in use.")
        if s["recurring_failures"]:
            parts.append("Recurring failures here: " + ", ".join(
                f"step {h['step']} {h['tool']} (x{h['count']})"
                for h in s["recurring_failures"]) + ".")
        return " ".join(parts)[:MAX_SUMMARY_TEXT]
