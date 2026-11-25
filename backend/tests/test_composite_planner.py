"""اختبارات التخطيط المركّب وإدارة تنفيذه والتعلّم من نتيجته (B98)."""
import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.composite_planner import (CompositePlanner,  # noqa: E402
                                         MAX_SUBTASKS, split_goal)
from app.agent.integrations import IntegrationError  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.procedure_library import ProcedureLibrary  # noqa: E402
from app.agent.skill_runner import RunStore, SkillRunner  # noqa: E402
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"


def plan(*steps):
    return json.dumps({"idrici_skill": 1, "steps": list(steps)})


def st(tool, **args):
    return {"tool": tool, "args": args}


def run(coro):
    return asyncio.run(coro)


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.calls = []
        self.flaky_failures = 1
        self.reg = ToolRegistry()

        async def look(query: str):
            self.calls.append(("look", query))
            return {"found": query}

        async def fetch(query: str, limit: int = 5):
            self.calls.append(("fetch", query))
            return {"items": limit}

        async def boom(query: str):
            self.calls.append(("boom", query))
            raise IntegrationError("boom", status=404)

        async def flaky(query: str):
            self.calls.append(("flaky", query))
            if self.flaky_failures > 0:
                self.flaky_failures -= 1
                raise IntegrationError("not yet", status=404)
            return {"ok": True}

        async def deploy(service_id: str):
            self.calls.append(("deploy", service_id))
            return {"ok": True}

        for name, params, level, fn in (
                ("look", {"query": "t"}, READ, look),
                ("fetch", {"query": "t", "limit": "n"}, READ, fetch),
                ("boom", {"query": "t"}, READ, boom),
                ("flaky", {"query": "t"}, READ, flaky),
                ("deploy", {"service_id": "id"}, EXECUTE, deploy)):
            self.reg.register(Tool(name, "d", params, level, fn))
        self.runs = RunStore()
        self.runner = SkillRunner(self.reg, self.store, self.runs)
        self.cp = CompositePlanner(self.store, self.runner)

    def tearDown(self):
        self.tmp.cleanup()

    def skill(self, name, content, desc=""):
        return self.store.add_skill(OWNER, name, desc or name, content)

    def table(self, name):
        conn = self.store._conn()
        try:
            return [tuple(r) for r in conn.execute(
                f"SELECT * FROM {name}").fetchall()]
        finally:
            conn.close()

    def restart(self):
        """محاكاة إعادة تشغيل الخادم: الحالة في SQLite وتشغيلات الذاكرة تضيع."""
        self.runs = RunStore()
        self.runner = SkillRunner(self.reg, self.store, self.runs)
        self.cp = CompositePlanner(self.store, self.runner)

    def two_skills(self):
        self.skill("Search tickets", plan(st("look", query="a"),
                                          st("fetch", query="a", limit=2)))
        self.skill("Archive report", plan(st("fetch", query="r", limit=1)))

    def approved(self, goal, **kw):
        p = self.cp.plan(OWNER, goal, **kw)
        self.assertEqual(p["problems"], [], p["problems"])
        return self.cp.approve(OWNER, p["id"], confirm=True)


class AnalysisTests(unittest.TestCase):
    def test_split_rules_and_dependencies(self):
        a = split_goal("search tickets then archive report")
        self.assertEqual([x["depends_on"] for x in a], [[], [0]])
        b = split_goal("ابحث عن التذاكر ثم أرشف التقرير")
        self.assertEqual(len(b), 2)
        self.assertEqual(b[1]["depends_on"], [0])
        c = split_goal("search tickets; archive report")
        self.assertEqual([x["depends_on"] for x in c], [[], []])
        d = split_goal("1. search tickets 2. archive report 3. send mail now")
        self.assertEqual([x["depends_on"] for x in d], [[], [0], [1]])
        self.assertEqual(len(split_goal("search tickets\narchive report")), 2)

    def test_limits_and_cycles_and_bad_input(self):
        with tempfile.TemporaryDirectory() as t:
            cp = CompositePlanner(MemoryStore(Path(t) / "x.db"),
                                  SkillRunner(ToolRegistry(),
                                              MemoryStore(Path(t) / "y.db")))
            many = "; ".join(f"task number{i}" for i in range(MAX_SUBTASKS + 1))
            with self.assertRaises(ValueError):
                cp.analyze(OWNER, many)
            with self.assertRaises(ValueError):
                cp.analyze(OWNER, "   ")
            cyc = [{"goal": "alpha task", "depends_on": [1]},
                   {"goal": "beta task", "depends_on": [0]}]
            with self.assertRaises(ValueError):
                cp.analyze(OWNER, "alpha then beta", cyc)
            for bad in ([{"goal": "x y", "depends_on": [5]}],
                        [{"goal": ""}],
                        [{"goal": "ab cd", "skill_id": 1, "procedure_id": 2}]):
                with self.assertRaises(ValueError):
                    cp.analyze(OWNER, "alpha beta", bad)
            ok = cp.analyze(OWNER, "alpha beta", [
                {"goal": "alpha task"}, {"goal": "beta task",
                                         "depends_on": [0]}])
            self.assertTrue(ok["explicit"])
            self.assertFalse(ok["executed"])


class PlanningTests(Base):
    def test_plan_selects_skills_and_runs_nothing(self):
        self.two_skills()
        p = self.cp.plan(OWNER, "search tickets then archive report")
        self.assertEqual(p["status"], "draft")
        self.assertEqual(p["problems"], [])
        self.assertEqual([s["source_kind"] for s in p["subtasks"]],
                         ["skill", "skill"])
        self.assertEqual(p["subtasks"][1]["depends_on"], [0])
        self.assertEqual(p["subtasks"][0]["outputs"],
                         [{"step": 2, "tool": "fetch"}])
        self.assertTrue(all(c["ok"] for c in p["checks"]))
        self.assertEqual((self.calls, self.table("skill_run_log")), ([], []))
        with self.assertRaises(ValueError):
            run(self.cp.advance(OWNER, p["id"]))        # لا تنفيذ قبل الاعتماد

    def test_unmatched_subtask_blocks_approval(self):
        self.two_skills()
        p = self.cp.plan(OWNER, "search tickets then bake chocolate cake")
        self.assertEqual(p["subtasks"][1]["source_kind"], "none")
        self.assertTrue(any("subtasks_matched" in x for x in p["problems"]))
        with self.assertRaises(ValueError):
            self.cp.approve(OWNER, p["id"], confirm=True)

    def test_approval_must_be_explicit_and_single(self):
        self.two_skills()
        p = self.cp.plan(OWNER, "search tickets then archive report")
        for flag in (False, None, "true", 1):
            with self.assertRaises(ValueError):
                self.cp.approve(OWNER, p["id"], confirm=flag)
        self.assertEqual(self.cp.get(OWNER, p["id"])["status"], "draft")
        done = self.cp.approve(OWNER, p["id"], "ok", confirm=True)
        self.assertEqual(done["status"], "approved")
        self.assertEqual(done["subtasks"][0]["status"], "ready")
        self.assertEqual(done["subtasks"][1]["status"], "pending")
        with self.assertRaises(ValueError):
            self.cp.approve(OWNER, p["id"], confirm=True)
        with self.assertRaises(KeyError):
            self.cp.approve(OWNER, 999, confirm=True)

    def test_skill_changed_after_planning_is_refused(self):
        self.two_skills()
        p = self.cp.plan(OWNER, "search tickets then archive report")
        self.store.add_skill(OWNER, "Archive report", "Archive report",
                             plan(st("look", query="changed"),
                                  st("look", query="again")))
        with self.assertRaises(ValueError) as cm:
            self.cp.approve(OWNER, p["id"], confirm=True)
        self.assertIn("changed", str(cm.exception))

    def test_dependent_input_difference_is_a_warning(self):
        sk = self.skill("Search tickets", plan(st("look", query="a"),
                                               st("fetch", query="a")))
        self.run_skill_for_pattern(sk)
        pid = ProcedureLibrary(self.store, self.reg).list(OWNER)[0]["id"]
        p = self.cp.plan(OWNER, "alpha beta", [
            {"goal": "first part", "procedure_id": pid,
             "bindings": {"query": "one"}},
            {"goal": "second part", "procedure_id": pid, "depends_on": [0],
             "bindings": {"query": "two"}}])
        self.assertEqual(p["problems"], [])
        self.assertTrue(any("different values" in w for w in p["warnings"]))

    def run_skill_for_pattern(self, sk):
        run(self.runner.start(OWNER, sk))
        ProcedureLibrary(self.store, self.reg).extract(OWNER)


class ExecutionTests(Base):
    def test_full_run_in_order_without_repeating_finished_tasks(self):
        self.two_skills()
        p = self.approved("search tickets then archive report")
        out = run(self.cp.advance(OWNER, p["id"]))
        self.assertEqual(out["status"], "done")
        self.assertEqual([s["status"] for s in out["subtasks"]],
                         ["done", "done"])
        self.assertEqual([c[0] for c in self.calls],
                         ["look", "fetch", "fetch"])
        again = run(self.cp.advance(OWNER, p["id"]))   # لا شيء يُعاد
        self.assertEqual(len(self.calls), 3)
        self.assertEqual(len(self.table("skill_run_log")), 2)
        self.assertEqual(again["outcome"]["status"], "done")
        self.assertEqual(out["progress"], {"done": 2, "total": 2})

    def test_started_subtask_cannot_be_claimed_twice(self):
        self.two_skills()
        p = self.approved("search tickets then archive report")
        run(self.cp.advance(OWNER, p["id"]))
        stale = self.cp.get(OWNER, p["id"], sync=False)
        sub = dict(stale["subtasks"][0])
        with self.assertRaises(ValueError):
            run(self.cp._launch(OWNER, stale, sub, ("ready",)))
        self.assertEqual(len(self.table("skill_run_log")), 2)

    def test_execute_step_waits_for_user_and_approval_is_honoured(self):
        self.skill("Search tickets", plan(st("look", query="a"),
                                          st("fetch", query="a")))
        self.skill("Deploy service", plan(st("deploy", service_id="s1")))
        p = self.approved("search tickets then deploy service")
        out = run(self.cp.advance(OWNER, p["id"]))
        self.assertEqual(out["status"], "awaiting_confirmation")
        self.assertEqual(out["subtasks"][1]["approvals"], [1])
        self.assertNotIn(("deploy", "s1"), self.calls)      # لم يُنفَّذ
        self.assertIn("confirm", out["next_action"])
        # advance لا يتجاوز الموافقة
        self.assertNotIn(("deploy", "s1"), self.calls)
        again = run(self.cp.advance(OWNER, p["id"]))
        self.assertEqual(again["status"], "awaiting_confirmation")
        rid = out["subtasks"][1]["run_id"]
        run(self.runner.confirm(OWNER, rid, True))          # موافقة المستخدم
        final = self.cp.get(OWNER, p["id"])
        self.assertEqual(final["status"], "done")
        self.assertIn(("deploy", "s1"), self.calls)

    def test_rejected_approval_blocks_dependents_only(self):
        self.skill("Deploy service", plan(st("deploy", service_id="s1")))
        self.skill("Archive report", plan(st("fetch", query="r")))
        self.skill("Search tickets", plan(st("look", query="a"),
                                          st("fetch", query="a")))
        p = self.approved("deploy service then archive report; "
                          "search tickets")
        out = run(self.cp.advance(OWNER, p["id"]))
        rid = out["subtasks"][0]["run_id"]
        run(self.runner.confirm(OWNER, rid, False))          # يرفض المستخدم
        out = run(self.cp.advance(OWNER, p["id"]))
        by = [s["status"] for s in out["subtasks"]]
        self.assertEqual(by, ["stopped", "blocked", "done"])
        self.assertEqual(out["status"], "partial")
        self.assertNotIn(("deploy", "s1"), self.calls)

    def test_failure_blocks_dependents_then_retry_does_not_repeat_ok_steps(self):
        self.skill("Flaky sync", plan(st("look", query="a"),
                                      st("flaky", query="a")))
        self.skill("Archive report", plan(st("fetch", query="r")))
        p = self.approved("flaky sync then archive report")
        out = run(self.cp.advance(OWNER, p["id"]))
        self.assertEqual([s["status"] for s in out["subtasks"]],
                         ["failed", "blocked"])
        self.assertEqual(out["status"], "failed")
        self.assertEqual(out["subtasks"][0]["ok_steps"], [1])
        self.assertTrue(out["subtasks"][0]["result"]["failed"])
        out = run(self.cp.retry(OWNER, p["id"], 0))
        self.assertEqual(out["subtasks"][0]["status"], "done")
        self.assertEqual([c[0] for c in self.calls].count("look"), 1)
        out = run(self.cp.advance(OWNER, p["id"]))
        self.assertEqual(out["status"], "done")
        with self.assertRaises(ValueError):
            run(self.cp.retry(OWNER, p["id"], 0))     # لا تُعاد مهمة منتهية

    def test_restart_marks_lost_run_interrupted_and_retry_restarts(self):
        self.skill("Deploy service", plan(st("deploy", service_id="s1")))
        p = self.approved("deploy service")
        run(self.cp.advance(OWNER, p["id"]))
        self.restart()
        out = self.cp.get(OWNER, p["id"])
        self.assertEqual(out["subtasks"][0]["status"], "interrupted")
        self.assertEqual(out["status"], "running")
        out = run(self.cp.retry(OWNER, p["id"], 0))
        self.assertEqual(out["status"], "awaiting_confirmation")
        self.assertNotIn(("deploy", "s1"), self.calls)

    def test_repeat_of_a_changing_step_needs_acknowledgement(self):
        self.skill("Ship it", plan(st("deploy", service_id="s1"),
                                   st("boom", query="x")))
        p = self.approved("ship it")
        out = run(self.cp.advance(OWNER, p["id"]))
        run(self.runner.confirm(OWNER, out["subtasks"][0]["run_id"], True))
        out = self.cp.get(OWNER, p["id"])
        self.assertEqual(out["subtasks"][0]["status"], "failed")
        self.assertEqual(out["subtasks"][0]["ok_steps"], [1])
        self.restart()                                  # التشغيل ضاع
        with self.assertRaises(ValueError) as cm:
            run(self.cp.retry(OWNER, p["id"], 0))
        self.assertIn("acknowledge_repeat", str(cm.exception))
        out = run(self.cp.retry(OWNER, p["id"], 0, acknowledge_repeat=True))
        self.assertEqual(out["status"], "awaiting_confirmation")  # موافقة جديدة
        self.assertEqual(self.calls.count(("deploy", "s1")), 1)

    def test_cancel_skips_unstarted_and_stops_new_work(self):
        self.two_skills()
        p = self.approved("search tickets then archive report")
        out = self.cp.cancel(OWNER, p["id"])
        self.assertEqual(out["status"], "cancelled")
        self.assertEqual([s["status"] for s in out["subtasks"]],
                         ["skipped", "skipped"])
        with self.assertRaises(ValueError):
            run(self.cp.advance(OWNER, p["id"]))
        with self.assertRaises(ValueError):
            self.cp.cancel(OWNER, p["id"])
        self.assertEqual(self.calls, [])

    def test_owner_isolation(self):
        self.two_skills()
        p = self.cp.plan(OWNER, "search tickets then archive report")
        self.assertIsNone(self.cp.get("owner-2", p["id"]))
        with self.assertRaises(KeyError):
            self.cp.approve("owner-2", p["id"], confirm=True)
        self.assertEqual(self.cp.list("owner-2"), [])


class ProcedureAndLearningTests(Base):
    def make_procedure(self):
        sk = self.skill("Search tickets", plan(st("look", query="a"),
                                               st("fetch", query="a")))
        run(self.runner.start(OWNER, sk))
        lib = ProcedureLibrary(self.store, self.reg)
        lib.extract(OWNER)
        return lib, lib.list(OWNER)[0]["id"]

    def test_procedure_subtask_needs_inputs_then_runs_as_a_saved_skill(self):
        lib, pid = self.make_procedure()
        sub = [{"goal": "look things up", "procedure_id": pid}]
        p = self.cp.plan(OWNER, "look things up", sub)
        self.assertTrue(p["problems"])
        self.assertEqual(p["subtasks"][0]["selection"]["needs_input"][0]
                         ["missing"], ["query"])
        sub[0]["bindings"] = {"query": "gamma"}
        p = self.cp.plan(OWNER, "look things up", sub)
        self.assertEqual(p["problems"], [])
        before = len(self.store.list_skills(OWNER))
        p = self.cp.approve(OWNER, p["id"], confirm=True)
        self.assertEqual(len(self.store.list_skills(OWNER)), before + 1)
        self.assertTrue(p["subtasks"][0]["skill_id"])
        out = run(self.cp.advance(OWNER, p["id"]))
        self.assertEqual(out["status"], "done")
        self.assertIn(("look", "gamma"), self.calls)
        # النتيجة صارت دليلاً على النمط (استخراج صريح عند انتهاء الخطة)
        self.assertGreaterEqual(len(lib.sources(OWNER, pid)), 2)

    def test_secret_binding_is_refused(self):
        lib, pid = self.make_procedure()
        p = self.cp.plan(OWNER, "look things up", [{
            "goal": "look things up", "procedure_id": pid,
            "bindings": {"query": "key ghp_" + "c" * 36}}])
        self.assertTrue(p["problems"])
        self.assertEqual(p["subtasks"][0]["source_kind"], "none")

    def test_results_feed_later_planning(self):
        a = self.skill("Search tickets alpha", plan(
            st("look", query="a"), st("boom", query="a")), "search tickets")
        b = self.skill("Search tickets beta", plan(
            st("look", query="b"), st("fetch", query="b")), "search tickets")
        first = self.approved("search tickets", subtasks=[
            {"goal": "search tickets", "skill_id": a["id"]}])
        out = run(self.cp.advance(OWNER, first["id"]))
        self.assertEqual(out["status"], "failed")
        self.assertEqual(out["outcome"]["failed"][0]["source"],
                         f"skill:{a['id']}")
        les = self.cp.lessons(OWNER)
        self.assertEqual((les["sources"][0]["id"], les["sources"][0]["failed"]),
                         (a["id"], 1))
        self.assertFalse(les["sources"][0]["guarantee"])
        nxt = self.cp.plan(OWNER, "search tickets")
        sub = nxt["subtasks"][0]
        self.assertEqual(sub["source_id"], b["id"])
        self.assertEqual(nxt["prior"][0]["plan_id"], first["id"])
        self.assertEqual(nxt["prior"][0]["status"], "failed")
        alt = {x["id"]: x for x in sub["selection"]["alternatives"]}
        self.assertLess(alt[a["id"]]["adjusted"], sub["selection"]["score"])

    def test_success_raises_a_source(self):
        a = self.skill("Search tickets alpha", plan(
            st("look", query="a"), st("fetch", query="a")), "search tickets")
        p = self.approved("search tickets")
        run(self.cp.advance(OWNER, p["id"]))
        nxt = self.cp.plan(OWNER, "search tickets")
        learned = nxt["subtasks"][0]["selection"]["learned"]
        self.assertEqual((learned["done"], learned["failed"]), (1, 0))
        self.assertGreater(learned["bias"], 0)
        self.assertEqual(nxt["subtasks"][0]["source_id"], a["id"])


if __name__ == "__main__":
    unittest.main()
