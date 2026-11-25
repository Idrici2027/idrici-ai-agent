#!/usr/bin/env python3
"""فحص C5B4 — مزامنة قائمة التعلم المؤجلة مع الخادم بموافقة المستخدم.

ثلاثة أقسام، وكلها بلا Dart SDK (غير متوفر هنا):
 1) فحوص نصية على شيفرة Dart والخادم (التوصيل، البوابة، المحفزات، حدود البيانات).
 2) إعادة تمثيل منطق `DeferredLearningSync` + `DeferredLearningQueue.markSynced`
    (بايثون) **فوق `MemoryStore.sync_deferred_questions` الحقيقي** (الخادم الفعلي
    على SQLite): الانقطاع وعودة الاتصال، ضياع الردّ، تغيّر الطابور أثناء الإرسال،
    الموافقة وسحبها، الرفض، الدفعات. التمثيل نسخة بايثون من منطق Dart لا Dart نفسه.
 3) إثبات ما لم يُمسّ بمقارنة الملفات بأرشيف C5B3 الأصلي إن مُرّر مساره
    (`C5B3_ORIGINAL=/path/to/idrici-ai-agent-main`).
"""
import copy
import hashlib
import json
import os
import re
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
os.environ["IDRICI_DB_PATH"] = str(Path(tempfile.mkdtemp()) / "c5b4.db")
from app.agent import deferred_questions as dq  # noqa: E402
from app.agent.memory import MemoryStore  # noqa: E402

fails, n = [], 0


def check(ok, msg):
    global n
    if ok:
        n += 1
        print("PASS", msg)
    else:
        fails.append(msg)
        print("FAIL", msg)


def src(p):
    return (ROOT / p).read_text(encoding="utf-8")


def body(text, a, b=None):
    i = text.index(a)
    return text[i:text.index(b, i)] if b else text[i:]


LIB = "android_app/lib/"
Q = src(LIB + "brain/deferred_learning_queue.dart")
S = src(LIB + "brain/deferred_learning_sync.dart")
HS = src(LIB + "home_screen.dart")
CO = src(LIB + "sync_consent.dart")
CA = src(LIB + "chat_api.dart")
MAIN = src("backend/main.py")
SRV = src("backend/app/agent/deferred_questions.py")
MEM = src("backend/app/agent/memory.py")
TEST = ROOT / "android_app/test/brain/deferred_learning_sync_test.dart"
STEST = ROOT / "backend/tests/test_deferred_questions_c5b4.py"

# ======================================================================= 1) نصية
# --- الطابور: حالة المزامنة المحلية فقط، لا شبكة
check("syncedSeenCount" in Q and "bool get needsSync => seenCount > syncedSeenCount" in Q,
      "الطابور: حالة المزامنة = آخر عدّاد أكّده الخادم؛ ما زاد عدّاده يحتاج مزامنة")
check("Future<List<DeferredLearningItem>> pendingSync()" in Q and "Future<bool> markSynced(Map<String, int> acked)" in Q,
      "الطابور: لقطة المعلّق وتأكيد بمعرّف + عدّاد مُرسل")
ms = body(Q, "Future<bool> markSynced", "// ------------------------------------------------------------ internals")
check("sent <= items[i].syncedSeenCount) continue" in ms and "acked[items[i].id]" in ms,
      "markSynced لا يعلّم إلا ما ورد صراحةً ولا يتراجع (عنصر محذوف يُتجاهَل)")
check("import 'package:http" not in Q and "HttpClient" not in Q and "dart:io" in Q,
      "ملف الطابور بلا شبكة (ملفات فقط)")
sj = body(Q, "Map<String, Object?> toSyncJson()", "/// نسخة معلَّمة")
check("answer" not in sj.replace("answers", "") and "'isKnowledge': isKnowledge" in sj and "syncedSeenCount" not in sj and "syncedAt" not in sj,
      "حمولة الإرسال: بلا إجابة وبلا حالة مزامنة محلية؛ isKnowledge=false")
for k in ("'id': id", "'question': question", "'conversationId': conversationId", "'reason': reasonCode",
          "'reasonText': reasonText", "'recent':", "'terms': terms", "'serverOutcome': serverOutcome"):
    check(k in sj, f"الحمولة تحمل {k.split(':')[0].strip(chr(39))}")
check("'answer'" not in Q and "bool get isKnowledge => false;" in Q and "String get status => statusDeferred;" in Q,
      "الطابور: لا حقل إجابة، وisKnowledge=false والحالة deferred ثابتتان")
sa = body(Q, "DeferredLearningItem seenAgain(", "/// يقرأ عنصراً من JSON")
check("syncedSeenCount: syncedSeenCount" in sa and "id: id" in sa and "question: question" in sa,
      "الدمج يحفظ المعرّف والسؤال الأول وحالة المزامنة")

# --- صنف المزامنة
check("import 'package:http" not in S and "dart:io" not in S and "HttpClient" not in S,
      "صنف المزامنة لا يتصل بنفسه: الإرسال دالة مُمرَّرة")
check("brain_memory" not in S and "brain_knowledge" not in S and "brain_storage" not in S and "Repository" not in S,
      "صنف المزامنة لا يلمس مستودعات العقل ولا يحوّل السؤال إلى معرفة")
sync_body = body(S, "Future<DeferredSyncReport> sync() async {", "bool _classify")
i_allowed = sync_body.index("_allowed()")
i_pending = sync_body.index("queue.pendingSync()")
i_send = sync_body.index("await send(")
check(i_allowed < i_pending < i_send, "الموافقة تُفحص قبل قراءة الطابور وقبل أي طلب شبكة")
check("(await isAllowed()) == true" in S and "} catch (_) {\n      return false;" in body(S, "Future<bool> _allowed()", "/// محاولة مزامنة"),
      "البوابة تفشل مغلقة: يجب true صراحةً وإلا (بما فيه الاستثناء) لا إرسال")
check("if (start > 0 && !await _allowed())" in sync_body, "الموافقة تُفحص من جديد قبل كل دفعة بعد الأولى")
check("sentCounts" in sync_body and sync_body.count("confirmed[entry.key] = entry.value") == 2, "التأكيد (accepted وduplicate) بقيمة العدّاد المُرسَلة في اللقطة لا بغيرها")
check("result == 'accepted'" in sync_body and "result == 'duplicate'" in sync_body and "unacknowledged++" in sync_body,
      "لا يُعدّ واصلاً إلا accepted/duplicate؛ غير المذكور لا يُعدّ واصلاً")
check("rejected++; // يبقى محلياً" in sync_body, "المرفوض يبقى محلياً (لا حذف ولا اعتباره واصلاً)")
check(sync_body.index("await queue.markSynced(confirmed);") > i_send, "التأكيد المحلي بعد ردّ الخادم لا قبله")
check("_busy" in S and "DeferredSyncStatus.busy" in S, "محاولة واحدة جارية في كل وقت")
_bs = int(re.search(r"static const int defaultBatchSize = (\d+);", S).group(1))
check(0 < _bs <= dq.MAX_BATCH and f"MAX_BATCH = {dq.MAX_BATCH}" in SRV,
      f"حجم الدفعة في التطبيق ({_bs}) لا يتجاوز سقف الخادم ({dq.MAX_BATCH})")
check("looksSensitive" in S and "ConversationBrainRetriever.looksSensitive(item.question)" in S,
      "فحص الأسرار ثانية عند الإرسال بالنمط نفسه")
check("catch (_) {\n      return const DeferredSyncReport(DeferredSyncStatus.failedOther);" in S, "sync لا ترمي أبداً")

# --- الموافقة المستقلة
check("static const String deferredFileName = 'idrici_deferred_sync_consent.json';" in CO
      and "idrici_sync_consent.json" in CO and "deferredFileName" in HS,
      "موافقة الأسئلة المؤجلة في ملف مستقل عن موافقة المحادثات")
check("SyncConsentStore(fileName: SyncConsentStore.deferredFileName)" in HS, "الصنف نفسه بملف آخر (لا نظام جديد)")
check("isAllowed: _deferredConsent.isGranted" in HS and "isAllowed: _syncConsent.isGranted" not in HS,
      "بوابة الأسئلة المؤجلة هي موافقتها هي لا موافقة المحادثات")
check("uploadConsent: _syncConsent.isGranted" in HS, "بوابة رفع المحادثات (C5B3) كما هي")
check("send: _api.syncDeferredQuestions" in HS and "Future<Map<String, dynamic>> syncDeferredQuestions(" in CA
      and "'/deferred-questions/sync'" in CA and "body: {'items': items}" in CA,
      "الإرسال عبر ChatApi إلى POST /deferred-questions/sync")

# --- التوصيل والمحفزات
rs = body(HS, "Future<SyncOutcome> _runSync(SyncTrigger trigger) async {", "/// يزامن قائمة التعلم المؤجلة (C5B4)")
check("await _syncDeferredQuestions(trigger)" in rs and rs.count("_syncing = false;") == 1 and "finally" in rs,
      "المنفّذ: خطوة الأسئلة المؤجلة مستقلة، وfinally يحرّر القفل")
check(rs.index("_backup.pull(_api)") < rs.index("_syncDeferredQuestions(trigger)")
      and "} catch (_) {" in rs[:rs.index("_syncDeferredQuestions(trigger)")],
      "فشل مزامنة المحادثات لا يمنع مزامنة الأسئلة المؤجلة")
check("uploadFailedOnNetwork || deferredFailedOnNetwork" in rs and "SyncOutcome.retryLater" in rs,
      "فشل شبكة الإرسال يعيد المحاولة عبر المجدول (تراجع 5..120 ثانية)")
sd = body(HS, "Future<bool> _syncDeferredQuestions(SyncTrigger trigger) async {", "/// هل يجوز إرسال الأسئلة المؤجلة؟")
check("mayPrompt: trigger == SyncTrigger.startup" in sd and "report.shouldRetry" in sd, "السؤال عن الموافقة عند البدء وحده؛ إعادة المحاولة للشبكة فقط")
rc = body(HS, "Future<bool> _resolveDeferredConsent(", "/// مفتاح قائمة المحادثات: تغيير قرار إرسال")
check("current == SyncConsent.declined) return false;" in rc and "if (!mayPrompt || !mounted) return false;" in rc
      and "_deferredSync.sendableCount() == 0" in rc and "_deferredConsentPrompted" in rc and "barrierDismissible: false" in rc,
      "الحوار: مرة واحدة، لا لمن لا شيء عنده، لا بعد الرفض، ولا يُغلق بالنقر خارجه")
check("if (answer == null) return false;" in rc, "إغلاق الحوار بالرجوع ليس موافقة ولا رفضاً محفوظاً")
check("ليست إجابات ولا معرفة مكتسبة" in rc and "لن يُرسل شيء" in rc, "نص الحوار يوضح أنها ليست إجابات ولا معرفة وأن الرفض = لا إرسال")
check("onChanged: (on) => unawaited(_setDeferredConsent(on))" in HS and "إرسال الأسئلة المؤجلة للخادم" in HS,
      "مفتاح تغيير القرار في أي وقت")
check("_deferredSync.hasWorkToDo()" in HS and "_requestDeferredSyncIfPending(SyncTrigger.connectivity)" in HS
      and "result == DeferredNoteResult.recorded" in HS,
      "المحفزات: تسجيل سؤال جديد ونجاح اتصال بالخادم (عودة الاتصال)، ولا تُطلَب بلا موافقة")
check("Future<bool> hasWorkToDo() async {" in S and "if (!await _allowed()) return false;" in body(S, "Future<bool> hasWorkToDo()", "/// يشبه سراً؟"),
      "hasWorkToDo يفحص الموافقة أولاً")

# --- الخادم
check('@app.post("/deferred-questions/sync"' in MAIN and "get_store().sync_deferred_questions(owner_id" in MAIN
      and "require_api_key" in body(MAIN, '@app.post("/deferred-questions/sync"', "@app.get"),
      "نقطة الاستقبال خلف مفتاح API وبمالك الطلب")
check("deferred_questions.ensure_tables(conn)" in MEM and "deferred_questions," in MEM, "الجدول يُنشأ بـensure_tables (إضافة فقط)")
check("CHECK(status = 'deferred')" in SRV and "answer" not in re.sub(r"(?s)\"\"\".*?\"\"\"", "", SRV).replace("answers", "").split("def _row_to_item")[0].lower().replace("isknowledge", ""),
      "الخادم: الحالة محصورة بـdeferred بقيد، ولا عمود إجابة")
check("PRIMARY KEY(owner_id, id)" in SRV, "الهوية: (المالك، المعرّف الثابت)")
check("INSERT INTO memories" not in SRV and "INSERT INTO experiences" not in SRV and "INSERT INTO skills" not in SRV
      and "knowledge" not in re.sub(r"(?s)\"\"\".*?\"\"\"", "", SRV).lower().replace("isknowledge", ""),
      "الخادم لا يكتب في جداول الذكريات/التجارب/المهارات ولا المعرفة")
check(TEST.exists() and STEST.exists(), "ملفا الاختبار موجودان (Dart مكتوب لم يُشغَّل، والخادم مُشغَّل)")

# ======================================================================= 2) محاكاة
class Queue:
    """نسخة بايثون من DeferredLearningQueue (القائمة + pendingSync + markSynced)."""

    def __init__(self):
        self.items = []

    def record(self, i, q, terms, seen=1):
        for it in self.items:
            if sorted(it["terms"]) == sorted(terms):
                it["seenCount"] += 1
                it["lastSeenAt"] = "2026-11-22T10:00:00Z"
                return
        self.items.append({
            "id": f"dq-{i:016x}", "status": "deferred", "isKnowledge": False, "question": q,
            "conversationId": "c1", "reason": "noLocalMatch", "reasonText": "لا عنصر",
            "terms": terms, "omitted": {"weakMatch": 0}, "retrievalSkip": None,
            "recent": [{"role": "user", "text": "مرحبا"}], "serverOutcome": "unreachable",
            "createdAt": "2026-11-20T10:00:00Z", "lastSeenAt": "2026-11-20T10:00:00Z",
            "seenCount": seen, "syncedSeenCount": 0,
        })

    def remove(self, id_):
        self.items = [i for i in self.items if i["id"] != id_]

    def pending_sync(self):
        return [copy.deepcopy(i) for i in self.items if i["seenCount"] > i["syncedSeenCount"]]

    def mark_synced(self, acked):
        for it in self.items:
            sent = acked.get(it["id"])
            if sent is None or sent <= it["syncedSeenCount"]:
                continue
            it["syncedSeenCount"] = sent

    @staticmethod
    def to_sync_json(it):
        return {k: v for k, v in it.items() if k != "syncedSeenCount"}


SENSITIVE = re.compile(r"(password|passwd|secret|api[_ \-]?key|كلمة (المرور|السر))", re.I)


def looks_sensitive(it):
    return bool(SENSITIVE.search(it["question"])) or any(SENSITIVE.search(t["text"]) for t in it["recent"])


class NetworkDown(Exception):
    pass


class Env:
    """الهاتف (الطابور + المزامنة) أمام خادم حقيقي (MemoryStore)."""

    def __init__(self, batch=50):
        self.dir = tempfile.mkdtemp()
        self.store = MemoryStore(os.path.join(self.dir, "s.db"))
        self.q = Queue()
        self.allowed = True
        self.consent_throws = False
        self.down = False
        self.drop_ack = False
        self.during = None
        self.omit = set()
        self.calls = 0
        self.batches = []
        self.batch = batch
        self.busy = False

    def server_rows(self, owner="o"):
        return self.store.list_deferred_questions(owner, 200)

    def _handle(self, items):
        self.calls += 1
        if self.down:
            raise NetworkDown()
        self.batches.append([i["id"] for i in items])
        r = self.store.sync_deferred_questions("o", items)
        for oid in self.omit:
            r["results"].pop(oid, None)
        if self.during:
            self.during()
        if self.drop_ack:
            self.drop_ack = False
            raise NetworkDown()
        return r

    def _allowed(self):
        try:
            if self.consent_throws:
                raise RuntimeError("unreadable")
            return self.allowed is True
        except Exception:
            return False

    def has_work(self):
        return self._allowed() and any(not looks_sensitive(i) for i in self.q.pending_sync())

    def sync(self):
        """نسخة من DeferredLearningSync.sync()."""
        if self.busy:
            return {"status": "busy"}
        self.busy = True
        try:
            if not self._allowed():
                return {"status": "blockedByConsent"}
            pending = self.q.pending_sync()
            sendable = [i for i in pending if not looks_sensitive(i)]
            skipped = len(pending) - len(sendable)
            if not sendable:
                return {"status": "nothingToSend", "skipped": skipped}
            acc = dup = rej = unack = 0
            failed = net = revoked = False
            for start in range(0, len(sendable), self.batch):
                if start > 0 and not self._allowed():
                    revoked = True
                    break
                batch = sendable[start:start + self.batch]
                sent_counts = {i["id"]: i["seenCount"] for i in batch}
                try:
                    ack = self._handle([Queue.to_sync_json(i) for i in batch])
                except NetworkDown:
                    failed = net = True
                    break
                confirmed = {}
                for id_, cnt in sent_counts.items():
                    res = (ack["results"].get(id_) or {}).get("result")
                    if res == "accepted":
                        acc += 1
                        confirmed[id_] = cnt
                    elif res == "duplicate":
                        dup += 1
                        confirmed[id_] = cnt
                    elif res == "rejected":
                        rej += 1
                    else:
                        unack += 1
                self.q.mark_synced(confirmed)
            if failed:
                st = "failedNetwork" if net else "failedOther"
            elif revoked:
                st = "blockedByConsent"
            elif rej or unack:
                st = "partial"
            else:
                st = "synced"
            return {"status": st, "accepted": acc, "duplicates": dup, "rejected": rej,
                    "unacknowledged": unack, "skipped": skipped}
        finally:
            self.busy = False


def seed(env, k):
    for i in range(k):
        env.q.record(i, f"سؤال رقم {i}؟", [f"سؤال{i}", f"رقم{i}"])
    return [i["id"] for i in env.q.items]


# --- نجاح أساسي وحفظ الهوية والسياق والسبب
e = Env()
ids = seed(e, 3)
before = copy.deepcopy(e.q.items)
r = e.sync()
rows = {x["id"]: x for x in e.server_rows()}
check(r["status"] == "synced" and r["accepted"] == 3 and set(rows) == set(ids), "نجاح: وصلت كل المعرّفات كما هي")
check(all(rows[b["id"]]["question"] == b["question"] and rows[b["id"]]["conversationId"] == b["conversationId"]
          and rows[b["id"]]["reason"] == b["reason"] and rows[b["id"]]["recent"] == b["recent"]
          and rows[b["id"]]["terms"] == b["terms"] and rows[b["id"]]["reasonText"] == b["reasonText"] for b in before),
      "المعرّف والسؤال والمحادثة والسياق وسبب العجز محفوظة عند الخادم كما هي")
check(all(x["status"] == "deferred" and x["isKnowledge"] is False and "answer" not in x for x in rows.values()),
      "عند الخادم: deferred وليست معرفة وبلا إجابة")
check(all(i["id"] == b["id"] and i["question"] == b["question"] and i["status"] == "deferred" and i["isKnowledge"] is False
          for i, b in zip(e.q.items, before)), "في الهاتف: العناصر كما هي (لا تحوُّل إلى إجابة/معرفة)")
calls = e.calls
check(e.sync()["status"] == "nothingToSend" and e.calls == calls, "المزامنة الثانية لا ترسل شيئاً ولا تتصل")
mem = e.store._conn()
try:
    nmem = mem.execute("SELECT COUNT(*) FROM memories").fetchone()[0]
    nexp = mem.execute("SELECT COUNT(*) FROM experiences").fetchone()[0]
    nsk = mem.execute("SELECT COUNT(*) FROM skills").fetchone()[0]
finally:
    mem.close()
check((nmem, nexp, nsk) == (0, 0, 0), "لا شيء كُتب في الذكريات ولا التجارب ولا المهارات")
check(not any("deferred" in json.dumps(v, ensure_ascii=False).lower() for k, v in e.store.export_data("o").items()
              if k in ("memories", "experiences", "skills")), "export_data لا يحمل الأسئلة المؤجلة")

# --- الموافقة
e = Env(); seed(e, 2); e.allowed = False
r = e.sync()
check(r["status"] == "blockedByConsent" and e.calls == 0 and not e.server_rows() and len(e.q.pending_sync()) == 2,
      "بلا موافقة: لا اتصال ولا إرسال ولا تغيير")
e.consent_throws = True
check(e.sync()["status"] == "blockedByConsent" and e.calls == 0 and not e.has_work(), "بوابة ترمي = لا إرسال")
e.consent_throws = False; e.allowed = True
r = e.sync()
check(r["status"] == "synced" and len(e.server_rows()) == 2, "الموافقة لاحقاً ترسل ما تراكم دون فقد")
e = Env(batch=2); seed(e, 5)
def revoke(): e.allowed = False
e.during = revoke
r = e.sync()
check(r["status"] == "blockedByConsent" and len(e.batches) == 1 and len(e.q.pending_sync()) == 3 and len(e.server_rows()) == 2,
      "سحب الموافقة بين دفعتين: لا دفعة بعدها، والمؤكَّد قبلها باقٍ")

# --- الانقطاع وعودة الاتصال
e = Env(); seed(e, 3); e.down = True
r = e.sync(); e.sync()
check(r["status"] == "failedNetwork" and len(e.q.pending_sync()) == 3 and len(e.q.items) == 3 and not e.server_rows(),
      "الانقطاع: كل شيء باقٍ محلياً معلّقاً، ويُصنَّف شبكة (يستحق إعادة)")
e.down = False
r = e.sync()
check(r["status"] == "synced" and len(e.server_rows()) == 3 and not e.q.pending_sync(), "عودة الاتصال: تصل كلها مرة واحدة")
check(e.sync()["status"] == "nothingToSend" and len(e.server_rows()) == 3, "بلا تكرار بعد العودة")

# --- ضياع الردّ بعد معالجة الخادم
e = Env(); seed(e, 2); e.drop_ack = True
r1 = e.sync()
check(r1["status"] == "failedNetwork" and len(e.server_rows()) == 2 and len(e.q.pending_sync()) == 2,
      "ضياع الردّ: الخادم حفظ والهاتف لا يعدّها واصلة")
r2 = e.sync()
check(r2["status"] == "synced" and r2["duplicates"] == 2 and r2["accepted"] == 0 and len(e.server_rows()) == 2,
      "إعادة الإرسال تعود duplicate: لا صف جديد (لا تكرار)")

# --- فشل دفعة وسطى
e = Env(batch=2); seed(e, 5)
cnt = {"n": 0}
orig = e._handle
def flaky(items):
    cnt["n"] += 1
    if cnt["n"] == 2:
        raise NetworkDown()
    return orig(items)
e._handle = flaky
r = e.sync()
check(r["status"] == "failedNetwork" and len(e.server_rows()) == 2 and len(e.q.pending_sync()) == 3,
      "فشل الدفعة الثانية لا يُفقد تأكيد الأولى")
e._handle = orig
r = e.sync()
check(r["status"] == "synced" and len(e.server_rows()) == 5 and not e.q.pending_sync(), "ثم يكمل الباقي بلا تكرار")

# --- تغيّر الطابور أثناء الإرسال
e = Env(); seed(e, 1)
e.during = lambda: e.q.record(0, "سؤال رقم 0؟", ["سؤال0", "رقم0"])
e.sync(); e.during = None
p = e.q.pending_sync()
check(len(p) == 1 and p[0]["seenCount"] == 2, "سؤال عاد أثناء الإرسال: يبقى معلّقاً بعدّاده الجديد")
r = e.sync()
rows = e.server_rows()
check(r["status"] == "synced" and len(rows) == 1 and rows[0]["seenCount"] == 2, "ثم يندمج عند الخادم (العدّاد 2) بلا صف ثانٍ")
e = Env(); seed(e, 1)
e.during = lambda: e.q.record(9, "سؤال آخر؟", ["اخر", "سؤال"])
e.sync(); e.during = None
check(len(e.q.pending_sync()) == 1, "سؤال جديد أثناء الإرسال لا يُعدّ واصلاً")
e.sync()
check(len(e.server_rows()) == 2, "ويصل في المحاولة التالية")
e = Env(); ids = seed(e, 2)
e.during = lambda: e.q.remove(ids[0])
e.sync()
check([i["id"] for i in e.q.items] == [ids[1]], "عنصر حُذف أثناء الإرسال لا يعود إلى الطابور")

# --- ردّ ناقص ومرفوض
e = Env(); ids = seed(e, 2); e.omit.add(ids[0])
r = e.sync()
check(r["status"] == "partial" and r["unacknowledged"] == 1 and [i["id"] for i in e.q.pending_sync()] == [ids[0]],
      "معرّف غائب من الردّ لا يُعدّ واصلاً")
e = Env()
e.q.record(1, "ما هي كلمة المرور password: x؟", ["كلمه", "المرور"])
e.q.record(2, "ما عاصمة فرنسا؟", ["عاصمه", "فرنسا"])
r = e.sync()
check(r["skipped"] == 1 and len(e.server_rows()) == 1 and len(e.q.items) == 2, "سؤال يشبه سراً لا يُرسل ويبقى محلياً")
# رفض الخادم: سؤال يمرّ من فحص الهاتف ويرفضه نمط الخادم
e = Env()
e.q.record(1, "ما هو رمز الدخول token: sk-ABCDEFGHIJKLMNOPQRSTUV؟", ["رمز", "الدخول"])
e.q.record(2, "ما عاصمة فرنسا؟", ["عاصمه", "فرنسا"])
sendable_by_phone = [i for i in e.q.items if not looks_sensitive(i)]
r = e.sync()
check(len(sendable_by_phone) == 2 and r["status"] == "partial" and r["rejected"] == 1 and len(e.server_rows()) == 1
      and len(e.q.items) == 2 and len(e.q.pending_sync()) == 1, "رفض الخادم عنصراً: يبقى محلياً غير واصل ولا يضيع، والباقي يصل")

# --- ملف قديم بلا حقول المزامنة + حقل answer دخيل
e = Env(); seed(e, 1)
for it in e.q.items:
    it.pop("syncedSeenCount")
    it["syncedSeenCount"] = 0
    it["answer"] = "باريس"
payload = [Queue.to_sync_json(i) for i in e.q.pending_sync()]
check(len(e.q.pending_sync()) == 1, "ملف قديم بلا حالة مزامنة: معلّق ويُرسل مرة")
e.store.sync_deferred_questions("o", payload)
check("باريس" not in json.dumps(e.server_rows(), ensure_ascii=False) and "answer" not in e.server_rows()[0],
      "حقل answer دخيل لا يُحفظ عند الخادم حتى لو وصل")

# --- محاولتان متزامنتان
e = Env(); seed(e, 1)
e.busy = True
check(e.sync()["status"] == "busy" and e.calls == 0, "محاولة جارية: الثانية busy بلا طلب")

# --- المجدول: إعادة المحاولة بالتراجع هي نفسها المسار القائم (C5B3)
SC = src(LIB + "sync_scheduler.dart")
check("static const List<Duration> defaultBackoff" in SC and "Duration(seconds: 120)" in SC, "إعادة المحاولة بتراجع 5←120 ثانية (مجدول C5B3 كما هو)")

# ======================================================================= 3) المقارنة بالأصل
orig_root = os.environ.get("C5B3_ORIGINAL")
if orig_root:
    O = Path(orig_root)

    def h(p):
        return hashlib.sha256(p.read_bytes()).hexdigest()

    FROZEN = [
        "android_app/lib/local_backup.dart", "android_app/lib/sync_scheduler.dart", "android_app/lib/local_conversation_ids.dart",
        "android_app/lib/brain/brain_search.dart", "android_app/lib/brain/brain_migrations.dart",
        "android_app/lib/brain/learning_log_reader.dart", "android_app/lib/brain/conversation_learning.dart",
        "android_app/lib/brain/local_learning_state.dart", "android_app/lib/brain/conversation_retrieval.dart",
        "android_app/lib/brain/brain_memory.dart", "android_app/lib/brain/brain_knowledge.dart",
        "android_app/lib/brain/brain_experience.dart", "android_app/lib/brain/brain_skill.dart",
    ]
    for rel in FROZEN:
        if (O / rel).exists():
            check(h(O / rel) == h(ROOT / rel), f"لم يُمسّ: {rel}")
    ch = [p for p in ("backend/app/agent/memory.py", "backend/main.py", "android_app/lib/chat_api.dart",
                      "android_app/lib/sync_consent.dart", "android_app/lib/home_screen.dart",
                      "android_app/lib/brain/deferred_learning_queue.dart") if (O / p).exists()]
    for rel in ch:
        check(h(O / rel) != h(ROOT / rel), f"معدَّل عمداً: {rel}")
    # التعديل على memory.py إضافة فقط (لا سطر قديم حُذف إلا سطر الاستيراد الذي أُعيد تنسيقه)
    old = (O / "backend/app/agent/memory.py").read_text(encoding="utf-8").splitlines()
    new = (ROOT / "backend/app/agent/memory.py").read_text(encoding="utf-8").splitlines()
    removed = [l for l in old if l not in new]
    check(len(removed) <= 1 and all("decision_brain" in l for l in removed), "memory.py: إضافة فقط (سطر الاستيراد وحده أُعيد تنسيقه)")
    oldm = (O / "backend/main.py").read_text(encoding="utf-8").splitlines()
    newm = (ROOT / "backend/main.py").read_text(encoding="utf-8").splitlines()
    check(not [l for l in oldm if l not in newm], "main.py: إضافة فقط")
    oq = (O / "android_app/lib/brain/deferred_learning_queue.dart").read_text(encoding="utf-8")
    for needle in ("class DeferredQuestionDetector", "static const int maxItems = 200;", "static bool looksLikeQuestion(String message)",
                   "class DeferredLearningRecorder"):
        check(needle in oq and needle in Q, f"منطق C5A باقٍ: {needle}")
    ot = (O / "android_app/lib/home_screen.dart").read_text(encoding="utf-8")
    check("await _backup.restoreMissing(_api);" in ot and "await _backup.restoreMissing(_api);" in HS, "رفع المحادثات (C5B3) كما هو")
else:
    print("SKIP مقارنة الأصل (مرّر C5B3_ORIGINAL)")

print(f"\n{n} passed, {len(fails)} failed")
if fails:
    print("\n".join("FAILED: " + f for f in fails))
    sys.exit(1)
