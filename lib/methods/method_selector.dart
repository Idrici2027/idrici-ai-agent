import '../nasiyah/nasiyah_method_suggester.dart';
import 'method_entry.dart';

/// C24 — اختيار تلقائي للأسلوب أو الخوارزمية الأنسب لمهمة، اعتماداً على توثيق
/// C23 (`lib/methods/docs/`).
///
/// **اختيار فقط، لا تنفيذ.** الدالة [selectMethodFor] نقية: لا تستدعي أي
/// خوارزمية، ولا تقرأ ولا تكتب ملفاً، ولا تستعمل الشبكة، ولا تلمس
/// `MethodLibrary` ولا `MethodDirectory` ولا أي نظام آخر. تأخذ وصفاً للمهمة
/// ([MethodTask]) وتُرجع [MethodSelection] فيه الاختيار وأسبابه والبدائل.
///
/// المقارنة بأربعة أبعاد، كل بُعد مأخوذ من قسمه في ملفات C23:
///  * **الهدف**: [MethodProfile.goals] ← «الاسم والهدف» و«المجالات المناسبة»؛
///  * **المدخلات المتاحة**: [MethodProfile.inputsAnyOf] و[MethodProfile.inputsAllOf]
///    ← «المدخلات»؛
///  * **المخرجات المطلوبة**: [MethodProfile.outputs] ← «المخرجات»؛
///  * **الكفاءة والحدود**: [MethodProfile.cannotMeet] و[MethodProfile.limitsAr]
///    ← «الحدود وما لا يناسبه».
///
/// **لا اختيار مخترَع:** المرشَّح الذي يخالف أي بُعد يُرفض مع سببه. إن رُفض
/// الجميع أو لم يوجد أسلوب موثَّق للهدف يكون [MethodSelection.chosen] `null`
/// ويُصرَّح بذلك. اقتراحات الكتالوج الستة غير منفَّذة فلا تدخل في الاختيار
/// أبداً (C23 §14).
///
/// حدّ معروف: جدول [methodSelectorProfiles] مكتوب بيد المطوّر من C23؛ إن تغيّر
/// أسلوب في الكود فعلى المطوّر تحديثه. الأساليب المنفَّذة تُتحقَّق من وجودها في
/// `builtInRegisteredMethods` عند كل نداء، فما حُذف من السجل لا يُختار.

/// هدف المهمة.
enum MethodGoal {
  verifyIntegrity('التحقق من سلامة محتوى (كشف التلف أو عدم التطابق)'),
  fingerprintContent('بصمة حتمية لمحتوى (كشف التكرار أو المقارنة)'),
  readReleaseZip('قراءة أرشيف ZIP لإصدار GitHub وفك عناصره'),
  persistSmallState('حفظ ملف حالة صغير دون خطر ملف نصف مكتوب'),
  registerMethod('تسجيل اسم أسلوب في مكتبة المستخدم'),
  learnMethod('جعل إدريسي يتعلّم أسلوباً مسجَّلاً من مصادر موثَّقة'),
  syncMethods('إعادة محاولة ما أُجِّل وتحديث المعرفة المتقادمة'),
  explainMethod('شرح أسلوب متعلَّم أو التعمّق في نقطة منه'),
  examineMethod('امتحان أسلوب متعلَّم وتصحيح الإجابات'),
  summarizeProgress('تلخيص تقدّم المستخدم في أسلوب'),
  removeMethod('حذف أسلوب مع معارفه وامتحاناته'),

  /// مهمة لا هدف موثَّق لها في C23: لا يُختار لها شيء.
  other('مهمة خارج ما توثّقه C23');

  const MethodGoal(this.labelAr);
  final String labelAr;
}

/// مدخل متاح للمهمة (ما يملكه المُنادي فعلاً).
enum MethodInput {
  bytes('بايتات'),
  text('نص'),
  file('ملف على القرص'),
  byteStream('بث بايتات مجزّأ'),
  zipFile('ملف أرشيف ZIP'),
  methodName('اسم أسلوب'),
  methodRecord('سجل أسلوب موجود'),
  learnedMethodRecord('سجل أسلوب متعلَّم (له معرفة محفوظة)'),
  methodRegistry('سجل الأساليب المحلي'),
  focusText('نقطة تعمّق'),
  generatedExam('امتحان مولَّد'),
  examAnswers('إجابات الامتحان'),
  cachedExplanation('شرح محفوظ محلياً'),
  serverConnection('اتصال بالخادم');

  const MethodInput(this.labelAr);
  final String labelAr;
}

/// مخرج مطلوب من المهمة.
enum MethodOutput {
  crc32Value('قيمة CRC-32 (عدد 32 بتاً كما في رأس ZIP)'),
  hexDigest('بصمة SHA-256 سداسية'),
  archiveEntryList('قائمة عناصر الأرشيف'),
  archiveEntryBytes('محتوى عنصر من الأرشيف بعد الفك'),
  persistedFile('ملف محفوظ كاملاً'),
  methodRecord('سجل أسلوب'),
  learnedKnowledge('معرفة محفوظة محلياً'),
  changedCount('عدد الأساليب التي تغيّرت حالتها'),
  explanation('شرح تعليمي'),
  deepDive('تعمّق في نقطة'),
  examQuestions('أسئلة امتحان'),
  gradingResult('نتيجة تصحيح'),
  progressSummary('ملخص تقدّم'),
  deletionPreview('معاينة الحذف'),
  deletion('حذف فعلي');

  const MethodOutput(this.labelAr);
  final String labelAr;
}

/// شرط إضافي تطلبه المهمة؛ المرشَّح الذي يوثّق C23 عجزه عنه يُرفض.
enum MethodNeed {
  tamperResistance('مقاومة العبث المتعمَّد'),
  collisionResistance('مقاومة التصادم'),
  extractToDisk('استخراج العناصر إلى القرص'),
  unsupportedZipFeatures('أرشيف ZIP64 أو مشفَّر أو متعدد الأقراص أو بطريقة ضغط غير 0 و8'),
  largeOrFrequentData('بيانات كبيرة أو كتابة متكررة جداً'),
  concurrentWriters('كُتّاب متزامنون'),
  powerLossDurability('بقاء البيانات بعد انقطاع الطاقة');

  const MethodNeed(this.labelAr);
  final String labelAr;
}

/// وصف المهمة المطلوب اختيار أسلوب لها.
class MethodTask {
  const MethodTask({
    required this.goal,
    this.availableInputs = const {},
    this.requiredOutputs = const {},
    this.needs = const {},
    this.preferLightweight = false,
    this.description = '',
  });

  final MethodGoal goal;

  /// ما يملكه المُنادي فعلاً. ما لم يُذكر هنا يُعدّ غير متاح.
  final Set<MethodInput> availableInputs;

  /// ما يجب أن ينتجه الأسلوب. فارغ = لا شرط على المخرجات.
  final Set<MethodOutput> requiredOutputs;

  /// شروط إضافية؛ كل شرط يوثّق C23 عجز مرشَّح عنه يُسقطه.
  final Set<MethodNeed> needs;

  /// عند تساوي المرشَّحين يُرجَّح الأخف (CRC-32 وصفه C23 بأنه فحص سريع).
  final bool preferLightweight;

  /// نص حر للعرض فقط؛ لا يدخل في المقارنة.
  final String description;

  Map<String, Object?> toJson() => {
        'goal': goal.name,
        'available_inputs': [for (final i in availableInputs) i.name],
        'required_outputs': [for (final o in requiredOutputs) o.name],
        'needs': [for (final n in needs) n.name],
        'prefer_lightweight': preferLightweight,
        'description': description,
      };
}

/// ملف تعريف أسلوب موثَّق في C23: ما يقبله وما ينتجه وما لا يستطيعه.
///
/// الأساليب المنفَّذة تُعرَّف بـ[registeredName] (اسمها في
/// `builtInRegisteredMethods`)، وعمليات `MethodLibrary` بـ[libraryId].
class MethodProfile {
  const MethodProfile({
    this.registeredName,
    this.libraryId,
    this.libraryName,
    required this.docFile,
    required this.goals,
    this.inputsAnyOf = const {},
    this.inputsAllOf = const {},
    required this.outputs,
    this.cannotMeet = const {},
    this.limitsAr = const [],
    this.strength = 1,
    this.lightweight = false,
  }) : assert(
          (registeredName != null) != (libraryId != null),
          'registeredName أو libraryId، واحد فقط',
        );

  /// اسم الأسلوب المنفَّذ في `builtInRegisteredMethods` (أو `null`).
  final String? registeredName;

  /// معرّف عملية في `MethodLibrary` بصيغة `library:...` (أو `null`).
  final String? libraryId;

  /// اسم العرض لعملية المكتبة.
  final String? libraryName;

  /// ملف C23 الذي استُمدّت منه البيانات.
  final String docFile;
  final Set<MethodGoal> goals;

  /// يكفي توفر واحد منها (فارغ = لا شرط).
  final Set<MethodInput> inputsAnyOf;

  /// يجب توفرها كلها.
  final Set<MethodInput> inputsAllOf;
  final Set<MethodOutput> outputs;

  /// شروط يوثّق C23 عجز الأسلوب عنها، مع السبب.
  final Map<MethodNeed, String> cannotMeet;

  /// حدود موثَّقة تُعرض مع كل اختيار.
  final List<String> limitsAr;

  /// قوة الضمان الموثَّق للترجيح عند التساوي (الأكبر أقوى).
  final int strength;

  /// وصفه C23 بأنه سريع/خفيف (للترجيح عند طلب الأخف).
  final bool lightweight;
}

/// الأحكام الممكنة لمرشَّح.
enum MethodVerdict { chosen, viableAlternative, rejected }

/// تقييم مرشَّح واحد: حكمه وأسبابه حسب الأبعاد الأربعة.
class MethodAssessment {
  const MethodAssessment({
    required this.id,
    required this.name,
    required this.origin,
    required this.docFile,
    required this.verdict,
    required this.reasons,
    required this.limits,
  });

  /// للمنفَّذ نفس معرّف `MethodEntry` (`builtin:...`)، ولعملية المكتبة `library:...`.
  final String id;
  final String name;

  /// أين يوجد الأصل في المشروع.
  final String origin;
  final String docFile;
  final MethodVerdict verdict;

  /// أسباب الحكم، كل سطر يبدأ باسم البُعد (الهدف/المدخلات/المخرجات/الحدود/الترجيح).
  final List<String> reasons;

  /// الحدود الموثَّقة للأسلوب (تُعرض للمختار والبدائل الصالحة).
  final List<String> limits;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'origin': origin,
        'doc': 'android_app/lib/methods/docs/$docFile',
        'verdict': verdict.name,
        'reasons': reasons,
        'limits': limits,
      };
}

/// قاعدة الترجيح عند صلاحية أكثر من مرشَّح.
const String selectionTieBreakRuleAr =
    'عند صلاحية أكثر من مرشَّح يُرجَّح الأقوى ضماناً موثَّقاً، أو الأخف إن طُلب '
    'ذلك (preferLightweight)، وعند التساوي التام الأسبق في الجدول.';

/// نتيجة الاختيار.
class MethodSelection {
  const MethodSelection({
    required this.task,
    required this.chosen,
    required this.alternatives,
    required this.notes,
    required this.explanationAr,
  });

  final MethodTask task;

  /// الأسلوب المختار، أو `null` إن لم يوجد أسلوب مناسب (يُصرَّح به في
  /// [explanationAr] ولا يُخترع شيء).
  final MethodAssessment? chosen;

  /// البدائل الصالحة أولاً ثم المرفوضة مع أسبابها (للهدف نفسه فقط).
  final List<MethodAssessment> alternatives;
  final List<String> notes;

  /// خلاصة عربية للنتيجة.
  final String explanationAr;

  bool get hasSuitableMethod => chosen != null;

  /// دائماً `false`: الاختيار لا ينفّذ الخوارزمية ولا يغيّر شيئاً.
  bool get executed => false;

  String summaryAr() {
    final b = StringBuffer(explanationAr);
    final c = chosen;
    if (c != null) {
      b
        ..writeln()
        ..writeln('الاختيار: ${c.name} (${c.id})')
        ..writeln('الموضع: ${c.origin}');
      for (final r in c.reasons) {
        b.writeln('  - $r');
      }
      for (final l in c.limits) {
        b.writeln('  ! حدّ: $l');
      }
    }
    if (alternatives.isNotEmpty) {
      b
        ..writeln()
        ..writeln('البدائل:');
      for (final a in alternatives) {
        final tag = a.verdict == MethodVerdict.viableAlternative
            ? 'صالح'
            : 'مرفوض';
        b.writeln('* ${a.name} [$tag]');
        for (final r in a.reasons) {
          b.writeln('    - $r');
        }
      }
    }
    for (final n in notes) {
      b.writeln(n);
    }
    return b.toString().trimRight();
  }

  Map<String, Object?> toJson() => {
        'task': task.toJson(),
        'has_suitable_method': hasSuitableMethod,
        'explanation': explanationAr,
        'chosen': chosen?.toJson(),
        'alternatives': [for (final a in alternatives) a.toJson()],
        'notes': notes,
        'executed': executed,
      };
}

/// جدول الأساليب الموثَّقة في C23 (الأساليب المنفَّذة الأربعة وعمليات
/// `MethodLibrary`). اقتراحات الكتالوج غير المنفَّذة ليست فيه عمداً.
const List<MethodProfile> methodSelectorProfiles = [
  // ── الأساليب المنفَّذة (C23 §01–§04) ──
  MethodProfile(
    registeredName: 'SHA-256 checksum',
    docFile: '01-sha256-checksum.md',
    goals: {MethodGoal.verifyIntegrity, MethodGoal.fingerprintContent},
    inputsAnyOf: {
      MethodInput.bytes,
      MethodInput.text,
      MethodInput.file,
      MethodInput.byteStream,
    },
    outputs: {MethodOutput.hexDigest},
    cannotMeet: {
      MethodNeed.tamperResistance:
          'ليس توثيقاً للمصدر ولا توقيعاً: لا مفتاح فيه (C23 §01)',
    },
    limitsAr: [
      'يكشف التلف لا العبث المتعمَّد: البصمات المرجعية تُقرأ من الأرشيف نفسه.',
      'contentSha256 تعتمد ترتيب الحقول وعددها.',
      'لا يصلح لتخزين كلمات المرور.',
    ],
    strength: 2,
  ),
  MethodProfile(
    registeredName: 'CRC-32 integrity check',
    docFile: '02-crc32-integrity-check.md',
    goals: {MethodGoal.verifyIntegrity},
    inputsAnyOf: {
      MethodInput.bytes,
      MethodInput.byteStream,
      MethodInput.file,
    },
    outputs: {MethodOutput.crc32Value},
    cannotMeet: {
      MethodNeed.tamperResistance: 'غير تشفيري: يسهل صنع محتوى بالمجموع نفسه (C23 §02)',
      MethodNeed.collisionResistance:
          '32 بتاً فقط: احتمال تصادم ملحوظ في المجموعات الكبيرة (C23 §02)',
    },
    limitsAr: [
      'كشف التلف العرضي فقط؛ يُستعمل مع SHA-256 في مسار النسخ الاحتياطية.',
      'لا يعالج ZIP64 بحد ذاته.',
    ],
    strength: 1,
    lightweight: true,
  ),
  MethodProfile(
    registeredName: 'Raw DEFLATE inflate via dart:io ZLibDecoder',
    docFile: '03-raw-deflate-inflate.md',
    goals: {MethodGoal.readReleaseZip},
    inputsAnyOf: {MethodInput.zipFile},
    outputs: {MethodOutput.archiveEntryList, MethodOutput.archiveEntryBytes},
    cannotMeet: {
      MethodNeed.extractToDisk:
          'قراءة فقط: لا يكتب ولا يستخرج، والاستخراج يلزمه مُنادٍ يكتب بنفسه (C23 §03)',
      MethodNeed.unsupportedZipFeatures:
          'يرفض ZIP64 والتشفير والأقراص المتعددة وطرق ضغط غير 0 و8 (C23 §03)',
    },
    limitsAr: [
      'readBytes يحمّل العنصر كله في الذاكرة ضمن maxBytes (8 ميغابايت افتراضياً).',
      'التحقق النهائي من CRC عند آخر البث: الاستثناء الأخير يُبطل ما قُرئ.',
      'لا مُنادٍ له في lib/ حالياً؛ يغطيه اختبار الوحدة فقط.',
    ],
  ),
  MethodProfile(
    registeredName: 'Atomic file write (temp file then rename)',
    docFile: '04-atomic-file-write.md',
    goals: {MethodGoal.persistSmallState},
    inputsAnyOf: {MethodInput.text},
    outputs: {MethodOutput.persistedFile},
    cannotMeet: {
      MethodNeed.largeOrFrequentData:
          'يعيد كتابة الملف كله في كل مرة (C23 §04)',
      MethodNeed.concurrentWriters: 'لا قفل بين عمليات متزامنة (C23 §04)',
      MethodNeed.powerLossDurability:
          'الذرّية ضمان rename فقط، ولا fsync للمجلد (C23 §04)',
    },
    limitsAr: [
      'مناسب لملفات حالة صغيرة تُعاد كتابتها كاملة.',
      'MemoryMethodRegistryStore بديل في الذاكرة للاختبارات بلا كتابة على القرص.',
    ],
  ),

  // ── عمليات MethodLibrary (C23 §05–§11) ──
  MethodProfile(
    libraryId: 'library:add-name',
    libraryName: 'إضافة اسم أسلوب (MethodLibrary.addName)',
    docFile: '05-add-method-name.md',
    goals: {MethodGoal.registerMethod},
    inputsAllOf: {MethodInput.methodName},
    outputs: {MethodOutput.methodRecord},
    limitsAr: [
      'الاسم وحده ليس تعلماً: لا بحث ولا معرفة.',
      'المطابقة حرفية بعد التوحيد؛ لا ترادف ولا تقريب.',
      'الحدّ الأقصى 200 أسلوب، والاسم بين 2 و80 حرفاً.',
    ],
  ),
  MethodProfile(
    libraryId: 'library:research',
    libraryName: 'البحث والتعلّم (MethodLibrary.research)',
    docFile: '06-research-and-learn.md',
    goals: {MethodGoal.learnMethod},
    inputsAllOf: {MethodInput.methodRecord, MethodInput.serverConnection},
    outputs: {MethodOutput.learnedKnowledge, MethodOutput.methodRecord},
    limitsAr: [
      'يحتاج الخادم؛ عند انقطاع الاتصال يبقى الأسلوب منتظراً (waiting) ولا يتعلّم.',
      'لا يرمي عند فشل الخادم: يسجّل الحالة في السجل.',
    ],
  ),
  MethodProfile(
    libraryId: 'library:sync-when-online',
    libraryName: 'المزامنة عند توفر الاتصال (MethodLibrary.syncWhenOnline)',
    docFile: '07-sync-when-online.md',
    goals: {MethodGoal.syncMethods},
    inputsAllOf: {MethodInput.methodRegistry, MethodInput.serverConnection},
    outputs: {MethodOutput.changedCount},
    limitsAr: [
      'متسلسل: أسلوب بعد آخر، ويتوقف عند أول سجل يبقى منتظراً.',
      'لا جدولة ذاتية: يجب على المُنادي استدعاؤه.',
    ],
  ),
  MethodProfile(
    libraryId: 'library:explain',
    libraryName: 'الشرح (MethodLibrary.explain)',
    docFile: '08-explain-and-deepen.md',
    goals: {MethodGoal.explainMethod},
    inputsAnyOf: {MethodInput.serverConnection, MethodInput.cachedExplanation},
    inputsAllOf: {MethodInput.learnedMethodRecord},
    outputs: {MethodOutput.explanation},
    limitsAr: [
      'أول توليد لكل لغة يحتاج اتصالاً؛ المحفوظ يُعاد بلا إنترنت.',
      'الأقسام grounded = false ليست مسنَدة إلى مصادر الحزمة.',
      'لا يصلح لأسلوب لم يُبحث.',
    ],
  ),
  MethodProfile(
    libraryId: 'library:deepen',
    libraryName: 'التعمّق (MethodLibrary.deepen)',
    docFile: '08-explain-and-deepen.md',
    goals: {MethodGoal.explainMethod},
    inputsAllOf: {
      MethodInput.learnedMethodRecord,
      MethodInput.focusText,
      MethodInput.serverConnection,
    },
    outputs: {MethodOutput.deepDive},
    limitsAr: [
      'أي تعمّق جديد يحتاج اتصالاً (المطابق لمحفوظ سابق يُعاد بلا اتصال).',
      'نقطة التعمّق بين 2 و200 حرف، والمحفوظ منها 30 كحد أقصى.',
    ],
  ),
  MethodProfile(
    libraryId: 'library:exam-generate',
    libraryName: 'توليد الامتحان (MethodLibrary.newExam)',
    docFile: '09-exam-generate-and-grade.md',
    goals: {MethodGoal.examineMethod},
    inputsAllOf: {MethodInput.learnedMethodRecord, MethodInput.serverConnection},
    outputs: {MethodOutput.examQuestions},
    limitsAr: [
      'الأسئلة مولَّدة آلياً ولا تُنسب لامتحان رسمي.',
      'يحتاج معرفة مكتسبة واتصالاً بالخادم.',
    ],
  ),
  MethodProfile(
    libraryId: 'library:exam-grade',
    libraryName: 'تصحيح الامتحان (MethodLibrary.gradeExam)',
    docFile: '09-exam-generate-and-grade.md',
    goals: {MethodGoal.examineMethod},
    inputsAllOf: {
      MethodInput.learnedMethodRecord,
      MethodInput.generatedExam,
      MethodInput.examAnswers,
      MethodInput.serverConnection,
    },
    outputs: {MethodOutput.gradingResult},
    limitsAr: [
      'يصحّح الأسئلة المجاب عنها فقط؛ غير المجاب = 0.',
      'تُحسب النسبة على الخادم لا من النموذج.',
    ],
  ),
  MethodProfile(
    libraryId: 'library:progress',
    libraryName: 'حساب التقدّم (MethodLibrary.progressOf)',
    docFile: '10-progress-of.md',
    goals: {MethodGoal.summarizeProgress},
    inputsAllOf: {MethodInput.methodRecord},
    outputs: {MethodOutput.progressSummary},
    limitsAr: [
      'يخص آخر 20 امتحاناً فقط.',
      'المتوسط غير موزون بالمستوى.',
    ],
  ),
  MethodProfile(
    libraryId: 'library:delete',
    libraryName: 'حذف الأسلوب ومعارفه (MethodLibrary.deleteMethod)',
    docFile: '11-delete-method.md',
    goals: {MethodGoal.removeMethod},
    inputsAllOf: {MethodInput.methodRecord},
    outputs: {MethodOutput.deletionPreview, MethodOutput.deletion},
    limitsAr: [
      'الحذف نهائي؛ لا تراجع من المكتبة.',
      'ليس معاملة ذرّية: قد تُحذف صفوف ثم يفشل غيرها فتُعاد المحاولة.',
    ],
  ),
];

String _join(Iterable<String> labels) => labels.join('، ');

class _Candidate {
  _Candidate(this.profile, this.id, this.name, this.origin);
  final MethodProfile profile;
  final String id;
  final String name;
  final String origin;
}

class _Evaluation {
  final List<String> passes = [];
  final List<String> failures = [];
  bool get viable => failures.isEmpty;
}

_Evaluation _evaluate(MethodProfile p, MethodTask t) {
  final e = _Evaluation();
  e.passes.add('الهدف: يطابق «${t.goal.labelAr}» (${p.docFile}).');

  final available = t.availableInputs;
  if (p.inputsAnyOf.isNotEmpty) {
    final hit = [for (final i in p.inputsAnyOf) if (available.contains(i)) i];
    if (hit.isEmpty) {
      e.failures.add(
        'المدخلات: لا يتوفر أيٌّ مما يقبله (${_join(p.inputsAnyOf.map((i) => i.labelAr))}).',
      );
    } else {
      e.passes.add(
        'المدخلات: يقبل ${_join(hit.map((i) => i.labelAr))} وهو متاح.',
      );
    }
  }
  final missing = p.inputsAllOf.difference(available);
  if (missing.isNotEmpty) {
    e.failures.add(
      'المدخلات: ينقص ${_join(missing.map((i) => i.labelAr))}.',
    );
  } else if (p.inputsAllOf.isNotEmpty) {
    e.passes.add(
      'المدخلات: ${_join(p.inputsAllOf.map((i) => i.labelAr))} متاحة.',
    );
  }

  final missingOut = t.requiredOutputs.difference(p.outputs);
  if (missingOut.isNotEmpty) {
    e.failures.add(
      'المخرجات: لا ينتج ${_join(missingOut.map((o) => o.labelAr))} '
      '(ينتج ${_join(p.outputs.map((o) => o.labelAr))}).',
    );
  } else if (t.requiredOutputs.isEmpty) {
    e.passes.add(
      'المخرجات: لم تُحدَّد مخرجات مطلوبة؛ ينتج ${_join(p.outputs.map((o) => o.labelAr))}.',
    );
  } else {
    e.passes.add(
      'المخرجات: ينتج كل المطلوب (${_join(t.requiredOutputs.map((o) => o.labelAr))}).',
    );
  }

  for (final need in t.needs) {
    final why = p.cannotMeet[need];
    if (why != null) {
      e.failures.add('الحدود: لا يلبّي «${need.labelAr}» — $why.');
    } else {
      e.passes.add(
        'الحدود: لا حدّ موثَّق في C23 يمنع «${need.labelAr}»، '
        'لكنه غير مؤكَّد صراحةً لهذا الأسلوب.',
      );
    }
  }
  return e;
}

int _rank(MethodProfile p, MethodTask t) =>
    (t.preferLightweight && p.lightweight ? 10 : 0) + p.strength;

/// يختار الأسلوب أو الخوارزمية الأنسب لـ[task] من الأساليب الموثَّقة في C23.
///
/// لا تنفّذ ما تختاره. [builtInMethods] يُستبدل في الاختبارات فقط؛ افتراضه
/// السجل الأصلي `builtInRegisteredMethods`.
MethodSelection selectMethodFor(
  MethodTask task, {
  Iterable<RegisteredMethod> builtInMethods = builtInRegisteredMethods,
}) {
  final registry = <String, RegisteredMethod>{};
  for (final m in builtInMethods) {
    registry.putIfAbsent(normalizeMethodName(m.name), () => m);
  }

  final notes = <String>[
    'الاختيار استشاري: لم يُنفَّذ أي أسلوب ولم يُكتب أو يُغيَّر شيء.',
    'اقتراحات الكتالوج الستة غير منفَّذة فلا تدخل في الاختيار (C23 §14).',
  ];

  final candidates = <_Candidate>[];
  for (final p in methodSelectorProfiles) {
    if (!p.goals.contains(task.goal)) continue;
    final regName = p.registeredName;
    if (regName != null) {
      final reg = registry[normalizeMethodName(regName)];
      if (reg == null) {
        notes.add(
          'استُبعد «$regName»: غير مسجَّل في builtInRegisteredMethods حالياً.',
        );
        continue;
      }
      candidates.add(_Candidate(
        p,
        'builtin:${normalizeMethodName(reg.name)}',
        reg.name,
        reg.where,
      ));
    } else {
      candidates.add(_Candidate(
        p,
        p.libraryId!,
        p.libraryName ?? p.libraryId!,
        userMethodsOrigin,
      ));
    }
  }

  if (candidates.isEmpty) {
    notes.add('لم يُخترع اختيار: لا أسلوب موثَّق في C23 لهذا الهدف.');
    return MethodSelection(
      task: task,
      chosen: null,
      alternatives: const [],
      notes: notes,
      explanationAr:
          'لا يوجد أسلوب مناسب: لا أسلوب موثَّق في C23 للهدف «${task.goal.labelAr}».',
    );
  }

  final evals = [for (final c in candidates) _evaluate(c.profile, task)];

  _Candidate? best;
  var bestRank = -1;
  var viableCount = 0;
  for (var i = 0; i < candidates.length; i++) {
    if (!evals[i].viable) continue;
    viableCount++;
    final r = _rank(candidates[i].profile, task);
    if (r > bestRank) {
      best = candidates[i];
      bestRank = r;
    }
  }

  if (best == null) {
    final rejected = <MethodAssessment>[
      for (var i = 0; i < candidates.length; i++)
        MethodAssessment(
          id: candidates[i].id,
          name: candidates[i].name,
          origin: candidates[i].origin,
          docFile: candidates[i].profile.docFile,
          verdict: MethodVerdict.rejected,
          reasons: evals[i].failures,
          limits: const [],
        ),
    ];
    return MethodSelection(
      task: task,
      chosen: null,
      alternatives: rejected,
      notes: notes,
      explanationAr:
          'لا يوجد أسلوب مناسب: رُفضت المرشَّحات الـ${candidates.length} '
          'للهدف «${task.goal.labelAr}» لمخالفتها المدخلات أو المخرجات أو الحدود.',
    );
  }

  final viableAlternatives = <MethodAssessment>[];
  final rejectedAlternatives = <MethodAssessment>[];
  late MethodAssessment chosen;
  for (var i = 0; i < candidates.length; i++) {
    final c = candidates[i];
    if (identical(c, best)) {
      chosen = MethodAssessment(
        id: c.id,
        name: c.name,
        origin: c.origin,
        docFile: c.profile.docFile,
        verdict: MethodVerdict.chosen,
        reasons: [
          ...evals[i].passes,
          if (viableCount > 1)
            'الترجيح: صلح أكثر من مرشَّح؛ $selectionTieBreakRuleAr',
        ],
        limits: c.profile.limitsAr,
      );
    } else if (evals[i].viable) {
      viableAlternatives.add(MethodAssessment(
        id: c.id,
        name: c.name,
        origin: c.origin,
        docFile: c.profile.docFile,
        verdict: MethodVerdict.viableAlternative,
        reasons: [
          ...evals[i].passes,
          'لم يُختر: ترتيبه ${_rank(c.profile, task)} مقابل $bestRank '
              'عند الترجيح (الأقوى ضماناً، أو الأخف إن طُلب).',
        ],
        limits: c.profile.limitsAr,
      ));
    } else {
      rejectedAlternatives.add(MethodAssessment(
        id: c.id,
        name: c.name,
        origin: c.origin,
        docFile: c.profile.docFile,
        verdict: MethodVerdict.rejected,
        reasons: evals[i].failures,
        limits: const [],
      ));
    }
  }

  return MethodSelection(
    task: task,
    chosen: chosen,
    alternatives: [...viableAlternatives, ...rejectedAlternatives],
    notes: notes,
    explanationAr:
        'الأنسب للهدف «${task.goal.labelAr}»: ${chosen.name}. لم يُنفَّذ بعد.',
  );
}
