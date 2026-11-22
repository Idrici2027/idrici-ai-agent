import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_brain_restore.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_staged_relationships.dart';
import 'package:idrici_ai/backup/backup_staged_verifier.dart';
import 'package:idrici_ai/backup/backup_staging.dart';
import 'package:idrici_ai/backup/backup_staging_workflow.dart';
import 'package:idrici_ai/backup/backup_validator.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_deletion_tombstones.dart';

// Part 3C2-B2B2 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The workflow logic is exercised against real files and real SQLite by
// tools/check_staging_workflow.py (a transcription of
// backup_staging_workflow.dart).

const _ts = '2026-03-04T05:06:07.089Z';

void _seed(BrainDatabase b) {
  final db = b.raw;
  db.execute("INSERT INTO projects(id,name,created_at,updated_at) VALUES('p1','P',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO memories(id,project_id,content,created_at,updated_at) VALUES('m1','p1','SECRET-CONTENT',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO knowledge(id,title,content,created_at,updated_at) VALUES('k1','T','SECRET-K',?,?)", [_ts, _ts]);
  db.execute("INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('k1','m1',?)", [_ts]);
}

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

/// Delegates to the real relationship verifier (reuse check) or, when
/// [override] is given, returns a canned result.
class _SpyVerifier implements StagedRelationshipVerifier {
  _SpyVerifier({this.override});
  final StagedRelationshipResult Function(StagedBackup)? override;
  final List<StagedBackup> seen = [];
  final List<StagedRelationshipBaseline?> baselines = [];
  @override
  StagedDatabaseVerifier get basicVerifier => const StagedDatabaseVerifier();
  @override
  Future<StagedRelationshipResult> verify(StagedBackup session,
      {StagedRelationshipBaseline? baseline}) {
    seen.add(session);
    baselines.add(baseline);
    if (override != null) return Future.value(override!(session));
    return const StagedRelationshipVerifier()
        .verify(session, baseline: baseline);
  }
}

String _digest(File f) => sha256.convert(f.readAsBytesSync()).toString();

Map<String, String> _state(Directory d) => {
      for (final e in d.listSync(recursive: true, followLinks: false))
        e.path.substring(d.path.length): e is File
            ? '${e.lengthSync()}:${e.lastModifiedSync().microsecondsSinceEpoch}:${_digest(e)}'
            : 'dir'
    };

void main() {
  late Directory root;
  late Directory liveDir;
  late Directory stagingRoot;
  late BrainDatabase live;
  late File goodArchive;
  late _SpyValidator spy;

  Future<File> makeBackup(BrainDatabase db, String sub) async {
    final r = await BackupEngine(
            database: db,
            destination: LocalDirectoryBackupDestination(
                Directory('${root.path}/$sub')))
        .createBackup();
    return File(r.location);
  }

  BackupStagingEngine newEngine({void Function(BackupStagingStage)? onStage}) =>
      BackupStagingEngine(
          stagingRoot: stagingRoot,
          liveDatabaseDirectory: liveDir,
          validator: spy,
          onStage: onStage);

  RestoreStagingWorkflow newWorkflow(
          {BackupStagingEngine? engine,
          StagedRelationshipVerifier? verifier,
          bool keepFailed = false}) =>
      RestoreStagingWorkflow(
          engine: engine ?? newEngine(),
          deletionApplier: BrainRestoreDeletionApplier(
              liveTombstones: BrainDeletionTombstoneLog(
                  store: InMemoryBrainDeletionTombstoneStore())),
          relationshipVerifier: verifier ?? const StagedRelationshipVerifier(),
          keepFailedSessions: keepFailed);

  List<Directory> stagedDirs() => stagingRoot.existsSync()
      ? stagingRoot
          .listSync()
          .whereType<Directory>()
          .where((d) => d.path.split(Platform.pathSeparator).last.startsWith(kStagedPrefix))
          .toList()
      : [];

  setUp(() async {
    root = Directory.systemTemp.createTempSync('idrici_workflow_');
    liveDir = Directory('${root.path}/brain')..createSync();
    stagingRoot = Directory('${root.path}/brain_restore_staging');
    live = BrainDatabase.openFile('${liveDir.path}/idrici_brain.db');
    _seed(live);
    goodArchive = await makeBackup(live, 'brain_backups');
    spy = _SpyValidator();
  });
  tearDown(() {
    live.close();
    root.deleteSync(recursive: true);
  });

  test('complete successful workflow reports every step and retains the database', () async {
    final r = await newWorkflow().stage(goodArchive);
    expect(r.isSuccess, isTrue, reason: r.failureMessage);
    expect(r.verified, isTrue);
    expect(r.activated, isFalse);
    expect(r.backupValidation, StagingStepStatus.passed);
    expect(r.extraction, StagingStepStatus.passed);
    expect(r.databaseOpening, StagingStepStatus.passed);
    expect(r.sqliteIntegrity, StagingStepStatus.passed);
    expect(r.schemaVersionCheck, StagingStepStatus.passed);
    expect(r.requiredTablesCheck, StagingStepStatus.passed);
    expect(r.relationships, StagingStepStatus.passed);
    expect(r.recordAccessibility, StagingStepStatus.passed);
    expect(r.schemaVersion, 2);
    expect(r.requiredTables.length, 11);
    expect(r.countsBaselineCompared, isTrue);
    expect(r.failedStep, isNull);
    expect(r.failureCode, isNull);
    expect(r.sessionId, isNotNull);
    expect(r.staged!.sessionId, r.sessionId);
    expect(File(r.stagedDatabasePath!).existsSync(), isTrue);
    expect(r.relationshipReport!.relationshipTypesChecked, 9);
    expect(r.resultRecordWritten, isTrue);
  });

  test('existing components are reused: validator once, verifier once on the staged session', () async {
    final verifier = _SpyVerifier();
    final r = await newWorkflow(verifier: verifier).stage(goodArchive);
    expect(r.isSuccess, isTrue);
    expect(spy.calls, 1);
    expect(verifier.seen.length, 1);
    expect(verifier.seen.single.sessionId, r.sessionId);
    expect(verifier.baselines.single, isNotNull);
    expect(verifier.baselines.single!.tableCounts['memories'], 1);
  });

  test('the result record and summary contain no record content', () async {
    final r = await newWorkflow().stage(goodArchive);
    final text = File('${r.staged!.sessionDirectory}/$kStagingResultFileName').readAsStringSync() + jsonEncode(r.toJson());
    expect(text.contains('SECRET'), isFalse);
    expect(text.contains('m1'), isFalse);
  });

  test('invalid backup: failed result, nothing created, later steps not run', () async {
    final junk = File('${root.path}/junk.idrici')..writeAsBytesSync(List.filled(500, 7));
    final r = await newWorkflow().stage(junk);
    expect(r.isSuccess, isFalse);
    expect(r.staged, isNull);
    expect(r.stagedDatabasePath, isNull);
    expect(r.sessionId, isNull);
    expect(r.backupValidation, StagingStepStatus.failed);
    expect(r.extraction, StagingStepStatus.notRun);
    expect(r.databaseOpening, StagingStepStatus.notRun);
    expect(r.relationships, StagingStepStatus.notRun);
    expect(r.failedStep, RestoreStagingStep.backupValidation);
    expect(r.failureCode, 'validationFailed');
    expect(r.validationCode, isNotNull);
    expect(stagedDirs(), isEmpty);
  });

  test('extraction failure: validation passed, extraction failed, no leftovers', () async {
    final eng = newEngine(onStage: (s) {
      if (s == BackupStagingStage.extracting) throw const FileSystemException('boom');
    });
    final r = await newWorkflow(engine: eng).stage(goodArchive);
    expect(r.isSuccess, isFalse);
    expect(r.backupValidation, StagingStepStatus.passed);
    expect(r.extraction, StagingStepStatus.failed);
    expect(r.failedStep, RestoreStagingStep.extraction);
    expect(r.databaseOpening, StagingStepStatus.notRun);
    expect(stagedDirs(), isEmpty);
  });

  test('database altered after extraction: verification fails, session is cleaned up', () async {
    final eng = newEngine(onStage: (s) {
      if (s == BackupStagingStage.done) {
        final f = File('${stagedDirs().single.path}/$kStagedDatabaseFileName');
        final b = f.readAsBytesSync();
        b[b.length - 1] ^= 0xFF;
        f.writeAsBytesSync(b);
      }
    });
    final r = await newWorkflow(engine: eng).stage(goodArchive);
    expect(r.isSuccess, isFalse);
    expect(r.verified, isFalse);
    expect(r.staged, isNull);
    expect(r.stagedDatabasePath, isNull);
    expect(r.backupValidation, StagingStepStatus.passed);
    expect(r.extraction, StagingStepStatus.passed);
    expect(r.databaseOpening, StagingStepStatus.failed);
    expect(r.sqliteIntegrity, StagingStepStatus.notRun);
    expect(r.basicCode, StagedVerificationCode.fileModified);
    expect(r.failedStep, RestoreStagingStep.databaseOpening);
    expect(r.cleanup, StagingCleanupStatus.removed);
    expect(stagedDirs(), isEmpty);
  });

  test('integrity failure is attributed to the integrity step', () async {
    final v = _SpyVerifier(
        override: (_) => const StagedRelationshipResult.basicFailed(
            basicCode: StagedVerificationCode.integrityCheckFailed,
            message: 'x'));
    final r = await newWorkflow(verifier: v).stage(goodArchive);
    expect(r.isSuccess, isFalse);
    expect(r.databaseOpening, StagingStepStatus.passed);
    expect(r.sqliteIntegrity, StagingStepStatus.failed);
    expect(r.schemaVersionCheck, StagingStepStatus.notRun);
    expect(r.requiredTablesCheck, StagingStepStatus.notRun);
    expect(r.relationships, StagingStepStatus.notRun);
    expect(r.failureCode, 'integrityCheckFailed');
    expect(stagedDirs(), isEmpty);
  });

  test('schema version and required-table failures are attributed correctly', () async {
    for (final (code, step) in [
      (StagedVerificationCode.unsupportedSchemaVersion, RestoreStagingStep.schemaVersion),
      (StagedVerificationCode.schemaVersionMismatch, RestoreStagingStep.schemaVersion),
      (StagedVerificationCode.missingTables, RestoreStagingStep.requiredTables),
      (StagedVerificationCode.schemaStructureMismatch, RestoreStagingStep.requiredTables),
    ]) {
      final v = _SpyVerifier(
          override: (_) => StagedRelationshipResult.basicFailed(
              basicCode: code, message: 'x'));
      final r = await newWorkflow(verifier: v).stage(goodArchive);
      expect(r.isSuccess, isFalse, reason: code.name);
      expect(r.failedStep, step, reason: code.name);
      expect(r.sqliteIntegrity, StagingStepStatus.passed);
    }
  });

  test('relationship failure: failed result, relationship codes listed, session removed', () async {
    final v = _SpyVerifier(
        override: (_) => const StagedRelationshipResult.failed(report: null, failures: [
              StagedRelationshipFailure(StagedRelationshipCode.orphanedRelationships, 'x'),
            ]));
    final r = await newWorkflow(verifier: v).stage(goodArchive);
    expect(r.isSuccess, isFalse);
    expect(r.databaseOpening, StagingStepStatus.passed);
    expect(r.requiredTablesCheck, StagingStepStatus.passed);
    expect(r.relationships, StagingStepStatus.failed);
    expect(r.failureCode, 'orphanedRelationships');
    expect(r.relationshipCodes, [StagedRelationshipCode.orphanedRelationships]);
    expect(r.cleanup, StagingCleanupStatus.removed);
    expect(r.staged, isNull);
    expect(stagedDirs(), isEmpty);
  });

  test('record accessibility failure is reported on its own step', () async {
    final v = _SpyVerifier(
        override: (_) => const StagedRelationshipResult.failed(report: null, failures: [
              StagedRelationshipFailure(StagedRelationshipCode.recordsInaccessible, 'x'),
            ]));
    final r = await newWorkflow(verifier: v).stage(goodArchive);
    expect(r.isSuccess, isFalse);
    expect(r.relationships, StagingStepStatus.passed);
    expect(r.recordAccessibility, StagingStepStatus.failed);
    expect(r.failedStep, RestoreStagingStep.recordAccessibility);
  });

  test('a verifier that throws yields a failed result, never success', () async {
    final v = _SpyVerifier(override: (_) => throw StateError('x'));
    final r = await newWorkflow(verifier: v).stage(goodArchive);
    expect(r.isSuccess, isFalse);
    expect(r.failureCode, 'internalError');
    expect(stagedDirs(), isEmpty);
  });

  test('keepFailedSessions keeps the files but still never hands the session out', () async {
    final v = _SpyVerifier(
        override: (_) => const StagedRelationshipResult.failed(report: null, failures: [
              StagedRelationshipFailure(StagedRelationshipCode.missingReferences, 'x'),
            ]));
    final r = await newWorkflow(verifier: v, keepFailed: true).stage(goodArchive);
    expect(r.isSuccess, isFalse);
    expect(r.cleanup, StagingCleanupStatus.kept);
    expect(r.staged, isNull);
    expect(stagedDirs().length, 1);
  });

  test('successful session is retained, listed, and survives a restart', () async {
    final r = await newWorkflow().stage(goodArchive);
    await newWorkflow().cleanupStaleTemporaryFiles();
    final again = newWorkflow();
    final listed = await again.listSessions();
    expect(listed.map((s) => s.sessionId), [r.sessionId]);
    expect(File(r.stagedDatabasePath!).existsSync(), isTrue);
  });

  test('multiple sessions are independent and never overwrite each other', () async {
    final w = newWorkflow();
    final results = await Future.wait([for (var i = 0; i < 3; i++) w.stage(goodArchive)]);
    expect(results.every((r) => r.isSuccess), isTrue);
    expect({for (final r in results) r.sessionId}.length, 3);
    expect({for (final r in results) r.stagedDatabasePath}.length, 3);
    final hashes = {for (final r in results) _digest(File(r.stagedDatabasePath!))};
    expect(hashes.length, 1); // same backup -> same bytes, in separate files
    expect(stagedDirs().length, 3);
  });

  test('a failed session does not disturb a successful one', () async {
    final ok = await newWorkflow().stage(goodArchive);
    final before = _digest(File(ok.stagedDatabasePath!));
    final junk = File('${root.path}/junk.idrici')..writeAsBytesSync(List.filled(500, 7));
    final bad = await newWorkflow().stage(junk);
    expect(bad.isSuccess, isFalse);
    expect(_digest(File(ok.stagedDatabasePath!)), before);
    expect((await newWorkflow().listSessions()).length, 1);
  });

  test('inspectSession re-verifies the database on disk', () async {
    final w = newWorkflow();
    final r = await w.stage(goodArchive);
    final i = await w.inspectSession(r.sessionId!);
    expect(i, isNotNull);
    expect(i!.isVerified, isTrue);
    expect(i.recordedSuccess, isTrue);
    expect(i.activated, isFalse);
    expect(await w.inspectSession('does-not-exist'), isNull);
    expect(await w.inspectSession('../x'), isNull);
    expect(await w.inspectSession(''), isNull);
  });

  test('inspectSession does not trust the recorded result', () async {
    final w = newWorkflow();
    final r = await w.stage(goodArchive);
    final f = File(r.stagedDatabasePath!);
    final b = f.readAsBytesSync();
    b[b.length - 1] ^= 0xFF;
    f.writeAsBytesSync(b);
    final i = await w.inspectSession(r.sessionId!);
    expect(i!.recordedSuccess, isTrue);
    expect(i.isVerified, isFalse);
  });

  test('explicit cleanup removes only the named session', () async {
    final w = newWorkflow();
    final a = await w.stage(goodArchive);
    final b = await w.stage(goodArchive);
    expect(await w.cleanupSession(a.sessionId!), isTrue);
    expect(Directory(a.staged!.sessionDirectory).existsSync(), isFalse);
    expect(File(b.stagedDatabasePath!).existsSync(), isTrue);
    expect(await w.cleanupSession(a.sessionId!), isFalse);
    expect(await w.cleanupSession('../brain'), isFalse);
    expect(liveDir.existsSync(), isTrue);
  });

  test('a damaged session (no metadata) can still be cleaned up explicitly', () async {
    final w = newWorkflow();
    final r = await w.stage(goodArchive);
    File('${r.staged!.sessionDirectory}/$kStagingSessionFileName').deleteSync();
    expect(await w.listSessions(), isEmpty);
    expect(await w.cleanupSession(r.sessionId!), isTrue);
    expect(stagedDirs(), isEmpty);
  });

  test('the live database is untouched and never activated', () async {
    final before = _state(liveDir);
    final liveBytes = File('${liveDir.path}/idrici_brain.db').readAsBytesSync();
    final w = newWorkflow();
    final ok = await w.stage(goodArchive);
    final bad = await w.stage(File('${root.path}/missing.idrici'));
    await w.inspectSession(ok.sessionId!);
    await w.cleanupSession(ok.sessionId!);
    expect(bad.isSuccess, isFalse);
    expect(_state(liveDir), before);
    expect(File('${liveDir.path}/idrici_brain.db').readAsBytesSync(), liveBytes);
    expect(live.raw.select('SELECT COUNT(*) AS n FROM memories').first['n'], 1);
    expect(ok.activated, isFalse);
    expect(ok.staged!.activated, isFalse);
    expect(ok.stagedDatabasePath!.startsWith(liveDir.path), isFalse);
  });

  test('the source archive is unchanged', () async {
    final before = _digest(goodArchive);
    await newWorkflow().stage(goodArchive);
    expect(_digest(goodArchive), before);
  });

  test('workflow source never reaches the live database or activation', () {
    final src = File('lib/backup/backup_staging_workflow.dart')
        .readAsLinesSync()
        .where((l) => !l.trimLeft().startsWith('//'))
        .join('\n');
    expect(src.contains("import '../brain/"), isFalse);
    expect(src.contains('BrainDatabase'), isFalse);
    expect(src.contains('BrainStorage'), isFalse);
    expect(RegExp(r'\bactivate\w*\(').hasMatch(src), isFalse);
  });
}
