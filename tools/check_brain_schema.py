#!/usr/bin/env python3
"""Run the Idrici Brain migrations with REAL SQLite (Python's sqlite3).

Extracts the raw triple-quoted SQL statements from
android_app/lib/brain/brain_migrations.dart and replays them the way
BrainMigrator does (transaction, migration log, user_version), then checks
the result. This validates the SQL only — not the Dart code.

Usage: python tools/check_brain_schema.py
"""
import re
import sqlite3
import sys
from pathlib import Path

SRC = Path(__file__).resolve().parents[1] / "android_app/lib/brain/brain_migrations.dart"
text = SRC.read_text(encoding="utf-8")

migrations = []
for m in re.finditer(
    r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],",
    text, re.S,
):
    stmts = re.findall(r"r'''(.*?)'''", m.group(3), re.S)
    migrations.append((int(m.group(1)), m.group(2), stmts))

fail = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond:
        fail.append(msg)

check(len(migrations) >= 1, f"found {len(migrations)} migration(s) in the Dart file")
check([v for v, _, _ in migrations] == list(range(1, len(migrations) + 1)),
      "versions are contiguous from 1")
check(all(s for _, _, s in migrations), "no empty migration")

def run(db, upto=None):
    for v, desc, stmts in migrations:
        if upto is not None and v > upto:
            break
        if db.execute("PRAGMA user_version").fetchone()[0] >= v:
            continue
        db.execute("BEGIN IMMEDIATE")
        try:
            for s in stmts:
                db.execute(s)
            db.execute("INSERT INTO schema_migrations VALUES (?,?,?)",
                       (v, desc, "2026-01-01T00:00:00Z"))
            db.execute(f"PRAGMA user_version = {v}")
            db.execute("COMMIT")
        except Exception:
            db.execute("ROLLBACK")
            raise

db = sqlite3.connect(":memory:", isolation_level=None)
db.execute("PRAGMA foreign_keys = ON")
run(db)
latest = migrations[-1][0]
check(db.execute("PRAGMA user_version").fetchone()[0] == latest, f"user_version == {latest}")
tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
check({"schema_migrations", "brain_meta"} <= tables, f"tables present: {sorted(tables)}")
bid = db.execute("SELECT value FROM brain_meta WHERE key='brain_id'").fetchone()[0]
check(re.fullmatch(r"[0-9a-f]{32}", bid) is not None, f"brain_id is 32 hex chars ({bid})")
ca = db.execute("SELECT value FROM brain_meta WHERE key='created_at'").fetchone()[0]
check(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", ca) is not None, f"created_at ISO-8601 ({ca})")
check(db.execute("SELECT COUNT(*) FROM schema_migrations").fetchone()[0] == latest, "migration log has one row per version")
run(db)
check(db.execute("SELECT value FROM brain_meta WHERE key='brain_id'").fetchone()[0] == bid
      and db.execute("SELECT COUNT(*) FROM schema_migrations").fetchone()[0] == latest,
      "second run is a no-op")

# rollback behaviour
db2 = sqlite3.connect(":memory:", isolation_level=None)
db2.execute("BEGIN IMMEDIATE")
db2.execute("CREATE TABLE half (id INTEGER)")
db2.execute("PRAGMA user_version = 7")
db2.execute("ROLLBACK")
check(db2.execute("PRAGMA user_version").fetchone()[0] == 0
      and db2.execute("SELECT COUNT(*) FROM sqlite_master").fetchone()[0] == 0,
      "DDL + user_version roll back together")

# ---- file-based behaviour (mirrors BrainDatabase.openFile / detectVersion) ----
import os, shutil, tempfile

tmp = tempfile.mkdtemp(prefix="idrici_brain_")
fpath = os.path.join(tmp, "brain.db")
try:
    check(not os.path.exists(fpath), "file db: absent before first open")
    f = sqlite3.connect(fpath, isolation_level=None)
    f.execute("PRAGMA foreign_keys = ON")
    f.execute("PRAGMA busy_timeout = 5000")
    mode = f.execute("PRAGMA journal_mode = WAL").fetchone()[0]
    check(mode == "wal", f"file db: WAL enabled ({mode})")
    run(f)
    fid = f.execute("SELECT value FROM brain_meta WHERE key='brain_id'").fetchone()[0]
    f.close()
    check(os.path.exists(fpath), "file db: created on first open")

    # reopen -> same brain_id, same version, no re-migration
    f = sqlite3.connect(fpath, isolation_level=None)
    check(f.execute("PRAGMA user_version").fetchone()[0] == latest, "file db: version persisted after close/reopen")
    run(f)
    check(f.execute("SELECT value FROM brain_meta WHERE key='brain_id'").fetchone()[0] == fid, "file db: brain_id stable across reopen")
    f.close()

    # read-only version detection must not modify the file
    before = os.path.getmtime(fpath), os.path.getsize(fpath)
    ro = sqlite3.connect(f"file:{fpath}?mode=ro", uri=True)
    ver = ro.execute("PRAGMA user_version").fetchone()[0]
    ro.close()
    check(ver == latest and (os.path.getmtime(fpath), os.path.getsize(fpath)) == before,
          "file db: read-only version detection, file unchanged")
    missing = os.path.join(tmp, "nope.db")
    try:
        sqlite3.connect(f"file:{missing}?mode=ro", uri=True).execute("PRAGMA user_version")
        absent_ok = False
    except sqlite3.OperationalError:
        absent_ok = True
    check(absent_ok and not os.path.exists(missing), "file db: read-only open of a missing file does not create it")

    # backup copy after checkpoint is itself a valid database
    f = sqlite3.connect(fpath, isolation_level=None)
    f.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    f.close()
    shutil.copyfile(fpath, fpath + ".pre-v1.bak")
    b = sqlite3.connect(fpath + ".pre-v1.bak")
    check(b.execute("PRAGMA user_version").fetchone()[0] == latest
          and b.execute("SELECT value FROM brain_meta WHERE key='brain_id'").fetchone()[0] == fid,
          "file db: pre-migration backup copy is a valid brain")
    b.close()

    # non-SQLite file must fail to open as a database
    junk = os.path.join(tmp, "junk.db")
    with open(junk, "w") as fh:
        fh.write("this is definitely not a database" * 20)
    try:
        sqlite3.connect(junk).execute("PRAGMA user_version").fetchone()
        junk_fails = False
    except sqlite3.DatabaseError:
        junk_fails = True
    check(junk_fails, "file db: non-SQLite file is rejected")
finally:
    shutil.rmtree(tmp, ignore_errors=True)


# ---------------------------------------------------------------------------
# Part 2B: v2 schema (entities, constraints, relationships, indexes, upgrade)
# ---------------------------------------------------------------------------
print("\n-- v2 schema --")
ENTITIES = ["projects", "tasks", "memories", "knowledge", "experiences", "skills"]
LINKS = ["knowledge_memories", "skill_knowledge", "skill_experiences"]

def fresh():
    d = sqlite3.connect(":memory:", isolation_level=None)
    d.execute("PRAGMA foreign_keys = ON")
    run(d)
    return d

def cols(d, t):
    return {r[1] for r in d.execute(f"PRAGMA table_info({t})")}

def rejects(d, sql, params=()):
    try:
        d.execute(sql, params)
        return False
    except sqlite3.IntegrityError:
        return True

def count(d, t):
    return d.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0]

d = fresh()
check(latest >= 2, f"latest version is {latest} (>= 2)")
tabs = {r[0] for r in d.execute("SELECT name FROM sqlite_master WHERE type='table'")}
check(set(ENTITIES + LINKS) <= tabs, "all entity and link tables exist")

common = {"id", "created_at", "updated_at", "metadata"}
req = {
    "memories": common | {"content", "type", "source", "status", "project_id"},
    "knowledge": common | {"title", "content", "type", "source", "status"},
    "experiences": common | {"title", "content", "outcome", "type", "source", "status", "project_id", "task_id"},
    "skills": common | {"name", "description", "content", "type", "source", "status"},
    "tasks": common | {"title", "status", "project_id"},
    "projects": common | {"name", "description", "status"},
}
for tname, need in req.items():
    check(need <= cols(d, tname), f"{tname}: required columns present")

d.execute("INSERT INTO memories (content) VALUES ('hello')")
r = d.execute("SELECT id, status, source, metadata, created_at, updated_at FROM memories").fetchone()
check(re.fullmatch(r"[0-9a-f]{32}", r[0]) is not None, "defaults: generated 32-hex id")
check(r[1] == "active" and r[2] == "user" and r[3] == "{}", "defaults: status/source/metadata")
check(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", r[4]) is not None and r[4] == r[5],
      "defaults: ISO-8601 UTC created_at/updated_at")
d.execute("INSERT INTO experiences (title, content) VALUES ('t','c')")
check(d.execute("SELECT status FROM experiences").fetchone()[0] == "proposed",
      "experience defaults to 'proposed' (never verified)")

bad = [
    ("memory blank content", "INSERT INTO memories (content) VALUES ('   ')"),
    ("memory NULL content", "INSERT INTO memories (content) VALUES (NULL)"),
    ("memory bad source", "INSERT INTO memories (content, source) VALUES ('x','bogus')"),
    ("memory bad status", "INSERT INTO memories (content, status) VALUES ('x','bogus')"),
    ("memory invalid JSON metadata", "INSERT INTO memories (content, metadata) VALUES ('x','not json')"),
    ("memory empty type", "INSERT INTO memories (content, type) VALUES ('x','')"),
    ("memory type > 40 chars", "INSERT INTO memories (content, type) VALUES ('x', '" + "a" * 41 + "')"),
    ("knowledge empty title", "INSERT INTO knowledge (title, content) VALUES ('','x')"),
    ("knowledge blank content", "INSERT INTO knowledge (title, content) VALUES ('t',' ')"),
    ("experience bad status", "INSERT INTO experiences (title, content, status) VALUES ('t','c','bogus')"),
    ("skill blank name", "INSERT INTO skills (name) VALUES ('  ')"),
    ("task bad status", "INSERT INTO tasks (title, status) VALUES ('t','bogus')"),
    ("project bad status", "INSERT INTO projects (name, status) VALUES ('p','bogus')"),
    ("project blank name", "INSERT INTO projects (name) VALUES (' ')"),
    ("empty id", "INSERT INTO memories (id, content) VALUES ('', 'x')"),
]
for label, sql in bad:
    check(rejects(d, sql), f"constraint rejects: {label}")

d.execute("INSERT INTO memories (id, content) VALUES ('a','x')")
check(rejects(d, "INSERT INTO memories (id, content) VALUES ('a','y')"), "duplicate id rejected")
d.execute("INSERT INTO memories (content) VALUES ('same')")
d.execute("INSERT INTO memories (content) VALUES ('same')")
n_all = count(d, "memories")
n_ids = d.execute("SELECT COUNT(DISTINCT id) FROM memories").fetchone()[0]
check(n_all == n_ids, "generated ids are unique (identical content allowed in memories)")
d.execute("INSERT INTO skills (name) VALUES ('Deploy')")
check(rejects(d, "INSERT INTO skills (name) VALUES (' deploy ')"), "skill name unique, case/space-insensitive")

# foreign keys
check(rejects(d, "INSERT INTO memories (content, project_id) VALUES ('x','nope')"), "FK: memory.project_id")
check(rejects(d, "INSERT INTO tasks (title, project_id) VALUES ('x','nope')"), "FK: task.project_id")
check(rejects(d, "INSERT INTO experiences (title, content, task_id) VALUES ('t','c','nope')"), "FK: experience.task_id")
check(rejects(d, "INSERT INTO experiences (title, content, project_id) VALUES ('t','c','nope')"), "FK: experience.project_id")
check(rejects(d, "INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('k','m')"), "FK: knowledge_memories")
check(rejects(d, "INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES ('s','k')"), "FK: skill_knowledge")
check(rejects(d, "INSERT INTO skill_experiences (skill_id, experience_id) VALUES ('s','e')"), "FK: skill_experiences")

# relationship behaviour
d = fresh()
d.execute("INSERT INTO projects (id, name) VALUES ('p','P')")
d.execute("INSERT INTO tasks (id, title, project_id) VALUES ('t','T','p')")
d.execute("INSERT INTO memories (id, content, project_id) VALUES ('m','x','p')")
d.execute("INSERT INTO knowledge (id, title, content) VALUES ('k','t','c')")
d.execute("INSERT INTO experiences (id, title, content, project_id, task_id) VALUES ('e','t','c','p','t')")
d.execute("INSERT INTO skills (id, name) VALUES ('s','S')")
d.execute("INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('k','m')")
d.execute("INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES ('s','k')")
d.execute("INSERT INTO skill_experiences (skill_id, experience_id) VALUES ('s','e')")
check(rejects(d, "INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('k','m')"), "link table rejects duplicate pair")
d.execute("DELETE FROM projects WHERE id='p'")
check(d.execute("SELECT project_id FROM memories WHERE id='m'").fetchone()[0] is None
      and d.execute("SELECT project_id FROM tasks WHERE id='t'").fetchone()[0] is None
      and d.execute("SELECT project_id, task_id FROM experiences WHERE id='e'").fetchone() == (None, "t"),
      "deleting a project keeps memories/tasks/experiences (project_id -> NULL)")
d.execute("DELETE FROM memories WHERE id='m'")
check(count(d, "knowledge_memories") == 0 and count(d, "knowledge") == 1,
      "deleting a memory removes only its knowledge link")
d.execute("DELETE FROM skills WHERE id='s'")
check(count(d, "skill_knowledge") == 0 and count(d, "skill_experiences") == 0
      and count(d, "knowledge") == 1 and count(d, "experiences") == 1,
      "deleting a skill removes only its links")

# indexes
idx = {r[0] for r in d.execute("SELECT name FROM sqlite_master WHERE type='index' AND name LIKE 'idx_%'")}
need_idx = {
    "idx_projects_status", "idx_tasks_project", "idx_tasks_status",
    "idx_memories_project", "idx_memories_status_updated",
    "idx_knowledge_status_updated", "idx_knowledge_memories_memory",
    "idx_experiences_project", "idx_experiences_task", "idx_experiences_status_updated",
    "idx_skills_name", "idx_skill_knowledge_knowledge", "idx_skill_experiences_experience",
}
check(need_idx <= idx, f"all {len(need_idx)} expected indexes exist")
plan = " ".join(str(r) for r in d.execute(
    "EXPLAIN QUERY PLAN SELECT * FROM memories WHERE project_id = 'p'"))
check("idx_memories_project" in plan, "query on memories.project_id uses its index")
plan = " ".join(str(r) for r in d.execute(
    "EXPLAIN QUERY PLAN SELECT * FROM experiences WHERE task_id = 't'"))
check("idx_experiences_task" in plan, "query on experiences.task_id uses its index")

# migration v1 -> v2 preserves data
if latest >= 2:
    old = sqlite3.connect(":memory:", isolation_level=None)
    old.execute("PRAGMA foreign_keys = ON")
    run(old, upto=1)
    check(old.execute("PRAGMA user_version").fetchone()[0] == 1
          and "memories" not in {r[0] for r in old.execute("SELECT name FROM sqlite_master")},
          "v1-only database has no v2 tables")
    oid = old.execute("SELECT value FROM brain_meta WHERE key='brain_id'").fetchone()[0]
    old.execute("INSERT INTO brain_meta (key, value) VALUES ('custom','keep-me')")
    run(old)
    check(old.execute("PRAGMA user_version").fetchone()[0] == latest, "v1 -> latest upgrade reaches latest version")
    check(old.execute("SELECT value FROM brain_meta WHERE key='brain_id'").fetchone()[0] == oid
          and old.execute("SELECT value FROM brain_meta WHERE key='custom'").fetchone()[0] == "keep-me",
          "upgrade keeps brain_id and existing brain_meta rows")
    check([r[0] for r in old.execute("SELECT version FROM schema_migrations ORDER BY version")] == list(range(1, latest + 1)),
          "migration log has v1 and v2")

    # file-based upgrade, real file, data written after v2 survives reopen
    tmp2 = tempfile.mkdtemp(prefix="idrici_brain_v2_")
    try:
        fp = os.path.join(tmp2, "brain.db")
        f1 = sqlite3.connect(fp, isolation_level=None)
        f1.execute("PRAGMA journal_mode = WAL")
        run(f1, upto=1)
        fid = f1.execute("SELECT value FROM brain_meta WHERE key='brain_id'").fetchone()[0]
        f1.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        f1.close()
        shutil.copyfile(fp, fp + ".pre-v1.bak")
        f2 = sqlite3.connect(fp, isolation_level=None)
        f2.execute("PRAGMA foreign_keys = ON")
        run(f2)
        f2.execute("INSERT INTO memories (id, content) VALUES ('m1','persisted')")
        f2.close()
        f3 = sqlite3.connect(fp, isolation_level=None)
        run(f3)  # reopen: must not migrate again or recreate
        check(f3.execute("SELECT content FROM memories WHERE id='m1'").fetchone()[0] == "persisted"
              and f3.execute("SELECT value FROM brain_meta WHERE key='brain_id'").fetchone()[0] == fid
              and f3.execute("SELECT COUNT(*) FROM schema_migrations").fetchone()[0] == latest,
              "file db: v1 file upgraded in place; data persists across reopen; not recreated")
        f3.close()
        b = sqlite3.connect(fp + ".pre-v1.bak")
        check(b.execute("PRAGMA user_version").fetchone()[0] == 1
              and "memories" not in {r[0] for r in b.execute("SELECT name FROM sqlite_master")},
              "file db: pre-v1 backup is an intact v1 database")
        b.close()
    finally:
        shutil.rmtree(tmp2, ignore_errors=True)

print(f"\nSQLite {sqlite3.sqlite_version}")
sys.exit(1 if fail else 0)
