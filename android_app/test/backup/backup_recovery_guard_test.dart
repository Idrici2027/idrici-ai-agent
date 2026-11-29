import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_journal.dart';
import 'package:idrici_ai/backup/backup_activation_journal_store.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_recovery_guard.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';
import 'package:idrici_ai/backup/backup_swap_engine.dart';

// WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// Focused tests of RecoveryGuard: handled exceptions, explicit error results,
// preserved cause and journal state, and pass-through of normal results.

const _txn = 'txn_1-A';
const _t0 = '2026-03-04T05:06:07Z';
const _sha = 'a';

class _Journals extends ActivationJournalStore {
  _Journals(Directory root, this.journal, {this.readThrows = false})
      : super(transactions: RestoreTransactionStore(root: root));

  ActivationJournal journal;
  bool readThrows;
  int reads = 0;
  int advances = 0;

  @override
  Future<ActivationJournalStoreResult> read(String transactionId) async {
    reads++;
    if (readThrows) throw StateError('journal read exploded');
    return ActivationJournalStoreResult.ok(journal);
  }

  @override
  Future<ActivationJournalStoreResult> advance(
      String transactionId, ActivationJournalState to,
      {required String at}) async {
    advances++;
    return ActivationJournalStoreResult.ok(journal);
  }
}

class _ThrowingRollback extends SwapRollbackEngine {
  _ThrowingRollback(ActivationJournalStore j, this.error) : super(journals: j);
  final Object error;
  @override
  Future<SwapRollbackResult> rollback(PreparedSwapPlan plan,
          {required int expectedLiveBytes,
          required String expectedLiveSha256}) async =>
      throw error;
}

PreparedSwapPlan _plan(Directory root) {
  final r = ActivationReadiness.create(
    transactionId: _txn,
    stagingSessionId: 'session-1',
    activeDatabaseFileName: 'db',
    snapshotSha256: _sha * 64,
    activeSchemaVersion: 2,
    stagedSchemaVersion: 2,
    stagedDatabaseSha256: _sha * 64,
    snapshotVerification: ActivationVerificationStatus.verified,
    stagedVerification: ActivationVerificationStatus.verified,
    status: ActivationReadinessStatus.ready,
  );
  final p = root.path;
  return PreparedSwapPlan(
    transactionId: _txn,
    stagingSessionId: 'session-1',
    activeDatabaseFileName: 'db',
    activeSchemaVersion: 2,
    liveDatabasePath: '$p/live/db',
    stagedDatabasePath: '$p/staged/s.sqlite',
    stagedDatabaseSha256: _sha * 64,
    stagedDatabaseSizeBytes: 1,
    stagedSchemaVersion: 2,
    snapshotPath: '$p/txn/snap.sqlite',
    snapshotSha256: _sha * 64,
    pendingFileName: 'db.pending',
    pendingPath: '$p/live/db.pending',
    retiredFileName: 'db.retired',
    retiredPath: '$p/live/db.retired',
    readiness: r.readiness!,
  );
}

ActivationJournal _journalStarted() {
  var j = ActivationJournal.create(
    transactionId: _txn,
    stagingSessionId: 'session-1',
    snapshotSha256: _sha * 64,
    stagedDatabaseSha256: _sha * 64,
    createdAt: _t0,
  ).journal!;
  return j.advance(ActivationJournalState.activationStarted, at: _t0).journal!;
}

void main() {
  late Directory root;
  late _Journals journals;
  late RecoveryGuard guard;

  setUp(() {
    root = Directory.systemTemp.createTempSync('recovery_guard_test_');
    journals = _Journals(root, _journalStarted());
    guard = RecoveryGuard(journals: journals);
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('normal result is passed through unchanged', () async {
    final r = await guard.run(
        RecoveryOperationKind.activation, _txn, () async => 42);
    expect(r.completed, isTrue);
    expect(r.hasError, isFalse);
    expect(r.value, 42);
    expect(r.error, isNull);
    expect(journals.reads, 0);
  });

  test('async exception becomes an explicit error result', () async {
    final cause = const FileSystemException('disk gone');
    final r = await guard.run<int>(
        RecoveryOperationKind.activation, _txn, () async => throw cause);
    expect(r.completed, isFalse);
    expect(r.hasError, isTrue);
    expect(r.value, isNull);
    final e = r.error!;
    expect(e.operation, RecoveryOperationKind.activation);
    expect(e.transactionId, _txn);
    expect(identical(e.cause, cause), isTrue);
    expect(e.causeType, 'FileSystemException');
    expect(e.stackTrace, isNotNull);
  });

  test('synchronous throw inside the operation is also handled', () async {
    final r = await guard.run<int>(
        RecoveryOperationKind.rollback, _txn, () => throw ArgumentError('x'));
    expect(r.hasError, isTrue);
    expect(r.error!.cause, isA<ArgumentError>());
    expect(r.error!.operation, RecoveryOperationKind.rollback);
  });

  test('Error (not only Exception) is captured', () async {
    final r = await guard.run<void>(
        RecoveryOperationKind.rollback, _txn, () async => throw StateError('s'));
    expect(r.error!.cause, isA<StateError>());
  });

  test('non-Exception thrown objects keep their identity', () async {
    final r = await guard.run<void>(
        RecoveryOperationKind.rollback, _txn, () async => throw 'plain string');
    expect(r.error!.cause, 'plain string');
    expect(r.error!.causeType, 'String');
  });

  test('operation state: journal state at the time of failure is kept',
      () async {
    final r = await guard.run<void>(RecoveryOperationKind.activation, _txn,
        () async => throw StateError('boom'));
    expect(r.error!.journalState, ActivationJournalState.activationStarted);
    expect(r.error!.journalStateUnavailable, isFalse);
  });

  test('guard only reads the journal: it never advances it', () async {
    await guard.run<void>(RecoveryOperationKind.activation, _txn,
        () async => throw StateError('boom'));
    expect(journals.advances, 0);
    expect(journals.journal.state, ActivationJournalState.activationStarted);
  });

  test('journal read that throws does not interrupt error handling', () async {
    journals.readThrows = true;
    final cause = StateError('original');
    final r = await guard.run<void>(
        RecoveryOperationKind.rollback, _txn, () async => throw cause);
    expect(r.hasError, isTrue);
    expect(identical(r.error!.cause, cause), isTrue);
    expect(r.error!.journalState, isNull);
    expect(r.error!.journalStateUnavailable, isTrue);
  });

  test('toString is content-free (no cause message)', () async {
    final r = await guard.run<void>(RecoveryOperationKind.rollback, _txn,
        () async => throw StateError('secret-content'));
    final s = r.error.toString();
    expect(s, contains('rollback'));
    expect(s, contains(_txn));
    expect(s, contains('StateError'));
    expect(s, isNot(contains('secret-content')));
  });

  test('guarded rollback: throwing engine yields error result, no throw',
      () async {
    final cause = StateError('engine exploded');
    final r = await guard.rollback(
      _ThrowingRollback(journals, cause),
      _plan(root),
      expectedLiveBytes: 1,
      expectedLiveSha256: _sha * 64,
    );
    expect(r.hasError, isTrue);
    expect(r.error!.operation, RecoveryOperationKind.rollback);
    expect(r.error!.transactionId, _txn);
    expect(identical(r.error!.cause, cause), isTrue);
    expect(r.error!.journalState, ActivationJournalState.activationStarted);
  });

  test('guarded rollback: engine result codes pass through as values',
      () async {
    // Journal is `activationStarted`; the real engine handles this itself
    // (it never throws) and the guard must not turn it into an error.
    final engine = SwapRollbackEngine(journals: journals);
    final r = await guard.rollback(
      engine,
      _plan(root),
      expectedLiveBytes: 1,
      expectedLiveSha256: _sha * 64,
    );
    expect(r.hasError, isFalse);
    expect(r.value, isA<SwapRollbackResult>());
  });
}
