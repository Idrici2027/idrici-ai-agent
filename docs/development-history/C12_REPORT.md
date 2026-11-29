# C12 — تنفيذ تعديل واحد من خطة C10 (في بيئة C11 المعزولة)

## التعديل المنفَّذ
**الخطوة 3 من خطة C10 — `zip-extract-deflate`**: قارئ ZIP يدعم deflate (أرشيفات GitHub zipball).
- ثغرة الجرد (C9): الحالة `missing`، الخطورة `high` — «القارئ الوحيد StoredZipReader يقبل STORED فقط».
- المسار: `android_app/lib/nasiyah/release_zip_reader.dart` (جديد، ضمن المجلد المطلوب).

### لماذا هذه الخطوة وليست الأولى؟
- الخطوة 1 (`release-publishing`): ملفها `.github/workflows/release-android.yml` خارج `android_app/lib/nasiyah/`، وسؤالاها المفتوحان (نمط الوسم، أيّ أصل يُحفظ) لم يُحسما، واختبارها يتطلب دفع وسم إلى GitHub (ممنوع).
- الخطوة 2 (`installed-version`): تعدّل `pubspec.yaml` (خارج المجلد) وتتطلب قرار إضافة اعتماد جديد.
- الخطوة 3: أول خطوة بلا تبعيات، ملفها داخل `lib/nasiyah/`، مدعومة بالجرد. سؤالها المفتوح («ZLibCodec أم حزمة archive؟») حُسم بالخيار الذي لا يضيف اعتماداً: `dart:io` `ZLibDecoder(raw: true)`.

## الملفات التي تغيّرت (في نسخة العمل فقط)
| الملف | التغيير |
|---|---|
| `android_app/lib/nasiyah/release_zip_reader.dart` | جديد: `ReleaseZipReader`، `ReleaseZipEntry`، `ReleaseZipException`، `isSafeReleaseEntryName` |
| `android_app/test/nasiyah/release_zip_reader_test.dart` | جديد: 14 اختباراً (مرجع success_test للخطة) |

لم يُعدَّل أي ملف موجود. لم يُمسّ `pubspec.yaml` ولا `StoredZipReader`. أعاد القارئ استخدام `crc32Update` الموجود.

## السلوك
قراءة فقط (لا استخراج ولا شبكة). عناصر deflate وSTORED؛ رفض: `..` و`.` والمسارات المطلقة و`\` وحرف القرص وNUL والأسماء المكررة، التشفير، ZIP64، تعدد الأقراص، الطرق غير 0/8. التحقق من الحجم المعلن (حارس قنبلة الضغط) ومن CRC-32 وحد `maxBytes` قبل الفك.

## نتيجة الاختبار — بصراحة
- **اختبارات Dart لم تُشغَّل**: لا يوجد Dart/Flutter في بيئة التنفيذ. الأمر: `cd android_app && flutter test test/nasiyah/release_zip_reader_test.dart`.
- `tools/check_dart_static.py` (فحص ساكن لا مترجم): 200 ملف Dart، 0 مشكلة.
- نموذج Python لمنطق القارئ (ليس كود Dart نفسه) على zip حقيقي مضغوط بـ deflate بتخطيط zipball: نجحت القراءة بايت-بايت، ورُفضت الأسماء غير الآمنة السبعة.
- `run_all_brain_checks.py`: 4788 PASS و6 أدوات فاشلة، **مطابقة تماماً** للنتيجة على الأصل قبل التعديل (فشل سابق، ليس من C12).
- إعادة جرد C9 على نسخة العمل تُظهر `zip-extract-deflate` صار «موجوداً» (4 ثغرات بدل 5). لم يُحفظ ناتج الجرد؛ أُعيد ملف الجرد المحفوظ كما كان.

## حماية النسخة المستقرة والتراجع
- `idrici-ai-agent-main/` في هذا الأرشيف **مطابقة بايت-ببايت لـ C11** (بصماتها تساوي `baseline` في `workspace.json`).
- `original/C11.zip` الأصل كما سُلِّم، SHA-256: `1e7ddd33e4427c18324bcea4c3018934a35ab18a2c2c43a2885477c4189f8787`.
- التعديل كله في `nasiyah_workspaces/c12-zip-reader/` (صيغة C11: `source/` + `workspace.json` بالأساس والحالي).
- `C12_CHANGES.patch`: فرق قابل للتطبيق (`cd idrici-ai-agent-main && patch -p1 < ../C12_CHANGES.patch`) — **لم يُطبَّق** على المستقرة.
- التراجع: احذف مجلد `nasiyah_workspaces/c12-zip-reader/` (هذا هو `discard` في C11)؛ لا شيء آخر تغيّر.
- ملاحظة: `source.path` في `workspace.json` نسبي (`../../idrici-ai-agent-main`) لأن المسار المطلق الأصلي في بيئة التنفيذ لا قيمة له خارجها؛ مدير C11 يتوقع مساراً مطلقاً عند الفتح على الجهاز.

## لم يُفعل
لا دفع إلى GitHub، لا تعديل آخر من الخطة، لا ربط للقارئ بقائمة الناصية (ذلك للخطوة 5).
## الخطوة التالية المقترحة
الخطوة 1 بعد حسم نمط الوسم، أو الخطوة 2 بعد قرار `package_info_plus` مقابل `--dart-define`.
