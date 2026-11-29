import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

import 'conversation_retrieval.dart';

/// قائمة التعلم المؤجلة (C5A).
///
/// تسجّل الأسئلة التي **عجز العقل المحلي عن الإجابة عنها**، مع سياقها وسبب
/// العجز، لتُراجَع وتُتعلَّم لاحقاً. هذه القائمة **ليست معرفة**:
///
///  * لا تُكتب في قاعدة العقل ولا في أي من جداولها الأربعة (ذكريات، معرفة،
///    تجارب، مهارات)؛ فلا يجدها البحث ولا الاسترجاع ولا يحصيها سجل التعلم؛
///  * لا تحمل حقل «إجابة» أصلاً: لا تُخزَّن إجابة، لا الخادم ولا مخترَعة؛ كل
///    عنصر يُعلَّم صراحة `status: deferred` و`isKnowledge: false`؛
///  * ملف JSON صغير خارج قاعدة العقل بنمط [LocalLearningState] نفسه (كتابة
///    ذرّية بالتتابع)، فلا ترحيلة ولا تغيير في المخطط ولا في النسخ الاحتياطي.
///
/// **ما الذي يُعدّ عجزاً؟** الهاتف لا يملك نموذجاً توليدياً؛ العقل المحلي
/// يسترجع فقط ما تعلّمه. فالسؤال يُسجَّل حين:
///  1. تبدو الرسالة سؤالاً (علامة استفهام أو كلمة استفهام في أولها)، و
///  2. لا يوجد في العقل المحلي عنصر ذو صلة بها (لا مطابقة، أو مطابقة ضعيفة
///     فقط)، أو تعذّر الرجوع إلى العقل أصلاً (يُسجَّل بسبب مستقل كي لا يُحسب
///     فجوة معرفة).
/// ووجود عنصر ذي صلة لا يعني أنه **يحلّ** السؤال؛ هذا حدّ معلن.
///
/// الخصوصية: لا يُسجَّل سؤال يشبه سراً (كلمة مرور، مفتاح، رمز، رقم بطاقة)،
/// ولا يُسجَّل شيء إذا كان التعلم التلقائي المحلي موقوفاً أو تعذّرت قراءته.
/// هذا الملف نفسه لا يرسل شيئاً ولا يتصل بالشبكة. الإرسال إلى الخادم (C5B4)
/// في `deferred_learning_sync.dart` وحده، وبموافقة صريحة منفصلة؛ وهنا فقط
/// حالة المزامنة المحلية لكل عنصر ([DeferredLearningItem.syncedSeenCount])
/// واللقطة والتأكيد ([DeferredLearningQueue.pendingSync] و`markSynced`).

/// سبب العجز المحلي.
enum DeferredLearningReason {
  /// لا عنصر في العقل المحلي يطابق كلمات السؤال.
  noLocalMatch,

  /// وُجدت عناصر لكن كلها مطابقة ضعيفة (دون حدّ الصلة).
  weakMatchOnly,

  /// تعذّر الرجوع إلى العقل المحلي (تخزين غير جاهز أو فشل بحث): ليس فجوة
  /// معرفة مثبتة، بل سؤال لم يُفحص.
  brainUnavailable;

  String get code => name;

  /// وصف عربي يُحفظ مع العنصر.
  String get description {
    switch (this) {
      case DeferredLearningReason.noLocalMatch:
        return 'لا يوجد في العقل المحلي عنصر ذو صلة بالسؤال، وليس في الهاتف '
            'نموذج توليدي يجيب منفرداً.';
      case DeferredLearningReason.weakMatchOnly:
        return 'وُجدت في العقل المحلي عناصر ضعيفة الصلة فقط، فلم تُعدّ '
            'جواباً، وليس في الهاتف نموذج توليدي يجيب منفرداً.';
      case DeferredLearningReason.brainUnavailable:
        return 'تعذّر الرجوع إلى العقل المحلي وقت السؤال، فلم يُفحص؛ '
            'ليست فجوة معرفة مثبتة.';
    }
  }
}

/// ما جرى مع الخادم في الدور نفسه (حالة فقط، لا يُخزَّن رده).
enum DeferredServerOutcome {
  /// ردّ الخادم. الرد **لا يُحفظ** هنا ولا يُعدّ معرفة.
  replied,

  /// الخادم غير متاح (انقطاع/مهلة/5xx): لم يُجَب السؤال.
  unreachable,

  /// فشل آخر (رفض الخادم أو خطأ): لم يُجَب السؤال.
  failed;

  String get code => name;
}

/// نتيجة محاولة التسجيل (للتشخيص والاختبار؛ بلا محتوى).
enum DeferredNoteResult {
  recorded,
  merged,
  failed,
  skippedLearningOff,
  skippedEmptyMessage,
  skippedNotAQuestion,
  skippedSensitive,
  skippedNothingSearchable,
  skippedLocalHasContext,
}

/// رسالة سابقة من المحادثة تُحفظ مقصوصة كسياق للسؤال.
class DeferredContextTurn {
  const DeferredContextTurn(this.role, this.text);

  final String role;
  final String text;

  Map<String, Object?> toJson() => {'role': role, 'text': text};

  static DeferredContextTurn? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final role = raw['role'];
    final text = raw['text'];
    if (role is! String || text is! String || text.isEmpty) return null;
    return DeferredContextTurn(role, text);
  }
}

/// سؤال مرشّح للتسجيل (قبل أن يُعطى معرّفاً ووقتاً).
class DeferredLearningCandidate {
  const DeferredLearningCandidate({
    required this.question,
    required this.conversationId,
    required this.reason,
    required this.terms,
    required this.omitted,
    required this.retrievalSkip,
    required this.recent,
    required this.serverOutcome,
  });

  final String question;
  final String conversationId;
  final DeferredLearningReason reason;

  /// كلمات الاستعلام المستعملة في البحث المحلي.
  final List<String> terms;

  /// أعداد ما أُسقط من نتائج البحث بسببه (بلا نصوص).
  final Map<String, int> omitted;

  /// سبب عدم إجراء البحث إن لم يُجرَ (اسم فقط).
  final String? retrievalSkip;

  final List<DeferredContextTurn> recent;
  final DeferredServerOutcome serverOutcome;

  /// مفتاح منع التكرار: كلمات الاستعلام مرتبة.
  String get key {
    final sorted = List<String>.of(terms)..sort();
    return sorted.join(' ');
  }
}

/// عنصر محفوظ في قائمة التعلم المؤجلة. **لا حقل إجابة.**
class DeferredLearningItem {
  const DeferredLearningItem({
    required this.id,
    required this.question,
    required this.conversationId,
    required this.reasonCode,
    required this.reasonText,
    required this.terms,
    required this.omitted,
    required this.retrievalSkip,
    required this.recent,
    required this.serverOutcome,
    required this.createdAt,
    required this.lastSeenAt,
    required this.seenCount,
    this.syncedSeenCount = 0,
    this.syncedAt,
  });

  /// القيمة الثابتة للحالة: مؤجّل؛ ليس معرفة.
  static const String statusDeferred = 'deferred';

  final String id;
  final String question;
  final String conversationId;
  final String reasonCode;
  final String reasonText;
  final List<String> terms;
  final Map<String, int> omitted;
  final String? retrievalSkip;
  final List<DeferredContextTurn> recent;
  final String serverOutcome;
  final DateTime createdAt;
  final DateTime lastSeenAt;
  final int seenCount;

  /// حالة المزامنة (C5B4، **محلية فقط ولا تخرج من الهاتف**): قيمة [seenCount]
  /// التي أكّد الخادم استلامها. 0 = لم يصل بعد. السؤال الذي يعود فيُدمج
  /// (يزيد [seenCount]) يصير بحاجة إلى مزامنة من جديد دون أن يتكرر عند الخادم.
  final int syncedSeenCount;
  final DateTime? syncedAt;

  /// هل فيه ما لم يؤكّد الخادم استلامه؟
  bool get needsSync => seenCount > syncedSeenCount;

  String get status => statusDeferred;

  /// دائماً false: السؤال المحفوظ ليس معرفة مكتسبة.
  bool get isKnowledge => false;

  String get key {
    final sorted = List<String>.of(terms)..sort();
    return sorted.join(' ');
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'status': status,
        'isKnowledge': isKnowledge,
        'question': question,
        'conversationId': conversationId,
        'reason': reasonCode,
        'reasonText': reasonText,
        'terms': terms,
        'omitted': omitted,
        'retrievalSkip': retrievalSkip,
        'recent': [for (final r in recent) r.toJson()],
        'serverOutcome': serverOutcome,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'lastSeenAt': lastSeenAt.toUtc().toIso8601String(),
        'seenCount': seenCount,
        'syncedSeenCount': syncedSeenCount,
        if (syncedAt != null) 'syncedAt': syncedAt!.toUtc().toIso8601String(),
      };

  /// ما يُرسَل إلى الخادم (C5B4): المعرّف والسؤال وسياقه وسبب العجز فقط.
  /// **لا حقل إجابة** ولا حالة مزامنة محلية.
  Map<String, Object?> toSyncJson() => <String, Object?>{
        'id': id,
        'status': status,
        'isKnowledge': isKnowledge,
        'question': question,
        'conversationId': conversationId,
        'reason': reasonCode,
        'reasonText': reasonText,
        'terms': terms,
        'omitted': omitted,
        'retrievalSkip': retrievalSkip,
        'recent': [for (final r in recent) r.toJson()],
        'serverOutcome': serverOutcome,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'lastSeenAt': lastSeenAt.toUtc().toIso8601String(),
        'seenCount': seenCount,
      };

  /// نسخة معلَّمة بأن الخادم أكّد استلام [sent] ظهوراً.
  DeferredLearningItem withSynced(int sent, DateTime at) =>
      DeferredLearningItem(
        id: id,
        question: question,
        conversationId: conversationId,
        reasonCode: reasonCode,
        reasonText: reasonText,
        terms: terms,
        omitted: omitted,
        retrievalSkip: retrievalSkip,
        recent: recent,
        serverOutcome: serverOutcome,
        createdAt: createdAt,
        lastSeenAt: lastSeenAt,
        seenCount: seenCount,
        syncedSeenCount: sent > syncedSeenCount ? sent : syncedSeenCount,
        syncedAt: at,
      );

  DeferredLearningItem seenAgain(
          DeferredLearningCandidate c, DateTime at) =>
      DeferredLearningItem(
        id: id,
        question: question,
        conversationId: c.conversationId,
        reasonCode: c.reason.code,
        reasonText: c.reason.description,
        terms: c.terms,
        omitted: c.omitted,
        retrievalSkip: c.retrievalSkip,
        recent: c.recent,
        serverOutcome: c.serverOutcome.code,
        createdAt: createdAt,
        lastSeenAt: at,
        seenCount: seenCount + 1,
        syncedSeenCount: syncedSeenCount,
        syncedAt: syncedAt,
      );

  /// يقرأ عنصراً من JSON. أي حقل «إجابة» في الملف يُتجاهَل عمداً.
  static DeferredLearningItem? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final question = raw['question'];
    if (id is! String || id.isEmpty) return null;
    if (question is! String || question.trim().isEmpty) return null;
    final reason = raw['reason'];
    final reasonText = raw['reasonText'];
    final terms = raw['terms'];
    final omitted = raw['omitted'];
    final recent = raw['recent'];
    final count = raw['seenCount'];
    final synced = raw['syncedSeenCount'];
    final created = DateTime.tryParse('${raw['createdAt']}') ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    return DeferredLearningItem(
      id: id,
      question: question,
      conversationId: raw['conversationId'] is String
          ? raw['conversationId'] as String
          : '',
      reasonCode: reason is String && reason.isNotEmpty ? reason : 'unknown',
      reasonText: reasonText is String ? reasonText : '',
      terms: terms is List ? [for (final t in terms) '$t'] : const <String>[],
      omitted: omitted is Map
          ? {
              for (final e in omitted.entries)
                if (e.value is int) '${e.key}': e.value as int
            }
          : const <String, int>{},
      retrievalSkip:
          raw['retrievalSkip'] is String ? raw['retrievalSkip'] as String : null,
      recent: recent is List
          ? [
              for (final r in recent)
                if (DeferredContextTurn.tryParse(r) case final t?) t
            ]
          : const <DeferredContextTurn>[],
      serverOutcome: raw['serverOutcome'] is String
          ? raw['serverOutcome'] as String
          : DeferredServerOutcome.failed.code,
      createdAt: created,
      lastSeenAt: DateTime.tryParse('${raw['lastSeenAt']}') ?? created,
      seenCount: count is int && count > 0 ? count : 1,
      syncedSeenCount:
          synced is int && synced > 0 ? synced : 0,
      syncedAt: DateTime.tryParse('${raw['syncedAt']}'),
    );
  }
}

/// ملف القائمة. كتابات بالتتابع وذرّية (ملف مؤقت ثم إعادة تسمية). لا شيء هنا
/// يرمي إلى المستدعي: الفشل يُعاد قيمة (`failed`/`false`/قائمة فارغة).
class DeferredLearningQueue {
  DeferredLearningQueue({Future<File> Function()? file, DateTime Function()? now})
      : _fileProvider = file ?? _defaultFile,
        _now = now ?? DateTime.now;

  static const String fileName = 'idrici_deferred_learning.json';

  /// سقف القائمة؛ عند تجاوزه يُسقَط الأقدم.
  static const int maxItems = 200;

  final Future<File> Function() _fileProvider;
  final DateTime Function() _now;
  Future<void> _tail = Future<void>.value();

  static Future<File> _defaultFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  /// يضيف السؤال، أو يدمجه في عنصر قائم بالكلمات نفسها (يزيد العدّاد ويحدّث
  /// وقت آخر ظهور والسياق، ولا ينشئ عنصراً ثانياً ولا يغيّر نص السؤال الأول).
  Future<DeferredNoteResult> record(DeferredLearningCandidate c) =>
      _serial<DeferredNoteResult>(() async {
        try {
          final items = await _loadItems();
          final at = _now().toUtc();
          final i = items.indexWhere((e) => e.key == c.key);
          if (i >= 0) {
            items[i] = items[i].seenAgain(c, at);
            return await _save(items)
                ? DeferredNoteResult.merged
                : DeferredNoteResult.failed;
          }
          items.add(DeferredLearningItem(
            id: _newId(),
            question: c.question,
            conversationId: c.conversationId,
            reasonCode: c.reason.code,
            reasonText: c.reason.description,
            terms: c.terms,
            omitted: c.omitted,
            retrievalSkip: c.retrievalSkip,
            recent: c.recent,
            serverOutcome: c.serverOutcome.code,
            createdAt: at,
            lastSeenAt: at,
            seenCount: 1,
          ));
          final start = items.length > maxItems ? items.length - maxItems : 0;
          return await _save(items.sublist(start))
              ? DeferredNoteResult.recorded
              : DeferredNoteResult.failed;
        } catch (_) {
          return DeferredNoteResult.failed;
        }
      });

  /// كل العناصر (الأقدم أولاً). قائمة فارغة إن لم يوجد الملف أو تعذّرت قراءته.
  Future<List<DeferredLearningItem>> readAll() => _serial(() async {
        try {
          return await _loadItems();
        } catch (_) {
          return <DeferredLearningItem>[];
        }
      });

  Future<int> count() async => (await readAll()).length;

  /// لقطة ما لم يؤكّد الخادم استلامه (C5B4)، الأقدم أولاً. قائمة فارغة إن لم
  /// يوجد الملف أو تعذّرت قراءته.
  Future<List<DeferredLearningItem>> pendingSync() => _serial(() async {
        try {
          return [
            for (final i in await _loadItems())
              if (i.needsSync) i
          ];
        } catch (_) {
          return <DeferredLearningItem>[];
        }
      });

  /// يعلّم عناصر أكّد الخادم استلامها (C5B4). [acked]: معرّف العنصر ← قيمة
  /// `seenCount` التي **أُرسلت** في اللقطة. لا يعلّم إلا ما ورد صراحةً، وما
  /// زاد عدّاده أثناء الإرسال يبقى بحاجة إلى مزامنة، وما حُذف أثناءها يُتجاهَل.
  /// يعيد false إن تعذّر الحفظ (يبقى العنصر معلّقاً فيُعاد إرساله بأمان).
  Future<bool> markSynced(Map<String, int> acked) => _serial(() async {
        try {
          if (acked.isEmpty) return true;
          final items = await _loadItems();
          final at = _now().toUtc();
          var changed = false;
          for (var i = 0; i < items.length; i++) {
            final sent = acked[items[i].id];
            if (sent == null || sent <= items[i].syncedSeenCount) continue;
            items[i] = items[i].withSynced(sent, at);
            changed = true;
          }
          return changed ? await _save(items) : true;
        } catch (_) {
          return false;
        }
      });

  /// يزيل عنصراً بمعرّفه (مراجعة المستخدم). false إن لم يوجد أو تعذّر الحفظ.
  Future<bool> remove(String id) => _serial(() async {
        try {
          final items = await _loadItems();
          final before = items.length;
          items.removeWhere((e) => e.id == id);
          if (items.length == before) return false;
          return await _save(items);
        } catch (_) {
          return false;
        }
      });

  /// يفرغ القائمة كلها.
  Future<bool> clear() => _serial(() async {
        try {
          return await _save(<DeferredLearningItem>[]);
        } catch (_) {
          return false;
        }
      });

  // ------------------------------------------------------------ internals

  Future<T> _serial<T>(Future<T> Function() op) {
    final run = _tail.then((_) => op());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }

  /// يقرأ العناصر. ملف غائب = قائمة فارغة. ملف تالف يُنقل جانباً (`.bad`)
  /// ولا يُكتب فوقه بصمت، ثم تبدأ قائمة فارغة.
  Future<List<DeferredLearningItem>> _loadItems() async {
    final file = await _fileProvider();
    if (!await file.exists()) return <DeferredLearningItem>[];
    final text = await file.readAsString();
    if (text.trim().isEmpty) return <DeferredLearningItem>[];
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) throw const FormatException('bad deferred file');
      final raw = decoded['items'];
      if (raw is! List) return <DeferredLearningItem>[];
      return [
        for (final e in raw)
          if (DeferredLearningItem.tryParse(e) case final item?) item
      ];
    } on FormatException {
      try {
        await file.rename('${file.path}.bad');
      } catch (_) {}
      return <DeferredLearningItem>[];
    }
  }

  Future<bool> _save(List<DeferredLearningItem> items) async {
    try {
      final file = await _fileProvider();
      await file.parent.create(recursive: true);
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsString(
          jsonEncode({
            'version': 1,
            'items': [for (final i in items) i.toJson()],
          }),
          flush: true);
      await tmp.rename(file.path);
      return true;
    } catch (_) {
      return false;
    }
  }

  static String _newId() {
    final r = Random.secure();
    final b = StringBuffer('dq-');
    for (var i = 0; i < 16; i++) {
      b.write(r.nextInt(16).toRadixString(16));
    }
    return b.toString();
  }
}

/// نتيجة الكشف: مرشّح للتسجيل أو سبب التخطي.
class DeferredDetection {
  const DeferredDetection.found(DeferredLearningCandidate this.candidate)
      : skip = null;
  const DeferredDetection.skipped(DeferredNoteResult this.skip)
      : candidate = null;

  final DeferredLearningCandidate? candidate;
  final DeferredNoteResult? skip;
}

/// يقرر هل عجز العقل المحلي عن سؤال. دوال نقية: لا شبكة ولا ملفات ولا إجابات.
class DeferredQuestionDetector {
  const DeferredQuestionDetector._();

  /// أقصى طول للسؤال المحفوظ وللرسالة السياقية الواحدة.
  static const int maxQuestionChars = 400;
  static const int maxContextChars = 160;
  static const int maxContextTurns = 3;

  /// يفحص دوراً واحداً. [pack] هو ما استرجعه العقل المحلي لهذه الرسالة.
  static DeferredDetection detect({
    required String conversationId,
    required String message,
    required BrainContextPack pack,
    Iterable<DeferredContextTurn> recent = const <DeferredContextTurn>[],
    required DeferredServerOutcome serverOutcome,
  }) {
    final text = message.trim();
    if (text.isEmpty) {
      return const DeferredDetection.skipped(
          DeferredNoteResult.skippedEmptyMessage);
    }
    if (!looksLikeQuestion(text)) {
      return const DeferredDetection.skipped(
          DeferredNoteResult.skippedNotAQuestion);
    }
    if (ConversationBrainRetriever.looksSensitive(text)) {
      return const DeferredDetection.skipped(
          DeferredNoteResult.skippedSensitive);
    }
    final terms = ConversationBrainRetriever.queryTermsFor(text);
    if (terms.isEmpty) {
      // لا كلمات مفيدة: لا شيء يُتعلَّم لاحقاً من هذه الرسالة.
      return const DeferredDetection.skipped(
          DeferredNoteResult.skippedNothingSearchable);
    }

    DeferredLearningReason reason;
    if (pack.skip == BrainContextSkip.emptyMessage) {
      return const DeferredDetection.skipped(
          DeferredNoteResult.skippedEmptyMessage);
    } else if (pack.skip == BrainContextSkip.noSearchableTerms) {
      return const DeferredDetection.skipped(
          DeferredNoteResult.skippedNothingSearchable);
    } else if (pack.skip != null) {
      reason = DeferredLearningReason.brainUnavailable;
    } else if (pack.items.isNotEmpty) {
      return const DeferredDetection.skipped(
          DeferredNoteResult.skippedLocalHasContext);
    } else if (_hasRelevantOmitted(pack.omitted)) {
      // وُجد عنصر ذو صلة وأُسقط لأنه مكرر/موجود في المحادثة/تجاوز الحجم:
      // العقل المحلي يملك شيئاً عن السؤال، فليس عجزاً.
      return const DeferredDetection.skipped(
          DeferredNoteResult.skippedLocalHasContext);
    } else if ((pack.omitted[BrainContextOmit.weakMatch] ?? 0) > 0) {
      reason = DeferredLearningReason.weakMatchOnly;
    } else {
      reason = DeferredLearningReason.noLocalMatch;
    }

    final context = <DeferredContextTurn>[];
    for (final t in recent) {
      final flat = _clip(t.text, maxContextChars);
      if (flat.isEmpty) continue;
      if (ConversationBrainRetriever.looksSensitive(flat)) continue;
      context.add(DeferredContextTurn(t.role, flat));
    }
    final tail = context.length > maxContextTurns
        ? context.sublist(context.length - maxContextTurns)
        : context;

    return DeferredDetection.found(DeferredLearningCandidate(
      question: _clip(text, maxQuestionChars),
      conversationId: conversationId.trim(),
      reason: reason,
      terms: List.unmodifiable(terms),
      omitted: {
        for (final e in pack.omitted.entries) e.key.name: e.value,
      },
      retrievalSkip: pack.skip?.name,
      recent: List.unmodifiable(tail),
      serverOutcome: serverOutcome,
    ));
  }

  // أسباب إسقاط تعني أن العقل المحلي يملك عنصراً ذا صلة فعلاً.
  static const Set<BrainContextOmit> _relevantOmits = <BrainContextOmit>{
    BrainContextOmit.sensitive,
    BrainContextOmit.duplicate,
    BrainContextOmit.alreadyInConversation,
    BrainContextOmit.recentlyShared,
    BrainContextOmit.kindCap,
    BrainContextOmit.itemCap,
    BrainContextOmit.budget,
  };

  static bool _hasRelevantOmitted(Map<BrainContextOmit, int> omitted) {
    for (final e in omitted.entries) {
      if (e.value > 0 && _relevantOmits.contains(e.key)) return true;
    }
    return false;
  }

  /// هل تبدو الرسالة سؤالاً؟ علامة استفهام (لاتينية أو عربية) أو كلمة استفهام
  /// في أولها (مع «و»/«ف» العاطفة). لا تفهم المعنى: حدّ معلن.
  static bool looksLikeQuestion(String message) {
    final t = message.trim();
    if (t.isEmpty) return false;
    if (t.contains('?') || t.contains('\u061F')) return true;
    final words = t.split(RegExp(r'\s+'));
    if (words.isEmpty) return false;
    final first = _norm(words.first);
    if (first.isEmpty) return false;
    if (_interrogatives.contains(first)) return true;
    if (first.runes.length > 2 &&
        (first.startsWith('\u0648') || first.startsWith('\u0641'))) {
      return _interrogatives.contains(first.substring(1));
    }
    return false;
  }

  static final RegExp _marks = RegExp('[\u064B-\u0652\u0640]');
  static final RegExp _alefs = RegExp('[\u0623\u0625\u0622\u0671]');
  static final RegExp _edge =
      RegExp(r'^[^\p{L}\p{N}]+|[^\p{L}\p{N}]+$', unicode: true);

  static String _norm(String s) {
    final t = s
        .toLowerCase()
        .replaceAll(_marks, '')
        .replaceAll(_alefs, '\u0627')
        .replaceAll('\u0649', '\u064A');
    return t.replaceAll(_edge, '');
  }

  static final Set<String> _interrogatives = <String>{
    for (final w in _interrogativesRaw) _norm(w),
  };

  static const List<String> _interrogativesRaw = [
    // عربية
    'ما', 'ماذا', 'من', 'متى', 'أين', 'كيف', 'لماذا', 'هل', 'كم', 'أي',
    'ايش', 'شو', 'وش', 'ليش', 'وين',
    // إنجليزية
    'what', 'why', 'how', 'when', 'where', 'who', 'whom', 'whose', 'which',
    'is', 'are', 'does', 'did',
  ];

  static String _clip(String text, int max) {
    final flat = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
    final runes = flat.runes.toList();
    if (runes.length <= max) return flat;
    return '${String.fromCharCodes(runes.take(max - 1))}\u2026';
  }
}

/// يربط الكشف بالقائمة. **لا يرمي أبداً.** لا يسجّل شيئاً إن كان التعلم
/// التلقائي المحلي موقوفاً أو تعذّرت قراءته (الأحوط، كمنسّق C4).
class DeferredLearningRecorder {
  DeferredLearningRecorder({
    required this.queue,
    required this.isAutoLearnEnabled,
  });

  final DeferredLearningQueue queue;
  final Future<bool> Function() isAutoLearnEnabled;

  Future<DeferredNoteResult> noteTurn({
    required String conversationId,
    required String message,
    required BrainContextPack pack,
    Iterable<DeferredContextTurn> recent = const <DeferredContextTurn>[],
    required DeferredServerOutcome serverOutcome,
  }) async {
    try {
      var enabled = false;
      try {
        enabled = await isAutoLearnEnabled();
      } catch (_) {
        enabled = false;
      }
      if (!enabled) return DeferredNoteResult.skippedLearningOff;

      final detection = DeferredQuestionDetector.detect(
        conversationId: conversationId,
        message: message,
        pack: pack,
        recent: recent,
        serverOutcome: serverOutcome,
      );
      final candidate = detection.candidate;
      if (candidate == null) {
        return detection.skip ?? DeferredNoteResult.skippedNotAQuestion;
      }
      return await queue.record(candidate);
    } catch (_) {
      return DeferredNoteResult.failed;
    }
  }
}
