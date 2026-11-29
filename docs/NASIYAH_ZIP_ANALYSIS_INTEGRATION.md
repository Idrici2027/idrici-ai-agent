# ربط استيراد ZIP المحلي بتحليل الناصية — تقرير التكامل

## النطاق
- نقطة البداية: `b1.zip` (المشروع `idrici-ai-agent-main/`)، وقد فُتح وفُحصت قائمته قبل الفك.
- المطلوب: **توصيل وتكامل فقط**. لا محركات موازية، ولا تكرار لوظائف موجودة، ولا أي تعديل على المشروع المستورد.
- وحدات الناصية فُحصت بالقدر اللازم فقط (واجهاتها العامة وما يلزم للربط)، لا كامل C7–C54.

## ما وُجد قبل التعديل
| الجزء | الوحدة الموجودة | الحالة |
|---|---|---|
| اختيار ZIP والتحقق والاستخراج الآمن ونسخة العمل المعزولة | `manual_zip_loader.dart` + `release_zip_reader.dart` + `nasiyah_workspace.dart` (C11/C12) | موصولة بزر «حمّل كودي السابق»، لكنها **تنتهي عند إنشاء نسخة العمل** |
| الجرد (الموجود/الناقص/نقاط الضعف) | `nasiyah_inventory.dart` (C9) | موجودة، غير موصولة بالاستيراد |
| الخطة | `nasiyah_plan.dart` (C10) | موجودة، غير موصولة |
| التجارب والدروس | `nasiyah_attempt_analysis.dart` (C18)، `nasiyah_lessons.dart` (C19)، `nasiyah_lesson_advisor.dart` (C19-B) | موجودة، غير موصولة |
| النواقص | `nasiyah_capability_gap_detector.dart` (C20) | موجودة، غير موصولة |
| الأساليب | `nasiyah_method_suggester.dart` (C21) عبر `MethodDirectory.suggest` | موجودة، غير موصولة |

## ما أُضيف
`android_app/lib/nasiyah/nasiyah_import_analysis.dart` — `NasiyahImportAnalyzer.analyze(workspaceId)`:

1. `NasiyahWorkspaceManager.inspect` — نسخة العمل سليمة؟ (غير ذلك: توقف بلا تحليل)
2. تحديد مجلد التطبيق (`pubspec.yaml` في الجذر أو داخل `android_app/`، بالعلامتين نفسيهما اللتين يقبلهما المحمّل).
3. `NasiyahInventory.scan` (C9) بمواصفات `inventory_spec.json` **الموجودة داخل المشروع المستورد**.
4. `NasiyahPlanner.build` (C10) بـ`plan_catalog.json` الموجود داخل المشروع المستورد.
5. `NasiyahAttemptAnalyzer.analyzeAll` + `NasiyahLessonMiner.load` — تجارب ودروس هذا الجهاز (قراءة فقط).
6. `NasiyahCapabilityGapDetector.detect` (C20).
7. `MethodDirectory.suggest` (C21) — استشارية.
8. `NasiyahLessonAdvisor.reviewPlan` (C19-B) — لا تغيّر الخطة.
9. `inspect` ثانية: تثبت أن نسخة العمل لم تتغير (`workspaceUnchanged`).

الربط: `NasiyahManualZipLoader` يقبل `analyzer` اختيارياً (الافتراضي null فلا تتغير اختباراته)، و`NasiyahSunButton` يبني المحمّل مع المحلل ويستقبل `methodDirectory`، و`home_screen.dart` يمرر `MethodDirectory(library: _methodLibrary)`. الملخص العربي يظهر في نافذة النتيجة (قابلة للتمرير).

## ضمانات التصميم
- قراءة فقط: لا كتابة/حذف/نسخ/تسمية، لا شبكة، لا عمليات نظام، لا تنفيذ كود من المشروع المستورد (يتحقق منها فحص بنيوي على نص الوحدة).
- لا تُنشأ محاولة في سجل المحاولات ولا تُحدَّث لقطة الدروس (لا `begin/finish/refresh/save`).
- المحلل يعمل على **نسخة العمل** لا على المجلد المرحلي (الذي يحذفه المحمّل دائماً)، وفشله لا يلغي نسخة العمل.
- لا اختراع: غياب `inventory_spec.json` أو `plan_catalog.json` يُصرَّح به وتُترك الخطوات المعتمدة عليه بلا نتيجة.
- لم يُنشأ أي كلاس بمسمى محرك جديد؛ الكلاسان الجديدان (`NasiyahImportAnalyzer`, `NasiyahImportAnalysis`) تنسيق ونتيجة فقط.

## الملفات
- جديدة: `android_app/lib/nasiyah/nasiyah_import_analysis.dart`، `android_app/test/nasiyah/nasiyah_import_analysis_test.dart`، `tools/check_nasiyah_zip_analysis.py`، هذا التقرير.
- معدّلة: `manual_zip_loader.dart`، `nasiyah_menu.dart`، `home_screen.dart`، (توثيق) `CHANGES.md`، `IDRICI_PROGRESS.md`، (تسجيل الفحص) `tools/run_all_brain_checks.py`.
- لم يُحذف أي ملف.

## ما نُفِّذ فعلاً
- `tools/check_nasiyah_zip_analysis.py --baseline b1.zip`: 78 ناجحاً، 0 فاشل (وجود الاستيرادات والطرق المستدعاة، غياب العمليات الممنوعة، الربط، توازن الأقواس، وعدم تغيّر ملفات غير متوقعة مقارنةً بالأرشيف الأصلي).
- `tools/run_all_brain_checks.py`: 4772 ناجحاً قبل إضافة الفحص الجديد وبعده (+76 للفحص الجديد). **9 أدوات تفشل بالصورة نفسها على `b1.zip` الأصلي دون أي تعديل** (`check_saf_dart`, `check_backup_engine`, `check_backup_staging`, `check_activation_journal`, `check_activation_journal_store`, `check_conversation_learning`, `check_local_conversation_c5`, `check_deferred_learning_c5a`, `check_conversation_retrieval`)؛ فهي سابقة للتعديل وليست من هذا العمل ولم أعالجها.
- معاينة بايثون (المرآة الموجودة لـC9/C10) على هذا المشروع: 13 قدرة موجودة، 3 ناقصة/غير مكتملة، 7 نقاط ضعف، خطة من 9 خطوات و1 بلا مدخل في الكتالوج (`sun-ui`).

## ما لم يُنفَّذ (غير مُتحقَّق منه)
- **لا Dart ولا Flutter في البيئة**: الكود الجديد لم يُجمَّع، والاختبارات الستة الجديدة لم تُشغَّل، فلا يُعدّ أي منها ناجحاً.
- لم يُشغَّل المحمّل مع منتقي SAF حقيقي ولا على هاتف؛ كلفة الزمن والذاكرة (تجزئة الشجرة مرتين وقراءة ملفات الجرد) غير مقاسة.

## ملاحظة للمراجعة (خارج نطاق هذه المرحلة)
مواصفات الجرد `inventory_spec.json` ما زالت تصف مسار تنزيل GitHub الذي استُبدل بالاختيار اليدوي؛ لذلك يعرض تحليل هذا المشروع نفسه نواقص تخص ذلك المسار (`release-publishing`, `update-action`, `sg-cancel`, `sg-github-errors`, `sg-stream-timeout`, `sg-temp-dir`, `sg-free-space`…) و`sun-ui` جزئياً. لم تُعدَّل المواصفات لأن هذه المرحلة توصيل فقط؛ تحديثها قرار منفصل.
