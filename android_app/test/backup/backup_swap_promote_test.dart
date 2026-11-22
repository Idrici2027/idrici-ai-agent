import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_journal.dart';
import 'package:idrici_ai/backup/backup_activation_journal_store.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';
import 'package:idrici_ai/backup/backup_swap_engine.dart';

// Part 3C3-B5 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// Focused tests of SwapPromoteEngine.promotePendingToLive. Temporary
// directory only; files are plain bytes. The journal store is replaced by an
// in-memory subclass that runs the REAL ActivationJournal state machine, so
// no restore transaction needs to be prepared.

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

void main() {
  late _Fixture fx;
  late _MemoryJournals journals;

  SwapPromoteEngine engine({
    Future<void> Function(String, String)? promoteFile,
  }) =>
      SwapPromoteEngine(
        journals: journals,
        promoteFile: promoteFile,
        clock: () => DateTime.utc(2026, 3, 4, 5, 6, 9),
      );

  setUp(() {
    final root = Directory.systemTemp.createTempSync('swap_promote_test_');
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

  test('success: pending promoted, verified, journal -> activated', () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final r = await engine().promotePendingToLive(plan, retired);
    expect(r.code, SwapPromoteCode.success);
    expect(r.isSuccess, isTrue);
    expect(r.promoted, isTrue);
    expect(r.journalUpdated, isTrue);
    expect(r.journalState, ActivationJournalState.activated);
    expect(r.deletedAnything, isFalse);
    expect(journals.journal.state, ActivationJournalState.activated);
    expect(File(fx.livePath).readAsBytesSync(), _stagedBytes);
    expect(File(fx.pendingPath).existsSync(), isFalse);
    fx.expectRecoveryIntact();
  });

  test('retire step not successful -> refused, nothing changes', () async {
    final plan = fx.plan();
    // Isolation never ran; a result from a failed isolation is used.
    File(fx.retiredPath).writeAsBytesSync([1]);
    final failedRetire = await const SwapRetireEngine().retireLiveDatabase(plan);
    expect(failedRetire.isSuccess, isFalse);
    final r = await engine().promotePendingToLive(plan, failedRetire);
    expect(r.code, SwapPromoteCode.retireNotCompleted);
    expect(journals.journal.state, ActivationJournalState.activationStarted);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
  });

  test('missing pending: failure, journal verificationFailed, retired kept',
      () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    File(fx.pendingPath).deleteSync();
    final r = await engine().promotePendingToLive(plan, retired);
    expect(r.code, SwapPromoteCode.pendingMissing);
    expect(r.promoted, isFalse);
    expect(r.journalState, ActivationJournalState.verificationFailed);
    expect(File(fx.livePath).existsSync(), isFalse);
    fx.expectRecoveryIntact();
  });

  test('pending hash mismatch (same size): not promoted, files kept',
      () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final corrupt = List<int>.filled(_stagedBytes.length, 0x11);
    File(fx.pendingPath).writeAsBytesSync(corrupt);
    final r = await engine().promotePendingToLive(plan, retired);
    expect(r.code, SwapPromoteCode.pendingHashMismatch);
    expect(r.promoted, isFalse);
    expect(journals.journal.state, ActivationJournalState.verificationFailed);
    expect(File(fx.livePath).existsSync(), isFalse);
    expect(File(fx.pendingPath).readAsBytesSync(), corrupt);
    fx.expectRecoveryIntact();
  });

  test('existing live database is never overwritten', () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final intruder = [4, 4, 4];
    File(fx.livePath).writeAsBytesSync(intruder);
    final r = await engine().promotePendingToLive(plan, retired);
    expect(r.code, SwapPromoteCode.liveAlreadyExists);
    expect(r.promoted, isFalse);
    expect(journals.journal.state, ActivationJournalState.verificationFailed);
    expect(File(fx.livePath).readAsBytesSync(), intruder);
    expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
    fx.expectRecoveryIntact();
  });

  test('promotion (rename) failure: pending and retired preserved', () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final r = await engine(promoteFile: (from, to) async {
      throw const FileSystemException('simulated rename failure');
    }).promotePendingToLive(plan, retired);
    expect(r.code, SwapPromoteCode.promotionFailed);
    expect(r.promoted, isFalse);
    expect(r.journalState, ActivationJournalState.verificationFailed);
    expect(File(fx.livePath).existsSync(), isFalse);
    expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
    fx.expectRecoveryIntact();
  });

  test('promoted file corrupted: renamed back to pending, retired kept',
      () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    final r = await engine(promoteFile: (from, to) async {
      await File(from).rename(to);
      File(to).writeAsBytesSync(List<int>.filled(_stagedBytes.length, 0x77));
    }).promotePendingToLive(plan, retired);
    expect(r.code, SwapPromoteCode.liveHashMismatch);
    expect(r.promoted, isFalse);
    expect(r.promotionUndone, isTrue);
    expect(journals.journal.state, ActivationJournalState.verificationFailed);
    expect(File(fx.livePath).existsSync(), isFalse);
    expect(File(fx.pendingPath).existsSync(), isTrue);
    fx.expectRecoveryIntact();
  });

  test('journal not activationStarted -> refused before any file change',
      () async {
    final plan = fx.plan();
    final retired = await fx.isolate(plan);
    journals.journal = ActivationJournal.create(
      transactionId: _txn,
      stagingSessionId: 'session-1',
      snapshotSha256: 'a' * 64,
      stagedDatabaseSha256: _hex(_stagedBytes),
      createdAt: _t1,
    ).journal!;
    final r = await engine().promotePendingToLive(plan, retired);
    expect(r.code, SwapPromoteCode.journalNotReady);
    expect(journals.journal.state, ActivationJournalState.prepared);
    expect(File(fx.livePath).existsSync(), isFalse);
    expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
    fx.expectRecoveryIntact();
  });
}
