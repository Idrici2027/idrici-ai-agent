"""أثر الحذف النهائي على الخادم (B128A): ذرّية، تكرار آمن، بلا محتوى، بلا إعادة نشر."""
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent import deletion_tombstones as dt  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402

SECRET = "نص-فريد-لا-يجوز-بقاؤه-7c1e"


class DeletionTombstoneTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.path = Path(self.tmp.name) / "t.db"
        self.s = MemoryStore(self.path)

    def tearDown(self):
        self.tmp.cleanup()

    def _rows(self):
        c = sqlite3.connect(self.path)
        try:
            return c.execute(
                "SELECT kind, item_id, owner_id, shared_id, request_id "
                "FROM deletion_tombstones ORDER BY kind, item_id").fetchall()
        finally:
            c.close()

    def test_schema_is_additive_and_idempotent(self):
        MemoryStore(self.path)  # إعادة الفتح لا تفشل ولا تكرر شيئاً
        self.assertEqual(self._rows(), [])

    # ---- الذكريات
    def test_memory_delete_writes_tombstone_atomically(self):
        m = self.s.add("ذكرى")
        self.assertFalse(self.s.is_deleted("memory", m["id"]))
        self.assertTrue(self.s.delete(m["id"], "req-1", "idn-abc"))
        self.assertTrue(self.s.is_deleted("memory", m["id"]))
        self.assertTrue(self.s.is_shared_id_deleted("idn-abc"))
        self.assertEqual(self._rows(), [("memory", m["id"], "", "idn-abc", "req-1")])

    def test_duplicate_delete_is_safe(self):
        m = self.s.add("ذكرى")
        self.assertTrue(self.s.delete(m["id"], "req-1", "idn-abc"))
        self.assertFalse(self.s.delete(m["id"], "req-2", "idn-zzz"))
        rows = self._rows()
        self.assertEqual(len(rows), 1)  # لا صف ثانٍ، والأول لا يُستبدل
        self.assertEqual(rows[0][3:], ("idn-abc", "req-1"))
        self.assertTrue(self.s.is_deleted("memory", m["id"]))

    def test_never_existing_id_leaves_no_tombstone(self):
        self.assertFalse(self.s.delete(424242, "req", "idn"))
        self.assertFalse(self.s.is_deleted("memory", 424242))
        self.assertEqual(self._rows(), [])

    def test_no_item_content_in_tombstone(self):
        m = self.s.add(f"سر {SECRET}")
        self.s.delete(m["id"])
        c = sqlite3.connect(self.path)
        try:
            dump = " ".join(c.iterdump())
        finally:
            c.close()
        self.assertNotIn(SECRET, dump)
        raw = self.path.read_bytes()
        self.assertNotIn(SECRET.encode("utf-8"), raw)

    def test_deleted_id_is_never_reused(self):
        a = self.s.add("أولى")
        self.s.delete(a["id"])
        b = self.s.add("أولى")  # المحتوى نفسه = عنصر جديد بمعرّف جديد
        self.assertNotEqual(a["id"], b["id"])
        self.assertTrue(self.s.is_deleted("memory", a["id"]))
        self.assertFalse(self.s.is_deleted("memory", b["id"]))

    # ---- التجارب والمهارات (مالك)
    def test_experience_and_skill_tombstones_are_owner_scoped(self):
        e = self.s.add_experience("owner-a", "عنوان", "محتوى", "useful")
        k = self.s.add_skill("owner-a", "مهارة", "وصف", "محتوى")
        self.assertFalse(self.s.delete_experience("owner-b", e["id"], "r", "i"))
        self.assertFalse(self.s.is_deleted("experience", e["id"]))
        self.assertTrue(self.s.delete_experience("owner-a", e["id"], "r1", "idn-e"))
        self.assertTrue(self.s.delete_skill("owner-a", k["id"], "r2", None))
        self.assertTrue(self.s.is_deleted("experience", e["id"], "owner-a"))
        self.assertFalse(self.s.is_deleted("experience", e["id"], "owner-b"))
        self.assertTrue(self.s.is_deleted("skill", k["id"], "owner-a"))
        # تكرار
        self.assertFalse(self.s.delete_experience("owner-a", e["id"]))
        self.assertEqual(len(self._rows()), 2)

    def test_other_kinds_with_same_numeric_id_are_independent(self):
        m = self.s.add("ذكرى")
        e = self.s.add_experience("o", "ع", "م", "useful")
        self.s.delete(m["id"])
        self.assertTrue(self.s.is_deleted("memory", m["id"]))
        self.assertFalse(self.s.is_deleted("experience", e["id"]))

    # ---- الوحدة نفسها
    def test_clean_token(self):
        self.assertIsNone(dt.clean_token(None, "x"))
        self.assertIsNone(dt.clean_token("   ", "x"))
        self.assertEqual(dt.clean_token(" idn-1:a_b.c ", "x"), "idn-1:a_b.c")
        for bad in ("a b", "a/b", "x" * 129, "نص", "a;drop"):
            with self.assertRaises(ValueError):
                dt.clean_token(bad, "x")

    def test_record_rejects_unknown_kind_and_fills_shared_id_once(self):
        c = sqlite3.connect(self.path)
        try:
            with self.assertRaises(ValueError):
                dt.record(c, "knowledge", 1)
            with c:
                self.assertTrue(dt.record(c, "memory", 5, "", "r1", None))
                self.assertFalse(dt.record(c, "memory", 5, "", "r2", "idn-late"))
                self.assertFalse(dt.record(c, "memory", 5, "", "r3", "idn-other"))
            row = c.execute("SELECT shared_id, request_id FROM deletion_tombstones "
                            "WHERE item_id=5").fetchone()
        finally:
            c.close()
        self.assertEqual(row, ("idn-late", "r1"))  # يُستكمل مرة ولا يُستبدل


if __name__ == "__main__":
    unittest.main()
