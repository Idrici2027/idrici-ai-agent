#!/usr/bin/env python3
"""C24 — فحص ساكن لـ lib/methods/method_selector.dart. لا يترجم Dart ولا ينفّذه.

الاستعمال:
    python3 C24_tools/method_selector_check.py --baseline DIR_OF_C23_PACKAGE [--mutate]

1. فحوص بنيوية على المصدر (استيرادات، خلوّه من الإدخال/الإخراج وتنفيذ الخوارزميات).
2. مطابقة جدول الأساليب مع الكود (السجل، أعضاء MethodLibrary) ومع توثيق C23 (الملفات وعبارات الحدود).
3. نمذجة بايثون لمنطق الاختيار على الجدول المقروء من ملف Dart نفسه: سيناريوهات
   تطابق اختبارات Dart. هذه نمذجة للمنطق لا تنفيذ لـ Dart.
4. مقارنة بالأساس C23: لا يتغيّر إلا methods.dart وworkspace.json، وتُضاف ملفات C24 المعلنة.
5. --mutate: يكسر النسخة عمداً بعدة طرق ويتأكد أن الفحص يرفض كل نسخة.
"""
import argparse
import hashlib
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WS = ROOT / "nasiyah_workspaces/c12-zip-reader"
APP = WS / "source/android_app"
SEL = APP / "lib/methods/method_selector.dart"
METHODS = APP / "lib/methods/methods.dart"
TEST = APP / "test/methods/method_selector_test.dart"
DOCS = APP / "lib/methods/docs"
SUG = APP / "lib/nasiyah/nasiyah_method_suggester.dart"
LIB = APP / "lib/brain/method_library.dart"

LIB_MEMBERS = {
    "library:add-name": "addName", "library:research": "research",
    "library:sync-when-online": "syncWhenOnline", "library:explain": "explain",
    "library:deepen": "deepen", "library:exam-generate": "newExam",
    "library:exam-grade": "gradeExam", "library:progress": "progressOf",
    "library:delete": "deleteMethod",
}
# عبارة من توثيق C23 يجب أن تسند كل حدّ يدّعيه الجدول
DOC_CLAIMS = [
    ("01-sha256-checksum.md", "ليس توثيقاً للمصدر ولا توقيعاً"),
    ("02-crc32-integrity-check.md", "غير تشفيري"),
    ("02-crc32-integrity-check.md", "احتمال تصادم ملحوظ"),
    ("02-crc32-integrity-check.md", "فحص سريع"),
    ("03-raw-deflate-inflate.md", "قراءة فقط"),
    ("03-raw-deflate-inflate.md", "ZIP64"),
    ("03-raw-deflate-inflate.md", "للاستخراج يلزم مُنادٍ يكتب بنفسه"),
    ("04-atomic-file-write.md", "لا `fsync` للمجلد"),
    ("04-atomic-file-write.md", "لا قفل بين عمليات متزامنة"),
    ("04-atomic-file-write.md", "غير مناسب للبيانات الكبيرة"),
    ("06-research-and-learn.md", "waiting = true"),
    ("10-progress-of.md", "آخر **20** امتحاناً"),
    ("11-delete-method.md", "الحذف **نهائي**"),
]


def norm(s):
    return re.sub(r"\s+", " ", s.strip().lower())


# ───────────── قراءة جدول Dart ─────────────
def scan_split(body):
    """يقسّم body على الفواصل العليا مع احترام الأقواس والنصوص."""
    parts, depth, cur, q, i = [], 0, [], None, 0
    while i < len(body):
        c = body[i]
        if q:
            cur.append(c)
            if c == "\\":
                cur.append(body[i + 1]); i += 1
            elif c == q:
                q = None
        elif c in "'\"":
            q = c; cur.append(c)
        elif c in "([{":
            depth += 1; cur.append(c)
        elif c in ")]}":
            depth -= 1; cur.append(c)
        elif c == "," and depth == 0:
            parts.append("".join(cur)); cur = []
        else:
            cur.append(c)
        i += 1
    if "".join(cur).strip():
        parts.append("".join(cur))
    return parts


def balanced(text, start, open_ch, close_ch):
    depth, q, i = 0, None, start
    while i < len(text):
        c = text[i]
        if q:
            if c == "\\":
                i += 1
            elif c == q:
                q = None
        elif c in "'\"":
            q = c
        elif c == open_ch:
            depth += 1
        elif c == close_ch:
            depth -= 1
            if depth == 0:
                return i
        i += 1
    raise ValueError("unbalanced")


def parse_profiles(src):
    m = re.search(r"const List<MethodProfile> methodSelectorProfiles = \[", src)
    if not m:
        return None
    lb = m.end() - 1
    rb = balanced(src, lb, "[", "]")
    body = src[lb + 1:rb]
    out, pos = [], 0
    while True:
        k = body.find("MethodProfile(", pos)
        if k < 0:
            break
        s = k + len("MethodProfile") ; e = balanced(body, s, "(", ")")
        inner = body[s + 1:e]
        prof = {}
        for part in scan_split(inner):
            if ":" not in part:
                continue
            key, val = part.split(":", 1)
            prof[key.strip()] = val.strip()
        out.append(prof)
        pos = e + 1
    return out


def names(val, enum):
    return re.findall(enum + r"\.(\w+)", val or "")


def parse_enum(src, enum):
    m = re.search(r"enum " + enum + r" \{(.*?)\n\}", src, re.S)
    if not m:
        return []
    return re.findall(r"^\s{2}(\w+)\('", m.group(1), re.M)


def parse_registry(sug):
    m = re.search(r"const List<RegisteredMethod> builtInRegisteredMethods = \[", sug)
    lb = m.end() - 1
    rb = balanced(sug, lb, "[", "]")
    res = []
    for blk in re.finditer(r"RegisteredMethod\((.*?)\n  \),", sug[lb:rb], re.S):
        n = re.search(r"name:\s*'([^']*)'", blk.group(1)).group(1)
        w = re.search(r"where:\s*'([^']*)'", blk.group(1)).group(1)
        res.append((n, w))
    return res


# ───────────── نمذجة منطق الاختيار ─────────────
def model_select(profiles, registry, task):
    reg = {}
    for n, w in registry:
        reg.setdefault(norm(n), (n, w))
    cands = []
    for p in profiles:
        if task["goal"] not in names(p.get("goals"), "MethodGoal"):
            continue
        rn = re.search(r"'([^']*)'", p["registeredName"]).group(1) if "registeredName" in p else None
        if rn:
            r = reg.get(norm(rn))
            if r is None:
                continue
            cands.append((p, "builtin:" + norm(r[0])))
        else:
            cands.append((p, re.search(r"'([^']*)'", p["libraryId"]).group(1)))
    if not cands:
        return None, [], []
    ok, bad = [], []
    for p, cid in cands:
        any_in = set(names(p.get("inputsAnyOf"), "MethodInput"))
        all_in = set(names(p.get("inputsAllOf"), "MethodInput"))
        outs = set(names(p.get("outputs"), "MethodOutput"))
        cannot = set(names(p.get("cannotMeet"), "MethodNeed"))
        fails = []
        if any_in and not (any_in & task["inputs"]):
            fails.append("inputs-any")
        if all_in - task["inputs"]:
            fails.append("inputs-all")
        if task["outputs"] - outs:
            fails.append("outputs")
        if cannot & task["needs"]:
            fails.append("needs")
        (bad if fails else ok).append((p, cid, fails))
    best, br = None, -1
    for p, cid, _ in ok:
        s = int(re.search(r"\d+", p.get("strength", "1")).group())
        r = (10 if task["light"] and p.get("lightweight") == "true" else 0) + s
        if r > br:
            best, br = cid, r
    return best, [c for _, c, _ in ok if c != best], [c for _, c, _ in bad]


T = lambda goal, inputs=(), outputs=(), needs=(), light=False: dict(
    goal=goal, inputs=set(inputs), outputs=set(outputs), needs=set(needs), light=light)
SHA, CRC = "builtin:sha-256 checksum", "builtin:crc-32 integrity check"
ZIPR = "builtin:raw deflate inflate via dart:io zlibdecoder"
ATOM = "builtin:atomic file write (temp file then rename)"
SCENARIOS = [
    ("ملف بلا شروط ← SHA-256", T("verifyIntegrity", ["file"]), SHA),
    ("طلب الأخف ← CRC-32", T("verifyIntegrity", ["bytes"], light=True), CRC),
    ("مخرج CRC ← CRC-32", T("verifyIntegrity", ["bytes"], ["crc32Value"]), CRC),
    ("مقاومة التصادم ← SHA-256", T("verifyIntegrity", ["bytes"], needs=["collisionResistance"], light=True), SHA),
    ("مقاومة العبث ← لا شيء", T("verifyIntegrity", ["bytes"], needs=["tamperResistance"]), None),
    ("بلا مدخلات ← لا شيء", T("verifyIntegrity"), None),
    ("بصمة نص ← SHA-256", T("fingerprintContent", ["text"]), SHA),
    ("ZIP ← القارئ", T("readReleaseZip", ["zipFile"], ["archiveEntryBytes"]), ZIPR),
    ("استخراج إلى القرص ← لا شيء", T("readReleaseZip", ["zipFile"], needs=["extractToDisk"]), None),
    ("حفظ حالة صغيرة ← ذرّية", T("persistSmallState", ["text"], ["persistedFile"]), ATOM),
    ("بيانات كبيرة ← لا شيء", T("persistSmallState", ["text"], needs=["largeOrFrequentData"]), None),
    ("بحث بلا خادم ← لا شيء", T("learnMethod", ["methodRecord"]), None),
    ("بحث مع خادم ← research", T("learnMethod", ["methodRecord", "serverConnection"]), "library:research"),
    ("شرح محفوظ بلا خادم ← explain", T("explainMethod", ["learnedMethodRecord", "cachedExplanation"]), "library:explain"),
    ("تصحيح بلا إجابات ← لا شيء", T("examineMethod", ["learnedMethodRecord", "serverConnection"], ["gradingResult"]), None),
    ("تصحيح كامل ← exam-grade", T("examineMethod", ["learnedMethodRecord", "generatedExam", "examAnswers", "serverConnection"], ["gradingResult"]), "library:exam-grade"),
    ("تقدّم ← progress", T("summarizeProgress", ["methodRecord"]), "library:progress"),
    ("حذف ← delete", T("removeMethod", ["methodRecord"]), "library:delete"),
    ("إضافة ← add-name", T("registerMethod", ["methodName"]), "library:add-name"),
    ("مزامنة ← sync", T("syncMethods", ["methodRegistry", "serverConnection"]), "library:sync-when-online"),
    ("هدف غير موثَّق ← لا شيء", T("other", ["bytes"]), None),
]


# ───────────── الفحوص ─────────────
def run_checks(sel, methods_src, sug, lib, docs_dir, test_src):
    res = []
    ok = lambda name, cond, detail="": res.append((name, bool(cond), detail))

    imports = re.findall(r"^import\s+'([^']+)';", sel, re.M)
    ok("الاستيرادات محصورة في اثنين", sorted(imports) == ["../nasiyah/nasiyah_method_suggester.dart", "method_entry.dart"], str(imports))
    for bad in ["dart:io", "dart:async", "dart:convert", "package:crypto", "package:http", "dart:isolate"]:
        ok(f"لا استيراد {bad}", not any(bad in i for i in imports))
    for pat, label in [(r"\bFile\(", "File("), (r"\bsha256\b", "sha256"), (r"crc32Update\(", "crc32Update("),
                       (r"ZLibDecoder", "ZLibDecoder"), (r"\basync\b|\bawait\b|\bFuture\b", "async/Future"),
                       (r"MethodLibrary\b", "MethodLibrary"), (r"MethodDirectory\b", "MethodDirectory"),
                       (r"writeAs(String|Bytes)", "write")]:
        code = re.sub(r"///.*|//.*", "", sel)
        code = re.sub(r"'(?:[^'\\]|\\.)*'", "''", code)
        ok(f"المصدر لا يستعمل {label} (اختيار نقي)", not re.search(pat, code))
    ok("الدالة العامة selectMethodFor موجودة", "MethodSelection selectMethodFor(" in sel)
    ok("executed دائماً false", "bool get executed => false;" in sel)
    ok("methods.dart يصدّر المحدِّد", "export 'method_selector.dart';" in methods_src)

    profiles = parse_profiles(sel)
    ok("جدول الأساليب مقروء", profiles is not None and len(profiles) == 13, str(None if profiles is None else len(profiles)))
    profiles = profiles or []
    enums = {e: parse_enum(sel, e) for e in ["MethodGoal", "MethodInput", "MethodOutput", "MethodNeed"]}
    for e, vals in enums.items():
        ok(f"{e}: قيم فريدة وغير فارغة", vals and len(vals) == len(set(vals)), str(len(vals)))
    used = {"MethodGoal": "goals", "MethodInput": None, "MethodOutput": "outputs", "MethodNeed": "cannotMeet"}
    for p in profiles:
        for e, keys in [("MethodGoal", ["goals"]), ("MethodInput", ["inputsAnyOf", "inputsAllOf"]),
                        ("MethodOutput", ["outputs"]), ("MethodNeed", ["cannotMeet"])]:
            for k in keys:
                for v in names(p.get(k), e):
                    if v not in enums[e]:
                        ok(f"قيمة {e}.{v} معرَّفة", False)
    ok("كل قيم الجدول معرَّفة في التعدادات", all(r[1] for r in res if r[0].startswith("قيمة ")) )

    registry = parse_registry(sug)
    reg_keys = {norm(n) for n, _ in registry}
    reg_profiles = [re.search(r"'([^']*)'", p["registeredName"]).group(1) for p in profiles if "registeredName" in p]
    ok("أسماء المنفَّذ في الجدول موجودة حرفياً في builtInRegisteredMethods", all(norm(n) in reg_keys for n in reg_profiles), str(reg_profiles))
    ok("كل أسلوب منفَّذ في السجل له ملف تعريف", {norm(n) for n in reg_profiles} == reg_keys, f"{len(reg_profiles)}/{len(registry)}")
    lib_ids = [re.search(r"'([^']*)'", p["libraryId"]).group(1) for p in profiles if "libraryId" in p]
    ok("معرّفات المكتبة فريدة ومعروفة", len(lib_ids) == len(set(lib_ids)) and set(lib_ids) == set(LIB_MEMBERS), str(lib_ids))
    for lid, member in LIB_MEMBERS.items():
        ok(f"{lid} ← عضو {member} موجود في MethodLibrary",
           re.search(r"(Future<[^\n]*?>|static [^\n]*?|[A-Za-z<>?, ]+)\s" + member + r"\(", lib) is not None)
    for p in profiles:
        df = re.search(r"'([^']*)'", p["docFile"]).group(1)
        ok(f"ملف التوثيق {df} موجود", (docs_dir / df).exists())
    for goal in enums["MethodGoal"]:
        has = any(goal in names(p.get("goals"), "MethodGoal") for p in profiles)
        ok(f"الهدف {goal}: " + ("لا أسلوب (مقصود)" if goal == "other" else "له أسلوب"), has != (goal == "other"))
    for fname, phrase in DOC_CLAIMS:
        txt = (docs_dir / fname).read_text(encoding="utf-8") if (docs_dir / fname).exists() else ""
        ok(f"C23 {fname} يسند: {phrase}", phrase in txt)
    # حدود الجدول تطابق ما في التوثيق
    def cannot(rn):
        p = next(p for p in profiles if "registeredName" in p and rn in p["registeredName"])
        return set(names(p.get("cannotMeet"), "MethodNeed"))
    try:
        ok("SHA-256 يعجز عن مقاومة العبث فقط", cannot("SHA-256") == {"tamperResistance"})
        ok("CRC-32 يعجز عن العبث والتصادم", cannot("CRC-32") == {"tamperResistance", "collisionResistance"})
        ok("القارئ يعجز عن الاستخراج وميزات ZIP غير المدعومة", cannot("Raw DEFLATE") == {"extractToDisk", "unsupportedZipFeatures"})
        ok("الكتابة الذرّية تعجز عن الثلاثة الموثَّقة", cannot("Atomic") == {"largeOrFrequentData", "concurrentWriters", "powerLossDurability"})
    except StopIteration:
        ok("ملفات تعريف الأساليب الأربعة موجودة", False)

    for name, task, expect in SCENARIOS:
        got, alts, rej = model_select(profiles, registry, task)
        ok(f"نمذجة: {name}", got == expect, f"got={got} expect={expect}")
    got, _, _ = model_select(profiles, [], T("verifyIntegrity", ["bytes"]))
    ok("نمذجة: سجل بلا الأساليب ← لا اختيار", got is None)
    ok("اختبارات Dart مكتوبة (≥ 20)", len(re.findall(r"^\s*test\(", test_src, re.M)) >= 20, str(len(re.findall(r"^\s*test\(", test_src, re.M))))
    return res


def baseline_diff(baseline):
    def tree(root):
        return {p.relative_to(root).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
                for p in root.rglob("*") if p.is_file()}
    a, b = tree(baseline), tree(ROOT)
    changed = sorted(k for k in a if k in b and a[k] != b[k])
    removed = sorted(k for k in a if k not in b)
    added = sorted(k for k in b if k not in a)
    return changed, removed, added


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--baseline", required=True)
    ap.add_argument("--mutate", action="store_true")
    a = ap.parse_args()
    sel = SEL.read_text(encoding="utf-8")
    ms = METHODS.read_text(encoding="utf-8")
    sug = SUG.read_text(encoding="utf-8")
    lib = LIB.read_text(encoding="utf-8")
    tst = TEST.read_text(encoding="utf-8")
    res = run_checks(sel, ms, sug, lib, DOCS, tst)

    changed, removed, added = baseline_diff(Path(a.baseline))
    exp_changed = {"nasiyah_workspaces/c12-zip-reader/source/android_app/lib/methods/methods.dart",
                   "nasiyah_workspaces/c12-zip-reader/workspace.json"}
    exp_added_prefix = ("nasiyah_workspaces/c12-zip-reader/source/android_app/lib/methods/method_selector.dart",
                        "nasiyah_workspaces/c12-zip-reader/source/android_app/test/methods/method_selector_test.dart",
                        "C24_")
    res.append(("المعدَّل عن C23 = methods.dart وworkspace.json فقط", set(changed) == exp_changed, str(changed)))
    res.append(("لا ملف محذوف عن C23", not removed, str(removed)))
    res.append(("المضاف عن C23 = ملفات C24 المعلنة فقط", all(x.startswith(exp_added_prefix) for x in added), str([x for x in added if not x.startswith(exp_added_prefix)])))
    old = Path(a.baseline) / "nasiyah_workspaces/c12-zip-reader/source/android_app/lib/methods/methods.dart"
    d_old = old.read_text(encoding="utf-8").splitlines()
    d_new = ms.splitlines()
    plus = [l for l in d_new if l not in d_old]
    minus = [l for l in d_old if l not in d_new]
    res.append(("تعديل methods.dart إضافي فقط (تعليق + export)", not minus and len(d_new) == len(d_old) + 3 and any("export 'method_selector.dart';" == l for l in plus), f"+{plus} -{minus}"))
    ws = json.loads((WS / "workspace.json").read_text(encoding="utf-8"))
    cur = ws["current"]
    src = WS / "source"
    disk = {p.relative_to(src).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in src.rglob("*") if p.is_file()}
    res.append(("بصمات workspace.json تطابق القرص", cur == disk, f"{len(cur)} vs {len(disk)}"))

    fails = [r for r in res if not r[1]]
    for n, c, d in res:
        print(("PASS " if c else "FAIL ") + n + ("" if c or not d else f"  [{d}]"))
    print(f"\n{len(res) - len(fails)}/{len(res)} passed")

    if a.mutate:
        muts = [
            ("استيراد dart:io", lambda s: "import 'dart:io';\n" + s, None),
            ("اسم CRC خاطئ", lambda s: s.replace("registeredName: 'CRC-32 integrity check'", "registeredName: 'CRC-32 check'"), None),
            ("ملف توثيق خاطئ", lambda s: s.replace("'02-crc32-integrity-check.md'", "'02-crc32.md'"), None),
            ("حذف حدّ العبث من SHA-256", lambda s: s.replace("""    cannotMeet: {
      MethodNeed.tamperResistance:
          'ليس توثيقاً للمصدر ولا توقيعاً: لا مفتاح فيه (C23 §01)',
    },""", ""), None),
            ("استدعاء crc32Update داخل المحدِّد", lambda s: s.replace("final registry = <String, RegisteredMethod>{};", "crc32Update(0, const []);\n  final registry = <String, RegisteredMethod>{};"), None),
            ("معرّف مكتبة مكسور", lambda s: s.replace("'library:progress'", "'library:progres'"), None),
            ("executed=true", lambda s: s.replace("bool get executed => false;", "bool get executed => true;"), None),
            ("تغيير ضمان SHA-256", lambda s: s.replace("    strength: 2,\n", "    strength: 0,\n"), None),
            ("هدف other يحصل على أسلوب", lambda s: s.replace("goals: {MethodGoal.persistSmallState}", "goals: {MethodGoal.persistSmallState, MethodGoal.other}"), None),
            ("حذف التصدير من methods.dart", None, lambda m: m.replace("export 'method_selector.dart';\n", "")),
            ("استعمال File", lambda s: s.replace("final registry = <String, RegisteredMethod>{};", "final f = File('x');\n  final registry = <String, RegisteredMethod>{};"), None),
        ]
        print("\n== تطفير ==")
        missed = 0
        for name, fs, fm in muts:
            s2 = fs(sel) if fs else sel
            m2 = fm(ms) if fm else ms
            changed_src = (s2 != sel) or (m2 != ms)
            r2 = run_checks(s2, m2, sug, lib, DOCS, tst)
            rejected = any(not c for _, c, _ in r2)
            status = "رُفضت" if rejected else "لم تُرفض!"
            if not changed_src:
                status = "لم يتغيّر النص (فشل التطفير نفسه)!"; rejected = False
            if not rejected:
                missed += 1
            print(f"{status}: {name}")
        print(f"mutants: {len(muts)} rejected: {len(muts) - missed}")
        if missed:
            return 1
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
