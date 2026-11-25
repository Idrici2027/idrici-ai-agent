# 7 — المزامنة عند توفر الاتصال (`MethodLibrary.syncWhenOnline`)

* **النوع:** عملية في مكتبة أساليب المستخدم.
* **المصدر:** `lib/brain/method_library.dart` — `syncWhenOnline` و`load` (استرداد البحث المنقطع).

## الاسم والهدف
إعادة محاولة ما أُجِّل بسبب انقطاع الاتصال، وتحديث المعرفة المتقادمة، بتمريرة واحدة.

## المدخلات
`Future<int> syncWhenOnline({bool includeFailed = false})`.

## المخرجات
عدد الأساليب التي تغيّرت **حالتها** (`status`) بعد المحاولة.

## طريقة العمل
يمرّ على نسخة من القائمة، وأسلوب «مستحق» إن تحقق أحد:
* حالته `added` و`waiting = true`؛
* `includeFailed` و`failed`؛
* له معرفة (`pack` و`knowledgeIds`) ومرّ على `researchedAt` أكثر من **30 يوماً** (`staleAfter`).

لكل مستحق يُستدعى [`research`](06-research-and-learn.md). **يتوقف عند أول سجل يبقى `waiting`**
(الاتصال ما زال مقطوعاً).

**استرداد البحث المنقطع** (في `load`): بحث `researching` أقدم من **5 دقائق** (`researchTimeout`) ولا
يجري في الجلسة يُعاد إلى `learned` إن كانت له معرفة وإلا إلى `added` مع `waiting = true`.

## المجالات المناسبة
الاستدعاء عند عودة الاتصال أو فتح الشاشة، لمكتبة تُبنى أحياناً بلا إنترنت.

## الحدود وما لا يناسبه
* متسلسل: أسلوب بعد آخر، فقد يطول مع كثرة المستحقين.
* لا يعيد `failed` ما لم يُطلب `includeFailed`.
* الفشل غير الانقطاعي لا يوقفه؛ يُسجَّل على السجل ويكمل.
* لا جدولة ذاتية: يجب على المُنادي استدعاؤه.

## أمثلة استخدام
```dart
final changed = await library.syncWhenOnline();
final retryAll = await library.syncWhenOnline(includeFailed: true);
```
