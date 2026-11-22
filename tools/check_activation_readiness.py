#!/usr/bin/env python3
"""Part 3C3-B2-1 — verification of the ACTIVATION READINESS model (validation + serialization).

What this is:
  * Constants / enum names / JSON keys / regexes are EXTRACTED from
    android_app/lib/backup/backup_activation_readiness.dart (and the reused constants from their files).
  * `problem`, `create`, `from_json`, `from_text` below are TRANSCRIPTIONS of that Dart file
    (same checks, same order, same codes).
What this is NOT: it does not compile or run the Dart code (no Dart/Flutter SDK available).
The model is pure (no I/O): this tool touches no database and no file apart from reading Dart sources.
Usage: python3 tools/check_activation_readiness.py
"""
import json, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib/backup"
fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond: fails.append(msg)

src = (LIB / "backup_activation_readiness.dart").read_text()
code = "\n".join(l for l in src.splitlines() if not l.strip().startswith("//"))
snap = (LIB / "backup_live_snapshot.dart").read_text()
stg = (LIB / "backup_staging.dart").read_text()
val = (LIB / "backup_validator.dart").read_text()
rt = (LIB / "backup_restore_transaction.dart").read_text()

# ---------------------------------------------------------------- 1. extraction
VERSION = int(re.search(r"kActivationReadinessFormatVersion = (\d+);", code).group(1))
MAXB = eval(re.search(r"kMaxActivationReadinessBytes = ([\d* ]+);", code).group(1))
def enum(name): return [c.strip() for c in re.sub(r"///[^\n]*", "", re.search(r"enum %s \{(.*?)\n\}" % name, code, re.S).group(1)).replace("\n", " ").split(",") if c.strip()]
VER = enum("ActivationVerificationStatus"); STAT = enum("ActivationReadinessStatus")
REASON = enum("ActivationRejectionReason"); PROB = enum("ActivationReadinessProblem")
KEYS = set(re.findall(r"^\s+'(\w+)',$", re.search(r"static const Set<String> _keys = \{(.*?)\};", code, re.S).group(1), re.M))
TOJSON = set(re.findall(r"^\s+'(\w+)':", re.search(r"Map<String, Object\?> toJson\(\) => \{(.*?)\n      \};", code, re.S).group(1), re.M))
ID_PAT = re.compile(re.search(r"_kIdPattern = RegExp\(r'([^']+)'\)", snap).group(1))
SHA = re.compile(re.search(r"_kReadinessSha256 = RegExp\(r'([^']+)'\)", code).group(1))
SNAP_NAME = re.search(r"kLiveSnapshotFileName = '([^']+)'", snap).group(1)
STAGED_NAME = re.search(r"kStagedDatabaseFileName = '([^']+)'", stg).group(1)
LATEST = int(re.search(r"brainMigrations\.last\.version", val) and max(int(x) for x in re.findall(r"version: (\d+)", (ROOT / "android_app/lib/brain/brain_migrations.dart").read_text())))
SUPPORTED_TABLE = {int(k) for k in re.findall(r"^\s+(\d+): \{", re.search(r"kRequiredTablesBySchemaVersion = \{(.*)\n\};", val, re.S).group(1), re.M)}

check(VER == ["notVerified", "verified", "failed"], "verification enum: notVerified, verified, failed")
check(STAT == ["ready", "rejected"], "readiness enum: ready, rejected")
check(REASON == ["transactionInvalid", "activeDatabaseUnavailable", "stagedDatabaseUnavailable", "snapshotNotVerified", "snapshotVerificationFailed",
                 "stagedNotVerified", "stagedVerificationFailed", "unsupportedSchemaVersion", "fingerprintMismatch"], "9 rejection reasons, as documented")
check(PROB == ["malformed", "unsupportedVersion", "invalidTransactionId", "invalidSessionId", "invalidReference", "invalidSchemaVersion", "invalidFingerprint",
               "invalidStatus", "inconsistentVerification", "invalidReadiness", "invalidRejection", "restoreRecordMismatch"], "12 problem codes, as documented")
check(VERSION == 1 and MAXB == 16384, "constants: format version 1, max 16 KiB")
check(len(KEYS) == 14 and KEYS == TOJSON, f"14 serialized keys; toJson writes exactly the parse keys: {sorted(KEYS)}")
check(SNAP_NAME == "live-snapshot.sqlite" and STAGED_NAME == "brain-staged.sqlite", "reused fixed file names extracted from A1 / 3C2-B1")
check(SUPPORTED_TABLE == {1, 2} and LATEST == 2, "supported schema versions come from the validator: {1, 2}, latest 2")
def supported(v): return 1 <= v <= LATEST and v in SUPPORTED_TABLE

# static guards: pure model, reuse, scope
check("dart:io" not in code and "File(" not in code and "Directory(" not in code, "model has no dart:io, File or Directory")
check(not re.search(r"\b(writeAsString|writeAsBytes|rename|delete|copy|createTemp|sqlite|execute|close|openRead)\s*\(", code), "no write/rename/delete/copy/SQL/close call")
check("BrainDatabase" not in code and "BrainStorage" not in code and "RestorePreflight" not in code and "LiveDatabaseSnapshotEngine" not in code and "StagingWorkflow" not in code, "no database, storage, preflight, snapshot engine or staging workflow reference")
check(not re.search(r"\b(activate|rollback|restore|replace|inspect|verify)\w*\s*\(", code.replace("matchesRestoreRecord(", "")), "no method that activates, restores, replaces, inspects or verifies (a Dart `switch` expression is not a method)")
check(not re.search(r"\bprint\(|debugPrint|log\(", code), "no logging")
check("import 'backup_live_snapshot.dart'\n    show isValidRestoreIdentifier, kLiveSnapshotFileName;" in code, "reuses isValidRestoreIdentifier and kLiveSnapshotFileName (A1)")
check("show kStagedDatabaseFileName;" in code and "show isSupportedSchemaVersion;" in code, "reuses kStagedDatabaseFileName (3C2-B1) and isSupportedSchemaVersion (3C2-A)")
check("show RestoreTransactionRecord;" in code, "restore record type reused (read only)")
rt_keys = re.findall(r"^\s+'(\w+)',$", re.search(r"static const Set<String> _keys = \{(.*?)\};", rt, re.S).group(1), re.M)
check(len(rt_keys) == 16 and "kTransactionRecordFormatVersion = 1;" in rt and "'activated': false" in rt, "restore-transaction.json format untouched: 16 keys, version 1, activated:false")
check("RestoreVerificationStatus { notVerified, verified }" in rt, "A2 RestoreVerificationStatus unchanged (no 'failed'); new enum justified")

# ---------------------------------------------------------------- 2. transcription
def is_name(s): return bool(s) and len(s) <= 255 and s not in (".", "..") and "/" not in s and "\\" not in s and "\x00" not in s
def is_int(x): return isinstance(x, int) and not isinstance(x, bool)
def problem(r):
    if not ID_PAT.search(r["transactionId"]) or ID_PAT.search(r["transactionId"]).group(0) != r["transactionId"]: return "invalidTransactionId"
    if not ID_PAT.fullmatch(r["stagingSessionId"]): return "invalidSessionId"
    a, s, sn = r["activeDatabaseFileName"], r["stagedDatabaseFileName"], r["snapshotFileName"]
    if (not is_name(a) or s != STAGED_NAME or sn != SNAP_NAME or a == s or a == sn): return "invalidReference"
    if r["activeSchemaVersion"] < 1 or r["stagedSchemaVersion"] < 1: return "invalidSchemaVersion"
    if not SHA.fullmatch(r["snapshotSha256"]) or not SHA.fullmatch(r["stagedDatabaseSha256"]): return "invalidFingerprint"
    reason = r["rejectionReason"]
    sup = supported(r["activeSchemaVersion"]) and supported(r["stagedSchemaVersion"])
    allv = r["snapshotVerification"] == "verified" and r["stagedVerification"] == "verified"
    if r["readinessStatus"] == "ready":
        if reason is not None: return "invalidReadiness"
        if not allv or not sup: return "invalidReadiness"
        return None
    if reason is None: return "invalidRejection"
    ok = {"snapshotNotVerified": r["snapshotVerification"] == "notVerified", "snapshotVerificationFailed": r["snapshotVerification"] == "failed",
          "stagedNotVerified": r["stagedVerification"] == "notVerified", "stagedVerificationFailed": r["stagedVerification"] == "failed",
          "unsupportedSchemaVersion": not sup}.get(reason, True)
    return None if ok else "inconsistentVerification"

S1, S2 = "a" * 64, "b" * 64
def model(**kw):
    m = dict(transactionId="txn_1-A", stagingSessionId="session-1", activeDatabaseFileName="idrici_brain.db", stagedDatabaseFileName=STAGED_NAME,
             snapshotFileName=SNAP_NAME, snapshotSha256=S1, activeSchemaVersion=2, stagedSchemaVersion=2, stagedDatabaseSha256=S2,
             snapshotVerification="verified", stagedVerification="verified", readinessStatus="ready", rejectionReason=None)
    m.update(kw); return m
def create(**kw):  # Dart create(): fixed staged / snapshot names
    m = model(**kw); m["stagedDatabaseFileName"] = STAGED_NAME; m["snapshotFileName"] = SNAP_NAME
    p = problem(m); return (m, None) if p is None else (None, p)
def to_json(m): return {k: m[k] for k in KEYS if k != "readinessFormatVersion"} | {"readinessFormatVersion": VERSION}
def parse_name(enm, n): return n if isinstance(n, str) and n in enm else None
def from_json(j):
    try:
        if not isinstance(j, dict): return None, "malformed"
        v = j.get("readinessFormatVersion")
        if not is_int(v): return None, "malformed"
        if v != VERSION: return None, "unsupportedVersion"
        if len(j) != len(KEYS) or not all(k in KEYS for k in j): return None, "malformed"
        for k in ("transactionId", "stagingSessionId", "activeDatabaseFileName", "stagedDatabaseFileName", "snapshotFileName", "snapshotSha256",
                  "stagedDatabaseSha256", "snapshotVerification", "stagedVerification", "readinessStatus"):
            if not isinstance(j[k], str): return None, "malformed"
        if not is_int(j["activeSchemaVersion"]) or not is_int(j["stagedSchemaVersion"]): return None, "malformed"
        rr = j["rejectionReason"]
        if rr is not None and not isinstance(rr, str): return None, "malformed"
        sv, tv, st = parse_name(VER, j["snapshotVerification"]), parse_name(VER, j["stagedVerification"]), parse_name(STAT, j["readinessStatus"])
        reason = None if rr is None else parse_name(REASON, rr)
        if sv is None or tv is None or st is None or (rr is not None and reason is None): return None, "invalidStatus"
        m = {k: j[k] for k in KEYS if k != "readinessFormatVersion"}
        p = problem(m); return (m, None) if p is None else (None, p)
    except Exception: return None, "malformed"
def from_text(t):
    try:
        if len(t.encode("utf-8")) > MAXB: return None, "malformed"
        return from_json(json.loads(t))
    except Exception: return None, "malformed"

# ---------------------------------------------------------------- 3. valid model
m, p = create(); check(p is None and m["readinessStatus"] == "ready", "valid ready model accepted")
check(all(k in m for k in KEYS - {"readinessFormatVersion"}), "all 13 model fields present (+ format version on the wire)")
m2, p2 = create(readinessStatus="rejected", stagedVerification="failed", rejectionReason="stagedVerificationFailed")
check(p2 is None, "valid rejected model (staged verification failed) accepted")
for v1, v2 in [(1, 1), (1, 2), (2, 1), (2, 2)]:
    check(create(activeSchemaVersion=v1, stagedSchemaVersion=v2)[1] is None, f"ready with supported schema versions active={v1} staged={v2}")

# ---------------------------------------------------------------- 4. identifiers / references
bad_ids = ["", "a/b", "..", "a b", "x" * 65, "é", "a\\b", "a.b", "../x", "a\x00b"]
for i in bad_ids:
    check(create(transactionId=i)[1] == "invalidTransactionId", f"invalid transaction id {i!r}")
    check(create(stagingSessionId=i)[1] == "invalidSessionId", f"invalid session id {i!r}")
check(create(transactionId="x" * 64)[1] is None and create(transactionId="x")[1] is None, "boundary ids (1 and 64 chars) accepted")
for nme in ["", ".", "..", "a/b.db", "a\\b.db", "a\x00b", "x" * 256, STAGED_NAME, SNAP_NAME]:
    check(create(activeDatabaseFileName=nme)[1] == "invalidReference", f"invalid active reference {nme!r}")
check(create(activeDatabaseFileName="x" * 255)[1] is None, "255-char file name accepted")
mm = model(stagedDatabaseFileName="other.sqlite"); check(problem(mm) == "invalidReference", "staged reference must be the fixed staged name")
mm = model(snapshotFileName="other.sqlite"); check(problem(mm) == "invalidReference", "snapshot reference must be the fixed snapshot name")
for v in [0, -1, -100]:
    check(create(activeSchemaVersion=v)[1] == "invalidSchemaVersion" and create(stagedSchemaVersion=v)[1] == "invalidSchemaVersion", f"schema version {v} not a valid representation")
for bad in ["", "A" * 64, "a" * 63, "a" * 65, "g" * 64, " " + "a" * 63]:
    check(create(stagedDatabaseSha256=bad)[1] == "invalidFingerprint", f"invalid staged fingerprint {bad[:10]!r}/{len(bad)}")
    check(create(snapshotSha256=bad)[1] == "invalidFingerprint", f"invalid snapshot digest {bad[:10]!r}/{len(bad)}")
check(create(transactionId="..", stagingSessionId="..", activeDatabaseFileName="", activeSchemaVersion=0, stagedDatabaseSha256="")[1] == "invalidTransactionId", "first problem wins (order: ids first)")

# ---------------------------------------------------------------- 5. status combinations
for sv in VER:
    for tv in VER:
        got = create(snapshotVerification=sv, stagedVerification=tv)[1]
        want = None if (sv == "verified" and tv == "verified") else "invalidReadiness"
        check(got == want, f"ready with snapshot={sv} staged={tv} -> {want}")
for r in REASON:
    check(create(rejectionReason=r)[1] == "invalidReadiness", f"ready with a rejection reason {r} refused")
for v in [3, 4, 99]:
    check(create(stagedSchemaVersion=v)[1] == "invalidReadiness" and create(activeSchemaVersion=v)[1] == "invalidReadiness", f"ready with unsupported schema version {v} refused")
check(create(readinessStatus="rejected")[1] == "invalidRejection", "rejected without a reason refused")
# every (reason, snapshot, staged, schema) combination for rejected: reason must agree
n_ok = n_bad = 0
for r in REASON:
    for sv in VER:
        for tv in VER:
            for sch in (2, 99):
                got = create(readinessStatus="rejected", rejectionReason=r, snapshotVerification=sv, stagedVerification=tv, stagedSchemaVersion=sch)[1]
                want = {"snapshotNotVerified": sv == "notVerified", "snapshotVerificationFailed": sv == "failed", "stagedNotVerified": tv == "notVerified",
                        "stagedVerificationFailed": tv == "failed", "unsupportedSchemaVersion": sch == 99}.get(r, True)
                if (got is None) == want: n_ok += 1
                else: n_bad += 1; print("  mismatch", r, sv, tv, sch, got)
check(n_bad == 0, f"all {n_ok} rejected combinations (9 reasons x 3 x 3 x 2 schemas) behave per the rules")
check(create(readinessStatus="rejected", rejectionReason="snapshotNotVerified", snapshotVerification="verified")[1] == "inconsistentVerification", "reason says snapshot not verified but it is verified -> inconsistent")
check(create(readinessStatus="rejected", rejectionReason="stagedVerificationFailed", stagedVerification="verified")[1] == "inconsistentVerification", "reason says staged failed but it is verified -> inconsistent")
check(create(readinessStatus="rejected", rejectionReason="snapshotNotVerified", snapshotVerification="failed")[1] == "inconsistentVerification", "notVerified reason with a failed status -> inconsistent")
check(create(readinessStatus="rejected", rejectionReason="unsupportedSchemaVersion")[1] == "inconsistentVerification", "unsupported-schema reason with supported versions -> inconsistent")

# ---------------------------------------------------------------- 6. serialization
j = to_json(m); check(set(j) == KEYS and j["readinessFormatVersion"] == 1, "serialization writes exactly the 14 keys, version 1")
check(j["rejectionReason"] is None and j["readinessStatus"] == "ready" and j["snapshotVerification"] == "verified", "ready model: null reason, enum names as strings")
j2 = to_json(m2); check(j2["readinessStatus"] == "rejected" and j2["rejectionReason"] == "stagedVerificationFailed" and j2["stagedVerification"] == "failed", "rejected model serializes its reason and verification names")
txt = json.dumps(j, separators=(",", ":"))
check("\\" not in txt and "/" not in txt, "serialized form contains no path separator")
check(len(txt.encode()) < MAXB // 8, f"serialized size is small ({len(txt.encode())} bytes)")

# ---------------------------------------------------------------- 7. deserialization
r, p = from_text(txt); check(p is None and r == m, "valid text deserializes to an equal model")
base = to_json(m)
for k in base:
    jj = dict(base); del jj[k]
    r, p = from_json(jj); check(r is None and p is not None, f"missing field {k} refused ({p})")
check(from_json({**base, "extra": 1})[1] == "malformed", "extra key refused")
for k, v in {"transactionId": 5, "stagingSessionId": None, "activeDatabaseFileName": True, "snapshotSha256": 1, "activeSchemaVersion": "2", "stagedSchemaVersion": 2.0,
             "stagedDatabaseSha256": [], "snapshotVerification": 1, "stagedVerification": {}, "readinessStatus": None, "rejectionReason": 3, "readinessFormatVersion": "1",
             "stagedDatabaseFileName": 1, "snapshotFileName": None}.items():
    check(from_json({**base, k: v})[1] == "malformed", f"wrong type for {k}: {v!r}")
check(from_json({**base, "activeSchemaVersion": True})[1] == "malformed" and from_json({**base, "readinessFormatVersion": True})[1] == "malformed", "booleans are not integers")
for k in ("snapshotVerification", "stagedVerification", "readinessStatus"):
    for bad in ["", "Ready", "READY", "unknown", " verified", "verified "]:
        check(from_json({**base, k: bad})[1] == "invalidStatus", f"unknown {k} name {bad!r}")
check(from_json({**base, "rejectionReason": "bogus"})[1] == "invalidStatus", "unknown rejection reason name")
check(from_json({**base, "rejectionReason": ""})[1] == "invalidStatus", "empty rejection reason name")
check(from_json({**base, "stagedVerification": "failed"})[1] == "invalidReadiness", "forged: ready + staged failed refused")
check(from_json({**base, "snapshotVerification": "notVerified"})[1] == "invalidReadiness", "forged: ready + snapshot notVerified refused")
check(from_json({**base, "rejectionReason": "transactionInvalid"})[1] == "invalidReadiness", "forged: ready + reason refused")
check(from_json({**base, "readinessStatus": "rejected"})[1] == "invalidRejection", "forged: rejected without reason refused")
check(from_json({**base, "stagedDatabaseFileName": "other.sqlite"})[1] == "invalidReference", "forged staged reference refused")
check(from_json({**base, "stagedSchemaVersion": 99})[1] == "invalidReadiness", "forged: ready + unsupported schema version refused")
check(from_json({**base, "stagedDatabaseSha256": "zz"})[1] == "invalidFingerprint", "forged fingerprint refused")
for v in [0, 2, 99, -1]:
    check(from_json({"readinessFormatVersion": v})[1] == "unsupportedVersion" and from_json({**base, "readinessFormatVersion": v})[1] == "unsupportedVersion", f"format version {v} refused as unsupported before key checks")
for t in ["", "null", "[]", "42", '"text"', "{", "{}", '{"readinessFormatVersion":1}', "not json", '[{"readinessFormatVersion":1}]', "\x00", "true", "{'a':1}"]:
    r, p = from_text(t); check(r is None and p == "malformed", f"malformed text {t!r} refused")
check(from_json(None)[1] == "malformed" and from_json("x")[1] == "malformed" and from_json(5)[1] == "malformed" and from_json([])[1] == "malformed", "non-object roots refused")
big = json.dumps({**base, "transactionId": "a" * (MAXB + 1)}); check(from_text(big)[1] == "malformed", "oversized text refused without parsing")
check(from_text(json.dumps(base, indent=2))[1] is None, "pretty-printed valid JSON accepted")

# ---------------------------------------------------------------- 8. round trip
rt_cases = [create()] + [create(readinessStatus="rejected", rejectionReason=r, snapshotVerification=sv, stagedVerification=tv, stagedSchemaVersion=sch)
            for r, sv, tv, sch in [("transactionInvalid", "verified", "verified", 2), ("activeDatabaseUnavailable", "notVerified", "notVerified", 2),
            ("stagedDatabaseUnavailable", "verified", "notVerified", 2), ("fingerprintMismatch", "verified", "verified", 2),
            ("snapshotNotVerified", "notVerified", "verified", 2), ("snapshotVerificationFailed", "failed", "verified", 2),
            ("stagedNotVerified", "verified", "notVerified", 2), ("stagedVerificationFailed", "verified", "failed", 2),
            ("unsupportedSchemaVersion", "verified", "verified", 99)]]
for mm_, pp in rt_cases:
    check(pp is None, f"round-trip case valid: {mm_['readinessStatus']}/{mm_['rejectionReason']}")
    t = json.dumps(to_json(mm_)); r2, p2_ = from_text(t)
    check(p2_ is None and r2 == mm_ and json.dumps(to_json(r2)) == t, f"round trip identical: {mm_['readinessStatus']}/{mm_['rejectionReason']}")

# ---------------------------------------------------------------- 9. relation to the restore record (A2 field names)
rec_fields = set(re.findall(r"^\s+required this\.(\w+),$", rt[rt.index("class RestoreTransactionRecord"):rt.index("final String transactionId;")], re.M))
for f in ("transactionId", "stagingSessionId", "activeDatabaseFileName", "activeDatabaseSchemaVersion", "snapshotFileName", "snapshotSha256", "stagedDatabaseSha256", "stagedSchemaVersion"):
    check(f in rec_fields, f"RestoreTransactionRecord really has the field {f} used by matchesRestoreRecord")
mr = re.search(r"bool matchesRestoreRecord\(.*?;\n", code, re.S).group(0)
check(all(x in mr for x in ("record.problem == null", "activeSchemaVersion", "stagedSchemaVersion", "snapshotSha256", "stagedDatabaseSha256", "stagingSessionId")), "matchesRestoreRecord compares the shared metadata")

# ---------------------------------------------------------------- 10. mutants (non-vacuity): each weakened rule must be caught
def caught(name, mutated, scenario):
    global problem
    orig = problem; problem = mutated
    try: res = scenario()
    finally: problem = orig
    check(res, f"mutant caught: {name}")
def mutant_ready_ignores_failed(r):
    if r["readinessStatus"] == "ready" and r["rejectionReason"] is None and r["snapshotVerification"] == "failed": return None
    return orig_problem(r)
def mutant_no_reason_check(r):
    if r["readinessStatus"] == "rejected" and r["rejectionReason"] is not None and ID_PAT.fullmatch(r["transactionId"]) and r["rejectionReason"].endswith(("Failed", "Verified")) : return None
    return orig_problem(r)
def mutant_ready_with_reason(r):
    if r["readinessStatus"] == "ready" and r["rejectionReason"] is not None and r["snapshotVerification"] == "verified" and r["stagedVerification"] == "verified": return None
    return orig_problem(r)
def mutant_unsupported_ok(r):
    if r["readinessStatus"] == "ready" and r["stagedSchemaVersion"] == 99: return None
    return orig_problem(r)
def mutant_rejected_no_reason(r):
    if r["readinessStatus"] == "rejected" and r["rejectionReason"] is None: return None
    return orig_problem(r)
orig_problem = problem
caught("ready accepted with a failed snapshot", mutant_ready_ignores_failed, lambda: problem(model(snapshotVerification="failed")) is None)
caught("reason/verification agreement not checked", mutant_no_reason_check, lambda: problem(model(readinessStatus="rejected", rejectionReason="snapshotVerificationFailed")) is None)
caught("ready accepted with a rejection reason", mutant_ready_with_reason, lambda: problem(model(rejectionReason="fingerprintMismatch")) is None)
caught("ready accepted with an unsupported schema version", mutant_unsupported_ok, lambda: problem(model(stagedSchemaVersion=99)) is None)
caught("rejected accepted without a reason", mutant_rejected_no_reason, lambda: problem(model(readinessStatus="rejected")) is None)
# the scenarios above would be refused by the real rules:
check(problem(model(snapshotVerification="failed")) is not None and problem(model(readinessStatus="rejected", rejectionReason="snapshotVerificationFailed")) is not None, "unmutated rules refuse the mutant scenarios")

print(f"\n{'ALL PASS' if not fails else str(len(fails)) + ' FAIL'}")
sys.exit(1 if fails else 0)
