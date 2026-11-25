import '../neural/text_generator.dart';
import '../neural/tokenizer.dart';
import 'model_evaluator.dart';
import 'training_data.dart';
import 'training_engine.dart';

class PreparedTrainingCycle {
  const PreparedTrainingCycle({required this.training, required this.validation,
    required this.documents, required this.dataFingerprint});
  final List<TrainingExample> training;
  final List<TrainingExample> validation;
  final int documents;
  final String dataFingerprint;
}

class TrainingCycleResult {
  const TrainingCycleResult({required this.trainingSteps, required this.before,
    required this.after, required this.acceptedForReview, required this.meanTrainingLoss});
  final int trainingSteps;
  final ModelEvaluation before;
  final ModelEvaluation after;
  /// Candidate may be reviewed, but it is not promoted or made stable here.
  final bool acceptedForReview;
  final double meanTrainingLoss;
}

/// C51: separates consented data preparation from explicitly approved training.
class TrainingCycleManager {
  const TrainingCycleManager({this.data = const TrainingData(),
    this.engine = const TrainingEngine(), this.evaluator = const ModelEvaluator()});
  final TrainingData data;
  final TrainingEngine engine;
  final ModelEvaluator evaluator;

  PreparedTrainingCycle prepare({required Iterable<String> documents,
      required MultilingualTokenizer tokenizer, required bool dataConsent,
      int contextLength = 8}) {
    if (!dataConsent) throw StateError('Explicit consent is required to use this corpus for training.');
    final clean = data.clean(documents);
    if (clean.isEmpty) throw ArgumentError('No usable training documents.');
    final examples = data.buildExamples(clean, tokenizer, contextLength: contextLength);
    if (examples.length < 2) throw ArgumentError('At least two next-token examples are required.');
    final train = <TrainingExample>[];
    final validation = <TrainingExample>[];
    for (var i = 0; i < examples.length; i++) {
      // Deterministic 80/20 split; the held-out examples never enter training.
      if ((i + 1) % 5 == 0) validation.add(examples[i]); else train.add(examples[i]);
    }
    if (validation.isEmpty) validation.add(train.removeLast());
    if (train.isEmpty) throw ArgumentError('Training split is empty.');
    final fingerprint = _fingerprint(clean.join('\n'));
    return PreparedTrainingCycle(training: List.unmodifiable(train),
      validation: List.unmodifiable(validation), documents: clean.length,
      dataFingerprint: fingerprint);
  }

  TrainingCycleResult trainCandidate({required PreparedTrainingCycle cycle,
      required TextGenerator stableModel, required TextGenerator candidateModel,
      required bool userApproved, double learningRate = 0.01, int maxSteps = 1000}) {
    if (!userApproved) throw StateError('Training cannot start without explicit user approval.');
    if (identical(stableModel, candidateModel)) {
      throw ArgumentError('Stable and candidate models must be separate instances.');
    }
    final before = evaluator.evaluate(stableModel, cycle.validation);
    final originalCandidate = candidateModel.exportState();
    try {
      final summary = engine.train(candidateModel, cycle.training,
          learningRate: learningRate, maxSteps: maxSteps);
      final after = evaluator.evaluate(candidateModel, cycle.validation);
      return TrainingCycleResult(trainingSteps: summary.steps, before: before,
        after: after, acceptedForReview: after.acceptsComparedWith(before),
        meanTrainingLoss: summary.meanLoss);
    } on Object {
      candidateModel.importState(originalCandidate);
      rethrow;
    }
  }

  String _fingerprint(String text) {
    // Lightweight deterministic fingerprint for dataset identity, not security.
    var hash = 0x811c9dc5;
    for (final byte in text.codeUnits) { hash = ((hash ^ byte) * 0x01000193) & 0xffffffff; }
    return hash.toRadixString(16).padLeft(8, '0');
  }
}
