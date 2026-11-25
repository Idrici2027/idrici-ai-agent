import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_journal.dart';
import 'package:idrici_ai/backup/backup_activation_journal_store.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_brain_restore.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_live_snapshot.dart';
import 'package:idrici_ai/backup/backup_preflight_foundation.dart';
import 'package:idrici_ai/backup/backup_restore_preflight.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';
import 'package:idrici_ai/backup/backup_staging.dart';
import 'package:idrici_ai/backup/backup_staging_workflow.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_deletion_tombstones.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';

// Part 3C3-B2-2A — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The same scenarios run against real files and a real SQLite live database in
// tools/check_preflight_foundation.py (a transcription of
// backup_preflight_foundation.dart on top of the existing transcriptions).
// Everything here is read-only evidence gathering: no scenario activates,
// replaces or rolls back anything. Fixture mutations (deleting a staged file,
// rewriting a metadata file, creating a link) are SETUP done by the test, never
// by the foundation.

const _t0 = '2026-03-04T05:06:07.089Z';
const _t1 = '2026-03-04T05:06:08.000Z';
const _t2 = '2026-03-04T05:06:09Z';
const _t3 = '2026-03-04T05:06:10Z';
const _t4 = '2026-03-04T05:06:11Z';
const _ts = '2026-03-04T05:06:07.089Z';

String _digest(File f) => sha256.convert(f.readAsBytesSync()).toString();

void main() {
  late Directory root;
  late Directory outside;
  late Directory liveDir;
  late Directory stagingRoot;
  late Directory snapshotRoot;
  late BrainStorage storage;
  late BrainDatabase live;
  late String session;

  RestoreStagingWorkflow newWorkflow() => RestoreStagingWorkflow(
      engine: BackupStagingEngine(
          stagingRoot: stagingRoot, liveDatabaseDirectory: liveDir),
      deletionApplier: BrainRestoreDeletionApplier(
          liveTombstones: BrainDeletionTombstoneLog(
              store: InMemoryBrainDeletionTombstoneStore())));
  LiveDatabaseSnapshotEngine newSnapshots({Directory? liveDirectory}) =>
      LiveDatabaseSnapshotEngine(
        snapshotRoot: snapshotRoot,
        liveDatabaseDirectory: liveDirectory ?? liveDir,
        stagingRoot: stagingRoot,
      );
  RestoreTransactionStore newTxStore() =>
      RestoreTransactionStore(root: snapshotRoot);
  ActivationJournalStore newJournals() =>
      ActivationJournalStore(transactions: newTxStore());
  PreflightFoundation newFoundation({Directory? liveDirectory}) =>
      PreflightFoundation(
        transactions: newTxStore(),
        journals: newJournals(),
        snapshots: newSnapshots(liveDirectory: liveDirectory),
        stagingRoot: stagingRoot,
        storage: storage,
      );

  Future<String> prepareTransaction() async {
    final r = await RestoreTransactionPreparer(
      preflight: RestorePreflight(workflow: newWorkflow(), storage: storage),
      snapshots: newSnapshots(),
      store: newTxStore(),
      storage: storage,
    ).prepare(session);
    expect(r.isSuccess, isTrue, reason: r.message);
    return r.record!.transactionId;
  }

  String txnDir(String id) => '${snapshotRoot.path}/$kTransactionPrefix$id';
  File recordFile(String id) =>
      File('${txnDir(id)}/$kTransactionRecordFileName');
  File journalFile(String id) =>
      File('${txnDir(id)}/$kActivationJournalFileName');
  File snapshotFile(String id) => File('${txnDir(id)}/$kLiveSnapshotFileName');
  File snapshotMeta(String id) =>
      File('${txnDir(id)}/$kLiveSnapshotMetadataFileName');
  String sessionDir() => '${stagingRoot.path}/$kStagedPrefix$session';
  File stagedFile() => File('${sessionDir()}/$kStagedDatabaseFileName');
  File stagedMeta() => File('${sessionDir()}/$kStagingSessionFileName');

  Future<RestoreTransactionRecord> recordOf(String id) async {
    final r = await newTxStore().read(id);
    expect(r.record, isNotNull);
    return r.record!;
  }

  Map<String, String> treeDigest(Directory d) {
    final out = <String, String>{};
    for (final e in d.listSync(recursive: true, followLinks: false)) {
      if (e is File) out[e.path.substring(d.path.length)] = _digest(e);
    }
    return out;
  }

  void rewriteJson(File f, void Function(Map<String, dynamic>) edit) {
    final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    edit(m);
    f.writeAsStringSync(jsonEncode(m));
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('idrici_foundation_');
    outside = Directory('${root.path}/elsewhere')..createSync();
    liveDir = Directory('${root.path}/brain');
    stagingRoot = Directory('${root.path}/brain_restore_staging');
    snapshotRoot = Directory('${root.path}/$kSnapshotRootDirectoryName');
    storage = BrainStorage(
        provider: InternalBrainLocationProvider(baseDirectory: () async => root));
    await storage.initialize();
    live = storage.database;
    live.raw.execute(
        "INSERT INTO memories(id,content,created_at,updated_at) VALUES('m1','SECRET-CONTENT',?,?)",
        [_ts, _ts]);
    final b = await BackupEngine(
            database: live,
            destination: LocalDirectoryBackupDestination(
                Directory('${root.path}/brain_backups')))
        .createBackup();
    final staged = await newWorkflow().stage(File(b.location));
    expect(staged.isSuccess, isTrue, reason: staged.failureMessage);
    session = staged.sessionId!;
  });
  tearDown(() {
    storage.close();
    root.deleteSync(recursive: true);
  });

  // ------------------------------------------------------------------- A
  group('transaction metadata', () {
    test('valid transaction metadata (no journal yet) passes', () async {
      final id = await prepareTransaction();
      final r = await newFoundation().checkTransactionMetadata(id);
      expect(r.isPassed, isTrue, reason: '${r.code}');
      expect(r.record!.transactionId, id);
      expect(r.journalPresent, isFalse);
      expect(r.journalState, isNull);
      expect(r.modifiedAnything, isFalse);
    });

    test('valid metadata with a prepared journal passes', () async {
      final id = await prepareTransaction();
      await newJournals().create(id, createdAt: _t0);
      final r = await newFoundation().checkTransactionMetadata(id);
      expect(r.isPassed, isTrue, reason: '${r.code}');
      expect(r.journalPresent, isTrue);
      expect(r.journalState, ActivationJournalState.prepared);
    });

    test('missing transaction metadata is reported', () async {
      final id = await prepareTransaction();
      recordFile(id).deleteSync();
      final r = await newFoundation().checkTransactionMetadata(id);
      expect(r.code, PreflightFoundationCode.transactionMetadataMissing);
      expect(r.record, isNull);
    });

    test('an unknown transaction is reported as missing metadata', () async {
      await prepareTransaction();
      final r = await newFoundation().checkTransactionMetadata('txn-unknown');
      expect(r.code, PreflightFoundationCode.transactionMetadataMissing);
    });

    test('malformed transaction metadata is invalid', () async {
      final id = await prepareTransaction();
      recordFile(id).writeAsStringSync('{"not":"a record"}');
      final r = await newFoundation().checkTransactionMetadata(id);
      expect(r.code, PreflightFoundationCode.transactionMetadataInvalid);
    });

    test('invalid transaction ids are refused before any path is built',
        () async {
      for (final bad in ['', '../x', 'a/b', '..', 'a b', 'x' * 65, 'a\u0000b']) {
        final r = await newFoundation().checkTransactionMetadata(bad);
        expect(r.code, PreflightFoundationCode.invalidTransactionId,
            reason: bad);
      }
    });

    test('a transaction directory that is a link is not followed', () async {
      final id = await prepareTransaction();
      final real = Directory(txnDir(id));
      final moved = Directory('${outside.path}/moved')..createSync();
      for (final e in real.listSync()) {
        File(e.path).copySync('${moved.path}/${e.path.split('/').last}');
      }
      real.deleteSync(recursive: true);
      Link(real.path).createSync(moved.path);
      final r = await newFoundation().checkTransactionMetadata(id);
      expect(r.code, PreflightFoundationCode.transactionPathUnsafe);
    });

    test('journal states that do not permit preflight are detected', () async {
      final id = await prepareTransaction();
      final js = newJournals();
      await js.create(id, createdAt: _t0);

      await js.advance(id, ActivationJournalState.activationStarted, at: _t1);
      var r = await newFoundation().checkTransactionMetadata(id);
      expect(r.code, PreflightFoundationCode.transactionStateNotPermitted);
      expect(r.journalState, ActivationJournalState.activationStarted);

      await js.advance(id, ActivationJournalState.activated, at: _t2);
      r = await newFoundation().checkTransactionMetadata(id);
      expect(r.code, PreflightFoundationCode.transactionCompleted);

      await js.advance(id, ActivationJournalState.rollbackStarted, at: _t3);
      r = await newFoundation().checkTransactionMetadata(id);
      expect(r.code, PreflightFoundationCode.transactionStateNotPermitted);

      await js.advance(id, ActivationJournalState.rolledBack, at: _t4);
      r = await newFoundation().checkTransactionMetadata(id);
      expect(r.code, PreflightFoundationCode.transactionClosed);
      // The record is still reported so the caller can see what was found.
      expect(r.record, isNotNull);
    });

    test('a journal that names another session is inconsistent', () async {
      final id = await prepareTransaction();
      await newJournals().create(id, createdAt: _t0);
      rewriteJson(journalFile(id),
          (m) => m['stagingSessionId'] = 'some-other-session');
      final r = await newFoundation().checkTransactionMetadata(id);
      expect(r.code, PreflightFoundationCode.journalInconsistent);
    });

    test('a journal that names another transaction is inconsistent', () async {
      final id = await prepareTransaction();
      await newJournals().create(id, createdAt: _t0);
      rewriteJson(journalFile(id), (m) => m['transactionId'] = 'txn-other');
      final r = await newFoundation().checkTransactionMetadata(id);
      expect(r.code, PreflightFoundationCode.journalInconsistent);
    });

    test('a corrupted journal is invalid and is not reset', () async {
      final id = await prepareTransaction();
      await newJournals().create(id, createdAt: _t0);
      journalFile(id).writeAsStringSync('{"x":1}');
      final r = await newFoundation().checkTransactionMetadata(id);
      expect(r.code, PreflightFoundationCode.journalInvalid);
      expect(journalFile(id).readAsStringSync(), '{"x":1}');
    });
  });

  // ------------------------------------------------------------------- B
  group('staging file', () {
    test('an existing, readable staged file passes', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final r = await newFoundation().checkStagingFile(rec);
      expect(r.isPassed, isTrue, reason: '${r.code}');
      expect(r.stagedDatabasePath, stagedFile().path);
      expect(r.stagedSizeBytes, stagedFile().lengthSync());
    });

    test('a missing staged file is reported', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      stagedFile().deleteSync();
      final r = await newFoundation().checkStagingFile(rec);
      expect(r.code, PreflightFoundationCode.stagedFileMissing);
    });

    test('a staged file that cannot be read is reported', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      stagedFile().writeAsBytesSync([1, 2, 3]);
      final r = await newFoundation().checkStagingFile(rec);
      expect(r.code, PreflightFoundationCode.stagedFileUnreadable);
    });

    test('a path outside the approved staging directory is unauthorized',
        () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final stray = File('${outside.path}/brain-staged.sqlite')
        ..writeAsBytesSync(stagedFile().readAsBytesSync());
      final r = await newFoundation()
          .checkStagingFile(rec, candidatePath: stray.path);
      expect(r.code, PreflightFoundationCode.stagingPathUnauthorized);
    });

    test('a traversal path is unauthorized even when it ends in the right file',
        () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final sneaky = '${sessionDir()}/../$kStagedPrefix$session/'
          '$kStagedDatabaseFileName';
      final r = await newFoundation()
          .checkStagingFile(rec, candidatePath: sneaky);
      expect(r.code, PreflightFoundationCode.stagingPathUnauthorized);
      final escape = '${stagingRoot.path}/../elsewhere/x.sqlite';
      final r2 = await newFoundation()
          .checkStagingFile(rec, candidatePath: escape);
      expect(r2.code, PreflightFoundationCode.stagingPathUnauthorized);
    });

    test('another session\'s file inside the root is unauthorized', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final other = Directory('${stagingRoot.path}/${kStagedPrefix}other')
        ..createSync();
      final f = File('${other.path}/$kStagedDatabaseFileName')
        ..writeAsBytesSync(stagedFile().readAsBytesSync());
      final r = await newFoundation()
          .checkStagingFile(rec, candidatePath: f.path);
      expect(r.code, PreflightFoundationCode.stagingPathUnauthorized);
    });

    test('a staged file that is a symbolic link is not followed', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final real = File('${outside.path}/real.sqlite')
        ..writeAsBytesSync(stagedFile().readAsBytesSync());
      stagedFile().deleteSync();
      Link(stagedFile().path).createSync(real.path);
      final r = await newFoundation().checkStagingFile(rec);
      expect(r.code, PreflightFoundationCode.stagingPathUnauthorized);
    });

    test('a session directory that is a symbolic link is not followed',
        () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final moved = Directory('${outside.path}/moved');
      Directory(sessionDir()).renameSync(moved.path);
      Link(sessionDir()).createSync(moved.path);
      final r = await newFoundation().checkStagingFile(rec);
      expect(r.code, PreflightFoundationCode.stagingPathUnauthorized);
    });

    test('missing and mismatching staging metadata are reported', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final text = stagedMeta().readAsStringSync();
      rewriteJson(stagedMeta(), (m) => m['databaseSizeBytes'] = 1);
      var r = await newFoundation().checkStagingFile(rec);
      expect(r.code, PreflightFoundationCode.stagingMetadataMismatch);
      stagedMeta().writeAsStringSync('not json');
      r = await newFoundation().checkStagingFile(rec);
      expect(r.code, PreflightFoundationCode.stagingMetadataInvalid);
      stagedMeta().deleteSync();
      r = await newFoundation().checkStagingFile(rec);
      expect(r.code, PreflightFoundationCode.stagingMetadataMissing);
      expect(text.isNotEmpty, isTrue);
    });

    test('the staging metadata is only read, never modified', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final before = treeDigest(stagingRoot);
      await newFoundation().checkStagingFile(rec);
      expect(treeDigest(stagingRoot), before);
    });
  });

  // ------------------------------------------------------------------- C
  group('safety snapshot', () {
    test('an existing snapshot with matching metadata passes', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final r = await newFoundation().checkSafetySnapshot(rec);
      expect(r.isPassed, isTrue, reason: '${r.code}');
      expect(r.snapshotPath, snapshotFile(id).path);
      expect(r.snapshotSizeBytes, rec.snapshotSizeBytes);
    });

    test('a missing snapshot is reported', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      snapshotFile(id).deleteSync();
      var r = await newFoundation().checkSafetySnapshot(rec);
      expect(r.code, PreflightFoundationCode.snapshotMissing);
      Directory(txnDir(id)).deleteSync(recursive: true);
      r = await newFoundation().checkSafetySnapshot(rec);
      expect(r.code, PreflightFoundationCode.snapshotMissing);
    });

    test('missing and invalid snapshot metadata are reported', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final keep = snapshotMeta(id).readAsStringSync();
      snapshotMeta(id).writeAsStringSync('garbage');
      var r = await newFoundation().checkSafetySnapshot(rec);
      expect(r.code, PreflightFoundationCode.snapshotMetadataInvalid);
      snapshotMeta(id).deleteSync();
      r = await newFoundation().checkSafetySnapshot(rec);
      expect(r.code, PreflightFoundationCode.snapshotMetadataMissing);
      snapshotMeta(id).writeAsStringSync(keep);
      r = await newFoundation().checkSafetySnapshot(rec);
      expect(r.isPassed, isTrue);
    });

    test('snapshot metadata of another transaction is a mismatch', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      rewriteJson(snapshotMeta(id), (m) => m['transactionId'] = 'txn-other');
      final r = await newFoundation().checkSafetySnapshot(rec);
      expect(r.code, PreflightFoundationCode.snapshotTransactionMismatch);
    });

    test('a snapshot taken for another staging session is a mismatch',
        () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      rewriteJson(snapshotMeta(id), (m) => m['stagingSessionId'] = 'other-ses');
      final r = await newFoundation().checkSafetySnapshot(rec);
      expect(r.code, PreflightFoundationCode.snapshotSessionMismatch);
    });

    test('a snapshot that disagrees with the record is reported', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      rewriteJson(snapshotMeta(id), (m) => m['liveDatabaseFileName'] = 'x.db');
      final r = await newFoundation().checkSafetySnapshot(rec);
      expect(r.code, PreflightFoundationCode.snapshotRecordMismatch);
    });

    test('a snapshot file that is a symbolic link is not followed', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final real = File('${outside.path}/real-snapshot.sqlite')
        ..writeAsBytesSync(snapshotFile(id).readAsBytesSync());
      snapshotFile(id).deleteSync();
      Link(snapshotFile(id).path).createSync(real.path);
      final r = await newFoundation().checkSafetySnapshot(rec);
      expect(r.code, PreflightFoundationCode.snapshotPathUnauthorized);
    });

    test('the snapshot directory is never modified', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final before = treeDigest(snapshotRoot);
      await newFoundation().checkSafetySnapshot(rec);
      expect(treeDigest(snapshotRoot), before);
    });
  });

  // ------------------------------------------------------------------- D
  group('live database identification', () {
    test('the live database is identified through the storage', () async {
      final r = await newFoundation().identifyLiveDatabase();
      expect(r.isPassed, isTrue, reason: '${r.code}');
      final i = r.identification!;
      expect(i.path, live.path);
      expect(i.fileName, InternalBrainLocationProvider.fileName);
      expect(i.sizeBytes, File(live.path!).lengthSync());
      expect(DateTime.parse(i.modifiedAtUtc).isUtc, isTrue);
    });

    test('the recorded file name matches', () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final r = await newFoundation().identifyLiveDatabase(record: rec);
      expect(r.isPassed, isTrue, reason: '${r.code}');
    });

    test('a changed file name is detected against the recorded evidence',
        () async {
      final id = await prepareTransaction();
      final rec = await recordOf(id);
      final changed = RestoreTransactionRecord(
        transactionId: rec.transactionId,
        stagingSessionId: rec.stagingSessionId,
        createdAt: rec.createdAt,
        activeDatabaseFileName: 'another.db',
        activeDatabaseSchemaVersion: rec.activeDatabaseSchemaVersion,
        snapshotFileName: rec.snapshotFileName,
        snapshotSha256: rec.snapshotSha256,
        snapshotSizeBytes: rec.snapshotSizeBytes,
        snapshotVerification: rec.snapshotVerification,
        stagedDatabaseSha256: rec.stagedDatabaseSha256,
        stagedSchemaVersion: rec.stagedSchemaVersion,
        stagedVerification: rec.stagedVerification,
        preparation: rec.preparation,
      );
      final r = await newFoundation().identifyLiveDatabase(record: changed);
      expect(r.code, PreflightFoundationCode.liveDatabaseChanged);
    });

    test('a storage that is not ready has no live database', () async {
      final unready = BrainStorage(
          provider:
              InternalBrainLocationProvider(baseDirectory: () async => root));
      final f = PreflightFoundation(
        transactions: newTxStore(),
        journals: newJournals(),
        snapshots: newSnapshots(),
        stagingRoot: stagingRoot,
        storage: unready,
      );
      expect((await f.identifyLiveDatabase()).code,
          PreflightFoundationCode.liveDatabaseUnavailable);
      storage.close();
      expect((await newFoundation().identifyLiveDatabase()).code,
          PreflightFoundationCode.liveDatabaseUnavailable);
    });

    test('a live path outside the approved live directory is unauthorized',
        () async {
      final r = await newFoundation(liveDirectory: outside)
          .identifyLiveDatabase();
      expect(r.code, PreflightFoundationCode.liveDatabasePathUnauthorized);
    });

    test('a missing live file is reported', () async {
      File(live.path!).deleteSync();
      final r = await newFoundation().identifyLiveDatabase();
      expect(r.code, PreflightFoundationCode.liveDatabaseMissing);
    });

    test('a live path that is a symbolic link is not followed', () async {
      final p = live.path!;
      final moved = File('${outside.path}/moved.db');
      File(p).renameSync(moved.path);
      Link(p).createSync(moved.path);
      final r = await newFoundation().identifyLiveDatabase();
      expect(r.code, PreflightFoundationCode.liveDatabasePathUnauthorized);
    });

    test('identification changes nothing', () async {
      final before = _digest(File(live.path!));
      final tree = treeDigest(liveDir);
      await newFoundation().identifyLiveDatabase();
      expect(_digest(File(live.path!)), before);
      expect(treeDigest(liveDir).keys, tree.keys);
    });
  });

  // ------------------------------------------------------- path validation
  group('path traversal and approved directories', () {
    const guard = PreflightPathGuard();

    test('lexical checks refuse traversal, outside, relative and empty paths',
        () {
      final r = stagingRoot.path;
      expect(guard.checkLexical(r, '$r/staged-a/brain-staged.sqlite'),
          PreflightPathVerdict.ok);
      expect(guard.checkLexical(r, '$r/../x'), PreflightPathVerdict.traversal);
      expect(guard.checkLexical(r, '$r/a/../../x'),
          PreflightPathVerdict.traversal);
      expect(guard.checkLexical(r, '$r/staged-a/..'),
          PreflightPathVerdict.traversal);
      expect(guard.checkLexical(r, '${root.path}/other/x'),
          PreflightPathVerdict.outsideApproved);
      expect(guard.checkLexical(r, '$r-evil/x'),
          PreflightPathVerdict.outsideApproved);
      expect(guard.checkLexical(r, r), PreflightPathVerdict.outsideApproved);
      expect(guard.checkLexical(r, 'staged-a/x'),
          PreflightPathVerdict.invalidPath);
      expect(guard.checkLexical(r, ''), PreflightPathVerdict.invalidPath);
      expect(guard.checkLexical(r, '$r/a\u0000b'),
          PreflightPathVerdict.invalidPath);
    });

    test('a link on any component below the root is refused', () async {
      final target = Directory('${outside.path}/target')..createSync();
      File('${target.path}/f.sqlite').writeAsBytesSync(List.filled(32, 1));
      Directory(stagingRoot.path).createSync(recursive: true);
      Link('${stagingRoot.path}/staged-link').createSync(target.path);
      final v = await guard.check(
          stagingRoot.path, '${stagingRoot.path}/staged-link/f.sqlite',
          expected: PreflightExpectedType.file);
      expect(v, PreflightPathVerdict.linkNotAllowed);
    });

    test('missing and wrong-type entries are told apart', () async {
      Directory(stagingRoot.path).createSync(recursive: true);
      final d = Directory('${stagingRoot.path}/staged-d')..createSync();
      expect(
          await guard.check(stagingRoot.path, '${d.path}/none',
              expected: PreflightExpectedType.file),
          PreflightPathVerdict.notFound);
      expect(
          await guard.check(stagingRoot.path, d.path,
              expected: PreflightExpectedType.file),
          PreflightPathVerdict.wrongType);
      expect(
          await guard.check(stagingRoot.path, d.path,
              expected: PreflightExpectedType.directory),
          PreflightPathVerdict.ok);
    });
  });

  // ---------------------------------------------------- whole run + safety
  group('run and read-only guarantees', () {
    test('a healthy transaction passes the whole foundation', () async {
      final id = await prepareTransaction();
      final report = await newFoundation().run(id);
      expect(report.foundationPassed, isTrue,
          reason: report.failures.map((f) => f.code).toList().toString());
      expect(report.results.length, 4);
      expect(report.activated, isFalse);
      expect(report.modifiedAnything, isFalse);
    });

    test('without a record staging and snapshot are not evaluated', () async {
      final id = await prepareTransaction();
      recordFile(id).deleteSync();
      final report = await newFoundation().run(id);
      expect(report.transaction.code,
          PreflightFoundationCode.transactionMetadataMissing);
      expect(report.staging.status, PreflightCheckStatus.notEvaluated);
      expect(report.snapshot.status, PreflightCheckStatus.notEvaluated);
      expect(report.liveDatabase.isPassed, isTrue);
      expect(report.foundationPassed, isFalse);
      expect(report.transaction.suggestedRejectionReason,
          ActivationRejectionReason.transactionInvalid);
    });

    test('running the foundation modifies no file anywhere', () async {
      final id = await prepareTransaction();
      await newJournals().create(id, createdAt: _t0);
      final liveBefore = _digest(File(live.path!));
      final snaps = treeDigest(snapshotRoot);
      final staging = treeDigest(stagingRoot);
      final recordText = recordFile(id).readAsStringSync();
      final report = await newFoundation().run(id);
      expect(report.foundationPassed, isTrue);
      expect(treeDigest(snapshotRoot), snaps);
      expect(treeDigest(stagingRoot), staging);
      expect(recordFile(id).readAsStringSync(), recordText);
      expect(jsonDecode(recordText)['activated'], false);
      expect(_digest(File(live.path!)), liveBefore);
      expect(Directory('${snapshotRoot.path}/${kTransactionPrefix}x').existsSync(),
          isFalse);
    });

    test('the source has no write, move, delete, SQL or activation call', () {
      final src = File('lib/backup/backup_preflight_foundation.dart')
          .readAsStringSync()
          .split('\n')
          .where((l) => !l.trim().startsWith('//'))
          .join('\n');
      expect(
          RegExp(r'\.(writeAs\w+|rename\w*|delete\w*|create\w*|copy\w*|'
                  r'execute|prepare|setLastModified\w*)\(')
              .hasMatch(src),
          isFalse);
      expect(src.contains('sqlite3'), isFalse);
      expect(src.contains('BrainDatabase'), isFalse);
      expect(src.contains('sha256'), isFalse);
      expect(RegExp(r'\b(activate|rollback|restore)\w*\(').hasMatch(src),
          isFalse);
      expect(RegExp(r'\bprint\(|debugPrint').hasMatch(src), isFalse);
    });
  });
}
