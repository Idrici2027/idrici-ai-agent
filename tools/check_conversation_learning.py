#!/usr/bin/env python3
"""فحص B125 — التعلم المحلي من المحادثة.

ما هو وما ليس هو
  * لا يُترجم Dart ولا يُشغَّله (لا SDK هنا). الفحوص نوعان:
      1) نصية على مصدر Dart: الربط في دورة المحادثة، واحترام إعداد التعلم
         التلقائي، وسياسة EXTRACT، وعدم استدعاء ما لا يجوز، وعدم لمس ملفات
         البحث والاسترجاع واللوحة والمخطط؛
      2) إعادة تمثيل لمنطق المنسّق بتسلسله نفسه (نسخة يدوية من Dart)، بحدود
         التشابه المقروءة من `extraction_deduplicator.dart` نفسه، وSQLite حقيقي
         لوسم «بانتظار الموافقة» بشظية SQL المقروءة من `brain_disable.dart`.
  * التحقق الكامل المطلوب على جهاز فيه Flutter:
      cd android_app && flutter pub get && flutter analyze lib/brain lib/home_screen.dart
      flutter test test/brain/conversation_learning_test.dart test/brain/extraction_test.dart

الاستعمال: python tools/check_conversation_learning.py
"""
import json, re, sqlite3, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
BRAIN = LIB / "brain"


def src(p):
    return p.read_text(encoding="utf-8")


COORD = src(BRAIN / "conversation_learning.dart")
# الشيفرة بلا التعليقات (فحوص «لا يُستدعى» تخص الشيفرة لا الشرح)
CODE = "\n".join(l for l in COORD.splitlines() if not l.strip().startswith("//"))
HOME = src(LIB / "home_screen.dart")
PERSIST = src(BRAIN / "extraction_persister.dart")
LEARN = src(BRAIN / "experience_learning.dart")
DEDUP = src(BRAIN / "extraction_deduplicator.dart")
DISABLE = src(BRAIN / "brain_disable.dart")

fails, n_pass = [], 0


def check(cond, msg):
    global n_pass
    print(("PASS " if cond else "FAIL ") + msg)
    if cond:
        n_pass += 1
    else:
        fails.append(msg)


# ======================================================================
# 1) فحوص نصية
# ======================================================================
check("learnFromTurn(" in HOME and "_learnLocally(" in HOME,
      "home_screen يستدعي التعلم المحلي بعد الرد")
i_rec = HOME.index("_backup.recordTurn(conversationId, text, reply)")
i_learn = HOME.index("unawaited(_learnLocally(")
i_add = HOME.index("_messages.add(ChatMessage('assistant', reply))")
check(i_rec < i_learn < i_add,
      "الاستدعاء بعد وصول الرد وقبل عرضه، وبـunawaited فلا يؤخر المحادثة")
check("isAutoLearnEnabled: _localLearning.readAutoLearn" in HOME
      and "getLearningSettings()).effective" not in HOME,
      "C4: إعداد التعلم يُقرأ من الإعداد المحلي المحفوظ لا من الخادم")
check("isAlive: () => mounted" in HOME, "لا تُعاد فتح قاعدة أُغلقت بإغلاق الشاشة")
check("ConversationExtractionService(" in COORD and "ExtractionPersister(" in COORD
      and "ExperienceLearningEngine(" in COORD,
      "المنسّق يربط الخدمة والمثبّت ومحرك التجارب")
check("skillsAwaitApproval: true" in COORD,
      "المثبّت يُنشئ المهارات الجديدة بانتظار الموافقة")
check("SkillsEngine" not in CODE and "createFromExperience" not in CODE,
      "لا تُنشأ مهارة من تجربة تلقائياً")
check("setStatus" not in CODE and "SkillStatus" not in CODE
      and ".enable(" not in CODE,
      "المنسّق لا يفعّل مهارة ولا يغيّر حالتها")
# سياسة EXTRACT: النص الخام لا يصل إلا إلى ConversationInput (عابر)
raw_uses = [m.start() for m in re.finditer(r"\buserText\b|\bassistantText\b", COORD)]
check(len(raw_uses) > 0, "النص الخام موجود للإدخال العابر")
for banned in ["memories.create", "knowledge.create", "experiences.create",
               "skills.create", "jsonEncode", "metadata: {'text'"]:
    check(banned not in CODE, f"المنسّق لا يكتب مباشرة ({banned})")
check(re.search(r"content:\s*(userText|assistantText)", COORD) is None,
      "لا يُحفظ نص الرسائل في أي حقل")
check("kExtractionPolicy" in PERSIST and "extractOnly" in src(BRAIN / "extraction_models.dart"),
      "سياسة EXTRACT قائمة كما هي")
check("await _wait(serverGrace)" in COORD and COORD.count("await _enabled()") == 2,
      "الإعداد يُقرأ قبل الانتظار وبعده")
check("ConversationLearningSkip.serverUnreadable" not in COORD
      and "_readSnapshot()" in COORD and "serverUnavailable" in COORD,
      "C4: تعذّر قراءة الخادم لا يتخطى الدور بل يتابع محلياً بلا مقارنة")
check("_tail.then" in COORD, "العمليات متتابعة")
check("on BrainStorageException" in PERSIST, "سلوك المثبّت لأخطاء المستودعات كما كان")
check("skillsAwaitApproval = false" in PERSIST,
      "الافتراضي في المثبّت يحفظ السلوك السابق")
check("ExperienceSource source = ExperienceSource.system" in LEARN
      and "source: source," in LEARN,
      "محرك التجارب: وسيط اختياري بالافتراضي القديم")

# ملفات لا يجوز أن تُمسّ (مقارنة بالأصل إن توفّر)
ORIG = Path(sys.argv[1]) if len(sys.argv) > 1 else None
FROZEN = ["brain_search.dart", "brain_database.dart", "brain_migrations.dart",
          "brain_migrator.dart", "brain_schema.dart", "memory_sql.dart",
          "knowledge_sql.dart", "experience_sql.dart", "skill_sql.dart",
          "skills_engine.dart", "memory_reader.dart", "knowledge_reader.dart",
          "experience_reader.dart", "skill_reader.dart", "extraction_engine.dart",
          "extraction_classifier.dart", "extraction_deduplicator.dart",
          "extraction_service.dart", "extraction_conflicts.dart"]
if ORIG and ORIG.exists():
    for n in FROZEN:
        a, b = ORIG / "android_app/lib/brain" / n, BRAIN / n
        if a.exists():
            check(a.read_bytes() == b.read_bytes(), f"لم يتغير {n}")
    check(not any((ROOT / "android_app/lib/brain").glob("*migrations_b125*")),
          "لا ترحيلة جديدة")
    # لوحة مخ الوكيل: لا تغيير في home_screen إلا ما يخص التعلم المحلي
    import difflib
    old = src(ORIG / "android_app/lib/home_screen.dart").splitlines()
    new = HOME.splitlines()
    added = [l for l in difflib.unified_diff(old, new, lineterm="", n=0)
             if l.startswith(("+", "-")) and not l.startswith(("+++", "---"))]
    removed = [l for l in added if l.startswith("-")]
    check(not removed, "home_screen: لا حذف لأي سطر موجود")
    check(all(("Learn" in l or "learn" in l or "conversation_learning" in l
               or "ServerLearningSnapshot" in l or "isAlive" in l
               or l.strip("+ ").startswith(("//", "///", "final", "memories",
                   "experiences", "skills", "return", "readServer", "storage",
                   "isAutoLearn", "(await", "[for", "}", ")", "ConversationLearning",
                   "conversationId", "turnIndex", "userText", "assistantText",
                   "try", "catch", "await", "String", "int", "Future", "late",
                   "unawaited", "ConversationLearningCoordinator"))
               or l.strip("+ ") == "") for l in added),
          "home_screen: الإضافات كلها للتعلم المحلي")

# ======================================================================
# 2) إعادة تمثيل المنطق
# ======================================================================
def const(name, default):
    m = re.search(name + r"\s*=\s*([0-9.]+)", DEDUP)
    return float(m.group(1)) if m else default


JACC = const("jaccardThreshold", 0.7)
CONT = const("containmentThreshold", 0.9)
MINC = int(const("minContainmentTokens", 4))
STOP = {"the", "a", "an", "is", "are", "of", "to", "and", "in", "on", "it",
        "that", "this", "for", "with", "i", "my", "you", "be", "as", "at", "or"}


def norm(s):
    s = s.lower()
    s = re.sub("[ً-ٰٟـ]", "", s)
    s = re.sub("[أإآ]", "ا", s)
    s = s.replace("ى", "ي").replace("ة", "ه")
    s = re.sub(r"[^\w\s]|_", " ", s)
    return re.sub(r"\s+", " ", s).strip()


def toks(s):
    return {t for t in norm(s).split(" ") if len(t) >= 2 and t not in STOP}


def similar(a, b):
    na, nb = norm(a), norm(b)
    if not na or not nb:
        return False
    if na == nb:
        return True
    ta, tb = toks(a), toks(b)
    if not ta or not tb:
        return False
    inter = len(ta & tb)
    union = len(ta) + len(tb) - inter
    if union and inter / union >= JACC:
        return True
    small = min(len(ta), len(tb))
    return small >= MINC and inter / small >= CONT


# شظية SQL الحقيقية من Dart + SQLite
m = re.search(r"whereDisabled\s*=\s*r'''(.*?)'''", DISABLE, re.S)
WHERE_DISABLED = m.group(1)
db = sqlite3.connect(":memory:")
db.execute("create table skills(id text, metadata text)")
now = "2026-11-21T10:00:00.000Z"
pending = {"extraction": {"policy": "extractOnly"},
           "disabled": {"at": now, "reason": "awaiting_user_approval"}}
db.execute("insert into skills values('p', ?)", (json.dumps(pending),))
approved = {k: v for k, v in pending.items() if k != "disabled"}  # metadataWithoutDisabled
db.execute("insert into skills values('a', ?)", (json.dumps(approved),))
rows = dict(db.execute(f"select id, {WHERE_DISABLED} from skills").fetchall())
check(rows["p"] == 1 and rows["a"] == 0,
      "SQLite: المهارة بانتظار الموافقة معطّلة، وبعد «إعادة تفعيل» تصير نشطة")
check("metadataWithoutDisabled" in DISABLE
      and "out.remove(brainDisabledKey)" in DISABLE,
      "إعادة التفعيل الحالية تزيل الوسم كله فتكون هي الموافقة")


class Store:
    """نسخة مبسطة من المستودعات: صفوف نصية + فهرس الهوية."""

    def __init__(self):
        self.rows = {"memory": [], "knowledge": [], "experience": [], "skill": []}
        self.writes = 0

    def add(self, cat, item, **extra):
        self.rows[cat].append({"text": item["text"], "sources": {item["src"]},
                               **extra})
        self.writes += 1

    def merge(self, cat, row, item):
        if item["src"] not in row["sources"]:
            row["sources"].add(item["src"])
            self.writes += 1


def learn(turn_items, store, server, enabled=lambda: True, grace_toggle=None,
          server_ok=True, alive=True):
    """تسلسل المنسّق: إعداد -> مهلة -> إعداد -> الخادم -> استخلاص -> حفظ."""
    if not turn_items:
        return "empty"
    if not enabled():
        return "off"
    if grace_toggle:
        grace_toggle()
        if not enabled():
            return "off"
    if not alive:
        return "notReady"
    # C4: تعذّر الخادم = لا مقارنة (لا تخطي)
    pool = ({"memory": server["memories"], "knowledge": server["memories"],
             "experience": server["experiences"], "skill": server["skills"]}
            if server_ok else
            {"memory": [], "knowledge": [], "experience": [], "skill": []})
    rep = {"created": 0, "merged": 0, "onServer": 0, "skillsPending": 0}
    for it in turn_items:
        if any(similar(t, it["text"]) for t in pool[it["cat"]]):
            rep["onServer"] += 1
            continue
        hit = next((r for r in store.rows[it["cat"]]
                    if similar(r["text"], it["text"])), None)
        if hit:
            store.merge(it["cat"], hit, it)
            rep["merged"] += 1
        else:
            extra = {"disabled": True} if it["cat"] == "skill" else {}
            store.add(it["cat"], it, **extra)
            rep["created"] += 1
            if it["cat"] == "skill":
                rep["skillsPending"] += 1
    return rep


EMPTY = {"memories": [], "experiences": [], "skills": []}
T1 = [{"cat": "memory", "text": "المستخدم يفضل الوضع الداكن في كل تطبيقاته دائما", "src": "c1|h1"},
      {"cat": "knowledge", "text": "SQLite is a lightweight embedded database engine", "src": "c1|h2"},
      {"cat": "experience", "text": "Adding a lock fixed the migration that ran twice", "src": "c1|h3"},
      {"cat": "skill", "text": "Install Docker then run the image then check the logs", "src": "c1|h4"}]

# إعداد التعلم التلقائي
s = Store()
check(learn(T1, s, EMPTY, enabled=lambda: False) == "off" and s.writes == 0,
      "التعلم موقوف: لا يُحفظ شيء")
state = {"on": True}
s = Store()
check(learn(T1, s, EMPTY, enabled=lambda: state["on"],
            grace_toggle=lambda: state.update(on=False)) == "off" and s.writes == 0,
      "إيقاف التعلم أثناء مهلة الانتظار يوقف الحفظ")
s = Store()
r = learn(T1, s, EMPTY)
check(r["created"] == 4 and s.writes == 4, "التعلم مفعّل: تُحفظ العناصر الأربعة")
check(r["skillsPending"] == 1 and s.rows["skill"][0].get("disabled"),
      "المهارة الجديدة معطّلة بانتظار الموافقة")
check(all(not r_.get("disabled") for c in ("memory", "knowledge", "experience")
          for r_ in s.rows[c]),
      "الذكريات والمعرفة والتجارب غير معطّلة")

# التكرار محلياً: إعادة المعالجة نفسها وعبر محادثة أخرى
before = {c: len(v) for c, v in s.rows.items()}
r2 = learn(T1, s, EMPTY)
check(r2["created"] == 0 and r2["merged"] == 4 and
      {c: len(v) for c, v in s.rows.items()} == before and s.writes == 4,
      "إعادة معالجة المصدر نفسه: لا صفوف جديدة ولا كتابة (هوية المحادثة + البصمة)")
T2 = [dict(i, src="c2|" + i["src"].split("|")[1]) for i in T1]
r3 = learn(T2, s, EMPTY)
check(r3["created"] == 0 and r3["merged"] == 4
      and all(len(v) == before[c] for c, v in s.rows.items()),
      "المعلومة نفسها في محادثة أخرى تدمج مصدراً جديداً فقط")
check(all(len(r_["sources"]) == 2 for c in s.rows for r_ in s.rows[c]),
      "المصدران محفوظان في صف واحد")

# التكرار مع الخادم
server = {"memories": ["المستخدم يفضل الوضع الداكن في كل تطبيقاته دائما",
                       "SQLite is a lightweight embedded database engine"],
          "experiences": ["Adding a lock fixed the migration that ran twice"],
          "skills": ["Install Docker then run the image then check the logs"]}
s = Store()
r = learn(T1, s, server)
check(r["onServer"] == 4 and r["created"] == 0 and s.writes == 0,
      "ما عند الخادم لا يُحفظ محلياً (ذكرى ومعرفة وتجربة ومهارة)")
s = Store()
r = learn(T1, s, {"memories": ["شيء آخر تماما لا علاقة له بالتفضيلات"],
                  "experiences": [], "skills": []})
check(r["created"] == 4 and r["onServer"] == 0, "غير المشابه للخادم يُحفظ")
s = Store()
r = learn(T1, s, EMPTY, server_ok=False)
check(isinstance(r, dict) and r["created"] == 4 and s.writes > 0,
      "C4: تعذّر قراءة الخادم: يُحفظ كل شيء محلياً")
s = Store()
check(learn(T1, s, EMPTY, alive=False) == "notReady" and s.writes == 0,
      "الشاشة مغلقة: لا إعادة فتح للقاعدة ولا حفظ")
check(learn([], Store(), EMPTY) == "empty", "دور بلا نص: لا شيء")

# ======================================================================
print(f"\n{n_pass} OK, {len(fails)} FAIL")
sys.exit(1 if fails else 0)
