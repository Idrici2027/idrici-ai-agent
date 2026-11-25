#!/usr/bin/env python3
"""تحقق B127A: هوية عناصر العقل (ذكريات/معرفة/تجارب/مهارات) بين الهاتف والخادم.

ما يفحصه وما لا يفحصه:
  * المخطط من brain_migrations.dart (v1+v2) دون ترحيلة أو جدول جديد.
  * استعلام ادّعاء الرابط (claimQuery) يُستخرج حرفياً من brain_item_identity.dart
    ويُنفَّذ على SQLite حقيقي بمخطط الجداول الأربعة.
  * منطق الحل (BrainIdentityResolver) و«قراءة علامة الرابط» «نسخة بايثون» من منطق
    Dart تثبت القواعد: لا دمج بالنص، التعارض لا يُدمج، المعرّفات الأصلية محفوظة.
  * فحوص نصية على مصادر Dart: الحل لا يقرأ نصاً/اسماً، لا حذف/تعطيل شامل، لا قاعدة
    أو جدول جديد، والسجل المعلق لا ينفّذ شيئاً.
  * لا ينفّذ كود Dart (لا SDK هنا). التحقق الكامل: flutter analyze && flutter test.

الاستخدام: python tools/check_brain_identity.py
"""
import re, sqlite3, sys, json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BRAIN = ROOT / "android_app/lib/brain"
fails = []
def check(cond, msg):
    print(("PASS " if cond else "FAIL ") + msg)
    if not cond:
        fails.append(msg)
def read(p): return Path(p).read_text(encoding="utf-8")

ident = read(BRAIN / "brain_item_identity.dart")
pend = read(BRAIN / "brain_pending_state.dart")
adapt = read(BRAIN / "brain_panel_identity.dart")

# ---------------------------------------------------------------- المخطط
mig = read(BRAIN / "brain_migrations.dart")
M = []
for m in re.finditer(r"BrainMigration\(\s*version:\s*(\d+),\s*description:\s*'([^']*)',\s*statements:\s*\[(.*?)\n    \],", mig, re.S):
    M.append((int(m.group(1)), re.findall(r"r'''(.*?)'''", m.group(3), re.S)))
check([v for v, _ in M] == [1, 2], "المخطط v1+v2 فقط: لا ترحيلة ولا جدول جديد")
db = sqlite3.connect(":memory:"); db.row_factory = sqlite3.Row
for _, ss in M:
    for s in ss: db.execute(s)

# ---------------------------------------------------------------- claimQuery حرفياً
body = re.search(r"static String claimQuery\(String table\) =>(.*?);\n", ident, re.S).group(1)
lits = re.findall(r"'((?:[^'\\]|\\.)*)'|\"((?:[^\"\\]|\\.)*)\"", body)
def build(table):
    out = ""
    for a, b in lits:
        s = a or b
        s = s.replace("\\$", "\x00").replace("$table", table).replace("\x00", "$")
        out += s
    return out
q = build("memories")
check("json_each" in q and "'server'" in q, "استُخرج استعلام الادّعاء حرفياً من Dart")

def ins(table, id_, meta):
    cols = {r[1] for r in db.execute(f"PRAGMA table_info({table})")}
    if table == "memories":
        db.execute("INSERT INTO memories (id, content, metadata) VALUES (?,?,?)", (id_, "x " + id_, json.dumps(meta)))
    elif table == "knowledge":
        db.execute("INSERT INTO knowledge (id, title, content, metadata) VALUES (?,?,?,?)", (id_, "t", "c " + id_, json.dumps(meta)))
    elif table == "experiences":
        db.execute("INSERT INTO experiences (id, title, content, metadata) VALUES (?,?,?,?)", (id_, "t", "c " + id_, json.dumps(meta)))
    else:
        db.execute("INSERT INTO skills (id, name, description, content, metadata) VALUES (?,?,?,?,?)", (id_, "n" + id_, "d", "c", json.dumps(meta)))

link = lambda sid, *ids: {"identity": {"sharedId": sid, "links": [{"store": "server", "id": str(i)} for i in ids]}}
for t in ("memories", "knowledge", "experiences", "skills"):
    try:
        ins(t, "a", link("s1", 12)); ins(t, "b", {}); ins(t, "c", link("s2", 99))
        ins(t, "d", {"identity": "نص"}); ins(t, "e", {"identity": {"links": 5}})
        rows = [r["id"] for r in db.execute(build(t), ("b", "12"))]
        check(rows == ["a"], f"claimQuery على {t}: يجد المدّعي الآخر فقط")
        rows_self = [r["id"] for r in db.execute(build(t), ("a", "12"))]
        check(rows_self == [], f"claimQuery على {t}: لا يعدّ العنصر نفسه مدّعياً")
        rows_none = [r["id"] for r in db.execute(build(t), ("b", "13"))]
        check(rows_none == [], f"claimQuery على {t}: معرّف غير مدَّعى لا يُعيد شيئاً (وmetadata الشاذة لا تكسر)")
    except Exception as e:
        check(False, f"claimQuery على {t}: خطأ {e}")

# ---------------------------------------------------------------- نسخة بايثون لمنطق الحل
MAXLEN = 128
def parse_link(meta):
    raw = meta.get("identity")
    if not isinstance(raw, dict): return None
    sid = raw.get("sharedId")
    if not isinstance(sid, str): return None
    sid = sid.strip()
    if not sid or len(sid) > MAXLEN: return None
    links = raw.get("links")
    if not isinstance(links, list): return None
    ids = []
    for l in links:
        if not isinstance(l, dict) or l.get("store") != "server": return None
        i = l.get("id")
        if not isinstance(i, str): return None
        try: n = int(i)
        except ValueError: return None
        if n <= 0 or str(n) != i: return None
        if n not in ids: ids.append(n)
    return (sid, ids)

def resolve(cands, server_available):
    """cands: list of (location, id, link). لا نص ولا اسم يدخل هنا عمداً."""
    phone, server, seen = [], {}, set()
    for loc, id_, lk in cands:
        if (loc, id_) in seen: continue
        seen.add((loc, id_))
        if loc == "server": server[int(id_)] = (loc, id_, None)
        else: phone.append((loc, id_, lk))
    claim, shared = {}, {}
    for p in phone:
        if p[2]:
            shared.setdefault(p[2][0], []).append(p)
            for s in p[2][1]: claim.setdefault(s, []).append(p)
    out, used = [], set()
    for p in phone:
        l = p[2]
        if not l: out.append(("unlinked", [p])); continue
        amb = len(l[1]) != 1 or len(shared[l[0]]) > 1 or len(claim[l[1][0]]) > 1
        if amb: out.append(("conflict", [p])); continue
        t = server.get(l[1][0])
        if t: used.add(l[1][0]); out.append(("verified", [p, t]))
        else: out.append(("broken" if server_available else "unverified", [p]))
    for k, v in server.items():
        if k in used: continue
        out.append(("conflict" if len(claim.get(k, [])) > 1 else "unlinked", [v]))
    return out

def states(r): return sorted((s, tuple((c[0], c[1]) for c in cs)) for s, cs in r)

# ١) لا رابط ← لا دمج حتى لو تطابق النص (النص لا يدخل الحل أصلاً)
r = resolve([("phone", "p1", None), ("server", "7", None)], True)
check(len(r) == 2 and all(s == "unlinked" for s, _ in r), "نصّان متطابقان بلا رابط صريح يبقيان عنصرين مستقلين")
# ٢) رابط صريح موجود ← هوية واحدة بمعرّفين أصليين
r = resolve([("phone", "p1", parse_link(link("s1", 7))), ("server", "7", None)], True)
check(len(r) == 1 and r[0][0] == "verified" and [c[:2] for c in r[0][1]] == [("phone", "p1"), ("server", "7")],
      "رابط صريح + نسخة الخادم موجودة ← هوية واحدة تحتفظ بمعرّف كل مصدر الأصلي")
# ٣) معرّف خادم يدّعيه عنصرا هاتف
r = resolve([("phone", "p1", parse_link(link("s1", 7))), ("phone", "p2", parse_link(link("s2", 7))), ("server", "7", None)], True)
check(all(s == "conflict" for s, _ in r) and len(r) == 3, "نسخة خادم يدّعيها عنصرا هاتف ← تعارض ولا دمج لأيّ منها")
# ٤) عنصر يدّعي نسختين
r = resolve([("phone", "p1", parse_link(link("s1", 7, 8))), ("server", "7", None), ("server", "8", None)], True)
check(sorted(s for s, _ in r) == ["conflict", "unlinked", "unlinked"], "عنصر هاتف يدّعي نسختي خادم ← تعارض ولا دمج")
# ٥) معرّف مشترك مكرر
r = resolve([("phone", "p1", parse_link(link("dup", 7))), ("phone", "p2", parse_link(link("dup", 8))), ("server", "7", None), ("server", "8", None)], True)
check(sum(1 for s, _ in r if s == "verified") == 0 and sum(1 for s, _ in r if s == "conflict") == 2, "معرّف مشترك واحد لنسختي هاتف ← تعارض")
# ٦) الخادم غير متاح / متاح وغابت النسخة
r1 = resolve([("phone", "p1", parse_link(link("s1", 7)))], False)
r2 = resolve([("phone", "p1", parse_link(link("s1", 7)))], True)
check(r1[0][0] == "unverified" and r2[0][0] == "broken", "انقطاع الخادم=unverified، وغياب النسخة مع خادم متاح=broken (لا دمج في الحالتين)")
# ٧) تحميل متداخل
r = resolve([("phone", "p1", None), ("phone", "p1", None), ("server", "7", None), ("server", "7", None)], True)
check(len(r) == 2, "تكرار المفتاح نفسه (تحميل متداخل) يُسقط")
# ٨) فصل المعرّفات: معرّف نصي يطابق رقماً لا يتصادم
r = resolve([("phone", "7", None), ("server", "7", None)], True)
check(len(r) == 2, "معرّف هاتف نصه «7» لا يتصادم مع معرّف خادم 7")
# ٩) علامات شاذة = لا رابط
bad = [{"identity": "x"}, {"identity": {"sharedId": "", "links": []}}, {"identity": {"sharedId": "a" * 129, "links": []}},
       {"identity": {"sharedId": "a", "links": "x"}}, {"identity": {"sharedId": "a", "links": [{"store": "phone", "id": "1"}]}},
       {"identity": {"sharedId": "a", "links": [{"store": "server", "id": 5}]}},
       {"identity": {"sharedId": "a", "links": [{"store": "server", "id": "05"}]}},
       {"identity": {"sharedId": "a", "links": [{"store": "server", "id": "-1"}]}},
       {"identity": {"sharedId": "a", "links": [{"store": "server", "id": "x"}]}}]
check(all(parse_link(b) is None for b in bad), "علامات الرابط الشاذة (نوع/طول/متجر/معرّف غير قانوني) تُعدّ «لا رابط»")
check(parse_link(link("ok", 7, 7)) == ("ok", [7]), "تكرار معرّف الخادم نفسه داخل العلامة يُسقط")

# ---------------------------------------------------------------- فحوص نصية على Dart
resolver_src = ident[ident.index("class BrainIdentityResolver"):ident.index("/// يولّد معرّف هوية")]
check(not re.search(r"\b(content|title|name|description)\b", re.sub(r"///.*", "", resolver_src)),
      "BrainIdentityResolver لا يقرأ نصاً ولا اسماً ولا عنواناً")
cand_src = ident[ident.index("class BrainIdentityCandidate"):ident.index("/// هوية عنصر واحد")]
check(not re.search(r"final String (content|title|name|description)", cand_src), "المرشّح لا يحمل حقل نص أصلاً")
check("LIKE" not in ident and "similar" not in re.sub(r"///.*", "", ident).lower(), "لا LIKE ولا مقارنة تشابه في طبقة الهوية")
adapt_code = re.sub(r"///.*", "", adapt)
check(not re.search(r"\.(content|title|name|description)\b", adapt_code), "المحوّلات لا تمرّر النص أو الاسم أو العنوان")
code_all = re.sub(r"///.*|//.*", "", ident + pend + adapt)
check(not re.search(r"\.(delete|archive|purge|disable)\(", code_all), "لا حذف ولا أرشفة ولا تعطيل في الكود الجديد")
check("status:" not in re.sub(r"///.*", "", ident[ident.index("class BrainIdentityLinker"):]), "الربط لا يغيّر status")
check(not re.search(r"CREATE TABLE|ALTER TABLE|BrainMigration\(|openDatabase|sqlite3\.open", ident + pend + adapt),
      "لا جدول ولا ترحيلة ولا قاعدة جديدة")
check("http" not in pend.lower().replace("path_provider", "") and "Socket" not in pend, "السجل المعلق لا يتصل بالشبكة")
check("serverSupportsStateChange = false" in pend and "unsupportedByStore" in pend,
      "السجل يرفض تغيير حالة نسخة الخادم افتراضياً (الخادم لا يدعمه)")
check("superseded" in pend and "BrainPendingStatus.superseded" in pend, "التغيير الجديد يستبدل المعلّق بعلامة superseded لا بالحذف")
for table in ("memories", "knowledge", "experiences", "skills"):
    check(f"'{table}'" in ident, f"جدول {table} مدعوم في الربط")
check((ROOT / "android_app/test/brain/brain_identity_test.dart").exists(), "اختبار Dart موجود")
for f in ("brain_item_identity.dart", "brain_pending_state.dart", "brain_panel_identity.dart"):
    s = read(BRAIN / f)
    check(s.count("{") == s.count("}") and s.count("(") == s.count(")") and s.count("[") == s.count("]"), f"{f}: توازن الأقواس")

print(f"\n{'OK' if not fails else 'FAILED'}: {len(fails)} failure(s)")
sys.exit(1 if fails else 0)
