import 'brain_experience.dart';
import 'brain_knowledge.dart';
import 'brain_storage.dart';
import 'experience_learning.dart';
import 'experience_repository.dart';
import 'extraction_deduplicator.dart';
import 'extraction_engine.dart';
import 'extraction_models.dart';
import 'extraction_persister.dart';
import 'extraction_service.dart';
import 'knowledge_repository.dart';
import 'memory_repository.dart';
import 'skill_repository.dart';

/// التعلم المحلي من المحادثة (B125).
///
/// طبقة ربط رقيقة فوق الأجزاء الموجودة؛ لا جدول ولا ترحيلة ولا مستودع
/// جديد ولا تغيير في محركات البحث والاسترجاع:
///
///   * [KnowledgeExtractionEngine] يستخلص من الدور الأخير فقط (رسالة المستخدم
///     ورد الوكيل)، ثم يُتخلّص من النص؛
///   * [ExtractionPersister] يحفظ الذكريات والمعرفة والمهارات والتجارب
///     بالمستودعات الأربعة الموجودة، بسياسة EXTRACT: يُحفظ نص كل عنصر
///     مستخلص وبيانات مصدره (معرّف المحادثة والرسالة وبصمة النص) ولا تُحفظ
///     المحادثة ولا الرسائل؛
///   * [ExperienceLearningEngine] يسجّل التجربة التي لها نتيجة صريحة (نجاح أو
///     فشل) ويحفظ درسها في المعرفة (type `lesson`) مربوطاً بأصله.
///
/// القواعد
///  1. **إعداد التعلم التلقائي**: لا يُستخلص ولا يُحفظ شيء إلا إذا كان
///     التعلم التلقائي فعّالاً على الخادم ([isAutoLearnEnabled])؛ يُقرأ قبل
///     البدء وبعد مهلة الانتظار، فإيقافه في أثنائها يوقف العملية. تعذّر قراءة
///     الإعداد يُعامل كإيقاف (الأحوط، كما يفعل الخادم).
///  2. **عدم التكرار محلياً**: الهوية الموجودة هي `ExtractionSourceRef.identity`
///     (المحادثة + بصمة النص) ومقارنة التشابه في [ExtractionPersister]؛ إعادة
///     معالجة المصدر نفسه أو تكرار المعلومة في محادثة أخرى يدمج مصدراً جديداً
///     في الصف القائم ولا ينشئ صفاً ثانياً.
///  3. **عدم التكرار مع الخادم**: الخادم يتعلم من الدور نفسه في الخلفية، لذا
///     يُنتظر [serverGrace] ثم تُقرأ ذكرياته وتجاربه ومهاراته الحالية
///     ([readServerSnapshot]) ويُستبعد كل عنصر مشابه لما عنده بالمقارنة نفسها
///     ([ExtractionDeduplicator.textSimilar]) فلا يُحفظ هنا. إن تعذّرت قراءة
///     الخادم لا يُحفظ شيء في هذا الدور (لا نخمّن). حدّ معلن: المقارنة
///     نصية فلا تكتشف صياغة مختلفة تماماً لمعنى واحد، وإن تأخر الخادم عن
///     المهلة فقد تتكرر معلومة واحدة بين المصدرين؛ اللوحة تعرض المصدرين
///     منفصلين وتميّزهما.
///  4. **المهارات**: تُنشأ المهارة الجديدة **معطّلة بانتظار موافقة المستخدم**
///     ([ExtractionPersister.skillsAwaitApproval])، فلا تدخل الاسترجاع حتى
///     يضغط «إعادة تفعيل» في لوحة المهارات. ودمج مصدر جديد في مهارة قائمة لا
///     يغيّر نصها ولا حالة تفعيلها. ولا تُنشأ هنا مهارة من تجربة تلقائياً
///     (`SkillsEngine` لا يُستدعى).
///  5. **لا يكسر المحادثة**: [learnFromTurn] لا ترمي أبداً؛ كل خطأ يُسجَّل في
///     التقرير باسم صنفه فقط (بلا محتوى).
class ConversationLearningCoordinator {
  ConversationLearningCoordinator({
    required BrainStorage storage,
    required this.isAutoLearnEnabled,
    required this.readServerSnapshot,
    this.serverGrace = const Duration(seconds: 8),
    KnowledgeExtractionEngine? engine,
    this.deduplicator = const ExtractionDeduplicator(),
    DateTime Function()? clock,
    Future<void> Function(Duration)? wait,
    this.isAlive,
  })  : _storage = storage,
        _engine = engine ?? KnowledgeExtractionEngine(clock: clock),
        _clock = clock ?? DateTime.now,
        _wait = wait ?? ((d) => Future<void>.delayed(d));

  final BrainStorage _storage;
  final KnowledgeExtractionEngine _engine;
  final DateTime Function() _clock;
  final Future<void> Function(Duration) _wait;

  /// هل التعلم التلقائي فعّال الآن؟ (إعداد المستخدم وقفل المسؤول معاً.)
  final Future<bool> Function() isAutoLearnEnabled;

  /// ما يحتفظ به الخادم الآن من ذكريات وتجارب ومهارات (نصوص فقط).
  final Future<ServerLearningSnapshot> Function() readServerSnapshot;

  /// مهلة انتظار تعلّم الخادم من الدور نفسه قبل مقارنة ما عنده.
  final Duration serverGrace;

  final ExtractionDeduplicator deduplicator;

  /// هل صاحب القاعدة ما زال حياً؟ إن أُغلقت الشاشة أثناء الانتظار لا تُعاد
  /// فتح القاعدة المغلقة.
  final bool Function()? isAlive;

  Future<void> _tail = Future<void>.value();

  /// يتعلم من دور واحد (رسالة المستخدم ورد الوكيل). العمليات تُنفَّذ بالتتابع.
  /// [turnIndex] رقم الدور في المحادثة لبناء معرّفات رسائل ثابتة.
  Future<ConversationLearningReport> learnFromTurn({
    required String conversationId,
    required int turnIndex,
    required String userText,
    required String assistantText,
  }) {
    final run = _tail.then((_) => _run(
        conversationId, turnIndex, userText, assistantText));
    _tail = run.then((_) {});
    return run;
  }

  Future<bool> _enabled() async {
    try {
      return await isAutoLearnEnabled();
    } catch (_) {
      return false;
    }
  }

  Future<ConversationLearningReport> _run(String conversationId, int turnIndex,
      String userText, String assistantText) async {
    try {
      if (conversationId.trim().isEmpty || userText.trim().isEmpty) {
        return const ConversationLearningReport.skipped(
            ConversationLearningSkip.emptyTurn);
      }
      if (!await _enabled()) {
        return const ConversationLearningReport.skipped(
            ConversationLearningSkip.autoLearnOff);
      }
      if (serverGrace > Duration.zero) {
        await _wait(serverGrace);
        // قد يوقف المستخدم التعلم أثناء الانتظار.
        if (!await _enabled()) {
          return const ConversationLearningReport.skipped(
              ConversationLearningSkip.autoLearnOff);
        }
      }

      final ServerLearningSnapshot snapshot;
      try {
        snapshot = await readServerSnapshot();
      } catch (_) {
        return const ConversationLearningReport.skipped(
            ConversationLearningSkip.serverUnreadable);
      }

      final alive = isAlive;
      if (alive != null && !alive()) {
        return const ConversationLearningReport.skipped(
            ConversationLearningSkip.storageNotReady);
      }
      final status = await _storage.initialize();
      if (!status.isInitialized) {
        return const ConversationLearningReport.skipped(
            ConversationLearningSkip.storageNotReady);
      }
      return _learn(conversationId, turnIndex, userText, assistantText,
          snapshot);
    } catch (e) {
      return ConversationLearningReport.skipped(
          ConversationLearningSkip.failed,
          error: e.runtimeType.toString());
    }
  }

  ConversationLearningReport _learn(String conversationId, int turnIndex,
      String userText, String assistantText, ServerLearningSnapshot server) {
    final db = _storage.database;
    final memories = MemoryRepository(db, clock: _clock);
    final knowledge = KnowledgeRepository(db, clock: _clock);
    final experiences = ExperienceRepository(db, clock: _clock);
    final skills = SkillRepository(db, clock: _clock);
    final persister = ExtractionPersister(
      memories: memories,
      knowledge: knowledge,
      experiences: experiences,
      skills: skills,
      deduplicator: deduplicator,
      skillsAwaitApproval: true,
      clock: _clock,
    );
    final service =
        ConversationExtractionService(engine: _engine, persister: persister);
    final learning = ExperienceLearningEngine(
        experiences: experiences, knowledge: knowledge, clock: _clock);

    final now = _clock().toUtc();
    final base = '$conversationId:$turnIndex';
    final input = ConversationInput(conversationId: conversationId, messages: [
      ConversationMessage(
          role: ConversationRole.user,
          text: userText,
          id: '$base:u',
          timestamp: now),
      if (assistantText.trim().isNotEmpty)
        ConversationMessage(
            role: ConversationRole.assistant,
            text: assistantText,
            id: '$base:a',
            timestamp: now),
    ]);

    final storedExperiences =
        experiences.list(limit: ExperienceRepository.maxLimit);
    final storedKnowledge = knowledge.list(limit: KnowledgeRepository.maxLimit);

    // approve يُستدعى مرة لكل عنصر قبل حفظه:
    //  * ما يملكه الخادم لا يُحفظ هنا؛
    //  * تجربة لها نتيجة صريحة وليست مشابهة لتجربة محلية يسجّلها محرك
    //    التجارب (بعد انتهاء المثبّت)، فلا يحفظها المثبّت أيضاً؛
    //  * غير ذلك يحفظه المثبّت (وهو يدمج المشابه ويسجّل التعارض).
    var onServer = 0;
    final viaLearningEngine = <ExtractedItem>[];
    bool approve(ExtractedItem item) {
      if (_isOnServer(item, server)) {
        onServer++;
        return false;
      }
      if (_wantsExperienceEngine(item, storedExperiences)) {
        viaLearningEngine.add(item);
        return false;
      }
      return true;
    }

    final outcome = service.process(input, approve: approve);
    final report = outcome.persistence;

    var recorded = 0, lessons = 0, failed = report.failed;
    for (final item in viaLearningEngine) {
      try {
        final saved = _recordExperience(
            item, conversationId, learning, experiences, persister,
            storedKnowledge);
        recorded++;
        lessons += saved;
      } catch (_) {
        failed++;
      }
    }

    return ConversationLearningReport(
      created: report.created,
      merged: report.merged,
      conflicts: report.conflicts,
      alreadyOnServer: onServer,
      experiencesRecorded: recorded,
      lessonsSaved: lessons,
      skillsAwaitingApproval: report.count(
          ExtractionPersistStatus.created, ExtractionCategory.skill),
      failed: failed,
    );
  }

  bool _isOnServer(ExtractedItem item, ServerLearningSnapshot server) {
    final List<String> pool;
    final String own;
    switch (item.category) {
      case ExtractionCategory.memory:
      case ExtractionCategory.knowledge:
        // الخادم لا يحمل صنف معرفة؛ ما يتعلمه من وقائع يُحفظ ذكريات.
        pool = server.memories;
        own = item.content;
      case ExtractionCategory.experience:
        pool = server.experiences;
        own = '${item.title} ${item.content}';
      case ExtractionCategory.skill:
        pool = server.skills;
        own = '${item.title} ${item.content}';
    }
    return pool.any((t) => deduplicator.textSimilar(t, own));
  }

  bool _wantsExperienceEngine(
      ExtractedItem item, List<BrainExperience> stored) {
    if (item.category != ExtractionCategory.experience) return false;
    if (item.outcome != 'success' && item.outcome != 'failure') return false;
    final own = '${item.title} ${item.content}';
    // المشابه المحلي يدمجه المثبّت (مصدر جديد فقط) ولا تُسجَّل تجربة ثانية.
    return !stored
        .any((e) => deduplicator.textSimilar('${e.title} ${e.content}', own));
  }

  /// يسجّل تجربة مستخلصة بمحرك التجارب: خطوة واحدة هي نص العنصر نفسه، ثم
  /// النتيجة، ثم الدرس في المعرفة. يعيد عدد الدروس المحفوظة. لا يُخترع شيء:
  /// الهدف عنوان العنصر والخطوة والدرس من نصه.
  int _recordExperience(
      ExtractedItem item,
      String conversationId,
      ExperienceLearningEngine learning,
      ExperienceRepository experiences,
      ExtractionPersister persister,
      List<BrainKnowledge> storedKnowledge) {
    final failed = item.outcome == 'failure';
    final exp = learning.record(
      goal: _clip(item.title, ExperienceLearningEngine.maxGoalChars),
      title: _clip(item.title, ExperienceRepository.maxTitleChars),
      steps: [
        ExperienceStep(
          _clip(item.content, ExperienceLearningEngine.maxActionChars),
          result: failed ? StepResult.failure : StepResult.success,
        ),
      ],
      sourceRef: _clip('conversation:$conversationId', 120),
      source: ExperienceSource.extracted,
    );
    learning.complete(exp.id,
        outcome: failed ? RunOutcome.failure : RunOutcome.success);

    // الدرس يُحفظ في المعرفة إلا إن وُجد مثله محلياً.
    final lesson =
        _clip(item.content, ExperienceLearningEngine.maxExtraChars);
    var saved = 0;
    final known = storedKnowledge
        .any((k) => deduplicator.textSimilar(k.content, lesson));
    if (!known) {
      saved = learning.extractLessons(exp.id, lessons: [lesson]).length;
    }

    // نص العنصر الكامل وبيانات المصدر كما يكتبها المثبّت لأي عنصر مستخلص.
    final current = experiences.getRequired(exp.id);
    experiences.update(
      exp.id,
      content: item.content,
      metadata: {...current.metadata, ...persister.provenanceFor(item)},
      expectedUpdatedAt: current.updatedAt,
    );
    return saved;
  }

  static String _clip(String value, int max) {
    final text = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    final runes = text.runes.toList();
    if (runes.length <= max) return text;
    return '${String.fromCharCodes(runes.take(max - 1)).trimRight()}…';
  }
}

/// نصوص ما يحتفظ به الخادم (للمقارنة فقط؛ لا تُنسخ إلى الهاتف).
class ServerLearningSnapshot {
  const ServerLearningSnapshot({
    this.memories = const [],
    this.experiences = const [],
    this.skills = const [],
  });

  /// نص كل ذكرى.
  final List<String> memories;

  /// «العنوان المحتوى» لكل تجربة.
  final List<String> experiences;

  /// «الاسم المحتوى» لكل مهارة.
  final List<String> skills;
}

/// لماذا لم يحدث تعلّم في هذا الدور.
enum ConversationLearningSkip {
  /// التعلم التلقائي موقوف (إعداد المستخدم أو قفل المسؤول) أو تعذّرت قراءته.
  autoLearnOff,

  /// دور بلا نص يُتعلّم منه.
  emptyTurn,

  /// تعذّرت قراءة ما عند الخادم، فلم يُحفظ شيء حتى لا يتكرر.
  serverUnreadable,

  /// قاعدة العقل المحلية غير جاهزة.
  storageNotReady,

  /// خطأ غير متوقع (اسم الصنف في [ConversationLearningReport.error]).
  failed,
}

/// نتيجة دور واحد (أعداد فقط، بلا أي نص).
class ConversationLearningReport {
  const ConversationLearningReport({
    this.created = 0,
    this.merged = 0,
    this.conflicts = 0,
    this.alreadyOnServer = 0,
    this.experiencesRecorded = 0,
    this.lessonsSaved = 0,
    this.skillsAwaitingApproval = 0,
    this.failed = 0,
  })  : skipped = null,
        error = null;

  const ConversationLearningReport.skipped(this.skipped, {this.error})
      : created = 0,
        merged = 0,
        conflicts = 0,
        alreadyOnServer = 0,
        experiencesRecorded = 0,
        lessonsSaved = 0,
        skillsAwaitingApproval = 0,
        failed = 0;

  final ConversationLearningSkip? skipped;
  final String? error;

  /// صفوف جديدة أنشأها المثبّت.
  final int created;

  /// عناصر مشابهة لصفوف محلية دُمج مصدرها فقط.
  final int merged;

  /// عناصر تناقض صفاً محفوظاً (سُجّل للمراجعة ولم تُحفظ).
  final int conflicts;

  /// عناصر استُبعدت لأن عند الخادم مثلها.
  final int alreadyOnServer;

  /// تجارب سجّلها محرك التجارب بنتيجتها.
  final int experiencesRecorded;

  /// دروس حُفظت في المعرفة من تلك التجارب.
  final int lessonsSaved;

  /// مهارات جديدة أُنشئت معطّلة بانتظار موافقة المستخدم.
  final int skillsAwaitingApproval;
  final int failed;

  bool get didLearn =>
      skipped == null &&
      (created > 0 || merged > 0 || experiencesRecorded > 0);
}
