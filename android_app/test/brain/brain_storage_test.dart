import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_migration.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/brain/skill_repository.dart';

// Part 3A storage abstraction tests.
// STATUS: written but NOT executed in the authoring environment (no Dart or
// Flutter SDK). Run: cd android_app && flutter test test/brain/brain_storage_test.dart

void main() {
  late Directory tmp;
  late String sep;

  BrainStorage newStorage({BrainDatabaseOpener? opener, Directory? base}) =>
      BrainStorage(
        provider: InternalBrainLocationProvider(
            baseDirectory: () async => base ?? tmp),
        opener: opener,
      );

  String dbPath() => '${tmp.path}${sep}brain${sep}idrici_brain.db';

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('idrici_storage_');
    sep = Platform.pathSeparator;
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  group('path resolution', () {
    test('internal location is <base>/brain/idrici_brain.db', () async {
      final loc = await InternalBrainLocationProvider(
              baseDirectory: () async => tmp)
          .resolve();
      expect(loc.kind, BrainStorageKind.internal);
      expect(loc.directoryPath, '${tmp.path}${sep}brain');
      expect(loc.databasePath, dbPath());
    });

    test('file name matches the one used since Part 2A', () {
      expect(InternalBrainLocationProvider.fileName, 'idrici_brain.db');
      expect(BrainDatabase.fileName, 'idrici_brain.db');
      expect(InternalBrainLocationProvider.directoryName, 'brain');
    });

    test('resolve has no side effects on disk', () async {
      await InternalBrainLocationProvider(baseDirectory: () async => tmp)
          .resolve();
      expect(tmp.listSync(), isEmpty);
    });

    test('resolve is stable across calls', () async {
      final p = InternalBrainLocationProvider(baseDirectory: () async => tmp);
      expect(await p.resolve(), await p.resolve());
    });

    test('a failing base directory raises BrainStorageUnavailableException',
        () async {
      final p = InternalBrainLocationProvider(
          baseDirectory: () async => throw StateError('no dir'));
      expect(p.resolve(), throwsA(isA<BrainStorageUnavailableException>()));
    });
  });

  group('initialization', () {
    test('status before initialize', () {
      final s = newStorage();
      expect(s.status.state, BrainStorageState.uninitialized);
      expect(s.status.isInitialized, isFalse);
      expect(s.status.location, isNull);
      expect(s.status.databaseExists, isFalse);
      expect(s.status.hasError, isFalse);
      expect(() => s.database, throwsA(isA<BrainStorageNotReadyException>()));
    });

    test('initialize creates the database and reports a ready status',
        () async {
      final s = newStorage();
      final st = await s.initialize();
      expect(st.state, BrainStorageState.ready);
      expect(st.isInitialized, isTrue);
      expect(st.isAvailable, isTrue);
      expect(st.databaseExists, isTrue);
      expect(st.hasError, isFalse);
      expect(st.errorMessage, isNull);
      expect(st.kind, BrainStorageKind.internal);
      expect(st.databasePath, dbPath());
      expect(File(dbPath()).existsSync(), isTrue);
      expect(s.database.schemaVersion, 2);
      s.close();
    });

    test('the write probe leaves nothing behind', () async {
      final s = newStorage();
      await s.initialize();
      final names = Directory('${tmp.path}${sep}brain')
          .listSync()
          .map((e) => e.path.split(sep).last)
          .toList();
      expect(names.where((n) => n.startsWith('.write_probe_')), isEmpty);
      expect(names, contains('idrici_brain.db'));
      s.close();
    });

    test('initialize is idempotent and does not reopen', () async {
      var opens = 0;
      final s = newStorage(opener: (p) {
        opens++;
        return BrainDatabase.openFile(p);
      });
      await s.initialize();
      final first = s.database;
      await s.initialize();
      expect(identical(s.database, first), isTrue);
      expect(opens, 1);
      s.close();
    });

    test('concurrent initialize calls open the database once', () async {
      var opens = 0;
      final s = newStorage(opener: (p) {
        opens++;
        return BrainDatabase.openFile(p);
      });
      final results = await Future.wait([
        s.initialize(),
        s.initialize(),
        s.initialize(),
      ]);
      expect(opens, 1);
      expect(results.every((r) => r.isInitialized), isTrue);
      s.close();
    });

    test('only one database file exists after several initializations',
        () async {
      final s = newStorage();
      await s.initialize();
      await s.reopen();
      await s.initialize();
      s.close();
      final dbs = Directory('${tmp.path}${sep}brain')
          .listSync(recursive: true)
          .where((e) => e.path.endsWith('.db'))
          .toList();
      expect(dbs, hasLength(1));
      expect(tmp.listSync().whereType<File>(), isEmpty);
    });
  });

  group('shared database instance', () {
    test('every caller gets the same BrainDatabase', () async {
      final s = newStorage();
      await s.initialize();
      expect(identical(s.database, s.database), isTrue);
      s.close();
    });

    test('the four repositories share one connection', () async {
      final s = newStorage();
      await s.initialize();
      final brain = s.database;
      final memories = MemoryRepository(brain);
      final knowledge = KnowledgeRepository(brain);
      final experiences = ExperienceRepository(brain);
      final skills = SkillRepository(brain);

      memories.create(content: 'm', id: 'm1');
      knowledge.create(title: 'K', content: 'kc', id: 'k1');
      experiences.create(title: 'E', content: 'ec', id: 'e1');
      skills.create(name: 'S', id: 's1');
      knowledge.linkMemory('k1', 'm1');

      // Each repository sees the rows written through the others.
      int rows(String t) => brain.raw
          .select('SELECT COUNT(*) AS c FROM $t')
          .first['c'] as int;
      expect(rows('memories'), 1);
      expect(rows('knowledge'), 1);
      expect(rows('experiences'), 1);
      expect(rows('skills'), 1);
      expect(rows('knowledge_memories'), 1);
      expect(memories.getById('m1'), isNotNull);
      expect(knowledge.getById('k1'), isNotNull);
      expect(experiences.getById('e1'), isNotNull);
      expect(skills.getById('s1'), isNotNull);
      s.close();
    });
  });

  group('reopening and persistence', () {
    test('reopen returns a new open connection on the same file', () async {
      final s = newStorage();
      await s.initialize();
      final before = s.database;
      final id = before.brainId;
      final st = await s.reopen();
      expect(st.isInitialized, isTrue);
      expect(before.isOpen, isFalse);
      expect(identical(s.database, before), isFalse);
      expect(s.database.isOpen, isTrue);
      expect(s.database.path, before.path);
      expect(s.database.brainId, id);
      s.close();
    });

    test('close keeps the file and marks the state closed', () async {
      final s = newStorage();
      await s.initialize();
      s.close();
      s.close(); // safe twice
      expect(s.status.state, BrainStorageState.closed);
      expect(s.status.databaseExists, isTrue);
      expect(() => s.database, throwsA(isA<BrainStorageNotReadyException>()));
      expect((await s.initialize()).isInitialized, isTrue);
      s.close();
    });

    test('a connection closed from outside is replaced by initialize',
        () async {
      final s = newStorage();
      await s.initialize();
      final old = s.database;
      old.close();
      expect(() => s.database, throwsA(isA<BrainStorageNotReadyException>()));
      await s.initialize();
      expect(s.database.isOpen, isTrue);
      expect(identical(s.database, old), isFalse);
      s.close();
    });

    test('existing data survives initialize, reopen and a new storage',
        () async {
      // A database created before Part 3A code ever runs.
      Directory('${tmp.path}${sep}brain').createSync(recursive: true);
      var raw = BrainDatabase.openFile(dbPath());
      MemoryRepository(raw).create(content: 'old data', id: 'old1');
      raw.close();
      final sizeBefore = File(dbPath()).lengthSync();

      var s = newStorage();
      await s.initialize();
      expect(MemoryRepository(s.database).getById('old1')!.content, 'old data');
      MemoryRepository(s.database).create(content: 'new data', id: 'new1');
      await s.reopen();
      expect(MemoryRepository(s.database).count(), 2);
      s.close();

      s = newStorage(); // simulates an app restart
      await s.initialize();
      final repo = MemoryRepository(s.database);
      expect(repo.getById('old1')!.content, 'old data');
      expect(repo.getById('new1')!.content, 'new data');
      expect(s.database.schemaVersion, 2);
      s.close();

      expect(File(dbPath()).lengthSync(), greaterThanOrEqualTo(sizeBefore));
      // No migration was pending, so no .bak was produced.
      expect(
          Directory('${tmp.path}${sep}brain')
              .listSync()
              .where((e) => e.path.endsWith('.bak')),
          isEmpty);
    });
  });

  group('initialization failure', () {
    test('unusable directory gives an error status, not an exception',
        () async {
      // The "base directory" is a regular file, so <base>/brain cannot exist.
      final blocker = File('${tmp.path}${sep}blocker')..writeAsStringSync('x');
      final s = BrainStorage(
        provider: InternalBrainLocationProvider(
            baseDirectory: () async => Directory(blocker.path)),
      );
      final st = await s.initialize();
      expect(st.state, BrainStorageState.error);
      expect(st.isInitialized, isFalse);
      expect(st.isAvailable, isFalse);
      expect(st.hasError, isTrue);
      expect(st.error, isA<BrainStorageUnavailableException>());
      expect(st.errorMessage, isNotEmpty);
      expect(st.databaseExists, isFalse);
      expect(() => s.database, throwsA(isA<BrainStorageNotReadyException>()));
      expect(blocker.readAsStringSync(), 'x'); // untouched
    });

    test('provider that cannot resolve is reported as an error', () async {
      final s = BrainStorage(
        provider: InternalBrainLocationProvider(
            baseDirectory: () async => throw StateError('boom')),
      );
      final st = await s.initialize();
      expect(st.state, BrainStorageState.error);
      expect(st.location, isNull);
      expect(st.error, isA<BrainStorageUnavailableException>());
    });

    test('opener failure keeps the storage available but not initialized',
        () async {
      final s = newStorage(
          opener: (p) => throw BrainOpenException(p, 'simulated'));
      final st = await s.initialize();
      expect(st.state, BrainStorageState.error);
      expect(st.isAvailable, isTrue);
      expect(st.isInitialized, isFalse);
      expect(st.error, isA<BrainOpenException>());
      expect(() => s.database, throwsA(isA<BrainStorageNotReadyException>()));
    });

    test('a database from a newer app is refused and left untouched',
        () async {
      Directory('${tmp.path}${sep}brain').createSync(recursive: true);
      BrainDatabase.openFile(dbPath()).close();
      // Raise the schema version beyond what the app supports.
      final bumped = BrainDatabase.openFile(dbPath());
      bumped.raw.execute('PRAGMA user_version = 99');
      bumped.close();
      final bytesBefore = File(dbPath()).readAsBytesSync();

      final s = newStorage();
      final st = await s.initialize();
      expect(st.state, BrainStorageState.error);
      expect(st.error, isA<BrainSchemaTooNewException>());
      expect(st.databaseExists, isTrue);
      expect(BrainDatabase.detectVersion(dbPath()), 99);
      expect(File(dbPath()).readAsBytesSync(), bytesBefore);
    });

    test('initialize can be retried after a failure', () async {
      var fail = true;
      final s = newStorage(opener: (p) {
        if (fail) throw BrainOpenException(p, 'first attempt');
        return BrainDatabase.openFile(p);
      });
      expect((await s.initialize()).hasError, isTrue);
      fail = false;
      final st = await s.initialize();
      expect(st.isInitialized, isTrue);
      expect(st.hasError, isFalse);
      expect(s.database.isOpen, isTrue);
      s.close();
    });

    test('a failed initialize never deletes an existing database', () async {
      Directory('${tmp.path}${sep}brain').createSync(recursive: true);
      var raw = BrainDatabase.openFile(dbPath());
      MemoryRepository(raw).create(content: 'keep me', id: 'k');
      raw.close();

      final failing =
          newStorage(opener: (p) => throw BrainOpenException(p, 'boom'));
      await failing.initialize();
      expect(File(dbPath()).existsSync(), isTrue);

      final s = newStorage();
      await s.initialize();
      expect(MemoryRepository(s.database).getById('k')!.content, 'keep me');
      s.close();
    });
  });
}
