"""سجل منع عودة العناصر المحذوفة نهائياً على الخادم (B128A).

الغرض: أن يبقى أثر «هذا العنصر حُذف نهائياً» بعد حذف صفه، مرتبطاً بهويته
المشتركة مع نسخة الهاتف (`shared_id`) وبمعرّفه الأصلي على الخادم، فيصبح طلب
الحذف المكرر آمناً (نجاح بلا أثر جانبي) ولا يُعاد نشر العنصر باسمه القديم.

ما يفعله:
* جدول إضافي واحد (`CREATE TABLE IF NOT EXISTS`) بالنمط نفسه لبقية الوحدات
  (`ensure_tables`)؛ لا قاعدة جديدة ولا ترحيلة. الصف يُكتب في **معاملة الحذف
  نفسها** (ذرّياً مع حذف الصف الأصلي)، فلا يوجد حذف بلا أثر ولا أثر بلا حذف.
* لا يحفظ أي محتوى للعنصر (لا نص ولا عنوان ولا اسم): النوع والمعرّف والمالك
  ومعرّف الهوية المشتركة ومعرّف الطلب والوقت فقط. فالحذف النهائي يبقى نهائياً.
* المعرّفات على الخادم `AUTOINCREMENT` فلا يُعاد استعمال معرّف محذوف أبداً،
  وهذا ما يجعل مفتاح (النوع، المعرّف) هوية صالحة للمنع.

B128A1: يكمل الحذف النهائي في الوحدة نفسها (لا نظام جديد):
* `purge_derived`: يحذف في معاملة الحذف نفسها كل السجلات والمشتقات التابعة
  للعنصر (إصدارات ومقترحات وتشغيلات وتفعيلات وإخفاقات وتقييمات ومراجع
  الاسترجاع ولقطات السياق المخبّأة...) ويفكّ المؤشرات التي لا يجوز حذف
  صفوفها (مؤشر تجربة في إخفاق، خطوات مهمة فرعية في خطة).
* `remaining_derived`: يتحقق بعد التنظيف من اختفاء كل شيء؛ إن بقي أثر تُلغى
  المعاملة كلها ولا يُعلَن النجاح.
* `ensure_guards`: مشغّلات قاعدة بيانات (`BEFORE INSERT ... RAISE(IGNORE)`) تمنع
  إعادة كتابة أي صف مشتق يشير إلى هوية محذوفة، أياً كان مسار الإدخال
  (تعلّم أو استيراد أو مهمة قديمة). المنع بالهوية فقط (النوع + المعرّف)، لا
  بمحتوى محفوظ.

ما لا يفعله: لا يمنع إنشاء عنصر **جديد** بالمحتوى نفسه (إنشاء مقصود بمعرّف جديد،
ولا تشابه نصي يُعدّ هوية). `context_history` سجل إلحاق فقط يحمل مراجع بلا نصوص،
فيبقى كما صُمّم؛ أما لقطات السياق (`context_snapshots`) فهي ذاكرة تخزين مؤقت
تحمل نصوصاً وتُحذف.
"""
from __future__ import annotations

import json
import re
import sqlite3
import time

# الأنواع التي لها صف على الخادم (المعرفة هاتفية فقط).
KINDS = ("memory", "experience", "skill")

MAX_TOKEN_CHARS = 128
_TOKEN_OK = re.compile(r"^[A-Za-z0-9._:\-]+$")


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS deletion_tombstones ("
        "kind TEXT NOT NULL CHECK(kind IN ('memory','experience','skill')),"
        "item_id INTEGER NOT NULL,"
        "owner_id TEXT NOT NULL DEFAULT '',"
        "shared_id TEXT,"
        "request_id TEXT,"
        "deleted REAL NOT NULL,"
        "PRIMARY KEY(kind, item_id))"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_deletion_tombstones_shared "
        "ON deletion_tombstones(shared_id)"
    )
    ensure_guards(conn)


def clean_token(value: str | None, name: str) -> str | None:
    """يتحقق من معرّف اختياري (طلب/هوية مشتركة). None أو فارغ = غير موجود.

    القيمة غير السليمة تُرفض (ValueError) ولا تُصحَّح بصمت.
    """
    if value is None:
        return None
    value = value.strip()
    if not value:
        return None
    if len(value) > MAX_TOKEN_CHARS or not _TOKEN_OK.match(value):
        raise ValueError(f"{name} is invalid")
    return value


def record(
    conn: sqlite3.Connection,
    kind: str,
    item_id: int,
    owner_id: str = "",
    request_id: str | None = None,
    shared_id: str | None = None,
) -> bool:
    """يسجّل الأثر داخل معاملة المستدعي. يعيد True إن أُنشئ أثر جديد.

    تكرار التسجيل لا ينشئ صفاً ثانياً ولا يستبدل الأول (الأقدم يحكم)؛ لكن
    معرّف الهوية المشتركة يُستكمل إن لم يكن مسجَّلاً من قبل.
    """
    if kind not in KINDS:
        raise ValueError("unsupported kind")
    cur = conn.execute(
        "INSERT OR IGNORE INTO deletion_tombstones "
        "(kind, item_id, owner_id, shared_id, request_id, deleted) "
        "VALUES (?, ?, ?, ?, ?, ?)",
        (kind, int(item_id), owner_id or "", shared_id, request_id, time.time()),
    )
    created = cur.rowcount > 0
    if not created and shared_id:
        conn.execute(
            "UPDATE deletion_tombstones SET shared_id = ? "
            "WHERE kind = ? AND item_id = ? AND shared_id IS NULL",
            (shared_id, kind, int(item_id)),
        )
    return created


def is_deleted(
    conn: sqlite3.Connection,
    kind: str,
    item_id: int,
    owner_id: str | None = None,
) -> bool:
    """هل حُذف العنصر نهائياً؟ إن مُرّر [owner_id] فيجب أن يطابق مالك الأثر
    (لا يكشف مالك آخر ولا يُعامَل حذفه كحذف لعنصر غيره)."""
    row = conn.execute(
        "SELECT owner_id FROM deletion_tombstones WHERE kind = ? AND item_id = ?",
        (kind, int(item_id)),
    ).fetchone()
    if row is None:
        return False
    return owner_id is None or row[0] == (owner_id or "")


def is_shared_id_deleted(conn: sqlite3.Connection, shared_id: str) -> bool:
    """هل حُذفت هوية مشتركة (أي نسخة منها)؟"""
    return conn.execute(
        "SELECT 1 FROM deletion_tombstones WHERE shared_id = ? LIMIT 1",
        (shared_id,),
    ).fetchone() is not None


# ---------------------------------------------------------------------------
# B128A1: تنظيف المشتقات والتحقق ومنع إعادة الكتابة
# ---------------------------------------------------------------------------

class DeletionVerificationError(RuntimeError):
    """بقي أثر للعنصر المحذوف بعد التنظيف؛ تُلغى معاملة الحذف ولا يُعلَن نجاح."""


# جداول فيها عمود يشير إلى مهارة بمعرّفها (تُحذف صفوفها مع المهارة).
_SKILL_DELETE = (
    ("skill_versions", "skill_id"),
    ("skill_proposals", "skill_id"),
    ("skill_activations", "skill_id"),
    ("skill_evaluations", "skill_id"),
    ("skill_run_log", "skill_id"),
    ("skill_step_timings", "skill_id"),
    ("execution_failures", "skill_id"),
    ("recommendation_outcomes", "skill_id"),
    ("procedure_sources", "skill_id"),
    ("task_knowledge_suggestions", "target_skill_id"),
)
# أعمدة مؤشر اختيارية: لا يُحذف صفها (له وجود مستقل)، بل يُفكّ المؤشر فقط.
_SCRUB_NULL = {
    "skill": (("task_knowledge_sources", "skill_id"),),
    "experience": (
        ("execution_failures", "experience_id"),
        ("procedure_sources", "experience_id"),
    ),
}
# جداول (نوع، معرّف) عامة: kind/item_id و target_kind/target_id و subject_kind/...
_KIND_PAIR_TABLES = (
    ("recall_feedback", "kind", "item_id"),
    ("recall_stats", "kind", "item_id"),
    ("task_knowledge_links", "target_kind", "target_id"),
    ("quality_findings", "subject_kind", "subject_id"),
    ("quality_suggestions", "target_kind", "target_id"),
)
# مشغّلات المنع: (جدول، عمود المهارة/التجربة، النوع).
_GUARD_COLUMNS = (
    tuple((t, c, "skill") for t, c in _SKILL_DELETE)
    + (("task_knowledge_sources", "skill_id", "skill"),
       ("skill_drafts", "skill_id", "skill"),
       ("composite_subtasks", "skill_id", "skill"),
       ("execution_failures", "experience_id", "experience"),
       ("procedure_sources", "experience_id", "experience"))
)


def _has_table(conn: sqlite3.Connection, name: str) -> bool:
    return conn.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name = ?", (name,)
    ).fetchone() is not None


def ensure_guards(conn: sqlite3.Connection) -> None:
    """مشغّلات تتجاهل بصمت أي إدخال يشير إلى هوية حُذفت نهائياً.

    تُنشأ بـ`CREATE TRIGGER IF NOT EXISTS` (تُستكمل على القواعد القديمة عند
    الفتح) وتتخطى أي جدول غير موجود بعد.
    """
    for table, col, kind in _GUARD_COLUMNS:
        if not _has_table(conn, table):
            continue
        conn.execute(
            f"CREATE TRIGGER IF NOT EXISTS deletion_guard_{table}_{col} "
            f"BEFORE INSERT ON {table} "
            f"WHEN NEW.{col} IS NOT NULL AND EXISTS ("
            f"SELECT 1 FROM deletion_tombstones t "
            f"WHERE t.kind = '{kind}' AND t.item_id = NEW.{col}) "
            f"BEGIN SELECT RAISE(IGNORE); END"
        )
    for table, kcol, icol in _KIND_PAIR_TABLES:
        if not _has_table(conn, table):
            continue
        conn.execute(
            f"CREATE TRIGGER IF NOT EXISTS deletion_guard_{table}_{kcol} "
            f"BEFORE INSERT ON {table} "
            f"WHEN NEW.{icol} IS NOT NULL AND EXISTS ("
            f"SELECT 1 FROM deletion_tombstones t "
            f"WHERE t.kind = NEW.{kcol} AND t.item_id = NEW.{icol}) "
            f"BEGIN SELECT RAISE(IGNORE); END"
        )


def _ref_id(raw: str | None) -> int | None:
    try:
        value = json.loads(raw or "{}")
    except (TypeError, ValueError):
        return None
    if isinstance(value, dict) and isinstance(value.get("id"), int):
        return value["id"]
    return None


def _attempt_ids(conn: sqlite3.Connection, kind: str, item_id: int) -> list[int]:
    """محاولات عقل القرار التي يشير مرجعها JSON إلى المهارة (kind='skill')."""
    if kind != "skill" or not _has_table(conn, "brain_attempts"):
        return []
    rows = conn.execute(
        "SELECT id, ref FROM brain_attempts WHERE kind = 'skill'"
    ).fetchall()
    return [r[0] for r in rows if _ref_id(r[1]) == item_id]


def _snapshot_ids(conn: sqlite3.Connection, kind: str, item_id: int) -> list[int]:
    """لقطات السياق (ذاكرة مخزنة) التي تحمل مرجع العنصر؛ غير المقروءة تُعدّ مرتبطة."""
    if not _has_table(conn, "context_snapshots"):
        return []
    want = f"{kind}:{int(item_id)}"
    out: list[int] = []
    for row in conn.execute("SELECT id, payload FROM context_snapshots").fetchall():
        try:
            data = json.loads(row[1])
        except (TypeError, ValueError):
            out.append(row[0])
            continue
        refs: set = set()
        if isinstance(data, dict):
            for key in ("items", "decisions", "constraints", "omitted"):
                for it in data.get(key) or []:
                    if isinstance(it, dict):
                        refs.add(it.get("ref"))
        if want in refs:
            out.append(row[0])
    return out


def _subtask_scrub_where(item_id: int) -> tuple[str, tuple]:
    return ("(skill_id = ?) OR (source_kind = 'skill' AND source_id = ?)",
            (item_id, item_id))


def purge_derived(conn: sqlite3.Connection, kind: str, item_id: int) -> dict:
    """يحذف المشتقات التابعة ويفكّ المؤشرات داخل معاملة المستدعي. يعيد العدّادات.

    آمن للتكرار (لا يجد شيئاً في المرة الثانية)، ويُستدعى حتى لو لم يوجد صف
    العنصر لتنظيف يتامى مسارات حذف قديمة.
    """
    if kind not in KINDS:
        raise ValueError("unsupported kind")
    item_id = int(item_id)
    counts: dict[str, int] = {}

    def run(label: str, sql: str, args: tuple) -> None:
        n = conn.execute(sql, args).rowcount
        if n:
            counts[label] = counts.get(label, 0) + n

    for table, kcol, icol in _KIND_PAIR_TABLES:
        if _has_table(conn, table):
            run(table, f"DELETE FROM {table} WHERE {kcol} = ? AND {icol} = ?",
                (kind, item_id))
    for table, col in _SCRUB_NULL.get(kind, ()):
        if _has_table(conn, table):
            run(f"{table}.{col}",
                f"UPDATE {table} SET {col} = NULL WHERE {col} = ?", (item_id,))

    if kind == "skill":
        proc_ids: list[int] = []
        if _has_table(conn, "procedure_sources"):
            proc_ids = [r[0] for r in conn.execute(
                "SELECT DISTINCT procedure_id FROM procedure_sources "
                "WHERE skill_id = ?", (item_id,))]
        if _has_table(conn, "skill_drafts"):
            if _has_table(conn, "skill_draft_events"):
                run("skill_draft_events",
                    "DELETE FROM skill_draft_events WHERE draft_id IN "
                    "(SELECT id FROM skill_drafts WHERE skill_id = ?)",
                    (item_id,))
            run("skill_drafts",
                "DELETE FROM skill_drafts WHERE skill_id = ?", (item_id,))
        for table, col in _SKILL_DELETE:
            if _has_table(conn, table):
                run(table, f"DELETE FROM {table} WHERE {col} = ?", (item_id,))
        # نمط إجراء فقد كل مصادره صار مشتقاً يتيماً.
        if proc_ids and _has_table(conn, "procedures"):
            for pid in proc_ids:
                run("procedures",
                    "DELETE FROM procedures WHERE id = ? AND NOT EXISTS ("
                    "SELECT 1 FROM procedure_sources WHERE procedure_id = ?)",
                    (pid, pid))
        if _has_table(conn, "composite_subtasks"):
            where, args = _subtask_scrub_where(item_id)
            run("composite_subtasks",
                "UPDATE composite_subtasks SET skill_id = NULL, "
                "skill_version = NULL, source_kind = 'none', source_id = NULL, "
                "steps = '[]', selection = '{}' WHERE " + where, args)
        for att in _attempt_ids(conn, kind, item_id):
            run("brain_attempts", "DELETE FROM brain_attempts WHERE id = ?", (att,))

    for sid in _snapshot_ids(conn, kind, item_id):
        run("context_snapshots", "DELETE FROM context_snapshots WHERE id = ?", (sid,))
    return counts


def remaining_derived(conn: sqlite3.Connection, kind: str, item_id: int) -> list[str]:
    """أسماء المواضع التي ما زال فيها أثر للعنصر (قائمة فارغة = اختفى كل شيء)."""
    if kind not in KINDS:
        raise ValueError("unsupported kind")
    item_id = int(item_id)
    left: list[str] = []

    def count(label: str, sql: str, args: tuple) -> None:
        if conn.execute(sql, args).fetchone()[0]:
            left.append(label)

    for table, kcol, icol in _KIND_PAIR_TABLES:
        if _has_table(conn, table):
            count(table, f"SELECT COUNT(*) FROM {table} "
                         f"WHERE {kcol} = ? AND {icol} = ?", (kind, item_id))
    for table, col in _SCRUB_NULL.get(kind, ()):
        if _has_table(conn, table):
            count(f"{table}.{col}",
                  f"SELECT COUNT(*) FROM {table} WHERE {col} = ?", (item_id,))
    if kind == "skill":
        for table, col in _SKILL_DELETE + (("skill_drafts", "skill_id"),):
            if _has_table(conn, table):
                count(table, f"SELECT COUNT(*) FROM {table} WHERE {col} = ?",
                      (item_id,))
        if _has_table(conn, "composite_subtasks"):
            where, args = _subtask_scrub_where(item_id)
            count("composite_subtasks",
                  "SELECT COUNT(*) FROM composite_subtasks WHERE " + where, args)
        if _attempt_ids(conn, kind, item_id):
            left.append("brain_attempts")
    if _snapshot_ids(conn, kind, item_id):
        left.append("context_snapshots")
    return left


def finalize(conn: sqlite3.Connection, kind: str, item_id: int,
             row_table: str, owner_id: str | None = None) -> None:
    """يُستدعى داخل معاملة الحذف بعد حذف الصف: ينظّف المشتقات ثم يتحقق.

    يرفع [DeletionVerificationError] إن بقي الصف نفسه أو أي مشتق، فتُلغى
    المعاملة (فلا حذف جزئي ولا أثر حذف بلا حذف فعلي).
    """
    purge_derived(conn, kind, item_id)
    left = remaining_derived(conn, kind, item_id)
    if conn.execute(
        f"SELECT 1 FROM {row_table} WHERE id = ?", (int(item_id),)
    ).fetchone() is not None:
        left.append(row_table)
    if left:
        raise DeletionVerificationError(
            "deletion not verified: " + ", ".join(sorted(set(left))))
