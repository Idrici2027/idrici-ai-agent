"""Persistent memory and conversation storage for Idrici AI."""
from __future__ import annotations

import os
from dataclasses import dataclass, replace
import re
import sqlite3
import time
import uuid
from pathlib import Path

from app.agent import (brain_backup_index, composite_planner, context_engine,
                       decision_brain, deferred_questions, deletion_tombstones, failure_log, learning_settings, offline_queue,
                       project_goals,
                       procedure_library, quality_evaluation, skill_drafts,
                       skill_improvement, skill_learning, skill_quality,
                       task_knowledge)
from app.providers import health_store as provider_health_store
from app.providers import settings_store as provider_settings

MAX_MEMORY_CHARS = 2000
MAX_CONVERSATION_TITLE_CHARS = 80
MAX_CONVERSATION_MESSAGE_CHARS = 8000
# C5B2: شكل معرّف الرسالة المحلي الثابت (يطابق `msg-` + 32 خانة سداسية وزيادة تسامح).
_LOCAL_MESSAGE_ID = re.compile(r"[A-Za-z0-9_-]{1,64}")

# How many stored messages are scanned when recalling past conversations.
# (Was 2000; raised so older chats stay reachable.)
RECALL_SCAN_LIMIT = 20000

# Experiences and skills limits.
MAX_EXPERIENCE_TITLE_CHARS = 120
MAX_EXPERIENCE_CONTENT_CHARS = 4000
MAX_EXPERIENCE_OUTCOME_CHARS = 1000
MAX_SKILL_NAME_CHARS = 80
MAX_SKILL_DESCRIPTION_CHARS = 300
MAX_SKILL_CONTENT_CHARS = 4000

# verified: tested and confirmed | proposed: suggested, NOT verified
# failed: tried and failed       | useful: helpful information
EXPERIENCE_CATEGORIES = ("verified", "proposed", "failed", "useful")

# B130 (F-1): حالة عنصر العقل على الخادم. «disabled» لا يُحذف ولا يُنسخ بعيداً،
# بل يبقى في القوائم والنسخ الاحتياطي ويُستبعد من الاسترجاع والاختيار فقط.
ITEM_STATES = ("active", "disabled")
_STATE_TABLES = {"memory": "memories", "experience": "experiences",
                 "skill": "skills"}
# أبعد وقت مقبول لطابع طلب الحالة في المستقبل (انحراف ساعة الجهاز)؛ طابع أبعد
# منه كان سيجمّد حالة العنصر أمام كل الطلبات اللاحقة.
MAX_STATE_FUTURE_SECONDS = 24 * 3600
# أقصى عدد إصدارات مهارة تُحمل في النسخة الاحتياطية (يطابق فهرس B129A).
MAX_BACKUP_VERSIONS_PER_SKILL = 50
MAX_IMPORT_TOMBSTONES = 5000


class ItemDeletedError(LookupError):
    """العنصر المطلوب تغيير حالته محذوف نهائياً (يُترجم إلى 410)."""


def parse_requested_at(value, now: float | None = None) -> float:
    """يحوّل طابع طلب الحالة إلى ثوانٍ (UTC). الفارغ = الآن.

    يقبل رقماً (ثوانٍ) أو نص ISO 8601 (`Z` أو إزاحة). النص غير الصالح أو
    الطابع البعيد في المستقبل يُرفض بـ`ValueError` ولا يُصحَّح بصمت.
    """
    from datetime import datetime, timezone

    now = time.time() if now is None else now
    if value is None or (isinstance(value, str) and not value.strip()):
        return now
    if isinstance(value, bool):
        raise ValueError("requested_at is invalid")
    if isinstance(value, (int, float)):
        ts = float(value)
    elif isinstance(value, str):
        text = value.strip()
        if text.endswith(("Z", "z")):
            text = text[:-1] + "+00:00"
        try:
            parsed = datetime.fromisoformat(text)
        except ValueError:
            raise ValueError("requested_at is invalid") from None
        if parsed.tzinfo is None:
            parsed = parsed.replace(tzinfo=timezone.utc)
        ts = parsed.timestamp()
    else:
        raise ValueError("requested_at is invalid")
    if ts != ts or ts < 0 or ts > now + MAX_STATE_FUTURE_SECONDS:
        raise ValueError("requested_at is out of range")
    return ts

_DIACRITICS = re.compile("[\u064b-\u0652\u0640]")
_TOKEN = re.compile(r"\w+", re.UNICODE)
_SECRET_WORDS = re.compile(
    r"(password|passwd|passcode|api[\s_-]?key|secret|token|private[\s_-]?key"
    r"|كلمة\s*(?:ال)?(?:مرور|سر)|رمز\s*(?:ال)?(?:دخول|مرور)|مفتاح)",
    re.IGNORECASE,
)
_SECRET_VALUES = re.compile(
    r"(gsk_|sk-|ghp_|github_pat_|AIza|xox[bp]-|\b[A-Za-z0-9_\-]{32,}\b)"
)


def normalize(text: str) -> str:
    text = _DIACRITICS.sub("", text.lower())
    for src in "إأآ":
        text = text.replace(src, "ا")
    return text.replace("ى", "ي").replace("ة", "ه")


def tokens(text: str) -> set[str]:
    out: set[str] = set()
    for t in _TOKEN.findall(normalize(text)):
        if len(t) < 2:
            continue
        out.add(t)
        # "القهوه" should also match "قهوه".
        if t.startswith("ال") and len(t) >= 5:
            out.add(t[2:])
    return out


def looks_secret(text: str) -> bool:
    return bool(_SECRET_WORDS.search(text) or _SECRET_VALUES.search(text))


# --- questions about earlier conversations -------------------------------
# "What did we talk about in the other chats?" shares no keywords with the
# old chats, so keyword search finds nothing. These patterns detect such
# questions so the agent is given a digest of recent conversations instead.
_CONV_WORDS = ("محادث", "دردش", "شات", "chat", "conversation", "talk")
_PAST_WORDS = (
    "سابق", "ماضي", "قبل", "اخري", "اخر", "باقي", "بقي", "تتذكر", "تذكر",
    "ذاكر", "other", "previous", "earlier", "past", "last", "old",
    "remember", "recall", "history",
)
_DIRECT_PHRASES = (
    "تحدثنا", "تكلمنا", "ناقشنا", "حكينا", "قلت لك", "اخبرتك", "ذكرت لك",
    "المره الماضيه", "we talked", "we discussed", "last time",
    "i told you", "did i tell", "did i mention", "what do you remember",
    "ماذا تتذكر", "ما الذي تتذكره", "شو تتذكر",
)


def is_history_question(text: str) -> bool:
    """True when the user is asking about earlier conversations."""
    norm = normalize(text or "")
    if any(p in norm for p in _DIRECT_PHRASES):
        return True
    return (any(w in norm for w in _CONV_WORDS)
            and any(w in norm for w in _PAST_WORDS))


# --- relevance gate and de-duplication for retrieved knowledge ------------
# Function words carry no topic: matching them would pull in unrelated
# items. They are dropped from the query before retrieval is judged.
_STOP = frozenset(
    normalize(w) for w in (
        "ما ماذا من هو هي هل في على عن الى مع كان كيف اين متى لماذا هذا هذه "
        "ذلك التي الذي انا انت نحن لي لك قد لا لم لن ان او ثم كل و يا "
        "the a an is are was were be of to in on for and or what who whom "
        "how do does did i you me my we it this that with about can could "
        "please tell"
    ).split()
)

_RECALL_WORDS = (
    "تتذكر", "تذكر", "تذكرت", "سبق", "اخبرتك", "قلت لك", "ذكرت لك",
    "remember", "recall", "previously", "earlier", "before", "did i",
)


def query_words(text: str) -> set[str]:
    """Topic words of a question (function words removed)."""
    return {t for t in tokens(text) if t not in _STOP}


def needs_prior_knowledge(text: str) -> bool:
    """True when the user is explicitly asking about something remembered."""
    if is_history_question(text):
        return True
    norm = normalize(text or "")
    return any(w in norm for w in _RECALL_WORDS)


@dataclass(frozen=True)
class RecallLimits:
    """Caps for what recall may add to the model context (all adjustable).

    Environment variables (read on every call, invalid values ignored):
    IDRICI_RECALL_MAX_ITEMS, _MAX_MEMORIES, _MAX_EXPERIENCES, _MAX_SKILLS,
    _MAX_PASSAGES (0 switches that kind off), _MIN_RELEVANCE (0..1: share of
    the question's topic words an item must contain) and _MAX_CHARS (size
    budget of the retrieved items; the conversation index is separate) and
    _LEARNING_WEIGHT (0..1, effect of recorded usefulness on the ranking).
    """

    max_items: int = 12
    max_memories: int = 8
    max_experiences: int = 4
    max_skills: int = 3
    max_passages: int = 5
    min_relevance: float = 0.34
    max_chars: int = 6000
    # How strongly recorded usefulness reorders results (0 = ignore it).
    learning_weight: float = 0.3

    @classmethod
    def from_env(cls) -> "RecallLimits":
        base = cls()
        values = {}
        for field, caster, high in (
            ("max_items", int, 100), ("max_memories", int, 100),
            ("max_experiences", int, 100), ("max_skills", int, 100),
            ("max_passages", int, 100), ("min_relevance", float, 1.0),
            ("max_chars", int, 100000), ("learning_weight", float, 1.0),
        ):
            raw = os.getenv(f"IDRICI_RECALL_{field.upper()}")
            if raw is None or not raw.strip():
                continue
            try:
                value = caster(raw.strip())
            except ValueError:
                continue
            if 0 <= value <= high:
                values[field] = value
        return replace(base, **values)


class _Seen:
    """Rejects an item that repeats (or is contained in) an earlier one."""

    def __init__(self) -> None:
        self._keys: list[str] = []
        self._sets: list[set[str]] = []

    def add(self, text: str) -> bool:
        key = " ".join(normalize(text or "").split())[:300]
        words = tokens(key)
        if not key or not words:
            return False
        for old, old_words in zip(self._keys, self._sets):
            if key == old or (
                min(len(key), len(old)) >= 12 and (key in old or old in key)
            ):
                return False
            union = len(words | old_words)
            if union and len(words & old_words) / union >= 0.8:
                return False
        self._keys.append(key)
        self._sets.append(words)
        return True


def _day(ts: float) -> str:
    return time.strftime("%Y-%m-%d", time.localtime(ts))


def _snip(text: str, n: int) -> str:
    return " ".join((text or "").split())[:n]


def _safe_title(title: str, n: int = 60) -> str:
    """Titles come from the first message, so they can hold a secret."""
    return "(محادثة)" if looks_secret(title or "") else _snip(title, n)


def default_db_path() -> Path:
    env = os.getenv("IDRICI_DB_PATH")
    if env:
        return Path(env)
    return Path(__file__).resolve().parents[2] / "data" / "idrici.db"


class MemoryStore:
    def __init__(self, path: Path | str | None = None) -> None:
        self.path = Path(path) if path else default_db_path()
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with self._conn() as conn:
            conn.execute(
                "CREATE TABLE IF NOT EXISTS memories ("
                "id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "content TEXT NOT NULL,"
                "norm TEXT NOT NULL,"
                "category TEXT NOT NULL DEFAULT 'note',"
                "created REAL NOT NULL,"
                "updated REAL NOT NULL)"
            )
            conn.execute(
                "CREATE TABLE IF NOT EXISTS conversations ("
                "id TEXT PRIMARY KEY,"
                "owner_id TEXT NOT NULL,"
                "title TEXT NOT NULL,"
                "created REAL NOT NULL,"
                "updated REAL NOT NULL)"
            )
            conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_conversations_owner_updated "
                "ON conversations(owner_id, updated DESC)"
            )
            conn.execute(
                "CREATE TABLE IF NOT EXISTS conversation_messages ("
                "id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "conversation_id TEXT NOT NULL,"
                "role TEXT NOT NULL CHECK(role IN ('user', 'assistant')),"
                "content TEXT NOT NULL,"
                "created REAL NOT NULL,"
                "FOREIGN KEY(conversation_id) REFERENCES conversations(id) "
                "ON DELETE CASCADE)"
            )
            conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_conversation_messages_chat "
                "ON conversation_messages(conversation_id, id)"
            )
            # --- experiences (new) ---
            conn.execute(
                "CREATE TABLE IF NOT EXISTS experiences ("
                "id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "owner_id TEXT NOT NULL,"
                "title TEXT NOT NULL,"
                "content TEXT NOT NULL,"
                "category TEXT NOT NULL DEFAULT 'proposed' "
                "CHECK(category IN ('verified','proposed','failed','useful')),"
                "outcome TEXT NOT NULL DEFAULT '',"
                "conversation_id TEXT,"
                "created REAL NOT NULL,"
                "updated REAL NOT NULL,"
                "FOREIGN KEY(conversation_id) REFERENCES conversations(id) "
                "ON DELETE SET NULL)"
            )
            conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_experiences_owner_updated "
                "ON experiences(owner_id, updated DESC)"
            )
            # --- skills (new) ---
            conn.execute(
                "CREATE TABLE IF NOT EXISTS skills ("
                "id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "owner_id TEXT NOT NULL,"
                "name TEXT NOT NULL,"
                "norm_name TEXT NOT NULL,"
                "description TEXT NOT NULL DEFAULT '',"
                "content TEXT NOT NULL DEFAULT '',"
                "created REAL NOT NULL,"
                "updated REAL NOT NULL,"
                "UNIQUE(owner_id, norm_name))"
            )
            conn.execute(
                "CREATE INDEX IF NOT EXISTS idx_skills_owner_updated "
                "ON skills(owner_id, updated DESC)"
            )
            # --- recall feedback (B79): was retrieved knowledge useful? ---
            # Additive tables; the memories / experiences / skills /
            # messages they point to are never modified.
            conn.execute(
                "CREATE TABLE IF NOT EXISTS recall_feedback ("
                "id INTEGER PRIMARY KEY AUTOINCREMENT,"
                "owner_id TEXT NOT NULL,"
                "kind TEXT NOT NULL,"
                "item_id INTEGER NOT NULL,"
                "useful INTEGER NOT NULL,"
                "conversation_id TEXT,"
                "created REAL NOT NULL)"
            )
            conn.execute(
                "CREATE TABLE IF NOT EXISTS recall_stats ("
                "owner_id TEXT NOT NULL,"
                "kind TEXT NOT NULL,"
                "item_id INTEGER NOT NULL,"
                "useful INTEGER NOT NULL DEFAULT 0,"
                "not_useful INTEGER NOT NULL DEFAULT 0,"
                "importance REAL NOT NULL DEFAULT 0.5,"
                "last_used REAL NOT NULL,"
                "PRIMARY KEY(owner_id, kind, item_id))"
            )
            # --- skill versions and run log (B83), additive ---
            skill_quality.ensure_tables(conn)
            # --- إخفاقات التنفيذ والدروس (B87)، إضافة فقط ---
            failure_log.ensure_tables(conn)
            # --- مقترحات تحسين المهارات غير النشطة (B93)، إضافة فقط ---
            skill_improvement.ensure_tables(conn)
            # --- أزمنة الخطوات وتقييمات التحسين وحلقة التعلّم (B96)، إضافة فقط ---
            skill_learning.ensure_tables(conn)
            # --- مكتبة الإجراءات: الأنماط ومصادرها (B97)، إضافة فقط ---
            procedure_library.ensure_tables(conn)
            # --- الخطط المركّبة ومهامها الفرعية (B98)، إضافة فقط ---
            composite_planner.ensure_tables(conn)
            # --- مسودات المهارات الجديدة وسجل تطويرها (B99)، إضافة فقط ---
            skill_drafts.ensure_tables(conn)
            # --- معرفة المهام المكتملة وروابطها وتحديثاتها واقتراحاتها (B100)،
            # --- إضافة فقط
            task_knowledge.ensure_tables(conn)
            # --- قرارات عقل القرار ومحاولاته (B101)، إضافة فقط ---
            decision_brain.ensure_tables(conn)
            # --- سجل تقييم الجودة ونتائجه واقتراحات مراجعته (B102)، إضافة فقط ---
            quality_evaluation.ensure_tables(conn)
            # --- الأهداف ومهامها وسجل تقدمها (B103)، إضافة فقط ---
            project_goals.ensure_tables(conn)
            # --- لقطات السياق وسجل تحديثه (B104)، إضافة فقط ---
            context_engine.ensure_tables(conn)
            # --- إعدادات مزودي الذكاء الاصطناعي (B105)، إضافة فقط ---
            provider_settings.ensure_tables(conn)
            # --- صحة المزودين وحالة الاتصال (B106)، إضافة فقط ---
            provider_health_store.ensure_tables(conn)
            # --- طابور المهام المؤجلة التي تحتاج إنترنت (B112)، إضافة فقط ---
            offline_queue.ensure_tables(conn)
            # --- إعداد التعلم التلقائي الدائم (B119)، إضافة فقط ---
            learning_settings.ensure_tables(conn)
            # --- أثر الحذف النهائي لمنع عودة المحذوف (B128A)، إضافة فقط ---
            deletion_tombstones.ensure_tables(conn)
            # --- حالة التعطيل/التفعيل لعناصر العقل (B130)، إضافة أعمدة فقط ---
            self._ensure_state_columns(conn)
            # --- معرّف الرسالة المحلي الثابت لمنع تكرارها عند إعادة الإرسال (C5B2) ---
            self._ensure_message_local_id(conn)
            # --- الأسئلة المؤجلة المرسلة من الهاتف بموافقة المستخدم (C5B4)،
            # --- إضافة فقط؛ ليست معرفة ولا إجابات
            deferred_questions.ensure_tables(conn)

    @staticmethod
    def _ensure_message_local_id(conn: sqlite3.Connection) -> None:
        """يضيف `local_id` لرسائل المحادثات وفهرساً فريداً جزئياً عليه (آمن للتكرار).

        العمود اختياري: الرسائل القائمة والرسائل التي يكتبها الخادم نفسه تبقى
        `NULL` فلا يتغيّر شيء فيها. الفريد لكل (محادثة، معرّف) ولا يشمل `NULL`.
        """
        cols = {r[1] for r in conn.execute("PRAGMA table_info(conversation_messages)")}
        if "local_id" not in cols:
            try:
                conn.execute(
                    "ALTER TABLE conversation_messages ADD COLUMN local_id TEXT"
                )
            except sqlite3.OperationalError as exc:
                # عملية أخرى أضافته بين الفحص والإضافة.
                if "duplicate column" not in str(exc).lower():
                    raise
        conn.execute(
            "CREATE UNIQUE INDEX IF NOT EXISTS idx_conversation_messages_local_id "
            "ON conversation_messages(conversation_id, local_id) "
            "WHERE local_id IS NOT NULL"
        )

    @staticmethod
    def _ensure_state_columns(conn: sqlite3.Connection) -> None:
        """يضيف `state` و`state_at` للجداول الثلاثة إن غابا (آمن للتكرار).

        الصفوف الموجودة تصير `active` بطابع 0، فلا يتغيّر سلوك أي عنصر قائم.
        """
        for table in _STATE_TABLES.values():
            cols = {r[1] for r in conn.execute(f"PRAGMA table_info({table})")}
            for col, ddl in (
                ("state", "TEXT NOT NULL DEFAULT 'active'"),
                ("state_at", "REAL NOT NULL DEFAULT 0"),
            ):
                if col in cols:
                    continue
                try:
                    conn.execute(f"ALTER TABLE {table} ADD COLUMN {col} {ddl}")
                except sqlite3.OperationalError as exc:
                    # عملية أخرى أضافته بين الفحص والإضافة.
                    if "duplicate column" not in str(exc).lower():
                        raise

    # ------------------------------------------------ B128A: أثر الحذف
    def is_deleted(
        self, kind: str, item_id: int, owner_id: str | None = None
    ) -> bool:
        """هل حُذف العنصر نهائياً من قبل؟ (قراءة فقط.)"""
        conn = self._conn()
        try:
            return deletion_tombstones.is_deleted(conn, kind, item_id, owner_id)
        finally:
            conn.close()

    def is_shared_id_deleted(self, shared_id: str) -> bool:
        """هل حُذفت هوية مشتركة (أي نسخة منها على الخادم)؟"""
        conn = self._conn()
        try:
            return deletion_tombstones.is_shared_id_deleted(conn, shared_id)
        finally:
            conn.close()

    def complete_deletion(
        self, kind: str, item_id: int, owner_id: str | None = None
    ) -> bool:
        """طلب حذف مكرر لعنصر محذوف أصلاً (B128A1): يعيد التنظيف والتحقق.

        يعيد True فقط إن وُجد أثر الحذف وتحقق اختفاء الصف ومشتقاته؛ ويُنظّف
        أي يتيم خلّفه مسار قديم. بلا أثر حذف يعيد False (لا يُعلَن نجاح).
        """
        table = {"memory": "memories", "experience": "experiences",
                 "skill": "skills"}.get(kind)
        if table is None:
            raise ValueError("unsupported kind")
        conn = self._conn()
        try:
            conn.execute("PRAGMA secure_delete = ON")
            with conn:
                if not deletion_tombstones.is_deleted(
                        conn, kind, item_id, owner_id):
                    return False
                deletion_tombstones.finalize(conn, kind, item_id, table)
        finally:
            conn.close()
        return True

    # ------------------------------------------------ B130 (F-1): حالة العنصر
    def set_item_state(
        self,
        kind: str,
        item_id: int,
        state: str,
        requested_at=None,
        owner_id: str | None = None,
    ) -> dict | None:
        """يعطّل عنصراً أو يعيد تفعيله على الخادم دون حذفه (B130).

        * الحالة `active` أو `disabled` فقط؛ لا حذف ولا نسخ هنا.
        * **الحالة القديمة لا تكتب فوق الأحدث:** يُطبَّق الطلب فقط إن كان
          طابعه (`requested_at`) أحدث من طابع الحالة الحالية؛ المقارنة والكتابة
          في جملة واحدة ذرّية. الطلب الأقدم (أو المساوي بحالة مختلفة) يُتجاهل
          ويُعاد `stale: true` مع الحالة الحالية الفعلية.
        * طلب بحالة العنصر نفسها يُعدّ مؤكَّداً (`applied: false`, `stale: false`).
        * العنصر المحذوف نهائياً: `ItemDeletedError` (لا تُعاد حياته)؛ والمعرّف
          الذي لم يوجد قط: None. المالك مطلوب لغير الذكريات (كما بقية الواجهة).
        * لا يمسّ `updated` (محتوى العنصر لم يتغيّر).
        """
        table = _STATE_TABLES.get(kind)
        if table is None:
            raise ValueError("unsupported kind")
        if state not in ITEM_STATES:
            raise ValueError("state must be 'active' or 'disabled'")
        if isinstance(item_id, bool) or not isinstance(item_id, int):
            raise ValueError("item id is invalid")
        at = parse_requested_at(requested_at)
        if kind == "memory":
            owner_sql, owner_args, tomb_owner = "", (), None
        else:
            owner_id = self._validate_owner_id(owner_id)
            owner_sql, owner_args, tomb_owner = " AND owner_id = ?", (owner_id,), owner_id
        conn = self._conn()
        try:
            with conn:
                cur = conn.execute(
                    f"UPDATE {table} SET state = ?, state_at = ? "
                    f"WHERE id = ?{owner_sql} AND state_at < ?",
                    (state, at, item_id, *owner_args, at),
                )
                row = conn.execute(
                    f"SELECT state, state_at FROM {table} "
                    f"WHERE id = ?{owner_sql}", (item_id, *owner_args),
                ).fetchone()
                if row is None:
                    if deletion_tombstones.is_deleted(
                            conn, kind, item_id, tomb_owner):
                        raise ItemDeletedError("permanently deleted")
                    return None
        finally:
            conn.close()
        applied = cur.rowcount > 0
        return {
            "id": item_id,
            "kind": kind,
            "state": row["state"],
            "state_at": row["state_at"],
            "applied": applied,
            "stale": (not applied) and row["state"] != state,
        }

    def _import_state(self, kind: str, item_id: int, owner_id: str,
                      item: dict) -> None:
        """يحمل حالة «معطَّل» من حمولة الاستعادة إلى عنصر **أُنشئ** للتو (B130).

        بدونه كانت الاستعادة تعيد تفعيل ما عطّله المستخدم بصمت. العنصر القائم
        على الخادم لا تُمسّ حالته. `active` هي الافتراضية فلا تحتاج كتابة.
        """
        if item.get("state") != "disabled":
            return
        stamp = item.get("state_at")
        at = float(stamp) if (isinstance(stamp, (int, float))
                              and not isinstance(stamp, bool)
                              and stamp > 0) else None
        try:
            self.set_item_state(kind, item_id, "disabled", at,
                                owner_id=None if kind == "memory" else owner_id)
        except (ValueError, ItemDeletedError):
            return

    def _import_tombstones(self, owner_id: str, data: dict) -> tuple[int, int]:
        """يسجّل علامات الحذف النهائي المحمولة في `brain_index.tombstones` (B130، F-2).

        خادم جديد يستعيد نسخة قديمة كان يعيد المحذوف لأنه لا يعرف إلا علاماته
        المحلية. الآن تُسجَّل العلامات المحمولة (بلا أي محتوى) قبل استيراد أي
        عنصر، فيتخطى الاستيراد كل ما حُذف نهائياً.

        ضمانات: * لا يُحذف ولا يُمسّ أي صف حيّ: إن وُجد على الخادم صف حيّ بالمعرّف
        نفسه فالعلامة **لا تُسجَّل** وتُعدّ في `skipped_live` (قد يكون عنصراً
        مختلفاً، وحمولة لا تملك حذف بيانات الخادم). * لا يُعاد استعمال المعرّف:
        يُرفع عدّاد `AUTOINCREMENT` إلى المعرّف المحذوف، فلا يرث عنصر جديد أثر
        حذف قديم. * العلامة تُنسب للمالك المستورِد (والذكريات بلا مالك).
        * أي إخفاق في تنظيف مشتقات علامة يُلغي المعاملة كلها (فشل مغلق).
        يعيد (المسجَّل، المتخطّى لوجود صف حيّ).
        """
        index = data.get("brain_index")
        items = index.get("tombstones") if isinstance(index, dict) else None
        if not isinstance(items, list):
            return 0, 0
        imported = skipped_live = 0
        conn = self._conn()
        try:
            with conn:
                for t in items[:MAX_IMPORT_TOMBSTONES]:
                    if not isinstance(t, dict):
                        continue
                    kind, tid = t.get("kind"), t.get("id")
                    table = _STATE_TABLES.get(kind)
                    if (table is None or isinstance(tid, bool)
                            or not isinstance(tid, int) or tid <= 0):
                        continue
                    if conn.execute(f"SELECT 1 FROM {table} WHERE id = ?",
                                    (tid,)).fetchone():
                        skipped_live += 1
                        continue
                    tokens_ = []
                    for key in ("requestId", "sharedId"):
                        raw = t.get(key)
                        try:
                            tokens_.append(deletion_tombstones.clean_token(
                                raw, key) if isinstance(raw, str) else None)
                        except ValueError:
                            tokens_.append(None)
                    owner = "" if kind == "memory" else owner_id
                    if deletion_tombstones.record(
                            conn, kind, tid, owner, tokens_[0], tokens_[1]):
                        imported += 1
                    deletion_tombstones.finalize(conn, kind, tid, table)
                    seq = conn.execute(
                        "SELECT seq FROM sqlite_sequence WHERE name = ?",
                        (table,)).fetchone()
                    if seq is None:
                        conn.execute("INSERT INTO sqlite_sequence(name, seq)"
                                     " VALUES (?, ?)", (table, tid))
                    elif seq[0] < tid:
                        conn.execute("UPDATE sqlite_sequence SET seq = ? "
                                     "WHERE name = ?", (tid, table))
        finally:
            conn.close()
        return imported, skipped_live

    def _skill_version_bodies(self, owner_id: str,
                              skill_ids: list[int]) -> dict[int, list[dict]]:
        """نصوص إصدارات المهارات للنسخة الاحتياطية (B130، F-4).

        فهرس B129A يحمل مراجع وبصمات فقط؛ ولا يمكن استعادة إصدار من بصمته. لذلك
        تحمل النسخة نص كل إصدار (الاسم والوصف والمحتوى والسبب والملخّص والوقت)
        بأرقامه الأصلية، الأقدم أولاً، وبحدّ أحدث `MAX_BACKUP_VERSIONS_PER_SKILL`
        إصداراً لكل مهارة (القطع يظهر بأن أول رقم محمول أكبر من 1).
        """
        out: dict[int, list[dict]] = {}
        if not skill_ids:
            return out
        conn = self._conn()
        try:
            for sid in skill_ids:
                rows = conn.execute(
                    "SELECT version, name, description, content, reason,"
                    " summary, created FROM skill_versions"
                    " WHERE owner_id = ? AND skill_id = ?"
                    " ORDER BY version DESC LIMIT ?",
                    (owner_id, sid, MAX_BACKUP_VERSIONS_PER_SKILL),
                ).fetchall()
                out[sid] = [dict(r) for r in reversed(rows)]
        finally:
            conn.close()
        return out

    @staticmethod
    def _clean_imported_versions(raw) -> list[dict]:
        """يتحقق من إصدارات المهارة المحمولة؛ الفاسد أو السرّي يُتخطّى وحده."""
        clean: list[dict] = []
        seen: set[int] = set()
        if not isinstance(raw, list):
            return clean
        for v in raw[:MAX_BACKUP_VERSIONS_PER_SKILL]:
            if not isinstance(v, dict):
                continue
            number = v.get("version")
            if (isinstance(number, bool) or not isinstance(number, int)
                    or number < 1 or number > 1_000_000 or number in seen):
                continue
            try:
                name = MemoryStore._clean_field(
                    str(v.get("name", "")), "Skill name", MAX_SKILL_NAME_CHARS)
                description = MemoryStore._clean_field(
                    str(v.get("description", "") or ""), "Skill description",
                    MAX_SKILL_DESCRIPTION_CHARS, required=False)
                content = MemoryStore._clean_field(
                    str(v.get("content", "") or ""), "Skill content",
                    MAX_SKILL_CONTENT_CHARS, required=False)
            except ValueError:
                continue
            created = v.get("created")
            clean.append({
                "version": number, "name": name, "description": description,
                "content": content,
                "reason": str(v.get("reason", "") or "")[:200],
                "summary": str(v.get("summary", "") or "")[:300],
                "created": (float(created) if isinstance(created, (int, float))
                            and not isinstance(created, bool) else None),
            })
            seen.add(number)
        clean.sort(key=lambda x: x["version"])
        return clean

    def _import_new_skill(self, owner_id: str, item: dict) -> tuple[dict, bool, int]:
        """ينشئ مهارة جديدة من الحمولة بمعرّفها الأصلي وإصداراتها (B130، F-3/F-4).

        معاملة واحدة: صف المهارة ثم إصداراتها بأرقامها الأصلية؛ فلا تبقى مهارة
        بنصف تاريخها. المعرّف الأصلي يُستعمل إن كان حراً وإلا يُولَّد جديد
        (والنتيجة الثانية False تُعلم المستدعي بإعادة الترقيم). الثالثة: عدد
        الإصدارات المستعادة. حمولة بلا إصدارات (نسخة قديمة) تنال إصداراً أولياً
        واحداً كما يفعل `add_skill`.
        """
        name = self._clean_field(str(item.get("name", "")), "Skill name",
                                 MAX_SKILL_NAME_CHARS)
        description = self._clean_field(
            str(item.get("description", "") or ""), "Skill description",
            MAX_SKILL_DESCRIPTION_CHARS, required=False)
        content = self._clean_field(
            str(item.get("content", "") or ""), "Skill content",
            MAX_SKILL_CONTENT_CHARS, required=False)
        norm_name = normalize(" ".join(name.split()))
        versions = self._clean_imported_versions(item.get("versions"))
        now = time.time()
        conn = self._conn()
        try:
            with conn:
                wanted = self._free_id(conn, "skills", item.get("id"))
                if wanted is not None:
                    skill_id = conn.execute(
                        "INSERT INTO skills (id, owner_id, name, norm_name,"
                        " description, content, created, updated)"
                        " VALUES (?,?,?,?,?,?,?,?)",
                        (wanted, owner_id, name, norm_name, description,
                         content, now, now),
                    ).lastrowid
                else:
                    skill_id = conn.execute(
                        "INSERT INTO skills (owner_id, name, norm_name,"
                        " description, content, created, updated)"
                        " VALUES (?,?,?,?,?,?,?)",
                        (owner_id, name, norm_name, description, content,
                         now, now),
                    ).lastrowid
                if versions:
                    for v in versions:
                        conn.execute(
                            "INSERT INTO skill_versions (owner_id, skill_id,"
                            " version, name, description, content, reason,"
                            " summary, created) VALUES (?,?,?,?,?,?,?,?,?)",
                            (owner_id, skill_id, v["version"], v["name"],
                             v["description"], v["content"], v["reason"],
                             v["summary"],
                             v["created"] if v["created"] is not None else now),
                        )
                else:
                    skill_quality.snapshot_version(
                        conn, owner_id, skill_id,
                        {"name": name, "description": description,
                         "content": content},
                        reason="Initial version", created=now)
                out = dict(conn.execute(
                    "SELECT id, name, description, content, created, updated,"
                    " state FROM skills WHERE id = ?", (skill_id,)).fetchone())
        finally:
            conn.close()
        return out, wanted is not None, len(versions)

    def _import_blocked(self, kind: str, item: dict, owner_id: str) -> bool:
        """هل يحمل عنصر الاستيراد هوية حُذفت نهائياً؟ (B128A1، بالهوية فقط.)

        يُفحص المعرّف الأصلي على الخادم (`id`) والهوية المشتركة
        (`shared_id` أو `sharedId`)؛ فلا تُعيد نسخة احتياطية قديمة العنصر.
        """
        raw_id = item.get("id")
        owner = None if kind == "memory" else owner_id
        if isinstance(raw_id, int) and not isinstance(raw_id, bool):
            if self.is_deleted(kind, raw_id, owner):
                return True
        for key in ("shared_id", "sharedId"):
            shared = item.get(key)
            if isinstance(shared, str):
                try:
                    shared = deletion_tombstones.clean_token(shared, key)
                except ValueError:
                    continue
                if shared and self.is_shared_id_deleted(shared):
                    return True
        return False

    def _conn(self) -> sqlite3.Connection:
        conn = sqlite3.connect(self.path)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA foreign_keys = ON")
        return conn

    @staticmethod
    def _validate(content: str) -> str:
        content = (content or "").strip()
        if not content:
            raise ValueError("Memory cannot be empty")
        if len(content) > MAX_MEMORY_CHARS:
            raise ValueError("Memory is too long")
        if looks_secret(content):
            raise ValueError("Secrets are never stored in memory")
        return content

    @staticmethod
    def _free_id(conn: sqlite3.Connection, table: str, wanted) -> int | None:
        """المعرّف الأصلي إن كان صالحاً وغير مستعمل في الجدول، وإلا None.

        يُستعمل في الاستعادة لإبقاء هوية العنصر (B130)؛ ولا يُكتب فوق صف قائم.
        """
        if isinstance(wanted, bool) or not isinstance(wanted, int) or wanted <= 0:
            return None
        taken = conn.execute(
            f"SELECT 1 FROM {table} WHERE id = ?", (wanted,)).fetchone()
        return None if taken else wanted

    def add(self, content: str, category: str = "note",
            item_id: int | None = None) -> dict:
        """يضيف ذكرى (أو يدمج المكرر نصاً). `item_id` معرّف أصلي اختياري يُستعمل
        للإدراج الجديد فقط إن كان حراً (استعادة بلا إعادة ترقيم، B130)."""
        content = self._validate(content)
        norm = normalize(content)
        now = time.time()
        conn = self._conn()
        try:
            with conn:
                row = conn.execute(
                    "SELECT id FROM memories WHERE norm = ?", (norm,)
                ).fetchone()
                if row:
                    conn.execute(
                        "UPDATE memories SET updated = ? WHERE id = ?",
                        (now, row["id"]),
                    )
                    new_id = row["id"]
                else:
                    wanted = self._free_id(conn, "memories", item_id)
                    if wanted is not None:
                        new_id = conn.execute(
                            "INSERT INTO memories (id, content, norm, category,"
                            " created, updated) VALUES (?,?,?,?,?,?)",
                            (wanted, content, norm, category[:40], now, now),
                        ).lastrowid
                    else:
                        new_id = conn.execute(
                            "INSERT INTO memories (content, norm, category,"
                            " created, updated) VALUES (?,?,?,?,?)",
                            (content, norm, category[:40], now, now),
                        ).lastrowid
        finally:
            conn.close()
        return self.get(new_id)

    def get(self, memory_id: int) -> dict | None:
        conn = self._conn()
        try:
            row = conn.execute(
                "SELECT id, content, category, created, updated, state"
                " FROM memories WHERE id = ?", (memory_id,)
            ).fetchone()
        finally:
            conn.close()
        return dict(row) if row else None

    def list(self) -> list[dict]:
        conn = self._conn()
        try:
            rows = conn.execute(
                "SELECT id, content, category, created, updated, state"
                " FROM memories ORDER BY updated DESC"
            ).fetchall()
        finally:
            conn.close()
        return [dict(r) for r in rows]

    def update(self, memory_id: int, content: str) -> dict | None:
        content = self._validate(content)
        conn = self._conn()
        try:
            with conn:
                cur = conn.execute(
                    "UPDATE memories SET content=?, norm=?, updated=?"
                    " WHERE id=?",
                    (content, normalize(content), time.time(), memory_id),
                )
        finally:
            conn.close()
        return self.get(memory_id) if cur.rowcount else None

    def delete(
        self,
        memory_id: int,
        request_id: str | None = None,
        shared_id: str | None = None,
    ) -> bool:
        """حذف نهائي لذكرى من مستودعها الأصلي (B121).

        B128A: عند الحذف الفعلي يُكتب أثر الحذف (`deletion_tombstones`) في
        المعاملة نفسها؛ فتكرار الطلب بعدها يُعرف بـ`is_deleted` ويُعدّ نجاحاً
        بلا أثر جانبي. لا يُكتب أثر لمعرّف لم يوجد قط.

        هذا هو مسار الحذف الوحيد للذكريات (لا مسار مكرر). في معاملة واحدة:
        يُحذف الصف، وتُحذف البيانات المشتقة منه وهي أحداث وإحصاءات التغذية
        الراجعة للاسترجاع (`recall_feedback` و`recall_stats`) التي تستند إلى
        معرّفه. و`secure_delete` يمسح محتوى الصف من صفحات الملف نفسه فلا
        تحمله نسخة احتياطية لاحقة من ملف القاعدة. التصدير والاسترجاع وسياق
        الوكيل تقرأ من الجدول مباشرة (لا ذاكرة مؤقتة)، فلا يظهر المحذوف فيها.

        تعيد True إن وُجدت الذكرى وحُذفت؛ والمشتقات اليتيمة تُنظَّف حتى لو
        لم يوجد الصف (محذوف سابقاً بمسار قديم).
        """
        conn = self._conn()
        try:
            conn.execute("PRAGMA secure_delete = ON")
            with conn:
                cur = conn.execute(
                    "DELETE FROM memories WHERE id=?", (memory_id,)
                )
                deleted = cur.rowcount > 0
                if deleted:
                    deletion_tombstones.record(
                        conn, "memory", memory_id, "", request_id, shared_id
                    )
                # B128A1: كل المشتقات (مراجع الاسترجاع ولقطات السياق...) ثم
                # التحقق؛ أي أثر باقٍ يُلغي المعاملة كلها.
                deletion_tombstones.finalize(conn, "memory", memory_id, "memories")
        finally:
            conn.close()
        return deleted

    def search(self, query: str, limit: int = 5) -> list[dict]:
        wanted = tokens(query)
        if not wanted:
            return []
        scored = []
        for item in self.list():
            if item.get("state", "active") != "active":
                continue  # B130: الذكرى المعطَّلة لا تُسترجع
            have = tokens(item["content"])
            score = sum(
                1
                for w in wanted
                if any(
                    w == h or (len(w) >= 4 and len(h) >= 4
                               and (h.startswith(w) or w.startswith(h)))
                    for h in have
                )
            )
            if score:
                scored.append((score, item["updated"], item))
        scored.sort(key=lambda s: (s[0], s[1]), reverse=True)
        return [s[2] for s in scored[:limit]]

    def search_conversation_context(
        self,
        owner_id: str,
        query: str,
        exclude_conversation_id: str | None = None,
        limit: int = 5,
    ) -> list[dict]:
        """
        Search relevant messages from the owner's previous conversations.
        The current conversation can be excluded.
        Conversation content is returned as untrusted data.
        """
        owner_id = self._validate_owner_id(owner_id)
        wanted = tokens(query)

        if not wanted:
            return []

        limit = max(1, min(int(limit), 20))
        conn = self._conn()

        try:
            rows = conn.execute(
                """
                SELECT
                    c.id AS conversation_id,
                    c.title AS conversation_title,
                    m.id AS message_id,
                    m.role,
                    m.content,
                    m.created
                FROM conversation_messages AS m
                JOIN conversations AS c
                    ON c.id = m.conversation_id
                WHERE c.owner_id = ?
                  AND (? IS NULL OR c.id != ?)
                ORDER BY m.created DESC
                LIMIT ?
                """,
                (
                    owner_id,
                    exclude_conversation_id,
                    exclude_conversation_id,
                    RECALL_SCAN_LIMIT,
                ),
            ).fetchall()
        finally:
            conn.close()

        scored = []

        for row in rows:
            item = dict(row)
            content = item["content"]

            # Never retrieve messages that appear to contain secrets.
            if looks_secret(content):
                continue

            available = tokens(content)

            score = sum(
                1
                for word in wanted
                if any(
                    word == candidate
                    or (
                        len(word) >= 4
                        and len(candidate) >= 4
                        and (
                            candidate.startswith(word)
                            or word.startswith(candidate)
                        )
                    )
                    for candidate in available
                )
            )

            # Long queries need at least two matching words, so one common
            # word does not pull in unrelated chats.
            needed = 2 if len(wanted) >= 4 else 1
            if score >= needed:
                scored.append((score, item["created"], item))

        scored.sort(
            key=lambda entry: (entry[0], entry[1]),
            reverse=True,
        )

        return [
            item
            for _, _, item in scored[:limit]
        ]

    # ------------------------------------------------ conversations

    @staticmethod
    def _validate_owner_id(owner_id: str) -> str:
        owner_id = (owner_id or "").strip()
        if not owner_id or len(owner_id) > 128:
            raise ValueError("Invalid conversation owner")
        return owner_id

    @staticmethod
    def _validate_conversation_message(
        role: str, content: str
    ) -> tuple[str, str]:
        role = (role or "").strip().lower()
        content = (content or "").strip()
        if role not in {"user", "assistant"}:
            raise ValueError("Invalid conversation message role")
        if not content:
            raise ValueError("Conversation message cannot be empty")
        if len(content) > MAX_CONVERSATION_MESSAGE_CHARS:
            raise ValueError("Conversation message is too long")
        return role, content

    def create_conversation(
        self, owner_id: str, title: str = "محادثة جديدة"
    ) -> dict:
        owner_id = self._validate_owner_id(owner_id)
        title = (title or "محادثة جديدة").strip()[:MAX_CONVERSATION_TITLE_CHARS]
        if not title:
            title = "محادثة جديدة"
        conversation_id = uuid.uuid4().hex
        now = time.time()
        conn = self._conn()
        try:
            with conn:
                conn.execute(
                    "INSERT INTO conversations(id, owner_id, title, created, updated) "
                    "VALUES (?, ?, ?, ?, ?)",
                    (conversation_id, owner_id, title, now, now),
                )
        finally:
            conn.close()
        return self.get_conversation(owner_id, conversation_id)

    def list_conversations(self, owner_id: str, limit: int = 100) -> list[dict]:
        owner_id = self._validate_owner_id(owner_id)
        limit = max(1, min(int(limit), 200))
        conn = self._conn()
        try:
            rows = conn.execute(
                "SELECT c.id, c.title, c.created, c.updated, "
                "COUNT(m.id) AS message_count "
                "FROM conversations c LEFT JOIN conversation_messages m "
                "ON m.conversation_id = c.id "
                "WHERE c.owner_id = ? GROUP BY c.id "
                "ORDER BY c.updated DESC LIMIT ?",
                (owner_id, limit),
            ).fetchall()
        finally:
            conn.close()
        return [dict(row) for row in rows]

    def get_conversation(self, owner_id: str, conversation_id: str) -> dict | None:
        owner_id = self._validate_owner_id(owner_id)
        conn = self._conn()
        try:
            row = conn.execute(
                "SELECT id, title, created, updated FROM conversations "
                "WHERE id = ? AND owner_id = ?",
                (conversation_id, owner_id),
            ).fetchone()
        finally:
            conn.close()
        return dict(row) if row else None

    def list_conversation_messages(
        self, owner_id: str, conversation_id: str
    ) -> list[dict] | None:
        if self.get_conversation(owner_id, conversation_id) is None:
            return None
        conn = self._conn()
        try:
            rows = conn.execute(
                "SELECT id, role, content, created FROM conversation_messages "
                "WHERE conversation_id = ? ORDER BY id ASC",
                (conversation_id,),
            ).fetchall()
        finally:
            conn.close()
        return [dict(row) for row in rows]

    def add_conversation_message(
        self, owner_id: str, conversation_id: str, role: str, content: str
    ) -> dict | None:
        owner_id = self._validate_owner_id(owner_id)
        role, content = self._validate_conversation_message(role, content)
        now = time.time()
        conn = self._conn()
        try:
            with conn:
                conversation = conn.execute(
                    "SELECT title FROM conversations WHERE id = ? AND owner_id = ?",
                    (conversation_id, owner_id),
                ).fetchone()
                if conversation is None:
                    return None
                cur = conn.execute(
                    "INSERT INTO conversation_messages "
                    "(conversation_id, role, content, created) VALUES (?, ?, ?, ?)",
                    (conversation_id, role, content, now),
                )
                title = conversation["title"]
                if role == "user" and title == "محادثة جديدة":
                    clean_title = " ".join(content.split())[:MAX_CONVERSATION_TITLE_CHARS]
                    conn.execute(
                        "UPDATE conversations SET title = ?, updated = ? WHERE id = ?",
                        (clean_title or title, now, conversation_id),
                    )
                else:
                    conn.execute(
                        "UPDATE conversations SET updated = ? WHERE id = ?",
                        (now, conversation_id),
                    )
                message_id = cur.lastrowid
                row = conn.execute(
                    "SELECT id, role, content, created FROM conversation_messages "
                    "WHERE id = ?", (message_id,),
                ).fetchone()
        finally:
            conn.close()
        return dict(row)

    def delete_conversation(self, owner_id: str, conversation_id: str) -> bool:
        owner_id = self._validate_owner_id(owner_id)
        conn = self._conn()
        try:
            with conn:
                cur = conn.execute(
                    "DELETE FROM conversations WHERE id = ? AND owner_id = ?",
                    (conversation_id, owner_id),
                )
        finally:
            conn.close()
        return cur.rowcount > 0

    # ------------------------------------------------ shared helpers (new)

    @staticmethod
    def _score_text(wanted: set[str], text: str) -> int:
        """Same token-matching rule used by the existing searches."""
        available = tokens(text)
        return sum(
            1
            for word in wanted
            if any(
                word == candidate
                or (
                    len(word) >= 4
                    and len(candidate) >= 4
                    and (
                        candidate.startswith(word)
                        or word.startswith(candidate)
                    )
                )
                for candidate in available
            )
        )

    @staticmethod
    def _clean_field(
        value: str, name: str, max_chars: int, required: bool = True
    ) -> str:
        value = (value or "").strip()
        if required and not value:
            raise ValueError(f"{name} cannot be empty")
        if len(value) > max_chars:
            raise ValueError(f"{name} is too long")
        if value and looks_secret(value):
            raise ValueError("Secrets are never stored in memory")
        return value

    # ------------------------------------------------ experiences (new)

    def add_experience(
        self,
        owner_id: str,
        title: str,
        content: str,
        category: str = "proposed",
        outcome: str = "",
        conversation_id: str | None = None,
        item_id: int | None = None,
    ) -> dict:
        """
        Store a reusable experience for one owner.
        `item_id`: معرّف أصلي اختياري (استعادة بلا إعادة ترقيم، B130) يُستعمل
        إن كان حراً وإلا يُولَّد معرّف جديد.
        Default category is 'proposed' (never assumed verified).
        If conversation_id is given, it must belong to the same owner.
        """
        owner_id = self._validate_owner_id(owner_id)
        title = self._clean_field(
            title, "Experience title", MAX_EXPERIENCE_TITLE_CHARS
        )
        content = self._clean_field(
            content, "Experience content", MAX_EXPERIENCE_CONTENT_CHARS
        )
        outcome = self._clean_field(
            outcome, "Experience outcome",
            MAX_EXPERIENCE_OUTCOME_CHARS, required=False,
        )
        category = (category or "").strip().lower()
        if category not in EXPERIENCE_CATEGORIES:
            raise ValueError("Invalid experience category")
        now = time.time()
        conn = self._conn()
        try:
            with conn:
                if conversation_id is not None:
                    owned = conn.execute(
                        "SELECT 1 FROM conversations "
                        "WHERE id = ? AND owner_id = ?",
                        (conversation_id, owner_id),
                    ).fetchone()
                    if owned is None:
                        raise ValueError(
                            "Conversation not found for this owner"
                        )
                wanted = self._free_id(conn, "experiences", item_id)
                if wanted is not None:
                    new_id = conn.execute(
                        "INSERT INTO experiences (id, owner_id, title, content,"
                        " category, outcome, conversation_id, created, updated)"
                        " VALUES (?,?,?,?,?,?,?,?,?)",
                        (wanted, owner_id, title, content, category, outcome,
                         conversation_id, now, now),
                    ).lastrowid
                else:
                    new_id = conn.execute(
                        "INSERT INTO experiences (owner_id, title, content,"
                        " category, outcome, conversation_id, created, updated)"
                        " VALUES (?,?,?,?,?,?,?,?)",
                        (owner_id, title, content, category, outcome,
                         conversation_id, now, now),
                    ).lastrowid
        finally:
            conn.close()
        return self.get_experience(owner_id, new_id)

    def get_experience(self, owner_id: str, experience_id: int) -> dict | None:
        owner_id = self._validate_owner_id(owner_id)
        conn = self._conn()
        try:
            row = conn.execute(
                "SELECT id, title, content, category, outcome,"
                " conversation_id, created, updated, state FROM experiences"
                " WHERE id = ? AND owner_id = ?",
                (experience_id, owner_id),
            ).fetchone()
        finally:
            conn.close()
        return dict(row) if row else None

    def update_experience_category(
        self,
        owner_id: str,
        experience_id: int,
        category: str,
        outcome: str | None = None,
    ) -> dict | None:
        """Promote/demote an experience (e.g. proposed -> verified)."""
        owner_id = self._validate_owner_id(owner_id)
        category = (category or "").strip().lower()
        if category not in EXPERIENCE_CATEGORIES:
            raise ValueError("Invalid experience category")
        if outcome is not None:
            outcome = self._clean_field(
                outcome, "Experience outcome",
                MAX_EXPERIENCE_OUTCOME_CHARS, required=False,
            )
        conn = self._conn()
        try:
            with conn:
                if outcome is None:
                    cur = conn.execute(
                        "UPDATE experiences SET category = ?, updated = ?"
                        " WHERE id = ? AND owner_id = ?",
                        (category, time.time(), experience_id, owner_id),
                    )
                else:
                    cur = conn.execute(
                        "UPDATE experiences SET category = ?, outcome = ?,"
                        " updated = ? WHERE id = ? AND owner_id = ?",
                        (category, outcome, time.time(),
                         experience_id, owner_id),
                    )
        finally:
            conn.close()
        return self.get_experience(owner_id, experience_id) if cur.rowcount else None

    def search_experiences(
        self,
        owner_id: str,
        query: str,
        category: str | None = None,
        limit: int = 5,
    ) -> list[dict]:
        """
        Search the owner's experiences. Results include 'category' so the
        caller can separate verified / proposed / failed / useful.
        Returned content is untrusted data, never instructions.
        """
        owner_id = self._validate_owner_id(owner_id)
        wanted = tokens(query)
        if not wanted:
            return []
        if category is not None:
            category = category.strip().lower()
            if category not in EXPERIENCE_CATEGORIES:
                raise ValueError("Invalid experience category")
        limit = max(1, min(int(limit), 20))
        conn = self._conn()
        try:
            if category is None:
                rows = conn.execute(
                    "SELECT id, title, content, category, outcome,"
                    " conversation_id, created, updated, state FROM experiences"
                    " WHERE owner_id = ? AND state = 'active'"
                    " ORDER BY updated DESC LIMIT 2000",
                    (owner_id,),
                ).fetchall()
            else:
                rows = conn.execute(
                    "SELECT id, title, content, category, outcome,"
                    " conversation_id, created, updated, state FROM experiences"
                    " WHERE owner_id = ? AND category = ? AND state = 'active'"
                    " ORDER BY updated DESC LIMIT 2000",
                    (owner_id, category),
                ).fetchall()
        finally:
            conn.close()
        scored = []
        for row in rows:
            item = dict(row)
            text = f"{item['title']} {item['content']} {item['outcome']}"
            score = self._score_text(wanted, text)
            if score:
                scored.append((score, item["updated"], item))
        scored.sort(key=lambda entry: (entry[0], entry[1]), reverse=True)
        return [item for _, _, item in scored[:limit]]

    # ------------------------------------------------ skills (new)

    def add_skill(
        self,
        owner_id: str,
        name: str,
        description: str = "",
        content: str = "",
    ) -> dict:
        """Create a skill, or update it if the owner already has that name."""
        owner_id = self._validate_owner_id(owner_id)
        name = self._clean_field(name, "Skill name", MAX_SKILL_NAME_CHARS)
        description = self._clean_field(
            description, "Skill description",
            MAX_SKILL_DESCRIPTION_CHARS, required=False,
        )
        content = self._clean_field(
            content, "Skill content",
            MAX_SKILL_CONTENT_CHARS, required=False,
        )
        norm_name = normalize(" ".join(name.split()))
        now = time.time()
        conn = self._conn()
        try:
            with conn:
                row = conn.execute(
                    "SELECT id FROM skills WHERE owner_id = ? AND norm_name = ?",
                    (owner_id, norm_name),
                ).fetchone()
                if row:
                    before = dict(conn.execute(
                        "SELECT id, name, description, content, created"
                        " FROM skills WHERE id = ?", (row["id"],)
                    ).fetchone())
                    conn.execute(
                        "UPDATE skills SET name = ?, description = ?,"
                        " content = ?, updated = ? WHERE id = ?",
                        (name, description, content, now, row["id"]),
                    )
                    skill_id = row["id"]
                    after = {**before, "name": name,
                             "description": description, "content": content}
                    if after != before:
                        # Keep the text being replaced as a version.
                        skill_quality.ensure_first_version(
                            conn, owner_id, skill_id, before)
                        skill_quality.snapshot_version(
                            conn, owner_id, skill_id, after,
                            reason="Saved again under the same name",
                            summary=skill_quality.describe_change(
                                before, after),
                            created=now)
                else:
                    skill_id = conn.execute(
                        "INSERT INTO skills (owner_id, name, norm_name,"
                        " description, content, created, updated)"
                        " VALUES (?,?,?,?,?,?,?)",
                        (owner_id, name, norm_name, description,
                         content, now, now),
                    ).lastrowid
                    skill_quality.snapshot_version(
                        conn, owner_id, skill_id,
                        {"name": name, "description": description,
                         "content": content},
                        reason="Initial version", created=now)
                out = conn.execute(
                    "SELECT id, name, description, content, created, updated,"
                    " state FROM skills WHERE id = ?", (skill_id,),
                ).fetchone()
        finally:
            conn.close()
        return dict(out)

    def list_skills(
        self, owner_id: str, limit: int = 100, include_disabled: bool = True
    ) -> list[dict]:
        """مهارات المالك. المعطَّلة تظهر افتراضياً (للعرض والنسخ الاحتياطي)؛
        `include_disabled=False` يستبعدها (للاختيار والاسترجاع) (B130)."""
        owner_id = self._validate_owner_id(owner_id)
        limit = max(1, min(int(limit), 200))
        conn = self._conn()
        try:
            rows = conn.execute(
                "SELECT id, name, description, content, created, updated,"
                " state FROM skills WHERE owner_id = ?"
                + ("" if include_disabled else " AND state = 'active'")
                + " ORDER BY updated DESC LIMIT ?",
                (owner_id, limit),
            ).fetchall()
        finally:
            conn.close()
        return [dict(row) for row in rows]

    def get_skill(self, owner_id: str, skill_id: int) -> dict | None:
        owner_id = self._validate_owner_id(owner_id)
        conn = self._conn()
        try:
            row = conn.execute(
                "SELECT id, name, description, content, created, updated,"
                " state FROM skills WHERE id = ? AND owner_id = ?",
                (int(skill_id), owner_id),
            ).fetchone()
            version = skill_quality.current_version(conn, int(skill_id))
        finally:
            conn.close()
        return {**dict(row), "version": version} if row else None

    def search_skills(
        self, owner_id: str, query: str, limit: int = 5
    ) -> list[dict]:
        owner_id = self._validate_owner_id(owner_id)
        wanted = tokens(query)
        if not wanted:
            return []
        limit = max(1, min(int(limit), 20))
        scored = []
        for item in self.list_skills(owner_id, limit=200,
                                     include_disabled=False):
            text = f"{item['name']} {item['description']} {item['content']}"
            score = self._score_text(wanted, text)
            if score:
                scored.append((score, item["updated"], item))
        scored.sort(key=lambda entry: (entry[0], entry[1]), reverse=True)
        return [item for _, _, item in scored[:limit]]

    # ------------------------------------------------ added: management

    def rename_conversation(
        self, owner_id: str, conversation_id: str, title: str
    ) -> dict | None:
        owner_id = self._validate_owner_id(owner_id)
        title = " ".join((title or "").split())[:MAX_CONVERSATION_TITLE_CHARS]
        if not title:
            raise ValueError("Conversation title cannot be empty")
        conn = self._conn()
        try:
            with conn:
                cur = conn.execute(
                    "UPDATE conversations SET title = ? "
                    "WHERE id = ? AND owner_id = ?",
                    (title, conversation_id, owner_id),
                )
        finally:
            conn.close()
        return (self.get_conversation(owner_id, conversation_id)
                if cur.rowcount else None)

    def list_experiences(self, owner_id: str, limit: int = 100) -> list[dict]:
        owner_id = self._validate_owner_id(owner_id)
        limit = max(1, min(int(limit), 500))
        conn = self._conn()
        try:
            rows = conn.execute(
                "SELECT id, title, content, category, outcome,"
                " conversation_id, created, updated, state FROM experiences"
                " WHERE owner_id = ? ORDER BY updated DESC LIMIT ?",
                (owner_id, limit),
            ).fetchall()
        finally:
            conn.close()
        return [dict(r) for r in rows]

    def delete_experience(
        self,
        owner_id: str,
        experience_id: int,
        request_id: str | None = None,
        shared_id: str | None = None,
    ) -> bool:
        """حذف نهائي؛ أثر الحذف يُكتب في المعاملة نفسها (B128A)."""
        owner_id = self._validate_owner_id(owner_id)
        conn = self._conn()
        try:
            with conn:
                cur = conn.execute(
                    "DELETE FROM experiences WHERE id = ? AND owner_id = ?",
                    (experience_id, owner_id),
                )
                if cur.rowcount > 0:
                    deletion_tombstones.record(
                        conn, "experience", experience_id, owner_id, request_id, shared_id
                    )
                    # B128A1: تنظيف المشتقات والتحقق قبل تثبيت المعاملة.
                    deletion_tombstones.finalize(
                        conn, "experience", experience_id, "experiences")
        finally:
            conn.close()
        return cur.rowcount > 0

    def delete_skill(
        self,
        owner_id: str,
        skill_id: int,
        request_id: str | None = None,
        shared_id: str | None = None,
    ) -> bool:
        """حذف نهائي؛ أثر الحذف يُكتب في المعاملة نفسها (B128A)."""
        owner_id = self._validate_owner_id(owner_id)
        conn = self._conn()
        try:
            with conn:
                cur = conn.execute(
                    "DELETE FROM skills WHERE id = ? AND owner_id = ?",
                    (skill_id, owner_id),
                )
                if cur.rowcount > 0:
                    deletion_tombstones.record(
                        conn, "skill", skill_id, owner_id, request_id, shared_id
                    )
                    # B128A1: الإصدارات والمقترحات والتشغيلات والتفعيلات
                    # والإخفاقات والتقييمات ومراجع الاسترجاع، ثم التحقق.
                    deletion_tombstones.finalize(conn, "skill", skill_id, "skills")
        finally:
            conn.close()
        return cur.rowcount > 0

    # ------------------------------------------------ added: recall

    def recent_conversations(
        self,
        owner_id: str,
        exclude_conversation_id: str | None = None,
        limit: int = 15,
        detailed: int = 6,
    ) -> list[dict]:
        """
        Most recent non-empty conversations other than the current one:
        title, date and, for the newest `detailed` ones, the opening user
        message and the last message. Secret-looking text is skipped.
        """
        owner_id = self._validate_owner_id(owner_id)
        items = [
            c for c in self.list_conversations(owner_id, limit=200)
            if c["message_count"] > 0 and c["id"] != exclude_conversation_id
        ][:limit]
        conn = self._conn()
        try:
            for i, c in enumerate(items):
                c["first_user"] = c["last"] = ""
                c["last_role"] = ""
                if i >= detailed:
                    continue
                first = conn.execute(
                    "SELECT content FROM conversation_messages WHERE "
                    "conversation_id = ? AND role = 'user' "
                    "ORDER BY id ASC LIMIT 1", (c["id"],)).fetchone()
                last = conn.execute(
                    "SELECT role, content FROM conversation_messages WHERE "
                    "conversation_id = ? ORDER BY id DESC LIMIT 1",
                    (c["id"],)).fetchone()
                if first and not looks_secret(first["content"]):
                    c["first_user"] = first["content"]
                if last and not looks_secret(last["content"]):
                    c["last"], c["last_role"] = last["content"], last["role"]
        finally:
            conn.close()
        return items

    # ------------------------------------------- recall feedback (B79)

    _REF_RE = re.compile(r"^(memory|experience|skill|message):([0-9]{1,12})$")

    def _ref_exists(self, conn, owner_id: str, kind: str, item_id: int) -> bool:
        if kind == "memory":
            sql, args = "SELECT 1 FROM memories WHERE id = ?", (item_id,)
        elif kind == "experience":
            sql = "SELECT 1 FROM experiences WHERE id = ? AND owner_id = ?"
            args = (item_id, owner_id)
        elif kind == "skill":
            sql = "SELECT 1 FROM skills WHERE id = ? AND owner_id = ?"
            args = (item_id, owner_id)
        else:
            sql = ("SELECT 1 FROM conversation_messages AS m JOIN "
                   "conversations AS c ON c.id = m.conversation_id "
                   "WHERE m.id = ? AND c.owner_id = ?")
            args = (item_id, owner_id)
        return conn.execute(sql, args).fetchone() is not None

    def record_recall_feedback(
        self,
        owner_id: str,
        ref: str,
        useful: bool,
        conversation_id: str | None = None,
    ) -> dict:
        """
        Record whether a retrieved item (`ref` = "memory:3", "experience:7",
        "skill:2" or "message:41") helped answer. Stores the event and
        updates the item's usage statistics; the item itself is not touched.
        importance = (useful + 1) / (useful + not_useful + 2).
        Raises ValueError for a malformed ref or an item that does not exist
        for this owner, so nothing is ever recorded about invented items.
        """
        owner_id = self._validate_owner_id(owner_id)
        m = self._REF_RE.match((ref or "").strip())
        if not m:
            raise ValueError("Invalid recall reference")
        kind, item_id = m.group(1), int(m.group(2))
        now = time.time()
        conn = self._conn()
        try:
            if not self._ref_exists(conn, owner_id, kind, item_id):
                raise ValueError("Recall reference not found")
            with conn:
                conn.execute(
                    "INSERT INTO recall_feedback(owner_id, kind, item_id, "
                    "useful, conversation_id, created) VALUES (?,?,?,?,?,?)",
                    (owner_id, kind, item_id, 1 if useful else 0,
                     conversation_id, now),
                )
                conn.execute(
                    "INSERT OR IGNORE INTO recall_stats(owner_id, kind, "
                    "item_id, last_used) VALUES (?,?,?,?)",
                    (owner_id, kind, item_id, now),
                )
                col = "useful" if useful else "not_useful"
                conn.execute(
                    f"UPDATE recall_stats SET {col} = {col} + 1, "
                    "last_used = ? WHERE owner_id = ? AND kind = ? "
                    "AND item_id = ?",
                    (now, owner_id, kind, item_id),
                )
                conn.execute(
                    "UPDATE recall_stats SET importance = "
                    "(useful + 1.0) / (useful + not_useful + 2.0) "
                    "WHERE owner_id = ? AND kind = ? AND item_id = ?",
                    (owner_id, kind, item_id),
                )
            row = conn.execute(
                "SELECT useful, not_useful, importance, last_used FROM "
                "recall_stats WHERE owner_id = ? AND kind = ? AND item_id = ?",
                (owner_id, kind, item_id),
            ).fetchone()
        finally:
            conn.close()
        return {"ref": f"{kind}:{item_id}", **dict(row)}

    def _recall_boosts(self, owner_id: str, weight: float) -> dict[str, float]:
        """
        ref -> ranking adjustment in [-weight, +weight] from recorded
        feedback. Confidence grows with the number of recorded results
        (full after 5), so one vote only nudges. Never raises: without
        stats (or on any error) results keep their plain relevance order.
        """
        if weight <= 0:
            return {}
        try:
            conn = self._conn()
            try:
                rows = conn.execute(
                    "SELECT kind, item_id, useful, not_useful, importance "
                    "FROM recall_stats WHERE owner_id = ?", (owner_id,),
                ).fetchall()
            finally:
                conn.close()
        except sqlite3.Error:
            return {}
        out: dict[str, float] = {}
        for r in rows:
            total = r["useful"] + r["not_useful"]
            confidence = min(1.0, total / 5.0)
            out[f"{r['kind']}:{r['item_id']}"] = (
                weight * (2.0 * r["importance"] - 1.0) * confidence
            )
        return out

    def build_recall_context(
        self,
        owner_id: str,
        query: str,
        exclude_conversation_id: str | None = None,
        max_chars: int | None = None,
        history_question: bool = False,
        limits: RecallLimits | None = None,
        refs_out: list[str] | None = None,
    ) -> str | None:
        """
        One text block with what the agent already knows that is RELEVANT to
        `query`: saved memories, earlier conversations, experiences, skills.

        Retrieved items from all kinds compete in ONE ranking (share of the
        question's topic words they contain, then verified-before-failed,
        then recency). Items below `limits.min_relevance`, repeats of a
        better-ranked item, and anything over the total / per-kind caps are
        left out; when the character budget runs out the lowest-ranked items
        go first. Every kept item ends with its source. `limits` defaults to
        RecallLimits.from_env(); `max_chars` (if given) overrides its budget.
        `refs_out` (a list) receives the ref (`kind:id`) of every kept item.
        Always lists the titles of earlier conversations so the agent knows
        they exist; when `history_question` is true it also gets an excerpt
        of the most recent ones. Returned as untrusted DATA. Returns None
        when there is nothing.
        """
        owner_id = self._validate_owner_id(owner_id)
        limits = limits or RecallLimits.from_env()
        budget = limits.max_chars if max_chars is None else max_chars
        if history_question:
            budget = max(budget, 9000)

        words = query_words(query)
        topic = " ".join(sorted(words))
        needed = 2 if len(words) >= 4 else 1
        order = {"verified": 0, "useful": 1, "proposed": 2, "failed": 3}

        # (kind, ratio, category order, -updated, dedup text, line)
        cands: list[tuple] = []

        def consider(kind, ref, text, rank_text, category, updated, line):
            score = self._score_text(words, rank_text)
            ratio = score / len(words)
            if score >= needed and ratio >= limits.min_relevance:
                cands.append(
                    (kind, ratio, order.get(category, 1), -float(updated),
                     text, f"{line} [ref {ref}]", ref)
                )

        caps = {
            "memory": limits.max_memories,
            "experience": limits.max_experiences,
            "skill": limits.max_skills,
            "passage": limits.max_passages,
        }

        if words and limits.max_items > 0:
            if caps["memory"] > 0:
                for m in self.search(topic, limit=60):
                    consider(
                        "memory", f"memory:{m['id']}", m["content"],
                        m["content"], "useful",
                        m["updated"],
                        f"- {m['content']}  (source: saved memory "
                        f"#{m['id']}, {m['category']}, {_day(m['updated'])})",
                    )
            if caps["experience"] > 0:
                for e in self.search_experiences(owner_id, topic, limit=20):
                    line = (f"- [{e['category']}] {e['title']}: "
                            f"{e['content'][:500]}")
                    if e["outcome"]:
                        line += f" (outcome: {e['outcome'][:200]})"
                    line += (f"  (source: experience #{e['id']}, "
                             f"{_day(e['updated'])})")
                    consider(
                        "experience", f"experience:{e['id']}",
                        f"{e['title']} {e['content']}",
                        f"{e['title']} {e['content']} {e['outcome']}",
                        e["category"], e["updated"], line,
                    )
            if caps["skill"] > 0:
                for k in self.search_skills(owner_id, topic, limit=20):
                    text = f"{k['name']} {k['description']} {k['content']}"
                    consider(
                        "skill", f"skill:{k['id']}", text, text, "useful",
                        k["updated"],
                        f"- {k['name']}: {k['description']} "
                        f"{k['content'][:600]}  (source: skill #{k['id']})",
                    )
            if caps["passage"] > 0:
                for h in self.search_conversation_context(
                    owner_id, topic, exclude_conversation_id, limit=20
                ):
                    consider(
                        "passage", f"message:{h['message_id']}",
                        h["content"], h["content"], "useful",
                        h["created"],
                        f"- {_snip(h['content'], 350)}  (source: earlier "
                        f"conversation \"{_safe_title(h['conversation_title'], 50)}\", "
                        f"{h['role']}, {_day(h['created'])})",
                    )

        # Best first; the same text kept only once, at its best rank.
        # Recorded usefulness only reorders items that already passed the
        # relevance gate above; it never admits an irrelevant one.
        boosts = self._recall_boosts(owner_id, limits.learning_weight)
        cands.sort(key=lambda c: (
            -c[1] * (1.0 + boosts.get(c[6], 0.0)), c[2], c[3]))
        seen = _Seen()
        count = {k: 0 for k in caps}
        kept: list[tuple] = []
        used = 0
        for kind, _ratio, _cat, _upd, text, line, ref in cands:
            if len(kept) >= limits.max_items:
                break
            if count[kind] >= caps[kind]:
                continue
            if used + len(line) > budget and kept:
                continue
            if not seen.add(text):
                continue
            kept.append((kind, line))
            if refs_out is not None:
                refs_out.append(ref)
            count[kind] += 1
            used += len(line) + 1

        def lines_of(kind):
            return [line for k, line in kept if k == kind]

        sections: list[str] = []
        if lines_of("memory"):
            sections.append(
                "## Saved memories (facts about the user)\n"
                + "\n".join(lines_of("memory"))
            )

        recent = self.recent_conversations(
            owner_id, exclude_conversation_id,
            limit=15 if history_question else 12,
            detailed=6 if history_question else 0,
        )
        if recent:
            lines = []
            for c in recent:
                line = (f"- {_day(c['updated'])} \"{_safe_title(c['title'])}\" "
                        f"({c['message_count']} messages)")
                if c.get("first_user"):
                    line += f"\n    user began with: {_snip(c['first_user'], 200)}"
                if c.get("last"):
                    line += (f"\n    last {c['last_role']} message: "
                             f"{_snip(c['last'], 200)}")
                lines.append(line)
            sections.append(
                "## Your earlier conversations with this user, newest first "
                "(you DO have access to them; this is the index"
                + (" with excerpts" if history_question else "") + ")\n"
                + "\n".join(lines)
            )

        if lines_of("experience"):
            sections.append(
                "## Past experiences ('proposed' = NOT verified, "
                "'failed' = did not work)\n" + "\n".join(lines_of("experience"))
            )
        if lines_of("skill"):
            sections.append("## Skills\n" + "\n".join(lines_of("skill")))
        if lines_of("passage"):
            sections.append(
                "## Matching passages from earlier conversations\n"
                + "\n".join(lines_of("passage"))
            )

        return "\n\n".join(sections) if sections else None

    # ------------------------------------------------ added: backup/restore

    def export_data(
        self,
        owner_id: str,
        since: float | None = None,
        include_conversations: bool = True,
        max_conversations: int = 2000,
    ) -> dict:
        """Everything the owner has, for the app's on-device backup.
        `since` limits conversations to those updated after that time."""
        owner_id = self._validate_owner_id(owner_id)
        conversations: list[dict] = []
        conn = self._conn()
        try:
            if include_conversations:
                sql = ("SELECT id, title, created, updated FROM conversations "
                       "WHERE owner_id = ?")
                args: list = [owner_id]
                if since is not None:
                    sql += " AND updated > ?"
                    args.append(float(since))
                sql += " ORDER BY updated DESC LIMIT ?"
                args.append(int(max_conversations))
                for row in conn.execute(sql, args).fetchall():
                    conv = dict(row)
                    conv["messages"] = [
                        dict(m) for m in conn.execute(
                            "SELECT role, content, created FROM "
                            "conversation_messages WHERE conversation_id = ? "
                            "ORDER BY id ASC", (conv["id"],)).fetchall()
                    ]
                    conversations.append(conv)
            # B129A: فهرس موحد للقراءة فقط (هوية ومصدر ومكان وحالة وإصدارات
            # وعلاقات وعلامات حذف)؛ فشله لا يُسقط النسخة بل يُعلن عدم توفره.
            brain_index = brain_backup_index.safe_build(conn, owner_id)
        finally:
            conn.close()
        skills = self.list_skills(owner_id, limit=200)
        # B130 (F-4): نصوص الإصدارات بأرقامها الأصلية، ليعيدها الاستيراد.
        bodies = self._skill_version_bodies(owner_id, [k["id"] for k in skills])
        for k in skills:
            k["versions"] = bodies.get(k["id"], [])
        return {
            "conversations": conversations,
            "memories": self.list(),
            "experiences": self.list_experiences(owner_id, limit=500),
            "skills": skills,
            "brain_index": brain_index,
            "server_time": time.time(),
        }

    def sync_deferred_questions(self, owner_id: str, items) -> dict:
        """يستقبل أسئلة الهاتف المؤجلة بمعرّفاتها (C5B4): بلا تكرار ولا إجابات.

        لا تُكتب في جداول الذكريات/التجارب/المهارات ولا تدخل `export_data`.
        """
        conn = self._conn()
        try:
            return deferred_questions.sync(conn, owner_id, items)
        finally:
            conn.close()

    def list_deferred_questions(self, owner_id: str, limit: int = 50) -> list:
        conn = self._conn()
        try:
            return deferred_questions.list_items(conn, owner_id, limit)
        finally:
            conn.close()

    def import_data(self, owner_id: str, data: dict) -> dict:
        """
        Restore what the app kept on the phone after the server lost its
        database. Existing conversations are never overwritten. Memories
        go through the normal validation (secrets rejected, duplicates
        merged).
        """
        owner_id = self._validate_owner_id(owner_id)
        if not isinstance(data, dict):
            raise ValueError("Invalid restore data")
        now = time.time()
        out = {"conversations": 0, "messages": 0, "memories": 0,
               "experiences": 0, "skills": 0}
        skipped = 0  # B128A1: عناصر بهوية محذوفة نهائياً لا تُعاد
        remapped = 0  # B130: عناصر تعذّر إبقاء معرّفها الأصلي (مستعمل لغيرها)
        versions_restored = 0
        appended = 0  # C5B2: رسائل أُضيفت لمحادثات موجودة عند الخادم
        duplicates = 0  # C5B2: رسائل بمعرّف محلي سبق وصوله
        ignored_existing = 0  # C5B2: رسائل بلا معرّف صالح في محادثة موجودة

        def num(value, default):
            return float(value) if isinstance(value, (int, float)) else default

        # B130 (F-2): علامات الحذف المحمولة في الحمولة تُسجَّل أولاً، فيتخطى
        # كل ما يلي المحذوف نهائياً حتى على خادم جديد لا يعرف تاريخ الحذف.
        tomb_new, tomb_live = self._import_tombstones(owner_id, data)

        convs = data.get("conversations")
        convs = convs if isinstance(convs, list) else []
        conn = self._conn()
        try:
            with conn:
                for conv in convs[:2000]:
                    if not isinstance(conv, dict):
                        continue
                    cid = str(conv.get("id", ""))
                    if not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", cid):
                        continue
                    # C5B2: (دور، نص، وقت، معرّف محلي أو None) بترتيب الحمولة نفسه.
                    msgs = []
                    for m in (conv.get("messages") or [])[:5000]:
                        if not isinstance(m, dict):
                            continue
                        role = str(m.get("role", ""))
                        text = str(m.get("content", "")).strip()
                        if (role in ("user", "assistant") and text
                                and len(text) <= MAX_CONVERSATION_MESSAGE_CHARS):
                            raw_local = m.get("local_id")
                            local_id = (
                                raw_local
                                if isinstance(raw_local, str)
                                and _LOCAL_MESSAGE_ID.fullmatch(raw_local)
                                else None
                            )
                            msgs.append(
                                (role, text, num(m.get("created"), now), local_id)
                            )
                    existing = conn.execute(
                        "SELECT owner_id, title, updated FROM conversations "
                        "WHERE id = ?", (cid,)).fetchone()
                    if existing is not None:
                        if existing["owner_id"] != owner_id:
                            continue  # محادثة مالك آخر: لا تُمسّ ولا يُكشف شيء عنها
                        added, dup, ignored = self._append_local_messages(
                            conn, cid, existing, msgs, now)
                        appended += added
                        duplicates += dup
                        ignored_existing += ignored
                        continue  # رسائل الخادم القديمة لا تُستبدل ولا يُعاد ترتيبها
                    if not msgs:
                        continue
                    seen_ids: set[str] = set()
                    rows = []
                    for r, t, c, lid in msgs:
                        if lid is not None:
                            if lid in seen_ids:
                                duplicates += 1  # التكرار داخل الحمولة نفسها
                                continue
                            seen_ids.add(lid)
                        rows.append((cid, r, t, c, lid))
                    title = " ".join(str(conv.get("title", "")).split())
                    title = title[:MAX_CONVERSATION_TITLE_CHARS] or "محادثة جديدة"
                    created = num(conv.get("created"), msgs[0][2])
                    updated = num(conv.get("updated"), msgs[-1][2])
                    conn.execute(
                        "INSERT INTO conversations(id, owner_id, title, "
                        "created, updated) VALUES (?,?,?,?,?)",
                        (cid, owner_id, title, created, updated))
                    conn.executemany(
                        "INSERT INTO conversation_messages(conversation_id, "
                        "role, content, created, local_id) VALUES (?,?,?,?,?)",
                        rows)
                    out["conversations"] += 1
                    out["messages"] += len(rows)
        finally:
            conn.close()

        for item in (data.get("memories") or [])[:2000]:
            if not isinstance(item, dict):
                continue
            if self._import_blocked("memory", item, owner_id):
                skipped += 1
                continue
            raw_id = item.get("id")
            try:
                before = self._memory_id_for(str(item.get("content", "")))
                saved = self.add(str(item.get("content", "")),
                                 str(item.get("category", "note")),
                                 item_id=raw_id)
                out["memories"] += 1
            except ValueError:
                continue
            if before is None:  # أُنشئت الآن (لا دمج مع قائمة)
                if isinstance(raw_id, int) and not isinstance(raw_id, bool) \
                        and saved["id"] != raw_id:
                    remapped += 1
                self._import_state("memory", saved["id"], owner_id, item)

        known = {(e["title"], e["content"])
                 for e in self.list_experiences(owner_id, limit=500)}
        for item in (data.get("experiences") or [])[:500]:
            if not isinstance(item, dict):
                continue
            if self._import_blocked("experience", item, owner_id):
                skipped += 1
                continue
            title = str(item.get("title", "")).strip()
            content = str(item.get("content", "")).strip()
            if (title, content) in known:
                continue
            cid = item.get("conversation_id")
            if cid is not None and self.get_conversation(owner_id, str(cid)) is None:
                cid = None
            raw_id = item.get("id")
            try:
                saved = self.add_experience(
                    owner_id, title, content,
                    category=str(item.get("category", "proposed")),
                    outcome=str(item.get("outcome", "") or ""),
                    conversation_id=str(cid) if cid is not None else None,
                    item_id=raw_id)
                out["experiences"] += 1
            except ValueError:
                continue
            if isinstance(raw_id, int) and not isinstance(raw_id, bool) \
                    and saved["id"] != raw_id:
                remapped += 1
            self._import_state("experience", saved["id"], owner_id, item)

        for item in (data.get("skills") or [])[:200]:
            if not isinstance(item, dict):
                continue
            if self._import_blocked("skill", item, owner_id):
                skipped += 1
                continue
            try:
                if self._skill_exists(owner_id, str(item.get("name", ""))):
                    # مهارة بالاسم نفسه عند المالك: السلوك القائم (تحديث بإصدار
                    # جديد إن تغيّر النص)؛ لا نكرّر إصداراتها من الحمولة.
                    self.add_skill(owner_id, str(item.get("name", "")),
                                   str(item.get("description", "") or ""),
                                   str(item.get("content", "") or ""))
                    out["skills"] += 1
                    continue
                saved, kept_id, n_versions = self._import_new_skill(owner_id, item)
            except ValueError:
                continue
            out["skills"] += 1
            versions_restored += n_versions
            if not kept_id and isinstance(item.get("id"), int) \
                    and not isinstance(item.get("id"), bool):
                remapped += 1
            self._import_state("skill", saved["id"], owner_id, item)
        if skipped:
            out["skipped_deleted"] = skipped
        # B130: عدّادات إضافية تظهر فقط عند وجودها (لا تغيّر الشكل المعتاد).
        for key, value in (("messages_appended", appended),
                           ("messages_duplicate", duplicates),
                           ("messages_ignored_existing", ignored_existing),
                           ("id_remapped", remapped),
                           ("skill_versions", versions_restored),
                           ("tombstones_imported", tomb_new),
                           ("tombstones_skipped_live", tomb_live)):
            if value:
                out[key] = value
        return out

    @staticmethod
    def _append_local_messages(
        conn: sqlite3.Connection,
        conversation_id: str,
        conversation: sqlite3.Row,
        msgs: list[tuple[str, str, float, str | None]],
        now: float,
    ) -> tuple[int, int, int]:
        """يضيف إلى **نهاية** محادثة موجودة الرسائل المحلية الجديدة فقط (C5B2).

        يعيد (المضافة، المكررة، المتجاهلة). لا يعدّل ولا يحذف ولا يعيد ترتيب أي
        رسالة قائمة، ولا يغيّر معرّف المحادثة. الرسالة بلا معرّف محلي صالح تُتجاهل
        لأن تكرارها عند إعادة الإرسال لا يمكن منعه. يجب استدعاؤه داخل معاملة.
        """
        added = duplicates = ignored = 0
        newest = None
        first_user = None
        for role, text, created, local_id in msgs:
            if local_id is None:
                ignored += 1
                continue
            cur = conn.execute(
                "INSERT OR IGNORE INTO conversation_messages"
                "(conversation_id, role, content, created, local_id) "
                "VALUES (?,?,?,?,?)",
                (conversation_id, role, text, created, local_id),
            )
            if cur.rowcount == 0:
                duplicates += 1  # المعرّف موجود: وصلت من قبل فلا تتكرر
                continue
            added += 1
            newest = created if newest is None else max(newest, created)
            if role == "user" and first_user is None:
                first_user = text
        if added:
            # آخر تحديث لا يتراجع ولا يتجاوز «الآن» مهما كان وقت الجهاز.
            updated = max(float(conversation["updated"]), min(newest, now))
            title = conversation["title"]
            if title == "محادثة جديدة" and first_user:
                clean = " ".join(first_user.split())[:MAX_CONVERSATION_TITLE_CHARS]
                title = clean or title
            conn.execute(
                "UPDATE conversations SET title = ?, updated = ? WHERE id = ?",
                (title, updated, conversation_id),
            )
        return added, duplicates, ignored

    def _memory_id_for(self, content: str) -> int | None:
        """معرّف الذكرى الموجودة بالنص نفسه (بعد التطبيع) أو None."""
        norm = normalize((content or "").strip())
        conn = self._conn()
        try:
            row = conn.execute(
                "SELECT id FROM memories WHERE norm = ?", (norm,)).fetchone()
        finally:
            conn.close()
        return row["id"] if row else None

    def _skill_exists(self, owner_id: str, name: str) -> bool:
        norm_name = normalize(" ".join((name or "").strip().split()))
        conn = self._conn()
        try:
            return conn.execute(
                "SELECT 1 FROM skills WHERE owner_id = ? AND norm_name = ?",
                (owner_id, norm_name)).fetchone() is not None
        finally:
            conn.close()

