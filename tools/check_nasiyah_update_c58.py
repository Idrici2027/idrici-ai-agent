#!/usr/bin/env python3
"""Structural + logic-mirror check for C58 («حدّثني لهذا الكود»).

Dart/Flutter are not available where this runs, so this does NOT replace
`flutter test`. It verifies:
  * the feature lives in the EXISTING modules (no new lib file, no new
    engine/manager/service/runner class);
  * wiring: menu -> loader.updatePreviousCode -> analyzer.evolution core ->
    selectDevelopment -> workspace.writeFile -> gates -> writeStoredZip(nested) ->
    ReleaseZipReader verification -> MD report -> SAF writeFile(mimeType);
  * the embedded workflow recipe is valid YAML with its required markers;
  * a Python MIRROR of the algorithm run on THIS repository: the inventory finds
    release-publishing missing, the recipe is create-only, nothing is lost or
    altered, the gap closes on a later scan, and the nested ZIP round-trips.
    The mirror checks the algorithm, not the Dart source.

Usage: python3 tools/check_nasiyah_update_c58.py
"""
import hashlib
import json
import re
import shutil
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "android_app"
LIB = APP / "lib"
NAS = LIB / "nasiyah"
passed = 0
failed = []


def check(name, cond, detail=""):
    global passed
    if cond:
        passed += 1
    else:
        failed.append(f"{name} {detail}".strip())


def text(p):
    return Path(p).read_text(encoding="utf-8")


def strip_comments(s):
    s = re.sub(r"/\*.*?\*/", "", s, flags=re.S)
    return "\n".join(re.sub(r"(?<!:)//.*$", "", l) for l in s.splitlines())


def balanced(src):
    s = strip_comments(src)
    s = re.sub(r"r'''.*?'''", "''", s, flags=re.S)
    s = re.sub(r"'''.*?'''", "''", s, flags=re.S)
    s = re.sub(r"r'[^'\n]*'", "''", s)
    s = re.sub(r"'(?:\\.|[^'\\\n])*'", "''", s)
    s = re.sub(r'"(?:\\.|[^"\\\n])*"', '""', s)
    return all(s.count(a) == s.count(b) for a, b in ("()", "[]", "{}"))


core = text(NAS / "nasiyah_self_evolution_core.dart")
loader = text(NAS / "manual_zip_loader.dart")
menu = text(NAS / "nasiyah_menu.dart")
analysis = text(NAS / "nasiyah_import_analysis.dart")
workspace = text(NAS / "nasiyah_workspace.dart")
downloader = text(NAS / "code_release_downloader.dart")
bzip = text(LIB / "backup" / "backup_zip.dart")
saf = text(LIB / "saf" / "saf_service.dart")
kt_writer = text(APP / "native/kotlin/com/idrici/ai/saf/SafFileWriter.kt")
kt_handler = text(APP / "native/kotlin/com/idrici/ai/saf/SafChannelHandler.kt")
test = text(APP / "test/nasiyah/nasiyah_update_test.dart")

# 1. existing modules only
known = set(text(ROOT / "tools" / "c58_known_lib_files.txt").split()) if (ROOT / "tools" / "c58_known_lib_files.txt").exists() else None
nas_files = {p.name for p in NAS.glob("*.dart")}
check("no new engine/manager/service/runner class in nasiyah",
      not re.findall(r"^class \w*(Engine|Manager|Service|Runner)\b",
                     "\n".join(text(p) for p in NAS.glob("*.dart") if p.name != "nasiyah_workspace.dart"), flags=re.M))
check("no parallel update engine file", not any("update" in n and "engine" in n for n in nas_files))
new_core = set(re.findall(r"^(?:abstract )?(?:class|enum) (\w+)", core, flags=re.M))
check("core adds only data value types", {"EvolutionDevelopmentRecipe", "EvolutionDevelopmentSkip",
      "EvolutionDevelopmentSelection"} <= new_core)
check("core stays free of I/O", not re.search(r"dart:io|File\(|Directory\(|Process\.|HttpClient|DateTime\.now",
      strip_comments(core)))

# 2. wiring
check("menu has no placeholder call", "_notifyLater(" not in menu and "nasiyahLaterNotice" not in menu)
check("menu update uses the loader", "updatePreviousCode" in menu and "_update()" in menu)
check("menu uses the shared core for update", "widget.evolutionCore ??" in menu)
check("menu shows ZIP and MD icons", "Icons.folder_zip" in menu and "Icons.description" in menu
      and "'ZIP'" in menu and "'MD'" in menu)
check("menu saves each file to the phone via SAF with its MIME",
      "mimeType: file.mimeType" in menu and "saf.writeFile(" in menu and "selectFolder()" in menu)
check("analyzer exposes the core + evidenceRef param", "NasiyahSelfEvolutionCore? get evolution" in analysis
      and "String? evidenceRef" in analysis and "bool expectPristine = true" in analysis)
check("analyzer stays read-only", all(t not in strip_comments(analysis) for t in
      ("writeAsString", ".deleteSync", "HttpClient", "Process.", ".writeFile(")))
check("loader chooses via the core", "core.selectDevelopment(builtInEvolutionRecipes" in loader)
check("loader applies ONLY through workspace.writeFile", "_workspaces.writeFile(" in loader
      and loader.count("_workspaces.writeFile(") == 1)
check("loader exports with the existing zip writer", "writeStoredZip(out, sources, allowNestedPaths: true)" in loader)
check("loader verifies the export with the existing reader", "ReleaseZipReader.open(out)" in loader
      and "sha256.bind(reader.readEntry(e))" in loader)
check("loader re-analyzes with update evidence", "evidenceRef: 'update:${ws.id}'" in loader
      and "expectPristine: false" in loader)
check("loader emits no artifacts on gate failure", loader.count("_gateFailure(") >= 4)
check("loader has all origin gates", all(t in loader for t in (
      "الأصل المسجَّل لم يتغير", "لا حذف ولا تعديل لأي ملف قائم", "المتغيّر هو الملفات الجديدة المعلنة فقط",
      "محتوى الملفات المولَّدة", "لا قدرة كانت موجودة فُقدت", "لم يظهر نقص جديد")))
check("loader never touches the user's original", "picked.deleteSync()" in loader
      and "pick.path" in loader and "File(pick.path!)" in loader)
check("loader report builder is pure text", "String buildDevelopmentReportMd(" in loader)
check("outcome carries artifacts", "final List<NasiyahOutputFile> artifacts;" in downloader
      and "noDevelopment" in downloader and "text/markdown" in downloader)
check("workspace remembers archive root", "archiveRoot" in workspace and "'archive_root'" in workspace
      and "_safeArchiveRoot" in workspace)
check("zip writer default unchanged, nested opt-in", "bool allowNestedPaths = false" in bzip
      and "isSafeNestedEntryName" in bzip)
check("SAF Dart passes mimeType (default zip)", "String mimeType = 'application/zip'" in saf
      and "'mimeType': mimeType" in saf)
check("SAF Kotlin accepts mimeType with zip fallback", "mimeType: String? = null" in kt_writer
      and 'call.argument<String>("mimeType")' in kt_handler and '"application/zip"' in kt_writer)

# 3. recipe content
m = re.search(r"_releaseAndroidWorkflow = r'''(.*?)'''", core, flags=re.S)
check("workflow recipe embedded", m is not None)
wf = m.group(1) if m else ""
try:
    import yaml
    doc = yaml.safe_load(wf)
    on = doc.get(True, doc.get("on"))  # PyYAML parses `on` as True
    check("workflow is valid YAML", isinstance(doc, dict))
    check("workflow triggers on strict version tags only",
          on["push"]["tags"] == ["v[0-9]+.[0-9]+.[0-9]+"])
    check("workflow reuses build-android.yml", doc["jobs"]["build"]["uses"] == "./.github/workflows/build-android.yml"
          and doc["jobs"]["build"]["secrets"] == "inherit")
    check("publish needs build and has contents: write", doc["jobs"]["publish"]["needs"] == "build"
          and doc["jobs"]["publish"]["permissions"]["contents"] == "write")
    check("top-level permissions are read-only", doc["permissions"] == {"contents": "read"})
except ImportError:
    check("PyYAML available", False, "(install pyyaml to check the workflow)")
for marker in ("gh release create", "tags:", "build-android.yml", "sha256sum", "contents: write", "secrets: inherit"):
    check(f"workflow has marker {marker!r}", marker in wf)
check("release is neither draft nor prerelease", "--draft" not in wf and "--prerelease" not in wf)
bw = text(ROOT / ".github/workflows/build-android.yml")
check("build-android.yml is callable (recipe prerequisite)", "workflow_call" in bw)
check("build artifact name matches the download step", "name: Idrici-AI-APK" in bw and "name: Idrici-AI-APK" in wf)

# 4. Python mirror on THIS repository
def next_zip_name(name):
    s = name.strip()
    s = re.split(r"[\\/]", s)[-1]
    if s.lower().endswith(".zip"):
        s = s[:-4]
    s = re.sub(r"\s*\(\d+\)$", "", s).strip()
    s = re.sub(r"[\u0000-\u001f:*?\"<>|]", "_", s)
    if not s:
        s = "project"
    mm = re.match(r"^(.*?)(\d+)$", s)
    if not mm:
        return s + "2.zip"
    d = mm.group(2)
    return mm.group(1) + str(int(d) + 1).zfill(len(d)) + ".zip"


for a, b in {"a1.zip": "a2.zip", "a9.zip": "a10.zip", "a09.zip": "a10.zip", "a009.zip": "a010.zip",
             "d.zip": "d2.zip", "A7.ZIP": "A8.zip", "a1 (1).zip": "a2.zip",
             "/x/y/a3.zip": "a4.zip", "we:ird*name1.zip": "we_ird_name2.zip", ".zip": "project2.zip",
             "a99999999999999999999.zip": "a100000000000000000000.zip"}.items():
    check(f"nextZipFileName {a}", next_zip_name(a) == b, f"{next_zip_name(a)} != {b}")


def scan(root_app):
    spec = json.loads(text(root_app / "lib/nasiyah/inventory_spec.json"))
    exts = (".dart", ".kt", ".yml", ".yaml", ".py", ".md")
    status = {}
    for c in spec["checks"]:
        if c["kind"] != "capability":
            continue
        body = ""
        for e in c["files"]:
            p = (root_app / e).resolve()
            if e.endswith("/"):
                for f in sorted(p.rglob("*")):
                    if f.is_file() and f.suffix in exts and f.name != "nasiyah_inventory.dart":
                        body += f.read_text(encoding="utf-8", errors="ignore") + "\n"
            elif p.is_file():
                body += p.read_text(encoding="utf-8", errors="ignore") + "\n"
        hit = [bool(re.search(p, body)) for p in c["all"]]
        ph = any(re.search(p, body) for p in c.get("placeholder", []))
        status[c["id"]] = ("missing" if not any(hit) else "placeholder" if ph
                           else "present" if all(hit) else "partial")
    return status


def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


tmp = Path(tempfile.mkdtemp(prefix="c58_mirror_"))
try:
    repo = tmp / "repo"
    shutil.copytree(ROOT, repo, ignore=shutil.ignore_patterns(".git", "__pycache__", "build"))
    app = repo / "android_app"
    before_status = scan(app)
    gaps_before = {k for k, v in before_status.items() if v != "present"}
    check("mirror: release-publishing is a discovered gap", before_status.get("release-publishing") == "missing",
          str(before_status.get("release-publishing")))
    baseline = {str(p.relative_to(repo)): sha(p) for p in repo.rglob("*") if p.is_file()}
    target = repo / ".github/workflows/release-android.yml"
    check("mirror: recipe target does not exist yet", not target.exists())
    target.write_text(wf, encoding="utf-8")
    after = {str(p.relative_to(repo)): sha(p) for p in repo.rglob("*") if p.is_file()}
    check("mirror: nothing removed", set(baseline) <= set(after))
    check("mirror: nothing altered", all(after[k] == v for k, v in baseline.items()))
    check("mirror: only the declared file added", set(after) - set(baseline) == {".github/workflows/release-android.yml"})
    after_status = scan(app)
    gaps_after = {k for k, v in after_status.items() if v != "present"}
    check("mirror: later scan closes release-publishing", "release-publishing" not in gaps_after)
    check("mirror: no new gap, no lost capability", gaps_after <= gaps_before - {"release-publishing"}
          and all(after_status[k] == "present" for k, v in before_status.items() if v == "present"))
    # nested ZIP (STORED) with original root folder, then verify like the Dart gate
    out = tmp / next_zip_name("d.zip")
    with zipfile.ZipFile(out, "w", zipfile.ZIP_STORED) as z:
        for rel in sorted(after):
            z.write(repo / rel, f"idrici-ai-agent-main/{rel}")
    with zipfile.ZipFile(out) as z:
        check("mirror: zip test() clean", z.testzip() is None)
        names = {i.filename for i in z.infolist()}
        check("mirror: zip entry set = workspace files + root", names == {f"idrici-ai-agent-main/{k}" for k in after})
        check("mirror: every entry matches its SHA-256",
              all(hashlib.sha256(z.read(f"idrici-ai-agent-main/{k}")).hexdigest() == v for k, v in after.items()))
finally:
    shutil.rmtree(tmp, ignore_errors=True)

# 5. balance + tests
for p in (NAS / "nasiyah_self_evolution_core.dart", NAS / "manual_zip_loader.dart", NAS / "nasiyah_menu.dart",
          NAS / "nasiyah_import_analysis.dart", NAS / "nasiyah_workspace.dart", NAS / "code_release_downloader.dart",
          LIB / "backup/backup_zip.dart", LIB / "saf/saf_service.dart", APP / "test/nasiyah/nasiyah_update_test.dart",
          APP / "test/nasiyah/nasiyah_menu_test.dart"):
    check(f"{p.name} balanced", balanced(text(p)))
check("update test count", len(re.findall(r"^\s*test\(", test, flags=re.M)) == 20)
check("menu test covers update", text(APP / "test/nasiyah/nasiyah_menu_test.dart").count("testWidgets('update:") == 4)

print(f"{passed} PASS, {len(failed)} FAIL")
for f in failed:
    print("FAIL:", f)
sys.exit(1 if failed else 0)
