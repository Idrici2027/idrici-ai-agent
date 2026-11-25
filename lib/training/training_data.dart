import '../neural/tokenizer.dart';

/// One next-token supervised sample, represented only by token IDs.
class TrainingExample {
  const TrainingExample({required this.contextIds, required this.targetTokenId});
  final List<int> contextIds;
  final int targetTokenId;
}

/// C34: bounded local text cleaning and next-token example preparation.
class TrainingData {
  const TrainingData({this.maxCharsPerDocument = 12000, this.maxExamples = 2000});
  final int maxCharsPerDocument;
  final int maxExamples;

  List<String> clean(Iterable<String> documents) {
    if (maxCharsPerDocument < 1 || maxExamples < 1) throw ArgumentError('Training limits must be positive.');
    final result = <String>[];
    for (final raw in documents) {
      final text = raw.replaceAll(RegExp(r'[\u0000-\u0008\u000B\u000C\u000E-\u001F]'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text.isNotEmpty) result.add(text.length > maxCharsPerDocument ? text.substring(0, maxCharsPerDocument) : text);
    }
    return List.unmodifiable(result);
  }

  List<TrainingExample> buildExamples(List<String> documents, MultilingualTokenizer tokenizer,
      {int contextLength = 8}) {
    if (contextLength < 1 || contextLength > 128) throw ArgumentError('contextLength must be 1..128.');
    final examples = <TrainingExample>[];
    for (final doc in clean(documents)) {
      final ids = tokenizer.encode(doc);
      for (var i = 1; i < ids.length && examples.length < maxExamples; i++) {
        final start = (i - contextLength).clamp(0, i).toInt();
        if (i == start) continue;
        examples.add(TrainingExample(
          contextIds: List.unmodifiable(ids.sublist(start, i)),
          targetTokenId: ids[i],
        ));
      }
      if (examples.length >= maxExamples) break;
    }
    return List.unmodifiable(examples);
  }
}
