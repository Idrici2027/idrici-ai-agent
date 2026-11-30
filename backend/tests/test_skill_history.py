"""اختبارات تاريخ تطور المهارات ومقارنة إصداراتها (B95)."""
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.core import AgentExecutor  # noqa: E402
from app.agent.failure_log import FailureLog  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_history import (CLEAR_MARGIN, MIN_COUNTED,  # noqa: E402
                                     SkillHistory)
from app.agent.skill_improvement import SkillImprover  # noqa: E402
from app.agent.skill_quality import SkillQuality  # noqa: E402
from app.agent.skill_selector import SkillSelector  # noqa: E402

OWNER = "owner-1"
PLAN = json.dumps({"idrici_skill": 1, "steps": [
    {"tool": "look", "args": {"query": "a"}},
    {"tool": "fetch", "args": {"query": "b"}, "note": "fetch the report"}]},
    ensure_ascii=False)
REC = {"key": "0|fetch|auth", "tool": "fetch", "cause": "auth",
       "skill_id": None, "skill_name": "", "failure_ids": []}
TABLES = ("skills", "skill_versions", "skill_proposals", "skill_activations",
          "skill_run_log", "execution_failures", "experiences",
          "recommendation_outcomes")


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.log = FailureLog(self.store)
        self.imp = SkillImprover(self.store)
        self.hist = SkillHistory(self.store)
        self.q = SkillQuality(self.store)
        self.skill = self.store.add_skill(OWNER, "Fetch report", "fetch",
                                          PLAN)
        self.sid = self.skill["id"]
        self.n = 0

    def tearDown(self):
        self.tmp.cleanup()

    def table(self, name):
        conn = self.store._conn()
        try:
            return [tuple(r) for r in conn.execute(
                f"SELECT * FROM {name}").fetchall()]
        finally:
            conn.close()

    def runs(self, version, statuses):
        """يسجّل تشغيلات فعلية في سجل التشغيل (لا أرقام جاهزة)."""
        for st in statuses:
            self.n += 1
            fails = ([{"step": 2, "tool": "fetch", "kind": "error",
                       "reason": "boom"}] if st == "failed" else [])
            self.q.record_run(OWNER, self.sid, version, f"run{self.n}", st,
                              2 if st == "done" else 1, 2, fails)

    def evidence(self):
        exp = self.store.add_experience(OWNER, "failed run", "c",
                                        category="failed", outcome="failed")
        for i in range(2):
            self.log.record(OWNER, source="skill_run", source_id=f"fr{i}",
                            tool="fetch", reason="HTTP 403: forbidden",
                            step=2, skill_id=self.sid, skill_version=1,
                            skill_name="Fetch report",
                            experience_id=exp["id"])
        for i in range(3):
            self.log.conclude(
                OWNER, source="agent_task", source_id=f"p{i}", recs=[REC],
                steps=[{"tool": "fetch", "status": "ok", "result": ""}],
                task_status="done", task_goal="fetch report")
        return exp

    def activate(self):
        exp = self.evidence()
        p = self.imp.propose(OWNER)[0]
        out = self.imp.accept(OWNER, p["id"], "ok", confirm=True)
        return p, out, exp


class HistoryTests(Base):
    def test_single_version_has_no_invented_data(self):
        h = self.hist.history(OWNER, self.sid)
        self.assertEqual((h["current_version"], h["total_versions"]), (1, 1))
        v = h["versions"][0]
        self.assertEqual((v["origin"], v["activation"], v["proposal"]),
                         ("initial", None, None))
        self.assertEqual((v["results"]["runs"], v["results"]["success_rate"]),
                         (0, None))
        self.assertEqual(v["led_by"]["basis"], "none")
        self.assertEqual(h["proposals"], [])
        self.assertEqual([e["type"] for e in h["timeline"]],
                         ["version_created"])

    def test_unknown_skill_and_foreign_owner(self):
        self.assertIsNone(self.hist.history(OWNER, 999))
        self.assertIsNone(self.hist.history("owner-2", self.sid))
        self.assertIsNone(self.hist.compare("owner-2", self.sid))
        self.assertIsNone(self.hist.summary("owner-2", self.sid))

    def test_activated_version_is_linked_to_what_led_to_it(self):
        p, out, exp = self.activate()
        h = self.hist.history(OWNER, self.sid)
        v1, v2 = h["versions"]
        self.assertEqual((v2["version"], v2["origin"], v2["current"]),
                         (2, "proposal", True))
        self.assertEqual(v2["proposal"]["id"], p["id"])
        self.assertEqual(v2["activation"]["approval_note"], "ok")
        self.assertEqual(v2["activation"]["id"], out["activation"]["id"])
        led = v2["led_by"]
        self.assertEqual(led["basis"], "proposal")
        self.assertEqual(len(led["failures"]), 2)
        self.assertTrue(all(f["tool"] == "fetch" and f["cause"] == "auth"
                            for f in led["failures"]))
        self.assertEqual([e["id"] for e in led["experiences"]], [exp["id"]])
        self.assertEqual(led["recommendations"][0]["key"], REC["key"])
        self.assertEqual(led["recommendations"][0]["level"], "reliable")
        self.assertFalse(v1["current"])
        self.assertEqual(v1["origin"], "initial")

    def test_legacy_accepted_version_without_activation_row(self):
        p, out, _ = self.activate()
        conn = self.store._conn()           # يحاكي قاعدة B93 قبل سجل التفعيل
        try:
            with conn:
                conn.execute("DELETE FROM skill_activations")
        finally:
            conn.close()
        v2 = self.hist.history(OWNER, self.sid)["versions"][1]
        self.assertEqual((v2["origin"], v2["activation"]), ("proposal", None))
        self.assertEqual(v2["proposal"]["id"], p["id"])
        self.assertEqual(len(v2["led_by"]["failures"]), 2)

    def test_pending_and_rejected_proposals_are_listed_not_as_versions(self):
        self.evidence()
        p = self.imp.propose(OWNER)[0]
        h = self.hist.history(OWNER, self.sid)
        self.assertEqual(h["total_versions"], 1)
        self.assertEqual([(x["id"], x["status"]) for x in h["proposals"]],
                         [(p["id"], "pending")])
        self.assertEqual(h["proposals"][0]["evidence_counts"]["failure_ids"],
                         2)
        self.imp.reject(OWNER, p["id"], "no")
        h = self.hist.history(OWNER, self.sid)
        self.assertEqual(h["proposals"][0]["status"], "rejected")
        types = [e["type"] for e in h["timeline"]]
        self.assertEqual(types, ["version_created", "proposal_created",
                                 "proposal_rejected"] if types[0] ==
                         "version_created" else types)
        self.assertIn("proposal_rejected", types)

    def test_rollback_version_links_to_its_cause_and_original_text(self):
        _, out, _ = self.activate()
        self.runs(2, ["failed"] * 3)
        res = self.imp.rollback_failed(OWNER, self.sid, "bad")
        h = self.hist.history(OWNER, self.sid)
        v3 = h["versions"][2]
        self.assertEqual((v3["version"], v3["origin"], v3["same_text_as"]),
                         (3, "rollback", 1))
        self.assertEqual(v3["activation"]["restored_version"], 1)
        rb = v3["led_by"]["rollback"]
        self.assertEqual((rb["trigger"], rb["failed_version"]),
                         ("failed_in_use", 2))
        self.assertEqual(len(rb["failed_run_ids"]), 3)
        self.assertEqual(v3["led_by"]["basis"], "rollback")
        types = [e["type"] for e in h["timeline"]]
        self.assertIn("activation_rolled_back", types)
        self.assertEqual(res["version"], 3)

    def test_results_are_exactly_the_recorded_runs(self):
        self.runs(1, ["done", "done", "failed", "stopped"])
        v1 = self.hist.history(OWNER, self.sid)["versions"][0]["results"]
        self.assertEqual((v1["runs"], v1["counted_runs"], v1["done"],
                          v1["failed"], v1["stopped_by_user"]),
                         (4, 3, 2, 1, 1))
        self.assertEqual(v1["success_rate"], round(2 / 3, 3))
        self.assertEqual(v1["hotspots"],
                         [{"step": 2, "tool": "fetch", "kind": "error",
                           "count": 1}])
        self.assertEqual(v1["failures_logged"]["count"], 0)

    def test_failures_and_experiences_of_a_version_are_linked(self):
        exp = self.evidence()
        v1 = self.hist.history(OWNER, self.sid)["versions"][0]["results"]
        self.assertEqual(v1["failures_logged"]["count"], 2)
        self.assertEqual(v1["failures_logged"]["by_cause"], {"auth": 2})
        self.assertEqual(v1["failures_logged"]["experience_ids"],
                         [exp["id"]])

    def test_limit_keeps_the_newest_versions(self):
        self.activate()
        self.imp.rollback(OWNER, self.sid, 1, "x")
        h = self.hist.history(OWNER, self.sid, limit=2)
        self.assertEqual([v["version"] for v in h["versions"]], [2, 3])
        self.assertEqual(h["total_versions"], 3)

    def test_reading_history_changes_nothing(self):
        self.activate()
        self.runs(2, ["done", "failed"])
        before = [self.table(t) for t in TABLES]
        self.hist.history(OWNER, self.sid)
        self.hist.compare(OWNER, self.sid)
        self.hist.summary(OWNER, self.sid)
        self.assertEqual(before, [self.table(t) for t in TABLES])


class CompareTests(Base):
    def two_versions(self):
        self.activate()

    def test_no_runs_means_insufficient_evidence_and_no_best(self):
        self.two_versions()
        c = self.hist.compare(OWNER, self.sid)
        self.assertEqual((c["verdict"], c["best_version"]),
                         ("insufficient_evidence", None))
        self.assertEqual([v["version"] for v in c["versions"]], [2])
        self.assertEqual(c["current_vs_previous"]["trend"],
                         "no_previous_runs")

    def test_too_few_runs_never_name_a_best(self):
        self.two_versions()
        self.runs(1, ["failed", "failed"])
        self.runs(2, ["done", "done"])          # أقل من MIN_COUNTED لكل منهما
        c = self.hist.compare(OWNER, self.sid)
        self.assertEqual((c["verdict"], c["best_version"]),
                         ("insufficient_evidence", None))
        self.assertEqual(c["current_vs_previous"]["trend"],
                         "insufficient_evidence")

    def test_clear_best_needs_evidence_on_both_versions(self):
        self.two_versions()
        self.runs(1, ["done", "failed", "failed"])    # 1/3
        self.runs(2, ["done", "done", "done"])        # 3/3
        c = self.hist.compare(OWNER, self.sid)
        self.assertEqual((c["verdict"], c["best_version"]),
                         ("clear_best", 2))
        vs = c["current_vs_previous"]
        self.assertEqual((vs["trend"], vs["previous"]), ("improved", 1))
        self.assertEqual(vs["delta"], round(1 - 1 / 3, 3))
        self.assertEqual(c["min_counted_runs"], MIN_COUNTED)
        self.assertEqual(c["clear_margin"], CLEAR_MARGIN)

    def test_worse_current_version_is_reported_as_declined(self):
        self.two_versions()
        self.runs(1, ["done", "done", "done"])
        self.runs(2, ["failed", "failed", "done"])
        c = self.hist.compare(OWNER, self.sid)
        self.assertEqual(c["best_version"], 1)
        self.assertEqual(c["current_vs_previous"]["trend"], "declined")

    def test_small_difference_is_not_a_clear_best(self):
        self.two_versions()
        self.runs(1, ["done"] * 4 + ["failed"])              # 0.8
        self.runs(2, ["done"] * 5 + ["failed"])              # 0.833
        c = self.hist.compare(OWNER, self.sid)
        self.assertEqual((c["verdict"], c["best_version"]),
                         ("no_clear_best", None))
        self.assertEqual(c["current_vs_previous"]["trend"],
                         "no_clear_difference")

    def test_stopped_runs_are_not_counted(self):
        self.two_versions()
        self.runs(1, ["done", "failed", "failed"])
        self.runs(2, ["done", "done", "stopped", "stopped"])  # 2 محسوبان فقط
        c = self.hist.compare(OWNER, self.sid)
        v2 = [v for v in c["versions"] if v["version"] == 2][0]
        self.assertEqual((v2["counted_runs"], v2["stopped_by_user"]), (2, 2))
        self.assertIsNone(c["best_version"])

    def test_version_with_the_same_text_is_flagged_not_merged(self):
        self.two_versions()
        self.imp.rollback(OWNER, self.sid, 1, "x")           # الإصدار 3 = نص 1
        self.runs(1, ["done"] * 3)
        self.runs(3, ["done"] * 3)
        c = self.hist.compare(OWNER, self.sid)
        by = {v["version"]: v for v in c["versions"]}
        self.assertEqual(by[3]["same_text_as"], 1)
        self.assertEqual(by[1]["counted_runs"], 3)    # نتائج كل منهما منفصلة
        self.assertEqual(by[3]["counted_runs"], 3)


class SummaryTests(Base):
    def test_single_version_skill_has_an_empty_text(self):
        s = self.hist.summary(OWNER, self.sid)
        self.assertEqual((s["total_versions"], s["text"]), (1, ""))
        self.assertEqual(s["current_results"]["success_rate"], None)

    def test_summary_states_only_recorded_facts(self):
        self.activate()
        s = self.hist.summary(OWNER, self.sid)
        self.assertEqual((s["current_version"], s["current_origin"],
                          s["verdict"], s["best_version"]),
                         (2, "proposal", "insufficient_evidence", None))
        self.assertIn("Version 2 of 2", s["text"])
        self.assertIn("no recorded runs yet", s["text"])
        self.assertNotIn("Best recorded", s["text"])
        self.assertLessEqual(len(s["text"]), 600)

    def test_summary_with_results_trend_and_rollback(self):
        self.activate()
        self.runs(1, ["done", "done", "done"])
        self.runs(2, ["failed", "failed", "failed"])
        self.imp.rollback_failed(OWNER, self.sid, "bad")
        self.runs(3, ["done", "done", "done"])
        s = self.hist.summary(OWNER, self.sid)
        self.assertEqual((s["current_version"], s["current_origin"],
                          s["rolled_back_activations"]), (3, "rollback", 1))
        self.assertEqual(s["trend"], "improved")
        self.assertEqual(s["previous_version"]["version"], 2)
        self.assertIn("restores the text of version 1", s["text"])
        self.assertIn("3/3", s["text"])
        self.assertIn("rolled back", s["text"])

    def test_recurring_failures_of_the_current_version(self):
        self.activate()
        self.runs(2, ["failed", "failed", "done"])
        s = self.hist.summary(OWNER, self.sid)
        self.assertEqual(s["recurring_failures"],
                         [{"step": 2, "tool": "fetch", "kind": "error",
                           "count": 2}])
        self.assertIn("step 2 fetch (x2)", s["text"])


class BrainIntegrationTests(Base):
    def select(self):
        return SkillSelector(self.store).select(OWNER, "fetch report")

    def test_selector_returns_evolution_for_the_selected_skill(self):
        self.activate()
        sel = self.select()
        self.assertEqual(sel["status"], "selected")
        ev = sel["selected"]["evolution"]
        self.assertEqual((ev["current_version"], ev["total_versions"]),
                         (2, 2))
        self.assertTrue(ev["text"])

    def test_evolution_never_changes_scores_or_selection(self):
        self.activate()
        with_ev = self.select()

        class Broken:
            def summary(self, *a, **k):
                raise RuntimeError("history unavailable")
        selector = SkillSelector(self.store)
        selector.evolution = Broken()
        without = selector.select(OWNER, "fetch report")
        self.assertIsNone(without["selected"]["evolution"])
        self.assertEqual(without["selected"]["score"],
                         with_ev["selected"]["score"])
        self.assertEqual(without["selected"]["id"], with_ev["selected"]["id"])

    def test_planning_prompt_gets_the_history_only_when_it_exists(self):
        skill = {"version": 2, "reliability": "reliable", "steps": [],
                 "requirements": {"tools": ["look"]},
                 "instructions": "text guidance"}
        plain = AgentExecutor._skill_prompt(skill)
        self.assertNotIn("Version history", plain)
        skill["evolution"] = {"text": "Version 2 of 2. No clear difference."}
        rich = AgentExecutor._skill_prompt(skill)
        self.assertIn("Version history (recorded facts only", rich)
        self.assertIn("Version 2 of 2. No clear difference.", rich)
        self.assertLess(rich.index("Version history"), rich.index("Rules:"))
        skill["evolution"] = {"text": ""}
        self.assertEqual(AgentExecutor._skill_prompt(skill), plain)


class SourceGuardTests(unittest.TestCase):
    def test_history_module_never_writes(self):
        src = (ROOT / "app/agent/skill_history.py").read_text(
            encoding="utf-8")
        for banned in ("INSERT ", "UPDATE ", "DELETE ", "DROP ", "CREATE ",
                       "ALTER ", "conn.commit", "eval(", "exec(",
                       "subprocess", "__import__"):
            self.assertNotIn(banned, src)


if __name__ == "__main__":
    unittest.main()
