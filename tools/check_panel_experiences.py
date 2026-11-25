#!/usr/bin/env python3
"""تحقق B123: توحيد عرض تجارب الخادم والهاتف في قسم «التجارب» بلوحة «مخ الوكيل».

ما يفحصه وما لا يفحصه:
  * المخطط يُستخرج حرفياً من brain_migrations.dart ويُتحقق أنه لم تُضف ترحيلة
    ولا جدول ولا قاعدة (v1+v2 فقط).
  * تجارب الخادم تُنشأ وتُقرأ بـ MemoryStore الحقيقي (SQLite حقيقي) لإثبات
    شكل JSON الذي يستهلكه SavedExperience (معرّف عددي، ثواني عصر، حالات أربع).
  * تجارب الهاتف تُقرأ بعبارات SQL المستخرجة حرفياً من experience_sql.dart
    وbrain_disable.dart على SQLite حقيقي: النشطة والمعطلة تُجلب معاً بمصادرها.
  * منطق merge نسخة بايثون لمنطق Dart: فصل المعرّفات وعدم التكرار والترتيب.
  * فحوص نصية على مصادر Dart تثبت الربط الفعلي وفصل أخطاء المصدرين
    (انقطاع الإنترنت لا يُخفي بيانات الهاتف) وعدم لمس الحذف والتعطيل.
  * لا ينفّذ كود Dart (لا SDK هنا). التحقق الكامل: flutter analyze && flutter test.

الاستخدام: python tools/check_panel_experiences.py
"""
import json, os, re, sqlite3, sys, tempfile, shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
BRAIN = LIB / "brain"

fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond:
        fails.append(msg)

def read(p):
    return Path(p).read_text(encoding="utf-8")

def sql_of(name):
    return {m.group(1): m.group(2) for m in re.finditer(
        r"static const String (\w+) = r'''(.*?)''';", read(BRAIN / name), re.S)}

# ------------------------------------------------------------ المخطط
mig = read(BRAIN / "brain_migrations.dart")
MIGRATIONS = []
for m in re.finditer(
    r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],",
    mig, re.S):
    MIGRATIONS.append((int(m.group(1)), re.findall(r"r'''(.*?)'''", m.group(3), re.S)))
check([v for v, _ in MIGRATIONS] == [1, 2], "المخطط v1+v2 فقط: لا ترحيلة ولا جدول ولا قاعدة جديدة")

def open_db(path=":memory:"):
    db = sqlite3.connect(path)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys = ON")
    for _, stmts in MIGRATIONS:
        for s in stmts:
            db.execute(s)
    return db

ESQL = sql_of("experience_sql.dart")
DIS = sql_of("brain_disable.dart") if False else {
    m.group(1): m.group(2) for m in re.finditer(
        r"static const String (\w+) = r'''(.*?)''';", read(BRAIN / "brain_disable.dart"), re.S)}
check({"listPrefix", "countPrefix", "orderUpdatedDesc", "limitOffset"} <= set(ESQL)
      and {"whereEnabled", "whereDisabled"} <= set(DIS),
      "استُخرجت عبارات SQL الحرفية للقائمة والعدّ والتعطيل")

# ------------------------------------------------------------ 1) تجارب الخادم (MemoryStore حقيقي)
sys.path.insert(0, str(ROOT / "backend"))
try:
    from app.agent.memory import MemoryStore
    tmp = tempfile.mkdtemp()
    store = MemoryStore(Path(tmp) / "server.db")
    a = store.add_experience("owner1", "عنوان أ", "محتوى أ", category="useful", outcome="نجحت")
    b = store.add_experience("owner1", "عنوان ب", "محتوى ب")
    store.add_experience("owner2", "غريبة", "لمالك آخر")
    rows = store.list_experiences("owner1")
    # ما يستهلكه SavedExperience.fromJson: معرّف عددي وثواني عصر وحالة من أربع.
    check(len(rows) == 2 and all(isinstance(r["id"], int) for r in rows),
          "الخادم يعيد معرّفات عددية ولا يعيد تجارب مالك آخر")
    check(all(isinstance(r["created"], float) and r["created"] > 0
              and isinstance(r["updated"], float) for r in rows),
          "تاريخا الإنشاء والتحديث ثوانٍ عصرية (يفسّرهما _epochSecondsToUtc)")
    check({r["category"] for r in rows} <= {"verified", "proposed", "failed", "useful"},
          "حالات الخادم الأربع هي نفسها قيم ExperienceStatus على الهاتف")
    # B130: أضاف الخادم حقل `state` (active/disabled)؛ SavedExperience يقرأ
    # بمفاتيح مسمّاة فيتجاهله. لا يزال لا حقل مصدر تعلّم.
    check(set(rows[0]) == {"id", "title", "content", "category", "outcome",
                           "conversation_id", "created", "updated", "state"}
          and rows[0]["state"] == "active",
          "حقول الخادم كما يقرؤها SavedExperience (+ state=active منذ B130؛ لا حقل مصدر تعلّم)")
    SERVER = [dict(r) for r in rows]
    shutil.rmtree(tmp, ignore_errors=True)
except ImportError as e:
    print(f"SKIP فحوص MemoryStore الحقيقي (استيراد): {e}")
    SERVER = [
        {"id": 1, "title": "خادم 1", "content": "ج", "category": "useful", "outcome": "نجحت",
         "conversation_id": None, "created": 1790000000.0, "updated": 1790000100.0},
        {"id": 2, "title": "خادم 2", "content": "ج", "category": "proposed", "outcome": "",
         "conversation_id": "c1", "created": 1790000200.0, "updated": 1790000200.0},
    ]

# ------------------------------------------------------------ 2) تجارب الهاتف: نشطة ومعطلة بمصادرها
tmp = tempfile.mkdtemp()
db = open_db(os.path.join(tmp, "brain.db"))
def add_exp(eid, title, source, status, meta=None, updated="2026-11-20T10:00:00.000Z"):
    db.execute(ESQL["insert"], (eid, None, None, title, "محتوى " + title, "نتيجة", "task",
                                source, status, "2026-11-20T09:00:00.000Z", updated,
                                json.dumps(meta or {}, ensure_ascii=False)))
add_exp("1", "هاتف نشطة بمعرّف يشبه الخادم", "user", "verified")
add_exp("e-dis", "هاتف معطلة", "extracted", "proposed",
        {"disabled": {"at": "2026-11-20T11:00:00.000Z"}, "extraction": {"confidence": 0.7}},
        updated="2026-11-20T11:00:00.000Z")
add_exp("e-imp", "هاتف مستوردة", "import", "useful", updated="2026-11-20T08:00:00.000Z")
add_exp("e-sys", "هاتف نظام", "system", "failed", updated="2026-11-20T07:00:00.000Z")
db.commit()
rows = db.execute(f"{ESQL['listPrefix']} {ESQL['orderUpdatedDesc']} {ESQL['limitOffset']}", [100, 0]).fetchall()
PHONE = [dict(r) for r in rows]
check([r["id"] for r in PHONE] == ["e-dis", "1", "e-imp", "e-sys"],
      "القارئ يجلب النشطة والمعطلة معاً بترتيب الأحدث تعديلاً")
check({r["source"] for r in PHONE} == {"user", "extracted", "import", "system"},
      "المصادر الأربعة (مستخدم/استخراج/استيراد/نظام) محفوظة كما سُجّلت")
dis = db.execute(f"{ESQL['listPrefix']} WHERE {DIS['whereDisabled']}").fetchall()
en = db.execute(f"{ESQL['listPrefix']} WHERE {DIS['whereEnabled']}").fetchall()
check([r["id"] for r in dis] == ["e-dis"] and len(en) == 3, "النشطة والمعطلة تُميَّزان بعلامة metadata.disabled")
check(all(json.loads(r["metadata"]) is not None for r in PHONE) and
      json.loads(PHONE[0]["metadata"])["extraction"]["confidence"] == 0.7,
      "حقول التجربة وmetadata تبقى كما هي دون تحويل")
cnt = db.execute("SELECT COUNT(*) FROM experiences").fetchone()[0]
check(cnt == 4, "القراءة لا تنشئ ولا تنسخ ولا تدمج سجلات")
db.close(); shutil.rmtree(tmp, ignore_errors=True)

# ------------------------------------------------------------ 3) نسخة بايثون لمنطق merge
def merge(server, phone):
    by = {}
    for s in server:
        k = f"server:{s['id']}"
        by.setdefault(k, {"key": k, "origin": "الخادم", "sort": s.get("updated") or s.get("created")})
    for p in phone:
        k = f"phone:{p['id']}"
        by.setdefault(k, {"key": k, "origin": "الهاتف", "sort": p["updated_at"]})
    # الترتيب: أحدث أولاً (نحوّل النص ISO إلى ثواني للمقارنة مع ثواني الخادم)
    from datetime import datetime, timezone
    def secs(v):
        if v is None: return None
        if isinstance(v, (int, float)): return float(v)
        return datetime.strptime(v, "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=timezone.utc).timestamp()
    out = list(by.values())
    out.sort(key=lambda x: (0 if secs(x["sort"]) is not None else 1,
                            -(secs(x["sort"]) or 0), x["key"]))
    return out

m = merge(SERVER, PHONE)
keys = [x["key"] for x in m]
check(len(m) == len(SERVER) + len(PHONE) and len(set(keys)) == len(keys),
      "كل تجربة تظهر مرة واحدة بمفتاح فريد")
check("server:1" in keys and "phone:1" in keys,
      "معرّف الخادم 1 ومعرّف الهاتف «1» عنصران مستقلان (لا دمج معرّفات)")
check(len(merge(SERVER + SERVER, PHONE + PHONE)) == len(m),
      "تكرار القراءة نفسها (تحميل متداخل) لا يكرر العرض")
check([x["origin"] for x in m if x["key"].startswith("server:")] == ["الخادم"] * len(SERVER)
      and all(x["origin"] == "الهاتف" for x in m if x["key"].startswith("phone:")),
      "شارة المصدر ثابتة لكل عنصر (خادم/هاتف)")
check(merge([], PHONE) and len(merge([], PHONE)) == len(PHONE) and len(merge(SERVER, [])) == len(SERVER),
      "انقطاع أحد المصدرين يُبقي الآخر كاملاً")

# ------------------------------------------------------------ 4) فحوص نصية على مصادر Dart
home = read(LIB / "home_screen.dart")
api = read(LIB / "chat_api.dart")
panel = read(BRAIN / "panel_experience.dart")
check("Future<List<SavedExperience>> listExperiences()" in api
      and "_endpoint('/experiences')" in api and "'GET'" in api.split("listExperiences")[1][:200],
      "ChatApi يقرأ نقطة الخادم الموجودة GET /experiences (قراءة فقط)")
check("PanelExperience.merge(" in home and "_api.listExperiences()" in home
      and "_experienceReader.loadRecent()" in home,
      "قسم التجارب يجمع قراءة الخادم (ChatApi) وقراءة الهاتف (ExperienceReader الحالي)")
check("_serverExperiencesError" in home and "_experiencesError" in home
      and "تعذر تحميل تجارب الخادم" in home and "تعذر تحميل تجارب الهاتف" in home,
      "أخطاء المصدرين منفصلة: فشل الخادم لا يخفي تجارب الهاتف والعكس")
check("_serverExperiences = list" in home and "_serverExperiences = []" in home
      and "_serverExperiences = const" not in home,
      "عند فشل تحديث الخادم تبقى آخر قائمة ناجحة (لا تُمسح)")
check("unawaited(_refreshServerExperiences())" in home and "unawaited(_refreshExperiences())" in home,
      "القراءتان تبدآن معاً بلا انتظار إحداهما الأخرى (الهاتف لا ينتظر الشبكة)")
srv = home.split("Widget _buildServerExperienceItem")[1].split("Widget _buildExperienceItem")[0]
check("_buildActivityControls" not in srv and "delete" not in srv.lower() and "purge" not in srv.lower(),
      "تجارب الخادم بلا أزرار تعطيل أو حذف (سياسة التعطيل والحذف كما هي)")
check("_buildServerDisableControl" in srv and "لا يدعم الخادم التعطيل" not in srv and "غير مسجَّل في تجارب الخادم" in srv,
      "زر تعطيل الخادم (B127B1) عبر المنسّق، ومصدر التعلم غير المسجَّل لا يُخمَّن")
phone_item = home.split("Widget _buildExperienceItem")[1].split("Widget _buildExperiencesBody")[0]
check("BrainDisableKind.experience" in phone_item and "_experienceSourceLabel(e.source)" in phone_item
      and "مكان التخزين" in phone_item,
      "تجارب الهاتف تحتفظ بأزرار التعطيل/الحذف ومصدر التعلم وتعرض مكان التخزين")
check("localId" in panel and "serverId" in panel and "'server:$serverId'" in panel
      and "'phone:$localId'" in panel and "ExperienceSource? get learningSource" in panel,
      "النموذج العارض يفصل المعرّفين ويحتفظ بمصدر التعلم الأصلي")
check(not any(w in panel for w in ("INSERT", "UPDATE", "DELETE", "CREATE TABLE", "sqlite")),
      "النموذج العارض لا يكتب ولا ينشئ جداول")
check(not (BRAIN / "panel_experience_repository.dart").exists()
      and "class PanelExperienceRepository" not in panel,
      "لا مستودع ولا قاعدة جديدة")

print()
print(f"{len([1 for _ in fails])} FAIL" if fails else "كل الفحوص نجحت")
sys.exit(1 if fails else 0)
