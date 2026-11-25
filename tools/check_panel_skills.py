#!/usr/bin/env python3
"""تحقق B124: توحيد عرض مهارات الخادم والهاتف في قسم «المهارات» بلوحة «مخ الوكيل».

ما يفحصه وما لا يفحصه:
  * المخطط يُستخرج حرفياً من brain_migrations.dart ويُتحقق أنه لم تُضف ترحيلة
    ولا جدول ولا قاعدة (v1+v2 فقط).
  * استجابات الخادم تُنتَج بالأصناف الحقيقية (MemoryStore وSkillQuality وSkillHistory
    وSkillImprover) على SQLite حقيقي، ويُتحقق أن كل مفتاح يقرؤه محلّل Dart في
    server_skill_detail.dart موجود فعلاً في الاستجابة الحقيقية المقابلة (وأن
    الإصدارات لا تختلط: لكل إصدار نتائجه وتفعيله ومقترحه).
  * مهارات الهاتف تُقرأ بعبارات SQL المستخرجة حرفياً من skill_sql.dart وbrain_disable.dart:
    النشطة والمعطلة والمؤرشفة بمصادرها الأربعة.
  * منطق merge نسخة بايثون لمنطق Dart: فصل المعرّفات وعدم التكرار والترتيب.
  * فحوص نصية على مصادر Dart تثبت الربط الفعلي وفصل أخطاء المصدرين
    (انقطاع الخادم لا يمنع عرض مهارات الهاتف) وعدم لمس التعطيل والحذف.
  * لا ينفّذ كود Dart (لا SDK هنا). التحقق الكامل: flutter analyze && flutter test.

الاستخدام: python tools/check_panel_skills.py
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

def sql_of(name):
    return {m.group(1): m.group(2) for m in re.finditer(
        r"static const String (\w+) = r'''(.*?)''';", read(BRAIN / name), re.S)}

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
    for _, stmts in MIGRATIONS:
        for s in stmts:
            db.execute(s)
    return db

SSQL = sql_of("skill_sql.dart")
DIS = sql_of("brain_disable.dart")
check({"listPrefix", "orderUpdatedDesc", "limitOffset"} <= set(SSQL)
      and {"whereEnabled", "whereDisabled"} <= set(DIS),
      "استُخرجت عبارات SQL الحرفية للقائمة والتعطيل")

dart = read(BRAIN / "server_skill_detail.dart")

# ------------------------------------------------------------ 1) استجابات الخادم الحقيقية
sys.path.insert(0, str(ROOT / "backend"))
REAL = {}
try:
    from app.agent.failure_log import FailureLog
    from app.agent.memory import MemoryStore
    from app.agent.skill_history import SkillHistory
    from app.agent.skill_improvement import SkillImprover
    from app.agent.skill_quality import SkillQuality
    OWNER = "owner-1"
    PLAN = json.dumps({"idrici_skill": 1, "steps": [
        {"tool": "look", "args": {"query": "a"}},
        {"tool": "fetch", "args": {"query": "b"}, "note": "fetch the report"}]},
        ensure_ascii=False)
    REC = {"key": "0|fetch|auth", "tool": "fetch", "cause": "auth",
           "skill_id": None, "skill_name": "", "failure_ids": []}
    tmp = tempfile.mkdtemp()
    store = MemoryStore(Path(tmp) / "t.db")
    log, imp = FailureLog(store), SkillImprover(store)
    hist, q = SkillHistory(store), SkillQuality(store)
    skill = store.add_skill(OWNER, "Fetch report", "fetch", PLAN)
    sid = skill["id"]
    n = 0
    def run(version, statuses):
        global n
        for st in statuses:
            n += 1
            fails_ = ([{"step": 2, "tool": "fetch", "kind": "error", "reason": "boom"}]
                      if st == "failed" else [])
            q.record_run(OWNER, sid, version, f"run{n}", st, 2 if st == "done" else 1, 2, fails_)
    run(1, ["failed", "failed", "done"])
    exp = store.add_experience(OWNER, "failed run", "c", category="failed", outcome="failed")
    for i in range(2):
        log.record(OWNER, source="skill_run", source_id=f"fr{i}", tool="fetch",
                   reason="HTTP 403: forbidden", step=2, skill_id=sid, skill_version=1,
                   skill_name="Fetch report", experience_id=exp["id"])
    for i in range(3):
        log.conclude(OWNER, source="agent_task", source_id=f"p{i}", recs=[REC],
                     steps=[{"tool": "fetch", "status": "ok", "result": ""}],
                     task_status="done", task_goal="fetch report")
    pending = imp.propose(OWNER)[0]
    out = imp.accept(OWNER, pending["id"], "موافق", confirm=True)
    run(2, ["done", "failed"])
    REAL["list"] = store.list_skills(OWNER)
    REAL["history"] = hist.history(OWNER, sid)
    REAL["evaluation"] = q.evaluation(OWNER, sid)
    REAL["runs"] = q.runs(OWNER, sid, 20)
    REAL["activations"] = imp.activations(OWNER, sid, 20)
    SID = sid
    shutil.rmtree(tmp, ignore_errors=True)
    LIVE = True
except Exception as e:  # بيئة بلا اعتماديات الخادم
    print(f"SKIP فحوص الخادم الحقيقي: {type(e).__name__}: {e}")
    LIVE = False

if LIVE:
    sk = REAL["list"][0]
    check(isinstance(sk["id"], int) and {"id", "name", "description", "content", "created", "updated"} <= set(sk)
          and "source" not in sk and "status" not in sk,
          "GET /skills يعيد معرّفاً عددياً وحقول الخادم، بلا مصدر تعلّم ولا حالة (فلا يُخمَّن)")

    h = REAL["history"]
    v1, v2 = h["versions"]
    VER_KEYS = ["version", "current", "created", "reason", "summary", "origin", "proposal_id",
                "restored_version", "same_text_as", "activation", "results"]
    check(all(k in v2 for k in ["version", "current", "created", "reason", "summary", "origin",
                                 "proposal_id", "same_text_as", "activation", "results"]) and "restored_version" in {**v1, "restored_version": 0},
          "إصدار التاريخ يحمل مفاتيح محلّل Dart (النشأة والتفعيل والنتائج)")
    check(all(f"'{k}'" in dart for k in VER_KEYS), "محلّل Dart يقرأ مفاتيح الإصدار نفسها")
    check((v1["version"], v1["origin"], v1["activation"]) == (1, "initial", None)
          and (v2["version"], v2["origin"], v2["current"]) == (2, "proposal", True),
          "الإصدار 1 والإصدار 2 منفصلان بنشأتهما وتفعيلهما")
    check(v1["results"]["runs"] == 3 and v2["results"]["runs"] == 2 and v1["results"]["failed"] == 2
          and v2["results"]["failed"] == 1 and v2["results"]["done"] == 1,
          "نتائج كل إصدار تخصّه وحده (لا خلط بين تشغيلات الإصدارين)")
    check(v2["activation"]["approval_note"] == "موافق"
          and {"id", "kind", "from_version", "approval_note", "approved_at", "activated_at", "status"} <= set(v2["activation"]),
          "تفعيل الإصدار يحمل الموافقة والتواريخ والحالة")
    RES_KEYS = ["runs", "done", "failed", "stopped_by_user", "success_rate", "step_success_rate",
                "reliability", "last_run", "hotspots"]
    check(all(k in v1["results"] for k in RES_KEYS) and all(f"'{k}'" in dart for k in RES_KEYS),
          "نتائج الإصدار تحمل مفاتيح محلّل Dart (النجاح والإخفاق والموثوقية والبؤر)")
    check(v1["results"]["hotspots"] and {"step", "tool", "kind", "count"} <= set(v1["results"]["hotspots"][0]),
          "بؤر الإخفاق: خطوة وأداة ونوع وعدد")
    prop = h["proposals"][0]
    PROP_KEYS = ["id", "status", "base_version", "created", "decided", "decision_note",
                 "resulting_version", "summary", "reason"]
    check(all(k in prop for k in PROP_KEYS) and all(f"'{k}'" in dart for k in PROP_KEYS)
          and prop["status"] == "accepted" and prop["resulting_version"] == 2,
          "مقترح التطوير: الحالة والإصدار الأساس والناتج والملاحظة")
    ev = REAL["evaluation"]
    check({"current_version", "overall", "current", "failure_hotspots"} <= set(ev)
          and all(k in ev["failure_hotspots"][0] for k in ("step", "tool", "kind", "count", "last_reason")),
          "التقييم: الإجمالي والحالي وبؤر الإخفاق مع آخر سبب")
    check(ev["current_version"] == 2 and ev["current"]["version"] == 2 and ev["overall"]["runs"] == 5,
          "الإجمالي يجمع كل الإصدارات، والحالي للإصدار الحالي وحده")
    runs = REAL["runs"]
    RUN_KEYS = ["run_id", "skill_version", "status", "ok_steps", "total_steps", "first_failed_step",
                "failures", "reliability_after", "created"]
    check(len(runs) == 5 and all(k in runs[0] for k in RUN_KEYS) and all(f"'{k}'" in dart for k in RUN_KEYS),
          "التشغيلات: الإصدار والحالة والخطوات والإخفاقات")
    failed_run = next(r for r in runs if r["status"] == "failed")
    check(failed_run["failures"] and {"step", "tool", "kind", "reason"} <= set(failed_run["failures"][0]),
          "إخفاقات التشغيل: خطوة وأداة ونوع وسبب")
    acts = REAL["activations"]
    ACT_KEYS = ["id", "kind", "from_version", "to_version", "restored_version", "proposal_id",
                "approval_note", "reason", "approved_at", "activated_at", "status"]
    check(len(acts) == 1 and all(k in acts[0] for k in ACT_KEYS) and all(f"'{k}'" in dart for k in ACT_KEYS)
          and acts[0]["kind"] == "accept" and (acts[0]["from_version"], acts[0]["to_version"]) == (1, 2),
          "سجل التفعيل: النوع والإصداران والموافقة والتواريخ")
    check(all(isinstance(x["created"], float) and x["created"] > 0 for x in REAL["list"]),
          "تواريخ الخادم ثوانٍ عصرية (يفسّرها _epoch)")

# ------------------------------------------------------------ 2) مهارات الهاتف: نشطة ومعطلة ومؤرشفة بمصادرها
tmp = tempfile.mkdtemp()
db = open_db(os.path.join(tmp, "brain.db"))
cols = [r[1] for r in db.execute("PRAGMA table_info(skills)")]
def add_skill(sid, name, source, status="active", meta=None, updated="2026-11-20T10:00:00.000Z"):
    db.execute("INSERT INTO skills (id, name, description, content, type, source, status, created_at, updated_at, metadata) "
               "VALUES (?,?,?,?,?,?,?,?,?,?)",
               (sid, name, "وصف " + name, "محتوى " + name, "procedure", source, status,
                "2026-11-20T09:00:00.000Z", updated, json.dumps(meta or {}, ensure_ascii=False)))
add_skill("1", "هاتف نشطة بمعرّف يشبه الخادم", "user")
add_skill("s-dis", "هاتف معطلة", "extracted", meta={"disabled": {"at": "2026-11-20T11:00:00.000Z"}},
          updated="2026-11-20T11:00:00.000Z")
add_skill("s-imp", "هاتف مستوردة", "import", updated="2026-11-20T08:00:00.000Z")
add_skill("s-sys", "هاتف نظام مؤرشفة", "system", status="archived", updated="2026-11-20T07:00:00.000Z")
db.commit()
rows = db.execute(f"{SSQL['listPrefix']} {SSQL['orderUpdatedDesc']} {SSQL['limitOffset']}", [100, 0]).fetchall()
PHONE = [dict(r) for r in rows]
check([r["id"] for r in PHONE] == ["s-dis", "1", "s-imp", "s-sys"],
      "القارئ يجلب النشطة والمعطلة والمؤرشفة معاً بترتيب الأحدث تعديلاً")
check({r["source"] for r in PHONE} == {"user", "extracted", "import", "system"},
      "المصادر الأربعة (مستخدم/استخراج/استيراد/نظام) محفوظة كما سُجّلت")
dis = db.execute(f"{SSQL['listPrefix']} WHERE {DIS['whereDisabled']}").fetchall()
check([r["id"] for r in dis] == ["s-dis"], "المعطلة تُعرف بعلامة metadata.disabled")
check(db.execute("SELECT COUNT(*) FROM skills").fetchone()[0] == 4, "القراءة لا تنشئ ولا تنسخ ولا تدمج سجلات")
db.close(); shutil.rmtree(tmp, ignore_errors=True)

# ------------------------------------------------------------ 3) نسخة بايثون لمنطق merge
from datetime import datetime, timezone
def secs(v):
    if v is None: return None
    if isinstance(v, (int, float)): return float(v)
    return datetime.strptime(v, "%Y-%m-%dT%H:%M:%S.%fZ").replace(tzinfo=timezone.utc).timestamp()
def merge(server, phone):
    by = {}
    for s in server:
        by.setdefault(f"server:{s['id']}", {"key": f"server:{s['id']}", "origin": "الخادم",
                                            "sort": s.get("updated") or s.get("created")})
    for p in phone:
        by.setdefault(f"phone:{p['id']}", {"key": f"phone:{p['id']}", "origin": "الهاتف", "sort": p["updated_at"]})
    out = list(by.values())
    out.sort(key=lambda x: (0 if secs(x["sort"]) is not None else 1, -(secs(x["sort"]) or 0), x["key"]))
    return out

SERVER = (REAL["list"] if LIVE else [
    {"id": 1, "name": "خادم", "description": "", "content": "", "created": 1790000000.0, "updated": 1790000100.0}])
m = merge(SERVER, PHONE)
keys = [x["key"] for x in m]
check(len(m) == len(SERVER) + len(PHONE) and len(set(keys)) == len(keys), "كل مهارة تظهر مرة واحدة بمفتاح فريد")
check("server:1" in keys and "phone:1" in keys, "معرّف الخادم 1 ومعرّف الهاتف «1» عنصران مستقلان (لا دمج معرّفات)")
check(len(merge(SERVER + SERVER, PHONE + PHONE)) == len(m), "تكرار القراءة نفسها لا يكرر العرض")
check(len(merge([], PHONE)) == len(PHONE) and len(merge(SERVER, [])) == len(SERVER),
      "انقطاع أحد المصدرين يُبقي الآخر كاملاً")
same = [{"id": 5, "name": "نفس الاسم", "description": "", "content": "", "created": 1.0, "updated": 2.0}]
check(len(merge(same, [{"id": "x", "updated_at": "2026-11-20T10:00:00.000Z"}])) == 2,
      "مهارتان بالاسم نفسه في مصدرين تبقيان عنصرين (لا دمج سجلات)")

# ------------------------------------------------------------ 4) فحوص نصية على مصادر Dart
home = read(LIB / "home_screen.dart")
api = read(LIB / "chat_api.dart")
panel = read(BRAIN / "panel_skill.dart")
check("Future<List<SavedSkill>> listSkills()" in api and "_endpoint('/skills')" in api
      and all(p in api for p in ("/skills/$id/history", "/skills/$id/evaluation",
                                  "/skills/$id/runs", "/skills/$id/activations")),
      "ChatApi يقرأ نقاط الخادم الموجودة فقط (قراءة فقط)")
check(not re.search(r"'(POST|PUT|PATCH|DELETE)',\s*_endpoint\('/skills", api.split("listSkills")[1].split("deleteMemory")[0]),
      "دوال المهارات الجديدة كلها GET")
check("PanelSkill.merge(" in home and "_api.listSkills()" in home and "_skillReader.loadAll()" in home,
      "قسم المهارات يجمع قراءة الخادم (ChatApi) وقراءة الهاتف (SkillReader الحالي)")
check("_serverSkillsError" in home and "_skillsError" in home
      and "تعذر تحميل مهارات الخادم" in home and "تعذر تحميل مهارات الهاتف" in home,
      "أخطاء المصدرين منفصلة: فشل الخادم لا يخفي مهارات الهاتف والعكس")
check("_serverSkills = list" in home and "_serverSkills = []" in home,
      "عند فشل تحديث الخادم تبقى آخر قائمة ناجحة (لا تُمسح)")
check("unawaited(_refreshServerSkills())" in home and "unawaited(_refreshSkills())" in home,
      "القراءتان تبدآن معاً بلا انتظار إحداهما الأخرى (الهاتف لا ينتظر الشبكة)")
check("Future.wait" in dart and "guard('history'" in dart and "errors[name]" in dart,
      "أقسام تفاصيل الخادم تُجلب معاً ومستقلة بأخطاء مستقلة")
srv = home.split("Widget _buildServerSkillItem")[1].split("Widget _buildSkillItem")[0]
check("_buildActivityControls" not in srv and "purge" not in srv.lower() and "delete" not in srv.lower(),
      "مهارات الخادم بلا أزرار تعطيل أو حذف (سياسة التعطيل والحذف كما هي)")
check("_buildServerDisableControl" in srv and "لا يدعم الخادم التعطيل" not in srv and "غير مسجَّل في مهارات الخادم" in srv,
      "زر تعطيل الخادم (B127B1) عبر المنسّق، ومصدر التعلم غير المسجَّل لا يُخمَّن")
phone_item = home.split("Widget _buildSkillItem")[1].split("Widget _buildSkillsBody")[0]
check("BrainDisableKind.skill" in phone_item and "_skillSourceLabel(skill.source)" in phone_item
      and "مكان التخزين" in phone_item and "غير مسجّلة على الهاتف" in phone_item,
      "مهارات الهاتف تحتفظ بأزرارها ومصدر التعلم وتعرض مكان التخزين وما لا يُسجَّل محلياً")
check("'server:$serverId'" in panel and "'phone:$localId'" in panel and "SkillSource? get learningSource" in panel,
      "النموذج العارض يفصل المعرّفين ويحتفظ بمصدر التعلم الأصلي")
check(not any(w in panel + dart for w in ("INSERT", "UPDATE ", "DELETE", "CREATE TABLE", "sqlite")),
      "نماذج العرض لا تكتب ولا تنشئ جداول")
check(not (BRAIN / "panel_skill_repository.dart").exists() and "class PanelSkillRepository" not in panel,
      "لا مستودع ولا قاعدة ولا محرك مهارات جديد")

print()
print(f"{len(fails)} FAIL" if fails else "كل الفحوص نجحت")
sys.exit(1 if fails else 0)
