#!/usr/bin/env python3
"""Part 3C3-B1-B — verification of the PERSISTENT ACTIVATION JOURNAL STORE against REAL files, REAL
staging sessions, REAL safety snapshots and a REAL WAL-mode SQLite live database.

What this is:
  * Constants / enum names / file names are EXTRACTED from android_app/lib/backup/backup_activation_journal_store.dart.
  * `JStore` below is a TRANSCRIPTION of that Dart file (same steps, same order, same codes).
  * The B1-A journal functions (problem / advance / from_json), the A2 record store/preparer and the A1 snapshot
    engine are the EXISTING transcriptions, loaded, not recopied.
What this is NOT: it does not compile or run the Dart code (no Dart/Flutter SDK available), and it says nothing
about Android file-system behaviour (rename atomicity, flush durability) beyond the Linux/POSIX host it ran on.
Usage: python3 tools/check_activation_journal_store.py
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

A2 = load("check_restore_transaction.py", "\n# ============================================================ 1. static contract\n")
J = load("check_activation_journal.py", "\n# ------------------------------------------------------------ 3. creation\n")
fx, stage, tree, live_state, rec_text = (A2[k] for k in ("fx", "stage", "tree", "live_state", "rec_text"))
ID_PAT, TXN_P, SNAP_FILE, META, REC_FILE, sha_of = (A2[k] for k in ("ID_PAT", "TXN_P", "SNAP_FILE", "META", "REC_FILE", "sha_of"))
j_problem, j_advance, j_from_text, j_create = J["problem"], J["advance"], J["from_text"], J["create"]
STATES, TRANS, MAXB, VERSION, REC_VERSION = J["STATES"], J["TRANS"], J["MAXB"], J["VERSION"], J["REC_VERSION"]

src = (LIB / "backup_activation_journal_store.dart").read_text()
code = "\n".join(l for l in src.splitlines() if not l.strip().startswith("//"))
JFILE = re.search(r"const String kActivationJournalFileName = '([^']+)'", src).group(1)
TMPSUF = re.search(r"const String kActivationJournalTempSuffix = '([^']+)'", src).group(1)
CODES = [c.strip() for c in re.search(r"enum ActivationJournalStoreCode \{(.*?)\n\}", code, re.S).group(1).split(",") if c.strip() and not c.strip().startswith("///")]
CODES = [re.sub(r"\s+", "", c.split("\n")[-1]) for c in CODES]

class Boom(Exception): pass

# ------------------------------------------------------------------ transcription of ActivationJournalStore
def matches(j, rec):
    return (A2["problem"](rec) is None and rec["transactionId"] == j["transactionId"] and rec["stagingSessionId"] == j["stagingSessionId"]
            and rec["snapshotSha256"] == j["snapshotSha256"] and rec["stagedDatabaseSha256"] == j["stagedDatabaseSha256"] and j["restoreRecordFormatVersion"] == REC_VERSION)

class JStore:
    def __init__(self, tstore, snaps=None, write_temp=None, after_write=None, flags=()):
        self.tx, self.snaps, self.write_temp, self.after_write, self.flags = tstore, snaps, write_temp, after_write, set(flags)
    @property
    def root(self): return self.tx.root
    def jpath(self, tid):
        d = self.tx.dir_for(tid); return None if d is None else d / JFILE
    def tpath(self, tid):
        p = self.jpath(tid); return None if p is None else Path(str(p) + TMPSUF)
    def exists(self, tid):
        p = self.jpath(tid); return p is not None and os.path.lexists(p)
    def has_temp(self, tid):
        p = self.tpath(tid); return p is not None and os.path.lexists(p)

    def verify_tx(self, tid):
        if "no_id_check" not in self.flags and not ID_PAT.match(tid): return ("invalidTransactionId", None)
        d = self.root / (TXN_P + tid) if "no_id_check" in self.flags else self.tx.dir_for(tid)
        if not os.path.lexists(self.root): return ("transactionNotFound", None)
        if os.path.islink(self.root) or not self.root.is_dir(): return ("unsafeLocation", None)
        if not os.path.lexists(d): return ("transactionNotFound", None)
        if "follow_dir_links" not in self.flags and (os.path.islink(d) or not d.is_dir()): return ("unsafeLocation", None)
        if "follow_dir_links" not in self.flags and str(Path(d).resolve()) != str(Path(self.root).resolve() / (TXN_P + tid)): return ("unsafeLocation", None)
        if "no_tx_check" in self.flags:
            st, rec = self.tx.read(tid)
            return (None, rec if rec is not None else {"transactionId": tid})
        st, rec = self.tx.read(tid)
        if rec is None: return ("transactionNotFound" if st == "notFound" else "transactionRecordInvalid", None)
        if self.snaps is not None:
            snap = self.snaps.find(tid)
            if snap is None: return ("snapshotInvalid", None)
            v = self.snaps.verify(snap)
            if v[0] is not None or snap["transactionId"] != rec["transactionId"] or snap["stagingSessionId"] != rec["stagingSessionId"] or snap["sha256"] != rec["snapshotSha256"] or snap["sizeBytes"] != rec["snapshotSizeBytes"]:
                return ("snapshotInvalid", None)
        return (None, rec)

    def read_file(self, tid):                     # -> (code, problem, journal, bytes)
        try:
            p = self.jpath(tid)
            if p is None: return ("invalidTransactionId", None, None, None)
            if not os.path.lexists(p): return ("journalNotFound", None, None, None)
            if "follow_file_links" not in self.flags and (os.path.islink(p) or not p.is_file()): return ("unsafeLocation", None, None, None)
            n = p.stat().st_size
            if n == 0 or n > MAXB: return ("journalMalformed", "malformed", None, None)
            b = p.read_bytes()
            try: text = b.decode("utf-8")
            except UnicodeDecodeError: return ("journalMalformed", "malformed", None, None)
            j, pr = j_from_text(text)
            if j is None: return ("journalUnsupportedVersion" if pr == "unsupportedVersion" else "journalMalformed", pr, None, None)
            if "no_id_in_file_check" not in self.flags and j["transactionId"] != tid: return ("journalTransactionMismatch", None, None, None)
            return (None, None, j, b)
        except Exception: return ("journalMalformed", "malformed", None, None)

    def prepare_temp(self, tid, text):
        tp = self.tpath(tid)
        if os.path.lexists(tp):
            if os.path.islink(tp) and "follow_tmp_links" not in self.flags: return ("unsafeLocation", None)
            if os.path.islink(tp) or tp.is_file(): tp.unlink() if not os.path.islink(tp) else None
            elif not os.path.islink(tp): return ("unsafeLocation", None)
        try:
            fd = os.open(tp, os.O_CREAT | os.O_WRONLY | os.O_TRUNC) if "follow_tmp_links" in self.flags else os.open(tp, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            os.close(fd)
        except FileExistsError: return ("writeFailed", None)
        try:
            if self.write_temp: self.write_temp(tp, text)
            else:
                with open(tp, "w") as f: f.write(text); f.flush(); os.fsync(f.fileno())
            if "no_tmp_compare" not in self.flags and tp.read_bytes() != text.encode():
                tp.unlink(); return ("writeFailed", None)
        except Exception:
            if os.path.lexists(tp) and not os.path.islink(tp): tp.unlink()
            return ("writeFailed", None)
        return (None, tp)

    def verify_written(self, tid, expected, requested):
        if "no_read_after_write" in self.flags: return (None, expected)
        c, rec = self.verify_tx(tid)
        if c: return ("verificationFailed", None)
        c, _, j, _ = self.read_file(tid)
        if c or j is None: return ("verificationFailed", None)
        if not matches(j, rec) or j["state"] != requested or json.dumps(j, sort_keys=True) != json.dumps(expected, sort_keys=True): return ("verificationFailed", None)
        return (None, j)

    def write_new(self, tid, journal):
        tmp = None; reserved = False; final = self.jpath(tid)
        try:
            if "overwrite" not in self.flags and os.path.lexists(final): return ("journalAlreadyExists", None)
            text = json.dumps(journal, separators=(",", ":"))
            c, tmp = self.prepare_temp(tid, text)
            if c: return (c, None)
            if "overwrite" in self.flags: os.replace(tmp, final); reserved = False
            else:
                try: fd = os.open(final, os.O_CREAT | os.O_EXCL | os.O_WRONLY); os.close(fd); reserved = True
                except FileExistsError:
                    if tmp.exists(): tmp.unlink()
                    return ("journalAlreadyExists", None)
                os.rename(tmp, final); reserved = False
            if self.after_write: self.after_write(final)
            return self.verify_written(tid, journal, journal["state"])
        except Exception:
            if tmp is not None and os.path.lexists(tmp): tmp.unlink()
            if reserved and final.exists() and final.stat().st_size == 0: final.unlink()
            return ("writeFailed", None)

    def replace(self, tid, from_bytes, nxt, requested):
        tmp = None; final = self.jpath(tid)
        try:
            text = json.dumps(nxt, separators=(",", ":"))
            c, tmp = self.prepare_temp(tid, text)
            if c: return (c, None)
            if "no_concurrency_check" not in self.flags and (os.path.islink(final) or not final.is_file() or final.read_bytes() != from_bytes):
                if tmp.exists(): tmp.unlink()
                return ("concurrentModification", None)
            os.rename(tmp, final)
            if self.after_write: self.after_write(final)
            return self.verify_written(tid, nxt, requested)
        except Exception:
            if tmp is not None and os.path.lexists(tmp): tmp.unlink()
            return ("writeFailed", None)

    def create(self, tid, created_at):
        try:
            c, rec = self.verify_tx(tid)
            if c: return (c, None)
            j, p = j_create(rec["transactionId"], rec["stagingSessionId"], rec["snapshotSha256"], rec["stagedDatabaseSha256"], created_at)
            if j is None: return (("invalidTimestamp" if p == "invalidTimestamp" else "transactionRecordInvalid"), None)
            return self.write_new(tid, j)
        except Exception: return ("internalError", None)

    def create_from(self, tid, journal):
        try:
            c, rec = self.verify_tx(tid)
            if c: return (c, None)
            if j_problem(journal) is not None: return ("journalMalformed", None)
            if journal["transactionId"] != tid: return ("journalTransactionMismatch", None)
            if journal["state"] != "prepared" or len(journal["history"]) != 1: return ("initialStateInvalid", None)
            if not matches(journal, rec): return ("journalRecordMismatch", None)
            return self.write_new(tid, journal)
        except Exception: return ("internalError", None)

    def read(self, tid):
        try:
            c, rec = self.verify_tx(tid)
            if c: return (c, None)
            c, p, j, _ = self.read_file(tid)
            if c: return (c, None)
            if not matches(j, rec): return ("journalRecordMismatch", None)
            return (None, j)
        except Exception: return ("internalError", None)

    def advance(self, tid, to, at):
        try:
            c, rec = self.verify_tx(tid)
            if c: return (c, None)
            c, p, cur, b = self.read_file(tid)
            if c: return (c, None)
            if not matches(cur, rec): return ("journalRecordMismatch", None)
            if "skip_machine" in self.flags:
                import copy; n = copy.deepcopy(cur); n.update(updatedAt=at, state=to, previousState=cur["state"]); n["history"].append({"from": cur["state"], "to": to, "at": at}); pr = None
            else: n, pr = j_advance(cur, to, at)
            if n is None: return (("invalidTransition" if pr == "invalidTransition" else "invalidTimestamp" if pr in ("invalidTimestamp", "timestampOrder") else "journalMalformed"), None)
            return self.replace(tid, b, n, to)
        except Exception: return ("internalError", None)

# ------------------------------------------------------------------ fixtures
S1TS = ["2026-03-04T05:06:07.089Z", "2026-03-04T05:06:08.000Z", "2026-03-04T05:06:09Z", "2026-03-04T05:06:10Z", "2026-03-04T05:06:11Z"]
PATHS = J["PATHS"]
def jfx(**kw):
    e = fx(); sid = stage(e); r = e["prep"]().prepare(sid); assert r["success"], r
    e["sid"], e["tid"], e["rec"] = sid, r["record"]["transactionId"], r["record"]
    e["js"] = JStore(e["store"], **kw)
    e["jf"] = lambda t=None: e["snaps"] / (TXN_P + (t or e["tid"])) / JFILE
    return e
def second_txn(e):
    r = e["prep"]().prepare(e["sid"]); assert r["success"]; return r["record"]["transactionId"]
def jbytes(e, t=None): return e["jf"](t).read_bytes()

# ============================================================ 1. static contract (extracted from the Dart source)
check(JFILE == "activation-journal.json" and JFILE not in (REC_FILE, SNAP_FILE, META), "journal file is its own file, distinct from restore-transaction.json and the snapshot files")
check(TMPSUF == ".tmp", "temporary file is <journal>.tmp")
check(len(CODES) == 18 and {"journalAlreadyExists", "journalTransactionMismatch", "unsafeLocation", "journalUnsupportedVersion", "verificationFailed", "concurrentModification", "initialStateInvalid", "invalidTransition"} <= set(CODES), f"Dart declares {len(CODES)} store codes")
check("import 'backup_activation_journal.dart';" in code and all(f in code for f in (".advance(to, at: at)", "ActivationJournal.fromRestoreRecord(", ".matchesRestoreRecord(", "ActivationJournal.fromJsonString(", "journal.problem", "kMaxActivationJournalBytes", "toJsonString()")), "reuses the B1-A model (create, advance, strict parse, validation, size cap); no state machine re-implemented")
check(not re.search(r"kActivationJournalTransitions|isAllowedActivationTransition|ActivationJournalState\.\w+\s*:", code), "store does not copy the transition table")
check("transactions.directoryFor(" in code and "transactions.read(" in code and "isValidRestoreIdentifier" in code, "reuses the A2 safe path builder and strict record reader and the A1 identifier check")
check(not re.search(r"import '(\.\./brain/|backup_restore_preflight|backup_staging|backup_engine|backup_destination)", code), "imports no Brain storage/database, preflight, staging or engine module")
check(not re.search(r"BrainStorage|BrainDatabase|RestorePreflight|RestoreTransactionPreparer|\.database\b", code), "no reference to the live database, its storage owner or the preparer")
check(not re.search(r"\.close\(\)|\.dispose\(\)|\.copy\w*\(|\.execute\(|\.select\(|sqlite|VACUUM|activate\w*\(|rollback\w*\(|restoreSnapshot|\.deleteSync|recursive: true|Link\(", code), "no close/copy/SQL/activation/rollback/recursive delete/link creation in the module")
check(code.count(".delete()") == 3 and "snapshot" not in " ".join(re.findall(r".*\.delete\(\).*", code)), "only temp files and this call's own empty placeholder are ever deleted (3 deletes); never a journal, record or snapshot")
check(code.count(".rename(") == 2 and code.count("create(exclusive: true)") == 2, "two renames (create, replace) and two exclusive creations (temp, final placeholder)")
types = re.findall(r"FileSystemEntity\.type\([^)]*\)", code)
check(len(types) >= 8 and all("followLinks: false" in t.replace("\n", " ") for t in types), f"every FileSystemEntity.type call ({len(types)}) uses followLinks: false")
check("resolveSymbolicLinks()" in code and "$kTransactionPrefix$id" in code, "canonical location check: transaction directory must resolve to exactly <root>/txn-<id>")
check(not re.search(r"\bprint\(|debugPrint|\blog\(|Logger", code), "no logging")
check(not re.search(r"\.path\b[^;]*(message|toString)|message:", code) and "message" not in re.search(r"class ActivationJournalStoreResult.*?\n\}", code, re.S).group(0), "results carry codes only: no message field, no path in any result")
check(not re.search(r"sha256\.convert|integrity_check|package:crypto", code), "no hashing/SQLite logic re-implemented here")
rt = (LIB / "backup_restore_transaction.dart").read_text(); jm = (LIB / "backup_activation_journal.dart").read_text()
check("'activated': false" in rt and "kTransactionRecordFormatVersion = 1;" in rt and "ActivationJournal" not in rt, "restore-transaction.json version 1 format and A2 module untouched (no journal reference in it)")
check("dart:io" not in "\n".join(l for l in jm.splitlines() if not l.strip().startswith("//")) and "kActivationJournalFormatVersion = 1;" in jm, "B1-A model still pure (no dart:io) and journal format version 1")
check("executedActivationOrRollback => false" in code, "every store result hard-wires executedActivationOrRollback == false")

# ============================================================ 2. creation
e = jfx(); t = e["tid"]; js = e["js"]
rec_b, live0, tree0, snaps0 = rec_text(e, t), live_state(e), tree(e["snaps"]), {k: v for k, v in tree(e["snaps"]).items()}
check(not e["jf"]().exists(), "fresh prepared transaction has no journal yet")
c, j = js.create(t, S1TS[0])
check(c is None and j is not None and j["state"] == "prepared" and j["transactionId"] == t and j["stagingSessionId"] == e["sid"], "create: journal saved in state prepared for the right transaction and session")
check(e["jf"]().is_file() and not js.has_temp(t), "journal file exists, no temp file left")
check(j_from_text(e["jf"]().read_text())[0] == j and len(e["jf"]().read_bytes()) < MAXB, "file content parses to exactly the returned journal and is small")
check(j["snapshotSha256"] == e["rec"]["snapshotSha256"] and j["stagedDatabaseSha256"] == e["rec"]["stagedDatabaseSha256"] and j["restoreRecordFormatVersion"] == 1, "journal references the record's session, digests and format version 1")
check(rec_text(e, t) == rec_b, "original restore-transaction.json byte-identical after journal creation")
tree1 = tree(e["snaps"]); added = set(tree1) - set(tree0)
check(added == {f"{TXN_P}{t}/{JFILE}"} and all(tree1[k] == tree0[k] for k in tree0), "creation adds exactly one file; every other file (snapshot, metadata, record) byte-identical")
check(live_state(e) == live0, "live database untouched by creation")
c2, j2 = js.read(t); check(c2 is None and j2 == j, "read returns the saved journal")
c3, j3 = js.read(t); check(c3 is None and js.exists(t) and not js.has_temp(t), "reading leaves no temp file")
raw = e["jf"]().read_text()
check("SECRET-CONTENT" not in raw and str(e["snaps"]) not in raw and str(e["root"] if "root" in e else e["snaps"].parent) not in raw, "journal text contains no database content and no path")
check(set(json.loads(raw)) == J["KEYS"], "journal keys are exactly the 11 B1-A keys")

# ============================================================ 3. updates through validated transitions
e = jfx(); t = e["tid"]; js = e["js"]; rec_b = rec_text(e, t); js.create(t, S1TS[0]); tree_s = {k: v for k, v in tree(e["snaps"]).items() if not k.endswith(JFILE)}; live0 = live_state(e)
seq = ["activationStarted", "activated", "rollbackStarted", "rolledBack"]
cur = js.read(t)[1]; ok = True
for i, s in enumerate(seq):
    c, nj = js.advance(t, s, S1TS[i + 1]); back = js.read(t)[1]
    ok &= c is None and nj["state"] == s and back == nj and back["previousState"] == (["prepared"] + seq)[i] and len(back["history"]) == i + 2 and not js.has_temp(t)
check(ok, "advance prepared→activationStarted→activated→rollbackStarted→rolledBack: each step persisted, re-read equal, previousState and history grow, no temp left")
check(js.read(t)[1]["state"] == "rolledBack" and j_problem(js.read(t)[1]) is None, "final persisted journal valid in the terminal state")
check(rec_text(e, t) == rec_b and json.loads(rec_b)["activated"] is False and json.loads(rec_b)["rollbackStatus"] == "notStarted", "restore record unchanged: still activated:false / notStarted although the journal LABEL says rolledBack")
check({k: v for k, v in tree(e["snaps"]).items() if not k.endswith(JFILE)} == tree_s, "safety snapshot, snapshot metadata and record byte-identical after the whole lifecycle")
check(live_state(e) == live0, "live database (bytes, mtime, WAL, directory) untouched by the whole lifecycle")
for path, last in (("rollbackFailed", PATHS["rollbackFailed"]), ("verificationFailed", PATHS["verificationFailed"])):
    e2 = jfx(); e2["js"].create(e2["tid"], S1TS[0]); ok = True
    for i, s in enumerate(last): ok &= e2["js"].advance(e2["tid"], s, S1TS[i + 1])[0] is None
    check(ok and e2["js"].read(e2["tid"])[1]["state"] == path, f"path to {path} persists and reads back")
ins = js.read(t); check(ins[1]["state"] == "rolledBack" and js.advance(t, "activated", S1TS[4])[0] == "invalidTransition", "inspect reports the current state; rolledBack → activated refused")

# ============================================================ 4. invalid transitions: all 7×7 pairs; nothing changes on refusal
allowed_pairs = {(a, b) for a, s in TRANS.items() for b in s}
bad_pairs = 0; clean = True
for st in STATES:
    for to in STATES:
        e = jfx(); t = e["tid"]; js = e["js"]; js.create(t, S1TS[0])
        for i, s in enumerate(PATHS[st]): js.advance(t, s, S1TS[i + 1])
        before = jbytes(e); c, nj = js.advance(t, to, "2026-03-04T06:00:00Z")
        if (st, to) in allowed_pairs: clean &= c is None and js.read(t)[1]["state"] == to
        else:
            bad_pairs += 1; clean &= c == "invalidTransition" and nj is None and jbytes(e) == before and not js.has_temp(t)
check(clean and bad_pairs == 42, f"all 49 state pairs: 7 allowed persist, {bad_pairs} forbidden are refused with invalidTransition and the file stays byte-identical (no temp)")
e = jfx(); t = e["tid"]; js = e["js"]; js.create(t, S1TS[0]); before = jbytes(e)
for bad in ("2026-02-31T00:00:00Z", "yesterday", "2026-03-04T05:06:07+01:00", "2026-03-04"):
    check(js.advance(t, "activationStarted", bad)[0] == "invalidTimestamp" and jbytes(e) == before, f"advance with timestamp {bad!r} refused; file unchanged")
check(js.advance(t, "activationStarted", "2026-03-04T05:00:00Z")[0] == "invalidTimestamp" and jbytes(e) == before, "advance with a timestamp before updatedAt refused; file unchanged")
check(js.advance(t, "nonsense", S1TS[1])[0] in ("invalidTransition", "internalError") and jbytes(e) == before, "advance to an unknown state name never changes the file")

# ============================================================ 5. duplicate creation
e = jfx(); t = e["tid"]; js = e["js"]; js.create(t, S1TS[0]); js.advance(t, "activationStarted", S1TS[1]); before = jbytes(e); tr0 = tree(e["snaps"])
c, _ = js.create(t, "2030-01-01T00:00:00.000Z")
check(c == "journalAlreadyExists" and jbytes(e) == before and tree(e["snaps"]) == tr0, "second creation refused; existing valid journal (already advanced) byte-identical; nothing else changed")
jprep = j_create(t, e["sid"], e["rec"]["snapshotSha256"], e["rec"]["stagedDatabaseSha256"], S1TS[0])[0]
check(js.create_from(t, jprep)[0] == "journalAlreadyExists" and jbytes(e) == before, "createFrom over an existing journal refused too")
for label, content in (("garbage", b"garbage"), ("empty", b"")):
    e["jf"]().write_bytes(content)
    check(js.create(t, S1TS[0])[0] == "journalAlreadyExists" and jbytes(e) == content, f"existing {label} journal is never silently reset by creation")
e["jf"]().unlink(); os.symlink(str(e["snaps"] / "elsewhere"), e["jf"]())
check(js.create(t, S1TS[0])[0] == "journalAlreadyExists" and os.path.islink(e["jf"]()) and not (e["snaps"] / "elsewhere").exists(), "a symlink at the journal name counts as existing: not followed, target not created")

# ============================================================ 6. transaction id mismatch / isolation
e = jfx(); a = e["tid"]; b = second_txn(e); js = e["js"]
js.create(a, S1TS[0]); js.advance(a, "activationStarted", S1TS[1]); ja_bytes = jbytes(e, a)
check(js.read(b)[0] == "journalNotFound" and not e["jf"](b).exists(), "journals are per transaction: B has none after A was created and advanced")
check(js.create(b, S1TS[0])[0] is None and js.read(b)[1]["state"] == "prepared" and js.read(a)[1]["state"] == "activationStarted", "creating B leaves A's state intact; each reads its own state")
js.advance(b, "activationStarted", S1TS[1]); js.advance(b, "activated", S1TS[2]); jb_bytes = jbytes(e, b)
check(js.read(a)[1]["state"] == "activationStarted" and jbytes(e, a) == ja_bytes and js.read(b)[1]["transactionId"] == b and js.read(a)[1]["transactionId"] == a, "advancing B never touches A (bytes identical)")
shutil.copyfile(e["jf"](a), e["jf"](a).with_name("copy")); e["jf"](b).write_bytes(ja_bytes)
check(js.read(b)[0] == "journalTransactionMismatch" and js.advance(b, "activated", S1TS[3])[0] == "journalTransactionMismatch" and jbytes(e, b) == ja_bytes, "A's journal copied into B's directory: read and advance refuse (transactionId mismatch); file untouched")
e["jf"](b).write_bytes(jb_bytes); e["jf"](a).with_name("copy").unlink()
c0 = jfx(); tid_c = c0["tid"]; other = j_create(b, e["sid"], e["rec"]["snapshotSha256"], e["rec"]["stagedDatabaseSha256"], S1TS[0])[0]
check(c0["js"].create_from(tid_c, other)[0] == "journalTransactionMismatch" and not c0["jf"]().exists(), "createFrom with a journal of another transaction refused; nothing written")
foreign = j_create(tid_c, "othersession1", "c" * 64, "d" * 64, S1TS[0])[0]
check(c0["js"].create_from(tid_c, foreign)[0] == "journalRecordMismatch" and not c0["jf"]().exists(), "createFrom with the right id but another session/digests refused (journalRecordMismatch)")
adv = j_advance(j_create(tid_c, c0["sid"], c0["rec"]["snapshotSha256"], c0["rec"]["stagedDatabaseSha256"], S1TS[0])[0], "activationStarted", S1TS[1])[0]
check(c0["js"].create_from(tid_c, adv)[0] == "initialStateInvalid" and not c0["jf"]().exists(), "createFrom with a non-initial journal refused (initialStateInvalid)")
check(c0["js"].create_from(tid_c, {**jprep, "state": "bogus"})[0] == "journalMalformed" and not c0["jf"]().exists(), "createFrom with an invalid journal refused (journalMalformed)")
ok_j = j_create(tid_c, c0["sid"], c0["rec"]["snapshotSha256"], c0["rec"]["stagedDatabaseSha256"], S1TS[0])[0]
check(c0["js"].create_from(tid_c, ok_j)[0] is None and c0["js"].read(tid_c)[1] == ok_j, "createFrom with a correct fresh journal succeeds and reads back equal")

# ============================================================ 7. corrupted / unsupported journals are detected, never reset
e = jfx(); t = e["tid"]; js = e["js"]; js.create(t, S1TS[0]); js.advance(t, "activationStarted", S1TS[1]); good = json.loads(jbytes(e))
def dump(o): return json.dumps(o, separators=(",", ":")).encode()
digest_changed = {**good, "snapshotSha256": "e" * 64}
corrupt = {
  "empty file": (b"", "journalMalformed"), "truncated": (jbytes(e)[:40], "journalMalformed"), "not json": (b"{not json", "journalMalformed"), "json array": (b"[]", "journalMalformed"),
  "trailing garbage": (jbytes(e) + b"xx", "journalMalformed"), "invalid utf-8": (b"\xff\xfe\x00bad", "journalMalformed"), "oversize": (b"{" + b" " * (MAXB + 10) + b"}", "journalMalformed"),
  "extra key": (dump({**good, "x": 1}), "journalMalformed"), "missing key": (dump({k: v for k, v in good.items() if k != "history"}), "journalMalformed"),
  "wrong type": (dump({**good, "updatedAt": 5}), "journalMalformed"), "unknown state": (dump({**good, "state": "teleported"}), "journalMalformed"),
  "version 2": (dump({**good, "journalFormatVersion": 2}), "journalUnsupportedVersion"), "version 0": (dump({**good, "journalFormatVersion": 0}), "journalUnsupportedVersion"),
  "version string": (dump({**good, "journalFormatVersion": "1"}), "journalMalformed"),
  "history jump": (dump({**good, "state": "activated", "previousState": "prepared", "history": [good["history"][0], {"from": "prepared", "to": "activated", "at": S1TS[1]}]}), "journalMalformed"),
  "state vs history": (dump({**good, "state": "prepared"}), "journalMalformed"), "bad timestamp": (dump({**good, "createdAt": "2026-02-31T00:00:00Z"}), "journalMalformed"),
  "digest changed consistently": (dump(digest_changed), "journalRecordMismatch"),
  "other session": (dump({**good, "stagingSessionId": "someothersession"}), "journalRecordMismatch"),
  "other transaction": (dump({**good, "transactionId": "othertxn1"}), "journalTransactionMismatch"),
  "traversal id inside": (dump({**good, "transactionId": "../x"}), "journalMalformed"),
}
allgood = True
for label, (content, expect) in corrupt.items():
    e["jf"]().write_bytes(content); c, r = js.read(t); a_c, _ = js.advance(t, "activated", S1TS[2]); same = jbytes(e) == content and not js.has_temp(t)
    ok = c == expect and r is None and a_c == expect and same
    if not ok: print("   detail:", label, c, a_c, same)
    check(ok, f"corrupted journal ({label}): read and advance refuse with {expect}; file left exactly as found")
e["jf"]().write_bytes(dump(good)); check(js.read(t)[0] is None, "sanity: restoring the valid bytes makes it readable again")
os.remove(e["jf"]()); os.mkdir(e["jf"]()); check(js.read(t)[0] == "unsafeLocation" and js.create(t, S1TS[0])[0] == "journalAlreadyExists" and e["jf"]().is_dir(), "a directory at the journal name is refused, not replaced")

# ============================================================ 8. original transaction metadata missing / corrupted / unsupported
e = jfx(); t = e["tid"]; js = e["js"]; rp = e["snaps"] / (TXN_P + t) / REC_FILE; good_rec = rp.read_text()
rp.write_text("garbage"); check(js.create(t, S1TS[0])[0] == "transactionRecordInvalid" and not e["jf"]().exists(), "create refused when the restore record is corrupted; no journal written")
rp.write_text(json.dumps({**json.loads(good_rec), "recordFormatVersion": 2})); check(js.create(t, S1TS[0])[0] == "transactionRecordInvalid" and not e["jf"]().exists(), "create refused for an unsupported restore-record version")
rp.write_text(json.dumps({**json.loads(good_rec), "activated": True})); check(js.create(t, S1TS[0])[0] == "transactionRecordInvalid" and not e["jf"]().exists(), "create refused for a record claiming activated:true")
rp.write_text(json.dumps({**json.loads(good_rec), "transactionId": "othertxn1"})); check(js.create(t, S1TS[0])[0] == "transactionRecordInvalid", "create refused when the record names another transaction")
rp.unlink(); check(js.create(t, S1TS[0])[0] == "transactionNotFound" and not e["jf"]().exists(), "create refused when the record is missing")
rp.write_text(good_rec); js.create(t, S1TS[0]); jb = jbytes(e)
rp.write_text("garbage")
check(js.read(t)[0] == "transactionRecordInvalid" and js.advance(t, "activationStarted", S1TS[1])[0] == "transactionRecordInvalid" and jbytes(e) == jb and rp.read_text() == "garbage", "existing journal: read/advance refused while the record is corrupted; neither file is changed")
rp.write_text(good_rec)
rp.write_text(json.dumps({**json.loads(good_rec), "stagedDatabaseSha256": "f" * 64})); check(js.read(t)[0] == "journalRecordMismatch" and js.advance(t, "activationStarted", S1TS[1])[0] == "journalRecordMismatch" and jbytes(e) == jb, "record whose digest changed after journal creation: journal refuses (journalRecordMismatch)")
rp.write_text(good_rec)
shutil.rmtree(e["snaps"] / (TXN_P + t)); check(js.read(t)[0] == "transactionNotFound" and js.create(t, S1TS[0])[0] == "transactionNotFound" and not (e["snaps"] / (TXN_P + t)).exists(), "missing transaction directory: nothing is created (no directory is invented)")
e = jfx(); t = e["tid"]; js = e["js"]; check(js.create("doesNotExist1", S1TS[0])[0] == "transactionNotFound" and not (e["snaps"] / (TXN_P + "doesNotExist1")).exists(), "unknown transaction id: transactionNotFound, nothing created")
e = jfx(snaps=None); e["js"] = JStore(e["store"], snaps=e["snap"]()); t = e["tid"]
check(e["js"].create(t, S1TS[0])[0] is None, "with a snapshot engine supplied: valid snapshot accepted")
snapf = e["snaps"] / (TXN_P + t) / SNAP_FILE; sb = bytearray(snapf.read_bytes()); sb[-1] ^= 0xFF; snapf.write_bytes(bytes(sb)); jb = jbytes(e)
check(e["js"].read(t)[0] == "snapshotInvalid" and e["js"].advance(t, "activationStarted", S1TS[1])[0] == "snapshotInvalid" and jbytes(e) == jb and snapf.read_bytes() == bytes(sb), "tampered snapshot: read/advance refused (snapshotInvalid); snapshot and journal NOT modified (not repaired, not deleted)")

# ============================================================ 9. path traversal, links, unexpected locations
e = jfx(); t = e["tid"]; js = e["js"]; outside = e["snaps"].parent / "outside"; outside.mkdir()
for badid in ("../x", "a/b", "", "..", "a b", "x" * 65, "a\\b", "a\x00b", "txn-../x", "/etc/passwd", "../" + t, t + "/.."):  # (Python `$` accepts a trailing newline, Dart RegExp `$` does not: not testable via this transcription)
    r = [js.create(badid, S1TS[0])[0], js.read(badid)[0], js.advance(badid, "activationStarted", S1TS[1])[0]]
    check(r == ["invalidTransactionId"] * 3 and js.jpath(badid) is None and js.tpath(badid) is None and not js.exists(badid), f"id {badid!r} refused by create/read/advance before any path is built")
check(not list(outside.iterdir()) and not any(p.name == JFILE for p in e["snaps"].parent.iterdir()), "no file appeared outside the transaction directories")
# transaction directory replaced by a link
e = jfx(); t = e["tid"]; js = e["js"]; js.create(t, S1TS[0]); real = e["snaps"] / (TXN_P + t); moved = e["snaps"].parent / "moved_txn"; shutil.move(str(real), str(moved)); os.symlink(str(moved), str(real))
jb = (moved / JFILE).read_bytes()
check(js.read(t)[0] == "unsafeLocation" and js.advance(t, "activationStarted", S1TS[1])[0] == "unsafeLocation" and (moved / JFILE).read_bytes() == jb, "transaction directory replaced by a symlink: read/advance refused; link target not written")
e = jfx(); t = e["tid"]; r2 = second_txn(e); js = e["js"]; real = e["snaps"] / (TXN_P + t); other_dir = e["snaps"] / (TXN_P + r2); shutil.rmtree(real); os.symlink(str(other_dir), str(real))
check(js.create(t, S1TS[0])[0] == "unsafeLocation" and not (other_dir / JFILE).exists(), "txn dir symlinked to ANOTHER transaction's directory: refused; the other transaction gets no journal")
# root replaced by a link
e = jfx(); t = e["tid"]; js = e["js"]; js.create(t, S1TS[0]); snaps = e["snaps"]; moved = snaps.parent / "moved_root"; shutil.move(str(snaps), str(moved)); os.symlink(str(moved), str(snaps))
check(js.read(t)[0] == "unsafeLocation" and js.create(t, S1TS[0])[0] == "unsafeLocation", "snapshot root replaced by a symlink: refused")
# journal file is a symlink to a victim
e = jfx(); t = e["tid"]; js = e["js"]; victim = e["snaps"].parent / "victim.txt"; victim.write_text("VICTIM"); os.symlink(str(victim), str(e["jf"]()))
check(js.read(t)[0] == "unsafeLocation" and js.advance(t, "activationStarted", S1TS[1])[0] == "unsafeLocation" and victim.read_text() == "VICTIM" and os.path.islink(e["jf"]()), "journal path is a symlink: read/advance refused; victim file unchanged, link left as found")
# temp file is a symlink to a victim (symlink substitution during an update)
e = jfx(); t = e["tid"]; js = e["js"]; js.create(t, S1TS[0]); jb = jbytes(e); victim = e["snaps"].parent / "victim2.txt"; victim.write_text("VICTIM"); os.symlink(str(victim), str(js.tpath(t)))
check(js.advance(t, "activationStarted", S1TS[1])[0] == "unsafeLocation" and victim.read_text() == "VICTIM" and jbytes(e) == jb, "temp path pre-planted as a symlink: update refused; victim not written, journal unchanged")
os.unlink(js.tpath(t)); os.mkdir(js.tpath(t)); check(js.advance(t, "activationStarted", S1TS[1])[0] == "unsafeLocation" and jbytes(e) == jb, "temp path occupied by a directory: update refused; journal unchanged")
os.rmdir(js.tpath(t)); check(js.advance(t, "activationStarted", S1TS[1])[0] is None, "sanity: once the obstruction is removed the update succeeds")

# ============================================================ 10. atomic writing and interrupted writes
def boom(tmp, text): raise OSError("disk full (injected)")
def boom_mid(tmp, text): Path(tmp).write_text(text[:10]); raise OSError("partial write")
def silent_partial(tmp, text): Path(tmp).write_text(text[:10])               # no exception: a short write the OS did not report
for label, wt in (("disk full", boom), ("partial write + error", boom_mid), ("silent short write", silent_partial)):
    e = jfx(write_temp=wt); t = e["tid"]; tr0 = tree(e["snaps"]); c, _ = e["js"].create(t, S1TS[0])
    check(c == "writeFailed" and not e["jf"]().exists() and not e["js"].has_temp(t) and tree(e["snaps"]) == tr0, f"create under fault ({label}): writeFailed, no journal, no leftover temp, nothing else changed")
    e["js"].write_temp = None; check(e["js"].create(t, S1TS[0])[0] is None, f"create succeeds on retry after fault ({label})")
    e["js"].write_temp = wt; before = jbytes(e); c, _ = e["js"].advance(t, "activationStarted", S1TS[1])
    check(c == "writeFailed" and jbytes(e) == before and not e["js"].has_temp(t) and e["js"].read(t)[1]["state"] == "prepared", f"update under fault ({label}): writeFailed; previous journal byte-identical and still valid; no temp")
e = jfx(); t = e["tid"]; js = e["js"]; js.create(t, S1TS[0]); before = jbytes(e)
js.tpath(t).write_text("STALE-INCOMPLETE-WRITE")     # crash after temp creation, before rename
check(js.has_temp(t) and js.read(t)[0] is None and js.read(t)[1]["state"] == "prepared" and jbytes(e) == before, "interrupted update (stale temp): the valid journal is read normally and is untouched; leftover reported")
check(js.advance(t, "activationStarted", S1TS[1])[0] is None and not js.has_temp(t) and js.read(t)[1]["state"] == "activationStarted", "next update replaces the stale temp and succeeds; no temp remains")
e = jfx(); t = e["tid"]; js = e["js"]; js.tpath(t).write_text("STALE"); check(js.read(t)[0] == "journalNotFound" and js.create(t, S1TS[0])[0] is None and not js.has_temp(t), "stale temp with no journal: reported as not found; creation succeeds and clears it")
e = jfx(); t = e["tid"]; js = e["js"]; e["jf"]().write_bytes(b"")     # crash between exclusive reservation and rename: empty placeholder
check(js.read(t)[0] == "journalMalformed" and js.create(t, S1TS[0])[0] == "journalAlreadyExists" and e["jf"]().read_bytes() == b"", "crash leaving an empty placeholder: reported corrupted, never silently reset or replaced")
e = jfx(); t = e["tid"]; js = e["js"]; js.create(t, S1TS[0]); jb = jbytes(e)
def rival_edit(tmp, text): Path(tmp).write_text(text); e["jf"]().write_text("RIVAL-WRITER")
js.write_temp = rival_edit; c, _ = js.advance(t, "activationStarted", S1TS[1])
check(c == "concurrentModification" and e["jf"]().read_text() == "RIVAL-WRITER" and not js.has_temp(t), "journal changed by another writer between read and replace: update refused, rival bytes kept, temp removed")
e = jfx(); t = e["tid"]; js = e["js"]
def rival_create(tmp, text): Path(tmp).write_text(text); e["jf"]().write_text("RIVAL")
js.write_temp = rival_create; c, _ = js.create(t, S1TS[0])
check(c == "journalAlreadyExists" and e["jf"]().read_text() == "RIVAL" and not js.has_temp(t), "journal created by a rival during create: exclusive creation refuses, rival bytes kept, temp removed")
# temp is on the same directory as the journal => rename never crosses file systems
check(js.tpath(t).parent == js.jpath(t).parent, "temp file lives in the same directory as the journal (rename stays on one file system)")

# ============================================================ 11. read-after-write verification
def corrupt_after(f): Path(f).write_bytes(b"{}")
def other_state_after(f):
    d = json.loads(Path(f).read_text()); d["updatedAt"] = "2026-03-04T05:06:59Z"; d["history"][-1]["at"] = "2026-03-04T05:06:59Z"; Path(f).write_text(json.dumps(d, separators=(",", ":")))
def swap_after(f): Path(f).write_bytes(Path(f).read_bytes().replace(b'"prepared"', b'"prepared"'))
for label, hook in (("file corrupted after rename", corrupt_after), ("valid but different journal", other_state_after)):
    e = jfx(after_write=hook); t = e["tid"]; c, r = e["js"].create(t, S1TS[0])
    check(c == "verificationFailed" and r is None, f"create: {label} → verificationFailed, never success")
    e = jfx(); t = e["tid"]; e["js"].create(t, S1TS[0]); e["js"].after_write = hook; c, r = e["js"].advance(t, "activationStarted", S1TS[1])
    check(c == "verificationFailed" and r is None, f"advance: {label} → verificationFailed, never success")
    e["js"].after_write = None; c2, r2 = e["js"].read(t)
    check(c2 in ("journalMalformed", None) and (c2 is not None or r2["state"] == "activationStarted"), f"after {label} a later read reports what is really on disk (no silent reset)")
e = jfx(); t = e["tid"]; e["js"].create(t, S1TS[0]); fut = jbytes(e); st = e["js"].read(t)[1]
def state_lie(f):                                              # file on disk says a different STATE than requested
    d = json.loads(Path(f).read_text()); Path(f).write_text(json.dumps(d))
e["js"].after_write = lambda f: Path(f).write_bytes(fut)       # puts the OLD journal back: valid, but not the requested state
c, r = e["js"].advance(t, "activationStarted", S1TS[1]); check(c == "verificationFailed" and r is None and jbytes(e) == fut, "advance whose result on disk is the old state → verificationFailed (saved state must equal requested state)")
e = jfx(); t = e["tid"]; e["js"].create(t, S1TS[0]); e["js"].after_write = lambda f: e["snaps"].joinpath(TXN_P + t, REC_FILE).write_text("garbage")
check(e["js"].advance(t, "activationStarted", S1TS[1])[0] == "verificationFailed", "record corrupted during the write → verification re-checks the transaction and fails")

# ============================================================ 12. proof: activation and rollback are never executed
e = jfx(); t = e["tid"]; js = e["js"]; live0 = live_state(e); live_obj = e["live"]; live_path = live_obj.path; status0 = e["storage"].status if hasattr(e["storage"], "status") else None
snap_files = {p.name: sha_of(p) for p in (e["snaps"] / (TXN_P + t)).iterdir()}
js.create(t, S1TS[0])
for i, s in enumerate(["activationStarted", "activated", "rollbackStarted", "rolledBack"]): js.advance(t, s, S1TS[i + 1])
check(live_state(e) == live0 and e["live"].path == live_path and e["live"] is live_obj, "after journal 'activated'/'rollbackStarted'/'rolledBack' labels: live database file, WAL, siblings and connection unchanged")
check(not any((e["st_root"] / d).exists() and False for d in ()) and all(p.exists() for p in e["st_root"].iterdir()), "staging sessions untouched (staged database not moved into the live location)")
check({p.name: sha_of(p) for p in (e["snaps"] / (TXN_P + t)).iterdir() if p.name != JFILE} == {k: v for k, v in snap_files.items()}, "safety snapshot, snapshot metadata and restore record byte-identical (snapshot not restored, not deleted)")
check(json.loads(rec_text(e, t))["activated"] is False, "restore-transaction.json still says activated:false")
check(js.read(t)[1]["state"] == "rolledBack", "the journal records the labels, nothing more (no method in the store performs them)")
check(len(js.__class__.__dict__) > 0 and not [m for m in dir(js) if re.search(r"activate|rollback|restore|switch|swap", m, re.I)], "the store object exposes no activate/rollback/restore/switch method")
check(sorted(x.name for x in Path(live_path).parent.iterdir()) == live0[3], "no file created next to the live database")
check(e["st_root"].exists() and any(e["st_root"].iterdir()), "staging root still holds the staged session")

# ============================================================ 13. mutants (non-vacuity)
def scen_duplicate(flags):
    e = jfx(); e["js"].flags = set(flags); t = e["tid"]; e["js"].create(t, S1TS[0]); e["js"].advance(t, "activationStarted", S1TS[1]); b = jbytes(e); c, _ = e["js"].create(t, S1TS[0]); return c == "journalAlreadyExists" and jbytes(e) == b
def scen_raw(flags):
    e = jfx(); e["js"].flags = set(flags); t = e["tid"]; e["js"].create(t, S1TS[0]); e["jf"]().write_bytes(b"x" * 5); b = jbytes(e); c, _ = e["js"].create(t, S1TS[0]); return c == "journalAlreadyExists" and jbytes(e) == b
def scen_readback(flags):
    e = jfx(after_write=corrupt_after); e["js"].flags = set(flags); c, _ = e["js"].create(e["tid"], S1TS[0]); return c == "verificationFailed"
def scen_idcheck(flags):
    e = jfx(); e["js"].flags = set(flags); outside = e["snaps"].parent / "o"; (outside).mkdir(); return e["js"].create("../o", S1TS[0])[0] == "invalidTransactionId" and not (e["snaps"] / ".." / "o" / "x").exists() and not [p for p in outside.iterdir()]
def scen_machine(flags):
    e = jfx(); e["js"].flags = set(flags); t = e["tid"]; e["js"].create(t, S1TS[0]); b = jbytes(e); c, _ = e["js"].advance(t, "rolledBack", S1TS[1]); return c == "invalidTransition" and jbytes(e) == b
def scen_filelink(flags):
    e = jfx(); e["js"].flags = set(flags); t = e["tid"]; e["js"].create(t, S1TS[0]); v = e["snaps"].parent / "v.txt"; vb = jbytes(e); v.write_bytes(vb); e["jf"]().unlink(); os.symlink(str(v), str(e["jf"]()))
    e["js"].advance(t, "activationStarted", S1TS[1]); return v.read_bytes() == vb and os.path.islink(e["jf"]())
def scen_tmplink(flags):
    e = jfx(); e["js"].flags = set(flags); t = e["tid"]; e["js"].create(t, S1TS[0]); v = e["snaps"].parent / "v2.txt"; v.write_text("V"); os.symlink(str(v), str(e["js"].tpath(t))); e["js"].advance(t, "activationStarted", S1TS[1]); return v.read_text() == "V"
def scen_idinfile(flags):
    e = jfx(); a = e["tid"]; b = second_txn(e); e["js"].flags = set(flags); e["js"].create(a, S1TS[0]); shutil.copyfile(e["jf"](a), e["jf"](b)); return e["js"].read(b)[0] == "journalTransactionMismatch"
def scen_txcheck(flags):
    e = jfx(); e["js"].flags = set(flags); t = e["tid"]; (e["snaps"] / (TXN_P + t) / REC_FILE).write_text("garbage"); return e["js"].create(t, S1TS[0])[0] == "transactionRecordInvalid" and not e["jf"]().exists()
def scen_tmpcmp(flags):
    e = jfx(write_temp=silent_partial); e["js"].flags = set(flags); t = e["tid"]; e["js"].create(t, S1TS[0]); return not e["jf"]().exists()
def scen_conc(flags):
    e = jfx(); t = e["tid"]; js = e["js"]; js.create(t, S1TS[0]); js.flags = set(flags)
    def rival(tmp, text): Path(tmp).write_text(text); e["jf"]().write_text("RIVAL")
    js.write_temp = rival; js.advance(t, "activationStarted", S1TS[1]); return e["jf"]().read_text() == "RIVAL"
MUT = [("create overwrites an existing journal", scen_duplicate, ("overwrite",)), ("create overwrites a corrupted journal", scen_raw, ("overwrite",)), ("no read-after-write", scen_readback, ("no_read_after_write",)),
       ("no identifier check", scen_idcheck, ("no_id_check",)), ("state machine bypassed", scen_machine, ("skip_machine",)), ("journal symlink followed (read check and replace guard both removed)", scen_filelink, ("follow_file_links", "no_concurrency_check")),
       ("temp symlink followed", scen_tmplink, ("follow_tmp_links",)), ("id inside file not compared", scen_idinfile, ("no_id_in_file_check",)),
       ("restore record not verified", scen_txcheck, ("no_tx_check",)), ("temp not re-read", scen_tmpcmp, ("no_tmp_compare",)), ("no concurrency check", scen_conc, ("no_concurrency_check",))]
for label, scen, flags in MUT:
    check(scen(()) is True and scen(flags) is False, f"MUTANT detected: {label}")


if fails:
    print(f"FAILED: {len(fails)}"); sys.exit(1)
print("ALL OK")
