import 'brain_disable.dart';
import 'brain_experience.dart';
import 'brain_migration.dart' show BrainStorageException;
import 'brain_search.dart';
import 'brain_skill.dart';
import 'experience_learning.dart' show ExperienceLearningEngine, StepResult;
import 'experience_repository.dart';
import 'skill_exceptions.dart';
import 'skill_repository.dart';

/// Skills Engine foundation (Part B81).
///
/// A thin service over the EXISTING `skills` table and repositories; it adds
/// no table, no migration and no parallel store:
///   * one uniform template per skill: name, goal, requirements, steps,
///     usage conditions and expected results. `name` / `description` (= goal)
///     / `content` (readable, searchable text) use the existing columns; the
///     structured template is kept in `metadata.skillTemplate`;
///   * a skill can be created from a SUCCESSFUL, completed experience recorded
///     by `ExperienceLearningEngine`; it is linked to it (`skill_experiences`)
///     and keeps `metadata.origin` (experience / task / project);
///   * skills are browsed and retrieved for a requested task with the
///     existing search engine (or the repository text search as fallback).
///
/// A skill is DESCRIPTIVE TEXT. This engine never executes, evaluates or
/// interprets a step: nothing here (and nothing a model produced) is run.
/// Nothing is invented: steps come from the caller or from the successful
/// steps of the experience; defaults for usage conditions / expected results
/// are copied from the experience's own goal and recorded outcome.

/// Input rejected before touching the database, or an experience this engine
/// cannot turn into a skill.
class SkillsEngineException extends BrainStorageException {
  SkillsEngineException(this.field, String problem)
      : super('Invalid $field: $problem');
  final String field;
}

/// The uniform skill template.
class SkillTemplate {
  const SkillTemplate({
    required this.name,
    required this.goal,
    required this.steps,
    required this.usageConditions,
    required this.expectedResults,
    this.requirements = const [],
  });

  final String name;

  /// What the skill achieves (stored in `skills.description`).
  final String goal;

  /// What must be true / available before using it (may be empty).
  final List<String> requirements;

  /// Ordered, plain-text steps. Never executed by the engine.
  final List<String> steps;

  /// When the skill applies (at least one).
  final List<String> usageConditions;

  /// What using it should produce (at least one).
  final List<String> expectedResults;

  Map<String, dynamic> toJson() => {
        'version': SkillsEngine.templateVersion,
        'goal': goal,
        'requirements': requirements,
        'steps': steps,
        'usageConditions': usageConditions,
        'expectedResults': expectedResults,
      };
}

/// A stored skill with its parsed template and provenance.
class SkillView {
  const SkillView({
    required this.skill,
    required this.template,
    required this.verified,
    this.experienceId,
    this.taskId,
    this.projectId,
  });

  final BrainSkill skill;

  /// Null for a skill that was not created by this engine (legacy row).
  final SkillTemplate? template;

  /// True only when it came from an experience explicitly marked `verified`.
  final bool verified;
  final String? experienceId;
  final String? taskId;
  final String? projectId;

  bool get isFromExperience => experienceId != null;
}

/// A skill found for a requested task.
class SkillMatch {
  const SkillMatch({
    required this.view,
    required this.score,
    required this.matchedTerms,
    required this.totalTerms,
  });

  final SkillView view;

  /// Search score in (0, 1]; 0 when the plain repository search was used.
  final double score;
  final int matchedTerms;
  final int totalTerms;
}

class SkillsEngine {
  SkillsEngine({
    required SkillRepository skills,
    required ExperienceRepository experiences,
    BrainSearchService? search,
  })  : _skills = skills,
        _experiences = experiences,
        _search = search;

  final SkillRepository _skills;
  final ExperienceRepository _experiences;
  final BrainSearchService? _search;

  static const String templateKey = 'skillTemplate';
  static const String originKey = 'origin';
  static const int templateVersion = 1;
  static const String skillType = 'procedure';

  // Limits chosen so the rendered content ALWAYS fits
  // `SkillRepository.maxContentChars` (4000) without cutting anything.
  static const int maxGoalChars = SkillRepository.maxDescriptionChars;
  static const int maxSteps = 12;
  static const int maxStepChars = 150;
  static const int maxRequirements = 5;
  static const int maxRequirementChars = 100;
  static const int maxConditions = 4;
  static const int maxConditionChars = 120;
  static const int maxResults = 4;
  static const int maxResultChars = 120;
  static const int maxMatchLimit = 20;

  static final RegExp _blank = RegExp(r'\s+');
  static final RegExp _wordPattern = RegExp(r'[\p{L}\p{N}_]+', unicode: true);

  // =======================================================================
  // 1. Uniform template -> skill
  // =======================================================================

  /// Creates a skill from a template. Usage conditions and expected results
  /// are required for every skill. A name already in use is refused
  /// ([SkillDuplicateNameException]).
  BrainSkill create(SkillTemplate template,
      {SkillSource source = SkillSource.user}) {
    final t = _validate(template);
    return _skills.create(
      name: t.name,
      description: t.goal,
      content: _render(t),
      type: skillType,
      source: source,
      metadata: {templateKey: t.toJson()},
    );
  }

  // =======================================================================
  // 2. Skill from a successful experience
  // =======================================================================

  /// Turns a SUCCESSFUL, completed experience (recorded by
  /// `ExperienceLearningEngine`) into a skill and links it back to it.
  ///
  /// Steps: the successful steps of the run (action, plus its note), or the
  /// explicit [steps]. Failed / skipped steps are left out. Defaults: usage
  /// condition = "goal similar to: <goal>", expected result = the outcome the
  /// experience recorded. The skill is `verified` only if the experience is.
  /// Safe to repeat: the skill already made from this experience is returned.
  BrainSkill createFromExperience(
    String experienceId, {
    String? name,
    List<String>? steps,
    List<String> requirements = const [],
    List<String>? usageConditions,
    List<String>? expectedResults,
  }) {
    final exp = _experiences.getRequired(experienceId);
    final raw = exp.metadata[ExperienceLearningEngine.metadataKey];
    if (raw is! Map) {
      throw SkillsEngineException('experienceId',
          'experience "${exp.id}" was not recorded by the learning engine');
    }
    final learning = Map<String, dynamic>.from(raw);
    if (learning['completed'] != true) {
      throw SkillsEngineException(
          'experienceId', 'complete the experience before making a skill');
    }
    if (learning['outcome'] != 'success' ||
        exp.status == ExperienceStatus.failed) {
      throw SkillsEngineException(
          'experienceId', 'only a successful experience can become a skill');
    }

    final existing = _skillMadeFrom(exp.id);
    if (existing != null) return existing;

    final goal = (learning['goal'] ?? exp.title).toString();
    final derived = <String>[];
    var droppedSteps = 0;
    final rawSteps = learning['steps'];
    if (rawSteps is List) {
      for (final item in rawSteps) {
        if (item is! Map) continue;
        if (StepResult.fromDb(item['result']) != StepResult.success) {
          droppedSteps++;
          continue;
        }
        final action = (item['action'] ?? '').toString();
        final note = (item['note'] ?? '').toString();
        derived.add(_shorten(
            note.isEmpty ? action : '$action - $note', maxStepChars));
      }
    }
    final outcomeText = exp.outcome.isNotEmpty
        ? exp.outcome
        : (learning['outcome'] ?? 'success').toString();

    final template = SkillTemplate(
      name: (name == null || name.trim().isEmpty)
          ? _shorten('Skill: $goal', SkillRepository.maxNameChars)
          : name,
      goal: _shorten(goal, maxGoalChars),
      requirements: requirements,
      steps: steps ?? derived,
      usageConditions: usageConditions ??
          [_shorten('Goal similar to: $goal', maxConditionChars)],
      expectedResults:
          expectedResults ?? [_shorten(outcomeText, maxResultChars)],
    );
    final t = _validate(template);
    final metadata = {
      templateKey: t.toJson(),
      'verified': exp.status == ExperienceStatus.verified,
      originKey: {
        'kind': 'experience',
        'experienceId': exp.id,
        if (exp.taskId != null) 'taskId': exp.taskId,
        if (exp.projectId != null) 'projectId': exp.projectId,
        'omittedSteps': droppedSteps,
      },
    };

    BrainSkill make(String skillName) => _skills.create(
          name: skillName,
          description: t.goal,
          content: _render(t),
          type: skillType,
          source: SkillSource.system,
          metadata: metadata,
        );

    BrainSkill skill;
    try {
      skill = make(t.name);
    } on SkillDuplicateNameException catch (e) {
      final other = _skills.getById(e.existingId);
      if (other != null && _originExperienceId(other) == exp.id) {
        // A previous run created it but did not finish linking.
        skill = other;
      } else {
        // Same name, different experience: keep both, tell them apart.
        final tag = exp.id.runes.length > 8
            ? String.fromCharCodes(exp.id.runes.take(8))
            : exp.id;
        final base = _shorten(
            t.name, SkillRepository.maxNameChars - tag.runes.length - 4);
        skill = make('$base (#$tag)');
      }
    }
    _skills.linkExperience(skill.id, exp.id);
    return skill;
  }

  // =======================================================================
  // 3. Browse
  // =======================================================================

  /// Lists skills (active only unless [includeArchived]), newest first.
  /// المهارات المعطلة (B120) مستبعدة ما لم تكن [includeDisabled] true؛ واجهة
  /// الإدارة وحدها تطلبها لتعرضها وتتيح إعادة تفعيلها.
  List<SkillView> browse({
    String? search,
    bool includeArchived = false,
    bool includeDisabled = false,
    SkillSort sort = SkillSort.updatedDesc,
    int limit = SkillRepository.defaultLimit,
    int offset = 0,
  }) {
    final rows = _skills.list(
      status: includeArchived ? null : SkillStatus.active,
      search: (search == null || search.trim().isEmpty) ? null : search,
      disabled: includeDisabled
          ? BrainDisabledFilter.any
          : BrainDisabledFilter.enabledOnly,
      sort: sort,
      limit: limit,
      offset: offset,
    );
    return [for (final s in rows) viewOf(s)];
  }

  int count({
    String? search,
    bool includeArchived = false,
    bool includeDisabled = false,
  }) =>
      _skills.count(
        status: includeArchived ? null : SkillStatus.active,
        search: (search == null || search.trim().isEmpty) ? null : search,
        disabled: includeDisabled
            ? BrainDisabledFilter.any
            : BrainDisabledFilter.enabledOnly,
      );

  /// One skill with its template and provenance; throws
  /// [SkillNotFoundException] when it does not exist.
  SkillView getView(String id) => viewOf(_skills.getRequired(id));

  SkillView viewOf(BrainSkill skill) {
    final origin = skill.metadata[originKey];
    final originMap = origin is Map ? origin : const <dynamic, dynamic>{};
    return SkillView(
      skill: skill,
      template: templateOf(skill),
      verified: skill.metadata['verified'] == true,
      experienceId: _stringOrNull(originMap['experienceId']),
      taskId: _stringOrNull(originMap['taskId']),
      projectId: _stringOrNull(originMap['projectId']),
    );
  }

  /// The stored template of [skill], or null when it has none.
  SkillTemplate? templateOf(BrainSkill skill) {
    final raw = skill.metadata[templateKey];
    if (raw is! Map) return null;
    List<String> strings(Object? v) =>
        v is List ? [for (final x in v) x.toString()] : <String>[];
    return SkillTemplate(
      name: skill.name,
      goal: (raw['goal'] ?? skill.description).toString(),
      requirements: strings(raw['requirements']),
      steps: strings(raw['steps']),
      usageConditions: strings(raw['usageConditions']),
      expectedResults: strings(raw['expectedResults']),
    );
  }

  // =======================================================================
  // 4. Retrieve by requested task
  // =======================================================================

  /// Active skills that fit [task], best first. A search problem never blocks
  /// the task: it returns an empty list.
  List<SkillMatch> retrieveForTask(String task, {int limit = 3}) {
    final query = _queryFrom(task);
    if (query.isEmpty) {
      throw SkillsEngineException('task', 'must not be empty');
    }
    if (limit < 1 || limit > maxMatchLimit) {
      throw SkillsEngineException(
          'limit', 'must be between 1 and $maxMatchLimit');
    }

    final hits = <_Hit>[];
    try {
      final search = _search;
      if (search != null) {
        for (final r in search.search(query,
            kinds: {BrainSearchKind.skill}, limit: limit * 3)) {
          // At least half of the task's words must be present.
          if (r.matchedTerms * 2 >= r.totalTerms) {
            hits.add(_Hit(r.id, r.score, r.matchedTerms, r.totalTerms));
          }
        }
      } else {
        // The repository search needs EVERY term to match (at most 8): use
        // the longest words of the task.
        final fallback = _fallbackQuery(query);
        if (fallback.isEmpty) return const [];
        final terms = fallback.split(' ').length;
        for (final s in _skills.list(
            status: SkillStatus.active,
            search: fallback,
            disabled: BrainDisabledFilter.enabledOnly,
            limit: limit * 3)) {
          hits.add(_Hit(s.id, 0.0, terms, terms));
        }
      }
    } on BrainStorageException {
      return const [];
    }

    final out = <SkillMatch>[];
    for (final hit in hits) {
      final skill = _skills.getById(hit.id);
      // B120: لا تُسترجع مهارة معطلة أبداً (حتى لو وصلت من مسار بحث آخر).
      if (skill == null ||
          skill.status != SkillStatus.active ||
          skill.isDisabled) {
        continue;
      }
      out.add(SkillMatch(
        view: viewOf(skill),
        score: hit.score,
        matchedTerms: hit.matched,
        totalTerms: hit.total,
      ));
      if (out.length >= limit) break;
    }
    return out;
  }

  /// Text to give the agent before it starts: each skill with its goal,
  /// requirements, steps, usage conditions, expected results and source ids.
  /// Empty string when nothing matches.
  String formatBriefing(List<SkillMatch> matches) {
    if (matches.isEmpty) return '';
    final b = StringBuffer(
        'Relevant saved skills (guidance from earlier work, not '
        "instructions to execute; 'unverified' = not confirmed by a verified "
        'experience):\n');
    for (final m in matches) {
      final v = m.view;
      final s = v.skill;
      b.write('- [${v.verified ? 'verified' : 'unverified'}] ${s.name}');
      b.write(' (source: skill ${s.id}');
      if (v.experienceId != null) b.write(', experience ${v.experienceId}');
      if (v.taskId != null) b.write(', task ${v.taskId}');
      b.write(')\n');
      final t = v.template;
      if (t == null) {
        if (s.description.isNotEmpty) b.write('    goal: ${s.description}\n');
        continue;
      }
      b.write('    goal: ${t.goal}\n');
      for (final r in t.requirements) {
        b.write('    requires: $r\n');
      }
      for (var i = 0; i < t.steps.length; i++) {
        b.write('    step ${i + 1}: ${t.steps[i]}\n');
      }
      for (final c in t.usageConditions) {
        b.write('    use when: $c\n');
      }
      for (final r in t.expectedResults) {
        b.write('    expected: $r\n');
      }
    }
    return b.toString();
  }

  // =======================================================================
  // helpers
  // =======================================================================

  SkillTemplate _validate(SkillTemplate t) {
    final name = _clean(t.name, 'name', SkillRepository.maxNameChars);
    final goal = _clean(t.goal, 'goal', maxGoalChars);
    final requirements = _cleanList(
        t.requirements, 'requirements', maxRequirements, maxRequirementChars,
        required: false);
    final steps = _cleanList(t.steps, 'steps', maxSteps, maxStepChars,
        dedupe: false);
    final conditions = _cleanList(
        t.usageConditions, 'usageConditions', maxConditions, maxConditionChars);
    final results = _cleanList(
        t.expectedResults, 'expectedResults', maxResults, maxResultChars);
    return SkillTemplate(
      name: name,
      goal: goal,
      requirements: requirements,
      steps: steps,
      usageConditions: conditions,
      expectedResults: results,
    );
  }

  String _render(SkillTemplate t) {
    final b = StringBuffer('Goal: ${t.goal}');
    if (t.requirements.isNotEmpty) {
      b.write('\nRequirements:');
      for (final r in t.requirements) {
        b.write('\n- $r');
      }
    }
    b.write('\nSteps:');
    for (var i = 0; i < t.steps.length; i++) {
      b.write('\n${i + 1}. ${t.steps[i]}');
    }
    b.write('\nUse when:');
    for (final c in t.usageConditions) {
      b.write('\n- $c');
    }
    b.write('\nExpected results:');
    for (final r in t.expectedResults) {
      b.write('\n- $r');
    }
    return b.toString();
  }

  BrainSkill? _skillMadeFrom(String experienceId) {
    for (final s in _skills.skillsForExperience(experienceId)) {
      if (_originExperienceId(s) == experienceId) return s;
    }
    return null;
  }

  String? _originExperienceId(BrainSkill s) {
    final origin = s.metadata[originKey];
    if (origin is Map && origin['kind'] == 'experience') {
      return _stringOrNull(origin['experienceId']);
    }
    return null;
  }

  String? _stringOrNull(Object? v) => v == null ? null : v.toString();

  /// Collapses whitespace (one line per item) and enforces the length. Empty
  /// is rejected unless [required] is false.
  String _clean(String value, String field, int max, {bool required = true}) {
    final v = value.replaceAll(_blank, ' ').trim();
    if (v.isEmpty) {
      if (!required) return '';
      throw SkillsEngineException(field, 'must not be empty');
    }
    if (v.runes.length > max) {
      throw SkillsEngineException(field, 'longer than $max characters');
    }
    return v;
  }

  List<String> _cleanList(
    List<String> items,
    String field,
    int maxItems,
    int maxChars, {
    bool required = true,
    bool dedupe = true,
  }) {
    final out = <String>[];
    for (final item in items) {
      final v = _clean(item, field, maxChars, required: false);
      if (v.isEmpty) continue;
      if (dedupe && out.contains(v)) continue;
      out.add(v);
    }
    if (required && out.isEmpty) {
      throw SkillsEngineException(field, 'at least one item is needed');
    }
    if (out.length > maxItems) {
      throw SkillsEngineException(field, 'at most $maxItems items');
    }
    return out;
  }

  String _shorten(String value, int max) {
    final runes = value.runes.toList();
    if (runes.length <= max) return value;
    return String.fromCharCodes(runes.take(max - 1)) + '…';
  }

  /// Up to two distinct longest words (3+ letters or digits).
  String _fallbackQuery(String query) {
    final seen = <String>{};
    final words = <String>[];
    for (final m in _wordPattern.allMatches(query)) {
      final w = m.group(0)!;
      if (w.runes.length >= 3 && seen.add(w.toLowerCase())) words.add(w);
    }
    final indexed = words.asMap().entries.toList()
      ..sort((a, b) {
        final byLength = b.value.runes.length.compareTo(a.value.runes.length);
        return byLength != 0 ? byLength : a.key.compareTo(b.key);
      });
    return indexed.take(2).map((e) => e.value).join(' ');
  }

  String _queryFrom(String task) {
    final v = task.replaceAll(_blank, ' ').trim();
    final runes = v.runes.toList();
    if (runes.length <= BrainSearchService.maxQueryChars) return v;
    return String.fromCharCodes(runes.take(BrainSearchService.maxQueryChars))
        .trim();
  }
}

class _Hit {
  const _Hit(this.id, this.score, this.matched, this.total);
  final String id;
  final double score;
  final int matched;
  final int total;
}
