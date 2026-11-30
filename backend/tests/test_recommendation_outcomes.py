"""اختبارات حلقة التعلّم من نتائج التنفيذ (B92).

تربط كل توصية بنتيجة المهمة اللاحقة، وتقيّم النجاح والفشل من النتائج المسجَّلة
دون افتراض النجاح، وتحدّث الموثوقية، وتسترجع أفضل التوصيات المجرَّبة قبل التخطيط.
"""
import asyncio
import json
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.core import AgentExecutor  # noqa: E402
from app.agent.failure_log import (FailureLimits, FailureLog,  # noqa: E402
                                   evaluate_usage, reliability_level)
from app.agent.integrations import IntegrationError  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_runner import SkillRunner  # noqa: E402
from app.agent.tools import READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"
KEY = "0|fetch|auth"
REC = {"key": KEY, "tool": "fetch", "cause": "auth", "skill_id": None,
       "skill_name": "", "failure_ids": [1, 2]}


class Scripted:
    def __init__(self, *replies):
        self.replies, self.seen = list(replies), []

    async def generate(self, messages, tools=None):
        self.seen.append(list(messages))
        return {"text": self.replies.pop(0), "tool_calls": []}


def call(tool, **args):
    return json.dumps({"tool": tool, "args": args})


def step(tool, status, result=""):
    return {"tool": tool, "status": status, "result": result}


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.log = FailureLog(self.store)
        self.err = ("HTTP 403: forbidden", 403)
        self.reg = ToolRegistry()

        async def fetch(query: str):
            if self.err:
                raise IntegrationError(*self.err)
            return "ok"

        async def look(query: str):
            return "ok"

        self.reg.register(Tool("fetch", "r", {"query": "t"}, READ, fetch))
        self.reg.register(Tool("look", "r", {"query": "t"}, READ, look))

    def tearDown(self):
        self.tmp.cleanup()

    def add_failure(self, goal="fetch the report", tool="fetch", skill_id=None):
        return self.log.record(
            OWNER, source="agent_task", source_id="s", tool=tool,
            reason="HTTP 403: forbidden", task_goal=goal, task_id="x",
            skill_id=skill_id)["id"]

    def table(self, name):
        conn = self.store._conn()
        try:
            return [tuple(r) for r in conn.execute(
                f"SELECT * FROM {name}").fetchall()]
        finally:
            conn.close()

    def run_task(self, goal, *replies):
        prov = Scripted(*(replies or (call("fetch", query="x"),
                                      json.dumps({"final": "done"}))))
        task = asyncio.run(AgentExecutor(
            prov, self.reg, None, None, self.log).start(goal, None, OWNER))
        return task, prov

    def seed_pattern(self):
        self.add_failure(), self.add_failure()

    def conclude(self, n, ok, source_prefix="t"):
        """يسجّل n نتيجة (نجاح/فشل) مباشرة لتجهيز سجل التجربة."""
        for i in range(n):
            self.log.conclude(
                OWNER, source="agent_task",
                source_id=f"{source_prefix}{time.time_ns()}{i}", recs=[REC],
                steps=[step("fetch", "ok" if ok else "failed",
                            "" if ok else "HTTP 403: forbidden")],
                task_status="done", task_goal="fetch the report")
            time.sleep(0.002)


class EvaluationTests(unittest.TestCase):
    def test_verdicts_come_only_from_recorded_steps(self):
        ev = evaluate_usage
        self.assertEqual(ev(REC, [step("fetch", "ok", "{}")])[0], "succeeded")
        self.assertEqual(ev(REC, [step("fetch", "failed",
                                       "Error: HTTP 403 forbidden")])[0],
                         "failed_same")
        self.assertEqual(ev(REC, [step("fetch", "failed",
                                       "Error: HTTP 404 not found")])[0],
                         "failed_other")
        self.assertEqual(ev(REC, [step("fetch", "rejected", "no")])[0],
                         "rejected")

    def test_success_is_never_assumed(self):
        # لا خطوات، أو أداة أخرى فقط، أو خطوة متخطّاة: لا دليل.
        for steps in ([], [step("look", "ok")], [step("fetch", "skipped")]):
            self.assertEqual(evaluate_usage(REC, steps)[0], "not_exercised")

    def test_last_execution_decides_and_evidence_is_clean(self):
        verdict, ev = evaluate_usage(REC, [
            step("fetch", "failed", "HTTP 403: forbidden"),
            step("fetch", "ok", "password=hunter2pass done")])
        self.assertEqual(verdict, "succeeded")
        self.assertNotIn("hunter2", ev)
        verdict, _ = evaluate_usage(REC, [step("fetch", "ok"),
                                          step("fetch", "failed",
                                               "HTTP 403: forbidden")])
        self.assertEqual(verdict, "failed_same")

    def test_reliability_levels(self):
        T, F = True, False
        cases = (([], "untested"), ([T], "experimental"),
                 ([T, T], "experimental"), ([T, T, T], "reliable"),
                 ([T] * 5, "proven"), ([T, T, T, T, F], "reliable"),
                 ([T, T, F, F], "unreliable"),        # آخر اثنين فشلان
                 ([T, F, T, F], "unstable"),
                 ([T, F, T, F, T], "unstable"),
                 ([F, F, T], "unreliable"))           # أقل من 50%
        for events, level in cases:
            self.assertEqual(reliability_level(events), level, events)
        # النافذة: الأقدم يخرج منها
        self.assertEqual(reliability_level([F] * 5 + [T] * 10), "proven")


class LinkTests(Base):
    def test_recommendation_is_linked_to_the_later_task_outcome(self):
        self.seed_pattern()
        task, _ = self.run_task("fetch the report")   # ما زال يفشل بالسبب نفسه
        self.assertEqual(task.status, "done")         # الوكيل قال "done"...
        rows = self.log.outcomes(OWNER)
        self.assertEqual(len(rows), 1)
        r = rows[0]
        self.assertEqual((r["rec_key"], r["source"], r["source_id"]),
                         (KEY, "agent_task", task.id))
        # ...لكن الحكم من الأداة المسجَّلة: فشلت بالسبب نفسه
        self.assertEqual((r["verdict"], r["task_status"]),
                         ("failed_same", "done"))
        self.assertTrue(r["failure_ids"])             # مرجع الإخفاقات الأصلية

    def test_success_recorded_only_when_the_tool_really_succeeded(self):
        self.seed_pattern()
        self.err = None
        self.run_task("fetch the report")
        self.assertEqual(self.log.outcomes(OWNER)[0]["verdict"], "succeeded")

    def test_tool_not_run_is_not_a_success(self):
        self.seed_pattern()
        self.run_task("fetch the report", json.dumps({"final": "x"}))
        self.assertEqual(self.log.outcomes(OWNER)[0]["verdict"],
                         "not_exercised")
        tr = self.log.track_record(OWNER, KEY)
        self.assertEqual((tr["level"], tr["counted"], tr["times_shown"]),
                         ("untested", 0, 1))

    def test_nothing_recorded_before_the_task_finishes(self):
        from app.agent.core import AgentTask
        ex = AgentExecutor(Scripted(), self.reg, None, None, self.log)
        t = AgentTask(id="p1", goal="g", owner_id=OWNER,
                      status="awaiting_confirmation")
        t.recommendations = [REC]
        ex._conclude_recommendations(t)
        self.assertEqual(self.table("recommendation_outcomes"), [])
        t.status = "done"
        ex._conclude_recommendations(t)
        self.assertEqual(len(self.table("recommendation_outcomes")), 1)

    def test_concluding_twice_adds_one_row(self):
        kw = dict(source="agent_task", source_id="t1", recs=[REC],
                  steps=[step("fetch", "ok")], task_status="done")
        self.assertEqual(self.log.conclude(OWNER, **kw), 1)
        self.assertEqual(self.log.conclude(OWNER, **kw), 0)
        self.assertEqual(len(self.table("recommendation_outcomes")), 1)

    def test_conclude_never_raises(self):
        self.assertEqual(self.log.conclude(
            OWNER, source="bogus", source_id="x", recs=[REC], steps=[],
            task_status="done"), 0)
        self.assertEqual(self.log.conclude(
            OWNER, source="agent_task", source_id="x", recs=[{"x": 1}, None],
            steps=None, task_status="done"), 0)


class ReliabilityTests(Base):
    def test_reliability_follows_the_recorded_history(self):
        self.seed_pattern()
        self.assertEqual(self.log.track_record(OWNER, KEY)["level"],
                         "untested")
        self.conclude(2, True)
        self.assertEqual(self.log.track_record(OWNER, KEY)["level"],
                         "experimental")
        self.conclude(1, True)
        self.assertEqual(self.log.track_record(OWNER, KEY)["level"],
                         "reliable")
        self.conclude(2, True)
        tr = self.log.track_record(OWNER, KEY)
        self.assertEqual((tr["level"], tr["successes"], tr["failures"]),
                         ("proven", 5, 0))
        self.conclude(2, False)                       # فشلان متتاليان
        tr = self.log.track_record(OWNER, KEY)
        self.assertEqual((tr["level"], tr["last_verdict"]),
                         ("unreliable", "failed_same"))
        self.assertEqual(tr["success_rate"], round(5 / 7, 3))

    def test_other_failures_rejections_and_unused_do_not_count(self):
        for steps in ([step("fetch", "failed", "HTTP 404 not found")],
                      [step("fetch", "rejected", "no")], []):
            self.log.conclude(OWNER, source="agent_task",
                              source_id=f"x{len(steps)}{time.time_ns()}",
                              recs=[REC], steps=steps, task_status="done")
        tr = self.log.track_record(OWNER, KEY)
        self.assertEqual((tr["counted"], tr["times_shown"], tr["level"]),
                         (0, 3, "untested"))

    def test_user_feedback_counts_but_auto_observations_do_not(self):
        self.seed_pattern()
        for i in range(3):
            self.log.record_feedback(OWNER, KEY, "helped", task_id=f"u{i}")
        self.assertEqual(self.log.track_record(OWNER, KEY)["level"],
                         "reliable")
        self.log.observe(OWNER, "a1", [REC], "fetch", False,
                         "HTTP 403: forbidden")
        self.log.observe(OWNER, "a2", [REC], "fetch", False,
                         "HTTP 403: forbidden")      # repeated تلقائي
        tr = self.log.track_record(OWNER, KEY)
        self.assertEqual((tr["counted"], tr["level"]), (3, "reliable"))

    def test_recommendations_carry_their_track_record_and_order_is_kept(self):
        self.seed_pattern()
        self.conclude(3, True)
        recs = self.log.recommendations(OWNER)
        self.assertEqual(recs[0]["track_record"]["level"], "reliable")
        self.assertFalse(recs[0]["blocking"])
        self.assertIn("Track record: reliable",
                      self.log.recommendations_briefing(recs))

    def test_track_record_is_per_owner(self):
        self.conclude(3, True)
        other = self.log.track_record("owner-2", KEY)
        self.assertEqual((other["level"], other["times_shown"]),
                         ("untested", 0))


class BestTriedTests(Base):
    def test_returns_only_reliable_or_proven_ranked_best_first(self):
        weak = {**REC, "key": "0|look|unavailable", "tool": "look",
                "cause": "unavailable"}
        mid = {**REC, "key": "0|fetch|rate_limit", "cause": "rate_limit"}
        for i in range(5):    # proven: 5/5
            self.log.conclude(OWNER, source="agent_task", source_id=f"a{i}",
                              recs=[REC], steps=[step("fetch", "ok")],
                              task_status="done", task_goal="fetch report")
        for i in range(4):    # reliable: 3/4 (آخرها نجاح)
            self.log.conclude(
                OWNER, source="agent_task", source_id=f"b{i}", recs=[mid],
                steps=[step("fetch", "failed" if i == 0 else "ok",
                            "HTTP 429 rate limit")], task_status="done",
                task_goal="fetch report")
        for i in range(4):    # unreliable: لا تُعاد
            self.log.conclude(OWNER, source="agent_task", source_id=f"c{i}",
                              recs=[weak], steps=[step(
                                  "look", "failed", "unavailable")],
                              task_status="done", task_goal="fetch report")
        best = self.log.best_tried(OWNER, "fetch report")
        self.assertEqual([b["key"] for b in best],
                         [KEY, "0|fetch|rate_limit"])
        self.assertEqual(best[0]["track_record"]["level"], "proven")
        self.assertFalse(best[0]["blocking"])
        self.assertTrue(best[0]["advice"] and best[0]["sources"])
        self.assertIn("Track record: proven",
                      self.log.tried_briefing(best))
        self.assertEqual(len(self.log.best_tried(OWNER, "fetch report",
                                                 limit=1)), 1)

    def test_relevance_filter_and_empty_history(self):
        self.assertEqual(self.log.best_tried(OWNER, "anything"), [])
        self.conclude(3, True)
        self.assertEqual(self.log.best_tried(OWNER, "unrelated words zzz"),
                         [])
        self.assertEqual(len(self.log.best_tried(
            OWNER, "unrelated words zzz", tools=["fetch"])), 1)
        self.assertEqual(len(self.log.best_tried(OWNER)), 1)  # بلا تصفية
        self.assertEqual(self.log.best_tried("owner-2", "fetch the report"),
                         [])

    def test_works_after_the_original_failures_are_purged(self):
        self.seed_pattern()
        self.conclude(3, True)
        conn = self.store._conn()
        try:
            with conn:
                conn.execute("UPDATE execution_failures SET created = 1")
        finally:
            conn.close()
        self.log.purge_old(OWNER)
        self.assertEqual(self.table("execution_failures"), [])
        self.assertEqual(len(self.log.best_tried(OWNER, "fetch the report")),
                         1)

    def test_planner_gets_best_tried_before_planning_and_never_blocked(self):
        self.seed_pattern()
        self.conclude(3, True)
        # التوصية الأساسية تظهر في RECOMMENDATIONS؛ نختبر مفتاحاً مجرَّباً
        # آخر لا يظهر فيها (لا نمط حالي له) فيصل عبر TRIED.
        old = {**REC, "key": "0|look|unavailable", "tool": "look",
               "cause": "unavailable"}
        for i in range(3):
            self.log.conclude(OWNER, source="agent_task", source_id=f"k{i}",
                              recs=[old], steps=[step("look", "ok")],
                              task_status="done", task_goal="fetch the report")
        before_fail = self.table("execution_failures")
        self.err = None
        task, prov = self.run_task(
            "fetch the report", call("look", query="x"),
            json.dumps({"final": "done"}))
        system = [m["content"] for m in prov.seen[0] if m["role"] == "system"]
        tried = [t for t in system if t.startswith("BEST TRIED")]
        self.assertEqual(len(tried), 1)
        self.assertIn("[0|look|unavailable]", tried[0])
        self.assertIn("do NOT forbid", tried[0])
        self.assertNotIn("[0|fetch|auth]", tried[0])   # لا تكرار
        self.assertEqual(task.status, "done")           # لا منع
        keys = [r["key"] for r in task.public()["tried_recommendations"]]
        self.assertEqual(keys, ["0|look|unavailable"])
        self.assertEqual(self.table("execution_failures"), before_fail)
        # المهمة نفسها أضافت نتيجتها للأداة التي نفّذتها
        last = self.log.outcomes(OWNER, "0|look|unavailable", 1)[0]
        self.assertEqual((last["source_id"], last["verdict"]),
                         (task.id, "succeeded"))

    def test_old_failure_object_without_the_new_methods_works(self):
        class OnlyRecord:
            def record(self, *a, **k): return None
            def similar(self, *a, **k): return []
        task = asyncio.run(AgentExecutor(
            Scripted(json.dumps({"final": "x"})), self.reg, None, None,
            OnlyRecord()).start("g", None, OWNER))
        self.assertEqual(task.tried_recommendations, [])
        self.assertEqual(task.status, "done")


class SkillRunTests(Base):
    PLAN = json.dumps({"idrici_skill": 1, "steps": [
        {"tool": "fetch", "args": {"query": "a"}}]})

    def test_run_attempts_are_linked_and_originals_untouched(self):
        self.seed_pattern()
        skill = self.store.add_skill(OWNER, "Fetch report", "fetch", self.PLAN)
        skill = self.store.get_skill(OWNER, skill["id"])
        before = (self.store.get_skill(OWNER, skill["id"]),
                  self.table("execution_failures")[:2])
        runner = SkillRunner(self.reg, self.store)
        run = asyncio.run(runner.start(OWNER, skill))
        self.assertEqual(run.status, "failed")
        key = f"{skill['id']}|fetch|auth"
        # التوصية مرتبطة بمهارة؛ سجّلنا إخفاقين بلا مهارة، فلا توصية للمهارة
        # (المفتاح 0|fetch|auth يظهر بصلة الأداة).
        self.assertTrue(run.recommendations)
        rows = self.log.outcomes(OWNER)
        self.assertEqual(rows[0]["source"], "skill_run")
        self.assertEqual((rows[0]["attempt"], rows[0]["verdict"]),
                         (1, "failed_same"))
        self.err = None
        run = asyncio.run(runner.resume(OWNER, run.id))
        self.assertEqual(run.status, "done")
        rows = self.log.outcomes(OWNER)
        self.assertEqual([(r["attempt"], r["verdict"]) for r in rows],
                         [(2, "succeeded"), (1, "failed_same")])
        self.assertEqual(before[0], self.store.get_skill(OWNER, skill["id"]))
        self.assertEqual(before[1], self.table("execution_failures")[:2])
        self.assertTrue(key)


class SafetyTests(Base):
    def test_originals_are_preserved_and_purge_leaves_outcomes(self):
        self.seed_pattern()
        exp = self.store.add_experience(OWNER, "t", "c", category="verified",
                                        outcome="ok")
        exp_before = self.table("experiences")
        self.conclude(2, True)
        self.run_task("fetch the report")
        self.assertEqual(self.table("experiences"), exp_before)
        n = len(self.table("recommendation_outcomes"))
        self.log.purge_old(OWNER)
        self.assertEqual(len(self.table("recommendation_outcomes")), n)
        self.assertTrue(exp)

    def test_evidence_is_sanitized_in_storage(self):
        self.log.conclude(OWNER, source="agent_task", source_id="s1",
                          recs=[REC], task_status="done",
                          steps=[step("fetch", "failed",
                                      "HTTP 403 token=abc123secretvalue")])
        self.assertNotIn("abc123secretvalue",
                         json.dumps(self.table("recommendation_outcomes")))

    def test_source_never_updates_or_deletes_outcomes(self):
        src = (ROOT / "app/agent/failure_log.py").read_text(encoding="utf-8")
        for banned in ("UPDATE recommendation_outcomes",
                       "DELETE FROM recommendation_outcomes",
                       "DROP TABLE recommendation_outcomes"):
            self.assertNotIn(banned, src)
        self.assertNotIn("UPDATE execution_failures", src)

    def test_limits_are_respected(self):
        self.conclude(3, True)
        self.assertEqual(len(self.log.outcomes(OWNER, limit=-5)), 1)
        self.assertEqual(len(self.log.outcomes(OWNER, limit="x")), 3)
        self.assertEqual(self.log.best_tried(OWNER, limit="bad")[0]["key"],
                         KEY)
        short = FailureLog(self.store, FailureLimits(retention_days=7))
        self.assertEqual(len(short.best_tried(OWNER, "fetch the report")), 1)


if __name__ == "__main__":
    unittest.main()
