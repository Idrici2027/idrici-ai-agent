import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'backup_activation_journal.dart' show ActivationJournalState;
import 'backup_activation_journal_store.dart' show ActivationJournalStore;
import 'backup_crash_recovery.dart'
    show CrashRecoveryContext, CrashRecoveryContextProvider;
import 'backup_swap_engine.dart' show PreparedSwapPlan;

// Final activation integrity verification.
//
// SCOPE: READ-ONLY. Compares the EXISTING activation journal of one restore
// transaction with the real files next to the live database (Live, Retired,
// Pending) and returns ONE explicit [ActivationIntegrityStatus]. It writes
// nothing: no journal transition, no rename, move, copy, repair, rollback or
// delete. Files are only inspected (type without following links, size and a
// streamed SHA-256). No SQLite is opened.
//
// REUSED, NOT DUPLICATED
//   * `ActivationJournalStore.read`   strict journal reader (only call made
//                                     on the store).
//   * `CrashRecoveryContext` / `CrashRecoveryContextProvider`  the same
//     supplier of the swap plan (paths, staged size / SHA-256) and of the
//     ORIGINAL database size / SHA-256, which the journal does not store.
//
// FINGERPRINTS: each of Live / Retired / Pending is classified as absent,
// not a regular file, unreadable, [DatabaseFileState.matchesStaged] (the
// staged database), [DatabaseFileState.matchesOriginal] (the database that
// was live before activation) or [DatabaseFileState.other]. Size is compared
// first; the digest is computed only when a size agrees.
//
// EXPECTED LAYOUT PER JOURNAL STATE (L = live, R = retired, P = pending)
//   activated        L staged, R original, P absent        -> verified
//   rolledBack       L original, R absent, P absent|staged -> rolledBackVerified
//   activationStarted / verificationFailed / rollbackStarted
//                    one of: L original, R absent, P absent|staged
//                            L absent,   R original, P absent|staged
//                            L staged,   R original, P absent
//                                                          -> incomplete
//                    any other layout                      -> inconsistent
//   prepared         R absent, P absent|staged             -> incomplete
//                    (activation never started); otherwise inconsistent
//   rollbackFailed   -> incomplete (known failure, files untouched)
// The journal itself must also agree with the plan: same transaction id,
// same staged SHA-256 and, when recorded, the same expected live fingerprint.
//
// LIMIT: after `activated` the application keeps using the live database, so
// its fingerprint stops equalling the staged one. Run this check right after
// activation / at startup, before the application resumes writing; a later
// run reports `inconsistent` (live no longer the staged database).
//
// STATUS `unverifiable` means nothing could be concluded (journal unreadable,
// no context, a file that could not be read). It is never reported as intact.
//
// PRIVACY: ids, labels and codes only. No paths, no content, no logging.

/// Final, explicit outcome of the verification.
enum ActivationIntegrityStatus {
  /// Journal `activated` and Live == staged, Retired == original, no Pending.
  verified,

  /// Journal `rolledBack` and Live == original.
  rolledBackVerified,

  /// Activation (or its rollback) is not finished; files and journal are
  /// consistent with an interruption or a known failure.
  incomplete,

  /// Journal and files contradict each other.
  inconsistent,

  /// Could not be determined (see [ActivationIntegrityReason]).
  unverifiable,
}

/// Why the status is what it is. Stable; never carries content.
enum ActivationIntegrityReason {
  none,
  activationNotStarted,
  activationInterrupted,
  rollbackFailed,
  journalUnavailable,
  contextUnavailable,
  journalPlanMismatch,
  fileUnreadable,
  nonRegularFile,
  liveMismatch,
  retiredMismatch,
  pendingMismatch,
  unexpectedLayout,
  internalError,
}

/// Fingerprint classification of one database file.
enum DatabaseFileState {
  absent,
  notRegularFile,
  unreadable,
  matchesStaged,
  matchesOriginal,
  other,
}

/// Result of [ActivationIntegrityVerifier.verify]. Never thrown.
class ActivationIntegrityReport {
  const ActivationIntegrityReport(
    this.transactionId,
    this.status,
    this.reason, {
    this.journalState,
    this.live,
    this.retired,
    this.pending,
  });

  final String transactionId;
  final ActivationIntegrityStatus status;
  final ActivationIntegrityReason reason;
  final ActivationJournalState? journalState;
  final DatabaseFileState? live;
  final DatabaseFileState? retired;
  final DatabaseFileState? pending;

  /// True only for [ActivationIntegrityStatus.verified] and
  /// [ActivationIntegrityStatus.rolledBackVerified].
  bool get isIntact =>
      status == ActivationIntegrityStatus.verified ||
      status == ActivationIntegrityStatus.rolledBackVerified;

  /// This verification never writes, renames, repairs or deletes anything.
  bool get modifiedAnything => false;
}

class ActivationIntegrityVerifier {
  ActivationIntegrityVerifier({
    required this.journals,
    required this.contextFor,
  });

  /// Existing journal store: only `read` is used.
  final ActivationJournalStore journals;
  final CrashRecoveryContextProvider contextFor;

  Future<ActivationIntegrityReport> verify(String transactionId) async {
    ActivationJournalState? state;
    try {
      final read = await journals.read(transactionId);
      if (!read.isOk) {
        return _r(transactionId, ActivationIntegrityStatus.unverifiable,
            ActivationIntegrityReason.journalUnavailable);
      }
      final journal = read.journal!;
      state = journal.state;
      final CrashRecoveryContext? ctx = await contextFor(transactionId);
      if (ctx == null || ctx.plan.transactionId != transactionId) {
        return _r(transactionId, ActivationIntegrityStatus.unverifiable,
            ActivationIntegrityReason.contextUnavailable,
            state: state);
      }
      final plan = ctx.plan;

      // Journal against plan.
      final fp = journal.expectedLiveFingerprint;
      if (journal.transactionId != transactionId ||
          journal.stagedDatabaseSha256 != plan.stagedDatabaseSha256 ||
          (fp != null &&
              (fp.sha256 != plan.stagedDatabaseSha256 ||
                  fp.sizeBytes != plan.stagedDatabaseSizeBytes))) {
        return _r(transactionId, ActivationIntegrityStatus.inconsistent,
            ActivationIntegrityReason.journalPlanMismatch,
            state: state);
      }

      // Files against the journal.
      final live = await _observe(plan.liveDatabasePath, plan, ctx);
      final retired = await _observe(plan.retiredPath, plan, ctx);
      final pending = await _observe(plan.pendingPath, plan, ctx);

      ActivationIntegrityReport out(
              ActivationIntegrityStatus s, ActivationIntegrityReason r) =>
          ActivationIntegrityReport(transactionId, s, r,
              journalState: state,
              live: live,
              retired: retired,
              pending: pending);

      for (final f in [live, retired, pending]) {
        if (f == DatabaseFileState.unreadable) {
          return out(ActivationIntegrityStatus.unverifiable,
              ActivationIntegrityReason.fileUnreadable);
        }
      }
      for (final f in [live, retired, pending]) {
        if (f == DatabaseFileState.notRegularFile) {
          return out(ActivationIntegrityStatus.inconsistent,
              ActivationIntegrityReason.nonRegularFile);
        }
      }

      const absent = DatabaseFileState.absent;
      const staged = DatabaseFileState.matchesStaged;
      const orig = DatabaseFileState.matchesOriginal;
      final pendingOk = pending == absent || pending == staged;

      switch (state) {
        case ActivationJournalState.activated:
          if (live != staged) {
            return out(ActivationIntegrityStatus.inconsistent,
                ActivationIntegrityReason.liveMismatch);
          }
          if (retired != orig) {
            return out(ActivationIntegrityStatus.inconsistent,
                ActivationIntegrityReason.retiredMismatch);
          }
          if (pending != absent) {
            return out(ActivationIntegrityStatus.inconsistent,
                ActivationIntegrityReason.pendingMismatch);
          }
          return out(ActivationIntegrityStatus.verified,
              ActivationIntegrityReason.none);
        case ActivationJournalState.rolledBack:
          if (live != orig) {
            return out(ActivationIntegrityStatus.inconsistent,
                ActivationIntegrityReason.liveMismatch);
          }
          if (retired != absent) {
            return out(ActivationIntegrityStatus.inconsistent,
                ActivationIntegrityReason.retiredMismatch);
          }
          if (!pendingOk) {
            return out(ActivationIntegrityStatus.inconsistent,
                ActivationIntegrityReason.pendingMismatch);
          }
          return out(ActivationIntegrityStatus.rolledBackVerified,
              ActivationIntegrityReason.none);
        case ActivationJournalState.prepared:
          if (retired != absent) {
            return out(ActivationIntegrityStatus.inconsistent,
                ActivationIntegrityReason.retiredMismatch);
          }
          if (!pendingOk) {
            return out(ActivationIntegrityStatus.inconsistent,
                ActivationIntegrityReason.pendingMismatch);
          }
          return out(ActivationIntegrityStatus.incomplete,
              ActivationIntegrityReason.activationNotStarted);
        case ActivationJournalState.rollbackFailed:
          return out(ActivationIntegrityStatus.incomplete,
              ActivationIntegrityReason.rollbackFailed);
        case ActivationJournalState.activationStarted:
        case ActivationJournalState.verificationFailed:
        case ActivationJournalState.rollbackStarted:
          final layoutOk = (live == orig && retired == absent && pendingOk) ||
              (live == absent && retired == orig && pendingOk) ||
              (live == staged && retired == orig && pending == absent);
          return layoutOk
              ? out(ActivationIntegrityStatus.incomplete,
                  ActivationIntegrityReason.activationInterrupted)
              : out(ActivationIntegrityStatus.inconsistent,
                  ActivationIntegrityReason.unexpectedLayout);
      }
    } catch (_) {
      return _r(transactionId, ActivationIntegrityStatus.unverifiable,
          ActivationIntegrityReason.internalError,
          state: state);
    }
  }

  ActivationIntegrityReport _r(String id, ActivationIntegrityStatus s,
          ActivationIntegrityReason r,
          {ActivationJournalState? state}) =>
      ActivationIntegrityReport(id, s, r, journalState: state);

  /// Read-only fingerprint classification. Links are never followed.
  Future<DatabaseFileState> _observe(
      String path, PreparedSwapPlan plan, CrashRecoveryContext ctx) async {
    try {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) return DatabaseFileState.absent;
      if (type != FileSystemEntityType.file) {
        return DatabaseFileState.notRegularFile;
      }
      final file = File(path);
      final size = await file.length();
      final isStagedSize = size == plan.stagedDatabaseSizeBytes;
      final isOrigSize = size == ctx.originalBytes;
      if (!isStagedSize && !isOrigSize) return DatabaseFileState.other;
      final digest = (await sha256.bind(file.openRead()).first).toString();
      if (isStagedSize && digest == plan.stagedDatabaseSha256) {
        return DatabaseFileState.matchesStaged;
      }
      if (isOrigSize && digest == ctx.originalSha256) {
        return DatabaseFileState.matchesOriginal;
      }
      return DatabaseFileState.other;
    } catch (_) {
      try {
        if (await FileSystemEntity.type(path, followLinks: false) ==
            FileSystemEntityType.notFound) {
          return DatabaseFileState.absent;
        }
      } catch (_) {}
      return DatabaseFileState.unreadable;
    }
  }
}
