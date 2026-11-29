# 13 — `MethodDirectory` و`MethodEntry` (القراءة الموحَّدة)

* **النوع:** طبقة قراءة رقيقة (C22) — ليست مكتبة جديدة ولا خوارزمية.
* **المصدر:** `lib/methods/method_directory.dart` و`lib/methods/method_entry.dart`.

## الاسم والهدف
مدخل واحد يعدّد الأساليب الموجودة من المصادر الثلاثة، وكل مدخل يحمل **الكائن الأصلي نفسه**
(`source`) وموضع أصله (`origin`) بلا نسخ أو إعادة تعريف.

## المدخلات
المُنشئ `MethodDirectory({MethodLibrary? library, builtInMethods, catalog, suggester})`:
* `library` اختياري؛ بدونه لا أساليب مستخدم.
* الباقي افتراضه الأصول نفسها (`builtInRegisteredMethods`، `methodSuggestionCatalog`)، وتُستبدل في
  الاختبارات فقط.

## المخرجات
`MethodEntry`: `id` و`name` و`kind` (`userLibrary` / `builtIn` / `suggested`) و`origin` و`source`،
مع `userRecord` و`registered` و`suggestion` (واحد منها فقط غير `null`).

| الدالة | تعيد |
|---|---|
| `userMethods({force})` | أساليب المستخدم من `MethodLibrary.load` (قد يرمي كما يرمي الأصل) |
| `builtIn()` | الأساليب الأربعة المنفَّذة؛ المعرّف `builtin:` + `normalizeMethodName(name)` |
| `suggested()` | الاقتراحات الست من الكتالوج |
| `existing()` | `userMethods` ثم `builtIn` (بلا الاقتراحات) |
| `findById(id)` | مدخل من الموجودة ثم الاقتراحات، أو `null` |
| `libraryNames()` | أسماء مكتبة المستخدم |
| `suggest(gapReport)` | استدعاء [المقترِح](12-method-suggester.md) بالأسماء والسجلات الأصلية |

## طريقة العمل
لفّ كل أصل بـ`MethodEntry` عبر المنشئات `fromRecord`/`fromRegistered`/`fromSuggestion`. `origin`
لأساليب المستخدم ثابت (`userMethodsOrigin`)، وللاقتراحات (`suggestedMethodsOrigin`)، وللمنفَّذة هو حقل
`where` الأصلي حرفياً. لا كتابة ولا شبكة ولا حالة محفوظة.

## المجالات المناسبة
شاشات أو منطق يحتاج قائمة موحَّدة بما هو «موجود» دون معرفة موقع كل مصدر.

## الحدود وما لا يناسبه
* **للقراءة فقط:** الإضافة والبحث والشرح والامتحان والحذف تبقى على `MethodLibrary` (`library`).
* `findById` و`existing` يقرآن السجل في كل نداء (`load` يخزّن مؤقتاً إلا مع `force`).
* معرّف المنفَّذ مشتق من الاسم ولا يُخزَّن، فتغيير الاسم الأصلي يغيّر المعرّف.
* `suggest` لا يُستدعى من أي واجهة حالياً، ونتيجته استشارية.

## أمثلة استخدام
```dart
final dir = MethodDirectory(library: library);
for (final e in await dir.existing()) {
  print('${e.kind.name}: ${e.name} ← ${e.origin}');
}
final crc = await dir.findById('builtin:crc-32 integrity check');
print(crc?.registered?.where);
```
