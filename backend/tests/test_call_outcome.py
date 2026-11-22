"""اختبارات اكتشاف فشل طلبات المزودين (B108).

تُشغَّل بـ unittest (لا pytest ولا FastAPI ولا إنترنت؛ الشبكة محاكاة):
    cd backend && python3 -m unittest tests.test_call_outcome -v
"""
import asyncio
import io
import json
import os
import socket
import ssl
import sys
import tempfile
import unittest
from email.message import Message
from pathlib import Path
from unittest import mock
from urllib.error import HTTPError, URLError

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.core import AgentExecutor  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.tools import ToolRegistry  # noqa: E402
from app.providers import call_outcome as C  # noqa: E402
from app.providers.base import ProviderError  # noqa: E402
from app.providers.registry import ProviderRegistry  # noqa: E402
from app.providers.router import ProviderRouter  # noqa: E402

SECRET = "sk-SECRET-VALUE-731"
URLOPEN = "app.providers.openai_compatible_adapter.urlopen"
MESSAGES = [{"role": "user", "content": "مرحباً"}]
ENV_KEYS = ("IDRICI_PROVIDER", "GROQ_API_KEY", "GEMINI_API_KEY")


def run(coro):
    return asyncio.run(coro)


def http_error(code, headers=None, body=b"{}"):
    msg = Message()
    for key, value in (headers or {}).items():
        msg[key] = value
    return HTTPError("https://api.example/v1", code, "err", msg,
                     io.BytesIO(body))


def provider_error(status, headers=None):
    err = ProviderError(f"HTTP {status}: {SECRET}")
    err.status_code = status
    err.rate_headers = headers
    return err


# ================================================================ التصنيف
class ClassifyTests(unittest.TestCase):
    def kind(self, exc):
        return C.classify_failure(exc, now=1000.0).kind

    def test_connection_errors(self):
        self.assertEqual(self.kind(URLError(socket.gaierror("dns"))),
                         C.FAIL_CONNECTION)
        self.assertEqual(self.kind(ConnectionRefusedError()),
                         C.FAIL_CONNECTION)
        self.assertEqual(self.kind(ssl.SSLError("tls")), C.FAIL_CONNECTION)
        self.assertEqual(self.kind(OSError("network unreachable")),
                         C.FAIL_CONNECTION)

    def test_timeouts(self):
        for exc in (socket.timeout(), TimeoutError(), asyncio.TimeoutError(),
                    URLError(socket.timeout("t"))):
            self.assertEqual(self.kind(exc), C.FAIL_TIMEOUT, repr(exc))

    def test_timeout_is_not_confused_with_connection(self):
        # TimeoutError فرع من OSError: يجب أن يبقى timeout لا connection.
        self.assertEqual(self.kind(TimeoutError("slow")), C.FAIL_TIMEOUT)

    def test_rate_limit_statuses(self):
        self.assertEqual(self.kind(provider_error(429)), C.FAIL_RATE_LIMIT)
        self.assertEqual(self.kind(provider_error(402)), C.FAIL_RATE_LIMIT)

    def test_retry_after_is_read_from_headers(self):
        info = C.classify_failure(
            provider_error(429, {"retry-after": "30"}), now=1000.0)
        self.assertEqual(info.kind, C.FAIL_RATE_LIMIT)
        self.assertEqual(info.http_status, 429)
        self.assertEqual(info.retry_after_seconds, 30.0)

    def test_http_408_is_timeout(self):
        info = C.classify_failure(provider_error(408), now=1000.0)
        self.assertEqual((info.kind, info.http_status),
                         (C.FAIL_TIMEOUT, 408))

    def test_api_errors(self):
        for status in (400, 401, 403, 404, 500, 502, 503):
            info = C.classify_failure(provider_error(status), now=1000.0)
            self.assertEqual(info.kind, C.FAIL_API_ERROR, status)
            self.assertEqual(info.http_status, status)

    def test_raw_http_error_is_classified_by_code(self):
        self.assertEqual(self.kind(http_error(429)), C.FAIL_RATE_LIMIT)
        self.assertEqual(self.kind(http_error(500)), C.FAIL_API_ERROR)

    def test_status_is_found_through_the_cause_chain(self):
        wrapper = RuntimeError("provider failed")
        wrapper.__cause__ = http_error(429)
        self.assertEqual(self.kind(wrapper), C.FAIL_RATE_LIMIT)

    def test_library_exception_with_code_attribute(self):
        class GenaiLikeError(Exception):  # يحاكي أخطاء مكتبات المزودين
            code = 429

        self.assertEqual(self.kind(GenaiLikeError()), C.FAIL_RATE_LIMIT)

    def test_invalid_codes_are_ignored(self):
        class Odd(Exception):
            code = True      # bool ليس رمز حالة
        self.assertEqual(self.kind(Odd()), C.FAIL_UNKNOWN)
        self.assertEqual(self.kind(provider_error(200)), C.FAIL_UNKNOWN)

    def test_unknown_for_plain_provider_error(self):
        self.assertEqual(self.kind(ProviderError("GROQ_API_KEY missing")),
                         C.FAIL_UNKNOWN)
        self.assertEqual(self.kind(ValueError("x")), C.FAIL_UNKNOWN)

    def test_adapter_declared_kind_wins(self):
        err = ProviderError("no choices")
        err.failure_kind = C.FAIL_API_ERROR
        self.assertEqual(self.kind(err), C.FAIL_API_ERROR)
        err.failure_kind = "bogus"      # قيمة غير معروفة تُتجاهل
        self.assertEqual(self.kind(err), C.FAIL_UNKNOWN)

    def test_every_kind_has_an_arabic_message(self):
        for kind in C.FAILURE_KINDS:
            self.assertTrue(C.FAILURE_MESSAGES[kind])


# ================================================================ النتيجة والتنفيذ
class OkProvider:
    name = "okp"

    def __init__(self):
        self.reply = {"text": "تم", "tool_calls": [], "provider": "okp"}

    async def generate(self, messages, tools=None):
        return self.reply


class FailingProvider:
    name = "bad"

    def __init__(self, exc):
        self.exc = exc

    async def generate(self, messages, tools=None):
        raise self.exc


class MessagesOnlyProvider:
    """لا يقبل `tools`: يجب ألا يُمرَّر إليه ما لم يُطلب."""

    async def generate(self, messages):
        return {"text": "x", "tool_calls": [], "provider": "mo"}


class AttemptCallTests(unittest.TestCase):
    def setUp(self):
        self.log = C.OutcomeLog()

    def test_success_outcome(self):
        provider = OkProvider()
        outcome = run(C.attempt_call(provider, MESSAGES, log=self.log))
        self.assertTrue(outcome.ok)
        self.assertFalse(outcome.failed)
        self.assertEqual(outcome.status, C.STATUS_SUCCESS)
        self.assertEqual(outcome.provider, "okp")
        self.assertIs(outcome.result, provider.reply)
        self.assertEqual(outcome.failure_kind, "")

    def test_failure_outcome_does_not_raise_and_keeps_reason(self):
        exc = provider_error(429, {"retry-after": "12"})
        outcome = run(C.attempt_call(FailingProvider(exc), MESSAGES,
                                     log=self.log))
        self.assertTrue(outcome.failed)
        self.assertEqual(outcome.failure_kind, C.FAIL_RATE_LIMIT)
        self.assertEqual(outcome.http_status, 429)
        self.assertEqual(outcome.retry_after_seconds, 12.0)
        self.assertEqual(outcome.error_type, "ProviderError")
        self.assertIs(outcome.exception, exc)
        self.assertIn("429", outcome.message)

    def test_to_dict_leaks_nothing(self):
        outcome = run(C.attempt_call(
            FailingProvider(provider_error(500)), MESSAGES, log=self.log))
        text = json.dumps(outcome.to_dict(), ensure_ascii=False)
        self.assertNotIn(SECRET, text)
        self.assertNotIn("result", outcome.to_dict())
        self.assertNotIn("exception", outcome.to_dict())

    def test_cancellation_is_not_swallowed_or_logged(self):
        provider = FailingProvider(asyncio.CancelledError())
        with self.assertRaises(asyncio.CancelledError):
            run(C.attempt_call(provider, MESSAGES, log=self.log))
        self.assertEqual(self.log.recent(), [])

    def test_tools_forwarded_only_when_given(self):
        outcome = run(C.attempt_call(MessagesOnlyProvider(), MESSAGES,
                                     log=self.log))
        self.assertTrue(outcome.ok)          # لا TypeError
        self.assertEqual(outcome.provider, "mo")

    def test_name_falls_back_to_class_name(self):
        class NoName:
            async def generate(self, messages, tools=None):
                raise OSError("down")

        outcome = run(C.attempt_call(NoName(), MESSAGES, log=self.log))
        self.assertEqual(outcome.provider, "NoName")
        self.assertEqual(outcome.failure_kind, C.FAIL_CONNECTION)


class TrackedGenerateTests(unittest.TestCase):
    def setUp(self):
        self.log = C.OutcomeLog()

    def test_success_returns_the_same_reply_and_logs(self):
        provider = OkProvider()
        reply = run(C.tracked_generate(provider, MESSAGES, log=self.log))
        self.assertIs(reply, provider.reply)
        self.assertTrue(self.log.last("okp").ok)

    def test_failure_reraises_the_original_exception_and_logs(self):
        exc = provider_error(503)
        with self.assertRaises(ProviderError) as ctx:
            run(C.tracked_generate(FailingProvider(exc), MESSAGES,
                                   log=self.log))
        self.assertIs(ctx.exception, exc)
        last = self.log.last("bad")
        self.assertEqual(last.failure_kind, C.FAIL_API_ERROR)

    def test_default_log_is_used_when_none_given(self):
        C.DEFAULT_OUTCOME_LOG.clear()
        self.addCleanup(C.DEFAULT_OUTCOME_LOG.clear)
        run(C.tracked_generate(OkProvider(), MESSAGES))
        self.assertTrue(C.DEFAULT_OUTCOME_LOG.last("okp").ok)


class OutcomeLogTests(unittest.TestCase):
    def test_bounded_and_newest_first(self):
        log = C.OutcomeLog(max_entries=3)
        for i in range(5):
            log.record(C.CallOutcome(provider=f"p{i}",
                                     status=C.STATUS_SUCCESS))
        self.assertEqual([o.provider for o in log.recent()],
                         ["p4", "p3", "p2"])

    def test_last_per_provider_and_filter(self):
        log = C.OutcomeLog()
        log.record(C.CallOutcome(provider="a", status=C.STATUS_SUCCESS))
        log.record(C.CallOutcome(provider="a", status=C.STATUS_FAILED,
                                 failure_kind=C.FAIL_TIMEOUT))
        log.record(C.CallOutcome(provider="b", status=C.STATUS_SUCCESS))
        self.assertTrue(log.last("a").failed)
        self.assertTrue(log.last("b").ok)
        self.assertIsNone(log.last("c"))
        self.assertEqual(len(log.recent(provider="a")), 2)


# ================================================================ المحوّل الحقيقي + المحرك
class RouterBase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self._saved = {k: os.environ.get(k) for k in ENV_KEYS}
        for key in ENV_KEYS:
            os.environ.pop(key, None)
        self.addCleanup(self._restore_env)
        os.environ["GROQ_API_KEY"] = SECRET
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.log = C.OutcomeLog()
        self.router = ProviderRouter(ProviderRegistry(self.store),
                                     outcomes=self.log)

    def _restore_env(self):
        for key, value in self._saved.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value

    def execute_with(self, urlopen_effect):
        selection = self.router.select()
        with mock.patch(URLOPEN, **urlopen_effect):
            return selection, run(self.router.execute(selection, MESSAGES))


class RouterRealAdapterTests(RouterBase):
    """المحوّل الحقيقي (Groq) بشبكة محاكاة: الأخطاء تمرّ من الطبقة الفعلية."""

    def test_success_is_reported(self):
        body = json.dumps({"choices": [{"message": {"content": "أهلاً"}}]})
        response = mock.MagicMock()
        response.__enter__.return_value.read.return_value = body.encode()
        selection, outcome = self.execute_with({"return_value": response})
        self.assertTrue(outcome.ok)
        self.assertEqual(outcome.provider, selection.name)
        self.assertEqual(outcome.result["text"], "أهلاً")
        self.assertEqual(self.router.call_status(selection.name)["status"],
                         C.STATUS_SUCCESS)

    def test_rate_limit_http_429(self):
        err = http_error(429, {"Retry-After": "20",
                               "Authorization": "Bearer " + SECRET},
                         body=SECRET.encode())
        _, outcome = self.execute_with({"side_effect": err})
        self.assertEqual(outcome.failure_kind, C.FAIL_RATE_LIMIT)
        self.assertEqual(outcome.http_status, 429)
        self.assertEqual(outcome.retry_after_seconds, 20.0)

    def test_api_error_http_500(self):
        _, outcome = self.execute_with({"side_effect": http_error(500)})
        self.assertEqual(outcome.failure_kind, C.FAIL_API_ERROR)
        self.assertEqual(outcome.http_status, 500)

    def test_auth_error_is_api_error(self):
        _, outcome = self.execute_with({"side_effect": http_error(401)})
        self.assertEqual(outcome.failure_kind, C.FAIL_API_ERROR)

    def test_timeout(self):
        _, outcome = self.execute_with({"side_effect": socket.timeout()})
        self.assertEqual(outcome.failure_kind, C.FAIL_TIMEOUT)

    def test_connection_error(self):
        err = URLError(socket.gaierror(-2, "Name or service not known"))
        _, outcome = self.execute_with({"side_effect": err})
        self.assertEqual(outcome.failure_kind, C.FAIL_CONNECTION)

    def test_empty_choices_is_api_error(self):
        response = mock.MagicMock()
        response.__enter__.return_value.read.return_value = b'{"choices": []}'
        _, outcome = self.execute_with({"return_value": response})
        self.assertEqual(outcome.failure_kind, C.FAIL_API_ERROR)

    def test_missing_key_is_unknown_not_a_network_failure(self):
        del os.environ["GROQ_API_KEY"]
        adapter = self.router.registry.resolve()
        outcome = run(self.router.execute(adapter, MESSAGES))
        self.assertEqual(outcome.failure_kind, C.FAIL_UNKNOWN)

    def test_no_secret_in_any_reported_form(self):
        err = http_error(500, body=SECRET.encode())
        selection, outcome = self.execute_with({"side_effect": err})
        text = json.dumps([outcome.to_dict(),
                           self.router.call_status(selection.name)],
                          ensure_ascii=False)
        self.assertNotIn(SECRET, text)


class RouterStatusTests(RouterBase):
    def test_status_is_none_before_any_request(self):
        status = self.router.call_status("groq")
        self.assertEqual(status["status"], C.STATUS_NONE)
        self.assertIsNone(status["ok"])
        self.assertIsNone(self.router.last_outcome("groq"))

    def test_router_knows_last_result_per_provider(self):
        selection, _ = self.execute_with({"side_effect": http_error(429)})
        status = self.router.call_status(selection.name)
        self.assertEqual(status["status"], C.STATUS_FAILED)
        self.assertEqual(status["failure_kind"], C.FAIL_RATE_LIMIT)
        self.assertTrue(status["message"])

        body = json.dumps({"choices": [{"message": {"content": "ok"}}]})
        response = mock.MagicMock()
        response.__enter__.return_value.read.return_value = body.encode()
        with mock.patch(URLOPEN, return_value=response):
            run(self.router.execute(selection.adapter, MESSAGES))
        self.assertEqual(self.router.call_status(selection.name)["status"],
                         C.STATUS_SUCCESS)

    def test_record_outcome_from_existing_call_sites(self):
        self.router.record_outcome(C.CallOutcome(
            provider="x", status=C.STATUS_FAILED,
            failure_kind=C.FAIL_TIMEOUT))
        self.assertEqual(self.router.last_outcome("x").failure_kind,
                         C.FAIL_TIMEOUT)

    def test_detection_does_not_change_selection(self):
        # B108 يكتشف فقط: لا بديل ولا إعادة ترتيب بعد الفشل.
        before = self.router.preview()
        self.execute_with({"side_effect": http_error(429)})
        self.execute_with({"side_effect": socket.timeout()})
        after = self.router.preview()
        self.assertEqual(before["selected"], after["selected"])
        self.assertEqual(before["reason"], after["reason"])

    def test_failed_request_is_not_retried(self):
        selection = self.router.select()
        with mock.patch(URLOPEN, side_effect=http_error(500)) as opener:
            run(self.router.execute(selection, MESSAGES))
        self.assertEqual(opener.call_count, 1)


# ================================================================ مواضع الاستدعاء القائمة
class ExecutorIntegrationTests(unittest.TestCase):
    def test_agent_loop_keeps_its_reply_and_records_the_reason(self):
        C.DEFAULT_OUTCOME_LOG.clear()
        self.addCleanup(C.DEFAULT_OUTCOME_LOG.clear)
        executor = AgentExecutor(
            FailingProvider(provider_error(429)), ToolRegistry())
        task = run(executor.start("اختبر"))
        self.assertEqual(task.status, "failed")
        self.assertEqual(task.reply, "The AI model failed.")
        last = C.DEFAULT_OUTCOME_LOG.last("bad")
        self.assertEqual(last.failure_kind, C.FAIL_RATE_LIMIT)


if __name__ == "__main__":
    unittest.main()
