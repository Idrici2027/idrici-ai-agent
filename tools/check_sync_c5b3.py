#!/usr/bin/env python3
"""فحص C5B3 — ربط الطابور المحلي بالمزامنة: موافقة صريحة، إعادة محاولة بلا فقد ولا تكرار.

ثلاثة أقسام، وكلها بلا Dart SDK (غير متوفر هنا):
 1) فحوص نصية على شيفرة Dart (التوصيل، البوابة، المحفزات، الملفات).
 2) إعادة تمثيل منطق الرفع في `LocalBackup` (بايثون) **فوق `MemoryStore.import_data`
    الحقيقي** (الخادم الفعلي على SQLite): فقدان الردّ، إعادة الإرسال، رسالة أثناء
    الرفع، رفض الموافقة. التمثيل نسخة بايثون من منطق Dart لا Dart نفسه.
 3) إثبات ما لم يُمسّ بمقارنة الملفات بأرشيف C5B2 الأصلي إن مُرّر مساره
    (`C5B2_ORIGINAL=/path/to/idrici-ai-agent-main`).
"""
import hashlib, os, re, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
os.environ["IDRICI_DB_PATH"] = str(Path(tempfile.mkdtemp()) / "c5b3.db")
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


LIB = "android_app/lib/"
BK = src(LIB + "local_backup.dart")
HS = src(LIB + "home_screen.dart")
CO = src(LIB + "sync_consent.dart")
SC = src(LIB + "sync_scheduler.dart")
TEST = ROOT / "android_app/test/sync_c5b3_test.dart"


def body(text, a, b=None):
    i = text.index(a)
    return text[i:text.index(b, i)] if b else text[i:]


# ======================================================================= 1) نصية
# --- الموافقة
check("enum SyncConsent" in CO and "unasked" in CO and "granted" in CO and "declined" in CO,
      "SyncConsent: لم يُسأل / وافق / رفض")
rd = body(CO, "Future<SyncConsent> read()", "/// هل وافق المستخدم")
check(rd.count("return SyncConsent.unasked") >= 4 and "SyncConsent.granted" not in rd,
      "القراءة لا تُرجع granted إلا من قيمة صريحة (لا موافقة بالافتراض: كل فشل = unasked)")
check("SyncConsent.parse(decoded['consent']) ?? SyncConsent.unasked" in CO, "قيمة غريبة = unasked")
check("if (value == SyncConsent.unasked) return Future<bool>.value(false);" in CO, "unasked لا يُكتب")
check("_session = value;" in CO and "final session = _session;" in CO,
      "الاختيار الصريح يبقى في الجلسة إن فشلت الكتابة")
check("tmp.rename(file.path)" in CO and "flush: true" in CO, "كتابة ذرّية (ملف مؤقت ثم إعادة تسمية)")
check("package:path_provider/path_provider.dart" in CO and "http" not in CO.replace("httpS", ""),
      "ملف الموافقة محلي بلا شبكة")

# --- البوابة في LocalBackup
check("Future<bool> Function()? uploadConsent" in BK and "final Future<bool> Function()? _uploadConsent;" in BK,
      "LocalBackup: بوابة uploadConsent اختيارية")
# C5B5: البوابة صارت بوابتين (محادثات / عقل) عبر _askGate المشترك؛ المنطق نفسه يفشل مغلقاً.
mu = body(BK, "static Future<bool> _askGate(", "/// Gives the server everything it is missing.")
check("if (gate == null) return false;" in mu and "catch (_) {\n      return false;" in mu,
      "البوابة تفشل مغلقة: غيابها أو رميها = لا إرسال")
check("Future<bool> _mayUpload() => _askGate(_uploadConsent);" in BK, "بوابة المحادثات (C5B3) كما هي عبر _askGate")
rm = body(BK, "Future<RestoreReport> restoreMissing(", "/// يرفع المحادثات والرسائل المعلّقة فقط")
check(rm.index("_mayUpload()") < rm.index("pruneDeleted()") < rm.index("_uploadConversations(")
      and "api.listConversations()" in body(BK, "Future<(int, int)> _uploadConversations(", "/// C5B5: يرفع الذكريات")
      and body(BK, "Future<(int, int)> _uploadConversations(", "/// C5B5: يرفع الذكريات").index("api.listConversations()")
      < body(BK, "Future<(int, int)> _uploadConversations(", "/// C5B5: يرفع الذكريات").index("api.restore("),
      "restoreMissing: الموافقة قبل أي طلب شبكة")
check("blockedByConsent: true" in rm, "بلا موافقة: تقرير blockedByConsent بلا إرسال")
check(rm.count("api.restore(") == 0 and rm.count("_mayUpload()") == 1 and rm.count("_mayUploadBrain()") == 1,
      "restoreMissing لا ترسل بنفسها: الإرسال في دالتين كل منهما خلف بوابتها (C5B5)")
rc = body(BK, "Future<bool> restoreConversation(")
check("if (!await _mayUpload()) return false;" in rc and rc.index("_mayUpload()") < rc.index("api.restore("),
      "restoreConversation: الموافقة قبل الإرسال")
rm_all = body(BK, "Future<RestoreReport> restoreMissing(", "/// Re-creates one conversation")  # C5B5: الدوال المستخرجة تدخل في الفحص
check(len(re.findall(r"\bapi\.restore\(", BK)) == 3, "ثلاثة مواضع إرسال فقط في LocalBackup وكلها خلف البوابة")
pl = body(BK, "Future<void> pull(", "/// يسأل بوابة موافقة المحادثات")
check("api.restore(" not in pl and "_mayUpload" not in pl, "pull لا ترسل شيئاً فلا تحتاج بوابة")

# --- local_id يخرج وحده
fs = body(BK, "static Map<String, dynamic> _forServer(", "/// حمولة محادثة")
check("e.key == _kLocalId" in fs and "_localOnlyKeys" in fs, "الحمولة تحمل local_id وتحجب sync/pending/attempts")
check("if (_isUnsynced(m)) _forServer(m)" in BK, "محادثة موجودة: الرسائل غير المؤكدة وحدها")
check("jobs.add(_UploadJob(c, full: true))" in rm_all and "jobs.add(_UploadJob(c, full: false))" in rm_all
      and "else if (_pendingOf(c).isNotEmpty)" in rm_all, "عملا رفع: كاملة (غير موجودة) أو معلّقة فقط (موجودة)")
check(rm_all.index("_beginSync([for (final j in batch) j.conv])") < rm_all.index("final payload = [")
      < rm_all.index("await api.restore("), "اللقطة مع بناء الطلب قبل الانتظار")
check("_endSync(sent, delivered: false);" in rm_all and "rethrow;" in rm_all and "_endSync(sent, delivered: true);" in rm_all,
      "الفشل «failed» ثم rethrow؛ النجاح للقطة وحدها")
check("bool get hasUnsyncedMessages" in BK and "bool get hasUploadableData" in BK, "قراءتان جديدتان للواجهة")

# --- المجدول
check("static const List<Duration> defaultBackoff = [" in SC and all(
    f"Duration(seconds: {s})" in body(SC, "defaultBackoff = [", "];") for s in (5, 15, 30, 60, 120)),
      "تراجع 5/15/30/60/120 ثانية (السقف دقيقتان)")
for t in ("startup", "resumed", "connectivity", "retry", "manual"):
    check(re.search(rf"\b{t},?\s*\n?", body(SC, "enum SyncTrigger", "enum SyncOutcome")) is not None, f"محفز {t}")
check("if (_running) {\n      _again = true;" in SC, "طلبات أثناء المحاولة تُدمج (محاولة واحدة جارية)")
check("_pending = _timer(delayFor(_failures)" in SC and "_cancelPending();\n    unawaited(_attempt(trigger));" in SC,
      "الفشل يجدول إعادة بتراجع، وأي إطلاق جديد يلغي الانتظار")
check("catch (_) {" in body(SC, "Future<void> _attempt", "void _cancelPending") and "SyncOutcome.retryLater" in SC,
      "استثناء المنفّذ لا يوقف المجدول")
check("void dispose()" in SC and "_disposed = true;" in SC, "dispose يلغي المؤقّت")

# --- التوصيل في home_screen
check("import 'sync_consent.dart';" in HS and "import 'sync_scheduler.dart';" in HS, "home_screen يستورد الملفين")
check("uploadConsent: _syncConsent.isGranted" in HS, "LocalBackup في الواجهة يُبنى ببوابة الموافقة")
check("late final SyncScheduler _syncScheduler = SyncScheduler(run: _runSync);" in HS, "المجدول مبنيّ على منفّذ الواجهة")
st = body(HS, "Future<void> _startup() async {", "/// طلب مزامنة من أي مكان")
check("_syncScheduler.request(SyncTrigger.startup)" in st, "محفز البدء")
lc = body(HS, "void didChangeAppLifecycleState(", "void _onTrackingChanged")
check("AppLifecycleState.resumed" in lc and "_syncScheduler.request(SyncTrigger.resumed)" in lc,
      "محفز الاستئناف من الخلفية")
check(HS.count("_syncScheduler.request(SyncTrigger.connectivity)") == 2
      and "if (_backup.hasUnsyncedMessages)" in HS and "_backup.hasUnsyncedMessages) {\n        _syncScheduler.request(SyncTrigger.connectivity)" in HS,
      "محفز عودة الاتصال: نجاح الإرسال ونجاح قائمة المحادثات مع وجود معلّق")
check("Future<void> _syncWithServer() async {\n    _syncScheduler.request(SyncTrigger.manual);" in HS
      and HS.count("unawaited(_syncWithServer())") == 3, "المواضع القديمة تمرّ عبر المجدول بلا تعديلها")
rs = body(HS, "Future<SyncOutcome> _runSync(", "/// هل يجوز إرسال المحادثات المحفوظة؟")
check(rs.index("_flushPendingStateChanges()") < rs.index("_resolveSyncConsent()") < rs.index("_backup.restoreMissing(_api)")
      < rs.index("_backup.pull(_api)"), "الترتيب: حذف معلّق ← موافقة ← رفع ← سحب")
check("final conversationsAllowed = await _resolveSyncConsent();" in rs and "conversationsAllowed || brainAllowed" in rs and "uploadFailedOnNetwork = ChatApi.isServerUnreachable(e);" in rs
      and "SyncOutcome.retryLater" in rs, "الرفض يتخطى الرفع ويكمل السحب؛ إعادة المحاولة لفشل الرفع بالشبكة وحده")
rc2 = body(HS, "Future<bool> _resolveSyncConsent()", "/// مفتاح قائمة المحادثات")
check("barrierDismissible: false" in rc2 and "'موافقة'" in rc2 and "'رفض'" in rc2, "حوار صريح بزرّين ولا يُغلق بالنقر خارجه")
check("if (!_backup.hasUploadableConversations || !mounted) return false;" in rc2, "لا يُسأل من لا شيء عنده")
check("if (_syncConsentPrompted) return false;" in rc2 and "if (answer == null) return false;" in rc2,
      "إغلاق الحوار بلا اختيار لا يُحسب موافقة ولا رفضاً محفوظاً ولا يتكرر في الجلسة")
check("await _syncConsent.write(choice);" in rc2, "الاختيار يُحفظ")
check("Future<void> _setSyncConsent(bool on)" in HS and "SwitchListTile(\n              value: _syncConsentState == SyncConsent.granted"
      in HS, "مفتاح في قائمة المحادثات لتغيير القرار")
check("_syncScheduler.dispose();" in HS, "dispose للمجدول")

# --- لم يُعدَّل
check((LIB + "chat_api.dart") and "restore(Map<String, dynamic> data)" in src(LIB + "chat_api.dart"),
      "chat_api.restore كما هي (الحمولة تحمل local_id دون تغيير الواجهة)")
t = re.sub(r"'(?:[^'\\\n]|\\.)*'", "''", re.sub(r"//.*", "", BK + CO + SC))
check(all(t.count(a) == t.count(b) for a, b in ("()", "{}", "[]")), "توازن الأقواس في ملفات Dart المعدّلة")
check(not re.search(r"\[\?|\{\?|,\s*\?\w", t), "لا عناصر null-aware (Dart 3.8)")
check(TEST.exists() and "الحالة: مكتوبة ولم تُشغَّل" in TEST.read_text(encoding="utf-8")
      and TEST.read_text(encoding="utf-8").count("test('") >= 25, "اختبارات Dart موجودة ومعلَّمة «مكتوبة لم تُشغَّل»")

# ============================================ 2) منطق الرفع فوق الخادم الحقيقي
P, S, F, D = "pending", "syncing", "failed", "synced"
LOCAL = ("sync", "pending", "attempts")  # local_id يخرج (C5B3)


def mid(i):
    return "msg-" + f"{i:032x}"


class Offline(Exception):
    pass


class Api:
    """يمرّر الطلبات إلى MemoryStore.import_data الحقيقي."""
    def __init__(self, st, owner="u1"):
        self.st, self.owner = st, owner
        self.offline = False        # كل شيء منقطع (حتى القائمة)
        self.fail_restore = False   # القائمة تعمل والرفع وحده يفشل
        self.lose_next = False
        self.requests = []
        self.list_calls = 0

    def list_conversations(self):
        self.list_calls += 1
        if self.offline: raise Offline()
        return {c["id"] for c in self.st.list_conversations(self.owner)}

    def restore(self, data):
        if self.offline or self.fail_restore: raise Offline()
        self.requests.append(data)
        out = self.st.import_data(self.owner, data)
        if self.lose_next:
            self.lose_next = False
            raise Offline()  # عالجه الخادم وضاع الردّ
        return out


class Phone:
    """نسخة بايثون من منطق LocalBackup (الرفع والحالات) مع بوابة الموافقة."""
    def __init__(self, consent):
        self.convs, self.consent, self.k = {}, consent, 0

    def record_turn(self, cid, user, assistant):
        c = self.convs.setdefault(cid, {"id": cid, "messages": []})
        c["messages"] += [{"role": "user", "content": user}, {"role": "assistant", "content": assistant}]

    def record_pending(self, cid, text):
        self.k += 1
        c = self.convs.setdefault(cid, {"id": cid, "messages": []})
        c["messages"].append({"role": "user", "content": text, "local_id": mid(self.k), "sync": P, "pending": True})
        return mid(self.k)

    @staticmethod
    def unsynced(m): return m.get("sync", D if not m.get("pending") else P) != D

    def pending(self, cid): return [m for m in self.convs[cid]["messages"] if self.unsynced(m)]

    def has_unsynced(self): return any(self.pending(c) for c in self.convs)

    @staticmethod
    def for_server(m): return {k: v for k, v in m.items() if k not in LOCAL}

    def restore_missing(self, api):
        if not self.consent():
            return "blocked"
        server = api.list_conversations()
        jobs = []
        for c in list(self.convs.values()):
            if not c["messages"]: continue
            if c["id"] not in server: jobs.append((c, True))
            elif self.pending(c["id"]): jobs.append((c, False))
        for i in range(0, len(jobs), 10):
            batch = jobs[i:i + 10]
            sent = {}
            for c, _ in batch:
                ids = set()
                for m in c["messages"]:
                    if m.get("local_id") and self.unsynced(m):
                        m["sync"], m["pending"] = S, True; ids.add(m["local_id"])
                if ids: sent[c["id"]] = ids
            payload = [{"id": c["id"], "messages": [self.for_server(m) for m in c["messages"]
                                                    if full or m.get("local_id") in sent.get(c["id"], ())]}
                       for c, full in batch]
            try:
                api.restore({"conversations": payload})
            except Offline:
                for cid, ids in sent.items():
                    for m in self.convs[cid]["messages"]:
                        if m.get("local_id") in ids and self.unsynced(m):
                            m["sync"], m["pending"] = F, True; m["attempts"] = m.get("attempts", 0) + 1
                raise
            for cid, ids in sent.items():
                for m in self.convs[cid]["messages"]:
                    if m.get("local_id") in ids and self.unsynced(m):
                        m["sync"] = D; m.pop("pending", None); m.pop("attempts", None)
        return "ok"


def fresh():
    os.environ["IDRICI_DB_PATH"] = str(Path(tempfile.mkdtemp()) / "c5b3.db")
    return MemoryStore()


def server_texts(st, cid, owner="u1"):
    return [m["content"] for m in st.list_conversation_messages(owner, cid)]


# 2-أ) بلا موافقة: لا طلب ولا تغيير
for label, gate in (("لم يُسأل", lambda: False), ("رفض", lambda: False)):
    st = fresh(); api = Api(st); ph = Phone(gate)
    ph.record_pending("loc-1", "رسالة بلا إنترنت")
    r = ph.restore_missing(api)
    check(r == "blocked" and api.requests == [] and api.list_calls == 0, f"{label}: لا طلب شبكة إطلاقاً")
    check(ph.pending("loc-1")[0]["sync"] == P and "attempts" not in ph.pending("loc-1")[0],
          f"{label}: الرسالة باقية «معلّقة» محلياً ولم تُحاوَل")
    check(st.list_conversations("u1") == [], f"{label}: الخادم لا يعرف شيئاً")

# 2-ب) موافقة لاحقة تُرسل ما بقي
st = fresh(); api = Api(st); granted = [False]; ph = Phone(lambda: granted[0])
ph.record_pending("loc-1", "الأولى"); ph.record_pending("loc-1", "الثانية")
ph.restore_missing(api); granted[0] = True; ph.restore_missing(api)
check(server_texts(st, "loc-1") == ["الأولى", "الثانية"] and not ph.has_unsynced(), "موافقة لاحقة: تصل كل الرسائل مرة واحدة")

# 2-ج) رسالة معلّقة في محادثة موجودة عند الخادم (الثغرة التي أغلقتها C5B2 من جهة الخادم)
st = fresh(); api = Api(st); ph = Phone(lambda: True)
conv = st.create_conversation("u1", "قديمة")
st.add_conversation_message("u1", conv["id"], "user", "س"); st.add_conversation_message("u1", conv["id"], "assistant", "ج")
ph.record_turn(conv["id"], "س", "ج"); ph.record_pending(conv["id"], "كتبتها دون اتصال")
ph.restore_missing(api)
check(server_texts(st, conv["id"]) == ["س", "ج", "كتبتها دون اتصال"], "محادثة موجودة: الرسالة المعلّقة تصل بعد القديمة بلا تغيير فيها")
sent_msgs = api.requests[0]["conversations"][0]["messages"]
check(len(sent_msgs) == 1 and set(sent_msgs[0]) == {"role", "content", "local_id"},
      "الحمولة: رسالة واحدة (غير المؤكدة) بمفاتيح role/content/local_id فقط")
check(not ph.has_unsynced(), "تصير مؤكدة بعد النجاح")
n_before = len(api.requests); ph.restore_missing(api)
check(len(api.requests) == n_before, "لا إرسال ثانٍ لمحادثة لا معلّق فيها")

# 2-د) انقطاع قبل الوصول
st = fresh(); api = Api(st); ph = Phone(lambda: True)
ph.record_pending("loc-1", "س"); api.offline = True
try: ph.restore_missing(api); raised = False
except Offline: raised = True
check(raised and ph.pending("loc-1")[0]["sync"] == P and "attempts" not in ph.pending("loc-1")[0],
      "انقطاع قبل أي طلب رفع (القائمة فشلت): تبقى «pending» محفوظة بلا عدّ محاولة")
api.offline = False; api.fail_restore = True
try: ph.restore_missing(api); raised = False
except Offline: raised = True
check(raised and ph.pending("loc-1")[0]["sync"] == F and ph.pending("loc-1")[0]["attempts"] == 1,
      "فشل طلب الرفع نفسه: «failed» مع عدّ المحاولة وتبقى محفوظة")
api.fail_restore = False; ph.restore_missing(api)
check(server_texts(st, "loc-1") == ["س"] and not ph.has_unsynced(), "ثم تصل مرة واحدة عند عودة الاتصال")

# 2-هـ) الردّ ضاع بعد أن عالج الخادم الطلب (محادثة جديدة)
st = fresh(); api = Api(st); ph = Phone(lambda: True)
ph.record_pending("loc-1", "أ"); ph.record_pending("loc-1", "ب"); api.lose_next = True
try: ph.restore_missing(api); raised = False
except Offline: raised = True
check(raised and server_texts(st, "loc-1") == ["أ", "ب"] and ph.has_unsynced(),
      "ضاع الردّ: الخادم استلم، والهاتف لا يعرف فيُبقيها «failed»")
ph.restore_missing(api); ph.restore_missing(api)
check(server_texts(st, "loc-1") == ["أ", "ب"] and not ph.has_unsynced(),
      "إعادة الإرسال بمعرّفاتها: لا تكرار (والهاتف يتأكد)")

# 2-و) الردّ ضاع في محادثة موجودة مسبقاً
st = fresh(); api = Api(st); ph = Phone(lambda: True)
conv = st.create_conversation("u1", "ق"); cid = conv["id"]
st.add_conversation_message("u1", cid, "user", "س"); st.add_conversation_message("u1", cid, "assistant", "ج")
ph.record_turn(cid, "س", "ج"); ph.record_pending(cid, "جديدة"); api.lose_next = True
try: ph.restore_missing(api)
except Offline: pass
ph.restore_missing(api); ph.restore_missing(api)
check(server_texts(st, cid) == ["س", "ج", "جديدة"] and not ph.has_unsynced(), "محادثة موجودة + ضياع ردّ: لا تكرار")

# 2-ز) رسالة نصّها مكرر لا تُسقَط (المعرّف لا النص هو الهوية)
st = fresh(); api = Api(st); ph = Phone(lambda: True)
conv = st.create_conversation("u1", "ق"); cid = conv["id"]
st.add_conversation_message("u1", cid, "user", "نعم"); ph.record_turn(cid, "نعم", "ردّ")
ph.record_pending(cid, "نعم"); ph.restore_missing(api)
check(server_texts(st, cid) == ["نعم", "نعم"], "رسالتان بالنص نفسه: الجديدة تصل (المعرّف يميّزها)")

# 2-ح) محادثات كثيرة: دفعات 10
st = fresh(); api = Api(st); ph = Phone(lambda: True)
for i in range(23): ph.record_pending(f"loc-{i}", f"رسالة {i}")
ph.restore_missing(api)
check(len(api.requests) == 3 and len(st.list_conversations("u1", limit=100)) == 23 and not ph.has_unsynced(),
      "23 محادثة معلّقة: ثلاث دفعات وتصل كلها")

# 2-ط) فشل دفعة لا يفقد غيرها ولا يكرر ما وصل
st = fresh(); api = Api(st); ph = Phone(lambda: True)
for i in range(12): ph.record_pending(f"loc-{i}", f"رسالة {i}")
orig = api.restore; calls = [0]
def flaky(data):
    calls[0] += 1
    if calls[0] == 2: raise Offline()
    return orig(data)
api.restore = flaky
try: ph.restore_missing(api)
except Offline: pass
check(len(st.list_conversations("u1", limit=100)) == 10 and sum(len(ph.pending(c)) for c in ph.convs) == 2,
      "دفعة ثانية فشلت: العشر الأولى وصلت والاثنتان محفوظتان")
api.restore = orig; ph.restore_missing(api)
check(len(st.list_conversations("u1", limit=100)) == 12 and not ph.has_unsynced(), "ثم تصل البقية دون تكرار")

# ===================================================== 3) ما لم يُمسّ (مقارنة بالأصل)
orig_root = os.environ.get("C5B2_ORIGINAL")
if orig_root and Path(orig_root).is_dir():
    def h(p): return hashlib.sha256(p.read_bytes()).hexdigest()
    changed = []
    for p in sorted(Path(orig_root).rglob("*")):
        if p.is_file() and ".git/" not in p.as_posix():
            q = ROOT / p.relative_to(orig_root)
            if not q.exists(): changed.append("محذوف:" + p.relative_to(orig_root).as_posix())
            elif h(p) != h(q): changed.append(p.relative_to(orig_root).as_posix())
    expected = {
        "android_app/lib/home_screen.dart", "android_app/lib/local_backup.dart",
        "android_app/test/local_backup_pending_c5b1_test.dart", "android_app/test/local_conversation_independence_test.dart",
        "android_app/test/brain/brain_deletion_foundation_test.dart",
        "tools/check_pending_messages_c5b1.py", "tools/check_local_conversation_c5.py", "tools/check_deletion_foundation.py",
        "tools/run_all_brain_checks.py", "CHANGES.md",
    }
    check(set(changed) <= expected, f"الملفات المعدّلة محصورة فيما هو متوقع: {sorted(set(changed) - expected) or 'نعم'}")
    check(not any(c.startswith("محذوف:") for c in changed), "لم يُحذف أي ملف")
    for kept in ("android_app/lib/chat_api.dart", "backend/main.py", "backend/app/agent/memory.py",
                 "android_app/lib/main.dart"):
        check(kept not in changed, f"لم يُمسّ: {kept}")
    check(not any(c.startswith("android_app/lib/backup/") or c.startswith("android_app/lib/brain/") for c in changed),
          "لم يُمسّ نظام النسخ الاحتياطي ولا العقل المحلي")
else:
    print("SKIP مقارنة الأصل (مرّر C5B2_ORIGINAL)")

print(f"\n{n} PASS, {len(fails)} FAIL")
sys.exit(1 if fails else 0)
