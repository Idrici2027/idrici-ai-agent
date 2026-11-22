import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_integrity.dart';
import 'package:idrici_ai/backup/backup_activation_journal.dart';
import 'package:idrici_ai/backup/backup_activation_journal_store.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_crash_recovery.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';
import 'package:idrici_ai/backup/backup_swap_engine.dart';

// Final activation integrity verification — WRITTEN, NOT EXECUTED (no
// Dart/Flutter SDK was available). Temporary directory only; in-memory
// journal store running the REAL ActivationJournal state machine.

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
  bool unreadable = false;
  int writes = 0;

  @override
  Future<ActivationJournalStoreResult> read(String transactionId) async {
    if (unreadable) {
      return const ActivationJournalStoreResult.failed(
          ActivationJournalStoreCode.journalMalformed);
    }
    return ActivationJournalStoreResult.ok(journal);
  }

  @override
  Future<ActivationJournalStoreResult> advance(
      String transactionId, ActivationJournalState to,
      {required String at, int? expectedLiveSizeBytes}) async {
    writes++;
    return const ActivationJournalStoreResult.failed(
        ActivationJournalStoreCode.writeFailed);
  }
}

class _Fixture {
  _Fixture(this.root, this.liveDir);
  final Directory root;
  final Directory liveDir;

  String get livePath => '${liveDir.path}/$_liveName';
  String get pendingPath => '${liveDir.path}/$_liveName.restore-$_txn.pending';
  String get retiredPath => '${liveDir.path}/$_liveName.restore-$_txn.retired';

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
      stagedDatabasePath: '${root.path}/staged/brain-staged.sqlite',
      stagedDatabaseSha256: stagedSha,
      stagedDatabaseSizeBytes: _stagedBytes.length,
      stagedSchemaVersion: 2,
      snapshotPath: '${root.path}/txn/live-snapshot.sqlite',
      snapshotSha256: 'a' * 64,
      pendingFileName: '$_liveName.restore-$_txn.pending',
      pendingPath: pendingPath,
      retiredFileName: '$_liveName.restore-$_txn.retired',
      retiredPath: retiredPath,
      readiness: r.readiness!,
    );
  }

  ActivationJournal journalIn(ActivationJournalState target,
      {String? stagedSha, int? expectedSize}) {
    var j = ActivationJournal.create(
      transactionId: _txn,
      stagingSessionId: 'session-1',
      snapshotSha256: 'a' * 64,
      stagedDatabaseSha256: stagedSha ?? _hex(_stagedBytes),
      createdAt: _t0,
    ).journal!;
    const S = ActivationJournalState.activationStarted;
    const V = ActivationJournalState.verificationFailed;
    const B = ActivationJournalState.rollbackStarted;
    final path = <ActivationJournalState, List<ActivationJournalState>>{
      ActivationJournalState.prepared: [],
      S: [S],
      V: [S, V],
      B: [S, V, B],
      ActivationJournalState.activated: [S, ActivationJournalState.activated],
      ActivationJournalState.rolledBack: [
        S,
        V,
        B,
        ActivationJournalState.rolledBack
      ],
      ActivationJournalState.rollbackFailed: [
        S,
        V,
        B,
        ActivationJournalState.rollbackFailed
      ],
    };
    for (final s in path[target]!) {
      j = j
          .advance(s,
              at: _t0,
              expectedLiveSizeBytes: s == S ? expectedSize : null)
          .journal!;
    }
    return j;
  }
}

/// name -> (bytes, mtime) of every file below [dir].
Map<String, String> _snapshot(Directory dir) {
  final out = <String, String>{};
  for (final e in dir.listSync(recursive: true, followLinks: false)) {
    if (e is File) {
      out[e.path] = '${_hex(e.readAsBytesSync())}|${e.lastModifiedSync()}';
    } else {
      out[e.path] = 'dir';
    }
  }
  return out;
}

void main() {
  late _Fixture fx;
  late _MemoryJournals journals;
  final origSha = _hex(_liveBytes);
  var withContext = true;

  ActivationIntegrityVerifier verifier() => ActivationIntegrityVerifier(
        journals: journals,
        contextFor: (id) async => withContext
            ? CrashRecoveryContext(
                plan: fx.plan(),
                originalBytes: _liveBytes.length,
                originalSha256: origSha)
            : null,
      );

  void setJournal(ActivationJournalState s, {int? expectedSize}) =>
      journals.journal = fx.journalIn(s, expectedSize: expectedSize);

  void live(List<int> b) => File(fx.livePath).writeAsBytesSync(b);
  void retired(List<int> b) => File(fx.retiredPath).writeAsBytesSync(b);
  void pending(List<int> b) => File(fx.pendingPath).writeAsBytesSync(b);

  Future<ActivationIntegrityReport> run() => verifier().verify(_txn);

  setUp(() {
    withContext = true;
    final root = Directory.systemTemp.createTempSync('activation_integrity_');
    final liveDir = Directory('${root.path}/live')..createSync();
    fx = _Fixture(root, liveDir);
    journals =
        _MemoryJournals(root, fx.journalIn(ActivationJournalState.prepared));
  });

  tearDown(() {
    if (fx.root.existsSync()) fx.root.deleteSync(recursive: true);
  });

  group('valid states', () {
    test('activated: live staged, retired original, no pending', () async {
      live(_stagedBytes);
      retired(_liveBytes);
      setJournal(ActivationJournalState.activated,
          expectedSize: _stagedBytes.length);

      final r = await run();

      expect(r.status, ActivationIntegrityStatus.verified);
      expect(r.reason, ActivationIntegrityReason.none);
      expect(r.isIntact, isTrue);
      expect(r.live, DatabaseFileState.matchesStaged);
      expect(r.retired, DatabaseFileState.matchesOriginal);
      expect(r.pending, DatabaseFileState.absent);
      expect(r.modifiedAnything, isFalse);
    });

    test('rolledBack: live original, retired gone, pending kept', () async {
      live(_liveBytes);
      pending(_stagedBytes);
      setJournal(ActivationJournalState.rolledBack);

      final r = await run();

      expect(r.status, ActivationIntegrityStatus.rolledBackVerified);
      expect(r.isIntact, isTrue);
    });
  });

  group('incomplete states', () {
    test('prepared: activation never started', () async {
      live(_liveBytes);
      pending(_stagedBytes);

      final r = await run();

      expect(r.status, ActivationIntegrityStatus.incomplete);
      expect(r.reason, ActivationIntegrityReason.activationNotStarted);
      expect(r.isIntact, isFalse);
    });

    test('activationStarted before isolation', () async {
      live(_liveBytes);
      pending(_stagedBytes);
      setJournal(ActivationJournalState.activationStarted);

      final r = await run();

      expect(r.status, ActivationIntegrityStatus.incomplete);
      expect(r.reason, ActivationIntegrityReason.activationInterrupted);
    });

    test('activationStarted after isolation (live missing)', () async {
      retired(_liveBytes);
      pending(_stagedBytes);
      setJournal(ActivationJournalState.activationStarted);

      final r = await run();

      expect(r.status, ActivationIntegrityStatus.incomplete);
      expect(r.live, DatabaseFileState.absent);
    });

    test('activationStarted after promotion, label missing', () async {
      live(_stagedBytes);
      retired(_liveBytes);
      setJournal(ActivationJournalState.activationStarted);

      final r = await run();

      expect(r.status, ActivationIntegrityStatus.incomplete);
      expect(r.isIntact, isFalse);
    });

    test('verificationFailed and rollbackStarted with a valid layout',
        () async {
      retired(_liveBytes);
      for (final s in [
        ActivationJournalState.verificationFailed,
        ActivationJournalState.rollbackStarted,
      ]) {
        setJournal(s);
        expect((await run()).status, ActivationIntegrityStatus.incomplete);
      }
    });

    test('rollbackFailed is reported as incomplete, files untouched',
        () async {
      retired(List<int>.filled(2048, 5));
      setJournal(ActivationJournalState.rollbackFailed);

      final r = await run();

      expect(r.status, ActivationIntegrityStatus.incomplete);
      expect(r.reason, ActivationIntegrityReason.rollbackFailed);
    });
  });

  group('inconsistent states', () {
    setUp(() {
      live(_stagedBytes);
      retired(_liveBytes);
      setJournal(ActivationJournalState.activated,
          expectedSize: _stagedBytes.length);
    });

    test('activated but live altered (same size)', () async {
      live(List<int>.filled(_stagedBytes.length, 9));
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.inconsistent);
      expect(r.reason, ActivationIntegrityReason.liveMismatch);
      expect(r.live, DatabaseFileState.other);
    });

    test('activated but live is still the original', () async {
      live(_liveBytes);
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.inconsistent);
      expect(r.live, DatabaseFileState.matchesOriginal);
    });

    test('activated but live missing', () async {
      File(fx.livePath).deleteSync();
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.inconsistent);
      expect(r.live, DatabaseFileState.absent);
    });

    test('activated but retired missing', () async {
      File(fx.retiredPath).deleteSync();
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.inconsistent);
      expect(r.reason, ActivationIntegrityReason.retiredMismatch);
    });

    test('activated but retired altered', () async {
      retired(List<int>.filled(2048, 5));
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.inconsistent);
      expect(r.reason, ActivationIntegrityReason.retiredMismatch);
    });

    test('activated but pending left over', () async {
      pending(_stagedBytes);
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.inconsistent);
      expect(r.reason, ActivationIntegrityReason.pendingMismatch);
    });

    test('live path is a directory', () async {
      File(fx.livePath).deleteSync();
      Directory(fx.livePath).createSync();
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.inconsistent);
      expect(r.reason, ActivationIntegrityReason.nonRegularFile);
    });

    test('journal staged digest differs from the plan', () async {
      journals.journal =
          fx.journalIn(ActivationJournalState.activated, stagedSha: 'b' * 64);
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.inconsistent);
      expect(r.reason, ActivationIntegrityReason.journalPlanMismatch);
    });

    test('journal expected live size differs from the plan', () async {
      setJournal(ActivationJournalState.activated, expectedSize: 17);
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.inconsistent);
      expect(r.reason, ActivationIntegrityReason.journalPlanMismatch);
    });

    test('rolledBack but live is not the original', () async {
      File(fx.retiredPath).deleteSync();
      setJournal(ActivationJournalState.rolledBack);
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.inconsistent);
      expect(r.reason, ActivationIntegrityReason.liveMismatch);
    });

    test('in-flight journal with an impossible layout', () async {
      // live staged, retired altered
      retired(List<int>.filled(2048, 5));
      setJournal(ActivationJournalState.activationStarted);
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.inconsistent);
      expect(r.reason, ActivationIntegrityReason.unexpectedLayout);
    });

    test('prepared journal but a retired file exists', () async {
      setJournal(ActivationJournalState.prepared);
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.inconsistent);
      expect(r.reason, ActivationIntegrityReason.retiredMismatch);
    });
  });

  group('unverifiable', () {
    test('no context is never reported as intact', () async {
      live(_stagedBytes);
      retired(_liveBytes);
      setJournal(ActivationJournalState.activated);
      withContext = false;
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.unverifiable);
      expect(r.reason, ActivationIntegrityReason.contextUnavailable);
      expect(r.isIntact, isFalse);
    });

    test('unreadable journal', () async {
      journals.unreadable = true;
      final r = await run();
      expect(r.status, ActivationIntegrityStatus.unverifiable);
      expect(r.reason, ActivationIntegrityReason.journalUnavailable);
    });
  });

  group('read-only', () {
    test('no file, journal or mtime changes in any scenario', () async {
      live(_stagedBytes);
      retired(_liveBytes);
      pending(_stagedBytes);
      final before = _snapshot(fx.root);
      for (final s in ActivationJournalState.values) {
        setJournal(s);
        await run();
      }
      withContext = false;
      await run();
      journals.unreadable = true;
      await run();

      expect(_snapshot(fx.root), before);
      expect(journals.writes, 0);
    });
  });
}
