"""اختبارات إدارة الأهداف: التسجيل والتقسيم وحفظ التقدم والاستئناف والتعلّم (B103).

تُشغَّل بـ unittest (لا تحتاج pytest ولا FastAPI):
    cd backend && python3 -m unittest tests.test_project_goals -v
"""
import sqlite3
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.project_goals import ProjectGoals  # noqa: E402

OWNER = "owner-1"
OTHER = "owner-2"


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.path = Path(self.tmp.name) / "t.db"
        self.store = MemoryStore(self.path)
        self.pg = ProjectGoals(self.store)

    def tearDown(self):
        self.tmp.cleanup()

    # ---- مساعدات تكتب في الجداول القائمة كما يفعل باقي النظام
    def sql(self, query, *args):
        conn = self.store._conn()
        try:
            with conn:
                return conn.execute(query, args).lastrowid
        finally:
            conn.close()

    def add_plan(self, status="done", subtasks=("done",)):
        now = time.time()
        pid = self.sql("INSERT INTO composite_plans (owner_id, goal, status,"
                       " created, updated) VALUES (?,?,?,?,?)",
                       OWNER, "خطة", status, now, now)
        for i, st in enumerate(subtasks):
            self.sql("INSERT INTO composite_subtasks (owner_id, plan_id, idx,"
                     " title, goal, status, updated) VALUES (?,?,?,?,?,?,?)",
                     OWNER, pid, i, "ف", "ف", st, now)
        return pid

    def add_skill(self, name="مهارة"):
        return self.store.add_skill(OWNER, name, "وصف", "محتوى")["id"]

    def add_run(self, skill_id, status="done", created=None):
        self.sql("INSERT INTO skill_run_log (owner_id, skill_id, "
                 "skill_version, run_id, status, ok_steps, total_steps, "
                 "reliability_after, created) VALUES (?,?,?,?,?,?,?,?,?)",
                 OWNER, skill_id, 1, f"run-{time.time_ns()}", status, 1, 1,
                 "{}", created if created is not None else time.time())

    def goal(self, title="ابنِ الواجهة", **kw):
        kw.setdefault("desired_result", "واجهة تعمل")
        return self.pg.create_goal(OWNER, title, **kw)

    def phased(self, goal_id):
        """مرحلتان: الأولى مهمتان (ب تعتمد على أ)، والثانية مهمة واحدة."""
        return self.pg.breakdown(OWNER, goal_id, [
            {"title": "التحضير", "tasks": [
                {"key": "a", "title": "اكتب التصميم"},
                {"key": "b", "title": "راجع التصميم", "depends_on": ["a"]}]},
            {"title": "التنفيذ", "tasks": [
                {"key": "c", "title": "نفّذ الواجهة", "depends_on": ["b"]}]},
        ])

    def tids(self, goal_id):
        g = self.pg.get(OWNER, goal_id)
        return [t["id"] for ph in g["phases"] for t in ph["tasks"]]


class TestGoals(Base):
    def test_create_and_fields(self):
        g = self.goal(horizon="long", priority=1)
        self.assertEqual(g["status"], "active")
        self.assertEqual(g["horizon"], "long")
        self.assertEqual(g["priority"], 1)
        self.assertEqual(g["desired_result"], "واجهة تعمل")
        self.assertEqual(g["prior_lessons"]["basis"], "none")
        ev = self.pg.events(OWNER, g["id"])
        self.assertEqual([e["kind"] for e in ev], ["goal_created"])

    def test_validation(self):
        with self.assertRaises(ValueError):
            self.goal(priority=9)
        with self.assertRaises(ValueError):
            self.goal(horizon="medium")
        with self.assertRaises(ValueError):
            self.pg.create_goal(OWNER, " ", "x")
        with self.assertRaises(ValueError):
            self.pg.create_goal(OWNER, "هدف", "نتيجة",
                                decision_id=999)
        with self.assertRaises(KeyError):        # هدف أب غير موجود
            self.pg.create_goal(OWNER, "ابن", "ن", parent_id=999)

    def test_secrets_rejected(self):
        with self.assertRaises(ValueError):
            self.pg.create_goal(
                OWNER, "هدف", "المفتاح sk-abcdefghijklmnopqrstuvwxyz123456")

    def test_duplicate_open_title_refused_then_allowed_after_close(self):
        g = self.goal("هدف مكرر")
        with self.assertRaises(ValueError):
            self.goal("  هدف   مكرر ")
        self.pg.set_goal_status(OWNER, g["id"], "cancelled", "تراجعت",
                                confirm=True)
        self.assertEqual(self.goal("هدف مكرر")["status"], "active")

    def test_list_orders_by_priority_and_isolated_by_owner(self):
        self.goal("ثانوي", priority=4)
        self.goal("عاجل", priority=1, horizon="long")
        self.pg.create_goal(OTHER, "غريب", "ن")
        titles = [g["title"] for g in self.pg.list(OWNER)]
        self.assertEqual(titles, ["عاجل", "ثانوي"])
        self.assertEqual(len(self.pg.list(OWNER, horizon="long")), 1)
        self.assertIsNone(self.pg.get(OTHER, self.pg.list(OWNER)[0]["id"]))

    def test_parent_goal_link(self):
        parent = self.goal("هدف كبير", horizon="long")
        child = self.goal("جزء قريب", parent_id=parent["id"])
        self.assertEqual(child["parent_id"], parent["id"])

    def test_cancel_needs_confirm_and_done_not_settable(self):
        g = self.goal()
        with self.assertRaises(ValueError):
            self.pg.set_goal_status(OWNER, g["id"], "cancelled", "س")
        with self.assertRaises(ValueError):
            self.pg.set_goal_status(OWNER, g["id"], "done")
        with self.assertRaises(ValueError):       # السبب مطلوب للتعطيل
            self.pg.set_goal_status(OWNER, g["id"], "blocked")
        self.assertEqual(self.pg.set_goal_status(
            OWNER, g["id"], "paused")["status"], "paused")

    def test_conditions_validated(self):
        with self.assertRaises(ValueError):
            self.goal(conditions=[{"type": "plan", "plan_id": 123}])
        with self.assertRaises(ValueError):
            self.goal(conditions=[{"type": "magic"}])
        g = self.goal(conditions=["تعمل الواجهة على الجهاز"])
        self.assertEqual(g["conditions"][0]["type"], "manual")


class TestBreakdown(Base):
    def test_phases_tasks_and_dependencies(self):
        g = self.goal()
        view = self.phased(g["id"])
        self.assertEqual([p["title"] for p in view["phases"]],
                         ["التحضير", "التنفيذ"])
        a, b, c = self.tids(g["id"])
        tasks = {t["id"]: t for p in view["phases"] for t in p["tasks"]}
        self.assertEqual(tasks[b]["depends_on"], [a])
        self.assertEqual(tasks[c]["depends_on"], [b])
        for t in tasks.values():          # لكل مهمة شرط إنجاز
            self.assertEqual(t["done_condition"]["type"], "manual")
            self.assertTrue(t["done_condition"]["text"])

    def test_forward_or_unknown_dependency_refused(self):
        g = self.goal()
        with self.assertRaises(ValueError):
            self.pg.breakdown(OWNER, g["id"], [{"title": "م", "tasks": [
                {"key": "a", "title": "أ", "depends_on": ["b"]},
                {"key": "b", "title": "ب"}]}])
        self.assertEqual(self.pg.get(OWNER, g["id"])["progress"]["total"], 0)
        with self.assertRaises(ValueError):
            self.pg.breakdown(OWNER, g["id"], [{"title": "م", "tasks": [
                {"title": "أ", "depends_on": [9999]}]}])

    def test_auto_breakdown_uses_existing_splitter(self):
        g = self.goal("صمّم الشاشة ثم ابنِها ثم اختبرها")
        view = self.pg.breakdown(OWNER, g["id"])
        tasks = [t for p in view["phases"] for t in p["tasks"]]
        self.assertEqual(len(tasks), 3)
        self.assertEqual(tasks[1]["depends_on"], [tasks[0]["id"]])
        self.assertEqual(tasks[2]["depends_on"], [tasks[1]["id"]])

    def test_breakdown_appends_and_keeps_history(self):
        g = self.goal()
        self.phased(g["id"])
        view = self.pg.breakdown(OWNER, g["id"], [
            {"title": "الإطلاق", "tasks": [{"title": "انشر"}]}])
        self.assertEqual(len(view["phases"]), 3)
        self.assertEqual(view["phases"][2]["phase_seq"], 3)
        kinds = [e["kind"] for e in self.pg.events(OWNER, g["id"])]
        self.assertEqual(kinds.count("task_added"), 2)

    def test_limits_and_closed_goal(self):
        g = self.goal()
        with self.assertRaises(ValueError):
            self.pg.breakdown(OWNER, g["id"], [
                {"title": "م", "tasks": [{"title": f"م{i}"}
                                         for i in range(31)]}])
        with self.assertRaises(ValueError):
            self.pg.breakdown(OWNER, g["id"], [])
        self.pg.set_goal_status(OWNER, g["id"], "cancelled", "س", True)
        with self.assertRaises(ValueError):
            self.phased(g["id"])


class TestCompletion(Base):
    def test_manual_condition_needs_confirm_and_evidence(self):
        g = self.goal()
        self.phased(g["id"])
        a, b, c = self.tids(g["id"])
        with self.assertRaises(ValueError):
            self.pg.complete_task(OWNER, a)
        with self.assertRaises(ValueError):
            self.pg.complete_task(OWNER, a, confirm=True)       # بلا دليل
        res = self.pg.complete_task(OWNER, a, "رأيت الملف مكتملاً", True)
        self.assertEqual(res["task"]["status"], "done")
        self.assertEqual(res["task"]["proof"]["manual"], "رأيت الملف مكتملاً")

    def test_refusals_are_logged_in_history(self):
        g = self.goal()
        self.phased(g["id"])
        a = self.tids(g["id"])[0]
        with self.assertRaises(ValueError):
            self.pg.complete_task(OWNER, a)
        ev = self.pg.events(OWNER, g["id"], "verification")
        self.assertEqual(len(ev), 1)
        self.assertFalse(ev[0]["data"]["ok"])
        self.assertEqual(self.pg.get(OWNER, g["id"])["phases"][0]["tasks"][0]
                         ["status"], "pending")

    def test_dependencies_and_phase_gate_enforced(self):
        g = self.goal()
        self.phased(g["id"])
        a, b, c = self.tids(g["id"])
        with self.assertRaises(ValueError):
            self.pg.complete_task(OWNER, b, "د", True)          # تنتظر أ
        with self.assertRaises(ValueError):
            self.pg.update_task(OWNER, c, "in_progress")        # مرحلة سابقة
        self.pg.complete_task(OWNER, a, "د", True)
        self.pg.complete_task(OWNER, b, "د", True)
        self.assertEqual(self.pg.update_task(
            OWNER, c, "in_progress")["status"], "in_progress")

    def test_done_is_final_and_idempotent(self):
        g = self.goal()
        self.phased(g["id"])
        a = self.tids(g["id"])[0]
        self.pg.complete_task(OWNER, a, "د", True)
        again = self.pg.complete_task(OWNER, a, "د", True)
        self.assertTrue(again["already_done"])
        done_events = self.pg.events(OWNER, g["id"], "task_done")
        self.assertEqual(len(done_events), 1)
        with self.assertRaises(ValueError):
            self.pg.update_task(OWNER, a, "pending")
        with self.assertRaises(ValueError):
            self.pg.update_task(OWNER, a, "done")

    def test_plan_condition_verified_from_real_plan_state(self):
        running = self.add_plan("running", ("done", "pending"))
        g = self.goal()
        self.pg.breakdown(OWNER, g["id"], [{"title": "م", "tasks": [
            {"title": "نفّذ الخطة",
             "done_condition": {"type": "plan", "plan_id": running}}]}])
        t = self.tids(g["id"])[0]
        with self.assertRaises(ValueError):
            self.pg.complete_task(OWNER, t)
        self.sql("UPDATE composite_plans SET status = 'done' WHERE id = ?",
                 running)
        with self.assertRaises(ValueError):      # مهمة فرعية غير منتهية
            self.pg.complete_task(OWNER, t)
        self.sql("UPDATE composite_subtasks SET status = 'done' WHERE "
                 "plan_id = ?", running)
        res = self.pg.complete_task(OWNER, t)    # بلا confirm: شرط آلي
        self.assertEqual(res["proof"]["plan_id"], running)

    def test_skill_run_condition_ignores_runs_before_task_existed(self):
        sid = self.add_skill()
        self.add_run(sid, "done", created=time.time() - 1000)   # قديم
        g = self.goal()
        self.pg.breakdown(OWNER, g["id"], [{"title": "م", "tasks": [
            {"title": "شغّل المهارة",
             "done_condition": {"type": "skill_run", "skill_id": sid}}]}])
        t = self.tids(g["id"])[0]
        with self.assertRaises(ValueError):
            self.pg.complete_task(OWNER, t)
        self.add_run(sid, "failed")
        with self.assertRaises(ValueError):      # الفاشل لا يُحسب
            self.pg.complete_task(OWNER, t)
        self.add_run(sid, "done")
        self.assertEqual(self.pg.complete_task(OWNER, t)["task"]["status"],
                         "done")

    def test_blocked_needs_reason_and_unblocks(self):
        g = self.goal()
        self.phased(g["id"])
        a = self.tids(g["id"])[0]
        with self.assertRaises(ValueError):
            self.pg.update_task(OWNER, a, "blocked")
        t = self.pg.update_task(OWNER, a, "blocked", "ينقص مفتاح الخدمة")
        self.assertEqual(t["block_reason"], "ينقص مفتاح الخدمة")
        t = self.pg.update_task(OWNER, a, "in_progress")
        self.assertEqual(t["block_reason"], "")

    def test_other_owner_cannot_touch_task(self):
        g = self.goal()
        self.phased(g["id"])
        a = self.tids(g["id"])[0]
        with self.assertRaises(KeyError):
            self.pg.complete_task(OTHER, a, "د", True)

    def test_complete_goal_rules(self):
        g = self.goal()
        with self.assertRaises(ValueError):       # بلا confirm
            self.pg.complete_goal(OWNER, g["id"])
        with self.assertRaises(ValueError):       # لا مهام ولا شروط
            self.pg.complete_goal(OWNER, g["id"], confirm=True)
        self.phased(g["id"])
        with self.assertRaises(ValueError):       # مهام غير منجزة
            self.pg.complete_goal(OWNER, g["id"], confirm=True)
        for t in self.tids(g["id"]):
            res = self.pg.complete_task(OWNER, t, "د", True)
        self.assertTrue(res["goal_ready_to_complete"])
        done = self.pg.complete_goal(OWNER, g["id"], "تحققت", True)
        self.assertEqual(done["status"], "done")
        with self.assertRaises(ValueError):
            self.pg.set_goal_status(OWNER, g["id"], "active")
        with self.assertRaises(ValueError):
            self.phased(g["id"])

    def test_goal_condition_blocks_completion_until_verified(self):
        plan = self.add_plan("running", ("pending",))
        g = self.goal(conditions=[{"type": "plan", "plan_id": plan}])
        self.pg.breakdown(OWNER, g["id"], [{"title": "م", "tasks": [
            {"title": "ت"}]}])
        self.pg.complete_task(OWNER, self.tids(g["id"])[0], "د", True)
        with self.assertRaises(ValueError):
            self.pg.complete_goal(OWNER, g["id"], confirm=True)
        self.assertEqual(self.pg.get(OWNER, g["id"])["status"], "active")
        self.sql("UPDATE composite_plans SET status='done' WHERE id=?", plan)
        self.sql("UPDATE composite_subtasks SET status='done' WHERE "
                 "plan_id=?", plan)
        self.assertEqual(self.pg.complete_goal(
            OWNER, g["id"], confirm=True)["status"], "done")


class TestProgress(Base):
    def test_events_are_append_only(self):
        g = self.goal()
        eid = self.pg.events(OWNER, g["id"])[0]["id"]
        for q in ("UPDATE goal_events SET summary = 'x' WHERE id = %d",
                  "DELETE FROM goal_events WHERE id = %d"):
            conn = sqlite3.connect(self.path)
            with self.assertRaises(sqlite3.DatabaseError):
                conn.execute(q % eid)
            conn.close()
        self.assertEqual(len(self.pg.events(OWNER, g["id"])), 1)

    def test_record_file_skill_decision_note(self):
        g = self.goal()
        self.phased(g["id"])
        a = self.tids(g["id"])[0]
        sid = self.add_skill("مولّد الواجهات")
        self.pg.record_progress(OWNER, g["id"], "file", task_id=a,
                                data={"path": "lib/home.dart",
                                      "role": "modified"})
        self.pg.record_progress(OWNER, g["id"], "skill", task_id=a,
                                data={"skill_id": sid})
        d1 = self.pg.record_progress(OWNER, g["id"], "decision",
                                     "نستخدم sqflite")
        d2 = self.pg.record_progress(
            OWNER, g["id"], "decision", "نستخدم drift",
            data={"supersedes": d1["event_id"], "reason": "نوع آمن"})
        self.pg.record_progress(OWNER, g["id"], "note", "ملاحظة")
        view = self.pg.resume(OWNER, g["id"])
        self.assertEqual(view["files"][0]["path"], "lib/home.dart")
        self.assertEqual(view["skills"][0]["skill_id"], sid)
        decisions = {d["event_id"]: d for d in view["decisions"]}
        self.assertTrue(decisions[d1["event_id"]]["superseded"])
        self.assertFalse(decisions[d2["event_id"]]["superseded"])

    def test_record_progress_validation(self):
        g = self.goal()
        g2 = self.goal("هدف آخر")
        self.phased(g2["id"])
        foreign = self.tids(g2["id"])[0]
        with self.assertRaises(ValueError):
            self.pg.record_progress(OWNER, g["id"], "note", "س",
                                    task_id=foreign)
        with self.assertRaises(ValueError):
            self.pg.record_progress(OWNER, g["id"], "skill",
                                    data={"skill_id": 999})
        with self.assertRaises(ValueError):
            self.pg.record_progress(OWNER, g["id"], "file", data={})
        with self.assertRaises(ValueError):
            self.pg.record_progress(OWNER, g["id"], "decision", "ق",
                                    data={"supersedes": 999})
        with self.assertRaises(ValueError):
            self.pg.record_progress(OWNER, g["id"], "note", "")
        with self.assertRaises(ValueError):
            self.pg.record_progress(OWNER, g["id"], "task_done", "س")
        with self.assertRaises(ValueError):
            self.pg.record_progress(
                OWNER, g["id"], "note",
                "password=hunter2hunter2hunter2 sk-abcdefghijklmnopqrstuvwx")

    def test_files_are_recorded_never_read(self):
        g = self.goal()
        self.pg.record_progress(OWNER, g["id"], "file",
                                data={"path": "/etc/passwd"})
        self.assertEqual(self.pg.resume(OWNER, g["id"])["files"][0]["path"],
                         "/etc/passwd")      # نص فقط، لا قراءة ولا فحص


class TestResume(Base):
    def test_next_step_sequence_without_repeating_done_work(self):
        g = self.goal()
        self.assertEqual(self.pg.resume(OWNER, g["id"])["next_step"]
                         ["action"], "breakdown")
        self.phased(g["id"])
        a, b, c = self.tids(g["id"])
        step = self.pg.resume(OWNER, g["id"])["next_step"]
        self.assertEqual((step["action"], step["task_id"]), ("start", a))
        self.pg.update_task(OWNER, a, "in_progress")
        step = self.pg.resume(OWNER, g["id"])["next_step"]
        self.assertEqual((step["action"], step["task_id"]), ("continue", a))
        self.pg.complete_task(OWNER, a, "د", True)
        view = self.pg.resume(OWNER, g["id"])
        self.assertEqual([x["task_id"] for x in view["do_not_repeat"]], [a])
        self.assertEqual(view["next_step"]["task_id"], b)
        self.assertEqual([w["task_id"] for w in view["waiting"]], [c])

    def test_state_survives_new_session_and_new_store_instance(self):
        g = self.goal()
        self.phased(g["id"])
        a, b, c = self.tids(g["id"])
        self.pg.complete_task(OWNER, a, "د", True)
        self.pg.update_task(OWNER, b, "in_progress")
        self.pg.record_progress(OWNER, g["id"], "decision", "قرار")
        before = self.pg.resume(OWNER, g["id"])
        pg2 = ProjectGoals(MemoryStore(self.path))      # «إغلاق التطبيق»
        after = pg2.resume(OWNER, g["id"])
        self.assertEqual(before, after)
        self.assertEqual(after["next_step"]["task_id"], b)
        self.assertEqual(after["progress"]["done"], 1)
        self.assertEqual(len(after["decisions"]), 1)

    def test_blocked_then_resolve_block_action(self):
        g = self.goal()
        self.pg.breakdown(OWNER, g["id"], [{"title": "م", "tasks": [
            {"title": "ربط الخدمة"}]}])
        t = self.tids(g["id"])[0]
        self.pg.update_task(OWNER, t, "blocked", "ينقص المفتاح")
        view = self.pg.resume(OWNER, g["id"])
        self.assertEqual(view["next_step"]["action"], "resolve_block")
        self.assertEqual(view["blocked"][0]["reason"], "ينقص المفتاح")

    def test_auto_verified_task_is_not_redone(self):
        plan = self.add_plan("running", ("pending",))
        g = self.goal()
        self.pg.breakdown(OWNER, g["id"], [{"title": "م", "tasks": [
            {"title": "نفّذ الخطة",
             "done_condition": {"type": "plan", "plan_id": plan}}]}])
        t = self.tids(g["id"])[0]
        self.pg.update_task(OWNER, t, "in_progress")
        self.assertEqual(self.pg.resume(OWNER, g["id"])["next_step"]
                         ["action"], "continue")
        # انتهت الخطة فعلاً أثناء إغلاق التطبيق دون تسجيل
        self.sql("UPDATE composite_plans SET status='done' WHERE id=?", plan)
        self.sql("UPDATE composite_subtasks SET status='done' WHERE "
                 "plan_id=?", plan)
        step = self.pg.resume(OWNER, g["id"])["next_step"]
        self.assertEqual((step["action"], step["task_id"]),
                         ("complete_task", t))
        report = self.pg.sync_verified(OWNER, g["id"])
        self.assertEqual(report["completed"], [t])
        self.assertEqual(self.pg.resume(OWNER, g["id"])["next_step"]
                         ["action"], "complete_goal")

    def test_sync_never_touches_manual_conditions(self):
        g = self.goal()
        self.phased(g["id"])
        report = self.pg.sync_verified(OWNER, g["id"])
        self.assertEqual(report, {"completed": [], "skipped": []})
        self.assertEqual(self.pg.get(OWNER, g["id"])["progress"]["done"], 0)

    def test_overview_orders_by_priority_and_picks_active_focus(self):
        low = self.goal("منخفض", priority=5)
        high = self.goal("مرتفع", priority=1)
        self.pg.set_goal_status(OWNER, high["id"], "paused")
        closed = self.goal("ملغى")
        self.pg.set_goal_status(OWNER, closed["id"], "cancelled", "س", True)
        ov = self.pg.resume(OWNER)
        self.assertEqual([i["title"] for i in ov["goals"]],
                         ["مرتفع", "منخفض"])
        self.assertEqual(ov["goals"][0]["next_step"]["action"], "reactivate")
        self.assertEqual(ov["focus"], low["id"])

    def test_start_session_logs_resume_event(self):
        g = self.goal()
        self.phased(g["id"])
        self.pg.start_session(OWNER, g["id"])
        ev = self.pg.events(OWNER, g["id"], "resume")
        self.assertEqual(len(ev), 1)
        self.assertEqual(ev[0]["data"]["next_step"]["action"], "start")

    def test_resume_is_read_only(self):
        g = self.goal()
        self.phased(g["id"])
        n = len(self.pg.events(OWNER, g["id"], limit=200))
        self.pg.resume(OWNER, g["id"])
        self.pg.resume(OWNER)
        self.assertEqual(len(self.pg.events(OWNER, g["id"], limit=200)), n)

    def test_closed_goal_next_step_none(self):
        g = self.goal()
        self.pg.set_goal_status(OWNER, g["id"], "cancelled", "س", True)
        self.assertEqual(self.pg.resume(OWNER, g["id"])["next_step"]
                         ["action"], "none")


class TestLearning(Base):
    def project(self):
        """مشروع فيه نجاح وتعطّل وتحقق فاشل وقرار مستبدَل وإخفاق مهارة."""
        g = self.goal("ابنِ واجهة المحادثة")
        self.phased(g["id"])
        a, b, c = self.tids(g["id"])
        sid = self.add_skill("مولّد الواجهات")
        self.pg.record_progress(OWNER, g["id"], "skill", task_id=a,
                                data={"skill_id": sid})
        with self.assertRaises(ValueError):
            self.pg.complete_task(OWNER, a)                  # تحقق فاشل
        self.pg.complete_task(OWNER, a, "تم", True)
        self.pg.update_task(OWNER, b, "blocked", "ينقص التصميم النهائي")
        self.pg.update_task(OWNER, b, "in_progress")
        self.pg.complete_task(OWNER, b, "تم", True)
        d1 = self.pg.record_progress(OWNER, g["id"], "decision", "sqflite")
        self.pg.record_progress(OWNER, g["id"], "decision", "drift",
                                data={"supersedes": d1["event_id"],
                                      "reason": "أمان الأنواع"})
        self.sql("INSERT INTO execution_failures (owner_id, source, "
                 "source_id, skill_id, skill_name, tool, kind, reason, "
                 "cause, lesson, created) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                 OWNER, "skill_run", "r1", sid, "مولّد الواجهات",
                 "write_file", "tool_error", "x", "timeout",
                 "زد المهلة", time.time())
        return g, sid, (a, b, c)

    def test_no_events_no_invented_lessons(self):
        g = self.goal()
        report = self.pg.analyze_lessons(OWNER, g["id"])
        self.assertEqual(report["lessons"], [])
        self.assertEqual(report["basis"], "none")

    def test_analyze_lessons_cover_success_failure_and_links(self):
        g, sid, (a, b, c) = self.project()
        report = self.pg.analyze_lessons(OWNER, g["id"])
        self.assertEqual(report["basis"], "events")
        kinds = {x["key"].split(":", 1)[1].split(":")[0]: x
                 for x in report["lessons"]}
        self.assertIn("ok", kinds)
        self.assertIn("blocked", kinds)
        self.assertIn("unverified", kinds)
        self.assertIn("decision", kinds)
        self.assertIn("fail", kinds)
        ok_a = next(x for x in report["lessons"]
                    if x["key"] == f"g{g['id']}:ok:t{a}")
        self.assertEqual(ok_a["skill_ids"], [sid])
        self.assertEqual(ok_a["kind"], "success")
        self.assertTrue(ok_a["event_ids"])
        self.assertEqual(report["skills"][0]["tasks_done"], 1)

    def test_save_requires_confirm_and_is_idempotent(self):
        g, sid, _ = self.project()
        with self.assertRaises(ValueError):
            self.pg.save_lessons(OWNER, g["id"])
        self.assertEqual(self.store.list_experiences(OWNER), [])
        first = self.pg.save_lessons(OWNER, g["id"], confirm=True)
        self.assertTrue(first["saved"])
        exps = self.store.list_experiences(OWNER)
        self.assertEqual(len(exps), len(first["saved"]))
        cats = {e["category"] for e in exps}
        self.assertTrue(cats <= {"proposed", "failed"})   # لا verified تلقائياً
        self.assertIn("failed", cats)
        second = self.pg.save_lessons(OWNER, g["id"], confirm=True)
        self.assertEqual(second["saved"], [])
        self.assertEqual(len(self.store.list_experiences(OWNER)),
                         len(exps))

    def test_insights_surface_past_lessons_for_similar_new_goal(self):
        g, sid, _ = self.project()
        self.pg.save_lessons(OWNER, g["id"], confirm=True)
        new = self.goal("ابنِ واجهة الإعدادات")
        prior = new["prior_lessons"]
        self.assertEqual(prior["basis"], "lessons")
        self.assertFalse(prior["guarantee"])
        self.assertTrue(all(x["goal_id"] == g["id"]
                            for x in prior["lessons"]))
        unrelated = self.pg.insights(OWNER, "اشترِ حليباً")
        self.assertEqual(unrelated["basis"], "none")

    def test_skill_record_across_goals(self):
        g, sid, (a, b, c) = self.project()
        rec = self.pg.skill_record(OWNER, sid)
        self.assertEqual(rec["name"], "مولّد الواجهات")
        self.assertEqual(rec["tasks_used"], 1)
        self.assertEqual(rec["tasks_done"], 1)
        self.assertEqual(rec["goals"], [g["id"]])

    def test_lessons_are_owner_scoped(self):
        g, sid, _ = self.project()
        with self.assertRaises(KeyError):
            self.pg.analyze_lessons(OTHER, g["id"])
        self.assertEqual(self.pg.insights(OTHER, "واجهة المحادثة")["basis"],
                         "none")


if __name__ == "__main__":
    unittest.main()
