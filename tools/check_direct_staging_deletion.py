#!/usr/bin/env python3
"""تحقق B129C: ربط تطبيق علامات الحذف بمسار RestoreStagingWorkflow المباشر.

ما هذا وما ليس هو (بصدق):
  * **فحوص نصية** على ملفات Dart: المطبِّق إلزامي في المسار المباشر، يُنفَّذ بعد
    التحقق الأول وقبل الجاهزية وقبل كتابة سجل النجاح، وإعادة التحقق تتبعه على
    القاعدة الجديدة، وكل فشل يُسقط الجلسة، والفحص المسبق يرفض الجلسة غير
    النظيفة، ومسار الترحيل لا يمرّ بـ`stage` ولا يتكرر فيه التطبيق.
  * **SQL حقيقي:** جمل الحذف تُستخرج حرفياً من `backup_brain_restore.dart`
    والمخطط من `brain_migrations.dart`، وتُشغَّل على ملفات SQLite حقيقية
    (مفاتيح خارجية، `secure_delete`، `VACUUM`، نسخة عمل ثم تبديل ثم تراجع).
  * **نسخ مكافئ (transcription)** لمنطق التنسيق الجديد في
    `RestoreStagingWorkflow.stage/_applyDeletionsAndFinish/inspectSession`
    فوق خطة الحذف الموجودة؛ يُجرَّب على السيناريوهات نفسها في
    `test/backup/backup_direct_staging_deletion_test.dart`.
  * **لا ينفّذ Dart** (لا SDK هنا). التحقق الكامل على جهازك:
    cd android_app && flutter analyze && flutter test test/backup test/brain

الاستخدام: python tools/check_direct_staging_deletion.py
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
F_WF = LIB / "backup/backup_staging_workflow.dart"
F_RESTORE = LIB / "backup/backup_brain_restore.dart"
F_PRE = LIB / "backup/backup_restore_preflight.dart"
F_VAL = LIB / "backup/backup_validator.dart"
F_MIG = LIB / "backup/backup_migration_restore_workflow.dart"
T_NEW = TEST / "backup/backup_direct_staging_deletion_test.dart"
T_PRE = TEST / "backup/backup_restore_preflight_test.dart"
for f in (F_WF, F_RESTORE, F_PRE, F_VAL, F_MIG, T_NEW, T_PRE):
    check(f.exists(), f"الملف موجود: {f.relative_to(ROOT)}")
    check(balanced(read(f)), f"توازن الأقواس: {f.name}")

wf, restore, pre, val, mig = (read(F_WF), read(F_RESTORE), read(F_PRE), read(F_VAL), read(F_MIG))
wf_code = strip_dart(wf)

# ------------------------------------------------- فحوص نصية: المسار المباشر
check("required this.deletionApplier" in wf, "المسار المباشر: المطبِّق إلزامي (لا فتح بالإغفال)")
check("final BrainRestoreDeletionApplier deletionApplier;" in wf,
      "المسار المباشر: المطبِّق هو BrainRestoreDeletionApplier الموجود (لا نظام جديد)")
check("import 'backup_brain_restore.dart'" in wf, "المسار المباشر يستورد المطبِّق من الملف الموجود")
check("BrainDatabase" not in wf_code and "BrainStorage" not in wf_code,
      "المسار المباشر لا يفتح قاعدة Live (لا BrainDatabase/BrainStorage)")
check("CREATE TABLE" not in wf and "ALTER TABLE" not in wf, "لا جدول ولا ترحيلة")

i_stage = wf.index("Future<RestoreStagingResult> stage(")
i_rel = wf.index("relationshipVerifier.verify(staged, baseline: baseline)", i_stage)
i_from = wf.index("_fromVerification(staged, rel, baseline != null, report)", i_stage)
i_apply = wf.index("Future<RestoreStagingResult> _applyDeletionsAndFinish(")
i_app_call = wf.index("deletionApplier.applyStaged(staged,", i_apply)
i_reverify = wf.index("relationshipVerifier.verify(applied,", i_apply)
i_write = wf.index("_writeRecord(applied, record)", i_apply)
check(i_rel < i_from, "التحقق الأول (قبل التطبيق) ثم المعالجة")
check(i_app_call < i_reverify < i_write,
      "الترتيب: تطبيق الحذف ← إعادة التحقق من القاعدة الجديدة ← كتابة سجل النجاح")
check("expectedFoundationSha256: validation?.brainFoundationSha256" in wf,
      "بصمة اللقطة من المانيفست تُمرَّر للمطبِّق (كما في مسار الترحيل)")
check("_afterDeletionBaseline(validation, removal.plan)" in wf
      and "'knowledge_memories'" in wf and "'skill_knowledge'" in wf and "'skill_experiences'" in wf,
      "قاعدة الأعداد بعد التطبيق = المانيفست − المحذوف عمداً (جداول الربط المتتالية مستثناة)")
check("removal.status == BrainRestoreDeletionStatus.applied" in wf,
      "إعادة التحقق تجري عند تغيّر القاعدة فعلاً (وإلا الملف هو ما تحقق منه للتو)")
check("!removal.isSuccess || applied == null" in wf, "فشل التطبيق ← رفض (لا مرور بالإغفال)")
check(wf.count("staged: null, // a session with unapplied deletions is never handed out") == 1,
      "جلسة فشلت في الحذف لا تُسلَّم أبداً")
fail_fn = wf[wf.index("Future<RestoreStagingResult> _discardAfterDeletions("):]
check("engine.discardStagedSession(staged)" in fail_fn[:1500],
      "فشل الحذف/إعادة التحقق يُسقط الجلسة (إلا keepFailedSessions)")
check("_ok(deletions)" in wf and "RestoreStagingStep.deletionApplication" in wf
      and "RestoreStagingStep.postDeletionVerification" in wf,
      "النجاح مشروط بخطوة الحذف (isSuccess)، وخطوتا الفشل معرَّفتان")
check("'deletions': deletions.name" in wf and "deletionsRemovedCount" in wf,
      "سجل النتيجة يذكر الحذف أعداداً فقط (بلا محتوى)")
check("deletionApplier.checkStaged(staged)" in wf and "deletionCheck.isClean" in wf,
      "inspectSession: فحص قرائي جديد، والتحقق يشترط النظافة")
check("final BrainRestoreDeletionCheck deletionCheck;" in wf, "الفحص جزء من نتيجة الفحص")
check("Future<BrainRestoreDeletionCheck> checkStaged(" in restore
      and "_planner.build(databasePath: staged.databasePath, live: live)" in restore,
      "المطبِّق: فحص قرائي بالمخطِّط نفسه (لا منطق مكرر)")
chk = restore[restore.index("Future<BrainRestoreDeletionCheck> checkStaged("):]
chk = chk[:chk.index("BrainRestoreDeletionCode? _residualCheck(")]
check("_merge(" not in chk and "applyTo(" not in chk and "File(" not in chk,
      "الفحص القرائي لا يدمج ولا يطبّق ولا يكتب")
check("liveTombstonesUnreadable" in chk and "unreadable" in chk and chk.count("catch (_)") == 1,
      "الفحص: سجل غير مقروء أو جلسة غير مقروءة ← ليست نظيفة")

# الفحص المسبق
check("stagedDeletionsNotApplied" in pre, "الفحص المسبق: رمز جديد للجلسة غير النظيفة")
check(pre.index("RestorePreflightCode.stagedDeletionsNotApplied")
      < pre.index("if (!inspection.isVerified)"),
      "الفحص المسبق: البوابة قبل أي قبول (قبل التحقق من سجل النجاح والتفعيل)")
check("inspection.verification.isRelationshipVerified &&" in pre
      and "!inspection.deletionCheck.isClean" in pre, "الفحص المسبق يرفض الجلسة السليمة غير النظيفة")

# المدقق: بصمة اللقطة
check("brainFoundationSha256" in val and "BackupBrainFoundationInfo.parse(root['brainFoundation'])" in val
      and "manifestMalformed" in val[val.index("BackupBrainFoundationInfo.parse"):][:400],
      "المدقق: بصمة اللقطة من المانيفست، وقسم تالف يُرفض")

# مسار الترحيل لم يُغيَّر في سلوكه ولا يتكرر فيه التطبيق
check(mig.count("deletionApplier.applyStaged(") == 1, "مسار الترحيل: استدعاء واحد للمطبِّق (لا تكرار)")
check("RestoreStagingWorkflow" not in strip_dart(mig) and ".stage(" not in strip_dart(mig),
      "مسار الترحيل لا يمرّ بـRestoreStagingWorkflow.stage (لا تطبيق مزدوج)")
check(mig.index("_upgrader.upgrade(preparation)") < mig.index("deletionApplier.applyStaged(")
      < mig.index("transactions.prepare("), "مسار الترحيل: الترقية ← الحذف ← المعاملة (كما كان)")
check("required this.deletionApplier" in mig, "مسار الترحيل: المطبِّق إلزامي (كما كان)")

# كل بناء لـRestoreStagingWorkflow يمرّر المطبِّق
for p in list((LIB).rglob("*.dart")) + list((TEST).rglob("*.dart")):
    t = read(p)
    for m in re.finditer(r"RestoreStagingWorkflow\(", t):
        block = t[m.end(): m.end() + 700]
        if "deletionApplier" in block or p == F_WF:
            continue
        # تعريف المُنشئ نفسه أو تصريح نوع فقط
        if t[max(0, m.start() - 6): m.start()].strip().endswith("class"):
            continue
        check(False, f"بناء بلا مطبِّق: {p.relative_to(ROOT)}")
check(True, "كل بناء لـRestoreStagingWorkflow يمرّر deletionApplier")

# الاختبارات
tn = read(T_NEW)
for needle in ("علامة حيّة بمرجع الهاتف", "علامات الحزمة المضمَّنة تُطبَّق وتُدمج",
               "سجل الحذف الحيّ غير مقروء", "فشل إعادة التحقق بعد التطبيق",
               "مطبِّق يرمي", "لا حذف مزدوج", "مسار الترحيل", "keepFailedSessions",
               "حذف مسجَّل بعد التجهيز"):
    check(needle in tn, f"اختبار Dart موجود: {needle}")
tp = read(T_PRE)
check("stagedDeletionsNotApplied" in tp and tp.count("stagedDeletionsNotApplied") >= 2,
      "اختبارات الفحص المسبق: حذف بعد التجهيز وسجل غير مقروء")

# ------------------------------------------------- استخراج SQL حرفياً
def const(name):
    m = re.search(r"static const String %s =\s*((?:'[^']*'\s*|\"[^\"]*\"\s*)+);" % name, restore)
    assert m, name
    return "".join(a or b for a, b in re.findall(r"'([^']*)'|\"([^\"]*)\"", m.group(1)))


DEL = {"memories": const("deleteMemory"), "knowledge": const("deleteKnowledge"),
       "experiences": const("deleteExperience"), "skills": const("deleteSkill")}
FK_ON, SECURE, REPLACE, EXISTS, COMPACT = (const("enableForeignKeys"), const("enableSecureDelete"),
                                           const("replaceFoundation"), const("tableExists"), const("compact"))

# ------------------------------------------------- مخطط حقيقي
mig_text = read(LIB / "brain/brain_migrations.dart")
MIGS = []
for m in re.finditer(r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],", mig_text, re.S):
    MIGS.append((int(m.group(1)), m.group(2), re.findall(r"r'''(.*?)'''", m.group(3), re.S)))
TS = "2026-03-04T05:06:07.089Z"


def open_brain(path):
    db = sqlite3.connect(path, isolation_level=None)
    db.execute("PRAGMA foreign_keys = ON")
    for v, d, st in MIGS:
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


SECRET = "SECRET-B129C-ZZQ"


def seed(db):
    db.execute("BEGIN IMMEDIATE")
    db.execute("INSERT INTO projects(id,name,created_at,updated_at) VALUES('p1','P',?,?)", (TS, TS))
    for i, c, md in [("m1", f"{SECRET}-ONE", "{}"), ("m2", f"{SECRET}-TWO", identity("sh-2", [22])),
                     ("m3", f"{SECRET}-THREE", "{}")]:
        db.execute("INSERT INTO memories(id,content,metadata,created_at,updated_at) VALUES(?,?,?,?,?)",
                   (i, c, md, TS, TS))
    db.execute("INSERT INTO knowledge(id,title,content,created_at,updated_at) VALUES('k1','T','kc',?,?)", (TS, TS))
    db.execute("INSERT INTO knowledge_memories VALUES('k1','m1',?)", (TS,))
    db.execute("INSERT INTO knowledge_memories VALUES('k1','m3',?)", (TS,))
    db.execute("INSERT INTO experiences(id,title,content,created_at,updated_at) VALUES('e1','E','ec',?,?)", (TS, TS))
    db.execute("INSERT INTO skills(id,name,created_at,updated_at) VALUES('s1','S',?,?)", (TS, TS))
    db.execute("INSERT INTO skill_knowledge VALUES('s1','k1',?)", (TS,))
    db.execute("INSERT INTO skill_experiences VALUES('s1','e1',?)", (TS,))
    db.execute("COMMIT")


# ------------------------------------------------- نسخ مكافئ للخطة الموجودة (B129)
KINDS = ["memory", "knowledge", "experience", "skill"]
TABLE = {"memory": "memories", "knowledge": "knowledge", "experience": "experiences", "skill": "skills"}
CASCADE = {"knowledge_memories", "skill_knowledge", "skill_experiences"}


def tomb(tid, kind, refs, shared=(), at="2026-01-01T00:00:00.000Z"):
    return {"tombstoneId": tid, "kind": kind, "refs": [{"store": s, "id": str(i)} for s, i in refs],
            "sharedIds": list(shared), "requestId": f"req-{tid}", "deletedAt": at}


def covers(union, kind, key, shared, claimed):
    for t in union:
        if t["kind"] != kind:
            continue
        rk = {f"{r['store']}:{r['id']}" for r in t["refs"]}
        if key in rk or (shared is not None and shared in t["sharedIds"]) or any(c in rk for c in claimed):
            return True
    return False


def parse_foundation(text, expected_sha=None):
    if expected_sha is not None and expected_sha != hashlib.sha256(text.encode()).hexdigest():
        raise ValueError("checksumMismatch")
    d = json.loads(text)
    if d.get("format") != "idrici-brain-foundation":
        raise ValueError("unknownFormat")
    if not isinstance(d.get("formatVersion"), int) or d["formatVersion"] > 1:
        raise ValueError("unsupportedVersion")
    for k in ("items", "relations", "versions", "tombstones"):
        if not isinstance(d.get(k), list):
            raise ValueError("malformed")
    return d


def build_plan(db_path, live, expected_sha=None):
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    try:
        row = db.execute("SELECT value FROM brain_meta WHERE key='unified_backup_foundation'").fetchone()
        d = text = None
        archive = []
        if row:
            d = parse_foundation(row[0], expected_sha)
            text, archive = row[0], list(d["tombstones"])
        elif expected_sha is not None:
            raise ValueError("checksumMismatch")
        union = archive + live
        removed, counts = {}, {}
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
            if ids:
                removed[t] = sorted(ids)
        after = text
        known = {t.get("tombstoneId") for t in (d["tombstones"] if d else [])}
        extra = [{"origin": "phone-live", **t} for t in live if t["tombstoneId"] not in known]
        if d is not None and (extra or removed):
            nd = dict(d)
            nd["tombstones"] = d["tombstones"] + extra
            nd["restoreAdjusted"] = True
            after = json.dumps(nd, ensure_ascii=False, separators=(",", ":"))
        return {"archive": archive, "removed": removed, "counts": counts, "before": text, "after": after}
    finally:
        db.close()


def removed_count(plan):
    return sum(len(v) for v in plan["removed"].values())


def has_effect(plan):
    return removed_count(plan) > 0 or (plan["before"] is not None and plan["after"] != plan["before"])


def apply_plan(db, plan, compact=False):
    db.execute(FK_ON)
    db.execute(SECURE)
    db.execute("BEGIN IMMEDIATE")
    try:
        for t, ids in plan["removed"].items():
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


def counts_of(path):
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        return {t: db.execute(f'SELECT COUNT(*) FROM "{t}"').fetchone()[0]
                for (t,) in db.execute("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'")}
    finally:
        db.close()


def ids_of(path, table):
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        return [r[0] for r in db.execute(f'SELECT id FROM "{table}" ORDER BY id')]
    finally:
        db.close()


def sha_file(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


# ------------------------------------------------- نسخ مكافئ للتنسيق الجديد
class LogUnreadable(Exception):
    pass


class Log:
    """سجل الآثار الحيّ (مخزن في الذاكرة) بقراءة قابلة للفشل."""

    def __init__(self, items=None):
        self.items, self.fail = list(items or []), False

    def all(self):
        if self.fail:
            raise LogUnreadable()
        return list(self.items)

    def merge(self, incoming):
        n = 0
        for t in incoming:
            if not any(x["tombstoneId"] == t["tombstoneId"] for x in self.items):
                self.items.append(t)
                n += 1
        return n


def basic_verify(path):
    db = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        return (db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
                and not db.execute("PRAGMA foreign_key_check").fetchall())
    finally:
        db.close()


def relationship_verify(path, baseline):
    """مكافئ StagedRelationshipVerifier: أساسي + مقارنة الأعداد بالقاعدة المعطاة."""
    if not basic_verify(path):
        return False, "basicVerificationFailed"
    if baseline is not None:
        c = counts_of(path)
        bad = [t for t, n in baseline.items() if c.get(t) != n]
        if bad:
            return False, "countsChanged"
    return True, None


def check_staged(path, log):
    """مكافئ BrainRestoreDeletionApplier.checkStaged (قرائي)."""
    try:
        live = log.all()
    except LogUnreadable:
        return "liveTombstonesUnreadable", 0
    try:
        plan = build_plan(path, live)
    except Exception:
        return "unreadable", 0
    n = removed_count(plan)
    return ("clean", 0) if n == 0 else ("pendingDeletions", n)


def apply_staged(session, log, expected_sha=None):
    """مكافئ BrainRestoreDeletionApplier.applyStaged (يعيد dict ولا يرمي)."""
    staged = session / "brain-staged.sqlite"
    work, aside = session / "brain-restore-purge.sqlite", session / "brain-staged.sqlite.pre-restore-purge"
    if not basic_verify(staged):
        return {"status": "failed", "code": "stagedNotEligible"}
    try:
        live = log.all()
    except LogUnreadable:
        return {"status": "failed", "code": "liveTombstonesUnreadable"}
    try:
        plan = build_plan(staged, live, expected_sha)
    except Exception:
        return {"status": "failed", "code": "foundationRejected"}
    if not has_effect(plan):
        return {"status": "notNeeded", "code": "none", "plan": plan, "removed": 0,
                "merged": log.merge(plan["archive"])}
    shutil.copy(staged, work)
    db = sqlite3.connect(work, isolation_level=None)
    try:
        apply_plan(db, plan, compact=True)
        ok = db.execute("PRAGMA integrity_check").fetchone()[0] == "ok" and not db.execute(
            "PRAGMA foreign_key_check").fetchall()
        uv = db.execute("PRAGMA user_version").fetchone()[0]
    except Exception:
        db.close()
        work.unlink(missing_ok=True)
        return {"status": "failed", "code": "applyFailed"}
    db.close()
    if not ok or uv != 2:
        work.unlink(missing_ok=True)
        return {"status": "failed", "code": "integrityFailed"}
    merged = log.merge(plan["archive"])
    staged.rename(aside)
    work.rename(staged)
    again = build_plan(staged, live)
    exp = {t: n - len(plan["removed"].get(t, [])) for t, n in plan["counts"].items()}
    if removed_count(again) != 0 or any(again["counts"].get(t) != n for t, n in exp.items()):
        staged.unlink()
        aside.rename(staged)
        return {"status": "failed", "code": "residualDeletedItems"}
    aside.unlink()
    return {"status": "applied", "code": "none", "plan": plan, "removed": removed_count(plan), "merged": merged}


def after_baseline(archive_counts, plan):
    removed = plan["removed"] if plan else {}
    out = {}
    for t, n in archive_counts.items():
        if removed and t in CASCADE:
            continue
        out[t] = n - len(removed.get(t, []))
    return out


def stage_direct(archive, root, log, expected_sha=None, applier=None, reverify_fail=False, keep_failed=False):
    """مكافئ RestoreStagingWorkflow.stage بعد B129C (من التحقق الأول فصاعداً)."""
    session = Path(root) / f"staged-{len(list(Path(root).glob('staged-*'))) + 1}"
    session.mkdir(parents=True)
    staged = session / "brain-staged.sqlite"
    shutil.copy(archive, staged)
    archive_counts = counts_of(archive)  # ما قاسه المدقق على قاعدة الحزمة
    calls = []

    def verify(baseline):
        calls.append(baseline)
        return relationship_verify(staged, baseline)

    def fail(step, code, removal=None):
        if not keep_failed:
            shutil.rmtree(session, ignore_errors=True)
        return {"success": False, "staged": None, "failedStep": step, "failureCode": code,
                "deletions": "failed", "removal": removal, "kept": session.exists(),
                "verifyCalls": calls, "session": session}

    ok, code = verify(dict(archive_counts))
    if not ok:
        shutil.rmtree(session, ignore_errors=True)
        return {"success": False, "staged": None, "failedStep": "relationships", "failureCode": code,
                "verifyCalls": calls}
    try:
        removal = (applier or (lambda s, e: apply_staged(s, log, e)))(session, expected_sha)
    except Exception:
        return fail("deletionApplication", "internalError")
    if removal["status"] == "failed":
        return fail("deletionApplication", removal["code"], removal)
    if removal["status"] == "applied":
        ok, code = verify(after_baseline(archive_counts, removal["plan"]))
        if reverify_fail:
            ok, code = False, "countsChanged"
        if not ok:
            return fail("postDeletionVerification", code, removal)
    (session / "staging-result.json").write_text(json.dumps(
        {"success": True, "deletions": "passed", "deletionsRemovedCount": removal.get("removed", 0)}))
    return {"success": True, "staged": staged, "deletions": "passed", "removal": removal,
            "verifyCalls": calls, "session": session}


def inspect(session, log):
    path = session / "brain-staged.sqlite"
    ok, _ = relationship_verify(path, None)
    code, pending = check_staged(path, log)
    return {"verified": ok and code == "clean", "db_ok": ok, "deletion": code, "pending": pending,
            "recorded": (session / "staging-result.json").exists()}


def preflight(session, log):
    """مكافئ بوابة RestorePreflight: ready / الرمز."""
    i = inspect(session, log)
    if i["db_ok"] and i["deletion"] != "clean":
        return "stagedDeletionsNotApplied"
    if not i["verified"]:
        return "stagedVerificationFailed"
    if not i["recorded"]:
        return "stagingResultNotSuccessful"
    return "ready"


def foundation(tombs):
    return json.dumps({"format": "idrici-brain-foundation", "formatVersion": 1, "createdAt": TS,
                       "complete": True, "items": [], "relations": [], "versions": [],
                       "tombstones": tombs}, ensure_ascii=False, separators=(",", ":"))


def make_archive(tmp, name, with_foundation=None):
    live = os.path.join(tmp, name + "-live.db")
    db = open_brain(live)
    seed(db)
    snap = os.path.join(tmp, name + ".sqlite")
    db.execute("VACUUM INTO ?", (snap,))
    db.close()
    if with_foundation is not None:
        s = sqlite3.connect(snap, isolation_level=None)
        s.execute("INSERT OR REPLACE INTO brain_meta (key, value) VALUES (?, ?)",
                  ("unified_backup_foundation", with_foundation))
        s.close()
    return snap


tmp = tempfile.mkdtemp(prefix="b129c_")
try:
    def fresh(name, **kw):
        d = Path(tmp) / name
        d.mkdir()
        return d, make_archive(str(d), "a", **kw)

    # 1. بلا علامات: السلوك كما كان
    d, arch = fresh("t1")
    log = Log()
    r = stage_direct(arch, d / "root", log)
    check(r["success"] and r["deletions"] == "passed" and r["removal"]["status"] == "notNeeded",
          "بلا علامات: نجاح، الحذف passed بلا صفوف")
    check(len(r["verifyCalls"]) == 1, "بلا علامات: تحقق واحد (السلوك القديم محفوظ)")
    check(ids_of(r["staged"], "memories") == ["m1", "m2", "m3"], "بلا علامات: لا صف حُذف")

    # 2. علامة حيّة بمرجع الهاتف
    d, arch = fresh("t2")
    before_arch = sha_file(arch)
    log = Log([tomb("tb-1", "memory", [("phone", "m1")])])
    r = stage_direct(arch, d / "root", log)
    st = r["staged"]
    check(r["success"] and r["removal"]["status"] == "applied" and r["removal"]["removed"] == 1,
          "علامة حيّة: طُبّق الحذف قبل الجاهزية (صف واحد)")
    check(ids_of(st, "memories") == ["m2", "m3"], "علامة حيّة: m1 لم يعد في القاعدة المجهَّزة")
    c = counts_of(st)
    check(c["knowledge_memories"] == 1 and c["knowledge"] == 1 and c["skills"] == 1,
          "علامة حيّة: cascade للربط فقط، والمعرفة والمهارة باقيتان")
    check(len(r["verifyCalls"]) == 2, "علامة حيّة: تحقق قبل ثم إعادة تحقق بعد التطبيق")
    b2 = r["verifyCalls"][1]
    check(b2["memories"] == 2 and "knowledge_memories" not in b2 and b2["knowledge"] == 1,
          "إعادة التحقق: الأعداد = قبل − المحذوف، وجداول الربط المتتالية مستثناة")
    check(sha_file(arch) == before_arch, "الحزمة الأصلية لم تُلمس")
    check(SECRET.encode() + b"-ONE" not in Path(st).read_bytes(),
          "secure_delete + VACUUM: محتوى المحذوف لا يبقى في ملف الجلسة")
    check(not any((st.parent / n).exists() for n in
                  ("brain-restore-purge.sqlite", "brain-staged.sqlite.pre-restore-purge")),
          "لا بقايا عمل في الجلسة بعد النجاح")
    check(basic_verify(st), "القاعدة بعد التطبيق: integrity وforeign_key سليمان")

    # 3. النسخة المربوطة بالخادم
    d, arch = fresh("t3")
    r = stage_direct(arch, d / "root", Log([tomb("tb-s", "memory", [("server", 22)])]))
    check(r["success"] and ids_of(r["staged"], "memories") == ["m1", "m3"],
          "النسخة المربوطة بالخادم صراحةً (m2) تُحذف")

    # 4. علامات الحزمة المضمَّنة
    d, arch = fresh("t4", with_foundation=foundation([{"origin": "phone", **tomb("tb-ar", "memory", [("phone", "m3")])}]))
    log = Log()
    r = stage_direct(arch, d / "root", log)
    check(r["success"] and ids_of(r["staged"], "memories") == ["m1", "m2"],
          "علامة الحزمة المضمَّنة تُطبَّق")
    check(r["removal"]["merged"] == 1 and any(t["tombstoneId"] == "tb-ar" for t in log.items),
          "علامة الحزمة تُدمج في السجل الحيّ")

    # 5. سجل حيّ غير مقروء ← رفض
    d, arch = fresh("t5")
    log = Log()
    log.fail = True
    r = stage_direct(arch, d / "root", log)
    check(not r["success"] and r["staged"] is None and r["failedStep"] == "deletionApplication"
          and r["failureCode"] == "liveTombstonesUnreadable",
          "سجل غير مقروء: رفض، لا جلسة جاهزة، رمز الفشل ثابت")
    check(not r["kept"] and not list((d / "root").glob("staged-*")), "سجل غير مقروء: الجلسة أُزيلت")

    # 6. لقطة مضمَّنة بتنسيق غير معروف ← رفض
    d, arch = fresh("t6", with_foundation=json.dumps({"format": "other", "formatVersion": 1}))
    r = stage_direct(arch, d / "root", Log())
    check(not r["success"] and r["failureCode"] == "foundationRejected" and r["staged"] is None,
          "لقطة غير مقبولة: رفض (تعذّر التطبيق)")

    # 6b. بصمة لا تطابق المانيفست ← رفض
    d, arch = fresh("t6b", with_foundation=foundation([]))
    r = stage_direct(arch, d / "root", Log(), expected_sha="0" * 64)
    check(not r["success"] and r["failureCode"] == "foundationRejected",
          "بصمة اللقطة لا تطابق المانيفست: رفض")

    # 7. مطبِّق يرمي ← رفض
    d, arch = fresh("t7")

    def boom(session, sha):
        raise RuntimeError("boom")

    r = stage_direct(arch, d / "root", Log(), applier=boom)
    check(not r["success"] and r["failureCode"] == "internalError" and r["staged"] is None,
          "مطبِّق يرمي: رفض لا نجاح")

    # 8. فشل إعادة التحقق بعد التطبيق ← رفض
    d, arch = fresh("t8")
    r = stage_direct(arch, d / "root", Log([tomb("tb-1", "memory", [("phone", "m1")])]), reverify_fail=True)
    check(not r["success"] and r["failedStep"] == "postDeletionVerification" and r["staged"] is None
          and not r["kept"], "فشل إعادة التحقق: رفض وإزالة الجلسة")

    # 8b. الحذف الزائد تكشفه إعادة التحقق (قاعدة الأعداد)
    d, arch = fresh("t8b")
    log = Log([tomb("tb-1", "memory", [("phone", "m1")])])
    r = stage_direct(arch, d / "root", log)
    st = r["staged"]
    db = sqlite3.connect(st, isolation_level=None)
    db.execute("PRAGMA foreign_keys = ON")
    db.execute("DELETE FROM memories WHERE id='m3'")  # حذف غير مغطى بعلامة
    db.close()
    ok, code = relationship_verify(st, after_baseline(counts_of(arch), {"removed": {"memories": ["m1"]}}))
    check(not ok and code == "countsChanged", "حذف زائد غير مغطى بعلامة يكشفه تحقق الأعداد المعدَّل")

    # 9. keepFailedSessions: الملفات تبقى بلا سجل نجاح ولا تمرّ بالفحص المسبق
    d, arch = fresh("t9")
    log = Log()
    log.fail = True
    r = stage_direct(arch, d / "root", log, keep_failed=True)
    check(not r["success"] and r["kept"] and not (r["session"] / "staging-result.json").exists(),
          "keepFailed: الملفات تبقى بلا سجل نجاح")
    check(preflight(r["session"], log) != "ready", "keepFailed: الجلسة المحتفَظ بها لا تمرّ بالفحص المسبق")

    # 10. جلسة محتفَظ بها: حذف بعد التجهيز أو سجل غير مقروء ← الفحص المسبق يرفض
    d, arch = fresh("t10")
    log = Log()
    r = stage_direct(arch, d / "root", log)
    check(preflight(r["session"], log) == "ready", "جلسة نظيفة: الفحص المسبق جاهز")
    digest = sha_file(r["staged"])
    log.items.append(tomb("tb-late", "memory", [("phone", "m2")]))
    check(preflight(r["session"], log) == "stagedDeletionsNotApplied",
          "حذف مسجَّل بعد التجهيز: الفحص المسبق يرفض (لا عودة للمحذوف)")
    check(sha_file(r["staged"]) == digest and ids_of(r["staged"], "memories") == ["m1", "m2", "m3"],
          "الفحص قرائي: الجلسة لم تتغير")
    log.items.pop()
    log.fail = True
    check(preflight(r["session"], log) == "stagedDeletionsNotApplied",
          "سجل غير مقروء وقت الفحص المسبق: رفض (فشل مغلق)")

    # 11. المسارين: لا تكرار ولا حذف مزدوج
    d, arch = fresh("t11")
    log = Log([tomb("tb-1", "memory", [("phone", "m1")])])
    r = stage_direct(arch, d / "root", log)
    st, sess = r["staged"], r["session"]
    ids1, c1, h1 = ids_of(st, "memories"), counts_of(st), sha_file(st)
    again = apply_staged(sess, log)  # ما تفعله الخطوة 1b على جلسة مطبَّقة
    check(again["status"] in ("notNeeded", "applied") and again.get("removed", 0) == 0,
          "المطبِّق على جلسة مطبَّقة: صفر صفوف (لا حذف مزدوج)")
    check(ids_of(st, "memories") == ids1 and counts_of(st) == c1, "الجلسة المطبَّقة: الصفوف والأعداد كما هي")
    check(check_staged(st, log) == ("clean", 0), "الفحص القرائي: نظيفة")
    if again["status"] == "notNeeded":
        check(sha_file(st) == h1, "notNeeded: الملف بايتاً ببايت كما كان (لا إعادة كتابة)")

    # 11b. مسار الترحيل: جلسة غير مطبَّقة ← تطبيق واحد ← رفض عند سجل غير مقروء
    d, arch = fresh("t11b")
    r0 = stage_direct(arch, d / "root", Log())  # جلسة بلا حذف
    log = Log([tomb("tb-m", "memory", [("phone", "m3")])])
    check(check_staged(r0["staged"], log) == ("pendingDeletions", 1), "جلسة الترحيل قبل الخطوة 1b: معلّقة")
    applied = apply_staged(r0["session"], log)
    check(applied["status"] == "applied" and applied["removed"] == 1
          and ids_of(r0["staged"], "memories") == ["m1", "m2"], "الخطوة 1b: حذف واحد")
    log.fail = True
    refused = apply_staged(r0["session"], log)
    check(refused["status"] == "failed" and refused["code"] == "liveTombstonesUnreadable"
          and ids_of(r0["staged"], "memories") == ["m1", "m2"],
          "الخطوة 1b: سجل غير مقروء ← رفض والجلسة كما هي")

    # 12. التشابه النصي ليس هوية
    d, arch = fresh("t12")
    db = sqlite3.connect(arch, isolation_level=None)
    db.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES('m9',?,?,?)",
               (f"{SECRET}-ONE", TS, TS))
    db.close()
    r = stage_direct(arch, d / "root", Log([tomb("tb-1", "memory", [("phone", "m1")])]))
    check(r["success"] and ids_of(r["staged"], "memories") == ["m2", "m3", "m9"],
          "عنصر بمحتوى مطابق ومعرّف مختلف يبقى (بالهوية فقط)")
finally:
    shutil.rmtree(tmp, ignore_errors=True)

print()
if fails:
    print(f"FAILED: {len(fails)}")
    for f in fails:
        print(" -", f)
    sys.exit(1)
print("ALL OK")
