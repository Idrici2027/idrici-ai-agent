"""Tests for skill evaluation, failure log, reliability and versions (B83)."""
import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.integrations import IntegrationError  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_quality import SkillQuality, reliability_level  # noqa: E402
from app.agent.skill_runner import SkillRunner  # noqa: E402
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"


def plan(*steps):
    return json.dumps({"idrici_skill": 1, "steps": list(steps)})


def step(tool, **args):
    return {"tool": tool, "args": args}


class QualityTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.q = SkillQuality(self.store)
        self.fail_next = False
        reg = ToolRegistry()

        async def flaky(query: str):
            if self.fail_next:
                raise IntegrationError("service unavailable: token expired",
                                       status=401)
            return "ok"

        async def deploy(service_id: str):
            return "deployed"

        reg.register(Tool("flaky", "r", {"query": "t"}, READ, flaky))
        reg.register(Tool("deploy", "d", {"service_id": "i"}, EXECUTE, deploy))
        self.runner = SkillRunner(reg, self.store)
        self.content = plan(step("flaky", query="a"), step("flaky", query="b"))
        self.skill = self.store.add_skill(OWNER, "S", "desc", self.content)

    def tearDown(self):
        self.tmp.cleanup()

    def run_(self, fail=False, skill=None, **kw):
        self.fail_next = fail
        skill = skill or self.store.get_skill(OWNER, self.skill["id"])
        return asyncio.run(self.runner.start(OWNER, skill, **kw))

    # ---- failure log
    def test_failure_step_tool_and_reason_are_logged(self):
        run = self.run_(fail=True)
        self.assertEqual(run.status, "failed")
        log = self.q.runs(OWNER, self.skill["id"])
        self.assertEqual(len(log), 1)
        f = log[0]["failures"][0]
        self.assertEqual((f["step"], f["tool"], f["kind"]),
                         (1, "flaky", "step_failed"))
        self.assertIn("token expired", f["reason"])
        self.assertEqual(log[0]["first_failed_step"], 1)
        self.assertEqual(log[0]["ok_steps"], 0)
        self.assertTrue(run.public()["logged"])

    def test_failure_on_second_step_and_continue_mode_lists_all(self):
        # step 1 ok, step 2 fails (stop_on_failure=False keeps going)
        calls = {"n": 0}
        orig = self.runner.registry.get("flaky").handler

        async def second_fails(query: str):
            calls["n"] += 1
            if calls["n"] == 2:
                raise IntegrationError("bad request", status=400)
            return "ok"

        self.runner.registry.register(
            Tool("flaky", "r", {"query": "t"}, READ, second_fails))
        self.run_(stop_on_failure=False)
        f = self.q.runs(OWNER, self.skill["id"])[0]["failures"]
        self.assertEqual([x["step"] for x in f], [2])
        self.runner.registry.register(Tool("flaky", "r", {"query": "t"},
                                           READ, orig))

    def test_user_refusal_is_logged_but_not_counted_against_skill(self):
        content = plan(step("deploy", service_id="s"))
        sk = self.store.add_skill(OWNER, "D", "", content)
        run = asyncio.run(self.runner.start(
            OWNER, self.store.get_skill(OWNER, sk["id"])))
        asyncio.run(self.runner.confirm(OWNER, run.id, False))
        ev = self.q.evaluation(OWNER, sk["id"])
        self.assertEqual(ev["current"]["stopped_by_user"], 1)
        self.assertEqual(ev["current"]["reliability"], "untested")
        self.assertIsNone(ev["current"]["success_rate"])
        self.assertEqual(self.q.runs(OWNER, sk["id"])[0]["failures"][0]["kind"],
                         "rejected")

    def test_plan_that_does_not_pass_the_check_is_not_logged(self):
        sk = self.store.add_skill(OWNER, "Bad", "", plan(step("nope")))
        with self.assertRaises(Exception):
            asyncio.run(self.runner.start(
                OWNER, self.store.get_skill(OWNER, sk["id"])))
        self.assertEqual(self.q.runs(OWNER, sk["id"]), [])

    # ---- evaluation / reliability
    def test_reliability_levels(self):
        D, F = "done", "failed"
        self.assertEqual(reliability_level([]), "untested")
        self.assertEqual(reliability_level([D, D]), "experimental")
        self.assertEqual(reliability_level([D] * 5), "proven")
        self.assertEqual(reliability_level([D] * 4 + [F]), "reliable")
        self.assertEqual(reliability_level([F, D, F, D]), "unstable")
        self.assertEqual(reliability_level([D, D, D, F, F]), "unreliable")
        self.assertEqual(reliability_level([F, F, F, D]), "unreliable")
        # only the last 10 runs count: old failures age out
        self.assertEqual(reliability_level([F] * 5 + [D] * 10), "proven")

    def test_evaluation_updates_with_each_run(self):
        levels = []
        for fail in (False, False, False, True, True):
            levels.append(self.run_(fail=fail).public()["reliability"])
        self.assertEqual(levels, ["experimental", "experimental", "reliable",
                                  "reliable", "unreliable"])
        ev = self.q.evaluation(OWNER, self.skill["id"])
        cur = ev["current"]
        self.assertEqual((cur["runs"], cur["done"], cur["failed"]), (5, 3, 2))
        self.assertEqual(cur["success_rate"], 0.6)
        self.assertEqual(cur["reliability"], "unreliable")
        hot = ev["failure_hotspots"][0]
        self.assertEqual((hot["step"], hot["tool"], hot["count"]),
                         (1, "flaky", 2))
        self.assertEqual(self.q.runs(OWNER, self.skill["id"])[0]
                         ["reliability_after"], "unreliable")

    def test_evaluation_is_owner_scoped(self):
        self.assertIsNone(self.q.evaluation("other", self.skill["id"]))
        self.assertIsNone(self.q.versions("other", self.skill["id"]))

    # ---- versions
    def test_new_skill_has_version_one(self):
        v = self.q.versions(OWNER, self.skill["id"])
        self.assertEqual([x["version"] for x in v], [1])
        self.assertTrue(v[0]["current"])
        self.assertEqual(self.store.get_skill(OWNER, self.skill["id"])
                         ["version"], 1)

    def test_improve_keeps_previous_version_and_history(self):
        old_text = self.content
        new_text = plan(step("flaky", query="a"), step("flaky", query="b2"))
        out = self.q.improve(OWNER, self.skill["id"], new_text,
                             "Step 2 used the wrong query")
        self.assertEqual(out["version"], 2)
        self.assertTrue(out["current"])
        self.assertIn("changed step(s): [2]", out["summary"])
        cur = self.store.get_skill(OWNER, self.skill["id"])
        self.assertEqual((cur["version"], cur["content"]), (2, new_text))
        v1 = self.q.version(OWNER, self.skill["id"], 1)
        self.assertEqual(v1["content"], old_text)
        self.assertFalse(v1["current"])
        hist = self.q.versions(OWNER, self.skill["id"])
        self.assertEqual([h["version"] for h in hist], [1, 2])
        self.assertEqual(hist[1]["reason"], "Step 2 used the wrong query")

    def test_stats_are_kept_per_version(self):
        self.run_(fail=True)
        self.q.improve(OWNER, self.skill["id"],
                       plan(step("flaky", query="fixed")), "fix")
        run = self.run_()
        self.assertEqual(run.public()["skill_version"], 2)
        ev = self.q.evaluation(OWNER, self.skill["id"])
        self.assertEqual(ev["current"]["runs"], 1)
        self.assertEqual(ev["current"]["reliability"], "experimental")
        by = {v["version"]: v for v in ev["versions"]}
        self.assertEqual(by[1]["failed"], 1)
        self.assertEqual(by[2]["done"], 1)
        self.assertEqual(ev["overall"]["runs"], 2)

    def test_running_never_changes_the_skill(self):
        before = self.store.get_skill(OWNER, self.skill["id"])
        for fail in (True, False, True):
            self.run_(fail=fail)
        after = self.store.get_skill(OWNER, self.skill["id"])
        self.assertEqual(before, after)
        self.assertEqual(len(self.q.versions(OWNER, self.skill["id"])), 1)

    def test_improve_refuses_bad_input(self):
        sid = self.skill["id"]
        for args in ((self.content, "same"),
                     ("1. just text", "degrades a plan"),
                     (plan(step("flaky", query="x")), "  "),
                     (plan(step("flaky", query="x")) , "k" * 301)):
            with self.assertRaises(ValueError):
                self.q.improve(OWNER, sid, *args)
        with self.assertRaises(ValueError):  # secrets are never stored
            self.q.improve(OWNER, sid, "password is hunter2 " * 3 + "x",
                           "r")
        with self.assertRaises(KeyError):
            self.q.improve("other", sid, plan(step("flaky", query="x")), "r")
        self.assertEqual(len(self.q.versions(OWNER, sid)), 1)

    def test_saving_same_name_keeps_old_text_as_version(self):
        self.store.add_skill(OWNER, "s", "desc2", plan(step("flaky", query="z")))
        hist = self.q.versions(OWNER, self.skill["id"])
        self.assertEqual([h["version"] for h in hist], [1, 2])
        self.assertEqual(self.q.version(OWNER, self.skill["id"], 1)["content"],
                         self.content)
        # saving identical text again adds nothing
        self.store.add_skill(OWNER, "s", "desc2", plan(step("flaky", query="z")))
        self.assertEqual(len(self.q.versions(OWNER, self.skill["id"])), 2)

    def test_legacy_skill_without_version_rows(self):
        conn = self.store._conn()
        with conn:
            conn.execute("DELETE FROM skill_versions")
        conn.close()
        self.assertEqual([v["version"] for v in
                          self.q.versions(OWNER, self.skill["id"])], [1])
        out = self.q.improve(OWNER, self.skill["id"],
                             plan(step("flaky", query="n")), "first change")
        self.assertEqual(out["version"], 2)
        self.assertEqual(self.q.version(OWNER, self.skill["id"], 1)["content"],
                         self.content)

    def test_versions_are_never_deleted_by_this_code(self):
        src = (ROOT / "app/agent/skill_quality.py").read_text(encoding="utf-8")
        self.assertNotIn("DELETE FROM", src)
        self.assertNotIn("UPDATE skill_versions", src)
        self.assertNotIn("UPDATE skill_run_log", src)


if __name__ == "__main__":
    unittest.main()
