"""فهرس النسخ الاحتياطي الموحد على الخادم (B129A): هوية، إصدارات، علامات حذف."""
import json
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent import brain_backup_index as bbi  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402

OWNER = "owner-a"
SECRET = "نص-سري-فريد-لا-يجوز-ظهوره-في-الفهرس-91ac"


class BrainBackupIndexTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.path = Path(self.tmp.name) / "t.db"
        self.s = MemoryStore(self.path)

    def tearDown(self):
        self.tmp.cleanup()

    def _index(self):
        return self.s.export_data(OWNER)["brain_index"]

    def _by_kind(self, index, kind):
        return [i for i in index["items"] if i["kind"] == kind]

    def test_index_is_in_existing_backup_and_old_keys_remain(self):
        data = self.s.export_data(OWNER)
        for key in ("conversations", "memories", "experiences", "skills",
                    "server_time", "brain_index"):
            self.assertIn(key, data)
        idx = data["brain_index"]
        self.assertTrue(idx["available"])
        self.assertEqual(idx["format"], bbi.FORMAT_NAME)
        self.assertEqual(idx["items"], [])
        self.assertEqual(idx["tombstones"], [])

    def test_identity_location_status_and_original_ids_kept(self):
        mem = self.s.add("ذكرى عادية للفهرس", "note")
        exp = self.s.add_experience(OWNER, "عنوان", "محتوى التجربة",
                                    outcome="نجحت")
        skill = self.s.add_skill(OWNER, "مهارة", "وصف", "خطوات")
        idx = self._index()
        m = self._by_kind(idx, "memory")[0]
        e = self._by_kind(idx, "experience")[0]
        k = self._by_kind(idx, "skill")[0]
        self.assertEqual((m["id"], m["key"]), (mem["id"], f"server:{mem['id']}"))
        self.assertEqual((e["id"], e["key"]), (exp["id"], f"server:{exp['id']}"))
        self.assertEqual((k["id"], k["key"]), (skill["id"], f"server:{skill['id']}"))
        for item in (m, e, k):
            self.assertEqual(item["store"], "server")
            self.assertEqual(item["status"], "active")
            # مصدر التعلم لا يُخمَّن: الخادم لا يسجّله.
            self.assertIsNone(item["source"])
            self.assertEqual(len(item["contentSha256"]), 64)
        self.assertEqual(m["contentSha256"], bbi.content_sha256("ذكرى عادية للفهرس"))

    def test_experience_origin_is_conversation_reference_only(self):
        conv = self.s.create_conversation(OWNER)
        exp = self.s.add_experience(OWNER, "ت", "م", conversation_id=conv["id"])
        e = [i for i in self._index()["items"] if i["id"] == exp["id"]][0]
        self.assertEqual(e["origin"], {"conversation_id": conv["id"]})

    def test_skill_version_refs_without_text(self):
        skill = self.s.add_skill(OWNER, "مهارة", "وصف", SECRET)
        idx = self._index()
        k = self._by_kind(idx, "skill")[0]
        self.assertGreaterEqual(k["version"], 1)
        refs = [v for v in idx["versions"] if v["skillId"] == skill["id"]]
        self.assertTrue(refs)
        self.assertEqual(refs[-1]["version"], k["version"])
        # لا نص إصدار ولا محتوى في الفهرس كله، بصمة فقط.
        self.assertNotIn(SECRET, json.dumps(idx, ensure_ascii=False))

    def test_tombstones_carried_without_content_and_block_listing(self):
        mem = self.s.add(SECRET, "note")
        exp = self.s.add_experience(OWNER, "عنوان-سري", SECRET)
        self.assertTrue(self.s.delete(mem["id"], request_id="req-1",
                                      shared_id="shared-1"))
        self.assertTrue(self.s.delete_experience(
            OWNER, exp["id"], request_id="req-2"))
        idx = self._index()
        self.assertEqual(self._by_kind(idx, "memory"), [])
        self.assertEqual(self._by_kind(idx, "experience"), [])
        tombs = {(t["kind"], t["id"]): t for t in idx["tombstones"]}
        self.assertEqual(set(tombs), {("memory", mem["id"]),
                                      ("experience", exp["id"])})
        t = tombs[("memory", mem["id"])]
        self.assertEqual((t["sharedId"], t["requestId"], t["permanent"]),
                         ("shared-1", "req-1", True))
        self.assertEqual(t["store"], "server")
        self.assertNotIn(SECRET, json.dumps(idx, ensure_ascii=False))

    def test_other_owner_tombstones_and_items_not_exposed(self):
        other = self.s.add_experience("owner-b", "ت", "م")
        self.s.delete_experience("owner-b", other["id"], request_id="r-b")
        mine = self.s.add_experience(OWNER, "ت2", "م2")
        idx = self._index()
        self.assertEqual([i["id"] for i in self._by_kind(idx, "experience")],
                         [mine["id"]])
        self.assertEqual([t for t in idx["tombstones"]
                          if t["kind"] == "experience"], [])

    def test_counts_report_listed_and_total(self):
        self.s.add("ذكرى")
        idx = self._index()
        self.assertEqual(idx["counts"]["memory"], {"listed": 1, "total": 1})

    def test_failure_is_explicit_not_empty(self):
        conn = sqlite3.connect(":memory:")
        conn.row_factory = sqlite3.Row  # بلا جداول إطلاقاً
        out = bbi.safe_build(conn, OWNER)
        self.assertFalse(out["available"])
        self.assertIn("error", out)
        self.assertNotIn("items", out)

    def test_index_does_not_write_anything(self):
        self.s.add("ذكرى")
        before = sqlite3.connect(self.path)
        try:
            tables_before = sorted(r[0] for r in before.execute(
                "SELECT name FROM sqlite_master WHERE type='table'"))
            rows_before = before.execute(
                "SELECT COUNT(*) FROM deletion_tombstones").fetchone()[0]
        finally:
            before.close()
        self._index()
        after = sqlite3.connect(self.path)
        try:
            tables_after = sorted(r[0] for r in after.execute(
                "SELECT name FROM sqlite_master WHERE type='table'"))
            rows_after = after.execute(
                "SELECT COUNT(*) FROM deletion_tombstones").fetchone()[0]
        finally:
            after.close()
        self.assertEqual(tables_before, tables_after)
        self.assertEqual(rows_before, rows_after)


if __name__ == "__main__":
    unittest.main()
