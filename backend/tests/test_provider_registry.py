"""اختبارات واجهة المزودين الموحدة وسجلهم ومحوّلاتهم (B105).

تُشغَّل بـ unittest (لا تحتاج pytest ولا FastAPI ولا شبكة):
    cd backend && python3 -m unittest tests.test_provider_registry -v
"""
import asyncio
import io
import json
import os
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.memory import MemoryStore  # noqa: E402
from app.models.model_provider import MockModelProvider  # noqa: E402
from app.providers import registry as reg  # noqa: E402
from app.providers.base import (  # noqa: E402
    ProviderAdapter,
    ProviderCapabilities,
    ProviderConfig,
    ProviderConfigError,
    ProviderConflict,
    ProviderDisabled,
    ProviderError,
    ProviderNotFound,
)
from app.providers.gemini_adapter import GeminiAdapter  # noqa: E402
from app.providers.groq_adapter import GroqAdapter  # noqa: E402
from app.providers.mock_adapter import MockAdapter  # noqa: E402
from app.providers.openai_compatible_adapter import (  # noqa: E402
    OpenAICompatibleAdapter,
)
from app.providers.registry import ProviderRegistry  # noqa: E402

SECRET = "sk-test-SECRET-VALUE-991"
ENV_KEYS = ("IDRICI_PROVIDER", "GROQ_API_KEY", "GEMINI_API_KEY",
            "GROQ_MODEL", "GROQ_VISION_MODEL", "GEMINI_MODEL",
            "ACME_API_KEY", "GITHUB_TOKEN")
IMG = "data:image/jpeg;base64,QUJD"


def run(coro):
    return asyncio.run(coro)


class FakeResponse:
    def __init__(self, data):
        self._raw = json.dumps(data).encode("utf-8")

    def read(self):
        return self._raw

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


def ok_reply(text="hello"):
    return {"choices": [{"message": {"content": text}}]}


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


class SeedingTests(Base):
    def test_builtin_providers_are_listed_and_groq_is_default(self):
        self.assertEqual(self.reg.default_name(), "groq")
        by = {p["name"]: p for p in self.reg.list()}
        self.assertTrue(by["groq"]["enabled"])
        self.assertTrue(by["groq"]["is_default"])
        self.assertTrue(by["gemini"]["enabled"])
        self.assertFalse(by["gemini"]["is_default"])
        self.assertTrue(by["openrouter"]["enabled"])
        self.assertFalse(by["openrouter"]["is_default"])
        self.assertEqual(set(by), {"groq", "gemini", "openrouter"})

    def test_seed_is_idempotent(self):
        self.reg.ensure_seeded()
        self.reg.ensure_seeded()
        self.assertEqual(len(self.reg.list()), 3)

    def test_removed_provider_is_not_reseeded(self):
        self.reg.remove("gemini")
        again = ProviderRegistry(MemoryStore(self.path))
        self.assertEqual(
            {p["name"] for p in again.list()}, {"groq", "openrouter"})

    def test_existing_database_gets_openrouter_removes_fortytwo_and_enables_gemini_once(self):
        # محاكاة قاعدة قديمة فيها Groq وGemini فقط، بلا علامة الترحيل الجديدة.
        self.reg.settings.insert(
            ProviderConfig(name="groq", kind="groq", label="Groq",
                           enabled=True), make_default=True)
        self.reg.settings.insert(
            ProviderConfig(name="gemini", kind="gemini",
                           label="Google Gemini", enabled=False))

        by = {p["name"]: p for p in self.reg.list()}
        self.assertTrue(by["gemini"]["enabled"])
        self.assertIn("openrouter", by)
        self.assertTrue(by["openrouter"]["enabled"])
        self.assertNotIn("fortytwo", by)

        # حذف OpenRouter بعد الترحيل لا يعيده في كل تشغيل.
        self.reg.remove("openrouter")
        self.assertNotIn("openrouter", {p["name"] for p in self.reg.list()})

    def test_table_created_by_store_init(self):
        conn = sqlite3.connect(self.path)
        names = {r[0] for r in conn.execute(
            "SELECT name FROM sqlite_master WHERE type='table'")}
        conn.close()
        self.assertIn("provider_settings", names)


class RegisterTests(Base):
    def test_register_custom_provider_without_code(self):
        info = self.add_acme(label="Acme")
        self.assertEqual(info["name"], "acme")
        self.assertEqual(info["kind"], "openai_compatible")
        self.assertFalse(info["is_default"])
        self.assertEqual(info["api_key_env"], "ACME_API_KEY")
        self.assertFalse(info["configured"])  # المفتاح غير مضبوط
        os.environ["ACME_API_KEY"] = SECRET
        self.assertTrue(self.reg.get("acme")["configured"])

    def test_duplicate_name_conflicts(self):
        self.add_acme()
        with self.assertRaises(ProviderConflict):
            self.add_acme()
        with self.assertRaises(ProviderConflict):
            self.reg.register("groq", "groq")

    def test_name_is_normalised_and_validated(self):
        self.assertEqual(self.add_acme(name="  Acme-2 ")["name"], "acme-2")
        for bad in ("", "has space", "-x", "a/b", "x" * 41, "UPPER!"):
            with self.assertRaises(ProviderConfigError, msg=bad):
                self.add_acme(name=bad)

    def test_unknown_kind_rejected_with_available_kinds(self):
        with self.assertRaises(ProviderConfigError) as cm:
            self.reg.register("x", "nope")
        self.assertIn("groq", str(cm.exception))

    def test_base_url_rules(self):
        with self.assertRaises(ProviderConfigError):
            self.add_acme(base_url="")  # مطلوب
        with self.assertRaises(ProviderConfigError):
            self.add_acme(base_url="http://api.acme.example/v1")
        with self.assertRaises(ProviderConfigError):
            self.add_acme(base_url="https://user:pw@api.acme.example/v1")
        with self.assertRaises(ProviderConfigError):
            self.add_acme(base_url="https://api.acme.example/v1?x=1")
        # خادم محلي بلا تشفير مسموح
        info = self.add_acme(name="local", base_url="http://localhost:8080/v1",
                             api_key_env="")
        self.assertTrue(info["configured"])
        # Groq عنوانه ثابت
        with self.assertRaises(ProviderConfigError):
            self.reg.register("g2", "groq", base_url="https://evil.example")

    def test_api_key_env_cannot_point_at_other_server_secrets(self):
        for env in ("GITHUB_TOKEN", "IDRICI_API_KEY", "GROQ_API_KEY",
                    "GEMINI_API_KEY", "IDRICI_ANYTHING"):
            with self.assertRaises(ProviderConfigError, msg=env):
                self.add_acme(api_key_env=env)
        with self.assertRaises(ProviderConfigError):
            self.add_acme(api_key_env="lower-case")
        # لكن مزوداً من نوع groq يقرأ مفتاحه الافتراضي
        info = self.reg.register("groq-2", "groq", api_key_env="GROQ_API_KEY")
        self.assertEqual(info["api_key_env"], "GROQ_API_KEY")

    def test_options_validated(self):
        self.assertEqual(
            self.add_acme(options={"temperature": 0.2})["options"],
            {"temperature": 0.2})
        for bad in ({"nope": 1}, {"temperature": 9}, {"timeout": "x"},
                    {"temperature": True}, ["a"]):
            with self.assertRaises(ProviderConfigError, msg=str(bad)):
                self.add_acme(name="o", options=bad)

    def test_text_fields_reject_control_chars_and_length(self):
        with self.assertRaises(ProviderConfigError):
            self.add_acme(label="a\nb")
        with self.assertRaises(ProviderConfigError):
            self.add_acme(model="m" * 121)

    def test_register_as_default_replaces_default(self):
        self.add_acme(make_default=True)
        self.assertEqual(self.reg.default_name(), "acme")
        self.assertFalse(self.reg.get("groq")["is_default"])
        with self.assertRaises(ProviderConfigError):
            self.add_acme(name="off", enabled=False, make_default=True)


class ManageTests(Base):
    def test_update_changes_only_sent_fields(self):
        self.add_acme(label="Acme")
        info = self.reg.update("acme", {"model": "acme-2"})
        self.assertEqual(info["model"], "acme-2")
        self.assertEqual(info["label"], "Acme")
        self.assertEqual(info["base_url"], "https://api.acme.example/v1")

    def test_update_validates_and_cannot_change_kind_or_name(self):
        self.add_acme()
        with self.assertRaises(ProviderConfigError):
            self.reg.update("acme", {"base_url": "http://x.example"})
        with self.assertRaises(ProviderConfigError):
            self.reg.update("acme", {"base_url": ""})
        self.reg.update("acme", {"kind": "groq", "name": "z"})  # يُتجاهل
        self.assertEqual(self.reg.get("acme")["kind"], "openai_compatible")
        with self.assertRaises(ProviderNotFound):
            self.reg.update("ghost", {"model": "x"})

    def test_enable_disable(self):
        self.reg.update("gemini", {"enabled": True})
        self.assertTrue(self.reg.get("gemini")["enabled"])
        self.reg.update("gemini", {"enabled": False})
        self.assertFalse(self.reg.get("gemini")["enabled"])
        with self.assertRaises(ProviderConfigError):
            self.reg.update("gemini", {"enabled": "yes"})

    def test_default_cannot_be_disabled_or_removed(self):
        with self.assertRaises(ProviderConflict):
            self.reg.update("groq", {"enabled": False})
        with self.assertRaises(ProviderConflict):
            self.reg.remove("groq")

    def test_switching_default_then_removing_old_default(self):
        self.add_acme()
        self.reg.set_default("acme")
        self.assertEqual(self.reg.default_name(), "acme")
        self.reg.remove("groq")
        self.assertEqual([p["name"] for p in self.reg.list()
                          if p["is_default"]], ["acme"])

    def test_disabled_cannot_become_default(self):
        self.reg.update("gemini", {"enabled": False})
        with self.assertRaises(ProviderConflict):
            self.reg.set_default("gemini")
        with self.assertRaises(ProviderNotFound):
            self.reg.set_default("ghost")

    def test_remove_unknown(self):
        with self.assertRaises(ProviderNotFound):
            self.reg.remove("ghost")

    def test_only_one_default_enforced_by_database(self):
        conn = sqlite3.connect(self.path)
        self.reg.ensure_seeded()
        with self.assertRaises(sqlite3.IntegrityError):
            conn.execute("UPDATE provider_settings SET is_default = 1 "
                         "WHERE name = 'gemini'")
        conn.close()

    def test_settings_persist_across_restart(self):
        self.add_acme(label="Acme", options={"timeout": 30})
        self.reg.set_default("acme")
        again = ProviderRegistry(MemoryStore(self.path))
        self.assertEqual(again.default_name(), "acme")
        self.assertEqual(again.get("acme")["options"], {"timeout": 30})
        self.assertEqual(again.get("acme")["label"], "Acme")


class SecretTests(Base):
    def test_no_secret_is_stored_or_returned(self):
        os.environ["GROQ_API_KEY"] = SECRET
        os.environ["ACME_API_KEY"] = SECRET
        self.add_acme()
        blob = json.dumps(self.reg.list()) + json.dumps(self.reg.get("groq"))
        self.assertNotIn(SECRET, blob)
        raw = self.path.read_bytes()
        self.assertNotIn(SECRET.encode(), raw)
        self.assertTrue(self.reg.get("groq")["configured"])


class ResolveTests(Base):
    def test_default_is_groq_adapter(self):
        adapter = self.reg.resolve()
        self.assertIsInstance(adapter, GroqAdapter)
        self.assertEqual(adapter.name, "groq")

    def test_env_override_mock_without_row(self):
        os.environ["IDRICI_PROVIDER"] = "mock"
        adapter = self.reg.resolve()
        self.assertIsInstance(adapter, MockAdapter)
        out = run(adapter.generate([{"role": "user", "content": "Hi"}]))
        self.assertEqual(out["text"], "Idrici mock response: Hi")
        self.assertEqual(out["provider"], "mock")
        self.assertEqual(out["tool_calls"], [])

    def test_env_override_gemini_works_when_seeded_enabled(self):
        os.environ["IDRICI_PROVIDER"] = "gemini"
        self.assertIsInstance(self.reg.resolve(), GeminiAdapter)

    def test_env_can_name_registered_custom_provider(self):
        self.add_acme()
        os.environ["IDRICI_PROVIDER"] = "acme"
        self.assertEqual(self.reg.resolve().name, "acme")

    def test_unknown_env_name_falls_to_default_as_before(self):
        os.environ["IDRICI_PROVIDER"] = "whatever"
        self.assertEqual(self.reg.resolve().name, "groq")

    def test_explicit_name_and_disabled(self):
        self.add_acme()
        self.assertEqual(self.reg.resolve("acme").name, "acme")
        self.reg.update("gemini", {"enabled": False})
        with self.assertRaises(ProviderDisabled):
            self.reg.resolve("gemini")
        with self.assertRaises(ProviderNotFound):
            self.reg.resolve("ghost")

    def test_resolution_follows_stored_default(self):
        self.add_acme()
        self.reg.set_default("acme")
        self.assertEqual(self.reg.resolve().name, "acme")

    def test_empty_registry_still_resolves_to_groq(self):
        self.reg.remove("gemini")
        conn = sqlite3.connect(self.path)
        conn.execute("UPDATE provider_settings SET is_default = 0")
        conn.commit()
        conn.close()
        self.assertEqual(self.reg.resolve().name, "groq")

    def test_mock_adapter_keeps_isinstance_contract(self):
        os.environ["IDRICI_PROVIDER"] = "mock"
        self.assertIsInstance(self.reg.resolve(), MockModelProvider)

    def test_resolve_does_not_fall_back_when_provider_fails(self):
        # لا توجيه ولا بدائل (B106): الفشل يصل إلى المتصل كما هو.
        with self.assertRaises(ProviderError) as cm:
            run(self.reg.resolve().generate(
                [{"role": "user", "content": "x"}]))
        self.assertIn("GROQ_API_KEY is not configured", str(cm.exception))


class GroqAdapterTests(Base):
    def call(self, messages, reply=None):
        os.environ["GROQ_API_KEY"] = SECRET
        adapter = self.reg.resolve("groq")
        with mock.patch(
            "app.providers.openai_compatible_adapter.urlopen",
            return_value=FakeResponse(reply or ok_reply()),
        ) as urlopen:
            out = run(adapter.generate(messages))
        request = urlopen.call_args.args[0]
        return out, request, json.loads(request.data.decode("utf-8"))

    def test_request_shape_matches_previous_groq_provider(self):
        out, request, body = self.call(
            [{"role": "user", "content": "Hello"},
             {"role": "tool", "content": "x"}])
        self.assertEqual(request.full_url,
                         "https://api.groq.com/openai/v1/chat/completions")
        self.assertEqual(request.get_header("Authorization"),
                         f"Bearer {SECRET}")
        self.assertEqual(body["model"], "openai/gpt-oss-20b")
        self.assertEqual(body["temperature"], 0.7)
        self.assertEqual(body["messages"][0]["role"], "system")
        self.assertIn("Idrici AI", body["messages"][0]["content"])
        self.assertEqual([m["role"] for m in body["messages"]],
                         ["system", "user", "user"])  # دور غير معروف ← user
        self.assertEqual(out, {"text": "hello", "tool_calls": [],
                               "provider": "groq"})

    def test_image_switches_to_vision_model(self):
        content = [{"type": "text", "text": "what is this"},
                   {"type": "image_url", "image_url": {"url": IMG}}]
        out, _, body = self.call([{"role": "user", "content": content}])
        self.assertEqual(body["model"], "qwen/qwen3.8-27b")
        self.assertIn("front camera", body["messages"][0]["content"])
        self.assertEqual(body["messages"][1]["content"], content)
        self.assertNotIn("image_ignored", out)

    def test_legacy_model_env_and_settings_override(self):
        os.environ["GROQ_MODEL"] = "env-model"
        _, _, body = self.call([{"role": "user", "content": "x"}])
        self.assertEqual(body["model"], "env-model")
        self.reg.update("groq", {"model": "stored-model",
                                 "options": {"temperature": 0.1}})
        _, _, body = self.call([{"role": "user", "content": "x"}])
        self.assertEqual(body["model"], "stored-model")
        self.assertEqual(body["temperature"], 0.1)

    def test_empty_reply_uses_fallback_text(self):
        out, _, _ = self.call([{"role": "user", "content": "x"}],
                              reply={"choices": [{"message": {}}]})
        self.assertEqual(out["text"],
                         "I am Idrici AI, but I could not generate a response.")

    def test_no_choices_and_http_errors_raise_provider_error(self):
        os.environ["GROQ_API_KEY"] = SECRET
        adapter = self.reg.resolve("groq")
        with mock.patch("app.providers.openai_compatible_adapter.urlopen",
                        return_value=FakeResponse({"choices": []})):
            with self.assertRaises(ProviderError):
                run(adapter.generate([{"role": "user", "content": "x"}]))
        from urllib.error import HTTPError
        err = HTTPError("u", 429, "rate", {}, io.BytesIO(b"slow down"))
        with mock.patch("app.providers.openai_compatible_adapter.urlopen",
                        side_effect=err):
            with self.assertRaises(ProviderError) as cm:
                run(adapter.generate([{"role": "user", "content": "x"}]))
        self.assertIn("429", str(cm.exception))
        self.assertNotIn(SECRET, str(cm.exception))

    def test_capabilities(self):
        caps = self.reg.resolve("groq").capabilities
        self.assertEqual(caps.to_dict(),
                         {"text": True, "vision": True, "tools": False})


class GenericAdapterTests(Base):
    def test_url_auth_and_provider_name(self):
        self.add_acme()
        os.environ["ACME_API_KEY"] = SECRET
        adapter = self.reg.resolve("acme")
        with mock.patch("app.providers.openai_compatible_adapter.urlopen",
                        return_value=FakeResponse(ok_reply("hi"))) as u:
            out = run(adapter.generate([{"role": "user", "content": "x"}]))
        req = u.call_args.args[0]
        self.assertEqual(req.full_url,
                         "https://api.acme.example/v1/chat/completions")
        self.assertEqual(req.get_header("Authorization"), f"Bearer {SECRET}")
        self.assertEqual(json.loads(req.data)["model"], "acme-1")
        self.assertEqual(out["provider"], "acme")

    def test_no_key_env_sends_no_authorization(self):
        self.add_acme(name="local", base_url="http://localhost:8080/v1",
                      api_key_env="")
        adapter = self.reg.resolve("local")
        with mock.patch("app.providers.openai_compatible_adapter.urlopen",
                        return_value=FakeResponse(ok_reply())) as u:
            run(adapter.generate([{"role": "user", "content": "x"}]))
        self.assertIsNone(u.call_args.args[0].get_header("Authorization"))

    def test_image_ignored_when_no_vision_model(self):
        self.add_acme()
        os.environ["ACME_API_KEY"] = SECRET
        adapter = self.reg.resolve("acme")
        self.assertFalse(adapter.capabilities.vision)
        content = [{"type": "text", "text": "look"},
                   {"type": "image_url", "image_url": {"url": IMG}}]
        with mock.patch("app.providers.openai_compatible_adapter.urlopen",
                        return_value=FakeResponse(ok_reply())) as u:
            out = run(adapter.generate(
                [{"role": "user", "content": content}]))
        body = json.loads(u.call_args.args[0].data)
        self.assertEqual(body["messages"][1]["content"], "look")
        self.assertTrue(out["image_ignored"])

    def test_vision_model_enables_vision(self):
        self.add_acme(vision_model="acme-vision")
        os.environ["ACME_API_KEY"] = SECRET
        adapter = self.reg.resolve("acme")
        self.assertTrue(adapter.capabilities.vision)
        content = [{"type": "text", "text": "look"},
                   {"type": "image_url", "image_url": {"url": IMG}}]
        with mock.patch("app.providers.openai_compatible_adapter.urlopen",
                        return_value=FakeResponse(ok_reply())) as u:
            run(adapter.generate([{"role": "user", "content": content}]))
        self.assertEqual(json.loads(u.call_args.args[0].data)["model"],
                         "acme-vision")

    def test_missing_key_raises_before_any_network_call(self):
        self.add_acme()
        adapter = self.reg.resolve("acme")
        with mock.patch(
                "app.providers.openai_compatible_adapter.urlopen") as u:
            with self.assertRaises(ProviderError):
                run(adapter.generate([{"role": "user", "content": "x"}]))
        u.assert_not_called()


class GeminiAdapterTests(Base):
    def test_missing_key_raises_at_call_time_not_construction(self):
        adapter = self.reg.get("gemini")  # لا يرمي عند الوصف
        self.assertFalse(adapter["configured"])
        os.environ["IDRICI_PROVIDER"] = "gemini"
        with self.assertRaises(ProviderError) as cm:
            run(self.reg.resolve().generate(
                [{"role": "user", "content": "x"}]))
        self.assertIn("GEMINI_API_KEY is not configured", str(cm.exception))

    def test_generate_through_fake_client(self):
        os.environ["GEMINI_API_KEY"] = SECRET
        calls = {}

        class FakeModels:
            def generate_content(self, model, contents):
                calls["model"], calls["contents"] = model, contents
                return mock.Mock(text="from gemini")

        fake = mock.Mock(models=FakeModels())
        os.environ["IDRICI_PROVIDER"] = "gemini"
        adapter = self.reg.resolve()
        with mock.patch.object(GeminiAdapter, "_client", return_value=fake):
            out = run(adapter.generate(
                [{"role": "user", "content": "Hello"}]))
        self.assertEqual(out, {"text": "from gemini", "tool_calls": [],
                               "provider": "gemini"})
        self.assertEqual(calls["model"], "gemini-3.8-flash")
        self.assertIn("user: Hello", calls["contents"])


class ExtensibilityTests(Base):
    def test_new_kind_can_be_registered_without_editing_the_registry(self):
        class EchoAdapter(ProviderAdapter):
            kind = "echo"
            default_label = "Echo"

            def is_configured(self):
                return True

            @property
            def capabilities(self):
                return ProviderCapabilities(text=True, vision=False)

            async def generate(self, messages, tools=None):
                return self.result("echo:" + str(messages[-1]["content"]))

        reg.register_adapter_kind(EchoAdapter)
        self.addCleanup(reg.unregister_adapter_kind, "echo")
        self.assertIn("echo", [k["kind"] for k in reg.adapter_kinds()])
        self.reg.register("my-echo", "echo", make_default=True)
        out = run(self.reg.resolve().generate(
            [{"role": "user", "content": "ping"}]))
        self.assertEqual(out, {"text": "echo:ping", "tool_calls": [],
                               "provider": "my-echo"})
        with self.assertRaises(ProviderConflict):
            reg.register_adapter_kind(EchoAdapter)
        with self.assertRaises(ProviderConfigError):
            reg.register_adapter_kind(object)

    def test_provider_with_unregistered_kind_is_listed_not_crashing(self):
        class TmpAdapter(MockAdapter):
            kind = "tmpkind"

        reg.register_adapter_kind(TmpAdapter)
        self.reg.register("t1", "tmpkind")
        reg.unregister_adapter_kind("tmpkind")
        by = {p["name"]: p for p in self.reg.list()}
        self.assertFalse(by["t1"]["kind_available"])
        with self.assertRaises(ProviderNotFound):
            self.reg.resolve("t1")
        self.assertEqual(by["groq"]["kind_available"], True)

    def test_all_adapters_share_one_interface(self):
        for cls in (GroqAdapter, GeminiAdapter, OpenAICompatibleAdapter,
                    MockAdapter):
            self.assertTrue(issubclass(cls, ProviderAdapter))
            info = cls(ProviderConfig(name="n", kind=cls.kind,
                                      base_url="https://x.example")).describe()
            self.assertEqual(
                set(info) >= {"name", "kind", "enabled", "configured",
                              "capabilities", "model", "api_key_env"}, True)


if __name__ == "__main__":
    unittest.main()
