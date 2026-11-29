#!/usr/bin/env python3
"""Part 3B1 — verification of what CAN be verified without Kotlin/Android SDK.

IMPORTANT: this does NOT compile Kotlin and does NOT run the JUnit tests in
android_app/native/test. It checks (a) static consistency of the Kotlin sources
and the documented contract, (b) the CI patch script on synthetic generated
projects. Real validation needs the manual workflow android-native-tests.yml
(or Gradle + Android SDK locally).
"""
import re
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path.insert(0, str(HERE))
import patch_android_saf as patcher  # noqa: E402

NATIVE = ROOT / "android_app" / "native"
MAIN = NATIVE / "kotlin" / "com" / "idrici" / "ai" / "saf"
TEST = NATIVE / "test" / "com" / "idrici" / "ai" / "saf"
README = (NATIVE / "README.md").read_text(encoding="utf-8")
results = []


def check(name, ok, detail=""):
    results.append(ok)
    print(("PASS " if ok else "FAIL ") + name + (f" — {detail}" if detail and not ok else ""))


def strip_kotlin(text):
    """Removes comments and string contents in one pass (so '//' inside a string is safe)."""
    pattern = re.compile(r'"(?:\\.|[^"\\\n])*"|/\*.*?\*/|//[^\n]*', re.S)
    return pattern.sub(lambda m: '""' if m.group(0).startswith('"') else "", text)


kt_files = sorted(MAIN.glob("*.kt")) + sorted(TEST.glob("*.kt"))
check("kotlin files present (6 main + 4 test)", len(list(MAIN.glob("*.kt"))) == 6 and len(list(TEST.glob("*.kt"))) == 4)

for f in kt_files:
    code = strip_kotlin(f.read_text(encoding="utf-8"))
    for o, c in ("{}", "()", "[]"):
        check(f"{f.name}: balanced {o}{c}", code.count(o) == code.count(c), f"{code.count(o)} vs {code.count(c)}")
    check(f"{f.name}: package com.idrici.ai.saf", re.search(r"^package com\.idrici\.ai\.saf$", f.read_text(), re.M) is not None)

all_main = "\n".join(strip_kotlin(f.read_text()) for f in MAIN.glob("*.kt"))
check("native code never references SQLite APIs", not re.search(r"SQLite|openDatabase|sqlite3|\.db\b", all_main))
check("native code has no hardcoded SD-card path", not re.search(r"/storage/|/sdcard|/mnt/", all_main))
check("picker uses ACTION_OPEN_DOCUMENT_TREE", "ACTION_OPEN_DOCUMENT_TREE" in all_main)
check("persistable permission API used", "takePersistableUriPermission" in all_main and "releasePersistableUriPermission" in all_main)
check("no unsupported API (androidx.documentfile, DocumentsContract.isTreeUri)", "documentfile" not in all_main and "isTreeUri(" not in strip_kotlin((MAIN / "AndroidSafResolver.kt").read_text()))

# --- contract consistency -------------------------------------------------
handler = (MAIN / "SafChannelHandler.kt").read_text()
models = (MAIN / "SafModels.kt").read_text()
methods = set(re.findall(r'^\s*"(\w+)"\s*->', handler, re.M))
check("handler methods == 7 expected", methods == {"getInfo", "pickFolder", "pickZip", "getPersistedPermissions", "getStatus", "releasePermission", "writeFile"}, str(methods))
check("every handler method documented", all(f"`{m}`" in README for m in methods))
channel = re.search(r'CHANNEL = "([^"]+)"', handler).group(1)
check("channel name documented", f'MethodChannel("{channel}")' in README, channel)
errors = set(re.findall(r'const val \w+ = "([A-Z_]+)"', models.split("object SafAccess")[0]))
check("9 error codes defined", len(errors) == 9, str(errors))
check("every error code documented", all(e in README for e in errors), str([e for e in errors if e not in README]))
statuses = set(re.findall(r'const val \w+ = "([a-z_]+)"', models.split("object SafAccess")[1].split("data class")[0]))
check("7 status values defined", len(statuses) == 7, str(statuses))
check("every status documented", all(f"`{s}`" in README for s in statuses), str([s for s in statuses if f"`{s}`" not in README]))
used_codes = set(re.findall(r"SafErrors\.([A-Z_]+)", all_main))
check("error codes used in code exist", used_codes <= {c for c in re.findall(r"const val ([A-Z_]+) =", models.split("object SafAccess")[0])}, str(used_codes))
check("channelVersion documented = code", f"channelVersion = {re.search(r'CHANNEL_VERSION = (\d+)', (MAIN/'SafCoordinator.kt').read_text()).group(1)}" in README)

tests = sum(len(re.findall(r"@Test", f.read_text())) for f in TEST.glob("*.kt"))
check("JVM unit tests written (count)", tests >= 25, str(tests))
print(f"INFO {tests} Kotlin unit tests written, NOT executed here")

# --- patch script on synthetic generated projects --------------------------
STOCK = "package com.example.idrici_ai\n\nimport io.flutter.embedding.android.FlutterActivity\n\nclass MainActivity: FlutterActivity()\n"
STOCK_BRACES = STOCK.rstrip() + " {\n}\n"


def make_project(root, main_text, gradle="build.gradle.kts"):
    d = root / "android" / "app" / "src" / "main" / "kotlin" / "com" / "example" / "idrici_ai"
    d.mkdir(parents=True)
    (d / "MainActivity.kt").write_text(main_text)
    (root / "android" / "app" / gradle).write_text("plugins { }\n")
    manifest = root / "android" / "app" / "src" / "main" / "AndroidManifest.xml"
    manifest.write_text("<manifest/>\n")
    return d / "MainActivity.kt", manifest


for label, text, gradle in (("stock", STOCK, "build.gradle.kts"), ("stock with braces", STOCK_BRACES, "build.gradle")):
    with tempfile.TemporaryDirectory() as t:
        proj = Path(t)
        main_kt, manifest = make_project(proj, text, gradle)
        before_manifest = manifest.read_text()
        r1 = patcher.apply(proj, with_tests=True)
        patched = main_kt.read_text()
        check(f"[{label}] MainActivity patched, package preserved", r1["main_activity_changed"] and patched.startswith("package com.example.idrici_ai") and "SafChannelHandler(" in patched and "super.onActivityResult" in patched)
        check(f"[{label}] 6 main + 4 test files copied", len(r1["main_files"]) == 6 and len(r1["test_files"]) == 4)
        saf = proj / "android/app/src/main/kotlin/com/idrici/ai/saf"
        check(f"[{label}] files exist on disk", all((saf / n).exists() for n in r1["main_files"]))
        g = (proj / "android/app" / gradle).read_text()
        check(f"[{label}] junit added exactly once", g.count("junit:junit:4.13.2") == 1)
        snapshot = (patched, g)
        r2 = patcher.apply(proj, with_tests=True)
        check(f"[{label}] idempotent second run", not r2["main_activity_changed"] and not r2["junit_added"] and (main_kt.read_text(), (proj / "android/app" / gradle).read_text()) == snapshot)
        check(f"[{label}] manifest untouched", manifest.read_text() == before_manifest)

with tempfile.TemporaryDirectory() as t:
    proj = Path(t)
    main_kt, _ = make_project(proj, STOCK)
    patcher.apply(proj)
    check("main-only run adds no tests and no junit", not (proj / "android/app/src/test").exists() and "junit" not in (proj / "android/app/build.gradle.kts").read_text())

with tempfile.TemporaryDirectory() as t:
    proj = Path(t)
    custom = STOCK.replace("class MainActivity: FlutterActivity()", "class MainActivity: FlutterActivity() {\n    fun custom() {}\n}")
    main_kt, _ = make_project(proj, custom)
    try:
        patcher.apply(proj)
        refused = False
    except patcher.PatchError:
        refused = True
    check("customised MainActivity is refused, not overwritten", refused and main_kt.read_text() == custom)

with tempfile.TemporaryDirectory() as t:
    try:
        patcher.apply(Path(t))
        refused = False
    except patcher.PatchError:
        refused = True
    check("missing android project fails loudly", refused)

with tempfile.TemporaryDirectory() as t:
    proj = Path(t)
    d = proj / "android/app/src/main/java/x"
    d.mkdir(parents=True)
    (d / "MainActivity.java").write_text("class MainActivity {}")
    try:
        patcher.apply(proj)
        refused = False
    except patcher.PatchError:
        refused = True
    check("Java MainActivity is refused", refused)

wf = (ROOT / ".github/workflows/build-android.yml").read_text()
check("build workflow runs the patch after flutter create and before pub get", 0 < wf.index("flutter create") < wf.index("patch_android_saf.py") < wf.index("flutter pub get"))
check("manual native-test workflow exists", (ROOT / ".github/workflows/android-native-tests.yml").exists())

failed = results.count(False)
print(f"SUMMARY {results.count(True)} PASS, {failed} FAIL")
sys.exit(1 if failed else 0)
