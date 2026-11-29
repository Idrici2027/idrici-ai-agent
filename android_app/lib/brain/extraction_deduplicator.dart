import 'extraction_models.dart';

// De-duplication and merging of extracted items (step 4).
//
// SIMILARITY: both texts are normalised (case, Arabic letter variants and
// diacritics, punctuation), reduced to word sets without stop words, and
// compared by Jaccard similarity and by containment (one text inside the
// other). Items are only ever compared inside the SAME category.
//
// MERGING keeps one item and loses nothing that matters: the longer content
// wins, importance / confidence take the maximum, sources are the union (by
// conversation + source digest), and relations of the dropped item are
// re-pointed to the kept one, so relationships and provenance survive.

/// Lower-case, Arabic-normalised, punctuation-free text (single spaces).
String normalizeExtractionText(String input) {
  var s = input.toLowerCase();
  s = s.replaceAll(RegExp('[\u064B-\u065F\u0670\u0640]'), '');
  s = s
      .replaceAll(RegExp('[\u0623\u0625\u0622]'), '\u0627')
      .replaceAll('\u0649', '\u064A')
      .replaceAll('\u0629', '\u0647');
  s = s.replaceAll(RegExp(r'[^\p{L}\p{N}\s]', unicode: true), ' ');
  return s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

const Set<String> _stop = {
  'the', 'a', 'an', 'is', 'are', 'of', 'to', 'and', 'in', 'on', 'it', 'that',
  'this', 'for', 'with', 'i', 'my', 'you', 'be', 'as', 'at', 'or',
  '\u0641\u064A', '\u0645\u0646', '\u0639\u0644\u0649', '\u0627\u0646',
  '\u0627\u0644\u0649', '\u0639\u0646', '\u0647\u0648', '\u0647\u064A',
  '\u0645\u0627', '\u0647\u0630\u0627', '\u0647\u0630\u0647', '\u0648',
};

Set<String> extractionTokens(String text) => {
      for (final t in normalizeExtractionText(text).split(' '))
        if (t.length >= 2 && !_stop.contains(t)) t
    };

class ExtractionMergeResult {
  const ExtractionMergeResult(
      {required this.items, required this.relations, required this.merged});
  final List<ExtractedItem> items;
  final List<ExtractionRelation> relations;

  /// Number of items folded into another one.
  final int merged;
}

class ExtractionDeduplicator {
  const ExtractionDeduplicator({
    this.jaccardThreshold = 0.7,
    this.containmentThreshold = 0.9,
    this.minContainmentTokens = 4,
    this.maxSourcesPerItem = 20,
  });

  final double jaccardThreshold;
  final double containmentThreshold;

  /// Containment only counts when the smaller text has this many words.
  final int minContainmentTokens;

  /// Cap that keeps stored provenance metadata small.
  final int maxSourcesPerItem;

  bool textSimilar(String a, String b) {
    final na = normalizeExtractionText(a);
    final nb = normalizeExtractionText(b);
    if (na.isEmpty || nb.isEmpty) return false;
    if (na == nb) return true;
    final ta = extractionTokens(a);
    final tb = extractionTokens(b);
    if (ta.isEmpty || tb.isEmpty) return false;
    final inter = ta.intersection(tb).length;
    final union = ta.length + tb.length - inter;
    if (union > 0 && inter / union >= jaccardThreshold) return true;
    final small = ta.length < tb.length ? ta.length : tb.length;
    return small >= minContainmentTokens &&
        inter / small >= containmentThreshold;
  }

  /// Same category and similar identity text. Skills compare name first
  /// (the store enforces unique names).
  bool isSimilar(ExtractedItem a, ExtractedItem b) {
    if (a.category != b.category) return false;
    if (a.category == ExtractionCategory.skill &&
        normalizeExtractionText(a.title) == normalizeExtractionText(b.title)) {
      return true;
    }
    return textSimilar(_identityText(a), _identityText(b));
  }

  static String _identityText(ExtractedItem i) =>
      i.category == ExtractionCategory.memory
          ? i.content
          : '${i.title} ${i.content}';

  /// Merges [other] into [keep] (the key of [keep] is preserved).
  ExtractedItem merge(ExtractedItem keep, ExtractedItem other) {
    final seen = <String>{};
    final sources = <ExtractionSourceRef>[];
    for (final s in [...keep.sources, ...other.sources]) {
      if (seen.add(s.identity) && sources.length < maxSourcesPerItem) {
        sources.add(s);
      }
    }
    final longer = other.content.length > keep.content.length;
    return keep.copyWith(
      content: longer ? other.content : keep.content,
      outcome: keep.outcome.isNotEmpty ? keep.outcome : other.outcome,
      description:
          keep.description.isNotEmpty ? keep.description : other.description,
      importance:
          other.importance > keep.importance ? other.importance : keep.importance,
      confidence:
          other.confidence > keep.confidence ? other.confidence : keep.confidence,
      sources: sources,
      mergedCount: keep.mergedCount + other.mergedCount,
    );
  }

  /// Folds similar items of one batch together and re-points relations.
  ExtractionMergeResult mergeBatch(
      List<ExtractedItem> items, List<ExtractionRelation> relations) {
    final kept = <ExtractedItem>[];
    final remap = <String, String>{};
    var merged = 0;
    for (final item in items) {
      var target = -1;
      for (var i = 0; i < kept.length; i++) {
        if (isSimilar(kept[i], item)) {
          target = i;
          break;
        }
      }
      if (target < 0) {
        kept.add(item);
        remap[item.key] = item.key;
      } else {
        kept[target] = merge(kept[target], item);
        remap[item.key] = kept[target].key;
        merged++;
      }
    }
    final seen = <String>{};
    final out = <ExtractionRelation>[];
    for (final r in relations) {
      final from = remap[r.fromKey];
      final to = remap[r.toKey];
      if (from == null || to == null || from == to) continue;
      final nr = ExtractionRelation(r.kind, from, to);
      if (seen.add(nr.identity)) out.add(nr);
    }
    return ExtractionMergeResult(
        items: List.unmodifiable(kept),
        relations: List.unmodifiable(out),
        merged: merged);
  }
}
