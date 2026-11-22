#!/usr/bin/env python3
"""تحقق B129A: أساس النسخ الاحتياطي الموحد للعقل (جمع فقط، بلا استعادة).

ما يفحصه وما لا يفحصه:
  * الخادم: يشغّل `backend/tests/test_brain_backup_index.py` فعلياً على SQLite
    حقيقي (الهوية والمعرّف الأصلي، مراجع الإصدارات بلا نص، علامات الحذف بلا
    محتوى ولا تسريب بين المالكين، الفشل الصريح، القراءة فقط)، ويفحص بـ`ast`
    أن وحدة الفهرس لا تكتب في أي جدول ولا تنشئ جدولاً، وأن `export_data`
    تحمل `brain_index` مع إبقاء المفاتيح القديمة.
  * الهاتف: فحوص نصية على `brain_backup_foundation.dart`: لا قاعدة ولا جدول
    ولا ترحيلة ولا ملف ولا شبكة، لا استدعاء كتابة على المستودعات، علامات
    الحذف تُقرأ أولاً وتُستبعد بها العناصر، لا عناصر `?x` (تتطلب Dart 3.8
    والمشروع 3.4)، وتوازن الأقواس كفحص صياغة أولي.
  * لا ينفّذ Dart (لا SDK هنا). التحقق الكامل: flutter analyze && flutter test.

الاستخدام: python tools/check_brain_backup_foundation.py
"""
import ast, re, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BACKEND = ROOT / "backend"
DART = ROOT / "android_app/lib/brain/brain_backup_foundation.dart"
DART_TEST = ROOT / "android_app/test/brain/brain_backup_foundation_test.dart"
INDEX_PY = BACKEND / "app/agent/brain_backup_index.py"
MEMORY_PY = BACKEND / "app/agent/memory.py"

fails = []


def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond:
        fails.append(msg)


def read(p):
    return Path(p).read_text(encoding="utf-8")


def strip_dart(src):
    """يزيل التعليقات والنصوص كي لا تُحسب أقواسها."""
    src = re.sub(r"/\*.*?\*/", "", src, flags=re.S)
    src = re.sub(r"//[^\n]*", "", src)
    src = re.sub(r"'''.*?'''", "''", src, flags=re.S)
    src = re.sub(r"'(?:\\.|[^'\\\n])*'", "''", src)
    src = re.sub(r'"(?:\\.|[^"\\\n])*"', '""', src)
    return src


# ------------------------------------------------------------ الخادم
r = subprocess.run(
    [sys.executable, "-m", "unittest", "tests.test_brain_backup_index"],
    cwd=BACKEND, capture_output=True, text=True,
)
out = r.stdout + r.stderr
check(r.returncode == 0 and "OK" in out.splitlines()[-1],
      "اختبارات فهرس الخادم الفعلية ناجحة")

idx_src = read(INDEX_PY)
tree = ast.parse(idx_src)
sql_literals = [
    n.value for n in ast.walk(tree)
    if isinstance(n, ast.Constant) and isinstance(n.value, str)
]
joined = " ".join(sql_literals).upper()
for verb in ("INSERT ", "UPDATE ", "DELETE ", "CREATE ", "DROP ", "ALTER "):
    check(verb not in joined, f"وحدة الفهرس لا تحتوي أمر {verb.strip()}")
check("commit" not in idx_src and "executemany" not in idx_src,
      "وحدة الفهرس لا تفتح معاملة كتابة")

mem_src = read(MEMORY_PY)
check("brain_backup_index.safe_build(conn, owner_id)" in mem_src,
      "export_data تبني الفهرس عبر safe_build")
check('"brain_index": brain_index' in mem_src,
      "export_data تعيد brain_index")
# B130: القائمة صارت متغيّراً `skills` يُلحَق به نص الإصدارات قبل الإرجاع.
for key in ('"conversations": conversations', '"memories": self.list()',
            '"experiences": self.list_experiences(owner_id, limit=500)',
            'skills = self.list_skills(owner_id, limit=200)',
            '"skills": skills',
            '"server_time": time.time()'):
    check(key in mem_src, f"مفتاح النسخة القديم باقٍ: {key.split(':')[0]}")

# ------------------------------------------------------------ الهاتف
dart = read(DART)
code = strip_dart(dart)

for bad, why in (
    ("CREATE TABLE", "لا جدول جديد"),
    ("ALTER TABLE", "لا ترحيلة"),
    ("INSERT INTO", "لا كتابة SQL"),
    ("dart:io", "لا ملفات جديدة"),
    ("package:http", "لا شبكة"),
    ("Directory(", "لا مجلدات"),
    ("File(", "لا ملف تخزين جديد"),
):
    check(bad not in dart, f"foundation.dart: {why} ({bad})")

for verb in (".create(", ".update(", ".delete(", ".archive(",
             ".linkKnowledge(", ".linkExperience(", ".linkToServer(",
             ".unlinkKnowledge(", ".unlinkExperience(", ".unlink(",
             ".writeAll(", ".register(", ".purge("):
    check(verb not in code, f"foundation.dart: لا استدعاء كتابة {verb}")

check(code.index("_tombstones.readAll()") < code.index("_storage.initialize()"),
      "علامات الحذف تُقرأ قبل قاعدة العقل (لا لقطة بدونها)")
check("BrainIdentityResolver.resolve(" in code,
      "الهوية تُحلّ عبر المحلِّل الموجود لا بمنطق موازٍ")
check("_TombstoneCover" in code and "excluded.add(" in code,
      "العناصر المغطاة بعلامة حذف تُستبعد وتُسجَّل")
for reason in ("tombstone:phone", "tombstone:server", "pairedCopy", "sharedId"):
    check(reason in dart, f"سبب استبعاد موجود: {reason}")
check("t.toJson()" in code and "...server.tombstones" in code,
      "علامات الهاتف والخادم تُحمل كلها دون قصّ")
check("kBrainBackupFoundationFormat" in dart and "formatVersion" in dart,
      "اللقطة تحمل اسم الصيغة وإصدارها")
check("isComplete" in code and "unavailable" in dart and "partial" in dart,
      "لا ادّعاء اكتمال عند غياب الخادم أو نقصه")
check("versionKind" in code and "'template'" in dart and "'history'" in dart,
      "مرجع الإصدار يميّز قالب الهاتف عن سجل الخادم")
for kind in ("memory", "knowledge", "experience", "skill"):
    check(f"BrainDisableKind.{kind}" in code, f"النوع مشمول: {kind}")
for rel in ("knowledge_memory", "skill_knowledge", "skill_experience",
            "skill_version_experience"):
    check(rel in dart, f"علاقة مشمولة: {rel}")

check(not re.search(r"[(\[,{]\s*\?\s*[A-Za-z_]", code),
      "لا عناصر ?x (تتطلب Dart 3.8)")
for open_c, close_c in ("()", "[]", "{}"):
    check(code.count(open_c) == code.count(close_c),
          f"توازن الأقواس {open_c}{close_c} في foundation.dart")

tcode = strip_dart(read(DART_TEST))
for open_c, close_c in ("()", "[]", "{}"):
    check(tcode.count(open_c) == tcode.count(close_c),
          f"توازن الأقواس {open_c}{close_c} في اختبار Dart")
check(read(DART_TEST).count("test('") >= 12, "اختبار Dart يغطي 12 حالة فأكثر")

# ------------------------------------------------------------ تطابق التنسيقين
check("'idrici-brain-index'" in dart and "idrici-brain-index" in idx_src,
      "اسم تنسيق فهرس الخادم متطابق بين Python وDart")
check("kServerBrainIndexVersion = 1" in dart and "FORMAT_VERSION = 1" in idx_src,
      "إصدار تنسيق فهرس الخادم متطابق بين Python وDart")

print()
print("ALL OK" if not fails else f"{len(fails)} FAIL")
sys.exit(1 if fails else 0)
