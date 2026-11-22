"""اختبارات مكتبة الإجراءات: استخراج الأنماط وتعميمها واسترجاعها واستخدامها (B97)."""
import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.core import AgentExecutor  # noqa: E402
from app.agent.integrations import IntegrationError  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.procedure_library import (CAVEAT, ProcedureLibrary,  # noqa: E402
                                         generalize)
from app.agent.skill_quality import SkillQuality  # noqa: E402
from app.agent.skill_runner import SkillRunner  # noqa: E402
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"


def plan(*steps):
    return json.dumps({"idrici_skill": 1, "steps": list(steps)})


def look(q):
    return {"tool": "look", "args": {"query": q}}


def fetch(q, n=3):
    return {"tool": "fetch", "args": {"query": q, "limit": n}}


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.reg = ToolRegistry()

        async def look_(query: str):
            return {"found": query}

        async def fetch_(query: str, limit: int = 5):
            return {"items": limit}

        async def boom(query: str):
            raise IntegrationError("boom", status=404)

        async def deploy(service_id: str):
            return {"ok": True}

        for name, params, level, fn in (
                ("look", {"query": "t"}, READ, look_),
                ("fetch", {"query": "t", "limit": "n"}, READ, fetch_),
                ("boom", {"query": "t"}, READ, boom),
                ("deploy", {"service_id": "id"}, EXECUTE, deploy)):
            self.reg.register(Tool(name, "d", params, level, fn))
        self.runner = SkillRunner(self.reg, self.store)
        self.lib = ProcedureLibrary(self.store, self.reg)
        self.q = SkillQuality(self.store)

    def tearDown(self):
        self.tmp.cleanup()

    def skill(self, name, content, desc="d"):
        return self.store.add_skill(OWNER, name, desc, content)

    def run_skill(self, sk):
        return asyncio.run(self.runner.start(OWNER, sk))

    def table(self, name):
        conn = self.store._conn()
        try:
            return [tuple(r) for r in conn.execute(
                f"SELECT * FROM {name}").fetchall()]
        finally:
            conn.close()

    def make(self, name="Find repo issues", desc="search and list issues"):
        sk = self.skill(name, plan(look("alpha"), fetch("alpha", 3)), desc)
        self.run_skill(sk)
        self.lib.extract(OWNER)
        return self.lib.list(OWNER)[0]


class GeneralizeTests(unittest.TestCase):
    def test_values_become_inputs_and_are_never_stored(self):
        g = generalize([look("secret-ish-alpha"), fetch("secret-ish-alpha", 42)])
        blob = json.dumps(g)
        self.assertNotIn("alpha", blob)
        self.assertNotIn("42", blob.replace('"step": 42', ""))
        names = {i["name"]: i for i in g["inputs"]}
        self.assertEqual(set(names), {"query", "limit"})
        self.assertEqual(len(names["query"]["used_in"]), 2)  # قيمة واحدة = مدخل
        self.assertEqual(names["limit"]["type"], "number")
        self.assertEqual(g["dependencies"]["steps"][1]["after"], [1])
        self.assertEqual(g["conditions"]["required_tools"], ["look", "fetch"])
        self.assertEqual(g["outputs"][-1]["role"], "final")

    def test_same_shape_same_fingerprint_across_tasks(self):
        a = generalize([look("one"), fetch("one", 1)])
        b = generalize([look("two"), fetch("two", 9)])
        c = generalize([look("one"), fetch("other", 1)])  # ترابط مختلف
        self.assertEqual(a["fingerprint"], b["fingerprint"])
        self.assertNotEqual(a["fingerprint"], c["fingerprint"])

    def test_bool_stays_const_and_bad_shapes_rejected(self):
        g = generalize([{"tool": "t", "args": {"flag": True, "q": "x"}}])
        self.assertEqual(g["template"][0]["args"]["flag"], {"const": True})
        self.assertIsNone(generalize([{"tool": "t", "args": {"q": [1]}}]))
        self.assertIsNone(generalize([{"tool": "t", "extra": 1}]))

    def test_secret_like_note_is_dropped_and_masked(self):
        g = generalize([
            {"tool": "t", "args": {}, "note": "use my password hunter2"},
            {"tool": "u", "args": {}, "note": "check first"}])
        self.assertEqual(g["template"][0]["note"], "")
        self.assertEqual(g["template"][1]["note"], "check first")


class ExtractionTests(Base):
    def test_successful_runs_become_one_general_procedure(self):
        a = self.skill("Find repo issues", plan(look("alpha"), fetch("alpha")),
                       "search and list issues")
        b = self.skill("Find ticket list", plan(look("beta"), fetch("beta", 7)),
                       "ticket search")
        self.run_skill(a), self.run_skill(b)
        out = self.lib.extract(OWNER)
        self.assertEqual(len(out["created"]), 1)
        self.assertEqual(out["linked"], 1)
        procs = self.lib.list(OWNER)
        self.assertEqual(len(procs), 1)
        src = self.lib.sources(OWNER, procs[0]["id"])
        self.assertEqual({s["skill_id"] for s in src}, {a["id"], b["id"]})
        self.assertTrue(all(s["experience_id"] for s in src))   # ربط بالتجارب
        self.assertTrue(all(s["experience_exists"] for s in src))
        self.assertEqual({p["id"] for p in self.lib.for_skill(
            OWNER, a["id"])}, {procs[0]["id"]})

    def test_extract_is_idempotent_and_touches_nothing_else(self):
        self.make()
        before = (self.table("skills"), self.table("experiences"),
                  self.table("skill_run_log"), self.table("skill_versions"))
        again = self.lib.extract(OWNER)
        self.assertEqual((again["created"], again["linked"],
                          again["runs_seen"]), ([], 0, 0))
        self.assertEqual(before, (self.table("skills"),
                                  self.table("experiences"),
                                  self.table("skill_run_log"),
                                  self.table("skill_versions")))

    def test_failed_run_is_evidence_but_creates_no_pattern(self):
        bad = self.skill("Bad flow", plan(look("a"), {
            "tool": "boom", "args": {"query": "a"}}))
        self.run_skill(bad)
        out = self.lib.extract(OWNER)
        self.assertEqual(out["created"], [])
        self.assertEqual(out["skipped"], {"failed_run_without_pattern": 1})
        self.assertEqual(self.lib.list(OWNER), [])

    def test_failure_of_an_existing_pattern_lowers_its_record(self):
        proc = self.make()
        twin = self.skill("Twin", plan(look("z"), fetch("z", 1)))
        self.q.record_run(OWNER, twin["id"], 1, "rf", "failed", 1, 2, [])
        self.lib.extract(OWNER)
        rec = self.lib.get(OWNER, proc["id"])["record"]
        self.assertEqual((rec["successes"], rec["failures"]), (1, 1))
        self.assertFalse(rec["guarantee"])

    def test_single_step_and_stopped_runs_skipped(self):
        one = self.skill("One", plan(look("a")))
        self.run_skill(one)
        two = self.skill("Two", plan(look("a"), fetch("a")))
        self.q.record_run(OWNER, two["id"], 1, "rs", "stopped", 1, 2, [])
        out = self.lib.extract(OWNER)
        self.assertEqual(out["skipped"], {"too_few_steps": 1})
        self.assertEqual(out["runs_seen"], 1)   # الموقوف لا يُقرأ أصلاً

    def test_text_skill_is_not_a_procedure(self):
        t = self.skill("Words", "just advice")
        self.q.record_run(OWNER, t["id"], 1, "rt", "done", 0, 0, [])
        self.assertEqual(self.lib.extract(OWNER)["skipped"],
                         {"no_executable_plan": 1})

    def test_no_secrets_stored_anywhere(self):
        key = "ghp_" + "a" * 36
        # المخزن يرفض الأسرار اليوم، لكن مهارة قديمة قد تحملها: تُدرج مباشرة
        content = plan({"tool": "look", "args": {"query": key},
                        "note": "token is " + key}, fetch(key, 5))
        conn = self.store._conn()
        with conn:
            sid = conn.execute(
                "INSERT INTO skills (owner_id, name, norm_name, description,"
                " content, created, updated) VALUES (?,?,?,?,?,1,1)",
                (OWNER, "Legacy flow", "legacy flow", "d", content)).lastrowid
        conn.close()
        self.q.record_run(OWNER, sid, 1, "rk", "done", 2, 2, [])
        self.lib.extract(OWNER)
        dump = json.dumps([self.table("procedures"),
                           self.table("procedure_sources")])
        self.assertNotIn(key, dump)
        self.assertNotIn("aaaa", dump)
        self.assertEqual(len(self.table("procedures")), 1)   # النمط أُنشئ دونها

    def test_originals_survive_and_references_stay(self):
        # B128A1: الحذف النهائي للمهارة يحذف مشتقاتها، ومنها مصادر النمط والنمط
        # الذي لم يبقَ له مصدر؛ أما التجربة الأصلية فمستقلة وتبقى كما هي.
        proc = self.make()
        sk = self.store.list_skills(OWNER)[0]
        exp = self.store.list_experiences(OWNER)
        self.store.delete_skill(OWNER, sk["id"])
        self.assertIsNone(self.lib.get(OWNER, proc["id"]))
        self.assertEqual(self.table("procedure_sources"), [])
        self.assertEqual(self.table("procedures"), [])
        self.assertEqual(self.store.list_experiences(OWNER), exp)

    def test_extraction_uses_the_version_that_actually_ran(self):
        sk = self.skill("Evolving", plan(look("a"), fetch("a")))
        self.run_skill(sk)                              # الإصدار 1
        self.q.improve(OWNER, sk["id"], plan(look("a")), "shorter")
        self.lib.extract(OWNER)
        self.assertEqual(len(self.lib.list(OWNER)[0]["template"]), 2)

    def test_other_owner_sees_nothing(self):
        self.make()
        self.assertEqual(self.lib.list("owner-2"), [])
        self.assertEqual(self.lib.retrieve("owner-2", "search issues")
                         ["status"], "no_match")


class RetrievalTests(Base):
    def test_finds_by_goal_with_caveat_and_no_guarantee(self):
        proc = self.make()
        out = self.lib.retrieve(OWNER, "search the issues list")
        self.assertEqual(out["status"], "found")
        self.assertFalse(out["executed"])
        p = out["procedures"][0]
        self.assertEqual(p["id"], proc["id"])
        self.assertEqual(p["caveat"], CAVEAT)
        self.assertFalse(p["track_record"]["guarantee"])
        self.assertLess(p["track_record"]["smoothed_rate"], 1.0)
        self.assertEqual([i["name"] for i in p["inputs"]],
                         ["query", "limit"])
        self.assertEqual(p["steps"][0]["args"], {"query": "{query}"})

    def test_no_match_is_stated_plainly(self):
        self.make()
        out = self.lib.retrieve(OWNER, "bake a chocolate cake")
        self.assertEqual((out["status"], out["procedures"]),
                         ("no_match", []))
        with self.assertRaises(ValueError):
            self.lib.retrieve(OWNER, "   ")

    def test_missing_tool_rejects_the_procedure(self):
        self.make()
        out = self.lib.retrieve(OWNER, "search issues",
                                available_tools=["look"])
        self.assertEqual(out["status"], "no_match")
        self.assertIn("fetch", out["rejected"][0]["reason"])

    def test_unreliable_record_rejects(self):
        proc = self.make()
        for i in range(3):
            tw = self.skill(f"Tw{i}", plan(look("z"), fetch("z", i + 1)))
            self.q.record_run(OWNER, tw["id"], 1, f"x{i}", "failed", 1, 2, [])
        self.lib.extract(OWNER)
        out = self.lib.retrieve(OWNER, "search issues")
        self.assertEqual(out["status"], "no_match")
        self.assertIn("Unreliable", out["rejected"][0]["reason"])
        self.assertEqual(out["rejected"][0]["id"], proc["id"])

    def test_archive_excludes_and_restore_returns_nothing_deleted(self):
        proc = self.make()
        self.lib.set_status(OWNER, proc["id"], "archived")
        self.assertEqual(self.lib.retrieve(OWNER, "search issues")["status"],
                         "no_match")
        self.assertEqual(len(self.lib.list(OWNER)), 1)
        self.lib.set_status(OWNER, proc["id"], "active")
        self.assertEqual(self.lib.retrieve(OWNER, "search issues")["status"],
                         "found")
        with self.assertRaises(KeyError):
            self.lib.set_status(OWNER, 999, "archived")

    def test_better_record_and_context_rank_higher(self):
        self.make()
        other = self.skill("Search issues deploy",
                           plan(look("a"), {"tool": "deploy", "args": {
                               "service_id": "s1"}}), "search issues")
        self.q.record_run(OWNER, other["id"], 1, "ro", "done", 2, 2, [])
        self.lib.extract(OWNER)
        out = self.lib.retrieve(OWNER, "search issues")
        ids = [p["id"] for p in out["procedures"]]
        self.assertEqual(len(ids), 2)
        dep = next(p for p in out["procedures"]
                   if any(s["tool"] == "deploy" for s in p["steps"]))
        self.assertEqual(dep["requirements"]["approval_steps"], [2])
        ctx = self.lib.retrieve(OWNER, "search issues",
                                context="deploy service")
        self.assertEqual(ctx["procedures"][0]["id"], dep["id"])


class ComposeTests(Base):
    def test_compose_checks_and_does_not_run(self):
        proc = self.make()
        calls = []
        orig = self.reg.get("look").handler

        async def spy(query: str):
            calls.append(query)
            return await orig(query)
        self.reg.get("look").handler = spy
        out = self.lib.compose(OWNER, proc["id"],
                               {"query": "gamma", "limit": 9})
        self.assertEqual(calls, [])
        self.assertFalse(out["executed"])
        self.assertEqual(out["plan"]["steps"][1]["args"],
                         {"query": "gamma", "limit": 9})
        self.assertEqual(out["approval_steps"], [])
        # الخطة المركّبة قابلة للتشغيل بالمشغّل الحالي بعد حفظها مهارة
        sk = self.skill("Composed", out["plan_json"])
        self.assertEqual(self.run_skill(sk).status, "done")

    def test_execute_steps_are_flagged_for_approval(self):
        other = self.skill("Flow deploy", plan(look("a"), {
            "tool": "deploy", "args": {"service_id": "s1"}}))
        self.q.record_run(OWNER, other["id"], 1, "rd", "done", 2, 2, [])
        self.lib.extract(OWNER)
        pid = self.lib.list(OWNER)[0]["id"]
        out = self.lib.compose(OWNER, pid, {"query": "q", "service_id": "x"})
        self.assertEqual(out["approval_steps"], [2])

    def test_rejects_bad_bindings(self):
        proc = self.make()
        for bad, text in (
                ({"query": "x"}, "missing input 'limit'"),
                ({"query": "x", "limit": 1, "extra": 1}, "unknown input"),
                ({"query": "x", "limit": "1"}, "must be a number"),
                ({"query": "", "limit": 1}, "non-empty"),
                ({"query": "token ghp_" + "b" * 36, "limit": 1}, "secret")):
            with self.assertRaises(ValueError) as cm:
                self.lib.compose(OWNER, proc["id"], bad)
            self.assertIn(text, str(cm.exception))
        with self.assertRaises(KeyError):
            self.lib.compose(OWNER, 999, {})

    def test_archived_or_unavailable_tools_refused(self):
        proc = self.make()
        good = {"query": "x", "limit": 1}
        reg = ToolRegistry()
        reg.register(self.reg.get("look"))
        with self.assertRaises(ValueError):
            ProcedureLibrary(self.store, reg).compose(OWNER, proc["id"], good)
        with self.assertRaises(ValueError):
            ProcedureLibrary(self.store).compose(OWNER, proc["id"], good)
        self.lib.set_status(OWNER, proc["id"], "archived")
        with self.assertRaises(ValueError):
            self.lib.compose(OWNER, proc["id"], good)


class FakeProvider:
    def __init__(self, replies):
        self.replies, self.seen = list(replies), []

    async def generate(self, messages):
        self.seen.append(messages)
        return {"text": self.replies.pop(0)}


class PlannerIntegrationTests(Base):
    def start(self, replies, lib="default"):
        prov = FakeProvider(replies)
        ex = AgentExecutor(prov, self.reg, procedures=(
            self.lib if lib == "default" else lib))
        task = asyncio.run(ex.start("search the issues list",
                                    owner_id=OWNER))
        return prov, task

    def test_planner_gets_procedures_as_suggestion_only(self):
        self.make()
        prov, task = self.start(['{"final": "ok"}'])
        sys_text = "\n".join(m["content"] for m in prov.seen[0]
                             if m["role"] == "system")
        self.assertIn("REUSABLE PROCEDURES", sys_text)
        self.assertIn("NOT a guarantee", sys_text)
        self.assertIn("look(query={query})", sys_text)
        self.assertEqual(len(task.procedures), 1)
        self.assertEqual(task.public()["procedures"][0]["caveat"], CAVEAT)
        self.assertEqual(task.steps, [])           # لم يُنفَّذ شيء تلقائياً

    def test_execute_tools_still_wait_for_approval(self):
        other = self.skill("Search issues deploy", plan(look("a"), {
            "tool": "deploy", "args": {"service_id": "s1"}}), "search issues")
        self.q.record_run(OWNER, other["id"], 1, "ro", "done", 2, 2, [])
        self.lib.extract(OWNER)
        prov, task = self.start([
            '{"tool": "deploy", "args": {"service_id": "s9"}}'])
        self.assertEqual(task.status, "awaiting_confirmation")
        self.assertEqual(task.steps, [])
        self.assertIn("[needs user approval]", "\n".join(
            m["content"] for m in prov.seen[0]))

    def test_without_library_or_on_error_behaviour_is_unchanged(self):
        self.make()
        _, plain = self.start(['{"final": "ok"}'], lib=None)
        self.assertEqual((plain.procedures, plain.status), ([], "done"))

        class Broken:
            def retrieve(self, *a, **k):
                raise RuntimeError("down")
        _, safe = self.start(['{"final": "ok"}'], lib=Broken())
        self.assertEqual((safe.procedures, safe.status), ([], "done"))


if __name__ == "__main__":
    unittest.main()
