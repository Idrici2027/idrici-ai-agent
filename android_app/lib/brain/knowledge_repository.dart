import 'dart:convert';
import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

import 'brain_database.dart';
import 'brain_disable.dart';
import 'brain_knowledge.dart';
import 'brain_memory.dart'
    show DuplicatePolicy, formatBrainTimestamp, parseBrainTimestamp;
import 'brain_migration.dart';
import 'knowledge_exceptions.dart';
import 'knowledge_sql.dart';

/// Repository for the `knowledge` table and its `knowledge_memories` links
/// (Part 2C1-B).
///
/// Reuses the single [BrainDatabase] connection (the SAME one as
/// `MemoryRepository`); it never opens or creates a database and never changes
/// the schema.
///
/// Guarantees (same conventions as `MemoryRepository`):
///  * input is validated BEFORE any write; invalid input never reaches SQL;
///  * every write runs in a `BEGIN IMMEDIATE` transaction (rolled back on any
///    error), so creating an item together with its memory links is atomic;
///  * every SQL value is a bound parameter; sort order comes from a whitelist;
///  * database errors are never swallowed: they are mapped to a typed
///    [BrainStorageException] or wrapped in [KnowledgeStorageException];
///  * an item is archived first and only then can be hard-deleted, with an
///    explicit confirmation, and never while it is still linked to memories or
///    skills unless the caller says so (and then ONLY the link rows go).
///
/// Timestamps written here are UTC ISO-8601 with milliseconds, and
/// `updated_at` never moves backwards even if the device clock does.
class KnowledgeRepository {
  KnowledgeRepository(
    this._brain, {
    DateTime Function()? clock,
    String Function()? idGenerator,
  })  : _clock = clock ?? DateTime.now,
        _newId = idGenerator ?? _randomId;

  final BrainDatabase _brain;
  final DateTime Function() _clock;
  final String Function() _newId;

  // ---- limits ------------------------------------------------------------
  // Title/content limits follow the backend's experience limits (120 / 4000).
  static const int maxTitleChars = 120;
  static const int maxContentChars = 4000;
  static const int maxTypeChars = 40;
  static const int maxIdChars = 64;
  static const int maxMetadataBytes = 16 * 1024;
  static const int maxLinksPerCreate = 100;
  static const int defaultLimit = 50;
  static const int maxLimit = 500;
  static const int maxSearchChars = 200;
  static const int maxSearchTerms = 8;
  static const String defaultType = 'note';

  static final RegExp _typePattern = RegExp(r'^[a-z0-9][a-z0-9_.:\-]*$');
  static final RegExp _idPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.:\-]*$');
  // NUL and other C0 control characters (tab/newline/CR are allowed in content).
  static final RegExp _badControl =
      RegExp(r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]');
  // The title is one line: no control characters at all.
  static final RegExp _anyControl = RegExp(r'[\u0000-\u001F\u007F]');

  // =======================================================================
  // Create
  // =======================================================================

  /// Creates a knowledge item and returns it as stored.
  ///
  /// [id] is optional (a random 32-hex id is generated). An existing id throws
  /// [KnowledgeDuplicateIdException]; identical title+content is handled per
  /// [onDuplicate]. [memoryIds] links the new item to existing memories in the
  /// SAME transaction: if any memory does not exist, nothing is written.
  BrainKnowledge create({
    required String title,
    required String content,
    String? id,
    String type = defaultType,
    KnowledgeSource source = KnowledgeSource.user,
    KnowledgeStatus status = KnowledgeStatus.active,
    List<String>? memoryIds,
    Map<String, dynamic>? metadata,
    DuplicatePolicy onDuplicate = DuplicatePolicy.reject,
  }) {
    final cleanTitle = _validateTitle(title);
    final cleanContent = _validateContent(content);
    final cleanType = _validateType(type);
    final cleanId = id == null ? _newId() : _validateId(id);
    final cleanMemories = _validateMemoryIds(memoryIds);
    final metaJson = _encodeMetadata(metadata);

    return _write('create', (db) {
      if (_exists(db, KnowledgeSql.idExists, cleanId)) {
        throw KnowledgeDuplicateIdException(cleanId);
      }
      final dupId = _findDuplicateId(db, cleanTitle, cleanContent, cleanId);
      if (dupId != null) {
        if (onDuplicate == DuplicatePolicy.returnExisting) {
          return _readRequired(db, dupId);
        }
        throw KnowledgeDuplicateContentException(dupId);
      }
      for (final m in cleanMemories) {
        if (!_exists(db, KnowledgeSql.memoryExists, m)) {
          throw KnowledgeLinkException(cleanId, m, 'memory does not exist');
        }
      }
      final now = formatBrainTimestamp(_clock());
      try {
        db.execute(KnowledgeSql.insert, [
          cleanId,
          cleanTitle,
          cleanContent,
          cleanType,
          source.dbValue,
          status.dbValue,
          now,
          now,
          metaJson,
        ]);
      } on SqliteException catch (e) {
        // Backstop for the id pre-check: SQLITE_CONSTRAINT_PRIMARYKEY.
        if (e.extendedResultCode == 1555 || e.extendedResultCode == 2067) {
          throw KnowledgeDuplicateIdException(cleanId);
        }
        rethrow;
      }
      for (final m in cleanMemories) {
        db.execute(KnowledgeSql.insertLink, [cleanId, m, now]);
      }
      return _readRequired(db, cleanId);
    });
  }

  // =======================================================================
  // Read
  // =======================================================================

  /// The knowledge item with [id], or null if there is none.
  BrainKnowledge? getById(String id) {
    final cleanId = _validateId(id);
    return _read('read', (db) {
      final rows = db.select(KnowledgeSql.selectById, [cleanId]);
      return rows.isEmpty ? null : _fromRow(rows.first);
    });
  }

  /// Like [getById] but throws [KnowledgeNotFoundException] when missing.
  BrainKnowledge getRequired(String id) =>
      getById(id) ?? (throw KnowledgeNotFoundException(id.trim()));

  /// Lists knowledge (default: newest update first, 50 per page).
  ///
  /// [type], [status] filter exactly; [memoryId] keeps only items linked to
  /// that memory; [search] keeps only items where EVERY whitespace-separated
  /// term appears in the title or the content (case-insensitive for ASCII; `%`
  /// and `_` are matched literally).
  List<BrainKnowledge> list({
    String? type,
    KnowledgeStatus? status,
    String? memoryId,
    String? search,
    BrainDisabledFilter disabled = BrainDisabledFilter.any,
    KnowledgeSort sort = KnowledgeSort.updatedDesc,
    int limit = defaultLimit,
    int offset = 0,
  }) {
    if (limit < 1 || limit > maxLimit) {
      throw KnowledgeValidationException(
          'limit', 'must be between 1 and $maxLimit');
    }
    if (offset < 0) {
      throw KnowledgeValidationException('offset', 'must be >= 0');
    }
    final f = _buildFilter(type, status, memoryId, search, disabled);
    final sql = '${KnowledgeSql.listPrefix}${f.where} ${_orderBy(sort)} '
        '${KnowledgeSql.limitOffset}';
    return _read('list', (db) {
      final rows = db.select(sql, [...f.args, limit, offset]);
      return rows.map(_fromRow).toList(growable: false);
    });
  }

  /// Number of items matching the same filters as [list] (for paging).
  int count({
    String? type,
    KnowledgeStatus? status,
    String? memoryId,
    String? search,
    BrainDisabledFilter disabled = BrainDisabledFilter.any,
  }) {
    final f = _buildFilter(type, status, memoryId, search, disabled);
    final sql = '${KnowledgeSql.countPrefix}${f.where}';
    return _read('count', (db) => db.select(sql, f.args).first['c'] as int);
  }

  /// Basic text search; [query] must contain at least one term.
  List<BrainKnowledge> search(
    String query, {
    String? type,
    KnowledgeStatus? status,
    String? memoryId,
    BrainDisabledFilter disabled = BrainDisabledFilter.any,
    KnowledgeSort sort = KnowledgeSort.updatedDesc,
    int limit = defaultLimit,
    int offset = 0,
  }) {
    if (query.trim().isEmpty) {
      throw KnowledgeValidationException('query', 'must not be empty');
    }
    return list(
      type: type,
      status: status,
      memoryId: memoryId,
      search: query,
      disabled: disabled,
      sort: sort,
      limit: limit,
      offset: offset,
    );
  }

  // =======================================================================
  // Update
  // =======================================================================

  /// Partial update: only the fields you pass change. `source` and ids are
  /// immutable. [metadata] REPLACES the stored metadata. Links are changed
  /// with [linkMemory] / [unlinkMemory], not here.
  ///
  /// With [expectedUpdatedAt] (the value you read earlier) the update is
  /// refused with [KnowledgeConflictException] if the row changed meanwhile.
  /// Returns the stored item; if nothing actually changes, nothing is written
  /// and `updated_at` is untouched.
  BrainKnowledge update(
    String id, {
    String? title,
    String? content,
    String? type,
    KnowledgeStatus? status,
    Map<String, dynamic>? metadata,
    DateTime? expectedUpdatedAt,
  }) {
    final cleanId = _validateId(id);
    final cleanTitle = title == null ? null : _validateTitle(title);
    final cleanContent = content == null ? null : _validateContent(content);
    final cleanType = type == null ? null : _validateType(type);
    final metaJson = metadata == null ? null : _encodeMetadata(metadata);
    if (cleanTitle == null &&
        cleanContent == null &&
        cleanType == null &&
        status == null &&
        metaJson == null) {
      throw KnowledgeValidationException('update', 'no field to change');
    }
    return _write('update', (db) {
      final current = _readRequired(db, cleanId);
      if (expectedUpdatedAt != null) {
        final exp = formatBrainTimestamp(expectedUpdatedAt);
        final act = formatBrainTimestamp(current.updatedAt);
        if (exp != act) throw KnowledgeConflictException(cleanId, exp, act);
      }

      final sets = <String>[];
      final args = <Object?>[];
      final titleChanged = cleanTitle != null && cleanTitle != current.title;
      final contentChanged =
          cleanContent != null && cleanContent != current.content;

      if (titleChanged || contentChanged) {
        final dup = _findDuplicateId(
          db,
          cleanTitle ?? current.title,
          cleanContent ?? current.content,
          cleanId,
        );
        if (dup != null) throw KnowledgeDuplicateContentException(dup);
      }
      if (titleChanged) {
        sets.add(KnowledgeSql.setTitle);
        args.add(cleanTitle);
      }
      if (contentChanged) {
        sets.add(KnowledgeSql.setContent);
        args.add(cleanContent);
      }
      if (cleanType != null && cleanType != current.type) {
        sets.add(KnowledgeSql.setType);
        args.add(cleanType);
      }
      if (status != null && status != current.status) {
        sets.add(KnowledgeSql.setStatus);
        args.add(status.dbValue);
      }
      if (metaJson != null && metaJson != jsonEncode(current.metadata)) {
        sets.add(KnowledgeSql.setMetadata);
        args.add(metaJson);
      }

      if (sets.isEmpty) return current;

      sets.add(KnowledgeSql.setUpdatedAt);
      args.add(_nextUpdatedAt(current.updatedAt));
      args.add(cleanId);
      db.execute('UPDATE knowledge SET ${sets.join(', ')} WHERE id = ?', args);
      _expectOneChange(db, 'update', cleanId);
      return _readRequired(db, cleanId);
    });
  }

  /// Soft delete: marks the item `archived`. Reversible with [restore].
  BrainKnowledge archive(String id) =>
      update(id, status: KnowledgeStatus.archived);

  /// Undo [archive].
  BrainKnowledge restore(String id) =>
      update(id, status: KnowledgeStatus.active);

  /// تعطيل معرفة (B120): تبقى كاملة في القاعدة وتُستبعد من الاسترجاع. لا يتغير
  /// `status` ولا الحذف النهائي. إن كانت معطلة أصلاً لا يُكتب شيء.
  BrainKnowledge disable(String id) {
    final current = getRequired(id);
    if (current.isDisabled) return current;
    return update(id,
        metadata: metadataWithDisabled(current.metadata, _clock()),
        expectedUpdatedAt: current.updatedAt);
  }

  /// إعادة تفعيل معرفة معطلة (يُزال الوسم فقط). إن كانت نشطة أصلاً لا يُكتب شيء.
  BrainKnowledge enable(String id) {
    final current = getRequired(id);
    if (!current.isDisabled) return current;
    return update(id,
        metadata: metadataWithoutDisabled(current.metadata),
        expectedUpdatedAt: current.updatedAt);
  }


  // =======================================================================
  // Relationships: knowledge <-> memories
  // =======================================================================

  /// Links [knowledgeId] to [memoryId]. Both must exist. Returns true if the
  /// link was created, false if it already existed (nothing written).
  /// Does not change either row's `updated_at`.
  bool linkMemory(String knowledgeId, String memoryId) {
    final k = _validateId(knowledgeId, field: 'knowledgeId');
    final m = _validateId(memoryId, field: 'memoryId');
    return _write('link', (db) {
      if (!_exists(db, KnowledgeSql.idExists, k)) {
        throw KnowledgeNotFoundException(k);
      }
      if (!_exists(db, KnowledgeSql.memoryExists, m)) {
        throw KnowledgeLinkException(k, m, 'memory does not exist');
      }
      if (db.select(KnowledgeSql.linkExists, [k, m]).isNotEmpty) return false;
      db.execute(
          KnowledgeSql.insertLink, [k, m, formatBrainTimestamp(_clock())]);
      _expectOneChange(db, 'link', k);
      return true;
    });
  }

  /// Removes the link only (neither the knowledge item nor the memory is
  /// touched). Returns true if a link was removed, false if there was none.
  bool unlinkMemory(String knowledgeId, String memoryId) {
    final k = _validateId(knowledgeId, field: 'knowledgeId');
    final m = _validateId(memoryId, field: 'memoryId');
    return _write('unlink', (db) {
      if (!_exists(db, KnowledgeSql.idExists, k)) {
        throw KnowledgeNotFoundException(k);
      }
      db.execute(KnowledgeSql.deleteLink, [k, m]);
      final n = db.select(KnowledgeSql.changes).first['c'] as int;
      if (n > 1) {
        throw KnowledgeStorageException(
            'unlink', 'expected at most 1 link removed, got $n');
      }
      return n == 1;
    });
  }

  /// Ids of the memories linked to [knowledgeId] (oldest link first).
  /// Throws [KnowledgeNotFoundException] if the item does not exist.
  List<String> linkedMemoryIds(String knowledgeId) {
    final k = _validateId(knowledgeId, field: 'knowledgeId');
    return _read('linkedMemoryIds', (db) {
      if (!_exists(db, KnowledgeSql.idExists, k)) {
        throw KnowledgeNotFoundException(k);
      }
      return db
          .select(KnowledgeSql.linkedMemoryIds, [k])
          .map((r) => r['memory_id'] as String)
          .toList(growable: false);
    });
  }

  /// Ids of the knowledge items linked to [memoryId] (empty if none).
  List<String> knowledgeIdsForMemory(String memoryId) {
    final m = _validateId(memoryId, field: 'memoryId');
    return _read(
        'knowledgeIdsForMemory',
        (db) => db
            .select(KnowledgeSql.knowledgeIdsForMemory, [m])
            .map((r) => r['knowledge_id'] as String)
            .toList(growable: false));
  }

  // =======================================================================
  // Controlled deletion
  // =======================================================================

  /// Permanently deletes a knowledge item. Refused (nothing is deleted) unless:
  ///  * [confirm] is true,
  ///  * the item is already archived, and
  ///  * it has no links to memories or skills — or [detachLinks] is true, in
  ///    which case ONLY those link rows are removed (never the memories or
  ///    skills themselves).
  ///
  /// Returns the number of links that were removed.
  int delete(String id, {required bool confirm, bool detachLinks = false}) {
    final cleanId = _validateId(id);
    if (!confirm) {
      throw KnowledgeDeletionRefusedException(
          cleanId, 'confirm: true is required');
    }
    return _write('delete', (db) {
      final current = _readRequired(db, cleanId);
      if (!current.isArchived) {
        throw KnowledgeDeletionRefusedException(
            cleanId, 'item is active; archive it first');
      }
      final memLinks =
          db.select(KnowledgeSql.countMemoryLinks, [cleanId]).first['c'] as int;
      final skillLinks =
          db.select(KnowledgeSql.countSkillLinks, [cleanId]).first['c'] as int;
      final links = memLinks + skillLinks;
      if (links > 0 && !detachLinks) {
        throw KnowledgeDeletionRefusedException(
            cleanId,
            'still linked to $memLinks memory(ies) and $skillLinks skill(s); '
            'pass detachLinks: true to remove the links');
      }
      // knowledge_memories / skill_knowledge rows go with it
      // (ON DELETE CASCADE, foreign_keys=ON).
      db.execute(KnowledgeSql.deleteById, [cleanId]);
      _expectOneChange(db, 'delete', cleanId);
      if (_exists(db, KnowledgeSql.idExists, cleanId)) {
        throw KnowledgeStorageException(
            'delete', 'row still present after DELETE');
      }
      return links;
    });
  }

  // =======================================================================
  // Validation
  // =======================================================================

  String _validateTitle(String title) {
    final t = title.trim();
    if (t.isEmpty) throw KnowledgeValidationException('title', 'is required');
    if (t.runes.length > maxTitleChars) {
      throw KnowledgeValidationException(
          'title', 'is ${t.runes.length} characters; maximum is $maxTitleChars');
    }
    if (_anyControl.hasMatch(t)) {
      throw KnowledgeValidationException(
          'title', 'must be one line without control characters');
    }
    return t;
  }

  String _validateContent(String content) {
    final c = content.trim();
    if (c.isEmpty) {
      throw KnowledgeValidationException('content', 'is required');
    }
    if (c.runes.length > maxContentChars) {
      throw KnowledgeValidationException('content',
          'is ${c.runes.length} characters; maximum is $maxContentChars');
    }
    if (_badControl.hasMatch(c)) {
      throw KnowledgeValidationException(
          'content', 'contains control characters');
    }
    return c;
  }

  String _validateType(String type) {
    final t = type.trim().toLowerCase();
    if (t.isEmpty) throw KnowledgeValidationException('type', 'is required');
    if (t.length > maxTypeChars) {
      throw KnowledgeValidationException(
          'type', 'maximum is $maxTypeChars characters');
    }
    if (!_typePattern.hasMatch(t)) {
      throw KnowledgeValidationException(
          'type', 'use letters, digits, "_", "-", "." or ":" (no spaces)');
    }
    return t;
  }

  String _validateId(String id, {String field = 'id'}) {
    final v = id.trim();
    if (v.isEmpty) throw KnowledgeValidationException(field, 'is required');
    if (v.length > maxIdChars) {
      throw KnowledgeValidationException(
          field, 'maximum is $maxIdChars characters');
    }
    if (!_idPattern.hasMatch(v)) {
      throw KnowledgeValidationException(
          field, 'use letters, digits, "_", "-", "." or ":" (no spaces)');
    }
    return v;
  }

  /// Validates, trims and de-duplicates (order kept) the memory ids to link.
  List<String> _validateMemoryIds(List<String>? ids) {
    if (ids == null || ids.isEmpty) return const [];
    if (ids.length > maxLinksPerCreate) {
      throw KnowledgeValidationException(
          'memoryIds', 'maximum is $maxLinksPerCreate links per create');
    }
    final seen = <String>{};
    final out = <String>[];
    for (final raw in ids) {
      final v = _validateId(raw, field: 'memoryIds');
      if (seen.add(v)) out.add(v);
    }
    return out;
  }

  String _encodeMetadata(Map<String, dynamic>? metadata) {
    if (metadata == null) return '{}';
    final String json;
    try {
      json = jsonEncode(metadata);
    } on JsonUnsupportedObjectError catch (e) {
      throw KnowledgeValidationException(
          'metadata', 'is not JSON-encodable: ${e.cause}');
    }
    if (utf8.encode(json).length > maxMetadataBytes) {
      throw KnowledgeValidationException(
          'metadata', 'larger than $maxMetadataBytes bytes');
    }
    return json;
  }

  // =======================================================================
  // Internals
  // =======================================================================

  ({String where, List<Object?> args}) _buildFilter(
    String? type,
    KnowledgeStatus? status,
    String? memoryId,
    String? search,
    BrainDisabledFilter disabled,
  ) {
    final clauses = <String>[];
    final args = <Object?>[];
    if (type != null) {
      clauses.add(KnowledgeSql.whereType);
      args.add(_validateType(type));
    }
    if (status != null) {
      clauses.add(KnowledgeSql.whereStatus);
      args.add(status.dbValue);
    }
    if (memoryId != null) {
      clauses.add(KnowledgeSql.whereLinkedMemory);
      args.add(_validateId(memoryId, field: 'memoryId'));
    }
    if (disabled == BrainDisabledFilter.enabledOnly) {
      clauses.add(BrainDisableSql.whereEnabled);
    } else if (disabled == BrainDisabledFilter.disabledOnly) {
      clauses.add(BrainDisableSql.whereDisabled);
    }
    if (search != null) {
      final q = search.trim();
      if (q.isNotEmpty) {
        if (q.runes.length > maxSearchChars) {
          throw KnowledgeValidationException(
              'search', 'maximum is $maxSearchChars characters');
        }
        final terms = q.split(RegExp(r'\s+'));
        if (terms.length > maxSearchTerms) {
          throw KnowledgeValidationException(
              'search', 'maximum is $maxSearchTerms terms');
        }
        for (final t in terms) {
          clauses.add(KnowledgeSql.whereTermLike);
          final pattern = '%${escapeLike(t)}%';
          args
            ..add(pattern) // title
            ..add(pattern); // content
        }
      }
    }
    final where = clauses.isEmpty ? '' : ' WHERE ${clauses.join(' AND ')}';
    return (where: where, args: args);
  }

  /// Escapes `\`, `%` and `_` for `LIKE ... ESCAPE '\'`.
  static String escapeLike(String term) => term
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');

  String _orderBy(KnowledgeSort sort) {
    switch (sort) {
      case KnowledgeSort.updatedDesc:
        return KnowledgeSql.orderUpdatedDesc;
      case KnowledgeSort.updatedAsc:
        return KnowledgeSql.orderUpdatedAsc;
      case KnowledgeSort.createdDesc:
        return KnowledgeSql.orderCreatedDesc;
      case KnowledgeSort.createdAsc:
        return KnowledgeSql.orderCreatedAsc;
      case KnowledgeSort.titleAsc:
        return KnowledgeSql.orderTitleAsc;
    }
  }

  /// `updated_at` for a write: now, but strictly after the previous value.
  String _nextUpdatedAt(DateTime previous) {
    var next = _clock().toUtc();
    final floor = previous.add(const Duration(milliseconds: 1));
    if (!next.isAfter(previous)) next = floor;
    return formatBrainTimestamp(next);
  }

  bool _exists(Database db, String sql, String id) =>
      db.select(sql, [id]).isNotEmpty;

  String? _findDuplicateId(
      Database db, String title, String content, String selfId) {
    final rows =
        db.select(KnowledgeSql.findDuplicate, [title, content, selfId]);
    return rows.isEmpty ? null : rows.first['id'] as String;
  }

  BrainKnowledge _readRequired(Database db, String id) {
    final rows = db.select(KnowledgeSql.selectById, [id]);
    if (rows.isEmpty) throw KnowledgeNotFoundException(id);
    return _fromRow(rows.first);
  }

  void _expectOneChange(Database db, String op, String id) {
    final n = db.select(KnowledgeSql.changes).first['c'] as int;
    if (n != 1) {
      throw KnowledgeStorageException(
          op, 'expected 1 row changed for "$id", got $n');
    }
  }

  BrainKnowledge _fromRow(Row row) {
    final id = row['id'] as String;
    final source = KnowledgeSource.fromDb(row['source'] as String);
    final status = KnowledgeStatus.fromDb(row['status'] as String);
    if (source == null) {
      throw KnowledgeDataException(id, 'unknown source "${row['source']}"');
    }
    if (status == null) {
      throw KnowledgeDataException(id, 'unknown status "${row['status']}"');
    }
    final DateTime created;
    final DateTime updated;
    try {
      created = parseBrainTimestamp(row['created_at'] as String);
      updated = parseBrainTimestamp(row['updated_at'] as String);
    } on FormatException catch (e) {
      throw KnowledgeDataException(id, 'bad date (${e.source})');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(row['metadata'] as String);
    } on FormatException catch (e) {
      throw KnowledgeDataException(id, 'metadata is not JSON (${e.message})');
    }
    if (decoded is! Map<String, dynamic>) {
      throw KnowledgeDataException(id, 'metadata is not a JSON object');
    }
    return BrainKnowledge(
      id: id,
      title: row['title'] as String,
      content: row['content'] as String,
      type: row['type'] as String,
      source: source,
      status: status,
      createdAt: created,
      updatedAt: updated,
      metadata: decoded,
    );
  }

  /// Runs a read. Typed Brain errors pass through; anything else is wrapped.
  T _read<T>(String op, T Function(Database db) body) {
    try {
      return body(_brain.raw);
    } on BrainStorageException {
      rethrow;
    } catch (e) {
      throw KnowledgeStorageException(op, e);
    }
  }

  /// Runs [body] in a BEGIN IMMEDIATE transaction. Rolls back on any error and
  /// rethrows it (typed errors unchanged, SQLite errors mapped/wrapped). A
  /// failure of ROLLBACK itself never hides the original error.
  T _write<T>(String op, T Function(Database db) body) {
    final db = _brain.raw; // throws BrainClosedException if closed
    try {
      db.execute('BEGIN IMMEDIATE');
    } catch (e) {
      throw KnowledgeStorageException(op, e);
    }
    try {
      final result = body(db);
      db.execute('COMMIT');
      return result;
    } catch (e) {
      try {
        db.execute('ROLLBACK');
      } catch (_) {
        // Transaction already ended; the original error below is what matters.
      }
      if (e is BrainStorageException) rethrow;
      throw KnowledgeStorageException(op, e);
    }
  }

  static String _randomId() {
    final r = Random.secure();
    final b = StringBuffer();
    for (var i = 0; i < 16; i++) {
      b.write(r.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return b.toString();
  }
}
