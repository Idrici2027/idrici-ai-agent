import 'nasiyah_attempt_extractor.dart';
import 'nasiyah_attempt_log.dart';

/// C18-B — تصنيف بيانات محاولات التطوير.
///
/// يصنّف كل محاولة (من بيانات C18-A) إلى واحد من خمسة أصناف:
///  * [AttemptCategory.success]          نجاح.
///  * [AttemptCategory.codeFailure]      فشل برمجي (خطأ ترجمة / صياغة / استثناء
///                                       في الكود مذكور صراحةً في النص المسجل).
///  * [AttemptCategory.testFailure]      فشل اختبار (اختبار سُجِّل بحالة failed).
///  * [AttemptCategory.environmentIssue] مشكلة بيئة (غياب SDK أو أداة أو شبكة أو
///                                       صلاحية أو مساحة، مذكور صراحةً).
///  * [AttemptCategory.insufficientData] نقص بيانات.
///
/// قاعدة عدم التخمين: لا يُمنح صنف إلا بدليل مسجَّل صريح، ويُعاد الدليل نفسه مع
/// كل تصنيف (المصدر والنص والنمط المطابق) كي يمكن مراجعته. وإذا:
///  * لم يوجد دليل لأي صنف فشل ⇒ نقص بيانات (لا يُختار صنف افتراضياً).
///  * وُجد دليل لأكثر من صنف فشل ⇒ نقص بيانات مع ذكر المرشَّحين في
///    [AttemptClassification.candidates]؛ لا يُرجَّح أحدها بالتخمين.
///  * المحاولة لم تنتهِ ⇒ نقص بيانات (لا نتيجة مسجلة)، ولا تُعدّ نجاحاً أبداً.
///  * أوقفها سبب لا يذكر علة فشل (مثل «أوقفها المستخدم») ⇒ نقص بيانات.
///
/// الأدلة تؤخذ من النص المسجل فقط: سبب الفشل، سبب الإيقاف، تفصيل الاختبار
/// الفاشل، وتفصيل الاختبار غير المُشغَّل. لا يُقرأ الهدف ولا تفاصيل الاختبارات
/// الناجحة. التصنيف دالة نقية على بيانات C18-A: لا قراءة قرص إضافية، ولا كتابة،
/// ولا تعديل للسجل، ولا تخزين جديد.

enum AttemptCategory {
  success,
  codeFailure,
  testFailure,
  insufficientData,
  environmentIssue,
}

/// من أين جاء الدليل.
enum AttemptEvidenceSource {
  result,
  failureReason,
  stopReason,
  failedTest,
  notRunTest,
}

class AttemptEvidence {
  const AttemptEvidence({
    required this.category,
    required this.source,
    required this.text,
    this.testName,
    this.pattern,
  });

  /// الصنف الذي يدعمه هذا الدليل.
  final AttemptCategory category;
  final AttemptEvidenceSource source;

  /// النص المسجل الذي استُند إليه (أو وصف الحالة المسجلة للدليل من نوع
  /// failedTest / result).
  final String text;
  final String? testName;

  /// تسمية النمط الذي طابق النص (null عندما يكون الدليل حالة مسجلة لا نصاً).
  final String? pattern;

  Map<String, Object?> toJson() => {
        'category': category.name,
        'source': source.name,
        'text': text,
        'testName': testName,
        'pattern': pattern,
      };
}

class AttemptClassification {
  const AttemptClassification({
    required this.number,
    required this.goal,
    required this.category,
    required this.evidence,
    required this.candidates,
    required this.reason,
  });

  final int number;
  final String goal;
  final AttemptCategory category;

  /// كل الأدلة التي وُجدت (قد تشمل أصنافاً مختلفة عند التعارض).
  final List<AttemptEvidence> evidence;

  /// الأصناف التي لها دليل. أكثر من واحد ⇒ تعارض ⇒ [category] نقص بيانات.
  final List<AttemptCategory> candidates;

  /// سبب الحكم بجملة قصيرة.
  final String reason;

  Map<String, Object?> toJson() => {
        'number': number,
        'goal': goal,
        'category': category.name,
        'reason': reason,
        'candidates': [for (final c in candidates) c.name],
        'evidence': [for (final e in evidence) e.toJson()],
      };
}

class _Pattern {
  const _Pattern(this.category, this.label, this.source);
  final AttemptCategory category;
  final String label;
  final String source;
}

class NasiyahAttemptClassifier {
  const NasiyahAttemptClassifier._();

  /// أنماط صريحة (غير حساسة لحالة الأحرف). لا يُضاف نمط عام أو ملتبس مثل
  /// timeout وحده أو error وحده، لأنه قد يعني أكثر من صنف.
  static final List<_Pattern> _patterns = List<_Pattern>.unmodifiable(const [
    // ---- environment ----
    _Pattern(AttemptCategory.environmentIssue, 'sdk-missing',
        r'\bno (flutter |dart |android )?sdk\b|\b(flutter|dart|android) sdk (is )?(not|missing|unavailable)'),
    _Pattern(AttemptCategory.environmentIssue, 'command-not-found',
        r'command not found|is not recognized as an internal or external command'),
    _Pattern(AttemptCategory.environmentIssue, 'tool-not-installed',
        r'\bnot installed\b|\bnot available in (this|the) environment\b'),
    _Pattern(AttemptCategory.environmentIssue, 'network',
        r'connection (refused|reset|timed out)|network (is )?unreachable|no network|could not resolve host|name resolution'),
    _Pattern(AttemptCategory.environmentIssue, 'permission',
        r'permission denied|access is denied|operation not permitted'),
    _Pattern(AttemptCategory.environmentIssue, 'resources',
        r'no space left on device|disk full'),
    _Pattern(AttemptCategory.environmentIssue, 'arabic-environment',
        r'لا (يوجد|توجد|يتوفر|تتوفر) (sdk|flutter|dart|شبكة|اتصال)|غير مثبّت|غير مثبت|رُفض الإذن|تم رفض الإذن|نفدت المساحة'),
    // ---- code ----
    _Pattern(AttemptCategory.codeFailure, 'compile-error',
        r'compilation (error|failed)|compile error|failed to compile|\.dart:\d+:\d+: error'),
    _Pattern(AttemptCategory.codeFailure, 'syntax-error',
        r'syntax error|parse error|unexpected token'),
    _Pattern(AttemptCategory.codeFailure, 'undefined-symbol',
        r'(undefined|undeclared) (name|method|identifier|getter|setter|class|function)|cannot find symbol|the (method|getter|setter|function) .{1,80} isn.t defined'),
    _Pattern(AttemptCategory.codeFailure, 'runtime-exception',
        r'nosuchmethoderror|is not a subtype of type|null check operator used on a null value|unhandled exception|\b(state|range|format|argument|type)error\b|formatexception'),
    _Pattern(AttemptCategory.codeFailure, 'arabic-code',
        r'خطأ في الترجمة|خطأ برمجي|خطأ في الصياغة|خطأ نحوي'),
  ]);

  /// يقرأ سجل المحاولات (قراءة فقط عبر [NasiyahAttemptExtractor]) ويصنّف كل
  /// محاولة. السجل التالف يُرفض كاملاً بالرمز [AttemptLogCode.corrupt].
  static Future<AttemptLogOutcome<List<AttemptClassification>>> classifyAll(
      NasiyahAttemptLog log) async {
    final all = await NasiyahAttemptExtractor.extractAll(log);
    if (!all.ok) return AttemptLogOutcome.failure(all.code, all.message);
    return AttemptLogOutcome.success(classifyExtracts(all.value!));
  }

  static Future<AttemptLogOutcome<AttemptClassification>> classifyOne(
      NasiyahAttemptLog log, int number) async {
    final one = await NasiyahAttemptExtractor.extractOne(log, number);
    if (!one.ok) return AttemptLogOutcome.failure(one.code, one.message);
    return AttemptLogOutcome.success(classify(one.value!));
  }

  static List<AttemptClassification> classifyExtracts(
          List<AttemptExtract> extracts) =>
      List<AttemptClassification>.unmodifiable(
          [for (final e in extracts) classify(e)]);

  /// دالة نقية: تصنّف بيانات محاولة واحدة بأدلتها فقط.
  static AttemptClassification classify(AttemptExtract e) {
    AttemptClassification done(
      AttemptCategory category,
      List<AttemptEvidence> evidence,
      List<AttemptCategory> candidates,
      String reason,
    ) =>
        AttemptClassification(
          number: e.number,
          goal: e.goal,
          category: category,
          evidence: List<AttemptEvidence>.unmodifiable(evidence),
          candidates: List<AttemptCategory>.unmodifiable(candidates),
          reason: reason,
        );

    // --- نجاح: يلزم اختبار واحد على الأقل وكلها passed (نفس شرط سجل C17).
    if (e.result == AttemptState.success) {
      final consistent = e.tests.isNotEmpty &&
          e.tests.every((t) => t.status == AttemptTestStatus.passed) &&
          e.errors.isEmpty;
      if (!consistent) {
        return done(
            AttemptCategory.insufficientData,
            const [],
            const [],
            'The record says success but its tests or errors do not support it; '
            'not classified as success.');
      }
      return done(
          AttemptCategory.success,
          [
            AttemptEvidence(
                category: AttemptCategory.success,
                source: AttemptEvidenceSource.result,
                text: 'Recorded success; ${e.tests.length} test(s), all passed.'),
          ],
          const [AttemptCategory.success],
          'Recorded success with every recorded test passed.');
    }

    // --- لا نتيجة مسجلة.
    if (e.result == AttemptState.inProgress) {
      return done(AttemptCategory.insufficientData, const [], const [],
          'No result was recorded for this attempt (it did not finish).');
    }

    // --- فشل أو إيقاف: اجمع الأدلة الصريحة فقط.
    final evidence = <AttemptEvidence>[];

    for (final t in e.tests) {
      if (t.status == AttemptTestStatus.failed) {
        evidence.add(AttemptEvidence(
            category: AttemptCategory.testFailure,
            source: AttemptEvidenceSource.failedTest,
            text: t.detail,
            testName: t.name));
      }
    }

    void scan(AttemptEvidenceSource source, String text, {String? testName}) {
      for (final p in _patterns) {
        if (RegExp(p.source, caseSensitive: false).hasMatch(text)) {
          evidence.add(AttemptEvidence(
              category: p.category,
              source: source,
              text: text,
              testName: testName,
              pattern: p.label));
        }
      }
    }

    for (final err in e.errors) {
      switch (err.source) {
        case AttemptErrorSource.failureReason:
          scan(AttemptEvidenceSource.failureReason, err.text);
          break;
        case AttemptErrorSource.stopReason:
          scan(AttemptEvidenceSource.stopReason, err.text);
          break;
        case AttemptErrorSource.failedTest:
          scan(AttemptEvidenceSource.failedTest, err.text,
              testName: err.testName);
          break;
      }
    }
    for (final t in e.tests) {
      if (t.status == AttemptTestStatus.notRun) {
        scan(AttemptEvidenceSource.notRunTest, t.detail, testName: t.name);
      }
    }

    final candidates = <AttemptCategory>[];
    for (final c in AttemptCategory.values) {
      if (evidence.any((x) => x.category == c)) candidates.add(c);
    }

    if (candidates.isEmpty) {
      return done(
          AttemptCategory.insufficientData,
          evidence,
          candidates,
          'The recorded data gives no explicit evidence of a code failure, a '
          'test failure or an environment issue.');
    }
    if (candidates.length > 1) {
      return done(
          AttemptCategory.insufficientData,
          evidence,
          candidates,
          'Conflicting evidence for more than one category '
          '(${candidates.map((c) => c.name).join(', ')}); not guessed.');
    }
    final only = candidates.single;
    return done(only, evidence, candidates,
        'Explicit recorded evidence for ${only.name} only.');
  }
}
