import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path_provider/path_provider.dart';

import 'nasiyah_attempt_analysis.dart';
import 'nasiyah_attempt_classifier.dart';
import 'nasiyah_attempt_extractor.dart';
import 'nasiyah_attempt_log.dart';

/// C19-A — استخراج دروس قابلة لإعادة الاستخدام من سجل المحاولات (C17) ونتائج
/// تحليلها (C18)، وحفظها ليستفيد منها التطوير اللاحق.
///
/// ثلاثة أنواع من الدروس ([LessonKind]):
///  * [LessonKind.successPattern]   نمط نجاح متكرر.
///  * [LessonKind.failureReason]    سبب فشل مسجَّل متكرر.
///  * [LessonKind.avoidanceAction]  إجراء مفيد لتجنب خطأ متكرر.
///
/// القواعد (حتمية ومكتوبة، ليست احتمالاً إحصائياً):
///  1. لا درس بلا مصدر: كل درس يحمل [Lesson.sources]؛ لكل مصدر المحاولة
///     (رقمها وهدفها) ومدخلات السجل الداعمة (رقم المدخل واسم ملفه وبصمته)
///     والأدلة المسجَّلة المطابقة والاختبارات المطابقة.
///  2. «متكرر» يعني محاولتين مختلفتين على الأقل ([NasiyahLessonMiner.minAttempts])
///     لهما التوقيع نفسه تماماً. التوقيع يُقارَن بالمطابقة الحرفية (اسم نمط
///     المصنِّف، أو اسم اختبار كما سُجِّل)؛ لا تشابه ولا تخمين.
///  3. لا درس عند نقص الأدلة: تُستعمل فقط نتائج التحليل التي
///     [AttemptFinding.evidenceSufficient] فيها true وثقتها ليست منخفضة. ما لم
///     يبلغ العدد الأدنى بهذه الشروط لا يصبح درساً، ويُسجَّل في
///     [LessonSet.skipped] مع السبب ([LessonSkipReason]) كي لا يضيع ولا يُخفى.
///  4. ثقة الدرس = أضعف ثقة بين مصادره؛ ولا تبلغ «مرتفعة» إلا بثلاث محاولات
///     فأكثر ([NasiyahLessonMiner.highConfidenceMinAttempts]).
///  5. الارتباط ليس سبباً: [Lesson.causeEstablished] ثابت `false`. «سبب الفشل»
///     هنا هو ما سُجِّل في السجل، لا علّة مثبتة.
///  6. الإجراء الوقائي ([LessonKind.avoidanceAction]) لا يُنشأ إلا لسبب فشل
///     اجتاز القواعد أعلاه، ونصه من كتالوج ثابت ([NasiyahLessonMiner.actionCatalog])
///     مفتاحه اسم النمط؛ نمط بلا مدخل في الكتالوج لا يُنتج إجراءً (لا يُختلق).
///     ثقته لا تتجاوز «متوسطة» لأن الكتالوج اقتراح لا دليل مسجَّل على نفعه.
///  7. الدليل المعاكس: لدرس مرتبط باسم اختبار تُذكر في
///     [Lesson.contraryAttempts] المحاولات التي سُجِّل فيها الاختبار نفسه بحالة
///     معاكسة؛ معلومة ولا تغيّر الثقة.
///
/// الحفظ: ملف واحد `nasiyah_lessons/lessons.json` بجوار `nasiyah_attempt_log`
/// (لا داخل `nasiyah_workspaces` كي لا يعدّه مدير النسخ نسخة عمل)، بالكتابة
/// الذرية (ملف مؤقت ثم إعادة تسمية)، ويحمل بصمة SHA-256 لمحتواه وبصمة رأس
/// سجل المحاولات الذي بُني عليه. الدروس مشتقة قابلة لإعادة الاشتقاق من السجل،
/// فلا تُحفظ إلا لقطة واحدة؛ الكتابة لا تتم إن لم يتغير المحتوى.
/// الملف التالف لا يُستبدل ولا يُصلَح تلقائياً (يُرفض بالرمز
/// [AttemptLogCode.corrupt]).
///
/// قراءة فقط من السجل: لا يُكتب فيه ولا يُحذف منه ولا يُعدَّل أي مدخل.

enum LessonKind { successPattern, failureReason, avoidanceAction }

/// لماذا لم يصبح توقيعٌ ما درساً.
enum LessonSkipReason {
  /// ظهر في محاولة واحدة فقط (لا تكرار).
  singleAttempt,

  /// ظهر في محاولتين أو أكثر لكن أقل من محاولتين منها بثقة غير منخفضة.
  onlyLowConfidence,
}

/// مصدر واحد لدرس: محاولة واحدة وما يدعمها في السجل.
class LessonSource {
  const LessonSource({
    required this.attempt,
    required this.goal,
    required this.category,
    required this.confidence,
    required this.supportingEntries,
    required this.evidence,
    required this.matchedTests,
  });

  final int attempt;
  final String goal;
  final AttemptCategory category;

  /// ثقة نتيجة التحليل (C18-C) لهذه المحاولة.
  final AnalysisConfidence confidence;

  /// مدخلات السجل التي حملت الدليل (started و finished) كما أعادها المحلِّل.
  final List<AttemptLogEntryRef> supportingEntries;

  /// الأدلة المسجَّلة المطابقة للتوقيع (نص ومصدر ونمط) أو دليل النجاح.
  final List<AttemptEvidence> evidence;

  /// الاختبارات المسجَّلة المطابقة (للنجاح بالاختبار وللفشل بالاختبار).
  final List<AttemptExtractedTest> matchedTests;

  Map<String, Object?> toJson() => {
        'attempt': attempt,
        'goal': goal,
        'category': category.name,
        'confidence': confidence.name,
        'supportingEntries': [for (final r in supportingEntries) r.toJson()],
        'evidence': [for (final e in evidence) e.toJson()],
        'matchedTests': [for (final t in matchedTests) t.toJson()],
      };
}

class Lesson {
  const Lesson({
    required this.id,
    required this.kind,
    required this.key,
    required this.statement,
    required this.confidence,
    required this.confidenceReasons,
    required this.sources,
    required this.contraryAttempts,
    required this.excludedLowConfidenceAttempts,
    this.action,
    this.derivedFrom,
  });

  /// معرِّف ثابت مشتق من النوع والتوقيع: يبقى نفسه عند إعادة الاشتقاق.
  final String id;
  final LessonKind kind;

  /// التوقيع الحرفي الذي جمع المحاولات (مثل `environmentIssue:sdk-missing`).
  final String key;
  final String statement;
  final AnalysisConfidence confidence;
  final List<String> confidenceReasons;
  final List<LessonSource> sources;

  /// محاولات سُجِّل فيها الاختبار نفسه بحالة معاكسة (معلومة فقط).
  final List<int> contraryAttempts;

  /// محاولات لها التوقيع نفسه لكن استُبعدت لأن ثقتها منخفضة.
  final List<int> excludedLowConfidenceAttempts;

  /// نص الإجراء الوقائي (لدرس [LessonKind.avoidanceAction] فقط).
  final String? action;

  /// معرّف درس السبب الذي اشتُق منه الإجراء.
  final String? derivedFrom;

  List<int> get attemptNumbers => [for (final s in sources) s.attempt];

  /// ثابت: الارتباط ليس سبباً مؤكداً.
  bool get causeEstablished => false;

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind.name,
        'key': key,
        'statement': statement,
        'action': action,
        'derivedFrom': derivedFrom,
        'confidence': confidence.name,
        'confidenceReasons': confidenceReasons,
        'attempts': attemptNumbers,
        'contraryAttempts': contraryAttempts,
        'excludedLowConfidenceAttempts': excludedLowConfidenceAttempts,
        'sources': [for (final s in sources) s.toJson()],
        'causeEstablished': causeEstablished,
      };
}

/// توقيع لم يصبح درساً، مع السبب.
class LessonSkip {
  const LessonSkip({
    required this.kind,
    required this.key,
    required this.attempts,
    required this.reason,
  });

  final LessonKind kind;
  final String key;
  final List<int> attempts;
  final LessonSkipReason reason;

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        'key': key,
        'attempts': attempts,
        'reason': reason.name,
      };
}

class LessonSet {
  const LessonSet({
    required this.entryCount,
    required this.logFingerprint,
    required this.attemptCount,
    required this.lessons,
    required this.skipped,
  });

  /// عدد مدخلات سجل المحاولات وقت الاشتقاق.
  final int entryCount;

  /// بصمة رأس سلسلة السجل وقت الاشتقاق (حالة السجل التي بُنيت عليها الدروس).
  final String logFingerprint;
  final int attemptCount;
  final List<Lesson> lessons;
  final List<LessonSkip> skipped;

  Map<String, Object?> toJson() => {
        'entryCount': entryCount,
        'logFingerprint': logFingerprint,
        'attemptCount': attemptCount,
        'rules': {
          'minAttempts': NasiyahLessonMiner.minAttempts,
          'highConfidenceMinAttempts':
              NasiyahLessonMiner.highConfidenceMinAttempts,
          'lowConfidenceFindingsExcluded': true,
          'insufficientFindingsExcluded': true,
        },
        'lessons': [for (final l in lessons) l.toJson()],
        'skipped': [for (final s in skipped) s.toJson()],
        'causeEstablished': false,
        'note': AttemptFinding.causeNote,
      };
}

/// لقطة الدروس المحفوظة كما قُرئت من القرص بعد التحقق من بصمتها.
class StoredLessons {
  const StoredLessons({
    required this.generatedAt,
    required this.logFingerprint,
    required this.entryCount,
    required this.hash,
    required this.content,
  });

  final String generatedAt;
  final String logFingerprint;
  final int entryCount;

  /// بصمة SHA-256 لمحتوى اللقطة.
  final String hash;

  /// المحتوى كما حُفظ (انظر [LessonSet.toJson]).
  final Map<String, Object?> content;

  List<Map<String, Object?>> get lessons => [
        for (final l in (content['lessons'] as List))
          Map<String, Object?>.from(l as Map)
      ];

  List<Map<String, Object?>> lessonsOfKind(LessonKind kind) =>
      [for (final l in lessons) if (l['kind'] == kind.name) l];
}

class LessonRefreshResult {
  const LessonRefreshResult({
    required this.lessonSet,
    required this.written,
    required this.hash,
  });

  final LessonSet lessonSet;

  /// false إن كانت اللقطة المحفوظة مطابقة فلم يُكتب شيء.
  final bool written;
  final String hash;
}

class _Member {
  _Member(this.finding, this.evidence, this.tests);
  final AttemptFinding finding;
  final List<AttemptEvidence> evidence;
  final List<AttemptExtractedTest> tests;
}

class _Group {
  _Group(this.kind, this.key, this.testName, this.contraryStatus);
  final LessonKind kind;
  final String key;
  final String? testName;
  final AttemptTestStatus? contraryStatus;
  final List<_Member> members = [];
}

class NasiyahLessonMiner {
  NasiyahLessonMiner({
    Future<Directory> Function()? baseDirectory,
    DateTime Function()? clock,
  })  : _baseDirectory = baseDirectory ?? getApplicationSupportDirectory,
        _clock = clock ?? DateTime.now {
    _log = NasiyahAttemptLog(baseDirectory: _baseDirectory);
    _analyzer = NasiyahAttemptAnalyzer(baseDirectory: _baseDirectory);
  }

  static const String folderName = 'nasiyah_lessons';
  static const String fileName = 'lessons.json';
  static const int formatVersion = 1;

  /// أقل عدد محاولات مختلفة ليُعدّ التوقيع متكرراً.
  static const int minAttempts = 2;

  /// أقل عدد محاولات لتبلغ ثقة الدرس «مرتفعة».
  static const int highConfidenceMinAttempts = 3;

  /// نص الإجراء الوقائي لكل نمط من أنماط المصنِّف (C18-B). المفتاح اسم النمط.
  /// نمط غير موجود هنا لا يُنتج إجراءً.
  static const Map<String, String> actionCatalog = {
    'sdk-missing':
        'Before starting an attempt, check that the required SDK is available. '
            'If it is missing, record the dependent tests as notRun instead of '
            'passed.',
    'command-not-found':
        'Before starting an attempt, check that every command-line tool it '
            'needs exists. If one is missing, record the dependent tests as '
            'notRun.',
    'tool-not-installed':
        'Before starting an attempt, check that every tool it needs is '
            'installed. If one is missing, record the dependent tests as '
            'notRun.',
    'network':
        'Do not rely on network access inside an attempt unless it was checked '
            'first; prefer steps that work offline.',
    'permission':
        'Before starting an attempt, check that the paths it needs can be read '
            'and written.',
    'resources':
        'Before starting an attempt, check that enough free disk space is '
            'available.',
    'arabic-environment':
        'Before starting an attempt, check that the environment it needs '
            '(SDK, tools, network, permissions, space) is available.',
    'compile-error':
        'Before finishing an attempt, run the available static check and, '
            'where an SDK exists, compile the changed files; record each check '
            'as a test.',
    'syntax-error':
        'Before finishing an attempt, run the available static check on the '
            'changed files and record it as a test.',
    'undefined-symbol':
        'Before finishing an attempt, check that every name used in the '
            'changed files is declared or imported.',
    'runtime-exception':
        'Before finishing an attempt, add or run a test that exercises the '
            'path that raised the recorded exception.',
    'arabic-code':
        'Before finishing an attempt, run the available static check on the '
            'changed files and record it as a test.',
  };

  final Future<Directory> Function() _baseDirectory;
  final DateTime Function() _clock;
  late final NasiyahAttemptLog _log;
  late final NasiyahAttemptAnalyzer _analyzer;
  Future<void> _tail = Future<void>.value();

  static final String _sep = Platform.pathSeparator;
  static final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');

  // ------------------------------------------------------------------ API

  /// يقرأ السجل ويحلله ويشتق الدروس ويحفظها. لا يُعدّل السجل. إن تغيّر السجل
  /// أثناء القراءة يُرفض الاشتقاق (`ioFailure`) ولا تُحفظ لقطة جزئية. اللقطة
  /// المحفوظة التالفة لا تُستبدل (`corrupt`).
  Future<AttemptLogOutcome<LessonRefreshResult>> refresh() {
    final run = _tail.then((_) => _refreshLocked());
    _tail = run.then<void>((_) {});
    return run;
  }

  /// يقرأ اللقطة المحفوظة ويتحقق من بصمتها. `notFound` إن لم تُحفظ دروس بعد.
  Future<AttemptLogOutcome<StoredLessons>> load() async {
    try {
      final file = await _file();
      if (!await file.exists()) {
        return const AttemptLogOutcome.failure(
            AttemptLogCode.notFound, 'No lessons have been saved yet.');
      }
      final read = await _readFile(file);
      if (read.problem != null) {
        return AttemptLogOutcome.failure(AttemptLogCode.corrupt,
            'The saved lessons file is damaged: ${read.problem}');
      }
      return AttemptLogOutcome.success(read.stored!);
    } catch (e) {
      return AttemptLogOutcome.failure(
          AttemptLogCode.ioFailure, 'Reading the saved lessons failed: $e');
    }
  }

  /// هل اللقطة المحفوظة مبنية على حالة السجل الحالية نفسها؟
  Future<AttemptLogOutcome<bool>> isCurrent() async {
    final stored = await load();
    if (!stored.ok) return AttemptLogOutcome.failure(stored.code, stored.message);
    final report = await _analyzer.analyzeAll();
    if (!report.ok) return AttemptLogOutcome.failure(report.code, report.message);
    return AttemptLogOutcome.success(
        report.value!.logFingerprint == stored.value!.logFingerprint);
  }

  /// دالة نقية (بلا قرص): تشتق الدروس من بيانات المحاولات ونتائج تحليلها.
  static LessonSet derive({
    required List<AttemptExtract> extracts,
    required List<AttemptFinding> findings,
    required int entryCount,
    required String logFingerprint,
  }) {
    final byNumber = <int, AttemptExtract>{
      for (final e in extracts) e.number: e
    };
    final groups = <String, _Group>{};

    void add(LessonKind kind, String key, AttemptFinding f,
        List<AttemptEvidence> evidence, List<AttemptExtractedTest> tests,
        {String? testName, AttemptTestStatus? contraryStatus}) {
      final g = groups.putIfAbsent('${kind.name}|$key',
          () => _Group(kind, key, testName, contraryStatus));
      if (g.members.any((m) => m.finding.number == f.number)) return;
      g.members.add(_Member(f, evidence, tests));
    }

    for (final f in findings) {
      if (!f.evidenceSufficient) continue;
      final e = byNumber[f.number];
      switch (f.category) {
        case AttemptCategory.insufficientData:
          break;
        case AttemptCategory.codeFailure:
        case AttemptCategory.environmentIssue:
          final labels = <String>[];
          for (final ev in f.evidence) {
            final p = ev.pattern;
            if (ev.category == f.category && p != null && !labels.contains(p)) {
              labels.add(p);
            }
          }
          for (final label in labels) {
            add(
                LessonKind.failureReason,
                '${f.category.name}:$label',
                f,
                [
                  for (final ev in f.evidence)
                    if (ev.category == f.category && ev.pattern == label) ev
                ],
                const <AttemptExtractedTest>[]);
          }
          break;
        case AttemptCategory.testFailure:
          final names = <String>[];
          for (final ev in f.evidence) {
            final n = ev.testName;
            if (ev.category == AttemptCategory.testFailure &&
                ev.source == AttemptEvidenceSource.failedTest &&
                n != null &&
                !names.contains(n)) {
              names.add(n);
            }
          }
          for (final name in names) {
            add(
                LessonKind.failureReason,
                'testFailure:$name',
                f,
                [
                  for (final ev in f.evidence)
                    if (ev.category == AttemptCategory.testFailure &&
                        ev.testName == name)
                      ev
                ],
                e == null
                    ? const <AttemptExtractedTest>[]
                    : [
                        for (final t in e.tests)
                          if (t.name == name &&
                              t.status == AttemptTestStatus.failed)
                            t
                      ],
                testName: name,
                contraryStatus: AttemptTestStatus.passed);
          }
          break;
        case AttemptCategory.success:
          if (e == null) break;
          final passed = [
            for (final t in e.tests)
              if (t.status == AttemptTestStatus.passed) t
          ];
          final kinds = <AttemptTestKind>[];
          for (final t in passed) {
            final strong =
                t.kind == AttemptTestKind.real || t.kind == AttemptTestKind.dart;
            if (strong && !kinds.contains(t.kind)) kinds.add(t.kind);
          }
          for (final k in kinds) {
            add(LessonKind.successPattern, 'verified-by:${k.name}', f,
                f.evidence, [
              for (final t in passed)
                if (t.kind == k) t
            ]);
          }
          final seen = <String>[];
          for (final t in passed) {
            final id = '${t.kind.name}:${t.name}';
            if (seen.contains(id)) continue;
            seen.add(id);
            add(
                LessonKind.successPattern,
                'passed-test:$id',
                f,
                f.evidence,
                [
                  for (final x in passed)
                    if (x.kind == t.kind && x.name == t.name) x
                ],
                testName: t.name,
                contraryStatus: AttemptTestStatus.failed);
          }
          break;
      }
    }

    final successLessons = <Lesson>[];
    final failureLessons = <Lesson>[];
    final actionLessons = <Lesson>[];
    final skipped = <LessonSkip>[];

    final groupKeys = groups.keys.toList()..sort();
    for (final gk in groupKeys) {
      final g = groups[gk]!;
      final all = List<_Member>.of(g.members)
        ..sort((a, b) => a.finding.number.compareTo(b.finding.number));
      final qualifying = [
        for (final m in all)
          if (m.finding.confidence != AnalysisConfidence.low) m
      ];
      if (qualifying.length < minAttempts) {
        skipped.add(LessonSkip(
          kind: g.kind,
          key: g.key,
          attempts: [for (final m in all) m.finding.number],
          reason: all.length < minAttempts
              ? LessonSkipReason.singleAttempt
              : LessonSkipReason.onlyLowConfidence,
        ));
        continue;
      }

      var confidence = _weakest([for (final m in qualifying) m.finding.confidence]);
      final reasons = <String>[
        'Supported by ${qualifying.length} attempts (minimum $minAttempts); '
            'the weakest source confidence is ${confidence.name}.',
      ];
      if (confidence == AnalysisConfidence.high &&
          qualifying.length < highConfidenceMinAttempts) {
        confidence = AnalysisConfidence.medium;
        reasons.add('High confidence needs at least $highConfidenceMinAttempts '
            'attempts; only ${qualifying.length} qualify.');
      }

      final sources = <LessonSource>[
        for (final m in qualifying)
          LessonSource(
            attempt: m.finding.number,
            goal: m.finding.goal,
            category: m.finding.category,
            confidence: m.finding.confidence,
            supportingEntries: m.finding.supportingEntries,
            evidence: m.evidence,
            matchedTests: m.tests,
          )
      ];
      final numbers = [for (final m in qualifying) m.finding.number];
      final excluded = [
        for (final m in all)
          if (m.finding.confidence == AnalysisConfidence.low) m.finding.number
      ];

      final contrary = <int>[];
      final name = g.testName;
      final status = g.contraryStatus;
      if (name != null && status != null) {
        final sortedExtracts = List<AttemptExtract>.of(extracts)
          ..sort((a, b) => a.number.compareTo(b.number));
        for (final e in sortedExtracts) {
          if (e.tests.any((t) => t.name == name && t.status == status)) {
            contrary.add(e.number);
          }
        }
      }

      final id = _lessonId(g.kind, g.key);
      final label = g.key.substring(g.key.indexOf(':') + 1);
      final String statement;
      if (g.kind == LessonKind.failureReason) {
        final cat = g.key.substring(0, g.key.indexOf(':'));
        statement = cat == AttemptCategory.testFailure.name
            ? 'The test "$label" was recorded as failed in ${numbers.length} '
                'attempts (${_nums(numbers)}). ${AttemptFinding.causeNote}'
            : 'The recorded failure signature "$label" ($cat) appears in '
                '${numbers.length} attempts (${_nums(numbers)}). '
                '${AttemptFinding.causeNote}';
      } else if (g.key.startsWith('verified-by:')) {
        statement = 'Attempts ${_nums(numbers)} were recorded as successful '
            'with at least one passed $label test. This is a recurring '
            'association in the log, not proof that it caused the success.';
      } else {
        statement = 'The test "${g.testName}" was recorded as passed '
            '(${label.substring(0, label.indexOf(':'))} kind) in successful '
            'attempts ${_nums(numbers)}. This is a recurring association in '
            'the log, not proof that it caused the success.';
      }

      final lesson = Lesson(
        id: id,
        kind: g.kind,
        key: g.key,
        statement: statement,
        confidence: confidence,
        confidenceReasons: List<String>.unmodifiable(reasons),
        sources: List<LessonSource>.unmodifiable(sources),
        contraryAttempts: List<int>.unmodifiable(contrary),
        excludedLowConfidenceAttempts: List<int>.unmodifiable(excluded),
      );

      if (g.kind == LessonKind.successPattern) {
        successLessons.add(lesson);
        continue;
      }
      failureLessons.add(lesson);

      final action = _actionFor(g.key);
      if (action != null) {
        final capped = _weakest([confidence, AnalysisConfidence.medium]);
        actionLessons.add(Lesson(
          id: _lessonId(LessonKind.avoidanceAction, g.key),
          kind: LessonKind.avoidanceAction,
          key: g.key,
          statement: 'Suggested action for the recurring recorded signature '
              '"${g.key}" (lesson $id). The action text comes from a fixed '
              'catalog; no record shows that it prevents the failure.',
          action: action,
          derivedFrom: id,
          confidence: capped,
          confidenceReasons: List<String>.unmodifiable([
            ...reasons,
            'The action is a catalog suggestion, not a recorded fix, so '
                'confidence is capped at medium.',
          ]),
          sources: List<LessonSource>.unmodifiable(sources),
          contraryAttempts: List<int>.unmodifiable(contrary),
          excludedLowConfidenceAttempts: List<int>.unmodifiable(excluded),
        ));
      }
    }

    return LessonSet(
      entryCount: entryCount,
      logFingerprint: logFingerprint,
      attemptCount: findings.length,
      lessons: List<Lesson>.unmodifiable(
          [...successLessons, ...failureLessons, ...actionLessons]),
      skipped: List<LessonSkip>.unmodifiable(skipped),
    );
  }

  // -------------------------------------------------------------- helpers

  static AnalysisConfidence _weakest(List<AnalysisConfidence> all) {
    var worst = AnalysisConfidence.high;
    for (final c in all) {
      if (c.index > worst.index) worst = c;
    }
    return worst;
  }

  static String _nums(List<int> n) => [for (final x in n) '#$x'].join(', ');

  static String _lessonId(LessonKind kind, String key) =>
      'L-${sha256.convert(utf8.encode('${kind.name}|$key')).toString().substring(0, 12)}';

  static String? _actionFor(String key) {
    final cut = key.indexOf(':');
    final category = key.substring(0, cut);
    final label = key.substring(cut + 1);
    if (category == AttemptCategory.testFailure.name) {
      return 'Run the test "$label" early in the attempt and read its recorded '
          'detail before changing related code; do not record success while '
          'it fails.';
    }
    return actionCatalog[label];
  }

  Future<Directory> _dir() async {
    final base = await _baseDirectory();
    return Directory('${base.path}$_sep$folderName');
  }

  Future<File> _file() async {
    final d = await _dir();
    return File('${d.path}$_sep$fileName');
  }

  Future<AttemptLogOutcome<LessonRefreshResult>> _refreshLocked() async {
    try {
      const changed = AttemptLogOutcome<LessonRefreshResult>.failure(
          AttemptLogCode.ioFailure,
          'The attempt log changed while the lessons were being derived; '
          'try again.');
      final extracts = await NasiyahAttemptExtractor.extractAll(_log);
      if (!extracts.ok) {
        return AttemptLogOutcome.failure(extracts.code, extracts.message);
      }
      final report = await _analyzer.analyzeAll();
      if (!report.ok) {
        return AttemptLogOutcome.failure(report.code, report.message);
      }
      final ex = extracts.value!;
      final findings = report.value!.findings;
      if (ex.length != findings.length) return changed;
      for (var i = 0; i < ex.length; i++) {
        if (ex[i].number != findings[i].number ||
            NasiyahAttemptClassifier.classify(ex[i]).category !=
                findings[i].category) {
          return changed;
        }
      }
      final set = derive(
        extracts: ex,
        findings: findings,
        entryCount: report.value!.entryCount,
        logFingerprint: report.value!.logFingerprint,
      );
      return await _save(set);
    } catch (e) {
      return AttemptLogOutcome.failure(
          AttemptLogCode.ioFailure, 'Deriving the lessons failed: $e');
    }
  }

  Future<AttemptLogOutcome<LessonRefreshResult>> _save(LessonSet set) async {
    final body = jsonEncode(set.toJson());
    final hash = sha256.convert(utf8.encode(body)).toString();
    final target = await _file();
    if (await target.exists()) {
      final existing = await _readFile(target);
      if (existing.problem != null) {
        return AttemptLogOutcome.failure(
            AttemptLogCode.corrupt,
            'The saved lessons file is damaged and was not overwritten: '
            '${existing.problem}');
      }
      if (existing.stored!.hash == hash) {
        return AttemptLogOutcome.success(
            LessonRefreshResult(lessonSet: set, written: false, hash: hash));
      }
    }
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'format': formatVersion,
          'generatedAt': _clock().toUtc().toIso8601String(),
          'logFingerprint': set.logFingerprint,
          'hash': hash,
          'body': body,
        }),
        flush: true);
    await tmp.rename(target.path);
    return AttemptLogOutcome.success(
        LessonRefreshResult(lessonSet: set, written: true, hash: hash));
  }

  Future<_ReadFile> _readFile(File file) async {
    final Object? raw;
    try {
      raw = jsonDecode(await file.readAsString());
    } catch (e) {
      return _ReadFile.bad('unreadable ($e)');
    }
    if (raw is! Map || raw['format'] != formatVersion) {
      return _ReadFile.bad('unknown format');
    }
    final generatedAt = raw['generatedAt'];
    final fingerprint = raw['logFingerprint'];
    final hash = raw['hash'];
    final body = raw['body'];
    if (generatedAt is! String ||
        fingerprint is! String ||
        hash is! String ||
        body is! String ||
        !_hex64.hasMatch(hash)) {
      return _ReadFile.bad('fields missing or malformed');
    }
    if (sha256.convert(utf8.encode(body)).toString() != hash) {
      return _ReadFile.bad('fingerprint mismatch (the file was changed)');
    }
    final Object? parsed;
    try {
      parsed = jsonDecode(body);
    } catch (_) {
      return _ReadFile.bad('body is not valid JSON');
    }
    if (parsed is! Map ||
        parsed['logFingerprint'] != fingerprint ||
        parsed['entryCount'] is! int ||
        parsed['lessons'] is! List) {
      return _ReadFile.bad('body does not match its header');
    }
    return _ReadFile(StoredLessons(
      generatedAt: generatedAt,
      logFingerprint: fingerprint,
      entryCount: parsed['entryCount'] as int,
      hash: hash,
      content: Map<String, Object?>.from(parsed),
    ));
  }
}

class _ReadFile {
  _ReadFile(this.stored) : problem = null;
  _ReadFile.bad(String why)
      : stored = null,
        problem = why;
  final StoredLessons? stored;
  final String? problem;
}
