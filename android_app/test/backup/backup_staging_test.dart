import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_format.dart';
import 'package:idrici_ai/backup/backup_staging.dart';
import 'package:idrici_ai/backup/backup_validator.dart';
import 'package:idrici_ai/backup/backup_zip.dart';
import 'package:idrici_ai/brain/brain_database.dart';

// Part 3C2-B1 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The staging logic is exercised against real files by
// tools/check_backup_staging.py (a transcription of backup_staging.dart).

const _ts = '2026-03-04T05:06:07.089Z';

void _seed(BrainDatabase b, {int extra = 0}) {
  final db = b.raw;
  db.execute("INSERT INTO projects(id,name,created_at,updated_at) VALUES('p1','P',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO memories(id,project_id,content,created_at,updated_at) VALUES('m1','p1','SECRET-CONTENT',?,?)", [_ts, _ts]);
  for (var i = 0; i < extra; i++) {
    db.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES(?,?,?,?)", ['big$i', 'X' * 2000, _ts, _ts]);
  }
}

/// Stored ZIP with ARBITRARY names (writeStoredZip refuses unsafe names).
Uint8List _rawZip(List<(String, Uint8List)> items) {
  final out = BytesBuilder();
  final heads = <(Uint8List, int, int, int)>[];
  Uint8List u16(int v) => Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little);
  Uint8List u32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);
  for (final (name, data) in items) {
    final nb = Uint8List.fromList(utf8.encode(name));
    final crc = crc32Update(0, data);
    heads.add((nb, crc, data.length, out.length));
    out
      ..add(u32(0x04034b50))..add(u16(20))..add(u16(0x0800))..add(u16(0))
      ..add(u16(0))..add(u16(33))..add(u32(crc))..add(u32(data.length))
      ..add(u32(data.length))..add(u16(nb.length))..add(u16(0))..add(nb)..add(data);
  }
  final cd = out.length;
  for (final (nb, crc, size, off) in heads) {
    out
      ..add(u32(0x02014b50))..add(u16(20))..add(u16(20))..add(u16(0x0800))
      ..add(u16(0))..add(u16(0))..add(u16(33))..add(u32(crc))..add(u32(size))
      ..add(u32(size))..add(u16(nb.length))..add(u16(0))..add(u16(0))..add(u16(0))
      ..add(u16(0))..add(u32(0))..add(u32(off))..add(nb);
  }
  final cdSize = out.length - cd;
  out
    ..add(u32(0x06054b50))..add(u16(0))..add(u16(0))..add(u16(heads.length))
    ..add(u16(heads.length))..add(u32(cdSize))..add(u32(cd))..add(u16(0));
  return out.toBytes();
}

/// Records calls, then delegates to the real 3C2-A validator.
class _SpyValidator implements BackupValidator {
  int calls = 0;
  @override
  Future<BackupValidationResult> validate(File archive,
      {required Directory scratchDirectory,
      int maxDatabaseBytes = kDefaultMaxDatabaseBytes}) {
    calls++;
    return const BackupValidator().validate(archive,
        scratchDirectory: scratchDirectory, maxDatabaseBytes: maxDatabaseBytes);
  }
}

String _digestOf(File f) => sha256.convert(f.readAsBytesSync()).toString();

Map<String, String> _state(Directory d) => {
      for (final e in d.listSync(recursive: true, followLinks: false))
        e.path.substring(d.path.length):
            e is File ? '${e.lengthSync()}:${_digestOf(e)}' : 'dir'
    };

void main() {
  late Directory root;
  late Directory liveDir;
  late Directory stagingRoot;
  late BrainDatabase live;
  late File goodArchive;
  late Uint8List dbBytes;
  late _SpyValidator spy;
  late BackupStagingEngine engine;

  Future<File> makeBackup(BrainDatabase db, String sub) async {
    final r = await BackupEngine(
            database: db,
            destination: LocalDirectoryBackupDestination(
                Directory('${root.path}/$sub')))
        .createBackup();
    return File(r.location);
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('idrici_stage_');
    liveDir = Directory('${root.path}/brain')..createSync();
    stagingRoot = Directory('${root.path}/brain_restore_staging');
    live = BrainDatabase.openFile('${liveDir.path}/idrici_brain.db');
    _seed(live);
    goodArchive = await makeBackup(live, 'brain_backups');
    final zip = await StoredZipReader.open(goodArchive);
    dbBytes = await zip.readBytes(zip.entry(kDatabaseEntry)!, maxBytes: 1 << 28);
    spy = _SpyValidator();
    engine = BackupStagingEngine(
        stagingRoot: stagingRoot, liveDatabaseDirectory: liveDir, validator: spy);
  });
  tearDown(() {
    live.close();
    root.deleteSync(recursive: true);
  });

  bool noWorkLeft() {
    final tmp = Directory('${stagingRoot.path}/$kStagingTmpDirectoryName');
    if (!tmp.existsSync()) return true;
    return tmp.listSync(recursive: true).every((e) {
      final n = e.path.split(Platform.pathSeparator).last;
      return !n.startsWith(kStagingWorkPrefix) && !n.startsWith('idrici-validate-');
    });
  }
  List<Directory> staged() => stagingRoot.existsSync()
      ? stagingRoot
          .listSync()
          .whereType<Directory>()
          .where((d) => d.path.contains(kStagedPrefix))
          .toList()
      : [];

  test('valid backup is accepted by the existing validator and staged', () async {
    final r = await engine.stage(goodArchive);
    expect(spy.calls, 1);
    expect(r.isStaged, isTrue, reason: r.message);
    final s = r.staged!;
    expect(s.verified, isFalse);
    expect(s.activated, isFalse);
    expect(s.backupId.isNotEmpty, isTrue);
  });

  test('extracted file equals the archive entry byte for byte', () async {
    final s = (await engine.stage(goodArchive)).staged!;
    final out = File(s.databasePath).readAsBytesSync();
    expect(out, dbBytes);
    expect(sha256.convert(out).toString(), s.databaseSha256);
    expect(s.databaseSizeBytes, dbBytes.length);
  });

  test('only the database entry is extracted; session dir holds 2 files', () async {
    final s = (await engine.stage(goodArchive)).staged!;
    final names = Directory(s.sessionDirectory)
        .listSync()
        .map((e) => e.path.split(Platform.pathSeparator).last)
        .toSet();
    expect(names, {kStagedDatabaseFileName, kStagingSessionFileName});
  });

  test('session metadata is recorded and listed after a restart', () async {
    final s = (await engine.stage(goodArchive)).staged!;
    final meta = jsonDecode(File('${s.sessionDirectory}/$kStagingSessionFileName').readAsStringSync()) as Map<String, dynamic>;
    expect(meta['sessionId'], s.sessionId);
    expect(meta['activated'], false);
    expect(meta['verified'], false);
    final again = BackupStagingEngine(stagingRoot: stagingRoot, liveDatabaseDirectory: liveDir);
    final listed = await again.listStagedSessions();
    expect(listed.map((e) => e.sessionId), [s.sessionId]);
  });

  test('invalid backups are rejected before anything is extracted', () async {
    final junk = File('${root.path}/junk.idrici')..writeAsBytesSync(List.filled(500, 7));
    final r = await engine.stage(junk);
    expect(r.isStaged, isFalse);
    expect(r.code, BackupStagingCode.validationFailed);
    expect(r.validationCode, isNotNull);
    expect(staged(), isEmpty);
    expect(noWorkLeft(), isTrue);
  });

  test('missing archive and malformed archives are rejected', () async {
    final missing = await engine.stage(File('${root.path}/nope.idrici'));
    expect(missing.validationCode, BackupValidationCode.archiveNotFound);
    final bytes = goodArchive.readAsBytesSync();
    final cut = File('${root.path}/cut.idrici')..writeAsBytesSync(bytes.sublist(0, bytes.length ~/ 2));
    final r = await engine.stage(cut);
    expect(r.code, BackupStagingCode.validationFailed);
    expect(noWorkLeft(), isTrue);
  });

  test('missing database entry is rejected', () async {
    final zip = await StoredZipReader.open(goodArchive);
    final man = await zip.readBytes(zip.entry(kManifestEntry)!);
    final sums = await zip.readBytes(zip.entry(kChecksumsEntry)!);
    final f = File('${root.path}/nodb.idrici')
      ..writeAsBytesSync(_rawZip([(kManifestEntry, man), (kChecksumsEntry, sums)]));
    final r = await engine.stage(f);
    expect(r.validationCode, BackupValidationCode.missingEntry);
    expect(staged(), isEmpty);
  });

  for (final hostile in [
    '../brain.sqlite', '/etc/passwd', '..\\evil', 'C:\\Windows\\x', 'sub/brain.sqlite', '..'
  ]) {
    test('hostile entry name "$hostile" is rejected and nothing is written', () async {
      final zip = await StoredZipReader.open(goodArchive);
      final man = await zip.readBytes(zip.entry(kManifestEntry)!);
      final sums = await zip.readBytes(zip.entry(kChecksumsEntry)!);
      final f = File('${root.path}/hostile.idrici')
        ..writeAsBytesSync(_rawZip([(kManifestEntry, man), (kChecksumsEntry, sums), (hostile, dbBytes)]));
      final r = await engine.stage(f);
      expect(r.validationCode, BackupValidationCode.unsafeEntryName);
      expect(staged(), isEmpty);
      expect(noWorkLeft(), isTrue);
      expect(File('${root.path}/evil').existsSync(), isFalse);
      expect(File('${root.path}/brain.sqlite').existsSync(), isFalse);
    });
  }

  test('unique directories, many sessions, no collisions', () async {
    final results = await Future.wait([for (var i = 0; i < 8; i++) engine.stage(goodArchive)]);
    final ids = results.map((r) => r.staged!.sessionId).toSet();
    final dirs = results.map((r) => r.staged!.sessionDirectory).toSet();
    expect(ids.length, 8);
    expect(dirs.length, 8);
    for (final r in results) {
      expect(File(r.staged!.databasePath).readAsBytesSync(), dbBytes);
    }
    expect(noWorkLeft(), isTrue);
    expect((await engine.listStagedSessions()).length, 8);
  });

  test('a failing run does not disturb an existing staged session', () async {
    final ok = (await engine.stage(goodArchive)).staged!;
    final before = _state(Directory(ok.sessionDirectory));
    await engine.stage(File('${root.path}/nope.idrici'));
    expect(_state(Directory(ok.sessionDirectory)), before);
  });

  test('archive changed after validation is detected (checksum) and cleaned', () async {
    final f = File('${root.path}/swap.idrici')..writeAsBytesSync(goodArchive.readAsBytesSync());
    final zip = await StoredZipReader.open(f);
    final e = zip.entry(kDatabaseEntry)!;
    // Flip one byte of brain.sqlite on disk once validation has finished.
    final tampering = BackupStagingEngine(
      stagingRoot: stagingRoot,
      liveDatabaseDirectory: liveDir,
      onStage: (s) {
        if (s == BackupStagingStage.preparing) {
          final raf = f.openSync(mode: FileMode.append);
          raf.setPositionSync(e.localOffset + 30 + kDatabaseEntry.length + 100);
          raf.writeByteSync(0xAB);
          raf.closeSync();
        }
      },
    );
    final r = await tampering.stage(f);
    expect(r.code, BackupStagingCode.checksumMismatch);
    expect(staged(), isEmpty);
    expect(noWorkLeft(), isTrue);
  });

  test('cancellation at every stage is an interruption and leaves nothing', () async {
    for (final stage in [
      BackupStagingStage.validating,
      BackupStagingStage.preparing,
      BackupStagingStage.extracting,
      BackupStagingStage.publishing,
    ]) {
      final token = BackupCancellationToken();
      final e = BackupStagingEngine(
          stagingRoot: stagingRoot,
          liveDatabaseDirectory: liveDir,
          onStage: (s) {
            if (s == stage) token.cancel();
          });
      final r = await e.stage(goodArchive, cancellation: token);
      expect(r.code, BackupStagingCode.interrupted, reason: '$stage');
      expect(staged(), isEmpty, reason: '$stage');
      expect(noWorkLeft(), isTrue, reason: '$stage');
    }
  });

  test('cancelled before start creates nothing', () async {
    final token = BackupCancellationToken()..cancel();
    final r = await engine.stage(goodArchive, cancellation: token);
    expect(r.code, BackupStagingCode.interrupted);
    expect(stagingRoot.existsSync(), isFalse);
  });

  test('simulated write failures map to typed codes and clean up', () async {
    final cases = <(OSError, BackupStagingCode)>[
      (const OSError('No space left on device', 28), BackupStagingCode.insufficientStorage),
      (const OSError('Disk quota exceeded', 122), BackupStagingCode.insufficientStorage),
      (const OSError('Permission denied', 13), BackupStagingCode.permissionDenied),
      (OSError('Input/output error', Platform.isWindows ? 105 : 5), BackupStagingCode.extractionFailed),
    ];
    for (final (os, code) in cases) {
      final e = BackupStagingEngine(
          stagingRoot: stagingRoot,
          liveDatabaseDirectory: liveDir,
          onStage: (s) {
            if (s == BackupStagingStage.extracting) {
              throw FileSystemException('write failed', 'x', os);
            }
          });
      final r = await e.stage(goodArchive);
      expect(r.code, code, reason: os.message);
      expect(staged(), isEmpty);
      expect(noWorkLeft(), isTrue);
    }
  });

  test('free-space probe below the need refuses before extraction', () async {
    final e = BackupStagingEngine(
        stagingRoot: stagingRoot,
        liveDatabaseDirectory: liveDir,
        availableBytes: (_) async => 1000);
    final r = await e.stage(goodArchive);
    expect(r.code, BackupStagingCode.insufficientStorage);
    expect(r.failedStage, BackupStagingStage.preparing);
    expect(noWorkLeft(), isTrue);
  });

  test('staging root equal to / inside / containing the live directory is refused', () async {
    for (final bad in [liveDir, Directory('${liveDir.path}/staging'), root]) {
      final before = _state(root);
      final e = BackupStagingEngine(stagingRoot: bad, liveDatabaseDirectory: liveDir);
      final r = await e.stage(goodArchive);
      expect(r.code, BackupStagingCode.unsafeStagingLocation);
      expect(_state(root), before);
    }
  });

  test('cleanup removes killed-run leftovers only; never staged sessions', () async {
    final ok = (await engine.stage(goodArchive)).staged!;
    final dead = Directory('${stagingRoot.path}/$kStagingTmpDirectoryName/${kStagingWorkPrefix}dead')
      ..createSync(recursive: true);
    File('${dead.path}/$kStagedDatabaseFileName').writeAsBytesSync([1, 2, 3]);
    expect(await engine.cleanupStaleTemporaryFiles(), 1);
    expect(dead.existsSync(), isFalse);
    expect(File(ok.databasePath).existsSync(), isTrue);
  });

  test('discardStagedSession removes only a staged-* child of the staging root', () async {
    final s = (await engine.stage(goodArchive)).staged!;
    final outsider = StagedBackup(
        sessionId: 'x', sessionDirectory: liveDir.path, databasePath: '',
        backupId: 'b', brainId: 'b', sourceSchemaVersion: 2, formatVersion: 1,
        databaseSha256: '', databaseSizeBytes: 0, stagedAt: '');
    expect(await engine.discardStagedSession(outsider), isFalse);
    expect(liveDir.existsSync(), isTrue);
    expect(await engine.discardStagedSession(s), isTrue);
    expect(Directory(s.sessionDirectory).existsSync(), isFalse);
  });

  test('live database is unchanged and still writable after ok/failed/cancelled runs', () async {
    live.raw.execute('PRAGMA wal_checkpoint(PASSIVE)');
    final before = _state(liveDir);
    final rowsBefore = live.raw.select('SELECT COUNT(*) AS n FROM memories').first['n'];
    await engine.stage(goodArchive);
    await engine.stage(File('${root.path}/nope.idrici'));
    final t = BackupCancellationToken()..cancel();
    await engine.stage(goodArchive, cancellation: t);
    expect(live.raw.select('SELECT COUNT(*) AS n FROM memories').first['n'], rowsBefore);
    expect(_state(liveDir), before);
    live.raw.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES('after','ok',?,?)", [_ts, _ts]);
    expect(live.raw.select('SELECT COUNT(*) AS n FROM memories').first['n'], (rowsBefore as int) + 1);
    expect(staged().every((d) => !d.path.startsWith(liveDir.path)), isTrue);
  });

  test('a large database is extracted exactly across several chunks', () async {
    _seed2(live);
    final big = await makeBackup(live, 'big_backups');
    final zip = await StoredZipReader.open(big);
    final expected = await zip.readBytes(zip.entry(kDatabaseEntry)!, maxBytes: 1 << 28);
    expect(expected.length > 6 * 65536, isTrue);
    final s = (await engine.stage(big)).staged!;
    expect(File(s.databasePath).readAsBytesSync(), expected);
  });
}

void _seed2(BrainDatabase b) {
  for (var i = 0; i < 300; i++) {
    b.raw.execute("INSERT INTO memories(id,content,created_at,updated_at) VALUES(?,?,?,?)", ['big$i', 'X' * 2000, _ts, _ts]);
  }
}
