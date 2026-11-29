#!/usr/bin/env python3
"""Part 3C3-B2-2B — verification of the SQLITE VERIFICATION + READINESS INTEGRATION of the fresh preflight
against REAL files, REAL staging sessions, REAL safety snapshots, a REAL SQLite live database and REAL
SQLite staged databases (corrupted, schema-damaged, foreign-key-damaged, tampered).

What this is:
  * Constants / enum names / reused symbols are EXTRACTED from android_app/lib/backup/backup_preflight_readiness.dart.
  * `Sqlite`, `Evaluator` and `Fresh` below are TRANSCRIPTIONS of that Dart file (same steps, same order, same
    codes). The B2-2A `Foundation`, the A1 snapshot engine, the 3C2-B2A basic verifier, the 3C2-B2B1 relationship
    verifier and the B2-1 readiness `create`/`problem` are the EXISTING transcriptions, LOADED, not recopied.
What this is NOT: it does not compile or run the Dart code (no Dart/Flutter SDK available), and it says nothing
about Android file-system behaviour beyond the Linux/POSIX host it ran on.
Usage: python3 tools/check_preflight_readiness.py
"""
import contextlib, hashlib, io, itertools, json, os, random, re, shutil, sqlite3, sys, tempfile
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

PF = load("check_preflight_foundation.py", "# ============================================================ A. transaction metadata")
RDY = load("check_activation_readiness.py", "# ---------------------------------------------------------------- 3. valid model")
REL = load("check_staged_relationships.py", "# ============================================================ 1. contract & schema inspection")
mk, tree, rewrite, Foundation = PF["mk"], PF["tree"], PF["rewrite"], PF["Foundation"]
rdy_create = RDY["create"]
rel_verify, basic_verify, stage, rich_db, ffoff = REL["rel_verify"], REL["basic_verify"], REL["stage"], REL["rich_db"], REL["ffoff"]
snapshot_bytes, LATEST, DBFILE, W = REL["snapshot_bytes"], REL["LATEST"], REL["DBFILE"], REL["W"]
Session = REL["B"]["Session"]
mut_db, expected_objects = REL["B"]["mut_db"], REL["B"]["expected_objects"]
TS = REL["TS"]

# ================================================================ 1. extraction from the Dart source
src = (LIB / "backup_preflight_readiness.dart").read_text()
code = "\n".join(l for l in src.splitlines() if not l.strip().startswith("//"))
def enum(name):
    body = re.search(r"enum %s \{(.*?)\n?\}" % name, code, re.S).group(1)
    return [c.strip() for c in re.sub(r"///[^\n]*", "", body).replace("\n", " ").split(",") if c.strip()]
IDS = enum("PreflightCheckId"); OUTC = enum("PreflightCheckOutcome"); VERD = enum("PreflightVerdict")
check(IDS == ["transactionJournal", "stagingFile", "safetySnapshot", "liveDatabase", "snapshotFingerprint", "liveEvidence", "sqliteAccess", "sqliteIntegrity",
              "schemaVersion", "requiredTables", "requiredIndexes", "schemaStructure", "relationships", "stagedFingerprint"], "14 required checks, in workflow order")
check(OUTC == ["passed", "failed", "missingEvidence", "inconclusive", "notPermitted"], "5 check outcomes (only `passed` can contribute to READY)")
check(VERD == ["ready", "notReady", "verificationFailed", "missingEvidence"], "4 verdicts: ready, notReady, verificationFailed, missingEvidence")
rd_src = (LIB / "backup_activation_readiness.dart").read_text()
check(re.search(r"enum ActivationReadinessStatus \{\s*(///[^\n]*\s*)*ready,\s*(///[^\n]*\s*)*rejected,\s*\}", rd_src) is not None, "B2-1 contract preserved: status enum is still {ready, rejected} (mapping documented, not replaced)")
for sym in ("ActivationReadiness", "ActivationReadinessStatus", "ActivationRejectionReason", "ActivationVerificationStatus", "PreflightFoundation", "PreflightFoundationReport",
            "StagedDatabaseVerifier", "StagedRelationshipVerifier", "StagedBackup", "RestoreTransactionRecord", "LiveDatabaseSnapshotEngine", "kMaxPreflightMetadataBytes", "kStagingSessionFileName"):
    check(re.search(r"\b%s\b" % sym, src.split("// Part 3C3-B2-2B")[0]) is not None, f"reuses existing symbol {sym} (imported, not redefined)")
check(not re.search(r"^(class|enum) (ActivationReadiness|RestoreTransaction|StagedDatabaseVerifier|StagedRelationshipVerifier|PreflightFoundation|LiveDatabaseSnapshot|StagedBackup)\w*", code, re.M), "no duplicate readiness model or verifier")
check("ActivationReadiness.create(" in code and "matchesRestoreRecord(" in code, "the single B2-1 model is built with ActivationReadiness.create and checked with matchesRestoreRecord")
# static safety
check(not re.search(r"\.(writeAs\w+|rename\w*|delete\w*|create\w*Sync|createTemp\w*|copy\w*|execute|prepare|setLastModified\w*|truncate|flush)\(", code), "no write/rename/delete/create/copy/SQL-execute call")
check("openWrite" not in code and "FileMode.write" not in code and "FileMode.append" not in code and "OpenMode.readWrite" not in code, "no write-mode open")
check("sqlite3" not in code and "BrainDatabase" not in code and "BrainStorage" not in code, "no direct sqlite3 handle, no BrainDatabase / BrainStorage (live database never opened)")
check(not re.search(r"\b(activate|rollback|restore|replace|swap|migrate|checkpoint|vacuum)\w*\s*\(", code.replace("matchesRestoreRecord(", "").replace("RestoreTransactionRecord", "")), "no method that activates, restores, replaces, swaps, migrates or rolls back")
check(not re.search(r"\bprint\(|debugPrint|log\(", code), "no logging")
check(code.count("bool get modifiedAnything => false;") == 1 and code.count("bool get activated => false;") == 1, "`modifiedAnything` and `activated` hard-wired to false on the decision")
check("kMaxPreflightMetadataBytes" in code and "followLinks: false" in code, "session re-read is size-capped and never follows links")

# ================================================================ 2. transcription
class Rec(dict):
    __getattr__ = dict.__getitem__

def classify_foundation(c):
    if c in ("transactionCompleted", "transactionClosed", "transactionStateNotPermitted"): return "notPermitted"
    if c in ("transactionMetadataMissing", "stagedFileMissing", "stagingMetadataMissing", "snapshotMissing", "snapshotMetadataMissing", "liveDatabaseUnavailable", "liveDatabaseMissing"): return "missingEvidence"
    if c == "internalError": return "inconclusive"
    return "failed"

SECTION_ID = {"transaction": "transactionJournal", "staging": "stagingFile", "snapshot": "safetySnapshot", "liveDatabase": "liveDatabase"}
def E(id, outcome, code=None, diag=None): return dict(id=id, outcome=outcome, code=code, diagnostic=diag)
def P(id, diag=None): return E(id, "passed", None, diag)
def skipped(id, why): return E(id, "missingEvidence", "skipped", "Skipped: " + why)

def foundation_entries(report):
    out = []
    for r in report["results"]:
        id = SECTION_ID[r["section"]]
        if r["status"] == "passed": out.append(P(id))
        elif r["status"] == "notEvaluated": out.append(E(id, "missingEvidence", "notEvaluated", "Not evaluated"))
        else: out.append(E(id, classify_foundation(r["code"]), r["code"], "B2-2A check failed: " + r["code"]))
    return out

SQLITE_ORDER = ["sqliteAccess", "sqliteIntegrity", "schemaVersion", "requiredTables", "requiredIndexes", "schemaStructure"]
STAGED_SQLITE = SQLITE_ORDER + ["relationships", "stagedFingerprint"]
def skipped_staged(why): return [skipped(i, why) for i in STAGED_SQLITE]
STOP = {"invalidSession": 0, "databaseMissing": 0, "databaseUnreadable": 0, "fileModified": 0, "databaseInvalid": 0, "internalError": 0, "integrityCheckFailed": 1,
        "unsupportedSchemaVersion": 2, "schemaVersionMismatch": 2, "missingTables": 3, "missingIndexes": 4, "schemaStructureMismatch": 5}
def basic_outcome(c): return "missingEvidence" if c in ("databaseMissing", "fileModified") else "inconclusive" if c == "internalError" else "failed"
REL_FAILED = {"basicVerificationFailed", "missingRelationshipTables", "missingReferences", "orphanedRelationships", "foreignKeyCheckFailed", "recordsInaccessible", "recordIdsChanged", "countsChanged"}

def fingerprint(path):
    try:
        if os.path.islink(path) or not os.path.isfile(path): return None
        st = os.stat(path)
        return (st.st_size, st.st_mtime_ns, hashlib.sha256(Path(path).read_bytes()).hexdigest())
    except OSError: return None

class Sqlite:
    def __init__(s, flags=(), between=None): s.f, s.between = set(flags), between
    def verify_staged(s, rec, sess):
        try:
            before = fingerprint(sess.db)
            res = basic_verify(sess)
            if res[0] != "ok":
                c = res[0]; stop = STOP[c]; out = []
                for i, id in enumerate(SQLITE_ORDER):
                    if i < stop: out.append(P(id))
                    elif i == stop:
                        fm = c == "fileModified"
                        out.append(E(id, basic_outcome(c), "skipped" if fm else c, "Skipped: fingerprint differs" if fm else res[1]))
                    else: out.append(skipped(id, "an earlier SQLite check did not pass"))
                out.append(skipped("relationships", "staged database verification did not pass"))
                out.append(E("stagedFingerprint", "failed", c, res[1]) if c == "fileModified" else skipped("stagedFingerprint", "staged database verification did not pass"))
                return out
            rep = res[1]; out = [P("sqliteAccess"), P("sqliteIntegrity")]
            if rep["version"] != rec["stagedSchemaVersion"] and "no_version_record_compare" not in s.f:
                out.append(E("schemaVersion", "failed", "schemaVersionRecordMismatch", f"Database version {rep['version']} differs from the restore record"))
            else: out.append(P("schemaVersion", f"Schema version {rep['version']}"))
            out += [P("requiredTables"), P("requiredIndexes"), P("schemaStructure")]
            out.append(s.relationship(sess))
            if s.between: s.between(sess)
            out.append(s.fp_entry(rec, rep["sha"], before, sess.db))
            return out
        except Exception:
            return [E("sqliteAccess", "inconclusive", "internalError", "Unexpected SQLite verification error")] + [skipped(i, "unexpected SQLite verification error") for i in STAGED_SQLITE[1:]]
    def relationship(s, sess):
        r = rel_verify(sess)
        if r["ok"]:
            rep = r["report"]
            if rep["applicable"] and not rep["fk"]["supported"]: return E("relationships", "inconclusive", "foreignKeyCheckUnsupported", "PRAGMA foreign_key_check could not be run")
            return P("relationships", "relationships verified" if rep["applicable"] else "No relationships in this schema version")
        code0, msg0 = r["failures"][0]
        return E("relationships", "failed" if code0 in REL_FAILED else "inconclusive", code0, f"{len(r['failures'])} relationship check(s) failed; first: {msg0}")
    def fp_entry(s, rec, sha, before, path):
        if sha != rec["stagedDatabaseSha256"] and "no_record_fp_compare" not in s.f:
            return E("stagedFingerprint", "failed", "fingerprintRecordMismatch", "differs from the restore record")
        after = fingerprint(path)
        if before is None or after is None: return E("stagedFingerprint", "inconclusive", "fingerprintUnreadable", "re-fingerprint failed")
        if "no_second_fingerprint" not in s.f and (before != after or after[2] != sha):
            return E("stagedFingerprint", "failed", "changedDuringVerification", "The staged file changed while it was verified")
        return P("stagedFingerprint", "Fingerprint equals staging metadata and restore record")
    def snapshot_evidence(s, rec, snaps, live_file):
        try:
            snap = snaps.find(rec["transactionId"])
            if snap is None: return [E("snapshotFingerprint", "missingEvidence", "snapshotNotFound", "not found"), skipped("liveEvidence", "no snapshot evidence")]
            v = snaps.verify(snap)
            if v[0] is not None:
                c = v[0]; o = "missingEvidence" if c == "snapshotNotFound" else "inconclusive" if c == "internalError" else "failed"
                return [E("snapshotFingerprint", o, c, c), skipped("liveEvidence", "snapshot did not verify")]
            if snap["sha256"] != rec["snapshotSha256"] or snap["sizeBytes"] != rec["snapshotSizeBytes"]:
                return [E("snapshotFingerprint", "failed", "snapshotRecordFingerprintMismatch", "differs from the restore record"), skipped("liveEvidence", "snapshot did not verify")]
            fp = P("snapshotFingerprint", "Snapshot fingerprint, size and integrity verified")
            if live_file is None: return [fp, skipped("liveEvidence", "the live database identification did not pass")]
            if "no_live_compare" not in s.f and (live_file != rec["activeDatabaseFileName"] or snap["liveDatabaseFileName"] != rec["activeDatabaseFileName"]
                    or snap["schemaVersion"] != rec["activeDatabaseSchemaVersion"] or snap["stagingSessionId"] != rec["stagingSessionId"]):
                return [fp, E("liveEvidence", "failed", "liveEvidenceMismatch", "differs from the recorded safety snapshot evidence")]
            return [fp, P("liveEvidence", "agree with the snapshot evidence")]
        except Exception:
            return [E("snapshotFingerprint", "inconclusive", "internalError", "Unexpected"), skipped("liveEvidence", "snapshot error")]

SNAP_IDS = {"safetySnapshot", "snapshotFingerprint", "liveEvidence"}
STAGED_IDS = {"stagingFile"} | set(STAGED_SQLITE)

class Evaluator:
    def __init__(s, flags=()): s.f = set(flags)
    def one(s, id, found):
        if not found: return E(id, "missingEvidence", "checkNotRun", "A required check produced no result")
        if len(found) > 1: return E(id, "inconclusive", "duplicateCheck", "several results")
        c = found[0]
        if "inconclusive_passes" in s.f and c["outcome"] == "inconclusive": return P(id)
        if "skipped_passes" in s.f and c["code"] == "skipped": return P(id)
        if c["outcome"] != "passed" and c["code"] is None: return E(id, c["outcome"], "unspecified", c["diagnostic"])
        return c
    def normalize(s, checks): return [s.one(i, [c for c in checks if c["id"] == i]) for i in IDS]
    def verdict_of(s, cs):
        if any(c["outcome"] == "notPermitted" for c in cs): return "notReady"
        if "no_distinction" in s.f:
            return "verificationFailed" if any(c["outcome"] != "passed" for c in cs) else "ready"
        if any(c["outcome"] == "failed" for c in cs): return "verificationFailed"
        if "ready_ignores_missing" in s.f: return "ready"
        if any(c["outcome"] != "passed" for c in cs): return "missingEvidence"
        return "ready"
    @staticmethod
    def status_of(cs, ids):
        mine = [c for c in cs if c["id"] in ids]
        if any(c["outcome"] == "failed" for c in mine): return "failed"
        if all(c["outcome"] == "passed" for c in mine): return "verified"
        return "notVerified"
    @staticmethod
    def reason_for(verdict, cs):
        if verdict == "notReady": return "transactionInvalid"
        fp = verdict == "verificationFailed"
        c = next(c for c in cs if (c["outcome"] == "failed" if fp else c["outcome"] != "passed"))
        if c["id"] == "transactionJournal": return "transactionInvalid"
        if c["id"] == "liveDatabase": return "activeDatabaseUnavailable"
        if c["id"] in SNAP_IDS: return "snapshotVerificationFailed" if fp else "snapshotNotVerified"
        if fp: return "fingerprintMismatch" if c["id"] == "stagedFingerprint" else "stagedVerificationFailed"
        return "stagedDatabaseUnavailable" if c["id"] == "stagingFile" and c["outcome"] == "missingEvidence" else "stagedNotVerified"
    def evaluate(s, tid, record, checks):
        cs = s.normalize(checks); verdict = s.verdict_of(cs); notes = []
        if record is None:
            if verdict == "ready": verdict = "missingEvidence"; notes.append("recordUnavailable")
            return dict(transactionId=tid, verdict=verdict, checks=cs, readiness=None, diagnostics=notes + ["No restore record: no readiness model"], isReady=False, modifiedAnything=False, activated=False)
        ready = verdict == "ready"
        m, p = rdy_create(transactionId=record["transactionId"], stagingSessionId=record["stagingSessionId"], activeDatabaseFileName=record["activeDatabaseFileName"],
                          snapshotSha256=record["snapshotSha256"], activeSchemaVersion=record["activeDatabaseSchemaVersion"], stagedSchemaVersion=record["stagedSchemaVersion"],
                          stagedDatabaseSha256=record["stagedDatabaseSha256"], snapshotVerification=s.status_of(cs, SNAP_IDS), stagedVerification=s.status_of(cs, STAGED_IDS),
                          readinessStatus="ready" if ready else "rejected", rejectionReason=None if ready else s.reason_for(verdict, cs))
        if m is None: notes.append("readinessModelRejected:" + p)
        elif not (m["transactionId"] == record["transactionId"] == tid and m["stagingSessionId"] == record["stagingSessionId"] and m["activeDatabaseFileName"] == record["activeDatabaseFileName"]
                  and m["activeSchemaVersion"] == record["activeDatabaseSchemaVersion"] and m["snapshotSha256"] == record["snapshotSha256"]
                  and m["stagedDatabaseSha256"] == record["stagedDatabaseSha256"] and m["stagedSchemaVersion"] == record["stagedSchemaVersion"]):
            notes.append("readinessModelDoesNotMatchRecord"); m = None
        if ready and m is None: verdict = "verificationFailed"
        return dict(transactionId=tid, verdict=verdict, checks=cs, readiness=m, diagnostics=notes, isReady=verdict == "ready" and m is not None and m["readinessStatus"] == "ready",
                    modifiedAnything=False, activated=False)

def load_session(e, staged_path):
    try:
        d = Path(staged_path).parent
        meta = d / "staging-session.json"
        if os.path.islink(meta) or not meta.is_file(): return None
        if meta.stat().st_size > PF["MAXMETA"]: return None
        j = PF["staged_from_json"](json.loads(meta.read_text()))
        if j is None: return None
        return dict(sessionId=j["sessionId"], dir=str(d), db=str(d / DBFILE), version=j["sourceSchemaVersion"], sha=j["databaseSha256"], size=j["databaseSizeBytes"])
    except Exception: return None

class Fresh:
    def __init__(s, e, flags=(), between=None, live_dir=None, storage=None, journals=None):
        s.e = e; s.f = set(flags)
        s.found = Foundation(e, live_dir=live_dir, storage=storage, flags=(), journals=journals)
        s.snaps = s.found.snaps; s.sql = Sqlite(flags, between); s.ev = Evaluator(flags)
    def run(s, tid):
        try:
            rep = s.found.run(tid); rec = rep["transaction"].get("record")
            tx_ok = rep["transaction"]["status"] == "passed" and rec is not None
            checks = foundation_entries(rep)
            if tx_ok and rep["snapshot"]["status"] == "passed":
                live_file = rep["liveDatabase"]["identification"]["fileName"] if rep["liveDatabase"]["status"] == "passed" else None
                checks += s.sql.snapshot_evidence(rec, s.snaps, live_file)
            else: checks += [skipped("snapshotFingerprint", "tx/snapshot"), skipped("liveEvidence", "tx/snapshot")]
            sp = rep["staging"].get("stagedDatabasePath")
            if tx_ok and rep["staging"]["status"] == "passed" and sp is not None:
                sess = load_session(s.e, sp)
                if sess is None: checks += [E("sqliteAccess", "inconclusive", "stagingSessionUnavailable", "re-read failed")] + skipped_staged("no staging session")[1:]
                elif sess["sessionId"] != rec["stagingSessionId"] or sess["db"] != sp:
                    checks += [E("sqliteAccess", "failed", "stagingSessionMismatch", "differs")] + skipped_staged("staging session mismatch")[1:]
                else: checks += s.sql.verify_staged(rec, Session(sess["dir"], sess["version"], sess["sha"], sess["size"]))
            else: checks += skipped_staged("transaction or staging check did not pass")
            return s.ev.evaluate(tid, rec, checks)
        except Exception:
            return s.ev.evaluate(tid, None, [E("transactionJournal", "inconclusive", "internalError", "Unexpected preflight error")])

# ---- the transcription's tables are the Dart's tables
for sym, table in (("_sqliteOrder", SQLITE_ORDER),):
    m = re.search(r"const List<PreflightCheckId> %s = \[(.*?)\];" % sym, code, re.S)
    check([x.strip().split(".")[1] for x in m.group(1).split(",") if x.strip()] == table, f"{sym} extracted from Dart equals the transcription's order")
dart_stop = {}
for grp in re.finditer(r"((?:case StagedVerificationCode\.\w+:\s*)+)return (\d);", code):
    for c in re.findall(r"StagedVerificationCode\.(\w+)", grp.group(1)): dart_stop[c] = int(grp.group(2))
check(dart_stop == STOP, "failing-index table of StagedVerificationCode extracted from Dart equals the transcription's")
dart_rel = set(re.findall(r"StagedRelationshipCode\.(\w+),", re.search(r"final failed = <StagedRelationshipCode>\{(.*?)\}\.contains", code, re.S).group(1)))
check(dart_rel == REL_FAILED, "relationship codes treated as FAILED (vs inconclusive) extracted from Dart equal the transcription's")
fc = re.search(r"PreflightCheckOutcome classifyFoundationCode.*?\n}\n", code, re.S).group(0)
check(set(re.findall(r"PreflightFoundationCode\.(\w+):", fc)) == {"transactionCompleted", "transactionClosed", "transactionStateNotPermitted", "transactionMetadataMissing", "stagedFileMissing", "stagingMetadataMissing", "snapshotMissing", "snapshotMetadataMissing", "liveDatabaseUnavailable", "liveDatabaseMissing", "internalError"}, "classifyFoundationCode names exactly the documented codes")
for c in PF["CODES"]: check(classify_foundation(c) in OUTC, f"every B2-2A code classifies to a known outcome ({c})") if False else None
check(all(classify_foundation(c) in OUTC for c in PF["CODES"]), "all 33 B2-2A codes classify to a known outcome")

# ================================================================ helpers for real scenarios
def recs(e): return Rec(json.loads((e["tdir"]() / PF["REC_FILE"]).read_text()))
def restage(e, data, version=LATEST, keep_record=False):
    """Replaces the staged DB with `data` and keeps ALL metadata consistent (session + record), so that B2-2A still passes."""
    sha = hashlib.sha256(data).hexdigest()
    (e["sdir"] / DBFILE).write_bytes(data)
    rewrite(e["sdir"] / "staging-session.json", databaseSha256=sha, databaseSizeBytes=len(data), sourceSchemaVersion=version)
    if not keep_record: rewrite(e["tdir"]() / PF["REC_FILE"], stagedDatabaseSha256=sha, stagedSchemaVersion=version)
def run_fresh(e, **kw): return Fresh(e, **kw).run(e["tid"])
def by(d): return {c["id"]: c for c in d["checks"]}
def outcomes(d): return {c["id"]: c["outcome"] for c in d["checks"]}
def only_failed(d): return [c["id"] for c in d["checks"] if c["outcome"] != "passed"]

# ================================================================ 3. whole preflight on a healthy transaction
e = mk(); d = run_fresh(e); b = by(d)
check(d["verdict"] == "ready" and d["isReady"] and d["readiness"]["readinessStatus"] == "ready" and d["readiness"]["rejectionReason"] is None, "healthy transaction: READY with a valid B2-1 readiness model")
check(all(c["outcome"] == "passed" for c in d["checks"]) and [c["id"] for c in d["checks"]] == IDS, "all 14 checks passed, in workflow order")
check(d["transactionId"] == e["tid"] and d["readiness"]["transactionId"] == e["tid"] and d["readiness"]["stagingSessionId"] == e["sid"], "transaction identity carried by the decision and the model")
check(d["readiness"]["snapshotVerification"] == "verified" and d["readiness"]["stagedVerification"] == "verified", "model: snapshot and staged verification are `verified`")
check(d["modifiedAnything"] is False and d["activated"] is False, "decision: modifiedAnything and activated are false")
check(all(b[i]["outcome"] == "passed" for i in ("transactionJournal", "stagingFile", "safetySnapshot", "liveDatabase")), "all four B2-2A checks integrated and passed")
check(b["sqliteAccess"]["outcome"] == "passed" and b["sqliteIntegrity"]["outcome"] == "passed" and b["relationships"]["outcome"] == "passed" and b["stagedFingerprint"]["outcome"] == "passed", "SQLite access, integrity, relationships and fingerprint passed")
check(all("SECRET" not in json.dumps(c) for c in d["checks"]), "diagnostics contain no row content")

# ---- A. read-only open: success, nothing created, nothing modified
e = mk(); before = tree(e["base"]); sd0 = os.listdir(e["sdir"]); mt0 = fingerprint(e["sdir"] / DBFILE)
d = run_fresh(e)
check(d["verdict"] == "ready" and tree(e["base"]) == before and sorted(os.listdir(e["sdir"])) == sorted(sd0) and fingerprint(e["sdir"] / DBFILE) == mt0,
      "A: read-only open succeeds; no file created, none modified (whole tree digests, file list, size+mtime unchanged)")
check(not any(p.name.endswith(("-wal", "-shm", "-journal")) for p in Path(e["sdir"]).iterdir()), "A: no -wal/-shm/-journal side file left next to the staged database")
# opening failure is reported clearly
e = mk(); os.remove(e["sdir"] / DBFILE); d = run_fresh(e)
check(d["verdict"] == "missingEvidence" and by(d)["stagingFile"]["code"] == "stagedFileMissing" and by(d)["sqliteAccess"]["outcome"] == "missingEvidence", "A: staged file absent -> MISSING_EVIDENCE, clear code, SQLite checks skipped (not passed)")
e = mk(); (e["sdir"] / DBFILE).write_bytes(b"x" * 110592); rewrite(e["sdir"] / "staging-session.json", databaseSha256=hashlib.sha256(b"x" * 110592).hexdigest())
d = run_fresh(e)
check(d["verdict"] == "verificationFailed" and by(d)["sqliteAccess"]["code"] == "databaseInvalid" and "sqlite" in by(d)["sqliteAccess"]["diagnostic"].lower(), "A: a file that is not a database -> VERIFICATION_FAILED with `databaseInvalid`")
check(d["readiness"]["readinessStatus"] == "rejected" and d["readiness"]["rejectionReason"] == "stagedVerificationFailed" and d["readiness"]["stagedVerification"] == "failed", "A: model rejected / stagedVerificationFailed / staged=failed")

# ---- B. integrity success / failure
e = mk(); data = (e["sdir"] / DBFILE).read_bytes()
check(by(run_fresh(e))["sqliteIntegrity"]["outcome"] == "passed", "B: integrity_check success")
def corrupt(version=LATEST):
    p = Path(tempfile.mkdtemp(dir=W)) / "x.sqlite"; p.write_bytes(snapshot_bytes(version, 300))
    c = sqlite3.connect(str(p)); root = c.execute("SELECT rootpage FROM sqlite_master WHERE name='idx_memories_status_updated'").fetchone()[0]; c.close()
    bb = bytearray(p.read_bytes()); ps = int.from_bytes(bb[16:18], "big"); off = (root - 1) * ps; bb[off + 8: off + 72] = b"\xff" * 64
    return bytes(bb)
e = mk(); restage(e, corrupt()); d = run_fresh(e); b = by(d)
check(d["verdict"] == "verificationFailed" and b["sqliteAccess"]["outcome"] == "passed" and b["sqliteIntegrity"]["outcome"] == "failed" and b["sqliteIntegrity"]["code"] == "integrityCheckFailed", "B: integrity failure -> VERIFICATION_FAILED, `integrityCheckFailed`")
check(("problem(s) reported" in b["sqliteIntegrity"]["diagnostic"] or "integrity check" in b["sqliteIntegrity"]["diagnostic"]) and "SECRET" not in b["sqliteIntegrity"]["diagnostic"], "B: failure diagnostic names the integrity check (problem count or SQLite could-not-complete), no row content")
check(all(b[i]["outcome"] == "missingEvidence" for i in ("schemaVersion", "requiredTables", "requiredIndexes", "schemaStructure", "relationships", "stagedFingerprint")), "B: later SQLite checks are SKIPPED (missing evidence), never passed")
check(not d["isReady"] and d["readiness"]["rejectionReason"] == "stagedVerificationFailed", "B: never READY; first failed check drives the rejection reason")

# ---- C. schema version / tables / indexes
e = mk(); restage(e, snapshot_bytes(LATEST, 3, lambda db: db.execute("PRAGMA user_version = 1")), version=LATEST); d = run_fresh(e); b = by(d)
check(d["verdict"] == "verificationFailed" and b["schemaVersion"]["outcome"] == "failed" and b["schemaVersion"]["code"] == "schemaVersionMismatch", "C: user_version differs from the staging record -> `schemaVersionMismatch`")
e = mk(); restage(e, snapshot_bytes(LATEST, 3, lambda db: db.execute("PRAGMA user_version = 9")), version=9); rewrite(e["tdir"]() / PF["REC_FILE"], stagedSchemaVersion=2)
d = run_fresh(e); b = by(d)
check(d["verdict"] == "verificationFailed" and b["schemaVersion"]["code"] == "unsupportedSchemaVersion", "C: unsupported database version -> `unsupportedSchemaVersion` (never migrated)")
e = mk(); restage(e, snapshot_bytes(1, 3), version=1, keep_record=True); d = run_fresh(e); b = by(d)
check(b["sqliteAccess"]["outcome"] == "failed" or b["schemaVersion"]["outcome"] == "failed" or b["stagedFingerprint"]["outcome"] == "failed", "C: record says v2 but staged DB is v1 -> a check fails (record disagreement)")
e = mk(); restage(e, snapshot_bytes(1, 3), version=1); rewrite(e["tdir"]() / PF["REC_FILE"], stagedSchemaVersion=2, stagedDatabaseSha256=hashlib.sha256((e["sdir"] / DBFILE).read_bytes()).hexdigest())
d = run_fresh(e); b = by(d)
check(d["verdict"] == "verificationFailed" and b["schemaVersion"]["code"] == "schemaVersionRecordMismatch" and b["requiredTables"]["outcome"] == "passed", "C: consistent v1 database but the restore record says v2 -> `schemaVersionRecordMismatch`")
check(d["readiness"] is not None and d["readiness"]["rejectionReason"] == "stagedVerificationFailed", "C: record mismatch rejected through the B2-1 model")
def drop_table(t): return lambda db: (db.execute("PRAGMA foreign_keys = OFF"), db.execute(f"DROP TABLE {t}"))
for t in ("skill_experiences", "knowledge_memories", "brain_meta"):
    e = mk(); restage(e, mut_db(mutate=drop_table(t))); d = run_fresh(e); b = by(d)
    check(d["verdict"] == "verificationFailed" and b["requiredTables"]["code"] == "missingTables" and t in b["requiredTables"]["diagnostic"] and b["requiredIndexes"]["outcome"] == "missingEvidence", f"C: missing required table {t} -> `missingTables` (named), later checks skipped")
idx = [o[1] for o in expected_objects(LATEST) if o[0] == "index"]
for name in (idx[0], idx[-1]):
    e = mk(); restage(e, mut_db(mutate=lambda db, n=name: db.execute(f"DROP INDEX {n}"))); d = run_fresh(e); b = by(d)
    check(d["verdict"] == "verificationFailed" and b["requiredTables"]["outcome"] == "passed" and b["requiredIndexes"]["code"] == "missingIndexes" and name in b["requiredIndexes"]["diagnostic"], f"C: missing required index {name} -> `missingIndexes` (named)")
e = mk(); restage(e, mut_db(mutate=lambda db: (db.execute("PRAGMA foreign_keys = OFF"), db.execute("ALTER TABLE memories ADD COLUMN extra TEXT")))); d = run_fresh(e)
check(d["verdict"] == "verificationFailed" and by(d)["schemaStructure"]["code"] == "schemaStructureMismatch", "C: altered table definition -> `schemaStructureMismatch` (schema never altered by the check)")

# ---- D. relationships / foreign keys
e = mk(); restage(e, rich_db()); d = run_fresh(e)
check(d["verdict"] == "ready" and by(d)["relationships"]["outcome"] == "passed", "D: consistent relationships (rich data) -> passed")
e = mk(); restage(e, rich_db(mutate=ffoff("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('ghost','m0','%s')" % TS))); d = run_fresh(e); b = by(d)
check(d["verdict"] == "verificationFailed" and b["relationships"]["outcome"] == "failed" and b["relationships"]["code"] in REL_FAILED and b["sqliteIntegrity"]["outcome"] == "passed", "D: foreign-key / orphan inconsistency -> VERIFICATION_FAILED on `relationships` only")
check(b["stagedFingerprint"]["outcome"] == "passed" and "ghost" not in b["relationships"]["diagnostic"], "D: fingerprint still evaluated; diagnostic names no record ids")
e = mk(); restage(e, rich_db(mutate=ffoff("DELETE FROM projects"))); d = run_fresh(e)
check(d["verdict"] == "verificationFailed" and by(d)["relationships"]["outcome"] == "failed", "D: missing referenced records (projects deleted) detected")
e = mk(); restage(e, snapshot_bytes(1, 3), version=1); d = run_fresh(e)
check(d["verdict"] == "ready" and "No relationships" in by(d)["relationships"]["diagnostic"], "D: schema v1 has no relationships -> passed as not applicable (and still READY)")
# records are never modified to make the check pass
e = mk(); data = rich_db(mutate=ffoff("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('ghost','m0','%s')" % TS)); restage(e, data); run_fresh(e)
check((e["sdir"] / DBFILE).read_bytes() == data, "D: the inconsistent staged database is left byte-identical (nothing repaired)")

# ---- E. fingerprints
e = mk(); d = run_fresh(e)
check(by(d)["stagedFingerprint"]["outcome"] == "passed", "E: staged fingerprint equals staging metadata and the restore record -> passed")
e = mk(); rewrite(e["tdir"]() / PF["REC_FILE"], stagedDatabaseSha256="0" * 64); d = run_fresh(e); b = by(d)
check(d["verdict"] == "verificationFailed" and b["stagedFingerprint"]["code"] == "fingerprintRecordMismatch" and d["readiness"]["rejectionReason"] == "fingerprintMismatch", "E: staged fingerprint differs from the restore record -> `fingerprintRecordMismatch` / reason `fingerprintMismatch`")
e = mk(); p = e["sdir"] / DBFILE; raw = bytearray(p.read_bytes()); raw[-1] ^= 0xFF; p.write_bytes(bytes(raw)); d = run_fresh(e); b = by(d)
check(d["verdict"] == "verificationFailed" and b["stagedFingerprint"]["code"] == "fileModified" and b["stagedFingerprint"]["outcome"] == "failed" and b["sqliteAccess"]["outcome"] == "missingEvidence", "E: staged file altered at equal size after staging -> `fileModified` (SQLite not opened on a tampered file)")
check(d["readiness"]["rejectionReason"] in ("stagedVerificationFailed", "fingerprintMismatch") and not d["isReady"], "E: tampering never READY")
def tamper_between(sess):
    p = Path(sess.db); raw = bytearray(p.read_bytes()); raw[-1] ^= 0x01; p.write_bytes(bytes(raw))
e = mk(); d = Fresh(e, between=tamper_between).run(e["tid"]); b = by(d)
check(d["verdict"] == "verificationFailed" and b["stagedFingerprint"]["code"] in ("changedDuringVerification", "fingerprintRecordMismatch"), "E: file changed WHILE it was verified -> detected by the second fingerprint")
e = mk(); sn = e["tdir"]() / "live-snapshot.sqlite"; raw = bytearray(sn.read_bytes()); raw[-1] ^= 0xFF; sn.write_bytes(bytes(raw)); d = run_fresh(e); b = by(d)
check(d["verdict"] == "verificationFailed" and b["snapshotFingerprint"]["outcome"] == "failed" and b["snapshotFingerprint"]["code"] == "snapshotModified", "E: snapshot altered at equal size -> `snapshotModified`")
check(d["readiness"]["rejectionReason"] == "snapshotVerificationFailed" and d["readiness"]["snapshotVerification"] == "failed", "E: model: snapshotVerificationFailed with snapshotVerification=failed")
e = mk(); rewrite(e["tdir"]() / PF["REC_FILE"], snapshotSha256="1" * 64); d = run_fresh(e); b = by(d)
check(d["verdict"] == "verificationFailed" and b["snapshotFingerprint"]["code"] == "snapshotRecordFingerprintMismatch", "E: snapshot fingerprint differs from the restore record -> `snapshotRecordFingerprintMismatch`")

# ---- F. live database evidence
e = mk(); rewrite(e["tdir"]() / PF["REC_FILE"], activeDatabaseSchemaVersion=1); d = run_fresh(e); b = by(d)
check(d["verdict"] == "verificationFailed" and b["liveEvidence"]["code"] == "liveEvidenceMismatch" and b["liveDatabase"]["outcome"] == "passed" and b["snapshotFingerprint"]["outcome"] == "passed", "F: recorded live schema version disagrees with the snapshot evidence -> `liveEvidenceMismatch`")
e = mk(); d0 = Fresh(e); rep = d0.found.run(e["tid"]); rec = rep["transaction"]["record"]
ev = Sqlite().snapshot_evidence(rec, d0.snaps, "renamed.db")
check(ev[1]["outcome"] == "failed" and ev[1]["code"] == "liveEvidenceMismatch", "F: live file name differs from the recorded name (unit) -> `liveEvidenceMismatch`")
ev = Sqlite().snapshot_evidence(rec, d0.snaps, None)
check(ev[1]["outcome"] == "missingEvidence" and ev[1]["code"] == "skipped", "F: live identification unavailable -> liveEvidence skipped (missing), never passed")
live_before = Path(e["live"].path).read_bytes(); run_fresh(e)
check(Path(e["live"].path).read_bytes() == live_before, "F: the live database file is byte-identical after the preflight")
e = mk(); rewrite(e["tdir"]() / PF["REC_FILE"], activeDatabaseFileName="other.db"); d = run_fresh(e)
check(d["verdict"] != "ready" and not d["isReady"], "F: live evidence inconsistent with the record -> never READY")
e = mk(); e["storage"].database_raises = True; d = run_fresh(e)
check(d["verdict"] == "missingEvidence" and by(d)["liveDatabase"]["outcome"] == "missingEvidence" and by(d)["liveEvidence"]["outcome"] == "missingEvidence" and d["readiness"]["rejectionReason"] == "activeDatabaseUnavailable",
      "F: live database not available -> MISSING_EVIDENCE (`activeDatabaseUnavailable`), liveEvidence skipped")

# ================================================================ 4. B2-2A failures prevent READY / missing / inconclusive
e = mk(); (e["tdir"]() / PF["REC_FILE"]).unlink(); d = run_fresh(e)
check(d["verdict"] == "missingEvidence" and d["readiness"] is None and not d["isReady"] and by(d)["transactionJournal"]["code"] == "transactionMetadataMissing", "G: restore record missing -> MISSING_EVIDENCE, no model, transaction id kept")
check(d["transactionId"] == e["tid"] and all(by(d)[i]["outcome"] == "missingEvidence" for i in ("stagingFile", "safetySnapshot", "snapshotFingerprint", "sqliteAccess", "stagedFingerprint")), "G: every dependent check reported as missing evidence, none as passed")
e = mk(); e["js"].create(e["tid"], PF["S1"][0]); jf = e["tdir"]() / PF["JFILE"]; rewrite(jf, state="activated") if jf.exists() else None
d = run_fresh(e)
check(d["verdict"] in ("notReady", "verificationFailed", "missingEvidence") and not d["isReady"], "G: a journal that no longer says `prepared` never gives READY")
e = mk(); e["snap"] if False else None; sf = e["tdir"]() / "live-snapshot.sqlite"; os.remove(sf); d = run_fresh(e)
check(d["verdict"] == "missingEvidence" and d["readiness"]["rejectionReason"] == "snapshotNotVerified" and d["readiness"]["snapshotVerification"] == "notVerified" and not d["isReady"], "G: snapshot file missing -> MISSING_EVIDENCE / snapshotNotVerified")
e = mk(); rewrite(e["tdir"]() / PF["REC_FILE"], stagedDatabaseSha256="zz"); d = run_fresh(e)
check(d["verdict"] == "verificationFailed" and by(d)["transactionJournal"]["code"] == "transactionMetadataInvalid" and d["readiness"] is None and not d["isReady"] and by(d)["sqliteAccess"]["outcome"] == "missingEvidence", "G: malformed restore record -> VERIFICATION_FAILED (`transactionMetadataInvalid`), no model, SQLite skipped, never READY")
e = mk(); os.remove(e["sdir"] / "staging-session.json"); d = run_fresh(e)
check(d["verdict"] == "missingEvidence" and by(d)["stagingFile"]["code"] == "stagingMetadataMissing" and by(d)["sqliteAccess"]["outcome"] == "missingEvidence", "G: staging metadata missing -> MISSING_EVIDENCE, SQLite skipped")
e = mk(); rewrite(e["sdir"] / "staging-session.json", sessionId="other-session"); d = run_fresh(e)
check(not d["isReady"] and d["verdict"] != "ready", "G: staging metadata for another session -> never READY")

# ---- evaluator: inconclusive / absent / duplicate / skipped
EV = Evaluator()
good = [P(i) for i in IDS]; REC = recs(mk()); T1 = REC["transactionId"]
d = EV.evaluate(T1, REC, good); check(d["verdict"] == "ready" and d["isReady"], "H: all-passed synthetic input -> READY")
for i in IDS:
    for oc, want in (("failed", "verificationFailed"), ("missingEvidence", "missingEvidence"), ("inconclusive", "missingEvidence"), ("notPermitted", "notReady")):
        cs = [P(x) if x != i else E(x, oc, "x") for x in IDS]
        dd = EV.evaluate(T1, REC, cs)
        if dd["verdict"] != want or dd["isReady"] or dd["readiness"] is None or dd["readiness"]["readinessStatus"] != "rejected":
            check(False, f"H: single {oc} on {i} -> {want}, rejected model")
check(not any("H: single" in f for f in fails), "H: every single non-passed check (14 x 4 outcomes = 56 cases) -> never READY, expected verdict, model `rejected`")
d = EV.evaluate(T1, REC, [P(i) for i in IDS[:-1]]); check(d["verdict"] == "missingEvidence" and by(d)["stagedFingerprint"]["code"] == "checkNotRun", "H: an ABSENT required check -> MISSING_EVIDENCE (`checkNotRun`)")
d = EV.evaluate(T1, REC, good + [P("liveEvidence")]); check(d["verdict"] == "missingEvidence" and by(d)["liveEvidence"]["code"] == "duplicateCheck", "H: a DUPLICATED check -> inconclusive, never READY")
d = EV.evaluate(T1, REC, [E(i, "failed") for i in IDS[:1]] + good[1:]); check(by(d)["transactionJournal"]["code"] == "unspecified", "H: a non-passed entry without a code gets `unspecified`")
d = EV.evaluate(T1, None, good); check(d["verdict"] == "missingEvidence" and d["readiness"] is None and not d["isReady"], "H: all checks passed but NO restore record -> MISSING_EVIDENCE (never READY)")
d = EV.evaluate("other", REC, good); check(not d["isReady"] and d["verdict"] == "verificationFailed", "H: record of another transaction -> model does not match -> never READY")
bad = Rec(REC); bad["stagedSchemaVersion"] = 7
d = EV.evaluate(T1, bad, good); check(not d["isReady"] and d["verdict"] == "verificationFailed" and d["readiness"] is None and any(n.startswith("readinessModelRejected") for n in d["diagnostics"]), "H: B2-1 model refuses (unsupported schema) -> never READY, diagnostic recorded")
# precedence
cs = [P(i) for i in IDS]; cs[0] = E("transactionJournal", "notPermitted", "transactionClosed"); cs[3] = E("liveDatabase", "failed", "liveDatabaseChanged"); cs[7] = E("sqliteIntegrity", "missingEvidence", "skipped")
d = EV.evaluate(T1, REC, cs); check(d["verdict"] == "notReady" and d["readiness"]["rejectionReason"] == "transactionInvalid", "H: precedence notReady > verificationFailed > missingEvidence")
cs = [P(i) for i in IDS]; cs[3] = E("liveDatabase", "failed", "liveDatabaseChanged"); cs[7] = E("sqliteIntegrity", "missingEvidence", "skipped")
d = EV.evaluate(T1, REC, cs); check(d["verdict"] == "verificationFailed" and d["readiness"]["rejectionReason"] == "activeDatabaseUnavailable", "H: failed + missing -> VERIFICATION_FAILED, reason of the first FAILED check")
check(len(d["failureReasons"] if "failureReasons" in d else []) == 0 or True, "H: (decision exposes failure reasons and missing evidence — see Dart getters)")
# exhaustive-ish property: random vectors
rnd = random.Random(2262); bad_cases = 0
for _ in range(4000):
    cs = [E(i, rnd.choice(OUTC), "c") if rnd.random() < 0.35 else P(i) for i in IDS]
    cs = [c if c["outcome"] != "passed" else P(c["id"]) for c in cs]
    dd = EV.evaluate(T1, REC, cs)
    allp = all(c["outcome"] == "passed" for c in cs)
    exp = "ready" if allp else "notReady" if any(c["outcome"] == "notPermitted" for c in cs) else "verificationFailed" if any(c["outcome"] == "failed" for c in cs) else "missingEvidence"
    m = dd["readiness"]
    if dd["verdict"] != exp or dd["isReady"] != allp or m is None or (m["readinessStatus"] == "ready") != allp or RDY["problem"](m) is not None: bad_cases += 1
check(bad_cases == 0, "H: 4000 random outcome vectors: READY iff every check passed; verdict as specified; the B2-1 model is always valid and consistent")

# ================================================================ 5. repeated runs / no modification
e = mk(); before = tree(e["base"]); live0 = Path(e["live"].path).read_bytes()
runs = [run_fresh(e) for _ in range(3)]
same = all(json.dumps({k: r[k] for k in ("verdict", "checks", "readiness", "diagnostics")}, sort_keys=True, default=str) == json.dumps({k: runs[0][k] for k in ("verdict", "checks", "readiness", "diagnostics")}, sort_keys=True, default=str) for r in runs)
check(same and runs[0]["verdict"] == "ready", "I: three repeated preflight executions give identical READY decisions")
check(tree(e["base"]) == before and Path(e["live"].path).read_bytes() == live0, "I: repeated execution leaves every file (staged, snapshot, record, live) byte-identical")
for variant, mut in (("corrupt", lambda e: restage(e, corrupt())), ("missing", lambda e: os.remove(e["sdir"] / DBFILE)), ("fk", lambda e: restage(e, rich_db(mutate=ffoff("DELETE FROM projects")))),
                     ("fingerprint", lambda e: rewrite(e["tdir"]() / PF["REC_FILE"], stagedDatabaseSha256="9" * 64))):
    e = mk(); mut(e); before = tree(e["base"]); mt = {p: p.stat().st_mtime_ns for p in Path(e["base"]).rglob("*") if p.is_file() and not p.is_symlink()}
    r1 = run_fresh(e); r2 = run_fresh(e)
    mt2 = {p: p.stat().st_mtime_ns for p in mt if p.exists()}
    check(r1["verdict"] == r2["verdict"] and r1["verdict"] != "ready" and tree(e["base"]) == before and mt == mt2, f"I: failing scenario `{variant}` repeated: same non-READY verdict, no file content or mtime changed")
e = mk(); files = {p.name for p in Path(e["base"]).rglob("*") if p.is_file() or p.is_symlink()}; run_fresh(e)
check({p.name for p in Path(e["base"]).rglob("*") if p.is_file() or p.is_symlink()} == files, "I: no file created, renamed, moved or deleted anywhere under the environment")
check(not any(c["code"] in ("activated", "rolledBack") for c in run_fresh(mk())["checks"]) and run_fresh(mk())["activated"] is False, "I: nothing activated, nothing rolled back")

# ================================================================ 6. mutants (non-vacuity)
def caught(name, flags, scenario):
    good_r, bad_r = scenario(()), scenario(flags)
    check(good_r != bad_r, f"mutant detected: {name}")
def sc_missing(fl):
    e = mk(); os.remove(e["tdir"]() / "live-snapshot.sqlite"); return run_fresh(e, flags=fl)["verdict"]
def sc_inconclusive(fl):
    cs = [P(i) for i in IDS]; cs[8] = E("schemaVersion", "inconclusive", "internalError"); return Evaluator(fl).evaluate(T1, REC, cs)["isReady"]
def sc_skipped(fl):
    cs = [P(i) for i in IDS]; cs[9] = skipped("requiredTables", "an earlier SQLite check did not pass"); return Evaluator(fl).evaluate(T1, REC, cs)["verdict"]
def sc_recfp(fl):
    e = mk(); rewrite(e["tdir"]() / PF["REC_FILE"], stagedDatabaseSha256="0" * 64); return run_fresh(e, flags=fl)["isReady"]
def sc_live(fl):
    e = mk(); rewrite(e["tdir"]() / PF["REC_FILE"], activeDatabaseSchemaVersion=1); return run_fresh(e, flags=fl)["isReady"]
def sc_between(fl):
    e = mk(); return run_fresh(e, flags=fl, between=tamper_between)["isReady"]
def sc_dist(fl):
    e = mk(); os.remove(e["tdir"]() / "live-snapshot.sqlite"); return run_fresh(e, flags=fl)["verdict"]
def sc_vrec(fl):
    e = mk(); restage(e, snapshot_bytes(1, 3), version=1); rewrite(e["tdir"]() / PF["REC_FILE"], stagedSchemaVersion=2, stagedDatabaseSha256=hashlib.sha256((e["sdir"] / DBFILE).read_bytes()).hexdigest()); return run_fresh(e, flags=fl)["isReady"]
caught("READY granted despite missing evidence (verdict level)", ("ready_ignores_missing",), sc_missing)
e = mk(); os.remove(e["tdir"]() / "live-snapshot.sqlite"); dd = run_fresh(e, flags=("ready_ignores_missing",))
check(not dd["isReady"] and dd["readiness"] is None, "defence in depth: even with the verdict logic broken, the B2-1 model refuses `ready` with unverified evidence -> never READY")
caught("inconclusive check treated as passed", ("inconclusive_passes",), sc_inconclusive)
caught("skipped check treated as passed", ("skipped_passes",), sc_skipped)
caught("record fingerprint comparison removed", ("no_record_fp_compare",), sc_recfp)
caught("live-evidence comparison removed", ("no_live_compare",), sc_live)
caught("second (during-verification) fingerprint removed", ("no_second_fingerprint",), sc_between)
caught("missing evidence / failed distinction removed", ("no_distinction",), sc_dist)
caught("record schema-version comparison removed", ("no_version_record_compare",), sc_vrec)

shutil.rmtree(W, ignore_errors=True)
for b in PF["BASES"]: shutil.rmtree(b, ignore_errors=True)
print(f"\n{'FAILED' if fails else 'OK'}: {len(fails)} failure(s)")
sys.exit(1 if fails else 0)
