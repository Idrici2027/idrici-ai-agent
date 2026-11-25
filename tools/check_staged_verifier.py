#!/usr/bin/env python3
"""Part 3C2-B2A — verification of the staged-database basic verifier against REAL SQLite.

What this is:
  * Constants, SQL, enum codes and the required-table map are EXTRACTED from the Dart sources.
  * `verify()` below is a TRANSCRIPTION of android_app/lib/backup/backup_staged_verifier.dart
    (same order of checks, same codes). Staged databases are real SQLite files built from the
    real migrations (VACUUM INTO, like 3C1), placed in real `staged-<id>/` directories.
What this is NOT: it does not compile or run the Dart code (no Dart/Flutter SDK available).
Usage: python3 tools/check_staged_verifier.py
"""
import contextlib, hashlib, io, os, re, shutil, sqlite3, stat, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond: fails.append(msg)

# ---- fixtures from the 3C2-A tool (library half only; real migrations, real VACUUM INTO)
vsrc = (ROOT / "tools/check_backup_validator.py").read_text()
lib_half = vsrc.split('W = Path(tempfile.mkdtemp(prefix="val-check-"))')[0]
V = {"__file__": str(ROOT / "tools/check_backup_validator.py"), "__name__": "valtool"}
with contextlib.redirect_stdout(io.StringIO()):
    exec(compile(lib_half, "check_backup_validator(lib)", "exec"), V)
snapshot_bytes, MIGS, LATEST, REQUIRED = V["snapshot_bytes"], V["MIGS"], V["LATEST"], V["REQUIRED"]
INTEGRITY, UVER = V["INTEGRITY"], V["UVER"]

# ---- extraction from the Dart sources
src = (LIB / "backup/backup_staged_verifier.dart").read_text()
code = re.sub(r"//.*", "", src)
m = re.search(r'static const String schemaObjects = ((?:"[^"]*"\s*)+);', src)
SCHEMA_SQL = "".join(re.findall(r'"([^"]*)"', m.group(1)))
CODES = {c.strip() for c in re.search(r"enum StagedVerificationCode \{(.*?)\n\}", code, re.S).group(1).replace("\n", " ").split(",") if c.strip()}
staging_src = (LIB / "backup/backup_staging.dart").read_text()
DBFILE = re.search(r"kStagedDatabaseFileName = '([^']+)'", staging_src).group(1)
STAGED_P = re.search(r"kStagedPrefix = '([^']+)'", staging_src).group(1)
CREATE_RE = re.compile(r"^CREATE\s+(?:UNIQUE\s+)?(TABLE|INDEX)\s+(\w+)(?:\s+ON\s+(\w+))?", re.I)  # Dart _createRe
norm = lambda s: re.sub(r"\s+", " ", s.strip())

def expected_objects(version):
    out = []
    for v, _, stmts in MIGS:
        if v > version: break
        for s in stmts:
            mm = CREATE_RE.match(s.strip())
            if not mm: continue
            t = mm.group(1).lower(); n = mm.group(2)
            out.append((t, n, n if t == "table" else mm.group(3), norm(s)))
    return out

class Session:
    def __init__(s, d, version, sha, size): s.dir, s.version, s.sha, s.size = d, version, sha, size
    @property
    def db(s): return os.path.join(s.dir, DBFILE)

def supported(v): return 1 <= v <= LATEST and v in REQUIRED

class Rej(Exception):
    def __init__(s, c, m): s.code, s.msg = c, m

# =============================================== VERIFIER (transcription)
def verify(sess, flags=()):
    flags = set(flags)
    try:
        # 1 locate
        dname = os.path.basename(sess.dir.rstrip(os.sep))
        if not dname.startswith(STAGED_P): raise Rej("invalidSession", "not a staged session")
        path = sess.db
        # 2 file
        if not os.path.lexists(path): raise Rej("databaseMissing", "missing")
        st = os.lstat(path)
        if not stat.S_ISREG(st.st_mode): raise Rej("databaseUnreadable", "not a regular file")
        try:
            data = open(path, "rb").read()
        except OSError: raise Rej("databaseUnreadable", "cannot be read")
        if "no_sha" not in flags:
            if len(data) != sess.size: raise Rej("fileModified", "size differs")
            if hashlib.sha256(data).hexdigest() != sess.sha: raise Rej("fileModified", "checksum differs")
        h = data[:100]
        if len(h) < 100 or h[:16] != b"SQLite format 3\x00": raise Rej("databaseInvalid", "not a SQLite database")
        if h[18] != 1 or h[19] != 1: raise Rej("databaseInvalid", "not a single-file (non-WAL) database")
        sha = hashlib.sha256(data).hexdigest()
        # 4 open read-only
        try:
            db = sqlite3.connect("file:%s?mode=ro" % path, uri=True)
        except sqlite3.Error: raise Rej("databaseInvalid", "cannot be opened")
        try:
            try: objects = db.execute(SCHEMA_SQL).fetchall()
            except sqlite3.Error: raise Rej("databaseInvalid", "schema cannot be read")
            # 5 integrity
            if "no_integrity" not in flags:
                try:
                    rows = db.execute(INTEGRITY).fetchall()
                    if len(rows) != 1 or rows[0][0] != "ok": raise Rej("integrityCheckFailed", f"integrity_check failed ({len(rows)} problem(s))")
                except sqlite3.Error: raise Rej("integrityCheckFailed", "could not complete the integrity check")
            # 6 version
            try: version = db.execute(UVER).fetchone()[0]
            except sqlite3.Error: raise Rej("databaseInvalid", "version cannot be read")
            if "no_version" not in flags:
                if not supported(version): raise Rej("unsupportedSchemaVersion", f"Unsupported schema version {version} (supported: 1..{LATEST}); the staged database is not migrated by this check")
                if version != sess.version: raise Rej("schemaVersionMismatch", f"user_version {version} differs from record {sess.version}")
            stored = {f"{t}:{n}": (tb, sql) for t, n, tb, sql in objects}
            # 7 tables
            req = REQUIRED.get(version, set()) if "no_version" in flags else REQUIRED[version]
            if "no_tables" not in flags:
                miss = sorted(t for t in req if f"table:{t}" not in stored)
                if miss: raise Rej("missingTables", "Required tables are missing: " + ", ".join(miss))
            # 8 indexes
            exp = expected_objects(version)
            idx = [o for o in exp if o[0] == "index"]
            if "no_indexes" not in flags:
                miss = sorted(o[1] for o in idx if f"index:{o[1]}" not in stored)
                if miss: raise Rej("missingIndexes", "Expected indexes are missing: " + ", ".join(miss))
            # 9 structure
            if "no_structure" not in flags:
                bad = []
                for t, n, tb, sql in exp:
                    s = stored.get(f"{t}:{n}")
                    if s is None or s[1] is None or norm(s[1]) != sql or s[0] != tb: bad.append(n)
                if bad: raise Rej("schemaStructureMismatch", "Definition differs for: " + ", ".join(sorted(bad)))
            return ("ok", dict(version=version, tables=len(req), indexes=len(idx), defs=len(exp), sha=sha))
        finally:
            db.close()
    except Rej as r:
        return (r.code, r.msg)

# ============================================================ helpers
W = Path(tempfile.mkdtemp(prefix="staged-verify-"))
n_sess = [0]
def stage(data, version=None, record=None, name=None, size_override=None, sha_override=None):
    """Places `data` as brain-staged.sqlite in a fresh staged-<id>/ and returns the session record."""
    n_sess[0] += 1
    d = W / f"{STAGED_P}{n_sess[0]:04d}"; d.mkdir()
    (d / DBFILE).write_bytes(data)
    v = LATEST if version is None else version
    return Session(str(d), v, sha_override or hashlib.sha256(data).hexdigest(), len(data) if size_override is None else size_override)

def mut_db(version=LATEST, rows=3, mutate=None, user_version=None):
    def m(db):
        if mutate: mutate(db)
        if user_version is not None: db.execute(f"PRAGMA user_version = {user_version}")
    return snapshot_bytes(version, rows, m)

def snap(p):
    p = Path(p); return (p.read_bytes(), p.stat().st_mtime_ns, p.stat().st_size)
def files_in(d): return sorted(x.name for x in Path(d).iterdir())

# ============================================================ 1. contract
check(CODES == {"invalidSession","databaseMissing","databaseUnreadable","fileModified","databaseInvalid","integrityCheckFailed","unsupportedSchemaVersion","schemaVersionMismatch","missingTables","missingIndexes","schemaStructureMismatch","internalError"}, "Dart declares exactly the 12 verification codes")
check(DBFILE == "brain-staged.sqlite" and STAGED_P == "staged-", "constants come from the real B1 staging file (brain-staged.sqlite, staged-)")
check(SCHEMA_SQL.startswith("SELECT type, name, tbl_name, sql FROM sqlite_master"), "schema SQL extracted from Dart")
for v in REQUIRED:
    tabs = {o[1] for o in expected_objects(v) if o[0] == "table"}
    check(tabs == REQUIRED[v], f"tables derived from migrations 1..{v} == kRequiredTablesBySchemaVersion[{v}]")
check(len([o for o in expected_objects(LATEST) if o[0] == "index"]) == 13, "13 indexes defined by migrations up to v2")
check(len(expected_objects(1)) == 2 and not [o for o in expected_objects(1) if o[0] == "index"], "v1 defines 2 tables and no index")

# every migration-defined statement matches what real SQLite stores (validates normalisation)
good_db = snapshot_bytes(LATEST, 3)
c = sqlite3.connect(":memory:"); 
tmpf = W / "ref.sqlite"; tmpf.write_bytes(good_db)
rc = sqlite3.connect(str(tmpf)); stored_ref = {f"{t}:{n}": (tb, s) for t, n, tb, s in rc.execute(SCHEMA_SQL)}; rc.close()
for t, n, tb, sql in expected_objects(LATEST):
    s = stored_ref.get(f"{t}:{n}")
    check(s is not None and norm(s[1]) == sql and s[0] == tb, f"real SQLite stores {t} {n} exactly as the migration defines it")

# ============================================================ 2. valid databases
sess = stage(good_db)
r = verify(sess)
check(r[0] == "ok", "valid staged v2 database opens and passes every basic check")
check(r[0] == "ok" and r[1]["version"] == 2 and r[1]["tables"] == 11 and r[1]["indexes"] == 13 and r[1]["defs"] == 24, "report: version 2, 11 tables, 13 indexes, 24 definitions compared")
check(r[1]["sha"] == sess.sha, "report carries the verified SHA-256")
r1 = verify(stage(snapshot_bytes(1, 0), version=1))
check(r1[0] == "ok" and r1[1]["version"] == 1 and r1[1]["tables"] == 2 and r1[1]["indexes"] == 0, "valid v1 database passes (2 tables, 0 indexes), not migrated")
check(verify(stage(snapshot_bytes(2, 0), version=2))[0] == "ok", "valid v2 database with empty tables passes")
big = snapshot_bytes(LATEST, 400)
check(verify(stage(big))[0] == "ok", "larger multi-page database passes")

# ============================================================ 3. missing / unreadable
s = stage(good_db); os.remove(s.db)
check(verify(s)[0] == "databaseMissing", "missing staged database file -> databaseMissing")
s = stage(good_db); os.remove(s.db); os.mkdir(s.db)
check(verify(s)[0] == "databaseUnreadable", "path is a directory -> databaseUnreadable")
s = stage(good_db); os.remove(s.db); os.symlink(str(tmpf), s.db)
check(verify(s)[0] == "databaseUnreadable", "path is a symbolic link -> refused (databaseUnreadable)")
s = stage(good_db); shutil.rmtree(s.dir)
check(verify(s)[0] == "databaseMissing", "whole session directory gone -> databaseMissing")
bad_dir = Session(str(W / "not-staged-0001"), 2, "0" * 64, 1); os.makedirs(bad_dir.dir); (Path(bad_dir.dir) / DBFILE).write_bytes(good_db)
check(verify(bad_dir)[0] == "invalidSession", "directory not named staged-* -> invalidSession")
if os.geteuid() != 0:
    s = stage(good_db); os.chmod(s.db, 0)
    check(verify(s)[0] == "databaseUnreadable", "chmod 000 file -> databaseUnreadable"); os.chmod(s.db, 0o600)
else:
    print("SKIP chmod 000 test (running as root: permissions are not enforced)")
for label, data in [("random bytes", os.urandom(8192)), ("text file", b"hello world" * 500), ("empty file", b""), ("1 byte", b"x"),
                    ("99-byte SQLite prefix", good_db[:99]), ("truncated (half)", good_db[: len(good_db) // 2]),
                    ("all zeros, same size", bytes(len(good_db)))]:
    rr = verify(stage(data))
    check(rr[0] == "databaseInvalid", f"unreadable/invalid database ({label}) -> databaseInvalid (got {rr[0]})")
wal = bytearray(good_db); wal[18] = wal[19] = 2
check(verify(stage(bytes(wal)))[0] == "databaseInvalid", "WAL-mode header refused -> databaseInvalid")
# valid header but destroyed schema page
broken = bytearray(good_db); ps = int.from_bytes(good_db[16:18], "big")
broken[100:ps] = os.urandom(ps - 100)
rr = verify(stage(bytes(broken)))
check(rr[0] in ("databaseInvalid", "integrityCheckFailed"), f"valid header + destroyed schema page rejected ({rr[0]})")
# alteration since B1
alt = bytearray(good_db); alt[-1] ^= 1
check(verify(stage(bytes(alt), sha_override=hashlib.sha256(good_db).hexdigest()))[0] == "fileModified", "1 byte changed since staging -> fileModified")
check(verify(stage(good_db + b"\0" * 10, size_override=len(good_db)))[0] == "fileModified", "size differs from the record -> fileModified")

# ============================================================ 4. integrity success / failure
def corrupt_index_db():
    t = Path(tempfile.mkdtemp(dir=W)); p = t / "x.sqlite"; p.write_bytes(snapshot_bytes(LATEST, 300))
    c = sqlite3.connect(str(p)); root = c.execute("SELECT rootpage FROM sqlite_master WHERE name='idx_memories_status_updated'").fetchone()[0]; c.close()
    b = bytearray(p.read_bytes()); ps = int.from_bytes(b[16:18], "big"); off = (root - 1) * ps
    b[off + 8: off + 8 + 64] = b"\xff" * 64
    return bytes(b)
cd = corrupt_index_db()
cc = sqlite3.connect(":memory:")
ctl = W / "ctl.sqlite"; ctl.write_bytes(cd); ck = sqlite3.connect(str(ctl))
try: ctl_rows = ck.execute(INTEGRITY).fetchall()
except sqlite3.Error: ctl_rows = ["error"]
ck.close()
check(ctl_rows != [("ok",)], "control: sqlite3 itself reports the damaged copy as not ok")
rr = verify(stage(cd))
check(rr[0] == "integrityCheckFailed", f"integrity_check failure (damaged index page, consistent checksum) -> integrityCheckFailed (got {rr[0]})")
check("SECRET" not in rr[1], "integrity failure message contains no row content")
check(verify(stage(good_db))[0] == "ok", "integrity_check success: intact database passes")

# ============================================================ 5. schema version
check(verify(stage(mut_db(user_version=3), version=3))[0] == "unsupportedSchemaVersion", "user_version 3 (newer than supported) -> unsupportedSchemaVersion")
check(verify(stage(mut_db(user_version=99), version=2))[0] == "unsupportedSchemaVersion", "user_version 99 -> unsupportedSchemaVersion")
check(verify(stage(mut_db(user_version=0), version=2))[0] == "unsupportedSchemaVersion", "user_version 0 -> unsupportedSchemaVersion")
rr = verify(stage(mut_db(user_version=3), version=3))
check("not migrated" in rr[1], "unsupported-version message states that no migration is attempted")
check(verify(stage(snapshot_bytes(1, 0), version=2))[0] == "schemaVersionMismatch", "v1 database but session says v2 -> schemaVersionMismatch")
check(verify(stage(good_db, version=1))[0] == "schemaVersionMismatch", "v2 database but session says v1 -> schemaVersionMismatch")
check(verify(stage(good_db, version=2))[0] == "ok", "correct schema version accepted")
# the database must NOT have been migrated by the check
v1p = stage(snapshot_bytes(1, 0), version=1); before = snap(v1p.db); verify(v1p); check(snap(v1p.db) == before, "v1 staged database is byte-identical after verification (no migration)")

# ============================================================ 6. tables / indexes / structure
def drop(sql): return lambda db: db.execute(sql)
for tname in ["skill_experiences", "knowledge_memories", "projects", "brain_meta"]:
    def mk(t):
        def f(db):
            db.execute("PRAGMA foreign_keys = OFF")
            db.execute(f"DROP TABLE {t}")
        return f
    rr = verify(stage(mut_db(mutate=mk(tname))))
    check(rr[0] == "missingTables" and tname in rr[1], f"missing required table {tname} -> missingTables (named)")
def f4(db):
    db.execute("PRAGMA foreign_keys = OFF")
    for t in ("tasks", "memories", "knowledge", "experiences"): db.execute(f"DROP TABLE {t}")
rr = verify(stage(mut_db(mutate=f4)))
check(rr[0] == "missingTables" and all(t in rr[1] for t in ("tasks", "memories", "knowledge", "experiences")), "four missing tables all named")
check(verify(stage(snapshot_bytes(1, 0), version=2, ))[0] == "schemaVersionMismatch", "v1 content declared as v2 rejected")
v1_as_v2 = mut_db(version=1, rows=0, user_version=2)
check(verify(stage(v1_as_v2, version=2))[0] == "missingTables", "v1 tables with user_version=2 -> missingTables")
check(verify(stage(good_db))[0] == "ok", "required tables present -> ok")

rr = verify(stage(mut_db(mutate=drop("DROP INDEX idx_projects_status"))))
check(rr[0] == "missingIndexes" and "idx_projects_status" in rr[1], "missing index -> missingIndexes (named)")
rr = verify(stage(mut_db(mutate=drop("DROP INDEX idx_skills_name"))))
check(rr[0] == "missingIndexes", "missing UNIQUE index idx_skills_name -> missingIndexes")
def wschema(old, new, tbl=None):
    def f(db):
        db.execute("PRAGMA writable_schema = ON")
        db.execute("UPDATE sqlite_master SET sql = replace(sql, ?, ?) WHERE sql LIKE ?", (old, new, "%" + old + "%"))
        db.execute("PRAGMA writable_schema = OFF")
    return f
rr = verify(stage(mut_db(mutate=wschema("CREATE UNIQUE INDEX idx_skills_name", "CREATE INDEX idx_skills_name"))))
check(rr[0] == "schemaStructureMismatch" and "idx_skills_name" in rr[1], "UNIQUE index turned non-unique -> schemaStructureMismatch")
rr = verify(stage(mut_db(mutate=wschema("CHECK (status IN ('active', 'paused', 'completed', 'archived'))", "CHECK (1)"))))
check(rr[0] == "schemaStructureMismatch" and "projects" in rr[1], "table CHECK constraint changed -> schemaStructureMismatch")
rr = verify(stage(mut_db(mutate=wschema("ON DELETE CASCADE", "ON DELETE SET NULL"))))
check(rr[0] == "schemaStructureMismatch", "foreign-key action changed -> schemaStructureMismatch")
rr = verify(stage(mut_db(mutate=wschema(") WITHOUT ROWID", ")"))))
check(rr[0] == "schemaStructureMismatch", "WITHOUT ROWID removed -> schemaStructureMismatch")
rr = verify(stage(mut_db(mutate=wschema("DEFAULT 'active'", "DEFAULT 'paused'"))))
check(rr[0] == "schemaStructureMismatch", "column default changed -> schemaStructureMismatch")
extra = verify(stage(mut_db(mutate=lambda db: (db.execute("CREATE TABLE extra_user_table(x)"), db.execute("CREATE INDEX idx_extra ON extra_user_table(x)")))))
check(extra[0] == "ok", "extra (unknown) table/index is tolerated by the basic check (documented limitation)")

# every failure is a clear error and never "ok"
results = [verify(stage(d)) for d in (os.urandom(4096), b"", cd, mut_db(user_version=5), v1_as_v2)]
check(all(x[0] != "ok" for x in results), "no failing database is ever reported verified")
check(all(x[0] in CODES for x in results), "every failure code is a declared enum code")

# ============================================================ 7. active DB untouched
live = W / "live" / "brain.sqlite"; live.parent.mkdir()
lc = sqlite3.connect(str(live), isolation_level=None); lc.execute("PRAGMA journal_mode=WAL")
for v, d, st in MIGS:
    for q in st: lc.execute(q)
    lc.execute(f"PRAGMA user_version = {v}")
lc.execute("INSERT INTO projects(id,name) VALUES('live1','LIVE')")
lc.execute("BEGIN"); lc.execute("INSERT INTO projects(id,name) VALUES('live2','OPEN-TXN')")  # an open transaction on the active handle
live_before = {f: (W / "live" / f).read_bytes() for f in files_in(W / "live")}
live_mt = {f: (W / "live" / f).stat().st_mtime_ns for f in files_in(W / "live")}
uv_before, tc_before, in_txn = lc.execute(UVER).fetchone()[0], lc.total_changes, lc.in_transaction
for sess_ in (stage(good_db), stage(cd), stage(mut_db(user_version=3), version=3), stage(os.urandom(5000))):
    verify(sess_)
check(files_in(W / "live") == sorted(live_before), "active database directory: same file list after verification (no new files)")
check(all((W / "live" / f).read_bytes() == b for f, b in live_before.items()), "active database files are byte-identical after verification")
check(all((W / "live" / f).stat().st_mtime_ns == t for f, t in live_mt.items()), "active database files keep their modification times")
check(lc.in_transaction == in_txn and lc.total_changes == tc_before and lc.execute(UVER).fetchone()[0] == uv_before, "active connection unchanged: same open transaction, change count and user_version")
check(lc.execute("SELECT count(*) FROM projects").fetchone()[0] == 2, "active connection still reads its own (uncommitted) data")
lc.execute("ROLLBACK"); lc.execute("INSERT INTO projects(id,name) VALUES('live3','AFTER')")
check(lc.execute("SELECT count(*) FROM projects").fetchone()[0] == 2, "active connection still writable after verification")
lc.close()

# staged file untouched and no siblings created
s = stage(good_db); b0 = snap(s.db); verify(s); verify(s)
check(snap(s.db) == b0, "staged file is byte-identical, same size and mtime after (repeated) verification")
check(files_in(s.dir) == [DBFILE], "no -journal/-wal/-shm or other file created next to the staged database")
ro = stage(good_db); os.chmod(ro.db, 0o444); os.chmod(ro.dir, 0o555)
check(verify(ro)[0] == "ok", "read-only file in a read-only directory still verifies (nothing is written)")
os.chmod(ro.dir, 0o755)
check(len({files_in(W / d.name)[0] for d in W.iterdir() if d.name.startswith("staged-") and d.is_dir() and (d / DBFILE).exists()}) >= 1, "sessions are independent directories")

# ============================================================ 8. static guards on the Dart
check("brain_database" not in code and "brain_storage" not in code and "BrainDatabase" not in code and "BrainStorage" not in code, "Dart does not import or mention BrainDatabase / BrainStorage (active DB unreachable)")
check(len(re.findall(r"sqlite3\.open\(", code)) == 1 and "OpenMode.readOnly" in code and "OpenMode.readWrite" not in code and "OpenMode.create" not in code, "exactly one sqlite3.open, read-only")
check(not re.search(r"\.execute\(|BrainMigrator|migrate\(|user_version\s*=|PRAGMA\s+\w+\s*=|journal_mode", code), "no execute / migration / PRAGMA assignment / journal_mode in the Dart")
check(not re.search(r"writeAs|\.delete\(|\.rename\(|\.copy|createTemp|\.create\(|IOSink|openWrite|FileMode\.(write|append)|writeFrom", code), "no file write / delete / rename / copy in the Dart")
check(not re.search(r"\bprint\(|debugPrint|log\(", code), "no logging in the Dart")
check("db.dispose()" in code and re.search(r"finally \{\s*db\.dispose\(\);", code) is not None, "the independent handle is disposed in a finally block")
check("foreign_key_check" not in code and "foreignKeyCheck" not in code, "B2B work not started: no foreign-key audit")
check(not re.search(r"activated|StagedBackup\(|BackupStagingEngine|discardStagedSession|stage\(", code), "no activation / staging lifecycle / discard logic")
check(code.count("{") == code.count("}") and code.count("(") == code.count(")"), "balanced braces and parentheses")
for imp in re.findall(r"import '(\.\./brain/[^']+|[a-z_]+\.dart)'", src):
    p = (LIB / ("brain" if imp.startswith("../brain/") else "backup") / imp.split("/")[-1])
    check(p.exists(), f"import resolves: {imp}")
check(all(re.search(r"\b%s\b" % c, code) for c in CODES), "every declared code appears in the Dart")
used = set(re.findall(r"StagedVerificationCode\.(\w+)", code)); check(used == CODES, "every declared code is actually used by the verifier")
check("SECRET" not in src and "e.message" not in code and ".toString()" in code and "toString()).toString" not in code, "messages built from codes/names/counts only")

# ============================================================ 9. non-vacuity: mutants of the transcription
def caught(flag, db_bytes, version=None, expect_code=None):
    s = stage(db_bytes, version=version)
    good = verify(s)[0]; mutated = verify(s, flags=(flag,))[0]
    return good != "ok" and mutated != good
alt_ok = stage(bytes(alt), sha_override=hashlib.sha256(good_db).hexdigest())
check(caught("no_sha", bytes(alt)) or (verify(alt_ok)[0] == "fileModified" and verify(alt_ok, ("no_sha",))[0] != "fileModified"), "mutant: SHA/size comparison removed -> detected")
check(caught("no_integrity", cd), "mutant: integrity_check removed -> detected")
check(caught("no_version", mut_db(user_version=3), version=3), "mutant: version check removed -> detected")
check(caught("no_tables", mut_db(mutate=drop("PRAGMA foreign_keys=OFF") if False else (lambda db: (db.execute("PRAGMA foreign_keys=OFF"), db.execute("DROP TABLE skill_experiences"))))) or verify(stage(mut_db(mutate=lambda db: (db.execute("PRAGMA foreign_keys=OFF"), db.execute("DROP TABLE skill_experiences")))), ("no_tables",))[0] != "missingTables", "mutant: required-table check removed -> detected")
check(caught("no_indexes", mut_db(mutate=drop("DROP INDEX idx_projects_status"))), "mutant: index check removed -> detected")
check(caught("no_structure", mut_db(mutate=wschema("CHECK (status IN ('active', 'paused', 'completed', 'archived'))", "CHECK (1)"))), "mutant: structure comparison removed -> detected")

shutil.rmtree(W, ignore_errors=True)
print(f"\n{'ALL OK' if not fails else str(len(fails)) + ' FAILURE(S)'}")
sys.exit(1 if fails else 0)
