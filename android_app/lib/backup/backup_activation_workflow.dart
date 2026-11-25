import 'backup_activation_journal.dart'
    show ActivationJournalState, parseActivationJournalTimestamp;
import 'backup_activation_journal_store.dart' show ActivationJournalStore;
import 'backup_promotion_rollback.dart'
    show
        PromotionRollbackHandler,
        PromotionRollbackResult,
        PromotionRollbackStatus;
import 'backup_swap_engine.dart'
    show
        PreparedSwapPlan,
        SwapCopyEngine,
        SwapCopyResult,
        SwapIsolationRecoveryResult,
        SwapIsolationRollbackHandler,
        SwapRetireEngine,
        SwapRetireResult;

// Activation workflow: wires the EXISTING isolation-failure and
// promotion-failure rollback handlers into the swap steps.
//
// SCOPE: sequencing only. No file operation and no rollback logic is added
// here; every step is an existing engine / handler:
//   1 journal check   `ActivationJournalStore.read` must say `prepared`
//   2 copy            `SwapCopyEngine.copyStagedToPending`
//   3 journal         `prepared` -> `activationStarted` (existing store)
//   4 isolation       `SwapRetireEngine.retireLiveDatabase`
//                     on failure -> `SwapIsolationRollbackHandler.recover`
//   5 promotion       `PromotionRollbackHandler.promoteWithRollback`
//                     (it runs the promotion and its own rollback)
//
// STOP RULE: the first failed step ends the workflow. Later steps are never
// called, so no step runs on a failed predecessor.
//
// FINAL STATE: the existing activation journal records the outcome:
//   promoted                      activated
//   failure after the live file moved, recovered   rolledBack
//   recovery impossible           rollbackFailed (or rollbackStarted when a
//                                 repeat is possible: see handler results)
//   isolation failed, live file never moved        verificationFailed
//   (nothing to restore; the live database is untouched)
//
// NO DUPLICATE ROLLBACK
//   * At most ONE handler is ever invoked per run: isolation failure ends
//     the run before promotion exists; promotion failure is only reachable
//     after isolation succeeded.
//   * A transaction id runs at most once per workflow instance; a second
//     call is refused ([ActivationWorkflowStatus.alreadyRun]) without
//     touching anything.
//   * A journal that is not `prepared` (already started, rolled back, ...)
//     is refused before any file is touched.
//   * Both handlers re-read the journal, so even a separate instance cannot
//     roll back a transaction that already says `rolledBack`.
//
// Nothing is deleted. Database, pending, retired, staged and snapshot files
// are only handled by the reused engines.

/// Overall outcome of [ActivationWorkflow.activate].
enum ActivationWorkflowStatus {
  /// Promoted and verified; the journal records `activated`.
  activated,

  /// This transaction already ran in this workflow instance. Nothing done.
  alreadyRun,

  /// The journal is unreadable or not `prepared`. Nothing was touched.
  journalNotReady,

  /// Copy to pending failed. The live database was never touched.
  copyFailed,

  /// The journal could not be moved to `activationStarted`. The live
  /// database was not touched.
  activationNotStarted,

  /// Isolation failed before the live file moved (live database untouched).
  /// The journal records `verificationFailed` (or is unchanged if that
  /// write failed: see [ActivationWorkflowResult.journalState]).
  isolationFailed,

  /// Isolation failed after the live file moved; the isolation rollback
  /// handler restored the original database (journal `rolledBack`).
  isolationRolledBack,

  /// Isolation failed after the live file moved and recovery did not finish
  /// (see [ActivationWorkflowResult.isolationRecovery]).
  isolationRollbackFailed,

  /// Promotion failed; the promotion rollback restored the original
  /// database (journal `rolledBack`).
  promotionRolledBack,

  /// Promotion failed and its rollback did not restore the original
  /// database, or was impossible.
  promotionRollbackFailed,

  /// The promoted database is in place but the journal needs reconciling.
  reconcileRequired,
}

/// Result of [ActivationWorkflow.activate]. Never thrown.
class ActivationWorkflowResult {
  const ActivationWorkflowResult._(
    this.status, {
    this.copy,
    this.isolation,
    this.isolationRecovery,
    this.promotion,
    this.journalState,
    this.rollbackExecuted = false,
  });

  final ActivationWorkflowStatus status;
  final SwapCopyResult? copy;
  final SwapRetireResult? isolation;
  final SwapIsolationRecoveryResult? isolationRecovery;
  final PromotionRollbackResult? promotion;

  /// Final journal label as far as it could be read; null when unknown.
  final ActivationJournalState? journalState;

  /// True when a rollback handler ran in this call (at most one ever does).
  final bool rollbackExecuted;

  bool get isActivated => status == ActivationWorkflowStatus.activated;

  /// True when a verified original database is at the live path again.
  bool get restored =>
      status == ActivationWorkflowStatus.isolationRolledBack ||
      status == ActivationWorkflowStatus.promotionRolledBack;

  /// The workflow never deletes anything.
  bool get deletedAnything => false;
}

/// Runs copy, isolation and promotion with rollback handling.
class ActivationWorkflow {
  ActivationWorkflow({
    required this.journals,
    required this.copyEngine,
    required this.retireEngine,
    required this.isolationHandler,
    required this.promotionHandler,
    this.clock,
  });

  /// Existing journal store: only `read` and `advance` are used.
  final ActivationJournalStore journals;
  final SwapCopyEngine copyEngine;
  final SwapRetireEngine retireEngine;
  final SwapIsolationRollbackHandler isolationHandler;
  final PromotionRollbackHandler promotionHandler;

  /// Test seam for the journal timestamp. Default: `DateTime.now()`.
  final DateTime Function()? clock;

  /// Transactions this instance already started (never run twice).
  final Set<String> _started = <String>{};

  Future<ActivationWorkflowResult> activate(PreparedSwapPlan plan) async {
    final id = plan.transactionId;
    // Reserve the id synchronously: a concurrent second call is refused.
    if (!_started.add(id)) {
      return const ActivationWorkflowResult._(
          ActivationWorkflowStatus.alreadyRun);
    }
    try {
      // 1. journal must be `prepared`, before any file is touched
      final j = await journals.read(id);
      if (!j.isOk || j.journal!.state != ActivationJournalState.prepared) {
        return ActivationWorkflowResult._(
            ActivationWorkflowStatus.journalNotReady,
            journalState: j.state);
      }

      // 2. copy staged -> pending (live database never touched)
      final copy = await copyEngine.copyStagedToPending(plan);
      if (!copy.isSuccess) {
        return ActivationWorkflowResult._(ActivationWorkflowStatus.copyFailed,
            copy: copy, journalState: ActivationJournalState.prepared);
      }

      // 3. journal: prepared -> activationStarted, BEFORE the live file moves
      if (await _advance(id, ActivationJournalState.activationStarted) ==
          null) {
        return ActivationWorkflowResult._(
            ActivationWorkflowStatus.activationNotStarted,
            copy: copy,
            journalState: (await _safeState(id)));
      }

      // 4. isolation; a failure goes to the isolation rollback handler and
      //    ends the workflow
      final retired = await retireEngine.retireLiveDatabase(plan);
      if (!retired.isSuccess) {
        return await _isolationFailed(plan, copy, retired);
      }

      // 5. promotion; the promotion handler runs the promotion and, when it
      //    fails, its own rollback
      final promotion = await promotionHandler.promoteWithRollback(plan, retired);
      return await _fromPromotion(id, copy, retired, promotion);
    } catch (_) {
      // Nothing escapes; the journal is the source of truth.
      return ActivationWorkflowResult._(
          ActivationWorkflowStatus.reconcileRequired,
          journalState: await _safeState(id));
    }
  }

  Future<ActivationWorkflowResult> _isolationFailed(PreparedSwapPlan plan,
      SwapCopyResult copy, SwapRetireResult retired) async {
    final id = plan.transactionId;
    if (!SwapIsolationRollbackHandler.isPartialIsolationFailure(retired)) {
      // Live file never moved: nothing to restore. Record the failure.
      await _advance(id, ActivationJournalState.verificationFailed);
      return ActivationWorkflowResult._(
          ActivationWorkflowStatus.isolationFailed,
          copy: copy,
          isolation: retired,
          journalState: await _safeState(id));
    }
    final recovery = await isolationHandler.recover(plan, retired);
    return ActivationWorkflowResult._(
      recovery.isSuccess
          ? ActivationWorkflowStatus.isolationRolledBack
          : ActivationWorkflowStatus.isolationRollbackFailed,
      copy: copy,
      isolation: retired,
      isolationRecovery: recovery,
      journalState: recovery.journalState ?? await _safeState(id),
      rollbackExecuted: true,
    );
  }

  Future<ActivationWorkflowResult> _fromPromotion(
      String id,
      SwapCopyResult copy,
      SwapRetireResult retired,
      PromotionRollbackResult promotion) async {
    final ActivationWorkflowStatus status;
    switch (promotion.status) {
      case PromotionRollbackStatus.promoted:
        status = ActivationWorkflowStatus.activated;
      case PromotionRollbackStatus.rolledBack:
        status = ActivationWorkflowStatus.promotionRolledBack;
      case PromotionRollbackStatus.reconcileRequired:
        status = ActivationWorkflowStatus.reconcileRequired;
      case PromotionRollbackStatus.promotionNotAttempted:
      case PromotionRollbackStatus.rollbackFailed:
      case PromotionRollbackStatus.rollbackNotPossible:
        status = ActivationWorkflowStatus.promotionRollbackFailed;
    }
    return ActivationWorkflowResult._(status,
        copy: copy,
        isolation: retired,
        promotion: promotion,
        journalState: promotion.journalState ?? await _safeState(id),
        rollbackExecuted: promotion.rollbackAttempted);
  }

  Future<ActivationJournalState?> _safeState(String id) async {
    try {
      return (await journals.read(id)).state;
    } catch (_) {
      return null;
    }
  }

  /// Advances the existing journal; the new state, or null on failure.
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
