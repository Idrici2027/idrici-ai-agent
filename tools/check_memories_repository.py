#!/usr/bin/env python3
"""Replay the Memories repository (Part 2C1-A) with REAL SQLite.

What this checks, and what it does NOT:
  * The schema comes from android_app/lib/brain/brain_migrations.dart (v1+v2).
  * Every SQL statement/fragment comes from android_app/lib/brain/memory_sql.dart,
    extracted verbatim — the same text the Dart repository executes.
  * `Repo` below is a small Python transcription of the Dart repository's flow
    (validation -> BEGIN IMMEDIATE -> checks -> statement -> COMMIT/ROLLBACK).
    It proves the SQL, constraints, ordering, LIKE escaping, cascade, rollback and
    persistence behave as the Dart code assumes. It does NOT execute the Dart
    code itself (no Dart SDK here): Dart compile errors or Dart-only logic bugs
    cannot be detected by this tool.

Usage: python tools/check_memories_repository.py
"""
import json
import os
import re
import shutil
import sqlite3
import sys
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib/brain"

# ---------------------------------------------------------------- extraction
sql_text = (LIB / "memory_sql.dart").read_text(encoding="utf-8")
SQL = {m.group(1): m.group(2)
       for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", sql_text, re.S)}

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

EXPECTED = ["columns", "insert", "selectById", "idExists", "projectExists", "findDuplicate",
            "countLinks", "deleteById", "changes", "listPrefix", "countPrefix", "whereType",
            "whereStatus", "whereProject", "whereContentLike", "limitOffset", "setContent",
            "setType", "setStatus", "setProject", "setMetadata", "setUpdatedAt",
            "orderUpdatedDesc", "orderUpdatedAsc", "orderCreatedDesc", "orderCreatedAsc"]
check(all(k in SQL for k in EXPECTED), f"extracted {len(SQL)} SQL constants from memory_sql.dart")
check(len(MIGRATIONS) >= 2 and [v for v, _, _ in MIGRATIONS] == list(range(1, len(MIGRATIONS) + 1)),
      f"extracted {len(MIGRATIONS)} migrations (schema reused, not redefined)")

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

# the SQL's columns must be exactly the real table's columns
d0 = open_db()
real_cols = [r["name"] for r in d0.execute("PRAGMA table_info(memories)")]
check(SQL["columns"].replace(" ", "").split(",") == real_cols,
      f"repository columns == real memories columns {real_cols}")
for k in ("insert", "selectById", "listPrefix"):
    check(all(c in SQL[k] for c in real_cols), f"{k} names every real column")

# ------------------------------------------------------------ Repo (mirror)
class Err(Exception):
    pass
class Validation(Err): pass
class NotFound(Err): pass
class DupId(Err): pass
class DupContent(Err):
    def __init__(self, eid): super().__init__(eid); self.eid = eid
class Conflict(Err): pass
class Refused(Err): pass
class DataErr(Err): pass

TYPE_RE = re.compile(r"^[a-z0-9][a-z0-9_.:\-]*$")
ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:\-]*$")
BAD_CTRL = re.compile("[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]")
TS_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?Z$")
ORDERS = {"updatedDesc": "orderUpdatedDesc", "updatedAsc": "orderUpdatedAsc",
          "createdDesc": "orderCreatedDesc", "createdAsc": "orderCreatedAsc"}

def fmt(t):
    t = t.astimezone(timezone.utc)
    return t.strftime("%Y-%m-%dT%H:%M:%S.") + f"{t.microsecond // 1000:03d}Z"

def parse(s):
    if not TS_RE.match(s):
        raise ValueError(s)
    return datetime.fromisoformat(s.replace("Z", "+00:00"))

def escape_like(t):
    return t.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")

class Repo:
    def __init__(self, db, clock=None):
        self.db = db
        self.clock = clock or (lambda: datetime.now(timezone.utc))
        self.n = 0

    # validation
    def v_content(self, c):
        c = c.strip()
        if not c: raise Validation("content required")
        if len(c) > 2000: raise Validation("content too long")
        if BAD_CTRL.search(c): raise Validation("control chars")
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

    # transaction
    def write(self, fn):
        self.db.execute("BEGIN IMMEDIATE")
        try:
            r = fn()
            self.db.execute("COMMIT")
            return r
        except Exception:
            try: self.db.execute("ROLLBACK")
            except Exception: pass
            raise

    def exists(self, sql, i): return self.db.execute(sql, (i,)).fetchone() is not None
    def dup(self, content, project, self_id):
        r = self.db.execute(SQL["findDuplicate"], (content, project, self_id)).fetchone()
        return r["id"] if r else None
    def read_req(self, i):
        r = self.db.execute(SQL["selectById"], (i,)).fetchone()
        if not r: raise NotFound(i)
        return self.from_row(r)
    def from_row(self, r):
        d = dict(r)
        try:
            d["created_at"] = parse(d["created_at"]); d["updated_at"] = parse(d["updated_at"])
        except ValueError: raise DataErr("bad date")
        try: d["metadata"] = json.loads(d["metadata"])
        except ValueError: raise DataErr("bad metadata")
        if not isinstance(d["metadata"], dict): raise DataErr("metadata not object")
        return d

    def create(self, content, id=None, type="note", source="user", status="active",
               project_id=None, metadata=None, return_existing=False):
        content = self.v_content(content); type = self.v_type(type)
        if id is None:
            self.n += 1; id = f"{self.n:032x}"
        else: id = self.v_id(id)
        project_id = None if project_id is None else self.v_id(project_id)
        meta = self.v_meta(metadata)
        def body():
            if self.exists(SQL["idExists"], id): raise DupId(id)
            if project_id and not self.exists(SQL["projectExists"], project_id): raise Validation("project")
            d = self.dup(content, project_id, id)
            if d:
                if return_existing: return self.read_req(d)
                raise DupContent(d)
            now = fmt(self.clock())
            self.db.execute(SQL["insert"], (id, project_id, content, type, source, status, now, now, meta))
            return self.read_req(id)
        return self.write(body)

    def get(self, i):
        r = self.db.execute(SQL["selectById"], (self.v_id(i),)).fetchone()
        return self.from_row(r) if r else None

    def filt(self, type, status, project_id, search):
        cl, args = [], []
        if type is not None: cl.append(SQL["whereType"]); args.append(self.v_type(type))
        if status is not None: cl.append(SQL["whereStatus"]); args.append(status)
        if project_id is not None: cl.append(SQL["whereProject"]); args.append(self.v_id(project_id))
        if search is not None and search.strip():
            q = search.strip()
            if len(q) > 200: raise Validation("search long")
            terms = re.split(r"\s+", q)
            if len(terms) > 8: raise Validation("too many terms")
            for t in terms:
                cl.append(SQL["whereContentLike"]); args.append("%" + escape_like(t) + "%")
        return ((" WHERE " + " AND ".join(cl)) if cl else ""), args

    def list(self, type=None, status=None, project_id=None, search=None,
             sort="updatedDesc", limit=50, offset=0):
        if limit < 1 or limit > 500: raise Validation("limit")
        if offset < 0: raise Validation("offset")
        w, a = self.filt(type, status, project_id, search)
        sql = SQL["listPrefix"] + w + " " + SQL[ORDERS[sort]] + " " + SQL["limitOffset"]
        return [self.from_row(r) for r in self.db.execute(sql, a + [limit, offset])]

    def count(self, **kw):
        w, a = self.filt(kw.get("type"), kw.get("status"), kw.get("project_id"), kw.get("search"))
        return self.db.execute(SQL["countPrefix"] + w, a).fetchone()["c"]

    def search(self, q, **kw):
        if not q.strip(): raise Validation("query empty")
        return self.list(search=q, **kw)

    def update(self, id, content=None, type=None, status=None, project_id=None,
               clear_project=False, metadata=None, expected_updated_at=None):
        id = self.v_id(id)
        if project_id is not None and clear_project: raise Validation("both")
        content = None if content is None else self.v_content(content)
        type = None if type is None else self.v_type(type)
        project_id = None if project_id is None else self.v_id(project_id)
        meta = None if metadata is None else self.v_meta(metadata)
        if all(x is None for x in (content, type, status, project_id, meta)) and not clear_project:
            raise Validation("no field")
        def body():
            cur = self.read_req(id)
            if expected_updated_at is not None and fmt(expected_updated_at) != fmt(cur["updated_at"]):
                raise Conflict(id)
            newp = None if clear_project else (project_id if project_id is not None else cur["project_id"])
            if project_id is not None and project_id != cur["project_id"] and not self.exists(SQL["projectExists"], project_id):
                raise Validation("project")
            sets, args, changed = [], [], False
            if content is not None and content != cur["content"]:
                d = self.dup(content, newp, id)
                if d: raise DupContent(d)
                sets.append(SQL["setContent"]); args.append(content); changed = True
            if type is not None and type != cur["type"]:
                sets.append(SQL["setType"]); args.append(type); changed = True
            if status is not None and status != cur["status"]:
                sets.append(SQL["setStatus"]); args.append(status); changed = True
            if newp != cur["project_id"]:
                d = self.dup(content or cur["content"], newp, id)
                if d: raise DupContent(d)
                sets.append(SQL["setProject"]); args.append(newp); changed = True
            if meta is not None and meta != json.dumps(cur["metadata"], separators=(",", ":")):
                sets.append(SQL["setMetadata"]); args.append(meta); changed = True
            if not changed: return cur
            nxt = self.clock().astimezone(timezone.utc)
            if not nxt > cur["updated_at"]: nxt = cur["updated_at"] + timedelta(milliseconds=1)
            sets.append(SQL["setUpdatedAt"]); args.append(fmt(nxt)); args.append(id)
            self.db.execute("UPDATE memories SET " + ", ".join(sets) + " WHERE id = ?", args)
            if self.db.execute(SQL["changes"]).fetchone()["c"] != 1: raise Err("changes != 1")
            return self.read_req(id)
        return self.write(body)

    def delete(self, id, confirm, detach_links=False):
        id = self.v_id(id)
        if not confirm: raise Refused("confirm")
        def body():
            cur = self.read_req(id)
            if cur["status"] != "archived": raise Refused("archive first")
            links = self.db.execute(SQL["countLinks"], (id,)).fetchone()["c"]
            if links and not detach_links: raise Refused("linked")
            self.db.execute(SQL["deleteById"], (id,))
            if self.db.execute(SQL["changes"]).fetchone()["c"] != 1: raise Err("changes != 1")
            return links
        return self.write(body)

def raises(exc, fn):
    try:
        fn()
    except exc:
        return True
    except Exception as e:
        print("   unexpected:", type(e).__name__, e)
        return False
    return False

# ------------------------------------------------------------------- tests
class Clock:
    def __init__(self): self.t = datetime(2026, 11, 19, 20, 0, 0, tzinfo=timezone.utc)
    def __call__(self): return self.t
    def tick(self, ms=1000): self.t += timedelta(milliseconds=ms)

def fresh():
    clk = Clock()
    db = open_db()
    return db, Repo(db, clk), clk

print("\n== create ==")
db, r, clk = fresh()
m = r.create("  The user prefers Arabic  ", type=" Preference ", metadata={"k": [1, 2]})
check(m["content"] == "The user prefers Arabic" and m["type"] == "preference",
      "create trims content, normalises type")
check(re.fullmatch(r"[0-9a-f]{32}", m["id"]) is not None, "generated id is 32 hex")
check(m["status"] == "active" and m["source"] == "user" and m["metadata"] == {"k": [1, 2]},
      "defaults: status active, source user, metadata stored")
check(m["created_at"] == m["updated_at"], "created_at == updated_at on create")
raw = db.execute("SELECT created_at FROM memories").fetchone()[0]
check(raw == "2026-11-19T20:00:00.000Z", f"stored timestamp is UTC ISO-8601 with ms ({raw})")
check(r.create("x", id="custom-1")["id"] == "custom-1", "caller-supplied id is honoured")
p = db.execute("INSERT INTO projects (id, name) VALUES ('p1','Proj')")
check(r.create("in project", project_id="p1")["project_id"] == "p1", "create with existing project")
check(r.create("arabic: الذاكرة", type="note")["content"] == "arabic: الذاكرة", "Arabic text round-trips")

print("\n== read ==")
db, r, clk = fresh()
a = r.create("alpha", id="a1")
check(r.get("a1")["content"] == "alpha", "read by id")
check(r.get("missing") is None, "read of unknown id returns none")
check(raises(NotFound, lambda: r.read_req("missing")), "required read of unknown id raises NotFound")
check(raises(Validation, lambda: r.get("  ")), "read with blank id is a validation error")

print("\n== list / sort / paging ==")
db, r, clk = fresh()
for i in range(5):
    r.create(f"item {i}", id=f"m{i}"); clk.tick()
ids = [x["id"] for x in r.list()]
check(ids == ["m4", "m3", "m2", "m1", "m0"], f"default order = updated_at DESC ({ids})")
check([x["id"] for x in r.list(sort="updatedAsc")] == ["m0", "m1", "m2", "m3", "m4"], "updatedAsc")
check([x["id"] for x in r.list(sort="createdDesc")] == ["m4", "m3", "m2", "m1", "m0"], "createdDesc")
check([x["id"] for x in r.list(sort="createdAsc")] == ["m0", "m1", "m2", "m3", "m4"], "createdAsc")
pg1, pg2, pg3 = r.list(limit=2), r.list(limit=2, offset=2), r.list(limit=2, offset=4)
check([x["id"] for x in pg1 + pg2 + pg3] == ["m4", "m3", "m2", "m1", "m0"] and len(pg3) == 1,
      "paging covers every row exactly once")
check(r.count() == 5, "count == 5")
clk2 = Clock(); db2 = open_db(); r2 = Repo(db2, clk2)
for i in "cab": r2.create(f"same-time {i}", id=i)   # identical timestamps
check([x["id"] for x in r2.list()] == ["a", "b", "c"], "identical timestamps: id tie-break is deterministic")
check(raises(Validation, lambda: r.list(limit=0)) and raises(Validation, lambda: r.list(limit=501))
      and raises(Validation, lambda: r.list(offset=-1)), "limit/offset bounds enforced")

print("\n== filter ==")
db, r, clk = fresh()
db.execute("INSERT INTO projects (id, name) VALUES ('p1','P1')")
r.create("fact one", id="f1", type="fact")
r.create("fact two", id="f2", type="fact", status="archived")
r.create("pref one", id="p1m", type="preference", project_id="p1")
check({x["id"] for x in r.list(type="fact")} == {"f1", "f2"}, "filter by type")
check({x["id"] for x in r.list(type=" FACT ")} == {"f1", "f2"}, "type filter is normalised like create")
check({x["id"] for x in r.list(status="archived")} == {"f2"}, "filter by status")
check({x["id"] for x in r.list(type="fact", status="active")} == {"f1"}, "type + status combined")
check({x["id"] for x in r.list(project_id="p1")} == {"p1m"}, "filter by project")
check(r.count(type="fact") == 2 and r.count(status="active") == 2, "count honours the same filters")
check(r.list(type="nothing") == [], "filter with no match returns empty list")
check(raises(Validation, lambda: r.list(type="bad type!")), "invalid type filter rejected")

print("\n== search ==")
db, r, clk = fresh()
r.create("The user lives in Algiers", id="s1")
r.create("Prefers dark mode and Arabic", id="s2")
r.create("100% battery goal", id="s3")
r.create("snake_case naming", id="s4")
r.create("snakeXcase different", id="s5")
r.create(r"path C:\temp", id="s6")
r.create("يفضل اللغة العربية", id="s7")
check({x["id"] for x in r.search("algiers")} == {"s1"}, "search is case-insensitive (ASCII)")
check({x["id"] for x in r.search("dark arabic")} == {"s2"}, "multi-term search is AND across terms")
check({x["id"] for x in r.search("dark zzz")} == set(), "AND: one missing term -> no result")
check({x["id"] for x in r.search("100%")} == {"s3"}, "'%' is matched literally")
check({x["id"] for x in r.search("%")} == {"s3"}, "lone '%' is not a wildcard")
check({x["id"] for x in r.search("snake_case")} == {"s4"}, "'_' is matched literally")
check({x["id"] for x in r.search("\\temp")} == {"s6"}, "backslash is matched literally")
check({x["id"] for x in r.search("العربية")} == {"s7"}, "Arabic search works")
check({x["id"] for x in r.search("'; DROP TABLE memories;--")} == set()
      and r.count() == 7, "SQL-looking input is just text; table intact")
check(raises(Validation, lambda: r.search("   ")), "empty query rejected")
check(raises(Validation, lambda: r.search("a b c d e f g h i")), "too many terms rejected")
check(len(r.list(search="   ")) == 7, "blank search in list() means no filter")
check({x["id"] for x in r.search("dark", status="archived")} == set(), "search combines with filters")

print("\n== update ==")
db, r, clk = fresh()
a = r.create("original", id="u1"); clk.tick()
b = r.update("u1", content="changed")
check(b["content"] == "changed" and b["updated_at"] > a["updated_at"] and b["created_at"] == a["created_at"],
      "update changes content, bumps updated_at, keeps created_at")
check(b["source"] == "user", "source is not touched by update")
c = r.update("u1", content="changed")
check(c["updated_at"] == b["updated_at"], "no-op update does not touch updated_at")
d = r.update("u1", type="Fact", metadata={"a": 1})
check(d["type"] == "fact" and d["metadata"] == {"a": 1}, "update type and metadata")
check(raises(Validation, lambda: r.update("u1")), "update with nothing to change rejected")
check(raises(NotFound, lambda: r.update("nope", content="x")), "update of unknown id raises NotFound")
check(raises(Validation, lambda: r.update("u1", content="   ")), "update to blank content rejected")
clk.t -= timedelta(hours=1)          # device clock jumps backwards
e = r.update("u1", content="after clock jump")
check(e["updated_at"] > d["updated_at"], "updated_at never moves backwards")
clk.t += timedelta(hours=2)
f = r.update("u1", content="optimistic", expected_updated_at=e["updated_at"])
check(f["content"] == "optimistic", "update with matching expectedUpdatedAt succeeds")
check(raises(Conflict, lambda: r.update("u1", content="stale", expected_updated_at=e["updated_at"])),
      "stale expectedUpdatedAt -> conflict, nothing written")
check(r.get("u1")["content"] == "optimistic", "conflict left the row untouched")
db.execute("INSERT INTO projects (id, name) VALUES ('p9','P9')")
g = r.update("u1", project_id="p9")
check(g["project_id"] == "p9", "attach to project")
check(raises(Validation, lambda: r.update("u1", project_id="ghost")), "unknown project rejected")
h = r.update("u1", clear_project=True)
check(h["project_id"] is None, "clear project")
check(raises(Validation, lambda: r.update("u1", project_id="p9", clear_project=True)),
      "set + clear project together rejected")

print("\n== archive / restore / controlled deletion ==")
db, r, clk = fresh()
r.create("keep me", id="d1")
check(raises(Refused, lambda: r.delete("d1", confirm=False)), "delete without confirm refused")
check(raises(Refused, lambda: r.delete("d1", confirm=True)), "delete of ACTIVE memory refused (archive first)")
check(r.get("d1") is not None, "refused deletes removed nothing")
clk.tick(); a = r.update("d1", status="archived")
check(a["status"] == "archived", "archive (soft delete)")
check(r.get("d1") is not None and r.list(status="active") == [], "archived memory still readable, out of active list")
clk.tick(); check(r.update("d1", status="active")["status"] == "active", "restore")
r.update("d1", status="archived")
db.execute("INSERT INTO knowledge (id, title, content) VALUES ('k1','K','kc')")
db.execute("INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('k1','d1')")
check(raises(Refused, lambda: r.delete("d1", confirm=True)), "linked memory: delete refused without detachLinks")
check(r.get("d1") is not None, "linked refusal removed nothing")
removed = r.delete("d1", confirm=True, detach_links=True)
check(removed == 1 and r.get("d1") is None, "delete with detachLinks removes memory and reports 1 link")
check(db.execute("SELECT COUNT(*) FROM knowledge_memories").fetchone()[0] == 0, "link rows removed (CASCADE)")
check(db.execute("SELECT COUNT(*) FROM knowledge").fetchone()[0] == 1, "knowledge item itself is NOT deleted")
r.create("plain", id="d2"); r.update("d2", status="archived")
check(r.delete("d2", confirm=True) == 0 and r.get("d2") is None, "archived + confirmed delete succeeds")
check(raises(NotFound, lambda: r.delete("d2", confirm=True)), "deleting twice -> NotFound")
db.execute("INSERT INTO projects (id,name) VALUES ('pp','PP')")
r.create("in proj", id="d3", project_id="pp"); r.update("d3", status="archived")
r.delete("d3", confirm=True)
check(db.execute("SELECT COUNT(*) FROM projects").fetchone()[0] == 1, "deleting a memory leaves its project")

print("\n== duplicate ids / duplicate content ==")
db, r, clk = fresh()
r.create("first", id="dup")
check(raises(DupId, lambda: r.create("different content", id="dup")), "duplicate id rejected (pre-check)")
check(db.execute("SELECT COUNT(*) FROM memories").fetchone()[0] == 1
      and r.get("dup")["content"] == "first", "duplicate id wrote nothing and kept the original")
try:
    db.execute(SQL["insert"], ("dup", None, "z", "note", "user", "active", "t", "t", "{}"))
    code = None
except sqlite3.IntegrityError as e:
    code = getattr(e, "sqlite_errorcode", None)
check(code in (1555, 2067), f"raw INSERT of a duplicate id -> constraint error code {code} (Dart maps 1555/2067)")
x = r.create("Same Content", id="c1")
check(raises(DupContent, lambda: r.create("  same content  ", id="c2")), "duplicate content (case/space-insensitive) rejected")
check(r.create("  same content ", id="c3", return_existing=True)["id"] == "c1", "returnExisting policy returns the original")
check(db.execute("SELECT COUNT(*) FROM memories").fetchone()[0] == 2, "returnExisting wrote nothing")
db.execute("INSERT INTO projects (id,name) VALUES ('pa','A')")
check(r.create("Same Content", id="c4", project_id="pa")["id"] == "c4", "same content in another project is allowed")
r.create("other", id="c5")
check(raises(DupContent, lambda: r.update("c5", content="same content")), "update to duplicate content rejected")
check(r.get("c5")["content"] == "other", "rejected update left the row unchanged")
check(raises(DupContent, lambda: r.update("c4", clear_project=True)), "moving into a project holding the same content rejected")
check(r.update("c1", content="Same Content")["id"] == "c1", "re-saving own content is not a duplicate of itself")

print("\n== invalid input ==")
db, r, clk = fresh()
bad = [
    ("empty content", lambda: r.create("")),
    ("whitespace content", lambda: r.create("   \n\t ")),
    ("oversize content", lambda: r.create("x" * 2001)),
    ("NUL in content", lambda: r.create("a\u0000b")),
    ("empty type", lambda: r.create("x", type="  ")),
    ("type > 40", lambda: r.create("x", type="t" * 41)),
    ("type with space", lambda: r.create("x", type="bad type")),
    ("empty id", lambda: r.create("x", id="  ")),
    ("id with space", lambda: r.create("x", id="a b")),
    ("id > 64", lambda: r.create("x", id="i" * 65)),
    ("id with quote", lambda: r.create("x", id="a'b")),
    ("unknown project", lambda: r.create("x", project_id="ghost")),
    ("metadata not encodable", lambda: r.create("x", metadata={"k": object()})),
    ("metadata too large", lambda: r.create("x", metadata={"k": "y" * 20000})),
]
for name, fn in bad:
    check(raises(Validation, fn), f"rejected: {name}")
check(r.create("x" * 2000)["id"] is not None, "boundary: exactly 2000 chars accepted")
check(r.create("y", type="t" * 40)["id"] is not None, "boundary: type of 40 chars accepted")
check(db.execute("SELECT COUNT(*) FROM memories").fetchone()[0] == 2, "invalid input wrote nothing")
# DB-level defence in depth (what protects data even if validation were bypassed)
def raw_rejects(sql, args=()):
    try: db.execute(sql, args); return False
    except sqlite3.IntegrityError: return True
base = ("INSERT INTO memories (id, content, {c}) VALUES ('r1','x',{v})")
check(raw_rejects(base.format(c="status", v="'deleted'")), "DB CHECK rejects unknown status")
check(raw_rejects(base.format(c="source", v="'robot'")), "DB CHECK rejects unknown source")
check(raw_rejects(base.format(c="metadata", v="'{bad'")), "DB CHECK rejects invalid metadata JSON")
check(raw_rejects("INSERT INTO memories (id, content) VALUES ('r2','   ')"), "DB CHECK rejects blank content")
check(raw_rejects("INSERT INTO memories (id, content, project_id) VALUES ('r3','x','ghost')"), "DB FK rejects unknown project")

print("\n== transactions / no silent errors ==")
db, r, clk = fresh()
r.create("seed", id="t1")
# a failure after the first statement of a transaction must roll everything back
class Boom(Exception): pass
def half():
    db.execute(SQL["insert"], ("t2", None, "half", "note", "user", "active", "t", "t", "{}"))
    raise Boom()
check(raises(Boom, lambda: r.write(half)), "error inside a transaction propagates (not swallowed)")
check(r.get("t2") is None and db.in_transaction is False, "transaction rolled back: no partial row, connection usable")
r.create("after", id="t3")
check(r.get("t3") is not None, "repository still works after a rolled-back transaction")
# a corrupted stored date / metadata is reported, not hidden
db.execute("UPDATE memories SET updated_at = 'yesterday' WHERE id = 't1'")
check(raises(DataErr, lambda: r.get("t1")), "unreadable stored date -> explicit data error")
db.execute("UPDATE memories SET updated_at = '2026-01-01T00:00:00Z', metadata = '[1]' WHERE id = 't1'")
check(raises(DataErr, lambda: r.get("t1")), "metadata that is not a JSON object -> explicit data error")
db.execute("UPDATE memories SET metadata = '{}' WHERE id = 't1'")
check(r.get("t1")["updated_at"] == datetime(2026, 1, 1, tzinfo=timezone.utc), "schema-default date (no ms) parses as UTC")
check(raises(ValueError, lambda: parse("2026-01-01T00:00:00")), "date without timezone designator is rejected")
check(raises(ValueError, lambda: parse("2026-01-01T00:00:00+02:00")), "date with an offset is rejected (UTC only)")

print("\n== persistence after reopening (real file, WAL) ==")
tmp = tempfile.mkdtemp(prefix="idrici_mem_")
try:
    path = os.path.join(tmp, "idrici_brain.db")
    dbf = open_db(path); clk = Clock(); rf = Repo(dbf, clk)
    dbf.execute("INSERT INTO projects (id, name) VALUES ('fp','FP')")
    rf.create("persist me", id="pm1", type="fact", metadata={"n": 1}, project_id="fp"); clk.tick()
    rf.create("archive me", id="pm2"); rf.update("pm2", status="archived")
    rf.create("delete me", id="pm3"); rf.update("pm3", status="archived"); rf.delete("pm3", confirm=True)
    rf.update("pm1", content="persist me (edited)")
    mode = dbf.execute("PRAGMA journal_mode").fetchone()[0]
    check(mode == "wal", f"file database is in WAL mode ({mode})")
    dbf.close()
    db2 = open_db(path); r2 = Repo(db2, Clock())
    got = r2.get("pm1")
    check(got is not None and got["content"] == "persist me (edited)" and got["type"] == "fact"
          and got["metadata"] == {"n": 1} and got["project_id"] == "fp", "created+updated memory survives close/reopen")
    check(r2.get("pm2")["status"] == "archived", "archived status survives reopen")
    check(r2.get("pm3") is None, "hard-deleted memory stays deleted after reopen")
    check(r2.count() == 2, "row count after reopen is exact (2)")
    check(got["updated_at"] > got["created_at"], "dates survive reopen and stay ordered")
    check(db2.execute("PRAGMA user_version").fetchone()[0] == len(MIGRATIONS)
          and db2.execute("SELECT COUNT(*) FROM schema_migrations").fetchone()[0] == len(MIGRATIONS),
          "reopening did not re-run or recreate the schema")
    r2.create("added after reopen", id="pm4")
    db2.close()
    db3 = open_db(path)
    check(Repo(db3, Clock()).count() == 3, "writes after reopen persist across a second reopen")
    db3.close()
finally:
    shutil.rmtree(tmp, ignore_errors=True)

print()
if fails:
    print(f"{len(fails)} FAILED:")
    for f in fails: print("  -", f)
    sys.exit(1)
print("ALL CHECKS PASSED")
