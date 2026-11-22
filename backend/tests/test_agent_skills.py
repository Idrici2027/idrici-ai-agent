"""Tests for skills inside the task planner (B85)."""
import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.core import AgentExecutor  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_selector import SkillSelector  # noqa: E402
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"


class Scripted:
    def __init__(self, *replies):
        self.replies, self.seen = list(replies), []

    async def generate(self, messages, tools=None):
        self.seen.append(list(messages))
        return {"text": self.replies.pop(0), "tool_calls": [],
                "provider": "scripted"}


def final(text="done"):
    return json.dumps({"final": text})


def registry(with_deploy=True):
    reg, calls = ToolRegistry(), []

    async def look(query: str):
        calls.append("look")
        return "ok"

    async def deploy(service_id: str):
        calls.append("deploy")
        return "deployed"

    reg.register(Tool("look", "r", {"query": "t"}, READ, look))
    if with_deploy:
        reg.register(Tool("deploy", "d", {"service_id": "i"}, EXECUTE,
                          deploy))
    return reg, calls


PLAN = json.dumps({"idrici_skill": 1, "steps": [
    {"tool": "look", "args": {"query": "status"}, "note": "check first"},
    {"tool": "deploy", "args": {"service_id": "s1"}}]})


class AgentSkillTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.store.add_skill(OWNER, "Deploy service",
                             "deploy the render service", PLAN)
        self.reg, self.calls = registry()
        self.sel = SkillSelector(self.store, self.reg)

    def tearDown(self):
        self.tmp.cleanup()

    def start(self, prov, goal="deploy the service", owner=OWNER,
              reg=None, skills="default"):
        ex = AgentExecutor(prov, reg or self.reg, None,
                           self.sel if skills == "default" else skills)
        return asyncio.run(ex.start(goal, None, owner))

    def test_skill_is_added_to_the_plan_before_the_model_answers(self):
        prov = Scripted(final())
        task = self.start(prov)
        self.assertEqual(task.skill_status, "adopted")
        pub = task.public()["skill"]
        self.assertEqual((pub["name"], pub["version"]),
                         ("Deploy service", 1))
        self.assertEqual(pub["requirements"]["tools"], ["look", "deploy"])
        self.assertEqual(pub["requirements"]["approval_steps"], [2])
        self.assertEqual([s["tool"] for s in pub["steps"]],
                         ["look", "deploy"])
        system = [m["content"] for m in prov.seen[0]
                  if m["role"] == "system"]
        self.assertEqual(len(system), 2)
        self.assertIn("deploy({\"service_id\": \"s1\"}) "
                      "[needs user approval]", system[1])
        self.assertEqual(self.calls, [])  # nothing ran by itself
        self.assertEqual(task.steps, [])

    def test_sensitive_step_still_waits_for_the_user(self):
        prov = Scripted(json.dumps({"tool": "deploy",
                                    "args": {"service_id": "s1"}}))
        task = self.start(prov)
        self.assertEqual(task.status, "awaiting_confirmation")
        self.assertEqual(task.pending["tool"], "deploy")
        self.assertEqual(self.calls, [])

    def test_no_matching_skill_gives_an_ordinary_plan(self):
        prov = Scripted(final("ok"))
        task = self.start(prov, goal="translate the contract")
        self.assertEqual((task.skill, task.skill_status),
                         (None, "no_match"))
        self.assertEqual(task.status, "done")
        self.assertEqual([m["role"] for m in prov.seen[0]],
                         ["system", "user"])

    def test_skill_needing_a_tool_the_executor_lacks_is_not_used(self):
        reg, _ = registry(with_deploy=False)
        task = self.start(Scripted(final()), reg=reg)
        self.assertEqual((task.skill, task.skill_status),
                         (None, "requirements_not_met"))
        self.assertEqual(task.status, "done")

    def test_selector_failure_never_blocks_the_agent(self):
        class Broken:
            def select(self, owner_id, task):
                raise RuntimeError("db down")

        task = self.start(Scripted(final()), skills=Broken())
        self.assertEqual((task.skill, task.skill_status),
                         (None, "unavailable"))
        self.assertEqual(task.status, "done")

    def test_without_owner_or_selector_nothing_is_asked(self):
        self.assertEqual(
            self.start(Scripted(final()), owner=None).skill_status,
            "not_checked")
        self.assertEqual(
            self.start(Scripted(final()), skills=None).skill_status,
            "not_checked")


if __name__ == "__main__":
    unittest.main()
