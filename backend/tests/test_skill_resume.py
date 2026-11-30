"""Tests for running a task's adopted skill plan, stop and resume (B86)."""
import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.core import AgentExecutor  # noqa: E402
from app.agent.integrations import IntegrationError  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_quality import SkillQuality  # noqa: E402
from app.agent.skill_runner import SkillPlanError, SkillRunner  # noqa: E402
from app.agent.skill_selector import SkillSelector  # noqa: E402
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"
PLAN = json.dumps({"idrici_skill": 1, "steps": [
    {"tool": "look", "args": {"query": "a"}},
    {"tool": "fetch", "args": {"query": "b"}},
    {"tool": "deploy", "args": {"service_id": "s1"}}]})


class Scripted:
    async def generate(self, messages, tools=None):
        return {"text": json.dumps({"final": "ok"}), "tool_calls": []}


class ResumeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.q = SkillQuality(self.store)
        self.calls, self.fail_fetch = [], False
        self.reg = ToolRegistry()

        async def look(query: str):
            self.calls.append("look")
            return "ok"

        async def fetch(query: str):
            self.calls.append("fetch")
            if self.fail_fetch:
                raise IntegrationError("token expired", status=401)
            return "ok"

        async def deploy(service_id: str):
            self.calls.append("deploy")
            return "deployed"

        self.reg.register(Tool("look", "r", {"query": "t"}, READ, look))
        self.reg.register(Tool("fetch", "r", {"query": "t"}, READ, fetch))
        self.reg.register(Tool("deploy", "d", {"service_id": "i"}, EXECUTE,
                               deploy))
        self.store.add_skill(OWNER, "Deploy service",
                             "deploy the render service", PLAN)
        self.runner = SkillRunner(self.reg, self.store)
        ex = AgentExecutor(Scripted(), self.reg, None,
                           SkillSelector(self.store, self.reg))
        self.task = asyncio.run(ex.start("deploy the service", None, OWNER))

    def tearDown(self):
        self.tmp.cleanup()

    def go(self, coro):
        return asyncio.run(coro)

    def test_task_plan_runs_in_order_and_needs_approval(self):
        run = self.go(self.runner.start_for_task(OWNER, self.task))
        self.assertEqual(run.status, "awaiting_confirmation")
        self.assertEqual(self.calls, ["look", "fetch"])  # deploy waits
        self.assertEqual(self.task.public()["skill_run_id"], run.id)
        run = self.go(self.runner.confirm(OWNER, run.id, True))
        self.assertEqual((run.status, self.calls[-1]), ("done", "deploy"))
        self.assertEqual([r["plan_step"] for r in run.results], [1, 2, 3])
        with self.assertRaises(ValueError):  # not started twice
            self.go(self.runner.start_for_task(OWNER, self.task))

    def test_other_owner_cannot_run_the_task_plan(self):
        with self.assertRaises(KeyError):
            self.go(self.runner.start_for_task("owner-2", self.task))

    def test_failure_then_resume_does_not_repeat_finished_steps(self):
        self.fail_fetch = True
        run = self.go(self.runner.start_for_task(OWNER, self.task))
        self.assertEqual(run.status, "failed")
        self.assertTrue(run.public()["resumable"])
        self.assertEqual(self.calls, ["look", "fetch"])
        self.fail_fetch = False
        run = self.go(self.runner.resume(OWNER, run.id))
        self.assertEqual(run.status, "awaiting_confirmation")
        self.assertEqual(self.calls, ["look", "fetch", "fetch"])  # no look
        run = self.go(self.runner.confirm(OWNER, run.id, True))
        self.assertEqual(run.status, "done")
        self.assertEqual(self.calls.count("look"), 1)
        hist = [(r["plan_step"], r["attempt"], r["status"])
                for r in run.results]
        self.assertEqual(hist, [(1, 1, "ok"), (2, 1, "failed"),
                                (2, 2, "ok"), (3, 2, "ok")])
        log = self.q.runs(OWNER, run.skill_id)  # newest first
        self.assertEqual([r["status"] for r in log], ["done", "failed"])
        self.assertEqual(log[0]["failures"], [])  # old failure not re-logged
        self.assertEqual(log[1]["failures"][0]["step"], 2)

    def test_rejected_step_stops_and_resume_asks_again(self):
        run = self.go(self.runner.start_for_task(OWNER, self.task))
        run = self.go(self.runner.confirm(OWNER, run.id, False))
        self.assertEqual(run.status, "stopped")
        n = len(self.calls)
        run = self.go(self.runner.resume(OWNER, run.id))
        self.assertEqual(run.status, "awaiting_confirmation")
        self.assertEqual(len(self.calls), n)  # nothing ran, asks first
        self.assertEqual(run.pending["step"], 3)
        run = self.go(self.runner.confirm(OWNER, run.id, True))
        self.assertEqual(run.status, "done")

    def test_resume_refused_when_not_resumable_or_tool_gone(self):
        run = self.go(self.runner.start_for_task(OWNER, self.task))
        with self.assertRaises(ValueError):  # waiting for approval
            self.go(self.runner.resume(OWNER, run.id))
        with self.assertRaises(KeyError):
            self.go(self.runner.resume("owner-2", run.id))
        run = self.go(self.runner.confirm(OWNER, run.id, False))
        self.runner.registry._tools.pop("deploy")
        before = (run.status, len(run.results), len(self.calls))
        with self.assertRaises(SkillPlanError):
            self.go(self.runner.resume(OWNER, run.id))
        self.assertEqual((run.status, len(run.results), len(self.calls)),
                         before)


if __name__ == "__main__":
    unittest.main()
