import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_journal.dart';
import 'package:idrici_ai/backup/backup_activation_journal_store.dart';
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

// Part 3C3-B1-B — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The same scenarios run against real files and real SQLite in
// tools/check_activation_journal_store.py (a transcription of
// backup_activation_journal_store.dart on top of the A1/A2/B1-A
// transcriptions). Nothing here activates or rolls back anything: the journal
// only records labels.

const _ts = '2026-03-04T05:06:07.089Z';
const _t0 = '2026-03-04T05:06:07.089Z';
const _t1 = '2026-03-04T05:06:08.000Z';
const _t2 = '2026-03-04T05:06:09Z';
const _t3 = '2026-03-04T05:06:10Z';
const _t4 = '2026-03-04T05:06:11Z';

String _digest(File f) => sha256.convert(f.readAsBytesSync()).toString();

void main() {
  late Directory root;
  late Directory liveDir;
  late Directory stagingRoot;
  late Directory snapshotRoot;
  late BrainStorage storage;
  late BrainDatabase live;
  late File goodArchive;
  late String session;

  RestoreStagingWorkflow newWorkflow() => RestoreStagingWorkflow(
      engine: BackupStagingEngine(
          stagingRoot: stagingRoot, liveDatabaseDirectory: liveDir),
      deletionApplier: BrainRestoreDeletionApplier(
          liveTombstones: BrainDeletionTombstoneLog(
              store: InMemoryBrainDeletionTombstoneStore())));
  LiveDatabaseSnapshotEngine newSnapshots() => LiveDatabaseSnapshotEngine(
        snapshotRoot: snapshotRoot,
        liveDatabaseDirectory: liveDir,
        stagingRoot: stagingRoot,
      );
  RestoreTransactionStore newTxStore() =>
      RestoreTransactionStore(root: snapshotRoot);
  ActivationJournalStore newStore({
    bool withSnapshots = false,
    Future<void> Function(File, String)? writeTemp,
    Future<void> Function(File)? afterWrite,
  }) =>
      ActivationJournalStore(
        transactions: newTxStore(),
        snapshots: withSnapshots ? newSnapshots() : null,
        writeTemp: writeTemp,
        afterWrite: afterWrite,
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
  File journalFile(String id) =>
      File('${txnDir(id)}/$kActivationJournalFileName');
  File recordFile(String id) =>
      File('${txnDir(id)}/$kTransactionRecordFileName');
  File tempFile(String id) =>
      File('${txnDir(id)}/$kActivationJournalFileName$kActivationJournalTempSuffix');

  Map<String, String> treeDigest() {
    final out = <String, String>{};
    for (final e in snapshotRoot.listSync(recursive: true, followLinks: false)) {
      if (e is File) {
        out[e.path.substring(snapshotRoot.path.length)] = _digest(e);
      }
    }
    return out;
  }

  Map<String, String> withoutJournal(Map<String, String> m) => {
        for (final e in m.entries)
          if (!e.key.endsWith(kActivationJournalFileName)) e.key: e.value
      };

  setUp(() async {
    root = Directory.systemTemp.createTempSync('idrici_jstore_');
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
    goodArchive = File(b.location);
    final staged = await newWorkflow().stage(goodArchive);
    expect(staged.isSuccess, isTrue, reason: staged.failureMessage);
    session = staged.sessionId!;
  });
  tearDown(() {
    storage.close();
    root.deleteSync(recursive: true);
  });

  group('creation and reading', () {
    test('creates a prepared journal for an existing transaction', () async {
      final id = await prepareTransaction();
      final store = newStore();
      expect(journalFile(id).existsSync(), isFalse);
      final r = await store.create(id, createdAt: _t0);
      expect(r.isOk, isTrue, reason: '${r.code}');
      expect(r.state, ActivationJournalState.prepared);
      expect(r.journal!.transactionId, id);
      expect(r.journal!.stagingSessionId, session);
      expect(journalFile(id).existsSync(), isTrue);
      expect(tempFile(id).existsSync(), isFalse);
      expect(r.executedActivationOrRollback, isFalse);
    });

    test('read and inspect return what was saved', () async {
      final id = await prepareTransaction();
      final store = newStore();
      final made = await store.create(id, createdAt: _t0);
      final read = await store.read(id);
      final inspected = await store.inspect(id);
      expect(read.isOk, isTrue);
      expect(read.journal!.toJsonString(), made.journal!.toJsonString());
      expect(inspected.state, ActivationJournalState.prepared);
    });

    test('creation only adds the journal file; record, snapshot and live DB untouched',
        () async {
      final id = await prepareTransaction();
      final before = treeDigest();
      final recordBefore = recordFile(id).readAsStringSync();
      final liveBefore = _digest(File(live.path));
      await newStore().create(id, createdAt: _t0);
      final after = treeDigest();
      expect(withoutJournal(after), before);
      expect(after.length, before.length + 1);
      expect(recordFile(id).readAsStringSync(), recordBefore);
      expect(jsonDecode(recordBefore)['activated'], false);
      expect(_digest(File(live.path)), liveBefore);
    });

    test('the journal file holds no database content and no full path', () async {
      final id = await prepareTransaction();
      await newStore().create(id, createdAt: _t0);
      final text = journalFile(id).readAsStringSync();
      expect(text.contains('SECRET-CONTENT'), isFalse);
      expect(text.contains(root.path), isFalse);
    });

    test('createFrom checks id, record agreement and initial state', () async {
      final id = await prepareTransaction();
      final other = await prepareTransaction();
      final store = newStore();
      final rec = (await newTxStore().read(id)).record!;
      final foreign = ActivationJournal.fromRestoreRecord(
              (await newTxStore().read(other)).record!, createdAt: _t0)
          .journal!;
      expect((await store.createFrom(id, foreign)).code,
          ActivationJournalStoreCode.journalTransactionMismatch);
      final advanced = ActivationJournal.fromRestoreRecord(rec, createdAt: _t0)
          .journal!
          .advance(ActivationJournalState.activationStarted, at: _t1)
          .journal!;
      expect((await store.createFrom(id, advanced)).code,
          ActivationJournalStoreCode.initialStateInvalid);
      final wrongDigests = ActivationJournal.create(
              transactionId: id,
              stagingSessionId: session,
              snapshotSha256: 'c' * 64,
              stagedDatabaseSha256: 'd' * 64,
              createdAt: _t0)
          .journal!;
      expect((await store.createFrom(id, wrongDigests)).code,
          ActivationJournalStoreCode.journalRecordMismatch);
      expect(journalFile(id).existsSync(), isFalse);
      final good = ActivationJournal.fromRestoreRecord(rec, createdAt: _t0).journal!;
      expect((await store.createFrom(id, good)).isOk, isTrue);
    });
  });

  group('updates', () {
    test('advance persists each validated transition and reads back', () async {
      final id = await prepareTransaction();
      final store = newStore();
      await store.create(id, createdAt: _t0);
      final recordBefore = recordFile(id).readAsStringSync();
      final snapshotBefore = _digest(File('${txnDir(id)}/$kLiveSnapshotFileName'));
      final steps = <(ActivationJournalState, String)>[
        (ActivationJournalState.activationStarted, _t1),
        (ActivationJournalState.activated, _t2),
        (ActivationJournalState.rollbackStarted, _t3),
        (ActivationJournalState.rolledBack, _t4),
      ];
      for (final s in steps) {
        final r = await store.advance(id, s.$1, at: s.$2);
        expect(r.isOk, isTrue, reason: '${s.$1.name}: ${r.code}');
        expect(r.state, s.$1);
        expect((await store.read(id)).state, s.$1);
        expect(tempFile(id).existsSync(), isFalse);
      }
      final j = (await store.read(id)).journal!;
      expect(j.history.length, 5);
      expect(j.isTerminal, isTrue);
      // The journal says rolledBack; the restore record and snapshot do not change.
      expect(recordFile(id).readAsStringSync(), recordBefore);
      expect(jsonDecode(recordBefore)['activated'], false);
      expect(_digest(File('${txnDir(id)}/$kLiveSnapshotFileName')), snapshotBefore);
    });

    test('every forbidden transition is refused and the file is unchanged', () async {
      final id = await prepareTransaction();
      final store = newStore();
      await store.create(id, createdAt: _t0);
      final before = journalFile(id).readAsBytesSync();
      for (final to in ActivationJournalState.values) {
        if (isAllowedActivationTransition(ActivationJournalState.prepared, to)) {
          continue;
        }
        final r = await store.advance(id, to, at: _t1);
        expect(r.code, ActivationJournalStoreCode.invalidTransition, reason: to.name);
        expect(journalFile(id).readAsBytesSync(), before, reason: to.name);
        expect(tempFile(id).existsSync(), isFalse);
      }
      for (final bad in ['2026-02-31T00:00:00Z', 'yesterday', '2026-03-04']) {
        final r = await store.advance(id, ActivationJournalState.activationStarted, at: bad);
        expect(r.code, ActivationJournalStoreCode.invalidTimestamp, reason: bad);
      }
      expect(journalFile(id).readAsBytesSync(), before);
    });

    test('terminal states accept no further transition', () async {
      final id = await prepareTransaction();
      final store = newStore();
      await store.create(id, createdAt: _t0);
      await store.advance(id, ActivationJournalState.activationStarted, at: _t1);
      await store.advance(id, ActivationJournalState.activated, at: _t2);
      await store.advance(id, ActivationJournalState.rollbackStarted, at: _t3);
      await store.advance(id, ActivationJournalState.rolledBack, at: _t4);
      final before = journalFile(id).readAsBytesSync();
      for (final to in ActivationJournalState.values) {
        final r = await store.advance(id, to, at: '2026-03-04T06:00:00Z');
        expect(r.code, ActivationJournalStoreCode.invalidTransition, reason: to.name);
      }
      expect(journalFile(id).readAsBytesSync(), before);
    });
  });

  group('duplicates, mismatches and isolation', () {
    test('a second creation never overwrites a valid, corrupted or empty journal', () async {
      final id = await prepareTransaction();
      final store = newStore();
      await store.create(id, createdAt: _t0);
      await store.advance(id, ActivationJournalState.activationStarted, at: _t1);
      var before = journalFile(id).readAsBytesSync();
      var r = await store.create(id, createdAt: '2030-01-01T00:00:00.000Z');
      expect(r.code, ActivationJournalStoreCode.journalAlreadyExists);
      expect(journalFile(id).readAsBytesSync(), before);
      for (final content in [utf8.encode('garbage'), <int>[]]) {
        journalFile(id).writeAsBytesSync(content);
        r = await store.create(id, createdAt: _t0);
        expect(r.code, ActivationJournalStoreCode.journalAlreadyExists);
        expect(journalFile(id).readAsBytesSync(), content);
      }
    });

    test('journals of different transactions are isolated', () async {
      final a = await prepareTransaction();
      final b = await prepareTransaction();
      final store = newStore();
      await store.create(a, createdAt: _t0);
      await store.advance(a, ActivationJournalState.activationStarted, at: _t1);
      expect((await store.read(b)).code, ActivationJournalStoreCode.journalNotFound);
      await store.create(b, createdAt: _t0);
      final aBytes = journalFile(a).readAsBytesSync();
      await store.advance(b, ActivationJournalState.activationStarted, at: _t1);
      await store.advance(b, ActivationJournalState.activated, at: _t2);
      expect(journalFile(a).readAsBytesSync(), aBytes);
      expect((await store.read(a)).state, ActivationJournalState.activationStarted);
      expect((await store.read(b)).state, ActivationJournalState.activated);
    });

    test('a journal copied into another transaction directory is refused', () async {
      final a = await prepareTransaction();
      final b = await prepareTransaction();
      final store = newStore();
      await store.create(a, createdAt: _t0);
      final bytes = journalFile(a).readAsBytesSync();
      journalFile(b).writeAsBytesSync(bytes);
      expect((await store.read(b)).code,
          ActivationJournalStoreCode.journalTransactionMismatch);
      final r = await store.advance(b, ActivationJournalState.activationStarted, at: _t1);
      expect(r.code, ActivationJournalStoreCode.journalTransactionMismatch);
      expect(journalFile(b).readAsBytesSync(), bytes);
    });
  });

  group('corruption and unsupported data', () {
    test('corrupted journals are detected and left exactly as found', () async {
      final id = await prepareTransaction();
      final store = newStore();
      await store.create(id, createdAt: _t0);
      final good = jsonDecode(journalFile(id).readAsStringSync()) as Map<String, dynamic>;
      List<int> enc(Map<String, dynamic> m) => utf8.encode(jsonEncode(m));
      final cases = <String, (List<int>, ActivationJournalStoreCode)>{
        'empty': (<int>[], ActivationJournalStoreCode.journalMalformed),
        'not json': (utf8.encode('{not json'), ActivationJournalStoreCode.journalMalformed),
        'trailing garbage': (
          [...utf8.encode(jsonEncode(good)), 120, 120],
          ActivationJournalStoreCode.journalMalformed
        ),
        'invalid utf-8': ([0xff, 0xfe, 0x00], ActivationJournalStoreCode.journalMalformed),
        'extra key': (enc({...good, 'x': 1}), ActivationJournalStoreCode.journalMalformed),
        'unknown state': (
          enc({...good, 'state': 'teleported'}),
          ActivationJournalStoreCode.journalMalformed
        ),
        'version 2': (
          enc({...good, 'journalFormatVersion': 2}),
          ActivationJournalStoreCode.journalUnsupportedVersion
        ),
        'digest changed': (
          enc({...good, 'snapshotSha256': 'e' * 64}),
          ActivationJournalStoreCode.journalRecordMismatch
        ),
        'other transaction': (
          enc({...good, 'transactionId': 'othertxn1'}),
          ActivationJournalStoreCode.journalTransactionMismatch
        ),
      };
      for (final e in cases.entries) {
        journalFile(id).writeAsBytesSync(e.value.$1);
        expect((await store.read(id)).code, e.value.$2, reason: e.key);
        final adv = await store.advance(id, ActivationJournalState.activationStarted, at: _t1);
        expect(adv.code, e.value.$2, reason: e.key);
        expect(journalFile(id).readAsBytesSync(), e.value.$1, reason: e.key);
        expect(tempFile(id).existsSync(), isFalse, reason: e.key);
      }
    });

    test('a missing, corrupted or unsupported restore record blocks the store', () async {
      final id = await prepareTransaction();
      final store = newStore();
      final good = recordFile(id).readAsStringSync();
      recordFile(id).writeAsStringSync('garbage');
      expect((await store.create(id, createdAt: _t0)).code,
          ActivationJournalStoreCode.transactionRecordInvalid);
      recordFile(id).writeAsStringSync(jsonEncode(
          {...(jsonDecode(good) as Map<String, dynamic>), 'recordFormatVersion': 2}));
      expect((await store.create(id, createdAt: _t0)).code,
          ActivationJournalStoreCode.transactionRecordInvalid);
      recordFile(id).deleteSync();
      expect((await store.create(id, createdAt: _t0)).code,
          ActivationJournalStoreCode.transactionNotFound);
      expect(journalFile(id).existsSync(), isFalse);
      expect((await store.create('doesNotExist1', createdAt: _t0)).code,
          ActivationJournalStoreCode.transactionNotFound);
      expect(Directory(txnDir('doesNotExist1')).existsSync(), isFalse);
    });

    test('with a snapshot engine, a tampered snapshot is reported and not repaired', () async {
      final id = await prepareTransaction();
      final store = newStore(withSnapshots: true);
      expect((await store.create(id, createdAt: _t0)).isOk, isTrue);
      final snap = File('${txnDir(id)}/$kLiveSnapshotFileName');
      final bytes = snap.readAsBytesSync();
      bytes[bytes.length - 1] ^= 0xff;
      snap.writeAsBytesSync(bytes);
      final journalBefore = journalFile(id).readAsBytesSync();
      expect((await store.read(id)).code, ActivationJournalStoreCode.snapshotInvalid);
      expect(
          (await store.advance(id, ActivationJournalState.activationStarted, at: _t1)).code,
          ActivationJournalStoreCode.snapshotInvalid);
      expect(snap.readAsBytesSync(), bytes);
      expect(journalFile(id).readAsBytesSync(), journalBefore);
    });
  });

  group('path safety', () {
    test('traversal and malformed ids are refused before any path is built', () async {
      final id = await prepareTransaction();
      final store = newStore();
      for (final bad in ['../x', 'a/b', '', '..', 'a b', 'x' * 65, r'a\b', '../$id', '$id/..']) {
        expect(store.journalPathFor(bad), isNull, reason: bad);
        expect((await store.create(bad, createdAt: _t0)).code,
            ActivationJournalStoreCode.invalidTransactionId,
            reason: bad);
        expect((await store.read(bad)).code,
            ActivationJournalStoreCode.invalidTransactionId,
            reason: bad);
        expect(
            (await store.advance(bad, ActivationJournalState.activationStarted, at: _t1)).code,
            ActivationJournalStoreCode.invalidTransactionId,
            reason: bad);
      }
      expect(File('${root.path}/$kActivationJournalFileName').existsSync(), isFalse);
    });

    test('symbolic links are refused where the platform supports them', () async {
      final id = await prepareTransaction();
      final store = newStore();
      await store.create(id, createdAt: _t0);
      final victim = File('${root.path}/victim.txt')..writeAsStringSync('VICTIM');
      try {
        // Journal path replaced by a link.
        final valid = journalFile(id).readAsBytesSync();
        journalFile(id).deleteSync();
        Link(journalFile(id).path).createSync(victim.path);
        expect((await store.read(id)).code, ActivationJournalStoreCode.unsafeLocation);
        expect(
            (await store.advance(id, ActivationJournalState.activationStarted, at: _t1)).code,
            ActivationJournalStoreCode.unsafeLocation);
        expect((await store.create(id, createdAt: _t0)).code,
            ActivationJournalStoreCode.journalAlreadyExists);
        expect(victim.readAsStringSync(), 'VICTIM');
        expect(FileSystemEntity.isLinkSync(journalFile(id).path), isTrue);
        Link(journalFile(id).path).deleteSync();
        journalFile(id).writeAsBytesSync(valid);
        // Temporary path pre-planted as a link.
        Link(tempFile(id).path).createSync(victim.path);
        final r = await store.advance(id, ActivationJournalState.activationStarted, at: _t1);
        expect(r.code, ActivationJournalStoreCode.unsafeLocation);
        expect(victim.readAsStringSync(), 'VICTIM');
        expect(journalFile(id).readAsBytesSync(), valid);
        Link(tempFile(id).path).deleteSync();
        // Transaction directory replaced by a link.
        final moved = Directory('${root.path}/moved_txn');
        Directory(txnDir(id)).renameSync(moved.path);
        Link(txnDir(id)).createSync(moved.path);
        expect((await store.read(id)).code, ActivationJournalStoreCode.unsafeLocation);
        expect(
            (await store.advance(id, ActivationJournalState.activationStarted, at: _t1)).code,
            ActivationJournalStoreCode.unsafeLocation);
      } on FileSystemException {
        // Links cannot be created here: nothing to assert.
      }
    });
  });

  group('atomic writing and interrupted writes', () {
    test('a failing temporary write leaves no journal, no temp and no other change', () async {
      final id = await prepareTransaction();
      final before = treeDigest();
      Future<void> boom(File f, String text) async {
        await f.writeAsString(text.substring(0, 10));
        throw const FileSystemException('disk full (injected)');
      }

      final r = await newStore(writeTemp: boom).create(id, createdAt: _t0);
      expect(r.code, ActivationJournalStoreCode.writeFailed);
      expect(journalFile(id).existsSync(), isFalse);
      expect(tempFile(id).existsSync(), isFalse);
      expect(treeDigest(), before);
      expect((await newStore().create(id, createdAt: _t0)).isOk, isTrue);
    });

    test('a silent short write is detected before the rename', () async {
      final id = await prepareTransaction();
      Future<void> shortWrite(File f, String text) =>
          f.writeAsString(text.substring(0, 10));
      final r = await newStore(writeTemp: shortWrite).create(id, createdAt: _t0);
      expect(r.code, ActivationJournalStoreCode.writeFailed);
      expect(journalFile(id).existsSync(), isFalse);
      expect(tempFile(id).existsSync(), isFalse);
    });

    test('a failing update keeps the previous journal byte-identical', () async {
      final id = await prepareTransaction();
      await newStore().create(id, createdAt: _t0);
      final before = journalFile(id).readAsBytesSync();
      Future<void> boom(File f, String text) async =>
          throw const FileSystemException('disk full (injected)');
      final r = await newStore(writeTemp: boom)
          .advance(id, ActivationJournalState.activationStarted, at: _t1);
      expect(r.code, ActivationJournalStoreCode.writeFailed);
      expect(journalFile(id).readAsBytesSync(), before);
      expect(tempFile(id).existsSync(), isFalse);
      expect((await newStore().read(id)).state, ActivationJournalState.prepared);
    });

    test('a stale temp file from an interrupted write does not hide a valid journal', () async {
      final id = await prepareTransaction();
      final store = newStore();
      await store.create(id, createdAt: _t0);
      tempFile(id).writeAsStringSync('STALE-INCOMPLETE-WRITE');
      expect(await store.hasIncompleteTemp(id), isTrue);
      expect((await store.read(id)).state, ActivationJournalState.prepared);
      final r = await store.advance(id, ActivationJournalState.activationStarted, at: _t1);
      expect(r.isOk, isTrue);
      expect(tempFile(id).existsSync(), isFalse);
    });

    test('an empty placeholder (crash before rename) is reported, never reset', () async {
      final id = await prepareTransaction();
      final store = newStore();
      journalFile(id).writeAsBytesSync(<int>[]);
      expect((await store.read(id)).code, ActivationJournalStoreCode.journalMalformed);
      expect((await store.create(id, createdAt: _t0)).code,
          ActivationJournalStoreCode.journalAlreadyExists);
      expect(journalFile(id).readAsBytesSync(), isEmpty);
    });

    test('a journal changed by another writer during an update is not overwritten', () async {
      final id = await prepareTransaction();
      await newStore().create(id, createdAt: _t0);
      Future<void> rival(File f, String text) async {
        await f.writeAsString(text, flush: true);
        await journalFile(id).writeAsString('RIVAL-WRITER');
      }

      final r = await newStore(writeTemp: rival)
          .advance(id, ActivationJournalState.activationStarted, at: _t1);
      expect(r.code, ActivationJournalStoreCode.concurrentModification);
      expect(journalFile(id).readAsStringSync(), 'RIVAL-WRITER');
      expect(tempFile(id).existsSync(), isFalse);
    });
  });

  group('read-after-write verification', () {
    test('a file that is not what was written is never reported as success', () async {
      final id = await prepareTransaction();
      final bad = newStore(afterWrite: (f) => f.writeAsString('{}'));
      final r = await bad.create(id, createdAt: _t0);
      expect(r.code, ActivationJournalStoreCode.verificationFailed);
      expect(r.journal, isNull);
      expect((await newStore().read(id)).code, ActivationJournalStoreCode.journalMalformed);
    });

    test('an update whose on-disk result has another state fails verification', () async {
      final id = await prepareTransaction();
      await newStore().create(id, createdAt: _t0);
      final old = journalFile(id).readAsBytesSync();
      final r = await newStore(afterWrite: (f) => f.writeAsBytes(old))
          .advance(id, ActivationJournalState.activationStarted, at: _t1);
      expect(r.code, ActivationJournalStoreCode.verificationFailed);
      expect(r.journal, isNull);
    });
  });

  group('no activation, no rollback', () {
    test('the whole lifecycle never touches the live database or the snapshot', () async {
      final id = await prepareTransaction();
      final store = newStore();
      final liveBefore = _digest(File(live.path));
      final pathBefore = storage.status.databasePath;
      final snapBefore = _digest(File('${txnDir(id)}/$kLiveSnapshotFileName'));
      final liveFiles = liveDir.listSync().map((e) => e.path).toList()..sort();
      await store.create(id, createdAt: _t0);
      await store.advance(id, ActivationJournalState.activationStarted, at: _t1);
      await store.advance(id, ActivationJournalState.activated, at: _t2);
      await store.advance(id, ActivationJournalState.rollbackStarted, at: _t3);
      final last = await store.advance(id, ActivationJournalState.rolledBack, at: _t4);
      expect(last.executedActivationOrRollback, isFalse);
      expect(_digest(File(live.path)), liveBefore);
      expect(storage.status.databasePath, pathBefore);
      expect(identical(storage.database, live), isTrue);
      expect(live.isOpen, isTrue);
      expect(_digest(File('${txnDir(id)}/$kLiveSnapshotFileName')), snapBefore);
      expect(liveDir.listSync().map((e) => e.path).toList()..sort(), liveFiles);
      expect(Directory(stagingRoot.path).listSync(), isNotEmpty);
      expect(
          jsonDecode(recordFile(id).readAsStringSync())['activated'], false);
    });

    test('the store module has no database, activation or rollback code', () {
      // Run from android_app/ (as `flutter test` does).
      final src = File('lib/backup/backup_activation_journal_store.dart')
          .readAsStringSync()
          .split('\n')
          .where((l) => !l.trim().startsWith('//'))
          .join('\n');
      expect(src.contains('BrainStorage'), isFalse);
      expect(src.contains('BrainDatabase'), isFalse);
      expect(src.contains('RestorePreflight'), isFalse);
      expect(src.contains('RestoreTransactionPreparer'), isFalse);
      expect(RegExp(r'(activate|rollback|restoreSnapshot)\w*\s*\(').hasMatch(src), isFalse);
      expect(RegExp(r'\.execute\(|sqlite|\.copy\w*\(|Link\(').hasMatch(src), isFalse);
      expect(RegExp(r'\bprint\(|debugPrint|\blog\(').hasMatch(src), isFalse);
    });
  });
}
