# تقرير المهمة S01 — محرك التعرف الذكي على الأساليب

الإدخال: `g3.zip` — التسليم: `S01.zip` (المشروع كاملاً بنفس البنية، لم يُحذف أي ملف).

## 1) ما الذي تغيّر فعلياً
**قبل**: `research_method` كان يبحث بالاسم الحرفي في 3 مزودين، ويرفض أي مصدر لا يحتوي عنوانه/مقتطفه الاسم نفسه، ثم يبني الحزمة إن وُجد مصدر؛ والخادم عديم الحالة والتطبيق لا يحفظ شيئاً عن «كيف تم التعرف»؛ وفشل البحث يُعاد بالطريقة نفسها.

**بعد** (كله داخل `method_library.py` وتكاملاته المباشرة):
- **ملف الاسم** `NameProfile`: الأصلي، الأكاديمي، الاختصارات، المرادفات، العربي/الإنجليزي، صيغ الكتابة (فواصل/دمج/CamelCase/«ال»/كلمات عامة)، أخطاء إملائية بسيطة (مسافة Damerau-Levenshtein على الكتالوج + اقتراح ويكيبيديا نفسها)، ومؤلفون محتملون. الترجمة العربية↔الإنجليزية **تُسترد** من روابط اللغات في ويكيبيديا لا تُخمَّن.
- **كتالوج مرجعي** `backend/app/agent/method_catalog.py` (40 إدخالاً): فرضيات بحث فقط، لا يُحتسب مصدراً ولا دليلاً. غياب الأسلوب عنه لا يمنع التعرف.
- **بحث متعدد الاستراتيجيات** بسبع استراتيجيات تتبدّل تلقائياً عند ضعف النتائج، ومزودون جدد (OpenAlex، ويكيبيديا العربية، اقتراح/روابط اللغات) واختيار المزودين بحسب المجال.
- **تقييم المصادر بالمحتوى**: صيغ الاسم كلها تُفحص في العنوان والمقدمة وكثافة الذكر؛ تمييز `explains`/`mentions`/`unrelated`؛ كشف المكررات (رابط موحّد، DOI، عنوان، تشابه نص)؛ ويكيبيديا بكل لغاتها عائلة واحدة في حساب الاستقلال؛ رفض أي مصدر برابط لا يخص مزوده أو بلا تاريخ جلب (لا اختلاق).
- **الالتباس**: كتالوج (LDA، ICA ⇒ سؤال؛ CNN ⇒ معنى طاغٍ يُعتمد مع تسجيل البدائل) + أدلة (توسيعات الاختصار «Words (ABC)» المختلفة في المصادر) ⇒ `needs_clarification` بمرشحين، وبعد الجواب تُستبعد مصادر المعنى الآخر.
- **بوابة الجودة** مرحلتان: (أ) ارتباط بالاسم ≥0.6، مصدر شارح، موثوقية، عدم التباس؛ (ب) بعد الحزمة: اكتمال الأقسام الإلزامية + ثقة ≥0.55. الحزمة تُبنى من المصادر **الشارحة** فقط، وتُسقط الأقسام الطويلة المنفصلة معجمياً عن مصادرها المستشهد بها (استدلال لا يثبت الصحة).
- **سجل التعرف** `recognition` (الاسم المعتمد، الصيغ مع علم التأكيد، المجال، المؤلفون المؤكدون فقط، المصادر الموثوقة، الاستعلامات الرابحة، الثقة، الفحوص، بصمة) يخزنه التطبيق في `idrici_methods.json` (الآلية الموجودة) ويعيد إرساله. سجل صالح + حزمة محلية ⇒ `cached` بلا أي بحث أو نداء للنموذج؛ التحديث يعيد الاستعلامات الرابحة فقط. سجل تالف/معدّل/بمصدر مختلق لا يُوثق به.
- **ذاكرة الفشل**: أسباب الفشل والاستراتيجيات والاستعلامات تُخزَّن في `recognitionFailures` وتُرسل كـ `history`؛ لا يُكرَّر استعلام دائم الفشل خلال 7 أيام إلا لمبرر (فشل عابر 429/5xx/انقطاع، أو توضيح جديد، أو انتهاء المدة)؛ وإن استُنفدت كل الطرق ⇒ `strategies_exhausted` بلا أي نداء شبكة.
- **حدود**: ≤6 استراتيجيات، ≤18 نداء، ≤8 للاستراتيجية، مهلة بحث 40ث ومهلة نموذج 40ث (عميل التطبيق 90ث)، نداءا نموذج كحد أقصى، توقف مبكر عند انقطاع كامل، ولا حلقات.
- **التطبيق (Dart)**: حقول `recognition`/`recognitionFailures`/`pendingClarification` (متوافقة مع السجلات القديمة)، `foldKey` مطابق للخادم، منع تكرار السجل عند إدخال صيغة بديلة، تمرير `known/history/clarification/havePack/refresh`، معالجة `cached` و`needs_clarification`، `clarify()`، زر «حدّد المقصود»، عرض «الاسم المعتمد»، وإضافة الأسماء البديلة لنص تعريف المعرفة المخزنة كي يجدها بحث الذاكرة.

## 2) الملفات المعدّلة والمضافة
معدّلة: `backend/app/agent/method_library.py` · `backend/main.py` (حقول طلب `/methods/research` فقط) · `backend/tests/test_method_library_api.py` (+اختبار) · `android_app/lib/brain/method_library.dart` · `android_app/lib/method_library_screen.dart` · `android_app/lib/chat_api.dart` · `android_app/test/brain/method_library_test.dart` و`android_app/test/methods/method_directory_test.dart` (توقيع `research` في المزيّفات فقط) · `tools/check_method_library.py` · `docs/METHOD_LIBRARY.md` (إضافة قسم).
مضافة: `backend/app/agent/method_catalog.py` · `backend/tests/test_method_recognition.py` · `android_app/test/brain/method_recognition_test.dart` · `docs/S01_name_fold_vectors.json` · `S01_REPORT.md`.
لم يُحذف أو يُستبدل أي ملف/معرفة/سجل. لم يُمس GitHub ولا نشر.

## 3) كيف يعمل التعرف
`research_method(name, known, history, clarification, have_pack, refresh)` ←
1. سجل `known` صالح ومطابق + حزمة محلية + بلا `refresh` ⇒ `cached` (0 نداء).
2. بناء ملف الاسم؛ التباس كتالوجي ⇒ `needs_clarification` قبل أي بحث.
3. (سجل معروف) مسار مختصر بالاستعلامات الرابحة؛ وإلا بحث بالاستراتيجيات بالترتيب (العربي غير المعروف يبدأ بـ `translation`) مع تجاوز الاستعلامات المُنفَقة بحسب `history`.
4. بعد كل استراتيجية: تقييم المحتوى ثم كشف التباس الأدلة ثم بوابة (أ)؛ عند النجاح يتوقف.
5. بناء الحزمة من المصادر الشارحة ← تحقق الاستشهادات والتأصيل ← بوابة (ب) ← `ready` (مصدران مستقلان) أو `learned` (واحد) وإلا `failed` بسببه (`no_sources`, `weak_sources`, `unverifiable`, `low_confidence`, `strategies_exhausted`, `time_budget`) مع `failure` للتخزين.
انقطاع كامل ⇒ `OfflineError` (503) لا يُعدّ فشل بحث.

## 4) الاختبارات المنفّذة ونتائجها
نُفّذت عبر `python3 tools/check_method_library.py` (مشغّل بسيط بديل عن pytest): **34 فحصاً PASS، 0 FAIL**، منها منطق الخادم: 26 اختباراً قديماً (سليمة، لم يُعدَّل أي منها) + **28 اختباراً جديداً** في `test_method_recognition.py` بشبكة مُحاكاة بصيغ واجهات حقيقية ومزوّد نموذج مبرمج:

| المطلوب | الاختبار |
|---|---|
| اسم أكاديمي كامل | `test_full_academic_name` |
| اسم مختصر | `test_short_name_abbreviation` |
| عربي باسم إنجليزي مختلف | `test_arabic_name_with_different_english_name` و`test_arabic_unknown_name_uses_wikipedia_langlinks` |
| خطأ إملائي بسيط | `test_simple_typo` و`test_typo_not_in_catalog_uses_wikipedia_suggestion` |
| أسماء متعددة | `test_multiple_names_stored_and_authors_only_if_confirmed` |
| أسلوبان متشابهان الاسم | `test_two_similar_names_ask_user_without_searching`، `test_clarification_resolves_and_excludes_other_meaning`، `test_evidence_based_ambiguity_for_unknown_abbreviation`، `test_dominant_meaning_is_assumed_and_alternatives_recorded` |
| بلا مصادر موثوقة | `test_no_reliable_sources_fails_without_pack_or_model` |
| فشل ثم نجاح باستراتيجية بديلة | `test_first_strategy_fails_then_alternative_succeeds` |
| إعادة إدخال أسلوب معروف / عدم إعادة البحث | `test_reentering_known_method_does_not_search_again` (0 نداء شبكة و0 نداء نموذج بالاسم وصيغه) و`test_refresh_uses_only_winning_queries` |
| سجل تالف/مختلق/قديم | `test_stale_or_tampered_known_record_is_not_trusted` |
| مصادر ضعيفة أو مختلقة | `test_fabricated_or_weak_sources_rejected`، `test_explaining_vs_incidental_mention_and_duplicates` |
| لا حزمة عند فشل التحقق | `test_invented_citations_and_ungrounded_sections_never_build_pack` |
| ذاكرة الفشل والحدود | `test_failure_memory_prevents_identical_retry`، `test_old_failures_and_new_clarification_justify_retry`، `test_transient_failures_are_retried`، `test_offline_is_not_a_failure`، `test_search_is_bounded` |
| النموذج فرضية فقط | `test_model_expansion_is_hypothesis_only` |
| قبول مصدر جيد بعنوان مختلف | `test_good_source_with_different_title_is_accepted` |

## 5) ما لم يمكن تنفيذه (ولا أدّعي نجاحه)
- **الشبكة الحقيقية**: لم يُجرَّب أي طلب فعلي لويكيبيديا/arXiv/OpenAlex/Crossref (الشبكة معطّلة هنا). صيغ استعلامات OpenAlex وروابط اللغات واقتراح الإملاء مبنية على معرفتي بالواجهات ومحاكاتها، وقد تحتاج تعديلاً عند أول تجربة حية.
- **اختبارات نقاط النهاية** (`test_method_library_api.py` وفيها الاختبار الجديد): لم تُنفَّذ، لا `fastapi` ولا `pytest`؛ تحققت من صحة الصياغة فقط.
- **كل Dart/Flutter**: لا SDK؛ لم يُجمَّع ولم يُحلَّل (`flutter analyze`) ولم تُشغَّل `method_recognition_test.dart` ولا الشاشة. فُحص توازن الأقواس فقط. تعديل توقيع `MethodRemote.research` أُجري على المزيّفين الموجودين، لكن أي تنفيذ آخر خارج المشروع يحتاج ملاءمته.
- **نموذج حقيقي**: توسيع الأسماء بالنموذج والحزمة جُرّبا بمزوّد مبرمج فقط.
- شغّل: `cd backend && pytest` و`cd android_app && flutter analyze && flutter test`.

## 6) النقائص المتبقية
- المصادر «الرسمية/المقالات التقنية/الوثائق» (مثل وثائق scikit-learn) غير موصولة: لا واجهة بحث عامة بلا مفتاح؛ التنوع الحالي: موسوعة + preprints + أوراق + مراجع. ويكيبيديا بكل لغاتها تُعدّ مصدراً مستقلاً واحداً، فالأسلوب الذي لا يوجد إلا فيها يبقى `learned`.
- تقييم «الشرح مقابل الذكر العرضي» وتأصيل الأقسام استدلالات معجمية (كلمات وعناوين)، لا فهم دلالي؛ قد تُقبل ورقة تطبيقية عنوانها يشبه الأسلوب، وقد تُرفض مصادر بمصطلحات مختلفة جداً.
- كشف الالتباس بالأدلة مقصور على الاختصارات (≤6 رموز) وبصيغة «Words (ABBR)»؛ الالتباس بين أسماء كاملة متشابهة غير مغطى خارج الكتالوج.
- الكتالوج صغير (قابل للتوسيع بإضافة إدخال دون تعديل المحرك)؛ الأسماء العربية فيه شائعة لا مرجعية.
- أسماء المؤلفين تُخزَّن فقط إن ظهر اسم عائلتهم في مصدر موثَّق؛ لا اكتشاف مؤلفين من الصفر خارج الكتالوج/النموذج.
- فترات 7/90 يوماً وأوزان الثقة (0.35/0.25/0.15/0.15/0.10) وثقة المزودين تقديرات ثابتة لم تُعايَر على بيانات حقيقية.
- مسار `refresh` يعيد الاستعلامات الرابحة فقط؛ تغيّر مصادر الويب يعيده تلقائياً للبحث الكامل مرة واحدة.
