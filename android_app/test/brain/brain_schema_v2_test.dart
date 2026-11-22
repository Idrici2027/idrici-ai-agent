import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_migrations.dart';
import 'package:idrici_ai/brain/brain_migrator.dart';
import 'package:sqlite3/sqlite3.dart';

// Part 2B schema tests. Written alongside tools/check_brain_schema.py, which
// replays the SAME SQL with real SQLite (executed). These Dart tests were NOT
// executed in the authoring environment (no Dart/Flutter SDK).

const entityTables = [
  'projects', 'tasks', 'memories', 'knowledge', 'experiences', 'skills',
];
const linkTables = [
  'knowledge_memories', 'skill_knowledge', 'skill_experiences',
];

Set<String> names(Database db, String type) => db
    .select("SELECT name FROM sqlite_master WHERE type='$type'")
    .map((r) => r['name'] as String)
    .toSet();

Set<String> columns(Database db, String table) => db
    .select('PRAGMA table_info($table)')
    .map((r) => r['name'] as String)
    .toSet();

int count(Database db, String table) =>
    db.select('SELECT COUNT(*) AS c FROM $table').first['c'] as int;

void main() {
  late BrainDatabase brain;
  late Database db;

  setUp(() {
    brain = BrainDatabase.openInMemory();
    db = brain.raw;
  });
  tearDown(() => brain.close());

  test('all entity and link tables exist', () {
    expect(names(db, 'table'),
        containsAll([...entityTables, ...linkTables]));
  });

  test('required columns', () {
    const common = {'id', 'created_at', 'updated_at', 'metadata'};
    expect(columns(db, 'memories'),
        containsAll({...common, 'content', 'type', 'source', 'status', 'project_id'}));
    expect(columns(db, 'knowledge'),
        containsAll({...common, 'title', 'content', 'type', 'source', 'status'}));
    expect(columns(db, 'experiences'),
        containsAll({...common, 'title', 'content', 'outcome', 'type', 'source',
          'status', 'project_id', 'task_id'}));
    expect(columns(db, 'skills'),
        containsAll({...common, 'name', 'description', 'content', 'type',
          'source', 'status'}));
    expect(columns(db, 'tasks'),
        containsAll({...common, 'title', 'status', 'project_id'}));
    expect(columns(db, 'projects'),
        containsAll({...common, 'name', 'description', 'status'}));
  });

  test('defaults: generated id, timestamps, empty metadata', () {
    db.execute("INSERT INTO memories (content) VALUES ('hello')");
    final r = db.select('SELECT * FROM memories').first;
    expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(r['id'] as String), isTrue);
    expect(r['status'], 'active');
    expect(r['source'], 'user');
    expect(r['metadata'], '{}');
    expect(RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$')
        .hasMatch(r['created_at'] as String), isTrue);
  });

  test('constraints reject invalid rows', () {
    void bad(String sql) =>
        expect(() => db.execute(sql), throwsA(isA<SqliteException>()), reason: sql);
    bad("INSERT INTO memories (content) VALUES ('   ')");
    bad("INSERT INTO memories (content, source) VALUES ('x', 'bogus')");
    bad("INSERT INTO memories (content, status) VALUES ('x', 'bogus')");
    bad("INSERT INTO memories (content, metadata) VALUES ('x', 'not json')");
    bad("INSERT INTO memories (content) VALUES (NULL)");
    bad("INSERT INTO knowledge (title, content) VALUES ('', 'x')");
    bad("INSERT INTO experiences (title, content, status) VALUES ('t', 'c', 'bogus')");
    bad("INSERT INTO skills (name) VALUES ('  ')");
    bad("INSERT INTO tasks (title, status) VALUES ('t', 'bogus')");
    bad("INSERT INTO projects (name, status) VALUES ('p', 'bogus')");
  });

  test('experience defaults to proposed, never verified', () {
    db.execute("INSERT INTO experiences (title, content) VALUES ('t', 'c')");
    expect(db.select('SELECT status FROM experiences').first['status'], 'proposed');
  });

  test('identifiers are unique', () {
    db.execute("INSERT INTO memories (id, content) VALUES ('a', 'x')");
    expect(() => db.execute("INSERT INTO memories (id, content) VALUES ('a', 'y')"),
        throwsA(isA<SqliteException>()));
    db.execute("INSERT INTO memories (content) VALUES ('p')");
    db.execute("INSERT INTO memories (content) VALUES ('p')");
    final ids = db.select('SELECT DISTINCT id FROM memories');
    expect(ids.length, 3);
  });

  test('skill names are unique case-insensitively', () {
    db.execute("INSERT INTO skills (name) VALUES ('Deploy')");
    expect(() => db.execute("INSERT INTO skills (name) VALUES (' deploy ')"),
        throwsA(isA<SqliteException>()));
  });

  test('foreign keys are enforced', () {
    expect(() => db.execute("INSERT INTO memories (content, project_id) VALUES ('x', 'nope')"),
        throwsA(isA<SqliteException>()));
    expect(() => db.execute("INSERT INTO tasks (title, project_id) VALUES ('x', 'nope')"),
        throwsA(isA<SqliteException>()));
    expect(() => db.execute("INSERT INTO experiences (title, content, task_id) VALUES ('t','c','nope')"),
        throwsA(isA<SqliteException>()));
    expect(() => db.execute("INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('k','m')"),
        throwsA(isA<SqliteException>()));
  });

  test('deleting a project keeps memories, tasks and experiences', () {
    db.execute("INSERT INTO projects (id, name) VALUES ('p', 'P')");
    db.execute("INSERT INTO tasks (id, title, project_id) VALUES ('t', 'T', 'p')");
    db.execute("INSERT INTO memories (id, content, project_id) VALUES ('m', 'x', 'p')");
    db.execute("INSERT INTO experiences (id, title, content, project_id, task_id) VALUES ('e','t','c','p','t')");
    db.execute("DELETE FROM projects WHERE id = 'p'");
    expect(db.select("SELECT project_id FROM memories WHERE id='m'").first['project_id'], isNull);
    expect(db.select("SELECT project_id FROM tasks WHERE id='t'").first['project_id'], isNull);
    expect(db.select("SELECT project_id, task_id FROM experiences WHERE id='e'").first['task_id'], 't');
  });

  test('link tables: no duplicates, cascade on delete', () {
    db.execute("INSERT INTO memories (id, content) VALUES ('m', 'x')");
    db.execute("INSERT INTO knowledge (id, title, content) VALUES ('k', 't', 'c')");
    db.execute("INSERT INTO experiences (id, title, content) VALUES ('e', 't', 'c')");
    db.execute("INSERT INTO skills (id, name) VALUES ('s', 'S')");
    db.execute("INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('k','m')");
    db.execute("INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES ('s','k')");
    db.execute("INSERT INTO skill_experiences (skill_id, experience_id) VALUES ('s','e')");
    expect(() => db.execute("INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('k','m')"),
        throwsA(isA<SqliteException>()));
    db.execute("DELETE FROM skills WHERE id = 's'");
    expect(count(db, 'skill_knowledge'), 0);
    expect(count(db, 'skill_experiences'), 0);
    expect(count(db, 'knowledge'), 1);
    db.execute("DELETE FROM memories WHERE id = 'm'");
    expect(count(db, 'knowledge_memories'), 0);
    expect(count(db, 'knowledge'), 1);
  });

  test('expected indexes exist', () {
    expect(names(db, 'index'), containsAll([
      'idx_projects_status', 'idx_tasks_project', 'idx_tasks_status',
      'idx_memories_project', 'idx_memories_status_updated',
      'idx_knowledge_status_updated', 'idx_knowledge_memories_memory',
      'idx_experiences_project', 'idx_experiences_task',
      'idx_experiences_status_updated', 'idx_skills_name',
      'idx_skill_knowledge_knowledge', 'idx_skill_experiences_experience',
    ]));
  });

  test('upgrade v1 -> v2 keeps existing data and brain_id', () {
    final raw = sqlite3.openInMemory();
    final v1only = BrainMigrator([brainMigrations.first]);
    expect(v1only.migrate(raw), 1);
    final id = raw.select("SELECT value FROM brain_meta WHERE key='brain_id'").first['value'];
    raw.execute("INSERT INTO brain_meta (key, value) VALUES ('custom', 'keep-me')");
    expect(BrainMigrator(brainMigrations).migrate(raw), 2);
    expect(raw.select("SELECT value FROM brain_meta WHERE key='brain_id'").first['value'], id);
    expect(raw.select("SELECT value FROM brain_meta WHERE key='custom'").first['value'], 'keep-me');
    expect(names(raw, 'table'), containsAll(entityTables));
    expect(raw.select('SELECT version FROM schema_migrations').map((r) => r['version']), [1, 2]);
    raw.dispose();
  });

  test('file db: v1 file is upgraded in place, backed up, not recreated', () {
    final tmp = Directory.systemTemp.createTempSync('idrici_brain_v2');
    final path = '${tmp.path}${Platform.pathSeparator}brain.db';
    try {
      final old = sqlite3.open(path);
      BrainMigrator([brainMigrations.first]).migrate(old);
      final id = old.select("SELECT value FROM brain_meta WHERE key='brain_id'").first['value'];
      old.dispose();
      final b = BrainDatabase.openFile(path);
      expect(b.schemaVersion, 2);
      expect(b.brainId, id);
      expect(File('$path.pre-v1.bak').existsSync(), isTrue);
      b.close();
      // Reopening must not migrate or recreate anything.
      final c = BrainDatabase.openFile(path);
      c.raw.execute("INSERT INTO memories (id, content) VALUES ('m1', 'persisted')");
      c.close();
      final d = BrainDatabase.openFile(path);
      expect(count(d.raw, 'memories'), 1);
      expect(d.brainId, id);
      d.close();
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });
}
