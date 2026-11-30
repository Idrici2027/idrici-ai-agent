"""اختبارات اكتشاف نقص المهارات ومسودات المهارات الجديدة ودورة تطويرها (B99)."""
import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.composite_planner import CompositePlanner  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_drafts import SkillDrafts  # noqa: E402
from app.agent.skill_quality import SkillQuality  # noqa: E402
from app.agent.skill_runner import SkillRunner  # noqa: E402
from app.agent.skill_selector import SkillSelector  # noqa: E402
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"
GOAL = "search support tickets"


def plan(*steps):
    return json.dumps({"idrici_skill": 1, "steps": list(steps)})


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.calls = []
        self.reg = ToolRegistry()

        async def ticket_search(query: str, limit: int = 5):
            self.calls.append(("ticket_search", query))
            return {"items": limit}

        async def ticket_close(ticket_id: str):
            self.calls.append(("ticket_close", ticket_id))
            return {"closed": True}

        for name, desc, params, level, fn in (
                ("ticket_search", "Search support tickets",
                 {"query": "text", "limit": "n"}, READ, ticket_search),
                ("ticket_close", "Close a ticket",
                 {"ticket_id": "id"}, EXECUTE, ticket_close)):
            self.reg.register(Tool(name, desc, params, level, fn))
        self.d = SkillDrafts(self.store, self.reg)
        self.q = SkillQuality(self.store)

    def tearDown(self):
        self.tmp.cleanup()

    def table(self, name):
        conn = self.store._conn()
        try:
            return [tuple(r) for r in conn.execute(
                f"SELECT * FROM {name}").fetchall()]
        finally:
            conn.close()

    def draft(self, goal=GOAL):
        out = self.d.propose(OWNER, goal)
        self.assertTrue(out["drafts"], out)
        return out["drafts"][0]

    def ready(self, goal=GOAL, bind=None):
        d = self.draft(goal)
        self.assertTrue(self.d.validate(OWNER, d["id"])["valid"])
        self.assertTrue(self.d.test(OWNER, d["id"],
                                    bind or {"query": "open"})["ok"])
        return d["id"]


class DiscoveryTests(Base):
    def test_missing_capability_with_registered_tools(self):
        r = self.d.discover(OWNER, GOAL)
        s = r["subtasks"][0]
        self.assertEqual((s["coverage"], s["needs_development"]),
                         ("missing", True))
        self.assertEqual(s["capabilities"][0]["tool"], "ticket_search")
        self.assertFalse(r["executed"])
        self.assertEqual(r["claims"], "registered_tools_only")
        self.assertEqual(self.table("skill_drafts"), [])    # قراءة فقط

    def test_no_tool_means_blocked_and_never_claimed(self):
        r = self.d.discover(OWNER, "translate document french")
        s = r["subtasks"][0]
        self.assertEqual(s["coverage"], "blocked")
        self.assertEqual(s["unmet"][0]["kind"], "no_capability")
        self.assertEqual(s["capabilities"], [])
        self.assertTrue(s["unmet"][0]["blocking"])
        out = self.d.propose(OWNER, "translate document french")
        self.assertEqual((out["drafts"], out["skipped"][0]["reason"]),
                         ([], "blocked"))

    def test_existing_executable_skill_is_reused_not_duplicated(self):
        sk = self.store.add_skill(OWNER, "Search support tickets", "tickets",
                                  plan({"tool": "ticket_search",
                                        "args": {"query": "x"}}))
        s = self.d.discover(OWNER, GOAL)["subtasks"][0]
        self.assertEqual(s["coverage"], "covered")
        self.assertFalse(s["needs_development"])
        self.assertEqual(s["reuse"]["skills"][0]["id"], sk["id"])
        out = self.d.propose(OWNER, GOAL)
        self.assertEqual((out["drafts"], out["skipped"][0]["reason"]),
                         ([], "covered"))

    def test_unreliable_skill_should_be_improved_not_duplicated(self):
        sk = self.store.add_skill(OWNER, "Search support tickets", "tickets",
                                  plan({"tool": "ticket_search",
                                        "args": {"query": "x"}}))
        for i in range(4):
            self.q.record_run(OWNER, sk["id"], 1, f"r{i}", "failed", 0, 1, [])
        s = self.d.discover(OWNER, GOAL)["subtasks"][0]
        self.assertEqual(s["coverage"], "improve_existing")
        self.assertEqual(self.d.propose(OWNER, GOAL)["drafts"], [])

    def test_text_only_skill_is_partial_and_developable(self):
        self.store.add_skill(OWNER, "Search support tickets", "tickets",
                             "Ask the user which queue to look in.")
        s = self.d.discover(OWNER, GOAL)["subtasks"][0]
        self.assertEqual((s["coverage"], s["needs_development"]),
                         ("partial", True))
        self.assertEqual(len(self.d.propose(OWNER, GOAL)["drafts"]), 1)

    def test_skill_needing_a_missing_tool_is_blocked(self):
        self.store.add_skill(OWNER, "Archive old invoices", "invoices",
                             plan({"tool": "invoice_archive",
                                   "args": {"query": "x"}}))
        s = self.d.discover(OWNER, "archive old invoices")["subtasks"][0]
        self.assertEqual(s["coverage"], "blocked")
        self.assertEqual(s["unmet"][0]["kind"], "missing_tool")

    def test_compound_task_is_split_and_bad_input_refused(self):
        r = self.d.discover(OWNER, "search support tickets then close ticket")
        self.assertEqual([s["coverage"] for s in r["subtasks"]],
                         ["missing", "missing"])
        with self.assertRaises(ValueError):
            self.d.discover(OWNER, "  ")
        with self.assertRaises(ValueError):
            self.d.discover(OWNER)
        with self.assertRaises(ValueError):
            self.d.discover(OWNER, GOAL, plan_id=1)
        with self.assertRaises(KeyError):
            self.d.discover(OWNER, plan_id=999)


class ProposalTests(Base):
    def test_draft_defines_goal_inputs_outputs_steps_conditions(self):
        d = self.draft()
        df = d["definition"]
        self.assertEqual((d["status"], d["revision"], d["stage"]),
                         ("draft", 1, "needs_validation"))
        self.assertEqual(d["purpose"], GOAL)
        self.assertEqual([s["tool"] for s in df["steps"]], ["ticket_search"])
        self.assertEqual(df["steps"][0]["args"],
                         {"query": {"input": "query", "type": "text"}})
        self.assertEqual([i["name"] for i in df["inputs"]], ["query"])
        self.assertEqual(df["outputs"][0]["role"], "final")
        self.assertEqual(df["conditions"]["required_tools"],
                         ["ticket_search"])
        self.assertEqual(df["generated_from"]["method"],
                         "rule_based_tool_match")
        self.assertEqual(d["origin_kind"], "task")
        self.assertEqual(d["origin_task"], GOAL)
        self.assertEqual(d["events"][-1]["kind"], "created")

    def test_draft_is_inactive_and_invisible_to_selection(self):
        before = self.table("skills")
        self.draft()
        self.assertEqual(self.table("skills"), before)
        sel = SkillSelector(self.store, self.reg).select(OWNER, GOAL)
        self.assertEqual(sel["status"], "no_match")

    def test_only_registered_tools_and_real_params_are_used(self):
        d = self.draft()
        for st in d["definition"]["steps"]:
            tool = self.reg.get(st["tool"])
            self.assertIsNotNone(tool)
            self.assertTrue(set(st["args"]) <= set(tool.params))

    def test_execute_tool_draft_lists_approval_step(self):
        d = self.draft("close ticket")
        self.assertEqual(d["definition"]["conditions"]["approval_steps"], [1])
        v = self.d.validate(OWNER, d["id"])
        self.assertEqual(v["permissions"]["approval_steps"], [1])
        self.assertEqual(v["permissions"]["levels"], {"ticket_close": EXECUTE})

    def test_idempotent_and_rejected_not_reproposed(self):
        a = self.draft()
        again = self.d.propose(OWNER, GOAL)["drafts"][0]
        self.assertEqual((again["id"], again["created"]), (a["id"], False))
        self.assertEqual(len(self.table("skill_drafts")), 1)
        self.d.reject(OWNER, a["id"], "not needed")
        out = self.d.propose(OWNER, GOAL)
        self.assertEqual(out["drafts"], [])
        self.assertEqual(out["skipped"][0]["reason"], "previously_rejected")

    def test_linked_to_composite_plan_that_revealed_the_need(self):
        runner = SkillRunner(self.reg, self.store)
        cp = CompositePlanner(self.store, runner)
        p = cp.plan(OWNER, "search support tickets then bake cake")
        self.assertTrue(p["problems"])
        out = self.d.propose(OWNER, plan_id=p["id"])
        kinds = {x["index"]: x["coverage"] for x in out["gaps"]["subtasks"]}
        self.assertEqual(kinds, {0: "missing", 1: "blocked"})
        d = out["drafts"][0]
        self.assertEqual((d["origin_kind"], d["origin_ref"],
                          d["origin_subtask"]), ("composite_plan", p["id"], 0))
        self.assertEqual([x["id"] for x in self.d.list(OWNER, plan_id=p["id"])],
                         [d["id"]])
        self.assertEqual(cp.get(OWNER, p["id"])["status"], "draft")  # لم تتغيّر


class ValidationTests(Base):
    def test_fresh_draft_validates_and_records_requirements(self):
        d = self.draft()
        v = self.d.validate(OWNER, d["id"])
        self.assertTrue(v["valid"])
        self.assertEqual(v["unmet"], [])
        got = self.d.get(OWNER, d["id"])
        self.assertEqual((got["stage"], got["validated_revision"]),
                         ("needs_test", 1))

    def test_unavailable_tool_is_recorded_and_blocks(self):
        d = self.draft()
        r = self.d.revise(OWNER, d["id"], steps=[
            {"tool": "teleporter", "args": {"x": {"input": "x"}}}])
        v = self.d.validate(OWNER, r["id"])
        self.assertFalse(v["valid"])
        self.assertIn("missing_tool", [u["kind"] for u in v["unmet"]])
        got = self.d.get(OWNER, d["id"])
        self.assertTrue(got["requirements"][0]["blocking"])
        self.assertIsNone(got["validated_revision"])

    def test_invalid_arguments_and_name_conflict(self):
        d = self.draft()
        self.store.add_skill(OWNER, d["name"], "x", "old text")
        v = self.d.validate(OWNER, d["id"])
        self.assertIn("name_conflict", [u["kind"] for u in v["unmet"]])
        r = self.d.revise(OWNER, d["id"], name="Ticket lookup", steps=[
            {"tool": "ticket_search", "args": {"bogus": {"input": "b"}}}])
        v = self.d.validate(OWNER, r["id"])
        self.assertIn("invalid_arguments", [u["kind"] for u in v["unmet"]])

    def test_similar_existing_skill_is_a_warning_not_a_blocker(self):
        d = self.draft()
        self.store.add_skill(OWNER, "Search support tickets", "x", plan(
            {"tool": "ticket_search", "args": {"query": "z"}}))
        r = self.d.revise(OWNER, d["id"], name="Ticket finder")
        v = self.d.validate(OWNER, r["id"])
        self.assertTrue(v["valid"])
        warn = [u for u in v["unmet"] if u["kind"] == "similar_existing"]
        self.assertTrue(warn and not warn[0]["blocking"])

    def test_secret_text_is_refused(self):
        d = self.draft()
        with self.assertRaises(ValueError):
            self.d.revise(OWNER, d["id"], description="token ghp_" + "a" * 36)
        with self.assertRaises(ValueError):
            self.d.revise(OWNER, d["id"], steps=[
                {"tool": "ticket_search", "args": {
                    "query": {"const": "ghp_" + "b" * 36}}}])


class ReviewAndTestTests(Base):
    def test_dry_run_calls_no_tool_and_records_trace(self):
        d = self.draft("close ticket")
        r = self.d.test(OWNER, d["id"], {"ticket_id": "T-1"})
        self.assertTrue(r["ok"])
        self.assertFalse(r["executed"])
        self.assertEqual(r["trace"][0]["needs_approval"], True)
        self.assertFalse(r["trace"][0]["would_execute"])
        self.assertEqual(r["trace"][0]["args"], ["ticket_id"])
        self.assertEqual(self.calls, [])
        self.assertIn("not implied", r["caveat"])

    def test_failed_dry_run_is_recorded_without_exception(self):
        d = self.draft()
        r = self.d.test(OWNER, d["id"], {})
        self.assertFalse(r["ok"])
        self.assertIn("missing input 'query'", r["problems"][0])
        r = self.d.test(OWNER, d["id"], {"query": "ghp_" + "c" * 36})
        self.assertFalse(r["ok"])
        got = self.d.get(OWNER, d["id"])
        self.assertIsNone(got["tested_revision"])
        self.assertEqual([e["ok"] for e in got["events"]
                          if e["kind"] == "tested"], [0, 0])

    def test_revise_keeps_history_and_invalidates_checks(self):
        d = self.draft()
        self.d.validate(OWNER, d["id"])
        self.d.test(OWNER, d["id"], {"query": "x"})
        r = self.d.revise(OWNER, d["id"], name="Ticket finder",
                          purpose="find tickets quickly")
        self.assertEqual((r["revision"], r["stage"]), (2, "needs_validation"))
        ev = [e for e in r["events"] if e["kind"] == "revised"][0]
        self.assertEqual(ev["detail"]["previous"]["name"], d["name"])
        self.assertEqual(ev["detail"]["previous"]["definition"],
                         d["definition"])
        self.assertEqual(sorted(ev["detail"]["changed"]),
                         ["name", "purpose"])
        with self.assertRaises(ValueError):
            self.d.revise(OWNER, d["id"], name="Ticket finder")   # لا تغيير
        with self.assertRaises(ValueError):
            self.d.revise(OWNER, d["id"], steps=[{"tool": "t", "bad": 1}])

    def test_comment_is_logged_and_sanitised(self):
        d = self.draft()
        got = self.d.comment(OWNER, d["id"], "use key ghp_" + "d" * 36 + " ok")
        text = [e for e in got["events"] if e["kind"] == "commented"
                ][0]["detail"]["text"]
        self.assertNotIn("ddd", text)
        with self.assertRaises(ValueError):
            self.d.comment(OWNER, d["id"], "  ")


class DecisionTests(Base):
    def test_accept_needs_explicit_confirmation_validation_and_test(self):
        d = self.draft()
        for flag in (False, None, "true", 1):
            with self.assertRaises(ValueError):
                self.d.accept(OWNER, d["id"], {"query": "q"}, confirm=flag)
        with self.assertRaises(ValueError) as cm:
            self.d.accept(OWNER, d["id"], {"query": "q"}, confirm=True)
        self.assertIn("Validate", str(cm.exception))
        self.d.validate(OWNER, d["id"])
        with self.assertRaises(ValueError) as cm:
            self.d.accept(OWNER, d["id"], {"query": "q"}, confirm=True)
        self.assertIn("dry-run", str(cm.exception))
        self.assertEqual(self.table("skills"), [])           # لا مهارة بعد

    def test_accept_creates_a_skill_that_runs_with_usual_rules(self):
        sid = self.ready(bind={"query": "open"})
        out = self.d.accept(OWNER, sid, {"query": "open"}, confirm=True,
                            note="looks right")
        self.assertEqual((out["status"], out["stage"]),
                         ("accepted", "accepted"))
        sk = self.store.get_skill(OWNER, out["skill_id"])
        self.assertEqual(sk["version"], out["skill_version"])
        steps = json.loads(sk["content"])["steps"]
        self.assertEqual(steps, [{"tool": "ticket_search",
                                  "args": {"query": "open"}}])
        self.assertIn(f"draft #{sid}", sk["description"])
        sel = SkillSelector(self.store, self.reg).select(OWNER, GOAL)
        self.assertEqual(sel["selected"]["id"], sk["id"])
        run = asyncio.run(SkillRunner(self.reg, self.store).start(OWNER, sk))
        self.assertEqual(run.status, "done")
        self.assertEqual(self.calls, [("ticket_search", "open")])
        with self.assertRaises(ValueError):
            self.d.accept(OWNER, sid, {"query": "open"}, confirm=True)
        with self.assertRaises(ValueError):
            self.d.revise(OWNER, sid, name="other name")

    def test_accepted_execute_skill_still_waits_for_user(self):
        sid = self.ready("close ticket", {"ticket_id": "T-9"})
        out = self.d.accept(OWNER, sid, {"ticket_id": "T-9"}, confirm=True)
        sk = self.store.get_skill(OWNER, out["skill_id"])
        run = asyncio.run(SkillRunner(self.reg, self.store).start(OWNER, sk))
        self.assertEqual(run.status, "awaiting_confirmation")
        self.assertEqual(self.calls, [])

    def test_changed_draft_must_be_revalidated_before_accept(self):
        sid = self.ready()
        self.d.revise(OWNER, sid, name="Ticket finder")
        with self.assertRaises(ValueError):
            self.d.accept(OWNER, sid, {"query": "q"}, confirm=True)
        self.d.validate(OWNER, sid)
        self.d.test(OWNER, sid, {"query": "q"})
        out = self.d.accept(OWNER, sid, {"query": "q"}, confirm=True)
        self.assertEqual(self.store.get_skill(OWNER, out["skill_id"])["name"],
                         "Ticket finder")

    def test_tool_removed_after_validation_blocks_accept(self):
        sid = self.ready()
        self.reg._tools.pop("ticket_search")
        with self.assertRaises(ValueError) as cm:
            self.d.accept(OWNER, sid, {"query": "q"}, confirm=True)
        self.assertIn("missing_tool", str(cm.exception))
        self.assertEqual(self.table("skills"), [])

    def test_existing_skill_is_never_overwritten(self):
        sid = self.ready()
        d = self.d.get(OWNER, sid)
        self.store.add_skill(OWNER, d["name"], "mine", "my own text")
        with self.assertRaises(ValueError) as cm:
            self.d.accept(OWNER, sid, {"query": "q"}, confirm=True)
        self.assertIn("name_conflict", str(cm.exception))
        sk = self.store.list_skills(OWNER)[0]
        self.assertEqual(self.store.get_skill(OWNER, sk["id"])["content"],
                         "my own text")
        self.assertEqual(self.store.get_skill(OWNER, sk["id"])["version"], 1)

    def test_reject_keeps_record_and_closes_the_draft(self):
        d = self.draft()
        out = self.d.reject(OWNER, d["id"], "duplicate of tool X")
        self.assertEqual((out["status"], out["decision_note"]),
                         ("rejected", "duplicate of tool X"))
        self.assertEqual(out["events"][0]["kind"], "rejected")
        for fn in (lambda: self.d.validate(OWNER, d["id"]),
                   lambda: self.d.test(OWNER, d["id"], {"query": "x"}),
                   lambda: self.d.reject(OWNER, d["id"]),
                   lambda: self.d.accept(OWNER, d["id"], {}, confirm=True)):
            with self.assertRaises(ValueError):
                fn()
        self.assertEqual(self.table("skills"), [])
        self.assertEqual(len(self.d.list(OWNER, "rejected")), 1)

    def test_other_owner_sees_nothing(self):
        d = self.draft()
        self.assertIsNone(self.d.get("owner-2", d["id"]))
        self.assertEqual(self.d.list("owner-2"), [])
        with self.assertRaises(KeyError):
            self.d.validate("owner-2", d["id"])
        with self.assertRaises(KeyError):
            self.d.accept("owner-2", d["id"], {}, confirm=True)


if __name__ == "__main__":
    unittest.main()
