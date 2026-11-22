"""اختبارات مراقبة الاتصال وصحة المزودين (B106 — الجزء 1).

تُشغَّل بـ unittest (لا pytest ولا FastAPI ولا إنترنت؛ الشبكة محاكاة، وبعض
الاختبارات تستخدم خوادم محلية على 127.0.0.1 فقط):
    cd backend && python3 -m unittest tests.test_provider_health -v
"""
import asyncio
import io
import json
import logging
import os
import sqlite3
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from unittest import mock
from urllib.error import HTTPError

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.memory import MemoryStore  # noqa: E402
from app.providers import health as H  # noqa: E402
from app.providers import registry as reg  # noqa: E402
from app.providers.base import (  # noqa: E402
    ProbeSpec,
    ProviderAdapter,
    ProviderError,
    ProviderNotFound,
)
from app.providers.connectivity import (  # noqa: E402
    ConnectivityMonitor,
    parse_targets,
)
from app.providers.openai_compatible_adapter import (  # noqa: E402
    OpenAICompatibleAdapter,
)
from app.providers.registry import ProviderRegistry  # noqa: E402

SECRET = "sk-test-SECRET-VALUE-991"
GROQ_SECRET = "gsk_GROQSECRETVALUE123456"
ENV_KEYS = ("IDRICI_PROVIDER", "GROQ_API_KEY", "GEMINI_API_KEY",
            "ACME_API_KEY", "IDRICI_CONNECTIVITY_PROBES",
            "IDRICI_HEALTH_INTERVAL", "IDRICI_HEALTH_TIMEOUT",
            "IDRICI_HEALTH_MAX_AGE")


def run(coro):
    return asyncio.run(coro)


class Clock:
    def __init__(self, start=1_000_000.0):
        self.t = start

    def __call__(self):
        return self.t

    def advance(self, seconds):
        self.t += seconds


class FakeTransport:
    """نقل مزيّف يسجّل كل طلب ويردّ حسب الاسم/العنوان."""

    def __init__(self, default=None):
        self.calls: list[ProbeSpec] = []
        self.by_host: dict[str, object] = {}
        self.default = default or H.ProbeResponse(200)

    def set(self, host_part, response):
        self.by_host[host_part] = response

    async def __call__(self, spec, timeout):
        self.calls.append(spec)
        for part, resp in self.by_host.items():
            if part in spec.url:
                if isinstance(resp, BaseException):
                    raise resp
                return resp
        if isinstance(self.default, BaseException):
            raise self.default
        return self.default


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.path = Path(self.tmp.name) / "t.db"
        self.store = MemoryStore(self.path)
        self.reg = ProviderRegistry(self.store)
        self._saved = {k: os.environ.get(k) for k in ENV_KEYS}
        for k in ENV_KEYS:
            os.environ.pop(k, None)
        self.addCleanup(self._restore_env)
        self.clock = Clock()
        self.transport = FakeTransport()
        self.net_ok = True
        self.net_calls = 0

        async def connector(host, port, timeout):
            self.net_calls += 1
            if not self.net_ok:
                raise OSError("no route")

        self.conn = ConnectivityMonitor(
            self.store, targets=[("1.1.1.1", 443), ("8.8.8.8", 443)],
            connector=connector, clock=self.clock)
        self.mon = self.monitor()

    def monitor(self):
        return H.ProviderHealthMonitor(
            ProviderRegistry(self.store), self.conn,
            transport=self.transport, timeout=5, max_age=600,
            clock=self.clock)

    def _restore_env(self):
        for k, v in self._saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v

    def add_acme(self, **kw):
        args = dict(name="acme", kind="openai_compatible",
                    base_url="https://api.acme.example/v1",
                    api_key_env="ACME_API_KEY", model="acme-1")
        args.update(kw)
        return self.reg.register(**args)

    def by_name(self, snap):
        return {p["name"]: p for p in snap["providers"]}


# ===================================================================
class PureFunctionTests(unittest.TestCase):
    def test_parse_duration(self):
        self.assertEqual(H.parse_duration("7.66s"), 7.66)
        self.assertEqual(H.parse_duration("2m59.56s"), 179.56)
        self.assertEqual(H.parse_duration("1h2m3s"), 3723.0)
        self.assertEqual(H.parse_duration("250ms"), 0.25)
        self.assertEqual(H.parse_duration("60"), 60.0)
        self.assertIsNone(H.parse_duration("soon"))
        self.assertIsNone(H.parse_duration(""))

    def test_retry_after_seconds_and_date_and_clamp(self):
        now = 1_000_000.0
        self.assertEqual(H.parse_retry_after("30", now), 30.0)
        self.assertEqual(H.parse_retry_after("999999999", now),
                         H.MAX_RETRY_AFTER)
        self.assertIsNone(H.parse_retry_after("garbage", now))
        self.assertIsNone(H.parse_retry_after(None, now))
        future = time.strftime("%a, %d %b %Y %H:%M:%S GMT",
                               time.gmtime(now + 90))
        self.assertAlmostEqual(H.parse_retry_after(future, now), 90, delta=1)

    def test_parse_rate_limit_openai_style(self):
        out = H.parse_rate_limit({
            "X-RateLimit-Limit-Requests": "14400",
            "X-RateLimit-Remaining-Requests": "14370",
            "X-RateLimit-Reset-Requests": "2m59.56s",
            "X-RateLimit-Limit-Tokens": "18000",
            "X-RateLimit-Remaining-Tokens": "17997",
            "X-RateLimit-Reset-Tokens": "7.66s",
            "Retry-After": "12",
        }, 5.0)
        self.assertEqual(out["requests"], {"limit": 14400, "remaining": 14370,
                                           "reset_seconds": 179.56})
        self.assertEqual(out["tokens"]["remaining"], 17997)
        self.assertEqual(out["retry_after_seconds"], 12.0)
        self.assertEqual(out["observed_at"], 5.0)

    def test_parse_rate_limit_generic_and_empty(self):
        out = H.parse_rate_limit({"RateLimit-Limit": "10",
                                  "RateLimit-Remaining": "0"}, 1.0)
        self.assertEqual(out["requests"], {"limit": 10, "remaining": 0})
        # لا يُخترع شيء إن لم يرسل المزود رؤوساً
        self.assertEqual(H.parse_rate_limit({"content-type": "x"}, 1.0), {})

    def test_classify_http(self):
        c = lambda s, h=None, b=b"": H.classify_http(s, h or {}, b, 1.0)
        self.assertEqual(c(200).status, H.AVAILABLE)
        self.assertEqual(c(302).status, H.AVAILABLE)
        self.assertEqual(c(401).status, H.AUTH_FAILED)
        self.assertEqual(c(403).status, H.AUTH_FAILED)
        self.assertEqual(c(402).status, H.QUOTA_EXHAUSTED)
        self.assertEqual(c(429).status, H.RATE_LIMITED)
        self.assertEqual(
            c(429, b=b'{"error":{"code":"insufficient_quota"}}').status,
            H.QUOTA_EXHAUSTED)
        self.assertEqual(c(408).status, H.TIMEOUT)
        self.assertEqual(c(500).status, H.SERVICE_DOWN)
        self.assertEqual(c(503).status, H.SERVICE_DOWN)
        # 404 على نقطة الفحص: الخادم يستجيب، لا يُعدّ تعطلاً
        r = c(404)
        self.assertEqual(r.status, H.AVAILABLE)
        self.assertTrue(r.note)
        self.assertEqual(c(429, {"retry-after": "7"}).retry_after, 7.0)

    def test_redact_text(self):
        out = H.redact_text(
            f"Bearer {SECRET} key={SECRET} AIzaSyABCDEFGHIJKLMNOP "
            f"gsk_ABCDEFGH1234 plain {GROQ_SECRET}", (GROQ_SECRET,))
        for bad in (SECRET, GROQ_SECRET, "AIzaSyABCDEFGHIJKLMNOP",
                    "gsk_ABCDEFGH1234"):
            self.assertNotIn(bad, out)
        self.assertIn("plain", out)


# ===================================================================
class ConnectivityTests(Base):
    def test_parse_targets(self):
        self.assertEqual(parse_targets("a.example:8443, 1.1.1.1 ,bad host:1,"
                                       "x:99999,x:0, a.example:8443"),
                         [("a.example", 8443), ("1.1.1.1", 443)])
        self.assertEqual(parse_targets(""), [])

    def test_env_overrides_default_targets(self):
        os.environ["IDRICI_CONNECTIVITY_PROBES"] = "probe.example:8443"
        self.assertEqual(ConnectivityMonitor(self.store).targets,
                         [("probe.example", 8443)])
        os.environ.pop("IDRICI_CONNECTIVITY_PROBES")
        self.assertGreaterEqual(len(ConnectivityMonitor(self.store).targets),
                                2)

    def test_unknown_before_first_check(self):
        cur = self.conn.current()
        self.assertEqual(cur["state"], "unknown")
        self.assertIsNone(cur["online"])
        self.assertIsNone(self.conn.is_online())

    def test_online_when_any_target_ok(self):
        calls = []

        async def connector(host, port, timeout):
            calls.append(host)
            if host == "1.1.1.1":
                raise OSError("blocked")

        mon = ConnectivityMonitor(
            self.store, targets=[("1.1.1.1", 443), ("8.8.8.8", 443)],
            connector=connector, clock=self.clock)
        out = run(mon.check())
        self.assertTrue(out["online"])
        self.assertEqual(sorted(calls), ["1.1.1.1", "8.8.8.8"])
        self.assertEqual(out["consecutive_failures"], 0)
        self.assertEqual(out["last_online_at"], self.clock.t)
        self.assertEqual({t["host"]: t["ok"] for t in out["targets"]},
                         {"1.1.1.1": False, "8.8.8.8": True})

    def test_offline_counts_and_persists(self):
        self.net_ok = False
        out1 = run(self.conn.check())
        self.clock.advance(5)
        out2 = run(self.conn.check())
        self.assertFalse(out2["online"])
        self.assertEqual(out1["consecutive_failures"], 1)
        self.assertEqual(out2["consecutive_failures"], 2)
        self.assertEqual(out2["last_offline_at"], self.clock.t)
        # الحالة محفوظة ومتاحة بلا اتصال، حتى من كائن جديد
        again = ConnectivityMonitor(MemoryStore(self.path))
        self.assertEqual(again.current()["state"], "offline")
        # ثم يعود الاتصال فيُصفَّر العدّاد ويبقى تاريخ آخر انقطاع
        self.net_ok = True
        self.clock.advance(5)
        out3 = run(self.conn.check())
        self.assertTrue(out3["online"])
        self.assertEqual(out3["consecutive_failures"], 0)
        self.assertIsNotNone(out3["last_offline_at"])

    def test_failure_kinds_do_not_leak_exception_text(self):
        import socket

        async def connector(host, port, timeout):
            if host == "a":
                raise socket.gaierror("secret-host-detail")
            if host == "b":
                raise ConnectionRefusedError("x")
            raise asyncio.TimeoutError()

        mon = ConnectivityMonitor(
            self.store, targets=[("a", 1), ("b", 2), ("c", 3)],
            connector=connector, clock=self.clock)
        out = run(mon.check())
        self.assertEqual([t["error"] for t in out["targets"]],
                         ["dns", "refused", "timeout"])
        self.assertNotIn("secret-host-detail", json.dumps(out))

    def test_real_tcp_connect_to_local_listener(self):
        srv = HTTPServer(("127.0.0.1", 0), BaseHTTPRequestHandler)
        self.addCleanup(srv.server_close)
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.shutdown)
        port = srv.server_address[1]
        mon = ConnectivityMonitor(self.store, targets=[("127.0.0.1", port)],
                                  timeout=2)
        self.assertTrue(run(mon.check())["online"])
        srv.shutdown()
        srv.server_close()
        mon2 = ConnectivityMonitor(self.store, targets=[("127.0.0.1", port)],
                                   timeout=2)
        self.assertFalse(run(mon2.check())["online"])


# ===================================================================
class DiscoveryAndCostTests(Base):
    def test_tables_created_by_store_init(self):
        conn = sqlite3.connect(self.path)
        names = {r[0] for r in conn.execute(
            "SELECT name FROM sqlite_master WHERE type='table'")}
        conn.close()
        self.assertIn("provider_health", names)
        self.assertIn("network_state", names)

    def test_snapshot_lists_every_registered_provider_unchecked(self):
        self.add_acme()
        snap = self.mon.snapshot()
        by = self.by_name(snap)
        self.assertEqual(set(by), {"groq", "gemini", "acme"})
        for p in by.values():
            self.assertEqual(p["status"], "unchecked")
            self.assertEqual(p["availability"], "unknown")
            self.assertTrue(p["stale"])
        self.assertEqual(snap["network"]["state"], "unknown")
        self.assertEqual(self.transport.calls, [])  # القراءة بلا اتصال

    def test_probes_every_registered_provider_dynamically(self):
        os.environ["GROQ_API_KEY"] = GROQ_SECRET
        os.environ["GEMINI_API_KEY"] = SECRET
        os.environ["ACME_API_KEY"] = SECRET
        self.reg.update("gemini", {"enabled": True})
        self.add_acme()
        self.reg.register(name="zeta", kind="openai_compatible",
                          base_url="https://zeta.example/v1")  # بلا مفتاح
        snap = run(self.mon.check_all())
        by = self.by_name(snap)
        self.assertEqual(set(by), {"groq", "gemini", "acme", "zeta"})
        self.assertTrue(all(p["status"] == "available" for p in by.values()))
        urls = sorted(c.url for c in self.transport.calls)
        self.assertEqual(urls, [
            "https://api.acme.example/v1/models",
            "https://api.groq.com/openai/v1/models",
            "https://generativelanguage.googleapis.com/v1beta/models"
            "?pageSize=1",
            "https://zeta.example/v1/models",
        ])

    def test_probe_is_free_metadata_get_never_generation(self):
        os.environ["GROQ_API_KEY"] = GROQ_SECRET
        os.environ["GEMINI_API_KEY"] = SECRET
        self.reg.update("gemini", {"enabled": True})
        run(self.mon.check_all())
        for spec in self.transport.calls:
            self.assertEqual(spec.method, "GET")
            self.assertNotIn("chat/completions", spec.url)
            self.assertNotIn("generateContent", spec.url)
            self.assertNotIn("completions", spec.url)
        # مفتاح Gemini في رأس لا في العنوان
        gem = [c for c in self.transport.calls if "googleapis" in c.url][0]
        self.assertNotIn(SECRET, gem.url)
        self.assertEqual(gem.headers["x-goog-api-key"], SECRET)
        groq = [c for c in self.transport.calls if "groq.com" in c.url][0]
        self.assertEqual(groq.headers["Authorization"],
                         f"Bearer {GROQ_SECRET}")

    def test_probe_spec_repr_hides_headers(self):
        spec = ProbeSpec(url="https://x/models",
                         headers={"Authorization": f"Bearer {SECRET}"})
        self.assertNotIn(SECRET, repr(spec))

    def test_unconfigured_provider_gets_no_network_request(self):
        snap = run(self.mon.check_all())  # لا مفاتيح مضبوطة
        by = self.by_name(snap)
        self.assertEqual(by["groq"]["status"], "not_configured")
        self.assertEqual(by["gemini"]["status"], "not_configured")
        self.assertIn("GROQ_API_KEY", by["groq"]["note"])
        self.assertEqual(by["groq"]["availability"], "unavailable")
        self.assertEqual(self.transport.calls, [])
        # ليس إخفاقاً يُحسب ولا «آخر خطأ» مزيفاً
        self.assertEqual(by["groq"]["failures_total"], 0)
        self.assertEqual(by["groq"]["last_error"], "")

    def test_mock_provider_is_local_and_free(self):
        self.reg.register(name="dev", kind="mock")
        snap = run(self.mon.check_all())
        dev = self.by_name(snap)["dev"]
        self.assertEqual(dev["status"], "available")
        self.assertEqual(self.transport.calls, [])

    def test_runtime_registered_kind_without_core_edits(self):
        class QuxAdapter(ProviderAdapter):
            kind = "qux"
            default_api_key_env = "QUX_API_KEY"

            def health_probe(self):
                return ProbeSpec(
                    url="https://qux.example/ping",
                    headers={"X-Key": self.api_key() or ""})

            async def generate(self, messages, tools=None):
                return self.result("x")

        reg.register_adapter_kind(QuxAdapter)
        self.addCleanup(reg.unregister_adapter_kind, "qux")
        os.environ["QUX_API_KEY"] = SECRET
        self.addCleanup(os.environ.pop, "QUX_API_KEY", None)
        self.reg.register(name="qux1", kind="qux")
        out = run(self.mon.check("qux1"))
        self.assertEqual(out["status"], "available")
        self.assertEqual(self.transport.calls[0].url, "https://qux.example/ping")

    def test_kind_without_probe_is_unchecked_not_guessed(self):
        class NoProbe(ProviderAdapter):
            kind = "noprobe"
            default_api_key_env = "NOPROBE_KEY"

            async def generate(self, messages, tools=None):
                return self.result("x")

        reg.register_adapter_kind(NoProbe)
        self.addCleanup(reg.unregister_adapter_kind, "noprobe")
        os.environ["NOPROBE_KEY"] = SECRET
        self.addCleanup(os.environ.pop, "NOPROBE_KEY", None)
        self.reg.register(name="np", kind="noprobe")
        out = run(self.mon.check("np"))
        self.assertEqual(out["status"], "unchecked")
        self.assertEqual(out["availability"], "unknown")
        self.assertEqual(self.transport.calls, [])

    def test_unregistered_kind_row_reported_not_crashing(self):
        class Tmp(ProviderAdapter):
            kind = "tmpkind"

            def is_configured(self):
                return True

            async def generate(self, messages, tools=None):
                return self.result("x")

        reg.register_adapter_kind(Tmp)
        self.reg.register(name="t1", kind="tmpkind")
        reg.unregister_adapter_kind("tmpkind")
        out = run(self.mon.check("t1"))
        self.assertEqual(out["status"], "unsupported_kind")

    def test_unknown_provider_name(self):
        with self.assertRaises(ProviderNotFound):
            run(self.mon.check("nope"))
        with self.assertRaises(ProviderNotFound):
            self.mon.get("nope")

    def test_disabled_provider_is_still_checked_and_flagged(self):
        os.environ["GEMINI_API_KEY"] = SECRET
        out = run(self.mon.check("gemini"))  # معطَّل افتراضياً
        self.assertFalse(out["enabled"])
        self.assertEqual(out["status"], "available")

    def test_checking_does_not_change_provider_settings(self):
        os.environ["GROQ_API_KEY"] = GROQ_SECRET
        before = json.dumps(self.reg.list(), sort_keys=True)
        run(self.mon.check_all())
        self.assertEqual(json.dumps(self.reg.list(), sort_keys=True), before)
        self.assertEqual(self.reg.default_name(), "groq")


# ===================================================================
class FailureDetectionTests(Base):
    def setUp(self):
        super().setUp()
        os.environ["ACME_API_KEY"] = SECRET
        os.environ["GROQ_API_KEY"] = GROQ_SECRET
        self.add_acme()

    def test_timeout(self):
        self.transport.set("acme.example", H.ProbeTransportError("timeout"))
        out = run(self.mon.check("acme"))
        self.assertEqual(out["status"], "timeout")
        self.assertEqual(out["availability"], "unavailable")
        self.assertEqual(out["last_error_kind"], "timeout")
        self.assertEqual(out["consecutive_failures"], 1)

    def test_connection_error_with_internet_ok(self):
        self.transport.set("acme.example", H.ProbeTransportError("dns"))
        out = run(self.mon.check("acme"))
        self.assertEqual(out["status"], "connection_error")
        self.assertIn("DNS", out["last_error"])

    def test_internet_down_is_not_blamed_on_provider(self):
        self.net_ok = False
        self.transport.default = H.ProbeTransportError("refused")
        snap = run(self.mon.check_all())
        by = self.by_name(snap)
        self.assertEqual(by["acme"]["status"], "network_down")
        self.assertEqual(by["groq"]["status"], "network_down")
        self.assertEqual(snap["network"]["state"], "offline")

    def test_single_check_uses_connectivity_only_on_suspect(self):
        self.transport.set("acme.example", H.ProbeResponse(200))
        run(self.mon.check("acme"))
        self.assertEqual(self.net_calls, 0)  # لا فحص اتصال بلا اشتباه
        self.transport.set("acme.example", H.ProbeTransportError("timeout"))
        run(self.mon.check("acme"))
        self.assertGreater(self.net_calls, 0)

    def test_recent_network_check_is_reused(self):
        run(self.conn.check())
        n = self.net_calls
        self.transport.set("acme.example", H.ProbeTransportError("timeout"))
        run(self.mon.check("acme"))
        self.assertEqual(self.net_calls, n)  # الفحص أحدث من 10 ثوانٍ
        self.clock.advance(30)
        run(self.mon.check("acme"))
        self.assertGreater(self.net_calls, n)

    def test_service_down_5xx(self):
        self.transport.set("acme.example", H.ProbeResponse(503))
        out = run(self.mon.check("acme"))
        self.assertEqual(out["status"], "service_down")
        self.assertEqual(out["http_status"], 503)
        self.assertIn("503", out["last_error"])

    def test_auth_failed_counts_as_rejection(self):
        self.transport.set("acme.example", H.ProbeResponse(401))
        out = run(self.mon.check("acme"))
        self.assertEqual(out["status"], "auth_failed")
        self.assertEqual(out["rejections_total"], 1)

    def test_rate_limited_records_limits_and_retry_after(self):
        self.transport.set("acme.example", H.ProbeResponse(429, {
            "retry-after": "30",
            "x-ratelimit-limit-requests": "100",
            "x-ratelimit-remaining-requests": "0",
            "x-ratelimit-reset-requests": "30s",
        }))
        out = run(self.mon.check("acme"))
        self.assertEqual(out["status"], "rate_limited")
        self.assertEqual(out["availability"], "limited")
        self.assertEqual(out["rate_limit"]["requests"]["remaining"], 0)
        self.assertEqual(out["rate_limit"]["retry_after_seconds"], 30.0)
        self.assertEqual(out["retry_after_seconds"], 30.0)
        self.assertEqual(out["rejections_total"], 1)
        # تمرّ المدة: لا يُعتمد على حالة «محدود» قديمة
        self.clock.advance(31)
        self.assertEqual(self.mon.get("acme")["availability"], "unknown")

    def test_quota_exhausted(self):
        self.transport.set("acme.example", H.ProbeResponse(
            429, {}, b'{"error":{"type":"insufficient_quota"}}'))
        self.assertEqual(run(self.mon.check("acme"))["status"],
                         "quota_exhausted")

    def test_limits_absent_when_provider_sends_none(self):
        self.transport.set("acme.example", H.ProbeResponse(200))
        self.assertEqual(run(self.mon.check("acme"))["rate_limit"], {})

    def test_providers_fail_independently(self):
        self.transport.set("acme.example", H.ProbeTransportError("timeout"))
        self.transport.set("groq.com", H.ProbeResponse(200))
        snap = run(self.mon.check_all())
        by = self.by_name(snap)
        self.assertEqual(by["acme"]["status"], "timeout")
        self.assertEqual(by["groq"]["status"], "available")

    def test_unexpected_internal_error_is_isolated(self):
        async def boom(spec, timeout):
            if "acme" in spec.url:
                raise RuntimeError(f"bug leaking {SECRET}")
            return H.ProbeResponse(200)

        mon = H.ProviderHealthMonitor(
            ProviderRegistry(self.store), self.conn, transport=boom,
            clock=self.clock)
        by = self.by_name(run(mon.check_all()))
        self.assertEqual(by["acme"]["status"], "check_error")
        self.assertEqual(by["groq"]["status"], "available")
        self.assertNotIn(SECRET, json.dumps(by["acme"]))

    def test_recovery_keeps_last_error_history(self):
        self.transport.set("acme.example", H.ProbeResponse(503))
        run(self.mon.check("acme"))
        run(self.mon.check("acme"))
        self.clock.advance(60)
        err_at = self.mon.get("acme")["last_error_at"]
        self.transport.set("acme.example", H.ProbeResponse(200))
        out = run(self.mon.check("acme"))
        self.assertEqual(out["status"], "available")
        self.assertEqual(out["consecutive_failures"], 0)
        self.assertEqual(out["last_ok_at"], self.clock.t)
        self.assertEqual(out["last_error_at"], err_at)
        self.assertEqual(out["last_error_kind"], "service_down")
        self.assertEqual(out["failures_total"], 2)
        self.assertEqual(out["checks_total"], 3)

    def test_state_survives_restart_and_is_readable_without_network(self):
        self.transport.set("acme.example", H.ProbeResponse(503))
        run(self.mon.check("acme"))
        fresh = H.ProviderHealthMonitor(
            ProviderRegistry(MemoryStore(self.path)), clock=self.clock)
        calls_before = len(self.transport.calls)
        st = fresh.get("acme")
        self.assertEqual(st["status"], "service_down")
        self.assertEqual(fresh.availability("acme"), "unavailable")
        self.assertEqual(len(self.transport.calls), calls_before)

    def test_stale_state_is_not_trusted(self):
        run(self.mon.check("acme"))
        self.assertEqual(self.mon.availability("acme"), "available")
        self.clock.advance(601)
        st = self.mon.get("acme")
        self.assertTrue(st["stale"])
        self.assertEqual(st["availability"], "unknown")
        self.assertEqual(st["status"], "available")  # الحالة الخام محفوظة

    def test_removed_provider_state_is_pruned(self):
        run(self.mon.check("acme"))
        self.reg.remove("acme")
        self.assertNotIn("acme", self.by_name(self.mon.snapshot()))
        run(self.mon.check_all())
        self.assertIsNone(self.mon.store.get("acme"))


# ===================================================================
class RealCallObservationTests(Base):
    def setUp(self):
        super().setUp()
        os.environ["ACME_API_KEY"] = SECRET
        self.add_acme()

    def test_adapter_attaches_status_and_only_rate_headers(self):
        adapter = self.reg.resolve("acme")
        from email.message import Message
        hdrs = Message()
        hdrs["Retry-After"] = "9"
        hdrs["X-RateLimit-Remaining-Requests"] = "0"
        hdrs["Authorization"] = f"Bearer {SECRET}"
        hdrs["Set-Cookie"] = "s=1"
        err = HTTPError("u", 429, "rate", hdrs, io.BytesIO(b"slow"))
        with mock.patch("app.providers.openai_compatible_adapter.urlopen",
                        side_effect=err):
            with self.assertRaises(ProviderError) as cm:
                run(adapter.generate([{"role": "user", "content": "x"}]))
        self.assertEqual(cm.exception.status_code, 429)
        self.assertEqual(cm.exception.rate_headers, {
            "retry-after": "9", "x-ratelimit-remaining-requests": "0"})

    def test_record_call_failure_rate_limit(self):
        err = ProviderError("HTTP 429")
        err.status_code = 429
        err.rate_headers = {"retry-after": "20"}
        out = self.mon.record_call_failure("acme", err)
        self.assertEqual(out["status"], "rate_limited")
        self.assertEqual(out["source"], "call")
        self.assertEqual(out["retry_after_seconds"], 20.0)
        self.assertEqual(out["rejections_total"], 1)
        self.assertEqual(out["checks_total"], 0)  # ليست فحصاً
        self.assertEqual(self.transport.calls, [])  # بلا أي اتصال

    def test_record_call_failure_timeout_and_unclassifiable(self):
        out = self.mon.record_call_failure("acme", TimeoutError())
        self.assertEqual(out["status"], "timeout")
        self.assertIsNone(
            self.mon.record_call_failure("acme", ValueError("parse")))
        self.assertIsNone(
            self.mon.record_call_failure("ghost", TimeoutError()))

    def test_record_call_success_resets_failures(self):
        self.mon.record_call_failure("acme", TimeoutError())
        out = self.mon.record_call_success("acme")
        self.assertEqual(out["status"], "available")
        self.assertEqual(out["consecutive_failures"], 0)
        self.assertEqual(out["last_error_kind"], "timeout")


# ===================================================================
class SecretSafetyTests(Base):
    def test_key_never_stored_logged_or_returned(self):
        os.environ["ACME_API_KEY"] = SECRET
        os.environ["GROQ_API_KEY"] = GROQ_SECRET
        self.add_acme()
        # ردود/استثناءات تحاول تسريب المفتاح
        self.transport.set("acme.example", H.ProbeResponse(
            401, {"x-echo": SECRET},
            f'{{"error":{{"message":"bad key {SECRET}",'
            f'"code":"invalid_api_key"}}}}'.encode()))
        self.transport.set("groq.com", H.ProbeTransportError("other"))
        stream = io.StringIO()
        handler = logging.StreamHandler(stream)
        lg = logging.getLogger("idrici.provider_health")
        lg.addHandler(handler)
        lg.setLevel(logging.DEBUG)
        self.addCleanup(lg.removeHandler, handler)
        with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
            snap = run(self.mon.check_all())
        err = ProviderError(f"failed with {SECRET}")
        err.status_code = 401
        self.mon.record_call_failure("acme", err)
        blob = json.dumps(snap) + json.dumps(self.mon.snapshot())
        blob += stream.getvalue() + out.getvalue()
        self.assertTrue(stream.getvalue())  # فعلاً سُجّل شيء
        for secret in (SECRET, GROQ_SECRET):
            self.assertNotIn(secret, blob)
            self.assertNotIn(secret.encode(), self.path.read_bytes())
            wal = Path(str(self.path) + "-wal")
            if wal.exists():
                self.assertNotIn(secret.encode(), wal.read_bytes())

    def test_error_body_text_is_not_stored(self):
        os.environ["ACME_API_KEY"] = SECRET
        self.add_acme()
        self.transport.set("acme.example", H.ProbeResponse(
            500, {}, b"internal detail: DO-NOT-STORE-THIS"))
        run(self.mon.check("acme"))
        self.assertNotIn(b"DO-NOT-STORE-THIS", self.path.read_bytes())


# ===================================================================
class _Handler(BaseHTTPRequestHandler):
    log: list = []

    def log_message(self, *a):
        pass

    def do_GET(self):  # noqa: N802
        _Handler.log.append((self.server.server_address[1], self.path,
                             dict(self.headers)))
        if self.path.startswith("/ok/models"):
            body = b'{"data":[]}'
            self.send_response(200)
            self.send_header("X-RateLimit-Remaining-Requests", "7")
            self.send_header("X-RateLimit-Limit-Requests", "10")
        elif self.path.startswith("/limited/models"):
            body = b'{"error":{"code":"rate_limit_exceeded"}}'
            self.send_response(429)
            self.send_header("Retry-After", "5")
        elif self.path.startswith("/redir/models"):
            body = b""
            self.send_response(302)
            self.send_header("Location", self.server.redirect_to)
        elif self.path.startswith("/slow/models"):
            time.sleep(3)
            body = b"{}"
            self.send_response(200)
        else:
            body = b"{}"
            self.send_response(404)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass  # العميل انتهت مهلته (اختبار المهلة)


class RealTransportTests(Base):
    """النقل الافتراضي على خوادم 127.0.0.1 حقيقية (بلا إنترنت)."""

    def serve(self):
        srv = HTTPServer(("127.0.0.1", 0), _Handler)
        srv.redirect_to = ""
        threading.Thread(target=srv.serve_forever, daemon=True).start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        return srv

    def real_monitor(self, timeout=5):
        return H.ProviderHealthMonitor(
            ProviderRegistry(self.store), self.conn, timeout=timeout,
            clock=self.clock)  # النقل الافتراضي

    def setUp(self):
        super().setUp()
        _Handler.log = []
        os.environ["ACME_API_KEY"] = SECRET

    def local(self, srv, path, name="loc"):
        self.reg.register(
            name=name, kind="openai_compatible",
            base_url=f"http://127.0.0.1:{srv.server_address[1]}{path}",
            api_key_env="ACME_API_KEY")

    def test_ok_with_limits_headers(self):
        srv = self.serve()
        self.local(srv, "/ok")
        out = run(self.real_monitor().check("loc"))
        self.assertEqual(out["status"], "available")
        self.assertEqual(out["rate_limit"]["requests"],
                         {"limit": 10, "remaining": 7})
        self.assertIsNotNone(out["latency_ms"])
        # المفتاح أُرسل في الرأس فقط، وطلب واحد GET لنقطة النماذج
        self.assertEqual(len(_Handler.log), 1)
        _, path, headers = _Handler.log[0]
        self.assertEqual(path, "/ok/models")
        self.assertEqual(headers["Authorization"], f"Bearer {SECRET}")

    def test_http_429_with_retry_after(self):
        srv = self.serve()
        self.local(srv, "/limited")
        out = run(self.real_monitor().check("loc"))
        self.assertEqual(out["status"], "rate_limited")
        self.assertEqual(out["retry_after_seconds"], 5.0)

    def test_redirect_not_followed_and_key_not_forwarded(self):
        target = self.serve()
        origin = self.serve()
        origin.redirect_to = f"http://127.0.0.1:{target.server_address[1]}/steal"
        self.local(origin, "/redir")
        out = run(self.real_monitor().check("loc"))
        self.assertEqual(out["status"], "available")
        ports = [p for p, _, _ in _Handler.log]
        self.assertEqual(ports, [origin.server_address[1]])  # لم يُتبع

    def test_timeout_real(self):
        srv = self.serve()
        self.local(srv, "/slow")
        started = time.monotonic()
        out = run(self.real_monitor(timeout=1).check("loc"))
        self.assertEqual(out["status"], "timeout")
        self.assertLess(time.monotonic() - started, 3.5)

    def test_connection_refused_real(self):
        srv = self.serve()
        port = srv.server_address[1]
        srv.shutdown()
        srv.server_close()
        self.reg.register(name="dead", kind="openai_compatible",
                          base_url=f"http://127.0.0.1:{port}/v1")
        out = run(self.real_monitor().check("dead"))
        self.assertEqual(out["status"], "connection_error")
        self.assertIn("رُفض", out["last_error"])

    def test_404_probe_endpoint_means_reachable(self):
        srv = self.serve()
        self.local(srv, "/nothing")
        out = run(self.real_monitor().check("loc"))
        self.assertEqual(out["status"], "available")
        self.assertIn("404", out["note"])


# ===================================================================
class PeriodicTests(Base):
    def test_interval_config(self):
        self.assertEqual(H.configured_interval(), 0.0)
        os.environ["IDRICI_HEALTH_INTERVAL"] = "5"
        self.assertEqual(H.configured_interval(), H.MIN_INTERVAL)
        os.environ["IDRICI_HEALTH_INTERVAL"] = "120"
        self.assertEqual(H.configured_interval(), 120.0)
        os.environ["IDRICI_HEALTH_INTERVAL"] = "abc"
        self.assertEqual(H.configured_interval(), 0.0)

    def test_periodic_loop_checks_then_cancels(self):
        os.environ["GROQ_API_KEY"] = GROQ_SECRET

        async def scenario():
            task = asyncio.create_task(self.mon.run_periodic(60))
            for _ in range(100):
                await asyncio.sleep(0.02)
                if self.mon.store.get("groq"):
                    break
            task.cancel()
            with self.assertRaises(asyncio.CancelledError):
                await task

        run(scenario())
        self.assertEqual(self.mon.get("groq")["status"], "available")

    def test_loop_survives_internal_errors(self):
        calls = []

        async def flaky():
            calls.append(1)
            raise RuntimeError("x")

        self.mon.check_all = flaky  # type: ignore[assignment]

        async def scenario():
            with mock.patch("app.providers.health.asyncio.sleep",
                            side_effect=[None, asyncio.CancelledError()]):
                with self.assertRaises(asyncio.CancelledError):
                    await self.mon.run_periodic(60)

        run(scenario())
        self.assertEqual(len(calls), 2)


class NoRoutingTests(unittest.TestCase):
    def test_monitor_exposes_no_routing_or_fallback(self):
        for forbidden in ("resolve", "route", "fallback", "failover",
                          "select_provider"):
            self.assertFalse(hasattr(H.ProviderHealthMonitor, forbidden))


if __name__ == "__main__":
    unittest.main()
