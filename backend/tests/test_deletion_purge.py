"""الحذف النهائي الكامل على الخادم (B128A1): مشتقات، تحقق، منع إعادة الكتابة."""
import json
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from app.agent import deletion_tombstones as dt  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402

OWNER = "owner-a"
SKILL_TABLES = (
    "skill_versions", "skill_proposals", "skill_activations",
    "skill_evaluations", "skill_run_log", "skill_step_timings",
    "execution_failures", "recommendation_outcomes", "procedure_sources",
    "task_knowledge_suggestions", "skill_drafts",
)


class PurgeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.path = Path(self.tmp.name) / "t.db"
        self.s = MemoryStore(self.path)

    def tearDown(self):
        self.tmp.cleanup()

    def _c(self):
        c = sqlite3.connect(self.path)
        c.row_factory = sqlite3.Row
        return c

    def _count(self, sql, args=()):
        c = self._c()
        try:
            return c.execute(sql, args).fetchone()[0]
        finally:
            c.close()

    def _exec(self, sql, args=()):
        c = self._c()
        try:
            with c:
                c.execute(sql, args)
        finally:
            c.close()

    # ---- الذكريات
    def test_memory_purges_recall_refs_and_snapshots(self):
        m = self.s.add("ذكرى للحذف")
        keep = self.s.add("ذكرى باقية")
        for mid in (m["id"], keep["id"]):
            self._exec("INSERT INTO recall_feedback(owner_id,kind,item_id,useful,"
                       "created) VALUES ('o','memory',?,1,1)", (mid,))
            self._exec("INSERT INTO recall_stats(owner_id,kind,item_id,last_used)"
                       " VALUES ('o','memory',?,1)", (mid,))
        snap = json.dumps({"items": [{"ref": f"memory:{m['id']}", "text": "x"}]})
        other = json.dumps({"items": [{"ref": f"memory:{keep['id']}"}]})
        for scope, payload in (("a", snap), ("b", other)):
            self._exec(
                "INSERT INTO context_snapshots(owner_id,scope,fingerprint,digest,"
                "payload,created,updated) VALUES ('o',?,'f','d',?,1,1)",
                (scope, payload))
        self.assertTrue(self.s.delete(m["id"], "r1", "idn-1"))
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM recall_feedback WHERE item_id=?", (m["id"],)), 0)
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM recall_stats WHERE item_id=?", (m["id"],)), 0)
        self.assertEqual(self._count("SELECT COUNT(*) FROM context_snapshots"), 1)
        # الباقي لم يُمسّ
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM recall_feedback WHERE item_id=?", (keep["id"],)), 1)
        self.assertEqual(self._count("SELECT COUNT(*) FROM deletion_tombstones"), 1)

    # ---- المهارات
    def _seed_skill(self):
        k = self.s.add_skill(OWNER, "مهارة", "وصف", "محتوى")
        sid = k["id"]
        ins = {
            "skill_proposals": "INSERT INTO skill_proposals(owner_id,skill_id,"
                "base_version,base_hash,fingerprint,status,name,content,reason,"
                "created) VALUES ('o',?,1,'h','f','pending','n','c','r',1)",
            "skill_activations": "INSERT INTO skill_activations(owner_id,skill_id,"
                "kind,from_version,to_version,content_hash,approved_at,activated_at)"
                " VALUES ('o',?,'accept',1,2,'h',1,1)",
            "skill_evaluations": "INSERT INTO skill_evaluations(owner_id,skill_id,"
                "proposal_id,mode,base_version,verdict,confidence,confidence_level,"
                "digest,created) VALUES ('o',?,1,'pre_activation',1,'v',0.5,'low','d',1)",
            "skill_run_log": "INSERT INTO skill_run_log(owner_id,skill_id,"
                "skill_version,run_id,status,ok_steps,total_steps,reliability_after,"
                "created) VALUES ('o',?,1,'r','done',1,1,'{}',1)",
            "skill_step_timings": "INSERT INTO skill_step_timings(owner_id,skill_id,"
                "skill_version,run_id,plan_step,tool,status,duration_ms,created) "
                "VALUES ('o',?,1,'r',0,'t','ok',1,1)",
            "execution_failures": "INSERT INTO execution_failures(owner_id,source,"
                "source_id,skill_id,tool,kind,cause,created) "
                "VALUES ('o','skill_run','s',?,'t','k','c',1)",
            "recommendation_outcomes": "INSERT INTO recommendation_outcomes("
                "owner_id,rec_key,source,source_id,skill_id,tool,cause,verdict,"
                "created) VALUES ('o','k','skill_run','s',?,'t','c','succeeded',1)",
            "procedure_sources": "INSERT INTO procedure_sources(owner_id,"
                "procedure_id,source_id,skill_id,skill_version,outcome,created) "
                "VALUES ('o',7,'s',?,1,'done',1)",
            "task_knowledge_suggestions": "INSERT INTO task_knowledge_suggestions("
                "owner_id,fingerprint,kind,title,rationale,target_skill_id,"
                "created,updated) VALUES ('o','f','improve_skill','t','r',?,1,1)",
            "skill_drafts": "INSERT INTO skill_drafts(owner_id,fingerprint,name,"
                "purpose,definition,skill_id,created,updated) "
                "VALUES ('o','f','n','p','d',?,1,1)",
        }
        for sql in ins.values():
            self._exec(sql, (sid,))
        self._exec("INSERT INTO task_knowledge_links(owner_id,item_id,target_kind,"
                   "target_id,basis,strength,created) VALUES "
                   "('o',1,'skill',?,'b',1,1)", (sid,))
        self._exec("INSERT INTO recall_stats(owner_id,kind,item_id,last_used) "
                   "VALUES ('o','skill',?,1)", (sid,))
        self._exec("INSERT INTO quality_findings(owner_id,evaluation_id,area,"
                   "subject_kind,subject_id,status,created) VALUES "
                   "('o',1,'skill','skill',?,'weak',1)", (sid,))
        self._exec("INSERT INTO composite_plans(owner_id,goal,created,updated) "
                   "VALUES ('o','g',1,1)")
        self._exec("INSERT INTO composite_subtasks(owner_id,plan_id,idx,title,"
                   "goal,source_kind,source_id,skill_id,steps,updated) VALUES "
                   "('o',1,0,'t','g','skill',?,?,'[\"s\"]',1)", (sid, sid))
        self._exec("INSERT INTO brain_decisions(owner_id,goal,created,updated) "
                   "VALUES ('o','g',1,1)")
        self._exec("INSERT INTO brain_attempts(owner_id,decision_id,seq,path_key,"
                   "kind,ref,created,updated) VALUES ('o',1,1,'p','skill',?,1,1)",
                   (json.dumps({"id": sid}),))
        return sid

    def test_skill_purge_removes_everything_derived(self):
        sid = self._seed_skill()
        self.assertTrue(self.s.delete_skill(OWNER, sid, "r", "idn-s"))
        for t in SKILL_TABLES:
            col = "target_skill_id" if t == "task_knowledge_suggestions" else "skill_id"
            self.assertEqual(
                self._count(f"SELECT COUNT(*) FROM {t} WHERE {col}=?", (sid,)), 0, t)
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM task_knowledge_links WHERE target_kind='skill'"), 0)
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM recall_stats WHERE kind='skill'"), 0)
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM quality_findings WHERE subject_kind='skill'"), 0)
        self.assertEqual(self._count("SELECT COUNT(*) FROM brain_attempts"), 0)
        row = self._c().execute(
            "SELECT source_kind, source_id, skill_id, steps FROM composite_subtasks"
        ).fetchone()
        self.assertEqual(tuple(row), ("none", None, None, "[]"))
        self.assertEqual(dt.remaining_derived(self._c(), "skill", sid), [])
        # أثر الحذف محفوظ
        self.assertTrue(self.s.is_deleted("skill", sid, OWNER))

    def test_duplicate_delete_is_safe_and_heals_orphans(self):
        sid = self._seed_skill()
        self.assertTrue(self.s.delete_skill(OWNER, sid, "r", "idn-s"))
        self.assertFalse(self.s.delete_skill(OWNER, sid, "r2"))
        # يتيم تركه مسار قديم: يُنظَّف عند الطلب المكرر
        c = self._c()
        with c:
            c.execute("DROP TRIGGER deletion_guard_skill_run_log_skill_id")
            c.execute("INSERT INTO skill_run_log(owner_id,skill_id,skill_version,"
                      "run_id,status,ok_steps,total_steps,reliability_after,created) "
                      "VALUES ('o',?,1,'late','done',1,1,'{}',1)", (sid,))
        c.close()
        self.assertTrue(self.s.complete_deletion("skill", sid, OWNER))
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM skill_run_log WHERE skill_id=?", (sid,)), 0)
        self.assertEqual(self._count("SELECT COUNT(*) FROM deletion_tombstones"), 1)

    def test_complete_deletion_requires_tombstone_and_owner(self):
        k = self.s.add_skill(OWNER, "م", "", "")
        self.assertFalse(self.s.complete_deletion("skill", k["id"], OWNER))
        self.s.delete_skill(OWNER, k["id"])
        self.assertFalse(self.s.complete_deletion("skill", k["id"], "owner-b"))
        self.assertTrue(self.s.complete_deletion("skill", k["id"], OWNER))

    # ---- التجارب
    def test_experience_purge_unlinks_pointers(self):
        e = self.s.add_experience(OWNER, "ع", "م", "useful")
        eid = e["id"]
        self._exec("INSERT INTO execution_failures(owner_id,source,source_id,tool,"
                   "kind,cause,experience_id,created) VALUES "
                   "('o','skill_run','s','t','k','c',?,1)", (eid,))
        self._exec("INSERT INTO task_knowledge_links(owner_id,item_id,target_kind,"
                   "target_id,basis,strength,created) VALUES "
                   "('o',1,'experience',?,'b',1,1)", (eid,))
        self._exec("INSERT INTO recall_feedback(owner_id,kind,item_id,useful,"
                   "created) VALUES ('o','experience',?,1,1)", (eid,))
        self.assertTrue(self.s.delete_experience(OWNER, eid, "r", "idn-e"))
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM execution_failures WHERE experience_id=?",
            (eid,)), 0)
        self.assertEqual(self._count("SELECT COUNT(*) FROM execution_failures"), 1)
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM task_knowledge_links WHERE target_kind="
            "'experience'"), 0)
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM recall_feedback WHERE kind='experience'"), 0)

    # ---- التحقق يُلغي المعاملة
    def test_failed_verification_rolls_back_everything(self):
        m = self.s.add("ذكرى")
        orig = dt.remaining_derived
        dt.remaining_derived = lambda *a, **k: ["context_snapshots"]
        try:
            with self.assertRaises(dt.DeletionVerificationError):
                self.s.delete(m["id"], "r", "idn")
        finally:
            dt.remaining_derived = orig
        self.assertIsNotNone(self.s.get(m["id"]))      # الصف باقٍ
        self.assertFalse(self.s.is_deleted("memory", m["id"]))  # ولا أثر حذف

    # ---- منع إعادة الكتابة
    def test_guards_block_reinsertion_of_derived_rows(self):
        k = self.s.add_skill(OWNER, "م", "", "")
        sid = k["id"]
        self.s.delete_skill(OWNER, sid, "r", "idn")
        self._exec("INSERT INTO skill_run_log(owner_id,skill_id,skill_version,"
                   "run_id,status,ok_steps,total_steps,reliability_after,created) "
                   "VALUES ('o',?,1,'x','done',1,1,'{}',1)", (sid,))
        self._exec("INSERT INTO recall_stats(owner_id,kind,item_id,last_used) "
                   "VALUES ('o','skill',?,1)", (sid,))
        self._exec("INSERT INTO task_knowledge_links(owner_id,item_id,target_kind,"
                   "target_id,basis,strength,created) VALUES "
                   "('o',1,'skill',?,'b',1,1)", (sid,))
        self.assertEqual(dt.remaining_derived(self._c(), "skill", sid), [])
        # صفوف عناصر أخرى تمرّ
        self._exec("INSERT INTO skill_run_log(owner_id,skill_id,skill_version,"
                   "run_id,status,ok_steps,total_steps,reliability_after,created) "
                   "VALUES ('o',?,1,'y','done',1,1,'{}',1)", (sid + 100,))
        self.assertEqual(self._count(
            "SELECT COUNT(*) FROM skill_run_log WHERE skill_id=?", (sid + 100,)), 1)

    def test_guards_survive_reopen_and_are_idempotent(self):
        MemoryStore(self.path)
        MemoryStore(self.path)
        self.assertGreater(self._count(
            "SELECT COUNT(*) FROM sqlite_master WHERE type='trigger' AND "
            "name LIKE 'deletion_guard_%'"), 10)

    # ---- الاستيراد القديم
    def test_import_does_not_resurrect_deleted_identities(self):
        m = self.s.add("ذكرى قديمة")
        e = self.s.add_experience(OWNER, "عنوان قديم", "محتوى قديم", "useful")
        k = self.s.add_skill(OWNER, "مهارة قديمة", "", "نص")
        backup = {
            "memories": [{"id": m["id"], "content": "ذكرى قديمة"},
                         {"content": "ذكرى بهوية مشتركة", "sharedId": "idn-m"}],
            "experiences": [{"id": e["id"], "title": "عنوان قديم",
                             "content": "محتوى قديم"}],
            "skills": [{"id": k["id"], "name": "مهارة قديمة", "content": "نص"}],
        }
        self.s.delete(m["id"], "r1", "idn-m")
        self.s.delete_experience(OWNER, e["id"], "r2", "idn-e")
        self.s.delete_skill(OWNER, k["id"], "r3", "idn-k")
        out = self.s.import_data(OWNER, backup)
        self.assertEqual((out["memories"], out["experiences"], out["skills"]),
                         (0, 0, 0))
        self.assertEqual(out["skipped_deleted"], 4)
        self.assertEqual(self.s.list(), [])
        self.assertEqual(self.s.list_experiences(OWNER), [])
        self.assertEqual(self.s.list_skills(OWNER), [])

    def test_import_still_restores_items_without_deleted_identity(self):
        out = self.s.import_data(OWNER, {
            "memories": [{"id": 999, "content": "عنصر سليم"}],
            "skills": [{"name": "سليمة", "content": "x"}]})
        self.assertEqual((out["memories"], out["skills"]), (1, 1))
        self.assertNotIn("skipped_deleted", out)


if __name__ == "__main__":
    unittest.main()
