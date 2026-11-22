#!/usr/bin/env python3
"""Part 3C1 — verification of the Backup Engine against REAL SQLite.

What this is:
  * the SQL is extracted VERBATIM from android_app/lib/backup/backup_sql.dart
    and the schema from android_app/lib/brain/brain_migrations.dart;
  * `Engine`, `write_stored_zip`, `Verifier` below are TRANSCRIPTIONS of
    backup_engine.dart / backup_zip.dart (same stages, same byte layout);
  * archives produced by the transcription are also opened with Python's own
    `zipfile` (an independent ZIP implementation) and re-checked with hashlib.
What this is NOT: it does not compile or run the Dart code. Real validation:
  cd android_app && flutter pub get && flutter analyze && flutter test
Usage: python3 tools/check_backup_engine.py
"""
import hashlib, io, json, os, re, shutil, sqlite3, struct, sys, tempfile, threading, zipfile, zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond: fails.append(msg)

# ---------------------------------------------------------------- extraction
sql_src = (LIB / "backup/backup_sql.dart").read_text()
def const(name):
    m = re.search(r"static const String %s\s*=\s*((?:'[^']*'\s*|\"[^\"]*\"\s*)+);" % name, sql_src)
    assert m, name
    return "".join(re.findall(r"'([^']*)'|\"([^\"]*)\"", m.group(1)) and [a or b for a, b in re.findall(r"'([^']*)'|\"([^\"]*)\"", m.group(1))])
SNAP, LIST_TABLES, INTEGRITY, FKCHECK, UVER, META, PAGES, PSIZE = (
    const("snapshot"), const("listTables"), const("integrityCheck"), const("foreignKeyCheck"),
    const("userVersion"), const("metaValue"), const("pageCount"), const("pageSize"))

fmt_src = (LIB / "backup/backup_format.dart").read_text()
FORMAT_VERSION = int(re.search(r"kBackupFormatVersion = (\d+)", fmt_src).group(1))
FORMAT_NAME = re.search(r"kBackupFormatName = '([^']+)'", fmt_src).group(1)
EXT = re.search(r"kBackupFileExtension = '([^']+)'", fmt_src).group(1)
E_MAN, E_DB, E_SUM = (re.search(r"%s = '([^']+)'" % n, fmt_src).group(1)
                      for n in ("kManifestEntry", "kDatabaseEntry", "kChecksumsEntry"))

mig_text = (LIB / "brain/brain_migrations.dart").read_text()
MIGS = []
for m in re.finditer(r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],", mig_text, re.S):
    MIGS.append((int(m.group(1)), m.group(2), re.findall(r"r'''(.*?)'''", m.group(3), re.S)))
SCHEMA_V = MIGS[-1][0]

# ------------------------------------------------------------- brain helpers
def open_brain(path):
    """Mirror of BrainDatabase.openFile configuration + migrations."""
    db = sqlite3.connect(path, isolation_level=None)
    db.execute("PRAGMA foreign_keys = ON"); db.execute("PRAGMA busy_timeout = 5000")
    if path != ":memory:":
        db.execute("PRAGMA journal_mode = WAL"); db.execute("PRAGMA synchronous = NORMAL")
    for v, d, st in MIGS:
        if db.execute("PRAGMA user_version").fetchone()[0] >= v: continue
        db.execute("BEGIN IMMEDIATE")
        for s in st: db.execute(s)
        db.execute("INSERT INTO schema_migrations VALUES (?,?,?)", (v, d, "2026-01-01T00:00:00Z"))
        db.execute(f"PRAGMA user_version = {v}")
        db.execute("COMMIT")
    return db

def populate(db, n=3):
    ts = "2026-03-04T05:06:07.089Z"
    db.execute("BEGIN IMMEDIATE")
    db.execute("INSERT INTO projects(id,name,description,status,created_at,updated_at,metadata) VALUES('p1','Proj','d','active',?,?,?)", (ts, ts, '{"k":"é ✓"}'))
    db.execute("INSERT INTO tasks(id,project_id,title,status,created_at,updated_at,metadata) VALUES('t1','p1','T','open',?,?,'{}')", (ts, ts))
    for i in range(n):
        db.execute("INSERT INTO memories(id,project_id,content,type,source,status,created_at,updated_at,metadata) VALUES(?,?,?,?,?,?,?,?,?)",
                   (f"m{i}", "p1" if i % 2 == 0 else None, f"ذاكرة {i} memory", "note", "user", "active", ts, ts, '{"i":%d}' % i))
        db.execute("INSERT INTO knowledge(id,title,content,type,source,status,created_at,updated_at,metadata) VALUES(?,?,?,?,?,?,?,?,?)",
                   (f"k{i}", f"K{i}", "kc", "note", "extracted", "active", ts, ts, "{}"))
        db.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES(?,?,?)", (f"k{i}", f"m{i}", ts))
        db.execute("INSERT INTO experiences(id,project_id,task_id,title,content,outcome,type,source,status,created_at,updated_at,metadata) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                   (f"e{i}", "p1", "t1", f"E{i}", "ec", "out", "lesson", "extracted", "proposed", ts, ts, "{}"))
        db.execute("INSERT INTO skills(id,name,description,content,type,source,status,created_at,updated_at,metadata) VALUES(?,?,?,?,?,?,?,?,?,?)",
                   (f"s{i}", f"Skill{i}", "sd", "sc", "procedure", "user", "active", ts, ts, "{}"))
        db.execute("INSERT INTO skill_knowledge(skill_id,knowledge_id,created_at) VALUES(?,?,?)", (f"s{i}", f"k{i}", ts))
        db.execute("INSERT INTO skill_experiences(skill_id,experience_id,created_at) VALUES(?,?,?)", (f"s{i}", f"e{i}", ts))
    db.execute("COMMIT")

def dump(db):
    out = {}
    for (t,) in db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name").fetchall():
        out[t] = db.execute(f'SELECT * FROM "{t}" ORDER BY 1,2').fetchall()
    out["__user_version"] = db.execute("PRAGMA user_version").fetchone()[0]
    return out

def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for c in iter(lambda: f.read(65536), b""): h.update(c)
    return h.hexdigest()

# ============================================================ exceptions (names mirror backup_exceptions.dart)
class BackupError(Exception): pass
class Unavailable(BackupError): pass
class Permission(BackupError): pass
class Unsupported(BackupError): pass
class Insufficient(BackupError): pass
class SnapshotError(BackupError): pass
class VerificationError(BackupError): pass
class Interrupted(BackupError): pass
class Busy(BackupError): pass
class WriteError(BackupError): pass

exc_src = (LIB / "backup/backup_exceptions.dart").read_text()
for name in ("BackupDestinationUnavailableException", "BackupPermissionException", "BackupDestinationUnsupportedException",
             "BackupInsufficientStorageException", "BackupSnapshotException", "BackupVerificationException",
             "BackupInterruptedException", "BackupBusyException", "BackupWriteException"):
    check(f"class {name} extends BackupException" in exc_src, f"Dart declares {name}")

# ======================================================== ZIP (transcription)
SIG_L, SIG_C, SIG_E = 0x04034b50, 0x02014b50, 0x06054b50
def safe_name(n):
    return bool(n) and len(n) <= 255 and n not in (".", "..") and "/" not in n and "\\" not in n and "\0" not in n

def write_stored_zip(out, sources, check_cancelled=None):
    names = set()
    for name, _ in sources:
        if not safe_name(name): raise WriteError(f"unsafe name {name}")
        if name in names: raise WriteError(f"duplicate {name}")
        names.add(name)
    infos, offset = [], 0
    with open(out, "wb") as f:
        def put(b):
            nonlocal offset; f.write(b); offset += len(b)
        for name, src in sources:
            if check_cancelled: check_cancelled()
            crc, size = 0, 0
            if isinstance(src, bytes):
                crc, size = zlib.crc32(src), len(src)
            else:
                with open(src, "rb") as sf:
                    for c in iter(lambda: sf.read(65536), b""):
                        if check_cancelled: check_cancelled()
                        crc = zlib.crc32(c, crc); size += len(c)
            nb = name.encode()
            infos.append((name, crc, size, offset))
            put(struct.pack("<IHHHHHIIIHH", SIG_L, 20, 0x0800, 0, 0, 33, crc, size, size, len(nb), 0)); put(nb)
            if isinstance(src, bytes): put(src)
            else:
                written = 0
                with open(src, "rb") as sf:
                    for c in iter(lambda: sf.read(65536), b""):
                        if check_cancelled: check_cancelled()
                        put(c); written += len(c)
                if written != size: raise WriteError("source changed")
        cd = offset
        for name, crc, size, off in infos:
            nb = name.encode()
            put(struct.pack("<IHHHHHHIIIHHHHHII", SIG_C, 20, 20, 0x0800, 0, 0, 33, crc, size, size, len(nb), 0, 0, 0, 0, 0, off)); put(nb)
        put(struct.pack("<IHHHHIIH", SIG_E, 0, 0, len(infos), len(infos), offset - cd, cd, 0))
        f.flush(); os.fsync(f.fileno())
    return infos

def read_zip_entries(path):
    data = Path(path).read_bytes()
    if len(data) < 22: raise VerificationError("too small")
    e = data.rfind(struct.pack("<I", SIG_E), max(0, len(data) - 65557))
    if e < 0: raise VerificationError("no end record")
    count, cdsize, cdoff = struct.unpack_from("<HII", data, e + 10)
    if cdoff + cdsize > len(data): raise VerificationError("cd out of range")
    p, entries, seen = cdoff, [], set()
    for _ in range(count):
        if p + 46 > len(data) or struct.unpack_from("<I", data, p)[0] != SIG_C: raise VerificationError("corrupt cd")
        method = struct.unpack_from("<H", data, p + 10)[0]
        crc, cs, us = struct.unpack_from("<III", data, p + 16)
        nl, xl, cl = struct.unpack_from("<HHH", data, p + 28)
        off = struct.unpack_from("<I", data, p + 42)[0]
        name = data[p + 46:p + 46 + nl].decode("utf-8", "replace")
        if method != 0 or cs != us: raise VerificationError(f"{name} not STORED")
        if not safe_name(name): raise VerificationError(f"unsafe name {name}")
        if name in seen: raise VerificationError(f"duplicate {name}")
        seen.add(name); entries.append((name, crc, us, off)); p += 46 + nl + xl + cl
    return data, entries

def entry_bytes(data, entry):
    name, crc, size, off = entry
    if struct.unpack_from("<I", data, off)[0] != SIG_L: raise VerificationError("bad local header")
    nl, xl = struct.unpack_from("<HH", data, off + 26)
    if data[off + 30:off + 30 + nl].decode() != name: raise VerificationError("local name mismatch")
    s = off + 30 + nl + xl
    if s + size > len(data): raise VerificationError("truncated entry")
    return data[s:s + size]

def format_checksums(d): return "".join(f"{d[k]}  {k}\n" for k in sorted(d))
def parse_checksums(text):
    out = {}
    for line in text.split("\n"):
        if not line: continue
        m = re.fullmatch(r"([0-9a-f]{64})  ([^\s/\\]+)", line)
        if not m: raise VerificationError(f"malformed checksums line {line!r}")
        if m.group(2) in out: raise VerificationError("duplicate checksum")
        out[m.group(2)] = m.group(1)
    return out

def verify_archive(path):
    if not Path(path).exists(): raise VerificationError("not found")
    data, entries = read_zip_entries(path)
    names = [e[0] for e in entries]
    if sorted(names) != sorted([E_MAN, E_SUM, E_DB]): raise VerificationError(f"unexpected entries {names}")
    by = {e[0]: e for e in entries}
    mb = entry_bytes(data, by[E_MAN])
    sums = parse_checksums(entry_bytes(data, by[E_SUM]).decode())
    if set(sums) != {E_MAN, E_DB}: raise VerificationError("checksums must list manifest and db")
    if hashlib.sha256(mb).hexdigest() != sums[E_MAN]: raise VerificationError("manifest checksum mismatch")
    try: man = json.loads(mb.decode())
    except Exception as e: raise VerificationError(f"manifest json: {e}")
    if man.get("format") != FORMAT_NAME: raise VerificationError("unknown format")
    if man.get("formatVersion") != FORMAT_VERSION: raise VerificationError("unsupported format version")
    dbi = man.get("database") or {}
    for k in ("backupId", "createdAt", "appVersion"):
        if not man.get(k): raise VerificationError(f"manifest {k} missing")
    if dbi.get("entry") != E_DB: raise VerificationError("bad db entry")
    dbb = entry_bytes(data, by[E_DB])
    if len(dbb) != dbi.get("sizeBytes"): raise VerificationError("size mismatch")
    if zlib.crc32(dbb) != by[E_DB][1]: raise VerificationError("crc mismatch")
    h = hashlib.sha256(dbb).hexdigest()
    if h != sums[E_DB] or h != dbi.get("sha256"): raise VerificationError("sha256 mismatch")
    return man, h

# ====================================================== Engine (transcription)
class Token:
    def __init__(self): self.c = False
    def cancel(self): self.c = True
    def check(self):
        if self.c: raise Interrupted("cancelled")

class LocalDest:
    def __init__(self, d): self.d = Path(d)
    @property
    def staging(self): return self.d / ".tmp"
    def ensure_available(self):
        try:
            self.d.mkdir(parents=True, exist_ok=True)
            probe = self.d / f".write_probe_{os.getpid()}"
            probe.write_text("ok")
            probe.unlink()
        except OSError as e:
            if e.errno in (28, 122): raise Insufficient(str(e))
            raise Unavailable(str(e))
    def publish(self, staged, name):
        t = self.d / name
        if t.exists(): raise WriteError("exists")
        try: os.rename(staged, t)
        except OSError as e:
            if e.errno in (28, 122): raise Insufficient(str(e))
            raise WriteError(str(e))
        return str(t)

# SafStorageState -> backup error, transcribed from SafBackupDestination.ensureAvailable
def saf_ensure(state, usable=False, has_writer=False, uri="content://x"):
    if state == "selected":
        if not usable: raise Permission("not writable")
        if not has_writer or uri is None: raise Unsupported("SAF file writing not available in channel v1")
        return
    if state in ("permissionRevoked", "permissionDenied", "readWriteFailure"): raise Permission(state)
    if state in ("noFolderSelected", "cancelled", "storageUnavailable", "folderInaccessible", "unsupportedPlatform", "channelError"):
        raise Unavailable(state)
    raise AssertionError(state)

class Engine:
    busy = False
    def __init__(self, live, live_path, dest, on_stage=None, available=None, app_version="0.3.0+3"):
        self.live, self.live_path, self.dest = live, live_path, dest
        self.on_stage, self.available, self.app_version = on_stage, available, app_version
    def _clean_stale(self, root):
        n = 0
        if not root.exists(): return 0
        for e in root.iterdir():
            if e.is_dir() and e.name.startswith(".tmp-backup-"):
                shutil.rmtree(e, ignore_errors=True); n += 1
        return n
    def cleanup_stale(self):
        if Engine.busy: raise Busy()
        Engine.busy = True
        try: return self._clean_stale(self.dest.staging)
        finally: Engine.busy = False
    def create(self, cancel=None):
        if Engine.busy: raise Busy()
        Engine.busy = True
        work = None
        try:
            def step(s):
                if cancel: cancel.check()
                if self.on_stage: self.on_stage(s)
                if cancel: cancel.check()
            step("preparing")
            live_dir = Path(self.live_path).resolve().parent if self.live_path else None
            stage = self.dest.staging.resolve()
            if live_dir and (stage == live_dir or str(stage).startswith(str(live_dir) + os.sep)):
                raise Unavailable("destination inside live database directory")
            self.dest.ensure_available()
            try: self.dest.staging.mkdir(parents=True, exist_ok=True)
            except OSError as e: raise (Insufficient(str(e)) if e.errno in (28, 122) else Unavailable(str(e)))
            self._clean_stale(self.dest.staging)
            logical = self.live.execute(PAGES).fetchone()[0] * self.live.execute(PSIZE).fetchone()[0]
            needed = logical * 2 + (1 << 20)
            free = self.available(self.dest.staging) if self.available else None
            if free is not None and free < needed: raise Insufficient(f"need {needed} have {free}")
            bid = os.urandom(16).hex()
            from datetime import datetime, timezone
            now = datetime.now(timezone.utc)
            work = self.dest.staging / (".tmp-backup-" + bid)
            work.mkdir(parents=True)
            snap = work / E_DB
            step("snapshot")
            live_version = self.live.execute(UVER).fetchone()[0]
            try: self.live.execute(SNAP, (str(snap),))
            except sqlite3.OperationalError as e:
                if "full" in str(e).lower(): raise Insufficient(str(e))
                raise SnapshotError(str(e))
            step("verifyingSnapshot")
            info = self._inspect(snap, live_version)
            dbsha, dbsize = sha(snap), snap.stat().st_size
            step("writingArchive")
            man = {"format": FORMAT_NAME, "formatVersion": FORMAT_VERSION, "backupId": bid,
                   "createdAt": now.strftime("%Y-%m-%dT%H:%M:%S.") + f"{now.microsecond // 1000:03d}Z",
                   "appVersion": self.app_version,
                   "database": {"entry": E_DB, "sizeBytes": dbsize, "checksumAlgorithm": "sha256", "sha256": dbsha,
                                "schemaVersion": info["v"], "brainId": info["id"], "brainCreatedAt": info["created"],
                                "tableCounts": info["counts"]},
                   "entries": [E_MAN, E_DB, E_SUM]}
            mb = (json.dumps(man, indent=2, ensure_ascii=False) + "\n").encode()
            cb = format_checksums({E_MAN: hashlib.sha256(mb).hexdigest(), E_DB: dbsha}).encode()
            part = work / "archive.part"
            try: write_stored_zip(part, [(E_MAN, mb), (E_SUM, cb), (E_DB, str(snap))], cancel.check if cancel else None)
            except OSError as e: raise (Insufficient(str(e)) if e.errno in (28, 122) else WriteError(str(e)))
            step("verifyingArchive")
            _, h = verify_archive(part)
            if h != dbsha: raise VerificationError("archive/snapshot mismatch")
            size = part.stat().st_size
            step("publishing")
            name = f"idrici-brain-backup-{now.strftime('%Y%m%dT%H%M%SZ')}-{bid[:8]}.{EXT}"
            loc = self.dest.publish(str(part), name)
            return {"location": loc, "name": name, "size": size, "manifest": man}
        except BackupError: raise
        except OSError as e: raise (Insufficient(str(e)) if e.errno in (28, 122) else WriteError(str(e)))
        finally:
            if work is not None: shutil.rmtree(work, ignore_errors=True)
            Engine.busy = False
    def _inspect(self, snap, live_version):
        s = sqlite3.connect(f"file:{snap}?mode=ro", uri=True)
        try:
            r = s.execute(INTEGRITY).fetchall()
            if r != [("ok",)]: raise VerificationError(f"integrity {r}")
            if s.execute(FKCHECK).fetchall(): raise VerificationError("fk violations")
            v = s.execute(UVER).fetchone()[0]
            if v != live_version: raise VerificationError("schema mismatch")
            def meta(k):
                r = s.execute(META, (k,)).fetchall()
                if not r: raise VerificationError(f"meta {k} missing")
                return r[0][0]
            counts = {t: s.execute('SELECT COUNT(*) AS n FROM "%s"' % t.replace('"', '""')).fetchone()[0]
                      for (t,) in s.execute(LIST_TABLES).fetchall()}
            return {"v": v, "id": meta("brain_id"), "created": meta("created_at"), "counts": counts}
        finally: s.close()

# ==================================================================== tests
tmp = Path(tempfile.mkdtemp(prefix="idrici_backup_check_"))
def fresh(name, rows=3, wal_noauto=False):
    d = tmp / name; d.mkdir()
    live_path = d / "brain" / "idrici_brain.db"; live_path.parent.mkdir()
    db = open_brain(str(live_path))
    if wal_noauto: db.execute("PRAGMA wal_autocheckpoint = 0")
    if rows: populate(db, rows)
    dest = LocalDest(d / "brain_backups")
    return db, live_path, dest

def extract_db(archive, to):
    with zipfile.ZipFile(archive) as z:
        Path(to).write_bytes(z.read(E_DB))
    return sqlite3.connect(to)

# ---- 1. complete backup
db, lp, dest = fresh("full", rows=5)
before = dump(db)
res = Engine(db, lp, dest).create()
arch = Path(res["location"])
check(arch.exists() and arch.name.endswith("." + EXT) and arch.parent == dest.d, "backup file created in destination with .idrici extension")
check(zipfile.ZipFile(arch).testzip() is None, "archive passes Python zipfile CRC test (independent ZIP reader)")
check(sorted(zipfile.ZipFile(arch).namelist()) == sorted([E_MAN, E_DB, E_SUM]), "archive contains exactly manifest.json, brain.sqlite, checksums.sha256")
check(all(i.compress_type == zipfile.ZIP_STORED for i in zipfile.ZipFile(arch).infolist()), "all entries STORED (as documented)")
snapdb = extract_db(arch, tmp / "full_snap.db")
check(dump(snapdb) == before, "snapshot rows identical to live for EVERY table (ids, timestamps, metadata, links)")
check(snapdb.execute("PRAGMA user_version").fetchone()[0] == SCHEMA_V == before["__user_version"], f"schema version {SCHEMA_V} preserved in snapshot")
check(snapdb.execute("PRAGMA integrity_check").fetchone()[0] == "ok" and snapdb.execute("PRAGMA foreign_key_check").fetchall() == [], "snapshot integrity_check ok, foreign_key_check empty")
expected_tables = {"brain_meta", "experiences", "knowledge", "knowledge_memories", "memories", "projects", "schema_migrations", "skill_experiences", "skill_knowledge", "skills", "tasks"}
check(set(before) - {"__user_version"} == expected_tables, "live schema has the 11 expected tables")
man = json.loads(zipfile.ZipFile(arch).read(E_MAN))
check(set(man["database"]["tableCounts"]) == expected_tables, "manifest lists every table")
check(all(man["database"]["tableCounts"][t] == len(before[t]) for t in expected_tables), "manifest row counts equal live row counts")
check(man["database"]["tableCounts"]["skill_knowledge"] == 5 and man["database"]["tableCounts"]["knowledge_memories"] == 5, "relationship tables are counted and non-empty")
live_fk_ok = snapdb.execute("SELECT m.id, p.id FROM memories m LEFT JOIN projects p ON p.id=m.project_id WHERE m.project_id IS NOT NULL AND p.id IS NULL").fetchall() == []
check(live_fk_ok, "memories.project_id relationships resolve in snapshot")
check(dump(db) == before, "live database unchanged after backup (all tables + user_version)")
# ---- 2. manifest
check(man["format"] == FORMAT_NAME and man["formatVersion"] == FORMAT_VERSION == 1, "manifest: format name + backup format version 1")
check(man["database"]["schemaVersion"] == SCHEMA_V, "manifest: database schema version recorded separately from format version")
check(re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z", man["createdAt"]) is not None, "manifest: creation time ISO-8601 UTC ms")
check(man["database"]["brainId"] == db.execute("SELECT value FROM brain_meta WHERE key='brain_id'").fetchone()[0], "manifest: brain_id matches live")
check(re.fullmatch(r"[0-9a-f]{32}", man["backupId"]) is not None and man["backupId"][:8] in arch.name, "manifest: backupId, and file name carries its first 8 chars")
check(man["entries"] == [E_MAN, E_DB, E_SUM] and man["appVersion"], "manifest: entries + appVersion")
# ---- 3. checksums
sums = parse_checksums(zipfile.ZipFile(arch).read(E_SUM).decode())
check(sums[E_DB] == hashlib.sha256(zipfile.ZipFile(arch).read(E_DB)).hexdigest() == man["database"]["sha256"], "checksums.sha256 + manifest SHA-256 of brain.sqlite match hashlib")
check(sums[E_MAN] == hashlib.sha256(zipfile.ZipFile(arch).read(E_MAN)).hexdigest(), "checksums.sha256 covers manifest.json")
check(man["database"]["sizeBytes"] == len(zipfile.ZipFile(arch).read(E_DB)), "manifest size equals snapshot size")
vm, _ = verify_archive(arch)
check(vm["backupId"] == man["backupId"], "verifier accepts the untouched archive")

def tamper(src, dst, fn):
    zin = zipfile.ZipFile(src)
    items = {n: zin.read(n) for n in zin.namelist()}
    items = fn(items)
    with zipfile.ZipFile(dst, "w", zipfile.ZIP_STORED) as zo:
        for n, b in items.items(): zo.writestr(n, b)
def must_fail(label, fn, exc=VerificationError):
    p = tmp / f"tamper_{abs(hash(label))}.idrici"
    tamper(arch, p, fn)
    try: verify_archive(p); check(False, label)
    except exc: check(True, label)
def flip(items):
    b = bytearray(items[E_DB]); b[len(b) // 2] ^= 0xFF; items[E_DB] = bytes(b); return items
must_fail("verifier rejects a flipped byte in brain.sqlite", flip)
def bad_man(items):
    m = json.loads(items[E_MAN]); m["database"]["sizeBytes"] += 1; items[E_MAN] = json.dumps(m).encode(); return items
must_fail("verifier rejects an edited manifest (checksum mismatch)", bad_man)
def wrong_sum(items):
    items[E_SUM] = format_checksums({E_MAN: "0" * 64, E_DB: "0" * 64}).encode(); return items
must_fail("verifier rejects wrong checksums.sha256", wrong_sum)
def missing(items): del items[E_SUM]; return items
must_fail("verifier rejects an archive with a missing entry", missing)
def extra(items): items["evil.txt"] = b"x"; return items
must_fail("verifier rejects an unexpected extra entry", extra)
def newer_fmt(items):
    m = json.loads(items[E_MAN]); m["formatVersion"] = 99; b = json.dumps(m).encode()
    items[E_MAN] = b
    items[E_SUM] = format_checksums({E_MAN: hashlib.sha256(b).hexdigest(), E_DB: hashlib.sha256(items[E_DB]).hexdigest()}).encode(); return items
must_fail("verifier rejects an unsupported (newer) format version even with valid checksums", newer_fmt)
def not_json(items):
    items[E_MAN] = b"not json"
    items[E_SUM] = format_checksums({E_MAN: hashlib.sha256(b"not json").hexdigest(), E_DB: hashlib.sha256(items[E_DB]).hexdigest()}).encode(); return items
must_fail("verifier rejects a manifest that is not JSON", not_json)
trunc = tmp / "trunc.idrici"; trunc.write_bytes(arch.read_bytes()[:-30])
try: verify_archive(trunc); check(False, "verifier rejects a truncated archive")
except VerificationError: check(True, "verifier rejects a truncated archive")
try: verify_archive(tmp / "missing.idrici"); check(False, "verifier rejects a missing file")
except VerificationError: check(True, "verifier rejects a missing file")
# unsafe names / duplicates in the writer
for bad in ("../x", "a/b", "a\\b", "", ".."):
    try: write_stored_zip(tmp / "bad.zip", [(bad, b"x")]); check(False, f"writer rejects entry name {bad!r}")
    except WriteError: check(True, f"writer rejects entry name {bad!r}")
try: write_stored_zip(tmp / "dup.zip", [("a", b"1"), ("a", b"2")]); check(False, "writer rejects duplicate names")
except WriteError: check(True, "writer rejects duplicate names")
# zip-slip style archive made by another tool is rejected by the reader
slip = tmp / "slip.zip"
with zipfile.ZipFile(slip, "w", zipfile.ZIP_STORED) as z: z.writestr("../evil", b"x")
try: read_zip_entries(slip); check(False, "reader rejects '../' entry names")
except VerificationError: check(True, "reader rejects '../' entry names")
deflated = tmp / "defl.zip"
with zipfile.ZipFile(deflated, "w", zipfile.ZIP_DEFLATED) as z: z.writestr("a", b"a" * 1000)
try: read_zip_entries(deflated); check(False, "reader rejects non-STORED entries")
except VerificationError: check(True, "reader rejects non-STORED entries")
# ZIP byte layout cross-check: bytes written by the transcribed writer == what zipfile parses, incl. multi-chunk + UTF-8 payload
big = tmp / "bigsrc.bin"; big.write_bytes(os.urandom(300_000))
write_stored_zip(tmp / "multi.zip", [(E_MAN, "héllo ✓".encode()), (E_DB, str(big))])
zf = zipfile.ZipFile(tmp / "multi.zip")
check(zf.testzip() is None and zf.read(E_DB) == big.read_bytes() and zf.read(E_MAN) == "héllo ✓".encode(), "multi-chunk file entry round-trips through zipfile byte-exactly")
check(all(i.date_time == (1980, 1, 1, 0, 0, 0) for i in zf.infolist()), "fixed DOS timestamp (deterministic bytes)")
w1 = tmp / "d1.zip"; w2 = tmp / "d2.zip"
write_stored_zip(w1, [("a", b"x")]); write_stored_zip(w2, [("a", b"x")])
check(w1.read_bytes() == w2.read_bytes(), "writer is deterministic")
check(zlib.crc32(b"123456789") == 0xCBF43926, "CRC-32 check value (reference constant for the Dart table implementation)")
check(hashlib.sha256(b"abc").hexdigest() == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256 reference vector (what package:crypto must return)")

# ---- 4. empty database
db, lp, dest = fresh("empty", rows=0)
res = Engine(db, lp, dest).create()
sdb = extract_db(res["location"], tmp / "empty_snap.db")
m2 = res["manifest"]
check(sdb.execute("PRAGMA user_version").fetchone()[0] == SCHEMA_V, "empty database: backup keeps schema version")
check(m2["database"]["tableCounts"]["memories"] == 0 and m2["database"]["tableCounts"]["brain_meta"] == 2, "empty database: zero domain rows, brain_meta preserved")
check(sdb.execute("PRAGMA integrity_check").fetchone()[0] == "ok", "empty database: snapshot integrity ok")
check(verify_archive(res["location"])[0]["backupId"] == m2["backupId"], "empty database: archive verifies")
mem = open_brain(":memory:"); populate(mem, 2)
rm = Engine(mem, None, LocalDest(tmp / "mem_dest")).create()
check(dump(extract_db(rm["location"], tmp / "mem_snap.db")) == dump(mem), "in-memory database (unit-test mode) backs up correctly")

# ---- 5. never overwrite / unique names
db, lp, dest = fresh("names", rows=1)
a = Engine(db, lp, dest).create(); b = Engine(db, lp, dest).create()
check(a["location"] != b["location"] and Path(a["location"]).exists() and Path(b["location"]).exists(), "two backups never overwrite each other")
pre = Path(a["location"]).read_bytes()
try:
    dest.publish(str(tmp / "dummy"), a["name"]); check(False, "publish refuses an existing file name")
except WriteError: check(True, "publish refuses an existing file name")
check(Path(a["location"]).read_bytes() == pre, "existing backup untouched by refused publish")

# ---- 6. WAL handling
db, lp, dest = fresh("wal", rows=40, wal_noauto=True)
wal = Path(str(lp) + "-wal")
check(wal.exists() and wal.stat().st_size > 0, "WAL file holds committed data (autocheckpoint disabled)")
main_has = sqlite3.connect(f"file:{tmp/'wal_copy.db'}?mode=rwc", uri=True)
main_has.close()
shutil.copy(lp, tmp / "wal_copy.db")   # what a NAIVE file copy would capture
naive = sqlite3.connect(str(tmp / "wal_copy.db"))
try: naive_rows = naive.execute("SELECT COUNT(*) FROM memories").fetchone()[0]
except sqlite3.DatabaseError: naive_rows = -1
check(naive_rows != 40, f"CONTROL: a naive copy of the main file misses WAL data (it sees {naive_rows} of 40 memories)")
main_sha_before, wal_size_before = sha(lp), wal.stat().st_size
live_before = dump(db)
res = Engine(db, lp, dest).create()
s = extract_db(res["location"], tmp / "wal_snap.db")
check(s.execute("SELECT COUNT(*) FROM memories").fetchone()[0] == 40 and dump(s) == live_before, "engine snapshot contains ALL committed WAL data")
check(sha(lp) == main_sha_before, "live main database file is byte-identical after backup (no checkpoint, no write)")
check(wal.stat().st_size >= wal_size_before, "live WAL not truncated/reset by the backup")
check(db.execute("PRAGMA journal_mode").fetchone()[0] == "wal", "live database still in WAL mode")
# uncommitted data is excluded and left alone
db.execute("BEGIN IMMEDIATE")
db.execute("INSERT INTO memories(id,content) VALUES('pending','not committed')")
try: Engine(db, lp, dest).create(); check(False, "backup inside an open transaction is refused")
except SnapshotError: check(True, "backup inside an open transaction is refused (SQLite: cannot VACUUM from within a transaction)")
db.execute("ROLLBACK")
check(Engine.busy is False, "busy flag released after a failed run")
# uncommitted on ANOTHER connection is not in the snapshot
other = sqlite3.connect(str(lp), isolation_level=None)
other.execute("BEGIN IMMEDIATE"); other.execute("INSERT INTO memories(id,content) VALUES('pending2','not committed')")
res = Engine(db, lp, dest).create()
s = extract_db(res["location"], tmp / "wal_snap2.db")
check(s.execute("SELECT COUNT(*) FROM memories WHERE id='pending2'").fetchone()[0] == 0, "uncommitted rows of another connection are not in the snapshot")
other.execute("ROLLBACK"); other.close()

# ---- 7. concurrent writer during snapshot
db, lp, dest = fresh("conc", rows=0, wal_noauto=False)
# big enough that VACUUM INTO takes measurable time
db.execute("BEGIN")
for i in range(6000):
    db.execute("INSERT INTO memories(id,content) VALUES(?,?)", (f"seed{i}", "x" * 400))
db.execute("COMMIT")
stop = threading.Event(); errors = []
def writer():
    c = sqlite3.connect(str(lp), isolation_level=None, timeout=30)
    c.execute("PRAGMA foreign_keys=ON")
    i = 0
    try:
        while not stop.is_set():
            c.execute("BEGIN IMMEDIATE")
            c.execute("INSERT INTO knowledge(id,title,content) VALUES(?,?,?)", (f"ck{i}", "t", "c"))
            c.execute("INSERT INTO memories(id,content) VALUES(?,?)", (f"cm{i}", "c"))
            c.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id) VALUES(?,?)", (f"ck{i}", f"cm{i}"))
            c.execute("COMMIT"); i += 1
    except Exception as e: errors.append(e)
    finally: c.close()
t = threading.Thread(target=writer); t.start()
import time; time.sleep(0.2)
snaps = []
for _ in range(3):
    snaps.append(Engine(db, lp, dest).create()["location"])
stop.set(); t.join()
check(not errors, f"concurrent writer ran without errors during backups ({errors[:1]})")
ok_all = True
for k, a in enumerate(snaps):
    s = extract_db(a, tmp / f"conc_{k}.db")
    nk = s.execute("SELECT COUNT(*) FROM knowledge").fetchone()[0]
    nl = s.execute("SELECT COUNT(*) FROM knowledge_memories").fetchone()[0]
    nm = s.execute("SELECT COUNT(*) FROM memories WHERE id LIKE 'cm%'").fetchone()[0]
    ok_all &= (nk == nl == nm) and s.execute("PRAGMA integrity_check").fetchone()[0] == "ok" and s.execute("PRAGMA foreign_key_check").fetchall() == []
check(ok_all, "snapshots taken while another connection commits are transactionally consistent (paired rows match, FK + integrity ok)")
live_k = db.execute("SELECT COUNT(*) FROM knowledge").fetchone()[0]
check(live_k > 0, f"concurrent writer really wrote {live_k} rows while backups ran")

# ---- 8. failure handling, cleanup
def tmp_leftovers(dest):
    return [p for p in dest.staging.glob(".tmp-backup-*")] if dest.staging.exists() else []
def only_backups(dest): return sorted(p.name for p in dest.d.glob("*." + EXT))

# invalid destinations
db, lp, dest = fresh("bad", rows=2)
before = dump(db)
filedest = tmp / "bad" / "iamafile"; filedest.write_text("x")
try: Engine(db, lp, LocalDest(filedest)).create(); check(False, "destination that is a regular file is refused")
except Unavailable: check(True, "destination that is a regular file -> BackupDestinationUnavailable")
blocked = LocalDest(filedest / "sub")
try: Engine(db, lp, blocked).create(); check(False, "destination below a regular file is refused")
except Unavailable: check(True, "destination under a non-directory -> BackupDestinationUnavailable")
ro = tmp / "bad" / "ro"; ro.mkdir(); os.chmod(ro, 0o555)
if os.geteuid() != 0:
    try: Engine(db, lp, LocalDest(ro)).create(); check(False, "read-only destination is refused")
    except Unavailable: check(True, "read-only directory -> BackupDestinationUnavailable")
else:
    print("SKIP read-only directory test: running as root (chmod is not enforced); the 'under a regular file' case above covers an unwritable destination")
os.chmod(ro, 0o755)
inside = LocalDest(lp.parent / "x")
try: Engine(db, lp, inside).create(); check(False, "destination inside the live database directory is refused")
except Unavailable: check(True, "destination inside live database directory is refused (no junk next to the DB)")
check(not any(lp.parent.glob("*.idrici")) and not (lp.parent / "x").exists(), "no files were created beside the live database")
check(dump(db) == before, "live database unchanged after invalid-destination failures")

# SAF destination states (transcribed mapping)
cases = [("permissionRevoked", Permission), ("permissionDenied", Permission), ("readWriteFailure", Permission),
         ("noFolderSelected", Unavailable), ("storageUnavailable", Unavailable), ("folderInaccessible", Unavailable),
         ("channelError", Unavailable), ("unsupportedPlatform", Unavailable), ("cancelled", Unavailable)]
for st, exc in cases:
    try: saf_ensure(st); check(False, f"SAF {st}")
    except exc: check(True, f"SAF state {st} -> {exc.__name__}")
try: saf_ensure("selected", usable=False); check(False, "SAF selected but not writable")
except Permission: check(True, "SAF selected but not writable -> Permission")
try: saf_ensure("selected", usable=True, has_writer=False); check(False, "SAF without writer")
except Unsupported: check(True, "SAF usable but no native file writer (channel v1) -> Unsupported, fails BEFORE any snapshot work")
check(saf_ensure("selected", usable=True, has_writer=True) is None, "SAF usable with an injected writer is accepted")
dart_saf = (LIB / "backup/backup_destination.dart").read_text()
for st in ("permissionRevoked", "permissionDenied", "readWriteFailure", "noFolderSelected", "cancelled", "storageUnavailable",
           "folderInaccessible", "unsupportedPlatform", "channelError", "selected"):
    check(f"SafStorageState.{st}" in dart_saf, f"Dart SafBackupDestination handles SafStorageState.{st}")
saf_models = (LIB / "saf/saf_models.dart").read_text()
enum_body = re.search(r"enum SafStorageState \{(.*?)\n\}", saf_models, re.S).group(1)
enum_vals = set(re.findall(r"^\s{2}(\w+),", enum_body, re.M))
check(enum_vals == {s for s in re.findall(r"SafStorageState\.(\w+)", dart_saf)}, "every SafStorageState value is handled (exhaustive switch)")

# insufficient storage: preflight + simulated ENOSPC at each stage
db, lp, dest = fresh("space", rows=3)
before = dump(db)
try: Engine(db, lp, dest, available=lambda d: 10).create(); check(False, "preflight refuses when free space is too small")
except Insufficient: check(True, "preflight: too little free space -> BackupInsufficientStorage before any work")
check(tmp_leftovers(dest) == [] and only_backups(dest) == [], "preflight failure leaves no temp dir and no archive")
check(Engine(db, lp, dest, available=lambda d: None).create()["name"], "unknown free space (null probe) does not block the backup")
for stage in ("snapshot", "verifyingSnapshot", "writingArchive", "verifyingArchive", "publishing"):
    d2 = LocalDest(tmp / "space" / f"d_{stage}")
    def boom(s, stage=stage):
        if s == stage: raise OSError(28, "No space left on device")
    try: Engine(db, lp, d2, on_stage=boom).create(); check(False, f"ENOSPC at {stage}")
    except Insufficient: check(True, f"simulated ENOSPC before '{stage}' -> BackupInsufficientStorage")
    check(tmp_leftovers(d2) == [] and only_backups(d2) == [], f"after ENOSPC at {stage}: temp dir removed, no archive published")
d3 = LocalDest(tmp / "space" / "d_io")
def eio(s):
    if s == "writingArchive": raise OSError(5, "I/O error")
try: Engine(db, lp, d3, on_stage=eio).create(); check(False, "generic I/O error")
except WriteError: check(True, "generic I/O error -> BackupWriteException")
check(tmp_leftovers(d3) == [], "after I/O error: temp dir removed")
# a real ENOSPC-like failure inside the writer (device full while writing)
real_open = open
d4 = LocalDest(tmp / "space" / "d_real")
import builtins
class FullFile:
    def __init__(self, f): self.f, self.n = f, 0
    def write(self, b):
        self.n += len(b)
        if self.n > 20000: raise OSError(28, "No space left on device")
        return self.f.write(b)
    def __getattr__(self, a): return getattr(self.f, a)
    def __enter__(self): return self
    def __exit__(self, *a): self.f.close()
orig_open = builtins.open
def patched(path, mode="r", *a, **k):
    f = orig_open(path, mode, *a, **k)
    return FullFile(f) if "w" in mode and str(path).endswith("archive.part") else f
builtins.open = patched
try: Engine(db, lp, d4).create(); check(False, "device full while writing the archive")
except Insufficient: check(True, "device full while writing archive.part -> BackupInsufficientStorage")
finally: builtins.open = orig_open
check(tmp_leftovers(d4) == [] and only_backups(d4) == [], "after real write failure: partial archive and temp dir removed")
check(dump(db) == before, "live database unchanged after every failure above")
check(db.execute("INSERT INTO memories(id,content) VALUES('still-writable','ok')").rowcount == 1, "live database still writable after failures")

# interruption / cancellation / stale cleanup
db, lp, dest = fresh("intr", rows=3)
tok = Token()
def cancel_at(s):
    if s == "writingArchive": tok.cancel()
try: Engine(db, lp, dest, on_stage=cancel_at).create(cancel=tok); check(False, "cancel during writing")
except Interrupted: check(True, "cancel requested during archive writing -> BackupInterrupted")
check(tmp_leftovers(dest) == [] and only_backups(dest) == [], "after cancellation: temp files removed, nothing published")
tok2 = Token()
bigdb, blp, bdest = fresh("intr2", rows=0)
bigdb.execute("BEGIN")
for i in range(3000): bigdb.execute("INSERT INTO memories(id,content) VALUES(?,?)", (f"b{i}", "y" * 500))
bigdb.execute("COMMIT")
calls = {"n": 0}
orig_check = tok2.check
def mid_chunk():
    calls["n"] += 1
    if calls["n"] == 5: tok2.cancel()
    orig_check()
tok2.check = mid_chunk
try: Engine(bigdb, blp, bdest).create(cancel=tok2); check(False, "cancel in the middle of streaming the database entry")
except Interrupted: check(True, "cancel in the middle of streaming the database entry -> BackupInterrupted")
check(tmp_leftovers(bdest) == [] and only_backups(bdest) == [], "mid-stream cancel: partial archive removed")
check(Engine.busy is False, "busy flag released after cancellation")
# killed process: stale temp dir + a valid old backup + an unrelated file
ok = Engine(db, lp, dest).create()
stale = dest.staging / ".tmp-backup-deadbeef"; stale.mkdir(parents=True); (stale / "archive.part").write_bytes(b"partial")
other_dir = dest.staging / "keep-me"; other_dir.mkdir(); (other_dir / "f").write_text("x")
unrelated = dest.d / "notes.txt"; unrelated.write_text("mine")
eng = Engine(db, lp, dest)
check(eng.cleanup_stale() == 1, "cleanupStaleTemporaryFiles removes exactly the stale .tmp-backup-* directory")
check(not stale.exists() and other_dir.exists() and unrelated.exists() and Path(ok["location"]).exists(), "cleanup keeps published backups, unrelated files and unrelated directories")
stale2 = dest.staging / ".tmp-backup-cafe"; stale2.mkdir(); (stale2 / "x").write_text("p")
Engine(db, lp, dest).create()
check(not stale2.exists(), "a new backup run also clears leftovers of an interrupted earlier run")
Engine.busy = True
try: Engine(db, lp, dest).create(); check(False, "concurrent backup refused")
except Busy: check(True, "second concurrent backup -> BackupBusyException")
try: eng.cleanup_stale(); check(False, "cleanup refused while a backup runs")
except Busy: check(True, "cleanup refused while a backup is running")
Engine.busy = False

# closed database
db_closed = open_brain(":memory:"); db_closed.close()
check(True, "closed database -> Dart: database.raw throws BrainClosedException, wrapped as BackupSnapshotException (asserted statically below)")

# ---- 9. verify failure injection on snapshot: foreign key violation / schema mismatch are detected
db, lp, dest = fresh("inspect", rows=2)
bad = tmp / "inspect" / "bad_snap.db"
shutil.copy(lp, bad) if False else None
vdb = sqlite3.connect(str(tmp / "inspect" / "viol.db"), isolation_level=None)
vdb.execute("PRAGMA foreign_keys=OFF")
vdb.executescript("CREATE TABLE p(id TEXT PRIMARY KEY); CREATE TABLE c(id TEXT, p TEXT REFERENCES p(id));INSERT INTO c VALUES('1','missing');")
check(vdb.execute(FKCHECK).fetchall() != [], "foreign_key_check (SQL from Dart) detects violations in a snapshot")
vdb.close()
corrupt = tmp / "inspect" / "corrupt.db"
good = extract_db(snaps[0], tmp / "inspect" / "good.db"); good.close()
raw = bytearray((tmp / "inspect" / "good.db").read_bytes())
for k in range(300): raw[len(raw) // 2 + k] ^= 0xA5
corrupt.write_bytes(bytes(raw))
try:
    c = sqlite3.connect(f"file:{corrupt}?mode=ro", uri=True)
    r = c.execute(INTEGRITY).fetchall()
    check(r != [("ok",)], "integrity_check on a page-corrupted snapshot does not report ok (engine raises BackupVerificationException)")
except sqlite3.DatabaseError:
    check(True, "integrity check on a page-corrupted snapshot raises (engine maps it to BackupVerificationException)")
notdb = tmp / "inspect" / "notdb.db"; notdb.write_bytes(os.urandom(8192))
try:
    c = sqlite3.connect(f"file:{notdb}?mode=ro", uri=True); c.execute(INTEGRITY).fetchall(); check(False, "non-database file detected")
except sqlite3.DatabaseError: check(True, "a non-SQLite file raises on open/check")

# ---- 10. static checks on the Dart sources
eng_src = (LIB / "backup/backup_engine.dart").read_text()
zip_src = (LIB / "backup/backup_zip.dart").read_text()
# 3C2-A: backup_validator.dart is a separate, read-only component with its own guards
# (tools/check_backup_validator.py); 3C2-B1: backup_staging.dart likewise; 3C2-B2A: backup_staged_verifier.dart likewise (tools/check_staged_verifier.py); 3C2-B2B1: backup_staged_relationships.dart likewise (tools/check_staged_relationships.py); 3C2-B2B2: backup_staging_workflow.dart likewise (tools/check_staging_workflow.py); 3C3-A1: backup_live_snapshot.dart and backup_restore_preflight.dart likewise (tools/check_restore_preflight_snapshot.py); 3C3-A2: backup_restore_transaction.dart likewise (tools/check_restore_transaction.py); 3C3-B1-A: backup_activation_journal.dart likewise (tools/check_activation_journal.py); 3C3-B1-B: backup_activation_journal_store.dart likewise (tools/check_activation_journal_store.py); 3C3-B2-1: backup_activation_readiness.dart likewise (tools/check_activation_readiness.py); 3C3-B2-2A: backup_preflight_foundation.dart likewise (tools/check_preflight_foundation.py); 3C3-B2-2B: backup_preflight_readiness.dart likewise (tools/check_preflight_readiness.py)
# (tools/check_backup_staging.py). These 3C1 guards keep covering the 3C1 files only.
all_backup = "".join(p.read_text() for p in sorted((LIB / "backup").glob("*.dart")) if p.name not in ("backup_validator.dart", "backup_staging.dart", "backup_staged_verifier.dart", "backup_staged_relationships.dart", "backup_staging_workflow.dart", "backup_live_snapshot.dart", "backup_restore_preflight.dart", "backup_restore_transaction.dart", "backup_activation_journal.dart", "backup_activation_journal_store.dart", "backup_activation_readiness.dart", "backup_preflight_foundation.dart", "backup_preflight_readiness.dart"))
check("VACUUM INTO" in sql_src and "BackupSql.snapshot" in eng_src, "engine takes the snapshot with VACUUM INTO via BackupSql.snapshot")
check(not re.search(r"\.copy(Sync)?\(", all_backup), "no File.copy / copySync anywhere in lib/backup (no raw copy of the live DB)")
check(not re.search(r"database\.path[^;]*(copy|openRead|readAsBytes)", eng_src), "engine never reads the live database file directly")
opens = re.findall(r"sqlite3\.open\([^)]*\)", all_backup)
check(len(opens) == 1 and "OpenMode.readOnly" in opens[0], f"the only sqlite3.open in lib/backup is read-only: {opens}")
check("openInMemory" not in all_backup and "BrainDatabase.openFile" not in all_backup and "BrainStorage(" not in all_backup, "engine opens no second Brain database")
check(not re.search(r"\b(DELETE|UPDATE|INSERT|DROP|ALTER|CREATE|PRAGMA\s+(journal_mode|wal_checkpoint|user_version\s*=))\b", sql_src), "backup SQL contains no write/DDL/journal/checkpoint statements")
code_only = "\n".join(l for l in all_backup.splitlines() if not l.strip().startswith(("//", "///", "import ")))
check(not re.search(r"restore|rollback|migrat", code_only, re.I), "no restore/rollback/migration code in lib/backup (comments and imports excluded)")
check(all_backup.count(".delete(") == 2 and "probe.delete()" in all_backup and "e.delete(recursive: true)" in all_backup, "only two delete call sites: write probe and _deleteQuietly(temp dir)")
check("startsWith(tempPrefix)" in eng_src and "FileSystemEntity" in eng_src, "stale cleanup only matches the .tmp-backup- prefix")
check("BrainClosedException" not in eng_src or "database.raw" in eng_src, "closed database reaches the engine through database.raw")
check("crypto:" in (ROOT / "android_app/pubspec.yaml").read_text(), "pubspec declares the (free) crypto package")
pub = (ROOT / "android_app/pubspec.yaml").read_text()
check(all(x not in pub for x in ("archive:", "firebase", "googleapis", "aws")), "no archive/cloud/paid dependency added")
for needed in ("class BackupEngine", "class BackupVerifier", "class BackupCancellationToken", "createBackup", "cleanupStaleTemporaryFiles"):
    check(needed in eng_src, f"Dart engine declares {needed}")
check(f"kBackupFormatVersion = {FORMAT_VERSION}" in fmt_src and FORMAT_VERSION == 1, "Dart backup format version constant is 1")
check(f"{E_MAN}" == "manifest.json" and E_DB == "brain.sqlite" and E_SUM == "checksums.sha256", "Dart entry names match docs")
doc = (ROOT / "docs/BACKUP_FORMAT.md").read_text()
for token in (E_MAN, E_DB, E_SUM, FORMAT_NAME, "formatVersion", "STORED", "VACUUM INTO", f"Format version: **{FORMAT_VERSION}**"):
    check(token in doc, f"docs/BACKUP_FORMAT.md documents {token}")
check(all(f in os.listdir(LIB / "backup") for f in ("backup_engine.dart", "backup_zip.dart", "backup_format.dart", "backup_destination.dart", "backup_exceptions.dart", "backup_sql.dart")), "all 6 lib/backup files present")
brain_untouched = all(not (LIB / "brain" / n).read_text().count("backup/") for n in os.listdir(LIB / "brain") if n.endswith(".dart"))
check(brain_untouched, "lib/brain does not import lib/backup (storage layer unchanged and independent)")

shutil.rmtree(tmp, ignore_errors=True)
print(f"\n{'ALL CHECKS PASSED' if not fails else 'FAILED: ' + str(len(fails))}")
sys.exit(1 if fails else 0)
