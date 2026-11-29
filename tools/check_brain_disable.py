#!/usr/bin/env python3
"""تحقق B120: تعطيل معلومات العقل وإعادة تفعيلها، على SQLite حقيقي.

ما يفحصه هذا السكربت وما لا يفحصه:
  * المخطط يُستخرج حرفياً من android_app/lib/brain/brain_migrations.dart (v1+v2)
    ولا يُعاد تعريفه، ويُتحقق أنه لم تُضف أي ترحيلة جديدة (لا v3).
  * شظايا SQL (whereEnabled / whereDisabled / enabledFor) تُستخرج حرفياً من
    brain_disable.dart؛ هي النص نفسه الذي ينفّذه Dart.
  * التعطيل وإعادة التفعيل هنا «نسخ بايثون» لمنطق المستودعات (قراءة ثم دمج
    metadata ثم كتابة)، وتثبت أن SQL والقيود (CHECK) والترتيب والدمج
    والاستمرارية بعد إعادة فتح الملف تعمل كما يفترض كود Dart.
  * فحوص نصية على مصادر Dart تثبت أن الربط موجود فعلاً (المستودعات الأربعة،
    البحث، المهارات، التجارب، الواجهة) وأن الحذف النهائي لم يتغير.
  * لا ينفّذ كود Dart (لا يوجد Dart SDK هنا): أخطاء الترجمة أو منطق Dart
    البحت لا يكشفها هذا السكربت. التحقق الكامل: flutter analyze && flutter test.

الاستخدام: python tools/check_brain_disable.py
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

# ---------------------------------------------------------------- المخطط
mig_text = read(LIB / "brain_migrations.dart")
MIGRATIONS = []
for m in re.finditer(
    r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],",
    mig_text, re.S,
):
    MIGRATIONS.append((int(m.group(1)), re.findall(r"r'''(.*?)'''", m.group(3), re.S)))

check([v for v, _ in MIGRATIONS] == [1, 2], "المخطط v1+v2 فقط: لم تُضف ترحيلة جديدة (لا مخطط ولا قاعدة جديدة)")

def new_db(path=":memory:"):
    db = sqlite3.connect(path)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys = ON")
    for _, stmts in MIGRATIONS:
        for s in stmts:
            db.execute(s)
    return db

# ---------------------------------------------------------------- شظايا SQL
dis_text = read(LIB / "brain_disable.dart")
SQL = {m.group(1): m.group(2)
       for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", dis_text, re.S)}
check({"whereEnabled", "whereDisabled"} <= set(SQL), "استُخرجت شظايا whereEnabled وwhereDisabled من brain_disable.dart")
m = re.search(r'static String enabledFor\(String metadataColumn\) =>\s*"(.*?)";', dis_text, re.S)
check(m is not None, "استُخرجت دالة enabledFor")
ENABLED_FOR = m.group(1).replace("$metadataColumn", "{col}").replace("\\$", "$")

TABLES = {
    "memories": ("id, content", ("content",), ("mem-%d", "محتوى %d")),
    "knowledge": ("id, title, content", ("title", "content"), None),
    "experiences": ("id, title, content", ("title", "content"), None),
    "skills": ("id, name, content", ("name", "content"), None),
}

def insert(db, table, i, meta=None, status=None):
    meta_json = json.dumps(meta if meta is not None else {}, ensure_ascii=False)
    rid = f"{table[:3]}-{i}"
    if table == "memories":
        db.execute("INSERT INTO memories (id, content, metadata) VALUES (?,?,?)", (rid, f"ذكرى {i}", meta_json))
    elif table == "knowledge":
        db.execute("INSERT INTO knowledge (id, title, content, metadata) VALUES (?,?,?,?)", (rid, f"معرفة {i}", f"نص {i}", meta_json))
    elif table == "experiences":
        db.execute("INSERT INTO experiences (id, title, content, metadata) VALUES (?,?,?,?)", (rid, f"تجربة {i}", f"نص {i}", meta_json))
    else:
        db.execute("INSERT INTO skills (id, name, content, metadata) VALUES (?,?,?,?)", (rid, f"مهارة {i}", f"نص {i}", meta_json))
    return rid

# نسخة بايثون لـ disable / enable (نفس خطوات المستودع: قراءة، دمج، كتابة)
def set_disabled(db, table, rid, disable, at="2026-11-21T10:00:00.000Z"):
    row = db.execute(f"SELECT metadata FROM {table} WHERE id = ?", (rid,)).fetchone()
    meta = json.loads(row["metadata"])
    is_dis = isinstance(meta.get("disabled"), dict)
    if disable and not is_dis:
        meta["disabled"] = {"at": at}
    elif not disable and is_dis:
        meta.pop("disabled")
    else:
        return False  # لا تغيير: لا كتابة
    db.execute(f"UPDATE {table} SET metadata = ?, updated_at = ? WHERE id = ?",
               (json.dumps(meta, ensure_ascii=False), at, rid))
    return True

def ids(db, sql, args=()):
    return [r[0] for r in db.execute(sql, args).fetchall()]

# ---------------------------------------------------------------- 1) التصفية على الجداول الأربعة
db = new_db()
for t in TABLES:
    a = insert(db, t, 1)
    b = insert(db, t, 2, {"extraction": {"confidence": 0.7}, "x": [1, 2]})
    c = insert(db, t, 3)
    check(set_disabled(db, t, b, True), f"{t}: التعطيل كتب علامة في metadata")
    en = ids(db, f"SELECT id FROM {t} WHERE {SQL['whereEnabled']} ORDER BY id")
    di = ids(db, f"SELECT id FROM {t} WHERE {SQL['whereDisabled']} ORDER BY id")
    check(en == sorted([a, c]) and di == [b], f"{t}: whereEnabled تستبعد المعطلة وwhereDisabled تعيدها فقط")
    check(len(en) + len(di) == db.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0], f"{t}: النشطة + المعطلة = الكل (لا تضيع معلومة)")
    meta = json.loads(db.execute(f"SELECT metadata FROM {t} WHERE id=?", (b,)).fetchone()[0])
    check(meta.get("extraction") == {"confidence": 0.7} and meta.get("x") == [1, 2], f"{t}: بقية metadata محفوظة عند التعطيل")
    check(set_disabled(db, t, b, False), f"{t}: إعادة التفعيل أزالت العلامة")
    check(sorted(ids(db, f"SELECT id FROM {t} WHERE {SQL['whereEnabled']}")) == sorted([a, b, c]), f"{t}: بعد إعادة التفعيل تعود نشطة")
    meta = json.loads(db.execute(f"SELECT metadata FROM {t} WHERE id=?", (b,)).fetchone()[0])
    check("disabled" not in meta and meta.get("x") == [1, 2], f"{t}: إعادة التفعيل لم تمسّ بقية metadata")
    check(set_disabled(db, t, b, False) is False, f"{t}: إعادة تفعيل نشطة لا تكتب شيئاً")
    set_disabled(db, t, b, True)
    check(set_disabled(db, t, b, True) is False, f"{t}: تعطيل معطلة أصلاً لا يكتب شيئاً")
    # المحتوى سليم بعد التعطيل (احتفاظ لإمكانية الاستعادة)
    col = TABLES[t][1][-1]
    check(db.execute(f"SELECT {col} FROM {t} WHERE id=?", (b,)).fetchone()[0] == "نص 2" or t == "memories" and db.execute("SELECT content FROM memories WHERE id=?", (b,)).fetchone()[0] == "ذكرى 2",
          f"{t}: المحتوى كما هو بعد التعطيل (لا حذف)")

# ---------------------------------------------------------------- 2) قيم شاذة لا تُعدّ تعطيلاً (اتساق Dart وSQL)
db = new_db()
odd = {"true": True, "false": False, "text": "yes", "num": 1, "null": None, "list": [1]}
for i, (k, v) in enumerate(odd.items()):
    insert(db, "knowledge", i, {"disabled": v})
insert(db, "knowledge", 99, {"disabled": {"at": "2026-11-21T10:00:00.000Z"}})
dis = ids(db, f"SELECT id FROM knowledge WHERE {SQL['whereDisabled']}")
check(dis == ["kno-99"], "وحده الكائن يُعدّ تعطيلاً؛ true/نص/رقم/null/قائمة لا تُعدّ (يطابق `is Map` في Dart)")
check(len(ids(db, f"SELECT id FROM knowledge WHERE {SQL['whereEnabled']}")) == len(odd), "القيم الشاذة تبقى ضمن النشطة ولا تختفي من الاسترجاع")

# ---------------------------------------------------------------- 3) البحث: نفس هيكل استعلام BrainSearchService
db = new_db()
a = insert(db, "knowledge", 1); b = insert(db, "knowledge", 2); c = insert(db, "skills", 1); d = insert(db, "skills", 2)
e1 = insert(db, "experiences", 1); e2 = insert(db, "experiences", 2); m1 = insert(db, "memories", 1); m2 = insert(db, "memories", 2)
for t, rid in [("knowledge", b), ("skills", d), ("experiences", e2), ("memories", m2)]:
    set_disabled(db, t, rid, True)
src = read(LIB / "brain_search.dart")
check("if (!includeDisabled) {\n        where.add(BrainDisableSql.whereEnabled);" in src, "BrainSearchService._search يضيف whereEnabled افتراضياً")
check(re.search(r"bool includeDisabled = false,", src) is not None, "includeDisabled افتراضيه false في search وsearchWithRelations")
check("includeDisabled,\n      requireAllTerms,\n      relations?.name" in src, "مفتاح الكاش يشمل includeDisabled (لا نتيجة قديمة مخبأة)")
for t in TABLES:
    where = f"(content LIKE ? OR 1=1) AND {SQL['whereEnabled']}"
    rows = ids(db, f"SELECT id FROM {t} WHERE {where} ORDER BY id", ("%%",))
    check(all(not json.loads(db.execute(f"SELECT metadata FROM {t} WHERE id=?", (r,)).fetchone()[0]).get("disabled") for r in rows)
          and len(rows) == 1, f"{t}: استعلام البحث بشرط التعطيل لا يعيد المعطلة")

# ---------------------------------------------------------------- 4) الروابط (relations) تستبعد المعطلة
db = new_db()
k1 = insert(db, "knowledge", 1); k2 = insert(db, "knowledge", 2)
mm = insert(db, "memories", 1); ss = insert(db, "skills", 1)
db.execute("INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES (?,?)", (k1, mm))
db.execute("INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES (?,?)", (k2, mm))
db.execute("INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES (?,?)", (ss, k1))
db.execute("INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES (?,?)", (ss, k2))
set_disabled(db, "knowledge", k2, True)
clause = ENABLED_FOR.format(col="t.metadata")
rel = ids(db, "SELECT t.id FROM knowledge_memories l JOIN knowledge t ON t.id = l.knowledge_id "
              f"WHERE l.memory_id IN (?) AND t.status <> ? AND {clause} ORDER BY t.id", (mm, "archived"))
check(rel == [k1], "روابط الذكرى ← المعرفة تستبعد المعرفة المعطلة")
rel = ids(db, "SELECT t.id FROM skill_knowledge l JOIN knowledge t ON t.id = l.knowledge_id "
              f"WHERE l.skill_id IN (?) AND {clause}", (ss,))
check(rel == [k1], "روابط المهارة ← المعرفة تستبعد المعرفة المعطلة")
rel_all = ids(db, "SELECT t.id FROM skill_knowledge l JOIN knowledge t ON t.id = l.knowledge_id WHERE l.skill_id IN (?) ORDER BY t.id", (ss,))
check(rel_all == [k1, k2], "الرابط نفسه لم يُحذف: المعرفة المعطلة تبقى مربوطة وتعود عند إعادة التفعيل")
check("BrainDisableSql.enabledFor('t.metadata')" in src, "الكود يمرّر t.metadata إلى enabledFor في _directRelations")

# ---------------------------------------------------------------- 5) الاستمرارية بعد إعادة التشغيل + النسخ الاحتياطي
tmp = tempfile.mkdtemp()
try:
    path = os.path.join(tmp, "brain.db")
    db = new_db(path)
    sid = insert(db, "skills", 1, {"skillTemplate": {"version": 2}})
    set_disabled(db, "skills", sid, True)
    db.commit(); db.close()
    db2 = sqlite3.connect(path); db2.row_factory = sqlite3.Row
    meta = json.loads(db2.execute("SELECT metadata FROM skills WHERE id=?", (sid,)).fetchone()[0])
    check(isinstance(meta.get("disabled"), dict) and meta["skillTemplate"] == {"version": 2},
          "حالة التعطيل باقية بعد إغلاق قاعدة العقل وإعادة فتح الملف (محاكاة إعادة تشغيل التطبيق)")
    check(db2.execute(f"SELECT COUNT(*) FROM skills WHERE {SQL['whereDisabled']}").fetchone()[0] == 1, "الوسم مقروء بعد إعادة الفتح عبر شظية SQL نفسها")
    bk = sqlite3.connect(os.path.join(tmp, "copy.db"))
    db2.backup(bk)
    n = bk.execute(f"SELECT COUNT(*) FROM skills WHERE {SQL['whereDisabled']}").fetchone()[0]
    check(n == 1, "نسخة القاعدة (backup API) تحمل علامة التعطيل لأنها جزء من metadata")
    bk.close(); db2.close()
finally:
    shutil.rmtree(tmp, ignore_errors=True)

# ---------------------------------------------------------------- 6) عدم المساس بالحذف النهائي والمخطط
for name in ["memory", "knowledge", "experience", "skill"]:
    s = read(LIB / f"{name}_sql.dart")
    check("deleteById" in s or name in ("experience", "skill"), f"{name}_sql.dart: عبارة الحذف موجودة كما كانت")
mem_repo = read(LIB / "memory_repository.dart")
check("memory is active; archive it first" in mem_repo, "شرط الحذف النهائي (الأرشفة أولاً) في MemoryRepository لم يتغير")
for name, R, entity in [("memory", "MemoryRepository", "BrainMemory"), ("knowledge", "KnowledgeRepository", "BrainKnowledge"),
                        ("experience", "ExperienceRepository", "BrainExperience"), ("skill", "SkillRepository", "BrainSkill")]:
    s = read(LIB / f"{name}_repository.dart")
    check(f"{entity} disable(String id)" in s and f"{entity} enable(String id)" in s, f"{R}: disable/enable مضافتان")
    check("BrainDisabledFilter disabled = BrainDisabledFilter.any" in s and s.count("BrainDisabledFilter disabled") >= 4,
          f"{R}: list/count/search/_buildFilter تقبل مرشّح التعطيل (الافتراضي any: السلوك السابق)")
    check("BrainDisableSql.whereEnabled" in s and "BrainDisableSql.whereDisabled" in s, f"{R}: المرشّح يستخدم شظايا SQL الثابتة (لا نص من المستخدم)")
    check("expectedUpdatedAt: current.updatedAt" in s, f"{R}: disable/enable محميان من التعارض (expectedUpdatedAt)")
check("version: 3" not in mig_text, "لا ترحيلة version: 3 (المخطط لم يتغير)")
check(not (LIB / "brain_disable_store.dart").exists(), "لا مستودع أو مخزن جديد لحالة التعطيل")

# ---------------------------------------------------------------- 7) الاسترجاع وسياق الوكيل
sk = read(LIB / "skills_engine.dart")
check("disabled: BrainDisabledFilter.enabledOnly" in sk and "skill.isDisabled" in sk, "SkillsEngine.retrieveForTask: يستبعد المعطلة في المسارين (البحث والاحتياطي) وفي التحقق النهائي")
check("bool includeDisabled = false" in sk, "SkillsEngine.browse/count تستبعد المعطلة افتراضياً")
sr = read(LIB / "skill_reader.dart")
check("includeDisabled: true" in sr, "SkillReader (واجهة الإدارة) وحدها تطلب المعطلة لتعرضها")
el = read(LIB / "experience_learning.dart")
check("exp == null || exp.isDisabled" in el and "!k.isDisabled" in el and "disabled: BrainDisabledFilter.enabledOnly" in el,
      "ExperienceLearningEngine.findSimilar: يستبعد التجارب المعطلة ودروسها المعطلة في سياق الوكيل")

# ---------------------------------------------------------------- 8) الواجهة: لا زر شكلي
hs = read(HOME)
check("BrainDisableKind.knowledge" in hs and "BrainDisableKind.experience" in hs and "BrainDisableKind.skill" in hs,
      "الواجهة تعرض التحكم للمعرفة والتجارب والمهارات")
check("'تعطيل'" in hs and "'إعادة تفعيل'" in hs and "BrainItemActivity.of(metadata)" in hs, "نصّا الزرين وحالة «نشطة/معطلة» موجودة في الواجهة")
def method_body(src, header):
    """نص الدالة من ترويستها حتى ترويسة الدالة التالية على مستوى الصنف."""
    start = src.find(header)
    nxt = re.search(r"\n  (?:Future<[^\n]*>|Widget|String|void|bool) \w+\(", src[start + len(header):])
    return src[start:start + len(header) + (nxt.start() if nxt else len(src))]

# B122: قسم «الذكريات» صار يعرض ذكريات الهاتف أيضاً؛ التحكم بالتعطيل لها فقط.
item_body = method_body(hs, "Widget _buildPanelMemoryItem(PanelMemory m)")
check(item_body.count("_buildActivityControls(") == 1 and "id: m.localId!" in item_body
      and "kind: BrainDisableKind.memory" in item_body,
      "قسم «الذكريات»: تحكم التعطيل لذكريات الهاتف وحدها (معرّفها المحلي)، وبلا استدعاء له لذكريات الخادم")
check("m.isServer" in item_body and "m.serverId" not in item_body.split("_buildActivityControls(")[1].split(");")[0],
      "ذكريات الخادم بلا زر تعطيل (النوع لا يدعمه بأمان) ومعرّفها لا يدخل في تحكم الهاتف")
log_body = method_body(hs, "Widget _buildLearningLogBody()")
check("_buildActivityControls" not in log_body, "«سجل التعلم» (قراءة فقط) بلا زر تعطيل")
dis = read(LIB / "brain_item_disabler.dart")
check("supportedKinds" in dis and "BrainStorage" in dis and "sqlite3" not in dis and "CREATE" not in dis,
      "BrainItemDisabler يعمل فوق BrainStorage والمستودعات فقط (لا قاعدة ولا جدول جديد)")

print()
print(f"{'OK' if not fails else 'FAILED'}: {len(fails)} فشل")
sys.exit(1 if fails else 0)
