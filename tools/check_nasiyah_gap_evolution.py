#!/usr/bin/env python3
"""Structural + logic-mirror check for C57 (discovered gap -> evolution queue).

Dart/Flutter are not available where this runs, so this does NOT replace
`flutter test`. It verifies:
  * the link was made by modifying the EXISTING modules (no new lib file, no new
    engine class, no class-name collision);
  * the core stays free of I/O, network and process operations;
  * wiring: core.observeGapReport <- coordinator <- import analyzer <- menu <- home;
  * a Python mirror of the core's gap logic (open / recurring / idempotent /
    closure / eviction / ordering) behaves as the Dart tests expect. The mirror
    checks the ALGORITHM, not the Dart source.

Usage: python3 tools/check_nasiyah_gap_evolution.py [--baseline c.zip]
"""
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LIB = ROOT / "android_app" / "lib"
NAS = LIB / "nasiyah"
CORE = NAS / "nasiyah_self_evolution_core.dart"
COORD = NAS / "nasiyah_model_evolution_coordinator.dart"
ANALYSIS = NAS / "nasiyah_import_analysis.dart"
MENU = NAS / "nasiyah_menu.dart"
HOME = LIB / "home_screen.dart"
TEST = ROOT / "android_app" / "test" / "nasiyah" / "nasiyah_gap_evolution_test.dart"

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


core, coord, analysis, menu, home, test = (text(p) for p in (CORE, COORD, ANALYSIS, MENU, HOME, TEST))
core_code = strip_comments(core)

# 1. imports resolve
for p in (CORE, COORD, ANALYSIS, MENU, TEST):
    for imp in re.findall(r"^import '([^']+)'", text(p), flags=re.M):
        if imp.startswith("dart:") or imp.startswith("package:flutter"):
            continue
        if imp.startswith("package:idrici_ai/"):
            check(f"{p.name}: {imp}", (LIB / imp[len("package:idrici_ai/"):]).exists())
        else:
            check(f"{p.name}: {imp}", (p.parent / imp).resolve().exists())

# 2. existing modules extended, not duplicated
for sym in ("CapabilityGapReport", "CapabilityGapPriority"):
    check(f"core reuses {sym} from C20", sym in core)
check("core reuses C21 report", "MethodSuggestionReport" in core)
check("detector defines the reused types",
      "class CapabilityGapReport" in text(NAS / "nasiyah_capability_gap_detector.dart")
      and "enum CapabilityGapPriority" in text(NAS / "nasiyah_capability_gap_detector.dart"))
new_classes = {"EvolutionResolution", "GapSyncResult", "_Ranked",
               "EvolutionDevelopmentRecipe", "EvolutionDevelopmentSkip", "EvolutionDevelopmentSelection"}  # C58 value types
defined = set(re.findall(r"^(?:abstract )?(?:class|enum) (\w+)", core_code, flags=re.M))
check("core defines the original + only the new value classes",
      defined == {"EvolutionSignalType", "EvolutionObservation", "EvolutionProposal",
                  "NasiyahSelfEvolutionCore"} | new_classes, str(sorted(defined)))
others = set()
for p in LIB.rglob("*.dart"):
    if p != CORE:
        others |= set(re.findall(r"^(?:abstract )?(?:class|enum) (\w+)", strip_comments(text(p)), flags=re.M))
check("no new class collides with existing code", not (new_classes & others), str(new_classes & others))
check("no engine/manager/service class created", not re.search(r"class \w*(Engine|Manager|Service|Runner)\b", core_code))
check("original public API kept",
      all(s in core_code for s in ("void observe(", "void observeEvaluation(", "List<EvolutionProposal> propose()",
                                  "List<EvolutionObservation> get observations", "this.maxObservations = 200")))

# 3. core is still memory-only
for token in ("dart:io", "File(", "Directory(", "HttpClient", "http.", "Socket", "Process.", "Isolate.",
              "writeAsString", "rootBundle", "eval(", "DateTime.now"):
    check(f"core has no `{token}`", token not in core_code)

# 4. wiring
check("core.observeGapReport defined", "GapSyncResult observeGapReport(CapabilityGapReport report," in core_code)
check("core closes by later evidence", "_resolutions.add(EvolutionResolution(" in core_code
      and "closedByEvidenceRef: evidenceRef" in core_code)
check("core is idempotent per analysis", "prior.evidenceRef == evidenceRef" in core_code)
check("core protects gaps from eviction", "indexWhere((o) => o.gapId == null)" in core_code)
check("coordinator delegates", "core.observeGapReport(report, methods: methods, evidenceRef: evidenceRef)" in coord
      and "core.resolutions" in coord)
check("analyzer takes optional core", "NasiyahSelfEvolutionCore? evolution," in analysis
      and "_evolution = evolution," in analysis)
check("analyzer feeds only a complete gap report", "evolutionCore != null && gaps != null" in analysis
      and "evolutionCore.observeGapReport(gaps," in analysis)
check("analyzer evidence names the analyzed workspace", "evidenceRef ?? 'import:$workspaceId'" in analysis)
check("analyzer keeps its read-only defences", all(t not in strip_comments(analysis) for t in
      ("writeAsString", ".deleteSync", ".save(", ".refresh(", ".begin(", ".finish(", "HttpClient", "Process.")))
check("analyzer summary shows the link", "ربط النقص بالتطور" in analysis)
check("menu passes the core to the analyzer", "evolution: widget.evolutionCore" in menu
      and "final NasiyahSelfEvolutionCore? evolutionCore;" in menu)
check("home passes the SAME shared core", "evolutionCore: _evolutionCore," in home
      and home.count("final NasiyahSelfEvolutionCore _evolutionCore") == 1)
check("UnifiedBrain untouched in feeding path", "evolution.observe(EvolutionObservation(id: id," in text(LIB / "neural" / "unified_brain.dart"))
check("update button is real since C58 (no placeholder call)", "_notifyLater(" not in menu and "updatePreviousCode" in menu)

# 5. balance + tests
for p in (CORE, COORD, ANALYSIS, MENU, HOME, TEST):
    check(f"{p.name} balanced", balanced(text(p)))
check("test count", len(re.findall(r"^\s*test\(", test, flags=re.M)) == 11)

# 6. Python mirror of the core's gap logic (algorithm check only)
RANK = {"high": 0, "medium": 1, "low": 2, "unknown": 3}


class Core:
    def __init__(self, cap=200):
        self.cap, self.obs, self.res = cap, [], []

    def observe(self, o):
        i = next((k for k, x in enumerate(self.obs) if x["id"] == o["id"]), -1)
        if i >= 0:
            o = dict(o, occ=self.obs[i]["occ"] + 1)
            del self.obs[i]
        self.obs.append(o)
        while len(self.obs) > self.cap:
            v = next((k for k, x in enumerate(self.obs) if x["gap"] is None), 0)
            del self.obs[v]

    def sync(self, gaps, ev):
        if not ev.strip():
            raise ValueError
        opened, rec, same, cur = [], [], [], set()
        for g in gaps:
            cur.add(g[0])
            prior = next((x for x in self.obs if x["id"] == "gap:" + g[0]), None)
            if prior and prior["ev"] == ev:
                same.append(g[0])
                continue
            self.observe(dict(id="gap:" + g[0], gap=g[0], pri=g[1], ev=ev, occ=1))
            (opened if prior is None else rec).append(g[0])
        resolved = []
        for o in list(self.obs):
            if o["gap"] is not None and o["gap"] not in cur:
                self.obs.remove(o)
                self.res.append((o["gap"], ev, o["occ"]))
                resolved.append(o["gap"])
        return opened, rec, same, resolved

    def propose(self):
        order = [(RANK[o["pri"]], -o["occ"], i, o["gap"]) for i, o in enumerate(self.obs) if o["gap"] is not None]
        return [g for *_, g in sorted(order)]


c = Core()
check("mirror: open + priority order", c.sync([("low-1", "low"), ("high-1", "high")], "import:1")[0] == ["low-1", "high-1"]
      and c.propose() == ["high-1", "low-1"])
check("mirror: idempotent", c.sync([("low-1", "low"), ("high-1", "high")], "import:1")[2] == ["low-1", "high-1"]
      and all(o["occ"] == 1 for o in c.obs))
r = c.sync([("high-1", "high")], "import:2")
check("mirror: recurring + closure by later evidence", r[1] == ["high-1"] and r[3] == ["low-1"]
      and c.res == [("low-1", "import:2", 1)] and c.propose() == ["high-1"])
c2 = Core(3)
c2.sync([("g", "high")], "import:1")
for i in range(10):
    c2.observe(dict(id=f"turn-{i}", gap=None, pri="unknown", ev="v", occ=1))
check("mirror: noise cannot evict a gap", len(c2.obs) == 3 and any(o["gap"] == "g" for o in c2.obs))
c3 = Core()
c3.sync([("a", "medium"), ("b", "medium")], "import:1")
c3.sync([("b", "medium")], "import:2")
c3.sync([("a", "medium"), ("b", "medium")], "import:3")
check("mirror: recurring first on equal priority", c3.propose() == ["b", "a"], str(c3.propose()))
try:
    c3.sync([], " ")
    check("mirror: empty evidence rejected", False)
except ValueError:
    check("mirror: empty evidence rejected", True)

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
    added = sorted(set(now) - set(orig))
    check("no file removed", not removed, str(removed))
    allowed_changed = {
        "android_app/lib/nasiyah/nasiyah_self_evolution_core.dart",
        "android_app/lib/nasiyah/nasiyah_model_evolution_coordinator.dart",
        "android_app/lib/nasiyah/nasiyah_import_analysis.dart",
        "android_app/lib/nasiyah/nasiyah_menu.dart",
        "android_app/lib/home_screen.dart",
        "tools/run_all_brain_checks.py", "tools/check_nasiyah_zip_analysis.py",
        "CHANGES.md", "IDRICI_PROGRESS.md",
    }
    check("only expected files changed", set(changed) <= allowed_changed, str(sorted(set(changed) - allowed_changed)))
    check("no new lib file (no parallel system)", not [a for a in added if a.startswith("android_app/lib/")], str(added))
    print("changed:", changed)
    print("added:", added)

print(f"{passed} PASS, {len(failed)} FAIL")
for f in failed:
    print("FAIL:", f)
sys.exit(1 if failed else 0)
