#!/usr/bin/env python3
"""Cross-repository integration check (Part 2C2-B2) with REAL SQLite.

Schema: android_app/lib/brain/brain_migrations.dart (v1+v2), extracted verbatim.
SQL: memory_sql.dart, knowledge_sql.dart, experience_sql.dart, skill_sql.dart,
extracted verbatim, all executed on ONE connection / ONE database file.
Limit: this replays the SQL the four Dart repositories execute; it does not run
the Dart code (no Dart SDK here).
Usage: python3 tools/check_brain_integration.py
"""
import re, sqlite3, sys, tempfile, shutil
from pathlib import Path

LIB = Path(__file__).resolve().parents[1] / "android_app/lib/brain"

def load_sql(name):
    t = (LIB / name).read_text(encoding="utf-8")
    return {m.group(1): m.group(2)
            for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", t, re.S)}

M, K, E, S = (load_sql(f) for f in
              ("memory_sql.dart", "knowledge_sql.dart", "experience_sql.dart", "skill_sql.dart"))
mig = (LIB / "brain_migrations.dart").read_text(encoding="utf-8")
MIGS = [(int(m.group(1)), re.findall(r"r'''(.*?)'''", m.group(3), re.S))
        for m in re.finditer(r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],", mig, re.S)]

fails, n = [], 0
def check(c, msg):
    global n
    print(("PASS " if c else "FAIL ") + msg)
    if c: n += 1
    else: fails.append(msg)

def raises(fn, kind=sqlite3.IntegrityError):
    try: fn()
    except kind: return True
    except Exception: return False
    return False

def open_db(path=":memory:"):
    db = sqlite3.connect(path, isolation_level=None)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys = ON")
    if path != ":memory:": db.execute("PRAGMA journal_mode = WAL")
    if db.execute("PRAGMA user_version").fetchone()[0] == 0:
        for v, stmts in MIGS:
            db.execute("BEGIN IMMEDIATE")
            for s in stmts: db.execute(s)
            db.execute(f"PRAGMA user_version = {v}")
            db.execute("COMMIT")
    return db

T = "2026-11-19T20:00:00.000Z"
def mem(db, id, content="c", project=None, status="active", **kw):
    db.execute(M["insert"], (id, project, content, kw.get("type", "note"), "user", status, T, T, "{}"))
def kno(db, id, title="t", content="c", status="active"):
    db.execute(K["insert"], (id, title, content, "note", "user", status, T, T, "{}"))
def exp(db, id, title="t", content="c", project=None, task=None, status="proposed", outcome=""):
    db.execute(E["insert"], (id, project, task, title, content, outcome, "lesson", "user", status, T, T, "{}"))
def skl(db, id, name="n", status="active"):
    db.execute(S["insert"], (id, name, "", "", "procedure", "user", status, T, T, "{}"))
def cnt(db, table): return db.execute(f"SELECT COUNT(*) FROM {table}").fetchone()[0]

# ---- 1. one schema, four repositories on the same tables
check(len(MIGS) == 2 and "version: 3" not in mig, "schema is exactly v1+v2 (no new migration in 2C2-B2)")
tables_used = {"memory_sql": "memories", "knowledge_sql": "knowledge",
               "experience_sql": "experiences", "skill_sql": "skills"}
db = open_db()
real = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
for f, tbl in tables_used.items():
    txt = (LIB / f"{f}.dart").read_text()
    used = set(re.findall(r"(?:FROM|INTO|UPDATE|JOIN)\s+(\w+)", txt))
    check(used <= real and tbl in used, f"{f}.dart references only real tables {sorted(used)}")
for f in ("memory", "knowledge", "experience", "skill"):
    txt = (LIB / f"{f}_repository.dart").read_text()
    check("sqlite3.open" not in txt and "openInMemory" not in txt and "_brain.raw" in txt,
          f"{f}_repository.dart never opens a database; it uses BrainDatabase.raw")
    # every SQL statement must at least prepare against the real schema
for name, d in (("memory", M), ("knowledge", K), ("experience", E), ("skill", S)):
    ok = True
    for k in ("insert", "selectById", "idExists", "deleteById"):
        try: db.execute("EXPLAIN " + d[k], tuple([None] * d[k].count("?")))
        except Exception as e: ok = False; print("  ", name, k, e)
    check(ok, f"{name}: insert/select/exists/delete prepare against the real schema")

# ---- 2. create / read across repositories on one connection
db = open_db()
db.execute("INSERT INTO projects (id,name) VALUES ('p1','P')")
db.execute("INSERT INTO tasks (id,project_id,title) VALUES ('t1','p1','T')")
mem(db, "m1", "mem one", project="p1"); mem(db, "m2", "mem two")
kno(db, "k1", "know one", "kc"); kno(db, "k2", "know two")
exp(db, "e1", "exp one", "ec", project="p1", task="t1"); exp(db, "e2", "exp two", "ec2")
skl(db, "s1", "Skill One"); skl(db, "s2", "Skill Two")
check([cnt(db, t) for t in ("memories", "knowledge", "experiences", "skills")] == [2, 2, 2, 2],
      "records created through the four repositories' SQL coexist in one database")
for sql, i, col in ((M["selectById"], "m1", "content"), (K["selectById"], "k1", "title"),
                    (E["selectById"], "e1", "title"), (S["selectById"], "s1", "name")):
    check(db.execute(sql, (i,)).fetchone() is not None, f"read back {i} by id ({col})")

# ---- 3. relationships (only those in the schema)
db.execute(K["insertLink"], ("k1", "m1", T))
db.execute("INSERT INTO skill_knowledge (skill_id,knowledge_id) VALUES ('s1','k1')")
db.execute("INSERT INTO skill_experiences (skill_id,experience_id) VALUES ('s1','e1')")
check([r[0] for r in db.execute(K["linkedMemoryIds"], ("k1",))] == ["m1"], "knowledge -> memories link read")
check([r[0] for r in db.execute(K["knowledgeIdsForMemory"], ("m1",))] == ["k1"], "memory -> knowledge reverse read")
check([r[0] for r in db.execute(S["linkedKnowledgeIds"], ("s1",))] == ["k1"], "skill -> knowledge link read")
check([r[0] for r in db.execute(S["linkedExperienceIds"], ("s1",))] == ["e1"], "skill -> experience link read")
check([r[0] for r in db.execute(E["linkedSkillIds"], ("e1",))] == ["s1"], "experience -> skills reverse read")
check(db.execute(M["countLinks"], ("m1",)).fetchone()[0] == 1, "memory link count seen by Memories SQL")
check(db.execute(K["countSkillLinks"], ("k1",)).fetchone()[0] == 1, "skill link count seen by Knowledge SQL")
check(db.execute(E["countSkillLinks"], ("e1",)).fetchone()[0] == 1, "skill link count seen by Experiences SQL")
check(len(db.execute(M["listPrefix"] + " WHERE " + M["whereProject"], ("p1",)).fetchall()) == 1, "filter memories by project")
check(len(db.execute(E["listPrefix"] + " WHERE " + E["whereProject"] + " AND " + E["whereTask"], ("p1", "t1")).fetchall()) == 1,
      "filter experiences by project and task")
check(len(db.execute(K["listPrefix"] + " WHERE " + K["whereLinkedMemory"], ("m1",)).fetchall()) == 1, "filter knowledge by linked memory")

# ---- 4. foreign keys, uniqueness, required fields, invalid input
check(raises(lambda: mem(db, "mx", project="nope")), "FK: memory with unknown project rejected")
check(raises(lambda: exp(db, "ex", task="nope")), "FK: experience with unknown task rejected")
check(raises(lambda: db.execute(K["insertLink"], ("k1", "ghost", T))), "FK: knowledge link to unknown memory rejected")
check(raises(lambda: db.execute("INSERT INTO skill_experiences (skill_id,experience_id) VALUES ('s1','ghost')")),
      "FK: skill link to unknown experience rejected")
check(raises(lambda: mem(db, "m1")), "duplicate memory id rejected")
check(raises(lambda: kno(db, "k1")), "duplicate knowledge id rejected")
check(raises(lambda: exp(db, "e1")), "duplicate experience id rejected")
check(raises(lambda: skl(db, "s1", "other")), "duplicate skill id rejected")
check(raises(lambda: skl(db, "s9", "  skill ONE ")), "duplicate skill name (trim/case) rejected by unique index")
check(raises(lambda: db.execute(K["insertLink"], ("k1", "m1", T))), "duplicate link rejected by composite PK")
check(raises(lambda: mem(db, "mb", content="   ")), "blank memory content rejected")
check(raises(lambda: kno(db, "kb", title=" ")), "blank knowledge title rejected")
check(raises(lambda: exp(db, "eb", status="bogus")), "invalid experience status rejected")
check(raises(lambda: skl(db, "sb", status="deleted")), "invalid skill status rejected")
check(raises(lambda: mem(db, "mt", type="x" * 41)), "memory type > 40 chars rejected")
check(raises(lambda: db.execute("INSERT INTO skills (id,name,metadata) VALUES ('sj','j','{bad')")), "invalid JSON metadata rejected")
check(raises(lambda: db.execute("INSERT INTO memories (id,content) VALUES ('','x')")), "empty id rejected")
check(db.execute("SELECT created_at<=updated_at FROM skills WHERE id='s1'").fetchone()[0] == 1, "dates: created_at <= updated_at")
check(all(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z", r[0]) for r in
          db.execute("SELECT created_at FROM memories UNION ALL SELECT created_at FROM knowledge "
                     "UNION ALL SELECT created_at FROM experiences UNION ALL SELECT created_at FROM skills")),
      "dates: ISO-8601 UTC in all four tables")
check(db.execute("PRAGMA foreign_key_check").fetchall() == [], "PRAGMA foreign_key_check clean")
check(db.execute("PRAGMA integrity_check").fetchone()[0] == "ok", "PRAGMA integrity_check ok")

# ---- 5. update / search
db.execute("UPDATE knowledge SET " + K["setTitle"] + ", " + K["setUpdatedAt"] + " WHERE id='k2'", ("renamed", "2026-11-19T21:00:00.000Z"))
check(db.execute(K["selectById"], ("k2",)).fetchone()["title"] == "renamed", "update knowledge")
like = lambda sql, col: db.execute(sql + " WHERE " + col, ("%100\\%%",) * 3 if col.count("?") == 3 else ("%100\\%%",) * col.count("?"))
mem(db, "m3", "100% sure"); skl(db, "s3", "Sure 100%")
check(len(like(M["listPrefix"], M["whereContentLike"]).fetchall()) == 1, "memory search escapes %")
check(len(like(S["listPrefix"], S["whereTermLike"]).fetchall()) == 1, "skill search escapes %")
check(len(db.execute(E["listPrefix"] + " WHERE " + E["whereTermLike"], ("%ec2%",) * 3).fetchall()) == 1, "experience search")

# ---- 6. controlled deletion and cascade (exactly the schema's rules)
db.execute("DELETE FROM projects WHERE id='p1'")
check(db.execute("SELECT project_id FROM memories WHERE id='m1'").fetchone()[0] is None, "deleting a project: memory.project_id SET NULL, memory kept")
check(db.execute("SELECT project_id,task_id FROM experiences WHERE id='e1'").fetchone()[0] is None, "deleting a project: experience.project_id SET NULL")
db.execute("DELETE FROM tasks WHERE id='t1'")
check(db.execute("SELECT task_id FROM experiences WHERE id='e1'").fetchone()[0] is None, "deleting a task: experience.task_id SET NULL")
db.execute(M["deleteById"], ("m1",))
check(cnt(db, "knowledge_memories") == 0 and db.execute(K["idExists"], ("k1",)).fetchone(), "deleting memory removes link rows only, knowledge kept")
db.execute(S["deleteById"], ("s1",))
check(cnt(db, "skill_knowledge") == 0 and cnt(db, "skill_experiences") == 0, "deleting skill removes its link rows")
check(db.execute(K["idExists"], ("k1",)).fetchone() and db.execute(E["idExists"], ("e1",)).fetchone(),
      "deleting skill never deletes knowledge or experiences")
db.execute("INSERT INTO skill_knowledge (skill_id,knowledge_id) VALUES ('s2','k1')")
db.execute(K["deleteById"], ("k1",))
check(cnt(db, "skill_knowledge") == 0, "deleting knowledge removes skill_knowledge rows (CASCADE)")
check(db.execute("PRAGMA foreign_key_check").fetchall() == [], "foreign_key_check clean after deletions")

# ---- 7. transactions and rollback across repositories
before = [cnt(db, t) for t in ("memories", "knowledge", "experiences", "skills")]
db.execute("BEGIN IMMEDIATE")
mem(db, "tx_m"); kno(db, "tx_k"); exp(db, "tx_e"); skl(db, "tx_s", "tx skill")
db.execute("ROLLBACK")
check([cnt(db, t) for t in ("memories", "knowledge", "experiences", "skills")] == before, "rollback undoes writes in all four tables")
db.execute("BEGIN IMMEDIATE")
try:
    mem(db, "tx_m2"); kno(db, "tx_k2"); skl(db, "tx_s2", "dup"); skl(db, "tx_s3", "DUP")
    ok = False
except sqlite3.IntegrityError:
    ok = True
db.execute("ROLLBACK")
check(ok and [cnt(db, t) for t in ("memories", "knowledge", "experiences", "skills")] == before,
      "error mid-transaction then rollback leaves no partial write")
db.execute("BEGIN IMMEDIATE"); mem(db, "tx_ok"); kno(db, "tx_okk"); db.execute("COMMIT")
check(db.execute(M["idExists"], ("tx_ok",)).fetchone() and db.execute(K["idExists"], ("tx_okk",)).fetchone(), "commit persists writes of two repositories")

# ---- 8. reopening and persistence (real file, WAL)
d = tempfile.mkdtemp()
try:
    p = str(Path(d) / "brain.db")
    a = open_db(p)
    check(a.execute("PRAGMA journal_mode").fetchone()[0] == "wal", "file database in WAL mode")
    mem(a, "pm", "persist"); kno(a, "pk"); exp(a, "pe"); skl(a, "ps", "persist skill")
    a.execute(K["insertLink"], ("pk", "pm", T))
    a.execute("INSERT INTO skill_knowledge (skill_id,knowledge_id) VALUES ('ps','pk')")
    a.execute("BEGIN IMMEDIATE"); mem(a, "uncommitted")
    a.close()
    b = open_db(p)
    check(all(b.execute(sql, (i,)).fetchone() for sql, i in
              ((M["idExists"], "pm"), (K["idExists"], "pk"), (E["idExists"], "pe"), (S["idExists"], "ps"))),
          "all four records survive close/reopen")
    check(b.execute(M["idExists"], ("uncommitted",)).fetchone() is None, "uncommitted write is lost on reopen")
    check(b.execute(S["countKnowledgeLinks"], ("ps",)).fetchone()[0] == 1 and
          b.execute(K["linkedMemoryIds"], ("pk",)).fetchone() is not None, "links survive reopen")
    check(b.execute("PRAGMA foreign_keys").fetchone()[0] == 1, "foreign_keys ON after reopen")
    check(b.execute("PRAGMA user_version").fetchone()[0] == 2 and
          b.execute("SELECT COUNT(*) FROM brain_meta WHERE key='brain_id'").fetchone()[0] == 1, "schema version 2 and single brain_id after reopen")
    b.close()
finally:
    shutil.rmtree(d, ignore_errors=True)

print(f"\n{n} PASS, {len(fails)} FAIL")
sys.exit(1 if fails else 0)
