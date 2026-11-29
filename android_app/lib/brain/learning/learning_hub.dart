import '../conversation_learning.dart';
import '../deferred_learning_queue.dart';
import '../deferred_learning_sync.dart';
import '../experience_learning.dart';
import '../learning_log_reader.dart';
import '../local_learning_state.dart';

/// منسق موحد لجميع مسارات التعلم في عقل إدريسي.
///
/// يربط بين الأجزاء الموجودة دون إنشاء نظام موازٍ ولا جدول جديد:
///
///  * [LocalLearningState] — إعداد التعلم التلقائي المحلي (C4)، يُقرأ من الجهاز
///    دون اتصال بالخادم.
///  * [ConversationLearningCoordinator] — التعلم من كل دور محادثة (B125)، سياسة
///    EXTRACT: يُحفظ ما يُستخلص فقط ولا تُحفظ المحادثة.
///  * [ExperienceLearningEngine] — التعلم من التجارب المنفذة (B80)، الدروس تُحفظ
///    في المعرفة (type `lesson`) مربوطة بأصلها.
///  * [DeferredLearningQueue] / [DeferredLearningSync] — الأسئلة التي عجز العقل
///    المحلي عنها، تُسجّل محلياً وتُرسل للخادم بموافقة مستقلة (C5A / C5B4).
///  * [LearningLogReader] — قراءة أحداث التعلم المشتقة من المعرفة والتجارب
///    والمهارات الموجودة (قراءة فقط).
///
/// كل المعاملات تُمرّر إلى الأجزاء الموجودة كما هي؛ لا يُنسخ شيء ولا يُنشأ
/// مستودع جديد ولا جدول جديد.
class LearningHub {
  LearningHub({
    required BrainStorage storage,
    required this.isAutoLearnEnabled,
    required this.readServerSnapshot,
    required this.sendDeferredItems,
    this.localState,
    this.conversationLearner,
    this.experienceLearning,
    this.deferredQueue,
    this.deferredSync,
    this.learningReader,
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
              experiences: ExperienceRepository(_storage.database),
              knowledge: KnowledgeRepository(_storage.database),
              search: BrainSearchService(_storage.database),
            ),
        _deferredQueue = deferredQueue ?? DeferredLearningQueue(),
        _deferredSync = deferredSync,
        _learningReader = learningReader ?? LearningLogReader(storage: storage),
        _localState = localState ?? LocalLearningState();

  final BrainStorage _storage;

  /// إعداد التعلم التلقائي المحلي (يُقرأ من الجهاز، لا يلزم اتصال).
  final Future<bool> Function() isAutoLearnEnabled;

  /// لقطة الخادم للمقارنة (ذكريات، تجارب، مهارات كنصوص فقط).
  final Future<ServerLearningSnapshot> Function() readServerSnapshot;

  /// إرسال عناصر التعلم المؤجلة إلى الخادم.
  final Future<Map<String, dynamic>> Function(List<Map<String, Object?>> items)
      sendDeferredItems;

  /// السجل المحلي للعناصر بانتظار مطابقة الخادم.
  final LocalLearningState? localState;

  /// منسق التعلم من المحادثة (يُنشأ تلقائياً إن لم يُمرّر).
  final ConversationLearningCoordinator _conversationLearner;

  /// محرك التعلم من التجارب (يُنشأ تلقائياً إن لم يُمرّر).
  final ExperienceLearningEngine _experienceLearning;

  /// قائمة التعلم المؤجلة (تُنشأ تلقائياً إن لم تُمرّر).
  final DeferredLearningQueue _deferredQueue;

  /// مزامنة التعلم المؤجلة (قد تكون null إن لم تُمرّر).
  final DeferredLearningSync? _deferredSync;

  /// قارئ سجل التعلم (يُنشأ تلقائياً إن لم يُمرّر).
  final LearningLogReader _learningReader;

  /// السجل المحلي المُنشأ داخلياً إن لم يُمرّر.
  final LocalLearningState _localState;

  /// مهلة الانتظار قبل قراءة لقطة الخادم.
  final Duration serverGrace;

  /// مهلة قراءة لقطة الخادم.
  final Duration serverReadTimeout;

  // ----------------------------------------------------------------- learn

  /// يتعلّم من دور محادثة واحد (رسالة المستخدم ورد الوكيل).
  /// لا يُنفّذ إلا إذا كان التعلم التلقائي المحلي فعّالاً.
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

  /// هل التعلم التلقائي المحلي فعّال الآن؟
  Future<bool> autoLearnEnabled() async {
    try {
      return await isAutoLearnEnabled();
    } catch (_) {
      return false;
    }
  }

  /// هل وُضِع إعداد محلي صريح للتعلم التلقائي؟
  Future<bool> hasAutoLearnSetting() async {
    return _localState.hasAutoLearnSetting();
  }

  // --------------------------------------------------------------- deferred

  /// يسجّل سؤالاً مؤجلاً (عجز العقل المحلي عن الإجابة عنه).
  Future<void> recordDeferred({
    required String question,
    required String context,
    required DeferredLearningReason reason,
    required String conversationId,
  }) async {
    final enabled = await autoLearnEnabled();
    if (!enabled) return;
    await _deferredQueue.record(
      question: question,
      context: context,
      reason: reason,
      conversationId: conversationId,
    );
  }

  /// عدد العناصر المؤجلة بانتظار المزامنة.
  Future<int> deferredPendingCount() async {
    return _deferredQueue.pendingCount;
  }

  /// مزامنة العناصر المؤجلة مع الخادم (يتطلب [sendDeferredItems] وموافقة).
  Future<Map<String, dynamic>>? syncDeferred() {
    if (_deferredSync == null) return null;
    return _deferredSync!.sync();
  }

  // ---------------------------------------------------------------------- log

  /// يحمل أحداث سجل التعلم (المعرفة، التجارب، المهارات).
  Future<LearningLogSnapshot> loadLearningLog() async {
    return _learningReader.load();
  }

  /// يُفلتر أحداث السجل حسب النوع والنص والتاريخ.
  static List<LearningEvent> filterLearningEvents({
    required List<LearningEvent> events,
    LearningEventKind? kind,
    String query = '',
    DateTime? from,
    DateTime? to,
  }) {
    return LearningLogReader.filter(events,
        kind: kind, query: query, from: from, to: to);
  }

  // ------------------------------------------------------------------- stats

  /// إحصائيات تعلّم مجمعة لعرضها في لوحة الحصيلة.
  Future<LearningStats> stats() async {
    final snapshot = await loadLearningLog();
    final events = snapshot.events;
    final pending = await deferredPendingCount();
    final autoLearn = await autoLearnEnabled();

    int newInfo = 0, corrections = 0, experiences = 0, newSkills = 0,
        skillUpdates = 0;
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

/// إحصائيات التعلم المجمعة للوحة الحصيلة.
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

  /// جميع الأحداث التي تمثل معرفة جديدة أو دروساً.
  int get knowledgeItems => newInfo + corrections;

  /// جميع الأحداث التي تمثل مهارات.
  int get skillItems => newSkills + skillUpdates;

  /// هل هناك أي تعلّم مسجل؟
  bool get hasAnyLearning => totalEvents > 0;
}
