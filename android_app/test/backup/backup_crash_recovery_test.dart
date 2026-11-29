import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_journal.dart';
import 'package:idrici_ai/backup/backup_activation_journal_store.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_crash_recovery.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';
import 'package:idrici_ai/backup/backup_swap_engine.dart';

// Automatic crash recovery — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was
// available). Tests CrashRecovery on interrupted activations and repeated
// startups. Temporary directory only; in-memory journal store running the
// REAL ActivationJournal state machine; the REAL SwapRollbackEngine.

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
  final origSha = _hex(_liveBytes);
  final clock = () => DateTime.utc(2026, 3, 4, 5, 6, 9);
  var restoreCalls = 0;
  var contextCalls = 0;

  CrashRecovery recovery({bool withContext = true}) => CrashRecovery(
        journals: journals,
        clock: clock,
        listTransactionIds: () async => [_txn],
        contextFor: (id) async {
          contextCalls++;
          if (!withContext) return null;
          return CrashRecoveryContext(
              plan: fx.plan(),
              originalBytes: _liveBytes.length,
              originalSha256: origSha);
        },
        rollbackEngine: SwapRollbackEngine(
          journals: journals,
          clock: clock,
          restoreFile: (from, to) async {
            restoreCalls++;
            await File(from).rename(to);
          },
        ),
      );

  void setJournal(ActivationJournalState s) => journals.journal = fx.journalIn(s);

  setUp(() {
    restoreCalls = 0;
    contextCalls = 0;
    final root = Directory.systemTemp.createTempSync('crash_recovery_test_');
    final live = Directory('${root.path}/live')..createSync();
    final staged = Directory('${root.path}/staged')..createSync();
    fx = _Fixture(root, live, staged);
    File(fx.stagedPath).writeAsBytesSync(_stagedBytes);
    File(fx.pendingPath).writeAsBytesSync(_stagedBytes);
    journals =
        _MemoryJournals(root, fx.journalIn(ActivationJournalState.prepared));
  });

  tearDown(() {
    if (fx.root.existsSync()) fx.root.deleteSync(recursive: true);
  });

  group('interrupted activation', () {
    test('crash after isolation (live moved away): rolled back, verified',
        () async {
      File(fx.retiredPath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.activationStarted);

      final report = await recovery().recoverAtStartup();

      final e = report.entries.single;
      expect(e.status, CrashRecoveryStatus.rolledBack);
      expect(e.fingerprintVerified, isTrue);
      expect(e.deletedAnything, isFalse);
      expect(journals.journal.state, ActivationJournalState.rolledBack);
      expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
      fx.expectPendingAndStagedUntouched();
    });

    test('crash before isolation (live untouched): rolled back, verified',
        () async {
      File(fx.livePath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.activationStarted);

      final e = (await recovery().recoverAtStartup()).entries.single;

      expect(e.status, CrashRecoveryStatus.rolledBack);
      expect(e.fingerprintVerified, isTrue);
      expect(journals.journal.state, ActivationJournalState.rolledBack);
      expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
      fx.expectPendingAndStagedUntouched();
    });

    test('crash after promotion, before the journal label: rolled forward',
        () async {
      File(fx.livePath).writeAsBytesSync(_stagedBytes);
      File(fx.retiredPath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.activationStarted);

      final e = (await recovery().recoverAtStartup()).entries.single;

      expect(e.status, CrashRecoveryStatus.rolledForward);
      expect(e.fingerprintVerified, isTrue);
      expect(restoreCalls, 0);
      expect(journals.journal.state, ActivationJournalState.activated);
      expect(File(fx.livePath).readAsBytesSync(), _stagedBytes);
      // recovery files preserved
      expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
      expect(File(fx.stagedPath).readAsBytesSync(), _stagedBytes);
    });

    test('verificationFailed journal: rolled back', () async {
      File(fx.retiredPath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.verificationFailed);

      final e = (await recovery().recoverAtStartup()).entries.single;

      expect(e.status, CrashRecoveryStatus.rolledBack);
      expect(journals.journal.state, ActivationJournalState.rolledBack);
      expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    });

    test('live occupied by an unknown file: never overwritten, retried later',
        () async {
      File(fx.livePath).writeAsBytesSync([7, 7, 7]);
      File(fx.retiredPath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.activationStarted);

      final e = (await recovery().recoverAtStartup()).entries.single;

      expect(e.status, CrashRecoveryStatus.recoveryIncomplete);
      expect(e.rollbackCode, SwapRollbackCode.liveAlreadyExists);
      expect(e.fingerprintVerified, isFalse);
      expect(journals.journal.state, ActivationJournalState.rollbackStarted);
      expect(File(fx.livePath).readAsBytesSync(), [7, 7, 7]);
      expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
    });

    test('altered recovery file: reported, all files preserved', () async {
      File(fx.retiredPath).writeAsBytesSync(List<int>.filled(2048, 5));
      setJournal(ActivationJournalState.activationStarted);

      final e = (await recovery().recoverAtStartup()).entries.single;

      expect(e.status, CrashRecoveryStatus.recoveryIncomplete);
      expect(journals.journal.state, ActivationJournalState.rollbackFailed);
      expect(File(fx.livePath).existsSync(), isFalse);
      expect(File(fx.retiredPath).readAsBytesSync(),
          List<int>.filled(2048, 5));
      fx.expectPendingAndStagedUntouched();
    });

    test('no context: nothing is touched', () async {
      File(fx.retiredPath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.activationStarted);

      final e = (await recovery(withContext: false).recoverAtStartup())
          .entries
          .single;

      expect(e.status, CrashRecoveryStatus.contextUnavailable);
      expect(journals.journal.state, ActivationJournalState.activationStarted);
      expect(File(fx.livePath).existsSync(), isFalse);
      expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
    });
  });

  group('repeated startup recovery', () {
    test('second startup after a rollback does nothing', () async {
      File(fx.retiredPath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.activationStarted);
      final r = recovery();

      expect((await r.recoverAtStartup()).entries.single.status,
          CrashRecoveryStatus.rolledBack);
      final restoresAfterFirst = restoreCalls;
      final contextsAfterFirst = contextCalls;
      final stateAfterFirst = journals.journal.toJsonString();

      // The application then changes the live database normally.
      File(fx.livePath).writeAsBytesSync([1, 2, 3]);

      final second = await r.recoverAtStartup();
      expect(second.entries.single.status, CrashRecoveryStatus.notInterrupted);
      expect(second.allClear, isTrue);
      expect(restoreCalls, restoresAfterFirst);
      expect(contextCalls, contextsAfterFirst);
      expect(journals.journal.toJsonString(), stateAfterFirst);
      expect(File(fx.livePath).readAsBytesSync(), [1, 2, 3]);
    });

    test('second startup after a roll forward does nothing', () async {
      File(fx.livePath).writeAsBytesSync(_stagedBytes);
      File(fx.retiredPath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.activationStarted);
      final r = recovery();

      expect((await r.recoverAtStartup()).entries.single.status,
          CrashRecoveryStatus.rolledForward);
      final stateAfterFirst = journals.journal.toJsonString();

      final second = await r.recoverAtStartup();
      expect(second.entries.single.status, CrashRecoveryStatus.notInterrupted);
      expect(restoreCalls, 0);
      expect(journals.journal.toJsonString(), stateAfterFirst);
    });

    test('a new instance (next process start) is equally idempotent',
        () async {
      File(fx.retiredPath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.activationStarted);

      await recovery().recoverAtStartup();
      final calls = restoreCalls;
      final again = await recovery().recoverAtStartup();

      expect(again.entries.single.status, CrashRecoveryStatus.notInterrupted);
      expect(restoreCalls, calls);
      expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    });

    test('interrupted rollback is resumed exactly once', () async {
      File(fx.retiredPath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.rollbackStarted);
      final r = recovery();

      expect((await r.recoverAtStartup()).entries.single.status,
          CrashRecoveryStatus.rolledBack);
      expect(restoreCalls, 1);
      expect(journals.journal.state, ActivationJournalState.rolledBack);

      expect((await r.recoverAtStartup()).entries.single.status,
          CrashRecoveryStatus.notInterrupted);
      expect(restoreCalls, 1);
      expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    });

    test('rollback that finished its files but not its journal completes',
        () async {
      // Live already restored, retired gone, journal still rollbackStarted.
      File(fx.livePath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.rollbackStarted);

      final e = (await recovery().recoverAtStartup()).entries.single;

      expect(e.status, CrashRecoveryStatus.rolledBack);
      expect(e.fingerprintVerified, isTrue);
      expect(restoreCalls, 0);
      expect(journals.journal.state, ActivationJournalState.rolledBack);
    });

    test('prepared and activated journals are never touched',
        () async {
      for (final s in [
        ActivationJournalState.prepared,
        ActivationJournalState.activated,
      ]) {
        File(fx.livePath).writeAsBytesSync([4, 4, 4]);
        setJournal(s);
        final before = journals.journal.toJsonString();

        final e = (await recovery().recoverAtStartup()).entries.single;

        expect(e.status, CrashRecoveryStatus.notInterrupted);
        expect(journals.journal.toJsonString(), before);
        expect(File(fx.livePath).readAsBytesSync(), [4, 4, 4]);
      }
      expect(restoreCalls, 0);
      expect(contextCalls, 0);
    });
  });

  group('no concurrent recovery', () {
    test('two simultaneous recoveries: one runs, one is refused', () async {
      File(fx.retiredPath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.activationStarted);
      final r = recovery();

      final results = await Future.wait([
        r.recoverTransaction(_txn),
        r.recoverTransaction(_txn),
      ]);

      expect(
          results.where((e) => e.status == CrashRecoveryStatus.alreadyRunning),
          hasLength(1));
      expect(results.where((e) => e.status == CrashRecoveryStatus.rolledBack),
          hasLength(1));
      expect(restoreCalls, 1);
      expect(journals.journal.state, ActivationJournalState.rolledBack);
      expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    });

    test('a finished recovery releases the lock', () async {
      File(fx.retiredPath).writeAsBytesSync(_liveBytes);
      setJournal(ActivationJournalState.activationStarted);
      final r = recovery();

      await r.recoverTransaction(_txn);
      final again = await r.recoverTransaction(_txn);

      expect(again.status, CrashRecoveryStatus.notInterrupted);
    });
  });
}
