#!/usr/bin/env python3
"""Focused C22 structural checks. Does NOT execute or compile Dart.

Usage: python3 C22_tools/method_access_check.py [--baseline DIR_OF_C21_PACKAGE]

Checks that android_app/lib/methods/ is a thin access layer over the existing
method sources (no parallel library, no duplicated methods), that the two
consumers use it, that no original method source changed, and that nothing was
removed. With --baseline it also diffs the changed-file set against C21.
"""
import argparse
import hashlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "nasiyah_workspaces/c12-zip-reader/source"
APP = SRC / "android_app"
LIB = APP / "lib"
M = LIB / "methods"
ORIG_LIB = LIB / "brain/method_library.dart"
ORIG_SUG = LIB / "nasiyah/nasiyah_method_suggester.dart"

passed = 0


def require(cond, msg):
    global passed
    if not cond:
        raise SystemExit("FAIL " + msg)
    passed += 1
    print("PASS " + msg)


def read(p):
    return p.read_text(encoding="utf-8")


def code_only(src):
    """Drop comments and string literals (good enough for these files)."""
    src = re.sub(r"/\*.*?\*/", "", src, flags=re.S)
    src = re.sub(r"//[^\n]*", "", src)
    src = re.sub(r"'(?:\\.|[^'\\\n])*'", "''", src)
    src = re.sub(r'"(?:\\.|[^"\\\n])*"', '""', src)
    return src


def tops(p):
    s = read(p)
    n = set()
    for m in re.finditer(r"^(?:abstract |final |base |sealed |interface )*(?:class|enum|typedef|mixin)\s+([A-Za-z]\w*)", s, re.M):
        n.add(m.group(1))
    for m in re.finditer(r"^(?:const |final )(?:[\w<>?,\[\] ]+?\s+)?([a-zA-Z]\w*)\s*=", s, re.M):
        n.add(m.group(1))
    for m in re.finditer(r"^(?:[A-Z]\w*(?:<[^>]*>)?\??|void|bool|int|String)\s+([a-zA-Z]\w*)\s*\(", s, re.M):
        n.add(m.group(1))
    return {x for x in n if not x.startswith("_")}


def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


ap = argparse.ArgumentParser()
ap.add_argument("--baseline")
args = ap.parse_args()

# ---- 1. shape of lib/methods ------------------------------------------------
files = sorted(p.name for p in M.glob("*.dart"))
require(files == ["method_directory.dart", "method_entry.dart", "methods.dart"],
        f"lib/methods holds exactly the three expected files: {files}")
require(sorted(p.name for p in M.iterdir()) == files, "no other file kinds in lib/methods")
barrel = read(M / "methods.dart")
exports = re.findall(r"^export '([^']+)';", barrel, re.M)
require(exports == ["../brain/method_library.dart", "../nasiyah/nasiyah_method_suggester.dart",
                    "method_directory.dart", "method_entry.dart"],
        f"barrel re-exports the two original sources and the two access files: {exports}")
require(all((M / e).resolve().exists() for e in exports), "every barrel export target exists")
require(not re.search(r"^export '[^']+'\s+(show|hide)", barrel, re.M),
        "barrel exports whole libraries (nothing renamed, hidden or wrapped)")

# ---- 2. no parallel library / no duplicated methods ---------------------------
new_code = {p.name: code_only(read(p)) for p in M.glob("*.dart")}
all_new = "\n".join(new_code.values())
for banned, why in [
    (r"\bMethodLibrary\s*\(", "no second MethodLibrary instance created"),
    (r"\bMethodRecord\s*\(", "no MethodRecord constructed (no copy of a user method)"),
    (r"\bRegisteredMethod\s*\(", "no RegisteredMethod declared (built-in list not copied)"),
    (r"\bMethodSuggestion\s*\(", "no MethodSuggestion declared (catalog not copied)"),
    (r"dart:io|File\s*\(|\.writeAs|\.rename\s*\(", "no file I/O in lib/methods"),
    (r"\.addName\s*\(|\.research\s*\(|\.deleteMethod\s*\(|\.explain\s*\(|\.newExam\s*\(", "no library mutation or remote call in lib/methods"),
    (r"\bFuture<[^>]*>\s+(addName|research|explain|deleteMethod|newExam|gradeExam)\b", "no re-declared library operation"),
]:
    require(not re.search(banned, all_new), why)

# literal names of existing methods must not be re-typed under lib/methods
sug = read(ORIG_SUG)
names = re.findall(r"RegisteredMethod\(\s*name:\s*'([^']+)'", sug)
require(len(names) == 4, f"original built-in registry still lists 4 methods: {names}")
sug_names = re.findall(r"methodName:\s*'([^']+)'", sug)
require(len(sug_names) == 6, f"original catalog still lists 6 suggestions: {len(sug_names)}")
raw_new = "\n".join(read(p) for p in M.glob("*.dart"))
dup = [n for n in names + sug_names if n in raw_new]
require(not dup, f"no existing method name is re-typed in lib/methods: {dup}")

# public identifiers: unique across all of lib/
declared = {}
for p in LIB.rglob("*.dart"):
    for n in tops(p):
        declared.setdefault(n, []).append(str(p.relative_to(LIB)))
clash = {n: v for n, v in declared.items() if len(v) > 1 and any(x.startswith("methods/") for x in v)}
require(not clash, f"new public names do not exist anywhere else in lib/: {clash}")
new_names = set().union(*(tops(p) for p in M.glob("*.dart")))
require(new_names == {"MethodDirectory", "MethodEntry", "MethodKind", "userMethodsOrigin", "suggestedMethodsOrigin"},
        f"lib/methods declares only the access types: {sorted(new_names)}")

# ---- 3. entries point at their sources ---------------------------------------
entry = read(M / "method_entry.dart")
require("source: record" in entry and "source: method" in entry and "source: suggestion" in entry,
        "each MethodEntry factory keeps the original object as source")
require("origin: method.where" in entry, "built-in origin is the original `where` field")
for sym, f in [("method_library.dart", "../brain/method_library.dart"),
               ("nasiyah_method_suggester.dart", "../nasiyah/nasiyah_method_suggester.dart")]:
    require(f"import '{f}';" in entry and f"import '{f}';" in read(M / "method_directory.dart"),
            f"access files import the original {sym} (not a copy)")
dirsrc = read(M / "method_directory.dart")
require("builtInRegisteredMethods" in dirsrc and "methodSuggestionCatalog" in dirsrc and "lib.load(" in dirsrc,
        "directory reads builtInRegisteredMethods, methodSuggestionCatalog and MethodLibrary.load")
for path_literal in re.findall(r"'(android_app/lib/[^' ]+\.dart)", entry):
    require((SRC / path_literal).exists(), f"origin path exists: {path_literal}")

# ---- 4. consumers use the single entry ---------------------------------------
direct = []
for p in list(LIB.rglob("*.dart")) + list((APP / "test").rglob("*.dart")):
    rel = str(p.relative_to(APP))
    if rel.startswith("lib/methods/") or rel == "lib/brain/method_library.dart":
        continue
    if re.search(r"import '[^']*brain/method_library\.dart'", read(p)):
        direct.append(rel)
require(direct == ["test/brain/method_library_test.dart"],
        f"only the C3 unit test (which tests the original file) still imports it directly: {direct}")
for f in ["home_screen.dart", "method_library_screen.dart"]:
    require("import 'methods/methods.dart';" in read(LIB / f), f"{f} imports methods/methods.dart")
    require("brain/method_library.dart'" not in read(LIB / f), f"{f} no longer imports the original directly")
# no imported-name clash for those two consumers
allm = new_names | tops(ORIG_LIB) | tops(ORIG_SUG)
for f in ["home_screen.dart", "method_library_screen.dart"]:
    s = read(LIB / f)
    own = tops(LIB / f)
    require(not (own & allm), f"{f}: no own public name collides with the barrel")
    for imp in re.findall(r"^import '(?!dart:|package:)([^']+)';", s, re.M):
        p = (LIB / f).parent / imp
        if p.exists() and not imp.startswith("methods/"):
            require(not (tops(p) & allm), f"{f}: {imp} exports no name that collides with the barrel")

# ---- 5. originals untouched, nothing removed ---------------------------------
if args.baseline:
    B = Path(args.baseline) / "nasiyah_workspaces/c12-zip-reader/source"
    for rel in ["android_app/lib/brain/method_library.dart",
                "android_app/lib/nasiyah/nasiyah_method_suggester.dart",
                "android_app/lib/chat_api.dart",
                "android_app/test/brain/method_library_test.dart",
                "android_app/test/nasiyah/nasiyah_method_suggester_test.dart"]:
        require(sha(SRC / rel) == sha(B / rel), f"unchanged byte for byte: {rel}")
    changed, added = [], []
    for p in sorted(x for x in SRC.rglob("*") if x.is_file()):
        rel = str(p.relative_to(SRC))
        q = B / rel
        if not q.exists():
            added.append(rel)
        elif sha(p) != sha(q):
            changed.append(rel)
    removed = [str(x.relative_to(B)) for x in B.rglob("*") if x.is_file() and not (SRC / x.relative_to(B)).exists()]
    require(removed == [], f"no file removed vs C21: {removed}")
    require(changed == ["android_app/lib/home_screen.dart", "android_app/lib/method_library_screen.dart"],
            f"only the two consumers changed: {changed}")
    require(added == ["android_app/lib/methods/method_directory.dart", "android_app/lib/methods/method_entry.dart",
                      "android_app/lib/methods/methods.dart", "android_app/test/methods/method_directory_test.dart"],
            f"only the three access files and their test were added: {added}")
    for rel in changed:
        a, b = read(SRC / rel).splitlines(), read(B / rel).splitlines()
        require(sorted(set(b) - set(a)) in ([ "import 'brain/method_library.dart';"],) or
                sorted(set(b) - set(a)) == ["import 'brain/method_library.dart';"],
                f"{rel}: the only line removed is the direct import")
        require(sorted(set(a) - set(b)) == ["import 'methods/methods.dart';"],
                f"{rel}: the only line added is the unified import")
    # declarations of the original sources: none removed
    for rel in ["android_app/lib/brain/method_library.dart", "android_app/lib/nasiyah/nasiyah_method_suggester.dart"]:
        require(tops(SRC / rel) == tops(B / rel), f"public declarations unchanged in {rel}")
else:
    print("SKIP baseline comparison (no --baseline given)")

# ---- 6. test file sanity -------------------------------------------------------
t = read(APP / "test/methods/method_directory_test.dart")
require(len(re.findall(r"^\s*test\(", t, re.M)) == 8, "8 Dart tests present")
require("package:idrici_ai/methods/methods.dart" in t, "tests import the unified entry")
for needle in ["identical(", "findById", "libraryNamesConsulted", "MethodKind.suggested"]:
    require(needle in t, f"tests cover: {needle}")

print(f"\nMODEL RESULT: {passed} checks passed. Dart was NOT compiled or run.")
