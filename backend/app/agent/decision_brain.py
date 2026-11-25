"""عقل القرار: من الهدف إلى اختيار مسار تنفيذ والتكيّف معه (B101).

طبقة قرار **فوق** ما هو موجود، لا تنفيذ فيها ولا مخزن مهارات أو ذاكرة موازٍ:

* الاختيار من المهارات: `SkillSelector` (B84)، ومن الإجراءات: `ProcedureLibrary`
  (B97)، وتركيب المهام الفرعية والتنفيذ والموافقات: `CompositePlanner` (B98)
  و`SkillRunner`، والمعرفة: `TaskKnowledge` (B100)، والإخفاقات: `FailureLog`.
* التنفيذ الفعلي لا يتم إلا عبر الخطة المركّبة وبنقاط الموافقة الموجودة
  (`/composite-plans/{id}/approve` ثم `advance` و`/skill-runs/{id}/confirm`).
  هذا الملف ينشئ على الأكثر **مسودة** خطة غير نشطة؛ لا يوافق عليها ولا يشغّلها.
* جدولان فقط (CREATE TABLE IF NOT EXISTS): `brain_decisions` (القرار وتحليله
  وقدراته ومساراته) و`brain_attempts` (محاولة لكل مسار، إلحاق فقط تقريباً: تتغير
  حالتها وسببها فقط). لا يُحذف منهما شيء ولا يُلمس أي جدول آخر.

المراحل الخمس:

1. **تحليل الهدف** (`analyze_goal`): الهدف، والمهام الفرعية (من المخطِّط)، وشروط
   نجاح قابلة للتحقق كلٌّ منها يسمّي مصدر الدليل (حالة المهمة الفرعية، سجل
   تشغيل المهارة)، وهل في الهدف ما يشير إلى عملية حساسة أو إلى حاجة للإنترنت.
   قواعد ثابتة بلا نموذج.
2. **تقييم القدرات** (`assess_capabilities`): الأدوات المسجّلة الآن مصنّفة
   (محلية/شبكية، قراءة/تنفيذ)، والمهارات والإجراءات والمعرفة والإخفاقات
   السابقة المناسبة. الأدوات الشبكية (GitHub وRender وما ليس محلياً) تُعدّ
   **تحتاج اتصالاً**؛ ولا يُفترض أنها تعمل: إن لم يُوجد منها شيء مسجَّل فيُسجَّل
   «يحتاج اتصالاً» كفجوة ولا يُخترع بديل.
3. **توليد البدائل** (`generate_alternatives`): مسارات من المتاح فعلاً فقط:
   `skill` (مهارة قابلة للتنفيذ) و`procedure` (إجراء اكتملت مدخلاته) و`composite`
   (مصدر لكل مهمة فرعية) و`knowledge` (إجابة من المعرفة المحلية، للأسئلة فقط)
   و`ask_user` (طلب ما ينقص، دائماً متاح وآخر الخيارات). لكل مسار عوائقه
   إن لم يكن قابلاً للتنفيذ الآن.
4. **اختيار الخطة** (`select`): تُستبعد غير القابلة للتنفيذ، ثم تُرتَّب بقواعد
   ثابتة تُعرض أرقامها كلها:
   `utility = 0.40·نجاح + 0.15·ملاءمة + 0.25·(1−مخاطرة) + 0.20·(1−كلفة)`.
   *النجاح* من سجل فعلي فقط (تشغيلات المهارة، نتائج المهام الفرعية، محاولات هذا
   العقل السابقة) بتمهيد لابلاس `(ن+1)/(ع+2)`؛ ولا سجل = `None` ويُحسب 0.5
   محايداً مع وسم `basis: none` ظاهر، لا رقماً مختلقاً. *المخاطرة*: نسبة خطوات
   التنفيذ والشبكية وإخفاقات سابقة على أدوات المسار. *الكلفة*: عدد الخطوات.
   *الوقت*: لا توجد قياسات زمنية موثوقة هنا، فيُعرض عدد الخطوات فقط
   (`measured_seconds: None`) ولا يُقدَّر بالثواني. يُكتب سبب الاختيار.
5. **التكيّف** (`observe` و`adapt` و`record_outcome`): `observe` يقرأ حالة الخطة
   المركّبة ويسجّل نجاح المحاولة أو فشلها (بسبب منقّى من الأسرار). `adapt` عند
   الفشل أو تغيّر الظروف يُعيد تقييم القدرات الآن (أدوات أُضيفت أو زالت)،
   ويستبعد المسارات التي فشلت، ولا يعيد المهام الفرعية التي نجحت، ويختار بديلاً
   ويحفظ القرار والسبب. حدّ المحاولات `MAX_ATTEMPTS`. ما يُحفظ يغذّي النجاح في
   القرارات التالية، وهو ملاحظة لا ضمان.

القيود: لا عملية حساسة دون موافقة المستخدم (ينشئ مسودة فقط والموافقة عبر
المخطِّط)، ولا تجاوز لصلاحيات الأدوات (`check_plan` مقابل السجل الحالي)، ولا كود
يُولَّد، ولا حذف، ولا بيانات نجاح وهمية.
"""
from __future__ import annotations

import json
import re
import sqlite3
import time

from app.agent.failure_log import sanitize_secrets

MAX_ATTEMPTS = 4
MAX_GOAL_CHARS = 1000
LIST_LIMIT = 50
STEP_COST_DIVISOR = 10          # الكلفة = عدد الخطوات / 10 بسقف 1
LOCAL_TOOLS = frozenset({"memory_search", "conversation_search",
                         "experience_search", "skill_search"})
W_SUCCESS, W_FIT, W_SAFETY, W_THRIFT = 0.40, 0.15, 0.25, 0.20
NEUTRAL = 0.5
DECISION_STATUSES = ("selected", "prepared", "done", "failed", "exhausted",
                     "cancelled")
ATTEMPT_STATUSES = ("selected", "prepared", "succeeded", "failed",
                    "abandoned")

_SENSITIVE = re.compile(
    r"(?<!\w)(?:delete|remove|drop|deploy|merge|push|commit|publish|pay|"
    r"transfer|restart|rollback|حذف|احذف|امسح|انشر|نشر|ادمج|دمج|ادفع|"
    r"دفع|حوّل|حول|أعد\s*تشغيل|تراجع)(?!\w)", re.IGNORECASE)
_INTERNET = re.compile(
    r"https?://|www\.|(?<!\w)(?:online|internet|web|download|api|github|"
    r"render|search the web|الإنترنت|الانترنت|أونلاين|موقع|تنزيل|حمّل|"
    r"ابحث\s*(?:في|على)\s*(?:الإنترنت|الويب|الشبكة))(?!\w)", re.IGNORECASE)
_INQUIRY = re.compile(
    r"(?<!\w)(?:what|how|why|when|who|explain|summari[sz]e|tell me|ما|ماذا|"
    r"كيف|لماذا|متى|من|اشرح|لخّص|لخص|أخبرني|اذكر)(?!\w)", re.IGNORECASE)
_ACTION = re.compile(
    r"(?<!\w)(?:create|run|start|build|fix|change|update|open|trigger|test|"
    r"أنشئ|شغّل|شغل|ابدأ|ابنِ|أصلح|غيّر|غير|حدّث|حدث|افتح|اختبر)(?!\w)",
    re.IGNORECASE)


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS brain_decisions ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "goal TEXT NOT NULL,"
        "status TEXT NOT NULL DEFAULT 'selected' CHECK(status IN "
        "('selected','prepared','done','failed','exhausted','cancelled')),"
        "analysis TEXT NOT NULL DEFAULT '{}',"
        "capabilities TEXT NOT NULL DEFAULT '{}',"
        "bindings TEXT NOT NULL DEFAULT '{}',"
        "current_key TEXT,"
        "created REAL NOT NULL,"
        "updated REAL NOT NULL)"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS brain_attempts ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "decision_id INTEGER NOT NULL,"
        "seq INTEGER NOT NULL,"
        "path_key TEXT NOT NULL,"
        "kind TEXT NOT NULL,"
        "ref TEXT NOT NULL DEFAULT '{}',"
        "alternatives TEXT NOT NULL DEFAULT '[]',"
        "rationale TEXT NOT NULL DEFAULT '',"
        "changes TEXT NOT NULL DEFAULT '{}',"
        "plan_id INTEGER,"
        "status TEXT NOT NULL DEFAULT 'selected' CHECK(status IN "
        "('selected','prepared','succeeded','failed','abandoned')),"
        "reason TEXT NOT NULL DEFAULT '',"
        "created REAL NOT NULL,"
        "updated REAL NOT NULL,"
        "UNIQUE(decision_id, seq))"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_brain_attempts_path "
        "ON brain_attempts(owner_id, path_key, status)"
    )


def _mem():
    """استيراد متأخر: `memory` نفسه يستورد هذا الملف."""
    from app.agent import memory
    return memory


def _json(text, default):
    try:
        return json.loads(text) if text else default
    except (TypeError, ValueError):
        return default


def _smooth(ok: int, n: int) -> float | None:
    """نسبة النجاح بتمهيد لابلاس؛ `None` إن لا سجل إطلاقاً (لا رقم مختلق)."""
    return round((ok + 1) / (n + 2), 3) if n else None


class DecisionBrain:
    def __init__(self, store, runner, planner=None) -> None:
        from app.agent.composite_planner import CompositePlanner
        from app.agent.failure_log import FailureLog
        from app.agent.skill_quality import SkillQuality
        from app.agent.task_knowledge import TaskKnowledge

        self.store = store
        self.runner = runner
        self.registry = runner.registry
        self.planner = planner or CompositePlanner(store, runner)
        self.knowledge = TaskKnowledge(store, self.registry,
                                       self.planner.library)
        self.failures = FailureLog(store)
        self.quality = SkillQuality(store)

    # ------------------------------------------------------------ مساعدات
    def _rows(self, sql: str, *args) -> list[dict]:
        conn = self.store._conn()
        try:
            return [dict(r) for r in conn.execute(sql, args).fetchall()]
        finally:
            conn.close()

    def _tool_names(self) -> list[str]:
        return sorted(self.registry.names())

    def _summary(self, steps: list) -> dict:
        """ملخص مسار من خطواته: عدد الخطوات وما يحتاج موافقة وما هو شبكي."""
        names, execute, network = [], 0, 0
        for s in steps:
            tool = self.registry.get(s.get("tool")) if isinstance(
                s, dict) else None
            if tool is None:
                continue
            names.append(tool.name)
            execute += tool.needs_confirmation
            network += tool.name not in LOCAL_TOOLS
        return {"steps": len(steps), "tools": sorted(set(names)),
                "approval_steps": execute, "network_steps": network}

    # ------------------------------------------------------------ 1. تحليل
    def analyze_goal(self, owner_id: str, goal: str,
                     subtasks: list | None = None) -> dict:
        """الهدف وشروط نجاحه القابلة للتحقق. قراءة فقط، بلا نموذج."""
        owner_id = self.store._validate_owner_id(owner_id)
        info = self.planner.analyze(owner_id, goal, subtasks)
        text = info["goal"]
        sensitive = sorted({m.group(0).lower()
                            for m in _SENSITIVE.finditer(text)})
        internet = sorted({m.group(0).lower()
                           for m in _INTERNET.finditer(text)})
        inquiry = bool(_INQUIRY.search(text)) and not _ACTION.search(text) \
            and not sensitive
        criteria = [{
            "id": f"sub{s['index']}",
            "text": f"المهمة الفرعية {s['index']} تنتهي بالحالة done",
            "evidence": {"source": "composite_subtasks.status",
                         "expect": "done"}} for s in info["subtasks"]]
        criteria.append({
            "id": "approvals",
            "text": "لا خطوة تغيّر شيئاً تُنفَّذ دون موافقة المستخدم الصريحة",
            "evidence": {"source": "skill run steps with level execute",
                         "expect": "كل خطوة تنفيذ سبقتها موافقة"}})
        if inquiry:
            criteria.append({
                "id": "grounded",
                "text": "الجواب من مصدر محلي مسجَّل ويُذكر مصدره، ولا يُنفَّذ شيء",
                "evidence": {"source": "task_knowledge / memory",
                             "expect": "عنصر معرفة واحد على الأقل"}})
        return {"goal": text, "kind": "inquiry" if inquiry else "action",
                "subtasks": info["subtasks"], "explicit": info["explicit"],
                "success_criteria": criteria,
                "sensitive_terms": sensitive,
                "needs_internet": bool(internet),
                "internet_terms": internet, "executed": False}

    # ------------------------------------------------------------ 2. قدرات
    def assess_capabilities(self, owner_id: str, goal: str,
                            analysis: dict | None = None) -> dict:
        """ما هو متاح محلياً الآن وما يحتاج اتصالاً. قراءة فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        analysis = analysis or self.analyze_goal(owner_id, goal)
        groups = {"local_read": [], "local_execute": [],
                  "network_read": [], "network_execute": []}
        for name in self._tool_names():
            tool = self.registry.get(name)
            scope = "local" if name in LOCAL_TOOLS else "network"
            groups[f"{scope}_{'execute' if tool.needs_confirmation else 'read'}"
                   ].append(name)
        gaps = []
        network = groups["network_read"] + groups["network_execute"]
        if analysis["needs_internet"] and not network:
            gaps.append({
                "kind": "requires_internet",
                "detail": "الهدف يشير إلى الإنترنت أو خدمة خارجية ولا توجد "
                          "أداة شبكية مسجّلة الآن؛ لا يُنفَّذ هذا الجزء "
                          "محلياً ولا يُفترض وجود أداة.",
                "terms": analysis["internet_terms"]})
        try:
            skills = self.planner.selector.select(owner_id, goal, limit=3)
        except ValueError:
            skills = {"status": "no_match", "selected": None,
                      "alternatives": []}
        try:
            procs = self.planner.library.retrieve(owner_id, goal, limit=3)
        except ValueError:
            procs = {"procedures": []}
        try:
            know = self.knowledge.retrieve(owner_id, goal, limit=3,
                                           with_procedures=False)
        except ValueError:
            know = {"status": "no_match", "knowledge": []}
        try:
            fails = self.failures.similar(owner_id, goal=goal, limit=3)
        except Exception:  # noqa: BLE001 - معلومة فقط
            fails = []
        return {
            "tools": groups, "tool_names": self._tool_names(),
            "network_tools_registered": bool(network),
            "network_note": "الأدوات الشبكية مسجّلة لا مضمونة العمل: قد "
                            "تفشل عند انقطاع الاتصال، ويعالج `adapt` ذلك.",
            "skills": [x for x in [skills.get("selected")]
                       + list(skills.get("alternatives") or []) if x],
            "procedures": procs.get("procedures", []),
            "knowledge": know.get("knowledge", []),
            "similar_failures": fails, "gaps": gaps}

    # ------------------------------------------------------------ 3. بدائل
    def _skill_evidence(self, owner_id: str, skill_id: int,
                        version: int | None) -> tuple[int, int]:
        rows = self.quality.runs(owner_id, skill_id, limit=20,
                                 version=version)
        counted = [r["status"] for r in rows if r["status"] != "stopped"]
        return sum(s == "done" for s in counted), len(counted)

    def _own_evidence(self, owner_id: str, key: str) -> tuple[int, int]:
        rows = self._rows(
            "SELECT status FROM brain_attempts WHERE owner_id = ? AND "
            "path_key = ? AND status IN ('succeeded','failed')",
            owner_id, key)
        return sum(r["status"] == "succeeded" for r in rows), len(rows)

    def _path(self, owner_id: str, kind: str, key: str, ref: dict,
              steps: list | None, fit: float, evidence: tuple[int, int],
              fail_tools: set, blockers: list[str]) -> dict:
        from app.agent.skill_runner import SkillPlanError, check_plan

        feasible = steps is not None and not blockers
        summary = self._summary(steps or [])
        if feasible:
            try:
                check_plan(steps, self.registry)
            except SkillPlanError as exc:
                feasible, blockers = False, blockers + exc.problems[:3]
        own = self._own_evidence(owner_id, key)
        ok, n = evidence[0] + own[0], evidence[1] + own[1]
        success = _smooth(ok, n)
        n_steps = max(summary["steps"], 1)
        hits = len(fail_tools & set(summary["tools"]))
        risk = min(1.0, 0.5 * summary["approval_steps"] / n_steps
                   + 0.2 * summary["network_steps"] / n_steps
                   + 0.3 * min(1.0, hits / 3))
        cost = min(1.0, summary["steps"] / STEP_COST_DIVISOR)
        return {
            "key": key, "kind": kind, "ref": ref, "feasible": feasible,
            "blockers": blockers, "steps": steps or [], "summary": summary,
            "success": {"rate": success, "evidence_runs": n,
                        "basis": "recorded" if n else "none"},
            "fit": round(fit, 3), "risk": round(risk, 3),
            "cost": round(cost, 3),
            "time": {"measured_seconds": None, "steps": summary["steps"],
                     "basis": "steps_only"},
            "past_failures_on_tools": hits}

    def generate_alternatives(self, owner_id: str, goal: str, analysis: dict,
                              caps: dict, bindings: dict | None = None,
                              exclude: set | None = None) -> list[dict]:
        """مسارات من المتاح فعلاً فقط. قراءة فقط ولا شيء يُحفظ."""
        owner_id = self.store._validate_owner_id(owner_id)
        bindings = bindings or {}
        fail_tools = {f.get("tool") for f in caps["similar_failures"]
                      if f.get("tool")}
        paths: list[dict] = []
        sub = {"goal": goal, "bindings": bindings, "pin": {}}
        for kind, sid, score, steps, missing, ver in \
                self.planner._candidates(owner_id, sub, goal):
            ev = (self._skill_evidence(owner_id, sid, ver) if kind == "skill"
                  else (0, 0))
            paths.append(self._path(
                owner_id, kind, f"{kind}:{sid}",
                {"id": sid, "version": ver}, steps, float(score), ev,
                fail_tools,
                [f"ينقص مدخل: {m}" for m in missing] if steps is None
                else []))
        subs = analysis["subtasks"]
        if len(subs) > 1:  # مع مهمة واحدة لا فرق عن المسار الفردي
            chosen = [self.planner._choose(owner_id, s, goal) for s in subs]
            ok = all(c["source_kind"] != "none" for c in chosen)
            steps = [st for c in chosen for st in c["steps"]]
            key = "composite:" + "+".join(
                f"{c['source_kind']}{c['source_id']}" for c in chosen)
            fits = [c["selection"].get("score", 0.0) for c in chosen
                    if c["source_kind"] != "none"]
            ev = (0, 0)
            paths.append(self._path(
                owner_id, "composite", key,
                {"sources": [{"kind": c["source_kind"],
                              "id": c["source_id"]} for c in chosen]},
                steps if ok else None,
                sum(fits) / len(fits) if fits else 0.0, ev, fail_tools,
                [] if ok else ["مهمة فرعية بلا مصدر مناسب"]))
        if analysis["kind"] == "inquiry" and caps["knowledge"]:
            top = max(k.get("score", 0.0) for k in caps["knowledge"])
            p = self._path(owner_id, "knowledge", "knowledge",
                           {"items": [k.get("id") for k in
                                      caps["knowledge"]]},
                           [], float(top), (0, 0), set(), [])
            p["feasible"], p["cost"], p["risk"] = True, 0.05, 0.0
            paths.append(p)
        missing = sorted({b for p in paths for b in p["blockers"]})
        paths.append({
            "key": "ask_user", "kind": "ask_user", "ref": {},
            "feasible": True, "blockers": [], "steps": [],
            "summary": {"steps": 0, "tools": [], "approval_steps": 0,
                        "network_steps": 0},
            "success": {"rate": None, "evidence_runs": 0, "basis": "none"},
            "fit": 0.0, "risk": 0.0, "cost": 0.0,
            "time": {"measured_seconds": None, "steps": 0,
                     "basis": "steps_only"},
            "past_failures_on_tools": 0,
            "ask": {"missing": missing, "gaps": caps["gaps"]}})
        for p in paths:
            if exclude and p["key"] in exclude:
                p["feasible"] = False
                p["blockers"] = p["blockers"] + ["فشل سابقاً في هذا القرار"]
        return paths

    # ------------------------------------------------------------ 4. اختيار
    @staticmethod
    def _utility(p: dict) -> float:
        s = p["success"]["rate"]
        s = NEUTRAL if s is None else s
        return round(W_SUCCESS * s + W_FIT * p["fit"]
                     + W_SAFETY * (1 - p["risk"])
                     + W_THRIFT * (1 - p["cost"]), 3)

    def select(self, paths: list[dict]) -> dict:
        """يرتّب القابلة للتنفيذ ويختار الأعلى، ويكتب سبب الاختيار."""
        for p in paths:
            p["utility"] = self._utility(p)
        acting = [p for p in paths if p["feasible"]
                  and p["kind"] != "ask_user"]
        acting.sort(key=lambda p: (p["utility"], p["success"]["evidence_runs"],
                                   -p["summary"]["steps"]), reverse=True)
        ask = next(p for p in paths if p["kind"] == "ask_user")
        chosen = acting[0] if acting else ask
        why = self._explain(chosen, acting[1:2], not acting)
        return {"selected": chosen, "ranking": [
            {"key": p["key"], "kind": p["kind"], "utility": p["utility"]}
            for p in acting] + [{"key": "ask_user", "kind": "ask_user",
                                 "utility": ask["utility"]}],
                "rationale": why}

    @staticmethod
    def _explain(chosen: dict, runner_up: list, fallback: bool) -> str:
        if fallback:
            return ("لا مسار قابل للتنفيذ الآن بالمتاح محلياً؛ يُطلب من "
                    "المستخدم ما ينقص بدل افتراض أداة أو نجاح.")
        s = chosen["success"]
        basis = (f"نجاح مسجَّل {s['rate']} من {s['evidence_runs']} تشغيل"
                 if s["basis"] == "recorded"
                 else "لا سجل نجاح سابق (حُسب محايداً 0.5، وليس دليلاً)")
        text = (f"اختير «{chosen['key']}» بدرجة {chosen['utility']}: {basis}؛ "
                f"ملاءمة {chosen['fit']}، مخاطرة {chosen['risk']}، "
                f"كلفة {chosen['cost']} ({chosen['summary']['steps']} خطوة، "
                f"{chosen['summary']['approval_steps']} تحتاج موافقة).")
        if runner_up:
            r = runner_up[0]
            text += (f" أقرب بديل «{r['key']}» بدرجة {r['utility']}.")
        return text

    # ------------------------------------------------------------ قرار
    def decide(self, owner_id: str, goal: str, bindings: dict | None = None,
               subtasks: list | None = None) -> dict:
        """المراحل 1 إلى 4 ثم حفظ القرار ومحاولته الأولى. لا شيء يُنفَّذ."""
        owner_id = self.store._validate_owner_id(owner_id)
        if bindings is not None and not isinstance(bindings, dict):
            raise ValueError("bindings must be an object")
        analysis = self.analyze_goal(owner_id, goal, subtasks)
        caps = self.assess_capabilities(owner_id, analysis["goal"], analysis)
        paths = self.generate_alternatives(owner_id, analysis["goal"],
                                           analysis, caps, bindings)
        choice = self.select(paths)
        now = time.time()
        conn = self.store._conn()
        try:
            with conn:
                did = conn.execute(
                    "INSERT INTO brain_decisions (owner_id, goal, analysis,"
                    " capabilities, bindings, current_key, created, updated)"
                    " VALUES (?,?,?,?,?,?,?,?)",
                    (owner_id, sanitize_secrets(analysis["goal"]),
                     json.dumps(analysis, ensure_ascii=False),
                     json.dumps(self._snapshot(caps), ensure_ascii=False),
                     json.dumps(bindings or {}, ensure_ascii=False),
                     choice["selected"]["key"], now, now)).lastrowid
                self._add_attempt(conn, owner_id, did, 1, choice, paths, {},
                                  now)
        finally:
            conn.close()
        return self.get(owner_id, did)

    @staticmethod
    def _snapshot(caps: dict) -> dict:
        """ما يُحفظ من القدرات: أسماء الأدوات والفجوات (لمقارنة التغيّر)."""
        return {"tool_names": caps["tool_names"], "gaps": caps["gaps"],
                "network_tools_registered": caps["network_tools_registered"]}

    @staticmethod
    def _add_attempt(conn, owner_id, did, seq, choice, paths, changes, now):
        sel = choice["selected"]
        brief = [{"key": p["key"], "kind": p["kind"],
                  "feasible": p["feasible"], "blockers": p["blockers"][:3],
                  "utility": p["utility"], "success": p["success"],
                  "risk": p["risk"], "cost": p["cost"], "fit": p["fit"],
                  "time": p["time"]} for p in paths]
        conn.execute(
            "INSERT INTO brain_attempts (owner_id, decision_id, seq, "
            "path_key, kind, ref, alternatives, rationale, changes, created,"
            " updated) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
            (owner_id, did, seq, sel["key"], sel["kind"],
             json.dumps({**sel["ref"], "ask": sel.get("ask")},
                        ensure_ascii=False),
             json.dumps(brief, ensure_ascii=False), choice["rationale"],
             json.dumps(changes, ensure_ascii=False), now, now))

    # ------------------------------------------------------------ قراءة
    def get(self, owner_id: str, decision_id: int) -> dict | None:
        owner_id = self.store._validate_owner_id(owner_id)
        rows = self._rows("SELECT * FROM brain_decisions WHERE id = ? AND "
                          "owner_id = ?", int(decision_id), owner_id)
        if not rows:
            return None
        d = rows[0]
        for k, default in (("analysis", {}), ("capabilities", {}),
                           ("bindings", {})):
            d[k] = _json(d[k], default)
        attempts = self._attempts(owner_id, d["id"])
        return {**d, "attempts": attempts,
                "current": attempts[-1] if attempts else None,
                "executed": False}

    def _attempts(self, owner_id: str, did: int) -> list[dict]:
        out = []
        for a in self._rows("SELECT * FROM brain_attempts WHERE owner_id = ?"
                            " AND decision_id = ? ORDER BY seq", owner_id,
                            did):
            for k, default in (("ref", {}), ("alternatives", []),
                               ("changes", {})):
                a[k] = _json(a[k], default)
            a["reason"] = sanitize_secrets(a["reason"])
            out.append(a)
        return out

    def list(self, owner_id: str, status: str | None = None,
             limit: int = 20) -> list[dict]:
        owner_id = self.store._validate_owner_id(owner_id)
        limit = max(1, min(int(limit), LIST_LIMIT))
        sql, args = "SELECT id, goal, status, current_key, created FROM " \
                    "brain_decisions WHERE owner_id = ?", [owner_id]
        if status:
            if status not in DECISION_STATUSES:
                raise ValueError("Unknown status")
            sql += " AND status = ?"
            args.append(status)
        return self._rows(sql + " ORDER BY id DESC LIMIT ?", *args, limit)

    # ------------------------------------------------------------ تجهيز
    def _subtasks_for(self, dec: dict, att: dict) -> list[dict]:
        goal, binds = dec["goal"], dec["bindings"]
        if dec.get("remaining"):  # لا تُعاد المهام المنجَزة
            goal = " ؛ ".join(s["goal"] for s in dec["remaining"])
        if att["kind"] in ("skill", "procedure"):
            pin = "skill_id" if att["kind"] == "skill" else "procedure_id"
            return [{"goal": goal, "bindings": binds, pin: att["ref"]["id"]}]
        subs = (dec.get("remaining") or dec["analysis"]["subtasks"])
        return [{"goal": s["goal"], "depends_on": s.get("depends_on", []),
                 "bindings": s.get("bindings") or {}} for s in subs]

    def commit(self, owner_id: str, decision_id: int) -> dict:
        """يجهّز المسار المختار: مسودة خطة مركّبة غير نشطة للمسارات
        التنفيذية. لا موافقة ولا تشغيل؛ الموافقة عبر المخطِّط وحده."""
        owner_id = self.store._validate_owner_id(owner_id)
        dec = self.get(owner_id, decision_id)
        if dec is None:
            raise KeyError("Decision not found")
        att = dec["current"]
        if att["status"] != "selected":
            raise ValueError(f"The current attempt is already "
                             f"{att['status']}")
        out: dict = {"decision_id": dec["id"], "path": att["path_key"],
                     "executed": False}
        if att["kind"] in ("skill", "procedure", "composite"):
            dec["remaining"] = self._remaining(owner_id, dec)
            plan = self.planner.plan(owner_id, dec["goal"],
                                     self._subtasks_for(dec, att))
            out.update(plan_id=plan["id"], plan_problems=plan["problems"],
                       next_step="راجع الخطة ثم وافق عليها بـ "
                                 "POST /composite-plans/{id}/approve "
                                 "{confirm:true}؛ لا شيء يعمل قبل ذلك.")
            self._mark(owner_id, att["id"], "prepared", plan_id=plan["id"])
        elif att["kind"] == "knowledge":
            out["material"] = self.knowledge.retrieve(
                owner_id, dec["goal"], limit=3, with_procedures=False)
            self._mark(owner_id, att["id"], "prepared")
        else:
            out["ask"] = att["ref"].get("ask")
            self._mark(owner_id, att["id"], "prepared")
        self._set_decision(owner_id, dec["id"], "prepared")
        return out

    def _remaining(self, owner_id: str, dec: dict) -> list[dict] | None:
        """المهام الفرعية غير المنجَزة من خطة سابقة لهذا القرار (لا تُعاد
        المنجَزة أبداً)، بإعادة ترقيم اعتماداتها."""
        plan_id = next((a["plan_id"] for a in reversed(dec["attempts"])
                        if a["plan_id"]), None)
        plan = self.planner.get(owner_id, plan_id) if plan_id else None
        if not plan:
            return None
        todo = [s for s in plan["subtasks"] if s["status"] != "done"]
        new_idx = {s["idx"]: i for i, s in enumerate(todo)}
        return [{"goal": s["goal"], "bindings": (s.get("selection") or {}
                                                 ).get("bindings") or {},
                 "depends_on": [new_idx[d] for d in s["depends_on"]
                                if d in new_idx]} for s in todo]

    def _mark(self, owner_id: str, attempt_id: int, status: str,
              reason: str = "", plan_id: int | None = None) -> None:
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "UPDATE brain_attempts SET status = ?, reason = ?, "
                    "plan_id = COALESCE(?, plan_id), updated = ? WHERE "
                    "id = ? AND owner_id = ?",
                    (status, sanitize_secrets(reason)[:300], plan_id,
                     time.time(), attempt_id, owner_id))
        finally:
            conn.close()

    def _set_decision(self, owner_id: str, did: int, status: str,
                      key: str | None = None) -> None:
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "UPDATE brain_decisions SET status = ?, "
                    "current_key = COALESCE(?, current_key), updated = ? "
                    "WHERE id = ? AND owner_id = ?",
                    (status, key, time.time(), did, owner_id))
        finally:
            conn.close()

    # ------------------------------------------------------------ 5. تكيّف
    def observe(self, owner_id: str, decision_id: int) -> dict:
        """يقرأ حالة الخطة المركّبة ويسجّل نتيجة المحاولة. لا يبدأ شيئاً،
        ومحاولة منتهية لا تُسجَّل مرتين."""
        owner_id = self.store._validate_owner_id(owner_id)
        dec = self.get(owner_id, decision_id)
        if dec is None:
            raise KeyError("Decision not found")
        att = dec["current"]
        if not att["plan_id"] or att["status"] in ("succeeded", "failed",
                                                    "abandoned"):
            return {"decision": dec, "plan_status": None}
        plan = self.planner.get(owner_id, att["plan_id"])
        status = plan["status"]
        if status == "done":
            self._mark(owner_id, att["id"], "succeeded")
            self._set_decision(owner_id, dec["id"], "done")
        elif status in ("failed", "partial", "cancelled"):
            oc = plan.get("outcome") or {}
            reasons = [r for f in oc.get("failed", [])
                       for r in f.get("reasons", []) if r][:2]
            self._mark(owner_id, att["id"], "failed",
                       "; ".join(reasons) or f"حالة الخطة: {status}")
            self._set_decision(owner_id, dec["id"], "failed")
        return {"decision": self.get(owner_id, dec["id"]),
                "plan_status": status, "progress": plan["progress"]}

    def record_outcome(self, owner_id: str, decision_id: int, success: bool,
                       reason: str = "") -> dict:
        """نتيجة يعلنها المستخدم لمسار بلا خطة (معرفة أو سؤال)."""
        owner_id = self.store._validate_owner_id(owner_id)
        dec = self.get(owner_id, decision_id)
        if dec is None:
            raise KeyError("Decision not found")
        att = dec["current"]
        if att["kind"] not in ("knowledge", "ask_user"):
            raise ValueError("Outcomes of plan paths come from observe")
        if att["status"] != "prepared":
            raise ValueError("Commit the decision first")
        self._mark(owner_id, att["id"],
                   "succeeded" if success else "failed", reason)
        self._set_decision(owner_id, dec["id"],
                           "done" if success else "failed")
        return self.get(owner_id, dec["id"])

    def adapt(self, owner_id: str, decision_id: int, reason: str = "",
              abandon: bool = False) -> dict:
        """يعيد التقييم عند الفشل أو تغيّر الظروف ويختار بديلاً. المسارات التي
        فشلت تُستبعد، والمهام المنجَزة لا تُعاد، والقدرات تُقرأ من جديد."""
        owner_id = self.store._validate_owner_id(owner_id)
        dec = self.get(owner_id, decision_id)
        if dec is None:
            raise KeyError("Decision not found")
        self.observe(owner_id, dec["id"])
        dec = self.get(owner_id, dec["id"])
        att = dec["current"]
        if att["status"] == "succeeded":
            raise ValueError("The decision already succeeded")
        if att["status"] in ("selected", "prepared"):
            if not abandon:
                raise ValueError("The current attempt has not failed; pass "
                                 "abandon=true with a reason to change it")
            if att["plan_id"]:
                plan = self.planner.get(owner_id, att["plan_id"])
                if plan["status"] != "draft":
                    raise ValueError("The plan already started; cancel it "
                                     "explicitly first")
                self.planner.cancel(owner_id, att["plan_id"])
            self._mark(owner_id, att["id"], "abandoned",
                       reason or "تخلٍّ بطلب المستخدم")
        if len(dec["attempts"]) >= MAX_ATTEMPTS:
            self._set_decision(owner_id, dec["id"], "exhausted")
            raise ValueError(f"Reached the {MAX_ATTEMPTS}-attempt limit")
        dec = self.get(owner_id, dec["id"])
        failed = {a["path_key"] for a in dec["attempts"]
                  if a["status"] in ("failed", "abandoned")}
        remaining = self._remaining(owner_id, dec) or None
        goal = (" ؛ ".join(s["goal"] for s in remaining) if remaining
                else dec["goal"])
        analysis = self.analyze_goal(owner_id, goal, remaining)
        caps = self.assess_capabilities(owner_id, goal, analysis)
        before = set(dec["capabilities"].get("tool_names", []))
        now_tools = set(caps["tool_names"])
        changes = {"tools_added": sorted(now_tools - before),
                   "tools_removed": sorted(before - now_tools),
                   "excluded_paths": sorted(failed),
                   "completed_subtasks_kept": (len(dec["analysis"]
                                                   ["subtasks"])
                                               - len(remaining or [])
                                               if remaining else 0),
                   "reason": sanitize_secrets(reason)[:300]}
        paths = self.generate_alternatives(owner_id, goal, analysis, caps,
                                           dec["bindings"], failed)
        choice = self.select(paths)
        seq = len(dec["attempts"]) + 1
        now = time.time()
        conn = self.store._conn()
        try:
            with conn:
                self._add_attempt(conn, owner_id, dec["id"], seq, choice,
                                  paths, changes, now)
        finally:
            conn.close()
        self._set_decision(owner_id, dec["id"], "selected",
                           choice["selected"]["key"])
        return self.get(owner_id, dec["id"])

    # ------------------------------------------------------------ تعلّم
    def lessons(self, owner_id: str, limit: int = 20) -> dict:
        """ما سُجّل من نتائج المسارات (نجاح/فشل لكل مسار وآخر سبب). ملاحظة
        لا ضمان. قراءة فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        limit = max(1, min(int(limit), LIST_LIMIT))
        out: dict[str, dict] = {}
        for r in self._rows(
                "SELECT path_key, kind, status, reason FROM brain_attempts "
                "WHERE owner_id = ? AND status IN ('succeeded','failed') "
                "ORDER BY id DESC LIMIT 500", owner_id):
            p = out.setdefault(r["path_key"], {
                "path": r["path_key"], "kind": r["kind"], "succeeded": 0,
                "failed": 0, "last_failure": None})
            p["succeeded" if r["status"] == "succeeded" else "failed"] += 1
            if r["status"] == "failed" and p["last_failure"] is None:
                p["last_failure"] = sanitize_secrets(r["reason"])
        paths = sorted(out.values(),
                       key=lambda p: p["succeeded"] + p["failed"],
                       reverse=True)[:limit]
        for p in paths:
            p["success_rate"] = _smooth(p["succeeded"],
                                        p["succeeded"] + p["failed"])
        return {"paths": paths, "caveat": "نتيجة مسجّلة ملاحظة وليست ضماناً."}
