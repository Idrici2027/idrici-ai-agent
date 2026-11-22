"""تخطيط المهام المركّبة وإدارة تنفيذها والتعلّم من نتيجتها (B98).

يقسّم هدفاً مركّباً إلى مهام فرعية، ويختار لكل منها مهارة أو إجراءً من المكتبة
المحلية، ويركّب منها خطة موحّدة، ثم يدير تنفيذها خطوة بعد خطوة. **لا يضيف
محرك تنفيذ ولا نظام موافقات**: التنفيذ كله عبر `SkillRunner` نفسه (تشغيل
مهارة لكل مهمة فرعية)، والموافقة على كل خطوة تغيّر شيئاً تتم بنقاط
`/skill-runs/{id}/confirm` الموجودة. الاختيار عبر `SkillSelector` (B84)
و`ProcedureLibrary` (B97)، والاستئناف عبر `SkillRunner.resume` (B86). الإضافة
جدولان (CREATE TABLE IF NOT EXISTS): `composite_plans` و`composite_subtasks`.

المراحل الخمس:

1. **التحليل** (`analyze`، قراءة فقط): يُقسَّم الهدف بقواعد ثابتة (لا نموذج): فواصل
   تسلسلية («ثم»، «بعدها»، «then»، «after that»، أو ترقيم 1. 2.) تجعل المهمة
   تعتمد على السابقة، وفواصل مستقلة (`;` أو سطر جديد) لا اعتماد بينها. أو
   مهام فرعية يحدّدها المستخدم صراحة (مع `depends_on` و`bindings` وتثبيت
   `skill_id` / `procedure_id`). الحد الأقصى `MAX_SUBTASKS`، ويُرفض الاعتماد
   الدائري. مخرجات كل مهمة فرعية تُعرف من المصدر المختار.
2. **الاختيار** (`plan`): لكل مهمة فرعية مرشحون: مهارات قابلة للتنفيذ (من
   المحدِّد، وهو يرفض غير الموثوق وما تنقصه أداة) وإجراءات (من المكتبة، وهي
   ترفض ما تنقصه أداة). الترتيب بدرجة المصدر + تعديل صغير (±0.15) من **نتائج
   سابقة لهذا المصدر داخل خطط مركّبة** (المرحلة 5). الإجراء لا يصلح إلا إذا
   قدّم المستخدم كل مدخلاته (`bindings`)، وإلا يُذكر ما ينقص (`needs_input`).
   المهمة التي لا مصدر لها `unmatched` فلا تُعتمد الخطة.
3. **التركيب**: تُجمع خطوات المهام الفرعية بترتيب سليم للاعتماديات، وتُفحص كل
   خطة فرعية بـ `check_plan` مقابل سجل الأدوات الحالي، ويُفحص: عدم الدوران،
   وجود مخرجات للمهمة التي يعتمد عليها غيرها، حدّ الخطوات الكلي، وتُعرض
   الخطوات التي تحتاج موافقة. **لا تُمرَّر نتائج الأدوات تلقائياً إلى وسائط
   خطوات لاحقة** (نتائج الأدوات بيانات غير موثوقة): المدخلات من المستخدم
   فقط، وتُنبَّه الخطة (`warnings`) إن اختلف مدخل بالاسم نفسه بين مهمتين
   متعلقتين. تُحفظ الخطة `draft` غير نشطة.
4. **الإدارة**: `approve` يتطلب `confirm=True`، ويعيد الفحص كاملاً، وينشئ للإجراءات
   مهارة بنص الخطة المعتمدة (فيصير لها سجل تشغيل وإصدار كأي مهارة). `advance`
   يشغّل المهام الجاهزة واحدة بعد أخرى حتى موافقة مطلوبة أو فشل أو انتهاء؛ مهمة
   واحدة نشطة في كل لحظة. لا تبدأ مهمة إلا إذا كانت خطواتها المعتمدة هي نفسها
   في المهارة الآن. المهمة المنتهية `done` لا تُعاد أبداً. الفشل يمنع
   التابعين فقط (`blocked`) وتكمل المستقلة. `retry` يستأنف تشغيلاً قائماً دون
   تكرار خطواته الناجحة؛ وإن ضاع التشغيل (إعادة تشغيل الخادم) فتبدأ مهمة
   جديدة، وقد تُعاد خطوات القراءة، أما خطوة سبق أن نجحت وتحتاج موافقة
   فلا تُعاد إلا بـ `acknowledge_repeat=True` وبموافقة جديدة. الحالة محفوظة
   في SQLite؛ المطالبة بالمهمة ذرّية (`UPDATE ... WHERE status`) فلا تبدأ
   مرتين، وتشغيل ضائع يصير `interrupted` لا `running` كاذباً.
5. **التعلّم**: عند انتهاء الخطة (`done` أو `partial` أو `failed`) يُسجَّل
   `outcome` (النتيجة والنجاحات والإخفاقات وأسبابها منقّاة من الأسرار)، ويُشغَّل
   استخراج مكتبة الإجراءات صراحةً لتصير التشغيلات الجديدة أدلة على الأنماط.
   نتائج كل مهمة فرعية (`done`/`failed`) مربوطة بمصدرها (مهارة أو إجراء)
   وتغذّي اختيار الخطط التالية، وتظهر خطط سابقة مشابهة الهدف في `prior`
   معلومةً فقط. نجاح سابق ليس ضماناً.

القيود: لا خطوة تُنفَّذ إلا بعد `approve` الصريح، ولا موافقة تُتجاوز (الأدوات
`execute` تنتظر المستخدم في كل مرة)، ولا كود يُولَّد أو يُنفَّذ (الخطوات بيانات
تسمّي أدوات مسجّلة)، ولا حذف لمهارة أو تجربة أو إجراء أو سجل.
"""
from __future__ import annotations

import copy
import json
import re
import sqlite3
import time

from app.agent.failure_log import sanitize_secrets

MAX_SUBTASKS = 6
MAX_GOAL_CHARS = 1000
MAX_TITLE_CHARS = 100
MAX_TOTAL_STEPS = 40
BIAS_RANGE = 0.15
PRIOR_OVERLAP = 0.5
PRIOR_LIMIT = 3
LIST_LIMIT = 50
PLAN_STATUSES = ("draft", "approved", "running", "awaiting_confirmation",
                 "done", "partial", "failed", "cancelled")
TERMINAL = ("done", "failed", "stopped", "blocked", "stale")
BAD_DEP = ("failed", "stopped", "blocked", "stale")

_SEP = re.compile(
    r"(?P<seq>(?<!\w)(?:and then|after that|afterwards|then|وبعد ذلك|"
    r"بعد ذلك|بعدها|ومن ثم|ثم)(?!\w))|(?P<par>[;؛\n])|"
    r"(?P<num>(?<![\w.])\d{1,2}[.)]\s)", re.IGNORECASE)


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS composite_plans ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "goal TEXT NOT NULL,"
        "status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN "
        "('draft','approved','running','awaiting_confirmation','done',"
        "'partial','failed','cancelled')),"
        "problems TEXT NOT NULL DEFAULT '[]',"
        "warnings TEXT NOT NULL DEFAULT '[]',"
        "checks TEXT NOT NULL DEFAULT '[]',"
        "prior TEXT NOT NULL DEFAULT '[]',"
        "outcome TEXT,"
        "approval_note TEXT NOT NULL DEFAULT '',"
        "created REAL NOT NULL,"
        "updated REAL NOT NULL,"
        "approved_at REAL)"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS composite_subtasks ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "plan_id INTEGER NOT NULL,"
        "idx INTEGER NOT NULL,"
        "title TEXT NOT NULL,"
        "goal TEXT NOT NULL,"
        "depends_on TEXT NOT NULL DEFAULT '[]',"
        "source_kind TEXT NOT NULL DEFAULT 'none' CHECK(source_kind IN "
        "('skill','procedure','none')),"
        "source_id INTEGER,"
        "skill_id INTEGER,"
        "skill_version INTEGER,"
        "steps TEXT NOT NULL DEFAULT '[]',"
        "outputs TEXT NOT NULL DEFAULT '[]',"
        "approvals TEXT NOT NULL DEFAULT '[]',"
        "selection TEXT NOT NULL DEFAULT '{}',"
        "status TEXT NOT NULL DEFAULT 'pending',"
        "run_id TEXT,"
        "attempts INTEGER NOT NULL DEFAULT 0,"
        "ok_steps TEXT NOT NULL DEFAULT '[]',"
        "result TEXT NOT NULL DEFAULT '{}',"
        "updated REAL NOT NULL,"
        "UNIQUE(plan_id, idx))"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_composite_subtasks_source "
        "ON composite_subtasks(owner_id, source_kind, source_id)"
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


# ------------------------------------------------------------- 1. تحليل
def _clean_goal(text: str) -> str:
    return " ".join(text.split()).strip(" ,،.:-")


def split_goal(goal: str) -> list[dict]:
    """يقسّم الهدف بقواعد ثابتة. كل جزء: {goal, depends_on}. لا نموذج."""
    mem = _mem()
    parts, last, kind = [], 0, "par"
    for m in _SEP.finditer(goal):
        seg = _clean_goal(goal[last:m.start()])
        if mem.tokens(seg):
            parts.append((seg, kind))
        kind = "par" if m.group("par") else "seq"
        last = m.end()
    seg = _clean_goal(goal[last:])
    if mem.tokens(seg):
        parts.append((seg, kind))
    return [{"goal": g, "depends_on": [i - 1] if k == "seq" and i else []}
            for i, (g, k) in enumerate(parts)]


def _acyclic(deps: list[list[int]]) -> bool:
    left = {i: set(d) for i, d in enumerate(deps)}
    while left:
        free = [i for i, d in left.items() if not d]
        if not free:
            return False
        for i in free:
            del left[i]
        for d in left.values():
            d.difference_update(free)
    return True


class CompositePlanner:
    def __init__(self, store, runner, selector=None, library=None) -> None:
        from app.agent.procedure_library import ProcedureLibrary
        from app.agent.skill_selector import SkillSelector

        self.store = store
        self.runner = runner
        self.registry = runner.registry
        self.selector = selector or SkillSelector(store, self.registry)
        self.library = library or ProcedureLibrary(store, self.registry)

    # ------------------------------------------------------------ قراءة
    def _rows(self, sql: str, *args) -> list[dict]:
        conn = self.store._conn()
        try:
            return [dict(r) for r in conn.execute(sql, args).fetchall()]
        finally:
            conn.close()

    def analyze(self, owner_id: str, goal: str,
                subtasks: list | None = None) -> dict:
        """تقسيم الهدف إلى مهام فرعية باعتمادياتها. قراءة فقط."""
        self.store._validate_owner_id(owner_id)
        goal = _clean_goal(str(goal or ""))[:MAX_GOAL_CHARS]
        if not _mem().tokens(goal):
            raise ValueError("Goal cannot be empty")
        if subtasks:
            subs = self._explicit(subtasks)
        else:
            subs = split_goal(goal)
        if not subs:
            raise ValueError("No sub-task could be read from the goal")
        if len(subs) > MAX_SUBTASKS:
            raise ValueError(f"At most {MAX_SUBTASKS} sub-tasks are allowed; "
                             "split the request")
        if not _acyclic([s["depends_on"] for s in subs]):
            raise ValueError("The dependencies between sub-tasks form a "
                             "cycle")
        for i, s in enumerate(subs):
            s["index"] = i
            s["title"] = sanitize_secrets(s["goal"])[:MAX_TITLE_CHARS]
        return {"goal": goal, "subtasks": subs,
                "explicit": bool(subtasks), "executed": False}

    @staticmethod
    def _explicit(items: list) -> list[dict]:
        if not isinstance(items, list):
            raise ValueError("subtasks must be a list")
        out = []
        for i, it in enumerate(items):
            if not isinstance(it, dict) or not str(it.get("goal") or "").strip():
                raise ValueError(f"Sub-task {i}: a goal is required")
            deps = it.get("depends_on") or []
            if not isinstance(deps, list) or any(
                    isinstance(d, bool) or not isinstance(d, int)
                    or not 0 <= d < len(items) or d == i for d in deps):
                raise ValueError(f"Sub-task {i}: invalid depends_on")
            binds = it.get("bindings") or {}
            if not isinstance(binds, dict):
                raise ValueError(f"Sub-task {i}: bindings must be an object")
            pin = {k: it[k] for k in ("skill_id", "procedure_id")
                   if it.get(k) is not None}
            if len(pin) > 1 or any(isinstance(v, bool)
                                   or not isinstance(v, int)
                                   for v in pin.values()):
                raise ValueError(f"Sub-task {i}: pin one skill_id or "
                                 "procedure_id")
            out.append({"goal": _clean_goal(str(it["goal"]))[:MAX_GOAL_CHARS],
                        "depends_on": sorted(set(deps)), "bindings": binds,
                        "pin": pin})
        return out

    # ------------------------------------------------------------ 2. اختيار
    def _record(self, owner_id: str, kind: str, sid: int) -> dict:
        """نتائج مصدر داخل الخطط المركّبة (done / failed فقط)."""
        rows = self._rows(
            "SELECT status FROM composite_subtasks WHERE owner_id = ? AND "
            "source_kind = ? AND source_id = ? AND status IN "
            "('done','failed')", owner_id, kind, int(sid))
        ok = sum(r["status"] == "done" for r in rows)
        n = len(rows)
        smooth = (ok + 1) / (n + 2)
        return {"done": ok, "failed": n - ok, "smoothed_rate":
                round(smooth, 3),
                "bias": round(BIAS_RANGE * (smooth - 0.5) * 2, 3)}

    def _candidates(self, owner_id: str, sub: dict, plan_goal: str) -> list:
        """[(نوع، معرّف، درجة، خطوات | None، ما ينقص من مدخلات)] غير مرتبة."""
        from app.agent.skill_runner import parse_plan

        out, pin = [], sub.get("pin") or {}
        if pin.get("skill_id") is not None:
            sk = self.store.get_skill(owner_id, pin["skill_id"])
            steps, problems = parse_plan(sk["content"]) if sk else ([], ["-"])
            if not problems:
                out.append(("skill", sk["id"], 1.0, steps, [], sk["version"]))
            return out
        if pin.get("procedure_id") is None:
            try:
                sel = self.selector.select(owner_id, sub["goal"], limit=3)
            except ValueError:
                sel = {}
            items = ([sel["selected"]] + sel["alternatives"]
                     if sel.get("selected") else [])
            for it in items:
                sk = self.store.get_skill(owner_id, it["id"])
                steps, problems = parse_plan(sk["content"])
                if not problems:
                    out.append(("skill", sk["id"], it["score"], steps, [],
                                sk["version"]))
        if pin.get("procedure_id") is not None:
            ids = [(pin["procedure_id"], 1.0)]
        else:
            found = self.library.retrieve(
                owner_id, sub["goal"], context=plan_goal, limit=3)
            ids = [(p["id"], p["score"]) for p in found["procedures"]]
        for pid, score in ids:
            try:
                comp = self.library.compose(owner_id, pid,
                                            sub.get("bindings") or {})
            except KeyError:
                continue
            except ValueError as exc:
                missing = re.findall(r"missing input '(\w+)'", str(exc))
                out.append(("procedure", pid, score, None, missing or
                            [str(exc)[:200]], None))
                continue
            out.append(("procedure", pid, score, comp["plan"]["steps"], [],
                        None))
        return out

    def _choose(self, owner_id: str, sub: dict, plan_goal: str) -> dict:
        from app.agent.skill_runner import SkillPlanError, check_plan

        ranked, needs = [], []
        for kind, sid, score, steps, missing, ver in self._candidates(
                owner_id, sub, plan_goal):
            rec = self._record(owner_id, kind, sid)
            if steps is None:
                needs.append({"kind": kind, "id": sid, "missing": missing})
                continue
            try:
                check_plan(steps, self.registry)
            except SkillPlanError as exc:
                needs.append({"kind": kind, "id": sid,
                              "missing": exc.problems[:3]})
                continue
            ranked.append((round(score + rec["bias"], 3), kind == "skill",
                           sid, kind, steps, ver, score, rec))
        ranked.sort(key=lambda r: r[:3], reverse=True)
        if not ranked:
            return {"source_kind": "none", "source_id": None, "steps": [],
                    "selection": {"matched": False, "needs_input": needs}}
        adj, _, sid, kind, steps, ver, base, rec = ranked[0]
        return {"source_kind": kind, "source_id": sid,
                "source_version": ver, "steps": copy.deepcopy(steps),
                "selection": {
                    "matched": True, "score": base, "adjusted": adj,
                    "learned": rec, "needs_input": needs,
                    "alternatives": [{"kind": r[3], "id": r[2],
                                      "adjusted": r[0]}
                                     for r in ranked[1:4]]}}

    # ------------------------------------------------------------ 3. تركيب
    def plan(self, owner_id: str, goal: str,
             subtasks: list | None = None) -> dict:
        """يحلّل ويختار ويركّب خطة موحّدة ويحفظها `draft` غير نشطة. لا يُنفَّذ
        شيء ولا يُنشأ شيء غيرها. المشاكل المانعة في `problems`."""
        owner_id = self.store._validate_owner_id(owner_id)
        info = self.analyze(owner_id, goal, subtasks)
        subs = info["subtasks"]
        chosen = [self._choose(owner_id, s, info["goal"]) for s in subs]
        for s, c in zip(subs, chosen):
            c["outputs"] = [{"step": i + 1, "tool": st["tool"]}
                            for i, st in enumerate(c["steps"][-1:],
                                                   len(c["steps"]) - 1)]
            c["approvals"] = [i + 1 for i, st in enumerate(c["steps"])
                              if (t := self.registry.get(st["tool"]))
                              and t.needs_confirmation]
            c["bindings"] = s.get("bindings") or {}
        problems, warnings, checks = self._verify(subs, chosen)
        now = time.time()
        prior = self._prior(owner_id, info["goal"])
        conn = self.store._conn()
        try:
            with conn:
                pid = conn.execute(
                    "INSERT INTO composite_plans (owner_id, goal, problems,"
                    " warnings, checks, prior, created, updated) VALUES "
                    "(?,?,?,?,?,?,?,?)",
                    (owner_id, info["goal"],
                     json.dumps(problems, ensure_ascii=False),
                     json.dumps(warnings, ensure_ascii=False),
                     json.dumps(checks, ensure_ascii=False),
                     json.dumps(prior, ensure_ascii=False), now, now)
                ).lastrowid
                for s, c in zip(subs, chosen):
                    conn.execute(
                        "INSERT INTO composite_subtasks (owner_id, plan_id,"
                        " idx, title, goal, depends_on, source_kind,"
                        " source_id, skill_id, skill_version, steps,"
                        " outputs, approvals, selection, updated) VALUES "
                        "(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        (owner_id, pid, s["index"], s["title"],
                         sanitize_secrets(s["goal"]),
                         json.dumps(s["depends_on"]), c["source_kind"],
                         c["source_id"],
                         c["source_id"] if c["source_kind"] == "skill"
                         else None, c.get("source_version"),
                         json.dumps(c["steps"], ensure_ascii=False),
                         json.dumps(c["outputs"]), json.dumps(c["approvals"]),
                         json.dumps({**c["selection"],
                                     "bindings": c["bindings"]},
                                    ensure_ascii=False), now))
        finally:
            conn.close()
        return self.get(owner_id, pid, sync=False)

    def _verify(self, subs: list, chosen: list):
        """فحص توافق الخطة الموحّدة: (مشاكل مانعة، تنبيهات، فحوص)."""
        problems, warnings, checks = [], [], []

        def add(name, ok, detail):
            checks.append({"name": name, "ok": bool(ok), "detail": detail})
            if not ok:
                problems.append(f"{name}: {detail}")

        unmatched = [s["index"] for s, c in zip(subs, chosen)
                     if c["source_kind"] == "none"]
        add("subtasks_matched", not unmatched,
            "every sub-task has a skill or procedure" if not unmatched
            else "no usable skill or procedure for sub-task(s) "
                 f"{unmatched}; see needs_input")
        total = sum(len(c["steps"]) for c in chosen)
        add("step_budget", total <= MAX_TOTAL_STEPS,
            f"{total} of {MAX_TOTAL_STEPS} steps")
        add("dependencies_acyclic",
            _acyclic([s["depends_on"] for s in subs]), "no cycles")
        broken = [(s["index"], d) for s, c in zip(subs, chosen)
                  for d in s["depends_on"] if not chosen[d]["outputs"]]
        add("dependency_outputs", not broken,
            "every sub-task that others depend on produces a result"
            if not broken else f"no output to depend on: {broken}")
        for s, c in zip(subs, chosen):
            for d in s["depends_on"]:
                a, b = chosen[d]["bindings"], c["bindings"]
                diff = sorted(k for k in set(a) & set(b) if a[k] != b[k])
                if diff:
                    warnings.append(
                        f"Sub-task {s['index']} depends on {d} but uses "
                        f"different values for input(s) {diff}; results are "
                        "never piped between sub-tasks, so check they are "
                        "meant to differ.")
        approvals = {s["index"]: c["approvals"]
                     for s, c in zip(subs, chosen) if c["approvals"]}
        checks.append({"name": "approvals", "ok": True, "detail":
                       f"steps that need your approval: {approvals}"
                       if approvals else "no step needs approval"})
        return problems, warnings, checks

    def _prior(self, owner_id: str, goal: str) -> list[dict]:
        """خطط سابقة مشابهة الهدف ونتائجها، معلومة فقط."""
        mem = _mem()
        wanted = mem.tokens(goal)
        found = []
        for p in self._rows(
                "SELECT id, goal, status, outcome FROM composite_plans "
                "WHERE owner_id = ? AND outcome IS NOT NULL ORDER BY id "
                "DESC LIMIT 200", owner_id):
            hit = len(wanted & mem.tokens(p["goal"])) / len(wanted)
            if hit >= PRIOR_OVERLAP:
                oc = _json(p["outcome"], {})
                found.append((hit, p["id"], {
                    "plan_id": p["id"], "status": p["status"],
                    "similarity": round(hit, 2),
                    "failed": oc.get("failed", [])[:3]}))
        found.sort(key=lambda f: f[:2], reverse=True)
        return [f[2] for f in found[:PRIOR_LIMIT]]

    # ------------------------------------------------------------ عرض
    def _subs(self, owner_id: str, plan_id: int) -> list[dict]:
        out = []
        for r in self._rows("SELECT * FROM composite_subtasks WHERE "
                            "owner_id = ? AND plan_id = ? ORDER BY idx",
                            owner_id, int(plan_id)):
            for k, d in (("depends_on", []), ("steps", []), ("outputs", []),
                         ("approvals", []), ("selection", {}),
                         ("ok_steps", []), ("result", {})):
                r[k] = _json(r[k], d)
            out.append(r)
        return out

    def get(self, owner_id: str, plan_id: int, sync: bool = True,
            ) -> dict | None:
        """الخطة بمهامها الفرعية وحالتها. `sync` يطابق حالة المهام مع
        تشغيلاتها الحيّة (لا يبدأ شيئاً)."""
        owner_id = self.store._validate_owner_id(owner_id)
        if sync and self._plan_row(owner_id, plan_id):
            self._sync(owner_id, int(plan_id))
        row = self._plan_row(owner_id, plan_id)
        if row is None:
            return None
        for k, d in (("problems", []), ("warnings", []), ("checks", []),
                     ("prior", [])):
            row[k] = _json(row[k], d)
        row["outcome"] = _json(row["outcome"], None)
        subs = self._subs(owner_id, plan_id)
        done = sum(s["status"] == "done" for s in subs)
        return {**row, "subtasks": subs,
                "progress": {"done": done, "total": len(subs)},
                "next_action": self._next_action(row, subs)}

    def _plan_row(self, owner_id: str, plan_id: int) -> dict | None:
        rows = self._rows("SELECT * FROM composite_plans WHERE id = ? AND "
                          "owner_id = ?", int(plan_id), owner_id)
        return rows[0] if rows else None

    @staticmethod
    def _next_action(plan: dict, subs: list) -> str:
        st = plan["status"]
        if st == "draft":
            return ("Fix the problems and plan again." if
                    _json(plan["problems"], []) else
                    "Review the plan, then approve it with confirm=true.")
        for s in subs:
            if s["status"] == "awaiting_confirmation" and s["run_id"]:
                return (f"Approve or reject the pending step of run "
                        f"{s['run_id']} (sub-task {s['idx']}) with "
                        "/skill-runs/{run_id}/confirm, then advance.")
        return {"approved": "Advance the plan to start it.",
                "running": "Advance the plan to continue.",
                "partial": "Retry a failed sub-task or accept the result.",
                "failed": "Retry a failed sub-task or plan again.",
                "done": "Finished.", "cancelled": "Cancelled."}.get(st, "")

    def list(self, owner_id: str, status: str | None = None,
             limit: int = 20) -> list[dict]:
        owner_id = self.store._validate_owner_id(owner_id)
        if status is not None and status not in PLAN_STATUSES:
            raise ValueError("Invalid status")
        try:
            limit = max(1, min(int(limit), LIST_LIMIT))
        except (TypeError, ValueError):
            limit = 20
        sql, args = ("SELECT id, goal, status, created, updated FROM "
                     "composite_plans WHERE owner_id = ?"), [owner_id]
        if status:
            sql, args = sql + " AND status = ?", args + [status]
        return self._rows(sql + " ORDER BY id DESC LIMIT ?", *args, limit)

    # ------------------------------------------------------------ 4. إدارة
    def approve(self, owner_id: str, plan_id: int, note: str = "",
                confirm: bool = False) -> dict:
        """اعتماد المستخدم الصريح (`confirm=True`). يعيد الفحص كاملاً على
        الحال الراهنة (المصادر لم تتغيّر والأدوات متصلة)، وينشئ للإجراءات
        مهارة بنص الخطة المعتمدة. لا يشغّل شيئاً."""
        from app.agent.skill_runner import (SkillPlanError, check_plan,
                                            parse_plan)

        if confirm is not True:
            raise ValueError("Explicit user approval is required "
                             "(confirm=true)")
        owner_id = self.store._validate_owner_id(owner_id)
        plan = self.get(owner_id, plan_id, sync=False)
        if plan is None:
            raise KeyError("Plan not found")
        if plan["status"] != "draft":
            raise ValueError(f"The plan is already {plan['status']}")
        if plan["problems"]:
            raise ValueError("The plan has problems: "
                             + "; ".join(plan["problems"]))
        # إعادة فحص كل مهمة قبل أي إنشاء
        for s in plan["subtasks"]:
            try:
                check_plan(s["steps"], self.registry)
            except SkillPlanError as exc:
                raise ValueError(f"Sub-task {s['idx']} no longer passes the"
                                 f" check: {'; '.join(exc.problems)}") \
                    from None
            if s["source_kind"] == "skill":
                sk = self.store.get_skill(owner_id, s["source_id"])
                cur = parse_plan(sk["content"])[0] if sk else None
                if cur != s["steps"] or sk["version"] != s["skill_version"]:
                    raise ValueError(f"Sub-task {s['idx']}: the skill "
                                     "changed since the plan; plan again")
            elif (p := self.library.get(owner_id, s["source_id"])) is None \
                    or p["status"] != "active":
                raise ValueError(f"Sub-task {s['idx']}: the procedure is "
                                 "no longer available; plan again")
        created = {}
        for s in plan["subtasks"]:
            if s["source_kind"] != "procedure":
                continue
            sk = self.store.add_skill(
                owner_id,
                f"Plan {plan['id']}.{s['idx'] + 1}: {s['title']}"[:80],
                f"From procedure #{s['source_id']} in composite plan "
                f"{plan['id']}",
                json.dumps({"idrici_skill": 1, "steps": s["steps"]},
                           ensure_ascii=False))
            created[s["idx"]] = (sk["id"], self.store.get_skill(
                owner_id, sk["id"])["version"])
        now = time.time()
        conn = self.store._conn()
        try:
            with conn:
                conn.execute("BEGIN IMMEDIATE")
                n = conn.execute(
                    "UPDATE composite_plans SET status = 'approved', "
                    "approved_at = ?, updated = ?, approval_note = ? WHERE "
                    "id = ? AND owner_id = ? AND status = 'draft'",
                    (now, now, sanitize_secrets(note)[:300], plan["id"],
                     owner_id)).rowcount
                if n != 1:
                    raise ValueError("The plan is no longer a draft")
                for idx, (sid, ver) in created.items():
                    conn.execute(
                        "UPDATE composite_subtasks SET skill_id = ?, "
                        "skill_version = ? WHERE plan_id = ? AND idx = ?",
                        (sid, ver, plan["id"], idx))
        finally:
            conn.close()
        self._sync(owner_id, plan["id"])
        return self.get(owner_id, plan["id"], sync=False)

    def _set_sub(self, conn, owner_id: str, sub_id: int, **fields) -> None:
        cols = ", ".join(f"{k} = ?" for k in fields)
        vals = [json.dumps(v, ensure_ascii=False)
                if isinstance(v, (list, dict)) else v
                for v in fields.values()]
        conn.execute(f"UPDATE composite_subtasks SET {cols}, updated = ? "
                     "WHERE id = ? AND owner_id = ?",
                     (*vals, time.time(), sub_id, owner_id))

    def _sync(self, owner_id: str, plan_id: int) -> None:
        """يطابق حالة المهام مع تشغيلاتها، ويحسب الجاهزية والحجب، وحالة الخطة،
        ويسجّل النتيجة عند الانتهاء. لا يبدأ تشغيلاً."""
        plan = self._plan_row(owner_id, plan_id)
        if plan is None or plan["status"] in ("draft", "cancelled"):
            return
        subs = self._subs(owner_id, plan_id)
        conn = self.store._conn()
        try:
            with conn:
                for s in subs:
                    if s["status"] in ("running", "awaiting_confirmation") \
                            and s["run_id"]:
                        self._mirror(conn, owner_id, s)
                subs = self._subs_in(conn, owner_id, plan_id)
                by = {s["idx"]: s["status"] for s in subs}
                for s in subs:
                    if s["status"] not in ("pending", "ready", "blocked"):
                        continue
                    deps = [by[d] for d in s["depends_on"]]
                    new = ("blocked" if any(d in BAD_DEP for d in deps)
                           else "ready" if all(d == "done" for d in deps)
                           else "pending")
                    if new != s["status"]:
                        self._set_sub(conn, owner_id, s["id"], status=new)
                        by[s["idx"]] = new
                status = self._plan_status(plan, list(by.values()))
                if status != plan["status"]:
                    conn.execute(
                        "UPDATE composite_plans SET status = ?, updated = ?"
                        " WHERE id = ?", (status, time.time(), plan_id))
        finally:
            conn.close()
        if status in ("done", "partial", "failed"):
            self._learn(owner_id, plan_id, status)

    def _subs_in(self, conn, owner_id: str, plan_id: int) -> list[dict]:
        out = []
        for r in conn.execute(
                "SELECT * FROM composite_subtasks WHERE owner_id = ? AND "
                "plan_id = ? ORDER BY idx", (owner_id, plan_id)).fetchall():
            r = dict(r)
            r["depends_on"] = _json(r["depends_on"], [])
            out.append(r)
        return out

    @staticmethod
    def _plan_status(plan: dict, sts: list[str]) -> str:
        if "awaiting_confirmation" in sts:
            return "awaiting_confirmation"
        if "running" in sts:
            return "running"
        if all(s == "done" for s in sts):
            return "done"
        if all(s in TERMINAL for s in sts):
            return "partial" if "done" in sts else "failed"
        started = any(s in TERMINAL or s == "interrupted" for s in sts)
        return "running" if started else "approved"

    def _mirror(self, conn, owner_id: str, s: dict) -> None:
        """يعكس حالة تشغيل حيّ في المهمة الفرعية. التشغيل الضائع (إعادة
        تشغيل الخادم أو انتهاء صلاحيته) يجعلها `interrupted` لا `running`."""
        run = self.runner.runs.get(s["run_id"], owner_id)
        if run is None:
            self._set_sub(conn, owner_id, s["id"], status="interrupted")
            return
        ok = sorted(self.runner._ok_steps(run))
        failed = [{"step": r["plan_step"], "tool": r["tool"],
                   "reason": sanitize_secrets(r["result"])[:200]}
                  for r in run.results
                  if r["attempt"] == run.attempt
                  and r["status"] in ("failed", "rejected")]
        result = {"ok": len(ok), "total": len(run.plan), "failed": failed,
                  "pending": ({"step": run.pending["step"],
                               "tool": run.pending["tool"]}
                              if run.pending else None)}
        status = {"done": "done", "failed": "failed", "stopped": "stopped",
                  "awaiting_confirmation": "awaiting_confirmation",
                  "running": "running"}.get(run.status, "running")
        self._set_sub(conn, owner_id, s["id"], status=status, ok_steps=ok,
                      result=result, attempts=run.attempt)

    async def _launch(self, owner_id: str, plan: dict, s: dict,
                      allowed: tuple, ack: bool = False) -> None:
        """يبدأ مهمة فرعية بعد مطالبة ذرّية بحالتها. أي فشل يعيد الحالة."""
        from app.agent.skill_runner import SkillPlanError, parse_plan

        sk = self.store.get_skill(owner_id, s["skill_id"])
        cur = parse_plan(sk["content"])[0] if sk else None
        if cur != s["steps"]:
            conn = self.store._conn()
            try:
                with conn:
                    self._set_sub(conn, owner_id, s["id"], status="stale")
            finally:
                conn.close()
            raise ValueError(f"Sub-task {s['idx']}: its skill no longer "
                             "matches the approved steps; plan again")
        repeats = sorted(set(s["ok_steps"]) & set(s["approvals"]))
        if s["run_id"] and repeats and not ack:
            raise ValueError(
                f"Steps {repeats} already ran and change something; run "
                "them again only with acknowledge_repeat=true")
        conn = self.store._conn()
        try:
            with conn:
                n = conn.execute(
                    "UPDATE composite_subtasks SET status = 'running', "
                    "updated = ? WHERE id = ? AND owner_id = ? AND status "
                    f"IN ({','.join('?' * len(allowed))})",
                    (time.time(), s["id"], owner_id, *allowed)).rowcount
        finally:
            conn.close()
        if n != 1:
            raise ValueError(f"Sub-task {s['idx']} is not startable now")
        try:
            run = await self.runner.start(owner_id, sk)
        except SkillPlanError as exc:
            self._revert(owner_id, s)
            raise ValueError("; ".join(exc.problems)) from None
        except Exception:
            self._revert(owner_id, s)
            raise
        conn = self.store._conn()
        try:
            with conn:
                self._set_sub(conn, owner_id, s["id"], run_id=run.id,
                              attempts=run.attempt)
        finally:
            conn.close()

    def _revert(self, owner_id: str, s: dict) -> None:
        conn = self.store._conn()
        try:
            with conn:
                self._set_sub(conn, owner_id, s["id"], status=s["status"])
        finally:
            conn.close()

    async def advance(self, owner_id: str, plan_id: int) -> dict:
        """يشغّل المهام الجاهزة واحدة بعد أخرى حتى موافقة مطلوبة أو فشل أو
        انتهاء. مهمة واحدة نشطة فقط، والمنتهية لا تُعاد. الأدوات `execute`
        تنتظر موافقة المستخدم عبر `/skill-runs/{id}/confirm` كالمعتاد."""
        owner_id = self.store._validate_owner_id(owner_id)
        plan = self.get(owner_id, plan_id)
        if plan is None:
            raise KeyError("Plan not found")
        if plan["status"] == "draft":
            raise ValueError("Approve the plan first (confirm=true)")
        if plan["status"] == "cancelled":
            raise ValueError("The plan was cancelled")
        for _ in range(MAX_SUBTASKS):
            plan = self.get(owner_id, plan_id)
            if plan["status"] in ("awaiting_confirmation", "running") \
                    and any(s["status"] in ("running",
                                            "awaiting_confirmation")
                            for s in plan["subtasks"]):
                break
            nxt = next((s for s in plan["subtasks"]
                        if s["status"] == "ready"), None)
            if nxt is None:
                break
            await self._launch(owner_id, plan, nxt, ("ready",))
            after = self.get(owner_id, plan_id)
            if after["subtasks"][nxt["idx"]]["status"] != "done":
                break
        return self.get(owner_id, plan_id)

    async def retry(self, owner_id: str, plan_id: int, idx: int,
                    acknowledge_repeat: bool = False) -> dict:
        """إعادة محاولة مهمة فرعية فاشلة أو موقوفة أو منقطعة. التشغيل القائم
        يُستأنف دون تكرار خطواته الناجحة (`SkillRunner.resume`)؛ والضائع يبدأ
        تشغيلاً جديداً (قد تُعاد خطوات القراءة؛ أما ما غيّر شيئاً فبإقرار
        صريح وموافقة جديدة)."""
        from app.agent.skill_runner import SkillPlanError

        owner_id = self.store._validate_owner_id(owner_id)
        plan = self.get(owner_id, plan_id)
        if plan is None:
            raise KeyError("Plan not found")
        if plan["status"] in ("draft", "cancelled", "done"):
            raise ValueError(f"The plan is {plan['status']}")
        s = next((x for x in plan["subtasks"] if x["idx"] == int(idx)), None)
        if s is None:
            raise KeyError("Sub-task not found")
        if s["status"] not in ("failed", "stopped", "interrupted"):
            raise ValueError(f"Sub-task {idx} is {s['status']}; only a "
                             "failed, stopped or interrupted one is retried")
        run = (self.runner.runs.get(s["run_id"], owner_id)
               if s["run_id"] else None)
        if run is not None and run.status in ("failed", "stopped"):
            try:
                await self.runner.resume(owner_id, run.id)
            except SkillPlanError as exc:
                raise ValueError("; ".join(exc.problems)) from None
            conn = self.store._conn()
            try:
                with conn:
                    self._set_sub(conn, owner_id, s["id"], status="running")
            finally:
                conn.close()
        else:
            await self._launch(owner_id, plan, s, (s["status"],),
                               acknowledge_repeat)
        return self.get(owner_id, plan_id)

    def cancel(self, owner_id: str, plan_id: int) -> dict:
        """يوقف بدء أي مهمة جديدة. المهام التي لم تبدأ تصير `skipped`، وتشغيل
        قائم ينتظر موافقة يبقى بيد المستخدم (يرفضه أو يوافق)."""
        owner_id = self.store._validate_owner_id(owner_id)
        plan = self.get(owner_id, plan_id)
        if plan is None:
            raise KeyError("Plan not found")
        if plan["status"] in ("done", "partial", "failed", "cancelled"):
            raise ValueError(f"The plan is already {plan['status']}")
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "UPDATE composite_subtasks SET status = 'skipped', "
                    "updated = ? WHERE plan_id = ? AND owner_id = ? AND "
                    "status IN ('pending','ready','blocked')",
                    (time.time(), plan["id"], owner_id))
                conn.execute(
                    "UPDATE composite_plans SET status = 'cancelled', "
                    "updated = ? WHERE id = ? AND owner_id = ?",
                    (time.time(), plan["id"], owner_id))
        finally:
            conn.close()
        return self.get(owner_id, plan["id"], sync=False)

    # ------------------------------------------------------------ 5. تعلّم
    def _learn(self, owner_id: str, plan_id: int, status: str) -> None:
        """يسجّل نتيجة الخطة، ويشغّل استخراج المكتبة صراحةً لتصير تشغيلاتها
        أدلة على الأنماط. لا يغيّر مهارة ولا خطة. أي خطأ فيه لا يوقف شيئاً."""
        subs = self._subs(owner_id, plan_id)
        outcome = {
            "status": status,
            "done": [s["idx"] for s in subs if s["status"] == "done"],
            "failed": [{"idx": s["idx"], "title": s["title"],
                        "source": f"{s['source_kind']}:{s['source_id']}",
                        "reasons": [f.get("reason", "") for f in
                                    (s["result"].get("failed") or [])][:2]}
                       for s in subs if s["status"] == "failed"],
            "blocked": [s["idx"] for s in subs if s["status"] == "blocked"],
            "stopped": [s["idx"] for s in subs if s["status"] == "stopped"],
            "caveat": "A recorded result is an observation, not a "
                      "guarantee for the next plan."}
        conn = self.store._conn()
        try:
            with conn:
                conn.execute("UPDATE composite_plans SET outcome = ?, "
                             "updated = ? WHERE id = ? AND owner_id = ?",
                             (json.dumps(outcome, ensure_ascii=False),
                              time.time(), plan_id, owner_id))
        finally:
            conn.close()
        try:
            self.library.extract(owner_id)
        except Exception:  # noqa: BLE001
            pass

    def lessons(self, owner_id: str, limit: int = 20) -> dict:
        """ما سُجّل من الخطط المركّبة: نتائج كل مصدر (مهارة أو إجراء) وآخر
        النتائج. قراءة فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        rows = self._rows(
            "SELECT source_kind, source_id, status, COUNT(*) AS n FROM "
            "composite_subtasks WHERE owner_id = ? AND source_kind <> "
            "'none' AND status IN ('done','failed') GROUP BY source_kind, "
            "source_id, status", owner_id)
        agg: dict[tuple, dict] = {}
        for r in rows:
            a = agg.setdefault((r["source_kind"], r["source_id"]), {
                "kind": r["source_kind"], "id": r["source_id"], "done": 0,
                "failed": 0})
            a[r["status"]] = r["n"]
        sources = []
        for a in agg.values():
            n = a["done"] + a["failed"]
            sources.append({**a, "smoothed_rate": round(
                (a["done"] + 1) / (n + 2), 3), "guarantee": False})
        sources.sort(key=lambda a: (-a["smoothed_rate"], a["kind"], a["id"]))
        try:
            limit = max(1, min(int(limit), LIST_LIMIT))
        except (TypeError, ValueError):
            limit = 20
        plans = [{"plan_id": p["id"], "goal": p["goal"][:120],
                  "outcome": _json(p["outcome"], None)}
                 for p in self._rows(
                     "SELECT id, goal, outcome FROM composite_plans WHERE "
                     "owner_id = ? AND outcome IS NOT NULL ORDER BY id "
                     "DESC LIMIT ?", owner_id, limit)]
        return {"sources": sources, "plans": plans}
