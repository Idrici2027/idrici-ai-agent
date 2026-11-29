import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

import '../chat_api.dart';
import 'brain_experience.dart';
import 'brain_item_purger.dart' show BrainPurgeKind;
import 'brain_knowledge.dart';
import 'brain_memory.dart' show DuplicatePolicy;
import 'brain_storage.dart';
import 'experience_repository.dart';
import 'knowledge_repository.dart';

/// مكتبة الأساليب (C3) — الجانب المحلي على الهاتف.
///
/// لا مستودع ولا جدول ولا ترحيلة جديدة، ولا محرك بحث أو تعلّم جديد:
///  * **المعرفة المكتسبة** تُحفظ صفوف `knowledge` عادية (نوع `method_section`)
///    عبر [KnowledgeRepository] الموجود؛ فيجدها محرك البحث واسترجاع المحادثة
///    الحاليان تلقائياً ويستفيد منها الوكيل عند الحاجة دون إلزامه بأسلوب.
///  * **نتائج الامتحانات** تُحفظ صفوف `experiences` (نوع `method_exam`) عبر
///    [ExperienceRepository]، فتظهر في «سجل التعلم» الحالي بعلامتها ونتيجتها.
///  * **سجل الأساليب** (الأسماء والحالات والمراجع والشروحات المحفوظة والامتحانات)
///    ملف JSON صغير `idrici_methods.json` خارج قاعدة العقل بالنمط نفسه الذي
///    يستخدمه `FileBrainPendingStore`. السبب: **اسم الأسلوب المحفوظ ليس تعلماً**،
///    ولو حُفظ صف معرفة لظهر في سجل التعلم كأنه معلومة مكتسبة.
///
/// البحث والشرح والامتحان تتم على الخادم (له وحده مزوّد النموذج وجالب
/// المصادر)، والتطبيق يحفظ النتيجة محلياً ليعمل بلا إنترنت.

/// أنواع الصفوف التي تنشئها المكتبة (تُستخدم للتعرف عليها عند الحذف).
const String methodSectionType = 'method_section';
const String methodExamType = 'method_exam';

/// مفتاح الوصم داخل `metadata`: لا يُحذف أي صف بدونه.
const String methodMetaKey = 'methodLibrary';

enum MethodStatus {
  /// الاسم محفوظ فقط (ليس تعلماً).
  added('added'),

  /// البحث جارٍ.
  researching('researching'),

  /// حُفظت معرفة موثَّقة بمصدر واحد.
  learned('learned'),

  /// حُفظت معرفة موثَّقة بمصدرين مستقلين فأكثر.
  ready('ready'),

  /// فشل البحث ويحتاج إعادة المحاولة.
  failed('failed');

  const MethodStatus(this.dbValue);
  final String dbValue;

  static MethodStatus fromDb(Object? v) {
    for (final s in MethodStatus.values) {
      if (s.dbValue == v) return s;
    }
    return MethodStatus.added;
  }
}

/// خطأ مكتبة الأساليب برسالة عربية تُعرض كما هي.
class MethodLibraryException implements Exception {
  MethodLibraryException(this.message, {this.offline = false});
  final String message;

  /// تعذّر الأمر بسبب انقطاع الاتصال (لا بسبب خلل في الطلب).
  final bool offline;

  @override
  String toString() => message;
}

/// تسميات اللغات المدعومة.
const Map<String, String> methodLanguages = {
  'ar': 'العربية',
  'fr': 'Français',
  'en': 'English',
};

/// المستويات الستة (1..6).
const List<String> methodLevelNames = [
  'تأسيسي',
  'جامعي',
  'ماستر',
  'متقدم',
  'دكتوراه',
  'بحثي متخصص',
];

/// حالة الأسلوب كما تُعرض للمستخدم.
String methodStatusLabel(MethodStatus s, {bool waiting = false}) {
  switch (s) {
    case MethodStatus.added:
      return waiting ? 'مضاف — بانتظار الاتصال' : 'مضاف';
    case MethodStatus.researching:
      return 'البحث جارٍ';
    case MethodStatus.learned:
      return 'تم التعلم';
    case MethodStatus.ready:
      return 'جاهز';
    case MethodStatus.failed:
      return 'فشل — أعد المحاولة';
  }
}

/// أسماء أقسام حزمة المعرفة بالعربية.
const Map<String, String> methodSectionTitles = {
  'definition': 'التعريف',
  'history': 'التاريخ',
  'motivation': 'سبب ظهور الأسلوب',
  'problem_solved': 'المشكلة التي يحلها',
  'steps': 'آلية العمل',
  'equations': 'المعادلات',
  'applications': 'التطبيقات',
  'advantages': 'المميزات',
  'disadvantages': 'العيوب',
  'comparisons': 'المقارنة مع أساليب أخرى',
  'key_terms': 'مصطلحات أساسية',
  'pitfalls': 'أخطاء شائعة',
};

/// أسباب الفشل القادمة من الخادم بالعربية.
String methodErrorText(String? code) {
  switch (code) {
    case 'no_sources':
      return 'لم يُعثر على مصادر نصية موثوقة تذكر هذا الاسم. تحقق من '
          'الاسم (يفضَّل بالإنجليزية) ثم أعد المحاولة.';
    case 'unverifiable':
      return 'وُجدت مصادر لكن تعذّر ربط المعرفة المولَّدة بها، فلم تُحفظ.';
    case 'weak_sources':
      return 'وُجدت نتائج لكنها تذكر الاسم عرضاً ولا تشرح الأسلوب، فلم تُعتمد.';
    case 'low_confidence':
      return 'لم تبلغ جودة التعرف على الأسلوب الحد المطلوب، فلم تُحفظ معرفته.';
    case 'strategies_exhausted':
      return 'جُرّبت طرق البحث المتاحة لهذا الاسم قريباً دون نتيجة. جرّب اسماً '
          'أدق أو بالإنجليزية، أو أعد المحاولة بعد أيام.';
    case 'time_budget':
      return 'انتهت مهلة البحث قبل العثور على مصدر موثوق. أعد المحاولة.';
    case 'ambiguous':
      return 'الاسم يحتمل أكثر من أسلوب. حدّد المقصود.';
    case 'bad_model_output':
      return 'ردّ النموذج غير صالح. أعد المحاولة.';
    case 'provider_failed':
    case 'provider_empty':
      return 'تعذّر استخدام نموذج الذكاء الاصطناعي الآن. أعد المحاولة لاحقاً.';
    case 'exam_invalid':
      return 'تعذّر توليد امتحان صالح. أعد المحاولة.';
    case 'explain_incomplete':
      return 'تعذّر استكمال الشرح (محاور أساسية ناقصة). أعد المحاولة.';
    case 'no_pack':
      return 'حزمة المعرفة المحفوظة ناقصة؛ أعد المحاولة ليعاد بناؤها.';
    case 'bad_name':
      return 'اسم الأسلوب غير صالح.';
    default:
      return 'فشل غير متوقع${code == null ? '' : ' ($code)'}.';
  }
}

// ======================================================================
// السجل
// ======================================================================

/// سجل أسلوب واحد. قابل للتعديل داخل [MethodLibrary] فقط.
class MethodRecord {
  MethodRecord({
    required this.id,
    required this.name,
    required this.addedAt,
    DateTime? updatedAt,
    this.status = MethodStatus.added,
    this.waiting = false,
    this.error,
    this.lastUpdateError,
    this.researchedAt,
    this.verificationLevel = 'none',
    this.summaryAr = '',
    this.pack,
    List<Map<String, dynamic>>? sources,
    List<Map<String, dynamic>>? references,
    List<Map<String, dynamic>>? reviewRefs,
    List<String>? knowledgeIds,
    Map<String, List<Map<String, dynamic>>>? explanations,
    List<Map<String, dynamic>>? deepDives,
    List<Map<String, dynamic>>? exams,
    Map<String, Map<String, dynamic>>? explanationGaps,
    this.recognition,
    List<Map<String, dynamic>>? recognitionFailures,
    this.pendingClarification,
  })  : updatedAt = updatedAt ?? addedAt,
        recognitionFailures = recognitionFailures ?? [],
        sources = sources ?? [],
        references = references ?? [],
        reviewRefs = reviewRefs ?? [],
        knowledgeIds = knowledgeIds ?? [],
        explanations = explanations ?? {},
        deepDives = deepDives ?? [],
        explanationGaps = explanationGaps ?? {},
        exams = exams ?? [];

  final String id;
  String name;
  MethodStatus status;

  /// الاسم محفوظ لكن البحث مؤجَّل بسبب انقطاع الاتصال.
  bool waiting;

  /// سبب آخر فشل بحث (عند status = failed).
  String? error;

  /// فشل تحديث لاحق لأسلوب متعلَّم (تبقى معرفته القديمة صالحة).
  String? lastUpdateError;

  final DateTime addedAt;
  DateTime updatedAt;
  DateTime? researchedAt;

  /// none | single | strong — درجة التحقق من المصادر.
  String verificationLevel;
  String summaryAr;

  /// حزمة المعرفة الموثَّقة (للشرح والامتحان دون إنترنت).
  Map<String, dynamic>? pack;
  List<Map<String, dynamic>> sources;
  List<Map<String, dynamic>> references;

  /// مراجع للمراجعة فقط (فيديو/امتحان/روابط): غير مُتحقَّق منها ولا تُبنى عليها معرفة.
  List<Map<String, dynamic>> reviewRefs;

  /// معرّفات صفوف المعرفة التي أنشأها هذا الأسلوب.
  List<String> knowledgeIds;

  /// الشروح المحفوظة: لغة ← أقسام.
  Map<String, List<Map<String, dynamic>>> explanations;

  /// ثغرات الشروح الجزئية: لغة ← {missing: [محاور ناقصة], tries: محاولات استكمال}.
  /// الشرح الصالح يُحفظ ولو ناقصاً، ويُستكمل مرة محدودة لا في كل فتح.
  Map<String, Map<String, dynamic>> explanationGaps;

  /// شروح «تعمّق أكثر»: {lang, focus, at, sections}.
  List<Map<String, dynamic>> deepDives;

  /// سجل الامتحانات المصحَّحة (الأحدث آخراً).
  List<Map<String, dynamic>> exams;

  /// نتيجة التعرف الناجح (S01): الاسم المعتمد والصيغ البديلة والمجال
  /// والمصادر الموثوقة والثقة. يعيد التطبيق إرسالها للخادم فيتجنب بحثاً كاملاً.
  Map<String, dynamic>? recognition;

  /// أسباب فشل التعرف واستراتيجيات البحث المستخدمة (الأحدث آخراً، حتى 10).
  List<Map<String, dynamic>> recognitionFailures;

  /// التباس ينتظر جواب المستخدم: {question, candidates:[{id,label,...}]}.
  Map<String, dynamic>? pendingClarification;

  /// هل توجد معرفة مكتسبة فعلاً (لا يكفي الاسم).
  ///
  /// لا تتبع الحالة الجارية: أسلوب متعلَّم يُحدَّث الآن (`researching`) أو
  /// فشل تحديثه، أو فُقدت حزمته وبقيت صفوف معرفته، يبقى صالحاً للشرح والامتحان
  /// (الحزمة تُعاد بناؤها محلياً عند الحاجة). الاسم وحده ليس معرفة.
  bool get hasKnowledge => hasUsablePack || knowledgeIds.isNotEmpty;

  /// حزمة فيها قسم واحد على الأقل (يكفي لتوليد شرح أو امتحان).
  bool get hasUsablePack {
    final p = pack;
    if (p == null) return false;
    final secs = p['sections'];
    return secs is List && secs.any((e) => e is Map);
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'status': status.dbValue,
        'waiting': waiting,
        'error': error,
        'lastUpdateError': lastUpdateError,
        'addedAt': addedAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'researchedAt': researchedAt?.toUtc().toIso8601String(),
        'verificationLevel': verificationLevel,
        'summaryAr': summaryAr,
        'pack': pack,
        'sources': sources,
        'references': references,
        'reviewRefs': reviewRefs,
        'knowledgeIds': knowledgeIds,
        'explanations': explanations,
        'explanationGaps': explanationGaps,
        'deepDives': deepDives,
        'exams': exams,
        'recognition': recognition,
        'recognitionFailures': recognitionFailures,
        'pendingClarification': pendingClarification,
      };

  static List<Map<String, dynamic>> _maps(Object? v) => v is List
      ? [
          for (final e in v)
            if (e is Map) Map<String, dynamic>.from(e),
        ]
      : <Map<String, dynamic>>[];

  /// يعيد null إن كان السجل تالفاً (يُهمل ولا يكسر بقية القائمة).
  static MethodRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    final added = DateTime.tryParse('${raw['addedAt']}');
    if (id is! String || id.isEmpty || name is! String || added == null) {
      return null;
    }
    final expl = <String, List<Map<String, dynamic>>>{};
    final rawExpl = raw['explanations'];
    if (rawExpl is Map) {
      rawExpl.forEach((k, v) => expl['$k'] = _maps(v));
    }
    final packRaw = raw['pack'];
    final gaps = <String, Map<String, dynamic>>{};
    final rawGaps = raw['explanationGaps'];
    if (rawGaps is Map) {
      rawGaps.forEach((k, v) {
        if (v is Map) gaps['$k'] = Map<String, dynamic>.from(v);
      });
    }
    return MethodRecord(
      id: id,
      name: name,
      addedAt: added.toUtc(),
      updatedAt: DateTime.tryParse('${raw['updatedAt']}')?.toUtc(),
      status: MethodStatus.fromDb(raw['status']),
      waiting: raw['waiting'] == true,
      error: raw['error'] as String?,
      lastUpdateError: raw['lastUpdateError'] as String?,
      researchedAt: DateTime.tryParse('${raw['researchedAt']}')?.toUtc(),
      verificationLevel: (raw['verificationLevel'] ?? 'none').toString(),
      summaryAr: (raw['summaryAr'] ?? '').toString(),
      pack: packRaw is Map ? Map<String, dynamic>.from(packRaw) : null,
      sources: _maps(raw['sources']),
      references: _maps(raw['references']),
      reviewRefs: _maps(raw['reviewRefs']),
      knowledgeIds: [
        for (final k in (raw['knowledgeIds'] as List? ?? const []))
          if (k is String) k,
      ],
      explanations: expl,
      explanationGaps: gaps,
      deepDives: _maps(raw['deepDives']),
      exams: _maps(raw['exams']),
      recognition: raw['recognition'] is Map
          ? Map<String, dynamic>.from(raw['recognition'] as Map)
          : null,
      recognitionFailures: _maps(raw['recognitionFailures']),
      pendingClarification: raw['pendingClarification'] is Map
          ? Map<String, dynamic>.from(raw['pendingClarification'] as Map)
          : null,
    );
  }
}

/// مخزن ملف السجل (قابل للاستبدال في الاختبارات).
abstract class MethodRegistryStore {
  Future<String?> read();
  Future<void> write(String json);
}

/// `<application support dir>/idrici_methods.json` بكتابة ذرّية (ملف مؤقت ثم
/// إعادة تسمية) كي لا يبقى ملف نصف مكتوب.
class FileMethodRegistryStore implements MethodRegistryStore {
  FileMethodRegistryStore({Future<Directory> Function()? baseDirectory})
      : _baseDirectory = baseDirectory ?? getApplicationSupportDirectory;

  static const String fileName = 'idrici_methods.json';
  final Future<Directory> Function() _baseDirectory;

  Future<File> _file() async =>
      File('${(await _baseDirectory()).path}${Platform.pathSeparator}$fileName');

  @override
  Future<String?> read() async {
    final f = await _file();
    if (!await f.exists()) return null;
    return f.readAsString();
  }

  @override
  Future<void> write(String json) async {
    final f = await _file();
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(json, flush: true);
    await tmp.rename(f.path);
  }
}

class MemoryMethodRegistryStore implements MethodRegistryStore {
  String? content;
  @override
  Future<String?> read() async => content;
  @override
  Future<void> write(String json) async => content = json;
}

// ======================================================================
// الاتصال بالخادم
// ======================================================================

/// واجهة الاتصال (تُستبدل في الاختبارات). التنفيذ الفعلي فوق [ChatApi].
abstract class MethodRemote {
  /// [known]/[history]/[clarification]/[havePack]/[refresh] (S01) تتيح للخادم
  /// الاستفادة من التعرف المحفوظ وتجنب تكرار استراتيجيات فاشلة وحسم الالتباس.
  Future<Map<String, dynamic>> research(
    String name, {
    Map<String, dynamic>? known,
    List<Map<String, dynamic>> history = const [],
    Map<String, dynamic>? clarification,
    bool havePack = false,
    bool refresh = false,
  });
  Future<Map<String, dynamic>> explain({
    required String name,
    required String lang,
    required Map<String, dynamic> pack,
    String? focus,
  });
  Future<Map<String, dynamic>> exam({
    required String name,
    required String lang,
    required int level,
    required Map<String, dynamic> pack,
    required List<String> avoid,
  });
  Future<Map<String, dynamic>> grade({
    required Map<String, dynamic> exam,
    required Map<String, String> answers,
    required String lang,
  });
}

/// ينفّذ [MethodRemote] فوق [ChatApi] الموجود (الرأس والمفتاح والمهلة نفسها).
class ChatApiMethodRemote implements MethodRemote {
  ChatApiMethodRemote(this._api);
  final ChatApi _api;

  @override
  Future<Map<String, dynamic>> research(
    String name, {
    Map<String, dynamic>? known,
    List<Map<String, dynamic>> history = const [],
    Map<String, dynamic>? clarification,
    bool havePack = false,
    bool refresh = false,
  }) =>
      _api.researchMethod(name,
          known: known,
          history: history,
          clarification: clarification,
          havePack: havePack,
          refresh: refresh);

  @override
  Future<Map<String, dynamic>> explain({
    required String name,
    required String lang,
    required Map<String, dynamic> pack,
    String? focus,
  }) =>
      _api.explainMethod(name: name, lang: lang, pack: pack, focus: focus);

  @override
  Future<Map<String, dynamic>> exam({
    required String name,
    required String lang,
    required int level,
    required Map<String, dynamic> pack,
    required List<String> avoid,
  }) =>
      _api.examMethod(
          name: name, lang: lang, level: level, pack: pack, avoid: avoid);

  @override
  Future<Map<String, dynamic>> grade({
    required Map<String, dynamic> exam,
    required Map<String, String> answers,
    required String lang,
  }) =>
      _api.gradeMethod(exam: exam, answers: answers, lang: lang);
}

/// حذف نهائي لصف عبر خدمة الحذف الموحّدة الموجودة (تُحقن من الشاشة الرئيسية).
typedef MethodPurgeItem = Future<void> Function(
    BrainPurgeKind kind, String id);

// ======================================================================
// المكتبة
// ======================================================================

class MethodLibrary {
  MethodLibrary({
    required MethodRegistryStore registry,
    required BrainStorage storage,
    required MethodRemote remote,
    required MethodPurgeItem purge,
    DateTime Function()? clock,
  })  : _registry = registry,
        _storage = storage,
        _remote = remote,
        _purge = purge,
        _clock = clock ?? DateTime.now;

  final MethodRegistryStore _registry;
  final BrainStorage _storage;
  final MethodRemote _remote;
  final MethodPurgeItem _purge;
  final DateTime Function() _clock;

  static const int maxNameChars = 80;
  static const int maxMethods = 200;
  static const int maxExams = 20;
  static const int maxDeepDives = 30;
  static const int maxAvoidPrompts = 60;

  /// محاولات استكمال شرح جزئي محفوظ (لا تتكرر في كل فتح كي لا تُهدر التوكنز).
  static const int maxExplainCompletions = 1;

  /// ترتيب محاور الشرح عند دمج شرح جزئي مع استكماله.
  static const List<String> _explainOrder = [
    'definition_history', 'motivation', 'problem_solved', 'steps',
    'equations', 'diagrams', 'examples', 'uses', 'pros_cons',
  ];

  /// بعد هذه المدة تُحدَّث المعرفة عند توفر الاتصال.
  static const Duration staleAfter = Duration(days: 30);

  /// بحث «جارٍ» أقدم من هذا يُعدّ منقطعاً (أُغلق التطبيق أثناءه).
  static const Duration researchTimeout = Duration(minutes: 5);

  List<MethodRecord>? _cache;

  /// أبحاث جارية في هذه الجلسة (لمنع بحثين متزامنين للأسلوب نفسه).
  final Set<String> _running = {};

  // ---- الأسماء -----------------------------------------------------

  /// ينظّف الاسم أو يرمي [MethodLibraryException].
  static String normalizeName(String raw) {
    final cleaned = raw
        .replaceAll(RegExp(r'[\u0000-\u001F\u007F]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    final length = cleaned.runes.length;
    if (length < 2 || length > maxNameChars) {
      throw MethodLibraryException('اسم الأسلوب بين 2 و$maxNameChars حرفاً.');
    }
    if (!RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(cleaned)) {
      throw MethodLibraryException('اسم الأسلوب يجب أن يحتوي حروفاً أو أرقاماً.');
    }
    return cleaned;
  }

  /// مفتاح مقارنة الأسماء: «K-means» و«k means» و«kmeans» متطابقة.
  static String nameKey(String name) => name
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '');

  /// مفتاح مقارنة متقدم (S01) مطابق لـ ``fold_key`` في الخادم: يُسقط التشكيل
  /// والتطويل، يوحّد الهمزات والياء والتاء المربوطة، يزيل «ال» الأولى ويحذف
  /// الفواصل. المتجهات المشتركة: docs/S01_name_fold_vectors.json.
  static String foldKey(String raw) {
    var t = raw.toLowerCase();
    t = t.replaceAll(RegExp(r'[\u064B-\u065F\u0670\u0640]'), '');
    t = t
        .replaceAll(RegExp(r'[\u0623\u0625\u0622\u0671]'), '\u0627')
        .replaceAll('\u0649', '\u064A')
        .replaceAll('\u0629', '\u0647');
    const latin = {
      'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e', 'á': 'a', 'à': 'a', 'â': 'a',
      'ä': 'a', 'ã': 'a', 'å': 'a', 'ç': 'c', 'í': 'i', 'î': 'i', 'ï': 'i',
      'ó': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o', 'ú': 'u', 'û': 'u', 'ü': 'u',
      'ù': 'u', 'ñ': 'n', 'ÿ': 'y',
    };
    latin.forEach((k, v) => t = t.replaceAll(k, v));
    const digits = '٠١٢٣٤٥٦٧٨٩';
    for (var i = 0; i < digits.length; i++) {
      t = t.replaceAll(digits[i], '$i');
    }
    final out = StringBuffer();
    for (final m in RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(t)) {
      var w = m.group(0)!;
      if (w.runes.length >= 4 && w.startsWith('\u0627\u0644')) {
        w = w.substring(2);
      }
      out.write(w);
    }
    return out.toString();
  }

  /// كل صيغ الأسلوب المعروفة (اسمه وما اكتشفه التعرف) كمفاتيح مقارنة.
  static Set<String> aliasKeys(MethodRecord m) {
    final keys = <String>{foldKey(m.name)};
    final r = m.recognition;
    if (r != null) {
      for (final k in ['canonical_name', 'academic_name', 'input_name']) {
        final v = r[k];
        if (v is String && v.isNotEmpty) keys.add(foldKey(v));
      }
      final aliases = r['aliases'];
      if (aliases is List) {
        for (final a in aliases) {
          if (a is Map && a['text'] is String) {
            keys.add(foldKey(a['text'] as String));
          }
        }
      }
    }
    keys.remove('');
    return keys;
  }

  // ---- القراءة والكتابة ----------------------------------------------

  /// يقرأ السجل. الملف التالف يرمي خطأً صريحاً ولا يُكتب فوقه.
  Future<List<MethodRecord>> load({bool force = false}) async {
    if (_cache != null && !force) return _cache!;
    final raw = await _registry.read();
    if (raw == null || raw.trim().isEmpty) {
      return _cache = <MethodRecord>[];
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException catch (e) {
      throw MethodLibraryException('ملف مكتبة الأساليب تالف: ${e.message}');
    }
    if (decoded is! Map || decoded['methods'] is! List) {
      throw MethodLibraryException('صيغة ملف مكتبة الأساليب غير معروفة.');
    }
    final list = <MethodRecord>[
      for (final m in decoded['methods'] as List)
        if (MethodRecord.fromJson(m) != null) MethodRecord.fromJson(m)!,
    ];
    // بحث جارٍ منقطع (أُغلق التطبيق أثناءه): يعود «مضافاً بانتظار الاتصال».
    final now = _clock().toUtc();
    for (final r in list) {
      if (r.status == MethodStatus.researching &&
          !_running.contains(r.id) &&
          now.difference(r.updatedAt) > researchTimeout) {
        r.status = r.hasKnowledgeData ? MethodStatus.learned : MethodStatus.added;
        r.waiting = !r.hasKnowledgeData;
      }
    }
    return _cache = list;
  }

  Future<void> _save() async {
    final list = _cache ?? <MethodRecord>[];
    await _registry.write(jsonEncode({
      'version': 1,
      'methods': [for (final m in list) m.toJson()],
    }));
  }

  Future<MethodRecord> _require(String id) async {
    final list = await load();
    for (final m in list) {
      if (m.id == id) return m;
    }
    throw MethodLibraryException('الأسلوب غير موجود.');
  }

  String _newId() {
    final r = Random.secure();
    return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
  }

  // ---- 1) الإضافة ----------------------------------------------------

  /// يضيف الاسم فقط (حالة «مضاف»). لا بحث هنا ولا يُعدّ تعلماً.
  Future<MethodRecord> addName(String raw) async {
    final name = normalizeName(raw);
    final list = await load();
    if (list.length >= maxMethods) {
      throw MethodLibraryException('بلغت المكتبة الحد الأقصى ($maxMethods أسلوباً).');
    }
    final key = nameKey(name);
    for (final m in list) {
      if (nameKey(m.name) == key) {
        throw MethodLibraryException('الأسلوب «${m.name}» مضاف مسبقاً.');
      }
    }
    // S01: صيغة بديلة لأسلوب سبق التعرف عليه ⇒ نستفيد من المعرفة المحفوظة
    // ولا نُنشئ سجلاً مكرراً ولا نعيد البحث.
    final fk = foldKey(name);
    for (final m in list) {
      if (aliasKeys(m).contains(fk)) {
        throw MethodLibraryException(
            '«$name» صيغة أخرى للأسلوب «${m.name}» المحفوظ مسبقاً، ومعرفته '
            'موجودة فلا حاجة لإعادة البحث.');
      }
    }
    final rec = MethodRecord(id: _newId(), name: name, addedAt: _clock().toUtc());
    list.add(rec);
    await _save();
    return rec;
  }

  // ---- 2) البحث والتعلم -------------------------------------------------

  /// يبحث عن الأسلوب ويحفظ المعرفة. لا يرمي عند الفشل: يسجّل الحالة ويعيد السجل.
  ///
  /// * انقطاع الاتصال: الاسم يبقى «مضافاً بانتظار الاتصال» (أو تبقى معرفته
  ///   القديمة إن كانت موجودة).
  /// * عدم وجود مصادر موثَّقة: «فشل» بسببه، دون معرفة مختلَقة.
  Future<MethodRecord> research(String id,
      {bool refresh = false, Map<String, dynamic>? clarification}) async {
    final rec = await _require(id);
    if (_running.contains(id)) return rec;
    final hadKnowledge = rec.hasKnowledgeData;
    final previous = rec.status;
    _running.add(id);
    rec.status = MethodStatus.researching;
    rec.waiting = false;
    rec.updatedAt = _clock().toUtc();
    await _save();
    try {
      final data = await _remote.research(
        rec.name,
        known: rec.recognition,
        history: _failureHistory(rec),
        clarification: clarification,
        havePack: hadKnowledge,
        refresh: refresh,
      );
      await _applyResearch(rec, data);
    } on ChatApiException catch (e) {
      if (_isOffline(e)) {
        rec.status = hadKnowledgeData(rec, previous);
        rec.waiting = !hadKnowledge;
        if (hadKnowledge) {
          rec.lastUpdateError = 'تعذّر التحديث لانقطاع الاتصال.';
        }
      } else {
        final code = _errorCode(e);
        if (hadKnowledge) {
          rec.status = previous;
          rec.lastUpdateError = methodErrorText(code);
        } else {
          rec.status = MethodStatus.failed;
          rec.error = methodErrorText(code);
        }
      }
    } catch (e) {
      // خطأ محلي (تخزين مثلاً): يظهر كما هو ولا يُعدّ تعلماً.
      if (hadKnowledge) {
        rec.status = previous;
        rec.lastUpdateError = '$e';
      } else {
        rec.status = MethodStatus.failed;
        rec.error = '$e';
      }
    } finally {
      _running.remove(id);
    }
    rec.updatedAt = _clock().toUtc();
    await _save();
    return rec;
  }

  MethodStatus hadKnowledgeData(MethodRecord rec, MethodStatus previous) =>
      rec.hasKnowledgeData ? previous : MethodStatus.added;

  /// يطبّق ردّ الخادم: «failed» لا يحفظ شيئاً، والنجاح يحفظ المعرفة محلياً.
  Future<void> _applyResearch(MethodRecord rec, Map<String, dynamic> data) async {
    final status = data['status'];
    final hadKnowledge = rec.hasKnowledgeData;
    if (status == 'cached') {
      // سجل تعرف صالح: لا بحث ولا تغيير في المعرفة المحفوظة.
      rec.status = rec.verificationLevel == 'strong'
          ? MethodStatus.ready
          : MethodStatus.learned;
      rec.pendingClarification = null;
      return;
    }
    if (status == 'needs_clarification') {
      // التباس حقيقي: لا نختار معنى خاطئاً؛ ننتظر جواب المستخدم.
      final cands = data['candidates'];
      rec.pendingClarification = {
        'question': (data['question_ar'] ?? methodErrorText('ambiguous')).toString(),
        'candidates': cands is List
            ? [for (final c in cands) if (c is Map) Map<String, dynamic>.from(c)]
            : <Map<String, dynamic>>[],
      };
      rec.status = hadKnowledge
          ? (rec.verificationLevel == 'strong'
              ? MethodStatus.ready
              : MethodStatus.learned)
          : MethodStatus.failed;
      if (!hadKnowledge) rec.error = methodErrorText('ambiguous');
      return;
    }
    rec.pendingClarification = null;
    if (status != 'learned' && status != 'ready') {
      final text = methodErrorText(data['error'] as String?);
      _rememberFailure(rec, data);
      final verification = data['verification'];
      if (hadKnowledge) {
        rec.status = rec.verificationLevel == 'strong'
            ? MethodStatus.ready
            : MethodStatus.learned;
        rec.lastUpdateError = text;
      } else {
        rec.status = MethodStatus.failed;
        rec.error = text;
        if (verification is Map && verification['sources'] is List) {
          rec.sources = [
            for (final s in verification['sources'] as List)
              if (s is Map) Map<String, dynamic>.from(s),
          ];
        }
      }
      return;
    }
    final pack = data['pack'];
    if (pack is! Map || (pack['sections'] is! List) || (pack['sections'] as List).isEmpty) {
      throw MethodLibraryException('ردّ الخادم بلا معرفة؛ لم يُحفظ شيء.');
    }
    final packMap = Map<String, dynamic>.from(pack);
    final verification = data['verification'] is Map
        ? Map<String, dynamic>.from(data['verification'] as Map)
        : <String, dynamic>{};
    final level = (verification['level'] ?? 'single').toString();
    final sources = [
      for (final s in (data['sources'] as List? ?? const []))
        if (s is Map) Map<String, dynamic>.from(s),
    ];
    final refs = [
      for (final s in (data['references'] as List? ?? const []))
        if (s is Map) Map<String, dynamic>.from(s),
    ];
    final retrievedAt = (data['retrieved_at'] ?? '').toString();

    final newIds = await _saveKnowledge(
        rec, packMap, level: level, sources: sources, retrievedAt: retrievedAt);
    if (newIds.isEmpty) {
      throw MethodLibraryException('تعذّر حفظ المعرفة محلياً؛ لم يُعتبر الأسلوب متعلَّماً.');
    }
    // حذف الصفوف القديمة التي لم تعد ضمن المعرفة الجديدة (بعد نجاح الحفظ).
    final stale = {...rec.knowledgeIds, ...await _itemIdsOf(rec.id)}
      ..removeAll(newIds);
    for (final old in stale) {
      await _purge(BrainPurgeKind.knowledge, old);
    }
    rec.knowledgeIds = newIds;
    rec.pack = packMap;
    rec.sources = sources;
    rec.references = refs;
    if (data['review_refs'] is List) {
      rec.reviewRefs = [
        for (final s in (data['review_refs'] as List))
          if (s is Map) Map<String, dynamic>.from(s),
      ];
    }
    rec.summaryAr = (packMap['summary_ar'] ?? '').toString();
    rec.verificationLevel = level;
    if (data['recognition'] is Map) {
      rec.recognition = Map<String, dynamic>.from(data['recognition'] as Map);
      rec.recognitionFailures = [];
    }
    rec.researchedAt = _clock().toUtc();
    rec.status = status == 'ready' ? MethodStatus.ready : MethodStatus.learned;
    rec.error = null;
    rec.lastUpdateError = null;
    rec.waiting = false;
  }

  /// يحوّل أقسام الحزمة إلى صفوف معرفة عادية قابلة للبحث. يعيد معرّفاتها.
  Future<List<String>> _saveKnowledge(
    MethodRecord rec,
    Map<String, dynamic> pack, {
    required String level,
    required List<Map<String, dynamic>> sources,
    required String retrievedAt,
  }) async {
    final repo = await _knowledgeRepo();
    final ids = <String>[];
    final urls = [
      for (final s in sources)
        if (s['url'] is String) s['url'] as String,
    ];
    final aliasTexts = _confirmedAliases(pack);
    for (final raw in (pack['sections'] as List)) {
      if (raw is! Map) continue;
      final key = (raw['key'] ?? '').toString();
      var body = sectionText(Map<String, dynamic>.from(raw), sources);
      if (key.isEmpty || body.trim().isEmpty) continue;
      // الأسماء البديلة داخل النص كي يجد بحث الذاكرة الأسلوب بأي صيغة.
      if (key == 'definition' && aliasTexts.isNotEmpty) {
        body = '$body\nأسماء أخرى: ${aliasTexts.join('، ')}';
      }
      final title = _clipRunes('${rec.name} — ${methodSectionTitles[key] ?? key}', 120);
      final item = repo.create(
        title: title,
        content: _clipRunes(body, 3900),
        type: methodSectionType,
        source: KnowledgeSource.importedData,
        metadata: {
          methodMetaKey: {
            'methodId': rec.id,
            'method': rec.name,
            'aliases': aliasTexts,
            'section': key,
            'cites': raw['cites'] ?? const [],
            'sourceUrls': urls,
            'verification': level,
            'retrievedAt': retrievedAt,
          },
        },
        onDuplicate: DuplicatePolicy.returnExisting,
      );
      ids.add(item.id);
    }
    return ids;
  }

  static List<String> _confirmedAliases(Map<String, dynamic> pack) {
    final ident = pack['identity'];
    if (ident is Map && ident['aliases'] is List) {
      return [
        for (final a in (ident['aliases'] as List))
          if (a is String && a.trim().isNotEmpty) a.trim(),
      ];
    }
    return const [];
  }

  /// يحفظ سبب الفشل واستراتيجيات البحث المستخدمة (حتى 10 سجلات).
  void _rememberFailure(MethodRecord rec, Map<String, dynamic> data) {
    final f = data['failure'];
    if (f is Map) {
      rec.recognitionFailures.add(Map<String, dynamic>.from(f));
      if (rec.recognitionFailures.length > 10) {
        rec.recognitionFailures.removeRange(
            0, rec.recognitionFailures.length - 10);
      }
    }
    // تعرّف نجح ولم تُبنَ الحزمة: نحفظه لتبدأ المحاولة التالية منه.
    if (data['recognition'] is Map) {
      rec.recognition = Map<String, dynamic>.from(data['recognition'] as Map);
    }
  }

  /// آخر محاولات فاشلة تُرسل للخادم كي لا يكرر الاستراتيجية نفسها بلا مبرر.
  static List<Map<String, dynamic>> _failureHistory(MethodRecord rec) {
    final all = rec.recognitionFailures;
    return all.length <= 5 ? List.of(all) : all.sublist(all.length - 5);
  }

  /// جواب المستخدم عند الالتباس: يعيد البحث بالمعنى المختار.
  Future<MethodRecord> clarify(String id, String candidateId) async {
    final rec = await _require(id);
    final pending = rec.pendingClarification;
    final cands = (pending?['candidates'] as List? ?? const []);
    Map<String, dynamic>? chosen;
    for (final c in cands) {
      if (c is Map && c['id'] == candidateId) {
        chosen = Map<String, dynamic>.from(c);
      }
    }
    if (chosen == null) {
      throw MethodLibraryException('الخيار غير موجود ضمن المرشحين.');
    }
    return research(id, clarification: {
      'candidate_id': candidateId,
      'label': chosen['label'],
      'others': [
        for (final c in cands)
          if (c is Map && c['id'] != candidateId) c['label'],
      ],
    });
  }

  /// نص القسم كما يُخزَّن في صف المعرفة (قابل للبحث ولاسترجاع المحادثة).
  static String sectionText(Map<String, dynamic> section, List<Map<String, dynamic>> sources) {
    final b = StringBuffer();
    final text = (section['text'] ?? '').toString().trim();
    if (text.isNotEmpty) b.writeln(text);
    final items = section['items'];
    if (items is List) {
      var n = 0;
      for (final i in items) {
        n++;
        b.writeln('$n) $i');
      }
    }
    final eqs = section['equations'];
    if (eqs is List) {
      for (final e in eqs) {
        if (e is! Map) continue;
        final name = (e['name'] ?? '').toString();
        final note = (e['note'] ?? '').toString();
        b.writeln('${name.isEmpty ? '' : '$name: '}${e['expr']}${note.isEmpty ? '' : ' — $note'}');
      }
    }
    final cites = section['cites'];
    if (cites is List && cites.isNotEmpty) {
      final labels = <String>[];
      for (final c in cites) {
        for (final s in sources) {
          if (s['id'] == c) labels.add('${s['provider']}: ${s['title']}');
        }
      }
      if (labels.isNotEmpty) b.writeln('[المصادر: ${labels.join(' | ')}]');
    }
    return b.toString().trim();
  }

  /// يعيد محاولة الأسماء المؤجَّلة (waiting) ثم يحدّث المتقادم عند توفر
  /// الاتصال. يتوقف عند أول انقطاع. يعيد عدد الأساليب التي تغيّرت حالتها.
  Future<int> syncWhenOnline({bool includeFailed = false}) async {
    final list = List<MethodRecord>.of(await load());
    var changed = 0;
    final now = _clock().toUtc();
    for (final m in list) {
      final due = (m.status == MethodStatus.added && m.waiting) ||
          (includeFailed && m.status == MethodStatus.failed) ||
          (m.hasKnowledgeData &&
              m.researchedAt != null &&
              now.difference(m.researchedAt!) > staleAfter);
      if (!due) continue;
      final before = m.status;
      final res = await research(m.id, refresh: m.hasKnowledgeData);
      if (res.status != before) changed++;
      if (res.waiting) break; // ما زال الاتصال مقطوعاً
    }
    return changed;
  }

  // ---- 3) الشرح -------------------------------------------------------

  /// الشرح المحفوظ بهذه اللغة (بلا شبكة) أو null.
  List<Map<String, dynamic>>? cachedExplanation(MethodRecord rec, String lang) {
    final c = rec.explanations[lang];
    return c == null || c.isEmpty ? null : c;
  }

  /// يعيد الشرح المحفوظ، وإلا يولّده من المعرفة المكتسبة ويحفظه محلياً.
  ///
  /// الخادم يستكمل الشرح الناقص بنفسه؛ إن عاد جزئياً (`complete=false`) تُحفظ
  /// أقسامه الصالحة مع ثغراته في [MethodRecord.explanationGaps] ولا يُعدّ
  /// كاملاً: يُستكمل مرة واحدة عند الفتح التالي ثم يُترك (التحديث اليدوي
  /// `refresh` يعيد التوليد). فشل الاستكمال لا يُفقد الشرح المحفوظ.
  Future<List<Map<String, dynamic>>> explain(String id, String lang,
      {bool refresh = false}) async {
    _requireLang(lang);
    final rec = await _require(id);
    final cached = cachedExplanation(rec, lang);
    final gap = rec.explanationGaps[lang];
    final tries = (gap?['tries'] as num?)?.toInt() ?? 0;
    final completing =
        cached != null && !refresh && gap != null && tries < maxExplainCompletions;
    if (cached != null && !refresh && !completing) return cached;
    final pack = await _ensurePack(rec);
    try {
      final data = await _remote.explain(name: rec.name, lang: lang, pack: pack);
      final incoming = _sections(data);
      if (incoming.isEmpty) {
        throw MethodLibraryException('ردّ الشرح فارغ.');
      }
      final merged = completing ? _mergeExplain(cached!, incoming) : incoming;
      final have = {for (final sec in merged) '${sec['key']}'};
      final missing = [
        for (final m in (data['missing'] as List? ?? const []))
          if (m is String && !have.contains(m)) m,
      ];
      rec.explanations[lang] = merged;
      if (data['complete'] == false && missing.isNotEmpty) {
        rec.explanationGaps[lang] = {
          'missing': missing,
          'tries': completing ? tries + 1 : 0,
        };
      } else {
        rec.explanationGaps.remove(lang);
      }
      rec.updatedAt = _clock().toUtc();
      await _save();
      return merged;
    } on ChatApiException catch (e) {
      if (completing) {
        if (!_isOffline(e)) {
          rec.explanationGaps[lang] = {...?gap, 'tries': tries + 1};
          await _save();
        }
        return cached!;
      }
      throw _remoteError(e, 'الشرح بهذه اللغة غير محفوظ بعد، ويحتاج اتصالاً لتوليده.');
    } on MethodLibraryException {
      if (completing) {
        rec.explanationGaps[lang] = {...?gap, 'tries': tries + 1};
        await _save();
        return cached!;
      }
      rethrow;
    }
  }

  /// يدمج الشرح المحفوظ مع الوارد: أقسام المحفوظ تبقى، ويُضاف الوارد لمحاور غابت.
  List<Map<String, dynamic>> _mergeExplain(
      List<Map<String, dynamic>> existing, List<Map<String, dynamic>> incoming) {
    final have = {for (final sec in existing) '${sec['key']}'};
    final all = [
      ...existing,
      for (final sec in incoming)
        if (!have.contains('${sec['key']}')) sec,
    ];
    int rank(Map<String, dynamic> sec) {
      final i = _explainOrder.indexOf('${sec['key']}');
      return i < 0 ? _explainOrder.length : i;
    }

    final indexed = [for (var i = 0; i < all.length; i++) (i, all[i])];
    indexed.sort((x, y) {
      final c = rank(x.$2).compareTo(rank(y.$2));
      return c != 0 ? c : x.$1.compareTo(y.$1);
    });
    return [for (final e in indexed) e.$2];
  }

  /// «تعمّق أكثر» في نقطة محددة بلغة الشرح. يُحفظ الناتج محلياً ويُعاد عند
  /// تكرار الطلب نفسه بلا إنترنت.
  Future<Map<String, dynamic>> deepen(String id, String lang, String focus) async {
    _requireLang(lang);
    final point = focus.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (point.length < 2 || point.runes.length > 200) {
      throw MethodLibraryException('اكتب نقطة التعمّق (2 إلى 200 حرف).');
    }
    final rec = await _require(id);
    for (final d in rec.deepDives) {
      if (d['lang'] == lang && '${d['focus']}'.toLowerCase() == point.toLowerCase()) {
        return d;
      }
    }
    final pack = await _ensurePack(rec);
    try {
      final data = await _remote.explain(
          name: rec.name, lang: lang, pack: pack, focus: point);
      final sections = _sections(data);
      if (sections.isEmpty) throw MethodLibraryException('ردّ التعمّق فارغ.');
      final entry = <String, dynamic>{
        'lang': lang,
        'focus': point,
        'at': _clock().toUtc().toIso8601String(),
        'sections': sections,
      };
      rec.deepDives.add(entry);
      while (rec.deepDives.length > maxDeepDives) {
        rec.deepDives.removeAt(0);
      }
      rec.updatedAt = _clock().toUtc();
      await _save();
      return entry;
    } on ChatApiException catch (e) {
      throw _remoteError(e, 'التعمّق الجديد يحتاج اتصالاً بالإنترنت.');
    }
  }

  // ---- 4) الامتحانات --------------------------------------------------

  /// يولّد امتحاناً جديداً بمستوى 1..6 دون تكرار أسئلة الامتحانات السابقة.
  Future<Map<String, dynamic>> newExam(String id, String lang, int level) async {
    _requireLang(lang);
    if (level < 1 || level > 6) {
      throw MethodLibraryException('مستوى الامتحان بين 1 و6.');
    }
    final rec = await _require(id);
    final pack = await _ensurePack(rec);
    final avoid = <String>[
      for (final e in rec.exams)
        if (e['exam'] is Map && (e['exam'] as Map)['questions'] is List)
          for (final q in (e['exam'] as Map)['questions'] as List)
            if (q is Map && q['prompt'] is String) q['prompt'] as String,
    ];
    final recent = avoid.length > maxAvoidPrompts
        ? avoid.sublist(avoid.length - maxAvoidPrompts)
        : avoid;
    try {
      final data = await _remote.exam(
          name: rec.name, lang: lang, level: level, pack: pack, avoid: recent);
      if (data['questions'] is! List || (data['questions'] as List).isEmpty) {
        throw MethodLibraryException('الامتحان المُولَّد فارغ.');
      }
      return data;
    } on ChatApiException catch (e) {
      throw _remoteError(e, 'توليد امتحان جديد يحتاج اتصالاً بالإنترنت.');
    }
  }

  /// يصحّح الإجابات، ثم يسجّل النتيجة في سجل الأساليب وفي «سجل التعلم» (صف
  /// تجربة). فشل التسجيل في سجل التعلم لا يُفقد التصحيح: يُعاد مع [warning].
  Future<({Map<String, dynamic> grading, String? warning})> gradeExam({
    required String id,
    required Map<String, dynamic> exam,
    required Map<String, String> answers,
    required String lang,
  }) async {
    _requireLang(lang);
    final rec = await _require(id);
    final Map<String, dynamic> grading;
    try {
      grading = await _remote.grade(exam: exam, answers: answers, lang: lang);
    } on ChatApiException catch (e) {
      throw _remoteError(e, 'التصحيح يحتاج اتصالاً بالإنترنت؛ إجاباتك ما زالت أمامك.');
    }
    final percent = (grading['percent'] as num?)?.toDouble() ?? 0;
    final outcome = (grading['outcome'] ?? 'failure').toString();

    String? warning;
    String? experienceId;
    try {
      experienceId = await _recordExperience(rec, exam, grading, lang, percent, outcome);
    } catch (e) {
      warning = 'حُفظت النتيجة في المكتبة لكن تعذّر تسجيلها في سجل التعلم: $e';
    }

    rec.exams.add({
      'id': _newId(),
      'at': _clock().toUtc().toIso8601String(),
      'level': exam['level'],
      'lang': lang,
      'percent': percent,
      'outcome': outcome,
      'exam': exam,
      'answers': answers,
      'grading': grading,
      'experienceId': experienceId,
    });
    while (rec.exams.length > maxExams) {
      rec.exams.removeAt(0);
    }
    rec.updatedAt = _clock().toUtc();
    await _save();
    return (grading: grading, warning: warning);
  }

  /// صف تجربة في «سجل التعلم»: العلامة والمستوى ونقاط الضعف.
  Future<String> _recordExperience(
    MethodRecord rec,
    Map<String, dynamic> exam,
    Map<String, dynamic> grading,
    String lang,
    double percent,
    String outcome,
  ) async {
    final repo = await _experienceRepo();
    final level = (exam['level'] as num?)?.toInt() ?? 0;
    final levelName = (level >= 1 && level <= 6) ? methodLevelNames[level - 1] : '$level';
    final weaknesses = [
      for (final w in (grading['weaknesses'] as List? ?? const [])) '$w',
    ];
    final reasoning = <int>[
      for (final g in (grading['grades'] as List? ?? const []))
        if (g is Map && g['skipped'] != true && g['reasoning'] is num)
          (g['reasoning'] as num).toInt(),
    ];
    final avg = reasoning.isEmpty
        ? null
        : reasoning.reduce((a, b) => a + b) / reasoning.length;
    final content = StringBuffer()
      ..writeln('امتحان في «${rec.name}» — المستوى $levelName (${methodLanguages[lang]}).')
      ..writeln('العلامة: ${percent.toStringAsFixed(1)} / 100.')
      ..writeln(avg == null
          ? 'لم تُقيَّم خطوات التفكير (لا إجابات).'
          : 'تقييم خطوات التفكير: ${avg.toStringAsFixed(1)} / 5.')
      ..writeln(weaknesses.isEmpty
          ? 'نقاط الضعف: لا شيء ظاهر.'
          : 'نقاط الضعف: ${weaknesses.join('، ')}.');
    final status = percent >= 70
        ? ExperienceStatus.verified
        : (percent >= 40 ? ExperienceStatus.proposed : ExperienceStatus.failed);
    final item = repo.create(
      title: _clipRunes('امتحان ${rec.name} — $levelName', 120),
      content: _clipRunes(content.toString(), 3900),
      outcome: '${percent.toStringAsFixed(1)}%',
      type: methodExamType,
      source: ExperienceSource.system,
      status: status,
      metadata: {
        methodMetaKey: {
          'methodId': rec.id,
          'method': rec.name,
          'level': level,
          'percent': percent,
          'weaknesses': weaknesses,
        },
        // نفس مفتاح محرك تعلّم التجارب كي يقرأ «سجل التعلم» النتيجة.
        'learning': {
          'goal': 'امتحان ${rec.name}',
          'steps': <Object>[],
          'completed': true,
          'outcome': outcome,
          'recordedAt': _clock().toUtc().toIso8601String(),
        },
      },
      onDuplicate: DuplicatePolicy.returnExisting,
    );
    return item.id;
  }

  // ---- 5) الإدارة ----------------------------------------------------

  /// تقدّم الامتحانات: لكل أسلوب آخر علامة ومتوسطها ونقاط الضعف المتكررة.
  static Map<String, dynamic> progressOf(MethodRecord rec) {
    final percents = [
      for (final e in rec.exams)
        if (e['percent'] is num) (e['percent'] as num).toDouble(),
    ];
    final counts = <String, int>{};
    for (final e in rec.exams) {
      final g = e['grading'];
      if (g is Map && g['weaknesses'] is List) {
        for (final w in g['weaknesses'] as List) {
          counts['$w'] = (counts['$w'] ?? 0) + 1;
        }
      }
    }
    final ranked = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return {
      'count': percents.length,
      'last': percents.isEmpty ? null : percents.last,
      'average': percents.isEmpty
          ? null
          : percents.reduce((a, b) => a + b) / percents.length,
      'weaknesses': [for (final e in ranked.take(5)) e.key],
    };
  }

  /// ما سيُحذف مع الأسلوب (للمعاينة قبل التأكيد).
  Future<({int knowledge, int exams})> deletionPreview(String id) async {
    final rec = await _require(id);
    final k = {...rec.knowledgeIds, ...await _itemIdsOf(id)};
    final e = await _examExperienceIdsOf(id);
    return (knowledge: k.length, exams: e.length);
  }

  /// يحذف الأسلوب ومعارفه التابعة فقط.
  ///
  /// الصفوف المحذوفة هي التي تحمل وصم [methodMetaKey] بمعرّف هذا الأسلوب
  /// ونوعها `method_section` أو `method_exam`. أي ذكرى أو معرفة أو تجربة
  /// مستقلة لا تُمسّ مطلقاً. الحذف الفعلي عبر خدمة الحذف الموحّدة الموجودة.
  /// إن فشل حذف أي صف يبقى السجل (فيمكن إعادة المحاولة) ويُرمى الخطأ.
  Future<void> deleteMethod(String id) async {
    final rec = await _require(id);
    final knowledgeIds = {...rec.knowledgeIds, ...await _itemIdsOf(id)};
    final examIds = await _examExperienceIdsOf(id);
    final failures = <String>[];
    for (final kid in knowledgeIds) {
      try {
        await _purge(BrainPurgeKind.knowledge, kid);
      } catch (e) {
        if (!await _knowledgeGone(kid)) failures.add('$e');
      }
    }
    for (final eid in examIds) {
      try {
        await _purge(BrainPurgeKind.experience, eid);
      } catch (e) {
        if (!await _experienceGone(eid)) failures.add('$e');
      }
    }
    if (failures.isNotEmpty) {
      throw MethodLibraryException(
          'تعذّر حذف بعض معارف الأسلوب (${failures.length}): ${failures.first}. '
          'لم يُحذف الأسلوب؛ أعد المحاولة.');
    }
    (await load()).removeWhere((m) => m.id == id);
    await _save();
  }

  // ---- مساعدات داخلية ------------------------------------------------

  Future<KnowledgeRepository> _knowledgeRepo() async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    return KnowledgeRepository(_storage.database);
  }

  Future<ExperienceRepository> _experienceRepo() async {
    final status = await _storage.initialize();
    if (!status.isInitialized) {
      throw status.error ?? BrainStorageNotReadyException(status.state);
    }
    return ExperienceRepository(_storage.database);
  }

  /// معرّفات صفوف المعرفة الموصومة بهذا الأسلوب (قد تزيد على المسجَّل).
  Future<Set<String>> _itemIdsOf(String methodId) async {
    final repo = await _knowledgeRepo();
    final out = <String>{};
    var offset = 0;
    while (true) {
      final page =
          repo.list(type: methodSectionType, limit: 500, offset: offset);
      for (final k in page) {
        final meta = k.metadata[methodMetaKey];
        if (meta is Map && meta['methodId'] == methodId) out.add(k.id);
      }
      if (page.length < 500) break;
      offset += 500;
    }
    return out;
  }

  Future<Set<String>> _examExperienceIdsOf(String methodId) async {
    final repo = await _experienceRepo();
    final out = <String>{};
    var offset = 0;
    while (true) {
      final page = repo.list(type: methodExamType, limit: 500, offset: offset);
      for (final e in page) {
        final meta = e.metadata[methodMetaKey];
        if (meta is Map && meta['methodId'] == methodId) out.add(e.id);
      }
      if (page.length < 500) break;
      offset += 500;
    }
    return out;
  }

  Future<bool> _knowledgeGone(String id) async =>
      (await _knowledgeRepo()).getById(id) == null;

  Future<bool> _experienceGone(String id) async =>
      (await _experienceRepo()).getById(id) == null;

  /// يضمن حزمة معرفة صالحة للشرح والامتحان **دون إعادة التعلم الكامل**:
  ///  1) الحزمة المحفوظة إن كانت فيها أقسام؛
  ///  2) وإلا إعادة بنائها محلياً من صفوف المعرفة المحفوظة (بلا شبكة)؛
  ///  3) وإلا، إن سبق تعلُّم الأسلوب وبقي سجل تعرّفه، مسار البحث المختصر
  ///     بالسجل المحفوظ (الخادم لا يبدأ بحثاً كاملاً)؛
  ///  4) وإلا خطأ صريح: حفظ الاسم وحده ليس تعلماً.
  Future<Map<String, dynamic>> _ensurePack(MethodRecord rec) async {
    if (rec.hasUsablePack) return rec.pack!;
    final rebuilt = await _rebuildPackFromRows(rec);
    if (rebuilt != null) {
      rec.pack = rebuilt;
      rec.updatedAt = _clock().toUtc();
      await _save();
      return rebuilt;
    }
    if (rec.recognition != null &&
        rec.researchedAt != null &&
        !_running.contains(rec.id)) {
      await research(rec.id);
      if (rec.hasUsablePack) return rec.pack!;
    }
    throw MethodLibraryException(
        'لم يتعلّم إدريسي هذا الأسلوب بعد؛ حفظ الاسم وحده ليس تعلماً. '
        'ابحث عنه أولاً.');
  }

  /// يبني حزمة من صفوف المعرفة المحفوظة لهذا الأسلوب (نص القسم فقط). تفقد
  /// المعادلات والرسوم المنظَّمة التي كانت في الحزمة الأصلية، فتُرسل كنص.
  Future<Map<String, dynamic>?> _rebuildPackFromRows(MethodRecord rec) async {
    final repo = await _knowledgeRepo();
    final ids = {...rec.knowledgeIds, ...await _itemIdsOf(rec.id)};
    final sections = <Map<String, dynamic>>[];
    for (final kid in ids) {
      final item = repo.getById(kid);
      if (item == null) continue;
      final meta = item.metadata[methodMetaKey];
      if (meta is! Map) continue;
      final key = '${meta['section'] ?? ''}';
      final text = item.content
          .split('\n')
          .where((l) => !l.startsWith('[المصادر:') && !l.startsWith('أسماء أخرى:'))
          .join('\n')
          .trim();
      if (key.isEmpty || text.isEmpty) continue;
      sections.add({
        'key': key,
        'text': text,
        'items': <String>[],
        'equations': <Map<String, dynamic>>[],
        'diagrams': <Map<String, dynamic>>[],
        'cites': meta['cites'] is List ? List<dynamic>.of(meta['cites'] as List) : [],
        'grounding': null,
      });
    }
    if (sections.isEmpty) return null;
    final order = methodSectionTitles.keys.toList();
    int rank(Map<String, dynamic> sec) {
      final i = order.indexOf('${sec['key']}');
      return i < 0 ? order.length : i;
    }

    sections.sort((x, y) => rank(x).compareTo(rank(y)));
    if (rec.knowledgeIds.isEmpty) rec.knowledgeIds = ids.toList();
    return {'summary_ar': rec.summaryAr, 'sections': sections, 'rebuilt': true};
  }

  void _requireLang(String lang) {
    if (!methodLanguages.containsKey(lang)) {
      throw MethodLibraryException('لغة غير مدعومة.');
    }
  }

  static List<Map<String, dynamic>> _sections(Map<String, dynamic> data) => [
        for (final s in (data['sections'] as List? ?? const []))
          if (s is Map) Map<String, dynamic>.from(s),
      ];

  static bool _isOffline(ChatApiException e) =>
      e.offline || (e.statusCode == 503 && e.message.contains('offline'));

  /// يستخرج رمز الخطأ الثابت من رسالة تفصيل الخادم `{code: ..., message: ...}`.
  static String? _errorCode(ChatApiException e) {
    final m = RegExp(r'code:\s*([a-z_]+)').firstMatch(e.message);
    return m?.group(1);
  }

  MethodLibraryException _remoteError(ChatApiException e, String offlineText) {
    if (_isOffline(e)) return MethodLibraryException(offlineText, offline: true);
    return MethodLibraryException(methodErrorText(_errorCode(e)));
  }

  static String _clipRunes(String s, int max) {
    final runes = s.runes;
    return runes.length <= max ? s : String.fromCharCodes(runes.take(max));
  }
}

extension on MethodRecord {
  /// توجد معرفة محفوظة (حزمة وصفوف) بصرف النظر عن الحالة الحالية.
  bool get hasKnowledgeData => pack != null && knowledgeIds.isNotEmpty;
}
