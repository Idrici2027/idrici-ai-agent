#!/usr/bin/env python3
"""Replay the Experiences repository (Part 2C2-A) with REAL SQLite.

What this checks, and what it does NOT:
  * The schema comes from android_app/lib/brain/brain_migrations.dart (v1+v2),
    the SAME database definition used by the Memories and Knowledge repositories.
  * Every SQL statement/fragment comes from android_app/lib/brain/experience_sql.dart,
    extracted verbatim - the same text the Dart repository executes.
  * `Repo` is a Python transcription of the Dart repository's flow
    (validation -> BEGIN IMMEDIATE -> checks -> statement -> COMMIT/ROLLBACK).
    It proves the SQL, constraints, ordering, LIKE escaping, SET NULL / CASCADE,
    rollback and persistence behave as the Dart code assumes. It does NOT execute
    the Dart code (no Dart SDK here): Dart compile errors or Dart-only logic bugs
    cannot be detected by this tool.
  * It drives Memories/Knowledge SQL on the SAME connection (one database).

Usage: python tools/check_experiences_repository.py
"""
import json, os, re, shutil, sqlite3, sys, tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib/brain"

def load_sql(name):
    t = (LIB / name).read_text(encoding="utf-8")
    return {m.group(1): m.group(2)
            for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", t, re.S)}

SQL = load_sql("experience_sql.dart")
MEM_SQL = load_sql("memory_sql.dart")
KN_SQL = load_sql("knowledge_sql.dart")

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

EXPECTED = ["columns", "insert", "selectById", "idExists", "projectExists", "taskProject", "findDuplicate",
            "deleteById", "changes", "linkedSkillIds", "countSkillLinks", "listPrefix", "countPrefix",
            "whereType", "whereStatus", "whereProject", "whereTask", "whereTermLike", "limitOffset",
            "setTitle", "setContent", "setOutcome", "setType", "setStatus", "setProject", "setTask",
            "setMetadata", "setUpdatedAt", "orderUpdatedDesc", "orderUpdatedAsc", "orderCreatedDesc",
            "orderCreatedAsc", "orderTitleAsc"]
check(all(k in SQL for k in EXPECTED), f"extracted {len(SQL)} SQL constants from experience_sql.dart")
check(len(MIGRATIONS) >= 2 and [v for v, _, _ in MIGRATIONS] == list(range(1, len(MIGRATIONS) + 1)),
      f"extracted {len(MIGRATIONS)} migrations (schema reused, not redefined)")
check(len(MIGRATIONS) == 2 and "version: 3" not in mig_text,
      "no new migration was added by Part 2C2-A (schema unchanged, still v2)")

def migrate(db):
    for v, desc, stmts in MIGRATIONS:
        if db.execute("PRAGMA user_version").fetchone()[0] >= v:
            continue
        db.execute("BEGIN IMMEDIATE")
        try:
            for s in stmts:
                db.execute(s)
            db.execute("INSERT INTO schema_migrations VALUES (?,?,?)", (v, desc, "2026-01-01T00:00:00Z"))
            db.execute(f"PRAGMA user_version = {v}")
            db.execute("COMMIT")
        except Exception:
            db.execute("ROLLBACK")
            raise

def open_db(path=":memory:"):
    db = sqlite3.connect(path, isolation_level=None)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys = ON")
    if path != ":memory:":
        db.execute("PRAGMA journal_mode = WAL")
    migrate(db)
    return db

d0 = open_db()
real_cols = [r["name"] for r in d0.execute("PRAGMA table_info(experiences)")]
check(SQL["columns"].replace(" ", "").split(",") == real_cols, f"repository columns == real experiences columns {real_cols}")
for k in ("insert", "selectById", "listPrefix"):
    check(all(c in SQL[k] for c in real_cols), f"{k} names every real column")
check("owner_id" not in real_cols and "conversation_id" not in real_cols,
      "experiences has no owner_id / conversation_id (none used by the repository)")
check(SQL["insert"].count("?") == len(real_cols), "insert has one placeholder per column")

# ------------------------------------------------------------ Repo (mirror)
class Err(Exception): pass
class Validation(Err): pass
class NotFound(Err): pass
class DupId(Err): pass
class DupContent(Err):
    def __init__(self, eid): super().__init__(eid); self.eid = eid
class Conflict(Err): pass
class Refused(Err): pass
class Relation(Err): pass
class DataErr(Err): pass

TYPE_RE = re.compile(r"^[a-z0-9][a-z0-9_.:\-]*$")
ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:\-]*$")
BAD_CTRL = re.compile("[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]")
ANY_CTRL = re.compile("[\u0000-\u001F\u007F]")
TS_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?Z$")
ORDERS = {"updatedDesc": "orderUpdatedDesc", "updatedAsc": "orderUpdatedAsc", "createdDesc": "orderCreatedDesc",
          "createdAsc": "orderCreatedAsc", "titleAsc": "orderTitleAsc"}
PROTECTED = ("verified", "useful")

def fmt(t):
    t = t.astimezone(timezone.utc)
    return t.strftime("%Y-%m-%dT%H:%M:%S.") + f"{t.microsecond // 1000:03d}Z"
def parse(s):
    if not TS_RE.match(s): raise ValueError(s)
    return datetime.fromisoformat(s.replace("Z", "+00:00"))
def escape_like(t): return t.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
UNSET = object()

class Repo:
    def __init__(self, db, clock=None):
        self.db = db; self.clock = clock or (lambda: datetime.now(timezone.utc)); self.n = 0
    def v_title(self, t):
        t = t.strip()
        if not t: raise Validation("title required")
        if len(t) > 120: raise Validation("title too long")
        if ANY_CTRL.search(t): raise Validation("title control chars")
        return t
    def v_content(self, c):
        c = c.strip()
        if not c: raise Validation("content required")
        if len(c) > 4000: raise Validation("content too long")
        if BAD_CTRL.search(c): raise Validation("control chars")
        return c
    def v_outcome(self, o):
        o = o.strip()
        if len(o) > 1000: raise Validation("outcome too long")
        if BAD_CTRL.search(o): raise Validation("outcome control chars")
        return o
    def v_type(self, t):
        t = t.strip().lower()
        if not t or len(t) > 40 or not TYPE_RE.match(t): raise Validation("type")
        return t
    def v_id(self, i):
        i = i.strip()
        if not i or len(i) > 64 or not ID_RE.match(i): raise Validation("id")
        return i
    def v_meta(self, m):
        if m is None: return "{}"
        try: j = json.dumps(m, separators=(",", ":"))
        except TypeError: raise Validation("metadata")
        if len(j.encode()) > 16 * 1024: raise Validation("metadata size")
        return j

    def write(self, fn):
        self.db.execute("BEGIN IMMEDIATE")
        try:
            r = fn(); self.db.execute("COMMIT"); return r
        except Exception:
            try: self.db.execute("ROLLBACK")
            except Exception: pass
            raise
    def exists(self, sql, *a): return self.db.execute(sql, a).fetchone() is not None
    def dup(self, title, content, project, task, self_id):
        r = self.db.execute(SQL["findDuplicate"], (title, content, project, task, self_id)).fetchone()
        return r["id"] if r else None
    def read_req(self, i):
        r = self.db.execute(SQL["selectById"], (i,)).fetchone()
        if not r: raise NotFound(i)
        return self.from_row(r)
    def from_row(self, r):
        d = dict(r)
        try: d["created_at"] = parse(d["created_at"]); d["updated_at"] = parse(d["updated_at"])
        except ValueError: raise DataErr("bad date")
        try: d["metadata"] = json.loads(d["metadata"])
        except ValueError: raise DataErr("bad metadata")
        if not isinstance(d["metadata"], dict): raise DataErr("metadata not object")
        if d["status"] not in ("proposed", "verified", "useful", "failed"): raise DataErr("status")
        return d

    def check_relations(self, project, task, check_project, check_task):
        if project is not None and check_project and not self.exists(SQL["projectExists"], project):
            raise Validation("project does not exist")
        if task is None: return
        r = self.db.execute(SQL["taskProject"], (task,)).fetchone()
        if r is None:
            if check_task: raise Validation("task does not exist")
            return
        tp = r["project_id"]
        if project is not None and tp is not None and tp != project:
            raise Relation("task belongs to another project")

    def create(self, title, content, outcome="", id=None, type="lesson", source="user", status="proposed",
               project_id=None, task_id=None, metadata=None, return_existing=False):
        title = self.v_title(title); content = self.v_content(content); outcome = self.v_outcome(outcome)
        type = self.v_type(type)
        if id is None: self.n += 1; id = f"{self.n:032x}"
        else: id = self.v_id(id)
        project = None if project_id is None else self.v_id(project_id)
        task = None if task_id is None else self.v_id(task_id)
        meta = self.v_meta(metadata)
        if source == "extracted" and status != "proposed": raise Validation("extracted must be proposed")
        def body():
            if self.exists(SQL["idExists"], id): raise DupId(id)
            self.check_relations(project, task, True, True)
            d = self.dup(title, content, project, task, id)
            if d:
                if return_existing: return self.read_req(d)
                raise DupContent(d)
            now = fmt(self.clock())
            self.db.execute(SQL["insert"], (id, project, task, title, content, outcome, type, source, status, now, now, meta))
            return self.read_req(id)
        return self.write(body)

    def get(self, i):
        r = self.db.execute(SQL["selectById"], (self.v_id(i),)).fetchone()
        return self.from_row(r) if r else None

    def filt(self, type, status, project_id, task_id, search):
        cl, args = [], []
        if type is not None: cl.append(SQL["whereType"]); args.append(self.v_type(type))
        if status is not None: cl.append(SQL["whereStatus"]); args.append(status)
        if project_id is not None: cl.append(SQL["whereProject"]); args.append(self.v_id(project_id))
        if task_id is not None: cl.append(SQL["whereTask"]); args.append(self.v_id(task_id))
        if search is not None and search.strip():
            q = search.strip()
            if len(q) > 200: raise Validation("search long")
            terms = re.split(r"\s+", q)
            if len(terms) > 8: raise Validation("too many terms")
            for t in terms:
                cl.append(SQL["whereTermLike"]); p = "%" + escape_like(t) + "%"; args += [p, p, p]
        return ((" WHERE " + " AND ".join(cl)) if cl else ""), args

    def list(self, type=None, status=None, project_id=None, task_id=None, search=None,
             sort="updatedDesc", limit=50, offset=0):
        if limit < 1 or limit > 500: raise Validation("limit")
        if offset < 0: raise Validation("offset")
        w, a = self.filt(type, status, project_id, task_id, search)
        sql = SQL["listPrefix"] + w + " " + SQL[ORDERS[sort]] + " " + SQL["limitOffset"]
        return [self.from_row(r) for r in self.db.execute(sql, a + [limit, offset])]
    def count(self, **kw):
        w, a = self.filt(kw.get("type"), kw.get("status"), kw.get("project_id"), kw.get("task_id"), kw.get("search"))
        return self.db.execute(SQL["countPrefix"] + w, a).fetchone()["c"]
    def search(self, q, **kw):
        if not q.strip(): raise Validation("query empty")
        return self.list(search=q, **kw)
    def skills(self, eid):
        eid = self.v_id(eid)
        if not self.exists(SQL["idExists"], eid): raise NotFound(eid)
        return [r["skill_id"] for r in self.db.execute(SQL["linkedSkillIds"], (eid,))]

    def update(self, id, title=None, content=None, outcome=None, type=None, status=None,
               project_id=None, clear_project=False, task_id=None, clear_task=False,
               metadata=None, expected_updated_at=None):
        id = self.v_id(id)
        if project_id is not None and clear_project: raise Validation("project set+clear")
        if task_id is not None and clear_task: raise Validation("task set+clear")
        title = None if title is None else self.v_title(title)
        content = None if content is None else self.v_content(content)
        outcome = None if outcome is None else self.v_outcome(outcome)
        type = None if type is None else self.v_type(type)
        project = None if project_id is None else self.v_id(project_id)
        task = None if task_id is None else self.v_id(task_id)
        meta = None if metadata is None else self.v_meta(metadata)
        if all(x is None for x in (title, content, outcome, type, status, project, task, meta)) \
                and not clear_project and not clear_task:
            raise Validation("no field")
        def body():
            cur = self.read_req(id)
            if expected_updated_at is not None and fmt(expected_updated_at) != fmt(cur["updated_at"]): raise Conflict(id)
            new_p = None if clear_project else (project if project is not None else cur["project_id"])
            new_t = None if clear_task else (task if task is not None else cur["task_id"])
            pc = new_p != cur["project_id"]; tc = new_t != cur["task_id"]
            if pc or tc: self.check_relations(new_p, new_t, pc, tc)
            sets, args = [], []
            titc = title is not None and title != cur["title"]
            conc = content is not None and content != cur["content"]
            if titc or conc or pc or tc:
                d = self.dup(title if title is not None else cur["title"],
                             content if content is not None else cur["content"], new_p, new_t, id)
                if d: raise DupContent(d)
            if titc: sets.append(SQL["setTitle"]); args.append(title)
            if conc: sets.append(SQL["setContent"]); args.append(content)
            if outcome is not None and outcome != cur["outcome"]: sets.append(SQL["setOutcome"]); args.append(outcome)
            if type is not None and type != cur["type"]: sets.append(SQL["setType"]); args.append(type)
            if status is not None and status != cur["status"]: sets.append(SQL["setStatus"]); args.append(status)
            if pc: sets.append(SQL["setProject"]); args.append(new_p)
            if tc: sets.append(SQL["setTask"]); args.append(new_t)
            if meta is not None and meta != json.dumps(cur["metadata"], separators=(",", ":")):
                sets.append(SQL["setMetadata"]); args.append(meta)
            if not sets: return cur
            nxt = self.clock().astimezone(timezone.utc)
            if not nxt > cur["updated_at"]: nxt = cur["updated_at"] + timedelta(milliseconds=1)
            sets.append(SQL["setUpdatedAt"]); args.append(fmt(nxt)); args.append(id)
            self.db.execute("UPDATE experiences SET " + ", ".join(sets) + " WHERE id = ?", args)
            if self.db.execute(SQL["changes"]).fetchone()["c"] != 1: raise Err("changes != 1")
            return self.read_req(id)
        return self.write(body)

    def delete(self, id, confirm, detach_links=False):
        id = self.v_id(id)
        if not confirm: raise Refused("confirm")
        def body():
            cur = self.read_req(id)
            if cur["status"] in PROTECTED: raise Refused("protected status")
            n = self.db.execute(SQL["countSkillLinks"], (id,)).fetchone()["c"]
            if n and not detach_links: raise Refused("linked to skills")
            self.db.execute(SQL["deleteById"], (id,))
            if self.db.execute(SQL["changes"]).fetchone()["c"] != 1: raise Err("changes != 1")
            if self.exists(SQL["idExists"], id): raise Err("still present")
            return n
        return self.write(body)

def raises(exc, fn):
    try: fn()
    except exc: return True
    except Exception as e:
        print("   unexpected:", type(e).__name__, e); return False
    return False

class Clock:
    def __init__(self): self.t = datetime(2026, 11, 19, 20, 0, 0, tzinfo=timezone.utc)
    def __call__(self): return self.t
    def tick(self, ms=1000): self.t += timedelta(milliseconds=ms)

def fresh():
    clk = Clock(); db = open_db(); return db, Repo(db, clk), clk
def add_project(db, id, name="p"): db.execute("INSERT INTO projects (id, name) VALUES (?,?)", (id, name))
def add_task(db, id, project=None, title="t"): db.execute("INSERT INTO tasks (id, project_id, title) VALUES (?,?,?)", (id, project, title))
def add_skill(db, id, name): db.execute("INSERT INTO skills (id, name, content) VALUES (?,?,?)", (id, name, "c"))
def link_skill(db, sid, eid): db.execute("INSERT INTO skill_experiences (skill_id, experience_id) VALUES (?,?)", (sid, eid))
def raw_rejects(db, sql, args=()):
    try: db.execute(sql, args); return False
    except sqlite3.IntegrityError: return True
ids = lambda l: [x["id"] for x in l]

# ---------------------------------------------------------------- create
print("\n== create ==")
db, r, clk = fresh()
e = r.create("  Retry on 503  ", "  Back off exponentially  ", outcome="  worked  ", type=" Lesson ", metadata={"k": [1, 2]})
check(e["title"] == "Retry on 503" and e["content"] == "Back off exponentially" and e["outcome"] == "worked" and e["type"] == "lesson",
      "create trims title/content/outcome, normalises type")
check(re.fullmatch(r"[0-9a-f]{32}", e["id"]) is not None, "generated id is 32 hex")
check(e["status"] == "proposed", "default status is proposed (never verified by default)")
check(e["source"] == "user" and e["metadata"] == {"k": [1, 2]} and e["project_id"] is None and e["task_id"] is None,
      "defaults + metadata stored; no project/task")
check(e["created_at"] == e["updated_at"], "created_at == updated_at on create")
raw = db.execute("SELECT created_at FROM experiences").fetchone()[0]
check(raw == "2026-11-19T20:00:00.000Z", f"stored timestamp is UTC ISO-8601 with ms ({raw})")
check(r.create("T", "C", id="custom-1")["id"] == "custom-1", "caller-supplied id is honoured")
check(r.create("عنوان", "محتوى عربي", outcome="نجح")["outcome"] == "نجح", "Arabic text round-trips")
check(r.create("O", "empty outcome")["outcome"] == "", "outcome is optional (empty string)")
check(r.create("V", "explicit verified", status="verified")["status"] == "verified", "explicit status honoured for a user experience")
check(r.create("X", "extracted proposed", source="extracted")["status"] == "proposed", "extracted experience is created as proposed")
check(raises(Validation, lambda: r.create("X2", "extracted verified", source="extracted", status="verified")),
      "extracted + verified rejected at creation")
check(raises(Validation, lambda: r.create("X3", "extracted useful", source="extracted", status="useful")),
      "extracted + useful rejected at creation")
check(raises(Validation, lambda: r.create("X4", "extracted failed", source="extracted", status="failed")),
      "extracted + failed rejected at creation")

# ------------------------------------------------------------------ read
print("\n== read ==")
db, r, clk = fresh()
r.create("alpha", "first", id="a1")
check(r.get("a1")["title"] == "alpha", "read by id")
check(r.get("missing") is None, "read of unknown id returns none")
check(raises(NotFound, lambda: r.read_req("missing")), "required read of unknown id raises NotFound")
check(raises(Validation, lambda: r.get("  ")), "blank id is a validation error")
base = "INSERT INTO experiences (id, title, content, {c}) VALUES ('r1','t','x',{v})"
check(raw_rejects(db, base.format(c="status", v="'deleted'")), "DB CHECK rejects unknown status")
check(raw_rejects(db, base.format(c="status", v="'active'")), "DB CHECK rejects 'active' (memory status) for experiences")
check(raw_rejects(db, base.format(c="source", v="'robot'")), "DB CHECK rejects unknown source")
check(raw_rejects(db, base.format(c="metadata", v="'{bad'")), "DB CHECK rejects invalid metadata JSON")
check(raw_rejects(db, "INSERT INTO experiences (id, title, content) VALUES ('r2','  ','x')"), "DB CHECK rejects blank title")
check(raw_rejects(db, "INSERT INTO experiences (id, title, content) VALUES ('r3','t','  ')"), "DB CHECK rejects blank content")
check(raw_rejects(db, "INSERT INTO experiences (id, title, content, type) VALUES ('r4','t','x','%s')" % ("z" * 41)), "DB CHECK rejects type > 40")
db.execute("INSERT INTO experiences (id, title, content) VALUES ('d1','t','x')")
dd = db.execute("SELECT status, type, outcome FROM experiences WHERE id='d1'").fetchone()
check(tuple(dd) == ("proposed", "lesson", ""), "schema defaults agree with the repository defaults (proposed / lesson / '')")

# ------------------------------------------------ list / sort / paging
print("\n== list, sort, paging ==")
db, r, clk = fresh()
for i, t in enumerate(["delta", "Alpha", "charlie", "bravo", "echo"]):
    r.create(t, f"body {i}", id=f"k{i}"); clk.tick()
check(ids(r.list()) == ["k4", "k3", "k2", "k1", "k0"], "default order is updated_at DESC")
check(ids(r.list(sort="updatedAsc")) == ["k0", "k1", "k2", "k3", "k4"], "updatedAsc")
check(ids(r.list(sort="createdDesc")) == ["k4", "k3", "k2", "k1", "k0"], "createdDesc")
check(ids(r.list(sort="createdAsc")) == ["k0", "k1", "k2", "k3", "k4"], "createdAsc")
check([x["title"] for x in r.list(sort="titleAsc")] == ["Alpha", "bravo", "charlie", "delta", "echo"], "titleAsc is case-insensitive alphabetical")
paged = r.list(limit=2) + r.list(limit=2, offset=2) + r.list(limit=2, offset=4)
check(ids(paged) == ["k4", "k3", "k2", "k1", "k0"], "paging covers every row exactly once")
check(r.count() == 5, "count matches")
check(r.list(limit=2, offset=10) == [], "offset past the end returns an empty page")
db2, r2, _ = fresh()
for i in ["c", "a", "b"]: r2.create(f"same {i}", "x", id=i)
check(ids(r2.list()) == ["a", "b", "c"], "identical timestamps ordered deterministically by id")
check(raises(Validation, lambda: r.list(limit=0)), "limit 0 rejected")
check(raises(Validation, lambda: r.list(limit=501)), "limit 501 rejected")
check(raises(Validation, lambda: r.list(offset=-1)), "negative offset rejected")
check(len(r.list(limit=500)) == 5, "limit 500 accepted")
check(r.list(sort="updatedDesc") == r.list(), "list is a pure read (repeatable)")

# ------------------------------------------------------------- filters
print("\n== filters (type, status, project, task) ==")
db, r, clk = fresh()
add_project(db, "p1"); add_project(db, "p2"); add_task(db, "t1", "p1"); add_task(db, "t2", "p2")
r.create("l1", "lesson one", id="l1", type="lesson"); clk.tick()
r.create("l2", "lesson two", id="l2", type="lesson", status="verified"); clk.tick()
r.create("w1", "warning one", id="w1", type="warning", status="failed", project_id="p1"); clk.tick()
r.create("w2", "warning two", id="w2", type="warning", status="useful", project_id="p1", task_id="t1"); clk.tick()
r.create("w3", "warning three", id="w3", type="warning", project_id="p2", task_id="t2")
check(sorted(ids(r.list(type="lesson"))) == ["l1", "l2"], "filter by type")
check(sorted(ids(r.list(type=" LESSON "))) == ["l1", "l2"], "type filter is normalised like create")
check(sorted(ids(r.list(status="verified"))) == ["l2"], "filter by status verified")
check(sorted(ids(r.list(status="proposed"))) == ["l1", "w3"], "filter by status proposed")
check(ids(r.list(status="failed")) == ["w1"] and ids(r.list(status="useful")) == ["w2"], "filter by failed / useful")
check(ids(r.list(type="warning", status="useful")) == ["w2"], "type + status combined")
check(sorted(ids(r.list(project_id="p1"))) == ["w1", "w2"], "filter by project")
check(ids(r.list(task_id="t2")) == ["w3"], "filter by task")
check(ids(r.list(project_id="p1", task_id="t1")) == ["w2"], "project + task combined")
check(r.list(project_id="p-none") == [] and r.list(type="nothing") == [], "unknown project / type return an empty list")
check(raises(Validation, lambda: r.list(type="bad type")), "invalid type filter rejected")
check(raises(Validation, lambda: r.list(project_id="bad id")), "invalid project filter rejected")
check(raises(Validation, lambda: r.list(task_id="")), "blank task filter rejected")
check(r.count(type="warning") == 3 and r.count(status="proposed") == 2 and r.count(project_id="p1") == 2 and r.count(task_id="t1") == 1,
      "count honours the same filters")
check(r.count(type="warning", project_id="p1", search="two") == 1, "count honours filters + search together")

# -------------------------------------------------------------- search
print("\n== search ==")
db, r, clk = fresh()
r.create("Flutter basics", "Widgets are immutable", outcome="shipped", id="s1"); clk.tick()
r.create("SQLite tips", "Use WAL for concurrency; 100% safe_ish", id="s2"); clk.tick()
r.create("Misc", "Flutter and SQLite together", outcome="needed a rollback", id="s3"); clk.tick()
r.create("دليل", "كيفية استخدام الذاكرة", outcome="نتيجة جيدة", id="s4"); clk.tick()
r.create("Path", r"C:\temp\file", id="s5")
check(sorted(ids(r.search("flutter"))) == ["s1", "s3"], "search matches title OR content, case-insensitively (ASCII)")
check(ids(r.search("flutter sqlite")) == ["s3"], "several terms are ANDed")
check(ids(r.search("rollback")) == ["s3"], "search also covers the outcome")
check(ids(r.search("shipped")) == ["s1"], "outcome-only term matches")
check(ids(r.search("sqlite concurrency")) == ["s2"], "terms may be split across fields")
check(ids(r.search("100%")) == ["s2"] and ids(r.search("%")) == ["s2"], "'%' is literal")
check(ids(r.search("safe_ish")) == ["s2"] and ids(r.search("safe_ish")) == ["s2"], "'_' is literal")
check(r.search("safe_ish") != r.search("safe-ish") or r.search("safe-ish") == [], "'_' does not act as a wildcard")
check(ids(r.search("safe-ish")) == [], "'-' does not match '_' (no wildcard leak)")
check(ids(r.search(r"\temp")) == ["s5"], "backslash is literal")
check(ids(r.search("الذاكرة")) == ["s4"] and ids(r.search("نتيجة")) == ["s4"], "Arabic search in content and outcome")
check(ids(r.search("x' OR '1'='1")) == [] and r.count() == 5, "SQL-injection text is just text (no match, table intact)")
check(ids(r.search("'; DROP TABLE experiences; --")) == [] and r.count() == 5, "DROP TABLE attempt is harmless")
check(raises(Validation, lambda: r.search("   ")), "empty query rejected")
check(raises(Validation, lambda: r.search("a " * 9)), "more than 8 terms rejected")
check(raises(Validation, lambda: r.search("a" * 201)), "query longer than 200 chars rejected")
check(ids(r.list(search="   ")) != [], "list(search=blank) is treated as no search")
check(ids(r.search("flutter", sort="createdAsc")) == ["s1", "s3"] and ids(r.search("flutter", limit=1)) == ["s3"],
      "search honours sort and pagination")
check(r.search("flutter", limit=1, offset=1)[0]["id"] == "s1", "search second page")

# ------------------------------------------------------------- update
print("\n== update ==")
db, r, clk = fresh()
add_project(db, "p1"); add_project(db, "p2"); add_task(db, "t1", "p1"); add_task(db, "t0", None)
e = r.create("orig", "orig body", id="u1", metadata={"a": 1}); clk.tick()
u = r.update("u1", title="  new title ", content=" new body ", outcome=" ok ", type="Warning")
check(u["title"] == "new title" and u["content"] == "new body" and u["outcome"] == "ok" and u["type"] == "warning", "partial update trims and normalises")
check(u["updated_at"] > e["updated_at"] and u["created_at"] == e["created_at"], "updated_at advances, created_at unchanged")
check(u["source"] == "user" and u["id"] == "u1" and u["metadata"] == {"a": 1}, "source/id/metadata untouched when not passed")
clk.tick(); v = r.update("u1", status="verified")
check(v["status"] == "verified" and v["title"] == "new title", "status-only update (promotion)")
clk.tick(); v = r.update("u1", status="useful"); check(v["status"] == "useful", "verified -> useful")
clk.tick(); v = r.update("u1", status="proposed"); check(v["status"] == "proposed", "demotion back to proposed")
clk.tick(); v = r.update("u1", metadata={"b": 2}); check(v["metadata"] == {"b": 2}, "metadata REPLACES the stored value")
clk.tick(); v = r.update("u1", outcome=""); check(v["outcome"] == "", "outcome can be cleared with an empty string")
before = r.get("u1"); clk.tick()
same = r.update("u1", title="new title")
check(same["updated_at"] == before["updated_at"], "no-op update writes nothing and keeps updated_at")
clk.tick(); a = r.update("u1", project_id="p1"); check(a["project_id"] == "p1", "attach project")
clk.tick(); a = r.update("u1", task_id="t1"); check(a["task_id"] == "t1" and a["project_id"] == "p1", "attach task of the same project")
clk.tick(); a = r.update("u1", clear_task=True); check(a["task_id"] is None and a["project_id"] == "p1", "clear task only")
clk.tick(); a = r.update("u1", clear_project=True); check(a["project_id"] is None, "clear project")
clk.tick(); a = r.update("u1", task_id="t0"); check(a["task_id"] == "t0", "task without a project can be attached to a project-less experience")
clk.tick(); a = r.update("u1", project_id="p2"); check(a["project_id"] == "p2" and a["task_id"] == "t0", "project-less task stays compatible with any project")
check(raises(Validation, lambda: r.update("u1")), "update with nothing to change is rejected")
check(raises(NotFound, lambda: r.update("nope", title="x")), "update of unknown id raises NotFound")
check(raises(Validation, lambda: r.update("u1", title=" ")), "blank title rejected on update")
check(raises(Validation, lambda: r.update("u1", content="x" * 4001)), "content > 4000 rejected on update")
check(raises(Validation, lambda: r.update("u1", outcome="x" * 1001)), "outcome > 1000 rejected on update")
check(raises(Validation, lambda: r.update("u1", type="bad type")), "bad type rejected on update")
check(raises(Validation, lambda: r.update("u1", project_id="p1", clear_project=True)), "set + clear project together rejected")
check(raises(Validation, lambda: r.update("u1", task_id="t1", clear_task=True)), "set + clear task together rejected")
check(raises(Validation, lambda: r.update("u1", project_id="ghost")), "unknown project rejected on update")
check(raises(Validation, lambda: r.update("u1", task_id="ghost")), "unknown task rejected on update")
check(r.get("u1")["project_id"] == "p2", "failed updates left the row unchanged")
# optimistic concurrency
cur = r.get("u1"); clk.tick(); r.update("u1", title="changed elsewhere")
check(raises(Conflict, lambda: r.update("u1", title="stale write", expected_updated_at=cur["updated_at"])), "stale expectedUpdatedAt -> Conflict")
check(r.get("u1")["title"] == "changed elsewhere", "conflicting update wrote nothing")
fresh_row = r.get("u1"); clk.tick()
check(r.update("u1", title="fresh write", expected_updated_at=fresh_row["updated_at"])["title"] == "fresh write", "matching expectedUpdatedAt succeeds")
# clock going backwards
clk.t -= timedelta(days=1); before = r.get("u1")
after = r.update("u1", content="clock went back")
check(after["updated_at"] == before["updated_at"] + timedelta(milliseconds=1), "updated_at never moves backwards (+1 ms minimum)")

# ---------------------------------------------------------- relationships
print("\n== relationships (project / task / skills) ==")
db, r, clk = fresh()
add_project(db, "pA"); add_project(db, "pB")
add_task(db, "tA", "pA"); add_task(db, "tNone", None)
check(raises(Validation, lambda: r.create("t", "c", project_id="ghost")), "unknown project rejected on create")
check(raises(Validation, lambda: r.create("t", "c", task_id="ghost")), "unknown task rejected on create")
check(r.count() == 0, "rejected creates wrote nothing")
check(raises(Relation, lambda: r.create("t", "c", project_id="pB", task_id="tA")), "task of project A cannot be attached to project B")
check(r.count() == 0, "inconsistent create wrote nothing")
e1 = r.create("ok", "task+project", id="e1", project_id="pA", task_id="tA")
check(e1["project_id"] == "pA" and e1["task_id"] == "tA", "task + its own project accepted")
e2 = r.create("task only", "task without project", id="e2", task_id="tA")
check(e2["project_id"] is None and e2["task_id"] == "tA", "task alone accepted (project is NOT silently inferred)")
check(r.create("none task", "project-less task", id="e3", project_id="pB", task_id="tNone")["project_id"] == "pB",
      "project-less task accepted with any project")
check(raises(Relation, lambda: r.update("e2", project_id="pB")), "update: moving to a project that conflicts with the task is refused")
check(r.get("e2")["project_id"] is None, "refused relation update wrote nothing")
check(r.update("e2", project_id="pA")["project_id"] == "pA", "update: matching project accepted")
# SET NULL
db.execute("DELETE FROM projects WHERE id='pB'")
check(r.get("e3") is not None and r.get("e3")["project_id"] is None and r.get("e3")["task_id"] == "tNone",
      "deleting a project keeps the experience and nulls project_id (ON DELETE SET NULL)")
db.execute("DELETE FROM tasks WHERE id='tA'")
g1 = r.get("e1")
check(g1 is not None and g1["task_id"] is None and g1["project_id"] == "pA",
      "deleting a task keeps the experience and nulls task_id (ON DELETE SET NULL)")
check(r.count() == 3, "no experience was lost by deleting a project / task")
# raw FK is the safety net
check(raw_rejects(db, "INSERT INTO experiences (id, title, content, project_id) VALUES ('fk1','t','c','ghost')"), "FK rejects a ghost project in raw SQL")
check(raw_rejects(db, "INSERT INTO experiences (id, title, content, task_id) VALUES ('fk2','t','c','ghost')"), "FK rejects a ghost task in raw SQL")
# skills (read only)
add_skill(db, "sk1", "Skill one"); add_skill(db, "sk2", "Skill two")
r.create("linked", "linked to skills", id="lk", status="failed")
link_skill(db, "sk2", "lk"); clk.tick(); link_skill(db, "sk1", "lk")
check(sorted(r.skills("lk")) == ["sk1", "sk2"], "linkedSkillIds lists the linked skills")
check(r.skills("e1") == [] and raises(NotFound, lambda: r.skills("ghost")), "no links -> empty list; unknown experience -> NotFound")
check(raw_rejects(db, "INSERT INTO skill_experiences (skill_id, experience_id) VALUES ('sk1','ghost')"), "FK rejects a link to a ghost experience")
check(raw_rejects(db, "INSERT INTO skill_experiences (skill_id, experience_id) VALUES ('sk1','lk')"), "composite PK rejects a duplicate link")

# ------------------------------------------------ duplicates and ids
print("\n== duplicate ids and duplicate content ==")
db, r, clk = fresh()
add_project(db, "p1"); add_project(db, "p2"); add_task(db, "t1", "p1")
r.create("Same", "Same body", id="d1")
check(raises(DupId, lambda: r.create("Other", "Other body", id="d1")), "duplicate id -> DupId")
check(r.get("d1")["title"] == "Same" and r.count() == 1, "duplicate id never overwrites the existing row")
check(raises(DupId, lambda: r.create("Other", "Other body", id="  d1  ")), "duplicate id detected after trimming")
check(raises(DupContent, lambda: r.create("same", "SAME BODY")), "same title+content (case/space-insensitive) -> DupContent")
check(raises(DupContent, lambda: r.create("  Same ", "  Same body  ")), "same title+content after trim -> DupContent")
try: r.create("Same", "Same body")
except DupContent as ex: check(ex.eid == "d1", "DupContent carries the existing id")
check(r.create("Same", "Same body", return_existing=True)["id"] == "d1" and r.count() == 1, "returnExisting returns the stored row and writes nothing")
check(r.create("Same", "different body")["id"] != "d1", "same title, different content is allowed")
check(r.create("Different", "Same body")["id"] != "d1", "different title, same content is allowed")
check(r.create("Same", "Same body", project_id="p1")["project_id"] == "p1", "same text in another project is allowed")
check(raises(DupContent, lambda: r.create("Same", "Same body", project_id="p1")), "same text in the SAME project is a duplicate")
check(r.create("Same", "Same body", project_id="p1", task_id="t1")["task_id"] == "t1", "same text in another task is allowed")
check(raises(DupContent, lambda: r.create("Same", "Same body", project_id="p1", task_id="t1")), "same text in the SAME task is a duplicate")
r.create("Other", "Other body", id="d2")
check(raises(DupContent, lambda: r.update("d2", title="Same", content="Same body")), "update into a duplicate -> DupContent")
check(raises(DupContent, lambda: r.update("d2", project_id=None, title="Same", content="Same body")), "update (title+content) duplicate detected")
check(r.get("d2")["title"] == "Other", "refused duplicate update wrote nothing")
r.create("Mover", "Same body", id="d3", project_id="p2"); 
check(raises(DupContent, lambda: r.update("d3", title="Same", clear_project=True)), "clearing the project into an existing duplicate is refused")
check(r.update("d3", title="Mover 2")["title"] == "Mover 2", "non-duplicate rename accepted")
check(r.update("d1", title="Same")["title"] == "Same", "updating a row to its own current text is not a duplicate of itself")
# raw primary key
check(raw_rejects(db, "INSERT INTO experiences (id, title, content) VALUES ('d1','x','y')"), "PRIMARY KEY rejects a duplicate id in raw SQL")
try: db.execute("INSERT INTO experiences (id, title, content) VALUES ('d1','x','y')")
except sqlite3.IntegrityError as ex:
    check(getattr(ex, "sqlite_errorcode", None) in (1555, 2067, 19), f"duplicate id raises SQLite constraint code ({getattr(ex, 'sqlite_errorcode', None)})")

# ------------------------------------------------------- invalid input
print("\n== invalid input ==")
db, r, clk = fresh()
bad = [
    ("blank title", dict(title="   ", content="c")),
    ("blank content", dict(title="t", content="   ")),
    ("title 121 chars", dict(title="t" * 121, content="c")),
    ("content 4001 chars", dict(title="t", content="c" * 4001)),
    ("outcome 1001 chars", dict(title="t", content="c", outcome="o" * 1001)),
    ("newline in title", dict(title="a\nb", content="c")),
    ("NUL in title", dict(title="a\x00b", content="c")),
    ("NUL in content", dict(title="t", content="a\x00b")),
    ("control char in content", dict(title="t", content="a\x07b")),
    ("NUL in outcome", dict(title="t", content="c", outcome="a\x00")),
    ("empty type", dict(title="t", content="c", type="  ")),
    ("type with space", dict(title="t", content="c", type="my type")),
    ("type starting with '-'", dict(title="t", content="c", type="-x")),
    ("type 41 chars", dict(title="t", content="c", type="z" * 41)),
    ("id with space", dict(title="t", content="c", id="a b")),
    ("id with slash", dict(title="t", content="c", id="a/b")),
    ("id with quote", dict(title="t", content="c", id="a'b")),
    ("id 65 chars", dict(title="t", content="c", id="i" * 65)),
    ("blank id", dict(title="t", content="c", id="  ")),
    ("project id invalid", dict(title="t", content="c", project_id="bad id")),
    ("task id invalid", dict(title="t", content="c", task_id="bad/id")),
    ("metadata not encodable", dict(title="t", content="c", metadata={"x": object()})),
    ("metadata > 16 KB", dict(title="t", content="c", metadata={"x": "y" * 17000})),
]
for name, kw in bad:
    check(raises(Validation, lambda kw=kw: r.create(**kw)), f"invalid input rejected: {name}")
check(r.count() == 0, "no invalid input reached the table")
check(r.create("t" * 120, "c" * 4000, outcome="o" * 1000, id="i" * 64, type="z" * 40)["id"] == "i" * 64, "exact maximum lengths accepted")
check(r.create("plain title", "line1\nline2\ttab", id="ok2")["content"] == "line1\nline2\ttab", "newline/tab allowed in content")
check(r.create("emoji 🧠", "نص 🧠", id="ok3")["title"] == "emoji 🧠", "emoji/Unicode accepted")
check(r.create("A", "B", id="Id_1.2:3-x")["id"] == "Id_1.2:3-x", "id with allowed punctuation accepted")
# DB defence in depth
db.execute("PRAGMA foreign_keys = ON")
check(raw_rejects(db, "INSERT INTO experiences (id, title, content, type) VALUES ('raw1','t','c','')"), "DB CHECK rejects empty type")
check(raw_rejects(db, "INSERT INTO experiences (id, title, content) VALUES ('','t','c')"), "DB CHECK rejects empty id")

# ------------------------------------------------------ controlled delete
print("\n== controlled deletion ==")
db, r, clk = fresh()
add_skill(db, "sk1", "S1"); add_skill(db, "sk2", "S2")
r.create("p", "proposed", id="x-p")
r.create("f", "failed", id="x-f", status="failed")
r.create("v", "verified", id="x-v", status="verified")
r.create("u", "useful", id="x-u", status="useful")
check(raises(Refused, lambda: r.delete("x-p", confirm=False)), "delete without confirm refused")
check(r.get("x-p") is not None, "refused delete (no confirm) kept the row")
check(raises(Refused, lambda: r.delete("x-v", confirm=True)), "verified experience cannot be deleted")
check(raises(Refused, lambda: r.delete("x-u", confirm=True)), "useful experience cannot be deleted")
check(r.get("x-v") is not None and r.get("x-u") is not None, "protected rows kept")
r.update("x-v", status="proposed")
check(r.delete("x-v", confirm=True) == 0 and r.get("x-v") is None, "after demotion the former verified experience can be deleted")
check(r.delete("x-f", confirm=True) == 0 and r.get("x-f") is None, "failed experience deleted with confirm")
check(raises(NotFound, lambda: r.delete("ghost", confirm=True)), "delete of unknown id -> NotFound")
check(raises(Validation, lambda: r.delete(" ", confirm=True)), "delete with blank id -> Validation")
link_skill(db, "sk1", "x-p"); link_skill(db, "sk2", "x-p")
check(raises(Refused, lambda: r.delete("x-p", confirm=True)), "experience linked to skills cannot be deleted")
check(r.get("x-p") is not None and db.execute("SELECT COUNT(*) FROM skill_experiences").fetchone()[0] == 2, "refused delete kept the row AND the links")
n = r.delete("x-p", confirm=True, detach_links=True)
check(n == 2 and r.get("x-p") is None, "detachLinks deletes the experience and reports the 2 removed links")
check(db.execute("SELECT COUNT(*) FROM skill_experiences").fetchone()[0] == 0, "link rows are gone")
check(db.execute("SELECT COUNT(*) FROM skills").fetchone()[0] == 2, "detachLinks NEVER deletes the skills themselves")
add_project(db, "pp"); r.create("ep", "has project", id="x-pp", project_id="pp")
r.delete("x-pp", confirm=True)
check(db.execute("SELECT COUNT(*) FROM projects WHERE id='pp'").fetchone()[0] == 1, "deleting an experience never touches its project")
check(r.get("x-u") is not None, "other rows untouched by deletes")
check(raises(Refused, lambda: r.delete("x-u", confirm=True, detach_links=True)), "detachLinks does not bypass the protected-status rule")

# ------------------------------------------ transactions and rollback
print("\n== transactions and rollback ==")
db, r, clk = fresh()
r.create("keep", "keep body", id="keep")
def boom():
    r.db.execute("INSERT INTO experiences (id, title, content, created_at, updated_at) VALUES ('tx1','t','c','2026-01-01T00:00:00.000Z','2026-01-01T00:00:00.000Z')")
    raise RuntimeError("simulated failure after a write")
check(raises(RuntimeError, lambda: r.write(boom)), "an exception inside a write propagates (not swallowed)")
check(r.get("tx1") is None and r.count() == 1, "the partial write was rolled back")
check(db.in_transaction is False, "no transaction is left open after a failure")
def boom2():
    r.db.execute(SQL["insert"], ("tx2", None, None, "t", "c", "", "lesson", "user", "proposed", "2026-01-01T00:00:00.000Z", "2026-01-01T00:00:00.000Z", "{}"))
    r.db.execute(SQL["insert"], ("tx2", None, None, "t", "c", "", "lesson", "user", "proposed", "2026-01-01T00:00:00.000Z", "2026-01-01T00:00:00.000Z", "{}"))
check(raises(sqlite3.IntegrityError, lambda: r.write(boom2)), "a constraint failure on the 2nd insert propagates")
check(r.get("tx2") is None, "the 1st insert of the failed transaction was rolled back")
# failed update leaves the row untouched
e = r.get("keep"); 
def bad_update():
    r.db.execute("UPDATE experiences SET title='half' WHERE id='keep'")
    r.db.execute("UPDATE experiences SET status='nonsense' WHERE id='keep'")
check(raises(sqlite3.IntegrityError, lambda: r.write(bad_update)), "invalid status inside a multi-statement update raises")
check(r.get("keep")["title"] == "keep", "multi-statement update rolled back as a whole")
# a rejected create does not consume anything
check(raises(Validation, lambda: r.create("", "c")) and r.count() == 1, "validation failure opens no transaction and writes nothing")
check(raises(Validation, lambda: r.create("t", "c", project_id="ghost")) and db.in_transaction is False and r.count() == 1,
      "relationship failure inside the transaction rolls back and closes it")
# a write after a failed one still works
check(r.create("after", "after failure", id="after")["id"] == "after", "repository keeps working after failures")
# ROLLBACK failure must not hide the original error
class RollbackFails:
    def __init__(self, inner): self.inner = inner
    def execute(self, sql, *a):
        if sql == "ROLLBACK": raise sqlite3.OperationalError("cannot rollback")
        return self.inner.execute(sql, *a)
r_bad = Repo(db, clk); r_bad.db = RollbackFails(db)
try:
    r_bad.write(lambda: (_ for _ in ()).throw(Validation("original")))
    check(False, "rollback failure scenario should raise")
except Validation:
    check(True, "a failing ROLLBACK does not hide the original error")
except Exception as ex:
    check(False, f"original error was hidden by {type(ex).__name__}")
db.execute("ROLLBACK") if db.in_transaction else None
# atomic: relationship + insert are one unit
db3, r3, clk3 = fresh(); add_project(db3, "pz")
try: r3.create("a", "b", id="atom", project_id="pz", task_id="ghost")
except Validation: pass
check(r3.get("atom") is None and r3.count() == 0, "create with a bad task wrote nothing (atomic)")
# corrupted data is reported, never hidden
db.execute("PRAGMA ignore_check_constraints = ON")
db.execute("INSERT INTO experiences (id, title, content, created_at, updated_at) VALUES ('bad-date','t','c','yesterday','2026-01-01T00:00:00Z')")
db.execute("INSERT INTO experiences (id, title, content, metadata) VALUES ('bad-meta','t2','c2','[1,2]')")
db.execute("PRAGMA ignore_check_constraints = OFF")
check(raises(DataErr, lambda: r.get("bad-date")), "unreadable date -> DataErr (never silently ignored)")
check(raises(DataErr, lambda: r.get("bad-meta")), "metadata that is not an object -> DataErr")
db.execute("DELETE FROM experiences WHERE id IN ('bad-date','bad-meta')")
check(parse("2026-11-19T20:00:00Z") is not None, "schema-default timestamps (no ms) remain readable")
check(raises(ValueError, lambda: parse("2026-11-19T20:00:00+01:00")) and raises(ValueError, lambda: parse("2026-11-19 20:00:00")),
      "timestamps with an offset or without 'T'/'Z' are refused")

# --------------------------------------- one database, shared connection
print("\n== shared database (Memories + Knowledge + Experiences) ==")
db, r, clk = fresh()
tbls = {x[0] for x in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
check({"experiences", "memories", "knowledge", "projects", "tasks", "skills", "skill_experiences"} <= tbls, "all tables live in the same database")
check(len(db.execute("PRAGMA database_list").fetchall()) == 1, "exactly one database attached to the connection")
db.execute("INSERT INTO memories (id, content) VALUES ('m1','a memory')")
db.execute(KN_SQL["insert"], ("k1", "kn", "kn body", "note", "user", "active", "2026-01-01T00:00:00.000Z", "2026-01-01T00:00:00.000Z", "{}"))
r.create("exp", "an experience", id="ex1")
check(db.execute(MEM_SQL["selectById"], ("m1",)).fetchone() is not None, "Memories SQL still works on the same connection")
check(db.execute(KN_SQL["selectById"], ("k1",)).fetchone() is not None, "Knowledge SQL still works on the same connection")
check(r.get("ex1") is not None, "Experiences works on the same connection")
add_project(db, "shared"); 
db.execute("UPDATE memories SET project_id='shared' WHERE id='m1'"); r.create("pe", "project exp", id="ex2", project_id="shared")
check(db.execute("SELECT COUNT(*) FROM memories WHERE project_id='shared'").fetchone()[0] == 1 and r.count(project_id="shared") == 1,
      "a project can be shared by memories and experiences")
db.execute("DELETE FROM projects WHERE id='shared'")
check(db.execute("SELECT project_id FROM memories WHERE id='m1'").fetchone()[0] is None and r.get("ex2")["project_id"] is None,
      "deleting the project detaches both memories and experiences (nothing deleted)")
check(db.execute("SELECT COUNT(*) FROM memories").fetchone()[0] == 1 and db.execute("SELECT COUNT(*) FROM knowledge").fetchone()[0] == 1,
      "experience operations never touched memories or knowledge")

# ------------------------------------------- SQL safety nets
print("\n== SQL safety nets ==")
check("ESCAPE" in SQL["whereTermLike"] and SQL["whereTermLike"].count("?") == 3 and SQL["whereTermLike"].count("ESCAPE") == 3,
      "term fragment has three LIKEs, three ESCAPEs and three placeholders")
for k_, v_ in SQL.items():
    if k_ != "whereTermLike" and "'" in v_:
        check(False, f"{k_} contains a literal quote (possible inlined value)")
check(all(("?" in v or k not in ("insert", "selectById", "findDuplicate")) for k, v in SQL.items()), "value-carrying statements use placeholders")
check(SQL["findDuplicate"].count("?") == 5 and "IS ?" in SQL["findDuplicate"], "duplicate query is NULL-safe (IS ?) for project and task")

# ------------------------------------------- persistence after reopening
print("\n== persistence after reopening (real file, WAL) ==")
tmp = tempfile.mkdtemp(prefix="idrici_exp_")
try:
    path = os.path.join(tmp, "idrici_brain.db")
    dbf = open_db(path); clk = Clock(); rf = Repo(dbf, clk)
    add_project(dbf, "fp"); add_task(dbf, "ft", "fp"); add_skill(dbf, "fs", "File skill")
    rf.create("persist me", "persist body", outcome="persisted", id="pk1", type="lesson", metadata={"n": 1}, project_id="fp", task_id="ft"); clk.tick()
    rf.create("status me", "status body", id="pk2"); rf.update("pk2", status="verified")
    rf.create("delete me", "delete body", id="pk3"); rf.delete("pk3", confirm=True)
    rf.create("linked", "linked body", id="pk5"); link_skill(dbf, "fs", "pk5")
    clk.tick(); rf.update("pk1", content="persist body (edited)")
    mode = dbf.execute("PRAGMA journal_mode").fetchone()[0]
    check(mode == "wal", f"file database is in WAL mode ({mode})")
    brain_id_before = dbf.execute("SELECT value FROM brain_meta WHERE key='brain_id'").fetchone()[0]
    dbf.close()
    db2 = open_db(path); r2 = Repo(db2, Clock())
    got = r2.get("pk1")
    check(got is not None and got["content"] == "persist body (edited)" and got["outcome"] == "persisted"
          and got["metadata"] == {"n": 1}, "created+updated experience survives close/reopen")
    check(got["project_id"] == "fp" and got["task_id"] == "ft", "project/task relations survive close/reopen")
    check(r2.get("pk2")["status"] == "verified", "status change survives reopen")
    check(r2.get("pk3") is None, "hard-deleted experience stays deleted after reopen")
    check(r2.skills("pk5") == ["fs"], "skill link survives reopen")
    check(r2.count() == 3, "row count after reopen is exact (3)")
    check(got["updated_at"] > got["created_at"], "dates survive reopen and stay ordered")
    check(ids(r2.search("persisted")) == ["pk1"] and ids(r2.list(project_id="fp")) == ["pk1"], "search and filters work after reopen")
    check(db2.execute("PRAGMA user_version").fetchone()[0] == len(MIGRATIONS)
          and db2.execute("SELECT COUNT(*) FROM schema_migrations").fetchone()[0] == len(MIGRATIONS),
          "reopening did not re-run or recreate the schema")
    check(db2.execute("SELECT value FROM brain_meta WHERE key='brain_id'").fetchone()[0] == brain_id_before, "brain_id is unchanged (database not recreated)")
    r2.create("added after reopen", "x", id="pk4"); db2.close()
    db3 = open_db(path)
    check(Repo(db3, Clock()).count() == 4, "writes after reopen persist across a second reopen")
    # an interrupted transaction leaves nothing behind
    db3.execute("BEGIN IMMEDIATE")
    db3.execute("INSERT INTO experiences (id, title, content) VALUES ('crash','t','c')")
    db3.close()   # closed without COMMIT
    db4 = open_db(path)
    check(Repo(db4, Clock()).get("crash") is None, "an uncommitted write is gone after closing and reopening")
    db4.close()
finally:
    shutil.rmtree(tmp, ignore_errors=True)

print()
if fails:
    print(f"{len(fails)} FAILED:")
    for f in fails: print("  -", f)
    sys.exit(1)
print("ALL CHECKS PASSED")
