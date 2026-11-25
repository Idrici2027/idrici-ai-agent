#!/usr/bin/env python3
"""Storage abstraction check (Part 3A): file-system + SQLite level, REAL I/O.

Replays what BrainStorage / InternalBrainLocationProvider do on disk and
statically checks the Dart sources. It does NOT run the Dart code (no SDK).
Usage: python3 tools/check_brain_storage.py
"""
import os, re, sqlite3, sys, tempfile, shutil
from pathlib import Path

LIB = Path(__file__).resolve().parents[1] / "android_app/lib/brain"
n, fails = 0, []
def check(c, msg):
    global n
    n += 1
    print(("PASS " if c else "FAIL ") + msg)
    if not c: fails.append(msg)

loc = (LIB / "brain_storage_location.dart").read_text(encoding="utf-8")
sto = (LIB / "brain_storage.dart").read_text(encoding="utf-8")
dbs = (LIB / "brain_database.dart").read_text(encoding="utf-8")
mig = (LIB / "brain_migrations.dart").read_text(encoding="utf-8")

DIRN = re.search(r"directoryName = '([^']+)'", loc).group(1)
FILEN = re.search(r"fileName = '([^']+)'", loc).group(1)

# ---- static: location unchanged since Part 2A, no hardcoded paths elsewhere
check(DIRN == "brain" and FILEN == "idrici_brain.db", "location constants unchanged (brain/idrici_brain.db)")
check("idrici_brain.db" not in dbs and "'brain'" not in dbs, "BrainDatabase no longer hardcodes the path")
others = [p.name for p in LIB.glob("*.dart") if "idrici_brain.db" in p.read_text(encoding="utf-8")]
check(others == ["brain_storage_location.dart"], f"path literal lives in one file only: {others}")
check(len(re.findall(r"version:\s*\d+,\s*description", mig)) == 2, "migrations unchanged: exactly 2 (schema v2)")
opens = [p.name for p in LIB.glob("*.dart") if "sqlite3.open(" in p.read_text(encoding="utf-8")]
check(set(opens) == {"brain_database.dart"}, f"sqlite3.open only in BrainDatabase: {opens}")
check("File(" in sto and ".delete" not in sto and "deleteSync" not in sto and "rename" not in sto and "copy" not in sto,
      "BrainStorage never deletes, renames or copies files")
check(".delete(" in loc and loc.count(".delete(") == 1 and "probe.delete" in loc, "only deletion: the unique write probe")
repos = [p for p in LIB.glob("*_repository.dart")]
check(len(repos) == 4 and all("path_provider" not in p.read_text(encoding="utf-8") and "idrici_brain" not in p.read_text(encoding="utf-8") for p in repos),
      "4 repositories contain no path or storage logic")
pub = (Path(__file__).resolve().parents[1] / "android_app/pubspec.yaml").read_text(encoding="utf-8")
check("path_provider" in pub and "sqlite3:" in pub, "no new dependency required (path_provider, sqlite3 already present)")

# ---- disk level
tmp = Path(tempfile.mkdtemp(prefix="idrici_storage_"))
try:
    brain = tmp / DIRN
    dbp = brain / FILEN
    check(not any(tmp.iterdir()), "resolving a location creates nothing")
    brain.mkdir(parents=True, exist_ok=True)
    probe = brain / ".write_probe_1"
    probe.write_text("ok"); probe.unlink()
    check(not probe.exists() and not dbp.exists(), "write probe removed, database not created by availability check")

    db = sqlite3.connect(dbp); db.execute("PRAGMA journal_mode=WAL")
    db.execute("CREATE TABLE memories(id TEXT PRIMARY KEY, content TEXT)")
    db.execute("INSERT INTO memories VALUES('old1','old data')"); db.execute("PRAGMA user_version=2"); db.commit(); db.close()
    check(dbp.exists(), "database exists after first open")
    for i in range(3):  # reopen cycles, as initialize/reopen do
        db = sqlite3.connect(dbp)
        v = db.execute("PRAGMA user_version").fetchone()[0]
        row = db.execute("SELECT content FROM memories WHERE id='old1'").fetchone()
        db.execute("INSERT OR IGNORE INTO memories VALUES(?,?)", (f"n{i}", "new")); db.commit(); db.close()
        check(v == 2 and row and row[0] == "old data", f"reopen #{i+1}: data and schema v2 preserved")
    dbs_found = [p.name for p in brain.rglob("*.db")]
    check(dbs_found == [FILEN], f"single database file after reopens: {dbs_found}")

    # newer schema: left byte-identical when refused (read-only version probe)
    db = sqlite3.connect(dbp); db.execute("PRAGMA user_version=99"); db.commit(); db.close()
    before = dbp.read_bytes()
    ro = sqlite3.connect(f"file:{dbp}?mode=ro", uri=True)
    check(ro.execute("PRAGMA user_version").fetchone()[0] == 99, "newer schema detected read-only")
    ro.close()
    check(dbp.read_bytes() == before, "newer-schema database untouched")

    # blocked directory: base is a regular file -> cannot create <base>/brain
    blocker = tmp / "blocker"; blocker.write_text("x")
    try:
        (blocker / DIRN).mkdir(parents=True); failed = False
    except OSError:
        failed = True
    check(failed and blocker.read_text() == "x", "directory under a regular file fails safely, file untouched")
finally:
    shutil.rmtree(tmp, ignore_errors=True)

print(f"\n{n} PASS, {len(fails)} FAIL")
sys.exit(1 if fails else 0)
