"""إدارة الأهداف والمشاريع: التسجيل والتقسيم وحفظ التقدم والاستئناف والتعلّم (B103).

طبقة فوق ما هو موجود، بلا نظام ذاكرة موازٍ ولا تنفيذ فيها:

* قاعدة البيانات هي SQLite الحالية نفسها (`MemoryStore._conn`). الجداول المضافة
  ثلاثة فقط (CREATE TABLE IF NOT EXISTS) لأن شيئاً منها لم يكن موجوداً:
  `goals` (الهدف وأولويته وحالته ونتيجته المطلوبة) و`goal_tasks` (المراحل
  والمهام وشروط إنجازها) و`goal_events` (سجل التقدم: قرارات وملفات ومهارات
  وتعطّلات وتحققات، **إلحاق فقط** بمشغّلين يمنعان التعديل والحذف على مستوى
  القاعدة).
* لا تُكرَّر وظائف قائمة: تقسيم النص إلى مهام يستعمل `split_goal` من
  `composite_planner`؛ وشروط الإنجاز الآلية تُقرأ من `composite_plans` و
  `skill_run_log` الموجودين؛ والقرارات تُربط بـ `brain_decisions`؛ والمهارات
  بـ `skills`؛ والدروس تُحفظ في `experiences` القائم (لا جدول دروس)؛ وإخفاقات
  المهارات تُقرأ من `execution_failures`.
* لا تنفيذ لأي أداة ولا قراءة لأي ملف: الملفات تُسجَّل مساراً نصياً فقط.

المراحل الخمس:

1. **إدارة الأهداف** (`create_goal`، `list`، `get`، `set_goal_status`): أفق
   `long` أو `short`، أولوية 1 (الأعلى) إلى 5، حالة، ونتيجة مطلوبة، وشروط
   إنجاز على مستوى الهدف، وربط اختياري بهدف أب وبقرار B101 وبخطة مركّبة.
2. **التقسيم** (`breakdown`): مراحل متتابعة (لا تبدأ مهام مرحلة قبل اكتمال التي
   قبلها) ومهام لها اعتماديات وشرط إنجاز واضح. أنواع الشروط: `manual` (موافقتك
   الصريحة ودليل نصي)، `plan` (خطة مركّبة حالتها `done` وكل مهامها الفرعية
   `done`)، `skill_run` (تشغيل مهارة ناجح مسجَّل بعد إنشاء المهمة). دون تقسيم
   صريح يُشتق تقسيم بسيط من نص الهدف بقواعد ثابتة بلا نموذج.
3. **حفظ التقدم** (`record_progress`، `update_task`، `complete_task`): كل ما
   اكتمل وما تعطّل ولماذا، والقرارات (مع ما استبدلته)، والملفات، والمهارات
   المستخدمة. لا تُعدّل الأحداث ولا تُحذف.
4. **الاستئناف** (`resume`، `start_session`، `sync_verified`): تُبنى الحالة من
   القاعدة وحدها: المنجَز (لا يُعاد)، والجاري (يُتحقق منه قبل العمل)، والمتعطّل،
   والجاهز، والخطوة التالية بقواعد ثابتة. مهمة شرطها الآلي متحقق فعلاً تظهر
   «سجّل الإكمال» بدل إعادة تنفيذها.
5. **التعلّم** (`analyze_lessons`، `save_lessons`، `insights`): دروس تُشتق من
   سجل الهدف فقط (نجاحات بشرط متحقق، وتعطّلات، وتحققات فاشلة، وإخفاقات مهارات،
   وقرارات استُبدلت) مربوطة بالهدف والمهارات والأدلة. الحفظ في `experiences`
   (`proposed` للنجاح و`failed` للإخفاق) لا يتم إلا بـ `confirm=True`. وعند هدف
   جديد تُعرض دروس مشابهة سابقة **معلومةً فقط** (`guarantee: False`).

القيود: لا اكتمال مهمة أو هدف دون تحقق من شرطه، ولا إغلاق/إلغاء هدف دون
`confirm=True`، ولا حذف لأي هدف أو مهمة أو حدث، ولا أسرار في أي نص، ولا يعمل
شيء من تلقاء نفسه.
"""
from __future__ import annotations

import json
import re
import sqlite3
import time
from contextlib import contextmanager

from app.agent.failure_log import sanitize_secrets

HORIZONS = ("long", "short")
GOAL_STATUSES = ("active", "blocked", "paused", "done", "cancelled")
OPEN_STATUSES = ("active", "blocked", "paused")
TASK_STATUSES = ("pending", "in_progress", "blocked", "done")
EVENT_KINDS = ("goal_created", "status", "task_added", "task_status",
               "task_done", "verification", "decision", "file", "skill",
               "note", "resume", "lesson")
PROGRESS_KINDS = ("decision", "file", "skill", "note")
CONDITION_TYPES = ("manual", "plan", "skill_run")
FILE_ROLES = ("input", "output", "modified", "reference")

MAX_TITLE = 200
MAX_TEXT = 1000
MAX_PHASES = 8
MAX_TASKS_PER_CALL = 30
MAX_TASKS_PER_GOAL = 60
MAX_CONDITIONS = 10
LIST_LIMIT = 50
EVENT_LIMIT = 200
MIN_INSIGHT_SCORE = 0.2


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS goals ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "parent_id INTEGER,"
        "title TEXT NOT NULL,"
        "norm_title TEXT NOT NULL,"
        "horizon TEXT NOT NULL DEFAULT 'short' "
        "CHECK(horizon IN ('long','short')),"
        "priority INTEGER NOT NULL DEFAULT 3 "
        "CHECK(priority BETWEEN 1 AND 5),"
        "status TEXT NOT NULL DEFAULT 'active' CHECK(status IN "
        "('active','blocked','paused','done','cancelled')),"
        "desired_result TEXT NOT NULL,"
        "conditions TEXT NOT NULL DEFAULT '[]',"
        "decision_id INTEGER,"
        "plan_id INTEGER,"
        "status_reason TEXT NOT NULL DEFAULT '',"
        "closing_evidence TEXT NOT NULL DEFAULT '',"
        "created REAL NOT NULL,"
        "updated REAL NOT NULL,"
        "closed REAL)"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_goals_owner "
        "ON goals(owner_id, status, priority)"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS goal_tasks ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "goal_id INTEGER NOT NULL,"
        "phase_seq INTEGER NOT NULL,"
        "phase_title TEXT NOT NULL,"
        "seq INTEGER NOT NULL,"
        "title TEXT NOT NULL,"
        "status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN "
        "('pending','in_progress','blocked','done')),"
        "depends_on TEXT NOT NULL DEFAULT '[]',"
        "done_condition TEXT NOT NULL DEFAULT '{}',"
        "block_reason TEXT NOT NULL DEFAULT '',"
        "proof TEXT NOT NULL DEFAULT '{}',"
        "created REAL NOT NULL,"
        "updated REAL NOT NULL,"
        "done_at REAL,"
        "UNIQUE(goal_id, seq))"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_goal_tasks_goal "
        "ON goal_tasks(goal_id, phase_seq, seq)"
    )
    conn.execute(
        "CREATE TABLE IF NOT EXISTS goal_events ("
        "id INTEGER PRIMARY KEY AUTOINCREMENT,"
        "owner_id TEXT NOT NULL,"
        "goal_id INTEGER NOT NULL,"
        "task_id INTEGER,"
        "kind TEXT NOT NULL CHECK(kind IN ('goal_created','status',"
        "'task_added','task_status','task_done','verification','decision',"
        "'file','skill','note','resume','lesson')),"
        "summary TEXT NOT NULL DEFAULT '',"
        "data TEXT NOT NULL DEFAULT '{}',"
        "created REAL NOT NULL)"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_goal_events_goal "
        "ON goal_events(goal_id, id)"
    )
    # سجل التقدم تاريخ لا يُغيَّر: يُمنع التعديل والحذف على مستوى القاعدة.
    conn.execute(
        "CREATE TRIGGER IF NOT EXISTS goal_events_no_update "
        "BEFORE UPDATE ON goal_events BEGIN "
        "SELECT RAISE(ABORT, 'goal_events is append-only'); END"
    )
    conn.execute(
        "CREATE TRIGGER IF NOT EXISTS goal_events_no_delete "
        "BEFORE DELETE ON goal_events BEGIN "
        "SELECT RAISE(ABORT, 'goal_events is append-only'); END"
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


def _norm(text: str) -> str:
    return " ".join((text or "").lower().split())


def _text(value, name: str, limit: int = MAX_TEXT,
          required: bool = True) -> str:
    """ينظّف نصاً ويرفض الفارغ المطلوب والطويل وقيمة تشبه سراً، وينقّي الباقي."""
    value = " ".join(str(value or "").split())
    if required and not value:
        raise ValueError(f"{name}: مطلوب")
    if len(value) > limit:
        raise ValueError(f"{name}: أطول من {limit} حرفاً")
    if value and _mem()._SECRET_VALUES.search(value):
        # قيمة تشبه مفتاحاً أو رمزاً فعلياً: لا تُخزَّن إطلاقاً.
        raise ValueError(f"{name}: يبدو سراً ولا يُخزَّن")
    # كلمات عادية مثل «المفتاح» لا تُرفض؛ تُنقّى القيم المسمّاة (مفتاح=قيمة).
    return sanitize_secrets(value)


def _int(value, name: str, low: int = 1, high: int | None = None) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError(f"{name}: عدد صحيح مطلوب")
    if value < low or (high is not None and value > high):
        raise ValueError(f"{name}: خارج المدى المسموح")
    return value


@contextmanager
def _tx(conn: sqlite3.Connection):
    """معاملة كتابة واحدة بقفل مبكر: التحقق والتحديث معاً أو لا شيء."""
    conn.execute("BEGIN IMMEDIATE")
    try:
        yield
    except BaseException:
        conn.rollback()
        raise
    else:
        conn.commit()


class ProjectGoals:
    def __init__(self, store) -> None:
        self.store = store

    # ------------------------------------------------------------ مساعدات
    def _owner(self, owner_id: str) -> str:
        return self.store._validate_owner_id(owner_id)

    def _event(self, conn, owner_id: str, goal_id: int, kind: str,
               summary: str = "", task_id: int | None = None,
               data: dict | None = None) -> int:
        return conn.execute(
            "INSERT INTO goal_events (owner_id, goal_id, task_id, kind,"
            " summary, data, created) VALUES (?,?,?,?,?,?,?)",
            (owner_id, goal_id, task_id, kind,
             sanitize_secrets(summary)[:MAX_TEXT],
             json.dumps(data or {}, ensure_ascii=False), time.time()),
        ).lastrowid

    def _goal_row(self, conn, owner_id: str, goal_id: int):
        row = conn.execute(
            "SELECT * FROM goals WHERE id = ? AND owner_id = ?",
            (goal_id, owner_id)).fetchone()
        if row is None:
            raise KeyError("الهدف غير موجود")
        return row

    def _task_row(self, conn, owner_id: str, task_id: int):
        row = conn.execute(
            "SELECT * FROM goal_tasks WHERE id = ? AND owner_id = ?",
            (task_id, owner_id)).fetchone()
        if row is None:
            raise KeyError("المهمة غير موجودة")
        return row

    @staticmethod
    def _goal_dict(row) -> dict:
        d = dict(row)
        d["conditions"] = _json(d.get("conditions"), [])
        d.pop("norm_title", None)
        return d

    @staticmethod
    def _task_dict(row) -> dict:
        d = dict(row)
        d["depends_on"] = _json(d.get("depends_on"), [])
        d["done_condition"] = _json(d.get("done_condition"), {})
        d["proof"] = _json(d.get("proof"), {})
        return d

    def _require_open(self, goal_row) -> None:
        if goal_row["status"] not in OPEN_STATUSES:
            raise ValueError("الهدف مغلق (منجز أو ملغى) ولا يقبل هذا التغيير")

    # -------------------------------------------------- شروط الإنجاز
    def _condition(self, conn, owner_id: str, raw, default_text: str) -> dict:
        """يطبّع شرط إنجاز ويتحقق من وجود ما يشير إليه."""
        if raw in (None, "", {}):
            raw = {"type": "manual", "text": default_text}
        if isinstance(raw, str):
            raw = {"type": "manual", "text": raw}
        if not isinstance(raw, dict):
            raise ValueError("شرط الإنجاز: نص أو كائن")
        kind = str(raw.get("type") or "manual")
        if kind not in CONDITION_TYPES:
            raise ValueError("شرط الإنجاز: نوع غير معروف")
        if kind == "manual":
            return {"type": "manual", "text": _text(
                raw.get("text") or default_text, "نص الشرط")}
        if kind == "plan":
            plan_id = _int(raw.get("plan_id"), "plan_id")
            if conn.execute("SELECT 1 FROM composite_plans WHERE id = ? "
                            "AND owner_id = ?", (plan_id, owner_id)
                            ).fetchone() is None:
                raise ValueError("شرط الإنجاز: الخطة المركّبة غير موجودة")
            return {"type": "plan", "plan_id": plan_id}
        skill_id = _int(raw.get("skill_id"), "skill_id")
        if conn.execute("SELECT 1 FROM skills WHERE id = ? AND owner_id = ?",
                        (skill_id, owner_id)).fetchone() is None:
            raise ValueError("شرط الإنجاز: المهارة غير موجودة")
        cond = {"type": "skill_run", "skill_id": skill_id}
        if raw.get("run_id"):
            cond["run_id"] = _text(raw["run_id"], "run_id", 100)
        return cond

    def _verify(self, conn, owner_id: str, cond: dict, since: float,
                evidence: str, confirm: bool) -> tuple[bool, str, dict]:
        """يتحقق من شرط واحد من السجلات الفعلية؛ لا يفترض النجاح أبداً."""
        kind = cond.get("type")
        if kind == "manual":
            if not confirm:
                return False, "شرط يدوي: يتطلب موافقتك الصريحة (confirm)", {}
            if not evidence:
                return False, "شرط يدوي: الدليل النصي مطلوب", {}
            return True, "", {"manual": evidence}
        if kind == "plan":
            plan = conn.execute(
                "SELECT status FROM composite_plans WHERE id = ? "
                "AND owner_id = ?", (cond["plan_id"], owner_id)).fetchone()
            if plan is None:
                return False, "الخطة المركّبة غير موجودة", {}
            if plan["status"] != "done":
                return False, f"حالة الخطة {plan['status']} وليست done", {}
            open_sub = conn.execute(
                "SELECT COUNT(*) AS n FROM composite_subtasks WHERE "
                "plan_id = ? AND owner_id = ? AND status != 'done'",
                (cond["plan_id"], owner_id)).fetchone()["n"]
            if open_sub:
                return False, f"{open_sub} مهمة فرعية في الخطة غير منجزة", {}
            return True, "", {"plan_id": cond["plan_id"], "status": "done"}
        if kind == "skill_run":
            row = conn.execute(
                "SELECT run_id, created FROM skill_run_log WHERE owner_id = ?"
                " AND skill_id = ? AND status = 'done' AND created >= ? "
                "ORDER BY id DESC LIMIT 1",
                (owner_id, cond["skill_id"], since)).fetchone()
            if cond.get("run_id"):
                row = conn.execute(
                    "SELECT run_id, created FROM skill_run_log WHERE "
                    "owner_id = ? AND skill_id = ? AND run_id = ? AND "
                    "status = 'done' AND created >= ?",
                    (owner_id, cond["skill_id"], cond["run_id"],
                     since)).fetchone()
            if row is None:
                return False, "لا تشغيل ناجح مسجَّل للمهارة بعد إنشاء الشرط", {}
            return True, "", {"skill_id": cond["skill_id"],
                              "run_id": row["run_id"]}
        return False, "نوع شرط غير معروف", {}

    # ------------------------------------------------------ 1. الأهداف
    def create_goal(self, owner_id: str, title: str, desired_result: str,
                    horizon: str = "short", priority: int = 3,
                    conditions: list | None = None,
                    parent_id: int | None = None,
                    decision_id: int | None = None,
                    plan_id: int | None = None) -> dict:
        owner_id = self._owner(owner_id)
        title = _text(title, "العنوان", MAX_TITLE)
        desired = _text(desired_result, "النتيجة المطلوبة")
        if horizon not in HORIZONS:
            raise ValueError("الأفق: long أو short")
        priority = _int(priority, "الأولوية", 1, 5)
        if conditions is not None and (not isinstance(conditions, list)
                                       or len(conditions) > MAX_CONDITIONS):
            raise ValueError(f"الشروط: قائمة حتى {MAX_CONDITIONS}")
        prior = self.insights(owner_id, f"{title} {desired}", 3)
        conn = self._conn()
        try:
            with _tx(conn):
                dup = conn.execute(
                    "SELECT id FROM goals WHERE owner_id = ? AND "
                    "norm_title = ? AND status IN ('active','blocked',"
                    "'paused')", (owner_id, _norm(title))).fetchone()
                if dup:
                    raise ValueError(
                        f"يوجد هدف مفتوح بالعنوان نفسه (id={dup['id']})؛ "
                        "استأنفه بدل إنشاء مكرر")
                if parent_id is not None:
                    self._require_open(
                        self._goal_row(conn, owner_id,
                                       _int(parent_id, "parent_id")))
                if decision_id is not None and conn.execute(
                        "SELECT 1 FROM brain_decisions WHERE id = ? AND "
                        "owner_id = ?", (_int(decision_id, "decision_id"),
                                         owner_id)).fetchone() is None:
                    raise ValueError("قرار عقل القرار غير موجود")
                if plan_id is not None and conn.execute(
                        "SELECT 1 FROM composite_plans WHERE id = ? AND "
                        "owner_id = ?", (_int(plan_id, "plan_id"),
                                         owner_id)).fetchone() is None:
                    raise ValueError("الخطة المركّبة غير موجودة")
                conds = [self._condition(conn, owner_id, c, desired)
                         for c in (conditions or [])]
                now = time.time()
                goal_id = conn.execute(
                    "INSERT INTO goals (owner_id, parent_id, title,"
                    " norm_title, horizon, priority, desired_result,"
                    " conditions, decision_id, plan_id, created, updated)"
                    " VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
                    (owner_id, parent_id, title, _norm(title), horizon,
                     priority, desired, json.dumps(conds, ensure_ascii=False),
                     decision_id, plan_id, now, now)).lastrowid
                self._event(conn, owner_id, goal_id, "goal_created",
                            f"أُنشئ الهدف «{title}»",
                            data={"horizon": horizon, "priority": priority})
        finally:
            conn.close()
        result = self.get(owner_id, goal_id)
        result["prior_lessons"] = prior
        return result

    def _conn(self):
        return self.store._conn()

    def get(self, owner_id: str, goal_id: int) -> dict | None:
        owner_id = self._owner(owner_id)
        conn = self._conn()
        try:
            try:
                goal = self._goal_row(conn, owner_id, goal_id)
            except KeyError:
                return None
            tasks = [self._task_dict(r) for r in conn.execute(
                "SELECT * FROM goal_tasks WHERE goal_id = ? ORDER BY "
                "phase_seq, seq", (goal_id,)).fetchall()]
            out = self._goal_dict(goal)
            phases: dict[int, dict] = {}
            for t in tasks:
                ph = phases.setdefault(t["phase_seq"], {
                    "phase_seq": t["phase_seq"],
                    "title": t["phase_title"], "tasks": []})
                ph["tasks"].append(t)
            out["phases"] = list(phases.values())
            out["progress"] = self._progress(tasks)
            return out
        finally:
            conn.close()

    @staticmethod
    def _progress(tasks: list[dict]) -> dict:
        n = len(tasks)
        done = sum(t["status"] == "done" for t in tasks)
        return {"total": n, "done": done,
                "blocked": sum(t["status"] == "blocked" for t in tasks),
                "in_progress": sum(t["status"] == "in_progress"
                                   for t in tasks),
                "ratio": round(done / n, 3) if n else None}

    def list(self, owner_id: str, status: str | None = None,
             horizon: str | None = None, limit: int = 20) -> list[dict]:
        owner_id = self._owner(owner_id)
        if status is not None and status not in GOAL_STATUSES:
            raise ValueError("حالة غير معروفة")
        if horizon is not None and horizon not in HORIZONS:
            raise ValueError("الأفق: long أو short")
        limit = max(1, min(int(limit), LIST_LIMIT))
        sql = ("SELECT g.*, (SELECT COUNT(*) FROM goal_tasks t WHERE "
               "t.goal_id = g.id) AS tasks_total, (SELECT COUNT(*) FROM "
               "goal_tasks t WHERE t.goal_id = g.id AND t.status = 'done') "
               "AS tasks_done FROM goals g WHERE g.owner_id = ?")
        args: list = [owner_id]
        if status:
            sql += " AND g.status = ?"
            args.append(status)
        if horizon:
            sql += " AND g.horizon = ?"
            args.append(horizon)
        sql += " ORDER BY g.priority ASC, g.updated DESC LIMIT ?"
        args.append(limit)
        conn = self._conn()
        try:
            return [self._goal_dict(r) for r in
                    conn.execute(sql, args).fetchall()]
        finally:
            conn.close()

    def set_goal_status(self, owner_id: str, goal_id: int, status: str,
                        reason: str = "", confirm: bool = False) -> dict:
        """active/paused/blocked بسبب، وcancelled بموافقة؛ الإنجاز له `complete_goal`."""
        owner_id = self._owner(owner_id)
        if status == "done":
            raise ValueError("الإنجاز عبر complete_goal بعد التحقق من الشروط")
        if status not in ("active", "blocked", "paused", "cancelled"):
            raise ValueError("حالة غير مسموحة")
        reason = _text(reason, "السبب", MAX_TEXT, required=status in
                       ("blocked", "cancelled"))
        if status == "cancelled" and not confirm:
            raise ValueError("إلغاء الهدف يتطلب موافقتك الصريحة (confirm)")
        conn = self._conn()
        try:
            with _tx(conn):
                goal = self._goal_row(conn, owner_id, goal_id)
                self._require_open(goal)
                now = time.time()
                conn.execute(
                    "UPDATE goals SET status = ?, status_reason = ?, "
                    "updated = ?, closed = ? WHERE id = ?",
                    (status, reason, now,
                     now if status == "cancelled" else None, goal_id))
                self._event(conn, owner_id, goal_id, "status",
                            f"{goal['status']} ← {status}: {reason}".strip(),
                            data={"from": goal["status"], "to": status,
                                  "reason": reason})
        finally:
            conn.close()
        return self.get(owner_id, goal_id)

    # ------------------------------------------------------ 2. التقسيم
    def breakdown(self, owner_id: str, goal_id: int,
                  phases: list | None = None) -> dict:
        """يضيف مراحل ومهاماً (لا يستبدل ما سبق). دون `phases` يُشتق تقسيم بسيط."""
        owner_id = self._owner(owner_id)
        auto = phases is None
        conn = self._conn()
        try:
            with _tx(conn):
                goal = self._goal_row(conn, owner_id, goal_id)
                self._require_open(goal)
                if auto:
                    phases = self._auto_phases(goal)
                if not isinstance(phases, list) or not phases:
                    raise ValueError("المراحل: قائمة غير فارغة")
                if len(phases) > MAX_PHASES:
                    raise ValueError(f"المراحل: حتى {MAX_PHASES}")
                existing = conn.execute(
                    "SELECT COUNT(*) AS n, COALESCE(MAX(seq),0) AS s, "
                    "COALESCE(MAX(phase_seq),0) AS p FROM goal_tasks "
                    "WHERE goal_id = ?", (goal_id,)).fetchone()
                seq, phase_seq = existing["s"], existing["p"]
                valid_ids = {r["id"] for r in conn.execute(
                    "SELECT id FROM goal_tasks WHERE goal_id = ?",
                    (goal_id,)).fetchall()}
                keys: dict[str, int] = {}
                created: list[int] = []
                total_new = 0
                for ph in phases:
                    if not isinstance(ph, dict):
                        raise ValueError("المرحلة: كائن مطلوب")
                    ptitle = _text(ph.get("title"), "عنوان المرحلة", MAX_TITLE)
                    tasks = ph.get("tasks")
                    if not isinstance(tasks, list) or not tasks:
                        raise ValueError(f"المرحلة «{ptitle}»: بلا مهام")
                    phase_seq += 1
                    for t in tasks:
                        total_new += 1
                        if (total_new > MAX_TASKS_PER_CALL
                                or existing["n"] + total_new
                                > MAX_TASKS_PER_GOAL):
                            raise ValueError("عدد المهام يتجاوز الحد")
                        if not isinstance(t, dict):
                            raise ValueError("المهمة: كائن مطلوب")
                        title = _text(t.get("title"), "عنوان المهمة", MAX_TITLE)
                        deps = self._deps(t.get("depends_on"), keys,
                                          valid_ids)
                        cond = self._condition(
                            conn, owner_id, t.get("done_condition"),
                            f"تأكيد إنجاز: {title}")
                        seq += 1
                        now = time.time()
                        tid = conn.execute(
                            "INSERT INTO goal_tasks (owner_id, goal_id,"
                            " phase_seq, phase_title, seq, title,"
                            " depends_on, done_condition, created, updated)"
                            " VALUES (?,?,?,?,?,?,?,?,?,?)",
                            (owner_id, goal_id, phase_seq, ptitle, seq,
                             title, json.dumps(deps),
                             json.dumps(cond, ensure_ascii=False), now,
                             now)).lastrowid
                        created.append(tid)
                        valid_ids.add(tid)
                        key = str(t.get("key") or "").strip()
                        if key:
                            if key in keys:
                                raise ValueError(f"المفتاح مكرر: {key}")
                            keys[key] = tid
                conn.execute("UPDATE goals SET updated = ? WHERE id = ?",
                             (time.time(), goal_id))
                self._event(conn, owner_id, goal_id, "task_added",
                            f"أُضيفت {len(created)} مهمة في {len(phases)} "
                            f"مرحلة" + (" (تقسيم تلقائي)" if auto else ""),
                            data={"task_ids": created, "auto": auto})
        finally:
            conn.close()
        return self.get(owner_id, goal_id)

    @staticmethod
    def _deps(raw, keys: dict[str, int], valid_ids: set[int]) -> list[int]:
        """الاعتماد على مهمة قائمة (رقمها) أو على مفتاح معرَّف **قبلها** فقط."""
        out: list[int] = []
        for d in raw or []:
            if isinstance(d, int) and not isinstance(d, bool):
                if d not in valid_ids:
                    raise ValueError(f"اعتماد على مهمة غير موجودة: {d}")
                out.append(d)
            elif isinstance(d, str) and d in keys:
                out.append(keys[d])
            else:
                raise ValueError(
                    f"اعتماد غير صالح: {d!r} (مفتاح معرَّف قبلها أو رقم مهمة)")
        return sorted(set(out))

    @staticmethod
    def _auto_phases(goal) -> list[dict]:
        """تقسيم ثابت بلا نموذج عبر `split_goal` القائم: مرحلة واحدة بمهام متسلسلة."""
        from app.agent.composite_planner import split_goal
        parts = split_goal(goal["title"])
        if not parts:
            raise ValueError("تعذّر اشتقاق مهام من العنوان؛ مرّر المراحل")
        tasks = []
        for i, p in enumerate(parts):
            tasks.append({"key": f"t{i}", "title": p["goal"][:MAX_TITLE],
                          "depends_on": [f"t{j}" for j in p["depends_on"]]})
        return [{"title": "التنفيذ", "tasks": tasks}]

    # ---------------------------------------------- الجاهزية والاعتماد
    @staticmethod
    def _readiness(tasks: list[dict]) -> dict[int, dict]:
        """لكل مهمة: ما ينتظره (اعتماديات غير منجزة، أو مرحلة سابقة غير مكتملة)."""
        done = {t["id"] for t in tasks if t["status"] == "done"}
        out: dict[int, dict] = {}
        for t in tasks:
            deps = [d for d in t["depends_on"] if d not in done]
            gate = sorted({p["phase_seq"] for p in tasks
                           if p["phase_seq"] < t["phase_seq"]
                           and p["status"] != "done"})
            out[t["id"]] = {"waiting_tasks": deps, "waiting_phases": gate,
                            "ready": not deps and not gate}
        return out

    def _tasks_of(self, conn, goal_id: int) -> list[dict]:
        return [self._task_dict(r) for r in conn.execute(
            "SELECT * FROM goal_tasks WHERE goal_id = ? ORDER BY "
            "phase_seq, seq", (goal_id,)).fetchall()]

    # -------------------------------------------------- 3. حفظ التقدم
    def update_task(self, owner_id: str, task_id: int, status: str,
                    reason: str = "") -> dict:
        """pending / in_progress / blocked فقط؛ الإنجاز عبر `complete_task`."""
        owner_id = self._owner(owner_id)
        if status == "done":
            raise ValueError("الإنجاز عبر complete_task بعد التحقق من الشرط")
        if status not in ("pending", "in_progress", "blocked"):
            raise ValueError("حالة مهمة غير مسموحة")
        reason = _text(reason, "السبب", MAX_TEXT, required=status == "blocked")
        conn = self._conn()
        try:
            with _tx(conn):
                task = self._task_row(conn, owner_id, task_id)
                goal = self._goal_row(conn, owner_id, task["goal_id"])
                self._require_open(goal)
                if task["status"] == "done":
                    raise ValueError("المهمة منجزة؛ لا رجوع عن الإنجاز")
                if status == "in_progress":
                    ready = self._readiness(
                        self._tasks_of(conn, task["goal_id"]))[task_id]
                    if not ready["ready"]:
                        raise ValueError(
                            "المهمة غير جاهزة: تنتظر مهام "
                            f"{ready['waiting_tasks']} ومراحل "
                            f"{ready['waiting_phases']}")
                conn.execute(
                    "UPDATE goal_tasks SET status = ?, block_reason = ?, "
                    "updated = ? WHERE id = ?",
                    (status, reason if status == "blocked" else "",
                     time.time(), task_id))
                conn.execute("UPDATE goals SET updated = ? WHERE id = ?",
                             (time.time(), task["goal_id"]))
                self._event(conn, owner_id, task["goal_id"], "task_status",
                            f"«{task['title']}»: {task['status']} ← "
                            f"{status}" + (f" ({reason})" if reason else ""),
                            task_id=task_id,
                            data={"from": task["status"], "to": status,
                                  "reason": reason})
        finally:
            conn.close()
        return self._task_dict(self._fetch_task(owner_id, task_id))

    def _fetch_task(self, owner_id: str, task_id: int):
        conn = self._conn()
        try:
            return self._task_row(conn, owner_id, task_id)
        finally:
            conn.close()

    def _complete_in_tx(self, conn, owner_id: str, task, evidence: str,
                        confirm: bool) -> dict:
        """يكمل مهمة داخل معاملة قائمة بعد التحقق؛ يسجّل الفشل ثم يرفع الخطأ."""
        task_id, goal_id = task["id"], task["goal_id"]
        tasks = self._tasks_of(conn, goal_id)
        ready = self._readiness(tasks)[task_id]
        cond = _json(task["done_condition"], {})
        problems: list[str] = []
        if ready["waiting_tasks"]:
            problems.append(f"تعتمد على مهام غير منجزة: "
                            f"{ready['waiting_tasks']}")
        if ready["waiting_phases"]:
            problems.append(f"مراحل سابقة غير مكتملة: "
                            f"{ready['waiting_phases']}")
        ok, reason, proof = self._verify(conn, owner_id, cond,
                                         task["created"], evidence, confirm)
        if not ok:
            problems.append(reason)
        if problems:
            self._event(conn, owner_id, goal_id, "verification",
                        f"رُفض إكمال «{task['title']}»: " + "؛ ".join(problems),
                        task_id=task_id,
                        data={"ok": False, "problems": problems,
                              "condition": cond})
            conn.commit()      # يُحفظ سجل الرفض نفسه، لا الإكمال
            raise ValueError("لم يتحقق شرط الإنجاز: " + "؛ ".join(problems))
        now = time.time()
        conn.execute(
            "UPDATE goal_tasks SET status = 'done', block_reason = '', "
            "proof = ?, updated = ?, done_at = ? WHERE id = ?",
            (json.dumps(proof, ensure_ascii=False), now, now, task_id))
        conn.execute("UPDATE goals SET updated = ? WHERE id = ?",
                     (now, goal_id))
        self._event(conn, owner_id, goal_id, "task_done",
                    f"اكتملت «{task['title']}» وتحقق شرطها ({cond['type']})",
                    task_id=task_id,
                    data={"ok": True, "condition": cond, "proof": proof})
        return proof

    def complete_task(self, owner_id: str, task_id: int, evidence: str = "",
                      confirm: bool = False) -> dict:
        owner_id = self._owner(owner_id)
        evidence = _text(evidence, "الدليل", MAX_TEXT, required=False)
        conn = self._conn()
        try:
            conn.execute("BEGIN IMMEDIATE")
            try:
                task = self._task_row(conn, owner_id, task_id)
                goal = self._goal_row(conn, owner_id, task["goal_id"])
                self._require_open(goal)
                if task["status"] == "done":
                    conn.rollback()
                    return {"task": self._task_dict(task),
                            "already_done": True}
                proof = self._complete_in_tx(conn, owner_id, task, evidence,
                                             confirm)
                conn.commit()
            except BaseException:
                if conn.in_transaction:
                    conn.rollback()
                raise
        finally:
            conn.close()
        goal_id = task["goal_id"]
        view = self.get(owner_id, goal_id)
        return {"task": self._task_dict(self._fetch_task(owner_id, task_id)),
                "already_done": False, "proof": proof,
                "goal_ready_to_complete":
                    view["progress"]["total"] > 0
                    and view["progress"]["done"] == view["progress"]["total"]}

    def record_progress(self, owner_id: str, goal_id: int, kind: str,
                        summary: str = "", task_id: int | None = None,
                        data: dict | None = None) -> dict:
        """قرار أو ملف أو مهارة أو ملاحظة؛ إلحاق فقط ولا يلمس شيئاً آخر."""
        owner_id = self._owner(owner_id)
        if kind not in PROGRESS_KINDS:
            raise ValueError("النوع: decision أو file أو skill أو note")
        data = data if isinstance(data, dict) else {}
        summary = _text(summary, "الملخص", MAX_TEXT,
                        required=kind in ("decision", "note"))
        clean: dict = {}
        conn = self._conn()
        try:
            with _tx(conn):
                self._goal_row(conn, owner_id, goal_id)
                if task_id is not None:
                    t = self._task_row(conn, owner_id,
                                       _int(task_id, "task_id"))
                    if t["goal_id"] != goal_id:
                        raise ValueError("المهمة لا تتبع هذا الهدف")
                if kind == "file":
                    path = _text(data.get("path"), "مسار الملف", 300)
                    if "\x00" in path:
                        raise ValueError("مسار الملف غير صالح")
                    role = str(data.get("role") or "reference")
                    if role not in FILE_ROLES:
                        raise ValueError("دور الملف غير معروف")
                    clean = {"path": path, "role": role}
                    summary = summary or f"ملف ({role}): {path}"
                elif kind == "skill":
                    sid = _int(data.get("skill_id"), "skill_id")
                    sk = conn.execute(
                        "SELECT name FROM skills WHERE id = ? AND "
                        "owner_id = ?", (sid, owner_id)).fetchone()
                    if sk is None:
                        raise ValueError("المهارة غير موجودة")
                    clean = {"skill_id": sid, "name": sk["name"]}
                    if data.get("run_id"):
                        clean["run_id"] = _text(data["run_id"], "run_id", 100)
                    summary = summary or f"استُخدمت المهارة «{sk['name']}»"
                elif kind == "decision":
                    if data.get("supersedes") is not None:
                        old = conn.execute(
                            "SELECT id FROM goal_events WHERE id = ? AND "
                            "goal_id = ? AND kind = 'decision'",
                            (_int(data["supersedes"], "supersedes"),
                             goal_id)).fetchone()
                        if old is None:
                            raise ValueError("القرار المستبدَل غير موجود "
                                             "في هذا الهدف")
                        clean["supersedes"] = old["id"]
                    if data.get("decision_id") is not None:
                        did = _int(data["decision_id"], "decision_id")
                        if conn.execute(
                                "SELECT 1 FROM brain_decisions WHERE id = ? "
                                "AND owner_id = ?", (did, owner_id)
                                ).fetchone() is None:
                            raise ValueError("قرار عقل القرار غير موجود")
                        clean["decision_id"] = did
                    if data.get("reason"):
                        clean["reason"] = _text(data["reason"], "السبب")
                event_id = self._event(conn, owner_id, goal_id, kind, summary,
                                       task_id, clean)
                conn.execute("UPDATE goals SET updated = ? WHERE id = ?",
                             (time.time(), goal_id))
        finally:
            conn.close()
        return {"event_id": event_id, "kind": kind, "summary": summary,
                "task_id": task_id, "data": clean}

    def events(self, owner_id: str, goal_id: int, kind: str | None = None,
               limit: int = 50) -> list[dict]:
        owner_id = self._owner(owner_id)
        if kind is not None and kind not in EVENT_KINDS:
            raise ValueError("نوع حدث غير معروف")
        limit = max(1, min(int(limit), EVENT_LIMIT))
        conn = self._conn()
        try:
            self._goal_row(conn, owner_id, goal_id)
            sql = "SELECT * FROM goal_events WHERE goal_id = ?"
            args: list = [goal_id]
            if kind:
                sql += " AND kind = ?"
                args.append(kind)
            sql += " ORDER BY id DESC LIMIT ?"
            args.append(limit)
            rows = conn.execute(sql, args).fetchall()
        finally:
            conn.close()
        return [{**dict(r), "data": _json(r["data"], {})}
                for r in reversed(rows)]

    # ------------------------------------------------ إغلاق الهدف
    def complete_goal(self, owner_id: str, goal_id: int, evidence: str = "",
                      confirm: bool = False) -> dict:
        """يُغلق الهدف منجزاً بعد التحقق من كل مهامه وشروطه، وبموافقتك الصريحة."""
        owner_id = self._owner(owner_id)
        evidence = _text(evidence, "الدليل", MAX_TEXT, required=False)
        if not confirm:
            raise ValueError("إغلاق الهدف منجزاً يتطلب موافقتك الصريحة "
                             "(confirm)")
        conn = self._conn()
        try:
            conn.execute("BEGIN IMMEDIATE")
            try:
                goal = self._goal_row(conn, owner_id, goal_id)
                self._require_open(goal)
                tasks = self._tasks_of(conn, goal_id)
                conds = _json(goal["conditions"], [])
                problems: list[str] = []
                if not tasks and not conds:
                    problems.append("لا مهام ولا شروط قابلة للتحقق")
                open_tasks = [t["id"] for t in tasks if t["status"] != "done"]
                if open_tasks:
                    problems.append(f"مهام غير منجزة: {open_tasks}")
                proofs = []
                for c in conds:
                    ok, why, proof = self._verify(
                        conn, owner_id, c, goal["created"], evidence, True)
                    if ok:
                        proofs.append({"condition": c, "proof": proof})
                    else:
                        problems.append(f"شرط {c.get('type')}: {why}")
                if problems:
                    self._event(conn, owner_id, goal_id, "verification",
                                "رُفض إغلاق الهدف: " + "؛ ".join(problems),
                                data={"ok": False, "problems": problems})
                    conn.commit()
                    raise ValueError("لم تتحقق شروط الهدف: "
                                     + "؛ ".join(problems))
                now = time.time()
                conn.execute(
                    "UPDATE goals SET status = 'done', closing_evidence = ?,"
                    " updated = ?, closed = ? WHERE id = ?",
                    (evidence, now, now, goal_id))
                self._event(conn, owner_id, goal_id, "status",
                            f"اكتمل الهدف «{goal['title']}» بعد التحقق",
                            data={"from": goal["status"], "to": "done",
                                  "proofs": proofs})
                conn.commit()
            except BaseException:
                if conn.in_transaction:
                    conn.rollback()
                raise
        finally:
            conn.close()
        return self.get(owner_id, goal_id)

    # ------------------------------------------------- 4. الاستئناف
    def _auto_verifiable(self, conn, owner_id: str, task: dict) -> bool:
        cond = task["done_condition"]
        if cond.get("type") not in ("plan", "skill_run"):
            return False
        return self._verify(conn, owner_id, cond, task["created"], "",
                            False)[0]

    def resume(self, owner_id: str, goal_id: int | None = None) -> dict:
        """حالة المشروع من القاعدة وحدها (قراءة فقط) والخطوة التالية.

        دون `goal_id`: نظرة على الأهداف المفتوحة مرتبة بالأولوية (لبدء جلسة جديدة).
        """
        owner_id = self._owner(owner_id)
        if goal_id is None:
            return self._overview(owner_id)
        conn = self._conn()
        try:
            goal = self._goal_row(conn, owner_id, goal_id)
            tasks = self._tasks_of(conn, goal_id)
            ready = self._readiness(tasks)
            for t in tasks:
                t["waiting"] = {k: v for k, v in ready[t["id"]].items()
                                if k != "ready"}
                t["ready"] = ready[t["id"]]["ready"]
                t["verified_now"] = (t["status"] != "done"
                                     and self._auto_verifiable(
                                         conn, owner_id, t))
            events = [{**dict(r), "data": _json(r["data"], {})}
                      for r in conn.execute(
                          "SELECT * FROM goal_events WHERE goal_id = ? "
                          "ORDER BY id", (goal_id,)).fetchall()]
            plan_ids = {c["plan_id"] for c in
                        [t["done_condition"] for t in tasks]
                        + _json(goal["conditions"], [])
                        if c.get("type") == "plan"}
            if goal["plan_id"]:
                plan_ids.add(goal["plan_id"])
            plans = [{"plan_id": r["id"], "status": r["status"]}
                     for r in conn.execute(
                         "SELECT id, status FROM composite_plans WHERE "
                         "owner_id = ? AND id IN (%s)" % ",".join(
                             "?" * len(plan_ids)),
                         [owner_id, *plan_ids]).fetchall()] if plan_ids else []
        finally:
            conn.close()
        gd = self._goal_dict(goal)
        done = [t for t in tasks if t["status"] == "done"]
        view = {
            "goal": {k: gd[k] for k in (
                "id", "title", "horizon", "priority", "status",
                "desired_result", "conditions", "status_reason")},
            "progress": self._progress(tasks),
            "do_not_repeat": [
                {"task_id": t["id"], "title": t["title"],
                 "done_at": t["done_at"], "proof": t["proof"]}
                for t in done],
            "in_progress": [self._brief(t) for t in tasks
                            if t["status"] == "in_progress"],
            "blocked": [{**self._brief(t), "reason": t["block_reason"]}
                        for t in tasks if t["status"] == "blocked"],
            "ready": [self._brief(t) for t in tasks
                      if t["status"] == "pending" and t["ready"]],
            "waiting": [{**self._brief(t), "waiting": t["waiting"]}
                        for t in tasks
                        if t["status"] == "pending" and not t["ready"]],
            "decisions": self._decisions(events),
            "files": self._files(events),
            "skills": self._skills_used(events),
            "linked_plans": plans,
            "recent_events": [{"id": e["id"], "kind": e["kind"],
                               "summary": e["summary"],
                               "task_id": e["task_id"],
                               "created": e["created"]}
                              for e in events[-10:]],
        }
        view["next_step"] = self._next_step(gd, tasks)
        return view

    @staticmethod
    def _brief(t: dict) -> dict:
        return {"task_id": t["id"], "title": t["title"],
                "phase": t["phase_title"], "condition": t["done_condition"],
                "verified_now": t.get("verified_now", False)}

    @staticmethod
    def _decisions(events: list[dict]) -> list[dict]:
        replaced = {e["data"].get("supersedes") for e in events
                    if e["kind"] == "decision"}
        return [{"event_id": e["id"], "summary": e["summary"],
                 "data": e["data"], "superseded": e["id"] in replaced,
                 "created": e["created"]}
                for e in events if e["kind"] == "decision"]

    @staticmethod
    def _files(events: list[dict]) -> list[dict]:
        seen: dict[str, dict] = {}
        for e in events:
            if e["kind"] == "file":
                seen[e["data"].get("path", "")] = {
                    "path": e["data"].get("path"),
                    "role": e["data"].get("role"), "task_id": e["task_id"]}
        return list(seen.values())

    @staticmethod
    def _skills_used(events: list[dict]) -> list[dict]:
        out: dict[int, dict] = {}
        for e in events:
            if e["kind"] == "skill":
                sid = e["data"].get("skill_id")
                row = out.setdefault(sid, {"skill_id": sid,
                                           "name": e["data"].get("name"),
                                           "uses": 0})
                row["uses"] += 1
        return list(out.values())

    @staticmethod
    def _next_step(goal: dict, tasks: list[dict]) -> dict:
        """قواعد ثابتة بترتيب أولوية معلن؛ لا شيء يُنفَّذ."""
        if goal["status"] not in OPEN_STATUSES:
            return {"action": "none",
                    "reason": f"الهدف {goal['status']}"}
        if goal["status"] == "paused":
            return {"action": "reactivate",
                    "reason": "الهدف موقوف؛ فعّله أولاً"}
        if not tasks:
            return {"action": "breakdown",
                    "reason": "لا مهام بعد؛ قسّم الهدف إلى مراحل ومهام"}
        for t in tasks:
            if t["status"] != "done" and t.get("verified_now"):
                return {"action": "complete_task", "task_id": t["id"],
                        "title": t["title"],
                        "reason": "شرطها الآلي متحقق فعلاً؛ سجّل الإكمال "
                                  "ولا تُعد التنفيذ"}
        for t in tasks:
            if t["status"] == "in_progress":
                return {"action": "continue", "task_id": t["id"],
                        "title": t["title"],
                        "reason": "كانت جارية قبل الانقطاع؛ تحقق من حالتها "
                                  "الفعلية ثم أكملها دون تكرار ما أُنجز"}
        for t in tasks:
            if t["status"] == "pending" and t["ready"]:
                return {"action": "start", "task_id": t["id"],
                        "title": t["title"],
                        "reason": "أول مهمة جاهزة (اعتمادياتها ومراحلها "
                                  "السابقة منجزة)"}
        blocked = [t for t in tasks if t["status"] == "blocked"]
        if blocked:
            t = blocked[0]
            return {"action": "resolve_block", "task_id": t["id"],
                    "title": t["title"], "reason": t["block_reason"]
                    or "متعطلة"}
        if all(t["status"] == "done" for t in tasks):
            return {"action": "complete_goal",
                    "reason": "كل المهام منجزة؛ أغلق الهدف بـ confirm بعد "
                              "التحقق من شروطه"}
        return {"action": "resolve_block",
                "reason": "مهام تنتظر ما لا يتقدم؛ راجع الاعتماديات"}

    def _overview(self, owner_id: str) -> dict:
        goals = [g for g in self.list(owner_id, limit=LIST_LIMIT)
                 if g["status"] in OPEN_STATUSES]
        items = []
        for g in goals[:20]:
            v = self.resume(owner_id, g["id"])
            items.append({"goal_id": g["id"], "title": g["title"],
                          "horizon": g["horizon"], "priority": g["priority"],
                          "status": g["status"], "progress": v["progress"],
                          "next_step": v["next_step"]})
        focus = next((i["goal_id"] for i in items
                      if i["status"] == "active"), None)
        return {"goals": items, "focus": focus}

    def start_session(self, owner_id: str, goal_id: int) -> dict:
        """استئناف مع تسجيل بدء الجلسة وخطوتها التالية في السجل."""
        owner_id = self._owner(owner_id)
        view = self.resume(owner_id, goal_id)
        conn = self._conn()
        try:
            with _tx(conn):
                self._event(conn, owner_id, goal_id, "resume",
                            f"استئناف: {view['next_step']['action']}",
                            data={"next_step": view["next_step"],
                                  "progress": view["progress"]})
        finally:
            conn.close()
        return view

    def sync_verified(self, owner_id: str, goal_id: int) -> dict:
        """يسجّل إكمال المهام التي تحقق شرطها الآلي فعلاً (plan/skill_run).

        الشروط اليدوية لا تُلمس أبداً؛ ومن لم تجهز اعتمادياتها تُترك وتُذكر.
        """
        owner_id = self._owner(owner_id)
        completed, skipped = [], []
        conn = self._conn()
        try:
            self._require_open(self._goal_row(conn, owner_id, goal_id))
            tasks = [t for t in self._tasks_of(conn, goal_id)
                     if t["status"] != "done"
                     and t["done_condition"].get("type")
                     in ("plan", "skill_run")]
        finally:
            conn.close()
        for t in tasks:
            try:
                res = self.complete_task(owner_id, t["id"])
                completed.append(res["task"]["id"])
            except ValueError as exc:
                skipped.append({"task_id": t["id"], "reason": str(exc)})
        return {"completed": completed, "skipped": skipped}

    # ------------------------------------------------ 5. التعلّم
    def analyze_lessons(self, owner_id: str, goal_id: int) -> dict:
        """دروس من سجل الهدف فقط، بأدلتها. بلا سجل يُقال `basis: none`."""
        owner_id = self._owner(owner_id)
        conn = self._conn()
        try:
            goal = self._goal_row(conn, owner_id, goal_id)
            tasks = {t["id"]: t for t in self._tasks_of(conn, goal_id)}
            events = [{**dict(r), "data": _json(r["data"], {})}
                      for r in conn.execute(
                          "SELECT * FROM goal_events WHERE goal_id = ? "
                          "ORDER BY id", (goal_id,)).fetchall()]
            skill_ids = sorted({e["data"].get("skill_id") for e in events
                                if e["kind"] == "skill"
                                and e["data"].get("skill_id")})
            fails = []
            if skill_ids:
                fails = conn.execute(
                    "SELECT skill_id, skill_name, tool, cause, lesson, "
                    "COUNT(*) AS n, MIN(id) AS first_id FROM "
                    "execution_failures WHERE owner_id = ? AND created >= ?"
                    " AND skill_id IN (%s) GROUP BY skill_id, tool, cause "
                    "ORDER BY n DESC LIMIT 10" % ",".join(
                        "?" * len(skill_ids)),
                    [owner_id, goal["created"], *skill_ids]).fetchall()
            saved = {e["data"].get("key") for e in events
                     if e["kind"] == "lesson"}
        finally:
            conn.close()
        lessons: list[dict] = []
        skills_by_task: dict[int, set] = {}
        for e in events:
            if e["kind"] == "skill" and e["task_id"]:
                skills_by_task.setdefault(e["task_id"], set()).add(
                    e["data"].get("skill_id"))
        for e in events:
            tid = e["task_id"]
            t = tasks.get(tid) if tid else None
            if e["kind"] == "task_done" and t:
                sk = sorted(s for s in skills_by_task.get(tid, ()) if s)
                lessons.append(self._lesson(
                    goal_id, f"ok:t{tid}", "success",
                    f"نجحت «{t['title']}» وتحقق شرطها "
                    f"({e['data'].get('condition', {}).get('type')})"
                    + (f" بالمهارات {sk}" if sk else ""),
                    [e["id"]], sk, [tid], saved))
            elif (e["kind"] == "task_status"
                  and e["data"].get("to") == "blocked" and t):
                later_done = t["status"] == "done"
                lessons.append(self._lesson(
                    goal_id, f"blocked:t{tid}", "failure",
                    f"تعطّلت «{t['title']}»: {e['data'].get('reason')}"
                    + (" ثم أُنجزت لاحقاً" if later_done else
                       " ولم تُحل بعد"),
                    [e["id"]], sorted(s for s in skills_by_task.get(tid, ())
                                      if s), [tid], saved))
            elif (e["kind"] == "verification" and not e["data"].get("ok")
                  and t):
                lessons.append(self._lesson(
                    goal_id, f"unverified:t{tid}", "failure",
                    f"حاولنا إكمال «{t['title']}» قبل تحقق شرطها: "
                    + "؛ ".join(e["data"].get("problems", []))[:300],
                    [e["id"]], [], [tid], saved))
            elif e["kind"] == "decision" and e["data"].get("supersedes"):
                old = next((x for x in events
                            if x["id"] == e["data"]["supersedes"]), None)
                lessons.append(self._lesson(
                    goal_id, f"decision:e{e['id']}", "failure",
                    f"قرار «{old['summary'] if old else '?'}» استُبدل بـ "
                    f"«{e['summary']}»"
                    + (f": {e['data']['reason']}" if e["data"].get("reason")
                       else ""), [e["id"]] + ([old["id"]] if old else []),
                    [], [], saved))
        for f in fails:
            lessons.append(self._lesson(
                goal_id, f"fail:s{f['skill_id']}:{f['tool']}:{f['cause']}",
                "failure",
                f"المهارة «{f['skill_name']}» أخفقت {f['n']} مرة على الأداة "
                f"{f['tool']} (السبب: {f['cause']})"
                + (f" — {sanitize_secrets(f['lesson'])[:200]}"
                   if f["lesson"] else ""),
                [], [f["skill_id"]], [], saved))
        stats = {"tasks_total": len(tasks),
                 "tasks_done": sum(t["status"] == "done"
                                   for t in tasks.values()),
                 "events": len(events),
                 "failed_verifications": sum(
                     e["kind"] == "verification" and not e["data"].get("ok")
                     for e in events)}
        return {"goal_id": goal_id, "basis": "events" if lessons else "none",
                "lessons": lessons, "stats": stats,
                "skills": [self.skill_record(owner_id, s)
                           for s in skill_ids]}

    @staticmethod
    def _lesson(goal_id: int, key: str, kind: str, text: str,
                event_ids: list, skill_ids: list, task_ids: list,
                saved: set) -> dict:
        full = f"g{goal_id}:{key}"
        return {"key": full, "kind": kind, "text": sanitize_secrets(text),
                "goal_id": goal_id, "skill_ids": skill_ids,
                "task_ids": task_ids, "event_ids": event_ids,
                "saved": full in saved}

    def save_lessons(self, owner_id: str, goal_id: int,
                     confirm: bool = False) -> dict:
        """يحفظ الدروس الجديدة في `experiences` القائم؛ بموافقة صريحة فقط."""
        owner_id = self._owner(owner_id)
        if not confirm:
            raise ValueError("حفظ الدروس في التجارب يتطلب موافقتك الصريحة "
                             "(confirm)")
        report = self.analyze_lessons(owner_id, goal_id)
        saved, skipped = [], []
        for ls in report["lessons"]:
            if ls["saved"]:
                skipped.append({"key": ls["key"], "reason": "محفوظ سابقاً"})
                continue
            content = (f"{ls['text']}\nالهدف: {goal_id}. المهارات: "
                       f"{ls['skill_ids'] or 'لا'}. أحداث الدليل: "
                       f"{ls['event_ids'] or 'لا'}.")
            try:
                exp = self.store.add_experience(
                    owner_id, f"[هدف {goal_id}] {ls['text']}"[:120], content,
                    "failed" if ls["kind"] == "failure" else "proposed",
                    outcome=ls["kind"])
            except ValueError as exc:
                skipped.append({"key": ls["key"], "reason": str(exc)})
                continue
            conn = self._conn()
            try:
                with _tx(conn):
                    self._event(conn, owner_id, goal_id, "lesson", ls["text"],
                                data={"key": ls["key"], "kind": ls["kind"],
                                      "experience_id": exp["id"],
                                      "skill_ids": ls["skill_ids"]})
            finally:
                conn.close()
            saved.append({"key": ls["key"], "experience_id": exp["id"]})
        return {"saved": saved, "skipped": skipped}

    def skill_record(self, owner_id: str, skill_id: int) -> dict:
        """ما حدث للمهارة عبر الأهداف: مهام منجزة وأخرى تعطلت (من السجل فقط)."""
        owner_id = self._owner(owner_id)
        conn = self._conn()
        try:
            rows = conn.execute(
                "SELECT goal_id, task_id, data FROM goal_events WHERE "
                "owner_id = ? AND kind = 'skill' ORDER BY id DESC LIMIT 2000",
                (owner_id,)).fetchall()
            tasks_used: set[int] = set()
            goals: set[int] = set()
            for r in rows:
                if _json(r["data"], {}).get("skill_id") == skill_id:
                    goals.add(r["goal_id"])
                    if r["task_id"]:
                        tasks_used.add(r["task_id"])
            done = blocked = 0
            for tid in tasks_used:
                t = conn.execute("SELECT status FROM goal_tasks WHERE id = ?",
                                 (tid,)).fetchone()
                done += bool(t and t["status"] == "done")
                blocked += conn.execute(
                    "SELECT 1 FROM goal_events WHERE task_id = ? AND "
                    "kind = 'task_status' AND data LIKE '%\"to\": "
                    "\"blocked\"%' LIMIT 1", (tid,)).fetchone() is not None
            sk = conn.execute("SELECT name FROM skills WHERE id = ? AND "
                              "owner_id = ?", (skill_id, owner_id)).fetchone()
        finally:
            conn.close()
        return {"skill_id": skill_id, "name": sk["name"] if sk else None,
                "goals": sorted(goals), "tasks_used": len(tasks_used),
                "tasks_done": done, "tasks_blocked_ever": blocked}

    def insights(self, owner_id: str, text: str, limit: int = 3) -> dict:
        """دروس محفوظة من أهداف سابقة تشبه النص؛ معلومة لا ضمان (لا تغيّر شيئاً)."""
        owner_id = self._owner(owner_id)
        wanted = _mem().tokens(text or "")
        out = {"basis": "none", "guarantee": False, "lessons": [],
               "note": "دروس مرصودة من مشاريع سابقة، ليست ضماناً لنجاح مشابه"}
        if not wanted:
            return out
        conn = self._conn()
        try:
            rows = conn.execute(
                "SELECT e.id, e.goal_id, e.summary, e.data, g.title FROM "
                "goal_events e JOIN goals g ON g.id = e.goal_id WHERE "
                "e.owner_id = ? AND e.kind = 'lesson' ORDER BY e.id DESC "
                "LIMIT 500", (owner_id,)).fetchall()
        finally:
            conn.close()
        scored = []
        for r in rows:
            have = _mem().tokens(f"{r['summary']} {r['title']}")
            score = len(wanted & have) / len(wanted)
            if score >= MIN_INSIGHT_SCORE:
                d = _json(r["data"], {})
                scored.append((score, r["id"], {
                    "goal_id": r["goal_id"], "goal_title": r["title"],
                    "kind": d.get("kind"), "summary": r["summary"],
                    "experience_id": d.get("experience_id"),
                    "skill_ids": d.get("skill_ids", []),
                    "score": round(score, 3)}))
        scored.sort(key=lambda x: (-x[0], -x[1]))
        out["lessons"] = [s[2] for s in scored[:max(1, min(int(limit), 10))]]
        if out["lessons"]:
            out["basis"] = "lessons"
        return out
