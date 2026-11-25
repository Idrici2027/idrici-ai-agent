# C22 — توحيد الوصول إلى مكتبة الأساليب (انطلاقاً من C21.zip)

## ما وُجد
«الأساليب» في المشروع ثلاثة مصادر أصلية، لكل منها بابه الخاص:
| المصدر | الملف الأصلي | يُستهلك من |
|---|---|---|
| أساليب المستخدم (C3): السجل والبحث والشرح والامتحان والحذف | `lib/brain/method_library.dart` (`MethodLibrary`) | `home_screen.dart` والشاشة مباشرةً |
| الأساليب المنفَّذة فعلاً (أربعة) | `lib/nasiyah/nasiyah_method_suggester.dart` (`builtInRegisteredMethods`) | لا أحد (C21 بلا مُنادٍ) |
| اقتراحات استشارية (ستة) | الملف نفسه (`methodSuggestionCatalog`) | لا أحد |

كان على المُنادي أن يمرّر أسماء المكتبة إلى المقترِح بيده (كما نصّ تقرير C21).

## ما تغيّر (داخل `nasiyah_workspaces/c12-zip-reader/source/`)
**جديد — `android_app/lib/methods/`** (ثلاثة ملفات، بلا مكتبة موازية):
- `methods.dart`: المدخل الوحيد. يعيد تصدير الأصلين **كاملين** (`export` بلا `show/hide`) مع الطبقتين التاليتين.
- `method_entry.dart`: `MethodEntry` و`MethodKind` (`userLibrary` / `builtIn` / `suggested`). المدخل **يحمل الكائن الأصلي نفسه** (`source`) و`origin` (موضع الأصل؛ للمنفَّذة هو حقل `where` الأصلي حرفياً). لا نسخ.
- `method_directory.dart`: `MethodDirectory` للقراءة فقط: `userMethods()` ← `MethodLibrary.load`، `builtIn()` ← `builtInRegisteredMethods`، `suggested()` ← `methodSuggestionCatalog`، و`existing()` و`findById()` و`libraryNames()` و`suggest(gapReport)` (يمرّر الأسماء والسجل والكتالوج الأصلية إلى مقترِح C21).

**معدَّل — سطر واحد في كل ملف** (استيراد مباشر ← `methods/methods.dart`): `lib/home_screen.dart` و`lib/method_library_screen.dart`.
**جديد:** `test/methods/method_directory_test.dart` (8 اختبارات). **محدَّث:** بصمات `workspace.json` (471 مدخلاً).

## ما لم يتغيّر (مُثبَت بالمقارنة بـ C21 بايتاً ببايت)
`method_library.dart` و`nasiyah_method_suggester.dart` و`chat_api.dart` واختباراتهما، والشجرة المستقرة `idrici-ai-agent-main/`. الإعلانات العامة في الأصلين مطابقة تماماً، وعدد الأساليب المنفَّذة (4) والاقتراحات (6) كما هو. لم يُضف أسلوب أو خوارزمية، ولم يُحذف شيء، ولم تُكتب أسماء أساليب موجودة في `lib/methods/` (لا تكرار).

## التحقق (من `C22_TEST_LOG.txt`)
| النوع | النتيجة |
|---|---|
| فحص بنيوي `C22_tools/method_access_check.py` | 89/89 نجح (طبقة رقيقة، لا نسخ، لا I/O، لا تعارض أسماء مع الحاوية، الأصول لم تُمسّ، المستهلكان غُيّر سطر واحد فيهما) |
| تطفير الفحص | 8 نسخ مكسورة عمداً رُفضت كلها |
| انحدار C21 / C20 / C3 | 59/59 و11/11 و34 PASS (و26 اختبار خادم) |
| فحص ساكن | 220 ملف Dart، 0 مشكلة — **ليس مترجماً** |
| patch | يُطبَّق على C21 ويطابق المسلَّم، وعكسه يعيد C21 بايتاً ببايت |
| اختبارات Dart | **NOT RUN** |

## حدود صريحة
1. **Dart لم يُترجَم ولم يُنفَّذ** (لا SDK). تعارض الأسماء بعد تغيير الاستيراد فُحص نصّياً فقط؛ قد يظهر خطأ ترجمة. الأمر: `cd android_app && flutter test test/methods/method_directory_test.dart test/brain/method_library_test.dart` ثم `flutter analyze`.
2. **المكان**: التعديل في نسخة العمل (`nasiyah_workspaces/.../source`) كما في C12–C21، لأن `nasiyah_method_suggester.dart` غير موجود في الشجرة المستقرة؛ لم أطبّقه عليها.
3. `test/brain/method_library_test.dart` يبقى يستورد الأصل مباشرةً عمداً (يختبر الملف الأصلي نفسه).
4. `MethodDirectory.suggest` لا يُستدعى من أي واجهة بعد؛ والاقتراحات تبقى استشارية.
5. لم أحدّث `C17_PACKAGE_MANIFEST.json` ولا التقارير السابقة؛ حكم C14 يبقى `NEEDS_REVIEW`.

## التراجع
من جذر الحزمة: `patch -R -p1 < C22_CHANGES.patch`.
