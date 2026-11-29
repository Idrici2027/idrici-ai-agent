#!/usr/bin/env bash
# Run on a machine WITH Flutter installed (and libsqlite3 on Linux). Logs go to validation-logs/.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; LOG="$ROOT/validation-logs"; mkdir -p "$LOG"
cd "$ROOT/android_app" || exit 2
rc=0
run() { n="$1"; shift; echo "== $*"; "$@" 2>&1 | tee "$LOG/$n.log"; s=${PIPESTATUS[0]}; echo "exit=$s" | tee -a "$LOG/$n.log"; [ "$s" -ne 0 ] && rc=1; }
{ flutter --version; dart --version; } 2>&1 | tee "$LOG/00-versions.log"
run 02-pub-get flutter pub get
run 03-analyze flutter analyze
run 04-test-backup flutter test test/backup --file-reporter "json:$LOG/04-test-backup.json"
run 05-test-brain flutter test test/brain --file-reporter "json:$LOG/05-test-brain.json"
run 06-test-saf flutter test test/saf --file-reporter "json:$LOG/06-test-saf.json"
python3 "$ROOT/tools/summarize_flutter_results.py" "$LOG"
exit $rc
