# 3 — Raw DEFLATE inflate via `dart:io` `ZLibDecoder`

* **النوع:** أسلوب منفَّذ (`MethodKind.builtIn`)، المعرّف
  `builtin:raw deflate inflate via dart:io zlibdecoder`.
* **الموضع:** `android_app/lib/nasiyah/release_zip_reader.dart` (`ReleaseZipReader`).
* **القدرة التي يعالجها صراحةً:** `zip-extract-deflate` (حقل `solvesGapIds`).
* **الأسماء البديلة المسجَّلة:** `raw deflate inflate`، `zlibdecoder`، `deflate inflate`.

## الاسم والهدف
قراءة أرشيفات ZIP الخاصة بإصدارات GitHub (zipball) وفك عناصرها المضغوطة بطريقة DEFLATE
(8) أو المخزّنة (0) عبر `ZLibDecoder(raw: true)`، دون اعتماد جديد في `pubspec`.
**قراءة فقط:** لا يكتب ملفات ولا يستخرج إلى القرص ولا يستعمل الشبكة.

## المدخلات
* `ReleaseZipReader.open(File file)`: ملف أرشيف على القرص.
* `entry(String name)`: اسم عنصر. `entries`: القائمة بعد الفتح.
* `readEntry(ReleaseZipEntry e)`: عنصر ليس مجلداً.
* `readBytes(e, {maxBytes = 8 << 20})`: العنصر وحدّ الحجم المسموح (8 ميغابايت افتراضياً).
* `isSafeReleaseEntryName(String)`: دالة عامة لفحص اسم عنصر.

## المخرجات
* `open` ← `ReleaseZipReader` فيه `entries` (`ReleaseZipEntry`: الاسم، الطريقة، CRC، الحجمان،
  الإزاحة).
* `readEntry` ← `Stream<List<int>>` بالمحتوى بعد الفك.
* `readBytes` ← `Uint8List`.
* أي رفض ← `ReleaseZipException(message)`.

## طريقة العمل
1. **الفتح:** قراءة آخر 65557 بايتاً كحدّ أقصى، والبحث للخلف عن توقيع نهاية الأرشيف
   (`0x06054b50`) بشرط أن يطابق طول التعليق نهاية الملف؛ ثم قراءة الدليل المركزي وفحص كل مدخل.
2. **فحص المدخل:** اسم UTF-8 صالح وآمن، لا تكرار، لا تشفير، الطريقة 0 أو 8 فقط، لا ZIP64،
   حجما STORED متساويان، المجلد بلا بيانات، والإزاحة قبل الدليل المركزي.
3. **القراءة:** التحقق من الرأس المحلي (التوقيع وتطابق الاسم) وأن البيانات لا تتجاوز بداية
   الدليل المركزي، ثم `openRead(start, start + compressedSize)`، ومع طريقة 8 يُمرَّر البث عبر
   `ZLibDecoder(raw: true)`.
4. **التحقق أثناء البث:** يُجمع الحجم و`crc32Update`؛ يفشل إن زاد الناتج عن المعلن (أثناء
   البث)، أو قلّ، أو لم يطابق CRC-32 (عند نهاية البث). أي استثناء فك يُلفّ بـ«Corrupt compressed
   data».
5. **اسم آمن:** مسار نسبي بفواصل `/`، بلا `..` ولا `.` ولا مطلق ولا `\` ولا حرف قرص ولا NUL،
   بطول ≤ 1024 بايت.

## المجالات المناسبة
قراءة أرشيفات إصدارات GitHub المنزَّلة، وفحص محتواها قبل أي استعمال لاحق.

## الحدود وما لا يناسبه
مرفوض صراحةً: ZIP64، التشفير، الأرشيف متعدد الأقراص، طرق ضغط غير 0 و8، أكثر من 50000 عنصر،
والأسماء غير الآمنة.
* لا يكتب ولا يستخرج: للاستخراج يلزم مُنادٍ يكتب بنفسه.
* `readBytes` يحمّل العنصر كله في الذاكرة ضمن `maxBytes`.
* الفحص الكامل لـCRC يحدث عند آخر البث: مستهلك `readEntry` يرى القطع قبل التحقق النهائي
  ويجب أن يعامل الاستثناء الأخير كإبطال لما قرأه.
* **لا مُنادٍ له في `lib/` حالياً** (يغطيه `test/nasiyah/release_zip_reader_test.dart` فقط).

## أمثلة استخدام
```dart
final reader = await ReleaseZipReader.open(File(zipPath));
final entry = reader.entry('repo-main/README.md');
if (entry != null && !entry.isDirectory) {
  final bytes = await reader.readBytes(entry); // يرمي ReleaseZipException عند أي مخالفة
}
```
