#!/usr/bin/env python3
"""Replay the Skills RELATIONSHIP operations (Part 2D-A) with REAL SQLite.

Scope: skill_knowledge / skill_experiences write operations of SkillRepository
(linkKnowledge, unlinkKnowledge, linkExperience, unlinkExperience,
skillsForKnowledge, skillsForExperience).

What this checks, and what it does NOT:
  * Schema: android_app/lib/brain/brain_migrations.dart (v1+v2), unchanged.
  * SQL: extracted verbatim from skill_sql.dart / knowledge_sql.dart /
    experience_sql.dart (the text the Dart code executes).
  * `Links` is a Python transcription of the Dart flow (validate -> BEGIN
    IMMEDIATE -> existence checks -> statement -> COMMIT/ROLLBACK). It proves
    the SQL, constraints, CASCADE, ordering, rollback and persistence behave as
    the Dart code assumes. It does NOT execute Dart (no SDK here).
Usage: python tools/check_skill_links.py
"""
import re, sqlite3, sys, tempfile, shutil, os
from datetime import datetime, timezone, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib/brain"

def load_sql(name):
    t = (LIB / name).read_text(encoding="utf-8")
    return {m.group(1): m.group(2)
            for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", t, re.S)}

SQL = load_sql("skill_sql.dart"); KN = load_sql("knowledge_sql.dart"); EX = load_sql("experience_sql.dart")
mig_text = (LIB / "brain_migrations.dart").read_text(encoding="utf-8")
MIGRATIONS = [(int(m.group(1)), m.group(2), re.findall(r"r'''(.*?)'''", m.group(3), re.S))
              for m in re.finditer(r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],", mig_text, re.S)]

fails = []; n_pass = 0
def check(cond, msg):
    global n_pass
    print(("PASS " if cond else "FAIL ") + msg)
    if cond: n_pass += 1
    else: fails.append(msg)

NEW = ["knowledgeExists", "experienceExists", "knowledgeLinkExists", "experienceLinkExists",
       "insertKnowledgeLink", "insertExperienceLink", "deleteKnowledgeLink", "deleteExperienceLink",
       "skillsForKnowledge", "skillsForExperience", "idExists", "changes"]
check(all(k in SQL for k in NEW), "all relationship SQL constants exist in skill_sql.dart")
check([v for v, _, _ in MIGRATIONS] == [1, 2] and "version: 3" not in mig_text,
      "schema untouched: exactly 2 migrations, no version 3 (schemaVersion stays 2)")
check(not any(re.search(r"(?i)\b(CREATE|ALTER|DROP)\b", SQL[k]) for k in NEW),
      "relationship SQL contains no DDL")
check(all("?" in SQL[k] for k in NEW if k not in ("changes",)), "every relationship statement uses ? placeholders")
dart = (LIB / "skill_repository.dart").read_text(encoding="utf-8")
body = dart[dart.index("// Relationships (PART 2D-A)"):dart.index("// Controlled deletion")]
check(not re.search(r"db\.(execute|select)\(\s*'[^']*\$", body), "no string-interpolated SQL in the relationship code")
check(re.search(r"INSERT OR (IGNORE|REPLACE)", SQL["insertKnowledgeLink"] + SQL["insertExperienceLink"]) is None,
      "inserts are plain INSERT (idempotency comes from the existence pre-check, PK is the safety net)")

def migrate(db):
    for v, desc, stmts in MIGRATIONS:
        if db.execute("PRAGMA user_version").fetchone()[0] >= v: continue
        db.execute("BEGIN IMMEDIATE")
        for s in stmts: db.execute(s)
        db.execute("INSERT INTO schema_migrations VALUES (?,?,?)", (v, desc, "2026-01-01T00:00:00Z"))
        db.execute(f"PRAGMA user_version = {v}"); db.execute("COMMIT")

def open_db(path=":memory:"):
    db = sqlite3.connect(path, isolation_level=None); db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys = ON")
    if path != ":memory:": db.execute("PRAGMA journal_mode = WAL")
    migrate(db); return db

class Err(Exception): pass
class Validation(Err): pass
class SkillNotFound(Err): pass
class TargetNotFound(Err):
    def __init__(self, kind, id): super().__init__(kind, id); self.kind = kind; self.id = id
class StorageErr(Err): pass

ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:\-]*$")
def fmt(t):
    t = t.astimezone(timezone.utc)
    return t.strftime("%Y-%m-%dT%H:%M:%S.") + f"{t.microsecond // 1000:03d}Z"

class Links:
    def __init__(self, db, clock): self.db = db; self.clock = clock
    def v_id(self, i):
        i = i.strip()
        if not i or len(i) > 64 or not ID_RE.match(i): raise Validation(i)
        return i
    def write(self, fn):
        try: self.db.execute("BEGIN IMMEDIATE")
        except Exception as e: raise StorageErr(e)
        try:
            r = fn(); self.db.execute("COMMIT"); return r
        except Err:
            self._rb(); raise
        except Exception as e:
            self._rb(); raise StorageErr(e)
    def _rb(self):
        try: self.db.execute("ROLLBACK")
        except Exception: pass
    def exists(self, sql, i): return self.db.execute(sql, (i,)).fetchone() is not None
    def _set(self, s, t, kind, ex, lex, ins, hook=None):
        s = self.v_id(s); t = self.v_id(t)
        def body():
            if not self.exists(SQL["idExists"], s): raise SkillNotFound(s)
            if not self.exists(SQL[ex], t): raise TargetNotFound(kind, t)
            if self.db.execute(SQL[lex], (s, t)).fetchone(): return False
            self.db.execute(SQL[ins], (s, t, fmt(self.clock())))
            if self.db.execute(SQL["changes"]).fetchone()["c"] != 1: raise StorageErr("changes")
            if hook: hook()
            return True
        return self.write(body)
    def _rm(self, s, t, kind, ex, dele):
        s = self.v_id(s); t = self.v_id(t)
        def body():
            if not self.exists(SQL["idExists"], s): raise SkillNotFound(s)
            if not self.exists(SQL[ex], t): raise TargetNotFound(kind, t)
            self.db.execute(SQL[dele], (s, t))
            n = self.db.execute(SQL["changes"]).fetchone()["c"]
            if n > 1: raise StorageErr("n>1")
            return n == 1
        return self.write(body)
    def _for(self, t, kind, ex, lst):
        t = self.v_id(t)
        if not self.exists(SQL[ex], t): raise TargetNotFound(kind, t)
        return [r["id"] for r in self.db.execute(SQL[lst], (t,))]
    def link_knowledge(self, s, k, hook=None): return self._set(s, k, "knowledge", "knowledgeExists", "knowledgeLinkExists", "insertKnowledgeLink", hook)
    def unlink_knowledge(self, s, k): return self._rm(s, k, "knowledge", "knowledgeExists", "deleteKnowledgeLink")
    def link_experience(self, s, e, hook=None): return self._set(s, e, "experience", "experienceExists", "experienceLinkExists", "insertExperienceLink", hook)
    def unlink_experience(self, s, e): return self._rm(s, e, "experience", "experienceExists", "deleteExperienceLink")
    def skills_for_knowledge(self, k): return self._for(k, "knowledge", "knowledgeExists", "skillsForKnowledge")
    def skills_for_experience(self, e): return self._for(e, "experience", "experienceExists", "skillsForExperience")

def raises(exc, fn):
    try: fn()
    except exc: return True
    except Exception as e: print("   unexpected:", type(e).__name__, e); return False
    return False

class Clock:
    def __init__(self): self.t = datetime(2026, 11, 19, 20, 0, 0, tzinfo=timezone.utc)
    def __call__(self): return self.t
    def tick(self, ms=1000): self.t += timedelta(milliseconds=ms)

NOW = "2026-11-19T20:00:00.000Z"
def seed(db):
    for i, n in (("s1", "Skill One"), ("s2", "Skill Two"), ("s3", "Skill Three")):
        db.execute(SQL["insert"], (i, n, "", "", "procedure", "user", "active", NOW, NOW, "{}"))
    for i in ("k1", "k2"):
        db.execute(KN["insert"], (i, "T" + i, "C" + i, "note", "user", "active", NOW, NOW, "{}"))
    for i in ("e1", "e2"):
        db.execute(EX["insert"], (i, None, None, "T" + i, "C" + i, "", "lesson", "user", "proposed", NOW, NOW, "{}"))
def fresh():
    db = open_db(); seed(db); c = Clock(); return db, c, Links(db, c)
def cnt(db, t): return db.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0]

# ---- successful linking / unlinking
db, c, L = fresh()
check(L.link_knowledge("s1", "k1") is True, "linkKnowledge returns true when the link is created")
check(L.link_experience("s1", "e1") is True, "linkExperience returns true when the link is created")
check(db.execute("SELECT skill_id, knowledge_id FROM skill_knowledge").fetchall()[0][:] == ("s1", "k1"), "skill_knowledge row stored")
check(db.execute("SELECT skill_id, experience_id FROM skill_experiences").fetchall()[0][:] == ("s1", "e1"), "skill_experiences row stored")
check(db.execute("SELECT created_at FROM skill_knowledge").fetchone()[0] == NOW, "link created_at is UTC ISO-8601 with milliseconds")
check(L.skills_for_knowledge("k1") == ["s1"] and L.skills_for_experience("e1") == ["s1"], "skillsForKnowledge / skillsForExperience list the skill")
check(L.unlink_knowledge("s1", "k1") is True and L.unlink_experience("s1", "e1") is True, "unlink returns true when a link was removed")
check(cnt(db, "skill_knowledge") == 0 and cnt(db, "skill_experiences") == 0, "links gone after unlink")
check(cnt(db, "skills") == 3 and cnt(db, "knowledge") == 2 and cnt(db, "experiences") == 2,
      "unlinking never deletes skill, knowledge or experience")

# ---- repeated linking idempotent, duplicates prevented
db, c, L = fresh()
check(L.link_knowledge("s1", "k1") is True and L.link_knowledge("s1", "k1") is False and L.link_knowledge("s1", "k1") is False,
      "repeated linkKnowledge: first true, then false, no error")
check(cnt(db, "skill_knowledge") == 1, "repeated linkKnowledge leaves exactly one row (no duplicate)")
check(L.link_experience("s1", "e1") is True and L.link_experience("s1", "e1") is False, "repeated linkExperience idempotent")
check(cnt(db, "skill_experiences") == 1, "repeated linkExperience leaves exactly one row")
c.tick(); L.link_knowledge("s1", "k1")
check(db.execute("SELECT created_at FROM skill_knowledge").fetchone()[0] == NOW, "re-link does not rewrite created_at")
check(raises(sqlite3.IntegrityError, lambda: db.execute(SQL["insertKnowledgeLink"], ("s1", "k1", NOW))),
      "database PRIMARY KEY itself rejects a duplicate skill_knowledge row (safety net)")
check(raises(sqlite3.IntegrityError, lambda: db.execute(SQL["insertExperienceLink"], ("s1", "e1", NOW))),
      "database PRIMARY KEY itself rejects a duplicate skill_experiences row")
check(L.unlink_knowledge("s1", "k1") is True and L.unlink_knowledge("s1", "k1") is False, "repeated unlink: true then false, no error")
check(L.unlink_experience("s1", "e1") is True and L.unlink_experience("s1", "e1") is False, "repeated unlinkExperience: true then false")
check(L.unlink_knowledge("s2", "k2") is False, "unlinking a never-linked (existing) pair returns false")

# ---- missing records
db, c, L = fresh()
check(raises(SkillNotFound, lambda: L.link_knowledge("nope", "k1")), "link knowledge: missing skill -> SkillNotFound")
check(raises(SkillNotFound, lambda: L.link_experience("nope", "e1")), "link experience: missing skill -> SkillNotFound")
check(raises(SkillNotFound, lambda: L.unlink_knowledge("nope", "k1")), "unlink knowledge: missing skill -> SkillNotFound")
check(raises(SkillNotFound, lambda: L.unlink_experience("nope", "e1")), "unlink experience: missing skill -> SkillNotFound")
def tnf(fn, kind, id):
    try: fn()
    except TargetNotFound as e: return e.kind == kind and e.id == id
    except Exception: return False
    return False
check(tnf(lambda: L.link_knowledge("s1", "nope"), "knowledge", "nope"), "link: missing knowledge -> TargetNotFound(knowledge)")
check(tnf(lambda: L.link_experience("s1", "nope"), "experience", "nope"), "link: missing experience -> TargetNotFound(experience)")
check(tnf(lambda: L.unlink_knowledge("s1", "nope"), "knowledge", "nope"), "unlink: missing knowledge -> TargetNotFound")
check(tnf(lambda: L.unlink_experience("s1", "nope"), "experience", "nope"), "unlink: missing experience -> TargetNotFound")
check(tnf(lambda: L.skills_for_knowledge("nope"), "knowledge", "nope"), "skillsForKnowledge: missing knowledge -> TargetNotFound")
check(tnf(lambda: L.skills_for_experience("nope"), "experience", "nope"), "skillsForExperience: missing experience -> TargetNotFound")
check(raises(SkillNotFound, lambda: L.link_knowledge("nope", "nope")), "both missing: the skill is reported first")
check(cnt(db, "skill_knowledge") == 0 and cnt(db, "skill_experiences") == 0, "failed operations wrote nothing")
check(L.skills_for_knowledge("k2") == [] and L.skills_for_experience("e2") == [], "existing item with no skills -> empty list")
check(db.execute("PRAGMA foreign_keys").fetchone()[0] == 1, "foreign_keys is ON")
check(raises(sqlite3.IntegrityError, lambda: db.execute(SQL["insertKnowledgeLink"], ("s1", "ghost", NOW))),
      "FK safety net: raw insert of a link to a missing knowledge row is refused by SQLite")
check(raises(sqlite3.IntegrityError, lambda: db.execute(SQL["insertExperienceLink"], ("ghost", "e1", NOW))),
      "FK safety net: raw insert of a link from a missing skill is refused by SQLite")

# ---- invalid input
db, c, L = fresh()
for bad in ("", "   ", "a b", "x/y", "a" * 65, "-x"):
    check(raises(Validation, lambda b=bad: L.link_knowledge(b, "k1")) and raises(Validation, lambda b=bad: L.unlink_experience("s1", b)),
          f"invalid id {bad[:12]!r} -> Validation before touching the database")
check(raises(Validation, lambda: L.skills_for_knowledge("")) and raises(Validation, lambda: L.skills_for_experience(" ")), "list with empty id -> Validation")
check(L.link_knowledge("  s1  ", " k1 ") is True and cnt(db, "skill_knowledge") == 1, "ids are trimmed")
check(db.execute(SQL["knowledgeExists"] + " AND 1", ("k1'; DROP TABLE skills; --",)).fetchall() == [], "injection text is just a non-matching parameter")
check(cnt(db, "skills") == 3, "skills table intact after injection-style id")

# ---- ordering, many-to-many, listing
db, c, L = fresh()
L.link_knowledge("s2", "k1"); c.tick(); L.link_knowledge("s1", "k1"); c.tick(); L.link_knowledge("s3", "k1")
check(L.skills_for_knowledge("k1") == ["s2", "s1", "s3"], "skillsForKnowledge: oldest link first")
c.tick(0); L.link_experience("s3", "e1"); L.link_experience("s1", "e1")
check(L.skills_for_experience("e1") == ["s1", "s3"] or L.skills_for_experience("e1") == ["s3", "s1"], "skillsForExperience returns both skills")
db2, c2, L2 = fresh(); c2.tick(0)
for s in ("s3", "s1", "s2"): L2.link_experience(s, "e1")
check(L2.skills_for_experience("e1") == ["s1", "s2", "s3"], "equal link timestamps -> deterministic order by skill id")
L.link_knowledge("s1", "k2")
check(L.skills_for_knowledge("k2") == ["s1"] and "s1" in L.skills_for_knowledge("k1"), "N:N: one skill linked to several knowledge items")
L.unlink_knowledge("s1", "k1")
check(L.skills_for_knowledge("k1") == ["s2", "s3"] and L.skills_for_knowledge("k2") == ["s1"], "unlink affects only that pair")
check(L.skills_for_knowledge("k1") != [] and all(isinstance(x, str) for x in L.skills_for_knowledge("k1")), "listing returns skills")
row = db.execute(SQL["skillsForKnowledge"], ("k1",)).fetchone()
check(set(row.keys()) == {"id", "name", "description", "content", "type", "source", "status", "created_at", "updated_at", "metadata"},
      "list SQL returns every skills column (full skill rows)")
db.execute("UPDATE skills SET status='archived' WHERE id='s2'")
check("s2" in L.skills_for_knowledge("k1") and L.link_experience("s2", "e2") is True, "archived skills are still listed and linkable")

# ---- CASCADE preserved, other tables untouched
db, c, L = fresh()
L.link_knowledge("s1", "k1"); L.link_knowledge("s2", "k1"); L.link_experience("s1", "e1")
db.execute("DELETE FROM knowledge WHERE id='k1'")
check(cnt(db, "skill_knowledge") == 0 and cnt(db, "skills") == 3, "CASCADE: deleting knowledge removes its links, never the skills")
L.link_experience("s2", "e1")
db.execute("DELETE FROM experiences WHERE id='e1'")
check(cnt(db, "skill_experiences") == 0 and cnt(db, "skills") == 3, "CASCADE: deleting an experience removes its links, never the skills")
db, c, L = fresh()
L.link_knowledge("s1", "k1"); L.link_knowledge("s1", "k2"); L.link_experience("s1", "e1")
db.execute("DELETE FROM skills WHERE id='s1'")
check(cnt(db, "skill_knowledge") == 0 and cnt(db, "skill_experiences") == 0 and cnt(db, "knowledge") == 2 and cnt(db, "experiences") == 2,
      "CASCADE: deleting a skill removes its links, never knowledge or experiences")
check(db.execute("PRAGMA foreign_key_check").fetchall() == [] and db.execute("PRAGMA integrity_check").fetchone()[0] == "ok",
      "foreign_key_check and integrity_check clean")

# ---- updated_at of the linked records untouched
db, c, L = fresh()
before = [tuple(r) for r in db.execute("SELECT id, updated_at FROM skills UNION ALL SELECT id, updated_at FROM knowledge UNION ALL SELECT id, updated_at FROM experiences ORDER BY 1")]
c.tick(60000); L.link_knowledge("s1", "k1"); L.link_experience("s1", "e1"); L.unlink_knowledge("s1", "k1")
after = [tuple(r) for r in db.execute("SELECT id, updated_at FROM skills UNION ALL SELECT id, updated_at FROM knowledge UNION ALL SELECT id, updated_at FROM experiences ORDER BY 1")]
check(before == after, "linking/unlinking does not modify the linked records (updated_at unchanged)")

# ---- transactions and rollback
db, c, L = fresh()
check(raises(StorageErr, lambda: L.link_knowledge("s1", "k1", hook=lambda: (_ for _ in ()).throw(RuntimeError("boom")))),
      "failure after the INSERT -> StorageErr")
check(cnt(db, "skill_knowledge") == 0, "rollback: the inserted link was undone")
check(db.in_transaction is False, "no transaction left open after the failure")
check(L.link_knowledge("s1", "k1") is True, "repository still works after a rolled-back failure")
db.execute("CREATE TRIGGER t_fail BEFORE INSERT ON skill_experiences BEGIN SELECT RAISE(ABORT, 'forced'); END")
check(raises(StorageErr, lambda: L.link_experience("s1", "e1")), "database error during link -> StorageErr (not swallowed)")
check(cnt(db, "skill_experiences") == 0 and cnt(db, "skill_knowledge") == 1 and db.in_transaction is False,
      "rollback leaves earlier committed links intact and no open transaction")
db.execute("DROP TRIGGER t_fail")
check(L.link_experience("s1", "e1") is True, "link works again once the fault is removed")
db.execute("CREATE TRIGGER t_fail2 BEFORE DELETE ON skill_knowledge BEGIN SELECT RAISE(ABORT, 'forced'); END")
check(raises(StorageErr, lambda: L.unlink_knowledge("s1", "k1")) and cnt(db, "skill_knowledge") == 1, "failing unlink is rolled back; link kept")
db.execute("DROP TRIGGER t_fail2")
db.execute("BEGIN IMMEDIATE")
check(raises(StorageErr, lambda: L.link_knowledge("s2", "k2")), "BEGIN failure (transaction already open) -> StorageErr")
db.execute("ROLLBACK")

# ---- cross-repository consistency (same connection)
db, c, L = fresh()
L.link_knowledge("s1", "k1"); L.link_experience("s1", "e1")
check(db.execute(KN["countSkillLinks"], ("k1",)).fetchone()["c"] == 1, "Knowledge SQL (countSkillLinks) sees the link made by Skills")
check([r[0] for r in db.execute(SQL["linkedKnowledgeIds"], ("s1",))] == ["k1"] and
      [r[0] for r in db.execute(SQL["linkedExperienceIds"], ("s1",))] == ["e1"], "existing read-only linkedKnowledgeIds / linkedExperienceIds agree")
check(db.execute(EX["countSkillLinks"], ("e1",)).fetchone()[0] == 1, "Experiences SQL (skill link count) sees the link")
check(db.execute("SELECT COUNT(*) FROM knowledge WHERE id='k1'").fetchone()[0] == 1, "knowledge row unaffected")
check(KN["idExists"] == SQL["knowledgeExists"] and EX["idExists"] == SQL["experienceExists"],
      "existence SQL is identical to the Knowledge / Experiences repositories' own")
L.unlink_knowledge("s1", "k1")
check(db.execute(KN["countSkillLinks"], ("k1",)).fetchone()["c"] == 0, "after unlink, Knowledge deletion guard sees no skill links")
check(db.execute("SELECT COUNT(*) FROM knowledge_memories").fetchone()[0] == 0, "knowledge_memories untouched")

# ---- persistence on a real WAL file
tmp = tempfile.mkdtemp()
try:
    path = os.path.join(tmp, "idrici_brain.db")
    db = open_db(path); seed(db); c = Clock(); L = Links(db, c)
    L.link_knowledge("s1", "k1"); L.link_knowledge("s2", "k1"); L.link_experience("s1", "e1"); L.link_experience("s3", "e2")
    L.unlink_knowledge("s2", "k1")
    db.execute("BEGIN IMMEDIATE"); db.execute(SQL["insertKnowledgeLink"], ("s3", "k2", NOW))  # never committed
    check(db.execute("PRAGMA journal_mode").fetchone()[0] == "wal", "file database runs in WAL mode")
    db.close()
    db = open_db(path); L = Links(db, Clock())
    check(L.skills_for_knowledge("k1") == ["s1"], "knowledge links persist after close/reopen (and unlink persisted)")
    check(L.skills_for_experience("e1") == ["s1"] and L.skills_for_experience("e2") == ["s3"], "experience links persist after reopen")
    check(L.skills_for_knowledge("k2") == [], "uncommitted link was lost, not persisted")
    check(L.link_knowledge("s1", "k1") is False, "re-linking after reopen is still idempotent")
    check(db.execute("PRAGMA user_version").fetchone()[0] == 2 and db.execute("PRAGMA foreign_keys").fetchone()[0] == 1,
          "schema version still 2 after reopen; foreign_keys ON")
    db.close()
finally:
    shutil.rmtree(tmp, ignore_errors=True)

print(f"\n{n_pass} PASS, {len(fails)} FAIL")
if fails:
    for f in fails: print("FAILED:", f)
    sys.exit(1)
print("ALL CHECKS PASSED")
