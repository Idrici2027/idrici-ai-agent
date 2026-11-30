"""تقييم جودة النتائج والمهارات والمعرفة وكشف التراجع وتغذية التحسين (B102).

طبقة **قراءة وتقييم** فوق البيانات المحفوظة أصلاً، لا نظام موازٍ ولا تعديل لأي
شيء نشط. المصادر الموجودة: الخطط المركّبة ومهامها الفرعية (B98)، وقرارات عقل
القرار ومحاولاته (B101)، وسجل تشغيل المهارات (B83)، ومعرفة المهام ومصادرها
وتعارضاتها (B100)، ومحرك التعلّم `SkillLearning` (B96). الإضافة ثلاثة جداول
(CREATE TABLE IF NOT EXISTS):

* `quality_evaluations`: رأس كل تقييم (الوقت والعتبات المستعملة والملخص). إلحاق فقط.
* `quality_findings`: نتيجة كل موضوع في كل تقييم (الحالة والمقاييس والأسباب
  **ومصادر الأدلة**: جدول المصدر ومعرّفات صفوفه). إلحاق فقط، لا يُعدَّل ولا يُحذف.
* `quality_suggestions`: اقتراحات مراجعة **غير نشطة دائماً** (قيد `CHECK(active = 0)`)
  بأدلتها وأسبابها. تتغير حالتها وقرار المراجعة فقط.

التمييز الأساسي في كل مقياس: **غياب البيانات ليس فشلاً**. لكل نتيجة حالة من:
`ok` و`weak` و`poor` (فشل حقيقي مثبَّت بأدلة كافية)، و`insufficient` (دليل أقل من
الحد الأدنى فلا حكم)، و`no_data` (لا سجل أصلاً). لا حالة `weak` أو `poor` دون أدلة
بعدد الحد الأدنى؛ ولا تُحسب نسبة نجاح بلا بيانات (القيمة `None`، لا صفر ولا 0.5).

المراحل الخمس:

1. **نتائج المهام** (`evaluate_tasks`): كل خطة مركّبة منتهية (`done` أو `partial` أو
   `failed`) تُقاس بشروط هدفها الفعلية لا بانتهائها دون خطأ: كل مهمة فرعية حالتها
   `done` **وخطواتها كلها ناجحة في السجل** (`ok == total` وبلا إخفاق مسجَّل)،
   وشرط الموافقة (خطوة نفّذت شيئاً تتطلب أن الخطة اعتُمدت صراحةً). وإن وُجد قرار
   مرتبط (B101) فتُقاس شروطه نفسها `success_criteria`. النتيجة: `satisfied` أو
   `partially_satisfied` أو `not_satisfied` أو `unverified` (حالة منتهية بلا أدلة
   تؤكد شروطها، ولا تُحسب نجاحاً ولا فشلاً). **نجاح ظاهري** = اكتمال بلا خطأ مع
   شرط غير محقَّق أو بلا دليل، ويُعدّ ويُعرض منفصلاً.
2. **جودة المهارات** (`evaluate_skills`): من `skill_run_log` للإصدار الحالي:
   دقة الخطوات (`ok_steps/total_steps`) ونسبة نجاح التشغيلات والمستوى بقواعد B83
   (`reliability_level`) وتتابع النجاح الأخير. أقل من `MIN_RUNS` تشغيلات محسوبة
   = `insufficient`، وبلا تشغيل = `no_data`. تشغيل أوقفه المستخدم لا يُحسب.
3. **جودة المعرفة** (`evaluate_knowledge`): لكل عنصر غير مستبدَل: قديم (أقدم من
   `STALE_DAYS` وهو تعريف B100 نفسه)، متعارض (`disputed` أو تعارض مفتوح)، ضعيف الثقة
   (الثقة < `MIN_SUGGEST_CONFIDENCE` من B100 أو دعم مهمة واحدة)، أو بلا مصدر
   مسجَّل (`no_data`: مشكلة سلامة بيانات لا حكم على صحة المعلومة). **لا حذف ولا
   تعديل ولا حلّ تعارض تلقائياً**: حلّه يبقى بـ `TaskKnowledge.resolve` الصريح.
4. **كشف التراجع** (`detect_regressions`): لكل مهارة تُقارن آخر `RECENT_RUNS` تشغيلات
   محسوبة بما سبقها (حتى `BASELINE_RUNS`) دون خلط إصدارين مختلفين نصّياً إلا إن كان
   التراجع عبر الإصدارات هو المقصود (يُذكر الإصدار). تراجع = هبوط في نسبة النجاح
   ≥ `DROP` أو هبوط مستوى الموثوقية، بشرط حدّ أدنى للعينتين؛ دونه `insufficient_data`، وبلا سجل أصلاً `no_data`.
   وجودة التخطيط: نسبة الخطط المحقِّقة لشروطها (المرحلة 1) وعدد محاولات القرار
   (B101) في آخر الخطط مقابل ما قبلها بالقواعد نفسها. أرقام عدّ ونسب فقط، بلا
   دلالات إحصائية مختلقة.
5. **التغذية** (`feed`): استدعاء صريح فقط. للمهارات التي أظهر تقييمها ضعفاً أو
   تراجعاً يُستدعى `SkillLearning.propose` (B96) نفسه فيُنتج مقترحات **غير نشطة**
   بقواعده الثابتة؛ ولما لا يغطيه (معرفة قديمة أو متعارضة، تراجع تخطيط، مهارة
   ضعيفة بلا فرصة تحسين آلية) تُنشأ اقتراحات مراجعة في `quality_suggestions`.
   لكل اقتراح الأسباب والأدلة (مصدر ومعرّفات) وبصمة تمنع التكرار؛ والمرفوض لا
   يُعاد. قبول اقتراح مراجعة إقرار بالاطلاع فقط ولا يُغيّر شيئاً؛ الإجراء نفسه
   بالنقاط الموجودة (قبول مقترح مهارة بـ B94، حلّ تعارض معرفة بـ B100).

القيود: لا تعديل لمهارة نشطة أو معرفة، ولا حذف، ولا نموذج لغوي، ولا درجة بلا عدّ
ظاهر من السجل.
"""
from __future__ import annotations

import hashlib
import json
import sqlite3
import time

from app.agent.failure_log import sanitize_secrets
from app.agent.skill_quality import (MIN_RUNS, RELIABILITY_WINDOW,
                                     reliability_level)
from app.agent.task_knowledge import MIN_SUGGEST_CONFIDENCE, STALE_DAYS

RECENT_RUNS = 5            # نافذة النتائج الحالية للتراجع
BASELINE_RUNS = 10         # نافذة المقارنة السابقة
MIN_RECENT = 3             # أقل عدد في النافذة الحالية للحكم
MIN_BASELINE = 4           # أقل عدد في نافذة المقارنة للحكم
DROP = 0.25                # هبوط نسبة النجاح الذي يُعدّ تراجعاً
MIN_PLAN_EVIDENCE = 3      # أقل خطط منتهية لتقييم مهارة/تخطيط بحكم
PLAN_SCAN = 200
SKILL_SCAN = 200
ITEM_SCAN = 500
LIST_LIMIT = 50
LEVEL_RANK = {"untested": 0, "experimental": 0, "unreliable": 1,
              "unstable": 2, "reliable": 3, "proven": 4}
STATUSES = ("ok", "weak", "poor", "insufficient", "no_data")
SUGGESTION_STATUSES = ("pending", "accepted", "rejected", "dismissed")
FINISHED_PLAN = ("done", "partial", "failed")
AREAS = ("task_result", "skill", "knowledge", "regression")


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS quality_evaluations ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "thresholds TEXT NOT NULL DEFAULT '{}',"
        "summary TEXT NOT NULL DEFAULT '{}',"
        "created REAL NOT NULL)"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS quality_findings ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "evaluation_id INTEGER NOT NULL,"
        "area TEXT NOT NULL CHECK(area IN "
        "('task_result','skill','knowledge','regression')),"
        "subject_kind TEXT NOT NULL,"
        "subject_id INTEGER,"
        "status TEXT NOT NULL,"
        "metrics TEXT NOT NULL DEFAULT '{}',"
        "reasons TEXT NOT NULL DEFAULT '[]',"
        "evidence TEXT NOT NULL DEFAULT '[]',"
        "created REAL NOT NULL)"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_quality_findings_eval "
        "ON quality_findings(owner_id, evaluation_id, area)"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS quality_suggestions ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "fingerprint TEXT NOT NULL,"
        "kind TEXT NOT NULL,"
        "target_kind TEXT NOT NULL,"
        "target_id INTEGER,"
        "title TEXT NOT NULL,"
        "rationale TEXT NOT NULL,"
        "evidence TEXT NOT NULL DEFAULT '[]',"
        "evaluation_id INTEGER NOT NULL,"
        "status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN "
        "('pending','accepted','rejected','dismissed')),"
        "active INTEGER NOT NULL DEFAULT 0 CHECK(active = 0),"
        "handoff TEXT NOT NULL DEFAULT '{}',"
        "decision_note TEXT NOT NULL DEFAULT '',"
        "created REAL NOT NULL,"
        "updated REAL NOT NULL,"
        "decided REAL,"
        "UNIQUE(owner_id, fingerprint))"
    )


def _json(text, default):
    try:
        return json.loads(text) if text else default
    except (TypeError, ValueError):
        return default


def _rate(ok: int, n: int) -> float | None:
    """نسبة بلا بيانات = None (لا صفر ولا قيمة محايدة)."""
    return round(ok / n, 3) if n else None


def _ev(source: str, ids) -> dict:
    return {"source": source, "ids": sorted({i for i in ids if i is not None})}


class QualityEvaluator:
    def __init__(self, store, learning=None, knowledge=None) -> None:
        from app.agent.skill_learning import SkillLearning

        self.store = store
        self.learning = learning or SkillLearning(store)
        self.knowledge = knowledge

    # ------------------------------------------------------------ مساعدات
    def _rows(self, sql: str, *args) -> list[dict]:
        conn = self.store._conn()
        try:
            return [dict(r) for r in conn.execute(sql, args).fetchall()]
        finally:
            conn.close()

    # ------------------------------------------------------------ 1. نتائج
    def evaluate_tasks(self, owner_id: str) -> dict:
        """تقييم الخطط المنتهية بشروط هدفها الفعلية. قراءة فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        plans = self._rows(
            "SELECT * FROM composite_plans WHERE owner_id = ? AND status IN "
            "('done','partial','failed') ORDER BY id DESC LIMIT ?",
            owner_id, PLAN_SCAN)
        results = [self._plan_result(owner_id, p) for p in plans]
        counts = {k: sum(r["result"] == k for r in results) for k in (
            "satisfied", "partially_satisfied", "not_satisfied",
            "unverified")}
        completed = [r for r in results if r["completion"] == "done"]
        apparent = [r for r in completed if r["apparent_success"]]
        judged = (counts["satisfied"] + counts["partially_satisfied"]
                  + counts["not_satisfied"])
        summary = {
            "plans_evaluated": len(results), **counts,
            "goal_success_rate": _rate(counts["satisfied"], judged),
            "completion_rate": _rate(len(completed), len(results)),
            "apparent_success": len(apparent),
            "basis": "الخطط المنتهية فقط؛ unverified لا تدخل نسبة النجاح"}
        return {"summary": summary, "plans": results}

    def _plan_result(self, owner_id: str, plan: dict) -> dict:
        subs = self._rows(
            "SELECT * FROM composite_subtasks WHERE owner_id = ? AND "
            "plan_id = ? ORDER BY idx", owner_id, plan["id"])
        link = self._rows(
            "SELECT d.id AS decision_id, d.analysis FROM brain_attempts a "
            "JOIN brain_decisions d ON d.id = a.decision_id WHERE "
            "a.owner_id = ? AND a.plan_id = ? LIMIT 1", owner_id, plan["id"])
        decision = link[0] if link else None
        wanted = (_json(decision["analysis"], {}).get("success_criteria")
                  if decision else None)
        criteria = []
        by_idx = {s["idx"]: s for s in subs}
        spec = wanted or [{"id": f"sub{s['idx']}",
                           "text": f"المهمة الفرعية {s['idx']} تنتهي done"}
                          for s in subs]
        for c in spec:
            cid = str(c.get("id"))
            if cid.startswith("sub") and cid[3:].isdigit():
                criteria.append(self._sub_criterion(
                    cid, c.get("text", ""), by_idx.get(int(cid[3:]))))
            elif cid == "approvals":
                criteria.append(self._approval_criterion(plan, subs))
            else:  # شرط لا نملك مقياساً مسجَّلاً له: لا نختلق حكماً
                criteria.append({"id": cid, "text": c.get("text", ""),
                                 "result": "no_data", "evidence": [],
                                 "note": "لا مصدر بيانات مسجَّل لهذا الشرط"})
        met = sum(c["result"] == "met" for c in criteria)
        unmet = sum(c["result"] == "unmet" for c in criteria)
        nodata = sum(c["result"] == "no_data" for c in criteria)
        if unmet and met:
            result = "partially_satisfied"
        elif unmet:
            result = "not_satisfied"
        elif nodata or not criteria:
            result = "unverified"
        else:
            result = "satisfied"
        completion = "done" if plan["status"] == "done" else plan["status"]
        return {"plan_id": plan["id"], "decision_id":
                decision["decision_id"] if decision else None,
                "completion": completion, "result": result,
                "apparent_success": completion == "done"
                and result != "satisfied",
                "criteria": criteria,
                "evidence": [_ev("composite_plans", [plan["id"]]),
                             _ev("composite_subtasks",
                                 [s["id"] for s in subs])]}

    @staticmethod
    def _sub_criterion(cid, text, sub) -> dict:
        base = {"id": cid, "text": text}
        if sub is None:
            return {**base, "result": "no_data", "evidence": [],
                    "note": "المهمة الفرعية غير موجودة"}
        ev = [_ev("composite_subtasks", [sub["id"]])]
        if sub["status"] != "done":
            return {**base, "result": "unmet", "evidence": ev,
                    "note": f"حالتها {sub['status']}"}
        res = _json(sub["result"], {})
        total, ok = res.get("total"), res.get("ok")
        if total is None or ok is None:
            # انتهت بلا نتيجة خطوات مسجَّلة: لا دليل على تحقق الشرط
            return {**base, "result": "no_data", "evidence": ev,
                    "note": "حالة done بلا نتيجة خطوات مسجَّلة"}
        if ok < total or res.get("failed"):
            return {**base, "result": "unmet", "evidence": ev,
                    "note": f"done لكن الخطوات الناجحة {ok} من {total}"}
        return {**base, "result": "met", "evidence": ev,
                "note": f"{ok} من {total} خطوة ناجحة"}

    @staticmethod
    def _approval_criterion(plan: dict, subs: list[dict]) -> dict:
        base = {"id": "approvals",
                "text": "لا خطوة تغيّر شيئاً دون موافقة صريحة"}
        ev = [_ev("composite_plans", [plan["id"]])]
        executed = [s for s in subs
                    if set(_json(s["ok_steps"], [])) & set(
                        _json(s["approvals"], []))]
        if not executed:
            return {**base, "result": "no_data", "evidence": ev,
                    "note": "لم تُنفَّذ خطوة تحتاج موافقة"}
        if plan["approved_at"] is None:
            return {**base, "result": "unmet", "evidence": ev,
                    "note": "نُفِّذت خطوة تحتاج موافقة والخطة بلا اعتماد"}
        return {**base, "result": "met", "evidence": ev,
                "note": "الخطة معتمدة صراحةً قبل التنفيذ"}

    # ------------------------------------------------------------ 2. مهارات
    def _counted_runs(self, owner_id: str, skill_id: int) -> list[dict]:
        return self._rows(
            "SELECT id, skill_version, status, ok_steps, total_steps FROM "
            "skill_run_log WHERE owner_id = ? AND skill_id = ? AND status "
            "!= 'stopped' ORDER BY id", owner_id, skill_id)

    def evaluate_skills(self, owner_id: str) -> list[dict]:
        """جودة كل مهارة في إصدارها الحالي. قراءة فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        out = []
        for item in self.store.list_skills(owner_id, SKILL_SCAN):
            sk = self.store.get_skill(owner_id, item["id"])
            if sk is None:
                continue
            runs = [r for r in self._counted_runs(owner_id, sk["id"])
                    if r["skill_version"] == sk["version"]]
            out.append(self._skill_result(owner_id, sk, runs))
        return out

    def _skill_result(self, owner_id: str, sk: dict, runs: list) -> dict:
        n = len(runs)
        done = sum(r["status"] == "done" for r in runs)
        steps_ok = sum(r["ok_steps"] for r in runs)
        steps_all = sum(r["total_steps"] for r in runs)
        streak = 0
        for r in reversed(runs):
            if r["status"] != "done":
                break
            streak += 1
        level = reliability_level([r["status"] for r in runs])
        metrics = {"version": sk["version"], "counted_runs": n, "done": done,
                   "failed": n - done, "success_rate": _rate(done, n),
                   "step_accuracy": _rate(steps_ok, steps_all),
                   "success_streak": streak, "reliability": level}
        ev = [_ev("skill_run_log", [r["id"] for r in runs])]
        reasons = []
        if n == 0:
            status = "no_data"
            reasons.append("لا تشغيل محسوب لهذا الإصدار بعد")
        elif n < MIN_RUNS:
            status = "insufficient"
            reasons.append(f"{n} تشغيل فقط؛ الحد الأدنى للحكم {MIN_RUNS}")
        elif level == "unreliable":
            status = "poor"
            reasons.append("مستوى الموثوقية unreliable من السجل")
        elif level == "unstable":
            status = "weak"
            reasons.append("مستوى الموثوقية unstable من السجل")
        else:
            status = "ok"
        if status in ("poor", "weak"):
            reasons.append(f"نجح {done} من {n} تشغيلاً محسوباً")
        return {"skill_id": sk["id"], "name": sk["name"], "status": status,
                "metrics": metrics, "reasons": reasons, "evidence": ev}

    # ------------------------------------------------------------ 3. معرفة
    def evaluate_knowledge(self, owner_id: str,
                           now: float | None = None) -> list[dict]:
        """عناصر المعرفة القديمة والمتعارضة وضعيفة الثقة. لا حذف ولا حل."""
        owner_id = self.store._validate_owner_id(owner_id)
        now = time.time() if now is None else float(now)
        out = []
        for row in self._rows(
                "SELECT * FROM task_knowledge WHERE owner_id = ? AND status "
                "!= 'superseded' ORDER BY id LIMIT ?", owner_id, ITEM_SCAN):
            sources = self._rows(
                "SELECT id, source_id FROM task_knowledge_sources WHERE "
                "owner_id = ? AND item_id = ?", owner_id, row["id"])
            conflicts = self._rows(
                "SELECT id FROM task_knowledge_updates WHERE owner_id = ? "
                "AND kind = 'conflict' AND resolution = 'open' AND "
                "(item_id = ? OR other_item_id = ?)", owner_id, row["id"],
                row["id"])
            age_days = round((now - row["last_source_date"]) / 86400, 1)
            flags = []
            if not sources:
                flags.append("no_source")
            if age_days > STALE_DAYS:
                flags.append("stale")
            if row["status"] == "disputed" or conflicts:
                flags.append("conflicting")
            if row["confidence"] < MIN_SUGGEST_CONFIDENCE:
                flags.append("low_confidence")
            if len(sources) == 1:
                flags.append("single_source")
            reasons = {
                "no_source": "لا مصدر مسجَّل: مشكلة سلامة بيانات لا حكم على "
                             "صحة المعلومة",
                "stale": f"آخر مصدر قبل {age_days} يوماً (الحد {STALE_DAYS})",
                "conflicting": "متنازَع عليه أو له تعارض مفتوح",
                "low_confidence": f"الثقة {row['confidence']} دون "
                                  f"{MIN_SUGGEST_CONFIDENCE}",
                "single_source": "مصدر مهمة واحدة فقط"}
            problems = [f for f in flags if f != "single_source"]
            if "no_source" in flags:
                status = "no_data"
            elif problems:
                status = "poor" if "conflicting" in flags else "weak"
            elif "single_source" in flags:
                status = "insufficient"
            else:
                status = "ok"
            out.append({
                "item_id": row["id"], "kind": row["kind"],
                "statement": sanitize_secrets(row["statement"])[:200],
                "status": status, "flags": flags,
                "metrics": {"confidence": row["confidence"],
                            "age_days": age_days,
                            "sources": len(sources),
                            "open_conflicts": len(conflicts)},
                "reasons": [reasons[f] for f in flags],
                "evidence": [_ev("task_knowledge", [row["id"]]),
                             _ev("task_knowledge_sources",
                                 [s["id"] for s in sources]),
                             _ev("task_knowledge_updates",
                                 [c["id"] for c in conflicts])]})
        return out

    # ------------------------------------------------------------ 4. تراجع
    @staticmethod
    def _compare(outcomes: list[str]) -> dict:
        """يقارن آخر النتائج بما قبلها. أقل من الحدين = insufficient_data."""
        recent = outcomes[-RECENT_RUNS:]
        base = outcomes[:-RECENT_RUNS][-BASELINE_RUNS:]
        info = {"recent_n": len(recent), "baseline_n": len(base),
                "recent_rate": _rate(sum(o == "done" for o in recent),
                                     len(recent)),
                "baseline_rate": _rate(sum(o == "done" for o in base),
                                       len(base)),
                "recent_level": reliability_level(recent) if recent
                else "untested",
                "baseline_level": reliability_level(base) if base
                else "untested"}
        if not outcomes:  # لا سجل أصلاً: غياب بيانات لا نقص أدلة
            return {**info, "status": "no_data"}
        if len(recent) < MIN_RECENT or len(base) < MIN_BASELINE:
            return {**info, "status": "insufficient_data"}
        drop = info["baseline_rate"] - info["recent_rate"]
        level_fell = (LEVEL_RANK[info["recent_level"]]
                      < LEVEL_RANK[info["baseline_level"]]
                      and LEVEL_RANK[info["baseline_level"]] >= 3)
        info["drop"] = round(drop, 3)
        info["status"] = ("regressed" if drop >= DROP or level_fell
                          else "stable")
        return info

    def detect_regressions(self, owner_id: str,
                           tasks: dict | None = None) -> dict:
        """تراجع موثوقية المهارات وجودة التخطيط. قراءة فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        skills = []
        for item in self.store.list_skills(owner_id, SKILL_SCAN):
            runs = self._counted_runs(owner_id, item["id"])
            if not runs:
                continue
            cmp_ = self._compare([r["status"] for r in runs])
            recent = runs[-RECENT_RUNS:]
            skills.append({
                "skill_id": item["id"], "name": item["name"], **cmp_,
                "versions_recent": sorted({r["skill_version"]
                                           for r in recent}),
                "evidence": [_ev("skill_run_log",
                                 [r["id"] for r in runs[-(RECENT_RUNS
                                                          + BASELINE_RUNS):]])]})
        tasks = tasks or self.evaluate_tasks(owner_id)
        # الأقدم أولاً ثم المقارنة؛ unverified لا تدخل (لا دليل)
        judged = [p for p in reversed(tasks["plans"])
                  if p["result"] != "unverified"]
        plan_outcomes = ["done" if p["result"] == "satisfied" else "failed"
                         for p in judged]
        planning = {**self._compare(plan_outcomes),
                    "metric": "الخطط المحقِّقة لشروطها",
                    "evidence": [_ev("composite_plans",
                                     [p["plan_id"] for p in judged])]}
        attempts = self._rows(
            "SELECT d.id AS id, COUNT(a.id) AS n FROM brain_decisions d "
            "JOIN brain_attempts a ON a.decision_id = d.id WHERE "
            "d.owner_id = ? AND d.status IN ('done','failed','exhausted') "
            "GROUP BY d.id ORDER BY d.id", owner_id)
        # قرار بمحاولة واحدة = لم يحتج تكيّفاً؛ أكثر = احتاج
        decisions = {**self._compare(["done" if r["n"] == 1 else "failed"
                                      for r in attempts]),
                     "metric": "قرارات أنجزت بمحاولة واحدة",
                     "evidence": [_ev("brain_decisions",
                                      [r["id"] for r in attempts])]}
        return {"skills": skills, "planning": planning,
                "decisions": decisions}

    # ------------------------------------------------------------ تقييم كامل
    def evaluate(self, owner_id: str, now: float | None = None) -> dict:
        """المراحل 1 إلى 4 وحفظ التقييم ونتائجه وأدلتها. لا يعدّل شيئاً آخر."""
        owner_id = self.store._validate_owner_id(owner_id)
        tasks = self.evaluate_tasks(owner_id)
        skills = self.evaluate_skills(owner_id)
        knowledge = self.evaluate_knowledge(owner_id, now)
        regress = self.detect_regressions(owner_id, tasks)
        rows = []
        for p in tasks["plans"]:
            status = {"satisfied": "ok", "partially_satisfied": "weak",
                      "not_satisfied": "poor",
                      "unverified": "no_data"}[p["result"]]
            rows.append(("task_result", "plan", p["plan_id"], status,
                         {"result": p["result"],
                          "completion": p["completion"],
                          "apparent_success": p["apparent_success"],
                          "criteria": p["criteria"]},
                         [c["note"] for c in p["criteria"]
                          if c["result"] != "met"], p["evidence"]))
        for s in skills:
            rows.append(("skill", "skill", s["skill_id"], s["status"],
                         s["metrics"], s["reasons"], s["evidence"]))
        for k in knowledge:
            rows.append(("knowledge", "knowledge", k["item_id"], k["status"],
                         {**k["metrics"], "flags": k["flags"]},
                         k["reasons"], k["evidence"]))
        for s in regress["skills"]:
            st = {"regressed": "poor", "stable": "ok",
                  "insufficient_data": "insufficient",
                  "no_data": "no_data"}[s["status"]]
            rows.append(("regression", "skill", s["skill_id"], st,
                         {k: v for k, v in s.items() if k not in (
                             "evidence", "skill_id", "name")},
                         ["تراجع: هبط معدل النجاح أو مستوى الموثوقية"]
                         if st == "poor" else [], s["evidence"]))
        for kind in ("planning", "decisions"):
            r = regress[kind]
            st = {"regressed": "poor", "stable": "ok",
                  "insufficient_data": "insufficient",
                  "no_data": "no_data"}[r["status"]]
            rows.append(("regression", kind, None, st,
                         {k: v for k, v in r.items() if k != "evidence"},
                         ["تراجع في " + r["metric"]] if st == "poor" else [],
                         r["evidence"]))
        counts: dict = {}
        for area, _, _, status, *_ in rows:
            counts.setdefault(area, {}).setdefault(status, 0)
            counts[area][status] += 1
        summary = {"tasks": tasks["summary"], "by_area": counts}
        thresholds = {"MIN_RUNS": MIN_RUNS, "RECENT_RUNS": RECENT_RUNS,
                      "BASELINE_RUNS": BASELINE_RUNS, "MIN_RECENT":
                      MIN_RECENT, "MIN_BASELINE": MIN_BASELINE,
                      "DROP": DROP, "STALE_DAYS": STALE_DAYS,
                      "MIN_CONFIDENCE": MIN_SUGGEST_CONFIDENCE,
                      "RELIABILITY_WINDOW": RELIABILITY_WINDOW}
        ts = time.time()
        conn = self.store._conn()
        try:
            with conn:
                eid = conn.execute(
                    "INSERT INTO quality_evaluations (owner_id, thresholds,"
                    " summary, created) VALUES (?,?,?,?)",
                    (owner_id, json.dumps(thresholds),
                     json.dumps(summary, ensure_ascii=False), ts)).lastrowid
                conn.executemany(
                    "INSERT INTO quality_findings (owner_id, evaluation_id,"
                    " area, subject_kind, subject_id, status, metrics,"
                    " reasons, evidence, created) VALUES (?,?,?,?,?,?,?,?,"
                    "?,?)",
                    [(owner_id, eid, a, sk, sid, st,
                      json.dumps(m, ensure_ascii=False),
                      json.dumps(r, ensure_ascii=False),
                      json.dumps(e), ts)
                     for a, sk, sid, st, m, r, e in rows])
        finally:
            conn.close()
        return self.get(owner_id, eid)

    # ------------------------------------------------------------ قراءة
    def get(self, owner_id: str, evaluation_id: int,
            area: str | None = None) -> dict | None:
        owner_id = self.store._validate_owner_id(owner_id)
        head = self._rows("SELECT * FROM quality_evaluations WHERE id = ? "
                          "AND owner_id = ?", int(evaluation_id), owner_id)
        if not head:
            return None
        if area is not None and area not in AREAS:
            raise ValueError("Unknown area")
        sql, args = ("SELECT * FROM quality_findings WHERE owner_id = ? AND"
                     " evaluation_id = ?"), [owner_id, int(evaluation_id)]
        if area:
            sql += " AND area = ?"
            args.append(area)
        findings = self._rows(sql + " ORDER BY id", *args)
        for f in findings:
            f["metrics"] = _json(f["metrics"], {})
            f["reasons"] = [sanitize_secrets(str(r))
                            for r in _json(f["reasons"], [])]
            f["evidence"] = _json(f["evidence"], [])
        h = head[0]
        return {"id": h["id"], "created": h["created"],
                "thresholds": _json(h["thresholds"], {}),
                "summary": _json(h["summary"], {}), "findings": findings,
                "modified_anything": False}

    def list(self, owner_id: str, limit: int = 20) -> list[dict]:
        owner_id = self.store._validate_owner_id(owner_id)
        limit = max(1, min(int(limit), LIST_LIMIT))
        return [{"id": r["id"], "created": r["created"],
                 "summary": _json(r["summary"], {})} for r in self._rows(
            "SELECT id, summary, created FROM quality_evaluations WHERE "
            "owner_id = ? ORDER BY id DESC LIMIT ?", owner_id, limit)]

    # ------------------------------------------------------------ 5. تغذية
    @staticmethod
    def _fp(*parts) -> str:
        return hashlib.sha256("|".join(map(str, parts)).encode()).hexdigest()[
            :32]

    def feed(self, owner_id: str, evaluation_id: int) -> dict:
        """يرسل نتائج تقييم محفوظ إلى التعلّم: مقترحات مهارات غير نشطة عبر
        `SkillLearning.propose` ومقترحات مراجعة غير نشطة لبقية الأمور. لا شيء
        يُفعَّل أو يُعدَّل. اقتراح مرفوض لا يُعاد، والمعلَّق يُحدَّث دليله."""
        owner_id = self.store._validate_owner_id(owner_id)
        ev = self.get(owner_id, evaluation_id)
        if ev is None:
            raise KeyError("Evaluation not found")
        cands: list[dict] = []
        handoffs: list[dict] = []
        regressed = {f["subject_id"] for f in ev["findings"]
                     if f["area"] == "regression"
                     and f["subject_kind"] == "skill"
                     and f["status"] == "poor"}
        for f in ev["findings"]:
            sid = f["subject_id"]
            if f["area"] == "skill" and (f["status"] in ("weak", "poor")
                                         or sid in regressed):
                proposals = self.learning.propose(owner_id, sid)
                if proposals:
                    handoffs.append({"skill_id": sid, "proposal_ids":
                                     [p["id"] for p in proposals]})
                    continue  # عالجها محرك التعلّم بقواعده: لا اقتراح مكرر
                why = ["مهارة " + ("متراجعة" if sid in regressed
                                    else "ضعيفة") + " ولا فرصة تحسين آلية "
                       "في محرك التعلّم؛ تحتاج مراجعة يدوية"]
                cands.append(self._cand(
                    "review_skill", "skill", sid, f"review_skill:{sid}",
                    f"مراجعة المهارة #{sid}", why + f["reasons"], f, ev))
            elif f["area"] == "knowledge" and f["status"] in (
                    "weak", "poor"):
                kinds = f["metrics"].get("flags", [])
                key = "review_knowledge:%s:%s" % (sid, ",".join(sorted(
                    k for k in kinds if k != "single_source")))
                cands.append(self._cand(
                    "review_knowledge", "knowledge", sid, key,
                    f"مراجعة عنصر المعرفة #{sid}",
                    f["reasons"] + ["لا يُحذف ولا يُعدَّل آلياً؛ التعارض يُحل "
                                    "بقرار صريح عبر مسار B100"], f, ev))
            elif f["area"] == "regression" and f["subject_kind"] in (
                    "planning", "decisions") and f["status"] == "poor":
                cands.append(self._cand(
                    "review_planning", f["subject_kind"], None,
                    f"review_planning:{f['subject_kind']}",
                    "مراجعة جودة التخطيط", f["reasons"], f, ev))
            elif f["area"] == "task_result" and f["metrics"].get(
                    "apparent_success"):
                cands.append(self._cand(
                    "review_task_result", "plan", sid,
                    f"review_task_result:{sid}",
                    f"نجاح ظاهري في الخطة #{sid}",
                    ["اكتملت دون خطأ لكن شروط هدفها لم تتحقق كلها أو بلا "
                     "دليل"] + f["reasons"], f, ev))
        created, updated, suppressed = [], [], []
        now = time.time()
        conn = self.store._conn()
        try:
            with conn:
                for c in cands:
                    fp = self._fp(owner_id, c["fingerprint_key"])
                    row = conn.execute(
                        "SELECT id, status FROM quality_suggestions WHERE "
                        "owner_id = ? AND fingerprint = ?",
                        (owner_id, fp)).fetchone()
                    if row is None:
                        n = conn.execute(
                            "INSERT INTO quality_suggestions (owner_id, "
                            "fingerprint, kind, target_kind, target_id, "
                            "title, rationale, evidence, evaluation_id, "
                            "created, updated) VALUES (?,?,?,?,?,?,?,?,?,?,"
                            "?)", (owner_id, fp, c["kind"],
                                   c["target_kind"], c["target_id"],
                                   c["title"], c["rationale"],
                                   json.dumps(c["evidence"]),
                                   int(evaluation_id), now,
                                   now)).lastrowid
                        created.append(n)
                    elif row["status"] == "pending":
                        conn.execute(
                            "UPDATE quality_suggestions SET evidence = ?, "
                            "evaluation_id = ?, updated = ? WHERE id = ?",
                            (json.dumps(c["evidence"]), int(evaluation_id),
                             now, row["id"]))
                        updated.append(row["id"])
                    else:
                        suppressed.append({"id": row["id"],
                                           "status": row["status"]})
        finally:
            conn.close()
        return {"evaluation_id": int(evaluation_id), "created": created,
                "updated": updated, "suppressed": suppressed,
                "learning_handoffs": handoffs, "activated": False,
                "suggestions": self.suggestions(owner_id, "pending")}

    @staticmethod
    def _cand(kind, target_kind, target_id, key, title, reasons, finding,
              ev) -> dict:
        return {"kind": kind, "target_kind": target_kind,
                "target_id": target_id, "fingerprint_key": key,
                "title": title,
                "rationale": "؛ ".join(dict.fromkeys(
                    sanitize_secrets(str(r)) for r in reasons if r))[:600],
                "evidence": {"evaluation_id": ev["id"],
                             "finding_id": finding["id"],
                             "status": finding["status"],
                             "metrics": finding["metrics"],
                             "sources": finding["evidence"]}}

    # ------------------------------------------------------------ مراجعة
    @staticmethod
    def _public(row: dict) -> dict:
        return {**row, "evidence": _json(row["evidence"], {}),
                "handoff": _json(row["handoff"], {}),
                "active": False}

    def suggestions(self, owner_id: str, status: str | None = None,
                    limit: int = 50) -> list[dict]:
        owner_id = self.store._validate_owner_id(owner_id)
        limit = max(1, min(int(limit), LIST_LIMIT))
        sql, args = "SELECT * FROM quality_suggestions WHERE owner_id = ?", [
            owner_id]
        if status:
            if status not in SUGGESTION_STATUSES:
                raise ValueError("Unknown status")
            sql += " AND status = ?"
            args.append(status)
        return [self._public(r) for r in self._rows(
            sql + " ORDER BY id DESC LIMIT ?", *args, limit)]

    def review(self, owner_id: str, suggestion_id: int, decision: str,
               note: str = "") -> dict:
        """قرار المراجعة: accepted (إقرار بالاطلاع فقط) أو rejected أو
        dismissed. لا يغيّر أي مهارة أو معرفة، ولا يُفعّل شيئاً."""
        owner_id = self.store._validate_owner_id(owner_id)
        if decision not in ("accepted", "rejected", "dismissed"):
            raise ValueError("decision must be accepted, rejected or "
                             "dismissed")
        rows = self._rows("SELECT * FROM quality_suggestions WHERE id = ? "
                          "AND owner_id = ?", int(suggestion_id), owner_id)
        if not rows:
            raise KeyError("Suggestion not found")
        if rows[0]["status"] != "pending":
            raise ValueError(f"Already {rows[0]['status']}")
        now = time.time()
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "UPDATE quality_suggestions SET status = ?, "
                    "decision_note = ?, updated = ?, decided = ? WHERE id ="
                    " ? AND owner_id = ? AND status = 'pending'",
                    (decision, sanitize_secrets(note)[:300], now, now,
                     int(suggestion_id), owner_id))
        finally:
            conn.close()
        return self._public(self._rows(
            "SELECT * FROM quality_suggestions WHERE id = ?",
            int(suggestion_id))[0])
