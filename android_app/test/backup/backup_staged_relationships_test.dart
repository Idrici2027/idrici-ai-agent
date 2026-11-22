import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_staged_relationships.dart';
import 'package:idrici_ai/backup/backup_staged_verifier.dart';
import 'package:idrici_ai/backup/backup_staging.dart';
import 'package:idrici_ai/brain/brain_migrations.dart';
import 'package:sqlite3/sqlite3.dart';

// Part 3C2-B2B1 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The verification logic is exercised against real files and real SQLite by
// tools/check_staged_relationships.py (a transcription of
// backup_staged_relationships.dart).

late Directory _tmp;
var _n = 0;
const _ts = '2026-03-04T05:06:07.089Z';

/// Real migrations + data in every relationship type; [mutate] runs before the
/// final VACUUM INTO (single-file journal_mode=delete database).
Uint8List _dbBytes({void Function(Database)? mutate, int version = 2}) {
  final src = '${_tmp.path}/src-${_n++}.sqlite';
  final out = '${_tmp.path}/out-${_n++}.sqlite';
  final db = sqlite3.open(src);
  db.execute('PRAGMA foreign_keys = ON');
  for (final m in brainMigrations) {
    if (m.version > version) break;
    for (final s in m.statements) {
      db.execute(s);
    }
    db.execute('PRAGMA user_version = ${m.version}');
  }
  if (version >= 2) {
    db.execute("INSERT INTO projects(id,name,created_at,updated_at) VALUES('p1','P','$_ts','$_ts')");
    db.execute("INSERT INTO tasks(id,project_id,title,created_at,updated_at) VALUES('t1','p1','T','$_ts','$_ts')");
    for (var i = 0; i < 3; i++) {
      db.execute("INSERT INTO memories(id,project_id,content,created_at,updated_at) VALUES('m$i','p1','SECRET-$i','$_ts','$_ts')");
      db.execute("INSERT INTO knowledge(id,title,content,created_at,updated_at) VALUES('k$i','T','C','$_ts','$_ts')");
      db.execute("INSERT INTO experiences(id,project_id,task_id,title,content,created_at,updated_at) VALUES('e$i','p1','t1','T','C','$_ts','$_ts')");
      db.execute("INSERT INTO skills(id,name,created_at,updated_at) VALUES('s$i','skill$i','$_ts','$_ts')");
      db.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('k$i','m$i','$_ts')");
      db.execute("INSERT INTO skill_knowledge(skill_id,knowledge_id,created_at) VALUES('s$i','k$i','$_ts')");
      db.execute("INSERT INTO skill_experiences(skill_id,experience_id,created_at) VALUES('s$i','e$i','$_ts')");
    }
  }
  mutate?.call(db);
  db.execute('VACUUM INTO ?', [out]);
  db.dispose();
  return File(out).readAsBytesSync();
}

void _fkOff(Database db, List<String> sql) {
  db.execute('PRAGMA foreign_keys = OFF');
  for (final s in sql) {
    db.execute(s);
  }
}

StagedBackup _session(Uint8List data, {int version = 2}) {
  final dir = Directory('${_tmp.path}/$kStagedPrefix${_n++}')..createSync();
  File('${dir.path}/$kStagedDatabaseFileName').writeAsBytesSync(data);
  return StagedBackup(
    sessionId: 'x',
    sessionDirectory: dir.path,
    databasePath: '${dir.path}/$kStagedDatabaseFileName',
    backupId: 'b',
    brainId: 'brain',
    sourceSchemaVersion: version,
    formatVersion: 1,
    databaseSha256: sha256.convert(data).toString(),
    databaseSizeBytes: data.length,
    stagedAt: '2026-01-01T00:00:00.000Z',
  );
}

Future<StagedRelationshipResult> _run(Uint8List d,
        {StagedRelationshipBaseline? baseline, int version = 2}) =>
    const StagedRelationshipVerifier()
        .verify(_session(d, version: version), baseline: baseline);

StagedRelationshipBaseline _baseline(Uint8List data) {
  final p = '${_tmp.path}/bl-${_n++}.sqlite';
  File(p).writeAsBytesSync(data);
  final db = sqlite3.open(p, mode: OpenMode.readOnly);
  try {
    return StagedRelationshipVerifier.captureBaseline(db);
  } finally {
    db.dispose();
  }
}

List<StagedRelationshipCode> _codes(StagedRelationshipResult r) =>
    r.failures.map((f) => f.code).toList();

void main() {
  setUp(() => _tmp = Directory.systemTemp.createTempSync('staged-rel-test-'));
  tearDown(() {
    if (_tmp.existsSync()) _tmp.deleteSync(recursive: true);
  });

  test('valid database: 9 relationship types, no violations', () async {
    final r = await _run(_dbBytes());
    expect(r.isRelationshipVerified, isTrue);
    final rep = r.report!;
    expect(rep.relationshipTypesChecked, 9);
    expect(rep.missingReferenceCount, 0);
    expect(rep.orphanedRelationshipCount, 0);
    expect(rep.foreignKeys.supported, isTrue);
    expect(rep.foreignKeys.violations, 0);
    expect(rep.accessibility.every((a) => a.inaccessibleRows == 0), isTrue);
    expect(rep.baselineCompared, isFalse);
  });

  test('v1 database: relationships not applicable, still passes', () async {
    final r = await _run(_dbBytes(version: 1), version: 1);
    expect(r.isRelationshipVerified, isTrue);
    expect(r.report!.relationshipsApplicable, isFalse);
  });

  test('missing referenced record (memory -> project)', () async {
    final r = await _run(_dbBytes(mutate: (db) => _fkOff(db, [
          "INSERT INTO memories(id,project_id,content,created_at,updated_at) VALUES('mx','ghost','C','$_ts','$_ts')",
        ])));
    expect(r.isRelationshipVerified, isFalse);
    expect(_codes(r), contains(StagedRelationshipCode.missingReferences));
    expect(r.report!.missingReferenceCount, 1);
  });

  test('orphaned link rows in each link table', () async {
    for (final sql in [
      "INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('ghost','m0','$_ts')",
      "INSERT INTO skill_knowledge(skill_id,knowledge_id,created_at) VALUES('s0','ghost','$_ts')",
      "INSERT INTO skill_experiences(skill_id,experience_id,created_at) VALUES('ghost','e0','$_ts')",
    ]) {
      final r = await _run(_dbBytes(mutate: (db) => _fkOff(db, [sql])));
      expect(_codes(r), contains(StagedRelationshipCode.orphanedRelationships));
      expect(r.report!.orphanedRelationshipCount, 1);
    }
  });

  test('foreign_key_check catches a violation outside the entity edges', () async {
    final r = await _run(_dbBytes(mutate: (db) => _fkOff(db, [
          "INSERT INTO tasks(id,project_id,title,created_at,updated_at) VALUES('tx','ghost','T','$_ts','$_ts')",
        ])));
    expect(_codes(r), [StagedRelationshipCode.foreignKeyCheckFailed]);
    expect(r.report!.foreignKeys.violationsByTable, {'tasks': 1});
  });

  test('invalid metadata / timestamp makes records inaccessible', () async {
    final r = await _run(_dbBytes(mutate: (db) {
      db.execute('PRAGMA ignore_check_constraints = ON');
      db.execute("UPDATE memories SET metadata = '{not json' WHERE id='m0'");
      db.execute("UPDATE knowledge SET created_at = 'not-a-date' WHERE id='k0'");
    }));
    expect(_codes(r), [StagedRelationshipCode.recordsInaccessible]);
  });

  test('record ID preservation: changed id with unchanged counts', () async {
    final base = _baseline(_dbBytes());
    final r = await _run(
        _dbBytes(mutate: (db) => _fkOff(db, [
              "UPDATE memories SET id='renamed' WHERE id='m0'",
              "UPDATE knowledge_memories SET memory_id='renamed' WHERE memory_id='m0'",
            ])),
        baseline: base);
    expect(_codes(r), [StagedRelationshipCode.recordIdsChanged]);
  });

  test('identical database matches its baseline', () async {
    final data = _dbBytes();
    final r = await _run(data, baseline: _baseline(data));
    expect(r.isRelationshipVerified, isTrue);
    expect(r.report!.baselineCompared, isTrue);
  });

  test('relationship / table count preservation', () async {
    final base = _baseline(_dbBytes());
    final r = await _run(
        _dbBytes(mutate: (db) =>
            db.execute("DELETE FROM knowledge_memories WHERE knowledge_id='k0'")),
        baseline: base);
    expect(_codes(r), contains(StagedRelationshipCode.countsChanged));
    expect(r.failures.first.message, contains('knowledge_memories'));
  });

  test('failure reporting lists every failure and no record content', () async {
    final r = await _run(_dbBytes(mutate: (db) => _fkOff(db, [
          "INSERT INTO memories(id,project_id,content,created_at,updated_at) VALUES('mx','ghost','SECRET-X','$_ts','$_ts')",
          "INSERT INTO skill_knowledge(skill_id,knowledge_id,created_at) VALUES('ghost','k0','$_ts')",
        ])));
    expect(_codes(r), [
      StagedRelationshipCode.missingReferences,
      StagedRelationshipCode.orphanedRelationships,
      StagedRelationshipCode.foreignKeyCheckFailed,
    ]);
    final text = r.failures.map((f) => f.message).join(' ');
    expect(text, isNot(contains('SECRET')));
    expect(text, isNot(contains('ghost')));
  });

  test('basic verification failure is reported, not relationship success', () async {
    final r = await _run(Uint8List.fromList(List.filled(8192, 7)));
    expect(r.isRelationshipVerified, isFalse);
    expect(r.code, StagedRelationshipCode.basicVerificationFailed);
    expect(r.basicCode, StagedVerificationCode.databaseInvalid);
    expect(r.report, isNull);
  });

  test('staged file is not modified and no sidecar files appear', () async {
    final s = _session(_dbBytes());
    final before = File(s.databasePath).readAsBytesSync();
    await const StagedRelationshipVerifier().verify(s);
    expect(File(s.databasePath).readAsBytesSync(), before);
    expect(Directory(s.sessionDirectory).listSync().length, 1);
  });
}
