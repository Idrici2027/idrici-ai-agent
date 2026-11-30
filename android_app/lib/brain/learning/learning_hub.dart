import '../brain_search.dart';
import '../brain_storage.dart';
import '../conversation_learning.dart';
import '../deferred_learning_queue.dart';
import '../deferred_learning_sync.dart';
import '../experience_learning.dart';
import '../experience_repository.dart';
import '../knowledge_repository.dart';
import '../learning_log_reader.dart';
import '../local_learning_state.dart';

/// منسق موحد لجميع مسارات التعلم في عقل إدريسي.
///
/// يربط بين الأجزاء الموجودة دون إنشاء نظام موازٍ ولا جدول جديد:
///
///  * [LocalLearningState] — إعداد التعلم التلقائي المحلي.
///  * [ConversationLearningCoordinator] — التعلم من أدوار المحادثة.
///  * [ExperienceLearningEngine] — التعلم من التجارب.
///  * [DeferredLearningQueue] / [DeferredLearningSync] — التعلم المؤجل.
///  * [LearningLogReader] — قراءة سجل التعلم من البيانات الموجودة.
///
/// لا ينشئ قاعدة بيانات أو مستودعات موازية.
class LearningHub {
  LearningHub({
    required BrainStorage storage,
    required this.isAutoLearnEnabled,
    required this.readServerSnapshot,
    required this.sendDeferredItems,
    this.localState,
    ConversationLearningCoordinator? conversationLearner,
    ExperienceLearningEngine? experienceLearning,
    DeferredLearningQueue? deferredQueue,
    DeferredLearningSync? deferredSync,
    LearningLogReader? learningReader,
    this.serverGrace = const Duration(seconds: 8),
    this.serverReadTimeout = const Duration(seconds: 10),
  })  : _storage = storage,
        _conversationLearner = conversationLearner ??
            ConversationLearningCoordinator(
              storage: storage,
              isAutoLearnEnabled: isAutoLearnEnabled,
              readServerSnapshot: readServerSnapshot,
              localState: localState,
              serverGrace: serverGrace,
              serverReadTimeout: serverReadTimeout,
            ),
        _experienceLearning = experienceLearning ??
            ExperienceLearningEngine(
              experiences: ExperienceRepository(storage.database),
              knowledge: KnowledgeRepository(storage.database),
              search: BrainSearchService(storage.database),
            ),
        _deferredQueue = deferredQueue ?? DeferredLearningQueue(),
        _deferredSync = deferredSync,
        _learningReader = learningReader ?? LearningLogReader(storage: storage),
        _localState = localState ?? LocalLearningState();

  final BrainStorage _storage;

  final Future<bool> Function() isAutoLearnEnabled;

  final Future<ServerLearningSnapshot> Function() readServerSnapshot;

  final Future<Map<String, dynamic>> Function(
      List<Map<String, Object?>> items) sendDeferredItems;

  final LocalLearningState? localState;

  final ConversationLearningCoordinator _conversationLearner;

  final ExperienceLearningEngine _experienceLearning;

  final DeferredLearningQueue _deferredQueue;

  final DeferredLearningSync? _deferredSync;

  final LearningLogReader _learningReader;

  final LocalLearningState _localState;

  final Duration serverGrace;

  final Duration serverReadTimeout;

  // ----------------------------------------------------------------- learn

  /// يتعلم من دور محادثة واحد.
  Future<ConversationLearningReport> learnFromTurn({
    required String conversationId,
    required int turnIndex,
    required String userText,
    required String assistantText,
  }) async {
    return _conversationLearner.learnFromTurn(
      conversationId: conversationId,
      turnIndex: turnIndex,
      userText: userText,
      assistantText: assistantText,
    );
  }

  /// هل التعلم التلقائي المحلي فعّال؟
  Future<bool> autoLearnEnabled() async {
    try {
      return await isAutoLearnEnabled();
    } catch (_) {
      return false;
    }
  }

  /// هل يوجد إعداد صريح للتعلم التلقائي؟
  Future<bool> hasAutoLearnSetting() async {
    return _localState.hasAutoLearnSetting();
  }

  // --------------------------------------------------------------- deferred

  /// يسجل سؤالاً مؤجلاً مع سياقه المحلي.
  Future<void> recordDeferred({
    required String question,
    required String context,
    required DeferredLearningReason reason,
    required String conversationId,
  }) async {
    if (!await autoLearnEnabled()) return;

    final cleanQuestion = question.trim();
    if (cleanQuestion.isEmpty) return;

    final terms = cleanQuestion
        .split(RegExp(r'\s+'))
        .where((term) => term.isNotEmpty)
        .toList(growable: false);

    await _deferredQueue.record(
      DeferredLearningCandidate(
        question: cleanQuestion,
        conversationId: conversationId,
        reason: reason,
        terms: terms,
        omitted: const <String, int>{},
        retrievalSkip: null,
        recent: context.trim().isEmpty
            ? const <DeferredContextTurn>[]
            : <DeferredContextTurn>[
                DeferredContextTurn('context', context.trim()),
              ],
        serverOutcome: DeferredServerOutcome.failed,
      ),
    );
  }

  /// عدد العناصر المؤجلة بانتظار المزامنة.
  Future<int> deferredPendingCount() async {
    return _deferredQueue.count();
  }

  /// مزامنة العناصر المؤجلة مع الخادم.
  ///
  /// تعيد null إذا لم تكن خدمة المزامنة موصولة.
  Future<DeferredSyncReport>? syncDeferred() {
    if (_deferredSync == null) return null;
    return _deferredSync!.sync();
  }

  // ---------------------------------------------------------------------- log

  /// يحمل أحداث سجل التعلم.
  Future<LearningLogSnapshot> loadLearningLog() async {
    return _learningReader.load();
  }

  /// يفلتر أحداث السجل حسب النوع والنص والتاريخ.
  static List<LearningEvent> filterLearningEvents({
    required List<LearningEvent> events,
    LearningEventKind? kind,
    String query = '',
    DateTime? from,
    DateTime? to,
  }) {
    return LearningLogReader.filter(
      events,
      kind: kind,
      query: query,
      from: from,
      to: to,
    );
  }

  // ------------------------------------------------------------------- stats

  /// إحصائيات التعلم المجمعة.
  Future<LearningStats> stats() async {
    final snapshot = await loadLearningLog();
    final events = snapshot.events;
    final pending = await deferredPendingCount();
    final autoLearn = await autoLearnEnabled();

    int newInfo = 0;
    int corrections = 0;
    int experiences = 0;
    int newSkills = 0;
    int skillUpdates = 0;

    for (final e in events) {
      switch (e.kind) {
        case LearningEventKind.newInfo:
          newInfo++;
        case LearningEventKind.correction:
          corrections++;
        case LearningEventKind.experience:
          experiences++;
        case LearningEventKind.newSkill:
          newSkills++;
        case LearningEventKind.skillUpdate:
          skillUpdates++;
      }
    }

    return LearningStats(
      totalEvents: events.length,
      newInfo: newInfo,
      corrections: corrections,
      experiences: experiences,
      newSkills: newSkills,
      skillUpdates: skillUpdates,
      deferredPending: pending,
      autoLearnEnabled: autoLearn,
      truncated: snapshot.truncated,
    );
  }
}

/// إحصائيات التعلم المجمعة.
class LearningStats {
  const LearningStats({
    required this.totalEvents,
    required this.newInfo,
    required this.corrections,
    required this.experiences,
    required this.newSkills,
    required this.skillUpdates,
    required this.deferredPending,
    required this.autoLearnEnabled,
    required this.truncated,
  });

  final int totalEvents;
  final int newInfo;
  final int corrections;
  final int experiences;
  final int newSkills;
  final int skillUpdates;
  final int deferredPending;
  final bool autoLearnEnabled;
  final bool truncated;

  /// مجموع أحداث المعرفة الجديدة والتصحيحات.
  int get knowledgeItems => newInfo + corrections;

  /// مجموع أحداث المهارات.
  int get skillItems => newSkills + skillUpdates;

  /// هل يوجد تعلم مسجل؟
  bool get hasAnyLearning => totalEvents > 0;
}
