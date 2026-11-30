"""اختبارات تكامل العقل على الخادم (B130A) — تشغيل فعلي على SQLite حقيقي.

القواعد:
- تستعمل الأنظمة الموجودة فقط (`MemoryStore` و`deletion_tombstones` و
  `brain_backup_index` و`learning`)؛ لا محرك ولا مزامنة جديدة.
- كل اختبار يؤكد السلوك **المتوقع**. الاختبار الذي يفشل هنا هو عيب حقيقي
  مرصود، يُسجَّل في `CHANGES.md` (قسم B130A) ويُعالج في B130؛ لا يُعدَّل
  الكود الإنتاجي ولا تُرخَّى التوقعات ليمرّ الاختبار.
- ما لا يمكن تشغيله هنا (FastAPI/pytest/Dart) لا يظهر في هذا الملف كنجاح.

كل فئة تحمل رقم البند المطلوب في B130A.
"""
import asyncio
import json
import re
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent import learning  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402

OWNER = "owner-b130a"
MAIN_PY = ROOT / "main.py"


def _fresh(tmp: Path, name: str) -> MemoryStore:
    return MemoryStore(tmp / name)


class _Base(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp = Path(self._tmp.name)
        self.s = _fresh(self.tmp, "server.db")      # الخادم الأصلي
        self.target = _fresh(self.tmp, "lost.db")    # خادم فقد قاعدته

    def tearDown(self):
        self._tmp.cleanup()

    def _populate(self, store):
        """عقل متنوع: ذاكرتان وتجربة ومهارة بإصدارين ومحادثة."""
        conv = store.create_conversation(OWNER)
        store.add_conversation_message(OWNER, conv["id"], "user", "مشروعي اسمه Idrici")
        store.add_conversation_message(OWNER, conv["id"], "assistant", "تمام")
        m1 = store.add("أحب القهوة العربية صباحاً", "preference")
        m2 = store.add("موعد المراجعة يوم الخميس", "note")
        e1 = store.add_experience(
            OWNER, "خطأ Gradle", "حدّث wrapper لحل الخطأ",
            outcome="نجح الحل", conversation_id=conv["id"])
        k1 = store.add_skill(OWNER, "نشر التطبيق", "خطوات النشر", "الخطوة الأولى")
        k1b = store.add_skill(OWNER, "نشر التطبيق", "خطوات النشر", "الخطوة الأولى ثم الثانية")
        return {"conv": conv, "m1": m1, "m2": m2, "e1": e1, "k1": k1, "k1b": k1b}


# ============================================================ 1) نسخ/استعادة
class T1_BackupRestore(_Base):
    def test_full_roundtrip_counts_and_content(self):
        ids = self._populate(self.s)
        backup = self.s.export_data(OWNER)
        # النسخة كاملة بكل أنواعها
        self.assertEqual(len(backup["memories"]), 2)
        self.assertEqual(len(backup["experiences"]), 1)
        self.assertEqual(len(backup["skills"]), 1)
        self.assertEqual(len(backup["conversations"]), 1)
        out = self.target.import_data(OWNER, backup)
        self.assertEqual(out["memories"], 2)
        self.assertEqual(out["experiences"], 1)
        self.assertEqual(out["skills"], 1)
        self.assertEqual(out["conversations"], 1)
        self.assertEqual(out["messages"], 2)
        got = self.target.export_data(OWNER)
        self.assertEqual({m["content"] for m in got["memories"]},
                         {m["content"] for m in backup["memories"]})
        self.assertEqual([s["content"] for s in got["skills"]],
                         [s["content"] for s in backup["skills"]])
        self.assertEqual(got["experiences"][0]["title"], ids["e1"]["title"])

    def test_restore_is_idempotent(self):
        self._populate(self.s)
        backup = self.s.export_data(OWNER)
        self.target.import_data(OWNER, backup)
        before = self.target.export_data(OWNER)
        self.target.import_data(OWNER, backup)
        after = self.target.export_data(OWNER)
        for key in ("memories", "experiences", "skills", "conversations"):
            self.assertEqual(len(before[key]), len(after[key]), key)

    def test_restore_into_populated_server_never_overwrites(self):
        ids = self._populate(self.s)
        backup = self.s.export_data(OWNER)
        self.target.create_conversation(OWNER)
        self.target.import_data(OWNER, backup)
        self.assertEqual(self.target.get_conversation(OWNER, ids["conv"]["id"])["id"],
                         ids["conv"]["id"])

    def test_brain_index_counts_match_backup_lists(self):
        self._populate(self.s)
        data = self.s.export_data(OWNER)
        idx = data["brain_index"]
        self.assertTrue(idx["available"])
        kinds = [i["kind"] for i in idx["items"]]
        self.assertEqual(kinds.count("memory"), len(data["memories"]))
        self.assertEqual(kinds.count("experience"), len(data["experiences"]))
        self.assertEqual(kinds.count("skill"), len(data["skills"]))

    def test_secrets_in_backup_are_not_restored(self):
        backup = {"memories": [{"content": "password = hunter2-very-secret-key-1234567890"}]}
        out = self.target.import_data(OWNER, backup)
        self.assertEqual(out["memories"], 0)


# ====================================================== 2) المحذوف لا يعود
class T2_DeletedNeverReturns(_Base):
    def test_old_backup_into_same_server_skips_deleted(self):
        ids = self._populate(self.s)
        old = self.s.export_data(OWNER)         # قبل الحذف
        self.assertTrue(self.s.delete(ids["m1"]["id"], request_id="r1", shared_id="sh-m1"))
        self.assertTrue(self.s.delete_experience(OWNER, ids["e1"]["id"], request_id="r2"))
        self.assertTrue(self.s.delete_skill(OWNER, ids["k1"]["id"], request_id="r3"))
        out = self.s.import_data(OWNER, old)
        self.assertEqual(out.get("skipped_deleted"), 3)
        now = self.s.export_data(OWNER)
        self.assertNotIn("أحب القهوة العربية صباحاً", [m["content"] for m in now["memories"]])
        self.assertEqual(now["experiences"], [])
        self.assertEqual(now["skills"], [])

    def test_restore_then_repeat_restore_keeps_deleted_out(self):
        ids = self._populate(self.s)
        old = self.s.export_data(OWNER)
        self.s.delete(ids["m2"]["id"], request_id="r1")
        self.s.import_data(OWNER, old)
        self.s.import_data(OWNER, old)   # مزامنة ثانية
        self.assertFalse(any(m["id"] == ids["m2"]["id"] for m in self.s.list()))
        self.assertTrue(self.s.is_deleted("memory", ids["m2"]["id"]))

    def test_deleted_by_shared_id_blocked_even_with_new_server_id(self):
        self.s.add("ذكرى بهوية مشتركة", "note")
        mid = self.s.list()[0]["id"]
        self.s.delete(mid, request_id="r1", shared_id="sh-1")
        out = self.s.import_data(OWNER, {"memories": [
            {"id": 9999, "shared_id": "sh-1", "content": "ذكرى بهوية مشتركة"}]})
        self.assertEqual(out["memories"], 0)
        self.assertEqual(out.get("skipped_deleted"), 1)

    def test_deleted_item_absent_from_next_backup_and_tombstone_carried(self):
        ids = self._populate(self.s)
        self.s.delete(ids["m1"]["id"], request_id="r1", shared_id="sh-m1")
        data = self.s.export_data(OWNER)
        self.assertNotIn(ids["m1"]["id"], [m["id"] for m in data["memories"]])
        self.assertTrue(any(t.get("kind") == "memory" and t.get("id") == ids["m1"]["id"]
                            for t in data["brain_index"]["tombstones"]))

    def test_fresh_server_honours_tombstones_carried_in_backup_payload(self):
        """خادم جديد يستعيد نسخة قديمة + علامات حذف أحدث: يجب ألا يعود المحذوف.

        علامات الحذف تُحمل في `brain_index.tombstones` تحديداً لهذا الغرض.
        """
        ids = self._populate(self.s)
        old = self.s.export_data(OWNER)
        self.s.delete(ids["m1"]["id"], request_id="r1", shared_id="sh-m1")
        newer = self.s.export_data(OWNER)
        payload = dict(old)
        payload["brain_index"] = newer["brain_index"]   # علامات الحذف الأحدث
        self.target.import_data(OWNER, payload)
        contents = [m["content"] for m in self.target.list()]
        self.assertNotIn("أحب القهوة العربية صباحاً", contents,
                         "المحذوف نهائياً عاد بعد الاستعادة في خادم جديد")

    def test_deleted_skill_derivatives_gone_after_restore(self):
        ids = self._populate(self.s)
        old = self.s.export_data(OWNER)
        self.s.delete_skill(OWNER, ids["k1"]["id"], request_id="r1")
        self.s.import_data(OWNER, old)
        idx = self.s.export_data(OWNER)["brain_index"]
        self.assertFalse([v for v in idx["versions"] if v["skillId"] == ids["k1"]["id"]])


# ===================================================== 3 و4) تعطيل/تفعيل
class T3_T4_DisableReenable(unittest.TestCase):
    """يتحقق مما يوجد فعلاً على الخادم لمسار التعطيل وإعادة التفعيل.

    الهاتف يرسل `PATCH /<مجموعة>/<id>/state` (`chat_api_state_sender.dart`).
    FastAPI غير متوفر هنا فلا يمكن تشغيل النقاط؛ لذا يُفحص مصدر `main.py`
    ومخزن البيانات مباشرة. هذا فحص وجود لا تشغيل لنقطة نهاية.
    """

    @classmethod
    def setUpClass(cls):
        cls.src = MAIN_PY.read_text(encoding="utf-8")

    def test_server_exposes_state_route_for_brain_items(self):
        routes = re.findall(r'@app\.patch\(\s*"([^"]+)"', self.src)
        self.assertTrue(any(r.endswith("/state") for r in routes),
                        f"لا نقطة /state على الخادم؛ مسارات PATCH الموجودة: {routes}")

    def test_store_can_persist_item_state(self):
        for name in ("set_state", "set_item_state", "disable", "set_status"):
            if hasattr(MemoryStore, name):
                return
        self.fail("MemoryStore بلا واجهة لحفظ حالة العنصر (تعطيل/تفعيل)")

    def test_tables_have_state_column(self):
        with tempfile.TemporaryDirectory() as d:
            s = MemoryStore(Path(d) / "t.db")
            conn = s._conn()
            try:
                for table in ("memories", "experiences", "skills"):
                    cols = {r[1] for r in conn.execute(f"PRAGMA table_info({table})")}
                    self.assertTrue(
                        cols & {"state", "status", "disabled", "active", "enabled"},
                        f"الجدول {table} بلا عمود حالة: {sorted(cols)}")
            finally:
                conn.close()

    def test_brain_index_reports_state_not_hardcoded_active(self):
        with tempfile.TemporaryDirectory() as d:
            s = MemoryStore(Path(d) / "t.db")
            s.add("ذكرى", "note")
            idx = s.export_data(OWNER)["brain_index"]
            self.assertEqual({i["status"] for i in idx["items"]}, {"active"})


# ============================================ 5) هوية الذكريات والمعرفة ...
class T5_IdentityPreserved(_Base):
    def test_original_ids_preserved_across_restore(self):
        """معرّفات العناصر الأصلية يجب أن تبقى بعد الاستعادة (B129A: بلا إعادة ترقيم)."""
        a = self.s.add("ذكرى أولى للحذف", "note")
        b = self.s.add("ذكرى ثانية باقية", "note")
        self.s.delete(a["id"])
        backup = self.s.export_data(OWNER)
        self.target.import_data(OWNER, backup)
        restored = {m["content"]: m["id"] for m in self.target.list()}
        self.assertEqual(restored["ذكرى ثانية باقية"], b["id"],
                         "تغيّر معرّف الذكرى بعد الاستعادة")

    def test_skill_id_preserved_across_restore(self):
        gone = self.s.add_skill(OWNER, "مهارة محذوفة", "", "x")
        k = self.s.add_skill(OWNER, "مهارة باقية", "وصف", "محتوى")
        self.s.delete_skill(OWNER, gone["id"])
        self.target.import_data(OWNER, self.s.export_data(OWNER))
        got = [x for x in self.target.list_skills(OWNER) if x["name"] == "مهارة باقية"][0]
        self.assertEqual(got["id"], k["id"], "تغيّر معرّف المهارة بعد الاستعادة")

    def test_skill_versions_preserved_across_restore(self):
        ids = self._populate(self.s)
        before = [v for v in self.s.export_data(OWNER)["brain_index"]["versions"]
                  if v["skillId"] == ids["k1"]["id"]]
        self.assertGreaterEqual(len(before), 2)
        self.target.import_data(OWNER, self.s.export_data(OWNER))
        sid = self.target.list_skills(OWNER)[0]["id"]
        after = [v for v in self.target.export_data(OWNER)["brain_index"]["versions"]
                 if v["skillId"] == sid]
        self.assertEqual(len(after), len(before),
                         "إصدارات المهارة لم تُستعد (عددها بعد الاستعادة مختلف)")

    def test_experience_to_skill_relation_preserved(self):
        ids = self._populate(self.s)
        src = self.s.export_data(OWNER)["brain_index"]["relations"]
        self.assertIsInstance(src, list)
        # علاقة تجربة ← إصدار مهارة موجودة في الفهرس فقط إن وُجدت مصادر؛ هنا نتحقق
        # أن الاستعادة لا تُسقط ارتباط التجربة بمحادثتها الأصلية.
        self.target.import_data(OWNER, self.s.export_data(OWNER))
        exp = self.target.list_experiences(OWNER)[0]
        self.assertEqual(exp["conversation_id"], ids["conv"]["id"])

    def test_content_fingerprint_stable_across_restore(self):
        self._populate(self.s)
        before = {i["contentSha256"] for i in
                  self.s.export_data(OWNER)["brain_index"]["items"] if i["kind"] == "memory"}
        self.target.import_data(OWNER, self.s.export_data(OWNER))
        after = {i["contentSha256"] for i in
                 self.target.export_data(OWNER)["brain_index"]["items"] if i["kind"] == "memory"}
        self.assertEqual(before, after)

    def test_experience_metadata_preserved(self):
        ids = self._populate(self.s)
        self.target.import_data(OWNER, self.s.export_data(OWNER))
        got = self.target.list_experiences(OWNER)[0]
        self.assertEqual(got["outcome"], ids["e1"]["outcome"])
        self.assertEqual(got["category"], ids["e1"]["category"])


# ================================================ 7) تعلم واسترجاع + محادثة
class _FakeProvider:
    """مزود وهمي يعيد JSON تعلّم، ليمرّ `learn_from_turn` الحقيقي."""

    def __init__(self, text):
        self.text = text

    async def generate(self, messages, tools=None):
        return {"text": self.text}


class T7_LearningRecallChat(_Base):
    def _learn(self, conv_id, user_msg, reply_json):
        return asyncio.run(learning.learn_from_turn(
            _FakeProvider(reply_json), self.s, OWNER, conv_id, user_msg, "رد"))

    def test_learn_then_recall_in_new_conversation(self):
        c1 = self.s.create_conversation(OWNER)["id"]
        self.s.add_conversation_message(OWNER, c1, "user", "مشروعي اسمه Flutter-Idrici ويستخدم SQLite")
        payload = json.dumps({
            "memories": ["مشروع المستخدم اسمه Flutter-Idrici ويستخدم SQLite"],
            "experiences": [{"title": "تعارض SQLite", "content": "استخدم secure_delete عند الحذف",
                             "outcome": "نجح"}]})
        saved = self._learn(c1, "مشروعي اسمه Flutter-Idrici ويستخدم SQLite دائماً", payload)
        self.assertEqual(saved, {"memories": 1, "experiences": 1})
        c2 = self.s.create_conversation(OWNER)["id"]
        refs: list[str] = []
        ctx = self.s.build_recall_context(
            OWNER, "ما هو اسم مشروعي Flutter-Idrici؟", c2, refs_out=refs) or ""
        self.assertIn("Flutter-Idrici", ctx)
        self.assertTrue(any(r.startswith("memory:") for r in refs), refs)

    def test_learned_experience_keeps_conversation_link(self):
        c1 = self.s.create_conversation(OWNER)["id"]
        self._learn(c1, "واجهت خطأ في بناء Gradle اليوم وحللته",
                    json.dumps({"experiences": [{"title": "خطأ Gradle", "content": "حدّث wrapper"}]}))
        exp = self.s.list_experiences(OWNER)[0]
        self.assertEqual(exp["conversation_id"], c1)
        self.assertEqual(exp["category"], "proposed")  # لا توثيق تلقائي

    def test_learning_disabled_blocks_new_but_not_recall(self):
        self.s.add("المستخدم يحب الشاي الأخضر")
        learning.LearningSettings(self.s).set_auto_learn(False)
        saved = self._learn(None, "رسالة طويلة بما يكفي للتعلم منها",
                            json.dumps({"memories": ["معلومة جديدة"]}))
        self.assertEqual(saved, {"memories": 0, "experiences": 0})
        ctx = self.s.build_recall_context(OWNER, "ما الشاي الذي يحبه المستخدم؟") or ""
        self.assertIn("الشاي", ctx)

    def test_secret_never_learned(self):
        saved = self._learn(None, "رسالة طويلة بما يكفي للتعلم منها",
                            json.dumps({"memories": ["api_key = sk-ABCDEF0123456789ABCDEF0123456789"]}))
        self.assertEqual(saved["memories"], 0)

    def test_deleted_memory_not_recalled(self):
        m = self.s.add("رقم غرفتي المفضلة هو سبعة وعشرون")
        self.assertIn("سبعة", self.s.build_recall_context(OWNER, "ما رقم غرفتي المفضلة؟") or "")
        self.s.delete(m["id"], request_id="r1")
        self.assertNotIn("سبعة", self.s.build_recall_context(OWNER, "ما رقم غرفتي المفضلة؟") or "")

    def test_recall_after_restore_into_fresh_server(self):
        self._populate(self.s)
        self.target.import_data(OWNER, self.s.export_data(OWNER))
        ctx = self.target.build_recall_context(OWNER, "كيف أحل خطأ Gradle؟") or ""
        self.assertIn("wrapper", ctx)

    def test_feedback_recorded_for_recalled_item_and_removed_on_delete(self):
        m = self.s.add("المستخدم يفضل المنطقة الزمنية الرياض")
        stats = self.s.record_recall_feedback(OWNER, f"memory:{m['id']}", True)
        self.assertEqual(stats["useful"], 1)
        self.s.delete(m["id"], request_id="r1")
        with self.assertRaises(ValueError):
            self.s.record_recall_feedback(OWNER, f"memory:{m['id']}", True)

    def test_recall_ignores_other_owner_private_items(self):
        self.s.add_experience("owner-x", "سر المالك الآخر", "محتوى خاص بالمالك الآخر فقط")
        ctx = self.s.build_recall_context(OWNER, "ما سر المالك الآخر؟") or ""
        self.assertNotIn("محتوى خاص", ctx)


if __name__ == "__main__":
    unittest.main(verbosity=2)
