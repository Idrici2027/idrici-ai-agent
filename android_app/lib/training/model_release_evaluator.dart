import 'dart:convert';

import 'package:crypto/crypto.dart';
import '../neural/text_generator.dart';
import 'model_evaluator.dart';
import 'training_data.dart';

class ModelReleaseEvaluation {
  const ModelReleaseEvaluation({required this.baseline, required this.candidate,
    required this.capabilityRegressions, required this.accepted, required this.evidenceId,
    required this.baselineFingerprint, required this.candidateFingerprint,
    required this.evaluationSetFingerprint});
  final ModelEvaluation baseline;
  final ModelEvaluation candidate;
  final List<String> capabilityRegressions;
  final bool accepted;
  final String evidenceId;
  final String baselineFingerprint;
  final String candidateFingerprint;
  final String evaluationSetFingerprint;
}

/// C52: both versions are evaluated on the exact same held-out examples.
/// Promotion is deliberately outside this evaluator.
class ModelReleaseEvaluator {
  const ModelReleaseEvaluator({this.evaluator = const ModelEvaluator()});
  final ModelEvaluator evaluator;

  static String fingerprint(TextGenerator model) =>
      sha256.convert(utf8.encode(jsonEncode(model.exportState()))).toString();

  static String fingerprintExamples(List<TrainingExample> examples) =>
      sha256.convert(utf8.encode(jsonEncode([
        for (final e in examples) {'context': e.contextIds, 'target': e.targetTokenId}
      ]))).toString();

  ModelReleaseEvaluation compare({required TextGenerator stable,
      required TextGenerator candidate, required List<TrainingExample> fixedEvaluationSet,
      required String evidenceId, Map<String, double> stableCapabilities = const {},
      Map<String, double> candidateCapabilities = const {}}) {
    if (evidenceId.trim().isEmpty) throw ArgumentError('Evaluation evidence ID is required.');
    if (identical(stable, candidate)) throw ArgumentError('Stable and candidate models must be separate instances.');
    if (fixedEvaluationSet.isEmpty) throw ArgumentError('Fixed evaluation set must not be empty.');
    final beforeFingerprint = fingerprint(stable);
    final candidateFingerprint = fingerprint(candidate);
    final datasetFingerprint = fingerprintExamples(fixedEvaluationSet);
    final before = evaluator.evaluate(stable, fixedEvaluationSet);
    final after = evaluator.evaluate(candidate, fixedEvaluationSet);
    final regressions = <String>[];
    for (final entry in stableCapabilities.entries) {
      final next = candidateCapabilities[entry.key];
      if (next == null || !next.isFinite || next < entry.value) regressions.add(entry.key);
    }
    final accepted = after.acceptsComparedWith(before) && regressions.isEmpty;
    return ModelReleaseEvaluation(baseline: before, candidate: after,
      capabilityRegressions: List.unmodifiable(regressions), accepted: accepted,
      evidenceId: evidenceId, baselineFingerprint: beforeFingerprint,
      candidateFingerprint: candidateFingerprint, evaluationSetFingerprint: datasetFingerprint);
  }
}
