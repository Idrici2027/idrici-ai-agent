"""اختبارات التعلّم من إخفاقات التنفيذ (B87) وحماية الأسرار (B88) والاحتفاظ والتنظيف (B89) وتحليل الأنماط (B90) وتوصيات التعلم (B91)."""
import asyncio
import importlib.util
import json
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent.core import AgentExecutor  # noqa: E402
from app.agent.failure_log import (MAX_REASON_CHARS, FailureLimits,  # noqa: E402
                                   FailureLog, classify, sanitize_secrets)
from app.agent.integrations import IntegrationError  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402
from app.agent.skill_runner import SkillRunner  # noqa: E402
from app.agent.skill_selector import SkillSelector  # noqa: E402
from app.agent.tools import EXECUTE, READ, Tool, ToolRegistry  # noqa: E402

OWNER = "owner-1"
PLAN = json.dumps({"idrici_skill": 1, "steps": [
    {"tool": "look", "args": {"query": "a"}},
    {"tool": "fetch", "args": {"query": "b"}},
    {"tool": "deploy", "args": {"service_id": "s1"}}]})


class Scripted:
    def __init__(self, *replies):
        self.replies, self.seen = list(replies), []

    async def generate(self, messages, tools=None):
        self.seen.append(list(messages))
        return {"text": self.replies.pop(0), "tool_calls": []}


def call(tool, **args):
    return json.dumps({"tool": tool, "args": args})


class FailureTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.log = FailureLog(self.store)
        self.err, self.calls = ("token expired", 401), []
        self.reg = ToolRegistry()

        async def look(query: str):
            return "ok"

        async def fetch(query: str):
            self.calls.append("fetch")
            if self.err:
                raise IntegrationError(*self.err)
            return "ok"

        async def deploy(service_id: str):
            return "deployed"

        self.reg.register(Tool("look", "r", {"query": "t"}, READ, look))
        self.reg.register(Tool("fetch", "r", {"query": "t"}, READ, fetch))
        self.reg.register(Tool("deploy", "d", {"service_id": "i"}, EXECUTE,
                               deploy))
        self.skill = self.store.add_skill(
            OWNER, "Deploy service", "deploy the render service", PLAN)
        self.runner = SkillRunner(self.reg, self.store)

    def tearDown(self):
        self.tmp.cleanup()

    def go(self, coro):
        return asyncio.run(coro)

    def executor(self, prov, skills=True):
        return AgentExecutor(
            prov, self.reg, None,
            SkillSelector(self.store, self.reg) if skills else None,
            self.log)

    def adopted_task(self):
        return self.go(self.executor(Scripted(json.dumps({"final": "x"})))
                       .start("deploy the service", None, OWNER))

    def test_cause_and_lesson_only_when_the_text_identifies_one(self):
        self.assertEqual(classify("fetch", "HTTP 404: Not Found")[0],
                         "not_found")
        cause, lesson = classify("fetch", "Error: token expired")
        self.assertEqual(cause, "auth")
        self.assertIn("'fetch'", lesson)
        self.assertEqual(classify("fetch", "something odd"), ("unknown", ""))

    def test_skill_run_failure_keeps_task_skill_step_tool_and_sources(self):
        self.err = ("HTTP 403: forbidden", 403)  # بلا كلمات تشبه الأسرار
        task = self.adopted_task()
        run = self.go(self.runner.start_for_task(OWNER, task))
        self.assertEqual(run.status, "failed")
        rows = self.log.recent(OWNER)
        self.assertEqual(len(rows), 1)
        r = rows[0]
        self.assertEqual((r["task_id"], r["task_goal"]),
                         (task.id, "deploy the service"))
        self.assertEqual((r["skill_id"], r["skill_version"], r["step"],
                          r["tool"], r["cause"], r["source"]),
                         (self.skill["id"], 1, 2, "fetch", "auth",
                          "skill_run"))
        self.assertEqual(r["source_id"], run.id)
        self.assertIn("credentials", r["lesson"])
        exp = self.store.get_experience(OWNER, r["experience_id"])
        self.assertEqual(exp["category"], "failed")  # التجربة الأصلية محفوظة

    def test_user_refusal_is_not_a_failure_and_resume_logs_nothing_twice(
            self):
        self.err = None
        task = self.adopted_task()
        run = self.go(self.runner.start_for_task(OWNER, task))
        run = self.go(self.runner.confirm(OWNER, run.id, False))
        self.assertEqual(run.status, "stopped")
        self.assertEqual(self.log.recent(OWNER), [])
        self.err = ("token expired", 401)
        task2 = self.adopted_task()
        run2 = self.go(self.runner.start_for_task(OWNER, task2))
        self.err = None
        run2 = self.go(self.runner.resume(OWNER, run2.id))
        run2 = self.go(self.runner.confirm(OWNER, run2.id, True))
        self.assertEqual(run2.status, "done")
        self.assertEqual(len(self.log.recent(OWNER)), 1)  # الإخفاق الحقيقي فقط

    def test_free_task_tool_failure_is_recorded(self):
        prov = Scripted(call("fetch", query="x"),
                        json.dumps({"final": "failed"}))
        task = self.go(self.executor(prov, skills=False)
                       .start("fetch the report", None, OWNER))
        r = self.log.recent(OWNER)[0]
        self.assertEqual((r["source"], r["source_id"], r["tool"],
                          r["step"], r["task_goal"], r["skill_id"]),
                         ("agent_task", task.id, "fetch", 1,
                          "fetch the report", None))

    def test_similar_failures_come_before_the_task_and_never_block(self):
        run = self.go(self.runner.start_for_task(OWNER, self.adopted_task()))
        self.assertEqual(run.status, "failed")
        self.err = None  # أُصلحت المشكلة: يجب السماح بمحاولة جديدة
        prov = Scripted(call("fetch", query="x"),
                        json.dumps({"final": "ok"}))
        task = self.go(self.executor(prov).start(
            "deploy the service again", None, OWNER))
        system = [m["content"] for m in prov.seen[0]
                  if m["role"] == "system"]
        warn = [t for t in system if t.startswith("PAST FAILURES")]
        self.assertEqual(len(warn), 1)
        self.assertIn("tool 'fetch'", warn[0])
        self.assertIn("Lesson:", warn[0])
        self.assertIn("do NOT forbid", warn[0])
        self.assertEqual(task.public()["past_failures"][0]["tool"], "fetch")
        self.assertEqual(task.status, "done")
        self.assertEqual(self.calls[-1], "fetch")  # أعيدت المحاولة فعلاً
        self.assertEqual(task.steps[0]["status"], "ok")

    def test_skill_run_shows_cautions_but_still_starts(self):
        self.go(self.runner.start_for_task(OWNER, self.adopted_task()))
        self.err = None
        run = self.go(self.runner.start_for_task(OWNER,
                                                 self.adopted_task()))
        self.assertEqual(run.cautions[0]["tool"], "fetch")
        self.assertEqual(run.status, "awaiting_confirmation")

    def test_unrelated_task_and_other_owner_get_no_warning(self):
        self.go(self.runner.start_for_task(OWNER, self.adopted_task()))
        self.assertEqual(self.log.similar(OWNER, "translate the contract"),
                         [])
        self.assertEqual(self.log.similar("owner-2", "deploy the service",
                                          self.skill["id"]), [])

    def test_unknown_cause_has_no_invented_lesson(self):
        self.err = ("weird failure",)
        self.go(self.runner.start_for_task(OWNER, self.adopted_task()))
        r = self.log.recent(OWNER)[0]
        self.assertEqual((r["cause"], r["lesson"]), ("unknown", ""))


# أسرار تجريبية: لا تظهر في أي مخزن أو استجابة.
SECRETS = ("hunter2pass", "sk-abcdef123456", "ghp_ABCDEF123456",
           "s3cr3tValue99", "Zm9vOmJhcg", "سريجدا123")
LEAKY_REASON = (
    "HTTP 500: login failed password=hunter2pass api_key=sk-abcdef123456 "
    "Authorization: Bearer ghp_ABCDEF123456 "
    '{"client_secret": "s3cr3tValue99"} '
    "https://bob:Zm9vOmJhcg@db.example/x كلمة المرور: سريجدا123")


class SecretProtectionTests(unittest.TestCase):
    """B88: لا تُخزَّن الأسرار في سجل الإخفاقات ولا تُعاد منه."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.log = FailureLog(self.store)

    def tearDown(self):
        self.tmp.cleanup()

    def raw_rows(self):
        conn = self.store._conn()
        try:
            return [dict(r) for r in conn.execute(
                "SELECT * FROM execution_failures").fetchall()]
        finally:
            conn.close()

    def assert_clean(self, value):
        text = json.dumps(value, ensure_ascii=False)
        for secret in SECRETS:
            self.assertNotIn(secret, text)

    def test_sanitize_hides_each_kind_of_secret_and_is_idempotent(self):
        cleaned = sanitize_secrets(LEAKY_REASON)
        self.assert_clean(cleaned)
        self.assertIn("[REDACTED]", cleaned)
        self.assertIn("HTTP 500", cleaned)  # النص غير السري يبقى
        self.assertEqual(sanitize_secrets(cleaned), cleaned)
        self.assertEqual(sanitize_secrets(None), "")
        self.assertEqual(sanitize_secrets("HTTP 404: Not Found"),
                         "HTTP 404: Not Found")
        self.assertEqual(sanitize_secrets("token expired"), "token expired")
        # معرّف UUID عادي ليس سراً.
        uid = "123e4567-e89b-12d3-a456-426614174000"
        self.assertEqual(sanitize_secrets(f"run {uid}"), f"run {uid}")

    def test_configured_environment_secret_is_removed(self):
        import os
        from unittest import mock
        with mock.patch.dict(os.environ, {"RENDER_API_KEY": "plainvalue77"}):
            self.assertNotIn("plainvalue77",
                             sanitize_secrets("failed with plainvalue77"))

    def test_record_never_stores_secrets_in_any_text_column(self):
        out = self.log.record(
            OWNER, source="agent_task", source_id="t1", tool="fetch",
            reason=LEAKY_REASON, step=1,
            task_goal="deploy with password=hunter2pass please",
            skill_name="deploy api_key=sk-abcdef123456")
        self.assertIsNotNone(out)
        rows = self.raw_rows()
        self.assertEqual(len(rows), 1)
        self.assert_clean(rows[0])
        self.assertIn("[REDACTED]", rows[0]["reason"])

    def test_secret_is_removed_before_the_length_cut(self):
        # سر يقع عند حدّ القصّ: يجب ألا يبقى منه جزء.
        reason = "x" * (MAX_REASON_CHARS - 12) + " password=hunter2pass"
        self.log.record(OWNER, source="agent_task", source_id="t1",
                        tool="fetch", reason=reason)
        stored = self.raw_rows()[0]["reason"]
        self.assertNotIn("hunter2", stored)
        self.assertNotIn("hunter", stored)
        self.assertLessEqual(len(stored), MAX_REASON_CHARS)

    def test_recording_and_recall_still_work_after_sanitizing(self):
        self.log.record(OWNER, source="agent_task", source_id="t1",
                        tool="fetch", step=2, task_goal="deploy the service",
                        reason="HTTP 403: forbidden password=hunter2pass")
        row = self.log.recent(OWNER)[0]
        self.assertEqual((row["tool"], row["step"], row["cause"]),
                         ("fetch", 2, "auth"))
        self.assertIn("forbidden", row["reason"])
        self.assertIn("credentials", row["lesson"])
        similar = self.log.similar(OWNER, "deploy the service")
        self.assertEqual(len(similar), 1)
        self.assertEqual(similar[0]["tool"], "fetch")
        self.assertEqual(similar[0]["count"], 1)
        self.assert_clean((row, similar))

    def test_old_rows_with_secrets_are_cleaned_when_read(self):
        # صف مخزَّن قبل B88 مباشرة في الجدول، متجاوزاً record.
        conn = self.store._conn()
        try:
            with conn:
                conn.execute(
                    "INSERT INTO execution_failures (owner_id, source,"
                    " source_id, task_goal, skill_name, tool, kind, reason,"
                    " cause, lesson, created) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                    (OWNER, "agent_task", "old", "deploy the service "
                     "token=ghp_ABCDEF123456", "deploy", "fetch",
                     "step_failed", LEAKY_REASON, "auth",
                     "retry with password=hunter2pass", time.time()))
        finally:
            conn.close()
        self.assert_clean(self.log.recent(OWNER))
        similar = self.log.similar(OWNER, "deploy the service")
        self.assertEqual(len(similar), 1)
        self.assert_clean(similar)

    def test_failing_tool_with_secret_in_error_is_not_stored(self):
        """مسار كامل: أداة تفشل ورسالتها تحوي سراً غير معروف للتنقية القديمة."""
        reg = ToolRegistry()

        async def fetch(query: str):
            raise IntegrationError(
                "HTTP 500: db password=hunter2pass client_secret=s3cr3tValue99",
                500)

        reg.register(Tool("fetch", "r", {"query": "t"}, READ, fetch))
        prov = Scripted(call("fetch", query="x"),
                        json.dumps({"final": "failed"}))
        asyncio.run(AgentExecutor(prov, reg, None, None, self.log)
                .start("fetch the report", None, OWNER))
        self.assertEqual(len(self.raw_rows()), 1)
        self.assert_clean(self.raw_rows())
        self.assert_clean(self.log.recent(OWNER))

    @unittest.skipUnless(importlib.util.find_spec("fastapi"),
                         "fastapi غير مثبّت")
    def test_failures_endpoint_never_returns_secrets(self):
        from unittest import mock

        from fastapi.testclient import TestClient

        import main

        self.log.record(OWNER, source="agent_task", source_id="t1",
                        tool="fetch", reason=LEAKY_REASON,
                        task_goal="deploy the service password=hunter2pass")
        with mock.patch.object(main, "get_store", lambda: self.store):
            client = TestClient(main.app)
            headers = {"X-Owner-ID": OWNER}
            plain = client.get("/failures", headers=headers)
            similar = client.get("/failures", headers=headers,
                                 params={"task": "deploy the service"})
        self.assertEqual(plain.status_code, 200)
        self.assertEqual(len(plain.json()["failures"]), 1)
        self.assertEqual(len(similar.json()["similar"]), 1)
        self.assert_clean(plain.json())
        self.assert_clean(similar.json())


DAY = 86400


class RetentionTests(unittest.TestCase):
    """B89: الاحتفاظ والحذف الآمن وحدود الاسترجاع."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.log = FailureLog(self.store, FailureLimits(
            retention_days=30, scan_rows=50, recent_max=5, similar_max=2,
            purge_batch=3))
        self.now = time.time()

    def tearDown(self):
        self.tmp.cleanup()

    def add(self, days_old, owner=OWNER, experience_id=None, tool="fetch",
            goal="deploy the service"):
        """يسجّل إخفاقاً ثم يجعل عمره days_old يوماً (الاستعلام المباشر
        مقصود: record يضع الوقت الحالي دائماً)."""
        out = self.log.record(owner, source="agent_task", source_id="s",
                              tool=tool, reason="HTTP 500: down",
                              task_goal=goal, experience_id=experience_id)
        conn = self.store._conn()
        try:
            with conn:
                conn.execute("UPDATE execution_failures SET created = ? "
                             "WHERE id = ?",
                             (self.now - days_old * DAY, out["id"]))
        finally:
            conn.close()
        return out["id"]

    def ids(self, owner=OWNER):
        conn = self.store._conn()
        try:
            return sorted(r[0] for r in conn.execute(
                "SELECT id FROM execution_failures WHERE owner_id = ?",
                (owner,)).fetchall())
        finally:
            conn.close()

    def count(self, table):
        conn = self.store._conn()
        try:
            return conn.execute(f"SELECT COUNT(*) FROM {table}"
                                ).fetchone()[0]
        finally:
            conn.close()

    # ------------------------------------------------------------ الاحتفاظ
    def test_limits_come_from_environment_and_bad_values_are_ignored(self):
        import os
        from unittest import mock
        env = {"IDRICI_FAILURE_RETENTION_DAYS": "45",
               "IDRICI_FAILURE_RECENT_MAX": "25",
               "IDRICI_FAILURE_SIMILAR_MAX": "abc",      # غير رقمي
               "IDRICI_FAILURE_SCAN_ROWS": "999999",     # فوق السقف
               "IDRICI_FAILURE_PURGE_BATCH": "0"}        # تحت الحد الأدنى
        with mock.patch.dict(os.environ, env):
            lim = FailureLimits.from_env()
        self.assertEqual((lim.retention_days, lim.recent_max), (45, 25))
        self.assertEqual((lim.similar_max, lim.scan_rows, lim.purge_batch),
                         (10, 500, 500))  # الافتراضي
        with mock.patch.dict(os.environ,
                             {"IDRICI_FAILURE_RETENTION_DAYS": "1"}):
            # أقل من 7 أيام مرفوض: لا يمكن جعل السجلات الحديثة قابلة للحذف.
            self.assertEqual(FailureLimits.from_env().retention_days, 90)

    def test_failures_older_than_retention_are_not_recalled(self):
        self.add(10)
        self.add(40)  # أقدم من 30 يوماً
        self.assertEqual(len(self.log.similar(OWNER, "deploy the service")),
                         1)
        self.assertEqual(len(self.log.recent(OWNER)), 2)  # recent لا يحذف

    # --------------------------------------------------------------- الحذف
    def test_purge_deletes_only_old_and_keeps_recent(self):
        recent_ids = [self.add(1), self.add(10), self.add(29)]
        self.add(31), self.add(60)
        res = self.log.purge_old(OWNER, now=self.now)
        self.assertEqual((res["deleted"], res["remaining"]), (2, 0))
        self.assertEqual(self.ids(), sorted(recent_ids))

    def test_dry_run_deletes_nothing(self):
        self.add(40), self.add(2)
        res = self.log.purge_old(OWNER, dry_run=True, now=self.now)
        self.assertEqual((res["dry_run"], res["eligible"], res["deleted"]),
                         (True, 1, 0))
        self.assertEqual(len(self.ids()), 2)

    def test_purge_is_limited_per_call_and_finishes_over_calls(self):
        for _ in range(7):
            self.add(50)
        keep = self.add(1)
        first = self.log.purge_old(OWNER, now=self.now)
        self.assertEqual((first["deleted"], first["remaining"]), (3, 4))
        self.log.purge_old(OWNER, now=self.now)
        last = self.log.purge_old(OWNER, now=self.now)
        self.assertEqual((last["deleted"], last["remaining"]), (1, 0))
        self.assertEqual(self.ids(), [keep])

    def test_purge_never_touches_another_owner(self):
        self.add(50, owner="owner-2")
        self.add(50)
        self.log.purge_old(OWNER, now=self.now)
        self.assertEqual(len(self.ids("owner-2")), 1)

    def test_recent_rows_survive_even_with_the_minimum_retention(self):
        log = FailureLog(self.store, FailureLimits(retention_days=7))
        keep = [self.add(0), self.add(3), self.add(6)]
        log.purge_old(OWNER, now=self.now)
        self.assertEqual(self.ids(), sorted(keep))

    # ----------------------------------------------- حماية التجارب والمهارات
    def experience(self, category):
        return self.store.add_experience(
            OWNER, "exp", "content of the experience", category=category)

    def test_old_failure_of_an_experience_under_review_is_protected(self):
        review = self.experience("proposed")["id"]     # قيد المراجعة
        failed = self.experience("failed")["id"]       # عادية: تُحذف
        kept = self.add(100, experience_id=review)
        gone = self.add(100, experience_id=failed)
        res = self.log.purge_old(OWNER, now=self.now)
        self.assertEqual((res["protected"], res["deleted"]), (1, 1))
        self.assertEqual(self.ids(), [kept])
        self.assertNotIn(gone, self.ids())

    def test_old_failure_of_an_experience_being_recalled_is_protected(self):
        exp = self.experience("failed")["id"]
        other = self.experience("failed")["id"]
        conn = self.store._conn()
        try:
            with conn:
                for item, used in ((exp, self.now - 5 * DAY),
                                   (other, self.now - 90 * DAY)):
                    conn.execute(
                        "INSERT INTO recall_stats(owner_id, kind, item_id,"
                        " useful, not_useful, importance, last_used)"
                        " VALUES (?,?,?,?,?,?,?)",
                        (OWNER, "experience", item, 1, 0, 0.5, used))
        finally:
            conn.close()
        kept = self.add(100, experience_id=exp)
        self.add(100, experience_id=other)  # لم تُسترجع منذ زمن: تُحذف
        self.log.purge_old(OWNER, now=self.now)
        self.assertEqual(self.ids(), [kept])

    def test_purge_keeps_experiences_skills_and_their_data(self):
        exp = self.experience("failed")
        skill = self.store.add_skill(OWNER, "Deploy", "d", PLAN)
        self.add(100, experience_id=exp["id"])
        before = (self.count("experiences"), self.count("skills"),
                  self.count("skill_versions"), self.count("skill_run_log"))
        self.assertEqual(self.log.purge_old(OWNER,
                                            now=self.now)["deleted"], 1)
        self.assertEqual((self.count("experiences"), self.count("skills"),
                          self.count("skill_versions"),
                          self.count("skill_run_log")), before)
        self.assertEqual(self.store.get_experience(OWNER, exp["id"]),
                         exp | {"updated": self.store.get_experience(
                             OWNER, exp["id"])["updated"]})
        self.assertEqual(self.store.get_skill(OWNER, skill["id"])["name"],
                         "Deploy")

    # ---------------------------------------------------- حدود الاسترجاع
    def test_recent_never_returns_more_than_the_limit(self):
        for _ in range(12):
            self.add(1)
        self.assertEqual(len(self.log.recent(OWNER, 1000)), 5)  # recent_max
        self.assertEqual(len(self.log.recent(OWNER, 3)), 3)
        self.assertEqual(len(self.log.recent(OWNER, 0)), 1)
        self.assertEqual(len(self.log.recent(OWNER, -4)), 1)
        self.assertEqual(len(self.log.recent(OWNER, "abc")), 5)  # الافتراضي 20 ثم السقف

    def test_similar_groups_are_capped(self):
        for t in ("a", "b", "c", "d"):
            self.add(1, tool=t)
        self.assertEqual(len(self.log.similar(OWNER, "deploy the service",
                                              limit=50)), 2)  # similar_max

    def test_similar_scans_only_a_bounded_number_of_rows(self):
        log = FailureLog(self.store, FailureLimits(scan_rows=2))
        self.add(5, tool="old_tool")      # الأقدم: خارج نافذة المسح
        self.add(2, tool="mid_tool")
        self.add(1, tool="new_tool")
        tools = {g["tool"] for g in log.similar(OWNER, "deploy the service")}
        self.assertEqual(tools, {"mid_tool", "new_tool"})

    @unittest.skipUnless(importlib.util.find_spec("fastapi"),
                         "fastapi غير مثبّت")
    def test_cleanup_endpoint_previews_by_default_and_deletes_on_request(
            self):
        from unittest import mock

        from fastapi.testclient import TestClient

        import main

        self.add(100), self.add(1)
        with mock.patch.object(main, "get_store", lambda: self.store):
            client = TestClient(main.app)
            h = {"X-Owner-ID": OWNER}
            preview = client.post("/failures/cleanup", headers=h).json()
            self.assertEqual((preview["dry_run"], preview["deleted"]),
                             (True, 0))
            self.assertEqual(len(self.ids()), 2)
            done = client.post("/failures/cleanup", headers=h,
                               params={"dry_run": "false"}).json()
            self.assertEqual(done["deleted"], 1)
            self.assertEqual(len(self.ids()), 1)


class PatternTests(unittest.TestCase):
    """B90: تجميع الإخفاقات المتكررة وملخصها واسترجاعه قبل التخطيط."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.log = FailureLog(self.store)
        self.now = time.time()

    def tearDown(self):
        self.tmp.cleanup()

    def add(self, days_old, tool="fetch", reason="HTTP 403: forbidden",
            skill_id=None, skill_name="", task_id=None,
            goal="deploy the service", owner=OWNER, experience_id=None):
        out = self.log.record(
            owner, source="agent_task", source_id=task_id or "s",
            tool=tool, reason=reason, task_id=task_id, task_goal=goal,
            skill_id=skill_id, skill_name=skill_name, step=2,
            experience_id=experience_id)
        conn = self.store._conn()
        try:
            with conn:
                conn.execute("UPDATE execution_failures SET created = ? "
                             "WHERE id = ?",
                             (self.now - days_old * DAY, out["id"]))
        finally:
            conn.close()
        return out["id"]

    def patterns(self, *a, **kw):
        return self.log.patterns(OWNER, *a, now=self.now, **kw)

    def test_groups_by_tool_skill_and_cause_with_rate_and_last_seen(self):
        ids = [self.add(14, task_id="t1", skill_id=1, skill_name="Deploy"),
               self.add(7, task_id="t2", skill_id=1, skill_name="Deploy"),
               self.add(2, task_id="t2", skill_id=1, skill_name="Deploy")]
        self.add(3, tool="fetch", skill_id=2, skill_name="Other")  # مجموعة أخرى
        self.add(3, reason="HTTP 404: not found", skill_id=1,
                 skill_name="Deploy")  # سبب آخر
        found = self.patterns()
        self.assertEqual(len(found), 1)  # الباقي مرة واحدة: غير متكرر
        p = found[0]
        self.assertEqual((p["tool"], p["skill_id"], p["cause"], p["count"]),
                         ("fetch", 1, "auth", 3))
        self.assertEqual(p["affected"], 2)  # مهمتان متأثرتان
        self.assertAlmostEqual(p["last_seen"], self.now - 2 * DAY, 3)
        self.assertAlmostEqual(p["first_seen"], self.now - 14 * DAY, 3)
        self.assertEqual(p["per_week"], 1.5)   # 3 مرات خلال 14 يوماً
        self.assertTrue(p["recent"])
        self.assertEqual(p["share"], 0.6)      # 3 من 5 إخفاقات
        self.assertEqual(sorted(p["failure_ids"]), sorted(ids))
        self.assertIn("credentials", p["lesson"])

    def test_min_count_and_old_one_off_failures(self):
        self.add(3, tool="a"), self.add(4, tool="b"), self.add(4, tool="b")
        self.assertEqual([p["tool"] for p in self.patterns()], ["b"])
        self.assertEqual({p["tool"] for p in self.patterns(min_count=1)},
                         {"a", "b"})
        self.assertEqual(self.patterns(min_count="abc")[0]["tool"], "b")

    def test_ranked_by_impact_then_count_then_recency(self):
        # 4 مرات لكن في مهمة واحدة: تأثير 1
        for _ in range(4):
            self.add(5, tool="noisy", task_id="same")
        # مرتان في مهمتين: تأثير 2 فيتقدّم
        self.add(6, tool="wide", task_id="x"), self.add(1, tool="wide",
                                                        task_id="y")
        self.assertEqual([p["tool"] for p in self.patterns()],
                         ["wide", "noisy"])

    def test_relevance_filter_by_goal_skill_and_tools(self):
        self.add(2, tool="fetch", goal="deploy the service"), self.add(
            3, tool="fetch", goal="deploy the service")
        self.add(2, tool="mail", goal="translate the contract"), self.add(
            3, tool="mail", goal="translate the contract")
        self.assertEqual(len(self.patterns()), 2)
        self.assertEqual([p["tool"] for p in self.patterns(
            "deploy the service")], ["fetch"])
        self.assertEqual([p["tool"] for p in self.patterns(
            "unrelated words", tools=["mail"])], ["mail"])
        self.assertEqual(self.patterns("something else entirely"), [])
        self.assertEqual(self.log.patterns("owner-2"), [])

    def test_references_point_to_the_original_records(self):
        exp = self.store.add_experience(OWNER, "e", "content text",
                                        category="failed")
        a = self.add(2, task_id="t1", experience_id=exp["id"])
        b = self.add(1, task_id="t2")
        p = self.patterns()[0]
        recent = {r["id"]: r for r in self.log.recent(OWNER)}
        for fid in p["failure_ids"]:
            self.assertIn(fid, recent)  # السجلات الأصلية موجودة فعلاً
        self.assertEqual(sorted(p["failure_ids"]), [a, b])
        self.assertIn("agent_task:t1", p["sources"])
        self.assertIn(f"experience:{exp['id']}", p["sources"])

    def test_limits_cap_the_number_of_patterns_and_references(self):
        for n in range(30):
            self.add(1, tool=f"t{n}"), self.add(2, tool=f"t{n}")
        self.assertEqual(len(self.patterns(limit=1000)), 20)  # السقف
        self.assertEqual(len(self.patterns(limit=2)), 2)
        self.assertEqual(self.patterns(limit=0), [])
        for _ in range(9):
            self.add(1, tool="same")
        top = [p for p in self.patterns(limit=20) if p["tool"] == "same"][0]
        self.assertEqual(len(top["failure_ids"]), 5)

    def test_summary_is_sanitized_and_old_failures_are_ignored(self):
        self.add(1, reason="HTTP 500: down password=hunter2pass")
        self.add(2, reason="HTTP 500: down password=hunter2pass")
        self.add(200)  # أقدم من مدة الاحتفاظ
        self.add(300)
        found = self.patterns(min_count=1)
        text = json.dumps(found, ensure_ascii=False) \
            + self.log.briefing(found)
        self.assertNotIn("hunter2", text)
        self.assertEqual(sum(p["count"] for p in found), 2)

    def test_briefing_is_short_and_names_the_records(self):
        for d in (1, 2, 3):
            self.add(d, skill_id=1, skill_name="Deploy")
        text = self.log.briefing(self.patterns())
        self.assertIn("tool 'fetch' in skill 'Deploy'", text)
        self.assertIn("3 failures", text)
        self.assertIn("failure:", text)
        self.assertEqual(self.log.briefing([]), "")
        self.assertLessEqual(len(text), 1500)

    def test_analysis_is_read_only(self):
        exp = self.store.add_experience(OWNER, "e", "content text",
                                        category="failed")
        skill = self.store.add_skill(OWNER, "Deploy", "d", PLAN)
        self.add(1, experience_id=exp["id"]), self.add(2)

        def snap():
            conn = self.store._conn()
            try:
                return [conn.execute(f"SELECT * FROM {t}").fetchall()
                        for t in ("execution_failures", "experiences",
                                  "skills", "skill_versions")]
            finally:
                conn.close()
        before = [[tuple(r) for r in rows] for rows in snap()]
        self.patterns(), self.patterns("deploy the service", skill["id"])
        self.log.briefing(self.patterns())
        self.assertEqual([[tuple(r) for r in rows] for rows in snap()],
                         before)

    def test_agent_gets_the_summary_before_planning_and_is_not_blocked(self):
        err = {"v": ("HTTP 403: forbidden", 403)}
        reg = ToolRegistry()
        ran = []

        async def fetch(query: str):
            ran.append(1)
            if err["v"]:
                raise IntegrationError(*err["v"])
            return "ok"

        reg.register(Tool("fetch", "r", {"query": "t"}, READ, fetch))
        skill = self.store.add_skill(OWNER, "Deploy service", "deploy",
                                     PLAN)
        before = self.store.get_skill(OWNER, skill["id"])
        for goal in ("fetch report one", "fetch report two"):
            prov = Scripted(call("fetch", query="x"),
                            json.dumps({"final": "failed"}))
            asyncio.run(AgentExecutor(prov, reg, None, None, self.log)
                        .start(goal, None, OWNER))
        err["v"] = None  # أُصلحت المشكلة: المحاولة الجديدة مسموحة
        prov = Scripted(call("fetch", query="x"),
                        json.dumps({"final": "ok"}))
        task = asyncio.run(AgentExecutor(prov, reg, None, None, self.log)
                           .start("fetch report three", None, OWNER))
        system = [m["content"] for m in prov.seen[0]
                  if m["role"] == "system"]
        warn = [t for t in system if t.startswith("RECURRING FAILURE")]
        self.assertEqual(len(warn), 1)
        self.assertIn("tool 'fetch'", warn[0])
        self.assertIn("do NOT forbid", warn[0])
        self.assertEqual(task.public()["failure_patterns"][0]["count"], 2)
        self.assertEqual(task.status, "done")   # لم تُمنع المهمة
        self.assertEqual(len(ran), 3)           # والأداة نُفّذت فعلاً
        self.assertEqual(self.store.get_skill(OWNER, skill["id"]), before)

    def test_agent_without_patterns_support_or_owner_is_unaffected(self):
        class OnlyRecord:  # كائن قديم بلا patterns
            def record(self, *a, **k): return None
            def similar(self, *a, **k): return []
        reg = ToolRegistry()
        prov = Scripted(json.dumps({"final": "x"}))
        task = asyncio.run(AgentExecutor(prov, reg, None, None,
                                         OnlyRecord()).start("g", None, OWNER))
        self.assertEqual(task.failure_patterns, [])
        self.assertEqual(task.status, "done")

    @unittest.skipUnless(importlib.util.find_spec("fastapi"),
                         "fastapi غير مثبّت")
    def test_patterns_endpoint(self):
        from unittest import mock

        from fastapi.testclient import TestClient

        import main

        self.add(1), self.add(2)
        with mock.patch.object(main, "get_store", lambda: self.store):
            body = TestClient(main.app).get(
                "/failures/patterns", headers={"X-Owner-ID": OWNER},
                params={"task": "deploy the service"}).json()
        self.assertEqual(body["patterns"][0]["count"], 2)
        self.assertIn("tool 'fetch'", body["summary"])


class RecommendationTests(unittest.TestCase):
    """B91: توصيات إرشادية من الأنماط المتكررة، مع مراجع وأثر مسجَّل."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = MemoryStore(Path(self.tmp.name) / "t.db")
        self.log = FailureLog(self.store)
        self.err = ("HTTP 403: forbidden", 403)
        self.ran = []
        self.reg = ToolRegistry()

        async def fetch(query: str):
            self.ran.append("fetch")
            if self.err:
                raise IntegrationError(*self.err)
            return "ok"

        async def look(query: str):
            return "ok"

        async def deploy(service_id: str):
            return "deployed"

        self.reg.register(Tool("fetch", "r", {"query": "t"}, READ, fetch))
        self.reg.register(Tool("look", "r", {"query": "t"}, READ, look))
        self.reg.register(Tool("deploy", "d", {"service_id": "i"}, EXECUTE,
                               deploy))

    def tearDown(self):
        self.tmp.cleanup()

    def add(self, tool="fetch", reason="HTTP 403: forbidden", task_id=None,
            skill_id=None, skill_name="", goal="deploy the service",
            owner=OWNER, experience_id=None):
        return self.log.record(
            owner, source="agent_task", source_id=task_id or "s", tool=tool,
            reason=reason, task_id=task_id, task_goal=goal,
            skill_id=skill_id, skill_name=skill_name,
            experience_id=experience_id)["id"]

    def table(self, name):
        conn = self.store._conn()
        try:
            return [tuple(r) for r in conn.execute(
                f"SELECT * FROM {name}").fetchall()]
        finally:
            conn.close()

    def run_task(self, goal, skills=None):
        prov = Scripted(call("fetch", query="x"),
                        json.dumps({"final": "done"}))
        task = asyncio.run(AgentExecutor(
            prov, self.reg, None, skills, self.log).start(goal, None, OWNER))
        return task, prov

    # ----------------------------------------- التوصيات ومراجعها
    def test_recurring_pattern_becomes_a_guidance_only_recommendation(self):
        ids = [self.add(task_id="t1", skill_id=3, skill_name="Deploy"),
               self.add(task_id="t2", skill_id=3, skill_name="Deploy")]
        self.add(tool="other")  # مرة واحدة: لا توصية
        recs = self.log.recommendations(OWNER)
        self.assertEqual(len(recs), 1)
        r = recs[0]
        self.assertEqual((r["key"], r["tool"], r["skill_id"], r["cause"]),
                         ("3|fetch|auth", "fetch", 3, "auth"))
        self.assertIn("'fetch'", r["advice"])
        self.assertEqual((r["evidence"]["count"], r["evidence"]["affected"]),
                         (2, 2))
        self.assertIs(r["blocking"], False)
        self.assertEqual(sorted(r["failure_ids"]), sorted(ids))  # المراجع
        shown = {x["id"] for x in self.log.recent(OWNER)}
        self.assertTrue(set(r["failure_ids"]) <= shown)
        self.assertIn("agent_task:t1", r["sources"])

    def test_advice_depends_on_the_cause_and_unknown_is_honest(self):
        for _ in range(2):
            self.add(tool="a", reason="HTTP 404: Not Found")
            self.add(tool="b", reason="weird failure")
        by_tool = {r["tool"]: r for r in self.log.recommendations(OWNER)}
        self.assertIn("identifier or path", by_tool["a"]["advice"])
        self.assertIn("does not identify", by_tool["b"]["advice"])
        self.assertEqual(by_tool["b"]["cause"], "unknown")

    def test_relevance_owner_isolation_and_limit(self):
        for _ in range(2):
            self.add(goal="translate the contract", tool="mail")
            self.add(owner="owner-2")
        self.assertEqual([r["tool"] for r in self.log.recommendations(
            OWNER, "translate the contract")], ["mail"])
        self.assertEqual(self.log.recommendations(OWNER, "other topic"), [])
        self.assertEqual(len(self.log.recommendations(
            OWNER, limit=0)), 0)
        for n in range(15):
            self.add(tool=f"t{n}"), self.add(tool=f"t{n}")
        self.assertEqual(len(self.log.recommendations(OWNER, limit=99)), 10)

    def test_generating_recommendations_changes_nothing(self):
        exp = self.store.add_experience(OWNER, "e", "content text",
                                        category="failed")
        self.store.add_skill(OWNER, "Deploy", "d", PLAN)
        self.add(experience_id=exp["id"]), self.add()
        tables = ("execution_failures", "experiences", "skills",
                  "skill_versions", "failure_recommendation_feedback")
        before = [self.table(t) for t in tables]
        self.log.recommendations_briefing(self.log.recommendations(OWNER))
        self.assertEqual([self.table(t) for t in tables], before)

    def test_briefing_lists_advice_and_original_records(self):
        self.add(), self.add()
        text = self.log.recommendations_briefing(
            self.log.recommendations(OWNER))
        self.assertIn("[0|fetch|auth]", text)
        self.assertIn("failure:", text)
        self.assertIn("Based on", text)
        self.assertEqual(self.log.recommendations_briefing([]), "")

    # ------------------------------------------------ تسجيل الأثر
    def test_user_feedback_is_recorded_and_summarised(self):
        self.add(), self.add()
        key = "0|fetch|auth"
        self.assertTrue(self.log.record_feedback(
            OWNER, key, "helped", task_id="t9",
            note="worked password=hunter2pass")["recorded"])
        self.log.record_feedback(OWNER, key, "helped", task_id="t10")
        self.log.record_feedback(OWNER, key, "not_helped", task_id="t11")
        fb = self.log.recommendations(OWNER)[0]["feedback"]
        self.assertEqual((fb["helped"], fb["not_helped"]), (2, 1))
        self.assertEqual(fb["effectiveness"], 0.67)
        self.assertNotIn("hunter2", json.dumps(self.table(
            "failure_recommendation_feedback")))
        # التسجيل نفسه لمهمة نفسها لا يتكرر
        self.assertFalse(self.log.record_feedback(
            OWNER, key, "helped", task_id="t9")["recorded"])
        self.assertEqual(len(self.table("failure_recommendation_feedback")),
                         3)

    def test_feedback_validation(self):
        self.add(), self.add()
        for key, outcome in (("0|fetch|auth", "avoided"),   # تلقائي فقط
                             ("0|fetch|auth", "bogus"),
                             ("bad", "helped"),
                             ("0|fetch|nocause", "helped"),
                             ("0|ghost|auth", "helped"),    # لا إخفاق له
                             ("5|fetch|auth", "helped")):
            with self.assertRaises(ValueError, msg=(key, outcome)):
                self.log.record_feedback(OWNER, key, outcome)
        with self.assertRaises(ValueError):  # إخفاقات مالك آخر لا تكفي
            self.log.record_feedback("owner-2", "0|fetch|auth", "helped")
        self.assertEqual(self.table("failure_recommendation_feedback"), [])

    def test_observe_records_avoided_repeated_and_ignores_the_rest(self):
        self.add(), self.add()
        recs = self.log.recommendations(OWNER)
        self.assertEqual(self.log.observe(OWNER, "t1", recs, "fetch", True),
                         1)
        self.assertEqual(self.log.observe(
            OWNER, "t2", recs, "fetch", False, "HTTP 403: forbidden"), 1)
        self.assertEqual(self.log.observe(     # سبب مختلف: لا تسجيل
            OWNER, "t3", recs, "fetch", False, "HTTP 404: not found"), 0)
        self.assertEqual(self.log.observe(OWNER, "t4", recs, "look", True),
                         0)                    # أداة أخرى
        self.assertEqual(self.log.observe(OWNER, "t1", recs, "fetch", True),
                         0)                    # لا تكرار لمهمة واحدة
        self.assertEqual(self.log.observe(OWNER, "t5", [{"x": 1}], "fetch",
                                          True), 0)  # لا يُطلق استثناءً
        fb = self.log.recommendations(OWNER)[0]["feedback"]
        self.assertEqual((fb["avoided"], fb["repeated"]), (1, 1))

    # ------------------------------------------- مخطط المهام والتنفيذ
    def test_planner_gets_recommendations_before_the_plan_and_never_blocks(
            self):
        skill = self.store.add_skill(OWNER, "Deploy service", "deploy",
                                     PLAN)
        skill_before = self.store.get_skill(OWNER, skill["id"])
        for goal in ("fetch report one", "fetch report two"):
            self.run_task(goal)
        failures_before = self.table("execution_failures")
        self.err = None                      # أُصلحت المشكلة
        task, prov = self.run_task("fetch report three")
        system = [m["content"] for m in prov.seen[0]
                  if m["role"] == "system"]
        warn = [t for t in system if t.startswith("RECOMMENDATIONS")]
        self.assertEqual(len(warn), 1)
        self.assertIn("[0|fetch|auth]", warn[0])
        self.assertIn("failure:", warn[0])          # مراجع الإخفاقات
        self.assertIn("do NOT forbid", warn[0])
        # الرسالة قبل سؤال المستخدم أي قبل اعتماد الخطة
        order = [m["content"][:15] for m in prov.seen[0]]
        self.assertLess(order.index("RECOMMENDATIONS"), len(order) - 1)
        rec = task.public()["recommendations"][0]
        self.assertEqual((rec["key"], rec["blocking"]),
                         ("0|fetch|auth", False))
        self.assertEqual(task.status, "done")       # لم يُمنع التنفيذ
        self.assertEqual(self.ran[-1], "fetch")
        self.assertEqual(self.store.get_skill(OWNER, skill["id"]),
                         skill_before)                # المهارة كما هي
        # سجل الإخفاق لم يُحذف (ولم يُضف شيء لأن المحاولة نجحت)
        self.assertEqual(self.table("execution_failures"), failures_before)
        # الأثر سُجّل تلقائياً: نجحت الأداة بعد التوصية
        fb = self.log.recommendations(OWNER)[0]["feedback"]
        self.assertEqual(fb["avoided"], 1)

    def test_recorded_when_the_same_failure_repeats(self):
        for goal in ("fetch report one", "fetch report two"):
            self.run_task(goal)
        task, _ = self.run_task("fetch report three")  # ما زال يفشل
        self.assertEqual(task.recommendations[0]["cause"], "auth")
        fb = self.log.recommendations(OWNER)[0]["feedback"]
        self.assertEqual((fb["repeated"], fb["avoided"]), (1, 0))
        self.assertEqual(len(self.log.recent(OWNER)), 3)  # السجل يكبر فقط

    def test_executor_with_old_failure_object_is_unaffected(self):
        class OnlyRecord:
            def record(self, *a, **k): return None
            def similar(self, *a, **k): return []
        prov = Scripted(json.dumps({"final": "x"}))
        task = asyncio.run(AgentExecutor(prov, self.reg, None, None,
                                         OnlyRecord()).start("g", None, OWNER))
        self.assertEqual(task.recommendations, [])
        self.assertEqual(task.status, "done")

    def test_skill_run_shows_recommendations_and_records_the_effect(self):
        skill = self.store.add_skill(OWNER, "Deploy service",
                                     "deploy the render service", PLAN)
        runner = SkillRunner(self.reg, self.store)

        def adopted():
            prov = Scripted(json.dumps({"final": "x"}))
            return asyncio.run(AgentExecutor(
                prov, self.reg, None, SkillSelector(self.store, self.reg),
                self.log).start("deploy the service", None, OWNER))
        for _ in range(2):
            run = asyncio.run(runner.start_for_task(OWNER, adopted()))
            self.assertEqual(run.status, "failed")
        self.err = None
        run = asyncio.run(runner.start_for_task(OWNER, adopted()))
        self.assertEqual(run.status, "awaiting_confirmation")  # لم تُمنع
        keys = [r["key"] for r in run.public()["recommendations"]]
        self.assertEqual(keys, [f"{skill['id']}|fetch|auth"])
        run = asyncio.run(runner.confirm(OWNER, run.id, True))
        self.assertEqual(run.status, "done")
        fb = self.log.recommendations(OWNER)[0]["feedback"]
        self.assertEqual(fb["avoided"], 1)
        self.assertEqual(self.store.get_skill(OWNER, skill["id"])["content"],
                         PLAN)  # المهارة لم تتغيّر

    @unittest.skipUnless(importlib.util.find_spec("fastapi"),
                         "fastapi غير مثبّت")
    def test_recommendation_endpoints(self):
        from unittest import mock

        from fastapi.testclient import TestClient

        import main

        self.add(), self.add()
        with mock.patch.object(main, "get_store", lambda: self.store):
            c = TestClient(main.app)
            h = {"X-Owner-ID": OWNER}
            got = c.get("/failures/recommendations", headers=h,
                        params={"task": "deploy the service"}).json()
            self.assertEqual(got["recommendations"][0]["key"],
                             "0|fetch|auth")
            self.assertIn("[0|fetch|auth]", got["summary"])
            ok = c.post("/failures/recommendations/feedback", headers=h,
                        json={"key": "0|fetch|auth", "outcome": "helped"})
            self.assertEqual(ok.json()["recorded"], True)
            bad = c.post("/failures/recommendations/feedback", headers=h,
                         json={"key": "0|ghost|auth", "outcome": "helped"})
            self.assertEqual(bad.status_code, 400)
            nope = c.post("/failures/recommendations/feedback", headers=h,
                          json={"key": "0|fetch|auth", "outcome": "avoided"})
            self.assertEqual(nope.status_code, 422)


class SourceGuardTests(unittest.TestCase):
    def test_no_dynamic_execution_and_no_deletes(self):
        src = (ROOT / "app/agent/failure_log.py").read_text(encoding="utf-8")
        # re.compile مسموح (تعابير نمطية ثابتة)، أما compile( وحده فممنوع.
        src = src.replace("re.compile(", "")
        for banned in ("eval(", "exec(", "subprocess", "os.system",
                       "importlib", "__import__", "compile(",
                       "UPDATE experiences", "UPDATE skills",
                       "DELETE FROM experiences", "DELETE FROM skills",
                       "DELETE FROM skill_", "DELETE FROM recall_",
                       "DROP ", "TRUNCATE"):
            self.assertNotIn(banned, src)
        # الحذف الوحيد المسموح: من جدول الإخفاقات نفسه (B89).
        self.assertEqual(src.count("DELETE FROM"),
                         src.count("DELETE FROM execution_failures"))


if __name__ == "__main__":
    unittest.main()
