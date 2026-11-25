#!/usr/bin/env python3
"""فحص C5B1 — معرّف ثابت فريد وحالة مزامنة مستقلة لكل رسالة معلّقة.

لا يُترجم Dart ولا يُشغَّل (لا SDK هنا). يجمع شيئين:
 1) فحوص نصية على `local_backup.dart` (البنية الموجودة نفسها، بلا ملف مواز).
 2) إعادة تمثيل بايثون لمنطق الحالات والمطابقة بالتسلسل نفسه (ليست تشغيلاً
    للـ Dart): سباق الرفع، المطابقة بالعدد، الحمل والترقية.
التحقق الكامل على جهاز فيه Flutter:
  cd android_app && flutter analyze lib/local_backup.dart
  flutter test test/local_backup_pending_c5b1_test.dart \
               test/local_conversation_independence_test.dart
"""
import re, sys, random
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
src = lambda p: p.read_text(encoding="utf-8")
BACKUP = src(LIB / "local_backup.dart")
HOME = src(LIB / "home_screen.dart")
API = src(LIB / "chat_api.dart")
TEST = ROOT / "android_app/test/local_backup_pending_c5b1_test.dart"
fails, n = [], 0


def check(ok, msg):
    global n
    if ok:
        n += 1; print("PASS", msg)
    else:
        fails.append(msg); print("FAIL", msg)


def body(name_from, name_to=None):
    a = BACKUP.index(name_from)
    return BACKUP[a:BACKUP.index(name_to, a)] if name_to else BACKUP[a:]


# ---------------- 1) نصية
check("enum PendingSyncState" in BACKUP
      and all(v in body("enum PendingSyncState", "/// رسالة مستخدم لم يتأكد")
              for v in ("pending,", "syncing,", "failed,", "synced;")),
      "أربع حالات مزامنة: pending/syncing/failed/synced")
check("class PendingMessage" in BACKUP and "class PendingSave" in BACKUP,
      "نموذجان صغيران للقراءة والنتيجة في الملف نفسه")
check("String _newMessageId(Set<String> taken)" in BACKUP and "'msg-'" in BACKUP
      and "for (var i = 0; i < 32; i++)" in body("String _newMessageId"),
      "معرّف msg- + 32 خانة، لا يتكرر مع الموجود")
check("Random.secure()" in BACKUP and "dart:math" in BACKUP, "عشوائي آمن للمعرّف")
check("Future<bool> recordPending(String id, String user)" in BACKUP
      and "recordPendingMessage(" in body("Future<bool> recordPending("),
      "recordPending بتوقيعها القديم (تمرّ عبر الجديدة)")
rp = body("Future<PendingSave?> recordPendingMessage(", "// ------------------------------------------------ local changes")
check("_setState(message, PendingSyncState.pending)" in rp and "_kLocalId: newId" in rp,
      "الرسالة المعلّقة تُنشأ بمعرّف وحالة معلّقة")
check("taken.contains(localId)" in rp and "_idShape.hasMatch(localId)" in rp,
      "localId المُمرَّر: idempotent، ويُرفض المكرر وغير الصالح")
check(rp.count("_persist()") >= 2 and "persisted:" in rp, "الكتابة الفعلية تُبلَّغ للمستدعي")
check("static void _setState(" in BACKUP
      and BACKUP.count("m[_kSync] = state.name") == 1, "مكان واحد لكتابة الحالة")
check("static PendingSyncState _stateOf(" in BACKUP and "m[_kPending] == true" in BACKUP,
      "قراءة الحالة تقبل 'pending' القديمة")
check("static const Set<String> _localOnlyKeys" in BACKUP
      and "!_localOnlyKeys.contains(e.key)" in BACKUP,
      "المفاتيح المحلية لا تصل الخادم")
ld = body("Future<void> load()", "/// ينقل الملف التالف")
check("_normalizeSyncState()" in ld and "await _persist()" in ld, "الحمل يثبّت المعرّفات في الملف")
check("on FormatException" in ld and "_quarantine(file)" in ld and "_quarantine(file);" in ld,
      "ملف تالف يُحفظ جانباً قبل أي كتابة")
nz = body("bool _normalizeSyncState()", "/// يعدّ نصوص رسائل المستخدم")
check("PendingSyncState.syncing" in nz and "_newMessageId(seen)" in nz and "seen.add(id)" in nz,
      "الحمل: syncing→pending، وإسناد معرّف، وفكّ المكرر")
rm = body("Future<RestoreReport> restoreMissing(", "Future<bool> restoreConversation")
check("_beginSync([for (final j in batch) j.conv])" in rm and "_endSync(sent, delivered: true)" in rm
      and "_endSync(sent, delivered: false)" in rm and "rethrow;" in rm,
      "restoreMissing: لقطة ثم نجاح/فشل بحسب المعرّفات")
check(rm.index("_beginSync([for (final j in batch) j.conv])") < rm.index("_withoutPendingFlags(j.conv)") < rm.index("await api.restore("),
      "اللقطة مع بناء الطلب قبل الانتظار")
rc = body("Future<bool> restoreConversation(")
check("_beginSync([conv])" in rc and "_endSync(sent, delivered: true)" in rc
      and "_endSync(sent, delivered: false)" in rc, "restoreConversation: النمط نفسه")
check("_clearPending" not in BACKUP, "لا تنظيف شامل للمحادثة بعد الرفع (كان يُسقط ما أُضيف أثناءه)")
check("_keepPending(conv, pending, confirmed)" in body("Future<void> pull(", "Future<RestoreReport> restoreMissing")
      and "_confirmedUserTexts(local)" in BACKUP, "pull: مطابقة بالعدد مع المؤكد محلياً")
check("List<PendingMessage> pendingMessages(" in BACKUP and "PendingSyncState? syncStateOf(" in BACKUP,
      "قراءة الرسائل المعلّقة وحالة كل منها")
check("isPending: _isUnsynced(m)" in BACKUP, "details تشتق isPending من الحالة")
# ما لم يُمسّ
check(HOME.count("_backup.recordPending(") == 1 and "isPending" in API,
      "home_screen وchat_api لم يُعدَّلا (الواجهة القديمة تعمل كما هي)")
for kept in ["restoreMissing", "restoreConversation", "mergeWithServer", "recordTurn",
             "removeDeletedItem", "pruneDeleted", "_withoutDeleted", "typedef BackupDeletedCheck"]:
    check(kept in BACKUP, f"باقٍ دون حذف: {kept}")
check("brain_" not in " ".join(re.findall(r"^import .*$", BACKUP, re.M)).replace(
    "brain/brain_item_disabler.dart", ""), "لا اعتماد جديداً على العقل")
check(TEST.exists() and "الحالة: مكتوبة ولم تُشغَّل" in src(TEST)
      and src(TEST).count("test('") >= 20, "ملف اختبارات Dart موجود ومعلَّم «مكتوب لم يُشغَّل»")
t = re.sub(r"'(?:[^'\\\n]|\\.)*'", "''", re.sub(r"//.*", "", BACKUP))
check(all(t.count(a) == t.count(b) for a, b in ("()", "{}", "[]")), "توازن الأقواس في local_backup.dart")
check(not re.search(r"\[\?|\{\?|,\s*\?\w", t), "لا عناصر null-aware (Dart 3.8)")

# ---------------- 2) إعادة تمثيل المنطق
P, S, F, D = "pending", "syncing", "failed", "synced"
LOCAL = ("local_id", "sync", "pending", "attempts")


def state_of(m):
    if m.get("sync") in (P, S, F, D): return m["sync"]
    return P if m.get("pending") is True else D


def set_state(m, st):
    m["sync"] = st
    if st != D: m["pending"] = True
    else: m.pop("pending", None); m.pop("attempts", None)


def new_id(taken, rng):
    while True:
        i = "msg-" + "".join(format(rng.randrange(16), "x") for _ in range(32))
        if i not in taken: return i


class Store:
    def __init__(self, seed=1): self.c, self.rng = {}, random.Random(seed)
    def ids(self): return {m["local_id"] for v in self.c.values() for m in v["messages"] if m.get("local_id")}
    def record(self, cid, text):
        conv = self.c.setdefault(cid, {"id": cid, "messages": []})
        m = {"role": "user", "content": text, "local_id": new_id(self.ids(), self.rng)}
        set_state(m, P); conv["messages"].append(m); return m["local_id"]
    def turn(self, cid, u, a):
        conv = self.c.setdefault(cid, {"id": cid, "messages": []})
        conv["messages"] += [{"role": "user", "content": u}, {"role": "assistant", "content": a}]
    def begin(self, cids):
        sent = {}
        for cid in cids:
            ids = set()
            for m in self.c[cid]["messages"]:
                if m.get("local_id") and state_of(m) != D:
                    set_state(m, S); ids.add(m["local_id"])
            if ids: sent[cid] = ids
        return sent
    def end(self, sent, delivered):
        for cid, ids in sent.items():
            for m in self.c.get(cid, {"messages": []})["messages"]:
                if m.get("local_id") in ids and state_of(m) != D:
                    if delivered: set_state(m, D)
                    else:
                        a = m.get("attempts", 0) + 1; set_state(m, F); m["attempts"] = a
    def payload(self, cid):
        # C5B3: local_id وحده يخرج إلى الخادم (يمنع به التكرار)؛ بقية المفاتيح محلية.
        return [{k: v for k, v in m.items() if k not in LOCAL or k == "local_id"} for m in self.c[cid]["messages"]]
    def pending(self, cid): return [m for m in self.c[cid]["messages"] if state_of(m) != D]


def keep_pending(server_msgs, pending, confirmed):
    avail = {}
    for m in server_msgs:
        if m["role"] == "user": avail[m["content"]] = avail.get(m["content"], 0) + 1
    for t, c in confirmed.items(): avail[t] = max(0, avail.get(t, 0) - c)
    keep = []
    for p in pending:
        if avail.get(p["content"], 0) > 0: avail[p["content"]] -= 1; continue
        keep.append(p)
    return keep


def normalize(convs, rng):
    seen, changed = set(), False
    for conv in convs.values():
        for m in conv["messages"]:
            st = state_of(m); before = (m.get("local_id"), m.get("sync"), m.get("pending"))
            if st == S: st = P
            if st != D: set_state(m, st)
            i = m.get("local_id") or ""
            if i and i in seen: m["local_id"] = new_id(seen, rng)
            elif not i and st != D: m["local_id"] = new_id(seen, rng)
            if m.get("local_id"): seen.add(m["local_id"])
            if (m.get("local_id"), m.get("sync"), m.get("pending")) != before: changed = True
    return changed


s = Store()
ids = [s.record(f"c{i % 5}", "نص") for i in range(500)]
check(len(set(ids)) == 500 and all(re.fullmatch(r"msg-[0-9a-f]{32}", i) for i in ids),
      "500 معرّفاً: فريدة وبالشكل المطلوب")
check(all(re.fullmatch(r"[A-Za-z0-9_-]{1,64}", i) for i in ids), "المعرّف يوافق نمط الخادم أيضاً")

# سباق الرفع: ما أُضيف أثناءه لا يصير مؤكداً
s = Store(); a = s.record("c1", "قبل")
sent = s.begin(["c1"]); payload = s.payload("c1")
check(all(not (set(m) & {"sync", "pending", "attempts"}) and "local_id" in m for m in payload)
      and len(payload) == 1,
      "الحمولة بلا مفاتيح مزامنة محلية (عدا local_id، C5B3) وفيها رسالة اللقطة وحدها")
b = s.record("c1", "أثناء")
s.end(sent, True)
st = {m["local_id"]: state_of(m) for m in s.c["c1"]["messages"]}
check(st[a] == D and st[b] == P, "رسالة أُضيفت أثناء الرفع تبقى معلّقة (الشيفرة القديمة كانت تُسقطها)")

# فشل ثم نجاح
s = Store(); a = s.record("c1", "س")
sent = s.begin(["c1"]); s.end(sent, False)
m = s.c["c1"]["messages"][0]
check(state_of(m) == F and m["attempts"] == 1 and m["pending"] is True, "الفشل: failed + محاولة واحدة + تبقى معلّقة")
sent = s.begin(["c1"]); s.end(sent, False)
check(s.c["c1"]["messages"][0]["attempts"] == 2, "الفشل المتكرر يعدّ المحاولات")
sent = s.begin(["c1"]); s.end(sent, True)
check(state_of(s.c["c1"]["messages"][0]) == D and "attempts" not in s.c["c1"]["messages"][0],
      "النجاح بعد الفشل: مؤكدة وبلا عدّاد")
s.end(sent, False)
check(state_of(s.c["c1"]["messages"][0]) == D, "فشل متأخر لا يُنزل رسالة مؤكدة")

# رسالتان مستقلتان
s = Store(); a = s.record("c1", "أ"); s.end(s.begin(["c1"]), False); b = s.record("c1", "ب")
st = {m["local_id"]: state_of(m) for m in s.c["c1"]["messages"]}
check(st[a] == F and st[b] == P, "حالة كل رسالة مستقلة عن جارتها")

# pull بالعدد
srv = [{"role": "user", "content": "هلا"}, {"role": "assistant", "content": "ردّ"}]
check(len(keep_pending(srv, [{"content": "هلا"}], {"هلا": 1})) == 1,
      "نص سبق إرساله ونجح لا يُسقط معلّقة جديدة بالنص نفسه")
check(len(keep_pending([{"role": "user", "content": "س"}], [{"content": "س"}, {"content": "س"}], {})) == 1,
      "نسخة واحدة عند الخادم تطابق معلّقة واحدة")
check(keep_pending(srv, [{"content": "هلا"}], {}) == [], "ما وصل فعلاً لا يبقى معلّقاً")
check(len(keep_pending(srv, [{"content": "غيرها"}], {"هلا": 1})) == 1, "نص مختلف يبقى")
check(len(keep_pending([{"role": "assistant", "content": "هلا"}], [{"content": "هلا"}], {})) == 1,
      "نص مساعد مطابق لا يُحسب وصولاً لرسالة مستخدم")

# الحمل
convs = {"c": {"messages": [
    {"role": "user", "content": "قديمة", "pending": True},
    {"role": "user", "content": "جارية", "pending": True, "sync": S, "local_id": "msg-a"},
    {"role": "user", "content": "مكررة1", "pending": True, "sync": P, "local_id": "msg-dup"},
    {"role": "user", "content": "مكررة2", "pending": True, "sync": P, "local_id": "msg-dup"},
    {"role": "user", "content": "مؤكدة"}, {"role": "assistant", "content": "ردّ"}]}}
rng = random.Random(3)
ch = normalize(convs, rng)
ms = convs["c"]["messages"]
check(ch and state_of(ms[0]) == P and ms[0]["local_id"].startswith("msg-") and ms[0]["sync"] == P,
      "الحمل: معلّقة قديمة تأخذ معرّفاً وحالة صريحة")
check(state_of(ms[1]) == P and ms[1]["local_id"] == "msg-a", "الحمل: syncing تعود pending وتحتفظ بمعرّفها")
check(ms[2]["local_id"] != ms[3]["local_id"] and "msg-dup" in (ms[2]["local_id"], ms[3]["local_id"]),
      "الحمل: المعرّف المكرر يصير فريداً")
check("local_id" not in ms[4] and "local_id" not in ms[5] and "sync" not in ms[4],
      "الرسائل المؤكدة القديمة لا تُمسّ")
check(normalize(convs, rng) is False, "الحمل مرة ثانية لا يغيّر شيئاً (ثابت)")

print(f"\n{n} PASS, {len(fails)} FAIL")
sys.exit(1 if fails else 0)
