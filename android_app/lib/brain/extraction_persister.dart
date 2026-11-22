import 'brain_disable.dart';
import 'brain_experience.dart';
import 'brain_knowledge.dart';
import 'brain_memory.dart';
import 'brain_migration.dart' show BrainStorageException;
import 'brain_skill.dart';
import 'experience_repository.dart';
import 'extraction_conflicts.dart';
import 'extraction_deduplicator.dart';
import 'extraction_models.dart';
import 'extraction_relations.dart';
import 'knowledge_repository.dart';
import 'memory_repository.dart';
import 'skill_repository.dart';

// Saving approved extraction results (step 5) in the local SQLite Brain,
// through the EXISTING repositories only (MemoryRepository,
// KnowledgeRepository, ExperienceRepository, SkillRepository). No SQL, no new
// table, no parallel store.
//
// EXTRACT ONLY: what is saved is each item's own text plus provenance
// metadata under the `extraction` key (policy, importance, confidence,
// merge count, and source references = conversation id, message ids, digest,
// time). No message or conversation text is saved.
//
// Rules
//  * Every row is written with source `extracted`; experiences start
//    `proposed` (never verified).
//  * Before creating, existing rows of the same category (up to the
//    repository's list limit, newest first, archived ones included) are
//    compared with `ExtractionDeduplicator`. A similar existing row is NOT
//    duplicated and NOT overwritten: only its metadata gains the new source
//    reference (`outcome: merged`). The repositories' own exact-duplicate
//    rules remain the backstop (`DuplicatePolicy.returnExisting`).
//  * Relations are applied after the items, only when both ends resolved to
//    a stored id (created or merged): knowledge->memory
//    (`KnowledgeRepository.linkMemory`), skill->knowledge
//    (`SkillRepository.linkKnowledge`), skill->experience
//    (`SkillRepository.linkExperience`). Existing links are kept.
//  * Order: memories, knowledge, experiences, skills. A failure on one item
//    is reported for that item and does not stop the others; nothing already
//    stored is removed or rolled back (each repository write is its own
//    transaction). Never throws for repository errors.
//  * Only items accepted by [approve] (default: all items of the result, which
//    the engine already limited to approved ones) are saved.
//
// B69
//  * CONTRADICTIONS: before the similarity check, a memory / knowledge item
//    is compared with the stored, non-archived rows of its category with
//    `ExtractionConflictDetector`. If it contradicts one, the item is NOT
//    saved and NOT merged; the stored row keeps its content, and its metadata
//    gains an `open` conflict record (`metadata.extraction.conflicts`) for
//    review (`ExtractionConflictReview`). Status `conflict`. Reprocessing the
//    same source logs the same conflict only once.
//  * Each saved item carries `sourceDate` (latest source date) in its
//    `extraction` metadata next to importance and confidence.
//  * RELATIONS TO STORED ROWS: a newly CREATED item is also linked, through
//    the same existing link methods, to stored rows about the same topic
//    (`ExtractionRelationFinder`, strongest few). Links only; nothing changes.

enum ExtractionPersistStatus { created, merged, failed, skipped, conflict }

/// سبب وسم «معطّلة» حين تُنشأ المهارة المستخلصة بانتظار موافقة المستخدم (B125).
const String kSkillAwaitingApprovalReason = 'awaiting_user_approval';

/// نسخة من [metadata] بوسم تعطيل (B120) سببه انتظار موافقة المستخدم. هو وسم
/// التعطيل الموجود نفسه، فتُستبعد المهارة من الاسترجاع حتى يعيد المستخدم
/// تفعيلها بزر «إعادة تفعيل» الحالي، وبهذا تُحذف العلامة كلها (والسبب معها).
Map<String, dynamic> metadataAwaitingApproval(
    Map<String, dynamic> metadata, DateTime at) {
  final out = Map<String, dynamic>.from(metadata);
  out[brainDisabledKey] = <String, dynamic>{
    'at': formatBrainTimestamp(at),
    'reason': kSkillAwaitingApprovalReason,
  };
  return out;
}

/// هل المعلومة معطّلة لأنها بانتظار موافقة المستخدم (لا لأنه عطّلها بنفسه)؟
bool isAwaitingUserApproval(Map<String, dynamic> metadata) {
  final d = metadata[brainDisabledKey];
  return d is Map && d['reason'] == kSkillAwaitingApprovalReason;
}

class ExtractionPersistOutcome {
  const ExtractionPersistOutcome(this.key, this.category, this.status,
      {this.id, this.error, this.conflictReason});
  final String key;
  final ExtractionCategory category;
  final ExtractionPersistStatus status;

  /// Stored row id (created or merged).
  final String? id;

  /// Exception class name only (no content).
  final String? error;

  /// Set when [status] is `conflict`: how the item contradicts row [id].
  final ExtractionConflictReason? conflictReason;
}

class ExtractionPersistReport {
  const ExtractionPersistReport(
      this.outcomes, this.linksCreated, this.linksExisting, this.linksFailed);
  final List<ExtractionPersistOutcome> outcomes;
  final int linksCreated;
  final int linksExisting;
  final int linksFailed;

  int get conflicts => count(ExtractionPersistStatus.conflict);

  int count(ExtractionPersistStatus s, [ExtractionCategory? c]) => outcomes
      .where((o) => o.status == s && (c == null || o.category == c))
      .length;

  int get created => count(ExtractionPersistStatus.created);
  int get merged => count(ExtractionPersistStatus.merged);
  int get failed => count(ExtractionPersistStatus.failed);
  bool get hasFailures => failed > 0 || linksFailed > 0;
}

class ExtractionPersister {
  ExtractionPersister({
    required this.memories,
    required this.knowledge,
    required this.experiences,
    required this.skills,
    this.deduplicator = const ExtractionDeduplicator(),
    this.conflictDetector = const ExtractionConflictDetector(),
    this.relationFinder = const ExtractionRelationFinder(),
    this.skillsAwaitApproval = false,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final MemoryRepository memories;
  final KnowledgeRepository knowledge;
  final ExperienceRepository experiences;
  final SkillRepository skills;
  final ExtractionDeduplicator deduplicator;
  final ExtractionConflictDetector conflictDetector;
  final ExtractionRelationFinder relationFinder;

  /// B125: عند true تُنشأ المهارة الجديدة معطّلة بانتظار موافقة المستخدم
  /// ([metadataAwaitingApproval]). الافتراضي false يحفظ السلوك السابق. دمج
  /// مصدر جديد في مهارة قائمة لا يمسّ محتواها ولا حالة تفعيلها في الحالتين.
  final bool skillsAwaitApproval;
  final DateTime Function() _clock;

  /// بيانات المصدر (`metadata.extraction`) كما تُكتب لعنصر جديد؛ تُستعمل حين
  /// يُنشأ الصف بمسار آخر (محرك التجارب) ويلزم أن يطابق سياسة الاستخلاص.
  Map<String, dynamic> provenanceFor(ExtractedItem item) => _meta(item);

  ExtractionPersistReport persist(ExtractionResult result,
      {bool Function(ExtractedItem item)? approve}) {
    final outcomes = <ExtractionPersistOutcome>[];
    final ids = <String, String>{}; // item key -> stored id
    const order = [
      ExtractionCategory.memory,
      ExtractionCategory.knowledge,
      ExtractionCategory.experience,
      ExtractionCategory.skill,
    ];
    for (final category in order) {
      for (final item in result.of(category)) {
        if (approve != null && !approve(item)) {
          outcomes.add(ExtractionPersistOutcome(
              item.key, category, ExtractionPersistStatus.skipped));
          continue;
        }
        try {
          final o = _save(item);
          // A conflict names the row the item contradicts, NOT a stored copy
          // of the item: its relations must not point at that row. A skipped
          // item (B127B1) was not stored at all, so it never enters `ids`.
          if (o.id != null &&
              o.status != ExtractionPersistStatus.conflict &&
              o.status != ExtractionPersistStatus.skipped) {
            ids[item.key] = o.id!;
          }
          outcomes.add(o);
        } on BrainStorageException catch (e) {
          outcomes.add(ExtractionPersistOutcome(
              item.key, category, ExtractionPersistStatus.failed,
              error: e.runtimeType.toString()));
        }
      }
    }

    var created = 0, existing = 0, failed = 0;
    for (final r in result.relations) {
      final from = ids[r.fromKey];
      final to = ids[r.toKey];
      if (from == null || to == null) continue; // an end was not stored
      try {
        final isNew = switch (r.kind) {
          ExtractionRelationKind.knowledgeFromMemory =>
            knowledge.linkMemory(from, to),
          ExtractionRelationKind.skillUsesKnowledge =>
            skills.linkKnowledge(from, to),
          ExtractionRelationKind.skillUsesExperience =>
            skills.linkExperience(from, to),
        };
        isNew ? created++ : existing++;
      } on BrainStorageException {
        failed++;
      }
    }

    // B69: link newly created items to stored rows about the same topic.
    final createdItems = <(ExtractedItem, String)>[
      for (final o in outcomes)
        if (o.status == ExtractionPersistStatus.created && o.id != null)
          for (final item in result.items)
            if (item.key == o.key) (item, o.id!)
    ];
    if (createdItems.isNotEmpty) {
      try {
        final r = _linkToStored(createdItems);
        created += r.$1;
        existing += r.$2;
        failed += r.$3;
      } on BrainStorageException {
        failed++;
      }
    }
    return ExtractionPersistReport(
        List.unmodifiable(outcomes), created, existing, failed);
  }

  // ------------------------------------------------------------------ items

  ExtractionPersistOutcome _save(ExtractedItem item) {
    switch (item.category) {
      case ExtractionCategory.memory:
        return _saveMemory(item);
      case ExtractionCategory.knowledge:
        return _saveKnowledge(item);
      case ExtractionCategory.experience:
        return _saveExperience(item);
      case ExtractionCategory.skill:
        return _saveSkill(item);
    }
  }

  ExtractionPersistOutcome _saveMemory(ExtractedItem item) {
    final rows = memories.list(limit: MemoryRepository.maxLimit);
    for (final m in rows) {
      if (m.isArchived) continue;
      final reason = conflictDetector.check(m.content, item.content);
      if (reason != null) {
        memories.update(m.id,
            metadata: _logConflict(m.metadata, item, reason, m.id));
        return _conflictOut(item, reason, m.id);
      }
    }
    for (final m in rows) {
      if (deduplicator.textSimilar(m.content, item.content)) {
        memories.update(m.id,
            metadata: _mergeMeta(m.metadata, item));
        return _out(item, ExtractionPersistStatus.merged, m.id);
      }
    }
    final made = memories.create(
      content: item.content,
      type: item.type,
      source: MemorySource.extracted,
      metadata: _meta(item),
      onDuplicate: DuplicatePolicy.returnExisting,
    );
    return _out(item, ExtractionPersistStatus.created, made.id);
  }

  ExtractionPersistOutcome _saveKnowledge(ExtractedItem item) {
    final rows = knowledge.list(limit: KnowledgeRepository.maxLimit);
    for (final k in rows) {
      if (k.isArchived) continue;
      final reason = conflictDetector.check(k.content, item.content);
      if (reason != null) {
        knowledge.update(k.id,
            metadata: _logConflict(k.metadata, item, reason, k.id));
        return _conflictOut(item, reason, k.id);
      }
    }
    for (final k in rows) {
      if (deduplicator.textSimilar(
          '${k.title} ${k.content}', '${item.title} ${item.content}')) {
        knowledge.update(k.id, metadata: _mergeMeta(k.metadata, item));
        return _out(item, ExtractionPersistStatus.merged, k.id);
      }
    }
    final made = knowledge.create(
      title: item.title,
      content: item.content,
      type: item.type,
      source: KnowledgeSource.extracted,
      metadata: _meta(item),
      onDuplicate: DuplicatePolicy.returnExisting,
    );
    return _out(item, ExtractionPersistStatus.created, made.id);
  }

  ExtractionPersistOutcome _saveExperience(ExtractedItem item) {
    final rows = experiences.list(limit: ExperienceRepository.maxLimit);
    for (final e in rows) {
      if (deduplicator.textSimilar(
          '${e.title} ${e.content}', '${item.title} ${item.content}')) {
        experiences.update(e.id, metadata: _mergeMeta(e.metadata, item));
        return _out(item, ExtractionPersistStatus.merged, e.id);
      }
    }
    final made = experiences.create(
      title: item.title,
      content: item.content,
      outcome: item.outcome,
      type: item.type,
      source: ExperienceSource.extracted,
      status: ExperienceStatus.proposed,
      metadata: _meta(item),
      onDuplicate: DuplicatePolicy.returnExisting,
    );
    return _out(item, ExtractionPersistStatus.created, made.id);
  }

  ExtractionPersistOutcome _saveSkill(ExtractedItem item) {
    final rows = skills.list(limit: SkillRepository.maxLimit);
    for (final s in rows) {
      final sameName = normalizeExtractionText(s.name) ==
          normalizeExtractionText(item.title);
      if (sameName ||
          deduplicator.textSimilar(
              '${s.name} ${s.content}', '${item.title} ${item.content}')) {
        skills.update(s.id, metadata: _mergeMeta(s.metadata, item));
        return _out(item, ExtractionPersistStatus.merged, s.id);
      }
    }
    final made = skills.create(
      name: item.title,
      description: item.description,
      content: item.content,
      type: item.type,
      source: SkillSource.extracted,
      metadata: skillsAwaitApproval
          ? metadataAwaitingApproval(_meta(item), _clock())
          : _meta(item),
      onDuplicate: DuplicatePolicy.returnExisting,
    );
    return _out(item, ExtractionPersistStatus.created, made.id);
  }

  ExtractionPersistOutcome _out(
          ExtractedItem item, ExtractionPersistStatus s, String id) =>
      ExtractionPersistOutcome(item.key, item.category, s, id: id);

  ExtractionPersistOutcome _conflictOut(
          ExtractedItem item, ExtractionConflictReason reason, String rowId) =>
      ExtractionPersistOutcome(
          item.key, item.category, ExtractionPersistStatus.conflict,
          id: rowId, conflictReason: reason);

  /// Existing metadata plus one `open` conflict record (content untouched).
  Map<String, dynamic> _logConflict(Map<String, dynamic> existing,
          ExtractedItem item, ExtractionConflictReason reason, String rowId) =>
      withExtractionConflict(
          existing,
          ExtractionConflictRecord.of(
              rejected: item,
              reason: reason,
              rowId: rowId,
              detectedAt: _clock().toUtc().toIso8601String()));

  // ------------------------------------------------- links to stored rows

  /// (created, already existing, failed) link counts.
  (int, int, int) _linkToStored(List<(ExtractedItem, String)> createdItems) {
    var created = 0, existing = 0, failed = 0;
    void tally(bool Function() link) {
      try {
        link() ? created++ : existing++;
      } on BrainStorageException {
        failed++;
      }
    }

    // Stored rows are listed once (newest first, archived ones left out).
    final mems = [
      for (final m in memories.list(limit: MemoryRepository.maxLimit))
        if (!m.isArchived) m
    ];
    final knows = [
      for (final k in knowledge.list(limit: KnowledgeRepository.maxLimit))
        if (!k.isArchived) k
    ];
    final exps = experiences.list(limit: ExperienceRepository.maxLimit);
    final skls = skills.list(limit: SkillRepository.maxLimit);

    List<T> top<T>(List<(T, double)> scored) {
      scored.sort((a, b) => b.$2.compareTo(a.$2));
      return [for (final e in scored.take(relationFinder.maxPerItem)) e.$1];
    }

    for (final (item, id) in createdItems) {
      final own = item.category == ExtractionCategory.memory
          ? item.content
          : '${item.title} ${item.content}';
      double s(String other) => relationFinder.score(own, other);
      switch (item.category) {
        case ExtractionCategory.knowledge:
          // knowledge -> memories; skills -> this knowledge
          for (final m in top([
            for (final m in mems)
              if (s(m.content) > 0) (m, s(m.content))
          ])) {
            tally(() => knowledge.linkMemory(id, m.id));
          }
          for (final sk in top([
            for (final sk in skls)
              if (s('${sk.name} ${sk.content}') > 0)
                (sk, s('${sk.name} ${sk.content}'))
          ])) {
            tally(() => skills.linkKnowledge(sk.id, id));
          }
        case ExtractionCategory.memory:
          // knowledge -> this memory
          for (final k in top([
            for (final k in knows)
              if (s('${k.title} ${k.content}') > 0)
                (k, s('${k.title} ${k.content}'))
          ])) {
            tally(() => knowledge.linkMemory(k.id, id));
          }
        case ExtractionCategory.experience:
          // skills -> this experience
          for (final sk in top([
            for (final sk in skls)
              if (s('${sk.name} ${sk.content}') > 0)
                (sk, s('${sk.name} ${sk.content}'))
          ])) {
            tally(() => skills.linkExperience(sk.id, id));
          }
        case ExtractionCategory.skill:
          // this skill -> knowledge and experiences
          for (final k in top([
            for (final k in knows)
              if (s('${k.title} ${k.content}') > 0)
                (k, s('${k.title} ${k.content}'))
          ])) {
            tally(() => skills.linkKnowledge(id, k.id));
          }
          for (final e in top([
            for (final e in exps)
              if (s('${e.title} ${e.content}') > 0)
                (e, s('${e.title} ${e.content}'))
          ])) {
            tally(() => skills.linkExperience(id, e.id));
          }
      }
    }
    return (created, existing, failed);
  }

  // --------------------------------------------------------------- metadata

  Map<String, dynamic> _meta(ExtractedItem item) => {
        'extraction': {
          'policy': kExtractionPolicy.name,
          'importance': item.importance,
          'confidence': item.confidence,
          'mergedCount': item.mergedCount,
          'lastSeenAt': _clock().toUtc().toIso8601String(),
          'sourceDate': item.sourceDate,
          'sources': [
            for (final s in item.sources.take(deduplicator.maxSourcesPerItem))
              s.toJson()
          ],
        },
      };

  static String _laterDate(Object? a, String b) =>
      a is String && a.compareTo(b) > 0 ? a : b;

  /// Existing metadata kept as is; only the `extraction` block gains the
  /// new sources (union by conversation + digest, capped) and the maxima.
  Map<String, dynamic> _mergeMeta(
      Map<String, dynamic> existing, ExtractedItem item) {
    final out = Map<String, dynamic>.from(existing);
    final old = existing['extraction'];
    final oldMap =
        old is Map ? Map<String, dynamic>.from(old) : <String, dynamic>{};
    final seen = <String>{};
    final sources = <Map<String, Object?>>[];
    void add(ExtractionSourceRef? s) {
      if (s != null &&
          seen.add(s.identity) &&
          sources.length < deduplicator.maxSourcesPerItem) {
        sources.add(s.toJson());
      }
    }

    final oldSources = oldMap['sources'];
    if (oldSources is List) {
      for (final raw in oldSources) {
        add(ExtractionSourceRef.fromJson(raw));
      }
    }
    for (final s in item.sources) {
      add(s);
    }
    num maxOf(Object? a, double b) => a is num && a > b ? a : b;
    final oldCount = oldMap['mergedCount'];
    out['extraction'] = {
      ...oldMap,
      'policy': kExtractionPolicy.name,
      'importance': maxOf(oldMap['importance'], item.importance),
      'confidence': maxOf(oldMap['confidence'], item.confidence),
      'mergedCount': (oldCount is int ? oldCount : 1) + item.mergedCount,
      'lastSeenAt': _clock().toUtc().toIso8601String(),
      'sourceDate': _laterDate(oldMap['sourceDate'], item.sourceDate),
      'sources': sources,
    };
    return out;
  }
}
