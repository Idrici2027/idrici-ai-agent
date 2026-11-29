import 'dart:math' as math;

/// C32: single-head scaled dot-product self-attention over short token sequences.
/// This compact baseline is intentionally small; it is not a pretrained transformer.
class SelfAttention {
  const SelfAttention();
  List<List<double>> call(List<List<double>> sequence) {
    if (sequence.isEmpty) return const [];
    final dim = sequence.first.length;
    if (dim < 1 || sequence.any((v) => v.length != dim || v.any((x) => !x.isFinite))) {
      throw ArgumentError('Attention expects a non-empty rectangular finite matrix.');
    }
    final scale = 1 / math.sqrt(dim);
    final output = <List<double>>[];
    for (var i = 0; i < sequence.length; i++) {
      final scores = <double>[];
      for (var j = 0; j < sequence.length; j++) {
        var dot = 0.0;
        for (var k = 0; k < dim; k++) { dot += sequence[i][k] * sequence[j][k]; }
        scores.add(dot * scale);
      }
      final maxScore = scores.reduce((a, b) => a > b ? a : b);
      final exps = scores.map((s) => math.exp(s - maxScore)).toList();
      final total = exps.fold<double>(0, (a, b) => a + b);
      output.add(List.generate(dim, (k) {
        var sum = 0.0;
        for (var j = 0; j < sequence.length; j++) { sum += (exps[j] / total) * sequence[j][k]; }
        return sum;
      }));
    }
    return List.unmodifiable(output.map(List<double>.unmodifiable));
  }
}
