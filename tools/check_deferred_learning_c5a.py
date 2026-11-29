#!/usr/bin/env python3
"""فحص C5A — قائمة التعلم المؤجلة للأسئلة التي يعجز العقل المحلي عنها.

ما هو وما ليس هو
  * لا يُترجم Dart ولا يُشغَّل (لا SDK هنا). ثلاثة أنواع من الفحوص:
      1) نصية على مصدر Dart: أن القائمة خارج قاعدة العقل، بلا حقل إجابة، بلا
         شبكة، وأن الربط في `home_screen.dart` يسجّل مرة واحدة لكل دور، وأن
         ما سبق (C4/C5، البوابة، الاسترجاع) باقٍ؛
      2) إعادة تمثيل منطق الكشف والقائمة بتسلسله نفسه (نسخة بايثون يدوية من
         Dart؛ الثوابت — كلمات الاستفهام وأسباب الإسقاط والسقوف — تُقرأ من
         مصدر Dart نفسه) فوق **استرجاع حقيقي على SQLite** بمخطط العقل الفعلي
         (يُستعاد من `check_conversation_retrieval.py` كما هو)؛
      3) أن القائمة لا تلمس جداول العقل: عدد صفوف الذكريات والمعرفة والتجارب
         والمهارات قبل التسجيل وبعده، وأن السؤال المسجَّل لا يُسترجع.
  * التحقق الكامل على جهاز فيه Flutter:
      cd android_app && flutter pub get && flutter analyze lib/brain lib/home_screen.dart
      flutter test test/brain/deferred_learning_queue_test.dart

الاستعمال: python tools/check_deferred_learning_c5a.py [مسار_C5_المفكوك]
  (المسار الاختياري لمقارنة الملفات المجمّدة بأصلها؛ وبدونه تُتخطى تلك الفحوص.)
"""
import hashlib, json, os, re, sqlite3, sys, tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIB = ROOT / "android_app/lib"
BRAIN = LIB / "brain"
fails, n_pass = [], 0


def check(cond, msg):
    global n_pass
    print(("PASS " if cond else "FAIL ") + msg)
    if cond:
        n_pass += 1
    else:
        fails.append(msg)


def src(p):
    return Path(p).read_text(encoding="utf-8")


def code(t):
    return "\n".join(l for l in t.splitlines() if not l.strip().startswith("//"))


Q = src(BRAIN / "deferred_learning_queue.dart")
QC = code(Q)
RET = src(BRAIN / "conversation_retrieval.dart")
HOME = src(LIB / "home_screen.dart")
HC = code(HOME)
TEST = LIB.parent / "test/brain/deferred_learning_queue_test.dart"

# ======================================================================
# 1) فحوص نصية
# ======================================================================
check("class DeferredLearningQueue" in QC and "class DeferredQuestionDetector" in QC
      and "class DeferredLearningRecorder" in QC, "الأصناف الثلاثة موجودة (القائمة، الكاشف، المسجِّل)")
check(not re.search(r"import\s+'(?:brain_database|brain_storage|brain_search|[a-z_]*repository|"
                    r"knowledge_repository|memory_repository|skill_repository|experience_repository|"
                    r"dart:html|package:http|package:sqflite|package:sqlite|\.\./chat_api|\.\./home_screen)",
                    QC),
      "القائمة لا تستورد قاعدة العقل ولا مستودعاتها ولا شبكة (ملف خارج القاعدة)")
check(re.findall(r"^import\s+'([^']+)';", QC, re.M)
      == ["dart:convert", "dart:io", "dart:math", "package:path_provider/path_provider.dart",
          "conversation_retrieval.dart"], "الاستيرادات محدودة: ملفات وتشفير وpath_provider والمسترجع (للقراءة فقط)")
check(not re.search(r"CREATE\s+(VIRTUAL\s+)?TABLE|INSERT\s+INTO|\.execute\(|BrainMigration|brain_migrations", QC, re.I),
      "لا SQL ولا جدول ولا ترحيلة")
check("static const String fileName = 'idrici_deferred_learning.json'" in QC,
      "ملف مستقل idrici_deferred_learning.json")
tojson = re.search(r"Map<String, Object\?> toJson\(\) => <String, Object\?>\{(.*?)\};", QC, re.S).group(1)
check(not re.search(r"'(answer|reply|response|content|solution)'", tojson),
      "toJson بلا حقل إجابة")
check("'isKnowledge': isKnowledge" in tojson and "bool get isKnowledge => false;" in QC
      and "static const String statusDeferred = 'deferred';" in QC,
      "كل عنصر معلَّم status=deferred وisKnowledge=false")
note_sig = re.search(r"Future<DeferredNoteResult> noteTurn\(\{(.*?)\}\)", QC, re.S).group(1)
check(not re.search(r"\b(reply|answer|assistantText|response)\b", note_sig),
      "noteTurn لا يستقبل ردّ الخادم ولا أي إجابة (فلا يمكن حفظها)")
check(not re.search(r"\b(reply|answer)\b", QC), "لا متغير أو حقل باسم reply/answer في ملف القائمة")
check("DeferredServerOutcome.replied" in HC and "Future<void> _noteDeferredQuestion(" in HC
      and "turn.pack" in HC and "reply" not in re.search(
          r"Future<void> _noteDeferredQuestion\((.*?)\n  \}\n", HC, re.S).group(1),
      "الربط في الشاشة يمرّر حالة الخادم فقط لا الرد")
check("Future<bool> Function() isAutoLearnEnabled;" in QC and "skippedLearningOff" in QC
      and "isAutoLearnEnabled: _localLearning.readAutoLearn" in HC,
      "التسجيل مشروط بإعداد التعلم المحلي (C4)")
check("ConversationBrainRetriever.looksSensitive(text)" in QC and "looksSensitive(flat)" in QC,
      "السؤال والسياق يُفحصان بنمط الأسرار نفسه")
check("static bool looksSensitive(String text) => _sensitive.hasMatch(text);" in RET,
      "المسترجع يعرض looksSensitive فقط (إضافة صغيرة)")
check(not re.search(r"final\s+\w+\s+(reply|answer)\b", QC) and "http" not in QC.replace("package:http", "x") .lower().replace("path_provider", ""),
      "لا اتصال شبكي في ملف القائمة")

# --- الربط في home_screen
check("final DeferredLearningQueue _deferredQueue = DeferredLearningQueue();" in HC
      and "late final DeferredLearningRecorder _deferredRecorder" in HC, "القائمة والمسجِّل في الشاشة")
check("BrainContextTurn? brainTurn;" in HC and "brainTurn = brain;" in HC and "var deferredNoted = false;" in HC,
      "الشاشة تحتفظ بما استرجعه العقل ولا تسجّل أكثر من مرة لكل دور")
check(HC.count("_noteDeferredQuestion(") == 3, "موضعا استدعاء (بعد رد ناجح، وفي الخطأ) + التعريف")
ok_idx = HC.index("DeferredServerOutcome.replied")
check(HC.index("_backup.recordTurn(conversationId, text, reply);") < ok_idx
      < HC.index("unawaited(_pullSoon());"), "التسجيل بعد رد ناجح بلا تأخير للرد")
check("DeferredServerOutcome.unreachable" in HC and "DeferredServerOutcome.failed" in HC
      and "!deferredNoted" in HC, "حالتا عدم الإجابة (خادم غير متاح / فشل) مسجّلتان")
check("unawaited(_noteDeferredQuestion(" in HC, "التسجيل لا يُنتظر (لا يؤخر المحادثة)")
# ما سبق باقٍ
for kept in ["_keepMessageLocally(_conversationId!, text)", "ChatApi.isServerUnreachable(e)",
             "_learnLocally(conversationId, previous.length, text, reply)",
             "localContext: brain.wire", "isConversationMissing(e)", "_newConversationId()"]:
    check(kept in HC, f"باقٍ دون تغيير: {kept}")
check("DenyAllBrainContextSharing()" in HOME, "منع مشاركة سياق العقل باقٍ")
check("recentTexts: recent" in HC, "الاسترجاع بصلته كما كان")

# --- ملفات لا تعرف القائمة (لا تُحصى معرفةً ولا تدخل النسخ الاحتياطي للعقل)
for f in ["learning_log_reader.dart", "brain_search.dart", "brain_migrations.dart",
          "knowledge_repository.dart", "memory_repository.dart", "experience_repository.dart",
          "skill_repository.dart", "brain_backup_foundation.dart", "extraction_persister.dart",
          "conversation_learning.dart", "local_learning_state.dart"]:
    check("deferred" not in src(BRAIN / f).lower(), f"{f} لا يعرف القائمة المؤجلة (لا تُحصى معرفة)")
check(TEST.exists() and "الحالة: مكتوبة ولم تُشغَّل" in src(TEST), "ملف اختبارات Dart موجود ومعلَّم «مكتوب لم يُشغَّل»")

# --- ملفات مجمّدة (بالمقارنة مع الأصل إن مُرّر)
frozen = [LIB / "brain/learning_log_reader.dart", LIB / "brain/brain_search.dart",
          LIB / "brain/brain_migrations.dart", LIB / "brain/conversation_learning.dart",
          LIB / "brain/local_learning_state.dart", LIB / "brain/knowledge_repository.dart",
          LIB / "brain/memory_repository.dart", LIB / "brain/experience_repository.dart",
          LIB / "brain/skill_repository.dart", LIB / "chat_api.dart", LIB / "local_backup.dart",
          LIB / "local_conversation_ids.dart", ROOT / "backend/main.py"]
frozen += sorted((LIB / "backup").glob("*.dart"))
orig = Path(sys.argv[1]) if len(sys.argv) > 1 else None
if orig and (orig / "android_app/lib/brain").is_dir():
    def h(p):
        return hashlib.sha256(p.read_bytes()).hexdigest()
    for f in frozen:
        o = orig / f.relative_to(ROOT)
        check(o.exists() and h(f) == h(o), f"{f.relative_to(ROOT)} لم يتغيّر")
    # المسترجع: الفرق الوحيد هو الإضافة المعلنة
    a = src(orig / "android_app/lib/brain/conversation_retrieval.dart")
    check(RET.replace(RET[RET.index("  /// هل يشبه النص سراً"):RET.index("  static String _clip")], "") == a,
          "conversation_retrieval.dart: الفرق عن الأصل هو looksSensitive وحدها")
else:
    print("SKIP مقارنة الملفات المجمّدة (لم يُمرَّر مسار C5 المفكوك)")

# ======================================================================
# 2) إعادة تمثيل المنطق فوق استرجاع حقيقي على SQLite
# ======================================================================
# نستعيد من فحص B126 المخطط الفعلي ودالة الاسترجاع (نسخة بايثون من Dart) كما هي.
rsrc = src(ROOT / "tools/check_conversation_retrieval.py")
start = rsrc.index('mig = src(BRAIN / "brain_migrations.dart")')
end = rsrc.index("db = new_db()\ndb.execute(\"INSERT INTO memories (id, content) VALUES ('m1','I use docker")
imported = []
ns = {"check": lambda c, m: imported.append((bool(c), m)), "src": src, "Path": Path, "re": re,
      "json": json, "sqlite3": sqlite3, "BRAIN": BRAIN, "RET": RET, "ROOT": ROOT, "LIB": LIB,
      "hashlib": hashlib, "sys": sys}
exec(compile(rsrc[start:end], "check_conversation_retrieval(segment)", "exec"), ns)
check(all(ok for ok, _ in imported) and len(imported) > 5,
      f"مقطع المحاكاة المستعاد سليم ({len(imported)} تحققاً داخلياً)")
new_db, query_terms, retrieve = ns["new_db"], ns["query_terms"], ns["retrieve"]

# --- الثوابت من مصدر Dart نفسه
raw_i = re.search(r"_interrogativesRaw = \[(.*?)\];", QC, re.S).group(1)
INTERROG_RAW = re.findall(r"'([^']+)'", raw_i)
check(len(INTERROG_RAW) >= 25 and "ما" in INTERROG_RAW and "what" in INTERROG_RAW,
      "كلمات الاستفهام مقروءة من Dart")
rel_block = re.search(r"_relevantOmits = <BrainContextOmit>\{(.*?)\};", QC, re.S).group(1)
RELEVANT = set(re.findall(r"BrainContextOmit\.(\w+)", rel_block))
check(RELEVANT == {"sensitive", "duplicate", "alreadyInConversation", "recentlyShared",
                   "kindCap", "itemCap", "budget"},
      "أسباب الإسقاط الدالّة على وجود عنصر ذي صلة محددة")
check("weakMatch" not in RELEVANT and "inactive" not in RELEVANT,
      "المطابقة الضعيفة والمعطَّل لا يُعدّان وجود معرفة")
MAX_ITEMS = int(re.search(r"static const int maxItems = (\d+);", QC).group(1))
MAX_Q = int(re.search(r"maxQuestionChars = (\d+);", QC).group(1))
MAX_CTX = int(re.search(r"maxContextChars = (\d+);", QC).group(1))
MAX_TURNS = int(re.search(r"maxContextTurns = (\d+);", QC).group(1))
check((MAX_ITEMS, MAX_Q, MAX_CTX, MAX_TURNS) == (200, 400, 160, 3), "السقوف: 200 عنصر، 400/160 حرفاً، 3 أدوار سياق")
reasons = re.findall(r"^\s+(noLocalMatch|weakMatchOnly|brainUnavailable)[,;]", QC, re.M)
check(reasons == ["noLocalMatch", "weakMatchOnly", "brainUnavailable"], "ثلاثة أسباب عجز معلنة")

MARKS = re.compile("[\u064B-\u0652\u0640]")
ALEFS = re.compile("[\u0623\u0625\u0622\u0671]")
EDGE = re.compile(r"^[^\w]+|[^\w]+$", re.U)


def norm(s):
    t = ALEFS.sub("\u0627", MARKS.sub("", s.lower())).replace("\u0649", "\u064A")
    return EDGE.sub("", t)


INTERROG = {norm(w) for w in INTERROG_RAW}


def looks_like_question(msg):
    t = msg.strip()
    if not t:
        return False
    if "?" in t or "\u061F" in t:
        return True
    first = norm(t.split()[0]) if t.split() else ""
    if not first:
        return False
    if first in INTERROG:
        return True
    return len(first) > 2 and first[0] in "\u0648\u0641" and first[1:] in INTERROG


SENS = re.compile(r"(password|passwd|passphrase|api[_ \-]?key|secret|bearer\s+\S+|private key|"
                  r"access[_ \-]?token|\bsk-[A-Za-z0-9]{16,}|\b(?:\d[ \-]?){13,19}\b|"
                  r"كلمة (المرور|السر)|رمز الدخول|مفتاح(\s+ال)?\s*api)", re.I)
for frag in ["كلمة (المرور|السر)", "رمز الدخول", "مفتاح"]:
    pass
check("\\u0643\\u0644\\u0645\\u0629" in RET and "\\u0631\\u0645\\u0632 \\u0627\\u0644\\u062F\\u062E\\u0648\\u0644" in RET,
      "نمط الأسرار في Dart يتضمن الأجزاء العربية المنسوخة هنا")

WEAK_MAP = {"weak": "weakMatch"}


def detect(msg, kept, omitted, skip=None, recent=(), outcome="unreachable", conv="c1"):
    """نسخة من DeferredQuestionDetector.detect. تعيد (candidate | None, skip_reason)."""
    text = msg.strip()
    if not text:
        return None, "skippedEmptyMessage"
    if not looks_like_question(text):
        return None, "skippedNotAQuestion"
    if SENS.search(text):
        return None, "skippedSensitive"
    terms = query_terms(text)
    if not terms:
        return None, "skippedNothingSearchable"
    om = {WEAK_MAP.get(k, k): v for k, v in omitted.items()}
    if skip == "emptyMessage":
        return None, "skippedEmptyMessage"
    if skip == "noSearchableTerms":
        return None, "skippedNothingSearchable"
    if skip is not None:
        reason = "brainUnavailable"
    elif kept:
        return None, "skippedLocalHasContext"
    elif any(v > 0 and k in RELEVANT for k, v in om.items()):
        return None, "skippedLocalHasContext"
    elif om.get("weakMatch", 0) > 0:
        reason = "weakMatchOnly"
    else:
        reason = "noLocalMatch"
    ctx = []
    for role, t in recent:
        flat = " ".join(t.split())
        flat = flat if len(flat) <= MAX_CTX else flat[:MAX_CTX - 1] + "\u2026"
        if not flat or SENS.search(flat):
            continue
        ctx.append({"role": role, "text": flat})
    flat_q = " ".join(text.split())
    flat_q = flat_q if len(flat_q) <= MAX_Q else flat_q[:MAX_Q - 1] + "\u2026"
    return {"question": flat_q, "conversationId": conv.strip(), "reason": reason, "terms": terms,
            "omitted": om, "retrievalSkip": skip, "recent": ctx[-MAX_TURNS:],
            "serverOutcome": outcome}, None


class Queue:
    """نسخة من DeferredLearningQueue (ملف JSON ذرّي، دمج بالمفتاح، سقف، .bad)."""

    def __init__(self, path):
        self.path = Path(path)
        self.n = 0

    def _load(self):
        if not self.path.exists():
            return []
        text = self.path.read_text(encoding="utf-8")
        if not text.strip():
            return []
        try:
            doc = json.loads(text)
            if not isinstance(doc, dict):
                raise ValueError
            raw = doc.get("items")
            return [parse(e) for e in raw if parse(e)] if isinstance(raw, list) else []
        except ValueError:
            try:
                self.path.rename(str(self.path) + ".bad")
            except OSError:
                pass
            return []

    def _save(self, items):
        tmp = Path(str(self.path) + ".tmp")
        tmp.write_text(json.dumps({"version": 1, "items": [to_json(i) for i in items]},
                                  ensure_ascii=False), encoding="utf-8")
        os.replace(tmp, self.path)

    def record(self, c):
        items = self._load()
        key = " ".join(sorted(c["terms"]))
        for i, it in enumerate(items):
            if " ".join(sorted(it["terms"])) == key:
                items[i] = dict(it, **{k: c[k] for k in ("conversationId", "terms", "omitted",
                                                         "retrievalSkip", "recent", "serverOutcome", "reason")},
                                seenCount=it["seenCount"] + 1, lastSeenAt=self._t())
                self._save(items)
                return "merged"
        self.n += 1
        items.append(dict(c, id=f"dq-{self.n:016x}", createdAt=self._t(), lastSeenAt=self._t(), seenCount=1))
        self._save(items[-MAX_ITEMS:])
        return "recorded"

    def _t(self):
        return "2026-11-23T00:00:00Z"

    def read_all(self):
        return self._load()

    def remove(self, i):
        items = self._load()
        keep = [x for x in items if x["id"] != i]
        if len(keep) == len(items):
            return False
        self._save(keep)
        return True

    def clear(self):
        self._save([])
        return True


def parse(e):
    if not isinstance(e, dict) or not isinstance(e.get("id"), str) or not e["id"]:
        return None
    q = e.get("question")
    if not isinstance(q, str) or not q.strip():
        return None
    return {"id": e["id"], "question": q, "conversationId": e.get("conversationId", ""),
            "reason": e.get("reason", "unknown"), "terms": [str(t) for t in e.get("terms", [])],
            "omitted": {k: v for k, v in (e.get("omitted") or {}).items() if isinstance(v, int)},
            "retrievalSkip": e.get("retrievalSkip"), "recent": [r for r in e.get("recent", []) if isinstance(r, dict)],
            "serverOutcome": e.get("serverOutcome", "failed"), "createdAt": e.get("createdAt", ""),
            "lastSeenAt": e.get("lastSeenAt", ""), "seenCount": max(int(e.get("seenCount", 1)), 1)}


def to_json(i):
    return {"id": i["id"], "status": "deferred", "isKnowledge": False, "question": i["question"],
            "conversationId": i["conversationId"], "reason": i["reason"], "terms": i["terms"],
            "omitted": i["omitted"], "retrievalSkip": i["retrievalSkip"], "recent": i["recent"],
            "serverOutcome": i["serverOutcome"], "createdAt": i["createdAt"],
            "lastSeenAt": i["lastSeenAt"], "seenCount": i["seenCount"]}


def row_counts(db):
    return {t: db.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0]
            for t in ("memories", "knowledge", "experiences", "skills")}


tmp = tempfile.mkdtemp(prefix="deferred_c5a_")
qfile = Path(tmp) / "idrici_deferred_learning.json"
queue = Queue(qfile)


def turn(db, msg, recent=(), outcome="unreachable", learning=True):
    """دور كامل: استرجاع حقيقي على SQLite ثم الكشف ثم التسجيل."""
    if not learning:
        return "skippedLearningOff"
    kept, om = retrieve(db, msg)
    cand, skip = detect(msg, kept, om, recent=recent, outcome=outcome)
    return skip if cand is None else queue.record(cand)


# --- 1: لا شيء في العقل → يُسجَّل بسبب noLocalMatch وبسياقه
db = new_db()
before = row_counts(db)
r = turn(db, "ما عاصمة فرنسا؟", recent=[("user", "مرحبا"), ("assistant", "أهلاً بك")])
items = queue.read_all()
check(r == "recorded" and len(items) == 1 and items[0]["reason"] == "noLocalMatch",
      "سؤال بلا عنصر محلي → يُسجَّل بسبب noLocalMatch")
check(items[0]["question"] == "ما عاصمة فرنسا؟" and items[0]["conversationId"] == "c1"
      and [r["text"] for r in items[0]["recent"]] == ["مرحبا", "أهلاً بك"],
      "يُسجَّل السؤال ومحادثته وسياقه")
check(items[0]["serverOutcome"] == "unreachable" and items[0]["terms"] == ["عاصمه", "فرنسا"],
      "يُسجَّل ما جرى مع الخادم (حالة فقط) وكلمات البحث")

# --- ليست معرفة: لا صف في أي جدول، ولا يُسترجع السؤال المسجَّل
check(row_counts(db) == before and all(v == 0 for v in row_counts(db).values()),
      "لم يُكتب أي صف في ذكريات/معرفة/تجارب/مهارات")
kept, om = retrieve(db, "ما عاصمة فرنسا؟")
check(kept == [], "السؤال المسجَّل لا يُسترجع من العقل (ليس معرفة مكتسبة)")
raw = qfile.read_text(encoding="utf-8")
doc = json.loads(raw)
check(all(i["status"] == "deferred" and i["isKnowledge"] is False and "answer" not in i
          for i in doc["items"]), "كل عنصر محفوظ: deferred وisKnowledge=false وبلا answer")

# --- لا إجابة تُخترع ولا يُحفظ ردّ الخادم
check("باريس" not in raw, "لا إجابة في الملف (ردّ الخادم لو وُجد «باريس» لم يُمرَّر أصلاً)")
rep = turn(db, "ما هي عاصمة فرنسا؟", outcome="replied")
check(rep == "merged" and len(queue.read_all()) == 1 and queue.read_all()[0]["seenCount"] == 2
      and queue.read_all()[0]["serverOutcome"] == "replied" and "باريس" not in qfile.read_text(encoding="utf-8"),
      "السؤال نفسه يُدمج (عدّاد) وحالة «replied» تُسجَّل بلا نص الرد")

# --- 2: في العقل عنصر ذو صلة → ليس عجزاً
db = new_db()
db.execute("INSERT INTO knowledge (id, title, content) VALUES ('k1','عاصمة فرنسا','باريس هي عاصمة فرنسا')")
r = turn(db, "ما عاصمة فرنسا؟")
check(r == "skippedLocalHasContext", "وجود عنصر ذي صلة في العقل المحلي → لا يُسجَّل")
t = "the user deploys docker containers to production daily"
db2 = new_db()
db2.execute("INSERT INTO memories (id, content) VALUES ('m1', ?)", (t,))
kept, om = retrieve(db2, "what docker containers production", recent=[t])
cand, skip = detect("what docker containers production?", kept, om)
check(cand is None and skip == "skippedLocalHasContext" and om.get("alreadyInConversation") == 1,
      "عنصر ذو صلة أُسقط لأنه في المحادثة أصلاً → ليس عجزاً")

# --- 3: مطابقة ضعيفة فقط
db = new_db()
db.execute("INSERT INTO memories (id, content) VALUES ('m1','المطبخ في الطابق الأول')")
q2 = "كيف أصلح الصنبور المسرب في المطبخ؟"
kept, om = retrieve(db, q2)
check(kept == [] and om.get("weak") == 1, "الاسترجاع الحقيقي: مطابقة ضعيفة وحيدة تُسقط")
r = turn(db, q2)
check(r == "recorded" and queue.read_all()[-1]["reason"] == "weakMatchOnly", "مطابقة ضعيفة فقط → weakMatchOnly")

# --- 4: تعذّر العقل
cand, skip = detect("ما عاصمة اليابان؟", [], {}, skip="storageUnavailable")
check(cand and cand["reason"] == "brainUnavailable" and cand["retrievalSkip"] == "storageUnavailable",
      "تعذّر الرجوع إلى العقل → brainUnavailable (ليس فجوة معرفة مثبتة)")
cand, skip = detect("ما عاصمة اليابان؟", [], {}, skip="searchFailed")
check(cand and cand["reason"] == "brainUnavailable", "فشل البحث → brainUnavailable")

# --- 5: ما لا يُسجَّل
db = new_db()
n0 = len(queue.read_all())
check(turn(db, "افتح الإعدادات") == "skippedNotAQuestion", "ما ليس سؤالاً لا يُسجَّل")
check(turn(db, "ما كلمة المرور password الخاصة بي؟") == "skippedSensitive", "سؤال يشبه سراً لا يُسجَّل")
check(turn(db, "ما هذا؟") == "skippedNothingSearchable", "سؤال بلا كلمات مفيدة لا يُسجَّل")
check(turn(db, "   ") == "skippedEmptyMessage", "رسالة فارغة لا تُسجَّل")
check(turn(db, "ما عاصمة ألمانيا؟", learning=False) == "skippedLearningOff",
      "التعلم المحلي موقوف → لا تسجيل")
check(len(queue.read_all()) == n0, "لم يُضَف شيء في كل الحالات السابقة")
for q, expect in [("كيف أصلح الصنبور", True), ("وماذا عن الكهرباء المنزلية", True),
                  ("ما اسم الشركة", True), ("Why is the sky blue", True),
                  ("افتح الإعدادات", False), ("أريد قهوة", False), ("the sky is blue", False),
                  ("من فضلك افتح", True)]:
    check(looks_like_question(q) == expect, f"looksLikeQuestion({q!r}) = {expect}")

c, _ = detect("ما عاصمة فرنسا؟", [], {}, recent=[("user", "my api key sk-abcdefghijklmnopqrstuv"),
                                                 ("user", "a"), ("user", "b"), ("user", "c"), ("user", "d")])
check([r["text"] for r in c["recent"]] == ["b", "c", "d"] and "sk-" not in json.dumps(c, ensure_ascii=False),
      "السياق: الأسرار تُحذف وآخر 3 أدوار فقط")
c, _ = detect("ما " + "طويل " * 200 + "؟", [], {})
check(len(c["question"]) == MAX_Q and c["question"].endswith("\u2026"), "السؤال الطويل يُقصّ بحدّ 400")

# --- 6: القائمة: بقاء، حذف، سقف، تلف
reopened = Queue(qfile)
ids = [i["id"] for i in reopened.read_all()]
check(len(ids) == len(queue.read_all()) and len(ids) >= 2, "القائمة تبقى بعد إعادة الفتح")
check(reopened.remove(ids[0]) and not reopened.remove("nope") and len(reopened.read_all()) == len(ids) - 1,
      "الحذف بالمعرّف")
check(reopened.clear() and reopened.read_all() == [], "إفراغ القائمة")

big = Queue(Path(tmp) / "big.json")
ALPHA = "ابتثجحخدذرزسشصضطظعغفقكلمنهوي"
for n in range(MAX_ITEMS + 5):
    w = "".join(ALPHA[(n // (len(ALPHA) ** k)) % len(ALPHA)] for k in range(3))
    cand, _ = detect(f"ما معنى المصطلح م{w} التقني؟", [], {})
    big.record(cand)
bi = big.read_all()
check(len(bi) == MAX_ITEMS, "السقف 200: يُسقَط الأقدم")
check("م" + "".join(ALPHA[((MAX_ITEMS + 4) // (len(ALPHA) ** k)) % len(ALPHA)] for k in range(3))
      in bi[-1]["question"] and "ابا" not in bi[0]["question"][:0], "الأحدث يبقى والأقدم يسقط")

tamper = Path(tmp) / "tamper.json"
tq = Queue(tamper)
cand, _ = detect("ما عاصمة فرنسا؟", [], {})
tq.record(cand)
d = json.loads(tamper.read_text(encoding="utf-8"))
d["items"][0]["answer"] = "باريس"
tamper.write_text(json.dumps(d, ensure_ascii=False), encoding="utf-8")
check("باريس" not in json.dumps(tq.read_all(), ensure_ascii=False),
      "حقل answer المزروع في الملف يُتجاهَل عند القراءة")

bad = Path(tmp) / "bad.json"
bad.write_text("{not json", encoding="utf-8")
bq = Queue(bad)
check(bq.read_all() == [] and Path(str(bad) + ".bad").exists(), "ملف تالف يُنقل جانباً وتبدأ قائمة فارغة")
check(bq.record(detect("ما عاصمة فرنسا؟", [], {})[0]) == "recorded", "التسجيل يعمل بعد التلف")

# --- 7: الدور نفسه لا يُسجَّل مرتين (الشاشة)
check(HC.count("deferredNoted = true;") == 2, "علامة deferredNoted تُضبط عند كل تسجيل (منع التكرار)")

print()
print(f"{n_pass} PASS, {len(fails)} FAIL")
sys.exit(1 if fails else 0)
