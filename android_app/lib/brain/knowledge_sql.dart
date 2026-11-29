/// Every SQL statement used by `KnowledgeRepository` (Part 2C1-B).
///
/// Kept as plain raw-string constants so that `tools/check_knowledge_repository.py`
/// can extract them and run them against real SQLite. Dynamic parts (the WHERE
/// list, the SET list, ORDER BY) are assembled in `knowledge_repository.dart`
/// ONLY from the fixed fragments below plus `?` placeholders — user input never
/// becomes SQL text.
class KnowledgeSql {
  const KnowledgeSql._();

  static const String columns = r'''id, title, content, type, source, status, created_at, updated_at, metadata''';

  static const String insert = r'''INSERT INTO knowledge (id, title, content, type, source, status, created_at, updated_at, metadata) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)''';

  static const String selectById = r'''SELECT id, title, content, type, source, status, created_at, updated_at, metadata FROM knowledge WHERE id = ?''';

  static const String idExists = r'''SELECT 1 FROM knowledge WHERE id = ?''';

  static const String memoryExists = r'''SELECT 1 FROM memories WHERE id = ?''';

  /// Same title AND same content (trimmed, ASCII case-insensitive), any
  /// status, excluding the row itself.
  static const String findDuplicate = r'''SELECT id FROM knowledge WHERE lower(trim(title)) = lower(trim(?)) AND lower(trim(content)) = lower(trim(?)) AND id <> ? ORDER BY created_at, id LIMIT 1''';

  static const String deleteById = r'''DELETE FROM knowledge WHERE id = ?''';

  static const String changes = r'''SELECT changes() AS c''';

  // ---- relationships ----------------------------------------------------

  static const String linkExists = r'''SELECT 1 FROM knowledge_memories WHERE knowledge_id = ? AND memory_id = ?''';

  static const String insertLink = r'''INSERT INTO knowledge_memories (knowledge_id, memory_id, created_at) VALUES (?, ?, ?)''';

  static const String deleteLink = r'''DELETE FROM knowledge_memories WHERE knowledge_id = ? AND memory_id = ?''';

  static const String linkedMemoryIds = r'''SELECT memory_id FROM knowledge_memories WHERE knowledge_id = ? ORDER BY created_at, memory_id''';

  static const String knowledgeIdsForMemory = r'''SELECT knowledge_id FROM knowledge_memories WHERE memory_id = ? ORDER BY created_at, knowledge_id''';

  static const String countMemoryLinks = r'''SELECT COUNT(*) AS c FROM knowledge_memories WHERE knowledge_id = ?''';

  static const String countSkillLinks = r'''SELECT COUNT(*) AS c FROM skill_knowledge WHERE knowledge_id = ?''';

  // ---- list / count / search fragments --------------------------------

  static const String listPrefix = r'''SELECT id, title, content, type, source, status, created_at, updated_at, metadata FROM knowledge''';

  static const String countPrefix = r'''SELECT COUNT(*) AS c FROM knowledge''';

  static const String whereType = r'''type = ?''';
  static const String whereStatus = r'''status = ?''';
  static const String whereLinkedMemory = r'''id IN (SELECT knowledge_id FROM knowledge_memories WHERE memory_id = ?)''';

  /// One per search term; the term is bound TWICE (title, content) with %, _
  /// and \ escaped. A term matches if it appears in the title OR the content.
  static const String whereTermLike = r'''(title LIKE ? ESCAPE '\' OR content LIKE ? ESCAPE '\')''';

  static const String limitOffset = r'''LIMIT ? OFFSET ?''';

  // ---- update fragments ------------------------------------------------

  static const String setTitle = r'''title = ?''';
  static const String setContent = r'''content = ?''';
  static const String setType = r'''type = ?''';
  static const String setStatus = r'''status = ?''';
  static const String setMetadata = r'''metadata = ?''';
  static const String setUpdatedAt = r'''updated_at = ?''';

  // ---- ORDER BY whitelist (the id tie-break makes paging deterministic) --

  static const String orderUpdatedDesc = r'''ORDER BY updated_at DESC, id ASC''';
  static const String orderUpdatedAsc = r'''ORDER BY updated_at ASC, id ASC''';
  static const String orderCreatedDesc = r'''ORDER BY created_at DESC, id ASC''';
  static const String orderCreatedAsc = r'''ORDER BY created_at ASC, id ASC''';
  static const String orderTitleAsc = r'''ORDER BY lower(title) ASC, id ASC''';
}
