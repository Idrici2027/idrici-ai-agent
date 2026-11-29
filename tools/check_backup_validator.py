#!/usr/bin/env python3
"""Part 3C2-A — verification of the Backup Validator against REAL SQLite.

What this is:
  * SQL, constants, schema and the required-table map are EXTRACTED from the
    Dart sources (backup_sql.dart, backup_format.dart, brain_migrations.dart,
    backup_validator.dart);
  * `validate()` below is a TRANSCRIPTION of backup_validator.dart (same
    order of checks, same result codes, same bounds);
  * archives are built with a writer transcribed from backup_zip.dart and are
    also cross-checked with Python's own `zipfile`.
What this is NOT: it does not compile or run the Dart code. Real validation:
  cd android_app && flutter pub get && flutter analyze && flutter test
Usage: python3 tools/check_backup_validator.py
"""
import hashlib, json, os, re, shutil, sqlite3, struct, sys, tempfile, zipfile, zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond: fails.append(msg)

# ------------------------------------------------------------ extraction
sql_src = (LIB / "backup/backup_sql.dart").read_text()
def sql_const(name):
    m = re.search(r"static const String %s\s*=\s*((?:'[^']*'\s*|\"[^\"]*\"\s*)+);" % name, sql_src)
    assert m, name
    return "".join(a or b for a, b in re.findall(r"'([^']*)'|\"([^\"]*)\"", m.group(1)))
LIST_TABLES, INTEGRITY, FKCHECK, UVER, META = (sql_const(n) for n in
    ("listTables", "integrityCheck", "foreignKeyCheck", "userVersion", "metaValue"))
SNAP = sql_const("snapshot")

fmt_src = (LIB / "backup/backup_format.dart").read_text()
FORMAT_NAME = re.search(r"kBackupFormatName = '([^']+)'", fmt_src).group(1)
FORMAT_VERSION = int(re.search(r"kBackupFormatVersion = (\d+)", fmt_src).group(1))
E_MAN, E_DB, E_SUM = (re.search(r"%s = '([^']+)'" % n, fmt_src).group(1)
                      for n in ("kManifestEntry", "kDatabaseEntry", "kChecksumsEntry"))

val_src = (LIB / "backup/backup_validator.dart").read_text()
SUPPORTED_FORMATS = {int(x) for x in re.search(r"kSupportedBackupFormatVersions = \{([^}]*)\}", val_src).group(1).split(",")}
MAX_MANIFEST = 1 << 20
MAX_SUMS = int(re.search(r"kMaxChecksumsBytes = (\d+)", val_src).group(1))
SCRATCH_NAME = re.search(r"kValidationScratchFileName = '([^']+)'", val_src).group(1)
req_block = re.search(r"kRequiredTablesBySchemaVersion = \{(.*?)\n\};", val_src, re.S).group(1)
REQUIRED = {}
for m in re.finditer(r"(\d+): \{(.*?)\},", req_block, re.S):
    REQUIRED[int(m.group(1))] = set(re.findall(r"'([a-z_]+)'", m.group(2)))
CODES = re.search(r"enum BackupValidationCode \{(.*?)\}", val_src, re.S).group(1)
CODES = {c.strip() for c in CODES.replace("\n", " ").split(",") if c.strip()}

mig_text = (LIB / "brain/brain_migrations.dart").read_text()
MIGS = []
for m in re.finditer(r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],", mig_text, re.S):
    MIGS.append((int(m.group(1)), m.group(2), re.findall(r"r'''(.*?)'''", m.group(3), re.S)))
LATEST = MIGS[-1][0]

# ------------------------------------------------------- static contract
check(FORMAT_VERSION in SUPPORTED_FORMATS, f"format version written by 3C1 ({FORMAT_VERSION}) is supported")
check(SUPPORTED_FORMATS == {1}, "supported backup format versions == {1}")
check(set(REQUIRED) == set(range(1, LATEST + 1)), f"required-table map covers schema versions 1..{LATEST}")
tables_by_version = {}
acc = set()
for v, _, st in MIGS:
    for s in st:
        m = re.match(r"CREATE TABLE (\w+)", s)
        if m: acc.add(m.group(1))
    tables_by_version[v] = set(acc)
for v in REQUIRED:
    check(REQUIRED[v] == tables_by_version[v], f"Dart required tables for schema v{v} == tables created by migrations 1..{v}")
check(len(REQUIRED[LATEST]) == 11, "11 required tables at latest schema")
for c in ("archiveNotFound archiveTruncated archiveCorrupt unsafeEntryName duplicateEntry missingEntry unexpectedEntry "
          "manifestMalformed manifestFieldMissing unsupportedFormat unsupportedFormatVersion unsupportedSchemaVersion "
          "checksumsMalformed checksumMissing checksumMismatch sizeMismatch databaseInvalid missingTables "
          "integrityCheckFailed foreignKeyCheckFailed databaseMetadataMismatch tableCountMismatch").split():
    check(c in CODES, f"Dart declares result code {c}")

# ------------------------------------------------------------ ZIP (writer)
SIG_L, SIG_C, SIG_E = 0x04034b50, 0x02014b50, 0x06054b50
def safe_name(n):
    return bool(n) and len(n) <= 255 and n not in (".", "..") and "/" not in n and "\\" not in n and "\0" not in n

def build_zip(items, method=0, flags=0x0800, raw_names=None):
    """items: list of (name, bytes). Stored zip like backup_zip.dart (names may be hostile)."""
    out, infos = b"", []
    for name, data in items:
        nb = name.encode()
        crc = zlib.crc32(data)
        infos.append((nb, crc, len(data), len(out), flags, method))
        out += struct.pack("<IHHHHHIIIHH", SIG_L, 20, flags, method, 0, 33, crc, len(data), len(data), len(nb), 0) + nb + data
    cd = len(out)
    for nb, crc, size, off, fl, me in infos:
        out += struct.pack("<IHHHHHHIIIHHHHHII", SIG_C, 20, 20, fl, me, 0, 33, crc, size, size, len(nb), 0, 0, 0, 0, 0, off) + nb
    out += struct.pack("<IHHHHIIH", SIG_E, 0, 0, len(infos), len(infos), len(out) - cd, cd, 0)
    return out


def local_hdr(z, name):
    """Offset of the LOCAL header of `name` (the name also appears inside the manifest text)."""
    nb = name.encode(); i = z.find(nb)
    while i >= 0:
        if i >= 30 and bytes(z[i - 30:i - 26]) == struct.pack("<I", SIG_L): return i - 30
        i = z.find(nb, i + 1)
    raise AssertionError(name)
def central_hdr(z, name):
    nb = name.encode(); i = z.find(nb)
    while i >= 0:
        if i >= 46 and bytes(z[i - 46:i - 42]) == struct.pack("<I", SIG_C): return i - 46
        i = z.find(nb, i + 1)
    raise AssertionError(name)

# ------------------------------------------------------- brain fixtures
def make_db(path, version=LATEST, rows=3):
    if os.path.exists(path): os.remove(path)
    db = sqlite3.connect(path, isolation_level=None)
    db.execute("PRAGMA foreign_keys = ON")
    for v, d, st in MIGS:
        if v > version: break
        db.execute("BEGIN IMMEDIATE")
        for s in st: db.execute(s)
        db.execute("INSERT INTO schema_migrations VALUES (?,?,?)", (v, d, "2026-01-01T00:00:00Z"))
        db.execute(f"PRAGMA user_version = {v}")
        db.execute("COMMIT")
    if version >= 2:
        ts = "2026-03-04T05:06:07.089Z"
        db.execute("INSERT INTO projects(id,name,created_at,updated_at) VALUES('p1','P',?,?)", (ts, ts))
        for i in range(rows):
            db.execute("INSERT INTO memories(id,project_id,content,created_at,updated_at) VALUES(?,?,?,?,?)", (f"m{i}", "p1", f"SECRET-{i}", ts, ts))
            db.execute("INSERT INTO knowledge(id,title,content,created_at,updated_at) VALUES(?,?,?,?,?)", (f"k{i}", "T", "C", ts, ts))
            db.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES(?,?,?)", (f"k{i}", f"m{i}", ts))
    return db

def snapshot_bytes(version=LATEST, rows=3, mutate=None):
    """Same way 3C1 produces brain.sqlite: VACUUM INTO."""
    tmp = Path(tempfile.mkdtemp())
    live = make_db(str(tmp / "live.db"), version, rows)
    if mutate: mutate(live)
    snap = tmp / "snap.sqlite"
    live.execute(SNAP, (str(snap),))
    live.close()
    data = snap.read_bytes(); shutil.rmtree(tmp)
    return data

def counts_of(dbbytes):
    tmp = Path(tempfile.mkdtemp()); p = tmp / "c.sqlite"; p.write_bytes(dbbytes)
    c = sqlite3.connect(f"file:{p}?mode=ro", uri=True)
    out = {n: c.execute(f'SELECT COUNT(*) FROM "{n}"').fetchone()[0] for (n,) in c.execute(LIST_TABLES).fetchall()}
    bid = c.execute(META, ("brain_id",)).fetchone()[0]
    c.close(); shutil.rmtree(tmp); return out, bid

def build_backup(dbbytes=None, version=LATEST, manifest_edit=None, sums_edit=None, items_edit=None, db_after=None):
    db = dbbytes if dbbytes is not None else snapshot_bytes(version)
    counts, bid = counts_of(db)
    man = {"format": FORMAT_NAME, "formatVersion": FORMAT_VERSION, "backupId": "ab" * 16,
           "createdAt": "2026-11-20T10:11:12.345Z", "appVersion": "0.3.0+3",
           "database": {"entry": E_DB, "sizeBytes": len(db), "checksumAlgorithm": "sha256",
                        "sha256": hashlib.sha256(db).hexdigest(), "schemaVersion": version,
                        "brainId": bid, "brainCreatedAt": "2026-01-01T00:00:00Z", "tableCounts": counts},
           "entries": [E_MAN, E_DB, E_SUM]}
    if manifest_edit: manifest_edit(man)
    mb = (json.dumps(man, indent=2, ensure_ascii=False) + "\n").encode()
    sums = {E_MAN: hashlib.sha256(mb).hexdigest(), E_DB: hashlib.sha256(db).hexdigest()}
    if sums_edit: sums_edit(sums)
    sb = "".join(f"{sums[k]}  {k}\n" for k in sorted(sums)).encode()
    items = [(E_MAN, mb), (E_SUM, sb), (E_DB, db_after if db_after is not None else db)]
    if items_edit: items = items_edit(items)
    return items

# ------------------------------------------------------------ VALIDATOR (transcription)
class Reject(Exception):
    def __init__(self, code, msg): self.code, self.msg = code, msg

def read_directory(data):
    n = len(data)
    if n < 22: raise Reject("archiveTruncated", "too small")
    tail = data[max(0, n - 65557):]
    eocd = tail.rfind(struct.pack("<I", SIG_E))
    # Dart scans from len-22 downwards, i.e. only positions with 22 bytes available
    while eocd >= 0 and eocd > len(tail) - 22:
        eocd = tail.rfind(struct.pack("<I", SIG_E), 0, eocd)
    if eocd < 0:
        looks = len(data) >= 4 and struct.unpack_from("<I", data, 0)[0] == SIG_L
        raise Reject("archiveTruncated" if looks else "archiveCorrupt", "no end record")
    if eocd >= 20 and struct.unpack_from("<I", tail, eocd - 20)[0] == 0x07064b50:
        raise Reject("unsupportedArchiveFeature", "zip64")
    disk, cddisk, cdisk, count, cdsize, cdoff, clen = struct.unpack_from("<HHHHIIH", tail, eocd + 4)
    if disk != 0 or cddisk != 0 or cdisk != count: raise Reject("unsupportedArchiveFeature", "multidisk")
    if cdoff == 0xFFFFFFFF or cdsize == 0xFFFFFFFF or count == 0xFFFF: raise Reject("unsupportedArchiveFeature", "zip64")
    if eocd + 22 + clen != len(tail): raise Reject("archiveCorrupt", "trailing data")
    if count > 64: raise Reject("unexpectedEntry", "too many")
    if cdoff + cdsize > n: raise Reject("archiveTruncated", "cd outside")
    cd = data[cdoff:cdoff + cdsize]
    if len(cd) != cdsize: raise Reject("archiveTruncated", "cd truncated")
    out, p = [], 0
    for _ in range(count):
        if p + 46 > len(cd) or struct.unpack_from("<I", cd, p)[0] != SIG_C: raise Reject("archiveCorrupt", "bad cd")
        flags, method = struct.unpack_from("<HH", cd, p + 8)
        crc, cs, us = struct.unpack_from("<III", cd, p + 16)
        nl, xl, cl = struct.unpack_from("<HHH", cd, p + 28)
        off = struct.unpack_from("<I", cd, p + 42)[0]
        if p + 46 + nl + xl + cl > len(cd): raise Reject("archiveCorrupt", "cut off")
        if flags & 1: raise Reject("unsupportedArchiveFeature", "encrypted")
        if flags & 8: raise Reject("unsupportedArchiveFeature", "descriptor")
        if method != 0 or cs != us: raise Reject("unsupportedArchiveFeature", "not stored")
        if us == 0xFFFFFFFF or off == 0xFFFFFFFF: raise Reject("unsupportedArchiveFeature", "zip64 entry")
        name = cd[p + 46:p + 46 + nl].decode("utf-8", "replace")
        out.append({"name": name, "crc": crc, "size": us, "off": off, "start": -1})
        p += 46 + nl + xl + cl
    if p != len(cd): raise Reject("archiveCorrupt", "cd trailing")
    return out

def locate(data, entries):
    for e in entries:
        o = e["off"]
        if o + 30 > len(data): raise Reject("archiveTruncated", "local header outside")
        if struct.unpack_from("<I", data, o)[0] != SIG_L: raise Reject("archiveCorrupt", "bad local")
        nl, xl = struct.unpack_from("<HH", data, o + 26)
        if data[o + 30:o + 30 + nl].decode("utf-8", "replace") != e["name"]: raise Reject("archiveCorrupt", "local name")
        s = o + 30 + nl + xl
        if s + e["size"] > len(data): raise Reject("archiveTruncated", "data truncated")
        e["start"] = s

def body(data, e): return data[e["start"]:e["start"] + e["size"]]

def parse_sums(b):
    try: text = b.decode("utf-8")
    except UnicodeDecodeError: raise Reject("checksumsMalformed", "utf8")
    out = {}
    for line in text.split("\n"):
        if not line: continue
        m = re.fullmatch(r"([0-9a-f]{64})  ([^\s/\\]+)", line)
        if not m: raise Reject("checksumsMalformed", "line")
        if m.group(2) in out: raise Reject("checksumsMalformed", "dup")
        out[m.group(2)] = m.group(1)
    if not out: raise Reject("checksumMissing", "empty")
    return out

def check_header(b, size):
    if len(b) < 100 or b[:16] != b"SQLite format 3\0": raise Reject("databaseInvalid", "magic")
    ps = struct.unpack_from(">H", b, 16)[0]
    if ps == 1: ps = 65536
    if not (512 <= ps <= 65536 and ps & (ps - 1) == 0): raise Reject("databaseInvalid", "page size")
    if b[18] != 1 or b[19] != 1: raise Reject("databaseInvalid", "not delete mode")
    if size % ps != 0: raise Reject("databaseInvalid", "size not pages")
    hp = struct.unpack_from(">I", b, 28)[0]
    if hp != 0 and hp * ps != size: raise Reject("databaseInvalid", "page count")

def inspect_db(dbbytes, scratch_root, schema, brain_id, claimed, trace=None):
    os.makedirs(scratch_root, exist_ok=True)
    work = tempfile.mkdtemp(prefix="idrici-validate-", dir=scratch_root)
    try:
        f = Path(work) / SCRATCH_NAME
        f.write_bytes(dbbytes)
        if trace is not None: trace.append(str(f))
        check_header(dbbytes[:100], len(dbbytes))
        try: conn = sqlite3.connect(f"file:{f}?mode=ro", uri=True)
        except sqlite3.Error: raise Reject("databaseInvalid", "open")
        try:
            try: tables = {r[0] for r in conn.execute(LIST_TABLES)}
            except sqlite3.Error: raise Reject("databaseInvalid", "schema unreadable")
            missing = sorted(REQUIRED[schema] - tables)
            if missing: raise Reject("missingTables", "missing: " + ", ".join(missing))
            try:
                integ = conn.execute(INTEGRITY).fetchall()
                if len(integ) != 1 or integ[0][0] != "ok": raise Reject("integrityCheckFailed", f"{len(integ)} problem(s)")
                fk = conn.execute(FKCHECK).fetchall()
                if fk: raise Reject("foreignKeyCheckFailed", f"{len(fk)} violation(s)")
            except sqlite3.Error:
                raise Reject("integrityCheckFailed", "could not complete")
            if conn.execute(UVER).fetchone()[0] != schema: raise Reject("databaseMetadataMismatch", "user_version")
            r = conn.execute(META, ("brain_id",)).fetchall()
            if not r or r[0][0] != brain_id: raise Reject("databaseMetadataMismatch", "brain_id")
            actual = {}
            try:
                for t in tables: actual[t] = conn.execute('SELECT COUNT(*) FROM "%s"' % t.replace('"', '""')).fetchone()[0]
            except sqlite3.Error: raise Reject("databaseInvalid", "table unreadable")
            if set(claimed) != set(actual): raise Reject("tableCountMismatch", "table list")
            for k, v in actual.items():
                if claimed[k] != v: raise Reject("tableCountMismatch", f"count {k}")
            return actual
        finally:
            conn.close()
    finally:
        shutil.rmtree(work, ignore_errors=True)

def validate(path, scratch, max_db=2 * 1024 ** 3, trace=None):
    """Returns ('valid', report) or ('invalid', code, message). Never raises for bad input."""
    try:
        if not Path(path).exists(): raise Reject("archiveNotFound", "not found")
        data = Path(path).read_bytes()
        entries = read_directory(data)
        by = {}
        for e in entries:
            if not safe_name(e["name"]): raise Reject("unsafeEntryName", "unsafe name")
            if e["name"] in by: raise Reject("duplicateEntry", e["name"])
            by[e["name"]] = e
        for n in (E_MAN, E_SUM, E_DB):
            if n not in by: raise Reject("missingEntry", n)
        if len(by) != 3: raise Reject("unexpectedEntry", "extra")
        me, se, de = by[E_MAN], by[E_SUM], by[E_DB]
        if me["size"] > MAX_MANIFEST or se["size"] > MAX_SUMS or de["size"] > max_db: raise Reject("entryTooLarge", "size")
        if de["size"] == 0: raise Reject("databaseInvalid", "empty")
        locate(data, entries)
        mb, sb = body(data, me), body(data, se)
        try: root = json.loads(mb.decode("utf-8"))
        except Exception: raise Reject("manifestMalformed", "json")
        if not isinstance(root, dict): raise Reject("manifestMalformed", "not object")
        if "format" not in root or root["format"] is None: raise Reject("manifestFieldMissing", "format")
        if root["format"] != FORMAT_NAME: raise Reject("unsupportedFormat", "format")
        fv = root.get("formatVersion")
        if not isinstance(fv, int) or isinstance(fv, bool): raise Reject("manifestFieldMissing", "formatVersion")
        db = root.get("database")
        if not isinstance(db, dict): raise Reject("manifestFieldMissing", "database")
        def s(m, k):
            v = m.get(k)
            if not isinstance(v, str) or not v: raise Reject("manifestFieldMissing", k)
            return v
        def i(m, k):
            v = m.get(k)
            if not isinstance(v, int) or isinstance(v, bool): raise Reject("manifestFieldMissing", k)
            return v
        backup_id, created, appv = s(root, "backupId"), s(root, "createdAt"), s(root, "appVersion")
        dbname, dbsize, dbsha = s(db, "entry"), i(db, "sizeBytes"), s(db, "sha256")
        schema, brain_id = i(db, "schemaVersion"), s(db, "brainId")
        counts = db.get("tableCounts")
        if not isinstance(counts, dict): raise Reject("manifestFieldMissing", "tableCounts")
        claimed = {}
        for k, v in counts.items():
            if not isinstance(v, int) or isinstance(v, bool) or v < 0: raise Reject("manifestMalformed", "count")
            claimed[k] = v
        if fv not in SUPPORTED_FORMATS: raise Reject("unsupportedFormatVersion", f"format {fv}")
        if not (1 <= schema <= LATEST and schema in REQUIRED): raise Reject("unsupportedSchemaVersion", f"schema {schema}")
        if dbname != E_DB: raise Reject("manifestMalformed", "db entry name")
        sums = parse_sums(sb)
        for n in (E_MAN, E_DB):
            if n not in sums: raise Reject("checksumMissing", n)
        if len(sums) != 2: raise Reject("checksumsMalformed", "unexpected names")
        if hashlib.sha256(mb).hexdigest() != sums[E_MAN]: raise Reject("checksumMismatch", "manifest")
        if de["size"] != dbsize: raise Reject("sizeMismatch", "db size")
        dbb = body(data, de)
        if zlib.crc32(dbb) != de["crc"]: raise Reject("checksumMismatch", "db crc")
        h = hashlib.sha256(dbb).hexdigest()
        if h != sums[E_DB]: raise Reject("checksumMismatch", "db vs checksums")
        if h != dbsha: raise Reject("checksumMismatch", "db vs manifest")
        if zlib.crc32(mb) != me["crc"] or zlib.crc32(sb) != se["crc"]: raise Reject("checksumMismatch", "small crc")
        actual = inspect_db(dbb, scratch, schema, brain_id, claimed, trace)
        return ("valid", {"backupId": backup_id, "createdAt": created, "appVersion": appv, "formatVersion": fv,
                          "schemaVersion": schema, "brainId": brain_id, "databaseSha256": h, "tableCounts": actual})
    except Reject as r:
        return ("invalid", r.code, r.msg)
    except Exception as e:  # internal error: never leaks details
        return ("invalid", "internalError", "Unexpected validation error")

# ================================================================ tests
W = Path(tempfile.mkdtemp(prefix="val-check-"))
SCR = W / "scratch"
def write(name, data): p = W / name; p.write_bytes(data); return p
def archive(**kw): return build_zip(build_backup(**kw))
def rejects(label, data_or_path, code, **kw):
    p = data_or_path if isinstance(data_or_path, Path) else write(re.sub(r"\W+", "_", label) + ".idrici", data_or_path)
    r = validate(p, SCR, **kw)
    check(r[0] == "invalid" and r[1] == code, f"{label}: rejected with {code}" + ("" if r[0] == "invalid" and r[1] == code else f" (got {r})"))
    return r
def scratch_clean(label):
    left = list(SCR.glob("*")) if SCR.exists() else []
    check(not left, f"{label}: scratch directory left clean")

# --- valid
good = archive()
gp = write("good.idrici", good)
trace = []
r = validate(gp, SCR, trace=trace)
check(r[0] == "valid", "valid backup is accepted")
if r[0] == "valid":
    rep = r[1]
    check(rep["schemaVersion"] == LATEST and rep["formatVersion"] == FORMAT_VERSION, "report carries schema and format versions")
    check(rep["tableCounts"]["memories"] == 3 and rep["tableCounts"]["projects"] == 1, "report row counts measured on the database")
    check(len(rep["tableCounts"]) == 11, "report lists all 11 tables")
    check(rep["databaseSha256"] == hashlib.sha256(zipfile.ZipFile(gp).read(E_DB)).hexdigest(), "report checksum equals independent hashlib")
check(not any("SECRET" in str(x) for x in r[1:] if r[0] == "invalid"), "no row content in result")
check(len(trace) == 1 and Path(trace[0]).name == SCRATCH_NAME, "scratch copy uses the constant file name")
scratch_clean("valid backup")
zf = zipfile.ZipFile(gp)
check(zf.testzip() is None and sorted(zf.namelist()) == sorted([E_MAN, E_SUM, E_DB]), "fixture is a standard ZIP (Python zipfile) with the 3 entries")
check(validate(gp, SCR) == validate(gp, SCR), "validation is repeatable (no state)")
check(gp.read_bytes() == good, "validation does not modify the archive")
v1 = write("v1.idrici", archive(version=1))
check(validate(v1, SCR)[0] == "valid", "older recognised schema (v1) with its own required tables is accepted")
empty_rows = write("emptyrows.idrici", archive(dbbytes=snapshot_bytes(rows=0)))
check(validate(empty_rows, SCR)[0] == "valid", "valid backup with empty tables is accepted")

# --- invalid archive
rejects("missing file", W / "nope.idrici", "archiveNotFound")
rejects("empty file", b"", "archiveTruncated")
rejects("garbage text", b"this is not a zip archive at all, just text " * 5, "archiveCorrupt")
rejects("random bytes", os.urandom(4096), "archiveCorrupt")
rejects("sqlite file instead of zip", snapshot_bytes(), "archiveCorrupt")

# --- truncated archive
rejects("truncated: half", good[: len(good) // 2], "archiveTruncated")
rejects("truncated: last 10 bytes", good[:-10], "archiveTruncated")
rejects("truncated: only 100 bytes", good[:100], "archiveTruncated")
for cut in (len(good) - 1, len(good) - 22, 30, 21):
    r = validate(write(f"cut{cut}.idrici", good[:cut]), SCR)
    check(r[0] == "invalid", f"truncated at {cut} bytes is rejected ({r[1] if r[0]=='invalid' else ''})")
# central directory intact but a local header/data lies beyond the end of the file
z = bytearray(build_zip(build_backup())); i = central_hdr(z, E_DB)
z[i + 42:i + 46] = struct.pack("<I", len(z) + 1000)
rejects("entry offset points outside the file", bytes(z), "archiveTruncated")
z = bytearray(build_zip(build_backup())); i = central_hdr(z, E_DB); j = local_hdr(z, E_DB)
for k in (i, j):
    o = 20 if k == i else 18
    z[k + o:k + o + 4] = struct.pack("<I", 10 ** 8); z[k + o + 4:k + o + 8] = struct.pack("<I", 10 ** 8)
rejects("entry data longer than the file (sizes inflated)", bytes(z), "archiveTruncated")

# --- missing / extra entries
rejects("missing manifest", build_zip([x for x in build_backup() if x[0] != E_MAN]), "missingEntry")
rejects("missing checksums", build_zip([x for x in build_backup() if x[0] != E_SUM]), "missingEntry")
rejects("missing database", build_zip([x for x in build_backup() if x[0] != E_DB]), "missingEntry")
rejects("only manifest", build_zip([build_backup()[0]]), "missingEntry")
rejects("empty archive (no entries)", build_zip([]), "missingEntry")
rejects("extra entry", build_zip(build_backup(items_edit=lambda it: it + [("evil.txt", b"x")])), "unexpectedEntry")
rejects("duplicate entry", build_zip(build_backup(items_edit=lambda it: it + [(E_DB, b"x")])), "duplicateEntry")

# --- path traversal
for nm in ("../manifest.json", "../../etc/passwd", "/etc/passwd", "sub/brain.sqlite", "..\\evil", "C:\\win\\evil", "a/../b", "..", ".", "dir/"):
    r = rejects(f"path traversal name {nm!r}", build_zip(build_backup(items_edit=lambda it, nm=nm: it + [(nm, b"x")])), "unsafeEntryName")
rejects("traversal replaces a required entry", build_zip(build_backup(items_edit=lambda it: [("../" + n if n == E_DB else n, d) for n, d in it])), "unsafeEntryName")
rejects("NUL byte in name", build_zip(build_backup(items_edit=lambda it: it + [("brain.sqlite\0.png", b"x")])), "unsafeEntryName")
rejects("very long name", build_zip(build_backup(items_edit=lambda it: it + [("a" * 300, b"x")])), "unsafeEntryName")
check(not (W.parent / "evil").exists() and not Path("/etc/passwd.evil").exists(), "traversal attempts wrote nothing outside the scratch directory")
scratch_clean("path traversal")
# local header name differs from central directory name
z = bytearray(build_zip(build_backup())); i = local_hdr(z, E_SUM) + 30; z[i:i + 16] = b"checksums.sha257"
rejects("local header name differs from directory", bytes(z), "archiveCorrupt")

# --- unsupported container features
rejects("deflate method", build_zip(build_backup(), method=8), "unsupportedArchiveFeature")
rejects("encrypted flag", build_zip(build_backup(), flags=0x0801), "unsupportedArchiveFeature")
rejects("data descriptor flag", build_zip(build_backup(), flags=0x0808), "unsupportedArchiveFeature")
rejects("trailing data after end record", build_zip(build_backup()) + b"JUNK", "archiveCorrupt")
rejects("too many declared entries", build_zip([(f"f{n}", b"x") for n in range(70)]), "unexpectedEntry")

# --- manifest
def man_item(it, data): return [(n, data if n == E_MAN else d) for n, d in it]
def bad_manifest_archive(raw):
    """Manifest replaced by `raw`, checksums recomputed so ONLY the manifest content is wrong."""
    def edit(items):
        db = [d for n, d in items if n == E_DB][0]
        sums = {E_MAN: hashlib.sha256(raw).hexdigest(), E_DB: hashlib.sha256(db).hexdigest()}
        sb = "".join(f"{sums[k]}  {k}\n" for k in sorted(sums)).encode()
        return [(E_MAN, raw), (E_SUM, sb), (E_DB, db)]
    return build_zip(build_backup(items_edit=edit))
rejects("manifest is not JSON", bad_manifest_archive(b"{not json"), "manifestMalformed")
rejects("manifest invalid UTF-8", bad_manifest_archive(b"\xff\xfe\x00{"), "manifestMalformed")
rejects("manifest is a JSON array", bad_manifest_archive(b"[1,2,3]"), "manifestMalformed")
rejects("manifest is empty", bad_manifest_archive(b""), "manifestMalformed")
rejects("manifest is JSON null", bad_manifest_archive(b"null"), "manifestMalformed")
def edited(fn): return build_zip(build_backup(manifest_edit=fn))
def drop(path):
    def f(m):
        d = m
        for k in path[:-1]: d = d[k]
        del d[path[-1]]
    return f
for path in (["formatVersion"], ["backupId"], ["createdAt"], ["appVersion"], ["database"], ["database", "entry"],
             ["database", "sizeBytes"], ["database", "sha256"], ["database", "schemaVersion"], ["database", "brainId"],
             ["database", "tableCounts"], ["format"]):
    rejects("manifest field missing: " + ".".join(path), edited(drop(path)), "manifestFieldMissing")
def setv(path, v):
    def f(m):
        d = m
        for k in path[:-1]: d = d[k]
        d[path[-1]] = v
    return f
rejects("manifest formatVersion is a string", edited(setv(["formatVersion"], "1")), "manifestFieldMissing")
rejects("manifest backupId empty", edited(setv(["backupId"], "")), "manifestFieldMissing")
rejects("manifest sizeBytes is a string", edited(setv(["database", "sizeBytes"], "12")), "manifestFieldMissing")
rejects("manifest tableCounts value not an integer", edited(setv(["database", "tableCounts", "memories"], "3")), "manifestMalformed")
rejects("manifest tableCounts negative", edited(setv(["database", "tableCounts", "memories"], -1)), "manifestMalformed")
rejects("manifest database.entry names another file", edited(setv(["database", "entry"], "other.sqlite")), "manifestMalformed")

# --- unsupported format / versions
rejects("unknown format name", edited(setv(["format"], "someone-elses-backup")), "unsupportedFormat")
rejects("future backup format version 2", edited(setv(["formatVersion"], 2)), "unsupportedFormatVersion")
rejects("backup format version 0", edited(setv(["formatVersion"], 0)), "unsupportedFormatVersion")
rejects("backup format version 999", edited(setv(["formatVersion"], 999)), "unsupportedFormatVersion")
rejects("schema version newer than app (manifest)", edited(setv(["database", "schemaVersion"], LATEST + 1)), "unsupportedSchemaVersion")
rejects("schema version 0", edited(setv(["database", "schemaVersion"], 0)), "unsupportedSchemaVersion")
rejects("schema version negative", edited(setv(["database", "schemaVersion"], -3)), "unsupportedSchemaVersion")
def newer_db():
    def m(db): db.execute(f"PRAGMA user_version = {LATEST + 1}")
    return snapshot_bytes(mutate=m)
nb = newer_db()
rejects("database user_version newer than app (manifest agrees)", build_zip(build_backup(dbbytes=nb, manifest_edit=setv(["database", "schemaVersion"], LATEST + 1))), "unsupportedSchemaVersion")
r = validate(write("schema_lie.idrici", edited(setv(["database", "schemaVersion"], 1))), SCR)
check(r[0] == "invalid" and r[1] in ("databaseMetadataMismatch", "tableCountMismatch"), f"manifest claims schema v1 for a v2 database is rejected ({r[1] if r[0]=='invalid' else r})")

# --- checksums
def sums_edit_archive(fn): return build_zip(build_backup(sums_edit=fn))
rejects("checksum of database wrong", sums_edit_archive(lambda s: s.__setitem__(E_DB, "0" * 64)), "checksumMismatch")
rejects("checksum of manifest wrong", sums_edit_archive(lambda s: s.__setitem__(E_MAN, "f" * 64)), "checksumMismatch")
rejects("checksum for database absent", sums_edit_archive(lambda s: s.pop(E_DB)), "checksumMissing")
rejects("checksum for manifest absent", sums_edit_archive(lambda s: s.pop(E_MAN)), "checksumMissing")
rejects("checksums lists an extra file", sums_edit_archive(lambda s: s.__setitem__("other.bin", "a" * 64)), "checksumsMalformed")
def raw_sums(raw):
    return build_zip(build_backup(items_edit=lambda it: [(n, raw if n == E_SUM else d) for n, d in it]))
rejects("checksums file empty", raw_sums(b""), "checksumMissing")
rejects("checksums file garbage", raw_sums(b"hello\n"), "checksumsMalformed")
rejects("checksums uppercase hex", raw_sums(b"A" * 64 + b"  manifest.json\n"), "checksumsMalformed")
rejects("checksums invalid UTF-8", raw_sums(b"\xff\xfe"), "checksumsMalformed")
rejects("checksums path in name", raw_sums(("a" * 64 + "  ../brain.sqlite\n").encode()), "checksumsMalformed")
dup = ("a" * 64 + "  brain.sqlite\n") * 2
rejects("checksums duplicate name", raw_sums(dup.encode()), "checksumsMalformed")
rejects("checksums file too large", raw_sums(b"x" * 5000), "entryTooLarge")
rejects("manifest sha256 field wrong (checksums.sha256 right)", edited(setv(["database", "sha256"], "1" * 64)), "checksumMismatch")
rejects("manifest sizeBytes wrong", edited(setv(["database", "sizeBytes"], 12345)), "sizeMismatch")
# CRC-32 wrong in the central directory only (everything else consistent)
z = bytearray(build_zip(build_backup())); i = central_hdr(z, E_DB)
z[i + 16:i + 20] = b"\x01\x02\x03\x04"
rejects("ZIP CRC-32 of database wrong", bytes(z), "checksumMismatch")

# --- tampered database
db_good = snapshot_bytes()
def flip_at(b, pos): b = bytearray(b); b[pos] ^= 0xFF; return bytes(b)
rejects("tampered database, hashes untouched (1 byte flipped)", build_zip(build_backup(dbbytes=db_good, db_after=flip_at(db_good, len(db_good) // 2))), "checksumMismatch")
rejects("tampered database, last byte", build_zip(build_backup(dbbytes=db_good, db_after=flip_at(db_good, len(db_good) - 1))), "checksumMismatch")
rejects("database replaced by other content, same size", build_zip(build_backup(dbbytes=db_good, db_after=b"\0" * len(db_good))), "checksumMismatch")
r = validate(write("dbtrunc.idrici", build_zip(build_backup(dbbytes=db_good, db_after=db_good[: len(db_good) // 2]))), SCR)
check(r[0] == "invalid" and r[1] == "sizeMismatch", f"database truncated inside archive: rejected sizeMismatch (got {r[1] if r[0]=='invalid' else r})")
# "attacker-consistent" tamper: they recompute every hash but the DB is damaged
def consistent(dbb, **kw): return build_zip(build_backup(dbbytes=dbb, **kw))
def attacker(dbb, claimed_counts=None, brain=None, schema=LATEST):
    def m(man):
        if claimed_counts is not None: man["database"]["tableCounts"] = claimed_counts
        if brain: man["database"]["brainId"] = brain
    return build_zip(build_backup(dbbytes=dbb, version=schema, manifest_edit=m))
junk = b"NOT A DATABASE FILE " * 400
# build with a non-SQLite payload (counts_of would fail), so craft manually
def raw_backup(dbbytes, schema=LATEST, brain="b" * 32, counts=None):
    man = {"format": FORMAT_NAME, "formatVersion": FORMAT_VERSION, "backupId": "cd" * 16, "createdAt": "2026-11-20T10:11:12.345Z",
           "appVersion": "0.3.0+3", "database": {"entry": E_DB, "sizeBytes": len(dbbytes), "checksumAlgorithm": "sha256",
           "sha256": hashlib.sha256(dbbytes).hexdigest(), "schemaVersion": schema, "brainId": brain, "brainCreatedAt": "x",
           "tableCounts": counts or {}}, "entries": [E_MAN, E_DB, E_SUM]}
    mb = (json.dumps(man, indent=2) + "\n").encode()
    sums = {E_MAN: hashlib.sha256(mb).hexdigest(), E_DB: hashlib.sha256(dbbytes).hexdigest()}
    return build_zip([(E_MAN, mb), (E_SUM, "".join(f"{sums[k]}  {k}\n" for k in sorted(sums)).encode()), (E_DB, dbbytes)])
rejects("database is not SQLite (all hashes consistent)", raw_backup(junk), "databaseInvalid")
rejects("database is a 1-byte file (hashes consistent)", raw_backup(b"x"), "databaseInvalid")
rejects("database entry is empty", raw_backup(b""), "databaseInvalid")
hdr_only = bytearray(db_good[:4096]); 
rejects("database cut to one page (hashes consistent)", raw_backup(bytes(hdr_only), counts={}), "databaseInvalid")
cut_mid = db_good[: len(db_good) - 4096 // 2] if len(db_good) % 4096 == 0 else db_good[:-100]
rejects("database size not a whole number of pages (hashes consistent)", raw_backup(cut_mid), "databaseInvalid")
bad_page = bytearray(db_good); bad_page[16:18] = struct.pack(">H", 1000)
rejects("database with invalid page size (hashes consistent)", raw_backup(bytes(bad_page)), "databaseInvalid")
wal_mode = bytearray(db_good); wal_mode[18] = 2; wal_mode[19] = 2
rejects("database header says WAL mode (hashes consistent)", raw_backup(bytes(wal_mode)), "databaseInvalid")
bad_pc = bytearray(db_good); bad_pc[28:32] = struct.pack(">I", 7)
rejects("database header page count lies (hashes consistent)", raw_backup(bytes(bad_pc)), "databaseInvalid")
# valid-looking but zero pages overwritten -> sqlite must refuse
nulls = bytearray(db_good); nulls[4096:] = b"\0" * (len(db_good) - 4096)
r = validate(write("nulled.idrici", raw_backup(bytes(nulls), counts=counts_of(db_good)[0], brain=counts_of(db_good)[1])), SCR)
check(r[0] == "invalid" and r[1] in ("databaseInvalid", "integrityCheckFailed", "missingTables", "tableCountMismatch"),
      f"database with all data pages zeroed (hashes consistent) rejected ({r[1] if r[0]=='invalid' else r})")

# --- SQLite integrity failure (consistent hashes, intact header)
def corrupt_index_db():
    """Valid file whose index disagrees with its table: integrity_check fails, tables still readable."""
    tmp = Path(tempfile.mkdtemp()); p = tmp / "c.db"
    db = make_db(str(p)); db.execute("PRAGMA journal_mode = DELETE")
    db.execute("PRAGMA writable_schema = ON")
    # make idx_memories_project point at the wrong root page, then VACUUM INTO is not possible; edit bytes instead
    db.close()
    data = bytearray(p.read_bytes()); ps = struct.unpack_from(">H", data, 16)[0]
    c = sqlite3.connect(str(p)); root = c.execute("SELECT rootpage FROM sqlite_master WHERE name='idx_memories_status_updated'").fetchone()[0]; c.close()
    off = (root - 1) * ps
    data[off + 8:off + 100] = bytes((b ^ 0x5A) for b in data[off + 8:off + 100])  # damage index b-tree page body
    shutil.rmtree(tmp)
    return bytes(data)
cdb = corrupt_index_db()
cnt, bid = counts_of(db_good)
r = validate(write("integrity.idrici", raw_backup(cdb, counts=cnt, brain=bid)), SCR)
check(r[0] == "invalid" and r[1] in ("integrityCheckFailed", "databaseInvalid"), f"corrupted index page: SQLite integrity failure rejected ({r[1] if r[0]=='invalid' else r})")
# verify with real sqlite that this file is the intended failure
tmpf = W / "ic.sqlite"; tmpf.write_bytes(cdb)
try:
    ic = sqlite3.connect(f"file:{tmpf}?mode=ro", uri=True).execute("PRAGMA integrity_check").fetchall()
    check(ic != [("ok",)], "control: sqlite3 itself reports the damaged file as not ok")
except sqlite3.Error:
    check(True, "control: sqlite3 itself fails on the damaged file")
# foreign key violation, otherwise perfectly healthy (consistent hashes)
def fk_bad(live): 
    live.execute("PRAGMA foreign_keys = OFF")
    live.execute("INSERT INTO memories(id,project_id,content) VALUES('orphan','no-such-project','x')")
fkdb = snapshot_bytes(mutate=fk_bad)
r = validate(write("fk.idrici", archive(dbbytes=fkdb)), SCR)
check(r[0] == "invalid" and r[1] == "foreignKeyCheckFailed", f"foreign key violation rejected (got {r[1] if r[0]=='invalid' else r})")
scratch_clean("database failures")

# --- missing tables
for t in ("memories", "brain_meta", "skill_experiences", "schema_migrations"):
    def drop_t(live, t=t):
        live.execute("PRAGMA foreign_keys = OFF"); live.execute(f"DROP TABLE {t}")
    mdb = snapshot_bytes(mutate=drop_t)
    cnt2 = {}
    tmpc = W / "m.sqlite"; tmpc.write_bytes(mdb)
    cc = sqlite3.connect(str(tmpc))
    cnt2 = {n: cc.execute(f'SELECT COUNT(*) FROM "{n}"').fetchone()[0] for (n,) in cc.execute(LIST_TABLES).fetchall()}
    try: bid2 = cc.execute(META, ("brain_id",)).fetchone()[0]
    except sqlite3.Error: bid2 = "b" * 32
    cc.close()
    r = validate(write(f"missing_{t}.idrici", raw_backup(mdb, counts=cnt2, brain=bid2)), SCR)
    check(r[0] == "invalid" and r[1] == "missingTables" and t in r[2], f"missing required table '{t}' rejected and named")
def drop_all(live):
    live.execute("PRAGMA foreign_keys = OFF")
    for t in ("tasks", "knowledge_memories", "skills", "skill_knowledge", "experiences", "knowledge", "memories", "projects"):
        live.execute(f"DROP TABLE {t}")
mdb = snapshot_bytes(mutate=drop_all)
tmpc.write_bytes(mdb); cc = sqlite3.connect(str(tmpc))
cnt2 = {n: cc.execute(f'SELECT COUNT(*) FROM "{n}"').fetchone()[0] for (n,) in cc.execute(LIST_TABLES).fetchall()}; bid2 = cc.execute(META, ("brain_id",)).fetchone()[0]; cc.close()
r = validate(write("v1_as_v2.idrici", raw_backup(mdb, counts=cnt2, brain=bid2)), SCR)
check(r[0] == "invalid" and r[1] == "missingTables", "v1-shaped database claiming schema v2 is rejected (missing tables)")
check(r[0] == "invalid" and "SECRET" not in r[2], "missing-table message does not leak content")
# extra tables are tolerated only if counted truthfully
def extra_table(live): live.execute("CREATE TABLE extra_stuff(x)"); live.execute("INSERT INTO extra_stuff VALUES (1)")
edb = snapshot_bytes(mutate=extra_table)
check(validate(write("extra.idrici", archive(dbbytes=edb)), SCR)[0] == "valid", "additional table with truthful counts is accepted")
rejects("manifest claims wrong row count", edited(setv(["database", "tableCounts", "memories"], 99)), "tableCountMismatch")
def omit_count(m): del m["database"]["tableCounts"]["projects"]
rejects("manifest omits a table from tableCounts", edited(omit_count), "tableCountMismatch")
def extra_count(m): m["database"]["tableCounts"]["ghost"] = 0
rejects("manifest lists a table that does not exist", edited(extra_count), "tableCountMismatch")
rejects("manifest brainId differs from brain_meta", edited(setv(["database", "brainId"], "e" * 32)), "databaseMetadataMismatch")

# --- other robustness
rejects("database larger than configured limit", good, "entryTooLarge", max_db=1000)
big_manifest = bad_manifest_archive(b'{"a":"' + b"x" * (1 << 21) + b'"}')
rejects("oversized manifest", big_manifest, "entryTooLarge")
ro = W / "readonly_scratch"
r = validate(gp, ro); check(r[0] == "valid", "scratch directory is created when missing")
check(not list(ro.glob("*")), "created scratch directory is empty afterwards")
fileasdir = W / "afile"; fileasdir.write_text("x")
r = validate(gp, fileasdir / "sub") if os.geteuid() != 0 or True else None
check(r[0] == "invalid" and r[1] in ("internalError", "scratchUnavailable"), f"unusable scratch directory yields a result, not a crash ({r[1] if r[0]=='invalid' else r})")
# leak scan across ALL rejection messages seen
msgs = []
for p in W.glob("*.idrici"):
    rr = validate(p, SCR)
    if rr[0] == "invalid": msgs.append(rr[2])
check(msgs and not any("SECRET" in m or "memories" in m and "content" in m for m in msgs), f"{len(msgs)} rejection messages scanned: no database content")
scratch_clean("whole run")
check(len(list(W.glob("**/idrici-validate-*"))) == 0, "no idrici-validate-* directory survives anywhere")

# ----------------------------------------------- static checks of the Dart source
src = val_src
code_only = re.sub(r"//.*", "", src)
for pat, why in ((r"\bprint\(", "print"), (r"debugPrint", "debugPrint"), (r"\blog\(", "log()"), (r"stdout|stderr", "stdout/stderr")):
    check(not re.search(pat, code_only), f"validator never logs ({why})")
check(len(re.findall(r"\.delete\(", code_only)) == 1 and "work.delete(recursive: true)" in code_only, "the only delete is the private scratch work directory")
for bad in ("restore", "Restore", "staging", "Staging", "activate", "rollback", "migrate(", "BrainDatabase", "BrainStorage", "File(archive.path", "copy("):
    check(bad not in code_only, f"validator contains no '{bad}' logic")
check(code_only.count("sqlite3.open(") == 1 and "OpenMode.readOnly" in code_only, "exactly one sqlite3.open, read-only")
check("snap.execute" not in code_only and "INSERT" not in code_only and "UPDATE" not in code_only and "DELETE" not in code_only, "no write SQL in the validator")
check(re.search(r"File\('\$\{work\.path\}/\$kValidationScratchFileName'\)", code_only) is not None, "scratch file path = private dir + constant name")
check("e.name" not in re.sub(r"'[^']*'", "", " ".join(l for l in code_only.splitlines() if "File(" in l or "openWrite" in l)), "no archive entry name is used to build a file path")
check(code_only.count("{") == code_only.count("}") and code_only.count("(") == code_only.count(")"), "braces/parentheses balanced")
for imp in re.findall(r"import '([^']+)';", src):
    if imp.startswith("package:") or imp.startswith("dart:"): continue
    check((LIB / "backup" / imp).resolve().exists(), f"import resolves: {imp}")
check("brainMigrations.last.version" in src, "latest schema version is read from brainMigrations (not hard-coded)")
ex = (LIB / "backup/backup_exceptions.dart").read_text()
check("BackupValidat" not in ex, "3C1 exceptions file untouched by 3C2-A")

# ------------------------------------------------------------- done
shutil.rmtree(W, ignore_errors=True)
print(f"\nrun complete; failures: {len(fails)}")
sys.exit(1 if fails else 0)
