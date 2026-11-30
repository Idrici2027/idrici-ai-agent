"""اختبارات تصنيف قدرة التنفيذ المحلي ونتيجته لمحرك التوجيه (B111)."""
import json
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.core import AgentTask  # noqa: E402
from app.agent.execution_locality import (  # noqa: E402
    CLASS_API, CLASS_LOCAL, CLASS_MIXED, LocalityClassifier,
    local_model_status,
)
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_runner import RunStore, SkillRunner  # noqa: E402
from app.agent.task_knowledge import TaskKnowledge  # noqa: E402
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402
from app.providers.registry import ProviderRegistry  # noqa: E402
from app.providers.router import ProviderRouter  # noqa: E402

OWNER = "owner-1"


def plan(*steps):
    return json.dumps({"idrici_skill": 1, "steps": list(steps)})


def st(tool, **args):
    return {"tool": tool, "args": args}


class FakeAdapter:
    def __init__(self, kind, local_only=True, configured=True):
        self.kind, self.local_only = kind, local_only
        self._configured = configured

    def is_configured(self):
        return self._configured


class FakeCfg:
    def __init__(self, name, enabled=True):
        self.name, self.enabled = name, enabled


class FakeRouter:
    """موجّه مزيّف: سجل ومعاينة فقط، ويسجّل كل استدعاء."""

    def __init__(self, adapters=(), selected="groq"):
        self._adapters, self.selected = list(adapters), selected
        self.previews = 0
        outer = self

        class Reg:
            def adapters(self):
                return outer._adapters

        self.registry = Reg()

    def preview(self, requirements=None, *, name=None):
        self.previews += 1
        return {"selected": self.selected}


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.calls = []
        self.reg = ToolRegistry()

        def make(name):
            async def fn(query: str = "x"):
                self.calls.append(name)  # يجب ألا يُستدعى أي منها أبداً
                return {}
            return fn

        for name, params, level in (
                ("memory_search", {"query": "t"}, READ),
                ("skill_search", {"query": "t"}, READ),
                ("look", {"query": "t"}, READ),          # شبكية
                ("deploy", {"query": "t"}, EXECUTE)):    # شبكية وتغيّر شيئاً
            self.reg.register(Tool(name, "d", params, level, make(name)))
        self.runner = SkillRunner(self.reg, self.store, RunStore())
        self.cls = LocalityClassifier(self.store, self.runner)

    def tearDown(self):
        self.tmp.cleanup()

    def skill(self, name, desc, *steps):
        return self.store.add_skill(OWNER, name, desc, plan(*steps))

    def tables(self):
        conn = self.store._conn()
        try:
            names = [r[0] for r in conn.execute(
                "SELECT name FROM sqlite_master WHERE type='table' "
                "ORDER BY name").fetchall()]
            return {n: conn.execute(f"SELECT COUNT(*) FROM {n}").fetchone()[0]
                    for n in names}
        finally:
            conn.close()


class ClassTests(Base):
    def test_local_skill_with_local_tools_is_local(self):
        self.skill("notes lookup", "find saved notes in memory",
                   st("memory_search", query="notes"))
        out = self.cls.classify(OWNER, "find saved notes in memory")
        self.assertEqual(out["route"], CLASS_LOCAL)
        unit = out["units"][0]
        self.assertEqual(unit["source"]["kind"], "skill")
        self.assertEqual(unit["tools"], {"local": ["memory_search"],
                                         "network": []})
        names = {c["name"]: c["ok"] for c in unit["checks"]}
        self.assertTrue(names["tools_registered"])
        self.assertTrue(names["inputs_present"])
        self.assertFalse(out["needs_provider"])
        self.assertFalse(out["needs_network_tools"])
        self.assertFalse(out["executed"])

    def test_network_skill_is_api(self):
        self.skill("remote probe", "probe remote service status",
                   st("look", query="svc"))
        out = self.cls.classify(OWNER, "probe remote service status")
        self.assertEqual(out["route"], CLASS_API)
        self.assertEqual(out["units"][0]["tools"]["network"], ["look"])
        self.assertTrue(out["needs_network_tools"])
        self.assertFalse(out["needs_provider"])   # أداة شبكية لا مزود لغوي

    def test_skill_mixing_local_and_network_tools_is_mixed(self):
        self.skill("sync notes", "sync saved notes with remote service",
                   st("memory_search", query="n"), st("look", query="n"))
        out = self.cls.classify(OWNER, "sync saved notes with remote service")
        self.assertEqual(out["route"], CLASS_MIXED)
        self.assertEqual(out["mixed_units"], [0])

    def test_two_subtasks_one_local_one_api_is_mixed(self):
        self.skill("notes lookup", "find saved notes in memory",
                   st("memory_search", query="notes"))
        self.skill("remote probe", "probe remote service status",
                   st("look", query="svc"))
        out = self.cls.classify(
            OWNER, "find saved notes and probe remote service", subtasks=[
                {"goal": "find saved notes in memory"},
                {"goal": "probe remote service status"}])
        self.assertEqual(out["route"], CLASS_MIXED)
        self.assertEqual(out["local_units"], [0])
        self.assertEqual(out["api_units"], [1])

    def test_explicit_internet_beside_local_source_is_mixed(self):
        self.skill("notes lookup", "find saved notes in memory",
                   st("memory_search", query="notes"))
        out = self.cls.classify(
            OWNER, "find saved notes in memory from the internet")
        self.assertEqual(out["route"], CLASS_MIXED)
        self.assertTrue(out["units"][0]["explicit_network"])
        self.assertTrue(out["units"][0]["blockers"])


class VerificationTests(Base):
    def test_missing_tool_is_never_local(self):
        self.skill("ghost", "run the ghost analysis of notes",
                   st("ghost_tool", query="n"))
        out = self.cls.classify(OWNER, "run the ghost analysis of notes")
        self.assertNotEqual(out["route"], CLASS_LOCAL)
        unit = out["units"][0]
        self.assertEqual(unit["class"], CLASS_API)
        self.assertTrue(any("ghost" in b for b in unit["blockers"]))
        self.assertTrue(unit["needs_language_model"])

    def test_tool_removed_after_skill_saved_is_not_local(self):
        self.skill("notes lookup", "find saved notes in memory",
                   st("memory_search", query="notes"))
        self.assertEqual(self.cls.classify(
            OWNER, "find saved notes in memory")["route"], CLASS_LOCAL)
        only_net = ToolRegistry()
        only_net.register(self.reg.get("look"))
        cls = LocalityClassifier(
            self.store, SkillRunner(only_net, self.store, RunStore()))
        out = cls.classify(OWNER, "find saved notes in memory")
        self.assertEqual(out["route"], CLASS_API)

    def test_no_source_requires_language_model_not_local(self):
        out = self.cls.classify(OWNER, "write a poem about autumn")
        unit = out["units"][0]
        self.assertEqual(out["route"], CLASS_API)
        self.assertEqual(unit["source"]["kind"], "language_model")
        self.assertFalse(unit["source"]["local"])
        self.assertTrue(unit["needs_provider"])
        self.assertTrue(out["needs_provider"])
        self.assertFalse(out["local_model"]["installed"])
        self.assertIn("لا نموذج محلي", out["summary"])
        self.assertFalse(unit["checks"][0]["ok"])

    def test_other_owner_skill_is_not_used(self):
        self.store.add_skill("owner-2", "notes lookup",
                             "find saved notes in memory",
                             plan(st("memory_search", query="notes")))
        out = self.cls.classify(OWNER, "find saved notes in memory")
        self.assertEqual(out["route"], CLASS_API)

    def test_inquiry_answered_from_local_knowledge_is_local(self):
        k = TaskKnowledge(self.store, self.reg)
        t = AgentTask(id="t1", goal="search support tickets for billing",
                      status="done", owner_id=OWNER)
        t.steps = [{"tool": "memory_search", "args": {"query": "billing"},
                    "status": "ok", "result": "ok"}]
        t.messages, t.reply, t.created = [], "", time.time() - 100
        k.extract_task(OWNER, t)
        out = self.cls.classify(OWNER, "what do we know about support "
                                       "tickets for billing")
        self.assertEqual(out["units"][0]["source"]["kind"], "knowledge")
        self.assertEqual(out["route"], CLASS_LOCAL)
        self.assertTrue(any(c["name"] == "knowledge_present"
                            for c in out["units"][0]["checks"]))

    def test_action_is_not_answered_from_knowledge(self):
        out = self.cls.classify(OWNER, "create the billing report")
        self.assertEqual(out["route"], CLASS_API)

    def test_empty_task_and_bad_bindings_rejected(self):
        with self.assertRaises(ValueError):
            self.cls.classify(OWNER, "   ")
        with self.assertRaises(ValueError):
            self.cls.classify(OWNER, "find notes", bindings=["x"])


class SafetyTests(Base):
    def test_nothing_executed_written_or_called(self):
        self.skill("notes lookup", "find saved notes in memory",
                   st("memory_search", query="notes"))
        self.skill("remote probe", "probe remote service status",
                   st("deploy", query="svc"))
        before = self.tables()
        self.cls.classify(OWNER, "find saved notes in memory")
        self.cls.classify(OWNER, "probe remote service status")
        self.assertEqual(self.calls, [])
        self.assertEqual(self.tables(), before)

    def test_result_is_json_safe(self):
        self.skill("notes lookup", "find saved notes in memory",
                   st("memory_search", query="notes"))
        out = self.cls.classify(OWNER, "find saved notes in memory",
                                router=FakeRouter(), online=True)
        json.dumps(out, ensure_ascii=False)


class LocalModelTests(unittest.TestCase):
    def test_no_router_means_not_installed(self):
        self.assertFalse(local_model_status(None)["installed"])

    def test_mock_adapter_is_not_a_model(self):
        r = FakeRouter([(FakeCfg("mock"), FakeAdapter("mock"))])
        self.assertFalse(local_model_status(r)["installed"])

    def test_disabled_or_unconfigured_not_counted(self):
        r = FakeRouter([
            (FakeCfg("a", enabled=False), FakeAdapter("llamalocal")),
            (FakeCfg("b"), FakeAdapter("llamalocal", configured=False)),
            (FakeCfg("c"), FakeAdapter("groq", local_only=False)),
            (FakeCfg("d"), None)])
        self.assertFalse(local_model_status(r)["installed"])

    def test_real_registered_local_adapter_is_reported(self):
        r = FakeRouter([(FakeCfg("llm"), FakeAdapter("llamalocal"))])
        out = local_model_status(r)
        self.assertEqual((out["installed"], out["providers"]),
                         (True, ["llm"]))

    def test_unreadable_registry_is_not_installed(self):
        class Broken:
            class registry:
                @staticmethod
                def adapters():
                    raise RuntimeError("boom")
        self.assertFalse(local_model_status(Broken())["installed"])

    def test_language_task_local_only_with_real_local_model(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        store = MemoryStore(Path(tmp.name) / "t.db")
        cls = LocalityClassifier(
            store, SkillRunner(ToolRegistry(), store, RunStore()))
        router = FakeRouter([(FakeCfg("llm"), FakeAdapter("llamalocal"))])
        out = cls.classify(OWNER, "write a poem about autumn", router=router)
        self.assertEqual(out["route"], CLASS_LOCAL)
        self.assertFalse(out["needs_provider"])
        self.assertEqual(router.previews, 0)


class ReadinessTests(Base):
    def test_readiness_follows_connectivity_and_provider(self):
        self.skill("remote probe", "probe remote service status",
                   st("look", query="svc"))
        task = "probe remote service status"
        off = self.cls.classify(OWNER, task, online=False)
        self.assertFalse(off["readiness"]["api_part_ready"])
        unknown = self.cls.classify(OWNER, task, online=None)
        self.assertIsNone(unknown["readiness"]["api_part_ready"])
        on = self.cls.classify(OWNER, task, online=True)
        self.assertTrue(on["readiness"]["api_part_ready"])

    def test_language_task_needs_an_available_provider(self):
        task = "write a poem about autumn"
        none = self.cls.classify(OWNER, task, router=FakeRouter(selected=None),
                                 online=True)
        self.assertFalse(none["readiness"]["api_part_ready"])
        ok = self.cls.classify(OWNER, task, router=FakeRouter(selected="x"),
                               online=True)
        self.assertTrue(ok["readiness"]["api_part_ready"])
        self.assertEqual(ok["readiness"]["provider_selected"], "x")

    def test_local_task_never_asks_the_provider_or_connectivity(self):
        self.skill("notes lookup", "find saved notes in memory",
                   st("memory_search", query="notes"))
        router = FakeRouter()
        out = self.cls.classify(OWNER, "find saved notes in memory",
                                router=router, online=False)
        self.assertEqual(router.previews, 0)
        self.assertIsNone(out["readiness"]["api_part_ready"])
        self.assertTrue(out["readiness"]["local_part_ready"])


class RouterHandoffTests(Base):
    def setUp(self):
        super().setUp()
        self.router = ProviderRouter(ProviderRegistry(self.store))

    def test_local_route_asks_no_provider(self):
        res = self.router.route_for({"route": "local",
                                     "needs_provider": False,
                                     "local_units": [0]})
        self.assertEqual(res["route"], "local")
        self.assertFalse(res["provider_required"])
        self.assertIsNone(res["provider"])
        self.assertFalse(res["executed"])

    def test_api_route_previews_a_provider_without_network(self):
        self.skill("remote probe", "probe", st("look", query="x"))
        out = self.cls.classify(OWNER, "write a poem about autumn")
        res = self.router.route_for(out)
        self.assertTrue(res["provider_required"])
        self.assertIsNotNone(res["provider"])
        self.assertIsInstance(res["provider_available"], bool)
        self.assertEqual(res["api_units"], [0])

    def test_mixed_route_keeps_local_and_api_units(self):
        self.skill("notes lookup", "find saved notes in memory",
                   st("memory_search", query="notes"))
        out = self.cls.classify(
            OWNER, "find saved notes and write a poem", subtasks=[
                {"goal": "find saved notes in memory"},
                {"goal": "write a poem about autumn"}])
        res = self.router.route_for(out)
        self.assertEqual(res["route"], "mixed")
        self.assertEqual(res["local_units"], [0])
        self.assertEqual(res["api_units"], [1])

    def test_invalid_route_rejected(self):
        with self.assertRaises(ValueError):
            self.router.route_for({"route": "maybe"})

    def test_router_scope_guard_names_unchanged(self):
        names = {n.lower() for n in dir(ProviderRouter)}
        self.assertFalse([n for n in names if "offline" in n or "failover"
                          in n])
        self.assertEqual({n for n in names if "retr" in n},
                         {"execute_with_retry", "retry_status",
                          "retry_status_for_task", "recent_retries"})


if __name__ == "__main__":
    unittest.main()
