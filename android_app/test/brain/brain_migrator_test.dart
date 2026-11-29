import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_migration.dart';
import 'package:idrici_ai/brain/brain_migrations.dart';
import 'package:idrici_ai/brain/brain_migrator.dart';
import 'package:sqlite3/sqlite3.dart';

// NOTE: these tests use the host's SQLite library (package:sqlite3 on the
// Dart VM). They were written in Part 2A but NOT executed (no Dart/Flutter
// SDK in the authoring environment).

Set<String> tableNames(Database db) => db
    .select("SELECT name FROM sqlite_master WHERE type='table'")
    .map((r) => r['name'] as String)
    .toSet();

void main() {
  test('fresh database reaches the latest version (v2) with v1 tables', () {
    final b = BrainDatabase.openInMemory();
    expect(b.schemaVersion, brainSchemaVersion);
    expect(b.schemaVersion, 2);
    expect(tableNames(b.raw), containsAll(['schema_migrations', 'brain_meta']));
    b.close();
  });

  test('brain_id is 32 hex chars and created_at is set', () {
    final b = BrainDatabase.openInMemory();
    expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(b.brainId), isTrue);
    expect(b.createdAt, isNotEmpty);
    b.close();
  });

  test('migration log records v1 and v2', () {
    final b = BrainDatabase.openInMemory();
    final rows = b.raw.select('SELECT version FROM schema_migrations');
    expect(rows.map((r) => r['version']), [1, 2]);
    b.close();
  });

  test('migrating twice is a no-op', () {
    final db = sqlite3.openInMemory();
    final m = BrainMigrator(brainMigrations);
    expect(m.migrate(db), 2);
    final id = db.select("SELECT value FROM brain_meta WHERE key='brain_id'");
    expect(m.migrate(db), 2);
    final id2 = db.select("SELECT value FROM brain_meta WHERE key='brain_id'");
    expect(id2.first['value'], id.first['value']);
    expect(db.select('SELECT * FROM schema_migrations').length, 2);
    db.dispose();
  });

  test('a later migration is applied on top of v2', () {
    final db = sqlite3.openInMemory();
    BrainMigrator(brainMigrations).migrate(db);
    final v3 = [
      ...brainMigrations,
      const BrainMigration(
        version: 3,
        description: 'test',
        statements: ['CREATE TABLE t (id INTEGER PRIMARY KEY)'],
      ),
    ];
    expect(BrainMigrator(v3).migrate(db), 3);
    expect(tableNames(db), contains('t'));
    db.dispose();
  });

  test('failing migration rolls back and keeps the previous version', () {
    final db = sqlite3.openInMemory();
    BrainMigrator(brainMigrations).migrate(db);
    final bad = [
      ...brainMigrations,
      const BrainMigration(
        version: 3,
        description: 'bad',
        statements: [
          'CREATE TABLE half (id INTEGER)',
          'THIS IS NOT SQL',
        ],
      ),
    ];
    expect(
      () => BrainMigrator(bad).migrate(db),
      throwsA(isA<BrainMigrationException>()),
    );
    expect(db.userVersion, 2);
    expect(tableNames(db), isNot(contains('half')));
    db.dispose();
  });

  test('a database newer than the app is refused', () {
    final db = sqlite3.openInMemory();
    db.userVersion = 99;
    expect(
      () => BrainMigrator(brainMigrations).migrate(db),
      throwsA(isA<BrainSchemaTooNewException>()),
    );
    expect(db.userVersion, 99);
    db.dispose();
  });

  test('a foreign non-empty unversioned database is refused untouched', () {
    final db = sqlite3.openInMemory();
    db.execute('CREATE TABLE other (x)');
    expect(
      () => BrainMigrator(brainMigrations).migrate(db),
      throwsA(isA<BrainForeignDatabaseException>()),
    );
    expect(tableNames(db), {'other'});
    db.dispose();
  });

  test('non-contiguous migration plans are rejected', () {
    expect(
      () => BrainMigrator(const [
        BrainMigration(version: 1, description: 'a', statements: ['SELECT 1']),
        BrainMigration(version: 3, description: 'c', statements: ['SELECT 1']),
      ]),
      throwsA(isA<BrainMigrationPlanException>()),
    );
  });

  test('empty migrations are rejected', () {
    expect(
      () => BrainMigrator(const [
        BrainMigration(version: 1, description: 'a', statements: []),
      ]),
      throwsA(isA<BrainMigrationPlanException>()),
    );
  });

  group('file-based BrainDatabase', () {
    late Directory tmp;
    late String path;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('idrici_brain_test');
      path = '${tmp.path}${Platform.pathSeparator}brain.db';
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('openFile creates the file at the latest version', () {
      final b = BrainDatabase.openFile(path);
      expect(File(path).existsSync(), isTrue);
      expect(b.schemaVersion, brainSchemaVersion);
      expect(b.isOpen, isTrue);
      b.close();
    });

    test('reopening keeps the same brain_id and version', () {
      final a = BrainDatabase.openFile(path);
      final id = a.brainId;
      a.close();
      final b = BrainDatabase.openFile(path);
      expect(b.brainId, id);
      expect(b.schemaVersion, 2);
      b.close();
    });

    test('detectVersion: 0 for missing file, real version otherwise', () {
      expect(BrainDatabase.detectVersion(path), 0);
      expect(File(path).existsSync(), isFalse); // must not create it
      BrainDatabase.openFile(path).close();
      expect(BrainDatabase.detectVersion(path), 2);
    });

    test('close is idempotent and use after close throws', () {
      final b = BrainDatabase.openInMemory();
      b.close();
      b.close();
      expect(b.isOpen, isFalse);
      expect(() => b.schemaVersion, throwsA(isA<BrainClosedException>()));
      expect(() => b.raw, throwsA(isA<BrainClosedException>()));
    });

    test('a newer database is refused and left untouched', () {
      final raw = sqlite3.open(path);
      raw.execute('CREATE TABLE x (a)');
      raw.userVersion = 99;
      raw.dispose();
      expect(
        () => BrainDatabase.openFile(path),
        throwsA(isA<BrainSchemaTooNewException>()),
      );
      expect(BrainDatabase.detectVersion(path), 99);
    });

    test('a non-SQLite file raises BrainOpenException', () {
      File(path).writeAsStringSync('this is definitely not a database' * 20);
      expect(
        () => BrainDatabase.openFile(path),
        throwsA(isA<BrainStorageException>()),
      );
    });

    test('pre-migration backup is written when upgrading an existing db', () {
      BrainDatabase.openFile(path).close();
      final v3 = [
        ...brainMigrations,
        const BrainMigration(
          version: 3,
          description: 'test',
          statements: ['CREATE TABLE t (id INTEGER PRIMARY KEY)'],
        ),
      ];
      final b = BrainDatabase.openFile(path, migrations: v3);
      expect(b.schemaVersion, 3);
      expect(File('$path.pre-v2.bak').existsSync(), isTrue);
      b.close();
    });
  });
}
