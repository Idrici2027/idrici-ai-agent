#!/usr/bin/env python3
"""تحقق B128A: أساس الحذف النهائي (أثر الحذف، تسجيل الطلب الموحّد، المعلّق).

ما يفحصه وما لا يفحصه:
  * الخادم: يشغّل اختبارات `backend/tests/test_deletion_tombstones.py` فعلياً على
    SQLite حقيقي (ذرّية الأثر، تكرار آمن، بلا محتوى، المعرّفات لا تُعاد)، ويفحص
    بـ`ast` أن نقاط الحذف الثلاث تعيد `already_deleted` للمكرر وتتحقق من المعرّفين.
  * الهاتف: «نسخة بايثون» من خوارزمية دمج الأثر في `BrainDeletionTombstoneLog.register`
    تثبت: لا أثر ثانٍ للطلب المكرر، الدمج يجسّر الأثرين، الأقدم يحكم، لا اختلاط
    أنواع/أماكن.
  * فحوص نصية على مصادر Dart: لا قاعدة ولا جدول ولا ترحيلة جديدة، لا شبكة ولا SQL في
    ملف الأثر، لا محتوى مخزَّن، التبديل على أهداف الحالة شامل، الحراسة في المنسّق
    والرابط والسجل المعلّق، لا عناصر `?x` (تتطلب Dart 3.8 والمشروع 3.4)، وتوازن
    الأقواس كفحص صياغة أولي.
  * لا ينفّذ Dart (لا SDK هنا). التحقق الكامل: flutter analyze && flutter test.

الاستخدام: python tools/check_deletion_foundation.py
"""
import ast, re, subprocess, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BRAIN = ROOT / "android_app/lib/brain"
BACKEND = ROOT / "backend"
fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond:
        fails.append(msg)
def read(p): return Path(p).read_text(encoding="utf-8")

# ------------------------------------------------------------ الخادم (فعلي)
r = subprocess.run([sys.executable, "-m", "unittest", "tests.test_deletion_tombstones"],
                   cwd=BACKEND, capture_output=True, text=True)
tail = (r.stderr.strip().splitlines() or [""])[-1]
check(r.returncode == 0, f"اختبارات الأثر على الخادم (SQLite حقيقي) ناجحة: {tail}")
r2 = subprocess.run([sys.executable, "-m", "unittest", "tests.test_memory_purge"],
                    cwd=BACKEND, capture_output=True, text=True)
check(r2.returncode == 0, "حذف الذكرى الموجود (B121) لم ينكسر")

r3 = subprocess.run([sys.executable, "-m", "unittest", "tests.test_deletion_purge"],
                    cwd=BACKEND, capture_output=True, text=True)
check(r3.returncode == 0, "اختبارات B128A1 (مشتقات، تحقق، منع إعادة الكتابة) ناجحة")

main_src = read(BACKEND / "main.py")
tree = ast.parse(main_src)
handlers = {n.name: n for n in ast.walk(tree) if isinstance(n, ast.AsyncFunctionDef)}
# B128A1: نقاط الحذف الثلاث تمرّ بالدالة الموحّدة المتحقَّق منها.
helper = next((n for n in ast.walk(tree)
               if isinstance(n, ast.FunctionDef) and n.name == "_run_verified_delete"), None)
hsrc = ast.get_source_segment(main_src, helper) if helper else ""
check("already_deleted" in hsrc and "complete_deletion" in hsrc
      and "DeletionVerificationError" in hsrc,
      "_run_verified_delete: المكرر already_deleted بعد إعادة التحقق، وفشل التحقق 500")
check("raise HTTPException(status_code=404" in hsrc,
      "_run_verified_delete: المعرّف الذي لم يوجد قط يبقى 404")
for name, kind in (("delete_memory", "memory"), ("delete_experience", "experience"),
                   ("delete_skill", "skill")):
    src = ast.get_source_segment(main_src, handlers[name]) if name in handlers else ""
    check(f'_run_verified_delete(\n        "{kind}"' in src and "_clean_deletion_ids" in src,
          f"{name}: يمرّ بالحذف المتحقَّق منه والمعرّفان يُتحقق منهما")
mem_src = read(BACKEND / "app/agent/memory.py")
# B130: ثلاثة مسارات حذف + نداء رابع وحيد في `_import_tombstones` (علامات الحذف
# المحمولة في النسخة الاحتياطية). لا موضع آخر يكتب الأثر.
_mem_tree = ast.parse(mem_src)
_record_owners = []
for _fn in ast.walk(_mem_tree):
    if isinstance(_fn, ast.FunctionDef):
        _n = ast.get_source_segment(mem_src, _fn).count("deletion_tombstones.record(")
        # نحسب كل دالة مرة واحدة فقط عبر الدوال التي تستدعي مباشرة
        if _n and not any(isinstance(c, ast.FunctionDef) and c is not _fn
                          for c in ast.walk(_fn)):
            _record_owners.extend([_fn.name] * _n)
check(mem_src.count("deletion_tombstones.record(") == 4
      and sorted(_record_owners) == sorted(
          ["delete", "delete_experience", "delete_skill", "_import_tombstones"]),
      "الأثر يُكتب في مسارات الحذف الثلاثة وفي استيراد العلامات المحمولة (B130) فقط")
check("deletion_tombstones.ensure_tables(conn)" in mem_src,
      "الجدول يُنشأ بنمط ensure_tables الموجود (إضافة فقط)")
dt_src = read(BACKEND / "app/agent/deletion_tombstones.py")
check("DELETE FROM deletion_tombstones" not in dt_src
      and "UPDATE deletion_tombstones" in dt_src and "INSERT OR IGNORE" in dt_src,
      "أثر الحذف نفسه لا يُحذف أبداً: يُدرج ويستكمل معرّف الهوية فقط (B128A1: الحذف للمشتقات)")
check(not re.search(r"\b(content|title|name|norm)\b\s+TEXT", dt_src),
      "جدول الأثر بلا أعمدة محتوى")

# ------------------------------------------------------------ نسخة بايثون لخوارزمية الدمج
def register(store, kind, refs, shared=None, request=None, now=0):
    keys = {r for r in refs}
    def overlaps(t):
        return t["kind"] == kind and (any(r in keys for r in t["refs"]) or
               (shared is not None and shared in t["shared"]) or
               (request is not None and t["request"] == request))
    hits = [t for t in store if overlaps(t)]
    if not hits:
        tid = f"tb-{now}-{len(store)}"
        t = dict(id=tid, kind=kind, refs=list(dict.fromkeys(refs)),
                 shared=[shared] if shared else [], request=request or tid, at=now)
        store.append(t)
        return t, True
    base = hits[0]
    mr = list(dict.fromkeys(base["refs"] + [r for h in hits[1:] for r in h["refs"]] + list(refs)))
    ms = list(dict.fromkeys(base["shared"] + [s for h in hits[1:] for s in h["shared"]]
                            + ([shared] if shared else [])))
    changed = len(hits) > 1 or len(mr) != len(base["refs"]) or len(ms) != len(base["shared"])
    merged = dict(base, refs=mr, shared=ms)
    if changed:
        drop = {h["id"] for h in hits[1:]}
        store[:] = [merged if t["id"] == base["id"] else t for t in store if t["id"] not in drop]
    return merged, False

S = []
a, c1 = register(S, "memory", ["server:7"], now=1)
b, c2 = register(S, "memory", ["server:7"], now=2)
check(c1 and not c2 and a["id"] == b["id"] and len(S) == 1, "الطلب المكرر لا ينشئ أثراً ثانياً")
c, c3 = register(S, "memory", ["server:7", "phone:p1"], "idn-1", now=3)
check(not c3 and c["refs"] == ["server:7", "phone:p1"] and c["shared"] == ["idn-1"]
      and c["request"] == a["request"] and c["at"] == 1 and len(S) == 1,
      "الدمج يستكمل المراجع والهوية والأقدم يحكم")
S = []
register(S, "memory", ["server:7"], now=1)
register(S, "memory", ["phone:p1"], "idn-1", now=2)
m, _ = register(S, "memory", ["server:7", "phone:p1"], "idn-1", now=3)
check(len(S) == 1 and m["id"] == "tb-1-0" and len(m["refs"]) == 2, "طلب يجسّر أثرين يدمجهما في الأقدم")
S = []
register(S, "memory", ["server:7"], now=1)
_, cs = register(S, "skill", ["server:7"], now=2)
_, cp = register(S, "memory", ["phone:7"], now=3)
check(cs and cp and len(S) == 3, "لا اختلاط بين الأنواع ولا بين الهاتف والخادم لمعرّف متطابق")
S = []
register(S, "memory", ["server:7"], request="r1", now=1)
_, cr = register(S, "memory", ["server:9"], request="r1", now=2)
check(not cr and len(S) == 1, "معرّف الطلب نفسه هو الطلب المكرر نفسه")

# ------------------------------------------------------------ نصوص Dart
tomb = read(BRAIN / "brain_deletion_tombstones.dart")
svc = read(BRAIN / "brain_deletion_requests.dart")
coord = read(BRAIN / "brain_state_coordinator.dart")
pend = read(BRAIN / "brain_pending_state.dart")
ident = read(BRAIN / "brain_item_identity.dart")
home = read(ROOT / "android_app/lib/home_screen.dart")
sender = read(BRAIN / "chat_api_state_sender.dart")
api = read(ROOT / "android_app/lib/chat_api.dart")
mig = read(BRAIN / "brain_migrations.dart")

versions = [int(v) for v in re.findall(r"version:\s*(\d+),\s*description:", mig)]
check(versions == [1, 2], "المخطط v1+v2 فقط: لا ترحيلة ولا جدول جديد على الهاتف")
check(not re.search(r"\b(CREATE TABLE|INSERT INTO|DELETE FROM|sqlite3|\.raw\.)", tomb + svc),
      "ملف الأثر وخدمة الطلب بلا SQL ولا قاعدة")
check("package:http" not in tomb + svc and "HttpClient" not in tomb + svc,
      "لا شبكة في الأثر ولا الخدمة (الإرسال عبر المنسّق الموجود فقط)")
check("class BrainPendingStateLog" in pend and "final BrainPendingStateLog _log" in coord
      and "class BrainDeletionTombstoneLog" in tomb and "BrainPendingStateLog" not in tomb,
      "المعلّق عبر BrainPendingStateLog الموجود، والأثر سجل منفصل دائم")
check(not re.search(r"\b(content|title|name)\b\s*:", tomb.split("toJson()")[1].split("fromJson")[0]),
      "الأثر لا يخزّن نصاً أو عنواناً أو اسماً")
check("throw BrainDeletionStoreException('unreadable tombstone record')" in tomb
      and "corrupt tombstone file" in tomb, "فشل مغلق: التالف يرمي ولا يُعدّ غير محذوف")
check("remove(" not in tomb.split("class BrainDeletionTombstoneLog")[1] and
      "delete(" not in tomb.split("class BrainDeletionTombstoneLog")[1],
      "لا طريق لإزالة أثر (الأثر دائم)")
check(re.search(r"Future<T> _locked", tomb) is not None, "تسجيل الأثر متسلسل (قفل) لمنع أثرين لطلبين متزامنين")

check("includeDerived = false" in svc and "BrainItemPurger" in svc and "_purger.purge(" in svc,
      "الحذف الفعلي عبر BrainItemPurger الموجود وافتراض includeDerived=false (لا حذف شامل جديد)")
check(not re.search(r"derived|DanglingReferences|json_each|deleteConversation|recall", 
                    re.sub(r"includeDerived|///.*", "", svc)),
      "خدمة الطلب لا تلمس المشتقات ولا السجلات (مهمة B128)")
order = [svc.index(s) for s in ("blockedReason(kind, phone)", "_tombstones.register(",
                                "_phone.purge(kind, phone", "requestServerPurgeReport(kind, server")]
check(order == sorted(order), "الترتيب: فحص مسبق ← أثر ← هاتف ← خادم")

check(len(re.findall(r"case BrainPendingTarget\.(disabled|active|purged):", coord)) == 3,
      "التبديل على أهداف الحالة شامل (لا يمرّ الحذف على مسار التفعيل)")
check("BrainStateFailure.itemDeleted" in coord.split("Future<BrainStateOutcome> _change(")[1].split("_applyPhone")[0]
      and "_isDeleted(kind, phoneId, serverId)" in coord,
      "المنسّق يرفض تعطيل/تفعيل المحذوف قبل أي كتابة")
check("BrainPendingRefusal.itemDeleted" in pend and "BrainPendingTarget.purged" in pend.split("Future<BrainPendingChange> record(")[1].split("final pendingCount")[0],
      "السجل المعلّق يرفض تعطيلاً/تفعيلاً بعد حذف معلّق أو مؤكَّد")
check("markFailed(c.changeId, 'deleted')" in coord and "gone && c.target == BrainPendingTarget.purged" in coord,
      "flushPending: معلّق قديم لمحذوف لا يُرسل، وردّ غير موجود للحذف نجاح")
check("BrainIdentityLinkRefusal.itemDeleted" in ident and "_deletedCheck" in ident,
      "ربط الهوية يرفض نسخة بديلة لمحذوف")
check("Future<BrainServerPurgeResult> purge(BrainStoreRef ref" in coord and "deleteServerItem" in sender and
      "deleteServerItem" in api and "'request_id'" in api and "'shared_id'" in api,
      "مرسل الخادم وChatApi يمرّران request_id/shared_id لنقاط الحذف الموجودة")
check("_deletionService.request(" in home and "tombstones: _tombstones" in home
      and "_prunePurgedServerItems" in home, "الواجهة تمرّ عبر الخدمة وتخفي الحذف المعلّق")
check("_api.deleteMemory(" not in home, "مسار حذف ذكرى الخادم القديم المباشر استُبدل")

# ---- B128A2: النسخة الاحتياطية، نتيجة الخادم، حالة كل مصدر
bk = read(ROOT / "android_app/lib/local_backup.dart")
check("typedef BackupDeletedCheck" in bk and "_withoutDeleted(" in bk
      and "Future<bool> pruneDeleted()" in bk and "removeDeletedItem(" in bk,
      "LocalBackup: فحص المحذوف بالهوية وإزالة المحذوف من النسخة")
rm = bk.split("Future<RestoreReport> restoreMissing(")[1].split("Future<bool> restoreConversation")[0]
check("await pruneDeleted();" in rm and rm.count("_withoutDeleted(") >= 3
      and rm.index("await pruneDeleted();") < rm.index("api.restore("),
      "restoreMissing: يُفلتر المحذوف قبل أي إرسال (وقبل الإرسال مباشرة أيضاً)")
check("removeMemoryByContent" in bk, "removeMemoryByContent باقية كما كانت")
pl = bk.split("Future<void> pull(")[1].split("Future<void> restoreMissing")[0]
check("_withoutDeleted(" in pl, "pull لا يُعيد محذوفاً ما زال الخادم يعرضه")
check("class BrainServerPurgeResult" in coord and "BrainPurgeUnverifiedException" in coord
      and "if (!r.verified) throw BrainPurgeUnverifiedException();" in coord,
      "purge يعيد نتيجة الخادم ولا تأكيد بلا verified")
check("data['verified'] == true" in sender and "Future<Map<String, dynamic>> deleteServerItem" in api,
      "المرسل وChatApi يمرّران ردّ الخادم الفعلي")
check("enum BrainDeletionSource" in svc and "get isFullyDeleted" in svc and "pendingSources" in svc
      and "حُذف نهائياً" in svc, "حالة كل مصدر على حدة ورسالة «حُذف نهائياً» مشروطة")
check("req.isFullyDeleted" in home and "r.isFullyDeleted" in home and "statusLine" in home,
      "الواجهة لا تعرض «حُذف نهائياً» إلا عند isFullyDeleted")
check("_backup.restoreMissing" in home and home.index("await _flushPendingStateChanges();")
      < home.index("await _backup.restoreMissing(_api);"),
      "المعلّق يُعاد إرساله قبل الاستعادة والسحب")

# صياغة أولية
for name in ("brain_deletion_tombstones.dart", "brain_deletion_requests.dart",
             "brain_state_coordinator.dart", "brain_pending_state.dart",
             "brain_item_identity.dart", "chat_api_state_sender.dart"):
    src = read(BRAIN / name)
    body = re.sub(r"//.*", "", src)
    body = re.sub(r"'(?:[^'\\\n]|\\.)*'|\"(?:[^\"\\\n]|\\.)*\"", "''", body)
    check(all(body.count(a) == body.count(b) for a, b in ("()", "{}", "[]")),
          f"{name}: توازن الأقواس")
    check(not re.search(r"\[\?|\{\?|,\s*\?\w", body), f"{name}: لا عناصر null-aware (Dart 3.8)")
for name in ("home_screen.dart", "chat_api.dart", "local_backup.dart"):
    body = re.sub(r"//.*", "", read(ROOT / "android_app/lib" / name))
    body = re.sub(r"'(?:[^'\\\n]|\\.)*'|\"(?:[^\"\\\n]|\\.)*\"", "''", body)
    check(all(body.count(a) == body.count(b) for a, b in ("{}", "[]")), f"{name}: توازن الأقواس")
tst = read(ROOT / "android_app/test/brain/brain_deletion_foundation_test.dart")
check(tst.count("test('") >= 30, f"اختبارات Dart مكتوبة ({tst.count(chr(116)+'est(' + chr(39))})")
check("purge(BrainStoreRef ref" in read(ROOT / "android_app/test/brain/brain_state_coordinator_test.dart"),
      "مرسل الاختبار القديم حُدّث ليطابق الواجهة")

print(f"\n{'FAILED: ' + str(len(fails)) if fails else 'ALL OK'}")
sys.exit(1 if fails else 0)
