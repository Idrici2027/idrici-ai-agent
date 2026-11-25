# توثيق مكتبة الأساليب — `android_app/lib/methods/`

> **C23 — توثيق فقط.** لم يُغيَّر أي ملف Dart ولا أي خوارزمية. كل ما هنا مأخوذ من
> التنفيذ الفعلي في المصادر المذكورة في رأس كل ملف، وكل ما لم يُتحقق منه بالتشغيل
> مكتوب صراحةً على هذا النحو (Dart/Flutter غير متوفرَين في بيئة العمل، فلا شيء هنا
> نُفِّذ أو تُرجم).

## ما هي «المكتبة»؟

`lib/methods/methods.dart` هو المدخل الوحيد للأساليب. لا يملك منطقاً خاصاً بالأساليب؛
يعيد تصدير مصدرين أصليين ويضيف طبقة قراءة:

| المصدر | الملف | ما يمثّله |
|---|---|---|
| أساليب المستخدم (C3) | `lib/brain/method_library.dart` (`MethodLibrary`) | سجل أساليب يضيفها المستخدم ويتعلّمها ويُمتحَن فيها |
| الأساليب المنفَّذة فعلاً + كتالوج الاقتراحات (C21) | `lib/nasiyah/nasiyah_method_suggester.dart` | أربع خوارزميات منفَّذة، وست اقتراحات استشارية، ومقترِح |
| طبقة القراءة الموحَّدة (C22) | `lib/methods/method_directory.dart`, `method_entry.dart` | `MethodDirectory` و`MethodEntry` للقراءة فقط |

## الفهرس

الأساليب **المنفَّذة فعلاً** (كود يعمل في التطبيق):

| # | الأسلوب | الملف | الموضع الأصلي |
|---|---|---|---|
| 1 | SHA-256 checksum | [01-sha256-checksum.md](01-sha256-checksum.md) | `package:crypto` + `lib/backup`, `lib/brain` |
| 2 | CRC-32 integrity check | [02-crc32-integrity-check.md](02-crc32-integrity-check.md) | `lib/backup/backup_zip.dart` |
| 3 | Raw DEFLATE inflate عبر `ZLibDecoder` | [03-raw-deflate-inflate.md](03-raw-deflate-inflate.md) | `lib/nasiyah/release_zip_reader.dart` |
| 4 | Atomic file write (ملف مؤقت ثم إعادة تسمية) | [04-atomic-file-write.md](04-atomic-file-write.md) | `FileMethodRegistryStore` |

عمليات **مكتبة أساليب المستخدم** (`MethodLibrary`):

| # | العملية | الملف |
|---|---|---|
| 5 | إضافة اسم أسلوب (تنظيف + منع التكرار) | [05-add-method-name.md](05-add-method-name.md) |
| 6 | البحث والتعلّم من مصادر موثَّقة | [06-research-and-learn.md](06-research-and-learn.md) |
| 7 | المزامنة عند توفر الاتصال | [07-sync-when-online.md](07-sync-when-online.md) |
| 8 | الشرح والتعمّق | [08-explain-and-deepen.md](08-explain-and-deepen.md) |
| 9 | توليد الامتحان وتصحيحه | [09-exam-generate-and-grade.md](09-exam-generate-and-grade.md) |
| 10 | حساب التقدّم | [10-progress-of.md](10-progress-of.md) |
| 11 | حذف الأسلوب ومعارفه | [11-delete-method.md](11-delete-method.md) |

**المقترِح وطبقة القراءة والاقتراحات**:

| # | العنصر | الملف |
|---|---|---|
| 12 | مقترِح الأساليب `NasiyahMethodSuggester` (+ مطابقة الأسماء) | [12-method-suggester.md](12-method-suggester.md) |
| 13 | `MethodDirectory` / `MethodEntry` (القراءة الموحَّدة) | [13-method-directory.md](13-method-directory.md) |
| 14 | كتالوج الاقتراحات الست (**غير منفَّذة**) | [14-suggested-catalog.md](14-suggested-catalog.md) |

## قالب كل ملف

الاسم والهدف ← المدخلات ← المخرجات ← طريقة العمل ← المجالات المناسبة ← الحدود وما
لا يناسبه ← أمثلة استخدام قصيرة.

## ملاحظات مشتركة

* **ثلاثة تنظيفات للأسماء مختلفة** ولا يُغني أحدها عن الآخر (تفصيلها في الملفين 05 و12):
  `MethodLibrary.normalizeName` / `MethodLibrary.nameKey` / `normalizeMethodName`.
* **أخطاء المكتبة**: كل خطأ منطقي يُرمى `MethodLibraryException` برسالة عربية جاهزة للعرض،
  وفيها `offline` للتفريق بين انقطاع الاتصال وخلل الطلب.
* **ما يجري على الخادم** (البحث، الشرح، الامتحان، التصحيح) موثَّق هنا بقدر ما يؤثر في
  السلوك المرئي للتطبيق، ومصدره `backend/app/agent/method_library.py` في الشجرة
  `idrici-ai-agent-main/` المرفقة بالحزمة؛ الأقسام التي تعتمد عليه موسومة «(الخادم)».
* **أمثلة الاستخدام** مقتطفات توضيحية قصيرة مبنية على التواقيع الفعلية؛ لم تُشغَّل.
* **استيراد الأمثلة**: `import 'package:idrici_ai/methods/methods.dart';`
