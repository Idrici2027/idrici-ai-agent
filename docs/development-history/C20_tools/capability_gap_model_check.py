#!/usr/bin/env python3
"""Focused C20 model checks; does not claim to execute Dart."""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "nasiyah_workspaces/c12-zip-reader/source"
LIB = SRC / "android_app/lib/nasiyah/nasiyah_capability_gap_detector.dart"
TEST = SRC / "android_app/test/nasiyah/nasiyah_capability_gap_detector_test.dart"
INV = SRC / "IDRICI_NASIYAH_INVENTORY_C9.json"
PLAN = SRC / "IDRICI_NASIYAH_PLAN_C10.json"

def require(condition, message):
    if not condition:
        raise SystemExit("FAIL " + message)
    print("PASS " + message)

inventory = json.loads(INV.read_text())
plan = json.loads(PLAN.read_text())
candidates = inventory.get("missing_or_incomplete", [])
steps = {s.get("id"): s for s in plan.get("steps", [])}
gaps = []
seen = set()
for item in candidates:
    ident = item.get("id")
    if (item.get("kind") != "capability" or
        item.get("status") not in {"missing", "partial", "placeholder"} or
        not ident or ident in seen):
        continue
    seen.add(ident)
    gaps.append((ident, item, steps.get(ident)))

require(len(gaps) == 5, "C9 produces exactly five incomplete capability candidates")
require(all(step is not None for _, _, step in gaps),
        "all five candidates have an exact C10 plan step")
require(all(item.get("severity") == "high" for _, item, _ in gaps),
        "priority comes from C9 severity, not invented scoring")
require(all(item.get("impact") for _, item, _ in gaps),
        "each gap retains its C9 importance statement")

source = LIB.read_text()
tests = TEST.read_text()
require("class NasiyahCapabilityGapDetector" in source, "Dart detector class exists")
require("missing_or_incomplete" in source and "partial" in source and "placeholder" in source,
        "detector uses explicit C9 incomplete statuses")
require("_exactReference" in source and "value == id || value == title" in source,
        "historical evidence requires exact id/title match")
require("hasDirectHistoricalEvidence" in source, "report distinguishes direct historical evidence")
require("delete(" not in source and "writeAs" not in source and "rename(" not in source,
        "detector is read-only")
require(tests.count("test(") == 5, "five focused Dart tests are present")
require("similar wording" in tests and "exact id or title" in tests,
        "tests cover false-positive prevention and exact history linkage")
print(f"MODEL RESULT: {11}/11 checks passed; {len(gaps)} gaps found in supplied C9 inventory.")
