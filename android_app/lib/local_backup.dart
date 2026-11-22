import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
  })  : _deletedCheck = deletedCheck,
        _baseDirectory = baseDirectory;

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
    try {
      final file = await _file();
      if (!await file.exists()) return;

      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return;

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
    } catch (_) {
      // A damaged backup file must never stop the app.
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
              ))
          .toList(),
    );
  }

  bool has(String id) => _conversations.containsKey(id);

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
        if (id.isNotEmpty) _conversations[id] = conv;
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

  /// Gives the server everything it is missing. Safe to call any time:
  /// the server never overwrites conversations it already has.
  ///
  /// B128A2: items deleted for good are never given back, even from an old
  /// copy. If the deletion log cannot be read this throws before anything is
  /// sent (nothing is restored by guesswork).
  Future<void> restoreMissing(ChatApi api) async {
    await pruneDeleted();

    final serverIds = (await api.listConversations()).map((c) => c.id).toSet();

    final missing = _conversations.values
        .where((c) =>
            !serverIds.contains(c['id']?.toString()) &&
            _messagesOf(c).isNotEmpty)
        .toList();

    // Small batches keep every request light.
    for (var i = 0; i < missing.length; i += 10) {
      final end = i + 10 > missing.length ? missing.length : i + 10;
      await api.restore({'conversations': missing.sublist(i, end)});
    }

    // Memories, experiences and skills are restored only when the server
    // has none, so things the user deleted are not brought back.
    final server = await api.backup(includeConversations: false);

    // Checked again right before sending: a delete registered while the
    // requests above were running must still win.
    final memories = await _withoutDeleted(BrainDisableKind.memory, _memories);
    final experiences =
        await _withoutDeleted(BrainDisableKind.experience, _experiences);
    final skills = await _withoutDeleted(BrainDisableKind.skill, _skills);
    final restoreExtra = <String, dynamic>{
      if (_listOfMaps(server['memories']).isEmpty && memories.isNotEmpty)
        'memories': memories,
      if (_listOfMaps(server['experiences']).isEmpty && experiences.isNotEmpty)
        'experiences': experiences,
      if (_listOfMaps(server['skills']).isEmpty && skills.isNotEmpty)
        'skills': skills,
    };
    if (restoreExtra.isNotEmpty) {
      await api.restore(restoreExtra);
    }
  }

  /// Re-creates one conversation on the server from the phone's copy.
  /// Returns false when the phone has no copy.
  Future<bool> restoreConversation(ChatApi api, String id) async {
    final conv = _conversations[id];
    if (conv == null || _messagesOf(conv).isEmpty) return false;
    await api.restore({
      'conversations': [conv],
    });
    return true;
  }
}
