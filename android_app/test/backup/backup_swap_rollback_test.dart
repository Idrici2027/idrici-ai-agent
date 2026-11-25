import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_journal.dart';
import 'package:idrici_ai/backup/backup_activation_journal_store.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';
import 'package:idrici_ai/backup/backup_swap_engine.dart';

// Part 3C3-B6 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// Focused tests of SwapRollbackEngine.rollback. Temporary directory only;
// files are plain bytes. The journal store is an in-memory subclass running
// the REAL ActivationJournal state machine.

const _txn = 'txn_1-A';
const _liveName = 'idrici_brain.db';
const _t0 = '2026-03-04T05:06:07Z';
final _stagedBytes = List<int>.generate(4096, (i) => (i * 7 + 3) % 251);
final _liveBytes = List<int>.generate(2048, (i) => (i * 13 + 1) % 241);

String _hex(List<int> b) => sha256.convert(b).toString();

class _MemoryJournals extends ActivationJournalStore {
  _MemoryJournals(Directory root, ActivationJournal initial)
      : journal = initial,
        super(transactions: RestoreTransactionStore(root: root));

  ActivationJournal journal;
  bool failAdvance = false;

  @override
  Future<ActivationJournalStoreResult> read(String transactionId) async =>
      ActivationJournalStoreResult.ok(journal);

  @override
  Future<ActivationJournalStoreResult> advance(
      String transactionId, ActivationJournalState to,
      {required String at}) async {
    if (failAdvance) {
      return const ActivationJournalStoreResult.failed(
          ActivationJournalStoreCode.writeFailed);
    }
    final r = journal.advance(to, at: at);
    if (!r.isOk) {
      return const ActivationJournalStoreResult.failed(
          ActivationJournalStoreCode.invalidTransition);
    }
    journal = r.journal!;
    return ActivationJournalStoreResult.ok(journal);
  }
}

class _Fixture {
  _Fixture(this.root, this.liveDir, this.stagedDir);
  final Directory root;
  final Directory liveDir;
  final Directory stagedDir;

  String get livePath => '${liveDir.path}/$_liveName';
  String get stagedPath => '${stagedDir.path}/brain-staged.sqlite';
  String get pendingName => '$_liveName.restore-$_txn.pending';
  String get retiredName => '$_liveName.restore-$_txn.retired';
  String get pendingPath => '${liveDir.path}/$pendingName';
  String get retiredPath => '${liveDir.path}/$retiredName';

  PreparedSwapPlan plan() {
    final stagedSha = _hex(_stagedBytes);
    final r = ActivationReadiness.create(
      transactionId: _txn,
      stagingSessionId: 'session-1',
      activeDatabaseFileName: _liveName,
      snapshotSha256: 'a' * 64,
      activeSchemaVersion: 2,
      stagedSchemaVersion: 2,
      stagedDatabaseSha256: stagedSha,
      snapshotVerification: ActivationVerificationStatus.verified,
      stagedVerification: ActivationVerificationStatus.verified,
      status: ActivationReadinessStatus.ready,
    );
    expect(r.problem, isNull);
    return PreparedSwapPlan(
      transactionId: _txn,
      stagingSessionId: 'session-1',
      activeDatabaseFileName: _liveName,
      activeSchemaVersion: 2,
      liveDatabasePath: livePath,
      stagedDatabasePath: stagedPath,
      stagedDatabaseSha256: stagedSha,
      stagedDatabaseSizeBytes: _stagedBytes.length,
      stagedSchemaVersion: 2,
      snapshotPath: '${root.path}/txn/live-snapshot.sqlite',
      snapshotSha256: 'a' * 64,
      pendingFileName: pendingName,
      pendingPath: pendingPath,
      retiredFileName: retiredName,
      retiredPath: retiredPath,
      readiness: r.readiness!,
    );
  }

  ActivationJournal journalIn(ActivationJournalState target) {
    var j = ActivationJournal.create(
      transactionId: _txn,
      stagingSessionId: 'session-1',
      snapshotSha256: 'a' * 64,
      stagedDatabaseSha256: _hex(_stagedBytes),
      createdAt: _t0,
    ).journal!;
    const path = {
      ActivationJournalState.prepared: <ActivationJournalState>[],
      ActivationJournalState.activationStarted: [
        ActivationJournalState.activationStarted
      ],
      ActivationJournalState.verificationFailed: [
        ActivationJournalState.activationStarted,
        ActivationJournalState.verificationFailed
      ],
      ActivationJournalState.rollbackStarted: [
        ActivationJournalState.activationStarted,
        ActivationJournalState.verificationFailed,
        ActivationJournalState.rollbackStarted
      ],
      ActivationJournalState.activated: [
        ActivationJournalState.activationStarted,
        ActivationJournalState.activated
      ],
    };
    for (final s in path[target]!) {
      j = j.advance(s, at: _t0).journal!;
    }
    return j;
  }

  void expectPendingAndStagedUntouched() {
    expect(File(pendingPath).readAsBytesSync(), _stagedBytes);
    expect(File(stagedPath).readAsBytesSync(), _stagedBytes);
  }
}

void main() {
  late _Fixture fx;
  late _MemoryJournals journals;
  final sha = _hex(_liveBytes);
  final size = _liveBytes.length;

  SwapRollbackEngine engine({Future<void> Function(String, String)? restore}) =>
      SwapRollbackEngine(
        journals: journals,
        restoreFile: restore,
        clock: () => DateTime.utc(2026, 3, 4, 5, 6, 9),
      );

  Future<SwapRollbackResult> run(SwapRollbackEngine e) => e.rollback(fx.plan(),
      expectedLiveBytes: size, expectedLiveSha256: sha);

  /// State after a failed activation: original is at the retired path, the
  /// live path is empty, pending holds the staged copy.
  void setJournal(ActivationJournalState s) =>
      journals = _MemoryJournals(fx.root, fx.journalIn(s));

  setUp(() {
    final root = Directory.systemTemp.createTempSync('swap_rollback_test_');
    final live = Directory('${root.path}/live')..createSync();
    final staged = Directory('${root.path}/staged')..createSync();
    fx = _Fixture(root, live, staged);
    File(fx.retiredPath).writeAsBytesSync(_liveBytes);
    File(fx.stagedPath).writeAsBytesSync(_stagedBytes);
    File(fx.pendingPath).writeAsBytesSync(_stagedBytes);
    setJournal(ActivationJournalState.verificationFailed);
  });

  tearDown(() {
    if (fx.root.existsSync()) fx.root.deleteSync(recursive: true);
  });

  test('success: retired restored to live, verified, journal rolledBack',
      () async {
    final r = await run(engine());
    expect(r.code, SwapRollbackCode.success);
    expect(r.isSuccess, isTrue);
    expect(r.restored, isTrue);
    expect(r.journalUpdated, isTrue);
    expect(r.journalState, ActivationJournalState.rolledBack);
    expect(r.deletedAnything, isFalse);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(File(fx.retiredPath).existsSync(), isFalse);
    fx.expectPendingAndStagedUntouched();
  });

  test('incomplete activation (activationStarted) is rolled back too',
      () async {
    setJournal(ActivationJournalState.activationStarted);
    final r = await run(engine());
    expect(r.code, SwapRollbackCode.success);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
    expect(journals.journal.history.map((e) => e.to), [
      ActivationJournalState.prepared,
      ActivationJournalState.activationStarted,
      ActivationJournalState.verificationFailed,
      ActivationJournalState.rollbackStarted,
      ActivationJournalState.rolledBack,
    ]);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
  });

  test('successful activation is not rolled back', () async {
    setJournal(ActivationJournalState.activated);
    final r = await run(engine());
    expect(r.code, SwapRollbackCode.activationSucceeded);
    expect(File(fx.livePath).existsSync(), isFalse);
    expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
    expect(journals.journal.state, ActivationJournalState.activated);
  });

  test('missing retired: rollbackFailed, nothing created or deleted',
      () async {
    File(fx.retiredPath).deleteSync();
    final r = await run(engine());
    expect(r.code, SwapRollbackCode.retiredMissing);
    expect(r.restored, isFalse);
    expect(journals.journal.state, ActivationJournalState.rollbackFailed);
    expect(File(fx.livePath).existsSync(), isFalse);
    fx.expectPendingAndStagedUntouched();
  });

  test('existing live database is never overwritten; retry stays possible',
      () async {
    final occupant = [4, 4, 4];
    File(fx.livePath).writeAsBytesSync(occupant);
    final r = await run(engine());
    expect(r.code, SwapRollbackCode.liveAlreadyExists);
    expect(r.restored, isFalse);
    expect(journals.journal.state, ActivationJournalState.rollbackStarted);
    expect(File(fx.livePath).readAsBytesSync(), occupant);
    expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
    fx.expectPendingAndStagedUntouched();
  });

  test('retired hash mismatch (same size): not moved, rollbackFailed',
      () async {
    final corrupt = List<int>.filled(size, 0x33);
    File(fx.retiredPath).writeAsBytesSync(corrupt);
    final r = await run(engine());
    expect(r.code, SwapRollbackCode.retiredHashMismatch);
    expect(journals.journal.state, ActivationJournalState.rollbackFailed);
    expect(File(fx.livePath).existsSync(), isFalse);
    expect(File(fx.retiredPath).readAsBytesSync(), corrupt);
    fx.expectPendingAndStagedUntouched();
  });

  test('restored file corrupted by the move: renamed back, rollbackFailed',
      () async {
    final r = await run(engine(restore: (from, to) async {
      await File(from).rename(to);
      File(to).writeAsBytesSync(List<int>.filled(size, 0x44));
    }));
    expect(r.code, SwapRollbackCode.liveHashMismatch);
    expect(r.restored, isFalse);
    expect(r.restoreUndone, isTrue);
    expect(journals.journal.state, ActivationJournalState.rollbackFailed);
    expect(File(fx.livePath).existsSync(), isFalse);
    expect(File(fx.retiredPath).existsSync(), isTrue);
    fx.expectPendingAndStagedUntouched();
  });

  test('interrupted: rename failed, journal stays rollbackStarted, retry ok',
      () async {
    final failed = await run(engine(restore: (from, to) async {
      throw const FileSystemException('simulated crash');
    }));
    expect(failed.code, SwapRollbackCode.restoreFailed);
    expect(journals.journal.state, ActivationJournalState.rollbackStarted);
    expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
    expect(File(fx.livePath).existsSync(), isFalse);

    final retry = await run(engine());
    expect(retry.code, SwapRollbackCode.success);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
  });

  test('interrupted after rename, before journal: resumed idempotently',
      () async {
    // Crash left: file already restored, journal still rollbackStarted.
    File(fx.retiredPath).renameSync(fx.livePath);
    setJournal(ActivationJournalState.rollbackStarted);
    final r = await run(engine());
    expect(r.code, SwapRollbackCode.success);
    expect(r.restored, isTrue);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    fx.expectPendingAndStagedUntouched();

    // A further call changes nothing.
    final again = await run(engine());
    expect(again.code, SwapRollbackCode.alreadyRolledBack);
    expect(again.isSuccess, isTrue);
    expect(again.journalUpdated, isFalse);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
  });

  test('final journal write fails: files restored, repeat completes journal',
      () async {
    // rollbackStarted already recorded; only the last write fails.
    setJournal(ActivationJournalState.rollbackStarted);
    journals.failAdvance = true;
    final r = await run(engine());
    expect(r.code, SwapRollbackCode.journalUpdateFailed);
    expect(r.restored, isTrue);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(journals.journal.state, ActivationJournalState.rollbackStarted);

    journals.failAdvance = false;
    final retry = await run(engine());
    expect(retry.code, SwapRollbackCode.success);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
  });
}
