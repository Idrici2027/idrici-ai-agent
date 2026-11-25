"""طابور المهام المؤجلة: حفظ المهام التي تحتاج إنترنت لتُنفَّذ لاحقاً (B112).

جدول إضافي واحد (`deferred_tasks`، `CREATE TABLE IF NOT EXISTS`) على قاعدة
SQLite الحالية نفسها التي تستعملها الذاكرة (`MemoryStore`). لا قاعدة ثانية ولا
ملف ثانٍ، فتبقى المهام بعد إعادة تشغيل التطبيق كما تبقى الذكريات والمحادثات.
الذكريات والتجارب والمهارات وبقية الجداول لا يلمسها هذا الكود أبداً.

**ما يفعله:** يحفظ المهمة (نصها ومدخلاتها ومهامها الفرعية وصنف تصنيفها من
B111) مع حالتها وأولويتها ومعرّفها الفريد وتاريخ إنشائها، ويتيح لمحرك المهام
إضافتها واسترجاعها وإلغاءها وتغيير حالتها.

**ما لا يفعله (حدود هذه المرحلة):**

* لا ينفّذ أي مهمة مؤجلة، لا تلقائياً ولا عند الاسترجاع. لا مؤقّت ولا خيط
  خلفي ولا طلب شبكة. تغيير الحالة (`transition`) تسجيل فقط، وسيستعمله
  المنفِّذ في مرحلة لاحقة.
* لا يحفظ مفاتيح API ولا كلمات مرور ولا رموزاً سرية: نص المهمة والمدخلات
  (المفاتيح والقيم، بأي عمق) تُفحص بالقاعدة نفسها التي تفحص بها الذاكرة
  (`looks_secret`) وبالتنقية المركزية (`sanitize_secrets`)، وأي سرّ يُرفض
  بـ `ValueError` ولا يُخزَّن شيء. نص الخطأ المسجَّل يُنقّى قبل التخزين وعند
  القراءة. الطابور ليس ضمن `/backup`.

**الحالات:** `pending` (بانتظار التنفيذ)، `processing` (قيد التنفيذ)،
`completed` (اكتملت)، `failed` (فشلت)، `cancelled` (أُلغيت).

الانتقالات المسموحة فقط:

* `pending` ← `processing` أو `cancelled`
* `processing` ← `completed` أو `failed` أو `cancelled` أو `pending` (تحرير)
* `failed` ← `pending` (إعادة صفّ يدوية) أو `cancelled`
* `completed` و`cancelled` نهائيتان.

**منع التكرار (سجل واحد للطلب نفسه):**

1. معرّف طلب صريح (`request_id`): الطلب نفسه يعيد السجل الموجود بأي حالة
   كان (`duplicate = True`) ولا يُنشئ سجلاً ثانياً؛ ومعرّف مستعمَل لمحتوى
   مختلف يُرفض.
2. دون معرّف: بصمة المحتوى (نص المهمة بعد التطبيع + المدخلات + المهام
   الفرعية). المهمة المطابقة ما دامت `pending` أو `processing` تعيد السجل
   النشط نفسه. بعد اكتمالها أو فشلها أو إلغائها يُعدّ الطلب الجديد طلباً جديداً.

الحمايتان فهرسان فريدان في SQLite نفسه، فتصمدان أمام الطلبات المتزامنة.

**الأولوية:** عدد صحيح من 0 إلى 100 (الافتراضي 50)، **الأكبر أولاً**، ثم الأقدم
إنشاءً.

**إضافات B113 (لمحرك الاستئناف `task_resumer.py`، أعمدة إضافية فقط):**

* `depends_on`: معرّفات مهام يجب أن تكتمل قبل هذه المهمة (لا تُقبل مهمة تعتمد
  على مهمة غير موجودة أو ملغاة؛ ولا دورات لأن المعتمَد عليه يسبق دائماً).
* `safety`: `read_only` أو `side_effect` أو `sensitive` (مستوى B110 نفسه). يُستنتج
  من النص بقواعد `decision_brain` ويغلب الأشدّ على ما يمرّره المستدعي. المهمة
  `sensitive` لا تُحجز للتنفيذ إلا بموافقة صريحة (`approve`) تُستهلك بحجزها.
* `claim`: حجز ذرّي `pending ← processing` يتحقق في المعاملة نفسها من اكتمال
  الاعتماديات ومن الموافقة؛ فلا تُنفَّذ المهمة مرتين ولا تُنفَّذ ملغاة.
* `finish`/`release`: تسجيل نتيجة التنفيذ (منقّاة من الأسرار) أو الخطأ ورمزه؛
  و`requeue` يتيح استئناف المتعثرة (`failed ← pending`) بحدّ أقصى للمحاولات،
  وبتأكيد صريح إن كانت عملية غير للقراءة قد تكون نُفِّذت فعلاً.
"""
from __future__ import annotations

import hashlib
import json
import sqlite3
import time
import uuid
from typing import Any

from app.agent.failure_log import sanitize_secrets

STATUS_PENDING = "pending"
STATUS_PROCESSING = "processing"
STATUS_COMPLETED = "completed"
STATUS_FAILED = "failed"
STATUS_CANCELLED = "cancelled"
STATUSES = (STATUS_PENDING, STATUS_PROCESSING, STATUS_COMPLETED,
            STATUS_FAILED, STATUS_CANCELLED)
ACTIVE_STATUSES = (STATUS_PENDING, STATUS_PROCESSING)

# الانتقالات المسموحة: الحالة الحالية ← الحالات التالية الممكنة.
TRANSITIONS: dict[str, tuple[str, ...]] = {
    STATUS_PENDING: (STATUS_PROCESSING, STATUS_CANCELLED),
    STATUS_PROCESSING: (STATUS_COMPLETED, STATUS_FAILED, STATUS_CANCELLED,
                        STATUS_PENDING),
    STATUS_FAILED: (STATUS_PENDING, STATUS_CANCELLED),
    STATUS_COMPLETED: (),
    STATUS_CANCELLED: (),
}

MIN_PRIORITY, MAX_PRIORITY, DEFAULT_PRIORITY = 0, 100, 50
MAX_TASK_CHARS = 4000
MAX_PAYLOAD_CHARS = 8000
MAX_ERROR_CHARS = 500
MAX_REQUEST_ID_CHARS = 128
MAX_ACTIVE_PER_OWNER = 500
MAX_LIST_LIMIT = 200
_MAX_DEPTH = 6

# الأصناف التي يقبل الطابور مهامها: محلية الصنف لا تحتاج تأجيلاً.
_QUEUEABLE_ROUTES = ("api", "mixed", "unknown")

SAFETY_READ_ONLY = "read_only"
SAFETY_SIDE_EFFECT = "side_effect"
SAFETY_SENSITIVE = "sensitive"
SAFETY_LEVELS = (SAFETY_READ_ONLY, SAFETY_SIDE_EFFECT, SAFETY_SENSITIVE)
_SAFETY_RANK = {name: i for i, name in enumerate(SAFETY_LEVELS)}
_NEEDS = ("none", "preferred", "required")

MAX_DEPENDENCIES = 20
MAX_RESULT_TEXT_CHARS = 6000
DEFAULT_MAX_ATTEMPTS = 5


# أعمدة B113 (للجدول الجديد؛ وللقواعد القديمة تُضاف بـ ALTER في ما يلي).
_EXTRA_COLUMNS = (
    ("depends_on", "TEXT NOT NULL DEFAULT '[]'"),
    ("safety", "TEXT NOT NULL DEFAULT 'read_only'"),
    ("approved", "INTEGER NOT NULL DEFAULT 0"),
    ("result", "TEXT NOT NULL DEFAULT ''"),
    ("error_code", "TEXT NOT NULL DEFAULT ''"),
    ("provider", "TEXT NOT NULL DEFAULT ''"),
)
_EXTRA_COLUMNS_SQL = ",".join(f"{n} {d}" for n, d in _EXTRA_COLUMNS)


def _add_missing_columns(conn: sqlite3.Connection) -> None:
    """يضيف أعمدة B113 لجدول B112 القائم دون المساس بصفوفه (آمن عند التكرار)."""
    have = {r[1] for r in conn.execute("PRAGMA table_info(deferred_tasks)")}
    for name, ddl in _EXTRA_COLUMNS:
        if name not in have:
            conn.execute(f"ALTER TABLE deferred_tasks ADD COLUMN {name} {ddl}")


def ensure_tables(conn: sqlite3.Connection) -> None:
    """ينشئ جدول المهام المؤجلة وفهارسه (إضافة فقط، آمن عند التكرار)."""
    conn.execute(
        "CREATE TABLE IF NOT EXISTS deferred_tasks ("
        "id TEXT PRIMARY KEY,"
        "owner_id TEXT NOT NULL,"
        "request_id TEXT,"
        "dedup_key TEXT NOT NULL,"
        "task TEXT NOT NULL,"
        "payload TEXT NOT NULL DEFAULT '{}',"
        "route TEXT NOT NULL DEFAULT 'unknown',"
        "status TEXT NOT NULL DEFAULT 'pending' "
        "CHECK(status IN ('pending','processing','completed','failed',"
        "'cancelled')),"
        "priority INTEGER NOT NULL DEFAULT 50 "
        "CHECK(priority BETWEEN 0 AND 100),"
        "attempts INTEGER NOT NULL DEFAULT 0,"
        "last_error TEXT NOT NULL DEFAULT '',"
        "created REAL NOT NULL,"
        "updated REAL NOT NULL,"
        "started_at REAL,"
        "finished_at REAL,"
        + _EXTRA_COLUMNS_SQL + ")"
    )
    _add_missing_columns(conn)
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_deferred_owner_status "
        "ON deferred_tasks(owner_id, status, priority DESC, created)"
    )
    # معرّف الطلب الصريح فريد لكل مالك مهما كانت الحالة.
    conn.execute(
        "CREATE UNIQUE INDEX IF NOT EXISTS uq_deferred_request "
        "ON deferred_tasks(owner_id, request_id) "
        "WHERE request_id IS NOT NULL"
    )
    # بصمة المحتوى فريدة بين المهام النشطة فقط.
    conn.execute(
        "CREATE UNIQUE INDEX IF NOT EXISTS uq_deferred_active_content "
        "ON deferred_tasks(owner_id, dedup_key) "
        "WHERE status IN ('pending','processing')"
    )


# --------------------------------------------------------------- أدوات داخلية
def _memory_module():
    # استيراد متأخر: memory.py يستورد هذه الوحدة عند الإنشاء (تفادي الدوران).
    from app.agent import memory
    return memory


def _contains_secret(text: str) -> bool:
    if not text:
        return False
    if _memory_module().looks_secret(text):
        return True
    return sanitize_secrets(text) != text


def _scan_secrets(value: Any, where: str, depth: int = 0) -> None:
    """يرفض أي سرّ في المفاتيح أو القيم النصية بأي عمق (ValueError)."""
    if depth > _MAX_DEPTH:
        raise ValueError(f"{where}: بنية متداخلة أكثر من اللازم")
    if isinstance(value, dict):
        for key, item in value.items():
            if not isinstance(key, str):
                raise ValueError(f"{where}: مفاتيح الكائن يجب أن تكون نصوصاً")
            if _contains_secret(key):
                raise ValueError(
                    "لا تُحفظ الأسرار في الطابور (اسم حقل يشبه سراً)")
            _scan_secrets(item, where, depth + 1)
    elif isinstance(value, (list, tuple)):
        for item in value:
            _scan_secrets(item, where, depth + 1)
    elif isinstance(value, str):
        if _contains_secret(value):
            raise ValueError("لا تُحفظ الأسرار في الطابور (مفتاح API أو "
                             "كلمة مرور أو رمز سري)")
    elif value is None or isinstance(value, (bool, int, float)):
        return
    else:
        raise ValueError(f"{where}: قيمة غير قابلة للحفظ ({type(value).__name__})")


def _canonical(value: Any) -> str:
    return json.dumps(value, ensure_ascii=False, sort_keys=True,
                      separators=(",", ":"))


def _content_key(task: str, bindings: dict, subtasks: list,
                 depends_on: list | None = None) -> str:
    norm = " ".join(_memory_module().normalize(task).split())
    body = {"t": norm, "b": bindings, "s": subtasks}
    if depends_on:  # دونها تبقى البصمة كما في B112 (توافق السجلات القديمة)
        body["d"] = sorted(depends_on)
    raw = _canonical(body)
    return "c:" + hashlib.sha256(raw.encode("utf-8")).hexdigest()


def _clean_priority(priority: Any) -> int:
    if isinstance(priority, bool) or not isinstance(priority, int):
        raise ValueError("الأولوية يجب أن تكون عدداً صحيحاً")
    if not MIN_PRIORITY <= priority <= MAX_PRIORITY:
        raise ValueError(
            f"الأولوية بين {MIN_PRIORITY} و{MAX_PRIORITY}")
    return priority


def _route_info(classification: Any) -> dict:
    """يستخرج من نتيجة تصنيف B111 ما يلزم فقط (لا تُحفظ الوحدات كاملة)."""
    if classification is None:
        return {"route": "unknown"}
    if not isinstance(classification, dict):
        raise ValueError("classification must be an object")
    route = classification.get("route")
    if route not in ("local", "api", "mixed"):
        raise ValueError("classification.route غير صالح")
    if route == "local":
        raise ValueError(
            "المهمة قابلة للتنفيذ محلياً دون إنترنت؛ لا حاجة لتأجيلها")
    info: dict[str, Any] = {"route": route}
    for field in ("needs_provider", "needs_network_tools"):
        if isinstance(classification.get(field), bool):
            info[field] = classification[field]
    summary = classification.get("summary")
    if isinstance(summary, str) and summary:
        info["summary"] = sanitize_secrets(summary)[:300]
    return info


def detect_safety(text: str, explicit: str | None = None) -> str:
    """مستوى الأمان: الأشدّ بين ما مرّره المستدعي وما يُستنتج من النص.

    `sensitive` لأفعال مثل الحذف والنشر والدفع (قواعد `decision_brain`)،
    و`side_effect` لأفعال التشغيل والتعديل، وغيرها `read_only`.
    """
    if explicit is not None and explicit not in SAFETY_LEVELS:
        raise ValueError(f"safety: القيمة يجب أن تكون واحدة من {SAFETY_LEVELS}")
    from app.agent.decision_brain import _ACTION, _SENSITIVE
    found = (SAFETY_SENSITIVE if _SENSITIVE.search(text) else
             SAFETY_SIDE_EFFECT if _ACTION.search(text) else SAFETY_READ_ONLY)
    return max(found, explicit or found, key=_SAFETY_RANK.__getitem__)


def _clean_requirements(req: Any) -> dict:
    if req is None:
        return {}
    if not isinstance(req, dict) or set(req) - {"vision", "tools"}:
        raise ValueError("requirements: vision وtools فقط")
    for key, value in req.items():
        if value not in _NEEDS:
            raise ValueError(f"requirements.{key}: القيمة من {_NEEDS}")
    return dict(req)


def _clean_result(result: Any, extra: dict | None = None) -> str:
    """نتيجة التنفيذ للتخزين: نص منقّى من الأسرار ومقصوص، مع بيانات وصفية."""
    body: dict[str, Any] = dict(extra or {})
    if isinstance(result, dict):
        text = result.get("text")
    else:
        text = result
    if text is not None:
        body["text"] = sanitize_secrets(str(text))[:MAX_RESULT_TEXT_CHARS]
    return _canonical(body) if body else ""


def _row_to_dict(row: sqlite3.Row) -> dict:
    try:
        payload = json.loads(row["payload"] or "{}")
    except ValueError:
        payload = {}
    return {
        "id": row["id"], "owner_id": row["owner_id"],
        "request_id": row["request_id"], "task": row["task"],
        "bindings": payload.get("bindings", {}),
        "subtasks": payload.get("subtasks", []),
        "classification": payload.get("classification", {}),
        "route": row["route"], "status": row["status"],
        "priority": row["priority"], "attempts": row["attempts"],
        "last_error": sanitize_secrets(row["last_error"]),
        "depends_on": _loads(row["depends_on"], []),
        "safety": row["safety"], "approved": bool(row["approved"]),
        "result": _loads(row["result"], None) if row["result"] else None,
        "error_code": row["error_code"], "provider": row["provider"],
        "requirements": payload.get("requirements", {}),
        "created": row["created"], "updated": row["updated"],
        "started_at": row["started_at"], "finished_at": row["finished_at"],
    }


def _loads(text: str, default: Any) -> Any:
    try:
        return json.loads(text) if text else default
    except ValueError:
        return default


class ClaimRefused(ValueError):
    """رفض حجز مهمة للتنفيذ؛ `code` يشرح السبب (لمحرك الاستئناف)."""

    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code


class DeferredTaskQueue:
    """الطابور المحلي للمهام المؤجلة فوق قاعدة `MemoryStore` الحالية.

    لا ينفّذ شيئاً: يخزّن ويسترجع ويغيّر الحالة بين الانتقالات المسموحة فقط.
    """

    def __init__(self, store, max_active: int = MAX_ACTIVE_PER_OWNER) -> None:
        self.store = store
        self.max_active = max_active
        # الجدول يُنشأ مع MemoryStore؛ هذا للمخازن الأقدم (آمن عند التكرار).
        with self.store._conn() as conn:
            ensure_tables(conn)

    # ------------------------------------------------------------- إضافة
    def enqueue(self, owner_id: str, task: str, *,
                bindings: dict | None = None, subtasks: list | None = None,
                classification: dict | None = None,
                priority: int = DEFAULT_PRIORITY,
                request_id: str | None = None,
                depends_on: list | None = None,
                safety: str | None = None,
                requirements: dict | None = None) -> dict:
        """يضيف مهمة مؤجلة. يعيد السجل مع `duplicate` (True إن كان موجوداً).

        يرفع `ValueError` عند: نص فارغ أو طويل، سرّ في النص أو المدخلات،
        تصنيف محلي، أولوية غير صالحة، معرّف طلب مستعمَل لمحتوى مختلف، أو
        امتلاء الطابور النشط.
        """
        owner_id = self.store._validate_owner_id(owner_id)
        task = (task or "").strip() if isinstance(task, str) else ""
        if not task:
            raise ValueError("نص المهمة فارغ")
        if len(task) > MAX_TASK_CHARS:
            raise ValueError("نص المهمة طويل جداً")
        if bindings is None:
            bindings = {}
        if not isinstance(bindings, dict):
            raise ValueError("bindings must be an object")
        if subtasks is None:
            subtasks = []
        if not isinstance(subtasks, list):
            raise ValueError("subtasks must be a list")
        if request_id is not None:
            request_id = request_id.strip() if isinstance(request_id, str) \
                else ""
            if not request_id or len(request_id) > MAX_REQUEST_ID_CHARS:
                raise ValueError("معرّف الطلب غير صالح")
            _scan_secrets(request_id, "request_id")
        priority = _clean_priority(priority)

        # الفحوص قبل أي كتابة: السرّ يُرفض ولا يُخزَّن منه شيء.
        _scan_secrets(task, "task")
        _scan_secrets(bindings, "bindings")
        _scan_secrets(subtasks, "subtasks")
        info = _route_info(classification)
        safety = detect_safety(task, safety)
        deps = self._clean_dependencies(depends_on)
        payload = {"bindings": bindings, "subtasks": subtasks,
                   "classification": info}
        reqs = _clean_requirements(requirements)
        if reqs:
            payload["requirements"] = reqs
        payload_json = _canonical(payload)
        if len(payload_json) > MAX_PAYLOAD_CHARS:
            raise ValueError("بيانات المهمة كبيرة جداً")

        key = _content_key(task, bindings, subtasks, deps)
        now = time.time()
        with self.store._conn() as conn:
            self._check_dependencies_exist(conn, owner_id, deps)
            if request_id is not None:
                found = self._by_request(conn, owner_id, request_id)
                if found is not None:
                    return self._duplicate(found, key)
            found = self._active_by_key(conn, owner_id, key)
            if found is not None:
                return self._duplicate_of(found)
            active = conn.execute(
                "SELECT COUNT(*) FROM deferred_tasks WHERE owner_id = ? "
                "AND status IN ('pending','processing')", (owner_id,)
            ).fetchone()[0]
            if active >= self.max_active:
                raise ValueError("الطابور ممتلئ؛ ألغِ مهام أو انتظر اكتمالها")
            task_id = uuid.uuid4().hex
            try:
                conn.execute(
                    "INSERT INTO deferred_tasks (id, owner_id, request_id,"
                    "dedup_key, task, payload, route, status, priority,"
                    "attempts, last_error, created, updated, depends_on,"
                    "safety) VALUES (?,?,?,?,?,?,?,?,?,0,'',?,?,?,?)",
                    (task_id, owner_id, request_id, key, task, payload_json,
                     info["route"], STATUS_PENDING, priority, now, now,
                     _canonical(deps), safety))
            except sqlite3.IntegrityError:
                # سباق مع طلب متزامن مطابق: نعيد السجل الذي سبقنا.
                found = (self._by_request(conn, owner_id, request_id)
                         if request_id is not None else None)
                found = found or self._active_by_key(conn, owner_id, key)
                if found is None:
                    raise
                return self._duplicate(found, key)
            row = conn.execute("SELECT * FROM deferred_tasks WHERE id = ?",
                               (task_id,)).fetchone()
        return {**_row_to_dict(row), "duplicate": False}

    @staticmethod
    def _by_request(conn, owner_id: str, request_id: str):
        return conn.execute(
            "SELECT * FROM deferred_tasks WHERE owner_id = ? "
            "AND request_id = ?", (owner_id, request_id)).fetchone()

    @staticmethod
    def _active_by_key(conn, owner_id: str, key: str):
        return conn.execute(
            "SELECT * FROM deferred_tasks WHERE owner_id = ? AND "
            "dedup_key = ? AND status IN ('pending','processing')",
            (owner_id, key)).fetchone()

    @staticmethod
    def _duplicate_of(row) -> dict:
        return {**_row_to_dict(row), "duplicate": True}

    @classmethod
    def _duplicate(cls, row, key: str) -> dict:
        if row["dedup_key"] != key:
            raise ValueError("معرّف الطلب مستعمَل لمهمة مختلفة")
        return cls._duplicate_of(row)

    # ------------------------------------------------------------- استرجاع
    def get(self, owner_id: str, task_id: str) -> dict | None:
        owner_id = self.store._validate_owner_id(owner_id)
        with self.store._conn() as conn:
            row = conn.execute(
                "SELECT * FROM deferred_tasks WHERE id = ? AND owner_id = ?",
                (str(task_id), owner_id)).fetchone()
        return _row_to_dict(row) if row else None

    def list(self, owner_id: str, status: str | None = None,
             limit: int = 50) -> list[dict]:
        """المهام بحسب الأولوية (الأكبر أولاً) ثم الأقدم. `status` اختياري."""
        owner_id = self.store._validate_owner_id(owner_id)
        if status is not None and status not in STATUSES:
            raise ValueError("حالة غير معروفة")
        limit = max(1, min(int(limit), MAX_LIST_LIMIT))
        sql = "SELECT * FROM deferred_tasks WHERE owner_id = ?"
        args: list[Any] = [owner_id]
        if status is not None:
            sql += " AND status = ?"
            args.append(status)
        sql += " ORDER BY priority DESC, created ASC, rowid ASC LIMIT ?"
        args.append(limit)
        with self.store._conn() as conn:
            rows = conn.execute(sql, args).fetchall()
        return [_row_to_dict(r) for r in rows]

    def peek_next(self, owner_id: str) -> dict | None:
        """المهمة المنتظرة التالية دون تغيير حالتها (لا تُنفَّذ ولا تُحجز)."""
        found = self.list(owner_id, STATUS_PENDING, limit=1)
        return found[0] if found else None

    def counts(self, owner_id: str) -> dict[str, int]:
        owner_id = self.store._validate_owner_id(owner_id)
        out = {s: 0 for s in STATUSES}
        with self.store._conn() as conn:
            for row in conn.execute(
                    "SELECT status, COUNT(*) AS n FROM deferred_tasks "
                    "WHERE owner_id = ? GROUP BY status", (owner_id,)):
                out[row["status"]] = row["n"]
        return out

    # ------------------------------------------------------------- الحالات
    def transition(self, owner_id: str, task_id: str, new_status: str,
                   error: str | None = None) -> dict:
        """ينقل المهمة بين الحالات المسموحة فقط ويعيد السجل المحدَّث.

        تسجيل حالة فقط: لا ينفّذ شيئاً. `error` يُنقّى من الأسرار ويُقصّ.
        """
        owner_id = self.store._validate_owner_id(owner_id)
        if new_status not in STATUSES:
            raise ValueError("حالة غير معروفة")
        allowed_from = [s for s, nxt in TRANSITIONS.items()
                        if new_status in nxt]
        now = time.time()
        sets = ["status = ?", "updated = ?"]
        args: list[Any] = [new_status, now]
        if new_status == STATUS_PROCESSING:
            sets += ["attempts = attempts + 1", "started_at = ?"]
            args.append(now)
        if new_status in (STATUS_COMPLETED, STATUS_FAILED, STATUS_CANCELLED):
            sets.append("finished_at = ?")
            args.append(now)
        if new_status == STATUS_PENDING:
            sets += ["finished_at = NULL", "started_at = NULL"]
        if new_status == STATUS_FAILED:
            sets.append("last_error = ?")
            args.append(sanitize_secrets(error or "")[:MAX_ERROR_CHARS])
        elif new_status in (STATUS_COMPLETED, STATUS_PROCESSING):
            sets.append("last_error = ''")
        marks = ",".join("?" for _ in allowed_from)
        with self.store._conn() as conn:
            try:
                cur = conn.execute(
                    f"UPDATE deferred_tasks SET {', '.join(sets)} "
                    f"WHERE id = ? AND owner_id = ? AND status IN ({marks})",
                    [*args, str(task_id), owner_id, *allowed_from])
            except sqlite3.IntegrityError:
                raise ValueError(
                    "توجد مهمة نشطة مطابقة؛ لا يمكن إعادة هذه المهمة") from None
            if cur.rowcount == 0:
                row = conn.execute(
                    "SELECT status FROM deferred_tasks WHERE id = ? AND "
                    "owner_id = ?", (str(task_id), owner_id)).fetchone()
                if row is None:
                    raise KeyError("المهمة غير موجودة")
                raise ValueError(
                    f"انتقال غير مسموح: {row['status']} ← {new_status}")
            row = conn.execute("SELECT * FROM deferred_tasks WHERE id = ?",
                               (str(task_id),)).fetchone()
        return _row_to_dict(row)

    def cancel(self, owner_id: str, task_id: str) -> dict:
        return self.transition(owner_id, task_id, STATUS_CANCELLED)

    def recover_interrupted(self, owner_id: str) -> int:
        """بعد إعادة التشغيل: ما بقي `processing` (انقطع تنفيذه) يعود `pending`.

        لا يُنفَّذ شيء؛ يُستدعى صراحةً ولا يعمل تلقائياً. يعيد عدد ما أُعيد.
        """
        owner_id = self.store._validate_owner_id(owner_id)
        with self.store._conn() as conn:
            try:
                cur = conn.execute(
                    "UPDATE deferred_tasks SET status = 'pending', "
                    "started_at = NULL, updated = ? WHERE owner_id = ? "
                    "AND status = 'processing'", (time.time(), owner_id))
            except sqlite3.IntegrityError:
                raise ValueError(
                    "توجد مهمة نشطة مطابقة؛ تعذّر تحرير المهام") from None
        return cur.rowcount

    # ------------------------------------------------------------- الاعتماديات
    @staticmethod
    def _clean_dependencies(depends_on: Any) -> list[str]:
        if depends_on is None:
            return []
        if not isinstance(depends_on, (list, tuple)):
            raise ValueError("depends_on must be a list")
        deps: list[str] = []
        for item in depends_on:
            if not isinstance(item, str) or not item.strip():
                raise ValueError("depends_on: معرّفات نصية فقط")
            if item not in deps:
                deps.append(item.strip())
        if len(deps) > MAX_DEPENDENCIES:
            raise ValueError("اعتماديات كثيرة جداً")
        return deps

    @staticmethod
    def _check_dependencies_exist(conn, owner_id: str, deps: list) -> None:
        for dep in deps:
            row = conn.execute(
                "SELECT status FROM deferred_tasks WHERE id = ? AND "
                "owner_id = ?", (dep, owner_id)).fetchone()
            if row is None:
                raise ValueError(f"مهمة الاعتماد غير موجودة: {dep}")
            if row["status"] == STATUS_CANCELLED:
                raise ValueError(f"مهمة الاعتماد ملغاة: {dep}")

    @staticmethod
    def _dependency_state(conn, owner_id: str, deps: list) -> tuple[str, str]:
        """(الرمز، المعرّف): ready | dependency_pending | dependency_failed |
        dependency_cancelled | dependency_missing. الأسوأ يغلب."""
        worst, which = "ready", ""
        rank = {"ready": 0, "dependency_pending": 1, "dependency_failed": 2,
                "dependency_cancelled": 3, "dependency_missing": 3}
        for dep in deps:
            row = conn.execute(
                "SELECT status FROM deferred_tasks WHERE id = ? AND "
                "owner_id = ?", (dep, owner_id)).fetchone()
            if row is None:
                code = "dependency_missing"
            else:
                code = {STATUS_COMPLETED: "ready",
                        STATUS_FAILED: "dependency_failed",
                        STATUS_CANCELLED: "dependency_cancelled"}.get(
                            row["status"], "dependency_pending")
            if rank[code] > rank[worst]:
                worst, which = code, dep
        return worst, which

    def dependency_state(self, owner_id: str, task_id: str) -> dict:
        """هل اعتماديات المهمة مكتملة؟ قراءة فقط."""
        owner_id = self.store._validate_owner_id(owner_id)
        with self.store._conn() as conn:
            row = conn.execute(
                "SELECT depends_on FROM deferred_tasks WHERE id = ? AND "
                "owner_id = ?", (str(task_id), owner_id)).fetchone()
            if row is None:
                raise KeyError("المهمة غير موجودة")
            code, which = self._dependency_state(
                conn, owner_id, _loads(row["depends_on"], []))
        return {"state": code, "dependency": which or None,
                "ready": code == "ready"}

    def owners_with_pending(self) -> list[str]:
        """ملاك لديهم مهام `pending` (لحلقة المراقبة)."""
        with self.store._conn() as conn:
            return [r[0] for r in conn.execute(
                "SELECT DISTINCT owner_id FROM deferred_tasks "
                "WHERE status = 'pending' ORDER BY owner_id")]

    # ------------------------------------------------------------- الموافقة
    def approve(self, owner_id: str, task_id: str) -> dict:
        """موافقة المستخدم على مهمة `sensitive` (تُستهلك عند حجزها)."""
        owner_id = self.store._validate_owner_id(owner_id)
        with self.store._conn() as conn:
            cur = conn.execute(
                "UPDATE deferred_tasks SET approved = 1, updated = ? "
                "WHERE id = ? AND owner_id = ? AND safety = 'sensitive' "
                "AND status IN ('pending','failed')",
                (time.time(), str(task_id), owner_id))
            if cur.rowcount == 0:
                row = conn.execute(
                    "SELECT status, safety FROM deferred_tasks WHERE id = ? "
                    "AND owner_id = ?", (str(task_id), owner_id)).fetchone()
                if row is None:
                    raise KeyError("المهمة غير موجودة")
                if row["safety"] != SAFETY_SENSITIVE:
                    raise ValueError("المهمة ليست حساسة؛ لا تحتاج موافقة")
                raise ValueError(f"لا تُقبل موافقة على مهمة {row['status']}")
            row = conn.execute("SELECT * FROM deferred_tasks WHERE id = ?",
                               (str(task_id),)).fetchone()
        return _row_to_dict(row)

    # ------------------------------------------------------------- التنفيذ
    def claim(self, owner_id: str, task_id: str) -> dict:
        """يحجز المهمة للتنفيذ ذرّياً (`pending ← processing`) أو يرفض بـ
        `ClaimRefused`. يتحقق في المعاملة نفسها من: الحالة (الملغاة والمنجزة
        لا تُحجز أبداً)، واكتمال الاعتماديات، وموافقة المهمة الحساسة (تُستهلك).
        """
        owner_id = self.store._validate_owner_id(owner_id)
        conn = self.store._conn()
        try:
            conn.execute("BEGIN IMMEDIATE")
            row = conn.execute(
                "SELECT * FROM deferred_tasks WHERE id = ? AND owner_id = ?",
                (str(task_id), owner_id)).fetchone()
            if row is None:
                conn.rollback()
                raise KeyError("المهمة غير موجودة")
            if row["status"] != STATUS_PENDING:
                conn.rollback()
                raise ClaimRefused("not_pending",
                                   f"المهمة {row['status']} لا pending")
            code, which = self._dependency_state(
                conn, owner_id, _loads(row["depends_on"], []))
            if code != "ready":
                conn.rollback()
                raise ClaimRefused(code, f"الاعتماد {which}: {code}")
            if row["safety"] == SAFETY_SENSITIVE and not row["approved"]:
                conn.rollback()
                raise ClaimRefused("needs_approval",
                                   "مهمة حساسة تنتظر موافقة المستخدم")
            now = time.time()
            conn.execute(
                "UPDATE deferred_tasks SET status = 'processing', "
                "attempts = attempts + 1, started_at = ?, updated = ?, "
                "approved = 0, last_error = '', error_code = '' "
                "WHERE id = ?", (now, now, row["id"]))
            conn.commit()
            row = conn.execute("SELECT * FROM deferred_tasks WHERE id = ?",
                               (row["id"],)).fetchone()
            return _row_to_dict(row)
        except BaseException:
            if conn.in_transaction:
                conn.rollback()
            raise
        finally:
            conn.close()

    def finish(self, owner_id: str, task_id: str, *, ok: bool,
               result: Any = None, error: str | None = None,
               error_code: str = "", provider: str = "",
               certainty: str = "") -> dict:
        """يسجّل نهاية التنفيذ: `completed` مع النتيجة أو `failed` مع الخطأ.

        يشترط أن تكون المهمة `processing`؛ فإن ألغاها المستخدم أثناء التنفيذ
        يُرفض التسجيل (`ValueError`) وتبقى `cancelled`. `certainty` (من B110)
        يُحفظ مع النتيجة ليعرف `requeue` هل قد تكون العملية نُفِّذت.
        """
        owner_id = self.store._validate_owner_id(owner_id)
        now = time.time()
        meta = {"ok": bool(ok)}
        if certainty:
            meta["certainty"] = str(certainty)[:40]
        body = _clean_result(result, meta)
        status = STATUS_COMPLETED if ok else STATUS_FAILED
        with self.store._conn() as conn:
            cur = conn.execute(
                "UPDATE deferred_tasks SET status = ?, result = ?, "
                "last_error = ?, error_code = ?, provider = ?, "
                "finished_at = ?, updated = ? WHERE id = ? AND owner_id = ? "
                "AND status = 'processing'",
                (status, body,
                 "" if ok else sanitize_secrets(error or "")[:MAX_ERROR_CHARS],
                 "" if ok else str(error_code)[:60],
                 str(provider)[:60], now, now, str(task_id), owner_id))
            if cur.rowcount == 0:
                row = conn.execute(
                    "SELECT status FROM deferred_tasks WHERE id = ? AND "
                    "owner_id = ?", (str(task_id), owner_id)).fetchone()
                if row is None:
                    raise KeyError("المهمة غير موجودة")
                raise ValueError(
                    f"لا يُسجَّل تنفيذ على مهمة {row['status']}")
            row = conn.execute("SELECT * FROM deferred_tasks WHERE id = ?",
                               (str(task_id),)).fetchone()
        return _row_to_dict(row)

    def release(self, owner_id: str, task_id: str, *, error: str = "",
                error_code: str = "") -> dict:
        """يعيد مهمة `processing` إلى `pending` مع حفظ سبب التأجيل (لم تُنفَّذ
        فعلاً: انقطاع اتصال أو حدّ استخدام). المهام الملغاة لا تتأثر."""
        owner_id = self.store._validate_owner_id(owner_id)
        with self.store._conn() as conn:
            cur = conn.execute(
                "UPDATE deferred_tasks SET status = 'pending', "
                "started_at = NULL, last_error = ?, error_code = ?, "
                "updated = ? WHERE id = ? AND owner_id = ? "
                "AND status = 'processing'",
                (sanitize_secrets(error)[:MAX_ERROR_CHARS],
                 str(error_code)[:60], time.time(), str(task_id), owner_id))
            if cur.rowcount == 0:
                raise ValueError("المهمة ليست قيد التنفيذ")
            row = conn.execute("SELECT * FROM deferred_tasks WHERE id = ?",
                               (str(task_id),)).fetchone()
        return _row_to_dict(row)

    def requeue(self, owner_id: str, task_id: str, *,
                confirm_maybe_executed: bool = False,
                max_attempts: int = DEFAULT_MAX_ATTEMPTS) -> dict:
        """يتيح استئناف مهمة متعثرة (`failed ← pending`) لاحقاً.

        يرفض عند بلوغ حدّ المحاولات، وعند أن تكون المهمة غير قراءة فقط وقد
        تكون نُفِّذت فعلاً (`maybe_executed`) ما لم يؤكّد المستدعي صراحةً.
        المهمة الحساسة تحتاج موافقة جديدة (`approve`) قبل أن تُحجز.
        """
        task = self.get(owner_id, task_id)
        if task is None:
            raise KeyError("المهمة غير موجودة")
        if task["status"] != STATUS_FAILED:
            raise ValueError(f"لا تُعاد صفّاً إلا المهمة failed ({task['status']})")
        if task["attempts"] >= max_attempts:
            raise ValueError("بلغت المهمة الحدّ الأقصى للمحاولات")
        certainty = (task["result"] or {}).get("certainty")
        if (task["safety"] != SAFETY_READ_ONLY and certainty ==
                "maybe_executed" and not confirm_maybe_executed):
            raise ValueError(
                "قد تكون العملية نُفِّذت فعلاً؛ أكّد صراحةً قبل إعادتها")
        return self.transition(owner_id, task_id, STATUS_PENDING)
