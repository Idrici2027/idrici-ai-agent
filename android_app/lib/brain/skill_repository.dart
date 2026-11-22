import 'dart:convert';
import 'dart:math';

import 'package:sqlite3/sqlite3.dart';

import 'brain_database.dart';
import 'brain_disable.dart';
import 'brain_memory.dart'
    show DuplicatePolicy, formatBrainTimestamp, parseBrainTimestamp;
import 'brain_migration.dart';
import 'brain_skill.dart';
import 'skill_exceptions.dart';
import 'skill_sql.dart';

/// Repository for the `skills` table (Part 2C2-B1).
///
/// Reuses the single [BrainDatabase] connection (the SAME one as the Memories,
/// Knowledge and Experiences repositories); it never opens or creates a
/// database and never changes the schema. It stores and retrieves skill
/// records ONLY: no learning, execution or workflow logic.
///
/// Guarantees (same conventions as the other repositories):
///  * input is validated BEFORE any write; invalid input never reaches SQL;
///  * every write runs in a `BEGIN IMMEDIATE` transaction (rolled back on any
///    error); every SQL value is a bound parameter; sort order is whitelisted;
///  * database errors are never swallowed (typed or [SkillStorageException]);
///  * names are unique case-insensitively (`idx_skills_name`), checked with a
///    clear error before the unique index is hit;
///  * hard deletion needs explicit confirmation, is refused for `active`
///    skills (archive first) and for skills with knowledge / experience links
///    (unless `detachLinks`, which removes ONLY the link rows).
class SkillRepository {
  SkillRepository(
    this._brain, {
    DateTime Function()? clock,
    String Function()? idGenerator,
  })  : _clock = clock ?? DateTime.now,
        _newId = idGenerator ?? _randomId;

  final BrainDatabase _brain;
  final DateTime Function() _clock;
  final String Function() _newId;

  // Limits aligned with the backend's MAX_SKILL_* constants.
  static const int maxNameChars = 80;
  static const int maxDescriptionChars = 300;
  static const int maxContentChars = 4000;
  static const int maxTypeChars = 40;
  static const int maxIdChars = 64;
  static const int maxMetadataBytes = 16 * 1024;
  static const int defaultLimit = 50;
  static const int maxLimit = 500;
  static const int maxSearchChars = 200;
  static const int maxSearchTerms = 8;
  static const String defaultType = 'procedure';

  static final RegExp _typePattern = RegExp(r'^[a-z0-9][a-z0-9_.:\-]*$');
  static final RegExp _idPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.:\-]*$');
  static final RegExp _badControl =
      RegExp(r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]');
  static final RegExp _anyControl = RegExp(r'[\u0000-\u001F\u007F]');

  // ======================================================================
  // Create
  // ======================================================================

  /// Creates a skill and returns it as stored. Default status: `active`.
  /// An existing id throws [SkillDuplicateIdException]; an existing name
  /// (trimmed, case-insensitive) is handled per [onDuplicate].
  BrainSkill create({
    required String name,
    String description = '',
    String content = '',
    String? id,
    String type = defaultType,
    SkillSource source = SkillSource.user,
    SkillStatus status = SkillStatus.active,
    Map<String, dynamic>? metadata,
    DuplicatePolicy onDuplicate = DuplicatePolicy.reject,
  }) {
    final cleanName = _validateName(name);
    final cleanDesc = _validateDescription(description);
    final cleanContent = _validateContent(content);
    final cleanType = _validateType(type);
    final cleanId = id == null ? _newId() : _validateId(id);
    final metaJson = _encodeMetadata(metadata);

    return _write('create', (db) {
      if (_exists(db, SkillSql.idExists, cleanId)) {
        throw SkillDuplicateIdException(cleanId);
      }
      final dupId = _findDuplicateName(db, cleanName, cleanId);
      if (dupId != null) {
        if (onDuplicate == DuplicatePolicy.returnExisting) {
          return _readRequired(db, dupId);
        }
        throw SkillDuplicateNameException(dupId);
      }
      final now = formatBrainTimestamp(_clock());
      try {
        db.execute(SkillSql.insert, [
          cleanId,
          cleanName,
          cleanDesc,
          cleanContent,
          cleanType,
          source.dbValue,
          status.dbValue,
          now,
          now,
          metaJson,
        ]);
      } on SqliteException catch (e) {
        // Backstops for the pre-checks: PRIMARYKEY (1555/2067) and the unique
        // name index (2067 UNIQUE).
        if (e.extendedResultCode == 1555 || e.extendedResultCode == 2067) {
          if (_exists(db, SkillSql.idExists, cleanId)) {
            throw SkillDuplicateIdException(cleanId);
          }
          final again = _findDuplicateName(db, cleanName, cleanId);
          if (again != null) throw SkillDuplicateNameException(again);
        }
        rethrow;
      }
      return _readRequired(db, cleanId);
    });
  }

  // ======================================================================
  // Read
  // ======================================================================

  /// The skill with [id], or null if there is none.
  BrainSkill? getById(String id) {
    final cleanId = _validateId(id);
    return _read('read', (db) {
      final rows = db.select(SkillSql.selectById, [cleanId]);
      return rows.isEmpty ? null : _fromRow(rows.first);
    });
  }

  /// Like [getById] but throws [SkillNotFoundException] when missing.
  BrainSkill getRequired(String id) =>
      getById(id) ?? (throw SkillNotFoundException(id.trim()));

  /// Lists skills (default: newest update first, 50 per page). [type] and
  /// [status] filter exactly; [search] keeps skills where EVERY
  /// whitespace-separated term appears in the name, description or content.
  List<BrainSkill> list({
    String? type,
    SkillStatus? status,
    String? search,
    BrainDisabledFilter disabled = BrainDisabledFilter.any,
    SkillSort sort = SkillSort.updatedDesc,
    int limit = defaultLimit,
    int offset = 0,
  }) {
    if (limit < 1 || limit > maxLimit) {
      throw SkillValidationException('limit', 'must be between 1 and $maxLimit');
    }
    if (offset < 0) {
      throw SkillValidationException('offset', 'must be >= 0');
    }
    final f = _buildFilter(type, status, search, disabled);
    final sql = '${SkillSql.listPrefix}${f.where} ${_orderBy(sort)} '
        '${SkillSql.limitOffset}';
    return _read('list', (db) {
      final rows = db.select(sql, [...f.args, limit, offset]);
      return rows.map(_fromRow).toList(growable: false);
    });
  }

  /// Number of skills matching the same filters as [list] (for paging).
  int count({
    String? type,
    SkillStatus? status,
    String? search,
    BrainDisabledFilter disabled = BrainDisabledFilter.any,
  }) {
    final f = _buildFilter(type, status, search, disabled);
    final sql = '${SkillSql.countPrefix}${f.where}';
    return _read('count', (db) => db.select(sql, f.args).first['c'] as int);
  }

  /// Basic text search; [query] must contain at least one term.
  List<BrainSkill> search(
    String query, {
    String? type,
    SkillStatus? status,
    BrainDisabledFilter disabled = BrainDisabledFilter.any,
    SkillSort sort = SkillSort.updatedDesc,
    int limit = defaultLimit,
    int offset = 0,
  }) {
    if (query.trim().isEmpty) {
      throw SkillValidationException('query', 'must not be empty');
    }
    return list(
      type: type,
      status: status,
      search: query,
      disabled: disabled,
      sort: sort,
      limit: limit,
      offset: offset,
    );
  }

  /// تعطيل مهارة (B120): تبقى كاملة في القاعدة وتُستبعد من الاسترجاع. لا يتغير
  /// `status` ولا الحذف النهائي. إن كانت معطلة أصلاً لا يُكتب شيء.
  BrainSkill disable(String id) {
    final current = getRequired(id);
    if (current.isDisabled) return current;
    return update(id,
        metadata: metadataWithDisabled(current.metadata, _clock()),
        expectedUpdatedAt: current.updatedAt);
  }

  /// إعادة تفعيل مهارة معطلة (يُزال الوسم فقط). إن كانت نشطة أصلاً لا يُكتب شيء.
  BrainSkill enable(String id) {
    final current = getRequired(id);
    if (!current.isDisabled) return current;
    return update(id,
        metadata: metadataWithoutDisabled(current.metadata),
        expectedUpdatedAt: current.updatedAt);
  }

  /// Ids of the knowledge items linked to [skillId] (read only; use
  /// [linkKnowledge] / [unlinkKnowledge] to change links).
  List<String> linkedKnowledgeIds(String skillId) =>
      _linkedIds('linkedKnowledgeIds', skillId, SkillSql.linkedKnowledgeIds,
          'knowledge_id');

  /// Ids of the experiences linked to [skillId] (read only).
  List<String> linkedExperienceIds(String skillId) =>
      _linkedIds('linkedExperienceIds', skillId, SkillSql.linkedExperienceIds,
          'experience_id');

  List<String> _linkedIds(String op, String skillId, String sql, String col) {
    final s = _validateId(skillId);
    return _read(op, (db) {
      if (!_exists(db, SkillSql.idExists, s)) throw SkillNotFoundException(s);
      return db
          .select(sql, [s])
          .map((r) => r[col] as String)
          .toList(growable: false);
    });
  }

  // ======================================================================
  // Update
  // ======================================================================

  /// Partial update: only the fields you pass change. `source` and id are
  /// immutable. [description] / [content] may be set to '' to clear them.
  /// [metadata] REPLACES the stored metadata. With [expectedUpdatedAt] the
  /// update is refused with [SkillConflictException] if the row changed
  /// meanwhile. If nothing actually changes, nothing is written.
  BrainSkill update(
    String id, {
    String? name,
    String? description,
    String? content,
    String? type,
    SkillStatus? status,
    Map<String, dynamic>? metadata,
    DateTime? expectedUpdatedAt,
  }) {
    final cleanId = _validateId(id);
    final cleanName = name == null ? null : _validateName(name);
    final cleanDesc = description == null ? null : _validateDescription(description);
    final cleanContent = content == null ? null : _validateContent(content);
    final cleanType = type == null ? null : _validateType(type);
    final metaJson = metadata == null ? null : _encodeMetadata(metadata);
    if (cleanName == null &&
        cleanDesc == null &&
        cleanContent == null &&
        cleanType == null &&
        status == null &&
        metaJson == null) {
      throw SkillValidationException('update', 'no field to change');
    }
    return _write('update', (db) {
      final current = _readRequired(db, cleanId);
      if (expectedUpdatedAt != null) {
        final exp = formatBrainTimestamp(expectedUpdatedAt);
        final act = formatBrainTimestamp(current.updatedAt);
        if (exp != act) throw SkillConflictException(cleanId, exp, act);
      }
      final sets = <String>[];
      final args = <Object?>[];

      if (cleanName != null && cleanName != current.name) {
        final dup = _findDuplicateName(db, cleanName, cleanId);
        if (dup != null) throw SkillDuplicateNameException(dup);
        sets.add(SkillSql.setName);
        args.add(cleanName);
      }
      if (cleanDesc != null && cleanDesc != current.description) {
        sets.add(SkillSql.setDescription);
        args.add(cleanDesc);
      }
      if (cleanContent != null && cleanContent != current.content) {
        sets.add(SkillSql.setContent);
        args.add(cleanContent);
      }
      if (cleanType != null && cleanType != current.type) {
        sets.add(SkillSql.setType);
        args.add(cleanType);
      }
      if (status != null && status != current.status) {
        sets.add(SkillSql.setStatus);
        args.add(status.dbValue);
      }
      if (metaJson != null && metaJson != jsonEncode(current.metadata)) {
        sets.add(SkillSql.setMetadata);
        args.add(metaJson);
      }
      if (sets.isEmpty) return current;

      sets.add(SkillSql.setUpdatedAt);
      args.add(_nextUpdatedAt(current.updatedAt));
      args.add(cleanId);
      db.execute('UPDATE skills SET ${sets.join(', ')} WHERE id = ?', args);
      _expectOneChange(db, 'update', cleanId);
      return _readRequired(db, cleanId);
    });
  }

  /// Convenience: changes only the status (archive / reactivate).
  BrainSkill setStatus(String id, SkillStatus status,
          {DateTime? expectedUpdatedAt}) =>
      update(id, status: status, expectedUpdatedAt: expectedUpdatedAt);

  // ======================================================================
  // Relationships (PART 2D-A): skill_knowledge / skill_experiences
  // ======================================================================
  //
  // Rules shared by every operation below:
  //  * ids are validated first (empty / malformed -> SkillValidationException);
  //  * BOTH records must exist: a missing skill -> SkillNotFoundException, a
  //    missing knowledge item / experience -> SkillLinkTargetNotFoundException
  //    (checked inside the transaction, so a clear error replaces a raw
  //    foreign-key failure; the FK constraints remain the safety net);
  //  * linking is idempotent: true = link created, false = already linked
  //    (nothing written); unlinking returns true = removed, false = no link;
  //  * ONLY the link row is ever inserted or deleted - skills, knowledge and
  //    experiences (and their `updated_at`) are never touched;
  //  * archived skills may be linked and unlinked (archiving is soft).

  /// Links [skillId] to the existing knowledge item [knowledgeId].
  bool linkKnowledge(String skillId, String knowledgeId) => _setLink(
        'linkKnowledge',
        skillId,
        knowledgeId,
        targetField: 'knowledgeId',
        kind: 'knowledge',
        targetExistsSql: SkillSql.knowledgeExists,
        linkExistsSql: SkillSql.knowledgeLinkExists,
        insertSql: SkillSql.insertKnowledgeLink,
      );

  /// Removes the link between [skillId] and [knowledgeId] only.
  bool unlinkKnowledge(String skillId, String knowledgeId) => _removeLink(
        'unlinkKnowledge',
        skillId,
        knowledgeId,
        targetField: 'knowledgeId',
        kind: 'knowledge',
        targetExistsSql: SkillSql.knowledgeExists,
        deleteSql: SkillSql.deleteKnowledgeLink,
      );

  /// Links [skillId] to the existing experience [experienceId].
  bool linkExperience(String skillId, String experienceId) => _setLink(
        'linkExperience',
        skillId,
        experienceId,
        targetField: 'experienceId',
        kind: 'experience',
        targetExistsSql: SkillSql.experienceExists,
        linkExistsSql: SkillSql.experienceLinkExists,
        insertSql: SkillSql.insertExperienceLink,
      );

  /// Removes the link between [skillId] and [experienceId] only.
  bool unlinkExperience(String skillId, String experienceId) => _removeLink(
        'unlinkExperience',
        skillId,
        experienceId,
        targetField: 'experienceId',
        kind: 'experience',
        targetExistsSql: SkillSql.experienceExists,
        deleteSql: SkillSql.deleteExperienceLink,
      );

  /// Skills linked to the knowledge item [knowledgeId] (oldest link first).
  /// Throws [SkillLinkTargetNotFoundException] if the item does not exist.
  List<BrainSkill> skillsForKnowledge(String knowledgeId) => _skillsFor(
        'skillsForKnowledge',
        knowledgeId,
        field: 'knowledgeId',
        kind: 'knowledge',
        targetExistsSql: SkillSql.knowledgeExists,
        listSql: SkillSql.skillsForKnowledge,
      );

  /// Skills linked to the experience [experienceId] (oldest link first).
  /// Throws [SkillLinkTargetNotFoundException] if the experience is missing.
  List<BrainSkill> skillsForExperience(String experienceId) => _skillsFor(
        'skillsForExperience',
        experienceId,
        field: 'experienceId',
        kind: 'experience',
        targetExistsSql: SkillSql.experienceExists,
        listSql: SkillSql.skillsForExperience,
      );

  bool _setLink(
    String op,
    String skillId,
    String targetId, {
    required String targetField,
    required String kind,
    required String targetExistsSql,
    required String linkExistsSql,
    required String insertSql,
  }) {
    final s = _validateId(skillId, field: 'skillId');
    final t = _validateId(targetId, field: targetField);
    return _write(op, (db) {
      if (!_exists(db, SkillSql.idExists, s)) throw SkillNotFoundException(s);
      if (!_exists(db, targetExistsSql, t)) {
        throw SkillLinkTargetNotFoundException(kind, t);
      }
      if (db.select(linkExistsSql, [s, t]).isNotEmpty) return false;
      db.execute(insertSql, [s, t, formatBrainTimestamp(_clock())]);
      _expectOneChange(db, op, s);
      return true;
    });
  }

  bool _removeLink(
    String op,
    String skillId,
    String targetId, {
    required String targetField,
    required String kind,
    required String targetExistsSql,
    required String deleteSql,
  }) {
    final s = _validateId(skillId, field: 'skillId');
    final t = _validateId(targetId, field: targetField);
    return _write(op, (db) {
      if (!_exists(db, SkillSql.idExists, s)) throw SkillNotFoundException(s);
      if (!_exists(db, targetExistsSql, t)) {
        throw SkillLinkTargetNotFoundException(kind, t);
      }
      db.execute(deleteSql, [s, t]);
      final n = db.select(SkillSql.changes).first['c'] as int;
      if (n > 1) {
        throw SkillStorageException(
            op, 'expected at most 1 link removed, got $n');
      }
      return n == 1;
    });
  }

  List<BrainSkill> _skillsFor(
    String op,
    String targetId, {
    required String field,
    required String kind,
    required String targetExistsSql,
    required String listSql,
  }) {
    final t = _validateId(targetId, field: field);
    return _read(op, (db) {
      if (!_exists(db, targetExistsSql, t)) {
        throw SkillLinkTargetNotFoundException(kind, t);
      }
      return db.select(listSql, [t]).map(_fromRow).toList(growable: false);
    });
  }

  // ======================================================================
  // Controlled deletion
  // ======================================================================

  /// Permanently deletes a skill. Refused (nothing is deleted) unless:
  ///  * [confirm] is true,
  ///  * the skill is `archived` (an `active` skill must be archived first),
  ///  * it has no knowledge / experience links — or [detachLinks] is true, in
  ///    which case ONLY the link rows are removed (never knowledge or
  ///    experiences themselves).
  /// Returns the number of link rows that were removed.
  int delete(String id, {required bool confirm, bool detachLinks = false}) {
    final cleanId = _validateId(id);
    if (!confirm) {
      throw SkillDeletionRefusedException(cleanId, 'confirm: true is required');
    }
    return _write('delete', (db) {
      final current = _readRequired(db, cleanId);
      if (current.status == SkillStatus.active) {
        throw SkillDeletionRefusedException(
            cleanId, 'skill is active; archive it first');
      }
      final kn = db.select(SkillSql.countKnowledgeLinks, [cleanId]).first['c'] as int;
      final ex = db.select(SkillSql.countExperienceLinks, [cleanId]).first['c'] as int;
      final links = kn + ex;
      if (links > 0 && !detachLinks) {
        throw SkillDeletionRefusedException(
            cleanId,
            'still linked to $kn knowledge item(s) and $ex experience(s); '
            'pass detachLinks: true to remove the links');
      }
      if (links > 0) {
        db.execute(SkillSql.deleteKnowledgeLinks, [cleanId]);
        db.execute(SkillSql.deleteExperienceLinks, [cleanId]);
      }
      db.execute(SkillSql.deleteById, [cleanId]);
      _expectOneChange(db, 'delete', cleanId);
      if (_exists(db, SkillSql.idExists, cleanId)) {
        throw SkillStorageException('delete', 'row still present after DELETE');
      }
      return links;
    });
  }

  // ======================================================================
  // Validation
  // ======================================================================

  String _validateName(String name) {
    final n = name.trim();
    if (n.isEmpty) throw SkillValidationException('name', 'is required');
    if (n.runes.length > maxNameChars) {
      throw SkillValidationException(
          'name', 'is ${n.runes.length} characters; maximum is $maxNameChars');
    }
    if (_anyControl.hasMatch(n)) {
      throw SkillValidationException(
          'name', 'must be one line without control characters');
    }
    return n;
  }

  /// Optional: '' is valid.
  String _validateDescription(String description) {
    final d = description.trim();
    if (d.runes.length > maxDescriptionChars) {
      throw SkillValidationException('description',
          'is ${d.runes.length} characters; maximum is $maxDescriptionChars');
    }
    if (_badControl.hasMatch(d)) {
      throw SkillValidationException(
          'description', 'contains control characters');
    }
    return d;
  }

  /// Optional: '' is valid.
  String _validateContent(String content) {
    final c = content.trim();
    if (c.runes.length > maxContentChars) {
      throw SkillValidationException('content',
          'is ${c.runes.length} characters; maximum is $maxContentChars');
    }
    if (_badControl.hasMatch(c)) {
      throw SkillValidationException('content', 'contains control characters');
    }
    return c;
  }

  String _validateType(String type) {
    final t = type.trim().toLowerCase();
    if (t.isEmpty) throw SkillValidationException('type', 'is required');
    if (t.length > maxTypeChars) {
      throw SkillValidationException(
          'type', 'maximum is $maxTypeChars characters');
    }
    if (!_typePattern.hasMatch(t)) {
      throw SkillValidationException(
          'type', 'use letters, digits, "_", "-", "." or ":" (no spaces)');
    }
    return t;
  }

  String _validateId(String id, {String field = 'id'}) {
    final v = id.trim();
    if (v.isEmpty) throw SkillValidationException(field, 'is required');
    if (v.length > maxIdChars) {
      throw SkillValidationException(field, 'maximum is $maxIdChars characters');
    }
    if (!_idPattern.hasMatch(v)) {
      throw SkillValidationException(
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
      throw SkillValidationException(
          'metadata', 'is not JSON-encodable: ${e.cause}');
    }
    if (utf8.encode(json).length > maxMetadataBytes) {
      throw SkillValidationException(
          'metadata', 'larger than $maxMetadataBytes bytes');
    }
    return json;
  }

  // ======================================================================
  // Internals
  // ======================================================================

  ({String where, List<Object?> args}) _buildFilter(String? type,
      SkillStatus? status, String? search, BrainDisabledFilter disabled) {
    final clauses = <String>[];
    final args = <Object?>[];
    if (type != null) {
      clauses.add(SkillSql.whereType);
      args.add(_validateType(type));
    }
    if (status != null) {
      clauses.add(SkillSql.whereStatus);
      args.add(status.dbValue);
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
          throw SkillValidationException(
              'search', 'maximum is $maxSearchChars characters');
        }
        final terms = q.split(RegExp(r'\s+'));
        if (terms.length > maxSearchTerms) {
          throw SkillValidationException(
              'search', 'maximum is $maxSearchTerms terms');
        }
        for (final t in terms) {
          clauses.add(SkillSql.whereTermLike);
          final pattern = '%${escapeLike(t)}%';
          args
            ..add(pattern) // name
            ..add(pattern) // description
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

  String _orderBy(SkillSort sort) {
    switch (sort) {
      case SkillSort.updatedDesc:
        return SkillSql.orderUpdatedDesc;
      case SkillSort.updatedAsc:
        return SkillSql.orderUpdatedAsc;
      case SkillSort.createdDesc:
        return SkillSql.orderCreatedDesc;
      case SkillSort.createdAsc:
        return SkillSql.orderCreatedAsc;
      case SkillSort.nameAsc:
        return SkillSql.orderNameAsc;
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

  String? _findDuplicateName(Database db, String name, String selfId) {
    final rows = db.select(SkillSql.findDuplicateName, [name, selfId]);
    return rows.isEmpty ? null : rows.first['id'] as String;
  }

  BrainSkill _readRequired(Database db, String id) {
    final rows = db.select(SkillSql.selectById, [id]);
    if (rows.isEmpty) throw SkillNotFoundException(id);
    return _fromRow(rows.first);
  }

  void _expectOneChange(Database db, String op, String id) {
    final n = db.select(SkillSql.changes).first['c'] as int;
    if (n != 1) {
      throw SkillStorageException(
          op, 'expected 1 row changed for "$id", got $n');
    }
  }

  BrainSkill _fromRow(Row row) {
    final id = row['id'] as String;
    final source = SkillSource.fromDb(row['source'] as String);
    final status = SkillStatus.fromDb(row['status'] as String);
    if (source == null) {
      throw SkillDataException(id, 'unknown source "${row['source']}"');
    }
    if (status == null) {
      throw SkillDataException(id, 'unknown status "${row['status']}"');
    }
    final DateTime created;
    final DateTime updated;
    try {
      created = parseBrainTimestamp(row['created_at'] as String);
      updated = parseBrainTimestamp(row['updated_at'] as String);
    } on FormatException catch (e) {
      throw SkillDataException(id, 'bad date (${e.source})');
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(row['metadata'] as String);
    } on FormatException catch (e) {
      throw SkillDataException(id, 'metadata is not JSON (${e.message})');
    }
    if (decoded is! Map<String, dynamic>) {
      throw SkillDataException(id, 'metadata is not a JSON object');
    }
    return BrainSkill(
      id: id,
      name: row['name'] as String,
      description: row['description'] as String,
      content: row['content'] as String,
      type: row['type'] as String,
      source: source,
      status: status,
      createdAt: created,
      updatedAt: updated,
      metadata: decoded,
    );
  }

  T _read<T>(String op, T Function(Database db) body) {
    try {
      return body(_brain.raw);
    } on BrainStorageException {
      rethrow;
    } catch (e) {
      throw SkillStorageException(op, e);
    }
  }

  T _write<T>(String op, T Function(Database db) body) {
    final db = _brain.raw; // throws BrainClosedException if closed
    try {
      db.execute('BEGIN IMMEDIATE');
    } catch (e) {
      throw SkillStorageException(op, e);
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
      throw SkillStorageException(op, e);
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
