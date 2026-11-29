#!/usr/bin/env python3
"""Replay the Knowledge repository (Part 2C1-B) with REAL SQLite.

What this checks, and what it does NOT:
  * The schema comes from android_app/lib/brain/brain_migrations.dart (v1+v2),
    the SAME database definition used by the Memories repository.
  * Every SQL statement/fragment comes from android_app/lib/brain/knowledge_sql.dart,
    extracted verbatim — the same text the Dart repository executes.
  * `Repo` is a Python transcription of the Dart repository's flow
    (validation -> BEGIN IMMEDIATE -> checks -> statement -> COMMIT/ROLLBACK).
    It proves the SQL, constraints, ordering, LIKE escaping, cascade, rollback and
    persistence behave as the Dart code assumes. It does NOT execute the Dart code
    (no Dart SDK here): Dart compile errors or Dart-only logic bugs cannot be
    detected by this tool.
  * It also opens ONE connection and drives a memories-style insert and the
    Knowledge repo on it (same database, no second database).

Usage: python tools/check_knowledge_repository.py
"""
import json, os, re, shutil, sqlite3, sys, tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib/brain"

sql_text = (LIB / "knowledge_sql.dart").read_text(encoding="utf-8")
SQL = {m.group(1): m.group(2)
       for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", sql_text, re.S)}
mem_sql_text = (LIB / "memory_sql.dart").read_text(encoding="utf-8")
MEM_SQL = {m.group(1): m.group(2)
           for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", mem_sql_text, re.S)}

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

EXPECTED = ["columns", "insert", "selectById", "idExists", "memoryExists", "findDuplicate", "deleteById",
            "changes", "linkExists", "insertLink", "deleteLink", "linkedMemoryIds", "knowledgeIdsForMemory",
            "countMemoryLinks", "countSkillLinks", "listPrefix", "countPrefix", "whereType", "whereStatus",
            "whereLinkedMemory", "whereTermLike", "limitOffset", "setTitle", "setContent", "setType",
            "setStatus", "setMetadata", "setUpdatedAt", "orderUpdatedDesc", "orderUpdatedAsc",
            "orderCreatedDesc", "orderCreatedAsc", "orderTitleAsc"]
check(all(k in SQL for k in EXPECTED), f"extracted {len(SQL)} SQL constants from knowledge_sql.dart")
check(len(MIGRATIONS) >= 2 and [v for v, _, _ in MIGRATIONS] == list(range(1, len(MIGRATIONS) + 1)),
      f"extracted {len(MIGRATIONS)} migrations (schema reused, not redefined)")
check(not (LIB / "brain_migrations.dart").read_text().count("version: 3"),
      "no new migration was added by Part 2C1-B (schema unchanged)")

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
real_cols = [r["name"] for r in d0.execute("PRAGMA table_info(knowledge)")]
check(SQL["columns"].replace(" ", "").split(",") == real_cols, f"repository columns == real knowledge columns {real_cols}")
for k in ("insert", "selectById", "listPrefix"):
    check(all(c in SQL[k] for c in real_cols), f"{k} names every real column")
check("owner_id" not in real_cols and "project_id" not in real_cols,
      "knowledge has no owner_id / project_id (none used by the repository)")

# ------------------------------------------------------------ Repo (mirror)
class Err(Exception): pass
class Validation(Err): pass
class NotFound(Err): pass
class DupId(Err): pass
class DupContent(Err):
    def __init__(self, eid): super().__init__(eid); self.eid = eid
class Conflict(Err): pass
class Refused(Err): pass
class LinkErr(Err): pass
class DataErr(Err): pass

TYPE_RE = re.compile(r"^[a-z0-9][a-z0-9_.:\-]*$")
ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.:\-]*$")
BAD_CTRL = re.compile("[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]")
ANY_CTRL = re.compile("[\u0000-\u001F\u007F]")
TS_RE = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?Z$")
ORDERS = {"updatedDesc": "orderUpdatedDesc", "updatedAsc": "orderUpdatedAsc", "createdDesc": "orderCreatedDesc",
          "createdAsc": "orderCreatedAsc", "titleAsc": "orderTitleAsc"}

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
    def v_mems(self, ids):
        if not ids: return []
        if len(ids) > 100: raise Validation("too many links")
        out, seen = [], set()
        for r in ids:
            v = self.v_id(r)
            if v not in seen: seen.add(v); out.append(v)
        return out

    def write(self, fn):
        self.db.execute("BEGIN IMMEDIATE")
        try:
            r = fn(); self.db.execute("COMMIT"); return r
        except Exception:
            try: self.db.execute("ROLLBACK")
            except Exception: pass
            raise
    def exists(self, sql, *a): return self.db.execute(sql, a).fetchone() is not None
    def dup(self, title, content, self_id):
        r = self.db.execute(SQL["findDuplicate"], (title, content, self_id)).fetchone()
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
        return d

    def create(self, title, content, id=None, type="note", source="user", status="active",
               memory_ids=None, metadata=None, return_existing=False):
        title = self.v_title(title); content = self.v_content(content); type = self.v_type(type)
        if id is None: self.n += 1; id = f"{self.n:032x}"
        else: id = self.v_id(id)
        mems = self.v_mems(memory_ids); meta = self.v_meta(metadata)
        def body():
            if self.exists(SQL["idExists"], id): raise DupId(id)
            d = self.dup(title, content, id)
            if d:
                if return_existing: return self.read_req(d)
                raise DupContent(d)
            for m in mems:
                if not self.exists(SQL["memoryExists"], m): raise LinkErr(m)
            now = fmt(self.clock())
            self.db.execute(SQL["insert"], (id, title, content, type, source, status, now, now, meta))
            for m in mems: self.db.execute(SQL["insertLink"], (id, m, now))
            return self.read_req(id)
        return self.write(body)

    def get(self, i):
        r = self.db.execute(SQL["selectById"], (self.v_id(i),)).fetchone()
        return self.from_row(r) if r else None

    def filt(self, type, status, memory_id, search):
        cl, args = [], []
        if type is not None: cl.append(SQL["whereType"]); args.append(self.v_type(type))
        if status is not None: cl.append(SQL["whereStatus"]); args.append(status)
        if memory_id is not None: cl.append(SQL["whereLinkedMemory"]); args.append(self.v_id(memory_id))
        if search is not None and search.strip():
            q = search.strip()
            if len(q) > 200: raise Validation("search long")
            terms = re.split(r"\s+", q)
            if len(terms) > 8: raise Validation("too many terms")
            for t in terms:
                cl.append(SQL["whereTermLike"]); p = "%" + escape_like(t) + "%"; args += [p, p]
        return ((" WHERE " + " AND ".join(cl)) if cl else ""), args

    def list(self, type=None, status=None, memory_id=None, search=None, sort="updatedDesc", limit=50, offset=0):
        if limit < 1 or limit > 500: raise Validation("limit")
        if offset < 0: raise Validation("offset")
        w, a = self.filt(type, status, memory_id, search)
        sql = SQL["listPrefix"] + w + " " + SQL[ORDERS[sort]] + " " + SQL["limitOffset"]
        return [self.from_row(r) for r in self.db.execute(sql, a + [limit, offset])]
    def count(self, **kw):
        w, a = self.filt(kw.get("type"), kw.get("status"), kw.get("memory_id"), kw.get("search"))
        return self.db.execute(SQL["countPrefix"] + w, a).fetchone()["c"]
    def search(self, q, **kw):
        if not q.strip(): raise Validation("query empty")
        return self.list(search=q, **kw)

    def update(self, id, title=None, content=None, type=None, status=None, metadata=None, expected_updated_at=None):
        id = self.v_id(id)
        title = None if title is None else self.v_title(title)
        content = None if content is None else self.v_content(content)
        type = None if type is None else self.v_type(type)
        meta = None if metadata is None else self.v_meta(metadata)
        if all(x is None for x in (title, content, type, status, meta)): raise Validation("no field")
        def body():
            cur = self.read_req(id)
            if expected_updated_at is not None and fmt(expected_updated_at) != fmt(cur["updated_at"]): raise Conflict(id)
            sets, args = [], []
            tc = title is not None and title != cur["title"]
            cc = content is not None and content != cur["content"]
            if tc or cc:
                d = self.dup(title or cur["title"], content or cur["content"], id)
                if d: raise DupContent(d)
            if tc: sets.append(SQL["setTitle"]); args.append(title)
            if cc: sets.append(SQL["setContent"]); args.append(content)
            if type is not None and type != cur["type"]: sets.append(SQL["setType"]); args.append(type)
            if status is not None and status != cur["status"]: sets.append(SQL["setStatus"]); args.append(status)
            if meta is not None and meta != json.dumps(cur["metadata"], separators=(",", ":")):
                sets.append(SQL["setMetadata"]); args.append(meta)
            if not sets: return cur
            nxt = self.clock().astimezone(timezone.utc)
            if not nxt > cur["updated_at"]: nxt = cur["updated_at"] + timedelta(milliseconds=1)
            sets.append(SQL["setUpdatedAt"]); args.append(fmt(nxt)); args.append(id)
            self.db.execute("UPDATE knowledge SET " + ", ".join(sets) + " WHERE id = ?", args)
            if self.db.execute(SQL["changes"]).fetchone()["c"] != 1: raise Err("changes != 1")
            return self.read_req(id)
        return self.write(body)

    def archive(self, i): return self.update(i, status="archived")
    def restore(self, i): return self.update(i, status="active")

    def link(self, k, m):
        k = self.v_id(k); m = self.v_id(m)
        def body():
            if not self.exists(SQL["idExists"], k): raise NotFound(k)
            if not self.exists(SQL["memoryExists"], m): raise LinkErr(m)
            if self.exists(SQL["linkExists"], k, m): return False
            self.db.execute(SQL["insertLink"], (k, m, fmt(self.clock())))
            if self.db.execute(SQL["changes"]).fetchone()["c"] != 1: raise Err("changes != 1")
            return True
        return self.write(body)
    def unlink(self, k, m):
        k = self.v_id(k); m = self.v_id(m)
        def body():
            if not self.exists(SQL["idExists"], k): raise NotFound(k)
            self.db.execute(SQL["deleteLink"], (k, m))
            n = self.db.execute(SQL["changes"]).fetchone()["c"]
            if n > 1: raise Err("more than 1")
            return n == 1
        return self.write(body)
    def linked(self, k):
        k = self.v_id(k)
        if not self.exists(SQL["idExists"], k): raise NotFound(k)
        return [r["memory_id"] for r in self.db.execute(SQL["linkedMemoryIds"], (k,))]
    def kids_for(self, m):
        return [r["knowledge_id"] for r in self.db.execute(SQL["knowledgeIdsForMemory"], (self.v_id(m),))]

    def delete(self, id, confirm, detach_links=False):
        id = self.v_id(id)
        if not confirm: raise Refused("confirm")
        def body():
            cur = self.read_req(id)
            if cur["status"] != "archived": raise Refused("archive first")
            ml = self.db.execute(SQL["countMemoryLinks"], (id,)).fetchone()["c"]
            sl = self.db.execute(SQL["countSkillLinks"], (id,)).fetchone()["c"]
            if (ml + sl) and not detach_links: raise Refused("linked")
            self.db.execute(SQL["deleteById"], (id,))
            if self.db.execute(SQL["changes"]).fetchone()["c"] != 1: raise Err("changes != 1")
            if self.exists(SQL["idExists"], id): raise Err("still present")
            return ml + sl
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
def add_mem(db, id, content="m", status="active"):
    db.execute("INSERT INTO memories (id, content, status) VALUES (?,?,?)", (id, content, status))
def add_skill(db, id, name):
    db.execute("INSERT INTO skills (id, name, content) VALUES (?,?,?)", (id, name, "c"))

def raw_rejects(db, sql, args=()):
    try: db.execute(sql, args); return False
    except sqlite3.IntegrityError: return True

# ---------------------------------------------------------------- create
print("\n== create ==")
db, r, clk = fresh()
k = r.create("  Arabic tips  ", "  Use RTL layouts  ", type=" Guide ", metadata={"k": [1, 2]})
check(k["title"] == "Arabic tips" and k["content"] == "Use RTL layouts" and k["type"] == "guide",
      "create trims title/content, normalises type")
check(re.fullmatch(r"[0-9a-f]{32}", k["id"]) is not None, "generated id is 32 hex")
check(k["status"] == "active" and k["source"] == "user" and k["metadata"] == {"k": [1, 2]}, "defaults + metadata stored")
check(k["created_at"] == k["updated_at"], "created_at == updated_at on create")
raw = db.execute("SELECT created_at FROM knowledge").fetchone()[0]
check(raw == "2026-11-19T20:00:00.000Z", f"stored timestamp is UTC ISO-8601 with ms ({raw})")
check(r.create("T", "C", id="custom-1")["id"] == "custom-1", "caller-supplied id is honoured")
check(r.create("عنوان", "محتوى عربي")["title"] == "عنوان", "Arabic text round-trips")
check(r.create("S", "extracted one", source="extracted", status="archived")["status"] == "archived",
      "explicit source/status honoured")

# ------------------------------------------------------------------ read
print("\n== read ==")
db, r, clk = fresh()
r.create("alpha", "first", id="a1")
check(r.get("a1")["title"] == "alpha", "read by id")
check(r.get("missing") is None, "read of unknown id returns none")
check(raises(NotFound, lambda: r.read_req("missing")), "required read of unknown id raises NotFound")
check(raises(Validation, lambda: r.get("  ")), "blank id is a validation error")
base = "INSERT INTO knowledge (id, title, content, {c}) VALUES ('r1','t','x',{v})"
check(raw_rejects(db, base.format(c="status", v="'deleted'")), "DB CHECK rejects unknown status")
check(raw_rejects(db, base.format(c="source", v="'robot'")), "DB CHECK rejects unknown source")
check(raw_rejects(db, base.format(c="metadata", v="'{bad'")), "DB CHECK rejects invalid metadata JSON")
check(raw_rejects(db, "INSERT INTO knowledge (id, title, content) VALUES ('r2','  ','x')"), "DB CHECK rejects blank title")
check(raw_rejects(db, "INSERT INTO knowledge (id, title, content) VALUES ('r3','t','  ')"), "DB CHECK rejects blank content")
check(raw_rejects(db, "INSERT INTO knowledge (id, title, content, type) VALUES ('r4','t','x','%s')" % ("z" * 41)), "DB CHECK rejects type > 40")

# ------------------------------------------------ list / sort / paging
print("\n== list, sort, paging ==")
db, r, clk = fresh()
for i, t in enumerate(["delta", "Alpha", "charlie", "bravo", "echo"]):
    r.create(t, f"body {i}", id=f"k{i}"); clk.tick()
ids = lambda l: [x["id"] for x in l]
check(ids(r.list()) == ["k4", "k3", "k2", "k1", "k0"], "default order is updated_at DESC")
check(ids(r.list(sort="updatedAsc")) == ["k0", "k1", "k2", "k3", "k4"], "updatedAsc")
check(ids(r.list(sort="createdDesc")) == ["k4", "k3", "k2", "k1", "k0"], "createdDesc")
check(ids(r.list(sort="createdAsc")) == ["k0", "k1", "k2", "k3", "k4"], "createdAsc")
check([x["title"] for x in r.list(sort="titleAsc")] == ["Alpha", "bravo", "charlie", "delta", "echo"],
      "titleAsc is case-insensitive alphabetical")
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

# ------------------------------------------------------------- filters
print("\n== filters ==")
db, r, clk = fresh()
add_mem(db, "m1"); add_mem(db, "m2")
r.create("g1", "guide one", id="g1", type="guide"); clk.tick()
r.create("g2", "guide two", id="g2", type="guide", status="archived"); clk.tick()
r.create("f1", "fact one", id="f1", type="fact", memory_ids=["m1"]); clk.tick()
r.create("f2", "fact two", id="f2", type="fact", status="archived", memory_ids=["m1", "m2"])
check(sorted(ids(r.list(type="guide"))) == ["g1", "g2"], "filter by type")
check(sorted(ids(r.list(type=" GUIDE "))) == ["g1", "g2"], "type filter is normalised like create")
check(sorted(ids(r.list(status="archived"))) == ["f2", "g2"], "filter by status")
check(ids(r.list(type="fact", status="active")) == ["f1"], "type + status combined")
check(sorted(ids(r.list(memory_id="m1"))) == ["f1", "f2"], "filter by linked memory")
check(ids(r.list(memory_id="m2")) == ["f2"], "filter by another linked memory")
check(r.list(type="nothing") == [], "unknown type returns an empty list")
check(raises(Validation, lambda: r.list(type="bad type")), "invalid type filter rejected")
check(r.count(type="guide") == 2 and r.count(status="archived") == 2 and r.count(memory_id="m1") == 2,
      "count honours the same filters")

# -------------------------------------------------------------- search
print("\n== search ==")
db, r, clk = fresh()
r.create("Flutter basics", "Widgets are immutable", id="s1"); clk.tick()
r.create("SQLite tips", "Use WAL for concurrency; 100% safe_ish", id="s2"); clk.tick()
r.create("Misc", "Flutter and SQLite together", id="s3"); clk.tick()
r.create("دليل", "كيفية استخدام الذاكرة", id="s4"); clk.tick()
r.create("Path", r"C:\temp\file", id="s5")
check(sorted(ids(r.search("flutter"))) == ["s1", "s3"], "search matches title OR content, case-insensitively (ASCII)")
check(ids(r.search("flutter sqlite")) == ["s3"], "several terms are ANDed (each in title or content)")
check(ids(r.search("sqlite concurrency")) == ["s2"], "terms may be split across title and content")
check(ids(r.search("100%")) == ["s2"], "'%' is literal")
check(r.search("%") == [r.get("s2")], "lone '%' matches only literal percent")
check(ids(r.search("safe_ish")) == ["s2"] and r.search("safe_ish") == r.search("safe_ish"), "'_' is literal")
check(r.search("safe_i_h") == [], "'_' is not a wildcard")
check(ids(r.search("\\temp")) == ["s5"], "backslash is literal")
check(ids(r.search("الذاكرة")) == ["s4"], "Arabic search works")
check(r.search("x' OR '1'='1") == [] and r.count() == 5, "injection text is just text")
check(raises(Validation, lambda: r.search("   ")), "empty query rejected")
check(raises(Validation, lambda: r.search("a b c d e f g h i")), "more than 8 terms rejected")
check(raises(Validation, lambda: r.search("x" * 201)), "query over 200 chars rejected")
check(ids(r.search("flutter", type="note", limit=1, offset=1)) in (["s1"], ["s3"]) and len(r.search("flutter", limit=1)) == 1,
      "search supports filters, limit and offset")
check(r.count(search="flutter") == 2, "count honours search")

# -------------------------------------------------------------- update
print("\n== update ==")
db, r, clk = fresh()
k = r.create("Title", "Body", id="u1", metadata={"a": 1}); clk.tick()
u = r.update("u1", title=" New title ")
check(u["title"] == "New title" and u["content"] == "Body" and u["updated_at"] > k["updated_at"]
      and u["created_at"] == k["created_at"], "partial update: only title changes, updated_at moves, created_at fixed")
clk.tick(); before = r.get("u1")
same = r.update("u1", title="New title", status="active")
check(same["updated_at"] == before["updated_at"], "no real change -> nothing written, updated_at untouched")
r.update("u1", content="B2", type="fact", metadata={"b": 2})
g = r.get("u1")
check(g["content"] == "B2" and g["type"] == "fact" and g["metadata"] == {"b": 2}, "content/type/metadata update (metadata replaces)")
check(g["source"] == "user", "source is immutable")
check(raises(Validation, lambda: r.update("u1")), "update with no field rejected")
check(raises(Validation, lambda: r.update("u1", title="  ")), "blank title rejected on update")
check(raises(NotFound, lambda: r.update("ghost", title="x")), "update of unknown id -> NotFound")
clk.t -= timedelta(hours=1)
b = r.get("u1"); r.update("u1", title="clock back")
check(r.get("u1")["updated_at"] > b["updated_at"], "updated_at never moves backwards (device clock went back)")
clk.t += timedelta(hours=2)
cur = r.get("u1")
check(raises(Conflict, lambda: r.update("u1", title="x", expected_updated_at=cur["updated_at"] - timedelta(seconds=5))),
      "stale expected_updated_at -> Conflict")
check(r.update("u1", title="ok", expected_updated_at=cur["updated_at"])["title"] == "ok", "matching expected_updated_at accepted")
r.create("Other", "Other body", id="u2")
check(raises(DupContent, lambda: r.update("u2", title="ok", content="B2")), "update that would duplicate title+content -> DupContent")
check(r.get("u2")["title"] == "Other", "refused update changed nothing")
a = r.archive("u2"); check(a["status"] == "archived", "archive")
check(r.restore("u2")["status"] == "active", "restore")

# ------------------------------------------------------------ duplicates
print("\n== duplicate ids / duplicate content ==")
db, r, clk = fresh()
r.create("T", "C", id="d1")
check(raises(DupId, lambda: r.create("T2", "C2", id="d1")), "duplicate id -> DupId")
check(r.get("d1")["title"] == "T" and r.count() == 1, "duplicate id did not overwrite or add")
try: db.execute(SQL["insert"], ("d1", "x", "y", "note", "user", "active", "t", "t", "{}")); code = None
except sqlite3.IntegrityError as e: code = e.sqlite_errorcode
check(code in (1555, 2067), f"raw SQLite also refuses a duplicate id (code {code})")
check(raises(DupContent, lambda: r.create("  t ", "  c  ")), "same title+content (trim, ASCII case) -> DupContent")
try: r.create("T", "C")
except DupContent as e: check(e.eid == "d1", "DupContent carries the existing id")
check(r.create("T", "C", return_existing=True)["id"] == "d1" and r.count() == 1, "return_existing returns the existing item, writes nothing")
check(r.create("T", "different content")["id"] != "d1", "same title with different content is allowed")
check(r.create("Other", "C")["title"] == "Other", "same content with different title is allowed")
r.archive("d1")
check(raises(DupContent, lambda: r.create("T", "C")), "duplicate check covers archived items too")

# ---------------------------------------------------- invalid input
print("\n== invalid input ==")
db, r, clk = fresh()
bad = [
    ("blank title", lambda: r.create("  ", "c")),
    ("title > 120", lambda: r.create("x" * 121, "c")),
    ("title with newline", lambda: r.create("a\nb", "c")),
    ("title with NUL", lambda: r.create("a\x00b", "c")),
    ("blank content", lambda: r.create("t", "   ")),
    ("content > 4000", lambda: r.create("t", "x" * 4001)),
    ("content with NUL", lambda: r.create("t", "a\x00b")),
    ("content with ESC", lambda: r.create("t", "a\x1bb")),
    ("blank type", lambda: r.create("t", "c", type=" ")),
    ("type with space", lambda: r.create("t", "c", type="two words")),
    ("type > 40", lambda: r.create("t", "c", type="a" * 41)),
    ("id with space", lambda: r.create("t", "c", id="a b")),
    ("id with quote", lambda: r.create("t", "c", id="a'b")),
    ("id > 64", lambda: r.create("t", "c", id="a" * 65)),
    ("metadata not encodable", lambda: r.create("t", "c", metadata={"x": object()})),
    ("metadata > 16KB", lambda: r.create("t", "c", metadata={"x": "y" * 17000})),
    ("101 links", lambda: r.create("t", "c", memory_ids=[f"m{i}" for i in range(101)])),
    ("blank memory id", lambda: r.create("t", "c", memory_ids=[" "])),
]
for name, fn in bad:
    check(raises(Validation, fn), f"invalid input rejected: {name}")
check(r.count() == 0, "no invalid input reached the database")
check(r.create("t" * 120, "c" * 4000, id="limit-ok")["id"] == "limit-ok", "exact limits (120 / 4000) are accepted")
check(r.create("a b", "line1\nline2\ttab")["content"] == "line1\nline2\ttab", "tab/newline allowed in content")

# ------------------------------------------------------ relationships
print("\n== relationships ==")
db, r, clk = fresh()
add_mem(db, "m1"); add_mem(db, "m2"); add_mem(db, "m3", status="archived")
k = r.create("K", "kc", id="k1", memory_ids=["m1", " m2 ", "m1"])
check(r.linked("k1") == ["m1", "m2"], "create links memories (trimmed, de-duplicated)")
check(r.link("k1", "m3") is True and r.linked("k1") == ["m1", "m2", "m3"], "link a third memory (archived memory allowed)")
check(r.link("k1", "m3") is False and len(r.linked("k1")) == 3, "re-linking is reported (False) and writes nothing")
check(raises(LinkErr, lambda: r.link("k1", "ghost")), "link to unknown memory -> LinkErr")
check(raises(NotFound, lambda: r.link("ghost", "m1")), "link from unknown knowledge -> NotFound")
check(r.kids_for("m1") == ["k1"] and r.kids_for("nobody") == [], "knowledge ids for a memory")
check(r.unlink("k1", "m2") is True and r.linked("k1") == ["m1", "m3"], "unlink removes only the link")
check(r.unlink("k1", "m2") is False, "unlinking a missing link is reported (False)")
check(db.execute("SELECT COUNT(*) FROM memories").fetchone()[0] == 3 and r.get("k1") is not None,
      "unlink touched neither the memory nor the knowledge row")
check(raises(NotFound, lambda: r.linked("ghost")), "linked() of unknown knowledge -> NotFound")
before = r.count()
check(raises(LinkErr, lambda: r.create("New", "nc", id="k2", memory_ids=["m1", "ghost"])), "create with a missing memory fails")
check(r.get("k2") is None and r.count() == before and db.execute(
      "SELECT COUNT(*) FROM knowledge_memories WHERE knowledge_id='k2'").fetchone()[0] == 0,
      "...and nothing was written (no knowledge row, no orphan link)")
check(raw_rejects(db, "INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('k1','ghost')"), "DB FK rejects a link to a missing memory")
check(raw_rejects(db, "INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('ghost','m1')"), "DB FK rejects a link from missing knowledge")
check(raw_rejects(db, "INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('k1','m1')"), "DB PK rejects a duplicate link")
check(db.execute("PRAGMA foreign_key_check").fetchall() == [], "foreign_key_check is clean")
# deleting a memory directly cascades only the link
db.execute("DELETE FROM memories WHERE id='m1'")
check(r.linked("k1") == ["m3"] and r.get("k1") is not None, "deleting a memory removes its link, never the knowledge")

# -------------------------------------------------- controlled deletion
print("\n== controlled deletion ==")
db, r, clk = fresh()
add_mem(db, "m1"); add_skill(db, "s1", "Skill")
r.create("D", "dc", id="x1")
check(raises(Refused, lambda: r.delete("x1", confirm=False)), "delete without confirm refused")
check(raises(Refused, lambda: r.delete("x1", confirm=True)), "delete of an ACTIVE item refused")
check(r.get("x1") is not None, "refused deletes removed nothing")
r.archive("x1")
check(r.delete("x1", confirm=True) == 0 and r.get("x1") is None, "archived + confirmed + unlinked -> deleted")
check(raises(NotFound, lambda: r.delete("x1", confirm=True)), "deleting a missing item -> NotFound")
r.create("L", "lc", id="x2", memory_ids=["m1"]); r.archive("x2")
check(raises(Refused, lambda: r.delete("x2", confirm=True)), "item still linked to a memory -> refused")
check(r.get("x2") is not None and r.linked("x2") == ["m1"], "...and the item and its link are intact")
check(r.delete("x2", confirm=True, detach_links=True) == 1, "detach_links removes the link and reports 1")
check(db.execute("SELECT COUNT(*) FROM memories").fetchone()[0] == 1, "the linked memory itself was NOT deleted")
r.create("S", "sc", id="x3"); r.archive("x3")
db.execute("INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES ('s1','x3')")
check(raises(Refused, lambda: r.delete("x3", confirm=True)), "item linked to a skill -> refused")
check(r.delete("x3", confirm=True, detach_links=True) == 1, "detach_links removes the skill link")
check(db.execute("SELECT COUNT(*) FROM skills").fetchone()[0] == 1 and
      db.execute("SELECT COUNT(*) FROM skill_knowledge").fetchone()[0] == 0, "the skill survives; its link is gone")
check(db.execute("PRAGMA foreign_key_check").fetchall() == [], "no orphan rows after deletions")

# ---------------------------------------------------------- transactions
print("\n== transactions / no silent errors ==")
db, r, clk = fresh()
add_mem(db, "m1")
r.create("seed", "seed body", id="t1")
class Boom(Exception): pass
def half():
    db.execute(SQL["insert"], ("t2", "half", "h", "note", "user", "active", "t", "t", "{}"))
    db.execute(SQL["insertLink"], ("t2", "m1", "t"))
    raise Boom()
check(raises(Boom, lambda: r.write(half)), "error inside a transaction propagates (not swallowed)")
check(r.get("t2") is None and db.execute("SELECT COUNT(*) FROM knowledge_memories").fetchone()[0] == 0
      and db.in_transaction is False, "rolled back: no partial row, no partial link, connection usable")
r.create("after", "after body", id="t3"); check(r.get("t3") is not None, "repository works after a rollback")
# a failing statement mid-create (FK violation forced by dropping the memory check) rolls back the knowledge row
def create_with_bad_link():
    def body():
        r.db.execute(SQL["insert"], ("t4", "x", "y", "note", "user", "active", "t", "t", "{}"))
        r.db.execute(SQL["insertLink"], ("t4", "ghost", "t"))
    return r.write(body)
check(raises(sqlite3.IntegrityError, create_with_bad_link), "SQLite FK error surfaces (not swallowed)")
check(r.get("t4") is None, "...and the knowledge row inserted before it was rolled back")
db.execute("UPDATE knowledge SET updated_at = 'yesterday' WHERE id = 't1'")
check(raises(DataErr, lambda: r.get("t1")), "unreadable stored date -> explicit data error")
db.execute("UPDATE knowledge SET updated_at = '2026-01-01T00:00:00Z', metadata = '[1]' WHERE id = 't1'")
check(raises(DataErr, lambda: r.get("t1")), "metadata that is not an object -> explicit data error")
db.execute("UPDATE knowledge SET metadata = '{}' WHERE id = 't1'")
check(r.get("t1")["updated_at"] == datetime(2026, 1, 1, tzinfo=timezone.utc), "schema-default date (no ms) parses as UTC")
check(raises(ValueError, lambda: parse("2026-01-01T00:00:00")), "date without timezone designator is rejected")
check(raises(ValueError, lambda: parse("2026-01-01T00:00:00+02:00")), "date with an offset is rejected (UTC only)")

# ------------------------------------- same database as the Memories repo
print("\n== Memories and Knowledge share ONE database / connection ==")
db, r, clk = fresh()
mem_cols = [x["name"] for x in db.execute("PRAGMA table_info(memories)")]
check(MEM_SQL["columns"].replace(" ", "").split(",") == mem_cols, "Memories SQL still matches the real memories table")
db.execute(MEM_SQL["insert"], ("mem1", None, "shared memory", "note", "user", "active", "t", "t", "{}"))
r.create("Via same connection", "linked to a memory written by the Memories SQL", id="sh1", memory_ids=["mem1"])
check(r.linked("sh1") == ["mem1"], "a memory written through memory_sql.dart is linkable from Knowledge")
n_db = db.execute("PRAGMA database_list").fetchall()
check(len(n_db) == 1, f"one database attached to the connection ({n_db[0]['name']})")
rows = db.execute(MEM_SQL["countLinks"], ("mem1",)).fetchone()["c"]
check(rows == 1, "Memories' own countLinks sees the link created by Knowledge")
db.execute("UPDATE memories SET status='archived' WHERE id='mem1'")
try:
    db.execute("BEGIN IMMEDIATE"); db.execute(MEM_SQL["deleteById"], ("mem1",)); db.execute("COMMIT")
except Exception: db.execute("ROLLBACK")
check(r.get("sh1") is not None and r.linked("sh1") == [], "Memories hard-delete leaves the Knowledge item, drops only the link")
tbls = {x[0] for x in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
check({"knowledge", "memories", "knowledge_memories", "skill_knowledge"} <= tbls, "no extra tables were needed")

# ------------------------------------------- non-vacuity of dangerous SQL
print("\n== SQL safety nets ==")
db, r, clk = fresh()
check("ESCAPE" in SQL["whereTermLike"] and SQL["whereTermLike"].count("?") == 2, "term fragment has ESCAPE and two placeholders")
for k_, v_ in SQL.items():
    if k_.startswith(("insert", "select", "delete", "list", "count", "find", "link", "known")) and "'" in v_ and k_ not in ("whereTermLike",):
        check(False, f"{k_} contains a literal quote (possible inlined value)")

# ------------------------------------------- persistence after reopening
print("\n== persistence after reopening (real file, WAL) ==")
tmp = tempfile.mkdtemp(prefix="idrici_kn_")
try:
    path = os.path.join(tmp, "idrici_brain.db")
    dbf = open_db(path); clk = Clock(); rf = Repo(dbf, clk)
    add_mem(dbf, "fm1")
    rf.create("persist me", "persist body", id="pk1", type="guide", metadata={"n": 1}, memory_ids=["fm1"]); clk.tick()
    rf.create("archive me", "archive body", id="pk2"); rf.archive("pk2")
    rf.create("delete me", "delete body", id="pk3"); rf.archive("pk3"); rf.delete("pk3", confirm=True)
    rf.update("pk1", content="persist body (edited)")
    mode = dbf.execute("PRAGMA journal_mode").fetchone()[0]
    check(mode == "wal", f"file database is in WAL mode ({mode})")
    dbf.close()
    db2 = open_db(path); r2 = Repo(db2, Clock())
    got = r2.get("pk1")
    check(got is not None and got["content"] == "persist body (edited)" and got["type"] == "guide"
          and got["metadata"] == {"n": 1}, "created+updated item survives close/reopen")
    check(r2.linked("pk1") == ["fm1"], "relationship survives close/reopen")
    check(r2.get("pk2")["status"] == "archived", "archived status survives reopen")
    check(r2.get("pk3") is None, "hard-deleted item stays deleted after reopen")
    check(r2.count() == 2, "row count after reopen is exact (2)")
    check(got["updated_at"] > got["created_at"], "dates survive reopen and stay ordered")
    check(db2.execute("PRAGMA user_version").fetchone()[0] == len(MIGRATIONS)
          and db2.execute("SELECT COUNT(*) FROM schema_migrations").fetchone()[0] == len(MIGRATIONS),
          "reopening did not re-run or recreate the schema")
    r2.create("added after reopen", "x", id="pk4"); db2.close()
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
