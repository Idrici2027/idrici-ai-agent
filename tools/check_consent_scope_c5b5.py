#!/usr/bin/env python3
"""فحص C5B5 — نطاق الموافقة: المحادثات منفصلة عن الذكريات والتجارب والمهارات.

يقتصر على مسارات الموافقة والرفض والإرسال (لا يُشغّل اختبارات الخادم الكاملة).
بلا Dart SDK (غير متوفر هنا)، ثلاثة أقسام:
 1) فحوص نصية على شيفرة Dart (البوابتان، الملفات، ترتيب الفحص، الواجهة).
 2) نسخة بايثون من منطق `LocalBackup.restoreMissing` الجديد فوق
    `MemoryStore.import_data` الحقيقي: كل توليفة موافقة، ورفض بلا فقد، وسحب
    الموافقة قبل الإرسال. التمثيل نسخة بايثون من منطق Dart لا Dart نفسه.
 3) مقارنة الملفات بأرشيف C5B4 الأصلي إن مُرّر مساره (`C5B4_ORIGINAL=/path`).
"""
import hashlib, os, re, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
os.environ["IDRICI_DB_PATH"] = str(Path(tempfile.mkdtemp()) / "c5b5.db")
from app.agent.memory import MemoryStore  # noqa: E402

fails, n = [], 0


def check(ok, msg):
    global n
    if ok:
        n += 1; print("PASS", msg)
    else:
        fails.append(msg); print("FAIL", msg)


def src(p):
    return (ROOT / p).read_text(encoding="utf-8")


def body(text, a, b=None):
    i = text.index(a)
    return text[i:text.index(b, i)] if b else text[i:]


LIB = "android_app/lib/"
BK, HS, CO = src(LIB + "local_backup.dart"), src(LIB + "home_screen.dart"), src(LIB + "sync_consent.dart")
TEST = ROOT / "android_app/test/consent_scope_c5b5_test.dart"

# ======================================================================= 1) نصية
check("static const String brainFileName = 'idrici_brain_items_consent.json'" in CO, "ملف موافقة العقل الخاص موجود")
names = re.findall(r"= '(idrici_[a-z_]+\.json)'", CO)
check(len(names) == len(set(names)) == 3, f"ثلاثة ملفات موافقة مختلفة: {names}")
check("Future<bool> Function()? brainUploadConsent" in BK and "final Future<bool> Function()? _brainUploadConsent;" in BK,
      "LocalBackup: بوابة brainUploadConsent اختيارية")
check("uploadConsent: _syncConsent.isGranted" in HS and "brainUploadConsent: _brainItemsConsent.isGranted" in HS,
      "الواجهة تبني LocalBackup بالبوابتين من ملفين مختلفين")
check("SyncConsentStore(fileName: SyncConsentStore.brainFileName)" in HS
      or "SyncConsentStore(fileName: SyncConsentStore.brainFileName)" in re.sub(r"\s+", " ", HS)
      or re.search(r"SyncConsentStore\(\s*fileName: SyncConsentStore\.brainFileName\)", HS), "متجر موافقة العقل بملفه")
ag = body(BK, "static Future<bool> _askGate(", "/// Gives the server")
check("if (gate == null) return false;" in ag and "return false;" in ag.split("catch")[1], "البوابات تفشل مغلقة (غياب أو رمي = لا)")

rm = body(BK, "Future<RestoreReport> restoreMissing(", "/// يرفع المحادثات والرسائل المعلّقة فقط")
check(rm.index("_mayUpload()") < rm.index("_uploadConversations(") and rm.index("_mayUploadBrain()") < rm.index("_uploadBrainItems("),
      "كل رفع بعد بوابته")
check("if (!mayConversations && !mayBrain)" in rm and rm.index("return const RestoreReport(") < rm.index("pruneDeleted()"),
      "بلا أي موافقة: عودة قبل أي عمل وقبل أي شبكة")
check("if (mayConversations) {" in rm and "if (mayBrain) {" in rm, "كل جزء مشروط بموافقته وحدها")
uc = body(BK, "Future<(int, int)> _uploadConversations(", "/// C5B5: يرفع الذكريات")
check("api.restore({'conversations': payload})" in uc and "'memories'" not in uc and "'skills'" not in uc and "'experiences'" not in uc
      and "api.backup(" not in uc, "رفع المحادثات لا يحمل أي عنصر عقل ولا يقرأ العقل")
ub = body(BK, "Future<(int, int, int)?> _uploadBrainItems(", "/// Re-creates one conversation")
check("'conversations'" not in ub and "api.listConversations" not in ub and "_conversations" not in ub,
      "رفع العقل لا يحمل محادثات ولا يمسّها")
check(ub.index("_withoutDeleted(") < ub.index("_mayUploadBrain()") < ub.index("api.restore("),
      "الحذف يُفلتَر ثم تُفحص الموافقة من جديد ثم الإرسال")
check("if (!sendMemories && !sendExperiences && !sendSkills) return (0, 0, 0);" in ub, "لا طلب فارغ")
rc = body(BK, "Future<bool> restoreConversation(", "\n}\n")
check("_mayUpload()" in rc and "_mayUploadBrain" not in rc, "restoreConversation تتبع موافقة المحادثات وحدها")
check("hasUploadableConversations" in HS and "hasUploadableBrainItems" in HS and "_backup.hasUploadableData" not in HS,
      "أسئلة الموافقة تُقرَّر كلٌّ بحسب نوع بياناتها")
rc2 = body(HS, "Future<bool> _resolveSyncConsent()", "/// C5B5: هل يجوز إرسال الذكريات")
check("hasUploadableConversations" in rc2 and "hasUploadableBrainItems" not in rc2, "سؤال المحادثات لا يُطرح بسبب ذكريات")
rb = body(HS, "Future<bool> _resolveBrainItemsConsent()", "/// مفتاح قائمة المحادثات: تغيير قرار إرسال الذكريات")
check("hasUploadableBrainItems" in rb and "hasUploadableConversations" not in rb and "_brainItemsConsent.write(choice)" in rb
      and "_syncConsent." not in rb, "سؤال العقل مستقل ويكتب ملفه وحده")
check("_setBrainItemsConsent" in HS and "_brainItemsConsentState == SyncConsent.granted" in HS, "مفتاح في قائمة المحادثات لموافقة العقل")
rs = body(HS, "Future<SyncOutcome> _runSync(", "Future<bool> _syncDeferredQuestions")
check("conversationsAllowed || brainAllowed" in rs and rs.index("_resolveBrainItemsConsent()") < rs.index("_backup.restoreMissing(_api)"),
      "المزامنة تحسم الموافقتين قبل الرفع")
check(rs.index("_backup.pull(_api)") > rs.index("_backup.restoreMissing(_api)"), "السحب يستمر بعد الرفع كما كان")
def imbalance(t, a, b): return t.count(a) - t.count(b)
check(all(imbalance(t, "{", "}") == 0 and imbalance(t, "[", "]") == 0 for t in (BK, HS, CO, TEST.read_text(encoding="utf-8"))),
      "توازن {} و[] في الملفات المعدّلة")
# عدم توازن () في الأصل (نصوص مثل «1)» في التعليقات): يجب ألا يتغيّر بالتعديل.
check(imbalance(BK, "(", ")") == -2 and imbalance(HS, "(", ")") == -3
      and imbalance(CO, "(", ")") == 0 and imbalance(TEST.read_text(encoding="utf-8"), "(", ")") == 0,
      "توازن () لم يتغيّر عن الأصل (-2 و-3 من تعليقات «1)» القديمة)")
check(TEST.exists() and "الحالة: مكتوبة ولم تُشغَّل" in TEST.read_text(encoding="utf-8")
      and TEST.read_text(encoding="utf-8").count("test('") >= 10, "اختبارات Dart موجودة ومعلَّمة «مكتوبة لم تُشغَّل»")
check("uploadConsent: () async => true, // C5B3" in src("android_app/test/brain/brain_deletion_foundation_test.dart")
      and src("android_app/test/brain/brain_deletion_foundation_test.dart").count("brainUploadConsent: () async => true") == 3,
      "اختبارات رفع العقل القائمة تمنح موافقة العقل صراحةً")

# ============================================ 2) منطق الرفع فوق الخادم الحقيقي
class Offline(Exception):
    pass


class Api:
    def __init__(self, st, owner="u1"):
        self.st, self.owner, self.requests, self.list_calls, self.backup_calls = st, owner, [], 0, 0

    def list_conversations(self):
        self.list_calls += 1
        return {c["id"] for c in self.st.list_conversations(self.owner)}

    def backup(self):
        self.backup_calls += 1
        d = self.st.export_data(self.owner, include_conversations=False)
        return {k: d.get(k) or [] for k in ("memories", "experiences", "skills")}

    def restore(self, data):
        self.requests.append(data)
        return self.st.import_data(self.owner, data)

    def sent_keys(self):
        return {k for r in self.requests for k in r}


class Phone:
    """نسخة بايثون من LocalBackup.restoreMissing بعد C5B5 (بوابتان مستقلتان)."""
    def __init__(self, conv_gate, brain_gate):
        self.conv_gate, self.brain_gate = conv_gate, brain_gate
        self.convs = {"s1": {"id": "s1", "messages": [{"role": "user", "content": "سؤال"}, {"role": "assistant", "content": "جواب"}]}}
        self.items = {"memories": [{"id": 1, "content": "أحب القهوة"}],
                      "experiences": [], "skills": []}
        self.pending_state = "pending"

    @staticmethod
    def ask(g):
        if g is None: return False
        try: return bool(g())
        except Exception: return False

    def restore_missing(self, api):
        may_c, may_b = self.ask(self.conv_gate), self.ask(self.brain_gate)
        if not may_c and not may_b:
            return {"blocked": True, "brain_blocked": True}
        if may_c:
            server = api.list_conversations()
            payload = [c for c in self.convs.values() if c["id"] not in server and c["messages"]]
            if payload:
                api.restore({"conversations": payload})
        brain_blocked = not may_b
        if may_b:
            srv = api.backup()
            send = {k: v for k, v in self.items.items() if v and not srv.get(k)}
            if send:
                if not self.ask(self.brain_gate):
                    brain_blocked = True
                else:
                    api.restore(send)
        return {"blocked": not may_c, "brain_blocked": brain_blocked}


def fresh():
    os.environ["IDRICI_DB_PATH"] = str(Path(tempfile.mkdtemp()) / "c5b5.db")
    return MemoryStore()


YES, NO = (lambda: True), (lambda: False)
def boom(): raise RuntimeError("x")

# 2-أ) المحادثات وحدها
st = fresh(); api = Api(st); ph = Phone(YES, NO); r = ph.restore_missing(api)
check(r == {"blocked": False, "brain_blocked": True} and api.sent_keys() == {"conversations"} and api.backup_calls == 0,
      "موافقة محادثات فقط: لا يخرج إلا المحادثات ولا يُقرأ العقل من الخادم")
check(st.list() == [] and len(st.list_conversations("u1")) == 1, "الخادم الحقيقي: المحادثة وصلت والذكرى لم تصل")
check(ph.items["memories"][0]["content"] == "أحب القهوة", "الذكرى باقية على الهاتف")

# 2-ب) العقل وحده
st = fresh(); api = Api(st); ph = Phone(NO, YES); r = ph.restore_missing(api)
check(r == {"blocked": True, "brain_blocked": False} and api.list_calls == 0 and api.sent_keys() == {"memories"},
      "موافقة عقل فقط: لا يخرج إلا العنصر ولا يُستعلم عن المحادثات")
check(len(st.list()) == 1 and st.list_conversations("u1") == [], "الخادم الحقيقي: الذكرى وصلت والمحادثة لم تصل")
check("s1" in ph.convs and len(ph.convs["s1"]["messages"]) == 2, "المحادثة باقية على الهاتف كاملة")

# 2-ج) رفض/غياب/رمي لكليهما
for label, c, b in (("رفض", NO, NO), ("بلا بوابات", None, None), ("بوابتان ترميان", boom, boom)):
    st = fresh(); api = Api(st); ph = Phone(c, b); r = ph.restore_missing(api)
    check(r == {"blocked": True, "brain_blocked": True} and api.requests == [] and api.list_calls == 0 and api.backup_calls == 0,
          f"{label}: لا طلب شبكة إطلاقاً")
    check(st.list() == [] and st.list_conversations("u1") == [] and ph.items["memories"] and ph.convs["s1"]["messages"],
          f"{label}: الخادم لا يعرف شيئاً والهاتف يحتفظ بكل شيء")

# 2-د) بوابة ترمي وأخرى موافقة: لا تتسرب
st = fresh(); api = Api(st); ph = Phone(YES, boom); ph.restore_missing(api)
check(api.sent_keys() == {"conversations"}, "بوابة عقل ترمي: المحادثات وحدها")
st = fresh(); api = Api(st); ph = Phone(boom, YES); ph.restore_missing(api)
check(api.sent_keys() == {"memories"}, "بوابة محادثات ترمي: العقل وحده")

# 2-هـ) موافقتان: يخرج الاثنان
st = fresh(); api = Api(st); ph = Phone(YES, YES); ph.restore_missing(api)
check(api.sent_keys() == {"conversations", "memories"} and len(st.list()) == 1 and len(st.list_conversations("u1")) == 1,
      "الموافقتان: تصل المحادثات والعناصر (الوظيفة السابقة محفوظة)")

# 2-و) موافقة لاحقة تُرسل ما بقي
g = {"c": False, "b": False}; st = fresh(); api = Api(st); ph = Phone(lambda: g["c"], lambda: g["b"])
ph.restore_missing(api); check(api.requests == [], "قبل الموافقة: لا شيء")
g["b"] = True; ph.restore_missing(api)
check(api.sent_keys() == {"memories"} and st.list_conversations("u1") == [], "موافقة العقل لاحقاً وحدها لا تفتح المحادثات")
g["c"] = True; ph.restore_missing(api)
check(len(st.list_conversations("u1")) == 1, "ثم موافقة المحادثات لاحقاً ترسلها")

# 2-ز) سحب موافقة العقل قبل الإرسال مباشرة
calls = [0]
def flip():
    calls[0] += 1
    return calls[0] == 1
st = fresh(); api = Api(st); ph = Phone(NO, flip); r = ph.restore_missing(api)
check(api.requests == [] and r["brain_blocked"], "موافقة مسحوبة أثناء الرفع: لا يخرج شيء")

# ===================================================== 3) ما لم يُمسّ (مقارنة بالأصل)
orig_root = os.environ.get("C5B4_ORIGINAL")
if orig_root and Path(orig_root).is_dir():
    def h(p): return hashlib.sha256(p.read_bytes()).hexdigest()
    changed = []
    for p in sorted(Path(orig_root).rglob("*")):
        if p.is_file() and ".git/" not in p.as_posix():
            q = ROOT / p.relative_to(orig_root)
            if not q.exists(): changed.append("محذوف:" + p.relative_to(orig_root).as_posix())
            elif h(p) != h(q): changed.append(p.relative_to(orig_root).as_posix())
    expected = {"android_app/lib/home_screen.dart", "android_app/lib/local_backup.dart", "android_app/lib/sync_consent.dart",
                "android_app/test/brain/brain_deletion_foundation_test.dart", "tools/run_all_brain_checks.py",
                "tools/check_sync_c5b3.py", "tools/check_deferred_sync_c5b4.py", "CHANGES.md", "IDRICI_PROGRESS.md"}
    check(set(changed) <= expected, f"الملفات المعدّلة محصورة فيما هو متوقع: {sorted(set(changed) - expected) or 'نعم'}")
    check(not any(c.startswith("محذوف:") for c in changed), "لم يُحذف أي ملف")
    for kept in ("android_app/lib/chat_api.dart", "backend/main.py", "backend/app/agent/memory.py", "android_app/lib/sync_scheduler.dart",
                 "android_app/lib/brain/deferred_learning_sync.dart"):
        check(kept not in changed, f"لم يُمسّ: {kept}")
else:
    print("SKIP مقارنة الأصل (مرّر C5B4_ORIGINAL)")

print(f"\n{n} PASS, {len(fails)} FAIL")
sys.exit(1 if fails else 0)
