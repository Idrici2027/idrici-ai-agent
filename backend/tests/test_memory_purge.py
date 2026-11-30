"""الحذف النهائي لذكريات الخادم (B121): الصف والمشتقات والاسترجاع والتصدير والملف."""
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.memory import MemoryStore  # noqa: E402

SECRET = "رمز-سري-فريد-لا-يتكرر-9f3a"


class MemoryPurgeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.path = Path(self.tmp.name) / "t.db"
        self.s = MemoryStore(self.path)

    def tearDown(self):
        self.tmp.cleanup()

    def _count(self, sql, args=()):
        conn = sqlite3.connect(self.path)
        try:
            return conn.execute(sql, args).fetchone()[0]
        finally:
            conn.close()

    def test_row_removed_from_original_store(self):
        m = self.s.add(f"أحب القهوة {SECRET}")
        self.assertTrue(self.s.delete(m["id"]))
        self.assertIsNone(self.s.get(m["id"]))
        self.assertEqual(self._count("SELECT COUNT(*) FROM memories"), 0)

    def test_unknown_id_returns_false(self):
        self.assertFalse(self.s.delete(9999))

    def test_recall_feedback_and_stats_removed(self):
        m = self.s.add("ذكرى للاختبار")
        other = self.s.add("ذكرى أخرى")
        self.s.record_recall_feedback("default", f"memory:{m['id']}", True)
        self.s.record_recall_feedback("default", f"memory:{other['id']}", True)
        self.assertTrue(self.s.delete(m["id"]))
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM recall_feedback WHERE kind='memory' AND item_id=?",
            (m["id"],)), 0)
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM recall_stats WHERE kind='memory' AND item_id=?",
            (m["id"],)), 0)
        # مشتقات الذكرى الأخرى لا تُمسّ
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM recall_stats WHERE kind='memory' AND item_id=?",
            (other["id"],)), 1)

    def test_feedback_for_other_kinds_untouched(self):
        m = self.s.add("ذكرى")
        conn = sqlite3.connect(self.path)
        conn.execute(
            "INSERT INTO recall_stats(owner_id, kind, item_id, last_used) "
            "VALUES ('default','skill',?,0)", (m["id"],))
        conn.commit()
        conn.close()
        self.s.delete(m["id"])
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM recall_stats WHERE kind='skill'"), 1)

    def test_orphan_derived_rows_cleaned_even_if_row_missing(self):
        conn = sqlite3.connect(self.path)
        conn.execute(
            "INSERT INTO recall_stats(owner_id, kind, item_id, last_used) "
            "VALUES ('default','memory',77,0)")
        conn.commit()
        conn.close()
        self.assertFalse(self.s.delete(77))
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM recall_stats WHERE item_id=77"), 0)

    def test_not_in_search_listing_export_or_recall(self):
        m = self.s.add(f"مشروعي يستخدم Flutter {SECRET}")
        self.s.delete(m["id"])
        self.assertEqual(self.s.search("Flutter"), [])
        self.assertEqual(self.s.list(), [])
        exported = self.s.export_data("default")
        self.assertEqual(exported["memories"], [])
        conv = self.s.create_conversation("default")
        ctx = self.s.build_recall_context("default", "ما هو مشروعي Flutter؟", conv["id"])
        self.assertFalse(ctx and SECRET in ctx)

    def test_content_not_left_in_database_file(self):
        m = self.s.add(f"سر {SECRET}")
        self.s.delete(m["id"])
        raw = self.path.read_bytes()
        self.assertNotIn(SECRET.encode("utf-8"), raw)

    def test_other_memories_survive(self):
        a = self.s.add("ذكرى أولى")
        b = self.s.add("ذكرى ثانية")
        self.s.delete(a["id"])
        self.assertEqual([x["id"] for x in self.s.list()], [b["id"]])

    def test_deleted_memory_stays_deleted_after_reopen(self):
        m = self.s.add("ذكرى مؤقتة")
        self.s.delete(m["id"])
        again = MemoryStore(self.path)
        self.assertIsNone(again.get(m["id"]))


if __name__ == "__main__":
    unittest.main()
