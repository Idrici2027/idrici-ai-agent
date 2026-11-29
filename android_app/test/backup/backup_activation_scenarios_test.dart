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

// Activation + rollback scenarios — WRITTEN, NOT EXECUTED (no Dart/Flutter
// SDK was available). Exactly five scenarios on the integrated
// ActivationWorkflow and the existing rollback implementations. Temporary
// directory only; in-memory journal store running the REAL
// ActivationJournal state machine. No production code is faked: only the
// filesystem-fault seams the engines already expose are used.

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
  DateTime clock() => DateTime.utc(2026, 3, 4, 5, 6, 9);

  Future<void> boom(String from, String to) async =>
      throw const FileSystemException('injected fault');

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

  SwapRollbackEngine rollbackEngine() =>
      SwapRollbackEngine(journals: journals, clock: clock);

  setUp(() {
    final root = Directory.systemTemp.createTempSync('activation_scn_test_');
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

  group('1. successful activation', () {
    test('staged database is live, original kept, journal activated',
        () async {
      final r = await workflow().activate(fx.plan());
      expect(r.status, ActivationWorkflowStatus.activated);
      expect(r.isActivated, isTrue);
      expect(r.rollbackExecuted, isFalse);
      expect(journals.journal.state, ActivationJournalState.activated);
      expect(File(fx.livePath).readAsBytesSync(), _stagedBytes);
      expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
      expect(File(fx.pendingPath).existsSync(), isFalse);
      expect(File(fx.stagedPath).readAsBytesSync(), _stagedBytes);
    });
  });

  group('2. promotion failure, successful rollback', () {
    test('original database restored, journal rolledBack, files kept',
        () async {
      final r = await workflow(promote: boom).activate(fx.plan());
      expect(r.status, ActivationWorkflowStatus.promotionRolledBack);
      expect(r.restored, isTrue);
      expect(r.rollbackExecuted, isTrue);
      expect(r.isolationRecovery, isNull);
      expect(journals.journal.state, ActivationJournalState.rolledBack);
      expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
      expect(_hex(File(fx.livePath).readAsBytesSync()), sha);
      expect(File(fx.retiredPath).existsSync(), isFalse);
      expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
      expect(File(fx.stagedPath).readAsBytesSync(), _stagedBytes);
    });
  });

  group('3. isolation failure, successful recovery', () {
    test('live file moved then failure: isolation handler restores it',
        () async {
      final r = await workflow(moveLive: (from, to) async {
        await File(from).rename(to);
        throw const FileSystemException('late failure');
      }).activate(fx.plan());
      expect(r.status, ActivationWorkflowStatus.isolationRolledBack);
      expect(r.restored, isTrue);
      expect(r.rollbackExecuted, isTrue);
      expect(r.promotion, isNull);
      expect(r.isolationRecovery!.isSuccess, isTrue);
      expect(journals.journal.state, ActivationJournalState.rolledBack);
      expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
      expect(File(fx.retiredPath).existsSync(), isFalse);
      expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
      expect(File(fx.stagedPath).readAsBytesSync(), _stagedBytes);
    });
  });

  group('4. rollback failure, recovery files preserved', () {
    test('restore rename fails: retired kept, journal rollbackStarted',
        () async {
      var restoreCalls = 0;
      final r = await workflow(
        promote: boom,
        restore: (from, to) async {
          restoreCalls++;
          throw const FileSystemException('restore fault');
        },
      ).activate(fx.plan());
      expect(r.status, ActivationWorkflowStatus.promotionRollbackFailed);
      expect(r.restored, isFalse);
      expect(restoreCalls, 1);
      expect(journals.journal.state, ActivationJournalState.rollbackStarted);
      expect(File(fx.livePath).existsSync(), isFalse);
      expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
      expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
      expect(File(fx.stagedPath).readAsBytesSync(), _stagedBytes);
    });

    test('retired file altered: rollbackFailed, nothing deleted', () async {
      final r = await workflow(promote: (from, to) async {
        File(fx.retiredPath).writeAsBytesSync([7, 7, 7]);
        throw const FileSystemException('injected fault');
      }).activate(fx.plan());
      expect(r.status, ActivationWorkflowStatus.promotionRollbackFailed);
      expect(r.restored, isFalse);
      expect(journals.journal.state, ActivationJournalState.rollbackFailed);
      expect(File(fx.livePath).existsSync(), isFalse);
      expect(File(fx.retiredPath).readAsBytesSync(), [7, 7, 7]);
      expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
      expect(File(fx.stagedPath).readAsBytesSync(), _stagedBytes);
    });
  });

  group('5. interrupted activation resumed from the journal', () {
    test('crash after isolation: journal activationStarted, resumed',
        () async {
      // The process died after the live file was retired.
      journals.journal = fx.journalIn(ActivationJournalState.activationStarted);
      File(fx.livePath).renameSync(fx.retiredPath);

      // A repeated activation is refused: nothing is re-run.
      final again = await workflow().activate(fx.plan());
      expect(again.status, ActivationWorkflowStatus.journalNotReady);
      expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
      expect(File(fx.livePath).existsSync(), isFalse);

      // Resume with the existing rollback engine (fingerprint of the
      // original database), driven by the journal state.
      final r = await rollbackEngine().rollback(fx.plan(),
          expectedLiveBytes: _liveBytes.length, expectedLiveSha256: sha);
      expect(r.code, SwapRollbackCode.success);
      expect(journals.journal.state, ActivationJournalState.rolledBack);
      expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
      expect(File(fx.retiredPath).existsSync(), isFalse);
      expect(File(fx.stagedPath).readAsBytesSync(), _stagedBytes);
    });

    test('crash during rollback: journal rollbackStarted, resumed once',
        () async {
      journals.journal = fx.journalIn(ActivationJournalState.rollbackStarted);
      File(fx.livePath).renameSync(fx.retiredPath);

      final first = await rollbackEngine().rollback(fx.plan(),
          expectedLiveBytes: _liveBytes.length, expectedLiveSha256: sha);
      expect(first.code, SwapRollbackCode.success);
      expect(journals.journal.state, ActivationJournalState.rolledBack);

      // A second resume must not roll back again.
      final second = await rollbackEngine().rollback(fx.plan(),
          expectedLiveBytes: _liveBytes.length, expectedLiveSha256: sha);
      expect(second.code, SwapRollbackCode.alreadyRolledBack);
      expect(second.journalUpdated, isFalse);
      expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
      expect(File(fx.retiredPath).existsSync(), isFalse);
    });
  });
}
