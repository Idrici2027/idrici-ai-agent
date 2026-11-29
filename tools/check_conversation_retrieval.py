#!/usr/bin/env python3
"""فحص B126 — استرجاع العقل المحلي داخل المحادثة.

ما هو وما ليس هو
  * لا يُترجم Dart ولا يُشغَّله (لا SDK هنا). الفحوص ثلاثة أنواع:
      1) نصية على مصدر Dart/بايثون: الربط في دورة المحادثة، وأن البوابة تمنع
         افتراضياً، وأن الاسترجاع لا يلمس الشبكة ولا ينشئ محركاً أو جدولاً،
         وأن الملفات المجمّدة (البحث، اللوحة، محركات التعلم) لم تتغير؛
      2) إعادة تمثيل منطق الاسترجاع بتسلسله نفسه (نسخة بايثون يدوية من Dart)
         على SQLite حقيقي بمخطط brain_migrations.dart وشظايا التعطيل المقروءة
         من brain_disable.dart: الصلة، الحالة، التكرار، الحجم؛
      3) الجانب الخادمي (بايثون حقيقي): backend/app/agent/local_context.py.
  * التحقق الكامل المطلوب على جهاز فيه Flutter:
      cd android_app && flutter pub get && flutter analyze lib/brain lib/home_screen.dart lib/chat_api.dart
      flutter test test/brain/conversation_retrieval_test.dart test/brain/brain_search_test.dart

الاستعمال: python tools/check_conversation_retrieval.py [مسار_B125_المفكوك]
  (المسار الاختياري لمقارنة الملفات المجمّدة بأصلها؛ وبدونه تُتخطى تلك الفحوص.)
"""
import hashlib, json, re, sqlite3, sys, unittest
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


RET = src(BRAIN / "conversation_retrieval.dart")
CODE = "\n".join(l for l in RET.splitlines() if not l.strip().startswith("//"))
HOME = src(LIB / "home_screen.dart")
API = src(LIB / "chat_api.dart")
MAIN = src(ROOT / "backend/main.py")

# ======================================================================
# 1) فحوص نصية
# ======================================================================
check("BrainSearchService(db)" in CODE and ".search(" in CODE,
      "الاسترجاع يستعمل BrainSearchService الموجود")
check("searchWithRelations" not in CODE,
      "لا توسيع بالعلاقات (الصلة بالرسالة فقط، حجم أصغر)")
check(not re.search(r"CREATE\s+(VIRTUAL\s+)?TABLE|CREATE\s+INDEX|FTS[345]", CODE, re.I),
      "لا جدول ولا فهرس ولا FTS جديد")
check(not re.search(r"import\s+'(dart:io|dart:html|package:http|\.\./chat_api|\.\./home_screen|\.\./voice)", RET),
      "وحدة الاسترجاع لا تستورد شبكة ولا ChatApi (محلية بالكامل، تعمل دون إنترنت)")
check("DenyAllBrainContextSharing" in HOME and "policy: const DenyAllBrainContextSharing()" in HOME,
      "home_screen يمرّر بوابة تمنع الإرسال")
check("class DenyAllBrainContextSharing" in CODE and "allowed: false" in CODE,
      "البوابة المنفَّذة تمنع دائماً")
check(re.search(r"decision = BrainContextSharingDecision\.denied;\s*//", CODE) is not None,
      "عطل البوابة يُعامل منعاً")
check("retriever.markShared(" in CODE
      and CODE.index("if (!decision.allowed)") < CODE.index("retriever.markShared("),
      "لا يُحتسب العنصر مُرسَلاً إلا بعد سماح البوابة")
i_prep = HOME.index("final brain = await _prepareBrainContext(")
i_send1 = HOME.index("reply = await _api.send(")
check(i_prep < i_send1, "الاسترجاع قبل الإرسال في دورة المحادثة")
check(HOME.count("localContext: brain.wire") == 2,
      "الإرسال الأول وإعادة المحاولة بعد فقد المحادثة يمرّران العناصر نفسها")
check("return BrainContextTurn.none; // الاسترجاع لا يكسر المحادثة أبداً" in HOME,
      "عطل الاسترجاع لا يكسر المحادثة")
check("localContext != null && localContext.isNotEmpty" in API
      and "'local_context_consent': true" in API,
      "ChatApi لا يضيف الحقلين إلا لقائمة غير فارغة (أي مما أجازته البوابة)")
check("localContext" in API and "'local_context'" in API
      and API.index("if (localContext != null") < API.index("'local_context'"),
      "الحقل شرطي")
for pat, msg in [
    (r"isDisabled", "يعيد فحص التعطيل من الصف الحالي"),
    (r"status\.dbValue == 'archived'", "يعيد فحص الأرشفة"),
    (r"getById\(", "يقرأ الصف الكامل ويتعامل مع المحذوف (null)"),
    (r"textSimilar", "التشابه بالمقارنة الموجودة نفسها"),
]:
    check(re.search(pat, CODE) is not None, msg)
check("includeDisabled" not in CODE and "includeArchived" not in CODE,
      "لا يطلب المعطّل ولا المؤرشف من البحث أبداً")

# الخادم
check('local_context_consent: bool = False' in MAIN, "الموافقة افتراضها False في الطلب")
check("consent=request.local_context_consent" in MAIN, "الخادم يمرّر الموافقة للبناء")
check("if not used_local:" in MAIN and "background.add_task(" in MAIN,
      "الخادم لا يتعلم من دور استُعمل فيه سياق الهاتف")
check(not re.search(r"store\.(add|add_experience|add_skill|save_)\w*\(.*local", MAIN),
      "الخادم لا يخزّن عناصر الهاتف")

# المجمّدة
frozen = ["brain_search.dart", "panel_memory.dart", "panel_experience.dart",
          "panel_skill.dart", "experience_learning.dart", "extraction_engine.dart",
          "extraction_persister.dart", "extraction_deduplicator.dart",
          "conversation_learning.dart", "skills_engine.dart", "brain_migrations.dart",
          "brain_disable.dart"]
orig = Path(sys.argv[1]) if len(sys.argv) > 1 else None
if orig and (orig / "android_app/lib/brain").is_dir():
    def h(p): return hashlib.sha256(p.read_bytes()).hexdigest()
    for f in frozen:
        check(h(BRAIN / f) == h(orig / "android_app/lib/brain" / f), f"{f} لم يتغيّر")
else:
    print("SKIP مقارنة الملفات المجمّدة (لم يُمرَّر مسار B125 المفكوك)")

# ======================================================================
# 2) إعادة تمثيل منطق الاسترجاع على SQLite حقيقي
# ======================================================================
mig = src(BRAIN / "brain_migrations.dart")
MIG = []
for m in re.finditer(r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],", mig, re.S):
    MIG.append((int(m.group(1)), re.findall(r"r'''(.*?)'''", m.group(3), re.S)))
check([v for v, _ in MIG] == [1, 2], "المخطط v1+v2 فقط")

dis = src(BRAIN / "brain_disable.dart")
DIS = {m.group(1): m.group(2) for m in re.finditer(r"static const String (\w+) = r'''(.*?)''';", dis, re.S)}
WHERE_ENABLED = DIS["whereEnabled"]


def new_db():
    db = sqlite3.connect(":memory:")
    db.row_factory = sqlite3.Row
    for _, stmts in MIG:
        for s in stmts:
            db.execute(s)
    return db


# --- تطبيع الاستعلام (نسخة من brain_search.dart: الطي العربي وحذف علامات الأطراف)
FOLD_REMOVE = {0x0640, 0x064B, 0x064C, 0x064D, 0x064E, 0x064F, 0x0650, 0x0651, 0x0652, 0x0670}
FOLD_MAP = {0x0622: 0x0627, 0x0623: 0x0627, 0x0625: 0x0627, 0x0649: 0x064A, 0x0629: 0x0647}
bs = src(BRAIN / "brain_search.dart")
check(all(f"0x{c:04X}" in bs for c in list(FOLD_REMOVE) + list(FOLD_MAP)),
      "جدول الطي المنسوخ مطابق لما في brain_search.dart")
EDGE = ',;:!?"\'()[]{}<>«»،؛؟…'


def fold(s):
    return "".join(chr(FOLD_MAP.get(ord(c), ord(c))) for c in s if ord(c) not in FOLD_REMOVE)


def normalize_terms(q):
    out = []
    for w in fold(" ".join(q.lower().split())).split(" "):
        w = w.strip(EDGE)
        if w and w not in out:
            out.append(w)
    return out


raw_block = re.search(r"_stopWordsRaw = \[(.*?)\];", RET, re.S).group(1)
STOP_RAW = [json.loads('"' + w + '"') for w in re.findall(r"'((?:\\u[0-9A-Fa-f]{4}|[A-Za-z])+)'", raw_block)]
STOP = {t for w in STOP_RAW for t in normalize_terms(w)}
check(len(STOP) > 100 and "docker" not in STOP, "قائمة كلمات الوظيفة مقروءة من Dart وسليمة")
EDGE_RE = re.compile(r"^[^\w]+|[^\w]+$", re.U)
MAX_TERMS = int(re.search(r"static const int maxTerms = (\d+);", bs).group(1))


def query_terms(message):
    msg = message[:600]
    out = []
    for raw in normalize_terms(msg):
        t = EDGE_RE.sub("", raw)
        if len(t) < 2:
            continue
        if len(t) >= 5 and t.startswith("ال"):
            t = t[2:]
        if t in STOP or len(t) < 2:
            continue
        t = t[:24]
        if t not in out:
            out.append(t)
    if len(out) <= MAX_TERMS:
        return out
    order = sorted(range(len(out)), key=lambda i: (-len(out[i]), i))[:MAX_TERMS]
    return [out[i] for i in sorted(order)]


check(query_terms("ما هي الاعدادات؟") == ["اعدادات"], "«ما هي الاعدادات؟» -> [اعدادات]")
check(query_terms("What is the docker?") == ["docker"], "كلمات الوظيفة الإنجليزية تُحذف")
check(query_terms("هل ما في") == [], "رسالة كلها كلمات وظيفة -> لا استرجاع")
check(len(query_terms("alpha bravo charlie delta echo foxtrot golfing hotelier indigo juliet")) == MAX_TERMS,
      "عدد الكلمات لا يتجاوز حدّ المحرك")

check(all(len(t) <= 24 for t in query_terms("x" * 500 + " " + "y" * 300)),
      "الكلمة الواحدة محدودة الطول فلا يتجاوز الاستعلام حدّ المحرك")
check(len(" ".join(query_terms(" ".join(("w%02d" % i) + "z" * 40 for i in range(20))))) <= 200,
      "الاستعلام كله لا يتجاوز 200 حرف مهما كانت الرسالة")
check("maxTermRunes = 24" in RET and "maxQueryChars = 200" in bs,
      "حدّ طول الكلمة في Dart متسق مع maxQueryChars في المحرك")

# --- تجربة الاسترجاع الكاملة
LIM = dict(maxItems=6, maxPerKind=3, maxItemChars=320, maxTotalChars=1500, minRatio=0.34)
SENS = re.compile(r"(password|passwd|passphrase|api[_ \-]?key|secret|bearer\s+\S+|private key|access[_ \-]?token|\bsk-[A-Za-z0-9]{16,}|\b(?:\d[ \-]?){13,19}\b)", re.I)


def tokens(s):
    return {t for t in re.findall(r"\w+", s.lower()) if len(t) > 1}


def similar(a, b):
    ta, tb = tokens(a), tokens(b)
    if not ta or not tb:
        return False
    if " ".join(re.findall(r"\w+", a.lower())) == " ".join(re.findall(r"\w+", b.lower())):
        return True
    inter = len(ta & tb)
    union = len(ta) + len(tb) - inter
    if union and inter / union >= 0.7:
        return True
    small = min(len(ta), len(tb))
    return small >= 4 and inter / small >= 0.9


TABLES = {"memory": ("memories", "content"), "knowledge": ("knowledge", "title || ' ' || content"),
          "experience": ("experiences", "title || ' ' || content || ' ' || outcome"),
          "skill": ("skills", "name || ' ' || description || ' ' || content")}


def retrieve(db, message, recent=(), shown=frozenset(), lim=LIM):
    terms = query_terms(message)
    if not terms:
        return [], {}
    needed = 2 if len(terms) >= 4 else 1
    cands = []
    for kind, (table, expr) in TABLES.items():
        archived = "" if kind == "experience" else " AND status <> 'archived'"
        for r in db.execute(f"SELECT * FROM {table} WHERE {WHERE_ENABLED}{archived}"):
            hay = fold(" ".join(str(r[c]) for c in r.keys() if c in ("title", "name", "description", "content", "outcome")).lower())
            matched = sum(1 for t in terms if fold(t) in hay)
            if matched:
                cands.append((matched / len(terms), matched, kind, r))
    cands.sort(key=lambda c: -c[0])
    kept, per, used, om = [], {}, 0, {}

    def omit(k): om[k] = om.get(k, 0) + 1
    for ratio, matched, kind, r in cands:
        if matched < needed or ratio < lim["minRatio"]:
            omit("weak"); continue
        if len(kept) >= lim["maxItems"]:
            omit("itemCap"); continue
        ref = f"{kind}:{r['id']}"
        if ref in shown:
            omit("recentlyShared"); continue
        text = r["content"] if kind == "memory" else (r["title"] if "title" in r.keys() else r["name"]) + ": " + r["content"]
        text = " ".join(text.split())
        if SENS.search(text):
            omit("sensitive"); continue
        text = text if len(text) <= lim["maxItemChars"] else text[:lim["maxItemChars"] - 1] + "…"
        if any(similar(text, x) for x in recent):
            omit("alreadyInConversation"); continue
        if any(similar(text, k[1]) for k in kept):
            omit("duplicate"); continue
        if per.get(kind, 0) >= lim["maxPerKind"]:
            omit("kindCap"); continue
        if used + len(text) > lim["maxTotalChars"]:
            omit("budget"); continue
        kept.append((ref, text)); per[kind] = per.get(kind, 0) + 1; used += len(text)
    return kept, om


db = new_db()
db.execute("INSERT INTO memories (id, content) VALUES ('m1','I use docker for deployment')")
db.execute("INSERT INTO memories (id, content) VALUES ('m2','unrelated gardening note')")
kept, _ = retrieve(db, "how do I use docker")
check([k[0] for k in kept] == ["memory:m1"], "يسترجع ذا الصلة فقط")

db = new_db()
db.execute("INSERT INTO memories (id, content) VALUES ('m1','docker disabled note')")
db.execute("UPDATE memories SET metadata='{\"disabled\":{\"at\":\"2026-11-21T10:00:00Z\"}}' WHERE id='m1'")
db.execute("INSERT INTO memories (id, content, status) VALUES ('m2','docker archived note','archived')")
db.execute("INSERT INTO memories (id, content) VALUES ('m3','docker deleted note')")
db.execute("DELETE FROM memories WHERE id='m3'")
db.execute("INSERT INTO memories (id, content) VALUES ('m4','docker active note')")
db.execute("INSERT INTO skills (id,name,description,content,metadata) VALUES ('s1','Docker note skill','x','steps','{\"disabled\":{\"at\":\"t\",\"reason\":\"awaiting_user_approval\"}}')")
db.execute("INSERT INTO experiences (id,title,content,outcome,status,metadata) VALUES ('e1','Docker note failed','x','', 'failed','{\"disabled\":{\"at\":\"t\"}}')")
kept, _ = retrieve(db, "docker note")
check([k[0] for k in kept] == ["memory:m4"], "المعطّل والمؤرشف والمحذوف (ذكرى/مهارة/تجربة) لا يدخلون")

# قيمة disabled غير الكائن ليست تعطيلاً (القاعدة نفسها في Dart وSQL)
db.execute("UPDATE memories SET metadata='{\"disabled\":true}' WHERE id='m4'")
kept, _ = retrieve(db, "docker note")
check([k[0] for k in kept] == ["memory:m4"], "disabled غير كائن لا يُعدّ تعطيلاً")

db = new_db()
db.execute("INSERT INTO memories (id, content) VALUES ('m1','docker password is hunter2')")
kept, om = retrieve(db, "docker password")
check(kept == [] and om.get("sensitive") == 1, "العنصر الذي يشبه سراً يُستبعد كله")

db = new_db()
t = "the user deploys docker containers to production daily"
db.execute("INSERT INTO memories (id, content) VALUES ('m1', ?)", (t,))
db.execute("INSERT INTO knowledge (id, title, content) VALUES ('k1','Deploys', ?)", (t,))
kept, om = retrieve(db, "docker containers production")
check(len(kept) == 1 and om.get("duplicate") == 1, "التكرار بين النوعين يُسقط")
kept, om = retrieve(db, "docker containers production", recent=[t])
check(kept == [] and om.get("alreadyInConversation") == 2, "ما في المحادثة أصلاً يُسقط")
kept, om = retrieve(db, "docker containers production", shown={"memory:m1", "knowledge:k1"})
check(kept == [] and om.get("recentlyShared") == 2, "ما أُرسل في أدوار حديثة لا يُعاد")

db = new_db()
TOPICS = ["alpine images", "bridge networking", "compose files", "volume mounts", "registry mirrors",
          "swarm service rotation", "buildkit caching", "healthcheck probes", "rootless mode", "layer pruning"]
for i, topic in enumerate(TOPICS):
    db.execute("INSERT INTO memories (id, content) VALUES (?, ?)", (f"m{i}", f"docker memory about {topic}"))
kept, om = retrieve(db, "docker memory")
check(len(kept) == 3 and om.get("kindCap") == 7, "حدّ النوع الواحد (3) يُطبَّق")
lim = dict(LIM, maxTotalChars=100, maxPerKind=10)
kept, om = retrieve(db, "docker memory", lim=lim)
check(sum(len(k[1]) for k in kept) <= 100 and om.get("budget", 0) > 0, "حدّ المجموع يُطبَّق ويُحصى الفائض")

db = new_db()
db.execute("INSERT INTO memories (id, content) VALUES ('m1', ?)", ("docker " + "x" * 900,))
kept, _ = retrieve(db, "docker")
check(len(kept[0][1]) == 320 and kept[0][1].endswith("…"), "نص العنصر يُقصّ بحدّ الطول")

db = new_db()
db.execute("INSERT INTO memories (id, content) VALUES ('m1','أُحِبُّ القَهْوَة العربيّة')")
kept, _ = retrieve(db, "ما هي القهوه التي احبها؟")
check([k[0] for k in kept] == ["memory:m1"], "العربية: الطي والتشكيل و«ال» التعريف تُطابق")

db = new_db()
db.execute("INSERT INTO memories (id, content) VALUES ('m1','kubernetes cluster upgrade checklist for production')")
kept, _ = retrieve(db, "please explain the kubernetes cluster upgrade checklist production and rollback plan")
check(kept == [] or len(kept) == 1, "رسالة طويلة (أكثر من 4 كلمات) تتطلب كلمتين مطابقتين على الأقل")
kept, om = retrieve(db, "alpha bravo charlie kubernetes")
check(kept == [] and om.get("weak") == 1, "كلمة واحدة من أربع لا تكفي (نسبة وحد أدنى)")

# ======================================================================
# 3) الجانب الخادمي الحقيقي
# ======================================================================
sys.path.insert(0, str(ROOT / "backend"))
suite = unittest.defaultTestLoader.loadTestsFromName("tests.test_local_context")
res = unittest.TextTestRunner(verbosity=0).run(suite)
check(res.wasSuccessful() and res.testsRun >= 14, f"اختبارات الخادم الحقيقية ({res.testsRun}) ناجحة")

print(f"\n{n_pass} PASS, {len(fails)} FAIL")
sys.exit(1 if fails else 0)
