#!/usr/bin/env python3
"""تحقق B122: دمج ذكريات الهاتف المحلية في قسم «الذكريات» بلوحة «مخ الوكيل».

ما يفحصه وما لا يفحصه:
  * المخطط يُستخرج حرفياً من brain_migrations.dart (v1+v2) ويُتحقق أنه لم تُضف
    ترحيلة ولا جدول ولا قاعدة (لا v3).
  * عبارات SQL (listPrefix / countPrefix / whereStatus / orderUpdatedDesc) وشظايا
    التعطيل تُستخرج حرفياً من مصادر Dart وتُنفَّذ على SQLite حقيقي.
  * خطوات القارئ والتعطيل والحذف هنا «نسخ بايثون» لمنطق Dart، تثبت أن النشطة
    والمعطلة تُجلب معاً، وأن المؤرشفة مستثناة، وأن الحالة تدوم بعد إعادة فتح الملف.
  * منطق الدمج (merge) ينسخ إلى بايثون ويُفحص: فصل المعرّفات وعدم التكرار.
  * فحوص نصية على مصادر Dart تثبت الربط الفعلي بالمعطِّل والحاذف وبقاء سلوك
    ذكريات الخادم.
  * لا ينفّذ كود Dart (لا SDK هنا). التحقق الكامل: flutter analyze && flutter test.

الاستخدام: python tools/check_panel_memories.py
"""
import json, os, re, sqlite3, sys, tempfile, shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
BRAIN = LIB / "brain"

fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond:
        fails.append(msg)

def read(p):
    return Path(p).read_text(encoding="utf-8")

# ------------------------------------------------------------ المخطط
mig = read(BRAIN / "brain_migrations.dart")
MIGRATIONS = []
for m in re.finditer(
    r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],",
    mig, re.S):
    MIGRATIONS.append((int(m.group(1)), re.findall(r"r'''(.*?)'''", m.group(3), re.S)))
check([v for v, _ in MIGRATIONS] == [1, 2], "المخطط v1+v2 فقط: لا ترحيلة ولا جدول ولا قاعدة جديدة")

def open_db(path=":memory:"):
    db = sqlite3.connect(path)
    db.row_factory = sqlite3.Row
    db.execute("PRAGMA foreign_keys = ON")
    if path == ":memory:" or not Path(path).exists() or Path(path).stat().st_size == 0:
        for _, stmts in MIGRATIONS:
            for s in stmts:
                db.execute(s)
    return db

# ------------------------------------------------------------ SQL المستخرج
msql = read(BRAIN / "memory_sql.dart")
SQL = {m.group(1): m.group(2) for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", msql, re.S)}
dsql = read(BRAIN / "brain_disable.dart")
DIS = {m.group(1): m.group(2) for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", dsql, re.S)}
check({"listPrefix", "countPrefix", "whereStatus", "orderUpdatedDesc", "limitOffset"} <= set(SQL)
      and {"whereEnabled", "whereDisabled"} <= set(DIS), "استُخرجت عبارات SQL الحرفية للقائمة والعدّ والتعطيل")

def reader_load(db, limit=100):
    """نسخة بايثون لـ MemoryReader.loadManageable: status=active، disabled=any."""
    sql = f"{SQL['listPrefix']} WHERE {SQL['whereStatus']} {SQL['orderUpdatedDesc']} {SQL['limitOffset']}"
    items = db.execute(sql, ["active", limit, 0]).fetchall()
    total = db.execute(f"{SQL['countPrefix']} WHERE {SQL['whereStatus']}", ["active"]).fetchone()["c"]
    return items, total

def add(db, rid, content, meta=None, status="active", source="user", typ="note",
        created="2026-11-20T10:00:00.000Z", updated=None):
    db.execute(
        "INSERT INTO memories (id, content, type, source, status, created_at, updated_at, metadata) "
        "VALUES (?,?,?,?,?,?,?,?)",
        (rid, content, typ, source, status, created, updated or created, json.dumps(meta or {}, ensure_ascii=False)))

def is_dis(row):
    return isinstance(json.loads(row["metadata"]).get("disabled"), dict)

def set_disabled(db, rid, disable, at="2026-11-21T12:00:00.000Z"):
    meta = json.loads(db.execute("SELECT metadata FROM memories WHERE id=?", (rid,)).fetchone()[0])
    cur = isinstance(meta.get("disabled"), dict)
    if disable == cur:
        return False
    if disable: meta["disabled"] = {"at": at}
    else: meta.pop("disabled")
    db.execute("UPDATE memories SET metadata=?, updated_at=? WHERE id=?", (json.dumps(meta, ensure_ascii=False), at, rid))
    return True

# ------------------------------------------------------------ 1) الجلب: نشطة ومعطلة
tmp = tempfile.mkdtemp()
path = os.path.join(tmp, "brain.db")
db = open_db(path)
add(db, "m-active", "ذكرى نشطة", updated="2026-11-20T10:00:00.000Z")
add(db, "m-disabled", "ذكرى معطلة", {"disabled": {"at": "2026-11-20T11:00:00.000Z"}, "k": 1}, updated="2026-11-20T11:00:00.000Z")
add(db, "m-badflag", "علامة غير كائنية", {"disabled": True}, updated="2026-11-20T09:00:00.000Z")
add(db, "m-archived", "ذكرى مؤرشفة", status="archived", updated="2026-11-20T08:00:00.000Z")
db.commit()
items, total = reader_load(db)
got = [r["id"] for r in items]
check(got == ["m-disabled", "m-active", "m-badflag"], "القارئ يجلب النشطة والمعطلة معاً بترتيب الأحدث تعديلاً")
check("m-archived" not in got and total == 3, "المؤرشفة مستثناة والعدد الكلي يطابق المعروض")
check(is_dis(items[0]) and not is_dis(items[1]) and not is_dis(items[2]),
      "المعطلة تُعرف بعلامة الكائن فقط (true ليست تعطيلاً)")
check(items[0]["type"] == "note" and items[0]["source"] == "user" and items[0]["created_at"] and items[0]["updated_at"],
      "المحتوى والنوع والمصدر والتاريخان متوفرة في الصف")

# ------------------------------------------------------------ 2) التعطيل وإعادة التفعيل
before = db.execute("SELECT COUNT(*) FROM memories").fetchone()[0]
check(set_disabled(db, "m-active", True), "تعطيل ذكرى نشطة يكتب العلامة")
items, total = reader_load(db)
check("m-active" in [r["id"] for r in items] and total == 3, "المعطلة تبقى ظاهرة في شاشة الإدارة (لا تُسقط)")
check(not set_disabled(db, "m-active", True), "تعطيل المعطلة مجدداً لا يكتب شيئاً")
check(set_disabled(db, "m-active", False), "إعادة التفعيل تزيل العلامة")
meta = json.loads(db.execute("SELECT metadata FROM memories WHERE id='m-disabled'").fetchone()[0])
set_disabled(db, "m-disabled", False)
set_disabled(db, "m-disabled", True)
meta2 = json.loads(db.execute("SELECT metadata FROM memories WHERE id='m-disabled'").fetchone()[0])
check(meta2.get("k") == 1, "التعطيل/التفعيل يحفظان بقية مفاتيح metadata")
check(db.execute("SELECT COUNT(*) FROM memories").fetchone()[0] == before, "لا حذف ولا نسخ ولا إنشاء أثناء التعطيل")
db.commit(); db.close()
db = open_db(path)
items, _ = reader_load(db)
check([r["id"] for r in items if is_dis(r)] == ["m-disabled"] or set(r["id"] for r in items if is_dis(r)) == {"m-disabled"},
      "حالة التعطيل تدوم بعد إعادة فتح ملف القاعدة")

# ------------------------------------------------------------ 3) الحذف النهائي (نسخة من خطوات الحاذف)
db.execute("INSERT INTO knowledge (id, title, content) VALUES ('k1','عنوان','نص')")
db.execute("INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('k1','m-active')")
links = db.execute(SQL["countLinks"], ["m-active"]).fetchone()["c"]
check(links == 1, "المعاينة ترى الروابط قبل الحذف")
db.execute("UPDATE memories SET status='archived' WHERE id='m-active'")  # تهيئة يشترطها المستودع
db.execute(SQL["deleteById"], ["m-active"])
check(db.execute(SQL["idExists"], ["m-active"]).fetchone() is None, "الحذف النهائي أزال الصف فعلاً")
check(db.execute("SELECT COUNT(*) FROM knowledge_memories WHERE memory_id='m-active'").fetchone()[0] == 0
      and db.execute("SELECT COUNT(*) FROM knowledge WHERE id='k1'").fetchone()[0] == 1,
      "تُزال صفوف الربط فقط وتبقى المعرفة المرتبطة")
items, total = reader_load(db)
check("m-active" not in [r["id"] for r in items] and total == 2, "العرض بعد الحذف لا يحتوي المحذوفة")
db.commit(); db.close(); shutil.rmtree(tmp, ignore_errors=True)

# ------------------------------------------------------------ 4) نسخة بايثون لمنطق merge
def merge(server, local):
    by = {}
    for s in server:
        by.setdefault(f"server:{s['id']}", {"key": f"server:{s['id']}", "origin": "الخادم", "sort": s.get("created"), **s})
    for l in local:
        by.setdefault(f"phone:{l['id']}", {"key": f"phone:{l['id']}", "origin": "الهاتف", "sort": l.get("updated") or l.get("created"), **l})
    def k(e):
        return (e["sort"] is None, "" if e["sort"] is None else "".join(chr(0x10FFFF - ord(c)) for c in e["sort"]), e["key"])
    return sorted(by.values(), key=k)

srv = [{"id": 7, "content": "س", "created": "2026-11-18T00:00:00Z"}, {"id": 7, "content": "س", "created": "2026-11-18T00:00:00Z"}]
loc = [{"id": "7", "content": "س", "created": "2026-11-19T00:00:00Z", "updated": "2026-11-19T00:00:00Z"},
       {"id": "p2", "content": "بلا تاريخ"}]
out = merge(srv, loc)
keys = [e["key"] for e in out]
check(keys == ["phone:7", "server:7", "phone:p2"], "الدمج: المعرّف 7 للخادم و'7' للهاتف لا يتصادمان، والتكرار بالمفتاح يسقط، وبلا تاريخ في الآخر")
check({e["key"]: e["origin"] for e in out}["server:7"] == "الخادم" and {e["key"]: e["origin"] for e in out}["phone:7"] == "الهاتف",
      "كل ذكرى تحمل مصدرها: «الخادم» أو «الهاتف»")
check(len(merge(srv, loc)) == len(merge(srv + srv, loc + loc)), "تكرار الإدخال نفسه لا ينتج ذكريات إضافية")

# ------------------------------------------------------------ 5) فحوص نصية على مصادر Dart
rd = read(BRAIN / "memory_reader.dart")
check("MemoryRepository(_storage.database)" in rd and "BrainStorage" in rd, "القارئ يعمل فوق MemoryRepository وBrainStorage الحاليين")
check(not re.search(r"\.(create|update|delete|archive|restore|disable|enable)\(", rd) and "sqlite3" not in rd and "CREATE" not in rd,
      "القارئ للقراءة فقط: لا إنشاء ولا كتابة ولا قاعدة أو جدول جديد")
check("status: MemoryStatus.active" in rd and "disabled:" not in rd, "القارئ يستعمل المرشّح الافتراضي any للتعطيل (النشطة والمعطلة)")
check(rd.count("class ") == 2, "ملف القارئ يضم القارئ ولقطة النتيجة فقط (لا مستودع جديد)")

pm = read(BRAIN / "panel_memory.dart")
check("PanelMemoryOrigin" in pm and "'الخادم'" in pm and "'الهاتف'" in pm, "نموذج العرض يميّز المصدرين بنصّي «الخادم» و«الهاتف»")
check("final int? serverId" in pm and "final String? localId" in pm and "'server:$serverId'" in pm and "'phone:$localId'" in pm,
      "معرّف الخادم عدد صحيح ومعرّف الهاتف نص، والمفتاح مسبوق بالمصدر")
check("putIfAbsent" in pm and not re.search(r"\b(MemoryRepository|BrainStorage|insert|create\()", pm), "الدمج لا يكرر ولا يكتب في أي مخزن")

hs = read(LIB / "home_screen.dart")
def method_body(src, header):
    start = src.find(header)
    nxt = re.search(r"\n  (?:Future<[^\n]*>|Widget|String|void|bool) \w+\(", src[start + len(header):])
    return src[start:start + len(header) + (nxt.start() if nxt else len(src))]
item = method_body(hs, "Widget _buildPanelMemoryItem(PanelMemory m)")
check("_buildActivityControls(" in item and "BrainDisableKind.memory" in item and "id: m.localId!" in item,
      "ذكريات الهاتف مربوطة بأزرار التعطيل والحذف النهائي بمعرّفها المحلي")
check("_deleteMemory(m.server!)" in item, "ذكرى الخادم تحتفظ بزر حذفها الحالي")
act = method_body(hs, "Widget _buildActivityControls({")
check("_setBrainItemDisabled(" in act and "_purgeBrainItem(" in act, "أزرار الحالة تمر عبر _setBrainItemDisabled و_purgeBrainItem")
# B128A: الحذف النهائي لنسخة الهاتف يمرّ عبر خدمة التسجيل الموحّد التي تنفّذ
# الحذف الفعلي عبر BrainItemPurger نفسه (BrainItemPurgerGateway)، والمعاينة تبقى.
check("_itemDisabler.disable(" in hs and "_itemDisabler.enable(" in hs and "_itemPurger.plan(" in hs
      and "_deletionService.request(" in hs and "BrainItemPurgerGateway(_itemPurger)" in hs,
      "التعطيل عبر BrainItemDisabler والحذف عبر BrainItemPurger (معاينة ثم تأكيد) بتسجيل B128A")
check("refresh: _refreshPhoneMemories" in item, "العرض يُحدَّث بعد كل عملية ناجحة")
body = method_body(hs, "Widget _buildMemoriesBody()")
check("_phoneMemoriesError" in body and "_memoriesError" in body, "أخطاء المصدرين تظهر ولا تُخفى")
check("_refreshPhoneMemories()" in hs.split("_refreshMemories());")[1][:60], "تحميل ذكريات الهاتف عند فتح اللوحة")
srv_del = method_body(hs, "Future<void> _deleteMemory(SavedMemory m)")
# B128A: حذف ذكرى الخادم: تأكيد ← تسجيل الأثر والحذف عبر الخدمة الموحّدة
# (الخادم عبر نقطة DELETE الموجودة نفسها) ← النسخة المحلية.
check("_deletionService.request(BrainDisableKind.memory" in srv_del and "_backup.removeMemoryByContent(m.content)" in srv_del
      and "showDialog<bool>" in srv_del, "حذف ذكريات الخادم: تأكيد ثم تسجيل موحّد ثم النسخة المحلية")
check("_itemDisabler" not in srv_del and "_itemPurger" not in srv_del, "ذكريات الخادم لا تمر بخدمتي الهاتف مباشرة")
chat = read(LIB / "chat_api.dart")
check("this.createdAt" in chat and "required this.id," in chat, "SavedMemory: حقل التاريخ اختياري ولا يغيّر الحقول القائمة")
check(not (LIB / "brain" / "brain_migrations.dart").read_text(encoding="utf-8").count("version: 3"), "لا ترحيلة v3")

print()
if fails:
    print(f"FAILED: {len(fails)} فشل")
    sys.exit(1)
print("OK: 0 فشل")
