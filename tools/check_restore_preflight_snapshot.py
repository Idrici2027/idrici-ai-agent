#!/usr/bin/env python3
"""Part 3C3-A1 — verification of the restore PREFLIGHT and the LIVE DATABASE SAFETY SNAPSHOT
against REAL files and REAL SQLite (WAL mode).

What this is:
  * Constants / enums are EXTRACTED from
      android_app/lib/backup/backup_live_snapshot.dart
      android_app/lib/backup/backup_restore_preflight.dart
  * `SnapEngine` and `preflight_run` below are TRANSCRIPTIONS of those Dart files (same steps, same order, same codes).
  * Staging sessions come from the EXISTING transcriptions (3C2 workflow/engine/verifiers), loaded, not recopied.
  * The live database is a real WAL-mode SQLite file held open by a live connection with auto-checkpoint disabled,
    so committed rows sit ONLY in the -wal file (the case a raw file copy gets wrong).
  * Fault injection (corrupting a file between two steps) stands in for disk faults, as in earlier tools.
What this is NOT: it does not compile or run the Dart code (no Dart/Flutter SDK available).
Usage: python3 tools/check_restore_preflight_snapshot.py
"""
import contextlib, hashlib, io, json, os, re, shutil, sqlite3, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond: fails.append(msg)

def load(tool, marker):
    src = (ROOT / "tools" / tool).read_text()
    ns = {"__file__": str(ROOT / "tools" / tool), "__name__": "loaded_" + tool}
    with contextlib.redirect_stdout(io.StringIO()):
        exec(compile(src.split(marker)[0], tool + "(lib)", "exec"), ns)
    return ns

WF = load("check_staging_workflow.py", "\n# ============================================================ 1. contract\n")
new_env, archive, tree_state, staged_dirs, DBFILE, SESSION, RESULT_FILE = (WF[k] for k in ("new_env", "archive", "tree_state", "staged_dirs", "DBFILE", "SESSION", "RESULT_FILE"))
V, LATEST, REQUIRED, STAGED_P, ID_RE, Path_ = WF["V"], WF["LATEST"], WF["REQUIRED"], WF["STAGED_P"], WF["ID_RE"], Path
rel_verify = WF["rel_verify"]
TS = "2026-03-04T05:06:07.089Z"

# ---------------------------------------------------------------- extraction from the Dart sources
snap_src = (LIB / "backup/backup_live_snapshot.dart").read_text(); snap_code = re.sub(r"//.*", "", snap_src)
pre_src = (LIB / "backup/backup_restore_preflight.dart").read_text(); pre_code = re.sub(r"//.*", "", pre_src)
def const(src, name): return re.search(r"const String %s = '([^']+)'" % name, src).group(1)
def enum(code, name): return [c.strip() for c in re.search(r"enum %s \{([^}]*)\}" % name, code).group(1).split(",") if c.strip()]
SNAP_ROOT = const(snap_src, "kSnapshotRootDirectoryName"); TXN_P = const(snap_src, "kTransactionPrefix")
SNAP_FILE = const(snap_src, "kLiveSnapshotFileName"); PARTIAL = const(snap_src, "kLiveSnapshotPartialFileName"); META = const(snap_src, "kLiveSnapshotMetadataFileName")
FMT = int(re.search(r"kLiveSnapshotFormatVersion = (\d+)", snap_src).group(1))
SNAP_CODES = enum(snap_code, "LiveSnapshotCode"); PRE_CODES = enum(pre_code, "RestorePreflightCode")
MIN_SQLITE = [int(x) for x in re.search(r"kMinimumSqliteVersionForSnapshot = \[([^\]]*)\]", snap_src).group(1).split(",")]
ID_PAT = re.compile(re.search(r"RegExp\(r'(\^\[A-Za-z0-9_-\]\{1,64\}\$)'\)", snap_src).group(1))

class SFail(Exception):
    def __init__(self, code, msg=""): self.code, self.msg = code, msg

# ============================================================ LIVE DATABASE (real WAL SQLite)
class Live:
    """Stands in for BrainDatabase: open flag, path (None = in-memory), one shared connection."""
    def __init__(self, path):
        self.path = None if path is None else str(path); self.is_open = True
        self.con = sqlite3.connect(":memory:" if path is None else self.path, isolation_level=None, check_same_thread=False)
        if path is not None:
            self.con.execute("PRAGMA journal_mode=WAL"); self.con.execute("PRAGMA synchronous=NORMAL"); self.con.execute("PRAGMA busy_timeout=5000")
            self.con.execute("PRAGMA foreign_keys=ON"); self.con.execute("PRAGMA wal_autocheckpoint=0")   # keep committed data ONLY in the -wal
    def version(self): return self.con.execute("PRAGMA user_version").fetchone()[0]
    def close(self): self.is_open = False; self.con.close()

def live_rows(path):
    c = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try: return sorted(c.execute("SELECT id, content FROM memories").fetchall())
    finally: c.close()

# ============================================================ SNAPSHOT ENGINE (transcription of backup_live_snapshot.dart)
def norm(p):
    s = os.path.abspath(str(p))
    while len(s) > 1 and s.endswith(os.sep): s = s[:-1]
    return s
def within(c, p): return c == p or c.startswith(p + os.sep)
def sha_of(p): return hashlib.sha256(Path(p).read_bytes()).hexdigest()

class SnapEngine:
    def __init__(self, root, live_dir, staging_root=None, make_dir=None, flags=(), sqlite_version=None, after_vacuum=None, after_publish=None, meta_fail=False):
        self.root, self.live_dir, self.staging_root = Path(root), Path(live_dir), (Path(staging_root) if staging_root else None)
        self.make_dir, self.flags, self.sqlite_version_override = make_dir, set(flags), sqlite_version
        self.after_vacuum, self.after_publish, self.meta_fail = after_vacuum, after_publish, meta_fail

    # ------- create
    def create(self, live, session_id=None):
        txn = None
        try:
            if session_id is not None and not ID_PAT.match(session_id) and "no_id_check" not in self.flags:
                raise SFail("invalidSessionId", "id")
            live_path = self._identify(live)
            if "no_root_guard" not in self.flags: self._guard(); self._guard_resolved()
            version = self._sqlite_version(live); schema = live.version()
            txn = self._make_dir()
            partial, final = txn / PARTIAL, txn / SNAP_FILE
            if "overwrite" not in self.flags and (os.path.lexists(partial) or os.path.lexists(final)):
                raise SFail("transactionCollision", "exists")
            try:
                if "raw_copy" in self.flags: shutil.copyfile(live_path, partial)      # MUTANT: copy of the main file only
                else: live.con.execute("VACUUM INTO ?", (str(partial),))
            except sqlite3.Error as e:
                m = str(e).lower()
                if "within a transaction" in m: raise SFail("liveDatabaseBusy", "busy")
                if "database is locked" in m or "busy" in m: raise SFail("liveDatabaseBusy", "busy")
                if "full" in m: raise SFail("insufficientStorage", "full")
                raise SFail("snapshotFailed", "failed")
            if self.after_vacuum: self.after_vacuum(partial)
            if "overwrite" not in self.flags and os.path.lexists(final): raise SFail("transactionCollision", "exists")
            os.replace(partial, final) if "overwrite" in self.flags else os.rename(partial, final)
            if self.after_publish: self.after_publish(final)
            self._verify_file(final, schema)
            size = final.stat().st_size; digest = sha_of(final)
            snap = dict(transactionId=txn.name[len(TXN_P):], transactionDirectory=str(txn), snapshotPath=str(final), metadataPath=str(txn / META),
                        sizeBytes=size, sha256=digest, schemaVersion=schema, sqliteVersion=version, createdAt=self._now(),
                        liveDatabaseFileName=Path(live_path).name, stagingSessionId=session_id)
            self._write_meta(snap)
            if "auto_delete" in self.flags: shutil.rmtree(txn)                        # MUTANT: delete a valid snapshot
            return dict(ok=True, snapshot=snap, code=None, cleaned=False)
        except SFail as f:
            return dict(ok=False, snapshot=None, code=f.code, message=f.msg, cleaned=self._discard_failed(txn))
        except Exception:
            return dict(ok=False, snapshot=None, code="internalError", message="x", cleaned=self._discard_failed(txn))

    _clock = [0]
    def _now(self):
        SnapEngine._clock[0] += 1; return f"2026-11-20T10:00:{SnapEngine._clock[0]:02d}.000Z"

    def _identify(self, live):
        if not live.is_open: raise SFail("liveDatabaseUnavailable", "closed")
        if live.path is None: raise SFail("liveDatabaseUnavailable", "in-memory")
        if norm(Path(live.path).parent) != norm(self.live_dir) or not (os.path.isfile(live.path) and not os.path.islink(live.path)):
            raise SFail("unsafeSnapshotLocation", "unexpected live location")
        return live.path

    def _sqlite_version(self, live):
        v = self.sqlite_version_override or live.con.execute("SELECT sqlite_version()").fetchone()[0]
        parts = [int(p) if p.isdigit() else 0 for p in v.split(".")]
        while len(parts) < 3: parts.append(0)
        for i in range(3):
            if parts[i] > MIN_SQLITE[i]: return v
            if parts[i] < MIN_SQLITE[i]: raise SFail("unsupportedSqliteVersion", "old")
        return v

    def _guard(self):
        r = norm(self.root)
        for p in [norm(self.live_dir)] + ([norm(self.staging_root)] if self.staging_root else []):
            if within(r, p) or within(p, r): raise SFail("unsafeSnapshotLocation", "root overlaps protected dir")

    def _guard_resolved(self):
        if not self.root.exists(): return
        r = norm(os.path.realpath(self.root))
        for c in [self.live_dir] + ([self.staging_root] if self.staging_root else []):
            if not Path(c).exists(): continue
            p = norm(os.path.realpath(c))
            if within(r, p) or within(p, r): raise SFail("unsafeSnapshotLocation", "resolved root overlaps")

    def _make_dir(self):
        try:
            self.root.mkdir(parents=True, exist_ok=True)
            d = Path(self.make_dir(self.root)) if self.make_dir else Path(tempfile.mkdtemp(prefix=TXN_P, dir=self.root))
        except OSError: raise SFail("snapshotUnavailable", "cannot create")
        name = d.name; ident = name[len(TXN_P):] if name.startswith(TXN_P) else ""
        if "no_dir_check" not in self.flags and (norm(d.parent) != norm(self.root) or not ID_PAT.match(ident) or os.path.islink(d) or not d.is_dir()):
            raise SFail("unsafeSnapshotLocation", "not a direct child")
        if "overwrite" not in self.flags and any(d.iterdir()): raise SFail("transactionCollision", "not empty")
        return d

    def _verify_file(self, path, expected):
        try:
            with open(path, "rb") as f: h = f.read(100)
        except OSError: raise SFail("snapshotUnreadable", "read")
        if len(h) < 100 or h[:16] != b"SQLite format 3\x00": raise SFail("snapshotIntegrityFailed", "magic")
        if h[18] != 1 or h[19] != 1: raise SFail("snapshotIntegrityFailed", "wal/non-single-file")
        try: db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
        except sqlite3.Error: raise SFail("snapshotUnreadable", "open")
        try:
            try:
                if "no_integrity" not in self.flags:
                    rows = db.execute("PRAGMA integrity_check").fetchall()
                    if len(rows) != 1 or rows[0][0] != "ok": raise SFail("snapshotIntegrityFailed", "integrity")
                if db.execute("PRAGMA user_version").fetchone()[0] != expected: raise SFail("snapshotSchemaMismatch", "version")
                req = REQUIRED.get(expected)
                if req is not None:
                    names = {n for (n,) in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
                    if sorted(t for t in req if t not in names): raise SFail("snapshotSchemaMismatch", "tables")
            except sqlite3.Error: raise SFail("snapshotUnreadable", "inspect")
        finally: db.close()

    def _write_meta(self, s):
        target = Path(s["metadataPath"]); tmp = Path(str(target) + ".tmp")
        try:
            if self.meta_fail: raise OSError("injected")
            tmp.write_text(json.dumps(to_json(s))); os.rename(tmp, target)
        except OSError:
            if tmp.exists(): tmp.unlink()
            raise SFail("metadataWriteFailed", "meta")

    def _discard_failed(self, txn):
        if txn is None: return False
        try:
            if not txn.name.startswith(TXN_P) or norm(txn.parent) != norm(self.root) or os.path.islink(txn) or not txn.is_dir(): return False
            shutil.rmtree(txn); return True
        except Exception: return False

    # ------- find / list / verify
    def find(self, tid):
        if not ID_PAT.match(tid): return None
        try:
            d = self.root / (TXN_P + tid)
            if os.path.islink(d) or not d.is_dir(): return None
            m = d / META
            if os.path.islink(m) or not m.is_file(): return None
            s = from_json(json.loads(m.read_text()), d)
            if s is None or s["transactionId"] != tid: return None
            f = Path(s["snapshotPath"])
            if os.path.islink(f) or not f.is_file() or f.stat().st_size != s["sizeBytes"]: return None
            return s
        except Exception: return None

    def list(self):
        out = []
        if not self.root.exists(): return out
        for e in self.root.iterdir():
            if e.is_dir() and not os.path.islink(e) and e.name.startswith(TXN_P):
                s = self.find(e.name[len(TXN_P):])
                if s: out.append(s)
        return sorted(out, key=lambda s: s["createdAt"])

    def verify(self, s):
        try:
            if not ID_PAT.match(s["transactionId"]): return ("invalidTransactionId",)
            d = self.root / (TXN_P + s["transactionId"])
            if norm(s["transactionDirectory"]) != norm(d) or s["snapshotPath"] != str(d / SNAP_FILE): return ("unsafeSnapshotLocation",)
            if os.path.islink(d) or not d.is_dir(): return ("snapshotNotFound",)
            p = Path(s["snapshotPath"])
            if not os.path.lexists(p): return ("snapshotNotFound",)
            if os.path.islink(p) or not p.is_file(): return ("snapshotUnreadable",)
            if p.stat().st_size != s["sizeBytes"]: return ("snapshotModified",)
            if sha_of(p) != s["sha256"]: return ("snapshotModified",)
            try: self._verify_file(p, s["schemaVersion"])
            except SFail as f: return (f.code,)
            return (None,)
        except Exception: return ("internalError",)

def to_json(s):
    return {"snapshotFormatVersion": FMT, "transactionId": s["transactionId"], "snapshotFile": SNAP_FILE, "sizeBytes": s["sizeBytes"], "sha256": s["sha256"],
            "schemaVersion": s["schemaVersion"], "sqliteVersion": s["sqliteVersion"], "createdAt": s["createdAt"], "liveDatabaseFileName": s["liveDatabaseFileName"],
            "stagingSessionId": s["stagingSessionId"], "integrityCheck": "ok", "verified": True, "activated": False}
def from_json(j, d):
    try:
        if not isinstance(j, dict): return None
        if j.get("snapshotFormatVersion") != FMT or j.get("snapshotFile") != SNAP_FILE or j.get("integrityCheck") != "ok" or j.get("verified") is not True or j.get("activated") is not False: return None
        tid = j["transactionId"]; d = Path(d)
        if not ID_PAT.match(tid) or d.name != TXN_P + tid: return None
        if not re.fullmatch(r"[0-9a-f]{64}", j["sha256"]) or j["sizeBytes"] < 0 or j["schemaVersion"] < 0: return None
        sid = j.get("stagingSessionId")
        if sid is not None and (not isinstance(sid, str) or not ID_PAT.match(sid)): return None
        return dict(transactionId=tid, transactionDirectory=str(d), snapshotPath=str(d / SNAP_FILE), metadataPath=str(d / META), sizeBytes=j["sizeBytes"], sha256=j["sha256"],
                    schemaVersion=j["schemaVersion"], sqliteVersion=j["sqliteVersion"], createdAt=j["createdAt"], liveDatabaseFileName=j["liveDatabaseFileName"], stagingSessionId=sid)
    except Exception: return None

# ============================================================ PREFLIGHT (transcription of backup_restore_preflight.dart)
class Storage:
    """BrainStorage stand-in: status (initialized, path) and database (the live connection)."""
    def __init__(self, live, initialized=True, path=None, database_raises=False):
        self.live, self.initialized, self.path, self.database_raises = live, initialized, (path if path is not None else live.path), database_raises

def active_path(st):
    if not st.initialized or st.path is None: return ("activeDatabaseUnavailable", None)
    if st.database_raises: return ("activeDatabaseUnavailable", None)
    db = st.live
    if not db.is_open or db.path is None or db.path != st.path: return ("activeDatabaseUnavailable", None)
    if not (os.path.isfile(st.path) and not os.path.islink(st.path)): return ("activeDatabaseUnavailable", None)
    return (None, st.path)

def preflight_run(wf, st, sid, flags=()):
    flags = set(flags)
    def rej(code, **kw): return dict(ready=False, code=code, staged=None, sessionId=sid if ID_PAT.match(sid) else None, activated=False, **kw)
    try:
        if not ID_PAT.match(sid) and "no_id_check" not in flags: return rej("invalidSessionId")
        insp = wf.inspect(sid)
        if insp is None: return rej("sessionNotFound")
        staged = insp["staged"]; rec = insp["recordedSuccess"]
        root = norm(wf.engine.root); d = root + os.sep + STAGED_P + sid
        if staged["sessionId"] != sid: return rej("sessionMismatch")
        if norm(staged["sessionDirectory"]) != d or staged["databasePath"] != staged["sessionDirectory"] + os.sep + DBFILE: return rej("unsafeSessionLocation")
        if os.path.islink(staged["sessionDirectory"]) or not os.path.isdir(staged["sessionDirectory"]) or os.path.islink(staged["databasePath"]) or not os.path.isfile(staged["databasePath"]):
            return rej("unsafeSessionLocation")
        if norm(os.path.realpath(staged["sessionDirectory"])) != norm(os.path.realpath(root) + os.sep + STAGED_P + sid): return rej("unsafeSessionLocation")
        if "trust_record" in flags:
            if rec is not True: return rej("stagingResultNotSuccessful")
            report = dict(version=staged["sourceSchemaVersion"], sha=staged["databaseSha256"])       # MUTANT: believes the record
        else:
            if not insp["verified"]: return rej("stagedVerificationFailed", freshlyVerified=False, verificationCodes=[c for c, _ in insp["verification"]["failures"]])
            report = insp["verification"]["report"]
            if rec is not True: return rej("stagingResultNotSuccessful", freshlyVerified=True)
        if report["version"] not in REQUIRED or report["version"] != staged["sourceSchemaVersion"] or report["sha"] != staged["databaseSha256"]: return rej("unsupportedSchemaVersion")
        try:
            with open(staged["databasePath"], "rb") as f:
                if len(f.read(16)) != 16: return rej("stagedDatabaseUnreadable")
        except OSError: return rej("stagedDatabaseUnreadable")
        c, before = active_path(st)
        if c: return rej(c)
        if within(norm(before), root) or norm(before) == norm(staged["databasePath"]): return rej("activeDatabaseUnsafe")
        c2, after = active_path(st)
        if after != before: return rej("activeDatabaseUnavailable")
        return dict(ready=True, code=None, staged=staged, sessionId=sid, schemaVersion=report["version"], databaseSha256=staged["databaseSha256"],
                    databaseSizeBytes=staged["databaseSizeBytes"], activeDatabasePath=before, freshlyVerified="trust_record" not in flags, recordedSuccess=rec, activated=False)
    except Exception:
        return rej("internalError")

# ============================================================ fixtures
def env():
    """Staging env (3C2 transcriptions) + a REAL WAL live database with WAL-only rows."""
    base, live_dir, st_root, eng, wf, calls = new_env()
    live = Live(live_dir / "idrici_brain.db")
    for i in range(5): live.con.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES(?,?,?,?)", (f"wal{i}", f"WAL-ONLY-SECRET-{i}", TS, TS))
    snaps = base / SNAP_ROOT
    return dict(base=base, live_dir=live_dir, st_root=st_root, eng=eng, wf=wf, live=live, snaps=snaps,
                snap=lambda **kw: SnapEngine(snaps, live_dir, st_root, **kw), storage=Storage(live))

def stage(e, name="good.idrici"):
    r = e["wf"].stage(archive(e["base"], name=name))
    assert r["failedStep"] is None, r["failureCode"]
    return r["sessionId"]

def txns(root): return sorted(p.name for p in root.iterdir()) if root.exists() else []
def wal_has_data(live_path): return os.path.exists(live_path + "-wal") and os.path.getsize(live_path + "-wal") > 0

# ============================================================ 1. static contract
check(SNAP_ROOT == "brain_restore_transactions" and SNAP_ROOT not in ("brain", "brain_backups", "brain_restore_staging"), "snapshot root is its own directory, distinct from brain / brain_backups / brain_restore_staging")
check(TXN_P == "txn-" and SNAP_FILE == "live-snapshot.sqlite" and PARTIAL == SNAP_FILE + ".partial" and META == "live-snapshot.json", "constant transaction prefix and file names")
check(MIN_SQLITE == [3, 27, 0], "minimum SQLite for VACUUM INTO is 3.27.0")
check(ID_PAT.pattern == ID_RE.pattern == "^[A-Za-z0-9_-]{1,64}$", "id pattern identical to the staging workflow's")
for bad in ("../x", "a/b", "", "a\\b", "..", "a b", "x" * 65, "a\x00b", "txn-../x"): check(not ID_PAT.match(bad), f"id pattern rejects {bad!r}")
check(len(SNAP_CODES) == 17 and {"liveDatabaseBusy", "snapshotIntegrityFailed", "snapshotSchemaMismatch", "transactionCollision", "unsafeSnapshotLocation", "unsupportedSqliteVersion", "snapshotModified"} <= set(SNAP_CODES), f"Dart declares {len(SNAP_CODES)} snapshot codes")
check(len(PRE_CODES) == 12 and {"invalidSessionId", "stagedDeletionsNotApplied", "sessionNotFound", "stagedVerificationFailed", "stagingResultNotSuccessful", "activeDatabaseUnavailable", "activeDatabaseUnsafe"} <= set(PRE_CODES), f"Dart declares {len(PRE_CODES)} preflight codes")
check(set(to_json(dict(transactionId="a", sizeBytes=0, sha256="0" * 64, schemaVersion=2, sqliteVersion="3", createdAt="x", liveDatabaseFileName="f", stagingSessionId=None)).keys()) ==
      set(re.findall(r"^\s+'(\w+)':", re.search(r"toJson\(\) => \{(.*?)\};", snap_src, re.S).group(1), re.M)), "transcribed metadata keys == Dart metadata keys")
sql_src = (LIB / "backup/backup_sql.dart").read_text()
check("static const String snapshot = 'VACUUM INTO ?';" in sql_src and "BackupSql.snapshot" in snap_code and snap_code.count("BackupSql.snapshot") == 1, "snapshot uses the 3C1 statement BackupSql.snapshot (VACUUM INTO ?) exactly once")
check(not re.search(r"\.copy(Sync)?\(|copyFile|writeAsBytes\(|\.openWrite\(", snap_code), "no raw copy of any database file, no byte writes of database content")
check(not re.search(r"wal_checkpoint|journal_mode|synchronous|\bATTACH\b|PRAGMA\s+\w+\s*=|user_version\s*=|\bINSERT\b|\bUPDATE\b|\bDELETE\b|\bDROP\b|\bCREATE\b", snap_code), "snapshot engine never changes live settings: no checkpoint, journal-mode change, ATTACH or write SQL")
check(not re.search(r"\.close\(\)|\.dispose\(\)", snap_code.replace("db.dispose();", "").replace("raf.closeSync();", "")) and "live.close" not in snap_code and "reopen" not in snap_code, "live connection is never closed or reopened")
check(snap_code.count("sqlite3.open(") == 1 and "OpenMode.readOnly" in snap_code, "the only sqlite3.open is the read-only verification of the snapshot file")
check(len(re.findall(r"\.delete\(", snap_code)) == 2 and "transaction.delete(recursive: true)" in snap_code and "tmp.delete()" in snap_code, "only deletes: the failed call's own transaction directory and a temp metadata file (no API deletes a valid snapshot)")
check(not re.search(r"Future<[^>]*>\s+(delete|remove|cleanup|discard)\w*\(", snap_code.replace("_discardFailed", "")) , "no public delete/cleanup API for snapshots")
check(not re.search(r"\b(activate|replaceDatabase|switchTo|rollback|reopen)\w*\(", snap_code, re.I), "no activation, replacement, connection switch or rollback in the snapshot engine")
check(not re.search(r"\bprint\(|debugPrint|\blog\(", snap_code + pre_code), "no logging in either file")
check("BrainStorage" not in snap_code and "BrainStorage" in pre_code and not re.search(r"\.(close|reopen|initialize)\(", pre_code.replace("closeSync", "")), "preflight only READS BrainStorage (no close/reopen/initialize); snapshot engine imports only BrainDatabase")
check(not re.search(r"sqlite3|\.execute\(|\.select\(|\.delete\(|writeAs|rename\(|createTemp|\.create\(|copy", pre_code), "preflight opens no database, executes no SQL and writes/deletes/renames/creates nothing")
check(pre_code.count("workflow.inspectSession(") == 1 and "recordedSuccess != true" in pre_code and "isVerified" in pre_code, "preflight re-verifies from disk through inspectSession and requires the record too")
check("bool get activated => false" in pre_code and "bool get activated => false" in snap_code, "preflight result and snapshot always report activated == false")
for src, nm in ((snap_src, "snapshot"), (pre_src, "preflight")):
    imports = re.findall(r"^import '([^']+)'", src, re.M)
    for i in imports:
        if i.startswith(("backup_", "../")): check((LIB / "backup" / i).resolve().exists(), f"{nm}: import '{i}' resolves")
    c = re.sub(r"//.*", "", src); check(c.count("{") == c.count("}") and c.count("(") == c.count(")") and c.count("[") == c.count("]"), f"{nm}: braces, parentheses and brackets balanced")
for nm, rx in (("backup_live_snapshot_test.dart", 18), ("backup_restore_preflight_test.dart", 16)):
    t = (ROOT / "android_app/test/backup" / nm).read_text(); n = len(re.findall(r"^  test\(", t, re.M))
    check(n >= rx, f"Dart test file {nm} declares {n} tests (written, not executed)")

# ============================================================ 2. snapshot creation, WAL consistency
e = env(); live = e["live"]; lp = live.path
check(wal_has_data(lp) and sqlite3.connect(f"file:{lp}?mode=ro&immutable=1", uri=True).execute("SELECT COUNT(*) FROM memories WHERE id LIKE 'wal%'").fetchone()[0] == 0, "fixture: 5 committed rows exist ONLY in the -wal file (main file does not hold them)")
before_main = (sha_of(lp), os.stat(lp).st_mtime_ns); before_wal = (sha_of(lp + "-wal"), os.path.getsize(lp + "-wal"))
before_rows = live_rows(lp); before_list = sorted(os.listdir(e["live_dir"]))
eng = e["snap"](); r = eng.create(live, session_id="Abc_123-x")
check(r["ok"] and r["code"] is None, f"snapshot succeeds ({r['code']})")
s = r["snapshot"]; sp = Path(s["snapshotPath"]); td = Path(s["transactionDirectory"])
check(td.parent == e["snaps"] and td.name.startswith(TXN_P) and td.name == TXN_P + s["transactionId"], "snapshot lives in <root>/txn-<id>/")
check(sorted(p.name for p in td.iterdir()) == sorted([SNAP_FILE, META]) and not (td / PARTIAL).exists() and not (td / (META + ".tmp")).exists(), "transaction directory holds exactly the snapshot and its record (no .partial, no temp, no -wal/-shm)")
snap_rows = live_rows(str(sp))
check(snap_rows == before_rows and len([x for x in snap_rows if x[0].startswith("wal")]) == 5, "WAL CONSISTENCY: the snapshot contains the committed rows that existed only in the -wal file")
sc = sqlite3.connect(f"file:{sp}?mode=ro", uri=True)
check(sc.execute("PRAGMA integrity_check").fetchall() == [("ok",)], "snapshot passes PRAGMA integrity_check")
check(sc.execute("PRAGMA user_version").fetchone()[0] == live.version() == s["schemaVersion"] == LATEST, "schema version preserved (user_version == live == recorded)")
check(sc.execute("SELECT sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY name").fetchall() == live.con.execute("SELECT sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY name").fetchall(), "schema preserved: every table/index definition identical to the live database")
check(sc.execute("PRAGMA foreign_key_check").fetchall() == [], "snapshot foreign_key_check clean")
sc.close()
h = sp.read_bytes()[:100]; check(h[18] == 1 and h[19] == 1, "snapshot is a single-file rollback-journal database (needs no -wal/-shm)")
check(s["sizeBytes"] == sp.stat().st_size > 0 and s["sha256"] == sha_of(sp), "recorded size and SHA-256 equal the real file's")
m = json.loads((td / META).read_text())
check(m["sha256"] == s["sha256"] and m["sizeBytes"] == s["sizeBytes"] and m["schemaVersion"] == LATEST and m["verified"] is True and m["activated"] is False and m["stagingSessionId"] == "Abc_123-x" and m["integrityCheck"] == "ok", "metadata: size, SHA-256, schema, verified, activated=false, staging session id")
check("WAL-ONLY-SECRET" not in (td / META).read_text() and "wal0" not in (td / META).read_text(), "metadata holds no record content or ids")
check((sha_of(lp), os.stat(lp).st_mtime_ns) == before_main and (sha_of(lp + "-wal"), os.path.getsize(lp + "-wal")) == before_wal, "LIVE UNCHANGED: main file and -wal identical (bytes, mtime, size) after the snapshot")
check(sorted(os.listdir(e["live_dir"])) == before_list and live_rows(lp) == before_rows, "live directory listing and rows unchanged; no snapshot file in the live directory")
check(live.is_open and live.path == lp and e["storage"].path == lp, "live connection still open; active database path NOT switched")
live.con.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES('after1','AFTER',?,?)", (TS, TS))
check(live.con.execute("SELECT COUNT(*) FROM memories WHERE id='after1'").fetchone()[0] == 1, "live database still accepts writes after the snapshot (operational)")
# independence
copy = e["base"] / "elsewhere.sqlite"; shutil.copyfile(sp, copy)
check(live_rows(str(copy)) == before_rows, "independently readable: a copy opened from another location has the same rows")
live.con.execute("DELETE FROM memories WHERE id LIKE 'wal%'"); live.con.execute("PRAGMA wal_checkpoint(TRUNCATE)")
check(sha_of(sp) == s["sha256"] and live_rows(str(sp)) == before_rows, "INDEPENDENT: after the live rows are deleted and the WAL checkpointed, the snapshot is byte-identical and still holds the old rows")
live.close()
check(eng.verify(s) == (None,) and live_rows(str(sp)) == before_rows, "snapshot verifies and reads with the live database CLOSED")
check(eng.find(s["transactionId"]) is not None and [x["transactionId"] for x in eng.list()] == [s["transactionId"]], "retained snapshot is found and listed (survives a new engine instance)")
check(e["snap"]().find(s["transactionId"])["sha256"] == s["sha256"], "a fresh engine instance (app restart) finds the same snapshot")

# ============================================================ 3. unique transaction directories, no overwriting
e = env(); live = e["live"]; eng = e["snap"]()
rs = [eng.create(live) for _ in range(4)]
ids = [x["snapshot"]["transactionId"] for x in rs]
check(all(x["ok"] for x in rs) and len(set(ids)) == 4 and len(txns(e["snaps"])) == 4, "4 snapshots: 4 distinct transaction directories")
check(len({x["snapshot"]["snapshotPath"] for x in rs}) == 4 and all(sha_of(x["snapshot"]["snapshotPath"]) == x["snapshot"]["sha256"] for x in rs), "every snapshot keeps its own file and checksum; none overwritten by a later one")
live.con.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES('later','L',?,?)", (TS, TS)); r5 = eng.create(live)
check(r5["ok"] and sha_of(rs[0]["snapshot"]["snapshotPath"]) == rs[0]["snapshot"]["sha256"] and live_rows(rs[0]["snapshot"]["snapshotPath"]) != live_rows(r5["snapshot"]["snapshotPath"]), "a later snapshot differs from an earlier one and never alters it")
first = rs[0]["snapshot"]; dup = e["snap"](make_dir=lambda root: Path(first["transactionDirectory"])); before = tree_state(Path(first["transactionDirectory"]))
rc = dup.create(live)
check(not rc["ok"] and rc["code"] == "transactionCollision" and rc["cleaned"] is False, f"directory collision with another transaction is refused ({rc['code']}) and NOT cleaned")
check(tree_state(Path(first["transactionDirectory"])) == before and e["snap"]().verify(first) == (None,), "the other transaction's snapshot is untouched and still valid")
outside = e["base"] / "elsewhere-dir"; outside.mkdir(); (outside / "keep").write_text("x")
ro = e["snap"](make_dir=lambda root: outside).create(live)
check(not ro["ok"] and ro["code"] == "unsafeSnapshotLocation" and (outside / "keep").exists() and ro["cleaned"] is False, "directory outside the root refused and never deleted")
bad_name = e["snaps"] / "notxn"; bad_name.mkdir()
rn = e["snap"](make_dir=lambda root: bad_name).create(live)
check(not rn["ok"] and rn["code"] == "unsafeSnapshotLocation" and bad_name.exists(), "directory without the txn- prefix refused and never deleted")
lnk = e["snaps"] / (TXN_P + "link"); os.symlink(outside, lnk)
rl = e["snap"](make_dir=lambda root: lnk).create(live)
check(not rl["ok"] and rl["code"] == "unsafeSnapshotLocation" and (outside / "keep").exists(), "a symbolic link as transaction directory refused; its target untouched")

# ============================================================ 4. path safety
e = env(); live = e["live"]; ldir, st_root = e["live_dir"], e["st_root"]; before = tree_state(ldir)
for nm, root in (("equal to the live directory", ldir), ("inside the live directory", ldir / "snaps"), ("containing the live directory", ldir.parent),
                 ("inside the staging root", st_root / "snaps"), ("equal to the staging root", st_root)):
    rr = SnapEngine(root, ldir, st_root).create(live)
    check(not rr["ok"] and rr["code"] == "unsafeSnapshotLocation", f"root {nm}: refused ({rr['code']})")
check(tree_state(ldir) == before and not (ldir / "snaps").exists() and not (st_root / "snaps").exists(), "refused roots created nothing and changed nothing")
real = e["base"] / "real-target"; real.mkdir(); linkroot = e["base"] / "linkroot"; os.symlink(ldir, linkroot)
rk = SnapEngine(linkroot, ldir, st_root).create(live)
check(not rk["ok"] and rk["code"] == "unsafeSnapshotLocation" and tree_state(ldir) == before, "root that is a symbolic link INTO the live directory refused (symlink-escape check), live untouched")
wrong = SnapEngine(e["snaps"], e["base"] / "other-brain", st_root).create(live)
check(not wrong["ok"] and wrong["code"] == "unsafeSnapshotLocation", "live database not in the expected live directory: refused")
mem = Live(None); rm = e["snap"]().create(mem)
check(not rm["ok"] and rm["code"] == "liveDatabaseUnavailable" and not e["snaps"].exists(), "in-memory live database: refused, nothing created")
cl = Live(e["base"] / "closed.db"); cl.close(); rcl = e["snap"]().create(cl)
check(not rcl["ok"] and rcl["code"] == "liveDatabaseUnavailable", "closed live database: refused")
for bad in ("../etc", "a/b", "", "x" * 65, "..", "a b"):
    rb = e["snap"]().create(live, session_id=bad)
    check(not rb["ok"] and rb["code"] == "invalidSessionId" and not e["snaps"].exists(), f"invalid staging session id {bad!r}: refused, nothing created")
check(tree_state(ldir) == before, "live directory unchanged by every refusal")

# ============================================================ 5. failures leave no valid-looking snapshot; valid ones are never deleted
e = env(); live = e["live"]
keep = e["snap"]().create(live)["snapshot"]
live.con.execute("BEGIN"); rb = e["snap"]().create(live); live.con.execute("ROLLBACK")
check(not rb["ok"] and rb["code"] == "liveDatabaseBusy" and rb["cleaned"] is True, f"open transaction on the live connection: liveDatabaseBusy, failed directory removed ({rb['code']})")
check(txns(e["snaps"]) == [TXN_P + keep["transactionId"]], "after a failure only the earlier VALID snapshot remains")
ru = e["snap"](sqlite_version="3.26.0").create(live)
check(not ru["ok"] and ru["code"] == "unsupportedSqliteVersion" and txns(e["snaps"]) == [TXN_P + keep["transactionId"]], "SQLite 3.26 refused before anything is written")
check(e["snap"](sqlite_version="3.27.0").create(live)["ok"] and e["snap"](sqlite_version="4.0.0").create(live)["ok"], "SQLite 3.27.0 and 4.0.0 accepted")
def corrupt_page(p):
    # damage a table b-tree page but keep the header intact: only integrity_check notices
    b = bytearray(Path(p).read_bytes()); ps = int.from_bytes(b[16:18], "big") or 65536
    for i in range(ps * 2 + 10, ps * 2 + 40): b[i] ^= 0xFF
    Path(p).write_bytes(bytes(b))
ri = e["snap"](after_vacuum=corrupt_page).create(live)
check(not ri["ok"] and ri["code"] in ("snapshotIntegrityFailed", "snapshotUnreadable") and ri["cleaned"] is True, f"corrupted snapshot rejected by verification ({ri['code']}) and its directory removed")
def bad_version(p):
    c = sqlite3.connect(p); c.execute("PRAGMA user_version=99"); c.commit(); c.close()
rv = e["snap"](after_vacuum=bad_version).create(live)
check(not rv["ok"] and rv["code"] == "snapshotSchemaMismatch" and rv["cleaned"] is True, f"schema version mismatch rejected ({rv['code']})")
def drop_table(p):
    c = sqlite3.connect(p); c.execute("PRAGMA foreign_keys=OFF"); c.execute("DROP TABLE skill_knowledge"); c.commit(); c.close()
rt = e["snap"](after_vacuum=drop_table).create(live)
check(not rt["ok"] and rt["code"] == "snapshotSchemaMismatch" and "tables" == rt["message"], f"missing required table rejected ({rt['code']})")
def make_wal(p):
    c = sqlite3.connect(p); c.execute("PRAGMA journal_mode=WAL"); c.commit(); c.close()
rw = e["snap"](after_vacuum=make_wal).create(live)
check(not rw["ok"] and rw["code"] in ("snapshotIntegrityFailed", "snapshotUnreadable"), f"a WAL-flagged (non-standalone) snapshot is rejected ({rw['code']})")
def not_sqlite(p): Path(p).write_bytes(b"not a database" * 20)
rg = e["snap"](after_vacuum=not_sqlite).create(live)
check(not rg["ok"] and rg["code"] == "snapshotIntegrityFailed", f"garbage file rejected ({rg['code']})")
rmf = e["snap"](meta_fail=True).create(live)
check(not rmf["ok"] and rmf["code"] == "metadataWriteFailed" and rmf["cleaned"] is True, "metadata write failure: reported, directory removed")
check(txns(e["snaps"]) == sorted([TXN_P + keep["transactionId"]] + [TXN_P + x["transactionId"] for x in e["snap"]().list() if x["transactionId"] != keep["transactionId"]]) and e["snap"]().verify(keep) == (None,), "every failure above left the earlier valid snapshot intact and verifiable")
check(not any((e["snaps"] / t / PARTIAL).exists() for t in txns(e["snaps"])), "no .partial file left in any retained transaction")
n_valid = len(e["snap"]().list()); WFs = e["wf"]; WFs.cleanup_stale()
check(len(e["snap"]().list()) == n_valid, "staging cleanup never touches retained snapshots (separate root)")
check(all(e["snap"]().verify(x) == (None,) for x in e["snap"]().list()), "all retained snapshots still verify")

# ============================================================ 6. find / list / verify safety
e = env(); live = e["live"]; eng = e["snap"](); a = eng.create(live)["snapshot"]; b = eng.create(live)["snapshot"]
check(eng.find("../x") is None and eng.find("") is None and eng.find("a/b") is None and eng.find("nope") is None and eng.find("x" * 65) is None, "find: malformed / unknown ids return null")
(e["snaps"] / "txn-junk").mkdir(); (e["snaps"] / "stray.txt").write_text("x"); (e["snaps"] / "txn-nometa").mkdir()
check([x["transactionId"] for x in eng.list()] == [a["transactionId"], b["transactionId"]], "list ignores junk directories, stray files and directories without a record; oldest first")
check(eng.verify(a) == (None,), "valid snapshot verifies")
tam = dict(a, snapshotPath=str(Path(b["snapshotPath"])))
check(eng.verify(tam)[0] == "unsafeSnapshotLocation", "a record pointing at another transaction's file is refused")
esc = dict(a, transactionDirectory=str(e["base"]))
check(eng.verify(esc)[0] == "unsafeSnapshotLocation", "a record whose directory is outside the root is refused")
check(eng.verify(dict(a, transactionId="../x"))[0] == "invalidTransactionId", "a traversal transaction id is refused")
pa = Path(a["snapshotPath"]); orig = pa.read_bytes()
bb = bytearray(orig); bb[200] ^= 1; pa.write_bytes(bytes(bb)); check(eng.verify(a)[0] == "snapshotModified", "one flipped byte: snapshotModified")
pa.write_bytes(orig[:-10]); check(eng.verify(a)[0] == "snapshotModified" and eng.find(a["transactionId"]) is None, "truncated file: snapshotModified; no longer listed")
pa.write_bytes(orig); check(eng.verify(a) == (None,) and eng.find(a["transactionId"]) is not None, "restored file verifies again")
pa.unlink(); check(eng.verify(a)[0] == "snapshotNotFound", "missing file: snapshotNotFound")
os.symlink(b["snapshotPath"], pa); check(eng.verify(a)[0] == "snapshotUnreadable" and eng.find(a["transactionId"]) is None, "snapshot replaced by a symbolic link: refused, never followed")
pa.unlink(); pa.write_bytes(orig)
meta_p = Path(a["metadataPath"]); good_meta = meta_p.read_text()
for nm, mut in (("verified=false", lambda j: j.update(verified=False)), ("activated=true", lambda j: j.update(activated=True)), ("other transaction id", lambda j: j.update(transactionId=b["transactionId"])),
                ("bad sha", lambda j: j.update(sha256="zz")), ("other file name", lambda j: j.update(snapshotFile="../x.sqlite")), ("unsafe session id", lambda j: j.update(stagingSessionId="../x")), ("integrity not ok", lambda j: j.update(integrityCheck="bad"))):
    j = json.loads(good_meta); mut(j); meta_p.write_text(json.dumps(j)); check(eng.find(a["transactionId"]) is None, f"tampered record ({nm}) is not accepted")
meta_p.write_text("{not json"); check(eng.find(a["transactionId"]) is None, "unparseable record is not accepted")
meta_p.write_text(good_meta); check(eng.find(a["transactionId"]) is not None, "restored record accepted")
vsha = (sha_of(pa), sha_of(meta_p)); eng.verify(a); eng.find(a["transactionId"]); eng.list()
check((sha_of(pa), sha_of(meta_p)) == vsha, "find/list/verify never modify a snapshot")

# ============================================================ 7. PREFLIGHT
e = env(); wf, st = e["wf"], e["storage"]; sid = stage(e)
sdir = Path(wf.find(sid)["sessionDirectory"]); sess_before = tree_state(sdir); live_before = tree_state(e["live_dir"]); base_before = sorted(os.listdir(e["base"]))
lpath_before = st.path; wal_before = sha_of(e["live"].path + "-wal")
p = preflight_run(wf, st, sid)
check(p["ready"] and p["code"] is None and p["activated"] is False, f"valid staging session: preflight READY ({p['code']})")
check(p["freshlyVerified"] is True and p["recordedSuccess"] is True and p["staged"]["sessionId"] == sid, "ready result: freshly verified, record says success, staged reference present")
check(p["schemaVersion"] == LATEST and p["databaseSha256"] == sha_of(p["staged"]["databasePath"]) and p["databaseSizeBytes"] == Path(p["staged"]["databasePath"]).stat().st_size, "ready result: schema version, SHA-256 and size equal the real staged file")
check(p["activeDatabasePath"] == lpath_before == e["live"].path, "active database identified by its existing path")
check(tree_state(sdir) == sess_before, "preflight changed nothing in the staged session (bytes, mtimes, listing)")
check(sorted(os.listdir(e["base"])) == base_before and not e["snaps"].exists(), "preflight created no files or directories anywhere")
check(sha_of(e["live"].path + "-wal") == wal_before and st.path == lpath_before and e["live"].is_open, "live database untouched, still open; active path NOT switched")
check(all(tree_state(e["live_dir"]).get(k) == v for k, v in live_before.items() if not k.endswith("-shm")), "live directory files identical after the preflight")
check(preflight_run(wf, st, sid)["ready"], "preflight is repeatable (read-only)")
# ---- invalid / missing ids
for bad in ("../etc/passwd", "a/b", "", "x" * 65, "..", "a b", "a\\b", "staged-" + sid + "/../x"):
    r_ = preflight_run(wf, st, bad); check(not r_["ready"] and r_["code"] == "invalidSessionId" and r_["staged"] is None, f"invalid session id {bad!r}: rejected with invalidSessionId")
r_ = preflight_run(wf, st, "doesNotExist123"); check(not r_["ready"] and r_["code"] == "sessionNotFound" and r_["staged"] is None, "missing staging session: sessionNotFound")
check(sorted(os.listdir(e["base"])) == base_before, "rejections created nothing")
# ---- failed staging: nothing to preflight
ef = env(); bad_arc = ef["base"] / "junk.idrici"; bad_arc.write_bytes(bytes([7]) * 500); rf = ef["wf"].stage(bad_arc)
check(rf["failedStep"] is not None and rf["sessionId"] is None, "failed staging (invalid backup) yields no session id")
check(not preflight_run(ef["wf"], ef["storage"], "Anything123")["ready"], "no session can be preflighted after a failed staging")
# ---- corrupted staged database
def fresh_session():
    x = env(); s_ = stage(x); return x, s_, Path(x["wf"].find(s_)["databasePath"])
x, s_, dbp = fresh_session(); b_ = bytearray(dbp.read_bytes()); b_[-1] ^= 0xFF; dbp.write_bytes(bytes(b_))
r_ = preflight_run(x["wf"], x["storage"], s_)
check(not r_["ready"] and r_["code"] in ("stagedVerificationFailed", "sessionNotFound") and r_["staged"] is None, f"corrupted staged database (one byte): rejected ({r_['code']})")
check(json.loads((dbp.parent / RESULT_FILE).read_text())["success"] is True, "...although staging-result.json still claims success (the record is NOT trusted)")
x, s_, dbp = fresh_session(); dbp.write_bytes(dbp.read_bytes()[:-100])
r_ = preflight_run(x["wf"], x["storage"], s_); check(not r_["ready"] and r_["code"] in ("stagedVerificationFailed", "sessionNotFound"), f"truncated staged database: rejected ({r_['code']})")
x, s_, dbp = fresh_session(); dbp.write_bytes(b"garbage" * 1000)
r_ = preflight_run(x["wf"], x["storage"], s_); check(not r_["ready"] and r_["staged"] is None, f"staged file replaced by garbage: rejected ({r_['code']})")
x, s_, dbp = fresh_session(); dbp.unlink()
r_ = preflight_run(x["wf"], x["storage"], s_); check(not r_["ready"] and r_["code"] == "sessionNotFound", "staged database file missing: rejected (session no longer listed)")
# ---- CONSISTENTLY forged metadata + broken relationships: only a FRESH verification catches it
x, s_, dbp = fresh_session()
c = sqlite3.connect(dbp); c.execute("PRAGMA foreign_keys=OFF"); c.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('ghostK','ghostM',?)", (TS,)); c.commit(); c.close()
meta = json.loads((dbp.parent / SESSION).read_text()); meta["databaseSha256"] = sha_of(dbp); meta["databaseSizeBytes"] = dbp.stat().st_size; (dbp.parent / SESSION).write_text(json.dumps(meta))
check(json.loads((dbp.parent / RESULT_FILE).read_text())["success"] is True and x["wf"].find(s_) is not None, "forged session: record says success, metadata matches the file, session is listed")
r_ = preflight_run(x["wf"], x["storage"], s_)
check(not r_["ready"] and r_["code"] == "stagedVerificationFailed" and r_["verificationCodes"] and r_["staged"] is None, f"dangling relationship found by FRESH verification: rejected ({r_['code']}, {r_.get('verificationCodes')})")
# ---- staging result does not report success
x, s_, dbp = fresh_session(); (dbp.parent / RESULT_FILE).write_text(json.dumps({"success": False}))
r_ = preflight_run(x["wf"], x["storage"], s_); check(not r_["ready"] and r_["code"] == "stagingResultNotSuccessful" and r_["freshlyVerified"] is True, "record says success=false (database itself fine): rejected")
x, s_, dbp = fresh_session(); (dbp.parent / RESULT_FILE).unlink()
r_ = preflight_run(x["wf"], x["storage"], s_); check(not r_["ready"] and r_["code"] == "stagingResultNotSuccessful", "no staging-result.json: rejected (a verified database alone is not enough)")
x, s_, dbp = fresh_session(); (dbp.parent / RESULT_FILE).write_text("{broken")
r_ = preflight_run(x["wf"], x["storage"], s_); check(not r_["ready"] and r_["code"] == "stagingResultNotSuccessful", "unparseable staging-result.json: rejected")
x, s_, dbp = fresh_session(); (dbp.parent / RESULT_FILE).write_text(json.dumps({"success": "true"}))
r_ = preflight_run(x["wf"], x["storage"], s_); check(not r_["ready"] and r_["code"] == "stagingResultNotSuccessful", "success recorded as a string, not a boolean: rejected")
# ---- location / links
x, s_, dbp = fresh_session(); sd = dbp.parent; moved = x["base"] / "moved"; shutil.move(str(sd), moved); os.symlink(moved, sd)
r_ = preflight_run(x["wf"], x["storage"], s_); check(not r_["ready"] and r_["staged"] is None, f"session directory replaced by a symbolic link: rejected ({r_['code']})")
x, s_, dbp = fresh_session(); real_db = x["base"] / "real.sqlite"; shutil.move(str(dbp), real_db); os.symlink(real_db, dbp)
r_ = preflight_run(x["wf"], x["storage"], s_); check(not r_["ready"] and r_["staged"] is None, f"staged database replaced by a symbolic link: rejected ({r_['code']})")
# ---- active database
x, s_, dbp = fresh_session()
check(preflight_run(x["wf"], Storage(x["live"], initialized=False), s_)["code"] == "activeDatabaseUnavailable", "storage not initialized: activeDatabaseUnavailable")
check(preflight_run(x["wf"], Storage(x["live"], database_raises=True), s_)["code"] == "activeDatabaseUnavailable", "storage.database throws (closed): activeDatabaseUnavailable")
check(preflight_run(x["wf"], Storage(x["live"], path=str(x["base"] / "other.db")), s_)["code"] == "activeDatabaseUnavailable", "connection path differs from the storage path: activeDatabaseUnavailable")
mem = Live(None); check(preflight_run(x["wf"], Storage(mem, path="/nonexistent/brain.db"), s_)["code"] == "activeDatabaseUnavailable", "in-memory / missing active database: activeDatabaseUnavailable")
x["live"].close(); check(preflight_run(x["wf"], x["storage"], s_)["code"] == "activeDatabaseUnavailable", "closed live connection: activeDatabaseUnavailable")
x, s_, dbp = fresh_session(); inside = x["st_root"] / "fake-live.db"; inside.write_bytes(b"x"); fake = Live(None); fake.path = str(inside)
r_ = preflight_run(x["wf"], Storage(fake), s_); check(not r_["ready"] and r_["code"] == "activeDatabaseUnsafe", "active database inside the staging area: activeDatabaseUnsafe")
r_ = preflight_run(x["wf"], x["storage"], s_); check(r_["ready"] and r_["activeDatabasePath"] == x["live"].path, "after rejections a good storage still passes (no state kept between runs)")
# ---- preflight + snapshot together (no integration beyond using the same session)
x, s_, dbp = fresh_session(); pr = preflight_run(x["wf"], x["storage"], s_)
sn = x["snap"]().create(x["live"], session_id=pr["sessionId"])
check(pr["ready"] and sn["ok"] and sn["snapshot"]["stagingSessionId"] == s_, "preflight READY then snapshot bound to the same staging session id")
check(x["wf"].find(s_) is not None and sha_of(dbp) == pr["databaseSha256"], "the staged session is still retained and unchanged after preflight + snapshot")
check(pr["activated"] is False and not any(k in pr for k in ("replaced", "switched")) and x["storage"].path == x["live"].path, "nothing was activated, replaced or switched")

# ============================================================ 8. non-vacuity: mutants must be detected
def snapshot_wal_scenario(flags, **kw):
    ee = env(); r = ee["snap"](flags=flags, **kw).create(ee["live"])
    return r["ok"] and live_rows(r["snapshot"]["snapshotPath"]) == live_rows(ee["live"].path)
check(snapshot_wal_scenario(()) is True, "baseline (real mechanism) passes the WAL-consistency scenario")
_e = env(); _cp = _e["base"] / "rawcopy.sqlite"; shutil.copyfile(_e["live"].path, _cp)
check(len([r for r in live_rows(str(_cp)) if r[0].startswith("wal")]) == 0, "evidence: a raw copy of the main file really LACKS the 5 WAL-only rows (why it is forbidden)")
check(snapshot_wal_scenario(("raw_copy",)) is False, "MUTANT raw file copy of the live main file: DETECTED (a copy of the main file lacks the WAL-only rows / is not a standalone file)")
ee = env(); good = ee["snap"](after_vacuum=corrupt_page).create(ee["live"])
ee2 = env(); mut = ee2["snap"](flags=("no_integrity",), after_vacuum=corrupt_page).create(ee2["live"])
check(good["ok"] is False and mut["ok"] is True, f"MUTANT no integrity_check: DETECTED (real engine rejects page damage [{good['code']}], mutant accepts it)")
ee = env(); k1 = ee["snap"]().create(ee["live"])["snapshot"]
ov = ee["snap"](make_dir=lambda root: Path(k1["transactionDirectory"]), flags=("overwrite",), after_vacuum=None)
ee["live"].con.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES('new','N',?,?)", (TS, TS)); ro_ = ov.create(ee["live"])
check(ro_["ok"] is True and sha_of(k1["snapshotPath"]) != k1["sha256"], "MUTANT overwrite of another transaction's snapshot: DETECTED (checksum of the first snapshot changes; real engine refuses, §3)")
ee = env(); ad = ee["snap"](flags=("auto_delete",)).create(ee["live"])
check(ad["ok"] and not Path(ad["snapshot"]["snapshotPath"]).exists(), "MUTANT automatic deletion of a valid snapshot: DETECTED (file gone; real engine keeps it, §2)")
ee = env(); sx = stage(ee); dbq = Path(ee["wf"].find(sx)["databasePath"]); bq = bytearray(dbq.read_bytes()); bq[-1] ^= 0xFF; dbq.write_bytes(bytes(bq))
check(preflight_run(ee["wf"], ee["storage"], sx)["ready"] is False and preflight_run(ee["wf"], ee["storage"], sx, flags=("trust_record",))["ready"] is True, "MUTANT preflight trusting staging-result.json: DETECTED (accepts a corrupted database the real preflight rejects)")
ee = env(); sx = stage(ee)
check(preflight_run(ee["wf"], ee["storage"], "../" + sx)["code"] == "invalidSessionId" and preflight_run(ee["wf"], ee["storage"], "../" + sx, flags=("no_id_check",))["code"] != "invalidSessionId", "MUTANT preflight without id validation: DETECTED (traversal id no longer reported as invalid)")
ee = env(); rg_ = SnapEngine(ee["live_dir"] / "s", ee["live_dir"], ee["st_root"], flags=("no_root_guard",)).create(ee["live"])
check(rg_["ok"] is True and any(p.name.startswith(TXN_P) for p in ee["live_dir"].rglob("*")), "MUTANT no root guard: DETECTED (snapshot written inside the live directory; real engine refuses, §4)")
ee = env(); od = Path(tempfile.mkdtemp(dir=ee["base"])); (od / "keep").write_text("k")
rd = ee["snap"](make_dir=lambda root: od, flags=("no_dir_check", "overwrite")).create(ee["live"])
check(rd["ok"] is True and (od / SNAP_FILE).exists(), "MUTANT no directory check: DETECTED (writes into a foreign directory; real engine refuses, §3)")

print()
print(f"{len(fails)} FAIL")
sys.exit(1 if fails else 0)
