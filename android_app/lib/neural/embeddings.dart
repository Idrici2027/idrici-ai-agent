import 'dart:math' as math;
import 'dart:typed_data';

/// C30: trainable token embedding table, initialized locally from a seed.
class TokenEmbeddings {
  TokenEmbeddings({required this.vocabularySize, required this.dimension, int seed = 31})
      : _table = _initialize(vocabularySize, dimension, seed) {
    if (vocabularySize < 4 || dimension < 1) {
      throw ArgumentError('Embedding dimensions must be positive and vocabulary must include special tokens.');
    }
  }

  final int vocabularySize;
  final int dimension;
  final List<Float64List> _table;

  static List<Float64List> _initialize(int vocab, int dim, int seed) {
    if (vocab < 4 || dim < 1) throw ArgumentError('Invalid embedding dimensions.');
    var state = seed & 0x7fffffff;
    double random() { state = (1103515245 * state + 12345) & 0x7fffffff; return state / 0x7fffffff; }
    final scale = math.sqrt(3.0 / dim);
    return List.generate(vocab, (_) => Float64List.fromList(
      List.generate(dim, (_) => (random() * 2 - 1) * scale)));
  }

  List<double> lookup(int tokenId) {
    if (tokenId < 0 || tokenId >= vocabularySize) throw RangeError.index(tokenId, _table, 'tokenId');
    return List.unmodifiable(_table[tokenId]);
  }

  List<List<double>> encode(List<int> tokenIds) =>
      List.unmodifiable(tokenIds.map(lookup));

  /// Small SGD update for a single token's embedding vector.
  void update(int tokenId, List<double> gradient, {double learningRate = 0.01}) {
    if (tokenId < 0 || tokenId >= vocabularySize || gradient.length != dimension ||
        gradient.any((v) => !v.isFinite) || !learningRate.isFinite || learningRate <= 0) {
      throw ArgumentError('Invalid embedding update.');
    }
    for (var i = 0; i < dimension; i++) {
      _table[tokenId][i] -= learningRate * gradient[i];
    }
  }

  List<List<double>> exportWeights() =>
      List.unmodifiable(_table.map((row) => List<double>.unmodifiable(row)));

  void importWeights(List<List<double>> weights) {
    if (weights.length != vocabularySize ||
        weights.any((r) => r.length != dimension || r.any((v) => !v.isFinite))) {
      throw ArgumentError('Embedding checkpoint shape or values are invalid.');
    }
    for (var i = 0; i < vocabularySize; i++) {
      for (var j = 0; j < dimension; j++) { _table[i][j] = weights[i][j]; }
    }
  }
}
