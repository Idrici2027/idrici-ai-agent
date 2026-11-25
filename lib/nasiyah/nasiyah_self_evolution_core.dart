import '../training/model_evaluator.dart';

/// C49: observation/proposal core for Idrici Self-Evolution.
/// It has no file, Git, network, or model-weight write capability.
enum EvolutionSignalType { evaluation, taskFailure, latency, missingCapability, regression }

class EvolutionObservation {
  const EvolutionObservation({required this.id, required this.type,
    required this.summary, required this.evidenceRef, this.baseline, this.observed});
  final String id;
  final EvolutionSignalType type;
  final String summary;
  final String evidenceRef;
  final double? baseline;
  final double? observed;
}

class EvolutionProposal {
  const EvolutionProposal({required this.id, required this.title,
    required this.reason, required this.evidenceRefs, required this.expectedBenefit,
    this.requiresTraining = false});
  final String id;
  final String title;
  final String reason;
  final List<String> evidenceRefs;
  final String expectedBenefit;
  final bool requiresTraining;
}

class NasiyahSelfEvolutionCore {
  NasiyahSelfEvolutionCore({this.maxObservations = 200}) {
    if (maxObservations < 1 || maxObservations > 2000) throw ArgumentError('maxObservations must be 1..2000.');
  }
  final int maxObservations;
  final List<EvolutionObservation> _observations = [];
  List<EvolutionObservation> get observations => List.unmodifiable(_observations);

  void observe(EvolutionObservation observation) {
    if (observation.id.trim().isEmpty || observation.summary.trim().isEmpty || observation.evidenceRef.trim().isEmpty) {
      throw ArgumentError('Evolution observations require an ID, summary, and evidence reference.');
    }
    _observations.removeWhere((o) => o.id == observation.id);
    _observations.add(observation);
    if (_observations.length > maxObservations) _observations.removeAt(0);
  }

  void observeEvaluation(String id, ModelEvaluation evaluation, String evidenceRef) {
    observe(EvolutionObservation(id: id, type: EvolutionSignalType.evaluation,
      summary: 'Held-out evaluation: loss=${evaluation.meanLoss}, top1=${evaluation.top1Accuracy}, samples=${evaluation.samples}.',
      evidenceRef: evidenceRef, observed: evaluation.meanLoss));
  }

  List<EvolutionProposal> propose() {
    final out = <EvolutionProposal>[];
    for (final item in _observations) {
      final regression = item.type == EvolutionSignalType.regression ||
          (item.baseline != null && item.observed != null && item.observed! > item.baseline!);
      if (regression) {
        out.add(EvolutionProposal(id: 'proposal:${item.id}',
          title: 'Investigate regression: ${item.id}',
          reason: item.summary, evidenceRefs: [item.evidenceRef],
          expectedBenefit: 'Restore or preserve the prior capability before promotion.'));
      } else if (item.type == EvolutionSignalType.taskFailure || item.type == EvolutionSignalType.missingCapability) {
        out.add(EvolutionProposal(id: 'proposal:${item.id}',
          title: 'Review capability gap: ${item.id}', reason: item.summary,
          evidenceRefs: [item.evidenceRef],
          expectedBenefit: 'Address the recorded gap after a reproducible evaluation.'));
      }
    }
    return List.unmodifiable(out);
  }
}
