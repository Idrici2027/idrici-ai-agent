#!/usr/bin/env python3
"""Summarize `flutter test --file-reporter json:` logs into Markdown.
Usage: summarize_flutter_results.py <logs_dir>
Counts only what the JSON logs actually contain; a missing log is reported
as NOT RUN, never as a pass."""
import json
import sys
from pathlib import Path

d = Path(sys.argv[1])
print("## B129D Flutter test results\n")
print("| Suite | Passed | Failed | Skipped | Status |\n|---|---|---|---|---|")
for name, f in (("backup", "04-test-backup.json"), ("brain", "05-test-brain.json"), ("saf", "06-test-saf.json")):
    p = d / f
    if not p.exists():
        print(f"| {name} | - | - | - | NOT RUN (no log) |"); continue
    tests, res, ok_final = {}, {}, None
    for line in p.read_text(encoding="utf-8", errors="replace").splitlines():
        try: e = json.loads(line)
        except ValueError: continue
        if e.get("type") == "testStart":
            t = e["test"]
            if not t.get("name", "").startswith("loading "):
                tests[t["id"]] = t
        elif e.get("type") == "testDone" and e["testID"] in tests and not e.get("hidden"):
            res[e["testID"]] = (e["result"], e.get("skipped", False))
        elif e.get("type") == "done":
            ok_final = e.get("success")
    passed = sum(1 for r, s in res.values() if r == "success" and not s)
    skipped = sum(1 for _, s in res.values() if s)
    failed = sum(1 for r, s in res.values() if r != "success" and not s)
    status = "PASS" if ok_final and not failed else "FAIL"
    if ok_final is None: status = "INCOMPLETE (no 'done' event: compile error or crash)"
    print(f"| {name} | {passed} | {failed} | {skipped} | {status} |")
print("\nPass/fail above reflects these CI logs only. It is not a statement about installing or running on a phone.")
