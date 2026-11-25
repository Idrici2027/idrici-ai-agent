import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_exceptions.dart';
import 'package:idrici_ai/backup/backup_format.dart';
import 'package:idrici_ai/backup/backup_zip.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/saf/saf_models.dart';
import 'package:sqlite3/sqlite3.dart';

// Part 3C1 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The SQL-level behaviour is verified by tools/check_backup_engine.py.

const _ts = '2026-03-04T05:06:07.089Z';

void _seed(BrainDatabase b) {
  final db = b.raw;
  db.execute("INSERT INTO projects(id,name,created_at,updated_at) VALUES('p1','P',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO memories(id,project_id,content,created_at,updated_at,metadata) VALUES('m1','p1','ذاكرة',?,?,'{\"k\":1}')", [_ts, _ts]);
  db.execute("INSERT INTO knowledge(id,title,content,created_at,updated_at) VALUES('k1','T','C',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('k1','m1',?)", [_ts]);
  db.execute("INSERT INTO skills(id,name,created_at,updated_at) VALUES('s1','S',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO skill_knowledge(skill_id,knowledge_id,created_at) VALUES('s1','k1',?)", [_ts]);
  db.execute("INSERT INTO experiences(id,project_id,title,content,created_at,updated_at) VALUES('e1','p1','E','C',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO skill_experiences(skill_id,experience_id,created_at) VALUES('s1','e1',?)", [_ts]);
}

Map<String, List<List<Object?>>> _dump(Database db) {
  final out = <String, List<List<Object?>>>{};
  final tables = db.select(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name");
  for (final t in tables) {
    final name = t['name'] as String;
    out[name] = db
        .select('SELECT * FROM "$name" ORDER BY 1,2')
        .map((r) => r.values.toList())
        .toList();
  }
  return out;
}

Future<File> _extractDb(File archive, File to) async {
  final zip = await StoredZipReader.open(archive);
  final sink = to.openWrite();
  await sink.addStream(zip.open(zip.entry(kDatabaseEntry)!));
  await sink.close();
  return to;
}

void main() {
  late Directory root;
  late BrainDatabase live;
  late LocalDirectoryBackupDestination dest;

  setUp(() {
    root = Directory.systemTemp.createTempSync('idrici_backup_');
    Directory('${root.path}/brain').createSync();
    live = BrainDatabase.openFile('${root.path}/brain/idrici_brain.db');
    dest = LocalDirectoryBackupDestination(Directory('${root.path}/brain_backups'));
  });
  tearDown(() {
    live.close();
    root.deleteSync(recursive: true);
  });

  List<FileSystemEntity> leftovers() => dest.stagingRoot.existsSync()
      ? dest.stagingRoot
          .listSync()
          .where((e) => e.path.contains(BackupEngine.tempPrefix))
          .toList()
      : [];
  List<File> archives() => dest.directory.existsSync()
      ? dest.directory
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.$kBackupFileExtension'))
          .toList()
      : [];

  test('complete backup preserves every table, ids, timestamps and links', () async {
    _seed(live);
    final before = _dump(live.raw);
    final r = await BackupEngine(database: live, destination: dest).createBackup();
    final report = await BackupVerifier.verify(File(r.location));
    expect(report.manifest.formatVersion, kBackupFormatVersion);
    expect(report.manifest.database.schemaVersion, live.schemaVersion);
    expect(report.manifest.database.brainId, live.brainId);
    final snap = await _extractDb(File(r.location), File('${root.path}/snap.db'));
    final s = sqlite3.open(snap.path, mode: OpenMode.readOnly);
    expect(_dump(s), before);
    expect(s.select('PRAGMA integrity_check').first.values.first, 'ok');
    expect(s.select('PRAGMA foreign_key_check'), isEmpty);
    s.dispose();
    for (final e in before.entries) {
      expect(report.manifest.database.tableCounts[e.key], e.value.length, reason: e.key);
    }
    expect(_dump(live.raw), before, reason: 'live database unchanged');
  });

  test('empty database backs up', () async {
    final r = await BackupEngine(database: live, destination: dest).createBackup();
    final m = (await BackupVerifier.verify(File(r.location))).manifest;
    expect(m.database.tableCounts['memories'], 0);
    expect(m.database.tableCounts['brain_meta'], 2);
  });

  test('WAL content is captured and the live files are not touched', () async {
    live.raw.execute('PRAGMA wal_autocheckpoint = 0');
    final repo = MemoryRepository(live);
    for (var i = 0; i < 30; i++) {
      repo.create(content: 'wal memory $i');
    }
    final main = File('${root.path}/brain/idrici_brain.db');
    final wal = File('${root.path}/brain/idrici_brain.db-wal');
    expect(wal.existsSync() && wal.lengthSync() > 0, isTrue);
    final mainBefore = main.readAsBytesSync();
    final r = await BackupEngine(database: live, destination: dest).createBackup();
    final snap = await _extractDb(File(r.location), File('${root.path}/snap.db'));
    final s = sqlite3.open(snap.path, mode: OpenMode.readOnly);
    expect(s.select('SELECT COUNT(*) AS n FROM memories').first['n'], 30);
    s.dispose();
    expect(main.readAsBytesSync(), mainBefore, reason: 'no checkpoint, no write');
  });

  test('checksum verification detects a flipped byte', () async {
    _seed(live);
    final r = await BackupEngine(database: live, destination: dest).createBackup();
    final f = File(r.location);
    final zip = await StoredZipReader.open(f);
    final e = zip.entry(kDatabaseEntry)!;
    final bytes = f.readAsBytesSync();
    bytes[e.localOffset + 30 + kDatabaseEntry.length + e.size ~/ 2] ^= 0xFF;
    f.writeAsBytesSync(bytes);
    expect(() => BackupVerifier.verify(f), throwsA(isA<BackupVerificationException>()));
  });

  test('destination below a regular file is unavailable', () async {
    final file = File('${root.path}/afile')..writeAsStringSync('x');
    final bad = LocalDirectoryBackupDestination(Directory('${file.path}/sub'));
    expect(() => BackupEngine(database: live, destination: bad).createBackup(),
        throwsA(isA<BackupDestinationUnavailableException>()));
  });

  test('destination inside the live database directory is refused before any I/O', () async {
    final inside = LocalDirectoryBackupDestination(Directory('${root.path}/brain/x'));
    await expectLater(
        BackupEngine(database: live, destination: inside).createBackup(),
        throwsA(isA<BackupDestinationUnavailableException>()));
    expect(Directory('${root.path}/brain/x').existsSync(), isFalse);
  });

  for (final stage in [
    BackupStage.snapshot,
    BackupStage.writingArchive,
    BackupStage.publishing,
  ]) {
    test('simulated ENOSPC before ${stage.name} cleans up', () async {
      _seed(live);
      final engine = BackupEngine(
        database: live,
        destination: dest,
        onStage: (s) {
          if (s == stage) {
            throw FileSystemException('write', '/x', const OSError('No space left on device', 28));
          }
        },
      );
      await expectLater(engine.createBackup(),
          throwsA(isA<BackupInsufficientStorageException>()));
      expect(leftovers(), isEmpty);
      expect(archives(), isEmpty);
    });
  }

  test('free-space preflight refuses before any work', () async {
    final engine = BackupEngine(
        database: live, destination: dest, availableBytes: (_) async => 10);
    await expectLater(engine.createBackup(),
        throwsA(isA<BackupInsufficientStorageException>()));
    expect(leftovers(), isEmpty);
  });

  test('cancellation removes temporary files', () async {
    final token = BackupCancellationToken();
    final engine = BackupEngine(
      database: live,
      destination: dest,
      onStage: (s) {
        if (s == BackupStage.writingArchive) token.cancel();
      },
    );
    await expectLater(engine.createBackup(cancel: token),
        throwsA(isA<BackupInterruptedException>()));
    expect(leftovers(), isEmpty);
    expect(archives(), isEmpty);
  });

  test('stale temporary directories are removed, nothing else', () async {
    final first = await BackupEngine(database: live, destination: dest).createBackup();
    final stale = Directory('${dest.stagingRoot.path}/${BackupEngine.tempPrefix}dead')
      ..createSync(recursive: true);
    File('${stale.path}/archive.part').writeAsStringSync('partial');
    final other = Directory('${dest.stagingRoot.path}/keep')..createSync();
    final n = await BackupEngine(database: live, destination: dest)
        .cleanupStaleTemporaryFiles();
    expect(n, 1);
    expect(stale.existsSync(), isFalse);
    expect(other.existsSync(), isTrue);
    expect(File(first.location).existsSync(), isTrue);
  });

  test('two backups never overwrite each other', () async {
    final a = await BackupEngine(database: live, destination: dest).createBackup();
    final b = await BackupEngine(database: live, destination: dest).createBackup();
    expect(a.location, isNot(b.location));
    expect(archives().length, 2);
  });

  test('closed database fails cleanly', () async {
    live.close();
    await expectLater(BackupEngine(database: live, destination: dest).createBackup(),
        throwsA(isA<BackupException>()));
    expect(leftovers(), isEmpty);
    live = BrainDatabase.openInMemory(); // tearDown closes it
  });

  group('SAF destination', () {
    SafBackupDestination saf(SafStorageState s,
            {bool usable = false, SafArchiveWriter? writer}) =>
        SafBackupDestination(
          getStatus: () async => SafStatusResult(
            state: s,
            uri: 'content://tree/x',
            accessible: usable,
            canRead: usable,
            canWrite: usable,
          ),
          stagingDirectory: Directory('${root.path}/saf_stage'),
          writer: writer,
        );

    test('revoked permission', () {
      expect(saf(SafStorageState.permissionRevoked).ensureAvailable(),
          throwsA(isA<BackupPermissionException>()));
    });
    test('storage unavailable', () {
      expect(saf(SafStorageState.storageUnavailable).ensureAvailable(),
          throwsA(isA<BackupDestinationUnavailableException>()));
    });
    test('usable folder but no native writer is unsupported and does no work', () async {
      final engine = BackupEngine(
          database: live, destination: saf(SafStorageState.selected, usable: true));
      await expectLater(engine.createBackup(),
          throwsA(isA<BackupDestinationUnsupportedException>()));
      expect(Directory('${root.path}/saf_stage').existsSync(), isFalse);
    });
    test('injected writer receives a verified archive', () async {
      String? seen;
      final d = saf(SafStorageState.selected, usable: true, writer: (uri, name, f) async {
        await BackupVerifier.verify(f);
        seen = name;
        return '$uri/$name';
      });
      final r = await BackupEngine(database: live, destination: d).createBackup();
      expect(seen, r.fileName);
    });
  });
}
