"""Tests for skill discovery and selection (B84). Selection never runs."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_quality import SkillQuality  # noqa: E402
from app.agent.skill_selector import SkillSelector  # noqa: E402
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"


def plan(*steps):
    return json.dumps({"idrici_skill": 1, "steps": list(steps)})


class SelectorTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.q = SkillQuality(self.store)
        reg = ToolRegistry()

        async def look(query: str):
            return "ok"

        async def deploy(service_id: str):
            return "deployed"

        reg.register(Tool("look", "r", {"query": "t"}, READ, look))
        reg.register(Tool("deploy", "d", {"service_id": "i"}, EXECUTE,
                          deploy))
        self.sel = SkillSelector(self.store, reg)

    def tearDown(self):
        self.tmp.cleanup()

    def add(self, name, desc, content=""):
        return self.store.add_skill(OWNER, name, desc, content)

    def runs(self, skill, statuses):
        v = self.store.get_skill(OWNER, skill["id"])["version"]
        for i, st in enumerate(statuses):
            self.q.record_run(OWNER, skill["id"], v, f"r{i}", st,
                              1 if st == "done" else 0, 1, [])

    def test_best_match_with_steps_requirements_and_version(self):
        content = plan({"tool": "look", "args": {"query": "x"},
                        "note": "find"},
                       {"tool": "deploy", "args": {"service_id": "s1"}})
        s = self.add("Deploy service", "deploy the render service", content)
        self.add("Cook rice", "boil rice", "")
        res = self.sel.select(OWNER, "deploy the service now")
        self.assertEqual(res["status"], "selected")
        self.assertFalse(res["executed"])
        sel = res["selected"]
        self.assertEqual(sel["id"], s["id"])
        self.assertEqual(sel["version"], 1)
        self.assertEqual([x["tool"] for x in sel["steps"]],
                         ["look", "deploy"])
        self.assertEqual(sel["requirements"]["tools"], ["look", "deploy"])
        self.assertEqual(sel["requirements"]["approval_steps"], [2])
        self.assertTrue(sel["requirements"]["ready"])
        self.assertEqual(self.q.runs(OWNER, s["id"]), [])  # nothing logged

    def test_reliability_and_results_break_a_tie(self):
        a = self.add("Backup notes A", "backup the notes folder")
        b = self.add("Backup notes B", "backup the notes folder")
        self.runs(a, ["done"] * 5)
        self.runs(b, ["done", "failed", "done", "failed", "done"])
        res = self.sel.select(OWNER, "backup notes folder")
        self.assertEqual(res["selected"]["id"], a["id"])
        self.assertEqual(res["selected"]["reliability"], "proven")
        self.assertEqual(res["alternatives"][0]["id"], b["id"])

    def test_unreliable_skill_is_rejected_not_selected(self):
        a = self.add("Backup notes", "backup the notes folder")
        self.runs(a, ["failed"] * 4)
        res = self.sel.select(OWNER, "backup notes folder")
        self.assertEqual(res["status"], "no_match")
        self.assertIsNone(res["selected"])
        self.assertEqual(res["rejected"][0]["id"], a["id"])
        self.assertIn("do not invent", res["guidance"].lower())

    def test_only_current_version_counts(self):
        a = self.add("Backup notes", "backup the notes folder")
        self.runs(a, ["failed"] * 4)
        self.q.improve(OWNER, a["id"], "new text", "fix")  # version 2
        res = self.sel.select(OWNER, "backup notes folder")
        self.assertEqual(res["selected"]["version"], 2)
        self.assertEqual(res["selected"]["reliability"], "untested")

    def test_plan_with_missing_tool_is_rejected(self):
        self.add("Ping host", "ping a host",
                 plan({"tool": "ping", "args": {}}))
        res = self.sel.select(OWNER, "ping a host")
        self.assertEqual(res["status"], "no_match")
        self.assertIn("not available", res["rejected"][0]["reason"])

    def test_no_match_and_other_owner_and_empty_task(self):
        self.add("Cook rice", "boil rice")
        res = self.sel.select(OWNER, "translate the contract")
        self.assertEqual(res["status"], "no_match")
        self.assertEqual(res["rejected"], [])
        self.assertEqual(
            self.sel.select("owner-2", "boil rice")["status"], "no_match")
        with self.assertRaises(ValueError):
            self.sel.select(OWNER, "   ")

    def test_text_skill_returns_instructions_not_steps(self):
        self.add("Weekly review", "review the week", "List wins, then plan.")
        sel = self.sel.select(OWNER, "weekly review")["selected"]
        self.assertFalse(sel["executable"])
        self.assertEqual(sel["steps"], [])
        self.assertIn("List wins", sel["instructions"])


if __name__ == "__main__":
    unittest.main()
