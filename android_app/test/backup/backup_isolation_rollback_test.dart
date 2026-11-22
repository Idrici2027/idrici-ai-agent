import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_journal.dart';
import 'package:idrici_ai/backup/backup_activation_journal_store.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';
import 'package:idrici_ai/backup/backup_swap_engine.dart';

// Part 3C3-B7 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// Focused tests of SwapIsolationRollbackHandler.recover. Temporary directory only;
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

  SwapIsolationRollbackHandler handler() => SwapIsolationRollbackHandler(
        journals: journals,
        clock: () => DateTime.utc(2026, 3, 4, 5, 6, 9),
      );

  /// Isolation whose rename succeeds but then reports a failure: the live
  /// file is at the retired path and the live path is empty (partial).
  Future<SwapRetireResult> partialIsolation() =>
      SwapRetireEngine(moveFile: (from, to) async {
        await File(from).rename(to);
        throw const FileSystemException('late failure');
      }).retireLiveDatabase(fx.plan());

  setUp(() {
    final root = Directory.systemTemp.createTempSync('swap_isolation_test_');
    final live = Directory('${root.path}/live')..createSync();
    final staged = Directory('${root.path}/staged')..createSync();
    fx = _Fixture(root, live, staged);
    File(fx.livePath).writeAsBytesSync(_liveBytes);
    File(fx.stagedPath).writeAsBytesSync(_stagedBytes);
    File(fx.pendingPath).writeAsBytesSync(_stagedBytes);
    journals = _MemoryJournals(
        root, fx.journalIn(ActivationJournalState.activationStarted));
  });

  tearDown(() {
    if (fx.root.existsSync()) fx.root.deleteSync(recursive: true);
  });

  test('retire result carries the original fingerprint', () async {
    final r = await partialIsolation();
    expect(r.isSuccess, isFalse);
    expect(r.originalBytes, _liveBytes.length);
    expect(r.originalSha256, sha);
  });

  test('successful isolation: nothing to recover, journal untouched',
      () async {
    final r = await const SwapRetireEngine().retireLiveDatabase(fx.plan());
    expect(r.isSuccess, isTrue);
    final out = await handler().recover(fx.plan(), r);
    expect(out.code, SwapIsolationRecoveryCode.notRequired);
    expect(out.partialFailureDetected, isFalse);
    expect(journals.journal.state, ActivationJournalState.activationStarted);
    expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
  });

  test('failure before the move: nothing to recover', () async {
    File(fx.retiredPath).writeAsBytesSync([1, 2, 3]);
    final r = await const SwapRetireEngine().retireLiveDatabase(fx.plan());
    expect(r.code, SwapRetireCode.retiredAlreadyExists);
    final out = await handler().recover(fx.plan(), r);
    expect(out.code, SwapIsolationRecoveryCode.notRequired);
    expect(File(fx.retiredPath).readAsBytesSync(), [1, 2, 3]);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
  });

  test('partial failure: original restored, verified, journal rolledBack',
      () async {
    final r = await partialIsolation();
    expect(File(fx.livePath).existsSync(), isFalse);
    final out = await handler().recover(fx.plan(), r);
    expect(out.code, SwapIsolationRecoveryCode.recovered);
    expect(out.partialFailureDetected, isTrue);
    expect(out.restored, isTrue);
    expect(out.fingerprintVerified, isTrue);
    expect(out.journalState, ActivationJournalState.rolledBack);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(File(fx.retiredPath).existsSync(), isFalse);
    fx.expectPendingAndStagedUntouched();
  });

  test('live path occupied: never overwritten, recovery file kept, retryable',
      () async {
    final r = await partialIsolation();
    File(fx.livePath).writeAsBytesSync([9, 9, 9]);
    final out = await handler().recover(fx.plan(), r);
    expect(out.code, SwapIsolationRecoveryCode.failed);
    expect(out.rollbackCode, SwapRollbackCode.liveAlreadyExists);
    expect(out.journalState, ActivationJournalState.rollbackStarted);
    expect(File(fx.livePath).readAsBytesSync(), [9, 9, 9]);
    expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);

    // Occupant moved away by the caller: a repeat call finishes the job.
    File(fx.livePath).deleteSync();
    final again = await handler().recover(fx.plan(), r);
    expect(again.code, SwapIsolationRecoveryCode.recovered);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
  });

  test('altered recovery file: not restored, journal rollbackFailed',
      () async {
    final r = await partialIsolation();
    File(fx.retiredPath).writeAsBytesSync([...(_liveBytes), 0]);
    final out = await handler().recover(fx.plan(), r);
    expect(out.code, SwapIsolationRecoveryCode.failed);
    expect(out.restored, isFalse);
    expect(out.rollbackCode, SwapRollbackCode.retiredSizeMismatch);
    expect(journals.journal.state, ActivationJournalState.rollbackFailed);
    expect(File(fx.livePath).existsSync(), isFalse);
    expect(File(fx.retiredPath).existsSync(), isTrue);
  });

  test('journal write failure: files restored, repeat call completes',
      () async {
    final r = await partialIsolation();
    journals.failAdvance = true;
    final first = await handler().recover(fx.plan(), r);
    expect(first.code, SwapIsolationRecoveryCode.failed);
    expect(File(fx.retiredPath).existsSync(), isTrue); // nothing moved yet
    journals.failAdvance = false;
    final second = await handler().recover(fx.plan(), r);
    expect(second.code, SwapIsolationRecoveryCode.recovered);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
  });

  test('conflicting caller fingerprint is refused', () async {
    final r = await partialIsolation();
    final out = await handler().recover(fx.plan(), r,
        expectedLiveBytes: 1, expectedLiveSha256: 'b' * 64);
    expect(out.code, SwapIsolationRecoveryCode.planInvalid);
    expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
  });

  test('activated journal is refused', () async {
    final r = await partialIsolation();
    journals = _MemoryJournals(
        fx.root, fx.journalIn(ActivationJournalState.activated));
    final out = await handler().recover(fx.plan(), r);
    expect(out.code, SwapIsolationRecoveryCode.journalNotReady);
    expect(File(fx.livePath).existsSync(), isFalse);
  });
}
