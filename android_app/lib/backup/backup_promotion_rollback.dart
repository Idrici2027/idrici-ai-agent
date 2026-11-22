import 'backup_recovery_guard.dart'
    show RecoveryGuard, RecoveryGuardResult;
import 'backup_activation_journal.dart' show ActivationJournalState;
import 'backup_activation_journal_store.dart' show ActivationJournalStore;
import 'backup_swap_engine.dart'
    show
        PreparedSwapPlan,
        SwapPromoteCode,
        SwapPromoteEngine,
        SwapPromoteResult,
        SwapRetireResult,
        SwapRollbackCode,
        SwapRollbackEngine,
        SwapRollbackResult;

// Rollback handling when Pending-to-Live promotion fails.
//
// SCOPE: coordinate two EXISTING operations. It runs
// `SwapPromoteEngine.promotePendingToLive`, detects that the promotion
// failed, and then runs `SwapRollbackEngine.rollback`. This file performs no
// file operation and no journal write itself; it adds no new rollback
// operation.
//
// WHAT THE REUSED ENGINES GUARANTEE
//   * Restore: `SwapRollbackEngine` verifies the Retired file (size,
//     SHA-256) BEFORE moving it, renames Retired -> Live only while the live
//     path is free, and verifies the restored Live file (size, SHA-256)
//     afterwards. A Live file that already exists is never overwritten.
//   * Journal: the rollback engine records `rollbackStarted` before touching
//     a file and `rolledBack` / `rollbackFailed` afterwards.
//   * Nothing is deleted. Pending, Staged and the snapshot are never touched
//     by the rollback.
//   * Both engines (and this handler, through [RecoveryGuard]) never let an
//     exception escape.
//
// DETECTION (first match wins)
//   promotion threw                      -> rollback attempted (the rollback
//                                           engine decides from the journal)
//   success                              -> [PromotionRollbackStatus.promoted]
//   retireNotCompleted / planInvalid /
//   journalNotReady                      -> nothing was attempted; no rollback
//   journalUpdateFailed                  -> Live holds the verified promoted
//                                           database; NO rollback, the caller
//                                           must reconcile the journal
//   every other code                     -> promotion failed after the live
//                                           database was isolated: rollback.
//
// The expected fingerprint of the original database is taken from the
// isolation result ([SwapRetireResult.retiredBytes] / `retiredSha256`).

/// Overall outcome of [PromotionRollbackHandler.promoteWithRollback].
enum PromotionRollbackStatus {
  /// Promotion succeeded; no rollback was needed.
  promoted,

  /// Promotion was refused before anything was attempted; nothing changed.
  promotionNotAttempted,

  /// The promoted database is in place but the journal could not record it
  /// (or the journal already says `activated`). No rollback was run.
  reconcileRequired,

  /// Promotion failed and the verified original database is at the live path;
  /// the journal records `rolledBack`.
  rolledBack,

  /// Promotion failed and the rollback did not restore the original
  /// database (see [PromotionRollbackResult.rollback]).
  rollbackFailed,

  /// Promotion failed but the original database's size / SHA-256 were not
  /// available, so no rollback was run.
  rollbackNotPossible,
}

/// Result of a promotion with rollback handling. Never thrown.
class PromotionRollbackResult {
  const PromotionRollbackResult._(
    this.status,
    this.promotion, {
    this.rollback,
  });

  final PromotionRollbackStatus status;

  /// The guarded promotion outcome (value, or the captured exception).
  final RecoveryGuardResult<SwapPromoteResult> promotion;

  /// The guarded rollback outcome; null when no rollback was attempted.
  final RecoveryGuardResult<SwapRollbackResult>? rollback;

  bool get rollbackAttempted => rollback != null;

  /// True when a verified original database is at the live path again.
  bool get restored => status == PromotionRollbackStatus.rolledBack;

  /// Journal label reported by the rollback (or the promotion when no
  /// rollback ran); null when unknown.
  ActivationJournalState? get journalState =>
      rollback?.value?.journalState ?? promotion.value?.journalState;

  /// This coordination never deletes anything.
  bool get deletedAnything => false;
}

/// Runs the promotion and rolls back when it fails.
class PromotionRollbackHandler {
  PromotionRollbackHandler({
    required this.promoteEngine,
    required this.rollbackEngine,
    required ActivationJournalStore journals,
  }) : _guard = RecoveryGuard(journals: journals);

  final SwapPromoteEngine promoteEngine;
  final SwapRollbackEngine rollbackEngine;
  final RecoveryGuard _guard;

  Future<PromotionRollbackResult> promoteWithRollback(
    PreparedSwapPlan plan,
    SwapRetireResult retired,
  ) async {
    final promotion = await _guard.promote(promoteEngine, plan, retired);

    final value = promotion.value;
    if (value != null) {
      if (value.isSuccess) {
        return PromotionRollbackResult._(
            PromotionRollbackStatus.promoted, promotion);
      }
      switch (value.code) {
        case SwapPromoteCode.retireNotCompleted:
        case SwapPromoteCode.planInvalid:
        case SwapPromoteCode.journalNotReady:
          return PromotionRollbackResult._(
              PromotionRollbackStatus.promotionNotAttempted, promotion);
        case SwapPromoteCode.journalUpdateFailed:
          return PromotionRollbackResult._(
              PromotionRollbackStatus.reconcileRequired, promotion);
        default:
          break;
      }
    }

    // Promotion failed (code or exception): restore the original database.
    final bytes = retired.retiredBytes;
    final sha = retired.retiredSha256;
    if (bytes == null || sha == null) {
      return PromotionRollbackResult._(
          PromotionRollbackStatus.rollbackNotPossible, promotion);
    }
    final rollback = await _guard.rollback(
      rollbackEngine,
      plan,
      expectedLiveBytes: bytes,
      expectedLiveSha256: sha,
    );
    return PromotionRollbackResult._(_classify(rollback), promotion,
        rollback: rollback);
  }

  static PromotionRollbackStatus _classify(
      RecoveryGuardResult<SwapRollbackResult> rollback) {
    final r = rollback.value;
    if (r == null) return PromotionRollbackStatus.rollbackFailed;
    if (r.isSuccess) return PromotionRollbackStatus.rolledBack;
    switch (r.code) {
      case SwapRollbackCode.activationSucceeded:
        return PromotionRollbackStatus.reconcileRequired;
      case SwapRollbackCode.notRequired:
        return PromotionRollbackStatus.promotionNotAttempted;
      default:
        return PromotionRollbackStatus.rollbackFailed;
    }
  }
}
