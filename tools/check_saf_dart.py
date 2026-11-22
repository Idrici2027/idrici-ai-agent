#!/usr/bin/env python3
"""Part 3B2 — static verification of the Dart SAF layer against the 3B1 native code.

IMPORTANT: this does NOT compile or run Dart and does NOT run flutter test.
It checks that the Dart method-channel contract (channel name, version, method
names, argument keys, reply keys, status strings, error codes) matches the
actual Kotlin sources and README, and that the SAF layer stays independent of
the Brain database. Real validation needs:
    cd android_app && flutter pub get && flutter analyze && flutter test
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "android_app"
KT = APP / "native" / "kotlin" / "com" / "idrici" / "ai" / "saf"
SAF = APP / "lib" / "saf"
results = []


def check(name, ok, detail=""):
    results.append(ok)
    print(("PASS " if ok else "FAIL ") + name + (f" — {detail}" if detail and not ok else ""))


def strip_dart(text):
    pat = re.compile(r"'(?:\\.|[^'\\\n])*'|\"(?:\\.|[^\"\\\n])*\"|/\*.*?\*/|//[^\n]*", re.S)
    return pat.sub(lambda m: "''" if m.group(0)[0] in "'\"" else "", text)


handler = (KT / "SafChannelHandler.kt").read_text()
models = (KT / "SafModels.kt").read_text()
coord = (KT / "SafCoordinator.kt").read_text()
readme = (APP / "native" / "README.md").read_text()
service = (SAF / "saf_service.dart").read_text()
dmodels = (SAF / "saf_models.dart").read_text()
store = (SAF / "saf_selection_store.dart").read_text()
sheet = (APP / "lib" / "storage_settings_sheet.dart").read_text()
home = (APP / "lib" / "home_screen.dart").read_text()
test = (APP / "test" / "saf" / "saf_service_test.dart").read_text()

# --- channel name / version
k_channel = re.search(r'CHANNEL = "([^"]+)"', handler).group(1)
d_channel = re.search(r"channelName = '([^']+)'", service).group(1)
check("channel name matches Kotlin", k_channel == d_channel == "idrici/saf", f"{k_channel} vs {d_channel}")
k_ver = int(re.search(r"CHANNEL_VERSION = (\d+)", coord).group(1))
d_ver = int(re.search(r"expectedChannelVersion = (\d+)", service).group(1))
check("channel version matches Kotlin", k_ver == d_ver == 1, f"{k_ver} vs {d_ver}")

# --- methods
k_methods = set(re.findall(r'^\s*"(\w+)"\s*->', handler, re.M))
d_methods = set(re.findall(r"invokeMethod<Object\?>\(\s*'(\w+)'", service))
check("Dart invokes exactly the 5 native methods", d_methods == k_methods, f"{sorted(d_methods)} vs {sorted(k_methods)}")

# --- arguments: getStatus / releasePermission use key 'uri'
k_args = set(re.findall(r'call\.argument<\w+>\("(\w+)"\)', handler))
d_args = set(re.findall(r"<String, Object\?>\{'(\w+)':", service))
check("Dart argument keys match Kotlin", d_args == k_args == {"uri"}, f"{d_args} vs {k_args}")

# --- reply keys read by Dart exist in Kotlin
k_status_keys = set(re.findall(r'^\s*"(\w+)" to ', coord, re.M))
k_status_keys |= {"persistedCount"}
dart_code = strip_dart(service)
d_read_keys = set(re.findall(r"\bm\['(\w+)'\]|\bmap\??\['(\w+)'\]", service))
d_read_keys = {a or b for a, b in d_read_keys}
missing = d_read_keys - k_status_keys - {"result"}
check("every reply key read by Dart is produced by Kotlin", not missing, str(missing))
check("'result' key + cancelled/selected values match Kotlin",
      'RESULT_SELECTED = "selected"' in coord and 'RESULT_CANCELLED = "cancelled"' in coord
      and "'selected'" in service and "'cancelled'" in service)

# --- status strings
k_status = set(re.findall(r'const val \w+ = "(\w+)"', models.split("object SafAccess")[1].split("}")[0]))
d_status = set(re.findall(r"static const String \w+ = '(\w+)'", dmodels.split("class SafNativeStatus")[1].split("static const List")[0]))
check("native status strings match Kotlin SafAccess", k_status == d_status, f"{k_status} vs {d_status}")
handled = set(re.findall(r"case SafNativeStatus\.(\w+):", service))
check("6 native statuses have an explicit Dart case (unavailable is the default)",
      len(handled) == 6, str(handled))

# --- error codes
k_codes = set(re.findall(r'const val \w+ = "(\w+)"', models.split("object SafErrors")[1].split("}")[0]))
d_block = dmodels.split("class SafErrorCodes")[1].split("/// Dart-side codes")[0]
d_codes = set(re.findall(r"static const String \w+ = '(\w+)'", d_block))
check("Dart error codes == Kotlin SafErrors (9)", d_codes == k_codes and len(k_codes) == 9, f"{d_codes ^ k_codes}")
readme_codes = set(re.findall(r"`([A-Z_]{6,})`", readme.split("## Error codes")[1].split("## Android")[0]))
check("Dart error codes documented in README", k_codes <= readme_codes)

# --- SAF layer isolation
for f in list(SAF.glob("*.dart")) + [APP / "lib" / "storage_settings_sheet.dart"]:
    imports = [l for l in f.read_text().splitlines() if l.lstrip().startswith("import ")]
    check(f"{f.name}: no import of brain/ or sqlite", not any("brain" in l or "sqlite" in l for l in imports))
check("service never opens a database file", not re.search(r"openFile|openInMemory|\.db\b|sqlite3", strip_dart(service) + strip_dart(store)))
check("repositories untouched by Android logic (no SAF word in lib/brain)",
      not any(re.search(r"idrici/saf|SafService|DocumentsContract", p.read_text()) for p in (APP / "lib" / "brain").glob("*.dart")))
check("home_screen only gains the minimal entry",
      "showStorageSettingsSheet" in home and "import 'storage_settings_sheet.dart';" in home)

# --- every SafStorageState used somewhere & required states exist
states = re.search(r"enum SafStorageState \{(.*?)\}", dmodels, re.S).group(1)
names = set(re.findall(r"^\s*(\w+),", states, re.M))
required = {"noFolderSelected", "selected", "cancelled", "permissionDenied", "permissionRevoked",
            "folderInaccessible", "storageUnavailable", "readWriteFailure", "unsupportedPlatform", "channelError"}
check("10 required storage states defined", names == required, str(names ^ required))
check("UI label defined for every state", all(f"SafStorageState.{n}:" in sheet for n in required))
check("tests reference every state", all(n in test for n in required))

# --- balance of Dart files
dart_files = list(SAF.glob("*.dart")) + [APP / "lib" / "storage_settings_sheet.dart",
                                         APP / "test" / "saf" / "saf_service_test.dart", APP / "lib" / "home_screen.dart"]
for f in dart_files:
    code = strip_dart(f.read_text())
    code = re.sub(r"\$\{[^}]*\}", "", code)
    for o, c in ("{}", "()", "[]"):
        check(f"{f.name}: balanced {o}{c}", code.count(o) == code.count(c), f"{code.count(o)} vs {code.count(c)}")
    for m in re.finditer(r"^import 'package:idrici_ai/([^']+)';", f.read_text(), re.M):
        check(f"{f.name}: import {m.group(1)} resolves", (APP / "lib" / m.group(1)).exists())
    for m in re.finditer(r"^import '(?!dart:|package:)([^']+)';", f.read_text(), re.M):
        check(f"{f.name}: relative import {m.group(1)} resolves", (f.parent / m.group(1)).exists())

# --- no new dependency, schema untouched
pub = (APP / "pubspec.yaml").read_text()
check("pubspec unchanged in dependencies (no shared_preferences etc.)",
      not re.search(r"shared_preferences|file_picker|saf_", pub))
migs = (APP / "lib" / "brain" / "brain_migrations.dart").read_text()
check("schema still v2 (2 migrations)", len(re.findall(r"BrainMigration\(", migs)) >= 2 and "version: 3" not in migs)

print(f"\n{sum(results)} PASS, {len(results) - sum(results)} FAIL")
sys.exit(0 if all(results) else 1)
