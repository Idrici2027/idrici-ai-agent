import 'package:open_filex/open_filex.dart';
import 'dart:convert';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'avatar_view.dart';
import 'idrici_design.dart';
import 'chat_attachments.dart';
import 'chat_image_store.dart';
import 'model_picker.dart';
import 'idrici_icons.dart';
import 'brain/brain_deletion_requests.dart';
import 'brain/brain_deletion_tombstones.dart';
import 'brain/brain_disable.dart';
import 'brain/brain_experience.dart';
import 'brain/brain_item_disabler.dart';
import 'brain/brain_item_identity.dart';
import 'brain/brain_pending_state.dart';
import 'brain/brain_state_coordinator.dart';
import 'brain/chat_api_state_sender.dart';
import 'brain/brain_item_purger.dart';
import 'brain/brain_knowledge.dart';
import 'brain/brain_memory.dart';
import 'brain/brain_skill.dart';
import 'brain/brain_storage.dart';
import 'brain/conversation_learning.dart';
import 'brain/local_learning_state.dart';
import 'brain/conversation_retrieval.dart';
import 'brain/deferred_learning_queue.dart';
import 'brain/deferred_learning_sync.dart';
import 'brain/experience_reader.dart';
import 'brain/knowledge_reader.dart';
import 'brain/learning_log_reader.dart';
import 'brain/memory_reader.dart';
import 'brain/panel_experience.dart';
import 'brain/method_library.dart';
import 'brain/panel_memory.dart';
import 'brain/panel_skill.dart';
import 'brain/server_skill_detail.dart';
import 'brain/skill_reader.dart';
import 'chat_api.dart';
import 'local_backup.dart';
import 'local_conversation_ids.dart';
import 'method_library_screen.dart';
import 'nasiyah/nasiyah_menu.dart';
import 'storage_settings_sheet.dart';
import 'sync_consent.dart';
import 'sync_scheduler.dart';
import 'world/world_brain_sink.dart';
import 'world/world_controller.dart';
import 'world/world_life_context.dart';
import 'world/world_server_link.dart';
import 'world/world_store.dart';
import 'brain/brain_search.dart';
import 'brain/experience_learning.dart';
import 'brain/experience_repository.dart';
import 'brain/knowledge_repository.dart';
import 'brain/skill_repository.dart';
import 'brain/skills_engine.dart';
import 'brain/learning/learning_hub.dart';
import 'brain/learning_outcomes_dashboard.dart';
import 'brain/dialogue_screen.dart';
import 'methods/method_directory.dart';
import 'nasiyah/nasiyah_self_evolution_core.dart';
import 'neural/brain_context_adapter.dart';
import 'neural/experience_learning_adapter.dart';
import 'neural/idrisi/idrisi_prompt.dart';
import 'neural/idrisi/idrisi_runtime_host.dart';
import 'neural/knowledge_adapter.dart';
import 'neural/skill_method_adapter.dart';
import 'neural/voice_adapter.dart';
import 'voice_service.dart';
import 'neural/unified_brain.dart';

/// صفحات لوحة «مخ الوكيل»: القائمة الرئيسية (null) أو قسم واحد مفتوح.
enum _BrainPage {
  learningSettings,
  memories,
  knowledge,
  experiences,
  skills,
  learningLog,
  learningOutcomes,
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with WidgetsBindingObserver {
  static const Color _accent = IdriciColors.accent;

  final ChatApi _api = ChatApi();
  // B128A2: النسخة الاحتياطية لا تستعيد ولا تحتفظ بعنصر محذوف نهائياً (سجل
  // الآثار نفسه، بالهوية فقط).
  // C5B3: موافقة المستخدم الصريحة على إرسال المحادثات المحفوظة إلى الخادم.
  // بدونها لا يرفع LocalBackup شيئاً (يفشل مغلقاً)، وتبقى البيانات على الهاتف.
  final SyncConsentStore _syncConsent = SyncConsentStore();
  SyncConsent _syncConsentState = SyncConsent.unasked;
  bool _syncConsentPrompted = false;

  // C5B5: موافقة **مستقلة** على إرسال الذكريات والتجارب والمهارات (ملف آخر).
  // مزامنة المحادثات لا تشملها، وهي لا تشمل المحادثات، وتفشل مغلقة كأختها.
  final SyncConsentStore _brainItemsConsent =
      SyncConsentStore(fileName: SyncConsentStore.brainFileName);
  SyncConsent _brainItemsConsentState = SyncConsent.unasked;
  bool _brainItemsConsentPrompted = false;
  late final SyncScheduler _syncScheduler = SyncScheduler(run: _runSync);

  late final LocalBackup _backup = LocalBackup(
    uploadConsent: _syncConsent.isGranted,
    brainUploadConsent: _brainItemsConsent.isGranted,
    deletedCheck: (kind, {serverId, sharedId}) => _tombstones.isDeleted(
      kind,
      refs: [if (serverId != null) BrainStoreRef.server(kind, serverId)],
      sharedId: sharedId,
    ),
  );
  final VoiceService _voice = VoiceService();
  final AvatarController _avatar = AvatarController();

  // العالم الافتراضي: وضع إضافي مستقل. يُنشأ كسولاً عند أول دخول، ولا يمس
  // المجسم ولا المحادثة ولا الصوت؛ فشله يبقى داخله (انظر WorldController).
  WorldController? _world;
  bool _worldMode = false;
  // نافذة العالم مكبّرة (تملأ الشاشة فوق شريط الكتابة)؛ التبديل لا يعيد تحميل العالم.
  bool _worldExpanded = false;
  final WorldStore _worldStore = WorldStore();
  // ما يعيشه Nemo في العالم يُنسخ إلى عقله المحلي (جدول الذكريات الموجود).
  late final WorldBrainSink _worldSink = WorldBrainSink(storage: _brainStorage);
  late final WorldLifeContext _worldLife = WorldLifeContext(store: _worldStore);

  WorldController _ensureWorld() => _world ??= WorldController(
        store: _worldStore,
        onMind: _worldSink.handle,
        onExpandChanged: _setWorldExpanded,
        lessonFetcher: _fetchUniversityLessons,
        labCall: _api.worldLabStage,
        dialogueCall: _api.worldDialogue,
        fileOpener: _openWorldFile,
        serverLink: WorldServerLink(
          state: _api.worldServerState,
          salaries: _api.worldServerSalaries,
          jobs: _api.worldLabJobs,
          library: (since) => _api.worldLibrary(since: since),
          startJob: (agentId, key) =>
              _api.worldLabStartJob(agentId: agentId, idempotencyKey: key),
          jobAction: _api.worldLabJobAction,
          upload: _api.worldLibraryUpload,
          download: _api.worldLibraryFile,
          simSnapshot: _api.worldSimSnapshot,
          simEvents: (since) => _api.worldSimEvents(since: since),
          cultureStatus: _api.worldCultureStatus,
          cultureSources: _api.worldCultureSources,
          cultureSearch: (id) => _api.worldCultureSearch(id),
          cultureProject: _api.worldCultureProject,
        ),
      );

  void _setWorldExpanded(bool expanded) {
    if (!mounted) return;
    setState(() => _worldExpanded = expanded);
    unawaited(SystemChrome.setEnabledSystemUIMode(
      expanded ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
    ));
  }

  /// فتح منتج من مكتبة المخبر بتطبيق الجهاز (open_filex).
  Future<bool> _openWorldFile(String path) async {
    final r = await OpenFilex.open(path);
    return r.type == ResultType.done;
  }

  /// جلب دروس الجامعة من خادم Idrici (إنترنت). null عند الفشل.
  Future<String?> _fetchUniversityLessons(List<Map<String, dynamic>> needs) async {
    try {
      final data = await _api.fetchUniversityLessons(needs);
      return jsonEncode(data);
    } catch (_) {
      return null;
    }
  }

  void _enterWorld() {
    final w = _ensureWorld();
    w.activate();
    setState(() => _worldMode = true);
  }

  void _exitWorld() {
    _world?.resetExpanded();
    _world?.deactivate();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    if (mounted) {
      setState(() {
        _worldMode = false;
        _worldExpanded = false;
      });
    }
  }

  /// زر «الوكلاء» بجانب زر المخ: يدخل العالم إن لم نكن فيه ويفتح لوحة الوكلاء.
  void _openAgents() {
    if (!_worldMode) _enterWorld();
    _world?.openAgents();
  }

  final TextEditingController _input = TextEditingController();

  // اختيار المزود/النموذج (محفوظ على هذا الجهاز؛ null = الافتراضي) والمرفقات
  // المختارة قبل الإرسال.
  final ModelSelectionStore _modelStore = ModelSelectionStore();
  ChatModelCatalog? _modelCatalog;
  ModelSelection? _modelSelection;
  final List<PendingAttachment> _attachments = [];
  bool _uploadingAttachments = false;
  double _attachmentUploadProgress = 0;
  final ScrollController _scroll = ScrollController();
  final List<ChatMessage> _messages = [];

  AgentState _state = AgentState.idle;
  int _languageIndex = 0;
  bool _handsFree = false;
  bool _aiSeesMe = true;
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  List<SavedConversation> _conversations = [];
  bool _loadingConversations = false;
  String? _conversationsError;
  bool _syncing = false;

  // الصفحة المفتوحة حاليًا في لوحة «مخ الوكيل»؛ null تعني قائمة التنقل.
  _BrainPage? _brainPage;

  // حالة قسم «الذكريات» داخل لوحة «مخ الوكيل» (تُجلب عبر ChatApi الحالي).
  List<SavedMemory> _memories = [];
  bool _loadingMemories = false;
  String? _memoriesError;

  // حالة قسم «المعرفة»: قراءة فقط من مستودع Knowledge الموجود في العقل.
  // اتصال واحد مشترك بقاعدة العقل لقسمي المعرفة والتجارب.
  final BrainStorage _brainStorage = BrainStorage();

  // ذكريات الهاتف (B122): تُقرأ من MemoryRepository الحالي فوق اتصال العقل
  // المشترك نفسه، وتُعرض في قسم «الذكريات» مع ذكريات الخادم. حالتها وأخطاؤها
  // مستقلة عن الخادم كي لا يخفي فشلُ أحدهما بياناتِ الآخر.
  /// التعلم المحلي من المحادثة (B125): بعد كل رد، وبحسب إعداد التعلم
  /// التلقائي فقط، وبسياسة EXTRACT (لا تُحفظ المحادثة)، وبلا تكرار مع الخادم.
  ///
  /// C4: إعداد التعلم المحلي محفوظ على الجهاز ([_localLearning]) ولا يُقرأ من
  /// الخادم؛ وتعذّر قراءة الخادم أو بياناته لا يمنع التعلم المحلي.
  final LocalLearningState _localLearning = LocalLearningState();

  late final ConversationLearningCoordinator _conversationLearner =
      ConversationLearningCoordinator(
    storage: _brainStorage,
    isAutoLearnEnabled: _localLearning.readAutoLearn,
    readServerSnapshot: _readServerLearningSnapshot,
    localState: _localLearning,
    isAlive: () => mounted,
  );

  /// قائمة التعلم المؤجلة (C5A): الأسئلة التي عجز العقل المحلي عنها، بسياقها
  /// وسبب العجز. ملف محلي خارج قاعدة العقل؛ ليست معرفة ولا تحمل إجابات،
  /// ولا تُسجَّل إلا والتعلم التلقائي المحلي مفعّل.
  final DeferredLearningQueue _deferredQueue = DeferredLearningQueue();

  late final DeferredLearningRecorder _deferredRecorder =
      DeferredLearningRecorder(
    queue: _deferredQueue,
    isAutoLearnEnabled: _localLearning.readAutoLearn,
  );

  /// C5B4: مزامنة القائمة المؤجلة مع الخادم. **موافقة مستقلة** عن مزامنة
  /// المحادثات (ملف آخر)، وتفشل مغلقة: بلا موافقة صريحة لا يُقرأ شيء للإرسال
  /// ولا يُفتح اتصال. ليست معرفة ولا إجابات؛ والخادم يحفظها بمعرّفها بلا تكرار.
  final SyncConsentStore _deferredConsent =
      SyncConsentStore(fileName: SyncConsentStore.deferredFileName);
  SyncConsent _deferredConsentState = SyncConsent.unasked;
  bool _deferredConsentPrompted = false;

  late final DeferredLearningSync _deferredSync = DeferredLearningSync(
    queue: _deferredQueue,
    isAllowed: _deferredConsent.isGranted,
    send: _api.syncDeferredQuestions,
    isNetworkFailure: ChatApi.isServerUnreachable,
  );

  /// استرجاع العقل المحلي في المحادثة (B126): يبحث محلياً بـBrainSearchService
  /// الموجود (يعمل دون إنترنت)، وبوابة الخصوصية وحدها تحدد ما يخرج من الجهاز.
  /// المنفَّذة الآن تمنع الإرسال دائماً: لا إعداد خصوصية معتمداً في المشروع.
  late final ConversationBrainContext _brainContext = ConversationBrainContext(
    retriever: ConversationBrainRetriever(storage: _brainStorage),
    policy: const DenyAllBrainContextSharing(),
  );

  // C48/C54: central request facade. It delegates the actual answer to the
  // existing ChatApi/Groq/Render path below; the current privacy policy remains
  // deny-all for local context sharing, so this integration cannot leak Brain data.
  final NasiyahSelfEvolutionCore _evolutionCore = NasiyahSelfEvolutionCore();

  /// مهمة a1: نموذج إدريسي المحلي (أوزان ومفردات على الهاتف). يعمل دون إنترنت
  /// ولا يرسل أي بيانات؛ يُحمَّل مرة واحدة ويُقدَّم دائماً (ولو كمُركِّب حتمي فقط).
  final IdrisiRuntimeHost _idrisi = IdrisiRuntimeHost();
  UnifiedBrain get _unifiedBrain => _createUnifiedBrain();

  UnifiedBrain _createUnifiedBrain() {
    try {
      // Reuse the exact shared BrainDatabase connection and repositories used
      // by the existing panels. This is lazy: _prepareBrainContext initializes
      // storage before the first chat turn reaches this factory.
      final db = _brainStorage.database;
      final experienceRepository = ExperienceRepository(db);
      final knowledgeRepository = KnowledgeRepository(db);
      final search = BrainSearchService(db);
      final learning = ExperienceLearningEngine(
        experiences: experienceRepository,
        knowledge: knowledgeRepository,
        search: search,
      );
      final skillEngine = SkillsEngine(
        skills: SkillRepository(db),
        experiences: experienceRepository,
        search: search,
      );
      return UnifiedBrain(
        conversationContext: _brainContext,
        brainContext: BrainContextAdapter(
          memories: _memoryReader,
          experiences: _experienceReader,
          skills: _skillReader,
        ),
        knowledge: KnowledgeAdapter(reader: _knowledgeReader, search: search),
        experiences: ExperienceLearningAdapter(learning),
        skillsMethods: SkillMethodAdapter(
          skills: skillEngine,
          methods: MethodDirectory(library: _methodLibrary),
        ),
        voice: VoiceAdapter(_voice),
        evolutionCore: _evolutionCore,
        localRuntime: _idrisi.runtimeOrFallback,
      );
    } on Object {
      // Keep the existing remote chat operational if local storage is absent.
      return UnifiedBrain(
        conversationContext: _brainContext,
        voice: VoiceAdapter(_voice),
        evolutionCore: _evolutionCore,
        localRuntime: _idrisi.runtimeOrFallback,
      );
    }
  }

  late final MemoryReader _memoryReader = MemoryReader(storage: _brainStorage);
  MemorySnapshot? _phoneMemories;
  bool _loadingPhoneMemories = false;
  String? _phoneMemoriesError;
  bool _phoneMemoriesReloadRequested = false;

  late final KnowledgeReader _knowledgeReader =
      KnowledgeReader(storage: _brainStorage);
  KnowledgeSnapshot? _knowledge;
  bool _loadingKnowledge = false;
  String? _knowledgeError;

  // حالة قسم «التجارب»: قراءة فقط من مستودع Experiences ومحرك التعلم.
  late final ExperienceReader _experienceReader =
      ExperienceReader(storage: _brainStorage);
  ExperienceSnapshot? _experiences;
  bool _loadingExperiences = false;
  String? _experiencesError;
  bool _experiencesReloadRequested = false;

  // تجارب الخادم (B123): تُجلب عبر ChatApi الحالي (`GET /experiences`) وتُعرض
  // مع تجارب الهاتف في قسم «التجارب» نفسه. حالتها وأخطاؤها مستقلة عن الهاتف
  // كي لا يخفي انقطاع الإنترنت تجارب الهاتف، ولا يخفي خطأ الهاتف تجارب الخادم.
  // عند فشل التحديث تبقى آخر قائمة خادم ناجحة معروضة مع رسالة الخطأ.
  List<SavedExperience> _serverExperiences = [];
  bool _serverExperiencesLoaded = false;
  bool _loadingServerExperiences = false;
  String? _serverExperiencesError;

  // حالة قسم «المهارات»: قراءة فقط من مستودع Skills ومحرك المهارات.
  late final SkillReader _skillReader = SkillReader(storage: _brainStorage);
  SkillSnapshot? _skills;
  bool _loadingSkills = false;
  String? _skillsError;
  bool _skillsReloadRequested = false;

  // مهارات الخادم (B124): تُجلب عبر ChatApi الحالي (`GET /skills`) وتُعرض مع
  // مهارات الهاتف في قسم «المهارات» نفسه. حالتها وأخطاؤها مستقلة عن الهاتف كي
  // لا يمنع انقطاع الخادم عرض المهارات المحلية، ولا يخفي خطأ الهاتف مهارات
  // الخادم. عند فشل التحديث تبقى آخر قائمة خادم ناجحة معروضة مع رسالة الخطأ.
  List<SavedSkill> _serverSkills = [];
  bool _serverSkillsLoaded = false;
  bool _loadingServerSkills = false;
  String? _serverSkillsError;

  // تفاصيل مهارات الخادم (الإصدارات والتشغيلات...) تُجلب عند فتح المهارة فقط
  // وتُحفظ في الذاكرة بمعرّف الخادم العددي؛ لا تُكتب في أي قاعدة.
  final Map<int, ServerSkillDetail> _serverSkillDetails = {};
  final Set<int> _loadingServerSkillDetails = <int>{};

  // تعطيل المعلومات (B120): خدمة فوق مستودعات العقل الحالية نفسها (اتصال
  // واحد مشترك)، ومجموعة تمنع تكرار الضغط على المعلومة نفسها أثناء الحفظ.
  late final BrainItemDisabler _itemDisabler =
      BrainItemDisabler(storage: _brainStorage);
  final Set<String> _togglingItems = <String>{};

  // منسّق التعطيل بين الهاتف والخادم (B127B1): السجل الموجود نفسه، مع تفعيل
  // قدرة الخادم على تغيير الحالة. المفاتيح `<النوع>:<معرّف الخادم>`.
  late final BrainPendingStateLog _pendingLog = BrainPendingStateLog(
    store: FileBrainPendingStore(),
    serverSupportsStateChange: true,
  );
  late final BrainStateCoordinator _stateCoordinator = BrainStateCoordinator(
    disabler: _itemDisabler,
    log: _pendingLog,
    server: ChatApiStateSender(_api),
    tombstones: _tombstones,
  );

  // أساس الحذف النهائي (B128A): أثر الحذف الدائم (ملف JSON بالنمط نفسه، لا
  // قاعدة جديدة) وخدمة تسجيل الطلب فوق المنسّق والمنفّذ الموجودين.
  late final BrainDeletionTombstoneLog _tombstones = BrainDeletionTombstoneLog(
    store: FileBrainDeletionTombstoneStore(),
  );
  late final BrainIdentityLinker _identityLinker = BrainIdentityLinker(
    storage: _brainStorage,
    deletedCheck: (kind, refs, sharedId) =>
        _tombstones.isDeleted(kind, refs: refs, sharedId: sharedId),
  );
  late final BrainDeletionRequestService _deletionService =
      BrainDeletionRequestService(
    tombstones: _tombstones,
    coordinator: _stateCoordinator,
    phone: BrainItemPurgerGateway(_itemPurger),
    linkReader: _identityLinker.readLink,
    phoneCopyLookup: _identityLinker.phoneCopiesClaiming,
    backupRemover: (kind, {serverId, sharedId}) => _backup.removeDeletedItem(
        kind,
        serverId: serverId,
        sharedId: sharedId),
  );
  // آخر حالة معروفة لعناصر الخادم من السجل نفسه (B127B2)، بمفتاح
  // `<النوع>:<معرّف الخادم>`؛ لا مخزن جديد.
  Map<String, BrainServerItemState> _serverStates = const {};

  // الحذف النهائي (B121): خدمة فوق المستودعات الحالية نفسها (لا نظام حذف
  // مكرر)، ومجموعة تمنع تكرار الضغط أثناء التنفيذ.
  late final BrainItemPurger _itemPurger =
      BrainItemPurger(storage: _brainStorage);
  final Set<String> _purgingItems = <String>{};

  // حالة قسم «سجل التعلم»: أحداث مشتقة من المعرفة والتجارب والمهارات
  // الموجودة (قراءة فقط)، مع بحث وتصفية على الجهاز.
  static const int _learningPageSize = 50;
  /// مكتبة الأساليب (C3): تعيد استخدام قاعدة العقل ومستودعاتها وخدمة الحذف
  /// الموحّدة نفسها؛ السجل ملف JSON منفصل، والبحث/الشرح/الامتحان عبر الخادم.
  late final MethodLibrary _methodLibrary = MethodLibrary(
    registry: FileMethodRegistryStore(),
    storage: _brainStorage,
    remote: ChatApiMethodRemote(_api),
    purge: (kind, id) async {
      await _deletionService.request(BrainDisableKind.values.byName(kind.name),
          phoneId: id);
    },
  );

  late final LearningLogReader _learningReader =
      LearningLogReader(storage: _brainStorage);
  final TextEditingController _learningSearch = TextEditingController();
  LearningLogSnapshot? _learning;
  bool _loadingLearning = false;
  String? _learningError;
  LearningEventKind? _learningKind;
  DateTimeRange? _learningRange;
  int _learningShown = _learningPageSize;

  /// منسق التعلم الموحد: يربط مسارات التعلم الحالية بقاعدة العقل المشتركة.
  late final LearningHub _learningHub = LearningHub(
    storage: _brainStorage,
    isAutoLearnEnabled: _localLearning.readAutoLearn,
    readServerSnapshot: _readServerLearningSnapshot,
    sendDeferredItems: _api.syncDeferredQuestions,
    localState: _localLearning,
  );

  // حالة قسم «إعدادات التعلم»: الإعداد محفوظ على الخادم ويُطبَّق هناك فعلياً
  // على اكتساب المعلومات الجديدة (محرك learn_from_turn الحالي).
  LearningSettingsState? _learningSettings;
  bool _loadingLearningSettings = false;
  bool _savingLearningSettings = false;
  String? _learningSettingsError;

  String? _conversationId;

  String _heard = '';
  String _partial = '';
  bool _submitted = false;
  Timer? _statusGrace;

  VoiceLanguage get _language => voiceLanguages[_languageIndex];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _avatar.tracking.addListener(_onTrackingChanged);
    unawaited(_idrisi.ensureReady());
    unawaited(_startup());
    unawaited(_flushPendingStateChanges());
    unawaited(_warmUpVoice());
    unawaited(_loadModelChoices());
  }

  /// Prepares the recognizer and its locale list before the first mic press,
  /// only if the microphone permission is already granted (no prompt here).
  Future<void> _warmUpVoice() async {
    try {
      if (!await Permission.microphone.isGranted) return;
      await _voice.warmUp(
        onStatus: _onSpeechStatus,
        onError: _onSpeechError,
      );
    } catch (_) {}
  }

  // ------------------------------------------------ on-device backup

  /// Shows the phone's own copy of the conversations immediately (so the
  /// side panel is never empty after reopening the app), then syncs with
  /// the server in the background.
  Future<void> _startup() async {
    await _backup.load();
    if (!mounted) return;
    final consent = await _syncConsent.read();
    final deferredConsent = await _deferredConsent.read();
    final brainConsent = await _brainItemsConsent.read();
    if (!mounted) return;
    setState(() {
      _conversations = _backup.conversations();
      _syncConsentState = consent;
      _brainItemsConsentState = brainConsent;
      _deferredConsentState = deferredConsent;
    });
    _syncScheduler.request(SyncTrigger.startup);
  }

  /// طلب مزامنة من أي مكان في الشاشة. المجدول (C5B3) يضمن محاولة واحدة جارية
  /// وإعادة المحاولة بتراجع عند فشل الشبكة، فلا يُنادى المنفّذ مباشرة.
  Future<void> _syncWithServer() async {
    _syncScheduler.request(SyncTrigger.manual);
  }

  /// منفّذ المزامنة (يستدعيه [SyncScheduler] فقط): 1) طلبات الحذف المعلّقة،
  /// 2) إن وافق المستخدم: أعطِ الخادم ما فقده وما لم يصله من رسائل معلّقة،
  /// 3) انسخ منه ما هو جديد. فشل الخادم صامت لأن نسخة الهاتف تبقى صالحة.
  ///
  /// يعيد [SyncOutcome.retryLater] فقط حين فشل **الرفع** بسبب الشبكة/الخادم
  /// (انقطاع، مهلة، 5xx): عندها ما زال في الهاتف ما لم يصل. أي فشل آخر (رفض
  /// الخادم، سجل حذف غير مقروء، فشل السحب وحده) لا يُعاد تلقائياً؛ يُعاد عند
  /// الإطلاق التالي (بدء، استئناف، طلب).
  Future<SyncOutcome> _runSync(SyncTrigger trigger) async {
    if (!mounted) return SyncOutcome.done;
    if (_syncing) return SyncOutcome.done;
    _syncing = true;
    var uploadFailedOnNetwork = false;
    try {
      try {
        // B128A2: أولاً أعد إرسال طلبات الحذف المعلّقة (بالتحقق من تأكيد
        // الخادم) قبل أي استعادة أو سحب؛ ولا تستعيد الاستعادة شيئاً محذوفاً.
        await _flushPendingStateChanges();

        // C5B3: لا رفع دون موافقة صريحة. الرفض = كل شيء يبقى محلياً، ويستمر
        // السحب (لا يرسل شيئاً).
        // C5B5: موافقتان مستقلتان (محادثات / ذكريات وتجارب ومهارات) تُحسمان كلٌّ
        // على حدة، ويُنادى الرفع إن وُجدت إحداهما؛ والبوابات داخل LocalBackup
        // هي التي تقرر ما يخرج فعلاً.
        final conversationsAllowed = await _resolveSyncConsent();
        final brainAllowed = await _resolveBrainItemsConsent();
        if (conversationsAllowed || brainAllowed) {
          try {
            await _backup.restoreMissing(_api);
          } catch (e) {
            uploadFailedOnNetwork = ChatApi.isServerUnreachable(e);
            rethrow;
          }
        }
        await _backup.pull(_api);
        if (mounted) {
          setState(() => _conversations = _backup.conversations());
        }
      } catch (_) {
        // Offline or server waking up: the scheduler retries only when
        // messages are still waiting to be delivered.
      }

      // C5B4: الأسئلة المؤجلة خطوة مستقلة: فشل المحادثات لا يمنعها ولا العكس.
      final deferredFailedOnNetwork = await _syncDeferredQuestions(trigger);
      return (uploadFailedOnNetwork || deferredFailedOnNetwork)
          ? SyncOutcome.retryLater
          : SyncOutcome.done;
    } finally {
      _syncing = false;
    }
  }

  /// يزامن قائمة التعلم المؤجلة (C5B4). لا يرمي. يعيد true فقط إن فشل
  /// **الإرسال** بسبب الشبكة/الخادم وبقي ما لم يصل (فيعيد المجدول المحاولة
  /// بتراجع). السؤال عن الموافقة مرة واحدة فقط، عند البدء وحده، ولا يُسأل من
  /// لا شيء عنده ليُرسل.
  Future<bool> _syncDeferredQuestions(SyncTrigger trigger) async {
    try {
      final allowed = await _resolveDeferredConsent(
        mayPrompt: trigger == SyncTrigger.startup,
      );
      if (!allowed) return false;
      final report = await _deferredSync.sync();
      return report.shouldRetry;
    } catch (_) {
      return false;
    }
  }

  /// هل يجوز إرسال الأسئلة المؤجلة؟ (موافقة صريحة منفصلة.)
  Future<bool> _resolveDeferredConsent({required bool mayPrompt}) async {
    final current = await _deferredConsent.read();
    if (mounted && current != _deferredConsentState) {
      setState(() => _deferredConsentState = current);
    }
    if (current == SyncConsent.granted) return true;
    if (current == SyncConsent.declined) return false;
    if (!mayPrompt || !mounted) return false;
    if (_deferredConsentPrompted) return false;
    if (await _deferredSync.sendableCount() == 0 || !mounted) return false;
    _deferredConsentPrompted = true;

    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return false;
    final answer = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: IdriciColors.surface,
        title: const Text('إرسال أسئلتك المؤجلة إلى الخادم؟'),
        content: const Text(
          'عجز عقل الهاتف عن الإجابة عن بعض أسئلتك، فحفظها التطبيق على '
          'هاتفك لتُتعلَّم لاحقاً. إن وافقت أُرسل إلى الخادم نصّ كل سؤال '
          'وسياقه القصير وسبب العجز عنه.\n\n'
          'هذه ليست إجابات ولا معرفة مكتسبة، ولا يُحفظ معها أي جواب. إن '
          'رفضت فلن يُرسل شيء وتبقى على هاتفك فقط. ويمكنك تغيير اختيارك في '
          'أي وقت من قائمة المحادثات.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('رفض'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('موافقة'),
          ),
        ],
      ),
    );
    if (answer == null) return false; // لم يختر: لا موافقة ولا رفض محفوظ.
    final choice = answer ? SyncConsent.granted : SyncConsent.declined;
    await _deferredConsent.write(choice);
    if (mounted) setState(() => _deferredConsentState = choice);
    return answer;
  }

  /// مفتاح قائمة المحادثات: تغيير قرار إرسال الأسئلة المؤجلة في أي وقت.
  Future<void> _setDeferredConsent(bool on) async {
    final choice = on ? SyncConsent.granted : SyncConsent.declined;
    await _deferredConsent.write(choice);
    if (!mounted) return;
    setState(() => _deferredConsentState = choice);
    if (on) {
      _syncScheduler.request(SyncTrigger.manual);
    } else {
      _showSnack('أُوقف إرسال الأسئلة المؤجلة. أسئلتك باقية على الهاتف فقط.');
    }
  }

  /// يطلب مزامنة إن كان هناك ما سيُرسل فعلاً (موافقة + أسئلة معلّقة). يُنادى
  /// بعد تسجيل سؤال جديد وبعد نجاح اتصال بالخادم (دليل على عودته).
  Future<void> _requestDeferredSyncIfPending(SyncTrigger trigger) async {
    try {
      if (await _deferredSync.hasWorkToDo() && mounted) {
        _syncScheduler.request(trigger);
      }
    } catch (_) {}
  }

  /// هل يجوز إرسال المحادثات المحفوظة؟ يسأل المستخدم مرة واحدة فقط إن لم
  /// يُسأل وكان عند الهاتف ما قد يُرسل؛ ولا يُسأل من لا شيء عنده.
  Future<bool> _resolveSyncConsent() async {
    final current = await _syncConsent.read();
    if (mounted && current != _syncConsentState) {
      setState(() => _syncConsentState = current);
    }
    if (current == SyncConsent.granted) return true;
    if (current == SyncConsent.declined) return false;
    if (!_backup.hasUploadableConversations || !mounted) return false;
    // سُئل في هذه الجلسة ولم يجب (أغلق الحوار): لا نكرر السؤال حتى الجلسة التالية.
    if (_syncConsentPrompted) return false;
    _syncConsentPrompted = true;

    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return false;
    final answer = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: IdriciColors.surface,
        title: const Text('إرسال محادثاتك المحفوظة إلى الخادم؟'),
        content: const Text(
          'محادثاتك ورسائلك محفوظة على هذا الهاتف. للمزامنة يمكن للتطبيق '
          'إرسال ما فقده الخادم وما كتبته دون اتصال إلى الخادم.\n\n'
          'إن رفضت فلن يُرسل شيء، وتبقى كل بياناتك على هاتفك فقط. '
          'ويمكنك تغيير اختيارك في أي وقت من قائمة المحادثات.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('رفض'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('موافقة'),
          ),
        ],
      ),
    );
    if (answer == null) return false; // لم يختر: لا موافقة ولا رفض محفوظ.
    final choice = answer ? SyncConsent.granted : SyncConsent.declined;
    await _syncConsent.write(choice);
    if (mounted) setState(() => _syncConsentState = choice);
    return answer;
  }

  /// C5B5: هل يجوز إرسال الذكريات والتجارب والمهارات؟ موافقة صريحة منفصلة عن
  /// المحادثات، يُسأل عنها مرة واحدة فقط وفقط إن كان عند الهاتف شيء منها.
  Future<bool> _resolveBrainItemsConsent() async {
    final current = await _brainItemsConsent.read();
    if (mounted && current != _brainItemsConsentState) {
      setState(() => _brainItemsConsentState = current);
    }
    if (current == SyncConsent.granted) return true;
    if (current == SyncConsent.declined) return false;
    if (!_backup.hasUploadableBrainItems || !mounted) return false;
    if (_brainItemsConsentPrompted) return false;
    _brainItemsConsentPrompted = true;

    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return false;
    final answer = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: IdriciColors.surface,
        title: const Text('إرسال ذكرياتك وتجاربك ومهاراتك إلى الخادم؟'),
        content: const Text(
          'يحتفظ هاتفك بنسخة من الذكريات والتجارب والمهارات التي تعلّمها '
          'الوكيل. إن وافقت أُرسلت هذه العناصر إلى الخادم إذا وُجد خالياً '
          'منها.\n\n'
          'هذه موافقة مستقلة عن مزامنة المحادثات: لا تشمل محادثاتك ولا '
          'رسائلك. إن رفضت فلن يُرسل شيء منها وتبقى كلها على هاتفك دون '
          'فقد. ويمكنك تغيير اختيارك في أي وقت من قائمة المحادثات.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('رفض'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('موافقة'),
          ),
        ],
      ),
    );
    if (answer == null) return false; // لم يختر: لا موافقة ولا رفض محفوظ.
    final choice = answer ? SyncConsent.granted : SyncConsent.declined;
    await _brainItemsConsent.write(choice);
    if (mounted) setState(() => _brainItemsConsentState = choice);
    return answer;
  }

  /// مفتاح قائمة المحادثات: تغيير قرار إرسال الذكريات والتجارب والمهارات.
  Future<void> _setBrainItemsConsent(bool on) async {
    final choice = on ? SyncConsent.granted : SyncConsent.declined;
    await _brainItemsConsent.write(choice);
    if (!mounted) return;
    setState(() => _brainItemsConsentState = choice);
    if (on) {
      _syncScheduler.request(SyncTrigger.manual);
    } else {
      _showSnack('أُوقف إرسال الذكريات والتجارب والمهارات. هي باقية على هاتفك.');
    }
  }

  /// مفتاح قائمة المحادثات: تغيير قرار المزامنة في أي وقت.
  Future<void> _setSyncConsent(bool on) async {
    final choice = on ? SyncConsent.granted : SyncConsent.declined;
    await _syncConsent.write(choice);
    if (!mounted) return;
    setState(() => _syncConsentState = choice);
    if (on) {
      _syncScheduler.request(SyncTrigger.manual);
    } else {
      _showSnack('أُوقفت المزامنة. بياناتك باقية على الهاتف ولن يُرسل منها شيء.');
    }
  }

  /// A few seconds after a reply: picks up the automatic title and
  /// whatever the agent learned from the exchange.
  Future<void> _pullSoon() async {
    await Future<void>.delayed(const Duration(seconds: 8));
    try {
      await _backup.pull(_api);
    } catch (_) {}
  }

  @override
  void dispose() {
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    WidgetsBinding.instance.removeObserver(this);
    _syncScheduler.dispose();
    _avatar.tracking.removeListener(_onTrackingChanged);
    _avatar.stopTracking();
    _world?.dispose();
    _avatar.dispose();
    _statusGrace?.cancel();
    unawaited(_voice.dispose());
    _input.dispose();
    _scroll.dispose();
    _learningSearch.dispose();
    _brainStorage.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // C5B3: عودة التطبيق من الخلفية تطلق مزامنة (المجدول يدمج الطلبات المتقاربة).
    if (state == AppLifecycleState.resumed) {
      _syncScheduler.request(SyncTrigger.resumed);
    }
    if (_worldMode) {
      // لا رسم ولا بطارية في الخلفية؛ ويُحفظ العالم عند الإيقاف الفعلي فقط.
      // `inactive` حالة عابرة (نافذة نظام، إذن، انتقال، فتح ملف) لا تعني مغادرة العالم؛ إيقاف المحرك عندها
      // كان يجمّد الساعة ثم لا يصل `resumed` في بعض المسارات. نوقف عند paused/hidden/detached فقط.
      if (state == AppLifecycleState.resumed) {
        _world?.activate();
      } else if (state == AppLifecycleState.paused ||
          state == AppLifecycleState.hidden ||
          state == AppLifecycleState.detached) {
        _world?.deactivate();
      }
    }
    if (state != AppLifecycleState.resumed &&
        _avatar.tracking.value != TrackingStatus.off) {
      _avatar.stopTracking();
    }
  }

  void _onTrackingChanged() {
    final status = _avatar.tracking.value;
    if (status == TrackingStatus.error) {
      _showSnack(_avatar.trackingError);
    } else if (status == TrackingStatus.on && _aiSeesMe) {
      _showSnack(
        'الذكاء الاصطناعي سيرى لقطة منك مع كل رسالة. '
        'اضغط زر العين لإيقاف ذلك.',
      );
    }
  }

  void _toggleAiSeesMe() {
    setState(() => _aiSeesMe = !_aiSeesMe);
    _showSnack(
      _aiSeesMe
          ? 'الذكاء الاصطناعي يرى لقطة منك مع كل رسالة.'
          : 'لن تُرسل أي صورة. التتبع يبقى على الجهاز فقط.',
    );
  }

  void _toggleTracking() {
    if (_avatar.tracking.value == TrackingStatus.off ||
        _avatar.tracking.value == TrackingStatus.error) {
      unawaited(_avatar.startTracking());
    } else {
      _avatar.stopTracking();
    }
  }

  void _setAgent(AgentState state) {
    if (!mounted) return;
    setState(() => _state = state);
    _avatar.setState(state);
  }

  // ------------------------------------------------ model choice & files

  Future<void> _loadModelChoices() async {
    final saved = await _modelStore.read();
    if (!mounted) return;
    setState(() => _modelSelection = saved);
    await _refreshModelCatalog(notify: false);
  }

  /// يجلب النماذج الفعلية من الخادم. عند الفشل يبقى الاختيار كما هو.
  Future<ChatModelCatalog?> _refreshModelCatalog({bool notify = true}) async {
    try {
      final catalog = await _api.fetchChatModels();
      if (!mounted) return null;
      setState(() => _modelCatalog = catalog);

      final sel = _modelSelection;
      if (sel != null && sel.provider != 'idrici_local') {
        final found = catalog.find(sel.provider, sel.model);
        if (found == null || !found.available) {
          // لا نرسل نموذجاً لم يعد صالحاً، ونُعلم المستخدم بدل التبديل الصامت.
          setState(() => _modelSelection = null);
          _showSnack(
            'النموذج الذي اخترته سابقاً لم يعد متاحاً؛ '
            'استُخدم النموذج الافتراضي.',
          );
        }
      }
      return catalog;
    } catch (e) {
      if (notify) {
        _showSnack('تعذّر جلب قائمة النماذج: $e\nبقي اختيارك كما هو.');
      }
      return null;
    }
  }

  /// النموذج المعروض كمختار: اختيار المستخدم، وإلا الافتراضي من الخادم (Groq).
  ChatModelOption? get _selectedModelOption {
    final sel = _modelSelection;
    if (sel?.provider == 'idrici_local') {
      return const ChatModelOption(provider: 'idrici_local', model: 'idrici-lm',
        group: 'Idrici LM (محلي)', available: true, reason: '', isDefault: false);
    }
    final catalog = _modelCatalog;
    if (catalog == null) return null;
    if (sel != null) return catalog.find(sel.provider, sel.model);
    return catalog.defaultOption;
  }

  Future<void> _openModelMenu(BuildContext buttonContext) async {
    var catalog = _modelCatalog;
    if (catalog == null) {
      catalog = await _refreshModelCatalog() ??
          const ChatModelCatalog(models: []);
      if (!buttonContext.mounted) return;
    } else {
      // يظهر المزود المضاف حديثاً في الفتحة التالية دون انتظار الشبكة الآن.
      unawaited(_refreshModelCatalog(notify: false));
    }


    final picked = await showModelMenu(
      buttonContext,
      catalog: catalog,
      selected: _selectedModelOption,
    );
    if (picked == null || !mounted) return;

    final selection = ModelSelection(picked.provider, picked.model);
    setState(() => _modelSelection = selection);
    if (!await _modelStore.write(selection)) {
      _showSnack('تعذّر حفظ الاختيار على الجهاز؛ سيبقى طوال هذه الجلسة فقط.');
    }
    if (mounted && _attachments.any((a) => a.isImage)) _warnIfNoVision();
  }

  Widget _attachSheetTile(
    BuildContext sheetContext,
    IconData icon,
    String label,
    AttachmentSource source,
  ) {
    return ListTile(
      leading: Icon(icon, color: IdriciColors.accentDeep),
      title: Text(label),
      onTap: () => Navigator.of(sheetContext).pop(source),
    );
  }

  /// هل يحلّل النموذج المختار الصور؟ null = غير معروف (لا نمنع، والخادم يتحقق).
  bool? get _selectedModelSeesImages {
    final o = _selectedModelOption;
    if (o == null) return null;
    if (o.provider == 'idrici_local') return false;
    return o.vision;
  }

  String _noVisionMessage() {
    final o = _selectedModelOption;
    if (o?.provider == 'idrici_local') {
      return 'نموذج Idrici LM المحلي لا يقرأ المرفقات ولا يحلل الصور. '
          'اختر نموذج خادم يدعم الصور (الرؤية) لإرسالها.';
    }
    return 'النموذج «${o?.model ?? 'المختار'}» لا يدعم تحليل الصور، '
        'ولن تُرسل إليه. اختر نموذجاً يدعم الرؤية من قائمة النماذج '
        'أو أزل الصور.';
  }

  void _warnIfNoVision() {
    if (_selectedModelSeesImages == false) _showLongSnack(_noVisionMessage());
  }

  Future<void> _openAttachMenu() async {
    final source = await showModalBottomSheet<AttachmentSource>(
      context: context,
      backgroundColor: IdriciColors.raised,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(IdriciRadius.xl),
        ),
      ),
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _attachSheetTile(sheetContext, Icons.image_outlined, 'صور',
                AttachmentSource.image),
            _attachSheetTile(sheetContext, Icons.videocam_outlined, 'فيديو',
                AttachmentSource.video),
            _attachSheetTile(sheetContext, Icons.picture_as_pdf_outlined,
                'ملفات PDF', AttachmentSource.pdf),
            _attachSheetTile(sheetContext, Icons.description_outlined,
                'مستندات نصية وWord', AttachmentSource.document),
            _attachSheetTile(sheetContext, Icons.folder_zip_outlined,
                'ملفات ZIP', AttachmentSource.archive),
            _attachSheetTile(sheetContext, Icons.insert_drive_file_outlined,
                'ملفات أخرى', AttachmentSource.any),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    try {
      final result = await pickAttachments(source, _attachments);
      if (!mounted) return;
      if (result.accepted.isNotEmpty) {
        setState(() => _attachments.addAll(result.accepted));
        _showSnack('أُضيف ${result.accepted.length} مرفق؛ اضغط إرسال.');
        if (_modelSelection?.provider == 'idrici_local') {
          _showLongSnack('أُضيف المرفق، لكن Idrici LM المحلي لا يقرأ '
              'المرفقات؛ اختر نموذج خادم قبل الإرسال.');
        } else if (result.accepted.any((a) => a.isImage)) {
          _warnIfNoVision();
        }
      }
      if (result.rejected.isNotEmpty) {
        _showLongSnack(result.rejected.take(3).join('\n'));
      } else if (result.accepted.isEmpty) {
        AttachmentLog.add('pick', 'لم يُضَف شيء (تكرار أو اختيار فارغ)');
      }
    } catch (e) {
      AttachmentLog.add('pick', 'استثناء المنتقي: ${e.runtimeType}: $e');
      _showLongSnack('تعذّر اختيار الملف: $e');
    }
  }

  Widget? _buildAttachmentStrip() {
    if (_attachments.isEmpty) return null;

    return IdriciAttachmentStrip(
      items: [
        for (final a in _attachments)
          IdriciAttachmentChipData(
            name: a.name,
            detail: a.detail,
            icon: a.icon,
            thumbnail: a.isImage ? a.imageBytes : null,
            onRemove: _uploadingAttachments
                ? null
                : () => setState(() => _attachments.remove(a)),
            uploadProgress: _uploadingAttachments && a.kind == AttachmentKind.archive && _attachmentUploadProgress < 1
                ? _attachmentUploadProgress : null,
            uploadComplete: a.kind == AttachmentKind.archive && _attachmentUploadProgress >= 1,
          ),
      ],
      uploadLabel: _uploadingAttachments
          ? 'جارٍ رفع ${_attachments.length} مرفق...'
          : null,
    );
  }

  /// موافقة صريحة قبل خروج محتوى الملفات من الهاتف (في كل إرسال).
  Future<bool> _confirmAttachmentUpload(List<PendingAttachment> files) async {
    final option = _selectedModelOption;
    final target = option == null
        ? 'مزود الذكاء الاصطناعي المُعدّ في الخادم'
        : '${option.group} (${option.model})';

    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('إرسال المرفقات'),
        content: Text(
          'سيُرسل محتوى ${files.length} ملف(ات) إلى خادم Idrici ثم إلى '
          '$target لتحليلها. الخادم لا يحفظ الملفات بعد المعالجة، لكن '
          'محتواها يغادر هاتفك. هل توافق؟',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('موافق وإرسال'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  void _showLongSnack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), duration: const Duration(seconds: 9)),
      );
  }

  void _showSnack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  // ------------------------------------------------ voice input

  Future<void> _onMicPressed() async {
    switch (_state) {
      case AgentState.thinking:
        return;
      case AgentState.listening:
        await _voice.stopListening();
        return;
      case AgentState.speaking:
        await _voice.stopSpeaking();
        _setAgent(AgentState.idle);
        return;
      case AgentState.idle:
        await _startListening();
        return;
    }
  }

  Future<void> _startListening() async {
    if (_state != AgentState.idle) return;

    try {
      var mic = await Permission.microphone.status;
      if (!mic.isGranted) mic = await Permission.microphone.request();
      if (!mic.isGranted) {
        _showSnack(
          mic.isPermanentlyDenied
              ? 'إذن الميكروفون مرفوض. فعّله من إعدادات التطبيق.'
              : 'يلزم السماح باستخدام الميكروفون.',
        );
        if (mic.isPermanentlyDenied) {
          unawaited(openAppSettings());
        }
        return;
      }
    } catch (_) {
      _showSnack('تعذر طلب إذن الميكروفون.');
      return;
    }

    final ready = await _voice.initSpeech(
      onStatus: _onSpeechStatus,
      onError: _onSpeechError,
    );

    if (!ready) {
      _showSnack('التعرف على الصوت غير متاح. تحقق من إذن الميكروفون.');
      return;
    }

    // A session left over from before would make this one fail or hang. Done
    // while idle, so its late status events are ignored.
    if (_voice.isListening) {
      await _voice.cancelListening();
      if (!mounted || _state != AgentState.idle) return;
    }

    _statusGrace?.cancel();
    _heard = '';
    _submitted = false;
    if (mounted) setState(() => _partial = '');
    _setAgent(AgentState.listening);

    try {
      await _voice.listen(
        language: _language,
        onText: (text, isFinal) {
          if (_state != AgentState.listening) return;
          _heard = text;
          if (mounted) setState(() => _partial = text);
          if (isFinal) {
            _submitHeard();
          } else if (text.trim().isNotEmpty) {
            _statusGrace?.cancel();
          }
        },
        onLevel: _avatar.setLevel,
        onSessionTimeout: _onSpeechStuck,
      );
    } catch (_) {
      _statusGrace?.cancel();
      _setAgent(AgentState.idle);
      _showSnack('تعذر بدء الاستماع.');
    }
  }

  void _onSpeechStatus(String status) {
    if (!mounted || _state != AgentState.listening) return;
    if (status == 'done') {
      _submitHeard();
    } else if (status == 'notListening') {
      // On some devices this arrives before the final result, which a slow
      // (online) recognizer can deliver a few seconds later: wait for it
      // instead of sending the partial words. A final result submits at once,
      // and new words cancel this wait.
      _statusGrace?.cancel();
      _statusGrace = Timer(const Duration(seconds: 4), () {
        if (mounted && _state == AgentState.listening) _submitHeard();
      });
    }
  }

  /// The recognizer neither finished nor failed (stuck session). It was already
  /// released by VoiceService; keep whatever was heard.
  void _onSpeechStuck() {
    if (!mounted || _state != AgentState.listening) return;
    final hadText = _heard.trim().isNotEmpty;
    _submitHeard();
    if (!hadText) {
      _showSnack('لم يصلني صوت. حاول مرة أخرى.');
    }
  }

  void _onSpeechError(String message) {
    if (!mounted || _state != AgentState.listening) return;

    final quiet = message == 'error_no_match' ||
        message == 'error_speech_timeout';

    // Keep text that was already heard instead of losing it with the error.
    final hadText = _heard.trim().isNotEmpty;
    if (hadText) {
      _submitHeard();
      return;
    }

    _statusGrace?.cancel();
    _submitted = true;
    if (mounted) setState(() => _partial = '');
    _setAgent(AgentState.idle);

    if (!quiet) {
      // Make sure the recognizer is released so the next press starts clean.
      unawaited(_voice.cancelListening());
      _showSnack('تعذر التعرف على الصوت ($message).');
    }
  }

  void _submitHeard() {
    if (_submitted) return;
    _submitted = true;
    _statusGrace?.cancel();

    final text = _heard.trim();
    if (mounted) setState(() => _partial = '');

    if (text.isEmpty) {
      _setAgent(AgentState.idle);
      return;
    }

    unawaited(_sendText(text, fromVoice: true));
  }

  // ------------------------------------------------ chat

  Future<void> _sendTyped() async {
    final typed = _input.text.trim();
    final files = List<PendingAttachment>.of(_attachments);
    if ((typed.isEmpty && files.isEmpty) || _state == AgentState.thinking) {
      return;
    }

    // صور إلى نموذج لا يراها: تنبيه واضح قبل الإرسال، والمرفقات والنص باقيان.
    if (files.any((a) => a.isImage) && _selectedModelSeesImages == false) {
      _showLongSnack(_noVisionMessage());
      return;
    }
    if (files.isNotEmpty && _modelSelection?.provider == 'idrici_local') {
      _showLongSnack('Idrici LM المحلي لا يقرأ المرفقات. اختر نموذج خادم '
          'من زر النماذج ثم أعد الإرسال؛ مرفقاتك محفوظة.');
      return;
    }

    // لا يخرج ملف من الهاتف دون موافقة صريحة؛ الرفض يُبقي النص والمرفقات.
    if (files.isNotEmpty && !await _confirmAttachmentUpload(files)) return;
    if (!mounted) return;

    final text = typed.isEmpty ? 'اقرأ المرفقات وحلّلها ولخّص محتواها.' : typed;

    _input.clear();
    _submitted = true;

    if (_state == AgentState.listening) {
      await _voice.cancelListening();
    }
    if (_state == AgentState.speaking) {
      await _voice.stopSpeaking();
    }

    await _sendText(text, attachments: files, restoreText: typed);
  }

  Future<void> _sendText(
    String text, {
    bool fromVoice = false,
    List<PendingAttachment> attachments = const [],
    String restoreText = '',
  }) async {
    if (_state == AgentState.thinking) return;

    final hasFiles = attachments.isNotEmpty;
    final modelChoice = _modelSelection;
    final noteLines = <String>[];

    // العالم الافتراضي: Nemo يتوقف ليستمع. لا عقل منفصل؛ الرد من النظام نفسه.
    if (_worldMode) _world?.nemoCall();

    final previous = List<ChatMessage>.of(_messages);

    // C5A: ما استرجعه العقل المحلي لهذا الدور، وهل سُجّل السؤال في القائمة
    // المؤجلة (مرة واحدة لكل دور ولو تلاه خطأ لاحق).
    BrainContextTurn? brainTurn;
    var deferredNoted = false;
    ChatMessage? sentMessage;
    var delivered = false;
    var bubbleImages = const <MessageImage>[];

    try {
      final image =
          _aiSeesMe ? await _avatar.captureFrame() : null;

      if (!mounted) return;

      // لا نقرأ الملفات إلى الذاكرة هنا؛ ChatApi يرسلها تدريجياً من القرص.
      if (hasFiles) {
        setState(() {
          _uploadingAttachments = true;
          _attachmentUploadProgress = 0;
        });
      }

      // Create a persistent conversation when needed.
      String conversationId = _conversationId ?? '';

      if (conversationId.isEmpty) {
        conversationId = await _newConversationId();
        _conversationId = conversationId;
      }

      if (!mounted) return;

      // معاينات حقيقية لصور المرفقات داخل فقاعة المستخدم (لا اسم ملف فقط).
      if (hasFiles) bubbleImages = await ChatImageStore.previewsFor(attachments);
      if (!mounted) return;
      final otherNames =
          attachments.where((a) => !a.isImage).map((a) => a.name).toList();
      final userMessage = ChatMessage(
        'user',
        otherNames.isEmpty ? text : '$text\n📎 ${otherNames.join('، ')}',
        withImage: image != null,
        images: bubbleImages,
      );
      sentMessage = userMessage;
      setState(() => _messages.add(userMessage));

      _setAgent(AgentState.thinking);
      _scrollToBottom();

      // B126: استرجاع محلي ذو صلة برسالة المستخدم قبل الإرسال. لا يعتمد على
      // الشبكة، ولا يرمي، ولا يؤخر الرد بخطأ؛ وما يخرج منه تحدده البوابة.
      final brain = await _prepareBrainContext(conversationId, text, previous);
      brainTurn = brain;

      // a1: النموذج المحلي جاهز قبل أول رد؛ لا يرمي (يعود لمُركِّب حتمي عند الفشل).
      await _idrisi.ensureReady();
      // إن لم يتمكن الهاتف من إنشاء المحادثة على الخادم قبل لحظات فالخادم غير
      // متاح غالباً: نقصّر الانتظار (لا نترك المستخدم 90 ثانية) ثم نجيب محلياً.
      final serverProbablyDown = LocalConversationId.isLocal(conversationId);

      // C54: central orchestration now wraps the same ChatApi request. The
      // response provider is still the existing Groq/Render endpoint; the
      // privacy-gated wire payload is passed through unchanged.
      final brainResponse = await _unifiedBrain.handle(
        BrainRequest(
          prompt: text,
          forceLocalOnly: modelChoice?.provider == 'idrici_local',
          useLocalContext: true,
          shareContextWithRemote: false,
          preparedContext: brain,
          worldLifeWire: await _worldLife.wireFor(text),
          history: [
            for (final m in previous)
              if (!m.isError && !m.isPending && m.text.trim().isNotEmpty)
                PromptTurn(m.role == 'user' ? 'u' : 'b', m.text),
          ],
        ),
        // عند تعذر الخادم (انقطاع/نوم/5xx/مهلة) يجيب النموذج المحلي ويُعرض الرد.
        // الرد المحلي لا يقرأ الملفات: مع المرفقات يظهر الخطأ بدل ردّ مضلّل.
        localFallbackWhen: (e) =>
            !hasFiles &&
            (ChatApi.isServerUnreachable(e) || e is TimeoutException),
        remoteResponder: modelChoice?.provider == 'idrici_local' ? null : (envelope) async {
          try {
            final attempt = _api.send(
              text,
              previous,
              imageBase64: image,
              fromVoice: fromVoice,
              conversationId: conversationId,
              localContext: envelope.localContextWire.isEmpty
                  ? null
                  : envelope.localContextWire,
              provider: modelChoice?.provider,
              model: modelChoice?.model,
              attachments: hasFiles ? attachments : null,
              onNotes: noteLines.addAll,
              onUploadProgress: (p) { if (mounted) setState(() => _attachmentUploadProgress = p.clamp(0.0, 1.0).toDouble()); },
            );
            return await (serverProbablyDown && !hasFiles
                ? attempt.timeout(const Duration(seconds: 20))
                : attempt);
          } catch (e) {
            if (!ChatApi.isConversationMissing(e)) rethrow;

            // The server lost its database (e.g. it restarted). Restore the
            // existing conversation and retry the same provider request.
            final restored = await _backup.restoreConversation(_api, conversationId);
            if (!restored) {
              final created = await _api.createConversation();
              conversationId = created.id;
              _conversationId = conversationId;
            }
            return _api.send(
              text,
              previous,
              imageBase64: image,
              fromVoice: fromVoice,
              conversationId: conversationId,
              localContext: envelope.localContextWire.isEmpty
                  ? null
                  : envelope.localContextWire,
              provider: modelChoice?.provider,
              model: modelChoice?.model,
              attachments: hasFiles ? attachments : null,
              onNotes: noteLines.addAll,
              onUploadProgress: (p) { if (mounted) setState(() => _attachmentUploadProgress = p.clamp(0.0, 1.0).toDouble()); },
            );
          }
        },
      );
      final reply = brainResponse.text;
      delivered = true;

      if (!mounted) return;

      if (hasFiles) {
        // نجح الإرسال: تُزال المرفقات التي أُرسلت فقط.
        setState(() {
          _attachments.removeWhere(attachments.contains);
          _uploadingAttachments = false;
          _attachmentUploadProgress = 1;
        });
        if (noteLines.isNotEmpty) {
          _showLongSnack(noteLines.take(4).join('\n'));
        }
      } else if (noteLines.isNotEmpty) {
        _showLongSnack(noteLines.take(3).join('\n'));
      }

      // a1: true عندما فشل الخادم فأجاب النموذج المحلي. المحادثة تُحفظ على الهاتف
      // كالمعتاد (recordTurn) وتصعد إلى الخادم لاحقاً بموافقة المستخدم عبر المزامنة.
      final answeredLocally = brainResponse.usedLocalFallback;
      _backup.recordTurn(conversationId, text, reply);
      if (bubbleImages.isNotEmpty) {
        // معاينات الصور تبقى على الهاتف لتظهر عند إعادة فتح المحادثة.
        unawaited(ChatImageStore.save(conversationId, text, bubbleImages));
      }
      if (!answeredLocally) {
        // C5B3: نجاح الاتصال بالخادم دليل على عودته: ارفع ما بقي معلّقاً.
        if (_backup.hasUnsyncedMessages) {
          _syncScheduler.request(SyncTrigger.connectivity);
        } else {
          // C5B4: وأسئلة مؤجلة معلّقة بموافقة سابقة تُرسل الآن أيضاً.
          unawaited(_requestDeferredSyncIfPending(SyncTrigger.connectivity));
        }
      }
      deferredNoted = true;
      unawaited(_noteDeferredQuestion(conversationId, text, previous, brain,
          answeredLocally
              ? DeferredServerOutcome.unreachable
              : DeferredServerOutcome.replied));
      if (!answeredLocally) unawaited(_pullSoon());
      unawaited(_learnLocally(conversationId, previous.length, text, reply));

      setState(() {
        _messages.add(ChatMessage('assistant', reply, isLocal: answeredLocally));
      });
      if (_worldMode) _world?.nemoReply(reply);

      _scrollToBottom();
      await _speak(reply);
    } catch (e) {
      // لا أثر إن كان الرد قد وصل؛ وإلا يعود Nemo لنشاطه في العالم.
      if (_worldMode) _world?.nemoRelease();
      // C5A: لم يُجَب السؤال (الخادم غير متاح أو فشل): يُسجَّل إن عجز العقل
      // المحلي عنه أيضاً. لا يُسجَّل إن كان قد سُجّل بعد رد ناجح.
      final turn = brainTurn;
      if (turn != null && !deferredNoted) {
        deferredNoted = true;
        unawaited(_noteDeferredQuestion(
            _conversationId ?? '',
            text,
            previous,
            turn,
            ChatApi.isServerUnreachable(e)
                ? DeferredServerOutcome.unreachable
                : DeferredServerOutcome.failed));
      }

      if (!mounted) return;

      // C5: الخادم غير متاح (انقطاع/نوم/5xx): تُحفظ رسالة المستخدم على الهاتف
      // وتستمر المحادثة محلياً بدل أن تتعطل؛ ويرفعها المزامنة عند عوده.
      if (hasFiles) {
        // فشل الرفع/المعالجة: لا يضيع النص ولا المرفقات، ويبقى النموذج المختار.
        AttachmentLog.add('send', 'فشل الإرسال: ${e.runtimeType}');
        setState(() {
          _uploadingAttachments = false;
          // لا نعرض علامة نجاح خضراء إذا رفض الخادم الملف أو تعذّرت معالجته.
          _attachmentUploadProgress = 0;
          // لم يصل شيء إلى النموذج: لا تبقى فقاعة بصورة «أُرسلت»؛ الصور والنص
          // عادا إلى شريط الكتابة ليعيد المستخدم الإرسال دون تكرار.
          final m = sentMessage;
          if (!delivered && m != null) _messages.remove(m);
        });
        if (_input.text.trim().isEmpty && restoreText.isNotEmpty) {
          _input.text = restoreText;
        }
      }

      if (!hasFiles &&
          ChatApi.isServerUnreachable(e) &&
          _conversationId != null) {
        await _keepMessageLocally(_conversationId!, text);
        return;
      }

      setState(() {
        _messages.add(
          ChatMessage(
            'assistant',
            'تعذر الحصول على رد من الذكاء الاصطناعي.\n'
            'التفاصيل: $e\n'
            'تحقق من اتصال الإنترنت وإعدادات الخادم.',
            isError: true,
          ),
        );
      });

      _setAgent(AgentState.idle);
      _scrollToBottom();
    }
  }

  /// يسجّل السؤال في قائمة التعلم المؤجلة إن عجز العقل المحلي عنه (C5A).
  /// لا يرمي ولا يؤخر المحادثة. لا يحفظ ردّ الخادم ولا يعدّ السؤال معرفة.
  Future<void> _noteDeferredQuestion(
    String conversationId,
    String text,
    List<ChatMessage> previous,
    BrainContextTurn turn,
    DeferredServerOutcome outcome,
  ) async {
    try {
      final recent = [
        for (final m in previous)
          if (!m.isError && !m.isPending) DeferredContextTurn(m.role, m.text),
      ];
      final result = await _deferredRecorder.noteTurn(
        conversationId: conversationId,
        message: text,
        pack: turn.pack,
        recent: recent,
        serverOutcome: outcome,
      );
      if (result == DeferredNoteResult.recorded ||
          result == DeferredNoteResult.merged) {
        // C5B4: بموافقة سابقة فقط؛ وإلا لا شيء يُطلَب ولا يُسأل المستخدم الآن.
        unawaited(_requestDeferredSyncIfPending(SyncTrigger.manual));
      }
    } catch (_) {
      // القائمة المؤجلة لا تكسر المحادثة أبداً.
    }
  }

  /// معرّف محادثة جديدة (C5). إن أجاب الخادم سريعاً فمعرّفه كما كان؛ وإلا
  /// (بلا إنترنت، خادم نائم، أي فشل) يُنشأ معرّف محلي فوراً فلا تتعطل
  /// المحادثة. المحادثة المحلية تصعد إلى الخادم بمعرّفها عبر المزامنة.
  Future<String> _newConversationId() async {
    try {
      final created = await _api
          .createConversation()
          .timeout(const Duration(seconds: 6));
      if (created.id.isNotEmpty) return created.id;
    } catch (_) {
      // لا يمنع شيء من البدء محلياً.
    }
    return LocalConversationId.generate();
  }

  /// يحفظ الرسالة التي تعذّر إرسالها محلياً ويعلّمها «معلّقة» في الشاشة،
  /// ثم يُرجع المحادثة إلى حالة الاستعداد (لا خطأ يعطّلها).
  Future<void> _keepMessageLocally(String conversationId, String text) async {
    final saved = await _backup.recordPending(conversationId, text);
    if (!mounted) return;

    setState(() {
      final i = _messages.lastIndexWhere(
        (m) => m.role == 'user' && m.text == text && !m.isPending,
      );
      if (i >= 0) {
        final old = _messages[i];
        _messages[i] = ChatMessage(
          old.role,
          old.text,
          withImage: old.withImage,
          images: old.images,
          isPending: true,
        );
      }
      _messages.add(
        ChatMessage(
          'assistant',
          saved
              ? 'لا يتوفر اتصال بالخادم الآن، فحُفظت رسالتك على الهاتف '
                  'وتبقى المحادثة محفوظة. أرسل رسالة جديدة حين يعود '
                  'الاتصال لتصلك الردود.'
              : 'لا يتوفر اتصال بالخادم الآن، وتعذّر حفظ الرسالة على الهاتف.',
          isError: true,
        ),
      );
    });

    _setAgent(AgentState.idle);
    _scrollToBottom();
    unawaited(_syncWithServer());
  }

  /// يجهّز سياق العقل المحلي لرسالة واحدة (B126). النصوص السابقة للمحادثة
  /// تُمرَّر لإسقاط ما هو فيها أصلاً (آخر 6 رسائل، بلا رسائل الخطأ).
  Future<BrainContextTurn> _prepareBrainContext(
    String conversationId,
    String text,
    List<ChatMessage> previous,
  ) async {
    try {
      final real = [
        for (final m in previous)
          if (!m.isError) m.text,
      ];
      final recent =
          real.length > 6 ? real.sublist(real.length - 6) : real;
      return await _brainContext.prepare(
        conversationId: conversationId,
        message: text,
        recentTexts: recent,
      );
    } catch (_) {
      return BrainContextTurn.none; // الاسترجاع لا يكسر المحادثة أبداً
    }
  }

  /// ما يحتفظ به الخادم الآن (نصوص للمقارنة فقط) كي لا تُحفظ المعلومة نفسها
  /// محلياً أيضاً. أي خطأ يصل إلى المنسّق فيتخطى هذا الدور ولا يحفظ شيئاً.
  Future<ServerLearningSnapshot> _readServerLearningSnapshot() async {
    final memories = await _api.listMemories();
    final experiences = await _api.listExperiences();
    final skills = await _api.listSkills();
    return ServerLearningSnapshot(
      memories: [for (final m in memories) m.content],
      experiences: [for (final e in experiences) '${e.title} ${e.content}'],
      skills: [for (final s in skills) '${s.name} ${s.content}'],
    );
  }

  /// يشغّل التعلم المحلي لدور واحد في الخلفية. لا يوقف المحادثة ولا يُظهر
  /// أي خطأ: المنسّق لا يرمي، وهذا الغلاف احتياط أخير فقط.
  Future<void> _learnLocally(
    String conversationId,
    int turnIndex,
    String userText,
    String assistantText,
  ) async {
    try {
      await _conversationLearner.learnFromTurn(
        conversationId: conversationId,
        turnIndex: turnIndex,
        userText: userText,
        assistantText: assistantText,
      );
    } catch (_) {
      // التعلم لا يكسر المحادثة أبداً.
    }
  }

  // ------------------------------------------------ saved conversations

  Future<void> _newConversation() async {
    if (_state == AgentState.thinking) return;

    _submitted = true;
    await _voice.cancelListening();
    await _voice.stopSpeaking();

    if (!mounted) return;

    // The conversation is created on the server with the first message,
    // so empty chats never pile up in the list.
    setState(() {
      _conversationId = null;
      _messages.clear();
      _partial = '';
    });

    _setAgent(AgentState.idle);
  }

  // ------------------------------------------------ UPDATED: load conversation

  Future<void> _loadConversation(String id) async {
    if (_state == AgentState.thinking) return;

    _submitted = true;
    _setAgent(AgentState.thinking);

    try {
      await _voice.cancelListening();
      await _voice.stopSpeaking();

      if (!mounted) return;
      setState(() => _partial = '');

      ConversationDetails details;
      try {
        // C5: نسخة الهاتف هي المرجع حين فيها رسائل لم تصل الخادم بعد.
        final pendingLocal = _backup.hasPending(id) ? _backup.details(id) : null;
        if (pendingLocal != null) {
          details = pendingLocal;
          unawaited(_syncWithServer());
        } else {
          details = await _api.getConversation(id);
        }
      } catch (e) {
        // Server down or it lost this chat: use the phone's copy.
        final local = _backup.details(id);
        if (local == null) rethrow;
        details = local;
        unawaited(_syncWithServer());
      }

      final shown = await ChatImageStore.decorate(
          details.conversation.id, details.messages);
      if (!mounted) return;

      setState(() {
        _conversationId = details.conversation.id;
        _messages
          ..clear()
          ..addAll(shown);
        _partial = '';
      });

      _setAgent(AgentState.idle);
      _scrollToBottom();
      _showSnack('تم استرجاع المحادثة السابقة.');
    } catch (e) {
      if (!mounted) return;

      _setAgent(AgentState.idle);
      _showSnack('تعذر تحميل المحادثة: $e');
    }
  }

  /// Reloads the list shown in the side panel.
  Future<void> _refreshConversations() async {
    if (!mounted) return;
    setState(() {
      _loadingConversations = true;
      _conversationsError = null;
    });

    try {
      final server = await _api.listConversations();
      if (!mounted) return;

      final merged = _backup.mergeWithServer(server);
      setState(() => _conversations = merged);

      // The phone knows chats the server does not: the server lost them.
      final serverIds = server.map((c) => c.id).toSet();
      if (merged.any((c) => !serverIds.contains(c.id)) ||
          _backup.hasUnsyncedMessages) {
        _syncScheduler.request(SyncTrigger.connectivity);
      }
    } catch (e) {
      if (!mounted) return;
      // Offline: show the phone's own copy.
      setState(() {
        _conversations = _backup.conversations();
        _conversationsError = _conversations.isEmpty ? '$e' : null;
      });
    } finally {
      if (mounted) setState(() => _loadingConversations = false);
    }
  }

  void _openConversationsPanel() {
    _scaffoldKey.currentState?.openDrawer();
  }

  void _closePanel() {
    if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _renameConversation(SavedConversation c) async {
    final controller = TextEditingController(text: c.title);
    final title = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: IdriciColors.surface,
        title: const Text('إعادة تسمية المحادثة'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 80,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    controller.dispose();

    if (title == null || title.isEmpty || title == c.title) return;

    try {
      try {
        await _api.renameConversation(c.id, title);
      } catch (e) {
        if (!ChatApi.isConversationMissing(e)) rethrow;
        await _backup.restoreConversation(_api, c.id);
        await _api.renameConversation(c.id, title);
      }
      _backup.rename(c.id, title);
      await _refreshConversations();
    } catch (e) {
      _showSnack('تعذر تغيير الاسم: $e');
    }
  }

  Future<void> _deleteConversation(SavedConversation c) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: IdriciColors.surface,
        title: const Text('حذف المحادثة؟'),
        content: Text(c.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text(
              'حذف',
              style: TextStyle(color: IdriciColors.danger),
            ),
          ),
        ],
      ),
    );

    if (ok != true) return;

    try {
      try {
        await _api.deleteConversation(c.id);
      } catch (e) {
        // Already gone from the server: still remove it from the phone.
        if (!ChatApi.isConversationMissing(e)) rethrow;
      }
      _backup.remove(c.id);
      unawaited(ChatImageStore.deleteConversation(c.id));
      if (!mounted) return;

      if (_conversationId == c.id) {
        setState(() {
          _conversationId = null;
          _messages.clear();
        });
      }
      await _refreshConversations();
    } catch (e) {
      _showSnack('تعذر الحذف: $e');
    }
  }

  // ------------------------------------------------ لوحة «مخ الوكيل»

  void _openBrainPanel() {
    _scaffoldKey.currentState?.openEndDrawer();
  }

  /// يجلب الذكريات من الخادم عبر ChatApi الحالي (بلا تخزين جديد).
  Future<void> _refreshMemories() async {
    if (_loadingMemories) return;
    setState(() {
      _loadingMemories = true;
      _memoriesError = null;
    });

    try {
      final list = await _api.listMemories();
      if (!mounted) return;
      setState(() {
        _memories = list;
        _prunePurgedServerItems();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _memoriesError = '$e');
    } finally {
      if (mounted) setState(() => _loadingMemories = false);
    }
  }

  /// يقرأ ذكريات الهاتف (النشطة والمعطلة) عبر MemoryReader فوق MemoryRepository
  /// الحالي. الخطأ يُعرض للمستخدم ولا يُخفى، ولا يمسّ ذكريات الخادم المعروضة.
  Future<void> _refreshPhoneMemories() async {
    if (_loadingPhoneMemories) {
      // طلب تحديث وصل أثناء قراءة جارية (مثل بعد تعطيل أو حذف): تُعاد القراءة
      // فور انتهائها كي لا يبقى العرض على نتيجة سابقة للعملية.
      _phoneMemoriesReloadRequested = true;
      return;
    }
    setState(() {
      _loadingPhoneMemories = true;
      _phoneMemoriesError = null;
    });

    try {
      final snapshot = await _memoryReader.loadManageable();
      if (!mounted) return;
      setState(() => _phoneMemories = snapshot);
    } catch (e) {
      if (!mounted) return;
      setState(() => _phoneMemoriesError = '$e');
    } finally {
      if (mounted) setState(() => _loadingPhoneMemories = false);
      if (_phoneMemoriesReloadRequested) {
        _phoneMemoriesReloadRequested = false;
        if (mounted) unawaited(_refreshPhoneMemories());
      }
    }
  }

  /// يقرأ المعرفة عبر KnowledgeReader (فوق KnowledgeRepository الحالي).
  Future<void> _refreshKnowledge() async {
    if (_loadingKnowledge) return;
    setState(() {
      _loadingKnowledge = true;
      _knowledgeError = null;
    });

    try {
      final snapshot = await _knowledgeReader.loadActive();
      if (!mounted) return;
      setState(() => _knowledge = snapshot);
    } catch (e) {
      if (!mounted) return;
      setState(() => _knowledgeError = '$e');
    } finally {
      if (mounted) setState(() => _loadingKnowledge = false);
    }
  }

  /// يجلب تجارب الخادم عبر ChatApi الحالي (بلا تخزين جديد). يعمل بمعزل عن
  /// قراءة الهاتف: الفشل (مثل انقطاع الإنترنت) يُعرض كخطأ للمصدر وحده.
  Future<void> _refreshServerExperiences() async {
    if (_loadingServerExperiences) return;
    setState(() {
      _loadingServerExperiences = true;
      _serverExperiencesError = null;
    });

    try {
      final list = await _api.listExperiences();
      if (!mounted) return;
      setState(() {
        _serverExperiences = list;
        _serverExperiencesLoaded = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _serverExperiencesError = '$e');
    } finally {
      if (mounted) setState(() => _loadingServerExperiences = false);
    }
  }

  /// يقرأ تجارب الهاتف عبر ExperienceReader (فوق ExperienceRepository الحالي).
  Future<void> _refreshExperiences() async {
    if (_loadingExperiences) {
      // طلب تحديث وصل أثناء قراءة جارية (مثل بعد تعطيل أو حذف): تُعاد القراءة
      // فور انتهائها كي لا يبقى العرض على نتيجة سابقة للعملية.
      _experiencesReloadRequested = true;
      return;
    }
    setState(() {
      _loadingExperiences = true;
      _experiencesError = null;
    });

    try {
      final snapshot = await _experienceReader.loadRecent();
      if (!mounted) return;
      setState(() => _experiences = snapshot);
    } catch (e) {
      if (!mounted) return;
      setState(() => _experiencesError = '$e');
    } finally {
      if (mounted) setState(() => _loadingExperiences = false);
      if (_experiencesReloadRequested) {
        _experiencesReloadRequested = false;
        if (mounted) unawaited(_refreshExperiences());
      }
    }
  }

  /// يقرأ المهارات عبر SkillReader (فوق SkillsEngine الحالي). للقراءة فقط:
  /// لا تفعيل ولا تعديل لحالة أي مهارة.
  Future<void> _refreshSkills() async {
    if (_loadingSkills) {
      // طلب تحديث وصل أثناء قراءة جارية (مثل بعد تعطيل أو حذف): تُعاد القراءة
      // فور انتهائها كي لا يبقى العرض على نتيجة سابقة للعملية.
      _skillsReloadRequested = true;
      return;
    }
    setState(() {
      _loadingSkills = true;
      _skillsError = null;
    });

    try {
      final snapshot = await _skillReader.loadAll();
      if (!mounted) return;
      setState(() => _skills = snapshot);
    } catch (e) {
      if (!mounted) return;
      setState(() => _skillsError = '$e');
    } finally {
      if (mounted) setState(() => _loadingSkills = false);
      if (_skillsReloadRequested) {
        _skillsReloadRequested = false;
        if (mounted) unawaited(_refreshSkills());
      }
    }
  }

  /// يجلب مهارات الخادم عبر ChatApi الحالي (بلا تخزين جديد). يعمل بمعزل عن
  /// قراءة الهاتف: الفشل (مثل انقطاع الإنترنت) يُعرض كخطأ للمصدر وحده.
  Future<void> _refreshServerSkills() async {
    if (_loadingServerSkills) return;
    setState(() {
      _loadingServerSkills = true;
      _serverSkillsError = null;
    });

    try {
      final list = await _api.listSkills();
      if (!mounted) return;
      setState(() {
        _serverSkills = list;
        _serverSkillsLoaded = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _serverSkillsError = '$e');
    } finally {
      if (mounted) setState(() => _loadingServerSkills = false);
    }
  }

  /// يجلب تفاصيل مهارة خادم واحدة (إصدارات، مقترحات، تفعيلات، تشغيلات).
  /// الأقسام الأربعة مستقلة؛ فشل بعضها يُعرض في قسمه ويبقى الباقي.
  Future<void> _loadServerSkillDetail(int skillId) async {
    if (_loadingServerSkillDetails.contains(skillId)) return;
    setState(() => _loadingServerSkillDetails.add(skillId));
    try {
      final detail = await loadServerSkillDetail(_api, skillId);
      if (!mounted) return;
      setState(() => _serverSkillDetails[skillId] = detail);
    } finally {
      if (mounted) setState(() => _loadingServerSkillDetails.remove(skillId));
    }
  }

  /// يقرأ سجل التعلم عبر LearningLogReader (للقراءة فقط).
  Future<void> _refreshLearning() async {
    if (_loadingLearning) return;
    setState(() {
      _loadingLearning = true;
      _learningError = null;
    });

    try {
      final snapshot = await _learningReader.load();
      if (!mounted) return;
      setState(() => _learning = snapshot);
    } catch (e) {
      if (!mounted) return;
      setState(() => _learningError = '$e');
    } finally {
      if (mounted) setState(() => _loadingLearning = false);
    }
  }

  /// الحالة المعروضة بعد اعتماد الإعداد المحلي (قفل المسؤول يبقى كما هو).
  LearningSettingsState _stateWithLocal(LearningSettingsState base, bool local) =>
      LearningSettingsState(
        autoLearn: local,
        lockedByAdmin: base.lockedByAdmin,
        effective: local && !base.lockedByAdmin,
      );

  /// يقرأ إعداد التعلم التلقائي المحفوظ على الخادم (ويزامنه مع المحلي).
  Future<void> _refreshLearningSettings() async {
    if (_loadingLearningSettings) return;
    setState(() {
      _loadingLearningSettings = true;
      _learningSettingsError = null;
    });

    try {
      final server = await _api.getLearningSettings();
      // C4: أول اتصال ناجح يزرع الإعداد المحلي إن لم يوجد (لا يكتب فوق
      // اختيار المستخدم). بعدها يحكم المحلي، ويُدفَع للخادم إن اختلف (القيمة
      // المنطقية وحدها، لا بيانات عقل).
      await _localLearning.seedAutoLearnIfAbsent(server.autoLearn);
      var state = server;
      try {
        final local = await _localLearning.readAutoLearn();
        if (local != server.autoLearn) {
          try {
            state = await _api.setAutoLearn(local);
          } catch (_) {
            state = _stateWithLocal(server, local);
          }
        }
      } catch (_) {
        // إعداد محلي غير مقروء: يبقى المعروض كما أعاده الخادم.
      }
      if (!mounted) return;
      setState(() => _learningSettings = state);
    } catch (e) {
      if (!mounted) return;
      setState(() => _learningSettingsError = '$e');
    } finally {
      if (mounted) setState(() => _loadingLearningSettings = false);
    }
  }

  /// يشغّل التعلم التلقائي أو يوقفه مؤقتاً. لا تتغير الواجهة إلا بعد أن
  /// يؤكد الخادم الحفظ، فلا يظهر المفتاح مفعّلاً وهو غير مطبَّق.
  Future<void> _setAutoLearn(bool enabled) async {
    if (_savingLearningSettings) return;
    setState(() => _savingLearningSettings = true);

    // C4: الحفظ المحلي أولاً ولا يحتاج إنترنت؛ فشل الخادم لا يلغيه.
    final savedLocally = await _localLearning.writeAutoLearn(enabled);
    try {
      final state = await _api.setAutoLearn(enabled);
      // لا يُترك المحلي قديماً (وإلا دفعته المزامنة اللاحقة إلى الخادم).
      if (!savedLocally) await _localLearning.writeAutoLearn(enabled);
      if (!mounted) return;
      setState(() => _learningSettings = state);
    } catch (e) {
      if (savedLocally) {
        final old = _learningSettings;
        if (mounted && old != null) {
          setState(() => _learningSettings = _stateWithLocal(old, enabled));
        }
        _showSnack('حُفظ إعداد التعلم على الهاتف؛ تعذّر الخادم الآن: $e');
      } else {
        _showSnack('تعذر حفظ إعداد التعلم: $e');
      }
    } finally {
      if (mounted) setState(() => _savingLearningSettings = false);
    }
  }

  /// يختار مدى التاريخ للتصفية (تواريخ حقيقية فقط، حتى اليوم).
  Future<void> _pickLearningRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: now,
      initialDateRange: _learningRange,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _learningRange = picked;
      _learningShown = _learningPageSize;
    });
  }

  /// حذف نهائي لذكرى عبر العمليات الحالية نفسها (الخادم ثم النسخة المحلية).
  /// يُطلب تأكيد المستخدم أولاً مع بيان أن الحذف لا يُتراجع عنه (B121)؛ والخادم
  /// يحذف الصف ومشتقاته (إحصاءات الاسترجاع) ويمسح محتواه من ملف قاعدته.
  Future<void> _deleteMemory(SavedMemory m) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: IdriciColors.surface,
        title: const Text('حذف نهائي؟'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(m.content, maxLines: 4, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 10),
            const Text(
              'ستُمحى هذه الذكرى نهائياً من الخادم ومن النسخة الاحتياطية على '
              'هاتفك، ولن يستخدمها الوكيل بعد الآن. لا يمكن التراجع عن هذا '
              'الإجراء ولا استرجاعها.',
              style: TextStyle(fontSize: 13),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text(
              'احذف نهائياً',
              style: TextStyle(color: IdriciColors.danger),
            ),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      // B128A: يُسجَّل أثر الحذف أولاً ثم يُحذف من الخادم (والنسخة المرتبطة على
      // الهاتف صراحةً إن وُجدت)؛ عند الانقطاع يبقى الحذف معلّقاً ويُعاد إرساله.
      final r = await _deletionService.request(BrainDisableKind.memory,
          serverId: m.id);
      _backup.removeMemoryByContent(m.content);
      if (!mounted) return;
      setState(() => _memories.removeWhere((x) => x.id == m.id));
      // B128A2: «حُذف نهائياً» فقط بعد تأكيد كل المصادر؛ وإلا حالة كل مصدر.
      _showSnack(r.isFullyDeleted
          ? '${r.headline}. ${r.statusLine}'
          : '${r.headline} ${r.statusLine}. سيُعاد الإرسال عند عودة الاتصال.');
      await _reloadServerStates();
    } on BrainDeletionRefusedException catch (e) {
      _showSnack(e.message);
    } on BrainStateSyncException catch (e) {
      _showSnack('لم يؤكّد الخادم الحذف${e.phoneApplied ? ' (حُذفت نسخة الهاتف)' : ''}'
          ': أعد المحاولة.');
      await _reloadServerStates();
    } catch (e) {
      _showSnack('تعذر الحذف: $e');
    }
  }

  /// اللوحة الجانبية اليمنى: قائمة تنقل بأزرار الأقسام، ولكل قسم صفحته
  /// المستقلة (تعيد استخدام دوال بناء الأقسام الحالية دون تغيير) مع زر رجوع.
  Widget _buildBrainDrawer() {
    final page = _brainPage;
    final width = (MediaQuery.of(context).size.width * 0.9)
        .clamp(280.0, 400.0)
        .toDouble();
    return Drawer(
      backgroundColor: IdriciColors.raised,
      width: width,
      child: SafeArea(
        child: PopScope(
          // زر الرجوع في الهاتف يعود إلى القائمة أولاً ثم يغلق اللوحة.
          canPop: page == null,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) setState(() => _brainPage = null);
          },
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: page == null
                ? _buildBrainMenu()
                : _buildBrainPageView(page),
          ),
        ),
      ),
    );
  }

  /// عناوين وأيقونات صفحات «مخ الوكيل» (مصدر واحد للقائمة وللترويسة).
  ({String title, String icon}) _brainPageInfo(_BrainPage page) {
    switch (page) {
      case _BrainPage.learningSettings:
        return (title: 'إعدادات التعلم', icon: IdriciIcons.tune);
      case _BrainPage.memories:
        return (title: 'الذكريات', icon: IdriciIcons.bookmark);
      case _BrainPage.knowledge:
        return (title: 'المعرفة', icon: IdriciIcons.book);
      case _BrainPage.experiences:
        return (title: 'التجارب', icon: IdriciIcons.flask);
      case _BrainPage.skills:
        return (title: 'المهارات', icon: IdriciIcons.wrench);
      case _BrainPage.learningLog:
        return (title: 'سجل التعلم', icon: IdriciIcons.timeline);
      case _BrainPage.learningOutcomes:
        return (title: 'حصيلة التعلم', icon: IdriciIcons.bulb);
    }
  }

  /// يعيد بناء محتوى القسم بدالته الحالية نفسها.
  Widget _brainPageBody(_BrainPage page) {
    switch (page) {
      case _BrainPage.learningSettings:
        return _buildLearningSettingsBody();
      case _BrainPage.memories:
        return _buildMemoriesBody();
      case _BrainPage.knowledge:
        return _buildKnowledgeBody();
      case _BrainPage.experiences:
        return _buildExperiencesBody();
      case _BrainPage.skills:
        return _buildSkillsBody();
      case _BrainPage.learningLog:
        return _buildLearningLogBody();
      case _BrainPage.learningOutcomes:
        return _buildLearningOutcomesBody();
    }
  }

  /// قائمة التنقل الرئيسية: خمسة أزرار مرتبة + إعدادات التعلم.
  Widget _buildBrainMenu() {
    const order = [
      _BrainPage.memories,
      _BrainPage.knowledge,
      _BrainPage.experiences,
      _BrainPage.skills,
      _BrainPage.learningLog,
      _BrainPage.learningOutcomes,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 4),
          child: Row(
            children: [
              const IdriciIcon(IdriciIcons.brain, color: _accent),
              const SizedBox(width: 10),
              const Text(
                'مخ الوكيل',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const Spacer(),
              NasiyahSunButton(
                methodDirectory: MethodDirectory(library: _methodLibrary),
                evolutionCore: _evolutionCore,
              ),
            ],
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(18, 0, 18, 8),
          child: Text(
            'تُعرض هنا البيانات المتصلة حاليًا فقط.',
            style: TextStyle(color: IdriciColors.textDim, fontSize: 13),
          ),
        ),
        const Divider(height: 1, color: IdriciColors.line),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
            children: [
              for (final page in order) _buildBrainMenuButton(page),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: Divider(height: 1, color: IdriciColors.line),
              ),
              _buildBrainMenuButton(_BrainPage.learningSettings),
              const SizedBox(height: 4),
              _buildMethodLibraryButton(),
              const SizedBox(height: 4),
              _buildDialogueButton(),
            ],
          ),
        ),
      ],
    );
  }

  /// زر «مكتبة الأساليب»: يغلق اللوحة ويفتح المكتبة كصفحة كاملة مستقلة.
  Widget _buildMethodLibraryButton() {
    return IdriciMenuTile(
      icon: IdriciIcons.toolbox,
      title: 'مكتبة الأساليب',
      onTap: () {
        Navigator.of(context).pop(); // إغلاق اللوحة الجانبية
        Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => MethodLibraryScreen(library: _methodLibrary),
        ));
      },
    );
  }

  /// زر «حوار»: يفتح شاشة الحوار المستقل التي تقودها Idrici مع النموذج الخلفي.
  Widget _buildDialogueButton() {
    return IdriciMenuTile(
      icon: IdriciIcons.bulb,
      title: 'حوار مستقل',
      onTap: () {
        Navigator.of(context).pop(); // إغلاق اللوحة الجانبية
        Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => DialogueScreen(api: _api, hub: _learningHub),
        ));
      },
    );
  }

  Widget _buildBrainMenuButton(_BrainPage page) {
    final info = _brainPageInfo(page);
    return IdriciMenuTile(
      icon: info.icon,
      title: info.title,
      onTap: () => setState(() => _brainPage = page),
    );
  }

  /// صفحة قسم واحد: ترويسة بزر رجوع إلى قائمة «مخ الوكيل» ثم محتوى القسم.
  Widget _buildBrainPageView(_BrainPage page) {
    final info = _brainPageInfo(page);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 8, 18, 4),
          child: Row(
            children: [
              IconButton(
                tooltip: 'رجوع إلى مخ الوكيل',
                onPressed: () => setState(() => _brainPage = null),
                icon: const IdriciIcon(IdriciIcons.back, size: 24),
              ),
              IdriciIcon(info.icon, color: _accent, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  info.title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
        const Divider(height: 1, color: IdriciColors.line),
        Expanded(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [_brainPageBody(page)],
          ),
        ),
      ],
    );
  }

  /// يعيد إرسال تغييرات الحالة المعلّقة (تعطيل وإعادة تفعيل) ويحدّث حالة
  /// الواجهة من السجل (B127B2). يُستدعى عند بدء التشغيل وبعد كل مزامنة ناجحة.
  Future<void> _flushPendingStateChanges() async {
    try {
      await _stateCoordinator.flushPending();
    } catch (_) {
      // ملف سجل تالف أو خطأ غير متوقع: يبقى المعلّق كما هو ويُعاد لاحقاً.
    }
    await _reloadServerStates();
  }

  Future<void> _reloadServerStates() async {
    try {
      final states = await _stateCoordinator.serverStates();
      if (mounted) {
        setState(() {
          _serverStates = states;
          _prunePurgedServerItems();
        });
      }
    } catch (_) {}
  }

  /// يخفي عناصر الخادم التي لها طلب حذف نهائي معلّق أو مؤكَّد (B128A) كي لا
  /// تظهر بديلاً نشطاً للمحذوف حتى يؤكّد الخادم. الفاشل (رفض الخادم) لا
  /// يُخفى فيمكن إعادة المحاولة. يُستدعى داخل setState.
  void _prunePurgedServerItems() {
    _memories.removeWhere((m) =>
        _serverStates['${BrainDisableKind.memory.name}:${m.id}']?.target ==
        BrainPendingTarget.purged);
  }

  /// نص عربي لخطأ تغيير الحالة؛ لا يُخفى ما تغيّر فعلاً على الهاتف.
  String _stateErrorText(Object e, {required bool disable}) {
    final verb = disable ? 'التعطيل' : 'إعادة التفعيل';
    if (e is BrainStateSyncException) {
      if (e.failure == BrainStateFailure.itemDeleted) {
        return 'العنصر محذوف نهائياً: لا يمكن $verb.';
      }
      return 'رفض الخادم $verb${e.phoneApplied ? ' (تغيّرت نسخة الهاتف فقط)' : ''}.';
    }
    return 'تعذر $verb: $e';
  }

  String _stateOutcomeText(BrainStateOutcome o, {required bool disable}) {
    if (o == BrainStateOutcome.serverPending) {
      return disable
          ? 'عُطّلت على الهاتف. لا اتصال بالخادم: سيُرسل التعطيل عند عودة الاتصال.'
          : 'أُعيد تفعيلها على الهاتف. لا اتصال بالخادم: ستُرسل إعادة التفعيل عند عودة الاتصال.';
    }
    if (o == BrainStateOutcome.phoneOnly) {
      return disable
          ? 'عُطّلت المعلومة: لن تُستخدم في البحث ولا في سياق الوكيل، ومحتواها محفوظ.'
          : 'أُعيد تفعيل المعلومة.';
    }
    return disable
        ? 'عُطّلت المعلومة على الهاتف والخادم.'
        : 'أُعيد تفعيل المعلومة على الهاتف والخادم.';
  }

  /// تعطيل أو إعادة تفعيل عنصر الخادم عبر المنسّق. لا يُعدّ التغيير ناجحاً
  /// كاملاً إلا بتأكيد الهاتف والخادم؛ وإعادة تفعيل المحذوف نهائياً مرفوضة.
  Future<void> _changeServerItem(
    BrainDisableKind kind,
    int serverId, {
    required bool disable,
    String? phoneId,
  }) async {
    final key = '${kind.name}:$serverId';
    if (_togglingItems.contains('server:$key')) return;
    setState(() => _togglingItems.add('server:$key'));
    try {
      final outcome = disable
          ? await _stateCoordinator.disable(kind,
              phoneId: phoneId, serverId: serverId)
          : await _stateCoordinator.enable(kind,
              phoneId: phoneId, serverId: serverId);
      _showSnack(_stateOutcomeText(outcome, disable: disable));
    } catch (e) {
      _showSnack(_stateErrorText(e, disable: disable));
    } finally {
      await _reloadServerStates();
      if (mounted) setState(() => _togglingItems.remove('server:$key'));
    }
  }

  /// حالة عنصر الخادم مع زر «تعطيل» أو «إعادة تفعيل» حسب آخر حالة معروفة
  /// من السجل. التعليق يُعرض صراحةً ولا يُعدّ نجاحاً كاملاً.
  Widget _buildServerDisableControl(
    BrainDisableKind kind,
    int serverId, {
    String? phoneId,
  }) {
    final key = '${kind.name}:$serverId';
    final st = _serverStates[key];
    final disabled = st?.target == BrainPendingTarget.disabled;
    final pending = st?.isPending ?? false;
    final busy = _togglingItems.contains('server:$key');
    final label = pending
        ? (disabled
            ? 'الحالة: تعطيل معلّق حتى عودة الاتصال بالخادم'
            : 'الحالة: إعادة تفعيل معلّقة حتى عودة الاتصال بالخادم')
        : (disabled ? 'الحالة: معطلة' : 'الحالة: نشطة');
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: disabled || pending ? IdriciColors.warn : _accent,
            ),
          ),
        ),
        if (!pending)
          TextButton.icon(
            onPressed: busy
                ? null
                : () => _changeServerItem(kind, serverId,
                    disable: !disabled, phoneId: phoneId),
            icon: IdriciIcon(disabled ? IdriciIcons.restart : IdriciIcons.block, size: 18),
            label: Text(disabled ? 'إعادة تفعيل' : 'تعطيل'),
          ),
      ],
    );
  }

  /// يعطّل معلومة من العقل أو يعيد تفعيلها ثم يحدّث القسم من القاعدة. لا تتغير
  /// الواجهة إلا بعد نجاح الحفظ فعلاً، وأي خطأ يظهر للمستخدم كما هو.
  Future<void> _setBrainItemDisabled(
    BrainDisableKind kind,
    String id, {
    required bool disable,
    required Future<void> Function() refresh,
    int? serverId,
  }) async {
    final key = '${kind.name}:$id';
    if (_togglingItems.contains(key)) return;
    setState(() => _togglingItems.add(key));
    try {
      // نسخة الهاتف المرتبطة (B127A) بنسخة خادم: تمرّ عبر المنسّق ليُؤكَّد
      // الطرفان؛ دون رابط يبقى المسار المحلي كما كان.
      if (serverId != null) {
        final outcome = disable
            ? await _stateCoordinator.disable(kind,
                phoneId: id, serverId: serverId)
            : await _stateCoordinator.enable(kind,
                phoneId: id, serverId: serverId);
        _showSnack(_stateOutcomeText(outcome, disable: disable));
        await _reloadServerStates();
      } else {
        if (disable) {
          await _itemDisabler.disable(kind, id);
        } else {
          await _itemDisabler.enable(kind, id);
        }
        _showSnack(_stateOutcomeText(BrainStateOutcome.phoneOnly,
            disable: disable));
      }
      await refresh();
    } catch (e) {
      _showSnack(_stateErrorText(e, disable: disable));
      if (serverId != null) {
        await _reloadServerStates();
        await refresh();
      }
    } finally {
      if (mounted) setState(() => _togglingItems.remove(key));
    }
  }

  /// الحذف النهائي لمعلومة من العقل (B121): معاينة، ثم تأكيد صريح بأن الحذف
  /// لا يُتراجع عنه، ثم حذف فعلي من قاعدة العقل عبر [BrainItemPurger].
  /// لا تتغير الواجهة إلا بعد نجاح الحذف، وأي خطأ يظهر للمستخدم كما هو.
  Future<void> _purgeBrainItem(
    BrainDisableKind disableKind,
    String id, {
    required Future<void> Function() refresh,
  }) async {
    final kind = BrainPurgeKind.values.byName(disableKind.name);
    final key = '${kind.name}:$id';
    if (_purgingItems.contains(key)) return;
    setState(() => _purgingItems.add(key));
    try {
      final plan = await _itemPurger.plan(kind, id);
      if (!mounted) return;
      if (plan.isBlocked) {
        await _showPurgeBlocked(plan.blockedReason!);
        return;
      }
      final choice = await _confirmPurge(plan);
      if (choice == null || !mounted) return;
      // B128A: التسجيل الموحّد (أثر الحذف + الهاتف + الخادم المرتبط صراحةً)؛
      // الحذف الفعلي لنسخة الهاتف يبقى عبر BrainItemPurger نفسه.
      final req = await _deletionService.request(disableKind,
          phoneId: id, includeDerived: choice.includeDerived);
      final result = req.phoneResult;
      final cleanupError = result?.referenceCleanupError;
      final extra = cleanupError == null
          ? ''
          : ' (تعذّر تنظيف بعض المراجع: $cleanupError)';
      final counts = result == null
          ? ''
          : ' (${result.purgedItems.length} عنصر، و${result.removedLinks} رابط)';
      // B128A2: لا «حُذفت نهائياً» قبل تأكيد كل المصادر؛ وتُعرض حالة كل مصدر.
      _showSnack(req.isFullyDeleted
          ? 'حُذفت المعلومة نهائياً$counts. ${req.statusLine}$extra'
          : '${req.headline} ${req.statusLine}$counts. '
              'سيُعاد الإرسال عند عودة الاتصال.$extra');
      await _reloadServerStates();
      await refresh();
      // الأقسام الأخرى قد تتأثر بالمشتقات المحذوفة والمراجع المنظَّفة.
      unawaited(_refreshKnowledge());
      unawaited(_refreshExperiences());
      unawaited(_refreshSkills());
    } on BrainDeletionRefusedException catch (e) {
      _showSnack(e.message);
    } on BrainStateSyncException catch (e) {
      _showSnack('حُذفت نسخة الهاتف لكن لم يؤكّد الخادم حذف نسخته: أعد المحاولة.');
      await _reloadServerStates();
      await refresh();
    } on BrainPurgeRefusedException catch (e) {
      _showSnack(e.message);
    } on BrainPurgeIncompleteException catch (e) {
      _showSnack(e.message);
      await refresh();
    } catch (e) {
      _showSnack('تعذر الحذف النهائي: $e');
    } finally {
      if (mounted) setState(() => _purgingItems.remove(key));
    }
  }

  /// نافذة منع: المعلومة مرتبطة بعملية تنفيذ نشطة.
  Future<void> _showPurgeBlocked(String reason) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: IdriciColors.surface,
        title: const Text('تعذّر الحذف الآن'),
        content: Text(reason),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('حسناً'),
          ),
        ],
      ),
    );
  }

  /// نافذة التأكيد: توضّح أن الحذف نهائي ولا رجوع عنه، وما سيُزال معه.
  /// تعيد null عند الإلغاء.
  Future<({bool includeDerived})?> _confirmPurge(BrainPurgePlan plan) {
    var includeDerived = false;
    return showDialog<({bool includeDerived})>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          backgroundColor: IdriciColors.surface,
          title: const Text('حذف نهائي؟'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(plan.title, maxLines: 3, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 10),
                const Text(
                  'سيُمحى هذا العنصر نهائياً من مخ الوكيل ومن ملف قاعدة '
                  'البيانات على جهازك، ولن يظهر في البحث ولا في سياق الوكيل '
                  'ولا في أي نسخة احتياطية تُنشأ بعد الآن. لا يمكن التراجع '
                  'عن هذا الإجراء ولا استرجاع العنصر.',
                  style: TextStyle(fontSize: 13),
                ),
                if (plan.linkCount > 0) ...[
                  const SizedBox(height: 8),
                  Text(
                    'ستُزال معه ${plan.linkCount} روابط مع معلومات أخرى '
                    '(الروابط فقط، أما المعلومات الأخرى فتبقى).',
                    style: const TextStyle(color: IdriciColors.textDim, fontSize: 12),
                  ),
                ],
                if (plan.needsStatusChange) ...[
                  const SizedBox(height: 8),
                  const Text(
                    'ستُؤرشف المعلومة أو تُخفض حالتها تلقائياً كخطوة تسبق '
                    'الحذف (كما يشترط مستودع العقل)، وتُعاد حالتها إن فشل الحذف.',
                    style: TextStyle(color: IdriciColors.textDim, fontSize: 12),
                  ),
                ],
                if (plan.hasDerived) ...[
                  const SizedBox(height: 8),
                  Text(
                    'اشتُقّ من هذه التجربة ${plan.derivedKnowledgeIds.length} '
                    'عنصر معرفة و${plan.derivedSkillIds.length} مهارة. إن لم '
                    'تحذفها معها فستبقى منفصلة وتُزال الإشارة إلى أصلها فقط.',
                    style: const TextStyle(color: IdriciColors.textDim, fontSize: 12),
                  ),
                  if (plan.derivedBlockedReason != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'لا يمكن حذف المشتقات الآن: ${plan.derivedBlockedReason}',
                        style: const TextStyle(
                            color: IdriciColors.warn, fontSize: 12),
                      ),
                    )
                  else
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: includeDerived,
                      onChanged: (v) =>
                          setLocal(() => includeDerived = v ?? false),
                      title: const Text('احذف المعرفة والمهارات المشتقة أيضاً',
                          style: TextStyle(fontSize: 13)),
                    ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('إلغاء'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext)
                  .pop((includeDerived: includeDerived)),
              child: const Text(
                'احذف نهائياً',
                style: TextStyle(color: IdriciColors.danger),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// معرّف نسخة الخادم الوحيدة المرتبطة صراحةً بنسخة الهاتف (B127A)، أو null
  /// (لا رابط، أو التباس بأكثر من نسخة، أو نوع بلا نقطة خادم). لا تخمين.
  int? _linkedServerId(BrainDisableKind kind, Map<String, dynamic> metadata) {
    if (!BrainStateCoordinator.serverKinds.contains(kind)) return null;
    final link = BrainIdentityLink.fromMetadata(metadata);
    if (link == null || link.serverIds.length != 1) return null;
    return link.serverIds.single;
  }

  /// حالة المعلومة («نشطة» أو «معطلة») مع زر «تعطيل» أو «إعادة تفعيل».
  /// لا يُعرض الزر إلا لنوع تدعمه [BrainItemDisabler.supportedKinds] فعلياً.
  Widget _buildActivityControls({
    required BrainDisableKind kind,
    required String id,
    required Map<String, dynamic> metadata,
    required Future<void> Function() refresh,
  }) {
    if (!BrainItemDisabler.supportedKinds.contains(kind)) {
      return const SizedBox.shrink();
    }
    final activity = BrainItemActivity.of(metadata);
    final disabled = activity == BrainItemActivity.disabled;
    final disabledAt = brainDisabledAt(metadata);
    final busy = _togglingItems.contains('${kind.name}:$id');

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'الحالة: ${activity.arabicLabel}',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: disabled ? IdriciColors.warn : _accent,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                onPressed: busy
                    ? null
                    : () => _setBrainItemDisabled(
                          kind,
                          id,
                          disable: !disabled,
                          refresh: refresh,
                          serverId: _linkedServerId(kind, metadata),
                        ),
                icon: IdriciIcon(disabled ? IdriciIcons.restart : IdriciIcons.block, size: 18),
                label: Text(disabled ? 'إعادة تفعيل' : 'تعطيل'),
              ),
            ],
          ),
          if (BrainItemPurger.supportedKinds
              .contains(BrainPurgeKind.values.byName(kind.name)))
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: _purgingItems.contains('${kind.name}:$id')
                    ? null
                    : () => _purgeBrainItem(kind, id, refresh: refresh),
                icon: const IdriciIcon(IdriciIcons.deleteForever,
                    size: 18, color: IdriciColors.danger),
                label: const Text('حذف نهائي',
                    style: TextStyle(color: IdriciColors.danger)),
              ),
            ),
          if (disabled)
            Text(
              disabledAt == null
                  ? 'معطلة: لا تُستخدم في البحث ولا الاسترجاع ولا سياق الوكيل، ومحتواها محفوظ.'
                  : 'معطلة منذ ${_formatDate(disabledAt)}: لا تُستخدم في البحث ولا الاسترجاع ولا سياق الوكيل، ومحتواها محفوظ.',
              style: const TextStyle(color: IdriciColors.textDim, fontSize: 12),
            ),
        ],
      ),
    );
  }

  /// نص عربي لمصدر عنصر المعرفة (القيم من KnowledgeSource).
  String _knowledgeSourceLabel(KnowledgeSource source) {
    switch (source) {
      case KnowledgeSource.user:
        return 'أضفتَه أنت';
      case KnowledgeSource.extracted:
        return 'استُخلص تلقائيًا من المحادثات';
      case KnowledgeSource.importedData:
        return 'مستورد';
      case KnowledgeSource.system:
        return 'من النظام';
    }
  }

  /// تاريخ ووقت محليان بصيغة yyyy/MM/dd HH:mm.
  String _formatDate(DateTime utc) {
    final t = utc.toLocal();
    String p(int v) => v.toString().padLeft(2, '0');
    return '${t.year}/${p(t.month)}/${p(t.day)} ${p(t.hour)}:${p(t.minute)}';
  }

  Widget _knowledgeDetail(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        '$label: $value',
        style: const TextStyle(color: IdriciColors.textDim, fontSize: 12),
      ),
    );
  }

  Widget _buildKnowledgeItem(BrainKnowledge k) {
    final confidence = KnowledgeReader.confidenceOf(k);
    final sourceDate = KnowledgeReader.sourceDateOf(k);

    return ExpansionTile(
      leading: IdriciIcon(
        k.isDisabled ? IdriciIcons.block : IdriciIcons.bulb,
        color: k.isDisabled ? IdriciColors.textFaint : _accent,
        size: 20,
      ),
      title: Text(
        k.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: k.isDisabled ? const TextStyle(color: IdriciColors.textFaint) : null,
      ),
      subtitle: Text(
        '${k.activity.arabicLabel} · ${_knowledgeSourceLabel(k.source)}',
        style: const TextStyle(fontSize: 12),
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        _buildActivityControls(
          kind: BrainDisableKind.knowledge,
          id: k.id,
          metadata: k.metadata,
          refresh: _refreshKnowledge,
        ),
        Text(k.content),
        const SizedBox(height: 6),
        _knowledgeDetail('النوع', k.type),
        _knowledgeDetail('آخر تحديث', _formatDate(k.updatedAt)),
        if (sourceDate != null) _knowledgeDetail('تاريخ المصدر', sourceDate),
        _knowledgeDetail(
          'الثقة',
          confidence == null
              ? 'غير مسجّلة'
              : '${(confidence * 100).round()}%',
        ),
      ],
    );
  }

  Widget _buildKnowledgeBody() {
    final snapshot = _knowledge;

    if (_loadingKnowledge && snapshot == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (_knowledgeError != null && snapshot == null) {
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Text(
              'تعذر تحميل المعرفة: $_knowledgeError',
              textAlign: TextAlign.center,
            ),
            TextButton(
              onPressed: _refreshKnowledge,
              child: const Text('إعادة المحاولة'),
            ),
          ],
        ),
      );
    }

    if (snapshot == null || snapshot.items.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(20),
        child: Center(child: Text('لا توجد معرفة محفوظة بعد.')),
      );
    }

    return Column(
      children: [
        for (final k in snapshot.items) _buildKnowledgeItem(k),
        if (snapshot.total > snapshot.items.length)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              'يُعرض أحدث ${snapshot.items.length} من ${snapshot.total}.',
              style: const TextStyle(color: IdriciColors.textDim, fontSize: 12),
            ),
          ),
      ],
    );
  }

  /// نص عربي لمصدر التجربة (القيم من ExperienceSource).
  String _experienceSourceLabel(ExperienceSource source) {
    switch (source) {
      case ExperienceSource.user:
        return 'أضفتَها أنت';
      case ExperienceSource.extracted:
        return 'استُخلصت تلقائيًا من المحادثات';
      case ExperienceSource.importedData:
        return 'مستوردة';
      case ExperienceSource.system:
        return 'سجّلها النظام';
    }
  }

  /// التقييم الذي تحمله حالة التجربة (لا تقييم رقمي منفصل في البيانات).
  String _experienceStatusLabel(ExperienceStatus status) {
    switch (status) {
      case ExperienceStatus.proposed:
        return 'مقترحة (لم تُراجَع)';
      case ExperienceStatus.verified:
        return 'موثّقة';
      case ExperienceStatus.useful:
        return 'مفيدة';
      case ExperienceStatus.failed:
        return 'فاشلة';
    }
  }

  String _runOutcomeLabel(String outcome) {
    switch (outcome) {
      case 'success':
        return 'نجاح';
      case 'partial':
        return 'نجاح جزئي';
      case 'failure':
        return 'إخفاق';
      default:
        return outcome;
    }
  }

  Widget _buildExperienceStep(ExperienceStep step) {
    final String icon;
    final Color color;
    switch (step.result) {
      case StepResult.success:
        icon = IdriciIcons.checkCircle;
        color = _accent;
        break;
      case StepResult.failure:
        icon = IdriciIcons.closeCircle;
        color = IdriciColors.danger;
        break;
      case StepResult.skipped:
        icon = IdriciIcons.minusCircle;
        color = IdriciColors.textDim;
        break;
    }

    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IdriciIcon(icon, color: color, size: 16),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              step.note.isEmpty ? step.action : '${step.action} — ${step.note}',
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  /// شارة مكان تخزين التجربة: «الخادم» أو «الهاتف».
  Widget _experienceOriginBadge(PanelExperienceOrigin origin) {
    final color = origin == PanelExperienceOrigin.server
        ? IdriciColors.info
        : _accent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        origin.arabicLabel,
        style: TextStyle(
            color: color, fontSize: 11, fontWeight: FontWeight.bold),
      ),
    );
  }

  /// نص حالة التجربة، وإن كانت القيمة غير معروفة تُعرض غير مصنَّفة بلا تخمين.
  String _panelExperienceStatusText(ExperienceStatus? status, String raw) =>
      status == null ? 'غير معروفة ($raw)' : _experienceStatusLabel(status);

  /// عنصر تجربة واحد في القائمة المدمجة: يوزَّع حسب المصدر دون تحويل السجل.
  Widget _buildPanelExperienceItem(PanelExperience x) {
    return KeyedSubtree(
      key: ValueKey(x.key),
      child: x.isPhone
          ? _buildExperienceItem(x.phone!)
          : _buildServerExperienceItem(x.server!),
    );
  }

  /// تجربة الخادم: العنوان والمحتوى والنتيجة والتاريخ والحالة كما سجّلها
  /// الخادم. زر التعطيل عبر [BrainStateCoordinator] (B127B1)؛ بلا حقل مصدر
  /// تعلّم ولا خطوات ولا حذف نهائي، ولا يُخمَّن مصدر التعلم.
  Widget _buildServerExperienceItem(SavedExperience e) {
    final status = ExperienceStatus.fromDb(e.category);
    final failed = status == ExperienceStatus.failed;
    final statusText = _panelExperienceStatusText(status, e.category);

    return ExpansionTile(
      leading: IdriciIcon(
        failed ? IdriciIcons.alertCircle : IdriciIcons.taskDone,
        color: failed ? IdriciColors.danger : _accent,
        size: 20,
      ),
      title: Text(
        e.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Row(
        children: [
          _experienceOriginBadge(PanelExperienceOrigin.server),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'نشطة · $statusText',
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        _buildServerDisableControl(BrainDisableKind.experience, e.id),
        const SizedBox(height: 6),
        if (e.content.isNotEmpty) Text(e.content),
        const SizedBox(height: 6),
        _knowledgeDetail('مكان التخزين', PanelExperienceOrigin.server.arabicLabel),
        _knowledgeDetail(
          'النتيجة',
          e.outcome.isNotEmpty ? e.outcome : 'لم تُسجَّل نتيجتها بعد',
        ),
        _knowledgeDetail('المصدر', 'غير مسجَّل في تجارب الخادم'),
        if (e.conversationId != null)
          _knowledgeDetail('المحادثة', 'مرتبطة بمحادثة على الخادم'),
        if (e.createdAt != null)
          _knowledgeDetail('التاريخ', _formatDate(e.createdAt!)),
        if (e.updatedAt != null &&
            (e.createdAt == null || e.updatedAt!.isAfter(e.createdAt!)))
          _knowledgeDetail('آخر تحديث', _formatDate(e.updatedAt!)),
        _knowledgeDetail('التقييم', statusText),
      ],
    );
  }

  Widget _buildExperienceItem(ExperienceView v) {
    final e = v.experience;
    final failed = e.status == ExperienceStatus.failed;
    final successSteps =
        v.steps.where((s) => s.result == StepResult.success).length;
    final failedSteps =
        v.steps.where((s) => s.result == StepResult.failure).length;

    return ExpansionTile(
      leading: IdriciIcon(
        e.isDisabled
            ? IdriciIcons.block
            : (failed ? IdriciIcons.alertCircle : IdriciIcons.taskDone),
        color: e.isDisabled
            ? IdriciColors.textFaint
            : (failed ? IdriciColors.danger : _accent),
        size: 20,
      ),
      title: Text(
        e.title,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: e.isDisabled ? const TextStyle(color: IdriciColors.textFaint) : null,
      ),
      subtitle: Row(
        children: [
          _experienceOriginBadge(PanelExperienceOrigin.phone),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${e.activity.arabicLabel} · ${_experienceStatusLabel(e.status)}',
              style: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        _buildActivityControls(
          kind: BrainDisableKind.experience,
          id: e.id,
          metadata: e.metadata,
          refresh: _refreshExperiences,
        ),
        if (v.goal.isNotEmpty) Text('الهدف: ${v.goal}'),
        if (v.steps.isEmpty && v.goal.isEmpty) Text(e.content),
        if (v.steps.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            'الخطوات (نجحت $successSteps، أخفقت $failedSteps)',
            style: const TextStyle(
              color: IdriciColors.textDim,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
          for (final s in v.steps) _buildExperienceStep(s),
        ],
        if (v.lessons.isNotEmpty) ...[
          const SizedBox(height: 8),
          const Text(
            'الدروس المستفادة',
            style: TextStyle(
              color: IdriciColors.textDim,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
          for (final k in v.lessons)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('• ${k.content}', style: const TextStyle(fontSize: 13)),
            ),
        ],
        const SizedBox(height: 6),
        _knowledgeDetail(
          'النتيجة',
          v.runOutcome != null
              ? _runOutcomeLabel(v.runOutcome!)
              : (v.completed ? 'مكتملة' : 'لم تُسجَّل نتيجتها بعد'),
        ),
        if (e.outcome.isNotEmpty) _knowledgeDetail('تفاصيل النتيجة', e.outcome),
        _knowledgeDetail('مكان التخزين', PanelExperienceOrigin.phone.arabicLabel),
        _knowledgeDetail('المصدر', _experienceSourceLabel(e.source)),
        if (v.sourceRef != null) _knowledgeDetail('مرجع المصدر', v.sourceRef!),
        _knowledgeDetail('التاريخ', _formatDate(e.createdAt)),
        if (e.updatedAt != e.createdAt)
          _knowledgeDetail('آخر تحديث', _formatDate(e.updatedAt)),
        _knowledgeDetail('التقييم', _experienceStatusLabel(e.status)),
        if (v.confidence != null)
          _knowledgeDetail('الثقة', '${(v.confidence! * 100).round()}%'),
      ],
    );
  }

  /// قسم «التجارب»: تجارب الخادم وتجارب الهاتف في قائمة واحدة، لكل تجربة
  /// شارة مكان تخزينها («الخادم» أو «الهاتف»). أخطاء كل مصدر تظهر بوضوح مع
  /// إعادة المحاولة، وبقية المصدر السليم تبقى معروضة (مثل انقطاع الإنترنت:
  /// تبقى تجارب الهاتف كاملة).
  Widget _buildExperiencesBody() {
    final phone = _experiences;
    final merged = PanelExperience.merge(
      server: _serverExperiences,
      phone: phone?.items ?? const <ExperienceView>[],
    );
    final loadingNothingYet =
        ((_loadingExperiences && phone == null) ||
                (_loadingServerExperiences && !_serverExperiencesLoaded)) &&
            merged.isEmpty &&
            _experiencesError == null &&
            _serverExperiencesError == null;

    if (loadingNothingYet) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    final children = <Widget>[
      if (_serverExperiencesError != null)
        _memorySourceError(
          'تعذر تحميل تجارب الخادم: $_serverExperiencesError',
          _refreshServerExperiences,
        ),
      if (_experiencesError != null)
        _memorySourceError(
          'تعذر تحميل تجارب الهاتف: $_experiencesError',
          _refreshExperiences,
        ),
      if (merged.isEmpty &&
          _serverExperiencesError == null &&
          _experiencesError == null)
        const Padding(
          padding: EdgeInsets.all(20),
          child: Center(child: Text('لا توجد تجارب مسجّلة بعد.')),
        ),
      for (final x in merged) _buildPanelExperienceItem(x),
      if (phone != null && phone.total > phone.items.length)
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
          child: Text(
            'تُعرض أحدث ${phone.items.length} من ${phone.total} من تجارب الهاتف.',
            style: const TextStyle(color: IdriciColors.textDim, fontSize: 12),
          ),
        ),
    ];
    return Column(children: children);
  }

  /// نص عربي لحالة المهارة وفق الحالتين الموجودتين فعلياً (SkillStatus).
  /// لا توجد حالة «مقترحة» للمهارات في البيانات الحالية.
  String _skillStatusLabel(SkillStatus status) {
    switch (status) {
      case SkillStatus.active:
        return 'نشطة';
      case SkillStatus.archived:
        return 'غير نشطة (مؤرشفة)';
    }
  }

  /// نص عربي لمصدر المهارة (القيم من SkillSource).
  String _skillSourceLabel(SkillSource source) {
    switch (source) {
      case SkillSource.user:
        return 'أضفتَها أنت';
      case SkillSource.extracted:
        return 'استُخلصت تلقائيًا من المحادثات';
      case SkillSource.importedData:
        return 'مستوردة';
      case SkillSource.system:
        return 'أنشأها النظام';
    }
  }

  Widget _brainSubhead(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(
        text,
        style: const TextStyle(
          color: IdriciColors.textDim,
          fontSize: 13,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Widget _brainBulletList(List<String> lines, {bool numbered = false}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < lines.length; i++)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              numbered ? '${i + 1}. ${lines[i]}' : '• ${lines[i]}',
              style: const TextStyle(fontSize: 13),
            ),
          ),
      ],
    );
  }

  /// شارة مكان تخزين المهارة: «الخادم» أو «الهاتف».
  Widget _skillOriginBadge(PanelSkillOrigin origin) {
    final color =
        origin == PanelSkillOrigin.server ? IdriciColors.info : _accent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        origin.arabicLabel,
        style: TextStyle(
            color: color, fontSize: 11, fontWeight: FontWeight.bold),
      ),
    );
  }

  /// عنصر مهارة واحد في القائمة المدمجة: يوزَّع حسب المصدر دون تحويل السجل.
  Widget _buildPanelSkillItem(PanelSkill x) {
    return KeyedSubtree(
      key: ValueKey(x.key),
      child: x.isPhone
          ? _buildSkillItem(x.phone!)
          : _buildServerSkillItem(x.server!),
    );
  }

  // ---- نصوص عربية لقيم الخادم (القيم المجهولة تُعرض كما وردت دون تخمين)

  String _serverVersionOriginLabel(String origin) {
    switch (origin) {
      case 'initial':
        return 'الإصدار الأول';
      case 'proposal':
        return 'من مقترح تطوير معتمد';
      case 'rollback':
        return 'رجوع إلى إصدار سابق';
      case 'manual':
        return 'تعديل يدوي';
      default:
        return origin.isEmpty ? 'غير مسجّلة' : origin;
    }
  }

  String _serverProposalStatusLabel(String status) {
    switch (status) {
      case 'pending':
        return 'معلّق (لم يُقرَّر)';
      case 'accepted':
        return 'معتمد';
      case 'rejected':
        return 'مرفوض';
      case 'superseded':
        return 'حلّ محلّه مقترح آخر';
      default:
        return status;
    }
  }

  String _serverActivationKindLabel(String kind) {
    switch (kind) {
      case 'accept':
        return 'اعتماد مقترح';
      case 'rollback':
        return 'رجوع';
      default:
        return kind;
    }
  }

  String _serverActivationStatusLabel(String status) {
    switch (status) {
      case 'active':
        return 'قائم';
      case 'replaced':
        return 'استُبدل بإصدار أحدث';
      case 'rolled_back':
        return 'جرى الرجوع عنه';
      default:
        return status;
    }
  }

  String _serverRunStatusLabel(String status) {
    switch (status) {
      case 'done':
        return 'نجح';
      case 'failed':
        return 'أخفق';
      case 'stopped':
        return 'أوقفه المستخدم';
      default:
        return status;
    }
  }

  String _serverReliabilityLabel(String? level) {
    switch (level) {
      case 'untested':
        return 'لم تُجرَّب';
      case 'experimental':
        return 'تجريبية';
      case 'unreliable':
        return 'غير موثوقة';
      case 'unstable':
        return 'غير مستقرة';
      case 'reliable':
        return 'موثوقة';
      case 'proven':
        return 'مثبتة';
      case null:
        return 'غير مسجّلة';
      default:
        return level ?? 'غير مسجّلة';
    }
  }

  String _percentText(double? rate) =>
      rate == null ? 'غير محسوبة' : '${(rate * 100).round()}%';

  /// سطر نتائج تشغيل (إصدار واحد أو الكل) كما حسبها الخادم.
  String _serverResultsText(ServerSkillResults r) {
    if (r.runs == 0) return 'لا تشغيلات مسجّلة';
    final parts = <String>[
      '${r.runs} تشغيل: نجح ${r.done}، أخفق ${r.failed}',
      if (r.stoppedByUser > 0) 'أوقفه المستخدم ${r.stoppedByUser}',
      'نسبة النجاح ${_percentText(r.successRate)}',
      'الموثوقية: ${_serverReliabilityLabel(r.reliability)}',
      if (r.lastRun != null) 'آخر تشغيل ${_formatDate(r.lastRun!)}',
    ];
    return parts.join(' · ');
  }

  String _failureSpotText(ServerFailureSpot f) {
    final where = [
      if (f.step != null) 'الخطوة ${f.step}',
      if (f.tool.isNotEmpty) 'الأداة ${f.tool}',
      if (f.kind.isNotEmpty) 'النوع ${f.kind}',
    ].join(' · ');
    final n = f.count == null ? '' : ' ×${f.count}';
    final why = (f.reason == null || f.reason!.isEmpty) ? '' : ' — ${f.reason}';
    return '$where$n$why';
  }

  Widget _skillNote(String text) => Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          text,
          style: const TextStyle(color: IdriciColors.textDim, fontSize: 12),
        ),
      );

  /// رسالة خطأ لقسم من تفاصيل مهارة الخادم، مع بقية الأقسام معروضة.
  Widget _serverSkillSectionError(String title, String error, int skillId) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'تعذر تحميل $title: $error',
              style: const TextStyle(color: IdriciColors.warn, fontSize: 12),
            ),
          ),
          TextButton(
            onPressed: () => unawaited(_loadServerSkillDetail(skillId)),
            child: const Text('إعادة المحاولة'),
          ),
        ],
      ),
    );
  }

  Widget _buildServerSkillVersion(ServerSkillVersion v) {
    final r = v.results;
    final a = v.activation;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          border: Border.all(
              color: v.current ? _accent : IdriciColors.line),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              v.current ? 'الإصدار ${v.version} (الحالي)' : 'الإصدار ${v.version}',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            _skillNote('النشأة: ${_serverVersionOriginLabel(v.origin)}'
                '${v.proposalId != null ? ' (المقترح ${v.proposalId})' : ''}'
                '${v.restoredVersion != null ? ' (نصّ الإصدار ${v.restoredVersion})' : ''}'),
            if (v.createdAt != null)
              _skillNote('التاريخ: ${_formatDate(v.createdAt!)}'),
            if (v.reason.isNotEmpty) _skillNote('السبب: ${v.reason}'),
            if (v.summary.isNotEmpty) _skillNote('ملخص التغيير: ${v.summary}'),
            if (v.sameTextAs != null)
              _skillNote('نصّه مطابق لنصّ الإصدار ${v.sameTextAs}'),
            if (a != null)
              _skillNote(
                'التفعيل: ${_serverActivationKindLabel(a.kind)} · '
                '${_serverActivationStatusLabel(a.status)}'
                '${a.activatedAt != null ? ' · ${_formatDate(a.activatedAt!)}' : ''}'
                '${a.approvalNote.isNotEmpty ? ' · ملاحظة الموافقة: ${a.approvalNote}' : ''}',
              ),
            _skillNote(
              r == null
                  ? 'النتائج: غير مسجّلة'
                  : 'النتائج: ${_serverResultsText(r)}',
            ),
            for (final f in v.hotspots) _skillNote('إخفاق: ${_failureSpotText(f)}'),
          ],
        ),
      ),
    );
  }

  /// تفاصيل مهارة الخادم: إصداراتها ومقترحات تطويرها وتفعيلاتها وتشغيلاتها
  /// ونتائجها وإخفاقاتها حيث تتوفر، كل قسم بخطئه وحالته المستقلة.
  List<Widget> _buildServerSkillDetailWidgets(int skillId) {
    final loading = _loadingServerSkillDetails.contains(skillId);
    final d = _serverSkillDetails[skillId];
    if (d == null) {
      return [
        if (loading)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Center(child: CircularProgressIndicator()),
          )
        else
          TextButton(
            onPressed: () => unawaited(_loadServerSkillDetail(skillId)),
            child: const Text('عرض الإصدارات والتشغيلات'),
          ),
      ];
    }
    final versions = [...?d.versions]..sort((a, b) => b.version.compareTo(a.version));
    return [
      if (loading) const LinearProgressIndicator(),
      _brainSubhead('الإصدارات'),
      if (d.historyError != null)
        _serverSkillSectionError('الإصدارات والمقترحات', d.historyError!, skillId)
      else if (versions.isEmpty)
        _skillNote('لا إصدارات مسجّلة.')
      else ...[
        if (d.currentVersion != null)
          _skillNote('الإصدار الحالي: ${d.currentVersion}'),
        for (final v in versions) _buildServerSkillVersion(v),
      ],
      _brainSubhead('مقترحات التطوير'),
      if (d.historyError != null)
        _skillNote('غير متاحة لتعذر تحميل التاريخ.')
      else if ((d.proposals ?? const <ServerSkillProposal>[]).isEmpty)
        _skillNote('لا مقترحات تطوير لهذه المهارة.')
      else
        for (final p in d.proposals!)
          _skillNote(
            'مقترح ${p.id} على الإصدار ${p.baseVersion ?? '؟'}: '
            '${_serverProposalStatusLabel(p.status)}'
            '${p.resultingVersion != null ? ' ← الإصدار ${p.resultingVersion}' : ''}'
            '${p.createdAt != null ? ' · ${_formatDate(p.createdAt!)}' : ''}'
            '${p.summary.isNotEmpty ? '\nالملخص: ${p.summary}' : ''}'
            '${p.reason.isNotEmpty ? '\nالسبب: ${p.reason}' : ''}'
            '${p.decisionNote.isNotEmpty ? '\nملاحظة القرار: ${p.decisionNote}' : ''}',
          ),
      _brainSubhead('التفعيلات والرجوعات'),
      if (d.activationsError != null)
        _serverSkillSectionError('التفعيلات', d.activationsError!, skillId)
      else if ((d.activations ?? const <ServerSkillActivation>[]).isEmpty)
        _skillNote('لا تفعيلات ولا رجوعات مسجّلة.')
      else
        for (final a in d.activations!)
          _skillNote(
            '${_serverActivationKindLabel(a.kind)}: من الإصدار '
            '${a.fromVersion ?? '؟'} إلى ${a.toVersion ?? '؟'} · '
            '${_serverActivationStatusLabel(a.status)}'
            '${a.activatedAt != null ? ' · ${_formatDate(a.activatedAt!)}' : ''}'
            '${a.reason.isNotEmpty ? '\nالسبب: ${a.reason}' : ''}'
            '${a.approvalNote.isNotEmpty ? '\nملاحظة الموافقة: ${a.approvalNote}' : ''}',
          ),
      _brainSubhead('نتائج التشغيل والإخفاقات'),
      if (d.evaluationError != null)
        _serverSkillSectionError('التقييم', d.evaluationError!, skillId)
      else ...[
        _skillNote(d.overall == null
            ? 'الإجمالي: غير مسجّل'
            : 'كل الإصدارات: ${_serverResultsText(d.overall!)}'),
        if (d.currentResults != null)
          _skillNote('الإصدار الحالي: ${_serverResultsText(d.currentResults!)}'),
        for (final f in d.hotspots ?? const <ServerFailureSpot>[])
          _skillNote('بؤرة إخفاق: ${_failureSpotText(f)}'),
      ],
      _brainSubhead('آخر التشغيلات'),
      if (d.runsError != null)
        _serverSkillSectionError('التشغيلات', d.runsError!, skillId)
      else if ((d.runs ?? const <ServerSkillRun>[]).isEmpty)
        _skillNote('لا تشغيلات مسجّلة.')
      else
        for (final r in d.runs!) ...[
          _skillNote(
            'تشغيل الإصدار ${r.version}: ${_serverRunStatusLabel(r.status)} · '
            'خطوات ناجحة ${r.okSteps} من ${r.totalSteps}'
            '${r.createdAt != null ? ' · ${_formatDate(r.createdAt!)}' : ''}',
          ),
          for (final f in r.failures) _skillNote('  إخفاق: ${_failureSpotText(f)}'),
        ],
    ];
  }

  /// مهارة الخادم: الاسم والوصف ونص المهارة الحالي كاملاً، ثم تفاصيلها تُجلب
  /// عند الفتح. زر «تعطيل» عبر [BrainStateCoordinator] (B127B1)؛ لا حقل مصدر
  /// تعلّم ولا حذف نهائي ولا إعادة تفعيل، ولا يُخمَّن مصدر التعلم.
  Widget _buildServerSkillItem(SavedSkill sk) {
    return ExpansionTile(
      leading: const IdriciIcon(IdriciIcons.bolt, color: _accent, size: 20),
      title: Text(sk.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Row(
        children: [
          _skillOriginBadge(PanelSkillOrigin.server),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('نشطة', style: TextStyle(fontSize: 12)),
          ),
        ],
      ),
      onExpansionChanged: (open) {
        if (open && !_serverSkillDetails.containsKey(sk.id)) {
          unawaited(_loadServerSkillDetail(sk.id));
        }
      },
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        _buildServerDisableControl(BrainDisableKind.skill, sk.id),
        _brainSubhead('وظيفة المهارة'),
        Text(sk.description.isNotEmpty ? sk.description : sk.content),
        if (sk.description.isNotEmpty && sk.content.isNotEmpty) ...[
          _brainSubhead('نص المهارة الحالي'),
          Text(sk.content, style: const TextStyle(fontSize: 13)),
        ],
        const SizedBox(height: 6),
        _knowledgeDetail('مكان التخزين', PanelSkillOrigin.server.arabicLabel),
        _knowledgeDetail('المصدر', 'غير مسجَّل في مهارات الخادم'),
        if (sk.createdAt != null)
          _knowledgeDetail('تاريخ الإنشاء', _formatDate(sk.createdAt!)),
        if (sk.updatedAt != null &&
            (sk.createdAt == null || sk.updatedAt!.isAfter(sk.createdAt!)))
          _knowledgeDetail('آخر تحديث', _formatDate(sk.updatedAt!)),
        ..._buildServerSkillDetailWidgets(sk.id),
      ],
    );
  }

  Widget _buildSkillItem(SkillItem item) {
    final v = item.view;
    final skill = v.skill;
    final template = v.template;
    final active = skill.status == SkillStatus.active && !skill.isDisabled;
    final statusText =
        skill.isDisabled ? 'معطلة' : _skillStatusLabel(skill.status);

    return ExpansionTile(
      leading: IdriciIcon(
        skill.isDisabled
            ? IdriciIcons.block
            : (active ? IdriciIcons.bolt : IdriciIcons.archive),
        color: active ? _accent : IdriciColors.textFaint,
        size: 20,
      ),
      title: Text(
        skill.name,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: skill.isDisabled ? const TextStyle(color: IdriciColors.textFaint) : null,
      ),
      subtitle: Row(
        children: [
          _skillOriginBadge(PanelSkillOrigin.phone),
          const SizedBox(width: 8),
          Expanded(
            child: Text(statusText, style: const TextStyle(fontSize: 12)),
          ),
        ],
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        _buildActivityControls(
          kind: BrainDisableKind.skill,
          id: skill.id,
          metadata: skill.metadata,
          refresh: _refreshSkills,
        ),
        _brainSubhead('وظيفة المهارة'),
        Text(skill.description.isNotEmpty ? skill.description : skill.content),
        if (template != null) ...[
          if (template.requirements.isNotEmpty) ...[
            _brainSubhead('المتطلبات'),
            _brainBulletList(template.requirements),
          ],
          if (template.usageConditions.isNotEmpty) ...[
            _brainSubhead('متى تُستخدم'),
            _brainBulletList(template.usageConditions),
          ],
          if (template.steps.isNotEmpty) ...[
            _brainSubhead('الخطوات (وصف نصي فقط، لا تُنفَّذ تلقائيًا)'),
            _brainBulletList(template.steps, numbered: true),
          ],
          if (template.expectedResults.isNotEmpty) ...[
            _brainSubhead('النتائج المتوقعة'),
            _brainBulletList(template.expectedResults),
          ],
        ],
        const SizedBox(height: 6),
        _knowledgeDetail('الحالة', statusText),
        _knowledgeDetail('التوثيق', v.verified ? 'موثّقة' : 'غير موثّقة'),
        if (item.templateVersion != null)
          _knowledgeDetail('إصدار القالب', '${item.templateVersion}'),
        _knowledgeDetail(
          'سجل الإصدارات',
          'غير مسجّل في بيانات المهارات حاليًا',
        ),
        _knowledgeDetail('مكان التخزين', PanelSkillOrigin.phone.arabicLabel),
        _knowledgeDetail(
          'التشغيلات والنتائج والإخفاقات والمقترحات والتفعيلات',
          'غير مسجّلة على الهاتف (تُسجَّل على الخادم فقط)',
        ),
        _knowledgeDetail('المصدر', _skillSourceLabel(skill.source)),
        if (v.isFromExperience)
          _knowledgeDetail(
            'اكتُسبت من تجربة',
            item.originTitle ?? 'تجربة غير متاحة حاليًا',
          ),
        _knowledgeDetail('تاريخ الإنشاء', _formatDate(skill.createdAt)),
        if (skill.updatedAt != skill.createdAt)
          _knowledgeDetail('آخر تحديث', _formatDate(skill.updatedAt)),
      ],
    );
  }

  /// قسم «المهارات»: مهارات الخادم ومهارات الهاتف في قائمة واحدة، لكل مهارة
  /// شارة مكان تخزينها («الخادم» أو «الهاتف»). أخطاء كل مصدر تظهر بوضوح مع
  /// إعادة المحاولة، وبقية المصدر السليم تبقى معروضة (مثل انقطاع الإنترنت:
  /// تبقى مهارات الهاتف كاملة وتفاصيلها).
  Widget _buildSkillsBody() {
    final phone = _skills;
    final merged = PanelSkill.merge(
      server: _serverSkills,
      phone: phone?.items ?? const <SkillItem>[],
    );
    final loadingNothingYet =
        ((_loadingSkills && phone == null) ||
                (_loadingServerSkills && !_serverSkillsLoaded)) &&
            merged.isEmpty &&
            _skillsError == null &&
            _serverSkillsError == null;

    if (loadingNothingYet) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    final children = <Widget>[
      if (_serverSkillsError != null)
        _memorySourceError(
          'تعذر تحميل مهارات الخادم: $_serverSkillsError',
          _refreshServerSkills,
        ),
      if (_skillsError != null)
        _memorySourceError(
          'تعذر تحميل مهارات الهاتف: $_skillsError',
          _refreshSkills,
        ),
      if (merged.isEmpty && _serverSkillsError == null && _skillsError == null)
        const Padding(
          padding: EdgeInsets.all(20),
          child: Center(child: Text('لا توجد مهارات مكتسبة بعد.')),
        ),
      for (final x in merged) _buildPanelSkillItem(x),
      if (phone != null && phone.total > phone.items.length)
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
          child: Text(
            'تُعرض أحدث ${phone.items.length} من ${phone.total} من مهارات الهاتف.',
            style: const TextStyle(color: IdriciColors.textDim, fontSize: 12),
          ),
        ),
    ];
    return Column(children: children);
  }

  Widget _buildLearningSettingsBody() {
    final settings = _learningSettings;

    if (_loadingLearningSettings && settings == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (_learningSettingsError != null && settings == null) {
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Text(
              'تعذر تحميل إعدادات التعلم: $_learningSettingsError',
              textAlign: TextAlign.center,
            ),
            TextButton(
              onPressed: _refreshLearningSettings,
              child: const Text('إعادة المحاولة'),
            ),
          ],
        ),
      );
    }

    if (settings == null) return const SizedBox.shrink();

    final locked = settings.lockedByAdmin;
    final String status;
    if (locked) {
      status = 'التعلم التلقائي موقوف من إعدادات الخادم (المسؤول).';
    } else if (settings.autoLearn) {
      status = 'يتعلم الوكيل تلقائيًا من محادثاتك، وكل ما يتعلمه تراجعه '
          'وتحذفه أنت من الأقسام أعلاه.';
    } else {
      status = 'التعلم التلقائي متوقف مؤقتًا: لن يكتسب الوكيل معلومات '
          'جديدة من المحادثات. الذاكرة والاسترجاع واستخدام ما هو محفوظ '
          'يعملان كالمعتاد.';
    }

    return Column(
      children: [
        SwitchListTile(
          value: settings.autoLearn,
          onChanged: (locked || _savingLearningSettings)
              ? null
              : (on) => unawaited(_setAutoLearn(on)),
          activeColor: _accent,
          title: const Text('التعلم التلقائي'),
          subtitle: Text(status, style: const TextStyle(fontSize: 12)),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(18, 0, 18, 8),
          child: Text(
            'المهارات المقترحة والتغييرات المهمة لا تُفعَّل إلا بموافقتك.',
            style: TextStyle(color: IdriciColors.textDim, fontSize: 12),
          ),
        ),
      ],
    );
  }

  String _learningKindLabel(LearningEventKind kind) {
    switch (kind) {
      case LearningEventKind.newInfo:
        return 'معلومة جديدة';
      case LearningEventKind.correction:
        return 'تصحيح معرفة';
      case LearningEventKind.experience:
        return 'تجربة';
      case LearningEventKind.newSkill:
        return 'مهارة جديدة';
      case LearningEventKind.skillUpdate:
        return 'تحديث مهارة';
    }
  }

  String _learningKindIcon(LearningEventKind kind) {
    switch (kind) {
      case LearningEventKind.newInfo:
        return IdriciIcons.bulb;
      case LearningEventKind.correction:
        return IdriciIcons.editNote;
      case LearningEventKind.experience:
        return IdriciIcons.scroll;
      case LearningEventKind.newSkill:
        return IdriciIcons.tools;
      case LearningEventKind.skillUpdate:
        return IdriciIcons.update;
    }
  }

  /// مصدر الحدث كما هو مخزّن (user / extracted / import / system).
  String _learningSourceLabel(String key) {
    switch (key) {
      case 'user':
        return 'أضفتَه أنت';
      case 'extracted':
        return 'استُخلص تلقائيًا من المحادثات';
      case 'import':
        return 'مستورد';
      case 'system':
        return 'سجّله النظام';
      default:
        return key;
    }
  }

  /// نوع الصف بالعربية للأنواع المعروفة، وإلا القيمة المخزّنة كما هي.
  String _learningTypeLabel(String type) {
    switch (type) {
      case 'note':
        return 'ملاحظة';
      case 'lesson':
        return 'درس مستفاد';
      case 'task_run':
        return 'تشغيل مهمة';
      case 'procedure':
        return 'إجراء';
      default:
        return type;
    }
  }

  String _learningResultLabel(String key) {
    if (key == 'accepted') return 'قبلتَ المعلومة الجديدة';
    return _runOutcomeLabel(key);
  }

  Widget _buildLearningFilters() {
    final range = _learningRange;
    String d(DateTime t) =>
        '${t.year}/${t.month.toString().padLeft(2, '0')}/'
        '${t.day.toString().padLeft(2, '0')}';

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _learningSearch,
            onChanged: (_) => setState(() => _learningShown = _learningPageSize),
            decoration: const InputDecoration(
              isDense: true,
              hintText: 'ابحث في سجل التعلم',
              prefixIcon: IdriciIcon(IdriciIcons.search, size: 20, color: IdriciColors.textDim),
            ),
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: const Text('الكل'),
                    selected: _learningKind == null,
                    onSelected: (_) => setState(() {
                      _learningKind = null;
                      _learningShown = _learningPageSize;
                    }),
                  ),
                ),
                for (final kind in LearningEventKind.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(_learningKindLabel(kind)),
                      selected: _learningKind == kind,
                      onSelected: (on) => setState(() {
                        _learningKind = on ? kind : null;
                        _learningShown = _learningPageSize;
                      }),
                    ),
                  ),
              ],
            ),
          ),
          Row(
            children: [
              TextButton.icon(
                onPressed: _pickLearningRange,
                icon: const IdriciIcon(IdriciIcons.calendarRange, size: 18),
                label: Text(
                  range == null
                      ? 'تصفية بالتاريخ'
                      : '${d(range.start)} - ${d(range.end)}',
                ),
              ),
              if (range != null)
                IconButton(
                  tooltip: 'إلغاء تصفية التاريخ',
                  icon: const IdriciIcon(IdriciIcons.close, size: 18),
                  onPressed: () => setState(() {
                    _learningRange = null;
                    _learningShown = _learningPageSize;
                  }),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLearningEvent(LearningEvent e) {
    return ExpansionTile(
      leading: IdriciIcon(_learningKindIcon(e.kind), color: _accent, size: 20),
      title: Text(e.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${_learningKindLabel(e.kind)} • ${_formatDate(e.at)}',
        style: const TextStyle(fontSize: 12),
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      children: [
        if (e.detail != null && e.detail!.isNotEmpty)
          Text(
            e.kind == LearningEventKind.correction
                ? 'المعلومة المتعارضة المقبولة: ${e.detail}'
                : e.detail!,
          ),
        const SizedBox(height: 6),
        _knowledgeDetail('نوع التعلم', _learningKindLabel(e.kind)),
        _knowledgeDetail('نوع العنصر', _learningTypeLabel(e.type)),
        _knowledgeDetail('المصدر', _learningSourceLabel(e.sourceKey)),
        _knowledgeDetail('تاريخ التعلم', _formatDate(e.at)),
        if (e.resultKey != null)
          _knowledgeDetail('النتيجة', _learningResultLabel(e.resultKey!)),
      ],
    );
  }

  Widget _buildLearningLogBody() {
    final snapshot = _learning;

    if (_loadingLearning && snapshot == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (_learningError != null && snapshot == null) {
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Text(
              'تعذر تحميل سجل التعلم: $_learningError',
              textAlign: TextAlign.center,
            ),
            TextButton(
              onPressed: _refreshLearning,
              child: const Text('إعادة المحاولة'),
            ),
          ],
        ),
      );
    }

    if (snapshot == null || snapshot.events.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(20),
        child: Center(child: Text('لا توجد أحداث تعلّم مسجّلة بعد.')),
      );
    }

    final filtered = LearningLogReader.filter(
      snapshot.events,
      kind: _learningKind,
      query: _learningSearch.text,
      from: _learningRange?.start,
      to: _learningRange?.end,
    );
    final visible = filtered.take(_learningShown).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildLearningFilters(),
        if (filtered.isEmpty)
          const Padding(
            padding: EdgeInsets.all(20),
            child: Center(child: Text('لا نتائج مطابقة للتصفية.')),
          )
        else ...[
          for (final e in visible) _buildLearningEvent(e),
          if (filtered.length > visible.length)
            TextButton(
              onPressed: () => setState(
                () => _learningShown += _learningPageSize,
              ),
              child: Text(
                'عرض المزيد (${filtered.length - visible.length})',
              ),
            ),
        ],
        if (snapshot.truncated)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'يشمل السجل أحدث 500 عنصر من كل مصدر فقط.',
              style: TextStyle(color: IdriciColors.textDim, fontSize: 12),
            ),
          ),
      ],
    );
  }

  /// قسم «حصيلة التعلم»: يعرض ما اكتسبه العقل فعلياً من المعرفة والتجارب
  /// والمهارات والذكريات، باستخدام [LearningOutcomesDashboard] فوق [LearningHub].
  Widget _buildLearningOutcomesBody() {
    return LearningOutcomesDashboard(hub: _learningHub);
  }

  /// قسم «الذكريات»: ذكريات الخادم وذكريات الهاتف في قائمة واحدة، لكل ذكرى
  /// شارة مصدرها («الخادم» أو «الهاتف»). أخطاء كل مصدر تظهر بوضوح مع إعادة
  /// المحاولة، وبقية المصدر السليم يبقى معروضاً.
  Widget _buildMemoriesBody() {
    final phone = _phoneMemories;
    final merged = PanelMemory.merge(
      server: _memories,
      local: phone?.items ?? const <BrainMemory>[],
    );
    final loadingNothingYet = (_loadingMemories || _loadingPhoneMemories) &&
        merged.isEmpty &&
        _memoriesError == null &&
        _phoneMemoriesError == null;

    if (loadingNothingYet) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    final children = <Widget>[
      if (_memoriesError != null)
        _memorySourceError(
          'تعذر تحميل ذكريات الخادم: $_memoriesError',
          _refreshMemories,
        ),
      if (_phoneMemoriesError != null)
        _memorySourceError(
          'تعذر تحميل ذكريات الهاتف: $_phoneMemoriesError',
          _refreshPhoneMemories,
        ),
      if (merged.isEmpty &&
          _memoriesError == null &&
          _phoneMemoriesError == null)
        const Padding(
          padding: EdgeInsets.all(20),
          child: Center(child: Text('لا توجد ذكريات بعد.')),
        ),
      for (final m in merged) _buildPanelMemoryItem(m),
      if (phone != null && phone.total > phone.items.length)
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
          child: Text(
            'تُعرض ${phone.items.length} من ${phone.total} من ذكريات الهاتف.',
            style: const TextStyle(color: IdriciColors.textDim, fontSize: 12),
          ),
        ),
    ];
    return Column(children: children);
  }

  /// رسالة خطأ لأحد مصدري الذكريات مع زر إعادة المحاولة.
  Widget _memorySourceError(String message, Future<void> Function() retry) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
      child: Column(
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: IdriciColors.warn, fontSize: 13),
          ),
          TextButton(
            onPressed: () => unawaited(retry()),
            child: const Text('إعادة المحاولة'),
          ),
        ],
      ),
    );
  }

  /// شارة مصدر الذكرى: «الخادم» أو «الهاتف».
  Widget _memoryOriginBadge(PanelMemoryOrigin origin) {
    final color = origin == PanelMemoryOrigin.server
        ? IdriciColors.info
        : _accent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        origin.arabicLabel,
        style: TextStyle(
            color: color, fontSize: 11, fontWeight: FontWeight.bold),
      ),
    );
  }

  /// معرّف نسخة الهاتف المرتبطة (B127A) بذكرى الخادم [serverId] من الذكريات
  /// المحمّلة فقط، أو null. لا تخمين: الرابط الصريح في `metadata` وحده.
  String? _phoneTwinOfServerMemory(int serverId) {
    for (final p in _phoneMemories?.items ?? const []) {
      final link = BrainIdentityLink.fromMetadata(p.metadata);
      if (link != null && link.serverIds.contains(serverId)) return p.id;
    }
    return null;
  }

  /// عنصر ذكرى واحد: المحتوى والنوع والمصدر والتاريخ والحالة حسب المتوفر.
  /// ذكرى الخادم: زر الحذف النهائي الحالي كما هو (دون تعطيل). ذكرى الهاتف:
  /// تعطيل/إعادة تفعيل وحذف نهائي عبر [BrainItemDisabler] و[BrainItemPurger].
  Widget _buildPanelMemoryItem(PanelMemory m) {
    final disabled = m.activity == BrainItemActivity.disabled;
    final details = <String>[
      'النوع: ${m.typeLabel}',
      'المصدر: ${m.provenanceLabel}',
      if (m.createdAt != null) 'التاريخ: ${_formatDate(m.createdAt!)}',
      if (m.updatedAt != null &&
          m.createdAt != null &&
          m.updatedAt!.isAfter(m.createdAt!))
        'آخر تعديل: ${_formatDate(m.updatedAt!)}',
    ];

    return Padding(
      key: ValueKey(m.key),
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _memoryOriginBadge(m.origin),
              const SizedBox(width: 8),
              IdriciIcon(
                disabled
                    ? IdriciIcons.block
                    : (m.isServer && m.server!.isLearned
                        ? IdriciIcons.sparkles
                        : IdriciIcons.pin),
                color: disabled ? IdriciColors.textFaint : _accent,
                size: 18,
              ),
              const Spacer(),
              if (m.isServer)
                IconButton(
                  tooltip: 'حذف نهائي',
                  icon: const IdriciIcon(IdriciIcons.delete,
                      color: IdriciColors.danger),
                  onPressed: () => unawaited(_deleteMemory(m.server!)),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            m.content,
            style: TextStyle(color: disabled ? IdriciColors.textFaint : null),
          ),
          for (final line in details)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                line,
                style: const TextStyle(color: IdriciColors.textDim, fontSize: 12),
              ),
            ),
          if (m.isServer)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: _buildServerDisableControl(
                BrainDisableKind.memory,
                m.server!.id,
                phoneId: _phoneTwinOfServerMemory(m.server!.id),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: _buildActivityControls(
                kind: BrainDisableKind.memory,
                id: m.localId!,
                metadata: m.metadata,
                refresh: _refreshPhoneMemories,
              ),
            ),
          const Divider(height: 8, color: IdriciColors.line),
        ],
      ),
    );
  }

  Widget _buildConversationsDrawer() {
    return Drawer(
      backgroundColor: IdriciColors.raised,
      width: 310,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
              child: FilledButton.icon(
                onPressed: () {
                  _closePanel();
                  unawaited(_newConversation());
                },
                style: FilledButton.styleFrom(
                  backgroundColor: _accent,
                  foregroundColor: IdriciColors.onAccent,
                  minimumSize: const Size.fromHeight(48),
                ),
                icon: const IdriciIcon(IdriciIcons.plus, size: 22, color: IdriciColors.onAccent),
                label: const Text('محادثة جديدة'),
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(18, 8, 18, 4),
              child: Text(
                'المحادثات',
                style: TextStyle(color: IdriciColors.textDim, fontSize: 13),
              ),
            ),
            Expanded(child: _buildConversationList()),
            const Divider(height: 1, color: IdriciColors.line),
            SwitchListTile(
              value: _syncConsentState == SyncConsent.granted,
              onChanged: (on) => unawaited(_setSyncConsent(on)),
              activeColor: _accent,
              secondary: const IdriciIcon(IdriciIcons.sync, color: _accent),
              title: const Text('مزامنة المحادثات مع الخادم'),
              subtitle: Text(
                _syncConsentState == SyncConsent.granted
                    ? 'مفعّلة: تُرسل محادثاتك المحفوظة ورسائلك المعلّقة.'
                    : _syncConsentState == SyncConsent.declined
                        ? 'متوقفة: بياناتك على هاتفك فقط.'
                        : 'لم تُحدَّد بعد: لا يُرسل شيء قبل موافقتك.',
                style: const TextStyle(fontSize: 12),
              ),
            ),
            SwitchListTile(
              value: _brainItemsConsentState == SyncConsent.granted,
              onChanged: (on) => unawaited(_setBrainItemsConsent(on)),
              activeColor: _accent,
              secondary: const IdriciIcon(IdriciIcons.brain, color: _accent),
              title: const Text('إرسال الذكريات والتجارب والمهارات'),
              subtitle: Text(
                _brainItemsConsentState == SyncConsent.granted
                    ? 'مفعّل: تُرسل ذكرياتك وتجاربك ومهاراتك (دون المحادثات).'
                    : _brainItemsConsentState == SyncConsent.declined
                        ? 'متوقف: هذه العناصر على هاتفك فقط.'
                        : 'لم يُحدَّد بعد: لا يُرسل شيء قبل موافقتك.',
                style: const TextStyle(fontSize: 12),
              ),
            ),
            SwitchListTile(
              value: _deferredConsentState == SyncConsent.granted,
              onChanged: (on) => unawaited(_setDeferredConsent(on)),
              activeColor: _accent,
              secondary: const IdriciIcon(IdriciIcons.help, color: _accent),
              title: const Text('إرسال الأسئلة المؤجلة للخادم'),
              subtitle: Text(
                _deferredConsentState == SyncConsent.granted
                    ? 'مفعّل: تُرسل أسئلة عجز عنها عقل الهاتف (ليست إجابات).'
                    : _deferredConsentState == SyncConsent.declined
                        ? 'متوقف: الأسئلة المؤجلة على هاتفك فقط.'
                        : 'لم يُحدَّد بعد: لا يُرسل شيء قبل موافقتك.',
                style: const TextStyle(fontSize: 12),
              ),
            ),
            ListTile(
              leading: const IdriciIcon(IdriciIcons.disk, color: _accent),
              title: const Text('التخزين الخارجي'),
              onTap: () {
                _closePanel();
                unawaited(showStorageSettingsSheet(context));
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildConversationList() {
    if (_loadingConversations && _conversations.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_conversationsError != null && _conversations.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'تعذر جلب المحادثات:\n$_conversationsError',
                textAlign: TextAlign.center,
              ),
              TextButton(
                onPressed: _refreshConversations,
                child: const Text('إعادة المحاولة'),
              ),
            ],
          ),
        ),
      );
    }

    if (_conversations.isEmpty) {
      return const Center(child: Text('لا توجد محادثات محفوظة بعد.'));
    }

    return RefreshIndicator(
      onRefresh: _refreshConversations,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        itemCount: _conversations.length,
        itemBuilder: (context, index) {
          final c = _conversations[index];
          final selected = c.id == _conversationId;

          return ListTile(
            selected: selected,
            selectedTileColor: IdriciColors.accentSoft,
            selectedColor: IdriciColors.accentDeep,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            contentPadding: const EdgeInsets.fromLTRB(14, 0, 6, 0),
            dense: true,
            title: Text(
              c.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: PopupMenuButton<String>(
              icon: const IdriciIcon(IdriciIcons.more, size: 22, color: IdriciColors.textDim),
              color: IdriciColors.surface,
              onSelected: (value) {
                if (value == 'rename') {
                  unawaited(_renameConversation(c));
                } else if (value == 'delete') {
                  unawaited(_deleteConversation(c));
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'rename', child: Text('إعادة تسمية')),
                PopupMenuItem(
                  value: 'delete',
                  child: Text(
                    'حذف',
                    style: TextStyle(color: IdriciColors.danger),
                  ),
                ),
              ],
            ),
            onTap: () {
              _closePanel();
              unawaited(_loadConversation(c.id));
            },
          );
        },
      ),
    );
  }

  // ------------------------------------------------ voice output

  Future<void> _speak(String reply) async {
    _setAgent(AgentState.speaking);

    try {
      await _voice.speak(reply, _language);
    } catch (_) {
      // TTS failure should not break the conversation.
    }

    if (!mounted || _state != AgentState.speaking) return;

    _setAgent(AgentState.idle);

    if (_handsFree) {
      unawaited(_startListening());
    }
  }

  // ------------------------------------------------ actions

  Future<void> _cycleLanguage() async {
    if (_state == AgentState.listening) {
      _submitted = true;
      await _voice.cancelListening();
      _setAgent(AgentState.idle);
    }

    if (!mounted) return;

    setState(() {
      _languageIndex =
          (_languageIndex + 1) % voiceLanguages.length;
    });
  }

  void _toggleHandsFree() {
    setState(() => _handsFree = !_handsFree);

    _showSnack(
      _handsFree
          ? 'المحادثة الحرة مفعّلة: أستمع تلقائيًا بعد كل رد.'
          : 'المحادثة الحرة متوقفة.',
    );
  }

  // ------------------------------------------------ UI

  String get _statusText {
    switch (_state) {
      case AgentState.listening:
        return _partial.isEmpty ? 'أستمع إليك...' : _partial;
      case AgentState.thinking:
        return 'أفكر...';
      case AgentState.speaking:
        return 'أتحدث... (اضغط لإيقافي)';
      case AgentState.idle:
        return 'اضغط الميكروفون وتحدث، أو اكتب رسالتك';
    }
  }

  String get _micIcon {
    switch (_state) {
      case AgentState.listening:
        return IdriciIcons.stop;
      case AgentState.speaking:
        return IdriciIcons.volumeOff;
      case AgentState.thinking:
      case AgentState.idle:
        return IdriciIcons.mic;
    }
  }

  /// ارتفاع منصّة المجسم: يتكيف مع المساحة المتاحة فعلاً (تشمل لوحة المفاتيح
  /// لأن الجسم يتقلص معها) ويترك دائماً حداً أدنى للمحادثة وشريط الكتابة،
  /// فلا يغطي المجسم نصاً ولا أزرار تحكم.
  double _stageHeightFor(double available, bool keyboardOpen) {
    const chromeHeight = AvatarStage.chromeHeight;
    const composerHeight = 76.0;
    const minTranscript = 150.0;
    const minStage = 96.0;

    final desired = available * (keyboardOpen ? 0.22 : 0.40);
    final room =
        available - chromeHeight - composerHeight - minTranscript;
    final maxStage = room < minStage ? minStage : room;

    return desired.clamp(minStage, maxStage).toDouble();
  }

  PreferredSizeWidget _buildTopBar() {
    return AppBar(
      backgroundColor: IdriciColors.bg,
      automaticallyImplyLeading: false,
      toolbarHeight: 60,
      leading: IdriciToolButton(
        tooltip: 'المحادثات',
        onPressed: _openConversationsPanel,
        icon: IdriciIcons.chats,
      ),
      titleSpacing: 0,
      title: const IdriciBrand(),
      actions: [
        IdriciLanguageChip(
          label: _language.label,
          onPressed: _cycleLanguage,
        ),
        IdriciToolButton(
          tooltip: 'الوكلاء',
          onPressed: _openAgents,
          icon: IdriciIcons.agents,
        ),
        IdriciToolButton(
          tooltip: 'مخ الوكيل',
          onPressed: _openBrainPanel,
          icon: IdriciIcons.brain,
        ),
        const SizedBox(width: IdriciSpace.sm),
      ],
    );
  }

  /// أزرار التحكم على حافة منصّة الروبوت: الكاميرا، رؤية الذكاء الاصطناعي لي،
  /// والمحادثة الحرة. (كانت في الشريط العلوي وضاق بها على الهواتف الصغيرة.)
  Widget _buildDock() {
    return ValueListenableBuilder<TrackingStatus>(
      valueListenable: _avatar.tracking,
      builder: (context, status, _) {
        final on = status == TrackingStatus.on;
        final loading = status == TrackingStatus.loading;

        return IdriciDock(
          children: [
            IdriciDockButton(
              tooltip: on ? 'إيقاف الكاميرا' : 'ليراني المجسم (الكاميرا)',
              onPressed: _toggleTracking,
              icon: on ? IdriciIcons.video : IdriciIcons.videoOff,
              active: on,
              busy: loading,
            ),
            if (on)
              IdriciDockButton(
                tooltip: _aiSeesMe
                    ? 'الذكاء الاصطناعي يراني (اضغط للإيقاف)'
                    : 'السماح للذكاء الاصطناعي برؤيتي',
                onPressed: _toggleAiSeesMe,
                icon: _aiSeesMe ? IdriciIcons.eye : IdriciIcons.eyeOff,
                active: _aiSeesMe,
              ),
            IdriciDockButton(
              tooltip: 'العالم الافتراضي',
              onPressed: _enterWorld,
              icon: IdriciIcons.world,
            ),
            IdriciDockButton(
              tooltip: 'المحادثة الحرة',
              onPressed: _toggleHandsFree,
              icon: _handsFree ? IdriciIcons.ear : IdriciIcons.earOff,
              active: _handsFree,
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final keyboardOpen = MediaQuery.of(context).viewInsets.bottom > 0;

    return PopScope<void>(
      canPop: !_worldExpanded,
      onPopInvoked: (didPop) {
        if (!didPop && _worldExpanded) {
          _world?.resetExpanded();
          _setWorldExpanded(false);
        }
      },
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: IdriciColors.bg,
        drawer: _buildConversationsDrawer(),
        onDrawerChanged: (open) {
          if (open) unawaited(_refreshConversations());
        },
        endDrawer: _buildBrainDrawer(),
        onEndDrawerChanged: (open) {
          if (_brainPage != null) setState(() => _brainPage = null);
          if (open) {
            unawaited(_refreshMemories());
            unawaited(_refreshPhoneMemories());
            unawaited(_refreshKnowledge());
            unawaited(_refreshExperiences());
            unawaited(_refreshServerExperiences());
            unawaited(_refreshSkills());
            unawaited(_refreshServerSkills());
            unawaited(_refreshLearning());
            unawaited(_refreshLearningSettings());
          }
        },
        appBar: _worldExpanded ? null : _buildTopBar(),
        body: _worldExpanded && _world != null
            ? Stack(
                fit: StackFit.expand,
                children: [
                  WorldView(controller: _world!),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: SafeArea(child: _buildWorldExitButton()),
                  ),
                ],
              )
            : SafeArea(
                child: LayoutBuilder(
                  builder: (context, box) {
                    return Column(
                      children: [
                        AvatarStage(
                          height: _stageHeightFor(box.maxHeight, keyboardOpen),
                          dock: _worldMode ? null : _buildDock(),
                          status: IdriciStatusLine(state: _state, text: _statusText),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              Offstage(
                                offstage: _worldMode,
                                child: AvatarView(controller: _avatar),
                              ),
                              if (_worldMode && _world != null) ...[
                                WorldView(controller: _world!),
                                Positioned(
                                  top: 8,
                                  right: 8,
                                  child: _buildWorldExitButton(),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (!_worldExpanded)
                          Expanded(child: _buildTranscript()),
                        if (!_worldExpanded) _buildInputBar(),
                      ],
                    );
                  },
                ),
              ),
      ),
    );
  }

  /// زر العودة إلى الواقع: يملكه Flutter (لا الصفحة) فيعمل حتى لو تعطّل العالم.
  Widget _buildWorldExitButton() {
    return Material(
      color: IdriciColors.accent,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: _exitWorld,
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text(
            'العودة إلى الواقع',
            style: TextStyle(
              color: IdriciColors.onAccent,
              fontWeight: FontWeight.w800,
              fontSize: 13,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTranscript() {
    if (_messages.isEmpty) {
      return const IdriciEmptyHint();
    }

    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      itemCount: _messages.length,
      itemBuilder: (context, index) {
        final message = _messages[index];

        return IdriciMessage(
          text: message.text,
          isUser: message.role == 'user',
          isError: message.isError,
          withImage: message.withImage,
          isLocal: message.isLocal,
          isPending: message.isPending,
          images: message.images,
        );
      },
    );
  }

  Widget _buildInputBar() {
    return IdriciComposer(
      controller: _input,
      hint: 'اكتب طلبك هنا...',
      busy: _state == AgentState.thinking,
      listening: _state == AgentState.listening,
      micIcon: _micIcon,
      onSend: _sendTyped,
      onMic: _onMicPressed,
      onModelMenu: _openModelMenu,
      onAttach: _openAttachMenu,
      hasAttachments: _attachments.isNotEmpty,
      attachmentStrip: _buildAttachmentStrip(),
    );
  }
}
