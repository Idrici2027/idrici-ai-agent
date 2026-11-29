import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/conversation_retrieval.dart';
import 'package:idrici_ai/brain/experience_learning.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/methods/method_selector.dart';
import 'package:idrici_ai/neural/experience_learning_adapter.dart';
import 'package:idrici_ai/neural/skill_method_adapter.dart';
import 'package:idrici_ai/brain/skill_repository.dart';
import 'package:idrici_ai/brain/skills_engine.dart';
import 'package:idrici_ai/neural/vision_adapter.dart';
import 'package:idrici_ai/neural/answer_verifier.dart';
import 'package:idrici_ai/neural/math_logic_adapter.dart';
import 'package:idrici_ai/neural/reasoning_planner.dart';
import 'package:idrici_ai/neural/tokenizer.dart';
import 'package:idrici_ai/neural/embeddings.dart';
import 'package:idrici_ai/neural/neural_layers.dart';
import 'package:idrici_ai/neural/text_generator.dart';
import 'package:idrici_ai/neural/unified_brain.dart';
import 'package:idrici_ai/nasiyah/nasiyah_self_evolution_core.dart';
import 'package:idrici_ai/training/model_evaluator.dart';
import 'package:idrici_ai/training/model_release_evaluator.dart';
import 'package:idrici_ai/training/model_rollback_manager.dart';
import 'package:idrici_ai/training/training_cycle_manager.dart';

TextGenerator _model(MultilingualTokenizer tokenizer, {int seed = 41}) {
  const dimension = 4;
  return TextGenerator(tokenizer: tokenizer,
    embeddings: TokenEmbeddings(vocabularySize: tokenizer.vocabSize, dimension: dimension, seed: seed),
    projection: DenseLayer(inputSize: dimension, outputSize: tokenizer.vocabSize,
      seed: seed + 1, useRelu: false));
}

void main() {
  group('C41-C54 focused integration', () {
    test('C41 reuses existing experience records and requires approval for lesson writes', () {
      final db = BrainDatabase.openInMemory();
      addTearDown(db.close);
      final engine = ExperienceLearningEngine(
        experiences: ExperienceRepository(db), knowledge: KnowledgeRepository(db));
      final adapter = ExperienceLearningAdapter(engine);
      final exp = adapter.record(goal: 'verify archive', steps: const [
        ExperienceStep('check checksum', note: 'checksum matched'),
      ], userApproved: true);
      adapter.complete(experienceId: exp.id, outcome: RunOutcome.success,
          verified: true, userApproved: true);
      expect(() => adapter.extractLessons(exp.id, userApproved: false), throwsStateError);
      expect(adapter.extractLessons(exp.id, userApproved: true), isNotEmpty);
      expect(adapter.retrieve('verify archive'), isNotEmpty);
    });

    test('C42 method selector refuses an undocumented task instead of inventing a method', () {
      final db = BrainDatabase.openInMemory();
      addTearDown(db.close);
      final experienceRepo = ExperienceRepository(db);
      final skills = SkillsEngine(skills: SkillRepository(db), experiences: experienceRepo);
      final adapter = SkillMethodAdapter(skills: skills);
      final selection = adapter.selectMethod(const MethodTask(goal: MethodGoal.other));
      expect(selection.hasSuitableMethod, isFalse);
      expect(adapter.retrieveSkills('unrelated task'), isEmpty);
    });

    test('C45 vision adapter never calls remote analysis without consent', () async {
      var remoteCalls = 0;
      final adapter = VisionAdapter(remoteAnalyzer: (bytes) async { remoteCalls++; return 'image'; });
      final denied = await adapter.analyze(Uint8List.fromList([1, 2, 3]), networkConsent: false);
      expect(denied.available, isFalse);
      expect(remoteCalls, 0);
      final allowed = await adapter.analyze(Uint8List.fromList([1, 2, 3]), networkConsent: true);
      expect(allowed.available, isTrue);
      expect(remoteCalls, 1);
    });

    test('C43 arithmetic and comparison are deterministic', () {
      const math = MathLogicAdapter();
      expect(math.calculate('1 + 2 * (3 - 1)').value, 5);
      expect(math.compare('8 / 2 >= 4'), isTrue);
      expect(() => math.calculate('1 / 0'), throwsFormatException);
    });

    test('C44 planner does not execute tools without approval', () async {
      const planner = ReasoningPlanner();
      final plan = planner.plan('prepare report', userSteps: const [
        PlannedStep(id: 'one', description: 'collect sources', toolId: 'search'),
      ]);
      var calls = 0;
      final tools = <String, ApprovedTool>{'search': (input) async { calls++; return input; }};
      await expectLater(planner.execute(plan, tools, userApproved: false), throwsStateError);
      expect(calls, 0);
      await planner.execute(plan, tools, userApproved: true);
      expect(calls, 1);
    });

    test('C47 verifier distinguishes mismatch and unsupported claims', () {
      const verifier = AnswerVerifier();
      expect(verifier.verifyArithmetic('2 + 2', claimedValue: 4).accepted, isTrue);
      expect(verifier.verifyArithmetic('2 + 2', claimedValue: 5).status, VerificationStatus.rejected);
      expect(verifier.classifyClaim(hasEvidence: false, independentlyChecked: false).status,
          VerificationStatus.uncertain);
    });

    test('C49 evolution records evidence and only proposes', () {
      final core = NasiyahSelfEvolutionCore();
      core.observe(const EvolutionObservation(id: 'task-1', type: EvolutionSignalType.taskFailure,
        summary: 'Tool failed validation', evidenceRef: 'experience:task-1'));
      expect(core.propose(), hasLength(1));
      expect(core.observations, hasLength(1));
    });

    test('C51 preparation requires consent and training approval', () {
      final tokenizer = MultilingualTokenizer();
      tokenizer.buildVocabulary(['a b c d e f g h i j']);
      const manager = TrainingCycleManager();
      expect(() => manager.prepare(documents: ['a b c'], tokenizer: tokenizer, dataConsent: false),
          throwsStateError);
      final cycle = manager.prepare(documents: ['a b c d e f g h i j'], tokenizer: tokenizer, dataConsent: true);
      expect(cycle.training, isNotEmpty);
      expect(cycle.validation, isNotEmpty);
      final stable = _model(tokenizer);
      final candidate = _model(tokenizer, seed: 51);
      expect(() => manager.trainCandidate(cycle: cycle, stableModel: stable,
          candidateModel: candidate, userApproved: false), throwsStateError);
    });

    test('C54 unified flow executes only approved registered tools and verifies output', () async {
      const brain = UnifiedBrain();
      var calls = 0;
      final response = await brain.handle(BrainRequest(
        prompt: 'check archive',
        planSteps: const [PlannedStep(id: 'step-1', description: 'inspect', toolId: 'inspect')],
        executePlan: true,
        userApprovedExecution: true,
        approvedTools: {'inspect': (input) async { calls++; return 'ok'; }},
        expectedToolOutputs: {'step-1': 'ok'},
      ), remoteResponder: (_) async => 'done');
      expect(calls, 1);
      expect(response.toolResults, ['ok']);
      expect(response.toolVerifications.single.status, VerificationStatus.verified);
    });

    test('C48 local context remains private unless the request explicitly shares it', () async {
      const brain = UnifiedBrain();
      final prepared = BrainContextTurn(
        pack: const BrainContextPack.skipped(BrainContextSkip.searchFailed),
        decision: const BrainContextSharingDecision(allowed: true, reason: 'test'),
        wire: const [{'kind': 'memory', 'id': 'private-1', 'text': 'private'}],
      );
      await brain.handle(BrainRequest(prompt: 'hello', useLocalContext: true,
          shareContextWithRemote: false, preparedContext: prepared),
        remoteResponder: (envelope) async {
          expect(envelope.localContextWire, isEmpty);
          return 'ok';
        });
    });

    test('C48 remote responder receives no local context by default', () async {
      const brain = UnifiedBrain();
      var received = false;
      final response = await brain.handle(const BrainRequest(prompt: 'hello'),
        remoteResponder: (envelope) async {
          received = true;
          expect(envelope.localContextWire, isEmpty);
          expect(envelope.skillBriefing, isEmpty);
          expect(envelope.experienceBriefing, isEmpty);
          return 'remote reply';
        });
      expect(received, isTrue);
      expect(response.text, 'remote reply');
      expect(response.remoteUsed, isTrue);
    });

    test('C52/C53 release gate and rollback require explicit approval', () async {
      final tokenizer = MultilingualTokenizer();
      tokenizer.buildVocabulary(['a b c d e f g h i j']);
      final stable = _model(tokenizer);
      final candidate = _model(tokenizer, seed: 51);
      final cycle = const TrainingCycleManager().prepare(
          documents: ['a b c d e f g h i j'], tokenizer: tokenizer, dataConsent: true);
      final evaluation = const ModelReleaseEvaluator().compare(stable: stable,
          candidate: candidate, fixedEvaluationSet: cycle.validation, evidenceId: 'heldout-v1');
      final dir = await Directory.systemTemp.createTemp('idrici-rollback-test-');
      addTearDown(() => dir.delete(recursive: true));
      const rollback = ModelRollbackManager();
      await expectLater(rollback.promoteCandidate(directory: dir, stableModel: stable, candidate: candidate,
          evaluation: evaluation, userApproved: false), throwsStateError);
      final passing = ModelReleaseEvaluation(
        baseline: const ModelEvaluation(samples: 1, meanLoss: 2, top1Accuracy: 0.2),
        candidate: const ModelEvaluation(samples: 1, meanLoss: 1, top1Accuracy: 0.3),
        capabilityRegressions: const [], accepted: true, evidenceId: 'fixed-v1',
        baselineFingerprint: ModelReleaseEvaluator.fingerprint(stable),
        candidateFingerprint: ModelReleaseEvaluator.fingerprint(stable),
        evaluationSetFingerprint: 'fixed-set');
      await rollback.promoteCandidate(directory: dir, stableModel: stable, candidate: stable,
          evaluation: passing, userApproved: true);
      final passingForCandidate = ModelReleaseEvaluation(
        baseline: passing.baseline, candidate: passing.candidate,
        capabilityRegressions: const [], accepted: true, evidenceId: 'fixed-v1-candidate',
        baselineFingerprint: passing.baselineFingerprint,
        candidateFingerprint: ModelReleaseEvaluator.fingerprint(candidate),
        evaluationSetFingerprint: passing.evaluationSetFingerprint);
      await rollback.promoteCandidate(directory: dir, stableModel: stable, candidate: candidate,
          evaluation: passingForCandidate, userApproved: true);
      final restored = _model(tokenizer, seed: 99);
      await rollback.rollback(directory: dir, target: restored, userApproved: true);
      expect(restored.exportState()['embedding'], stable.exportState()['embedding']);
    });
  });
}
