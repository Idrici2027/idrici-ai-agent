"""فهرس النسخ الاحتياطي الموحد للعقل على الخادم (B129A).

الغرض: أن تحمل استجابة `/backup` الموجودة أصلاً **فهرساً** لعناصر العقل التي
يملكها الخادم (الذكريات والتجارب والمهارات) بهويتها ومكان تخزينها وحالتها
ومراجع إصداراتها وعلاقاتها وعلامات الحذف النهائي، ليجمعها الهاتف مع بيانات
عقله في أساس واحد (`brain_backup_foundation.dart`) دون أي نظام موازٍ.

قرارات التصميم:
* **قراءة فقط.** لا جدول جديد ولا قاعدة جديدة ولا ترحيلة ولا كتابة في أي
  جدول. كل ما هنا مشتق عند الطلب من جداول موجودة أصلاً: `memories` و
  `experiences` و `skills` و `skill_versions` (B83) و `procedure_sources`
  (B100) و `deletion_tombstones` (B128A).
* **لا نسخ للمحتوى.** المحتوى يبقى في القوائم الموجودة في الاستجابة نفسها
  (`memories`/`experiences`/`skills`)؛ الفهرس يربط كل عنصر بمحتواه ببصمة
  `contentSha256` فقط، فلا يتكرر تخزين النص.
* **المعرّف الأصلي كما هو.** عدد صحيح `AUTOINCREMENT` لا يُعاد ترقيمه ولا
  يُحوَّل، ومفتاح العنصر `server:<المعرّف>` هو نفسه مفتاح اللوحات.
* **مصدر التعلم لا يُخمَّن.** الخادم لا يسجّل حقل مصدر التعلم، فيُكتب
  `source: null`؛ وما يعرفه فعلاً يُكتب كمرجع أصل (`origin`) مثل معرّف
  المحادثة للتجربة.
* **الحالة (B130):** للخادم الآن عمودا `state`/`state_at` لكل عنصر
  (`active` أو `disabled`)، ويُنقل `status` من الصف الفعلي بدل ثابت `active`.
* **علامات الحذف النهائي تُنقل كما هي** ولا تُقصّ ولا تُحذف، بلا أي محتوى
  (النوع والمعرّف والهوية المشتركة ومعرّف الطلب والوقت)، وكل أثر يخص المالك
  أو بلا مالك (الذكريات عامة).
* **الفشل صريح.** إن تعذّرت القراءة يعيد [unavailable] علامة
  `available: false` ولا يُخفي الاستجابة الأصلية ولا يدّعي فهرساً فارغاً.

ما لا يفعله: لا يستعيد شيئاً (الاستعادة في B129)، ولا يعدّل محركات التعلم
أو سلوك المحادثة.
"""
from __future__ import annotations

import hashlib
import json
import sqlite3
import time

FORMAT_NAME = "idrici-brain-index"
FORMAT_VERSION = 1
STORE = "server"

# الحدود نفسها التي يطبّقها `export_data` على القوائم، كي يطابق الفهرس
# العناصر التي يحملها المحتوى في الاستجابة نفسها.
MAX_EXPERIENCES = 500
MAX_SKILLS = 200
MAX_VERSIONS_PER_SKILL = 50
MAX_REASON_CHARS = 120


def _has_table(conn: sqlite3.Connection, name: str) -> bool:
    return conn.execute(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name = ?", (name,)
    ).fetchone() is not None


def content_sha256(*fields: str | None) -> str:
    """بصمة محتوى عنصر: JSON حتمي لقائمة الحقول (نص فارغ لما لا قيمة له)."""
    payload = json.dumps(
        [f or "" for f in fields], ensure_ascii=False, separators=(",", ":")
    )
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


def item_key(item_id: int) -> str:
    return f"{STORE}:{int(item_id)}"


def unavailable(reason: str) -> dict:
    """فهرس غير متاح: يُعلن ذلك صراحة بدل أن يبدو فارغاً."""
    return {
        "format": FORMAT_NAME,
        "formatVersion": FORMAT_VERSION,
        "store": STORE,
        "available": False,
        "error": reason[:200],
        "generatedAt": time.time(),
    }


def _memory_items(conn: sqlite3.Connection) -> tuple[list[dict], int]:
    rows = conn.execute(
        "SELECT id, content, category, created, updated, state FROM memories "
        "ORDER BY updated DESC"
    ).fetchall()
    items = [
        {
            "kind": "memory",
            "store": STORE,
            "id": r["id"],
            "key": item_key(r["id"]),
            "category": r["category"],
            "source": None,
            "origin": None,
            "status": r["state"],
            "created": r["created"],
            "updated": r["updated"],
            "contentSha256": content_sha256(r["content"]),
        }
        for r in rows
    ]
    return items, len(items)


def _experience_items(conn: sqlite3.Connection, owner_id: str) -> tuple[list[dict], int]:
    total = conn.execute(
        "SELECT COUNT(*) FROM experiences WHERE owner_id = ?", (owner_id,)
    ).fetchone()[0]
    rows = conn.execute(
        "SELECT id, title, content, category, outcome, conversation_id, "
        "created, updated, state FROM experiences WHERE owner_id = ? "
        "ORDER BY updated DESC LIMIT ?",
        (owner_id, MAX_EXPERIENCES),
    ).fetchall()
    items = [
        {
            "kind": "experience",
            "store": STORE,
            "id": r["id"],
            "key": item_key(r["id"]),
            "category": r["category"],
            "source": None,
            "origin": (
                {"conversation_id": r["conversation_id"]}
                if r["conversation_id"] is not None
                else None
            ),
            "status": r["state"],
            "created": r["created"],
            "updated": r["updated"],
            "contentSha256": content_sha256(r["title"], r["content"], r["outcome"]),
        }
        for r in rows
    ]
    return items, total


def _skill_items(conn: sqlite3.Connection, owner_id: str) -> tuple[list[dict], int]:
    total = conn.execute(
        "SELECT COUNT(*) FROM skills WHERE owner_id = ?", (owner_id,)
    ).fetchone()[0]
    rows = conn.execute(
        "SELECT id, name, description, content, created, updated, state "
        "FROM skills WHERE owner_id = ? ORDER BY updated DESC LIMIT ?",
        (owner_id, MAX_SKILLS),
    ).fetchall()
    has_versions = _has_table(conn, "skill_versions")
    items = []
    for r in rows:
        current = None
        if has_versions:
            v = conn.execute(
                "SELECT MAX(version) FROM skill_versions WHERE skill_id = ?",
                (r["id"],),
            ).fetchone()[0]
            current = int(v) if v else None
        items.append(
            {
                "kind": "skill",
                "store": STORE,
                "id": r["id"],
                "key": item_key(r["id"]),
                "category": None,
                "source": None,
                "origin": None,
                "status": r["state"],
                "created": r["created"],
                "updated": r["updated"],
                # الإصدار الحالي كما يحسبه `skill_quality.current_version`:
                # لا سجل إصدارات = الإصدار 1 الضمني.
                "version": current if current is not None else 1,
                "contentSha256": content_sha256(
                    r["name"], r["description"], r["content"]
                ),
            }
        )
    return items, total


def _version_refs(conn: sqlite3.Connection, owner_id: str, skill_ids: list[int]) -> list[dict]:
    """مراجع إصدارات المهارات (رقم الإصدار وبصمة نصه ووقته) بلا نص الإصدار."""
    if not skill_ids or not _has_table(conn, "skill_versions"):
        return []
    out: list[dict] = []
    for skill_id in skill_ids:
        rows = conn.execute(
            "SELECT version, name, description, content, reason, created "
            "FROM skill_versions WHERE owner_id = ? AND skill_id = ? "
            "ORDER BY version DESC LIMIT ?",
            (owner_id, skill_id, MAX_VERSIONS_PER_SKILL),
        ).fetchall()
        for r in reversed(rows):  # الأقدم أولاً
            out.append(
                {
                    "skillId": skill_id,
                    "skillKey": item_key(skill_id),
                    "version": r["version"],
                    "created": r["created"],
                    "reason": (r["reason"] or "")[:MAX_REASON_CHARS],
                    "contentSha256": content_sha256(
                        r["name"], r["description"], r["content"]
                    ),
                }
            )
    return out


def _relations(conn: sqlite3.Connection, owner_id: str) -> list[dict]:
    """علاقات الاستعادة الضرورية: أي إصدار مهارة تعلّم من أي تجربة (B100)."""
    if not _has_table(conn, "procedure_sources"):
        return []
    rows = conn.execute(
        "SELECT skill_id, skill_version, experience_id, outcome, created "
        "FROM procedure_sources WHERE owner_id = ? AND experience_id IS NOT NULL "
        "ORDER BY id",
        (owner_id,),
    ).fetchall()
    return [
        {
            "type": "skill_version_experience",
            "from": {"kind": "skill", "key": item_key(r["skill_id"]),
                     "version": r["skill_version"]},
            "to": {"kind": "experience", "key": item_key(r["experience_id"])},
            "outcome": r["outcome"],
            "created": r["created"],
        }
        for r in rows
    ]


def _tombstones(conn: sqlite3.Connection, owner_id: str) -> list[dict]:
    """علامات الحذف النهائي كلها (لا تُقصّ): المالك نفسه أو بلا مالك."""
    if not _has_table(conn, "deletion_tombstones"):
        return []
    rows = conn.execute(
        "SELECT kind, item_id, owner_id, shared_id, request_id, deleted "
        "FROM deletion_tombstones WHERE owner_id IN (?, '') "
        "ORDER BY deleted, kind, item_id",
        (owner_id,),
    ).fetchall()
    return [
        {
            "kind": r["kind"],
            "store": STORE,
            "id": r["item_id"],
            "key": item_key(r["item_id"]),
            "sharedId": r["shared_id"],
            "requestId": r["request_id"],
            "deleted": r["deleted"],
            "permanent": True,
        }
        for r in rows
    ]


def build(conn: sqlite3.Connection, owner_id: str) -> dict:
    """يبني فهرس الخادم للمالك. يقرأ فقط ويعيد قاموساً قابلاً لـ JSON.

    [conn] اتصال بـ `row_factory = sqlite3.Row` (كما يعيده `MemoryStore._conn`).
    """
    memories, memories_total = _memory_items(conn)
    experiences, experiences_total = _experience_items(conn, owner_id)
    skills, skills_total = _skill_items(conn, owner_id)
    return {
        "format": FORMAT_NAME,
        "formatVersion": FORMAT_VERSION,
        "store": STORE,
        "available": True,
        "generatedAt": time.time(),
        "items": memories + experiences + skills,
        # `listed < total` يعني أن الحدّ قصّ القائمة؛ لا يُدّعى الاكتمال.
        "counts": {
            "memory": {"listed": len(memories), "total": memories_total},
            "experience": {"listed": len(experiences), "total": experiences_total},
            "skill": {"listed": len(skills), "total": skills_total},
        },
        "versions": _version_refs(conn, owner_id, [s["id"] for s in skills]),
        "relations": _relations(conn, owner_id),
        "tombstones": _tombstones(conn, owner_id),
    }


def safe_build(conn: sqlite3.Connection, owner_id: str) -> dict:
    """مثل [build] لكن الإخفاق يصبح فهرساً غير متاح بدل أن يُسقط النسخة."""
    try:
        return build(conn, owner_id)
    except sqlite3.Error as exc:
        return unavailable(f"{type(exc).__name__}: {exc}")
