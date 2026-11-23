# Idrici AI

Independent AI agent for software engineering, with a voice-enabled
holographic avatar.

Copyright & Ownership

Copyright (c) 2026 Idrici2027.
All Rights Reserved.

Idrici AI is proprietary software.

Viewing this repository does not grant a general license to reuse, modify, distribute, sell, or incorporate its code into other projects.

All rights are reserved except for permissions provided under GitHub's Terms of Service.

See the LICENSE and COPYRIGHT files.
Written permission is required for additional use.

## Vision
A modular, extensible AI agent with an independent core.

## Principles
- Provider-independent model interface
- Explicit tool permissions
- Automated tests
- Security by design
- Low-cost development

## Structure

```
backend/                 FastAPI server (POST /chat, keeps conversation history)
  app/models/            model providers (Groq, Gemini, Mock) — الأصناف القديمة محفوظة للتوافق
  app/providers/         واجهة المزودين الموحدة وسجلهم ومحولاتهم وإعداداتهم (B105)،
                         ومراقبة الاتصال وصحة المزودين (health.py وconnectivity.py وhealth_store.py، B106)،
                         ومحرك اختيار المزود لكل طلب (router.py، B107)
                         واكتشاف فشل طلبات المزودين وتصنيفه (call_outcome.py، B108)
                         واختيار المزود البديل عند الفشل (fallback.py وrouter.py، B109)
                         وإعادة المحاولة الآمنة بمعرّف طلب وحدّ أقصى (retry.py، B110)
  app/agent/             agent core
android_app/
  assets/avatar/         avatar.html - 3D luminous humanoid (Three.js) shown in a WebView
  lib/main.dart          app entry
  lib/home_screen.dart   screen + conversation loop (idle/listening/thinking/speaking)
  lib/voice_service.dart speech to text + text to speech
  lib/avatar_view.dart   Flutter <-> avatar page bridge
  lib/chat_api.dart      HTTP client for the backend
```

## Avatar API (avatar.html)

| Call | Effect |
| --- | --- |
| `avatar.setState('idle' \| 'listening' \| 'thinking' \| 'speaking')` | eyes, mouth, hair light, colour |
| `avatar.setLevel(0..1)` | microphone loudness (the figure glows with your voice while listening) |
| `avatar.lookAt(x, y)` | head follows a point, -1..1 (touch today, hand tracking next) |

## Roadmap

1. Text chat with memory - done
2. Voice in/out + 3D avatar with states - done (needs testing on a phone)
3. Camera + hand tracking so the head follows the hand - next
4. Personality and richer expressions

## Backend capabilities (honest status)

| Feature | Status |
| --- | --- |
| Persistent memory (SQLite, explicit "تذكر/remember", inspect/edit/delete, secrets rejected) | IMPLEMENTED AND TESTED (store); endpoints IMPLEMENTED BUT NOT VERIFIED |
| Agent executor (plan/act/observe, approval for every write, retry, loop guard, redaction) | IMPLEMENTED AND TESTED with mocks |
| GitHub tools (list/read/search/branch/commit/PR/run tests) | IMPLEMENTED BUT NOT VERIFIED against the real API |
| Render tools (services/deploys/logs/health/deploy) | IMPLEMENTED BUT NOT VERIFIED against the real API |
| API key, provider choice, voice vs typed input | IMPLEMENTED BUT NOT VERIFIED (no FastAPI in the build sandbox) |
| OAuth flows, Google/email/calendar/cloud/design integrations | NOT IMPLEMENTED |
| Long-term recall in /chat (memories + earlier conversations + experiences + skills injected as untrusted data) | IMPLEMENTED AND TESTED (store level); /chat wiring NOT VERIFIED (no FastAPI in the build sandbox) |
| Auto-learning after each reply (facts -> memories 'learned', lessons -> experiences 'proposed', secrets rejected, set `IDRICI_AUTO_LEARN=0` to disable) | IMPLEMENTED AND TESTED with a fake model; NOT VERIFIED with the real model |
| Side panel with all conversations (rename/delete) + agent-memory sheet in the app | IMPLEMENTED, NOT COMPILED (no Flutter SDK in the build sandbox) |
| Conversations survive a server wipe: the app keeps a copy on the phone and restores it to the server (`GET /backup`, `POST /restore`) | IMPLEMENTED; store logic TESTED, endpoints and app NOT VERIFIED here |
| New chats know about earlier chats (index of titles always; excerpts when the user asks about them) | IMPLEMENTED AND TESTED (store level) |
| Semantic (embedding) memory search | NOT IMPLEMENTED (keyword search only, Arabic "ال" aware) |
| Document creation, file organisation, web research tools | NOT IMPLEMENTED |
| Avatar animation/lip-sync upgrades | NOT IMPLEMENTED |
| إدارة مزودي الذكاء الاصطناعي: سجل ديناميكي ومحول لكل مزود وإعدادات محفوظة، Groq افتراضي (B105) | IMPLEMENTED AND TESTED (وحدات ومحولات بشبكة مُحاكاة)؛ المسارات NOT VERIFIED على خادم حقيقي؛ لم تُجرَّب مع Groq/Gemini الحقيقيين |
| مراقبة الاتصال بالإنترنت وتوفر كل مزود وأخطاؤه وحدود استخدامه، وإتاحة حالته للتوجيه (B106 — الجزء 1) | IMPLEMENTED AND TESTED (58 اختباراً بشبكة مُحاكاة وخوادم 127.0.0.1 حقيقية)؛ المسارات NOT VERIFIED على خادم حقيقي؛ لم تُجرَّب مع Groq/Gemini الحقيقيين. لا توجيه ولا انتقال احتياطي بعد |
| اختيار المزود المناسب لكل طلب بحسب القدرات والأولوية وإعدادات المستخدم وحالة التوفر، Groq افتراضي (B107 — الجزء 1) | IMPLEMENTED AND TESTED (59 اختباراً بشبكة مُحاكاة)؛ مسار المعاينة NOT VERIFIED على خادم حقيقي؛ لم يُجرَّب مع Groq/Gemini الحقيقيين. لا انتقال احتياطي ولا عمل دون إنترنت بعد |
| اكتشاف فشل طلبات المزودين أثناء التنفيذ وتصنيفه (اتصال/مهلة/حدود استخدام/API) وإتاحة حالة الطلب للمحرك (B108) | IMPLEMENTED AND TESTED (40 اختباراً بشبكة مُحاكاة عبر المحوّل الحقيقي)؛ لم يُجرَّب مع Groq/Gemini الحقيقيين ولا عبر مسار `/chat` في FastAPI (FastAPI غير مثبّت في بيئة الاختبار). لا انتقال احتياطي ولا إعادة محاولة بعد |
| اختيار مزود بديل مسجَّل ومتاح ويدعم قدرات المهمة عند فشل المزود الأساسي، دون إعادة محاولة (B109) | IMPLEMENTED AND TESTED (32 اختباراً بشبكة مُحاكاة)؛ لم يُجرَّب مع مزودين حقيقيين. **غير موصول بمسار `/chat`** بعد: لا شيء في الإنتاج يستدعي `fallback_for` حتى مرحلة إعادة المحاولة |
| إعادة محاولة آمنة بعد فشل المزود: حدّ أقصى قابل للضبط، معرّف فريد يمنع التكرار، توقف عند الأخطاء غير القابلة للإعادة، لا إعادة تلقائية للعمليات الحساسة، وسجل محاولات لمحرك المهام (B110) | IMPLEMENTED AND TESTED (75 اختباراً بمزودين محاكَين)؛ لم يُجرَّب مع مزودين حقيقيين. **غير موصول بمسار `/chat` ولا بحلقة الوكيل** بعد؛ السجل في الذاكرة |
| تصنيف قدرة التنفيذ المحلي: هل تُنفَّذ المهمة دون إنترنت؟ محلية / تحتاج API / مختلطة، بعد التحقق من الأدوات والمهارات والبيانات، وإتاحة النتيجة لمحرك التوجيه `ProviderRouter.route_for` (B111) | IMPLEMENTED AND TESTED (28 اختباراً بأدوات ومزودين محاكَين)؛ لا نموذج محلي مثبت في الشيفرة فتُصنَّف المهام اللغوية `api`. تصنيف فقط: لا تنفيذ ولا تأجيل. مسار `POST /brain/locality` فُحص نحوياً فقط (لا FastAPI في بيئة البناء) |
| طابور محلي للمهام المؤجلة التي تحتاج إنترنت: حفظ المهمة وحالتها (`pending/processing/completed/failed/cancelled`) وأولويتها ومعرّفها الفريد وتاريخ إنشائها في قاعدة SQLite نفسها، مع منع التكرار ورفض الأسرار وبقاء المهام بعد إعادة التشغيل (B112) | IMPLEMENTED AND TESTED (37 اختباراً على SQLite حقيقي). **لا تنفيذ تلقائياً**: الطابور يخزّن ويسترجع فقط؛ غير موصول بـ `/chat` ولا بحلقة الوكيل ولا بواجهة التطبيق، ولا مسار HTTP له، وليس ضمن `/backup` |
| استئناف المهام المؤجلة عند عودة الاتصال: اكتشاف العودة، استرجاع المعلّقة بالأولوية والاعتماديات، التحقق من المزود وقدرته قبل كل مهمة (Groq افتراضي وأي مزود مسجَّل)، موافقة المستخدم للحساسة، حفظ النتيجة والأخطاء واستئناف المتعثرة لاحقاً (B113) | IMPLEMENTED AND TESTED (40 اختباراً بمزودين واتصال محاكَين على SQLite حقيقي)؛ لم يُجرَّب مع Groq الحقيقي ولا إنترنت فعلي. **غير موصول** بتشغيل الخادم ولا `/chat` ولا مسار HTTP؛ يُشغَّل باستدعاء صريح (`resume` أو `watch`) |
| Android 8.1 install test, Flutter build | NOT VERIFIED |

## عقل القرار (B101)

طبقة قرار فوق المحركات الموجودة (المحدِّد B84 ومكتبة الإجراءات B97 والمخطِّط
المركّب B98 والمعرفة B100 وسجل الإخفاقات) دون تكرار وظائفها ودون تنفيذ بنفسها.
المراحل: تحليل الهدف وشروط نجاح قابلة للتحقق ← تقييم القدرات المحلية وما يحتاج
اتصالاً ← توليد مسارات من المتاح فعلاً (`skill`، `procedure`، `composite`،
`knowledge`، `ask_user`) ← اختيار بمعادلة ثابتة معلنة وسبب مكتوب ← تكيّف عند
الفشل (`observe` ثم `adapt`) مع حفظ القرار والنتيجة. النجاح يُحسب من سجل فعلي
فقط؛ بلا سجل يُعرض `basis: none` ويُحسب محايداً ولا يُدّعى دليلاً. الوقت لا
يُقدَّر بالثواني (لا قياسات)، يُعرض عدد الخطوات فقط.

`POST /brain/decisions` `{"goal": "...", "bindings": {}}` · `GET /brain/decisions[/{id}]` ·
`POST /brain/decisions/{id}/commit` (مسودة خطة غير نشطة فقط؛ الموافقة بـ
`/composite-plans/{id}/approve`) · `POST /brain/decisions/{id}/observe` ·
`POST /brain/decisions/{id}/adapt` `{"reason": "...", "abandon": false}` ·
`POST /brain/decisions/{id}/outcome` · `GET /brain/lessons`.

الحالة: **IMPLEMENTED AND TESTED** على مستوى الوحدة (`tests/test_decision_brain.py`، 18 اختباراً)؛
المسارات HTTP **NOT VERIFIED** (لا FastAPI في بيئة البناء). جدولان إضافيان:
`brain_decisions` و`brain_attempts`.

## تقييم الجودة (B102)

طبقة قراءة وتقييم فوق السجلات القائمة، لا تعدّل مهارة نشطة ولا معرفة ولا تحذف شيئاً.
**غياب البيانات ليس فشلاً**: كل نتيجة حالة من `ok` و`weak` و`poor` (فشل مثبَّت بأدلة
كافية) و`insufficient` (دليل دون الحد الأدنى) و`no_data` (لا سجل)؛ ولا نسبة بلا
بيانات (`None`).

1. **نتائج المهام:** الخطة المنتهية تُقاس بشروط هدفها (كل مهمة فرعية `done` وخطواتها
   ناجحة في السجل، وشرط الموافقة، وشروط قرار B101 إن وُجد)، فيظهر «النجاح الظاهري»
   (اكتمل بلا خطأ وشرط لم يتحقق) منفصلاً عن النجاح الفعلي، وما بلا أدلة `unverified`.
2. **جودة المهارات:** دقة الخطوات ونسبة النجاح والمستوى (قواعد B83) وتتابع النجاح.
3. **جودة المعرفة:** قديمة، متعارضة، ضعيفة الثقة، بلا مصدر (تُعرض ولا تُحذف ولا تُحل).
4. **كشف التراجع:** آخر 5 تشغيلات مقابل ما قبلها (حتى 10) بحدّ أدنى للعينتين؛ وجودة
   التخطيط من نسبة الخطط المحقِّقة لشروطها وعدد محاولات القرار.
5. **التغذية (`feed`، استدعاء صريح):** مهارات ضعيفة/متراجعة إلى `SkillLearning.propose`
   (مقترحات غير نشطة)، وبقية الأمور اقتراحات مراجعة في `quality_suggestions` (غير
   نشطة دائماً) بأدلتها وأسبابها؛ المرفوض لا يعاد، وقبول المراجعة إقرار بالاطلاع فقط.

`POST /quality/evaluations` · `GET /quality/evaluations[/{id}]` (`?area=` task_result|skill|knowledge|regression) ·
`POST /quality/evaluations/{id}/feed` · `GET /quality/suggestions` ·
`POST /quality/suggestions/{id}/review` `{"decision": "accepted|rejected|dismissed"}`.

الحالة: **IMPLEMENTED AND TESTED** على مستوى الوحدة (`tests/test_quality_evaluation.py`، 28 اختباراً)؛
المسارات HTTP **NOT VERIFIED** (لا FastAPI في بيئة البناء). ثلاثة جداول إضافية:
`quality_evaluations` و`quality_findings` و`quality_suggestions`.

## إدارة الأهداف والمشاريع (B103)

طبقة فوق السجلات القائمة (الخطط المركّبة B98 وقرارات B101 والمهارات والتجارب
وسجل التشغيل والإخفاقات)، بلا نظام ذاكرة موازٍ، بالملف
`backend/app/agent/project_goals.py` وعلى قاعدة SQLite نفسها. لا تنفّذ أي أداة ولا تقرأ
أي ملف (الملفات تُسجَّل مساراً نصياً فقط).

1. **إدارة الأهداف:** أفق `long`/`short`، أولوية 1 (الأعلى) إلى 5، حالة
   (`active` و`blocked` و`paused` و`done` و`cancelled`)، نتيجة مطلوبة، شروط إنجاز للهدف،
   وربط اختياري بهدف أب وبقرار B101 وبخطة مركّبة. لا يُنشأ هدف مفتوح مكرر بالعنوان نفسه.
2. **التقسيم:** مراحل متتابعة (لا تبدأ مهام مرحلة قبل اكتمال التي قبلها) ومهام
   باعتماديات (على مفتاح معرَّف **قبلها** فقط فلا دوران) وشرط إنجاز لكل مهمة:
   `manual` (موافقتك `confirm` ودليل نصي) أو `plan` (خطة مركّبة `done` وكل مهامها
   الفرعية `done`) أو `skill_run` (تشغيل مهارة ناجح مسجَّل **بعد** إنشاء المهمة).
   دون تقسيم صريح يُشتق تقسيم بسيط بـ `split_goal` القائم بلا نموذج.
3. **حفظ التقدم:** سجل `goal_events` للإلحاق فقط (مشغّلان في القاعدة يمنعان التعديل
   والحذف): القرارات (مع ما استبدلته وسببه) والملفات والمهارات المستخدمة والملاحظات
   والتعطّلات (بسببها) والتحققات المقبولة والمرفوضة. المهمة المنجزة لا يُرجع عن إنجازها.
4. **الاستئناف:** `resume` يبني الحالة من القاعدة وحدها: `do_not_repeat` (المنجَز بدليله)،
   والجارية والمتعطّلة والجاهزة والمنتظِرة، والقرارات والملفات والمهارات والخطط المرتبطة،
   و`next_step` بترتيب ثابت: `complete_task` (شرطها الآلي تحقق فعلاً: سجّل الإكمال ولا تُعد
   التنفيذ) ← `continue` ← `start` ← `resolve_block` ← `complete_goal` ← `breakdown`.
   دون رقم هدف يعرض الأهداف المفتوحة بالأولوية (بدء جلسة جديدة). `sync` يسجّل إكمال
   المهام ذات الشرط الآلي المتحقق فقط ولا يلمس اليدوية.
5. **التعلّم:** دروس من سجل الهدف وحده بأدلتها (نجاح بشرط متحقق، تعطّل، محاولة إكمال
   قبل التحقق، قرار استُبدل، إخفاق مهارة من `execution_failures`) مربوطة بالهدف والمهارات.
   الحفظ في `experiences` القائم (`proposed` للنجاح و`failed` للإخفاق، لا `verified`
   تلقائياً) يتطلب `confirm=true` ولا يتكرر. وعند إنشاء هدف جديد تُعرض `prior_lessons`
   مشابهة معلومةً فقط (`guarantee: false`)؛ ولا دروس = `basis: none`.

القيود: لا اكتمال لمهمة أو هدف دون تحقق من شرطه، وإغلاق الهدف وإلغاؤه وحفظ الدروس
بـ `confirm=true` فقط، ولا حذف لهدف أو مهمة أو حدث، وقيم الأسرار تُرفض والنصوص تُنقّى،
ولا يعمل شيء من تلقاء نفسه.

`POST /goals` · `GET /goals` (`?status=&horizon=`) · `GET /goals/{id}` ·
`POST /goals/{id}/breakdown` · `POST /goals/{id}/status` · `POST /goals/{id}/complete` ·
`POST /goals/{id}/progress` · `GET /goals/{id}/events` ·
`GET /goals/resume` (نظرة الجلسة الجديدة) · `GET /goals/{id}/resume` ·
`POST /goals/{id}/session` · `POST /goals/{id}/sync` · `GET /goals/{id}/lessons` ·
`POST /goals/{id}/lessons/save` · `GET /goals/insights?text=` ·
`POST /goal-tasks/{id}/status` · `POST /goal-tasks/{id}/complete`.

الحالة: **IMPLEMENTED AND TESTED** على مستوى الوحدة (`tests/test_project_goals.py`، 42 اختباراً
بـ unittest)؛ المسارات HTTP **NOT VERIFIED** على خادم حقيقي (لا FastAPI في بيئة البناء؛ جرى
فحص ربط المعالجات ببدائل مؤقتة فقط). ثلاثة جداول إضافية: `goals` و`goal_tasks` و`goal_events`.
الجداول الجديدة ليست ضمن `/backup`.

## هندسة السياق (B104)

طبقة قراءة وتركيب فوق نظام الذاكرة وقاعدة SQLite الحاليين، بالملف
`backend/app/agent/context_engine.py`، بلا نظام ذاكرة موازٍ ولا تنفيذ فيها.
تبني للوكيل **سياقاً منظماً ومحدود الحجم** من السجلات المحلية وتُبقيه قابلاً
للاستعادة بعد إعادة تشغيل التطبيق. لا تحفظ المحادثات (`stores_full_conversation`
دائماً `False`): اللقطة مراجع (`kind:id`) وجمل قصيرة منقّاة فقط.

1. **بناء السياق (`gather_state`):** الهدف الحالي وحالة المشروع (التقدم والخطوة
   التالية والمنجَز والجاري والمتعطّل) والقرارات السابقة (والمستبدَل منها معلَّم)
   والقيود **المسجَّلة فعلاً** فقط (شروط إنجاز الهدف وأسباب التعطّل وذكريات فئتها
   `constraint`). دون `goal_id` يُؤخذ هدف التركيز فقط إن كان النص فارغاً أو يشبه
   عنوانه ونتيجته، فلا يُفرض مشروع على مهمة لا تخصّه.
2. **الاسترجاع (`retrieve`):** مرشّحات من الذكريات والتجارب والمهارات ومعرفة
   المهام (B100) والإجراءات (B97) بحدّ أدنى للصلة 0.34؛ ولا مطابق = لا شيء.
3. **ترتيب الأهمية (`rank`):** `0.40 × الصلة + 0.20 × الحداثة + 0.25 × الثقة +
   0.15 × أولوية النوع` (الحداثة بنصف عمر 30 يوماً وما لا تاريخ له محايد 0.5؛
   المتنازَع عليه ×0.8؛ القديم `stale` ×0.7 على الثقة). منع التكرار: المتطابق أو
   شبه المتطابق (تشابه ≥ 0.8 أو احتواء) يُدمج في الأفضل درجةً ويُسجَّل في
   `also_in`، وسقف لكل نوع، وما عُرض مسبقاً على المخطط (`exclude_refs`) لا
   يتكرر. كل مستبعَد يُسجَّل في `omitted` بسببه؛ **لا يُحذف شيء من مصدره**.
4. **تحديث السياق (`update`):** مهمة منتهية ← `TaskKnowledge.extract_task`
   (سياسة **EXTRACT** نفسها، ولا مسار آخر لحفظ المعرفة)؛ والقرار (مع
   `supersedes`) والملاحظة وحالة المهمة ← `ProjectGoals` القائم (سجل إلحاق فقط،
   و`done` بشرطها وبـ `confirm`)؛ ثم لقطة جديدة بإصدار أعلى. القرار القديم يبقى
   في سجل الهدف وفي السياق مستبدَلاً أو في `omitted` بمرجعه إن ضاقت الميزانية.
5. **التغذية (`feed` و`render_prompt`):** نص منظم بحدّ `IDRICI_CONTEXT_MAX_CHARS`
   (الافتراضي 3000، المدى 800–8000، والقيمة غير الصالحة تُتجاهل) يستقبله مخطط
   المهام رسالةَ نظامٍ **بيانات لا أوامر** (`WORKING CONTEXT`)، ولا يتجاوز
   الموافقات. إن لم تتغيّر المصادر (بصمة `fingerprint`) ولا النص ولا الحدّ
   تُستعاد اللقطة المحفوظة دون إعادة استرجاع. ضيق الحدّ يُسقط الأقل أهمية أولاً
   (سجلات مسترجعة ← قرارات مستبدَلة ← المنجَز ← القيود ← القرارات النشطة آخراً)
   ولا يُقطع سطر في منتصفه.

الربط: `AgentExecutor(context=...)` اختياري (وأي مشكلة فيه لا توقف المهمة)،
و`GET`/`POST` أدناه. الجدولان المضافان: `context_snapshots` (لقطة لكل نطاق
`global` أو `goal:<id>`) و`context_history` (إلحاق فقط بمشغّلين يمنعان التعديل
والحذف، مراجع لا نصوص، ولا سجل جديد إن لم يتغيّر المحتوى).

`POST /context/build` `{"text": "", "goal_id": null, "max_chars": null}` ·
`GET /context?goal_id=` (استعادة اللقطة المحفوظة و`stale` إن تغيّرت المصادر) ·
`GET /context/prompt?text=&goal_id=` (النص المحدود الذي يصل إلى المخطط) ·
`POST /context/update` `{"goal_id", "text", "task_id", "decision", "supersedes", "reason", "note", "work_state", "confirm"}` ·
`GET /context/history?goal_id=&limit=`.

الحالة: **IMPLEMENTED AND TESTED** على مستوى الوحدة
(`tests/test_context_engine.py`، 44 اختباراً بـ unittest)؛ المسارات HTTP
**NOT VERIFIED** على خادم حقيقي (لا FastAPI في بيئة البناء؛ جرى فحص ربط
المعالجات ببدائل مؤقتة فقط). الجداول الجديدة ليست ضمن `/backup`. غير مربوط
بواجهة التطبيق. لم يُجرَّب مع النموذج الحقيقي.

## مزودو الذكاء الاصطناعي (B105)

واجهة موحدة لإدارة مزودي النماذج عبر API، حتى لا يرتبط العقل (المحادثة
والوكيل والتعلّم) بمزود محدد. الشيفرة في `backend/app/providers/`، وهي تستعمل
الصياغة نفسها (`IDENTITY_INSTRUCTION` ودوال الصور) من
`app/models/model_provider.py` الذي لم يُحذف منه شيء.

1. **الواجهة الموحدة (`base.py`):** `ProviderAdapter.generate(messages, tools)`
   تعيد دائماً `{"text", "tool_calls", "provider"}` مهما اختلف المزود.
   ولكل محوّل `capabilities` (نص / رؤية / أدوات أصلية) و`is_configured()`
   (فحص محلي بلا اتصال) و`describe()` (وصف عام لا يحوي أي سر). الأدوات
   الأصلية للمزود غير مدعومة في أي محوّل بعد (`tools` دائماً `false`)؛ الوكيل
   يحلّل نصّ الرد كما كان.
2. **محوّل مستقل لكل مزود:** `groq_adapter.py` و`gemini_adapter.py`
   و`mock_adapter.py`، و`openai_compatible_adapter.py` (أساس Groq، ويضيف
   أي مزود بصيغة OpenAI بالإعداد وحده: `base_url` ومتغير المفتاح والنموذج).
   كل محوّل يترجم اختلاف الواجهة: Groq/OpenAI رسائل بأدوار وصورة داخل
   المحتوى، وGemini محادثة نصية وصورة بجزء مستقل وعميل يُحمَّل عند أول
   طلب. مزود بلا نموذج رؤية يستقبل النص وحده ويعيد `image_ignored: true`
   بدل أن يفشل. المحوّل التجريبي يرث `MockModelProvider` فيبقى التعلّم
   التلقائي لا يتعلّم من ردّه.
3. **سجل بلا قائمة ثابتة (`registry.py`):** المزودون صفوف في جدول
   `provider_settings` تُضاف وتُزال وتُعدَّل وقت التشغيل. أنواع المحوّلات
   تُسجَّل بـ `register_adapter_kind(صنف)` من أي مكان دون تعديل السجل،
   ويُعرض المتاح في `GET /providers/kinds`. عند أول استخدام وعلى جدول فارغ
   فقط يُزرع **Groq (افتراضي ومفعَّل)** و**Gemini (اختياري ومعطَّل)**، وما
   يُحذف بعد ذلك لا يعود.
4. **Groq افتراضي وغيره اختياري:** `get_provider()` في `main.py` يطلب
   `ProviderRegistry.resolve()`: `IDRICI_PROVIDER` إن وُجد (اختيار المشغّل،
   ويقبل `groq|gemini|mock` أو اسماً مسجَّلاً حتى لو كان معطَّلاً، كما كان
   سلوكه قبل B105؛ واسم مجهول يرجع إلى الافتراضي كما كان يرجع إلى Groq) ثم
   المزود الافتراضي المحفوظ ثم Groq. مزود افتراضي واحد فقط يضمنه فهرس فريد
   في القاعدة؛ ولا يُعطَّل الافتراضي ولا يُحذف قبل تعيين غيره، ولا يُجعل
   افتراضياً مزود معطَّل. `GROQ_MODEL` و`GROQ_VISION_MODEL` و`GEMINI_MODEL`
   تعمل كما كانت ما لم يُضبط نموذج في الإعدادات.
5. **حفظ الإعدادات:** الاسم والنوع والتسمية والتفعيل والنموذج ونموذج الرؤية
   و`base_url` واسم متغير المفتاح وخيارات (`temperature` 0–2 و`timeout`
   5–180 ثانية). تبقى بعد إعادة تشغيل التطبيق ما دامت قاعدة SQLite باقية
   (على Render دون قرص دائم تُمحى مع القاعدة فتُزرع الافتراضيات من جديد).
   الاسم والنوع لا يتغيّران بالتعديل (احذف وأضف).

**الأمان:** لا يُحفظ أي مفتاح سري ولا يُعاد في أي رد؛ يُحفظ **اسم** متغير
البيئة فقط (`api_key_env`) والمفتاح يبقى في بيئة الخادم. لمنع تسريب أسرار
الخادم إلى عنوان خارجي يُرفض كمتغير مفتاح: `IDRICI_*` و`GITHUB_TOKEN`
و`RENDER_API_KEY` ومفاتيح الأنواع الأخرى (مثل `GROQ_API_KEY` لمزود مخصّص).
`base_url` يجب أن يكون `https://` (و`http://` لـ localhost فقط) بلا
بيانات دخول ولا استعلام، وعنوان Groq ثابت. كل المسارات خلف `X-API-Key`
(`IDRICI_API_KEY`) كبقية الخادم، والإعدادات على مستوى الخادم لا لكل مالك.

`GET /providers` (الافتراضي والمزودون والأنواع) ·
`GET /providers/kinds` · `POST /providers`
`{"name", "kind", "label", "enabled", "model", "vision_model", "base_url", "api_key_env", "options", "make_default"}`
(يسجّل ولا يتصل بالمزود) · `GET /providers/{name}` ·
`PATCH /providers/{name}` (الحقول المرسلة فقط) ·
`POST /providers/{name}/default` · `DELETE /providers/{name}`.
أخطاء: 400 إعداد غير صالح، 404 مزود غير مسجّل، 409 تعارض (اسم مكرر أو حذف/
تعطيل الافتراضي).

مثال إضافة مزود بصيغة OpenAI دون كود: `POST /providers`
`{"name": "acme", "kind": "openai_compatible", "base_url": "https://api.acme.example/v1", "api_key_env": "ACME_API_KEY", "model": "acme-1"}`
ثم ضبط `ACME_API_KEY` في بيئة الخادم، ثم `POST /providers/acme/default`.

**ما ليس في B105 (يأتي في B106):** لا توجيه ذكي بين المزودين ولا بدائل عند
الفشل: يُستخدم مزود واحد لكل طلب، وفشله يصل إلى المتصل كما كان.

الحالة: **IMPLEMENTED AND TESTED** على مستوى الوحدة
(`tests/test_provider_registry.py`، 49 اختباراً بـ unittest، والاتصال
بـ Groq والمزود العام عبر `urlopen` مُحاكى وGemini عبر عميل مُحاكى)؛ المسارات
HTTP **NOT VERIFIED** على خادم حقيقي (لا FastAPI في بيئة البناء؛ جرى فحص
ربط المعالجات ببدائل مؤقتة فقط). **لم يُجرَّب** مع Groq أو Gemini الحقيقيين.
الجدول الجديد `provider_settings` ليس ضمن `/backup`. غير مربوط بواجهة التطبيق.

## مراقبة الاتصال وصحة المزودين (B106 — الجزء 1)

خدمة مركزية تجيب: هل الإنترنت متاح؟ وهل كل مزود مسجَّل يستجيب الآن؟ وما آخر خطأ
وحدود استخدامه؟ ثم تتيح ذلك للقراءة لنظام التوجيه القادم. فوق سجل B105 نفسه ودون
تكرار وظائفه. الشيفرة في `backend/app/providers/`:

1. **`connectivity.py` — مراقبة الإنترنت:** مصافحة TCP فقط (بلا بيانات ولا HTTP)
   مع عدة أهداف بالتوازي؛ `online` إن نجح هدف واحد، `offline` إن فشلت كلها،
   و`unknown` قبل أول فحص. الأهداف الافتراضية `1.1.1.1:443` و`8.8.8.8:443`
   و`one.one.one.one:443` (الأخير يكشف تعطل DNS) وتُغيَّر بـ
   `IDRICI_CONNECTIVITY_PROBES=host:port,host:port`.
2. **`health.py` — فحص كل مزود بصورة مستقلة:** يمرّ على كل مزود مسجَّل أياً كان
   نوعه (لا قائمة ثابتة؛ نوع يُسجَّل لاحقاً يُفحص دون تعديل الخدمة). كل مزود في مهمة
   منفصلة، وفشل داخلي في أحدها لا يمس الباقين (`check_error`). يسأل الخدمة
   `ProviderAdapter.health_probe()` عن طلب الفحص: قراءة **قائمة النماذج**
   (`GET …/models`) وهي بيانات وصفية مجانية، **لا توليد نص ولا رموز ولا كلفة**.
   Groq والمزود العام بصيغة OpenAI: `/models` بمفتاح في `Authorization`؛ Gemini:
   `models?pageSize=1` بالمفتاح في الرأس `x-goog-api-key` لا في العنوان؛ التجريبي
   محلي بلا شبكة؛ نوع جديد بلا نقطة فحص يُعرض `unchecked` ولا يُخمَّن. مزود ناقص
   الإعداد (بلا مفتاح/عنوان) لا يُرسَل له أي طلب (`not_configured`).
3. **تصنيف الأعطال:** `timeout` (مهلة)، `connection_error` (DNS أو رفض اتصال أو TLS
   مع إنترنت سليم)، `network_down` (فشل اتصال والإنترنت نفسه مقطوع، فلا يُلام المزود)،
   `service_down` (5xx)، `auth_failed` (401/403)، `rate_limited` (429)،
   `quota_exhausted` (402 أو 429 برمز نفاد حصة)، `available` (ردّ؛ ولو أعادت نقطة
   الفحص 404 فالخادم يستجيب وتُسجَّل ملاحظة بأن المفتاح لم يُتحقق منه).
4. **حدود الاستخدام والرفض عند توفرها فقط:** من رؤوس `Retry-After` و`x-ratelimit-*`
   و`ratelimit-*`: الحدّ والمتبقي ومدة التصفير ومدة الانتظار؛ ما لا يرسله المزود
   يبقى فارغاً. تُحصى حالات الرفض (`rejections_total`). والأخطاء الفعلية لطلبات
   التوليد (429 مثلاً) تُسجَّل أيضاً: `OpenAICompatibleAdapter` يُرفق
   `status_code` و`rate_headers` بـ `ProviderError`، و`/chat` يستدعي
   `record_call_failure` عند الفشل (مصدر الحالة `call`، دون أي طلب إضافي).
5. **الحفظ والإتاحة:** جدولان إضافيان `provider_health` (صف لكل مزود: الحالة وتاريخ
   آخر فحص وآخر نجاح وآخر خطأ ونوعه ورسالته وHTTP والزمن والعدّادات والحدود)
   و`network_state`. «آخر خطأ» يبقى بعد التعافي. للقراءة من التوجيه بلا اتصال:
   `ProviderHealthMonitor.get(name)` و`.snapshot()` و`.availability(name)` ←
   `available|limited|unavailable|unknown`؛ الحالة الأقدم من `IDRICI_HEALTH_MAX_AGE`
   (600 ثانية) أو التي انتهت مدة انتظارها تُعرض `unknown` مع الحالة الخام محفوظة.

المسارات (كلها بـ `X-API-Key`): `GET /connectivity` · `POST /connectivity/check` ·
`GET /provider-health` (لقطة بلا اتصال) · `POST /provider-health/check` (كل المزودين)
· `GET /provider-health/{name}` · `POST /provider-health/{name}/check`. أخطاء: 404
مزود غير مسجَّل. مراقبة دورية اختيارية: `IDRICI_HEALTH_INTERVAL` بالثواني (الأدنى 30،
والافتراضي معطَّلة)، و`IDRICI_HEALTH_TIMEOUT` مهلة الفحص (الافتراضي 8).

**الأمان:** المفتاح يُقرأ من البيئة لحظة الفحص ويُرسَل في رأس الطلب فقط؛ لا يُحفظ ولا
يُطبع ولا يظهر في `repr` لوصف الطلب. نص رد المزود لا يُخزَّن (تُستخرج منه رموز خطأ
قصيرة للتصنيف فقط)، وكل نص محفوظ أو مسجَّل يمرّ بإخفاء الأسرار. لا تُتبَع التحويلات
(كي لا يُرسَل المفتاح إلى مضيف آخر).

**ما ليس في هذا الجزء:** لا اختيار مزود ولا توجيه ذكي ولا انتقال احتياطي ولا إعادة
محاولة: الخدمة تقرأ وتسجّل فقط ولا تغيّر إعدادات أي مزود. الفحص المجاني لا يضمن أن
التوليد نفسه سينجح (حصة النماذج أو الرؤية مثلاً).

الحالة: **IMPLEMENTED AND TESTED** على مستوى الوحدة
(`tests/test_provider_health.py`، 58 اختباراً بـ unittest: تصنيف الردود وتحليل
الرؤوس والاتصال والفحص المستقل ومنع الطلبات المكلفة وعدم تسرب المفاتيح، وعلى
خوادم `127.0.0.1` حقيقية: 200 و429 والتحويل غير المُتبَع والمهلة ورفض الاتصال)؛
المسارات HTTP **NOT VERIFIED** على خادم حقيقي (فُحص ربطها ببديل FastAPI مؤقت
فقط). **لم يُجرَّب** مع Groq أو Gemini الحقيقيين ولا مع إنترنت فعلي. الجدولان
الجديدان ليسا ضمن `/backup`. غير مربوط بواجهة التطبيق.

## Environment variables

`IDRICI_API_KEY` (shared secret, header `X-API-Key`), `IDRICI_PROVIDER`
(اختياري منذ B105: يفرض مزوداً بالاسم `groq|gemini|mock` أو مسجَّلاً، وإلا يُستخدم الافتراضي المحفوظ وهو groq)، `GROQ_API_KEY`, `GEMINI_API_KEY`,
`GROQ_MODEL`, `GROQ_VISION_MODEL`, `GEMINI_MODEL`, ومتغيّر مفتاح لكل مزود مخصّص يسمّيه `api_key_env`, `GITHUB_TOKEN`,
`RENDER_API_KEY`, `IDRICI_DB_PATH`, `IDRICI_HEALTH_INTERVAL` / `IDRICI_HEALTH_TIMEOUT` / `IDRICI_HEALTH_MAX_AGE` / `IDRICI_CONNECTIVITY_PROBES` (مراقبة الصحة، B106)، `IDRICI_CONTEXT_MAX_CHARS` (حدّ حجم السياق، الافتراضي 3000)، `IDRICI_GITHUB_WRITE_REPOS`
(default `Idrici2027/idrici-ai-agent`), `IDRICI_PROTECTED_BRANCHES`
(`main` and `master` are always protected).

## Endpoints

`POST /chat` · `GET/POST/PATCH/DELETE /conversations` · `GET/DELETE /experiences` · `GET/POST/DELETE /skills` · `POST /skills/select` `{"task": "..."}` (picks the best saved skill: selection only, nothing is run) · `GET/POST /memories`, `PUT/DELETE /memories/{id}` ·
`GET /integrations` · `POST /agent` (starts a task; asks the skill selector first and adds a fitting saved skill to the plan, as guidance only, approvals unchanged; ordinary plan if none fits) ·
`POST /agent/{id}/confirm` `{"approve": true|false}` · `GET /agent/{id}`.
`POST /agent/{id}/skill/run` (runs the skill plan the task adopted, step by step, approval for every sensitive step) · `POST /skill-runs/{id}/resume` (continues a failed or stopped run; steps that already succeeded are not repeated).
`GET /failures` (أحدث إخفاقات التنفيذ: المهمة والمهارة والخطوة والأداة والسبب والدرس؛ و`?task=...` يعيد إخفاقات سابقة مشابهة). يسجّل الإخفاقات محرك المهام ومشغّل المهارات؛ وتُعرض المشابهة منها على النموذج قبل مهمة جديدة كتحذير فقط، ولا تمنع شيئاً. التجارب والمهارات لا تتغيّر. **حماية الأسرار (B88):** كل نص يُخزَّن في سجل الإخفاقات أو يُعاد من `/failures` يمرّ عبر تنقية مركزية (`sanitize_secrets` في `app/agent/failure_log.py`) تُخفي كلمات المرور ومفاتيح API والرموز السرية (تظهر كـ `[REDACTED]`)، وتشمل الصفوف المخزّنة قبل هذه الحماية.
**الاحتفاظ والتنظيف (B89):** مدة حفظ الإخفاقات قابلة للضبط بـ `IDRICI_FAILURE_RETENTION_DAYS` (الافتراضي 90 يوماً، والحد الأدنى 7 أيام حتى لا تُحذف سجلات حديثة)؛ والأقدم منها لا يُسترجع. `POST /failures/cleanup` يعاين افتراضياً دون حذف (`dry_run=true`)، و`?dry_run=false` يحذف سجلات الإخفاقات الأقدم من مدة الاحتفاظ فقط، على دفعات (`IDRICI_FAILURE_PURGE_BATCH`، الافتراضي 500)، ولمالك الطلب وحده. لا يُحذف أبداً سجل مرتبط بتجربة قيد المراجعة (فئتها `proposed`) أو قيد الاسترجاع (استُرجعت خلال مدة الاحتفاظ)، ولا تُمسّ التجارب ولا المهارات. حدود الاسترجاع (لا يُحمَّل أكثر منها مهما طُلب): `IDRICI_FAILURE_RECENT_MAX` (100، السقف 500) و`IDRICI_FAILURE_SIMILAR_MAX` (10، السقف 50) و`IDRICI_FAILURE_SCAN_ROWS` (500، السقف 2000). القيم غير الصالحة تُتجاهل وتبقى الافتراضية.
**تحليل الأنماط المتكررة (B90):** `GET /failures/patterns` (`?task=...` لقصر الملخص على ما يشبه المهمة، و`min_count` و`limit`) يجمّع إخفاقات المالك حسب المهارة والأداة والسبب، ويعدّ متكرراً ما ظهر مرتين فأكثر، ويعيد لكل نمط: عدد المرات، وعدد المهام المتأثرة (التأثير)، وأول وآخر ظهور، والمعدل في الأسبوع (`per_week`)، ونسبته من الإخفاقات (`share`)، وهل ظهر خلال آخر 7 أيام، والدرس، ومراجع السجلات الأصلية (`failure_ids` و`sources`)، مرتبة بالأكثر تأثيراً ثم تكراراً ثم حداثة، مع ملخص نصي `summary`. يسترجع الوكيل الملخص نفسه تلقائياً قبل تخطيط مهمة مشابهة (رسالة نظام `RECURRING FAILURE PATTERNS`، وحقل `failure_patterns` في المهمة). هو للتحذير والمعلومة فقط: لا يغيّر مهارة ولا يمنع مهمة أو تنفيذاً، ويقرأ من جدول الإخفاقات الحالي دون جدول جديد، والنتائج منقّاة من الأسرار ومحدودة بمدة الاحتفاظ وحدود الاسترجاع (حتى 20 نمطاً، و5 مراجع لكل نمط).
**توصيات التعلّم من الإخفاقات (B91):** تُشتق كل توصية من نمط متكرر (مهارة + أداة + سبب الفشل) بقواعد ثابتة دون نموذج: نصيحة حسب السبب، ودليلها (العدد والتأثير وآخر ظهور والمعدل)، ومراجع السجلات الأصلية التي استندت إليها (`failure_ids` و`sources`)، ومفتاحها `key` بالشكل `مهارة|أداة|سبب` (0 = بلا مهارة). `GET /failures/recommendations` (`?task=...`) يعرضها. يسترجع مخطط المهام التوصيات ذات الصلة قبل اعتماد الخطة (رسالة نظام `RECOMMENDATIONS`، وحقل `recommendations` في المهمة وفي تشغيل المهارة). هي إرشادية فقط (`blocking` دائماً `false`): لا تمنع تنفيذاً، ولا تعدّل مهارة، ولا تحذف شيئاً من سجل الإخفاقات. **أثر التوصية:** يُسجَّل تلقائياً أثناء التنفيذ `avoided` (نُفّذت الأداة بنجاح بعد عرض التوصية) أو `repeated` (فشلت بالسبب نفسه)، وهي ملاحظة وليست إثباتاً للسببية؛ ويسجّل المستخدم رأيه بـ `POST /failures/recommendations/feedback` (`{"key": "...", "outcome": "helped|not_helped", "task_id": "...", "note": "..."}`). يظهر الملخص في `feedback` لكل توصية (`effectiveness` معلومة فقط ولا تُخفي توصية). يُخزَّن الأثر في جدول إضافي صغير `failure_recommendation_feedback` مفتاحه من سجل الإخفاقات نفسه.
**حلقة التعلّم من نتائج التنفيذ (B92):** عند انتهاء مهمة (`done`/`failed`) أو تشغيل مهارة تُربط كل توصية عُرضت فيها بنتيجة تنفيذ أداتها المسجَّلة، في جدول إضافي للإلحاق فقط `recommendation_outcomes`. الحكم يُستمدّ من الخطوات المسجَّلة ولا يُفترض النجاح: `succeeded` (آخر تنفيذ للأداة نجح)، `failed_same` (فشل بالسبب نفسه)، `failed_other` و`rejected` و`not_exercised` (لا تُحسب لها ولا عليها). مهمة قالت «تم» وفشلت أداتها تُسجَّل فاشلة. **الموثوقية** تُحسب من السجل عند كل قراءة (نافذة آخر 10 أدلة، من أحكام التنفيذ ومن تسجيل المستخدم `helped`/`not_helped` دون ملاحظات `avoided`/`repeated` التلقائية كي لا تُحسب مرتين): `untested` و`experimental` (< 3) و`unreliable` و`unstable` و`reliable` و`proven`، وتظهر في `track_record` لكل توصية. **الاسترجاع قبل التخطيط:** يسترجع مخطط المهام أفضل التوصيات المجرَّبة ذات الصلة (`reliable` أو `proven` فقط) برسالة نظام `BEST TRIED RECOMMENDATIONS` وحقل `tried_recommendations` في المهمة وفي تشغيل المهارة، وتعرضها `GET /failures/recommendations/tried` (`?task=...`)؛ ويعرض `GET /failures/recommendations/outcomes` (`?key=...`) سجل النتائج للمراجعة. كل ذلك إرشادي: لا يمنع مهمة ولا يعدّل مهارة، ولا يُخفي بقية التوصيات، ولا يلمس سجل الإخفاقات ولا التجارب. النجاح المسجَّل ارتباط ملاحظ وليس إثباتاً للسببية.
**مقترحات تحسين المهارات (B93):** تُكتشف المهارات (خطط JSON قابلة للتنفيذ) التي يتكرر فيها الإخفاق نفسه (خطوة + أداة + سبب معروف) في إصدارها الحالي وفي تشغيلين مختلفين فأكثر، رغم وجود توصية مجرَّبة (`reliable` أو `proven`) للأداة والسبب نفسيهما: `GET /skill-proposals/candidates` (قراءة فقط). `POST /skill-proposals/generate` (`{"skill_id": ...}` اختياري) يحفظ لكل مهارة مرشَّحة **مقترحاً غير نشط** (`pending`) في جدول إضافي `skill_proposals`: نص مرشَّح كامل لا يظهر في `skills` ولا في `skill_versions` ولا يستخدمه المحدِّد أو المشغّل أو الوكيل، مع أسباب التغيير (`reason`) ومراجع الأدلة (`evidence`: أرقام الإخفاقات والتجارب والتشغيلات، والتوصية المجرَّبة ونتائجها ومصادرها). التغيير المقترح محافظ وثابت القواعد: إضافة ملاحظة `note` قصيرة بنصيحة التوصية المجرَّبة إلى الخطوة الفاشلة (تظهر للمستخدم عند الموافقة على الخطوة وفي خطة الوكيل)، دون اختراع وسائط أو أدوات أو خطوات. **المراجعة:** `GET /skill-proposals` (`?skill_id=&status=`) و`GET /skill-proposals/{id}`؛ `POST /skill-proposals/{id}/accept` (`{"note": ...}`) ينشئ إصداراً جديداً نشطاً عبر `SkillQuality.improve` نفسها (الإصدار السابق يبقى مخزَّناً)؛ `POST /skill-proposals/{id}/reject` لا يمسّ المهارة ولا يُعاد إنشاء المقترح نفسه. لا تُستبدل المهارة النشطة إلا بالقبول، وإن تغيّرت المهارة بعد إنشاء المقترح يصير `superseded` ولا يُطبَّق. **الرجوع:** `POST /skills/{id}/rollback` (`{"version": n, "reason": "..."}`) ينشئ إصداراً جديداً بنصّ الإصدار القديم ولا يُحذف أي إصدار. لا يُنشأ أي مقترح تلقائياً أثناء التشغيل.

**اعتماد المقترحات وتفعيلها والرجوع عنها (B94):** فوق B93 نفسها ودون نظام موازٍ. `GET /skill-proposals/{id}/validation` (قراءة فقط) يفحص سلامة المقترح واكتمال خطواته ومتطلباته: خطة JSON صالحة وبحد الحجم، كل خطوة محفوظة بأداتها ووسائطها (الفرق ملاحظات فقط)، والتغييرات المعلنة تطابق النص، ووجود مصدر التحسين (إخفاقات وتوصية مجرَّبة)، وأن المهارة لم تتغيّر منذ بُني المقترح، وأن الأدوات متصلة في سجل الأدوات الحالي ووسائطها تامّة. `POST /skill-proposals/{id}/accept` صار يتطلب `{"confirm": true, "note": "..."}` (موافقة المستخدم الصريحة، وإلا 400)، ويعيد التحقق ويرفض بـ 409 عند أي فشل، ثم يفعّل الإصدار الجديد في **معاملة واحدة** بقفل كتابة (إعادة فحص، إنشاء الإصدار، قراءة مرتدة، تحديث المقترح، تسجيل التفعيل)؛ أي إخفاق يُلغيها كلها فتبقى المهارة النشطة والإصدار السابق كما كانا، وتشغيل جارٍ يحتفظ بنسخته من الخطة. **سجل التفعيل:** جدول إضافي `skill_activations` ( `GET /skills/{id}/activations`) فيه الإصدار السابق والجديد والمقترح ومصدر التحسين (الأدلة) وملاحظة الموافقة ووقت الموافقة ووقت التفعيل وبصمة النص وحالة التفعيل (`active` أو `replaced` أو `rolled_back`). **الرجوع عند الفشل:** `GET /skills/{id}/activation-health` يبيّن هل فشل الإصدار المفعَّل أثناء الاستخدام (مستوى `unreliable` من سجل التشغيل بقواعد B83: ثلاثة تشغيلات محسوبة فأكثر)، و`POST /skills/{id}/rollback-failed` (`{"reason": "..."}`) يرجع إلى الإصدار الذي كان قبل التفعيل بإنشاء إصدار جديد بنصّه ويسجّله؛ ويُرفض إن لم يفشل الإصدار فعلاً. `POST /skills/{id}/rollback` يُسجَّل في السجل نفسه. لا اعتماد ولا تفعيل ولا رجوع تلقائياً، ولا يُحذف أي إصدار أو سجل تشغيل.

**تاريخ تطور المهارات ومقارنة إصداراتها (B95):** قراءة فقط ودون جدول جديد: السجل التاريخي يُشتق عند الطلب من الجداول القائمة (`skill_versions` و`skill_proposals` و`skill_activations` و`skill_run_log` و`execution_failures` و`experiences` و`recommendation_outcomes`) فلا يختلف عنها أبداً. `GET /skills/{id}/history` (`?limit=`) يعيد إصدارات المهارة (الأقدم أولاً) لكل منها: أصله (`initial` أو `proposal` أو `rollback` أو `manual`)، وتفعيله وموافقته، وما أدّى إليه كما سُجّل (الإخفاقات والتجارب والتشغيلات والتوصيات التي بُني عليها المقترح، أو مصدر الرجوع)، ونتائج تشغيله الفعلية (تشغيلات ونسب نجاح وموثوقية وبؤر الإخفاق والإخفاقات والتجارب المسجّلة عليه وأثر التوصيات)، و`same_text_as` عند تطابق نصه مع إصدار سابق؛ ثم المقترحات (ومنها غير المفعَّلة) وخطاً زمنياً بالأحداث. `GET /skills/{id}/compare` يقارن الإصدارات من `skill_run_log` وحده ولا يسمّي إصداراً «أفضل» إلا بدليل: ثلاثة تشغيلات محسوبة فأكثر لإصدارين وفرق في نسبة النجاح لا يقل عن 0.15، وإلا الحكم `insufficient_evidence` أو `no_clear_best`؛ والتشغيل الذي أوقفه المستخدم لا يُحسب. `GET /skills/{id}/evolution` يعيد ملخص التطور المضغوط نفسه الذي يصل إلى العقل: محدِّد المهارات يضيفه إلى حقل `evolution` لكل مهارة مختارة أو بديلة، وتخطيط الوكيل يضيف نصه قبل خطوات المهارة. الملخص معلومة فقط: لا يدخل في درجة الاختيار ولا ترتيبه ولا رفضه، ولا يغيّر التفعيل ولا الموافقة ولا الرجوع.
**حلقة التعلّم والتحسين المستمر للمهارات (B96):** فوق B93–B95 نفسها (الملف `backend/app/agent/skill_learning.py`) دون نظام موازٍ، وبجدولين إضافيين فقط: `skill_step_timings` (زمن تنفيذ كل خطوة فعلاً، يسجّله المشغّل) و`skill_evaluations` (نتائج التقييم، إلحاق فقط). **1. التحليل:** `GET /skills/{id}/performance` يعيد نقاط القوة والضعف لكل خطوة في الإصدار الحالي من التشغيلات المسجّلة: قوية (تشغيلان فأكثر دون إخفاق)، ضعيفة (إخفاقان فأكثر أو نصف مرات الوصول)، بطيئة (متوسط ≥ 5000 مللي ثانية في ثلاث قياسات ناجحة فأكثر)، وإلا `unproven`؛ لا يُستنتج شيء دون تشغيلات كافية. **2. الفرص:** `GET /skills/{id}/opportunities` (قراءة فقط): `repeated_failure` (الإخفاق نفسه في تشغيلين مختلفين فأكثر، دون اشتراط توصية مجرَّبة بخلاف B93)، `ineffective_note` (إخفاق مستمر رغم وجود ملاحظة تحسين سابقة)، `slow_step`. **3. الاقتراح:** مقترح **غير نشط** في جدول `skill_proposals` نفسه (ويمرّ بـ `validation` و`accept` نفسيهما)، والتعديل ملاحظة على الخطوة من **قوالب ثابتة** فقط؛ لا يُولَّد نص ولا كود ولا وسائط ولا أدوات ولا خطوات. **4. التقييم:** `POST /skill-proposals/{id}/evaluate` يسجّل الحكم والأدلة ودرجة الثقة. قبل التفعيل (`pre_activation`): يُقارَن الأساس الفعلي بدروس سابقة للقالب نفسه (`supported` أو `unsupported` أو `unproven`) وثقته لا تتجاوز 0.5 لأن النص لم يُشغَّل بعد. بعد تفعيل المستخدم (`post_activation`): مقارنة تشغيلات الإصدار الجديد بالأساس (فرق نسبة النجاح وفرق إخفاق الخطوة المستهدفة أو زمنها) والحكم `improved` أو `declined` أو `no_clear_difference` أو `insufficient_evidence` (أقل من ثلاثة تشغيلات محسوبة)، والثقة = 0.7×حجم العيّنة + 0.3×قوة الفرق (وسقفها 0.3 عند نقص الأدلة). `GET /skill-evaluations` يعرض السجل. **5. حلقة التعلّم:** `GET /skill-learning/lessons` يجمّع من آخر تقييم بعد التفعيل لكل مقترح عدد مرات التحسّن والتراجع لكل (أداة، سبب، قالب)؛ فالقالب المرفوض أو الذي لم يحسّن في الخطوة نفسها لا يُقترح عليها ثانية (ويُستبدل القالب غير النافع بالتالي لا يُكدَّس)، والأفضل سجلاً يُفضَّل. `POST /skills/{id}/learning/cycle` دورة صريحة (تحليل ← فرص ← مقترحات ← تقييمات) تعيد `activated: false` دائماً. لا تغيير لأوزان أي نموذج، ولا تنفيذ كود مولّد، ولا تفعيل ولا رفض ولا رجوع تلقائياً (التفعيل `accept` بـ `confirm=true` فقط)، ولا يُحذف إصدار أو سجل، ولا يعمل شيء من تلقاء نفسه. تعديلان صغيران في الموجود: `validate` يقبل مصدراً من حلقة التعلّم (فرص مسجّلة) إلى جانب شرط B93، والمشغّل يسجّل زمن كل خطوة.
**مكتبة الإجراءات: الذاكرة الإجرائية القابلة لإعادة الاستخدام (B97):** الملف `backend/app/agent/procedure_library.py` فوق المهارات والتجارب ومحرك المهام الحاليين دون نظام موازٍ، وبجدولين إضافيين فقط: `procedures` (النمط، لا يُحذف منه شيء) و`procedure_sources` (إلحاق فقط: التشغيل والمهارة وإصدارها والتجربة ونتيجته المرصودة). **1. الاستخراج:** `POST /procedures/extract` (`{"skill_id": اختياري}`، صريح ومتكرر بلا أثر) يقرأ نص **الإصدار الذي شُغّل فعلاً** من كل تشغيل محسوب لم يُعالَج، وينشئ نمطاً من تشغيل ناجح كلياً بخطوتين فأكثر فقط؛ التشغيل الفاشل لنمط موجود يُسجَّل نتيجةً مرصودة عليه ولا يُنشئ نمطاً، والموقوف من المستخدم لا يُحسب، والمهارة النصية لا تُستخرج. **2. التعميم:** كل قيمة نصية أو رقمية في الوسائط تصير **مدخلاً** مسمّى (القيمة نفسها في عدة خطوات = مدخل واحد) ولا تُحفظ القيمة الأصلية أبداً، فيتطابق النمط عبر مهام مختلفة ببصمة واحدة (أدوات + شكل الوسائط + ترابط المدخلات)؛ ويُستخرج لكل نمط المدخلات والشروط (الأدوات المطلوبة) والمخرجات والاعتماديات (الأدوات وخطوة تعتمد على سابقة تشاركها مدخلاً). الملاحظات تُنقّى من الأسرار وتُحذف إن بدت سراً. **3. المكتبة:** `GET /procedures` و`GET /procedures/{id}` (بمصادره وسجل نتائجه المرصودة) و`GET /skills/{id}/procedures`، و`POST /procedures/{id}/archive` (`{"archived": true|false}`) أرشفة قابلة للعكس لا حذف؛ والمراجع تبقى حتى لو حُذفت المهارة أو التجربة. **4. الاسترجاع:** `GET /procedures/search?goal=&context=` (قراءة فقط): `0.60 مطابقة هدف + 0.10 سياق + 0.30 سجل نتائج مُمَلَّس`، ويُرفض النمط إن نقصت أداة من الأدوات المتاحة الآن أو صار `unreliable` بقاعدة B83 من نتائجه، ويُعلَّم `stale` بعد 90 يوماً دون نجاح، وعند عدم المناسب يقول `no_match` صراحة. **5. الاستخدام:** مخطط المهام يعرض أفضل نمطين على النموذج **اقتراحاً فقط** (`procedures` في نتيجة المهمة)، فيركّب خطته بنفسه وكل خطوة أداة عادية تمر بالقواعد نفسها: الأدوات من مستوى `execute` تُجهَّز ولا تُنفَّذ إلا بموافقة المستخدم. و`POST /procedures/{id}/compose` (`{"bindings": {...}}`) يركّب خطة مهارة من مدخلات المستخدم ويفحصها بـ `check_plan` مقابل سجل الأدوات الحالي ويعيد الخطوات التي تحتاج موافقة **دون تنفيذ شيء**؛ وتُرفض القيمة التي تبدو سراً. **القيود:** النجاح السابق ملاحظة مرصودة لا ضمان (كل مخرجات الاسترجاع تحمل `guarantee: false` وتنبيهاً)؛ لا أسرار في النمط ولا المدخلات؛ لا كود يُولَّد أو يُنفَّذ (القوالب بيانات تسمّي أدوات مسجّلة)؛ لا يُحذف شيء من التجارب أو المهارات أو الأنماط؛ ولا يعمل شيء من تلقاء نفسه. المنفّذ يقبل `procedures=None` افتراضياً فيبقى سلوكه كما كان.
**الخطط المركّبة: تقسيم الهدف وتركيب خطة موحّدة وإدارة تنفيذها (B98):** الملف `backend/app/agent/composite_planner.py` فوق المحدِّد (B84) ومكتبة الإجراءات (B97) و`SkillRunner` نفسه (B83–B86)، دون محرك تنفيذ أو موافقات جديدة، وبجدولين إضافيين فقط: `composite_plans` و`composite_subtasks`. **1. التحليل:** `POST /composite-plans/analyze` (قراءة فقط) يقسّم الهدف بقواعد ثابتة بلا نموذج: «ثم» و«بعدها» و`then` و`after that` والترقيم (1. 2.) تجعل المهمة تعتمد على السابقة، و`;` أو سطر جديد مهام مستقلة؛ أو مهام يحدّدها المستخدم (`subtasks` مع `depends_on` و`bindings` وتثبيت `skill_id` أو `procedure_id`). الحد الأقصى 6 مهام، ويُرفض الاعتماد الدائري. **2. الاختيار:** `POST /composite-plans` لكل مهمة فرعية مرشحون من المهارات القابلة للتنفيذ (المحدِّد يرفض غير الموثوق وما تنقصه أداة) ومن الإجراءات (لا تصلح إلا بمدخلات المستخدم `bindings`، وإلا يُذكر ما ينقص في `needs_input`)، والترتيب بدرجة المصدر ± 0.15 بحسب نتائجه السابقة داخل خطط مركّبة. مهمة بلا مصدر `unmatched` تمنع الاعتماد. **3. التركيب:** تُفحص كل خطة فرعية بـ `check_plan` مقابل الأدوات المتاحة الآن، ويُفحص عدم الدوران ووجود مخرجات لما يعتمد عليه غيره وحدّ 40 خطوة، وتُعرض الخطوات التي تحتاج موافقة. **لا تُمرَّر نتائج الأدوات تلقائياً إلى وسائط خطوات لاحقة** (بيانات غير موثوقة)، والمدخلات من المستخدم فقط مع تنبيه إن اختلف مدخل بالاسم نفسه بين مهمتين متعلقتين. تُحفظ مسودة `draft` غير نشطة. **4. الإدارة:** `POST /composite-plans/{id}/approve` بـ `confirm=true` صراحةً (يعيد الفحص كاملاً وينشئ للإجراءات مهارة بنص الخطة المعتمدة)، و`POST .../advance` يشغّل المهام الجاهزة واحدة بعد أخرى حتى موافقة مطلوبة أو فشل أو انتهاء، ولا تبدأ مهمة إلا إذا كانت خطواتها المعتمدة هي نفسها في المهارة الآن، والمنتهية لا تُعاد، والمطالبة بالمهمة ذرّية فلا تبدأ مرتين. موافقة كل خطوة تغيّر شيئاً بنقطة `/skill-runs/{id}/confirm` الموجودة (لا تتجاوزها الخطة). الفشل يحجب التابعين فقط وتكمل المستقلة (`partial`). `POST .../subtasks/{idx}/retry` يستأنف التشغيل القائم دون تكرار خطواته الناجحة؛ وإن ضاع التشغيل بإعادة تشغيل الخادم (حالته `interrupted`) فيبدأ جديداً، وقد تُعاد خطوات القراءة، أما خطوة سبق أن نجحت وتحتاج موافقة فلا تُعاد إلا بـ `acknowledge_repeat=true` وبموافقة جديدة. الحالة محفوظة في SQLite وتُطابَق مع التشغيلات عند كل قراءة. `POST .../cancel` يوقف أي بدء جديد. **5. التعلّم:** عند انتهاء الخطة يُسجَّل `outcome` (النتيجة والمنجَز والإخفاقات وأسبابها منقّاة من الأسرار) ويُشغَّل استخراج مكتبة الإجراءات صراحةً فتصير التشغيلات الجديدة أدلة على الأنماط؛ و`GET /composite-lessons` يعرض نتائج كل مصدر (مهارة أو إجراء) داخل الخطط، وتظهر في `prior` خطط سابقة مشابهة الهدف معلومةً فقط. النجاح السابق ملاحظة لا ضمان. **القيود:** لا خطوة تُنفَّذ قبل `approve` الصريح ولا موافقة تُتجاوز، ولا كود يُولَّد أو يُنفَّذ (الخطوات بيانات تسمّي أدوات مسجّلة)، ولا حذف لمهارة أو تجربة أو إجراء أو سجل، ولا يعمل شيء من تلقاء نفسه. تشغيلات الذاكرة (`RunStore`) لا تبقى بعد إعادة التشغيل كما كان سابقاً، لكن حالة الخطة تبقى.
**اكتشاف نقص المهارات ومسودات المهارات الجديدة (B99):** الملف `backend/app/agent/skill_drafts.py` فوق المحدِّد (B84) ومكتبة الإجراءات (B97) وتقسيم الأهداف (B98) و`check_plan` ومخزن المهارات بإصداراته، وبجدولين إضافيين فقط: `skill_drafts` (المسودة) و`skill_draft_events` (سجل إلحاق فقط، وفيه لقطة التعريف قبل كل تعديل). **المسودة ليست مهارة:** جدولها منفصل فلا يراها المحدِّد ولا المنفّذ ولا المشغّل، ولا تُنشأ مهارة إلا عند `accept` الصريح. **1. الاكتشاف:** `POST /skill-gaps` (`{"task": ...}` أو `{"plan_id": ...}` للمهام الفرعية غير المطابقة في خطة مركّبة؛ قراءة فقط) يقسّم الهدف، ولكل مهمة فرعية يعدّد القدرات = **الأدوات المسجّلة فعلاً** التي تتقاطع مع كلماتها، والمهارات والإجراءات المطابقة؛ وما لا تقابله أداة يظهر في `unmapped_terms` ولا يُفترض له وجود. **2. تحليل الفجوة:** كل مهمة فرعية في فئة: `covered` (مهارة قابلة للتنفيذ أو إجراء: يُعاد استخدامه)، `improve_existing` (موجودة لكن غير موثوقة: تُحسَّن بمسار مقترحات التحسين لا تُكرَّر)، `partial` (مهارة نصية فقط)، `missing` (لا شيء والأدوات موجودة)، `blocked` (تنقص أداة أو لا أداة تقابلها: لا مسودة وتُسجَّل المتطلبات غير المحققة). **3. الاقتراح:** `POST /skill-drafts` ينشئ مسودة غير نشطة للفئتين `missing` و`partial` فقط، بقواعد ثابتة بلا نموذج: الهدف، والمدخلات (المعاملات المطلوبة فعلاً لكل أداة)، والمخرجات، والخطوات (حتى 3 أدوات مطابقة، القراءة قبل ما يغيّر شيئاً)، والشروط (الأدوات المطلوبة والخطوات التي تحتاج موافقة). لا يُختلق أداة ولا معامل، والمسودة نقطة بداية يعدّلها المستخدم؛ والمسودة المرفوضة لا تُقترح ثانية. **4. التحقق:** `POST /skill-drafts/{id}/validate` يفحص اكتمال التعريف، وتوفر كل أداة الآن، وسلامة الوسائط (`check_plan` بقيم عيّنة دون تنفيذ)، واتساق المدخلات، وغياب الأسرار، وعدم تعارض الاسم مع مهارة موجودة (لأن `add_skill` يحدّث الموجودة)، وتنبيهاً إن وُجدت مهارة مشابهة، وحدّ الخطوات، ويعرض الصلاحيات (مستوى كل أداة والخطوات التي ستحتاج موافقة عند كل تشغيل)، ويسجّل غير المحقق في `requirements` (مانع أو غير مانع). **5. الدورة:** `GET /skill-drafts/{id}` حزمة المراجعة (التعريف والمتطلبات والمرحلة والسجل والمهمة أو الخطة التي كشفت الحاجة)، و`.../comment` و`.../revise` (كل تعديل يرفع `revision` ويحفظ السابق كاملاً ويُبطل التحقق والاختبار)، و`.../test` تجربة جافة بقيم المستخدم تعرض ما **كان** سيُنفَّذ ولا تستدعي أي أداة ولا تثبت نجاح التنفيذ، و`.../accept` بـ `confirm=true` وقيم المدخلات (يشترط تحققاً واختباراً ناجحين للتعديل الأخير، ويعيد التحقق لحظة القبول، وينشئ مهارة جديدة بقيمه ولا يستبدل مهارة موجودة)، و`.../reject` (يبقى السجل ويُحجب إعادة الاقتراح). بعد القبول تعمل المهارة بالمشغّل والموافقات المعتادة. **القيود:** لا ادّعاء بقدرة أو أداة غير مسجّلة، ولا تفعيل تلقائي، ولا كود يُولَّد أو يُنفَّذ، ولا تغيير لمهارة أو إجراء موجود، ولا حذف. تعديل صغير في الموجود: دالة `build_plan` في `procedure_library.py` صارت مشتركة بين `compose` والمسودات (السلوك نفسه).
`GET/POST /providers` · `GET /providers/kinds` · `GET/PATCH/DELETE /providers/{name}` · `POST /providers/{name}/default` (إدارة مزودي الذكاء الاصطناعي، B105؛ انظر قسم «مزودو الذكاء الاصطناعي»).
`GET /connectivity` · `POST /connectivity/check` · `GET /provider-health` · `POST /provider-health/check` · `GET /provider-health/{name}` · `POST /provider-health/{name}/check` (مراقبة الاتصال وصحة المزودين، B106؛ انظر قسم «مراقبة الاتصال وصحة المزودين»).
Every write (commit, branch, PR, deploy, tests) is only prepared and runs
after `confirm`.

## Deploy

1. Render: set the variables above, start command `uvicorn main:app --host 0.0.0.0 --port $PORT` inside `backend/`.
2. Render's disk is erased on every restart/deploy (and when a free service sleeps). The app now restores your data from the phone's copy, but for a server that keeps its own data add a Render persistent disk (paid) and set `IDRICI_DB_PATH` to a path on it, e.g. `/var/data/idrici.db`. The startup log prints `STORAGE: <path> holds N conversations`.
3. GitHub: add secret `IDRICI_API_KEY`; the `Build Android` workflow builds the APK artifact.
4. Run tests: `pip install -e .[dev] && python -m pytest`.

## اختيار مزود الذكاء الاصطناعي لكل طلب (B107 — الجزء 1)

محرك مركزي يجيب: أي مزود يخدم هذا الطلب الآن؟ فوق سجل B105 وحالة التوفر في B106
دون تكرار وظائفهما. الشيفرة في `backend/app/providers/router.py`، و`get_provider()`
في `main.py` يمرّ به.

**ترتيب القرار:** (1) اسم صريح يُحترم · (2) `IDRICI_PROVIDER` كما في B105 ·
(3) اختيار تلقائي بين **كل** المزودين المسجَّلين ديناميكياً (لا حصر في Groq وGemini).

**المطابقة قبل الاختيار:** النص مطلوب دائماً؛ و`vision` و`tools` لكل منهما حاجة
`none` أو `preferred` (يُفضَّل من يدعمها ولا يُرفض غيره) أو `required` (من لا يدعمها
يُستبعد). تعارض قدرة مطلوبة مع مزود محدَّد صراحةً أو بـ `IDRICI_PROVIDER` يُرفض
برسالة ولا يُستبدل بمزود آخر بصمت.

**الأولوية وإعدادات المستخدم:** مفتاح الترتيب
`(فئة التوفر، قدرات مفضَّلة ناقصة، ليس الافتراضي، الأولوية، الاسم)`. المزود
الافتراضي المحفوظ (Groq في البداية) يسبق غيره داخل الفئة نفسها، و`priority` في
`options` المزود (0–1000، **الأصغر أولاً**، الافتراضي 100) يرتّب البقية:
`PATCH /providers/acme` بـ `{"options": {"priority": 10}}`. المعطَّل وناقص الإعداد لا
يُختاران تلقائياً.

**حالة التوفر (B106):** تُقرأ بلا اتصال. `available` و`unknown` فئة واحدة (غياب
الفحص ليس عطلاً)، ثم `limited` (حدّ/حصة)، ثم `unavailable`. إن لم يبقَ إلا مزودات
سيئة الحالة اختير أفضلها وعُلِّم `degraded` مع تحذير بدل حجب كل الطلبات.

**المعاينة:** `GET /provider-routing?vision=required&tools=none&provider=` تعيد
المختار وسببه وقرار كل مزود (سبب الاستبعاد وفئة التوفر والأولوية) دون أي سر ودون
أي طلب شبكة.

**ما ليس في هذا الجزء:** انتقال احتياطي بعد فشل طلب، إعادة المحاولة، العمل دون
إنترنت. المحرك يختار قبل الطلب فقط.

الحالة: **IMPLEMENTED AND TESTED** على مستوى الوحدة (`tests/test_provider_router.py`،
59 اختباراً بـ unittest)؛ مسار المعاينة **NOT VERIFIED** على خادم حقيقي (جرى فحص
الربط ببدائل مؤقتة فقط). **لم يُجرَّب** مع Groq أو Gemini الحقيقيين. لا جداول
جديدة. غير مربوط بواجهة التطبيق.

## اكتشاف فشل طلبات المزودين (B108)

يجيب: ماذا حدث للطلب الذي أُرسل فعلاً إلى المزود؟ نجاح، أو فشل بفئة وسبب. الشيفرة في
`backend/app/providers/call_outcome.py`.

**نقطة التنفيذ:** كل الطلبات تمرّ بـ `ProviderAdapter.generate`. كانت الأخطاء تُلتقط في
ثلاثة مواضع استدعاء (`/chat` في `main.py` وحلقة الوكيل في `agent/core.py` والتعلّم
التلقائي في `agent/learning.py`) دون تصنيف. صارت تمرّ بـ `tracked_generate` الذي يتصرف
كـ `generate` تماماً (يعيد الرد أو يرفع **الاستثناء الأصلي نفسه**) ويسجّل النتيجة قبل ذلك.

**الفئات:**

| الفئة | متى |
|---|---|
| `connection` | تعذّر الوصول: DNS أو رفض الاتصال أو TLS أو انقطاع الشبكة |
| `timeout` | انتهت المهلة (وHTTP 408) |
| `rate_limit` | حدّ استخدام أو حصة (HTTP 429 و402) مع `retry_after_seconds` إن أرسله المزود |
| `api_error` | ردّ المزود بخطأ API: أي حالة HTTP أخرى، أو ردّ ناجح بلا محتوى |
| `unknown` | استثناء بلا بيانات تصنيف (إعداد ناقص مثلاً) |

التصنيف بنوع الاستثناء ورمز الحالة فقط، **لا بنص الرسالة**، فلا يتسرب جسم رد المزود ولا
المفاتيح إلى `CallOutcome.to_dict()`. تستطيع المحوّلات التصريح بالفئة بـ
`ProviderError.failure_kind` حين لا يكفي رمز HTTP.

**للمحرك:** `ProviderRouter` يقدّم `execute(selection_or_adapter, messages)` (يعيد
`CallOutcome` دون رفع أخطاء المزود) و`last_outcome(name)` و`call_status(name)` (success
أو failed مع الفئة والسبب أو none) و`record_outcome(outcome)`. النتائج في سجل في الذاكرة
(`OutcomeLog`، آخر 200 نتيجة) لا في قاعدة البيانات.

**ما ليس في هذا الجزء:** اختيار مزود بديل، إعادة المحاولة، تغيير ترتيب `select` بعد
الفشل، وربط النتائج بحالة التوفر المحفوظة في B106 (`record_call_failure` القائم لم
يُستدعَ بعد). `select` لا يقرأ النتائج ولم يتغير سلوكه.

اختبارات: `cd backend && python3 -m unittest tests.test_call_outcome -v`

## اختيار المزود البديل عند الفشل (B109)

بعد أن يسجّل B108 فشل طلب، يجيب المحرك: أي مزود آخر يصلح لاستلامه؟ الشيفرة في
`backend/app/providers/fallback.py` (النتيجة وأسبابها) و`ProviderRouter.fallback_for` في
`router.py` (الاختيار)، فوق `evaluate_all` من B107 دون منطق موازٍ.

**القواعد:**
1. **اختيار المستخدم لا يُبدَّل:** المزود المحدَّد صراحةً أو بـ `IDRICI_PROVIDER` يعيد
   `pinned_by_user` ولا يُحوَّل الطلب إلى مزود آخر (بيانات المستخدم لا تذهب إلى مزود لم
   يوافق عليه). البديل لا يُبحث عنه إلا إن كان الاختيار الأصلي تلقائياً.
2. **أي مزود مسجَّل:** يُقرأ السجل لحظة الفشل (أي نوع محوّل وأي صف إعدادات)، دون قائمة
   ثابتة. المعطَّل وناقص الإعداد وغير المسجَّل نوعه لا يُختارون.
3. **القدرات:** من تنقصه قدرة `required` (نص أو صور أو أدوات) يُستبعد؛ و`preferred` يُرتّب
   ويظهر تحذيراً («سيُتجاهل المرفق»).
4. **المزود الفاشل لا يُختار بديلاً لنفسه**، ومن حالته `limited` أو `unavailable` (B106)
   لا يُختار؛ `available` و`unknown` متاحان.
5. **الترتيب:** مفتاح B107 نفسه — المزود الافتراضي المحفوظ (Groq في البداية) أولاً، ثم
   `priority` من إعدادات المستخدم (الأصغر أولاً)، ثم الاسم.

**الواجهة:** `fallback_for(selection, outcome)` يعيد `FallbackSelection` (`found` و`name`
و`adapter` و`reason_code` من `selected|pinned_by_user|not_a_failure|no_alternative`
والتحذيرات وقرار كل مزود). `execute_planned(selection, messages)` ينفّذ الطلب مرة واحدة
ويعيد `(CallOutcome, FallbackSelection|None)`. `to_dict()` آمن: بلا محوّل ولا مفتاح ولا
نص خطأ.

**ما ليس في هذا الجزء:** إعادة المحاولة على البديل (لا يُرسَل إليه أي طلب)، ومنع تكرار
اختيار مزود فاشل عبر طلبات متتالية، وربط نتائج الطلبات بحالة التوفر في B106، وتوصيل
`fallback_for` بمسار `/chat` والوكيل (مواضع الاستدعاء تستعمل `tracked_generate` ولا
تمسك المحرك بعد).

اختبارات: `cd backend && python3 -m unittest tests.test_provider_fallback -v`

## إعادة المحاولة الآمنة بعد فشل المزود (B110)

بعد أن يكتشف B108 الفشل ويختار B109 البديل، تجيب هذه الوحدة: هل يجوز إعادة الطلب؟ وكم مرة؟
وعلى أي مزود؟ الشيفرة في `backend/app/providers/retry.py` والواجهة
`ProviderRouter.execute_with_retry(selection, messages, request_id=..., task_id=..., safety=...)`.

**الضبط** (المتغيرات اختيارية، والقيمة غير الصالحة تُهمَل): `IDRICI_RETRY_MAX_RETRIES`
(الإعادات بعد المحاولة الأولى، الافتراضي 2، من 0 إلى 10؛ `0` يعطّل الإعادة)،
`IDRICI_RETRY_DEADLINE_SECONDS` (المهلة الكلية، 90)، `IDRICI_RETRY_ATTEMPT_TIMEOUT_SECONDS`
(مهلة المحاولة الواحدة، بلا افتراضي)، `IDRICI_RETRY_BACKOFF_SECONDS` (0.5)،
`IDRICI_RETRY_MAX_WAIT_SECONDS` (أطول انتظار لحدّ الاستخدام، 30). أو تمرير `RetryPolicy` صراحةً.

**القواعد:**
1. **معرّف فريد للطلب:** يُعاد استعمال المعرّف نفسه لإعادة تقديم الطلب المنطقي. نجح من قبل ←
   يُعاد الردّ المحفوظ **دون إرسال**؛ قيد التنفيذ ← يُرفض التقديم الثاني؛ فشل ← حسب صنف الأمان.
   عدد المحاولات تراكمي لكل معرّف فلا تتحول إعادة التقديم إلى حلقة.
2. **أخطاء لا تُعاد:** طلب غير صالح (4xx) ورفض صلاحيات (401/403/407) وخطأ غير مصنَّف. تتوقف
   المحاولات فوراً ولا يُجرَّب مزود آخر. القابل للإعادة: مهلة واتصال و429 و408 و425 وأخطاء
   خادم عابرة (500/502/503/504/520–524/529)؛ و402 يُنتقل عنه ولا يُعاد عليه.
3. **البديل ثم الإعادة:** يُجرَّب مزود بديل (B109) مستبعَداً من فشل في الطلب نفسه، وإلا تُعاد
   المحاولة على المزود نفسه بتراجع أُسّي. المزود الذي حدّده المستخدم صراحةً يُعاد عليه ولا يُستبدل.
4. **صنف الأمان `safety`:**

   | الصنف | السلوك |
   |---|---|
   | `read_only` (الافتراضي) | توليد بلا أثر جانبي: تُعاد المحاولة وفق القواعد أعلاه |
   | `side_effect` | لا يُكرَّر طلب **قد يكون نُفِّذ** (مهلة، انقطاع بعد الإرسال، 5xx) إلا بعد أن يؤكد `verifier` أنه لم يُنفَّذ؛ إن أكد تنفيذه يُعاد ناتجه دون إرسال؛ إن لم يُعرف تتوقف (`outcome_unverified`). فشل «لم يُنفَّذ قطعاً» (429 ورفض الاتصال وDNS) يُعاد دون تحقق |
   | `sensitive` | **لا إعادة تلقائية أبداً**: محاولة واحدة ثم `manual_retry_required`، ولا بديل. الإعادة اليدوية بـ `approved=True` وتمنح محاولة واحدة لكل موافقة |
5. **حدود الاستخدام والمهل:** بعد 429 يُسجَّل موعد منع (`Retry-After` أو 5 ثوانٍ) فلا يُطلب المزود
   قبله حتى من طلبات أخرى؛ يُنتقل إلى بديل أو يُنتظر بما لا يتجاوز `max_wait_seconds` ولا المهلة
   الكلية، وإلا يتوقف الطلب (`rate_limited_wait_too_long`).
6. **السجل لمحرك المهام:** كل محاولة (رقمها، المزود، النتيجة، الفئة، رمز HTTP، المدة، الانتظار، القرار
   وسببه): `router.retry_status(request_id)` و`retry_status_for_task(task_id)` و`recent_retries()`
   وعبر HTTP `GET /provider-retries?request_id=|task_id=`. الوصف آمن: بلا ردّ المزود ولا نص خطأ ولا مفتاح.

**ما ليس في هذا الجزء:** التوصيل بمسار `/chat` وحلقة الوكيل (ما زالا يستعملان `tracked_generate`)،
وإعادة تنفيذ أدوات الوكيل، والسجل الدائم (السجل في الذاكرة ويضيع بإعادة تشغيل الخادم)، والعمل
دون إنترنت.

اختبارات: `cd backend && python3 -m unittest tests.test_provider_retry -v`

## تصنيف قدرة التنفيذ المحلي (B111)

`backend/app/agent/execution_locality.py` (`LocalityClassifier`) يجيب قبل التوجيه: هل تكفي الأدوات والمهارات والبيانات المتاحة **الآن** لتنفيذ المهمة محلياً دون إنترنت؟ قراءة فقط: لا ينفّذ شيئاً ولا يكتب ولا يرسل طلب شبكة، ولا جداول جديدة، ولا نظام تأجيل.

| الصنف | المعنى |
|---|---|
| `local` | مهارة أو إجراء كل أدواته محلية (`LOCAL_TOOLS`) ومدخلاته مكتملة، أو جواب من المعرفة المحلية لسؤال لا ينفَّذ فيه شيء |
| `api` | أداة شبكية (GitHub وRender…) أو نموذج لغوي من مزود API مسجَّل، أو لا مصدر محلياً موثوقاً |
| `mixed` | جزء محلي وجزء API: مهمتان فرعيتان مختلفتان، أو مهارة تجمع أدوات محلية وشبكية، أو طلب يذكر الإنترنت صراحةً بجانب جزء محلي |

**التحقق قبل `local`:** الأداة مسجَّلة ومتصلة (`check_plan`)، والمهارة/الإجراء موجود وخطته صالحة ومدخلاته مكتملة، وعنصر المعرفة المحلي موجود وغير متنازَع عليه. كل تحقق يظهر في `checks`، وأسباب الرفض في `blockers`.

**لا نموذج محلي مُدَّعى:** ما لا تغطيه مهارة ولا إجراء ولا معرفة يحتاج نموذجاً لغوياً، ويُعدّ محلياً فقط إن وُجد في سجل المزودين محوّل `local_only` حقيقي مفعَّل ومضبوط (`mock` للاختبار ولا يُعدّ نموذجاً). حالياً لا يوجد، فيُصنَّف `api` مع `local_model.installed = false`.

**لمحرك التوجيه:** `ProviderRouter.route_for(classification)` يقرر هل يلزم مزود (`provider_required`)؛ المهمة المحلية بلا مزود، وغيرها تُعاين المزود الذي كان سيُختار بلا طلب شبكة. كل مزودي API المسجَّلين يبقون مدعومين ديناميكياً. المسار: `POST /brain/locality` بجسم `{goal, bindings?, subtasks?}` يعيد `classification` و`routing`، وحالة الاتصال فيه آخر حالة محفوظة (B106).

## طابور المهام المؤجلة (B112)

`backend/app/agent/offline_queue.py` (`DeferredTaskQueue`) يحفظ محلياً المهام التي تحتاج إنترنت (الصنف `api` أو `mixed` من B111) لتُنفَّذ في مرحلة لاحقة. جدول `deferred_tasks` في قاعدة SQLite نفسها التي تستعملها الذاكرة، فتبقى المهام بعد إعادة تشغيل التطبيق.

```python
q = DeferredTaskQueue(store)                      # store = MemoryStore
r = q.enqueue(owner, "ابحث عن أخبار الطقس",
              classification=result,              # نتيجة LocalityClassifier.classify
              priority=70, request_id="req-123")  # كلاهما اختياري
r["duplicate"]            # True إن كان الطلب نفسه محفوظاً
q.list(owner, "pending")  # الأولوية الأكبر أولاً ثم الأقدم
q.peek_next(owner)        # التالية دون تغيير حالتها
q.cancel(owner, r["id"])
q.recover_interrupted(owner)   # بعد إعادة التشغيل: processing ← pending (يدوي)
```

| الحالة | المعنى | تنتقل إلى |
|---|---|---|
| `pending` | بانتظار التنفيذ | `processing`، `cancelled` |
| `processing` | قيد التنفيذ | `completed`، `failed`، `cancelled`، `pending` |
| `failed` | فشلت | `pending`، `cancelled` |
| `completed` / `cancelled` | نهائيتان | — |

- **منع التكرار:** `request_id` صريح يعيد السجل نفسه بأي حالة (ويُرفض إن استُعمل لمحتوى مختلف)؛ ودونه تُعاد المهمة النشطة المطابقة (النص المطبَّع + المدخلات + المهام الفرعية). بعد اكتمال المهمة أو إلغائها يُعدّ الطلب الجديد جديداً.
- **لا أسرار:** النص والمدخلات ومعرّف الطلب تُفحص (`looks_secret` و`sanitize_secrets`) وأي سرّ يُرفض قبل الكتابة؛ نص الخطأ يُنقّى.
- **لا تنفيذ تلقائياً:** لا مؤقّت ولا خيط ولا شبكة؛ `transition` تسجيل حالة فقط. الصنف `local` يُرفض لأنه لا يحتاج تأجيلاً. الاختبار: `cd backend && python3 -m unittest tests.test_offline_queue`.

## استئناف المهام المؤجلة (B113)

`backend/app/agent/task_resumer.py` (`DeferredTaskResumer`) يستأنف مهام طابور B112 بعد عودة الإنترنت.

```python
resumer = DeferredTaskResumer(store, router)          # router = ProviderRouter
report = await resumer.resume(owner)                  # دورة واحدة (تفحص الاتصال)
await resumer.run_once()                              # كل الملاك، فحص اتصال واحد
await resumer.watch(stop_event, interval=30)          # حلقة اختيارية (لا تبدأ وحدها)

queue.enqueue(owner, "لخّص النتائج", depends_on=[first["id"]], priority=70)
queue.approve(owner, task_id)                         # موافقة المهمة الحساسة
queue.requeue(owner, task_id)                         # استئناف متعثرة لاحقاً
```

لكل مهمة، قبل التنفيذ وبالترتيب (الأولوية الأكبر ثم الأقدم):

| الفحص | عند الفشل |
|---|---|
| اكتمال الاعتماديات (`depends_on`) | تبقى `pending` بسبب `dependency_pending/failed/cancelled` |
| موافقة المستخدم للمهمة `sensitive` (حذف، نشر، دفع…) | تبقى `pending` بسبب `needs_approval`؛ الموافقة تُستهلك بالحجز |
| مزود مسجَّل مفعَّل وقادر على حاجات المهمة (`router.select`، Groq افتراضي) | تبقى `pending` وتتوقف الدورة (`provider_unavailable`) |
| حجز ذرّي `pending ← processing` | المنجزة والملغاة والمحجوزة من غيرك لا تُنفَّذ أبداً |

بعد التنفيذ: `completed` مع النتيجة (منقّاة من الأسرار)، أو `failed` مع الخطأ ورمزه ودرجة اليقين. فشل لم يصل فيه الطلب (انقطاع اتصال، حدّ استخدام) يعيدها `pending`. المتعثرة لا تُعاد تلقائياً: `requeue` (حدّ أقصى 5 محاولات، وتأكيد صريح لعملية غير قراءة قد تكون نُفِّذت). إلغاء المستخدم أثناء التنفيذ يُهمل النتيجة.

- **حدود:** غير موصول بتشغيل الخادم؛ الـ`runner` الافتراضي لا يشغّل أدوات (تبقى مهام `needs_network_tools` معلَّقة حتى يُمرَّر `runner` لها). الاختبار: `cd backend && python3 -m unittest tests.test_task_resumer`.

## تعطيل معلومات مخ الوكيل (B120)

يمكن من لوحة «مخ الوكيل» تعطيل أي معلومة في أقسام المعرفة والتجارب والمهارات ثم إعادة تفعيلها. المعلومة المعطلة تبقى محفوظة كاملة، لكنها لا تدخل البحث ولا الاسترجاع ولا سياق الوكيل، وتظل معطلة بعد إعادة تشغيل التطبيق. العلامة محفوظة في `metadata` الموجود أصلاً (لا قاعدة ولا جدول جديد)، ولا يتغير الحذف النهائي. ذكريات الخادم وسجل التعلم والإعدادات بلا زر تعطيل لأنها لا تدعمه بأمان. التحقق: `python tools/check_brain_disable.py` (SQL فقط؛ لم يُشغَّل Dart).

## الحذف النهائي لمعلومات مخ الوكيل (B121)
- في أقسام المعرفة والتجارب والمهارات (بجانب «تعطيل»)، وفي ذكريات الخادم، زر **«حذف نهائي»**. يطلب تأكيداً يوضّح أن الحذف **لا يمكن التراجع عنه**، ويمحو المعلومة من قاعدتها الأصلية (وليس من الواجهة فقط) فلا تظهر في البحث ولا في سياق الوكيل ولا في أي نسخة احتياطية تُنشأ بعد ذلك.
- تُزال معها صفوف الربط فقط (المعلومات المرتبطة تبقى). وعند حذف تجربة يمكنك حذف المعرفة والمهارات المشتقة منها معها، أو إبقاؤها بعد فصل إشارتها إلى أصلها.
- يُرفض الحذف (دون تغيير شيء) إن كانت المعلومة مرتبطة بمهمة قيد التنفيذ؛ أنهِ المهمة أو ألغِها أولاً.
- **التعطيل** يبقى الخيار غير المدمِّر: المعلومة محفوظة وتُستبعد من الاسترجاع ويمكن إعادة تفعيلها.
- **بلا زر حذف نهائي:** تجارب ومهارات الخادم، وسجل التعلم، والإعدادات (لا دعم آمن لها بعد؛ التفاصيل في `CHANGES.md` قسم B121).
- **تنبيه:** النسخ الاحتياطية المحفوظة قبل الحذف لا تتغير، واستعادتها تُرجع المعلومة.

## الذكريات المحلية في مخ الوكيل (B122)
- قسم «الذكريات» في لوحة «مخ الوكيل» يعرض ذكريات **الخادم** وذكريات **الهاتف** (قاعدة العقل المحلية) في قائمة واحدة، وعلى كل ذكرى شارة مصدرها، مع المحتوى والنوع وأصل الذكرى والتاريخ والحالة حسب المتوفر.
- ذكريات الهاتف النشطة والمعطلة كلتاهما تظهر في الإدارة. لكل ذكرى هاتف: «تعطيل/إعادة تفعيل» و«حذف نهائي» (معاينة ثم تأكيد لا رجوع بعده، وتُزال روابطها فقط). ذكريات الخادم تبقى بزر حذفها الحالي دون تعطيل.
- لا قاعدة ولا جدول ولا مزامنة جديدة: لا تُنسخ ذكرى من مصدر إلى آخر، ومعرّفات المصدرين منفصلة. إن فشل تحميل أحد المصدرين تظهر رسالة خطأ له ويبقى الآخر معروضاً.
- التحقق: `python tools/check_panel_memories.py` (SQL فقط؛ لم يُشغَّل Dart).

## توحيد عرض التجارب (B123)
- قسم «التجارب» في لوحة «مخ الوكيل» يعرض تجارب **الخادم** وتجارب **الهاتف** في قائمة واحدة، وعلى كل تجربة شارة مكان تخزينها، مع العنوان والمحتوى والنتيجة والتاريخ والمصدر والتقييم حسب المتوفر.
- تجارب الهاتف تبقى بمصدر التعلم الأصلي (أنت/استخلاص تلقائي/استيراد/النظام)، وحالتها نشطة أو معطلة مع أزرار التعطيل والحذف النهائي الحالية. تجارب الخادم تظهر «نشطة» دون تعطيل (الخادم لا يدعمه)، ومصدر التعلم فيها غير مسجَّل فلا يُخمَّن.
- لا نسخ ولا دمج للسجلات: معرّفات الخادم (أعداد) ومعرّفات الهاتف (نصوص) منفصلة، ولا مزامنة بين المصدرين.
- عند انقطاع الإنترنت تبقى تجارب الهاتف معروضة كاملة وتظهر رسالة خطأ للخادم مع «إعادة المحاولة»؛ وخطأ الهاتف لا يخفي تجارب الخادم.
- التحقق: `python tools/check_panel_experiences.py` (SQL ومنطق فقط؛ لم يُشغَّل Dart).

## توحيد عرض المهارات (B124)
- قسم «المهارات» في لوحة «مخ الوكيل» يعرض مهارات **الخادم** ومهارات **الهاتف** في قائمة واحدة، وعلى كل مهارة شارة مكان تخزينها ومصدر تعلّمها حسب المتوفر.
- مهارات الهاتف كما كانت بكل تفاصيلها وأزرار التعطيل والحذف النهائي. عند فتح مهارة الخادم تُجلب إصداراتها (كل إصدار بنتائجه وتفعيله) ومقترحات تطويرها وسجل تفعيلها ورجوعها وتشغيلاتها ونتائجها وإخفاقاتها. الخادم لا يسجّل مصدر التعلم ولا يدعم التعطيل، فلا يُخمَّن شيء منهما ولا أزرار تعطيل أو حذف لمهاراته.
- لا نسخ ولا دمج للسجلات: معرّفات الخادم (أعداد) ومعرّفات الهاتف (نصوص) منفصلة، ولا مزامنة بين المصدرين.
- انقطاع الخادم لا يمنع عرض مهارات الهاتف: تظهر رسالة خطأ للخادم مع «إعادة المحاولة»، وخطأ الهاتف لا يخفي مهارات الخادم.
- التحقق: `python tools/check_panel_skills.py` (استجابات الخادم الحقيقية وSQL ومنطق الدمج؛ لم يُشغَّل Dart).

## التعلم المحلي من المحادثة (B125)
يتعلم الهاتف من كل دور بعد الرد عند تشغيل «التعلم التلقائي» فقط (الإعداد نفسه في لوحة «مخ الوكيل»)، ويحفظ العناصر المستخلصة لا المحادثة. ما يتعلمه الخادم لا يُكرَّر محلياً. المهارات الجديدة تُحفظ «معطلة» حتى تضغط «إعادة تفعيل» موافقةً عليها. التفاصيل والحدود في `CHANGES.md`.
