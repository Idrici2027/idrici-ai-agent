#!/usr/bin/env python3
"""فحص C4 — استقلال التعلم المحلي عن الإنترنت.

لا يُترجم Dart ولا يُشغَّله (لا SDK هنا). فحوص نصية على المصدر + إعادة تمثيل
منطق السجل والمطابقة بالتسلسل نفسه. التحقق الكامل على جهاز فيه Flutter:
  cd android_app && flutter analyze lib/brain lib/home_screen.dart
  flutter test test/brain/local_learning_independence_test.dart \
               test/brain/conversation_learning_test.dart
"""
import re, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
src = lambda p: p.read_text(encoding="utf-8")
code = lambda t: "\n".join(l for l in t.splitlines() if not l.strip().startswith("//"))

COORD = src(LIB / "brain/conversation_learning.dart")
CC = code(COORD)
STATE = src(LIB / "brain/local_learning_state.dart")
SC = code(STATE)
HOME = src(LIB / "home_screen.dart")
fails, n = [], 0


def check(ok, msg):
    global n
    if ok:
        n += 1; print("PASS", msg)
    else:
        fails.append(msg); print("FAIL", msg)


# --- الإعداد محلي
check("isAutoLearnEnabled: _localLearning.readAutoLearn" in HOME,
      "المنسّق يقرأ الإعداد من الملف المحلي")
check("getLearningSettings" not in CC and "ChatApi" not in CC and "http" not in CC,
      "المنسّق لا يستورد ولا يستدعي الخادم لقراءة إعداده")
check("dart:io" in STATE and "path_provider" in STATE and "http" not in SC.replace("path_provider", ""),
      "حالة التعلم ملف محلي بلا شبكة")
check("doc['autoLearn'] != false" in SC or "['autoLearn'] != false" in SC,
      "غياب الإعداد = مفعّل")
check("seedAutoLearnIfAbsent" in HOME and "containsKey('autoLearn')" in SC,
      "الزرع من الخادم لا يكتب فوق اختيار المستخدم")
check(HOME.index("writeAutoLearn(enabled)") < HOME.index("_api.setAutoLearn(enabled)"),
      "الحفظ المحلي قبل محاولة الخادم")
# --- فشل الخادم لا يمنع
check("serverUnreadable" not in COORD, "لا تخطي بسبب تعذّر الخادم")
check(".timeout(serverReadTimeout)" in CC, "قراءة الخادم بمهلة")
check(re.search(r"Future<ServerLearningSnapshot\?> _readSnapshot\(\) async \{\s*try", CC) is not None
      and "return null;" in CC, "تعذّر الخادم يعيد null ولا يرمي")
check("server != null && _isOnServer(item, server)" in CC, "لا مقارنة بلا لقطة")
# --- الخصوصية: لا إرسال من المنسّق
for banned in [r"\.post\(", r"\.put\(", r"\.patch\(", r"upload", r"\.restore\(", r"sendBrain", r"\b_api\b"]:
    check(not re.search(banned, CC) and not re.search(banned, SC),
          f"لا إرسال إلى الخادم ({banned})")
check("DenyAllBrainContextSharing()" in HOME, "منع مشاركة سياق العقل بلا موافقة باقٍ")
check("content" not in re.findall(r"'(\w+)':", STATE).__str__(),
      "السجل لا يحمل حقل محتوى")
# --- لا نظام موازٍ
for needed in ["MemoryRepository(", "KnowledgeRepository(", "ExperienceRepository(",
               "SkillRepository(", "ExtractionPersister(", "ExperienceLearningEngine("]:
    check(needed in CC, f"يعيد استخدام الموجود: {needed}")
check("CREATE TABLE" not in STATE and "CREATE TABLE" not in COORD,
      "لا جدول ولا ترحيلة جديدة")


# --- محاكاة السجل والمطابقة
def similar(a, b):
    ta, tb = set(a.lower().split()), set(b.lower().split())
    return bool(ta and tb) and len(ta & tb) / min(len(ta), len(tb)) >= 0.6


class Ledger:
    def __init__(s): s.pending, s.overlaps = {}, {}
    def add(s, items):
        for k in items: s.pending.setdefault(k, 1)
    def resolve(s, checked, over):
        for k in checked: s.pending.pop(k, None)
        for k in over: s.overlaps.setdefault(k, 1)


def turn(rows, ledger, items, server):
    if server is not None:  # مطابقة المعلّق أولاً
        texts, chk, ov = dict(rows), set(ledger.pending), []
        for k in list(ledger.pending):
            if k in texts and any(similar(t, texts[k]) for t in server):
                ov.append(k)
        ledger.resolve(chk, ov)
    new = []
    for k, t in items:
        if server is not None and any(similar(x, t) for x in server): continue
        if any(similar(v, t) for v in rows.values()): continue  # لا تكرار محلي
        rows[k] = t; new.append(k)
    if server is None: ledger.add(new)
    return new

rows, led = {}, Ledger()
items = [("memory:1", "I prefer dark mode for all my apps")]
check(len(turn(rows, led, items, None)) == 1 and "memory:1" in led.pending,
      "منقطع: يُحفظ ويُسجَّل بانتظار المطابقة")
check(turn(rows, led, [("memory:2", "I prefer dark mode for all my apps")], None) == [],
      "إعادة المصدر منقطعاً لا تكرّر")
turn(rows, led, [], ["I prefer dark mode for all my apps"])
check(not led.pending and "memory:1" in led.overlaps and "memory:1" in rows,
      "بعد العودة: يُسجَّل التطابق ولا يُحذف الصف")
rows2, led2 = {}, Ledger()
turn(rows2, led2, items, None)
turn(rows2, led2, [], ["شيء آخر تماما"])
check(not led2.pending and not led2.overlaps, "بلا تطابق: يُفرَّغ الانتظار فقط")

print(f"\n{n} OK, {len(fails)} FAIL")
sys.exit(1 if fails else 0)
