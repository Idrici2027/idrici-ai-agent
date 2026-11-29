import 'attention.dart';
import 'embeddings.dart';
import 'neural_layers.dart';
import 'neural_architecture.dart';
import 'tokenizer.dart';

/// واجهة مشتركة لأي مولّد نصوص محلي (المولّد الأولي القديم أو نموذج إدريسي).
abstract class TextGenerationEngine {
  String generate(String prompt, {int maxNewTokens = 24});
}

/// C33: autoregressive greedy next-token baseline built from locally initialized parts.
/// Quality depends entirely on training data and training; no quality is implied.
class TextGenerator implements TextGenerationEngine {
  TextGenerator({required this.tokenizer, required this.embeddings,
      required this.projection, this.attention = const SelfAttention(), this.architecture}) {
    if (embeddings.vocabularySize != tokenizer.vocabSize ||
        projection.inputSize != embeddings.dimension ||
        projection.outputSize != tokenizer.vocabSize ||
        (architecture != null && (architecture!.inputSize != embeddings.dimension || architecture!.outputSize != tokenizer.vocabSize))) {
      throw ArgumentError('Generator components have incompatible dimensions.');
    }
  }
  final MultilingualTokenizer tokenizer;
  final TokenEmbeddings embeddings;
  final DenseLayer projection;
  final SelfAttention attention;
  /// Optional C28 network head; when supplied it is the active trainable head.
  final NeuralArchitecture? architecture;
  int trainingSteps = 0;
  bool get hasTrainingUpdates => trainingSteps > 0;

  List<double> logitsFor(List<int> contextIds) {
    if (contextIds.isEmpty) throw ArgumentError('Context cannot be empty.');
    final attended = attention.call(embeddings.encode(contextIds));
    final pooled = List<double>.generate(embeddings.dimension, (d) =>
      attended.fold<double>(0, (sum, row) => sum + row[d]) / attended.length);
    return architecture?.forward(pooled) ?? projection.call(pooled);
  }

  /// Greedy decoding only; deliberately bounded for mobile memory/latency.
  /// تنبيه: هذا المولّد الأولي لا يُنتج جواباً مفيداً؛ المسار الفعلي هو IdrisiLm.
  @override
  String generate(String prompt, {int maxNewTokens = 24}) {
    if (maxNewTokens < 0 || maxNewTokens > 128) throw ArgumentError('maxNewTokens must be 0..128.');
    final context = tokenizer.encode(prompt);
    if (context.isEmpty || maxNewTokens == 0 || tokenizer.vocabSize <= 4) return prompt;
    final ids = List<int>.of(context);
    for (var step = 0; step < maxNewTokens; step++) {
      final logits = logitsFor(ids);
      var best = 4;
      for (var i = 5; i < logits.length; i++) { if (logits[i] > logits[best]) best = i; }
      if (best == 3 || best == 0 || best == 2) break;
      ids.add(best);
    }
    final generated = tokenizer.decode(ids);
    return generated;
  }

  /// Trains the output projection on one next-token example. Embeddings and
  /// attention remain initialized/frozen in this first mobile baseline.
  double trainNextToken(List<int> contextIds, int targetTokenId, {double learningRate = 0.01}) {
    if (contextIds.isEmpty || targetTokenId < 0 || targetTokenId >= tokenizer.vocabSize) throw ArgumentError('Invalid training context or target token.');
    final attended = attention.call(embeddings.encode(contextIds));
    final pooled = List<double>.generate(embeddings.dimension, (d) =>
      attended.fold<double>(0, (sum, row) => sum + row[d]) / attended.length);
    final network = architecture;
    final loss = network == null
        ? projection.trainSoftmax(pooled, targetTokenId, learningRate: learningRate)
        : network.trainSample(pooled,
            List<double>.generate(tokenizer.vocabSize, (i) => i == targetTokenId ? 1.0 : 0.0),
            learningRate: learningRate);
    trainingSteps++;
    return loss;
  }

  Map<String, Object?> exportState() => {
    'tokenizerVocabulary': tokenizer.vocabulary,
    'tokenizerLowercaseLatin': tokenizer.lowercaseLatin,
    'embedding': embeddings.exportWeights(),
    'projection': projection.exportState(),
    'architecture': architecture?.exportState(),
    'trainingSteps': trainingSteps,
  };

  void importState(Map<String, Object?> state) {
    final vocabulary = state['tokenizerVocabulary'];
    if (vocabulary is! List || vocabulary.length != tokenizer.vocabSize ||
        !vocabulary.asMap().entries.every((e) => e.value == tokenizer.vocabulary[e.key])) {
      throw ArgumentError('Checkpoint tokenizer vocabulary mismatch.');
    }
    if (state['tokenizerLowercaseLatin'] != tokenizer.lowercaseLatin) {
      throw ArgumentError('Checkpoint tokenizer normalization mismatch.');
    }
    final rawEmbedding = state['embedding'];
    if (rawEmbedding is! List || rawEmbedding.any((r) => r is! List)) {
      throw ArgumentError('Checkpoint embeddings are invalid.');
    }
    embeddings.importWeights(rawEmbedding.map((r) => (r as List).map((v) {
      if (v is! num) throw ArgumentError('Embedding weight is not numeric.');
      return v.toDouble();
    }).toList()).toList());
    final rawArchitecture = state['architecture'];
    if (architecture != null) {
      if (rawArchitecture is! Map) throw ArgumentError('Checkpoint architecture is missing.');
      architecture!.importState(Map<String, Object?>.from(rawArchitecture));
    } else {
      final rawProjection = state['projection'];
      if (rawProjection is! Map) throw ArgumentError('Checkpoint projection is invalid.');
      projection.importState(Map<String, Object?>.from(rawProjection));
    }
    final steps = state['trainingSteps'];
    if (steps is! int || steps < 0) throw ArgumentError('Checkpoint training step count is invalid.');
    trainingSteps = steps;
  }
}
