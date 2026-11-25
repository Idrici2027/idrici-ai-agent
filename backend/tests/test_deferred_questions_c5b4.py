"""C5B4 — استقبال الأسئلة المؤجلة من الهاتف على الخادم.

اختبارات `unittest` على `MemoryStore` الحقيقي (SQLite مؤقت)، لا تحتاج fastapi
ولا pytest، ويلتقطها pytest أيضاً:
    cd backend && python -m unittest tests.test_deferred_questions_c5b4
نقطتا `main.py` (`POST /deferred-questions/sync` و`GET /deferred-questions`)
رقيقتان وتمرّران إلى الدالتين المُختبَرتين هنا؛ لم تُشغَّلا بلا fastapi.
"""
import os
import sqlite3
import tempfile
import unittest

from app.agent import deferred_questions as dq
from app.agent.memory import MemoryStore


def _item(i=1, **kw):
    base = {
        "id": f"dq-{i:016x}",
        "status": "deferred",
        "isKnowledge": False,
        "question": f"ما هي عاصمة الدولة {i}؟",
        "conversationId": "c-1",
        "reason": "noLocalMatch",
        "reasonText": "لا يوجد في العقل المحلي عنصر ذو صلة بالسؤال.",
        "terms": ["عاصمه", f"دوله{i}"],
        "omitted": {"weakMatch": 0},
        "retrievalSkip": None,
        "recent": [{"role": "user", "text": "مرحبا"},
                   {"role": "assistant", "text": "أهلاً"}],
        "serverOutcome": "unreachable",
        "createdAt": "2026-11-20T10:00:00Z",
        "lastSeenAt": "2026-11-20T10:00:00Z",
        "seenCount": 1,
    }
    base.update(kw)
    return base


class DeferredQuestionsServerTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.store = MemoryStore(os.path.join(self.dir.name, "t.db"))

    def tearDown(self):
        self.dir.cleanup()

    def _rows(self, owner="o"):
        return self.store.list_deferred_questions(owner, 200)

    def _raw(self, sql, args=()):
        conn = sqlite3.connect(self.store.path)
        try:
            return conn.execute(sql, args).fetchall()
        finally:
            conn.close()

    # ---------------------------------------------------------- الحفظ بالهوية
    def test_accepts_and_keeps_id_context_and_reason(self):
        it = _item(1)
        r = self.store.sync_deferred_questions("o", [it])
        self.assertEqual(r["accepted"], 1)
        self.assertEqual(r["results"][it["id"]], {"result": "accepted"})
        (row,) = self._rows()
        self.assertEqual(row["id"], it["id"])
        self.assertEqual(row["question"], it["question"])
        self.assertEqual(row["conversationId"], "c-1")
        self.assertEqual(row["reason"], "noLocalMatch")
        self.assertEqual(row["reasonText"], it["reasonText"])
        self.assertEqual(row["terms"], it["terms"])
        self.assertEqual(row["recent"], it["recent"])
        self.assertEqual(row["serverOutcome"], "unreachable")

    def test_resend_is_duplicate_not_new_row(self):
        it = _item(1)
        self.store.sync_deferred_questions("o", [it])
        r = self.store.sync_deferred_questions("o", [it])
        self.assertEqual(r["duplicates"], 1)
        self.assertEqual(r["accepted"], 0)
        self.assertEqual(len(self._rows()), 1)

    def test_resend_merges_counter_but_never_regresses(self):
        self.store.sync_deferred_questions("o", [_item(1, seenCount=3)])
        self.store.sync_deferred_questions("o", [_item(1, seenCount=1)])
        self.assertEqual(self._rows()[0]["seenCount"], 3)
        self.store.sync_deferred_questions(
            "o", [_item(1, seenCount=5, lastSeenAt="2026-11-22T10:00:00Z",
                        recent=[{"role": "user", "text": "جديد"}])])
        row = self._rows()[0]
        self.assertEqual(row["seenCount"], 5)
        self.assertEqual(row["recent"], [{"role": "user", "text": "جديد"}])
        self.assertEqual(len(self._rows()), 1)

    def test_first_question_text_and_created_never_change(self):
        first = _item(1)
        self.store.sync_deferred_questions("o", [first])
        before = self._rows()[0]
        self.store.sync_deferred_questions(
            "o", [_item(1, question="نص مختلف تماماً؟", seenCount=2,
                        createdAt="2030-01-01T00:00:00Z")])
        after = self._rows()[0]
        self.assertEqual(after["question"], before["question"])
        self.assertEqual(after["createdAt"], before["createdAt"])

    def test_same_text_different_ids_are_not_merged(self):
        a = _item(1)
        b = _item(2, question=a["question"], terms=a["terms"])
        self.store.sync_deferred_questions("o", [a, b])
        self.assertEqual(len(self._rows()), 2)

    def test_duplicate_inside_one_batch_is_stored_once(self):
        it = _item(1)
        r = self.store.sync_deferred_questions("o", [it, dict(it)])
        self.assertEqual((r["accepted"], r["duplicates"]), (1, 1))
        self.assertEqual(len(self._rows()), 1)

    # --------------------------------------------- ليست معرفة ولا إجابة أبداً
    def test_answer_and_knowledge_flags_are_ignored(self):
        it = _item(1, answer="باريس", isKnowledge=True, status="answered")
        self.store.sync_deferred_questions("o", [it])
        (row,) = self._rows()
        self.assertEqual(row["status"], "deferred")
        self.assertFalse(row["isKnowledge"])
        self.assertNotIn("answer", row)
        cols = [c[1] for c in self._raw("PRAGMA table_info(deferred_questions)")]
        self.assertNotIn("answer", cols)
        self.assertFalse([c for c in cols if "answer" in c])
        flat = repr(self._raw("SELECT * FROM deferred_questions"))
        self.assertNotIn("باريس", flat)

    def test_status_is_locked_to_deferred_by_the_database(self):
        self.store.sync_deferred_questions("o", [_item(1)])
        conn = sqlite3.connect(self.store.path)
        try:
            with self.assertRaises(sqlite3.IntegrityError):
                conn.execute("UPDATE deferred_questions SET status='answered'")
        finally:
            conn.close()

    def test_never_written_to_brain_tables_nor_exported(self):
        before = self.store.export_data("o")
        self.store.sync_deferred_questions("o", [_item(1), _item(2)])
        after = self.store.export_data("o")
        for key in ("memories", "experiences", "skills"):
            self.assertEqual(before.get(key), after.get(key), key)
        self.assertNotIn("deferred", repr(after).lower())
        self.assertNotIn("عاصمة الدولة", repr(after))
        self.assertEqual(self._raw("SELECT COUNT(*) FROM memories")[0][0], 0)

    # ------------------------------------------------------------- التحقق
    def test_secret_question_rejected_others_still_saved(self):
        secret = _item(1, question="كلمة المرور password: hunter2 ما هي؟")
        ok = _item(2)
        r = self.store.sync_deferred_questions("o", [secret, ok])
        self.assertEqual(r["results"][secret["id"]],
                         {"result": "rejected", "reason": "secret"})
        self.assertEqual(r["results"][ok["id"]], {"result": "accepted"})
        self.assertEqual([x["id"] for x in self._rows()], [ok["id"]])

    def test_secret_context_turn_is_dropped_not_stored(self):
        it = _item(1, recent=[
            {"role": "user", "text": "my password: hunter2"},
            {"role": "user", "text": "سؤال عادي"}])
        self.store.sync_deferred_questions("o", [it])
        self.assertEqual(self._rows()[0]["recent"],
                         [{"role": "user", "text": "سؤال عادي"}])

    def test_invalid_id_and_empty_question_rejected(self):
        r = self.store.sync_deferred_questions("o", [
            _item(1, id="bad id/with space"), _item(2, id=5),
            _item(3, question="   "), "not-a-dict", _item(4)])
        self.assertEqual(r["accepted"], 1)
        self.assertEqual(r["rejected"], 4)
        self.assertEqual(len(self._rows()), 1)

    def test_batch_and_item_size_limits(self):
        with self.assertRaises(ValueError):
            self.store.sync_deferred_questions(
                "o", [_item(i) for i in range(dq.MAX_BATCH + 1)])
        with self.assertRaises(ValueError):
            self.store.sync_deferred_questions("o", {"id": "x"})
        self.store.sync_deferred_questions(
            "o", [_item(1, question="س" * 2000,
                        recent=[{"role": "user", "text": "ص" * 900}] * 9)])
        row = self._rows()[0]
        self.assertLessEqual(len(row["question"]), dq.MAX_QUESTION_CHARS)
        self.assertLessEqual(len(row["recent"]), dq.MAX_CONTEXT_TURNS)
        for t in row["recent"]:
            self.assertLessEqual(len(t["text"]), dq.MAX_CONTEXT_CHARS)

    def test_per_owner_cap_rejects_new_but_keeps_old(self):
        old = dq.MAX_PER_OWNER
        dq.MAX_PER_OWNER = 3
        try:
            self.store.sync_deferred_questions(
                "o", [_item(i) for i in range(1, 4)])
            r = self.store.sync_deferred_questions(
                "o", [_item(1, seenCount=2), _item(9)])
        finally:
            dq.MAX_PER_OWNER = old
        self.assertEqual(r["results"][_item(1)["id"]]["result"], "duplicate")
        self.assertEqual(r["results"][_item(9)["id"]],
                         {"result": "rejected", "reason": "limit"})
        self.assertEqual(len(self._rows()), 3)

    def test_owner_isolation(self):
        it = _item(1)
        self.store.sync_deferred_questions("a", [it])
        r = self.store.sync_deferred_questions("b", [it])
        self.assertEqual(r["accepted"], 1)
        self.assertEqual(len(self._rows("a")), 1)
        self.assertEqual(len(self._rows("b")), 1)
        self.assertEqual(self._rows("zzz"), [])

    def test_bad_times_and_counts_do_not_break(self):
        it = _item(1, createdAt="garbage", lastSeenAt=None, seenCount="x")
        r = self.store.sync_deferred_questions("o", [it])
        self.assertEqual(r["accepted"], 1)
        self.assertEqual(self._rows()[0]["seenCount"], 1)

    # ------------------------------------------------ ترحيل/إعادة فتح القاعدة
    def test_reopen_store_keeps_rows_and_ensure_is_idempotent(self):
        self.store.sync_deferred_questions("o", [_item(1)])
        again = MemoryStore(self.store.path)
        again2 = MemoryStore(self.store.path)
        self.assertEqual(len(again.list_deferred_questions("o")), 1)
        self.assertEqual(len(again2.list_deferred_questions("o")), 1)


if __name__ == "__main__":
    unittest.main()
