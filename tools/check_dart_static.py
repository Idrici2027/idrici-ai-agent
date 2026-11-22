#!/usr/bin/env python3
"""B129D static Dart sanity check. This is NOT a compiler.

It only verifies, without any SDK:
  * every relative import / part target exists;
  * every package:idrici_ai/... import maps to a file under android_app/lib;
  * every other package:<name>/ import is declared in pubspec.yaml (or is
    flutter / flutter_test / a Dart SDK library);
  * brackets are balanced in every Dart file (strings/comments stripped).
Passing means nothing about type errors, null safety or test results.
"""
import re
import sys
from pathlib import Path

APP = Path(__file__).resolve().parent.parent / "android_app"
IMPORT = re.compile(r"""^\s*(?:import|export|part)\s+['"]([^'"]+)['"]""", re.M)
failures, checked = [], 0

pub = (APP / "pubspec.yaml").read_text(encoding="utf-8")
declared = set(re.findall(r"^  ([a-z_0-9]+):", pub, re.M)) | {"flutter", "flutter_test"}

def strip(src: str) -> str:
    """Return code with comments and string literals removed. Handles raw
    strings, triple quotes and nested ${...} interpolation (which may contain
    strings of the same quote character)."""
    n = len(src)

    def code(i, stop_on_brace):
        out, depth = [], 0
        while i < n:
            c = src[i]
            if src.startswith("//", i):
                while i < n and src[i] != "\n": i += 1
            elif src.startswith("/*", i):
                j = src.find("*/", i + 2); i = n if j < 0 else j + 2
            elif c in "'\"" :
                raw = i > 0 and src[i - 1] == "r" and (i < 2 or not (src[i - 2].isalnum() or src[i - 2] == "_"))
                i = string(i, raw)
            else:
                if stop_on_brace:
                    if c == "{": depth += 1
                    elif c == "}":
                        if depth == 0: return "".join(out), i + 1
                        depth -= 1
                out.append(c); i += 1
        return "".join(out), i

    def string(i, raw):
        q = src[i]
        triple = src.startswith(q * 3, i)
        end = q * 3 if triple else q
        i += len(end)
        while i < n and not src.startswith(end, i):
            if src[i] == "\\" and not raw:
                i += 2
            elif src.startswith("${", i) and not raw:
                _, i = code(i + 2, True)
            else:
                i += 1
        return i + len(end)

    return code(0, False)[0]

for f in sorted(APP.rglob("*.dart")):
    if "web3d" in f.parts: continue
    checked += 1
    src = f.read_text(encoding="utf-8")
    for imp in IMPORT.findall(src):
        if imp.startswith("dart:"): continue
        if imp.startswith("package:idrici_ai/"):
            t = APP / "lib" / imp[len("package:idrici_ai/"):]
        elif imp.startswith("package:"):
            pkg = imp[len("package:"):].split("/")[0]
            if pkg not in declared:
                failures.append(f"{f.relative_to(APP)}: undeclared package {pkg}")
            continue
        else:
            t = (f.parent / imp).resolve()
        if not t.exists():
            failures.append(f"{f.relative_to(APP)}: missing import target {imp}")
    s, stack = strip(src), []
    pairs = {")": "(", "]": "[", "}": "{"}
    for ch in s:
        if ch in "([{": stack.append(ch)
        elif ch in pairs:
            if not stack or stack.pop() != pairs[ch]:
                failures.append(f"{f.relative_to(APP)}: unbalanced '{ch}'"); break
    else:
        if stack: failures.append(f"{f.relative_to(APP)}: unclosed '{stack[-1]}'")

print(f"checked {checked} Dart files; {len(failures)} problem(s)")
for m in failures: print("FAIL", m)
print("NOTE: static only - not a compile, not a test run.")
sys.exit(1 if failures else 0)
