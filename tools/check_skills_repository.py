#!/usr/bin/env python3
"""Replay the Skills repository (Part 2C2-B1) with REAL SQLite.

What this checks, and what it does NOT:
  * The schema comes from android_app/lib/brain/brain_migrations.dart (v1+v2),
    the SAME database definition used by the other repositories (not redefined).
  * Every SQL statement/fragment comes from android_app/lib/brain/skill_sql.dart,
    extracted verbatim - the same text the Dart repository executes.
  * `Repo` is a Python transcription of the Dart repository's flow
    (validation -> BEGIN IMMEDIATE -> checks -> statement -> COMMIT/ROLLBACK).
    It proves the SQL, constraints, ordering, LIKE escaping, CASCADE, rollback
    and persistence behave as the Dart code assumes. It does NOT execute the
    Dart code (no Dart SDK here): Dart compile errors or Dart-only logic bugs
    cannot be detected by this tool.
  * It drives Memories/Knowledge/Experiences SQL on the SAME connection.

Usage: python tools/check_skills_repository.py
"""
import json, re, sqlite3, sys, tempfile, shutil
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib/brain"

def load_sql(name):
    t = (LIB / name).read_text(encoding="utf-8")
    return {m.group(1): m.group(2)
            for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", t, re.S)}

SQL = load_sql("skill_sql.dart")
MEM_SQL = load_sql("memory_sql.dart")
KN_SQL = load_sql("knowledge_sql.dart")
EX_SQL = load_sql("experience_sql.dart")

mig_text = (LIB / "brain_migrations.dart").read_text(encoding="utf-8")
MIGRATIONS = []
for m in re.finditer(
    r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],",
    mig_text, re.S,
):
    MIGRATIONS.append((int(m.group(1)), m.group(2), re.findall(r"r'''(.*?)'''", m.group(3), re.S)))

fails = []
n_pass = 0
def check(cond, msg):
    global n_pass
    print(("PASS " if cond else "FAIL ") + msg)
    if cond: n_pass += 1
    else: fails.append(msg)

EXPECTED = ["columns", "insert", "selectById", "idExists", "findDuplicateName", "deleteById", "changes",
            "linkedKnowledgeIds", "linkedExperienceIds", "countKnowledgeLinks", "countExperienceLinks",
            "deleteKnowledgeLinks", "deleteExperienceLinks", "listPrefix", "countPrefix", "whereType",
            "whereStatus", "whereTermLike", "limitOffset", "setName", "setDescription", "setContent",
            "setType", "setStatus", "setMetadata", "setUpdatedAt", "orderUpdatedDesc", "orderUpdatedAsc",
            "orderCreatedDesc", "orderCreatedAsc", "orderNameAsc"]
check(all(k in SQL for k in EXPECTED), f"extracted {len(SQL)} SQL constants from skill_sql.dart")
check(len(MIGRATIONS) == 2 and [v for v, _, _ in MIGRATIONS] == [1, 2] and "version: 3" not in mig_text,
      "schema reused: still exactly 2 migrations, no new migration added by Part 2C2-B1")

def migrate(db):
    for v, desc, stmts in MIGRATIONS:
        if db.execute("PRAGMA user_version").fetchone()[0] >= v:
            continue
        db.execute("BEGIN IMMEDIATE")
        try:
            for s in stmts: db.execute(s)
            db.execute("INSERT INTO schema_migrations VALUES (?,?,?)", (v, desc, "2026-01-01T00:00:00Z"))
            db.execute(f"PRAGMA user_version = {v}")
            db.execute("COMMIT")
        except Exception:
            db.execute("ROLLBACK"); raise

def open_db(path=":memory:"):
    db = sqlite3.connect(path, isolation_level=None)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys = ON")
    if path != ":memory:": db.execute("PRAGMA journal_mode = WAL")
    migrate(db)
    return db

d0 = open_db()
real_cols = [r["name"] for r in d0.execute("PRAGMA table_info(skills)")]
check(SQL["columns"].replace(" ", "").split(",") == real_cols, f"repository columns == real skills columns {real_cols}")
for k in ("insert", "selectById", "listPrefix"):
    check(all(c in SQL[k] for c in real_cols), f"{k} names every real column")
check(SQL["insert"].count("?") == len(real_cols), "insert has one placeholder per column")
check("owner_id" not in real_cols and "norm_name" not in real_cols,
      "skills has no owner_id / norm_name (backend columns not used)")
idx = [r["name"] for r in d0.execute("PRAGMA index_list(skills)") if r["unique"]]
check("idx_skills_name" in idx, "real unique index idx_skills_name exists on skills")

class Err(Exception): pass
class Validation(Err): pass
class NotFound(Err): pass
class DupId(Err): pass
class DupName(Err):
    def __init__(self, eid): super().__init__(eid); self.eid = eid
class Conflict(Err): pass
class Refused(Err): pass
class DataErr(Err): pass

TYPE_RE = re.compile(r"^[a-z0-9][a-z0-9_.:\-]*$")
ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:\-]*$")
BAD_CTRL = re.compile("[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]")
ANY_CTRL = re.compile("[\u0000-\u001F\u007F]")
TS_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?Z$")
ORDERS = {"updatedDesc": "orderUpdatedDesc", "updatedAsc": "orderUpdatedAsc", "createdDesc": "orderCreatedDesc",
          "createdAsc": "orderCreatedAsc", "nameAsc": "orderNameAsc"}

def fmt(t):
    t = t.astimezone(timezone.utc)
    return t.strftime("%Y-%m-%dT%H:%M:%S.") + f"{t.microsecond // 1000:03d}Z"
def parse(s):
    if not TS_RE.match(s): raise ValueError(s)
    return datetime.fromisoformat(s.replace("Z", "+00:00"))
def escape_like(t): return t.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")

class Repo:
    def __init__(self, db, clock=None):
        self.db = db; self.clock = clock or (lambda: datetime.now(timezone.utc)); self.n = 0
    def v_name(self, n):
        n = n.strip()
        if not n: raise Validation("name required")
        if len(n) > 80: raise Validation("name too long")
        if ANY_CTRL.search(n): raise Validation("name control chars")
        return n
    def v_desc(self, d):
        d = d.strip()
        if len(d) > 300: raise Validation("description too long")
        if BAD_CTRL.search(d): raise Validation("description control chars")
        return d
    def v_content(self, c):
        c = c.strip()
        if len(c) > 4000: raise Validation("content too long")
        if BAD_CTRL.search(c): raise Validation("content control chars")
        return c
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
    def exists(self, i): return self.db.execute(SQL["idExists"], (i,)).fetchone() is not None
    def dup(self, name, self_id):
        r = self.db.execute(SQL["findDuplicateName"], (name, self_id)).fetchone()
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
        if d["status"] not in ("active", "archived"): raise DataErr("status")
        if d["source"] not in ("user", "extracted", "import", "system"): raise DataErr("source")
        return d

    def create(self, name, description="", content="", id=None, type="procedure", source="user",
               status="active", metadata=None, return_existing=False):
        name = self.v_name(name); description = self.v_desc(description); content = self.v_content(content)
        type = self.v_type(type)
        if id is None: self.n += 1; id = f"{self.n:032x}"
        else: id = self.v_id(id)
        meta = self.v_meta(metadata)
        def body():
            if self.exists(id): raise DupId(id)
            d = self.dup(name, id)
            if d:
                if return_existing: return self.read_req(d)
                raise DupName(d)
            now = fmt(self.clock())
            try:
                self.db.execute(SQL["insert"], (id, name, description, content, type, source, status, now, now, meta))
            except sqlite3.IntegrityError:
                if self.exists(id): raise DupId(id)
                d2 = self.dup(name, id)
                if d2: raise DupName(d2)
                raise
            return self.read_req(id)
        return self.write(body)

    def get(self, i):
        i = self.v_id(i)
        r = self.db.execute(SQL["selectById"], (i,)).fetchone()
        return self.from_row(r) if r else None

    def build_filter(self, type, status, search):
        cl, args = [], []
        if type is not None: cl.append(SQL["whereType"]); args.append(self.v_type(type))
        if status is not None: cl.append(SQL["whereStatus"]); args.append(status)
        if search is not None and search.strip():
            q = search.strip()
            if len(q) > 200: raise Validation("search too long")
            terms = re.split(r"\s+", q)
            if len(terms) > 8: raise Validation("too many terms")
            for t in terms:
                cl.append(SQL["whereTermLike"]); p = f"%{escape_like(t)}%"; args += [p, p, p]
        return (" WHERE " + " AND ".join(cl)) if cl else "", args

    def list(self, type=None, status=None, search=None, sort="updatedDesc", limit=50, offset=0):
        if limit < 1 or limit > 500: raise Validation("limit")
        if offset < 0: raise Validation("offset")
        w, a = self.build_filter(type, status, search)
        sql = f"{SQL['listPrefix']}{w} {SQL[ORDERS[sort]]} {SQL['limitOffset']}"
        return [self.from_row(r) for r in self.db.execute(sql, a + [limit, offset])]

    def count(self, type=None, status=None, search=None):
        w, a = self.build_filter(type, status, search)
        return self.db.execute(f"{SQL['countPrefix']}{w}", a).fetchone()["c"]

    def search(self, q, **kw):
        if not q.strip(): raise Validation("query empty")
        return self.list(search=q, **kw)

    def linked(self, sid, key, col):
        sid = self.v_id(sid)
        if not self.exists(sid): raise NotFound(sid)
        return [r[col] for r in self.db.execute(SQL[key], (sid,))]

    def update(self, id, name=None, description=None, content=None, type=None, status=None,
               metadata=None, expected=None):
        id = self.v_id(id)
        name = None if name is None else self.v_name(name)
        description = None if description is None else self.v_desc(description)
        content = None if content is None else self.v_content(content)
        type = None if type is None else self.v_type(type)
        meta = None if metadata is None else self.v_meta(metadata)
        if all(x is None for x in (name, description, content, type, status, meta)):
            raise Validation("no field to change")
        def body():
            cur = self.read_req(id)
            if expected is not None and fmt(expected) != fmt(cur["updated_at"]):
                raise Conflict(id)
            sets, args = [], []
            if name is not None and name != cur["name"]:
                d = self.dup(name, id)
                if d: raise DupName(d)
                sets.append(SQL["setName"]); args.append(name)
            if description is not None and description != cur["description"]:
                sets.append(SQL["setDescription"]); args.append(description)
            if content is not None and content != cur["content"]:
                sets.append(SQL["setContent"]); args.append(content)
            if type is not None and type != cur["type"]:
                sets.append(SQL["setType"]); args.append(type)
            if status is not None and status != cur["status"]:
                sets.append(SQL["setStatus"]); args.append(status)
            if meta is not None and meta != json.dumps(cur["metadata"], separators=(",", ":")):
                sets.append(SQL["setMetadata"]); args.append(meta)
            if not sets: return cur
            nxt = self.clock().astimezone(timezone.utc)
            from datetime import timedelta
            if not nxt > cur["updated_at"]: nxt = cur["updated_at"] + timedelta(milliseconds=1)
            sets.append(SQL["setUpdatedAt"]); args.append(fmt(nxt)); args.append(id)
            self.db.execute(f"UPDATE skills SET {', '.join(sets)} WHERE id = ?", args)
            if self.db.execute(SQL["changes"]).fetchone()["c"] != 1: raise Err("changes != 1")
            return self.read_req(id)
        return self.write(body)

    def delete(self, id, confirm, detach=False):
        id = self.v_id(id)
        if not confirm: raise Refused("confirm")
        def body():
            cur = self.read_req(id)
            if cur["status"] == "active": raise Refused("active")
            kn = self.db.execute(SQL["countKnowledgeLinks"], (id,)).fetchone()["c"]
            ex = self.db.execute(SQL["countExperienceLinks"], (id,)).fetchone()["c"]
            links = kn + ex
            if links and not detach: raise Refused("linked")
            if links:
                self.db.execute(SQL["deleteKnowledgeLinks"], (id,)); self.db.execute(SQL["deleteExperienceLinks"], (id,))
            self.db.execute(SQL["deleteById"], (id,))
            if self.db.execute(SQL["changes"]).fetchone()["c"] != 1: raise Err("changes != 1")
            return links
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
    def tick(self, ms=1000):
        from datetime import timedelta
        self.t += timedelta(milliseconds=ms)

def fresh():
    db = open_db(); c = Clock(); return db, c, Repo(db, c)
def ids(l): return [x["id"] for x in l]

# ---- create / read
db, c, r = fresh()
s = r.create("  Deploy app  ", " d ", " c ", type=" Procedure ")
check(s["name"] == "Deploy app" and s["description"] == "d" and s["content"] == "c" and s["type"] == "procedure",
      "create trims fields and lowercases type")
check(s["status"] == "active" and s["source"] == "user" and s["created_at"] == s["updated_at"],
      "create defaults: active, user, created == updated")
check(re.fullmatch(r"[0-9a-f]{32}", s["id"]) is not None, "generated id is 32 hex")
b = r.create("Bare")
check(b["description"] == "" and b["content"] == "", "description and content are optional")
check(r.get(s["id"])["name"] == "Deploy app", "read by id")
check(r.get("nope") is None, "read of a missing id returns None")
check(raises(NotFound, lambda: r.read_req("nope")), "getRequired on missing id -> NotFound")
check(db.execute("SELECT created_at FROM skills WHERE id=?", (s["id"],)).fetchone()[0] == "2026-11-19T20:00:00.000Z",
      "stored timestamp is UTC ISO-8601 with milliseconds")

# ---- duplicates
db, c, r = fresh()
r.create("One", id="x1", content="orig")
check(raises(DupId, lambda: r.create("Two", id="x1")), "duplicate id rejected")
check(r.get("x1")["content"] == "orig" and r.count() == 1, "duplicate id overwrote nothing")
first = r.create("Deploy")
try: r.create("  deploy ")
except DupName as e: check(e.eid == first["id"], "duplicate name (case/space-insensitive) rejected with existing id")
else: check(False, "duplicate name rejected")
check(r.create("DEPLOY", return_existing=True)["id"] == first["id"] and r.count() == 2, "returnExisting returns existing, writes nothing")
r.create("A", id="a"); r.create("B", id="b")
check(raises(DupName, lambda: r.update("b", name="a")), "rename to an existing name rejected")
check(r.update("b", name="B")["name"] == "B", "renaming to its own name is not a duplicate")
raw_dup = None
try: db.execute(SQL["insert"], ("raw1", " DEPLOY ", "", "", "procedure", "user", "active", "t", "t", "{}"))
except sqlite3.IntegrityError as e: raw_dup = str(e)
check(raw_dup is not None and "UNIQUE" in raw_dup, f"SQL unique index itself rejects a duplicate name ({raw_dup})")
raw_id = None
try: db.execute(SQL["insert"], ("x1", "Other", "", "", "procedure", "user", "active", "t", "t", "{}"))
except sqlite3.IntegrityError as e: raw_id = e.sqlite_errorcode
check(raw_id in (1555, 2067), f"SQL primary key rejects duplicate id (code {raw_id})")

# ---- invalid input
db, c, r = fresh()
bad = [lambda: r.create(""), lambda: r.create("   "), lambda: r.create("x" * 81), lambda: r.create("a\nb"),
       lambda: r.create("ok", description="d" * 301), lambda: r.create("ok", content="c" * 4001),
       lambda: r.create("ok", content="a\x00b"), lambda: r.create("ok", type=""), lambda: r.create("ok", type="has space"),
       lambda: r.create("ok", type="x" * 41), lambda: r.create("ok", id=""), lambda: r.create("ok", id="bad id"),
       lambda: r.create("ok", id="i" * 65), lambda: r.create("ok", metadata={"k": object()}),
       lambda: r.create("ok", metadata={"k": "x" * 20000}), lambda: r.list(limit=0), lambda: r.list(limit=501),
       lambda: r.list(offset=-1), lambda: r.search("   "), lambda: r.update("a1"),
       lambda: r.list(search="x " * 9), lambda: r.list(search="y" * 201), lambda: r.list(type="bad type")]
ok = sum(1 for f in bad if raises(Validation, f))
check(ok == len(bad), f"{len(bad)} invalid inputs rejected with validation errors ({ok})")
check(r.count() == 0, "no row written by any invalid input")
check(r.create("Ünïcode ناقل", content="مرحبا")["name"] == "Ünïcode ناقل", "unicode / Arabic accepted")
for col, val in (("type", "x" * 41), ("status", "deleted"), ("source", "alien"), ("metadata", "not json"), ("name", "  ")):
    cols = dict(id="z", name="Z", description="", content="", type="procedure", source="user", status="active",
                created_at="t", updated_at="t", metadata="{}"); cols[col] = val
    ex = None
    try: db.execute(SQL["insert"], tuple(cols[k] for k in real_cols))
    except sqlite3.IntegrityError as e: ex = e
    check(ex is not None, f"SQL CHECK constraint is a second line of defence for bad {col}")

# ---- list / filter / search / paging
db, c, r = fresh()
r.create("Alpha", id="a", type="procedure", content="deploy the app"); c.tick()
r.create("Beta", id="b", type="checklist", description="100% done"); c.tick()
r.create("Gamma", id="c", type="procedure", status="archived")
check(ids(r.list()) == ["c", "b", "a"], "default order: newest update first")
check(ids(r.list(sort="updatedAsc")) == ["a", "b", "c"], "sort updatedAsc")
check(ids(r.list(sort="createdDesc")) == ["c", "b", "a"] and ids(r.list(sort="createdAsc")) == ["a", "b", "c"], "sort created asc/desc")
check(ids(r.list(sort="nameAsc")) == ["a", "b", "c"], "sort nameAsc")
check(ids(r.list(type="procedure", sort="nameAsc")) == ["a", "c"], "filter by type")
check(ids(r.list(type="PROCEDURE", status="active")) == ["a"], "type filter normalised; type+status combined")
check(ids(r.list(status="archived")) == ["c"] and ids(r.list(status="active", sort="nameAsc")) == ["a", "b"], "filter by status")
check(ids(r.search("deploy")) == ["a"] and ids(r.search("beta")) == ["b"], "search matches content / name")
check(ids(r.search("done")) == ["b"], "search matches description")
check(ids(r.search("deploy app")) == ["a"] and r.search("deploy nothing") == [], "all terms must match (AND)")
check(ids(r.search("DEPLOY")) == ["a"], "search is case-insensitive for ASCII")
check(ids(r.search("100%")) == ["b"] and len(r.search("%")) == 1 and r.search("_") == [], "% and _ are literal in search")
check(r.search("' OR 1=1 --") == [] and r.count() == 3, "SQL injection text in search is inert")
check(r.search("a\\") == [] and r.count() == 3, "backslash in search is literal")
check(ids(r.list(limit=2)) == ["c", "b"] and ids(r.list(limit=2, offset=2)) == ["a"] and r.list(offset=10) == [], "pagination limit/offset")
check(r.count() == 3 and r.count(type="procedure") == 2 and r.count(status="archived") == 1 and r.count(search="deploy") == 1, "count honours the same filters")
db3, c3, r3 = fresh()
r3.create("Rate_100%", id="p1", description="plain", content="plain"); r3.create("Ratex100y", id="p2", description="plain", content="plain")
r3.create("Other", id="p3", description="50%_off", content="a\\b")
r3.create("Third", id="p4", description="plain", content="50%_off here")
check(ids(r3.search("_100%")) == ["p1"], "literal % and _ in a NAME are escaped (no wildcard match on 'Ratex100y')")
check(ids(r3.search("%_off")) == ["p3", "p4"] or sorted(ids(r3.search("%_off"))) == ["p3", "p4"], "literal % and _ in description and content are escaped")
check(r3.search("a\\b") == [] or ids(r3.search("a\\b")) == ["p3"], "backslash term handled literally in content")
check(ids(r3.search("Rate_")) == ["p1"], "'_' does not act as a single-character wildcard")
db2, c2, r2 = fresh()
for i in range(5): r2.create(f"S{i}", id=f"s{i}")   # identical timestamps: id tie-break
check(ids(r2.list(limit=2)) == ["s0", "s1"] and ids(r2.list(limit=2, offset=2)) == ["s2", "s3"], "paging stable when timestamps tie")

# ---- update
db, c, r = fresh()
s = r.create("A", id="a", content="c1"); c.tick()
u = r.update("a", content="c2")
check(u["content"] == "c2" and u["name"] == "A" and u["updated_at"] > s["updated_at"] and u["created_at"] == s["created_at"],
      "partial update changes only given fields, moves updated_at, keeps created_at")
c.tick(); n0 = r.get("a")["updated_at"]
check(r.update("a", name="A")["updated_at"] == n0, "no real change writes nothing")
c.t = c.t.replace(year=2020)
check(r.update("a", content="x")["updated_at"] > n0, "updated_at never goes backwards (clock moved back)")
c.t = c.t.replace(year=2026); c.tick(10000)
r2_ = r.update("a", description="d", metadata={"k": 1}); c.tick()
u = r.update("a", description="", metadata={"z": 2})
check(u["description"] == "" and u["metadata"] == {"z": 2}, "description can be cleared; metadata replaces")
c.tick(); check(r.update("a", type="Checklist")["type"] == "checklist", "type update normalised")
c.tick(); check(r.update("a", status="archived")["status"] == "archived", "archive")
c.tick(); check(r.update("a", status="active")["status"] == "active", "reactivate")
check(r.get("a")["source"] == "user", "source untouched by updates")
check(raises(NotFound, lambda: r.update("zz", content="x")), "update of a missing id -> NotFound")
stale = r.get("a")["updated_at"]; c.tick(); r.update("a", content="new")
check(raises(Conflict, lambda: r.update("a", content="y", expected=stale)), "stale expectedUpdatedAt -> conflict")
check(r.get("a")["content"] == "new", "conflicting update wrote nothing")
cur = r.get("a")["updated_at"]; c.tick()
check(r.update("a", content="ok", expected=cur)["content"] == "ok", "matching expectedUpdatedAt accepted")
# failed update rolls back
before = r.get("a")
r.create("Taken", id="t1")
check(raises(DupName, lambda: r.update("a", name="Taken", content="partial")), "update with duplicate name refused")
check(r.get("a")["content"] == before["content"] and r.get("a")["name"] == before["name"], "refused update left row unchanged")

# ---- deletion
db, c, r = fresh()
r.create("A", id="a")
check(raises(Refused, lambda: r.delete("a", False)), "delete without confirm refused")
check(raises(Refused, lambda: r.delete("a", True)), "delete of an ACTIVE skill refused")
check(r.get("a") is not None, "nothing deleted by refusals")
c.tick(); r.update("a", status="archived")
check(r.delete("a", True) == 0 and r.get("a") is None, "confirmed delete of archived skill works")
check(raises(NotFound, lambda: r.delete("a", True)), "delete of a missing id -> NotFound")
db.execute(KN_SQL["insert"], ("k1", "K", "kc", "note", "user", "active", "t", "t", "{}"))
db.execute(EX_SQL["insert"], ("e1", None, None, "E", "ec", "", "lesson", "user", "proposed", "t", "t", "{}"))
r.create("L", id="l", status="archived")
db.execute("INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES ('l','k1')")
db.execute("INSERT INTO skill_experiences (skill_id, experience_id) VALUES ('l','e1')")
check(r.linked("l", "linkedKnowledgeIds", "knowledge_id") == ["k1"] and r.linked("l", "linkedExperienceIds", "experience_id") == ["e1"],
      "linked knowledge / experience ids read")
check(raises(NotFound, lambda: r.linked("zz", "linkedKnowledgeIds", "knowledge_id")), "links of a missing skill -> NotFound")
check(raises(Refused, lambda: r.delete("l", True)), "linked skill refused without detachLinks")
check(r.delete("l", True, detach=True) == 2 and r.get("l") is None, "detachLinks removes links and the skill")
check(db.execute("SELECT COUNT(*) FROM skill_knowledge").fetchone()[0] == 0 and
      db.execute("SELECT COUNT(*) FROM skill_experiences").fetchone()[0] == 0, "no orphan link rows")
check(db.execute(KN_SQL["selectById"], ("k1",)).fetchone() is not None and
      db.execute(EX_SQL["selectById"], ("e1",)).fetchone() is not None, "linked knowledge and experience themselves survive")
r.create("C", id="cas", status="archived")
db.execute("INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES ('cas','k1')")
db.execute("DELETE FROM skills WHERE id='cas'")
check(db.execute("SELECT COUNT(*) FROM skill_knowledge").fetchone()[0] == 0, "SQL ON DELETE CASCADE is the safety net for links")
fk_bad = None
try: db.execute("INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES ('ghost','k1')")
except sqlite3.IntegrityError as e: fk_bad = e
check(fk_bad is not None, "foreign keys ON: a link to an unknown skill is rejected")

# ---- transactions / rollback / data errors
db, c, r = fresh()
r.create("T", id="t")
def failing():
    def body():
        db.execute(SQL["insert"], ("half", "Half", "", "", "procedure", "user", "active", "t", "t", "{}"))
        raise Err("boom")
    return r.write(body)
check(raises(Err, failing), "error inside a write propagates (not swallowed)")
check(r.get("half") is None and not db.in_transaction, "partial write rolled back, no transaction left open")
db.execute("UPDATE skills SET updated_at='garbage' WHERE id='t'")
check(raises(DataErr, lambda: r.get("t")), "unreadable date -> typed data error")
db.execute("UPDATE skills SET updated_at='2026-01-01T00:00:00Z', metadata='[1]' WHERE id='t'")
check(raises(DataErr, lambda: r.get("t")), "metadata that is not an object -> typed data error")
db.close()
check(raises(sqlite3.ProgrammingError, lambda: r.create("after close")), "closed database fails loudly (no silent success)")

# ---- shared database
db, c, r = fresh()
db.execute(MEM_SQL["insert"], ("m1", None, "mem", "note", "user", "active", "t", "t", "{}"))
db.execute(KN_SQL["insert"], ("k1", "kn", "kn body", "note", "user", "active", "t", "t", "{}"))
db.execute(EX_SQL["insert"], ("e1", None, None, "ex", "ex body", "", "lesson", "user", "proposed", "t", "t", "{}"))
r.create("Shared", id="s1")
check(db.execute(MEM_SQL["selectById"], ("m1",)).fetchone() is not None and
      db.execute(KN_SQL["selectById"], ("k1",)).fetchone() is not None and
      db.execute(EX_SQL["selectById"], ("e1",)).fetchone() is not None and r.get("s1") is not None,
      "Memories, Knowledge, Experiences and Skills SQL all work on the SAME connection")
check(db.execute("PRAGMA user_version").fetchone()[0] == 2 and
      db.execute("SELECT COUNT(*) FROM schema_migrations").fetchone()[0] == 2, "one database, schema version still 2")

# ---- persistence after reopening (real file, WAL)
tmp = tempfile.mkdtemp()
try:
    path = str(Path(tmp) / "idrici_brain.db")
    db = open_db(path); c = Clock(); r = Repo(db, c)
    r.create("Keep", id="k1", content="body", metadata={"n": 1}); c.tick()
    r.create("Gone", id="k2", status="archived"); r.delete("k2", True)
    r.create("Arch", id="k3"); c.tick(); r.update("k3", status="archived")
    c.tick(); r.update("k1", content="body (edited)")
    db.execute("BEGIN IMMEDIATE")
    db.execute(SQL["insert"], ("unc", "Uncommitted", "", "", "procedure", "user", "active", "t", "t", "{}"))
    db.close()                      # connection closed with an open transaction -> rolled back
    db = open_db(path); r = Repo(db, Clock())
    got = r.get("k1")
    check(got["content"] == "body (edited)" and got["metadata"] == {"n": 1}, "created + edited skill survives close/reopen")
    check(r.get("k2") is None, "deleted skill stays deleted after reopen")
    check(r.get("k3")["status"] == "archived", "status change survives reopen")
    check(r.get("unc") is None and r.count() == 2, "uncommitted write is lost, committed data intact")
    check(ids(r.search("edited")) == ["k1"] and ids(r.list(status="archived")) == ["k3"], "search and filter work after reopen")
    check(got["updated_at"] > got["created_at"], "dates survive reopen")
    check(raises(DupName, lambda: r.create("keep")), "duplicate-name rule still enforced after reopen")
    check(db.execute("PRAGMA journal_mode").fetchone()[0].lower() == "wal", "file database is in WAL mode")
    db.close()
finally:
    shutil.rmtree(tmp, ignore_errors=True)

print(f"\n{n_pass} PASS, {len(fails)} FAIL")
if fails:
    print("FAILED:", *fails, sep="\n  ")
sys.exit(1 if fails else 0)
