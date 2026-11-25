import 'dart:math' as math;
import '../neural/text_generator.dart';
import 'training_data.dart';

class ModelEvaluation {
  const ModelEvaluation({required this.samples, required this.meanLoss, required this.top1Accuracy});
  final int samples;
  final double meanLoss;
  final double top1Accuracy;

  /// Conservative gate: loss must improve and top-1 accuracy must not regress.
  bool acceptsComparedWith(ModelEvaluation baseline) =>
      samples > 0 && meanLoss < baseline.meanLoss && top1Accuracy >= baseline.top1Accuracy;
}

/// C37: evaluates held-out next-token samples without modifying model weights.
class ModelEvaluator {
  const ModelEvaluator();
  ModelEvaluation evaluate(TextGenerator model, List<TrainingExample> examples) {
    if (examples.isEmpty) throw ArgumentError('Evaluation examples are empty.');
    var loss = 0.0, correct = 0;
    for (final e in examples) {
      final logits = model.logitsFor(e.contextIds);
      if (e.targetTokenId < 0 || e.targetTokenId >= logits.length) throw ArgumentError('Target token is outside vocabulary.');
      final maxLogit = logits.reduce((a, b) => a > b ? a : b);
      final exps = logits.map((v) => math.exp(v - maxLogit)).toList();
      final total = exps.fold<double>(0, (a, b) => a + b);
      final probability = exps[e.targetTokenId] / total;
      loss += -math.log(probability.clamp(1e-15, 1.0));
      var best = 0;
      for (var i = 1; i < logits.length; i++) { if (logits[i] > logits[best]) best = i; }
      if (best == e.targetTokenId) correct++;
    }
    return ModelEvaluation(samples: examples.length, meanLoss: loss / examples.length,
        top1Accuracy: correct / examples.length);
  }
}
