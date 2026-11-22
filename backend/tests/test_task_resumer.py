"""اختبارات محرك استئناف المهام المؤجلة (B113).

تُشغَّل بـ unittest (لا pytest ولا FastAPI ولا إنترنت؛ المزودون والاتصال محاكَون):
    cd backend && python3 -m unittest tests.test_task_resumer -v
"""
import asyncio
import os
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent import offline_queue as oq  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.offline_queue import ClaimRefused, DeferredTaskQueue  # noqa: E402
from app.agent.task_resumer import (  # noqa: E402
    DeferredTaskResumer, ReconnectionDetector, RunOutcome,
)
from app.providers import registry as reg_mod  # noqa: E402
from app.providers import retry as T  # noqa: E402
from app.providers.base import (  # noqa: E402
    ProviderAdapter, ProviderCapabilities, ProviderError,
)
from app.providers.connectivity import ConnectivityMonitor  # noqa: E402
from app.providers.registry import ProviderRegistry  # noqa: E402
from app.providers.router import ProviderRouter  # noqa: E402

OWNER = "owner-1"
SECRET = "sk-test-SECRET-VALUE-113-" + "z" * 20
API = {"route": "api", "needs_provider": True}
ENV_KEYS = ("IDRICI_PROVIDER", "GROQ_API_KEY", "SCRIPT_API_KEY",
            "IDRICI_RETRY_MAX_RETRIES", "IDRICI_RETRY_BACKOFF_SECONDS",
            "IDRICI_RETRY_DEADLINE_SECONDS")


def run(coro):
    return asyncio.run(coro)


class ScriptKind(ProviderAdapter):
    """مزود محاكى: كل استدعاء يستهلك الإجراء التالي من `SCRIPTS[name]`."""

    kind = "scriptkind"
    default_label = "Script"
    default_api_key_env = "SCRIPT_API_KEY"
    SCRIPTS: dict[str, list] = {}
    CALLS: list[tuple] = []

    @property
    def capabilities(self):
        return ProviderCapabilities(text=True, vision=False, tools=False)

    async def generate(self, messages, tools=None):
        ScriptKind.CALLS.append((self.name, messages[-1]["content"],
                                 len(messages)))
        script = ScriptKind.SCRIPTS.get(self.name, [])
        action = script.pop(0) if script else f"ok-{self.name}"
        if isinstance(action, BaseException):
            raise action
        return self.result(action)


class FakeNet:
    """موصّل اتصال محاكى: `online` يتحكم بنجاح كل الفحوص."""

    def __init__(self, online=True):
        self.online = online

    async def __call__(self, host, port, timeout):
        if not self.online:
            raise OSError("no route")


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self._saved = {k: os.environ.get(k) for k in ENV_KEYS}
        for key in ENV_KEYS:
            os.environ.pop(key, None)
        os.environ["IDRICI_RETRY_BACKOFF_SECONDS"] = "0"
        os.environ["SCRIPT_API_KEY"] = "key-not-real"
        self.addCleanup(self._restore_env)
        reg_mod.register_adapter_kind(ScriptKind, replace=True)
        ScriptKind.SCRIPTS, ScriptKind.CALLS = {}, []
        self.path = Path(self.tmp.name) / "t.db"
        self.store = MemoryStore(self.path)
        self.reg = ProviderRegistry(self.store)
        self.router = ProviderRouter(self.reg)
        self.reg.register("alpha", "scriptkind", options={"priority": 10})
        self.net = FakeNet(True)
        self.monitor = ConnectivityMonitor(self.store, connector=self.net,
                                           targets=[("1.1.1.1", 443)])
        self.q = DeferredTaskQueue(self.store)

    def _restore_env(self):
        for key, value in self._saved.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value
        reg_mod.unregister_adapter_kind("scriptkind")

    def resumer(self, runner=None, **kw):
        return DeferredTaskResumer(self.store, self.router, self.monitor,
                                   runner=runner, **kw)

    def add(self, text="لخّص أخبار اليوم", **kw):
        kw.setdefault("classification", API)
        return self.q.enqueue(OWNER, text, **kw)

    def status(self, task):
        return self.q.get(OWNER, task["id"])["status"]


class RecordingRunner:
    """منفِّذ مخصص يسجّل ترتيب التشغيل ويعيد نجاحاً."""

    def __init__(self, result="تم", before=None):
        self.order, self.result, self.before = [], result, before

    async def __call__(self, task, selection, ctx):
        self.order.append(task["id"])
        if self.before:
            self.before(task)
        return RunOutcome(True, {"text": self.result}, provider=selection.name)


class TestReconnection(Base):
    def test_offline_then_online_detected_once(self):
        det = ReconnectionDetector(self.monitor)
        self.net.online = False
        first = run(det.check())
        self.assertFalse(first["online"])
        self.assertFalse(first["reconnected"])
        self.net.online = True
        back = run(det.check())
        self.assertTrue(back["reconnected"])
        self.assertEqual(back["previous_state"], "offline")
        self.assertIsNotNone(back["offline_since"])
        self.assertFalse(run(det.check())["reconnected"])

    def test_first_check_online_is_not_a_reconnection(self):
        self.assertFalse(run(ReconnectionDetector(self.monitor)
                             .check())["reconnected"])

    def test_detected_after_app_restart(self):
        self.net.online = False
        run(ReconnectionDetector(self.monitor).check())
        store2 = MemoryStore(self.path)  # إعادة تشغيل التطبيق
        net2 = FakeNet(True)
        mon2 = ConnectivityMonitor(store2, connector=net2,
                                   targets=[("1.1.1.1", 443)])
        self.assertTrue(run(ReconnectionDetector(mon2).check())["reconnected"])


class TestResume(Base):
    def test_offline_executes_nothing(self):
        t = self.add()
        self.net.online = False
        rep = run(self.resumer().resume(OWNER))
        self.assertEqual(rep["stopped"], "offline")
        self.assertEqual(rep["attempted"], 0)
        self.assertEqual(self.status(t), "pending")
        self.assertEqual(ScriptKind.CALLS, [])

    def test_completes_and_records_result(self):
        t = self.add()
        rep = run(self.resumer().resume(OWNER))
        self.assertEqual(rep["completed"], [t["id"]])
        got = self.q.get(OWNER, t["id"])
        self.assertEqual(got["status"], "completed")
        self.assertEqual(got["result"]["text"], "ok-alpha")
        self.assertEqual(got["provider"], "alpha")
        self.assertEqual(got["attempts"], 1)
        self.assertIsNotNone(got["finished_at"])
        self.assertEqual(rep["provider"]["selected"], "alpha")

    def test_completed_never_repeated(self):
        self.add()
        r = self.resumer()
        run(r.resume(OWNER))
        again = run(r.resume(OWNER))
        self.assertEqual(again["attempted"], 0)
        self.assertEqual(len(ScriptKind.CALLS), 1)
        # والتحويل اليدوي إلى processing لا يتجاوز الحجز الذرّي
        done = self.q.list(OWNER, "completed")[0]
        with self.assertRaises(ClaimRefused):
            self.q.claim(OWNER, done["id"])

    def test_reconnect_flag_in_report(self):
        self.add()
        self.net.online = False
        run(self.resumer().detect_reconnection())
        self.net.online = True
        rep = run(self.resumer().resume(OWNER))
        self.assertTrue(rep["reconnected"])

    def test_priority_order(self):
        low = self.add("لخّص أ", priority=10)
        high = self.add("لخّص ب", priority=90)
        mid = self.add("لخّص ج", priority=50)
        runner = RecordingRunner()
        run(self.resumer(runner).resume(OWNER))
        self.assertEqual(runner.order, [high["id"], mid["id"], low["id"]])

    def test_limit_per_cycle(self):
        for i in range(5):
            self.add(f"لخّص {i}")
        rep = run(self.resumer(RecordingRunner()).resume(OWNER, limit=2))
        self.assertEqual(rep["attempted"], 2)
        self.assertEqual(rep["stopped"], "cycle_limit")
        self.assertEqual(len(self.q.list(OWNER, "pending")), 3)

    def test_owner_isolation(self):
        self.q.enqueue("owner-2", "لخّص س", classification=API)
        runner = RecordingRunner()
        run(self.resumer(runner).resume(OWNER))
        self.assertEqual(runner.order, [])

    def test_result_secret_sanitized(self):
        t = self.add()
        run(self.resumer(RecordingRunner(f"المفتاح {SECRET} هنا")).resume(OWNER))
        raw = sqlite3.connect(self.path).execute(
            "SELECT result FROM deferred_tasks").fetchone()[0]
        self.assertNotIn(SECRET, raw)
        self.assertNotIn(SECRET, self.q.get(OWNER, t["id"])["result"]["text"])


class TestDependencies(Base):
    def test_dependency_runs_first_despite_priority(self):
        a = self.add("لخّص الأساس", priority=1)
        b = self.add("لخّص التابع", priority=99, depends_on=[a["id"]])
        runner = RecordingRunner()
        run(self.resumer(runner).resume(OWNER))
        self.assertEqual(runner.order, [a["id"], b["id"]])

    def test_dependent_gets_dependency_result_as_context(self):
        a = self.add("لخّص الأساس")
        self.add("لخّص التابع", depends_on=[a["id"]])
        run(self.resumer().resume(OWNER))
        calls = {c[1]: c[2] for c in ScriptKind.CALLS}
        self.assertEqual(calls["لخّص التابع"], 2)  # سياق + المهمة
        self.assertEqual(calls["لخّص الأساس"], 1)

    def test_failed_dependency_blocks_dependent(self):
        ScriptKind.SCRIPTS["alpha"] = [ProviderError("bad")]
        a = self.add("لخّص الأساس")
        b = self.add("لخّص التابع", depends_on=[a["id"]])
        rep = run(self.resumer().resume(OWNER))
        self.assertEqual(self.status(a), "failed")
        self.assertEqual(self.status(b), "pending")
        self.assertIn({"id": b["id"], "reason": "dependency_failed"},
                      rep["skipped"])
        self.assertEqual(len(ScriptKind.CALLS), 1)

    def test_cancelled_dependency_blocks_dependent(self):
        a = self.add("لخّص الأساس")
        b = self.add("لخّص التابع", depends_on=[a["id"]])
        self.q.cancel(OWNER, a["id"])
        rep = run(self.resumer(RecordingRunner()).resume(OWNER))
        self.assertEqual(self.status(b), "pending")
        self.assertEqual(rep["skipped"][0]["reason"], "dependency_cancelled")

    def test_enqueue_validates_dependencies(self):
        with self.assertRaises(ValueError):
            self.add(depends_on=["nope"])
        a = self.add("لخّص أ")
        self.q.cancel(OWNER, a["id"])
        with self.assertRaises(ValueError):
            self.add("لخّص ب", depends_on=[a["id"]])
        with self.assertRaises(ValueError):
            self.q.enqueue("owner-2", "لخّص ج", depends_on=[a["id"]])

    def test_dependencies_make_distinct_requests(self):
        a = self.add("لخّص أ")
        x = self.add("لخّص ب")
        y = self.add("لخّص ب", depends_on=[a["id"]])
        self.assertNotEqual(x["id"], y["id"])
        self.assertTrue(self.add("لخّص ب", depends_on=[a["id"]])["duplicate"])


class TestCancellation(Base):
    def test_cancelled_never_resumed(self):
        t = self.add()
        self.q.cancel(OWNER, t["id"])
        runner = RecordingRunner()
        run(self.resumer(runner).resume(OWNER))
        self.assertEqual(runner.order, [])
        self.assertEqual(self.status(t), "cancelled")

    def test_cancel_during_run_discards_result(self):
        t = self.add()
        runner = RecordingRunner(
            before=lambda task: self.q.cancel(OWNER, task["id"]))
        rep = run(self.resumer(runner).resume(OWNER))
        got = self.q.get(OWNER, t["id"])
        self.assertEqual(got["status"], "cancelled")
        self.assertIsNone(got["result"])
        self.assertEqual(rep["completed"], [])
        self.assertEqual(rep["refused"][0]["reason"], "cancelled_during_run")


class TestSensitive(Base):
    def test_sensitive_needs_approval(self):
        t = self.add("احذف الملفات القديمة")
        self.assertEqual(t["safety"], "sensitive")
        runner = RecordingRunner()
        rep = run(self.resumer(runner).resume(OWNER))
        self.assertEqual(runner.order, [])
        self.assertEqual(rep["skipped"],
                         [{"id": t["id"], "reason": "needs_approval"}])
        self.assertEqual(self.status(t), "pending")
        with self.assertRaises(ClaimRefused) as cm:
            self.q.claim(OWNER, t["id"])
        self.assertEqual(cm.exception.code, "needs_approval")

    def test_approved_runs_and_approval_is_consumed(self):
        ScriptKind.SCRIPTS["alpha"] = [ProviderError("bad")]
        t = self.add("احذف الملفات القديمة")
        self.q.approve(OWNER, t["id"])
        run(self.resumer().resume(OWNER))
        got = self.q.get(OWNER, t["id"])
        self.assertEqual(got["status"], "failed")
        self.assertFalse(got["approved"])
        # الإعادة تحتاج موافقة جديدة
        self.q.requeue(OWNER, t["id"], confirm_maybe_executed=True)
        rep = run(self.resumer().resume(OWNER))
        self.assertEqual(rep["skipped"][0]["reason"], "needs_approval")
        self.q.approve(OWNER, t["id"])
        run(self.resumer().resume(OWNER))
        self.assertEqual(self.status(t), "completed")

    def test_caller_cannot_lower_safety(self):
        t = self.add("احذف الملفات القديمة", safety="read_only")
        self.assertEqual(t["safety"], "sensitive")
        self.assertEqual(self.add("لخّص أ", safety="side_effect")["safety"],
                         "side_effect")

    def test_approve_only_sensitive_and_open(self):
        plain = self.add("لخّص أ")
        with self.assertRaises(ValueError):
            self.q.approve(OWNER, plain["id"])
        s = self.add("احذف ب")
        self.q.cancel(OWNER, s["id"])
        with self.assertRaises(ValueError):
            self.q.approve(OWNER, s["id"])


class TestProvider(Base):
    def test_no_provider_keeps_task_pending(self):
        self.reg.update("alpha", {"enabled": False})  # وGroq بلا مفتاح
        t = self.add()
        rep = run(self.resumer().resume(OWNER))
        self.assertEqual(rep["stopped"], "provider_unavailable")
        self.assertIsNone(rep["provider"]["selected"])
        got = self.q.get(OWNER, t["id"])
        self.assertEqual((got["status"], got["attempts"]), ("pending", 0))

    def test_required_capability_checked_before_resume(self):
        t = self.add(requirements={"tools": "required"})
        rep = run(self.resumer(RecordingRunner()).resume(OWNER))
        self.assertEqual(rep["stopped"], "provider_unavailable")
        self.assertEqual(self.status(t), "pending")
        plain = self.add("لخّص عادية")
        self.q.cancel(OWNER, t["id"])
        run(self.resumer(RecordingRunner()).resume(OWNER))
        self.assertEqual(self.status(plain), "completed")

    def test_groq_is_default_when_configured(self):
        os.environ["GROQ_API_KEY"] = "key-not-real"
        t = self.add()
        r = self.resumer(RecordingRunner())
        sel = r._select_provider(self.q.get(OWNER, t["id"]))
        self.assertEqual(sel.name, "groq")

    def test_any_registered_provider_is_used(self):
        self.reg.register("beta", "scriptkind", options={"priority": 5})
        self.add()
        rep = run(self.resumer(RecordingRunner()).resume(OWNER))
        self.assertIn(rep["provider"]["selected"], ("alpha", "beta"))
        self.assertEqual(len(rep["completed"]), 1)

    def test_network_tools_need_custom_runner(self):
        t = self.add(classification={"route": "mixed",
                                     "needs_network_tools": True})
        rep = run(self.resumer().resume(OWNER))
        self.assertEqual(rep["skipped"][0]["reason"], "needs_tool_runner")
        self.assertEqual(self.status(t), "pending")
        run(self.resumer(RecordingRunner()).resume(OWNER))
        self.assertEqual(self.status(t), "completed")


class TestFailureAndRetry(Base):
    def test_failure_saved_sanitized_and_resumable(self):
        ScriptKind.SCRIPTS["alpha"] = [ProviderError(f"boom {SECRET}")]
        t = self.add()
        rep = run(self.resumer().resume(OWNER))
        self.assertEqual(len(rep["failed"]), 1)
        got = self.q.get(OWNER, t["id"])
        self.assertEqual(got["status"], "failed")
        self.assertTrue(got["error_code"])
        raw = " ".join(str(v) for v in sqlite3.connect(self.path).execute(
            "SELECT * FROM deferred_tasks").fetchone())
        self.assertNotIn(SECRET, raw)
        # دورة أخرى لا تعيد المتعثرة تلقائياً
        self.assertEqual(run(self.resumer().resume(OWNER))["attempted"], 0)
        # استئنافها لاحقاً يدوياً
        self.q.requeue(OWNER, t["id"])
        run(self.resumer().resume(OWNER))
        done = self.q.get(OWNER, t["id"])
        self.assertEqual((done["status"], done["attempts"]), ("completed", 2))
        self.assertEqual(done["last_error"], "")

    def test_connection_failure_returns_to_pending(self):
        calls = []

        async def runner(task, selection, ctx):
            calls.append(task["id"])
            if len(calls) == 1:
                return RunOutcome(False, error="انقطع", code=T.C_CONNECTION,
                                  certainty=T.CERT_NOT_EXECUTED)
            return RunOutcome(True, {"text": "تم"})

        a, b = self.add("لخّص أ", priority=60), self.add("لخّص ب", priority=40)
        rep = run(self.resumer(runner).resume(OWNER))
        self.assertEqual(rep["stopped"], "connection_lost")
        self.assertEqual(self.status(a), "pending")
        self.assertEqual(self.status(b), "pending")
        self.assertEqual(self.q.get(OWNER, a["id"])["error_code"],
                         T.C_CONNECTION)
        run(self.resumer(runner).resume(OWNER))
        self.assertEqual(self.status(a), "completed")
        self.assertEqual(self.status(b), "completed")

    def test_runner_crash_marks_failed_and_continues(self):
        async def runner(task, selection, ctx):
            if task["task"].endswith("أ"):
                raise RuntimeError("خلل")
            return RunOutcome(True, {"text": "تم"})

        a, b = self.add("لخّص أ", priority=60), self.add("لخّص ب", priority=40)
        run(self.resumer(runner).resume(OWNER))
        self.assertEqual(self.status(a), "failed")
        self.assertEqual(self.q.get(OWNER, a["id"])["error_code"],
                         "runner_error")
        self.assertEqual(self.status(b), "completed")

    def test_requeue_guards(self):
        async def maybe(task, selection, ctx):
            return RunOutcome(False, error="مهلة", code="timeout",
                              certainty=T.CERT_MAYBE_EXECUTED)

        t = self.add("شغّل التقرير")  # side_effect
        self.assertEqual(t["safety"], "side_effect")
        run(self.resumer(maybe).resume(OWNER))
        with self.assertRaises(ValueError):
            self.q.requeue(OWNER, t["id"])
        self.q.requeue(OWNER, t["id"], confirm_maybe_executed=True)
        with self.assertRaises(ValueError):  # ليست failed الآن
            self.q.requeue(OWNER, t["id"])

    def test_requeue_attempt_limit(self):
        t = self.add()
        for _ in range(2):
            self.q.claim(OWNER, t["id"])
            self.q.finish(OWNER, t["id"], ok=False, error="x")
            if _ == 0:
                self.q.requeue(OWNER, t["id"])
        with self.assertRaises(ValueError):
            self.q.requeue(OWNER, t["id"], max_attempts=2)

    def test_read_only_requeue_needs_no_confirmation(self):
        async def maybe(task, selection, ctx):
            return RunOutcome(False, error="مهلة", code="timeout",
                              certainty=T.CERT_MAYBE_EXECUTED)

        t = self.add()
        run(self.resumer(maybe).resume(OWNER))
        self.assertEqual(self.q.requeue(OWNER, t["id"])["status"], "pending")


class TestConcurrencyAndWatch(Base):
    def test_two_resumers_never_double_run(self):
        runs = []

        async def slow(task, selection, ctx):
            runs.append(task["id"])
            await asyncio.sleep(0.02)
            return RunOutcome(True, {"text": "تم"})

        for i in range(4):
            self.add(f"لخّص {i}")

        async def both():
            r1, r2 = self.resumer(slow), self.resumer(slow)
            return await asyncio.gather(r1.resume(OWNER), r2.resume(OWNER))

        run(both())
        self.assertEqual(len(runs), 4)
        self.assertEqual(len(set(runs)), 4)
        self.assertEqual(len(self.q.list(OWNER, "completed")), 4)

    def test_claim_is_atomic(self):
        t = self.add()
        self.q.claim(OWNER, t["id"])
        with self.assertRaises(ClaimRefused) as cm:
            self.q.claim(OWNER, t["id"])
        self.assertEqual(cm.exception.code, "not_pending")

    def test_run_once_all_owners(self):
        a = self.add()
        b = self.q.enqueue("owner-2", "لخّص س", classification=API)
        out = run(self.resumer(RecordingRunner()).run_once())
        self.assertEqual(set(out["owners"]), {OWNER, "owner-2"})
        self.assertEqual(self.status(a), "completed")
        self.assertEqual(self.q.get("owner-2", b["id"])["status"],
                         "completed")

    def test_run_once_offline(self):
        self.add()
        self.net.online = False
        out = run(self.resumer(RecordingRunner()).run_once())
        self.assertEqual(out["owners"], {})
        self.assertFalse(out["connection"]["online"])

    def test_watch_resumes_after_reconnection(self):
        t = self.add()
        self.net.online = False
        cycles = []

        async def scenario():
            stop = asyncio.Event()
            r = self.resumer(RecordingRunner())
            task = asyncio.create_task(
                r.watch(stop, interval=0.05, on_cycle=cycles.append))
            await asyncio.sleep(0.12)
            before = self.status(t)
            self.net.online = True
            for _ in range(40):
                await asyncio.sleep(0.05)
                if self.status(t) == "completed":
                    break
            stop.set()
            await asyncio.wait_for(task, 2)
            return before

        self.assertEqual(run(scenario()), "pending")
        self.assertEqual(self.status(t), "completed")
        self.assertTrue(any(c["connection"]["reconnected"] for c in cycles))


class TestMigration(Base):
    def test_b112_database_upgraded_in_place(self):
        path = Path(self.tmp.name) / "old.db"
        with sqlite3.connect(path) as c:
            c.execute(
                "CREATE TABLE deferred_tasks (id TEXT PRIMARY KEY, owner_id "
                "TEXT NOT NULL, request_id TEXT, dedup_key TEXT NOT NULL, "
                "task TEXT NOT NULL, payload TEXT NOT NULL DEFAULT '{}', "
                "route TEXT NOT NULL DEFAULT 'unknown', status TEXT NOT NULL "
                "DEFAULT 'pending', priority INTEGER NOT NULL DEFAULT 50, "
                "attempts INTEGER NOT NULL DEFAULT 0, last_error TEXT NOT "
                "NULL DEFAULT '', created REAL NOT NULL, updated REAL NOT "
                "NULL, started_at REAL, finished_at REAL)")
            c.execute("INSERT INTO deferred_tasks (id, owner_id, dedup_key, "
                      "task, created, updated) VALUES ('old1', ?, 'c:x', "
                      "'لخّص قديمة', 1, 1)", (OWNER,))
        # نحذف الجدول الذي أنشأه MemoryStore ونستبدله بملف B112 الفعلي
        store = MemoryStore.__new__(MemoryStore)
        store.path = path
        q = DeferredTaskQueue(store)
        old = q.get(OWNER, "old1")
        self.assertEqual(old["status"], "pending")
        self.assertEqual(old["depends_on"], [])
        self.assertEqual(old["safety"], "read_only")
        self.assertIsNone(old["result"])
        q.claim(OWNER, "old1")  # الأعمدة الجديدة تعمل على الصف القديم
        # وتكرار الترقية آمن
        DeferredTaskQueue(store)


if __name__ == "__main__":
    unittest.main()
