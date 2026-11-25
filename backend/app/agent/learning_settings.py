"""إعداد التعلم التلقائي الدائم (B119).

جدول صغير واحد `learning_settings` (مفتاح/قيمة) في قاعدة SQLite الحالية،
بنفس نمط بقية الوحدات (`ensure_tables` تُستدعى من `MemoryStore`). لا يُنشأ
هنا أي محرك تعلم: `learn_from_turn` في `learning.py` يبقى المحرك الوحيد،
وهذا الإعداد هو ما يسأله قبل أي اكتساب جديد.

الإيقاف المؤقت يوقف اكتساب معلومات جديدة من المحادثات فقط؛ الذاكرة
والاسترجاع واستخدام المعرفة المحفوظة لا تقرأ هذا الإعداد إطلاقاً.
الجدول ليس ضمن `/backup`.
"""
from __future__ import annotations

import sqlite3
import time

AUTO_LEARN_KEY = "auto_learn"


def ensure_tables(conn: sqlite3.Connection) -> None:
    conn.execute(
        "CREATE TABLE IF NOT EXISTS learning_settings ("
        "key TEXT PRIMARY KEY,"
        "value TEXT NOT NULL,"
        "updated REAL NOT NULL)"
    )


class LearningSettings:
    """طبقة تخزين فقط للإعداد الدائم؛ القيمة الافتراضية: مفعّل."""

    def __init__(self, store) -> None:
        self.store = store

    def get_auto_learn(self) -> bool:
        """يعيد الإعداد المحفوظ، أو True إن لم يُحفظ شيء بعد.

        الأخطاء لا تُبتلع هنا: المستدعي يقرر كيف يتصرف عند الفشل.
        """
        conn = self.store._conn()
        try:
            row = conn.execute(
                "SELECT value FROM learning_settings WHERE key = ?",
                (AUTO_LEARN_KEY,),
            ).fetchone()
        finally:
            conn.close()
        return True if row is None else row["value"] == "1"

    def set_auto_learn(self, enabled: bool) -> bool:
        """يحفظ الإعداد بشكل دائم ويعيد القيمة المحفوظة."""
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "INSERT INTO learning_settings (key, value, updated) "
                    "VALUES (?, ?, ?) "
                    "ON CONFLICT(key) DO UPDATE SET "
                    "value = excluded.value, updated = excluded.updated",
                    (AUTO_LEARN_KEY, "1" if enabled else "0", time.time()),
                )
        finally:
            conn.close()
        return bool(enabled)
