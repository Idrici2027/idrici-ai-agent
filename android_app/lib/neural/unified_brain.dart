import 'dart:typed_data';

import '../brain/conversation_retrieval.dart';
import '../brain/experience_learning.dart';
import '../brain/brain_experience.dart';
import '../brain/brain_knowledge.dart';
import '../methods/method_selector.dart';
import '../nasiyah/nasiyah_self_evolution_core.dart';
import '../voice_service.dart';
import 'answer_verifier.dart';
import 'brain_context_adapter.dart';
import 'experience_learning_adapter.dart';
import 'knowledge_adapter.dart';
import 'language_runtime.dart';
import 'math_logic_adapter.dart';
import 'reasoning_planner.dart';
import 'skill_method_adapter.dart';
import 'vision_adapter.dart';
import 'voice_adapter.dart';

class BrainRequest {
  const BrainRequest({required this.prompt, this.useLocalContext = false,
    this.shareContextWithRemote = false, this.useKnowledge = false,
    this.methodTask, this.planSteps, this.arithmeticExpression,
    this.claimedArithmeticValue, this.imageBytes, this.networkConsent = false,
    this.speakResponse = false, this.voiceLanguage, this.preparedContext,
    this.conversationId, this.recentTexts = const [], this.executePlan = false,
    this.userApprovedExecution = false, this.approvedTools = const {},
    this.toolInputs = const {}, this.expectedToolOutputs = const {}});
  final String prompt;
  /// Explicit per-request permission to read local Brain context.
  final bool useLocalContext;
  /// Extra opt-in; the existing BrainContextSharingPolicy remains authoritative.
  final bool shareContextWithRemote;
  final bool useKnowledge;
  final MethodTask? methodTask;
  final List<PlannedStep>? planSteps;
  final String? arithmeticExpression;
  final double? claimedArithmeticValue;
  final Uint8List? imageBytes;
  final bool networkConsent;
  final bool speakResponse;
  final VoiceLanguage? voiceLanguage;
  /// A context turn already prepared by the app's privacy-gated retrieval path.
  final BrainContextTurn? preparedContext;
  final String? conversationId;
  final List<String> recentTexts;
  final bool executePlan;
  final bool userApprovedExecution;
  final Map<String, ApprovedTool> approvedTools;
  final Map<String, String> toolInputs;
  final Map<String, Object?> expectedToolOutputs;
}

class BrainRequestEnvelope {
  const BrainRequestEnvelope({required this.prompt, required this.localContextWire,
    required this.skillBriefing, required this.experienceBriefing,
    required this.methodSelection, required this.plan, required this.mathResult,
    required this.visionResult});
  final String prompt;
  /// Only entries already approved by ConversationBrainContext's policy.
  final List<Map<String, Object?>> localContextWire;
  final String skillBriefing;
  final String experienceBriefing;
  final MethodSelection? methodSelection;
  final ReasoningPlan plan;
  final MathResult? mathResult;
  final VisionResult? visionResult;
}

typedef BrainResponder = Future<String> Function(BrainRequestEnvelope envelope);

class BrainResponse {
  const BrainResponse({required this.text, required this.verification,
    required this.envelope, this.toolResults = const [], this.toolVerifications = const [], this.remoteUsed = false});
  final String text;
  final VerificationResult verification;
  final BrainRequestEnvelope envelope;
  final List<Object?> toolResults;
  final List<VerificationResult> toolVerifications;
  final bool remoteUsed;
}

/// C48/C54: composition root for Idrici capabilities. Dependencies are
/// injected from existing project components; no parallel DB, network client,
/// document store, or executable plugin registry is created.
class UnifiedBrain {
  const UnifiedBrain({this.localRuntime, this.brainContext, this.conversationContext,
    this.knowledge, this.experiences, this.skillsMethods,
    this.planner = const ReasoningPlanner(), this.verifier = const AnswerVerifier(),
    this.math = const MathLogicAdapter(), this.vision, this.voice, this.evolutionCore});

  final LanguageRuntime? localRuntime;
  final BrainContextAdapter? brainContext;
  final ConversationBrainContext? conversationContext;
  final KnowledgeAdapter? knowledge;
  final ExperienceLearningAdapter? experiences;
  final SkillMethodAdapter? skillsMethods;
  final ReasoningPlanner planner;
  final AnswerVerifier verifier;
  final MathLogicAdapter math;
  final VisionAdapter? vision;
  final VoiceAdapter? voice;
  final NasiyahSelfEvolutionCore? evolutionCore;

  Future<BrainResponse> handle(BrainRequest request, {BrainResponder? remoteResponder}) async {
    final prompt = request.prompt.trim();
    if (prompt.isEmpty) throw ArgumentError('Prompt cannot be empty.');

    final context = <String>[];
    final approvedWire = <Map<String, Object?>>[];
    final prepared = request.preparedContext;
    if (prepared != null && request.useLocalContext) {
      context.addAll(prepared.pack.items.map((item) => item.text));
      if (request.shareContextWithRemote) approvedWire.addAll(prepared.wire);
    } else if (request.useLocalContext) {
      final conversation = conversationContext;
      if (conversation != null) {
        final id = request.conversationId;
        if (id == null || id.trim().isEmpty) throw ArgumentError('conversationId is required for local conversation retrieval.');
        final turn = await conversation.prepare(conversationId: id, message: prompt, recentTexts: request.recentTexts);
        context.addAll(turn.pack.items.map((item) => item.text));
        if (request.shareContextWithRemote) approvedWire.addAll(turn.wire);
      } else {
        final adapter = brainContext;
        if (adapter == null) throw StateError('No local Brain context adapter is configured.');
        final snapshot = await adapter.collect(consent: true, brainEnabled: true);
        context.addAll(snapshot.textEntries);
      }
    }
    if (request.useKnowledge) {
      final adapter = knowledge;
      if (adapter == null) throw StateError('Knowledge adapter is not configured.');
      final snapshot = await adapter.collect(consent: true, query: prompt, limit: 8);
      context.addAll(snapshot.textEntries);
    }

    // Experience and skill retrieval are also local reads and are gated by the
    // same per-request opt-in. They are never sent as raw remote briefings.
    final experienceBriefing = request.useLocalContext && experiences != null
        ? experiences!.briefing(prompt, limit: 3) : '';
    final skillBriefing = request.useLocalContext && skillsMethods != null
        ? skillsMethods!.skillBriefing(prompt, limit: 3) : '';
    final selection = request.useLocalContext && request.methodTask != null && skillsMethods != null
        ? skillsMethods!.selectMethod(request.methodTask!) : null;
    final plan = planner.plan(prompt, userSteps: request.planSteps);
    final toolResults = request.executePlan
        ? await planner.execute(plan, request.approvedTools,
            userApproved: request.userApprovedExecution, inputs: request.toolInputs)
        : const <Object?>[];
    final toolVerifications = <VerificationResult>[];
    if (request.executePlan) {
      for (var i = 0; i < plan.steps.length; i++) {
        final step = plan.steps[i];
        if (step.toolId == null) continue;
        toolVerifications.add(verifier.verifyTool(ToolEvidence(
          toolId: step.toolId!, success: true,
          expected: request.expectedToolOutputs[step.id], actual: toolResults[i],
        )));
      }
    }

    MathResult? mathResult;
    if (request.arithmeticExpression != null) mathResult = math.calculate(request.arithmeticExpression!);

    VisionResult? visionResult;
    final image = request.imageBytes;
    if (image != null) {
      final adapter = vision;
      visionResult = adapter == null
          ? const VisionResult(available: false, source: 'vision_adapter_not_configured')
          : await adapter.analyze(image, networkConsent: request.networkConsent);
    }

    final remote = remoteResponder;
    final remoteEnvelope = BrainRequestEnvelope(
      prompt: prompt,
      localContextWire: List.unmodifiable(approvedWire),
      skillBriefing: '',
      experienceBriefing: '',
      methodSelection: null,
      plan: plan,
      mathResult: mathResult,
      // A local vision result is not sent to the provider implicitly.
      visionResult: null,
    );
    final localEnvelope = BrainRequestEnvelope(
      prompt: prompt, localContextWire: const [], skillBriefing: skillBriefing,
      experienceBriefing: experienceBriefing, methodSelection: selection,
      plan: plan, mathResult: mathResult, visionResult: visionResult);

    final String answer;
    final bool remoteUsed;
    if (remote != null) {
      // Existing caller-selected provider (Groq/Render through ChatApi) remains
      // the response path. Only privacy-gate-approved wire items are exposed.
      answer = await remote(remoteEnvelope);
      remoteUsed = true;
    } else {
      final runtime = localRuntime;
      if (runtime == null) throw StateError('No local runtime or remote responder is configured.');
      final localPrompt = [prompt, ...context,
        if (experienceBriefing.isNotEmpty) experienceBriefing,
        if (skillBriefing.isNotEmpty) skillBriefing,
        if (mathResult != null) 'Calculated result: ${mathResult.value}',
        if (visionResult?.available == true) 'Image analysis: ${visionResult!.description}'].join('\n');
      answer = await runtime.generator.generate(localPrompt, maxNewTokens: 48);
      remoteUsed = false;
    }

    final verification = request.arithmeticExpression != null && request.claimedArithmeticValue != null
        ? verifier.verifyArithmetic(request.arithmeticExpression!, claimedValue: request.claimedArithmeticValue!)
        : verifier.classifyClaim(hasEvidence: context.isNotEmpty || experienceBriefing.isNotEmpty,
            independentlyChecked: false,
            note: 'Generated language is not independently verified; tool and evidence checks remain separate.');

    // C49: observe unverified/rejected turns as capability signals only. The
    // observation contains no prompt, answer, memory, or user content and is
    // held in the in-memory evolution queue until separately reviewed.
    final evolution = evolutionCore;
    if (evolution != null && !verification.accepted) {
      final id = 'turn-${DateTime.now().microsecondsSinceEpoch}';
      evolution.observe(EvolutionObservation(id: id,
        type: verification.status == VerificationStatus.rejected
            ? EvolutionSignalType.regression : EvolutionSignalType.missingCapability,
        summary: 'Response verification status: ${verification.status.name}.',
        evidenceRef: 'verification:$id'));
    }

    if (request.speakResponse && request.voiceLanguage != null && voice != null) {
      await voice!.speak(answer, request.voiceLanguage!);
    }
    return BrainResponse(text: answer, verification: verification,
      envelope: remoteUsed ? remoteEnvelope : localEnvelope,
      toolResults: List.unmodifiable(toolResults),
      toolVerifications: List.unmodifiable(toolVerifications), remoteUsed: remoteUsed);
  }

  /// Start an experience record only when the caller has explicit approval.
  BrainExperience recordExperience({required String goal,
      required List<ExperienceStep> steps, required bool userApproved,
      String? sourceRef}) {
    final adapter = experiences;
    if (adapter == null) throw StateError('Experience learning adapter is not configured.');
    return adapter.record(goal: goal, steps: steps, sourceRef: sourceRef,
      userApproved: userApproved);
  }

  List<BrainKnowledge> extractExperienceLessons(String experienceId, {
      List<String> lessons = const [], required bool userApproved}) {
    final adapter = experiences;
    if (adapter == null) throw StateError('Experience learning adapter is not configured.');
    return adapter.extractLessons(experienceId, lessons: lessons,
      userApproved: userApproved);
  }

  /// Persisting an outcome is separate from response generation and requires approval.
  BrainExperience completeExperience({required String experienceId,
      required RunOutcome outcome, required bool userApproved,
      String summary = '', List<String> worked = const [], List<String> failed = const [],
      bool verified = false}) {
    final adapter = experiences;
    if (adapter == null) throw StateError('Experience learning adapter is not configured.');
    return adapter.complete(experienceId: experienceId, outcome: outcome,
      summary: summary, worked: worked, failed: failed,
      verified: verified, userApproved: userApproved);
  }
}
