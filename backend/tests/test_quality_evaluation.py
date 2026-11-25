"""اختبارات تقييم الجودة وكشف التراجع وتغذية التحسين (B102)."""
import json
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.composite_planner import CompositePlanner  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.quality_evaluation import QualityEvaluator  # noqa: E402
from app.agent.skill_quality import SkillQuality  # noqa: E402
from app.agent.skill_runner import RunStore, SkillRunner  # noqa: E402
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"
DAY = 86400


def plan(*steps):
    return json.dumps({"idrici_skill": 1, "steps": list(steps)})


def st(tool, **args):
    return {"tool": tool, "args": args}


class FakeLearning:
    """بديل محرك التعلّم: يسجّل الاستدعاء ويعيد ما نحدده."""

    def __init__(self, result=None):
        self.result, self.calls = result or [], []

    def propose(self, owner_id, skill_id=None, now=None):
        self.calls.append(skill_id)
        return self.result


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.reg = ToolRegistry()

        async def look(query: str):
            return {"found": query}

        async def deploy(service_id: str):
            return {"ok": True}

        self.reg.register(Tool("look", "d", {"query": "t"}, READ, look))
        self.reg.register(Tool("deploy", "d", {"service_id": "i"}, EXECUTE,
                               deploy))
        self.runner = SkillRunner(self.reg, self.store, RunStore())
        self.cp = CompositePlanner(self.store, self.runner)
        self.q = QualityEvaluator(self.store, learning=FakeLearning())
        self.quality = SkillQuality(self.store)

    def tearDown(self):
        self.tmp.cleanup()

    def sql(self, query, *args):
        conn = self.store._conn()
        try:
            with conn:
                cur = conn.execute(query, args)
                return cur.lastrowid
        finally:
            conn.close()

    def table(self, name):
        conn = self.store._conn()
        try:
            return [tuple(r) for r in conn.execute(
                f"SELECT * FROM {name}").fetchall()]
        finally:
            conn.close()

    def skill(self, name="Search tickets", content=None):
        return self.store.add_skill(OWNER, name, name, content or plan(
            st("look", query="a")))

    def runs(self, skill, statuses, ok=None, total=2):
        ver = self.store.get_skill(OWNER, skill["id"])["version"]
        for i, s in enumerate(statuses):
            self.quality.record_run(
                OWNER, skill["id"], ver, f"r{skill['id']}-{i}", s,
                total if s == "done" else (ok or 0), total,
                [] if s == "done" else [{"step": 1, "tool": "look",
                                         "kind": "x", "reason": "e"}])

    def finished_plan(self, goal="search tickets", sub_status="done",
                      result=None, approved=True, ok_steps=None,
                      approvals=None):
        sk = self.skill(f"S {goal} {time.time()}")
        p = self.cp.plan(OWNER, goal)
        pid = p["id"]
        self.sql("UPDATE composite_plans SET status='done', approved_at=? "
                 "WHERE id=?", time.time() if approved else None, pid)
        self.sql("UPDATE composite_subtasks SET status=?, result=?, "
                 "ok_steps=?, approvals=? WHERE plan_id=?", sub_status,
                 json.dumps(result if result is not None else {}),
                 json.dumps(ok_steps or []), json.dumps(approvals or []),
                 pid)
        return pid

    def knowledge(self, statement, conf=0.8, age_days=1, status="active",
                  sources=2, kind="tool_fact"):
        now = time.time()
        kid = self.sql(
            "INSERT INTO task_knowledge (owner_id, fingerprint, kind, "
            "topic, value, statement, importance, base_confidence, "
            "confidence, status, first_source_date, last_source_date, "
            "created, updated) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            OWNER, statement, kind, "t", "v", statement, 0.5, 0.7, conf,
            status, now - age_days * DAY, now - age_days * DAY, now, now)
        for i in range(sources):
            self.sql(
                "INSERT INTO task_knowledge_sources (owner_id, item_id, "
                "source_id, source_date, extracted_at, task_status, "
                "confidence) VALUES (?,?,?,?,?,?,?)", OWNER, kid,
                f"t{kid}-{i}", now, now, "done", conf)
        return kid


class TaskResultTests(Base):
    def test_no_data_gives_no_invented_numbers(self):
        ev = self.q.evaluate(OWNER)
        self.assertEqual({f["status"] for f in ev["findings"]},
                          {"no_data"})
        self.assertEqual(self.q.feed(OWNER, ev["id"])["created"], [])
        t = ev["summary"]["tasks"]
        self.assertEqual(t["plans_evaluated"], 0)
        self.assertIsNone(t["goal_success_rate"])
        self.assertIsNone(t["completion_rate"])

    def test_done_with_all_steps_ok_is_satisfied(self):
        self.finished_plan(result={"ok": 1, "total": 1, "failed": []})
        r = self.q.evaluate_tasks(OWNER)
        self.assertEqual(r["plans"][0]["result"], "satisfied")
        self.assertEqual(r["summary"]["goal_success_rate"], 1.0)
        self.assertFalse(r["plans"][0]["apparent_success"])

    def test_done_without_error_but_steps_failed_is_apparent_success(self):
        self.finished_plan(result={"ok": 1, "total": 3, "failed": []})
        r = self.q.evaluate_tasks(OWNER)
        p = r["plans"][0]
        self.assertEqual(p["completion"], "done")
        self.assertEqual(p["result"], "not_satisfied")
        self.assertTrue(p["apparent_success"])
        self.assertEqual(r["summary"]["apparent_success"], 1)
        self.assertEqual(r["summary"]["completion_rate"], 1.0)
        self.assertEqual(r["summary"]["goal_success_rate"], 0.0)

    def test_done_without_recorded_results_is_unverified_not_failure(self):
        self.finished_plan(result={})
        r = self.q.evaluate_tasks(OWNER)
        self.assertEqual(r["plans"][0]["result"], "unverified")
        self.assertIsNone(r["summary"]["goal_success_rate"])

    def test_executed_approval_step_without_plan_approval_is_unmet(self):
        pid = self.finished_plan(
            result={"ok": 1, "total": 1, "failed": []}, approved=False,
            ok_steps=[1], approvals=[1])
        self.sql("UPDATE brain_decisions SET id=id")  # الجدول موجود
        dec = self.sql(
            "INSERT INTO brain_decisions (owner_id, goal, analysis, "
            "created, updated) VALUES (?,?,?,?,?)", OWNER, "g",
            json.dumps({"success_criteria": [
                {"id": "sub0", "text": "x"},
                {"id": "approvals", "text": "y"}]}), 1.0, 1.0)
        self.sql("INSERT INTO brain_attempts (owner_id, decision_id, seq, "
                 "path_key, kind, plan_id, created, updated) VALUES "
                 "(?,?,?,?,?,?,?,?)", OWNER, dec, 1, "skill:1", "skill",
                 pid, 1.0, 1.0)
        p = self.q.evaluate_tasks(OWNER)["plans"][0]
        self.assertEqual(p["decision_id"], dec)
        res = {c["id"]: c["result"] for c in p["criteria"]}
        self.assertEqual(res["sub0"], "met")
        self.assertEqual(res["approvals"], "unmet")
        self.assertEqual(p["result"], "partially_satisfied")

    def test_unknown_criterion_is_no_data_not_guessed(self):
        pid = self.finished_plan(result={"ok": 1, "total": 1, "failed": []})
        dec = self.sql(
            "INSERT INTO brain_decisions (owner_id, goal, analysis, "
            "created, updated) VALUES (?,?,?,?,?)", OWNER, "g",
            json.dumps({"success_criteria": [{"id": "custom",
                                              "text": "شرط"}]}), 1.0, 1.0)
        self.sql("INSERT INTO brain_attempts (owner_id, decision_id, seq, "
                 "path_key, kind, plan_id, created, updated) VALUES "
                 "(?,?,?,?,?,?,?,?)", OWNER, dec, 1, "skill:1", "skill",
                 pid, 1.0, 1.0)
        p = self.q.evaluate_tasks(OWNER)["plans"][0]
        self.assertEqual(p["result"], "unverified")


class SkillTests(Base):
    def test_no_runs_is_no_data(self):
        self.skill()
        s = self.q.evaluate_skills(OWNER)[0]
        self.assertEqual(s["status"], "no_data")
        self.assertIsNone(s["metrics"]["success_rate"])
        self.assertIsNone(s["metrics"]["step_accuracy"])

    def test_two_failures_are_insufficient_not_poor(self):
        sk = self.skill()
        self.runs(sk, ["failed", "failed"])
        s = self.q.evaluate_skills(OWNER)[0]
        self.assertEqual(s["status"], "insufficient")
        self.assertEqual(s["metrics"]["success_rate"], 0.0)

    def test_enough_failures_are_poor_with_evidence(self):
        sk = self.skill()
        self.runs(sk, ["failed", "done", "failed", "failed"])
        s = self.q.evaluate_skills(OWNER)[0]
        self.assertEqual(s["status"], "poor")
        self.assertEqual(len(s["evidence"][0]["ids"]), 4)
        self.assertEqual(s["evidence"][0]["source"], "skill_run_log")

    def test_healthy_skill_metrics(self):
        sk = self.skill()
        self.runs(sk, ["done"] * 5)
        m = self.q.evaluate_skills(OWNER)[0]
        self.assertEqual(m["status"], "ok")
        self.assertEqual(m["metrics"]["step_accuracy"], 1.0)
        self.assertEqual(m["metrics"]["success_streak"], 5)

    def test_stopped_runs_do_not_count(self):
        sk = self.skill()
        self.runs(sk, ["stopped", "stopped", "stopped"])
        self.assertEqual(self.q.evaluate_skills(OWNER)[0]["status"],
                         "no_data")


class KnowledgeTests(Base):
    def test_flags_and_no_modification(self):
        self.knowledge("fresh", conf=0.9)
        old = self.knowledge("old fact", conf=0.9, age_days=200)
        disp = self.knowledge("clash", status="disputed", conf=0.8)
        low = self.knowledge("shaky", conf=0.4)
        bare = self.knowledge("no sources", sources=0)
        gone = self.knowledge("gone", status="superseded")
        before = self.table("task_knowledge")
        items = {k["item_id"]: k for k in self.q.evaluate_knowledge(OWNER)}
        self.assertNotIn(gone, items)
        self.assertEqual(items[old]["status"], "weak")
        self.assertIn("stale", items[old]["flags"])
        self.assertEqual(items[disp]["status"], "poor")
        self.assertIn("low_confidence", items[low]["flags"])
        self.assertEqual(items[bare]["status"], "no_data")
        self.assertIn("no_source", items[bare]["flags"])
        self.assertEqual(self.table("task_knowledge"), before)

    def test_single_source_is_insufficient_not_weak(self):
        kid = self.knowledge("one source", conf=0.9, sources=1)
        k = {i["item_id"]: i for i in self.q.evaluate_knowledge(OWNER)}[kid]
        self.assertEqual(k["status"], "insufficient")

    def test_open_conflict_is_reported(self):
        a = self.knowledge("a")
        b = self.knowledge("b")
        self.sql("INSERT INTO task_knowledge_updates (owner_id, kind, "
                 "item_id, other_item_id, resolution, created) VALUES "
                 "(?,?,?,?,?,?)", OWNER, "conflict", a, b, "open", 1.0)
        items = {k["item_id"]: k for k in self.q.evaluate_knowledge(OWNER)}
        self.assertIn("conflicting", items[a]["flags"])
        self.assertIn("conflicting", items[b]["flags"])


class RegressionTests(Base):
    def test_insufficient_history_is_not_regression(self):
        sk = self.skill()
        self.runs(sk, ["done", "done", "failed", "failed"])
        r = self.q.detect_regressions(OWNER)["skills"][0]
        self.assertEqual(r["status"], "insufficient_data")

    def test_drop_in_success_is_regression(self):
        sk = self.skill()
        self.runs(sk, ["done"] * 8 + ["done", "failed", "failed", "failed",
                                      "failed"])
        r = self.q.detect_regressions(OWNER)["skills"][0]
        self.assertEqual(r["status"], "regressed")
        self.assertEqual(r["baseline_rate"], 1.0)
        self.assertEqual(r["recent_rate"], 0.2)

    def test_steady_skill_is_stable(self):
        sk = self.skill()
        self.runs(sk, ["done"] * 13)
        self.assertEqual(self.q.detect_regressions(OWNER)["skills"][0][
            "status"], "stable")

    def test_planning_regression_uses_goal_results(self):
        for _ in range(6):
            self.finished_plan(result={"ok": 1, "total": 1, "failed": []})
        for _ in range(5):
            self.finished_plan(result={"ok": 0, "total": 2, "failed": []})
        r = self.q.detect_regressions(OWNER)["planning"]
        self.assertEqual(r["status"], "regressed")
        self.assertEqual(r["recent_rate"], 0.0)

    def test_unverified_plans_do_not_count_for_planning(self):
        for _ in range(12):
            self.finished_plan(result={})
        r = self.q.detect_regressions(OWNER)["planning"]
        self.assertEqual(r["status"], "no_data")


class EvaluateAndFeedTests(Base):
    def test_findings_keep_evidence_and_history(self):
        sk = self.skill()
        self.runs(sk, ["failed", "done", "failed", "failed"])
        first = self.q.evaluate(OWNER)
        self.q.evaluate(OWNER)
        self.assertEqual(len(self.q.list(OWNER)), 2)
        f = [x for x in first["findings"] if x["area"] == "skill"][0]
        self.assertEqual(f["evidence"][0]["source"], "skill_run_log")
        self.assertTrue(f["evidence"][0]["ids"])
        again = self.q.get(OWNER, first["id"])
        self.assertEqual(again["findings"], first["findings"])
        self.assertFalse(again["modified_anything"])
        self.assertIsNone(self.q.get("other", first["id"]))

    def test_feed_hands_skill_to_learning_engine(self):
        sk = self.skill()
        self.runs(sk, ["failed", "done", "failed", "failed"])
        fake = FakeLearning([{"id": 77}])
        q = QualityEvaluator(self.store, learning=fake)
        ev = q.evaluate(OWNER)
        before = self.store.get_skill(OWNER, sk["id"])
        out = q.feed(OWNER, ev["id"])
        self.assertEqual(fake.calls, [sk["id"]])
        self.assertEqual(out["learning_handoffs"],
                         [{"skill_id": sk["id"], "proposal_ids": [77]}])
        self.assertEqual(out["created"], [])  # لا اقتراح مكرر
        self.assertEqual(self.store.get_skill(OWNER, sk["id"]), before)
        self.assertFalse(out["activated"])

    def test_feed_review_when_learning_has_no_opportunity(self):
        sk = self.skill()
        self.runs(sk, ["failed", "done", "failed", "failed"])
        ev = self.q.evaluate(OWNER)
        before = self.store.get_skill(OWNER, sk["id"])
        out = self.q.feed(OWNER, ev["id"])
        sug = out["suggestions"][0]
        self.assertEqual(sug["kind"], "review_skill")
        self.assertFalse(sug["active"])
        self.assertTrue(sug["evidence"]["sources"])
        self.assertIn("ضعيفة", sug["rationale"])
        self.assertEqual(self.store.get_skill(OWNER, sk["id"]), before)

    def test_feed_knowledge_never_changes_knowledge(self):
        kid = self.knowledge("old fact", age_days=300)
        before = self.table("task_knowledge")
        ev = self.q.evaluate(OWNER)
        out = self.q.feed(OWNER, ev["id"])
        self.assertEqual(out["suggestions"][0]["kind"], "review_knowledge")
        self.assertEqual(out["suggestions"][0]["target_id"], kid)
        self.assertEqual(self.table("task_knowledge"), before)

    def test_feed_does_not_flag_missing_data_as_failure(self):
        self.skill()                       # بلا تشغيل
        sk2 = self.skill("Other")
        self.runs(sk2, ["failed", "failed"])  # أقل من الحد
        self.knowledge("bare", sources=0)
        ev = self.q.evaluate(OWNER)
        out = self.q.feed(OWNER, ev["id"])
        self.assertEqual(out["created"], [])
        self.assertEqual(out["suggestions"], [])

    def test_dedupe_update_and_rejected_not_recreated(self):
        self.knowledge("old fact", age_days=300)
        e1 = self.q.evaluate(OWNER)
        s1 = self.q.feed(OWNER, e1["id"])["created"]
        e2 = self.q.evaluate(OWNER)
        s2 = self.q.feed(OWNER, e2["id"])
        self.assertEqual(s2["created"], [])
        self.assertEqual(s2["updated"], s1)
        self.assertEqual(self.table("quality_suggestions").__len__(), 1)
        self.q.review(OWNER, s1[0], "rejected", "password=hunter2xyz")
        s3 = self.q.feed(OWNER, e2["id"])
        self.assertEqual(s3["created"], [])
        self.assertEqual(s3["suppressed"][0]["status"], "rejected")
        row = self.q.suggestions(OWNER, "rejected")[0]
        self.assertNotIn("hunter2xyz", json.dumps(row))

    def test_review_rules(self):
        self.knowledge("old fact", age_days=300)
        ev = self.q.evaluate(OWNER)
        sid = self.q.feed(OWNER, ev["id"])["created"][0]
        with self.assertRaises(ValueError):
            self.q.review(OWNER, sid, "activate")
        with self.assertRaises(KeyError):
            self.q.review("other", sid, "accepted")
        done = self.q.review(OWNER, sid, "accepted", "اطلعت")
        self.assertEqual(done["status"], "accepted")
        self.assertFalse(done["active"])
        with self.assertRaises(ValueError):
            self.q.review(OWNER, sid, "rejected")

    def test_active_flag_is_constrained_in_schema(self):
        with self.assertRaises(Exception):
            self.sql("INSERT INTO quality_suggestions (owner_id, "
                     "fingerprint, kind, target_kind, title, rationale, "
                     "evaluation_id, active, created, updated) VALUES "
                     "(?,?,?,?,?,?,?,?,?,?)", OWNER, "x", "k", "t", "t",
                     "r", 1, 1, 1.0, 1.0)

    def test_planning_regression_suggestion(self):
        for _ in range(6):
            self.finished_plan(result={"ok": 1, "total": 1, "failed": []})
        for _ in range(5):
            self.finished_plan(result={"ok": 0, "total": 2, "failed": []})
        ev = self.q.evaluate(OWNER)
        out = self.q.feed(OWNER, ev["id"])
        kinds = {s["kind"] for s in out["suggestions"]}
        self.assertIn("review_planning", kinds)
        self.assertIn("review_task_result", kinds)


if __name__ == "__main__":
    unittest.main()
