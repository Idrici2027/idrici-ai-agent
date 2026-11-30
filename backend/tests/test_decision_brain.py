"""اختبارات عقل القرار: التحليل والقدرات والبدائل والاختيار والتكيّف (B101)."""
import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.decision_brain import DecisionBrain, MAX_ATTEMPTS  # noqa: E402
from app.agent.integrations import IntegrationError  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_runner import RunStore, SkillRunner  # noqa: E402
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"


def plan(*steps):
    return json.dumps({"idrici_skill": 1, "steps": list(steps)})


def st(tool, **args):
    return {"tool": tool, "args": args}


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.reg = ToolRegistry()

        async def look(query: str):
            return {"found": query}

        async def boom(query: str):
            raise IntegrationError("boom", status=404)

        async def deploy(service_id: str):
            return {"ok": True}

        async def mem(query: str):
            return []

        for name, params, level, fn in (
                ("look", {"query": "t"}, READ, look),
                ("boom", {"query": "t"}, READ, boom),
                ("memory_search", {"query": "t"}, READ, mem),
                ("deploy", {"service_id": "id"}, EXECUTE, deploy)):
            self.reg.register(Tool(name, "d", params, level, fn))
        self.runner = SkillRunner(self.reg, self.store, RunStore())
        self.brain = DecisionBrain(self.store, self.runner)

    def tearDown(self):
        self.tmp.cleanup()

    def skill(self, name, content):
        return self.store.add_skill(OWNER, name, name, content)

    def table(self, name):
        conn = self.store._conn()
        try:
            return [tuple(r) for r in conn.execute(
                f"SELECT * FROM {name}").fetchall()]
        finally:
            conn.close()


class AnalysisTests(Base):
    def test_criteria_are_verifiable_and_flags(self):
        a = self.brain.analyze_goal(OWNER, "search tickets then deploy service")
        self.assertEqual(a["kind"], "action")
        self.assertIn("deploy", a["sensitive_terms"])
        self.assertEqual(len(a["subtasks"]), 2)
        for c in a["success_criteria"]:
            self.assertTrue(c["evidence"]["source"] and c["evidence"]["expect"])
        self.assertFalse(a["executed"])

    def test_internet_and_inquiry_detection(self):
        a = self.brain.analyze_goal(OWNER, "download https://x.org/file")
        self.assertTrue(a["needs_internet"])
        b = self.brain.analyze_goal(OWNER, "ما هي ملاحظات الإصدار الأخير")
        self.assertEqual(b["kind"], "inquiry")
        self.assertFalse(b["needs_internet"])

    def test_empty_goal_rejected(self):
        with self.assertRaises(ValueError):
            self.brain.analyze_goal(OWNER, "   ")


class CapabilityTests(Base):
    def test_tools_grouped_local_network(self):
        c = self.brain.assess_capabilities(OWNER, "search tickets")
        self.assertIn("memory_search", c["tools"]["local_read"])
        self.assertIn("look", c["tools"]["network_read"])
        self.assertIn("deploy", c["tools"]["network_execute"])

    def test_gap_when_internet_needed_without_network_tools(self):
        only_local = ToolRegistry()
        only_local.register(self.reg.get("memory_search"))
        brain = DecisionBrain(self.store,
                              SkillRunner(only_local, self.store, RunStore()))
        a = brain.analyze_goal(OWNER, "download the report from the web")
        c = brain.assess_capabilities(OWNER, "download the report", a)
        self.assertEqual(c["gaps"][0]["kind"], "requires_internet")
        d = brain.decide(OWNER, "download the report from the web")
        self.assertEqual(d["current"]["kind"], "ask_user")
        self.assertEqual(len(d["attempts"]), 1)


class DecideTests(Base):
    def test_selects_skill_and_records_no_evidence_honestly(self):
        self.skill("Search tickets", plan(st("look", query="a")))
        d = self.brain.decide(OWNER, "search tickets")
        cur = d["current"]
        self.assertEqual(cur["kind"], "skill")
        alt = next(a for a in cur["alternatives"] if a["key"] == cur["path_key"])
        self.assertEqual(alt["success"]["basis"], "none")
        self.assertIsNone(alt["success"]["rate"])
        self.assertIsNone(alt["time"]["measured_seconds"])
        self.assertIn("محايداً", cur["rationale"])
        self.assertFalse(d["executed"])
        self.assertEqual(self.table("composite_plans"), [])

    def test_no_source_falls_back_to_ask_user(self):
        d = self.brain.decide(OWNER, "organise the quarterly archive")
        self.assertEqual(d["current"]["kind"], "ask_user")
        self.assertIn("لا مسار", d["current"]["rationale"])

    def test_unmet_requirements_make_path_infeasible(self):
        self.skill("Ghost lookup", plan(st("missing_tool", query="a")))
        d = self.brain.decide(OWNER, "ghost lookup")
        self.assertEqual(d["current"]["kind"], "ask_user")

    def test_commit_creates_only_a_draft_plan(self):
        self.skill("Search tickets", plan(st("look", query="a")))
        d = self.brain.decide(OWNER, "search tickets")
        out = self.brain.commit(OWNER, d["id"])
        self.assertFalse(out["executed"])
        plans = self.brain.planner.get(OWNER, out["plan_id"])
        self.assertEqual(plans["status"], "draft")
        self.assertEqual(self.brain.get(OWNER, d["id"])["status"], "prepared")
        with self.assertRaises(ValueError):
            self.brain.commit(OWNER, d["id"])

    def test_composite_needs_every_subtask_sourced(self):
        self.skill("Search tickets", plan(st("look", query="a")))
        d = self.brain.decide(OWNER, "search tickets then archive report")
        keys = {a["key"]: a for a in d["current"]["alternatives"]}
        comp = [a for k, a in keys.items() if k.startswith("composite")]
        self.assertTrue(comp and not comp[0]["feasible"])

    def test_decision_is_owner_scoped(self):
        self.skill("Search tickets", plan(st("look", query="a")))
        d = self.brain.decide(OWNER, "search tickets")
        self.assertIsNone(self.brain.get("other-owner", d["id"]))


class AdaptTests(Base):
    def make_two(self):
        self.skill("Search tickets", plan(st("look", query="a")))
        self.skill("Search tickets backup",
                   plan(st("look", query="b"), st("look", query="c")))

    def finish(self, plan_id, status):
        """يوافق على المسودة بالمسار الرسمي ثم يحدّد نتيجة مهامها."""
        self.brain.planner.approve(OWNER, plan_id, confirm=True)
        conn = self.store._conn()
        try:
            with conn:
                conn.execute("UPDATE composite_subtasks SET status=? "
                             "WHERE plan_id=?", (status, plan_id))
        finally:
            conn.close()

    def fail_current(self, d):
        out = self.brain.commit(OWNER, d["id"])
        self.finish(out["plan_id"], "failed")
        return out

    def test_failure_excludes_path_and_picks_alternative(self):
        self.make_two()
        d = self.brain.decide(OWNER, "search tickets")
        first = d["current"]["path_key"]
        self.fail_current(d)
        self.brain.observe(OWNER, d["id"])
        d2 = self.brain.adapt(OWNER, d["id"], reason="token=abc12345secret")
        self.assertEqual(len(d2["attempts"]), 2)
        self.assertEqual(d2["attempts"][0]["status"], "failed")
        self.assertNotEqual(d2["current"]["path_key"], first)
        self.assertIn(first, d2["current"]["changes"]["excluded_paths"])
        self.assertNotIn("abc12345secret", json.dumps(d2))

    def test_completed_subtasks_are_not_repeated(self):
        self.skill("Search tickets", plan(st("look", query="a")))
        self.skill("Archive report", plan(st("look", query="r")))
        self.skill("Archive report copy", plan(st("look", query="z"),
                                               st("look", query="y")))
        d = self.brain.decide(OWNER, "search tickets then archive report")
        # نفرض المسار المركّب بتثبيت المحاولة الأولى عليه (قرار المستخدم)
        comp = next(x for x in d["current"]["alternatives"]
                    if x["kind"] == "composite" and x["feasible"])
        conn = self.store._conn()
        try:
            with conn:
                conn.execute("UPDATE brain_attempts SET path_key=?, "
                             "kind='composite' WHERE decision_id=?",
                             (comp["key"], d["id"]))
        finally:
            conn.close()
        out = self.brain.commit(OWNER, d["id"])
        plan_id = out["plan_id"]
        self.brain.planner.approve(OWNER, plan_id, confirm=True)
        conn = self.store._conn()
        try:
            with conn:
                conn.execute("UPDATE composite_subtasks SET status='done' "
                             "WHERE plan_id=? AND idx=0", (plan_id,))
                conn.execute("UPDATE composite_subtasks SET status='failed' "
                             "WHERE plan_id=? AND idx=1", (plan_id,))
        finally:
            conn.close()
        d2 = self.brain.adapt(OWNER, d["id"], reason="فشل الأرشفة")
        self.assertEqual(d2["current"]["changes"]["completed_subtasks_kept"],
                         1)
        out2 = self.brain.commit(OWNER, d["id"])
        new = self.brain.planner.get(OWNER, out2["plan_id"])
        self.assertEqual(len(new["subtasks"]), 1)
        self.assertNotIn("search", new["subtasks"][0]["goal"])

    def test_adapt_requires_failure_or_explicit_abandon(self):
        self.make_two()
        d = self.brain.decide(OWNER, "search tickets")
        with self.assertRaises(ValueError):
            self.brain.adapt(OWNER, d["id"])
        d2 = self.brain.adapt(OWNER, d["id"], reason="غيّرت رأيي", abandon=True)
        self.assertEqual(d2["attempts"][0]["status"], "abandoned")

    def test_adapt_sees_changed_tools(self):
        self.make_two()
        d = self.brain.decide(OWNER, "search tickets")
        self.reg._tools.pop("boom")
        d2 = self.brain.adapt(OWNER, d["id"], abandon=True, reason="r")
        self.assertEqual(d2["current"]["changes"]["tools_removed"], ["boom"])

    def test_attempt_limit(self):
        self.make_two()
        d = self.brain.decide(OWNER, "search tickets")
        with self.assertRaises(ValueError):
            for _ in range(MAX_ATTEMPTS + 1):
                self.brain.adapt(OWNER, d["id"], abandon=True, reason="r")
        self.assertEqual(self.brain.get(OWNER, d["id"])["status"],
                         "exhausted")

    def test_success_is_recorded_and_feeds_next_decision(self):
        self.skill("Search tickets", plan(st("look", query="a")))
        d = self.brain.decide(OWNER, "search tickets")
        out = self.brain.commit(OWNER, d["id"])
        self.finish(out["plan_id"], "done")
        r = self.brain.observe(OWNER, d["id"])
        self.assertEqual(r["decision"]["status"], "done")
        self.brain.observe(OWNER, d["id"])  # لا تسجيل مزدوج
        d2 = self.brain.decide(OWNER, "search tickets")
        alt = next(a for a in d2["current"]["alternatives"]
                   if a["key"] == d2["current"]["path_key"])
        self.assertEqual(alt["success"]["evidence_runs"], 1)
        self.assertEqual(alt["success"]["basis"], "recorded")
        self.assertEqual(self.brain.lessons(OWNER)["paths"][0]["succeeded"], 1)

    def test_knowledge_ask_outcome_requires_commit(self):
        d = self.brain.decide(OWNER, "organise the quarterly archive")
        with self.assertRaises(ValueError):
            self.brain.record_outcome(OWNER, d["id"], True)
        self.brain.commit(OWNER, d["id"])
        done = self.brain.record_outcome(OWNER, d["id"], False, "لم يفِ")
        self.assertEqual(done["status"], "failed")


if __name__ == "__main__":
    unittest.main()
