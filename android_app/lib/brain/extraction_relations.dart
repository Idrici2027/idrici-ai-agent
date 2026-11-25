import 'extraction_deduplicator.dart';
import 'extraction_models.dart';

// Relation discovery between memories, knowledge, experiences and skills
// (B69, step 3). Adds topic-based relations to the existing same-message ones.
//
// Only the relations the existing repositories can store are produced:
//   knowledge -> memory      (KnowledgeRepository.linkMemory)
//   skill     -> knowledge   (SkillRepository.linkKnowledge)
//   skill     -> experience  (SkillRepository.linkExperience)
// Relations are links only: they never change or remove any item. Offline and
// deterministic: topic words (normalised, without stop words) are compared by
// overlap coefficient, shared / size of the smaller word set.

class ExtractionRelationFinder {
  const ExtractionRelationFinder(
      {this.minSharedTokens = 2, this.minOverlap = 0.4, this.maxPerItem = 3});

  final int minSharedTokens;

  /// shared words / words of the smaller text.
  final double minOverlap;

  /// Strongest links kept per source item.
  final int maxPerItem;

  /// 0 when the two texts are not about the same thing, else 0..1.
  double score(String a, String b) {
    final ta = extractionTokens(a);
    final tb = extractionTokens(b);
    final smaller = ta.length < tb.length ? ta.length : tb.length;
    if (smaller < 3) return 0;
    final shared = ta.intersection(tb).length;
    if (shared < minSharedTokens) return 0;
    final ratio = shared / smaller;
    return ratio >= minOverlap ? ratio : 0;
  }

  static String _text(ExtractedItem i) =>
      i.category == ExtractionCategory.memory
          ? i.content
          : '${i.title} ${i.content}';

  /// Topic relations among [items] (already merged). Existing relations are
  /// not repeated by the caller: identities are compared there.
  List<ExtractionRelation> findAmong(List<ExtractedItem> items) {
    final out = <ExtractionRelation>[];
    void pair(ExtractionCategory from, ExtractionCategory to,
        ExtractionRelationKind kind) {
      for (final f in items.where((i) => i.category == from)) {
        final scored = <(ExtractedItem, double)>[];
        for (final t in items.where((i) => i.category == to)) {
          if (t.key == f.key) continue;
          final s = score(_text(f), _text(t));
          if (s > 0) scored.add((t, s));
        }
        scored.sort((x, y) => y.$2.compareTo(x.$2));
        for (final e in scored.take(maxPerItem)) {
          out.add(ExtractionRelation(kind, f.key, e.$1.key,
              basis: ExtractionRelationBasis.sharedTopic, strength: e.$2));
        }
      }
    }

    pair(ExtractionCategory.knowledge, ExtractionCategory.memory,
        ExtractionRelationKind.knowledgeFromMemory);
    pair(ExtractionCategory.skill, ExtractionCategory.knowledge,
        ExtractionRelationKind.skillUsesKnowledge);
    pair(ExtractionCategory.skill, ExtractionCategory.experience,
        ExtractionRelationKind.skillUsesExperience);
    return out;
  }
}
