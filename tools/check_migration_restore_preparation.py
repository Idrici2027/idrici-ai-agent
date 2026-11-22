#!/usr/bin/env python3
"""Migration RESTORE PREPARATION — transcription check (does NOT run Dart).

Mirrors backup_migration_restore_preparation.dart: re-check of the imported package,
exact copy into an isolated staging session (<root>/.tmp/staging-<id> -> staged-<id>),
read-only open + basic verification (the REAL verifier transcription from
check_staged_verifier.py, real SQLite), discard of a failed session, live database and
imported package untouched, never activated.
Real validation: cd android_app && flutter test test/backup/backup_migration_restore_preparation_test.dart
"""
import contextlib, hashlib, io, json, os, re, shutil, sys, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
SRC = (ROOT / "android_app/lib/backup/backup_migration_restore_preparation.dart").read_text()
CODE = re.sub(r"//.*", "", SRC)
fails = []
def check(c, m):
    print(("PASS " if c else "FAIL ") + m)
    if not c: fails.append(m)

# ---- REAL verifier transcription (library half of check_staged_verifier.py, silent)
vt = (ROOT / "tools/check_staged_verifier.py").read_text().split("# ============================================================ helpers")[0]
V = {"__file__": str(ROOT / "tools/check_staged_verifier.py"), "__name__": "verifier_tool"}
with contextlib.redirect_stdout(io.StringIO()):
    exec(compile(vt, "check_staged_verifier(lib)", "exec"), V)
verify, Session, snapshot_bytes, LATEST, DBFILE, STAGED_P = (V[k] for k in ("verify", "Session", "snapshot_bytes", "LATEST", "DBFILE", "STAGED_P"))
H = lambda b: hashlib.sha256(b).hexdigest()
SESSION_FILE = re.search(r"kStagingSessionFileName = '([^']+)'", (ROOT/"android_app/lib/backup/backup_staging.dart").read_text()).group(1)
WORK_P = re.search(r"kStagingWorkPrefix = '([^']+)'", (ROOT/"android_app/lib/backup/backup_staging.dart").read_text()).group(1)
IMPORTED_P = re.search(r"kMigrationImportedPrefix = '([^']+)'", (ROOT/"android_app/lib/backup/backup_migration_import.dart").read_text()).group(1)
CODES = {c.strip() for c in re.search(r"enum MigrationRestorePreparationCode \{(.*?)\n\}", CODE, re.S).group(1).replace("\n", " ").split(",") if c.strip()}

W = Path(tempfile.mkdtemp(prefix="mig-restore-prep-"))
def within(c, p): return c == p or c.startswith(p + os.sep)

class Imp:  # ImportedMigrationPackage
    pass

def make_import(root, data, version=2, tamper_session=None, name=None):
    iid = name or "abc123"
    d = Path(root) / "imports" / f"{IMPORTED_P}{iid}"; d.mkdir(parents=True)
    (d / "brain.sqlite").write_bytes(data)
    sess = {"status": "imported", "activated": False, "importId": iid, "databaseSha256": H(data), "databaseSizeBytes": len(data)}
    sess.update(tamper_session or {})
    (d / "import-session.json").write_text(json.dumps(sess))
    i = Imp(); i.id, i.dir, i.db, i.sha, i.size, i.version = iid, str(d), str(d / "brain.sqlite"), H(data), len(data), version
    i.backup_id, i.brain_id, i.activated = "0123456789abcdef", "brain-1", False
    return i

def prepare(imp, root, live, flags=()):
    """Transcription of MigrationRestorePreparer.prepare. Returns dict."""
    flags = set(flags); stage = "checking"; work = None; published = None
    def fail(code, msg, vc=None):
        nonlocal published
        disc = False
        if published and os.path.isdir(published):
            shutil.rmtree(published); disc = True
        return dict(ok=False, code=code, stage=stage, vcode=vc, discarded=disc)
    sroot = os.path.abspath(os.path.join(root, "staging")); lv = os.path.abspath(live); pk = os.path.abspath(imp.dir)
    try:
        if any(within(a, b) for a, b in ((sroot, lv), (lv, sroot), (sroot, pk), (pk, sroot), (pk, lv), (lv, pk))):
            return fail("unsafeStagingLocation", "")
        if not os.path.basename(pk).startswith(IMPORTED_P) or imp.db != os.path.join(imp.dir, "brain.sqlite") or imp.activated or not imp.sha:
            return fail("packageNotImported", "")
        if not (1 <= imp.version <= LATEST): return fail("unsupportedSchemaVersion", "")
        try:
            raw = json.loads(Path(imp.dir, "import-session.json").read_text())
            if raw.get("status") != "imported" or raw.get("activated") is not False or raw.get("importId") != imp.id or raw.get("databaseSha256") != imp.sha or raw.get("databaseSizeBytes") != imp.size:
                return fail("packageNotImported", "")
        except Exception: return fail("packageNotImported", "")
        if not os.path.isfile(imp.db) or os.path.islink(imp.db): return fail("importedDatabaseMissing", "")
        data = Path(imp.db).read_bytes()
        if len(data) != imp.size or H(data) != imp.sha: return fail("importedDatabaseModified", "")
        stage = "copying"
        tmp = Path(sroot) / ".tmp"; tmp.mkdir(parents=True, exist_ok=True)
        work = Path(tempfile.mkdtemp(prefix=WORK_P, dir=tmp)); sid = work.name[len(WORK_P):]
        if "no_space" in flags: shutil.rmtree(work); return fail("insufficientStorage", "")
        (work / DBFILE).write_bytes(data)
        if "corrupt_copy" in flags: (work / DBFILE).write_bytes(data[:-1] + bytes([data[-1] ^ 1]))
        c = (work / DBFILE).read_bytes()
        if len(c) != imp.size or H(c) != imp.sha:
            shutil.rmtree(work); return fail("checksumMismatch", "")
        stage = "publishing"
        final = Path(sroot) / f"{STAGED_P}{sid}"
        (work / SESSION_FILE).write_text(json.dumps({"stagingFormatVersion": 1, "sessionId": sid, "backupId": imp.backup_id, "brainId": imp.brain_id,
            "formatVersion": 1, "sourceSchemaVersion": imp.version, "databaseFile": DBFILE, "databaseSha256": imp.sha, "databaseSizeBytes": imp.size,
            "stagedAt": "2026-01-01T00:00:00Z", "verified": False, "activated": False}))
        if final.exists(): shutil.rmtree(work); return fail("publishFailed", "")
        work.rename(final); published = str(final); work = None
        stage = "verifying"
        res = verify(Session(str(final), imp.version, imp.sha, imp.size))
        if res[0] != "ok": return fail("verificationFailed", "", res[0])
        return dict(ok=True, dir=str(final), db=str(final / DBFILE), report=res[1], activated=False)
    finally:
        if work is not None and published is None and work.exists(): shutil.rmtree(work)

def snap(p): p = Path(p); return (p.read_bytes(), p.stat().st_mtime_ns)
def tree(p): return sorted(str(x.relative_to(p)) for x in Path(p).rglob("*")) if Path(p).exists() else []

# ---------- 1. contract (extracted from Dart)
check(CODES == {"unsafeStagingLocation","packageNotImported","importedDatabaseMissing","importedDatabaseModified","unsupportedSchemaVersion","insufficientStorage","permissionDenied","copyFailed","interrupted","checksumMismatch","publishFailed","verificationFailed","internalError"}, "failure codes extracted from Dart are the documented ones")
check(DBFILE == "brain-staged.sqlite" and STAGED_P == "staged-" and WORK_P == "staging-" and IMPORTED_P == "imported-", "existing staging/import constants reused (brain-staged.sqlite, staged-, staging-, imported-)")

# ---------- 2. valid package -> prepared, staged copy verified, everything else untouched
good = snapshot_bytes(LATEST, 3)
root = W / "ok"; live = root / "live"; live.mkdir(parents=True); (live / "idrici_brain.db").write_bytes(b"LIVE-DB-BYTES" * 100)
imp = make_import(root, good)
live_before, imp_before = snap(live / "idrici_brain.db"), snap(imp.db)
imp_tree = tree(imp.dir)
r = prepare(imp, root, live)
check(r["ok"], "valid imported package is prepared")
check(r["ok"] and r["dir"].startswith(str(root / "staging" / STAGED_P)) and r["db"] == os.path.join(r["dir"], DBFILE), "staged database location is <staging>/staged-<id>/brain-staged.sqlite")
check(r["ok"] and Path(r["db"]).read_bytes() == good, "staged database is an exact byte copy of the imported database")
check(r["ok"] and r["report"]["sha"] == imp.sha and r["report"]["version"] == 2, "verification report carries the SHA-256 and schema version")
check(snap(live / "idrici_brain.db") == live_before, "live database unchanged (bytes and mtime)")
check(snap(imp.db) == imp_before and tree(imp.dir) == imp_tree, "imported package unchanged (bytes, mtime, file set)")
check(r["ok"] and r["activated"] is False, "result reports activated == false")
check(tree(root / "live") == ["idrici_brain.db"], "nothing is created in the live directory")
check(not any(x.startswith(".tmp/staging-") for x in tree(root / "staging")), "no work directory left behind")
sess = json.loads(Path(r["dir"], SESSION_FILE).read_text())
check(sess["activated"] is False and sess["databaseSha256"] == imp.sha and sess["sourceSchemaVersion"] == 2, "session record is the existing staging record (not activated)")
r2 = prepare(imp, root, live)
check(r2["ok"] and r2["dir"] != r["dir"], "second preparation creates a new session, never overwrites")

# ---------- 3. refusals: no staged session left, live + import untouched
def refused(label, imp_, code, flags=(), vcode=None, root_=None, live_=None):
    rt = root_ or root; lv = live_ or live
    before = snap(lv / "idrici_brain.db"); sessions = [x for x in tree(rt / "staging") if x.startswith(STAGED_P) and "/" not in x]
    res = prepare(imp_, rt, lv, flags)
    after = [x for x in tree(rt / "staging") if x.startswith(STAGED_P) and "/" not in x]
    check((not res["ok"]) and res["code"] == code and (vcode is None or res["vcode"] == vcode), f"{label} -> {code}" + (f"/{vcode}" if vcode else ""))
    check(after == sessions and snap(lv / "idrici_brain.db") == before, f"{label}: no new staged session, live unchanged")
    check(not [x for x in tree(rt / "staging") if x.startswith(".tmp/staging-")], f"{label}: no work directory left")

refused("staging root inside live directory", make_import(W / "r1", good, name="r1"), "unsafeStagingLocation", root_=None, live_=None) if False else None
rl = W / "r1"; (rl / "x").mkdir(parents=True); (rl / "x" / "idrici_brain.db").write_bytes(b"L")
i1 = make_import(rl, good, name="r1")
check(prepare(i1, rl, rl / "staging")["code"] == "unsafeStagingLocation", "staging root equal to live directory refused")
check(prepare(i1, rl, rl)["code"] == "unsafeStagingLocation", "live directory containing the staging root refused")
tam = make_import(W / "r2", good, name="t1"); Path(tam.db).write_bytes(good + b"x")
(W / "r2" / "live").mkdir(); (W / "r2" / "live" / "idrici_brain.db").write_bytes(b"L")
refused("imported database modified after import", tam, "importedDatabaseModified", root_=W / "r2", live_=W / "r2" / "live")
mis = make_import(W / "r3", good, name="m1"); os.remove(mis.db)
(W / "r3" / "live").mkdir(); (W / "r3" / "live" / "idrici_brain.db").write_bytes(b"L")
refused("imported database missing", mis, "importedDatabaseMissing", root_=W / "r3", live_=W / "r3" / "live")
def fresh(tag, data=good, **kw):
    rt = W / tag; (rt / "live").mkdir(parents=True); (rt / "live" / "idrici_brain.db").write_bytes(b"LIVE")
    return rt, rt / "live", make_import(rt, data, **kw)
rt, lv, i = fresh("r4", tamper_session={"status": "failed"}); refused("import record says not imported", i, "packageNotImported", root_=rt, live_=lv)
rt, lv, i = fresh("r5", tamper_session={"activated": True}); refused("import record says activated", i, "packageNotImported", root_=rt, live_=lv)
rt, lv, i = fresh("r6"); os.remove(Path(i.dir) / "import-session.json"); refused("import record missing", i, "packageNotImported", root_=rt, live_=lv)
rt, lv, i = fresh("r7"); i.db = i.db + "x"; refused("database path not the constant import path", i, "packageNotImported", root_=rt, live_=lv)
rt, lv, i = fresh("r8", name="x"); i.dir = str(Path(rt) / "imports" / "other-x"); refused("not an imported-* directory", i, "packageNotImported", root_=rt, live_=lv)
rt, lv, i = fresh("r9", version=99); refused("unsupported schema version (no migration)", i, "unsupportedSchemaVersion", root_=rt, live_=lv)
rt, lv, i = fresh("r10"); refused("insufficient storage", i, "insufficientStorage", flags=("no_space",), root_=rt, live_=lv)
rt, lv, i = fresh("r11"); refused("copy differs from imported database", i, "checksumMismatch", flags=("corrupt_copy",), root_=rt, live_=lv)

# ---------- 4. database that cannot be opened safely: staged session created then DISCARDED
bad = b"not a sqlite database " * 200
rt, lv, i = fresh("v1", bad)
res = prepare(i, rt, lv)
check((not res["ok"]) and res["code"] == "verificationFailed" and res["vcode"] == "databaseInvalid" and res["discarded"], "non-SQLite file -> verificationFailed/databaseInvalid, session discarded")
check(not [x for x in tree(rt / "staging") if x.startswith(STAGED_P)] and snap(Path(i.db))[0] == bad and snap(lv / "idrici_brain.db")[0] == b"LIVE", "nothing left staged; imported package and live database intact")
rt, lv, i = fresh("v2", snapshot_bytes(LATEST, 3, lambda db: db.execute("PRAGMA user_version = 1")), version=2)
res = prepare(i, rt, lv)
check((not res["ok"]) and res["vcode"] in ("schemaVersionMismatch", "missingTables", "schemaStructureMismatch", "missingIndexes") and res["discarded"], f"schema mismatch is caught by the reused verifier ({res.get('vcode')}) and discarded")
rt, lv, i = fresh("v3", snapshot_bytes(LATEST, 3, lambda db: db.execute("DROP TABLE memories")))
res = prepare(i, rt, lv)
check((not res["ok"]) and res["vcode"] in ("missingTables", "schemaStructureMismatch") and res["discarded"], f"missing table is caught by the reused verifier ({res.get('vcode')})")

# ---------- 5. static guards on the Dart source
check("sqlite3" not in CODE.replace("StagedDatabaseVerifier", ""), "Dart file does not import or call sqlite3 (opening is delegated to the reused verifier)")
check("BrainDatabase" not in CODE and "BrainStorage" not in CODE, "Dart file never references BrainDatabase / BrainStorage (live database unreachable)")
check(not re.search(r"liveDatabaseDirectory\.(create|delete|list|rename|exists)", CODE) and "writeAsBytes" not in CODE, "live directory is only used in the pure path guard")
check(all(w in CODE for w in ("StagedDatabaseVerifier", "StagedBackup(", "kStagedDatabaseFileName", "BackupStagingEngine", "ImportedMigrationPackage", "kMigrationImportSessionFileName")), "reuses the existing verifier, staging record/constants/engine and import types")
check(not re.search(r"\.rename\((?!finalDir)", CODE) and "imported.directory).delete" not in CODE and "Directory(imported" not in CODE, "imported package is never renamed, moved or deleted")
check("activated => false" in CODE and "ActivationJournal" not in CODE and "SwapEngine" not in CODE and "brainMigrations" not in CODE, "never activates, swaps, journals or migrates")

shutil.rmtree(W, ignore_errors=True)
print(f"\n{len(fails)} failure(s)")
sys.exit(1 if fails else 0)
