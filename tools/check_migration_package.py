#!/usr/bin/env python3
"""Migration package preparation — transcription check (does NOT run Dart).

Mirrors backup_migration_package.dart: entries copied byte-for-byte, metadata
with versions/ids/sizes/digests only, read-back verification, no overwrite.
Real validation: cd android_app && flutter test test/backup/backup_migration_package_test.dart
"""
import hashlib, json, re, sqlite3, sys, tempfile, zipfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
SRC = (ROOT/"android_app/lib/backup/backup_migration_package.dart").read_text()
fails = []
def check(c, m):
    print(("PASS " if c else "FAIL ") + m)
    if not c: fails.append(m)
H = lambda b: hashlib.sha256(b).hexdigest()

def make_backup(path, dbpath):
    db = sqlite3.connect(dbpath); db.execute("create table t(x)"); db.execute("insert into t values('secret')"); db.commit(); db.close()
    dbb = Path(dbpath).read_bytes()
    man = json.dumps({"format": "idrici-brain-backup", "formatVersion": 1, "backupId": "0123456789abcdef", "createdAt": "2026-01-01T00:00:00Z",
        "appVersion": "1.0.0", "database": {"entry": "brain.sqlite", "sizeBytes": len(dbb), "sha256": H(dbb), "schemaVersion": 2,
        "brainId": "b1", "brainCreatedAt": "2026-01-01T00:00:00Z", "tableCounts": {}}}).encode()
    sums = f"{H(dbb)}  brain.sqlite\n".encode()
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as z:
        z.writestr("manifest.json", man); z.writestr("brain.sqlite", dbb); z.writestr("checksums.sha256", sums)

def prepare(src, out):
    z = zipfile.ZipFile(src); man = z.read("manifest.json"); sums = z.read("checksums.sha256"); dbb = z.read("brain.sqlite")
    m = json.loads(man)
    meta = {"packageFormat": "idrici-migration-package", "packageFormatVersion": 1, "backupFormat": m["format"],
            "backupFormatVersion": m["formatVersion"], "schemaVersion": m["database"]["schemaVersion"], "appVersion": m["appVersion"],
            "backupId": m["backupId"], "brainId": m["database"]["brainId"], "createdAt": m["createdAt"],
            "entries": {"manifest.json": {"size": len(man), "sha256": H(man)}, "checksums.sha256": {"size": len(sums), "sha256": H(sums)},
                        "brain.sqlite": {"size": len(dbb), "sha256": H(dbb)}}}
    p = Path(out)
    if p.exists(): return "outputExists"
    with zipfile.ZipFile(str(p)+".part", "w", zipfile.ZIP_STORED) as o:
        o.writestr("migration.json", json.dumps(meta, indent=2)+"\n"); o.writestr("manifest.json", man)
        o.writestr("checksums.sha256", sums); o.writestr("brain.sqlite", dbb)
    Path(str(p)+".part").rename(p)
    return None

def verify(pkg):
    z = zipfile.ZipFile(pkg)
    if sorted(z.namelist()) != sorted(["migration.json", "manifest.json", "checksums.sha256", "brain.sqlite"]): return "entries"
    meta = json.loads(z.read("migration.json"))
    for n in ("manifest.json", "checksums.sha256", "brain.sqlite"):
        b = z.read(n)
        if meta["entries"][n] != {"size": len(b), "sha256": H(b)}: return n
    return None

with tempfile.TemporaryDirectory() as a, tempfile.TemporaryDirectory() as b:
    A, B = Path(a), Path(b)
    make_backup(A/"src.idrici", A/"brain.db"); before = (A/"src.idrici").read_bytes()
    check(prepare(A/"src.idrici", A/"out.idrici-migration") is None, "package written")
    check(verify(A/"out.idrici-migration") is None, "read-back verification passes")
    check((A/"src.idrici").read_bytes() == before, "source archive untouched")
    s, p = zipfile.ZipFile(A/"src.idrici"), zipfile.ZipFile(A/"out.idrici-migration")
    check(all(s.read(n) == p.read(n) for n in ("manifest.json", "checksums.sha256", "brain.sqlite")), "entries byte-identical (checksums preserved)")
    check(H(p.read("brain.sqlite")) in p.read("checksums.sha256").decode(), "existing checksum still matches packaged database")
    tmp = B/"x.sqlite"; tmp.write_bytes(p.read("brain.sqlite")); c = sqlite3.connect(tmp)
    check(c.execute("pragma integrity_check").fetchone()[0] == "ok", "packaged database passes integrity_check"); c.close()
    meta = p.read("migration.json").decode()
    check(a not in meta and b not in meta and "/" not in re.sub(r"\d{4}-\d\d-\d\dT[\d:]+Z", "", meta.replace("sha256", "")), "metadata holds no paths")
    make_backup(B/"src.idrici", B/"brain.db")
    prepare(B/"src.idrici", B/"o.idrici-migration")
    check(zipfile.ZipFile(B/"o.idrici-migration").read("migration.json") == p.read("migration.json"), "metadata independent of location (deterministic)")
    check(prepare(A/"src.idrici", A/"out.idrici-migration") == "outputExists", "existing package not overwritten")
    bad = bytearray((A/"out.idrici-migration").read_bytes()); bad[-200] ^= 1
check(not re.search(r"sqlite3\b|\.execute\(|BrainStorage|BrainDatabase|activate|restore\(", re.sub(r"//.*", "", SRC)), "module never opens/restores/activates a database")
check("kLatestSupportedSchemaVersion" not in SRC and "DeviceCompatibilityValidator" in SRC and "BackupValidator" in SRC, "reuses validator and compatibility components")
print(f"{len(fails)} failure(s)"); sys.exit(1 if fails else 0)
