#!/usr/bin/env python3
"""Migration manifest validation — transcription check (does NOT run Dart).

Mirrors backup_migration_manifest_validation.dart: required files, metadata
structure, manifest checks, digest and metadata<->manifest agreement, explicit
status with all reasons, package directory never modified.
Real validation: cd android_app && flutter test test/backup/backup_migration_manifest_validation_test.dart
"""
import hashlib, json, os, re, shutil, sys, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
SRC = (ROOT/"android_app/lib/backup/backup_migration_manifest_validation.dart").read_text()
fails = []
def check(c, m):
    print(("PASS " if c else "FAIL ") + m)
    if not c: fails.append(m)
H = lambda b: hashlib.sha256(b).hexdigest()
FILES = ["migration.json", "manifest.json", "checksums.sha256", "brain.sqlite"]
HEX = re.compile(r"^[0-9a-f]{64}$")
isint = lambda v: isinstance(v, int) and not isinstance(v, bool)
isstr = lambda v: isinstance(v, str) and v != ""

def build(d):
    db = b"SQLite format 3\0" + b"x" * 3000
    man = {"format": "idrici-brain-backup", "formatVersion": 1, "backupId": "abc", "createdAt": "2026-01-01T00:00:00Z",
           "appVersion": "1.0.0", "database": {"entry": "brain.sqlite", "brainId": "b1", "brainCreatedAt": "x",
           "sizeBytes": len(db), "sha256": H(db), "schemaVersion": 2, "tableCounts": {}}}
    mb = json.dumps(man).encode(); sums = f"{H(db)}  brain.sqlite\n".encode()
    meta = {"packageFormat": "idrici-migration-package", "packageFormatVersion": 1, "backupFormat": "idrici-brain-backup",
            "backupFormatVersion": 1, "schemaVersion": 2, "appVersion": "1.0.0", "backupId": "abc", "brainId": "b1",
            "createdAt": "2026-01-01T00:00:00Z",
            "entries": {"manifest.json": {"size": len(mb), "sha256": H(mb)}, "checksums.sha256": {"size": len(sums), "sha256": H(sums)},
                        "brain.sqlite": {"size": len(db), "sha256": H(db)}}}
    os.makedirs(d)
    for n, b in zip(FILES, [json.dumps(meta).encode(), mb, sums, db]): Path(d, n).write_bytes(b)

def validate(d):
    """Returns list of (code, field)."""
    out = []; add = lambda c, f=None: out.append((c, f))
    if not os.path.isdir(d): return [("directoryMissing", None)]
    sizes = {}
    for n in FILES:
        p = os.path.join(d, n)
        if not os.path.lexists(p): add("requiredFileMissing", n); continue
        if os.path.islink(p) or not os.path.isfile(p): add("requiredFileInvalid", n); continue
        if os.path.getsize(p) == 0: add("requiredFileInvalid", n); continue
        sizes[n] = os.path.getsize(p)
    rd = lambda n: Path(d, n).read_bytes() if n in sizes else None
    meta = None
    if "migration.json" in sizes:
        try:
            meta = json.loads(rd("migration.json"))
            if not isinstance(meta, dict): add("metadataMalformed", "migration.json"); meta = None
        except Exception: add("metadataUnreadable", "migration.json")
    mb, cb = rd("manifest.json"), rd("checksums.sha256")
    if meta is not None:
        if meta.get("packageFormat") != "idrici-migration-package": add("metadataFieldInvalid", "packageFormat")
        if meta.get("packageFormatVersion") != 1: add("metadataFieldInvalid", "packageFormatVersion")
        if meta.get("backupFormat") != "idrici-brain-backup": add("metadataFieldInvalid", "backupFormat")
        for k in ["backupFormatVersion", "schemaVersion"]:
            if not isint(meta.get(k)) or meta[k] < 1: add("metadataFieldInvalid", k)
        for k in ["appVersion", "backupId", "brainId", "createdAt"]:
            if not isstr(meta.get(k)): add("metadataFieldInvalid", k)
        ents = meta.get("entries")
        if not isinstance(ents, dict): add("metadataFieldInvalid", "entries")
        else:
            for n in FILES[1:]:
                e = ents.get(n)
                if not isinstance(e, dict): add("metadataFieldInvalid", f"entries.{n}"); continue
                if not isint(e.get("size")) or e["size"] <= 0: add("metadataFieldInvalid", f"entries.{n}.size")
                if not isinstance(e.get("sha256"), str) or not HEX.match(e["sha256"]): add("metadataFieldInvalid", f"entries.{n}.sha256")
    man = None; compat_ok = False
    if mb is not None:
        try:
            man = json.loads(mb)
            if not isinstance(man, dict): add("manifestIncompatible", "manifest.json"); man = None
        except Exception: add("manifestIncompatible", "manifest.json")
        if man is not None:
            before = len(out)
            if man.get("format") != "idrici-brain-backup": add("manifestIncompatible", "format")
            if man.get("formatVersion") != 1: add("manifestIncompatible", "formatVersion")
            for k in ["backupId", "createdAt", "appVersion"]:
                if not isstr(man.get(k)): add("manifestIncompatible", k)
            db = man.get("database")
            if not isinstance(db, dict): add("manifestIncompatible", "database")
            else:
                if db.get("entry") != "brain.sqlite": add("manifestIncompatible", "database.entry")
                for k in ["brainId", "brainCreatedAt"]:
                    if not isstr(db.get(k)): add("manifestIncompatible", f"database.{k}")
                if not isint(db.get("sizeBytes")) or db["sizeBytes"] <= 0: add("manifestIncompatible", "database.sizeBytes")
                if not isinstance(db.get("sha256"), str) or not HEX.match(db["sha256"]): add("manifestIncompatible", "database.sha256")
                if not isint(db.get("schemaVersion")): add("manifestIncompatible", "database.schemaVersion")
                if not isinstance(db.get("tableCounts"), dict): add("manifestIncompatible", "database.tableCounts")
            compat_ok = len(out) == before
    if meta is not None and isinstance(meta.get("entries"), dict):
        ents = meta["entries"]
        for n, b in (("manifest.json", mb), ("checksums.sha256", cb)):
            e = ents.get(n)
            if b is not None and isinstance(e, dict) and (e.get("size") != len(b) or e.get("sha256") != H(b)):
                add("entryDigestMismatch", n)
        e = ents.get("brain.sqlite")
        if isinstance(e, dict) and "brain.sqlite" in sizes and isint(e.get("size")) and e["size"] != sizes["brain.sqlite"]:
            add("entryDigestMismatch", "brain.sqlite")
        if compat_ok:
            db = man["database"]
            for k, v in [("schemaVersion", db["schemaVersion"]), ("backupFormatVersion", man["formatVersion"]),
                         ("appVersion", man["appVersion"]), ("backupId", man["backupId"]),
                         ("createdAt", man["createdAt"]), ("brainId", db["brainId"])]:
                if meta.get(k) != v: add("metadataManifestMismatch", k)
            e = ents.get("brain.sqlite")
            if isinstance(e, dict):
                if e.get("sha256") != db["sha256"]: add("metadataManifestMismatch", "entries.brain.sqlite.sha256")
                if e.get("size") != db["sizeBytes"]: add("metadataManifestMismatch", "entries.brain.sqlite.size")
    return out

def snap(d): return {n: Path(d, n).read_bytes() for n in os.listdir(d)}
def mutate(base, fn):
    d = base + "_m"; shutil.rmtree(d, ignore_errors=True); shutil.copytree(base, d); fn(d); return validate(d)
def edit_json(name, fn):
    def go(d):
        p = Path(d, name); j = json.loads(p.read_text()); fn(j); p.write_text(json.dumps(j))
    return go

tmp = tempfile.mkdtemp(); base = os.path.join(tmp, "imported-1"); build(base)
before = snap(base)
check(validate(base) == [], "valid package -> no issues (status valid)")
check(snap(base) == before, "validation leaves the package byte-for-byte unchanged")
check(validate(os.path.join(tmp, "nope")) == [("directoryMissing", None)], "missing directory rejected")
r = mutate(base, lambda d: (os.remove(d + "/manifest.json"), os.remove(d + "/brain.sqlite")))
check(("requiredFileMissing", "manifest.json") in r and ("requiredFileMissing", "brain.sqlite") in r, "missing required files all reported")
r = mutate(base, lambda d: Path(d, "checksums.sha256").write_bytes(b""))
check(("requiredFileInvalid", "checksums.sha256") in r, "empty required file rejected")
r = mutate(base, lambda d: (os.remove(d + "/brain.sqlite"), os.mkdir(d + "/brain.sqlite")))
check(("requiredFileInvalid", "brain.sqlite") in r, "directory in place of a file rejected")
r = mutate(base, lambda d: Path(d, "migration.json").write_text("not json"))
check(("metadataUnreadable", "migration.json") in r, "unparseable metadata rejected")
r = mutate(base, lambda d: Path(d, "migration.json").write_text("[]"))
check(("metadataMalformed", "migration.json") in r, "non-object metadata rejected")
def bad_meta(j): j.pop("brainId"); j["schemaVersion"] = "x"; j["packageFormat"] = "o"; j["entries"]["brain.sqlite"]["sha256"] = "zz"
r = mutate(base, edit_json("migration.json", bad_meta))
check({("metadataFieldInvalid", f) for f in ["brainId", "schemaVersion", "packageFormat", "entries.brain.sqlite.sha256"]} <= set(r), "invalid metadata -> every reason reported")
r = mutate(base, edit_json("manifest.json", lambda j: j.update(formatVersion=999)))
check(("manifestIncompatible", "formatVersion") in r and ("entryDigestMismatch", "manifest.json") in r, "incompatible manifest rejected")
r = mutate(base, edit_json("manifest.json", lambda j: j["database"].pop("brainId")))
check(("manifestIncompatible", "database.brainId") in r, "manifest missing required metadata rejected")
r = mutate(base, lambda d: Path(d, "brain.sqlite").write_bytes(b"short"))
check(("entryDigestMismatch", "brain.sqlite") in r, "database size differing from record rejected")
r = mutate(base, edit_json("migration.json", lambda j: j.update(backupId="other")))
check(("metadataManifestMismatch", "backupId") in r, "metadata/manifest disagreement rejected")
r = mutate(base, lambda d: Path(d, "checksums.sha256").write_bytes(b"tampered"))
check(("entryDigestMismatch", "checksums.sha256") in r, "tampered checksums file rejected")
# structural source checks: no mutation APIs, no database open, reuse
check(not re.search(r"\.(delete|rename|writeAs|create|copy)\w*\(|openWrite|sqlite3|openFile|BrainDatabase", SRC), "source has no write/delete/rename/db-open calls")
check("DeviceCompatibilityValidator" in SRC and "checkManifestBytes" in SRC and "kMigrationPackageFormatName" in SRC, "reuses compatibility validator and package constants")
check("activated => false" in SRC, "never reports activation")
shutil.rmtree(tmp, ignore_errors=True)
print(f"{len(fails)} failure(s)"); sys.exit(1 if fails else 0)
