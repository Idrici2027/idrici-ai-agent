#!/usr/bin/env python3
"""فحص C5B2 — استقبال الخادم للرسائل المحلية الجديدة في محادثة موجودة.

يشغّل `MemoryStore.import_data` الحقيقي (الذي تستدعيه نقطة `POST /restore`) على
قاعدة SQLite مؤقتة؛ لا محاكاة ولا بديل عن الكود. لا يمرّ عبر FastAPI (غير مثبّت
هنا)؛ اختبارات النقطة نفسها في `backend/tests/test_restore_local_messages_c5b2.py`.
"""
import os, sys, tempfile, sqlite3, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
os.environ["IDRICI_DB_PATH"] = str(Path(tempfile.mkdtemp()) / "c5b2.db")
from app.agent.memory import MemoryStore  # noqa: E402

fails, n = [], 0


def check(ok, msg):
    global n
    if ok:
        n += 1; print("PASS", msg)
    else:
        fails.append(msg); print("FAIL", msg)


def fresh():
    os.environ["IDRICI_DB_PATH"] = str(Path(tempfile.mkdtemp()) / "c5b2.db")
    return MemoryStore()


def mid(i):
    return "msg-" + f"{i:032x}"


def msg(role, text, i=None, created=None):
    m = {"role": role, "content": text}
    if i is not None:
        m["local_id"] = mid(i)
    if created is not None:
        m["created"] = created
    return m


def payload(cid, msgs, **kw):
    return {"conversations": [{"id": cid, "messages": msgs, **kw}]}


def rows(st, owner, cid):
    return st.list_conversation_messages(owner, cid)


def seed(st, owner="u1"):
    conv = st.create_conversation(owner, "قديمة")
    st.add_conversation_message(owner, conv["id"], "user", "سؤال قديم")
    st.add_conversation_message(owner, conv["id"], "assistant", "جواب قديم")
    return conv["id"], rows(st, owner, conv["id"])


# 1) إلحاق بمحادثة موجودة
st = fresh()
cid, old = seed(st)
out = st.import_data("u1", payload(cid, [msg("user", "رسالة جديدة 1", 1), msg("user", "رسالة جديدة 2", 2)]))
after = rows(st, "u1", cid)
check(out.get("messages_appended") == 2 and out["conversations"] == 0 and out["messages"] == 0,
      "محادثة موجودة: تُضاف الرسالتان ولا تُحسب محادثة جديدة")
check(after[:2] == old, "رسائل الخادم القديمة بلا أي تغيير (المعرّف والنص والوقت)")
check([m["content"] for m in after[2:]] == ["رسالة جديدة 1", "رسالة جديدة 2"], "الجديدة بعد القديمة بترتيب الحمولة")
check(all(a["id"] < b["id"] for a, b in zip(after, after[1:])), "ترتيب المعرّفات الداخلية تصاعدي")
check(st.get_conversation("u1", cid)["title"] == "قديمة", "معرّف المحادثة وعنوانها كما هما")

# 2) إعادة الإرسال لا تكرر
out2 = st.import_data("u1", payload(cid, [msg("user", "رسالة جديدة 1", 1), msg("user", "رسالة جديدة 2", 2)]))
check(out2.get("messages_duplicate") == 2 and "messages_appended" not in out2, "إعادة الإرسال: مكررتان ولا إضافة")
check(len(rows(st, "u1", cid)) == 4, "عدد الرسائل لم يتغير بعد إعادة الإرسال")

# 3) خليط قديم/جديد
out3 = st.import_data("u1", payload(cid, [msg("user", "رسالة جديدة 1", 1), msg("user", "ثالثة", 3), msg("assistant", "رابعة", 4)]))
tail = [m["content"] for m in rows(st, "u1", cid)[4:]]
check(out3.get("messages_appended") == 2 and out3.get("messages_duplicate") == 1 and tail == ["ثالثة", "رابعة"],
      "خليط: تُضاف الجديدة فقط وبالترتيب")

# 4) المزامنة لا تستبدل رسائل الخادم
st = fresh()
cid, old = seed(st)
st.import_data("u1", payload(cid, [msg("user", "نص مختلف تماماً", created=1.0), msg("assistant", "رد مختلف", created=2.0)],
                             title="عنوان آخر", updated=1.0))
check(rows(st, "u1", cid) == old, "حمولة بنصوص مختلفة وبلا معرّف لا تغيّر رسائل الخادم")
check(st.get_conversation("u1", cid)["title"] == "قديمة", "عنوان محادثة الخادم لا يُستبدل")

# 5) رسائل بلا معرّف في محادثة موجودة تُتجاهل
out = st.import_data("u1", payload(cid, [msg("user", "بلا معرّف"), msg("user", "معرّف سيئ", None) | {"local_id": "a b"},
                                         msg("user", "طويل", None) | {"local_id": "x" * 65}, msg("user", "رقم", None) | {"local_id": 5}]))
check(out.get("messages_ignored_existing") == 4 and rows(st, "u1", cid) == old, "بلا معرّف صالح: تُتجاهل ولا تُضاف")

# 6) محادثة مالك آخر
st = fresh()
cid, old = seed(st, "u1")
out = st.import_data("u2", payload(cid, [msg("user", "اختراق", 9)]))
check(rows(st, "u1", cid) == old and st.get_conversation("u2", cid) is None, "محادثة مالك آخر لا تُمسّ ولا تُنشأ")
check(out == {"conversations": 0, "messages": 0, "memories": 0, "experiences": 0, "skills": 0},
      "لا يُكشف وجودها (الناتج كمحادثة صامتة)")

# 7) محادثة جديدة ثم إعادة إرسال بعد وجودها
st = fresh()
out = st.import_data("u1", payload("loc-" + "a" * 32, [msg("user", "أولى", 1), msg("assistant", "ردّ", 2), msg("user", "ثانية", 3)]))
check(out["conversations"] == 1 and out["messages"] == 3 and "messages_appended" not in out, "رفع محادثة جديدة كما كان")
out = st.import_data("u1", payload("loc-" + "a" * 32, [msg("user", "أولى", 1), msg("user", "ثانية", 3), msg("user", "جديدة", 4)]))
check(out.get("messages_appended") == 1 and out.get("messages_duplicate") == 2, "بعد الرفع الأول: لا تكرار وتُضاف الجديدة فقط")
check([m["content"] for m in rows(st, "u1", "loc-" + "a" * 32)] == ["أولى", "ردّ", "ثانية", "جديدة"],
      "الترتيب بعد الرفعين سليم")

# 8) تكرار المعرّف داخل الحمولة نفسها
st = fresh()
out = st.import_data("u1", payload("loc-b", [msg("user", "س", 1), msg("user", "س", 1), msg("user", "ص", 2)]))
check(out["messages"] == 2 and out.get("messages_duplicate") == 1, "محادثة جديدة: التكرار داخل الحمولة يُسقط")

# 9) updated لا يتراجع ولا يتجاوز الآن
st = fresh()
cid, _ = seed(st)
before = st.get_conversation("u1", cid)["updated"]
st.import_data("u1", payload(cid, [msg("user", "قديمة جداً", 1, created=5.0)]))
check(st.get_conversation("u1", cid)["updated"] == before, "وقت أقدم لا يُرجع updated")
st.import_data("u1", payload(cid, [msg("user", "مستقبلية", 2, created=time.time() + 10**7)]))
check(st.get_conversation("u1", cid)["updated"] <= time.time() + 1, "وقت مستقبلي لا يرفع updated فوق الآن")
check(rows(st, "u1", cid)[-1]["created"] > time.time() + 10**6, "وقت الرسالة نفسه يُحفظ كما وصل")

# 10) عنوان افتراضي
st = fresh()
conv = st.create_conversation("u1")
st.import_data("u1", payload(conv["id"], [msg("assistant", "ردّ", 1), msg("user", "عنوان من الرسالة", 2)]))
check(st.get_conversation("u1", conv["id"])["title"] == "عنوان من الرسالة", "عنوان افتراضي يُسمّى من أول رسالة مستخدم جديدة")

# 11) معرّف محلي يتكرر في محادثتين مختلفتين: الفرادة لكل محادثة
st = fresh()
a, _ = seed(st); b, _ = seed(st)
st.import_data("u1", {"conversations": [{"id": a, "messages": [msg("user", "أ", 1)]}, {"id": b, "messages": [msg("user", "ب", 1)]}]})
check(len(rows(st, "u1", a)) == 3 and len(rows(st, "u1", b)) == 3, "الفرادة لكل محادثة (المعرّف نفسه في محادثتين يُقبل)")

# 12) التصدير لا يتغير شكله، وإعادة استيراده لا تكرر
st = fresh()
cid, _ = seed(st)
st.import_data("u1", payload(cid, [msg("user", "محلية", 1)]))
exp = st.export_data("u1")
check(set(exp["conversations"][0]["messages"][0]) == {"role", "content", "created"}, "شكل رسائل التصدير لم يتغير")
out = st.import_data("u1", exp)
check("messages_appended" not in out and len(rows(st, "u1", cid)) == 3, "إعادة استيراد التصدير نفسه لا تضيف شيئاً")

# 13) ترحيل قاعدة قديمة بلا العمود
d = Path(tempfile.mkdtemp()) / "old.db"
con = sqlite3.connect(d)
con.executescript("""
CREATE TABLE conversations (id TEXT PRIMARY KEY, owner_id TEXT NOT NULL, title TEXT NOT NULL, created REAL NOT NULL, updated REAL NOT NULL);
CREATE TABLE conversation_messages (id INTEGER PRIMARY KEY AUTOINCREMENT, conversation_id TEXT NOT NULL,
  role TEXT NOT NULL CHECK(role IN ('user','assistant')), content TEXT NOT NULL, created REAL NOT NULL,
  FOREIGN KEY(conversation_id) REFERENCES conversations(id) ON DELETE CASCADE);
INSERT INTO conversations VALUES ('old1','u1','قديمة',1,2);
INSERT INTO conversation_messages(conversation_id,role,content,created) VALUES ('old1','user','قبل الترحيل',1);
""")
con.commit(); con.close()
os.environ["IDRICI_DB_PATH"] = str(d)
st = MemoryStore(); st2 = MemoryStore()  # الفتح مرتين آمن
con = sqlite3.connect(d)
cols = [r[1] for r in con.execute("PRAGMA table_info(conversation_messages)")]
idx = [r[1] for r in con.execute("PRAGMA index_list(conversation_messages)")]
check("local_id" in cols and "idx_conversation_messages_local_id" in idx, "الترحيل يضيف العمود والفهرس الفريد")
check(con.execute("SELECT local_id FROM conversation_messages").fetchall() == [(None,)], "الرسائل القديمة local_id فيها NULL")
con.close()
st.import_data("u1", payload("old1", [msg("user", "بعد الترحيل", 1)]))
check([m["content"] for m in rows(st, "u1", "old1")] == ["قبل الترحيل", "بعد الترحيل"], "قاعدة مرحَّلة: الإلحاق يعمل والقديمة سليمة")

# 14) حذف المحادثة يزيل رسائلها (cascade) ويسمح بإعادة رفعها
st = fresh()
cid, _ = seed(st)
st.import_data("u1", payload(cid, [msg("user", "محلية", 1)]))
st.delete_conversation("u1", cid)
out = st.import_data("u1", payload(cid, [msg("user", "محلية", 1)]))
check(out["conversations"] == 1 and len(rows(st, "u1", cid)) == 1, "بعد حذف المحادثة تُرفع من جديد دون اصطدام بالفهرس")

print(f"\n{n} PASS, {len(fails)} FAIL")
sys.exit(1 if fails else 0)
