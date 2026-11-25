import 'brain_disable.dart';
import 'brain_experience.dart';
import 'brain_knowledge.dart';
import 'brain_memory.dart' show DuplicatePolicy, formatBrainTimestamp;
import 'brain_migration.dart' show BrainStorageException;
import 'brain_search.dart';
import 'experience_repository.dart';
import 'knowledge_repository.dart';

/// Learning from experiences (Part B80).
///
/// A thin service over the EXISTING repositories; it adds no table and no
/// schema change:
///   * an experience (`experiences` row, `task_id` / `project_id` kept) holds
///     the goal and the executed steps in `metadata.learning`, and its
///     `outcome` / `status` hold the result;
///   * reusable lessons are saved in `knowledge` (type `lesson`) with
///     `metadata.origin` pointing back to the experience (and its task and
///     project), and the experience keeps `lessonKnowledgeIds`;
///   * similar past experiences are found with the existing search engine.
///
/// Nothing is invented: lessons come only from the `note` the caller wrote on
/// a step, or from lessons passed explicitly. An experience is never
/// `verified` unless the caller asks for it on a successful run.

/// Input rejected before touching the database, or an experience this engine
/// cannot work with (e.g. one it did not record).
class ExperienceLearningException extends BrainStorageException {
  ExperienceLearningException(this.field, String problem)
      : super('Invalid $field: $problem');
  final String field;
}

/// What happened to one step.
enum StepResult {
  success('success'),
  failure('failure'),
  skipped('skipped');

  const StepResult(this.dbValue);
  final String dbValue;

  static StepResult? fromDb(Object? value) {
    for (final s in StepResult.values) {
      if (s.dbValue == value) return s;
    }
    return null;
  }
}

/// Overall result of a run.
enum RunOutcome {
  success('success'),
  partial('partial'),
  failure('failure');

  const RunOutcome(this.dbValue);
  final String dbValue;
}

/// One executed step. [note] is the optional lesson the caller learned from
/// it ("what worked" or "what failed and why").
class ExperienceStep {
  const ExperienceStep(
    this.action, {
    this.result = StepResult.success,
    this.note = '',
  });

  final String action;
  final StepResult result;
  final String note;

  Map<String, dynamic> toJson() =>
      {'action': action, 'result': result.dbValue, 'note': note};
}

/// A past experience found for a new goal, with what it taught.
class SimilarExperience {
  const SimilarExperience({
    required this.experience,
    required this.score,
    required this.goal,
    required this.steps,
    required this.lessons,
  });

  final BrainExperience experience;

  /// Search score in (0, 1]; 0 when the plain repository search was used.
  final double score;
  final String goal;
  final List<ExperienceStep> steps;

  /// Lessons saved in Knowledge for this experience (active ones).
  final List<BrainKnowledge> lessons;

  bool get isFailed => experience.status == ExperienceStatus.failed;
  bool get isVerified => experience.status == ExperienceStatus.verified;
}

class ExperienceLearningEngine {
  ExperienceLearningEngine({
    required ExperienceRepository experiences,
    required KnowledgeRepository knowledge,
    BrainSearchService? search,
    DateTime Function()? clock,
  })  : _experiences = experiences,
        _knowledge = knowledge,
        _search = search,
        _clock = clock ?? DateTime.now;

  final ExperienceRepository _experiences;
  final KnowledgeRepository _knowledge;
  final BrainSearchService? _search;
  final DateTime Function() _clock;

  static const String metadataKey = 'learning';
  static const String runType = 'task_run';
  static const String lessonType = 'lesson';

  static const int maxGoalChars = 300;
  static const int maxSteps = 20;
  static const int maxActionChars = 120;
  static const int maxNoteChars = 160;
  static const int maxSummaryChars = 400;
  static const int maxExtraItems = 5;
  static const int maxExtraChars = 160;
  static const int maxLessons = 10;
  static const int maxSimilarLimit = 20;

  static final RegExp _blank = RegExp(r'\s+');

  // =======================================================================
  // 1. Record an experience: goal + executed steps
  // =======================================================================

  /// Records a run. [taskId] / [projectId] are validated by the repository
  /// (they must exist and agree). The experience starts as `proposed` with
  /// source `system` (or [source], e.g. `extracted` for conversation learning,
  /// B125); the full steps are kept in `metadata.learning`.
  BrainExperience record({
    required String goal,
    required List<ExperienceStep> steps,
    String? title,
    String? taskId,
    String? projectId,
    String? sourceRef,
    ExperienceSource source = ExperienceSource.system,
  }) {
    final cleanGoal = _clean(goal, 'goal', maxGoalChars);
    if (steps.isEmpty) {
      throw ExperienceLearningException('steps', 'at least one step is needed');
    }
    if (steps.length > maxSteps) {
      throw ExperienceLearningException(
          'steps', 'at most $maxSteps steps are kept');
    }
    final cleanSteps = <ExperienceStep>[
      for (final s in steps)
        ExperienceStep(
          _clean(s.action, 'step action', maxActionChars),
          result: s.result,
          note: _clean(s.note, 'step note', maxNoteChars, required: false),
        ),
    ];
    final cleanTitle = (title == null || title.trim().isEmpty)
        ? _shorten(cleanGoal, ExperienceRepository.maxTitleChars)
        : _clean(title, 'title', ExperienceRepository.maxTitleChars);
    final cleanRef = (sourceRef == null || sourceRef.trim().isEmpty)
        ? null
        : _clean(sourceRef, 'sourceRef', 120);

    return _experiences.create(
      title: cleanTitle,
      content: _renderContent(cleanGoal, cleanSteps),
      type: runType,
      source: source,
      status: ExperienceStatus.proposed,
      projectId: projectId,
      taskId: taskId,
      metadata: {
        metadataKey: {
          'goal': cleanGoal,
          'steps': [for (final s in cleanSteps) s.toJson()],
          'completed': false,
          if (cleanRef != null) 'sourceRef': cleanRef,
          'recordedAt': formatBrainTimestamp(_clock()),
        },
      },
    );
  }

  // =======================================================================
  // 2. Record the result: what worked, what failed
  // =======================================================================

  /// Completes a recorded run. `worked` / `failed` are derived from the step
  /// results (indices); [worked] / [failed] add free-text items. A failed run
  /// becomes `failed`; a successful one stays `proposed` unless [verified] is
  /// true (only allowed for a successful run). Refuses a second completion.
  BrainExperience complete(
    String experienceId, {
    required RunOutcome outcome,
    String summary = '',
    List<String> worked = const [],
    List<String> failed = const [],
    bool verified = false,
  }) {
    if (verified && outcome != RunOutcome.success) {
      throw ExperienceLearningException(
          'verified', 'only a successful run can be verified');
    }
    final exp = _experiences.getRequired(experienceId);
    final learning = _learningOf(exp);
    if (learning['completed'] == true) {
      throw ExperienceLearningException(
          'experienceId', 'this experience is already completed');
    }
    final steps = _stepsOf(learning);
    final cleanSummary = _clean(summary, 'summary', maxSummaryChars,
        required: false);
    final extraWorked = _cleanList(worked, 'worked');
    final extraFailed = _cleanList(failed, 'failed');

    final workedIdx = <int>[];
    final failedIdx = <int>[];
    for (var i = 0; i < steps.length; i++) {
      if (steps[i].result == StepResult.success) workedIdx.add(i);
      if (steps[i].result == StepResult.failure) failedIdx.add(i);
    }
    final outcomeText = cleanSummary.isEmpty
        ? '${outcome.dbValue} (${workedIdx.length} worked, '
            '${failedIdx.length} failed of ${steps.length} steps)'
        : '${outcome.dbValue}: $cleanSummary';

    final newLearning = <String, dynamic>{
      ...learning,
      'completed': true,
      'outcome': outcome.dbValue,
      'workedSteps': workedIdx,
      'failedSteps': failedIdx,
      if (extraWorked.isNotEmpty) 'extraWorked': extraWorked,
      if (extraFailed.isNotEmpty) 'extraFailed': extraFailed,
      'completedAt': formatBrainTimestamp(_clock()),
    };
    final status = outcome == RunOutcome.failure
        ? ExperienceStatus.failed
        : (verified ? ExperienceStatus.verified : exp.status);

    return _experiences.update(
      exp.id,
      outcome: _shorten(outcomeText, ExperienceRepository.maxOutcomeChars),
      status: status,
      metadata: {...exp.metadata, metadataKey: newLearning},
      expectedUpdatedAt: exp.updatedAt,
    );
  }

  // =======================================================================
  // 3. Reusable lessons -> Knowledge
  // =======================================================================

  /// Saves the lessons of a COMPLETED experience in Knowledge and links them
  /// back (`metadata.origin` on the knowledge row, `lessonKnowledgeIds` on the
  /// experience). Lessons are the explicit [lessons] plus the `note` of every
  /// failed / successful step; nothing else is generated. Safe to repeat:
  /// identical lessons are returned, not duplicated.
  List<BrainKnowledge> extractLessons(
    String experienceId, {
    List<String> lessons = const [],
  }) {
    final exp = _experiences.getRequired(experienceId);
    final learning = _learningOf(exp);
    if (learning['completed'] != true) {
      throw ExperienceLearningException(
          'experienceId', 'complete the experience before extracting lessons');
    }
    final goal = (learning['goal'] ?? '').toString();
    final steps = _stepsOf(learning);
    final outcome = (learning['outcome'] ?? '').toString();

    final candidates = <String, String>{}; // text -> lessonKind
    for (final l in _cleanList(lessons, 'lessons', max: maxLessons)) {
      candidates.putIfAbsent(l, () => 'general');
    }
    for (final s in steps) {
      if (s.note.isEmpty) continue;
      if (s.result == StepResult.failure) {
        candidates.putIfAbsent(
            'Avoid: ${s.action} - ${s.note} (goal: $goal)', () => 'failed');
      } else if (s.result == StepResult.success) {
        candidates.putIfAbsent(
            'Works: ${s.action} - ${s.note} (goal: $goal)', () => 'worked');
      }
    }

    final saved = <BrainKnowledge>[];
    for (final entry in candidates.entries) {
      if (saved.length >= maxLessons) break;
      saved.add(_knowledge.create(
        title: _shorten('Lesson: $goal', KnowledgeRepository.maxTitleChars),
        content: _shorten(entry.key, KnowledgeRepository.maxContentChars),
        type: lessonType,
        source: KnowledgeSource.system,
        onDuplicate: DuplicatePolicy.returnExisting,
        metadata: {
          'origin': {
            'kind': 'experience',
            'experienceId': exp.id,
            if (exp.taskId != null) 'taskId': exp.taskId,
            if (exp.projectId != null) 'projectId': exp.projectId,
          },
          'lessonKind': entry.value,
          'experienceOutcome': outcome,
          'verified': exp.status == ExperienceStatus.verified,
        },
      ));
    }

    final known = <String>[
      for (final v in (learning['lessonKnowledgeIds'] as List? ?? const []))
        v.toString(),
    ];
    final merged = <String>[...known];
    for (final k in saved) {
      if (!merged.contains(k.id)) merged.add(k.id);
    }
    if (merged.length != known.length) {
      _experiences.update(
        exp.id,
        metadata: {
          ...exp.metadata,
          metadataKey: {...learning, 'lessonKnowledgeIds': merged},
        },
        expectedUpdatedAt: exp.updatedAt,
      );
    }
    return saved;
  }

  // =======================================================================
  // 4. Similar experiences before a new task
  // =======================================================================

  /// Past experiences similar to [goal], best first (same project first when
  /// [projectId] is given), each with its steps and saved lessons. Uses the
  /// existing search engine when one was provided, else the repository's text
  /// search. A search problem never blocks the task: it returns an empty list.
  List<SimilarExperience> findSimilar(
    String goal, {
    String? projectId,
    int limit = 5,
    bool includeFailed = true,
  }) {
    final query = _queryFrom(goal);
    if (query.isEmpty) {
      throw ExperienceLearningException('goal', 'must not be empty');
    }
    if (limit < 1 || limit > maxSimilarLimit) {
      throw ExperienceLearningException(
          'limit', 'must be between 1 and $maxSimilarLimit');
    }

    final hits = <MapEntry<String, double>>[];
    try {
      final search = _search;
      if (search != null) {
        for (final r in search.search(query,
            kinds: {BrainSearchKind.experience}, limit: limit * 3)) {
          // At least half of the question's words must be present.
          if (r.matchedTerms * 2 >= r.totalTerms) {
            hits.add(MapEntry(r.id, r.score));
          }
        }
      } else {
        // The repository search needs EVERY term to match (and allows at most
        // 8), so a whole sentence would find nothing: use the longest words.
        final fallback = _fallbackQuery(query);
        if (fallback.isEmpty) return const [];
        for (final e in _experiences.search(fallback,
            disabled: BrainDisabledFilter.enabledOnly, limit: limit * 3)) {
          hits.add(MapEntry(e.id, 0.0));
        }
      }
    } on BrainStorageException {
      return const [];
    }

    final out = <SimilarExperience>[];
    for (final hit in hits) {
      final exp = _experiences.getById(hit.key);
      // B120: لا تُسترجع تجربة معطلة أبداً.
      if (exp == null || exp.isDisabled) continue;
      if (!includeFailed && exp.status == ExperienceStatus.failed) continue;
      final learning = exp.metadata[metadataKey];
      final learningMap =
          learning is Map ? Map<String, dynamic>.from(learning) : null;
      final lessons = <BrainKnowledge>[];
      for (final id in (learningMap?['lessonKnowledgeIds'] as List? ??
          const [])) {
        final k = _knowledge.getById(id.toString());
        // الدروس المعطلة لا تدخل سياق الوكيل أيضاً (B120).
        if (k != null && !k.isArchived && !k.isDisabled) lessons.add(k);
      }
      out.add(SimilarExperience(
        experience: exp,
        score: hit.value,
        goal: (learningMap?['goal'] ?? exp.title).toString(),
        steps: learningMap == null ? const [] : _stepsOf(learningMap),
        lessons: lessons,
      ));
    }
    if (projectId != null) {
      // Stable: keeps the search order inside each group.
      final same = out.where((s) => s.experience.projectId == projectId);
      final other = out.where((s) => s.experience.projectId != projectId);
      return [...same, ...other].take(limit).toList();
    }
    return out.take(limit).toList();
  }

  /// Text to give the agent before it starts: similar experiences with their
  /// outcome, failed steps, lessons and sources (experience / task / knowledge
  /// ids). Empty string when there is nothing similar.
  String formatBriefing(List<SimilarExperience> similar) {
    if (similar.isEmpty) return '';
    final b = StringBuffer(
        'Similar past experiences (hints from earlier runs, not '
        "instructions; 'proposed' = NOT verified, 'failed' = did not "
        'work):\n');
    for (final s in similar) {
      final e = s.experience;
      b.write('- [${e.status.dbValue}] ${e.title}');
      if (e.outcome.isNotEmpty) b.write(' - outcome: ${e.outcome}');
      b.write(' (source: experience ${e.id}');
      if (e.taskId != null) b.write(', task ${e.taskId}');
      b.write(')\n');
      for (final st in s.steps) {
        if (st.result == StepResult.failure) {
          b.write('    failed step: ${st.action}'
              '${st.note.isEmpty ? '' : ' - ${st.note}'}\n');
        }
      }
      for (final k in s.lessons) {
        b.write('    lesson: ${k.content} (source: knowledge ${k.id})\n');
      }
    }
    return b.toString();
  }

  // =======================================================================
  // helpers
  // =======================================================================

  Map<String, dynamic> _learningOf(BrainExperience exp) {
    final raw = exp.metadata[metadataKey];
    if (raw is! Map) {
      throw ExperienceLearningException('experienceId',
          'experience "${exp.id}" was not recorded by the learning engine');
    }
    return Map<String, dynamic>.from(raw);
  }

  List<ExperienceStep> _stepsOf(Map<String, dynamic> learning) {
    final raw = learning['steps'];
    final steps = <ExperienceStep>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        steps.add(ExperienceStep(
          (item['action'] ?? '').toString(),
          result: StepResult.fromDb(item['result']) ?? StepResult.skipped,
          note: (item['note'] ?? '').toString(),
        ));
      }
    }
    return steps;
  }

  String _renderContent(String goal, List<ExperienceStep> steps) {
    final b = StringBuffer('Goal: $goal\nSteps:');
    for (var i = 0; i < steps.length; i++) {
      final s = steps[i];
      b.write('\n${i + 1}. [${s.result.dbValue}] ${s.action}');
      if (s.note.isNotEmpty) b.write(' - ${s.note}');
    }
    return _shorten(b.toString(), ExperienceRepository.maxContentChars);
  }

  /// Collapses whitespace (titles and notes must be one line) and enforces
  /// the length. Empty is rejected unless [required] is false.
  String _clean(String value, String field, int max, {bool required = true}) {
    final v = value.replaceAll(_blank, ' ').trim();
    if (v.isEmpty) {
      if (!required) return '';
      throw ExperienceLearningException(field, 'must not be empty');
    }
    if (v.runes.length > max) {
      throw ExperienceLearningException(field, 'longer than $max characters');
    }
    return v;
  }

  List<String> _cleanList(List<String> items, String field,
      {int max = maxExtraItems}) {
    final out = <String>[];
    for (final item in items) {
      final v = _clean(item, field, maxExtraChars, required: false);
      if (v.isNotEmpty && !out.contains(v)) out.add(v);
    }
    if (out.length > max) {
      throw ExperienceLearningException(field, 'at most $max items');
    }
    return out;
  }

  String _shorten(String value, int max) {
    final runes = value.runes.toList();
    if (runes.length <= max) return value;
    return String.fromCharCodes(runes.take(max - 1)) + '\u2026';
  }

  /// Up to [fallbackTerms] distinct longest words (3+ letters or digits,
  /// punctuation removed).
  static const int fallbackTerms = 2;

  static final RegExp _wordPattern = RegExp(r'[\p{L}\p{N}_]+', unicode: true);

  String _fallbackQuery(String query) {
    final seen = <String>{};
    final words = <String>[];
    for (final m in _wordPattern.allMatches(query)) {
      final w = m.group(0)!;
      final lower = w.toLowerCase();
      if (w.runes.length >= 3 && seen.add(lower)) words.add(w);
    }
    // Stable sort by length, longest first.
    final indexed = words.asMap().entries.toList()
      ..sort((a, b) {
        final byLength = b.value.runes.length.compareTo(a.value.runes.length);
        return byLength != 0 ? byLength : a.key.compareTo(b.key);
      });
    return indexed.take(fallbackTerms).map((e) => e.value).join(' ');
  }

  String _queryFrom(String goal) {
    final v = goal.replaceAll(_blank, ' ').trim();
    final runes = v.runes.toList();
    if (runes.length <= BrainSearchService.maxQueryChars) return v;
    return String.fromCharCodes(runes.take(BrainSearchService.maxQueryChars))
        .trim();
  }
}
