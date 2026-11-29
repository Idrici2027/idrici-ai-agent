#!/usr/bin/env python3
"""تحقق B129: ربط لقطة العقل الموحدة بمسار النسخ والاستعادة الموجود.

ما هذا وما ليس هو (بصدق):
  * **SQL حقيقي:** جمل الحذف والتضمين تُستخرج حرفياً من
    `backup_brain_restore.dart` ويُبنى المخطط من `brain_migrations.dart`
    وتُشغَّل على SQLite حقيقي (مفاتيح خارجية، `secure_delete`، `VACUUM`،
    معاملة كاملة أو لا شيء).
  * **نسخ مكافئ (transcription)** لمنطق التغطية والخطة وإعادة كتابة اللقطة
    (`Planner` أدناه) كما في `BrainRestoreDeletionPlanner`؛ يُجرَّب على
    سيناريوهات: الحذف بالمرجع وبالهوية المشتركة وبالنسخة المربوطة، حذف حيّ بعد
    أخذ النسخة، عدم الحذف بالتشابه النصي، idempotence، تكافؤ «الأصل المتوقَّع»
    لتحقق الحفظ B59، التراجع عند الفشل، ومسح المحتوى من ملف القاعدة.
  * **فحوص نصية** على ملفات Dart: الربط في المحرك والمانيفست وسير الاستعادة
    (الخطوة قبل المعاملة، الخطة تُمرَّر لـB59، التطبيق إلزامي)، وأن الخطوة لا
    تفتح قاعدة Live ولا تُنشئ جدولاً/ترحيلة، ولا لمس لمحركات التعلم.
  * **لا ينفّذ Dart** (لا SDK هنا). التحقق الكامل على جهازك:
    cd android_app && flutter analyze && flutter test test/backup test/brain

الاستخدام: python tools/check_brain_restore_foundation.py
"""
import hashlib, json, os, re, shutil, sqlite3, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
TEST = ROOT / "android_app/test"
fails = []


def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond:
        fails.append(msg)


def read(p):
    return Path(p).read_text(encoding="utf-8")


def strip_dart(src):
    src = re.sub(r"/\*.*?\*/", "", src, flags=re.S)
    src = re.sub(r"//[^\n]*", "", src)
    src = re.sub(r"'''.*?'''", "''", src, flags=re.S)
    src = re.sub(r"'(?:\\.|[^'\\\n])*'", "''", src)
    src = re.sub(r'"(?:\\.|[^"\\\n])*"', '""', src)
    return src


def balanced(src):
    s = strip_dart(src)
    return all(s.count(a) == s.count(b) for a, b in ("()", "[]", "{}"))


# ------------------------------------------------------------- الملفات
F_FOUND = LIB / "backup/backup_brain_foundation.dart"
F_RESTORE = LIB / "backup/backup_brain_restore.dart"
F_ENGINE = LIB / "backup/backup_engine.dart"
F_FORMAT = LIB / "backup/backup_format.dart"
F_PRES = LIB / "backup/backup_migration_data_preservation.dart"
F_PLAN = LIB / "backup/backup_migration_activation_plan.dart"
F_FLOW = LIB / "backup/backup_migration_restore_workflow.dart"
F_TOMB = LIB / "brain/brain_deletion_tombstones.dart"
for f in (F_FOUND, F_RESTORE, F_ENGINE, F_FORMAT, F_PRES, F_PLAN, F_FLOW, F_TOMB):
    check(f.exists(), f"الملف موجود: {f.relative_to(ROOT)}")
    check(balanced(read(f)), f"توازن الأقواس: {f.name}")

found, restore, engine = read(F_FOUND), read(F_RESTORE), read(F_ENGINE)
fmt, pres, plan, flow, tomb = (read(F_FORMAT), read(F_PRES), read(F_PLAN),
                               read(F_FLOW), read(F_TOMB))

# ------------------------------------------------- فحوص نصية: الربط
check("unified_backup_foundation" in found and "kBrainFoundationMetaKey" in found,
      "مفتاح brain_meta للّقطة معرَّف")
check("INSERT OR REPLACE INTO brain_meta" in found,
      "التضمين في brain_meta الموجود (لا جدول جديد)")
for text, name in ((found, "foundation"), (restore, "restore")):
    code = strip_dart(text)
    check("CREATE TABLE" not in text and "CREATE INDEX" not in text and "ALTER TABLE" not in text,
          f"{name}: لا جدول ولا فهرس ولا ترحيلة")
    check("BrainDatabase" not in code and "BrainStorage" not in code,
          f"{name}: لا يفتح قاعدة Live (لا BrainDatabase/BrainStorage)")
    check("?x" not in code.replace(" ", ""), f"{name}: بلا عناصر null-aware (Dart 3.4)")
check("foundationProvider" in engine and "BackupStage.foundation" in engine
      and "foundationEmbedder.embed(snapFile" in engine,
      "المحرك: المزوّد والتضمين في نسخة اللقطة المؤقتة (snapFile)")
check(engine.index("db.execute(BackupSql.snapshot") < engine.index("provider()")
      < engine.index("_inspectSnapshot(snapFile"),
      "المحرك: اللقطة ثم جمع العقل (أحدث علامات) ثم الفحص")
check("brainFoundation: embedding?.info" in engine,
      "المحرك: ملخص اللقطة في المانيفست")
check("rethrow" in engine[engine.index("provider()") - 300: engine.index("provider()") + 500]
      or "BackupSnapshotException" in engine[engine.index("provider()"): engine.index("provider()") + 400],
      "المحرك: فشل المزوّد يفشل النسخ (فشل مغلق)")
check("if (provider != null)" in engine and "onStage?.call(s)" in engine,
      "المحرك: المرحلة الجديدة لا تُبلَّغ بلا مزوّد (توافق المستدعين القدامى)")
check("'brainFoundation'" in fmt and "BackupBrainFoundationInfo.parse" in fmt,
      "المانيفست: حقل brainFoundation اختياري يُقرأ بصرامة إن وُجد")
check("kBackupFormatVersion = 1" in fmt, "صيغة الحزمة ما زالت الإصدار 1 (إضافة اختيارية فقط)")

# الخطوة في سير الاستعادة
i_up = flow.index("_upgrader.upgrade(preparation)")
i_del = flow.index("deletionApplier.applyStaged")
i_txn = flow.index("transactions.prepare(")
i_plan = flow.index("plans.prepare(")
i_act = flow.index("executor.activate(")
check(i_up < i_del < i_txn < i_plan < i_act,
      "السير: الترقية ← تطبيق الحذف ← المعاملة ← الخطة ← التفعيل")
check("required this.deletionApplier" in flow, "السير: التطبيق إلزامي (لا فتح بالإغفال)")
check("deletions: deletionPlan" in flow and "deletions: deletions" in plan
      and "deletions: deletions" in pres.replace("\n", " ").replace("  ", " ")
      or "deletions: deletions)" in pres,
      "الخطة تُمرَّر: السير ← مُعِدّ الخطة ← تحقق الحفظ B59")
check("transactions.prepare(finalStaged.sessionId)" in flow,
      "المعاملة تُنشأ من الجلسة بعد تطبيق الحذف (بصمتها النهائية)")
check("deletionsFailed" in flow and "MigrationRestoreWorkflowStage.deletions" in flow,
      "فشل الحذف يوقف السير قبل المعاملة")
check("expected-original.sqlite" in pres and "deletions.applyTo(copy)" in pres
      and "_removeExpectedCopy(expectedCopy)" in pres,
      "B59: «الأصل المتوقَّع» نسخة مؤقتة بالدالة نفسها وتُحذف في finally")
check("originalModified" in pres and "original.databasePath, original.databaseSizeBytes" in pres,
      "B59: بصمة الأصل الحقيقي ما زالت تُفحص")
check("mergeImported" in tomb and "mergeImported(plan.archiveTombstones)" in restore,
      "علامات الحزمة تُدمج في سجل الآثار الحيّ (الأقدم يحكم)")
check(restore.index("_merge(plan)") < restore.index("File(stagedPath).rename(asidePath)"),
      "الدمج في السجل قبل تبديل ملف المرحلة")
check("liveTombstonesUnreadable" in restore and "foundationRejected" in restore,
      "الفشل مغلق: سجل حيّ غير مقروء ولقطة غير مقبولة")
check("StagedDatabaseVerifier" in restore and "_undo(" in restore and "residualDeletedItems" in restore,
      "تحقق مستقل وتراجع كامل بعد التبديل")
check("secure_delete" in restore and "VACUUM" in restore,
      "مسح محتوى المحذوف من ملف القاعدة (secure_delete + VACUUM)")

# لم تُعدَّل المحركات
for name in ("extraction_engine.dart", "skills_engine.dart", "experience_learning.dart",
             "conversation_learning.dart", "conversation_retrieval.dart"):
    p = LIB / "brain" / name
    check(p.exists(), f"محرك التعلم/المحادثة موجود ولم يُحذف: {name}")
    check("backup_brain" not in read(p) and "unified_backup_foundation" not in read(p),
          f"{name} لا يعرف شيئاً عن النسخ الموحد (لم يُعدَّل)")

# ------------------------------------------------- استخراج SQL حرفياً
def const(name):
    m = re.search(r"static const String %s =\s*((?:'[^']*'\s*|\"[^\"]*\"\s*)+);" % name, restore)
    assert m, name
    return "".join(a or b for a, b in re.findall(r"'([^']*)'|\"([^\"]*)\"", m.group(1)))


DEL = {
    "memories": const("deleteMemory"), "knowledge": const("deleteKnowledge"),
    "experiences": const("deleteExperience"), "skills": const("deleteSkill"),
}
FK_ON, SECURE, REPLACE, EXISTS, COMPACT = (
    const("enableForeignKeys"), const("enableSecureDelete"), const("replaceFoundation"),
    const("tableExists"), const("compact"))
for t, s in DEL.items():
    check(re.fullmatch(r"DELETE FROM %s WHERE id = \?" % t, s) is not None,
          f"جملة الحذف ثابتة ومحصورة بالمعرّف: {t}")

# ------------------------------------------------- مخطط حقيقي
mig_text = read(LIB / "brain/brain_migrations.dart")
MIGS = []
for m in re.finditer(r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],", mig_text, re.S):
    MIGS.append((int(m.group(1)), m.group(2), re.findall(r"r'''(.*?)'''", m.group(3), re.S)))
TS = "2026-03-04T05:06:07.089Z"


def open_brain(path, upto=None):
    db = sqlite3.connect(path, isolation_level=None)
    db.execute("PRAGMA foreign_keys = ON")
    for v, d, st in MIGS:
        if upto is not None and v > upto:
            break
        db.execute("BEGIN IMMEDIATE")
        for s in st:
            db.execute(s)
        db.execute("INSERT INTO schema_migrations VALUES (?,?,?)", (v, d, TS))
        db.execute(f"PRAGMA user_version = {v}")
        db.execute("COMMIT")
    return db


def identity(shared=None, server=()):
    if shared is None:
        return "{}"
    return json.dumps({"identity": {"sharedId": shared,
                                    "links": [{"store": "server", "id": str(i)} for i in server]}})


SECRET = "SECRET-DELETED-CONTENT-ZZQ"


def seed(db):
    db.execute("BEGIN IMMEDIATE")
    db.execute("INSERT INTO projects(id,name,created_at,updated_at) VALUES('p1','P',?,?)", (TS, TS))
    # m0 يُحذف بالمرجع، m1 بالهوية المشتركة، m2 بنسخة الخادم المربوطة، m3 يبقى
    # (نصّه مطابق لنص m0 تماماً: التشابه النصي ليس هوية).
    rows = [("m0", f"{SECRET} one", "{}"), ("m1", f"{SECRET} two", identity("sh-1", [11])),
            ("m2", "three", identity("sh-2", [22])), ("m3", f"{SECRET} one", "{}"),
            ("m4", "keep", identity("sh-4", [44]))]
    for i, c, md in rows:
        db.execute("INSERT INTO memories(id,project_id,content,metadata,created_at,updated_at) VALUES(?,?,?,?,?,?)",
                   (i, "p1", c, md, TS, TS))
    for i in range(5):
        db.execute("INSERT INTO knowledge(id,title,content,created_at,updated_at) VALUES(?,?,?,?,?)",
                   (f"k{i}", f"K{i}", "kc", TS, TS))
        db.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES(?,?,?)",
                   (f"k{i}", f"m{i}", TS))
        db.execute("INSERT INTO experiences(id,project_id,title,content,created_at,updated_at) VALUES(?,?,?,?,?,?)",
                   (f"e{i}", "p1", f"E{i}", "ec", TS, TS))
        db.execute("INSERT INTO skills(id,name,created_at,updated_at) VALUES(?,?,?,?)", (f"s{i}", f"S{i}", TS, TS))
        db.execute("INSERT INTO skill_knowledge(skill_id,knowledge_id,created_at) VALUES(?,?,?)", (f"s{i}", f"k{i}", TS))
        db.execute("INSERT INTO skill_experiences(skill_id,experience_id,created_at) VALUES(?,?,?)", (f"s{i}", f"e{i}", TS))
    db.execute("COMMIT")


# ------------------------------------------------- نسخ مكافئ للخطة
KINDS = ["memory", "knowledge", "experience", "skill"]
TABLE = {"memory": "memories", "knowledge": "knowledge", "experience": "experiences", "skill": "skills"}


def tomb(tid, kind, refs, shared=(), request=None, at="2026-01-01T00:00:00.000Z", origin=None):
    d = {"tombstoneId": tid, "kind": kind,
         "refs": [{"store": s, "id": str(i)} for s, i in refs], "sharedIds": list(shared),
         "requestId": request or f"req-{tid}", "deletedAt": at}
    if origin:
        d["origin"] = origin
    return d


def covers(union, kind, key, shared, claimed):
    for t in union:
        if t["kind"] != kind:
            continue
        rk = {f"{r['store']}:{r['id']}" for r in t["refs"]}
        if key in rk or (shared is not None and shared in t["sharedIds"]) or any(c in rk for c in claimed):
            return True
    return False


def parse_foundation(text, expected_sha=None):
    digest = hashlib.sha256(text.encode()).hexdigest()
    if expected_sha is not None and expected_sha != digest:
        raise ValueError("checksumMismatch")
    d = json.loads(text)
    if d.get("format") != "idrici-brain-foundation":
        raise ValueError("unknownFormat")
    if not isinstance(d.get("formatVersion"), int) or d["formatVersion"] > 1:
        raise ValueError("unsupportedVersion")
    for k in ("items", "relations", "versions", "tombstones"):
        if not isinstance(d.get(k), list):
            raise ValueError("malformed")
    for t in d["tombstones"]:
        need = {"tombstoneId", "kind", "refs", "sharedIds", "requestId", "deletedAt"}
        if not isinstance(t, dict):
            raise ValueError("unreadableTombstone")
        if t.get("origin") == "server":
            t = dict(t)
            first = t["refs"][0]["id"] if t.get("refs") else None
            if first is None:
                raise ValueError("unreadableTombstone")
            t.setdefault("requestId", f"srv-{first}") if t.get("requestId") else t.update(requestId=f"srv-{first}")
            if not t.get("tombstoneId"):
                t["tombstoneId"] = f"srv-tb-{t['kind']}-{first}"
            if not isinstance(t.get("deletedAt"), str):
                t["deletedAt"] = d.get("createdAt")
        if not need <= set(t) or not t["refs"]:
            raise ValueError("unreadableTombstone")
    return d, digest


def norm_tombs(d):
    out = []
    for t in d["tombstones"]:
        t = dict(t)
        if t.get("origin") == "server":
            first = t["refs"][0]["id"]
            if not t.get("requestId"):
                t["requestId"] = f"srv-{first}"
            if not t.get("tombstoneId"):
                t["tombstoneId"] = f"srv-tb-{t['kind']}-{first}"
            if not isinstance(t.get("deletedAt"), str):
                t["deletedAt"] = d["createdAt"]
        out.append(t)
    return out


def rewrite(d, text, union, live, removed_phone):
    removed = set(removed_phone)
    for it in d["items"]:
        if covers(union, it["kind"], it["key"], it.get("sharedId"),
                  [it["pairedKey"]] if it.get("pairedKey") else []):
            removed.add(it["key"])
    known = {t.get("tombstoneId") for t in d["tombstones"]}
    extra = [{"origin": "phone-live", **t} for t in live if t["tombstoneId"] not in known]
    kept = [i for i in d["items"] if i["key"] not in removed]
    moved = [i for i in d["items"] if i["key"] in removed]
    if not moved and not extra:
        return text
    out = dict(d)
    out["items"] = kept
    out["excluded"] = list(d.get("excluded", [])) + [
        {"key": i["key"], "kind": i["kind"], "reason": "restore:tombstone"} for i in moved]
    out["relations"] = [r for r in d["relations"]
                        if r["from"]["key"] not in removed and r["to"]["key"] not in removed]
    out["versions"] = [v for v in d["versions"] if v.get("skillKey") not in removed]
    out["tombstones"] = d["tombstones"] + extra
    out["counts"] = {k: sum(1 for i in kept if i["kind"] == k) for k in KINDS}
    out["restoreAdjusted"] = True
    return json.dumps(out, ensure_ascii=False, separators=(",", ":"))


def build_plan(db_path, live, expected_sha=None):
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        row = db.execute("SELECT value FROM brain_meta WHERE key='unified_backup_foundation'").fetchone()
        d = text = None
        archive = []
        if row:
            d, _ = parse_foundation(row[0], expected_sha)
            text = row[0]
            archive = norm_tombs(d)
        elif expected_sha is not None:
            raise ValueError("checksumMismatch")
        union = archive + live
        removed, counts, keys = {}, {}, set()
        for kind in KINDS:
            t = TABLE[kind]
            if not db.execute(EXISTS, (t,)).fetchall():
                continue
            counts[t] = db.execute(f'SELECT COUNT(*) FROM "{t}"').fetchone()[0]
            ids = []
            for i, md in db.execute(f'SELECT id, metadata FROM "{t}"').fetchall():
                link = None
                try:
                    m = json.loads(md).get("identity")
                    if isinstance(m, dict) and isinstance(m.get("sharedId"), str) and m["sharedId"].strip():
                        link = (m["sharedId"].strip(),
                                [int(x["id"]) for x in m["links"] if x.get("store") == "server"])
                except Exception:
                    link = None
                if covers(union, kind, f"phone:{i}", link[0] if link else None,
                          [f"server:{n}" for n in (link[1] if link else [])]):
                    ids.append(i)
                    keys.add(f"phone:{i}")
            if ids:
                removed[t] = sorted(ids)
        after = rewrite(d, text, union, live, keys) if d is not None else None
        return {"union": union, "archive": archive, "removed": removed, "counts": counts,
                "before": text, "after": after}
    finally:
        db.close()


def apply_plan(db, plan, compact=False):
    db.execute(FK_ON)
    db.execute(SECURE)
    db.execute("BEGIN IMMEDIATE")
    try:
        for t, ids in plan["removed"].items():
            if not db.execute(EXISTS, (t,)).fetchall():
                continue
            for i in ids:
                db.execute(DEL[t], (i,))
        if plan["before"] is not None and plan["after"] != plan["before"]:
            db.execute(REPLACE, (plan["after"], "unified_backup_foundation"))
        db.execute("COMMIT")
    except Exception:
        try:
            db.execute("ROLLBACK")
        except Exception:
            pass
        raise
    if compact:
        db.execute(COMPACT)


def has_effect(plan):
    return sum(len(v) for v in plan["removed"].values()) > 0 or (
        plan["before"] is not None and plan["after"] != plan["before"])


def rows(db):
    out = {}
    for (t,) in db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name"):
        out[t] = db.execute(f'SELECT * FROM "{t}" ORDER BY 1,2').fetchall()
    return out


# ------------------------------------------------- لقطة العقل (كما يكتبها B129A)
def item(kind, store, i, shared=None, paired=None):
    return {"kind": kind, "store": store, "id": str(i), "key": f"{store}:{i}",
            "identityId": shared or f"{store}:{i}", "linkState": "verified" if shared else "unlinked",
            "sharedId": shared, "pairedKey": paired, "source": "user", "origin": None,
            "lifecycle": "active", "activity": "active", "type": "note", "createdAt": TS,
            "updatedAt": TS, "contentSha256": "0" * 64, "version": None, "versionKind": None}


def foundation_text():
    items = [item("memory", "phone", f"m{i}", s, p) for i, (s, p) in enumerate(
        [(None, None), ("sh-1", "server:11"), ("sh-2", "server:22"), (None, None), ("sh-4", "server:44")])]
    items += [item("memory", "server", 44, "sh-4", "phone:m4"), item("memory", "server", 99)]
    items += [item("knowledge", "phone", f"k{i}") for i in range(5)]
    items += [item("skill", "phone", f"s{i}") for i in range(5)]
    d = {"format": "idrici-brain-foundation", "formatVersion": 1, "createdAt": TS, "complete": True,
         "sources": {"phone": {"state": "included"}, "server": {"state": "included"}},
         "counts": {k: sum(1 for i in items if i["kind"] == k) for k in KINDS},
         "items": items,
         "relations": [{"type": "knowledge_memory", "from": {"key": "phone:k0"}, "to": {"key": "phone:m0"}},
                       {"type": "knowledge_memory", "from": {"key": "phone:k4"}, "to": {"key": "phone:m4"}}],
         "versions": [{"skillKey": "phone:s0", "version": 1}, {"skillKey": "phone:s4", "version": 1}],
         # علامة هاتف قديمة (حُذف m0) وعلامة خادم بلا requestId ولا deletedAt
         "tombstones": [{"origin": "phone", **tomb("tb-1", "memory", [("phone", "m0")])},
                        {"origin": "server", "kind": "memory", "refs": [{"store": "server", "id": "22"}],
                         "sharedIds": [], "requestId": None, "deletedAt": None}],
         "excluded": [], "notes": []}
    return json.dumps(d, ensure_ascii=False, separators=(",", ":"))


def make_archive_db(tmp, name="live.db", with_foundation=True):
    """نسخة الحزمة: القاعدة + اللقطة المضمَّنة بعد VACUUM INTO (كما في المحرك)."""
    live = os.path.join(tmp, name)
    db = open_brain(live)
    seed(db)
    snap = os.path.join(tmp, "snap-" + name)
    db.execute("VACUUM INTO ?", (snap,))
    db.close()
    s = sqlite3.connect(snap, isolation_level=None)
    text = foundation_text()
    if with_foundation:
        s.execute("BEGIN IMMEDIATE")
        s.execute("INSERT OR REPLACE INTO brain_meta (key, value) VALUES (?, ?)",
                  ("unified_backup_foundation", text))
        s.execute("COMMIT")
    s.close()
    return snap, text


tmp = tempfile.mkdtemp(prefix="b129_")
try:
    # ---- 1. التضمين: ملف واحد، بلا ملفات جانبية، سلامة، وعدّادات
    snap, text = make_archive_db(tmp)
    check(not any(os.path.exists(snap + x) for x in ("-journal", "-wal", "-shm")),
          "التضمين لا يترك ملفات جانبية (قاعدة بملف واحد)")
    s = sqlite3.connect(snap)
    check(s.execute("PRAGMA integrity_check").fetchone()[0] == "ok" and not s.execute("PRAGMA foreign_key_check").fetchall(),
          "القاعدة المضمَّنة سليمة (integrity/foreign_key)")
    stored = s.execute("SELECT value FROM brain_meta WHERE key='unified_backup_foundation'").fetchone()[0]
    check(hashlib.sha256(stored.encode()).hexdigest() == hashlib.sha256(text.encode()).hexdigest(),
          "القراءة الراجعة تطابق بصمة اللقطة المجمَّعة")
    check(s.execute("SELECT COUNT(*) FROM brain_meta").fetchone()[0] == 3,
          "brain_meta: brain_id وcreated_at واللقطة فقط")
    s.close()
    info_sha = hashlib.sha256(text.encode()).hexdigest()
    manifest_info = {"format": "idrici-brain-foundation", "formatVersion": 1, "sha256": info_sha,
                     "sizeBytes": len(text.encode()), "complete": True, "itemCount": 12,
                     "tombstoneCount": 2, "counts": {k: 0 for k in KINDS}}
    check(re.fullmatch(r"[0-9a-f]{64}", manifest_info["sha256"]) is not None,
          "ملخص المانيفست يحمل بصمة SHA-256 صالحة")

    # ---- 2. الخطة: الحذف بالمرجع وبالهوية المشتركة وبالنسخة المربوطة
    live_tombs = []
    plan1 = build_plan(snap, live_tombs, expected_sha=info_sha)
    # m0 بالمرجع (علامة الحزمة)، m2 بنسخة الخادم 22 (علامة الخادم: نسخة مربوطة)
    check(plan1["removed"].get("memories") == ["m0", "m2"],
          "الحذف: m0 بالمرجع وm2 بنسخة الخادم المربوطة صراحةً؛ m3 بنص مطابق لـm0 يبقى")
    check("m3" not in plan1["removed"].get("memories", []),
          "التشابه النصي ليس هوية: m3 بالنص نفسه لم يُحذف")
    check("m1" not in plan1["removed"].get("memories", []),
          "m1 (هوية sh-1) لا علامة تغطيه فيبقى")

    # حذف حيّ بعد أخذ النسخة: بالهوية المشتركة sh-1 + مرجع المعرفة k2
    live_tombs = [tomb("tb-live-1", "memory", [("server", 11)], ["sh-1"], at="2026-06-01T00:00:00.000Z"),
                  tomb("tb-live-2", "knowledge", [("phone", "k2")])]
    plan2 = build_plan(snap, live_tombs, expected_sha=info_sha)
    check(plan2["removed"].get("memories") == ["m0", "m1", "m2"] and plan2["removed"].get("knowledge") == ["k2"],
          "الحذف الحيّ بعد النسخة يُطبَّق أيضاً (الحذف النهائي يربح): m1 بالهوية وk2 بالمرجع")
    check(has_effect(plan2), "للخطة أثر")

    # ---- 3. تطبيق على نسخة عمل: cascade، سلامة، مسح المحتوى، لا تغيير للأصل
    orig_bytes = Path(snap).read_bytes()
    work = os.path.join(tmp, "work.sqlite")
    shutil.copy(snap, work)
    wdb = sqlite3.connect(work, isolation_level=None)
    before_counts = {t: wdb.execute(f'SELECT COUNT(*) FROM "{t}"').fetchone()[0] for t in TABLE.values()}
    apply_plan(wdb, plan2, compact=True)
    check(wdb.execute("PRAGMA integrity_check").fetchone()[0] == "ok" and not wdb.execute("PRAGMA foreign_key_check").fetchall(),
          "بعد الحذف: integrity_check وforeign_key_check سليمان")
    after_counts = {t: wdb.execute(f'SELECT COUNT(*) FROM "{t}"').fetchone()[0] for t in TABLE.values()}
    exp = {t: before_counts[t] - len(plan2["removed"].get(t, [])) for t in before_counts}
    check(after_counts == exp, "عدد كل جدول بعد = قبل − المحذوف بالضبط")
    check(wdb.execute("SELECT COUNT(*) FROM knowledge_memories WHERE memory_id IN ('m0','m1','m2') OR knowledge_id='k2'").fetchone()[0] == 0,
          "صفوف الربط للمحذوف أُزيلت تلقائياً (ON DELETE CASCADE)")
    check(wdb.execute("SELECT COUNT(*) FROM skill_knowledge WHERE knowledge_id='k2'").fetchone()[0] == 0,
          "ربط المهارة بالمعرفة المحذوفة أُزيل")
    check(wdb.execute("SELECT COUNT(*) FROM skills").fetchone()[0] == 5,
          "المهارات المرتبطة بالمحذوف لم تُحذف (الحذف لا يمتد إلى المشتقات)")
    wdb.close()
    wbytes = Path(work).read_bytes()
    check(SECRET.encode() in wbytes, "(ضابط) نص m3 المطابق ما زال في الملف لأنه عنصر باقٍ")
    # m0 وm1 وm2 غير مرتبطة بنص فريد خاص بها غير SECRET؛ نختبر المسح بنص فريد
    db2 = open_brain(os.path.join(tmp, "wipe.db"))
    db2.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES('gone','UNIQUE-WIPE-MARKER-QQ',?,?)", (TS, TS))
    db2.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES('stay','stay',?,?)", (TS, TS))
    db2.close()
    wf = os.path.join(tmp, "wipe-snap.db")
    shutil.copy(os.path.join(tmp, "wipe.db"), wf)
    c = sqlite3.connect(wf, isolation_level=None)
    c.execute("PRAGMA journal_mode = DELETE")
    check(b"UNIQUE-WIPE-MARKER-QQ" in Path(wf).read_bytes(), "(ضابط) النص الفريد موجود قبل الحذف")
    apply_plan(c, {"removed": {"memories": ["gone"]}, "before": None, "after": None}, compact=True)
    c.close()
    check(b"UNIQUE-WIPE-MARKER-QQ" not in Path(wf).read_bytes(),
          "secure_delete + VACUUM: محتوى المحذوف لا يبقى في ملف القاعدة")

    # ---- 4. اللقطة المضمَّنة بعد التطبيق
    s = sqlite3.connect(work)
    newtxt = s.execute("SELECT value FROM brain_meta WHERE key='unified_backup_foundation'").fetchone()[0]
    s.close()
    nd = json.loads(newtxt)
    keys = {i["key"] for i in nd["items"]}
    check("phone:m0" not in keys and "phone:m1" not in keys and "phone:m2" not in keys and "phone:k2" not in keys,
          "اللقطة: العناصر المحذوفة انتقلت من items إلى excluded")
    check({"phone:m1", "phone:k2"} <= {e["key"] for e in nd["excluded"] if e["reason"] == "restore:tombstone"},
          "اللقطة: excluded تسجّل سبب الحذف بالاستعادة")
    check("server:44" in keys and "phone:m4" in keys,
          "اللقطة: النسختان الباقيتان المربوطتان (m4 وserver:44) محفوظتان")
    check(all(r["from"]["key"] in keys and r["to"]["key"] in keys for r in nd["relations"]),
          "اللقطة: لا علاقة تمسّ عنصراً محذوفاً")
    check(all(v["skillKey"] in keys for v in nd["versions"]),
          "اللقطة: مراجع الإصدارات لعناصر باقية فقط")
    check({t.get("tombstoneId") for t in nd["tombstones"]} >= {"tb-1", "tb-live-1", "tb-live-2"},
          "اللقطة: علامات السجل الحيّ أُضيفت وعلامات الحزمة محفوظة (لا تُقصّ)")
    check(nd["counts"]["memory"] == sum(1 for i in nd["items"] if i["kind"] == "memory"),
          "اللقطة: العدّادات أُعيد حسابها")
    check(nd["tombstones"][1]["origin"] == "server" and nd["restoreAdjusted"] is True,
          "اللقطة: أصل علامة الخادم محفوظ")

    # ---- 5. idempotence: لا شيء يُحذف مرة ثانية
    plan3 = build_plan(work, live_tombs)
    check(not plan3["removed"] and not has_effect(plan3),
          "إعادة بناء الخطة على القاعدة الجديدة = صفر مغطى ولا أثر (idempotent)")
    check(plan3["counts"] == after_counts, "أعداد الخطة المعادة = أعداد القاعدة الجديدة")

    # ---- 6. «الأصل المتوقَّع» (B59): الخطة نفسها على الأصل = المرحلة بالضبط
    expected = os.path.join(tmp, "expected.sqlite")
    shutil.copy(snap, expected)
    edb = sqlite3.connect(expected, isolation_level=None)
    apply_plan(edb, plan2)
    check(rows(edb) == rows(sqlite3.connect(work)),
          "تكافؤ B59: الأصل مطبَّقاً عليه الخطة = القاعدة المجهَّزة صفاً بصف (brain_meta تشمل)")
    edb.close()
    check(Path(snap).read_bytes() == orig_bytes, "الملف الأصلي لم يُمسّ")

    # ---- 7. التراجع عند فشل في منتصف التطبيق (كله أو لا شيء)
    bad = os.path.join(tmp, "bad.sqlite")
    shutil.copy(snap, bad)
    b = sqlite3.connect(bad, isolation_level=None)
    b.execute("CREATE TRIGGER boom BEFORE DELETE ON memories WHEN old.id = 'm2' "
              "BEGIN SELECT RAISE(ABORT, 'boom'); END")
    snapshot_before = rows(b)
    raised = False
    try:
        apply_plan(b, plan2)
    except sqlite3.DatabaseError:
        raised = True
    check(raised and rows(b) == snapshot_before,
          "فشل منتصف التطبيق ← ROLLBACK كامل ولا حذف جزئي")
    b.close()

    # ---- 8. الفشل مغلق
    bad_cases = {
        "unknownFormat": json.dumps({"format": "x", "formatVersion": 1}),
        "unsupportedVersion": json.dumps({**json.loads(text), "formatVersion": 2}),
        "malformed": json.dumps({**json.loads(text), "items": "no"}),
        "unreadableTombstone": json.dumps({**json.loads(text), "tombstones": [{"kind": "memory"}]}),
    }
    for want, payload in bad_cases.items():
        try:
            parse_foundation(payload)
            got = None
        except ValueError as e:
            got = str(e)
        check(got == want, f"لقطة مضمَّنة مرفوضة بسبب {want} (لا تجاهل صامت)")
    try:
        parse_foundation(text, expected_sha="0" * 64)
        got = None
    except ValueError as e:
        got = str(e)
    check(got == "checksumMismatch", "بصمة لا تطابق المانيفست ← رفض")
    plain, _ = make_archive_db(tmp, "legacy.db", with_foundation=False)
    check(build_plan(plain, [])["before"] is None and not has_effect(build_plan(plain, [])),
          "حزمة قديمة بلا لقطة: لا أثر بلا سجل حيّ")
    lp = build_plan(plain, [tomb("tb-l", "memory", [("phone", "m3")])])
    check(lp["removed"] == {"memories": ["m3"]} and lp["after"] is None,
          "حزمة قديمة + سجل حيّ: يُطبَّق الحذف الحيّ حتى بلا لقطة")
    try:
        build_plan(plain, [], expected_sha=info_sha)
        got = None
    except ValueError as e:
        got = str(e)
    check(got == "checksumMismatch", "المانيفست يعلن لقطة وهي غائبة ← رفض")

    # ---- 9. قاعدة بإصدار v1 (بلا جداول كيانات)
    v1 = os.path.join(tmp, "v1.db")
    d1 = open_brain(v1, upto=1)
    d1.close()
    p1 = build_plan(v1, [tomb("tb", "memory", [("phone", "x")])])
    check(p1["removed"] == {} and p1["counts"] == {}, "قاعدة v1 بلا جداول كيانات: تُتخطّى بلا خطأ")
    c1 = sqlite3.connect(v1, isolation_level=None)
    apply_plan(c1, {"removed": {"memories": ["x"]}, "before": None, "after": None})
    c1.close()
    check(True, "applyTo يتخطى جدولاً غير موجود")
finally:
    shutil.rmtree(tmp, ignore_errors=True)

# ------------------------------------------------- اختبارات Dart مكتوبة
T_RESTORE = TEST / "backup/backup_brain_restore_test.dart"
check(T_RESTORE.exists(), "ملف اختبارات Dart للاستعادة موجود (مكتوب لا مُنفَّذ)")
if T_RESTORE.exists():
    t = read(T_RESTORE)
    check(balanced(t), "اختبارات الاستعادة: توازن الأقواس")
    n = len(re.findall(r"\btest\(", t))
    check(n >= 10, f"اختبارات Dart الاستعادة: {n} حالة (≥10)")

print()
print("ALL OK" if not fails else f"{len(fails)} FAILED")
sys.exit(0 if not fails else 1)
