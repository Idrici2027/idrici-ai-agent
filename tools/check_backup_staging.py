#!/usr/bin/env python3
"""Part 3C2-B1 — verification of the staging workspace + extraction against REAL files/SQLite.

What this is:
  * The 3C2-A validator used here is the TRANSCRIPTION already maintained in
    tools/check_backup_validator.py (its library half is loaded, not copied),
    so "staging reuses validation" is exercised with the same code path.
  * `StagingEngine.stage()` below is a TRANSCRIPTION of
    android_app/lib/backup/backup_staging.dart (same order, same result codes).
  * Constants and enum codes are EXTRACTED from the Dart source.
  * Archives come from the 3C1-format writer of the validator tool and are
    cross-read with Python's `zipfile`. One test uses a real size-limited
    tmpfs (real ENOSPC) when the sandbox allows mounting; otherwise it is
    reported as SKIPPED.
What this is NOT: it does not compile or run the Dart code, and it does not
open the staged file as a database (that is Part 3C2-B2).
Usage: python3 tools/check_backup_staging.py
"""
import contextlib, errno, hashlib, io, json, os, re, shutil, stat, struct, subprocess, sys, tempfile, threading, zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond: fails.append(msg)

# ---- load the library half of the 3C2-A validator tool (transcription), silently
vsrc = (ROOT / "tools/check_backup_validator.py").read_text()
lib_half = vsrc.split('W = Path(tempfile.mkdtemp(prefix="val-check-"))')[0]
V = {"__file__": str(ROOT / "tools/check_backup_validator.py"), "__name__": "valtool"}
with contextlib.redirect_stdout(io.StringIO()):
    exec(compile(lib_half, "check_backup_validator(lib)", "exec"), V)
check(not V["fails"], "3C2-A validator library loads with its own contract checks green")
build_zip, build_backup, snapshot_bytes, counts_of = V["build_zip"], V["build_backup"], V["snapshot_bytes"], V["counts_of"]
E_DB, E_MAN, E_SUM, LATEST = V["E_DB"], V["E_MAN"], V["E_SUM"], V["LATEST"]

# ---- extraction from the Dart source
src = (LIB / "backup/backup_staging.dart").read_text()
code = re.sub(r"//.*", "", src)
def const(name): return re.search(r"const String %s = '([^']+)';" % name, src).group(1)
ROOT_NAME, TMP, WORK_P, STAGED_P = (const(n) for n in ("kStagingDirectoryName", "kStagingTmpDirectoryName", "kStagingWorkPrefix", "kStagedPrefix"))
DBFILE, SESSION, VSCR = (const(n) for n in ("kStagedDatabaseFileName", "kStagingSessionFileName", "kStagingValidationScratchName"))
MARGIN = int(re.search(r"kStagingSpaceMarginBytes = 1 << (\d+)", src).group(1)); MARGIN = 1 << MARGIN
CODES = {c.strip() for c in re.search(r"enum BackupStagingCode \{(.*?)\n\}", code, re.S).group(1).replace("\n", " ").split(",") if c.strip()}
STAGES = [c.strip() for c in re.search(r"enum BackupStagingStage \{([^}]*)\}", code).group(1).split(",") if c.strip()]
CHUNK = 64 * 1024  # dart:io file stream chunk size

# ================================================= ENGINE (transcription)
class Fail(Exception):
    def __init__(s, code, msg): s.code, s.msg = code, msg
class Token:
    def __init__(s): s.cancelled = False

class StagingEngine:
    def __init__(self, root, live, validator=None, available=None, on_stage=None, flags=(), write_hook=None, extract_log=None):
        self.root, self.live = Path(root), Path(live)
        self.validator = validator or (lambda p, scratch: V["validate"](p, scratch))
        self.available, self.on_stage, self.flags = available, on_stage, set(flags)
        self.write_hook, self.extract_log = write_hook, extract_log
        self.active = 0; self._lock = threading.Lock()
    tmp = property(lambda s: s.root / TMP)

    def _guard(self):
        if "no_location_guard" in self.flags: return
        r, l = os.path.abspath(self.root), os.path.abspath(self.live)
        within = lambda c, p: c == p or c.startswith(p + os.sep)
        if within(r, l) or within(l, r): raise Fail("unsafeStagingLocation", "must be separate from live directory")

    def stage(self, archive, token=None):
        token = token or Token(); st = ["validating"]; work = None; published = False
        validated = False  # 3C2-B2B2: set once the 3C2-A validator accepted
        with self._lock: self.active += 1
        def enter(s):
            st[0] = s
            if self.on_stage: self.on_stage(s)
            if token.cancelled: raise Fail("interrupted", "cancelled")
        try:
            self._guard()
            enter("validating")
            if "no_validation" in self.flags: v = ("valid", self._fake_report(archive))
            else: v = self.validator(archive, self.tmp / VSCR)
            if v[0] != "valid" and v[1] == "scratchUnavailable":
                return {"ok": False, "code": "stagingUnavailable", "stage": st[0], "message": "staging directory not writable"}
            if v[0] != "valid":
                return {"ok": False, "code": "validationFailed", "vcode": v[1], "stage": st[0], "message": f"Backup validation failed ({v[1]}): {v[2]}"}
            rep = v[1]
            validated = True
            if token.cancelled: raise Fail("interrupted", "cancelled")
            enter("preparing")
            self.tmp.mkdir(parents=True, exist_ok=True)
            if "fixed_dir" in self.flags:
                work = self.tmp / (WORK_P + "fixed"); work.mkdir(parents=True, exist_ok=True)
            else: work = Path(tempfile.mkdtemp(prefix=WORK_P, dir=self.tmp))
            sid = work.name[len(WORK_P):]
            need = rep["_size"] + MARGIN
            free = self.available(self.root) if self.available else None
            if free is not None and free < need: raise Fail("insufficientStorage", f"need {need}")
            enter("extracting")
            self._extract(archive, work / DBFILE, rep, token)
            enter("publishing")
            final = self.root / (STAGED_P + sid)
            sess = {"stagingFormatVersion": 1, "sessionId": sid, "backupId": rep["backupId"], "brainId": rep["brainId"],
                    "formatVersion": rep["formatVersion"], "sourceSchemaVersion": rep["schemaVersion"], "databaseFile": DBFILE,
                    "databaseSha256": rep["databaseSha256"], "databaseSizeBytes": rep["_size"], "stagedAt": "2026-11-20T00:00:00Z",
                    "verified": False, "activated": False}
            (work / SESSION).write_text(json.dumps(sess))
            if final.exists(): raise Fail("publishFailed", "exists")
            os.rename(work, final); published = True
            st[0] = "done"
            if self.on_stage: self.on_stage("done")
            return {"ok": True, "validationPassed": True, "report": rep, "staged": dict(sess, sessionDirectory=str(final), databasePath=str(final / DBFILE))}
        except Fail as f:
            return {"ok": False, "code": f.code, "message": f.msg, "stage": st[0], "validationPassed": validated}
        except OSError as e:
            if e.errno in (errno.ENOSPC, errno.EDQUOT): c = "insufficientStorage"
            elif e.errno in (13, 1): c = "permissionDenied"  # 5 is EIO on POSIX (ERROR_ACCESS_DENIED only on Windows)
            elif st[0] == "extracting": c = "extractionFailed"
            elif st[0] == "publishing": c = "publishFailed"
            else: c = "stagingUnavailable"
            return {"ok": False, "code": c, "message": "file operation failed", "stage": st[0], "validationPassed": validated}
        except Exception:
            return {"ok": False, "code": "internalError", "message": "Unexpected staging error", "stage": st[0], "validationPassed": validated}
        finally:
            with self._lock: self.active -= 1
            if work is not None and not published and "no_cleanup" not in self.flags: shutil.rmtree(work, ignore_errors=True)

    def _fake_report(self, archive):  # only for the 'no_validation' mutant
        try:
            data = Path(archive).read_bytes(); ents = V["read_directory"](data); V["locate"](data, ents)
            e = next(x for x in ents if x["name"] == E_DB); body = data[e["start"]:e["start"] + e["size"]]
            return {"backupId": "x", "brainId": "x", "formatVersion": 1, "schemaVersion": 2, "databaseSha256": hashlib.sha256(body).hexdigest(), "_size": e["size"]}
        except Exception:
            return {"backupId": "x", "brainId": "x", "formatVersion": 1, "schemaVersion": 2, "databaseSha256": "", "_size": 0}

    def _extract(self, archive, dest, rep, token):
        if self.extract_log is not None: self.extract_log.append("extract")
        try:
            data = Path(archive).read_bytes()
            ents = V["read_directory"](data); V["locate"](data, ents)
        except Exception: raise Fail("extractionFailed", "cannot open")
        e = next((x for x in ents if x["name"] == E_DB), None)
        if e is None or e["size"] != rep["_size"]: raise Fail("extractionFailed", "archive no longer matches")
        fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        h = hashlib.sha256(); seen = 0; chunks = 0
        try:
            with os.fdopen(fd, "wb") as f:
                body = data[e["start"]:e["start"] + e["size"]]
                for i in range(0, len(body), CHUNK):
                    if token.cancelled: raise Fail("interrupted", "cancelled")
                    c = body[i:i + CHUNK]
                    if self.write_hook: self.write_hook(chunks)
                    f.write(c); h.update(c); seen += len(c); chunks += 1
                f.flush()
        finally: pass
        if "no_sha_check" not in self.flags and (seen != rep["_size"] or h.hexdigest() != rep["databaseSha256"] or dest.stat().st_size != rep["_size"]):
            raise Fail("checksumMismatch", "differs")

    def list_sessions(self):
        out = []
        if not self.root.exists(): return out
        for d in sorted(self.root.iterdir()):
            if not (d.is_dir() and not d.is_symlink() and d.name.startswith(STAGED_P)): continue
            try:
                j = json.loads((d / SESSION).read_text())
                if j.get("stagingFormatVersion") != 1 or j.get("databaseFile") != DBFILE or j.get("activated") is not False: continue
                if not (d / DBFILE).exists() or (d / DBFILE).stat().st_size != j["databaseSizeBytes"]: continue
                out.append(dict(j, sessionDirectory=str(d), databasePath=str(d / DBFILE)))  # Dart fromJson adds both
            except Exception: continue
        return out

    def discard(self, sdir):
        d = Path(sdir)
        if not d.name.startswith(STAGED_P) or os.path.abspath(d.parent) != os.path.abspath(self.root): return False
        if not d.exists(): return False
        shutil.rmtree(d); return True

    def cleanup_stale(self):
        if self.active > 0 or not self.tmp.exists(): return 0
        n = 0
        for d in self.tmp.iterdir():
            if not d.is_dir(): continue
            if d.name.startswith(WORK_P): shutil.rmtree(d, ignore_errors=True); n += 1
            elif d.name == VSCR:
                for c in d.iterdir():
                    if c.is_dir() and c.name.startswith("idrici-validate-"): shutil.rmtree(c, ignore_errors=True); n += 1
        return n

def spy_validator(calls):
    def f(path, scratch):
        r = V["validate"](path, scratch); calls.append((str(path), r[0]))
        if r[0] == "valid": r[1]["_size"] = None  # filled below
        return r
    return f
def with_size(validator_fn):
    """The report in Dart carries databaseSizeBytes; the transcription's validate() omits it: add it from the archive."""
    def f(path, scratch):
        r = validator_fn(path, scratch)
        if r[0] == "valid":
            data = Path(path).read_bytes(); ents = V["read_directory"](data)
            r[1]["_size"] = next(x["size"] for x in ents if x["name"] == E_DB)
        return r
    return f
def real_validator(calls=None):
    base = lambda p, s: V["validate"](p, s)
    if calls is not None:
        def base(p, s):
            r = V["validate"](p, s); calls.append((str(p), r[0])); return r
    return with_size(base)

# ================================================ fixtures
W = Path(tempfile.mkdtemp(prefix="stg-check-"))
def new_env(name, **kw):
    base = W / name; live = base / "brain"; live.mkdir(parents=True)
    dbp = live / "idrici_brain.db"
    con = V["make_db"](str(dbp), LATEST, rows=4); con.execute("PRAGMA journal_mode=WAL"); con.execute("INSERT INTO memories(id,content) VALUES('live1','LIVE-ROW')"); con.close()
    root = base / ROOT_NAME
    return base, live, root, StagingEngine(root, live, validator=real_validator(kw.pop("calls", None)), **kw)
def tree_state(p):
    out = {}
    for f in sorted(Path(p).rglob("*")):
        if f.is_file(): out[str(f.relative_to(p))] = (hashlib.sha256(f.read_bytes()).hexdigest(), f.stat().st_size, f.stat().st_mtime_ns)
        else: out[str(f.relative_to(p)) + "/"] = None
    return out
def write(base, name, data): p = base / name; p.write_bytes(data); return p
def big_db():
    def grow(live):
        for i in range(300): live.execute("INSERT INTO memories(id,content) VALUES(?,?)", (f"big{i}", "X" * 2000 + str(i)))
    return snapshot_bytes(mutate=grow)
def leftovers(root):
    return [str(p.relative_to(root)) for p in root.rglob("*") if p.is_dir() and (p.name.startswith(WORK_P) or p.name.startswith("idrici-validate-"))] if root.exists() else []
def inside(child, parent): return Path(os.path.abspath(child)).is_relative_to(os.path.abspath(parent))
def staged_dirs(root): return [p for p in root.glob(STAGED_P + "*")] if root.exists() else []

# ================================================ static contract
check({"validationFailed", "unsafeStagingLocation", "insufficientStorage", "permissionDenied", "extractionFailed", "interrupted", "checksumMismatch", "publishFailed"} <= CODES, "Dart declares the staging result codes")
check(STAGES == ["validating", "preparing", "extracting", "publishing", "done"], "Dart stages: validating, preparing, extracting, publishing, done")
check(DBFILE == "brain-staged.sqlite" and V["E_DB"] == "brain.sqlite", "staged file has a constant name, entry is brain.sqlite from the 3C1 format")
check(ROOT_NAME != "brain" and ROOT_NAME != "brain_backups", "staging root name differs from the live (brain) and backup (brain_backups) directories")

# ================================================ valid backup
base, live, root, eng = new_env("valid", calls=(calls := []))
live_before = tree_state(live)
good_db = snapshot_bytes(); gp = write(base, "good.idrici", build_zip(build_backup(dbbytes=good_db)))
r = eng.stage(gp)
check(len(calls) == 1 and calls[0][1] == "valid", "the existing 3C2-A validator was called once and accepted the backup")
check(r["ok"], f"valid backup staged ({r.get('code')})")
s = r["staged"]; sdir = Path(s["sessionDirectory"])
check(sdir.parent == root and sdir.name.startswith(STAGED_P), "published as <root>/staged-<id>")
check(sorted(p.name for p in sdir.iterdir()) == sorted([DBFILE, SESSION]), "session directory holds exactly the database and the metadata")
staged_bytes = Path(s["databasePath"]).read_bytes()
check(staged_bytes == good_db, "extracted file is byte-for-byte the database that was archived")
with zipfile.ZipFile(gp) as z:
    check(staged_bytes == z.read("brain.sqlite"), "extracted file equals the entry read by Python's own zipfile")
    check(sorted(z.namelist()) == sorted([E_MAN, E_SUM, E_DB]), "archive has the three 3C1 entries")
check(hashlib.sha256(staged_bytes).hexdigest() == s["databaseSha256"] == json.loads(zipfile.ZipFile(gp).read("manifest.json"))["database"]["sha256"], "metadata SHA-256 == staged file == manifest")
check(not (sdir / "manifest.json").exists() and not (sdir / "checksums.sha256").exists(), "other archive entries were NOT extracted")
meta = json.loads((sdir / SESSION).read_text())
check(meta["activated"] is False and meta["verified"] is False and meta["sessionId"] == sdir.name[len(STAGED_P):], "metadata: session id, verified=false, activated=false")
check(meta["brainId"] == counts_of(good_db)[1] and meta["sourceSchemaVersion"] == LATEST and meta["formatVersion"] == 1, "metadata: brainId, schema, format version recorded")
check(not leftovers(root), "no work directory left after success")
check(tree_state(live) == live_before, "live database directory identical (bytes, sizes, mtimes, listing) after staging")
check(not inside(sdir, live), "staged session is outside the live directory")
check(len(eng.list_sessions()) == 1, "listStagedSessions finds the retained session")
check(Path(s["databasePath"]).exists(), "successful staging output is retained (not deleted)")
check(zipfile.ZipFile(gp).testzip() is None and gp.read_bytes() == build_zip(build_backup(dbbytes=good_db)), "source archive unchanged")
# v1 backup is extracted unchanged (no migration in B1)
v1 = snapshot_bytes(version=1); p1 = write(base, "v1.idrici", build_zip(build_backup(dbbytes=v1, version=1)))
r1 = eng.stage(p1)
check(r1["ok"] and Path(r1["staged"]["databasePath"]).read_bytes() == v1 and r1["staged"]["sourceSchemaVersion"] == 1, "older schema (v1) extracted unchanged; NOT migrated")

# ================================================ invalid backups rejected before extraction
def rejected(label, data_or_path, vcode=None, name=None):
    b, lv, rt, e = new_env("inv_" + re.sub(r"\W+", "_", label)[:30], calls=(cl := []), extract_log=(xl := []))
    p = data_or_path if isinstance(data_or_path, Path) else write(b, "a.idrici", data_or_path)
    before = tree_state(lv); r = e.stage(p)
    ok = (not r["ok"]) and r["code"] == "validationFailed" and (vcode is None or r["vcode"] == vcode)
    check(ok, f"{label}: rejected by the 3C2-A validator ({r.get('vcode')})" )
    check(xl == [] and not staged_dirs(rt) and not leftovers(rt), f"{label}: nothing extracted, no work directory, no session")
    check(tree_state(lv) == before, f"{label}: live directory unchanged")
    return r
rejected("random bytes", os.urandom(5000), "archiveCorrupt")
rejected("empty file", b"", "archiveTruncated")
good_zip = build_zip(build_backup(dbbytes=good_db))
rejected("truncated archive", good_zip[: len(good_zip) // 2])
rejected("truncated archive (end record cut)", good_zip[:-10])
rejected("missing file", W / "nope.idrici", "archiveNotFound")
rejected("tampered database byte", build_zip(build_backup(dbbytes=good_db, db_after=bytes(b ^ 0xFF if i == 5000 else b for i, b in enumerate(good_db)))), "checksumMismatch")
rejected("unsupported schema 3", build_zip(build_backup(dbbytes=good_db, manifest_edit=lambda m: m["database"].__setitem__("schemaVersion", 3))), "unsupportedSchemaVersion")
rejected("unsupported format version 2", build_zip(build_backup(dbbytes=good_db, manifest_edit=lambda m: m.__setitem__("formatVersion", 2))), "unsupportedFormatVersion")
rejected("missing database entry", build_zip([it for it in build_backup(dbbytes=good_db) if it[0] != E_DB]), "missingEntry")
rejected("extra entry", build_zip(build_backup(dbbytes=good_db) + [("extra.txt", b"x")]), "unexpectedEntry")
rejected("duplicate database entry", build_zip(build_backup(dbbytes=good_db) + [(E_DB, good_db)]), "duplicateEntry")
rejected("deflate method", build_zip(build_backup(dbbytes=good_db), method=8), "unsupportedArchiveFeature")
# path traversal / absolute names in place of brain.sqlite or as extra entries
for hostile in ("../brain.sqlite", "/etc/passwd", "..\\evil", "C:\\Windows\\x", "sub/brain.sqlite", "a\0b", "..", "x" * 300):
    items = [(n if n != E_DB else hostile, d) for n, d in build_backup(dbbytes=good_db)]
    rejected(f"hostile entry name {hostile!r}", build_zip(items), "unsafeEntryName")
    items2 = build_backup(dbbytes=good_db) + [(hostile, b"evil")]
    rejected(f"extra hostile entry {hostile!r}", build_zip(items2), "unsafeEntryName")
# nothing was written outside any staging root
check(not any(p.name in ("evil", "passwd", "x" * 300) for p in W.rglob("*")), "no file named after a hostile entry exists anywhere")
# The engine also refuses, on its own, a database entry whose name is not exactly brain.sqlite (defence in depth: it looks it up by constant name)
check("reader.entry(kDatabaseEntry)" in code, "Dart looks the entry up by the constant name (never iterates entries to extract)")

# ================================================ TOCTOU: archive changes after validation
def swap_validator(newdata):
    inner = real_validator()
    def f(p, s):
        r = inner(p, s); Path(p).write_bytes(newdata); return r
    return f
for label, newdata, want in (
        ("same-size different database", build_zip(build_backup(dbbytes=good_db, db_after=bytes(b ^ 1 if i == 6000 else b for i, b in enumerate(good_db)))), "checksumMismatch"),
        ("different-size database", build_zip(build_backup(dbbytes=big_db())), "extractionFailed"),
        ("archive replaced by garbage", os.urandom(3000), "extractionFailed")):
    b, lv, rt, e = new_env("toctou_" + label[:8].replace(" ", "_"))
    p = write(b, "a.idrici", good_zip); e.validator = swap_validator(newdata)
    r = e.stage(p)
    check(not r["ok"] and r["code"] == want, f"archive swapped after validation ({label}): {want} (got {r.get('code')})")
    check(not leftovers(rt) and not staged_dirs(rt), f"archive swapped ({label}): work directory removed, nothing published")

# ================================================ unique dirs / many sessions
b, lv, rt, e = new_env("multi")
gp2 = write(b, "g.idrici", good_zip); other = write(b, "o.idrici", build_zip(build_backup(dbbytes=snapshot_bytes(rows=7))))
res = [e.stage(gp2) for _ in range(6)] + [e.stage(other) for _ in range(3)]
dirs = [x["staged"]["sessionDirectory"] for x in res if x["ok"]]
check(len(dirs) == 9 and len(set(dirs)) == 9, "9 sequential sessions: 9 distinct directories")
check(len({x["staged"]["sessionId"] for x in res}) == 9, "9 distinct session ids")
check(all(Path(x["staged"]["databasePath"]).exists() for x in res), "all 9 staged databases retained")
check(len(e.list_sessions()) == 9, "all 9 listed")
first_state = tree_state(Path(dirs[0]))
out = []
def worker(i): out.append(e.stage(gp2 if i % 2 else other))
ts = [threading.Thread(target=worker, args=(i,)) for i in range(12)]
[t.start() for t in ts]; [t.join() for t in ts]
cd = [x["staged"]["sessionDirectory"] for x in out if x["ok"]]
check(len(out) == 12 and len(cd) == 12 and len(set(cd)) == 12 and not set(cd) & set(dirs), "12 concurrent sessions: all succeed, all distinct, none reuse an earlier path")
check(tree_state(Path(dirs[0])) == first_state, "an earlier session is untouched by later sessions")
check(not leftovers(rt), "no work directory left after concurrent runs")
check(all(Path(x["staged"]["databasePath"]).read_bytes() in (good_db, other.read_bytes() and zipfile.ZipFile(other).read("brain.sqlite")) for x in out if x["ok"]), "every concurrent session holds an exact copy")
# a failing session does not disturb existing sessions
keep = tree_state(rt); bad = e.stage(write(b, "bad.idrici", b"junk" * 50))
staged_only = lambda st: {k: v for k, v in st.items() if k.startswith(STAGED_P)}
check(not bad["ok"] and staged_only(tree_state(rt)) == staged_only(keep), "a rejected backup leaves every existing staged session byte-identical")

# ================================================ location guard
for label, rootp in (("root == live directory", "LIVE"), ("root inside live directory", "LIVE/staging"), ("root contains live directory", "PARENT")):
    b = W / ("guard_" + re.sub(r"\W+", "_", label)); lv = b / "app" / "brain"; lv.mkdir(parents=True)
    rp = {"LIVE": lv, "LIVE/staging": lv / "staging", "PARENT": b / "app"}[rootp]
    gpp = write(b, "g.idrici", good_zip); before = tree_state(b / "app")
    e = StagingEngine(rp, lv, validator=real_validator()); r = e.stage(gpp)
    check(not r["ok"] and r["code"] == "unsafeStagingLocation", f"{label}: refused")
    check(tree_state(b / "app") == before, f"{label}: nothing created on disk")
b = W / "guard_ok"; (b / "app" / "brain").mkdir(parents=True)
check(StagingEngine(b / "app" / ROOT_NAME, b / "app" / "brain", validator=real_validator()).stage(write(b, "g.idrici", good_zip))["ok"], "sibling directory brain_restore_staging next to brain/ is accepted")
check(re.search(r"liveDatabaseDirectory", code.split("_guardLocation")[0].split("class BackupStagingEngine")[1] + code.split("void _guardLocation")[1]) is not None and code.count("liveDatabaseDirectory") == 4, "liveDatabaseDirectory is only declared, stored and used by the location guard")

# ================================================ interruption
def cancel_at(stage_name):
    t = Token(); return t, (lambda s: setattr(t, "cancelled", True) if s == stage_name else None)
for stg in ("validating", "preparing", "extracting", "publishing"):
    t = Token(); b, lv, rt, e = new_env("cancel_" + stg, on_stage=(lambda s, t=t, stg=stg: setattr(t, "cancelled", True) if s == stg else None))
    p = write(b, "g.idrici", good_zip); before = tree_state(lv); r = e.stage(p, t)
    check(not r["ok"] and r["code"] == "interrupted", f"cancelled when entering '{stg}': interrupted")
    check(not leftovers(rt) and not staged_dirs(rt), f"cancelled at '{stg}': no work directory, no published session")
    check(tree_state(lv) == before, f"cancelled at '{stg}': live directory unchanged")
t = Token(); b, lv, rt, e = new_env("cancel_pre"); t.cancelled = True
r = e.stage(write(b, "g.idrici", good_zip), t); check(not r["ok"] and r["code"] == "interrupted" and not rt.exists(), "cancelled before start: interrupted, nothing created (not even the staging root)")
# mid-stream interruption (multi-chunk database)
bigzip = build_zip(build_backup(dbbytes=big_db()))
check(len(big_db()) > 6 * CHUNK, f"large test database spans several chunks ({len(big_db())} bytes)")
t = Token(); b, lv, rt, e = new_env("cancel_mid", write_hook=lambda n, t=t: setattr(t, "cancelled", True) if n == 2 else None)
before = tree_state(lv); r = e.stage(write(b, "big.idrici", bigzip), t)
check(not r["ok"] and r["code"] == "interrupted" and r["stage"] == "extracting", "cancelled in the middle of the stream: interrupted at 'extracting'")
check(not leftovers(rt) and not staged_dirs(rt) and not list(rt.rglob(DBFILE)), "partial extracted file removed, nothing published")
check(tree_state(lv) == before, "live directory unchanged after a mid-stream interruption")

# ================================================ write failures
def failing(n_at, err):
    def hook(n):
        if n == n_at: raise OSError(err, os.strerror(err))
    return hook
for label, err, want in (("disk full (ENOSPC) on chunk 2", errno.ENOSPC, "insufficientStorage"), ("quota (EDQUOT)", errno.EDQUOT, "insufficientStorage"),
                         ("permission denied (EACCES)", errno.EACCES, "permissionDenied"), ("operation not permitted (EPERM)", errno.EPERM, "permissionDenied"),
                         ("I/O error (EIO)", errno.EIO, "extractionFailed")):
    b, lv, rt, e = new_env("wf_" + want + str(err), write_hook=failing(2, err)); before = tree_state(lv)
    r = e.stage(write(b, "big.idrici", bigzip))
    check(not r["ok"] and r["code"] == want, f"simulated write failure, {label}: {want} (got {r.get('code')})")
    check(not leftovers(rt) and not staged_dirs(rt) and not list(rt.rglob(DBFILE)), f"write failure, {label}: partial file and work directory removed")
    check(tree_state(lv) == before, f"write failure, {label}: live directory unchanged")
# faults injected at every stage boundary
for stg in ("validating", "preparing", "extracting", "publishing"):
    def hook(s, stg=stg):
        if s == stg: raise OSError(errno.ENOSPC, "No space left on device")
    b, lv, rt, e = new_env("stagefault_" + stg, on_stage=hook)
    r = e.stage(write(b, "g.idrici", good_zip))
    check(not r["ok"] and r["code"] == "insufficientStorage" and not leftovers(rt) and not staged_dirs(rt), f"ENOSPC raised when entering '{stg}': insufficientStorage, clean")
# free-space probe
b, lv, rt, e = new_env("probe", available=lambda root: 1000)
r = e.stage(write(b, "g.idrici", good_zip)); check(not r["ok"] and r["code"] == "insufficientStorage" and r["stage"] == "preparing" and not leftovers(rt) and not staged_dirs(rt), "free-space probe below need: insufficientStorage before extraction, clean")
b, lv, rt, e = new_env("probe_ok", available=lambda root: len(good_db) + MARGIN); check(e.stage(write(b, "g.idrici", good_zip))["ok"], "free-space probe exactly at need: accepted")
b, lv, rt, e = new_env("probe_unknown", available=lambda root: None); check(e.stage(write(b, "g.idrici", good_zip))["ok"], "unknown free space (null): staging proceeds")
# staging root cannot be created
b, lv, rt, e = new_env("rootfile"); rt.parent.mkdir(exist_ok=True); rt.write_text("a file, not a directory")
r = e.stage(write(b, "g.idrici", good_zip)); check(not r["ok"] and not staged_dirs(rt), f"staging root blocked by a regular file: refused, nothing staged ({r.get('code')}; the transcribed validator reports it as an internal error)")
stub = lambda p, sc: ("invalid", "scratchUnavailable", "scratch not writable")
b, lv, rt, e = new_env("scratchmap"); e.validator = stub
r = e.stage(write(b, "g.idrici", good_zip)); check(not r["ok"] and r["code"] == "stagingUnavailable" and r["stage"] == "validating", "validator code scratchUnavailable is reported as stagingUnavailable (the backup itself was not judged)")
check("validation.code == BackupValidationCode.scratchUnavailable" in code, "Dart contains the scratchUnavailable -> stagingUnavailable mapping")
# REAL disk-full on a size-limited tmpfs, when the sandbox allows mounting
mnt = Path(tempfile.mkdtemp(prefix="stg-tmpfs-")); bigdb = big_db()
mounted = subprocess.run(["mount", "-t", "tmpfs", "-o", f"size={(len(bigdb) * 2 + 262144) // 1024}k", "tmpfs", str(mnt)], capture_output=True).returncode == 0
if mounted:
    try:
        base = mnt / "app"; (base / "brain").mkdir(parents=True)
        arch = W / "bigreal.idrici"; arch.write_bytes(bigzip)
        def fill(s):
            if s == "preparing":   # another writer takes the space after validation: extraction must hit a REAL ENOSPC
                with open(base / "filler", "wb") as f:   # leave less than half the database free
                    while os.statvfs(mnt).f_bavail * os.statvfs(mnt).f_frsize > len(bigdb) // 2:
                        f.write(b"\0" * 4096); f.flush()
        e = StagingEngine(base / ROOT_NAME, base / "brain", validator=real_validator(), on_stage=fill)
        r = e.stage(arch)
        check(not r["ok"] and r["code"] == "insufficientStorage" and r["stage"] == "extracting", f"REAL disk full during extraction (tmpfs): insufficientStorage at 'extracting' (got {r.get('code')}, stage {r.get('stage')})")
        check(not leftovers(base / ROOT_NAME) and not list((base / ROOT_NAME).rglob(DBFILE)) and not staged_dirs(base / ROOT_NAME), "REAL disk full: partial file and work directory removed, nothing published")
        (base / "filler").unlink(); e.on_stage = None
        check(e.stage(arch)["ok"], "REAL tmpfs: after space is freed the same backup stages normally")
        # disk already full BEFORE validation: reported through the validator's own code, still clean
        try:
            with open(base / "filler2", "wb") as f:
                while True: f.write(b"\0" * 4096); f.flush()
        except OSError: pass
        r2 = e.stage(arch)
        check(not r2["ok"] and not any(p.name.startswith(WORK_P) and p.is_dir() for p in (base / ROOT_NAME / TMP).glob("*")), f"REAL disk full before validation: refused cleanly (code {r2.get('code')}/{r2.get('vcode')}), no work dir")
    finally:
        subprocess.run(["umount", str(mnt)], capture_output=True)
else:
    print("SKIP real size-limited tmpfs test (cannot mount in this sandbox)")
shutil.rmtree(mnt, ignore_errors=True)

# ================================================ read-only staging directory (non-root only)
if os.geteuid() != 0:
    b, lv, rt, e = new_env("ro"); rt.mkdir(); rt.chmod(0o500)
    r = e.stage(write(b, "g.idrici", good_zip)); rt.chmod(0o700)
    check(not r["ok"] and r["code"] == "permissionDenied", "read-only staging root: permissionDenied")
else:
    print("SKIP read-only directory test (running as root; replaced by the EACCES/EPERM injections above)")

# ================================================ cleanup / killed process / discard / list
b, lv, rt, e = new_env("stale"); ok1 = e.stage(write(b, "g.idrici", good_zip))
(rt / TMP / (WORK_P + "dead")).mkdir(parents=True); (rt / TMP / (WORK_P + "dead") / DBFILE).write_bytes(b"partial")
(rt / TMP / VSCR / "idrici-validate-old").mkdir(parents=True); (rt / TMP / VSCR / "idrici-validate-old" / "validation-inspect.sqlite").write_bytes(b"x")
(rt / TMP / "unrelated").mkdir(); sess_before = tree_state(Path(ok1["staged"]["sessionDirectory"]))
seen_active = []
def probe(s):
    if s == "extracting": seen_active.append(e.cleanup_stale())
e.on_stage = probe; e.stage(write(b, "g2.idrici", good_zip)); e.on_stage = None
check(seen_active == [0], "cleanup does nothing while a staging run is active")
n = e.cleanup_stale()
check(n == 2 and not (rt / TMP / (WORK_P + "dead")).exists() and not (rt / TMP / VSCR / "idrici-validate-old").exists(), "cleanup removed killed-process leftovers (work dir + validator scratch)")
check((rt / TMP / "unrelated").exists(), "cleanup leaves unrelated directories alone")
check(tree_state(Path(ok1["staged"]["sessionDirectory"])) == sess_before and len(e.list_sessions()) == 2, "cleanup never touches finished staged sessions")
e2 = StagingEngine(rt, lv, validator=real_validator()); check(len(e2.list_sessions()) == 2, "a new engine instance (app restart) lists the retained sessions")
# corrupted sessions are not listed
bad_dir = rt / (STAGED_P + "broken"); bad_dir.mkdir(); (bad_dir / SESSION).write_text("{not json"); (bad_dir / DBFILE).write_bytes(b"x")
size_dir = rt / (STAGED_P + "wrongsize"); size_dir.mkdir(); j = json.loads((Path(ok1["staged"]["sessionDirectory"]) / SESSION).read_text()); (size_dir / SESSION).write_text(json.dumps(j)); (size_dir / DBFILE).write_bytes(b"short")
act = rt / (STAGED_P + "activated"); act.mkdir(); j2 = dict(j, activated=True); (act / SESSION).write_text(json.dumps(j2)); (act / DBFILE).write_bytes(b"x" * j["databaseSizeBytes"])
check(len(e2.list_sessions()) == 2, "sessions with bad JSON, wrong size, or activated=true are not listed")
# discard
tgt = ok1["staged"]["sessionDirectory"]
check(e2.discard(live) is False and live.exists(), "discard refuses the live directory")
check(e2.discard(str(rt / TMP)) is False and e2.discard(str(rt / ".." / ROOT_NAME / (STAGED_P + "x"))) is False, "discard refuses non-session paths")
check(e2.discard(str(rt / (STAGED_P + "nonexistent"))) is False, "discard of an absent session returns false")
check(e2.discard(tgt) is True and not Path(tgt).exists() and len(e2.list_sessions()) == 1, "discard removes exactly the named session")
check(tree_state(lv)["idrici_brain.db"][0] == hashlib.sha256((lv / "idrici_brain.db").read_bytes()).hexdigest(), "live database still present after discard")

# ================================================ live database unchanged, still usable, never staged-over
b, lv, rt, e = new_env("liveproof"); dbp = lv / "idrici_brain.db"
import sqlite3
def live_rows():
    c = sqlite3.connect(f"file:{dbp}?mode=ro", uri=True); n = c.execute("SELECT COUNT(*) FROM memories").fetchone()[0]; ids = c.execute("SELECT id FROM memories ORDER BY id").fetchall(); c.close(); return n, ids
rows0, st0 = live_rows(), tree_state(lv)
for p in (write(b, "g.idrici", good_zip), write(b, "bad.idrici", b"zzz" * 99), write(b, "v1.idrici", build_zip(build_backup(dbbytes=v1, version=1))), write(b, "big.idrici", bigzip)):
    e.stage(p)
t = Token(); e.on_stage = lambda s: setattr(t, "cancelled", True) if s == "extracting" else None; e.stage(write(b, "g3.idrici", good_zip), t)
check(tree_state(lv) == st0 and live_rows() == rows0, "after 6 runs (ok, rejected, v1, large, cancelled): live files and live rows identical")
c = sqlite3.connect(dbp); c.execute("INSERT INTO memories(id,content) VALUES('after','still writable')"); c.commit(); c.close()
check(live_rows()[0] == rows0[0] + 1, "live database remains writable (nothing locked or replaced)")
check(not any(inside(p, lv) for p in rt.rglob("*")), "no staging file lives inside the live directory")

# ================================================ static checks on the Dart source
for pat, why in ((r"\bprint\(", "print"), (r"debugPrint", "debugPrint"), (r"\blog\(", "log()"), (r"stdout|stderr", "stdout/stderr")):
    check(not re.search(pat, code), f"staging never logs ({why})")
for bad in ("sqlite3", "BrainDatabase", "BrainStorage(", "BrainMigrator", "brainMigrations", "migrate", "integrity_check", "integrityCheck", "foreign_key", "PRAGMA", "activate(", "rollback", "Rollback", "replace", "copy(", "OpenMode"):
    check(bad not in code, f"B1 staging contains no '{bad}' (out of scope: verification/migration/activation)")
check(code.count("work.rename(") == 1 and code.count(".rename(") == 1, "exactly one rename: work directory -> staged-<id>")
deletes = re.findall(r"(\w+)\.delete\(recursive: true\)", code)
check(sorted(deletes) == ["c", "dir", "e", "work"], f"recursive deletes only on: failed work dir, discard target, stale work/scratch dirs ({sorted(deletes)})")
check("StoredZipReader" in code and code.count("validator.validate(") == 1 and code.index("validator.validate(") < code.index("createTemp(") < code.index("_extract(\n"), "order in stage(): validate -> createTemp -> extract")
check(re.search(r"File\('\$\{work\.path\}\$_sep\$kStagedDatabaseFileName'\)", code) is not None, "extraction target = private work dir + constant file name")
check(len(re.findall(r"\.create\(exclusive: true\)", code)) == 1, "extraction target created exclusively (never overwrites)")
check("reader.open(entry)" in code and not re.search(r"\be\.name\b", code), "no archive entry name is used to build a path")
for imp in re.findall(r"import '([^']+)';", src):
    if imp.startswith(("package:", "dart:")): continue
    check((LIB / "backup" / imp).resolve().exists(), f"import resolves: {imp}")
check(re.search(r"import '\.\./brain/brain_storage_location\.dart' show InternalBrainLocationProvider;", src) and "BrainStorageLocation" not in code, "only the directory-name constant is imported from the storage layer")
check(code.count("{") == code.count("}") and code.count("(") == code.count(")") and code.count("[") == code.count("]"), "braces/parentheses/brackets balanced")
check(not re.search(r"^import 'dart:math'", src, re.M), "no unused dart:math import")
# untouched earlier parts
val = (LIB / "backup/backup_validator.dart").read_text()
check("staging" not in val.lower() or "Staging (3C2-B) will call" in val, "validator source unchanged in behaviour (only its original comment mentions staging)")
check(Path(ROOT / "android_app/test/backup/backup_staging_test.dart").exists(), "Dart test file exists (NOT executed here)")
dt = (ROOT / "android_app/test/backup/backup_staging_test.dart").read_text()
check(len(re.findall(r"^\s*test\(", dt, re.M)) >= 20, f"Dart test file declares {len(re.findall(r'^\s*test\(', dt, re.M))} tests")
check(code.count("class BackupStagingEngine") == 1 and "enum BackupStagingStage" in code, "single engine class")

# ================================================ non-vacuity: mutants must be caught
def battery(flags):
    """Compact subset; returns list of failed expectations for an engine built with `flags`."""
    bad = []
    b = W / ("mut_" + "_".join(sorted(flags)) + str(os.urandom(2).hex())); lv = b / "brain"; lv.mkdir(parents=True)
    (lv / "idrici_brain.db").write_bytes(b"LIVE-DATA")
    mk = lambda **k: StagingEngine(b / ROOT_NAME, lv, validator=real_validator(), flags=flags, **k)
    gz = write(b, "g.idrici", good_zip)
    r = mk().stage(gz)
    if not r["ok"] or Path(r["staged"]["databasePath"]).read_bytes() != good_db: bad.append("valid")
    junk = write(b, "j.idrici", b"junk" * 40); xl = []
    r = mk(extract_log=xl).stage(junk)
    if r["ok"] or xl: bad.append("invalid-before-extraction")
    d1 = [mk().stage(gz) for _ in range(3)]
    if len({x["staged"]["sessionDirectory"] for x in d1 if x["ok"]}) != 3: bad.append("unique")
    t = Token(); r = mk(write_hook=lambda n: setattr(t, "cancelled", True) if n == 1 else None).stage(write(b, "big.idrici", bigzip), t)
    if r["ok"] or leftovers(b / ROOT_NAME) and any(p.name.startswith(WORK_P) for p in (b / ROOT_NAME / TMP).glob("*")): bad.append("cleanup-after-cancel")
    r = mk(write_hook=failing(1, errno.ENOSPC)).stage(write(b, "big2.idrici", bigzip))
    if r.get("code") != "insufficientStorage" or any(p.name.startswith(WORK_P) for p in (b / ROOT_NAME / TMP).glob("*")): bad.append("cleanup-after-write-failure")
    e3 = mk(); e3.validator = swap_validator(build_zip(build_backup(dbbytes=good_db, db_after=bytes(b_ ^ 1 if i == 6000 else b_ for i, b_ in enumerate(good_db)))))
    if e3.stage(write(b, "t.idrici", good_zip))["ok"]: bad.append("toctou")
    e4 = StagingEngine(lv / "staging", lv, validator=real_validator(), flags=flags)
    if e4.stage(gz)["ok"]: bad.append("location-guard")
    ok = mk().stage(gz)
    if (lv / "idrici_brain.db").read_bytes() != b"LIVE-DATA" or not ok.get("ok") or not Path(ok["staged"]["databasePath"]).exists(): bad.append("live-or-retained")
    return bad
check(battery(()) == [], "mutation baseline: unmodified transcription passes the compact battery")
for flag, expect in (("no_validation", "invalid-before-extraction"), ("no_sha_check", "toctou"), ("no_cleanup", "cleanup-after-write-failure"),
                     ("fixed_dir", "unique"), ("no_location_guard", "location-guard")):
    got = battery((flag,))
    check(expect in got, f"mutant '{flag}' is detected (battery failed: {got})")
# mutant on the Dart source guard: inject a sqlite3 import and a copy() into a scratch copy; static checks must see them
mut_src = src + "\nimport 'package:sqlite3/sqlite3.dart';\nvoid x(){ File('a').copy('b'); }\n"
mut_code = re.sub(r"//.*", "", mut_src)
check("sqlite3" in mut_code and "copy(" in mut_code, "static-guard mutant (sqlite3 import / copy added) would be caught by the 'contains no' checks")

shutil.rmtree(W, ignore_errors=True)
print(f"\nrun complete; failures: {len(fails)}")
sys.exit(1 if fails else 0)
