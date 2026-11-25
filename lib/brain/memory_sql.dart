/// Every SQL statement used by `MemoryRepository` (Part 2C1-A).
///
/// Kept as plain raw-string constants so that `tools/check_memories_repository.py`
/// can extract them and run them against real SQLite. Dynamic parts (the WHERE
/// list, the SET list, ORDER BY) are assembled in `memory_repository.dart` ONLY
/// from the fixed fragments below plus `?` placeholders — user input never
/// becomes SQL text.
class MemorySql {
  const MemorySql._();

  static const String columns = r'''id, project_id, content, type, source, status, created_at, updated_at, metadata''';

  static const String insert = r'''INSERT INTO memories (id, project_id, content, type, source, status, created_at, updated_at, metadata) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)''';

  static const String selectById = r'''SELECT id, project_id, content, type, source, status, created_at, updated_at, metadata FROM memories WHERE id = ?''';

  static const String idExists = r'''SELECT 1 FROM memories WHERE id = ?''';

  static const String projectExists = r'''SELECT 1 FROM projects WHERE id = ?''';

  /// Same content (trimmed, ASCII case-insensitive), same project (NULL-safe),
  /// any status, excluding the row itself.
  static const String findDuplicate = r'''SELECT id FROM memories WHERE lower(trim(content)) = lower(trim(?)) AND project_id IS ? AND id <> ? ORDER BY created_at, id LIMIT 1''';

  static const String countLinks = r'''SELECT COUNT(*) AS c FROM knowledge_memories WHERE memory_id = ?''';

  static const String deleteById = r'''DELETE FROM memories WHERE id = ?''';

  static const String changes = r'''SELECT changes() AS c''';

  // ---- list / count / search fragments --------------------------------

  static const String listPrefix = r'''SELECT id, project_id, content, type, source, status, created_at, updated_at, metadata FROM memories''';

  static const String countPrefix = r'''SELECT COUNT(*) AS c FROM memories''';

  static const String whereType = r'''type = ?''';
  static const String whereStatus = r'''status = ?''';
  static const String whereProject = r'''project_id = ?''';

  /// One per search term; the term is bound with %, _ and \ escaped.
  static const String whereContentLike = r'''content LIKE ? ESCAPE '\' ''';

  static const String limitOffset = r'''LIMIT ? OFFSET ?''';

  // ---- update fragments ------------------------------------------------

  static const String setContent = r'''content = ?''';
  static const String setType = r'''type = ?''';
  static const String setStatus = r'''status = ?''';
  static const String setProject = r'''project_id = ?''';
  static const String setMetadata = r'''metadata = ?''';
  static const String setUpdatedAt = r'''updated_at = ?''';

  // ---- ORDER BY whitelist (the id tie-break makes paging deterministic) --

  static const String orderUpdatedDesc = r'''ORDER BY updated_at DESC, id ASC''';
  static const String orderUpdatedAsc = r'''ORDER BY updated_at ASC, id ASC''';
  static const String orderCreatedDesc = r'''ORDER BY created_at DESC, id ASC''';
  static const String orderCreatedAsc = r'''ORDER BY created_at ASC, id ASC''';
}
