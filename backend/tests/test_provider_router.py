"""اختبارات محرك اختيار المزود (B107 — الجزء 1).

تُشغَّل بـ unittest (لا pytest ولا FastAPI ولا إنترنت؛ الشبكة محاكاة):
    cd backend && python3 -m unittest tests.test_provider_router -v
"""
import asyncio
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.memory import MemoryStore  # noqa: E402
from app.providers import health as H  # noqa: E402
from app.providers import registry as reg_mod  # noqa: E402
from app.providers import router as R  # noqa: E402
from app.providers.base import (  # noqa: E402
    ProviderAdapter,
    ProviderCapabilities,
    ProviderConfigError,
    ProviderDisabled,
    ProviderNotFound,
)
from app.providers.connectivity import ConnectivityMonitor  # noqa: E402
from app.providers.registry import ProviderRegistry  # noqa: E402
from app.providers.router import (  # noqa: E402
    NEED_NONE,
    NEED_PREFERRED,
    NEED_REQUIRED,
    NoSuitableProvider,
    ProviderRouter,
    TaskRequirements,
)

SECRET = "sk-test-SECRET-VALUE-991"
GROQ_SECRET = "gsk_GROQSECRETVALUE123456"
ENV_KEYS = ("IDRICI_PROVIDER", "GROQ_API_KEY", "GEMINI_API_KEY",
            "ACME_API_KEY", "BETA_API_KEY", "GROQ_VISION_MODEL",
            "GROQ_MODEL")

IMAGE_MESSAGES = [{"role": "user", "content": [
    {"type": "text", "text": "ما هذا؟"},
    {"type": "image_url",
     "image_url": {"url": "data:image/jpeg;base64,QUJD"}},
]}]
TEXT_MESSAGES = [{"role": "user", "content": "مرحباً"}]


class Clock:
    def __init__(self, start=1_000_000.0):
        self.t = start

    def __call__(self):
        return self.t

    def advance(self, seconds):
        self.t += seconds


class FakeTransport:
    def __init__(self):
        self.calls = []
        self.by_host = {}

    def set(self, host_part, response):
        self.by_host[host_part] = response

    async def __call__(self, spec, timeout):
        self.calls.append(spec)
        for part, resp in self.by_host.items():
            if part in spec.url:
                return resp
        return H.ProbeResponse(200)


class TextOnlyAdapter(ProviderAdapter):
    """نوع مسجَّل وقت التشغيل بلا رؤية (يثبت أن المحرك لا يحصر الأنواع)."""

    kind = "textonly"
    default_label = "Text only"
    default_api_key_env = "BETA_API_KEY"

    @property
    def capabilities(self):
        return ProviderCapabilities(text=True, vision=False, tools=False)

    async def generate(self, messages, tools=None):
        return self.result("نص")


class ToolsAdapter(ProviderAdapter):
    kind = "toolsy"
    default_label = "Toolsy"
    local_only = True

    def is_configured(self):
        return True

    @property
    def capabilities(self):
        return ProviderCapabilities(text=True, vision=False, tools=True)

    async def generate(self, messages, tools=None):
        return self.result("أداة")


def run(coro):
    return asyncio.run(coro)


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

        async def connector(host, port, timeout):
            return None

        self.conn = ConnectivityMonitor(
            self.store, targets=[("1.1.1.1", 443)], connector=connector,
            clock=self.clock)
        self.mon = H.ProviderHealthMonitor(
            self.reg, self.conn, transport=self.transport, timeout=5,
            max_age=600, clock=self.clock)
        self.router = ProviderRouter(self.reg, self.mon)
        # Groq مضبوط افتراضياً في معظم الاختبارات.
        os.environ["GROQ_API_KEY"] = GROQ_SECRET

    def _restore_env(self):
        for k, v in self._saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        reg_mod.unregister_adapter_kind("textonly")
        reg_mod.unregister_adapter_kind("toolsy")

    def add_acme(self, **kw):
        args = dict(name="acme", kind="openai_compatible",
                    base_url="https://api.acme.example/v1",
                    api_key_env="ACME_API_KEY", model="acme-1",
                    vision_model="acme-v")
        args.update(kw)
        os.environ.setdefault("ACME_API_KEY", SECRET)
        return self.reg.register(**args)

    def pick(self, req=None, **kw):
        return self.router.select(req, **kw)


# ===================================================================
class RequirementsTests(Base):
    def test_defaults_are_text_only(self):
        req = TaskRequirements()
        self.assertEqual(req.to_dict(),
                         {"text": "required", "vision": "none",
                          "tools": "none"})

    def test_invalid_need_rejected(self):
        with self.assertRaises(ValueError):
            TaskRequirements(vision="maybe")

    def test_from_messages_detects_image_as_preferred(self):
        req = TaskRequirements.from_messages(IMAGE_MESSAGES)
        self.assertEqual(req.vision, NEED_PREFERRED)
        self.assertEqual(req.tools, NEED_NONE)

    def test_from_messages_text_has_no_vision_need(self):
        req = TaskRequirements.from_messages(TEXT_MESSAGES)
        self.assertEqual(req.vision, NEED_NONE)

    def test_from_messages_tools_and_override(self):
        req = TaskRequirements.from_messages(
            IMAGE_MESSAGES, [{"name": "t"}], vision_need=NEED_REQUIRED)
        self.assertEqual(req.vision, NEED_REQUIRED)
        self.assertEqual(req.tools, NEED_PREFERRED)


# ===================================================================
class DefaultProviderTests(Base):
    def test_groq_is_the_default_choice(self):
        sel = self.pick()
        self.assertEqual(sel.name, "groq")
        self.assertEqual(sel.mode, R.MODE_AUTO)
        self.assertEqual(sel.adapter.kind, "groq")
        self.assertFalse(sel.degraded)

    def test_matches_b105_resolve_without_health_data(self):
        self.assertEqual(self.pick().name, self.reg.resolve().name)

    def test_no_health_monitor_still_selects(self):
        sel = ProviderRouter(self.reg).select()
        self.assertEqual(sel.name, "groq")
        self.assertEqual(sel.availability, "unknown")

    def test_default_follows_user_change(self):
        self.add_acme()
        self.reg.set_default("acme")
        self.assertEqual(self.pick().name, "acme")

    def test_default_without_key_is_skipped_for_configured(self):
        os.environ.pop("GROQ_API_KEY")
        self.add_acme()
        sel = self.pick()
        self.assertEqual(sel.name, "acme")
        groq = next(d for d in sel.considered if d.name == "groq")
        self.assertIn(R.R_NOT_CONFIGURED, groq.excluded_by)

    def test_no_selection_makes_network_calls(self):
        self.add_acme()
        self.pick()
        self.pick(TaskRequirements(vision=NEED_REQUIRED))
        self.assertEqual(self.transport.calls, [])


# ===================================================================
class CapabilityTests(Base):
    def test_required_vision_skips_text_only_default(self):
        reg_mod.register_adapter_kind(TextOnlyAdapter)
        os.environ["BETA_API_KEY"] = SECRET
        self.reg.register("plain", "textonly", make_default=False)
        self.reg.set_default("plain")
        sel = self.pick(TaskRequirements(vision=NEED_REQUIRED))
        self.assertEqual(sel.name, "groq")
        plain = next(d for d in sel.considered if d.name == "plain")
        self.assertIn(R.R_NO_VISION, plain.excluded_by)

    def test_preferred_vision_picks_vision_capable_over_default(self):
        reg_mod.register_adapter_kind(TextOnlyAdapter)
        os.environ["BETA_API_KEY"] = SECRET
        self.reg.register("plain", "textonly")
        self.reg.set_default("plain")
        sel = self.pick(TaskRequirements(vision=NEED_PREFERRED))
        self.assertEqual(sel.name, "groq")
        self.assertFalse(sel.degraded)

    def test_preferred_vision_does_not_reject_text_only(self):
        """سلوك B105: مزود بلا رؤية يظل صالحاً لطلب بصورة (يُتجاهل المرفق)."""
        reg_mod.register_adapter_kind(TextOnlyAdapter)
        os.environ["BETA_API_KEY"] = SECRET
        os.environ.pop("GROQ_API_KEY")
        self.reg.register("plain", "textonly")
        sel = self.pick(TaskRequirements.from_messages(IMAGE_MESSAGES))
        self.assertEqual(sel.name, "plain")
        self.assertTrue(any("الصور" in w for w in sel.warnings))

    def test_required_vision_without_any_capable_provider_errors(self):
        reg_mod.register_adapter_kind(TextOnlyAdapter)
        os.environ["BETA_API_KEY"] = SECRET
        os.environ.pop("GROQ_API_KEY")
        self.reg.register("plain", "textonly")
        with self.assertRaises(NoSuitableProvider) as cm:
            self.pick(TaskRequirements(vision=NEED_REQUIRED))
        self.assertTrue(cm.exception.decisions)
        self.assertIn("plain", str(cm.exception))

    def test_vision_capability_follows_effective_vision_model(self):
        """قدرة الرؤية في مزود عام تتبع وجود نموذج رؤية فعلي لا اسم النوع."""
        os.environ.pop("GROQ_API_KEY")
        self.add_acme(name="novis", vision_model="")
        with self.assertRaises(NoSuitableProvider):
            self.pick(TaskRequirements(vision=NEED_REQUIRED))
        self.reg.update("novis", {"vision_model": "v-1"})
        self.assertEqual(
            self.pick(TaskRequirements(vision=NEED_REQUIRED)).name, "novis")

    def test_required_tools_selects_native_tools_provider(self):
        reg_mod.register_adapter_kind(ToolsAdapter)
        self.reg.register("tooly", "toolsy")
        sel = self.pick(TaskRequirements(tools=NEED_REQUIRED))
        self.assertEqual(sel.name, "tooly")

    def test_preferred_tools_prefers_but_keeps_default_when_none(self):
        sel = self.pick(TaskRequirements(tools=NEED_PREFERRED))
        self.assertEqual(sel.name, "groq")
        self.assertTrue(any("الأدوات" in w for w in sel.warnings))

    def test_required_tools_none_capable_errors(self):
        with self.assertRaises(NoSuitableProvider):
            self.pick(TaskRequirements(tools=NEED_REQUIRED))


# ===================================================================
class PriorityAndSettingsTests(Base):
    def setUp(self):
        super().setUp()
        reg_mod.register_adapter_kind(TextOnlyAdapter)
        os.environ["BETA_API_KEY"] = SECRET

    def test_priority_option_is_accepted_and_bounded(self):
        info = self.add_acme(options={"priority": 5})
        self.assertEqual(info["options"], {"priority": 5})
        with self.assertRaises(ProviderConfigError):
            self.add_acme(name="acme2", options={"priority": -1})
        with self.assertRaises(ProviderConfigError):
            self.add_acme(name="acme3", options={"priority": 5000})
        with self.assertRaises(ProviderConfigError):
            self.add_acme(name="acme4", options={"priority": "high"})

    def test_priority_listed_in_kinds(self):
        kinds = {k["kind"]: k for k in reg_mod.adapter_kinds()}
        self.assertIn("priority", kinds["groq"]["options"])
        self.assertIn("priority", kinds["openai_compatible"]["options"])

    def test_default_beats_priority_when_eligible(self):
        self.add_acme(options={"priority": 1})
        self.assertEqual(self.pick().name, "groq")

    def test_lower_priority_number_wins_when_default_ineligible(self):
        os.environ.pop("GROQ_API_KEY")
        self.add_acme(name="slow", options={"priority": 50})
        self.add_acme(name="fast", options={"priority": 10})
        self.add_acme(name="mid")  # الأولوية الافتراضية 100
        sel = self.pick()
        self.assertEqual(sel.name, "fast")
        order = [d.name for d in sel.considered if d.eligible]
        self.assertEqual(order, ["fast", "slow", "mid"])

    def test_priority_update_changes_choice(self):
        os.environ.pop("GROQ_API_KEY")
        self.add_acme(name="a")
        self.add_acme(name="b")
        self.assertEqual(self.pick().name, "a")  # تساوٍ: الاسم
        self.reg.update("b", {"options": {"priority": 1}})
        self.assertEqual(self.pick().name, "b")

    def test_disabled_provider_never_chosen_automatically(self):
        os.environ.pop("GROQ_API_KEY")
        self.add_acme(options={"priority": 0})
        self.reg.update("acme", {"enabled": False})
        with self.assertRaises(NoSuitableProvider) as cm:
            self.pick()
        acme = next(d for d in cm.exception.decisions if d.name == "acme")
        self.assertIn(R.R_DISABLED, acme.excluded_by)

    def test_dynamic_kind_registered_at_runtime_is_considered(self):
        os.environ.pop("GROQ_API_KEY")
        self.reg.register("plain", "textonly")
        self.assertEqual(self.pick().name, "plain")

    def test_unregistered_kind_row_is_excluded_not_fatal(self):
        self.reg.register("plain", "textonly", options={"priority": 0})
        reg_mod.unregister_adapter_kind("textonly")
        sel = self.pick()
        self.assertEqual(sel.name, "groq")
        plain = next(d for d in sel.considered if d.name == "plain")
        self.assertIn(R.R_KIND_UNREGISTERED, plain.excluded_by)


# ===================================================================
class ExplicitAndOperatorTests(Base):
    def test_explicit_name_is_respected(self):
        self.add_acme()
        sel = self.pick(name="acme")
        self.assertEqual((sel.name, sel.mode), ("acme", R.MODE_EXPLICIT))

    def test_explicit_is_case_insensitive(self):
        self.add_acme()
        self.assertEqual(self.pick(name=" ACME ").name, "acme")

    def test_explicit_unknown_is_not_found(self):
        with self.assertRaises(ProviderNotFound):
            self.pick(name="nope")

    def test_explicit_disabled_is_rejected_like_b105(self):
        with self.assertRaises(ProviderDisabled):
            self.pick(name="gemini")

    def test_explicit_capability_mismatch_is_not_silently_replaced(self):
        reg_mod.register_adapter_kind(TextOnlyAdapter)
        os.environ["BETA_API_KEY"] = SECRET
        self.reg.register("plain", "textonly")
        with self.assertRaises(NoSuitableProvider):
            self.pick(TaskRequirements(vision=NEED_REQUIRED), name="plain")

    def test_explicit_unconfigured_still_returned_with_warning(self):
        os.environ.pop("GROQ_API_KEY")
        sel = self.pick(name="groq")
        self.assertEqual(sel.name, "groq")
        self.assertTrue(any("ناقص" in w for w in sel.warnings))

    def test_explicit_ignores_bad_health_but_warns_and_marks_degraded(self):
        self.transport.set("api.groq.com", H.ProbeResponse(503))
        run(self.mon.check_all())
        sel = self.pick(name="groq")
        self.assertEqual(sel.name, "groq")
        self.assertTrue(sel.degraded)

    def test_operator_env_is_respected_even_if_disabled(self):
        os.environ["IDRICI_PROVIDER"] = "gemini"
        sel = self.pick()
        self.assertEqual((sel.name, sel.mode), ("gemini", R.MODE_OPERATOR))

    def test_operator_env_kind_without_row(self):
        self.reg.remove("gemini")
        os.environ["IDRICI_PROVIDER"] = "mock"
        sel = self.pick()
        self.assertEqual(sel.mode, R.MODE_OPERATOR)
        self.assertEqual(sel.adapter.kind, "mock")

    def test_operator_env_unknown_falls_to_auto(self):
        os.environ["IDRICI_PROVIDER"] = "zzz"
        sel = self.pick()
        self.assertEqual((sel.name, sel.mode), ("groq", R.MODE_AUTO))

    def test_operator_pin_not_replaced_when_capability_missing(self):
        reg_mod.register_adapter_kind(TextOnlyAdapter)
        os.environ["BETA_API_KEY"] = SECRET
        self.reg.register("plain", "textonly")
        os.environ["IDRICI_PROVIDER"] = "plain"
        with self.assertRaises(NoSuitableProvider):
            self.pick(TaskRequirements(vision=NEED_REQUIRED))

    def test_explicit_beats_operator_env(self):
        self.add_acme()
        os.environ["IDRICI_PROVIDER"] = "gemini"
        self.assertEqual(self.pick(name="acme").name, "acme")


# ===================================================================
class HealthBindingTests(Base):
    def setUp(self):
        super().setUp()
        self.add_acme(options={"priority": 10})

    def check(self):
        run(self.mon.check_all())

    def test_unavailable_default_is_skipped_for_available_one(self):
        self.transport.set("api.groq.com", H.ProbeResponse(503))
        self.check()
        sel = self.pick()
        self.assertEqual(sel.name, "acme")
        groq = next(d for d in sel.considered if d.name == "groq")
        self.assertEqual(groq.availability, "unavailable")
        self.assertFalse(sel.degraded)

    def test_rate_limited_default_is_demoted(self):
        self.transport.set("api.groq.com", H.ProbeResponse(
            429, {"retry-after": "120"}))
        self.check()
        sel = self.pick()
        self.assertEqual(sel.name, "acme")
        groq = next(d for d in sel.considered if d.name == "groq")
        self.assertEqual(groq.availability, "limited")
        self.assertEqual(groq.retry_after_seconds, 120.0)

    def test_auth_failed_provider_is_demoted(self):
        self.transport.set("api.groq.com", H.ProbeResponse(401))
        self.check()
        self.assertEqual(self.pick().name, "acme")

    def test_unknown_health_does_not_displace_default(self):
        """غياب الفحص ليس عطلاً: لا يتفوق مزود مفحوص على الافتراضي المجهول."""
        self.transport.set("api.acme.example", H.ProbeResponse(200))
        run(self.mon.check("acme"))
        sel = self.pick()
        self.assertEqual(sel.name, "groq")
        self.assertEqual(sel.availability, "unknown")

    def test_available_default_stays_chosen(self):
        self.check()
        self.assertEqual(self.pick().name, "groq")

    def test_stale_failure_expires_back_to_default(self):
        self.transport.set("api.groq.com", H.ProbeResponse(503))
        self.check()
        self.assertEqual(self.pick().name, "acme")
        self.clock.advance(601)
        self.assertEqual(self.pick().name, "groq")

    def test_recovery_returns_to_default(self):
        self.transport.set("api.groq.com", H.ProbeResponse(503))
        self.check()
        self.assertEqual(self.pick().name, "acme")
        self.transport.set("api.groq.com", H.ProbeResponse(200))
        self.check()
        self.assertEqual(self.pick().name, "groq")

    def test_all_unavailable_picks_least_bad_and_marks_degraded(self):
        self.transport.set("api.groq.com", H.ProbeResponse(503))
        self.transport.set("api.acme.example", H.ProbeResponse(503))
        self.check()
        sel = self.pick()
        self.assertEqual(sel.name, "groq")  # الافتراضي داخل الفئة
        self.assertTrue(sel.degraded)
        self.assertTrue(any("الأقل سوءاً" in w for w in sel.warnings))

    def test_limited_beats_unavailable(self):
        self.transport.set("api.groq.com", H.ProbeResponse(503))
        self.transport.set("api.acme.example", H.ProbeResponse(
            429, {"retry-after": "60"}))
        self.check()
        sel = self.pick()
        self.assertEqual(sel.name, "acme")
        self.assertTrue(sel.degraded)

    def test_unavailable_does_not_override_capability_rules(self):
        self.transport.set("api.acme.example", H.ProbeResponse(503))
        self.check()
        sel = self.pick(TaskRequirements(vision=NEED_REQUIRED))
        self.assertEqual(sel.name, "groq")

    def test_real_call_failure_recorded_by_b106_affects_selection(self):
        class Boom(Exception):
            status_code = 429
            rate_headers = {"retry-after": "300"}

        self.mon.record_call_failure("groq", Boom())
        self.assertEqual(self.pick().name, "acme")

    def test_health_read_failure_does_not_block_selection(self):
        class Broken:
            def snapshot(self):
                raise RuntimeError("db locked")

        sel = ProviderRouter(self.reg, Broken()).select()
        self.assertEqual(sel.name, "groq")
        groq = next(d for d in sel.considered if d.name == "groq")
        self.assertIn(R.N_HEALTH_UNREADABLE, groq.notes)

    def test_local_only_mock_is_available_without_network(self):
        os.environ.pop("GROQ_API_KEY")
        self.reg.remove("acme")
        self.reg.register("dev", "mock")
        self.check()
        self.assertEqual(self.pick().name, "dev")


# ===================================================================
class OutputSafetyTests(Base):
    def test_decisions_contain_no_secret(self):
        self.add_acme()
        self.transport.set("api.groq.com", H.ProbeResponse(503))
        run(self.mon.check_all())
        sel = self.pick(TaskRequirements(vision=NEED_PREFERRED))
        blob = json.dumps(sel.to_dict(), ensure_ascii=False)
        for secret in (SECRET, GROQ_SECRET):
            self.assertNotIn(secret, blob)
        self.assertNotIn("api_key", blob)

    def test_error_contains_no_secret(self):
        os.environ.pop("GROQ_API_KEY")
        self.reg.update("gemini", {})
        with self.assertRaises(NoSuitableProvider) as cm:
            self.pick()
        blob = json.dumps(cm.exception.to_dict(), ensure_ascii=False)
        self.assertNotIn(GROQ_SECRET, blob)

    def test_preview_returns_dict_and_error_without_raising(self):
        ok = self.router.preview()
        self.assertEqual(ok["selected"], "groq")
        os.environ.pop("GROQ_API_KEY")
        bad = self.router.preview()
        self.assertIsNone(bad["selected"])
        self.assertIn("error", bad)
        self.assertTrue(bad["considered"])

    def test_selection_does_not_modify_settings(self):
        before = self.reg.list()
        self.pick()
        self.pick(TaskRequirements(vision=NEED_REQUIRED))
        self.assertEqual(self.reg.list(), before)


# ===================================================================
class ScopeTests(Base):
    """لا انتقال احتياطي ولا عمل دون إنترنت في هذا الجزء."""

    def test_router_has_no_failover_or_retry_api(self):
        names = {n.lower() for n in dir(ProviderRouter)}
        # (B109) `fallback_for` صار مسموحاً: اختيار بديل فقط. (B110) واجهة إعادة
        # المحاولة محصورة في هذه الأسماء؛ يبقى الانتقال الآلي والعمل دون إنترنت
        # ممنوعين هنا.
        allowed_retry = {"execute_with_retry", "retry_status",
                         "retry_status_for_task", "recent_retries"}
        self.assertEqual({n for n in names if "retr" in n}, allowed_retry)
        for word in ("failover", "offline"):
            self.assertFalse([n for n in names if word in n], word)

    def test_select_returns_one_adapter_without_calling_generate(self):
        class Spy(TextOnlyAdapter):
            kind = "spy"
            calls = 0

            async def generate(self, messages, tools=None):
                Spy.calls += 1
                return self.result("x")

        reg_mod.register_adapter_kind(Spy)
        self.addCleanup(reg_mod.unregister_adapter_kind, "spy")
        os.environ["BETA_API_KEY"] = SECRET
        self.reg.register("spy1", "spy", options={"priority": 0})
        self.reg.set_default("spy1")
        self.pick()
        self.assertEqual(Spy.calls, 0)

    def test_b105_default_resolution_unchanged(self):
        self.assertEqual(self.reg.resolve().name, "groq")
        os.environ["IDRICI_PROVIDER"] = "mock"
        self.assertEqual(self.reg.resolve().kind, "mock")


if __name__ == "__main__":
    unittest.main()
