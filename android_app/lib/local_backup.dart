import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;

import 'package:path_provider/path_provider.dart';

import 'brain/brain_item_disabler.dart' show BrainDisableKind;
import 'chat_api.dart';

/// هل العنصر (بمعرّف الخادم و/أو الهوية المشتركة) محذوف نهائياً؟ يُبنى فوق
/// سجل آثار الحذف الدائم (B128A). إن رمى الفحص (سجل تالف أو غير مقروء)
/// فالمستدعي يفشل مغلقاً: لا يُستعاد شيء ولا يُعدّ «غير محذوف».
typedef BackupDeletedCheck = Future<bool> Function(
  BrainDisableKind kind, {
  int? serverId,
  String? sharedId,
});

/// حالة مزامنة رسالة مستخدم محفوظة على الهاتف (C5B1). لكل رسالة حالتها
/// المستقلة عن غيرها داخل المحادثة نفسها:
/// - [pending]: لم يُحاوَل رفعها بعد (أو أُعيدت بعد إغلاق التطبيق وسط الرفع).
/// - [syncing]: داخل طلب رفع جارٍ الآن (لا تُحفظ ثابتةً: تعود [pending] عند
///   التحميل لأن وصولها غير مؤكد).
/// - [failed]: فشلت محاولة الرفع الأخيرة؛ تبقى محفوظة وتُعاد في المزامنة التالية.
/// - [synced]: وصلت الخادم بتأكيد.
enum PendingSyncState {
  pending,
  syncing,
  failed,
  synced;

  /// كل حالة غير [synced] تعني أن الرسالة لم يتأكد وصولها بعد.
  bool get isUnsynced => this != PendingSyncState.synced;

  static PendingSyncState? parse(Object? raw) {
    for (final v in PendingSyncState.values) {
      if (v.name == raw) return v;
    }
    return null;
  }
}

/// رسالة مستخدم لم يتأكد وصولها إلى الخادم بعد، كما هي محفوظة محلياً.
class PendingMessage {
  const PendingMessage({
    required this.localId,
    required this.conversationId,
    required this.text,
    required this.created,
    required this.state,
    required this.attempts,
  });

  /// معرّف ثابت وفريد يُنشأ مرة واحدة ويبقى بعد إعادة التشغيل.
  final String localId;
  final String conversationId;
  final String text;
  final double created;
  final PendingSyncState state;

  /// عدد محاولات الرفع الفاشلة حتى الآن.
  final int attempts;
}

/// نتيجة [LocalBackup.recordPendingMessage]: معرّف الرسالة، وهل كُتبت فعلاً
/// إلى الملف (إن لم تُكتب فهي في الذاكرة وتُكتب مع أول حفظ ناجح تالٍ).
class PendingSave {
  const PendingSave(this.localId, {required this.persisted});

  final String localId;
  final bool persisted;
}

/// نتيجة [LocalBackup.restoreMissing] (C5B3).
class RestoreReport {
  const RestoreReport({
    this.blockedByConsent = false,
    this.brainBlockedByConsent = false,
    this.conversationsSent = 0,
    this.messagesSent = 0,
    this.memoriesSent = 0,
    this.experiencesSent = 0,
    this.skillsSent = 0,
  });

  /// true: لم تُرسل **المحادثات** لأن المستخدم لم يوافق على مزامنتها (لم يُسأل
  /// بعد أو رفض). كل محادثاتك ورسائلك المعلّقة باقية على الهاتف كما هي.
  final bool blockedByConsent;

  /// C5B5: true: لم تُرسل **الذكريات والتجارب والمهارات** لأن المستخدم لم يوافق
  /// على إرسالها (موافقة مستقلة عن [blockedByConsent]). باقية على الهاتف كلها.
  final bool brainBlockedByConsent;

  /// عدد العناصر المرسلة فعلاً من كل نوع (C5B5). صفر = لم يُرسل منه شيء.
  final int memoriesSent;
  final int experiencesSent;
  final int skillsSent;

  /// محادثات دخلت طلب رفع نجح (جديدة عند الخادم أو فيها رسائل معلّقة).
  final int conversationsSent;

  /// رسائل غير مؤكدة صارت مؤكدة بنجاح الرفع.
  final int messagesSent;
}

/// عمل رفع واحد: محادثة كاملة غير موجودة عند الخادم، أو الرسائل غير المؤكدة
/// وحدها في محادثة موجودة عنده.
class _UploadJob {
  const _UploadJob(this.conv, {required this.full});
  final Map<String, dynamic> conv;
  final bool full;
}

/// A copy of every conversation, memory, experience and skill kept on the
/// phone.
///
/// Why: the server's database lives on a disk that Render erases on every
/// restart or deploy. The phone therefore keeps its own copy and gives it
/// back to the server (see [restoreMissing]) whenever the server is found
/// empty. Nothing is ever deleted locally because the server lacks it; only
/// the user's own delete / rename actions change this copy.
///
/// B128A2: a memory, experience or skill the user deleted for good is never
/// handed back to the server (nor kept in this copy) even when an OLD copy of
/// the backup still holds it. The identity check is [BackupDeletedCheck]
/// (the persistent deletion-tombstone log): by server id or shared id only,
/// never by text similarity. Items that carry neither id cannot be told apart
/// and are left as they were.
class LocalBackup {
  LocalBackup({
    BackupDeletedCheck? deletedCheck,
    Future<Directory> Function()? baseDirectory,
    Random? idRandom,
    Future<bool> Function()? uploadConsent,
    Future<bool> Function()? brainUploadConsent,
  })  : _deletedCheck = deletedCheck,
        _baseDirectory = baseDirectory,
        _idRandom = idRandom,
        _uploadConsent = uploadConsent,
        _brainUploadConsent = brainUploadConsent;

  /// C5B3: بوابة موافقة المستخدم الصريحة على إرسال **المحادثات** (ورسائلها
  /// المعلّقة) إلى الخادم. **الغياب = لا إرسال** (يفشل مغلقاً): لا يرفع
  /// [restoreMissing] ولا [restoreConversation] محادثة دون بوابة تجيب true. وإن
  /// رمت البوابة فالجواب «لا». القراءة من الخادم ([pull]) لا تمرّ بها لأنها لا
  /// ترسل شيئاً.
  ///
  /// C5B5: هذه البوابة **لا تشمل** الذكريات والتجارب والمهارات؛ لها بوابة
  /// مستقلة ([_brainUploadConsent]) فلا تُعدّ موافقة إحداهما موافقة على الأخرى.
  final Future<bool> Function()? _uploadConsent;

  /// C5B5: بوابة موافقة المستخدم الصريحة على إرسال **الذكريات والتجارب
  /// والمهارات** إلى الخادم. تفشل مغلقة كأختها: الغياب أو الرمي = لا إرسال.
  final Future<bool> Function()? _brainUploadConsent;

  /// للاختبارات فقط: مولّد عشوائي ثابت البذرة لمعرّفات الرسائل.
  final Random? _idRandom;

  /// For tests: where the backup file lives (default: app documents).
  final Future<Directory> Function()? _baseDirectory;

  static const String _fileName = 'idrici_backup.json';

  final BackupDeletedCheck? _deletedCheck;

  final Map<String, Map<String, dynamic>> _conversations = {};
  List<Map<String, dynamic>> _memories = [];
  List<Map<String, dynamic>> _experiences = [];
  List<Map<String, dynamic>> _skills = [];

  /// Server clock time of the last successful pull.
  double _syncedAt = 0;

  Future<void> _writing = Future<void>.value();

  // ------------------------------------------------ file

  Future<File> _file() async {
    final dir = await (_baseDirectory?.call() ??
        getApplicationDocumentsDirectory());
    return File('${dir.path}/$_fileName');
  }

  Future<void> load() async {
    File? file;
    try {
      file = await _file();
      if (!await file.exists()) return;

      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) {
        await _quarantine(file);
        return;
      }

      final convs = decoded['conversations'];
      if (convs is Map) {
        for (final entry in convs.entries) {
          final value = entry.value;
          if (value is Map) {
            _conversations[entry.key.toString()] =
                Map<String, dynamic>.from(value);
          }
        }
      }
      _memories = _listOfMaps(decoded['memories']);
      _experiences = _listOfMaps(decoded['experiences']);
      _skills = _listOfMaps(decoded['skills']);
      _syncedAt = (decoded['synced_at'] as num?)?.toDouble() ?? 0;

      // C5B1: معرّف لكل رسالة معلّقة (يُثبَّت في الملف)، ورسالة كان رفعها جارياً
      // عند إغلاق التطبيق تعود «معلّقة» لأن وصولها غير مؤكد.
      if (_normalizeSyncState()) await _persist();
    } on FormatException {
      // C5B1: ملف تالف لا يُكتب فوقه بحالة فارغة فتضيع بقاياه؛ يُحفظ جانباً.
      if (file != null) await _quarantine(file);
    } catch (_) {
      // A damaged backup file must never stop the app.
    }
  }

  /// ينقل الملف التالف إلى اسم جانبي بدل أن يُستبدل بنسخة فارغة لاحقاً.
  Future<void> _quarantine(File file) async {
    try {
      final stamp = DateTime.now().millisecondsSinceEpoch;
      await file.rename('${file.path}.corrupt-$stamp');
    } catch (_) {
      // تعذّر النقل لا يوقف التطبيق.
    }
  }

  static List<Map<String, dynamic>> _listOfMaps(Object? value) {
    if (value is! List) return [];
    return value
        .whereType<Map>()
        .map((m) => Map<String, dynamic>.from(m))
        .toList();
  }

  /// Writes are queued so two saves never overlap, and the file is
  /// replaced atomically (temp file, then rename).
  void _save() => unawaited(_persist());

  /// Same as [_save] but tells the caller whether the file really was written.
  Future<bool> _persist() {
    final done = _writing.then<bool>((_) async {
      try {
        final file = await _file();
        final tmp = File('${file.path}.tmp');
        await tmp.writeAsString(
          jsonEncode({
            'version': 1,
            'synced_at': _syncedAt,
            'conversations': _conversations,
            'memories': _memories,
            'experiences': _experiences,
            'skills': _skills,
          }),
          flush: true,
        );
        await tmp.rename(file.path);
        return true;
      } catch (_) {
        return false;
      }
    });
    _writing = done.then((_) {});
    return done;
  }

  // ------------------------------------------------ deleted items (B128A2)

  static int? _serverIdOf(Map<String, dynamic> item) {
    final raw = item['id'];
    final id = raw is num ? raw.toInt() : int.tryParse(raw?.toString() ?? '');
    return (id != null && id > 0) ? id : null;
  }

  static String? _sharedIdOf(Map<String, dynamic> item) {
    final raw = item['shared_id'] ?? item['sharedId'];
    final text = raw?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  /// [items] without the ones whose identity was deleted for good. Throws
  /// when the deletion log cannot be read (fail closed).
  Future<List<Map<String, dynamic>>> _withoutDeleted(
    BrainDisableKind kind,
    List<Map<String, dynamic>> items,
  ) async {
    final check = _deletedCheck;
    if (check == null) return items;
    final kept = <Map<String, dynamic>>[];
    for (final item in items) {
      final id = _serverIdOf(item);
      final shared = _sharedIdOf(item);
      if (id == null && shared == null) {
        kept.add(item);
        continue;
      }
      if (await check(kind, serverId: id, sharedId: shared)) continue;
      kept.add(item);
    }
    return kept;
  }

  /// Drops every deleted item from this copy (so an old file never keeps
  /// deleted content). Returns true when something was removed.
  Future<bool> pruneDeleted() async {
    final memories = await _withoutDeleted(BrainDisableKind.memory, _memories);
    final experiences =
        await _withoutDeleted(BrainDisableKind.experience, _experiences);
    final skills = await _withoutDeleted(BrainDisableKind.skill, _skills);
    final changed = memories.length != _memories.length ||
        experiences.length != _experiences.length ||
        skills.length != _skills.length;
    _memories = memories;
    _experiences = experiences;
    _skills = skills;
    if (changed) _save();
    return changed;
  }

  /// Removes one deleted server item from this copy by identity and waits
  /// until the file is written. Returns false when the write failed (the item
  /// is then still on disk; [pruneDeleted] retries at the next sync).
  Future<bool> removeDeletedItem(
    BrainDisableKind kind, {
    int? serverId,
    String? sharedId,
  }) async {
    bool matches(Map<String, dynamic> item) {
      final id = _serverIdOf(item);
      final shared = _sharedIdOf(item);
      return (serverId != null && id == serverId) ||
          (sharedId != null && shared == sharedId);
    }

    switch (kind) {
      case BrainDisableKind.memory:
        _memories = _memories.where((m) => !matches(m)).toList();
      case BrainDisableKind.experience:
        _experiences = _experiences.where((m) => !matches(m)).toList();
      case BrainDisableKind.skill:
        _skills = _skills.where((m) => !matches(m)).toList();
      case BrainDisableKind.knowledge:
        break; // knowledge is phone-only and never part of this backup
    }
    return _persist();
  }

  // ------------------------------------------------ reading

  List<Map<String, dynamic>> _messagesOf(Map<String, dynamic> conv) =>
      _listOfMaps(conv['messages']);

  SavedConversation _summary(Map<String, dynamic> conv) {
    return SavedConversation(
      id: conv['id']?.toString() ?? '',
      title: conv['title']?.toString() ?? 'محادثة جديدة',
      created: (conv['created'] as num?)?.toDouble(),
      updated: (conv['updated'] as num?)?.toDouble(),
      messageCount: _messagesOf(conv).length,
    );
  }

  /// Newest first.
  List<SavedConversation> conversations() {
    final list = _conversations.values
        .where((c) => _messagesOf(c).isNotEmpty)
        .map(_summary)
        .toList();
    list.sort((a, b) => (b.updated ?? 0).compareTo(a.updated ?? 0));
    return list;
  }

  /// Server list + conversations only the phone knows (after a server
  /// wipe). The server's data wins for conversations both have.
  List<SavedConversation> mergeWithServer(List<SavedConversation> server) {
    final byId = <String, SavedConversation>{
      for (final c in conversations()) c.id: c,
      for (final c in server) c.id: c,
    };
    final list = byId.values.toList();
    list.sort((a, b) => (b.updated ?? 0).compareTo(a.updated ?? 0));
    return list;
  }

  ConversationDetails? details(String id) {
    final conv = _conversations[id];
    if (conv == null) return null;
    return ConversationDetails(
      conversation: _summary(conv),
      messages: _messagesOf(conv)
          .map((m) => ChatMessage(
                m['role']?.toString() ?? 'assistant',
                m['content']?.toString() ?? '',
                isPending: _isUnsynced(m),
              ))
          .toList(),
    );
  }

  bool has(String id) => _conversations.containsKey(id);

  /// C5: هل في المحادثة رسائل مستخدم محفوظة هنا ولم يصل بها الخادم بعد؟
  /// (C5B1: أي حالة غير [PendingSyncState.synced]، ومنها «فشل الرفع».)
  bool hasPending(String id) {
    final conv = _conversations[id];
    return conv != null && _pendingOf(conv).isNotEmpty;
  }

  /// C5B3: هل في أي محادثة رسالة لم يتأكد وصولها (معلّقة أو فشلت)؟
  bool get hasUnsyncedMessages =>
      _conversations.values.any((c) => _pendingOf(c).isNotEmpty);

  /// C5B5: هل عند الهاتف محادثات قد تُرسل إن وافق المستخدم على مزامنتها؟
  /// يُستعمل لقرار سؤال موافقة **المحادثات** وحدها: لا يُسأل من لا محادثات عنده.
  bool get hasUploadableConversations =>
      _conversations.values.any((c) => _messagesOf(c).isNotEmpty);

  /// C5B5: هل عند الهاتف ذكريات أو تجارب أو مهارات قد تُرسل إن وافق المستخدم؟
  /// يُستعمل لقرار سؤال موافقة **عناصر العقل** وحدها.
  bool get hasUploadableBrainItems =>
      _memories.isNotEmpty || _experiences.isNotEmpty || _skills.isNotEmpty;

  /// هل عند الهاتف أي شيء قد يُرسل (محادثات أو عناصر عقل)؟ للتوافق؛ لا يصلح
  /// لقرار سؤال الموافقة بعد C5B5 (لكل نوع سؤاله).
  bool get hasUploadableData =>
      hasUploadableConversations || hasUploadableBrainItems;

  /// C5B1: الرسائل التي لم يتأكد وصولها في المحادثة [id]، بترتيبها.
  List<PendingMessage> pendingMessages(String id) {
    final conv = _conversations[id];
    if (conv == null) return const [];
    return [
      for (final m in _pendingOf(conv))
        if ((m[_kLocalId]?.toString() ?? '').isNotEmpty)
          PendingMessage(
            localId: m[_kLocalId].toString(),
            conversationId: id,
            text: m['content']?.toString() ?? '',
            created: (m['created'] as num?)?.toDouble() ?? 0,
            state: _stateOf(m),
            attempts: (m[_kAttempts] as num?)?.toInt() ?? 0,
          ),
    ];
  }

  /// C5B1: حالة مزامنة رسالة بمعرّفها، أو null إن لم توجد في المحادثة.
  PendingSyncState? syncStateOf(String conversationId, String localId) {
    final conv = _conversations[conversationId];
    if (conv == null) return null;
    for (final m in _messagesOf(conv)) {
      if (m[_kLocalId]?.toString() == localId) return _stateOf(m);
    }
    return null;
  }

  /// ينتظر اكتمال كل الكتابات المعلّقة إلى الملف (للاختبارات والإغلاق).
  Future<void> flush() => _writing;

  // ------------------------------------------------ pending (C5)

  // مفاتيح محلية اختيارية على الرسالة (غيابها كلها = رسالة مؤكدة قديمة):
  // 'local_id' معرّف ثابت فريد، 'sync' حالة المزامنة، 'attempts' محاولات
  // الرفع الفاشلة. أما 'pending' (C5) فتبقى مرآةً للحالة غير المؤكدة.
  static const String _kLocalId = 'local_id';
  static const String _kSync = 'sync';
  static const String _kPending = 'pending';
  static const String _kAttempts = 'attempts';
  static const Set<String> _localOnlyKeys = {
    _kLocalId,
    _kSync,
    _kPending,
    _kAttempts,
  };
  static final RegExp _idShape = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  /// حالة الرسالة: 'sync' إن وُجدت، وإلا 'pending' القديمة، وإلا مؤكدة.
  static PendingSyncState _stateOf(Map<String, dynamic> m) {
    final parsed = PendingSyncState.parse(m[_kSync]);
    if (parsed != null) return parsed;
    return m[_kPending] == true
        ? PendingSyncState.pending
        : PendingSyncState.synced;
  }

  static bool _isUnsynced(Map<String, dynamic> m) => _stateOf(m).isUnsynced;

  /// المكان الوحيد الذي تُكتب فيه الحالة، فلا يتباعد 'sync' عن 'pending'.
  static void _setState(Map<String, dynamic> m, PendingSyncState state) {
    m[_kSync] = state.name;
    if (state.isUnsynced) {
      m[_kPending] = true;
    } else {
      m.remove(_kPending);
      m.remove(_kAttempts);
    }
  }

  static List<Map<String, dynamic>> _pendingOf(Map<String, dynamic> conv) =>
      _listOfMaps(conv['messages']).where(_isUnsynced).toList();

  /// نسخة من المحادثة بلا مفاتيح المزامنة المحلية ما عدا `local_id`: الخادم
  /// (منذ C5B2) يستعمله لمنع تكرار الرسالة إن أُعيد إرسالها بعد ردٍّ ضاع.
  /// `sync` و`pending` و`attempts` تبقى محلية ولا تخرج من الهاتف.
  static Map<String, dynamic> _withoutPendingFlags(Map<String, dynamic> conv) {
    final copy = Map<String, dynamic>.from(conv);
    copy['messages'] = [
      for (final m in _listOfMaps(conv['messages'])) _forServer(m),
    ];
    return copy;
  }

  static Map<String, dynamic> _forServer(Map<String, dynamic> m) => {
        for (final e in m.entries)
          if (!_localOnlyKeys.contains(e.key) || e.key == _kLocalId)
            e.key: e.value,
      };

  /// حمولة محادثة **موجودة عند الخادم**: رسائلها غير المؤكدة وحدها (بمعرّفاتها).
  /// الخادم لا يستبدل رسائله ولا يعيد ترتيبها، ويُلحق الجديد بمعرّفه فقط.
  static Map<String, dynamic> _pendingOnlyForServer(
      Map<String, dynamic> conv) {
    final copy = Map<String, dynamic>.from(conv);
    copy['messages'] = [
      for (final m in _listOfMaps(conv['messages']))
        if (_isUnsynced(m)) _forServer(m),
    ];
    return copy;
  }

  /// معرّف رسالة جديد (`msg-` + 32 خانة سداسية) لا يتكرر في [taken].
  String _newMessageId(Set<String> taken) {
    final rng = _idRandom ?? Random.secure();
    while (true) {
      final buffer = StringBuffer('msg-');
      for (var i = 0; i < 32; i++) {
        buffer.write(rng.nextInt(16).toRadixString(16));
      }
      final id = buffer.toString();
      if (!taken.contains(id)) return id;
    }
  }

  Set<String> _allLocalIds() => {
        for (final conv in _conversations.values)
          for (final m in _messagesOf(conv))
            if ((m[_kLocalId]?.toString() ?? '').isNotEmpty)
              m[_kLocalId].toString(),
      };

  /// عند التحميل: يثبّت معرّفاً فريداً لكل رسالة غير مؤكدة (ولا يكرّر معرّفاً
  /// موجوداً)، ويعيد «جارٍ الرفع» إلى «معلّقة». يعيد true إن تغيّر شيء.
  bool _normalizeSyncState() {
    var changed = false;
    final seen = <String>{};
    for (final conv in _conversations.values) {
      final messages = _listOfMaps(conv['messages']);
      var convChanged = false;
      for (final m in messages) {
        var state = _stateOf(m);
        final before = '${m[_kLocalId]}|${m[_kSync]}|${m[_kPending]}';
        if (state == PendingSyncState.syncing) state = PendingSyncState.pending;
        if (state.isUnsynced) _setState(m, state);
        final id = m[_kLocalId]?.toString() ?? '';
        if (id.isNotEmpty && !seen.add(id)) {
          m[_kLocalId] = _newMessageId(seen);
          seen.add(m[_kLocalId].toString());
        } else if (id.isEmpty && state.isUnsynced) {
          m[_kLocalId] = _newMessageId(seen);
          seen.add(m[_kLocalId].toString());
        }
        if ('${m[_kLocalId]}|${m[_kSync]}|${m[_kPending]}' != before) {
          convChanged = true;
        }
      }
      if (convChanged) {
        conv['messages'] = messages;
        changed = true;
      }
    }
    return changed;
  }

  /// يعدّ نصوص رسائل المستخدم المؤكدة في المحادثة (نص ← عدد).
  static Map<String, int> _confirmedUserTexts(Map<String, dynamic> conv) {
    final counts = <String, int>{};
    for (final m in _listOfMaps(conv['messages'])) {
      if (m['role']?.toString() != 'user' || _isUnsynced(m)) continue;
      final text = m['content']?.toString() ?? '';
      counts[text] = (counts[text] ?? 0) + 1;
    }
    return counts;
  }

  /// قبل الرفع: يصوّر معرّفات الرسائل غير المؤكدة في [batch] ويعلّمها «جارٍ
  /// الرفع». ما يُضاف بعد هذه اللحظة ليس في اللقطة ولا يُعدّ واصلاً.
  Map<String, Set<String>> _beginSync(List<Map<String, dynamic>> batch) {
    final sent = <String, Set<String>>{};
    for (final c in batch) {
      final convId = c['id']?.toString() ?? '';
      final conv = _conversations[convId];
      if (conv == null) continue;
      final messages = _listOfMaps(conv['messages']);
      final ids = <String>{};
      for (final m in messages) {
        final id = m[_kLocalId]?.toString() ?? '';
        if (id.isEmpty || !_isUnsynced(m)) continue;
        _setState(m, PendingSyncState.syncing);
        ids.add(id);
      }
      if (ids.isEmpty) continue;
      conv['messages'] = messages;
      sent[convId] = ids;
    }
    return sent;
  }

  /// بعد الرفع: رسائل اللقطة وحدها تصير «مؤكدة» عند النجاح، أو «فشل» (مع عدّ
  /// المحاولة) عند الفشل. رسالة أُضيفت أثناء الرفع تبقى «معلّقة» كما هي.
  void _endSync(Map<String, Set<String>> sent, {required bool delivered}) {
    for (final entry in sent.entries) {
      final conv = _conversations[entry.key];
      if (conv == null) continue;
      final messages = _listOfMaps(conv['messages']);
      for (final m in messages) {
        final id = m[_kLocalId]?.toString() ?? '';
        if (!entry.value.contains(id) || !_isUnsynced(m)) continue;
        if (delivered) {
          _setState(m, PendingSyncState.synced);
        } else {
          final attempts = ((m[_kAttempts] as num?)?.toInt() ?? 0) + 1;
          _setState(m, PendingSyncState.failed);
          m[_kAttempts] = attempts;
        }
      }
      conv['messages'] = messages;
    }
  }

  static List<Map<String, dynamic>> _stableByCreated(
      List<Map<String, dynamic>> items) {
    final indexed = [
      for (var i = 0; i < items.length; i++) MapEntry(i, items[i]),
    ];
    indexed.sort((a, b) {
      final ca = (a.value['created'] as num?)?.toDouble() ?? 0;
      final cb = (b.value['created'] as num?)?.toDouble() ?? 0;
      final c = ca.compareTo(cb);
      return c != 0 ? c : a.key.compareTo(b.key);
    });
    return [for (final e in indexed) e.value];
  }

  /// يبقي على الرسائل المعلّقة محلياً حين تحلّ نسخة الخادم محل المحادثة.
  /// رسالة معلّقة تُعدّ واصلة فقط إذا كان عند الخادم نصها بعدد يفوق ما عندنا
  /// منه مؤكداً (C5B1): رسالة بنص سبق إرساله ونجح لا تضيع بتطابق النص وحده،
  /// ولكل نسخة من الخادم تطابق رسالة معلّقة واحدة على الأكثر.
  static void _keepPending(
    Map<String, dynamic> serverConv,
    List<Map<String, dynamic>> pending,
    Map<String, int> confirmedLocal,
  ) {
    final messages = _listOfMaps(serverConv['messages']);
    final available = <String, int>{};
    for (final m in messages) {
      if (m['role']?.toString() != 'user') continue;
      final text = m['content']?.toString() ?? '';
      available[text] = (available[text] ?? 0) + 1;
    }
    for (final entry in confirmedLocal.entries) {
      final left = (available[entry.key] ?? 0) - entry.value;
      available[entry.key] = left < 0 ? 0 : left;
    }
    final keep = <Map<String, dynamic>>[];
    for (final p in pending) {
      final text = p['content']?.toString() ?? '';
      final left = available[text] ?? 0;
      if (left > 0) {
        available[text] = left - 1;
        continue;
      }
      keep.add(p);
    }
    if (keep.isEmpty) return;
    serverConv['messages'] = _stableByCreated([...messages, ...keep]);
  }

  /// C5: يحفظ رسالة مستخدم لم يصل بها الخادم (انقطاع/خادم نائم) في المحادثة
  /// [id] (تُنشأ إن لم تكن موجودة، بمعرّف محلي مثلاً). تبقى ظاهرة ومحفوظة
  /// بعد إعادة التشغيل، ويرفعها [restoreMissing] إلى الخادم عند عوده.
  /// تعيد true إن كُتبت فعلاً إلى الملف.
  Future<bool> recordPending(String id, String user) async {
    final saved = await recordPendingMessage(id, user);
    return saved != null && saved.persisted;
  }

  /// C5B1: كـ[recordPending] لكنها تعيد معرّف الرسالة الثابت الفريد. إن مُرّر
  /// [localId] وكانت الرسالة به موجودة في المحادثة نفسها فلا تتكرر (إعادة
  /// المحاولة آمنة)؛ ومعرّف موجود في محادثة أخرى أو بشكل غير صالح يُرفض (null).
  /// تعيد null أيضاً إن كان المعرّف أو النص فارغاً.
  Future<PendingSave?> recordPendingMessage(
    String id,
    String user, {
    String? localId,
  }) async {
    final text = user.trim();
    if (id.isEmpty || text.isEmpty) return null;
    if (localId != null && !_idShape.hasMatch(localId)) return null;

    final taken = _allLocalIds();
    final existing = _conversations[id];
    if (localId != null && taken.contains(localId)) {
      final inSame = existing != null &&
          _messagesOf(existing).any((m) => m[_kLocalId]?.toString() == localId);
      if (!inSame) return null;
      return PendingSave(localId, persisted: await _persist());
    }

    final now = _now();
    final conv = _conversations.putIfAbsent(
      id,
      () => {
        'id': id,
        'title': _titleFrom(text),
        'created': now,
        'updated': now,
        'messages': <Map<String, dynamic>>[],
      },
    );
    final newId = localId ?? _newMessageId(taken);
    final message = <String, dynamic>{
      'role': 'user',
      'content': text,
      'created': now,
      _kLocalId: newId,
    };
    _setState(message, PendingSyncState.pending);
    final messages = _messagesOf(conv)..add(message);
    conv['messages'] = messages;
    conv['updated'] = now;
    return PendingSave(newId, persisted: await _persist());
  }

  // ------------------------------------------------ local changes

  static double _now() => DateTime.now().millisecondsSinceEpoch / 1000.0;

  /// Same rule the server uses for the automatic title.
  static String _titleFrom(String text) {
    final clean = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
    if (clean.isEmpty) return 'محادثة جديدة';
    return clean.length > 80 ? clean.substring(0, 80) : clean;
  }

  /// Called after every successful exchange, so the phone is up to date
  /// even before the next sync.
  void recordTurn(String id, String user, String assistant) {
    final now = _now();
    final conv = _conversations.putIfAbsent(
      id,
      () => {
        'id': id,
        'title': _titleFrom(user),
        'created': now,
        'updated': now,
        'messages': <Map<String, dynamic>>[],
      },
    );

    final messages = _messagesOf(conv)
      ..add({'role': 'user', 'content': user, 'created': now})
      ..add({'role': 'assistant', 'content': assistant, 'created': now});

    conv['messages'] = messages;
    conv['updated'] = now;
    _save();
  }

  void remove(String id) {
    _conversations.remove(id);
    _save();
  }

  void rename(String id, String title) {
    final conv = _conversations[id];
    if (conv == null) return;
    conv['title'] = title;
    _save();
  }

  void removeMemoryByContent(String content) {
    _memories.removeWhere((m) => m['content']?.toString() == content);
    _save();
  }

  // ------------------------------------------------ talking to the server

  /// Copies newer server data into the phone backup.
  Future<void> pull(ChatApi api) async {
    final data = await api.backup(
      since: _syncedAt > 2 ? _syncedAt - 2 : null,
    );

    // B128A2: whatever the server still lists is filtered by the deletion log
    // BEFORE anything changes (a delete whose server confirmation is pending
    // must not come back into this copy). Fails closed.
    final memories = await _withoutDeleted(
        BrainDisableKind.memory, _listOfMaps(data['memories']));
    final experiences = await _withoutDeleted(
        BrainDisableKind.experience, _listOfMaps(data['experiences']));
    final skills = await _withoutDeleted(
        BrainDisableKind.skill, _listOfMaps(data['skills']));
    final hadMemories = _listOfMaps(data['memories']).isNotEmpty;
    final hadExperiences = _listOfMaps(data['experiences']).isNotEmpty;
    final hadSkills = _listOfMaps(data['skills']).isNotEmpty;

    final convs = data['conversations'];
    if (convs is List) {
      for (final item in convs.whereType<Map>()) {
        final conv = Map<String, dynamic>.from(item);
        final id = conv['id']?.toString() ?? '';
        if (id.isEmpty) continue;
        // C5: رسالة معلّقة محلياً لا تضيع حين تحلّ نسخة الخادم محلّها.
        final local = _conversations[id];
        final pending = local == null
            ? const <Map<String, dynamic>>[]
            : _pendingOf(local);
        final confirmed =
            local == null ? const <String, int>{} : _confirmedUserTexts(local);
        _conversations[id] = conv;
        if (pending.isNotEmpty) _keepPending(conv, pending, confirmed);
      }
    }

    // An EMPTY list from the server may just mean it lost its data, so it
    // never replaces what the phone holds (restoreMissing handles that).
    if (hadMemories) _memories = memories;
    if (hadExperiences) _experiences = experiences;
    if (hadSkills) _skills = skills;

    final serverTime = (data['server_time'] as num?)?.toDouble();
    if (serverTime != null) _syncedAt = serverTime;
    _save();
  }

  /// يسأل بوابة موافقة المحادثات (يفشل مغلقاً: لا بوابة أو رمت = لا).
  Future<bool> _mayUpload() => _askGate(_uploadConsent);

  /// C5B5: يسأل بوابة موافقة الذكريات والتجارب والمهارات (تفشل مغلقة أيضاً).
  Future<bool> _mayUploadBrain() => _askGate(_brainUploadConsent);

  static Future<bool> _askGate(Future<bool> Function()? gate) async {
    if (gate == null) return false;
    try {
      return await gate();
    } catch (_) {
      return false;
    }
  }

  /// Gives the server everything it is missing. Safe to call any time:
  /// the server never overwrites conversations it already has.
  ///
  /// **لا يُرسل شيء دون موافقة المستخدم الصريحة، وللموافقة نطاقان مستقلان
  /// (C5B5):**
  /// - [_uploadConsent] (مزامنة المحادثات): تحكم وحدها رفع المحادثات والرسائل
  ///   المعلّقة. بدونها [RestoreReport.blockedByConsent] ولا طلب محادثات.
  /// - [_brainUploadConsent] (الذكريات والتجارب والمهارات): تحكم وحدها رفع هذه
  ///   العناصر الثلاثة. بدونها [RestoreReport.brainBlockedByConsent] ولا
  ///   يُقرأ من الخادم لأجلها ولا يُرسل منها شيء.
  /// موافقة إحداهما لا تفتح الأخرى. وإن لم توجد أيٌّ منهما عادت الدالة قبل أي
  /// طلب شبكة. ما رُفض يبقى على الهاتف كما هو، لا يُحذف ولا يتغيّر.
  ///
  /// بعد موافقة المحادثات يرفع نوعين:
  /// 1) المحادثات غير الموجودة عند الخادم كاملةً (كما كان)،
  /// 2) الرسائل غير المؤكدة وحدها في محادثات موجودة عنده (C5B2)، كلٌّ بمعرّفه
  ///    الثابت `local_id` فلا تتكرر إن أُعيد الإرسال بعد ردٍّ ضاع.
  /// الفشل لا يُفقد رسالة: تبقى «فشل» محفوظة وتُعاد (الاستثناء يُعاد رميه).
  ///
  /// B128A2: items deleted for good are never given back, even from an old
  /// copy. If the deletion log cannot be read this throws before anything is
  /// sent (nothing is restored by guesswork).
  Future<RestoreReport> restoreMissing(ChatApi api) async {
    final mayConversations = await _mayUpload();
    final mayBrain = await _mayUploadBrain();
    if (!mayConversations && !mayBrain) {
      return const RestoreReport(
        blockedByConsent: true,
        brainBlockedByConsent: true,
      );
    }
    await pruneDeleted();

    var conversationsSent = 0;
    var messagesSent = 0;
    if (mayConversations) {
      final counts = await _uploadConversations(api);
      conversationsSent = counts.$1;
      messagesSent = counts.$2;
    }

    var memoriesSent = 0;
    var experiencesSent = 0;
    var skillsSent = 0;
    var brainBlocked = !mayBrain;
    if (mayBrain) {
      final counts = await _uploadBrainItems(api);
      if (counts == null) {
        // سُحبت الموافقة أثناء الرفع: لم يُرسل شيء من عناصر العقل.
        brainBlocked = true;
      } else {
        memoriesSent = counts.$1;
        experiencesSent = counts.$2;
        skillsSent = counts.$3;
      }
    }
    return RestoreReport(
      blockedByConsent: !mayConversations,
      brainBlockedByConsent: brainBlocked,
      conversationsSent: conversationsSent,
      messagesSent: messagesSent,
      memoriesSent: memoriesSent,
      experiencesSent: experiencesSent,
      skillsSent: skillsSent,
    );
  }

  /// يرفع المحادثات والرسائل المعلّقة فقط (بعد موافقة المحادثات). يعيد
  /// (محادثات أُرسلت، رسائل أُرسلت). هذا هو منطق C5B3/C5B1 كما كان بلا تغيير.
  Future<(int, int)> _uploadConversations(ChatApi api) async {
    final serverIds = (await api.listConversations()).map((c) => c.id).toSet();

    final jobs = <_UploadJob>[];
    for (final c in _conversations.values.toList()) {
      if (_messagesOf(c).isEmpty) continue;
      if (!serverIds.contains(c['id']?.toString())) {
        jobs.add(_UploadJob(c, full: true));
      } else if (_pendingOf(c).isNotEmpty) {
        jobs.add(_UploadJob(c, full: false));
      }
    }

    var conversationsSent = 0;
    var messagesSent = 0;

    // Small batches keep every request light.
    for (var i = 0; i < jobs.length; i += 10) {
      final end = i + 10 > jobs.length ? jobs.length : i + 10;
      final batch = jobs.sublist(i, end);
      // C5B1: لقطة الرسائل المرفوعة تُؤخذ مع بناء الطلب بلا أي انتظار بينهما.
      final sent = _beginSync([for (final j in batch) j.conv]);
      final payload = [
        for (final j in batch)
          j.full
              ? _withoutPendingFlags(j.conv)
              : _pendingOnlyForServer(j.conv),
      ];
      try {
        await api.restore({'conversations': payload});
      } catch (_) {
        // لم يتأكد الوصول: تبقى الرسائل محفوظة بحالة «فشل» وتُعاد لاحقاً.
        _endSync(sent, delivered: false);
        _save();
        rethrow;
      }
      // C5: وصلت هذه المحادثات الخادم، فلا تبقى رسائلها «معلّقة»؛ ورسالة
      // أُضيفت أثناء الرفع (ليست في اللقطة) تبقى معلّقة ولا تضيع.
      _endSync(sent, delivered: true);
      _save();
      conversationsSent += batch.length;
      for (final ids in sent.values) {
        messagesSent += ids.length;
      }
    }
    return (conversationsSent, messagesSent);
  }

  /// C5B5: يرفع الذكريات والتجارب والمهارات (بعد موافقتها المستقلة). يعيد
  /// null إن سُحبت الموافقة قبل الإرسال مباشرة (فلا يخرج شيء).
  Future<(int, int, int)?> _uploadBrainItems(ChatApi api) async {
    // Memories, experiences and skills are restored only when the server
    // has none, so things the user deleted are not brought back.
    final server = await api.backup(includeConversations: false);

    // Checked again right before sending: a delete registered while the
    // requests above were running must still win.
    final memories = await _withoutDeleted(BrainDisableKind.memory, _memories);
    final experiences =
        await _withoutDeleted(BrainDisableKind.experience, _experiences);
    final skills = await _withoutDeleted(BrainDisableKind.skill, _skills);
    final sendMemories =
        _listOfMaps(server['memories']).isEmpty && memories.isNotEmpty;
    final sendExperiences =
        _listOfMaps(server['experiences']).isEmpty && experiences.isNotEmpty;
    final sendSkills =
        _listOfMaps(server['skills']).isEmpty && skills.isNotEmpty;
    if (!sendMemories && !sendExperiences && !sendSkills) return (0, 0, 0);

    // الموافقة تُفحص من جديد قبل الإرسال مباشرة: سحبها أثناء الرفع يمنعه.
    if (!await _mayUploadBrain()) return null;
    await api.restore(<String, dynamic>{
      if (sendMemories) 'memories': memories,
      if (sendExperiences) 'experiences': experiences,
      if (sendSkills) 'skills': skills,
    });
    return (
      sendMemories ? memories.length : 0,
      sendExperiences ? experiences.length : 0,
      sendSkills ? skills.length : 0,
    );
  }

  /// Re-creates one conversation on the server from the phone's copy.
  /// Returns false when the phone has no copy, or when the user has not
  /// consented to sending conversations (C5B3).
  Future<bool> restoreConversation(ChatApi api, String id) async {
    final conv = _conversations[id];
    if (conv == null || _messagesOf(conv).isEmpty) return false;
    // C5B3: بلا موافقة صريحة لا تخرج المحادثة من الهاتف (false = لم تُرسل).
    if (!await _mayUpload()) return false;
    final sent = _beginSync([conv]);
    final payload = _withoutPendingFlags(conv);
    try {
      await api.restore({
        'conversations': [payload],
      });
    } catch (_) {
      _endSync(sent, delivered: false);
      _save();
      rethrow;
    }
    _endSync(sent, delivered: true);
    _save();
    return true;
  }
}
