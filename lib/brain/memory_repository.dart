import 'dart:convert';
import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

import 'brain_database.dart';
import 'brain_disable.dart';
import 'brain_memory.dart';
import 'brain_migration.dart';
import 'memory_exceptions.dart';
import 'memory_sql.dart';

/// Repository for the `memories` table (Part 2C1-A).
///
/// Reuses the single [BrainDatabase] connection; it never opens or creates a
/// database and never changes the schema.
///
/// Guarantees:
///  * input is validated BEFORE any write; invalid input never reaches SQL;
///  * every write runs in a `BEGIN IMMEDIATE` transaction (rolled back on any
///    error), so check-then-write sequences cannot interleave;
///  * every SQL value is a bound parameter; sort order comes from a whitelist;
///  * database errors are never swallowed: they are mapped to a typed
///    [BrainStorageException] or wrapped in [MemoryStorageException];
///  * a memory is archived first and only then can be hard-deleted, with an
///    explicit confirmation, and never while it is still linked to knowledge
///    unless the caller says so.
///
/// Timestamps written here are UTC ISO-8601 with milliseconds, and
/// `updated_at` never moves backwards even if the device clock does.
class MemoryRepository {
  MemoryRepository(
    this._brain, {
    DateTime Function()? clock,
    String Function()? idGenerator,
  })  : _clock = clock ?? DateTime.now,
        _newId = idGenerator ?? _randomId;

  final BrainDatabase _brain;
  final DateTime Function() _clock;
  final String Function() _newId;

  // ---- limits (content limit = MAX_MEMORY_CHARS of backend/memory.py) ----
  static const int maxContentChars = 2000;
  static const int maxTypeChars = 40;
  static const int maxIdChars = 64;
  static const int maxMetadataBytes = 16 * 1024;
  static const int defaultLimit = 50;
  static const int maxLimit = 500;
  static const int maxSearchChars = 200;
  static const int maxSearchTerms = 8;
  static const String defaultType = 'note';

  static final RegExp _typePattern = RegExp(r'^[a-z0-9][a-z0-9_.:\-]*$');
  static final RegExp _idPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.:\-]*$');
  // NUL and other C0 control characters (tab/newline/CR are allowed in content).
  static final RegExp _badControl = RegExp(r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]');

  // =======================================================================
  // Create
  // =======================================================================

  /// Creates a memory and returns it as stored.
  ///
  /// [id] is optional (a random 32-hex id is generated). An existing id
  /// throws [MemoryDuplicateIdException]; identical content in the same
  /// project is handled per [onDuplicate].
  BrainMemory create({
    required String content,
    String? id,
    String type = defaultType,
    MemorySource source = MemorySource.user,
    MemoryStatus status = MemoryStatus.active,
    String? projectId,
    Map<String, dynamic>? metadata,
    DuplicatePolicy onDuplicate = DuplicatePolicy.reject,
  }) {
    final cleanContent = _validateContent(content);
    final cleanType = _validateType(type);
    final cleanId = id == null ? _newId() : _validateId(id);
    final cleanProject = projectId == null ? null : _validateId(projectId, field: 'projectId');
    final metaJson = _encodeMetadata(metadata);

    return _write('create', (db) {
      if (_exists(db, MemorySql.idExists, cleanId)) {
        throw MemoryDuplicateIdException(cleanId);
      }
      if (cleanProject != null && !_exists(db, MemorySql.projectExists, cleanProject)) {
        throw MemoryValidationException('projectId', 'project "$cleanProject" does not exist');
      }
      final dupId = _findDuplicateId(db, cleanContent, cleanProject, cleanId);
      if (dupId != null) {
        if (onDuplicate == DuplicatePolicy.returnExisting) {
          return _readRequired(db, dupId);
        }
        throw MemoryDuplicateContentException(dupId);
      }
      final now = formatBrainTimestamp(_clock());
      try {
        db.execute(MemorySql.insert, [
          cleanId,
          cleanProject,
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
          throw MemoryDuplicateIdException(cleanId);
        }
        rethrow;
      }
      return _readRequired(db, cleanId);
    });
  }

  // =======================================================================
  // Read
  // =======================================================================

  /// The memory with [id], or null if there is none.
  BrainMemory? getById(String id) {
    final cleanId = _validateId(id);
    return _read('read', (db) {
      final rows = db.select(MemorySql.selectById, [cleanId]);
      return rows.isEmpty ? null : _fromRow(rows.first);
    });
  }

  /// Like [getById] but throws [MemoryNotFoundException] when missing.
  BrainMemory getRequired(String id) =>
      getById(id) ?? (throw MemoryNotFoundException(id.trim()));

  /// Lists memories (default: newest update first, 50 per page).
  ///
  /// [type], [status], [projectId] filter exactly; [search] keeps only
  /// memories whose content contains EVERY whitespace-separated term
  /// (case-insensitive for ASCII; `%` and `_` are matched literally).
  List<BrainMemory> list({
    String? type,
    MemoryStatus? status,
    String? projectId,
    String? search,
    BrainDisabledFilter disabled = BrainDisabledFilter.any,
    MemorySort sort = MemorySort.updatedDesc,
    int limit = defaultLimit,
    int offset = 0,
  }) {
    if (limit < 1 || limit > maxLimit) {
      throw MemoryValidationException('limit', 'must be between 1 and $maxLimit');
    }
    if (offset < 0) {
      throw MemoryValidationException('offset', 'must be >= 0');
    }
    final f = _buildFilter(type, status, projectId, search, disabled);
    final sql = '${MemorySql.listPrefix}${f.where} ${_orderBy(sort)} '
        '${MemorySql.limitOffset}';
    return _read('list', (db) {
      final rows = db.select(sql, [...f.args, limit, offset]);
      return rows.map(_fromRow).toList(growable: false);
    });
  }

  /// Number of memories matching the same filters as [list] (for paging).
  int count({
    String? type,
    MemoryStatus? status,
    String? projectId,
    String? search,
    BrainDisabledFilter disabled = BrainDisabledFilter.any,
  }) {
    final f = _buildFilter(type, status, projectId, search, disabled);
    final sql = '${MemorySql.countPrefix}${f.where}';
    return _read('count', (db) => db.select(sql, f.args).first['c'] as int);
  }

  /// Basic text search; [query] must contain at least one term.
  List<BrainMemory> search(
    String query, {
    String? type,
    MemoryStatus? status,
    String? projectId,
    BrainDisabledFilter disabled = BrainDisabledFilter.any,
    MemorySort sort = MemorySort.updatedDesc,
    int limit = defaultLimit,
    int offset = 0,
  }) {
    if (query.trim().isEmpty) {
      throw MemoryValidationException('query', 'must not be empty');
    }
    return list(
      type: type,
      status: status,
      projectId: projectId,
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
  /// immutable. Pass [clearProject] to detach from a project. [metadata]
  /// REPLACES the stored metadata.
  ///
  /// With [expectedUpdatedAt] (the value you read earlier) the update is
  /// refused with [MemoryConflictException] if the row changed meanwhile.
  /// Returns the stored memory; if nothing actually changes, nothing is
  /// written and `updated_at` is untouched.
  BrainMemory update(
    String id, {
    String? content,
    String? type,
    MemoryStatus? status,
    String? projectId,
    bool clearProject = false,
    Map<String, dynamic>? metadata,
    DateTime? expectedUpdatedAt,
  }) {
    final cleanId = _validateId(id);
    if (projectId != null && clearProject) {
      throw MemoryValidationException('projectId', 'cannot set and clear the project together');
    }
    final cleanContent = content == null ? null : _validateContent(content);
    final cleanType = type == null ? null : _validateType(type);
    final cleanProject = projectId == null ? null : _validateId(projectId, field: 'projectId');
    final metaJson = metadata == null ? null : _encodeMetadata(metadata);
    if (cleanContent == null &&
        cleanType == null &&
        status == null &&
        cleanProject == null &&
        !clearProject &&
        metaJson == null) {
      throw MemoryValidationException('update', 'no field to change');
    }
    return _write('update', (db) {
      final current = _readRequired(db, cleanId);
      if (expectedUpdatedAt != null) {
        final exp = formatBrainTimestamp(expectedUpdatedAt);
        final act = formatBrainTimestamp(current.updatedAt);
        if (exp != act) throw MemoryConflictException(cleanId, exp, act);
      }

      final newProject = clearProject ? null : (cleanProject ?? current.projectId);
      if (cleanProject != null &&
          cleanProject != current.projectId &&
          !_exists(db, MemorySql.projectExists, cleanProject)) {
        throw MemoryValidationException('projectId', 'project "$cleanProject" does not exist');
      }

      final sets = <String>[];
      final args = <Object?>[];
      var changed = false;

      if (cleanContent != null && cleanContent != current.content) {
        final dup = _findDuplicateId(db, cleanContent, newProject, cleanId);
        if (dup != null) throw MemoryDuplicateContentException(dup);
        sets.add(MemorySql.setContent);
        args.add(cleanContent);
        changed = true;
      }
      if (cleanType != null && cleanType != current.type) {
        sets.add(MemorySql.setType);
        args.add(cleanType);
        changed = true;
      }
      if (status != null && status != current.status) {
        sets.add(MemorySql.setStatus);
        args.add(status.dbValue);
        changed = true;
      }
      if (newProject != current.projectId) {
        // Moving a memory to another project must not create a duplicate there.
        final dup = _findDuplicateId(db, cleanContent ?? current.content, newProject, cleanId);
        if (dup != null) throw MemoryDuplicateContentException(dup);
        sets.add(MemorySql.setProject);
        args.add(newProject);
        changed = true;
      }
      if (metaJson != null && metaJson != jsonEncode(current.metadata)) {
        sets.add(MemorySql.setMetadata);
        args.add(metaJson);
        changed = true;
      }

      if (!changed) return current;

      sets.add(MemorySql.setUpdatedAt);
      args.add(_nextUpdatedAt(current.updatedAt));
      args.add(cleanId);
      db.execute('UPDATE memories SET ${sets.join(', ')} WHERE id = ?', args);
      _expectOneChange(db, 'update', cleanId);
      return _readRequired(db, cleanId);
    });
  }

  /// Soft delete: marks the memory `archived`. Reversible with [restore].
  BrainMemory archive(String id) => update(id, status: MemoryStatus.archived);

  /// Undo [archive].
  BrainMemory restore(String id) => update(id, status: MemoryStatus.active);

  /// تعطيل ذكرى (B120): تبقى كاملة في القاعدة وتُستبعد من الاسترجاع. لا يتغير
  /// `status` ولا الحذف النهائي. إن كانت معطلة أصلاً لا يُكتب شيء.
  BrainMemory disable(String id) {
    final current = getRequired(id);
    if (current.isDisabled) return current;
    return update(id,
        metadata: metadataWithDisabled(current.metadata, _clock()),
        expectedUpdatedAt: current.updatedAt);
  }

  /// إعادة تفعيل ذكرى معطلة (يُزال الوسم فقط). إن كانت نشطة أصلاً لا يُكتب شيء.
  BrainMemory enable(String id) {
    final current = getRequired(id);
    if (!current.isDisabled) return current;
    return update(id,
        metadata: metadataWithoutDisabled(current.metadata),
        expectedUpdatedAt: current.updatedAt);
  }

  // =======================================================================
  // Controlled deletion
  // =======================================================================

  /// Permanently deletes a memory. Refused (nothing is deleted) unless:
  ///  * [confirm] is true,
  ///  * the memory is already archived, and
  ///  * it has no links to knowledge items — or [detachLinks] is true, in
  ///    which case ONLY those links are removed (never the knowledge items).
  ///
  /// Returns the number of links that were removed.
  int delete(String id, {required bool confirm, bool detachLinks = false}) {
    final cleanId = _validateId(id);
    if (!confirm) {
      throw MemoryDeletionRefusedException(cleanId, 'confirm: true is required');
    }
    return _write('delete', (db) {
      final current = _readRequired(db, cleanId);
      if (!current.isArchived) {
        throw MemoryDeletionRefusedException(
            cleanId, 'memory is active; archive it first');
      }
      final links = db.select(MemorySql.countLinks, [cleanId]).first['c'] as int;
      if (links > 0 && !detachLinks) {
        throw MemoryDeletionRefusedException(cleanId,
            'still linked to $links knowledge item(s); pass detachLinks: true to remove the links');
      }
      // knowledge_memories rows go with it (ON DELETE CASCADE, foreign_keys=ON).
      db.execute(MemorySql.deleteById, [cleanId]);
      _expectOneChange(db, 'delete', cleanId);
      if (_exists(db, MemorySql.idExists, cleanId)) {
        throw MemoryStorageException('delete', 'row still present after DELETE');
      }
      return links;
    });
  }

  // =======================================================================
  // Validation
  // =======================================================================

  String _validateContent(String content) {
    final c = content.trim();
    if (c.isEmpty) throw MemoryValidationException('content', 'is required');
    if (c.runes.length > maxContentChars) {
      throw MemoryValidationException(
          'content', 'is ${c.runes.length} characters; maximum is $maxContentChars');
    }
    if (_badControl.hasMatch(c)) {
      throw MemoryValidationException('content', 'contains control characters');
    }
    return c;
  }

  String _validateType(String type) {
    final t = type.trim().toLowerCase();
    if (t.isEmpty) throw MemoryValidationException('type', 'is required');
    if (t.length > maxTypeChars) {
      throw MemoryValidationException('type', 'maximum is $maxTypeChars characters');
    }
    if (!_typePattern.hasMatch(t)) {
      throw MemoryValidationException(
          'type', 'use letters, digits, "_", "-", "." or ":" (no spaces)');
    }
    return t;
  }

  String _validateId(String id, {String field = 'id'}) {
    final v = id.trim();
    if (v.isEmpty) throw MemoryValidationException(field, 'is required');
    if (v.length > maxIdChars) {
      throw MemoryValidationException(field, 'maximum is $maxIdChars characters');
    }
    if (!_idPattern.hasMatch(v)) {
      throw MemoryValidationException(
          field, 'use letters, digits, "_", "-", "." or ":" (no spaces)');
    }
    return v;
  }

  String _encodeMetadata(Map<String, dynamic>? metadata) {
    if (metadata == null) return '{}';
    final String json;
    try {
      json = jsonEncode(metadata);
    } on JsonUnsupportedObjectError catch (e) {
      throw MemoryValidationException('metadata', 'is not JSON-encodable: ${e.cause}');
    }
    if (utf8.encode(json).length > maxMetadataBytes) {
      throw MemoryValidationException('metadata', 'larger than $maxMetadataBytes bytes');
    }
    return json;
  }

  // =======================================================================
  // Internals
  // =======================================================================

  ({String where, List<Object?> args}) _buildFilter(
    String? type,
    MemoryStatus? status,
    String? projectId,
    String? search,
    BrainDisabledFilter disabled,
  ) {
    final clauses = <String>[];
    final args = <Object?>[];
    if (type != null) {
      clauses.add(MemorySql.whereType);
      args.add(_validateType(type));
    }
    if (status != null) {
      clauses.add(MemorySql.whereStatus);
      args.add(status.dbValue);
    }
    if (projectId != null) {
      clauses.add(MemorySql.whereProject);
      args.add(_validateId(projectId, field: 'projectId'));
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
          throw MemoryValidationException('search', 'maximum is $maxSearchChars characters');
        }
        final terms = q.split(RegExp(r'\s+'));
        if (terms.length > maxSearchTerms) {
          throw MemoryValidationException('search', 'maximum is $maxSearchTerms terms');
        }
        for (final t in terms) {
          clauses.add(MemorySql.whereContentLike);
          args.add('%${escapeLike(t)}%');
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

  String _orderBy(MemorySort sort) {
    switch (sort) {
      case MemorySort.updatedDesc:
        return MemorySql.orderUpdatedDesc;
      case MemorySort.updatedAsc:
        return MemorySql.orderUpdatedAsc;
      case MemorySort.createdDesc:
        return MemorySql.orderCreatedDesc;
      case MemorySort.createdAsc:
        return MemorySql.orderCreatedAsc;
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

  String? _findDuplicateId(Database db, String content, String? projectId, String selfId) {
    final rows = db.select(MemorySql.findDuplicate, [content, projectId, selfId]);
    return rows.isEmpty ? null : rows.first['id'] as String;
  }

  BrainMemory _readRequired(Database db, String id) {
    final rows = db.select(MemorySql.selectById, [id]);
    if (rows.isEmpty) throw MemoryNotFoundException(id);
    return _fromRow(rows.first);
  }

  void _expectOneChange(Database db, String op, String id) {
    final n = db.select(MemorySql.changes).first['c'] as int;
    if (n != 1) {
      throw MemoryStorageException(op, 'expected 1 row changed for "$id", got $n');
    }
  }

  BrainMemory _fromRow(Row row) {
    final id = row['id'] as String;
    final source = MemorySource.fromDb(row['source'] as String);
    final status = MemoryStatus.fromDb(row['status'] as String);
    if (source == null) throw MemoryDataException(id, 'unknown source "${row['source']}"');
    if (status == null) throw MemoryDataException(id, 'unknown status "${row['status']}"');
    final DateTime created;
    final DateTime updated;
    try {
      created = parseBrainTimestamp(row['created_at'] as String);
      updated = parseBrainTimestamp(row['updated_at'] as String);
    } on FormatException catch (e) {
      throw MemoryDataException(id, 'bad date (${e.source})');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(row['metadata'] as String);
    } on FormatException catch (e) {
      throw MemoryDataException(id, 'metadata is not JSON (${e.message})');
    }
    if (decoded is! Map<String, dynamic>) {
      throw MemoryDataException(id, 'metadata is not a JSON object');
    }
    return BrainMemory(
      id: id,
      projectId: row['project_id'] as String?,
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
      throw MemoryStorageException(op, e);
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
      throw MemoryStorageException(op, e);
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
      throw MemoryStorageException(op, e);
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
