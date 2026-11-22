#!/usr/bin/env python3
"""Replay the experience learning engine (B80) with REAL SQLite.

What this checks, and what it does NOT:
  * The schema comes from android_app/lib/brain/brain_migrations.dart (v2,
    unchanged: this part adds no table), the SQL from experience_sql.dart and
    knowledge_sql.dart (extracted verbatim).
  * `Engine` is a Python transcription of
    android_app/lib/brain/experience_learning.dart (record -> complete ->
    extractLessons -> findSimilar -> briefing) on top of thin transcriptions
    of the two repositories' create/update/read. It proves the data flow,
    relations (task/project, knowledge origin), sources, idempotence and the
    "nothing invented" rules against the real constraints. It does NOT run
    the Dart code (no Dart SDK here): compile errors or Dart-only bugs cannot
    be detected. The last block is a static guard on the Dart source.

Usage: python tools/check_experience_learning.py
"""
import json, re, sqlite3, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib/brain"


def load_sql(name):
    t = (LIB / name).read_text(encoding="utf-8")
    return {m.group(1): m.group(2)
            for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", t, re.S)}


EX, KN = load_sql("experience_sql.dart"), load_sql("knowledge_sql.dart")
mig_text = (LIB / "brain_migrations.dart").read_text(encoding="utf-8")
MIGRATIONS = []
for m in re.finditer(
    r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],",
    mig_text, re.S,
):
    MIGRATIONS.append((int(m.group(1)), m.group(2), re.findall(r"r'''(.*?)'''", m.group(3), re.S)))

fails = []


def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond:
        fails.append(msg)


def raises(fn, exc=Exception):
    try:
        fn()
    except exc:
        return True
    return False


db = sqlite3.connect(":memory:", isolation_level=None)
db.row_factory = sqlite3.Row
db.execute("PRAGMA foreign_keys = ON")
for v, desc, stmts in MIGRATIONS:
    for s in stmts:
        db.execute(s)
    db.execute(f"PRAGMA user_version = {v}")
tables_before = sorted(r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'"))
check(len(MIGRATIONS) == 2 and "version: 3" not in mig_text, "schema unchanged (still v2, no new migration)")

# ------------------------------------------------------------ constants (mirror)
MAX_STEPS, MAX_ACTION, MAX_NOTE, MAX_LESSONS = 20, 120, 160, 10
BLANK = re.compile(r"\s+")


class LearningError(Exception):
    pass


_n = [0]
_t = [0]


def new_id():
    _n[0] += 1
    return f"id{_n[0]:04d}"


def now():
    _t[0] += 1
    return f"2026-11-21T10:00:{_t[0] % 60:02d}.{_t[0]:03d}Z"


def clean(v, field, mx, required=True):
    v = BLANK.sub(" ", v).strip()
    if not v:
        if not required:
            return ""
        raise LearningError(f"{field} empty")
    if len(v) > mx:
        raise LearningError(f"{field} too long")
    return v


def shorten(v, mx):
    return v if len(v) <= mx else v[: mx - 1] + "\u2026"


# ---- repositories (thin transcriptions) -------------------------------------
def exp_row(i):
    r = db.execute(EX["selectById"], (i,)).fetchone()
    if r is None:
        raise LearningError(f"experience {i} not found")
    d = dict(r)
    d["metadata"] = json.loads(d["metadata"])
    return d


def exp_create(title, content, type_, source, status, project_id, task_id, metadata):
    if project_id and not db.execute(EX["projectExists"], (project_id,)).fetchone():
        raise LearningError("project missing")
    if task_id:
        t = db.execute(EX["taskProject"], (task_id,)).fetchone()
        if t is None:
            raise LearningError("task missing")
        if project_id and t[0] != project_id:
            raise LearningError("task belongs to another project")
    i = new_id()
    ts = now()
    db.execute(EX["insert"], (i, project_id, task_id, title, content, "", type_, source, status, ts, ts,
                              json.dumps(metadata, ensure_ascii=False)))
    return exp_row(i)


def exp_update(i, outcome=None, status=None, metadata=None, expected_updated_at=None):
    cur = exp_row(i)
    if expected_updated_at is not None and expected_updated_at != cur["updated_at"]:
        raise LearningError("conflict")
    sets, args = [], []
    for frag, val in ((EX["setOutcome"], outcome), (EX["setStatus"], status),
                      (EX["setMetadata"], None if metadata is None else json.dumps(metadata, ensure_ascii=False))):
        if val is not None:
            sets.append(frag)
            args.append(val)
    sets.append(EX["setUpdatedAt"])
    args.append(now())
    db.execute(f"UPDATE experiences SET {', '.join(sets)} WHERE id = ?", (*args, i))
    return exp_row(i)


def kn_row(i):
    r = db.execute(KN["selectById"], (i,)).fetchone()
    if r is None:
        return None
    d = dict(r)
    d["metadata"] = json.loads(d["metadata"])
    return d


def kn_create_return_existing(title, content, type_, source, metadata):
    dup = db.execute(KN["findDuplicate"], (title, content, "")).fetchone()
    if dup:
        return kn_row(dup[0])
    i = new_id()
    ts = now()
    db.execute(KN["insert"], (i, title, content, type_, source, "active", ts, ts,
                              json.dumps(metadata, ensure_ascii=False)))
    return kn_row(i)


def exp_search(query, limit):
    terms = query.split(" ")
    clauses = " AND ".join([EX["whereTermLike"]] * len(terms))
    args = []
    for t in terms:
        p = "%" + t.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
        args += [p, p, p]
    rows = db.execute(f"{EX['listPrefix']} WHERE {clauses} {EX['orderUpdatedDesc']} LIMIT ?", (*args, limit)).fetchall()
    return [dict(r) for r in rows]


# ---- engine (transcription of experience_learning.dart) ----------------------
def render_content(goal, steps):
    b = f"Goal: {goal}\nSteps:"
    for i, s in enumerate(steps):
        b += f"\n{i + 1}. [{s['result']}] {s['action']}"
        if s["note"]:
            b += f" - {s['note']}"
    return shorten(b, 4000)


def record(goal, steps, title=None, task_id=None, project_id=None, source_ref=None):
    goal = clean(goal, "goal", 300)
    if not steps or len(steps) > MAX_STEPS:
        raise LearningError("steps")
    cs = [{"action": clean(s["action"], "action", MAX_ACTION), "result": s.get("result", "success"),
           "note": clean(s.get("note", ""), "note", MAX_NOTE, False)} for s in steps]
    learning = {"goal": goal, "steps": cs, "completed": False, "recordedAt": now()}
    if source_ref:
        learning["sourceRef"] = clean(source_ref, "sourceRef", 120)
    return exp_create(shorten(goal, 120) if not title else clean(title, "title", 120),
                      render_content(goal, cs), "task_run", "system", "proposed",
                      project_id, task_id, {"learning": learning})


def learning_of(exp):
    if not isinstance(exp["metadata"].get("learning"), dict):
        raise LearningError("not recorded by the learning engine")
    return dict(exp["metadata"]["learning"])


def complete(eid, outcome, summary="", worked=(), failed=(), verified=False):
    if verified and outcome != "success":
        raise LearningError("verified needs success")
    exp = exp_row(eid)
    lg = learning_of(exp)
    if lg.get("completed") is True:
        raise LearningError("already completed")
    steps = lg["steps"]
    summary = clean(summary, "summary", 400, False)
    widx = [i for i, s in enumerate(steps) if s["result"] == "success"]
    fidx = [i for i, s in enumerate(steps) if s["result"] == "failure"]
    text = (f"{outcome}: {summary}" if summary else
            f"{outcome} ({len(widx)} worked, {len(fidx)} failed of {len(steps)} steps)")
    lg.update({"completed": True, "outcome": outcome, "workedSteps": widx, "failedSteps": fidx,
               "completedAt": now()})
    ew = [clean(x, "worked", 160, False) for x in worked if x.strip()]
    ef = [clean(x, "failed", 160, False) for x in failed if x.strip()]
    if ew:
        lg["extraWorked"] = ew
    if ef:
        lg["extraFailed"] = ef
    status = "failed" if outcome == "failure" else ("verified" if verified else exp["status"])
    return exp_update(eid, outcome=shorten(text, 1000), status=status,
                      metadata={**exp["metadata"], "learning": lg}, expected_updated_at=exp["updated_at"])


def extract_lessons(eid, lessons=()):
    exp = exp_row(eid)
    lg = learning_of(exp)
    if lg.get("completed") is not True:
        raise LearningError("complete first")
    goal, outcome = lg["goal"], lg.get("outcome", "")
    cands = {}
    for l in lessons:
        l = clean(l, "lessons", 160, False)
        if l:
            cands.setdefault(l, "general")
    for s in lg["steps"]:
        if not s["note"]:
            continue
        if s["result"] == "failure":
            cands.setdefault(f"Avoid: {s['action']} - {s['note']} (goal: {goal})", "failed")
        elif s["result"] == "success":
            cands.setdefault(f"Works: {s['action']} - {s['note']} (goal: {goal})", "worked")
    saved = []
    for text, kind in cands.items():
        if len(saved) >= MAX_LESSONS:
            break
        origin = {"kind": "experience", "experienceId": exp["id"]}
        if exp["task_id"]:
            origin["taskId"] = exp["task_id"]
        if exp["project_id"]:
            origin["projectId"] = exp["project_id"]
        saved.append(kn_create_return_existing(
            shorten(f"Lesson: {goal}", 120), shorten(text, 4000), "lesson", "system",
            {"origin": origin, "lessonKind": kind, "experienceOutcome": outcome,
             "verified": exp["status"] == "verified"}))
    known = [str(x) for x in lg.get("lessonKnowledgeIds", [])]
    merged = known + [k["id"] for k in saved if k["id"] not in known]
    if len(merged) != len(known):
        exp_update(eid, metadata={**exp["metadata"], "learning": {**lg, "lessonKnowledgeIds": merged}},
                   expected_updated_at=exp["updated_at"])
    return saved


def fallback_query(q):
    seen, words = set(), []
    for w in re.findall(r"[^\W]+", q):
        if len(w) >= 3 and w.lower() not in seen:
            seen.add(w.lower())
            words.append(w)
    return " ".join(sorted(words, key=lambda w: -len(w))[:2])  # stable sort (fallbackTerms = 2)


def find_similar(goal, project_id=None, limit=5, include_failed=True):
    q = BLANK.sub(" ", goal).strip()[:200]
    if not q:
        raise LearningError("goal empty")
    fb = fallback_query(q)
    if not fb:
        return []
    out = []
    for hit in exp_search(fb, limit * 3):
        exp = exp_row(hit["id"])
        if not include_failed and exp["status"] == "failed":
            continue
        lg = exp["metadata"].get("learning") if isinstance(exp["metadata"].get("learning"), dict) else None
        lessons = []
        for lid in (lg or {}).get("lessonKnowledgeIds", []):
            k = kn_row(str(lid))
            if k and k["status"] != "archived":
                lessons.append(k)
        out.append({"exp": exp, "goal": (lg or {}).get("goal", exp["title"]),
                    "steps": (lg or {}).get("steps", []), "lessons": lessons})
    if project_id:
        out = ([s for s in out if s["exp"]["project_id"] == project_id]
               + [s for s in out if s["exp"]["project_id"] != project_id])
    return out[:limit]


def briefing(similar):
    if not similar:
        return ""
    b = "Similar past experiences\n"
    for s in similar:
        e = s["exp"]
        b += f"- [{e['status']}] {e['title']}"
        if e["outcome"]:
            b += f" - outcome: {e['outcome']}"
        b += f" (source: experience {e['id']}"
        if e["task_id"]:
            b += f", task {e['task_id']}"
        b += ")\n"
        for st in s["steps"]:
            if st["result"] == "failure":
                b += f"    failed step: {st['action']}{' - ' + st['note'] if st['note'] else ''}\n"
        for k in s["lessons"]:
            b += f"    lesson: {k['content']} (source: knowledge {k['id']})\n"
    return b


# ------------------------------------------------------------ scenarios
db.execute("INSERT INTO projects (id, name) VALUES ('p1', 'Idrici')") if False else None
cols = [r["name"] for r in db.execute("PRAGMA table_info(projects)")]
db.execute(f"INSERT INTO projects ({'id, name' if 'name' in cols else 'id, title'}) VALUES ('p1', 'Idrici')")
db.execute("INSERT INTO projects (id, %s) VALUES ('p2', 'Other')" % ("name" if "name" in cols else "title"))
db.execute("INSERT INTO tasks (id, project_id, title) VALUES ('t1', 'p1', 'Fix gradle build')")

steps = [
    {"action": "Run gradle build", "result": "failure", "note": "fails with old wrapper 6.x"},
    {"action": "Upgrade wrapper to 8.5", "result": "success", "note": "build passes after upgrade"},
    {"action": "Run unit tests", "result": "success"},
    {"action": "Tidy logs", "result": "skipped", "note": "ignored note"},
]
e1 = record("Fix gradle build failure", steps, task_id="t1", project_id="p1", source_ref="chat:abc")
l1 = e1["metadata"]["learning"]
check(e1["task_id"] == "t1" and e1["project_id"] == "p1", "record keeps the task and project relations")
check(e1["status"] == "proposed" and e1["source"] == "system" and e1["type"] == "task_run",
      "record: proposed / system / task_run (never verified on its own)")
check(l1["goal"] == "Fix gradle build failure" and len(l1["steps"]) == 4 and l1["sourceRef"] == "chat:abc"
      and l1["completed"] is False, "record stores goal, executed steps and source reference in metadata")
check("Goal: Fix gradle build failure" in e1["content"] and "1. [failure] Run gradle build" in e1["content"],
      "record renders goal and steps in the content (searchable)")
check(raises(lambda: record("x", [], task_id=None), LearningError), "record without steps is refused")
check(raises(lambda: record("   ", steps), LearningError), "record with an empty goal is refused")
check(raises(lambda: record("x", steps, task_id="nope"), LearningError), "unknown task is refused (relation kept valid)")
check(raises(lambda: record("x", steps, task_id="t1", project_id="p2"), LearningError),
      "task of another project is refused")
check(raises(lambda: record("x", [{"action": "a" * 121}]), LearningError), "over-long step action refused")

# ---- complete
check(raises(lambda: extract_lessons(e1["id"]), LearningError), "lessons of an UNcompleted experience are refused")
check(raises(lambda: complete(e1["id"], "partial", verified=True), LearningError), "verified only for a successful run")
c1 = complete(e1["id"], "success", "Build fixed by upgrading the wrapper", worked=["wrapper 8.5"])
lc = c1["metadata"]["learning"]
check(c1["outcome"] == "success: Build fixed by upgrading the wrapper" and c1["status"] == "proposed",
      "success: outcome recorded, status stays proposed")
check(lc["workedSteps"] == [1, 2] and lc["failedSteps"] == [0] and lc["extraWorked"] == ["wrapper 8.5"],
      "what worked / what failed derived from step results (+ free-text items)")
check(lc["goal"] == l1["goal"] and lc["steps"] == l1["steps"] and c1["task_id"] == "t1",
      "completion keeps goal, steps and relations")
check(raises(lambda: complete(e1["id"], "success"), LearningError), "second completion refused")
plain = db.execute(EX["insert"], ("plain", None, None, "Plain", "Not a run", "", "lesson", "user", "proposed",
                                  now(), now(), "{}"))
check(raises(lambda: complete("plain", "success"), LearningError), "experience not recorded by the engine is refused")

# ---- lessons -> knowledge
les = extract_lessons(e1["id"], lessons=["Always pin the wrapper version"])
texts = sorted(k["content"] for k in les)
check(len(les) == 3, "3 lessons: 1 explicit + 2 from step notes (skipped step note ignored)")
check(any(t.startswith("Avoid: Run gradle build - fails with old wrapper 6.x") for t in texts)
      and any(t.startswith("Works: Upgrade wrapper to 8.5") for t in texts)
      and "Always pin the wrapper version" in texts, "lesson texts come only from notes / explicit lessons")
check(not any("ignored note" in t or "Run unit tests" in t for t in texts),
      "nothing invented: steps without a usable note produce no lesson")
k0 = les[0]
check(k0["type"] == "lesson" and k0["source"] == "system" and k0["status"] == "active",
      "lessons saved in Knowledge (type lesson, source system)")
org = k0["metadata"]["origin"]
check(org == {"kind": "experience", "experienceId": e1["id"], "taskId": "t1", "projectId": "p1"},
      "knowledge keeps its source: origin experience + task + project")
after = exp_row(e1["id"])
check(sorted(after["metadata"]["learning"]["lessonKnowledgeIds"]) == sorted(k["id"] for k in les),
      "experience keeps the ids of its lessons (two-way reference)")
check(after["content"] == e1["content"] and after["outcome"] == c1["outcome"] and after["task_id"] == "t1",
      "original experience data unchanged by lesson extraction")
n_kn = db.execute("SELECT COUNT(*) FROM knowledge").fetchone()[0]
again = extract_lessons(e1["id"], lessons=["Always pin the wrapper version"])
check(db.execute("SELECT COUNT(*) FROM knowledge").fetchone()[0] == n_kn
      and sorted(k["id"] for k in again) == sorted(k["id"] for k in les),
      "repeating extraction creates no duplicates and returns the same lessons")
check(len(exp_row(e1["id"])["metadata"]["learning"]["lessonKnowledgeIds"]) == 3, "lesson ids not duplicated on repeat")

# ---- failed run, no notes -> no lessons
e2 = record("Deploy gradle app to staging", [{"action": "Push image", "result": "failure"}], project_id="p2")
c2 = complete(e2["id"], "failure")
check(c2["status"] == "failed" and c2["outcome"].startswith("failure (0 worked, 1 failed of 1 steps)"),
      "failed run: status failed, outcome counts")
check(extract_lessons(e2["id"]) == [], "no notes and no explicit lessons -> no lessons (nothing invented)")
check("lessonKnowledgeIds" not in exp_row(e2["id"])["metadata"]["learning"], "no lesson ids written when none saved")

# ---- similar before a new task
sim = find_similar("How to fix the gradle build in my app?", project_id="p1")
ids = [s["exp"]["id"] for s in sim]
check(e1["id"] in ids and ids[0] == e1["id"], "similar: finds the earlier run, same project first")
check(e2["id"] not in [s["exp"]["id"] for s in find_similar("gradle staging", include_failed=False)],
      "similar: failed runs can be excluded")
check(e2["id"] in [s["exp"]["id"] for s in find_similar("gradle staging")], "similar: failed runs are returned by default")
first = next(s for s in sim if s["exp"]["id"] == e1["id"])
check(len(first["lessons"]) == 3 and len(first["steps"]) == 4, "similar: each result carries its steps and saved lessons")
check(find_similar("quantum chromodynamics lattice") == [], "similar: nothing related -> empty list")
check(raises(lambda: find_similar("   "), LearningError), "similar: empty goal refused")
b = briefing(sim)
check(f"source: experience {e1['id']}, task t1" in b and "failed step: Run gradle build - fails with old wrapper 6.x" in b
      and f"source: knowledge {les[0]['id']}" in b and "[proposed]" in b,
      "briefing carries status, failed steps, lessons and every source id")
check(briefing([]) == "", "briefing is empty when nothing is similar (agent works unchanged)")

# ---- no schema change
tables_after = sorted(r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'"))
check(tables_before == tables_after, "no table created or changed by the engine")

# ------------------------------------------------------------ static guard (Dart source)
src = (LIB / "experience_learning.dart").read_text(encoding="utf-8")
check("CREATE TABLE" not in src and "ALTER TABLE" not in src and "db.execute" not in src,
      "Dart engine issues no SQL of its own (repositories only)")
for needle in ("_experiences.create(", "_experiences.update(", "_knowledge.create(", "DuplicatePolicy.returnExisting",
               "ExperienceSource.system", "KnowledgeSource.system", "expectedUpdatedAt: exp.updatedAt",
               "'Avoid: ${s.action} - ${s.note} (goal: $goal)'", "'Works: ${s.action} - ${s.note} (goal: $goal)'",
               "BrainSearchKind.experience", "on BrainStorageException", "fallbackTerms = 2"):
    check(needle in src, f"Dart source contains {needle}")
for imp in re.findall(r"^import '([^']+)'", src, re.M):
    check((LIB / imp.split(" ")[0]).exists(), f"import {imp} resolves")
code = re.sub(r"//[^\n]*", "", src)                      # comments
code = re.sub(r'"(?:[^"\\\n]|\\.)*"', '""', code)       # "..." strings
code = re.sub(r"r?'(?:[^'\\\n]|\\.)*'", "''", code)    # '...' strings
check(all(code.count(a) == code.count(b) for a, b in ("{}", "()", "[]")),
      "Dart source braces/parentheses/brackets balanced (outside strings and comments)")

print(f"\n{len(fails)} failure(s)" if fails else "\nall checks passed")
sys.exit(1 if fails else 0)
