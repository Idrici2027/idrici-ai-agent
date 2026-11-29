import 'model_evaluator.dart';

class CapabilityScore {
  const CapabilityScore({required this.name, required this.baseline, required this.candidate, required this.evidenceRef});
  final String name;
  final double baseline;
  final double candidate;
  final String evidenceRef;
}

class ModelImprovementSuggestion {
  const ModelImprovementSuggestion({required this.title, required this.reason,
    required this.evidenceRefs, required this.expectedBenefit, required this.priority});
  final String title;
  final String reason;
  final List<String> evidenceRefs;
  final String expectedBenefit;
  final String priority;
}

/// C50: converts measured gaps into reviewable proposals; never edits weights.
class ModelImprovementAdvisor {
  const ModelImprovementAdvisor();

  List<ModelImprovementSuggestion> analyze({required ModelEvaluation baseline,
      required ModelEvaluation candidate, List<CapabilityScore> capabilities = const [],
      required String evaluationEvidenceRef}) {
    final out = <ModelImprovementSuggestion>[];
    if (candidate.meanLoss >= baseline.meanLoss) {
      out.add(ModelImprovementSuggestion(title: 'Improve held-out prediction loss',
        reason: 'Candidate loss ${candidate.meanLoss} did not improve on baseline ${baseline.meanLoss}.',
        evidenceRefs: [evaluationEvidenceRef], expectedBenefit: 'Lower held-out negative log-likelihood.', priority: 'high'));
    }
    if (candidate.top1Accuracy < baseline.top1Accuracy) {
      out.add(ModelImprovementSuggestion(title: 'Investigate top-1 regression',
        reason: 'Top-1 accuracy fell from ${baseline.top1Accuracy} to ${candidate.top1Accuracy}.',
        evidenceRefs: [evaluationEvidenceRef], expectedBenefit: 'Preserve or improve next-token accuracy.', priority: 'high'));
    }
    for (final score in capabilities) {
      if (!score.baseline.isFinite || !score.candidate.isFinite) continue;
      if (score.candidate < score.baseline) {
        out.add(ModelImprovementSuggestion(title: 'Restore ${score.name}',
          reason: '${score.name} regressed from ${score.baseline} to ${score.candidate}.',
          evidenceRefs: [score.evidenceRef], expectedBenefit: 'Avoid sacrificing a previously measured capability.', priority: 'high'));
      }
    }
    if (out.isEmpty) {
      out.add(ModelImprovementSuggestion(title: 'Collect broader evaluation evidence',
        reason: 'No regression was measured on the supplied evaluation set; this does not establish general language quality.',
        evidenceRefs: [evaluationEvidenceRef], expectedBenefit: 'Increase confidence using representative held-out tasks.', priority: 'low'));
    }
    return List.unmodifiable(out);
  }
}
