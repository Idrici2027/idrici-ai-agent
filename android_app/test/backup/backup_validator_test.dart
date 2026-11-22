import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_format.dart';
import 'package:idrici_ai/backup/backup_validator.dart';
import 'package:idrici_ai/backup/backup_zip.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:sqlite3/sqlite3.dart';

// Part 3C2-A — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The validation logic is exercised against real SQLite by
// tools/check_backup_validator.py (a transcription of backup_validator.dart).

const _ts = '2026-03-04T05:06:07.089Z';

void _seed(BrainDatabase b) {
  final db = b.raw;
  db.execute("INSERT INTO projects(id,name,created_at,updated_at) VALUES('p1','P',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO memories(id,project_id,content,created_at,updated_at) VALUES('m1','p1','SECRET-CONTENT',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO knowledge(id,title,content,created_at,updated_at) VALUES('k1','T','C',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('k1','m1',?)", [_ts]);
}

/// Stored ZIP with ARBITRARY names/flags/methods (writeStoredZip refuses
/// unsafe names, which is exactly what these tests need to produce).
Uint8List _rawZip(List<(String, Uint8List)> items,
    {int method = 0, int flags = 0x0800}) {
  final out = BytesBuilder();
  final heads = <(Uint8List, int, int, int)>[];
  Uint8List u16(int v) => Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little);
  Uint8List u32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);
  for (final (name, data) in items) {
    final nb = Uint8List.fromList(utf8.encode(name));
    final crc = crc32Update(0, data);
    heads.add((nb, crc, data.length, out.length));
    out
      ..add(u32(0x04034b50))..add(u16(20))..add(u16(flags))..add(u16(method))
      ..add(u16(0))..add(u16(33))..add(u32(crc))..add(u32(data.length))
      ..add(u32(data.length))..add(u16(nb.length))..add(u16(0))..add(nb)..add(data);
  }
  final cd = out.length;
  for (final (nb, crc, size, off) in heads) {
    out
      ..add(u32(0x02014b50))..add(u16(20))..add(u16(20))..add(u16(flags))
      ..add(u16(method))..add(u16(0))..add(u16(33))..add(u32(crc))..add(u32(size))
      ..add(u32(size))..add(u16(nb.length))..add(u16(0))..add(u16(0))..add(u16(0))
      ..add(u16(0))..add(u32(0))..add(u32(off))..add(nb);
  }
  final cdSize = out.length - cd;
  out
    ..add(u32(0x06054b50))..add(u16(0))..add(u16(0))..add(u16(heads.length))
    ..add(u16(heads.length))..add(u32(cdSize))..add(u32(cd))..add(u16(0));
  return out.toBytes();
}

String _sums(Map<String, String> m) {
  final names = m.keys.toList()..sort();
  return names.map((n) => '${m[n]}  $n\n').join();
}

void main() {
  late Directory root;
  late Directory scratch;
  late BrainDatabase live;
  late Uint8List dbBytes;
  late Map<String, dynamic> manifest;
  const validator = BackupValidator();

  /// Builds an archive; every part can be overridden to craft one defect.
  Future<File> build(
    String name, {
    Uint8List? db,
    Uint8List? dbAfterHashing,
    void Function(Map<String, dynamic>)? editManifest,
    void Function(Map<String, String>)? editSums,
    Uint8List? rawManifest,
    Uint8List? rawSums,
    List<(String, Uint8List)> extra = const [],
    bool skipManifest = false,
    bool skipSums = false,
    bool skipDb = false,
    int method = 0,
    int flags = 0x0800,
  }) async {
    final d = db ?? dbBytes;
    final man = jsonDecode(jsonEncode(manifest)) as Map<String, dynamic>;
    man['database']['sizeBytes'] = d.length;
    man['database']['sha256'] = sha256.convert(d).toString();
    editManifest?.call(man);
    final mb = rawManifest ??
        Uint8List.fromList(utf8.encode('${const JsonEncoder.withIndent('  ').convert(man)}\n'));
    final sums = {
      kManifestEntry: sha256.convert(mb).toString(),
      kDatabaseEntry: sha256.convert(d).toString(),
    };
    editSums?.call(sums);
    final sb = rawSums ?? Uint8List.fromList(utf8.encode(_sums(sums)));
    final f = File('${root.path}/$name.idrici');
    f.writeAsBytesSync(_rawZip([
      if (!skipManifest) (kManifestEntry, mb),
      if (!skipSums) (kChecksumsEntry, sb),
      if (!skipDb) (kDatabaseEntry, dbAfterHashing ?? d),
      ...extra,
    ], method: method, flags: flags));
    return f;
  }

  Future<BackupValidationResult> run(File f, {int? maxDb}) => validator.validate(
        f,
        scratchDirectory: scratch,
        maxDatabaseBytes: maxDb ?? kDefaultMaxDatabaseBytes,
      );

  Future<void> expectRejected(File f, BackupValidationCode code) async {
    final r = await run(f);
    expect(r.isValid, isFalse);
    expect(r.code, code, reason: r.message);
    expect(scratch.listSync(), isEmpty, reason: 'scratch must be clean');
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('idrici_validate_');
    scratch = Directory('${root.path}/scratch')..createSync();
    Directory('${root.path}/brain').createSync();
    live = BrainDatabase.openFile('${root.path}/brain/idrici_brain.db');
    _seed(live);
    final dest = LocalDirectoryBackupDestination(Directory('${root.path}/brain_backups'));
    final r = await BackupEngine(database: live, destination: dest).createBackup();
    final zip = await StoredZipReader.open(File(r.location));
    dbBytes = await zip.readBytes(zip.entry(kDatabaseEntry)!, maxBytes: 1 << 28);
    manifest = jsonDecode(utf8.decode(await zip.readBytes(zip.entry(kManifestEntry)!)))
        as Map<String, dynamic>;
  });
  tearDown(() {
    live.close();
    root.deleteSync(recursive: true);
  });

  test('a backup written by the 3C1 engine validates', () async {
    final dest = LocalDirectoryBackupDestination(Directory('${root.path}/b2'));
    final made = await BackupEngine(database: live, destination: dest).createBackup();
    final r = await run(File(made.location));
    expect(r.isValid, isTrue, reason: r.message);
    expect(r.report!.schemaVersion, live.schemaVersion);
    expect(r.report!.brainId, live.brainId);
    expect(r.report!.tableCounts['memories'], 1);
    expect(r.report!.formatVersion, kBackupFormatVersion);
    expect(scratch.listSync(), isEmpty);
  });

  test('validation does not modify the archive or the live database', () async {
    final f = await build('same');
    final before = f.readAsBytesSync();
    expect((await run(f)).isValid, isTrue);
    expect(f.readAsBytesSync(), before);
    expect(live.raw.select('SELECT COUNT(*) AS n FROM memories').first['n'], 1);
  });

  group('archive', () {
    test('missing file', () async {
      final r = await run(File('${root.path}/nope.idrici'));
      expect(r.code, BackupValidationCode.archiveNotFound);
    });
    test('empty file', () async {
      final f = File('${root.path}/e.idrici')..writeAsBytesSync([]);
      await expectRejected(f, BackupValidationCode.archiveTruncated);
    });
    test('not a zip', () async {
      final f = File('${root.path}/g.idrici')..writeAsBytesSync(utf8.encode('not a zip ' * 20));
      await expectRejected(f, BackupValidationCode.archiveCorrupt);
    });
    test('truncated archive', () async {
      final good = (await build('t')).readAsBytesSync();
      for (final cut in [good.length ~/ 2, good.length - 10, 100]) {
        final f = File('${root.path}/cut$cut.idrici')..writeAsBytesSync(good.sublist(0, cut));
        final r = await run(f);
        expect(r.isValid, isFalse, reason: 'cut at $cut');
      }
    });
    test('trailing garbage after the end record', () async {
      final good = (await build('tg')).readAsBytesSync();
      final f = File('${root.path}/tg2.idrici')..writeAsBytesSync([...good, 74, 85, 78, 75]);
      await expectRejected(f, BackupValidationCode.archiveCorrupt);
    });
    test('deflate, encrypted and descriptor entries are refused', () async {
      await expectRejected(await build('m8', method: 8), BackupValidationCode.unsupportedArchiveFeature);
      await expectRejected(await build('f1', flags: 0x0801), BackupValidationCode.unsupportedArchiveFeature);
      await expectRejected(await build('f8', flags: 0x0808), BackupValidationCode.unsupportedArchiveFeature);
    });
  });

  group('entries', () {
    test('missing manifest', () async {
      await expectRejected(await build('mm', skipManifest: true), BackupValidationCode.missingEntry);
    });
    test('missing checksums', () async {
      await expectRejected(await build('mc', skipSums: true), BackupValidationCode.missingEntry);
    });
    test('missing database', () async {
      await expectRejected(await build('md', skipDb: true), BackupValidationCode.missingEntry);
    });
    test('unexpected extra entry', () async {
      await expectRejected(
          await build('x', extra: [('evil.txt', Uint8List.fromList([1]))]),
          BackupValidationCode.unexpectedEntry);
    });
    test('duplicate entry', () async {
      await expectRejected(
          await build('dup', extra: [(kDatabaseEntry, Uint8List.fromList([1]))]),
          BackupValidationCode.duplicateEntry);
    });
  });

  group('path traversal', () {
    for (final name in [
      '../manifest.json', '../../etc/passwd', '/etc/passwd', 'sub/brain.sqlite',
      '..\\evil', 'C:\\win\\evil', 'a/../b', '..', '.', 'dir/', 'brain.sqlite\u0000.png',
    ]) {
      test('entry name ${jsonEncode(name)} is rejected and nothing is written', () async {
        final f = await build('trav', extra: [(name, Uint8List.fromList([1]))]);
        await expectRejected(f, BackupValidationCode.unsafeEntryName);
        expect(File('${root.parent.path}/evil').existsSync(), isFalse);
      });
    }
    test('an overlong name is rejected', () async {
      final f = await build('long', extra: [('a' * 300, Uint8List.fromList([1]))]);
      await expectRejected(f, BackupValidationCode.unsafeEntryName);
    });
  });

  group('manifest', () {
    test('not JSON / not an object / empty / not UTF-8', () async {
      for (final raw in [
        utf8.encode('{not json'), utf8.encode('[1,2]'), <int>[], <int>[0xff, 0xfe, 0x00],
      ]) {
        final f = await build('mj', rawManifest: Uint8List.fromList(raw));
        // checksums.sha256 is recomputed by build(): ONLY the manifest is wrong.
        await expectRejected(f, BackupValidationCode.manifestMalformed);
      }
    });
    test('required fields', () async {
      for (final path in [
        ['format'], ['formatVersion'], ['backupId'], ['createdAt'], ['appVersion'],
        ['database'], ['database', 'entry'], ['database', 'sha256'],
        ['database', 'schemaVersion'], ['database', 'brainId'], ['database', 'tableCounts'],
      ]) {
        final f = await build('fld', editManifest: (m) {
          Map<String, dynamic> d = m;
          for (final k in path.sublist(0, path.length - 1)) {
            d = d[k] as Map<String, dynamic>;
          }
          d.remove(path.last);
        });
        await expectRejected(f, BackupValidationCode.manifestFieldMissing);
      }
    });
    test('unknown format name', () async {
      await expectRejected(await build('fn', editManifest: (m) => m['format'] = 'other'),
          BackupValidationCode.unsupportedFormat);
    });
    test('wrong tableCounts value type', () async {
      await expectRejected(
          await build('tc', editManifest: (m) => m['database']['tableCounts']['memories'] = '1'),
          BackupValidationCode.manifestMalformed);
    });
  });

  group('versions', () {
    test('unsupported backup format versions', () async {
      for (final v in [0, 2, 999]) {
        await expectRejected(await build('fv$v', editManifest: (m) => m['formatVersion'] = v),
            BackupValidationCode.unsupportedFormatVersion);
      }
    });
    test('unsupported schema versions', () async {
      for (final v in [0, -1, kLatestSupportedSchemaVersion + 1]) {
        await expectRejected(
            await build('sv$v', editManifest: (m) => m['database']['schemaVersion'] = v),
            BackupValidationCode.unsupportedSchemaVersion);
      }
    });
    test('manifest schema version that contradicts the database', () async {
      final r = await run(await build('lie', editManifest: (m) => m['database']['schemaVersion'] = 1));
      expect(r.isValid, isFalse);
    });
    test('supported versions are what the docs say', () {
      expect(kSupportedBackupFormatVersions, {1});
      expect(kLatestSupportedSchemaVersion, 2);
      expect(kRequiredTablesBySchemaVersion[2]!.length, 11);
    });
  });

  group('checksums', () {
    test('wrong database / manifest checksum', () async {
      await expectRejected(await build('c1', editSums: (s) => s[kDatabaseEntry] = '0' * 64),
          BackupValidationCode.checksumMismatch);
      await expectRejected(await build('c2', editSums: (s) => s[kManifestEntry] = 'f' * 64),
          BackupValidationCode.checksumMismatch);
    });
    test('absent entries in checksums.sha256', () async {
      await expectRejected(await build('c3', editSums: (s) => s.remove(kDatabaseEntry)),
          BackupValidationCode.checksumMissing);
      await expectRejected(await build('c4', editSums: (s) => s.remove(kManifestEntry)),
          BackupValidationCode.checksumMissing);
    });
    test('malformed checksums.sha256', () async {
      for (final raw in ['hello\n', '${'A' * 64}  manifest.json\n', '${'a' * 64}  ../brain.sqlite\n']) {
        await expectRejected(await build('cm', rawSums: Uint8List.fromList(utf8.encode(raw))),
            BackupValidationCode.checksumsMalformed);
      }
    });
    test('manifest sha256 / size disagree with the archive', () async {
      await expectRejected(
          await build('c5', editManifest: (m) => m['database']['sha256'] = '1' * 64),
          BackupValidationCode.checksumMismatch);
      await expectRejected(
          await build('c6', editManifest: (m) => m['database']['sizeBytes'] = 12345),
          BackupValidationCode.sizeMismatch);
    });
  });

  group('database', () {
    test('tampered database (hashes of the original kept)', () async {
      final bad = Uint8List.fromList(dbBytes)..[dbBytes.length ~/ 2] ^= 0xFF;
      await expectRejected(await build('tamper', dbAfterHashing: bad),
          BackupValidationCode.checksumMismatch);
    });
    test('truncated database entry', () async {
      final cut = Uint8List.fromList(dbBytes.sublist(0, dbBytes.length ~/ 2));
      await expectRejected(await build('dbcut', dbAfterHashing: cut),
          BackupValidationCode.sizeMismatch);
    });
    test('database is not SQLite although every hash matches', () async {
      final junk = Uint8List.fromList(utf8.encode('NOT A DATABASE ' * 500));
      await expectRejected(await build('junk', db: junk), BackupValidationCode.databaseInvalid);
    });
    test('WAL-mode header is refused', () async {
      final wal = Uint8List.fromList(dbBytes)..[18] = 2..[19] = 2;
      await expectRejected(await build('wal', db: wal), BackupValidationCode.databaseInvalid);
    });
    test('oversized database is refused before use', () async {
      final f = await build('big');
      final r = await run(f, maxDb: 1000);
      expect(r.code, BackupValidationCode.entryTooLarge);
    });
    test('missing required tables', () async {
      final tmp = File('${root.path}/mt.db');
      final db = sqlite3.open(tmp.path);
      db.execute('PRAGMA user_version = 2');
      db.execute('CREATE TABLE brain_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)');
      db.execute("INSERT INTO brain_meta VALUES('brain_id','${live.brainId}')");
      db.execute('CREATE TABLE schema_migrations(version INTEGER PRIMARY KEY)');
      db.dispose();
      final bytes = tmp.readAsBytesSync();
      final f = await build('mt', db: bytes, editManifest: (m) {
        m['database']['tableCounts'] = {'brain_meta': 1, 'schema_migrations': 0};
      });
      final r = await run(f);
      expect(r.code, BackupValidationCode.missingTables);
      expect(r.message, isNot(contains('SECRET')));
    });
    test('SQLite integrity failure', () async {
      final bad = Uint8List.fromList(dbBytes);
      // Damage the body of a b-tree page after the first one.
      final ps = ByteData.sublistView(bad).getUint16(16, Endian.big);
      final pageSize = ps == 1 ? 65536 : ps;
      for (var i = pageSize * 3 + 8; i < pageSize * 3 + 100 && i < bad.length; i++) {
        bad[i] ^= 0x5A;
      }
      final r = await run(await build('ic', db: bad));
      expect(r.isValid, isFalse);
      expect(
          [BackupValidationCode.integrityCheckFailed, BackupValidationCode.databaseInvalid,
           BackupValidationCode.tableCountMismatch, BackupValidationCode.missingTables],
          contains(r.code));
    });
    test('manifest row counts and brain id are checked against the database', () async {
      await expectRejected(
          await build('rc', editManifest: (m) => m['database']['tableCounts']['memories'] = 99),
          BackupValidationCode.tableCountMismatch);
      await expectRejected(
          await build('bid', editManifest: (m) => m['database']['brainId'] = 'e' * 32),
          BackupValidationCode.databaseMetadataMismatch);
    });
  });

  test('failure messages never contain database content', () async {
    final f = await build('leak', editManifest: (m) => m['database']['tableCounts']['memories'] = 99);
    final r = await run(f);
    expect(r.message, isNot(contains('SECRET')));
  });

  test('an unusable scratch directory yields a result, not an exception', () async {
    final f = await build('scr');
    final blocker = File('${root.path}/blocker')..writeAsStringSync('x');
    final r = await validator.validate(f, scratchDirectory: Directory('${blocker.path}/sub'));
    expect(r.isValid, isFalse);
  });
}
