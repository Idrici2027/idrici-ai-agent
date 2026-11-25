/// Every SQL statement used by `ExperienceRepository` (Part 2C2-A).
///
/// Kept as plain raw-string constants so that `tools/check_experiences_repository.py`
/// can extract them and run them against real SQLite. Dynamic parts (the WHERE
/// list, the SET list, ORDER BY) are assembled in `experience_repository.dart`
/// ONLY from the fixed fragments below plus `?` placeholders — user input never
/// becomes SQL text.
class ExperienceSql {
  const ExperienceSql._();

  static const String columns = r'''id, project_id, task_id, title, content, outcome, type, source, status, created_at, updated_at, metadata''';

  static const String insert = r'''INSERT INTO experiences (id, project_id, task_id, title, content, outcome, type, source, status, created_at, updated_at, metadata) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)''';

  static const String selectById = r'''SELECT id, project_id, task_id, title, content, outcome, type, source, status, created_at, updated_at, metadata FROM experiences WHERE id = ?''';

  static const String idExists = r'''SELECT 1 FROM experiences WHERE id = ?''';

  static const String projectExists = r'''SELECT 1 FROM projects WHERE id = ?''';

  /// The project a task belongs to (NULL when it has none); no row = no task.
  static const String taskProject = r'''SELECT project_id FROM tasks WHERE id = ?''';

  /// Same title, content, project and task (trimmed, ASCII case-insensitive
  /// for title/content; NULL-safe for project/task), any status, excluding the
  /// row itself.
  static const String findDuplicate = r'''SELECT id FROM experiences WHERE lower(trim(title)) = lower(trim(?)) AND lower(trim(content)) = lower(trim(?)) AND project_id IS ? AND task_id IS ? AND id <> ? ORDER BY created_at, id LIMIT 1''';

  static const String deleteById = r'''DELETE FROM experiences WHERE id = ?''';

  static const String changes = r'''SELECT changes() AS c''';

  // ---- relationships (read only: Skills are not implemented yet) --------

  static const String linkedSkillIds = r'''SELECT skill_id FROM skill_experiences WHERE experience_id = ? ORDER BY created_at, skill_id''';

  static const String countSkillLinks = r'''SELECT COUNT(*) AS c FROM skill_experiences WHERE experience_id = ?''';

  // ---- list / count / search fragments --------------------------------

  static const String listPrefix = r'''SELECT id, project_id, task_id, title, content, outcome, type, source, status, created_at, updated_at, metadata FROM experiences''';

  static const String countPrefix = r'''SELECT COUNT(*) AS c FROM experiences''';

  static const String whereType = r'''type = ?''';
  static const String whereStatus = r'''status = ?''';
  static const String whereProject = r'''project_id = ?''';
  static const String whereTask = r'''task_id = ?''';

  /// One per search term; the term is bound THREE times (title, content,
  /// outcome) with %, _ and \ escaped. A term matches if it appears in any of
  /// the three.
  static const String whereTermLike = r'''(title LIKE ? ESCAPE '\' OR content LIKE ? ESCAPE '\' OR outcome LIKE ? ESCAPE '\')''';

  static const String limitOffset = r'''LIMIT ? OFFSET ?''';

  // ---- update fragments ------------------------------------------------

  static const String setTitle = r'''title = ?''';
  static const String setContent = r'''content = ?''';
  static const String setOutcome = r'''outcome = ?''';
  static const String setType = r'''type = ?''';
  static const String setStatus = r'''status = ?''';
  static const String setProject = r'''project_id = ?''';
  static const String setTask = r'''task_id = ?''';
  static const String setMetadata = r'''metadata = ?''';
  static const String setUpdatedAt = r'''updated_at = ?''';

  // ---- ORDER BY whitelist (the id tie-break makes paging deterministic) --

  static const String orderUpdatedDesc = r'''ORDER BY updated_at DESC, id ASC''';
  static const String orderUpdatedAsc = r'''ORDER BY updated_at ASC, id ASC''';
  static const String orderCreatedDesc = r'''ORDER BY created_at DESC, id ASC''';
  static const String orderCreatedAsc = r'''ORDER BY created_at ASC, id ASC''';
  static const String orderTitleAsc = r'''ORDER BY lower(title) ASC, id ASC''';
}
