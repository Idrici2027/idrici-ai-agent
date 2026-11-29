/// Every SQL statement used by `SkillRepository` (Part 2C2-B1).
///
/// Plain raw-string constants so `tools/check_skills_repository.py` can extract
/// them and run them against real SQLite. Dynamic parts (WHERE list, SET list,
/// ORDER BY) are assembled in `skill_repository.dart` ONLY from the fixed
/// fragments below plus `?` placeholders — user input never becomes SQL text.
class SkillSql {
  const SkillSql._();

  static const String columns = r'''id, name, description, content, type, source, status, created_at, updated_at, metadata''';

  static const String insert = r'''INSERT INTO skills (id, name, description, content, type, source, status, created_at, updated_at, metadata) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)''';

  static const String selectById = r'''SELECT id, name, description, content, type, source, status, created_at, updated_at, metadata FROM skills WHERE id = ?''';

  static const String idExists = r'''SELECT 1 FROM skills WHERE id = ?''';

  /// Same name (trimmed, ASCII case-insensitive: matches idx_skills_name),
  /// excluding the row itself.
  static const String findDuplicateName = r'''SELECT id FROM skills WHERE lower(trim(name)) = lower(trim(?)) AND id <> ? ORDER BY created_at, id LIMIT 1''';

  static const String deleteById = r'''DELETE FROM skills WHERE id = ?''';

  static const String changes = r'''SELECT changes() AS c''';

  // ---- relationships (read only in B1; link management is PART 2C2-B2) ----

  static const String linkedKnowledgeIds = r'''SELECT knowledge_id FROM skill_knowledge WHERE skill_id = ? ORDER BY created_at, knowledge_id''';

  static const String linkedExperienceIds = r'''SELECT experience_id FROM skill_experiences WHERE skill_id = ? ORDER BY created_at, experience_id''';

  static const String countKnowledgeLinks = r'''SELECT COUNT(*) AS c FROM skill_knowledge WHERE skill_id = ?''';

  static const String countExperienceLinks = r'''SELECT COUNT(*) AS c FROM skill_experiences WHERE skill_id = ?''';

  static const String deleteKnowledgeLinks = r'''DELETE FROM skill_knowledge WHERE skill_id = ?''';

  static const String deleteExperienceLinks = r'''DELETE FROM skill_experiences WHERE skill_id = ?''';

  // ---- list / count / search fragments --------------------------------

  static const String listPrefix = r'''SELECT id, name, description, content, type, source, status, created_at, updated_at, metadata FROM skills''';

  static const String countPrefix = r'''SELECT COUNT(*) AS c FROM skills''';

  static const String whereType = r'''type = ?''';
  static const String whereStatus = r'''status = ?''';

  /// One per search term; the term is bound THREE times (name, description,
  /// content) with %, _ and \ escaped.
  static const String whereTermLike = r'''(name LIKE ? ESCAPE '\' OR description LIKE ? ESCAPE '\' OR content LIKE ? ESCAPE '\')''';

  static const String limitOffset = r'''LIMIT ? OFFSET ?''';

  // ---- update fragments ------------------------------------------------

  static const String setName = r'''name = ?''';
  static const String setDescription = r'''description = ?''';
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
  static const String orderNameAsc = r'''ORDER BY lower(name) ASC, id ASC''';

  // ---- relationship write operations (PART 2D-A) -----------------------
  // Existence checks reuse `idExists` (skills). Targets are checked here.

  static const String knowledgeExists = r'''SELECT 1 FROM knowledge WHERE id = ?''';

  static const String experienceExists = r'''SELECT 1 FROM experiences WHERE id = ?''';

  static const String knowledgeLinkExists = r'''SELECT 1 FROM skill_knowledge WHERE skill_id = ? AND knowledge_id = ?''';

  static const String experienceLinkExists = r'''SELECT 1 FROM skill_experiences WHERE skill_id = ? AND experience_id = ?''';

  static const String insertKnowledgeLink = r'''INSERT INTO skill_knowledge (skill_id, knowledge_id, created_at) VALUES (?, ?, ?)''';

  static const String insertExperienceLink = r'''INSERT INTO skill_experiences (skill_id, experience_id, created_at) VALUES (?, ?, ?)''';

  static const String deleteKnowledgeLink = r'''DELETE FROM skill_knowledge WHERE skill_id = ? AND knowledge_id = ?''';

  static const String deleteExperienceLink = r'''DELETE FROM skill_experiences WHERE skill_id = ? AND experience_id = ?''';

  /// Skills linked to one knowledge item (oldest link first, id tie-break).
  static const String skillsForKnowledge = r'''SELECT s.id, s.name, s.description, s.content, s.type, s.source, s.status, s.created_at, s.updated_at, s.metadata FROM skills s JOIN skill_knowledge l ON l.skill_id = s.id WHERE l.knowledge_id = ? ORDER BY l.created_at, s.id''';

  /// Skills linked to one experience (oldest link first, id tie-break).
  static const String skillsForExperience = r'''SELECT s.id, s.name, s.description, s.content, s.type, s.source, s.status, s.created_at, s.updated_at, s.metadata FROM skills s JOIN skill_experiences l ON l.skill_id = s.id WHERE l.experience_id = ? ORDER BY l.created_at, s.id''';
}
