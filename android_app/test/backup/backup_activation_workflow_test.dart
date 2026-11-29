import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_journal.dart';
import 'package:idrici_ai/backup/backup_activation_journal_store.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_activation_workflow.dart';
import 'package:idrici_ai/backup/backup_promotion_rollback.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';
import 'package:idrici_ai/backup/backup_swap_engine.dart';

// Activation workflow — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was
// available). Tests ActivationWorkflow wiring the isolation and promotion
// rollback handlers. Temporary directory only; in-memory journal store
// running the REAL ActivationJournal state machine.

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
      {required String at, int? expectedLiveSizeBytes}) async {
    if (failAdvance) {
      return const ActivationJournalStoreResult.failed(
          ActivationJournalStoreCode.writeFailed);
    }
    final r = journal.advance(to,
        at: at, expectedLiveSizeBytes: expectedLiveSizeBytes);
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
  final clock = () => DateTime.utc(2026, 3, 4, 5, 6, 9);

  ActivationWorkflow workflow({
    Future<void> Function(String, String)? moveLive,
    Future<void> Function(String, String)? promote,
    Future<void> Function(String, String)? restore,
  }) =>
      ActivationWorkflow(
        journals: journals,
        clock: clock,
        copyEngine: const SwapCopyEngine(),
        retireEngine: SwapRetireEngine(moveFile: moveLive),
        isolationHandler: SwapIsolationRollbackHandler(
            journals: journals, restoreFile: restore, clock: clock),
        promotionHandler: PromotionRollbackHandler(
          promoteEngine: SwapPromoteEngine(
              journals: journals, promoteFile: promote, clock: clock),
          rollbackEngine: SwapRollbackEngine(
              journals: journals, restoreFile: restore, clock: clock),
          journals: journals,
        ),
      );

  setUp(() {
    final root = Directory.systemTemp.createTempSync('activation_wf_test_');
    final live = Directory('${root.path}/live')..createSync();
    final staged = Directory('${root.path}/staged')..createSync();
    fx = _Fixture(root, live, staged);
    File(fx.livePath).writeAsBytesSync(_liveBytes);
    File(fx.stagedPath).writeAsBytesSync(_stagedBytes);
    journals =
        _MemoryJournals(root, fx.journalIn(ActivationJournalState.prepared));
  });

  tearDown(() {
    if (fx.root.existsSync()) fx.root.deleteSync(recursive: true);
  });

  test('success: promoted, journal activated, no rollback', () async {
    final r = await workflow().activate(fx.plan());
    expect(r.status, ActivationWorkflowStatus.activated);
    expect(r.rollbackExecuted, isFalse);
    expect(journals.journal.state, ActivationJournalState.activated);
    expect(File(fx.livePath).readAsBytesSync(), _stagedBytes);
    expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
    expect(File(fx.stagedPath).readAsBytesSync(), _stagedBytes);
  });

  test('copy failure stops: live untouched, journal prepared', () async {
    File(fx.pendingPath).writeAsBytesSync([9, 9]);
    final r = await workflow().activate(fx.plan());
    expect(r.status, ActivationWorkflowStatus.copyFailed);
    expect(r.rollbackExecuted, isFalse);
    expect(journals.journal.state, ActivationJournalState.prepared);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(File(fx.pendingPath).readAsBytesSync(), [9, 9]);
    expect(File(fx.retiredPath).existsSync(), isFalse);
  });

  test('isolation partial failure: isolation handler restores, no promotion',
      () async {
    final r = await workflow(moveLive: (from, to) async {
      await File(from).rename(to);
      throw const FileSystemException('late failure');
    }).activate(fx.plan());
    expect(r.status, ActivationWorkflowStatus.isolationRolledBack);
    expect(r.rollbackExecuted, isTrue);
    expect(r.promotion, isNull);
    expect(r.isolationRecovery!.isSuccess, isTrue);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(_hex(File(fx.livePath).readAsBytesSync()), sha);
    expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
    expect(File(fx.stagedPath).readAsBytesSync(), _stagedBytes);
  });

  test('isolation failure before the move: verificationFailed, no rollback',
      () async {
    File(fx.retiredPath).writeAsBytesSync([1, 2, 3]);
    final r = await workflow().activate(fx.plan());
    expect(r.status, ActivationWorkflowStatus.isolationFailed);
    expect(r.rollbackExecuted, isFalse);
    expect(r.promotion, isNull);
    expect(journals.journal.state, ActivationJournalState.verificationFailed);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(File(fx.retiredPath).readAsBytesSync(), [1, 2, 3]);
  });

  test('promotion failure: promotion handler restores original database',
      () async {
    final r = await workflow(
      promote: (from, to) async => throw const FileSystemException('boom'),
    ).activate(fx.plan());
    expect(r.status, ActivationWorkflowStatus.promotionRolledBack);
    expect(r.rollbackExecuted, isTrue);
    expect(r.isolationRecovery, isNull);
    expect(journals.journal.state, ActivationJournalState.rolledBack);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
    expect(File(fx.stagedPath).readAsBytesSync(), _stagedBytes);
  });

  test('promotion rollback that cannot finish is reported, not repeated',
      () async {
    var restoreCalls = 0;
    final r = await workflow(
      promote: (from, to) async => throw const FileSystemException('boom'),
      restore: (from, to) async {
        restoreCalls++;
        throw const FileSystemException('restore boom');
      },
    ).activate(fx.plan());
    expect(r.status, ActivationWorkflowStatus.promotionRollbackFailed);
    expect(restoreCalls, 1);
    expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
    expect(journals.journal.state, ActivationJournalState.rollbackStarted);
  });

  test('second run of the same transaction is refused', () async {
    final wf = workflow(
      promote: (from, to) async => throw const FileSystemException('boom'),
    );
    final first = await wf.activate(fx.plan());
    expect(first.rollbackExecuted, isTrue);
    final stateAfterFirst = journals.journal.state;
    final second = await wf.activate(fx.plan());
    expect(second.status, ActivationWorkflowStatus.alreadyRun);
    expect(second.rollbackExecuted, isFalse);
    expect(journals.journal.state, stateAfterFirst);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
  });

  test('concurrent calls: only one runs', () async {
    final wf = workflow();
    final results =
        await Future.wait([wf.activate(fx.plan()), wf.activate(fx.plan())]);
    expect(
        results.where((r) => r.status == ActivationWorkflowStatus.alreadyRun),
        hasLength(1));
    expect(results.where((r) => r.isActivated), hasLength(1));
  });

  test('journal not prepared: refused before any file is touched', () async {
    journals.journal = fx.journalIn(ActivationJournalState.rollbackStarted);
    final r = await workflow().activate(fx.plan());
    expect(r.status, ActivationWorkflowStatus.journalNotReady);
    expect(File(fx.pendingPath).existsSync(), isFalse);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(journals.journal.state, ActivationJournalState.rollbackStarted);
  });
}
