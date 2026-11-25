# C30–C40 — تقرير التنفيذ والتسليم

## النطاق
تم تنفيذ المراحل C30 إلى C40 بالترتيب انطلاقاً من `C29(1).zip`. حُفظت بنية الأرشيف والملفات السابقة، ولم تُنفّذ C41 أو أي مرحلة لاحقة. لم تُعدّل واجهة الاتصال الحالية بـGroq أو Render ولم يُستبدل مسارها.

## الملفات المضافة
داخل `android_app/lib/neural/`:
- `embeddings.dart` — جدول تمثيلات رموز قابل للتحديث يدوياً، مع تهيئة محلية حتمية وتصدير/استيراد الأوزان.
- `neural_layers.dart` — Dense وSequential، مع تدريب softmax محدود للطبقة الخطية النهائية.
- `attention.dart` — Self-attention أحادي الرأس scaled dot-product على تسلسلات قصيرة.
- `text_generator.dart` — توليد greedy محدود، يجمع Tokenizer C29 وEmbeddings وAttention والطبقة النهائية، ويدعم رأس C28 الاختياري.
- `language_runtime.dart` — واجهة محلية موحدة للاستجابة؛ لا تبديل صامت إلى خادم.
- `brain_context_adapter.dart` — قراءة اختيارية للذاكرة والتجارب والمهارات عبر القرّاء الحاليين.
- `knowledge_adapter.dart` — قراءة المعرفة أو البحث فيها عبر KnowledgeReader وBrainSearchService الحاليين.

داخل `android_app/lib/training/`:
- `training_data.dart` — تنظيف نصوص صغيرة وبناء أمثلة next-token محدودة.
- `training_engine.dart` — تدريب إشرافي محدود لطبقة الإخراج/رأس C28.
- `model_weights.dart` — checkpoints JSON بإصدار وبصمة SHA-256 وحفظ/استرجاع TextGenerator.
- `model_evaluator.dart` — loss وtop-1 accuracy على عينات يقدمها المستدعي، مع بوابة مقارنة محافظة.

## الملفات المعدلة
- `android_app/lib/neural/neural_architecture.dart` (C28): إضافة `exportState` و`importState` لربط أوزان C28 بنظام checkpoint C36.
- لا تغييرات على ملفات خارج نطاق neural/training، باستثناء اختبار الوحدة والتقرير.

## الربط الفعلي
- C29 Tokenizer → C30 Embeddings → C32 Attention → C33 TextGenerator.
- C31 Dense/Sequential مستخدمة كرأس إخراج افتراضي، ويمكن استخدام C28 NeuralArchitecture كرأس بديل.
- C34 يبني أمثلة الرموز، وC35 يدرب رأس الإخراج عبر C33.
- C36 يحفظ ويستعيد الحالة مع التحقق من إصدار الملف وبصمة SHA-256 وتوافق المفردات والأبعاد.
- C37 يقيّم مجموعة عينات منفصلة ولا يعدّل الأوزان.
- C38 يقدم واجهة الاستدلال المحلية.
- C39 يقرأ من Brain readers الحالية فقط عند موافقة صريحة في الاستدعاء، ويمكن تعطيله عبر `brainEnabled: false`، ويستبعد العناصر المعطلة.
- C40 يستخدم KnowledgeReader الحالي، ويستطيع استخدام BrainSearchService للبحث المحلي؛ لا ينشئ فهرساً أو قاعدة بيانات موازية.

## ما اكتمل فعلياً وما لم يكتمل
- هذه بنية أولية قابلة للتشغيل والتوسعة وليست نموذجاً لغوياً مدرّباً.
- جميع الأوزان تبدأ محلياً من الصفر؛ لا توجد أوزان Qwen/Llama أو checkpoints مرفقة.
- تدريب C35 الحالي يحدّث طبقة الإخراج فقط (أو رأس C28). Embeddings وAttention ثابتان أثناء هذه الخطوة؛ رغم أن C30 يوفر تحديثاً مباشراً للـembeddings، لم تُنفّذ له backpropagation متكاملة عبر attention.
- Attention الحالي أحادي الرأس، بلا positional encoding أو causal mask أو multi-head projections.
- التوليد greedy فقط وبحد أقصى 128 رمزاً؛ لا يُدّعى مستوى لغوي أو دقة محادثة.
- لا توجد بيانات تدريب فعلية مرفقة أو تدريب فعلي على corpus خاص بإدريسي في هذا التسليم. يجب تجهيز corpus مرخّص ومراجعته، ثم تقسيمه إلى تدريب/تحقق/اختبار وتشغيل التدريب والتقييم قبل اعتماد الأوزان.
- حفظ الأوزان محلياً عبر مسار يحدده التطبيق؛ لا توجد مزامنة أو إرسال للذاكرة إلى خادم.
- C38 واجهة runtime مستقلة ولم تُحوّل اتصال Groq/Render القائم إلى المحلي.

## الاختبارات
أضيف اختبار مركّز واحد: `android_app/test/neural_training/c30_c40_pipeline_test.dart`، ويغطي:
1. مسار Tokenizer → Embeddings → Attention → Generator.
2. إعداد بيانات صغيرة وتدريب/تقييم أولي مع فحص القيم المحدودة.
3. ربط رأس C28 بمسار التدريب.
4. حفظ checkpoint والتحقق من كشف العبث بالبصمة.

**نتيجة التشغيل:** لم تُشغّل اختبارات Dart/Flutter لأن `dart` و`flutter` غير متاحين في بيئة البناء. لذلك لا تُسجّل اختبارات Dart على أنها PASS. أُجريت بدلاً منها فحوصات بنيوية آلية للملفات والاستيرادات والربط والأرشيف؛ نتائجها في `C40_VALIDATION.json`. لم تُشغّل اختبارات المشروع الشاملة.

## أوامر الاختبار على بيئة Flutter
من مجلد `android_app`:
```bash
flutter test test/neural_training/c30_c40_pipeline_test.dart
```

## التوافق والقيود
اعتمدت الوحدات على Dart core و`crypto` الموجود أصلاً في `pubspec.yaml`، دون إضافة اعتماد ثقيل أو تحميل نموذج جاهز. لا يمكن إثبات أداء Android 8.1 أو استهلاك RAM/CPU أو جودة التوليد قبل تشغيلها على الجهاز المستهدف ببيانات فعلية.
