"""اختبارات هندسة السياق: البناء والاسترجاع والترتيب والتحديث والتغذية (B104).

تُشغَّل بـ unittest (لا تحتاج pytest ولا FastAPI):
    cd backend && python3 -m unittest tests.test_context_engine -v
"""
import asyncio
import json
import os
import sqlite3
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent import context_engine as ce  # noqa: E402
from app.agent.context_engine import ContextEngine, render_prompt  # noqa: E402
from app.agent.core import AgentExecutor, AgentTask  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.project_goals import ProjectGoals  # noqa: E402
from app.agent.task_knowledge import TaskKnowledge  # noqa: E402
from app.agent.tools import ToolRegistry  # noqa: E402

OWNER = "owner-1"
OTHER = "owner-2"
CHAT_MARK = "ZZ-CHAT-LINE-5521"
REPLY_MARK = "ZZ-ASSISTANT-REPLY-8842"
DAY = 86400.0


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.path = Path(self.tmp.name) / "t.db"
        self.store = MemoryStore(self.path)
        self.pg = ProjectGoals(self.store)
        self.tk = TaskKnowledge(self.store)
        self.eng = ContextEngine(self.store, self.pg, self.tk)
        self._env = mock.patch.dict(os.environ, {}, clear=False)
        self._env.start()
        os.environ.pop("IDRICI_CONTEXT_MAX_CHARS", None)

    def tearDown(self):
        self._env.stop()
        self.tmp.cleanup()

    def sql(self, query, *args):
        conn = self.store._conn()
        try:
            with conn:
                return conn.execute(query, args).lastrowid
        finally:
            conn.close()

    def rows(self, query, *args):
        conn = self.store._conn()
        try:
            return [dict(r) for r in conn.execute(query, args).fetchall()]
        finally:
            conn.close()

    def goal(self, title="نشر تقرير المبيعات الشهري",
             result="تقرير مبيعات منشور ومراجَع", **kw):
        return self.pg.create_goal(OWNER, title, result, **kw)

    def refs(self, ctx):
        return ({i["ref"] for i in ctx["items"]}
                | {i["ref"] for i in ctx["decisions"]}
                | {i["ref"] for i in ctx["constraints"]})

    def age(self, table, row_id, days):
        self.sql(f"UPDATE {table} SET updated = ? WHERE id = ?",
                 time.time() - days * DAY, row_id)


def finished_task(goal="search support tickets for billing", tid="ctx-t1",
                  status="done"):
    t = AgentTask(id=tid, goal=goal, status=status, owner_id=OWNER)
    t.steps = [
        {"tool": "ticket_search", "args": {"query": "x"}, "status": "ok",
         "result": "ok"},
        {"tool": "ticket_close", "args": {"ticket_id": "1"}, "status": "ok",
         "result": "ok"}]
    t.messages = [{"role": "user", "content": f"history {CHAT_MARK}"}]
    t.reply = f"final answer {REPLY_MARK}"
    return t


class TestBuildState(Base):
    def test_empty_database_gives_no_context_and_no_invention(self):
        fed = self.eng.feed(OWNER, "أي مهمة جديدة")
        self.assertTrue(fed["empty"])
        self.assertIsNone(fed["prompt"])
        ctx = fed["context"]
        self.assertEqual((ctx["items"], ctx["decisions"],
                          ctx["constraints"]), ([], [], []))
        self.assertIsNone(ctx["project"])
        self.assertFalse(ctx["stores_full_conversation"])
        self.assertEqual(ctx["policy"], "extract_only")

    def test_explicit_goal_state_in_context(self):
        g = self.goal(conditions=["مراجعة مدير المبيعات"])
        self.pg.breakdown(OWNER, g["id"], [
            {"title": "جمع", "tasks": [{"key": "a", "title": "جمع الأرقام"}]}])
        ctx = self.eng.build(OWNER, "", g["id"])
        p = ctx["project"]
        self.assertEqual(p["goal_id"], g["id"])
        self.assertEqual(p["next_step"]["action"], "start")
        self.assertEqual(p["progress"]["total"], 1)
        self.assertEqual(ctx["goal_source"], "explicit")
        self.assertTrue(any("done condition" in c["text"]
                            for c in ctx["constraints"]))
        prompt = render_prompt(ctx)
        self.assertIn("Project #", prompt)
        self.assertIn("Next step", prompt)

    def test_unknown_goal_raises_key_error(self):
        with self.assertRaises(KeyError):
            self.eng.build(OWNER, "x", 9999)

    def test_focus_goal_used_only_when_related(self):
        g = self.goal()
        related = self.eng.build(OWNER, "تقرير المبيعات الشهري")
        self.assertEqual(related["goal_id"], g["id"])
        self.assertEqual(related["goal_source"], "focus")
        unrelated = self.eng.build(OWNER, "وصفة كعك بالشوكولاتة")
        self.assertIsNone(unrelated["project"])
        by_empty_text = self.eng.build(OWNER, "")
        self.assertEqual(by_empty_text["goal_id"], g["id"])

    def test_decisions_with_superseded_flag_and_blocked_constraint(self):
        g = self.goal()
        self.pg.breakdown(OWNER, g["id"], [
            {"title": "م", "tasks": [{"key": "a", "title": "مهمة أ"}]}])
        d1 = self.pg.record_progress(OWNER, g["id"], "decision",
                                     "نستعمل صيغة PDF")
        self.pg.record_progress(OWNER, g["id"], "decision", "نستعمل DOCX",
                                data={"supersedes": d1["event_id"]})
        tid = self.pg.get(OWNER, g["id"])["phases"][0]["tasks"][0]["id"]
        self.pg.update_task(OWNER, tid, "blocked", "ينتظر بيانات الفرع")
        ctx = self.eng.build(OWNER, "", g["id"])
        by_ref = {d["ref"]: d for d in ctx["decisions"]}
        self.assertIn("superseded", by_ref[
            f"goal_event:{d1['event_id']}"]["tags"])
        self.assertEqual(len(ctx["decisions"]), 2)
        self.assertTrue(any("ينتظر بيانات الفرع" in c["text"]
                            for c in ctx["constraints"]))
        prompt = render_prompt(ctx)
        self.assertIn("superseded by a later decision", prompt)

    def test_constraint_memory_becomes_constraint_not_record(self):
        self.store.add("لا نرسل تقرير المبيعات خارج الشركة", "constraint")
        self.store.add("تقرير المبيعات يُرسل أسبوعياً", "note")
        ctx = self.eng.build(OWNER, "تقرير المبيعات")
        self.assertTrue(any(c["ref"].startswith("memory:")
                            for c in ctx["constraints"]))
        self.assertFalse(any(i["text"].startswith("لا نرسل")
                             for i in ctx["items"]))


class TestRetrieveAndRank(Base):
    def test_relevant_kinds_retrieved_and_irrelevant_excluded(self):
        self.store.add("تقرير المبيعات الشهري يُراجع كل أحد")
        self.store.add("وصفة الكعك تحتاج بيضاً وسكراً")
        self.store.add_experience(OWNER, "نشر تقرير المبيعات",
                                  "تقرير المبيعات نُشر بنجاح",
                                  "verified", "نجح النشر")
        self.store.add_skill(OWNER, "نشر تقرير المبيعات",
                             "ينشر تقرير المبيعات الشهري", "خطوات")
        ctx = self.eng.build(OWNER, "نشر تقرير المبيعات الشهري")
        kinds = {i["kind"] for i in ctx["items"]}
        self.assertTrue({"memory", "experience", "skill"} <= kinds)
        self.assertFalse(any("الكعك" in i["text"] for i in ctx["items"]))
        for i in ctx["items"]:
            self.assertGreaterEqual(i["relevance"], ce.MIN_RELEVANCE)

    def test_no_match_returns_nothing(self):
        self.store.add("معلومة عن البستنة")
        ctx = self.eng.build(OWNER, "تحليل ميزانية الشركة")
        self.assertEqual(ctx["items"], [])
        self.assertGreaterEqual(ctx["below_relevance"], 0)

    def test_verified_experience_outranks_proposed_at_equal_relevance(self):
        a = self.store.add_experience(OWNER, "إرسال التقرير الدوري",
                                      "إرسال التقرير الدوري بالبريد",
                                      "proposed", "غير مؤكد")
        b = self.store.add_experience(OWNER, "إرسال الفاتورة الدورية",
                                      "إرسال الفاتورة الدورية بالبريد",
                                      "verified", "تم التأكد")
        ctx = self.eng.build(OWNER, "إرسال الدورية بالبريد")
        order = [i["ref"] for i in ctx["items"]]
        self.assertLess(order.index(f"experience:{b['id']}"),
                        order.index(f"experience:{a['id']}"))

    def test_recent_outranks_old_at_equal_relevance(self):
        old = self.store.add("مراجعة جدول الصيانة الأسبوعي للمعدات")
        new = self.store.add("مراجعة جدول الصيانة الشهري للمعدات الثقيلة")
        self.age("memories", old["id"], 200)
        ctx = self.eng.build(OWNER, "مراجعة جدول الصيانة للمعدات")
        order = [i["ref"] for i in ctx["items"]]
        self.assertLess(order.index(f"memory:{new['id']}"),
                        order.index(f"memory:{old['id']}"))

    def test_duplicates_merged_with_provenance_and_sources_kept(self):
        m = self.store.add("يجب نشر تقرير المبيعات كل شهر")
        e = self.store.add_experience(OWNER, "يجب نشر تقرير المبيعات كل شهر",
                                      "x", "useful", "")
        before = (len(self.store.list()),
                  len(self.store.list_experiences(OWNER)))
        ctx = self.eng.build(OWNER, "نشر تقرير المبيعات كل شهر")
        texts = [i["text"] for i in ctx["items"]
                 if "تقرير المبيعات" in i["text"]]
        self.assertEqual(len(texts), 1)
        kept = ctx["items"][0]
        self.assertTrue(kept["also_in"])
        self.assertTrue(any(o["reason"] == "duplicate"
                            for o in ctx["omitted"]))
        self.assertEqual(before, (len(self.store.list()),
                                  len(self.store.list_experiences(OWNER))))
        self.assertIn(kept["ref"], {f"memory:{m['id']}",
                                    f"experience:{e['id']}"})

    def test_rank_is_deterministic_and_formula_declared(self):
        item = ce._item("memory", "memory:1", "نص", 1.0, 1.0, 1.0, 1.0, "m")
        self.assertAlmostEqual(item["score"], 1.0)
        self.assertAlmostEqual(
            ce.W_REL + ce.W_REC + ce.W_CONF + ce.W_PRIO, 1.0)
        a = ce._item("memory", "memory:2", "alpha beta", 0.5, 0.5, 0.5, 0.5,
                     "m")
        b = ce._item("memory", "memory:3", "gamma delta", 0.5, 0.5, 0.5,
                     0.5, "m")
        k1, _ = ContextEngine.rank([a, b])
        k2, _ = ContextEngine.rank([b, a])
        self.assertEqual([i["ref"] for i in k1], [i["ref"] for i in k2])

    def test_kind_cap_enforced(self):
        for n in range(6):
            self.store.add(f"ملاحظة رقم {n} عن تجهيز تقرير الأرباح الفصلي "
                           f"قسم{'ابجدهوز'[n]}")
        ctx = self.eng.build(OWNER, "تجهيز تقرير الأرباح الفصلي")
        mems = [i for i in ctx["items"] if i["kind"] == "memory"]
        self.assertLessEqual(len(mems), ce.KIND_CAPS["memory"])

    def test_other_owner_data_never_included(self):
        self.store.add_experience(OTHER, "تقرير المبيعات سري",
                                  "تقرير المبيعات الخاص بالآخر", "verified",
                                  "x")
        self.store.add_skill(OTHER, "نشر تقرير المبيعات", "وصف", "c")
        other_goal = self.pg.create_goal(OTHER, "تقرير المبيعات الآخر", "ن")
        ctx = self.eng.build(OWNER, "تقرير المبيعات")
        self.assertEqual([i for i in ctx["items"]
                          if i["kind"] in ("experience", "skill")], [])
        self.assertIsNone(ctx["project"])
        with self.assertRaises(KeyError):
            self.eng.build(OWNER, "", other_goal["id"])

    def test_secret_like_values_never_enter_context(self):
        # المتجر يرفض الأسرار عند الحفظ؛ نكتب مباشرة في الجداول لاختبار
        # دفاع السياق نفسه (صفوف قديمة سبقت الحماية).
        now = time.time()
        self.sql("INSERT INTO memories (content, norm, category, created,"
                 " updated) VALUES (?,?,?,?,?)",
                 "تقرير الشهر sk-" + "A1b2C3d4E5f6G7h8I9j0K1l2M3n4",
                 "x1", "note", now, now)
        self.sql("INSERT INTO experiences (owner_id, title, content, "
                 "category, outcome, created, updated) VALUES "
                 "(?,?,?,?,?,?,?)", OWNER, "نشر تقرير",
                 "مفتاح gsk_" + "a1B2c3D4e5F6g7H8i9J0k1L2", "verified", "",
                 now, now)
        ctx = self.eng.build(OWNER, "تقرير نشر الشهر")
        dump = json.dumps(ctx, ensure_ascii=False)
        self.assertNotIn("gsk_a1B2", dump)
        self.assertNotIn("sk-A1b2", dump)
        self.assertEqual(ctx["items"], [])

    def test_knowledge_and_related_records_included_once(self):
        report = self.tk.extract_task(OWNER, finished_task())
        self.assertEqual(report["status"], "extracted")
        ctx = self.eng.build(OWNER, "search support tickets for billing")
        self.assertTrue(any(i["kind"] == "knowledge" for i in ctx["items"]))
        refs = [i["ref"] for i in ctx["items"]]
        self.assertEqual(len(refs), len(set(refs)))

    def test_exclude_refs_prevents_repeating_what_is_already_shown(self):
        self.tk.extract_task(OWNER, finished_task())
        first = self.eng.build(OWNER, "search support tickets for billing",
                               save=False)
        shown = [i["ref"] for i in first["items"]]
        self.assertTrue(shown)
        again = self.eng.build(OWNER, "search support tickets for billing",
                               exclude_refs=shown, save=False)
        self.assertFalse(set(shown) & {i["ref"] for i in again["items"]})
        self.assertTrue(any(o["reason"] == "already_shown"
                            for o in again["omitted"]))


class TestBudget(Base):
    def test_prompt_never_exceeds_limit_and_cuts_whole_lines(self):
        g = self.goal()
        for n in range(15):
            self.pg.record_progress(OWNER, g["id"], "decision",
                                   f"قرار رقم {n} " + "تفصيل " * 25)
        for n in range(6):
            self.store.add(f"تقرير المبيعات الشهري ملاحظة {n} " + "نص " * 40)
        ctx = self.eng.build(OWNER, "تقرير المبيعات الشهري", g["id"],
                             max_chars=ce.MIN_CHARS)
        prompt = render_prompt(ctx)
        self.assertLessEqual(len(prompt), ce.MIN_CHARS)
        self.assertEqual(ctx["budget"]["used_chars"], len(prompt))
        for line in prompt.splitlines():
            self.assertFalse(line.endswith("…") and line.startswith("- ")
                             and len(line) < 20)
        self.assertTrue(ctx["omitted"])

    def test_dropped_decisions_remain_referenced_and_in_goal_log(self):
        g = self.goal()
        ids = [self.pg.record_progress(OWNER, g["id"], "decision",
                                       f"قرار {n} " + "شرح " * 30
                                       )["event_id"] for n in range(14)]
        ctx = self.eng.build(OWNER, "", g["id"], max_chars=ce.MIN_CHARS)
        refs = {f"goal_event:{i}" for i in ids}
        accounted = ({d["ref"] for d in ctx["decisions"]}
                     | {o["ref"] for o in ctx["omitted"]})
        self.assertTrue(refs <= accounted)
        logged = {e["id"] for e in self.pg.events(OWNER, g["id"],
                                                  "decision", 200)}
        self.assertTrue(set(ids) <= logged)

    def test_low_score_items_dropped_before_decisions(self):
        g = self.goal()
        d = self.pg.record_progress(OWNER, g["id"], "decision",
                                    "قرار مهم محفوظ")["event_id"]
        for n in range(3):
            self.store.add(f"تقرير المبيعات الشهري سجل {n} " + "نص " * 45)
        ctx = self.eng.build(OWNER, "تقرير المبيعات الشهري", g["id"],
                             max_chars=ce.MIN_CHARS)
        self.assertIn(f"goal_event:{d}", {x["ref"] for x in ctx["decisions"]})

    def test_env_limit_clamped_and_invalid_ignored(self):
        for raw, want in (("1000", 1000), ("10", ce.MIN_CHARS),
                          ("999999", ce.MAX_CHARS), ("abc",
                                                     ce.DEFAULT_MAX_CHARS),
                          ("", ce.DEFAULT_MAX_CHARS)):
            with mock.patch.dict(os.environ,
                                 {"IDRICI_CONTEXT_MAX_CHARS": raw}):
                self.assertEqual(ce.max_chars_from_env(), want)
        self.assertEqual(ce.max_chars_from_env(), ce.DEFAULT_MAX_CHARS)

    def test_text_items_are_bounded(self):
        self.store.add("تقرير المبيعات " + "طويل " * 300)
        ctx = self.eng.build(OWNER, "تقرير المبيعات")
        for i in ctx["items"]:
            self.assertLessEqual(len(i["text"]), ce.MAX_ITEM_CHARS)


class TestPersistenceAndRestore(Base):
    def test_snapshot_survives_restart_without_recomputing(self):
        g = self.goal()
        self.pg.record_progress(OWNER, g["id"], "decision", "قرار ثابت")
        self.store.add("تقرير المبيعات الشهري يُراجع")
        first = self.eng.feed(OWNER, "تقرير المبيعات", g["id"])
        self.assertEqual(first["source"], "built")
        # «إعادة تشغيل»: متجر ومحرك جديدان على الملف نفسه.
        store2 = MemoryStore(self.path)
        eng2 = ContextEngine(store2, ProjectGoals(store2),
                             TaskKnowledge(store2))
        with mock.patch.object(ContextEngine, "retrieve",
                               side_effect=AssertionError("recomputed")):
            again = eng2.feed(OWNER, "تقرير المبيعات", g["id"])
        self.assertEqual(again["source"], "restored")
        self.assertEqual(again["prompt"], first["prompt"])
        self.assertEqual(again["revision"], first["revision"])

    def test_restore_reports_stale_but_does_not_rebuild(self):
        g = self.goal()
        self.eng.feed(OWNER, "تقرير المبيعات", g["id"])
        self.assertFalse(self.eng.restore(OWNER, g["id"])["stale"])
        self.store.add("ذاكرة جديدة عن تقرير المبيعات")
        saved = self.eng.restore(OWNER, g["id"])
        self.assertTrue(saved["stale"])
        self.assertEqual(saved["source"], "restored")
        self.assertIsNone(self.eng.restore(OWNER, 12345))

    def test_feed_refreshes_when_sources_or_query_change(self):
        g = self.goal()
        a = self.eng.feed(OWNER, "تقرير المبيعات", g["id"])
        self.store.add("تقرير المبيعات يحتاج مراجعة قبل النشر")
        b = self.eng.feed(OWNER, "تقرير المبيعات", g["id"])
        self.assertEqual(b["source"], "built")
        self.assertGreater(b["revision"], a["revision"])
        c = self.eng.feed(OWNER, "تقرير المبيعات", g["id"])
        self.assertEqual(c["source"], "restored")
        d = self.eng.feed(OWNER, "نشر التقرير", g["id"])
        self.assertEqual(d["source"], "built")

    def test_same_content_does_not_grow_history(self):
        g = self.goal()
        self.eng.feed(OWNER, "تقرير المبيعات", g["id"])
        n = len(self.eng.history(OWNER, g["id"]))
        for _ in range(3):
            self.eng.build(OWNER, "تقرير المبيعات", g["id"])
        self.assertEqual(len(self.eng.history(OWNER, g["id"])), n)

    def test_history_is_append_only_by_triggers(self):
        g = self.goal()
        self.eng.feed(OWNER, "تقرير المبيعات", g["id"])
        with self.assertRaises(sqlite3.DatabaseError):
            self.sql("UPDATE context_history SET kind = 'build'")
        with self.assertRaises(sqlite3.DatabaseError):
            self.sql("DELETE FROM context_history")

    def test_no_conversation_or_reply_text_is_stored(self):
        cid = self.store.create_conversation(OWNER, "عنوان")["id"]
        self.store.add_conversation_message(OWNER, cid, "user",
                                            f"سطر محادثة {CHAT_MARK}")
        g = self.goal()
        self.eng.update(OWNER, g["id"], "تقرير",
                        task=finished_task())
        for table in ("context_snapshots", "context_history"):
            blob = json.dumps(self.rows(f"SELECT * FROM {table}"),
                              ensure_ascii=False)
            self.assertNotIn(CHAT_MARK, blob)
            self.assertNotIn(REPLY_MARK, blob)
        self.assertFalse(self.eng.restore(OWNER, g["id"])[
            "stores_full_conversation"])

    def test_history_holds_refs_not_texts(self):
        g = self.goal()
        self.pg.record_progress(OWNER, g["id"], "decision",
                                "نص قرار فريد XQJ")
        self.eng.build(OWNER, "", g["id"])
        blob = json.dumps(self.eng.history(OWNER, g["id"]),
                          ensure_ascii=False)
        self.assertNotIn("XQJ", blob)
        self.assertIn("goal_event:", blob)

    def test_global_and_goal_scopes_are_separate(self):
        g = self.goal()
        self.eng.feed(OWNER, "تقرير المبيعات", g["id"])
        self.eng.feed(OWNER, "تقرير المبيعات")
        conn_rows = self.rows("SELECT scope FROM context_snapshots "
                              "ORDER BY scope")
        self.assertEqual([r["scope"] for r in conn_rows],
                         ["global", f"goal:{g['id']}"])


class TestUpdate(Base):
    def test_update_requires_something_and_goal(self):
        with self.assertRaises(ValueError):
            self.eng.update(OWNER, None, "x")
        with self.assertRaises(ValueError):
            self.eng.update(OWNER, None, "x", decision="قرار")
        with self.assertRaises(KeyError):
            self.eng.update(OWNER, 999, "x", note="ملاحظة")

    def test_update_keeps_old_decisions_and_marks_superseded(self):
        g = self.goal()
        d1 = self.pg.record_progress(OWNER, g["id"], "decision",
                                     "الاعتماد على الخادم المحلي")
        before = self.eng.build(OWNER, "", g["id"])
        out = self.eng.update(OWNER, g["id"], "",
                              decision="الانتقال إلى الخادم السحابي",
                              supersedes=d1["event_id"], reason="الحمل")
        after = out["context"]
        old_ref = f"goal_event:{d1['event_id']}"
        by_ref = {d["ref"]: d for d in after["decisions"]}
        self.assertIn(old_ref, by_ref)
        self.assertIn("superseded", by_ref[old_ref]["tags"])
        self.assertEqual(len(after["decisions"]),
                         len(before["decisions"]) + 1)
        self.assertGreater(out["revision"], before["revision"])
        self.assertEqual(out["actions"][0]["type"], "decision")
        logged = [e["id"] for e in self.pg.events(OWNER, g["id"], "decision",
                                                  200)]
        self.assertIn(d1["event_id"], logged)
        hist = self.eng.history(OWNER, g["id"])
        self.assertEqual(hist[0]["kind"], "update")
        self.assertIn(old_ref, hist[0]["data"]["decision_refs"])

    def test_update_with_finished_task_uses_extract_policy(self):
        g = self.goal()
        out = self.eng.update(OWNER, g["id"], "search support tickets",
                              task=finished_task())
        act = out["actions"][0]
        self.assertEqual(act["type"], "extract")
        self.assertEqual(act["policy"], "extract_only")
        self.assertEqual(act["status"], "extracted")
        rows = self.rows("SELECT statement FROM task_knowledge")
        self.assertTrue(rows)
        blob = json.dumps(self.rows("SELECT * FROM task_knowledge_sources"),
                          ensure_ascii=False)
        self.assertNotIn(REPLY_MARK, blob)
        # التكرار بلا أثر (المهمة تُعالَج مرة واحدة).
        n = len(rows)
        again = self.eng.update(OWNER, g["id"], "search support tickets",
                                task=finished_task())
        self.assertEqual(again["actions"][0]["status"], "already_extracted")
        self.assertEqual(len(self.rows("SELECT id FROM task_knowledge")), n)

    def test_unfinished_task_is_skipped_not_stored(self):
        g = self.goal()
        t = finished_task(status="running", tid="run-1")
        out = self.eng.update(OWNER, g["id"], "x", task=t)
        self.assertEqual(out["actions"][0]["status"], "skipped")
        self.assertEqual(self.rows("SELECT id FROM task_knowledge"), [])

    def test_task_requires_knowledge_engine(self):
        eng = ContextEngine(self.store, self.pg, None)
        with self.assertRaises(ValueError):
            eng.update(OWNER, None, "x", task=finished_task())

    def test_note_and_task_state_updates_work_state(self):
        g = self.goal()
        self.pg.breakdown(OWNER, g["id"], [
            {"title": "م", "tasks": [{"key": "a", "title": "كتابة المسودة"}]}])
        tid = self.pg.get(OWNER, g["id"])["phases"][0]["tasks"][0]["id"]
        out = self.eng.update(OWNER, g["id"], "",
                              note="بدأ العمل على المسودة",
                              work_state={"task_id": tid,
                                          "status": "in_progress"})
        p = out["context"]["project"]
        self.assertEqual(p["in_progress"][0]["task_id"], tid)
        self.assertEqual(p["next_step"]["action"], "continue")
        self.assertEqual([a["type"] for a in out["actions"]],
                         ["note", "task_status"])

    def test_done_requires_condition_verification(self):
        g = self.goal()
        self.pg.breakdown(OWNER, g["id"], [
            {"title": "م", "tasks": [{"key": "a", "title": "مراجعة"}]}])
        tid = self.pg.get(OWNER, g["id"])["phases"][0]["tasks"][0]["id"]
        with self.assertRaises(ValueError):
            self.eng.update(OWNER, g["id"], "", work_state={
                "task_id": tid, "status": "done", "evidence": "تمت"})
        out = self.eng.update(OWNER, g["id"], "", work_state={
            "task_id": tid, "status": "done", "evidence": "تمت المراجعة"},
            confirm=True)
        self.assertEqual(out["context"]["project"]["progress"]["done"], 1)
        self.assertEqual(
            out["context"]["project"]["do_not_repeat"][0]["task_id"], tid)

    def test_secret_in_note_or_decision_rejected(self):
        g = self.goal()
        with self.assertRaises(ValueError):
            self.eng.update(OWNER, g["id"], "",
                            note="gsk_" + "a1B2c3D4e5F6g7H8i9J0k1L2m3")
        self.assertEqual(self.pg.events(OWNER, g["id"], "note", 50), [])

    def test_new_info_does_not_delete_old_info(self):
        old = self.store.add("تقرير المبيعات يُرسل بصيغة PDF")
        self.store.add("تقرير المبيعات يُرسل الآن بصيغة DOCX")
        self.eng.build(OWNER, "تقرير المبيعات يُرسل")
        ids = {m["id"] for m in self.store.list()}
        self.assertIn(old["id"], ids)
        self.assertEqual(len(ids), 2)


class TestAgentFeeding(Base):
    class Scripted:
        def __init__(self, *replies):
            self.replies, self.seen = list(replies), []

        async def generate(self, messages, tools=None):
            self.seen.append(list(messages))
            return {"text": self.replies.pop(0), "tool_calls": []}

    def executor(self, context, provider):
        return AgentExecutor(provider, ToolRegistry(), knowledge=self.tk,
                             context=context)

    def run_start(self, ex, goal):
        return asyncio.run(ex.start(goal, owner_id=OWNER))

    def test_planner_receives_working_context_as_system_message(self):
        g = self.goal()
        self.pg.record_progress(OWNER, g["id"], "decision", "قرار النشر")
        prov = self.Scripted('{"final": "تم"}')
        task = self.run_start(self.executor(self.eng, prov),
                              "نشر تقرير المبيعات الشهري")
        msgs = [m["content"] for m in prov.seen[0] if m["role"] == "system"]
        self.assertTrue(any(m.startswith("WORKING CONTEXT") for m in msgs))
        pub = task.public()["context"]
        self.assertEqual(pub["scope"], "global")
        self.assertLessEqual(pub["size"], pub["max_chars"])
        self.assertTrue(pub["refs"])
        self.assertNotIn("prompt", pub)

    def test_without_context_behaviour_unchanged(self):
        prov = self.Scripted('{"final": "تم"}')
        task = self.run_start(self.executor(None, prov), "أي هدف")
        self.assertEqual(task.context, {})
        self.assertFalse(any(m["content"].startswith("WORKING CONTEXT")
                             for m in prov.seen[0]))

    def test_context_failure_never_stops_the_task(self):
        class Broken:
            def feed(self, *a, **k):
                raise RuntimeError("boom")
        prov = self.Scripted('{"final": "تم"}')
        task = self.run_start(self.executor(Broken(), prov), "أي هدف")
        self.assertEqual(task.context, {})
        self.assertEqual(task.status, "done")

    def test_known_knowledge_is_not_repeated_in_context(self):
        self.tk.extract_task(OWNER, finished_task())
        prov = self.Scripted('{"final": "ok"}')
        task = self.run_start(self.executor(self.eng, prov),
                              "search support tickets for billing")
        shown = {f"knowledge:{i['id']}"
                 for i in task.knowledge.get("items", [])}
        self.assertTrue(shown)
        self.assertFalse(shown & set(task.context.get("refs", [])))

    def test_extract_policy_still_runs_after_task(self):
        prov = self.Scripted('{"final": "ok"}')
        ex = self.executor(self.eng, prov)
        task = self.run_start(ex, "search support tickets for billing")
        self.assertEqual(task.status, "done")


if __name__ == "__main__":
    unittest.main()
