"""استقبال قائمة الأسئلة المؤجلة من الهاتف (C5B4).

الأسئلة المؤجلة هي أسئلة **عجز العقل المحلي عنها** (C5A). هذه الوحدة تحفظ
نسخة منها على الخادم عندما يوافق المستخدم صراحةً على إرسالها، لتُراجَع
وتُتعلَّم لاحقاً. القاعدة الحاكمة:

* **ليست معرفة ولا إجابة.** لا عمود «إجابة» في الجدول أصلاً، والحالة محصورة
  بقيمة واحدة (`deferred`) بقيد `CHECK`، فلا يمكن لأي مسار إدخال أن يحوّل
  الصف إلى «مجاب» أو «معرفة». أي حقل `answer` أو `isKnowledge` في الحمولة
  يُتجاهَل. لا تُكتب هذه الصفوف في جداول الذكريات ولا التجارب ولا المهارات،
  فلا يجدها البحث ولا الاسترجاع ولا يحصيها سجل التعلم، ولا تدخل `/backup`.
* **الهوية معرّف الهاتف الثابت** (`dq-...`) لكل مالك: (`owner_id`, `id`)
  مفتاح أساسي. إعادة إرسال الحمولة نفسها (مثلاً بعد ضياع الردّ) لا تضيف صفاً
  ولا تغيّر نص السؤال الأول؛ تدمج فقط العدّاد وآخر ظهور والسياق (الأحدث
  يكسب) دون أن ينقص عدّاد أو يتراجع وقت. فلا تكرار ولا فقد.
* **السياق وسبب العجز يُحفظان كما وصلا** (بعد تنقية الأسرار والقص): نص السؤال،
  معرّف المحادثة، آخر رسائل سابقة، كلمات البحث، أعداد ما أُسقط، سبب العجز
  ووصفه، وحالة الخادم وقت السؤال.
* **الأسرار:** سؤال يشبه سراً يُرفض ولا يُخزَّن؛ ورسالة سياق تشبه سراً تُسقَط.
* **حدود:** 100 عنصر في الطلب الواحد، و1000 عنصر لكل مالك (الجديد فوق السقف
  يُرفض بسبب `limit` ولا يُسقِط قديماً بصمت)، وحدود أطوال لكل حقل.
* **النتيجة لكل معرّف صراحةً** (`accepted` / `duplicate` / `rejected`)؛ والهاتف
  لا يعدّ العنصر واصلاً إلا إن عاد معرّفه بنتيجة `accepted` أو `duplicate`.

جدول إضافي واحد (`CREATE TABLE IF NOT EXISTS`)، بلا ترحيلة ولا مساس بأي جدول
آخر.
"""
from __future__ import annotations

import json
import re
import sqlite3
import time
from datetime import datetime, timezone
from typing import Any

MAX_BATCH = 100
MAX_PER_OWNER = 1000
MAX_QUESTION_CHARS = 400
MAX_CONTEXT_TURNS = 3
MAX_CONTEXT_CHARS = 160
MAX_TERMS = 20
MAX_TERM_CHARS = 64
MAX_OMITTED_KEYS = 20
MAX_LIST_LIMIT = 200

STATUS_DEFERRED = "deferred"

RESULT_ACCEPTED = "accepted"
RESULT_DUPLICATE = "duplicate"
RESULT_REJECTED = "rejected"

_ID_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")
_ROLES = ("user", "assistant")


def ensure_tables(conn: sqlite3.Connection) -> None:
    """ينشئ جدول الأسئلة المؤجلة (إضافة فقط، آمن عند التكرار)."""
    conn.execute(
        "CREATE TABLE IF NOT EXISTS deferred_questions ("
        "owner_id TEXT NOT NULL,"
        "id TEXT NOT NULL,"
        "status TEXT NOT NULL DEFAULT 'deferred' CHECK(status = 'deferred'),"
        "question TEXT NOT NULL,"
        "conversation_id TEXT NOT NULL DEFAULT '',"
        "reason TEXT NOT NULL DEFAULT 'unknown',"
        "reason_text TEXT NOT NULL DEFAULT '',"
        "terms TEXT NOT NULL DEFAULT '[]',"
        "omitted TEXT NOT NULL DEFAULT '{}',"
        "retrieval_skip TEXT,"
        "context TEXT NOT NULL DEFAULT '[]',"
        "client_outcome TEXT NOT NULL DEFAULT '',"
        "created REAL NOT NULL,"
        "last_seen REAL NOT NULL,"
        "seen_count INTEGER NOT NULL DEFAULT 1 CHECK(seen_count >= 1),"
        "received REAL NOT NULL,"
        "updated REAL NOT NULL,"
        "PRIMARY KEY(owner_id, id))"
    )
    conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_deferred_questions_owner_seen "
        "ON deferred_questions(owner_id, last_seen DESC)"
    )


# --------------------------------------------------------------- أدوات داخلية
def _memory_module():
    # استيراد متأخر: memory.py يستورد هذه الوحدة عند الإنشاء (تفادي الدوران).
    from app.agent import memory
    return memory


def _is_secret(text: str) -> bool:
    if not text:
        return False
    return bool(_memory_module().looks_secret(text))


def _clip(value: Any, limit: int) -> str:
    if not isinstance(value, str):
        return ""
    flat = " ".join(value.split())
    return flat if len(flat) <= limit else flat[: limit - 1] + "\u2026"


def _epoch(value: Any, fallback: float, now: float) -> float:
    """يحوّل وقت ISO 8601 إلى ثوانٍ؛ غير الصالح يعود إلى [fallback]."""
    if isinstance(value, str) and value.strip():
        text = value.strip().replace("Z", "+00:00")
        try:
            parsed = datetime.fromisoformat(text)
        except ValueError:
            return fallback
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=timezone.utc)
        stamp = parsed.timestamp()
        # لا يُقبل وقت في المستقبل البعيد (ساعة جهاز خاطئة).
        return min(stamp, now + 86400)
    return fallback


def _clean_terms(raw: Any) -> list[str]:
    if not isinstance(raw, list):
        return []
    out: list[str] = []
    for term in raw[:MAX_TERMS]:
        text = _clip(term if isinstance(term, str) else "", MAX_TERM_CHARS)
        if text and not _is_secret(text):
            out.append(text)
    return out


def _clean_omitted(raw: Any) -> dict[str, int]:
    if not isinstance(raw, dict):
        return {}
    out: dict[str, int] = {}
    for key, value in list(raw.items())[:MAX_OMITTED_KEYS]:
        if (isinstance(key, str) and isinstance(value, int)
                and not isinstance(value, bool) and 0 <= value <= 10_000):
            out[_clip(key, 40)] = value
    return out


def _clean_context(raw: Any) -> list[dict[str, str]]:
    if not isinstance(raw, list):
        return []
    turns: list[dict[str, str]] = []
    for item in raw:
        if not isinstance(item, dict):
            continue
        role = item.get("role")
        text = _clip(item.get("text"), MAX_CONTEXT_CHARS)
        if role not in _ROLES or not text or _is_secret(text):
            continue
        turns.append({"role": role, "text": text})
    return turns[-MAX_CONTEXT_TURNS:]


def _row_to_item(row: sqlite3.Row) -> dict:
    return {
        "id": row["id"],
        "status": STATUS_DEFERRED,
        "isKnowledge": False,
        "question": row["question"],
        "conversationId": row["conversation_id"],
        "reason": row["reason"],
        "reasonText": row["reason_text"],
        "terms": json.loads(row["terms"]),
        "omitted": json.loads(row["omitted"]),
        "retrievalSkip": row["retrieval_skip"],
        "recent": json.loads(row["context"]),
        "serverOutcome": row["client_outcome"],
        "createdAt": row["created"],
        "lastSeenAt": row["last_seen"],
        "seenCount": row["seen_count"],
    }


# ------------------------------------------------------------------ الواجهة
def sync(conn: sqlite3.Connection, owner_id: str, items: Any) -> dict:
    """يستقبل دفعة من الأسئلة المؤجلة لمالك واحد في معاملة واحدة.

    يعيد `{"results": {id: {"result": ..., "reason"?: ...}}, "accepted": n,
    "duplicates": n, "rejected": n}`. ValueError إن لم تكن الحمولة قائمة أو
    تجاوزت [MAX_BATCH]. فشل عنصر لا يُسقط بقية الدفعة.
    """
    if not isinstance(items, list):
        raise ValueError("items must be a list")
    if len(items) > MAX_BATCH:
        raise ValueError(f"at most {MAX_BATCH} items per request")

    now = time.time()
    results: dict[str, dict] = {}
    counts = {RESULT_ACCEPTED: 0, RESULT_DUPLICATE: 0, RESULT_REJECTED: 0}

    def done(item_id: str, result: str, reason: str | None = None) -> None:
        entry: dict[str, str] = {"result": result}
        if reason:
            entry["reason"] = reason
        results[item_id] = entry
        counts[result] += 1

    total = conn.execute(
        "SELECT COUNT(*) FROM deferred_questions WHERE owner_id = ?",
        (owner_id,)).fetchone()[0]

    conn.execute("BEGIN IMMEDIATE")
    try:
        for index, raw in enumerate(items):
            item_id = raw.get("id") if isinstance(raw, dict) else None
            if not isinstance(item_id, str) or not _ID_RE.match(item_id):
                # بلا معرّف صالح لا نتيجة تُنسب إليه؛ يُعدّ مرفوضاً بمفتاح موضعي.
                counts[RESULT_REJECTED] += 1
                results[f"#{index}"] = {"result": RESULT_REJECTED,
                                        "reason": "invalid_id"}
                continue

            question = _clip(raw.get("question"), MAX_QUESTION_CHARS)
            if not question:
                done(item_id, RESULT_REJECTED, "empty_question")
                continue
            if _is_secret(question):
                done(item_id, RESULT_REJECTED, "secret")
                continue

            last_seen = _epoch(raw.get("lastSeenAt"), now, now)
            created = _epoch(raw.get("createdAt"), last_seen, now)
            seen = raw.get("seenCount")
            seen = seen if (isinstance(seen, int) and not isinstance(seen, bool)
                            and seen >= 1) else 1
            seen = min(seen, 1_000_000)
            terms = json.dumps(_clean_terms(raw.get("terms")),
                               ensure_ascii=False)
            omitted = json.dumps(_clean_omitted(raw.get("omitted")),
                                 ensure_ascii=False)
            context = json.dumps(_clean_context(raw.get("recent")),
                                 ensure_ascii=False)
            conversation_id = _clip(raw.get("conversationId"), 128)
            reason = _clip(raw.get("reason"), 40) or "unknown"
            reason_text = _clip(raw.get("reasonText"), 400)
            skip = raw.get("retrievalSkip")
            skip = _clip(skip, 40) if isinstance(skip, str) and skip else None
            outcome = _clip(raw.get("serverOutcome"), 20)

            existing = conn.execute(
                "SELECT seen_count, last_seen FROM deferred_questions "
                "WHERE owner_id = ? AND id = ?", (owner_id, item_id)).fetchone()
            if existing is not None:
                # دمج بلا تكرار: العدّاد ووقت آخر ظهور لا يتراجعان، وسياق الأحدث
                # يكسب؛ نص السؤال الأول وتاريخ إنشائه لا يتغيران.
                newer = last_seen >= existing["last_seen"]
                conn.execute(
                    "UPDATE deferred_questions SET "
                    "seen_count = MAX(seen_count, ?),"
                    "last_seen = MAX(last_seen, ?),"
                    "updated = ?"
                    + (",conversation_id = ?,reason = ?,reason_text = ?,"
                       "terms = ?,omitted = ?,retrieval_skip = ?,context = ?,"
                       "client_outcome = ?" if newer else "")
                    + " WHERE owner_id = ? AND id = ?",
                    (seen, last_seen, now)
                    + ((conversation_id, reason, reason_text, terms, omitted,
                        skip, context, outcome) if newer else ())
                    + (owner_id, item_id))
                done(item_id, RESULT_DUPLICATE)
                continue

            if total >= MAX_PER_OWNER:
                done(item_id, RESULT_REJECTED, "limit")
                continue
            conn.execute(
                "INSERT INTO deferred_questions (owner_id, id, status, "
                "question, conversation_id, reason, reason_text, terms, "
                "omitted, retrieval_skip, context, client_outcome, created, "
                "last_seen, seen_count, received, updated) VALUES "
                "(?, ?, 'deferred', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (owner_id, item_id, question, conversation_id, reason,
                 reason_text, terms, omitted, skip, context, outcome, created,
                 last_seen, seen, now, now))
            total += 1
            done(item_id, RESULT_ACCEPTED)
        conn.execute("COMMIT")
    except Exception:
        conn.execute("ROLLBACK")
        raise

    return {
        "results": results,
        "accepted": counts[RESULT_ACCEPTED],
        "duplicates": counts[RESULT_DUPLICATE],
        "rejected": counts[RESULT_REJECTED],
    }


def list_items(conn: sqlite3.Connection, owner_id: str,
               limit: int = 50) -> list[dict]:
    """أحدث الأسئلة المؤجلة للمالك (قراءة فقط). لا إجابات ولا معرفة."""
    limit = max(1, min(int(limit), MAX_LIST_LIMIT))
    rows = conn.execute(
        "SELECT * FROM deferred_questions WHERE owner_id = ? "
        "ORDER BY last_seen DESC, id LIMIT ?", (owner_id, limit)).fetchall()
    return [_row_to_item(r) for r in rows]


def count(conn: sqlite3.Connection, owner_id: str) -> int:
    return conn.execute(
        "SELECT COUNT(*) FROM deferred_questions WHERE owner_id = ?",
        (owner_id,)).fetchone()[0]
