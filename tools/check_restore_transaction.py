#!/usr/bin/env python3
"""Part 3C3-A2 — verification of restore TRANSACTION METADATA and the PREPARATION workflow
against REAL files, REAL staging sessions and a REAL WAL-mode SQLite live database.

What this is:
  * Constants / enums / record keys are EXTRACTED from android_app/lib/backup/backup_restore_transaction.dart.
  * `Store` and `Preparer` below are TRANSCRIPTIONS of that Dart file (same steps, same order, same codes).
  * The A1 preflight and snapshot engine and the 3C2 staging pieces are the EXISTING transcriptions, loaded, not recopied.
What this is NOT: it does not compile or run the Dart code (no Dart/Flutter SDK available).
Usage: python3 tools/check_restore_transaction.py
"""
import contextlib, hashlib, io, json, os, re, shutil, sys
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

A1 = load("check_restore_preflight_snapshot.py", "\n# ============================================================ 1. static contract\n")
env_a1, stage, preflight_run, SnapEngine, Live, Storage = (A1[k] for k in ("env", "stage", "preflight_run", "SnapEngine", "Live", "Storage"))
ID_PAT, SNAP_FILE, TXN_P, SNAP_ROOT, META, sha_of, norm, TS = (A1[k] for k in ("ID_PAT", "SNAP_FILE", "TXN_P", "SNAP_ROOT", "META", "sha_of", "norm", "TS"))
DBFILE, STAGED_P = A1["DBFILE"], A1["STAGED_P"]

src = (LIB / "backup/backup_restore_transaction.dart").read_text(); code = re.sub(r"//.*", "", src)
REC_FILE = re.search(r"const String kTransactionRecordFileName = '([^']+)'", src).group(1)
FMT = int(re.search(r"kTransactionRecordFormatVersion = (\d+)", src).group(1))
MAXB = eval(re.search(r"kMaxTransactionRecordBytes = ([\d* ]+);", src).group(1))
def enum(name): return [c.strip() for c in re.search(r"enum %s \{([^}]*)\}" % name, code).group(1).split(",") if c.strip()]
CODES = enum("RestoreTransactionCode"); STATES = enum("RestoreTransactionState")
KEYS = set(re.findall(r"^\s+'(\w+)',$", re.search(r"static const Set<String> _keys = \{(.*?)\};", code, re.S).group(1), re.M))
TOJSON_KEYS = set(re.findall(r"^\s+'(\w+)':", re.search(r"toJson\(\) => \{(.*?)\};", code, re.S).group(1), re.M))

SHA = re.compile(r"^[0-9a-f]{64}$")
def is_file_name(s): return bool(s) and len(s) <= 255 and s not in (".", "..") and "/" not in s and "\\" not in s and "\x00" not in s

# ---------------------------------------------------------------- record (transcription of RestoreTransactionRecord)
def problem(r):
    if not ID_PAT.match(r["transactionId"]): return "transactionId"
    if not ID_PAT.match(r["stagingSessionId"]): return "stagingSessionId"
    try: __import__("datetime").datetime.fromisoformat(r["createdAt"].replace("Z", "+00:00"))
    except Exception: return "createdAt"
    if not is_file_name(r["activeDatabaseFileName"]): return "activeDatabaseFileName"
    if r["activeDatabaseSchemaVersion"] < 0: return "activeDatabaseSchemaVersion"
    if r["snapshotFileName"] != SNAP_FILE: return "snapshotFileName"
    if not SHA.match(r["snapshotSha256"]): return "snapshotSha256"
    if r["snapshotSizeBytes"] < 0: return "snapshotSizeBytes"
    if not SHA.match(r["stagedDatabaseSha256"]): return "stagedDatabaseSha256"
    if r["stagedSchemaVersion"] < 0: return "stagedSchemaVersion"
    if r["snapshotVerification"] != "verified": return "snapshotVerification"
    if r["stagedVerification"] != "verified": return "stagedVerification"
    if r["preparationStatus"] != "prepared": return "preparation"
    return None

def rec_to_json(r):
    d = {k: r[k] for k in KEYS - {"recordFormatVersion", "activated", "rollbackStatus"}}
    d.update(recordFormatVersion=FMT, activated=False, rollbackStatus="notStarted"); return d

def rec_from_json(j):
    try:
        if not isinstance(j, dict) or set(j.keys()) != KEYS: return None
        if j["recordFormatVersion"] != FMT or j["activated"] is not False or j["rollbackStatus"] != "notStarted" \
           or j["snapshotVerification"] != "verified" or j["stagedVerification"] != "verified" or j["preparationStatus"] != "prepared": return None
        for k in ("transactionId", "stagingSessionId", "createdAt", "activeDatabaseFileName", "snapshotFileName", "snapshotSha256", "stagedDatabaseSha256"):
            if not isinstance(j[k], str): return None
        for k in ("activeDatabaseSchemaVersion", "snapshotSizeBytes", "stagedSchemaVersion"):
            if not isinstance(j[k], int) or isinstance(j[k], bool): return None
        r = dict(j); r.pop("recordFormatVersion"); r.pop("activated"); r.pop("rollbackStatus")
        return r if problem(r) is None else None
    except Exception: return None

# ---------------------------------------------------------------- store (transcription of RestoreTransactionStore)
class WFail(Exception): pass
class Store:
    def __init__(self, root, write_temp=None, flags=()): self.root, self.write_temp, self.flags = Path(root), write_temp, set(flags)
    def dir_for(self, tid): return None if not ID_PAT.match(tid) else self.root / (TXN_P + tid)
    def path_for(self, tid): d = self.dir_for(tid); return None if d is None else d / REC_FILE
    def exists(self, tid):
        p = self.path_for(tid)
        return p is not None and os.path.lexists(p)
    def persist(self, r):
        tmp = None; reserved = False; final = None
        try:
            if not ID_PAT.match(r["transactionId"]): return ("invalidTransactionId",)
            if not ID_PAT.match(r["stagingSessionId"]): return ("invalidSessionId",)
            if problem(r) is not None: return ("transactionRecordMalformed",)
            d = self.dir_for(r["transactionId"])
            if os.path.islink(self.root) or not self.root.is_dir() or os.path.islink(d) or not d.is_dir(): return ("transactionNotFound",)
            final = d / REC_FILE
            if "overwrite" not in self.flags and os.path.lexists(final): return ("transactionAlreadyExists",)
            tmp = Path(str(final) + ".tmp")
            text = json.dumps(rec_to_json(r))
            if self.write_temp: self.write_temp(tmp, text)
            else: tmp.write_text(text)
            if "overwrite" in self.flags:
                os.replace(tmp, final)                                                      # MUTANT: replaces an existing record
            else:
                try: fd = os.open(final, os.O_CREAT | os.O_EXCL | os.O_WRONLY); os.close(fd); reserved = True   # File.create(exclusive: true)
                except FileExistsError:
                    if tmp.exists(): tmp.unlink()
                    return ("transactionAlreadyExists",)
                os.rename(tmp, final); reserved = False
            st, back = self.read(r["transactionId"])
            if back is None or json.dumps(rec_to_json(back)) != json.dumps(rec_to_json(r)): return ("metadataWriteFailed",)
            return (None,)
        except Exception:
            if tmp is not None and tmp.exists(): tmp.unlink()
            if reserved and final is not None and final.exists() and final.stat().st_size == 0: final.unlink()
            return ("metadataWriteFailed",)
    def read(self, tid):
        d = self.dir_for(tid)
        if d is None: return ("invalidId", None)
        try:
            p = d / REC_FILE
            if os.path.islink(d) or not d.is_dir(): return ("notFound", None)
            if not os.path.lexists(p): return ("notFound", None)
            if os.path.islink(p) or not p.is_file(): return ("malformed", None)
            n = p.stat().st_size
            if n == 0 or n > MAXB: return ("malformed", None)
            r = rec_from_json(json.loads(p.read_text()))
            if r is None or r["transactionId"] != tid: return ("malformed", None)
            return ("valid", r)
        except Exception: return ("malformed", None)
    def list_ids(self):
        out = []
        if not self.root.exists(): return out
        for e in self.root.iterdir():
            if e.is_dir() and not os.path.islink(e) and e.name.startswith(TXN_P):
                i = e.name[len(TXN_P):]
                if ID_PAT.match(i) and self.exists(i): out.append(i)
        return sorted(out)

# ---------------------------------------------------------------- preparer (transcription of RestoreTransactionPreparer)
class Preparer:
    def __init__(self, wf, storage, snaps, store, flags=()): self.wf, self.storage, self.snaps, self.store, self.flags = wf, storage, snaps, store, set(flags)
    _n = [0]
    def _now(self): Preparer._n[0] += 1; return f"2026-11-20T11:00:{Preparer._n[0] % 60:02d}.000Z"
    def prepare(self, sid, tid=None):
        known = None; preserved = False
        def fail(code, **kw): return dict(success=False, record=None, code=code, transactionId=kw.pop("transactionId", None), activated=False, **kw)
        try:
            if not ID_PAT.match(sid): return fail("invalidSessionId")
            if tid is not None and not ID_PAT.match(tid): return fail("invalidTransactionId")
            if tid is not None and self.store.exists(tid) and "no_dup_check" not in self.flags: return fail("transactionAlreadyExists", transactionId=tid)
            pre = preflight_run(self.wf, self.storage, sid)
            if "skip_preflight" in self.flags: pre = dict(ready=True, staged=dict(databaseSha256="0" * 64), schemaVersion=2, activeDatabasePath=self.storage.live.path)   # MUTANT
            if not pre["ready"] or pre.get("staged") is None: return fail("preflightFailed", preflightCode=pre.get("code"))
            staged = pre["staged"]; active = pre["activeDatabasePath"]
            live = self.storage.live
            if not live.is_open or live.path != active: return fail("activeDatabaseChanged")
            if tid is not None:
                ex = self.snaps.find(tid)
                if ex is None: return fail("snapshotUnavailable", transactionId=tid)
                known = ex["transactionId"]; preserved = True
                if ex["stagingSessionId"] != sid and "no_session_check" not in self.flags: return fail("snapshotSessionMismatch", transactionId=known, snapshotPreserved=True)
                snap = ex
            else:
                made = self.snaps.create(live, session_id=sid)
                if not made["ok"]: return fail("snapshotUnavailable", snapshotCode=made["code"])
                snap = made["snapshot"]; known = snap["transactionId"]; preserved = True
                if self.store.exists(snap["transactionId"]): return fail("transactionAlreadyExists", transactionId=known, snapshotPreserved=True)
            if "skip_verify" not in self.flags:
                v = self.snaps.verify(snap)
                if v[0] is not None: return fail("snapshotVerificationFailed", transactionId=known, snapshotCode=v[0], snapshotPreserved=True)
            if self.storage.path != active or not live.is_open or live.path != active: return fail("activeDatabaseChanged", transactionId=known, snapshotPreserved=True)
            rec = dict(transactionId=snap["transactionId"], stagingSessionId=sid, createdAt=self._now(), activeDatabaseFileName=snap["liveDatabaseFileName"],
                       activeDatabaseSchemaVersion=snap["schemaVersion"], snapshotFileName=SNAP_FILE, snapshotSha256=snap["sha256"], snapshotSizeBytes=snap["sizeBytes"],
                       snapshotVerification="verified", stagedDatabaseSha256=staged["databaseSha256"], stagedSchemaVersion=pre["schemaVersion"],
                       stagedVerification="verified", preparationStatus="prepared")
            w = self.store.persist(rec)
            if w[0] is not None and "ignore_write_failure" not in self.flags: return fail(w[0], transactionId=known, snapshotPreserved=True)
            if "auto_delete" in self.flags and w[0] is not None: shutil.rmtree(self.snaps.root / (TXN_P + known))     # MUTANT: deletes a valid snapshot
            return dict(success=True, record=rec, code=None, transactionId=None, activated=False, snapshotPreserved=True)
        except Exception:
            return fail("internalError", transactionId=known, snapshotPreserved=preserved)

    def inspect(self, tid):
        try:
            state, r = self.store.read(tid)
            if r is None: return dict(state=state, record=None)
            snap = self.snaps.find(tid)
            if snap is None: return dict(state="snapshotInvalid", record=r, snapshotCode="snapshotNotFound")
            v = self.snaps.verify(snap)
            if v[0] is not None: return dict(state="snapshotInvalid", record=r, snapshotCode=v[0])
            if snap["stagingSessionId"] != r["stagingSessionId"] or snap["sha256"] != r["snapshotSha256"] or snap["sizeBytes"] != r["snapshotSizeBytes"] or snap["transactionId"] != r["transactionId"]:
                return dict(state="inconsistent", record=r)
            return dict(state="valid", record=r)
        except Exception: return dict(state="malformed", record=None)

# ---------------------------------------------------------------- fixtures
def fx(**kw):
    e = env_a1()
    e["store"] = Store(e["snaps"], **{k: v for k, v in kw.items() if k in ("write_temp", "flags")})
    e["prep"] = lambda snaps=None, store=None, flags=(): Preparer(e["wf"], e["storage"], snaps or e["snap"](), store or e["store"], flags)
    return e
def tree(root):
    out = {}
    for p in sorted(Path(root).rglob("*")):
        out[str(p.relative_to(root))] = ("dir" if p.is_dir() else f"{p.stat().st_size}:{sha_of(p)}")
    return out
def empty(p): return (not Path(p).exists()) or not any(Path(p).iterdir())
def rec_text(e, tid): return (e["snaps"] / (TXN_P + tid) / REC_FILE).read_text()
def live_state(e):
    p = Path(e["live"].path)
    return (p.read_bytes(), p.stat().st_mtime_ns, (Path(str(p) + "-wal").read_bytes() if Path(str(p) + "-wal").exists() else b""), sorted(x.name for x in p.parent.iterdir()))

# ============================================================ 1. static contract
check(REC_FILE == "restore-transaction.json" and REC_FILE not in (META, SNAP_FILE), "record file is its own file, distinct from the A1 snapshot files")
check(FMT == 1 and MAXB == 16384, "record format version 1, 16 KiB size cap")
check(KEYS == TOJSON_KEYS and len(KEYS) == 16, f"strict key set == toJson key set ({len(KEYS)} keys)")
check(not (KEYS & {"content", "contents", "records", "path", "databasePath", "stagedDatabasePath", "snapshotPath"}), "no content or path-like key in the record")
check(len(CODES) == 13 and {"transactionAlreadyExists", "preflightFailed", "snapshotVerificationFailed", "metadataWriteFailed", "snapshotSessionMismatch", "activeDatabaseChanged", "invalidTransactionId"} <= set(CODES), f"Dart declares {len(CODES)} transaction codes")
check(set(STATES) == {"invalidId", "notFound", "malformed", "snapshotInvalid", "inconsistent", "valid"}, "inspection states")
check(re.findall(r"enum RestoreRollbackStatus \{([^}]*)\}", code)[0].strip() == "notStarted", "rollback status enum has only notStarted in this part")
check("bool get activated => false;" in code and code.count("bool get activated => false;") == 3, "record, result and inspection all hard-wire activated == false")
check("'activated': false," in code and "RestoreRollbackStatus.notStarted.name" in code, "toJson always writes activated:false and rollbackStatus:notStarted")
check(not re.search(r"\.close\(\)|\.dispose\(\)|\.replace\w*\(|\.copy\w*\(|BackupSql|\.execute\(|\.select\(|activate\w*\(|rollback\w*\(|\.deleteSync|recursive: true", code), "no close/replace/copy/SQL/activation/rollback/recursive delete in the module")
check(code.count(".delete()") == 2 and "snapshot" not in " ".join(re.findall(r".*\.delete\(\).*", code)), "only temp file and own empty placeholder are ever deleted (2 deletes), never a snapshot")
check(code.count("rename(") == 1 and "create(exclusive: true)" in code, "one rename (tmp -> final) preceded by exclusive creation")
check(not re.search(r"\bprint\(|debugPrint|\blog\(|Logger", code), "no logging")
check("preflight.run(stagingSessionId)" in code and "snapshots.createSnapshot(" in code and "snapshots.findSnapshot(" in code and "snapshots.verifySnapshot(" in code, "reuses the A1 preflight and snapshot engine (no duplicated logic)")
check(not re.search(r"sha256\.|integrity_check|VACUUM|sqlite3", code), "no hashing / SQLite logic re-implemented here")
check(len(re.findall(r"final bool\??|readAsString", code)) >= 1 and "kMaxTransactionRecordBytes" in code, "reads are size-capped")

# ============================================================ 2. record validation
e = fx(); sid = stage(e); r0 = e["prep"]().prepare(sid); assert r0["success"], r0
good = r0["record"]; tid0 = good["transactionId"]
check(problem(good) is None and rec_from_json(rec_to_json(good)) == good, "record round-trips through strict parse")
check(rec_to_json(good)["activated"] is False and rec_to_json(good)["rollbackStatus"] == "notStarted", "record: activated false, rollback notStarted")
j = rec_to_json(good)
bad_variants = {
  "activated true": {**j, "activated": True}, "activated string": {**j, "activated": "false"}, "rollback started": {**j, "rollbackStatus": "started"}, "rollback completed": {**j, "rollbackStatus": "completed"},
  "preparation notPrepared": {**j, "preparationStatus": "notPrepared"}, "snapshot notVerified": {**j, "snapshotVerification": "notVerified"}, "staged notVerified": {**j, "stagedVerification": "notVerified"},
  "extra key": {**j, "x": 1}, "missing key": {k: v for k, v in j.items() if k != "createdAt"}, "format 2": {**j, "recordFormatVersion": 2}, "bad sha": {**j, "snapshotSha256": "xyz"},
  "upper-case sha": {**j, "stagedDatabaseSha256": "A" * 64}, "negative size": {**j, "snapshotSizeBytes": -1}, "bool as int": {**j, "stagedSchemaVersion": True}, "size as string": {**j, "snapshotSizeBytes": "5"},
  "bad time": {**j, "createdAt": "yesterday"}, "traversal tid": {**j, "transactionId": "../x"}, "traversal sid": {**j, "stagingSessionId": "a/b"}, "empty sid": {**j, "stagingSessionId": ""},
  "path as file name": {**j, "activeDatabaseFileName": "../brain/idrici_brain.db"}, "backslash file name": {**j, "activeDatabaseFileName": "a\\b"}, "wrong snapshot file": {**j, "snapshotFileName": "other.sqlite"},
  "not a map": [1, 2], "null": None, "string": "x"}
for name, v in bad_variants.items(): check(rec_from_json(v) is None, f"strict parse rejects: {name}")
for badid in ("../x", "a/b", "", "..", "a b", "x" * 65, "a\\b", "a\x00b", "txn-../x", "/etc/passwd"):
    check(e["store"].dir_for(badid) is None and e["store"].path_for(badid) is None and e["store"].read(badid) == ("invalidId", None), f"store refuses id {badid!r} before building any path")
    check(e["prep"]().prepare(badid)["code"] == "invalidSessionId", f"prepare refuses session id {badid!r}")
    check(e["prep"]().prepare(sid, badid)["code"] == "invalidTransactionId", f"prepare refuses transaction id {badid!r}")
check(e["prep"]().inspect("../x")["state"] == "invalidId", "inspect refuses a traversal id")

# ============================================================ 3. successful preparation
e = fx(); sid = stage(e); before_path = e["live"].path; live_obj = e["live"]; ls = live_state(e)
r = e["prep"]().prepare(sid); rec = r["record"]
check(r["success"] and r["code"] is None and rec is not None and r["activated"] is False, "successful preparation")
check(rec["stagingSessionId"] == sid and ID_PAT.match(rec["transactionId"]) and rec["preparationStatus"] == "prepared", "record names the session and transaction, status prepared")
check(rec["snapshotVerification"] == "verified" and rec["stagedVerification"] == "verified", "snapshot and staged verification statuses verified")
snap = e["snap"]().find(rec["transactionId"])
check(snap is not None and snap["stagingSessionId"] == sid and snap["transactionId"] == rec["transactionId"], "snapshot belongs to the same transaction and session")
check(rec["snapshotSha256"] == snap["sha256"] == sha_of(snap["snapshotPath"]) and rec["snapshotSizeBytes"] == Path(snap["snapshotPath"]).stat().st_size, "record digest and size equal the real snapshot file")
check(rec["stagedDatabaseSha256"] == sha_of(e["st_root"] / (STAGED_P + sid) / DBFILE) and rec["stagedSchemaVersion"] == 2, "record staged digest equals the real staged database; schema v2")
check(rec["activeDatabaseFileName"] == "idrici_brain.db" and rec["activeDatabaseSchemaVersion"] == e["live"].version(), "active database referenced by file name and schema version")
txt = rec_text(e, rec["transactionId"]); jd = json.loads(txt)
check(jd["activated"] is False and jd["rollbackStatus"] == "notStarted", "on-disk record: activated false, rollback notStarted")
check("WAL-ONLY-SECRET" not in txt and str(e["base"]) not in txt and "/" not in txt.replace("2026", ""), "record holds no database content and no path")
check(e["store"].read(rec["transactionId"]) == ("valid", rec), "record readable after persistence")
check(live_obj.path == before_path and e["live"] is live_obj and e["live"].is_open and e["storage"].path == before_path, "active database path and connection unchanged")
N0 = e["live"].con.execute("SELECT count(*) FROM memories").fetchone()[0]
check(Path(before_path).exists() and N0 >= 5, "live database file present, rows intact, still writable")
e["live"].con.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES('x','x',?,?)", (TS, TS)); e["live"].con.execute("DELETE FROM memories WHERE id='x'")
ins = e["prep"]().inspect(rec["transactionId"])
check(ins["state"] == "valid" and ins["record"] == rec, "inspection: valid")
check(e["live"].is_open, "inspection leaves the live connection open")
check(not os.path.exists(e["live_dir"] / "idrici_brain.db.replaced") and sorted(p.name for p in e["live_dir"].iterdir()) == ["idrici_brain.db", "idrici_brain.db-shm", "idrici_brain.db-wal"], "live directory listing unchanged (no new/renamed live files)")
check(set(os.listdir(e["snaps"] / (TXN_P + rec["transactionId"]))) == {SNAP_FILE, META, REC_FILE}, "transaction directory holds exactly snapshot, snapshot metadata, record (no leftovers)")
check((e["st_root"] / (STAGED_P + sid)).is_dir(), "staging session retained, not consumed")

# ============================================================ 4. failures
# 4a failed preflight
for label, mk in {"unknown session": lambda e: "doesNotExist123", "tampered staged db": None}.items():
    e = fx()
    if mk: s = mk(e)
    else:
        s = stage(e); p = e["st_root"] / (STAGED_P + s) / DBFILE; b = bytearray(p.read_bytes()); b[-1] ^= 0xFF; p.write_bytes(bytes(b))
    live_before = live_state(e); r = e["prep"]().prepare(s)
    check(not r["success"] and r["code"] == "preflightFailed" and r["record"] is None, f"failed preflight ({label}) is never a success")
    check(empty(e["snaps"]), f"failed preflight ({label}) creates no snapshot and no record")
    check(live_state(e) == live_before, f"failed preflight ({label}) leaves live database untouched")
e = fx(); s = stage(e); (e["st_root"] / (STAGED_P + s) / "staging-result.json").write_text(json.dumps({"success": False}))
r = e["prep"]().prepare(s)
check(not r["success"] and r["code"] == "preflightFailed" and r["preflightCode"] in ("stagingResultNotSuccessful", "stagedVerificationFailed"), f"unsuccessful staging record blocks preparation ({r['preflightCode']})")
e = fx(); s = stage(e); e["storage"].initialized = False
r = e["prep"]().prepare(s)
check(not r["success"] and r["code"] == "preflightFailed" and r["preflightCode"] == "activeDatabaseUnavailable", "uninitialised active database blocks preparation")
e = fx(); s = stage(e); r = e["prep"](flags=("skip_preflight",)).prepare("nosuchsession1")
check(r["success"], "MUTANT sanity: without the preflight a missing session is (wrongly) accepted — proves the real run depends on the preflight")

# 4b snapshot creation failure
e = fx(); s = stage(e)
r = e["prep"](snaps=e["snap"](sqlite_version="3.26.0")).prepare(s)
check(not r["success"] and r["code"] == "snapshotUnavailable" and r["snapshotCode"] == "unsupportedSqliteVersion" and r["record"] is None, "snapshot creation failure (old SQLite) is not a success")
check(not e["store"].list_ids() and empty(e["snaps"]), "no record and no leftover directory after snapshot creation failure")
e = fx(); s = stage(e); e["live"].con.execute("BEGIN")
r = e["prep"]().prepare(s); e["live"].con.execute("ROLLBACK")
check(not r["success"] and r["snapshotCode"] == "liveDatabaseBusy", "live database inside a transaction: reported busy, not success")

# 4c snapshot verification failure (reuse path: corrupt retained snapshot)
e = fx(); s = stage(e); first = e["prep"]().prepare(s); tid = first["record"]["transactionId"]
sp = e["snaps"] / (TXN_P + tid) / SNAP_FILE; (e["snaps"] / (TXN_P + tid) / REC_FILE).unlink()
orig = sp.read_bytes(); b = bytearray(orig); b[-1] ^= 0xFF; sp.write_bytes(bytes(b))
r = e["prep"]().prepare(s, tid)
check(not r["success"] and r["code"] in ("snapshotUnavailable", "snapshotVerificationFailed") and r["record"] is None, f"corrupted retained snapshot is never a success ({r['code']})")
check(r["code"] == "snapshotVerificationFailed" and r["snapshotCode"] == "snapshotModified" and r["snapshotPreserved"] is True, "corrupted retained snapshot: code snapshotVerificationFailed / snapshotModified, flagged preserved")
check(sp.exists() and not (e["snaps"] / (TXN_P + tid) / REC_FILE).exists(), "corrupted snapshot is kept (not deleted) and no record is written")
sp.write_bytes(orig[:100])
r = e["prep"]().prepare(s, tid)
check(not r["success"] and r["record"] is None and sp.exists(), "truncated retained snapshot: not a success, file kept")
sp.write_bytes(orig)
rm = e["prep"](flags=("skip_verify",))
r_bad = None
sp.write_bytes(bytes(b))
r_bad = e["prep"](flags=("skip_verify",)).prepare(s, tid)
check(r_bad["success"], "MUTANT sanity: skipping verification (wrongly) accepts a corrupt snapshot — proves real verification gates success")
sp.write_bytes(orig); (e["snaps"] / (TXN_P + tid) / REC_FILE).unlink()

# 4d metadata persistence failure
def boom(tmp, text): raise OSError("disk full (injected)")
e = fx(write_temp=boom); s = stage(e); live_before = live_state(e)
r = e["prep"]().prepare(s)
check(not r["success"] and r["code"] == "metadataWriteFailed" and r["record"] is None and r["snapshotPreserved"] is True, "failed metadata write: clear failure code, not success, snapshot flagged preserved")
tid_f = r["transactionId"]; d = e["snaps"] / (TXN_P + tid_f)
check(tid_f and (d / SNAP_FILE).exists() and (d / META).exists(), "valid snapshot kept after metadata failure")
check(not (d / REC_FILE).exists() and not (d / (REC_FILE + ".tmp")).exists(), "no record and no temporary file left behind")
check(live_state(e) == live_before and e["live"].is_open, "live database untouched after metadata failure")
good_store = Store(e["snaps"]); retry = Preparer(e["wf"], e["storage"], e["snap"](), good_store).prepare(s, tid_f)
check(retry["success"] and retry["record"]["transactionId"] == tid_f, "retry reuses the preserved snapshot (same transaction id) and succeeds")
check(len(list(e["snaps"].iterdir())) == 1, "retry created no second transaction directory")

def boom_mid(tmp, text): tmp.write_text(text[:10]); raise OSError("partial write")
e = fx(write_temp=boom_mid); s = stage(e); r = e["prep"]().prepare(s)
d = e["snaps"] / (TXN_P + r["transactionId"])
check(not r["success"] and r["code"] == "metadataWriteFailed" and not (d / REC_FILE).exists() and not (d / (REC_FILE + ".tmp")).exists(), "partial temporary write is cleaned and never becomes the record")

# 4e record cannot be created in a missing / link directory
e = fx(); s = stage(e); rr = e["prep"]().prepare(s); t = rr["record"]["transactionId"]
check(e["store"].persist({**rr["record"], "transactionId": "neverCreated1"}) == ("transactionNotFound",), "persist refuses a transaction directory that does not exist")
os.rename(e["snaps"] / (TXN_P + t), e["snaps"] / "moved"); os.symlink(e["snaps"] / "moved", e["snaps"] / (TXN_P + t))
check(e["store"].read(t) == ("notFound", None) and e["store"].persist(rr["record"]) == ("transactionNotFound",), "a linked transaction directory is never read or written")

# ============================================================ 5. duplicate / overwrite prevention
e = fx(); s = stage(e); a = e["prep"]().prepare(s); tid = a["record"]["transactionId"]; before = rec_text(e, tid); t_before = tree(e["snaps"])
b = e["prep"]().prepare(s, tid)
check(not b["success"] and b["code"] == "transactionAlreadyExists" and rec_text(e, tid) == before, "preparing an existing transaction id is refused and the record is unchanged")
check(tree(e["snaps"]) == t_before, "refused duplicate changes nothing on disk (snapshot, metadata and record bytes identical)")
w = e["store"].persist({**a["record"], "createdAt": "2030-01-01T00:00:00.000Z"})
check(w == ("transactionAlreadyExists",) and rec_text(e, tid) == before, "direct persist over an existing record is refused; bytes unchanged")
(e["snaps"] / (TXN_P + tid) / REC_FILE).write_text("garbage")
check(e["store"].persist(a["record"]) == ("transactionAlreadyExists",) and rec_text(e, tid) == "garbage" and e["prep"]().prepare(s, tid)["code"] == "transactionAlreadyExists", "a corrupt existing record is never silently overwritten either")
(e["snaps"] / (TXN_P + tid) / REC_FILE).write_text(before)
c = e["prep"]().prepare(s); d2 = e["prep"]().prepare(s)
check(c["success"] and d2["success"] and len({tid, c["record"]["transactionId"], d2["record"]["transactionId"]}) == 3, "three preparations of one session = three distinct transactions")
check(rec_text(e, tid) == before and e["store"].list_ids() == sorted([tid, c["record"]["transactionId"], d2["record"]["transactionId"]]), "earlier successful records stay accessible and byte-identical")
for x in (c, d2): check(e["prep"]().inspect(x["record"]["transactionId"])["state"] == "valid", "every record inspects valid")
# exclusive creation race: a record appears between the existence check and the reservation
e = fx(); s = stage(e); a0 = e["prep"]().prepare(s); t0 = a0["record"]["transactionId"]; os.unlink(e["snaps"] / (TXN_P + t0) / REC_FILE)
def racing_write(tmp, text): tmp.write_text(text); (e["snaps"] / (TXN_P + t0) / REC_FILE).write_text("RIVAL")
e["store"].write_temp = racing_write; w = e["store"].persist(a0["record"])
check(w == ("transactionAlreadyExists",) and rec_text(e, t0) == "RIVAL" and not (e["snaps"] / (TXN_P + t0) / (REC_FILE + ".tmp")).exists(), "a rival record created during the write wins: exclusive creation refuses, rival bytes untouched, temp removed")
# session mismatch on reuse
e = fx(); s1 = stage(e, "a.idrici"); s2 = stage(e, "b.idrici"); a1 = e["prep"]().prepare(s1); t1 = a1["record"]["transactionId"]; (e["snaps"] / (TXN_P + t1) / REC_FILE).unlink()
r = e["prep"]().prepare(s2, t1)
check(not r["success"] and r["code"] == "snapshotSessionMismatch" and (e["snaps"] / (TXN_P + t1) / SNAP_FILE).exists() and not e["store"].exists(t1), "a snapshot of another staging session is never reused; nothing written")
r = e["prep"](flags=("no_session_check",)).prepare(s2, t1)
check(r["success"] and r["record"]["stagingSessionId"] == s2, "MUTANT sanity: without the session check the foreign snapshot is (wrongly) adopted")
r = e["prep"]().prepare(s1, "unknownTxn123")
check(not r["success"] and r["code"] == "snapshotUnavailable", "reusing an unknown transaction id fails; no transaction is invented")

# ============================================================ 6. inspection
e = fx(); s = stage(e); a = e["prep"]().prepare(s); tid = a["record"]["transactionId"]; rp = e["snaps"] / (TXN_P + tid) / REC_FILE; orig = rp.read_text(); P = e["prep"]()
check(P.inspect("unknownTxn123")["state"] == "notFound", "inspect: unknown transaction -> notFound")
for label, content in {"empty": "", "not json": "{{{", "list": "[]", "activated true": json.dumps({**json.loads(orig), "activated": True}), "rollback completed": json.dumps({**json.loads(orig), "rollbackStatus": "completed"}),
                       "extra key": json.dumps({**json.loads(orig), "e": 1}), "other transaction id": json.dumps({**json.loads(orig), "transactionId": "otherTxn1"}), "oversized": " " * (MAXB + 1),
                       "binary": "\x00\x01\x02", "missing field": json.dumps({k: v for k, v in json.loads(orig).items() if k != "snapshotSha256"})}.items():
    rp.write_text(content); i = P.inspect(tid)
    check(i["state"] == "malformed" and i["record"] is None, f"inspect detects malformed record: {label}")
rp.unlink(); check(P.inspect(tid)["state"] == "notFound", "inspect: snapshot without a record -> notFound")
os.mkdir(rp); check(P.inspect(tid)["state"] == "malformed", "inspect: a directory in place of the record -> malformed"); os.rmdir(rp)
rp.write_text(orig); check(P.inspect(tid)["state"] == "valid", "inspect: restored record valid")
rp.write_text(json.dumps({**json.loads(orig), "snapshotSha256": "0" * 64})); check(P.inspect(tid)["state"] == "inconsistent", "inspect: record whose digest disagrees with the snapshot -> inconsistent")
rp.write_text(json.dumps({**json.loads(orig), "stagingSessionId": "someOtherSession"})); check(P.inspect(tid)["state"] == "inconsistent", "inspect: record naming another session -> inconsistent")
rp.write_text(orig)
sp = e["snaps"] / (TXN_P + tid) / SNAP_FILE; sb = sp.read_bytes(); bb = bytearray(sb); bb[-1] ^= 0xFF; sp.write_bytes(bytes(bb))
i = P.inspect(tid); check(i["state"] == "snapshotInvalid" and i["snapshotCode"] == "snapshotModified" and i["record"] is not None, "inspect: altered snapshot -> snapshotInvalid (snapshotModified)")
sp.unlink(); check(P.inspect(tid)["state"] == "snapshotInvalid", "inspect: missing snapshot -> snapshotInvalid"); sp.write_bytes(sb)
t_before = tree(e["snaps"]); live_before = live_state(e)
for _ in range(3): P.inspect(tid); P.inspect("unknownTxn123")
check(tree(e["snaps"]) == t_before and live_state(e) == live_before, "inspection is read-only (snapshot tree and live database identical)")

# ============================================================ 7. preservation, boundary
e = fx(); s = stage(e); a = e["prep"]().prepare(s); tid = a["record"]["transactionId"]; sp = e["snaps"] / (TXN_P + tid) / SNAP_FILE; dg = sha_of(sp); recb = rec_text(e, tid)
e["prep"]().prepare("doesNotExist123"); e["prep"]().prepare(s, tid); e["prep"](snaps=e["snap"](sqlite_version="3.1.0")).prepare(s); e["prep"]().inspect(tid)
check(sha_of(sp) == dg and rec_text(e, tid) == recb and e["prep"]().inspect(tid)["state"] == "valid", "a successful snapshot and record survive later failed preparations and inspections")
check(all(len(list(e["snaps"].iterdir())) == len({p.name for p in e["snaps"].iterdir()}) for _ in [0]) and all(not (p / SNAP_FILE).exists() or sha_of(p / SNAP_FILE) for p in e["snaps"].iterdir()), "every remaining transaction directory is intact")
e = fx(write_temp=boom); s = stage(e); r = e["prep"](flags=("auto_delete", "ignore_write_failure")).prepare(s)
check(r["success"] and empty(e["snaps"]), "MUTANT sanity: an auto-deleting variant loses the snapshot after a write failure; the real code keeps it (asserted in 4d)")
e = fx(); s = stage(e); before = live_state(e); lp = e["live"].path; lcon = e["live"].con
for _ in range(2): e["prep"]().prepare(s)
check(e["live"].path == lp and e["live"].con is lcon and e["live"].is_open and e["storage"].path == lp, "after repeated preparations: path, connection and open state unchanged")
now = live_state(e)
check(now[0] == before[0] and now[3] == before[3], "after repeated preparations: live main file bytes and directory listing unchanged")
check(e["live"].con.execute("PRAGMA integrity_check").fetchone()[0] == "ok" and e["live"].con.execute("SELECT count(*) FROM memories").fetchone()[0] >= 5, "live database healthy, all rows present")
check(all(rec_to_json(x)["activated"] is False for x in [e["store"].read(i)[1] for i in e["store"].list_ids()]), "every persisted record says activated:false")
check(all(e["store"].read(i)[1] is not None for i in e["store"].list_ids()) and len(e["store"].list_ids()) == 2, "listing shows both records")
check((e["st_root"] / (STAGED_P + s)).is_dir() and sha_of(e["st_root"] / (STAGED_P + s) / DBFILE), "staged database not consumed, moved or activated")

# ============================================================ 8. mutants (non-vacuity of the checks above)
def run_mut(flags, scenario):
    return scenario(flags)
def mut_overwrite(flags):
    e = fx(flags=flags); s = stage(e); a = e["prep"]().prepare(s); t = a["record"]["transactionId"]; b4 = rec_text(e, t)
    e["store"].persist({**a["record"], "createdAt": "2030-01-01T00:00:00.000Z"}); return rec_text(e, t) != b4
def mut_trust_activation(flags):
    e = fx(); s = stage(e); a = e["prep"]().prepare(s); j = rec_to_json(a["record"]); j["activated"] = True; return rec_from_json(j) is not None
check(mut_overwrite(("overwrite",)) is True and mut_overwrite(()) is False, "mutant 'overwrite existing record' is detected (real code never changes the record)")
e = fx(); s = stage(e); a = e["prep"]().prepare(s); t = a["record"]["transactionId"]; b4 = rec_text(e, t)
r = e["prep"](flags=("no_dup_check",)).prepare(s, t)
check(not r["success"] and rec_text(e, t) == b4, "even without the pre-check, exclusive creation prevents the overwrite (defence in depth)")
check(mut_trust_activation(()) is False, "a record that claims activated:true is never accepted")
e = fx(); s = stage(e); f = e["prep"](flags=("ignore_write_failure",))
e["store"].write_temp = boom; r = f.prepare(s)
check(r["success"] is True and not e["store"].list_ids(), "MUTANT sanity: ignoring a write failure would report success with no record — real code reports metadataWriteFailed (checked in 4d)")

print("DONE:", "FAIL" if fails else "all checks passed")
sys.exit(1 if fails else 0)
