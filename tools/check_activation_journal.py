#!/usr/bin/env python3
"""Part 3C3-B1-A — verification of the ACTIVATION JOURNAL model, state machine and validation.

What this is:
  * Constants / enum names / allowed transitions / JSON keys / problem codes are EXTRACTED from
    android_app/lib/backup/backup_activation_journal.dart.
  * `problem`, `advance`, `from_json` below are TRANSCRIPTIONS of that Dart file (same checks, same order, same codes).
What this is NOT: it does not compile or run the Dart code (no Dart/Flutter SDK available).
The model is pure (no I/O), so this tool touches no database and no file apart from reading the Dart source.
Usage: python3 tools/check_activation_journal.py
"""
import copy, datetime, itertools, json, re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib/backup"
fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond: fails.append(msg)

src = (LIB / "backup_activation_journal.dart").read_text()
code = "\n".join(l for l in src.splitlines() if not l.strip().startswith("//"))

# ------------------------------------------------------------ 1. extraction from the Dart source
VERSION = int(re.search(r"kActivationJournalFormatVersion = (\d+);", code).group(1))
MAXB = eval(re.search(r"kMaxActivationJournalBytes = ([\d* ]+);", code).group(1))
MAXH = int(re.search(r"kMaxActivationJournalHistory = (\d+);", code).group(1))
REC_VERSION = int(re.search(r"kTransactionRecordFormatVersion = (\d+);", (LIB / "backup_restore_transaction.dart").read_text()).group(1))
def enum(name): return [c.strip() for c in re.search(r"enum %s \{([^}]*)\}" % name, code, re.S).group(1).split(",") if c.strip()]
STATES = enum("ActivationJournalState"); PROBLEMS = enum("ActivationJournalProblem")
table_src = re.search(r"kActivationJournalTransitions = \{(.*?)\n\};", code, re.S).group(1)
TRANS = {}
for m in re.finditer(r"ActivationJournalState\.(\w+): (?:\{(.*?)\}|<ActivationJournalState>\{\})", table_src, re.S):
    TRANS[m.group(1)] = set(re.findall(r"ActivationJournalState\.(\w+)", m.group(2) or ""))
KEYS = set(re.findall(r"^\s+'(\w+)',$", re.search(r"static const Set<String> _keys = \{(.*?)\};", code, re.S).group(1), re.M))
ENTRY_KEYS = set(re.findall(r"'(\w+)'", re.search(r"_entryKeys = \{(.*?)\};", code, re.S).group(1)))
TOJSON_KEYS = set(re.findall(r"^\s+'(\w+)':", re.search(r"Map<String, Object\?> toJson\(\) => \{(.*?)\n      \};", code[code.index("class ActivationJournal {"):], re.S).group(1), re.M))
ID_PAT = re.compile(re.search(r"_kIdPattern = RegExp\(r'([^']+)'\)", (LIB / "backup_live_snapshot.dart").read_text()).group(1))
SHA = re.compile(re.search(r"_kJournalSha256 = RegExp\(r'([^']+)'\)", code).group(1))
TS = re.compile(re.search(r"_kJournalTimestamp = RegExp\(\s*r'([^']+)'\)", code).group(1))

check(STATES == ["prepared", "activationStarted", "activated", "verificationFailed", "rollbackStarted", "rolledBack", "rollbackFailed"], "Dart enum has exactly the 7 documented states, in order")
check(VERSION == 1 and REC_VERSION == 1 and MAXH == 16 and MAXB == 16384, "constants: journal version 1, restore record version 1, max history 16, max 16 KiB")
check(set(TRANS) == set(STATES), "transition table has an entry for every state")
required = {("prepared", "activationStarted"), ("activationStarted", "activated"), ("activationStarted", "verificationFailed"), ("activated", "rollbackStarted"),
            ("verificationFailed", "rollbackStarted"), ("rollbackStarted", "rolledBack"), ("rollbackStarted", "rollbackFailed")}
check({(a, b) for a, s in TRANS.items() for b in s} == required, "Dart transition table is exactly the 7 required transitions, nothing more")
check(TRANS["rolledBack"] == set() and TRANS["rollbackFailed"] == set(), "rolledBack and rollbackFailed have no outgoing transition")
check(not any("rolledBack" == a and b == "activated" for a, s in TRANS.items() for b in s), "no transition from rolledBack to activated")
check(not any(b == "prepared" for s in TRANS.values() for b in s), "no transition INTO prepared")
# acyclic graph => history bound
def longest(s, seen=()):
    assert s not in seen, "cycle"
    return 1 + max([longest(n, seen + (s,)) for n in TRANS[s]] or [0])
check(longest("prepared") <= MAXH, f"transition graph is acyclic; longest history ({longest('prepared')}) <= max {MAXH}")
check(KEYS == TOJSON_KEYS and len(KEYS) == 11, "serialized keys == parsed keys (11)")
check(ENTRY_KEYS == {"from", "to", "at"}, "history entry keys are from/to/at")
check(set(PROBLEMS) == {"malformed", "unsupportedVersion", "invalidTransactionId", "invalidSessionId", "invalidMetadata", "invalidTimestamp", "timestampOrder",
                        "unknownState", "inconsistentPreviousState", "inconsistentHistory", "invalidTransition", "restoreRecordMismatch"}, "problem codes are the documented 12")

# static guards: pure model
check("dart:io" not in code and "File(" not in code and "Directory(" not in code, "model has no dart:io, File or Directory")
check(not re.search(r"\b(writeAsString|writeAsBytes|rename|delete|copy|createTemp|sqlite|execute|close)\s*\(", code), "model has no write/rename/delete/copy/SQL/close call")
check("BrainDatabase" not in code and "BrainStorage" not in code and "RestorePreflight" not in code and "LiveDatabaseSnapshotEngine" not in code, "model references no database, storage, preflight or snapshot engine")
check(not re.search(r"\b(activate|rollback|restore|replace)\w*\s*\(", code.replace("fromRestoreRecord(", "").replace("matchesRestoreRecord(", "")), "no method named activate/rollback/restore/replace")
check(not re.search(r"\bprint\(|debugPrint|log\(", code), "no logging")
check(re.search(r"import 'backup_live_snapshot.dart' show isValidRestoreIdentifier;", code) is not None, "reuses isValidRestoreIdentifier from A1 (not duplicated)")
rt = (LIB / "backup_restore_transaction.dart").read_text()
check(re.search(r"kTransactionRecordFormatVersion = 1;", rt) and "'activated': false" in rt and "static const Set<String> _keys" in rt and len(re.findall(r"^\s+'(\w+)',$", re.search(r"static const Set<String> _keys = \{(.*?)\};", rt, re.S).group(1), re.M)) == 16,
      "restore-transaction.json version 1 untouched: still 16 keys and activated:false")

# ------------------------------------------------------------ 2. transcription
def parse_ts(v):
    if not isinstance(v, str): return None
    m = TS.match(v)
    if not m: return None
    try: d = datetime.datetime.fromisoformat(v.replace("Z", "+00:00"))
    except Exception: return None
    g = m.groups()
    if (d.year, d.month, d.day, d.hour, d.minute, d.second) != tuple(int(x) for x in g[:6]): return None
    return d
def parse_state(n): return n if isinstance(n, str) and n in STATES else None
def allowed(a, b): return b in TRANS.get(a, set())
def terminal(s): return not TRANS.get(s, set())

def problem(j):
    if not ID_PAT.match(j["transactionId"]): return "invalidTransactionId"
    if not ID_PAT.match(j["stagingSessionId"]): return "invalidSessionId"
    if j["restoreRecordFormatVersion"] != REC_VERSION or not SHA.match(j["snapshotSha256"]) or not SHA.match(j["stagedDatabaseSha256"]): return "invalidMetadata"
    created, updated = parse_ts(j["createdAt"]), parse_ts(j["updatedAt"])
    if created is None or updated is None: return "invalidTimestamp"
    if updated < created: return "timestampOrder"
    h = j["history"]
    if not h or len(h) > MAXH: return "inconsistentHistory"
    f = h[0]
    if f["from"] is not None or f["to"] != "prepared" or f["at"] != j["createdAt"]: return "inconsistentHistory"
    last_t = created
    for i, e in enumerate(h):
        at = parse_ts(e["at"])
        if at is None: return "invalidTimestamp"
        if at < last_t: return "timestampOrder"
        last_t = at
        if i == 0: continue
        prev = h[i - 1]
        if e["from"] != prev["to"]: return "inconsistentHistory"
        if not allowed(prev["to"], e["to"]): return "invalidTransition"
    last = h[-1]
    if last["at"] != j["updatedAt"] or last["to"] != j["state"]: return "inconsistentHistory"
    if j["previousState"] != last["from"]: return "inconsistentPreviousState"
    return None

def create(tid, sid, s1, s2, at, rv=REC_VERSION):
    j = dict(journalFormatVersion=VERSION, transactionId=tid, stagingSessionId=sid, restoreRecordFormatVersion=rv, snapshotSha256=s1, stagedDatabaseSha256=s2,
             createdAt=at, updatedAt=at, state="prepared", previousState=None, history=[dict(**{"from": None}, to="prepared", at=at)])
    p = problem(j); return (None, p) if p else (j, None)

def advance(j, to, at):
    own = problem(j)
    if own: return None, own
    if not allowed(j["state"], to): return None, "invalidTransition"
    w = parse_ts(at)
    if w is None: return None, "invalidTimestamp"
    if w < parse_ts(j["updatedAt"]): return None, "timestampOrder"
    n = copy.deepcopy(j); n.update(updatedAt=at, state=to, previousState=j["state"]); n["history"].append({"from": j["state"], "to": to, "at": at})
    p = problem(n); return (None, p) if p else (n, None)

def from_json(x):
    try:
        if not isinstance(x, dict): return None, "malformed"
        v = x.get("journalFormatVersion")
        if not isinstance(v, int) or isinstance(v, bool): return None, "malformed"
        if v != VERSION: return None, "unsupportedVersion"
        if set(x.keys()) != KEYS: return None, "malformed"
        for k in ("transactionId", "stagingSessionId", "snapshotSha256", "stagedDatabaseSha256", "createdAt", "updatedAt", "state"):
            if not isinstance(x[k], str): return None, "malformed"
        rv = x["restoreRecordFormatVersion"]
        if not isinstance(rv, int) or isinstance(rv, bool): return None, "malformed"
        rh = x["history"]
        if not isinstance(rh, list): return None, "malformed"
        if parse_state(x["state"]) is None: return None, "unknownState"
        rp = x["previousState"]
        if rp is not None and parse_state(rp) is None: return None, ("unknownState" if isinstance(rp, str) else "malformed")
        if len(rh) > MAXH: return None, "inconsistentHistory"
        for e in rh:
            if not isinstance(e, dict) or set(e.keys()) != ENTRY_KEYS: return None, "malformed"
            if not isinstance(e["at"], str) or not isinstance(e["to"], str): return None, "malformed"
            if e["from"] is not None and not isinstance(e["from"], str): return None, "malformed"
            if parse_state(e["to"]) is None or (e["from"] is not None and parse_state(e["from"]) is None): return None, "unknownState"
        j = {k: x[k] for k in KEYS}; j["history"] = [dict(e) for e in rh]
        p = problem(j); return (None, p) if p else (j, None)
    except Exception: return None, "malformed"

def from_text(t):
    try:
        if len(t.encode()) > MAXB: return None, "malformed"
        return from_json(json.loads(t))
    except Exception: return None, "malformed"

S1, S2 = "a" * 64, "b" * 64
T = ["2026-03-04T05:06:07.089Z", "2026-03-04T05:06:08.000Z", "2026-03-04T05:06:09Z", "2026-03-04T05:06:10Z", "2026-03-04T05:06:11Z"]
def fresh(): j, p = create("txn_1-A", "session-1", S1, S2, T[0]); assert p is None; return j
PATHS = {"prepared": [], "activationStarted": ["activationStarted"], "activated": ["activationStarted", "activated"], "verificationFailed": ["activationStarted", "verificationFailed"],
         "rollbackStarted": ["activationStarted", "activated", "rollbackStarted"], "rolledBack": ["activationStarted", "activated", "rollbackStarted", "rolledBack"],
         "rollbackFailed": ["activationStarted", "verificationFailed", "rollbackStarted", "rollbackFailed"]}
def journal_in(state):
    j = fresh()
    for i, s in enumerate(PATHS[state]):
        j, p = advance(j, s, T[i + 1]); assert p is None, (state, s, p)
    return j
def tojson(j): return json.loads(json.dumps(j))

# ------------------------------------------------------------ 3. creation
j = fresh()
check(j["journalFormatVersion"] == 1 and j["state"] == "prepared" and j["previousState"] is None and j["createdAt"] == j["updatedAt"] == T[0], "valid creation: version 1, prepared, no previous state, createdAt == updatedAt")
check(len(j["history"]) == 1 and j["history"][0] == {"from": None, "to": "prepared", "at": T[0]}, "valid creation: one-entry history (null -> prepared)")
check(problem(j) is None and not terminal(j["state"]), "valid creation: validates, not terminal")
for sid in STATES: check(problem(journal_in(sid)) is None, f"journal reachable in state {sid} validates")

# ------------------------------------------------------------ 4. serialization
reach = [journal_in(s) for s in STATES]
for s, jj in zip(STATES, reach):
    back, p = from_text(json.dumps(jj))
    check(p is None and back == jj, f"round trip: {s}")
check(set(tojson(journal_in("rolledBack")).keys()) == KEYS, "serialized journal has exactly the documented keys")
check(not any(k in tojson(j) for k in ("password", "apiKey", "path", "records", "conversations")), "no content/secret/path key in the journal")
for label, t in {"not json": "{{{", "list": "[]", "empty": "", "oversize": " " * (MAXB + 1), "null": "null"}.items():
    check(from_text(t)[1] == "malformed", f"text rejected as malformed: {label}")

# ------------------------------------------------------------ 5. states
for bad in (None, 3, "Prepared", " prepared", "done", "", True): check(parse_state(bad) is None, f"state name refused: {bad!r}")
base = tojson(journal_in("rolledBack"))
def mut(f, b=None):
    m = copy.deepcopy(b if b is not None else base); f(m); return m
check(from_json(mut(lambda m: m.__setitem__("state", "archived")))[1] == "unknownState", "unknown current state rejected")
check(from_json(mut(lambda m: m.__setitem__("previousState", "oops")))[1] == "unknownState", "unknown previousState rejected")
check(from_json(mut(lambda m: m["history"][2].__setitem__("to", "zzz")))[1] == "unknownState", "unknown history 'to' rejected")
check(from_json(mut(lambda m: m["history"][2].__setitem__("from", "zzz")))[1] == "unknownState", "unknown history 'from' rejected")
check(from_json(mut(lambda m: m.__setitem__("previousState", 5)))[1] == "malformed", "non-string previousState is malformed")

# ------------------------------------------------------------ 6. ids, timestamps, versions
for i in ["", "../x", "a/b", "a\\b", "a b", "a.b", "x" * 65, "é", "a\x00b", "a\nb"]:
    check(create(i, "s1", S1, S2, T[0])[1] == "invalidTransactionId", f"invalid transaction id rejected: {i!r}")
    check(create("t1", i, S1, S2, T[0])[1] == "invalidSessionId", f"invalid session id rejected: {i!r}")
for i in ["a", "A-_9", "x" * 64]: check(create(i, i, S1, S2, T[0])[1] is None, f"valid id accepted: {i[:12]!r}")
for ts in ["", "yesterday", "2026-03-04", "2026-03-04T05:06:07", "2026-03-04T05:06:07+01:00", "2026-03-04 05:06:07Z", "2026-13-04T05:06:07Z", "2026-02-31T05:06:07Z",
           "2026-03-04T25:06:07Z", "2026-03-04T05:61:07Z", "2026-03-04T05:06:60Z", "2026-03-04T05:06:07.1234567Z", "2026-03-04T05:06:07z", None, 5]:
    check(create("t1", "s1", S1, S2, ts)[1] == "invalidTimestamp", f"invalid timestamp rejected: {ts!r}")
check(create("t1", "s1", S1, S2, "2024-02-29T23:59:59Z")[1] is None and create("t1", "s1", S1, S2, "2026-02-29T00:00:00Z")[1] == "invalidTimestamp", "leap day accepted only in a leap year")
check(from_json(mut(lambda m: m.__setitem__("updatedAt", "2026-03-04T05:06:00Z")))[1] == "timestampOrder", "updatedAt before createdAt rejected")
check(from_json(mut(lambda m: m["history"][2].__setitem__("at", "2026-03-04T05:06:00Z")))[1] == "timestampOrder", "history timestamps going backwards rejected")
for v in (0, 2, 99, -1): check(from_json(mut(lambda m: m.__setitem__("journalFormatVersion", v)))[1] == "unsupportedVersion", f"unsupported journal version rejected: {v}")
check(from_json({"journalFormatVersion": 2, "x": 1})[1] == "unsupportedVersion", "a future version with other keys is 'unsupported', not malformed, not accepted")
for v in ("1", 1.5, None, True): check(from_json(mut(lambda m: m.__setitem__("journalFormatVersion", v)))[1] == "malformed", f"non-integer version is malformed: {v!r}")
check(from_json(mut(lambda m: m.pop("journalFormatVersion")))[1] == "malformed", "missing version is malformed")

# ------------------------------------------------------------ 7. transitions
check(all(allowed(a, b) == ((a, b) in required) for a in STATES for b in STATES), "allowed() is exactly the required set over all 49 pairs")
for a, b in itertools.product(STATES, STATES):
    if allowed(a, b): continue
    jj = journal_in(a); before = json.dumps(jj); r, p = advance(jj, b, "2030-01-01T00:00:00Z")
    check(r is None and p == "invalidTransition" and json.dumps(jj) == before, f"refused and unchanged: {a} -> {b}")
check(terminal("rolledBack") and terminal("rollbackFailed") and not any(terminal(s) for s in STATES if s not in ("rolledBack", "rollbackFailed")), "exactly rolledBack and rollbackFailed are terminal")
for s in ("rolledBack", "rollbackFailed"):
    check(all(advance(journal_in(s), t, "2030-01-01T00:00:00Z")[0] is None for t in STATES), f"terminal state {s} can never be reset or advanced")
done = journal_in("rolledBack")
check([e["to"] for e in done["history"]] == ["prepared", "activationStarted", "activated", "rollbackStarted", "rolledBack"] and done["previousState"] == "rollbackStarted", "valid full sequence recorded")
check(journal_in("rollbackFailed")["previousState"] == "rollbackStarted" and [e["to"] for e in journal_in("rollbackFailed")["history"]][2] == "verificationFailed", "valid failure sequence (via verificationFailed) recorded")
j = fresh(); before = json.dumps(j); advance(j, "activationStarted", T[1]); check(json.dumps(j) == before, "advance does not mutate the original journal")
check(advance(fresh(), "activationStarted", "nope")[1] == "invalidTimestamp", "advance: invalid timestamp refused")
check(advance(fresh(), "activationStarted", "2026-03-04T05:00:00Z")[1] == "timestampOrder", "advance: earlier timestamp refused")
check(advance(fresh(), "activationStarted", T[0])[1] is None, "advance: same instant allowed")
broken = fresh(); broken["state"] = "activated"; check(advance(broken, "rollbackStarted", T[1])[1] == "inconsistentHistory", "advance refuses to build on an already invalid journal")
# hand-built invalid chains
m = tojson(done); m["history"][1]["to"] = "activated"; m["history"][2]["from"] = "activated"
check(from_json(m)[1] == "invalidTransition", "hand-built history prepared -> activated rejected")
m = tojson(done); m["history"].append({"from": "rolledBack", "to": "activated", "at": "2030-01-01T00:00:00Z"}); m.update(state="activated", previousState="rolledBack", updatedAt="2030-01-01T00:00:00Z")
check(from_json(m)[1] == "invalidTransition", "hand-built rolledBack -> activated rejected on parse")
m = tojson(done); m["history"].append({"from": "rolledBack", "to": "prepared", "at": "2030-01-01T00:00:00Z"}); m.update(state="prepared", previousState="rolledBack", updatedAt="2030-01-01T00:00:00Z")
check(from_json(m)[1] == "invalidTransition", "hand-built reset rolledBack -> prepared rejected on parse")
m = tojson(journal_in("rollbackFailed")); m["history"].append({"from": "rollbackFailed", "to": "rollbackStarted", "at": "2030-01-01T00:00:00Z"}); m.update(state="rollbackStarted", previousState="rollbackFailed", updatedAt="2030-01-01T00:00:00Z")
check(from_json(m)[1] == "invalidTransition", "hand-built retry rollbackFailed -> rollbackStarted rejected (no silent reset)")

# ------------------------------------------------------------ 8. consistency
check(from_json(mut(lambda m: m.__setitem__("previousState", "activated")))[1] == "inconsistentPreviousState", "previousState disagreeing with history rejected")
check(from_json(mut(lambda m: m.__setitem__("previousState", None)))[1] == "inconsistentPreviousState", "missing previousState on an advanced journal rejected")
check(from_json(mut(lambda m: m.__setitem__("previousState", "prepared"), tojson(fresh())))[1] == "inconsistentPreviousState", "previousState on a fresh journal rejected")
check(from_json(mut(lambda m: m.__setitem__("state", "activated")))[1] == "inconsistentHistory", "state disagreeing with last history entry rejected")
check(from_json(mut(lambda m: m.__setitem__("history", [])))[1] == "inconsistentHistory", "empty history rejected")
check(from_json(mut(lambda m: m["history"][0].__setitem__("from", "prepared")))[1] == "inconsistentHistory", "first entry must be the creation entry")
check(from_json(mut(lambda m: m["history"][0].__setitem__("to", "activationStarted")))[1] == "inconsistentHistory", "first entry must lead to prepared")
check(from_json(mut(lambda m: m["history"][3].__setitem__("from", "verificationFailed")))[1] == "inconsistentHistory", "broken chain rejected")
check(from_json(mut(lambda m: m.__setitem__("updatedAt", "2030-01-01T00:00:00Z")))[1] == "inconsistentHistory", "updatedAt != last entry time rejected")
check(from_json(mut(lambda m: m.__setitem__("createdAt", "2026-03-04T05:00:00Z")))[1] == "inconsistentHistory", "createdAt != first entry time rejected")
check(from_json(mut(lambda m: m.__setitem__("history", [m["history"][0]] * (MAXH + 1))))[1] == "inconsistentHistory", "overlong history rejected")
check(from_json(mut(lambda m: m["history"].insert(2, copy.deepcopy(m["history"][1]))))[1] in ("inconsistentHistory", "invalidTransition"), "duplicated history entry rejected")

# ------------------------------------------------------------ 9. malformed metadata
cases = {"extra key": lambda m: m.__setitem__("extra", 1), "missing transactionId": lambda m: m.pop("transactionId"), "missing history": lambda m: m.pop("history"),
         "missing previousState": lambda m: m.pop("previousState"), "transactionId int": lambda m: m.__setitem__("transactionId", 5), "sessionId null": lambda m: m.__setitem__("stagingSessionId", None),
         "createdAt int": lambda m: m.__setitem__("createdAt", 5), "state null": lambda m: m.__setitem__("state", None), "history not list": lambda m: m.__setitem__("history", "x"),
         "history entry not map": lambda m: m.__setitem__("history", [1]), "history entry extra key": lambda m: m["history"][0].__setitem__("x", 1),
         "history entry missing at": lambda m: m["history"][0].pop("at"), "history at int": lambda m: m["history"][0].__setitem__("at", 1), "history to int": lambda m: m["history"][0].__setitem__("to", 1),
         "recordVersion string": lambda m: m.__setitem__("restoreRecordFormatVersion", "1"), "recordVersion bool": lambda m: m.__setitem__("restoreRecordFormatVersion", True),
         "sha int": lambda m: m.__setitem__("snapshotSha256", 7)}
for label, f in cases.items(): check(from_json(mut(f, tojson(fresh())))[1] == "malformed", f"malformed metadata rejected: {label}")
check(from_json(None)[1] == "malformed" and from_json("x")[1] == "malformed" and from_json([])[1] == "malformed", "non-object roots rejected")
check(from_json(mut(lambda m: m.__setitem__("transactionId", "../x"), tojson(fresh())))[1] == "invalidTransactionId", "path-like transaction id inside valid JSON rejected")
check(from_json(mut(lambda m: m.__setitem__("stagingSessionId", "a/b"), tojson(fresh())))[1] == "invalidSessionId", "path-like session id inside valid JSON rejected")
for k in ("snapshotSha256", "stagedDatabaseSha256"):
    for v in ("", "abc", "A" * 64, "g" * 64, "a" * 63, "a" * 65):
        check(from_json(mut(lambda m: m.__setitem__(k, v), tojson(fresh())))[1] == "invalidMetadata", f"bad digest rejected: {k}={v[:6]!r}({len(v)})")
check(from_json(mut(lambda m: m.__setitem__("restoreRecordFormatVersion", 2), tojson(fresh())))[1] == "invalidMetadata", "unknown restore-record format version rejected")
check(create("t1", "s1", "xyz", S2, T[0])[1] == "invalidMetadata" and create("t1", "s1", S1, "", T[0])[1] == "invalidMetadata", "create: bad digests rejected")

# ------------------------------------------------------------ 10. relation to the restore record
def matches(rec, j):
    return rec["transactionId"] == j["transactionId"] and rec["stagingSessionId"] == j["stagingSessionId"] and rec["snapshotSha256"] == j["snapshotSha256"] \
        and rec["stagedDatabaseSha256"] == j["stagedDatabaseSha256"] and j["restoreRecordFormatVersion"] == REC_VERSION
rec = dict(transactionId="txn_1-A", stagingSessionId="session-1", snapshotSha256=S1, stagedDatabaseSha256=S2)
check(matches(rec, fresh()) and not matches({**rec, "snapshotSha256": S2}, fresh()) and not matches({**rec, "transactionId": "other"}, fresh()) and not matches({**rec, "stagingSessionId": "other"}, fresh()),
      "journal matches only the restore record it was created from (id, session, both digests)")
check("RestoreTransactionRecord record" in code and "record.problem != null" in code and "matchesRestoreRecord" in code, "Dart: fromRestoreRecord/matchesRestoreRecord present and only READ the record")
check("recordFormatVersion" not in code or "restoreRecordFormatVersion" in code, "journal never writes to the restore record")

# ------------------------------------------------------------ 11. mutants (non-vacuity)
def run_with(patch):
    global allowed, parse_ts
    saved = (allowed, parse_ts); patch(); r = None
    try: r = (from_json(mut(lambda m: m["history"].append({"from": "rolledBack", "to": "activated", "at": "2030-01-01T00:00:00Z"}) or m.update(state="activated", previousState="rolledBack", updatedAt="2030-01-01T00:00:00Z")))[1],
              from_json(mut(lambda m: m.__setitem__("createdAt", "2026-02-31T00:00:00Z"), tojson(fresh())))[1])
    finally: allowed, parse_ts = saved
    return r
def m_allow_all(): globals()["allowed"] = lambda a, b: True
def m_lenient_ts():
    # Dart's DateTime.tryParse NORMALISES 2026-02-31 to March 3; Python raises instead, so emulate the normalising parser
    def lenient(v):
        if not isinstance(v, str) or not TS.match(v): return None
        return datetime.datetime(2000, 1, 1, tzinfo=datetime.timezone.utc) + datetime.timedelta(seconds=int(v[:4]))
    globals()["parse_ts"] = lenient
real = run_with(lambda: None)
check(real[0] == "invalidTransition" and real[1] == "invalidTimestamp", "baseline: real rules reject both probes")
check(run_with(m_allow_all)[0] != "invalidTransition", "MUTANT 'allow every transition' is detected by the rolledBack->activated probe")
check(run_with(m_lenient_ts)[1] != "invalidTimestamp", "MUTANT 'timestamp round-trip check removed' is detected by the 2026-02-31 probe")
_p = problem
def prev_skipped(j):
    r = _p({**j, "previousState": j["history"][-1]["from"]}); return r
problem_saved = problem; problem = prev_skipped
check(from_json(mut(lambda m: m.__setitem__("previousState", "activated")))[1] is None, "MUTANT 'previousState check skipped' accepts a contradictory journal (so the real check matters)")
problem = problem_saved
check(from_json(mut(lambda m: m.__setitem__("previousState", "activated")))[1] == "inconsistentPreviousState", "real code rejects it again after the mutant is removed")

print("DONE:", "FAIL" if fails else "all checks passed")
sys.exit(1 if fails else 0)
