import 'dart:io';

import 'backup_activation_journal_store.dart' show ActivationJournalStore;
import 'backup_brain_restore.dart'
    show
        BrainRestoreDeletionApplier,
        BrainRestoreDeletionPlan,
        BrainRestoreDeletionResult;
import 'backup_format.dart' show BackupManifest;
import 'backup_device_compatibility.dart'
    show DeviceCompatibilityValidator, SchemaVersionCompatibility;
import 'backup_migration_activation.dart'
    show
        MigrationActivationExecutor,
        MigrationActivationResult,
        MigrationActivationStatus;
import 'backup_migration_activation_plan.dart'
    show MigrationActivationPlanPreparer, MigrationActivationPlanResult;
import 'backup_migration_activation_verification.dart'
    show
        ActivationVerificationResult,
        ActivationVerificationStatus,
        MigrationActivationVerifier;
import 'backup_migration_completion.dart'
    show MigrationCompletionRecorder, MigrationCompletionResult;
import 'backup_migration_import.dart' show ImportedMigrationPackage;
import 'backup_migration_restore_preparation.dart'
    show MigrationRestorePreparationResult;
import 'backup_migration_schema_upgrade.dart'
    show MigrationSchemaUpgrader, SchemaUpgradeResult;
import 'backup_restore_transaction.dart'
    show RestoreTransactionPreparationResult, RestoreTransactionPreparer;

// MIGRATION RESTORE WORKFLOW (wiring only).
//
// SCOPE: connects EXISTING components, in order, for one migration restore:
//   0 version     (B65) `DeviceCompatibilityValidator.checkSchemaVersion` (B56,
//                 the existing database-version compatibility check) on the
//                 imported database's schema version, BEFORE the upgrade:
//                 unsupported (newer, unknown, no migration path) is refused
//                 as `notStarted` / `unsupportedVersion`; nothing is created.
//   1 upgrade     `MigrationSchemaUpgrader.upgrade` (B57) on the staged
//                 database prepared by B42. The upgrade stays in staging; the
//                 imported original and the Live database are never touched.
//   2 transaction `RestoreTransactionPreparer.prepare` creates the restore
//                 record (and the safety snapshot, a read-only copy of Live)
//                 from the UPGRADED staging session, so the record carries the
//                 final SHA-256 / size / schema version. (A record written
//                 before the upgrade would be refused by B60 as stale.)
//   3 journal     `ActivationJournalStore.create` (`prepared`).
//   4 plan        `MigrationActivationPlanPreparer.prepare` (B60): upgrade
//                 check (now `notNeeded`), post-upgrade verification (B58),
//                 data preservation (B59), then the stored activation plan.
//   5 activation  `MigrationActivationExecutor.activate` ONLY when step 4
//                 stored a plan. The executor reads that stored plan strictly
//                 and runs the pre-activation integrity gate (B61/B62,
//                 `StagedDatabaseVerifier` against the plan's size, SHA-256
//                 and schema version) before any Live operation.
//   6 verification `MigrationActivationVerifier.verify` (B45, read-only) on
//                 the new Live database: opens, integrity_check, migrated
//                 schema/data, journal `activated`, rollback/recovery files
//                 preserved. Runs ONLY after step 5 reported `activated`.
//   7 completion  `MigrationCompletionRecorder.record` (B47) ONLY when step 6
//                 returned `verified`. It re-verifies and writes the
//                 completion record (final database version + UTC
//                 completion timestamp) atomically. A `failed` or
//                 `unverifiable` (uncertain) verification, or a record that
//                 could not be written, is NEVER marked completed: the run
//                 ends `activatedNotCompleted`, nothing is written, rolled
//                 back or deleted, the journal stays `activated`, and the
//                 existing incomplete-migration detection recommends the
//                 next step (`verifyAndRecordCompletion`).
// B129 — step 1b `BrainRestoreDeletionApplier.applyStaged` (backup_brain_restore
// .dart) runs between 1 and 2: the final-deletion tombstones (the ones embedded
// in the package + the live tombstone log) are applied to the UPGRADED staged
// database BEFORE the transaction, plan, activation and rollback machinery
// sees it, so a permanently deleted item can never become Live again. It uses
// the same staged-session pattern as the upgrade (work copy -> verify ->
// swap -> verify -> full undo) and never touches Live. The resulting
// `BrainRestoreDeletionPlan` is passed to the plan preparer so the data
// preservation check (B59) compares against "original minus the deliberate
// removals" instead of the raw original; no other check is relaxed.
// The first failing step stops the run; nothing later is attempted. Before
// step 5 nothing can modify the Live database; a refusal by the gate also
// leaves it untouched. Rollback and crash recovery are the existing ones
// inside the executor / workflow; nothing is added or changed here. Nothing
// is deleted: a failed attempt keeps its transaction (record, snapshot,
// journal) and the upgraded staging session for inspection and recovery.

enum MigrationRestoreWorkflowStage {
  versionCheck,
  upgrade,

  /// B129: tombstones applied to the staged database.
  deletions,
  transaction,
  journal,
  plan,
  activation,
  verification,
  completion,
}

enum MigrationRestoreWorkflowStatus {
  /// Promoted, verified, and the completion record was written (or already
  /// existed for this transaction).
  completed,

  /// Promoted (journal `activated`) but NOT marked completed: verification
  /// failed or was uncertain, or the record could not be written. Live,
  /// retired original, snapshot and journal are untouched by this step.
  activatedNotCompleted,

  /// Activation failed and the original database is live again.
  rolledBack,

  /// Refused before the Live database was touched (any step, including the
  /// pre-activation integrity gate).
  notStarted,

  /// Activation failed after changes started and needs recovery.
  recoveryRequired,
}

enum MigrationRestoreWorkflowCode {
  none,
  notPrepared,

  /// B65: the imported database version is not supported by this build.
  unsupportedVersion,
  upgradeFailed,

  /// B129: the final-deletion tombstones could not be applied and verified
  /// on the staged database (nothing was activated; Live untouched).
  deletionsFailed,
  transactionFailed,
  journalFailed,
  planNotPrepared,
  activationRefused,
  activationRolledBack,
  recoveryRequired,

  /// Verification contradicts a successful activation.
  verificationFailed,

  /// Verification could not decide (uncertain).
  activationUncertain,

  /// Verified, but the completion record was not written.
  completionNotRecorded,
  internalError,
}

class MigrationRestoreWorkflowResult {
  const MigrationRestoreWorkflowResult._(this.status, this.code,
      {this.failedStage,
      this.transactionId,
      this.versionCompatibility,
      this.upgrade,
      this.deletions,
      this.transaction,
      this.plan,
      this.activation,
      this.verification,
      this.completion});

  final MigrationRestoreWorkflowStatus status;
  final MigrationRestoreWorkflowCode code;

  /// The step that stopped the run (null when activated).
  final MigrationRestoreWorkflowStage? failedStage;
  final String? transactionId;

  /// Results of the steps reached (null = not reached).
  final SchemaVersionCompatibility? versionCompatibility;
  final SchemaUpgradeResult? upgrade;

  /// B129: result of applying the final-deletion tombstones (null = not reached).
  final BrainRestoreDeletionResult? deletions;
  final RestoreTransactionPreparationResult? transaction;
  final MigrationActivationPlanResult? plan;
  final MigrationActivationResult? activation;
  final ActivationVerificationResult? verification;
  final MigrationCompletionResult? completion;

  /// The new database was promoted (completed or not yet marked).
  bool get isActivated =>
      status == MigrationRestoreWorkflowStatus.completed ||
      status == MigrationRestoreWorkflowStatus.activatedNotCompleted;

  /// Migration recorded as completed (verified first).
  bool get isCompleted => status == MigrationRestoreWorkflowStatus.completed;

  /// True when the activation step was refused by the pre-activation
  /// integrity gate (Live untouched).
  bool get refusedByIntegrityGate => activation?.isValidationFailure ?? false;

  /// The Live database can only have been touched once activation started.
  bool get liveDatabaseTouched =>
      activation != null &&
      activation!.status != MigrationActivationStatus.notStarted;

  /// Retired databases, snapshots and recovery files are never deleted.
  bool get deletedAnything => false;
}

class MigrationRestoreWorkflow {
  MigrationRestoreWorkflow({
    required this.transactions,
    required this.journals,
    required this.plans,
    required this.executor,
    required this.verifier,
    required this.completion,

    /// B129: required on purpose. A restore that could not apply the
    /// final-deletion tombstones could bring a deleted item back.
    required this.deletionApplier,
    MigrationSchemaUpgrader? upgrader,
    DeviceCompatibilityValidator versionValidator =
        const DeviceCompatibilityValidator(),
    DateTime Function()? now,
  })  : _upgrader = upgrader ?? MigrationSchemaUpgrader(),
        _versions = versionValidator,
        _now = now ?? DateTime.now;

  final RestoreTransactionPreparer transactions;
  final ActivationJournalStore journals;
  final MigrationActivationPlanPreparer plans;
  final MigrationActivationExecutor executor;

  /// Existing B45 verifier (read-only), used unchanged.
  final MigrationActivationVerifier verifier;

  /// Existing B47 recorder, used unchanged.
  final MigrationCompletionRecorder completion;

  /// B129: applies the tombstones to the upgraded staged database.
  final BrainRestoreDeletionApplier deletionApplier;
  final MigrationSchemaUpgrader _upgrader;
  final DeviceCompatibilityValidator _versions;
  final DateTime Function() _now;

  /// Runs the migration restore for the staged database in [preparation]
  /// (B42) whose original is [imported] (the imported package database).
  Future<MigrationRestoreWorkflowResult> run({
    required MigrationRestorePreparationResult preparation,
    required ImportedMigrationPackage imported,
  }) async {
    SchemaUpgradeResult? up;
    BrainRestoreDeletionResult? del;
    RestoreTransactionPreparationResult? txn;
    MigrationActivationPlanResult? planResult;
    String? transactionId;
    MigrationRestoreWorkflowResult stop(MigrationRestoreWorkflowCode code,
            MigrationRestoreWorkflowStage stage) =>
        MigrationRestoreWorkflowResult._(
            MigrationRestoreWorkflowStatus.notStarted, code,
            failedStage: stage,
            transactionId: transactionId,
            upgrade: up,
            deletions: del,
            transaction: txn,
            plan: planResult);
    try {
      if (!preparation.isPrepared || preparation.staged == null) {
        return stop(MigrationRestoreWorkflowCode.notPrepared,
            MigrationRestoreWorkflowStage.upgrade);
      }

      // 0. Database version compatibility, before any upgrade.
      final compat = _versions.checkSchemaVersion(imported.schemaVersion);
      if (!compat.isAccepted) {
        return MigrationRestoreWorkflowResult._(
            MigrationRestoreWorkflowStatus.notStarted,
            MigrationRestoreWorkflowCode.unsupportedVersion,
            failedStage: MigrationRestoreWorkflowStage.versionCheck,
            versionCompatibility: compat);
      }

      // 1. Upgrade the staged database (staging only).
      final upgrade = await _upgrader.upgrade(preparation);
      up = upgrade;
      final upgraded = upgrade.staged;
      final report = upgrade.verification;
      if (!upgrade.isSuccess || upgraded == null || report == null) {
        return stop(MigrationRestoreWorkflowCode.upgradeFailed,
            MigrationRestoreWorkflowStage.upgrade);
      }

      // 1b. B129: final-deletion tombstones on the upgraded staged database.
      //     The package manifest (already validated by the import) supplies
      //     the expected foundation checksum; an unreadable manifest is a
      //     refusal, never a silent skip.
      final expectedSha = await _expectedFoundationSha(imported);
      if (expectedSha == null) {
        return stop(MigrationRestoreWorkflowCode.deletionsFailed,
            MigrationRestoreWorkflowStage.deletions);
      }
      final removal = await deletionApplier.applyStaged(upgraded,
          expectedFoundationSha256: expectedSha.value);
      del = removal;
      final finalStaged = removal.staged;
      final finalReport = removal.verification;
      if (!removal.isSuccess || finalStaged == null || finalReport == null) {
        return stop(MigrationRestoreWorkflowCode.deletionsFailed,
            MigrationRestoreWorkflowStage.deletions);
      }
      final BrainRestoreDeletionPlan? deletionPlan = removal.plan;

      // From here on ONLY the upgraded, tombstone-applied, verified staging
      // session is used.
      final upgradedPreparation = MigrationRestorePreparationResult.prepared(
          staged: finalStaged, verification: finalReport);

      // 2. Restore transaction from that session.
      final made = await transactions.prepare(finalStaged.sessionId);
      txn = made;
      final id = made.preparedTransactionId;
      transactionId = id ?? made.transactionId;
      if (!made.isSuccess || id == null) {
        return stop(MigrationRestoreWorkflowCode.transactionFailed,
            MigrationRestoreWorkflowStage.transaction);
      }

      // 3. Initial `prepared` journal.
      final j = await journals.create(id,
          createdAt: _now().toUtc().toIso8601String());
      if (!j.isOk) {
        return stop(MigrationRestoreWorkflowCode.journalFailed,
            MigrationRestoreWorkflowStage.journal);
      }

      // 4. Activation plan (B60: verification + data preservation inside).
      final prepared = await plans.prepare(
          transactionId: id,
          preparation: upgradedPreparation,
          imported: imported,
          deletions: deletionPlan);
      planResult = prepared;
      if (!prepared.isStored) {
        return stop(MigrationRestoreWorkflowCode.planNotPrepared,
            MigrationRestoreWorkflowStage.plan);
      }

      // 5. Activation: only with a stored plan; the executor re-reads it and
      //    runs the pre-activation integrity gate before any Live operation.
      final a = await executor.activate(id);
      final base = _fromActivation(a, id, upgrade, made, prepared, removal);
      if (!a.isActivated) return base;

      // 6. Verify the new Live database (read-only).
      final v = await verifier.verify(id);
      MigrationRestoreWorkflowResult after(MigrationRestoreWorkflowCode code,
              MigrationRestoreWorkflowStage stage,
              {MigrationCompletionResult? done}) =>
          MigrationRestoreWorkflowResult._(
              MigrationRestoreWorkflowStatus.activatedNotCompleted, code,
              failedStage: stage,
              transactionId: id,
              upgrade: upgrade,
              deletions: removal,
              transaction: made,
              plan: prepared,
              activation: a,
              verification: v,
              completion: done);
      switch (v.status) {
        case ActivationVerificationStatus.verified:
          break;
        case ActivationVerificationStatus.failed:
          return after(MigrationRestoreWorkflowCode.verificationFailed,
              MigrationRestoreWorkflowStage.verification);
        case ActivationVerificationStatus.unverifiable:
          return after(MigrationRestoreWorkflowCode.activationUncertain,
              MigrationRestoreWorkflowStage.verification);
      }

      // 7. Mark completed (the recorder re-verifies; nothing written unless
      //    verified now). Version + timestamp are recorded by the recorder.
      final c = await completion.record(id);
      if (!c.isCompleted) {
        return after(MigrationRestoreWorkflowCode.completionNotRecorded,
            MigrationRestoreWorkflowStage.completion,
            done: c);
      }
      return MigrationRestoreWorkflowResult._(
          MigrationRestoreWorkflowStatus.completed,
          MigrationRestoreWorkflowCode.none,
          transactionId: id,
          upgrade: upgrade,
          deletions: removal,
          transaction: made,
          plan: prepared,
          activation: a,
          verification: v,
          completion: c);
    } catch (_) {
      return MigrationRestoreWorkflowResult._(
          MigrationRestoreWorkflowStatus.recoveryRequired,
          MigrationRestoreWorkflowCode.internalError,
          transactionId: transactionId,
          upgrade: up,
          deletions: del,
          transaction: txn,
          plan: planResult);
    }
  }

  /// SHA-256 declared by the package manifest for the embedded brain
  /// foundation, or `''` for a package without one (before B129). Null when
  /// the manifest cannot be read or parsed (fail closed).
  Future<({String? value})?> _expectedFoundationSha(
      ImportedMigrationPackage imported) async {
    try {
      final bytes = await File(imported.manifestPath).readAsBytes();
      final info = BackupManifest.parse(bytes).brainFoundation;
      return (value: info?.sha256);
    } catch (_) {
      return null;
    }
  }

  MigrationRestoreWorkflowResult _fromActivation(
      MigrationActivationResult a,
      String id,
      SchemaUpgradeResult up,
      RestoreTransactionPreparationResult txn,
      MigrationActivationPlanResult plan,
      BrainRestoreDeletionResult removal) {
    final (MigrationRestoreWorkflowStatus, MigrationRestoreWorkflowCode) m =
        switch (a.status) {
      // Provisional: run() upgrades it to `completed` only after steps 6-7.
      MigrationActivationStatus.activated => (
          MigrationRestoreWorkflowStatus.activatedNotCompleted,
          MigrationRestoreWorkflowCode.none
        ),
      MigrationActivationStatus.rolledBack => (
          MigrationRestoreWorkflowStatus.rolledBack,
          MigrationRestoreWorkflowCode.activationRolledBack
        ),
      MigrationActivationStatus.notStarted => (
          MigrationRestoreWorkflowStatus.notStarted,
          MigrationRestoreWorkflowCode.activationRefused
        ),
      MigrationActivationStatus.recoveryRequired => (
          MigrationRestoreWorkflowStatus.recoveryRequired,
          MigrationRestoreWorkflowCode.recoveryRequired
        ),
    };
    return MigrationRestoreWorkflowResult._(m.$1, m.$2,
        failedStage: a.isActivated
            ? null
            : MigrationRestoreWorkflowStage.activation,
        transactionId: id,
        upgrade: up,
        deletions: removal,
        transaction: txn,
        plan: plan,
        activation: a);
  }
}
