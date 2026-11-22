"""اختبارات إصلاحات B130 (تعطيل الخادم، علامات الحذف المحمولة، هوية الاستعادة، إصدارات المهارة).

تكمّل `test_brain_integration_b130a.py` ولا تعدّله: ذاك يثبت العيوب الأربعة (F-1..F-4)
وهذا يثبت حدود الإصلاح وحالاته الحدّية. SQLite حقيقي؛ بلا محرك أو مزامنة جديدة.
FastAPI غير متوفر في بيئة التشغيل، فالطبقة المختبَرة هنا هي `MemoryStore`
(مسارات PATCH نفسها تُفحص بوجودها في المصدر في اختبار B130A).
"""
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.context_engine import ContextEngine  # noqa: E402
from app.agent.memory import (  # noqa: E402
    ItemDeletedError, MemoryStore, parse_requested_at)

OWNER = "owner-b130"
OTHER = "owner-other"


class _Base(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.s = MemoryStore(self.tmp / "server.db")
        self.target = MemoryStore(self.tmp / "target.db")

    def tearDown(self):
        self._tmp.cleanup()


# ------------------------------------------------------------ F-1: التعطيل
class T1_ItemState(_Base):
    def test_disabled_memory_hidden_from_recall_but_kept_and_exported(self):
        m = self.s.add("أحب القهوة العربية صباحاً")
        self.assertEqual(m["state"], "active")
        res = self.s.set_item_state("memory", m["id"], "disabled", 1000.0)
        self.assertTrue(res["applied"])
        self.assertEqual(self.s.search("القهوة"), [])
        self.assertIsNone(self.s.build_recall_context(OWNER, "ما رأيك في القهوة العربية"))
        listed = self.s.list()
        self.assertEqual([x["state"] for x in listed], ["disabled"])  # لم يُحذف
        exported = self.s.export_data(OWNER)
        self.assertEqual(exported["memories"][0]["state"], "disabled")
        self.assertEqual(exported["brain_index"]["items"][0]["status"], "disabled")
        # إعادة التفعيل بطابع أحدث تعيده للاسترجاع
        self.s.set_item_state("memory", m["id"], "active", 2000.0)
        self.assertEqual(len(self.s.search("القهوة")), 1)

    def test_disabled_experience_and_skill_excluded_from_search(self):
        e = self.s.add_experience(OWNER, "خطأ Gradle", "حدّث wrapper", outcome="نجح")
        k = self.s.add_skill(OWNER, "نشر التطبيق", "خطوات", "الخطوة الأولى")
        self.s.set_item_state("experience", e["id"], "disabled", 1000.0, owner_id=OWNER)
        self.s.set_item_state("skill", k["id"], "disabled", 1000.0, owner_id=OWNER)
        self.assertEqual(self.s.search_experiences(OWNER, "Gradle wrapper"), [])
        self.assertEqual(self.s.search_skills(OWNER, "نشر التطبيق"), [])
        self.assertEqual(self.s.list_skills(OWNER, include_disabled=False), [])
        # العرض والنسخة الاحتياطية يحتفظان بهما
        self.assertEqual(len(self.s.list_experiences(OWNER)), 1)
        self.assertEqual(len(self.s.list_skills(OWNER)), 1)
        self.assertEqual(self.s.get_skill(OWNER, k["id"])["state"], "disabled")

    def test_stale_request_never_overwrites_newer_state(self):
        m = self.s.add("ذكرى للاختبار")
        self.s.set_item_state("memory", m["id"], "disabled", 2000.0)
        stale = self.s.set_item_state("memory", m["id"], "active", 1000.0)
        self.assertFalse(stale["applied"])
        self.assertTrue(stale["stale"])
        self.assertEqual(stale["state"], "disabled")        # الحالة الفعلية تُعاد
        self.assertEqual(self.s.get(m["id"])["state"], "disabled")
        newer = self.s.set_item_state("memory", m["id"], "active", 3000.0)
        self.assertTrue(newer["applied"])
        self.assertEqual(self.s.get(m["id"])["state"], "active")

    def test_same_state_is_confirmed_and_equal_stamp_different_state_is_stale(self):
        m = self.s.add("ذكرى ثانية")
        self.s.set_item_state("memory", m["id"], "disabled", 1000.0)
        again = self.s.set_item_state("memory", m["id"], "disabled", 1000.0)
        self.assertEqual((again["applied"], again["stale"]), (False, False))
        tie = self.s.set_item_state("memory", m["id"], "active", 1000.0)
        self.assertEqual((tie["applied"], tie["stale"]), (False, True))
        self.assertEqual(self.s.get(m["id"])["state"], "disabled")

    def test_state_change_does_not_touch_content_updated_time(self):
        m = self.s.add("ذكرى بوقت ثابت")
        self.s.set_item_state("memory", m["id"], "disabled", 5000.0)
        self.assertEqual(self.s.get(m["id"])["updated"], m["updated"])

    def test_deleted_is_gone_unknown_is_none_and_owner_isolated(self):
        m = self.s.add("ذكرى للحذف")
        e = self.s.add_experience(OWNER, "تجربة", "محتوى")
        self.s.delete(m["id"], request_id="r1")
        with self.assertRaises(ItemDeletedError):
            self.s.set_item_state("memory", m["id"], "active", 1000.0)  # لا تُعاد حياته
        self.assertIsNone(self.s.set_item_state("memory", 9999, "disabled", 1000.0))
        # مالك آخر لا يرى التجربة ولا يعطّلها
        self.assertIsNone(
            self.s.set_item_state("experience", e["id"], "disabled", 1000.0, owner_id=OTHER))
        self.assertEqual(self.s.get_experience(OWNER, e["id"])["state"], "active")

    def test_invalid_inputs_rejected(self):
        m = self.s.add("ذكرى")
        for bad_state in ("deleted", "", None):
            with self.assertRaises(ValueError):
                self.s.set_item_state("memory", m["id"], bad_state, 1000.0)
        with self.assertRaises(ValueError):
            self.s.set_item_state("memory", m["id"], "disabled", "ليس تاريخاً")
        with self.assertRaises(ValueError):                    # بعيد في المستقبل
            self.s.set_item_state("memory", m["id"], "disabled", 4_000_000_000_000)
        with self.assertRaises(ValueError):
            self.s.set_item_state("conversation", 1, "disabled", 1000.0)

    def test_parse_requested_at_accepts_phone_iso_utc(self):
        self.assertEqual(parse_requested_at("2026-11-22T10:00:00.000Z"),
                         parse_requested_at("2026-11-22T10:00:00+00:00"))
        self.assertGreater(parse_requested_at("2026-11-22T10:00:01Z"),
                           parse_requested_at("2026-11-22T10:00:00Z"))

    def test_context_fingerprint_changes_when_item_disabled(self):
        m = self.s.add("ذكرى في السياق")
        engine = ContextEngine(self.s)
        before = engine.fingerprint(OWNER)
        self.s.set_item_state("memory", m["id"], "disabled", 1000.0)
        self.assertNotEqual(before, engine.fingerprint(OWNER))

    def test_old_database_gets_state_columns_and_stays_active(self):
        old = self.tmp / "old.db"
        conn = sqlite3.connect(old)
        conn.execute("CREATE TABLE memories (id INTEGER PRIMARY KEY AUTOINCREMENT,"
                     "content TEXT NOT NULL, norm TEXT NOT NULL,"
                     "category TEXT NOT NULL DEFAULT 'note',"
                     "created REAL NOT NULL, updated REAL NOT NULL)")
        conn.execute("INSERT INTO memories(content,norm,category,created,updated)"
                     " VALUES ('قديمة','قديمه','note',1,1)")
        conn.commit()
        conn.close()
        store = MemoryStore(old)
        MemoryStore(old)  # الفتح الثاني آمن (لا «duplicate column»)
        self.assertEqual([m["state"] for m in store.list()], ["active"])
        self.assertTrue(store.set_item_state("memory", 1, "disabled", 1000.0)["applied"])

    def test_disabled_state_survives_restore_into_fresh_server(self):
        m = self.s.add("ذكرى معطلة")
        keep = self.s.add("ذكرى فعالة")
        e = self.s.add_experience(OWNER, "تجربة معطلة", "محتوى")
        k = self.s.add_skill(OWNER, "مهارة معطلة", "وصف", "محتوى")
        self.s.set_item_state("memory", m["id"], "disabled", 1000.0)
        self.s.set_item_state("experience", e["id"], "disabled", 1000.0, owner_id=OWNER)
        self.s.set_item_state("skill", k["id"], "disabled", 1000.0, owner_id=OWNER)
        self.target.import_data(OWNER, self.s.export_data(OWNER))
        states = {x["content"]: x["state"] for x in self.target.list()}
        self.assertEqual(states, {"ذكرى معطلة": "disabled", "ذكرى فعالة": "active"})
        self.assertEqual(self.target.list_experiences(OWNER)[0]["state"], "disabled")
        self.assertEqual(self.target.list_skills(OWNER)[0]["state"], "disabled")
        self.assertEqual(self.target.search("معطلة"), [])
        self.assertEqual(keep["state"], "active")

    def test_restore_does_not_change_state_of_existing_server_item(self):
        m = self.s.add("ذكرى موجودة")
        backup = self.s.export_data(OWNER)           # بحالة active
        self.s.set_item_state("memory", m["id"], "disabled", 1000.0)
        self.s.import_data(OWNER, backup)
        self.assertEqual(self.s.get(m["id"])["state"], "disabled")


# ------------------------------------------ F-2: علامات الحذف المحمولة
class T2_CarriedTombstones(_Base):
    def _payload_with_newer_tombstones(self, delete_fn):
        old = self.s.export_data(OWNER)
        delete_fn()
        payload = dict(old)
        payload["brain_index"] = self.s.export_data(OWNER)["brain_index"]
        return payload

    def test_all_three_kinds_stay_deleted_on_fresh_server(self):
        m = self.s.add("ذكرى ستُحذف")
        e = self.s.add_experience(OWNER, "تجربة ستُحذف", "محتوى")
        k = self.s.add_skill(OWNER, "مهارة ستُحذف", "وصف", "محتوى")
        payload = self._payload_with_newer_tombstones(lambda: (
            self.s.delete(m["id"], request_id="r1", shared_id="sh-m"),
            self.s.delete_experience(OWNER, e["id"], request_id="r2"),
            self.s.delete_skill(OWNER, k["id"], request_id="r3")))
        out = self.target.import_data(OWNER, payload)
        self.assertEqual(out.get("skipped_deleted"), 3)
        self.assertEqual(out.get("tombstones_imported"), 3)
        self.assertEqual(self.target.list(), [])
        self.assertEqual(self.target.list_experiences(OWNER), [])
        self.assertEqual(self.target.list_skills(OWNER), [])
        self.assertTrue(self.target.is_deleted("memory", m["id"]))
        self.assertTrue(self.target.is_shared_id_deleted("sh-m"))

    def test_tombstones_are_carried_on_in_the_next_backup(self):
        m = self.s.add("ذكرى ستُحذف")
        payload = self._payload_with_newer_tombstones(
            lambda: self.s.delete(m["id"], request_id="r1"))
        self.target.import_data(OWNER, payload)
        ids = [t["id"] for t in
               self.target.export_data(OWNER)["brain_index"]["tombstones"]]
        self.assertIn(m["id"], ids)

    def test_deleted_id_is_never_reused_on_restored_server(self):
        gone = self.s.add("ذكرى محذوفة")
        self.s.add("ذكرى باقية")
        payload = self._payload_with_newer_tombstones(
            lambda: self.s.delete(gone["id"]))
        self.target.import_data(OWNER, payload)
        fresh = self.target.add("ذكرى جديدة تماماً")
        self.assertGreater(fresh["id"], gone["id"])
        self.assertFalse(self.target.is_deleted("memory", fresh["id"]))

    def test_tombstone_never_deletes_or_marks_a_live_row(self):
        live = self.target.add("ذكرى حية في الخادم")
        payload = {"brain_index": {"tombstones": [
            {"kind": "memory", "id": live["id"], "permanent": True}]}}
        out = self.target.import_data(OWNER, payload)
        self.assertEqual(out.get("tombstones_skipped_live"), 1)
        self.assertNotIn("tombstones_imported", out)
        self.assertEqual(len(self.target.list()), 1)
        self.assertFalse(self.target.is_deleted("memory", live["id"]))

    def test_malformed_tombstones_are_ignored(self):
        payload = {"brain_index": {"tombstones": [
            "x", {"kind": "conversation", "id": 1}, {"kind": "memory", "id": True},
            {"kind": "memory", "id": -3}, {"kind": "memory", "id": "7"},
            {"kind": "memory", "id": 5, "sharedId": "bad id!", "requestId": 9}]}}
        out = self.target.import_data(OWNER, payload)
        self.assertEqual(out.get("tombstones_imported"), 1)   # الصحيح الوحيد (id=5)
        self.assertTrue(self.target.is_deleted("memory", 5))
        self.assertFalse(self.target.is_shared_id_deleted("bad id!"))
        # حمولة بلا فهرس أو بفهرس غير متاح لا تفشل
        self.assertEqual(self.target.import_data(OWNER, {"brain_index": {"available": False}})["memories"], 0)
        self.assertEqual(self.target.import_data(OWNER, {"brain_index": "x"})["memories"], 0)


# ------------------------------- F-3/F-4: هوية الاستعادة وإصدارات المهارة
class T3_RestoreIdentity(_Base):
    def test_ids_of_all_three_kinds_preserved(self):
        self.s.add("ذكرى أولى")
        m2 = self.s.add("ذكرى ثانية")
        self.s.add_experience(OWNER, "تجربة أولى", "محتوى أول")
        e2 = self.s.add_experience(OWNER, "تجربة ثانية", "محتوى ثان")
        self.s.add_skill(OWNER, "مهارة أولى", "", "أ")
        k2 = self.s.add_skill(OWNER, "مهارة ثانية", "", "ب")
        self.s.delete(1)
        self.s.delete_experience(OWNER, 1)
        self.s.delete_skill(OWNER, 1)
        out = self.target.import_data(OWNER, self.s.export_data(OWNER))
        self.assertNotIn("id_remapped", out)
        self.assertEqual(self.target.list()[0]["id"], m2["id"])
        self.assertEqual(self.target.list_experiences(OWNER)[0]["id"], e2["id"])
        self.assertEqual(self.target.list_skills(OWNER)[0]["id"], k2["id"])

    def test_id_collision_falls_back_to_new_id_without_overwriting(self):
        mine = self.target.add("ذكرى الخادم الحالية")          # id=1
        out = self.target.import_data(OWNER, {"memories": [
            {"id": mine["id"], "content": "ذكرى من النسخة الاحتياطية"}]})
        self.assertEqual(out["memories"], 1)
        self.assertEqual(out.get("id_remapped"), 1)
        by_content = {m["content"]: m["id"] for m in self.target.list()}
        self.assertEqual(by_content["ذكرى الخادم الحالية"], mine["id"])   # لم تُمسّ
        self.assertNotEqual(by_content["ذكرى من النسخة الاحتياطية"], mine["id"])

    def test_skill_versions_restored_with_original_numbers_and_text(self):
        self.s.add_skill(OWNER, "نشر التطبيق", "وصف", "الخطوة الأولى")
        k = self.s.add_skill(OWNER, "نشر التطبيق", "وصف", "الخطوة الأولى ثم الثانية")
        backup = self.s.export_data(OWNER)
        self.assertEqual([v["version"] for v in backup["skills"][0]["versions"]], [1, 2])
        out = self.target.import_data(OWNER, backup)
        self.assertEqual(out.get("skill_versions"), 2)
        sk = self.target.get_skill(OWNER, k["id"])
        self.assertEqual(sk["version"], 2)
        versions = self.target.export_data(OWNER)["skills"][0]["versions"]
        self.assertEqual([(v["version"], v["content"]) for v in versions],
                         [(1, "الخطوة الأولى"), (2, "الخطوة الأولى ثم الثانية")])

    def test_repeated_restore_adds_no_duplicate_versions(self):
        self.s.add_skill(OWNER, "مهارة", "", "أ")
        self.s.add_skill(OWNER, "مهارة", "", "ب")
        backup = self.s.export_data(OWNER)
        self.target.import_data(OWNER, backup)
        self.target.import_data(OWNER, backup)
        self.assertEqual(len(self.target.list_skills(OWNER)), 1)
        versions = self.target.export_data(OWNER)["skills"][0]["versions"]
        self.assertEqual([v["version"] for v in versions], [1, 2])

    def test_legacy_backup_without_versions_gets_one_initial_version(self):
        out = self.target.import_data(OWNER, {"skills": [
            {"id": 7, "name": "مهارة قديمة", "description": "", "content": "خطوة"}]})
        self.assertEqual(out["skills"], 1)
        sk = self.target.list_skills(OWNER)[0]
        self.assertEqual(sk["id"], 7)
        self.assertEqual(self.target.get_skill(OWNER, 7)["version"], 1)

    def test_secret_in_a_version_is_skipped_not_restored(self):
        out = self.target.import_data(OWNER, {"skills": [{
            "id": 3, "name": "مهارة", "description": "", "content": "ب",
            "versions": [
                {"version": 1, "name": "مهارة", "content": "api_key=abc"},
                {"version": 2, "name": "مهارة", "content": "ب"}]}]})
        self.assertEqual(out.get("skill_versions"), 1)
        versions = self.target.export_data(OWNER)["skills"][0]["versions"]
        self.assertEqual([v["version"] for v in versions], [2])

    def test_experience_to_conversation_link_and_metadata_preserved(self):
        conv = self.s.create_conversation(OWNER)
        self.s.add_conversation_message(OWNER, conv["id"], "user", "سؤال")
        e = self.s.add_experience(OWNER, "تجربة", "محتوى", category="verified",
                                  outcome="نجح", conversation_id=conv["id"])
        self.target.import_data(OWNER, self.s.export_data(OWNER))
        got = self.target.get_experience(OWNER, e["id"])
        self.assertEqual((got["category"], got["outcome"], got["conversation_id"]),
                         ("verified", "نجح", conv["id"]))


if __name__ == "__main__":
    unittest.main()
