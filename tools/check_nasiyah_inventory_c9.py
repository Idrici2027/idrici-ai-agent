#!/usr/bin/env python3
"""C9 — runs the Nasiyah inventory with the SAME rules as
android_app/lib/nasiyah/nasiyah_inventory.dart (inventory_spec.json) and saves the
result for C10. Read-only on the project. Usage:
  python3 tools/check_nasiyah_inventory_c9.py [--out FILE]   # scan + save
  python3 tools/check_nasiyah_inventory_c9.py --selftest      # logic test
"""
import json, re, sys, tempfile
from pathlib import Path

EXT = (".dart", ".kt", ".yml", ".yaml", ".py", ".md")
SKIP = ("nasiyah_inventory.dart",)
SPEC = "lib/nasiyah/inventory_spec.json"


def collect(root, entries):
    out = []
    for e in entries:
        p = (root / e)
        if e.endswith("/"):
            if p.is_dir():
                out += [f for f in sorted(p.rglob("*"))
                        if f.is_file() and f.name.endswith(EXT) and not f.name.endswith(SKIP)]
        elif p.is_file():
            out.append(p)
    return out


def scan(root):
    spec = json.loads((root / SPEC).read_text(encoding="utf-8"))
    found = []
    for c in spec["checks"]:
        files = collect(root, c["files"])
        text = "\n".join(f.read_text(encoding="utf-8", errors="ignore") for f in files)
        matched = [p for p in c["all"] if re.search(p, text)]
        unmatched = [p for p in c["all"] if p not in matched]
        ph = any(re.search(p, text) for p in c.get("placeholder", []))
        if not matched: st = "missing"
        elif ph: st = "placeholder"
        elif not unmatched: st = "present"
        else: st = "partial"
        found.append({"id": c["id"], "kind": c["kind"], "title": c["title"], "status": st,
                      "severity": c.get("severity", "medium"), "impact": c.get("impact", ""),
                      "matched": matched, "unmatched": unmatched, "files_scanned": len(files)})
    cap = [f for f in found if f["kind"] == "capability"]
    sg = [f for f in found if f["kind"] == "safeguard"]
    ex = [f for f in cap if f["status"] == "present"]
    mi = [f for f in cap if f["status"] != "present"]
    wk = [f for f in sg if f["status"] != "present"]
    return {"inventory_version": 1,
            "summary": {"existing": len(ex), "missing_or_incomplete": len(mi), "weaknesses": len(wk)},
            "existing": ex, "missing_or_incomplete": mi, "weaknesses": wk}


def selftest():
    ok = 0
    with tempfile.TemporaryDirectory() as d:
        r = Path(d); (r / "lib/nasiyah").mkdir(parents=True)
        (r / "lib/a.dart").write_text("class Foo {} bar() {}")
        (r / "lib/b.dart").write_text("_notifyLater(x)")
        (r / SPEC).write_text(json.dumps({"checks": [
            {"id": "p", "kind": "capability", "title": "t", "files": ["lib/"], "all": ["class Foo", "bar\\("]},
            {"id": "q", "kind": "capability", "title": "t", "files": ["lib/"], "all": ["class Foo", "zzz"]},
            {"id": "m", "kind": "safeguard", "title": "t", "files": ["lib/"], "all": ["nothing"]},
            {"id": "h", "kind": "capability", "title": "t", "files": ["lib/b.dart"], "all": ["_notify"],
             "placeholder": ["_notifyLater\\("]},
            {"id": "n", "kind": "capability", "title": "t", "files": ["nodir/", "nofile.dart"], "all": ["x"]}]}))
        s = {f["id"]: f["status"] for f in
             scan(r)["existing"] + scan(r)["missing_or_incomplete"] + scan(r)["weaknesses"]}
        exp = {"p": "present", "q": "partial", "m": "missing", "h": "placeholder", "n": "missing"}
        for k, v in exp.items():
            assert s[k] == v, (k, s[k], v); ok += 1
    print(f"selftest OK ({ok} assertions)")


if __name__ == "__main__":
    if "--selftest" in sys.argv:
        selftest(); sys.exit(0)
    app = Path(__file__).resolve().parent.parent / "android_app"
    out = Path(sys.argv[sys.argv.index("--out") + 1]) if "--out" in sys.argv \
        else app.parent / "IDRICI_NASIYAH_INVENTORY_C9.json"
    rep = scan(app)
    out.write_text(json.dumps(rep, ensure_ascii=False, indent=2), encoding="utf-8")
    print("saved", out, rep["summary"])
