import 'extraction_deduplicator.dart';
import 'extraction_models.dart';
import 'knowledge_repository.dart';
import 'memory_repository.dart';

// Contradiction detection and the conflict log (B69, step 5).
//
// RULE: unconfirmed or contradictory information is REFUSED, never merged and
// never allowed to overwrite or delete what is already kept. A refused item is
// recorded as a conflict on the row it contradicts (`metadata.extraction.
// conflicts`, status `open`) so a person can review it later. No new table:
// the log lives in the existing metadata of the existing rows.
//
// Only memories and knowledge are checked (facts, preferences, goals,
// decisions, project facts). Experiences are records of events and skills are
// procedures: two different outcomes of the same thing are not contradictions.
//
// DETECTION (offline, deterministic, conservative: when unsure, no conflict)
//   valueChange  a single-valued fact has a different value
//                (my name is / I live in / I am from / I work at / age).
//   negation     same content words, but one statement is negated.
//   opposite     same content words, one opposite word swapped for another
//                (like/hate, enable/disable, dark/light, always/never...).
// The check runs BEFORE similarity-based merging, because "I like dark mode"
// and "I don't like dark mode" are textually similar but opposite.

const Set<String> _negators = {
  'not', 'no', 'never', 'without',
  '\u0644\u0627', '\u0644\u0645', '\u0644\u0646', '\u0644\u064A\u0633', '\u0644\u064A\u0633\u062A', '\u0628\u062F\u0648\u0646',
};

final RegExp _contraction = RegExp(
    r"\b(?:don|doesn|didn|isn|aren|wasn|weren|won|wouldn|shouldn|couldn|haven|hasn|hadn)['\u2019]t\b|\bcan['\u2019]t\b|\bcannot\b",
    caseSensitive: false);

// Opposite word pairs (compared on normalised tokens).
const List<(String, String)> _opposites = [
  ('like', 'hate'),
  ('like', 'dislike'),
  ('love', 'hate'),
  ('prefer', 'avoid'),
  ('enable', 'disable'),
  ('enabled', 'disabled'),
  ('allow', 'forbid'),
  ('allowed', 'forbidden'),
  ('always', 'never'),
  ('dark', 'light'),
  ('increase', 'decrease'),
  ('start', 'stop'),
  ('use', 'avoid'),
  ('on', 'off'),
  ('yes', 'no'),
  ('\u0623\u062D\u0628', '\u0623\u0643\u0631\u0647'),
  ('\u062F\u0627\u0626\u0645\u0627', '\u0623\u0628\u062F\u0627'),
  ('\u062A\u0641\u0639\u064A\u0644', '\u062A\u0639\u0637\u064A\u0644'),
  ('\u062F\u0627\u0643\u0646', '\u0641\u0627\u062A\u062D'),
  ('\u0645\u0641\u0639\u0644', '\u0645\u0639\u0637\u0644'),
];

final Set<(String, String)> _oppositeNorm = {
  for (final p in _opposites)
    (normalizeExtractionText(p.$1), normalizeExtractionText(p.$2)),
};

class _Slot {
  const _Slot(this.name, this.re);
  final String name;
  final RegExp re;
}

// Single-valued facts, matched on NORMALISED text (lower case, punctuation
// removed, so "I'm" is "i m").
final List<_Slot> _slots = [
  _Slot('name', RegExp(r'\bmy name is (.+?)(?: and | but |$)')),
  _Slot('name', RegExp(r'(?:^| )\u0627\u0633\u0645\u064A (.+?)(?: \u0648 |$)')),
  _Slot('residence', RegExp(r'\bi (?:live|stay) in (.+?)(?: and | but |$)')),
  _Slot('residence',
      RegExp(r'(?:^| )(?:\u0627\u0639\u064A\u0634|\u0627\u0633\u0643\u0646) \u0641\u064A (.+?)(?: \u0648 |$)')),
  _Slot('origin', RegExp(r'\bi (?:am|m) from (.+?)(?: and | but |$)')),
  _Slot('origin', RegExp(r'(?:^| )\u0627\u0646\u0627 \u0645\u0646 (.+?)(?: \u0648 |$)')),
  _Slot('employer', RegExp(r'\bi work (?:at|for) (.+?)(?: and | but |$)')),
  _Slot('employer',
      RegExp(r'(?:^| )\u0627\u0639\u0645\u0644 (?:\u0641\u064A|\u0644\u062F\u064A) (.+?)(?: \u0648 |$)')),
  _Slot('age', RegExp(r'\bi (?:am|m) (\d{1,3}) years? old')),
  _Slot('age', RegExp(r'\bmy age is (\d{1,3})')),
  _Slot('age', RegExp(r'(?:^| )\u0639\u0645\u0631\u064A (\d{1,3})')),
];

Map<String, String> _slotValues(String text) {
  final n = normalizeExtractionText(text);
  final out = <String, String>{};
  for (final s in _slots) {
    final m = s.re.firstMatch(n);
    if (m != null && !out.containsKey(s.name)) {
      final v = (m.group(1) ?? '').trim();
      if (v.isNotEmpty) out[s.name] = v;
    }
  }
  return out;
}

class ExtractionConflictDetector {
  const ExtractionConflictDetector(
      {this.minSharedTokens = 2, this.minSimilarity = 0.6});

  /// Content words the two statements must share before they can disagree.
  final int minSharedTokens;

  /// Jaccard similarity of the content words (negations/opposites removed).
  final double minSimilarity;

  /// Why [candidate] contradicts [existing], or null (also when they are the
  /// same statement or unrelated).
  ExtractionConflictReason? check(String existing, String candidate) {
    final a = existing.trim();
    final b = candidate.trim();
    if (a.isEmpty || b.isEmpty) return null;
    if (normalizeExtractionText(a) == normalizeExtractionText(b)) return null;

    final sa = _slotValues(a);
    final sb = _slotValues(b);
    for (final e in sa.entries) {
      final other = sb[e.key];
      if (other == null || other == e.value) continue;
      final va = e.value.split(' ').toSet();
      final vb = other.split(' ').toSet();
      // "Ahmed" vs "Ahmed Ali" is more detail, not a contradiction.
      if (va.containsAll(vb) || vb.containsAll(va)) continue;
      return ExtractionConflictReason.valueChange;
    }

    final ta = _tokens(a);
    final tb = _tokens(b);
    final negA = ta.any(_negators.contains);
    final negB = tb.any(_negators.contains);
    final ca = ta.difference(_negators);
    final cb = tb.difference(_negators);

    if (negA != negB && _overlap(ca, cb)) {
      return ExtractionConflictReason.negation;
    }

    for (final p in _oppositeNorm) {
      final aFirst = ca.contains(p.$1) &&
          !ca.contains(p.$2) &&
          cb.contains(p.$2) &&
          !cb.contains(p.$1);
      final bFirst = ca.contains(p.$2) &&
          !ca.contains(p.$1) &&
          cb.contains(p.$1) &&
          !cb.contains(p.$2);
      if (!aFirst && !bFirst) continue;
      final drop = {p.$1, p.$2};
      if (_overlap(ca.difference(drop), cb.difference(drop))) {
        return ExtractionConflictReason.opposite;
      }
    }
    return null;
  }

  static Set<String> _tokens(String text) =>
      extractionTokens(text.replaceAll(_contraction, ' not '));

  bool _overlap(Set<String> x, Set<String> y) {
    final shared = x.intersection(y).length;
    if (shared < minSharedTokens) return false;
    final union = x.length + y.length - shared;
    return union > 0 && shared / union >= minSimilarity;
  }
}

// ---------------------------------------------------------------- the log

const int kMaxConflictsPerRow = 8;
const int kMaxConflictTextChars = 300;

enum ExtractionConflictStatus { open, keptExisting, acceptedByUser, dismissed }

/// One logged conflict (lives in the row's `metadata.extraction.conflicts`).
class ExtractionConflictRecord {
  const ExtractionConflictRecord({
    required this.id,
    required this.reason,
    required this.status,
    required this.detectedAt,
    required this.candidateKey,
    required this.candidateCategory,
    required this.candidateType,
    required this.candidateText,
    required this.candidateImportance,
    required this.candidateConfidence,
    required this.candidateSourceDate,
    required this.candidateSources,
    this.resolvedAt,
  });

  /// Stable: reprocessing the same source does not log it twice.
  final String id;
  final ExtractionConflictReason reason;
  final ExtractionConflictStatus status;
  final String detectedAt;
  final String candidateKey;
  final String candidateCategory;
  final String candidateType;

  /// The refused sentence, cut at [kMaxConflictTextChars].
  final String candidateText;
  final double candidateImportance;
  final double candidateConfidence;
  final String candidateSourceDate;
  final List<ExtractionSourceRef> candidateSources;
  final String? resolvedAt;

  bool get isOpen => status == ExtractionConflictStatus.open;

  static String idFor(
          ExtractionConflictReason reason, String candidateKey, String rowId) =>
      extractionDigest('${reason.name}|$candidateKey|$rowId').substring(0, 12);

  factory ExtractionConflictRecord.of({
    required ExtractedItem rejected,
    required ExtractionConflictReason reason,
    required String rowId,
    required String detectedAt,
  }) {
    final text = rejected.content.trim();
    return ExtractionConflictRecord(
      id: idFor(reason, rejected.key, rowId),
      reason: reason,
      status: ExtractionConflictStatus.open,
      detectedAt: detectedAt,
      candidateKey: rejected.key,
      candidateCategory: rejected.category.name,
      candidateType: rejected.type,
      candidateText: text.length <= kMaxConflictTextChars
          ? text
          : text.substring(0, kMaxConflictTextChars),
      candidateImportance: rejected.importance,
      candidateConfidence: rejected.confidence,
      candidateSourceDate: rejected.sourceDate,
      candidateSources: rejected.sources.take(3).toList(),
    );
  }

  ExtractionConflictRecord resolved(
          ExtractionConflictStatus status, String at) =>
      ExtractionConflictRecord(
        id: id,
        reason: reason,
        status: status,
        detectedAt: detectedAt,
        candidateKey: candidateKey,
        candidateCategory: candidateCategory,
        candidateType: candidateType,
        candidateText: candidateText,
        candidateImportance: candidateImportance,
        candidateConfidence: candidateConfidence,
        candidateSourceDate: candidateSourceDate,
        candidateSources: candidateSources,
        resolvedAt: at,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'reason': reason.name,
        'status': status.name,
        'detectedAt': detectedAt,
        if (resolvedAt != null) 'resolvedAt': resolvedAt,
        'candidate': {
          'key': candidateKey,
          'category': candidateCategory,
          'type': candidateType,
          'text': candidateText,
          'importance': candidateImportance,
          'confidence': candidateConfidence,
          'sourceDate': candidateSourceDate,
          'sources': [for (final s in candidateSources) s.toJson()],
        },
      };

  /// Null when [raw] is not a conflict record (damaged data is skipped, not
  /// repaired).
  static ExtractionConflictRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final reason = raw['reason'];
    final status = raw['status'];
    final at = raw['detectedAt'];
    final c = raw['candidate'];
    if (id is! String ||
        reason is! String ||
        status is! String ||
        at is! String ||
        c is! Map) {
      return null;
    }
    ExtractionConflictReason? r;
    for (final v in ExtractionConflictReason.values) {
      if (v.name == reason) r = v;
    }
    ExtractionConflictStatus? s;
    for (final v in ExtractionConflictStatus.values) {
      if (v.name == status) s = v;
    }
    if (r == null || s == null) return null;
    final text = c['text'];
    if (text is! String) return null;
    final sources = c['sources'];
    num n(Object? v) => v is num ? v : 0;
    return ExtractionConflictRecord(
      id: id,
      reason: r,
      status: s,
      detectedAt: at,
      candidateKey: c['key']?.toString() ?? '',
      candidateCategory: c['category']?.toString() ?? '',
      candidateType: c['type']?.toString() ?? '',
      candidateText: text,
      candidateImportance: n(c['importance']).toDouble(),
      candidateConfidence: n(c['confidence']).toDouble(),
      candidateSourceDate: c['sourceDate']?.toString() ?? '',
      candidateSources: [
        if (sources is List)
          for (final x in sources)
            if (ExtractionSourceRef.fromJson(x) != null)
              ExtractionSourceRef.fromJson(x)!
      ],
      resolvedAt: raw['resolvedAt'] is String ? raw['resolvedAt'] as String : null,
    );
  }
}

/// Conflict records stored in [metadata] (empty when there are none).
List<ExtractionConflictRecord> readExtractionConflicts(
    Map<String, dynamic> metadata) {
  final ex = metadata['extraction'];
  if (ex is! Map) return const [];
  final list = ex['conflicts'];
  if (list is! List) return const [];
  return [
    for (final raw in list)
      if (ExtractionConflictRecord.fromJson(raw) != null)
        ExtractionConflictRecord.fromJson(raw)!
  ];
}

/// New metadata with [record] added (or replaced when the id is known).
/// Everything else in the metadata is kept as is. When the log is full the
/// oldest RESOLVED record goes first; if every record is still open, the
/// oldest open one goes and `extraction.conflictsOverflow` counts it, so a
/// loss is never silent.
Map<String, dynamic> withExtractionConflict(
    Map<String, dynamic> metadata, ExtractionConflictRecord record) {
  final out = Map<String, dynamic>.from(metadata);
  final ex = metadata['extraction'];
  final exMap = ex is Map ? Map<String, dynamic>.from(ex) : <String, dynamic>{};
  final records = readExtractionConflicts(metadata);
  final at = records.indexWhere((r) => r.id == record.id);
  if (at >= 0) {
    records[at] = record;
  } else {
    records.add(record);
  }
  var overflow = exMap['conflictsOverflow'] is int
      ? exMap['conflictsOverflow'] as int
      : 0;
  while (records.length > kMaxConflictsPerRow) {
    final drop = records.indexWhere((r) => !r.isOpen);
    records.removeAt(drop >= 0 ? drop : 0);
    if (drop < 0) overflow++;
  }
  exMap['conflicts'] = [for (final r in records) r.toJson()];
  if (overflow > 0) exMap['conflictsOverflow'] = overflow;
  out['extraction'] = exMap;
  return out;
}

// ---------------------------------------------------------------- review

class ExtractionConflictReviewItem {
  const ExtractionConflictReviewItem(
      {required this.category,
      required this.rowId,
      required this.rowText,
      required this.record});
  final ExtractionCategory category;
  final String rowId;

  /// The kept (existing) statement the record contradicts.
  final String rowText;
  final ExtractionConflictRecord record;
}

/// Lists and settles logged conflicts, through the existing repositories.
/// Settling only changes the record's status in the row's metadata: it never
/// edits, archives or deletes the kept content. Accepting new information is
/// done by the person with the normal repository operations.
class ExtractionConflictReview {
  ExtractionConflictReview(
      {required this.memories,
      required this.knowledge,
      DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final MemoryRepository memories;
  final KnowledgeRepository knowledge;
  final DateTime Function() _clock;

  List<ExtractionConflictReviewItem> listOpen() {
    final out = <ExtractionConflictReviewItem>[];
    for (final m in memories.list(limit: MemoryRepository.maxLimit)) {
      for (final r in readExtractionConflicts(m.metadata)) {
        if (r.isOpen) {
          out.add(ExtractionConflictReviewItem(
              category: ExtractionCategory.memory,
              rowId: m.id,
              rowText: m.content,
              record: r));
        }
      }
    }
    for (final k in knowledge.list(limit: KnowledgeRepository.maxLimit)) {
      for (final r in readExtractionConflicts(k.metadata)) {
        if (r.isOpen) {
          out.add(ExtractionConflictReviewItem(
              category: ExtractionCategory.knowledge,
              rowId: k.id,
              rowText: k.content,
              record: r));
        }
      }
    }
    return out;
  }

  /// Settles one record; false when the row or the record does not exist or
  /// the record is already settled. [status] must not be `open`.
  bool resolve(ExtractionCategory category, String rowId, String conflictId,
      ExtractionConflictStatus status) {
    if (status == ExtractionConflictStatus.open) return false;
    if (category != ExtractionCategory.memory &&
        category != ExtractionCategory.knowledge) {
      return false;
    }
    final meta = category == ExtractionCategory.memory
        ? memories.getById(rowId)?.metadata
        : knowledge.getById(rowId)?.metadata;
    if (meta == null) return false;
    ExtractionConflictRecord? found;
    for (final r in readExtractionConflicts(meta)) {
      if (r.id == conflictId) found = r;
    }
    if (found == null || !found.isOpen) return false;
    final next = withExtractionConflict(
        meta, found.resolved(status, _clock().toUtc().toIso8601String()));
    if (category == ExtractionCategory.memory) {
      memories.update(rowId, metadata: next);
    } else {
      knowledge.update(rowId, metadata: next);
    }
    return true;
  }
}
