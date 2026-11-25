import '../neural/text_generator.dart';
import 'training_data.dart';

class TrainingSummary {
  const TrainingSummary({required this.steps, required this.meanLoss});
  final int steps;
  final double meanLoss;
}

/// C35: small supervised output-projection trainer; caller controls when/where
/// it runs. No background service, network upload, or large-model training.
class TrainingEngine {
  const TrainingEngine();
  TrainingSummary train(TextGenerator model, List<TrainingExample> examples,
      {double learningRate = 0.01, int maxSteps = 1000}) {
    if (!learningRate.isFinite || learningRate <= 0 || maxSteps < 1) {
      throw ArgumentError('Invalid training limits.');
    }
    if (examples.isEmpty) throw ArgumentError('Training examples are empty.');
    final count = examples.length < maxSteps ? examples.length : maxSteps;
    var loss = 0.0;
    for (var i = 0; i < count; i++) {
      final e = examples[i];
      loss += model.trainNextToken(e.contextIds, e.targetTokenId, learningRate: learningRate);
    }
    return TrainingSummary(steps: count, meanLoss: loss / count);
  }
}
