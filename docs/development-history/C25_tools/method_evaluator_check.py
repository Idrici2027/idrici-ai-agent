#!/usr/bin/env python3
"""C25 package-level checks; static only, does not execute Dart/Flutter."""
from pathlib import Path
import hashlib, json, sys
ROOT = Path(__file__).resolve().parents[1]
WS = ROOT / "nasiyah_workspaces/c12-zip-reader"
APP = WS / "source/android_app"
EVAL = APP / "lib/methods/method_evaluator.dart"
TEST = APP / "test/methods/method_evaluator_test.dart"
METHODS = APP / "lib/methods/methods.dart"
MANIFEST = WS / "workspace.json"
checks = []
def check(label, ok, detail=""):
    checks.append((label, bool(ok), detail))
e, t, m = EVAL.read_text(), TEST.read_text(), METHODS.read_text()
check("evaluator is exported from methods.dart", "export 'method_evaluator.dart';" in m)
check("result records method and test IDs", all(x in e for x in ["methodId", "testId", "'method_id'", "'test_id'"]))
check("elapsed time is measured", "Stopwatch()" in e and "elapsedMicroseconds" in e)
check("resource measurement limitation is explicit", "RAM/CPU" in e)
check("accuracy and constraints are serialized", all(x in e for x in ["accuracy", "constraints"]))
for token, label in [
    ("sha256-known-vector", "SHA-256 vector"),
    ("crc32-vectors-and-streaming", "CRC-32 and chunking"),
    ("deflate-roundtrip-and-invalid-input", "DEFLATE round-trip and malformed ZIP"),
    ("atomic-write-roundtrip-replace", "atomic write and replacement"),
    ("throwsA(isA<ReleaseZipException>())", "invalid ZIP rejection"),
    ("crc32Update(0, const <int>[])", "empty CRC input"),
    ("FileMethodRegistryStore", "actual atomic store implementation"),
]:
    check("test: " + label, token in t)
manifest = json.loads(MANIFEST.read_text())
for rel in ["android_app/lib/methods/methods.dart",
            "android_app/lib/methods/method_evaluator.dart",
            "android_app/test/methods/method_evaluator_test.dart"]:
    expected = manifest["current"].get(rel)
    actual = hashlib.sha256((WS / "source" / rel).read_bytes()).hexdigest()
    check("workspace hash: " + rel, expected == actual, f"{expected} != {actual}")
for label, ok, detail in checks:
    print(("PASS" if ok else "FAIL") + " | " + label + ((" | " + detail) if detail else ""))
print(f"SUMMARY {sum(ok for _,ok,_ in checks)}/{len(checks)}")
sys.exit(0 if all(ok for _,ok,_ in checks) else 1)
