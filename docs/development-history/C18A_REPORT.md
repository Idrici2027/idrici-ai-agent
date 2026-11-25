# C18-A — استخراج بيانات محاولات التطوير من سجل C17 (انطلاقاً من C17.zip)

## ما نُفِّذ
وظيفة قراءة فقط تأخذ سجل المحاولات الموجود (`NasiyahAttemptLog` من C17) وتعيد لكل محاولة: **الهدف، النتيجة، الأخطاء، الاختبارات المسجلة** (ورقم المحاولة للتعريف فقط). لم يُنفَّذ شيء آخر.

| الملف (داخل نسخة العمل `nasiyah_workspaces/c12-zip-reader/source/`) | |
|---|---|
| `android_app/lib/nasiyah/nasiyah_attempt_extractor.dart` | جديد: `NasiyahAttemptExtractor` |
| `android_app/test/nasiyah/nasiyah_attempt_extractor_test.dart` | جديد: 11 اختبار Dart |

خارج نسخة العمل أُضيف فقط: `C18A_tools/extract_model_check.py` و`C18A_TEST_LOG.txt` و`C18A_CHANGES.patch` وهذا التقرير. الملف الوحيد الذي عُدِّل هو `workspace.json` (أُضيفت بصمتا الملفين الجديدين في آخر `current`، ولا شيء غير ذلك)، وإلا اعتبره مدير C11 نسخة تالفة.

## الواجهة
- `NasiyahAttemptExtractor.extractAll(log)` ← كل المحاولات بترتيب أرقامها.
- `NasiyahAttemptExtractor.extractOne(log, number)` ← محاولة واحدة (`notFound` إن لم توجد).
- `NasiyahAttemptExtractor.fromRecord / fromRecords` ← دوال نقية بلا قراءة قرص.
- كل `AttemptExtract` فيه `toJson()` بالحقول: `number, goal, result, errors, tests`.

## ما يُعدّ «خطأ» (نقل حرفي، دون تفسير)
1. `failureReason` إن وُجد.
2. `stopReason` إن وُجد.
3. كل اختبار حالته `failed`: اسمه وتفصيله كما سُجِّلا.

الاختبار `notRun` يظهر في قائمة الاختبارات ولا يُعدّ خطأً. المحاولة التي لم تنتهِ تُعرض `inProgress` بلا أخطاء ولا اختبارات، ولا تُعرض نجاحاً.

## ما لم يُفعَل (حسب الطلب)
- **لا تحليل للأسباب**: لا تصنيف ولا تفسير ولا استنتاج؛ النصوص كما كُتبت.
- **لا تعديل للسجلات**: الوظيفة تستدعي `attempts()` / `attempt()` فقط؛ لا `begin/finish/link/addNote` ولا `closeInterrupted` ولا كتابة.
- **لا تخزين جديد**: لا ملفات ولا جداول ولا اعتماد جديد (الملف يستورد `nasiyah_attempt_log.dart` فقط).
- السجل التالف يُرفض كاملاً بالرمز `corrupt` (لا قراءة جزئية ولا إصلاح)، كما في C17.

## النتائج الفعلية (من `C18A_TEST_LOG.txt`)
| النوع | نجح | الإجمالي | المعنى |
|---|---|---|---|
| MODEL | 12 | 12 | محاكاة Python لقواعد الاستخراج فوق نموذج C17، **ليست كود Dart** |
| فحص ساكن | — | — | `tools/check_dart_static.py`: 204 ملف، 0 مشكلة (**ليس مترجماً**) + توازن الأقواس في الملفين |
| Dart tests | — | — | **NOT RUN** — 11 اختباراً كُتبت ولم تُشغَّل (لا SDK) |

- فحص `patch`: يُطبَّق على C17 دون أخطاء (3 ملفات).
- أُعيد توليد `workspace.json` من الأصل ولم يتغير فيه غير السطرين المضافين.

## حدود صريحة
1. **كود Dart لم يُترجَم ولم يُنفَّذ**؛ ما أُثبت هو منطق نموذجه والفحص الساكن. الأمر: `cd android_app && flutter test test/nasiyah/nasiyah_attempt_extractor_test.dart`.
2. **لا مُنادٍ بعد** للوظيفة في واجهة التطبيق؛ هي جاهزة للربط فقط.
3. **لا بيانات حقيقية للاختبار**: لا يوجد في C17 سجل محاولات فعلي مُنتَج على جهاز؛ الاختبارات تبني سجلاً مؤقتاً بواجهة C17 نفسها.
4. لم أحدّث `C17_PACKAGE_MANIFEST.json` ولا تقارير الدورات السابقة (سجلات تاريخية)؛ أدوات C14/C16 مثبَّتة على مجموعة ملفات قديمة وستعدّ الملفين الجديدين تغييراً إضافياً.
5. موضع الملف: وُضع داخل نسخة العمل (`.../source/android_app/lib/nasiyah/`) كما فعلت C17؛ **الشجرة المستقرة `idrici-ai-agent-main/` لم تتغير**. إن أردته فيها فانسخ الملفين.

## التراجع
`cd nasiyah_workspaces && patch -R -p1 < ../C18A_CHANGES.patch` على نسخة طُبِّق عليها.
