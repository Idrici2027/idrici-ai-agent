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
import 'local_learning_state.dart';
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
///  1. **إعداد التعلم التلقائي (C4: محلي ومستقل)**: لا يُستخلص ولا يُحفظ شيء
///     إلا إذا كان التعلم التلقائي فعّالاً ([isAutoLearnEnabled])، وهو يُقرأ
///     من إعداد محفوظ على الجهاز ([LocalLearningState]) لا من الخادم، فلا
///     يشترط الاتصال بـRender. يُقرأ قبل البدء وبعد مهلة الانتظار، فإيقافه في
///     أثنائها يوقف العملية. تعذّر قراءة الإعداد المحلي نفسه (ملف تالف) يُعامل
///     كإيقاف (الأحوط).
///  2. **عدم التكرار محلياً**: الهوية الموجودة هي `ExtractionSourceRef.identity`
///     (المحادثة + بصمة النص) ومقارنة التشابه في [ExtractionPersister]؛ إعادة
///     معالجة المصدر نفسه أو تكرار المعلومة في محادثة أخرى يدمج مصدراً جديداً
///     في الصف القائم ولا ينشئ صفاً ثانياً.
///  3. **عدم التكرار مع الخادم**: الخادم يتعلم من الدور نفسه في الخلفية، لذا
///     يُنتظر [serverGrace] ثم تُقرأ ذكرياته وتجاربه ومهاراته الحالية
///     ([readServerSnapshot]، قراءة فقط وبمهلة [serverReadTimeout]) ويُستبعد
///     كل عنصر مشابه لما عنده بالمقارنة نفسها
///     ([ExtractionDeduplicator.textSimilar]) فلا يُحفظ هنا.
///     **C4:** إن تعذّرت قراءة الخادم (انقطاع/مهلة/خطأ) **لا يمنع ذلك التعلم
///     المحلي**: يُحفظ كل شيء محلياً بالمستودعات نفسها، ويُسجَّل كل صف جديد
///     في [LocalLearningState] «بانتظار مطابقة الخادم» (معرّف بلا محتوى)؛
///     وعند أول قراءة ناجحة لاحقة تُقارَن هذه الصفوف بلقطة الخادم ويُسجَّل
///     المتطابق منها (لا حذف ولا إرسال إلى الخادم). لا يُرسَل من هنا أي بيانات
///     عقل إلى الخادم أصلاً: التنسيق يقرأ منه فقط. حدّ معلن: المقارنة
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
    this.localState,
    this.serverGrace = const Duration(seconds: 8),
    this.serverReadTimeout = const Duration(seconds: 10),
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

  /// هل التعلم التلقائي المحلي فعّال الآن؟ (C4: إعداد محفوظ على الجهاز، لا
  /// يلزمه اتصال بالخادم.)
  final Future<bool> Function() isAutoLearnEnabled;

  /// سجل «بانتظار مطابقة الخادم»؛ null = بلا سجل (يعمل التعلم كما هو).
  final LocalLearningState? localState;

  /// أقصى انتظار لقراءة لقطة الخادم قبل المتابعة محلياً.
  final Duration serverReadTimeout;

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

      // C4: تعذّر الخادم لا يمنع التعلم المحلي؛ لا لقطة = لا مقارنة الآن.
      final snapshot = await _readSnapshot();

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
      final reconciled = snapshot == null ? 0 : await _reconcile(snapshot);
      final report = await _learn(
          conversationId, turnIndex, userText, assistantText, snapshot);
      return report.withReconciled(reconciled);
    } catch (e) {
      return ConversationLearningReport.skipped(
          ConversationLearningSkip.failed,
          error: e.runtimeType.toString());
    }
  }

  /// لقطة الخادم، أو null إن تعذّرت (لا ترمي أبداً).
  Future<ServerLearningSnapshot?> _readSnapshot() async {
    try {
      return await readServerSnapshot().timeout(serverReadTimeout);
    } catch (_) {
      return null;
    }
  }

  /// يطابق الصفوف المحفوظة سابقاً دون مقارنة بلقطة الخادم الحالية. يعيد عدد
  /// المتطابق منها. لا يحذف ولا يعدّل صفاً ولا يرسل شيئاً؛ لا يرمي.
  Future<int> _reconcile(ServerLearningSnapshot server) async {
    final ledger = localState;
    if (ledger == null) return 0;
    try {
      final pending = await ledger.readPending();
      if (pending.isEmpty) return 0;
      final db = _storage.database;
      final texts = <String, String>{
        for (final m in MemoryRepository(db, clock: _clock)
            .list(limit: MemoryRepository.maxLimit))
          'memory:${m.id}': m.content,
        for (final k in KnowledgeRepository(db, clock: _clock)
            .list(limit: KnowledgeRepository.maxLimit))
          'knowledge:${k.id}': k.content,
        for (final e in ExperienceRepository(db, clock: _clock)
            .list(limit: ExperienceRepository.maxLimit))
          'experience:${e.id}': '${e.title} ${e.content}',
        for (final k in SkillRepository(db, clock: _clock)
            .list(limit: SkillRepository.maxLimit))
          'skill:${k.id}': '${k.name} ${k.content}',
      };
      final overlapping = <PendingServerCheck>[];
      for (final p in pending) {
        final text = texts[p.key];
        if (text == null) continue; // حُذف الصف: لا شيء يُطابَق.
        final pool = _poolFor(p.category, server);
        if (pool.any((t) => deduplicator.textSimilar(t, text))) {
          overlapping.add(p);
        }
      }
      await ledger.resolvePending(
          checked: {for (final p in pending) p.key}, overlapping: overlapping);
      return overlapping.length;
    } catch (_) {
      return 0;
    }
  }

  List<String> _poolFor(String category, ServerLearningSnapshot server) {
    switch (category) {
      case 'memory':
      case 'knowledge':
        // الخادم لا يحمل صنف معرفة؛ ما يتعلمه من وقائع يُحفظ ذكريات.
        return server.memories;
      case 'experience':
        return server.experiences;
      case 'skill':
        return server.skills;
      default:
        return const [];
    }
  }

  Future<ConversationLearningReport> _learn(
      String conversationId,
      int turnIndex,
      String userText,
      String assistantText,
      ServerLearningSnapshot? server) async {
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
      if (server != null && _isOnServer(item, server)) {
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

    // C4: بلا لقطة خادم تُسجَّل الصفوف الجديدة «بانتظار مطابقة الخادم».
    final newRows = <PendingServerCheck>[
      if (server == null)
        for (final o in report.outcomes)
          if (o.status == ExtractionPersistStatus.created && o.id != null)
            PendingServerCheck(
                category: o.category.name, id: o.id!, at: now),
    ];

    var recorded = 0, lessons = 0, failed = report.failed;
    for (final item in viaLearningEngine) {
      try {
        final saved = _recordExperience(
            item, conversationId, learning, experiences, persister,
            storedKnowledge);
        recorded++;
        lessons += saved.lessons.length;
        if (server == null) {
          newRows.add(PendingServerCheck(
              category: ExtractionCategory.experience.name,
              id: saved.experienceId,
              at: now));
          for (final id in saved.lessons) {
            newRows.add(PendingServerCheck(
                category: ExtractionCategory.knowledge.name,
                id: id,
                at: now));
          }
        }
      } catch (_) {
        failed++;
      }
    }
    final ledger = localState;
    if (ledger != null && newRows.isNotEmpty) {
      await ledger.addPending(newRows);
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
      serverUnavailable: server == null,
      pendingServerCheck: ledger == null ? 0 : newRows.length,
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
  /// الهدف عنوان العنصر والخطوة والدرس من نصه. (C4: يعيد معرّفات الصفوف
  /// المنشأة لتُسجَّل بانتظار مطابقة الخادم.)
  _RecordedExperience _recordExperience(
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
    var saved = const <String>[];
    final known = storedKnowledge
        .any((k) => deduplicator.textSimilar(k.content, lesson));
    if (!known) {
      saved = [
        for (final k in learning.extractLessons(exp.id, lessons: [lesson]))
          k.id
      ];
    }

    // نص العنصر الكامل وبيانات المصدر كما يكتبها المثبّت لأي عنصر مستخلص.
    final current = experiences.getRequired(exp.id);
    experiences.update(
      exp.id,
      content: item.content,
      metadata: {...current.metadata, ...persister.provenanceFor(item)},
      expectedUpdatedAt: current.updatedAt,
    );
    return _RecordedExperience(exp.id, saved);
  }

  static String _clip(String value, int max) {
    final text = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    final runes = text.runes.toList();
    if (runes.length <= max) return text;
    return '${String.fromCharCodes(runes.take(max - 1)).trimRight()}…';
  }
}

class _RecordedExperience {
  const _RecordedExperience(this.experienceId, this.lessons);
  final String experienceId;
  final List<String> lessons;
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
  /// التعلم التلقائي المحلي موقوف (إعداد المستخدم) أو تعذّرت قراءة إعداده.
  autoLearnOff,

  /// دور بلا نص يُتعلّم منه.
  emptyTurn,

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
    this.serverUnavailable = false,
    this.pendingServerCheck = 0,
    this.reconciled = 0,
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
        failed = 0,
        serverUnavailable = false,
        pendingServerCheck = 0,
        reconciled = 0;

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

  /// C4: تعذّرت قراءة الخادم في هذا الدور فتعلّم الهاتف محلياً بلا مقارنة.
  final bool serverUnavailable;

  /// صفوف جديدة سُجّلت بانتظار مطابقة الخادم لاحقاً.
  final int pendingServerCheck;

  /// صفوف قديمة بانتظار المطابقة ثبت في هذا الدور أن عند الخادم مثلها.
  final int reconciled;

  ConversationLearningReport withReconciled(int n) => skipped != null || n == 0
      ? this
      : ConversationLearningReport(
          created: created,
          merged: merged,
          conflicts: conflicts,
          alreadyOnServer: alreadyOnServer,
          experiencesRecorded: experiencesRecorded,
          lessonsSaved: lessonsSaved,
          skillsAwaitingApproval: skillsAwaitingApproval,
          failed: failed,
          serverUnavailable: serverUnavailable,
          pendingServerCheck: pendingServerCheck,
          reconciled: n,
        );

  bool get didLearn =>
      skipped == null &&
      (created > 0 || merged > 0 || experiencesRecorded > 0);
}
