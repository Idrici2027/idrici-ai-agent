"""اختبارات طابور المهام المؤجلة (B112)."""
import sqlite3
import sys
import tempfile
import threading
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent import offline_queue as oq  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.offline_queue import DeferredTaskQueue  # noqa: E402

OWNER = "owner-1"
API = {"route": "api", "needs_provider": True, "summary": "تحتاج API"}


class QueueTestCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name) / "q.db"
        self.store = MemoryStore(self.path)
        self.q = DeferredTaskQueue(self.store)

    def add(self, text="ابحث عن أخبار الطقس", **kw):
        kw.setdefault("classification", API)
        return self.q.enqueue(OWNER, text, **kw)


class TestStorage(QueueTestCase):
    def test_saves_all_fields(self):
        r = self.add(bindings={"city": "الجزائر"}, priority=70,
                     subtasks=[{"goal": "أ"}])
        self.assertFalse(r["duplicate"])
        self.assertEqual(r["status"], "pending")
        self.assertEqual(r["priority"], 70)
        self.assertEqual(r["route"], "api")
        self.assertEqual(r["attempts"], 0)
        self.assertEqual(r["bindings"], {"city": "الجزائر"})
        self.assertEqual(r["subtasks"], [{"goal": "أ"}])
        self.assertEqual(len(r["id"]), 32)
        self.assertGreater(r["created"], 0)

    def test_unique_ids(self):
        a, b = self.add("مهمة أ"), self.add("مهمة ب")
        self.assertNotEqual(a["id"], b["id"])

    def test_default_priority_and_unknown_route(self):
        r = self.q.enqueue(OWNER, "مهمة بلا تصنيف")
        self.assertEqual(r["priority"], 50)
        self.assertEqual(r["route"], "unknown")

    def test_persists_after_restart(self):
        r = self.add(priority=80)
        self.q.transition(OWNER, r["id"], "processing")
        store2 = MemoryStore(self.path)  # محاكاة إعادة تشغيل التطبيق
        q2 = DeferredTaskQueue(store2)
        got = q2.get(OWNER, r["id"])
        self.assertEqual(got["task"], r["task"])
        self.assertEqual(got["status"], "processing")
        self.assertEqual(got["priority"], 80)
        self.assertEqual(got["created"], r["created"])
        self.assertEqual(q2.recover_interrupted(OWNER), 1)
        self.assertEqual(q2.get(OWNER, r["id"])["status"], "pending")

    def test_same_database_file_as_memory(self):
        self.store.add("ذكرى عادية")
        self.add()
        with sqlite3.connect(self.path) as c:
            tables = {x[0] for x in c.execute(
                "SELECT name FROM sqlite_master WHERE type='table'")}
        self.assertIn("deferred_tasks", tables)
        self.assertIn("memories", tables)

    def test_memory_unaffected(self):
        self.store.add("ذكرى عادية")
        before = self.store.list()
        self.add()
        self.assertEqual(self.store.list(), before)

    def test_old_store_gets_table(self):
        with sqlite3.connect(self.path) as c:
            c.execute("DROP TABLE deferred_tasks")
        q = DeferredTaskQueue(MemoryStore(self.path))
        self.assertFalse(q.enqueue(OWNER, "مهمة")["duplicate"])

    def test_owner_isolation(self):
        r = self.add()
        self.assertIsNone(self.q.get("owner-2", r["id"]))
        self.assertEqual(self.q.list("owner-2"), [])
        with self.assertRaises(KeyError):
            self.q.cancel("owner-2", r["id"])

    def test_local_classification_rejected(self):
        with self.assertRaises(ValueError):
            self.q.enqueue(OWNER, "مهمة محلية",
                           classification={"route": "local"})

    def test_mixed_classification_accepted(self):
        r = self.q.enqueue(OWNER, "مختلطة", classification={"route": "mixed"})
        self.assertEqual(r["route"], "mixed")

    def test_validation(self):
        for bad in ("", "   ", None):
            with self.assertRaises(ValueError):
                self.q.enqueue(OWNER, bad)
        with self.assertRaises(ValueError):
            self.q.enqueue(OWNER, "ط" * (oq.MAX_TASK_CHARS + 1))
        for p in (-1, 101, "5", True, 1.5):
            with self.assertRaises(ValueError):
                self.add(priority=p)
        with self.assertRaises(ValueError):
            self.q.enqueue(OWNER, "x", bindings=[1])
        with self.assertRaises(ValueError):
            self.q.enqueue(OWNER, "x", bindings={"a": object()})
        with self.assertRaises(ValueError):
            self.q.enqueue(OWNER, "x", bindings={"a": "ب" * 9000})
        with self.assertRaises(ValueError):
            self.q.enqueue("", "x")


class TestSecrets(QueueTestCase):
    def count(self):
        with sqlite3.connect(self.path) as c:
            return c.execute("SELECT COUNT(*) FROM deferred_tasks").fetchone()[0]

    def test_secret_in_task_rejected(self):
        for text in ("استخدم الرمز gsk_abcdefghijklmnopqrstuvwxyz123456",
                     "my password is hunter2 please log in",
                     "كلمة المرور هي 12345 للدخول"):
            with self.assertRaises(ValueError):
                self.q.enqueue(OWNER, text)
        self.assertEqual(self.count(), 0)

    def test_secret_in_bindings_rejected(self):
        for b in ({"api_key": "x"}, {"password": "p"},
                  {"a": {"b": ["ghp_" + "a" * 36]}},
                  {"note": "sk-" + "b" * 30}):
            with self.assertRaises(ValueError):
                self.q.enqueue(OWNER, "مهمة", bindings=b)
        with self.assertRaises(ValueError):
            self.q.enqueue(OWNER, "مهمة", subtasks=[{"goal": "token=abc123"}])
        self.assertEqual(self.count(), 0)

    def test_secret_in_request_id_rejected(self):
        with self.assertRaises(ValueError):
            self.q.enqueue(OWNER, "مهمة", request_id="sk-" + "c" * 30)

    def test_error_text_sanitized(self):
        r = self.add()
        self.q.transition(OWNER, r["id"], "processing")
        out = self.q.transition(
            OWNER, r["id"], "failed",
            error="فشل مع Authorization key=sk-" + "d" * 30)
        self.assertNotIn("sk-" + "d" * 30, out["last_error"])
        with sqlite3.connect(self.path) as c:
            raw = c.execute("SELECT last_error FROM deferred_tasks"
                            ).fetchone()[0]
        self.assertNotIn("sk-" + "d" * 30, raw)

    def test_no_secret_in_raw_row(self):
        self.add(bindings={"city": "وهران"})
        with sqlite3.connect(self.path) as c:
            dump = " ".join(str(v) for row in c.execute(
                "SELECT * FROM deferred_tasks") for v in row)
        self.assertNotIn("sk-", dump)


class TestDedup(QueueTestCase):
    def test_same_request_id_one_record(self):
        a = self.add(request_id="req-1")
        b = self.add(request_id="req-1")
        self.assertTrue(b["duplicate"])
        self.assertEqual(a["id"], b["id"])
        self.assertEqual(len(self.q.list(OWNER)), 1)

    def test_request_id_dedup_survives_terminal_states(self):
        a = self.add(request_id="req-1")
        self.q.cancel(OWNER, a["id"])
        b = self.add(request_id="req-1")
        self.assertTrue(b["duplicate"])
        self.assertEqual(b["status"], "cancelled")
        self.assertEqual(len(self.q.list(OWNER)), 1)

    def test_request_id_reuse_with_other_content_rejected(self):
        self.add("مهمة أ", request_id="req-1")
        with self.assertRaises(ValueError):
            self.add("مهمة ب", request_id="req-1")

    def test_request_id_per_owner(self):
        self.add(request_id="req-1")
        r = self.q.enqueue("owner-2", "ابحث عن أخبار الطقس",
                           classification=API, request_id="req-1")
        self.assertFalse(r["duplicate"])

    def test_content_dedup_without_request_id(self):
        a = self.add("ابحث عن أخبار الطقس")
        b = self.add("  ابحث   عن أخبار الطقس ")  # مسافات مختلفة
        self.assertTrue(b["duplicate"])
        self.assertEqual(a["id"], b["id"])

    def test_different_bindings_not_duplicate(self):
        a = self.add(bindings={"city": "أ"})
        b = self.add(bindings={"city": "ب"})
        self.assertFalse(b["duplicate"])
        self.assertNotEqual(a["id"], b["id"])

    def test_content_dedup_while_processing(self):
        a = self.add()
        self.q.transition(OWNER, a["id"], "processing")
        self.assertTrue(self.add()["duplicate"])

    def test_new_request_after_completion(self):
        a = self.add()
        self.q.transition(OWNER, a["id"], "processing")
        self.q.transition(OWNER, a["id"], "completed")
        b = self.add()
        self.assertFalse(b["duplicate"])
        self.assertNotEqual(a["id"], b["id"])

    def test_retry_blocked_by_active_twin(self):
        a = self.add()
        self.q.transition(OWNER, a["id"], "processing")
        self.q.transition(OWNER, a["id"], "failed", error="x")
        self.add()  # طلب جديد مطابق نشط
        with self.assertRaises(ValueError):
            self.q.transition(OWNER, a["id"], "pending")
        self.assertEqual(self.q.get(OWNER, a["id"])["status"], "failed")

    def test_concurrent_enqueue_single_record(self):
        results, errors = [], []

        def work():
            try:
                results.append(DeferredTaskQueue(MemoryStore(self.path))
                               .enqueue(OWNER, "مهمة متزامنة",
                                        classification=API,
                                        request_id="same"))
            except Exception as exc:  # noqa: BLE001
                errors.append(exc)

        threads = [threading.Thread(target=work) for _ in range(8)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        self.assertEqual(errors, [])
        self.assertEqual(len({r["id"] for r in results}), 1)
        self.assertEqual(sum(not r["duplicate"] for r in results), 1)
        self.assertEqual(len(self.q.list(OWNER)), 1)


class TestStatusesAndRetrieval(QueueTestCase):
    def test_status_set(self):
        self.assertEqual(set(oq.STATUSES), {"pending", "processing",
                                            "completed", "failed",
                                            "cancelled"})

    def test_valid_lifecycle(self):
        r = self.add()
        p = self.q.transition(OWNER, r["id"], "processing")
        self.assertEqual(p["attempts"], 1)
        self.assertIsNotNone(p["started_at"])
        f = self.q.transition(OWNER, r["id"], "failed", error="انقطع الاتصال")
        self.assertEqual(f["last_error"], "انقطع الاتصال")
        self.assertIsNotNone(f["finished_at"])
        again = self.q.transition(OWNER, r["id"], "pending")
        self.assertIsNone(again["finished_at"])
        self.q.transition(OWNER, r["id"], "processing")
        done = self.q.transition(OWNER, r["id"], "completed")
        self.assertEqual(done["attempts"], 2)
        self.assertEqual(done["last_error"], "")

    def test_invalid_transitions(self):
        r = self.add()
        for bad in ("completed", "failed", "pending"):
            with self.assertRaises(ValueError):
                self.q.transition(OWNER, r["id"], bad)
        with self.assertRaises(ValueError):
            self.q.transition(OWNER, r["id"], "bogus")
        self.q.cancel(OWNER, r["id"])
        for nxt in oq.STATUSES:
            with self.assertRaises(ValueError):
                self.q.transition(OWNER, r["id"], nxt)

    def test_unknown_task(self):
        with self.assertRaises(KeyError):
            self.q.transition(OWNER, "nope", "processing")
        self.assertIsNone(self.q.get(OWNER, "nope"))

    def test_ordering_priority_then_age(self):
        a = self.add("منخفضة", priority=10)
        b = self.add("عالية قديمة", priority=90)
        c = self.add("عالية جديدة", priority=90)
        order = [x["id"] for x in self.q.list(OWNER)]
        self.assertEqual(order, [b["id"], c["id"], a["id"]])
        self.assertEqual(self.q.peek_next(OWNER)["id"], b["id"])

    def test_peek_does_not_change_state(self):
        r = self.add()
        self.q.peek_next(OWNER)
        self.assertEqual(self.q.get(OWNER, r["id"])["status"], "pending")

    def test_list_filter_counts_limit(self):
        ids = [self.add(f"مهمة {i}")["id"] for i in range(4)]
        self.q.cancel(OWNER, ids[0])
        self.assertEqual(len(self.q.list(OWNER, "pending")), 3)
        self.assertEqual(len(self.q.list(OWNER, limit=2)), 2)
        c = self.q.counts(OWNER)
        self.assertEqual((c["pending"], c["cancelled"], c["completed"]),
                         (3, 1, 0))
        with self.assertRaises(ValueError):
            self.q.list(OWNER, "bogus")

    def test_queue_limit(self):
        q = DeferredTaskQueue(self.store, max_active=2)
        q.enqueue(OWNER, "أ")
        q.enqueue(OWNER, "ب")
        with self.assertRaises(ValueError):
            q.enqueue(OWNER, "ج")

    def test_db_rejects_bad_status(self):
        self.add()
        with sqlite3.connect(self.path) as c:
            with self.assertRaises(sqlite3.IntegrityError):
                c.execute("UPDATE deferred_tasks SET status = 'running'")


class TestNoAutoExecution(QueueTestCase):
    def test_nothing_runs_or_moves(self):
        r = self.add()
        # إنشاء الطابور من جديد واسترجاعه لا يغيّر الحالة ولا ينفّذ.
        q2 = DeferredTaskQueue(MemoryStore(self.path))
        q2.list(OWNER)
        q2.peek_next(OWNER)
        got = q2.get(OWNER, r["id"])
        self.assertEqual(got["status"], "pending")
        self.assertEqual(got["attempts"], 0)

    def test_module_has_no_executor_or_network(self):
        src = (ROOT / "app/agent/offline_queue.py").read_text("utf-8")
        for word in ("import threading", "import socket", "urllib",
                     "requests", "asyncio", "subprocess", "Timer"):
            self.assertNotIn(word, src)


if __name__ == "__main__":
    unittest.main()
