import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_journal.dart';
import 'package:idrici_ai/backup/backup_activation_journal_store.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_promotion_rollback.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';
import 'package:idrici_ai/backup/backup_swap_engine.dart';

// WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// Focused tests of PromotionRollbackHandler: rollback after a failed
// Pending-to-Live promotion. Temporary directory only; the journal store is
// an in-memory subclass running the REAL ActivationJournal state machine.

const _txn = 'txn_1-A';
const _liveName = 'idrici_brain.db';
const _t0 = '2026-03-04T05:06:07Z';
const _t1 = '2026-03-04T05:06:08Z';
final _stagedBytes = List<int>.generate(4096, (i) => (i * 7 + 3) % 251);
final _liveBytes = List<int>.generate(2048, (i) => (i * 13 + 1) % 241);

String _hex(List<int> b) => sha256.convert(b).toString();

/// In-memory journal store using the real B1-A state machine.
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

  ActivationJournal startedJournal() {
    final created = ActivationJournal.create(
      transactionId: _txn,
      stagingSessionId: 'session-1',
      snapshotSha256: 'a' * 64,
      stagedDatabaseSha256: _hex(_stagedBytes),
      createdAt: _t0,
    ).journal!;
    return created
        .advance(ActivationJournalState.activationStarted, at: _t0)
        .journal!;
  }

  /// Retired file holds the original live bytes; the real isolation step ran.
  Future<SwapRetireResult> isolate(PreparedSwapPlan p) async {
    final r = await const SwapRetireEngine().retireLiveDatabase(p);
    expect(r.isSuccess, isTrue);
    return r;
  }

  void expectRecoveryIntact() {
    expect(File(retiredPath).readAsBytesSync(), _liveBytes);
    expect(File(stagedPath).readAsBytesSync(), _stagedBytes);
  }
}

class _ThrowingPromote extends SwapPromoteEngine {
  _ThrowingPromote(ActivationJournalStore j) : super(journals: j);
  @override
  Future<SwapPromoteResult> promotePendingToLive(
          PreparedSwapPlan plan, SwapRetireResult retired) async =>
      throw StateError('promotion exploded');
}

void main() {
  late _Fixture fx;
  late _MemoryJournals journals;

  PromotionRollbackHandler handler({
    Future<void> Function(String, String)? promoteFile,
    Future<void> Function(String, String)? restoreFile,
    SwapPromoteEngine? promote,
  }) {
    final clock = () => DateTime.utc(2026, 3, 4, 5, 6, 9);
    return PromotionRollbackHandler(
      journals: journals,
      promoteEngine: promote ??
          SwapPromoteEngine(
              journals: journals, promoteFile: promoteFile, clock: clock),
      rollbackEngine: SwapRollbackEngine(
          journals: journals, restoreFile: restoreFile, clock: clock),
    );
  }

  void expectPendingAndStagedKept() {
    expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
    expect(File(fx.stagedPath).readAsBytesSync(), _stagedBytes);
  }

  setUp(() {
    final root = Directory.systemTemp.createTempSync('promotion_rollback_');
    final live = Directory('${root.path}/live')..createSync();
    final staged = Directory('${root.path}/staged')..createSync();
    fx = _Fixture(root, live, staged);
    File(fx.livePath).writeAsBytesSync(_liveBytes);
    File(fx.stagedPath).writeAsBytesSync(_stagedBytes);
    File(fx.pendingPath).writeAsBytesSync(_stagedBytes);
    journals = _MemoryJournals(root, fx.startedJournal());
  });

  tearDown(() {
    if (fx.root.existsSync()) fx.root.deleteSync(recursive: true);
  });

  test('successful promotion: no rollback attempted', () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final r = await handler().promoteWithRollback(plan, retired);
    expect(r.status, PromotionRollbackStatus.promoted);
    expect(r.rollbackAttempted, isFalse);
    expect(File(fx.livePath).readAsBytesSync(), _stagedBytes);
    expect(journals.journal.state, ActivationJournalState.activated);
    fx.expectRecoveryIntact();
  });

  test('successful rollback: failed promotion, original restored and verified',
      () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final r = await handler(promoteFile: (from, to) async {
      throw const FileSystemException('simulated rename failure');
    }).promoteWithRollback(plan, retired);

    expect(r.promotion.value!.code, SwapPromoteCode.promotionFailed);
    expect(r.status, PromotionRollbackStatus.rolledBack);
    expect(r.restored, isTrue);
    expect(r.rollbackAttempted, isTrue);
    expect(r.rollback!.value!.code, SwapRollbackCode.success);
    expect(r.journalState, ActivationJournalState.rolledBack);
    expect(r.deletedAnything, isFalse);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(File(fx.retiredPath).existsSync(), isFalse);
    expectPendingAndStagedKept();
  });

  test('promoted file corrupted: undone, then original restored', () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final r = await handler(promoteFile: (from, to) async {
      await File(from).rename(to);
      File(to).writeAsBytesSync(List<int>.filled(_stagedBytes.length, 0x77));
    }).promoteWithRollback(plan, retired);
    expect(r.promotion.value!.code, SwapPromoteCode.liveHashMismatch);
    expect(r.status, PromotionRollbackStatus.rolledBack);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
    expect(File(fx.pendingPath).existsSync(), isTrue);
  });

  test('promotion throws: exception captured, original restored', () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final r = await handler(promote: _ThrowingPromote(journals))
        .promoteWithRollback(plan, retired);
    expect(r.promotion.hasError, isTrue);
    expect(r.promotion.error!.cause, isA<StateError>());
    expect(r.status, PromotionRollbackStatus.rolledBack);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
    expectPendingAndStagedKept();
  });

  test('missing Retired: rollbackFailed, journal terminal, Pending kept',
      () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final r = await handler(promoteFile: (from, to) async {
      File(fx.retiredPath).deleteSync();
      throw const FileSystemException('simulated failure');
    }).promoteWithRollback(plan, retired);
    expect(r.promotion.value!.code, SwapPromoteCode.promotionFailed);
    expect(r.status, PromotionRollbackStatus.rollbackFailed);
    expect(r.restored, isFalse);
    expect(r.rollback!.value!.code, SwapRollbackCode.retiredMissing);
    expect(journals.journal.state, ActivationJournalState.rollbackFailed);
    expect(File(fx.livePath).existsSync(), isFalse);
    expectPendingAndStagedKept();
  });

  test('restoration failure: Retired kept, journal rollbackStarted',
      () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final r = await handler(
      promoteFile: (from, to) async {
        throw const FileSystemException('simulated rename failure');
      },
      restoreFile: (from, to) async {
        throw const FileSystemException('simulated restore failure');
      },
    ).promoteWithRollback(plan, retired);
    expect(r.status, PromotionRollbackStatus.rollbackFailed);
    expect(r.rollback!.value!.code, SwapRollbackCode.restoreFailed);
    expect(r.restored, isFalse);
    expect(journals.journal.state, ActivationJournalState.rollbackStarted);
    expect(File(fx.livePath).existsSync(), isFalse);
    fx.expectRecoveryIntact();
    expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
  });

  test('existing live database is never overwritten by the rollback',
      () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final intruder = [4, 4, 4];
    File(fx.livePath).writeAsBytesSync(intruder);
    final r = await handler().promoteWithRollback(plan, retired);
    expect(r.promotion.value!.code, SwapPromoteCode.liveAlreadyExists);
    expect(r.status, PromotionRollbackStatus.rollbackFailed);
    expect(r.rollback!.value!.code, SwapRollbackCode.liveAlreadyExists);
    expect(File(fx.livePath).readAsBytesSync(), intruder);
    expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
    expectPendingAndStagedKept();
  });

  test('promotion refused before any attempt: no rollback, nothing changes',
      () async {
    final plan = fx.plan();
    File(fx.retiredPath).writeAsBytesSync([1]);
    final failedRetire =
        await const SwapRetireEngine().retireLiveDatabase(plan);
    expect(failedRetire.isSuccess, isFalse);
    final r = await handler().promoteWithRollback(plan, failedRetire);
    expect(r.status, PromotionRollbackStatus.promotionNotAttempted);
    expect(r.rollbackAttempted, isFalse);
    expect(journals.journal.state, ActivationJournalState.activationStarted);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expectPendingAndStagedKept();
  });

  test('promoted but journal write failed: reconcile, no rollback', () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final r = await handler(promoteFile: (from, to) async {
      await File(from).rename(to);
      journals.failAdvance = true;
    }).promoteWithRollback(plan, retired);
    expect(r.promotion.value!.code, SwapPromoteCode.journalUpdateFailed);
    expect(r.status, PromotionRollbackStatus.reconcileRequired);
    expect(r.rollbackAttempted, isFalse);
    expect(File(fx.livePath).readAsBytesSync(), _stagedBytes);
    fx.expectRecoveryIntact();
  });
}
