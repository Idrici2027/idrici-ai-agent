# 1 — SHA-256 checksum

* **النوع:** أسلوب منفَّذ (`MethodKind.builtIn`)، المعرّف `builtin:sha-256 checksum`.
* **الموضع المسجَّل:** `android_app/pubspec.yaml (crypto) + android_app/lib/backup`.
* **الأسماء البديلة المسجَّلة:** `sha-256`، `sha256`، `sha-256 checksum (package:crypto)`.

## الاسم والهدف
بصمة SHA-256 لمحتوى (بايتات أو نص أو ملف) بدالة التجزئة من حزمة `package:crypto`
(`crypto: ^3.0.3` في `pubspec.yaml`). **لا تنفيذ خاصاً بالمشروع للخوارزمية**؛ المشروع
يستدعي `sha256` فقط. الهدف: التحقق من سلامة الملفات والنسخ الاحتياطية، وتوليد بصمة
حتمية لمحتوى.

## المدخلات
بحسب موضع الاستدعاء الفعلي:
* بايتات: `sha256.convert(List<int>)` (مثلاً `utf8.encode(text)`).
* ملف كامل: `sha256.bind(file.openRead()).first`.
* بث متقطّع: `sha256.startChunkedConversion(sink)` ثم `add(chunk)` ثم `close()`.

## المخرجات
`Digest`؛ ويُستعمل نصه السداسي عبر `.toString()` (64 خانة سداسية). في كل المواضع
المقروءة تُقارَن السلسلة الناتجة بسلسلة مخزَّنة.

## طريقة العمل
المواضع الفعلية في `lib/`:
* `backup/backup_validator.dart` — `_digest`: يحسب CRC-32 وSHA-256 معاً أثناء قراءة عنصر
  الأرشيف مجزّأً، ثم يقارن بـ`checksums.sha256` وبحقل `database.sha256` في الـmanifest.
* `backup/backup_swap_engine.dart`، `backup/backup_staged_verifier.dart`،
  `backup/backup_brain_restore.dart` — بصمة ملف قاعدة البيانات بعد النسخ/التجهيز مقابل بصمة
  الخطة (`hashMismatch` عند الاختلاف).
* `brain/brain_backup_foundation.dart` — `contentSha256(List<String?> fields)`: يُنتج
  `jsonEncode` لقائمة الحقول (القيم الفارغة `null` تصير `''`) ثم SHA-256 لـUTF-8 منها.
* `brain/extraction_models.dart` — `extractionDigest(text)`: SHA-256 لنص UTF-8؛ يستعمله
  `extraction_classifier.dart` لبصمة المحتوى، و`extraction_conflicts.dart` (أول 12 خانة).

## المجالات المناسبة
كشف التلف أو عدم التطابق بين نسختين من ملف، وبصمة حتمية للمحتوى لاكتشاف التكرار.

## الحدود وما لا يناسبه
* **ليس توثيقاً للمصدر ولا توقيعاً:** لا مفتاح فيه. في مسار التحقق الحالي تُقرأ البصمات
  المرجعية من الأرشيف نفسه (`checksums.sha256`)، فالمطابقة تكشف التلف لا العبث المتعمَّد
  من طرف يعيد كتابة الأرشيف كله.
* `contentSha256` تعتمد ترتيب الحقول وعددها: تغيير أحدهما يغيّر البصمة.
* `extractionDigest` تعتمد النص كما هو؛ التوحيد (`normalizeExtractionText`) يجري قبلها عند
  المُنادي لا داخلها.
* لا يصلح لتخزين كلمات المرور.

## أمثلة استخدام
```dart
import 'dart:convert';
import 'package:crypto/crypto.dart' show sha256;

final hex = sha256.convert(utf8.encode('نص')).toString();      // نص ← بصمة
final fileHex = (await sha256.bind(file.openRead()).first).toString(); // ملف
```
