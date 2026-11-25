#!/usr/bin/env python3
"""فحص C5 — استقلال المحادثة المحلية عن الإنترنت والخادم.

لا يُترجم Dart ولا يُشغَّل (لا SDK هنا). يجمع شيئين:
 1) فحوص نصية على مصدر Dart (المعرّف المحلي، حفظ الرسالة المعلّقة، عدم تعطيل المحادثة).
 2) تجربة فعلية على الخادم الحقيقي (MemoryStore.import_data + SQLite): هل يقبل
    معرّفاً محلياً ورسالة معلّقة؟ وهل تبقى المحادثات القديمة كما هي؟
التحقق الكامل على جهاز فيه Flutter:
  cd android_app && flutter analyze lib/chat_api.dart lib/local_backup.dart \
      lib/local_conversation_ids.dart lib/home_screen.dart
  flutter test test/local_conversation_independence_test.dart
"""
import re, sys, tempfile, random
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
src = lambda p: p.read_text(encoding="utf-8")
code = lambda t: "\n".join(l for l in t.splitlines() if not l.strip().startswith("//"))

IDS = src(LIB / "local_conversation_ids.dart")
API = src(LIB / "chat_api.dart")
BACKUP = src(LIB / "local_backup.dart")
HOME = src(LIB / "home_screen.dart")
HC = code(HOME)
fails, n = [], 0


def check(ok, msg):
    global n
    if ok:
        n += 1; print("PASS", msg)
    else:
        fails.append(msg); print("FAIL", msg)


# ---------------- 1) نصية
check("static const String prefix = 'loc-'" in IDS and "for (var i = 0; i < 32; i++)" in IDS,
      "المعرّف المحلي loc- + 32 خانة")
check("import 'dart:io'" not in IDS and "http" not in code(IDS), "توليد المعرّف بلا شبكة")
check("Future<String> _newConversationId() async" in HC
      and "LocalConversationId.generate()" in HC, "الإنشاء يعود إلى معرّف محلي")
check(".timeout(const Duration(seconds: 6))" in HC, "محاولة الخادم للإنشاء بمهلة قصيرة")
check("final created = await _api.createConversation();\n        conversationId = created.id;\n\n        if (conversationId.isEmpty)" not in HC,
      "لم يعد إنشاء المحادثة يعتمد على الخادم وحده")
check("ChatApi.isServerUnreachable(e)" in HC and "_keepMessageLocally(" in HC,
      "فشل الخادم يحفظ الرسالة محلياً")
check("static bool isServerUnreachable" in API and "error.offline" in API and "code >= 500" in API,
      "تصنيف عدم توفر الخادم (انقطاع/مهلة/5xx)")
check("!m.isError && !m.isPending" in API, "المعلّق لا يدخل سجل الإرسال")
check("Future<bool> recordPending(" in BACKUP and "recordPendingMessage(" in BACKUP\
      and "_setState(message, PendingSyncState.pending)" in BACKUP,
      "LocalBackup يحفظ الرسالة المعلّقة")
check("static void _keepPending(" in BACKUP and "_keepPending(conv, pending, confirmed)" in BACKUP,
      "pull لا تُضيّع المعلّق")
check("_withoutPendingFlags(j.conv)" in BACKUP and "_endSync(sent, delivered: true)" in BACKUP
      and "_withoutPendingFlags(conv)" in BACKUP, "الرفع بلا علامة، ثم تنظيفها بعد الوصول")
check("_backup.hasPending(id)" in HC and "_backup.details(id) : null" in HC,
      "فتح محادثة فيها معلّق يقرأ من الهاتف")
check("if (message.isPending)" in HC, "علامة «محفوظة على الهاتف» في الواجهة")
# ما لم يُمسّ
for kept in ["restoreMissing", "restoreConversation", "mergeWithServer", "recordTurn",
             "removeDeletedItem", "pruneDeleted", "_withoutDeleted"]:
    check(kept in BACKUP, f"باقٍ دون حذف: {kept}")
check("DenyAllBrainContextSharing()" in HOME, "منع مشاركة سياق العقل باقٍ")
check("conversationId: conversationId,\n          localContext: brain.wire" in HOME,
      "مسار الإرسال الأصلي باقٍ")
check("isConversationMissing(e)" in HC and "_backup.restoreConversation(" in HC,
      "استرداد المحادثة المفقودة من الخادم باقٍ")
check("_learnLocally(conversationId, previous.length, text, reply)" in HC,
      "التعلم المحلي يعمل بعد كل رد ناجح")
# لا نموذج توليدي محلي
allsrc = (IDS + BACKUP).lower()
for banned in ["tflite", "llama", "onnx", "mediapipe", "gguf", "tensorflow", "generative"]:
    check(banned not in allsrc,
          f"لا نموذج توليدي محلي ({banned})")

# ---------------- 2) الخادم الحقيقي
sys.path.insert(0, str(ROOT / "backend"))
try:
    from app.agent.memory import MemoryStore
except Exception as e:  # pragma: no cover
    check(False, f"تعذّر استيراد الخادم: {e}")
    MemoryStore = None

LOCAL_RE = re.compile(r"^loc-[0-9a-f]{32}$")
SERVER_RE = re.compile(r"^[A-Za-z0-9_-]{1,64}$")  # نفس تعبير import_data

def gen(rng=random.SystemRandom()):
    return "loc-" + "".join(format(rng.randrange(16), "x") for _ in range(32))

ids = {gen() for _ in range(500)}
check(len(ids) == 500 and all(LOCAL_RE.match(i) and SERVER_RE.match(i) for i in ids),
      "500 معرّفاً محلياً: فريدة ويقبلها تعبير الخادم")
check(not SERVER_RE.match("x" * 65) and not SERVER_RE.match("a b"), "غير الصالح مرفوض")

if MemoryStore:
    with tempfile.TemporaryDirectory() as d:
        s = MemoryStore(Path(d) / "c5.db")
        # محادثة قديمة على الخادم (مسبقاً)
        old = s.create_conversation("default")
        s.add_conversation_message("default", old["id"], "user", "سؤال قديم")
        s.add_conversation_message("default", old["id"], "assistant", "جواب قديم")

        # محادثة محلية: رسالتان معلّقتان بلا ردّ، كما يحفظها الهاتف دون إنترنت
        lid = gen()
        payload = {"conversations": [{
            "id": lid, "title": "رسالة بلا إنترنت", "created": 1000.0, "updated": 1002.0,
            "messages": [
                {"role": "user", "content": "رسالة بلا إنترنت", "created": 1000.0},
                {"role": "user", "content": "رسالة ثانية", "created": 1002.0},
            ]}]}
        out = s.import_data("default", payload)
        check(out["conversations"] == 1 and out["messages"] == 2,
              "الخادم يقبل المحادثة المحلية بمعرّفها ورسالتيها")
        got = s.get_conversation("default", lid)
        check(got is not None and got["id"] == lid and got["title"] == "رسالة بلا إنترنت",
              "المعرّف المحلي هو نفسه معرّف الخادم (لا تحويل)")
        msgs = s.list_conversation_messages("default", lid)
        check([m["content"] for m in msgs] == ["رسالة بلا إنترنت", "رسالة ثانية"]
              and all(m["role"] == "user" for m in msgs), "الرسائل محفوظة بترتيبها")

        # الرفع مرة ثانية لا يكرر
        out2 = s.import_data("default", payload)
        check(out2["conversations"] == 0, "إعادة الرفع لا تكرّر المحادثة")

        # بعد وصولها، يكمل الإرسال العادي على الخادم دون خطأ «غير موجودة»
        s.add_conversation_message("default", lid, "user", "الآن عاد الاتصال")
        s.add_conversation_message("default", lid, "assistant", "ردّ")
        msgs = s.list_conversation_messages("default", lid)
        check(len(msgs) == 4 and msgs[-1]["role"] == "assistant",
              "المحادثة تستمر على الخادم بعد الرفع")

        # ما كان قديماً بقي
        keep = s.list_conversation_messages("default", old["id"])
        check(len(keep) == 2 and keep[0]["content"] == "سؤال قديم",
              "المحادثة القديمة لم تُمسّ")
        # مفتاح إضافي (pending) لا يكسر الاستيراد لو وصل
        lid2 = gen()
        out3 = s.import_data("default", {"conversations": [{
            "id": lid2, "title": "t", "messages": [
                {"role": "user", "content": "س", "pending": True}]}]})
        check(out3["conversations"] == 1, "حقل pending الزائد لا يكسر الاستيراد")
        # معرّف غير صالح يُتخطّى بأمان
        bad = s.import_data("default", {"conversations": [{
            "id": "loc/../x", "messages": [{"role": "user", "content": "x"}]}]})
        check(bad["conversations"] == 0, "معرّف غير صالح يُتخطّى")

print(f"\n{n} PASS, {len(fails)} FAIL")
sys.exit(1 if fails else 0)
