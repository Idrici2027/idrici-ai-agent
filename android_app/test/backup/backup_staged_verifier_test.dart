import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_staged_verifier.dart';
import 'package:idrici_ai/backup/backup_staging.dart';
import 'package:idrici_ai/backup/backup_validator.dart';
import 'package:idrici_ai/brain/brain_migrations.dart';
import 'package:sqlite3/sqlite3.dart';

// Part 3C2-B2A — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The verification logic is exercised against real files and real SQLite by
// tools/check_staged_verifier.py (a transcription of backup_staged_verifier.dart).

late Directory _tmp;
var _n = 0;

/// Builds a database file with the REAL migrations up to [version].
/// [mutate] runs before the final VACUUM INTO (journal_mode=delete, single file).
Uint8List _dbBytes({int version = 2, void Function(Database)? mutate, int? userVersion}) {
  final src = '${_tmp.path}/src-${_n++}.sqlite';
  final out = '${_tmp.path}/out-${_n++}.sqlite';
  final db = sqlite3.open(src);
  for (final m in brainMigrations) {
    if (m.version > version) break;
    for (final s in m.statements) {
      db.execute(s);
    }
    db.execute('PRAGMA user_version = ${m.version}');
  }
  if (version >= 2) {
    db.execute("INSERT INTO projects(id,name) VALUES('p1','P')");
    db.execute("INSERT INTO memories(id,project_id,content) VALUES('m1','p1','SECRET-CONTENT')");
  }
  mutate?.call(db);
  if (userVersion != null) db.execute('PRAGMA user_version = $userVersion');
  db.execute('VACUUM INTO ?', [out]);
  db.dispose();
  return File(out).readAsBytesSync();
}

/// A session laid out exactly like a finished B1 session.
StagedBackup _session(Uint8List data, {int? version, String? sha, int? size}) {
  final dir = Directory('${_tmp.path}/$kStagedPrefix${_n++}')..createSync();
  File('${dir.path}/$kStagedDatabaseFileName').writeAsBytesSync(data);
  return StagedBackup(
    sessionId: 'x',
    sessionDirectory: dir.path,
    databasePath: '${dir.path}/$kStagedDatabaseFileName',
    backupId: 'b',
    brainId: 'brain',
    sourceSchemaVersion: version ?? 2,
    formatVersion: 1,
    databaseSha256: sha ?? sha256.convert(data).toString(),
    databaseSizeBytes: size ?? data.length,
    stagedAt: '2026-01-01T00:00:00.000Z',
  );
}

Future<StagedVerificationCode?> _code(StagedBackup s) async => (await const StagedDatabaseVerifier().verify(s)).code;

void main() {
  setUp(() => _tmp = Directory.systemTemp.createTempSync('staged-verify-test-'));
  tearDown(() {
    if (_tmp.existsSync()) _tmp.deleteSync(recursive: true);
  });

  test('opens and verifies a valid staged v2 database', () async {
    final r = await const StagedDatabaseVerifier().verify(_session(_dbBytes()));
    expect(r.isBasicVerified, isTrue);
    expect(r.report!.schemaVersion, 2);
    expect(r.report!.tablesChecked, 11);
    expect(r.report!.indexesChecked, 13);
    expect(r.report!.definitionsCompared, 24);
  });

  test('a valid v1 database passes and is not migrated', () async {
    final s = _session(_dbBytes(version: 1), version: 1);
    final before = File(s.databasePath).readAsBytesSync();
    final r = await const StagedDatabaseVerifier().verify(s);
    expect(r.isBasicVerified, isTrue);
    expect(File(s.databasePath).readAsBytesSync(), before);
  });

  test('missing staged database', () async {
    final s = _session(_dbBytes());
    File(s.databasePath).deleteSync();
    expect(await _code(s), StagedVerificationCode.databaseMissing);
  });

  test('directory instead of file is unreadable', () async {
    final s = _session(_dbBytes());
    File(s.databasePath).deleteSync();
    Directory(s.databasePath).createSync();
    expect(await _code(s), StagedVerificationCode.databaseUnreadable);
  });

  test('session not named staged-* is rejected', () async {
    final d = Directory('${_tmp.path}/other')..createSync();
    final data = _dbBytes();
    File('${d.path}/$kStagedDatabaseFileName').writeAsBytesSync(data);
    final s = StagedBackup(
      sessionId: 'x', sessionDirectory: d.path,
      databasePath: '${d.path}/$kStagedDatabaseFileName', backupId: 'b', brainId: 'i',
      sourceSchemaVersion: 2, formatVersion: 1,
      databaseSha256: sha256.convert(data).toString(),
      databaseSizeBytes: data.length, stagedAt: 't',
    );
    expect(await _code(s), StagedVerificationCode.invalidSession);
  });

  test('invalid / unreadable content is rejected', () async {
    final rnd = Uint8List.fromList(List.generate(8192, (i) => (i * 31 + 7) & 0xff));
    for (final data in [rnd, Uint8List(0), Uint8List(4096), _dbBytes().sublist(0, 99)]) {
      expect(await _code(_session(data)), StagedVerificationCode.databaseInvalid);
    }
  });

  test('file altered since staging is detected', () async {
    final data = _dbBytes();
    final altered = Uint8List.fromList(data)..[data.length - 1] ^= 1;
    expect(await _code(_session(altered, sha: sha256.convert(data).toString())),
        StagedVerificationCode.fileModified);
    expect(await _code(_session(data, size: data.length + 1)), StagedVerificationCode.fileModified);
  });

  test('SQLite integrity_check failure', () async {
    final data = _dbBytes(mutate: (db) {
      for (var i = 0; i < 300; i++) {
        db.execute("INSERT INTO memories(id,content) VALUES('big$i','${'X' * 50}')");
      }
    });
    // Overwrite the root page of an index with garbage (checksums stay consistent
    // because the session record is computed AFTER the damage).
    final tmp = File('${_tmp.path}/probe.sqlite')..writeAsBytesSync(data);
    final probe = sqlite3.open(tmp.path, mode: OpenMode.readOnly);
    final root = probe.select("SELECT rootpage FROM sqlite_master WHERE name = 'idx_memories_status_updated'").first['rootpage'] as int;
    probe.dispose();
    final ps = ByteData.sublistView(data).getUint16(16);
    final damaged = Uint8List.fromList(data);
    for (var i = 8; i < 72; i++) {
      damaged[(root - 1) * ps + i] = 0xff;
    }
    final r = await const StagedDatabaseVerifier().verify(_session(damaged));
    expect(r.isBasicVerified, isFalse);
    expect(r.code, StagedVerificationCode.integrityCheckFailed);
    expect(r.message, isNot(contains('SECRET')));
  });

  test('unsupported schema versions are rejected, never migrated', () async {
    for (final v in [0, 3, 99]) {
      final s = _session(_dbBytes(userVersion: v), version: v);
      final before = File(s.databasePath).readAsBytesSync();
      final r = await const StagedDatabaseVerifier().verify(s);
      expect(r.code, StagedVerificationCode.unsupportedSchemaVersion);
      expect(File(s.databasePath).readAsBytesSync(), before);
    }
  });

  test('schema version must equal the staging record', () async {
    expect(await _code(_session(_dbBytes(version: 1), version: 2)), StagedVerificationCode.schemaVersionMismatch);
    expect(await _code(_session(_dbBytes(), version: 1)), StagedVerificationCode.schemaVersionMismatch);
  });

  test('required tables present / missing', () async {
    expect(await _code(_session(_dbBytes())), isNull);
    final data = _dbBytes(mutate: (db) {
      db.execute('PRAGMA foreign_keys = OFF');
      db.execute('DROP TABLE skill_experiences');
    });
    final r = await const StagedDatabaseVerifier().verify(_session(data));
    expect(r.code, StagedVerificationCode.missingTables);
    expect(r.message, contains('skill_experiences'));
  });

  test('missing index and changed definition', () async {
    final noIdx = _dbBytes(mutate: (db) => db.execute('DROP INDEX idx_projects_status'));
    expect(await _code(_session(noIdx)), StagedVerificationCode.missingIndexes);
    final changed = _dbBytes(mutate: (db) {
      db.execute('PRAGMA writable_schema = ON');
      db.execute("UPDATE sqlite_master SET sql = replace(sql, 'CREATE UNIQUE INDEX idx_skills_name', 'CREATE INDEX idx_skills_name') WHERE name = 'idx_skills_name'");
      db.execute('PRAGMA writable_schema = OFF');
    });
    expect(await _code(_session(changed)), StagedVerificationCode.schemaStructureMismatch);
  });

  test('expected schema objects are derived from the real migrations', () {
    expect(expectedSchemaObjects(1).map((o) => o.name), ['schema_migrations', 'brain_meta']);
    final tables = expectedSchemaObjects(kLatestSupportedSchemaVersion).where((o) => o.type == 'table').map((o) => o.name).toSet();
    expect(tables, kRequiredTablesBySchemaVersion[kLatestSupportedSchemaVersion]);
  });

  test('the active database file and connection are unchanged', () async {
    final livePath = '${_tmp.path}/live.sqlite';
    final live = sqlite3.open(livePath);
    for (final m in brainMigrations) {
      for (final s in m.statements) {
        live.execute(s);
      }
      live.execute('PRAGMA user_version = ${m.version}');
    }
    live.execute("INSERT INTO projects(id,name) VALUES('live1','LIVE')");
    final bytesBefore = File(livePath).readAsBytesSync();
    final mtimeBefore = File(livePath).lastModifiedSync();
    final filesBefore = _tmp.listSync().map((e) => e.path).toSet();

    await const StagedDatabaseVerifier().verify(_session(_dbBytes()));
    await const StagedDatabaseVerifier().verify(_session(Uint8List(100)));

    expect(File(livePath).readAsBytesSync(), bytesBefore);
    expect(File(livePath).lastModifiedSync(), mtimeBefore);
    expect(live.select('PRAGMA user_version').first.values.first, kLatestSupportedSchemaVersion);
    expect(live.select('SELECT count(*) AS n FROM projects').first['n'], 1);
    live.execute("INSERT INTO projects(id,name) VALUES('live2','STILL-WRITABLE')");
    expect(live.select('SELECT count(*) AS n FROM projects').first['n'], 2);
    expect(filesBefore.every((p) => File(p).existsSync() || Directory(p).existsSync()), isTrue);
    live.dispose();
  });

  test('the staged file is not modified and no sibling files appear', () async {
    final s = _session(_dbBytes());
    final before = File(s.databasePath).readAsBytesSync();
    await const StagedDatabaseVerifier().verify(s);
    expect(File(s.databasePath).readAsBytesSync(), before);
    expect(Directory(s.sessionDirectory).listSync().map((e) => e.uri.pathSegments.last).toList(), [kStagedDatabaseFileName]);
  });
}
