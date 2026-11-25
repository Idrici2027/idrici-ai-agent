# تقرير دورة التطوير الحالية (C12 ← C13 ← C14)

> يُولَّد آلياً من سجلات محفوظة فقط. نسخة العمل: `c12-zip-reader` — المصدر: C11 stable project (C11.zip)

## الحكم: **يحتاج مراجعة** (`NEEDS_REVIEW`)
- the real Dart tests were not run: flutter test test/nasiyah/release_zip_reader_test.dart

## 1. ماذا أضاف C12؟
الخطوة 3 من خطة C10: `zip-extract-deflate` — Can read/extract deflate-compressed ZIPs (GitHub zipballs).
- النتيجة المتوقعة: Entries of a GitHub zipball (deflate-compressed) can be listed and read, rejecting unsafe paths such as ../ and absolute paths.
- الملفات المنشأة المخطط لها: `android_app/lib/nasiyah/release_zip_reader.dart`

## 2. فائدة الإضافة
- الثغرة في جرد C9: Can read/extract deflate-compressed ZIPs (GitHub zipballs) — الأثر: The only ZIP reader (StoredZipReader) accepts STORED entries only, so it cannot open a GitHub zipball.
- الخطورة: high — الأثر: The only ZIP reader (StoredZipReader) accepts STORED entries only, so it cannot open a GitHub zipball. — يفتح 1 خطوة لاحقة

## 3. لماذا اختيرت؟
- ترتيبها 3 بدرجة 37؛ تبعياتها: لا شيء؛ أسئلتها المفتوحة: 1.
- تُجُوّزت الخطوة 1 `release-publishing`: ملفات خارج `android_app/lib/nasiyah/`: `.github/workflows/release-android.yml`؛ 2 سؤال مفتوح
- تُجُوّزت الخطوة 2 `installed-version`: ملفات خارج `android_app/lib/nasiyah/`: `android_app/pubspec.yaml`؛ 1 سؤال مفتوح

## 4. الملفات التي تغيّرت
- `android_app/lib/nasiyah/release_zip_reader.dart` — added
- `android_app/test/nasiyah/release_zip_reader_test.dart` — added
- النسخة المستقرة: لم تتغير (مقارنة حيّة بالبصمات المسجّلة)
- ملفات هذه الدورة (التقرير نفسه، ليست من C12): `android_app/lib/nasiyah/CYCLE_REPORT_C14.json`, `android_app/lib/nasiyah/CYCLE_REPORT_C14.md`, `android_app/lib/nasiyah/PACKAGE_C15.json`, `android_app/lib/nasiyah/PACKAGE_C15.md`

## 5. اختبارات C13 ونتائجها الفعلية
| النوع | نجح | الإجمالي | المعنى |
|---|---|---|---|
| REAL | 14 | 14 | نُفِّذ على الملفات الفعلية |
| MODEL | 27 | 27 | محاكاة Python للمنطق، ليست كود Dart |
| Dart tests | — | — | **NOT RUN** |

اتساق ملخص C13 مع قائمة نتائجه: نعم

### REAL
- ✔ stable: stable tree == original C11.zip (file set + SHA-256) — 443 files
- ✔ stable: stable tree == workspace baseline
- ✔ stable: recorded source fingerprint matches stable
- ✔ stable: original/C11.zip in C12 is the delivered original (sha256)
- ✔ workspace: workspace files == recorded current hashes
- ✔ workspace: changed files are exactly the two declared (no existing file modified, both added) — ['android_app/lib/nasiyah/release_zip_reader.dart', 'android_app/test/nasiyah/release_zip_reader_test.dart']
- ✔ workspace: no change outside the declared scope (pubspec, StoredZipReader untouched)
- ✔ rollback: patch applies cleanly (dry-run) on a copy of stable — _reader.dart
checking file android_app/test/nasiyah/release_zip_reader_test.dart
- ✔ rollback: patched copy == workspace source (patch faithful)
- ✔ rollback: reverse patch restores copy to original byte-for-byte — 443 files
- ✔ rollback: discarding workspace folder leaves stable identical to original
- ✔ static: check_dart_static.py on workspace source (not a compiler) — checked 200 Dart files; 0 problem(s)
- ✔ regression: python tool suite: same 6 pre-existing failures as C11 baseline, 4788 PASS — ['check_activation_journal.py', 'check_activation_journal_store.py', 'check_backup_engine.py', 'check_backup_staging.py', 'check_saf_dart.py', 'check_saf_native.py']
- ✔ regression: plan selftest — selftest OK (6 assertions)
### MODEL
- ✔ failure: workspace tampered new file is detected as corrupt (and untouched copy was ready)
- ✔ failure: workspace deleted new file is detected as corrupt (and untouched copy was ready)
- ✔ failure: workspace unrecorded extra file is detected as corrupt (and untouched copy was ready)
- ✔ failure: workspace tampered existing file is detected as corrupt (and untouched copy was ready)
- ✔ model-reader: zipball layout listed; deflated entries read byte-exact; compressed < original
- ✔ model-reader: stored entry read
- ✔ model-reader: empty deflated file reads empty
- ✔ model-reader: corrupt deflate fails
- ✔ model-reader: CRC mismatch fails
- ✔ model-reader: declared size < real fails (bomb guard)
- ✔ model-reader: declared size > real fails
- ✔ model-reader: maxBytes enforced before decompress
- ✔ model-reader: truncated archive rejected
- ✔ model-reader: unsafe name rejected: ../evil.txt
- ✔ model-reader: unsafe name rejected: a/../../evil.txt
- ✔ model-reader: unsafe name rejected: /abs.txt
- ✔ model-reader: unsafe name rejected: C:/x.txt
- ✔ model-reader: unsafe name rejected: a\b.txt
- ✔ model-reader: unsafe name rejected: ./x
- ✔ model-reader: unsafe name rejected: a//b
- ✔ model-reader: safe names accepted
- ✔ model-reader: duplicate names rejected
- ✔ model-reader: encrypted rejected
- ✔ model-reader: unsupported method rejected
- ✔ model-reader: not a zip / tiny rejected
- ✔ model-reader: reading a directory fails
- ✔ model-reader: real deflated zip (zipfile) read byte-exact
### NOT-RUN
- ⏸ لم يُشغَّل dart: flutter test test/nasiyah/release_zip_reader_test.dart — no Dart/Flutter SDK; SDK download blocked by proxy (403). NOT counted as passed.

## 6. الأخطاء والنقائص المتبقية
- لم يُشغَّل: flutter test test/nasiyah/release_zip_reader_test.dart — no Dart/Flutter SDK; SDK download blocked by proxy (403). NOT counted as passed.
- (ملاحظة C13) 1. أول مهمة: تشغيل اختبارات Dart الـ14 فعلياً + `flutter analyze` (احتمال خطأ ترجمة غير مستبعد، لم يُترجم الكود قط).
- (ملاحظة C13) 2. غير مؤكد: نوع الاستثناء الذي يرميه `ZLibDecoder(raw: true)` عند بيانات تالفة. القارئ يلتقط أي خطأ ويحوّله إلى `ReleaseZipException`، لكن اختبار «deflate تالف» (50 بايت 0xFF) يحتاج تأكيداً على Dart الفعلي، وكذلك أن المبتور بصمت يُكشف بفحص الحجم.
- (ملاحظة C13) 3. مدير C11 (Dart) لم يُشغَّل هو أيضاً؛ اختبارات الفشل/التراجع أعلاه محاكاة له، وصحة `inspect`/`discard` الفعلية تحتاج تشغيل `test/nasiyah/nasiyah_workspace_test.dart`.
- (ملاحظة C13) 4. `source.path` في workspace.json نسبي؛ المدير يتوقع مساراً مطلقاً عند الفتح على الجهاز (ملاحظة C12).
- (ملاحظة C13) 5. القارئ غير موصول بأي مكان (الخطوة 5 من الخطة) فلا اختبار تكامل ممكن بعد.

## 7. التحقق الحيّ وقت توليد التقرير
- stable_equals_baseline: نعم
- workspace_equals_recorded_current: نعم
- original_zip_present: نعم
- patch_present: نعم
