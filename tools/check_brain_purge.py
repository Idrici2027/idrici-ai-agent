#!/usr/bin/env python3
"""تحقق B121: الحذف النهائي لمعلومات العقل، على SQLite حقيقي.

ما يفحصه هذا السكربت وما لا يفحصه:
  * المخطط يُستخرج حرفياً من brain_migrations.dart (v1+v2) ولا يُعاد تعريفه،
    ويُتحقق أنه لم تُضف ترحيلة (لا قاعدة ولا جدول جديد للحذف).
  * استعلامات المشتقات والمراجع تُستخرج حرفياً من brain_item_purger.dart؛ هي
    النص نفسه الذي ينفّذه Dart.
  * سلسلة الحذف («تهيئة الحالة ثم delete ثم تنظيف المراجع ثم checkpoint») هنا
    «نسخة بايثون» لمنطق BrainItemPurger وقواعد delete في المستودعات الأربعة؛
    وتثبت أن SQL وقيود CHECK والروابط (ON DELETE CASCADE) والمنع عند مهمة نشطة
    وبقايا المحتوى في ملف القاعدة تعمل كما يفترض كود Dart.
  * فحوص نصية على مصادر Dart/Python تثبت أن الربط موجود فعلاً وأن الحذف يمرّ
    عبر المستودعات الحالية دون نظام حذف أو تخزين مكرر.
  * لا ينفّذ كود Dart (لا يوجد Dart SDK هنا): أخطاء الترجمة أو منطق Dart البحت
    لا يكشفها هذا السكربت. التحقق الكامل: flutter analyze && flutter test.

الاستخدام: python tools/check_brain_purge.py
"""
import json, re, sqlite3, sys, tempfile, os, shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib/brain"
HOME = ROOT / "android_app/lib/home_screen.dart"

fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond:
        fails.append(msg)

def read(p):
    return Path(p).read_text(encoding="utf-8")

SECRET = "رمز-سري-فريد-لا-يتكرر-9f3a"

# ---------------------------------------------------------------- المخطط
mig_text = read(LIB / "brain_migrations.dart")
MIGRATIONS = []
for m in re.finditer(
    r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],",
    mig_text, re.S,
):
    MIGRATIONS.append((int(m.group(1)), re.findall(r"r'''(.*?)'''", m.group(3), re.S)))
check([v for v, _ in MIGRATIONS] == [1, 2], "المخطط v1+v2 فقط: لم تُضف ترحيلة (لا قاعدة ولا جدول حذف جديد)")

def new_db(path=":memory:"):
    db = sqlite3.connect(path)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys = ON")
    for _, stmts in MIGRATIONS:
        for s in stmts:
            db.execute(s)
    db.commit()
    return db

# ---------------------------------------------------------------- استعلامات Dart
src = read(LIB / "brain_item_purger.dart")
Q = {m.group(1): m.group(2)
     for m in re.finditer(r"static const String (_sql\w+) = r'''(.*?)''';", src, re.S)}
check({"_sqlDerivedKnowledge", "_sqlDerivedSkills", "_sqlExperiencesListing",
       "_sqlSkillOrigin", "_sqlKnowledgeOrigin"} <= set(Q),
      "استُخرجت استعلامات المشتقات والمراجع من brain_item_purger.dart")

def jmeta(d):
    return json.dumps(d, ensure_ascii=False)

def add_mem(db, i, content=None, status="active", meta=None):
    db.execute("INSERT INTO memories (id, content, status, metadata) VALUES (?,?,?,?)",
               (i, content or f"ذكرى {i}", status, jmeta(meta or {})))
def add_kn(db, i, title=None, status="active", meta=None):
    db.execute("INSERT INTO knowledge (id, title, content, status, metadata) VALUES (?,?,?,?,?)",
               (i, title or f"معرفة {i}", f"نص {i}", status, jmeta(meta or {})))
def add_ex(db, i, status="proposed", task=None, meta=None):
    db.execute("INSERT INTO experiences (id, title, content, status, task_id, metadata) VALUES (?,?,?,?,?,?)",
               (i, f"تجربة {i}", f"نص {i}", status, task, jmeta(meta or {})))
def add_sk(db, i, status="active", meta=None):
    db.execute("INSERT INTO skills (id, name, content, status, metadata) VALUES (?,?,?,?,?)",
               (i, f"مهارة {i}", "خطوات", status, jmeta(meta or {})))
def add_task(db, i, status):
    db.execute("INSERT INTO tasks (id, title, status) VALUES (?,?,?)", (i, f"مهمة {i}", status))

def ids(rows):
    return [r["v"] for r in rows if isinstance(r["v"], str)]

# ---------------------------------------------------------------- نسخة بايثون من BrainItemPurger
class Refused(Exception):
    pass

def exists(db, table, i):
    return db.execute(f"SELECT 1 FROM {table} WHERE id=?", (i,)).fetchone() is not None

TABLE = {"memory": "memories", "knowledge": "knowledge", "experience": "experiences", "skill": "skills"}

def related_experiences(db, kind, i):
    out = set()
    def col(sql, args):
        for r in db.execute(sql, args):
            if isinstance(r["v"], str) and r["v"]:
                out.add(r["v"])
    def skill(sid):
        col("SELECT experience_id AS v FROM skill_experiences WHERE skill_id = ?", (sid,))
        col(Q["_sqlSkillOrigin"], (sid,))
    if kind == "experience":
        out.add(i)
    elif kind == "skill":
        skill(i)
    elif kind == "knowledge":
        col(Q["_sqlExperiencesListing"], (i,))
        col(Q["_sqlKnowledgeOrigin"], (i,))
        for r in db.execute("SELECT skill_id AS v FROM skill_knowledge WHERE knowledge_id = ?", (i,)).fetchall():
            skill(r["v"])
    return out

def blocked(db, kind, i, probe=None):
    exp = related_experiences(db, kind, i)
    if exp:
        marks = ", ".join("?" * len(exp))
        rows = db.execute(
            "SELECT DISTINCT t.title AS v FROM experiences e JOIN tasks t ON t.id = e.task_id "
            f"WHERE t.status = 'in_progress' AND e.id IN ({marks})", list(exp)).fetchall()
        if rows:
            return "مهمة قيد التنفيذ: " + "، ".join(r["v"] for r in rows)
    if probe:
        r = probe(kind, i)
        if r:
            return r
    return None

def prepare(db, kind, i):
    """تهيئة الحالة؛ تعيد دالة تراجع."""
    t = TABLE[kind]
    prev = db.execute(f"SELECT status FROM {t} WHERE id=?", (i,)).fetchone()["status"]
    if kind == "experience":
        if prev not in ("verified", "useful"):
            return lambda: None
        db.execute("UPDATE experiences SET status='proposed' WHERE id=?", (i,))
    else:
        if prev == "archived":
            return lambda: None
        db.execute(f"UPDATE {t} SET status='archived' WHERE id=?", (i,))
    db.commit()
    def undo():
        db.execute(f"UPDATE {t} SET status=? WHERE id=?", (prev, i))
        db.commit()
    return undo

def hard_delete(db, kind, i):
    """نسخة من قواعد delete(confirm: true, detachLinks: true) في المستودعات."""
    t = TABLE[kind]
    status = db.execute(f"SELECT status FROM {t} WHERE id=?", (i,)).fetchone()["status"]
    if kind == "experience":
        assert status not in ("verified", "useful"), "مستودع التجارب يرفض الحالة المحمية"
    else:
        assert status == "archived", "المستودع يرفض غير المؤرشف"
    links = {
        "memory": ["SELECT COUNT(*) FROM knowledge_memories WHERE memory_id=?"],
        "knowledge": ["SELECT COUNT(*) FROM knowledge_memories WHERE knowledge_id=?",
                      "SELECT COUNT(*) FROM skill_knowledge WHERE knowledge_id=?"],
        "experience": ["SELECT COUNT(*) FROM skill_experiences WHERE experience_id=?"],
        "skill": ["SELECT COUNT(*) FROM skill_knowledge WHERE skill_id=?",
                  "SELECT COUNT(*) FROM skill_experiences WHERE skill_id=?"],
    }[kind]
    n = sum(db.execute(q, (i,)).fetchone()[0] for q in links)
    if kind == "skill":  # المهارات تحذف روابطها صراحة (لا CASCADE في استعلام المستودع)
        db.execute("DELETE FROM skill_knowledge WHERE skill_id=?", (i,))
        db.execute("DELETE FROM skill_experiences WHERE skill_id=?", (i,))
    db.execute(f"DELETE FROM {t} WHERE id=?", (i,))
    db.commit()
    assert not exists(db, t, i)
    return n

def origin_without(meta):
    meta = dict(meta)
    o = meta.get("origin")
    if isinstance(o, dict):
        o = dict(o)
        o.pop("experienceId", None)
        o.pop("taskId", None)
        o["removed"] = True
        meta["origin"] = o
    return meta

def clean_refs(db, purged):
    cleaned = 0
    for p in purged:
        k, i = p.split(":", 1)
        if k == "experience":
            for sql, table in ((Q["_sqlDerivedKnowledge"], "knowledge"), (Q["_sqlDerivedSkills"], "skills")):
                for tid in ids(db.execute(sql, (i,)).fetchall()):
                    m = json.loads(db.execute(f"SELECT metadata FROM {table} WHERE id=?", (tid,)).fetchone()[0])
                    db.execute(f"UPDATE {table} SET metadata=? WHERE id=?", (jmeta(origin_without(m)), tid))
                    cleaned += 1
        if k == "knowledge":
            for eid in ids(db.execute(Q["_sqlExperiencesListing"], (i,)).fetchall()):
                m = json.loads(db.execute("SELECT metadata FROM experiences WHERE id=?", (eid,)).fetchone()[0])
                lr = m.get("learning")
                if not isinstance(lr, dict) or not isinstance(lr.get("lessonKnowledgeIds"), list):
                    continue
                lr = dict(lr)
                lr["lessonKnowledgeIds"] = [v for v in lr["lessonKnowledgeIds"] if str(v) != i]
                m["learning"] = lr
                db.execute("UPDATE experiences SET metadata=? WHERE id=?", (jmeta(m), eid))
                cleaned += 1
    db.commit()
    return cleaned

def purge(db, kind, i, confirm=True, include_derived=False, probe=None, fail_on=None):
    if not confirm:
        raise Refused("notConfirmed")
    if not exists(db, TABLE[kind], i):
        raise Refused("notFound")
    b = blocked(db, kind, i, probe)
    if b:
        raise Refused(b)
    derived_k = ids(db.execute(Q["_sqlDerivedKnowledge"], (i,)).fetchall()) if kind == "experience" else []
    derived_s = ids(db.execute(Q["_sqlDerivedSkills"], (i,)).fetchall()) if kind == "experience" else []
    if include_derived:
        for k in derived_k:
            if blocked(db, "knowledge", k, probe):
                raise Refused("derived blocked")
        for s in derived_s:
            if blocked(db, "skill", s, probe):
                raise Refused("derived blocked")
    db.execute("PRAGMA secure_delete = ON")
    targets = ([("knowledge", k) for k in derived_k] + [("skill", s) for s in derived_s] if include_derived else []) + [(kind, i)]
    purged = []
    for k, tid in targets:
        undo = prepare(db, k, tid)
        try:
            if fail_on == (k, tid):
                raise RuntimeError("فشل محاكى")
            hard_delete(db, k, tid)
            purged.append(f"{k}:{tid}")
        except Exception:
            undo()
            raise
    cleaned = clean_refs(db, purged)
    try:
        db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    except sqlite3.Error:
        pass
    return purged, cleaned

def refused(fn):
    try:
        fn()
    except Refused:
        return True
    return False

# ================================================================ الفحوص
# 1) تأكيد
db = new_db()
add_mem(db, "m1")
check(refused(lambda: purge(db, "memory", "m1", confirm=False)) and exists(db, "memories", "m1"),
      "بلا تأكيد لا يُحذف شيء")
check(refused(lambda: purge(db, "memory", "nope")), "معلومة غير موجودة: رفض notFound")

# 2) الحذف من المستودع الأصلي لكل نوع (نشطة → تُؤرشف ثم تُحذف)
for kind, adder, i in (("memory", add_mem, "m1x"), ("knowledge", add_kn, "k1"),
                       ("skill", add_sk, "s1"), ("experience", add_ex, "e1")):
    db = new_db()
    adder(db, i)
    db.commit()
    purged, _ = purge(db, kind, i)
    check(purged == [f"{kind}:{i}"] and not exists(db, TABLE[kind], i),
          f"{kind}: الصف محذوف من جدوله الأصلي")

db = new_db()
add_ex(db, "e1", status="verified"); db.commit()
purge(db, "experience", "e1")
check(not exists(db, "experiences", "e1"), "تجربة verified (محمية) تُحذف بعد خفض مؤقت")
add_ex(db, "e2", status="useful"); db.commit()
purge(db, "experience", "e2")
check(not exists(db, "experiences", "e2"), "تجربة useful (محمية) تُحذف بعد خفض مؤقت")

# 3) العلاقات: تُزال الروابط فقط والمعلومات المرتبطة تبقى
db = new_db()
add_mem(db, "m1"); add_kn(db, "k1"); add_sk(db, "s1"); add_ex(db, "e1")
db.execute("INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('k1','m1')")
db.execute("INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES ('s1','k1')")
db.execute("INSERT INTO skill_experiences (skill_id, experience_id) VALUES ('s1','e1')")
db.commit()
purge(db, "memory", "m1")
check(exists(db, "knowledge", "k1") and db.execute("SELECT COUNT(*) FROM knowledge_memories").fetchone()[0] == 0,
      "حذف ذكرى: رابط المعرفة يُزال والمعرفة تبقى")
purge(db, "knowledge", "k1")
check(exists(db, "skills", "s1") and db.execute("SELECT COUNT(*) FROM skill_knowledge").fetchone()[0] == 0,
      "حذف معرفة: رابط المهارة يُزال والمهارة تبقى")
purge(db, "experience", "e1")
check(exists(db, "skills", "s1") and db.execute("SELECT COUNT(*) FROM skill_experiences").fetchone()[0] == 0,
      "حذف تجربة: رابط المهارة يُزال والمهارة تبقى")
db.execute("INSERT INTO knowledge (id,title,content) VALUES ('k9','ع','ن')")
db.execute("INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES ('s1','k9')")
db.commit()
purge(db, "skill", "s1")
check(not exists(db, "skills", "s1") and exists(db, "knowledge", "k9")
      and db.execute("SELECT COUNT(*) FROM skill_knowledge").fetchone()[0] == 0,
      "حذف مهارة: روابطها تُزال والمعرفة تبقى")
check(db.execute("PRAGMA foreign_key_check").fetchall() == [], "لا مفاتيح أجنبية معلّقة بعد الحذف")

# 4) المشتقات والمراجع المعلّقة
db = new_db()
add_ex(db, "e1")
add_kn(db, "kd", meta={"origin": {"kind": "experience", "experienceId": "e1", "taskId": "t0"}})
add_sk(db, "sd", meta={"origin": {"kind": "experience", "experienceId": "e1"}, "verified": True})
add_kn(db, "kfree")
db.commit()
check(ids(db.execute(Q["_sqlDerivedKnowledge"], ("e1",)).fetchall()) == ["kd"], "استعلام المعرفة المشتقة يجد المشتقة فقط")
check(ids(db.execute(Q["_sqlDerivedSkills"], ("e1",)).fetchall()) == ["sd"], "استعلام المهارات المشتقة يجد المشتقة فقط")
purged, cleaned = purge(db, "experience", "e1")
m = json.loads(db.execute("SELECT metadata FROM knowledge WHERE id='kd'").fetchone()[0])
check(cleaned == 2 and "experienceId" not in m["origin"] and m["origin"]["removed"] is True
      and exists(db, "knowledge", "kd") and exists(db, "skills", "sd"),
      "بلا includeDerived: المشتقات تبقى والمرجع المعلّق يُنظَّف")
ms = json.loads(db.execute("SELECT metadata FROM skills WHERE id='sd'").fetchone()[0])
check(ms["verified"] is True, "تنظيف المرجع يحفظ بقية مفاتيح metadata")

db = new_db()
add_ex(db, "e1")
add_kn(db, "kd", meta={"origin": {"experienceId": "e1"}})
add_sk(db, "sd", meta={"origin": {"experienceId": "e1"}})
add_kn(db, "kfree")
db.commit()
purged, cleaned = purge(db, "experience", "e1", include_derived=True)
check(sorted(purged) == ["experience:e1", "knowledge:kd", "skill:sd"] and exists(db, "knowledge", "kfree"),
      "مع includeDerived: تُحذف المشتقات وحدها وما عداها يبقى")

db = new_db()
add_kn(db, "k1"); add_kn(db, "k2")
add_ex(db, "e1", meta={"learning": {"lessonKnowledgeIds": ["k1", "k2"], "x": 1}})
db.commit()
check(ids(db.execute(Q["_sqlExperiencesListing"], ("k1",)).fetchall()) == ["e1"], "استعلام lessonKnowledgeIds يجد التجربة")
purge(db, "knowledge", "k1")
m = json.loads(db.execute("SELECT metadata FROM experiences WHERE id='e1'").fetchone()[0])
check(m["learning"]["lessonKnowledgeIds"] == ["k2"] and m["learning"]["x"] == 1,
      "حذف معرفة يزيل معرّفها من lessonKnowledgeIds ويحفظ بقية المفاتيح")

db = new_db()
add_ex(db, "e1", meta={"learning": "scalar-not-object"})
add_kn(db, "k1"); db.commit()
purge(db, "knowledge", "k1")
check(not exists(db, "knowledge", "k1"), "metadata غير متوقعة الشكل لا تُفشل الحذف")

# 5) سلامة العمليات النشطة
db = new_db()
add_task(db, "t1", "in_progress")
add_ex(db, "e1", status="verified", task="t1"); db.commit()
check(refused(lambda: purge(db, "experience", "e1")) and exists(db, "experiences", "e1"),
      "تجربة مرتبطة بمهمة in_progress: رفض")
check(db.execute("SELECT status FROM experiences WHERE id='e1'").fetchone()[0] == "verified",
      "الرفض قبل أي كتابة: لم تُخفض حالة التجربة المحمية")

db = new_db()
add_task(db, "t1", "in_progress")
add_ex(db, "e1", task="t1"); add_sk(db, "s1"); add_kn(db, "k1")
db.execute("INSERT INTO skill_experiences (skill_id, experience_id) VALUES ('s1','e1')")
db.execute("INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES ('s1','k1')")
db.commit()
check(refused(lambda: purge(db, "skill", "s1")) and exists(db, "skills", "s1"), "مهارة مرتبطة بتجربة لمهمة نشطة: رفض")
check(refused(lambda: purge(db, "knowledge", "k1")) and exists(db, "knowledge", "k1"), "معرفة مرتبطة بمهارة لمهمة نشطة: رفض")

db = new_db()
add_task(db, "t1", "in_progress")
add_ex(db, "e1", task="t1")
add_kn(db, "k1", meta={"origin": {"experienceId": "e1"}}); db.commit()
check(refused(lambda: purge(db, "knowledge", "k1")), "معرفة مشتقة من تجربة لمهمة نشطة: رفض")

db = new_db()
add_task(db, "t1", "in_progress")
add_ex(db, "e1", meta={"learning": {"lessonKnowledgeIds": ["k1"]}}, task="t1")
add_kn(db, "k1"); db.commit()
check(refused(lambda: purge(db, "knowledge", "k1")), "معرفة مسرودة في lessonKnowledgeIds لتجربة نشطة: رفض")

for status in ("open", "done", "cancelled"):
    db = new_db()
    add_task(db, "t1", status); add_ex(db, "e1", task="t1"); db.commit()
    purge(db, "experience", "e1")
    check(not exists(db, "experiences", "e1"), f"مهمة بحالة {status} لا تمنع الحذف")

db = new_db()
add_task(db, "t1", "in_progress")
add_ex(db, "e1"); add_kn(db, "kd", meta={"origin": {"experienceId": "e1"}})
add_ex(db, "e2", task="t1")
db.execute("INSERT INTO skills (id,name,content,metadata) VALUES ('sd','مشتقة','x',?)", (jmeta({"origin": {"experienceId": "e1"}}),))
db.execute("INSERT INTO skill_experiences (skill_id, experience_id) VALUES ('sd','e2')")
db.commit()
check(refused(lambda: purge(db, "experience", "e1", include_derived=True)) and exists(db, "experiences", "e1")
      and exists(db, "knowledge", "kd"),
      "مشتقة مرتبطة بمهمة نشطة: حذف المشتقات مرفوض ولا يُحذف شيء")
purge(db, "experience", "e1", include_derived=False)
check(not exists(db, "experiences", "e1") and exists(db, "skills", "sd"),
      "بدون includeDerived يُحذف الأصل وتبقى المشتقة المحمية")

db = new_db()
add_mem(db, "m1"); db.commit()
check(refused(lambda: purge(db, "memory", "m1", probe=lambda k, i: "عملية نسخ جارية")) and exists(db, "memories", "m1"),
      "الفحص الخارجي لتنفيذ نشط يمنع الحذف")

# 6) فشل الحذف يُعيد الحالة السابقة
db = new_db()
add_sk(db, "s1", status="active"); db.commit()
try:
    purge(db, "skill", "s1", fail_on=("skill", "s1"))
except RuntimeError:
    pass
check(db.execute("SELECT status FROM skills WHERE id='s1'").fetchone()[0] == "active" and exists(db, "skills", "s1"),
      "فشل الحذف يتراجع عن الأرشفة ولا يترك حالة معدّلة")
add_ex(db, "e1", status="useful"); db.commit()
try:
    purge(db, "experience", "e1", fail_on=("experience", "e1"))
except RuntimeError:
    pass
check(db.execute("SELECT status FROM experiences WHERE id='e1'").fetchone()[0] == "useful",
      "فشل حذف تجربة محمية يعيد حالتها الأصلية")

# 7) بقايا المحتوى في ملف القاعدة (ما يصل إلى النسخ الاحتياطية)
tmp = tempfile.mkdtemp()
try:
    path = os.path.join(tmp, "brain.db")
    db = new_db(path)
    db.execute("PRAGMA journal_mode = WAL")
    add_mem(db, "ms", content=f"ذكرى {SECRET}")
    add_kn(db, "ks", title=f"عنوان {SECRET}")
    db.commit()
    db.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    check(SECRET.encode() in Path(path).read_bytes(), "(ضابط) المحتوى موجود في الملف قبل الحذف")
    purge(db, "memory", "ms")
    purge(db, "knowledge", "ks")
    blobs = Path(path).read_bytes()
    wal = Path(path + "-wal")
    if wal.exists():
        blobs += wal.read_bytes()
    check(SECRET.encode() not in blobs, "بعد الحذف لا يبقى المحتوى في ملف القاعدة ولا WAL (نسخة لاحقة نظيفة)")
    db.close()
    # ضابط سلبي: بلا secure_delete يبقى المحتوى (يثبت أن الفحص يكشف الخلل)
    path2 = os.path.join(tmp, "plain.db")
    d2 = new_db(path2)
    d2.execute("PRAGMA secure_delete = OFF")  # بعض بيئات SQLite تفعّله افتراضياً عند الترجمة
    add_mem(d2, "mp", content=f"ذكرى {SECRET}"); d2.commit()
    d2.execute("DELETE FROM memories"); d2.commit(); d2.close()
    check(SECRET.encode() in Path(path2).read_bytes(), "(ضابط سلبي) بلا secure_delete يبقى المحتوى في الملف")
finally:
    shutil.rmtree(tmp, ignore_errors=True)

# 8) لا يظهر المحذوف في البحث بعد الحذف (استعلام العقل نفسه: جداول فقط)
db = new_db()
add_kn(db, "k1", title=f"عنوان {SECRET}"); db.commit()
purge(db, "knowledge", "k1")
check(db.execute("SELECT COUNT(*) FROM knowledge WHERE title LIKE ?", (f"%{SECRET}%",)).fetchone()[0] == 0,
      "لا صف يطابق البحث بعد الحذف (البحث يقرأ الجداول مباشرة بلا فهرس منفصل)")

# ================================================================ فحوص نصية على المصادر
check(not re.search(r"CREATE TABLE|CREATE VIRTUAL|sqlite3\.open|openFile|File\(", src),
      "الخدمة لا تنشئ جدولاً ولا قاعدة ولا تفتح ملفاً (لا تخزين مكرر)")
check(len(re.findall(r"\.delete\(\s*t\.id,\s*confirm: true,\s*detachLinks: true\)", src)) == 4,
      "الحذف الفعلي يمرّ عبر delete() في المستودعات الأربعة وحدها")
check("DELETE FROM" not in src, "الخدمة لا تحوي أي DELETE خاماً: لا نظام حذف مكرر")
check("PRAGMA secure_delete = ON" in src and "wal_checkpoint(TRUNCATE)" in src,
      "مسح بقايا المحتوى (secure_delete) ثم checkpoint للـWAL")
check("activeTaskStatus = 'in_progress'" in src and "BrainPurgeRefusal.activeExecution" in src,
      "المنع عند عملية تنفيذ نشطة موجود")
check(src.index("blockedReason != null") < src.index("raw.execute('PRAGMA secure_delete = ON')"),
      "فحص التنفيذ النشط قبل أي كتابة")
check("onDataChanged" in src and "_notify()" in src, "إبلاغ مستمعي الذاكرة المؤقتة بعد الحذف")
check("clearCache" in read(LIB / "brain_search.dart") and "total_changes()" in read(LIB / "brain_search.dart"),
      "كاش البحث يُبطَل ذاتياً بتغيّر البيانات (total_changes) وفيه clearCache")
home = read(HOME)
check("_purgeBrainItem" in home and "_confirmPurge" in home and "حذف نهائي" in home,
      "الواجهة: زر «حذف نهائي» ونافذة التأكيد")
check("لا يمكن التراجع" in home, "نافذة التأكيد تذكر عدم إمكانية التراجع")
check("plan.isBlocked" in home and "_showPurgeBlocked" in home, "الواجهة تعرض سبب المنع ولا تحذف")
check("BrainItemPurger.supportedKinds" in home, "الزر لا يُعرض إلا للأنواع المدعومة")
# B128A: التنفيذ عبر خدمة التسجيل الموحّد (تستدعي BrainItemPurger.purge نفسه).
check(home.index("await _confirmPurge") < home.index("_deletionService.request(disableKind"), "التأكيد قبل الحذف")
check("_purger.purge(" in read(LIB / "brain_deletion_requests.dart"), "الحذف الفعلي ما زال عبر BrainItemPurger.purge")
for name in ("brain_disable.dart", "brain_item_disabler.dart"):
    check((LIB / name).exists(), f"B120 محفوظ: {name}")
check("_setBrainItemDisabled" in home and "BrainItemDisabler" in home, "B120 محفوظ: التعطيل وإعادة التفعيل في الواجهة")
check("disable(" in read(LIB / "memory_repository.dart") and "enable(" in read(LIB / "skill_repository.dart"),
      "B120 محفوظ: disable/enable في المستودعات")
# المستودعات لم يُغيَّر فيها الحذف نفسه
for f in ("memory", "knowledge", "experience", "skill"):
    t = read(LIB / f"{f}_repository.dart")
    check("confirm: true is required" in t or "confirm: true" in t, f"{f}_repository: شروط delete الأصلية قائمة")

print()
print("FAILED" if fails else "ALL OK", len([1 for _ in fails]), "failures")
sys.exit(1 if fails else 0)
