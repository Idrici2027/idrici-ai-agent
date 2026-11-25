# B129D — Flutter SDK validation record

## Verdict for this delivery
| Item | Status | Evidence |
|---|---|---|
| `flutter pub get` | **NOT RUN** | no Flutter/Dart SDK and no network in the authoring sandbox |
| `flutter analyze` | **NOT RUN** | same |
| `flutter test` (backup / brain / saf) | **NOT RUN** | same |
| Android release APK build | **NOT RUN** | same (also needs Android SDK, Gradle, network) |
| Install / run on a phone | **NOT DONE** | never attempted; a green APK build does not imply it |
| Static import + bracket check (`tools/check_dart_static.py`) | **PASS** — 172 Dart files, 0 problems | real run; NOT a compile and says nothing about types or tests |
| Python checks (`tools/run_all_brain_checks.py`) | 4146 PASS, 3 tools failed | same 3 failures as B129C |
| GitHub Actions YAML | parsed OK with PyYAML | **never executed on GitHub** — not proof it works |

No compile error, test failure or build failure could be observed, so **no Dart code was changed** in B129D. Claiming a fix without a failing run would be invention.

## Commands attempted here and results
```
curl https://storage.googleapis.com/flutter_infra_release/...  -> HTTP 000 (no network)
curl https://pub.dev                                           -> HTTP 000
pip download dart-sdk                                          -> no matching distribution
which flutter dart                                             -> not found
python3 tools/check_dart_static.py                             -> 172 files, 0 problems (after fixing the checker's own false positives on ${...} interpolation and raw strings)
python3 tools/run_all_brain_checks.py                          -> 4146 PASS, 3 tool(s) failed
```
Pre-existing failing Python checks (unchanged, outside B129D scope): `check_backup_engine.py` 5 FAIL, `check_activation_journal.py` 1 FAIL, `check_activation_journal_store.py` 3 FAIL.

## How to get the real result
1. **GitHub Actions** (preferred): run workflow **Idrici Flutter validation (B129D)** (`workflow_dispatch`, or push). Jobs: `dart-tests` (pub get → analyze → test backup/brain/saf, logs + JSON uploaded as artifact `flutter-validation-logs`, table in the run summary), `android-apk` (reuses `build-android.yml`, artifact `Idrici-AI-APK`), `native-saf-tests` (Kotlin JVM).
2. **Locally**: `tools/validate_flutter_local.sh` (logs in `validation-logs/`).
3. Paste the real failures back; only then can Dart fixes be made.

## Things to expect / known risks (unverified)
- The project pins `sdk: '>=3.4.0 <4.0.0'`; the workflow uses Flutter `stable`. If stable's Dart breaks `sqlite3 <3.0`, pin `flutter-version` in the workflow.
- `crypto: ^3.0.3` was noted in `pubspec.yaml` as "not verified against pub.dev"; `pub get` will confirm.
- Dart tests using `sqlite3` need the native library; the workflow installs `libsqlite3-dev`.
- `build-android.yml` still runs `flutter analyze` with `continue-on-error`; the new `dart-tests` job does not.

## Success vocabulary
- **Tests passed**: `flutter test` exit 0 in a real run.
- **Build succeeded**: APK produced by `flutter build apk`.
- **Installed/ran on phone**: only after someone installs the APK and exercises backup + restore on a device. Not established by anything above.
