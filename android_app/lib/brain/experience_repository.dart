import 'dart:convert';
import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

import 'brain_database.dart';
import 'brain_disable.dart';
import 'brain_experience.dart';
import 'brain_memory.dart'
    show DuplicatePolicy, formatBrainTimestamp, parseBrainTimestamp;
import 'brain_migration.dart';
import 'experience_exceptions.dart';
import 'experience_sql.dart';

/// Repository for the `experiences` table (Part 2C2-A).
///
/// Reuses the single [BrainDatabase] connection (the SAME one as
/// `MemoryRepository` and `KnowledgeRepository`); it never opens or creates a
/// database and never changes the schema.
///
/// Guarantees (same conventions as the other repositories):
///  * input is validated BEFORE any write; invalid input never reaches SQL;
///  * every write runs in a `BEGIN IMMEDIATE` transaction (rolled back on any
///    error);
///  * every SQL value is a bound parameter; sort order comes from a whitelist;
///  * database errors are never swallowed: they are mapped to a typed
///    [BrainStorageException] or wrapped in [ExperienceStorageException];
///  * relationships are checked with clear errors: the project and the task
///    must exist, and a task that belongs to a project cannot be attached to
///    an experience of a DIFFERENT project;
///  * an experience is `proposed` by default, never `verified` by default, and
///    an `extracted` experience cannot be created as anything but `proposed`;
///  * hard deletion needs explicit confirmation, is refused for `verified` /
///    `useful` experiences (demote first) and for experiences linked to skills
///    (unless `detachLinks`, which removes ONLY the link rows).
///
/// Timestamps written here are UTC ISO-8601 with milliseconds, and
/// `updated_at` never moves backwards even if the device clock does.
class ExperienceRepository {
  ExperienceRepository(
    this._brain, {
    DateTime Function()? clock,
    String Function()? idGenerator,
  })  : _clock = clock ?? DateTime.now,
        _newId = idGenerator ?? _randomId;

  final BrainDatabase _brain;
  final DateTime Function() _clock;
  final String Function() _newId;

  // ---- limits (aligned with the backend's MAX_EXPERIENCE_* constants) ------
  static const int maxTitleChars = 120;
  static const int maxContentChars = 4000;
  static const int maxOutcomeChars = 1000;
  static const int maxTypeChars = 40;
  static const int maxIdChars = 64;
  static const int maxMetadataBytes = 16 * 1024;
  static const int defaultLimit = 50;
  static const int maxLimit = 500;
  static const int maxSearchChars = 200;
  static const int maxSearchTerms = 8;
  static const String defaultType = 'lesson';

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

  /// Creates an experience and returns it as stored.
  ///
  /// [id] is optional (a random 32-hex id is generated). An existing id throws
  /// [ExperienceDuplicateIdException]; identical title+content in the same
  /// project and task is handled per [onDuplicate]. [projectId] / [taskId]
  /// must exist; if both are given and the task belongs to another project,
  /// [ExperienceRelationException] is thrown. The default [status] is
  /// `proposed`.
  BrainExperience create({
    required String title,
    required String content,
    String outcome = '',
    String? id,
    String type = defaultType,
    ExperienceSource source = ExperienceSource.user,
    ExperienceStatus status = ExperienceStatus.proposed,
    String? projectId,
    String? taskId,
    Map<String, dynamic>? metadata,
    DuplicatePolicy onDuplicate = DuplicatePolicy.reject,
  }) {
    final cleanTitle = _validateTitle(title);
    final cleanContent = _validateContent(content);
    final cleanOutcome = _validateOutcome(outcome);
    final cleanType = _validateType(type);
    final cleanId = id == null ? _newId() : _validateId(id);
    final cleanProject =
        projectId == null ? null : _validateId(projectId, field: 'projectId');
    final cleanTask =
        taskId == null ? null : _validateId(taskId, field: 'taskId');
    final metaJson = _encodeMetadata(metadata);
    if (source == ExperienceSource.extracted &&
        status != ExperienceStatus.proposed) {
      throw ExperienceValidationException(
          'status', 'an extracted experience must start as "proposed"');
    }

    return _write('create', (db) {
      if (_exists(db, ExperienceSql.idExists, cleanId)) {
        throw ExperienceDuplicateIdException(cleanId);
      }
      _checkRelations(db,
          project: cleanProject,
          task: cleanTask,
          checkProjectExists: true,
          checkTaskExists: true);
      final dupId = _findDuplicateId(
          db, cleanTitle, cleanContent, cleanProject, cleanTask, cleanId);
      if (dupId != null) {
        if (onDuplicate == DuplicatePolicy.returnExisting) {
          return _readRequired(db, dupId);
        }
        throw ExperienceDuplicateContentException(dupId);
      }
      final now = formatBrainTimestamp(_clock());
      try {
        db.execute(ExperienceSql.insert, [
          cleanId,
          cleanProject,
          cleanTask,
          cleanTitle,
          cleanContent,
          cleanOutcome,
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
          throw ExperienceDuplicateIdException(cleanId);
        }
        rethrow;
      }
      return _readRequired(db, cleanId);
    });
  }

  // =======================================================================
  // Read
  // =======================================================================

  /// The experience with [id], or null if there is none.
  BrainExperience? getById(String id) {
    final cleanId = _validateId(id);
    return _read('read', (db) {
      final rows = db.select(ExperienceSql.selectById, [cleanId]);
      return rows.isEmpty ? null : _fromRow(rows.first);
    });
  }

  /// Like [getById] but throws [ExperienceNotFoundException] when missing.
  BrainExperience getRequired(String id) =>
      getById(id) ?? (throw ExperienceNotFoundException(id.trim()));

  /// Lists experiences (default: newest update first, 50 per page).
  ///
  /// [type], [status], [projectId], [taskId] filter exactly; [search] keeps
  /// only experiences where EVERY whitespace-separated term appears in the
  /// title, the content or the outcome (case-insensitive for ASCII; `%` and
  /// `_` are matched literally).
  List<BrainExperience> list({
    String? type,
    ExperienceStatus? status,
    String? projectId,
    String? taskId,
    String? search,
    BrainDisabledFilter disabled = BrainDisabledFilter.any,
    ExperienceSort sort = ExperienceSort.updatedDesc,
    int limit = defaultLimit,
    int offset = 0,
  }) {
    if (limit < 1 || limit > maxLimit) {
      throw ExperienceValidationException(
          'limit', 'must be between 1 and $maxLimit');
    }
    if (offset < 0) {
      throw ExperienceValidationException('offset', 'must be >= 0');
    }
    final f = _buildFilter(type, status, projectId, taskId, search, disabled);
    final sql = '${ExperienceSql.listPrefix}${f.where} ${_orderBy(sort)} '
        '${ExperienceSql.limitOffset}';
    return _read('list', (db) {
      final rows = db.select(sql, [...f.args, limit, offset]);
      return rows.map(_fromRow).toList(growable: false);
    });
  }

  /// Number of experiences matching the same filters as [list] (for paging).
  int count({
    String? type,
    ExperienceStatus? status,
    String? projectId,
    String? taskId,
    String? search,
    BrainDisabledFilter disabled = BrainDisabledFilter.any,
  }) {
    final f = _buildFilter(type, status, projectId, taskId, search, disabled);
    final sql = '${ExperienceSql.countPrefix}${f.where}';
    return _read('count', (db) => db.select(sql, f.args).first['c'] as int);
  }

  /// Basic text search; [query] must contain at least one term.
  List<BrainExperience> search(
    String query, {
    String? type,
    ExperienceStatus? status,
    String? projectId,
    String? taskId,
    BrainDisabledFilter disabled = BrainDisabledFilter.any,
    ExperienceSort sort = ExperienceSort.updatedDesc,
    int limit = defaultLimit,
    int offset = 0,
  }) {
    if (query.trim().isEmpty) {
      throw ExperienceValidationException('query', 'must not be empty');
    }
    return list(
      type: type,
      status: status,
      projectId: projectId,
      taskId: taskId,
      search: query,
      disabled: disabled,
      sort: sort,
      limit: limit,
      offset: offset,
    );
  }

  /// تعطيل تجربة (B120): تبقى كاملة في القاعدة وتُستبعد من الاسترجاع. لا يتغير
  /// `status` ولا الحذف النهائي. إن كانت معطلة أصلاً لا يُكتب شيء.
  BrainExperience disable(String id) {
    final current = getRequired(id);
    if (current.isDisabled) return current;
    return update(id,
        metadata: metadataWithDisabled(current.metadata, _clock()),
        expectedUpdatedAt: current.updatedAt);
  }

  /// إعادة تفعيل تجربة معطلة (يُزال الوسم فقط). إن كانت نشطة أصلاً لا يُكتب شيء.
  BrainExperience enable(String id) {
    final current = getRequired(id);
    if (!current.isDisabled) return current;
    return update(id,
        metadata: metadataWithoutDisabled(current.metadata),
        expectedUpdatedAt: current.updatedAt);
  }

  /// Ids of the skills linked to [experienceId] (oldest link first). Read
  /// only: links are managed by the future Skills repository. Throws
  /// [ExperienceNotFoundException] if the experience does not exist.
  List<String> linkedSkillIds(String experienceId) {
    final e = _validateId(experienceId);
    return _read('linkedSkillIds', (db) {
      if (!_exists(db, ExperienceSql.idExists, e)) {
        throw ExperienceNotFoundException(e);
      }
      return db
          .select(ExperienceSql.linkedSkillIds, [e])
          .map((r) => r['skill_id'] as String)
          .toList(growable: false);
    });
  }

  // =======================================================================
  // Update
  // =======================================================================

  /// Partial update: only the fields you pass change. `source` and ids are
  /// immutable. [outcome] may be set to an empty string to clear it. Pass
  /// [clearProject] / [clearTask] to detach from a project / task.
  /// [metadata] REPLACES the stored metadata.
  ///
  /// With [expectedUpdatedAt] (the value you read earlier) the update is
  /// refused with [ExperienceConflictException] if the row changed meanwhile.
  /// Returns the stored experience; if nothing actually changes, nothing is
  /// written and `updated_at` is untouched.
  BrainExperience update(
    String id, {
    String? title,
    String? content,
    String? outcome,
    String? type,
    ExperienceStatus? status,
    String? projectId,
    bool clearProject = false,
    String? taskId,
    bool clearTask = false,
    Map<String, dynamic>? metadata,
    DateTime? expectedUpdatedAt,
  }) {
    final cleanId = _validateId(id);
    if (projectId != null && clearProject) {
      throw ExperienceValidationException(
          'projectId', 'cannot set and clear the project together');
    }
    if (taskId != null && clearTask) {
      throw ExperienceValidationException(
          'taskId', 'cannot set and clear the task together');
    }
    final cleanTitle = title == null ? null : _validateTitle(title);
    final cleanContent = content == null ? null : _validateContent(content);
    final cleanOutcome = outcome == null ? null : _validateOutcome(outcome);
    final cleanType = type == null ? null : _validateType(type);
    final cleanProject =
        projectId == null ? null : _validateId(projectId, field: 'projectId');
    final cleanTask =
        taskId == null ? null : _validateId(taskId, field: 'taskId');
    final metaJson = metadata == null ? null : _encodeMetadata(metadata);
    if (cleanTitle == null &&
        cleanContent == null &&
        cleanOutcome == null &&
        cleanType == null &&
        status == null &&
        cleanProject == null &&
        !clearProject &&
        cleanTask == null &&
        !clearTask &&
        metaJson == null) {
      throw ExperienceValidationException('update', 'no field to change');
    }
    return _write('update', (db) {
      final current = _readRequired(db, cleanId);
      if (expectedUpdatedAt != null) {
        final exp = formatBrainTimestamp(expectedUpdatedAt);
        final act = formatBrainTimestamp(current.updatedAt);
        if (exp != act) throw ExperienceConflictException(cleanId, exp, act);
      }

      final newProject =
          clearProject ? null : (cleanProject ?? current.projectId);
      final newTask = clearTask ? null : (cleanTask ?? current.taskId);
      final projectChanged = newProject != current.projectId;
      final taskChanged = newTask != current.taskId;
      if (projectChanged || taskChanged) {
        _checkRelations(db,
            project: newProject,
            task: newTask,
            checkProjectExists: projectChanged,
            checkTaskExists: taskChanged);
      }

      final sets = <String>[];
      final args = <Object?>[];

      final titleChanged = cleanTitle != null && cleanTitle != current.title;
      final contentChanged =
          cleanContent != null && cleanContent != current.content;
      if (titleChanged || contentChanged || projectChanged || taskChanged) {
        final dup = _findDuplicateId(
          db,
          cleanTitle ?? current.title,
          cleanContent ?? current.content,
          newProject,
          newTask,
          cleanId,
        );
        if (dup != null) throw ExperienceDuplicateContentException(dup);
      }
      if (titleChanged) {
        sets.add(ExperienceSql.setTitle);
        args.add(cleanTitle);
      }
      if (contentChanged) {
        sets.add(ExperienceSql.setContent);
        args.add(cleanContent);
      }
      if (cleanOutcome != null && cleanOutcome != current.outcome) {
        sets.add(ExperienceSql.setOutcome);
        args.add(cleanOutcome);
      }
      if (cleanType != null && cleanType != current.type) {
        sets.add(ExperienceSql.setType);
        args.add(cleanType);
      }
      if (status != null && status != current.status) {
        sets.add(ExperienceSql.setStatus);
        args.add(status.dbValue);
      }
      if (projectChanged) {
        sets.add(ExperienceSql.setProject);
        args.add(newProject);
      }
      if (taskChanged) {
        sets.add(ExperienceSql.setTask);
        args.add(newTask);
      }
      if (metaJson != null && metaJson != jsonEncode(current.metadata)) {
        sets.add(ExperienceSql.setMetadata);
        args.add(metaJson);
      }

      if (sets.isEmpty) return current;

      sets.add(ExperienceSql.setUpdatedAt);
      args.add(_nextUpdatedAt(current.updatedAt));
      args.add(cleanId);
      db.execute(
          'UPDATE experiences SET ${sets.join(', ')} WHERE id = ?', args);
      _expectOneChange(db, 'update', cleanId);
      return _readRequired(db, cleanId);
    });
  }

  /// Convenience: changes only the status (promote / demote).
  BrainExperience setStatus(String id, ExperienceStatus status,
          {DateTime? expectedUpdatedAt}) =>
      update(id, status: status, expectedUpdatedAt: expectedUpdatedAt);

  // =======================================================================
  // Controlled deletion
  // =======================================================================

  /// Permanently deletes an experience. Refused (nothing is deleted) unless:
  ///  * [confirm] is true,
  ///  * its status is `proposed` or `failed` (a `verified` / `useful`
  ///    experience must be demoted with [update] first), and
  ///  * it is not linked to any skill — or [detachLinks] is true, in which case
  ///    ONLY the `skill_experiences` rows are removed (never the skills).
  ///
  /// Returns the number of skill links that were removed.
  int delete(String id, {required bool confirm, bool detachLinks = false}) {
    final cleanId = _validateId(id);
    if (!confirm) {
      throw ExperienceDeletionRefusedException(
          cleanId, 'confirm: true is required');
    }
    return _write('delete', (db) {
      final current = _readRequired(db, cleanId);
      if (current.status.isProtected) {
        throw ExperienceDeletionRefusedException(
            cleanId,
            'status is "${current.status.dbValue}"; '
            'change it to proposed or failed first');
      }
      final links =
          db.select(ExperienceSql.countSkillLinks, [cleanId]).first['c'] as int;
      if (links > 0 && !detachLinks) {
        throw ExperienceDeletionRefusedException(
            cleanId,
            'still linked to $links skill(s); '
            'pass detachLinks: true to remove the links');
      }
      // skill_experiences rows go with it (ON DELETE CASCADE, foreign_keys=ON).
      db.execute(ExperienceSql.deleteById, [cleanId]);
      _expectOneChange(db, 'delete', cleanId);
      if (_exists(db, ExperienceSql.idExists, cleanId)) {
        throw ExperienceStorageException(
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
    if (t.isEmpty) throw ExperienceValidationException('title', 'is required');
    if (t.runes.length > maxTitleChars) {
      throw ExperienceValidationException('title',
          'is ${t.runes.length} characters; maximum is $maxTitleChars');
    }
    if (_anyControl.hasMatch(t)) {
      throw ExperienceValidationException(
          'title', 'must be one line without control characters');
    }
    return t;
  }

  String _validateContent(String content) {
    final c = content.trim();
    if (c.isEmpty) {
      throw ExperienceValidationException('content', 'is required');
    }
    if (c.runes.length > maxContentChars) {
      throw ExperienceValidationException('content',
          'is ${c.runes.length} characters; maximum is $maxContentChars');
    }
    if (_badControl.hasMatch(c)) {
      throw ExperienceValidationException(
          'content', 'contains control characters');
    }
    return c;
  }

  /// The outcome is optional: an empty string is valid and means "none".
  String _validateOutcome(String outcome) {
    final o = outcome.trim();
    if (o.runes.length > maxOutcomeChars) {
      throw ExperienceValidationException('outcome',
          'is ${o.runes.length} characters; maximum is $maxOutcomeChars');
    }
    if (_badControl.hasMatch(o)) {
      throw ExperienceValidationException(
          'outcome', 'contains control characters');
    }
    return o;
  }

  String _validateType(String type) {
    final t = type.trim().toLowerCase();
    if (t.isEmpty) throw ExperienceValidationException('type', 'is required');
    if (t.length > maxTypeChars) {
      throw ExperienceValidationException(
          'type', 'maximum is $maxTypeChars characters');
    }
    if (!_typePattern.hasMatch(t)) {
      throw ExperienceValidationException(
          'type', 'use letters, digits, "_", "-", "." or ":" (no spaces)');
    }
    return t;
  }

  String _validateId(String id, {String field = 'id'}) {
    final v = id.trim();
    if (v.isEmpty) throw ExperienceValidationException(field, 'is required');
    if (v.length > maxIdChars) {
      throw ExperienceValidationException(
          field, 'maximum is $maxIdChars characters');
    }
    if (!_idPattern.hasMatch(v)) {
      throw ExperienceValidationException(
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
      throw ExperienceValidationException(
          'metadata', 'is not JSON-encodable: ${e.cause}');
    }
    if (utf8.encode(json).length > maxMetadataBytes) {
      throw ExperienceValidationException(
          'metadata', 'larger than $maxMetadataBytes bytes');
    }
    return json;
  }

  // =======================================================================
  // Internals
  // =======================================================================

  /// Relationship rules (checked inside the write transaction):
  ///  * the project must exist (when [checkProjectExists]);
  ///  * the task must exist (when [checkTaskExists]);
  ///  * if the task belongs to a project and an experience project is given,
  ///    they must be the same project. A task without a project is compatible
  ///    with any project. (The SQL foreign keys remain the last safety net.)
  void _checkRelations(
    Database db, {
    required String? project,
    required String? task,
    required bool checkProjectExists,
    required bool checkTaskExists,
  }) {
    if (project != null &&
        checkProjectExists &&
        !_exists(db, ExperienceSql.projectExists, project)) {
      throw ExperienceValidationException(
          'projectId', 'project "$project" does not exist');
    }
    if (task == null) return;
    final rows = db.select(ExperienceSql.taskProject, [task]);
    if (rows.isEmpty) {
      if (checkTaskExists) {
        throw ExperienceValidationException(
            'taskId', 'task "$task" does not exist');
      }
      return;
    }
    final taskProject = rows.first['project_id'] as String?;
    if (project != null && taskProject != null && taskProject != project) {
      throw ExperienceRelationException(
          'taskId',
          'task "$task" belongs to project "$taskProject", '
              'not to project "$project"');
    }
  }

  ({String where, List<Object?> args}) _buildFilter(
    String? type,
    ExperienceStatus? status,
    String? projectId,
    String? taskId,
    String? search,
    BrainDisabledFilter disabled,
  ) {
    final clauses = <String>[];
    final args = <Object?>[];
    if (type != null) {
      clauses.add(ExperienceSql.whereType);
      args.add(_validateType(type));
    }
    if (status != null) {
      clauses.add(ExperienceSql.whereStatus);
      args.add(status.dbValue);
    }
    if (projectId != null) {
      clauses.add(ExperienceSql.whereProject);
      args.add(_validateId(projectId, field: 'projectId'));
    }
    if (taskId != null) {
      clauses.add(ExperienceSql.whereTask);
      args.add(_validateId(taskId, field: 'taskId'));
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
          throw ExperienceValidationException(
              'search', 'maximum is $maxSearchChars characters');
        }
        final terms = q.split(RegExp(r'\s+'));
        if (terms.length > maxSearchTerms) {
          throw ExperienceValidationException(
              'search', 'maximum is $maxSearchTerms terms');
        }
        for (final t in terms) {
          clauses.add(ExperienceSql.whereTermLike);
          final pattern = '%${escapeLike(t)}%';
          args
            ..add(pattern) // title
            ..add(pattern) // content
            ..add(pattern); // outcome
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

  String _orderBy(ExperienceSort sort) {
    switch (sort) {
      case ExperienceSort.updatedDesc:
        return ExperienceSql.orderUpdatedDesc;
      case ExperienceSort.updatedAsc:
        return ExperienceSql.orderUpdatedAsc;
      case ExperienceSort.createdDesc:
        return ExperienceSql.orderCreatedDesc;
      case ExperienceSort.createdAsc:
        return ExperienceSql.orderCreatedAsc;
      case ExperienceSort.titleAsc:
        return ExperienceSql.orderTitleAsc;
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

  String? _findDuplicateId(Database db, String title, String content,
      String? projectId, String? taskId, String selfId) {
    final rows = db.select(
        ExperienceSql.findDuplicate, [title, content, projectId, taskId, selfId]);
    return rows.isEmpty ? null : rows.first['id'] as String;
  }

  BrainExperience _readRequired(Database db, String id) {
    final rows = db.select(ExperienceSql.selectById, [id]);
    if (rows.isEmpty) throw ExperienceNotFoundException(id);
    return _fromRow(rows.first);
  }

  void _expectOneChange(Database db, String op, String id) {
    final n = db.select(ExperienceSql.changes).first['c'] as int;
    if (n != 1) {
      throw ExperienceStorageException(
          op, 'expected 1 row changed for "$id", got $n');
    }
  }

  BrainExperience _fromRow(Row row) {
    final id = row['id'] as String;
    final source = ExperienceSource.fromDb(row['source'] as String);
    final status = ExperienceStatus.fromDb(row['status'] as String);
    if (source == null) {
      throw ExperienceDataException(id, 'unknown source "${row['source']}"');
    }
    if (status == null) {
      throw ExperienceDataException(id, 'unknown status "${row['status']}"');
    }
    final DateTime created;
    final DateTime updated;
    try {
      created = parseBrainTimestamp(row['created_at'] as String);
      updated = parseBrainTimestamp(row['updated_at'] as String);
    } on FormatException catch (e) {
      throw ExperienceDataException(id, 'bad date (${e.source})');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(row['metadata'] as String);
    } on FormatException catch (e) {
      throw ExperienceDataException(id, 'metadata is not JSON (${e.message})');
    }
    if (decoded is! Map<String, dynamic>) {
      throw ExperienceDataException(id, 'metadata is not a JSON object');
    }
    return BrainExperience(
      id: id,
      projectId: row['project_id'] as String?,
      taskId: row['task_id'] as String?,
      title: row['title'] as String,
      content: row['content'] as String,
      outcome: row['outcome'] as String,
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
      throw ExperienceStorageException(op, e);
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
      throw ExperienceStorageException(op, e);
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
      throw ExperienceStorageException(op, e);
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
