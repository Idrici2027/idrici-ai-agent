# B130 — تقرير إصلاح إخفاقات التكامل (تشغيل فعلي)

الإدخال: `B130A.zip`. الإصلاح على الخادم فقط (Python). لم يُحذف ولم يُعدَّل اختبار من B130A.

## البيئة (حقيقية)
Python 3.12.3؛ SQLite حقيقي؛ **لا** pytest ولا fastapi ولا Dart/Flutter ولا شبكة. لم تُشغَّل GitHub Actions.

## النتائج
| التشغيل | قبل (B130A) | بعد (B130) |
|---|---|---|
| `python3 -m unittest tests.test_brain_integration_b130a` | 29 شُغّلت: 22 نجحت، 7 فشلت | **29/29 ناجحاً** |
| `python3 -m unittest tests.test_brain_integration_b130` (جديد) | — | **24/24 ناجحاً** |
| كل اختبارات الخادم القابلة للتحميل (`unittest discover`) | 1033 اختباراً، 7 فشل | **1057 اختباراً، 0 فشل**، 4 متخطّاة |
| `tools/run_all_brain_checks.py` | 4146 ناجحاً، 3 أدوات فاشلة | **4147 ناجحاً**، الأدوات الفاشلة الثلاث نفسها |

- ملاحظة: `discover` يعرض 5 أخطاء تحميل (`test_api` و`test_backup_api` و`test_memory` و`test_memory_api` و`test_model_provider`) لغياب pytest/fastapi؛ هي ملفات لم تُشغَّل لا اختبارات فاشلة، وكانت كذلك قبل B130.
- `test_memory.py` شُغّل عبر محاكي مؤقت لـ`pytest.raises/parametrize/tmp_path` (خارج التسليم): 10/10. ليس بديلاً عن pytest الحقيقي.
- الأدوات الفاشلة الثلاث المطابقة لـB129D/B130A: `check_backup_engine` (5)، `check_activation_journal` (1)، `check_activation_journal_store` (3): فحوص نصية قديمة تعارض ما أُضيف لاحقاً، لم تُمسّ.
- ثلاثة فحوص نصية أخرى فشلت بعد التغيير لأنها كانت تُرمِّز الوضع المعيب (لا حالة على الخادم، ثلاثة نداءات `record`، صيغة حرفية لمفتاح `skills`) فحُدّثت مع إبقاء نيّتها؛ التفاصيل في `CHANGES.md`.

## ما أُصلح
| العيب | الإصلاح | الاختبارات التي تثبته |
|---|---|---|
| F-1 لا تعطيل/تفعيل على الخادم | أعمدة `state/state_at`، `set_item_state`، ثلاث نقاط `PATCH .../state`، استبعاد المعطَّل من الاسترجاع والترشيح، حالة فعلية في الفهرس، بصمة السياق | `test_server_exposes_state_route_for_brain_items`، `test_store_can_persist_item_state`، `test_tables_have_state_column` + فئة `T1_ItemState` (11) |
| F-2 علامات الحذف المحمولة تُتجاهل | `_import_tombstones` قبل أي عنصر | `test_fresh_server_honours_tombstones_carried_in_backup_payload` + فئة `T2_CarriedTombstones` (5) |
| F-3 إعادة ترقيم المعرّفات | `item_id` أصلي للذكريات والتجارب والمهارات، و`id_remapped` عند التصادم | `test_original_ids_preserved_across_restore`، `test_skill_id_preserved_across_restore` + `T3_RestoreIdentity` |
| F-4 إصدارات المهارة لا تُستعاد | `/backup` يحمل نصوص الإصدارات، والاستعادة تعيدها بأرقامها | `test_skill_versions_preserved_across_restore` + `T3_RestoreIdentity` |

## ما لم يُتحقَّق منه (يتطلب بيئة غير متاحة)
- نقاط FastAPI (`PATCH .../state` و`/backup` و`/restore`): لم تُشغَّل؛ اختُبرت الطبقة تحتها وفُحص المصدر وصيغته (`py_compile`).
- كل Dart (المنسّق، مسارا الاستعادة والتراجع)، والتكامل الحي هاتف↔خادم، وGitHub Actions.
- الحدود المعلنة (التشغيل الصريح للمهارة المعطَّلة، علاقات `procedure_sources`، تصادم المعرّفات، حجم النسخة): `CHANGES.md` قسم B130.

## للتشغيل على جهازك
`cd backend && pytest` و`cd android_app && flutter pub get && flutter analyze && flutter test test/backup test/brain`.
