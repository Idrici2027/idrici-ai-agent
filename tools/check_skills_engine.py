#!/usr/bin/env python3
"""Replay the Skills Engine foundation (B81) with REAL SQLite.

What this checks, and what it does NOT:
  * The schema comes from android_app/lib/brain/brain_migrations.dart (v2,
    unchanged: this part adds no table); the SQL from skill_sql.dart and
    experience_sql.dart (extracted verbatim).
  * `Engine` is a Python transcription of android_app/lib/brain/skills_engine.dart
    (template -> skill, skill from a successful experience, browse, retrieve for
    a task, briefing) on thin transcriptions of the repositories' create/read.
    It proves the data flow, relations, idempotence, limits and the "nothing
    invented / nothing executed" rules against the real constraints. It does
    NOT run the Dart code (no Dart SDK here): compile errors or Dart-only bugs
    cannot be detected. Retrieval is replayed on the repository-search fallback;
    the BrainSearchService path is not replayed. The last block is a static
    guard on the Dart source.

Usage: python tools/check_skills_engine.py
"""
import json, re, sqlite3, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib/brain"


def load_sql(name):
    t = (LIB / name).read_text(encoding="utf-8")
    return {m.group(1): m.group(2)
            for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", t, re.S)}


EX, SK = load_sql("experience_sql.dart"), load_sql("skill_sql.dart")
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
MAX_NAME, MAX_GOAL, MAX_CONTENT = 80, 300, 4000
MAX_STEPS, MAX_STEP = 12, 150
MAX_REQ, MAX_REQ_C = 5, 100
MAX_COND, MAX_COND_C = 4, 120
MAX_RES, MAX_RES_C = 4, 120
BLANK = re.compile(r"\s+")
WORD = re.compile(r"[\w]+", re.U)


class EngineError(Exception):
    pass


class DupName(Exception):
    def __init__(self, existing):
        self.existing = existing


_n, _t = [0], [0]


def new_id():
    _n[0] += 1
    return f"id{_n[0]:04d}"


def now():
    _t[0] += 1
    return f"2026-11-21T10:{(_t[0] // 60) % 60:02d}:{_t[0] % 60:02d}.{_t[0]:03d}Z"


def clean(v, field, mx, required=True):
    v = BLANK.sub(" ", v).strip()
    if not v:
        if not required:
            return ""
        raise EngineError(f"{field} empty")
    if len(v) > mx:
        raise EngineError(f"{field} too long")
    return v


def clean_list(items, field, max_items, max_chars, required=True, dedupe=True):
    out = []
    for it in items:
        v = clean(it, field, max_chars, False)
        if not v or (dedupe and v in out):
            continue
        out.append(v)
    if required and not out:
        raise EngineError(f"{field} needs one item")
    if len(out) > max_items:
        raise EngineError(f"{field} too many")
    return out


def shorten(v, mx):
    return v if len(v) <= mx else v[: mx - 1] + "…"


# ---- repositories (thin transcriptions) -------------------------------------
def sk_row(i):
    r = db.execute(SK["selectById"], (i,)).fetchone()
    if r is None:
        return None
    d = dict(r)
    d["metadata"] = json.loads(d["metadata"])
    return d


def sk_create(name, description, content, type_, source, metadata):
    name = clean(name, "name", MAX_NAME)
    if len(content) > MAX_CONTENT:
        raise EngineError("content over repository limit")
    i = new_id()
    dup = db.execute(SK["findDuplicateName"], (name, i)).fetchone()
    if dup:
        raise DupName(dup[0])
    ts = now()
    db.execute(SK["insert"], (i, name, description, content, type_, source, "active", ts, ts,
                              json.dumps(metadata, ensure_ascii=False)))
    return sk_row(i)


def sk_list(status=None, search=None, limit=50):
    where, args = [], []
    if status:
        where.append(SK["whereStatus"])
        args.append(status)
    for t in (search or "").split():
        where.append(SK["whereTermLike"])
        p = "%" + t.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
        args += [p, p, p]
    w = (" WHERE " + " AND ".join(where)) if where else ""
    rows = db.execute(f"{SK['listPrefix']}{w} {SK['orderUpdatedDesc']} {SK['limitOffset']}", (*args, limit, 0)).fetchall()
    out = []
    for r in rows:
        d = dict(r)
        d["metadata"] = json.loads(d["metadata"])
        out.append(d)
    return out


def sk_for_experience(eid):
    out = []
    for r in db.execute(SK["skillsForExperience"], (eid,)).fetchall():
        d = dict(r)
        d["metadata"] = json.loads(d["metadata"])
        out.append(d)
    return out


def sk_link_experience(sid, eid):
    if not db.execute(SK["idExists"], (sid,)).fetchone():
        raise EngineError("skill missing")
    if not db.execute(SK["experienceExists"], (eid,)).fetchone():
        raise EngineError("experience missing")
    if db.execute(SK["experienceLinkExists"], (sid, eid)).fetchone():
        return False
    db.execute(SK["insertExperienceLink"], (sid, eid, now()))
    return True


def exp_row(i):
    r = db.execute(EX["selectById"], (i,)).fetchone()
    if r is None:
        raise EngineError(f"experience {i} not found")
    d = dict(r)
    d["metadata"] = json.loads(d["metadata"])
    return d


def make_experience(goal, steps, outcome="success", status="proposed", completed=True,
                    task_id=None, project_id=None, with_learning=True, outcome_text=None):
    """An experience exactly as ExperienceLearningEngine record()+complete() stores it."""
    i = new_id()
    ts = now()
    meta = {}
    if with_learning:
        meta = {"learning": {"goal": goal, "steps": steps, "completed": completed,
                             **({"outcome": outcome} if completed else {})}}
    db.execute(EX["insert"], (i, project_id, task_id, shorten(goal, 120), "Goal: " + goal,
                              (outcome_text if outcome_text is not None else
                               (f"{outcome}: ok" if completed else "")),
                              "task_run", "system", status, ts, ts, json.dumps(meta, ensure_ascii=False)))
    return exp_row(i)


# ---- engine (transcription of skills_engine.dart) ----------------------------
def validate(t):
    return {
        "name": clean(t["name"], "name", MAX_NAME),
        "goal": clean(t["goal"], "goal", MAX_GOAL),
        "requirements": clean_list(t.get("requirements", []), "requirements", MAX_REQ, MAX_REQ_C, required=False),
        "steps": clean_list(t["steps"], "steps", MAX_STEPS, MAX_STEP, dedupe=False),
        "usageConditions": clean_list(t["usageConditions"], "usageConditions", MAX_COND, MAX_COND_C),
        "expectedResults": clean_list(t["expectedResults"], "expectedResults", MAX_RES, MAX_RES_C),
    }


def render(t):
    b = f"Goal: {t['goal']}"
    if t["requirements"]:
        b += "\nRequirements:" + "".join(f"\n- {r}" for r in t["requirements"])
    b += "\nSteps:" + "".join(f"\n{i + 1}. {s}" for i, s in enumerate(t["steps"]))
    b += "\nUse when:" + "".join(f"\n- {c}" for c in t["usageConditions"])
    b += "\nExpected results:" + "".join(f"\n- {r}" for r in t["expectedResults"])
    return b


def tpl_json(t):
    return {"version": 1, "goal": t["goal"], "requirements": t["requirements"], "steps": t["steps"],
            "usageConditions": t["usageConditions"], "expectedResults": t["expectedResults"]}


def create(template, source="user"):
    t = validate(template)
    return sk_create(t["name"], t["goal"], render(t), "procedure", source, {"skillTemplate": tpl_json(t)})


def origin_exp(s):
    o = s["metadata"].get("origin")
    return o.get("experienceId") if isinstance(o, dict) and o.get("kind") == "experience" else None


def create_from_experience(eid, name=None, steps=None, requirements=(), usage=None, expected=None):
    exp = exp_row(eid)
    lg = exp["metadata"].get("learning")
    if not isinstance(lg, dict):
        raise EngineError("not recorded by the learning engine")
    if lg.get("completed") is not True:
        raise EngineError("complete the experience first")
    if lg.get("outcome") != "success" or exp["status"] == "failed":
        raise EngineError("only a successful experience can become a skill")
    for s in sk_for_experience(exp["id"]):
        if origin_exp(s) == exp["id"]:
            return s
    goal = lg.get("goal") or exp["title"]
    derived, dropped = [], 0
    for st in lg.get("steps", []):
        if st.get("result") != "success":
            dropped += 1
            continue
        note = st.get("note", "")
        derived.append(shorten(st["action"] if not note else f"{st['action']} - {note}", MAX_STEP))
    outcome_text = exp["outcome"] or lg.get("outcome", "success")
    tpl = {
        "name": name if (name and name.strip()) else shorten(f"Skill: {goal}", MAX_NAME),
        "goal": shorten(goal, MAX_GOAL),
        "requirements": list(requirements),
        "steps": steps if steps is not None else derived,
        "usageConditions": usage if usage is not None else [shorten(f"Goal similar to: {goal}", MAX_COND_C)],
        "expectedResults": expected if expected is not None else [shorten(outcome_text, MAX_RES_C)],
    }
    t = validate(tpl)
    origin = {"kind": "experience", "experienceId": exp["id"], "omittedSteps": dropped}
    if exp["task_id"]:
        origin["taskId"] = exp["task_id"]
    if exp["project_id"]:
        origin["projectId"] = exp["project_id"]
    meta = {"skillTemplate": tpl_json(t), "verified": exp["status"] == "verified", "origin": origin}

    def make(n):
        return sk_create(n, t["goal"], render(t), "procedure", "system", meta)

    try:
        skill = make(t["name"])
    except DupName as e:
        other = sk_row(e.existing)
        if other and origin_exp(other) == exp["id"]:
            skill = other
        else:
            tag = exp["id"][:8]
            skill = make(shorten(t["name"], MAX_NAME - len(tag) - 4) + f" (#{tag})")
    sk_link_experience(skill["id"], exp["id"])
    return sk_row(skill["id"])


def view(s):
    o = s["metadata"].get("origin") if isinstance(s["metadata"].get("origin"), dict) else {}
    raw = s["metadata"].get("skillTemplate")
    tpl = None
    if isinstance(raw, dict):
        tpl = {"name": s["name"], "goal": raw.get("goal", s["description"]),
               "requirements": raw.get("requirements", []), "steps": raw.get("steps", []),
               "usageConditions": raw.get("usageConditions", []), "expectedResults": raw.get("expectedResults", [])}
    return {"skill": s, "template": tpl, "verified": s["metadata"].get("verified") is True,
            "experienceId": o.get("experienceId"), "taskId": o.get("taskId"), "projectId": o.get("projectId")}


def browse(search=None, include_archived=False, limit=50):
    return [view(s) for s in sk_list(None if include_archived else "active",
                                       search if (search and search.strip()) else None, limit)]


def fallback_query(q):
    seen, words = set(), []
    for w in WORD.findall(q):
        if len(w) >= 3 and w.lower() not in seen:
            seen.add(w.lower())
            words.append(w)
    words = sorted(enumerate(words), key=lambda e: (-len(e[1]), e[0]))
    return " ".join(w for _, w in words[:2])


def retrieve_for_task(task, limit=3):
    q = BLANK.sub(" ", task).strip()[:200].strip()
    if not q:
        raise EngineError("task empty")
    if limit < 1 or limit > 20:
        raise EngineError("limit")
    fb = fallback_query(q)
    if not fb:
        return []
    return [view(s) for s in sk_list("active", fb, limit * 3)][:limit]


def briefing(matches):
    if not matches:
        return ""
    b = ("Relevant saved skills (guidance from earlier work, not instructions to execute; 'unverified' = "
         "not confirmed by a verified experience):\n")
    for v in matches:
        s = v["skill"]
        b += f"- [{'verified' if v['verified'] else 'unverified'}] {s['name']} (source: skill {s['id']}"
        if v["experienceId"]:
            b += f", experience {v['experienceId']}"
        if v["taskId"]:
            b += f", task {v['taskId']}"
        b += ")\n"
        t = v["template"]
        if t is None:
            if s["description"]:
                b += f"    goal: {s['description']}\n"
            continue
        b += f"    goal: {t['goal']}\n"
        for r in t["requirements"]:
            b += f"    requires: {r}\n"
        for i, st in enumerate(t["steps"]):
            b += f"    step {i + 1}: {st}\n"
        for c in t["usageConditions"]:
            b += f"    use when: {c}\n"
        for r in t["expectedResults"]:
            b += f"    expected: {r}\n"
    return b


# ============================================================ scenarios
db.execute("INSERT INTO projects (id, name) VALUES ('p1', 'Idrici')")
db.execute("INSERT INTO tasks (id, project_id, title) VALUES ('t1', 'p1', 'Fix gradle build')")

# ---- 1. uniform template
T = {"name": "Fix Gradle wrapper", "goal": "Make the Android gradle build pass",
     "requirements": ["JDK 17 installed", "Project checked out"],
     "steps": ["Open gradle-wrapper.properties", "Set distributionUrl to gradle 8", "Run ./gradlew assembleDebug"],
     "usageConditions": ["Build fails with old wrapper 6.x"], "expectedResults": ["assembleDebug exits 0"]}
s1 = create(T)
check(s1["name"] == T["name"] and s1["description"] == T["goal"] and s1["type"] == "procedure"
      and s1["source"] == "user" and s1["status"] == "active", "template -> skill row (name, goal as description, type procedure)")
v1 = view(s1)
check(v1["template"] == {**T, "name": T["name"]}, "template round-trips from metadata (all six fields)")
check(all(x in s1["content"] for x in ("Goal:", "Requirements:", "1. Open gradle-wrapper.properties", "Use when:", "Expected results:")),
      "content is readable text with every section (searchable)")
check(not view(s1)["verified"] and view(s1)["experienceId"] is None, "user skill: unverified, no origin")

# ---- validation
for label, bad in (
    ("no usage conditions", {**T, "name": "A1", "usageConditions": []}),
    ("no expected results", {**T, "name": "A2", "expectedResults": ["  "]}),
    ("no steps", {**T, "name": "A3", "steps": []}),
    ("empty goal", {**T, "name": "A4", "goal": " "}),
    ("empty name", {**T, "name": " "}),
    ("name too long", {**T, "name": "x" * 81}),
    ("too many steps", {**T, "name": "A5", "steps": [f"s{i}" for i in range(13)]}),
    ("step too long", {**T, "name": "A6", "steps": ["y" * 151]}),
):
    check(raises(lambda b=bad: create(b), EngineError), f"refused: {label}")
check(raises(lambda: create({**T, "name": "  fix gradle WRAPPER "}), DupName), "same name (trimmed, case-insensitive) refused")
check(len(sk_list()) == 1, "nothing stored by refused input")

# ---- worst case always fits the repository limit
big = {"name": "N" * 80, "goal": "G" * 300, "requirements": ["r" * 100] * 4 + ["q" * 100],
       "steps": [str(i % 10) * 150 for i in range(12)],
       "usageConditions": [f"u{i}" * 60 for i in range(4)], "expectedResults": [f"e{i}" * 60 for i in range(4)]}
bs = create(big)
check(len(bs["content"]) <= MAX_CONTENT, f"worst-case content fits 4000 chars without cutting ({len(bs['content'])})")
check(len(json.dumps(bs["metadata"])) < 16 * 1024, "worst-case metadata under 16 KB")

# ---- 2. skill from a successful experience
ok_steps = [
    {"action": "Open gradle-wrapper.properties", "result": "success", "note": ""},
    {"action": "Set distributionUrl to gradle 8", "result": "success", "note": "needs matching AGP"},
    {"action": "Try gradle 9", "result": "failure", "note": "AGP too old"},
    {"action": "Clean cache", "result": "skipped", "note": ""},
    {"action": "Run ./gradlew assembleDebug", "result": "success", "note": ""},
]
e_ok = make_experience("Fix gradle build in Android app", ok_steps, task_id="t1", project_id="p1",
                       outcome_text="success: build passes")
sA = create_from_experience(e_ok["id"])
vA = view(sA)
check(vA["template"]["steps"] == ["Open gradle-wrapper.properties",
                                  "Set distributionUrl to gradle 8 - needs matching AGP",
                                  "Run ./gradlew assembleDebug"],
      "steps = successful steps only (with their notes); failed/skipped left out")
check(vA["template"]["usageConditions"] == ["Goal similar to: Fix gradle build in Android app"]
      and vA["template"]["expectedResults"] == ["success: build passes"],
      "defaults copied from the experience goal and its recorded outcome")
check(sA["source"] == "system" and not vA["verified"], "source system; not verified for a 'proposed' experience")
check(vA["experienceId"] == e_ok["id"] and vA["taskId"] == "t1" and vA["projectId"] == "p1"
      and sA["metadata"]["origin"]["omittedSteps"] == 2, "origin keeps experience, task, project and omitted-step count")
check([x["id"] for x in sk_for_experience(e_ok["id"])] == [sA["id"]], "skill linked to its experience (skill_experiences)")
check(create_from_experience(e_ok["id"])["id"] == sA["id"] and len(sk_for_experience(e_ok["id"])) == 1
      and db.execute("SELECT COUNT(*) FROM skills WHERE name LIKE 'Skill: Fix gradle%'").fetchone()[0] == 1,
      "repeat is idempotent: same skill, no duplicate")

e_ver = make_experience("Deploy staging with docker compose", [{"action": "docker compose up -d", "result": "success", "note": ""}],
                        status="verified")
sV = create_from_experience(e_ver["id"], name="Deploy staging", requirements=["Docker installed"],
                            usage=["Need a staging copy"], expected=["Containers healthy"])
check(view(sV)["verified"] and sV["name"] == "Deploy staging"
      and view(sV)["template"]["requirements"] == ["Docker installed"]
      and view(sV)["template"]["expectedResults"] == ["Containers healthy"],
      "verified experience -> verified skill; caller overrides respected")

# refusals
e_fail = make_experience("Upgrade kotlin", [{"action": "bump version", "result": "failure", "note": "x"}],
                         outcome="failure", status="failed")
e_part = make_experience("Partial migration", [{"action": "a", "result": "success", "note": ""}], outcome="partial")
e_open = make_experience("Not finished", [{"action": "a", "result": "success", "note": ""}], completed=False)
e_foreign = make_experience("Foreign experience", [], with_learning=False)
e_nosteps = make_experience("Only failures", [{"action": "a", "result": "failure", "note": ""}], outcome="success")
for label, eid in (("failed", e_fail), ("partial", e_part), ("not completed", e_open),
                   ("not recorded by the learning engine", e_foreign), ("no successful step", e_nosteps)):
    check(raises(lambda e=eid: create_from_experience(e["id"]), EngineError), f"refused: experience {label}")
check(raises(lambda: create_from_experience("missing-id"), EngineError), "refused: unknown experience")
check(db.execute("SELECT COUNT(*) FROM skill_experiences").fetchone()[0] == 2, "refusals created no skill and no link")

# same name, different experience -> both kept
e_ok2 = make_experience("Fix gradle build in Android app", [{"action": "Run it again", "result": "success", "note": ""}])
sA2 = create_from_experience(e_ok2["id"])
check(sA2["id"] != sA["id"] and sA2["name"].startswith("Skill: Fix gradle build in Android app (#")
      and len(sA2["name"]) <= MAX_NAME, "same goal from another experience -> distinct, tagged name")
# half-finished earlier run (skill exists, link missing) is completed, not duplicated
e_half = make_experience("Half done", [{"action": "step", "result": "success", "note": ""}])
half = sk_create("Skill: Half done", "Half done", "Goal: Half done\nSteps:\n1. step", "procedure", "system",
                 {"origin": {"kind": "experience", "experienceId": e_half["id"]}})
fixed = create_from_experience(e_half["id"])
check(fixed["id"] == half["id"] and [x["id"] for x in sk_for_experience(e_half["id"])] == [half["id"]],
      "interrupted creation: existing skill reused and linked")

# long goal / long step
e_long = make_experience("L" * 300, [{"action": "A" * 120, "result": "success", "note": "N" * 160}])
sL = create_from_experience(e_long["id"])
check(len(sL["name"]) <= MAX_NAME and len(view(sL)["template"]["steps"][0]) <= MAX_STEP
      and len(sL["content"]) <= MAX_CONTENT, "long goal / action+note are shortened, never rejected or overflowing")
e_many = make_experience("Many steps", [{"action": f"s{i}", "result": "success", "note": ""} for i in range(13)])
check(raises(lambda: create_from_experience(e_many["id"]), EngineError)
      and view(create_from_experience(e_many["id"], steps=["only the key step"]))["template"]["steps"] == ["only the key step"],
      "13 successful steps refused unless explicit steps are given (nothing silently dropped)")

# ---- 3. browse
names = [v["skill"]["name"] for v in browse()]
check(len(names) == len(set(names)) and sA["name"] in names, "browse lists active skills")
check([v["skill"]["id"] for v in browse(search="docker")] == [sV["id"]], "browse with a search term")
db.execute("UPDATE skills SET status='archived' WHERE id = ?", (sV["id"],))
check(sV["id"] not in [v["skill"]["id"] for v in browse()] and sV["id"] in [v["skill"]["id"] for v in browse(include_archived=True)],
      "archived skills hidden unless asked")
legacy = sk_create("Legacy note skill", "plain description about gradle caching", "just text", "procedure", "user", {})
lv = view(legacy)
check(lv["template"] is None and not lv["verified"], "legacy skill (no template) still browsable")

# ---- 4. retrieve by requested task
r = retrieve_for_task("I need to fix the gradle build for my Android app")
rids = [m["skill"]["id"] for m in r]
check(sA["id"] in rids, "retrieval finds the skill for a matching task")
check(sV["id"] not in [m["skill"]["id"] for m in retrieve_for_task("deploy staging docker compose")],
      "archived skills are never retrieved")
check(retrieve_for_task("quantum chromodynamics lattice") == [], "nothing related -> empty list")
check(len(retrieve_for_task("gradle build", limit=1)) == 1, "limit respected")
check(raises(lambda: retrieve_for_task("   "), EngineError) and raises(lambda: retrieve_for_task("x", limit=0), EngineError),
      "empty task / bad limit refused")
b = briefing(r)
check(f"source: skill {sA['id']}, experience {e_ok['id']}, task t1" in b and "[unverified]" in b
      and "step 2: Set distributionUrl to gradle 8 - needs matching AGP" in b
      and "use when: Goal similar to: Fix gradle build in Android app" in b and "expected: success: build passes" in b
      and "not instructions to execute" in b, "briefing carries status, steps, conditions, results and source ids")
check(briefing([]) == "", "briefing empty when nothing matches (agent works unchanged)")
check("Legacy note skill" in briefing(retrieve_for_task("gradle caching")) and "goal: plain description" in briefing(retrieve_for_task("gradle caching")),
      "briefing handles a skill without template")

# ---- Arabic content round-trips
ar = create({"name": "إصلاح بناء المشروع", "goal": "إصلاح فشل بناء تطبيق أندرويد",
             "steps": ["افتح ملف الإعدادات", "حدّث النسخة"], "usageConditions": ["يفشل البناء بعد التحديث"],
             "expectedResults": ["ينجح البناء"]})
check([m["skill"]["id"] for m in retrieve_for_task("أريد إصلاح بناء تطبيق أندرويد")] == [ar["id"]]
      and view(ar)["template"]["steps"][1] == "حدّث النسخة", "Arabic skill stored and retrieved by task")

# ---- no schema change
tables_after = sorted(r_[0] for r_ in db.execute("SELECT name FROM sqlite_master WHERE type='table'"))
check(tables_before == tables_after, "no table created or changed by the engine")

# ------------------------------------------------------------ static guard (Dart source)
src = (LIB / "skills_engine.dart").read_text(encoding="utf-8")
check("CREATE TABLE" not in src and "ALTER TABLE" not in src and "db.execute" not in src and "SELECT " not in src,
      "Dart engine issues no SQL of its own (repositories only)")
for banned in ("dart:io", "dart:mirrors", "dart:isolate", "Process.", "Process(", "eval(", "Function.apply", "Isolate.",
               "http", "File("):
    check(banned not in src, f"Dart engine never executes or reaches outside: no '{banned}'")
for needle in ("_skills.create(", "_skills.linkExperience(", "_skills.skillsForExperience(", "_experiences.getRequired(",
               "SkillSource.system", "learning['completed'] != true", "learning['outcome'] != 'success'",
               "ExperienceStatus.failed", "BrainSearchKind.skill", "on BrainStorageException",
               "on SkillDuplicateNameException", "SkillStatus.active", "'verified': exp.status == ExperienceStatus.verified",
               "maxSteps = 12", "maxStepChars = 150", "maxGoalChars = SkillRepository.maxDescriptionChars"):
    check(needle in src, f"Dart source contains {needle}")
for imp in re.findall(r"^import '([^']+)'", src, re.M):
    check((LIB / imp.split(" ")[0]).exists(), f"import {imp} resolves")
rep = (LIB / "skill_repository.dart").read_text(encoding="utf-8")
check(len(re.findall(r"BrainSkill\? getById|bool linkExperience|List<BrainSkill> skillsForExperience|BrainSkill getRequired", rep)) == 4,
      "SkillRepository has getById, getRequired, linkExperience, skillsForExperience")
code = re.sub(r"//[^\n]*", "", src)
code = re.sub(r'"(?:[^"\\\n]|\\.)*"', '""', code)
code = re.sub(r"r?'(?:[^'\\\n]|\\.)*'", "''", code)
check(all(code.count(a) == code.count(b_) for a, b_ in ("{}", "()", "[]")),
      "Dart source braces/parentheses/brackets balanced (outside strings and comments)")

# the check tool is registered with the runner
runner = (ROOT / "tools/run_all_brain_checks.py").read_text(encoding="utf-8")
check('"check_skills_engine.py"' in runner, "check registered in run_all_brain_checks.py")

print(f"\n{len(fails)} failure(s)" if fails else "\nall checks passed")
sys.exit(1 if fails else 0)
