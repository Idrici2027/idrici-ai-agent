# تقرير C26–C29 — إدريسي

## نطاق التغيير
انطلاقاً من C25، نُفذت المراحل بالترتيب، دون تنفيذ C30 أو المراحل اللاحقة، ودون تغيير الخوارزميات القائمة أو تشغيل اختبارات المشروع الشاملة.

### C26 — `android_app/lib/methods/method_skill_bridge.dart`
- نماذج `MethodSkill` و`MethodExperiment` و`MethodSkillLink`.
- يربط السجل الأصلي `MethodEntry` بمهارة وتجربة عبر المعرفات.
- يتحقق من تطابق المراجع ويرفض إرفاق نتيجة تنفيذ باقتراح لم ينفذ.
- يحتفظ بنتيجة `MethodEvaluationResult` من C25 ضمن التجربة ويصدر سجل JSON قابل للتتبع.

### C27 — `android_app/lib/methods/method_discovery.dart`
- يستكشف كتالوج الاقتراحات الحالي بواسطة `gapId`.
- يستبعد الأسماء الموجودة في الأساليب المدمجة/أسماء مكتبة المستخدم.
- يعيد اقتراحات موثقة فقط، ويصرح عند تغطية القدرة أو غياب مدخل في الكتالوج.
- لا ينشئ خوارزميات، ولا ينزل كوداً، ولا يثبت أو ينفذ اقتراحاً.

### C28 — `android_app/lib/neural/neural_architecture.dart`
- شبكة Dense متعددة الطبقات بأبعاد يحددها المستدعي.
- تهيئة Xavier للأوزان من الصفر باستخدام مولد محلي قابل لإعادة الإنتاج ببذرة.
- تمرير أمامي، وReLU للطبقات المخفية، وخطوة تدريب SGD واحدة بـMSE واشتقاق خلفي.
- لا توجد آلية لتحميل أوزان جاهزة أو checkpoint خارجي.

### C29 — `android_app/lib/neural/tokenizer.dart`
- Tokenizer Unicode متعدد اللغات يحافظ على حروف العربية واللاتينية والأرقام والترقيم.
- مفردات محلية قابلة للبناء من corpus صغير مع حدود تكرار وحجم.
- رموز PAD/UNK/BOS/EOS، وترميز وفك ترميز، ومعالجة الرمز غير المعروف والمعرفات غير الصالحة.
- لا يعتمد على tokenizer أو أوزان نموذج خارجي.

## الربط
- C26 يستعمل `MethodEntry` ونتائج `MethodEvaluationResult` من C25.
- C27 يستعمل `MethodDirectory` و`MethodEntry` وكتالوج `MethodSuggestion` الموجود.
- C28 يستورد C29 ويوفر `forwardText` لتمرير النص بعد ترميزه إلى الشبكة.
- أضيف تصدير C26 وC27 إلى `methods.dart` دون إزالة الصادرات السابقة.

## الاختبارات المحدودة المضافة
- `android_app/test/methods/method_skill_bridge_test.dart`
- `android_app/test/methods/method_discovery_test.dart`
- `android_app/test/neural/neural_architecture_test.dart`
- `android_app/test/neural/tokenizer_test.dart`

تغطي اختبارات الوحدات الربط الصحيح والخاطئ، عدم اختراع الاقتراحات، التهيئة الحتمية، أبعاد الشبكة، خطوة التدريب، النص العربي/اللاتيني، الرمز المجهول، وربط tokenizer بالشبكة.

## حالة التنفيذ والتحقق
- تحقق Python البنيوي من وجود الملفات الأربعة والاختبارات والروابط: يجرى ضمن `C29_tools/validate_c26_c29.py`.
- فحص ZIP النهائي بـ`ZipFile.testzip()` وعدد الملفات والبصمات: يجرى بعد بناء الحزمة.
- **Flutter/Dart tests: NOT RUN** لأن بيئة التسليم لا تحتوي على `dart` أو `flutter`. لذلك لا تُعرض اختبارات Dart على أنها ناجحة التنفيذ. يجب تشغيل الاختبارات الأربع على بيئة Flutter قبل اعتماد السلوك وقت التشغيل.
- لم تُشغّل اختبارات المشروع الشاملة.

## أوامر الاختبارات المحدودة
من `nasiyah_workspaces/c12-zip-reader/source/android_app`:

```bash
flutter test test/methods/method_skill_bridge_test.dart
flutter test test/methods/method_discovery_test.dart
flutter test test/neural/neural_architecture_test.dart
flutter test test/neural/tokenizer_test.dart
```

## الحدود
- الشبكة أساس عصبي صغير وليس نموذجاً لغوياً مدرباً أو منتجاً جاهزاً للاستدلال العام.
- مدخل الشبكة الحالي متجه رقمي ثابت الطول؛ `forwardText` يتطلب أن يساوي عدد الرموز `inputSize`.
- Tokenizer الحالي word/punctuation-level وليس BPE أو SentencePiece.
- لا توجد بيانات تدريب أو أوزان محفوظة في هذا الإصدار؛ جميع الأوزان تبدأ من التهيئة العشوائية المحددة بالبذرة.
