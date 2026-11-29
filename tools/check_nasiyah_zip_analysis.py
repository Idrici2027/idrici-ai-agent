#!/usr/bin/env python3
"""Structural check for wiring the manual-ZIP import into the Nasiyah analysis path.

Dart/Flutter are not available where this runs, so this verifies structure only
(it does NOT replace `flutter test`):

  * the new unit imports only files that exist and calls only methods that exist
    in the Nasiyah modules it chains (no parallel engine, nothing re-implemented);
  * the new unit contains no write/delete/network/process operations;
  * the loader keeps the analyzer optional (default null) so existing loader
    tests keep their behaviour; the menu and the home screen pass it through;
  * optional: against the original archive, only the expected files changed.

Usage:
  python3 tools/check_nasiyah_zip_analysis.py [--baseline ORIGINAL.zip]
"""
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LIB = ROOT / "android_app" / "lib"
NAS = LIB / "nasiyah"
NEW = NAS / "nasiyah_import_analysis.dart"
TEST = ROOT / "android_app" / "test" / "nasiyah" / "nasiyah_import_analysis_test.dart"

passed = 0
failed = []


def check(name, cond, detail=""):
    global passed
    if cond:
        passed += 1
    else:
        failed.append(f"{name} {detail}".strip())


def text(p):
    return p.read_text(encoding="utf-8")


def strip_comments(src):
    src = re.sub(r"/\*.*?\*/", "", src, flags=re.S)
    return "\n".join(re.sub(r"//.*$", "", line) for line in src.splitlines())


def balanced(src):
    s = strip_comments(src)
    s = re.sub(r"'(?:\\.|[^'\\\n])*'", "''", s)
    s = re.sub(r'"(?:\\.|[^"\\\n])*"', '""', s)
    return all(s.count(a) == s.count(b) for a, b in ("()", "[]", "{}"))


new = text(NEW)
code = strip_comments(new)

# 1. imports resolve
for imp in re.findall(r"^import '([^']+)'", new, flags=re.M):
    if imp.startswith("dart:") or imp.startswith("package:"):
        continue
    check(f"import exists: {imp}", (NEW.parent / imp).resolve().exists())

# 2. chained modules are the existing ones, called by their existing methods
needs = {
    "nasiyah_workspace.dart": ("class NasiyahWorkspaceManager", "Future<WorkspaceInspection> inspect("),
    "nasiyah_inventory.dart": ("class NasiyahInventory", "Future<InventoryReport> scan("),
    "nasiyah_plan.dart": ("class NasiyahPlanner", "NasiyahPlan build("),
    "nasiyah_attempt_analysis.dart": ("class NasiyahAttemptAnalyzer", "analyzeAll()"),
    "nasiyah_lessons.dart": ("class NasiyahLessonMiner", "Future<AttemptLogOutcome<StoredLessons>> load()"),
    "nasiyah_capability_gap_detector.dart": ("class NasiyahCapabilityGapDetector", "CapabilityGapReport detect("),
    "nasiyah_lesson_advisor.dart": ("class NasiyahLessonAdvisor", "Future<PlanReview> reviewPlan("),
}
for fname, (cls, method) in needs.items():
    src = text(NAS / fname)
    check(f"{fname} defines {cls}", cls in src)
    check(f"{fname} has {method}", method in src)
check("MethodDirectory.suggest exists",
      "Future<MethodSuggestionReport> suggest(CapabilityGapReport" in text(LIB / "methods" / "method_directory.dart"))
for call in ("_workspaces.inspect(", "_inventory.scan(", "_planner.build(", "_attempts.analyzeAll(",
             "_lessons.load(", "_gapDetector.detect(", "_methods.suggest(", "_advisor.reviewPlan("):
    check(f"analyzer calls {call}", call in code)

# 3. no parallel engine: only these two classes are defined in the new unit
defined = set(re.findall(r"^(?:abstract )?class (\w+)", code, flags=re.M))
check("only the integration classes are defined",
      defined == {"NasiyahImportAnalyzer", "NasiyahImportAnalysis"}, str(sorted(defined)))
existing_classes = set()
for p in LIB.rglob("*.dart"):
    if p == NEW:
        continue
    existing_classes |= set(re.findall(r"^(?:abstract )?class (\w+)", strip_comments(text(p)), flags=re.M))
check("no class name collides with existing code", not (defined & existing_classes),
      str(sorted(defined & existing_classes)))

# 4. read-only, offline, no code execution
forbidden = [
    "writeAsString", "writeAsBytes", "openWrite", ".deleteSync", ".delete(", ".create(",
    "createSync", "createTemp", ".rename(", "copySync", ".copy(", "writeFile(", "discard(",
    ".refresh(", ".begin(", ".finish(", ".link(", ".save(", "HttpClient", "http.", "Socket",
    "Process.", "Isolate.", "rootBundle", "eval(",
]
for token in forbidden:
    check(f"analyzer has no `{token}`", token not in code)

# 5. wiring
loader = text(NAS / "manual_zip_loader.dart")
check("loader imports the analyzer", "import 'nasiyah_import_analysis.dart';" in loader)
check("loader analyzer is optional", "NasiyahImportAnalyzer? analyzer," in loader and "_analyzer = analyzer," in loader)
check("loader analyzes the workspace copy by id", "analyzer.analyze(ws.id)" in loader)
check("loader still stops at workspace creation when no analyzer",
      "final NasiyahImportAnalyzer? _analyzer;" in loader)
check("loader analysis failure keeps the workspace", "بقيت مساحة العمل" in loader)
menu = text(NAS / "nasiyah_menu.dart")
check("menu builds loader with analyzer",
      "NasiyahManualZipLoader(" in menu and "NasiyahImportAnalyzer(" in menu
      and "methods: widget.methodDirectory" in menu)
check("menu update button wired since C58", "_notifyLater(" not in menu and "_update()" in menu)
check("menu result dialog scrolls", "SingleChildScrollView(" in menu and "Text(outcome.message)" in menu)
home = text(LIB / "home_screen.dart")
check("home passes the real method directory",
      "methodDirectory: MethodDirectory(library: _methodLibrary)" in home)

# 6. test file present and structurally sane
check("test file exists", TEST.exists())
check("new unit balanced", balanced(new))
check("test balanced", balanced(text(TEST)))
for p in (NAS / "manual_zip_loader.dart", NAS / "nasiyah_menu.dart", LIB / "home_screen.dart"):
    check(f"{p.name} balanced", balanced(text(p)))
check("test count", len(re.findall(r"^\s*test\(", text(TEST), flags=re.M)) == 6)

# 7. optional: only expected files differ from the original archive
if "--baseline" in sys.argv:
    base = Path(sys.argv[sys.argv.index("--baseline") + 1])
    with zipfile.ZipFile(base) as z:
        orig = {n.split("/", 1)[1]: z.read(n) for n in z.namelist()
                if "/" in n and not n.endswith("/") and "__pycache__" not in n}
    now = {}
    for p in ROOT.rglob("*"):
        if p.is_file() and "__pycache__" not in p.parts:
            now[str(p.relative_to(ROOT)).replace("\\", "/")] = p.read_bytes()
    removed = sorted(set(orig) - set(now))
    changed = sorted(k for k in orig if k in now and orig[k] != now[k])
    check("no file removed", not removed, str(removed))
    allowed_changed = {
        "android_app/lib/nasiyah/manual_zip_loader.dart",
        "android_app/lib/nasiyah/nasiyah_menu.dart",
        "android_app/lib/home_screen.dart",
        "CHANGES.md",
        "IDRICI_PROGRESS.md",
        "tools/run_all_brain_checks.py",
    }
    check("only expected files changed", set(changed) <= allowed_changed, str(sorted(set(changed) - allowed_changed)))
    print("changed:", changed)
    print("added:", sorted(set(now) - set(orig)))

print(f"{passed} PASS, {len(failed)} FAIL")
for f in failed:
    print("FAIL:", f)
sys.exit(1 if failed else 0)
