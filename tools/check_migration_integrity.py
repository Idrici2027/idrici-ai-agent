#!/usr/bin/env python3
"""Migration package integrity verification — transcription check (no Dart).

Mirrors backup_migration_integrity.dart: B40 structure validation first, then
size + SHA-256 of manifest.json, checksums.sha256, brain.sqlite against
migration.json, manifest.json and checksums.sha256; explicit per-file result;
package never modified.
Real validation: cd android_app && flutter test test/backup/backup_migration_integrity_test.dart
"""
import hashlib, json, os, re, shutil, sys, tempfile
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
SRC = (ROOT/"android_app/lib/backup/backup_migration_integrity.dart").read_text()
fails = []
def check(c, m):
    print(("PASS " if c else "FAIL ") + m)
    if not c: fails.append(m)
H = lambda b: hashlib.sha256(b).hexdigest()
FILES = ["migration.json", "manifest.json", "checksums.sha256", "brain.sqlite"]
LINE = re.compile(r"^([0-9a-f]{64})  ([^\s/\\]+)$")

def build(d):
    db = b"SQLite format 3\0" + b"x" * 3000
    man = {"format": "idrici-brain-backup", "formatVersion": 1, "backupId": "abc", "createdAt": "t", "appVersion": "1",
           "database": {"entry": "brain.sqlite", "brainId": "b1", "brainCreatedAt": "x", "sizeBytes": len(db),
                        "sha256": H(db), "schemaVersion": 2, "tableCounts": {}}}
    mb = json.dumps(man).encode()
    sums = f"{H(mb)}  manifest.json\n{H(db)}  brain.sqlite\n".encode()
    meta = {"packageFormat": "idrici-migration-package", "packageFormatVersion": 1, "backupFormat": "idrici-brain-backup",
            "backupFormatVersion": 1, "schemaVersion": 2, "appVersion": "1", "backupId": "abc", "brainId": "b1", "createdAt": "t",
            "entries": {"manifest.json": {"size": len(mb), "sha256": H(mb)}, "checksums.sha256": {"size": len(sums), "sha256": H(sums)},
                        "brain.sqlite": {"size": len(db), "sha256": H(db)}}}
    os.makedirs(d)
    for n, b in zip(FILES, [json.dumps(meta).encode(), mb, sums, db]): Path(d, n).write_bytes(b)

def structure_ok(d):
    """Stand-in for the B40 validator (covered by check_migration_manifest_validation.py)."""
    return all(os.path.isfile(os.path.join(d, n)) and os.path.getsize(os.path.join(d, n)) > 0 for n in FILES)

def verify(d):
    """Returns (issues[(code,file)], files{name:(sizeOk,shaOk)})."""
    if not structure_ok(d): return [("structureInvalid", None)], {}
    out = []; add = lambda c, f=None: out.append((c, f))
    rd = lambda n: Path(d, n).read_bytes()
    meta = json.loads(rd("migration.json")); rec = meta["entries"]; db = json.loads(rd("manifest.json"))["database"]
    listed = {}
    try:
        for line in rd("checksums.sha256").decode().split("\n"):
            if not line: continue
            m = LINE.match(line)
            if not m or m.group(2) in listed: raise ValueError
            listed[m.group(2)] = m.group(1)
    except Exception:
        add("checksumsMalformed", "checksums.sha256"); listed = None
    if listed is not None and (len(listed) != 2 or "manifest.json" not in listed or "brain.sqlite" not in listed):
        add("checksumsEntrySetInvalid", "checksums.sha256"); listed = None
    res = {}
    for n in ["manifest.json", "checksums.sha256", "brain.sqlite"]:
        sizes = {rec[n]["size"]}; shas = {rec[n]["sha256"]}
        if n == "brain.sqlite": sizes.add(db["sizeBytes"]); shas.add(db["sha256"])
        if listed and n in listed: shas.add(listed[n])
        b = rd(n)
        so = len(sizes) == 1 and next(iter(sizes)) == len(b); ho = len(shas) == 1 and next(iter(shas)) == H(b)
        if not so: add("sizeMismatch", n)
        if not ho: add("checksumMismatch", n)
        res[n] = (so, ho)
    return out, res

def snap(d): return {n: Path(d, n).read_bytes() for n in os.listdir(d)}
def mutate(base, fn):
    d = base + "_m"; shutil.rmtree(d, ignore_errors=True); shutil.copytree(base, d); fn(d); return verify(d)
def wr(n, f): return lambda d: Path(d, n).write_bytes(f(Path(d, n).read_bytes()))

tmp = tempfile.mkdtemp(); base = os.path.join(tmp, "imported-1"); build(base); before = snap(base)
i, res = verify(base)
check(i == [] and all(a and b for a, b in res.values()) and list(res) == ["manifest.json", "checksums.sha256", "brain.sqlite"], "intact package verified, per-file results all ok")
check(snap(base) == before, "package byte-for-byte unchanged after verification")
i, res = mutate(base, wr("brain.sqlite", lambda b: b[:-1] + bytes([b[-1] ^ 0xff])))
check(i == [("checksumMismatch", "brain.sqlite")] and res["brain.sqlite"] == (True, False), "same-size corruption -> checksum mismatch only")
i, _ = mutate(base, wr("brain.sqlite", lambda b: b[:-1]))
check(("sizeMismatch", "brain.sqlite") in i and ("checksumMismatch", "brain.sqlite") in i, "truncated database -> size and checksum mismatch")
i, _ = mutate(base, wr("brain.sqlite", lambda b: b + b"x"))
check(("sizeMismatch", "brain.sqlite") in i, "extended database -> size mismatch")
i, _ = mutate(base, wr("manifest.json", lambda b: b + b" "))
check(("checksumMismatch", "manifest.json") in i and ("sizeMismatch", "manifest.json") in i, "altered manifest -> mismatch")
i, _ = mutate(base, wr("checksums.sha256", lambda b: b + b"\n"))
check(("sizeMismatch", "checksums.sha256") in i, "altered checksums file -> mismatch vs metadata")
i, _ = mutate(base, lambda d: Path(d, "checksums.sha256").write_bytes(f"{'0'*64}  manifest.json\n{'0'*64}  brain.sqlite\n".encode()))
check(("checksumMismatch", "manifest.json") in i and ("checksumMismatch", "brain.sqlite") in i, "checksums.sha256 inconsistent with recorded digests")
i, _ = mutate(base, wr("checksums.sha256", lambda b: b"garbage\n"))
check(("checksumsMalformed", "checksums.sha256") in i, "malformed checksums.sha256 rejected")
i, _ = mutate(base, lambda d: Path(d, "checksums.sha256").write_bytes(f"{H(b'x')}  manifest.json\n".encode()))
check(("checksumsEntrySetInvalid", "checksums.sha256") in i, "checksums.sha256 missing database entry rejected")
i, _ = mutate(base, lambda d: os.remove(d + "/manifest.json"))
check(i == [("structureInvalid", None)], "structurally invalid package rejected via reused validation")
check(not re.search(r"\.(delete|rename|writeAs|create|copy)\w*\(|openWrite|sqlite3|openFile|BrainDatabase", SRC), "source has no write/delete/rename/db-open calls")
check("MigrationManifestValidator" in SRC and "parseChecksums" in SRC and "activated => false" in SRC, "reuses B40 validator and parseChecksums; never activates")
shutil.rmtree(tmp, ignore_errors=True)
print(f"{len(fails)} failure(s)"); sys.exit(1 if fails else 0)
