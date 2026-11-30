"""اختبارات حلقة التعلّم والتحسين المستمر للمهارات (B96)."""
import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.failure_log import FailureLog  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_improvement import SkillImprover  # noqa: E402
from app.agent.skill_learning import (SkillLearning, VARIANTS,  # noqa: E402
                                      record_step_timing)
from app.agent.skill_quality import SkillQuality  # noqa: E402
from app.agent.skill_runner import SkillRunner  # noqa: E402
from app.agent.tools import READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"
PLAN = json.dumps({"idrici_skill": 1, "steps": [
    {"tool": "look", "args": {"query": "a"}},
    {"tool": "fetch", "args": {"query": "b"}},
    {"tool": "send", "args": {"query": "c"}}]}, ensure_ascii=False)
AUTH = "HTTP 403: forbidden"


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.log = FailureLog(self.store)
        self.q = SkillQuality(self.store)
        self.imp = SkillImprover(self.store)
        self.learn = SkillLearning(self.store, self.imp)
        self.sk = self.store.add_skill(OWNER, "Fetch", "d", PLAN)
        self.sid = self.sk["id"]
        self.n = 0

    def tearDown(self):
        self.tmp.cleanup()

    def run_(self, version=1, fail_step=None, tool="fetch", sid=None,
             ms=None):
        """تشغيل مسجَّل: ينجح أو يخفق عند خطوة (مع صف إخفاق وزمن)."""
        sid = sid or self.sid
        self.n += 1
        rid = f"r{self.n}"
        fails = []
        if fail_step:
            fails = [{"step": fail_step, "tool": tool,
                      "kind": "step_failed", "reason": AUTH}]
            self.log.record(OWNER, source="skill_run", source_id=rid,
                            tool=tool, reason=AUTH, step=fail_step,
                            skill_id=sid, skill_version=version,
                            skill_name="Fetch")
        self.q.record_run(OWNER, sid, version, rid,
                          "failed" if fail_step else "done",
                          (fail_step or 4) - 1, 3, fails)
        if ms is not None:
            record_step_timing(self.store, OWNER, sid, version, rid, 1,
                               "look", "ok", ms)
        return rid

    def propose(self):
        return self.learn.propose(OWNER, self.sid)


class AnalysisAndOpportunities(Base):
    def test_strengths_weaknesses_and_slow_step(self):
        for _ in range(3):
            self.run_(fail_step=2)
        for _ in range(3):
            self.run_(ms=9000)
        a = self.learn.analyze(OWNER, self.sid)
        by = {s["step"]: s["status"] for s in a["steps"]}
        self.assertEqual(by[2], "weak")
        self.assertEqual(by[1], "slow")
        self.assertEqual(a["failure_causes"], {"auth": 3})
        self.assertTrue(any(w["kind"] == "slow" for w in a["weaknesses"]))

    def test_no_claims_without_enough_runs(self):
        self.run_()
        a = self.learn.analyze(OWNER, self.sid)
        self.assertTrue(all(s["status"] == "unproven" for s in a["steps"]))
        self.assertEqual(a["strengths"], [])
        self.assertEqual(self.learn.opportunities(OWNER, self.sid), [])

    def test_repeated_failure_needs_no_proven_recommendation(self):
        self.run_(fail_step=2), self.run_(fail_step=2)
        o = self.learn.opportunities(OWNER, self.sid)
        self.assertEqual([x["type"] for x in o], ["repeated_failure"])
        self.assertEqual(self.imp.candidates(OWNER), [])   # B93 لا يراها

    def test_one_run_is_not_repeated(self):
        self.run_(fail_step=2)
        self.assertEqual(self.learn.opportunities(OWNER, self.sid), [])

    def test_unknown_skill_and_text_skill(self):
        self.assertIsNone(self.learn.analyze(OWNER, 999))
        t = self.store.add_skill(OWNER, "txt", "d", "just words")
        self.assertEqual(self.learn.opportunities(OWNER, t["id"]), [])
        self.assertFalse(self.learn.analyze(OWNER, t["id"])["executable"])


class ProposalTests(Base):
    def ready(self):
        self.run_(fail_step=2), self.run_(fail_step=2)

    def test_proposal_is_inactive_and_valid(self):
        self.ready()
        p = self.propose()
        self.assertEqual(len(p), 1)
        self.assertEqual(p[0]["status"], "pending")
        sk = self.store.get_skill(OWNER, self.sid)
        self.assertEqual(sk["content"], PLAN)          # المهارة لم تتغيّر
        self.assertEqual(sk["version"], 1)
        self.assertEqual(len(self.q.versions(OWNER, self.sid)), 1)
        plan = json.loads(p[0]["content"])
        self.assertIn(VARIANTS["auth"][0], plan["steps"][1]["note"])
        self.assertNotIn("note", plan["steps"][0])
        self.assertTrue(self.imp.validate(OWNER, p[0]["id"])["valid"])

    def test_same_proposal_not_duplicated(self):
        self.ready()
        a, b = self.propose(), self.propose()
        self.assertEqual(a[0]["id"], b[0]["id"])
        self.assertEqual(len(self.imp.proposals(OWNER, self.sid)), 1)

    def test_only_fixed_templates_and_args_untouched(self):
        self.ready()
        p = self.propose()[0]
        old, new = json.loads(PLAN)["steps"], json.loads(p["content"])["steps"]
        for a, b in zip(old, new):
            self.assertEqual((a["tool"], a["args"]), (b["tool"], b["args"]))
        pool = {t for v in VARIANTS.values() for t in v}
        self.assertIn(new[1]["note"], pool)

    def test_slow_step_proposal(self):
        for _ in range(3):
            self.run_(ms=8000)
        p = self.propose()
        self.assertEqual(p[0]["changes"][0]["opportunity"], "slow_step")
        self.assertTrue(self.imp.validate(OWNER, p[0]["id"])["valid"])

    def test_ineffective_note_gets_next_variant(self):
        self.ready()
        p = self.propose()[0]
        self.imp.accept(OWNER, p["id"], confirm=True)      # الإصدار 2
        self.run_(version=2, fail_step=2), self.run_(version=2, fail_step=2)
        o = self.learn.opportunities(OWNER, self.sid)
        self.assertEqual(o[0]["type"], "ineffective_note")
        p2 = self.propose()[0]
        self.assertIn(VARIANTS["auth"][1],
                      json.loads(p2["content"])["steps"][1]["note"])
        self.assertEqual(p2["base_version"], 2)
        self.assertNotIn(VARIANTS["auth"][0],
                         json.loads(p2["content"])["steps"][1]["note"])
        self.assertTrue(self.imp.validate(OWNER, p2["id"])["valid"])

    def test_exhausted_variants_make_no_proposal(self):
        self.ready()
        p = self.propose()[0]
        self.imp.reject(OWNER, p["id"], "no")
        # القالب المرفوض لا يُقترح على الخطوة نفسها ثانية
        p2 = self.propose()
        self.assertIn(VARIANTS["auth"][1],
                      json.loads(p2[0]["content"])["steps"][1]["note"])
        self.imp.reject(OWNER, p2[0]["id"], "no")
        self.assertEqual(self.propose(), [])


class EvaluationTests(Base):
    def activated(self):
        self.run_(fail_step=2), self.run_(fail_step=2)
        p = self.propose()[0]
        self.imp.accept(OWNER, p["id"], confirm=True)
        return p["id"]

    def test_pre_activation_is_unproven_and_capped(self):
        self.run_(fail_step=2), self.run_(fail_step=2)
        p = self.propose()[0]
        ev = self.learn.evaluate(OWNER, p["id"])
        self.assertEqual(ev["mode"], "pre_activation")
        self.assertEqual(ev["verdict"], "unproven")
        self.assertLessEqual(ev["confidence"], 0.5)
        self.assertEqual(ev["metrics"]["steps"][0]["baseline"]["failed"], 2)
        again = self.learn.evaluate(OWNER, p["id"])
        self.assertTrue(again["unchanged"])
        self.assertEqual(len(self.learn.evaluations(OWNER, self.sid)), 1)
        self.assertEqual(self.store.get_skill(OWNER, self.sid)["version"], 1)

    def test_post_activation_improved_with_evidence(self):
        pid = self.activated()
        for _ in range(4):
            self.run_(version=2)
        for _ in range(2):
            self.run_(version=1, fail_step=2)       # الأساس 4 تشغيلات
        ev = self.learn.evaluate(OWNER, pid)
        self.assertEqual(ev["mode"], "post_activation")
        self.assertEqual(ev["verdict"], "improved")
        self.assertGreater(ev["confidence"], 0.3)
        self.assertTrue(ev["evidence"]["new_run_ids"])
        self.assertTrue(ev["evidence"]["old_run_ids"])
        self.assertEqual(ev["new_version"], 2)

    def test_post_activation_insufficient_evidence(self):
        pid = self.activated()
        self.run_(version=2)
        ev = self.learn.evaluate(OWNER, pid)
        self.assertEqual(ev["verdict"], "insufficient_evidence")
        self.assertLessEqual(ev["confidence"], 0.3)
        self.assertEqual(self.learn.lessons(OWNER), [])   # لا درس من ناقص

    def test_post_activation_declined(self):
        pid = self.activated()
        for _ in range(3):
            self.run_(version=1)
        for _ in range(3):
            self.run_(version=1, fail_step=2)
        for _ in range(3):
            self.run_(version=2, fail_step=2)
        ev = self.learn.evaluate(OWNER, pid)
        self.assertIn(ev["verdict"], ("declined", "no_clear_difference"))

    def test_unknown_proposal(self):
        with self.assertRaises(KeyError):
            self.learn.evaluate(OWNER, 999)


class LoopTests(Base):
    def test_lessons_prefer_improved_and_avoid_failed_variants(self):
        # مهارة أولى: القالب 0 حسّن
        for _ in range(3):
            self.run_(fail_step=2)
        p = self.propose()[0]
        self.imp.accept(OWNER, p["id"], confirm=True)
        for _ in range(4):
            self.run_(version=2)
        self.learn.evaluate(OWNER, p["id"])
        les = self.learn.lessons(OWNER, "fetch", "auth")
        self.assertEqual((les[0]["variant"], les[0]["improved"]), ("auth:0", 1))
        # مهارة ثانية بالأداة والسبب نفسيهما: يُفضَّل القالب 0 المجرَّب
        sk2 = self.store.add_skill(OWNER, "Fetch2", "d", PLAN)
        self.run_(fail_step=2, sid=sk2["id"])
        self.run_(fail_step=2, sid=sk2["id"])
        p2 = self.learn.propose(OWNER, sk2["id"])[0]
        self.assertEqual(p2["changes"][0]["variant"], "auth:0")
        self.assertIn("record", p2["reason"])

    def test_cycle_never_activates(self):
        self.run_(fail_step=2), self.run_(fail_step=2)
        out = self.learn.run_cycle(OWNER, self.sid)
        self.assertFalse(out["activated"])
        self.assertEqual(len(out["proposals"]), 1)
        self.assertEqual(out["evaluations"][0]["mode"], "pre_activation")
        sk = self.store.get_skill(OWNER, self.sid)
        self.assertEqual((sk["version"], sk["content"]), (1, PLAN))
        self.assertEqual(self.imp.activations(OWNER, self.sid), [])
        self.assertEqual(self.imp.proposals(OWNER, self.sid)[0]["status"],
                         "pending")
        self.assertIsNone(self.learn.run_cycle(OWNER, 999))

    def test_activation_still_requires_confirmation_and_rollback_works(self):
        self.run_(fail_step=2), self.run_(fail_step=2)
        p = self.propose()[0]
        with self.assertRaises(ValueError):
            self.imp.accept(OWNER, p["id"])
        self.imp.accept(OWNER, p["id"], confirm=True)
        self.imp.rollback(OWNER, self.sid, 1, "back")
        self.assertEqual(self.store.get_skill(OWNER, self.sid)["content"],
                         PLAN)
        self.assertEqual(len(self.q.versions(OWNER, self.sid)), 3)

    def test_evaluations_are_append_only_history(self):
        self.run_(fail_step=2), self.run_(fail_step=2)
        p = self.propose()[0]
        self.learn.evaluate(OWNER, p["id"])
        self.imp.accept(OWNER, p["id"], confirm=True)
        self.learn.evaluate(OWNER, p["id"])
        modes = [e["mode"] for e in self.learn.evaluations(
            OWNER, proposal_id=p["id"])]
        self.assertEqual(modes, ["post_activation", "pre_activation"])


class RunnerTimingTests(unittest.TestCase):
    def test_runner_records_step_timings(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        store = MemoryStore(Path(tmp.name) / "t.db")
        reg = ToolRegistry()

        async def ok(query: str):
            return {"q": query}
        reg.register(Tool("ok", "r", {"query": "text"}, READ, ok))
        sk = store.add_skill(OWNER, "s", "d", json.dumps({
            "idrici_skill": 1, "steps": [
                {"tool": "ok", "args": {"query": "x"}}]}))
        run = asyncio.run(SkillRunner(reg, store).start(OWNER, sk))
        self.assertEqual(run.status, "done")
        conn = store._conn()
        try:
            rows = conn.execute("SELECT plan_step, tool, status, "
                                "duration_ms FROM skill_step_timings"
                                ).fetchall()
        finally:
            conn.close()
        self.assertEqual([(r[0], r[1], r[2]) for r in rows],
                         [(1, "ok", "ok")])
        self.assertGreaterEqual(rows[0][3], 0)


if __name__ == "__main__":
    unittest.main()
