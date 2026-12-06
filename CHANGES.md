# سجل التغييرات

1. `android_app/lib/neural/idrisi/local_answer_engine.dart`
   - عدم إيقاف توليد الأسئلة العامة لمجرد غياب دليل مسترجع.
   - إضافة `LocalAnswerMode.neuralUnverified` مع توضيح أن الجواب غير متحقق.
   - حماية الأسئلة الشخصية والمتغيرة زمنياً من التخمين.
   - فحص صلة أولي للناتج العام غير المسند.

2. `android_app/lib/neural/idrisi/evidence_graph.dart`
   - تقوية شرط مطابقة سجل المحادثة ومنع الربط بكلمة مشتركة واحدة في الأسئلة متعددة المصطلحات.

3. `tools/idrisi_lm/train.py`
   - قص تقدم cosine scheduler عند نهاية الأفق لمنع إعادة ارتفاع معدل التعلم بعد 4000 خطوة.

4. `tools/idrisi_lm/idrisi/datagen.py`
   - إضافة أمثلة معرفة عامة للتدريب المستقبلي.

5. `android_app/test/idrisi/local_answer_engine_test.dart`
   - إضافة اختبارات لعدم ربط السياق بكلمة واحدة، وللمسار العام غير المسند، ولمنع قبول جواب غير ذي صلة.

6. `tools/idrisi_lm/tests/test_packaged_model_smoke.py`
   - إضافة smoke test للأوزان الفعلية ومسار `fact` دون أدلة.

7. `FIX_REPORT.md`, `TEST_RESULTS.md`, `CHANGES.md`
   - توثيق الأسباب والإصلاحات والاختبارات والقيود.
