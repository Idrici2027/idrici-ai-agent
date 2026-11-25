import '../brain/brain_disable.dart';
import '../brain/brain_search.dart';
import '../brain/knowledge_reader.dart';

class KnowledgeContextSnapshot {
  const KnowledgeContextSnapshot(this.textEntries);
  final List<String> textEntries;
}

/// C40: read-only bridge to the existing KnowledgeReader and local BrainSearchService.
/// It creates no parallel index, database, document store, or network client.
class KnowledgeAdapter {
  const KnowledgeAdapter({required this.reader, this.search});
  final KnowledgeReader reader;
  final BrainSearchService? search;

  Future<KnowledgeContextSnapshot> collect({
    required bool consent,
    String? query,
    int limit = 12,
  }) async {
    if (!consent) return const KnowledgeContextSnapshot([]);
    if (limit < 1 || limit > 40) throw ArgumentError('limit must be 1..40.');
    final q = query?.trim() ?? '';
    final service = search;
    if (q.isNotEmpty && service != null) {
      final hits = service.search(q, kinds: {BrainSearchKind.knowledge},
          limit: limit, includeArchived: false, includeDisabled: false);
      return KnowledgeContextSnapshot(List.unmodifiable(hits.map(
        (hit) => 'Knowledge search: ${hit.title} — ${hit.snippet}')));
    }
    final snapshot = await reader.loadActive(limit: limit);
    final entries = snapshot.items.where((item) => !item.isDisabled && item.content.trim().isNotEmpty)
        .map((item) => 'Knowledge: ${item.title} — ${item.content}').toList(growable: false);
    return KnowledgeContextSnapshot(List.unmodifiable(entries));
  }
}
