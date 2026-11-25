import 'dart:io';

import 'nasiyah_attempt_analysis.dart';
import 'nasiyah_attempt_log.dart';
import 'nasiyah_lessons.dart';
import 'nasiyah_plan.dart';

/// C19-B — ربط الدروس المستخرجة (C19-A) بقرارات التطوير.
///
/// قبل اقتراح تطوير جديد تسترجع الناصية الدروس **المحفوظة** المرتبطة بالمهمة
/// وتستفيد منها لتجنب أخطاء سابقة وتحسين الاختيار. الوحدة **استشارية فقط**:
///  * لا تعدّل أي ملف ولا تنفّذ أي إجراء ولا تغيّر النسخة المستقرة. لا تكتب
///    على القرص إطلاقاً: تقرأ لقطة الدروس بـ [NasiyahLessonMiner.load] ولا
///    تستدعي `refresh()`. إن كانت اللقطة قديمة تُخبر بذلك ولا تُحدِّثها.
///  * لا تُغيّر [NasiyahPlan] ولا ترتيبه الأصلي؛ تُرجع مراجعة منفصلة.
///
/// القواعد (حتمية ومكتوبة؛ لا تشابه ولا تخمين):
///  1. **لا أثر بلا لقطة سليمة وحديثة.** حالة الاسترجاع ([LessonRecallStatus])
///     يجب أن تكون `ready`: اللقطة موجودة، بصمتها سليمة، ومبنية على رأس سجل
///     المحاولات الحالي. غير ذلك (`none` / `stale` / `unreadable`) يعني قراراً
///     مطابقاً تماماً لقرار بلا دروس، مع ملاحظة تشرح السبب.
///  2. **الارتباط بالمهمة حرفي.** درس يخص اختباراً (`testFailure:<اسم>` أو
///     `passed-test:<نوع>:<اسم>`) لا يرتبط إلا إن كان الاسم نفسه حرفياً ضمن
///     [TaskProposal.plannedTests]. درس بيئة يرتبط عبر جدول ثابت
///     ([NasiyahLessonAdvisor.requirementOfLabel]) بين اسم النمط ومتطلب تعلنه
///     المهمة في [TaskProposal.requirements]. درس شيفرة (`codeFailure`) يرتبط
///     إن مسّت المهمة ملف `.dart`. نمط بلا ارتباط معرَّف لا يُطبَّق أبداً.
///  3. **ما يفعله الدرس فقط:** (أ) يُضيف احتياطاً مكتوباً (نص إجراء الدرس
///     كما حُفظ) إلى القرار؛ (ب) يؤجّل المهمة ([DevelopmentStance.deferUntilResolved])
///     فقط إن كان متطلبها مسجَّلاً صراحةً غير متاح في [EnvironmentFacts]
///     **و** يوجد درس فشل بيئي متكرر حالي لهذا المتطلب. لا شيء يُحجب أو يُنفَّذ.
///  4. **كل استخدام مربوط بمصدره:** لكل درس مستخدم تُعاد المحاولات التي بُني
///     عليها ومدخلات السجل (رقم المدخل واسم ملفه وبصمته) كما حفظها C19-A.
///  5. **الارتباط ليس سبباً.** القرار لا يدّعي علّة؛ وثقة كل درس تُعرض كما هي.
///  6. تأجيل مهمة يُؤجّل معها كل مهمة تعتمد عليها (`dependsOn`)، فلا يظهر ترتيب
///     يقدّم تابعاً على متبوعه.

// ---------------------------------------------------------------- recall

/// حالة استرجاع الدروس.
enum LessonRecallStatus {
  /// لقطة سليمة وحديثة: تؤثر في القرار.
  ready,

  /// لم تُحفظ دروس بعد.
  none,

  /// اللقطة سليمة لكنها مبنية على حالة سجل أقدم: لا تؤثر في القرار.
  stale,

  /// اللقطة أو السجل تالف أو تعذّرت قراءته: لا تؤثر في القرار.
  unreadable,
}

class RecalledEntry {
  const RecalledEntry({
    required this.seq,
    required this.fileName,
    required this.type,
    required this.hash,
  });

  final int seq;
  final String fileName;
  final String type;
  final String hash;

  Map<String, Object?> toJson() =>
      {'seq': seq, 'fileName': fileName, 'type': type, 'hash': hash};
}

class RecalledSource {
  const RecalledSource({
    required this.attempt,
    required this.goal,
    required this.entries,
  });

  final int attempt;
  final String goal;
  final List<RecalledEntry> entries;

  Map<String, Object?> toJson() => {
        'attempt': attempt,
        'goal': goal,
        'entries': [for (final e in entries) e.toJson()],
      };
}

/// درس كما يراه المستشار: نسخة خفيفة من [Lesson] أو من JSON المحفوظ.
class RecalledLesson {
  const RecalledLesson({
    required this.id,
    required this.kind,
    required this.key,
    required this.statement,
    required this.confidence,
    required this.attempts,
    required this.contraryAttempts,
    required this.sources,
    this.action,
    this.derivedFrom,
  });

  final String id;
  final LessonKind kind;
  final String key;
  final String statement;
  final AnalysisConfidence confidence;
  final List<int> attempts;
  final List<int> contraryAttempts;
  final List<RecalledSource> sources;
  final String? action;
  final String? derivedFrom;

  /// الجزء قبل أول `:` من التوقيع (مثل `environmentIssue` أو `verified-by`).
  String get category => key.substring(0, key.indexOf(':'));

  /// الجزء بعد أول `:` من التوقيع (اسم النمط أو الاختبار).
  String get label => key.substring(key.indexOf(':') + 1);

  factory RecalledLesson.fromLesson(Lesson l) => RecalledLesson(
        id: l.id,
        kind: l.kind,
        key: l.key,
        statement: l.statement,
        confidence: l.confidence,
        attempts: List<int>.unmodifiable(l.attemptNumbers),
        contraryAttempts: List<int>.unmodifiable(l.contraryAttempts),
        action: l.action,
        derivedFrom: l.derivedFrom,
        sources: List<RecalledSource>.unmodifiable([
          for (final s in l.sources)
            RecalledSource(
              attempt: s.attempt,
              goal: s.goal,
              entries: List<RecalledEntry>.unmodifiable([
                for (final r in s.supportingEntries)
                  RecalledEntry(
                      seq: r.seq,
                      fileName: r.fileName,
                      type: r.type,
                      hash: r.hash)
              ]),
            )
        ]),
      );

  /// يقرأ درساً من JSON المحفوظ ([Lesson.toJson]). يرمي [FormatException]
  /// عند أي شكل غير متوقع (فتُعدّ اللقطة غير مقروءة ولا يُخمَّن شيء).
  factory RecalledLesson.fromJson(Map<String, Object?> j) {
    final key = _str(j['key']);
    if (!key.contains(':')) {
      throw FormatException('Lesson key has no ":" separator: $key');
    }
    return RecalledLesson(
      id: _str(j['id']),
      kind: _enum(LessonKind.values, j['kind']),
      key: key,
      statement: _str(j['statement']),
      confidence: _enum(AnalysisConfidence.values, j['confidence']),
      attempts: List<int>.unmodifiable(_ints(j['attempts'])),
      contraryAttempts: List<int>.unmodifiable(_ints(j['contraryAttempts'])),
      action: j['action'] == null ? null : _str(j['action']),
      derivedFrom: j['derivedFrom'] == null ? null : _str(j['derivedFrom']),
      sources: List<RecalledSource>.unmodifiable([
        for (final s in _list(j['sources']))
          RecalledSource(
            attempt: _int(_map(s)['attempt']),
            goal: _str(_map(s)['goal']),
            entries: List<RecalledEntry>.unmodifiable([
              for (final e in _list(_map(s)['supportingEntries']))
                RecalledEntry(
                  seq: _int(_map(e)['seq']),
                  fileName: _str(_map(e)['fileName']),
                  type: _str(_map(e)['type']),
                  hash: _str(_map(e)['hash']),
                )
            ]),
          )
      ]),
    );
  }

  static String _str(Object? v) {
    if (v is String && v.isNotEmpty) return v;
    throw FormatException('Expected a non-empty string, got: $v');
  }

  static int _int(Object? v) {
    if (v is int) return v;
    throw FormatException('Expected an integer, got: $v');
  }

  static List<Object?> _list(Object? v) {
    if (v is List) return v.cast<Object?>();
    throw FormatException('Expected a list, got: $v');
  }

  static Map<String, Object?> _map(Object? v) {
    if (v is Map) return Map<String, Object?>.from(v);
    throw FormatException('Expected an object, got: $v');
  }

  static List<int> _ints(Object? v) => [for (final x in _list(v)) _int(x)];

  static T _enum<T extends Enum>(List<T> values, Object? name) {
    for (final v in values) {
      if (v.name == name) return v;
    }
    throw FormatException('Unknown value "$name" for ${values.first.runtimeType}');
  }
}

/// نتيجة استرجاع الدروس.
class LessonRecall {
  const LessonRecall._(this.status, this.lessons, this.message,
      this.logFingerprint, this.generatedAt, this.hash);

  /// لقطة سليمة وحديثة.
  const LessonRecall.ready(List<RecalledLesson> lessons,
      {String logFingerprint = '', String generatedAt = '', String hash = ''})
      : this._(LessonRecallStatus.ready, lessons, 'ok', logFingerprint,
            generatedAt, hash);

  /// لم تُحفظ دروس.
  const LessonRecall.none(
      [String message = 'No lessons have been saved yet.'])
      : this._(LessonRecallStatus.none, const <RecalledLesson>[], message, '',
            '', '');

  /// لقطة سليمة لكن قديمة: [lessons] للعرض فقط ولا تؤثر في القرار.
  const LessonRecall.stale(List<RecalledLesson> lessons,
      {String message =
          'The saved lessons were built on an older attempt log; refresh '
              'them before relying on them.',
      String logFingerprint = '',
      String generatedAt = '',
      String hash = ''})
      : this._(LessonRecallStatus.stale, lessons, message, logFingerprint,
            generatedAt, hash);

  /// تالفة أو غير مقروءة.
  const LessonRecall.unreadable(String message)
      : this._(LessonRecallStatus.unreadable, const <RecalledLesson>[],
            message, '', '', '');

  final LessonRecallStatus status;
  final List<RecalledLesson> lessons;
  final String message;
  final String logFingerprint;
  final String generatedAt;
  final String hash;

  /// هل يحق للدروس أن تؤثر في القرار؟
  bool get usable => status == LessonRecallStatus.ready;
}

// -------------------------------------------------------------- the task

/// مهمة تطوير مقترحة، بالقدر الذي يحتاجه الربط بالدروس.
class TaskProposal {
  const TaskProposal({
    required this.id,
    required this.title,
    this.filesModify = const <String>[],
    this.filesCreate = const <String>[],
    this.plannedTests = const <String>[],
    this.requirements = const <String>{},
    this.dependsOn = const <String>[],
  });

  /// من خطوة في خطة C10. أسماء الاختبارات والمتطلبات لا تعرفها الخطة، فتُمرَّر
  /// صراحةً؛ وإلا بقيت فارغة ولا يُخمَّن شيء منها.
  factory TaskProposal.fromPlanStep(PlanStep step,
          {List<String> plannedTests = const <String>[],
          Set<String> requirements = const <String>{}}) =>
      TaskProposal(
        id: step.id,
        title: step.title,
        filesModify: step.filesModify,
        filesCreate: step.filesCreate,
        plannedTests: plannedTests,
        requirements: requirements,
        dependsOn: step.dependsOn,
      );

  final String id;
  final String title;
  final List<String> filesModify;
  final List<String> filesCreate;

  /// أسماء الاختبارات التي تنوي المهمة تسجيلها، بالاسم الحرفي كما ستُسجَّل في
  /// سجل المحاولات.
  final List<String> plannedTests;

  /// متطلبات المهمة من مجموعة [NasiyahLessonAdvisor.knownRequirements].
  final Set<String> requirements;
  final List<String> dependsOn;

  bool get touchesDartCode => [...filesModify, ...filesCreate]
      .any((f) => f.toLowerCase().endsWith('.dart'));
}

/// حقائق معروفة عن البيئة وقت القرار. [unavailable] متطلبات **معروف صراحةً**
/// أنها غير متاحة؛ ما لم يُذكر هنا لا يُفترض غيابه.
class EnvironmentFacts {
  const EnvironmentFacts({this.unavailable = const <String>{}});
  final Set<String> unavailable;
}

// -------------------------------------------------------------- decision

enum DevelopmentStance { proceed, proceedWithPrecautions, deferUntilResolved }

/// لماذا ارتبط درس بالمهمة.
enum LessonRelevance {
  /// اختبار مخطَّط له فشل متكرراً في السجل.
  recurringFailedTestPlanned,

  /// متطلب تعلنه المهمة سُجِّل فشل بيئي متكرر بسببه، وهو الآن غير متاح.
  requirementUnavailable,

  /// متطلب تعلنه المهمة سُجِّل فشل بيئي متكرر بسببه (توافره غير مسجَّل غياباً).
  requirementNeeded,

  /// المهمة تمسّ ملف `.dart` وسُجِّل فشل شيفرة متكرر.
  codeFilesTouched,

  /// اختبار مخطَّط له نجح في محاولات ناجحة متكررة.
  provenTestPlanned,

  /// المهمة بلا اختبار مخطَّط وسُجِّل نمط نجاح يحمل اختباراً حقيقياً.
  noTestPlanned,
}

class LessonUse {
  const LessonUse({
    required this.lesson,
    required this.relevance,
    required this.why,
  });

  final RecalledLesson lesson;
  final LessonRelevance relevance;
  final String why;

  Map<String, Object?> toJson() => {
        'lessonId': lesson.id,
        'kind': lesson.kind.name,
        'key': lesson.key,
        'confidence': lesson.confidence.name,
        'relevance': relevance.name,
        'why': why,
        'statement': lesson.statement,
        'attempts': lesson.attempts,
        'contraryAttempts': lesson.contraryAttempts,
        'sources': [for (final s in lesson.sources) s.toJson()],
      };
}

enum PrecautionOrigin {
  /// نص إجراء درس `avoidanceAction` كما حُفظ (من كتالوج C19-A).
  lessonAction,

  /// نص ثابت في المستشار، مرتبط بدرس نجاح.
  advisorRule,
}

class Precaution {
  const Precaution({
    required this.text,
    required this.lessonId,
    required this.origin,
  });

  final String text;

  /// الدرس الذي جاء منه الاحتياط (يظهر مع مصادره في [DevelopmentDecision.uses]).
  final String lessonId;
  final PrecautionOrigin origin;

  Map<String, Object?> toJson() =>
      {'text': text, 'lessonId': lessonId, 'origin': origin.name};
}

class DevelopmentDecision {
  const DevelopmentDecision({
    required this.taskId,
    required this.stance,
    required this.recallStatus,
    required this.uses,
    required this.precautions,
    required this.deferReasons,
    required this.unmatchedLessonIds,
    required this.notes,
  });

  final String taskId;
  final DevelopmentStance stance;
  final LessonRecallStatus recallStatus;

  /// الدروس المستخدمة فعلاً، مع مصادرها.
  final List<LessonUse> uses;
  final List<Precaution> precautions;
  final List<String> deferReasons;

  /// دروس موجودة في اللقطة لم ترتبط بالمهمة (لا تؤثر).
  final List<String> unmatchedLessonIds;
  final List<String> notes;

  /// ثابت: الوحدة لا تنفّذ أي تعديل.
  bool get autoChangesApplied => false;

  /// ثابت: الارتباط ليس سبباً مؤكداً.
  bool get causeEstablished => false;

  /// معرّفات الدروس التي أثّرت في القرار.
  List<String> get usedLessonIds => [for (final u in uses) u.lesson.id];

  DevelopmentDecision withDeferral(String reason) => DevelopmentDecision(
        taskId: taskId,
        stance: DevelopmentStance.deferUntilResolved,
        recallStatus: recallStatus,
        uses: uses,
        precautions: precautions,
        deferReasons: List<String>.unmodifiable([...deferReasons, reason]),
        unmatchedLessonIds: unmatchedLessonIds,
        notes: notes,
      );

  Map<String, Object?> toJson() => {
        'taskId': taskId,
        'stance': stance.name,
        'recallStatus': recallStatus.name,
        'uses': [for (final u in uses) u.toJson()],
        'precautions': [for (final p in precautions) p.toJson()],
        'deferReasons': deferReasons,
        'unmatchedLessonIds': unmatchedLessonIds,
        'notes': notes,
        'autoChangesApplied': autoChangesApplied,
        'causeEstablished': causeEstablished,
      };

  /// عرض عربي موجز للقرار والدروس المستخدمة ومصادرها.
  String summaryAr() {
    final b = StringBuffer();
    b.writeln('المهمة: $taskId');
    b.writeln('القرار: ${_stanceAr(stance)}');
    if (uses.isEmpty) {
      b.writeln('الدروس المستخدمة: لا شيء.');
    } else {
      b.writeln('الدروس المستخدمة:');
      for (final u in uses) {
        final l = u.lesson;
        b.writeln('- ${l.id} (${l.key}) — الثقة: ${_confAr(l.confidence)}');
        for (final s in l.sources) {
          final files = [for (final e in s.entries) e.fileName].join('، ');
          b.writeln('  المصدر: المحاولة #${s.attempt} «${s.goal}» — المدخلات: $files');
        }
      }
    }
    for (final p in precautions) {
      b.writeln('احتياط: ${p.text}');
    }
    for (final r in deferReasons) {
      b.writeln('سبب التأجيل: $r');
    }
    for (final n in notes) {
      b.writeln('ملاحظة: $n');
    }
    b.writeln('لم يُنفَّذ أي تعديل تلقائي. الدروس ارتباطات مسجَّلة لا أسباب مثبتة.');
    return b.toString();
  }

  static String _stanceAr(DevelopmentStance s) {
    switch (s) {
      case DevelopmentStance.proceed:
        return 'المتابعة';
      case DevelopmentStance.proceedWithPrecautions:
        return 'المتابعة مع احتياطات';
      case DevelopmentStance.deferUntilResolved:
        return 'التأجيل حتى يُعالج المتطلب';
    }
  }

  static String _confAr(AnalysisConfidence c) {
    switch (c) {
      case AnalysisConfidence.high:
        return 'مرتفعة';
      case AnalysisConfidence.medium:
        return 'متوسطة';
      case AnalysisConfidence.low:
        return 'منخفضة';
    }
  }
}

/// مراجعة خطة كاملة: الترتيب الأصلي لا يتغير في [NasiyahPlan]؛ هذا ترتيب مقترح.
class PlanReview {
  const PlanReview({
    required this.originalOrder,
    required this.decisions,
    required this.recallStatus,
  });

  final List<String> originalOrder;

  /// القرارات بالترتيب المقترح.
  final List<DevelopmentDecision> decisions;
  final LessonRecallStatus recallStatus;

  List<String> get recommendedOrder => [for (final d in decisions) d.taskId];
  bool get reordered {
    final a = originalOrder;
    final b = recommendedOrder;
    if (a.length != b.length) return true;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return true;
    }
    return false;
  }

  Map<String, Object?> toJson() => {
        'originalOrder': originalOrder,
        'recommendedOrder': recommendedOrder,
        'reordered': reordered,
        'recallStatus': recallStatus.name,
        'decisions': [for (final d in decisions) d.toJson()],
        'autoChangesApplied': false,
      };
}

// --------------------------------------------------------------- advisor

class NasiyahLessonAdvisor {
  NasiyahLessonAdvisor({Future<Directory> Function()? baseDirectory})
      : _miner = NasiyahLessonMiner(baseDirectory: baseDirectory);

  final NasiyahLessonMiner _miner;

  /// المتطلبات المعروفة (قيم ثابتة).
  static const Set<String> knownRequirements = {
    'sdk',
    'cli-tools',
    'network',
    'file-access',
    'disk-space',
  };

  /// ربط ثابت بين اسم نمط فشل بيئي (C18-B) ومتطلب. نمط غير مذكور هنا لا
  /// يُطبَّق على أي مهمة.
  static const Map<String, String> requirementOfLabel = {
    'sdk-missing': 'sdk',
    'command-not-found': 'cli-tools',
    'tool-not-installed': 'cli-tools',
    'network': 'network',
    'permission': 'file-access',
    'resources': 'disk-space',
  };

  /// احتياط ثابت مرتبط بدرس نجاح `verified-by:*` حين لا تخطط المهمة لاختبار.
  static const String planATestRule =
      'Plan at least one real or dart test for this task: attempts recorded '
      'as successful had a passed test of that kind.';

  // ----------------------------------------------------------------- IO

  /// يسترجع الدروس المحفوظة (قراءة فقط). لا يكتب ولا يُحدّث اللقطة.
  Future<LessonRecall> recall() async {
    final stored = await _miner.load();
    if (!stored.ok) {
      if (stored.code == AttemptLogCode.notFound) {
        return LessonRecall.none(stored.message);
      }
      return LessonRecall.unreadable(stored.message);
    }
    final List<RecalledLesson> lessons;
    try {
      lessons = [
        for (final m in stored.value!.lessons) RecalledLesson.fromJson(m)
      ];
    } catch (e) {
      return LessonRecall.unreadable('The saved lessons have an unexpected '
          'shape and were not used: $e');
    }
    final current = await _miner.isCurrent();
    if (!current.ok) {
      return LessonRecall.unreadable(
          'Could not compare the saved lessons with the attempt log, so they '
          'were not used: ${current.message}');
    }
    if (current.value != true) {
      return LessonRecall.stale(lessons,
          logFingerprint: stored.value!.logFingerprint,
          generatedAt: stored.value!.generatedAt,
          hash: stored.value!.hash);
    }
    return LessonRecall.ready(lessons,
        logFingerprint: stored.value!.logFingerprint,
        generatedAt: stored.value!.generatedAt,
        hash: stored.value!.hash);
  }

  /// يسترجع الدروس ثم يقرّر في مهمة واحدة.
  Future<DevelopmentDecision> advise(TaskProposal task,
      {EnvironmentFacts env = const EnvironmentFacts()}) async {
    return decide(task, await recall(), env: env);
  }

  /// يسترجع الدروس ثم يراجع خطة C10 كاملة دون تغيير الخطة نفسها.
  Future<PlanReview> reviewPlan(
    NasiyahPlan plan, {
    Map<String, Set<String>> requirements = const {},
    Map<String, List<String>> plannedTests = const {},
    EnvironmentFacts env = const EnvironmentFacts(),
  }) async {
    return reviewSteps(plan.steps, await recall(),
        requirements: requirements, plannedTests: plannedTests, env: env);
  }

  // ---------------------------------------------------------------- pure

  /// قرار نقي (بلا قرص) في مهمة واحدة.
  static DevelopmentDecision decide(TaskProposal task, LessonRecall recall,
      {EnvironmentFacts env = const EnvironmentFacts()}) {
    final notes = <String>[];
    if (!recall.usable) {
      notes.add(_recallNote(recall));
      return DevelopmentDecision(
        taskId: task.id,
        stance: DevelopmentStance.proceed,
        recallStatus: recall.status,
        uses: const <LessonUse>[],
        precautions: const <Precaution>[],
        deferReasons: const <String>[],
        unmatchedLessonIds: const <String>[],
        notes: List<String>.unmodifiable(notes),
      );
    }
    for (final r in task.requirements) {
      if (!knownRequirements.contains(r)) {
        notes.add('Requirement "$r" is not a known requirement; it was '
            'ignored when matching lessons.');
      }
    }

    final uses = <LessonUse>[];
    final unmatched = <String>[];
    for (final l in recall.lessons) {
      if (l.confidence == AnalysisConfidence.low) continue;
      final rel = _relevance(l, task, env);
      if (rel == null) {
        unmatched.add(l.id);
        continue;
      }
      uses.add(LessonUse(lesson: l, relevance: rel, why: _why(l, rel, task)));
    }
    uses.sort((a, b) {
      final c = a.lesson.key.compareTo(b.lesson.key);
      if (c != 0) return c;
      final k = a.lesson.kind.index.compareTo(b.lesson.kind.index);
      return k != 0 ? k : a.lesson.id.compareTo(b.lesson.id);
    });
    unmatched.sort();

    final precautions = <Precaution>[];
    final seen = <String>{};
    void addPrecaution(Precaution p) {
      if (seen.add(p.text)) precautions.add(p);
    }

    final deferReasons = <String>[];
    for (final u in uses) {
      final l = u.lesson;
      if (l.kind == LessonKind.avoidanceAction && l.action != null) {
        addPrecaution(Precaution(
            text: l.action!,
            lessonId: l.id,
            origin: PrecautionOrigin.lessonAction));
      }
      if (u.relevance == LessonRelevance.noTestPlanned) {
        addPrecaution(Precaution(
            text: planATestRule,
            lessonId: l.id,
            origin: PrecautionOrigin.advisorRule));
      }
      if (u.relevance == LessonRelevance.requirementUnavailable &&
          l.kind == LessonKind.failureReason) {
        final req = requirementOfLabel[l.label]!;
        deferReasons.add('The requirement "$req" is recorded as unavailable '
            'and lesson ${l.id} records the failure signature "${l.key}" in '
            'attempts ${_nums(l.attempts)}.');
      }
    }

    final DevelopmentStance stance;
    if (deferReasons.isNotEmpty) {
      stance = DevelopmentStance.deferUntilResolved;
    } else if (precautions.isNotEmpty) {
      stance = DevelopmentStance.proceedWithPrecautions;
    } else {
      stance = DevelopmentStance.proceed;
    }
    if (uses.isEmpty) {
      notes.add('No saved lesson applies to this task.');
    }
    return DevelopmentDecision(
      taskId: task.id,
      stance: stance,
      recallStatus: recall.status,
      uses: List<LessonUse>.unmodifiable(uses),
      precautions: List<Precaution>.unmodifiable(precautions),
      deferReasons: List<String>.unmodifiable(deferReasons),
      unmatchedLessonIds: List<String>.unmodifiable(unmatched),
      notes: List<String>.unmodifiable(notes),
    );
  }

  /// مراجعة نقية لخطوات خطة. الترتيب المقترح: الخطوات غير المؤجَّلة بترتيبها
  /// الأصلي ثم المؤجَّلة بترتيبها الأصلي. تأجيل خطوة يؤجّل كل خطوة تعتمد عليها.
  static PlanReview reviewSteps(
    List<PlanStep> steps,
    LessonRecall recall, {
    Map<String, Set<String>> requirements = const {},
    Map<String, List<String>> plannedTests = const {},
    EnvironmentFacts env = const EnvironmentFacts(),
  }) {
    final decided = <String, DevelopmentDecision>{};
    final deferred = <String>{};
    for (final s in steps) {
      final task = TaskProposal.fromPlanStep(s,
          plannedTests: plannedTests[s.id] ?? const <String>[],
          requirements: requirements[s.id] ?? const <String>{});
      var d = decide(task, recall, env: env);
      if (d.stance != DevelopmentStance.deferUntilResolved) {
        for (final dep in s.dependsOn) {
          if (deferred.contains(dep)) {
            d = d.withDeferral('It depends on step "$dep", which is deferred.');
            break;
          }
        }
      }
      if (d.stance == DevelopmentStance.deferUntilResolved) {
        deferred.add(s.id);
      }
      decided[s.id] = d;
    }
    final ordered = <DevelopmentDecision>[
      for (final s in steps)
        if (!deferred.contains(s.id)) decided[s.id]!,
      for (final s in steps)
        if (deferred.contains(s.id)) decided[s.id]!,
    ];
    return PlanReview(
      originalOrder: [for (final s in steps) s.id],
      decisions: List<DevelopmentDecision>.unmodifiable(ordered),
      recallStatus: recall.status,
    );
  }

  // ------------------------------------------------------------- helpers

  static LessonRelevance? _relevance(
      RecalledLesson l, TaskProposal task, EnvironmentFacts env) {
    switch (l.category) {
      case 'testFailure':
        return task.plannedTests.contains(l.label)
            ? LessonRelevance.recurringFailedTestPlanned
            : null;
      case 'environmentIssue':
        final req = requirementOfLabel[l.label];
        if (req == null || !task.requirements.contains(req)) return null;
        return env.unavailable.contains(req)
            ? LessonRelevance.requirementUnavailable
            : LessonRelevance.requirementNeeded;
      case 'codeFailure':
        return task.touchesDartCode ? LessonRelevance.codeFilesTouched : null;
      case 'passed-test':
        // التوقيع: passed-test:<kind>:<name> — الاسم بعد النوع.
        final cut = l.label.indexOf(':');
        if (cut < 0) return null;
        final name = l.label.substring(cut + 1);
        return task.plannedTests.contains(name)
            ? LessonRelevance.provenTestPlanned
            : null;
      case 'verified-by':
        return task.plannedTests.isEmpty ? LessonRelevance.noTestPlanned : null;
    }
    return null;
  }

  static String _why(RecalledLesson l, LessonRelevance r, TaskProposal t) {
    switch (r) {
      case LessonRelevance.recurringFailedTestPlanned:
        return 'The task plans the test "${l.label}", which was recorded as '
            'failed in attempts ${_nums(l.attempts)}.';
      case LessonRelevance.requirementUnavailable:
        return 'The task needs "${requirementOfLabel[l.label]}", which is '
            'recorded as unavailable; "${l.key}" recurred in attempts '
            '${_nums(l.attempts)}.';
      case LessonRelevance.requirementNeeded:
        return 'The task needs "${requirementOfLabel[l.label]}"; "${l.key}" '
            'recurred in attempts ${_nums(l.attempts)}.';
      case LessonRelevance.codeFilesTouched:
        return 'The task touches Dart files and "${l.key}" recurred in '
            'attempts ${_nums(l.attempts)}.';
      case LessonRelevance.provenTestPlanned:
        return 'The task plans a test that passed in successful attempts '
            '${_nums(l.attempts)} ("${l.key}").';
      case LessonRelevance.noTestPlanned:
        return 'The task plans no test, while attempts ${_nums(l.attempts)} '
            'were recorded as successful with a passed real or dart test.';
    }
  }

  static String _recallNote(LessonRecall r) {
    switch (r.status) {
      case LessonRecallStatus.none:
        return 'No lessons were applied: ${r.message}';
      case LessonRecallStatus.stale:
        return 'No lessons were applied: ${r.message} '
            '(${r.lessons.length} saved lessons were not used).';
      case LessonRecallStatus.unreadable:
        return 'No lessons were applied: ${r.message}';
      case LessonRecallStatus.ready:
        return 'ok';
    }
  }

  static String _nums(List<int> n) => [for (final x in n) '#$x'].join(', ');
}
