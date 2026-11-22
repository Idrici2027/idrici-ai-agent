#!/usr/bin/env python3
"""Migration package import — transcription check (does NOT run Dart).

Mirrors backup_migration_import.dart: safe structure checks (STORED, plain
names, exact entry set), digest/CRC verification, extraction to constant file
names in a private work directory, atomic publish, no overwrite, original and
live database untouched.
Real validation: cd android_app && flutter test test/backup/backup_migration_import_test.dart
"""
import hashlib, json, os, re, struct, sys, tempfile, zipfile, zlib
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
SRC = (ROOT/"android_app/lib/backup/backup_migration_import.dart").read_text()
fails = []
def check(c, m):
    print(("PASS " if c else "FAIL ") + m)
    if not c: fails.append(m)
H = lambda b: hashlib.sha256(b).hexdigest()
NAMES = ["migration.json", "manifest.json", "checksums.sha256", "brain.sqlite"]

def safe_name(n):
    return bool(n) and len(n) <= 255 and n not in (".", "..") and "/" not in n and "\\" not in n and "\0" not in n

def make_package(path, db=b"SQLite format 3\0" + b"x" * 5000):
    man = json.dumps({"format": "idrici-brain-backup", "formatVersion": 1}).encode()
    sums = f"{H(db)}  brain.sqlite\n".encode()
    meta = {"packageFormat": "idrici-migration-package", "packageFormatVersion": 1, "backupId": "0123456789abcdef", "brainId": "b1",
            "schemaVersion": 2, "backupFormatVersion": 1,
            "entries": {"manifest.json": {"size": len(man), "sha256": H(man)}, "checksums.sha256": {"size": len(sums), "sha256": H(sums)},
                        "brain.sqlite": {"size": len(db), "sha256": H(db)}}}
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as z:
        z.writestr("migration.json", json.dumps(meta)); z.writestr("manifest.json", man)
        z.writestr("checksums.sha256", sums); z.writestr("brain.sqlite", db)

def import_package(pkg, root, live):
    """Returns (code, location)."""
    r, l = os.path.abspath(root), os.path.abspath(live)
    if r == l or r.startswith(l + os.sep) or l.startswith(r + os.sep): return ("unsafeImportLocation", None)
    if not os.path.isfile(pkg): return ("packageUnavailable", None)
    try:
        z = zipfile.ZipFile(pkg); infos = z.infolist()
    except Exception: return ("corruptedArchive", None)
    if any(not safe_name(i.filename) for i in infos): return ("unsafeEntryPath", None)
    if any(i.compress_type != 0 for i in infos): return ("corruptedArchive", None)
    if sorted(i.filename for i in infos) != sorted(NAMES): return ("verificationFailed", None)
    try:
        meta = json.loads(z.read("migration.json")); rec = meta["entries"]
        data = {n: z.read(n) for n in NAMES}  # zipfile checks CRC-32
    except Exception: return ("verificationFailed", None)
    for n in NAMES[1:]:
        if rec[n]["sha256"] != H(data[n]) or rec[n]["size"] != len(data[n]): return ("verificationFailed", None)
    if rec["brain.sqlite"]["sha256"] not in data["checksums.sha256"].decode(): return ("verificationFailed", None)
    tmp = Path(root)/".tmp"; tmp.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="import-", dir=tmp)); iid = work.name[len("import-"):]
    try:
        for n in NAMES:
            (work/n).write_bytes(data[n])  # constant names only
            if n != "migration.json" and H((work/n).read_bytes()) != rec[n]["sha256"]: return ("checksumMismatch", None)
        (work/"import-session.json").write_text(json.dumps({"status": "imported", "activated": False, "importId": iid}))
        final = Path(root)/f"imported-{iid}"
        if final.exists(): return ("publishFailed", None)
        work.rename(final); work = None
        return ("imported", str(final))
    finally:
        if work is not None:
            import shutil; shutil.rmtree(work, ignore_errors=True)

with tempfile.TemporaryDirectory() as t:
    T = Path(t); (T/"live").mkdir(); (T/"live/idrici_brain.db").write_bytes(b"LIVE")
    pkg = T/"a.idrici-migration"; make_package(pkg); before = pkg.read_bytes(); root = T/"imports"; live = T/"live"
    code, loc = import_package(pkg, root, live)
    check(code == "imported" and loc and Path(loc).is_dir(), "valid package imported to imported-<id>/")
    check(Path(loc).parent == root and Path(loc).name.startswith("imported-"), "location is inside the isolated import root")
    z = zipfile.ZipFile(pkg)
    check(all((Path(loc)/n).read_bytes() == z.read(n) for n in NAMES), "extracted files byte-identical to package entries")
    check(json.loads((Path(loc)/"import-session.json").read_text())["activated"] is False, "status recorded, never activated")
    check(pkg.read_bytes() == before, "original package preserved")
    check((live/"idrici_brain.db").read_bytes() == b"LIVE" and sorted(p.name for p in live.iterdir()) == ["idrici_brain.db"], "live database untouched")
    check(list((root/".tmp").iterdir()) == [], "work directory removed")
    c2, l2 = import_package(pkg, root, live)
    check(c2 == "imported" and l2 != loc and Path(loc).exists(), "second import never overwrites the first")

    n_before = len(list(root.iterdir()))
    cases = {}
    b = bytearray(before); b[len(b)//2] ^= 1; cases["flipped"] = bytes(b)
    cases["truncated"] = before[:-40]; cases["junk"] = bytes([7]) * 64; cases["empty"] = b""
    for name, blob in cases.items():
        f = T/f"{name}.idrici-migration"; f.write_bytes(blob)
        c, l = import_package(f, root, live)
        check(c in ("corruptedArchive", "verificationFailed") and l is None, f"corrupted archive rejected ({name} -> {c})")
    for evil in ("../evil", "a/b", "..\\evil", "/abs"):
        f = T/"evil.idrici-migration"
        with zipfile.ZipFile(f, "w", zipfile.ZIP_STORED) as zz:
            for n in NAMES: zz.writestr(n, b"x")
            zz.writestr(evil, b"pwn")
        c, l = import_package(f, root, live)
        check(c == "unsafeEntryPath" and l is None, f"unsafe path rejected ({evil!r})")
    check(not (T/"evil").exists() and not (root.parent/"evil").exists(), "nothing written outside the import root")
    f = T/"extra.idrici-migration"
    with zipfile.ZipFile(f, "w", zipfile.ZIP_STORED) as zz:
        for n in NAMES: zz.writestr(n, b"x")
        zz.writestr("extra.bin", b"x")
    check(import_package(f, root, live)[0] == "verificationFailed", "unexpected entry rejected")
    f = T/"deflated.idrici-migration"
    with zipfile.ZipFile(f, "w", zipfile.ZIP_DEFLATED) as zz:
        for n in NAMES: zz.writestr(n, b"x")
    check(import_package(f, root, live)[0] == "corruptedArchive", "non-STORED archive rejected")
    f = T/"mismatch.idrici-migration"; make_package(f)
    zin = zipfile.ZipFile(f); items = {n: zin.read(n) for n in NAMES}; zin.close()
    items["brain.sqlite"] = items["brain.sqlite"][:-1] + b"Z"
    with zipfile.ZipFile(f, "w", zipfile.ZIP_STORED) as zz:
        for n in NAMES: zz.writestr(n, items[n])
    check(import_package(f, root, live)[0] == "verificationFailed", "database differing from recorded digest rejected")
    check(import_package(T/"nope", root, live)[0] == "packageUnavailable", "missing package reported")
    check(import_package(pkg, live/"imports", live)[0] == "unsafeImportLocation" and not (live/"imports").exists(), "root inside live directory refused before any I/O")
    check(len(list(root.iterdir())) == n_before and list((root/".tmp").iterdir()) == [], "failures leave no imported-* or work directories")

code_only = re.sub(r"//.*", "", SRC)
check(not re.search(r"sqlite3\b|BrainStorage\b|BrainDatabase|\.execute\(|restore\(|activate\(", code_only), "module never opens, restores or activates a database")
check("StoredZipReader" in SRC and "verifyPackage" in SRC and "InternalBrainLocationProvider" in SRC and "isNoSpaceError" in SRC and "BackupCancellationToken" in SRC, "reuses existing zip, package, storage and backup components")
check("_guardLocation" in SRC and "'${work.path}$_sep$name'" in SRC and "work.rename(finalDir)" in SRC and "activated => false" in SRC, "guard, constant names, atomic publish, never activated")
check(not re.search(r"\.delete\(\)|File\(package\.path\)|package\.(writeAs|rename|delete|open\(.*write)", code_only), "original package never modified or deleted")
print(f"{len(fails)} failure(s)"); sys.exit(1 if fails else 0)
