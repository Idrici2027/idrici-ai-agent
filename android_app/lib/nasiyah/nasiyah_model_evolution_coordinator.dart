import 'dart:io';

import '../neural/text_generator.dart';
import '../training/model_improvement_advisor.dart';
import '../training/model_release_evaluator.dart';
import '../training/model_rollback_manager.dart';
import '../training/training_cycle_manager.dart';
import '../training/training_data.dart';
import '../neural/tokenizer.dart';
import '../training/model_evaluator.dart';
import 'nasiyah_capability_gap_detector.dart';
import 'nasiyah_method_suggester.dart';
import 'nasiyah_self_evolution_core.dart';

/// C49-C53: explicit orchestration surface for observe -> suggest -> prepare ->
/// train candidate -> evaluate -> user-approved promotion/rollback.
/// No method here modifies the stable model without an explicit approval.
class NasiyahModelEvolutionCoordinator {
  const NasiyahModelEvolutionCoordinator({required this.core,
    this.advisor = const ModelImprovementAdvisor(),
    this.training = const TrainingCycleManager(),
    this.releaseEvaluator = const ModelReleaseEvaluator(),
    this.rollback = const ModelRollbackManager()});
  final NasiyahSelfEvolutionCore core;
  final ModelImprovementAdvisor advisor;
  final TrainingCycleManager training;
  final ModelReleaseEvaluator releaseEvaluator;
  final ModelRollbackManager rollback;

  void recordEvaluation(String id, ModelEvaluation evaluation, String evidenceRef) =>
      core.observeEvaluation(id, evaluation, evidenceRef);

  void recordGap({required String id, required EvolutionSignalType type,
      required String summary, required String evidenceRef,
      double? baseline, double? observed}) => core.observe(EvolutionObservation(
        id: id, type: type, summary: summary, evidenceRef: evidenceRef,
        baseline: baseline, observed: observed));

  /// C57: discovered C20 gaps (+ C21 suggestions) enter the same queue; gaps a
  /// later full analysis no longer lists are closed with that analysis as evidence.
  GapSyncResult recordGapReport(CapabilityGapReport report,
      {MethodSuggestionReport? methods, required String evidenceRef}) =>
      core.observeGapReport(report, methods: methods, evidenceRef: evidenceRef);

  List<EvolutionResolution> closedGaps() => core.resolutions;

  List<EvolutionProposal> pendingProposals() => core.propose();

  PreparedTrainingCycle prepareCycle({required Iterable<String> documents,
      required MultilingualTokenizer tokenizer, required bool dataConsent}) =>
      training.prepare(documents: documents, tokenizer: tokenizer, dataConsent: dataConsent);

  TrainingCycleResult train({required PreparedTrainingCycle cycle,
      required TextGenerator stable, required TextGenerator candidate,
      required bool userApproved}) =>
      training.trainCandidate(cycle: cycle, stableModel: stable,
        candidateModel: candidate, userApproved: userApproved);

  ModelReleaseEvaluation evaluate({required TextGenerator stable,
      required TextGenerator candidate, required List<TrainingExample> fixedSet,
      required String evidenceId, Map<String, double> stableCapabilities = const {},
      Map<String, double> candidateCapabilities = const {}}) =>
      releaseEvaluator.compare(stable: stable, candidate: candidate,
        fixedEvaluationSet: fixedSet, evidenceId: evidenceId,
        stableCapabilities: stableCapabilities, candidateCapabilities: candidateCapabilities);

  List<ModelImprovementSuggestion> suggest({required ModelEvaluation baseline,
      required ModelEvaluation candidate, required String evidenceId,
      List<CapabilityScore> capabilities = const []}) =>
      advisor.analyze(baseline: baseline, candidate: candidate,
        evaluationEvidenceRef: evidenceId, capabilities: capabilities);

  Future<void> saveCandidate({required Directory directory,
      required TextGenerator candidate}) => rollback.saveCandidate(directory, candidate);

  Future<void> promote({required Directory directory, required TextGenerator stable, required TextGenerator candidate,
      required ModelReleaseEvaluation evaluation, required bool userApproved}) =>
      rollback.promoteCandidate(directory: directory, stableModel: stable, candidate: candidate,
        evaluation: evaluation, userApproved: userApproved);

  Future<void> rollbackStable({required Directory directory, required TextGenerator target,
      required bool userApproved}) =>
      rollback.rollback(directory: directory, target: target, userApproved: userApproved);
}
