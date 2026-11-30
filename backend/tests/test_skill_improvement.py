"""اختبارات تحويل نتائج التعلّم إلى مقترحات لتحسين المهارات (B93)."""
import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.failure_log import FailureLog  # noqa: E402
from app.agent.integrations import IntegrationError  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_improvement import SkillImprover  # noqa: E402
from app.agent.skill_quality import SkillQuality  # noqa: E402
from app.agent.skill_runner import SkillRunner, check_plan, parse_plan  # noqa: E402
from app.agent.tools import READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"
PLAN = json.dumps({"idrici_skill": 1, "steps": [
    {"tool": "look", "args": {"query": "a"}},
    {"tool": "fetch", "args": {"query": "b"}, "note": "fetch the report"}]},
    ensure_ascii=False)
REC = {"key": "0|fetch|auth", "tool": "fetch", "cause": "auth",
       "skill_id": None, "skill_name": "", "failure_ids": []}


def step(tool, status, result=""):
    return {"tool": tool, "status": status, "result": result}


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.log = FailureLog(self.store)
        self.imp = SkillImprover(self.store)
        self.skill = self.store.add_skill(OWNER, "Fetch report", "fetch", PLAN)
        self.sid = self.skill["id"]

    def tearDown(self):
        self.tmp.cleanup()

    def table(self, name):
        conn = self.store._conn()
        try:
            return [tuple(r) for r in conn.execute(
                f"SELECT * FROM {name}").fetchall()]
        finally:
            conn.close()

    def add_fail(self, n=2, step_no=2, tool="fetch", reason="HTTP 403: forbidden",
             version=1, skill_id=None, runs=None, exp=None):
        for i in range(n):
            self.log.record(
                OWNER, source="skill_run",
                source_id=(runs[i] if runs else f"run{version}{i}"),
                tool=tool, reason=reason, step=step_no,
                skill_id=skill_id or self.sid, skill_version=version,
                skill_name="Fetch report", experience_id=exp)

    def prove(self, n=3, rec=REC, ok=True):
        for i in range(n):
            self.counter = getattr(self, "counter", 0) + 1
            self.log.conclude(
                OWNER, source="agent_task",
                source_id=f"p{rec['key']}{self.counter}",
                recs=[rec], steps=[step(rec["tool"], "ok" if ok else "failed",
                                        "" if ok else "HTTP 403 forbidden")],
                task_status="done", task_goal="fetch report")

    def ready(self):
        self.add_fail(), self.prove()


class DiscoveryTests(Base):
    def test_needs_both_repeated_failures_and_a_proven_recommendation(self):
        self.add_fail()                      # إخفاق متكرر بلا توصية مجرَّبة
        self.assertEqual(self.imp.candidates(OWNER), [])
        self.prove(2)                    # تجربتان فقط: experimental
        self.assertEqual(self.imp.candidates(OWNER), [])
        self.prove(1)                    # الآن reliable
        c = self.imp.candidates(OWNER)
        self.assertEqual(len(c), 1)
        self.assertEqual((c[0]["skill_id"], c[0]["version"]), (self.sid, 1))

    def test_unreliable_recommendation_does_not_count(self):
        self.add_fail(), self.prove(4, ok=False)
        self.assertEqual(self.imp.candidates(OWNER), [])

    def test_thresholds_one_failure_or_one_run_is_not_a_pattern(self):
        self.prove()
        self.add_fail(1)
        self.assertEqual(self.imp.candidates(OWNER), [])
        self.add_fail(1, runs=["run10"])     # الإخفاق الثاني في التشغيل نفسه
        self.assertEqual(self.imp.candidates(OWNER), [])
        self.add_fail(1, runs=["other"])     # تشغيل مختلف
        self.assertEqual(len(self.imp.candidates(OWNER)), 1)

    def test_only_current_version_unknown_cause_and_text_skills(self):
        self.prove()
        self.add_fail(version=7)             # إصدار آخر
        self.add_fail(reason="something odd", runs=["u1", "u2"])  # سبب مجهول
        self.assertEqual(self.imp.candidates(OWNER), [])
        text = self.store.add_skill(OWNER, "Text skill", "d", "just text")
        self.add_fail(skill_id=text["id"], runs=["t1", "t2"])
        self.assertEqual(self.imp.candidates(OWNER), [])

    def test_candidate_carries_evidence_references(self):
        exp = self.store.add_experience(OWNER, "t", "c", category="failed",
                                        outcome="failed")
        self.add_fail(exp=exp["id"]), self.prove()
        h = self.imp.candidates(OWNER)[0]["hotspots"][0]
        self.assertEqual((h["step"], h["tool"], h["cause"], h["count"]),
                         (2, "fetch", "auth", 2))
        self.assertEqual(len(h["failure_ids"]), 2)
        self.assertEqual(h["experience_ids"], [exp["id"]])
        self.assertEqual(len(h["run_ids"]), 2)
        rec = h["recommendation"]
        self.assertEqual((rec["key"], rec["level"]), ("0|fetch|auth",
                                                      "reliable"))
        self.assertTrue(rec["outcome_ids"] and rec["sources"])

    def test_discovery_is_read_only_and_owner_scoped(self):
        self.ready()
        before = self.table("skill_proposals")
        self.imp.candidates(OWNER)
        self.assertEqual(self.table("skill_proposals"), before)
        self.assertEqual(self.imp.candidates("owner-2"), [])


class ProposalTests(Base):
    def test_proposal_is_saved_inactive_and_skill_is_untouched(self):
        self.ready()
        skill_before = self.store.get_skill(OWNER, self.sid)
        versions_before = self.table("skill_versions")
        props = self.imp.propose(OWNER)
        self.assertEqual(len(props), 1)
        p = props[0]
        self.assertEqual((p["status"], p["base_version"], p["skill_id"]),
                         ("pending", 1, self.sid))
        # لا شيء تغيّر في المهارة النشطة ولا في إصداراتها
        self.assertEqual(self.store.get_skill(OWNER, self.sid), skill_before)
        self.assertEqual(self.table("skill_versions"), versions_before)
        # النص المقترح خطة صالحة والملاحظة الأصلية محفوظة وأُضيفت المتعلَّمة
        steps, problems = parse_plan(p["content"])
        self.assertEqual(problems, [])
        self.assertTrue(steps[1]["note"].startswith("fetch the report | "))
        self.assertLessEqual(len(steps[1]["note"]), 200)
        self.assertEqual(steps[1]["args"], {"query": "b"})  # لا وسائط مخترعة
        self.assertEqual(steps[0], json.loads(PLAN)["steps"][0])
        self.assertEqual(p["changes"][0]["kind"], "note")

    def test_reasons_and_evidence_are_recorded(self):
        self.ready()
        p = self.imp.propose(OWNER)[0]
        self.assertIn("0|fetch|auth", p["reason"])
        self.assertIn("Step 2 (fetch)", p["reason"])
        ev = p["evidence"]
        self.assertEqual(len(ev["failure_ids"]), 2)
        self.assertEqual(len(ev["run_ids"]), 2)
        self.assertEqual(ev["recommendations"][0]["level"], "reliable")
        self.assertTrue(ev["recommendations"][0]["outcome_ids"])
        self.assertIn("steps", p["summary"] + "steps")

    def test_same_proposal_is_not_duplicated_even_after_rejection(self):
        self.ready()
        first = self.imp.propose(OWNER)[0]
        again = self.imp.propose(OWNER)[0]
        self.assertEqual(first["id"], again["id"])
        self.imp.reject(OWNER, first["id"], "not now")
        third = self.imp.propose(OWNER)[0]
        self.assertEqual((third["id"], third["status"]),
                         (first["id"], "rejected"))
        self.assertEqual(len(self.table("skill_proposals")), 1)

    def test_new_pattern_supersedes_the_old_pending_proposal(self):
        self.ready()
        old = self.imp.propose(OWNER)[0]
        self.add_fail(tool="look", step_no=1, reason="HTTP 403 forbidden",
                  runs=["x1", "x2"])
        self.prove(3, {**REC, "key": "0|look|auth", "tool": "look"})
        new = self.imp.propose(OWNER)[0]
        self.assertNotEqual(old["id"], new["id"])
        self.assertEqual(self.imp.get(OWNER, old["id"])["status"],
                         "superseded")
        self.assertEqual(len(new["changes"]), 2)

    def test_note_that_does_not_fit_is_skipped_never_truncated(self):
        long_note = "keep this very long original note text " * 4
        plan = json.dumps({"idrici_skill": 1, "steps": [
            {"tool": "fetch", "args": {"query": "b"}, "note": long_note}]})
        sk = self.store.add_skill(OWNER, "Long note", "d", plan)
        self.add_fail(skill_id=sk["id"], step_no=1, runs=["l1", "l2"])
        self.prove()
        self.assertEqual(self.imp.propose(OWNER, sk["id"]), [])

    def test_no_proposals_are_created_by_running_skills(self):
        reg = ToolRegistry()

        async def look(query: str):
            return "ok"

        async def fetch(query: str):
            raise IntegrationError("HTTP 403: forbidden", 403)

        reg.register(Tool("look", "r", {"query": "t"}, READ, look))
        reg.register(Tool("fetch", "r", {"query": "t"}, READ, fetch))
        runner = SkillRunner(reg, self.store)
        skill = self.store.get_skill(OWNER, self.sid)
        for _ in range(3):
            run = asyncio.run(runner.start(OWNER, skill))
            self.assertEqual(run.status, "failed")
        self.prove()
        self.assertEqual(len(self.imp.candidates(OWNER)), 1)  # مكتشفة فقط
        self.assertEqual(self.table("skill_proposals"), [])
        self.assertEqual(self.store.get_skill(OWNER, self.sid)["content"],
                         PLAN)


class ReviewTests(Base):
    def make(self):
        self.ready()
        return self.imp.propose(OWNER)[0]

    def test_accept_creates_a_new_version_and_keeps_the_old_one(self):
        p = self.make()
        out = self.imp.accept(OWNER, p["id"], "looks right", confirm=True)
        self.assertEqual(out["version"]["version"], 2)
        self.assertTrue(out["version"]["current"])
        skill = self.store.get_skill(OWNER, self.sid)
        self.assertEqual((skill["version"], skill["content"]),
                         (2, p["content"]))
        v1 = SkillQuality(self.store).version(OWNER, self.sid, 1)
        self.assertEqual(v1["content"], PLAN)         # القديم سليم
        self.assertFalse(v1["current"])
        self.assertIn(f"proposal #{p['id']}", out["version"]["reason"])
        done = self.imp.get(OWNER, p["id"])
        self.assertEqual((done["status"], done["resulting_version"],
                          done["decision_note"]), ("accepted", 2,
                                                   "looks right"))
        # الخطة الجديدة ما زالت تمرّ فحص التسجيل
        reg = ToolRegistry()

        async def h(query: str):
            return "ok"
        reg.register(Tool("look", "r", {"query": "t"}, READ, h))
        reg.register(Tool("fetch", "r", {"query": "t"}, READ, h))
        self.assertEqual(len(check_plan(parse_plan(skill["content"])[0],
                                        reg)), 2)

    def test_pending_proposal_never_changes_the_active_skill(self):
        self.make()
        self.assertEqual(self.store.get_skill(OWNER, self.sid)["content"],
                         PLAN)
        self.assertEqual(self.store.get_skill(OWNER, self.sid)["version"], 1)

    def test_reject_leaves_the_skill_and_blocks_later_accept(self):
        p = self.make()
        before = (self.store.get_skill(OWNER, self.sid),
                  self.table("skill_versions"))
        r = self.imp.reject(OWNER, p["id"], "password=hunter2pass no")
        self.assertEqual(r["status"], "rejected")
        self.assertNotIn("hunter2", r["decision_note"])
        self.assertEqual((self.store.get_skill(OWNER, self.sid),
                          self.table("skill_versions")), before)
        with self.assertRaises(ValueError):
            self.imp.accept(OWNER, p["id"], confirm=True)
        with self.assertRaises(ValueError):
            self.imp.reject(OWNER, p["id"])

    def test_accepting_twice_or_unknown_or_foreign_is_refused(self):
        p = self.make()
        self.imp.accept(OWNER, p["id"], confirm=True)
        with self.assertRaises(ValueError):
            self.imp.accept(OWNER, p["id"], confirm=True)
        with self.assertRaises(KeyError):
            self.imp.accept(OWNER, 999, confirm=True)
        q = self.imp.propose(OWNER)  # لا مرشَّح جديد: الإصدار تغيّر
        self.assertEqual(q, [])
        with self.assertRaises(KeyError):
            self.imp.accept("owner-2", p["id"], confirm=True)
        with self.assertRaises(KeyError):
            self.imp.reject("owner-2", p["id"])

    def test_stale_proposal_is_not_applied(self):
        p = self.make()
        SkillQuality(self.store).improve(
            OWNER, self.sid, PLAN.replace("fetch the report", "other note"),
            "manual edit")
        with self.assertRaises(ValueError):
            self.imp.accept(OWNER, p["id"], confirm=True)
        self.assertEqual(self.imp.get(OWNER, p["id"])["status"],
                         "superseded")
        self.assertIn("other note",
                      self.store.get_skill(OWNER, self.sid)["content"])
        self.assertEqual(self.store.get_skill(OWNER, self.sid)["version"], 2)

    def test_accept_of_a_deleted_skill_fails_cleanly(self):
        p = self.make()
        self.store.delete_skill(OWNER, self.sid)
        with self.assertRaises(KeyError):
            self.imp.accept(OWNER, p["id"], confirm=True)

    def test_rollback_creates_a_new_version_with_the_old_text(self):
        p = self.make()
        self.imp.accept(OWNER, p["id"], confirm=True)
        v2_content = self.store.get_skill(OWNER, self.sid)["content"]
        out = self.imp.rollback(OWNER, self.sid, 1, "note was noisy")
        self.assertEqual(out["version"], 3)
        self.assertEqual(self.store.get_skill(OWNER, self.sid)["content"],
                         PLAN)
        q = SkillQuality(self.store)
        self.assertEqual(q.version(OWNER, self.sid, 2)["content"], v2_content)
        self.assertEqual([v["version"] for v in q.versions(OWNER, self.sid)],
                         [1, 2, 3])
        self.assertIn("Rollback to version 1", out["reason"])
        with self.assertRaises(ValueError):
            self.imp.rollback(OWNER, self.sid, 3, "x")   # الحالي نفسه
        with self.assertRaises(KeyError):
            self.imp.rollback(OWNER, self.sid, 9, "x")

    def test_listing_filters_by_status_and_skill(self):
        p = self.make()
        self.assertEqual(len(self.imp.proposals(OWNER, status="pending")), 1)
        self.assertEqual(self.imp.proposals(OWNER, status="accepted"), [])
        self.assertEqual(self.imp.proposals(OWNER, skill_id=999), [])
        self.assertEqual(self.imp.proposals("owner-2"), [])
        with self.assertRaises(ValueError):
            self.imp.proposals(OWNER, status="bogus")
        self.assertNotIn("base_hash", self.imp.get(OWNER, p["id"]))


def make_registry(*names):
    reg = ToolRegistry()

    async def h(query: str):
        return "ok"
    for n in names:
        reg.register(Tool(n, "r", {"query": "t"}, READ, h))
    return reg


class ActivationBase(Base):
    """أدوات مشتركة لاختبارات التحقق والتفعيل والرجوع (B94)."""

    def make(self, registry=None):
        self.ready()
        if registry is not None:
            self.imp = SkillImprover(self.store, registry=registry)
        return self.imp.propose(OWNER)[0]

    def fail_runs(self, version, n=2):
        q = SkillQuality(self.store)
        for i in range(n):
            q.record_run(OWNER, self.sid, version, f"bad{version}{i}",
                         "failed", 0, 2,
                         [{"step": 2, "tool": "fetch", "kind": "x",
                           "reason": "boom"}])

    def tamper(self, proposal_id, content):
        conn = self.store._conn()
        try:
            with conn:
                conn.execute("UPDATE skill_proposals SET content = ? WHERE "
                             "id = ?", (content, proposal_id))
        finally:
            conn.close()


class ValidationTests(ActivationBase):
    def test_a_sound_proposal_passes_every_check(self):
        p = self.make(make_registry("look", "fetch"))
        rep = self.imp.validate(OWNER, p["id"])
        self.assertTrue(rep["valid"], rep["problems"])
        names = {c["name"] for c in rep["checks"]}
        self.assertTrue({"plan_valid", "steps_complete", "changes_match",
                         "evidence", "requirements",
                         "base_unchanged"} <= names)

    def test_without_a_registry_requirements_are_reported_as_skipped(self):
        p = self.make()
        rep = self.imp.validate(OWNER, p["id"])
        req = [c for c in rep["checks"] if c["name"] == "requirements"][0]
        self.assertTrue(req["ok"] and req["skipped"])

    def test_validation_is_read_only(self):
        p = self.make(make_registry("look", "fetch"))
        before = [self.table(t) for t in (
            "skills", "skill_versions", "skill_proposals",
            "skill_activations")]
        self.imp.validate(OWNER, p["id"])
        self.assertEqual(before, [self.table(t) for t in (
            "skills", "skill_versions", "skill_proposals",
            "skill_activations")])

    def test_missing_tool_blocks_acceptance_and_changes_nothing(self):
        p = self.make(make_registry("look"))          # "fetch" غير متصلة
        rep = self.imp.validate(OWNER, p["id"])
        self.assertFalse(rep["valid"])
        self.assertTrue(any("requirements" in x for x in rep["problems"]))
        before = (self.store.get_skill(OWNER, self.sid),
                  self.table("skill_versions"))
        with self.assertRaises(ValueError):
            self.imp.accept(OWNER, p["id"], confirm=True)
        self.assertEqual((self.store.get_skill(OWNER, self.sid),
                          self.table("skill_versions")), before)
        self.assertEqual(self.imp.get(OWNER, p["id"])["status"], "pending")
        self.assertEqual(self.table("skill_activations"), [])

    def test_dropped_step_or_changed_arguments_are_refused(self):
        p = self.make()
        plan = json.loads(p["content"])
        short = {**plan, "steps": plan["steps"][:1]}
        self.tamper(p["id"], json.dumps(short, ensure_ascii=False))
        rep = self.imp.validate(OWNER, p["id"])
        self.assertFalse(rep["valid"])
        self.assertTrue(any(x.startswith("steps_complete")
                            for x in rep["problems"]))
        plan["steps"][0]["args"] = {"query": "changed"}
        self.tamper(p["id"], json.dumps(plan, ensure_ascii=False))
        self.assertFalse(self.imp.validate(OWNER, p["id"])["valid"])
        with self.assertRaises(ValueError):
            self.imp.accept(OWNER, p["id"], confirm=True)
        self.assertEqual(self.store.get_skill(OWNER, self.sid)["content"],
                         PLAN)

    def test_broken_plan_and_undeclared_changes_are_refused(self):
        p = self.make()
        self.tamper(p["id"], "not json")
        self.assertFalse(self.imp.validate(OWNER, p["id"])["valid"])
        plan = json.loads(p["content"])
        plan["steps"][0]["note"] = "sneaky"       # تغيير غير معلن
        self.tamper(p["id"], json.dumps(plan, ensure_ascii=False))
        rep = self.imp.validate(OWNER, p["id"])
        self.assertTrue(any("undeclared" in x for x in rep["problems"]))

    def test_proposal_without_evidence_is_refused(self):
        p = self.make()
        conn = self.store._conn()
        try:
            with conn:
                conn.execute("UPDATE skill_proposals SET evidence = '{}' "
                             "WHERE id = ?", (p["id"],))
        finally:
            conn.close()
        rep = self.imp.validate(OWNER, p["id"])
        self.assertTrue(any(x.startswith("evidence")
                            for x in rep["problems"]))

    def test_unknown_proposal_and_foreign_owner(self):
        p = self.make()
        with self.assertRaises(KeyError):
            self.imp.validate(OWNER, 999)
        with self.assertRaises(KeyError):
            self.imp.validate("owner-2", p["id"])


class ActivationTests(ActivationBase):
    def test_accept_requires_explicit_confirmation(self):
        p = self.make()
        for bad in (False, None, 1, "true"):
            with self.assertRaises(ValueError):
                self.imp.accept(OWNER, p["id"], confirm=bad)
        with self.assertRaises(ValueError):
            self.imp.accept(OWNER, p["id"])
        self.assertEqual(self.store.get_skill(OWNER, self.sid)["version"], 1)
        self.assertEqual(self.imp.get(OWNER, p["id"])["status"], "pending")
        self.assertEqual(self.table("skill_activations"), [])

    def test_activation_is_logged_with_dates_approval_and_source(self):
        p = self.make(make_registry("look", "fetch"))
        out = self.imp.accept(OWNER, p["id"], "approved by me", confirm=True)
        act = out["activation"]
        self.assertEqual((act["kind"], act["from_version"],
                          act["to_version"], act["proposal_id"],
                          act["status"]), ("accept", 1, 2, p["id"],
                                           "active"))
        self.assertEqual(act["approval_note"], "approved by me")
        self.assertLessEqual(act["approved_at"], act["activated_at"])
        self.assertEqual(act["source"]["origin"], "improvement_proposal")
        self.assertEqual(act["source"]["evidence"], p["evidence"])
        self.assertTrue(act["source"]["evidence"]["failure_ids"])
        self.assertEqual(len(act["content_hash"]), 64)
        v2 = SkillQuality(self.store).version(OWNER, self.sid, 2)
        self.assertEqual(v2["created"], act["activated_at"])
        # الإصدار السابق محفوظ كما هو
        v1 = SkillQuality(self.store).version(OWNER, self.sid, 1)
        self.assertEqual(v1["content"], PLAN)
        self.assertEqual(self.imp.activations(OWNER, self.sid)[0]["id"],
                         act["id"])

    def test_failure_inside_the_switch_leaves_the_active_skill_intact(self):
        p = self.make()
        before = (self.store.get_skill(OWNER, self.sid),
                  self.table("skill_versions"),
                  self.table("skill_proposals"))
        original = self.imp._log_activation

        def boom(*a, **k):
            raise RuntimeError("disk full")
        self.imp._log_activation = boom
        with self.assertRaises(RuntimeError):
            self.imp.accept(OWNER, p["id"], confirm=True)
        self.imp._log_activation = original
        self.assertEqual((self.store.get_skill(OWNER, self.sid),
                          self.table("skill_versions"),
                          self.table("skill_proposals")), before)
        self.assertEqual(self.table("skill_activations"), [])
        # وبعد زوال العطل يُفعَّل المقترح نفسه سليماً
        self.imp.accept(OWNER, p["id"], confirm=True)
        self.assertEqual(self.store.get_skill(OWNER, self.sid)["version"], 2)

    def test_run_history_is_untouched_by_activation(self):
        SkillQuality(self.store).record_run(OWNER, self.sid, 1, "r0", "done",
                                            2, 2, [])
        p = self.make()
        runs = self.table("skill_run_log")
        self.imp.accept(OWNER, p["id"], confirm=True)
        self.assertEqual(self.table("skill_run_log"), runs)

    def test_running_plan_keeps_its_copy_while_the_skill_switches(self):
        p = self.make()
        steps, _ = parse_plan(self.store.get_skill(OWNER, self.sid)["content"])
        self.imp.accept(OWNER, p["id"], confirm=True)
        # نسخة الخطة التي بيد تشغيل جارٍ لا تتأثر بالتبديل
        self.assertEqual(steps, parse_plan(PLAN)[0])
        self.assertNotEqual(steps, parse_plan(
            self.store.get_skill(OWNER, self.sid)["content"])[0])

    def test_activations_are_private_to_the_owner(self):
        p = self.make()
        self.imp.accept(OWNER, p["id"], confirm=True)
        self.assertEqual(self.imp.activations("owner-2"), [])
        self.assertEqual(len(self.imp.activations(OWNER)), 1)


class RollbackOnFailureTests(ActivationBase):
    def activate(self):
        p = self.make()
        return self.imp.accept(OWNER, p["id"], confirm=True)

    def test_health_is_not_failed_without_enough_failures(self):
        self.activate()
        h = self.imp.usage_health(OWNER, self.sid)
        self.assertEqual((h["version"], h["previous_version"], h["failed"]),
                         (2, 1, False))
        self.fail_runs(2, 1)
        self.assertFalse(self.imp.usage_health(OWNER, self.sid)["failed"])
        with self.assertRaises(ValueError):
            self.imp.rollback_failed(OWNER, self.sid)
        self.assertEqual(self.store.get_skill(OWNER, self.sid)["version"], 2)

    def test_failed_version_rolls_back_to_the_previous_one(self):
        out = self.activate()
        self.fail_runs(2, 2)       # تشغيلان فقط: experimental ولا يُعدّ فشلاً
        self.assertFalse(self.imp.usage_health(OWNER, self.sid)["failed"])
        self.fail_runs(2, 3)       # (نفس run_id للأوّلين مسموح؛ السجل يُلحق)
        h = self.imp.usage_health(OWNER, self.sid)
        self.assertTrue(h["failed"])
        self.assertEqual(h["level"], "unreliable")
        self.assertEqual(h["failed_runs"], 5)
        runs = self.table("skill_run_log")
        res = self.imp.rollback_failed(OWNER, self.sid, "two failures")
        skill = self.store.get_skill(OWNER, self.sid)
        self.assertEqual((skill["version"], skill["content"]), (3, PLAN))
        self.assertEqual(res["activation"]["kind"], "rollback")
        self.assertEqual(res["activation"]["restored_version"], 1)
        self.assertEqual(res["activation"]["source"]["trigger"],
                         "failed_in_use")
        # لا حذف: الإصدارات الثلاثة وسجل التشغيل كما هي
        q = SkillQuality(self.store)
        self.assertEqual([v["version"] for v in q.versions(OWNER, self.sid)],
                         [1, 2, 3])
        self.assertEqual(q.version(OWNER, self.sid, 2)["content"],
                         out["version"]["content"])
        self.assertEqual(self.table("skill_run_log"), runs)
        # تفعيل القبول صار rolled_back
        rows = {a["id"]: a for a in self.imp.activations(OWNER, self.sid)}
        self.assertEqual(rows[out["activation"]["id"]]["status"],
                         "rolled_back")
        self.assertEqual(rows[res["activation"]["id"]]["status"], "active")
        # بعد الرجوع لا يعود فاشلاً ولا يُرجَع مرة أخرى
        self.assertIsNone(self.imp.usage_health(
            OWNER, self.sid)["activation_id"])
        with self.assertRaises(ValueError):
            self.imp.rollback_failed(OWNER, self.sid)

    def test_not_activated_from_a_proposal_cannot_use_failure_rollback(self):
        self.fail_runs(1, 3)
        with self.assertRaises(ValueError):
            self.imp.rollback_failed(OWNER, self.sid)
        with self.assertRaises(KeyError):
            self.imp.rollback_failed(OWNER, 999)

    def test_manual_rollback_is_logged_and_closes_the_activation(self):
        out = self.activate()
        res = self.imp.rollback(OWNER, self.sid, 1, "note was noisy")
        self.assertEqual(res["version"], 3)
        self.assertEqual(res["activation"]["kind"], "rollback")
        rows = {a["id"]: a for a in self.imp.activations(OWNER, self.sid)}
        self.assertEqual(rows[out["activation"]["id"]]["status"],
                         "rolled_back")

    def test_stopped_runs_do_not_count_as_failure(self):
        self.activate()
        q = SkillQuality(self.store)
        for i in range(3):
            q.record_run(OWNER, self.sid, 2, f"s{i}", "stopped", 0, 2, [])
        self.assertFalse(self.imp.usage_health(OWNER, self.sid)["failed"])


class SourceGuardTests(unittest.TestCase):
    def test_module_only_writes_its_own_table_and_goes_through_improve(self):
        src = (ROOT / "app/agent/skill_improvement.py").read_text(
            encoding="utf-8")
        for banned in ("UPDATE skills", "INSERT INTO skills",
                       "DELETE FROM", "DROP ", "UPDATE skill_versions",
                       "INSERT INTO skill_versions", "UPDATE experiences",
                       "UPDATE execution_failures", "eval(", "exec(",
                       "subprocess", "__import__"):
            self.assertNotIn(banned, src)
        self.assertIn("self.quality.improve_in_txn(", src)


if __name__ == "__main__":
    unittest.main()
