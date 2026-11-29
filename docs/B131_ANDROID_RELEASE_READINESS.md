# B131 — جاهزية الإصدار النهائي على Android

**الحالة: التطبيق لم يُبنَ ولم يُختبر. لم يُبنَ أي APK ولم يُثبَّت أو يُشغَّل أي شيء على هاتف.**

## البيئة
- متوفر: Java 21، Python 3.12.
- غير متوفر: Flutter/Dart SDK، Android SDK، Gradle، شبكة (لا تنزيل ممكن).
- النتيجة: **لا بناء APK ولا `flutter analyze` ولا `flutter test`.** المشروع جُهّز للبناء لاحقاً فقط.

## ما فُحص فعلاً (وطريقة الفحص)
| البند | النتيجة | الطريقة |
| --- | --- | --- |
| لا مجلد `android/` في المستودع | بتصميم سابق: `build-android.yml` يولّده بـ`flutter create` ثم يحقن الملفات | قراءة |
| خطوة الأذونات في `build-android.yml` | تضيف INTERNET وRECORD_AUDIO وMODIFY_AUDIO_SETTINGS وCAMERA، و`camera required=false`، واستعلامات TTS والتعرف على الكلام؛ idempotent؛ الناتج XML سليم | شُغّل الكود المستخرج من الـworkflow مرتين على manifest **كتبتُه يدوياً على شكل قالب Flutter** (ليس ناتج `flutter create` حقيقي) |
| `tools/patch_android_saf.py` | يُنسخ ملفات Kotlin ويسجّل القناة في `MainActivity`؛ المرة الثانية لا تغيّر شيئاً | شُغّل مرتين على مشروع مصطنع بـ`MainActivity.kt` قياسي |
| ملفات SAF بـKotlin | لا نداء API أعلى من 21 (`buildDocumentUriUsingTree`, `getTreeDocumentId`, أذونات URI الدائمة)؛ لا `isTreeUri` من النظام (دالة محلية) | قراءة/grep فقط، لم تُترجم |
| عنوان الخادم | `https://…onrender.com` فلا حاجة لإعداد cleartext | قراءة `chat_api.dart` |
| أمر البناء | `flutter build apk --release` بلا `--split-per-abi` ولا `--target-platform`: APK واحد يضم المعماريات الافتراضية (يشمل armeabi-v7a) | قراءة |
| YAML (5 workflows) و`pubspec.yaml` | صالحة التركيب | `yaml.safe_load` |
| `check_dart_static.py` | 172 ملف Dart، 0 مشكلة (**ساكن، ليس ترجمة**) | شُغّل |
| `run_all_brain_checks.py` | 4147 PASS، 3 أدوات فاشلة هي نفسها منذ B129D (`check_backup_engine` 5، `check_activation_journal` 1، `check_activation_journal_store` 3): فحوص نصية قديمة، لم تُمسّ | شُغّل |
| اختبارات الخادم (`unittest discover`) | 1062 جُمع: 1057 شُغّلت بلا فشل، 4 متخطّاة، 5 ملفات لا تُحمَّل (تحتاج pytest/FastAPI) كما في B130 | شُغّل |

## توافق Android 8.1 (API 27) وSamsung Galaxy J7 Prime 2
- **غير مثبت بتجربة.** لا هاتف ولا مشغّل Android هنا.
- `minSdk`: لم يُضبط في المستودع؛ يعتمد على القيمة الافتراضية لقالب Flutter عند البناء. **لم يمكن التحقق من أنها ≤ 27.** أُضيف فحص يقرأها من APK الناتج (انظر أدناه).
- المعمارية: الهاتف قد يعمل بنظام 32 بت (armeabi-v7a)؛ **هذا غير مؤكد لهاتفك**. البناء الحالي يضم armeabi-v7a، فلا تُضف `--target-platform android-arm64` أو `--split-per-abi` دون تحقق.
- مكتبة الأفاتار `avatar3d.bundle.js` تُبنى بـ`esbuild --target=chrome90`. إن كان WebView على الهاتف أقدم من Chrome 90 قد لا يعمل المجسم ثلاثي الأبعاد (الخطأ يُتجاهل بصمت عبر `onerror`). **غير مُختبر**، ولم يُغيَّر الهدف لأن خفضه لم يثبت لازماً وقد يكسر `three.js`.
- `avatar_image.js` و`avatar_model.js` اختياريان ولا يوجدان في المستودع (التحميل يتجاهل غيابهما).

## ما تغيّر في B131
1. **`tools/verify_apk.py` (جديد):** يفحص APK بعد البناء: zip سليم، `classes.dex`، `libflutter.so`، `libapp.so`، أصول الأفاتار، التوقيع (META-INF)، وبوجود `aapt2`: `minSdk ≤ 27`، الأذونات الأربعة، وجود armeabi-v7a. **اختُبر فقط على zip مصطنع و`aapt2` مزيف** لإثبات منطقه (نجاح، وفشل عند minSdk=28، وملف تالف). لم يُجرَّب على APK حقيقي.
2. **`build-android.yml`:** خطوة `Verify APK contents` قبل الرفع، بـ`continue-on-error: true` فلا تمنع رفع الـAPK.
3. لم يُعدَّل أي ملف Dart أو Kotlin أو Python للخادم. **لم يثبت عيب في إعدادات البناء يستوجب تعديل الشيفرة.**

## ما يبقى على المستخدم عند توفر البيئة
```
cd android_app && flutter pub get && flutter analyze && flutter test test/backup test/brain test/saf
```
ثم بناء APK (محلياً أو عبر GitHub Actions عند الطلب) وتشغيل `python3 tools/verify_apk.py <app-release.apk>`، ثم تثبيته على الهاتف واختبار: الدردشة، الصوت، الكاميرا والأفاتار، النسخ الاحتياطي، الاستعادة.

## تحذيرات معلنة
- أنواع تبعيات `pubspec.yaml` لم تُتحقق من pub.dev (لا شبكة)؛ قد يفشل `pub get`.
- التوقيع: قالب Flutter يوقّع release بمفتاح debug افتراضياً (لم يُتحقق منه هنا)؛ التثبيت اليدوي ممكن لكن الملف ليس جاهزاً لمتجر Play.
- `IDRICI_API_KEY` يأتي من سر GitHub؛ إن لم يُضبط يُبنى التطبيق بمفتاح فارغ.
- اسم التطبيق الظاهر على الهاتف سيكون `idrici_ai` (القيمة المولَّدة)؛ لم يُغيَّر.
- Dart/Flutter وFastAPI/pytest والتكامل الحي وGitHub Actions: **لم تُشغَّل**.
