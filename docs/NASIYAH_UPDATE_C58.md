# C58 — تفعيل «حدّثني لهذا الكود» داخل الناصية

## ما أُنجز (على الوحدات الحالية فقط)
| الوحدة | التعديل |
|---|---|
| `nasiyah_menu.dart` | الزر حقيقي؛ نتيجة بصفّين: أيقونة ZIP للنسخة الجديدة وأيقونة MD للتقرير، ولكل منهما زر «حفظ إلى الهاتف» (SAF) |
| `manual_zip_loader.dart` | `updatePreviousCode`، بوابات التحقق، `nextZipFileName`، `buildDevelopmentReportMd` |
| `nasiyah_self_evolution_core.dart` | `selectDevelopment` + أنواع قيم `EvolutionDevelopmentRecipe/Skip/Selection` + وصفة `release-publishing` (إنشاء فقط) |
| `nasiyah_import_analysis.dart` | `evolution` getter، و`evidenceRef` و`expectPristine` اختياريان |
| `nasiyah_workspace.dart` | `archiveRoot` اختياري (يحفظ جذر الأرشيف الأصلي) |
| `backup_zip.dart` | `allowNestedPaths` (الافتراضي false = السلوك السابق) |
| `saf_service.dart` + Kotlin | `mimeType` اختياري (الافتراضي `application/zip`) كي لا يصير الملف `x.md.zip` |
| `inventory_spec.json` | نمط `sun-ui` ثُبّت (كان إيجاباً كاذباً) |

لا ملف `lib/` جديد ولا محرك/مدير/خدمة/Runner جديد.

## التسلسل
نسخة عمل (آخر استيراد لم يُعدَّل، وإلا اختيار ZIP) ← `analyze` (النقص يدخل الطابور) ← `selectDevelopment` (تطوير **واحد**) ← `writeFile` داخل نسخة العمل ← بوابات (الأصل لم يتغير، لا حذف/تعديل، الملفات المعلنة فقط، المحتوى، تحليل لاحق يغلق النقص دون تراجع) ← `writeStoredZip` متداخل ← إعادة فتحه بـ`ReleaseZipReader` ومطابقة SHA-256 ← تقرير MD. أي فشل = لا ZIP ولا تقرير.

التسمية: `a1→a2`، `a9→a10`، `a09→a10`، `d→d2` (الاسم بلا رقم = نسخة أولى).

## حدود صريحة
- **لم يُشغَّل Dart/Flutter** (غير متوفر): لا `flutter analyze` ولا `flutter test`؛ 20 اختبار وحدة + 4 اختبارات واجهة **مكتوبة وغير منفَّذة**. الدليل المنفَّذ فقط: `tools/check_nasiyah_update_c58.py` (بنيوي + محاكاة خوارزمية بايثون؛ ليست اختباراً للكود الفعلي).
- الوصفة الوحيدة المبنية: `release-publishing` (workflow جديد يعيد استعمال `build-android.yml`). النواقص التي تتطلب تعديل كود قائم (مثل `update-action` في نسخ أقدم) تبقى استشارية ولا تُطبَّق آلياً لأن ذلك قد يحذف سلوكاً.
- الـworkflow لم يُشغَّل على GitHub؛ ZIP الناتج مخزَّن بلا ضغط (أكبر من الأصل).
- لم يُجرَّب حفظ SAF ولا أيقونة `Icons.folder_zip` على هاتف.


## F59 واجهة تقدم الناصية
- استبدال القائمة المختصرة بلوحة الناصية داخل التطبيق تضم تحميل ZIP، ومؤشر تقدم، وزر «نفّذ تطوير»، ومؤشر تقدم منفصل.
- `NasiyahProgress.stageFraction` يتيح نسب مرحلة مُعلنة من مراحل ملموسة، بينما يبقى تقدم الفك مرتبطاً بالبايتات.
- تحديث لوحة الحالة أثناء العمليات، مع عرض نتائج ZIP وMD في نافذة نتيجة قائمة.
- التقدم المجهول يبقى indeterminate؛ لا يختلق قيمة. نجاح التطوير فقط يرفع المؤشر إلى 100%.
- فحوص Python المنفذة: C58 73 PASS/0 FAIL، Gap evolution 88 PASS/0 FAIL، ZIP analysis 77 PASS/0 FAIL. لم يتوفر Dart/Flutter؛ لم تُشغّل اختبارات Flutter أو البناء أو الهاتف.
