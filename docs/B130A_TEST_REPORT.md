# B130A — تقرير اختبارات تكامل العقل (تشغيل فعلي)

**لم يُعدَّل أي كود إنتاجي.** أُضيف ملف اختبار واحد وسجلات تشغيل وتوثيق. العيوب أدناه **مرصودة لا معالَجة** وتُعالج في B130.

## البيئة (حقيقية)
Python 3.12.3؛ SQLite حقيقي؛ **لا** pytest ولا fastapi ولا Dart/Flutter ولا شبكة. لم تُشغَّل GitHub Actions.

## الأمر
`cd backend && python3 -m unittest tests.test_brain_integration_b130a -v`
الملف: `backend/tests/test_brain_integration_b130a.py` (unittest فوق `MemoryStore` و`learning.learn_from_turn` الحقيقيين؛ بلا محرك مكرر).

## النتيجة: 29 اختباراً شُغّلت — 22 نجحت، 7 فشلت (عيوب حقيقية)
| البند | اختبارات | نجح | فشل |
|---|---|---|---|
| 1 نسخ احتياطي/استعادة | 5 | 5 | 0 |
| 2 المحذوف لا يعود | 6 | 5 | 1 |
| 3 و4 تعطيل/إعادة تفعيل (الخادم) | 4 | 1* | 3 |
| 5 هوية/إصدارات/علاقات | 6 | 3 | 3 |
| 7 تعلم واسترجاع مع المحادثة | 8 | 8 | 0 |

\* النجاح الواحد (`brain_index_reports_state...`) يوثّق أن الفهرس يُرجع `active` دائماً؛ لا يثبت دعم التعطيل.

تشغيل كل اختبارات الخادم القابلة للتحميل: **1033 اختباراً، 7 فشل (كلها من الملف الجديد)، 0 خطأ، 4 متخطّاة**. لم يُحمَّل: `test_api`, `test_backup_api`, `test_memory`, `test_memory_api`, `test_model_provider` (تحتاج pytest/fastapi). لم أُطابق العدد مع رقم 1009 في B129A.

## سجل العيوب (لـB130)
| # | العيب | الدليل (اختبار فاشل) |
|---|---|---|
| F-1 | **لا دعم للتعطيل/التفعيل على الخادم:** لا نقطة `PATCH /<مجموعة>/<id>/state` في `main.py` (مسارات PATCH الموجودة: `/conversations/{id}` و`/providers/{name}`)، ولا عمود حالة في `memories/experiences/skills`، ولا واجهة في `MemoryStore`. الهاتف (`chat_api_state_sender.dart`) يرسل لهذه النقطة. الاسترجاع لا يستطيع استبعاد معطَّل. فهرس `brain_index` يثبّت `status: active`. | `test_server_exposes_state_route_for_brain_items`، `test_store_can_persist_item_state`، `test_tables_have_state_column` |
| F-2 | **`import_data` يتجاهل علامات الحذف المحمولة في الحمولة** (`brain_index.tombstones`)؛ لا يفحص إلا علامات قاعدته المحلية. خادم جديد يستعيد نسخة قديمة يُعيد المحذوف نهائياً. | `test_fresh_server_honours_tombstones_carried_in_backup_payload` |
| F-3 | **إعادة ترقيم المعرّفات عند الاستعادة:** `import_data` ينشئ صفوفاً جديدة (`add`/`add_skill`) فيتغيّر `id` (اختُبر للذكريات والمهارات: 2→1). هذا يخالف «بلا إعادة ترقيم» في B129A، ويكسر ربط `server:<id>` والمنع بالمعرّف الأصلي. التجارب لم تُختبر بمفردها لكنها تمر بالمسار نفسه. | `test_original_ids_preserved_across_restore`، `test_skill_id_preserved_across_restore` |
| F-4 | **إصدارات المهارة لا تُستعاد:** مهارة بإصدارين تصير بإصدار واحد بعد الاستعادة. | `test_skill_versions_preserved_across_restore` |

**نجح فعلاً (لا ادّعاء أوسع منه):** دورة نسخ/استعادة كاملة للمحتوى والمحادثات (5)؛ استعادة متكررة بلا تكرار؛ لا كتابة فوق محادثة موجودة؛ الأسرار لا تُستعاد؛ نسخة قديمة على الخادم نفسه تتخطى المحذوف (بالمعرّف والهوية المشتركة) 3/3 مع إسقاط مشتقات المهارة؛ علامة الحذف تظهر في النسخة التالية؛ التعلم ثم الاسترجاع في محادثة جديدة (`learn_from_turn` الحقيقي)، وإيقاف التعلم يمنع الاكتساب لا الاسترجاع، والأسرار لا تُتعلَّم، والمحذوف لا يُسترجع، والتغذية الراجعة تُرفض بعد الحذف، والاسترجاع يعمل بعد الاستعادة، وعزل المالك.

## البند 6: `RestoreStagingWorkflow` و`MigrationRestoreWorkflow` — **لم يُنفَّذا**
كلاهما Dart ولا SDK. **لا نجاح مُدَّعى.** ما شُغّل فعلاً فحوص Python المنسوخة منطقياً (SQLite حقيقي، لا ترجمة Dart)، وكلها بلا فشل:

`check_direct_staging_deletion` 89، `check_brain_restore_foundation` 101 (تشمل «كله أو لا شيء: فشل في المنتصف يتراجع»)، `check_staging_workflow` 143، `check_restore_transaction` 161، `check_restore_preflight_snapshot` 182، `check_deletion_foundation` 62، `check_brain_backup_foundation` 64، `check_brain_identity` 42، `check_brain_disable` 92، `check_conversation_retrieval` 46، `check_conversation_learning` 38؛ و`check_dart_static` 172 ملفاً 0 مشكلة (ساكن، ليس ترجمة). السجلات: `docs/b130a_logs/`.

`run_all_brain_checks.py`: 4146 ناجحاً، 3 أدوات فاشلة **مطابقة لـB129D**: `check_backup_engine` (5: …`File.copy`، `sqlite3.open` للقراءة فقط، «no restore/rollback/migration code in lib/backup»، «only two delete call sites»)، `check_activation_journal` (1)، `check_activation_journal_store` (3). فحوص نصية قديمة تعارض ما أُضيف لاحقاً؛ لم تُمسّ.

## غير مُنفَّذ (يتطلب بيئة غير متاحة)
- اختبارات Dart كلها، بما فيها `backup_direct_staging_deletion_test.dart` (14) و`backup_brain_restore_test.dart` (11) و`brain_state_coordinator_test.dart` و`brain_deletion_foundation_test.dart`: لم تُترجم ولم تُشغَّل. تعطيل/تفعيل الهاتف، وتطبيق علامات الحذف والتراجع في المسارين، وتعلّم الهاتف/استرجاعه: **غير مُتحقَّق**.
- نقاط الخادم (`/backup`, `/restore`, `/chat`, DELETE): لم تُشغَّل (لا fastapi)؛ اختُبرت الطبقة تحتها (`MemoryStore`) فقط.
- التكامل الحي هاتف↔خادم (مزامنة المعلّق، `/state`): لم يُختبر.
- لم تُشغَّل أي GitHub Action.

## للتشغيل على جهازك
`cd android_app && flutter pub get && flutter analyze && flutter test test/backup test/brain` و`cd backend && pytest`.
