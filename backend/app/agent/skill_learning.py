"""حلقة التعلّم والتحسين المستمر للمهارات (B96).

تعمل فوق البنية القائمة ولا تُنشئ نظام مهارات موازياً: المهارات في `skills`
وإصداراتها في `skill_versions` (B83) وسجل تشغيلها في `skill_run_log`
وإخفاقاتها في `execution_failures` (B87)، والمقترحات غير النشطة في
`skill_proposals` (B93) وتفعيلها ورجوعها في `skill_activations` (B94)
ومقارنة الإصدارات في B95. الإضافة جدولان (CREATE TABLE IF NOT EXISTS):

* `skill_step_timings`: زمن تنفيذ كل خطوة فعلاً (يُسجَّل من المشغّل). بدونه لا
  يمكن معرفة الخطوات البطيئة، ولا يُفترض أي زمن لم يُقَس.
* `skill_evaluations`: نتائج تقييم المقترحات (إلحاق فقط، لا تعديل ولا حذف)،
  وهي «ذاكرة التعلّم» التي تستفيد منها المقترحات اللاحقة.

المراحل الخمس:

1. `analyze` (قراءة فقط): نقاط القوة والضعف لكل خطوة في الإصدار الحالي من
   التجارب المسجّلة: خطوة قوية = وصلها تشغيلان محسوبان فأكثر دون إخفاق ولا بطء.
   ضعيفة = أخفقت مرتين فأكثر أو نصف مرات وصولها فأكثر. بطيئة = متوسط زمنها
   المقيس ≥ `SLOW_MS` في ثلاث قياسات ناجحة فأكثر. «وصلتها» تُحسب
   من `first_failed_step` (الخطوات بعد أول إخفاق قد لا تُنفَّذ)، وهو تقدير
   محافظ يتحيّز بالقدر نفسه للإصدارين عند المقارنة.
2. `opportunities` (قراءة فقط): ثلاثة أنواع: `repeated_failure` (الإخفاق نفسه
   خطوة+أداة+سبب مرتين فأكثر في تشغيلين مختلفين، **دون اشتراط توصية مجرَّبة**
   بخلاف B93)، `ineffective_note` (إخفاق مستمر رغم أن ملاحظة تحسين سابقة موجودة
   في الخطوة)، `slow_step`.
3. `propose`: يولّد مقترحاً **غير نشط** عبر جدول المقترحات نفسه (`SkillImprover`
   وحده يحفظه ويتحقق منه ويفعّله). التعديل ملاحظة (`note`) على الخطوة من
   **قوالب ثابتة** فقط (`VARIANTS`)؛ لا يُولَّد نص ولا كود ولا وسائط ولا أدوات
   ولا خطوات من النموذج ولا من نتائج الأدوات. اختيار القالب يستفيد من التعلّم
   (المرحلة 5).
4. `evaluate`: يسجّل تقييماً بأدلته ودرجة ثقته. للمقترح غير المفعَّل
   (`pre_activation`): لا تُقاس نتيجة نص لم يُشغَّل بعد، فيُقارن الأساس الفعلي
   (أداء الإصدار الحالي في الخطوات المستهدفة) مع **دروس سابقة فعلية** للقالب
   نفسه، والحكم `supported` أو `unsupported` أو `unproven` وثقته لا تتجاوز 0.5.
   للمقترح المفعَّل بموافقة المستخدم (`post_activation`): مقارنة تشغيلات
   الإصدار الجديد بتشغيلات الأساس: فرق نسبة النجاح وفرق إخفاق الخطوة
   المستهدفة (أو متوسط زمنها للبطيئة). الحكم `improved` أو `declined` أو
   `no_clear_difference` أو `insufficient_evidence` (أقل من `MIN_COUNTED`
   تشغيلات محسوبة لأحد الإصدارين). الثقة = 0.7×حجم العيّنة (أصغر الإصدارين
   ÷ 10) + 0.3×قوة الفرق (÷ 0.3)، وسقفها 0.3 عند نقص الأدلة.
5. `lessons` و`run_cycle`: الدروس تُجمَّع من آخر تقييم `post_activation` لكل
   مقترح: لكل (أداة، سبب، قالب) عدد مرات التحسّن والتراجع وعدم الفرق. القالب
   الذي رُفض أو لم يُحسّن في الخطوة نفسها لا يُقترح عليها ثانية، والأفضل سجلاً
   عند المستخدم يُفضَّل. `run_cycle` استدعاء صريح يشغّل: تحليل ← فرص ← مقترحات ←
   تقييمات، ويعيد `activated: False` دائماً.

القيود: لا تغيير لأوزان أي نموذج؛ لا تنفيذ كود مولّد؛ لا تفعيل ولا رجوع
تلقائياً (التفعيل من `SkillImprover.accept` بـ `confirm=True` فقط)؛ لا يُحذف
إصدار ولا سجل؛ لا شيء يعمل من تلقاء نفسه (كل هذا باستدعاء صريح).
"""
from __future__ import annotations

import hashlib
import json
import sqlite3
import time

from app.agent.failure_log import _ADVICE, sanitize_secrets
from app.agent.skill_history import CLEAR_MARGIN, MIN_COUNTED
from app.agent.skill_improvement import (MAX_CONTENT_CHARS, MAX_REFS,
                                         SkillImprover, _add_note, _NOTES)
from app.agent.skill_quality import SkillQuality, reliability_level

MIN_FAILURES = 2            # أقل إخفاقات للخطوة نفسها
MIN_RUNS = 2                # في تشغيلين مختلفين على الأقل
SLOW_MS = 5000              # متوسط زمن الخطوة الذي يُعدّ بطيئاً (مللي ثانية)
SLOW_SAMPLES = 3            # أقل قياسات ناجحة لاعتبار الخطوة بطيئة
WEAK_RATE = 0.5             # نسبة إخفاق الخطوة التي تُعدّ ضعفاً
SCAN_ROWS = 2000
RETENTION_DAYS = 90
EVAL_LIMIT = 100
MODES = ("pre_activation", "post_activation")
VERDICTS = ("supported", "unsupported", "unproven", "improved", "declined",
            "no_clear_difference", "insufficient_evidence")

# قوالب الملاحظات الثابتة حسب السبب (بالإنجليزية كبقية تعليمات النموذج).
# القالب 0 هو نفسه ملاحظة B93؛ الباقي بدائل تُجرَّب إن لم ينفع الأول. لا شيء
# هنا يُولَّد: كل ما يدخل في المهارة نص من هذا الجدول حرفياً.
_ALT = {
    "tool_unavailable": "If this integration is not connected, skip this step"
                        " and tell the user instead of retrying.",
    "bad_arguments": "Re-read the tool's required parameters and fix the "
                     "arguments before any retry.",
    "auth": "Ask the user to reconnect or approve this integration before "
            "this step; do not retry unchanged.",
    "not_found": "Search or list first to confirm the target exists, then "
                 "call this step.",
    "rate_limit": "Call this step once, wait before any retry, and reuse "
                  "its result.",
    "unavailable": "If the service is unreachable, stop and report it "
                   "rather than repeating this step.",
    "unknown": "This step keeps failing for an unclear reason; check its "
               "last error before relying on it.",
}
VARIANTS: dict[str, list[str]] = {
    **{c: [_NOTES[c], _ALT[c]] for c in _NOTES},
    "unknown": [_ALT["unknown"],
                "Do not repeat this step blindly; report its error to the "
                "user if it fails again."],
    "slow": ["Usually slow: run it once and reuse its result; do not "
             "repeat it needlessly.",
             "Slow step: avoid calling it in loops and keep its input as "
             "small as possible."],
}
GENERIC = VARIANTS["unknown"]


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS skill_step_timings ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "skill_id INTEGER NOT NULL,"
        "skill_version INTEGER NOT NULL,"
        "run_id TEXT NOT NULL,"
        "plan_step INTEGER NOT NULL,"
        "tool TEXT NOT NULL,"
        "status TEXT NOT NULL,"
        "duration_ms INTEGER NOT NULL,"
        "created REAL NOT NULL)"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_skill_step_timings_skill "
        "ON skill_step_timings(owner_id, skill_id, skill_version)"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS skill_evaluations ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "skill_id INTEGER NOT NULL,"
        "proposal_id INTEGER NOT NULL,"
        "mode TEXT NOT NULL CHECK(mode IN "
        "('pre_activation','post_activation')),"
        "base_version INTEGER NOT NULL,"
        "new_version INTEGER,"
        "verdict TEXT NOT NULL,"
        "confidence REAL NOT NULL,"
        "confidence_level TEXT NOT NULL,"
        "variants TEXT NOT NULL DEFAULT '[]',"
        "metrics TEXT NOT NULL DEFAULT '{}',"
        "evidence TEXT NOT NULL DEFAULT '{}',"
        "digest TEXT NOT NULL,"
        "created REAL NOT NULL)"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_skill_evaluations_proposal "
        "ON skill_evaluations(owner_id, proposal_id, id)"
    )


def record_step_timing(store, owner_id: str, skill_id: int, version: int,
                       run_id: str, plan_step: int, tool: str, status: str,
                       duration_ms: int) -> None:
    """يسجّل زمن خطوة نُفّذت فعلاً. لا يؤثر في التشغيل ولا يُطلق استثناءً."""
    try:
        conn = store._conn()
        try:
            with conn:
                conn.execute(
                    "INSERT INTO skill_step_timings (owner_id, skill_id,"
                    " skill_version, run_id, plan_step, tool, status,"
                    " duration_ms, created) VALUES (?,?,?,?,?,?,?,?,?)",
                    (owner_id, int(skill_id), int(version), run_id,
                     int(plan_step), tool, status, max(0, int(duration_ms)),
                     time.time()))
        finally:
            conn.close()
    except (sqlite3.Error, ValueError, TypeError):
        pass


def _digest(obj) -> str:
    return hashlib.sha256(json.dumps(obj, sort_keys=True, default=str)
                          .encode("utf-8")).hexdigest()


def _level(conf: float) -> str:
    return "high" if conf >= 0.7 else "medium" if conf >= 0.4 else "low"


def _variant_of(cause: str, note: str) -> str | None:
    """معرّف القالب الموجود حرفياً في نص ملاحظة، إن وُجد."""
    for idx, text in enumerate(VARIANTS.get(cause, [])):
        if text in (note or ""):
            return f"{cause}:{idx}"
    return None


def _without_variant(note: str, cause: str) -> str:
    """الملاحظة دون أي قالب ثابت لهذا السبب (الأجزاء تُفصل بـ « | »)؛ يبقى
    ما كتبه المستخدم أو أُضيف من مصدر آخر كما هو."""
    texts = set(VARIANTS.get(cause, []))
    return " | ".join(p for p in (x.strip() for x in note.split(" | "))
                      if p and p not in texts)


def _json(text, default):
    try:
        return json.loads(text)
    except (TypeError, ValueError):
        return default


class SkillLearning:
    def __init__(self, store, improver: SkillImprover | None = None) -> None:
        self.store = store
        self.improver = improver or SkillImprover(store)
        self.quality = SkillQuality(store)

    # ------------------------------------------------------------ قراءة
    def _rows(self, sql: str, *args) -> list[dict]:
        conn = self.store._conn()
        try:
            return [dict(r) for r in conn.execute(sql, args).fetchall()]
        finally:
            conn.close()

    def _plan(self, skill: dict) -> list[dict] | None:
        from app.agent.skill_runner import parse_plan  # استيراد متأخر
        steps, problems = parse_plan(skill["content"])
        return None if problems else steps

    def _runs(self, owner_id: str, skill_id: int, version: int) -> list[dict]:
        rows = self._rows(
            "SELECT run_id, status, ok_steps, total_steps, first_failed_step,"
            " failures, created FROM skill_run_log WHERE owner_id = ? AND "
            "skill_id = ? AND skill_version = ? ORDER BY id",
            owner_id, skill_id, version)
        for r in rows:
            r["failures"] = _json(r["failures"], [])
        return rows

    def _timings(self, owner_id: str, skill_id: int, version: int,
                 ) -> list[dict]:
        return self._rows(
            "SELECT id, run_id, plan_step, tool, status, duration_ms FROM "
            "skill_step_timings WHERE owner_id = ? AND skill_id = ? AND "
            "skill_version = ? ORDER BY id DESC LIMIT ?",
            owner_id, skill_id, version, SCAN_ROWS)

    def _failures(self, owner_id: str, skill_id: int, version: int,
                  now: float) -> list[dict]:
        return self._rows(
            "SELECT id, source_id, step, tool, cause, experience_id, reason,"
            " created FROM execution_failures WHERE owner_id = ? AND "
            "skill_id = ? AND skill_version = ? AND source = 'skill_run' "
            "AND created > ? ORDER BY id DESC LIMIT ?",
            owner_id, skill_id, version, now - RETENTION_DAYS * 86400,
            SCAN_ROWS)

    @staticmethod
    def _step_stats(runs: list[dict], timings: list[dict], step: int,
                    tool: str) -> dict:
        """إحصاء خطوة في إصدار واحد من الأدلة المسجّلة (قراءة فقط)."""
        counted = [r for r in runs if r["status"] != "stopped"]
        reached = failed = 0
        for r in counted:
            ff = r["first_failed_step"]
            if ff is None or step <= ff:
                reached += 1
            if any(f.get("step") == step and f.get("tool") == tool
                   and f.get("kind") == "step_failed"
                   for f in r["failures"]):
                failed += 1
        ok_ms = [t for t in timings if t["plan_step"] == step
                 and t["tool"] == tool and t["status"] == "ok"]
        avg = (round(sum(t["duration_ms"] for t in ok_ms) / len(ok_ms))
               if ok_ms else None)
        return {"counted_runs": len(counted), "reached": reached,
                "failed": failed,
                "fail_rate": round(failed / reached, 3) if reached else None,
                "timing_samples": len(ok_ms), "avg_ms": avg,
                "timing_ids": [t["id"] for t in ok_ms][:MAX_REFS]}

    # ------------------------------------------------------------ 1. تحليل
    def analyze(self, owner_id: str, skill_id: int,
                now: float | None = None) -> dict | None:
        """نقاط القوة والضعف من التجارب الفعلية. قراءة فقط؛ None إن لم توجد
        المهارة. لا تُستنتج حالة دون تشغيلات كافية."""
        from app.agent.skill_history import _stats

        owner_id = self.store._validate_owner_id(owner_id)
        sk = self.store.get_skill(owner_id, skill_id)
        if sk is None:
            return None
        now = time.time() if now is None else float(now)
        versions = []
        for v in self.quality.versions(owner_id, skill_id) or []:
            runs = self._runs(owner_id, skill_id, v["version"])
            if runs:
                versions.append({"version": v["version"],
                                 "current": v["current"], **_stats(runs)})
        out = {"skill_id": int(skill_id), "name": sk["name"],
               "current_version": sk["version"], "executable": False,
               "versions": versions, "steps": [], "strengths": [],
               "weaknesses": [], "failure_causes": {}}
        steps = self._plan(sk)
        if steps is None:
            return out          # مهارة نصية: لا خطوات تُحلَّل
        out["executable"] = True
        runs = self._runs(owner_id, skill_id, sk["version"])
        timings = self._timings(owner_id, skill_id, sk["version"])
        causes: dict[str, int] = {}
        for f in self._failures(owner_id, skill_id, sk["version"], now):
            causes[f["cause"]] = causes.get(f["cause"], 0) + 1
        out["failure_causes"] = causes
        for i, st in enumerate(steps, 1):
            s = {"step": i, "tool": st["tool"],
                 **self._step_stats(runs, timings, i, st["tool"])}
            slow = (s["timing_samples"] >= SLOW_SAMPLES
                    and s["avg_ms"] is not None and s["avg_ms"] >= SLOW_MS)
            weak = (s["failed"] >= MIN_FAILURES
                    or (s["reached"] >= MIN_RUNS and s["fail_rate"] is not None
                        and s["fail_rate"] >= WEAK_RATE))
            s["status"] = ("weak" if weak else "slow" if slow
                           else "strong" if s["reached"] >= MIN_RUNS
                           and s["failed"] == 0 else "unproven")
            out["steps"].append(s)
            if s["status"] == "strong":
                out["strengths"].append(
                    {"step": i, "tool": s["tool"], "reached": s["reached"],
                     "reason": f"ran {s['reached']} times without failure"})
            elif weak:
                out["weaknesses"].append(
                    {"step": i, "tool": s["tool"], "kind": "failing",
                     "failed": s["failed"], "reached": s["reached"],
                     "reason": f"failed {s['failed']} of {s['reached']} "
                               "recorded runs"})
            if slow:
                out["weaknesses"].append(
                    {"step": i, "tool": s["tool"], "kind": "slow",
                     "avg_ms": s["avg_ms"], "samples": s["timing_samples"],
                     "reason": f"average {s['avg_ms']} ms over "
                               f"{s['timing_samples']} successful runs"})
        return out

    # ------------------------------------------------------------ 2. فرص
    def opportunities(self, owner_id: str, skill_id: int,
                      now: float | None = None) -> list[dict]:
        """الخطوات المتكررة الفاشلة أو البطيئة أو غير الفعّالة في الإصدار
        الحالي. قراءة فقط. لا شيء يُنشأ ولا يُغيَّر."""
        owner_id = self.store._validate_owner_id(owner_id)
        sk = self.store.get_skill(owner_id, skill_id)
        steps = self._plan(sk) if sk else None
        if not steps:
            return []
        now = time.time() if now is None else float(now)
        groups: dict[tuple, dict] = {}
        for f in self._failures(owner_id, skill_id, sk["version"], now):
            if f["step"] is None or not 1 <= f["step"] <= len(steps) \
                    or steps[f["step"] - 1]["tool"] != f["tool"]:
                continue
            g = groups.setdefault((f["step"], f["tool"], f["cause"]), {
                "step": f["step"], "tool": f["tool"], "cause": f["cause"],
                "count": 0, "failure_ids": [], "experience_ids": [],
                "run_ids": [],
                "last_reason": sanitize_secrets(f["reason"])[:200]})
            g["count"] += 1
            for lst, val in ((g["failure_ids"], f["id"]),
                             (g["experience_ids"], f["experience_id"]),
                             (g["run_ids"], f["source_id"])):
                if val is not None and val not in lst:
                    lst.append(val)
        out = []
        for g in groups.values():
            if g["count"] < MIN_FAILURES or len(g["run_ids"]) < MIN_RUNS:
                continue
            note = str(steps[g["step"] - 1].get("note") or "")
            tried = _variant_of(g["cause"], note)
            for name in ("failure_ids", "experience_ids", "run_ids"):
                g[name] = g[name][:MAX_REFS]
            out.append({**g, "type": "ineffective_note" if tried
                        else "repeated_failure", "tried_variant": tried})
        runs = self._runs(owner_id, skill_id, sk["version"])
        timings = self._timings(owner_id, skill_id, sk["version"])
        for i, st in enumerate(steps, 1):
            s = self._step_stats(runs, timings, i, st["tool"])
            if s["timing_samples"] >= SLOW_SAMPLES and s["avg_ms"] \
                    and s["avg_ms"] >= SLOW_MS:
                note = str(st.get("note") or "")
                out.append({
                    "type": "slow_step", "step": i, "tool": st["tool"],
                    "cause": "slow", "count": s["timing_samples"],
                    "avg_ms": s["avg_ms"], "failure_ids": [],
                    "experience_ids": [], "run_ids": [],
                    "timing_ids": s["timing_ids"],
                    "tried_variant": _variant_of("slow", note)})
        out.sort(key=lambda o: (o["type"] == "slow_step", -o["count"],
                                o["step"]))
        return out

    # ------------------------------------------------------------ 5. دروس
    def _latest_post(self, owner_id: str) -> list[dict]:
        """آخر تقييم `post_activation` لكل مقترح (من سجل إلحاق فقط)."""
        rows = self._rows(
            "SELECT * FROM skill_evaluations WHERE owner_id = ? AND mode = "
            "'post_activation' ORDER BY id", owner_id)
        latest = {r["proposal_id"]: r for r in rows}
        out = []
        for r in latest.values():
            r["variants"] = _json(r["variants"], [])
            out.append(r)
        return out

    def lessons(self, owner_id: str, tool: str | None = None,
                cause: str | None = None) -> list[dict]:
        """ما تعلّمناه فعلاً: لكل (أداة، سبب، قالب) عدد مرات التحسّن
        والتراجع وعدم الفرق من تقييمات ما بعد التفعيل. قراءة فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        agg: dict[tuple, dict] = {}
        for ev in self._latest_post(owner_id):
            if ev["verdict"] not in ("improved", "declined",
                                     "no_clear_difference"):
                continue            # الأدلة الناقصة لا تُحسب درساً
            for v in ev["variants"]:
                if (tool and v.get("tool") != tool) or \
                        (cause and v.get("cause") != cause):
                    continue
                a = agg.setdefault((v["tool"], v["cause"], v["variant"]), {
                    "tool": v["tool"], "cause": v["cause"],
                    "variant": v["variant"], "improved": 0, "declined": 0,
                    "no_clear_difference": 0, "evaluation_ids": []})
                a[ev["verdict"]] += 1
                a["evaluation_ids"].append(ev["id"])
        out = list(agg.values())
        for a in out:
            a["score"] = a["improved"] - a["declined"]
            a["evaluation_ids"] = a["evaluation_ids"][-MAX_REFS:]
        out.sort(key=lambda a: (-a["score"], a["tool"], a["variant"]))
        return out

    def _choose(self, owner_id: str, skill_id: int, opp: dict,
                current_note: str) -> tuple[str, str, str] | None:
        """القالب التالي لفرصة: يتجنب الموجود في الملاحظة، وما رُفض أو لم
        يُحسّن في الخطوة نفسها، ويفضّل الأفضل سجلاً. None إن نفدت القوالب."""
        cause = opp["cause"]
        pool = VARIANTS.get(cause, GENERIC)
        base = cause if cause in VARIANTS else "unknown"
        avoid: set[str] = set()
        for p in self.improver.proposals(owner_id, skill_id, "rejected",
                                         100):
            for c in p["changes"]:
                if c.get("step") == opp["step"] and c.get("tool") \
                        == opp["tool"] and c.get("variant"):
                    avoid.add(c["variant"])
        for ev in self._latest_post(owner_id):
            if ev["skill_id"] == int(skill_id) and ev["verdict"] in (
                    "declined", "no_clear_difference"):
                for v in ev["variants"]:
                    if v.get("step") == opp["step"] \
                            and v.get("tool") == opp["tool"]:
                        avoid.add(v["variant"])
        score = {a["variant"]: a["score"] for a in
                 self.lessons(owner_id, opp["tool"], cause)}
        options = []
        for idx, text in enumerate(pool):
            vid = f"{base}:{idx}"
            if text in current_note or vid in avoid:
                continue
            options.append((-score.get(vid, 0), idx, vid, text))
        if not options:
            return None
        neg, _, vid, text = min(options)
        why = (f"variant {vid} chosen: owner-wide record "
               f"{-neg:+d} (improved minus declined)" if neg
               else f"variant {vid} chosen: no earlier evidence against it")
        return vid, text, why

    # ------------------------------------------------------------ 3. اقتراح
    def propose(self, owner_id: str, skill_id: int | None = None,
                now: float | None = None) -> list[dict]:
        """يحفظ لكل مهارة ذات فرص مقترحاً واحداً **غير نشط** (`pending`) في
        جدول المقترحات نفسه؛ لا يمسّ المهارة ولا يفعّل شيئاً. المقترح المطابق
        لا يُكرَّر. مقترحات `pending` الأخرى للمهارة تصير `superseded` كما في
        B93."""
        owner_id = self.store._validate_owner_id(owner_id)
        if skill_id is not None:
            sks = [self.store.get_skill(owner_id, skill_id)]
        else:
            sks = [self.store.get_skill(owner_id, s["id"])
                   for s in self.store.list_skills(owner_id, limit=200)]
        result = []
        for sk in filter(None, sks):
            opps = self.opportunities(owner_id, sk["id"], now)
            if not opps:
                continue
            plan = json.loads(sk["content"])
            changes, reasons, used = [], [], []
            for opp in opps:
                step = plan["steps"][opp["step"] - 1]
                cur = str(step.get("note") or "")
                pick = self._choose(owner_id, sk["id"], opp, cur)
                if pick is None:
                    continue
                vid, text, why = pick
                if opp["type"] == "ineffective_note":
                    # القالب السابق لم ينفع: يُستبدل بالتالي لا يُكدَّس عليه
                    step["note"] = _without_variant(cur, opp["cause"])
                new_note = _add_note(step, text)
                if new_note is None:
                    step["note"] = cur
                    continue
                step["note"] = new_note
                used.append({**opp, "variant": vid, "why": why})
                advice = (_ADVICE[opp["cause"]].format(tool=opp["tool"])
                          if opp["cause"] in _ADVICE
                          else "Step is slow: avoid repeating it.")
                changes.append({"kind": "note", "step": opp["step"],
                                "tool": opp["tool"], "cause": opp["cause"],
                                "note": new_note, "advice": advice,
                                "variant": vid, "opportunity": opp["type"]})
                what = (f"averaged {opp['avg_ms']} ms" if opp["type"] ==
                        "slow_step" else f"failed {opp['count']} times in "
                        f"{len(opp['run_ids'])} runs ({opp['cause']})")
                reasons.append(f"Step {opp['step']} ({opp['tool']}) {what} "
                               f"in version {sk['version']} "
                               f"[{opp['type']}]: {why}.")
            if not changes:
                continue
            content = json.dumps(plan, ensure_ascii=False)
            if len(content) > MAX_CONTENT_CHARS:
                continue
            evidence = {
                "origin": "learning_loop",
                "failure_ids": sorted({i for o in used
                                       for i in o["failure_ids"]}),
                "experience_ids": sorted({i for o in used
                                          for i in o["experience_ids"]}),
                "run_ids": sorted({i for o in used for i in o["run_ids"]}),
                "timing_ids": sorted({i for o in used
                                      for i in o.get("timing_ids", [])}),
                "recommendations": [],
                "opportunities": [
                    {k: o.get(k) for k in ("type", "step", "tool", "cause",
                                           "count", "avg_ms", "variant",
                                           "tried_variant", "why")}
                    for o in used]}
            fp = "L96|" + "|".join(
                f"{c['step']}:{c['tool']}:{c['cause']}:{c['variant']}"
                for c in changes)
            result.append(self.improver._save(
                owner_id, sk, fp, content, changes, reasons, evidence))
        return result

    # ------------------------------------------------------------ 4. تقييم
    def _targets(self, prop: dict) -> list[dict]:
        return [{"step": c["step"], "tool": c["tool"],
                 "cause": c.get("cause") or "unknown",
                 "variant": c.get("variant") or _variant_of(
                     c.get("cause") or "", c.get("note") or "") or "",
                 "slow": c.get("opportunity") == "slow_step"}
                for c in prop["changes"] if isinstance(c.get("step"), int)
                and c.get("tool")]

    def evaluate(self, owner_id: str, proposal_id: int,
                 now: float | None = None) -> dict:
        """يقيّم المقترح ويسجّل النتيجة بأدلتها ودرجة ثقتها (إلحاق فقط).
        قراءة للمهارة وإضافة صف تقييم؛ لا يفعّل ولا يرفض ولا يعدّل مقترحاً.
        تقييم مطابق لآخر ما سُجّل (الأدلة لم تتغيّر) يُعاد دون صف جديد."""
        owner_id = self.store._validate_owner_id(owner_id)
        prop = self.improver.get(owner_id, proposal_id)
        if prop is None:
            raise KeyError("Proposal not found")
        targets = self._targets(prop)
        if prop["status"] == "accepted" and prop["resulting_version"]:
            ev = self._post(owner_id, prop, targets)
        else:
            ev = self._pre(owner_id, prop, targets)
        ev["variants"] = targets
        digest = _digest({k: ev[k] for k in ("mode", "verdict", "metrics")})
        last = self._rows(
            "SELECT * FROM skill_evaluations WHERE owner_id = ? AND "
            "proposal_id = ? AND mode = ? ORDER BY id DESC LIMIT 1",
            owner_id, prop["id"], ev["mode"])
        if last and last[0]["digest"] == digest:
            return {**self._public(last[0]), "unchanged": True}
        conn = self.store._conn()
        try:
            with conn:
                new_id = conn.execute(
                    "INSERT INTO skill_evaluations (owner_id, skill_id,"
                    " proposal_id, mode, base_version, new_version, verdict,"
                    " confidence, confidence_level, variants, metrics,"
                    " evidence, digest, created) VALUES "
                    "(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    (owner_id, prop["skill_id"], prop["id"], ev["mode"],
                     prop["base_version"], ev.get("new_version"),
                     ev["verdict"], ev["confidence"],
                     _level(ev["confidence"]),
                     json.dumps(targets, ensure_ascii=False),
                     json.dumps(ev["metrics"], ensure_ascii=False),
                     json.dumps(ev["evidence"], ensure_ascii=False), digest,
                     time.time() if now is None else float(now))).lastrowid
        finally:
            conn.close()
        return {**self._public(self._rows(
            "SELECT * FROM skill_evaluations WHERE id = ?", new_id)[0]),
            "unchanged": False}

    @staticmethod
    def _public(row: dict) -> dict:
        d = dict(row)
        for k, dflt in (("variants", []), ("metrics", {}), ("evidence", {})):
            d[k] = _json(d[k], dflt)
        d.pop("digest", None)
        return d

    def _pre(self, owner_id: str, prop: dict, targets: list[dict]) -> dict:
        """قبل التفعيل: الأساس الفعلي + دروس سابقة للقالب نفسه. لا قياس
        لنتيجة نص لم يُشغَّل؛ الثقة لا تتجاوز 0.5."""
        sid, base = prop["skill_id"], prop["base_version"]
        runs = self._runs(owner_id, sid, base)
        timings = self._timings(owner_id, sid, base)
        steps_m, prior_good, prior_bad, evid_t = [], 0, 0, []
        for t in targets:
            m = self._step_stats(runs, timings, t["step"], t["tool"])
            evid_t += m["timing_ids"]
            steps_m.append({"step": t["step"], "tool": t["tool"],
                            "variant": t["variant"], "baseline": m})
            for les in self.lessons(owner_id, t["tool"], t["cause"]):
                if les["variant"] == t["variant"]:
                    prior_good += les["improved"]
                    prior_bad += les["declined"]
        prior_n = prior_good + prior_bad
        verdict = ("unproven" if prior_n == 0 else
                   "supported" if prior_good > prior_bad else
                   "unsupported" if prior_bad > prior_good else "unproven")
        failures = sum(s["baseline"]["failed"] for s in steps_m)
        size = min(1.0, (prior_n + min(failures, 5)) / 10)
        conf = round(min(0.5, 0.5 * size), 2)
        return {"mode": "pre_activation", "verdict": verdict,
                "confidence": conf, "new_version": None,
                "metrics": {"baseline_version": base, "steps": steps_m,
                            "prior_improved": prior_good,
                            "prior_declined": prior_bad,
                            "note": "The proposed text has not run yet; the"
                                    " verdict rests on the baseline and "
                                    "earlier recorded results of the same "
                                    "variant only."},
                "evidence": {"baseline_run_ids": [
                    r["run_id"] for r in runs][-MAX_REFS:],
                    "failure_ids": prop["evidence"].get("failure_ids", []),
                    "timing_ids": sorted(set(evid_t))[:MAX_REFS],
                    "prior_evaluation_ids": [
                        i for t in targets for les in self.lessons(
                            owner_id, t["tool"], t["cause"])
                        if les["variant"] == t["variant"]
                        for i in les["evaluation_ids"]][:MAX_REFS]}}

    def _post(self, owner_id: str, prop: dict, targets: list[dict]) -> dict:
        """بعد تفعيل المستخدم: مقارنة تشغيلات الإصدار الجديد بالأساس."""
        sid, old_v, new_v = (prop["skill_id"], prop["base_version"],
                             prop["resulting_version"])
        old_runs = self._runs(owner_id, sid, old_v)
        new_runs = self._runs(owner_id, sid, new_v)
        old_t = self._timings(owner_id, sid, old_v)
        new_t = self._timings(owner_id, sid, new_v)
        oc = [r for r in old_runs if r["status"] != "stopped"]
        nc = [r for r in new_runs if r["status"] != "stopped"]

        def rate(rs):
            return (round(sum(r["status"] == "done" for r in rs) / len(rs), 3)
                    if rs else None)
        o_rate, n_rate = rate(oc), rate(nc)
        success_delta = (round(n_rate - o_rate, 3)
                         if o_rate is not None and n_rate is not None
                         else None)
        steps_m, deltas = [], []
        for t in targets:
            a = self._step_stats(old_runs, old_t, t["step"], t["tool"])
            b = self._step_stats(new_runs, new_t, t["step"], t["tool"])
            d = None
            if t["slow"]:
                if a["avg_ms"] and b["avg_ms"] and a["timing_samples"] \
                        >= SLOW_SAMPLES and b["timing_samples"] \
                        >= SLOW_SAMPLES:
                    d = round((a["avg_ms"] - b["avg_ms"]) / a["avg_ms"], 3)
            elif a["fail_rate"] is not None and b["fail_rate"] is not None:
                d = round(a["fail_rate"] - b["fail_rate"], 3)
            if d is not None:
                deltas.append(d)
            steps_m.append({"step": t["step"], "tool": t["tool"],
                            "variant": t["variant"], "slow": t["slow"],
                            "before": a, "after": b, "improvement": d})
        target_delta = (round(sum(deltas) / len(deltas), 3)
                        if deltas else None)
        n = min(len(oc), len(nc))
        sig = [x for x in (success_delta, target_delta) if x is not None]
        if n < MIN_COUNTED or not sig or len(oc) < MIN_COUNTED:
            verdict = "insufficient_evidence"
        elif any(x >= CLEAR_MARGIN for x in sig) and \
                not any(x <= -CLEAR_MARGIN for x in sig):
            verdict = "improved"
        elif any(x <= -CLEAR_MARGIN for x in sig) and \
                not any(x >= CLEAR_MARGIN for x in sig):
            verdict = "declined"
        else:
            verdict = "no_clear_difference"
        size = min(1.0, n / 10)
        strength = min(1.0, max((abs(x) for x in sig), default=0) / 0.3)
        conf = round(0.7 * size + 0.3 * strength, 2)
        if verdict == "insufficient_evidence":
            conf = min(conf, 0.3)
        return {"mode": "post_activation", "verdict": verdict,
                "confidence": conf, "new_version": new_v,
                "metrics": {
                    "old_version": old_v, "new_version": new_v,
                    "old_counted_runs": len(oc), "new_counted_runs": len(nc),
                    "old_success_rate": o_rate, "new_success_rate": n_rate,
                    "success_delta": success_delta,
                    "target_improvement": target_delta, "steps": steps_m,
                    "old_reliability": reliability_level(
                        [r["status"] for r in oc]),
                    "new_reliability": reliability_level(
                        [r["status"] for r in nc]),
                    "min_counted_runs": MIN_COUNTED,
                    "clear_margin": CLEAR_MARGIN},
                "evidence": {
                    "old_run_ids": [r["run_id"] for r in oc][-MAX_REFS:],
                    "new_run_ids": [r["run_id"] for r in nc][-MAX_REFS:],
                    "timing_ids": sorted({i for s in steps_m
                                          for k in ("before", "after")
                                          for i in s[k]["timing_ids"]}
                                         )[:MAX_REFS]}}

    def evaluations(self, owner_id: str, skill_id: int | None = None,
                    proposal_id: int | None = None,
                    limit: int = 20) -> list[dict]:
        """سجل التقييمات (الأحدث أولاً). قراءة فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        sql, args = "SELECT * FROM skill_evaluations WHERE owner_id = ?", \
            [owner_id]
        if skill_id is not None:
            sql, args = sql + " AND skill_id = ?", args + [int(skill_id)]
        if proposal_id is not None:
            sql, args = sql + " AND proposal_id = ?", args + [int(proposal_id)]
        try:
            limit = max(1, min(int(limit), EVAL_LIMIT))
        except (TypeError, ValueError):
            limit = 20
        return [self._public(r) for r in self._rows(
            sql + " ORDER BY id DESC LIMIT ?", *args, limit)]

    # ------------------------------------------------------------ الحلقة
    def run_cycle(self, owner_id: str, skill_id: int,
                  now: float | None = None) -> dict | None:
        """دورة واحدة صريحة: تحليل ← فرص ← مقترحات غير نشطة ← تقييمات
        (للمقترحات المعلّقة قبل التفعيل وللمفعَّلة سابقاً بعده). لا تفعّل
        ولا ترفض ولا ترجع شيئاً: `activated` دائماً False، والقرار للمستخدم."""
        owner_id = self.store._validate_owner_id(owner_id)
        analysis = self.analyze(owner_id, skill_id, now)
        if analysis is None:
            return None
        opps = self.opportunities(owner_id, skill_id, now)
        proposals = self.propose(owner_id, skill_id, now)
        evals = []
        for p in self.improver.proposals(owner_id, skill_id, limit=100):
            if p["status"] in ("pending", "accepted"):
                evals.append(self.evaluate(owner_id, p["id"], now))
        return {"skill_id": int(skill_id), "analysis": analysis,
                "opportunities": opps, "proposals": proposals,
                "evaluations": evals, "lessons": self.lessons(owner_id),
                "activated": False,
                "next": "Review the pending proposals and accept one "
                        "explicitly (confirm=true) if you agree."}
