#!/usr/bin/env python3
"""فحص مكتبة الأساليب (C3) بـ SQLite حقيقي + فحوص بنيوية + اختبارات المنطق.

ما يفحصه وما لا يفحصه (بصراحة):
  * مخطط قاعدة العقل لم يتغير (الإصدار 2، لا جدول ولا ترحيلة جديدة).
  * صفوف المعرفة (`method_section`) والتجارب (`method_exam`) كما تكتبها
    `method_library.dart` تقبلها قيود المخطط الحقيقية، وتُحدَّد بوصم
    `metadata.methodLibrary.methodId` فقط، والحذف بالوصم لا يمس صفاً مستقلاً.
    (تحليل منقول إلى Python؛ كود Dart نفسه لم يُنفَّذ: لا SDK هنا.)
  * عناوين /methods/* في chat_api.dart موجودة في backend/main.py.
  * لا `type: ignore` ولا استيراد ناقص في الملفات الجديدة (فحص نصي).
  * يشغّل اختبارات منطق method_library.py (بلا شبكة) عبر مشغّل بسيط إن غاب pytest.
الاستخدام: python tools/check_method_library.py
"""
import inspect, json, re, sqlite3, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
fails, passed = [], 0

def check(cond, msg):
    global passed
    print(("PASS " if cond else "FAIL ") + msg)
    if cond: passed += 1
    else: fails.append(msg)

# ---- المخطط الحقيقي
mig = (LIB / "brain/brain_migrations.dart").read_text(encoding="utf-8")
versions = [int(v) for v in re.findall(r"version:\s*(\d+),", mig)]
check(versions == [1, 2], f"مخطط العقل بلا ترحيلة جديدة: {versions}")
stmts = re.findall(r"r'''(.*?)'''", mig, re.S)
db = sqlite3.connect(":memory:")
db.execute("PRAGMA foreign_keys=ON")
for s in stmts:
    db.execute(s)

def kn(i, title, content, meta, typ="note", src="user"):
    db.execute("INSERT INTO knowledge (id,title,content,type,source,status,metadata)"
               " VALUES (?,?,?,?,?, 'active', ?)", (i, title, content, typ, src, json.dumps(meta)))

stamp = lambda m: {"methodLibrary": {"methodId": m, "section": "steps"}}
kn("k1", "K-means — آلية العمل", "1) ...", stamp("m1"), "method_section", "import")
kn("k2", "K-means — التعريف", "...", stamp("m1"), "method_section", "import")
kn("k3", "CNN — التعريف", "...", stamp("m2"), "method_section", "import")
kn("k4", "معرفة مستقلة", "نص", {}, "note", "user")
kn("k5", "معرفة تشبه الأسلوب", "نص", {"origin": "x"}, "note", "extracted")
check(db.execute("SELECT COUNT(*) FROM knowledge").fetchone()[0] == 5, "قيود knowledge تقبل صفوف الأساليب (source=import)")

db.execute("""INSERT INTO experiences (id,title,content,outcome,type,source,status,metadata)
 VALUES ('e1','امتحان K-means — دكتوراه','العلامة','55.0%','method_exam','system','proposed',?)""",
 (json.dumps({"methodLibrary": {"methodId": "m1"}, "learning": {"outcome": "partial", "steps": [], "completed": True}}),))
db.execute("""INSERT INTO experiences (id,title,content,type,source,status,metadata)
 VALUES ('e2','تجربة مستقلة','x','lesson','user','proposed','{}')""")
for st in ("verified", "proposed", "failed"):
    db.execute("""INSERT INTO experiences (id,title,content,type,source,status) VALUES (?,?,?,?,?,?)""",
               ("s_" + st, "t", "c", "method_exam", "system", st))
db.execute("DELETE FROM experiences WHERE id LIKE 's\\_%' ESCAPE '\\'")
check(True, "قيود experiences تقبل type=method_exam وحالاته الثلاث")

# الحذف بالوصم فقط (كما في _itemIdsOf / _examExperienceIdsOf)
def ids_of(table, typ, mid):
    out = []
    for i, meta in db.execute(f"SELECT id, metadata FROM {table} WHERE type=?", (typ,)):
        m = json.loads(meta).get("methodLibrary")
        if isinstance(m, dict) and m.get("methodId") == mid:
            out.append(i)
    return sorted(out)
check(ids_of("knowledge", "method_section", "m1") == ["k1", "k2"], "تحديد معارف الأسلوب بالوصم فقط")
for i in ids_of("knowledge", "method_section", "m1"):
    db.execute("DELETE FROM knowledge WHERE id=?", (i,))
for i in ids_of("experiences", "method_exam", "m1"):
    db.execute("DELETE FROM experiences WHERE id=?", (i,))
left = sorted(r[0] for r in db.execute("SELECT id FROM knowledge"))
check(left == ["k3", "k4", "k5"], f"الحذف لا يمس معرفة أسلوب آخر ولا المستقلة: {left}")
check([r[0] for r in db.execute("SELECT id FROM experiences")] == ["e2"], "الحذف لا يمس تجربة مستقلة")
# حدود الطول التي يفرضها المستودع
src = (LIB / "brain/method_library.dart").read_text(encoding="utf-8")
check("_clipRunes(body, 3900)" in src and "120)" in src, "قصّ العنوان (120) والمحتوى (≤4000) قبل الحفظ")

# ---- بنيوي
api = (LIB / "chat_api.dart").read_text(encoding="utf-8")
main = (ROOT / "backend/main.py").read_text(encoding="utf-8")
for ep in re.findall(r"_endpoint\('(/methods/\w+)'\)", api):
    check(f'"{ep}"' in main, f"النقطة {ep} موجودة في main.py")
check(len(re.findall(r"_endpoint\('/methods/", api)) == 4, "أربع نقاط في التطبيق")

new_files = [LIB / "brain/method_library.dart", LIB / "method_library_screen.dart",
             ROOT / "backend/app/agent/method_library.py"]
for f in new_files:
    t = f.read_text(encoding="utf-8")
    check("type: ignore" not in t and "// ignore" not in t, f"{f.name}: لا type-ignore ولا ignore")
    if f.suffix == ".dart":
        for imp in re.findall(r"^import '(?!dart:|package:)([^']+)';", t, re.M):
            check((f.parent / imp).resolve().exists(), f"{f.name}: الاستيراد {imp} موجود")
home = (LIB / "home_screen.dart").read_text(encoding="utf-8")
check("MethodLibraryScreen(library: _methodLibrary)" in home and "مكتبة الأساليب" in home,
      "زر المكتبة موصول بالشاشة الرئيسية")
check("_deletionService.request" in home.split("late final MethodLibrary")[1][:600],
      "حذف المكتبة يمر بخدمة الحذف الموحّدة")
screens = (LIB / "method_library_screen.dart").read_text(encoding="utf-8")
for call in ("addName(", "research(", "explain(", "deepen(", "newExam(", "gradeExam(",
             "deleteMethod(", "deletionPreview(", "syncWhenOnline("):
    check(call in screens, f"الواجهة تستدعي المحرك: {call}")

# ---- منطق الخادم (بلا شبكة)
sys.path.insert(0, str(ROOT / "backend")); sys.path.insert(0, str(ROOT / "backend/tests"))
try:
    import pytest  # noqa: F401
except ImportError:
    import contextlib, types
    shim = types.ModuleType("pytest")
    class _I: value = None
    @contextlib.contextmanager
    def raises(exc):
        i = _I()
        try: yield i
        except exc as e: i.value = e
        else: raise AssertionError("DID NOT RAISE")
    shim.raises = raises; shim.fixture = lambda *a, **k: (lambda f: f)
    sys.modules["pytest"] = shim
import test_method_library as t
import test_method_recognition as t2   # S01: محرك التعرف
n = 0
for mod in (t, t2):
    for name, fn in inspect.getmembers(mod, inspect.isfunction):
        if name.startswith("test_") and not inspect.signature(fn).parameters \
                and fn.__module__ == mod.__name__:
            try: fn(); n += 1
            except Exception as e: check(False, f"{mod.__name__}.{name}: {e!r}")
check(n >= 45, f"اختبارات منطق الخادم نجحت: {n}")

print(f"\n{passed} PASS, {len(fails)} FAIL")
sys.exit(1 if fails else 0)
