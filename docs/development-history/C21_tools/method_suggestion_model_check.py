#!/usr/bin/env python3
"""Focused C21 model checks. Does NOT execute Dart.

It (1) re-derives the C20 gaps from the saved C9/C10 data, (2) checks each gap
against the CURRENT workspace source, (3) parses the Dart suggestion catalog and
validates its content, grounding facts, sources and de-duplication data, (4) runs
a Python model of the Dart suggester over scenarios that mirror the Dart tests,
and (5) mutation-tests that model (every deliberately broken variant must fail).
"""
import json
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "nasiyah_workspaces/c12-zip-reader/source"
NAS = SRC / "android_app/lib/nasiyah"
LIB = NAS / "nasiyah_method_suggester.dart"
TEST = SRC / "android_app/test/nasiyah/nasiyah_method_suggester_test.dart"
INV = SRC / "IDRICI_NASIYAH_INVENTORY_C9.json"
PLAN = SRC / "IDRICI_NASIYAH_PLAN_C10.json"

passed = 0


def require(condition, message):
    global passed
    if not condition:
        raise SystemExit("FAIL " + message)
    passed += 1
    print("PASS " + message)


# --------------------------------------------------------------------------
# Evidence ledger: URLs that appeared in web_search results during this task
# (2026-11-24). Only search snippets were read; no page was fetched or run.
# --------------------------------------------------------------------------
SEEN_IN_SEARCH = {
    "https://semver.org/": "spec 2.0.0: clause 11 precedence, build metadata ignored",
    "https://docs.github.com/en/repositories/releasing-projects-on-github/managing-releases-in-a-repository":
        "gh release create, --prerelease, draft-first then publish",
    "https://docs.github.com/en/actions/using-workflows/triggering-a-workflow":
        "push event branches/tags filters; GITHUB_TOKEN events do not create runs",
    "https://api.dart.dev/dev/dart-core/String/String.fromEnvironment.html":
        "value from compilation environment; default empty; guaranteed only as const",
    "https://developer.android.com/reference/android/content/pm/PackageInstaller":
        "createSession/openSession, SessionParams modes, status receiver",
    "https://android-developers.googleblog.com/2017/08/making-it-safer-to-get-apps-on-android-o.html":
        "REQUEST_INSTALL_PACKAGES, canRequestPackageInstalls, ACTION_MANAGE_UNKNOWN_APP_SOURCES, Play policy note",
    "https://doi.org/10.1016/0167-6423(87)90035-9":
        "Harel 1987, Sci. Comput. Program. 8(3) 231-274 (DOI confirmed by MaRDI/Scilit records)",
}
TRUSTED_HOSTS = {
    "semver.org", "docs.github.com", "api.dart.dev", "developer.android.com",
    "android-developers.googleblog.com", "doi.org",
}


def canon_url(url):
    parts = urlsplit(url)
    return f"{parts.scheme}://{parts.netloc.lower()}{parts.path}"


# --------------------------------------------------------------------------
# Dart parsing helpers (the catalog uses only single-quoted literals, no
# escapes, no interpolation, adjacent literals concatenated).
# --------------------------------------------------------------------------
def match_paren(text, open_idx):
    depth, i, n = 0, open_idx, len(text)
    while i < n:
        c = text[i]
        if c == "'":
            i += 1
            while i < n and text[i] != "'":
                i += 2 if text[i] == "\\" else 1
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    raise SystemExit("FAIL unbalanced parentheses in Dart catalog")


STR = re.compile(r"\s*'((?:[^'\\]|\\.)*)'")


def read_literal(text, pos):
    parts = []
    while True:
        m = STR.match(text, pos)
        if not m:
            break
        parts.append(m.group(1))
        pos = m.end()
    return "".join(parts)


def field(block, name):
    m = re.search(r"(?<![A-Za-z_])" + re.escape(name) + r":\s*(?=')", block)
    if not m:
        return ""
    return read_literal(block, m.end())


def list_field(block, name):
    m = re.search(r"(?<![A-Za-z_])" + re.escape(name) + r":\s*\[", block)
    if not m:
        return []
    start = m.end() - 1
    depth, i = 0, start
    while i < len(block):
        c = block[i]
        if c == "'":
            i += 1
            while block[i] != "'":
                i += 2 if block[i] == "\\" else 1
        elif c == "[":
            depth += 1
        elif c == "]":
            depth -= 1
            if depth == 0:
                break
        i += 1
    inner = block[start + 1:i]
    out, pos = [], 0
    while True:
        m2 = STR.search(inner, pos)
        if not m2:
            break
        out.append(read_literal(inner, m2.start()))
        pos = m2.start()
        # advance past the whole adjacent run
        run = STR.match(inner, pos)
        while run:
            pos = run.end()
            run = STR.match(inner, pos)
        pos += 1 if pos < len(inner) and inner[pos] == "," else 0
    return out


def blocks(text, ctor):
    res = []
    for m in re.finditer(r"\b" + ctor + r"\(", text):
        o = m.end() - 1
        res.append((m.start(), text[o + 1:match_paren(text, o)]))
    return res


source = LIB.read_text(encoding="utf-8")
tests = TEST.read_text(encoding="utf-8")

cat_start = source.index("const Map<String, List<MethodSuggestion>> methodSuggestionCatalog")
catalog_text = source[cat_start:]
checked_const = re.search(r"const String _checked = '([^']+)'", source).group(1)

key_positions = [(m.start(), m.group(1)) for m in re.finditer(r"^  '([a-z-]+)': \[", catalog_text, re.M)]
catalog = {}
for pos, sblock in blocks(catalog_text, "MethodSuggestion"):
    owner = [k for p, k in key_positions if p < pos][-1]
    srcs = []
    for _, sb in blocks(sblock, "MethodSource"):
        srcs.append({
            "title": field(sb, "title"), "publisher": field(sb, "publisher"),
            "url": field(sb, "url"), "supports": field(sb, "supports"),
            "kind": re.search(r"kind:\s*MethodSourceKind\.(\w+)", sb).group(1),
            "checked": checked_const if re.search(r"checkedOn:\s*_checked", sb) else field(sb, "checkedOn"),
        })
    alts = [{"name": field(ab, "name"), "why": field(ab, "whyNotChosen")}
            for _, ab in blocks(sblock, "MethodAlternative")]
    catalog.setdefault(owner, []).append({
        "id": field(sblock, "id"), "gapId": field(sblock, "gapId"),
        "methodName": field(sblock, "methodName"),
        "algorithmName": field(sblock, "algorithmName"),
        "aliases": list_field(sblock, "aliases"),
        "problem": field(sblock, "problem"), "howItWorks": field(sblock, "howItWorks"),
        "benefit": field(sblock, "benefit"), "whyChosen": field(sblock, "whyChosen"),
        "howToVerify": field(sblock, "howToVerify"),
        "alternatives": alts, "sources": srcs,
        "caveats": list_field(sblock, "caveats"),
        "notVerified": list_field(sblock, "notVerified"),
        "nativeCode": "requiresNativeCode: true" in sblock,
    })

# built-in registered methods
reg_text = source[source.index("const List<RegisteredMethod> builtInRegisteredMethods"):cat_start]
builtins = []
for _, rb in blocks(reg_text, "RegisteredMethod"):
    builtins.append({
        "name": field(rb, "name"), "where": field(rb, "where"),
        "aliases": list_field(rb, "aliases"),
        "solves": list_field(rb, "solvesGapIds"),
    })


def norm(value):
    return re.sub(r"\s+", " ", value.strip().lower())


def name_keys(s):
    keys = {norm(s["methodName"]), norm(s["algorithmName"])} | {norm(a) for a in s["aliases"]}
    keys.discard("")
    return keys


def builtin_keys(b):
    keys = {norm(b["name"])} | {norm(a) for a in b["aliases"]}
    keys.discard("")
    return keys


# ==========================================================================
# 1. C20 gaps re-derived from the saved C9/C10 data
# ==========================================================================
inventory = json.loads(INV.read_text())
plan = json.loads(PLAN.read_text())
gaps, seen = [], set()
for item in inventory.get("missing_or_incomplete", []):
    ident = item.get("id")
    if (item.get("kind") == "capability" and item.get("status") in {"missing", "partial", "placeholder"}
            and ident and ident not in seen):
        seen.add(ident)
        gaps.append(item)
gap_ids = [g["id"] for g in gaps]
require(len(gaps) == 5, "the saved C9 inventory still yields the five C20 capability gaps")
require(set(gap_ids) == {"update-action", "zip-extract-deflate", "installed-version",
                         "apply-update", "release-publishing"}, "the five C20 gap ids are the expected ones")

# ==========================================================================
# 2. Each gap checked against the CURRENT workspace source (not the stale C9 scan)
# ==========================================================================
reader = NAS / "release_zip_reader.dart"
require(reader.exists() and "ZLibDecoder(raw: true)" in reader.read_text(),
        "zip-extract-deflate is ALREADY implemented in the workspace (C12 release_zip_reader.dart)")
wf = list((SRC / ".github/workflows").glob("*.yml"))
wf_text = "\n".join(p.read_text() for p in wf)
require(not re.search(r"softprops/action-gh-release|gh release create|actions/create-release", wf_text),
        "release-publishing is still open: no workflow creates GitHub Releases")
dart_files = [p for p in (SRC / "android_app/lib").rglob("*.dart") if p != LIB]
all_lib = "\n".join(p.read_text(errors="ignore") for p in dart_files)
pub = (SRC / "android_app/pubspec.yaml").read_text()
require("package_info_plus" not in pub and "PackageInfo.fromPlatform" not in all_lib
        and "IDRICI_VERSION" not in all_lib,
        "installed-version is still open: no version provider exists in app code or pubspec")
require("REQUEST_INSTALL_PACKAGES" not in wf_text and "canRequestPackageInstalls" not in all_lib,
        "apply-update is still open: no install permission and no install-permission check")
menu = (NAS / "nasiyah_menu.dart").read_text()
require("case NasiyahAction.update:\n            _notifyLater(nasiyahUpdateLabel);" in menu,
        "update-action is still open: the menu entry only shows a notice")

# ==========================================================================
# 3. Catalog content
# ==========================================================================
all_s = [s for lst in catalog.values() for s in lst]
require(len(all_s) == 6 and sum(1 for _ in blocks(catalog_text, "MethodSuggestion")) == 6,
        "the Dart catalog parses into exactly six suggestions")
require(set(catalog) == {"release-publishing", "installed-version", "apply-update", "update-action"},
        "catalog keys are exactly the four still-open C20 gaps; zip-extract-deflate has no entry")
require(all(s["gapId"] == owner for owner, lst in catalog.items() for s in lst),
        "every suggestion's gapId equals its catalog key")
require(set(catalog) <= set(gap_ids), "no catalog entry exists for an id C20 did not report")
require(len({s["id"] for s in all_s}) == 6, "suggestion ids are unique")
all_keys = [k for s in all_s for k in name_keys(s)]
require(len(all_keys) == len(set(all_keys)), "method/algorithm/alias names are unique across the catalog")
fields = ["methodName", "algorithmName", "problem", "howItWorks", "benefit", "whyChosen", "howToVerify"]
require(all(s[f].strip() for s in all_s for f in fields),
        "every suggestion records name, algorithm, problem, how it works, benefit, why chosen")
require(all(len(s["alternatives"]) >= 2 and all(a["name"] and a["why"] for a in s["alternatives"]) for s in all_s),
        "every suggestion compares at least two alternatives, each with a reason")
require(all(len(s["sources"]) >= 1 for s in all_s), "every suggestion has at least one source")
urls = [src["url"] for s in all_s for src in s["sources"]]
require(all(u.startswith("https://") and urlsplit(u).netloc.lower() in TRUSTED_HOSTS for u in urls),
        "every source is https on an official/standards/peer-reviewed host")
require(all(canon_url(u) in SEEN_IN_SEARCH for u in urls),
        "every source URL appeared in this session's search results (evidence ledger)")
require(all(src["checked"] == "2026-11-24" and src["supports"] for s in all_s for src in s["sources"]),
        "every source carries its review date and what it supports")
require(all("$" not in s["problem"] + s["howItWorks"] for s in all_s) and "$" not in catalog_text,
        "catalog strings contain no Dart interpolation characters")
require(all(s["notVerified"] for s in all_s if "تقدير" in " ".join(
    [a["why"] for a in s["alternatives"]] + [s["whyChosen"], s["howItWorks"]])),
    "any suggestion that states an estimate lists it under notVerified")
require(all(s["nativeCode"] for s in all_s if s["id"] in {"c21-package-installer-session", "c21-install-permission-gate"}),
        "native-code suggestions are flagged as requiring native code")

# ==========================================================================
# 4. Facts the catalog states about the project, grounded in the files
# ==========================================================================
require("version is hardcoded in backup_engine" in json.dumps(inventory),
        "C9 records that the version is hardcoded in backup_engine (used in the installed-version problem)")
assets = re.search(r"^  assets:\n((?:    - .*\n)+)", pub, re.M).group(1).split()
require(assets == ["-", "assets/avatar/"], "pubspec ships only assets/avatar/ (so pubspec is not readable at runtime)")
require("--dart-define=IDRICI_API_KEY" in (SRC / ".github/workflows/build-android.yml").read_text(),
        "build-android.yml already passes --dart-define (pattern reused by the version injection)")
require("permissions = [" in (SRC / ".github/workflows/build-android.yml").read_text(),
        "build-android.yml injects a permission list into the manifest (where the install permission would go)")
dl = (NAS / "code_release_downloader.dart").read_text()
require("item['draft'] != false || item['prerelease'] != false" in dl,
        "pickStableRelease ignores drafts and prereleases (draft-first publishing is compatible)")
require(list((SRC / "android_app/native").rglob("SafFileWriter.kt")), "the SafFileWriter native pattern exists")
require("NasiyahLoadStatus" in dl, "NasiyahLoadStatus (the explicit-enum style cited) exists")
plan_cat = (NAS / "plan_catalog.json").read_text()
require("malformed tag" in plan_cat and "In-app install" in plan_cat and "tag pattern" in plan_cat,
        "C10 open questions and the installed-version success test match what the catalog cites")

# registered built-ins are real
pub_ok = "crypto:" in pub
require(pub_ok and "sha256" in all_lib.lower(), "built-in: SHA-256 (package:crypto) is used in the project")
require("crc32Update" in (SRC / "android_app/lib/backup/backup_zip.dart").read_text(),
        "built-in: CRC-32 crc32Update exists in backup_zip.dart")
require("ZLibDecoder" in reader.read_text(), "built-in: raw DEFLATE via ZLibDecoder exists in release_zip_reader.dart")
require("tmp.rename(f.path)" in (SRC / "android_app/lib/brain/method_library.dart").read_text(),
        "built-in: atomic temp-file-then-rename write exists in method_library.dart")
require(len(builtins) == 4 and any("zip-extract-deflate" in b["solves"] for b in builtins),
        "four built-in methods are registered; one declares it solves zip-extract-deflate")
all_builtin_keys = {k for b in builtins for k in builtin_keys(b)}
require(not (set(all_keys) & all_builtin_keys), "no catalog name collides with a built-in registered method")

# ==========================================================================
# 5. Python model of the Dart suggester + scenarios + mutation testing
# ==========================================================================
def model_suggest(gap_list, cat, library, builtin_list, mutation=None):
    def lib_hit(keys, lib_keys):
        for k in keys:
            if mutation == "fuzzy":
                for lk in lib_keys:
                    if lk in k or k in lk:
                        return lk
            elif k in lib_keys:
                return lib_keys[k]
        return None

    norm_fn = (lambda v: v) if mutation == "no_normalize" else norm
    lib_keys = {}
    for name in library:
        key = norm_fn(name)
        if key:
            lib_keys.setdefault(key, name)
    bkeys = {}
    for b in builtin_list:
        for k in builtin_keys(b):
            bkeys.setdefault(k, b)
    proposed = {}
    out = []
    for g in gap_list:
        covering = None
        if mutation != "ignore_covered":
            covering = next((b for b in builtin_list if g in b["solves"]), None)
        entries = cat.get(g)
        if covering:
            out.append({"gap": g, "status": "covered", "sug": [], "skipped": []})
            continue
        if entries is None:
            sug = [{"id": "invented"}] if mutation == "invent" else []
            out.append({"gap": g, "status": "suggested" if sug else "none", "sug": sug, "skipped": []})
            continue
        kept, skipped = [], []
        for s in entries:
            keys = name_keys(s) if mutation != "method_name_only" else {norm(s["methodName"])}
            hit = None
            lh = lib_hit(keys, lib_keys)
            if lh:
                hit = ("library", lh)
            elif mutation != "ignore_builtin":
                bh = next((bkeys[k] for k in keys if k in bkeys), None)
                if bh:
                    hit = ("builtin", bh["name"])
            if not hit and mutation != "no_report_dedupe":
                ph = next((proposed[k] for k in keys if k in proposed), None)
                if ph:
                    hit = ("in_report", ph)
            if hit:
                skipped.append({"id": s["id"], "reason": hit[0], "matched": hit[1]})
                continue
            kept.append(s)
            for k in keys:
                proposed.setdefault(k, s["methodName"])
        status = "suggested" if kept else "all_registered"
        out.append({"gap": g, "status": status, "sug": kept, "skipped": skipped})
    return out


def sid(report, gap):
    return [s["id"] for item in report if item["gap"] == gap for s in item["sug"]]


def skipped(report):
    return [x for item in report for x in item["skipped"]]


dup_alias = {"id": "dup", "gapId": "release-publishing", "methodName": "Totally different",
             "algorithmName": "Other", "aliases": ["atomic write"]}
dup_shared = catalog["installed-version"][0]
scenarios = [
    ("baseline: the four open gaps get suggestions, zip is covered",
     lambda m: ([item["status"] for item in model_suggest(gap_ids, catalog, [], builtins, m)
                 if item["gap"] == "zip-extract-deflate"] == ["covered"]
                and all(sid(model_suggest(gap_ids, catalog, [], builtins, m), g)
                        for g in catalog))),
    ("a library name equal after trimming/case/space folding is skipped",
     lambda m: [x["reason"] for x in skipped(model_suggest(
         gap_ids, catalog, ["  SEMVER   precedence "], builtins, m))] == ["library"]),
    ("similar wording is NOT a match",
     lambda m: skipped(model_suggest(
         gap_ids, catalog, ["semantic versions", "release workflow", "state machine"], builtins, m)) == []),
    ("a catalog entry matching a built-in is skipped",
     lambda m: [x["reason"] for x in skipped(model_suggest(
         ["release-publishing"],
         {"release-publishing": [dict(dup_alias, aliases=["sha256"])]}, [], builtins, m))] == ["builtin"]),
    ("a match through an alias (not the method name) is skipped",
     lambda m: [x["reason"] for x in skipped(model_suggest(
         ["release-publishing"], {"release-publishing": [dup_alias]}, [], builtins, m))] == ["builtin"]),
    ("a gap without a catalog entry gets nothing invented",
     lambda m: all(not item["sug"] for item in model_suggest(["release-publishing"], {}, [], builtins, m))),
    ("the same method is not proposed twice in one report",
     lambda m: [x["reason"] for x in skipped(model_suggest(
         ["installed-version", "release-publishing"],
         {"installed-version": [dup_shared], "release-publishing": [dup_shared]}, [], builtins, m))]
        == ["in_report"]),
    ("a covered gap yields no suggestions even if the catalog had one",
     lambda m: model_suggest(["zip-extract-deflate"],
                             {"zip-extract-deflate": [dup_alias]}, [], builtins, m)[0]["status"] == "covered"),
    ("an empty gap list gives an empty report",
     lambda m: model_suggest([], catalog, [], builtins, m) == []),
]
for name, fn in scenarios:
    require(fn(None), "scenario: " + name)

mutants = ["fuzzy", "ignore_builtin", "no_normalize", "ignore_covered",
           "no_report_dedupe", "invent", "method_name_only"]
for mutant in mutants:
    caught = [name for name, fn in scenarios if not fn(mutant)]
    require(bool(caught), f"mutant '{mutant}' is rejected (caught by: {caught[0] if caught else '-'})")

# ==========================================================================
# 6. Dart source: advisory only, no I/O, no external code, tests present
# ==========================================================================
imports = re.findall(r"^import\s+'([^']+)';", source, re.M)
require(imports == ["nasiyah_capability_gap_detector.dart"],
        "Dart source imports only the C20 detector (no dart:io, no http, no package)")
forbidden = [r"dart:io", r"package:http", r"Process\.", r"\bFile\(", r"Directory\(", r"\.delete\(",
             r"writeAs", r"\.rename\(", r"HttpClient", r"Socket", r"pub get", r"flutter pub"]
code_only = re.sub(r"//[^\n]*", "", re.sub(r"'(?:[^'\\]|\\.)*'", "''", source))
require(not any(re.search(p, code_only) for p in forbidden),
        "Dart code (strings and comments stripped) has no I/O, network, process, install or write call")
require(all(re.search(rf"bool get {n} => false;", source)
            for n in ("appliesChanges", "installsAnything", "fetchesExternalCode")),
        "report flags appliesChanges / installsAnything / fetchesExternalCode are constant false")
require("'applied': false" in source and "'advisory_only': true" in source,
        "JSON marks every suggestion applied=false and the report advisory_only=true")
require(tests.count("test(") == 11, "eleven focused Dart tests are present")
require("similar wording" in tests and "already" in tests and "built-in" in tests,
        "Dart tests cover similar-wording, built-in and already-suggested de-duplication")
interp = [m.start() for m in re.finditer(r"\$\{", source)]
require(all(p < cat_start for p in interp), "string interpolation appears only in summaryAr, never in the catalog")

TOTAL = passed
print(f"MODEL RESULT: {TOTAL}/{TOTAL} checks passed; {len(all_s)} suggestions over {len(catalog)} open gaps; "
      f"{len(mutants)} mutants rejected.")
sys.exit(0)
