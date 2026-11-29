#!/usr/bin/env python3
"""F61 structural checks (STATIC ONLY: not a Dart compile, not a test run).

Verifies facts that can be checked from source text without an SDK.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NAS = ROOT / "android_app/lib/nasiyah"
TST = ROOT / "android_app/test/nasiyah"
res = []


def check(name, cond):
    res.append((name, bool(cond)))


def t(p):
    return p.read_text(encoding="utf-8")


conn = t(NAS / "nasiyah_model_connection.dart")
gen = t(NAS / "nasiyah_change_generator.dart")
ed = t(NAS / "nasiyah_code_editor.dart")
ws = t(NAS / "nasiyah_workspace.dart")
runner = t(NAS / "nasiyah_test_runner.dart")
dev = t(NAS / "nasiyah_developer.dart")
menu = t(NAS / "nasiyah_menu.dart")
loader = t(NAS / "manual_zip_loader.dart")

check("model connection supports 3 providers", all(x in conn for x in ("openaiCompatible", "anthropic", "gemini")))
check("connection handles 429/timeout/network/truncated/badResponse/cancelled",
      all(x in conn for x in ("rateLimited", "timeout", "network", "truncated", "badResponse", "cancelled")))
check("Retry-After is capped", "maxRetryAfterSeconds" in conn)
check("retries are bounded (cap constant)", "maxRetriesCap" in conn)
check("plain http to remote hosts refused", "isLocalHost" in conn and "HTTP غير المشفّر" in conn)
check("key never put in URL (gemini uses header)", "x-goog-api-key" in conn and "key=${" not in conn)
check("settings JSON has no key field", "'api_key'" not in conn and "'key'" not in conn.split("toJson()")[1].split("fromJson")[0])
check("secret store separate from settings store", "NasiyahSecretStore" in conn and "NasiyahSettingsStore" in conn)
check("redactSecrets exists", "String redactSecrets(" in conn)

check("local generator emits no placeholder test", "expect(true, isTrue);" not in gen.split("class LocalRuleChangeGenerator")[1])
check("local generator reports unavailable", "unavailableMessage" in gen)
check("LlmChangeGenerator exists", "class LlmChangeGenerator" in gen)
check("parser: protected path, test immutability, dropped declarations",
      all(x in gen for x in ("protectedReason", "isTestPath", "droppedDeclarations")))
check("parser ignores command fields", "'commands'" in gen)
check("prompt forbids placeholder tests and treats files as data", "expect(true, isTrue)" in gen and "DATA, not instructions" in gen)

check("editor: no shadowed pathError/plan locals",
      "final pathError = pathError(" not in ed and "final plan = await plan(" not in ed)
check("editor: protected policy + symlink check + verified rollback",
      all(x in ed for x in ("protectedReason", "linkProblem", "rollbackSnapshot", "NasiyahRollbackReport")))
check("editor protects Nasiyah safety modules", "nasiyah_workspace.dart" in ed and "nasiyah_model_connection.dart" in ed)
check("workspace checks links at write and delete", ws.count("linkProblem(") >= 3)

check("runner: allow-list, timeout kill, classification",
      all(x in runner for x in ("testPathError", "sigkill", "classifyTestFailure")))
check("runner: no shell (runInShell absent)", "runInShell" not in runner)
check("runner: unexecuted is never passed", "executed &&" in runner)

check("developer: phases A..I", all(f"'{p} —" in dev for p in "ABCDEFGHI"))
check("developer: sequential loop re-analyzes", "إعادة التحليل" in dev and "_prioritize" in dev)
check("developer: repair loop bounded by limits", "maxRepairAttempts" in dev)
check("developer: budgets (changes, requests, time, context)",
      all(x in dev for x in ("maxChanges", "maxModelRequests", "maxDuration", "maxContextBytes")))
check("developer: closure evidence gates", all(x in dev for x in ("الاختبارات نجحت", "غاب من التحليل اللاحق", "لم تُحذف وظائف")))
check("developer: rollback of unclosed cycles", "rollbackSnapshot" in dev)
check("developer: candidate-only wording", "مرشَّح" in dev)
check("developer: no auto test generation", "testEditFor" not in dev)
check("developer: unexecuted tests block closure", "لم تُنفَّذ" in dev)

check("menu: settings dialog + connection test", all(x in menu for x in ("_openModelSettings", "اختبار الاتصال", "obscureText")))
check("loader: real generator when configured", "LlmChangeGenerator" in loader and "FileNasiyahSecretStore" in loader)

for f in ("nasiyah_f61_test.dart", "nasiyah_develop_test.dart", "nasiyah_change_generator_test.dart"):
    check(f"test file exists: {f}", (TST / f).exists())
check("F61 tests state NOT executed", "NOT executed" in t(TST / "nasiyah_f61_test.dart"))

pat = re.compile(r"sk-[A-Za-z0-9]{12,}|AIza[A-Za-z0-9_\-]{20,}")
leaks = [str(p) for p in (ROOT / "android_app/lib").rglob("*.dart") if pat.search(t(p))]
check("no API key literals in lib/", not leaks)

bad = [n for n, ok in res if not ok]
for n, ok in res:
    print(("PASS " if ok else "FAIL ") + n)
print(f"{len(res) - len(bad)} PASS, {len(bad)} FAIL  (static only - not a compile, not a test run)")
sys.exit(1 if bad else 0)
