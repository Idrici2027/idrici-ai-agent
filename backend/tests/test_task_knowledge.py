"""اختبارات استخراج معرفة المهام وربطها وتحديثها واسترجاعها وتغذية التعلّم (B100)."""
import asyncio
import inspect
import json
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent import task_knowledge as tk  # noqa: E402
from app.agent.core import AgentExecutor, AgentTask  # noqa: E402
from app.agent.integrations import IntegrationError  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.procedure_library import ProcedureLibrary  # noqa: E402
from app.agent.skill_quality import SkillQuality  # noqa: E402
from app.agent.task_knowledge import TaskKnowledge, derive  # noqa: E402
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"
OTHER = "owner-2"
GOAL = "search support tickets for billing"
SECRET_MARK = "ZZ-PRIVATE-REPLY-7731"
ALL_TABLES = ("task_knowledge", "task_knowledge_sources",
              "task_knowledge_links", "task_knowledge_updates",
              "task_knowledge_usage", "task_knowledge_suggestions")


def plan(*steps):
    return json.dumps({"idrici_skill": 1, "steps": list(steps)})


def step(tool, status="ok", result="ok", **args):
    return {"tool": tool, "args": args, "status": status, "result": result}


_counter = [0]


def mk_task(goal=GOAL, steps=None, status="done", owner=OWNER, skill=None,
            procedures=None, created=None, run_id=None, tid=None):
    _counter[0] += 1
    t = AgentTask(id=tid or f"t{_counter[0]:03d}", goal=goal,
                  status=status, owner_id=owner)
    t.steps = steps if steps is not None else [
        step("ticket_search", query="x"), step("ticket_close", ticket_id="1")]
    t.skill, t.procedures, t.skill_run_id = skill, procedures or [], run_id
    if created is not None:
        t.created = created
    # نصوص لا يجوز أن تصل إلى أي جدول (المحادثة وردّ المساعد)
    t.messages = [{"role": "user", "content": f"history {SECRET_MARK}"}]
    t.reply = f"final answer {SECRET_MARK}"
    return t


class Scripted:
    def __init__(self, *replies):
        self.replies, self.seen = list(replies), []

    async def generate(self, messages, tools=None):
        self.seen.append(list(messages))
        return {"text": self.replies.pop(0), "tool_calls": []}


def call(tool, **args):
    return json.dumps({"tool": tool, "args": args})


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.reg = ToolRegistry()

        async def ticket_search(query: str, limit: int = 5):
            return {"items": limit}

        async def ticket_close(ticket_id: str):
            return {"closed": True}

        async def ticket_fetch(ticket_id: str):
            raise IntegrationError("404 not found", status=404)

        for name, desc, params, level, fn in (
                ("ticket_search", "Search support tickets",
                 {"query": "text", "limit": "n"}, READ, ticket_search),
                ("ticket_close", "Close a ticket", {"ticket_id": "id"},
                 EXECUTE, ticket_close),
                ("ticket_fetch", "Fetch a ticket", {"ticket_id": "id"},
                 READ, ticket_fetch)):
            self.reg.register(Tool(name, desc, params, level, fn))
        self.k = TaskKnowledge(self.store, self.reg,
                               ProcedureLibrary(self.store, self.reg))

    def tearDown(self):
        self.tmp.cleanup()

    def table(self, name):
        conn = self.store._conn()
        try:
            return [tuple(r) for r in conn.execute(
                f"SELECT * FROM {name}").fetchall()]
        finally:
            conn.close()

    def snapshot(self, *names):
        return {n: self.table(n) for n in (names or ALL_TABLES)}

    def item(self, topic, value):
        rows = [i for i in self.k.list(OWNER, limit=100)
                if i["topic"] == topic and i["value"] == value]
        return rows[0] if rows else None

    def add_skill(self, name, *steps, owner=OWNER):
        sk = self.store.add_skill(owner, name, "desc", plan(*steps))
        return sk["id"]

    def s(self, tool, **args):
        return {"tool": tool, "args": args}


class DeriveTests(Base):
    def kinds(self, task):
        return {(i["kind"], i["value"]) for i in derive(task)}

    def test_tool_facts_outcome_and_procedure(self):
        got = self.kinds(mk_task())
        self.assertIn(("tool_fact", "works"), got)
        self.assertIn(("task_outcome", "done"), got)
        self.assertIn(("procedure", "done"), got)
        topics = {i["topic"] for i in derive(mk_task())}
        self.assertIn("tool:ticket_search", topics)
        self.assertIn("tool:ticket_close", topics)

    def test_failure_has_classified_cause_and_reason(self):
        t = mk_task(status="failed", steps=[
            step("ticket_fetch", "failed", "Error: 404 not found")])
        items = derive(t)
        fact = [i for i in items if i["kind"] == "tool_fact"][0]
        self.assertEqual(fact["value"], "fails:not_found")
        self.assertIn("404 not found", fact["statement"])
        self.assertEqual(
            [i for i in items if i["kind"] == "task_outcome"][0]["value"],
            "failed")
        self.assertFalse([i for i in items if i["kind"] == "procedure"])

    def test_procedure_needs_two_ok_steps_and_no_failure(self):
        one = mk_task(steps=[step("ticket_search", query="x")])
        self.assertNotIn("procedure", {i["kind"] for i in derive(one)})
        mixed = mk_task(steps=[step("ticket_search"),
                               step("ticket_fetch", "failed", "Error: x"),
                               step("ticket_close")])
        self.assertNotIn("procedure", {i["kind"] for i in derive(mixed)})
        failed = mk_task(status="failed", steps=[
            step("ticket_search"), step("ticket_close")])
        self.assertNotIn("procedure", {i["kind"] for i in derive(failed)})

    def test_decision_only_for_explicit_user_rejection(self):
        t = mk_task(steps=[
            step("ticket_search"),
            step("ticket_close", "rejected",
                 "The user rejected this action; nothing was executed.")])
        dec = [i for i in derive(t) if i["kind"] == "decision"]
        self.assertEqual([d["topic"] for d in dec],
                         ["decision:tool:ticket_close"])
        expired = mk_task(steps=[
            step("ticket_search"),
            step("ticket_close", "rejected",
                 "The approval window expired; nothing was executed.")])
        self.assertFalse([i for i in derive(expired)
                          if i["kind"] == "decision"])

    def test_nothing_without_finished_task_or_executed_steps(self):
        self.assertEqual(derive(mk_task(status="running")), [])
        self.assertEqual(derive(mk_task(status="awaiting_confirmation")), [])
        self.assertEqual(derive(mk_task(steps=[], status="failed")), [])

    def test_no_fabrication_only_recorded_tools(self):
        t = mk_task()
        tools = {s["tool"] for s in t.steps}
        for i in derive(t):
            if i["kind"] == "tool_fact":
                self.assertIn(i["topic"].split(":", 1)[1], tools)
            self.assertLessEqual(len(i["statement"]), tk.MAX_STATEMENT)

    def test_secrets_and_argument_values_never_in_items(self):
        key = "sk-abcdefghijklmnopqrstuvwxyz0123456789"
        t = mk_task(
            goal=f"search tickets with token={key}",
            status="failed",
            steps=[step("ticket_fetch", "failed",
                        f"Error: 401 unauthorized token={key}",
                        ticket_id="SECRET-ARG-VALUE")])
        dump = json.dumps(derive(t))
        self.assertNotIn(key, dump)
        self.assertNotIn("SECRET-ARG-VALUE", dump)

    def test_secret_looking_goal_makes_no_goal_bound_items(self):
        t = mk_task(goal="password=hunter2hunter2 do it")
        kinds = {i["kind"] for i in derive(t)}
        self.assertNotIn("task_outcome", kinds)
        self.assertNotIn("procedure", kinds)
        self.assertNotIn("hunter2", json.dumps(derive(t)))

    def test_item_cap(self):
        many = [step(f"tool_{n}") for n in range(20)]
        self.assertLessEqual(len(derive(mk_task(steps=many))),
                             tk.MAX_ITEMS_PER_TASK)


class ExtractTests(Base):
    def test_extract_is_extract_only_no_conversation_stored(self):
        out = self.k.extract_task(OWNER, mk_task())
        self.assertEqual(out["status"], "extracted")
        self.assertEqual(out["policy"], "extract_only")
        self.assertFalse(out["stores_full_conversation"])
        dump = json.dumps(self.snapshot(), default=str)
        self.assertNotIn(SECRET_MARK, dump)

    def test_idempotent_per_task(self):
        t = mk_task()
        first = self.k.extract_task(OWNER, t)
        before = self.snapshot()
        again = self.k.extract_task(OWNER, t)
        self.assertEqual(again["status"], "already_extracted")
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(len(again["items"]), len(first["items"]))

    def test_unfinished_task_skipped(self):
        out = self.k.extract_task(OWNER, mk_task(status="running"))
        self.assertEqual((out["status"], out["reason"]),
                         ("skipped", "task_not_finished"))
        self.assertEqual(self.table("task_knowledge"), [])

    def test_source_carries_id_date_status_confidence(self):
        when = time.time() - 5000
        t = mk_task(created=when, tid="task-A")
        self.k.extract_task(OWNER, t)
        it = self.item("tool:ticket_search", "works")
        got = self.k.get(OWNER, it["id"])
        src = got["sources"][0]
        self.assertEqual((src["source"], src["source_id"],
                          src["task_status"]), ("agent_task", "task-A",
                                                "done"))
        self.assertAlmostEqual(src["source_date"], when, places=3)
        self.assertEqual(src["confidence"], 0.7)
        self.assertAlmostEqual(got["last_source_date"], when, places=3)
        self.assertEqual(got["confidence"], 0.7)
        self.assertIn("ok", src["evidence"])

    def test_atomic_when_a_step_breaks(self):
        before = self.snapshot()
        orig = self.k._link

        def boom(*a, **kw):
            raise RuntimeError("disk")
        self.k._link = boom
        with self.assertRaises(RuntimeError):
            self.k.extract_task(OWNER, mk_task())
        self.k._link = orig
        self.assertEqual(self.snapshot(), before)
        self.assertEqual(self.k.extract_task(
            OWNER, mk_task())["status"], "extracted")

    def test_owner_isolation(self):
        self.k.extract_task(OWNER, mk_task())
        self.assertEqual(self.k.list(OTHER), [])
        it = self.k.list(OWNER)[0]
        self.assertIsNone(self.k.get(OTHER, it["id"]))

    def test_existing_data_untouched(self):
        self.store.add("note one", category="note")
        sid = self.add_skill("Close", self.s("ticket_close", ticket_id="1"))
        exp = self.store.add_experience(OWNER, "E", "body")
        snap = {n: self.table(n) for n in ("memories", "skills",
                                           "experiences", "skill_versions")}
        self.k.extract_task(OWNER, mk_task())
        self.assertEqual({n: self.table(n) for n in snap}, snap)
        self.assertTrue(sid and exp)


class LinkTests(Base):
    def links(self, topic, value):
        return self.k.get(OWNER, self.item(topic, value)["id"])["links"]

    def test_task_skill_and_uses_tool_links(self):
        sid = self.add_skill("Search", self.s("ticket_search", query="a"))
        other = self.add_skill("Closer", self.s("ticket_close",
                                                ticket_id="1"))
        skill = {"id": sid, "name": "Search", "version": 1,
                 "steps": [{"tool": "ticket_search"}]}
        self.k.extract_task(OWNER, mk_task(skill=skill, run_id="r1"))
        by = {(l["target_id"], l["basis"]) for l in self.links(
            "tool:ticket_search", "works") if l["target_kind"] == "skill"}
        self.assertIn((sid, "task_skill"), by)
        # الأداة الأخرى ليست في خطة المهارة المعتمدة فلا ربط task_skill بها
        close_links = {(l["target_id"], l["basis"]) for l in self.links(
            "tool:ticket_close", "works")}
        self.assertNotIn((sid, "task_skill"), close_links)
        self.assertIn((other, "uses_tool"), close_links)
        row = self.k.get(OWNER, self.item("tool:ticket_search",
                                          "works")["id"])
        self.assertEqual(row["sources"][0]["skill_id"], sid)
        self.assertEqual(row["sources"][0]["run_id"], "r1")

    def test_no_links_without_evidence(self):
        self.k.extract_task(OWNER, mk_task())
        for it in self.k.list(OWNER):
            self.assertEqual(self.k.get(OWNER, it["id"])["links"], [])

    def test_procedure_links_shown_and_same_tools(self):
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "INSERT INTO procedures (owner_id, fingerprint, title,"
                    " template, conditions, created, updated) VALUES "
                    "(?,?,?,?,?,?,?)",
                    (OWNER, "fp1", "Search then close", "[]",
                     json.dumps({"required_tools": ["ticket_search",
                                                    "ticket_close"]}),
                     1.0, 1.0))
                pid = conn.execute("SELECT id FROM procedures").fetchone()[0]
        finally:
            conn.close()
        self.k.extract_task(OWNER, mk_task(procedures=[{"id": pid}]))
        bases = {l["basis"] for l in self.links("proc:" + tk.goal_signature(
            GOAL) + ":ticket_search > ticket_close", "done")
            if l["target_kind"] == "procedure"}
        self.assertEqual(bases, {"same_tools"})   # أقوى أساس يبقى

    def test_experience_link_from_skill_run(self):
        sid = self.add_skill("Search", self.s("ticket_search", query="a"))
        now = time.time()
        SkillQuality(self.store).record_run(OWNER, sid, 1, "run-9", "done",
                                            1, 1, [])
        exp = self.store.add_experience(
            OWNER, "Skill run: Search",
            f"(skill #{sid}) x Run result: done", category="proposed")
        skill = {"id": sid, "name": "Search", "version": 1,
                 "steps": [{"tool": "ticket_search"}]}
        self.k.extract_task(OWNER, mk_task(
            skill=skill, run_id="run-9",
            steps=[step("ticket_search")], created=now))
        kinds = {(l["target_kind"], l["target_id"]) for l in self.links(
            "tool:ticket_search", "works")}
        self.assertIn(("experience", exp["id"]), kinds)


class UpdateTests(Base):
    def test_same_value_reinforces_and_raises_confidence(self):
        self.k.extract_task(OWNER, mk_task(created=1000.0))
        self.k.extract_task(OWNER, mk_task(created=2000.0))
        n = len(self.k.list(OWNER))
        it = self.item("tool:ticket_search", "works")
        self.assertEqual(it["support"], 2)
        self.assertEqual(it["confidence"], 0.8)
        self.assertEqual((it["first_source_date"], it["last_source_date"]),
                         (1000.0, 2000.0))
        self.k.extract_task(OWNER, mk_task(created=3000.0))
        self.assertEqual(len(self.k.list(OWNER)), n)   # بلا تكرار
        self.assertEqual(self.item("tool:ticket_search",
                                   "works")["confidence"], 0.9)
        kinds = [u["kind"] for u in self.k.get(OWNER, it["id"])["updates"]]
        self.assertEqual(kinds, ["created", "reinforced", "reinforced"])

    def test_confidence_capped(self):
        for n in range(12):
            self.k.extract_task(OWNER, mk_task(created=1000.0 + n))
        self.assertEqual(self.item("tool:ticket_search",
                                   "works")["confidence"], 0.95)

    def conflict_setup(self):
        self.k.extract_task(OWNER, mk_task(
            steps=[step("ticket_fetch")], created=1000.0, tid="old"))
        self.k.extract_task(OWNER, mk_task(
            status="failed", created=2000.0, tid="new",
            steps=[step("ticket_fetch", "failed", "Error: 404 not found")]))
        return (self.item("tool:ticket_fetch", "works"),
                self.item("tool:ticket_fetch", "fails:not_found"))

    def tool_conflict(self):
        """تعارض الأداة (المهمتان تشتركان في الهدف فيتعارض معه أيضاً ناتجه)."""
        return [c for c in self.k.conflicts(OWNER)
                if c["new"]["kind"] == "tool_fact"][0]

    def test_conflict_detected_both_kept_and_flagged(self):
        old, new = self.conflict_setup()
        self.assertEqual((old["status"], new["status"]),
                         ("disputed", "disputed"))
        # الجملة القديمة كما هي (لم تُحذف ولم تُعدَّل)
        self.assertIn("ran successfully", old["statement"])
        cons = self.k.conflicts(OWNER)
        self.assertEqual({c["new"]["kind"] for c in cons},
                         {"tool_fact", "task_outcome"})
        c = self.tool_conflict()
        self.assertEqual((c["reason"], c["resolution"]),
                         ("value_changed", "open"))
        self.assertEqual(c["detail"]["old_value"], "works")
        self.assertEqual(c["detail"]["new_value"], "fails:not_found")
        self.assertEqual(c["detail"]["old_status_before"], "active")
        self.assertEqual(c["old"]["id"], old["id"])
        self.assertEqual(c["new"]["id"], new["id"])
        self.assertEqual(c["detail"]["new_source_date"], 2000.0)

    def test_outcome_conflict_too_and_multi_valued_kinds_do_not(self):
        self.k.extract_task(OWNER, mk_task(created=1000.0))
        self.k.extract_task(OWNER, mk_task(
            status="failed", created=2000.0,
            steps=[step("ticket_search", "failed", "Error: x")]))
        sig = tk.goal_signature(GOAL)
        self.assertEqual(self.item(f"goal:{sig}", "done")["status"],
                         "disputed")
        # تسلسلان ناجحان مختلفان للهدف نفسه ليسا تعارضاً
        self.k.extract_task(OWNER, mk_task(
            steps=[step("ticket_fetch"), step("ticket_close")]))
        procs = [i for i in self.k.list(OWNER, "procedure")]
        self.assertEqual(len(procs), 2)
        self.assertEqual({p["status"] for p in procs}, {"active"})

    def test_nothing_deleted_on_conflict(self):
        self.conflict_setup()
        sizes = {n: len(self.table(n)) for n in ALL_TABLES}
        self.k.extract_task(OWNER, mk_task(
            status="failed", tid="again",
            steps=[step("ticket_fetch", "failed", "Error: 404 not found")]))
        for n in ALL_TABLES:
            self.assertGreaterEqual(len(self.table(n)), sizes[n])

    def test_resolve_keep_new_supersedes_old_without_delete(self):
        old, new = self.conflict_setup()
        cid = self.tool_conflict()["id"]
        out = self.k.resolve(OWNER, cid, "new", "newer is right")
        self.assertFalse(out["deleted"])
        old2 = self.k.get(OWNER, old["id"])
        self.assertEqual(old2["status"], "superseded")
        self.assertEqual(old2["superseded_by"], new["id"])
        self.assertEqual(old2["statement"], old["statement"])
        self.assertEqual(len(old2["sources"]), 1)           # مصادره باقية
        self.assertEqual(self.k.get(OWNER, new["id"])["status"], "active")
        self.assertEqual([c["new"]["kind"] for c in self.k.conflicts(OWNER)],
                         ["task_outcome"])        # الآخر ما زال مفتوحاً
        hist = [c for c in self.k.conflicts(OWNER, open_only=False)
                if c["id"] == cid][0]
        self.assertEqual(hist["resolution"], "kept_new")
        self.assertEqual(hist["note"], "newer is right")

    def test_resolve_keep_old_and_both(self):
        old, new = self.conflict_setup()
        cid = self.tool_conflict()["id"]
        self.k.resolve(OWNER, cid, "old")
        self.assertEqual(self.k.get(OWNER, new["id"])["status"],
                         "superseded")
        self.assertEqual(self.k.get(OWNER, old["id"])["status"], "active")

    def test_resolve_both_returns_both_active(self):
        old, new = self.conflict_setup()
        cid = self.tool_conflict()["id"]
        self.k.resolve(OWNER, cid, "both")
        self.assertEqual({self.k.get(OWNER, i["id"])["status"]
                          for i in (old, new)}, {"active"})

    def test_resolve_errors(self):
        self.conflict_setup()
        cid = self.tool_conflict()["id"]
        with self.assertRaises(ValueError):
            self.k.resolve(OWNER, cid, "maybe")
        with self.assertRaises(KeyError):
            self.k.resolve(OWNER, 9999, "new")
        with self.assertRaises(KeyError):
            self.k.resolve(OTHER, cid, "new")
        self.k.resolve(OWNER, cid, "new")
        with self.assertRaises(ValueError):
            self.k.resolve(OWNER, cid, "old")

    def test_superseded_value_observed_again_reopens_review(self):
        old, new = self.conflict_setup()
        cid = self.tool_conflict()["id"]
        self.k.resolve(OWNER, cid, "new")
        self.k.extract_task(OWNER, mk_task(
            steps=[step("ticket_fetch")], tid="late"))
        again = self.k.get(OWNER, old["id"])
        self.assertEqual(again["status"], "superseded")   # لا انقلاب صامت
        self.assertEqual(again["support"], 2)
        kinds = {c["kind"] for c in self.k.conflicts(OWNER)}
        self.assertIn("reobserved", kinds)


class RetrieveTests(Base):
    def seed(self):
        sid = self.add_skill("Search", self.s("ticket_search", query="a"))
        skill = {"id": sid, "name": "Search", "version": 1,
                 "steps": [{"tool": "ticket_search"}]}
        self.k.extract_task(OWNER, mk_task(
            skill=skill, created=time.time() - 100))
        return sid

    def test_found_with_source_confidence_date_and_links(self):
        sid = self.seed()
        out = self.k.retrieve(OWNER, "search tickets billing")
        self.assertEqual((out["status"], out["executed"]),
                         ("found", False))
        self.assertIn("not guarantees", out["caveat"])
        top = out["knowledge"][0]
        for key in ("confidence", "support", "last_source_date", "sources",
                    "status", "links", "usage"):
            self.assertIn(key, top)
        self.assertEqual(top["sources"][0]["source"], "agent_task")
        self.assertIn(sid, [s["id"] for s in out["skills"]])
        self.assertIn("ticket_search", out["skills"][0]["tools"])

    def test_no_match_is_explicit(self):
        self.seed()
        out = self.k.retrieve(OWNER, "plan holiday itinerary france")
        self.assertEqual((out["status"], out["knowledge"]),
                         ("no_match", []))
        self.assertIn("do not pretend", out["guidance"])
        self.assertEqual(self.k.retrieve(OTHER, GOAL)["status"], "no_match")

    def test_empty_goal_rejected(self):
        with self.assertRaises(ValueError):
            self.k.retrieve(OWNER, "   ")

    def test_read_only(self):
        self.seed()
        before = self.snapshot()
        self.k.retrieve(OWNER, GOAL)
        self.assertEqual(self.snapshot(), before)

    def test_superseded_hidden_disputed_flagged(self):
        t = UpdateTests("test_resolve_keep_new_supersedes_old_without_delete")
        t.tmp, t.store, t.reg, t.k = self.tmp, self.store, self.reg, self.k
        old, new = t.conflict_setup()
        out = self.k.retrieve(OWNER, "ticket fetch")
        flagged = {i["id"]: i for i in out["knowledge"]}
        self.assertTrue(flagged[old["id"]]["disputed"])
        self.assertEqual(flagged[old["id"]]["open_conflicts_with"],
                         [new["id"]])
        self.k.resolve(OWNER, t.tool_conflict()["id"], "new")
        ids = [i["id"] for i in self.k.retrieve(
            OWNER, "ticket fetch")["knowledge"]]
        self.assertNotIn(old["id"], ids)
        self.assertIn(new["id"], ids)

    def test_stale_flag_and_ranking_by_support(self):
        self.k.extract_task(OWNER, mk_task(
            created=time.time() - 200 * 86400))
        stale = self.k.retrieve(OWNER, "ticket search")["knowledge"][0]
        self.assertTrue(stale["stale"])
        for n in range(3):
            self.k.extract_task(OWNER, mk_task(
                steps=[step("ticket_fetch")]))
        top = self.k.retrieve(OWNER, "ticket fetch")["knowledge"][0]
        self.assertGreaterEqual(top["confidence"], 0.9)

    def test_library_procedures_included_and_optional(self):
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "INSERT INTO procedures (owner_id, fingerprint, title,"
                    " template, terms, conditions, created, updated) VALUES"
                    " (?,?,?,?,?,?,?,?)",
                    (OWNER, "fp2", "Search support tickets", "[]",
                     json.dumps(["search", "support", "tickets"]),
                     json.dumps({"required_tools": ["ticket_search"]}),
                     1.0, 1.0))
        finally:
            conn.close()
        self.seed()
        with_lib = self.k.retrieve(OWNER, GOAL)
        self.assertIn("library_match", [v for p in with_lib["procedures"]
                                        for v in p["via"]])
        without = self.k.retrieve(OWNER, GOAL, with_procedures=False)
        self.assertEqual(without["procedures"], [])

    def test_usage_feeds_back_into_ranking_data(self):
        self.seed()
        it = self.k.list(OWNER)[0]
        self.assertEqual(self.k.record_usage(
            OWNER, "x1", [it["id"]], "done"), 1)
        self.assertEqual(self.k.record_usage(
            OWNER, "x1", [it["id"]], "done"), 0)      # مرة لكل مهمة
        self.k.record_usage(OWNER, "x2", [it["id"]], "failed")
        self.assertEqual(self.k.record_usage(
            OWNER, "x3", [it["id"]], "running"), 0)
        u = self.k.get(OWNER, it["id"])["usage"]
        self.assertEqual((u["shown"], u["done"], u["failed"]), (2, 1, 1))


class SuggestionTests(Base):
    def seed_procedure(self, n=2):
        for i in range(n):
            self.k.extract_task(OWNER, mk_task(created=1000.0 + i))

    def test_no_suggestion_below_support(self):
        self.seed_procedure(1)
        out = self.k.suggest(OWNER)
        self.assertEqual(out["created"], [])
        self.assertFalse(out["activated"])

    def test_new_skill_suggested_inactive_with_evidence(self):
        self.seed_procedure(2)
        out = self.k.suggest(OWNER)
        sug = [s for s in out["suggestions"] if s["kind"] == "new_skill"][0]
        self.assertEqual((sug["status"], sug["active"]),
                         ("pending", False))
        ev = sug["evidence"]
        self.assertEqual(ev["support"], 2)
        self.assertEqual(ev["tools"], ["ticket_search", "ticket_close"])
        self.assertEqual(len(ev["task_ids"]), 2)
        self.assertIn("goal_example", ev)
        self.assertEqual(self.table("skills"), [])       # لا مهارة أُنشئت

    def test_table_forbids_active_suggestions(self):
        self.seed_procedure(2)
        self.k.suggest(OWNER)
        conn = self.store._conn()
        try:
            with self.assertRaises(Exception):
                conn.execute("UPDATE task_knowledge_suggestions SET "
                             "active = 1")
        finally:
            conn.close()

    def test_covered_by_existing_skill_not_suggested(self):
        self.add_skill("Both", self.s("ticket_search", query="a"),
                       self.s("ticket_close", ticket_id="1"))
        self.seed_procedure(2)
        out = self.k.suggest(OWNER)
        self.assertEqual(out["created"], [])
        self.assertIn("covered_by_existing_skill",
                      [s["reason"] for s in out["skipped"]])

    def test_repeat_suggest_does_not_duplicate_and_refreshes_pending(self):
        self.seed_procedure(2)
        self.k.suggest(OWNER)
        self.k.extract_task(OWNER, mk_task(created=3000.0))
        out = self.k.suggest(OWNER)
        self.assertEqual(out["created"], [])
        self.assertEqual(len(self.table("task_knowledge_suggestions")), 1)
        self.assertEqual(out["suggestions"][0]["evidence"]["support"], 3)

    def test_improve_skill_from_repeated_tool_failures(self):
        sid = self.add_skill("Fetcher", self.s("ticket_fetch",
                                               ticket_id="1"))
        skill = {"id": sid, "name": "Fetcher", "version": 1,
                 "steps": [{"tool": "ticket_fetch"}]}
        SkillQuality(self.store).record_run(
            OWNER, sid, 1, "r-1", "failed", 0, 1,
            [{"step": 1, "tool": "ticket_fetch", "kind": "tool_error",
              "reason": "404"}])
        for n in range(2):
            self.k.extract_task(OWNER, mk_task(
                status="failed", skill=skill, created=1000.0 + n,
                steps=[step("ticket_fetch", "failed",
                            "Error: 404 not found")]))
        out = self.k.suggest(OWNER)
        sug = [s for s in out["suggestions"]
               if s["kind"] == "improve_skill"][0]
        self.assertEqual(sug["target_skill_id"], sid)
        self.assertEqual(sug["evidence"]["cause"], "not_found")
        self.assertEqual(sug["evidence"]["support"], 2)
        self.assertEqual(sug["evidence"]["observed_runs"]["runs"], 1)
        # المهارة لم تتغير
        self.assertEqual(self.store.get_skill(OWNER, sid)["version"], 1)

    def test_approve_requires_confirm_and_activates_nothing(self):
        self.seed_procedure(2)
        sid = self.k.suggest(OWNER)["created"][0]
        for bad in (False, None, "yes", 1):
            with self.assertRaises(ValueError):
                self.k.approve(OWNER, sid, confirm=bad)
        skills_before = self.table("skills")
        out = self.k.approve(OWNER, sid, "ok", confirm=True)
        self.assertEqual((out["status"], out["activated"], out["active"]),
                         ("approved", False, False))
        self.assertEqual(self.table("skills"), skills_before)
        self.assertEqual(self.table("skill_drafts"), [])
        with self.assertRaises(ValueError):
            self.k.approve(OWNER, sid, confirm=True)     # قرار مكرر
        with self.assertRaises(KeyError):
            self.k.approve(OTHER, sid, confirm=True)

    def test_approve_to_draft_creates_inactive_draft_only(self):
        self.seed_procedure(2)
        sid = self.k.suggest(OWNER)["created"][0]
        out = self.k.approve(OWNER, sid, confirm=True, to_draft=True)
        self.assertFalse(out["activated"])
        self.assertEqual(self.table("skills"), [])       # لا مهارة
        drafts = self.table("skill_drafts")
        self.assertEqual(len(drafts), len(out["handoff"]["draft_ids"]))
        for d in self.store._conn().execute(
                "SELECT status FROM skill_drafts").fetchall():
            self.assertEqual(d["status"], "draft")

    def test_reject_blocks_resuggestion(self):
        self.seed_procedure(2)
        sid = self.k.suggest(OWNER)["created"][0]
        out = self.k.reject(OWNER, sid, "not useful")
        self.assertEqual(out["status"], "rejected")
        self.k.extract_task(OWNER, mk_task(created=3000.0))
        again = self.k.suggest(OWNER)
        self.assertEqual(again["created"], [])
        self.assertEqual(again["existing"][0]["status"], "rejected")
        with self.assertRaises(ValueError):
            self.k.reject(OWNER, sid)

    def test_improve_to_draft_not_allowed(self):
        sid = self.add_skill("Fetcher", self.s("ticket_fetch",
                                               ticket_id="1"))
        skill = {"id": sid, "name": "Fetcher", "version": 1,
                 "steps": [{"tool": "ticket_fetch"}]}
        for n in range(2):
            self.k.extract_task(OWNER, mk_task(
                status="failed", skill=skill, created=1000.0 + n,
                steps=[step("ticket_fetch", "failed", "Error: 404 not found"
                            )]))
        imp = [s for s in self.k.suggest(OWNER)["suggestions"]
               if s["kind"] == "improve_skill"][0]
        with self.assertRaises(ValueError):
            self.k.approve(OWNER, imp["id"], confirm=True, to_draft=True)


class ExecutorTests(Base):
    def run_task(self, provider, goal=GOAL, knowledge="default"):
        kn = self.k if knowledge == "default" else knowledge
        return asyncio.run(AgentExecutor(
            provider, self.reg, None, None, None, None, kn
        ).start(goal, owner_id=OWNER))

    def test_finished_task_is_extracted_and_conversation_not_stored(self):
        prov = Scripted(call("ticket_search", query="billing"),
                        json.dumps({"final": f"all good {SECRET_MARK}"}))
        task = self.run_task(prov)
        self.assertEqual(task.status, "done")
        topics = {i["topic"] for i in self.k.list(OWNER)}
        self.assertIn("tool:ticket_search", topics)
        self.assertNotIn(SECRET_MARK, json.dumps(self.snapshot(),
                                                 default=str))

    def test_knowledge_shown_to_planner_then_usage_recorded(self):
        self.k.extract_task(OWNER, mk_task(created=time.time() - 50))
        prov = Scripted(json.dumps({"final": "done"}))
        task = self.run_task(prov)
        sys_msgs = " ".join(m["content"] for m in prov.seen[0]
                            if m["role"] == "system")
        self.assertIn("RECORDED KNOWLEDGE", sys_msgs)
        self.assertIn("guarantee", sys_msgs)
        self.assertTrue(task.public()["knowledge"]["items"])
        ids = [i["id"] for i in task.knowledge["items"]]
        for i in ids:
            self.assertEqual(self.k.get(OWNER, i)["usage"]["shown"], 1)

    def test_no_knowledge_leaves_prompt_unchanged(self):
        prov = Scripted(json.dumps({"final": "ok"}))
        task = self.run_task(prov, goal="plan holiday france")
        sys_msgs = " ".join(m["content"] for m in prov.seen[0]
                            if m["role"] == "system")
        self.assertNotIn("RECORDED KNOWLEDGE", sys_msgs)
        self.assertEqual(task.knowledge, {})

    def test_without_knowledge_object_behaviour_unchanged(self):
        prov = Scripted(call("ticket_search", query="x"),
                        json.dumps({"final": "ok"}))
        task = self.run_task(prov, knowledge=None)
        self.assertEqual((task.status, task.knowledge), ("done", {}))
        self.assertEqual(self.table("task_knowledge"), [])

    def test_broken_knowledge_never_stops_the_task(self):
        class Broken:
            def retrieve(self, *a, **k):
                raise RuntimeError("x")

            def extract_task(self, *a, **k):
                raise RuntimeError("x")

            def record_usage(self, *a, **k):
                raise RuntimeError("x")
        prov = Scripted(call("ticket_search", query="x"),
                        json.dumps({"final": "ok"}))
        self.assertEqual(self.run_task(prov, knowledge=Broken()).status,
                         "done")

    def test_extracted_after_confirmation_not_before(self):
        prov = Scripted(call("ticket_close", ticket_id="9"),
                        json.dumps({"final": "closed"}))
        ex = AgentExecutor(prov, self.reg, None, None, None, None, self.k)
        task = asyncio.run(ex.start("close ticket nine", owner_id=OWNER))
        self.assertEqual(task.status, "awaiting_confirmation")
        self.assertEqual(self.table("task_knowledge"), [])
        asyncio.run(ex.confirm(task.id, True))
        self.assertEqual(task.status, "done")
        self.assertIn("tool:ticket_close",
                      {i["topic"] for i in self.k.list(OWNER)})

    def test_user_rejection_becomes_decision_knowledge(self):
        prov = Scripted(call("ticket_close", ticket_id="9"),
                        json.dumps({"final": "ok, not closing"}))
        ex = AgentExecutor(prov, self.reg, None, None, None, None, self.k)
        task = asyncio.run(ex.start("close ticket nine", owner_id=OWNER))
        asyncio.run(ex.confirm(task.id, False))
        self.assertIn("decision:tool:ticket_close",
                      {i["topic"] for i in self.k.list(OWNER)})

    def test_approvals_still_required_with_knowledge(self):
        self.k.extract_task(OWNER, mk_task(created=time.time() - 50))
        prov = Scripted(call("ticket_close", ticket_id="9"))
        task = self.run_task(prov, goal="close support tickets billing")
        self.assertEqual(task.status, "awaiting_confirmation")
        self.assertIsNotNone(task.pending)


class GuardTests(Base):
    def test_module_never_deletes_or_creates_skills(self):
        src = inspect.getsource(tk)
        self.assertNotIn("DELETE FROM", src.upper())
        self.assertNotIn("add_skill(", src)
        self.assertNotIn("INSERT INTO skills", src)
        self.assertNotIn("UPDATE task_knowledge SET statement", src)

    def test_all_new_tables_created_idempotently(self):
        for _ in range(2):
            MemoryStore(Path(self.tmp.name) / "t.db")
        for n in ALL_TABLES:
            self.table(n)


if __name__ == "__main__":
    unittest.main()
