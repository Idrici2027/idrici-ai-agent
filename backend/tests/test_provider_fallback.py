"""اختبارات اختيار المزود البديل عند الفشل (B109).

تُشغَّل بـ unittest (لا pytest ولا FastAPI ولا إنترنت؛ الشبكة محاكاة):
    cd backend && python3 -m unittest tests.test_provider_fallback -v
"""
import asyncio
import io
import json
import os
import sys
import tempfile
import unittest
from email.message import Message
from pathlib import Path
from unittest import mock
from urllib.error import HTTPError

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.memory import MemoryStore  # noqa: E402
from app.providers import call_outcome as C  # noqa: E402
from app.providers import fallback as F  # noqa: E402
from app.providers import registry as reg_mod  # noqa: E402
from app.providers import router as R  # noqa: E402
from app.providers.base import ProviderAdapter, ProviderCapabilities  # noqa: E402
from app.providers.registry import ProviderRegistry  # noqa: E402
from app.providers.router import (  # noqa: E402
    NEED_NONE,
    NEED_PREFERRED,
    NEED_REQUIRED,
    ProviderRouter,
    TaskRequirements,
)

SECRET = "sk-test-SECRET-VALUE-552"
URLOPEN = "app.providers.openai_compatible_adapter.urlopen"
MESSAGES = [{"role": "user", "content": "مرحباً"}]
ENV_KEYS = ("IDRICI_PROVIDER", "GROQ_API_KEY", "GEMINI_API_KEY",
            "ACME_API_KEY", "BETA_API_KEY", "GAMMA_API_KEY")


def run(coro):
    return asyncio.run(coro)


def http_error(code):
    return HTTPError("https://api.example/v1", code, "err", Message(),
                     io.BytesIO(b"{}"))


class FakeHealth:
    """يحاكي `ProviderHealthMonitor.snapshot()` بحالات توفر محددة."""

    def __init__(self, **availability):
        self.availability = availability

    def snapshot(self):
        return {"providers": [
            {"name": name, "availability": av, "status": av,
             "retry_after_seconds": None}
            for name, av in self.availability.items()]}


class NewKindAdapter(ProviderAdapter):
    """نوع محوّل جديد مسجَّل وقت التشغيل: يثبت عدم وجود قائمة ثابتة."""

    kind = "newkind"
    default_label = "New kind"
    default_api_key_env = "GAMMA_API_KEY"
    caps = ProviderCapabilities(text=True, vision=True, tools=False)

    @property
    def capabilities(self):
        return self.caps

    async def generate(self, messages, tools=None):
        return self.result("جديد")


class TextOnlyKind(NewKindAdapter):
    kind = "textonlykind"
    caps = ProviderCapabilities(text=True, vision=False, tools=False)


class ToolsKind(NewKindAdapter):
    kind = "toolskind"
    caps = ProviderCapabilities(text=True, vision=False, tools=True)


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self._saved = {k: os.environ.get(k) for k in ENV_KEYS}
        for key in ENV_KEYS:
            os.environ.pop(key, None)
        self.addCleanup(self._restore_env)
        os.environ["GROQ_API_KEY"] = SECRET
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.reg = ProviderRegistry(self.store)
        self.log = C.OutcomeLog()
        self.router = ProviderRouter(self.reg, outcomes=self.log)

    def _restore_env(self):
        for key, value in self._saved.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value
        reg_mod.unregister_adapter_kind("newkind")
        reg_mod.unregister_adapter_kind("textonlykind")
        reg_mod.unregister_adapter_kind("toolskind")

    def add_acme(self, name="acme", **kw):
        args = dict(name=name, kind="openai_compatible",
                    base_url=f"https://api.{name}.example/v1",
                    api_key_env="ACME_API_KEY", model=f"{name}-1",
                    vision_model=f"{name}-v")
        args.update(kw)
        os.environ.setdefault("ACME_API_KEY", SECRET)
        return self.reg.register(**args)

    def failure(self, kind=C.FAIL_RATE_LIMIT, provider="groq"):
        return C.CallOutcome(provider=provider, status=C.STATUS_FAILED,
                             failure_kind=kind)

    def fallback(self, req=None, *, kind=C.FAIL_RATE_LIMIT, **select_kw):
        selection = self.router.select(req, **select_kw)
        return selection, self.router.fallback_for(
            selection, self.failure(kind, selection.name))


# ================================================================ الاختيار الأساسي
class SelectionTests(Base):
    def test_alternative_is_found_when_primary_fails(self):
        self.add_acme()
        selection, fb = self.fallback()
        self.assertEqual(selection.name, "groq")
        self.assertTrue(fb.found)
        self.assertEqual(fb.name, "acme")
        self.assertEqual(fb.failed_provider, "groq")
        self.assertEqual(fb.failure_kind, C.FAIL_RATE_LIMIT)
        self.assertEqual(fb.reason_code, F.FB_SELECTED)
        self.assertIsNotNone(fb.adapter)
        self.assertEqual(fb.adapter.name, "acme")

    def test_failed_provider_is_never_its_own_alternative(self):
        self.add_acme()
        _, fb = self.fallback()
        self.assertNotEqual(fb.name, "groq")
        decision = {d.name: d for d in fb.considered}["groq"]
        self.assertIn(R.R_FAILED_PROVIDER, decision.excluded_by)

    def test_only_one_registered_provider_means_no_alternative(self):
        _, fb = self.fallback()
        self.assertFalse(fb.found)
        self.assertEqual(fb.reason_code, F.FB_NO_ALTERNATIVE)
        self.assertEqual(fb.name, "")
        self.assertIsNone(fb.adapter)

    def test_every_failure_kind_yields_an_alternative(self):
        self.add_acme()
        for kind in C.FAILURE_KINDS:
            _, fb = self.fallback(kind=kind)
            self.assertTrue(fb.found, kind)
            self.assertEqual(fb.failure_kind, kind)

    def test_success_needs_no_alternative(self):
        self.add_acme()
        selection = self.router.select()
        ok = C.CallOutcome(provider="groq", status=C.STATUS_SUCCESS)
        fb = self.router.fallback_for(selection, ok)
        self.assertFalse(fb.found)
        self.assertEqual(fb.reason_code, F.FB_NOT_A_FAILURE)

    def test_no_request_is_sent_while_choosing(self):
        self.add_acme()
        selection = self.router.select()
        with mock.patch(URLOPEN) as opener:
            self.router.fallback_for(selection, self.failure())
        opener.assert_not_called()


# ================================================================ أي مزود مسجَّل
class DynamicProviderTests(Base):
    def test_any_registered_kind_can_be_the_alternative(self):
        reg_mod.register_adapter_kind(NewKindAdapter)
        os.environ["GAMMA_API_KEY"] = SECRET
        self.reg.register("gamma", "newkind")
        _, fb = self.fallback()
        self.assertEqual(fb.name, "gamma")
        self.assertEqual(fb.adapter.kind, "newkind")

    def test_provider_added_after_selection_is_seen_at_failure_time(self):
        selection = self.router.select()
        self.add_acme()                 # يُسجَّل بعد الاختيار الأصلي
        fb = self.router.fallback_for(selection, self.failure())
        self.assertEqual(fb.name, "acme")

    def test_disabled_provider_is_never_chosen(self):
        self.add_acme(enabled=False)
        _, fb = self.fallback()
        self.assertFalse(fb.found)
        decision = {d.name: d for d in fb.considered}["acme"]
        self.assertIn(R.R_DISABLED, decision.excluded_by)

    def test_provider_missing_its_key_is_never_chosen(self):
        self.add_acme(api_key_env="BETA_API_KEY")   # المتغير غير معبّأ
        _, fb = self.fallback()
        self.assertFalse(fb.found)
        decision = {d.name: d for d in fb.considered}["acme"]
        self.assertIn(R.R_NOT_CONFIGURED, decision.excluded_by)

    def test_row_whose_kind_was_unregistered_is_skipped_not_fatal(self):
        reg_mod.register_adapter_kind(NewKindAdapter)
        os.environ["GAMMA_API_KEY"] = SECRET
        self.reg.register("gamma", "newkind")
        self.add_acme()
        selection = self.router.select()
        reg_mod.unregister_adapter_kind("newkind")
        fb = self.router.fallback_for(selection, self.failure())
        self.assertEqual(fb.name, "acme")


# ================================================================ القدرات
class CapabilityTests(Base):
    IMAGE = TaskRequirements(vision=NEED_REQUIRED)

    def test_alternative_without_required_vision_is_rejected(self):
        reg_mod.register_adapter_kind(TextOnlyKind)
        os.environ["GAMMA_API_KEY"] = SECRET
        self.reg.register("plain", "textonlykind")
        _, fb = self.fallback(self.IMAGE)
        self.assertFalse(fb.found)
        decision = {d.name: d for d in fb.considered}["plain"]
        self.assertIn(R.R_NO_VISION, decision.excluded_by)

    def test_capable_alternative_is_chosen_over_incapable_one(self):
        reg_mod.register_adapter_kind(TextOnlyKind)
        os.environ["GAMMA_API_KEY"] = SECRET
        self.reg.register("plain", "textonlykind",
                          options={"priority": 0})   # أولوية أعلى لكنه بلا رؤية
        self.add_acme(options={"priority": 50})
        _, fb = self.fallback(self.IMAGE)
        self.assertEqual(fb.name, "acme")

    def test_required_tools_need_an_alternative_that_supports_them(self):
        reg_mod.register_adapter_kind(ToolsKind)
        os.environ["GAMMA_API_KEY"] = SECRET
        self.reg.register("tool1", "toolskind", options={"priority": 0})
        self.add_acme()                  # بلا أدوات: لا يصلح بديلاً
        req = TaskRequirements(tools=NEED_REQUIRED)
        selection = self.router.select(req)
        self.assertEqual(selection.name, "tool1")
        fb = self.router.fallback_for(selection, self.failure(
            provider="tool1"))
        self.assertFalse(fb.found)       # groq وacme بلا أدوات
        by = {d.name: d for d in fb.considered}
        self.assertIn(R.R_NO_TOOLS, by["acme"].excluded_by)
        self.reg.register("tool2", "toolskind", options={"priority": 7})
        fb = self.router.fallback_for(selection, self.failure(
            provider="tool1"))
        self.assertEqual(fb.name, "tool2")

    def test_preferred_vision_prefers_capable_and_warns_otherwise(self):
        reg_mod.register_adapter_kind(TextOnlyKind)
        os.environ["GAMMA_API_KEY"] = SECRET
        self.reg.register("plain", "textonlykind",
                          options={"priority": 0})
        req = TaskRequirements(vision=NEED_PREFERRED)
        # يفشل Groq: لا بديل بصور سوى plain (بلا رؤية) فيُختار مع تحذير.
        _, fb = self.fallback(req)
        self.assertEqual(fb.name, "plain")
        self.assertTrue(any("الصور" in w for w in fb.warnings))
        # ويُفضَّل عليه بديل يدعم الرؤية متى وُجد.
        self.add_acme(options={"priority": 90})
        _, fb = self.fallback(req)
        self.assertEqual(fb.name, "acme")
        self.assertEqual(fb.warnings, [])

    def test_requirements_are_those_of_the_original_selection(self):
        self.add_acme()
        req = TaskRequirements(vision=NEED_REQUIRED)
        _, fb = self.fallback(req)
        self.assertEqual(fb.requirements, req)


# ================================================================ الأولوية والافتراضي
class PriorityTests(Base):
    def test_user_priority_orders_alternatives_smallest_first(self):
        self.add_acme("slow", options={"priority": 80})
        self.add_acme("fast", options={"priority": 5})
        self.add_acme("mid", options={"priority": 40})
        _, fb = self.fallback()
        self.assertEqual(fb.name, "fast")

    def test_priority_ties_break_by_name(self):
        self.add_acme("bbb")
        self.add_acme("aaa")
        _, fb = self.fallback()
        self.assertEqual(fb.name, "aaa")

    def test_groq_default_precedes_better_priority_among_alternatives(self):
        # عند الاختيار الأصلي Groq محدود الاستخدام فيُختار acme (أولوية 0).
        self.add_acme("acme", options={"priority": 0})
        self.add_acme("other", options={"priority": 5})
        self.router = ProviderRouter(
            self.reg, FakeHealth(groq="limited"), outcomes=self.log)
        selection = self.router.select()
        self.assertEqual(selection.name, "acme")
        # يفشل acme وقد عاد Groq متاحاً: الافتراضي الأساسي يسبق other (5).
        self.router = ProviderRouter(
            self.reg, FakeHealth(groq="available"), outcomes=self.log)
        fb = self.router.fallback_for(selection, self.failure(
            provider="acme"))
        self.assertEqual(fb.name, "groq")
        self.assertEqual([d.name for d in fb.considered if d.eligible],
                         ["groq", "other"])

    def test_user_chosen_default_leads_the_alternatives(self):
        self.add_acme("acme", options={"priority": 90})
        self.add_acme("other", options={"priority": 0})
        self.reg.set_default("acme")     # المستخدم غيّر الافتراضي إلى acme
        fb_sel = R.ProviderSelection(
            adapter=None, name="other", mode=R.MODE_AUTO, reason="x",
            requirements=TaskRequirements())
        fb = self.router.fallback_for(fb_sel, self.failure(provider="other"))
        self.assertEqual(fb.name, "acme")


# ================================================================ التوفر
class AvailabilityTests(Base):
    def router_with(self, **availability):
        self.router = ProviderRouter(self.reg, FakeHealth(**availability),
                                     outcomes=self.log)

    def test_limited_or_unavailable_alternative_is_skipped(self):
        self.add_acme("lim", options={"priority": 1})
        self.add_acme("down", options={"priority": 2})
        self.add_acme("good", options={"priority": 3})
        self.router_with(groq="available", lim="limited",
                         down="unavailable", good="available")
        _, fb = self.fallback()
        self.assertEqual(fb.name, "good")
        by = {d.name: d for d in fb.considered}
        self.assertIn(R.R_NOT_AVAILABLE_NOW, by["lim"].excluded_by)
        self.assertIn(R.R_NOT_AVAILABLE_NOW, by["down"].excluded_by)

    def test_unknown_state_counts_as_available(self):
        self.add_acme()
        self.router_with(groq="available", acme="unknown")
        _, fb = self.fallback()
        self.assertEqual(fb.name, "acme")

    def test_no_alternative_when_all_others_are_unavailable(self):
        self.add_acme()
        self.router_with(groq="available", acme="unavailable")
        _, fb = self.fallback()
        self.assertFalse(fb.found)
        self.assertEqual(fb.reason_code, F.FB_NO_ALTERNATIVE)

    def test_selection_is_unaffected_by_the_failure_itself(self):
        # B109 يختار البديل فقط؛ لا يغيّر ما يختاره `select` للطلب التالي.
        self.add_acme()
        before = self.router.preview()
        self.fallback()
        self.assertEqual(self.router.preview(), before)


# ================================================================ الخصوصية والموافقة
class PrivacyTests(Base):
    def test_explicit_choice_is_never_replaced(self):
        self.add_acme()
        selection, fb = self.fallback(name="groq")
        self.assertEqual(selection.mode, R.MODE_EXPLICIT)
        self.assertFalse(fb.found)
        self.assertEqual(fb.reason_code, F.FB_PINNED)
        self.assertEqual(fb.considered, [])   # لم يُبحث عن مزودات أخرى

    def test_operator_choice_is_never_replaced(self):
        self.add_acme()
        os.environ["IDRICI_PROVIDER"] = "groq"
        selection, fb = self.fallback()
        self.assertEqual(selection.mode, R.MODE_OPERATOR)
        self.assertEqual(fb.reason_code, F.FB_PINNED)

    def test_operator_kind_only_choice_is_never_replaced(self):
        self.add_acme()
        os.environ["IDRICI_PROVIDER"] = "gemini"      # اسم نوع بلا اختيار صالح
        selection = self.router.select()
        self.assertNotEqual(selection.mode, R.MODE_AUTO)
        fb = self.router.fallback_for(selection, self.failure(
            provider=selection.name))
        self.assertEqual(fb.reason_code, F.FB_PINNED)

    def test_disabled_provider_stays_disabled_as_alternative(self):
        self.add_acme(enabled=False)
        self.add_acme("on", options={"priority": 99})
        _, fb = self.fallback()
        self.assertEqual(fb.name, "on")

    def test_result_dict_contains_no_secret_adapter_or_error_text(self):
        self.add_acme()
        _, fb = self.fallback()
        text = json.dumps(fb.to_dict(), ensure_ascii=False)
        self.assertNotIn(SECRET, text)
        self.assertNotIn("adapter", fb.to_dict())
        self.assertEqual(fb.to_dict()["alternative"], "acme")


# ================================================================ التكامل مع التنفيذ
class ExecutePlannedTests(Base):
    def test_failure_returns_outcome_and_planned_alternative_without_retry(
            self):
        self.add_acme()
        selection = self.router.select()
        with mock.patch(URLOPEN, side_effect=http_error(429)) as opener:
            outcome, fb = run(self.router.execute_planned(selection,
                                                          MESSAGES))
        self.assertTrue(outcome.failed)
        self.assertEqual(outcome.failure_kind, C.FAIL_RATE_LIMIT)
        self.assertEqual(opener.call_count, 1)      # لا طلب إلى البديل
        self.assertTrue(fb.found)
        self.assertEqual(fb.name, "acme")
        # حالة المزود الأساسي مسجَّلة، والبديل لم يُنفَّذ له شيء.
        self.assertEqual(self.router.call_status("groq")["failure_kind"],
                         C.FAIL_RATE_LIMIT)
        self.assertIsNone(self.router.last_outcome("acme"))

    def test_success_returns_no_fallback(self):
        self.add_acme()
        selection = self.router.select()
        body = json.dumps({"choices": [{"message": {"content": "ok"}}]})
        response = mock.MagicMock()
        response.__enter__.return_value.read.return_value = body.encode()
        with mock.patch(URLOPEN, return_value=response):
            outcome, fb = run(self.router.execute_planned(selection,
                                                          MESSAGES))
        self.assertTrue(outcome.ok)
        self.assertIsNone(fb)

    def test_pinned_failure_is_reported_without_alternative(self):
        self.add_acme()
        selection = self.router.select(name="groq")
        with mock.patch(URLOPEN, side_effect=http_error(500)):
            outcome, fb = run(self.router.execute_planned(selection,
                                                          MESSAGES))
        self.assertTrue(outcome.failed)
        self.assertEqual(fb.reason_code, F.FB_PINNED)


if __name__ == "__main__":
    unittest.main()
