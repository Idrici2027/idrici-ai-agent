# 12 — مقترِح الأساليب `NasiyahMethodSuggester` (ومطابقة الأسماء)

* **النوع:** خوارزمية استشارية نقية (C21).
* **المصدر:** `lib/nasiyah/nasiyah_method_suggester.dart` — `NasiyahMethodSuggester.suggest`،
  `_registeredHit`، `normalizeMethodName`، `MethodSuggestionReport`.

## الاسم والهدف
لكل قدرة ناقصة في تقرير C20 يختار من الكتالوج الثابت (`methodSuggestionCatalog`) الاقتراحات
**غير المسجَّلة سلفاً**، فلا يكرّر أسلوباً موجوداً. **استشاري فقط**: لا يطبّق ولا يثبّت ولا يجلب
كوداً ولا يكتب شيئاً (`appliesChanges`/`installsAnything`/`fetchesExternalCode` كلها `false`).

## المدخلات
`suggest({required CapabilityGapReport gapReport, Iterable<String> libraryMethodNames = const [],
Iterable<RegisteredMethod> builtInMethods = builtInRegisteredMethods, Map catalog =
methodSuggestionCatalog})`
* `gapReport.gaps`: القدرات الناقصة (من `nasiyah_capability_gap_detector.dart`).
* `libraryMethodNames`: أسماء مكتبة المستخدم (يُنتجها `MethodDirectory.libraryNames()`).

## المخرجات
`MethodSuggestionReport`:
* `items`: لكل قدرة `GapSuggestions` بحالة من أربع (`GapSuggestionStatus`): `suggested`،
  `coveredByExisting`، `allAlreadyRegistered`، `noCatalogEntry`.
* `suggestionCount` و`skippedCount` وعدّادا ما استُشير (`libraryNamesConsulted`،
  `builtInConsulted`).
* `toJson()` للتقرير، و`summaryAr()` عرض عربي مختصر لكل اقتراح.
* كل استبعاد `SkippedSuggestion` بسببه (`SuggestionSkipReason`): `libraryRegistered`،
  `builtInRegistered`، `alreadySuggestedInReport`، مع الاسم المطابَق.

## طريقة العمل
1. بناء مفاتيح الأسماء: مكتبة المستخدم، والأساليب المنفَّذة (اسم كل منها وأسماؤه البديلة).
2. لكل قدرة بالترتيب:
   * إن عالجها أسلوب منفَّذ صراحةً (`solvesGapIds` يحوي معرّف القدرة) ← `coveredByExisting` بلا
     اقتراح (أول أسلوب يطابق).
   * وإلا إن لم يكن للقدرة مدخل في الكتالوج ← `noCatalogEntry` ولا يُخترع شيء.
   * وإلا يُفحص كل اقتراح: يُستبعد إن طابق أحد مفاتيحه (`methodName`، `algorithmName`، الأسماء
     البديلة) اسماً في مكتبة المستخدم، ثم في المنفَّذ، ثم فيما اقتُرح سابقاً في التقرير نفسه (بهذا
     الترتيب). المقبول تُسجَّل مفاتيحه لمنع تكراره في القدرات التالية.
3. **`normalizeMethodName`:** قص الأطراف وأحرف صغيرة وطيّ المسافات **لا غير**؛ المطابقة حرفية.

## المجالات المناسبة
عرض اقتراحات حلول للقدرات الناقصة بلا تكرار لما هو مكتوب أو مسجَّل.

## الحدود وما لا يناسبه
* **مطابقة حرفية فقط:** `SHA256` ≠ `SHA-256 hash` ما لم يكن الثاني بديلاً مسجَّلاً. وهذا يختلف عن
  `MethodLibrary.nameKey` الذي يحذف الرموز.
* الكتالوج ثابت بيد المطوّر: قدرة بلا مدخل لا يُقترح لها شيء.
* لا يقيّم جودة الاقتراح ولا يرتّبه؛ الترتيب هو ترتيب الكتالوج.
* مفاتيح المنفَّذ يأخذ فيها الأول عند التكرار (`putIfAbsent`).

## أمثلة استخدام
```dart
final report = const NasiyahMethodSuggester().suggest(
  gapReport: gapReport,                  // من كاشف C20
  libraryMethodNames: ['K-means'],
);
print(report.summaryAr());
for (final item in report.items) {
  print('${item.gap.id}: ${item.status.name}');
}
```
أو عبر الطبقة الموحَّدة (تمرّر الأسماء بنفسها): `await MethodDirectory(library: lib).suggest(gapReport)`.
