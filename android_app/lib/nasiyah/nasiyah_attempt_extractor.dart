import 'nasiyah_attempt_log.dart';

/// C18-A — استخراج بيانات كل محاولة تطوير من سجل C17.
///
/// قراءة فقط: تستعمل [NasiyahAttemptLog.attempts] (التي تتحقق من سلسلة
/// البصمات وترفض السجل التالف كاملاً)، ولا تكتب ولا تعدّل ولا تحذف شيئاً في
/// السجل، ولا تنشئ تخزيناً جديداً. تعيد ما سُجِّل حرفياً فقط:
///  * الهدف.
///  * النتيجة (قيد التنفيذ / نجاح / فشل / إيقاف). المحاولة التي لم تنتهِ تبقى
///    "قيد التنفيذ" ولا تُعرض نجاحاً.
///  * الأخطاء المسجلة: سبب الفشل، سبب الإيقاف، والاختبارات التي سُجِّلت فاشلة.
///  * الاختبارات المسجلة كما هي (الاسم، النوع، الحالة، التفصيل).
///
/// لا تحليل للأسباب هنا: النصوص تُنقل كما كُتبت دون تفسير أو تصنيف أو استنتاج.

/// مصدر الخطأ المسجَّل.
enum AttemptErrorSource { failureReason, stopReason, failedTest }

class AttemptExtractedError {
  const AttemptExtractedError({
    required this.source,
    required this.text,
    this.testName,
  });

  final AttemptErrorSource source;

  /// نص الخطأ كما سُجِّل: سبب الفشل أو سبب الإيقاف أو تفصيل الاختبار الفاشل
  /// (قد يكون فارغاً إن لم يُسجَّل تفصيل).
  final String text;

  /// اسم الاختبار عندما يكون [source] هو [AttemptErrorSource.failedTest].
  final String? testName;

  Map<String, Object?> toJson() => {
        'source': source.name,
        'text': text,
        'testName': testName,
      };
}

class AttemptExtractedTest {
  const AttemptExtractedTest({
    required this.name,
    required this.kind,
    required this.status,
    required this.detail,
  });

  final String name;
  final AttemptTestKind kind;
  final AttemptTestStatus status;
  final String detail;

  Map<String, Object?> toJson() => {
        'name': name,
        'kind': kind.name,
        'status': status.name,
        'detail': detail,
      };
}

class AttemptExtract {
  const AttemptExtract({
    required this.number,
    required this.goal,
    required this.result,
    required this.errors,
    required this.tests,
  });

  /// رقم المحاولة الدائم في السجل (للتعريف فقط).
  final int number;
  final String goal;

  /// النتيجة المسجلة؛ [AttemptState.inProgress] تعني أنه لا توجد نتيجة مسجلة.
  final AttemptState result;
  final List<AttemptExtractedError> errors;
  final List<AttemptExtractedTest> tests;

  Map<String, Object?> toJson() => {
        'number': number,
        'goal': goal,
        'result': result.name,
        'errors': [for (final e in errors) e.toJson()],
        'tests': [for (final t in tests) t.toJson()],
      };
}

class NasiyahAttemptExtractor {
  const NasiyahAttemptExtractor._();

  /// يقرأ سجل المحاولات ويعيد بيانات كل محاولة بترتيب أرقامها. إن كان السجل
  /// تالفاً يعيد فشلاً بالرمز [AttemptLogCode.corrupt] دون قراءة جزئية ودون
  /// مسّ أي ملف.
  static Future<AttemptLogOutcome<List<AttemptExtract>>> extractAll(
      NasiyahAttemptLog log) async {
    final all = await log.attempts();
    if (!all.ok) return AttemptLogOutcome.failure(all.code, all.message);
    return AttemptLogOutcome.success(fromRecords(all.value!));
  }

  /// يستخرج بيانات محاولة واحدة بحسب رقمها.
  static Future<AttemptLogOutcome<AttemptExtract>> extractOne(
      NasiyahAttemptLog log, int number) async {
    final one = await log.attempt(number);
    if (!one.ok) return AttemptLogOutcome.failure(one.code, one.message);
    return AttemptLogOutcome.success(fromRecord(one.value!));
  }

  static List<AttemptExtract> fromRecords(List<AttemptRecord> records) =>
      List<AttemptExtract>.unmodifiable([for (final r in records) fromRecord(r)]);

  /// دالة نقية (دون قراءة قرص): تحوّل سجل محاولة إلى بياناتها المستخرجة.
  static AttemptExtract fromRecord(AttemptRecord r) {
    final errors = <AttemptExtractedError>[];
    final failure = r.failureReason;
    if (failure != null) {
      errors.add(AttemptExtractedError(
          source: AttemptErrorSource.failureReason, text: failure));
    }
    final stop = r.stopReason;
    if (stop != null) {
      errors.add(AttemptExtractedError(
          source: AttemptErrorSource.stopReason, text: stop));
    }
    for (final t in r.tests) {
      if (t.status == AttemptTestStatus.failed) {
        errors.add(AttemptExtractedError(
            source: AttemptErrorSource.failedTest,
            text: t.detail,
            testName: t.name));
      }
    }
    return AttemptExtract(
      number: r.number,
      goal: r.goal,
      result: r.state,
      errors: List<AttemptExtractedError>.unmodifiable(errors),
      tests: List<AttemptExtractedTest>.unmodifiable([
        for (final t in r.tests)
          AttemptExtractedTest(
              name: t.name, kind: t.kind, status: t.status, detail: t.detail),
      ]),
    );
  }
}
