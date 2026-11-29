# 4 — Atomic file write (ملف مؤقت ثم إعادة تسمية)

* **النوع:** أسلوب منفَّذ (`MethodKind.builtIn`)، المعرّف
  `builtin:atomic file write (temp file then rename)`.
* **الموضع المسجَّل:** `android_app/lib/brain/method_library.dart (FileMethodRegistryStore)`.
* **الأسماء البديلة المسجَّلة:** `atomic write`، `temp file then rename`.

## الاسم والهدف
حفظ سجل الأساليب `idrici_methods.json` بكتابة ذرّية كي لا يبقى ملف نصف مكتوب إذا انقطعت
العملية أثناء الكتابة.

## المدخلات
`Future<void> write(String json)` (واجهة `MethodRegistryStore`). المسار المرجعي:
`<application support dir>/idrici_methods.json`، ويمكن حقن `baseDirectory` في المُنشئ
(للاختبارات).

## المخرجات
لا قيمة؛ الأثر ملف جديد كامل المحتوى. القراءة المقابلة `read()` تعيد النص أو `null` إن لم
يوجد الملف.

## طريقة العمل
1. إنشاء المجلد الأب (`create(recursive: true)`).
2. كتابة المحتوى كاملاً في `idrici_methods.json.tmp` مع `flush: true`.
3. `rename` للملف المؤقت فوق الملف الحقيقي.

## المجالات المناسبة
ملفات حالة صغيرة تُعاد كتابتها كاملة في كل تغيير (كالسجل هنا).

## الحدود وما لا يناسبه
* الذرّية هنا هي ضمان `rename` في نظام الملفات؛ **لا `fsync` للمجلد** في الكود.
* تُعاد كتابة الملف كله في كل مرة: غير مناسب للبيانات الكبيرة أو الكتابة المتكررة جداً.
* لا قفل بين عمليات متزامنة؛ الحماية من التزامن في `MethodLibrary` تخص البحث لأسلوب
  بعينه (`_running`) لا الملف.
* `MemoryMethodRegistryStore` بديل في الذاكرة للاختبارات بلا أي كتابة على القرص.

## أمثلة استخدام
```dart
final store = FileMethodRegistryStore();
await store.write('{"version":1,"methods":[]}');
final raw = await store.read(); // النص أو null
```
