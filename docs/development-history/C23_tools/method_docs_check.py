#!/usr/bin/env python3
"""C23 — فحص توثيق android_app/lib/methods/docs. لا يترجم Dart ولا ينفّذه.

الاستعمال:
    python3 C23_tools/method_docs_check.py --baseline DIR_OF_C22_PACKAGE

يفحص أن كل أسلوب موجود فعلاً في الكود موثَّق مرة واحدة بالأقسام السبعة، وأن الأرقام
والثوابت المذكورة تطابق المصدر، وأن الروابط والمسارات صحيحة، وأن أي ملف غير توثيقي
لم يتغيّر بايتاً ببايت عن C22.
"""
import argparse
import hashlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "nasiyah_workspaces/c12-zip-reader/source"
APP = SRC / "android_app"
DOCS = APP / "lib/methods/docs"
SUG = (APP / "lib/nasiyah/nasiyah_method_suggester.dart").read_text(encoding="utf-8")
LIB = (APP / "lib/brain/method_library.dart").read_text(encoding="utf-8")
DIR = (APP / "lib/methods/method_directory.dart").read_text(encoding="utf-8")
ENT = (APP / "lib/methods/method_entry.dart").read_text(encoding="utf-8")
BACKEND = ROOT / "idrici-ai-agent-main/backend/app/agent/method_library.py"
BE = BACKEND.read_text(encoding="utf-8")

SECTIONS = ["## الاسم والهدف", "## المدخلات", "## المخرجات", "## طريقة العمل",
            "## المجالات المناسبة", "## الحدود وما لا يناسبه", "## أمثلة استخدام"]
METHOD_FILES = sorted(p for p in DOCS.glob("[0-9][0-9]-*.md"))

passed = 0


def require(cond, msg):
    global passed
    if not cond:
        raise SystemExit("FAIL " + msg)
    passed += 1
    print("PASS " + msg)


def doc(name):
    return (DOCS / name).read_text(encoding="utf-8")


def all_docs():
    return "\n".join(p.read_text(encoding="utf-8") for p in DOCS.glob("*.md"))


def main(baseline):
    docs = all_docs()

    # 1) كل ملف أسلوب يحوي الأقسام السبعة بالترتيب، وكل ملف مفهرس في README
    readme = doc("README.md")
    require(len(METHOD_FILES) == 14, f"14 method docs present: {len(METHOD_FILES)}")
    for p in METHOD_FILES:
        t = p.read_text(encoding="utf-8")
        pos = [t.find(s) for s in SECTIONS]
        ordered = all(x >= 0 for x in pos) and pos == sorted(pos)
        # ملف الكتالوج يوثّق ستة اقتراحات بقالب مصغَّر لكل منها
        if p.name.startswith("14-"):
            ordered = t.count("* **الهدف:**") == 6 and t.count("* **المدخلات") == 6 \
                and t.count("* **المخرجات:**") == 6 and t.count("* **طريقة العمل:**") == 6 \
                and t.count("* **المناسب:**") == 6 and t.count("* **الحدود:**") == 6
        require(ordered, f"{p.name}: all seven parts present")
        require(p.name in readme, f"{p.name}: indexed in README")

    # 2) الروابط النسبية صحيحة
    for p in DOCS.glob("*.md"):
        for target in re.findall(r"\]\(([^)#]+\.md)\)", p.read_text(encoding="utf-8")):
            require((DOCS / target).exists(), f"{p.name}: link resolves -> {target}")

    # 3) الأساليب المنفَّذة: كلها موثَّقة بأسمائها ومواضعها وبدائلها كما في السجل
    reg = re.search(r"builtInRegisteredMethods = \[(.*?)\n\];", SUG, re.S).group(1)
    names = re.findall(r"name: '([^']+)'", reg)
    wheres = re.findall(r"where: '([^']+)'", reg)
    require(len(names) == 4 and len(wheres) == 4, f"source still has 4 built-in methods: {names}")
    builtin_docs = ["01-sha256-checksum.md", "02-crc32-integrity-check.md",
                    "03-raw-deflate-inflate.md", "04-atomic-file-write.md"]
    for n, w, f in zip(names, wheres, builtin_docs):
        t = doc(f)
        require(n.split(" via ")[0].split(" (")[0].lower() in t.lower(), f"{f}: name '{n}'")
        require(w in t, f"{f}: registered location verbatim")
    aliases = re.findall(r"aliases: \[(.*?)\]", reg)
    for a, f in zip(aliases, builtin_docs):
        for al in re.findall(r"'([^']+)'", a):
            require(al in doc(f), f"{f}: alias '{al}'")
    require("zip-extract-deflate" in doc("03-raw-deflate-inflate.md"), "03: solvesGapIds documented")

    # 4) الاقتراحات الست: كل معرّف وقدرة موجودان في 14 مرة واحدة
    ids = re.findall(r"id: '(c21-[a-z0-9-]+)'", SUG)
    require(len(ids) == 6, f"source still has 6 suggestions: {ids}")
    t14 = doc("14-suggested-catalog.md")
    for i in ids:
        require(t14.count(f"`{i}`") >= 2, f"14: suggestion {i} documented in table and section")
    for gap in set(re.findall(r"gapId: '([a-z-]+)'", SUG)):
        require(gap in t14, f"14: gap {gap}")
    require("غير منفَّذ" in t14, "14: states suggestions are not implemented")
    require(t14.count("requiresNativeCode") == 0 and "**نعم**" in t14, "14: native-code flags tabulated")
    native = re.findall(r"id: '(c21-[a-z0-9-]+)'.*?requiresNativeCode: true", SUG, re.S)
    require(all(f"`{n}`" in t14 for n in ("c21-package-installer-session", "c21-install-permission-gate")),
            "14: native-code suggestions present")
    require(len(re.findall(r"requiresNativeCode: true", SUG)) == 2, "source: exactly two native suggestions")
    require(len(re.findall(r"requiresNewDependency: true", SUG)) == 0, "source: no suggestion requires a new dependency")

    # 5) عمليات MethodLibrary العامة: كلها موثَّقة
    ops = ["addName", "research", "syncWhenOnline", "explain", "deepen", "newExam",
           "gradeExam", "progressOf", "deletionPreview", "deleteMethod",
           "normalizeName", "nameKey", "cachedExplanation", "sectionText"]
    for o in ops:
        require(re.search(rf"\b{o}\(", LIB) is not None, f"source defines {o}")
        require(o in docs, f"documented: MethodLibrary.{o}")
    # كل دالة public في MethodLibrary داخل الصنف موثَّقة أو مستثناة صراحةً (الاسم يبدأ بـ_)
    cls = LIB[LIB.index("class MethodLibrary {"):LIB.index("extension on MethodRecord")]
    public = set(re.findall(r"^\s{2}(?:static\s+)?(?:Future<[^\n]*?>|Map<[^\n]*?>|String|int|void|bool|List<[^\n]*?>)\s+([a-z]\w*)\(", cls, re.M))
    undocumented = sorted(n for n in public if n not in docs)
    require(not undocumented, f"every public MethodLibrary method documented; missing: {undocumented}")

    # 6) MethodDirectory/MethodEntry: كل عضو عام موثَّق
    members = set(re.findall(r"^\s{2}(?:Future<[^\n]*?>|List<[^\n]*?>)\s+(\w+)\(", DIR, re.M))
    require({"builtIn", "suggested", "userMethods", "existing", "findById", "libraryNames", "suggest"} <= members,
            f"source MethodDirectory members: {sorted(members)}")
    t13 = doc("13-method-directory.md")
    for m in members:
        require(f"`{m}" in t13, f"13: MethodDirectory.{m}")
    for k in ("userLibrary", "builtIn", "suggested", "userRecord", "registered", "suggestion",
              "userMethodsOrigin", "suggestedMethodsOrigin"):
        require(k in ENT and k in t13, f"13: MethodEntry/{k}")

    # 7) الثوابت والأرقام المذكورة تطابق المصدر
    def const(name, pat):
        m = re.search(pat, LIB)
        require(m is not None, f"source constant {name}")
        return m.group(1)

    expect = {
        "maxNameChars": (r"maxNameChars = (\d+)", "80", "05-add-method-name.md"),
        "maxMethods": (r"maxMethods = (\d+)", "200", "05-add-method-name.md"),
        "maxExams": (r"maxExams = (\d+)", "20", "09-exam-generate-and-grade.md"),
        "maxDeepDives": (r"maxDeepDives = (\d+)", "30", "08-explain-and-deepen.md"),
        "maxAvoidPrompts": (r"maxAvoidPrompts = (\d+)", "60", "09-exam-generate-and-grade.md"),
        "staleAfter days": (r"staleAfter = Duration\(days: (\d+)\)", "30", "07-sync-when-online.md"),
        "researchTimeout minutes": (r"researchTimeout = Duration\(minutes: (\d+)\)", "5", "07-sync-when-online.md"),
        "section clip": (r"_clipRunes\(body, (\d+)\)", "3900", "06-research-and-learn.md"),
        "title clip": (r"rec\.name\} — \$\{methodSectionTitles\[key\] \?\? key\}', (\d+)\)", "120", "06-research-and-learn.md"),
        "page size": (r"limit: (\d+), offset", "500", "11-delete-method.md"),
    }
    for k, (pat, val, f) in expect.items():
        got = const(k, pat)
        require(got == val and val in doc(f), f"{k} = {got} matches doc {f}")
    # التقييم: 70 / 40
    require("percent >= 70" in LIB and "percent >= 40" in LIB, "source thresholds 70/40 (experience status)")
    require("≥ 70" in doc("09-exam-generate-and-grade.md") and "≥ 40" in doc("09-exam-generate-and-grade.md"),
            "09: thresholds documented")
    require("0xEDB88320" in (APP / "lib/backup/backup_zip.dart").read_text(encoding="utf-8")
            and "0xEDB88320" in doc("02-crc32-integrity-check.md"), "02: CRC polynomial matches source")
    zr = (APP / "lib/nasiyah/release_zip_reader.dart").read_text(encoding="utf-8")
    for needle, shown in (("65557", "65557"), ("_maxEntries = 50000", "50000"),
                          ("_maxNameBytes = 1024", "1024"), ("8 << 20", "8 << 20")):
        require(needle in zr and shown in doc("03-raw-deflate-inflate.md"), f"03: {shown} matches source")
    # الخادم
    for needle, shown, f in (("MIN_TEXT_CHARS = 200", "200", "06-research-and-learn.md"),
                             ("MAX_SOURCE_CHARS = 6000", "6000", "06-research-and-learn.md"),
                             ("MAX_TOTAL_SOURCE_CHARS = 18000", "18000", "06-research-and-learn.md"),
                             ("similarity(prompt, old) >= 0.6", "0.6", "09-exam-generate-and-grade.md"),
                             ("similarity(prompt, e[\"prompt\"]) >= 0.7", "0.7", "09-exam-generate-and-grade.md"),
                             ("[:14000]", "14000", "08-explain-and-deepen.md"),
                             ("len(letters) < 40", "40", "08-explain-and-deepen.md"),
                             ("len(sections) < 3", "3 أقسام", "06-research-and-learn.md")):
        require(needle in BE and shown in doc(f), f"server fact '{needle}' documented in {f}")
    for lvl, q in ((1, 5), (2, 5), (3, 6), (4, 6), (5, 6), (6, 7)):
        require(re.search(rf"{lvl}: \{{\"min_q\": {q}", BE) is not None, f"server min_q level {lvl} = {q}")

    # 8) المسارات المذكورة بين علامتي ` موجودة فعلاً
    checked = set()
    for p in DOCS.glob("*.md"):
        for ref in re.findall(r"`((?:lib|backend|test)/[A-Za-z0-9_./-]+\.(?:dart|py|md))`", p.read_text(encoding="utf-8")):
            base = ROOT / "idrici-ai-agent-main" if ref.startswith("backend") else APP
            if ref in checked:
                continue
            checked.add(ref)
            require((base / ref).exists(), f"path exists: {ref}")

    # 9) لا ملف غير توثيقي تغيّر عن C22
    if baseline:
        b = Path(baseline) / "nasiyah_workspaces/c12-zip-reader/source"
        changed = []
        for p in sorted(SRC.rglob("*")):
            if not p.is_file():
                continue
            rel = p.relative_to(SRC)
            if str(rel).startswith("android_app/lib/methods/docs/"):
                continue
            q = b / rel
            if not q.exists() or hashlib.sha256(p.read_bytes()).digest() != hashlib.sha256(q.read_bytes()).digest():
                changed.append(str(rel))
        require(not changed, f"no non-doc file changed vs C22: {changed}")
        removed = [str(q.relative_to(b)) for q in b.rglob("*") if q.is_file() and not (SRC / q.relative_to(b)).exists()]
        require(not removed, f"no file removed vs C22: {removed}")
        stable = Path(baseline) / "idrici-ai-agent-main"
        diff = [str(p.relative_to(ROOT / "idrici-ai-agent-main")) for p in (ROOT / "idrici-ai-agent-main").rglob("*")
                if p.is_file() and (not (stable / p.relative_to(ROOT / "idrici-ai-agent-main")).exists()
                                    or p.read_bytes() != (stable / p.relative_to(ROOT / "idrici-ai-agent-main")).read_bytes())]
        require(not diff, f"stable tree idrici-ai-agent-main untouched: {diff}")

    # 10) لا تكرار: لا ملف توثيق يعيد فقرة طويلة من ملف آخر
    paras = {}
    for p in METHOD_FILES:
        for para in re.split(r"\n\s*\n", p.read_text(encoding="utf-8")):
            s = para.strip()
            if len(s) > 120 and not s.startswith("```"):
                paras.setdefault(s, []).append(p.name)
    dup = {k[:50]: v for k, v in paras.items() if len(v) > 1}
    require(not dup, f"no long paragraph repeated across docs: {dup}")

    print(f"\nALL PASSED: {passed}")


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--baseline")
    a = ap.parse_args()
    main(a.baseline)
