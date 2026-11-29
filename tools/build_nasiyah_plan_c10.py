#!/usr/bin/env python3
"""C10 — builds the Nasiyah development plan from the SAVED C9 inventory with the
SAME algorithm as android_app/lib/nasiyah/nasiyah_plan.dart. It does not re-scan the
project and changes no capability. Usage:
  python3 tools/build_nasiyah_plan_c10.py [--out FILE]   # build + save + verify paths
  python3 tools/build_nasiyah_plan_c10.py --selftest
"""
import json, sys
from pathlib import Path

SEV = {"high": 3, "medium": 2, "low": 1}
BONUS = {"missing": 2, "placeholder": 1, "partial": 1}


def build(inv, cat):
    entries = cat["entries"]
    items = [f for k in ("missing_or_incomplete", "weaknesses") for f in inv.get(k, [])]
    nodes, unmapped = {}, []
    for f in items:
        (nodes.__setitem__(f["id"], f) if f["id"] in entries else unmapped.append(f["id"]))
    deps = lambda i: [d for d in entries[i].get("depends_on", []) if d in nodes]
    unb = {i: 0 for i in nodes}
    for i in nodes:
        for d in deps(i):
            unb[d] += 1
    score = lambda i: SEV.get(nodes[i]["severity"], 2) * 10 + unb[i] * 5 + BONUS.get(nodes[i]["status"], 0)
    placed, rem = [], set(nodes)
    while rem:
        ready = sorted((i for i in rem if all(d in placed for d in deps(i))), key=lambda i: (-score(i), i))
        nxt = ready[0] if ready else sorted(rem, key=lambda i: -score(i))[0]
        placed.append(nxt); rem.discard(nxt)
    steps = []
    for n, i in enumerate(placed, 1):
        f, e, d = nodes[i], entries[i], deps(i)
        why = [f"الخطورة: {f['severity']}"]
        if f.get("impact"): why.append(f"الأثر: {f['impact']}")
        if unb[i]: why.append(f"يفتح {unb[i]} خطوة لاحقة")
        if d: why.append("يأتي بعد: " + "، ".join(d))
        steps.append({"order": n, "id": i, "title": f["title"], "gap": f"{f['status']}: {f['title']}",
                      "priority_reason": " — ".join(why), "files_modify": e["files_modify"],
                      "files_create": e["files_create"], "expected_result": e["expected"],
                      "success_test": e["test"], "depends_on": d,
                      "open_questions": e.get("open_questions", []), "score": score(i)})
    return {"plan_version": 1,
            "source": "IDRICI_NASIYAH_INVENTORY_C9.json (saved results, not re-scanned)",
            "summary": {"steps": len(steps), "unmapped": len(unmapped)},
            "steps": steps, "unmapped": sorted(unmapped)}


def selftest():
    cat = {"entries": {k: {"depends_on": dp, "files_modify": [], "files_create": [], "expected": "e", "test": "t"}
                       for k, dp in {"a": [], "b": ["a"], "c": [], "d": ["zz"]}.items()}}
    f = lambda i, s, st="missing": {"id": i, "title": i, "status": st, "severity": s, "impact": ""}
    inv = {"missing_or_incomplete": [f("b", "high"), f("a", "low"), f("x", "high")],
           "weaknesses": [f("c", "medium"), f("d", "low")]}
    p = build(inv, cat)
    order = [s["id"] for s in p["steps"]]
    assert order.index("a") < order.index("b"), order      # dependency respected
    assert order == ["c", "a", "b", "d"], order            # c=22 > a=17 (ready first); then b=32 > d=12
    assert p["unmapped"] == ["x"] and "x" not in order     # unknown id: no invented step
    d = next(s for s in p["steps"] if s["id"] == "d")
    assert d["depends_on"] == []                           # dep not in inventory ignored
    assert build({}, cat)["steps"] == []
    print("selftest OK (6 assertions)")


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        selftest(); sys.exit(0)
    root = Path(__file__).resolve().parent.parent
    inv = json.loads((root / "IDRICI_NASIYAH_INVENTORY_C9.json").read_text(encoding="utf-8"))
    cat = json.loads((root / "android_app/lib/nasiyah/plan_catalog.json").read_text(encoding="utf-8"))
    plan = build(inv, cat)
    bad = [(s["id"], f) for s in plan["steps"] for f in s["files_modify"] if not (root / f).is_file()]
    assert not bad, f"files_modify must exist: {bad}"
    out = Path(sys.argv[sys.argv.index("--out") + 1]) if "--out" in sys.argv else root / "IDRICI_NASIYAH_PLAN_C10.json"
    out.write_text(json.dumps(plan, ensure_ascii=False, indent=2), encoding="utf-8")
    print("saved", out, plan["summary"])
    for s in plan["steps"]:
        print(s["order"], s["id"], s["score"], s["depends_on"])
