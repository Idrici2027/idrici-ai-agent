import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_brain_restore.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_live_snapshot.dart';
import 'package:idrici_ai/backup/backup_restore_preflight.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';
import 'package:idrici_ai/backup/backup_staging.dart';
import 'package:idrici_ai/backup/backup_staging_workflow.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_deletion_tombstones.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';

// Part 3C3-A2 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The same scenarios run against real files and real SQLite in
// tools/check_restore_transaction.py (a transcription of
// backup_restore_transaction.dart on top of the A1 transcriptions).

const _ts = '2026-03-04T05:06:07.089Z';

String _digest(File f) => sha256.convert(f.readAsBytesSync()).toString();

void main() {
  late Directory root;
  late Directory liveDir;
  late Directory stagingRoot;
  late Directory snapshotRoot;
  late BrainStorage storage;
  late BrainDatabase live;
  late File goodArchive;

  RestoreStagingWorkflow newWorkflow() => RestoreStagingWorkflow(
      engine: BackupStagingEngine(
          stagingRoot: stagingRoot, liveDatabaseDirectory: liveDir),
      deletionApplier: BrainRestoreDeletionApplier(
          liveTombstones: BrainDeletionTombstoneLog(
              store: InMemoryBrainDeletionTombstoneStore())));
  LiveDatabaseSnapshotEngine newSnapshots({
    Future<Directory> Function(Directory)? makeDir,
  }) =>
      LiveDatabaseSnapshotEngine(
        snapshotRoot: snapshotRoot,
        liveDatabaseDirectory: liveDir,
        stagingRoot: stagingRoot,
        createTransactionDirectory: makeDir,
      );
  RestoreTransactionPreparer newPreparer({
    RestoreTransactionStore? store,
    LiveDatabaseSnapshotEngine? snapshots,
    RestorePreflight? preflight,
  }) =>
      RestoreTransactionPreparer(
        preflight: preflight ??
            RestorePreflight(workflow: newWorkflow(), storage: storage),
        snapshots: snapshots ?? newSnapshots(),
        store: store ?? RestoreTransactionStore(root: snapshotRoot),
        storage: storage,
      );

  Future<String> stageGood() async {
    final r = await newWorkflow().stage(goodArchive);
    expect(r.isSuccess, isTrue, reason: r.failureMessage);
    return r.sessionId!;
  }

  File recordFile(String id) => File(
      '${snapshotRoot.path}/$kTransactionPrefix$id/$kTransactionRecordFileName');

  setUp(() async {
    root = Directory.systemTemp.createTempSync('idrici_txn_');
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
    final r = await BackupEngine(
            database: live,
            destination: LocalDirectoryBackupDestination(
                Directory('${root.path}/brain_backups')))
        .createBackup();
    goodArchive = File(r.location);
  });
  tearDown(() {
    storage.close();
    root.deleteSync(recursive: true);
  });

  test('successful preparation persists a valid, non-activated record', () async {
    final session = await stageGood();
    final pathBefore = storage.status.databasePath;
    final r = await newPreparer().prepare(session);
    expect(r.isSuccess, isTrue, reason: r.message);
    final rec = r.record!;
    expect(rec.stagingSessionId, session);
    expect(rec.activated, isFalse);
    expect(rec.rollbackStatus, RestoreRollbackStatus.notStarted);
    expect(rec.snapshotVerification, RestoreVerificationStatus.verified);
    expect(rec.stagedVerification, RestoreVerificationStatus.verified);
    expect(rec.preparation, RestorePreparationStatus.prepared);
    expect(r.activated, isFalse);
    expect(recordFile(rec.transactionId).existsSync(), isTrue);
    expect(storage.status.databasePath, pathBefore);
    expect(identical(storage.database, live), isTrue);
    expect(live.isOpen, isTrue);
  });

  test('the record holds no database content and no full paths', () async {
    final session = await stageGood();
    final r = await newPreparer().prepare(session);
    final text = recordFile(r.record!.transactionId).readAsStringSync();
    expect(text.contains('SECRET-CONTENT'), isFalse);
    expect(text.contains(root.path), isFalse);
    final json = jsonDecode(text) as Map<String, dynamic>;
    expect(json['activated'], false);
    expect(json['rollbackStatus'], 'notStarted');
  });

  test('invalid session and transaction ids are rejected', () async {
    for (final bad in ['../x', 'a/b', '', 'x' * 65, '..', r'a\b', 'a b']) {
      final r = await newPreparer().prepare(bad);
      expect(r.isSuccess, isFalse, reason: bad);
      expect(r.code, RestoreTransactionCode.invalidSessionId, reason: bad);
    }
    final session = await stageGood();
    for (final bad in ['../x', 'a/b', '..', 'x' * 65]) {
      final r = await newPreparer().prepare(session, transactionId: bad);
      expect(r.code, RestoreTransactionCode.invalidTransactionId, reason: bad);
    }
    final store = RestoreTransactionStore(root: snapshotRoot);
    expect(store.recordPathFor('../x'), isNull);
    expect((await store.read('../x')).state, RestoreTransactionState.invalidId);
  });

  test('a failed preflight never produces success and creates nothing', () async {
    final r = await newPreparer().prepare('doesNotExist123');
    expect(r.isSuccess, isFalse);
    expect(r.code, RestoreTransactionCode.preflightFailed);
    expect(r.preflightCode, RestorePreflightCode.sessionNotFound);
    expect(r.record, isNull);
    expect(snapshotRoot.existsSync(), isFalse);
  });

  test('a staged database altered after staging fails the fresh preflight', () async {
    final session = await stageGood();
    final db = File(
        '${stagingRoot.path}/$kStagedPrefix$session/$kStagedDatabaseFileName');
    final bytes = db.readAsBytesSync();
    bytes[bytes.length - 1] ^= 0xff;
    db.writeAsBytesSync(bytes);
    final r = await newPreparer().prepare(session);
    expect(r.isSuccess, isFalse);
    expect(r.code, RestoreTransactionCode.preflightFailed);
    expect(snapshotRoot.existsSync(), isFalse);
  });

  test('a snapshot that fails verification is never reported as success', () async {
    final session = await stageGood();
    final first = await newPreparer().prepare(session);
    final id = first.record!.transactionId;
    final snap = File(
        '${snapshotRoot.path}/$kTransactionPrefix$id/$kLiveSnapshotFileName');
    final bytes = snap.readAsBytesSync();
    bytes[bytes.length - 1] ^= 0xff;
    snap.writeAsBytesSync(bytes);
    recordFile(id).deleteSync();
    final r = await newPreparer().prepare(session, transactionId: id);
    expect(r.isSuccess, isFalse);
    expect(r.code, RestoreTransactionCode.snapshotVerificationFailed);
    expect(r.snapshotPreserved, isTrue);
    expect(snap.existsSync(), isTrue);
    expect(recordFile(id).existsSync(), isFalse);
  });

  test('failed metadata persistence is reported and the snapshot is kept', () async {
    final session = await stageGood();
    final store = RestoreTransactionStore(
        root: snapshotRoot,
        writeTemp: (f, text) async => throw const FileSystemException('disk full'));
    final fixed = newSnapshots(makeDir: (root) async {
      final d = Directory('${root.path}/${kTransactionPrefix}fixedId');
      await d.create();
      return d;
    });
    final r = await newPreparer(store: store, snapshots: fixed).prepare(session);
    expect(r.isSuccess, isFalse);
    expect(r.code, RestoreTransactionCode.metadataWriteFailed);
    expect(r.transactionId, 'fixedId');
    expect(r.snapshotPreserved, isTrue);
    expect(File('${snapshotRoot.path}/${kTransactionPrefix}fixedId/$kLiveSnapshotFileName').existsSync(), isTrue);
    expect(recordFile('fixedId').existsSync(), isFalse);
  });

  test('a retry reuses the retained snapshot of the same transaction and session', () async {
    final session = await stageGood();
    final first = await newPreparer().prepare(session);
    final id = first.record!.transactionId;
    final snap = File(
        '${snapshotRoot.path}/$kTransactionPrefix$id/$kLiveSnapshotFileName');
    final digestBefore = _digest(snap);
    recordFile(id).deleteSync(); // simulate a lost record
    final r = await newPreparer().prepare(session, transactionId: id);
    expect(r.isSuccess, isTrue, reason: r.message);
    expect(r.record!.transactionId, id);
    expect(_digest(snap), digestBefore);
  });

  test('a snapshot of another staging session is never reused', () async {
    final a = await stageGood();
    final b = await stageGood();
    final first = await newPreparer().prepare(a);
    final id = first.record!.transactionId;
    recordFile(id).deleteSync();
    final r = await newPreparer().prepare(b, transactionId: id);
    expect(r.isSuccess, isFalse);
    expect(r.code, RestoreTransactionCode.snapshotSessionMismatch);
  });

  test('an existing record is never overwritten', () async {
    final session = await stageGood();
    final first = await newPreparer().prepare(session);
    final id = first.record!.transactionId;
    final before = recordFile(id).readAsStringSync();
    final again = await newPreparer().prepare(session, transactionId: id);
    expect(again.isSuccess, isFalse);
    expect(again.code, RestoreTransactionCode.transactionAlreadyExists);
    expect(recordFile(id).readAsStringSync(), before);
    final store = RestoreTransactionStore(root: snapshotRoot);
    final w = await store.persist(first.record!);
    expect(w.code, RestoreTransactionCode.transactionAlreadyExists);
    expect(recordFile(id).readAsStringSync(), before);
  });

  test('two preparations create distinct transactions that do not overwrite each other', () async {
    final session = await stageGood();
    final a = await newPreparer().prepare(session);
    final b = await newPreparer().prepare(session);
    expect(a.isSuccess && b.isSuccess, isTrue);
    expect(a.record!.transactionId == b.record!.transactionId, isFalse);
    final insp = await newPreparer().inspect(a.record!.transactionId);
    expect(insp.state, RestoreTransactionState.valid);
  });

  test('inspection detects malformed, tampered and missing data', () async {
    final session = await stageGood();
    final r = await newPreparer().prepare(session);
    final id = r.record!.transactionId;
    final p = newPreparer();
    expect((await p.inspect(id)).isValid, isTrue);
    expect((await p.inspect('unknownId')).state, RestoreTransactionState.notFound);
    expect((await p.inspect('../x')).state, RestoreTransactionState.invalidId);

    final original = recordFile(id).readAsStringSync();
    for (final bad in [
      '',
      'not json',
      '[]',
      jsonEncode({...jsonDecode(original) as Map<String, dynamic>, 'activated': true}),
      jsonEncode({...jsonDecode(original) as Map<String, dynamic>, 'rollbackStatus': 'completed'}),
      jsonEncode({...jsonDecode(original) as Map<String, dynamic>, 'extra': 1}),
      jsonEncode({...jsonDecode(original) as Map<String, dynamic>, 'transactionId': 'otherId'}),
    ]) {
      recordFile(id).writeAsStringSync(bad);
      expect((await p.inspect(id)).state, RestoreTransactionState.malformed, reason: bad);
    }
    recordFile(id).writeAsStringSync(original);
    final snap = File(
        '${snapshotRoot.path}/$kTransactionPrefix$id/$kLiveSnapshotFileName');
    final bytes = snap.readAsBytesSync();
    bytes[bytes.length - 1] ^= 0xff;
    snap.writeAsBytesSync(bytes);
    expect((await p.inspect(id)).state, RestoreTransactionState.snapshotInvalid);
  });

  test('inspection is read-only and a successful snapshot survives failures', () async {
    final session = await stageGood();
    final ok = await newPreparer().prepare(session);
    final id = ok.record!.transactionId;
    final snap = File(
        '${snapshotRoot.path}/$kTransactionPrefix$id/$kLiveSnapshotFileName');
    final digest = _digest(snap);
    final rec = recordFile(id).readAsStringSync();
    await newPreparer().prepare('doesNotExist123');
    await newPreparer().prepare(session, transactionId: id);
    await newPreparer().inspect(id);
    expect(_digest(snap), digest);
    expect(recordFile(id).readAsStringSync(), rec);
  });

  test('the live database is untouched by preparation', () async {
    final session = await stageGood();
    final path = storage.status.databasePath!;
    final r = await newPreparer().prepare(session);
    expect(r.isSuccess, isTrue);
    expect(storage.status.databasePath, path);
    expect(File(path).existsSync(), isTrue);
    expect(live.isOpen, isTrue);
    final rows = live.raw.select("SELECT content FROM memories WHERE id='m1'");
    expect(rows.single['content'], 'SECRET-CONTENT');
  });

  test('source never activates, replaces or closes the live database', () {
    final code = File('lib/backup/backup_restore_transaction.dart')
        .readAsStringSync()
        .split('\n')
        .where((l) => !l.trimLeft().startsWith('//'))
        .join('\n');
    expect(RegExp(r'\.close\(\)|\.dispose\(\)|\.replace|\.copy|rename\(|activate\w*\(|rollback\w*\(').hasMatch(code.replaceAll('tmp.rename(finalPath)', '')), isFalse);
    expect(code.contains('BackupSql'), isFalse);
  });
}
