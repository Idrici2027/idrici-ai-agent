"""اكتشاف نقص المهارات واقتراح مهارات جديدة ودورة تطويرها (B99).

عند تحليل مهمة جديدة يحدّد ما هو متوفر في المكتبة المحلية وما ينقص، ويقترح
**مسودة** مهارة غير نشطة لما يمكن تطويره فعلاً من الأدوات المسجّلة، ويديرها
حتى قرار المستخدم. يعمل فوق الموجود ولا يكرره: المحدِّد (`SkillSelector`،
B84) ومكتبة الإجراءات (`ProcedureLibrary`، B97) وتقسيم الأهداف
(`split_goal`، B98) وفحص الخطط (`check_plan`) وتركيبها (`build_plan` المشتركة
مع B97) ومخزن المهارات بإصداراته (`add_skill`). الإضافة جدولان
(CREATE TABLE IF NOT EXISTS): `skill_drafts` (المسودة) و`skill_draft_events`
(سجل إلحاق فقط لكل ما جرى عليها، وفيه لقطة التعريف قبل كل تعديل).

**المسودة ليست مهارة**: تُحفظ في جدولها الخاص فلا يراها المحدِّد ولا المنفّذ ولا
المشغّل ولا مكتبة الإجراءات، ولا تُنشأ مهارة إلا عند `accept` الصريح.

المراحل الخمس:

1. **اكتشاف النقص** (`discover`، قراءة فقط): يُقسَّم الهدف (أو المهام الفرعية
   غير المطابقة في خطة مركّبة `plan_id`) ثم لكل مهمة فرعية: القدرات =
   الأدوات **المسجّلة فعلاً** التي تتقاطع أسماؤها ووصفها ومعاملاتها مع
   كلمات المهمة، والمهارات والإجراءات المطابقة. وما لا تقابله أداة مسجّلة
   يُذكر في `unmapped_terms` ولا يُفترض له وجود.
2. **تحليل الفجوة**: كل مهمة فرعية في فئة واحدة: `covered` (مهارة قابلة
   للتنفيذ أو إجراء يُعاد استخدامه؛ لا تطوير)، `improve_existing` (موجودة لكنها
   غير موثوقة: تُحسَّن بمسار B93 لا تُكرَّر)، `partial` (مهارة نصية فقط، يمكن
   تطوير تنفيذية)، `missing` (لا شيء، والأدوات موجودة: تُطوَّر)، `blocked`
   (ينقص أداة أو متصل غير موصول أو لا أداة تقابل المهمة: **لا مسودة** وتُسجَّل
   المتطلبات غير المحققة).
3. **الاقتراح** (`propose`): للفئتين `missing` و`partial` فقط، تُولَّد بقواعد
   ثابتة (بلا نموذج) مسودة تحدّد: الهدف، والمدخلات (المعاملات المطلوبة فعلاً
   لكل أداة)، والمخرجات، والخطوات (حتى 3 أدوات مطابقة، القراءة قبل ما يغيّر
   شيئاً)، والشروط (الأدوات المطلوبة والخطوات التي تحتاج موافقة). لا يُختلق
   أداة ولا معامل ولا خطوة؛ والمسودة نقطة بداية يراجعها المستخدم ويعدّلها.
   مسودة مرفوضة سابقاً بالبصمة نفسها لا تُقترح ثانية.
4. **التحقق** (`validate`): اكتمال التعريف، وتوفر كل أداة الآن، وسلامة الوسائط
   (فحص `check_plan` بقيم عيّنة دون تنفيذ)، واتساق المدخلات، وغياب الأسرار،
   وعدم تعارض الاسم مع مهارة موجودة (لأن `add_skill` يحدّث الموجودة)، وتنبيه إن
   وُجدت مهارة مشابهة، وحدّ عدد الخطوات. الصلاحيات: مستوى كل أداة والخطوات
   التي ستحتاج موافقة المستخدم عند كل تشغيل. غير المحقق يُسجَّل في
   `requirements` (مانع أو غير مانع).
5. **الدورة**: `draft` ← مراجعة (`review` و`comment` و`revise`: كل تعديل يرفع
   `revision` ويحفظ السابق في السجل) ← `validate` ← `test` (تجربة جافة
   بقيم يقدّمها المستخدم: تبني الخطة وتفحصها وتعرض ما **كان** سيُنفَّذ، **ولا
   تستدعي أي أداة**، ولا تثبت أن التنفيذ سينجح) ← `accept` (بـ `confirm=True`
   وقيم المدخلات؛ يشترط تحققاً واختباراً ناجحين للتعديل الأخير، ويعيد
   التحقق لحظة القبول، وينشئ مهارة جديدة بقيم المستخدم كبقية المهارات)
   أو `reject` (بسبب، ويحجب إعادة اقتراحها). المسودة مربوطة بالمهمة (أو
   الخطة) التي كشفت الحاجة. بعد القبول تعمل المهارة بالمشغّل والموافقات
   المعتادة وتتراكم لها إصدارات وسجل تشغيل كغيرها.

القيود: لا يُدّعى وجود قدرة أو أداة غير مسجّلة؛ لا تفعيل تلقائي؛ لا كود يُولَّد
أو يُنفَّذ (الخطوات بيانات تسمّي أدوات مسجّلة)؛ لا تُغيَّر مهارة أو إجراء
موجود (يُرفض القبول إن تعارض الاسم)؛ لا يُحذف شيء.
"""
from __future__ import annotations

import hashlib
import inspect
import json
import re
import sqlite3
import time

from app.agent.failure_log import sanitize_secrets
from app.agent.procedure_library import build_plan

MIN_TOOL_MATCH = 0.34          # أقل تقاطع بين كلمات المهمة وأداة
MAX_DRAFT_STEPS = 3
RELATIVE_TOOL_MATCH = 0.85     # الأدوات القريبة من أفضل أداة تدخل المسودة
DUPLICATE_COMPAT = 0.8         # تشابه مهارة موجودة يستحق تنبيهاً
MAX_NAME = 80
MAX_DESC = 300
MAX_PURPOSE = 500
MAX_NOTE = 200
MAX_COMMENT = 500
MAX_ARGS_PER_STEP = 12
LIST_LIMIT = 50
EVENT_LIMIT = 50
STATUSES = ("draft", "accepted", "rejected")
EVENT_KINDS = ("created", "revised", "validated", "tested", "commented",
               "accepted", "rejected")
SAMPLES = {"text": "sample", "number": 1}
TEST_CAVEAT = ("A dry run only shows that the plan is well-formed and "
               "permitted; no tool was called and success is not implied.")


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS skill_drafts ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "fingerprint TEXT NOT NULL,"
        "name TEXT NOT NULL,"
        "description TEXT NOT NULL DEFAULT '',"
        "purpose TEXT NOT NULL,"
        "definition TEXT NOT NULL,"
        "revision INTEGER NOT NULL DEFAULT 1,"
        "status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN "
        "('draft','accepted','rejected')),"
        "origin_kind TEXT NOT NULL DEFAULT 'task' CHECK(origin_kind IN "
        "('task','composite_plan')),"
        "origin_ref INTEGER,"
        "origin_task TEXT NOT NULL DEFAULT '',"
        "origin_subtask INTEGER,"
        "gap TEXT NOT NULL DEFAULT '{}',"
        "requirements TEXT NOT NULL DEFAULT '[]',"
        "validated_revision INTEGER,"
        "tested_revision INTEGER,"
        "decision_note TEXT NOT NULL DEFAULT '',"
        "skill_id INTEGER,"
        "skill_version INTEGER,"
        "created REAL NOT NULL,"
        "updated REAL NOT NULL,"
        "UNIQUE(owner_id, fingerprint))"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS skill_draft_events ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "draft_id INTEGER NOT NULL,"
        "kind TEXT NOT NULL,"
        "revision INTEGER NOT NULL,"
        "ok INTEGER,"
        "detail TEXT NOT NULL DEFAULT '{}',"
        "created REAL NOT NULL)"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_skill_draft_events_draft "
        "ON skill_draft_events(owner_id, draft_id, id)"
    )


def _mem():
    """استيراد متأخر: `memory` نفسه يستورد هذا الملف."""
    from app.agent import memory
    return memory


def _json(text, default):
    try:
        return json.loads(text)
    except (TypeError, ValueError):
        return default


def _clean(text, limit: int) -> str:
    return sanitize_secrets(" ".join(str(text or "").split()))[:limit]


def _arg_type(handler, arg: str) -> str:
    """نوع المعامل من توقيع الدالة: number للأعداد وإلا text."""
    try:
        ann = inspect.signature(handler).parameters[arg].annotation
    except (TypeError, ValueError, KeyError):
        return "text"
    return "number" if ann in (int, float, "int", "float") else "text"


def match_tools(registry, goal: str, limit: int = 5) -> list[dict]:
    """الأدوات **المسجّلة** التي تتقاطع مع كلمات المهمة (اسمها ووصفها
    ومعاملاتها). لا يُذكر إلا ما في السجل. مرتبة بالأفضل ثم بالاسم."""
    mem = _mem()
    wanted = mem.tokens(goal)
    out = []
    for name in registry.names():
        tool = registry.get(name)
        text = " ".join([name.replace("_", " "), tool.description,
                         " ".join(tool.params)])
        matched = sorted(w for w in wanted
                         if mem.MemoryStore._score_text({w}, text))
        score = len(matched) / len(wanted) if wanted else 0
        if score >= MIN_TOOL_MATCH:
            out.append({"tool": name, "level": tool.level,
                        "needs_approval": tool.needs_confirmation,
                        "score": round(score, 3), "matched_terms": matched})
    out.sort(key=lambda c: (-c["score"], c["tool"]))
    return out[:limit]


def derive(steps: list, registry) -> dict:
    """المدخلات والمخرجات والشروط من خطوات قالب. لا تُضاف أداة ولا معامل."""
    inputs: dict[str, dict] = {}
    for i, st in enumerate(steps, 1):
        tool = registry.get(st["tool"])
        for arg, ref in st["args"].items():
            if "input" not in ref:
                continue
            kind = ref.get("type") or (_arg_type(tool.handler, arg)
                                       if tool else "text")
            rec = inputs.setdefault(ref["input"], {
                "name": ref["input"], "type": kind, "required": True,
                "used_in": []})
            rec["used_in"].append({"step": i, "arg": arg})
    tools = list(dict.fromkeys(s["tool"] for s in steps))
    approvals = [i for i, s in enumerate(steps, 1)
                 if (t := registry.get(s["tool"])) and t.needs_confirmation]
    return {
        "inputs": list(inputs.values()),
        "outputs": [{"step": i, "tool": s["tool"],
                     "role": "final" if i == len(steps) else "intermediate"}
                    for i, s in enumerate(steps, 1)],
        "conditions": {
            "required_tools": tools, "approval_steps": approvals,
            "requirements": [f"tool '{t}' must be connected now"
                             for t in tools]
            + ["every input is given by the user, never a credential"]}}


class SkillDrafts:
    def __init__(self, store, registry, selector=None, library=None) -> None:
        from app.agent.procedure_library import ProcedureLibrary
        from app.agent.skill_selector import SkillSelector

        self.store = store
        self.registry = registry
        self.selector = selector or SkillSelector(store, registry)
        self.library = library or ProcedureLibrary(store, registry)

    # ------------------------------------------------------------ قراءة
    def _rows(self, sql: str, *args) -> list[dict]:
        conn = self.store._conn()
        try:
            return [dict(r) for r in conn.execute(sql, args).fetchall()]
        finally:
            conn.close()

    # ------------------------------------------------------- 1 و2. اكتشاف
    def _targets(self, owner_id: str, task: str | None,
                 plan_id: int | None) -> tuple[str, list[str], dict]:
        """(نص المهمة، أهداف المهام الفرعية، أصل الربط)."""
        from app.agent.composite_planner import MAX_SUBTASKS, split_goal

        if plan_id is not None:
            plan = self._rows("SELECT goal FROM composite_plans WHERE id = ?"
                              " AND owner_id = ?", int(plan_id), owner_id)
            if not plan:
                raise KeyError("Plan not found")
            subs = self._rows(
                "SELECT idx, goal FROM composite_subtasks WHERE plan_id = ? "
                "AND owner_id = ? AND source_kind = 'none' ORDER BY idx",
                int(plan_id), owner_id)
            return (plan[0]["goal"], [s["goal"] for s in subs],
                    {"kind": "composite_plan", "ref": int(plan_id),
                     "subtasks": [s["idx"] for s in subs]})
        text = _clean(task, 1000)
        if not _mem().tokens(text):
            raise ValueError("Task description cannot be empty")
        goals = [p["goal"] for p in split_goal(text)] or [text]
        if len(goals) > MAX_SUBTASKS:
            raise ValueError(f"At most {MAX_SUBTASKS} sub-tasks are allowed;"
                             " split the request")
        return text, goals, {"kind": "task", "ref": None,
                             "subtasks": list(range(len(goals)))}

    def _coverage(self, owner_id: str, goal: str, task: str) -> dict:
        mem = _mem()
        try:
            sel = self.selector.select(owner_id, goal, limit=3)
        except ValueError:
            sel = {"selected": None, "alternatives": [], "rejected": []}
        try:
            proc = self.library.retrieve(owner_id, goal, context=task,
                                         limit=3)
        except ValueError:
            proc = {"procedures": [], "rejected": []}
        skills = [s for s in ([sel.get("selected")] + sel["alternatives"])
                  if s]
        reuse = {
            "skills": [{"id": s["id"], "name": s["name"],
                        "score": s["score"], "executable": s["executable"]}
                       for s in skills],
            "procedures": [{"id": p["id"], "title": p["title"],
                            "score": p["score"]}
                           for p in proc["procedures"]]}
        rejected = ([{"kind": "skill", "id": r["id"], "reason": r["reason"]}
                     for r in sel.get("rejected", [])]
                    + [{"kind": "procedure", "id": r["id"],
                        "reason": r["reason"]}
                       for r in proc.get("rejected", [])])
        caps = match_tools(self.registry, goal)
        wanted = mem.tokens(goal)
        unmapped = sorted(wanted - {t for c in caps
                                    for t in c["matched_terms"]})
        unmet: list[dict] = []
        ready = [s for s in reuse["skills"] if s["executable"]]
        unreliable = [r for r in rejected if "nreliable" in r["reason"]]
        no_tools = [r for r in rejected if "nreliable" not in r["reason"]]
        if ready or reuse["procedures"]:
            cov = "covered"
        elif unreliable:
            cov = "improve_existing"
        elif reuse["skills"] and caps:
            cov = "partial"          # مهارة نصية فقط
        elif no_tools:
            cov = "blocked"
            unmet += [{"kind": "missing_tool", "blocking": True,
                       "detail": f"{r['kind']} #{r['id']}: {r['reason']}"[:240]}
                      for r in no_tools]
        elif caps:
            cov = "missing"
        else:
            cov = "blocked"
            unmet.append({"kind": "no_capability", "blocking": True,
                          "detail": "no registered tool relates to this "
                                    "sub-task; its capability is not "
                                    "available and none is assumed"})
        recs = {
            "covered": "Reuse the existing skill or procedure; nothing to "
                       "develop.",
            "improve_existing": "A matching skill exists but is unreliable; "
                                "improve it (skill proposals) instead of "
                                "duplicating it.",
            "partial": "Only a text skill exists; an executable draft can "
                       "be developed from the registered tools.",
            "missing": "No skill or procedure covers it; a draft can be "
                       "developed from the registered tools.",
            "blocked": "Cannot be developed now: a required tool or "
                       "capability is not available."}[cov]
        return {
            "goal": goal, "coverage": cov,
            "needs_development": cov in ("missing", "partial"),
            "reuse": reuse, "capabilities": caps if cov in (
                "missing", "partial") else caps[:3],
            "unmet": unmet, "unmapped_terms": unmapped,
            "recommendation": recs}

    def discover(self, owner_id: str, task: str | None = None,
                 plan_id: int | None = None) -> dict:
        """ما هو متوفر وما ينقص لمهمة (أو للمهام غير المطابقة في خطة
        مركّبة). قراءة فقط: لا مسودة ولا تغيير. لا يُذكر قدرة إلا من أداة
        مسجّلة."""
        owner_id = self.store._validate_owner_id(owner_id)
        if (task is None) == (plan_id is None):
            raise ValueError("Give either a task or a plan_id")
        text, goals, origin = self._targets(owner_id, task, plan_id)
        subs = []
        for pos, goal in enumerate(goals):
            cov = self._coverage(owner_id, goal, text)
            cov["index"] = origin["subtasks"][pos]
            subs.append(cov)
        count = {}
        for s in subs:
            count[s["coverage"]] = count.get(s["coverage"], 0) + 1
        return {
            "task": text, "origin": {"kind": origin["kind"],
                                     "ref": origin["ref"]},
            "subtasks": subs, "summary": count, "executed": False,
            "note": ("The plan has no unmatched sub-task; nothing is "
                     "missing." if not subs else
                     "Only tools registered right now are considered; no "
                     "other capability is assumed."),
            "claims": "registered_tools_only"}

    # ------------------------------------------------------------ 3. اقتراح
    def _generate(self, goal: str, caps: list[dict]) -> dict | None:
        """تعريف أولي بقواعد ثابتة من أدوات مسجّلة؛ None إن لم يمكن."""
        from app.agent.skill_runner import _required_params

        if not caps:
            return None
        top = caps[0]["score"]
        chosen = [c for c in caps if c["score"] >= RELATIVE_TOOL_MATCH * top
                  ][:MAX_DRAFT_STEPS]
        chosen.sort(key=lambda c: (c["needs_approval"], -c["score"],
                                   c["tool"]))
        steps, kinds = [], {}
        for c in chosen:
            tool = self.registry.get(c["tool"])
            required = _required_params(tool.handler)
            names = sorted(required if required is not None
                           else tool.params)
            args = {}
            for n in names:
                if n not in tool.params:
                    continue
                kind = _arg_type(tool.handler, n)
                name, k = n, 1
                while kinds.get(name, kind) != kind:
                    k += 1
                    name = f"{n}_{k}"
                kinds[name] = kind
                args[n] = {"input": name, "type": kind}
            steps.append({"tool": c["tool"], "args": args, "note": ""})
        return {"steps": steps, **derive(steps, self.registry),
                "generated_from": {
                    "method": "rule_based_tool_match",
                    "tools": [{k: c[k] for k in ("tool", "score",
                                                 "matched_terms")}
                              for c in chosen]}}

    @staticmethod
    def _fingerprint(owner_id: str, goal: str, definition: dict) -> str:
        mem = _mem()
        return hashlib.sha256(json.dumps(
            [sorted(mem.tokens(goal)),
             [s["tool"] for s in definition["steps"]]]
        ).encode("utf-8")).hexdigest()

    def propose(self, owner_id: str, task: str | None = None,
                plan_id: int | None = None) -> dict:
        """يكتشف النقص ثم ينشئ مسودة غير نشطة لكل مهمة فرعية قابلة للتطوير
        (`missing` أو `partial`) فقط. لا مهارة تُنشأ ولا شيء يُنفَّذ. يعيد
        المسودات (`created` تبيّن الجديد) وما تُخطّي وسببه."""
        owner_id = self.store._validate_owner_id(owner_id)
        report = self.discover(owner_id, task, plan_id)
        drafts, skipped = [], []
        for sub in report["subtasks"]:
            if not sub["needs_development"]:
                skipped.append({"index": sub["index"],
                                "reason": sub["coverage"]})
                continue
            definition = self._generate(sub["goal"], sub["capabilities"])
            if definition is None:
                skipped.append({"index": sub["index"],
                                "reason": "no_generatable_steps"})
                continue
            fp = self._fingerprint(owner_id, sub["goal"], definition)
            row = self._rows("SELECT id, status FROM skill_drafts WHERE "
                             "owner_id = ? AND fingerprint = ?",
                             owner_id, fp)
            if row and row[0]["status"] == "rejected":
                skipped.append({"index": sub["index"],
                                "reason": "previously_rejected",
                                "draft_id": row[0]["id"]})
                continue
            if row:
                drafts.append({**self.get(owner_id, row[0]["id"]),
                               "created": False})
                continue
            drafts.append({**self._insert(owner_id, fp, sub, report,
                                          definition), "created": True})
        return {"gaps": report, "drafts": drafts, "skipped": skipped,
                "activated": False}

    def _insert(self, owner_id: str, fp: str, sub: dict, report: dict,
                definition: dict) -> dict:
        now = time.time()
        goal = _clean(sub["goal"], MAX_PURPOSE)
        name = _clean(sub["goal"], MAX_NAME)
        gap = {k: sub[k] for k in ("coverage", "reuse", "capabilities",
                                   "unmapped_terms", "recommendation")}
        conn = self.store._conn()
        try:
            with conn:
                did = conn.execute(
                    "INSERT INTO skill_drafts (owner_id, fingerprint, name,"
                    " description, purpose, definition, origin_kind,"
                    " origin_ref, origin_task, origin_subtask, gap, created,"
                    " updated) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    (owner_id, fp, name,
                     _clean(f"Draft for: {goal}", MAX_DESC), goal,
                     json.dumps(definition, ensure_ascii=False),
                     report["origin"]["kind"], report["origin"]["ref"],
                     _clean(report["task"], 300), sub["index"],
                     json.dumps(gap, ensure_ascii=False), now, now)
                ).lastrowid
                self._event(conn, owner_id, did, "created", 1, None,
                            {"origin": report["origin"],
                             "coverage": sub["coverage"]})
        finally:
            conn.close()
        return self.get(owner_id, did)

    def _event(self, conn, owner_id: str, draft_id: int, kind: str,
               revision: int, ok, detail: dict) -> None:
        conn.execute(
            "INSERT INTO skill_draft_events (owner_id, draft_id, kind,"
            " revision, ok, detail, created) VALUES (?,?,?,?,?,?,?)",
            (owner_id, draft_id, kind, revision,
             None if ok is None else int(bool(ok)),
             json.dumps(detail, ensure_ascii=False), time.time()))

    # ------------------------------------------------------------ عرض
    @staticmethod
    def _stage(d: dict) -> str:
        if d["status"] != "draft":
            return d["status"]
        if d["validated_revision"] != d["revision"]:
            return "needs_validation"
        if d["tested_revision"] != d["revision"]:
            return "needs_test"
        return "ready_for_decision"

    def get(self, owner_id: str, draft_id: int) -> dict | None:
        """حزمة المراجعة: التعريف والمتطلبات غير المحققة والمرحلة وسجل ما جرى
        والجهة التي كشفت الحاجة. قراءة فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        rows = self._rows("SELECT * FROM skill_drafts WHERE id = ? AND "
                          "owner_id = ?", int(draft_id), owner_id)
        if not rows:
            return None
        d = rows[0]
        for k, dflt in (("definition", {}), ("gap", {}),
                        ("requirements", [])):
            d[k] = _json(d[k], dflt)
        events = self._rows(
            "SELECT id, kind, revision, ok, detail, created FROM "
            "skill_draft_events WHERE owner_id = ? AND draft_id = ? ORDER "
            "BY id DESC LIMIT ?", owner_id, d["id"], EVENT_LIMIT)
        for e in events:
            e["detail"] = _json(e["detail"], {})
        d["events"] = events
        d["stage"] = self._stage(d)
        d["next_action"] = {
            "needs_validation": "Validate it (and revise it if "
                                "requirements are unmet).",
            "needs_test": "Run a dry-run test with your input values.",
            "ready_for_decision": "Review, then accept (confirm=true) or "
                                  "reject.",
            "accepted": "Accepted: the skill exists and runs with the "
                        "usual approvals.",
            "rejected": "Rejected."}[d["stage"]]
        return d

    def list(self, owner_id: str, status: str | None = None,
             plan_id: int | None = None, limit: int = 20) -> list[dict]:
        owner_id = self.store._validate_owner_id(owner_id)
        if status is not None and status not in STATUSES:
            raise ValueError("Invalid status")
        try:
            limit = max(1, min(int(limit), LIST_LIMIT))
        except (TypeError, ValueError):
            limit = 20
        sql = ("SELECT id, name, status, revision, origin_kind, origin_ref,"
               " origin_subtask, skill_id, created, updated FROM "
               "skill_drafts WHERE owner_id = ?")
        args: list = [owner_id]
        if status:
            sql, args = sql + " AND status = ?", args + [status]
        if plan_id is not None:
            sql, args = (sql + " AND origin_kind = 'composite_plan' AND "
                         "origin_ref = ?"), args + [int(plan_id)]
        return self._rows(sql + " ORDER BY id DESC LIMIT ?", *args, limit)

    def _open(self, owner_id: str, draft_id: int) -> dict:
        d = self.get(owner_id, draft_id)
        if d is None:
            raise KeyError("Draft not found")
        if d["status"] != "draft":
            raise ValueError(f"The draft is already {d['status']}")
        return d

    # ------------------------------------------------------------ مراجعة
    def comment(self, owner_id: str, draft_id: int, text: str) -> dict:
        owner_id = self.store._validate_owner_id(owner_id)
        d = self._open(owner_id, draft_id)
        text = _clean(text, MAX_COMMENT)
        if not text:
            raise ValueError("The comment cannot be empty")
        conn = self.store._conn()
        try:
            with conn:
                self._event(conn, owner_id, d["id"], "commented",
                            d["revision"], None, {"text": text})
        finally:
            conn.close()
        return self.get(owner_id, d["id"])

    def revise(self, owner_id: str, draft_id: int, name=None,
               description=None, purpose=None, steps=None) -> dict:
        """تعديل المستخدم للمسودة: كل تعديل يرفع `revision` ويحفظ التعريف
        السابق كاملاً في السجل، ويُبطل التحقق والاختبار السابقين. الخطوات
        قالب: `{"tool", "args": {معامل: {"input": اسم} | {"const": قيمة}}}`.
        أداة غير مسجّلة تُقبل في المسودة لكن التحقق يرفضها فلا تُقبل المهارة."""
        mem = _mem()
        owner_id = self.store._validate_owner_id(owner_id)
        d = self._open(owner_id, draft_id)
        new = {"name": d["name"], "description": d["description"],
               "purpose": d["purpose"], "definition": d["definition"]}
        for key, val, lim in (("name", name, MAX_NAME),
                              ("description", description, MAX_DESC),
                              ("purpose", purpose, MAX_PURPOSE)):
            if val is not None:
                val = _clean(val, lim)
                if not val and key != "description":
                    raise ValueError(f"{key} cannot be empty")
                if mem.looks_secret(val):
                    raise ValueError(f"{key} looks like a secret")
                new[key] = val
        if steps is not None:
            new["definition"] = {**d["definition"],
                                 **self._read_steps(steps)}
        if new == {k: d[k] for k in new}:
            raise ValueError("Nothing changed")
        rev = d["revision"] + 1
        conn = self.store._conn()
        try:
            with conn:
                self._event(conn, owner_id, d["id"], "revised", rev, None, {
                    "previous": {k: d[k] for k in new},
                    "changed": [k for k in new if new[k] != d[k]]})
                conn.execute(
                    "UPDATE skill_drafts SET name = ?, description = ?, "
                    "purpose = ?, definition = ?, revision = ?, updated = ?"
                    " WHERE id = ? AND owner_id = ? AND status = 'draft'",
                    (new["name"], new["description"], new["purpose"],
                     json.dumps(new["definition"], ensure_ascii=False), rev,
                     time.time(), d["id"], owner_id))
        finally:
            conn.close()
        return self.get(owner_id, d["id"])

    def _read_steps(self, steps) -> dict:
        from app.agent.skill_runner import MAX_ARG_CHARS, MAX_PLAN_STEPS

        mem = _mem()
        if not isinstance(steps, list) or not steps \
                or len(steps) > MAX_PLAN_STEPS:
            raise ValueError(f"steps must be a list of 1 to "
                             f"{MAX_PLAN_STEPS} steps")
        clean = []
        for i, st in enumerate(steps, 1):
            if not isinstance(st, dict) or set(st) - {"tool", "args", "note"} \
                    or not isinstance(st.get("tool"), str) \
                    or not isinstance(st.get("args", {}), dict) \
                    or len(st.get("args", {})) > MAX_ARGS_PER_STEP:
                raise ValueError(f"Step {i}: needs a tool and an args object")
            args = {}
            for key, ref in st.get("args", {}).items():
                if not isinstance(ref, dict) or len(ref) not in (1, 2):
                    raise ValueError(f"Step {i}: argument '{key}' must be "
                                     "{input: name} or {const: value}")
                if "input" in ref:
                    nm = re.sub(r"[^a-z0-9_]", "", str(ref["input"]).lower())
                    if not nm or set(ref) - {"input", "type"} or \
                            ref.get("type", "text") not in SAMPLES:
                        raise ValueError(f"Step {i}: invalid input for "
                                         f"'{key}'")
                    args[key] = {"input": nm[:30], **(
                        {"type": ref["type"]} if "type" in ref else {})}
                elif set(ref) == {"const"} and (
                        ref["const"] is None
                        or isinstance(ref["const"], (bool, int, float))
                        or (isinstance(ref["const"], str)
                            and len(ref["const"]) <= MAX_ARG_CHARS
                            and not mem.looks_secret(ref["const"])
                            and sanitize_secrets(ref["const"])
                            == ref["const"])):
                    args[key] = {"const": ref["const"]}
                else:
                    raise ValueError(f"Step {i}: invalid constant for "
                                     f"'{key}' (no secrets, plain values)")
            note = _clean(st.get("note", ""), MAX_NOTE)
            if mem.looks_secret(note):
                note = ""
            clean.append({"tool": st["tool"][:80], "args": args,
                          "note": note})
        # أنواع المدخل الواحد تتفق عبر الخطوات
        return {"steps": clean, **derive(clean, self.registry)}

    # ------------------------------------------------------------ 4. تحقق
    def _check(self, owner_id: str, d: dict) -> dict:
        """فحص التعريف مقابل الأدوات والصلاحيات الراهنة. قراءة فقط."""
        from app.agent.skill_runner import MAX_PLAN_STEPS

        mem = _mem()
        df, checks, unmet = d["definition"], [], []

        def add(name, ok, detail, blocking=True, kind=None):
            checks.append({"name": name, "ok": bool(ok), "detail": detail,
                           "blocking": blocking})
            if not ok:
                unmet.append({"kind": kind or name, "detail": detail,
                              "blocking": blocking})

        steps = df.get("steps") or []
        missing = [k for k, v in (("name", d["name"]),
                                  ("purpose", d["purpose"]),
                                  ("description", d["description"]),
                                  ("steps", steps),
                                  ("inputs", df.get("inputs") is not None),
                                  ("outputs", df.get("outputs")),
                                  ("conditions", df.get("conditions")))
                   if not v]
        add("definition_complete", not missing,
            "purpose, inputs, outputs, steps and conditions are defined"
            if not missing else f"missing: {', '.join(missing)}")
        add("step_budget", len(steps) <= MAX_PLAN_STEPS,
            f"{len(steps)} of {MAX_PLAN_STEPS} steps")
        tools = list(dict.fromkeys(s["tool"] for s in steps))
        gone = [t for t in tools if self.registry.get(t) is None]
        add("tools_available", not gone,
            "every tool is registered and connected now" if not gone else
            "not available now: " + ", ".join(gone), kind="missing_tool")
        used = {r["input"] for s in steps for r in s["args"].values()
                if "input" in r}
        declared = {i["name"] for i in df.get("inputs", [])}
        add("inputs_consistent", used == declared,
            "every declared input is used and every used input declared"
            if used == declared else
            f"declared {sorted(declared)} but used {sorted(used)}")
        text = " ".join([d["name"], d["description"], d["purpose"]]
                        + [s.get("note", "") for s in steps])
        add("no_secrets", not mem.looks_secret(text),
            "no credential-like text" if not mem.looks_secret(text)
            else "a field looks like a secret")
        taken = self._rows("SELECT id FROM skills WHERE owner_id = ? AND "
                           "norm_name = ?", owner_id,
                           mem.normalize(" ".join(d["name"].split())))
        add("name_free", not taken,
            "no existing skill has this name" if not taken else
            f"skill #{taken[0]['id']} already has this name; accepting "
            "would overwrite it, so choose another name",
            kind="name_conflict")
        if not gone and steps and not missing:
            sample = {i["name"]: SAMPLES.get(i["type"], "sample")
                      for i in df["inputs"]}
            try:
                build_plan(steps, df["inputs"], sample, self.registry)
                add("arguments_valid", True, "arguments pass the plan check")
            except ValueError as exc:
                add("arguments_valid", False, str(exc)[:300],
                    kind="invalid_arguments")
        similar = []
        try:
            sel = self.selector.select(owner_id, d["purpose"], limit=0)
            top = sel.get("selected")
            if top and top["executable"] \
                    and top["compatibility"] >= DUPLICATE_COMPAT:
                similar = [top["id"]]
        except ValueError:
            pass
        add("not_duplicate", not similar,
            "no similar executable skill" if not similar else
            f"similar executable skill #{similar[0]} exists; consider "
            "reusing it", blocking=False, kind="similar_existing")
        levels = {t: (self.registry.get(t).level if self.registry.get(t)
                      else None) for t in tools}
        approvals = [i for i, s in enumerate(steps, 1)
                     if (t := self.registry.get(s["tool"]))
                     and t.needs_confirmation]
        return {"valid": not any(c["blocking"] and not c["ok"]
                                 for c in checks),
                "checks": checks, "unmet": unmet,
                "permissions": {"levels": levels,
                                "approval_steps": approvals}}

    def validate(self, owner_id: str, draft_id: int) -> dict:
        """يفحص المسودة ويسجّل النتيجة والمتطلبات غير المحققة. لا يغيّر
        التعريف. نجاحه يخص التعديل الحالي فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        d = self._open(owner_id, draft_id)
        res = self._check(owner_id, d)
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "UPDATE skill_drafts SET requirements = ?, "
                    "validated_revision = ?, updated = ? WHERE id = ? AND "
                    "owner_id = ? AND status = 'draft'",
                    (json.dumps(res["unmet"], ensure_ascii=False),
                     d["revision"] if res["valid"] else None, time.time(),
                     d["id"], owner_id))
                self._event(conn, owner_id, d["id"], "validated",
                            d["revision"], res["valid"],
                            {"unmet": res["unmet"],
                             "permissions": res["permissions"]})
        finally:
            conn.close()
        return {**res, "draft_id": d["id"], "revision": d["revision"]}

    # ------------------------------------------------------------ اختبار
    def test(self, owner_id: str, draft_id: int, bindings: dict) -> dict:
        """تجربة جافة: تبني الخطة من قيم المستخدم وتفحصها وتعرض ما كان
        سيُنفَّذ. **لا تستدعي أي أداة.** فشلها يُسجَّل ولا يُطلق استثناء."""
        owner_id = self.store._validate_owner_id(owner_id)
        d = self._open(owner_id, draft_id)
        df = d["definition"]
        trace, problems = [], []
        try:
            plan, checked = build_plan(df.get("steps") or [],
                                       df.get("inputs") or [], bindings,
                                       self.registry)
            trace = [{"step": c["step"], "tool": c["tool"],
                      "level": c["level"],
                      "needs_approval": c["needs_approval"],
                      "args": sorted(plan["steps"][c["step"] - 1]["args"]),
                      "would_execute": False} for c in checked]
        except ValueError as exc:
            problems.append(str(exc)[:400])
        ok = not problems
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "UPDATE skill_drafts SET tested_revision = ?, updated ="
                    " ? WHERE id = ? AND owner_id = ? AND status = 'draft'",
                    (d["revision"] if ok else None, time.time(), d["id"],
                     owner_id))
                self._event(conn, owner_id, d["id"], "tested", d["revision"],
                            ok, {"trace": trace, "problems": problems})
        finally:
            conn.close()
        return {"draft_id": d["id"], "revision": d["revision"], "ok": ok,
                "trace": trace, "problems": problems, "executed": False,
                "caveat": TEST_CAVEAT}

    # ------------------------------------------------------------ قرار
    def accept(self, owner_id: str, draft_id: int, bindings: dict,
               confirm: bool = False, note: str = "") -> dict:
        """قبول المستخدم الصريح (`confirm=True`): يشترط تحققاً واختباراً
        ناجحين للتعديل الأخير، ويعيد التحقق الآن، وينشئ مهارة جديدة بقيم
        المدخلات (لا يستبدل مهارة موجودة). هو وحده ما يجعلها مهارة متاحة."""
        owner_id = self.store._validate_owner_id(owner_id)
        if confirm is not True:
            raise ValueError("Explicit user approval is required "
                             "(confirm=true)")
        d = self._open(owner_id, draft_id)
        if d["validated_revision"] != d["revision"]:
            raise ValueError("Validate the latest revision first")
        if d["tested_revision"] != d["revision"]:
            raise ValueError("Run a successful dry-run test of the latest "
                             "revision first")
        res = self._check(owner_id, d)
        blocking = [u for u in res["unmet"] if u["blocking"]]
        if blocking:
            raise ValueError("Unmet requirements: " + "; ".join(
                f"{u['kind']}: {u['detail']}" for u in blocking))
        df = d["definition"]
        plan, _ = build_plan(df["steps"], df["inputs"], bindings,
                             self.registry)
        skill = self.store.add_skill(
            owner_id, d["name"],
            _clean(f"{d['description']} (from draft #{d['id']})", MAX_DESC),
            json.dumps(plan, ensure_ascii=False))
        ver = self.store.get_skill(owner_id, skill["id"])["version"]
        now = time.time()
        conn = self.store._conn()
        try:
            with conn:
                n = conn.execute(
                    "UPDATE skill_drafts SET status = 'accepted', skill_id ="
                    " ?, skill_version = ?, decision_note = ?, updated = ? "
                    "WHERE id = ? AND owner_id = ? AND status = 'draft'",
                    (skill["id"], ver, _clean(note, 300), now, d["id"],
                     owner_id)).rowcount
                if n != 1:
                    raise ValueError("The draft is no longer open")
                self._event(conn, owner_id, d["id"], "accepted",
                            d["revision"], True,
                            {"skill_id": skill["id"], "skill_version": ver,
                             "note": _clean(note, 300)})
        finally:
            conn.close()
        return self.get(owner_id, d["id"])

    def reject(self, owner_id: str, draft_id: int, reason: str = "") -> dict:
        """رفض المسودة: تبقى محفوظة بسجلها ولا تُقترح ثانية بالبصمة نفسها."""
        owner_id = self.store._validate_owner_id(owner_id)
        d = self._open(owner_id, draft_id)
        conn = self.store._conn()
        try:
            with conn:
                n = conn.execute(
                    "UPDATE skill_drafts SET status = 'rejected', "
                    "decision_note = ?, updated = ? WHERE id = ? AND "
                    "owner_id = ? AND status = 'draft'",
                    (_clean(reason, 300), time.time(), d["id"],
                     owner_id)).rowcount
                if n != 1:
                    raise ValueError("The draft is no longer open")
                self._event(conn, owner_id, d["id"], "rejected",
                            d["revision"], False,
                            {"reason": _clean(reason, 300)})
        finally:
            conn.close()
        return self.get(owner_id, d["id"])
