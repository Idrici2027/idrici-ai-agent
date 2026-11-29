#!/usr/bin/env python3
"""Part 3C3-B2-2A — verification of the PREFLIGHT FOUNDATION (transaction metadata, staging file,
safety snapshot, live database identification) against REAL files, REAL staging sessions, REAL safety
snapshots, REAL symbolic links and a REAL WAL-mode SQLite live database.

What this is:
  * Constants / enum names / reused symbols are EXTRACTED from android_app/lib/backup/backup_preflight_foundation.dart.
  * `Guard` and `Foundation` below are TRANSCRIPTIONS of that Dart file (same steps, same order, same codes).
  * The A1 snapshot engine, A2 record store, B1-A journal functions and the B1-B journal store are the EXISTING
    transcriptions, loaded, not recopied.
What this is NOT: it does not compile or run the Dart code (no Dart/Flutter SDK available), and it says nothing
about Android file-system behaviour beyond the Linux/POSIX host it ran on.
Usage: python3 tools/check_preflight_foundation.py
"""
import contextlib, io, json, os, re, shutil, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib/backup"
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

JS = load("check_activation_journal_store.py", "\n# ============================================================ 1. static contract (extracted from the Dart source)\n")
A2 = JS["A2"]
jfx, JStore = JS["jfx"], JS["JStore"]
ID_PAT, TXN_P, SNAP_FILE, META, REC_FILE, JFILE = (JS[k] for k in ("ID_PAT", "TXN_P", "SNAP_FILE", "META", "REC_FILE", "JFILE"))
SnapEngine, DBFILE, STAGED_P, Storage, Live = (A2[k] for k in ("SnapEngine", "DBFILE", "STAGED_P", "Storage", "Live"))
STAGING_META = "staging-session.json"
S1 = JS["S1TS"]

# ---------------------------------------------------------------- 1. extraction from the Dart source
src = (LIB / "backup_preflight_foundation.dart").read_text()
code = "\n".join(l for l in src.splitlines() if not l.strip().startswith("//"))
def enum(name):
    body = re.search(r"enum %s \{([^}]*)\}" % name, code).group(1)
    return [c.strip() for c in body.replace("\n", " ").split(",") if c.strip()]
CODES = enum("PreflightFoundationCode"); VERDICTS = enum("PreflightPathVerdict")
SECTIONS = enum("PreflightSection"); STATUSES = enum("PreflightCheckStatus"); EXPECTED = enum("PreflightExpectedType")
MAXMETA = eval(re.search(r"kMaxPreflightMetadataBytes = ([\d* ]+);", code).group(1))

check(VERDICTS == ["ok", "invalidPath", "traversal", "outsideApproved", "linkNotAllowed", "notFound", "wrongType", "resolvesOutside", "error"], "9 path verdicts as documented")
check(SECTIONS == ["transaction", "staging", "snapshot", "liveDatabase"] and STATUSES == ["passed", "failed", "notEvaluated"] and EXPECTED == ["file", "directory"], "4 sections, 3 statuses, 2 expected types")
check(len(CODES) == 33 and len(set(CODES)) == 33, f"33 distinct foundation codes (found {len(CODES)})")
check(MAXMETA == 16384, "metadata size cap 16 KiB")
for sym in ("isValidRestoreIdentifier", "kLiveSnapshotFileName", "kLiveSnapshotMetadataFileName", "kTransactionPrefix", "kStagedDatabaseFileName", "kStagedPrefix", "kStagingSessionFileName",
            "ActivationJournalStore", "ActivationJournalStoreCode", "RestoreTransactionStore", "RestoreTransactionRecord", "LiveDatabaseSnapshotEngine", "StagedBackup", "ActivationRejectionReason", "BrainStorage"):
    check(re.search(r"\b%s\b" % sym, src.split("// Part 3C3-B2-2A")[0]) is not None, f"reuses existing symbol {sym} (imported, not redefined)")
check(not re.search(r"^(class|enum) (RestoreTransaction|ActivationJournal|ActivationReadiness|LiveDatabaseSnapshot|StagedBackup|BrainStorage)\w*", code, re.M), "no duplicate model of an existing contract")
TRUTH = {"staging": (STAGING_META, DBFILE), "snapshot": (SNAP_FILE, META)}
dart_names = {
    "kStagingSessionFileName": re.search(r"const String kStagingSessionFileName = '([^']+)'", (LIB / "backup_staging.dart").read_text()).group(1),
    "kStagedDatabaseFileName": re.search(r"const String kStagedDatabaseFileName = '([^']+)'", (LIB / "backup_staging.dart").read_text()).group(1),
}
check(dart_names["kStagingSessionFileName"] == STAGING_META and dart_names["kStagedDatabaseFileName"] == DBFILE, "reused staging file names extracted from backup_staging.dart")

# static guards: read-only, no SQLite, no hashing, no activation
check(not re.search(r"\.(writeAs\w+|rename\w*|delete\w*|create\w*|copy\w*|execute|prepare|setLastModified\w*)\(", code), "no write/rename/delete/create/copy/SQL call")
check("sqlite3" not in code and "BrainDatabase" not in code and "sha256" not in code.lower() and "crypto" not in code, "no sqlite3, no BrainDatabase, no hashing, no crypto")
check("backup_restore_preflight" not in code and "backup_staging_workflow" not in code and "ActivationReadiness." not in code and "ActivationReadiness(" not in code, "no preflight, staging workflow or readiness builder reference")
check(not re.search(r"\b(activate|rollback|restore|replace|migrate|checkpoint|vacuum)\w*\s*\(", code.replace("isValidRestoreIdentifier(", "")), "no method that activates, restores, replaces, rolls back or migrates")
check(not re.search(r"\bprint\(|debugPrint|log\(", code), "no logging")
check(code.count("bool get modifiedAnything => false;") == 2 and code.count("bool get activated => false;") == 2, "base result (inherited by the 4 section results) and report hard-wire modifiedAnything == false and activated == false")
check("followLinks: false" in code and code.count("followLinks: false") >= 2, "file system is queried without following links")
check("openSync()" in code and "FileMode.write" not in code and "FileMode.append" not in code, "files are only opened for reading")
check("readSync(16)" in code, "readability probe reads 16 bytes (same rule as A1 `_canRead`)")

# ---------------------------------------------------------------- 2. transcription
def strictly_inside(r, c): return len(c) > len(r) and c[:len(r)] == r
def join(segs): return "/" + "/".join(segs)

class Guard:
    def __init__(self, flags=()): self.f = set(flags)
    def split(self, path):
        if not path or "\x00" in path or not os.path.isabs(path): return (None, "invalidPath")
        out = []
        for s in path.split("/"):
            if s in ("", "."): continue
            if s == "..":
                if "weak_guard" in self.f: out.append(s); continue          # MUTANT: '..' kept as a segment
                return (None, "traversal")
            out.append(s)
        if not out: return (None, "invalidPath")
        return (out, None)
    def root_segs(self, root): return self.split(str(root))[0]
    def lexical(self, root, cand):
        r = self.root_segs(root)
        if r is None: return "invalidPath"
        c, p = self.split(cand)
        if c is None: return p
        return "ok" if strictly_inside(r, c) else "outsideApproved"
    def check(self, root, cand, expected):
        try:
            lx = self.lexical(root, cand)
            if lx != "ok": return lx
            rs = self.root_segs(root); cs = self.split(cand)[0]; rp = join(rs)
            if not os.path.lexists(rp): return "notFound"
            if os.path.islink(rp): return "linkNotAllowed"
            if not os.path.isdir(rp): return "wrongType"
            for i in range(len(rs) + 1, len(cs) + 1):
                p = join(cs[:i])
                if not os.path.lexists(p): return "notFound"
                if os.path.islink(p) and "follow_links" not in self.f: return "linkNotAllowed"
                last = i == len(cs)
                ok = os.path.isfile(p) if (last and expected == "file") else os.path.isdir(p)
                if not ok: return "wrongType"
            if "weak_guard" not in self.f and "follow_links" not in self.f:
                rr = os.path.realpath(rp); leaf = os.path.realpath(join(cs))
                if leaf != rr + "/" + "/".join(cs[len(rs):]): return "resolvesOutside"
            return "ok"
        except Exception: return "error"

def R(section, code=None, **kw):
    status = "failed" if code else kw.pop("status", "passed")
    return dict(section=section, status=status, code=code, modifiedAnything=False, activated=False, **kw)

def staged_from_json(j):
    try:
        if not isinstance(j, dict): return None
        if j.get("stagingFormatVersion") != 1 or j.get("databaseFile") != DBFILE or j.get("activated") is not False: return None
        for k in ("sessionId", "backupId", "brainId", "databaseSha256", "stagedAt"):
            if not isinstance(j[k], str): return None
        for k in ("sourceSchemaVersion", "formatVersion", "databaseSizeBytes"):
            if not isinstance(j[k], int) or isinstance(j[k], bool): return None
        return j
    except Exception: return None

def can_read(path):
    try:
        with open(path, "rb") as f: return len(f.read(16)) == 16
    except OSError: return False

def read_json(path):
    n = os.path.getsize(path)
    if n == 0 or n > MAXMETA: raise ValueError("size")
    return json.loads(Path(path).read_bytes().decode("utf-8"))

class Foundation:
    def __init__(self, e, live_dir=None, storage=None, flags=(), journals=None):
        self.e, self.f = e, set(flags); self.g = Guard(flags)
        self.tx = e["store"]; self.js = journals or JStore(e["store"])
        self.snaps = SnapEngine(e["snaps"], live_dir or e["live_dir"], e["st_root"])
        self.staging_root = e["st_root"]; self.storage = storage or e["storage"]

    def run(self, tid):
        tx = self.check_transaction(tid); rec = tx.get("record")
        if rec is None: st, sn = R("staging", status="notEvaluated"), R("snapshot", status="notEvaluated")
        else: st, sn = self.check_staging(rec), self.check_snapshot(rec)
        lv = self.live(record=rec)
        res = [tx, st, sn, lv]
        return dict(transactionId=tid, transaction=tx, staging=st, snapshot=sn, liveDatabase=lv, results=res,
                    foundationPassed=all(r["status"] == "passed" for r in res), failures=[r for r in res if r["status"] == "failed"], modifiedAnything=False, activated=False)

    # --- A
    def check_transaction(self, tid):
        T = "transaction"
        try:
            if not ID_PAT.match(tid): return R(T, "invalidTransactionId")
            d = os.path.abspath(str(self.tx.dir_for(tid)))
            loc = self.g.check(str(self.tx.root), d, "directory")
            if loc == "notFound": return R(T, "transactionMetadataMissing")
            if loc != "ok": return R(T, "transactionPathUnsafe")
            st, rec = self.tx.read(tid)
            if rec is None:
                if st == "invalidId": return R(T, "invalidTransactionId")
                if st == "notFound": return R(T, "transactionMetadataMissing")
                return R(T, "transactionMetadataInvalid")
            if A2["problem"](rec) is not None or rec["transactionId"] != tid: return R(T, "transactionMetadataInvalid")
            temp = self.js.has_temp(tid)
            jc, j = self.js.read(tid)
            if jc:
                if jc == "journalNotFound": return R(T, record=rec, journalPresent=False, journalState=None, journalTempPresent=temp)
                if jc == "unsafeLocation": return R(T, "journalPathUnsafe", record=rec, journalPresent=False, journalState=None, journalTempPresent=temp)
                if jc in ("journalMalformed", "journalUnsupportedVersion"): return R(T, "journalInvalid", record=rec, journalPresent=True, journalState=None, journalTempPresent=temp)
                if jc in ("journalTransactionMismatch", "journalRecordMismatch"): return R(T, "journalInconsistent", record=rec, journalPresent=True, journalState=None, journalTempPresent=temp)
                return R(T, "transactionMetadataInvalid", record=None, journalPresent=False, journalState=None, journalTempPresent=temp)
            state = j["state"]
            blocked = {"prepared": None, "activated": "transactionCompleted", "rolledBack": "transactionClosed", "rollbackFailed": "transactionClosed",
                       "activationStarted": "transactionStateNotPermitted", "verificationFailed": "transactionStateNotPermitted", "rollbackStarted": "transactionStateNotPermitted"}[state]
            if "ignore_state" in self.f: blocked = None                                   # MUTANT: state not examined
            return R(T, blocked, record=rec, journalPresent=True, journalState=state, journalTempPresent=temp)
        except Exception: return R(T, "internalError")

    # --- B
    def check_staging(self, rec, candidate=None):
        S = "staging"
        def F(c): return R(S, c, stagedDatabasePath=None, stagedSizeBytes=None)
        try:
            sid = rec["stagingSessionId"]
            if not ID_PAT.match(sid): return F("stagingSessionInvalid")
            root = str(self.staging_root)
            if self.g.root_segs(root) is None: return F("stagingPathUnauthorized")
            sdir = root.rstrip("/") + "/" + STAGED_P + sid; expected = sdir + "/" + DBFILE
            cand = candidate if candidate is not None else expected
            if self.g.lexical(root, cand) != "ok": return F("stagingPathUnauthorized")
            if "no_exact" not in self.f and self.g.split(cand)[0] != self.g.split(expected)[0]: return F("stagingPathUnauthorized")
            target = cand if "no_exact" in self.f else expected                           # MUTANT no_exact: trusts the caller's path
            v = self.g.check(root, target, "file")
            if v == "notFound": return F("stagedFileMissing")
            if v == "wrongType": return F("stagedFileNotRegular")
            if v != "ok": return F("stagingPathUnauthorized")
            if not can_read(target): return F("stagedFileUnreadable")
            size = os.path.getsize(target)
            mp = sdir + "/" + STAGING_META
            mv = self.g.check(root, mp, "file")
            if mv == "notFound": return F("stagingMetadataMissing")
            if mv == "wrongType": return F("stagingMetadataInvalid")
            if mv != "ok": return F("stagingPathUnauthorized")
            try: meta = staged_from_json(read_json(mp))
            except Exception: return F("stagingMetadataInvalid")
            if meta is None: return F("stagingMetadataInvalid")
            if meta["sessionId"] != sid or meta["databaseSizeBytes"] != size: return F("stagingMetadataMismatch")
            return R(S, stagedDatabasePath=target, stagedSizeBytes=size)
        except Exception: return F("internalError")

    # --- C
    def check_snapshot(self, rec):
        S = "snapshot"
        def F(c): return R(S, c, snapshotPath=None, snapshotSizeBytes=None)
        try:
            tid = rec["transactionId"]
            if not ID_PAT.match(tid): return F("snapshotMetadataInvalid")
            root = str(self.snaps.root)
            a, b = self.g.root_segs(root), self.g.root_segs(str(self.tx.root))
            if a is None or b is None or a != b: return F("snapshotPathUnauthorized")
            d = root.rstrip("/") + "/" + TXN_P + tid; sf = d + "/" + SNAP_FILE; mf = d + "/" + META
            dv = self.g.check(root, d, "directory")
            if dv == "notFound": return F("snapshotMissing")
            if dv != "ok": return F("snapshotPathUnauthorized")
            fv = self.g.check(root, sf, "file")
            if fv == "notFound": return F("snapshotMissing")
            if fv == "wrongType": return F("snapshotFileInvalid")
            if fv != "ok": return F("snapshotPathUnauthorized")
            mv = self.g.check(root, mf, "file")
            if mv == "notFound": return F("snapshotMetadataMissing")
            if mv == "wrongType": return F("snapshotMetadataInvalid")
            if mv != "ok": return F("snapshotPathUnauthorized")
            try: raw = read_json(mf)
            except Exception: return F("snapshotMetadataInvalid")
            if isinstance(raw, dict):
                declared = raw.get("transactionId")
                if isinstance(declared, str) and declared != tid: return F("snapshotTransactionMismatch")
            found = self.snaps.find(tid)
            if found is None: return F("snapshotMetadataInvalid")
            if found["transactionId"] != tid: return F("snapshotTransactionMismatch")
            if "no_session_check" not in self.f and found["stagingSessionId"] != rec["stagingSessionId"]: return F("snapshotSessionMismatch")
            if found["sizeBytes"] != rec["snapshotSizeBytes"] or found["liveDatabaseFileName"] != rec["activeDatabaseFileName"]: return F("snapshotRecordMismatch")
            return R(S, snapshotPath=sf, snapshotSizeBytes=found["sizeBytes"])
        except Exception: return F("internalError")

    # --- D
    def live(self, record=None):
        L = "liveDatabase"
        def F(c): return R(L, c, identification=None)
        try:
            st = self.storage
            path = st.path
            if not st.initialized or path is None: return F("liveDatabaseUnavailable")
            try:
                if st.database_raises: raise RuntimeError("not ready")
                is_open, cpath = st.live.is_open, st.live.path
            except Exception: return F("liveDatabaseUnavailable")
            if not is_open or cpath is None or cpath != path: return F("liveDatabaseUnavailable")
            live_dir = str(self.snaps.live_dir)
            lx = self.g.lexical(live_dir, path)
            if lx in ("invalidPath", "traversal"): return F("liveDatabasePathInvalid")
            if lx != "ok": return F("liveDatabasePathUnauthorized")
            rs, ps = self.g.root_segs(live_dir), self.g.split(path)[0]
            if len(ps) != len(rs) + 1: return F("liveDatabasePathUnauthorized")
            if self.g.lexical(str(self.staging_root), path) == "ok" or self.g.lexical(str(self.snaps.root), path) == "ok": return F("liveDatabasePathUnauthorized")
            v = self.g.check(live_dir, path, "file")
            if v == "notFound": return F("liveDatabaseMissing")
            if v == "wrongType": return F("liveDatabasePathInvalid")
            if v != "ok": return F("liveDatabasePathUnauthorized")
            if not can_read(path): return F("liveDatabaseUnreadable")
            name = ps[-1]
            if record is not None and record["activeDatabaseFileName"] != name: return F("liveDatabaseChanged")
            s = os.stat(path)
            if st.path != path: return F("liveDatabaseChanged")
            return R(L, identification=dict(path=path, fileName=name, sizeBytes=s.st_size, modifiedAtUtc=s.st_mtime))
        except Exception: return F("internalError")

# ---------------------------------------------------------------- fixtures
BASES = []
def mk(**kw):
    e = jfx(**kw); BASES.append(e["base"])
    e["F"] = lambda **k: Foundation(e, **k)
    e["tdir"] = lambda t=None: e["snaps"] / (TXN_P + (t or e["tid"]))
    e["sdir"] = e["st_root"] / (STAGED_P + e["sid"])
    return e
def tree(root):
    out = {}
    for p in sorted(Path(root).rglob("*")):
        if p.is_symlink(): out[str(p.relative_to(root))] = "link"
        elif p.is_file(): out[str(p.relative_to(root))] = A2["sha_of"](p)
    return out
def live_bytes(e): return Path(e["live"].path).read_bytes()
def rewrite(p, **kv):
    m = json.loads(Path(p).read_text()); m.update(kv); Path(p).write_text(json.dumps(m))
def relink(real, target):
    shutil.move(str(real), str(target)); os.symlink(target, real)
def code_of(r): return r["code"]
def rec_of(e): return e["rec"]

# ============================================================ A. transaction metadata
e = mk(); F = e["F"](); tid = e["tid"]
r = F.check_transaction(tid)
check(r["status"] == "passed" and r["record"]["transactionId"] == tid and r["journalPresent"] is False and r["journalState"] is None, "A1 valid transaction metadata (no journal yet) passes")
e["js"].create(tid, S1[0]); r = F.check_transaction(tid)
check(r["status"] == "passed" and r["journalPresent"] and r["journalState"] == "prepared", "A2 valid metadata with a prepared journal passes")

e = mk(); (e["tdir"]() / REC_FILE).unlink(); r = e["F"]().check_transaction(e["tid"])
check(code_of(r) == "transactionMetadataMissing" and r.get("record") is None, "A3 missing transaction metadata is reported")
e = mk(); check(code_of(e["F"]().check_transaction("txn-unknown")) == "transactionMetadataMissing", "A4 unknown transaction -> metadata missing")
e = mk(); (e["tdir"]() / REC_FILE).write_text('{"not":"a record"}')
check(code_of(e["F"]().check_transaction(e["tid"])) == "transactionMetadataInvalid", "A5 malformed metadata -> invalid")
e = mk(); good = (e["tdir"]() / REC_FILE).read_text(); d = json.loads(good); d["transactionId"] = "tzzzzzzz"; (e["tdir"]() / REC_FILE).write_text(json.dumps(d))
check(code_of(e["F"]().check_transaction(e["tid"])) == "transactionMetadataInvalid", "A6 metadata that names another transaction -> invalid")
e = mk(); F = e["F"]()
for bad in ["", "../x", "a/b", "..", "a b", "x" * 65, "a\x00b", "é", "a\\b", "../../etc/passwd"]:
    check(code_of(F.check_transaction(bad)) == "invalidTransactionId", f"A7 invalid transaction id {bad!r} refused before any path is built")
before = tree(e["base"]); F.check_transaction("../../x"); check(tree(e["base"]) == before, "A7b an invalid id touches nothing")

e = mk(); real = e["tdir"](); moved = e["base"] / "elsewhere_moved"; relink(real, moved)
check(code_of(e["F"]().check_transaction(e["tid"])) == "transactionPathUnsafe", "A8 a transaction directory that is a link is not followed")

e = mk(); js = e["js"]; tid = e["tid"]; js.create(tid, S1[0]); F = e["F"]()
js.advance(tid, "activationStarted", S1[1]); r = F.check_transaction(tid)
check(code_of(r) == "transactionStateNotPermitted" and r["journalState"] == "activationStarted", "A9a activationStarted -> state not permitted")
js.advance(tid, "activated", S1[2]); r = F.check_transaction(tid)
check(code_of(r) == "transactionCompleted", "A9b activated -> transaction completed")
js.advance(tid, "rollbackStarted", S1[3]); r = F.check_transaction(tid)
check(code_of(r) == "transactionStateNotPermitted", "A9c rollbackStarted -> state not permitted")
js.advance(tid, "rolledBack", S1[4]); r = F.check_transaction(tid)
check(code_of(r) == "transactionClosed" and r["record"] is not None, "A9d rolledBack -> transaction closed (record still reported)")
e = mk(); e["js"].create(e["tid"], S1[0]); e["js"].advance(e["tid"], "activationStarted", S1[1]); e["js"].advance(e["tid"], "verificationFailed", S1[2])
check(code_of(e["F"]().check_transaction(e["tid"])) == "transactionStateNotPermitted", "A9e verificationFailed -> state not permitted")
e = mk(); e["js"].create(e["tid"], S1[0]); e["js"].advance(e["tid"], "activationStarted", S1[1]); e["js"].advance(e["tid"], "activated", S1[2]); e["js"].advance(e["tid"], "rollbackStarted", S1[3]); e["js"].advance(e["tid"], "rollbackFailed", S1[4])
check(code_of(e["F"]().check_transaction(e["tid"])) == "transactionClosed", "A9f rollbackFailed -> transaction closed")

e = mk(); e["js"].create(e["tid"], S1[0]); rewrite(e["tdir"]() / JFILE, stagingSessionId="some-other-session")
check(code_of(e["F"]().check_transaction(e["tid"])) == "journalInconsistent", "A10 journal naming another session -> inconsistent")
e = mk(); e["js"].create(e["tid"], S1[0]); rewrite(e["tdir"]() / JFILE, transactionId="txn-other")
check(code_of(e["F"]().check_transaction(e["tid"])) == "journalInconsistent", "A11 journal naming another transaction -> inconsistent")
e = mk(); e["js"].create(e["tid"], S1[0]); rewrite(e["tdir"]() / JFILE, snapshotSha256="0" * 64)
check(code_of(e["F"]().check_transaction(e["tid"])) == "journalInconsistent", "A11b journal digest that no longer matches the record -> inconsistent")
e = mk(); e["js"].create(e["tid"], S1[0]); (e["tdir"]() / JFILE).write_text('{"x":1}')
check(code_of(e["F"]().check_transaction(e["tid"])) == "journalInvalid" and (e["tdir"]() / JFILE).read_text() == '{"x":1}', "A12 corrupted journal -> invalid, and it is not reset")
e = mk(); e["js"].create(e["tid"], S1[0]); jp = e["tdir"]() / JFILE; real = e["base"] / "j_real.json"; shutil.move(str(jp), str(real)); os.symlink(real, jp)
check(code_of(e["F"]().check_transaction(e["tid"])) == "journalPathUnsafe", "A13 a journal that is a link is not followed")
e = mk(); e["js"].create(e["tid"], S1[0]); Path(str(e["tdir"]() / JFILE) + ".tmp").write_text("partial")
r = e["F"]().check_transaction(e["tid"])
check(r["status"] == "passed" and r["journalTempPresent"] is True, "A14 an interrupted-write temp file is reported but does not fail the check")

# ============================================================ B. staging file
e = mk(); F = e["F"](); rec = rec_of(e)
sf = e["sdir"] / DBFILE
r = F.check_staging(rec)
check(r["status"] == "passed" and r["stagedDatabasePath"] == str(sf) and r["stagedSizeBytes"] == sf.stat().st_size, "B1 existing, readable staged file passes")
e = mk(); sf = e["sdir"] / DBFILE; sf.unlink(); check(code_of(e["F"]().check_staging(rec_of(e))) == "stagedFileMissing", "B2 missing staged file")
e = mk(); sf = e["sdir"] / DBFILE; sf.write_bytes(b"\x01\x02\x03"); check(code_of(e["F"]().check_staging(rec_of(e))) == "stagedFileUnreadable", "B3 file shorter than 16 readable bytes -> unreadable")
e = mk(); sf = e["sdir"] / DBFILE; os.chmod(sf, 0)
r = e["F"]().check_staging(rec_of(e)); os.chmod(sf, 0o644)
check(code_of(r) in ("stagedFileUnreadable", None) and (os.geteuid() == 0 or code_of(r) == "stagedFileUnreadable"), "B3b permission-denied file -> unreadable (running as root bypasses permissions: " + ("root" if os.geteuid() == 0 else "non-root") + ")")
e = mk(); stray = e["base"] / "elsewhere" / "brain-staged.sqlite"; stray.parent.mkdir(); stray.write_bytes((e["sdir"] / DBFILE).read_bytes())
check(code_of(e["F"]().check_staging(rec_of(e), str(stray))) == "stagingPathUnauthorized", "B4 path outside the approved staging directory -> unauthorized")
e = mk(); rec = rec_of(e); sd = str(e["sdir"])
for p in [sd + "/../" + STAGED_P + e["sid"] + "/" + DBFILE, str(e["st_root"]) + "/../elsewhere/x.sqlite", str(e["st_root"]) + "/" + STAGED_P + e["sid"] + "/../../brain/idrici_brain.db", "relative/path.sqlite", "", sd + "/\x00x"]:
    check(code_of(e["F"]().check_staging(rec, p)) == "stagingPathUnauthorized", f"B5 traversal / invalid candidate refused: {p!r}")
e = mk(); other = e["st_root"] / (STAGED_P + "other"); other.mkdir(); (other / DBFILE).write_bytes((e["sdir"] / DBFILE).read_bytes())
check(code_of(e["F"]().check_staging(rec_of(e), str(other / DBFILE))) == "stagingPathUnauthorized", "B6 another session's file inside the root -> unauthorized")
e = mk(); sf = e["sdir"] / DBFILE; real = e["base"] / "real.sqlite"; shutil.move(str(sf), str(real)); os.symlink(real, sf)
check(code_of(e["F"]().check_staging(rec_of(e))) == "stagingPathUnauthorized", "B7 staged file that is a link is not followed")
e = mk(); relink(e["sdir"], e["base"] / "moved_session")
check(code_of(e["F"]().check_staging(rec_of(e))) == "stagingPathUnauthorized", "B8 session directory that is a link is not followed")
e = mk(); real_root = e["base"] / "real_staging_root"; relink(e["st_root"], real_root)
check(code_of(e["F"]().check_staging(rec_of(e))) == "stagingPathUnauthorized", "B8b approved staging root that is a link -> unauthorized")
e = mk(); sf = e["sdir"] / DBFILE; sf.unlink(); sf.mkdir()
check(code_of(e["F"]().check_staging(rec_of(e))) == "stagedFileNotRegular", "B9 a directory where the file should be -> not regular")
e = mk(); mp = e["sdir"] / STAGING_META; rewrite(mp, databaseSizeBytes=1)
check(code_of(e["F"]().check_staging(rec_of(e))) == "stagingMetadataMismatch", "B10 metadata size differs from the file -> mismatch")
e = mk(); rewrite(e["sdir"] / STAGING_META, sessionId="other-ses")
check(code_of(e["F"]().check_staging(rec_of(e))) == "stagingMetadataMismatch", "B10b metadata names another session -> mismatch")
e = mk(); (e["sdir"] / STAGING_META).write_text("not json"); check(code_of(e["F"]().check_staging(rec_of(e))) == "stagingMetadataInvalid", "B11 unparsable staging metadata -> invalid")
e = mk(); (e["sdir"] / STAGING_META).write_text("x" * (MAXMETA + 1)); check(code_of(e["F"]().check_staging(rec_of(e))) == "stagingMetadataInvalid", "B11b oversized staging metadata -> invalid")
e = mk(); rewrite(e["sdir"] / STAGING_META, activated=True); check(code_of(e["F"]().check_staging(rec_of(e))) == "stagingMetadataInvalid", "B11c metadata claiming activation -> invalid")
e = mk(); (e["sdir"] / STAGING_META).unlink(); check(code_of(e["F"]().check_staging(rec_of(e))) == "stagingMetadataMissing", "B12 missing staging metadata")
e = mk(); bad = dict(rec_of(e)); bad["stagingSessionId"] = "../evil"
check(code_of(e["F"]().check_staging(bad)) == "stagingSessionInvalid", "B13 a session id that is not an identifier is never used as a path")
e = mk(); before = tree(e["st_root"]); mt = {p: os.stat(p).st_mtime_ns for p in e["st_root"].rglob("*")}
e["F"]().check_staging(rec_of(e)); check(tree(e["st_root"]) == before and {p: os.stat(p).st_mtime_ns for p in e["st_root"].rglob("*")} == mt, "B14 staging files and metadata are only read (content and mtimes unchanged)")

# ============================================================ C. safety snapshot
e = mk(); rec = rec_of(e); r = e["F"]().check_snapshot(rec)
check(r["status"] == "passed" and r["snapshotPath"] == str(e["tdir"]() / SNAP_FILE) and r["snapshotSizeBytes"] == rec["snapshotSizeBytes"], "C1 existing snapshot with matching metadata passes")
e = mk(); (e["tdir"]() / SNAP_FILE).unlink(); check(code_of(e["F"]().check_snapshot(rec_of(e))) == "snapshotMissing", "C2 missing snapshot file")
e = mk(); shutil.rmtree(e["tdir"]()); check(code_of(e["F"]().check_snapshot(rec_of(e))) == "snapshotMissing", "C2b missing snapshot directory")
e = mk(); mp = e["tdir"]() / META; keep = mp.read_text(); mp.write_text("garbage")
F = e["F"](); check(code_of(F.check_snapshot(rec_of(e))) == "snapshotMetadataInvalid", "C3 garbage snapshot metadata -> invalid")
mp.unlink(); check(code_of(F.check_snapshot(rec_of(e))) == "snapshotMetadataMissing", "C4 missing snapshot metadata")
mp.write_text(keep); check(F.check_snapshot(rec_of(e))["status"] == "passed", "C4b restoring the metadata makes it pass again")
e = mk(); rewrite(e["tdir"]() / META, transactionId="txn-other"); check(code_of(e["F"]().check_snapshot(rec_of(e))) == "snapshotTransactionMismatch", "C5 metadata of another transaction -> transaction mismatch")
e = mk(); rewrite(e["tdir"]() / META, stagingSessionId="other-ses"); check(code_of(e["F"]().check_snapshot(rec_of(e))) == "snapshotSessionMismatch", "C6 snapshot taken for another session -> session mismatch")
e = mk(); rewrite(e["tdir"]() / META, stagingSessionId=None); check(code_of(e["F"]().check_snapshot(rec_of(e))) == "snapshotSessionMismatch", "C6b snapshot with no session -> session mismatch")
e = mk(); rewrite(e["tdir"]() / META, liveDatabaseFileName="x.db"); check(code_of(e["F"]().check_snapshot(rec_of(e))) == "snapshotRecordMismatch", "C7 live file name disagrees with the record -> record mismatch")
e = mk(); sz = json.loads((e["tdir"]() / META).read_text())["sizeBytes"]; (e["tdir"]() / SNAP_FILE).write_bytes(b"x" * (sz + 1))
check(code_of(e["F"]().check_snapshot(rec_of(e))) == "snapshotMetadataInvalid", "C8 snapshot file size differs from its metadata -> invalid evidence")
e = mk(); sf = e["tdir"]() / SNAP_FILE; real = e["base"] / "real_snapshot.sqlite"; shutil.move(str(sf), str(real)); os.symlink(real, sf)
check(code_of(e["F"]().check_snapshot(rec_of(e))) == "snapshotPathUnauthorized", "C9 snapshot file that is a link is not followed")
e = mk(); relink(e["tdir"](), e["base"] / "moved_txn"); check(code_of(e["F"]().check_snapshot(rec_of(e))) == "snapshotPathUnauthorized", "C10 snapshot directory that is a link is not followed")
e = mk(); sf = e["tdir"]() / SNAP_FILE; sf.unlink(); sf.mkdir(); check(code_of(e["F"]().check_snapshot(rec_of(e))) == "snapshotFileInvalid", "C11 a directory where the snapshot should be -> invalid")
e = mk(); mp = e["tdir"]() / META; mp.unlink(); mp.mkdir(); check(code_of(e["F"]().check_snapshot(rec_of(e))) == "snapshotMetadataInvalid", "C11b a directory where the metadata should be -> invalid")
e = mk(); other_root = e["base"] / "another_snapshot_root"; other_root.mkdir()
fnd = Foundation(e); fnd.tx = A2["Store"](other_root)
check(code_of(fnd.check_snapshot(rec_of(e))) == "snapshotPathUnauthorized", "C12 record store and snapshot engine disagreeing on the root -> unauthorized")
e = mk(); before = tree(e["snaps"]); e["F"]().check_snapshot(rec_of(e)); check(tree(e["snaps"]) == before, "C13 the snapshot directory is never modified")
e = mk(); bad = dict(rec_of(e)); bad["transactionId"] = "../evil"; check(code_of(e["F"]().check_snapshot(bad)) == "snapshotMetadataInvalid", "C14 a transaction id that is not an identifier is never used as a path")

# ============================================================ D. live database identification
e = mk(); r = e["F"]().live(); i = r["identification"]
check(r["status"] == "passed" and i["path"] == e["live"].path and i["fileName"] == "idrici_brain.db" and i["sizeBytes"] == Path(e["live"].path).stat().st_size, "D1 live database identified through the storage abstraction (real WAL database)")
e = mk(); check(e["F"]().live(record=rec_of(e))["status"] == "passed", "D2 recorded file name matches")
e = mk(); bad = dict(rec_of(e)); bad["activeDatabaseFileName"] = "another.db"; check(code_of(e["F"]().live(record=bad)) == "liveDatabaseChanged", "D3 changed file name detected against recorded evidence")
e = mk(); check(code_of(e["F"](storage=Storage(e["live"], initialized=False)).live()) == "liveDatabaseUnavailable", "D4 storage not ready -> unavailable")
e = mk(); check(code_of(e["F"](storage=Storage(e["live"], database_raises=True)).live()) == "liveDatabaseUnavailable", "D4b storage whose database getter throws -> unavailable")
e = mk(); e["live"].is_open = False; check(code_of(e["F"]().live()) == "liveDatabaseUnavailable", "D4c closed connection -> unavailable"); e["live"].is_open = True
e = mk(); check(code_of(e["F"](storage=Storage(e["live"], path=str(e["base"] / "other.db"))).live()) == "liveDatabaseUnavailable", "D4d connection path differs from storage path -> unavailable")
e = mk(); st = Storage(e["live"]); st.path = None; check(code_of(e["F"](storage=st).live()) == "liveDatabaseUnavailable", "D4e storage without a path -> unavailable")
e = mk(); outside = e["base"] / "elsewhere"; outside.mkdir()
check(code_of(e["F"](live_dir=outside).live()) == "liveDatabasePathUnauthorized", "D5 live path outside the approved live directory -> unauthorized")
e = mk(); lp = Path(e["live"].path); (lp.parent / "sub").mkdir(); st = Storage(e["live"], path=str(lp.parent / "sub" / ".." / lp.name))
e["live"].path = st.path; check(code_of(e["F"](storage=st).live()) == "liveDatabasePathInvalid", "D6 live path containing `..` -> invalid")
e = mk(); st = Storage(e["live"], path="idrici_brain.db"); e["live"].path = "idrici_brain.db"; check(code_of(e["F"](storage=st).live()) == "liveDatabasePathInvalid", "D6b relative live path -> invalid")
e = mk(); inner = Path(e["live_dir"]) / "nested"; inner.mkdir(); shutil.copy(e["live"].path, inner / "idrici_brain.db"); e["live"].path = str(inner / "idrici_brain.db")
check(code_of(e["F"](storage=Storage(e["live"], path=e["live"].path)).live()) == "liveDatabasePathUnauthorized", "D7 live database not a direct child of the live directory -> unauthorized")
e = mk(); inside_stg = e["st_root"] / "idrici_brain.db"; shutil.copy(e["live"].path, inside_stg); e["live"].path = str(inside_stg)
check(code_of(e["F"](live_dir=e["st_root"], storage=Storage(e["live"], path=str(inside_stg))).live()) == "liveDatabasePathUnauthorized", "D8 live database inside the staging area -> unauthorized")
e = mk(); Path(e["live"].path).unlink(); check(code_of(e["F"]().live()) == "liveDatabaseMissing", "D9 missing live file")
e = mk(); lp = Path(e["live"].path); moved = e["base"] / "moved.db"; shutil.move(str(lp), str(moved)); os.symlink(moved, lp)
check(code_of(e["F"]().live()) == "liveDatabasePathUnauthorized", "D10 live path that is a link is not followed")
e = mk(); lp = Path(e["live"].path); lp.unlink(); lp.mkdir(); check(code_of(e["F"]().live()) == "liveDatabasePathInvalid", "D11 a directory where the live file should be -> invalid")
e = mk(); lp = Path(e["live"].path); lp.write_bytes(b"short"); check(code_of(e["F"]().live()) == "liveDatabaseUnreadable", "D12 live file with fewer than 16 readable bytes -> unreadable")
e = mk(); lp = Path(e["live"].path)
b0, wal0, names0, m0 = live_bytes(e), (Path(str(lp) + "-wal").read_bytes() if Path(str(lp) + "-wal").exists() else b""), sorted(x.name for x in lp.parent.iterdir()), lp.stat().st_mtime_ns
e["F"]().live(); e["F"]().run(e["tid"])
check(live_bytes(e) == b0 and (Path(str(lp) + "-wal").read_bytes() if Path(str(lp) + "-wal").exists() else b"") == wal0 and sorted(x.name for x in lp.parent.iterdir()) == names0 and lp.stat().st_mtime_ns == m0, "D13 identification leaves the live file, its WAL, its directory listing and its mtime unchanged")
check(e["live"].is_open and e["live"].con.execute("SELECT count(*) FROM memories").fetchone()[0] >= 5, "D14 the live connection is still open and its WAL-only rows are still there")

# ============================================================ E. path guard directly
e = mk(); g = Guard(); r = str(e["st_root"])
for cand, want in [(r + "/staged-a/brain-staged.sqlite", "ok"), (r + "/../x", "traversal"), (r + "/a/../../x", "traversal"), (r + "/staged-a/..", "traversal"),
                   (str(e["base"]) + "/other/x", "outsideApproved"), (r + "-evil/x", "outsideApproved"), (r, "outsideApproved"), (r + "/", "outsideApproved"),
                   ("staged-a/x", "invalidPath"), ("", "invalidPath"), (r + "/a\x00b", "invalidPath"), ("/", "invalidPath")]:
    check(g.lexical(r, cand) == want, f"E1 lexical {cand[len(str(e['base'])):]!r} -> {want}")
check(g.lexical("relative/root", r + "/x") == "invalidPath" and g.lexical(r + "/../x", r + "/y") == "invalidPath", "E1b an unusable approved root is invalid")
target = e["base"] / "target"; target.mkdir(); (target / "f.sqlite").write_bytes(b"x" * 32); e["st_root"].mkdir(exist_ok=True); os.symlink(target, e["st_root"] / "staged-link")
check(g.check(r, r + "/staged-link/f.sqlite", "file") == "linkNotAllowed", "E2 a link on an intermediate component is refused")
d = e["st_root"] / "staged-d"; d.mkdir()
check(g.check(r, str(d / "none"), "file") == "notFound" and g.check(r, str(d), "file") == "wrongType" and g.check(r, str(d), "directory") == "ok", "E3 missing and wrong-type entries are told apart")
check(g.check(str(e["base"] / "no_such_root"), str(e["base"] / "no_such_root" / "x"), "file") == "notFound", "E4 a missing approved root -> notFound")
check(g.check(r, str(e["st_root"] / "staged-link"), "directory") == "linkNotAllowed", "E5 a link as the LAST component is refused too")
(e["base"] / "cycle_a").symlink_to(e["base"] / "cycle_b"); (e["base"] / "cycle_b").symlink_to(e["base"] / "cycle_a")
check(g.check(r, r + "/x", "file") == "notFound", "E6 nothing is followed to reach a verdict (no loop)")

# ============================================================ F. whole run
e = mk(); rep = e["F"]().run(e["tid"])
check(rep["foundationPassed"] and len(rep["results"]) == 4 and rep["activated"] is False and rep["modifiedAnything"] is False, "F1 healthy transaction passes the whole foundation")
e = mk(); (e["tdir"]() / REC_FILE).unlink(); rep = e["F"]().run(e["tid"])
check(rep["transaction"]["code"] == "transactionMetadataMissing" and rep["staging"]["status"] == "notEvaluated" and rep["snapshot"]["status"] == "notEvaluated" and rep["liveDatabase"]["status"] == "passed" and not rep["foundationPassed"], "F2 without a record staging and snapshot are not evaluated; live check still runs")
e = mk(); e["js"].create(e["tid"], S1[0]); e["js"].advance(e["tid"], "activationStarted", S1[1]); rep = e["F"]().run(e["tid"])
check(rep["transaction"]["code"] == "transactionStateNotPermitted" and rep["staging"]["status"] == "passed" and not rep["foundationPassed"], "F3 a blocked state fails the foundation but the other sections still report their own evidence")
e = mk(); (e["sdir"] / DBFILE).unlink(); (e["tdir"]() / SNAP_FILE).unlink(); rep = e["F"]().run(e["tid"])
check([x["code"] for x in rep["failures"]] == ["stagedFileMissing", "snapshotMissing"], "F4 several failures are all reported")
SUGG = {"transaction": "transactionInvalid", "staging": "stagedDatabaseUnavailable", "snapshot": "snapshotNotVerified", "liveDatabase": "activeDatabaseUnavailable"}
rd = (LIB / "backup_activation_readiness.dart").read_text()
check(all(re.search(r"\b%s,$" % v, rd, re.M) for v in SUGG.values()) and all(f"ActivationRejectionReason.{v};" in src for v in SUGG.values()), "F5 suggested rejection reasons exist in the B2-1 enum and are mapped one per section")
e = mk(); e["js"].create(e["tid"], S1[0])
snaps_b, stg_b, live_b = tree(e["snaps"]), tree(e["st_root"]), live_bytes(e); rec_b = (e["tdir"]() / REC_FILE).read_text(); mt = {p: os.stat(p).st_mtime_ns for p in list(e["snaps"].rglob("*")) + list(e["st_root"].rglob("*"))}
rep = e["F"]().run(e["tid"])
check(rep["foundationPassed"] and tree(e["snaps"]) == snaps_b and tree(e["st_root"]) == stg_b and live_bytes(e) == live_b and (e["tdir"]() / REC_FILE).read_text() == rec_b and json.loads(rec_b)["activated"] is False, "F6 a full run modifies no file: snapshots, staging, live database, record, journal byte-identical, activated:false")
check({p: os.stat(p).st_mtime_ns for p in mt} == mt and set(tree(e["snaps"])) == set(snaps_b), "F7 no modification time changed and no file (not even a temporary one) was created")
check(json.loads((e["tdir"]() / JFILE).read_text())["state"] == "prepared", "F8 the journal state is untouched by the foundation")

# ============================================================ G. mutants (non-vacuity): a weakened rule must be caught
def scenario_ok(flags, scenario):
    try: return scenario(flags)
    finally: pass
def s_traversal(flags):
    e = mk(); sd = str(e["sdir"]); rec = rec_of(e)
    return e["F"](flags=flags).check_staging(rec, sd + "/../" + STAGED_P + e["sid"] + "/" + DBFILE)["status"] == "passed"
def s_exact(flags):
    e = mk(); other = e["st_root"] / (STAGED_P + "other"); other.mkdir(); (other / DBFILE).write_bytes((e["sdir"] / DBFILE).read_bytes())
    return e["F"](flags=flags).check_staging(rec_of(e), str(other / DBFILE))["status"] == "passed"
def s_links(flags):
    e = mk(); sf = e["sdir"] / DBFILE; real = e["base"] / "real.sqlite"; shutil.move(str(sf), str(real)); os.symlink(real, sf)
    return e["F"](flags=flags).check_staging(rec_of(e))["status"] == "passed"
def s_state(flags):
    e = mk(); e["js"].create(e["tid"], S1[0]); e["js"].advance(e["tid"], "activationStarted", S1[1]); e["js"].advance(e["tid"], "activated", S1[2])
    return e["F"](flags=flags).check_transaction(e["tid"])["status"] == "passed"
def s_session(flags):
    e = mk(); rewrite(e["tdir"]() / META, stagingSessionId="other-ses")
    return e["F"](flags=flags).check_snapshot(rec_of(e))["status"] == "passed"
for name, flags, scen in [("traversal and resolution checks removed", ("weak_guard", "no_exact"), s_traversal), ("exact-path requirement removed", ("no_exact",), s_exact),
                          ("link checks removed", ("follow_links",), s_links), ("journal state ignored", ("ignore_state",), s_state), ("snapshot session check removed", ("no_session_check",), s_session)]:
    check(scen(()) is False and scen(flags) is True, f"G mutant caught: {name} (real rules refuse the scenario, the mutant accepts it)")

for b in BASES:
    shutil.rmtree(b, ignore_errors=True)
print(f"\n{'ALL PASS' if not fails else str(len(fails)) + ' FAIL'}")
sys.exit(1 if fails else 0)
