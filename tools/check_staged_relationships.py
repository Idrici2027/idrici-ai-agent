#!/usr/bin/env python3
"""Part 3C2-B2B1 — verification of the staged-database RELATIONSHIP verifier against REAL SQLite.

What this is:
  * Codes, entity-table set and SQL templates are checked against / extracted from
    android_app/lib/backup/backup_staged_relationships.dart.
  * `rel_verify()` below is a TRANSCRIPTION of that Dart file (same checks, same order, same codes).
    The 3C2-B2A basic verifier (`verify`) is the existing transcription from check_staged_verifier.py
    (library half loaded, not recopied). Databases are real SQLite files built from the real
    migrations (VACUUM INTO) and placed in real `staged-<id>/` directories.
What this is NOT: it does not compile or run the Dart code (no Dart/Flutter SDK available).
Usage: python3 tools/check_staged_relationships.py
"""
import contextlib, hashlib, io, os, re, shutil, sqlite3, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond: fails.append(msg)

# ---- B2A tool, library half only (basic verifier transcription + fixtures)
bsrc = (ROOT / "tools/check_staged_verifier.py").read_text()
b_half = bsrc.split("# ============================================================ 1. contract")[0]
B = {"__file__": str(ROOT / "tools/check_staged_verifier.py"), "__name__": "stagedtool"}
with contextlib.redirect_stdout(io.StringIO()):
    exec(compile(b_half, "check_staged_verifier(lib)", "exec"), B)
basic_verify, stage, W = B["verify"], B["stage"], B["W"]
snapshot_bytes, MIGS, LATEST, REQUIRED = B["snapshot_bytes"], B["MIGS"], B["LATEST"], B["REQUIRED"]
DBFILE, STAGED_P, snap, files_in = B["DBFILE"], B["STAGED_P"], B["snap"], B["files_in"]
V = B["V"]
make_db = V["make_db"]

# ---- extraction from the Dart source
src = (LIB / "backup/backup_staged_relationships.dart").read_text()
code = re.sub(r"//.*", "", src)
CODES = {c.strip() for c in re.search(r"enum StagedRelationshipCode \{(.*?)\n\}", code, re.S).group(1).replace("\n", " ").split(",") if c.strip()}
ENTITIES = set(re.findall(r"'(\w+)'", re.search(r"kRelationshipEntityTables = \{(.*?)\};", code, re.S).group(1)))
LISTT = V["LIST_TABLES"]; FKCHECK = "PRAGMA foreign_key_check"
bsql = (LIB / "backup/backup_sql.dart").read_text()
check(re.search(r"foreignKeyCheck = 'PRAGMA foreign_key_check'", bsql) is not None, "foreign_key_check SQL comes from the existing BackupSql")

def q(i): return '"' + i.replace('"', '""') + '"'

# =============================================== relationship verifier (transcription)
def columns(db, t): return [(r[1], r[5]) for r in db.execute(f"PRAGMA table_info({q(t)})")]
def primary_key(db, t): return [n for n, pk in sorted((c for c in columns(db, t) if c[1] > 0), key=lambda c: c[1])]

def discover_edges(db, tables):
    edges = []
    for child in sorted(tables):
        by = {}
        for r in db.execute(f"PRAGMA foreign_key_list({q(child)})"):  # id, seq, table, from, to, ...
            by.setdefault(r[0], []).append(r)
        if not by: continue
        pkc = set(primary_key(db, child)); fkc = {r[3] for rows in by.values() for r in rows}
        is_link = len(by) >= 2 and bool(pkc) and pkc <= fkc
        for i in sorted(by):
            rows = sorted(by[i], key=lambda r: r[1]); parent = rows[0][2]
            if child not in ENTITIES and parent not in ENTITIES: continue
            frm = [r[3] for r in rows]
            to = [r[4] for r in rows] if all(r[4] is not None for r in rows) else (primary_key(db, parent) if parent in tables else [])
            edges.append(dict(kind="link" if is_link else "reference", child=child, cols=frm, parent=parent, pcols=to,
                              key=f"{child}.{'+'.join(frm)}->{parent}"))
    return edges

def id_digest(db, t):
    pk = primary_key(db, t); h = hashlib.sha256()
    for r in db.execute(f"SELECT {', '.join(q(c) for c in pk)} FROM {q(t)} ORDER BY {', '.join(q(c) for c in pk)}"):
        h.update(("\u0000".join(str(x) for x in r) + "\n").encode())
    return h.hexdigest()

def scope_of(edges): return set(ENTITIES) | {x for e in edges for x in (e["child"], e["parent"])}

def capture_baseline(db):
    version = db.execute("PRAGMA user_version").fetchone()[0]
    required = REQUIRED.get(version, set())
    present = {n for (n,) in db.execute(LISTT)}
    counts = {t: db.execute(f"SELECT COUNT(*) FROM {q(t)}").fetchone()[0] for t in present}
    edges = discover_edges(db, {t for t in required if t in present}) if required >= ENTITIES else []
    return dict(counts=counts,
                rel={e["key"]: db.execute(f"SELECT COUNT(*) FROM {q(e['child'])} WHERE " + " AND ".join(f"{q(c)} IS NOT NULL" for c in e["cols"])).fetchone()[0] for e in edges},
                ids={t: id_digest(db, t) for t in scope_of(edges)})

def fk_audit(db, flags):
    if "fk_unsupported" in flags: return dict(supported=False, violations=0, by={})
    try:
        rows = db.execute(FKCHECK).fetchall()
    except sqlite3.Error:
        return dict(supported=False, violations=0, by={})
    by = {}
    for r in rows: by[r[0]] = by.get(r[0], 0) + 1
    return dict(supported=True, violations=len(rows), by=by)

def rel_verify(sess, baseline=None, flags=()):
    flags = set(flags)
    try:
        basic = basic_verify(sess)
        if basic[0] != "ok":
            return dict(ok=False, report=None, failures=[("basicVerificationFailed", "Basic staged-database verification failed")], basic=basic[0])
        version, sha = basic[1]["version"], basic[1]["sha"]
        try:
            db = sqlite3.connect("file:%s?mode=ro" % sess.db, uri=True)
        except sqlite3.Error:
            return dict(ok=False, report=None, failures=[("databaseUnavailable", "cannot be opened")], basic=None)
        try:
            failures = []
            required = REQUIRED.get(version, set())
            present = {n for (n,) in db.execute(LISTT)}
            if not required >= ENTITIES:
                return dict(ok=True, basic=None, failures=[], report=dict(version=version, applicable=False, tables=[], rels=[], fk=fk_audit(db, flags), access=[], baseline=False, digests={}, sha=sha, missing_refs=0, orphans=0))
            edges = discover_edges(db, {t for t in required if t in present})
            scope = scope_of(edges)
            miss = sorted(t for t in scope if t not in present)
            if miss: failures.append(("missingRelationshipTables", "Relationship tables are missing: " + ", ".join(miss)))
            reports, unq = [], []
            for e in edges:
                rows = dangling = joined = 0
                ok = len(e["pcols"]) == len(e["cols"]) and e["child"] in present and e["parent"] in present
                if ok:
                    try:
                        nn = " AND ".join(f"{q(c)} IS NOT NULL" for c in e["cols"])
                        rows = db.execute(f"SELECT COUNT(*) AS n FROM {q(e['child'])} WHERE {nn}").fetchone()[0]
                        on = " AND ".join(f"c.{q(a)} = p.{q(b)}" for a, b in zip(e["cols"], e["pcols"]))
                        joined = db.execute(f"SELECT COUNT(*) AS n FROM {q(e['child'])} AS c JOIN {q(e['parent'])} AS p ON {on}").fetchone()[0]
                        nn2 = " AND ".join(f"c.{q(c)} IS NOT NULL" for c in e["cols"])
                        on2 = " AND ".join(f"p.{q(b)} = c.{q(a)}" for a, b in zip(e["cols"], e["pcols"]))
                        if "no_orphan_check" in flags: dangling = 0
                        else: dangling = db.execute(f"SELECT COUNT(*) AS n FROM {q(e['child'])} AS c WHERE {nn2} AND NOT EXISTS (SELECT 1 FROM {q(e['parent'])} AS p WHERE {on2})").fetchone()[0]
                    except sqlite3.Error: ok = False
                if not ok: unq.append(e["key"])
                reports.append(dict(e=e, rows=rows, dangling=dangling, joined=joined, queryable=ok))
            if unq: failures.append(("relationshipQueryFailed", "Relationships cannot be queried: " + ", ".join(unq)))
            refs = [r for r in reports if r["queryable"] and r["e"]["kind"] == "reference" and r["dangling"] > 0]
            if refs: failures.append(("missingReferences", "Referenced records are missing: " + ", ".join(f"{r['e']['key']} ({r['dangling']})" for r in refs)))
            orph = [r for r in reports if r["queryable"] and r["e"]["kind"] == "link" and r["dangling"] > 0]
            if orph: failures.append(("orphanedRelationships", "Orphaned relationships: " + ", ".join(f"{r['e']['key']} ({r['dangling']})" for r in orph)))
            fk = fk_audit(db, flags)
            if "no_fk_check" not in flags and fk["supported"] and fk["violations"] > 0:
                failures.append(("foreignKeyCheckFailed", f"foreign_key_check reported {fk['violations']} violation(s) in: " + ", ".join(sorted(fk["by"]))))
            access, bad_t = [], []
            for t in sorted(x for x in scope if x in present):
                cols = columns(db, t); names = {c[0] for c in cols}; conds = []
                for n, pk in cols:
                    if pk > 0: conds.append(f"{q(n)} IS NULL OR typeof({q(n)}) != 'text' OR length({q(n)}) = 0")
                for n in ("created_at", "updated_at"):
                    if n in names: conds.append(f"typeof({q(n)}) != 'text' OR strftime('%s', {q(n)}) IS NULL")
                if "metadata" in names: conds.append("typeof(\"metadata\") != 'text' OR NOT json_valid(\"metadata\")")
                total = db.execute(f"SELECT COUNT(*) AS n FROM {q(t)}").fetchone()[0]; bad = 0
                if conds and "no_access_check" not in flags:
                    try: bad = db.execute(f"SELECT COUNT(*) AS n FROM {q(t)} WHERE " + " OR ".join(f"({c})" for c in conds)).fetchone()[0]
                    except sqlite3.Error: bad = total
                if bad: bad_t.append(f"{t} ({bad})")
                access.append(dict(table=t, rows=total, bad=bad))
            if bad_t: failures.append(("recordsInaccessible", "Records with unreadable id/timestamp/metadata: " + ", ".join(bad_t)))
            digests = {t: id_digest(db, t) for t in sorted(x for x in scope if x in present)}
            if baseline is not None:
                bc = []
                if "no_count_check" not in flags:
                    for t, n in baseline["counts"].items():
                        if t not in present: bc.append(f"{t} (expected {n}, table absent)"); continue
                        a = db.execute(f"SELECT COUNT(*) AS n FROM {q(t)}").fetchone()[0]
                        if a != n: bc.append(f"{t} (expected {n}, found {a})")
                    if baseline.get("rel") is not None:
                        actual = {r["e"]["key"]: r["rows"] for r in reports}
                        for k, n in baseline["rel"].items():
                            if actual.get(k) != n: bc.append(f"{k} (expected {n}, found {actual.get(k, 'absent')})")
                if bc: failures.append(("countsChanged", "Counts differ from the baseline: " + ", ".join(bc)))
                if baseline.get("ids") is not None and "no_id_check" not in flags:
                    bi = sorted(t for t, d in baseline["ids"].items() if digests.get(t) != d)
                    if bi: failures.append(("recordIdsChanged", "Record IDs differ from the baseline in: " + ", ".join(bi)))
            report = dict(version=version, applicable=True, tables=sorted(x for x in scope if x in present), rels=reports, fk=fk, access=access,
                          baseline=baseline is not None, digests=digests, sha=sha,
                          missing_refs=sum(r["dangling"] for r in reports if r["e"]["kind"] == "reference"),
                          orphans=sum(r["dangling"] for r in reports if r["e"]["kind"] == "link"))
            return dict(ok=not failures, report=report, failures=failures, basic=None)
        finally:
            db.close()
    except Exception as ex:  # Dart: catch (_) -> internalError
        return dict(ok=False, report=None, failures=[("internalError", "Unexpected relationship verification error")], basic=None)

# ============================================================ fixtures
TS = "2026-03-04T05:06:07.089Z"
def rich_db(version=LATEST, rows=3, mutate=None):
    """Real migrations + data in every relationship type, VACUUM INTO like 3C1."""
    def m(db):
        if version >= 2:
            db.execute("INSERT INTO tasks(id,project_id,title,created_at,updated_at) VALUES('t1','p1','T',?,?)", (TS, TS))
            for i in range(rows):
                db.execute("INSERT INTO experiences(id,project_id,task_id,title,content,created_at,updated_at) VALUES(?,?,?,?,?,?,?)", (f"e{i}", "p1", "t1", "ET", f"SECRET-EXP-{i}", TS, TS))
                db.execute("INSERT INTO skills(id,name,content,created_at,updated_at) VALUES(?,?,?,?,?)", (f"s{i}", f"skill{i}", f"SECRET-SKILL-{i}", TS, TS))
                db.execute("INSERT INTO skill_knowledge(skill_id,knowledge_id,created_at) VALUES(?,?,?)", (f"s{i}", f"k{i}", TS))
                db.execute("INSERT INTO skill_experiences(skill_id,experience_id,created_at) VALUES(?,?,?)", (f"s{i}", f"e{i}", TS))
        if mutate: mutate(db)
    return snapshot_bytes(version, rows, m)

def ffoff(*stmts):
    def f(db):
        db.execute("PRAGMA foreign_keys = OFF")
        for s in stmts:
            if callable(s): s(db)
            else: db.execute(s)
    return f

def sess_for(data, version=LATEST): return stage(data, version=version)
def run(data, version=LATEST, baseline=None, flags=()): return rel_verify(sess_for(data, version), baseline, flags)
def codes(r): return [c for c, _ in r["failures"]]
def baseline_of(data):
    p = W / f"bl-{abs(hash(data)) % 10**8}.sqlite"; p.write_bytes(data)
    c = sqlite3.connect(f"file:{p}?mode=ro", uri=True); b = capture_baseline(c); c.close(); return b

# ============================================================ 1. contract & schema inspection
check(CODES == {"basicVerificationFailed","databaseUnavailable","missingRelationshipTables","relationshipQueryFailed","missingReferences","orphanedRelationships","foreignKeyCheckFailed","recordsInaccessible","recordIdsChanged","countsChanged","internalError"}, "Dart declares exactly the 11 relationship codes")
check(ENTITIES == {"memories", "knowledge", "experiences", "skills"} and ENTITIES <= REQUIRED[LATEST], "entity tables are the four repositories and exist in kRequiredTablesBySchemaVersion[v2]")
check(not (ENTITIES & REQUIRED[1]), "v1 has none of the entity tables (relationships not applicable)")

# independent oracle: REFERENCES clauses parsed from the migration SQL text
oracle = set(); link_oracle = set()
for v, d, stmts in MIGS:
    for s in stmts:
        mt = re.match(r"CREATE TABLE (\w+)", s.strip())
        if not mt: continue
        t = mt.group(1)
        refs = re.findall(r"(\w+)\s+TEXT(?: NOT NULL)? REFERENCES (\w+) \((\w+)\)", s)
        for col, parent, pcol in refs:
            if t in ENTITIES or parent in ENTITIES: oracle.add(f"{t}.{col}->{parent}")
        pk = re.search(r"PRIMARY KEY \((\w+), (\w+)\)", s)
        if pk and len(refs) >= 2: link_oracle.add(t)
c0 = sqlite3.connect(":memory:")
for v, d, stmts in MIGS:
    for s in stmts: c0.execute(s)
edges0 = discover_edges(c0, {n for (n,) in c0.execute(LISTT)})
check({e["key"] for e in edges0} == oracle, f"relationship types derived from the live schema == REFERENCES parsed from the migrations ({len(oracle)} types)")
check(len(oracle) == 9, "9 relationship types touch Memories/Knowledge/Experiences/Skills in schema v2")
check({e["child"] for e in edges0 if e["kind"] == "link"} == link_oracle == {"knowledge_memories", "skill_knowledge", "skill_experiences"}, "3 link tables detected (knowledge_memories, skill_knowledge, skill_experiences)")
check(sorted(e["key"] for e in edges0 if e["kind"] == "reference") == ["experiences.project_id->projects", "experiences.task_id->tasks", "memories.project_id->projects"], "3 plain references detected (memories.project_id, experiences.project_id, experiences.task_id)")
check(not any(e["child"] == "tasks" for e in edges0), "tasks -> projects touches no entity table: covered by foreign_key_check, not by an edge")
# the Dart builds its SQL from these templates
for frag in ["PRAGMA foreign_key_list(", "PRAGMA table_info(", "NOT EXISTS (", "JOIN ${quote(parent)}", "json_valid(", "strftime('%s'", "ORDER BY ", "BackupSql.foreignKeyCheck", "BackupSql.listTables", "BackupSql.countRows"]:
    check(frag in src, f"Dart contains SQL fragment {frag!r}")

# ============================================================ 2. valid relationships
good = rich_db()
r = run(good)
check(r["ok"] and r["failures"] == [], "valid staged v2 database with all relationship types passes")
rep = r["report"]
check(rep["version"] == 2 and rep["applicable"] and len(rep["rels"]) == 9, "report: v2, relationships applicable, 9 relationship types checked")
check(rep["tables"] == sorted(["memories","knowledge","experiences","skills","projects","tasks","knowledge_memories","skill_knowledge","skill_experiences"]), "report lists the 9 tables checked")
by = {x["e"]["key"]: x for x in rep["rels"]}
check(by["knowledge_memories.knowledge_id->knowledge"]["rows"] == 3 and by["knowledge_memories.memory_id->memories"]["rows"] == 3, "knowledge_memories: 3 rows counted on both endpoints")
check(by["skill_knowledge.skill_id->skills"]["rows"] == 3 and by["skill_experiences.experience_id->experiences"]["rows"] == 3, "skill_knowledge / skill_experiences: 3 rows counted")
check(by["memories.project_id->projects"]["rows"] == 3 and by["experiences.task_id->tasks"]["rows"] == 3, "record references counted (memories.project_id, experiences.task_id)")
check(all(x["queryable"] and x["dangling"] == 0 and x["joined"] == x["rows"] for x in rep["rels"]), "every relationship is queryable, joins fully, has 0 dangling rows")
check(rep["missing_refs"] == 0 and rep["orphans"] == 0, "no missing references, no orphaned relationships")
check(rep["fk"] == dict(supported=True, violations=0, by={}), "foreign_key_check: supported, 0 violations")
check(all(a["bad"] == 0 for a in rep["access"]) and {a["table"]: a["rows"] for a in rep["access"]}["memories"] == 3, "records accessible: ids, timestamps and metadata readable in every table")
check(rep["baseline"] is False, "no baseline supplied -> report says preservation was NOT compared")
check(rep["sha"] == hashlib.sha256(good).hexdigest(), "report carries the verified SHA-256")
check(len(rep["digests"]) == 9 and all(re.fullmatch(r"[0-9a-f]{64}", d) for d in rep["digests"].values()), "record IDs are exposed only as SHA-256 digests")
r_empty = run(rich_db(rows=0))
check(r_empty["ok"] and all(x["rows"] == 0 for x in r_empty["report"]["rels"]), "valid v2 database with no relationship rows passes (zero counts)")
r1 = run(snapshot_bytes(1, 0), version=1)
check(r1["ok"] and r1["report"]["applicable"] is False and r1["report"]["rels"] == [] and r1["report"]["fk"]["violations"] == 0, "valid v1 database: relationships not applicable, passes, not migrated")
check(run(rich_db(rows=300))["ok"], "larger multi-page database passes")

# ============================================================ 3. missing referenced records / orphans (every relationship type)
cases = {
    "memories.project_id->projects":                ("missingReferences",   ffoff("INSERT INTO memories(id,project_id,content,created_at,updated_at) VALUES('mx','ghost','C',?,?)".replace("?", "'%s'" % TS))),
    "experiences.project_id->projects":             ("missingReferences",   ffoff("INSERT INTO experiences(id,project_id,title,content,created_at,updated_at) VALUES('ex','ghost','T','C','%s','%s')" % (TS, TS))),
    "experiences.task_id->tasks":                   ("missingReferences",   ffoff("INSERT INTO experiences(id,task_id,title,content,created_at,updated_at) VALUES('ex','ghost','T','C','%s','%s')" % (TS, TS))),
    "knowledge_memories.knowledge_id->knowledge":   ("orphanedRelationships", ffoff("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('ghost','m0','%s')" % TS)),
    "knowledge_memories.memory_id->memories":       ("orphanedRelationships", ffoff("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('k0','ghost','%s')" % TS)),
    "skill_knowledge.skill_id->skills":             ("orphanedRelationships", ffoff("INSERT INTO skill_knowledge(skill_id,knowledge_id,created_at) VALUES('ghost','k0','%s')" % TS)),
    "skill_knowledge.knowledge_id->knowledge":      ("orphanedRelationships", ffoff("INSERT INTO skill_knowledge(skill_id,knowledge_id,created_at) VALUES('s0','ghost','%s')" % TS)),
    "skill_experiences.skill_id->skills":           ("orphanedRelationships", ffoff("INSERT INTO skill_experiences(skill_id,experience_id,created_at) VALUES('ghost','e0','%s')" % TS)),
    "skill_experiences.experience_id->experiences": ("orphanedRelationships", ffoff("INSERT INTO skill_experiences(skill_id,experience_id,created_at) VALUES('s0','ghost','%s')" % TS)),
}
check(set(cases) == oracle, "every one of the 9 relationship types has a failure case")
for key, (want, mut) in cases.items():
    rr = run(rich_db(mutate=mut))
    ok = (not rr["ok"]) and want in codes(rr) and key in dict(rr["failures"])[want] and "(1)" in dict(rr["failures"])[want]
    check(ok, f"dangling row on {key} -> {want}, edge named with count 1")
    check("foreignKeyCheckFailed" in codes(rr), f"  ... and foreign_key_check independently reports it ({key})")
    kinds = {"missingReferences": rr["report"]["missing_refs"], "orphanedRelationships": rr["report"]["orphans"]}
    check(kinds[want] == 1, f"  ... report counts exactly 1 {'missing reference' if want == 'missingReferences' else 'orphaned relationship'}")
    # a reference edge must not be reported as an orphan and vice versa
    other = "orphanedRelationships" if want == "missingReferences" else "missingReferences"
    check(other not in codes(rr), f"  ... not mislabelled as {other}")
# orphan created the realistic way: parent deleted with FK enforcement off
rr = run(rich_db(mutate=ffoff("DELETE FROM knowledge WHERE id='k1'")))
check("orphanedRelationships" in codes(rr) and "knowledge_memories.knowledge_id->knowledge (1)" in dict(rr["failures"])["orphanedRelationships"] and "skill_knowledge.knowledge_id->knowledge (1)" in dict(rr["failures"])["orphanedRelationships"], "knowledge record deleted without cascade -> its link rows are reported orphaned in both link tables")
rr = run(rich_db(mutate=ffoff("DELETE FROM memories WHERE id IN ('m0','m1')")))
check("orphanedRelationships" in codes(rr) and "(2)" in dict(rr["failures"])["orphanedRelationships"], "two memories deleted without cascade -> 2 orphaned links")
rr = run(rich_db(mutate=ffoff("DELETE FROM projects")))
check("missingReferences" in codes(rr), "project deleted without SET NULL -> missing references")
# cascade done properly by SQLite (FK ON) leaves a consistent database
def cascade_ok(db):
    db.execute("PRAGMA foreign_keys = ON"); db.execute("DELETE FROM knowledge WHERE id='k1'"); db.execute("DELETE FROM projects")
check(run(rich_db(mutate=cascade_ok))["ok"], "deletes performed WITH foreign-key enforcement (cascade / set null) stay valid")
# two kinds of damage at once: everything is reported, none hidden
rr = run(rich_db(mutate=ffoff(cases["memories.project_id->projects"][1], cases["skill_knowledge.skill_id->skills"][1])))
check(set(codes(rr)) >= {"missingReferences", "orphanedRelationships", "foreignKeyCheckFailed"} and codes(rr).index("missingReferences") < codes(rr).index("orphanedRelationships") < codes(rr).index("foreignKeyCheckFailed"), "several failures are ALL reported, in check order (missing refs, orphans, foreign keys)")

# ============================================================ 4. foreign-key integrity
rr = run(rich_db(mutate=ffoff("INSERT INTO tasks(id,project_id,title,created_at,updated_at) VALUES('tx','ghost','T','%s','%s')" % (TS, TS))))
check(codes(rr) == ["foreignKeyCheckFailed"] and "tasks" in rr["failures"][0][1], "violation outside the entity edges (tasks.project_id) is caught by foreign_key_check alone, table named")
check(rr["report"]["fk"]["violations"] == 1 and rr["report"]["fk"]["by"] == {"tasks": 1}, "foreign-key result: 1 violation, grouped by table")
rr = run(rich_db(mutate=ffoff("INSERT INTO tasks(id,project_id,title,created_at,updated_at) VALUES('tx','ghost','T','%s','%s')" % (TS, TS))), flags=("fk_unsupported",))
check(rr["ok"] and rr["report"]["fk"]["supported"] is False, "foreign_key_check unsupported -> reported as unsupported, not as success of the audit and not as failure")
rr = run(rich_db(mutate=cases["skill_knowledge.skill_id->skills"][1]), flags=("fk_unsupported",))
check(codes(rr) == ["orphanedRelationships"], "with foreign_key_check unsupported, the SQL orphan checks still catch the dangling link")
rr = run(rich_db(mutate=ffoff(*[ "INSERT INTO tasks(id,project_id,title,created_at,updated_at) VALUES('t%d','ghost','T','%s','%s')" % (i, TS, TS) for i in range(5, 9)])))
check(rr["report"]["fk"]["violations"] == 4, "4 foreign-key violations counted")

# ============================================================ 5. record accessibility: metadata & timestamps
def ign(*stmts):
    def f(db):
        db.execute("PRAGMA ignore_check_constraints = ON")
        for s in stmts: db.execute(s)
    return f
acc_cases = {
    "invalid JSON metadata":      "UPDATE memories SET metadata = '{not json' WHERE id='m0'",
    "unparseable created_at":     "UPDATE knowledge SET created_at = 'not-a-date' WHERE id='k0'",
    "unparseable updated_at":     "UPDATE experiences SET updated_at = '' WHERE id='e0'",
    "timestamp on a link row":    "UPDATE skill_knowledge SET created_at = 'garbage' WHERE skill_id='s0'",
    "metadata on skills":         "UPDATE skills SET metadata = 'x' WHERE id='s1'",
}
for label, sql in acc_cases.items():
    rr = run(rich_db(mutate=ign(sql)))
    check(codes(rr) == ["recordsInaccessible"] and "(1)" in rr["failures"][0][1], f"{label} -> recordsInaccessible (table + count)")
# empty / non-text id
rr = run(rich_db(mutate=ign("PRAGMA foreign_keys = OFF", "UPDATE memories SET id = '' WHERE id='m2'")))
check("recordsInaccessible" in codes(rr), "empty record id -> recordsInaccessible")
check(all(a["bad"] == 0 for a in run(good)["report"]["access"]), "control: intact timestamps/metadata are accessible in every table")
rr = run(rich_db(mutate=ign("UPDATE memories SET metadata = '{\"k\": \"\u00e9\u4e2d\"}' WHERE id='m0'", "UPDATE memories SET created_at='2026-01-01T00:00:00Z' WHERE id='m1'")))
check(rr["ok"], "valid unicode metadata and second-precision timestamps are accessible")
# a SQLite property: typeless integer timestamp stored in a TEXT column is converted to text; documented, not asserted as failure

# ============================================================ 6. record ID preservation
def ids_changed(db):  # rename a memory AND its link row so every relationship stays consistent
    db.execute("PRAGMA foreign_keys = OFF")
    db.execute("UPDATE memories SET id='m0-renamed' WHERE id='m0'")
    db.execute("UPDATE knowledge_memories SET memory_id='m0-renamed' WHERE memory_id='m0'")
base = baseline_of(good)
check(set(base["ids"]) == set(rep["tables"]) and base["counts"]["memories"] == 3, "baseline captured from the source database (counts, relationship counts, ID digests)")
r_same = run(good, baseline=base)
check(r_same["ok"] and r_same["report"]["baseline"] is True, "identical database + baseline -> passes, baseline reported as compared")
rr = run(rich_db(mutate=ids_changed), baseline=base)
check(codes(rr) == ["recordIdsChanged"] and "memories" in rr["failures"][0][1] and "knowledge_memories" in rr["failures"][0][1], "renamed memory id (counts unchanged, links consistent) -> recordIdsChanged, tables named")
check("m0" not in rr["failures"][0][1].replace("memories", "").replace("knowledge_memories", ""), "the failure message does not contain record ids")
def swap(db):  # delete one record, add another: same count, different id
    db.execute("PRAGMA foreign_keys = OFF")
    db.execute("DELETE FROM skills WHERE id='s2'"); db.execute("DELETE FROM skill_knowledge WHERE skill_id='s2'"); db.execute("DELETE FROM skill_experiences WHERE skill_id='s2'")
    db.execute("INSERT INTO skills(id,name,content,created_at,updated_at) VALUES('other','other-skill','x','%s','%s')" % (TS, TS))
    db.execute("INSERT INTO skill_knowledge(skill_id,knowledge_id,created_at) VALUES('other','k2','%s')" % TS)
    db.execute("INSERT INTO skill_experiences(skill_id,experience_id,created_at) VALUES('other','e2','%s')" % TS)
rr = run(rich_db(mutate=swap), baseline=base)
check(codes(rr) == ["recordIdsChanged"], "one record replaced by another with the same row counts -> recordIdsChanged (counts alone would not notice)")
check(rr["report"]["fk"]["violations"] == 0 and rr["report"]["orphans"] == 0, "  ... while every relationship stays internally valid")
rr = run(rich_db(mutate=ffoff("UPDATE knowledge_memories SET knowledge_id='k1' WHERE knowledge_id='k0' AND memory_id='m0'")), baseline={**base, "ids": base["ids"]})
check("recordIdsChanged" in codes(rr) or "countsChanged" in codes(rr), "a link re-pointed to another record changes the link-table ID digest (pair identity is part of the digest)")
check(not run(good, baseline=baseline_of(rich_db(rows=2)))["ok"], "baseline from a different brain/state does not match")
# baseline holding only manifest counts (what the 3C1 manifest actually provides)
man = dict(counts=base["counts"], rel=None, ids=None)
check(run(good, baseline=man)["ok"], "manifest-style baseline (table counts only) passes for an identical database")

# ============================================================ 7. relationship / table count preservation
def drop_link(db): db.execute("DELETE FROM knowledge_memories WHERE knowledge_id='k0'")
rr = run(rich_db(mutate=drop_link), baseline=base)
check("countsChanged" in codes(rr) and "knowledge_memories (expected 3, found 2)" in dict(rr["failures"])["countsChanged"], "one relationship row lost -> countsChanged (table count expected 3, found 2)")
check("knowledge_memories.knowledge_id->knowledge (expected 3, found 2)" in dict(rr["failures"])["countsChanged"], "  ... and the relationship count of both endpoints is reported")
rr = run(rich_db(mutate=ffoff("DELETE FROM memories WHERE id='m0'")), baseline=man)
check("countsChanged" in codes(rr) and "memories (expected 3, found 2)" in dict(rr["failures"])["countsChanged"], "record deleted -> countsChanged with expected/found numbers only")
rr = run(rich_db(rows=4), baseline=man)
check("countsChanged" in codes(rr), "extra records -> countsChanged")
rr = run(good, baseline=dict(counts={**base["counts"], "memories": 99}, rel=None, ids=None))
check(codes(rr) == ["countsChanged"], "baseline expecting different counts -> countsChanged only")
rr = run(good, baseline=dict(counts={**base["counts"], "vanished_table": 4}, rel=None, ids=None))
check("table absent" in dict(rr["failures"]).get("countsChanged", ""), "baseline table absent from the staged database -> countsChanged")
check(run(good, baseline=base)["ok"] and run(good)["ok"], "counts preserved -> passes with and without a baseline")
# a relationship count preserved when links are re-created identically
def recreate(db):
    db.execute("DELETE FROM knowledge_memories WHERE knowledge_id='k0'"); db.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('k0','m0','%s')" % TS)
check(run(rich_db(mutate=recreate), baseline=base)["ok"], "link row deleted and re-created identically -> counts and IDs preserved")

# ============================================================ 8. basic verification gate, failure reporting
bad_sess = sess_for(os.urandom(8192))
rr = rel_verify(bad_sess)
check(not rr["ok"] and codes(rr) == ["basicVerificationFailed"] and rr["basic"] == "databaseInvalid" and rr["report"] is None, "unreadable database -> basicVerificationFailed carrying the B2A code, no relationship report")
s = sess_for(good); os.remove(s.db)
check(rel_verify(s)["basic"] == "databaseMissing", "missing staged file -> basicVerificationFailed (databaseMissing)")
alt = bytearray(good); alt[-1] ^= 1
check(rel_verify(stage(bytes(alt), sha_override=hashlib.sha256(good).hexdigest()))["basic"] == "fileModified", "file altered since staging -> basicVerificationFailed (fileModified)")
check(rel_verify(sess_for(snapshot_bytes(1, 0), version=2))["basic"] == "schemaVersionMismatch", "schema mismatch is a B2A failure, never a relationship pass")
results = [rich_db(mutate=m) for _, m in cases.values()] + [os.urandom(4096)]
rs = [run(d) for d in results]
check(all(not x["ok"] for x in rs), "no failing database is ever reported verified")
check(all(x["failures"] and all(c in CODES for c, _ in x["failures"]) for x in rs), "every failure carries declared codes and a non-empty message")
check(all(m.strip() for x in rs for _, m in x["failures"]), "failure messages are never empty")
# sensitive content never appears
blob = repr([rel_verify(sess_for(rich_db(mutate=m)))["failures"] for _, m in cases.values()] + [run(rich_db(mutate=ign(acc_cases["invalid JSON metadata"])))["failures"], r["report"]["digests"]])
check("SECRET" not in blob and "ghost" not in blob and "not json" not in blob and "not-a-date" not in blob, "no record content (content, ids, metadata, timestamps) in messages or digests")
check("SECRET" not in repr(rep["rels"]) and "SECRET" not in repr(rep["access"]), "no record content in the relationship or accessibility report")

# ============================================================ 9. live database and staged file untouched
live = W / "live" / "brain.sqlite"; live.parent.mkdir()
lc = sqlite3.connect(str(live), isolation_level=None); lc.execute("PRAGMA journal_mode=WAL")
for v, d, st in MIGS:
    for q_ in st: lc.execute(q_)
    lc.execute(f"PRAGMA user_version = {v}")
lc.execute("INSERT INTO projects(id,name) VALUES('live1','LIVE')"); lc.execute("BEGIN"); lc.execute("INSERT INTO projects(id,name) VALUES('live2','OPEN-TXN')")
lb = {f: (W / "live" / f).read_bytes() for f in files_in(W / "live")}; lm = {f: (W / "live" / f).stat().st_mtime_ns for f in files_in(W / "live")}
tc, uv = lc.total_changes, lc.execute("PRAGMA user_version").fetchone()[0]
for m in [None] + [m for _, m in cases.values()]:
    rel_verify(sess_for(rich_db(mutate=m)), baseline=base)
check(files_in(W / "live") == sorted(lb) and all((W / "live" / f).read_bytes() == b for f, b in lb.items()) and all((W / "live" / f).stat().st_mtime_ns == t for f, t in lm.items()), "live database directory: same files, bytes and mtimes after 10 verifications")
check(lc.in_transaction and lc.total_changes == tc and lc.execute("PRAGMA user_version").fetchone()[0] == uv, "live connection unchanged (open transaction, change count, user_version)")
lc.execute("ROLLBACK"); lc.execute("INSERT INTO projects(id,name) VALUES('live3','AFTER')")
check(lc.execute("SELECT group_concat(id) FROM (SELECT id FROM projects ORDER BY id)").fetchone()[0] == "live1,live3", "live connection still writable afterwards (rolled-back row gone, new row stored)")
lc.close()
s = sess_for(good); b0 = snap(s.db); rel_verify(s); rel_verify(s, baseline=base)
check(snap(s.db) == b0 and files_in(s.dir) == [DBFILE], "staged file byte-identical (bytes, size, mtime); no -journal/-wal/-shm created")
check(rel_verify(s)["report"]["digests"] == rel_verify(s)["report"]["digests"], "verification is repeatable (same digests twice)")
# nothing is repaired: a failing database stays failing and unchanged
s = sess_for(rich_db(mutate=cases["skill_knowledge.skill_id->skills"][1])); b1 = snap(s.db)
r_a = rel_verify(s); r_b = rel_verify(s)
check(snap(s.db) == b1 and codes(r_a) == codes(r_b) and not r_a["ok"], "a failing staged database is not modified to make verification pass; result is stable")
ro = sess_for(good); os.chmod(ro.db, 0o444); os.chmod(ro.dir, 0o555)
check(rel_verify(ro)["ok"], "read-only file in a read-only directory still verifies (nothing is written)")
os.chmod(ro.dir, 0o755)

# ============================================================ 10. static guards on the Dart
check("brain_database" not in code and "brain_storage" not in code and "BrainDatabase" not in code and "BrainStorage" not in code, "Dart does not import or mention BrainDatabase / BrainStorage (live DB unreachable)")
check(len(re.findall(r"sqlite3\.open\(", code)) == 1 and "OpenMode.readOnly" in code and "OpenMode.readWrite" not in code and "OpenMode.create" not in code, "exactly one sqlite3.open, read-only")
check(not re.search(r"\.execute\(|BrainMigrator|migrate\(|user_version\s*=|PRAGMA\s+\w+\s*=|journal_mode|writable_schema|\b(INSERT|UPDATE|DELETE|DROP|ALTER|CREATE|VACUUM|REPLACE)\b", code.replace("NOT EXISTS", "")), "no execute / migration / write SQL / PRAGMA assignment in the Dart")
check(not re.search(r"dart:io|File\(|writeAs|\.delete\(|\.rename\(|\.copy|createTemp|IOSink|openWrite|FileMode", code), "no dart:io, no file access or write at all in the Dart")
check(not re.search(r"\bprint\(|debugPrint|log\(", code), "no logging in the Dart")
check(re.search(r"finally \{\s*db\.dispose\(\);", code) is not None, "the independent handle is disposed in a finally block")
check("basicVerifier.verify(session)" in code and code.index("basicVerifier.verify(session)") < code.index("sqlite3.open("), "the existing B2A verification runs first, before the database is opened")
check(not re.search(r"activated|BackupStagingEngine|discardStagedSession|stage\(|brainId|BrainMigrator|Directory", code), "no activation / staging lifecycle / brain_id policy / migration / directory logic (B2B2 and later not started)")
check(not re.search(r"\.verified|verified\s*=", code), "StagedBackup.verified / session metadata not touched")
check(code.count("{") == code.count("}") and code.count("(") == code.count(")") and code.count("[") == code.count("]"), "balanced braces, parentheses and brackets")
for imp in re.findall(r"import '(?:package:[^']+|([^']+\.dart))'", src):
    if not imp: continue
    p = (LIB / ("brain" if imp.startswith("../brain/") else "backup") / imp.split("/")[-1])
    check(p.exists(), f"import resolves: {imp}")
used = set(re.findall(r"StagedRelationshipCode\.(\w+)", code)); check(used == CODES, "every declared code is actually used by the verifier")
check("SECRET" not in src and "e.message" not in code and "\\$e" not in code, "messages built from codes/names/counts only (no raw SQLite message)")
pub = (ROOT / "android_app/pubspec.yaml").read_text()
check(all(d in pub for d in ("sqlite3:", "crypto:")) and "package:convert" not in code, "only dependencies already in pubspec.yaml are used (sqlite3, crypto)")

# ============================================================ 11. non-vacuity: mutants of the transcription
def caught(flag, data, baseline=None, version=LATEST):
    s = sess_for(data, version); g = rel_verify(s, baseline); m = rel_verify(s, baseline, flags=(flag,))
    return (not g["ok"]) and codes(m) != codes(g)
check(caught("no_orphan_check", rich_db(mutate=cases["knowledge_memories.memory_id->memories"][1])) , "mutant: orphan check removed -> detected (SQL orphan check is what reports the link)")
check(caught("no_fk_check", rich_db(mutate=ffoff("INSERT INTO tasks(id,project_id,title,created_at,updated_at) VALUES('tx','ghost','T','%s','%s')" % (TS, TS)))), "mutant: foreign_key_check removed -> detected")
check(caught("no_access_check", rich_db(mutate=ign(acc_cases["invalid JSON metadata"]))), "mutant: accessibility check removed -> detected")
check(caught("no_count_check", rich_db(mutate=drop_link), baseline=man), "mutant: count comparison removed -> detected")
check(caught("no_id_check", rich_db(mutate=ids_changed), baseline=base), "mutant: ID comparison removed -> detected")

shutil.rmtree(W, ignore_errors=True)
print(f"\n{'ALL OK' if not fails else str(len(fails)) + ' FAILURE(S)'}")
sys.exit(1 if fails else 0)
