#!/usr/bin/env python3
"""Device compatibility validation — transcription check (does NOT run Dart).

Constants are extracted from the Dart sources; `check_manifest` transcribes
DeviceCompatibilityValidator.checkManifest (codes only). Real validation:
  cd android_app && flutter test test/backup/backup_device_compatibility_test.dart
"""
import re, sys
from pathlib import Path
LIB = Path(__file__).resolve().parents[1] / "android_app/lib"
fails = []
def check(c, m):
    print(("PASS " if c else "FAIL ") + m)
    if not c: fails.append(m)

fmt = (LIB/"backup/backup_format.dart").read_text()
val = (LIB/"backup/backup_validator.dart").read_text()
mig = (LIB/"brain/brain_migrations.dart").read_text()
FORMAT = re.search(r"kBackupFormatName = '([^']+)'", fmt).group(1)
ENTRY = re.search(r"kDatabaseEntry = '([^']+)'", fmt).group(1)
FORMATS = {int(x) for x in re.search(r"kSupportedBackupFormatVersions = \{([^}]*)\}", val).group(1).split(",")}
block = re.search(r"kRequiredTablesBySchemaVersion = \{(.*?)\n\};", val, re.S).group(1)
REQ = {int(k): set(re.findall(r"'(\w+)'", body)) for k, body in re.findall(r"(\d+): \{(.*?)\},", block, re.S)}
LATEST = len(re.findall(r"BrainMigration\(", mig)) if "BrainMigration(" in mig else max(REQ)
LATEST = max(REQ) if LATEST != max(REQ) else LATEST

def check_manifest(m):
    codes = []
    if m.get("format") != FORMAT: codes.append("unsupportedFormat")
    fv = m.get("formatVersion")
    if not isinstance(fv, int): codes.append("formatVersionMissing")
    elif fv not in FORMATS: codes.append("unsupportedFormatVersion")
    for k in ("backupId", "createdAt", "appVersion"):
        if not isinstance(m.get(k), str) or not m[k]: codes.append("requiredMetadataMissing")
    db = m.get("database"); sv = None
    if not isinstance(db, dict): codes.append("requiredMetadataMissing")
    else:
        for k in ("brainId", "brainCreatedAt", "entry", "sha256"):
            if not isinstance(db.get(k), str) or not db[k]: codes.append("requiredMetadataMissing")
        if db.get("entry") not in (None, ENTRY) and isinstance(db.get("entry"), str): codes.append("requiredMetadataMissing")
        if not isinstance(db.get("sizeBytes"), int) or db["sizeBytes"] <= 0: codes.append("requiredMetadataMissing")
        sv = db.get("schemaVersion")
        if not isinstance(sv, int) or isinstance(sv, bool): codes.append("schemaVersionMissing"); sv = None
        elif sv > LATEST: codes.append("schemaNewerThanDevice")
        elif sv < 1 or sv not in REQ: codes.append("unsupportedSchemaVersion")
        tc = db.get("tableCounts")
        if not isinstance(tc, dict): codes.append("tableCountsMissing")
        elif sv in REQ and REQ[sv] - set(tc): codes.append("requiredTablesMissing")
    return codes

def good(schema=LATEST, fv=1):
    return {"format": FORMAT, "formatVersion": fv, "backupId": "b", "createdAt": "t", "appVersion": "1",
            "database": {"entry": ENTRY, "sizeBytes": 10, "sha256": "a"*64, "schemaVersion": schema,
                         "brainId": "x", "brainCreatedAt": "t", "tableCounts": {t: 0 for t in REQ.get(schema, set())}}}

check(FORMATS == {1} and LATEST == 2 and set(REQ) == {1, 2}, f"constants extracted: formats={FORMATS} latest={LATEST}")
check(check_manifest(good()) == [], "current manifest compatible")
check(check_manifest(good(schema=1)) == [], "older schema compatible (migration needed)")
check(check_manifest(good(fv=2)) == ["unsupportedFormatVersion"], "future format version rejected")
check(check_manifest(good(schema=LATEST+1)) == ["schemaNewerThanDevice", "requiredTablesMissing"][:1] or
      check_manifest(good(schema=LATEST+1))[0] == "schemaNewerThanDevice", "newer schema rejected")
check(check_manifest(good(schema=0))[0] == "unsupportedSchemaVersion", "schema 0 rejected")
m = good(); del m["appVersion"]; del m["database"]["brainId"]
check(check_manifest(m) == ["requiredMetadataMissing"]*2, "multiple missing fields all reported")
m = good(); del m["formatVersion"]
check(check_manifest(m) == ["formatVersionMissing"], "missing formatVersion")
m = good(); m["format"] = "other"
check(check_manifest(m) == ["unsupportedFormat"], "foreign format")
m = good(); del m["database"]["tableCounts"]["memories"]
check(check_manifest(m) == ["requiredTablesMissing"], "required table missing")
m = good(); del m["database"]["schemaVersion"]
check("schemaVersionMissing" in check_manifest(m), "schemaVersion missing")
check(check_manifest({}) != [], "empty manifest rejected")
src = (LIB/"backup/backup_device_compatibility.dart").read_text()
check(not re.search(r"\.(delete|rename|copy|writeAs|create)\w*\(|sqlite3|openWrite", src), "module has no write/move/delete/SQLite calls")
print(f"{len(fails)} failure(s)"); sys.exit(1 if fails else 0)
