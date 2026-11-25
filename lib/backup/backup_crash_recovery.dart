import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'backup_activation_journal.dart'
    show ActivationJournalState, parseActivationJournalTimestamp;
import 'backup_activation_journal_store.dart' show ActivationJournalStore;
import 'backup_recovery_guard.dart' show RecoveryGuard;
import 'backup_swap_engine.dart'
    show PreparedSwapPlan, SwapRollbackCode, SwapRollbackEngine;

// Automatic crash recovery of an interrupted database activation.
//
// SCOPE: at application startup, inspect the EXISTING activation journal of
// each restore transaction, detect an activation that never finished, and
// either finish it (roll forward) or hand it to the EXISTING rollback
// engine. This file adds no file operation of its own other than READING
// the live database to verify its fingerprint, and no rollback logic.
//
// REUSED, NOT DUPLICATED
//   * `ActivationJournalStore.read` / `.advance`  journal detection and the
//     one label this file writes (`activationStarted` -> `activated`).
//   * `SwapRollbackEngine.rollback` (through `RecoveryGuard`)  every
//     rollback: it writes `rollbackStarted` before touching a file, never
//     overwrites the live path, verifies the retired file before moving it,
//     and resumes an interrupted rollback.
//
// WHICH JOURNAL STATES ARE "INCOMPLETE"
//   activationStarted  crash somewhere between the start and the end of the
//                      swap. The live file decides:
//                        live == staged database  -> the promotion finished;
//                          only the journal label is missing: ROLL FORWARD
//                          (`activated`), accepted only after the live
//                          fingerprint was verified;
//                        anything else            -> ROLL BACK.
//   verificationFailed activation failed, rollback never started: ROLL BACK.
//   rollbackStarted    rollback interrupted: ROLL BACK again (resumed).
//   prepared / activated / rolledBack / rollbackFailed
//                      nothing in flight. NOT touched and NOT re-verified:
//                      after these states the application keeps using (and
//                      changing) the live database, so its fingerprint is
//                      no longer expected to equal anything recorded.
//
// SUCCESS IS ONLY ACCEPTED AFTER VERIFICATION: after a roll forward the live
// file must match the staged size / SHA-256; after a rollback it must match
// the original size / SHA-256. Otherwise the result is
// [CrashRecoveryStatus.fingerprintMismatch], never a success.
//
// IDEMPOTENT: a recovered transaction ends in `activated` or `rolledBack`,
// which are never recovered again, so a repeated startup does nothing. A
// transaction that could not finish keeps its non-terminal label and is
// retried by the next startup; every retry re-reads disk and journal.
//
// NO CONCURRENT EXECUTION: one recovery per instance at a time, and one per
// transaction id. A second call while one runs returns
// [CrashRecoveryStatus.alreadyRunning] without touching anything.
// LIMIT: this is an in-process guard (like the journal store's own queue);
// another process is only stopped by the journal store's
// `concurrentModification` check at write time.
//
// WHAT THE CALLER MUST SUPPLY: the in-memory `PreparedSwapPlan` does not
// survive a restart and the journal does not store the ORIGINAL database's
// size / SHA-256, so [CrashRecoveryContextProvider] must return both for a
// transaction (or null). Without a context nothing is touched.
//
// NOTHING IS DELETED: database, pending, retired, staged, snapshot and
// journal files are preserved. PRIVACY: ids, labels and codes only.

/// Everything needed to recover one transaction after a restart.
class CrashRecoveryContext {
  const CrashRecoveryContext({
    required this.plan,
    required this.originalBytes,
    required this.originalSha256,
  });

  final PreparedSwapPlan plan;

  /// Size / SHA-256 of the live database BEFORE activation (the isolation
  /// step's `SwapRetireResult.originalBytes` / `originalSha256`).
  final int originalBytes;
  final String originalSha256;
}

/// Returns the context of [transactionId], or null when it is unknown.
typedef CrashRecoveryContextProvider = Future<CrashRecoveryContext?> Function(
    String transactionId);

/// Outcome for one transaction.
enum CrashRecoveryStatus {
  /// Journal is not in an incomplete state (or unreadable). Nothing done.
  notInterrupted,

  /// Another recovery is running. Nothing done.
  alreadyRunning,

  /// No plan / original fingerprint available. Nothing touched.
  contextUnavailable,

  /// The promotion had finished; the journal now says `activated` and the
  /// live fingerprint matches the staged database.
  rolledForward,

  /// The original database is the live database again, fingerprint
  /// verified; the journal says `rolledBack`.
  rolledBack,

  /// The live file does not match the expected fingerprint after recovery.
  /// Nothing was deleted; the journal is left as the engines wrote it.
  fingerprintMismatch,

  /// The rollback did not finish (see [CrashRecoveryEntry.rollbackCode]);
  /// a later startup retries it.
  recoveryIncomplete,

  /// The journal label could not be written after a verified promotion.
  journalUpdateFailed,

  /// Unexpected error. Never carries a message.
  internalError,
}

class CrashRecoveryEntry {
  const CrashRecoveryEntry(
    this.transactionId,
    this.status, {
    this.journalState,
    this.rollbackCode,
    this.fingerprintVerified = false,
  });

  final String transactionId;
  final CrashRecoveryStatus status;

  /// Journal label after recovery when it could be read.
  final ActivationJournalState? journalState;
  final SwapRollbackCode? rollbackCode;

  /// True only when the live file was compared and matched.
  final bool fingerprintVerified;

  bool get recovered =>
      status == CrashRecoveryStatus.rolledForward ||
      status == CrashRecoveryStatus.rolledBack;

  /// Recovery never deletes anything.
  bool get deletedAnything => false;
}

/// Result of [CrashRecovery.recoverAtStartup].
class CrashRecoveryReport {
  const CrashRecoveryReport(this.entries);

  final List<CrashRecoveryEntry> entries;

  Iterable<CrashRecoveryEntry> get recovered =>
      entries.where((e) => e.recovered);

  /// True when no inspected transaction needs attention.
  bool get allClear => entries.every((e) =>
      e.status == CrashRecoveryStatus.notInterrupted || e.recovered);
}

class CrashRecovery {
  CrashRecovery({
    required this.journals,
    required this.contextFor,
    required this.rollbackEngine,
    Future<List<String>> Function()? listTransactionIds,
    this.clock,
  })  : _guard = RecoveryGuard(journals: journals),
        _list = listTransactionIds ??
            (() => journals.transactions.listTransactionIds());

  /// Existing journal store: only `read` and `advance` are used.
  final ActivationJournalStore journals;
  final CrashRecoveryContextProvider contextFor;

  /// Existing rollback engine; it performs every rollback.
  final SwapRollbackEngine rollbackEngine;

  /// Test seam for the journal timestamp. Default: `DateTime.now()`.
  final DateTime Function()? clock;

  final RecoveryGuard _guard;
  final Future<List<String>> Function() _list;

  bool _scanning = false;
  final Set<String> _running = <String>{};

  /// Startup entry point: inspects every known transaction. Never throws.
  Future<CrashRecoveryReport> recoverAtStartup() async {
    if (_scanning) return const CrashRecoveryReport(<CrashRecoveryEntry>[]);
    _scanning = true;
    final entries = <CrashRecoveryEntry>[];
    try {
      List<String> ids;
      try {
        ids = await _list();
      } catch (_) {
        ids = const <String>[];
      }
      for (final id in ids) {
        entries.add(await recoverTransaction(id));
      }
    } finally {
      _scanning = false;
    }
    return CrashRecoveryReport(entries);
  }

  /// Inspects and, if incomplete, recovers one transaction. Never throws.
  Future<CrashRecoveryEntry> recoverTransaction(String transactionId) async {
    if (!_running.add(transactionId)) {
      return CrashRecoveryEntry(
          transactionId, CrashRecoveryStatus.alreadyRunning);
    }
    try {
      return await _recover(transactionId);
    } catch (_) {
      return CrashRecoveryEntry(
          transactionId, CrashRecoveryStatus.internalError,
          journalState: await _safeState(transactionId));
    } finally {
      _running.remove(transactionId);
    }
  }

  Future<CrashRecoveryEntry> _recover(String id) async {
    // 1. inspect the journal
    final read = await journals.read(id);
    if (!read.isOk) {
      return CrashRecoveryEntry(id, CrashRecoveryStatus.notInterrupted);
    }
    final state = read.journal!.state;
    switch (state) {
      case ActivationJournalState.prepared:
      case ActivationJournalState.activated:
      case ActivationJournalState.rolledBack:
      case ActivationJournalState.rollbackFailed:
        return CrashRecoveryEntry(id, CrashRecoveryStatus.notInterrupted,
            journalState: state);
      case ActivationJournalState.activationStarted:
      case ActivationJournalState.verificationFailed:
      case ActivationJournalState.rollbackStarted:
        break;
    }

    // 2. what is needed to act
    final ctx = await contextFor(id);
    if (ctx == null || ctx.plan.transactionId != id) {
      return CrashRecoveryEntry(id, CrashRecoveryStatus.contextUnavailable,
          journalState: state);
    }
    final plan = ctx.plan;

    // 3. a promotion that finished before the crash: roll forward
    if (state == ActivationJournalState.activationStarted &&
        await _liveMatches(plan.liveDatabasePath, plan.stagedDatabaseSizeBytes,
            plan.stagedDatabaseSha256)) {
      return await _rollForward(id, plan);
    }

    // 4. everything else: the existing rollback engine
    final rb = await _guard.rollback(
      rollbackEngine,
      plan,
      expectedLiveBytes: ctx.originalBytes,
      expectedLiveSha256: ctx.originalSha256,
    );
    final value = rb.value;
    final after = await _safeState(id);
    if (value == null) {
      return CrashRecoveryEntry(id, CrashRecoveryStatus.internalError,
          journalState: after);
    }
    if (!value.isSuccess) {
      return CrashRecoveryEntry(id, CrashRecoveryStatus.recoveryIncomplete,
          journalState: value.journalState ?? after,
          rollbackCode: value.code);
    }
    // 5. success only after the original fingerprint is verified
    final verified = await _liveMatches(
        plan.liveDatabasePath, ctx.originalBytes, ctx.originalSha256);
    if (!verified) {
      return CrashRecoveryEntry(id, CrashRecoveryStatus.fingerprintMismatch,
          journalState: value.journalState ?? after,
          rollbackCode: value.code);
    }
    return CrashRecoveryEntry(id, CrashRecoveryStatus.rolledBack,
        journalState: value.journalState ?? after,
        rollbackCode: value.code,
        fingerprintVerified: true);
  }

  Future<CrashRecoveryEntry> _rollForward(
      String id, PreparedSwapPlan plan) async {
    final written = await _advance(id, ActivationJournalState.activated);
    if (written == null) {
      return CrashRecoveryEntry(id, CrashRecoveryStatus.journalUpdateFailed,
          journalState: await _safeState(id), fingerprintVerified: true);
    }
    // Verify again AFTER the label was written: accepted only if still true.
    final verified = await _liveMatches(plan.liveDatabasePath,
        plan.stagedDatabaseSizeBytes, plan.stagedDatabaseSha256);
    if (!verified) {
      return CrashRecoveryEntry(id, CrashRecoveryStatus.fingerprintMismatch,
          journalState: written);
    }
    return CrashRecoveryEntry(id, CrashRecoveryStatus.rolledForward,
        journalState: written, fingerprintVerified: true);
  }

  /// Read-only: regular file (no link), same size, same SHA-256.
  Future<bool> _liveMatches(String path, int bytes, String sha) async {
    try {
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      final f = File(path);
      if (await f.length() != bytes) return false;
      return (await sha256.bind(f.openRead()).first).toString() == sha;
    } catch (_) {
      return false;
    }
  }

  Future<ActivationJournalState?> _safeState(String id) async {
    try {
      return (await journals.read(id)).state;
    } catch (_) {
      return null;
    }
  }

  Future<ActivationJournalState?> _advance(
      String id, ActivationJournalState to) async {
    try {
      final current = await journals.read(id);
      if (!current.isOk) return null;
      var at = (clock ?? DateTime.now)().toUtc();
      final updated =
          parseActivationJournalTimestamp(current.journal!.updatedAt);
      if (updated != null && at.isBefore(updated)) at = updated;
      final r = await journals.advance(id, to, at: at.toIso8601String());
      return r.isOk ? r.state : null;
    } catch (_) {
      return null;
    }
  }
}
