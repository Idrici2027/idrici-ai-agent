import 'brain_migration.dart';

/// Complete, ordered schema history of the Idrici Brain local database.
///
/// RULES
///  * Append only. Never edit or reorder a released migration.
///  * One SQL statement per string, written as a raw triple-quoted string
///    (tools/check_brain_schema.py extracts and runs them with real SQLite).
///  * Version = SQLite `PRAGMA user_version` (source of truth);
///    `schema_migrations` is an audit log.
///
/// v1 (Part 2A): bookkeeping only (migration log, brain metadata).
/// v2 (Part 2B): projects, tasks, memories, knowledge, experiences, skills and
/// their link tables. Conversations/messages are NOT part of v2.
final List<BrainMigration> brainMigrations = [
  const BrainMigration(
    version: 1,
    description: 'Initial schema: migration log and brain metadata',
    statements: [
      r'''CREATE TABLE schema_migrations (
  version     INTEGER PRIMARY KEY,
  description TEXT    NOT NULL,
  applied_at  TEXT    NOT NULL
)''',
      r'''CREATE TABLE brain_meta (
  key   TEXT PRIMARY KEY,
  value TEXT NOT NULL
) WITHOUT ROWID''',
      r'''INSERT INTO brain_meta (key, value)
VALUES ('brain_id', lower(hex(randomblob(16))))''',
      r'''INSERT INTO brain_meta (key, value)
VALUES ('created_at', strftime('%Y-%m-%dT%H:%M:%SZ', 'now'))''',
    ],
  ),
  const BrainMigration(
    version: 2,
    description: 'Core entities: projects, tasks, memories, knowledge, experiences, skills and their links',
    statements: [
      r'''CREATE TABLE projects (
  id          TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))) CHECK (length(id) > 0),
  name        TEXT NOT NULL CHECK (length(trim(name)) > 0),
  description TEXT NOT NULL DEFAULT '',
  status      TEXT NOT NULL DEFAULT 'active'
              CHECK (status IN ('active', 'paused', 'completed', 'archived')),
  created_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  updated_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  metadata    TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(metadata))
) WITHOUT ROWID''',
      r'''CREATE INDEX idx_projects_status ON projects (status)''',
      r'''CREATE TABLE tasks (
  id          TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))) CHECK (length(id) > 0),
  project_id  TEXT REFERENCES projects (id) ON DELETE SET NULL,
  title       TEXT NOT NULL CHECK (length(trim(title)) > 0),
  status      TEXT NOT NULL DEFAULT 'open'
              CHECK (status IN ('open', 'in_progress', 'done', 'cancelled')),
  created_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  updated_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  metadata    TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(metadata))
) WITHOUT ROWID''',
      r'''CREATE INDEX idx_tasks_project ON tasks (project_id)''',
      r'''CREATE INDEX idx_tasks_status ON tasks (status)''',
      r'''CREATE TABLE memories (
  id          TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))) CHECK (length(id) > 0),
  project_id  TEXT REFERENCES projects (id) ON DELETE SET NULL,
  content     TEXT NOT NULL CHECK (length(trim(content)) > 0),
  type        TEXT NOT NULL DEFAULT 'note' CHECK (length(type) BETWEEN 1 AND 40),
  source      TEXT NOT NULL DEFAULT 'user'
              CHECK (source IN ('user', 'extracted', 'import', 'system')),
  status      TEXT NOT NULL DEFAULT 'active'
              CHECK (status IN ('active', 'archived')),
  created_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  updated_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  metadata    TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(metadata))
) WITHOUT ROWID''',
      r'''CREATE INDEX idx_memories_project ON memories (project_id)''',
      r'''CREATE INDEX idx_memories_status_updated ON memories (status, updated_at)''',
      r'''CREATE TABLE knowledge (
  id          TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))) CHECK (length(id) > 0),
  title       TEXT NOT NULL CHECK (length(trim(title)) > 0),
  content     TEXT NOT NULL CHECK (length(trim(content)) > 0),
  type        TEXT NOT NULL DEFAULT 'note' CHECK (length(type) BETWEEN 1 AND 40),
  source      TEXT NOT NULL DEFAULT 'user'
              CHECK (source IN ('user', 'extracted', 'import', 'system')),
  status      TEXT NOT NULL DEFAULT 'active'
              CHECK (status IN ('active', 'archived')),
  created_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  updated_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  metadata    TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(metadata))
) WITHOUT ROWID''',
      r'''CREATE INDEX idx_knowledge_status_updated ON knowledge (status, updated_at)''',
      r'''CREATE TABLE knowledge_memories (
  knowledge_id TEXT NOT NULL REFERENCES knowledge (id) ON DELETE CASCADE,
  memory_id    TEXT NOT NULL REFERENCES memories (id) ON DELETE CASCADE,
  created_at   TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  PRIMARY KEY (knowledge_id, memory_id)
) WITHOUT ROWID''',
      r'''CREATE INDEX idx_knowledge_memories_memory ON knowledge_memories (memory_id)''',
      r'''CREATE TABLE experiences (
  id          TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))) CHECK (length(id) > 0),
  project_id  TEXT REFERENCES projects (id) ON DELETE SET NULL,
  task_id     TEXT REFERENCES tasks (id) ON DELETE SET NULL,
  title       TEXT NOT NULL CHECK (length(trim(title)) > 0),
  content     TEXT NOT NULL CHECK (length(trim(content)) > 0),
  outcome     TEXT NOT NULL DEFAULT '',
  type        TEXT NOT NULL DEFAULT 'lesson' CHECK (length(type) BETWEEN 1 AND 40),
  source      TEXT NOT NULL DEFAULT 'user'
              CHECK (source IN ('user', 'extracted', 'import', 'system')),
  status      TEXT NOT NULL DEFAULT 'proposed'
              CHECK (status IN ('proposed', 'verified', 'useful', 'failed')),
  created_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  updated_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  metadata    TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(metadata))
) WITHOUT ROWID''',
      r'''CREATE INDEX idx_experiences_project ON experiences (project_id)''',
      r'''CREATE INDEX idx_experiences_task ON experiences (task_id)''',
      r'''CREATE INDEX idx_experiences_status_updated ON experiences (status, updated_at)''',
      r'''CREATE TABLE skills (
  id          TEXT PRIMARY KEY DEFAULT (lower(hex(randomblob(16)))) CHECK (length(id) > 0),
  name        TEXT NOT NULL CHECK (length(trim(name)) > 0),
  description TEXT NOT NULL DEFAULT '',
  content     TEXT NOT NULL DEFAULT '',
  type        TEXT NOT NULL DEFAULT 'procedure' CHECK (length(type) BETWEEN 1 AND 40),
  source      TEXT NOT NULL DEFAULT 'user'
              CHECK (source IN ('user', 'extracted', 'import', 'system')),
  status      TEXT NOT NULL DEFAULT 'active'
              CHECK (status IN ('active', 'archived')),
  created_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  updated_at  TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  metadata    TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(metadata))
) WITHOUT ROWID''',
      r'''CREATE UNIQUE INDEX idx_skills_name ON skills (lower(trim(name)))''',
      r'''CREATE TABLE skill_knowledge (
  skill_id     TEXT NOT NULL REFERENCES skills (id) ON DELETE CASCADE,
  knowledge_id TEXT NOT NULL REFERENCES knowledge (id) ON DELETE CASCADE,
  created_at   TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  PRIMARY KEY (skill_id, knowledge_id)
) WITHOUT ROWID''',
      r'''CREATE INDEX idx_skill_knowledge_knowledge ON skill_knowledge (knowledge_id)''',
      r'''CREATE TABLE skill_experiences (
  skill_id      TEXT NOT NULL REFERENCES skills (id) ON DELETE CASCADE,
  experience_id TEXT NOT NULL REFERENCES experiences (id) ON DELETE CASCADE,
  created_at    TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
  PRIMARY KEY (skill_id, experience_id)
) WITHOUT ROWID''',
      r'''CREATE INDEX idx_skill_experiences_experience ON skill_experiences (experience_id)''',
    ],
  ),
];

/// Highest schema version this build of the app knows about.
int get brainSchemaVersion => brainMigrations.last.version;
