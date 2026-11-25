import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'backup_activation_journal.dart' show ActivationJournalState;
import 'backup_activation_journal_store.dart' show ActivationJournalStore;
import 'backup_activation_workflow.dart'
    show ActivationWorkflow, ActivationWorkflowResult, ActivationWorkflowStatus;
import 'backup_crash_recovery.dart' show CrashRecoveryContext;
import 'backup_migration_activation_plan.dart'
    show MigrationActivationPlanPreparer;
import 'backup_staged_verifier.dart'
    show StagedDatabaseVerifier, StagedVerificationCode;
import 'backup_staging.dart' show StagedBackup;
import 'backup_swap_engine.dart' show PreparedSwapPlan;

// Migration database ACTIVATION.
//
// SCOPE: executes the STORED activation plan (B43, `activation-plan.json`)
// with the EXISTING [ActivationWorkflow] (copy -> journal activationStarted ->
// isolation -> promotion, with the existing isolation / promotion rollback
// handlers). This file adds NO activation, copy, rename, rollback or recovery
// logic of its own; it only
//   1 reads the stored plan strictly (B43 `read`),
//   2 requires the journal to be `prepared`,
//   2b (B61/B62) PRE-ACTIVATION INTEGRITY GATE: the EXISTING
//     [StagedDatabaseVerifier] (B2A: regular file, size and SHA-256, SQLite
//     header, read-only open, integrity_check, schema version, tables,
//     indexes, definitions) is called on the staged database, described by
//     the PLAN's own metadata (`stagedDatabasePath`, `stagedDatabaseSizeBytes`,
//     `stagedDatabaseSha256`, `stagedSchemaVersion`), immediately before
//     anything else happens. Any failure refuses activation as `notStarted`
//     with an explicit code (`stagedSizeMismatch` / `stagedHashMismatch` /
//     `stagedDatabaseUnreadable` / `stagedIntegrityInvalid`, plus the
//     verifier's own code in `stagedVerificationCode`) BEFORE the live file
//     is read, the recovery context is registered or the workflow is called:
//     the live database, the journal (still `prepared`) and every other file
//     stay untouched; nothing is deleted. The staged file is only read.
//     The workflow's own copy / promotion checks, rollback and the crash
//     recovery are unchanged.
//   3 fingerprints the live file READ-ONLY (size + SHA-256) and hands that,
//     with the plan, to [registerRecoveryContext] BEFORE anything is touched,
//     because the existing crash recovery (B34) and integrity check (B35)
//     need the original fingerprint and it is not kept in the journal,
//   4 calls `ActivationWorkflow.activate(plan)` once,
//   5 maps the workflow result to an explicit [MigrationActivationResult].
//
// PROTECTIONS KEPT: the workflow's stop-on-first-failure rule, journal-first
// ordering, single rollback per transaction and the crash recovery on
// restart work unchanged. If the registration callback fails, activation is
// NOT started.
//
// NOTHING IS DELETED: retired database, pending/staged files, snapshot,
// journal and recovery files stay where the workflow left them.

enum MigrationActivationStatus {
  /// Promoted; the journal records `activated`.
  activated,

  /// Failed; the original database is live again (journal `rolledBack`).
  rolledBack,

  /// Refused before any file was touched (no stored plan, journal not
  /// `prepared`, unreadable live file, recovery context not registered).
  notStarted,

  /// Failed after changes started and the original was NOT verified as
  /// restored, or the journal needs reconciling. Crash recovery / manual
  /// attention is required; nothing was deleted.
  recoveryRequired,
}

enum MigrationActivationCode {
  none,
  planUnavailable,
  journalNotPrepared,
  liveDatabaseUnreadable,

  /// B61: the staged database is missing, not a regular file or unreadable.
  stagedDatabaseUnreadable,

  /// B62: the staged database failed another integrity check of the existing
  /// verifier (header, SQLite integrity, schema version, tables, indexes,
  /// definitions, session shape); see `stagedVerificationCode`.
  stagedIntegrityInvalid,

  /// B61: the staged database size differs from the prepared plan.
  stagedSizeMismatch,

  /// B61: the staged database SHA-256 differs from the prepared plan.
  stagedHashMismatch,
  recoveryContextNotRegistered,
  alreadyRun,
  copyFailed,
  activationNotStarted,
  isolationFailed,
  isolationRolledBack,
  isolationRollbackFailed,
  promotionRolledBack,
  promotionRollbackFailed,
  reconcileRequired,
  internalError,
}

class MigrationActivationResult {
  const MigrationActivationResult._(this.status, this.code,
      {this.plan,
      this.workflow,
      this.recoveryContext,
      this.journalState,
      this.stagedVerificationCode});

  final MigrationActivationStatus status;
  final MigrationActivationCode code;
  final PreparedSwapPlan? plan;

  /// The existing workflow's own result (null when not started).
  final ActivationWorkflowResult? workflow;

  /// Plan + original live fingerprint, as needed by crash recovery.
  final CrashRecoveryContext? recoveryContext;
  final ActivationJournalState? journalState;

  /// B62: the existing staged verifier's code when the pre-activation gate
  /// refused activation (null otherwise).
  final StagedVerificationCode? stagedVerificationCode;

  /// A pre-activation validation failure: nothing (Live included) was touched.
  bool get isValidationFailure => stagedVerificationCode != null;

  bool get isActivated => status == MigrationActivationStatus.activated;
  bool get rollbackExecuted => workflow?.rollbackExecuted ?? false;

  /// Retired databases and recovery files are never deleted.
  bool get deletedAnything => false;
}

class MigrationActivationExecutor {
  MigrationActivationExecutor({
    required this.plans,
    required this.journals,
    required this.workflow,
    required this.registerRecoveryContext,
    this.stagedVerifier = const StagedDatabaseVerifier(),
  });

  /// B62: the existing staged-database integrity validator (used unchanged).
  final StagedDatabaseVerifier stagedVerifier;

  /// B43 preparer: only `read` is used.
  final MigrationActivationPlanPreparer plans;
  final ActivationJournalStore journals;

  /// The existing workflow, used unchanged.
  final ActivationWorkflow workflow;

  /// Must make [CrashRecoveryContext] available to the startup recovery
  /// (`CrashRecoveryContextProvider`) before activation starts. Returns
  /// false when it could not be kept; activation is then not started.
  final Future<bool> Function(CrashRecoveryContext context)
      registerRecoveryContext;

  Future<MigrationActivationResult> activate(String transactionId) async {
    PreparedSwapPlan? plan;
    try {
      plan = await plans.read(transactionId);
      if (plan == null) return _no(MigrationActivationCode.planUnavailable);

      final j = await journals.read(transactionId);
      if (!j.isOk || j.state != ActivationJournalState.prepared) {
        return _no(MigrationActivationCode.journalNotPrepared,
            plan: plan, state: j.state);
      }

      // B62: pre-activation integrity gate, before any Live operation.
      final gate = await _stagedGate(plan);
      if (gate != null) {
        return MigrationActivationResult._(
            MigrationActivationStatus.notStarted, gate.$1,
            plan: plan, stagedVerificationCode: gate.$2);
      }

      final fp = await _fingerprint(plan.liveDatabasePath);
      if (fp == null) {
        return _no(MigrationActivationCode.liveDatabaseUnreadable, plan: plan);
      }
      final ctx = CrashRecoveryContext(
          plan: plan, originalBytes: fp.$1, originalSha256: fp.$2);
      var registered = false;
      try {
        registered = await registerRecoveryContext(ctx);
      } catch (_) {}
      if (!registered) {
        return _no(MigrationActivationCode.recoveryContextNotRegistered,
            plan: plan);
      }

      final r = await workflow.activate(plan);
      return _map(plan, ctx, r);
    } catch (_) {
      return MigrationActivationResult._(
          MigrationActivationStatus.recoveryRequired,
          MigrationActivationCode.internalError,
          plan: plan);
    }
  }

  MigrationActivationResult _no(MigrationActivationCode code,
          {PreparedSwapPlan? plan, ActivationJournalState? state}) =>
      MigrationActivationResult._(MigrationActivationStatus.notStarted, code,
          plan: plan, journalState: state);

  MigrationActivationResult _map(PreparedSwapPlan plan, CrashRecoveryContext ctx,
      ActivationWorkflowResult r) {
    final (MigrationActivationStatus, MigrationActivationCode) m =
        switch (r.status) {
      ActivationWorkflowStatus.activated => (
          MigrationActivationStatus.activated,
          MigrationActivationCode.none
        ),
      ActivationWorkflowStatus.isolationRolledBack => (
          MigrationActivationStatus.rolledBack,
          MigrationActivationCode.isolationRolledBack
        ),
      ActivationWorkflowStatus.promotionRolledBack => (
          MigrationActivationStatus.rolledBack,
          MigrationActivationCode.promotionRolledBack
        ),
      // Nothing touched the live file in these (workflow guarantees it).
      ActivationWorkflowStatus.alreadyRun => (
          MigrationActivationStatus.notStarted,
          MigrationActivationCode.alreadyRun
        ),
      ActivationWorkflowStatus.journalNotReady => (
          MigrationActivationStatus.notStarted,
          MigrationActivationCode.journalNotPrepared
        ),
      ActivationWorkflowStatus.copyFailed => (
          MigrationActivationStatus.notStarted,
          MigrationActivationCode.copyFailed
        ),
      ActivationWorkflowStatus.activationNotStarted => (
          MigrationActivationStatus.notStarted,
          MigrationActivationCode.activationNotStarted
        ),
      ActivationWorkflowStatus.isolationFailed => (
          MigrationActivationStatus.notStarted,
          MigrationActivationCode.isolationFailed
        ),
      ActivationWorkflowStatus.isolationRollbackFailed => (
          MigrationActivationStatus.recoveryRequired,
          MigrationActivationCode.isolationRollbackFailed
        ),
      ActivationWorkflowStatus.promotionRollbackFailed => (
          MigrationActivationStatus.recoveryRequired,
          MigrationActivationCode.promotionRollbackFailed
        ),
      ActivationWorkflowStatus.reconcileRequired => (
          MigrationActivationStatus.recoveryRequired,
          MigrationActivationCode.reconcileRequired
        ),
    };
    return MigrationActivationResult._(m.$1, m.$2,
        plan: plan,
        workflow: r,
        recoveryContext: ctx,
        journalState: r.journalState);
  }

  /// B62: runs the existing [StagedDatabaseVerifier] on the staged database
  /// as the PLAN describes it (null = passed). Read-only; never touches the
  /// live file. Size and SHA-256 failures keep their explicit codes.
  Future<(MigrationActivationCode, StagedVerificationCode)?> _stagedGate(
      PreparedSwapPlan plan) async {
    final path = plan.stagedDatabasePath;
    final cut = path.lastIndexOf(Platform.pathSeparator);
    final session = StagedBackup(
      sessionId: plan.stagingSessionId,
      sessionDirectory: cut < 0 ? '' : path.substring(0, cut),
      databasePath: path,
      // Not used by the verifier (it checks file, size, SHA-256, version).
      backupId: '',
      brainId: '',
      sourceSchemaVersion: plan.stagedSchemaVersion,
      formatVersion: 0,
      databaseSha256: plan.stagedDatabaseSha256,
      databaseSizeBytes: plan.stagedDatabaseSizeBytes,
      stagedAt: '',
    );
    final r = await stagedVerifier.verify(session);
    if (r.isBasicVerified) return null;
    final code = r.code ?? StagedVerificationCode.internalError;
    switch (code) {
      case StagedVerificationCode.databaseMissing:
      case StagedVerificationCode.databaseUnreadable:
        return (MigrationActivationCode.stagedDatabaseUnreadable, code);
      case StagedVerificationCode.fileModified:
        final fp = await _fingerprint(path);
        if (fp == null) {
          return (MigrationActivationCode.stagedDatabaseUnreadable, code);
        }
        return fp.$1 != plan.stagedDatabaseSizeBytes
            ? (MigrationActivationCode.stagedSizeMismatch, code)
            : (MigrationActivationCode.stagedHashMismatch, code);
      default:
        return (MigrationActivationCode.stagedIntegrityInvalid, code);
    }
  }

  /// Read-only size + SHA-256 of a file (never opened as a database).
  Future<(int, String)?> _fingerprint(String path) async {
    try {
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final f = File(path);
      final size = await f.length();
      final digest = (await sha256.bind(f.openRead()).first).toString();
      return (size, digest);
    } catch (_) {
      return null;
    }
  }
}
