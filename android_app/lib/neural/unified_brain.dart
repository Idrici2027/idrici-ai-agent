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
import 'idrisi/evidence_graph.dart';
import 'idrisi/idrisi_prompt.dart';
import 'idrisi/local_answer_engine.dart';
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
    this.toolInputs = const {}, this.expectedToolOutputs = const {},
    this.history = const [], this.allowLocalFallback = true,
    this.forceLocalOnly = false, this.worldLifeWire = const []});
  final String prompt;
  /// Explicit per-request permission to read local Brain context.
  final bool useLocalContext;
  /// Extra opt-in; the existing BrainContextSharingPolicy remains authoritative.
  final bool shareContextWithRemote;
  /// ذكريات الحياة الافتراضية لـ Nemo (source=world_life): ليست من بيانات المستخدم
  /// الشخصية فلا تمر عبر بوابة الخصوصية، وتُرسل وحدها. بوابة العقل الشخصي كما هي.
  final List<Map<String, Object?>> worldLifeWire;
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
  /// سياق المحادثة السابق (دور 'u' للمستخدم و'b' لإدريسي) لاستعماله محلياً فقط.
  final List<PromptTurn> history;
  /// عند تعذر المسار الخارجي يُجاب محلياً بدل رمي الخطأ (مهمة a1).
  final bool allowLocalFallback;
  /// true: لا يُستدعى المسار الخارجي إطلاقاً (وضع بلا اتصال صريح).
  final bool forceLocalOnly;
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
    required this.envelope, this.toolResults = const [], this.toolVerifications = const [], this.remoteUsed = false,
    this.localAnswer, this.usedLocalFallback = false});
  final String text;
  final VerificationResult verification;
  final BrainRequestEnvelope envelope;
  final List<Object?> toolResults;
  final List<VerificationResult> toolVerifications;
  final bool remoteUsed;
  /// تفاصيل الجواب المحلي (النمط والنية والأدلة المربوطة) إن وُلّد محلياً.
  final LocalAnswer? localAnswer;
  /// true: فشل المسار الخارجي فأُجيب محلياً.
  final bool usedLocalFallback;
}

/// يحدد هل يُعدّ خطأ المسار الخارجي «تعذّر خادم» يُجاب بعده محلياً.
typedef RemoteFailurePredicate = bool Function(Object error);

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

  Future<BrainResponse> handle(BrainRequest request, {
    BrainResponder? remoteResponder, RemoteFailurePredicate? localFallbackWhen}) async {
    final prompt = request.prompt.trim();
    if (prompt.isEmpty) throw ArgumentError('Prompt cannot be empty.');

    final context = <String>[];
    // أدلة مصنّفة للمسار المحلي (لا تغادر الجهاز أبداً).
    final evidence = <EvidenceItem>[];
    final approvedWire = <Map<String, Object?>>[];
    final prepared = request.preparedContext;
    if (prepared != null && request.useLocalContext) {
      context.addAll(prepared.pack.items.map((item) => item.text));
      evidence.addAll(prepared.pack.items.map((item) => EvidenceItem(
          _kindFromLabel(item.ref.kind.label), item.text, retrievalScore: item.score)));
      if (request.shareContextWithRemote) approvedWire.addAll(prepared.wire);
    } else if (request.useLocalContext) {
      final conversation = conversationContext;
      if (conversation != null) {
        final id = request.conversationId;
        if (id == null || id.trim().isEmpty) throw ArgumentError('conversationId is required for local conversation retrieval.');
        final turn = await conversation.prepare(conversationId: id, message: prompt, recentTexts: request.recentTexts);
        context.addAll(turn.pack.items.map((item) => item.text));
        evidence.addAll(turn.pack.items.map((item) => EvidenceItem(
            _kindFromLabel(item.ref.kind.label), item.text, retrievalScore: item.score)));
        if (request.shareContextWithRemote) approvedWire.addAll(turn.wire);
      } else {
        final adapter = brainContext;
        if (adapter == null) throw StateError('No local Brain context adapter is configured.');
        final snapshot = await adapter.collect(consent: true, brainEnabled: true);
        context.addAll(snapshot.textEntries);
        evidence.addAll(LanguageRuntime.evidenceFromEntries(snapshot.textEntries));
      }
    }
    if (request.worldLifeWire.isNotEmpty) approvedWire.addAll(request.worldLifeWire);
    if (request.useKnowledge) {
      final adapter = knowledge;
      if (adapter == null) throw StateError('Knowledge adapter is not configured.');
      final snapshot = await adapter.collect(consent: true, query: prompt, limit: 8);
      context.addAll(snapshot.textEntries);
      evidence.addAll(LanguageRuntime.evidenceFromEntries(snapshot.textEntries));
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

    final mathValue = mathResult?.value;
    final visionNote = visionResult?.available == true ? visionResult!.description : null;
    String answer = '';
    var remoteUsed = false;
    var usedLocalFallback = false;
    LocalAnswer? localAnswer;

    Future<LocalAnswer> answerLocally() async {
      final runtime = localRuntime;
      if (runtime == null || runtime.engine == null) {
        throw StateError('لم يُهيّأ النموذج المحلي (localRuntime).');
      }
      // أدلة مهيكلة من محركي الخبرات والمهارات + اختيار الأسلوب (قراءة محلية فقط).
      if (request.useLocalContext) {
        evidence.addAll(_structuredLocalEvidence(prompt, selection));
      }
      final base = runtime.answer(prompt, evidence: evidence, history: request.history);
      final extra = <String>[
        if (mathValue != null && base.mode != LocalAnswerMode.calculated)
          'الناتج المحسوب: $mathValue',
        if (visionNote != null) 'تحليل الصورة: $visionNote',
      ];
      if (extra.isEmpty) return base;
      return LocalAnswer(text: '${base.text}\n${extra.join('\n')}', mode: base.mode,
          intent: base.intent, evidence: base.evidence, linkCount: base.linkCount,
          notes: base.notes);
    }

    if (remote != null && !request.forceLocalOnly) {
      // المسار الخارجي القائم (Groq/Render عبر ChatApi) يبقى الأول. لا يصله إلا
      // ما أقرّته بوابة الخصوصية.
      try {
        answer = await remote(remoteEnvelope);
        remoteUsed = true;
      } on Object catch (e) {
        final fallbackOk = request.allowLocalFallback &&
            localRuntime?.engine != null &&
            (localFallbackWhen == null ? e is Exception : localFallbackWhen(e));
        if (!fallbackOk) rethrow;
        localAnswer = await answerLocally();
        answer = localAnswer.text;
        usedLocalFallback = true;
      }
    } else {
      localAnswer = await answerLocally();
      answer = localAnswer.text;
    }

    final verification = request.arithmeticExpression != null && request.claimedArithmeticValue != null
        ? verifier.verifyArithmetic(request.arithmeticExpression!, claimedValue: request.claimedArithmeticValue!)
        : localAnswer?.mode == LocalAnswerMode.calculated
        ? const VerificationResult(status: VerificationStatus.calculated,
            summary: 'حُسب الناتج حتمياً بمحرك الحساب المحلي.')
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
      toolVerifications: List.unmodifiable(toolVerifications), remoteUsed: remoteUsed,
      localAnswer: localAnswer, usedLocalFallback: usedLocalFallback);
  }

  static EvidenceKind _kindFromLabel(String label) {
    switch (label) {
      case 'knowledge':
        return EvidenceKind.knowledge;
      case 'experience':
        return EvidenceKind.experience;
      case 'skill':
        return EvidenceKind.skill;
      default:
        return EvidenceKind.memory;
    }
  }

  /// أدلة من التجارب والدروس والمهارات والأسلوب المختار. أي خطأ تخزين يُتجاهل
  /// (الجواب المحلي يستمر بما توفر).
  List<EvidenceItem> _structuredLocalEvidence(String prompt, MethodSelection? selection) {
    final out = <EvidenceItem>[];
    try {
      final adapter = experiences;
      if (adapter != null) {
        for (final s in adapter.retrieve(prompt, limit: 3)) {
          final e = s.experience;
          final outcome = e.outcome.trim();
          final body = outcome.isNotEmpty ? outcome : e.content.trim();
          out.add(EvidenceItem(EvidenceKind.experience,
              body.isEmpty ? e.title : '${e.title}: $body', retrievalScore: s.score));
          for (final k in s.lessons) {
            if (k.content.trim().isNotEmpty) {
              out.add(EvidenceItem(EvidenceKind.knowledge, k.content.trim(), retrievalScore: s.score));
            }
          }
        }
      }
    } on Object {
      // تجاهل: لا تعطّل الجواب.
    }
    try {
      final adapter = skillsMethods;
      if (adapter != null) {
        for (final m in adapter.retrieveSkills(prompt, limit: 3)) {
          final sk = m.view.skill;
          final body = sk.content.trim().isNotEmpty ? sk.content.trim() : sk.description.trim();
          out.add(EvidenceItem(EvidenceKind.skill,
              body.isEmpty ? sk.name : '${sk.name}: $body', retrievalScore: m.score));
        }
      }
    } on Object {
      // تجاهل.
    }
    if (selection != null && selection.hasSuitableMethod) {
      final text = selection.explanationAr.trim();
      if (text.isNotEmpty) out.add(EvidenceItem(EvidenceKind.method, text));
    }
    return out;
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
