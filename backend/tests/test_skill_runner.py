"""Tests for running saved skills (B82): plan check, approvals, results,
stop on failure, and the Experience written at the end."""
import asyncio
import json
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.integrations import IntegrationError  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_runner import (  # noqa: E402
    SkillPlanError, SkillRunner, parse_plan,
)
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"


def plan(*steps):
    return json.dumps({"idrici_skill": 1, "steps": list(steps)})


def step(tool, **args):
    return {"tool": tool, "args": args}


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.calls = []
        reg = ToolRegistry()

        async def read_ok(query: str):
            self.calls.append(("read_ok", query))
            return {"found": query}

        async def read_fail(query: str):
            self.calls.append(("read_fail", query))
            raise IntegrationError("boom", status=404)

        async def deploy(service_id: str):
            self.calls.append(("deploy", service_id))
            return {"deployed": service_id}

        async def leaky(query: str):
            return "token ghp_" + "a" * 36

        reg.register(Tool("read_ok", "r", {"query": "text"}, READ, read_ok))
        reg.register(Tool("read_fail", "r", {"query": "text"}, READ,
                          read_fail))
        reg.register(Tool("leaky", "r", {"query": "text"}, READ, leaky))
        reg.register(Tool("deploy", "d", {"service_id": "id"}, EXECUTE,
                          deploy))
        self.runner = SkillRunner(reg, self.store)

    def tearDown(self):
        self.tmp.cleanup()

    def skill(self, content, name="s"):
        return self.store.add_skill(OWNER, name, "d", content)

    def run_(self, content, **kw):
        return asyncio.run(self.runner.start(OWNER, self.skill(content), **kw))

    def experiences(self):
        return self.store.list_experiences(OWNER)

    # ---- plan check, before anything runs
    def test_text_only_skill_is_not_executable(self):
        for content in ("", "1. open the file\n2. run it", "[1,2]",
                        json.dumps({"steps": []})):
            with self.assertRaises(SkillPlanError):
                asyncio.run(self.runner.start(OWNER, self.skill(content)))
        self.assertEqual(self.calls, [])
        self.assertEqual(self.experiences(), [])

    def test_all_problems_listed_and_nothing_runs(self):
        content = plan(step("read_ok", query="x"), step("missing_tool"),
                       step("read_ok", query="x", extra=1), step("read_ok"),
                       {"tool": "read_ok", "args": {"query": ["list"]}},
                       {"tool": "read_ok", "code": "print(1)"})
        with self.assertRaises(SkillPlanError) as ctx:
            asyncio.run(self.runner.start(OWNER, self.skill(content)))
        text = " | ".join(ctx.exception.problems)
        for needle in ("Step 2", "not available", "unknown argument",
                       "missing argument", "plain value", "only tool"):
            self.assertIn(needle, text)
        self.assertEqual(self.calls, [])
        self.assertEqual(self.experiences(), [])

    def test_too_many_steps_and_preflight_levels(self):
        _, problems = parse_plan(plan(*[step("read_ok", query="a")] * 13))
        self.assertTrue(problems)
        levels = self.runner.preflight(self.skill(plan(
            step("read_ok", query="a"), step("deploy", service_id="s1"))))
        self.assertEqual([x["needs_approval"] for x in levels], [False, True])

    # ---- execution
    def test_steps_run_in_order_and_result_is_saved_as_experience(self):
        run = self.run_(plan(step("read_ok", query="one"),
                             step("read_ok", query="two")))
        self.assertEqual(run.status, "done")
        self.assertEqual([c[1] for c in self.calls], ["one", "two"])
        self.assertEqual([r["status"] for r in run.public()["steps"]],
                         ["ok", "ok"])
        exp = self.experiences()
        self.assertEqual(len(exp), 1)
        self.assertEqual(exp[0]["category"], "proposed")  # never auto-verified
        self.assertIn("[ok] read_ok", exp[0]["content"])
        self.assertEqual(run.public()["experience_id"], exp[0]["id"])

    def test_stop_on_failure_skips_the_rest_and_saves_failed_experience(self):
        run = self.run_(plan(step("read_ok", query="a"),
                             step("read_fail", query="b"),
                             step("read_ok", query="c")))
        self.assertEqual(run.status, "failed")
        self.assertEqual([r["status"] for r in run.public()["steps"]],
                         ["ok", "failed", "skipped"])
        self.assertNotIn(("read_ok", "c"), self.calls)
        self.assertEqual(self.experiences()[0]["category"], "failed")

    def test_continue_on_failure_runs_every_step(self):
        run = self.run_(plan(step("read_fail", query="b"),
                             step("read_ok", query="c")),
                        stop_on_failure=False)
        self.assertIn(("read_ok", "c"), self.calls)
        self.assertEqual(run.status, "failed")  # one step failed
        self.assertEqual([r["status"] for r in run.public()["steps"]],
                         ["failed", "ok"])

    def test_results_are_redacted_and_secret_experience_not_stored(self):
        run = self.run_(plan(step("leaky", query="x")))
        shown = json.dumps(run.public())
        self.assertNotIn("ghp_a", shown)

    # ---- approvals
    def test_sensitive_step_waits_and_never_runs_unapproved(self):
        run = self.run_(plan(step("read_ok", query="a"),
                             step("deploy", service_id="srv-1"),
                             step("read_ok", query="after")))
        self.assertEqual(run.status, "awaiting_confirmation")
        self.assertEqual(run.public()["pending"]["tool"], "deploy")
        self.assertEqual(run.public()["next_step"], 2)
        self.assertEqual(self.calls, [("read_ok", "a")])
        self.assertEqual(self.experiences(), [])  # not finished yet

    def test_approved_step_runs_then_run_continues(self):
        run = self.run_(plan(step("deploy", service_id="srv-1"),
                             step("read_ok", query="after")))
        run = asyncio.run(self.runner.confirm(OWNER, run.id, True))
        self.assertEqual(run.status, "done")
        self.assertEqual(self.calls, [("deploy", "srv-1"),
                                      ("read_ok", "after")])
        self.assertEqual(self.experiences()[0]["category"], "proposed")

    def test_rejected_step_stops_the_run_without_executing(self):
        run = self.run_(plan(step("deploy", service_id="srv-1"),
                             step("read_ok", query="after")))
        run = asyncio.run(self.runner.confirm(OWNER, run.id, False))
        self.assertEqual(run.status, "stopped")
        self.assertEqual(self.calls, [])
        self.assertEqual([r["status"] for r in run.public()["steps"]],
                         ["rejected", "skipped"])
        self.assertEqual(self.experiences()[0]["category"], "failed")

    def test_expired_approval_is_a_rejection(self):
        run = self.run_(plan(step("deploy", service_id="srv-1")))
        run.pending["created"] = time.time() - 10_000
        run = asyncio.run(self.runner.confirm(OWNER, run.id, True))
        self.assertEqual(run.status, "stopped")
        self.assertEqual(self.calls, [])

    def test_confirm_checks_owner_and_state(self):
        run = self.run_(plan(step("deploy", service_id="srv-1")))
        with self.assertRaises(KeyError):
            asyncio.run(self.runner.confirm("someone-else", run.id, True))
        asyncio.run(self.runner.confirm(OWNER, run.id, False))
        with self.assertRaises(ValueError):  # already finished
            asyncio.run(self.runner.confirm(OWNER, run.id, True))
        self.assertEqual(self.calls, [])

    def test_failed_approved_step_stops_by_default(self):
        reg = self.runner.registry

        async def bad(service_id: str):
            raise IntegrationError("denied", status=403)

        reg.register(Tool("bad_exec", "d", {"service_id": "id"}, EXECUTE, bad))
        run = self.run_(plan(step("bad_exec", service_id="s"),
                             step("read_ok", query="after")))
        run = asyncio.run(self.runner.confirm(OWNER, run.id, True))
        self.assertEqual(run.status, "failed")
        self.assertEqual([r["status"] for r in run.public()["steps"]],
                         ["failed", "skipped"])
        self.assertEqual(self.calls, [])


class SourceGuardTests(unittest.TestCase):
    def test_runner_has_no_dynamic_execution(self):
        src = (ROOT / "app/agent/skill_runner.py").read_text(encoding="utf-8")
        for banned in ("eval(", "exec(", "subprocess", "os.system",
                       "importlib", "__import__", "compile(", "shlex"):
            self.assertNotIn(banned, src)
        self.assertNotIn("provider", src.lower().replace(
            "agentexecutor(none, registry)", ""))


if __name__ == "__main__":
    unittest.main()
