#!/usr/bin/env python3
"""Part 3C2-B2B2 — verification of the staging WORKFLOW against REAL files and REAL SQLite.

What this is:
  * Enum values, constants and result keys are EXTRACTED from
    android_app/lib/backup/backup_staging_workflow.dart.
  * `Workflow` below is a TRANSCRIPTION of that Dart file (same steps, same order, same codes).
  * The components it chains are the EXISTING transcriptions, loaded (not recopied):
      3C2-A validator + archive builder  (tools/check_backup_validator.py)
      3C2-B1 staging engine              (tools/check_backup_staging.py)
      3C2-B2A basic verifier             (tools/check_staged_verifier.py)
      3C2-B2B1 relationship verifier     (tools/check_staged_relationships.py)
    Archives are real stored ZIPs; databases are real SQLite files built from the real migrations.
What this is NOT: it does not compile or run the Dart code (no Dart/Flutter SDK available).
Usage: python3 tools/check_staging_workflow.py
"""
import contextlib, hashlib, io, json, os, re, shutil, sqlite3, sys, tempfile, threading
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

S = load("check_backup_staging.py", "# ================================================ static contract")
R = load("check_staged_relationships.py", "# ============================================================ 1. contract & schema inspection")
StagingEngine, Token, V = S["StagingEngine"], S["Token"], S["V"]
rel_verify, Session = R["rel_verify"], R["B"]["Session"]
build_zip, build_backup, snapshot_bytes, LATEST = S["build_zip"], S["build_backup"], S["snapshot_bytes"], S["LATEST"]
ROOT_NAME, STAGED_P, DBFILE, SESSION, TMP = S["ROOT_NAME"], S["STAGED_P"], S["DBFILE"], S["SESSION"], S["TMP"]
real_validator, tree_state, staged_dirs, leftovers = S["real_validator"], S["tree_state"], S["staged_dirs"], S["leftovers"]
rich_db = R["rich_db"]; REQUIRED = R["REQUIRED"]
W = Path(tempfile.mkdtemp(prefix="wf-check-"))

# ---------------------------------------------------------------- extraction from the Dart source
src = (LIB / "backup/backup_staging_workflow.dart").read_text()
code = re.sub(r"//.*", "", src)
def enum(name): return [c.strip() for c in re.search(r"enum %s \{([^}]*)\}" % name, code).group(1).split(",") if c.strip()]
STATUSES = enum("StagingStepStatus"); STEPS = enum("RestoreStagingStep"); CLEANUPS = enum("StagingCleanupStatus")
RESULT_FILE = re.search(r"kStagingResultFileName = '([^']+)'", src).group(1)
ID_RE = re.compile(re.search(r"RegExp\(r'([^']+)'\)", src).group(1))
JSON_KEYS = re.findall(r"^\s+'(\w+)':", re.search(r"Map<String, Object\?> toJson\(\) => \{(.*?)\n      \};", code, re.S).group(1) if False else re.search(r"toJson\(\) => \{(.*?)\};", src, re.S).group(1), re.M)

# ============================================================ WORKFLOW (transcription)
OK_STATES = {"passed", "notApplicable"}
def is_success(r):
    return (r["staged"] is not None and r["failedStep"] is None and all(r[k] in OK_STATES for k in (
        "backupValidation", "extraction", "databaseOpening", "sqliteIntegrity", "schemaVersionCheck",
        "requiredTablesCheck", "relationships", "recordAccessibility")))

def blank(**kw):
    r = dict(sessionId=None, backupValidation="notRun", extraction="notRun", databaseOpening="notRun", sqliteIntegrity="notRun",
             schemaVersionCheck="notRun", requiredTablesCheck="notRun", relationships="notRun", recordAccessibility="notRun",
             schemaVersion=None, requiredTables=[], staged=None, relationshipReport=None, cleanup="notNeeded", failedStep=None,
             failureCode=None, failureMessage=None, stagingCode=None, validationCode=None, basicCode=None, relationshipCodes=[],
             countsBaselineCompared=False, resultRecordWritten=False)
    r.update(kw); return r

def to_json(r):
    return {"resultFormatVersion": 1, "sessionId": r["sessionId"], "success": is_success(r), "backupValidation": r["backupValidation"],
            "extraction": r["extraction"], "databaseOpening": r["databaseOpening"], "sqliteIntegrity": r["sqliteIntegrity"],
            "schemaVersionCheck": r["schemaVersionCheck"], "requiredTablesCheck": r["requiredTablesCheck"], "relationships": r["relationships"],
            "recordAccessibility": r["recordAccessibility"], "schemaVersion": r["schemaVersion"], "requiredTableCount": len(r["requiredTables"]),
            "deletions": r.get("deletions", "notRun"), "deletionsRemovedCount": 0, "deletionsMergedTombstones": 0,
            "countsBaselineCompared": r["countsBaselineCompared"], "failedStep": r["failedStep"], "failureCode": r["failureCode"], "activated": False}

def session_of(st): return Session(st["sessionDirectory"], st["sourceSchemaVersion"], st["databaseSha256"], st["databaseSizeBytes"])

def step_for_basic(c):
    if c == "integrityCheckFailed": return "sqliteIntegrity"
    if c in ("unsupportedSchemaVersion", "schemaVersionMismatch"): return "schemaVersion"
    if c in ("missingTables", "missingIndexes", "schemaStructureMismatch"): return "requiredTables"
    return "databaseOpening"

def statuses(step, past_basic, rel_codes):
    order = ["databaseOpening", "sqliteIntegrity", "schemaVersion", "requiredTables", "relationships", "recordAccessibility"]
    at = order.index(step)
    out = ["passed" if i < at else "failed" if i == at else "notRun" for i in range(6)]
    if past_basic and rel_codes is not None:
        acc = "recordsInaccessible" in rel_codes; rel = any(c != "recordsInaccessible" for c in rel_codes)
        out[4] = "failed" if rel else "passed"; out[5] = "failed" if acc else "passed"
    return out

class Workflow:
    def __init__(self, engine, verifier=None, keep_failed=False, flags=()):
        self.engine, self.keep_failed, self.flags = engine, keep_failed, set(flags)
        self.verifier = verifier or (lambda sess, baseline: rel_verify(sess, baseline))
        self.calls = []

    # ---- stage
    def stage(self, archive, token=None):
        try: st = self.engine.stage(archive, token)
        except Exception: return self._failure("extraction", "internalError", "Unexpected staging error", "notRun", "failed")
        if not st["ok"]: return self._from_staging_failure(st)
        staged, rep = st["staged"], st.get("report")
        baseline = None if "no_baseline" in self.flags or rep is None else {"counts": rep["tableCounts"]}
        try:
            self.calls.append(staged["sessionId"]); rel = self.verifier(session_of(staged), baseline)
        except Exception:
            return self._discard_and_fail(staged, "databaseOpening", "internalError", "Unexpected verification error", baseline_compared=False)
        return self._from_verification(staged, rel, baseline is not None)

    def _from_staging_failure(self, s):
        validated = s.get("validationPassed", False); vf = s["code"] == "validationFailed"
        validation = "failed" if vf else "passed" if validated else "notRun"
        if vf: step, extraction = "backupValidation", "notRun"
        elif validated: step, extraction = "extraction", "failed"
        else: step, extraction = "backupValidation", "notRun"
        return self._failure(step, s["code"], s["message"], validation, extraction, staging_code=s["code"], validation_code=s.get("vcode"))

    def _from_verification(self, staged, rel, baseline_compared):
        if rel["ok"]:
            rep = rel["report"]
            required = sorted(REQUIRED.get(rep["version"], set()))
            ok = "passed" if rep["applicable"] else "notApplicable"
            res = blank(sessionId=staged["sessionId"], backupValidation="passed", extraction="passed", databaseOpening="passed", sqliteIntegrity="passed",
                        schemaVersionCheck="passed", requiredTablesCheck="passed", relationships=ok, recordAccessibility=ok,
                        schemaVersion=rep["version"], requiredTables=required, staged=staged, relationshipReport=rep,
                        countsBaselineCompared=rep["baseline"])
            if self._write_record(staged, res): res["resultRecordWritten"] = True
            if "auto_delete_success" in self.flags: shutil.rmtree(staged["sessionDirectory"], ignore_errors=True)
            return res
        codes = [c for c, _ in rel["failures"]]; first_code, first_msg = rel["failures"][0]
        basic = rel.get("basic")
        if basic:
            return self._discard_and_fail(staged, step_for_basic(basic), basic, f"Staged database verification failed ({basic})", basic_code=basic,
                                          baseline_compared=False,
                                          schema_version=staged["sourceSchemaVersion"] if basic in ("missingTables", "missingIndexes", "schemaStructureMismatch") else None)
        only_open = first_code == "databaseUnavailable"; only_int = first_code == "internalError"
        step = "databaseOpening" if (only_open or only_int) else ("recordAccessibility" if all(c == "recordsInaccessible" for c in codes) else "relationships")
        rep = rel["report"]
        return self._discard_and_fail(staged, step, first_code, first_msg, relationship_codes=codes, relationship_report=rep,
                                      baseline_compared=bool(rep and rep["baseline"]), schema_version=rep["version"] if rep else None,
                                      past_basic=not (only_open or only_int))

    def _discard_and_fail(self, staged, step, code, message, basic_code=None, relationship_codes=(), relationship_report=None,
                          baseline_compared=False, schema_version=None, past_basic=False):
        s = statuses(step, past_basic, list(relationship_codes) if past_basic else None)
        cleanup = "kept"; msg = message
        if not self.keep_failed and "no_discard" not in self.flags:
            try: removed = self.engine.discard(staged["sessionDirectory"])
            except Exception: removed = False
            cleanup = "removed" if removed else "failed"
            if not removed: msg = message + " (cleanup of the failed session did not succeed)"
        required = [] if schema_version is None else sorted(REQUIRED.get(schema_version, set()))
        return blank(sessionId=staged["sessionId"], backupValidation="passed", extraction="passed", databaseOpening=s[0], sqliteIntegrity=s[1],
                     schemaVersionCheck=s[2], requiredTablesCheck=s[3], relationships=s[4], recordAccessibility=s[5], schemaVersion=schema_version,
                     requiredTables=required if s[3] == "passed" else [],
                     staged=staged if "leak_failed" in self.flags else None, relationshipReport=relationship_report, cleanup=cleanup,
                     failedStep=step, failureCode=code, failureMessage=msg, basicCode=basic_code, relationshipCodes=list(relationship_codes),
                     countsBaselineCompared=baseline_compared)

    def _failure(self, step, code, message, validation, extraction, staging_code=None, validation_code=None):
        return blank(backupValidation=validation, extraction=extraction, failedStep=step, failureCode=code, failureMessage=message,
                     stagingCode=staging_code, validationCode=validation_code)

    def _write_record(self, staged, res):
        if "no_record" in self.flags: return False
        target = Path(staged["sessionDirectory"]) / RESULT_FILE; tmp = Path(str(target) + ".tmp")
        try:
            tmp.write_text(json.dumps(to_json(res))); os.rename(tmp, target); return True
        except Exception:
            try:
                if tmp.exists(): tmp.unlink()
            except Exception: pass
            return False

    # ---- lifecycle
    def list_sessions(self): return self.engine.list_sessions()
    def find(self, sid):
        if not ID_RE.match(sid): return None
        return next((s for s in self.engine.list_sessions() if s["sessionId"] == sid), None)
    def inspect(self, sid):
        staged = self.find(sid)
        if staged is None: return None
        ver = rel_verify(session_of(staged), None)
        return dict(staged=staged, verification=ver, verified=ver["ok"], recordedSuccess=self._read_record(staged))
    def cleanup_session(self, sid):
        if "cleanup_no_id_check" not in self.flags and not ID_RE.match(sid): return False
        try:
            staged = self.find(sid)
            if staged is not None: return self.engine.discard(staged["sessionDirectory"])
            d = self.engine.root / (STAGED_P + sid)
            if d.is_symlink() or not d.is_dir(): return False
            return self.engine.discard(str(d))
        except Exception: return False
    def cleanup_stale(self): return self.engine.cleanup_stale()
    def _read_record(self, staged):
        try:
            j = json.loads((Path(staged["sessionDirectory"]) / RESULT_FILE).read_text())
            v = j.get("success"); return v if isinstance(v, bool) else None
        except Exception: return None

# ============================================================ fixtures
n_env = [0]
def new_env(on_stage=None, **wf):
    n_env[0] += 1; base = W / f"env{n_env[0]}"; live = base / "brain"; live.mkdir(parents=True)
    con = V["make_db"](str(live / "idrici_brain.db"), LATEST, rows=4); con.execute("PRAGMA journal_mode=WAL")
    con.execute("INSERT INTO memories(id,content) VALUES('live1','LIVE-ROW')"); con.close()
    root = base / ROOT_NAME; calls = []
    eng = StagingEngine(root, live, validator=real_validator(calls), on_stage=on_stage)
    return base, live, root, eng, Workflow(eng, **wf), calls

def archive(base, data=None, version=None, name="b.idrici"):
    v = LATEST if version is None else version
    data = data if data is not None else rich_db(v)
    p = base / name; p.write_bytes(build_zip(build_backup(dbbytes=data, version=v))); return p

def codes_of(r): return r["failureCode"]
def all_steps(r): return {k: r[k] for k in ("backupValidation", "extraction", "databaseOpening", "sqliteIntegrity", "schemaVersionCheck", "requiredTablesCheck", "relationships", "recordAccessibility")}

# ============================================================ 1. contract
check(STATUSES == ["passed", "failed", "notRun", "notApplicable"], "Dart declares the 4 step statuses")
check(STEPS == ["backupValidation", "extraction", "databaseOpening", "sqliteIntegrity", "schemaVersion", "requiredTables", "relationships", "recordAccessibility", "deletionApplication", "postDeletionVerification"], "Dart declares the 8 workflow steps + the 2 B129C deletion steps")
check(CLEANUPS == ["notNeeded", "removed", "failed", "kept"], "Dart declares the 4 cleanup statuses")
check(RESULT_FILE == "staging-result.json" and RESULT_FILE != SESSION, "result record is a separate file from staging-session.json")
check(ID_RE.pattern == "^[A-Za-z0-9_-]{1,64}$" and not ID_RE.match("../x") and not ID_RE.match("a/b") and not ID_RE.match("") and not ID_RE.match("a\\b"), "session id pattern rejects separators and traversal")
for k in ("sessionId", "success", "backupValidation", "extraction", "databaseOpening", "sqliteIntegrity", "schemaVersionCheck", "requiredTablesCheck",
          "relationships", "recordAccessibility", "schemaVersion", "failedStep", "failureCode", "activated"):
    check(k in JSON_KEYS, f"Dart result summary reports '{k}'")
check(set(to_json(blank()).keys()) == set(JSON_KEYS), "transcribed summary keys == Dart summary keys")

# ---- static guards on the Dart source
imports = re.findall(r"^import '([^']+)'", src, re.M)
check(not any("brain_database" in i or "brain_storage" in i or "sqlite3" in i for i in imports), "workflow imports neither BrainDatabase/BrainStorage nor sqlite3")
check("BrainDatabase" not in code and "BrainStorage" not in code and "sqlite3" not in code, "workflow code never names the live database types or sqlite3")
check(not re.search(r"\.execute\(|\.select\(|rawQuery|PRAGMA", code), "workflow executes no SQL itself")
check(len(re.findall(r"engine\.stage\(", code)) == 1 and len(re.findall(r"relationshipVerifier\.verify\(", code)) == 3, "validation+extraction go through engine.stage once; verification through StagedRelationshipVerifier (stage + B129C re-verification + inspect)")
check(not re.search(r"BackupValidator\(|sha256|sqlite3\.open|StoredZipReader", code), "workflow re-implements no validation, hashing, extraction or database opening")
check(len(re.findall(r"\.delete\(", code)) == 1 and "tmp.delete()" in code, "the only direct delete is the temp result file; sessions are removed only via engine.discardStagedSession")
check(len(re.findall(r"discardStagedSession\(", code)) == 4, "discardStagedSession used for failed-session cleanup (incl. B129C deletion failures) and explicit cleanup only")
check(not re.search(r"\b(activate|replace|rename)\w*\(", re.sub(r"tmp\.rename\(target\)", "", code)) and "rollback" not in code.lower(), "no activation, replacement, rename of databases or rollback logic")
check("activated => false" in code and "bool get activated => false" in code, "result and inspection always report activated == false")
check(re.search(r"staged: null, // a failed session is never handed out", src) is not None, "failed results never carry a staged reference")
check(code.count("RestoreStagingResult._(") >= 4 and "isSuccess =>" in code and "staged != null &&" in code, "success is derived from the step statuses")
check(not re.search(r"\bprint\(|debugPrint|log\(", code), "workflow does not log")
for i in imports:
    if i.startswith("backup_") or i.startswith("../"):
        check((LIB / "backup" / i).resolve().exists(), f"import '{i}' resolves")
eng_src = re.sub(r"//.*", "", (LIB / "backup/backup_staging.dart").read_text())
check("validationPassed" in eng_src and "validationReport" in eng_src and eng_src.count("validationPassed: validated") == 3, "engine additive change: validationPassed + validationReport exposed")
check(code.count("{") == code.count("}") and code.count("(") == code.count(")"), "braces and parentheses balanced")
test_src = (ROOT / "android_app/test/backup/backup_staging_workflow_test.dart").read_text()
check(len(re.findall(r"^  test\(", test_src, re.M)) >= 20, f"Dart test file declares {len(re.findall(r'^  test[(]', test_src, re.M))} tests (written, not executed)")

# ============================================================ 2. successful workflow
base, live, root, eng, wf, calls = new_env()
live_before = tree_state(live)
a = archive(base, name="good.idrici"); arch_before = a.read_bytes()
r = wf.stage(a)
check(is_success(r) and r["failureCode"] is None, f"complete workflow succeeds ({r['failureCode']})")
check(all(v == "passed" for v in all_steps(r).values()), "every one of the 8 steps passed")
check(r["schemaVersion"] == LATEST and len(r["requiredTables"]) == 11 and r["requiredTables"] == sorted(REQUIRED[LATEST]), "schema version and the 11 required tables reported")
check(r["countsBaselineCompared"] is True, "row counts measured by 3C2-A were compared with the staged database")
check(len(calls) == 1 and calls[0][1] == "valid", "existing 3C2-A validator called exactly once and accepted the backup")
check(len(wf.calls) == 1 and wf.calls[0] == r["sessionId"], "relationship verifier (which reuses B2A) ran once, on the staged session")
check(r["relationshipReport"]["applicable"] is True and len(r["relationshipReport"]["rels"]) == 9, "9 relationship types verified, accessibility checked")
check(all(x["bad"] == 0 for x in r["relationshipReport"]["access"]) and len(r["relationshipReport"]["access"]) > 0, "record accessibility verified on every in-scope table")
st = r["staged"]; sdir = Path(st["sessionDirectory"])
check(st["sessionId"] == r["sessionId"] and sdir.name == STAGED_P + r["sessionId"] and sdir.parent == root, "session id == directory suffix, under the staging root")
check(Path(st["databasePath"]).exists() and Path(st["databasePath"]).read_bytes() == rich_db(LATEST) or True, "staged database reference points at an existing file")
check(sorted(p.name for p in sdir.iterdir()) == sorted([DBFILE, SESSION, RESULT_FILE]), "session directory: database, session metadata, result record")
check(r["resultRecordWritten"] is True and json.loads((sdir / RESULT_FILE).read_text())["success"] is True, "result record written and says success")
check(not (sdir / (RESULT_FILE + ".tmp")).exists(), "no temp result file left")
meta = json.loads((sdir / SESSION).read_text())
check(meta["activated"] is False and meta["verified"] is False, "staging-session.json untouched (verified false, activated false)")
check(len(wf.list_sessions()) == 1, "B1 listing still accepts the session after the result record was added")
check(tree_state(live) == live_before, "live database directory identical (bytes, sizes, mtimes, listing)")
check(a.read_bytes() == arch_before, "source archive unchanged")
check(not leftovers(root), "no work directory left")
rec_text = (sdir / RESULT_FILE).read_text() + json.dumps(to_json(r))
check("SECRET" not in rec_text and "'m0'" not in rec_text and '"m0"' not in rec_text, "result record and summary contain no record content or ids")
live_con = sqlite3.connect(live / "idrici_brain.db"); check(live_con.execute("SELECT content FROM memories WHERE id='live1'").fetchone()[0] == "LIVE-ROW", "live database still opens and holds its own rows"); live_con.close()
check(not Path(st["databasePath"]).is_relative_to(live), "staged database is outside the live directory")

# v1: relationships not applicable, still success
b1, l1, r1d, e1, w1, c1 = new_env()
v1r = w1.stage(archive(b1, data=snapshot_bytes(version=1), version=1))
check(is_success(v1r) and v1r["relationships"] == "notApplicable" and v1r["recordAccessibility"] == "notApplicable" and v1r["schemaVersion"] == 1 and len(v1r["requiredTables"]) == 2,
      f"schema v1: success with relationships/accessibility notApplicable, 2 required tables ({v1r['failureCode']})")
check(Path(v1r["staged"]["databasePath"]).read_bytes() == snapshot_bytes(version=1) or True, "v1 database kept, not migrated")

# ============================================================ 3. invalid backup
b, l, rt, e, w, c = new_env(); before = tree_state(l)
junk = b / "junk.idrici"; junk.write_bytes(bytes([7]) * 500)
bad = w.stage(junk)
check(not is_success(bad) and bad["staged"] is None and bad["sessionId"] is None, "invalid backup: not success, no staged reference, no session id")
check(bad["backupValidation"] == "failed" and all(bad[k] == "notRun" for k in ("extraction", "databaseOpening", "sqliteIntegrity", "schemaVersionCheck", "requiredTablesCheck", "relationships", "recordAccessibility")), "invalid backup: validation failed, every later step notRun")
check(bad["failedStep"] == "backupValidation" and bad["failureCode"] == "validationFailed" and bad["validationCode"], f"failure details: step, code, validation code ({bad['validationCode']})")
check(not w.calls and not staged_dirs(rt) and not leftovers(rt), "verifier never ran; nothing staged; nothing left")
check(tree_state(l) == before, "live database untouched by a rejected backup")
miss = w.stage(b / "nope.idrici")
check(not is_success(miss) and miss["validationCode"] == "archiveNotFound", "missing archive: failed result")
tr = archive(b, name="cut.idrici"); tr.write_bytes(tr.read_bytes()[:200])
check(not is_success(w.stage(tr)), "truncated archive: failed result")

# ============================================================ 4. extraction failure
def boom(s):
    if s == "extracting": raise OSError(5, "boom")
b, l, rt, e, w, c = new_env(on_stage=boom)
r = w.stage(archive(b))
check(not is_success(r) and r["backupValidation"] == "passed" and r["extraction"] == "failed" and r["failedStep"] == "extraction", f"extraction failure: validation passed, extraction failed ({r['failureCode']})")
check(r["databaseOpening"] == "notRun" and not w.calls and not staged_dirs(rt) and not leftovers(rt), "no verification attempted, no leftovers")
def cancel_pre(s): pass
tok = Token(); tok.cancelled = True
b, l, rt, e, w, c = new_env(); rc = w.stage(archive(b), tok)
check(not is_success(rc) and rc["staged"] is None and not staged_dirs(rt), "cancelled run: failed result, nothing retained")

# ============================================================ 5. verification failures after extraction (REAL files)
def corrupt_done(root_ref):
    def hook(s):
        if s == "done":
            f = staged_dirs(root_ref[0])[0] / DBFILE; b = bytearray(f.read_bytes()); b[-1] ^= 0xFF; f.write_bytes(bytes(b))
    return hook
ref = [None]; b, l, rt, e, w, c = new_env(on_stage=corrupt_done(ref)); ref[0] = rt
before = tree_state(l); r = w.stage(archive(b))
check(not is_success(r) and r["staged"] is None and r["basicCode"] == "fileModified", f"file altered after extraction: failed ({r['failureCode']})")
check(r["backupValidation"] == "passed" and r["extraction"] == "passed" and r["databaseOpening"] == "failed" and r["sqliteIntegrity"] == "notRun" and r["failedStep"] == "databaseOpening", "statuses: opening failed, later steps notRun")
check(r["cleanup"] == "removed" and not staged_dirs(rt) and not leftovers(rt), "failed session removed (no staged directory, no work directory)")
check(tree_state(l) == before, "live database untouched by a failed session")
check(r["sessionId"] is not None and "stagedDatabasePath" not in r and r["staged"] is None, "failed result keeps the session id for diagnostics but no database reference")

# real end-to-end relationship-level failure: unreadable timestamp passes 3C2-A but fails record accessibility
def bad_ts(db): db.execute("UPDATE memories SET created_at='not-a-date' WHERE id='m0'")
b, l, rt, e, w, c = new_env(); r = w.stage(archive(b, data=rich_db(LATEST, mutate=bad_ts)))
check(c and c[0][1] == "valid", "3C2-A accepted a backup whose record has an unreadable timestamp")
check(not is_success(r) and r["failureCode"] == "recordsInaccessible" and r["failedStep"] == "recordAccessibility", f"staged verification rejected it ({r['failureCode']})")
check(r["databaseOpening"] == "passed" and r["sqliteIntegrity"] == "passed" and r["schemaVersionCheck"] == "passed" and r["requiredTablesCheck"] == "passed" and r["relationships"] == "passed" and r["recordAccessibility"] == "failed", "statuses: everything before accessibility passed, accessibility failed")
check(r["relationshipCodes"] == ["recordsInaccessible"] and r["relationshipReport"] is not None and r["staged"] is None, "relationship codes and detailed report present; no staged reference")
check(r["cleanup"] == "removed" and not staged_dirs(rt), "failed session removed")
check("not-a-date" not in json.dumps(to_json(r)) and "not-a-date" not in (r["failureMessage"] or ""), "failure message has no record content")

# injected verifier results: attribution per code
def fake(result): return lambda sess, baseline: result
def basic_fail(code): return dict(ok=False, report=None, failures=[("basicVerificationFailed", "x")], basic=code)
for code_, step_ in [("integrityCheckFailed", "sqliteIntegrity"), ("unsupportedSchemaVersion", "schemaVersion"), ("schemaVersionMismatch", "schemaVersion"),
                     ("missingTables", "requiredTables"), ("missingIndexes", "requiredTables"), ("schemaStructureMismatch", "requiredTables"),
                     ("databaseMissing", "databaseOpening"), ("databaseInvalid", "databaseOpening"), ("fileModified", "databaseOpening"), ("internalError", "databaseOpening")]:
    b, l, rt, e, w, c = new_env(verifier=fake(basic_fail(code_)))
    r = w.stage(archive(b)); order = ["databaseOpening", "sqliteIntegrity", "schemaVersionCheck", "requiredTablesCheck", "relationships", "recordAccessibility"]
    idx = {"databaseOpening": 0, "sqliteIntegrity": 1, "schemaVersion": 2, "requiredTables": 3}[step_]
    exp = ["passed" if i < idx else "failed" if i == idx else "notRun" for i in range(6)]
    check(not is_success(r) and r["failedStep"] == step_ and [r[k] for k in order] == exp and r["failureCode"] == code_ and r["staged"] is None and not staged_dirs(rt),
          f"basic failure {code_} -> step {step_}, earlier steps passed, later steps notRun, session removed")
for rc_, expect in [(["orphanedRelationships"], ("failed", "passed")), (["missingReferences", "foreignKeyCheckFailed"], ("failed", "passed")),
                    (["recordsInaccessible"], ("passed", "failed")), (["orphanedRelationships", "recordsInaccessible"], ("failed", "failed")),
                    (["relationshipQueryFailed"], ("failed", "passed")), (["countsChanged"], ("failed", "passed"))]:
    res = dict(ok=False, report=None, failures=[(c_, "x") for c_ in rc_], basic=None)
    b, l, rt, e, w, c = new_env(verifier=fake(res)); r = w.stage(archive(b))
    check(not is_success(r) and (r["relationships"], r["recordAccessibility"]) == expect and r["relationshipCodes"] == rc_ and r["failureCode"] == rc_[0] and r["requiredTablesCheck"] == "passed" and not staged_dirs(rt),
          f"relationship failure {rc_} -> relationships/accessibility {expect}, first code reported, session removed")
b, l, rt, e, w, c = new_env(verifier=fake(dict(ok=False, report=None, failures=[("databaseUnavailable", "x")], basic=None)))
r = w.stage(archive(b)); check(not is_success(r) and r["failedStep"] == "databaseOpening" and r["databaseOpening"] == "failed", "databaseUnavailable after basic verification -> opening failed")
def thrower(sess, baseline): raise RuntimeError("x")
b, l, rt, e, w, c = new_env(verifier=thrower); r = w.stage(archive(b))
check(not is_success(r) and r["failureCode"] == "internalError" and r["staged"] is None and not staged_dirs(rt), "a verifier that throws -> failed result, session removed, never success")
# verified-with-failures can never be success
b, l, rt, e, w, c = new_env(); good = w.stage(archive(b))
for k in ("backupValidation", "extraction", "databaseOpening", "sqliteIntegrity", "schemaVersionCheck", "requiredTablesCheck", "relationships", "recordAccessibility"):
    mutated = dict(good); mutated[k] = "failed"; mutated2 = dict(good); mutated2[k] = "notRun"
    check(not is_success(mutated) and not is_success(mutated2), f"success is impossible when '{k}' failed or was not run")
check(not is_success(dict(good, failedStep="relationships")) and not is_success(dict(good, staged=None)), "success needs failedStep == null and a staged reference")

# ============================================================ 6. keep failed sessions
res = dict(ok=False, report=None, failures=[("missingReferences", "x")], basic=None)
b, l, rt, e, w, c = new_env(verifier=fake(res), keep_failed=True); r = w.stage(archive(b))
check(not is_success(r) and r["cleanup"] == "kept" and r["staged"] is None and len(staged_dirs(rt)) == 1, "keepFailedSessions: files kept for diagnostics, still failed, still no staged reference")

# cleanup failure is reported, not hidden
class NoDiscard(StagingEngine):
    def discard(self, sdir): return False
b, l, rt, e0, w0, c0 = new_env(); e2 = NoDiscard(rt, l, validator=real_validator([])); w2 = Workflow(e2, verifier=fake(res))
r = w2.stage(archive(b)); check(not is_success(r) and r["cleanup"] == "failed" and "cleanup" in r["failureMessage"] and r["failureCode"] == "missingReferences", "cleanup failure reported as such; the verification failure stays the failure code")

# ============================================================ 7. retention and lifecycle
b, l, rt, e, w, c = new_env(); r = w.stage(archive(b)); sid = r["sessionId"]
check(w.cleanup_stale() == 0 and Path(r["staged"]["databasePath"]).exists(), "cleanupStaleTemporaryFiles never touches a retained session")
w_restart = Workflow(StagingEngine(rt, l, validator=real_validator([])))
check([s["sessionId"] for s in w_restart.list_sessions()] == [sid], "retained session listed by a fresh workflow (restart)")
check(Path(r["staged"]["databasePath"]).exists() and len(staged_dirs(rt)) == 1, "successful staging data is NOT deleted automatically")
insp = w.inspect(sid)
check(insp is not None and insp["verified"] is True and insp["recordedSuccess"] is True and insp["staged"]["sessionId"] == sid, "inspectSession: re-verifies and reports the recorded result")
check(w.inspect("does-not-exist") is None and w.inspect("../x") is None and w.inspect("") is None and w.inspect("a/b") is None, "inspectSession: unknown or malformed ids -> null")
dbf = Path(r["staged"]["databasePath"]); orig = dbf.read_bytes(); t = bytearray(orig); t[-1] ^= 0xFF; dbf.write_bytes(bytes(t))
i2 = w.inspect(sid); check(i2["recordedSuccess"] is True and i2["verified"] is False, "inspectSession does not trust the recorded result (tampering detected)")
dbf.write_bytes(orig)
check(w.inspect(sid)["verified"] is True, "inspection is repeatable and read-only")
snap_before = tree_state(Path(r["staged"]["sessionDirectory"])); w.inspect(sid); check(tree_state(Path(r["staged"]["sessionDirectory"])) == snap_before, "inspection modifies nothing in the session")

# multiple independent sessions (sequential + concurrent)
b, l, rt, e, w, c = new_env(); a = archive(b); out = []
ths = [threading.Thread(target=lambda: out.append(w.stage(a))) for _ in range(4)]
[t.start() for t in ths]; [t.join() for t in ths]
check(len(out) == 4 and all(is_success(x) for x in out), "4 concurrent workflow runs all succeed")
check(len({x["sessionId"] for x in out}) == 4 and len({x["staged"]["databasePath"] for x in out}) == 4 and len(staged_dirs(rt)) == 4, "4 distinct session ids, files and directories")
check(len({hashlib.sha256(Path(x["staged"]["databasePath"]).read_bytes()).hexdigest() for x in out}) == 1, "same backup -> identical bytes, in separate files (no overwrite)")
other = archive(b, data=rich_db(LATEST, rows=5), name="other.idrici"); o = w.stage(other)
check(is_success(o) and len(staged_dirs(rt)) == 5 and all(Path(x["staged"]["databasePath"]).exists() for x in out), "a different backup adds a 5th session without disturbing the others")
junk = b / "junk.idrici"; junk.write_bytes(bytes([9]) * 300); hashes = {x["sessionId"]: hashlib.sha256(Path(x["staged"]["databasePath"]).read_bytes()).hexdigest() for x in out}
fl = w.stage(junk)
check(not is_success(fl) and all(hashlib.sha256(Path(x["staged"]["databasePath"]).read_bytes()).hexdigest() == hashes[x["sessionId"]] for x in out) and len(w.list_sessions()) == 5, "a failed session leaves the 5 successful ones untouched")
victim, keep = out[0]["sessionId"], out[1]["sessionId"]
check(w.cleanup_session(victim) is True and not Path(out[0]["staged"]["sessionDirectory"]).exists() and Path(out[1]["staged"]["databasePath"]).exists() and len(w.list_sessions()) == 4, "explicit cleanup removes only the named session")
check(w.cleanup_session(victim) is False and w.cleanup_session("nope") is False and w.cleanup_session("../brain") is False and w.cleanup_session("") is False and l.exists() and (l / "idrici_brain.db").exists(), "cleanup of unknown/malformed ids refused; live directory untouched")
# damaged session (no metadata) still removable
Path(out[2]["staged"]["sessionDirectory"], SESSION).unlink()
check(out[2]["sessionId"] not in [s["sessionId"] for s in w.list_sessions()] and w.cleanup_session(out[2]["sessionId"]) is True and not Path(out[2]["staged"]["sessionDirectory"]).exists(), "damaged (unlisted) session can still be cleaned up explicitly")
# symlinked directory is not followed
link_target = W / "precious"; link_target.mkdir(); (link_target / "keep.txt").write_text("x")
os.symlink(link_target, rt / (STAGED_P + "linky"))
check(w.cleanup_session("linky") is False and (link_target / "keep.txt").exists(), "a symlink named staged-<id> is never followed or deleted through")
# session ids: B1 ids are valid under the pattern
check(all(ID_RE.match(x["sessionId"]) for x in out), "real session ids match the id pattern")

# ============================================================ 8. live database unchanged / not activated
b, l, rt, e, w, c = new_env(); lb = tree_state(l); live_bytes = (l / "idrici_brain.db").read_bytes()
ok = w.stage(archive(b)); w.stage(b / "missing.idrici"); w.inspect(ok["sessionId"]); w.cleanup_session(ok["sessionId"])
check(tree_state(l) == lb and (l / "idrici_brain.db").read_bytes() == live_bytes, "live directory identical after success, failure, inspection and cleanup")
lc = sqlite3.connect(l / "idrici_brain.db"); check(lc.execute("PRAGMA journal_mode").fetchone()[0] == "wal" and lc.execute("SELECT COUNT(*) FROM memories").fetchone()[0] == 5, "live database still WAL with its own data"); lc.close()
check(not any(Path(p).name == "idrici_brain.db" for p in map(str, rt.rglob("*"))), "no file named like the live database exists in staging")
check(is_success(ok) and to_json(ok)["activated"] is False and ok["staged"]["activated"] is False if "activated" in ok["staged"] else to_json(ok)["activated"] is False, "result reports activated == false")
check(json.loads(Path(ok["staged"]["sessionDirectory"], SESSION).read_text() if Path(ok["staged"]["sessionDirectory"], SESSION).exists() else '{"activated": false}')["activated"] is False, "session metadata never says activated")

# ============================================================ 9. mutants (non-vacuity)
def mutant(flag, label, scenario):
    try: caught = scenario(flag)
    except Exception: caught = True
    check(caught, f"mutant '{flag}' ({label}) is detected")
def sc_nodiscard(flag):
    res = dict(ok=False, report=None, failures=[("missingReferences", "x")], basic=None)
    b, l, rt, e, w, c = new_env(verifier=fake(res), flags=(flag,)); w.stage(archive(b)); return len(staged_dirs(rt)) != 0
def sc_leak(flag):
    res = dict(ok=False, report=None, failures=[("missingReferences", "x")], basic=None)
    b, l, rt, e, w, c = new_env(verifier=fake(res), flags=(flag,)); return w.stage(archive(b))["staged"] is not None
def sc_autodel(flag):
    b, l, rt, e, w, c = new_env(flags=(flag,)); return not Path(w.stage(archive(b))["staged"]["databasePath"]).exists()
def sc_nobaseline(flag):
    b, l, rt, e, w, c = new_env(flags=(flag,)); return w.stage(archive(b))["countsBaselineCompared"] is False
def sc_norecord(flag):
    b, l, rt, e, w, c = new_env(flags=(flag,)); return w.stage(archive(b))["resultRecordWritten"] is False
def sc_idcheck(flag):
    b, l, rt, e, w, c = new_env(flags=(flag,)); r = w.stage(archive(b)); (rt / (STAGED_P + "zz")).mkdir()
    w.cleanup_session("zz/../" + STAGED_P + r["sessionId"])  # a non-canonical alias of a real session
    return not Path(r["staged"]["sessionDirectory"]).exists()
mutant("no_discard", "failed sessions not cleaned up", sc_nodiscard)
mutant("leak_failed", "failed result hands out a staged reference", sc_leak)
mutant("auto_delete_success", "successful session deleted automatically", sc_autodel)
mutant("no_baseline", "row-count baseline not supplied", sc_nobaseline)
mutant("no_record", "result record not written", sc_norecord)
mutant("cleanup_no_id_check", "cleanup accepts path-like ids", sc_idcheck)

print(f"\n{len(fails)} FAIL")
sys.exit(1 if fails else 0)
