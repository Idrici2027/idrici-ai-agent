"""اختبارات إعادة المحاولة الآمنة بعد فشل المزود (B110).

تُشغَّل بـ unittest (لا pytest ولا FastAPI ولا إنترنت؛ المزودون محاكَون):
    cd backend && python3 -m unittest tests.test_provider_retry -v
"""
import asyncio
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from urllib.error import URLError

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.memory import MemoryStore  # noqa: E402
from app.providers import call_outcome as C  # noqa: E402
from app.providers import registry as reg_mod  # noqa: E402
from app.providers import retry as T  # noqa: E402
from app.providers import router as R  # noqa: E402
from app.providers.base import (  # noqa: E402
    ProviderAdapter,
    ProviderCapabilities,
    ProviderError,
)
from app.providers.registry import ProviderRegistry  # noqa: E402
from app.providers.router import ProviderRouter  # noqa: E402

SECRET = "sk-test-SECRET-VALUE-110"
MESSAGES = [{"role": "user", "content": "مرحباً"}]
ENV_KEYS = ("IDRICI_PROVIDER", "GROQ_API_KEY", "SCRIPT_API_KEY",
            "IDRICI_RETRY_MAX_RETRIES", "IDRICI_RETRY_DEADLINE_SECONDS",
            "IDRICI_RETRY_ATTEMPT_TIMEOUT_SECONDS",
            "IDRICI_RETRY_BACKOFF_SECONDS", "IDRICI_RETRY_MAX_WAIT_SECONDS")


def run(coro):
    return asyncio.run(coro)


def err(status=None, headers=None, text=f"boom {SECRET}"):
    """استثناء مزود كما ترفعه المحوّلات (B106/B108)."""
    exc = ProviderError(text)
    exc.status_code = status
    exc.rate_headers = headers
    return exc


class FakeClock:
    """ساعة وهمية: `sleep` يقدّمها فلا ينتظر الاختبار فعلياً."""

    def __init__(self):
        self.now = 1000.0
        self.sleeps: list[float] = []

    def time(self):
        return self.now

    async def sleep(self, seconds):
        self.sleeps.append(seconds)
        self.now += seconds


class ScriptKind(ProviderAdapter):
    """مزود محاكى: كل استدعاء يستهلك الإجراء التالي من `SCRIPTS[name]`.

    الإجراء: استثناء (يُرفع) أو نص (يُعاد) أو `("sleep", ثوانٍ)` لتأخير حقيقي.
    ما بعد نفاد النص يُعاد ردّ ناجح عادي.
    """

    kind = "scriptkind"
    default_label = "Script"
    default_api_key_env = "SCRIPT_API_KEY"
    SCRIPTS: dict[str, list] = {}
    CALLS: list[str] = []

    @property
    def capabilities(self):
        return ProviderCapabilities(text=True, vision=True, tools=False)

    async def generate(self, messages, tools=None):
        ScriptKind.CALLS.append(self.name)
        script = ScriptKind.SCRIPTS.get(self.name, [])
        action = script.pop(0) if script else f"ok-{self.name}"
        if isinstance(action, tuple) and action[0] == "sleep":
            await asyncio.sleep(action[1])
            action = f"ok-{self.name}"
        if isinstance(action, BaseException):
            raise action
        return self.result(action)


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self._saved = {k: os.environ.get(k) for k in ENV_KEYS}
        for key in ENV_KEYS:
            os.environ.pop(key, None)
        self.addCleanup(self._restore_env)
        # لا GROQ_API_KEY: المزود الافتراضي ناقص الإعداد فلا يُختار ولا يُرسَل إليه شيء.
        os.environ["SCRIPT_API_KEY"] = SECRET
        reg_mod.register_adapter_kind(ScriptKind, replace=True)
        ScriptKind.SCRIPTS = {}
        ScriptKind.CALLS = []
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.reg = ProviderRegistry(self.store)
        self.log = C.OutcomeLog()
        self.ledger = T.RetryLedger()
        self.clock = FakeClock()
        self.gate = T.RateLimitGate(clock=self.clock.time)
        self.router = ProviderRouter(self.reg, outcomes=self.log,
                                     retry_ledger=self.ledger,
                                     rate_gate=self.gate)
        self.add("alpha", 10)
        self.add("beta", 20)

    def _restore_env(self):
        for key, value in self._saved.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value
        reg_mod.unregister_adapter_kind("scriptkind")

    def add(self, name, priority):
        return self.reg.register(name, "scriptkind",
                                 options={"priority": priority})

    def script(self, name, *actions):
        ScriptKind.SCRIPTS[name] = list(actions)

    def policy(self, **kw):
        args = dict(max_retries=2, backoff_base_seconds=0.0,
                    backoff_max_seconds=0.0, jitter=0.0)
        args.update(kw)
        return T.RetryPolicy(**args)

    def executor(self, policy=None):
        return T.RetryExecutor(
            self.router, ledger=self.ledger, gate=self.gate,
            policy=policy or self.policy(), clock=self.clock.time,
            sleep=self.clock.sleep, rng=lambda: 0.5)

    def go(self, *, name=None, policy=None, selection=None, **kw):
        selection = selection or self.router.select(name=name)
        return run(self.executor(policy).run(selection, MESSAGES, **kw))


# ================================================================ السياسة
class PolicyTests(Base):
    def test_defaults(self):
        p = T.RetryPolicy()
        self.assertEqual(p.max_retries, 2)
        self.assertEqual(p.max_attempts, 3)
        self.assertEqual(p.deadline_seconds, 90.0)

    def test_max_retries_is_configurable_and_zero_disables(self):
        self.assertEqual(T.RetryPolicy(max_retries=0).max_attempts, 1)
        self.assertEqual(T.RetryPolicy(max_retries=10).max_attempts, 11)

    def test_invalid_values_are_rejected(self):
        for kw in ({"max_retries": -1}, {"max_retries": 11},
                   {"max_retries": True}, {"max_retries": 1.5},
                   {"deadline_seconds": 0}, {"deadline_seconds": 601},
                   {"attempt_timeout_seconds": 0}, {"jitter": 2},
                   {"max_wait_seconds": -1}):
            with self.assertRaises(ValueError, msg=str(kw)):
                T.RetryPolicy(**kw)

    def test_from_env_reads_values(self):
        p = T.RetryPolicy.from_env({
            "IDRICI_RETRY_MAX_RETRIES": "5",
            "IDRICI_RETRY_DEADLINE_SECONDS": "20",
            "IDRICI_RETRY_ATTEMPT_TIMEOUT_SECONDS": "7",
            "IDRICI_RETRY_BACKOFF_SECONDS": "1.5",
            "IDRICI_RETRY_MAX_WAIT_SECONDS": "12"})
        self.assertEqual((p.max_retries, p.deadline_seconds,
                          p.attempt_timeout_seconds, p.backoff_base_seconds,
                          p.max_wait_seconds), (5, 20.0, 7.0, 1.5, 12.0))

    def test_from_env_ignores_bad_values(self):
        p = T.RetryPolicy.from_env({
            "IDRICI_RETRY_MAX_RETRIES": "abc",
            "IDRICI_RETRY_DEADLINE_SECONDS": "-4",
            "IDRICI_RETRY_ATTEMPT_TIMEOUT_SECONDS": "nan",
            "IDRICI_RETRY_BACKOFF_SECONDS": "9999",
            "IDRICI_RETRY_MAX_WAIT_SECONDS": ""})
        self.assertEqual(p, T.RetryPolicy())
        self.assertEqual(T.RetryPolicy.from_env(
            {"IDRICI_RETRY_MAX_RETRIES": "99"}).max_retries, 2)

    def test_backoff_grows_and_is_capped(self):
        p = T.RetryPolicy(backoff_base_seconds=1, backoff_max_seconds=5,
                          jitter=0)
        self.assertEqual([p.backoff(n, lambda: .5) for n in (1, 2, 3, 4)],
                         [1, 2, 4, 5])

    def test_jitter_stays_inside_its_band(self):
        p = T.RetryPolicy(backoff_base_seconds=10, backoff_max_seconds=10,
                          jitter=0.2)
        self.assertEqual(p.backoff(1, lambda: 0.0), 8.0)
        self.assertEqual(p.backoff(1, lambda: 1.0), 12.0)


# ================================================================ التصنيف
class ClassifyTests(unittest.TestCase):
    def out(self, kind, status=None, exc=None):
        return C.CallOutcome(provider="p", status=C.STATUS_FAILED,
                             failure_kind=kind, http_status=status,
                             exception=exc)

    def test_non_retryable(self):
        cases = [(C.FAIL_API_ERROR, 400, T.C_INVALID_REQUEST),
                 (C.FAIL_API_ERROR, 404, T.C_INVALID_REQUEST),
                 (C.FAIL_API_ERROR, 409, T.C_INVALID_REQUEST),
                 (C.FAIL_API_ERROR, 413, T.C_INVALID_REQUEST),
                 (C.FAIL_API_ERROR, 422, T.C_INVALID_REQUEST),
                 (C.FAIL_API_ERROR, 401, T.C_PERMISSION_DENIED),
                 (C.FAIL_API_ERROR, 403, T.C_PERMISSION_DENIED),
                 (C.FAIL_API_ERROR, 407, T.C_PERMISSION_DENIED),
                 (C.FAIL_API_ERROR, 501, T.C_UNSUPPORTED_STATUS),
                 (C.FAIL_UNKNOWN, None, T.C_UNCLASSIFIED)]
        for kind, status, code in cases:
            cls = T.classify_retry(self.out(kind, status))
            self.assertFalse(cls.retryable, (status, code))
            self.assertEqual(cls.code, code)

    def test_retryable(self):
        cases = [(C.FAIL_TIMEOUT, None, T.C_TIMEOUT),
                 (C.FAIL_TIMEOUT, 408, T.C_TIMEOUT),
                 (C.FAIL_CONNECTION, None, T.C_CONNECTION),
                 (C.FAIL_RATE_LIMIT, 429, T.C_RATE_LIMITED),
                 (C.FAIL_RATE_LIMIT, None, T.C_RATE_LIMITED),
                 (C.FAIL_API_ERROR, 500, T.C_SERVER_ERROR),
                 (C.FAIL_API_ERROR, 502, T.C_SERVER_ERROR),
                 (C.FAIL_API_ERROR, 503, T.C_SERVER_ERROR),
                 (C.FAIL_API_ERROR, 504, T.C_SERVER_ERROR),
                 (C.FAIL_API_ERROR, 529, T.C_SERVER_ERROR),
                 (C.FAIL_API_ERROR, 425, T.C_TOO_EARLY),
                 (C.FAIL_API_ERROR, None, T.C_BAD_RESPONSE)]
        for kind, status, code in cases:
            cls = T.classify_retry(self.out(kind, status))
            self.assertTrue(cls.retryable, (kind, status))
            self.assertEqual(cls.code, code)

    def test_quota_exhausted_switches_but_is_not_retried_on_same_provider(self):
        cls = T.classify_retry(self.out(C.FAIL_RATE_LIMIT, 402))
        self.assertTrue(cls.retryable)
        self.assertFalse(cls.same_provider)
        self.assertEqual(cls.code, T.C_QUOTA_EXHAUSTED)

    def test_certainty(self):
        def cert(kind, status=None, exc=None):
            return T.classify_retry(self.out(kind, status, exc)).certainty
        self.assertEqual(cert(C.FAIL_RATE_LIMIT, 429), T.CERT_NOT_EXECUTED)
        self.assertEqual(cert(C.FAIL_TIMEOUT, 408), T.CERT_NOT_EXECUTED)
        self.assertEqual(cert(C.FAIL_TIMEOUT), T.CERT_MAYBE_EXECUTED)
        self.assertEqual(cert(C.FAIL_API_ERROR, 503), T.CERT_MAYBE_EXECUTED)
        self.assertEqual(cert(C.FAIL_CONNECTION), T.CERT_MAYBE_EXECUTED)
        self.assertEqual(
            cert(C.FAIL_CONNECTION, exc=URLError(ConnectionRefusedError())),
            T.CERT_NOT_EXECUTED)
        import socket
        self.assertEqual(
            cert(C.FAIL_CONNECTION, exc=URLError(socket.gaierror(-2, "dns"))),
            T.CERT_NOT_EXECUTED)
        self.assertEqual(
            cert(C.FAIL_CONNECTION, exc=ConnectionResetError()),
            T.CERT_MAYBE_EXECUTED)


# ================================================================ الحدّ الأقصى
class MaxRetriesTests(Base):
    def test_success_needs_one_attempt(self):
        res = self.go()
        self.assertTrue(res.ok)
        self.assertEqual(res.retries, 0)
        self.assertEqual(res.result["text"], "ok-alpha")
        self.assertEqual(ScriptKind.CALLS, ["alpha"])

    def test_max_retries_is_never_exceeded(self):
        self.add("gamma", 30)
        self.add("delta", 40)
        for n in ("alpha", "beta", "gamma", "delta"):
            self.script(n, *[err(503)] * 10)
        res = self.go(policy=self.policy(max_retries=2))
        self.assertFalse(res.ok)
        self.assertEqual(res.stop_code, T.S_RETRIES_EXHAUSTED)
        self.assertEqual(len(ScriptKind.CALLS), 3)         # 1 + 2 إعادة

    def test_zero_retries_means_a_single_attempt(self):
        self.script("alpha", err(503))
        res = self.go(policy=self.policy(max_retries=0))
        self.assertEqual(res.stop_code, T.S_RETRIES_EXHAUSTED)
        self.assertEqual(ScriptKind.CALLS, ["alpha"])

    def test_limit_comes_from_environment(self):
        os.environ["IDRICI_RETRY_MAX_RETRIES"] = "1"
        os.environ["IDRICI_RETRY_BACKOFF_SECONDS"] = "0"
        for n in ("alpha", "beta"):
            self.script(n, *[err(503)] * 5)
        ex = T.RetryExecutor(self.router, ledger=self.ledger, gate=self.gate,
                             clock=self.clock.time, sleep=self.clock.sleep)
        res = run(ex.run(self.router.select(), MESSAGES))
        self.assertEqual(len(ScriptKind.CALLS), 2)
        self.assertEqual(res.stop_code, T.S_RETRIES_EXHAUSTED)

    def test_resubmitting_the_same_id_cannot_exceed_the_limit(self):
        for n in ("alpha", "beta"):
            self.script(n, *[err(503)] * 20)
        pol = self.policy(max_retries=2)
        rid = "req-limit-0001"
        first = self.go(policy=pol, request_id=rid)
        self.assertEqual(first.stop_code, T.S_RETRIES_EXHAUSTED)
        calls = len(ScriptKind.CALLS)
        again = self.go(policy=pol, request_id=rid)
        self.assertEqual(again.status, T.RESULT_REFUSED)
        self.assertEqual(again.stop_code, T.D_EXHAUSTED)
        self.assertEqual(len(ScriptKind.CALLS), calls)     # لم يُرسَل شيء


# ================================================================ الأخطاء غير القابلة للإعادة
class NonRetryableTests(Base):
    def test_stops_immediately_without_trying_another_provider(self):
        for status, code in ((400, T.C_INVALID_REQUEST),
                             (401, T.C_PERMISSION_DENIED),
                             (403, T.C_PERMISSION_DENIED),
                             (404, T.C_INVALID_REQUEST),
                             (422, T.C_INVALID_REQUEST)):
            ScriptKind.CALLS.clear()
            self.script("alpha", err(status))
            res = self.go()
            self.assertFalse(res.ok, status)
            self.assertEqual(res.stop_code, code)
            self.assertEqual(ScriptKind.CALLS, ["alpha"], status)
            self.assertEqual(res.attempts[-1]["decision"], T.ACT_STOP)

    def test_unclassified_error_is_not_retried(self):
        self.script("alpha", RuntimeError("إعداد ناقص"))
        res = self.go()
        self.assertEqual(res.stop_code, T.C_UNCLASSIFIED)
        self.assertEqual(ScriptKind.CALLS, ["alpha"])

    def test_non_transient_5xx_is_not_retried(self):
        self.script("alpha", err(501))
        res = self.go()
        self.assertEqual(res.stop_code, T.C_UNSUPPORTED_STATUS)
        self.assertEqual(ScriptKind.CALLS, ["alpha"])

    def test_no_wait_before_stopping(self):
        self.script("alpha", err(403))
        self.go()
        self.assertEqual(self.clock.sleeps, [])


# ================================================================ البديل
class FallbackFlowTests(Base):
    def test_switches_to_alternative_after_transient_failure(self):
        self.script("alpha", err(503))
        res = self.go()
        self.assertTrue(res.ok)
        self.assertEqual(res.provider, "beta")
        self.assertEqual(ScriptKind.CALLS, ["alpha", "beta"])
        self.assertEqual([a["provider"] for a in res.attempts],
                         ["alpha", "beta"])
        self.assertEqual(res.attempts[0]["decision"], T.ACT_FALLBACK)

    def test_every_retryable_kind_switches(self):
        for exc in (TimeoutError(), URLError("x"), err(429), err(500),
                    err(502), err(504)):
            ScriptKind.CALLS.clear()
            self.gate.clear()
            self.ledger.clear()
            self.script("alpha", exc)
            res = self.go()
            self.assertTrue(res.ok, repr(exc))
            self.assertEqual(ScriptKind.CALLS, ["alpha", "beta"], repr(exc))

    def test_user_pinned_provider_is_retried_but_never_replaced(self):
        self.script("alpha", err(503), err(503))
        res = self.go(name="alpha")
        self.assertTrue(res.ok)
        self.assertEqual(ScriptKind.CALLS, ["alpha"] * 3)
        self.assertEqual(res.attempts[0]["decision"], T.ACT_RETRY_SAME)

    def test_failed_providers_are_not_revisited_while_others_remain(self):
        self.add("gamma", 30)
        for n in ("alpha", "beta", "gamma"):
            self.script(n, err(503))
        res = self.go(policy=self.policy(max_retries=5))
        self.assertTrue(res.ok)
        self.assertEqual(ScriptKind.CALLS[:3], ["alpha", "beta", "gamma"])
        self.assertEqual(ScriptKind.CALLS.count("alpha"), 1)

    def test_when_all_failed_the_last_one_is_retried_not_pingponged(self):
        self.script("alpha", err(503))
        self.script("beta", err(503), err(503))
        res = self.go(policy=self.policy(max_retries=3))
        self.assertTrue(res.ok)
        self.assertEqual(ScriptKind.CALLS, ["alpha", "beta", "beta", "beta"])

    def test_new_provider_registered_at_runtime_is_used(self):
        class OtherKind(ScriptKind):
            kind = "otherkind"

        reg_mod.register_adapter_kind(OtherKind)
        self.addCleanup(reg_mod.unregister_adapter_kind, "otherkind")
        self.reg.update("beta", {"enabled": False})
        self.reg.register("zeta", "otherkind", options={"priority": 99})
        self.script("alpha", err(503))
        res = self.go()
        self.assertEqual(res.provider, "zeta")

    def test_disabled_and_unconfigured_never_receive_a_retry(self):
        self.reg.update("beta", {"enabled": False})
        self.script("alpha", err(503), err(503))
        res = self.go()
        self.assertTrue(res.ok)
        self.assertEqual(ScriptKind.CALLS, ["alpha"] * 3)
        self.assertNotIn("groq", ScriptKind.CALLS)

    def test_fallback_exclude_parameter_is_additive(self):
        sel = self.router.select()
        out = C.CallOutcome(provider="alpha", status=C.STATUS_FAILED,
                            failure_kind=C.FAIL_TIMEOUT)
        self.assertEqual(self.router.fallback_for(sel, out).name, "beta")
        fb = self.router.fallback_for(sel, out, exclude=("beta",))
        self.assertFalse(fb.found)
        dec = {d.name: d for d in fb.considered}["beta"]
        self.assertIn(R.R_RETRY_EXCLUDED, dec.excluded_by)


# ================================================================ حدود الاستخدام والمهل
class RateLimitTests(Base):
    def test_429_switches_and_blocks_the_limited_provider(self):
        self.script("alpha", err(429, {"retry-after": "30"}))
        res = self.go()
        self.assertEqual(res.provider, "beta")
        self.assertGreater(self.gate.remaining("alpha"), 0)

    def test_blocked_provider_is_not_called_by_the_next_request(self):
        self.script("alpha", err(429, {"retry-after": "30"}))
        self.go()
        ScriptKind.CALLS.clear()
        res = self.go()
        self.assertTrue(res.ok)
        self.assertEqual(ScriptKind.CALLS, ["beta"])       # alpha لم يُطلب

    def test_block_expires_with_time(self):
        self.script("alpha", err(429, {"retry-after": "30"}))
        self.go()
        self.clock.now += 31
        ScriptKind.CALLS.clear()
        self.go()
        self.assertEqual(ScriptKind.CALLS, ["alpha"])

    def test_pinned_provider_waits_for_retry_after(self):
        self.script("alpha", err(429, {"retry-after": "7"}))
        res = self.go(name="alpha")
        self.assertTrue(res.ok)
        self.assertEqual(ScriptKind.CALLS, ["alpha", "alpha"])
        self.assertEqual(len(self.clock.sleeps), 1)
        self.assertAlmostEqual(self.clock.sleeps[0], 7, delta=1.0)
        self.assertGreater(res.attempts[1]["wait_before_seconds"], 0)

    def test_wait_longer_than_allowed_stops_without_another_request(self):
        self.script("alpha", err(429, {"retry-after": "120"}))
        res = self.go(name="alpha", policy=self.policy(max_wait_seconds=30))
        self.assertEqual(res.stop_code, T.S_WAIT_TOO_LONG)
        self.assertEqual(ScriptKind.CALLS, ["alpha"])
        self.assertEqual(self.clock.sleeps, [])

    def test_wait_beyond_deadline_stops(self):
        self.script("alpha", err(429, {"retry-after": "20"}))
        res = self.go(name="alpha", policy=self.policy(
            deadline_seconds=10, max_wait_seconds=60))
        self.assertEqual(res.stop_code, T.S_WAIT_TOO_LONG)
        self.assertEqual(ScriptKind.CALLS, ["alpha"])

    def test_default_cooldown_when_provider_gives_no_retry_after(self):
        self.script("alpha", err(429))
        self.go(name="alpha")
        self.assertEqual(len(self.clock.sleeps), 1)
        self.assertAlmostEqual(self.clock.sleeps[0],
                               T.RATE_LIMIT_COOLDOWN_SECONDS, delta=0.5)

    def test_402_switches_and_is_not_retried_on_same_provider(self):
        self.script("alpha", err(402))
        res = self.go()
        self.assertEqual(res.provider, "beta")
        ScriptKind.CALLS.clear()
        self.ledger.clear()
        self.script("alpha", err(402))
        self.gate.clear()
        res = self.go(name="alpha")
        self.assertEqual(res.stop_code, T.C_QUOTA_EXHAUSTED)
        self.assertEqual(ScriptKind.CALLS, ["alpha"])

    def test_backoff_between_attempts_on_the_same_provider(self):
        self.script("alpha", err(503), err(503))
        pol = self.policy(max_retries=3, backoff_base_seconds=1,
                          backoff_max_seconds=8)
        self.go(name="alpha", policy=pol)
        self.assertEqual(self.clock.sleeps, [1.0, 2.0])

    def test_total_deadline_stops_the_loop(self):
        self.script("alpha", *[err(503)] * 5)
        pol = self.policy(max_retries=5, backoff_base_seconds=4,
                          backoff_max_seconds=8, deadline_seconds=10)
        res = self.go(name="alpha", policy=pol)
        self.assertEqual(res.stop_code, T.S_DEADLINE)
        self.assertLess(self.clock.now - 1000.0, 10)
        self.assertLess(len(ScriptKind.CALLS), 6)

    def test_attempt_timeout_cancels_a_hanging_call_and_retries(self):
        self.script("alpha", ("sleep", 5))
        pol = self.policy(attempt_timeout_seconds=0.05)
        res = self.go(name="alpha", policy=pol)
        self.assertTrue(res.ok)
        self.assertEqual(res.attempts[0]["failure_kind"], C.FAIL_TIMEOUT)
        self.assertEqual(ScriptKind.CALLS, ["alpha", "alpha"])
        # المهلة سُجّلت في سجل النتائج كأي فشل (B108).
        self.assertEqual(self.log.recent(provider="alpha")[1].failure_kind,
                         C.FAIL_TIMEOUT)


# ================================================================ معرّف الطلب ومنع التكرار
class IdempotencyTests(Base):
    def test_generated_ids_are_unique_and_valid(self):
        ids = {T.new_request_id() for _ in range(200)}
        self.assertEqual(len(ids), 200)
        for rid in ids:
            T.validate_request_id(rid)

    def test_invalid_ids_are_rejected(self):
        for bad in ("", "short", "has space in it", "x" * 81, "-startsbad1",
                    "bad/slash1234", None, 12345678):
            with self.assertRaises(ValueError, msg=repr(bad)):
                T.validate_request_id(bad)
        with self.assertRaises(ValueError):
            self.go(request_id="bad id")

    def test_unknown_safety_is_rejected(self):
        with self.assertRaises(ValueError):
            self.go(safety="whatever")

    def test_same_id_after_success_returns_saved_reply_without_a_request(self):
        rid = "req-dedupe-0001"
        first = self.go(request_id=rid)
        self.assertEqual(ScriptKind.CALLS, ["alpha"])
        second = self.go(request_id=rid)
        self.assertTrue(second.ok)
        self.assertTrue(second.deduplicated)
        self.assertEqual(second.result, first.result)
        self.assertEqual(ScriptKind.CALLS, ["alpha"])      # لا طلب جديد

    def test_different_ids_are_independent(self):
        self.go(request_id="req-one-00001")
        self.go(request_id="req-two-00002")
        self.assertEqual(ScriptKind.CALLS, ["alpha", "alpha"])

    def test_concurrent_duplicate_is_refused_while_in_flight(self):
        self.script("alpha", ("sleep", 0.2))
        rid = "req-concurrent-01"

        async def both():
            ex = self.executor()
            sel = self.router.select()
            a = asyncio.create_task(ex.run(sel, MESSAGES, request_id=rid))
            await asyncio.sleep(0.05)
            b = await ex.run(sel, MESSAGES, request_id=rid)
            return await a, b

        first, second = run(both())
        self.assertTrue(first.ok)
        self.assertEqual(second.status, T.RESULT_REFUSED)
        self.assertEqual(second.stop_code, T.D_IN_FLIGHT)
        self.assertEqual(ScriptKind.CALLS, ["alpha"])

    def test_read_only_failure_can_be_resubmitted_within_the_limit(self):
        rid = "req-resubmit-001"
        self.script("alpha", err(503))
        self.script("beta", err(503))
        pol = self.policy(max_retries=3)
        first = self.go(policy=self.policy(max_retries=1), request_id=rid)
        self.assertFalse(first.ok)
        second = self.go(policy=pol, request_id=rid)
        self.assertTrue(second.ok)
        self.assertEqual(len(second.attempts), 3)          # تراكمية بالمعرّف نفسه

    def test_cancellation_never_leaves_a_request_in_flight(self):
        self.script("alpha", ("sleep", 5))
        rid = "req-cancel-00001"

        async def cancel():
            task = asyncio.create_task(self.executor().run(
                self.router.select(), MESSAGES, request_id=rid))
            await asyncio.sleep(0.05)
            task.cancel()
            with self.assertRaises(asyncio.CancelledError):
                await task

        run(cancel())
        status = self.router.retry_status(rid)
        self.assertEqual(status["state"], T.STATE_FAILED)
        self.assertEqual(status["stop_code"], T.S_CANCELLED)


# ================================================================ العمليات ذات الأثر الجانبي
class SideEffectTests(Base):
    def test_possibly_executed_failure_is_not_repeated_without_verification(self):
        self.script("alpha", TimeoutError())
        res = self.go(safety=T.SAFETY_SIDE_EFFECT)
        self.assertEqual(res.stop_code, T.S_UNVERIFIED)
        self.assertEqual(ScriptKind.CALLS, ["alpha"])      # لا إعادة ولا بديل
        self.assertEqual(res.certainty, T.CERT_MAYBE_EXECUTED)

    def test_verifier_says_executed_returns_its_result_and_sends_nothing(self):
        self.script("alpha", err(503))
        res = self.go(
            safety=T.SAFETY_SIDE_EFFECT,
            verifier=lambda rid: T.VerifyResult(T.VERIFY_EXECUTED, {"id": 7}))
        self.assertTrue(res.ok)
        self.assertTrue(res.verified)
        self.assertEqual(res.result, {"id": 7})
        self.assertEqual(ScriptKind.CALLS, ["alpha"])

    def test_async_verifier_and_verifier_receives_request_id(self):
        seen = []

        async def verifier(rid):
            seen.append(rid)
            return T.VerifyResult(T.VERIFY_NOT_EXECUTED)

        self.script("alpha", err(500))
        res = self.go(safety=T.SAFETY_SIDE_EFFECT, verifier=verifier,
                      request_id="req-verify-00001")
        self.assertEqual(seen, ["req-verify-00001"])
        self.assertTrue(res.ok)
        self.assertEqual(ScriptKind.CALLS, ["alpha", "beta"])

    def test_verifier_says_not_executed_allows_retry(self):
        self.script("alpha", TimeoutError())
        res = self.go(
            safety=T.SAFETY_SIDE_EFFECT,
            verifier=lambda rid: T.VerifyResult(T.VERIFY_NOT_EXECUTED))
        self.assertTrue(res.ok)
        self.assertFalse(res.verified)
        self.assertEqual(ScriptKind.CALLS, ["alpha", "beta"])

    def test_unknown_or_broken_verifier_means_no_repeat(self):
        def boom(rid):
            raise RuntimeError("down")

        for verifier in (lambda rid: T.VerifyResult(T.VERIFY_UNKNOWN),
                         lambda rid: "garbage", boom):
            ScriptKind.CALLS.clear()
            self.ledger.clear()
            self.script("alpha", TimeoutError())
            res = self.go(safety=T.SAFETY_SIDE_EFFECT, verifier=verifier)
            self.assertEqual(res.stop_code, T.S_UNVERIFIED)
            self.assertEqual(ScriptKind.CALLS, ["alpha"])

    def test_certainly_not_executed_failures_retry_without_verification(self):
        for exc in (err(429, {"retry-after": "1"}),
                    URLError(ConnectionRefusedError())):
            ScriptKind.CALLS.clear()
            self.gate.clear()
            self.ledger.clear()
            self.script("alpha", exc)
            res = self.go(safety=T.SAFETY_SIDE_EFFECT)
            self.assertTrue(res.ok, repr(exc))
            self.assertEqual(ScriptKind.CALLS, ["alpha", "beta"])

    def test_resubmission_after_uncertain_failure_verifies_first(self):
        rid = "req-uncertain-01"
        self.script("alpha", TimeoutError())
        self.go(safety=T.SAFETY_SIDE_EFFECT, request_id=rid)
        calls = list(ScriptKind.CALLS)
        again = self.go(safety=T.SAFETY_SIDE_EFFECT, request_id=rid)
        self.assertEqual(again.stop_code, T.S_UNVERIFIED)
        self.assertEqual(ScriptKind.CALLS, calls)           # لم يُكرَّر الطلب
        done = self.go(
            safety=T.SAFETY_SIDE_EFFECT, request_id=rid,
            verifier=lambda r: T.VerifyResult(T.VERIFY_EXECUTED, "done"))
        self.assertTrue(done.ok and done.verified)
        self.assertEqual(ScriptKind.CALLS, calls)

    def test_resubmission_after_certain_rejection_retries(self):
        rid = "req-rejected-001"
        self.script("alpha", err(429, {"retry-after": "1"}))
        self.script("beta", err(429, {"retry-after": "1"}))
        first = self.go(safety=T.SAFETY_SIDE_EFFECT, request_id=rid,
                        policy=self.policy(max_retries=1))
        self.assertFalse(first.ok)
        self.clock.now += 5
        again = self.go(safety=T.SAFETY_SIDE_EFFECT, request_id=rid,
                        policy=self.policy(max_retries=3))
        self.assertTrue(again.ok)


# ================================================================ العمليات الحساسة
class SensitiveTests(Base):
    def test_failure_is_never_retried_automatically(self):
        for exc in (err(503), TimeoutError(), err(429), URLError("x")):
            ScriptKind.CALLS.clear()
            self.gate.clear()
            self.ledger.clear()
            self.script("alpha", exc)
            res = self.go(safety=T.SAFETY_SENSITIVE)
            self.assertFalse(res.ok, repr(exc))
            self.assertEqual(res.stop_code, T.S_MANUAL)
            self.assertTrue(res.manual_retry_required)
            self.assertEqual(ScriptKind.CALLS, ["alpha"])   # لا إعادة ولا بديل

    def test_success_of_a_sensitive_request_is_normal(self):
        res = self.go(safety=T.SAFETY_SENSITIVE)
        self.assertTrue(res.ok)
        self.assertFalse(res.manual_retry_required)

    def test_resubmission_without_approval_is_refused_and_sends_nothing(self):
        rid = "req-sensitive-001"
        self.script("alpha", err(503))
        self.go(safety=T.SAFETY_SENSITIVE, request_id=rid)
        res = self.go(safety=T.SAFETY_SENSITIVE, request_id=rid)
        self.assertEqual(res.status, T.RESULT_REFUSED)
        self.assertEqual(res.stop_code, T.D_APPROVAL)
        self.assertTrue(res.manual_retry_required)
        self.assertEqual(ScriptKind.CALLS, ["alpha"])

    def test_explicit_approval_allows_exactly_one_more_attempt(self):
        rid = "req-sensitive-002"
        self.script("alpha", err(503), err(503))
        self.go(safety=T.SAFETY_SENSITIVE, request_id=rid)
        second = self.go(safety=T.SAFETY_SENSITIVE, request_id=rid,
                         approved=True)
        self.assertFalse(second.ok)                          # فشل ثانية
        self.assertEqual(ScriptKind.CALLS, ["alpha", "alpha"])
        self.assertEqual(len(second.attempts), 2)
        self.assertEqual(self.router.retry_status(rid)["approvals"], 1)
        third = self.go(safety=T.SAFETY_SENSITIVE, request_id=rid)
        self.assertEqual(third.stop_code, T.D_APPROVAL)

    def test_approved_resubmission_can_succeed_and_is_then_deduplicated(self):
        rid = "req-sensitive-003"
        self.script("alpha", err(503))
        self.go(safety=T.SAFETY_SENSITIVE, request_id=rid)
        ok = self.go(safety=T.SAFETY_SENSITIVE, request_id=rid, approved=True)
        self.assertTrue(ok.ok)
        dup = self.go(safety=T.SAFETY_SENSITIVE, request_id=rid, approved=True)
        self.assertTrue(dup.deduplicated)
        self.assertEqual(len(ScriptKind.CALLS), 2)

    def test_stricter_safety_wins_on_resubmission(self):
        rid = "req-escalate-001"
        self.script("alpha", err(503))
        self.go(safety=T.SAFETY_READ_ONLY, request_id=rid)   # ينتقل إلى beta
        self.assertEqual(self.router.retry_status(rid)["safety"],
                         T.SAFETY_READ_ONLY)
        rid2 = "req-escalate-002"
        self.script("alpha", err(503))
        self.script("beta", err(503))
        self.go(request_id=rid2, policy=self.policy(max_retries=1))
        res = self.go(request_id=rid2, safety=T.SAFETY_SENSITIVE,
                      policy=self.policy(max_retries=4))
        self.assertEqual(res.stop_code, T.D_APPROVAL)

    def test_non_retryable_error_on_sensitive_is_not_flagged_manual(self):
        self.script("alpha", err(400))
        res = self.go(safety=T.SAFETY_SENSITIVE)
        self.assertEqual(res.stop_code, T.C_INVALID_REQUEST)
        self.assertFalse(res.manual_retry_required)


# ================================================================ السجل والحالة
class StatusTests(Base):
    def test_every_attempt_is_logged_with_provider_and_outcome(self):
        self.script("alpha", err(503))
        rid = "req-status-0001"
        self.go(request_id=rid, task_id="task-42")
        st = self.router.retry_status(rid)
        self.assertEqual(st["state"], T.STATE_SUCCEEDED)
        self.assertEqual(st["provider"], "beta")
        self.assertEqual(st["attempt_count"], 2)
        self.assertEqual(st["retries"], 1)
        a1, a2 = st["attempts"]
        self.assertEqual((a1["number"], a1["provider"], a1["status"]),
                         (1, "alpha", "failed"))
        self.assertEqual((a1["failure_kind"], a1["http_status"]),
                         (C.FAIL_API_ERROR, 503))
        self.assertEqual((a1["decision"], a1["decision_code"]),
                         (T.ACT_FALLBACK, T.C_SERVER_ERROR))
        self.assertEqual(a1["certainty"], T.CERT_MAYBE_EXECUTED)
        self.assertEqual((a2["provider"], a2["status"], a2["decision"]),
                         ("beta", "success", T.ACT_SUCCESS))
        self.assertGreaterEqual(a2["duration_ms"], 0)

    def test_state_is_available_per_task_and_recent(self):
        self.go(request_id="req-task-000001", task_id="task-1")
        self.go(request_id="req-task-000002", task_id="task-1")
        self.go(request_id="req-task-000003", task_id="task-2")
        self.assertEqual(
            {r["request_id"] for r in self.router.retry_status_for_task("task-1")},
            {"req-task-000001", "req-task-000002"})
        self.assertEqual(self.router.retry_status_for_task("nope"), [])
        self.assertEqual(len(self.router.recent_retries(2)), 2)
        self.assertIsNone(self.router.retry_status("req-unknown-0001"))

    def test_final_failure_state_is_readable(self):
        self.script("alpha", err(403))
        rid = "req-failed-00001"
        self.go(request_id=rid)
        st = self.router.retry_status(rid)
        self.assertEqual(st["state"], T.STATE_FAILED)
        self.assertEqual(st["stop_code"], T.C_PERMISSION_DENIED)
        self.assertTrue(st["stop_message"])

    def test_real_outcomes_are_also_recorded_by_b108(self):
        self.script("alpha", err(503))
        self.go()
        self.assertEqual(self.router.call_status("alpha")["status"],
                         C.STATUS_FAILED)
        self.assertEqual(self.router.call_status("beta")["status"],
                         C.STATUS_SUCCESS)

    def test_no_secret_or_provider_text_in_any_description(self):
        self.script("alpha", err(503, text=f"upstream said {SECRET} Bearer xyz"))
        rid = "req-secret-00001"
        res = self.go(request_id=rid, task_id="t")
        dumped = json.dumps([res.to_dict(), self.router.retry_status(rid),
                             self.router.recent_retries(), self.log.recent()
                             and [o.to_dict() for o in self.log.recent()]],
                            ensure_ascii=False)
        self.assertNotIn(SECRET, dumped)
        self.assertNotIn("Bearer", dumped)
        self.assertNotIn("ok-beta", dumped)                 # لا ردّ المزود نفسه

    def test_result_to_dict_has_no_reply_but_result_attribute_does(self):
        res = self.go()
        self.assertEqual(res.result["text"], "ok-alpha")
        self.assertNotIn("result", res.to_dict())

    def test_logging_emits_no_message_content(self):
        self.script("alpha", err(503))
        with self.assertLogs("idrici.provider_retry", level="INFO") as cm:
            self.go()
        text = "\n".join(cm.output)
        self.assertNotIn(SECRET, text)
        self.assertNotIn("مرحباً", text)
        self.assertIn("alpha", text)

    def test_unwrap(self):
        ok = self.go()
        self.assertEqual(ok.unwrap()["text"], "ok-alpha")
        original = err(403)
        self.script("alpha", original)
        bad = self.go()
        with self.assertRaises(ProviderError) as cm:
            bad.unwrap()
        self.assertIs(cm.exception, original)
        refused = self.go(request_id="req-unwrap-00001", safety=T.SAFETY_SENSITIVE)
        self.assertTrue(refused.ok)
        self.script("alpha", err(503))
        self.go(request_id="req-unwrap-00002", safety=T.SAFETY_SENSITIVE)
        refused = self.go(request_id="req-unwrap-00002",
                          safety=T.SAFETY_SENSITIVE)
        with self.assertRaises(T.RetryFailure):
            refused.unwrap()


# ================================================================ السجل والبوابة (وحدات)
class LedgerTests(unittest.TestCase):
    def test_in_flight_is_never_evicted_and_old_done_is(self):
        now = [0.0]
        led = T.RetryLedger(max_entries=2, ttl=10, clock=lambda: now[0])
        led.begin("req-flight-0001", task_id=None, safety=T.SAFETY_READ_ONLY,
                  max_attempts=3)
        for i in range(3):
            rid = f"req-done-000{i}"
            led.begin(rid, task_id=None, safety=T.SAFETY_READ_ONLY,
                      max_attempts=3)
            led.succeed(rid, "x", "p")
            now[0] += 1
        led.begin("req-trigger-001", task_id=None,
                  safety=T.SAFETY_READ_ONLY, max_attempts=3)
        self.assertIsNotNone(led.status("req-flight-0001"))
        self.assertIsNone(led.status("req-done-0000"))
        now[0] += 100
        led.begin("req-trigger-002", task_id=None,
                  safety=T.SAFETY_READ_ONLY, max_attempts=3)
        self.assertIsNotNone(led.status("req-flight-0001"))
        self.assertIsNone(led.status("req-done-0002"))

    def test_gate_unit(self):
        now = [0.0]
        gate = T.RateLimitGate(clock=lambda: now[0])
        gate.block("a", 10)
        gate.block("a", 3)                 # لا يقصّر المنع القائم
        self.assertEqual(gate.remaining("a"), 10)
        self.assertEqual(gate.blocked(), {"a"})
        now[0] = 11
        self.assertEqual(gate.remaining("a"), 0)
        self.assertEqual(gate.blocked(), set())


# ================================================================ الواجهة من الموجّه
class RouterIntegrationTests(Base):
    def test_router_method_runs_with_its_own_ledger_and_policy(self):
        self.script("alpha", err(503))
        res = run(self.router.execute_with_retry(
            self.router.select(), MESSAGES, request_id="req-router-0001",
            task_id="task-9", policy=self.policy()))
        self.assertTrue(res.ok)
        self.assertEqual(res.provider, "beta")
        self.assertEqual(self.router.retry_status("req-router-0001")["task_id"],
                         "task-9")

    def test_default_ledger_is_shared_across_router_instances(self):
        a = ProviderRouter(self.reg)
        b = ProviderRouter(self.reg)
        self.assertIs(a.retry_ledger, T.DEFAULT_RETRY_LEDGER)
        self.assertIs(a.retry_ledger, b.retry_ledger)

    def test_select_and_fallback_still_send_nothing(self):
        sel = self.router.select()
        self.router.fallback_for(sel, C.CallOutcome(
            provider="alpha", status=C.STATUS_FAILED,
            failure_kind=C.FAIL_TIMEOUT))
        self.assertEqual(ScriptKind.CALLS, [])


if __name__ == "__main__":
    unittest.main()
