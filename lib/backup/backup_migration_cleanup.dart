import 'dart:io';

import 'backup_crash_recovery.dart' show CrashRecoveryContextProvider;
import 'backup_migration_activation_verification.dart'
    show
        ActivationVerificationResult,
        ActivationVerificationStatus,
        MigrationActivationVerifier;
import 'backup_migration_import.dart'
    show ImportedMigrationPackage, MigrationPackageImporter;
import 'backup_staging.dart' show BackupStagingEngine;
import 'backup_swap_engine.dart' show PreparedSwapPlan;

// Safe MIGRATION CLEANUP.
//
// SCOPE: after a migration was activated AND the post-activation verification
// (B45) passed, remove the temporary migration STAGING files that are no
// longer needed. Nothing else is removed.
//
// GATE (all must hold, otherwise NOTHING is touched)
//   * [MigrationActivationVerifier.verify] (B45, run here, not trusted from
//     the caller) returns `verified`: Live is the migrated database, the
//     journal is `activated` with the expected history, the retired original
//     database is intact.
//   * `failed`       -> refused (`verificationFailed`).
//   * `unverifiable` -> refused (`activationUncertain`): no recovery context,
//     journal or file unreadable. Uncertain is never treated as success.
//   * the recovery context agrees with the verified plan.
//
// REMOVED (only these, each through the EXISTING component that owns it)
//   1 the staged session `staged-<plan.stagingSessionId>`
//     (`BackupStagingEngine.discardStagedSession`, which only accepts a
//     direct `staged-*` child of the staging root);
//   2 the imported package of this migration, when the caller passes it
//     (`MigrationPackageImporter.discardImportedPackage`, same kind of guard);
//   3 stale `.tmp` work directories of killed staging / import runs
//     (`cleanupStaleTemporaryFiles` of both engines; they do nothing while a
//     run is active and never touch published sessions).
//
// PRESERVED (never deleted, never renamed, never written)
//   the active Live database, the retired original database (rollback), the
//   pending path, the safety snapshot, the transaction record, the activation
//   journal and the stored activation plan (recovery files). A path guard
//   refuses any directory that is, contains or lies inside one of these; the
//   verification of those files is re-checked after the cleanup.
//
// IDEMPOTENT: a second run finds nothing to remove and reports
// `nothingToRemove`. One cleanup per transaction at a time (in-process guard).
//
// LIMIT: like B35 / B45 this needs the verification to still pass, so run it
// right after activation / at startup, before the application writes to the
// Live database. Later the verification reports `failed` and cleanup is
// refused (the staged files then simply stay; that is the safe side).
//
// PRIVACY: codes and counts only. No paths, no content. Nothing is logged.

enum MigrationCleanupStatus {
  /// Gate passed; at least one temporary item was removed.
  cleaned,

  /// Gate passed; there was nothing left to remove.
  nothingToRemove,

  /// Gate not passed or guard tripped; nothing was removed.
  refused,

  /// Gate passed but a removal failed or a preserved file is no longer
  /// verified afterwards. Preserved files were never targeted.
  failed,
}

enum MigrationCleanupCode {
  none,

  /// B45 reported `failed`.
  verificationFailed,

  /// B45 reported `unverifiable` (activation status uncertain).
  activationUncertain,

  /// Recovery context missing or not for this transaction.
  contextUnavailable,

  /// A session or package to remove does not belong to this migration.
  notThisMigration,

  /// A removal target is, contains or lies inside a preserved path.
  protectedPath,

  /// Another cleanup of this transaction is running.
  alreadyRunning,

  /// A removal failed (file system error).
  removalFailed,

  /// After cleanup, Live / retired / snapshot could not be confirmed.
  preservedFileCheckFailed,
  internalError,
}

class MigrationCleanupResult {
  const MigrationCleanupResult._({
    required this.transactionId,
    required this.status,
    required this.code,
    this.verification,
    this.stagedSessionRemoved = false,
    this.importedPackageRemoved = false,
    this.staleTemporaryDirectoriesRemoved = 0,
    this.preservedFilesConfirmed = false,
  });

  final String transactionId;
  final MigrationCleanupStatus status;
  final MigrationCleanupCode code;

  /// The B45 result the decision was based on (null when not reached).
  final ActivationVerificationResult? verification;
  final bool stagedSessionRemoved;
  final bool importedPackageRemoved;
  final int staleTemporaryDirectoriesRemoved;

  /// Live, retired original and snapshot confirmed present after cleanup.
  final bool preservedFilesConfirmed;

  bool get isCleaned => status == MigrationCleanupStatus.cleaned;
  bool get isRefused => status == MigrationCleanupStatus.refused;

  /// Cleanup never touches the Live database, the retired database, the
  /// snapshot, the journal or the stored plan.
  bool get touchedLiveDatabase => false;
  bool get touchedRollbackFiles => false;
}

class MigrationCleanup {
  MigrationCleanup({
    required this.verifier,
    required this.contextFor,
    required this.staging,
    required this.imports,
  });

  /// B45 verifier, used unchanged as the gate.
  final MigrationActivationVerifier verifier;

  /// Same provider the verifier uses (plan + original fingerprint).
  final CrashRecoveryContextProvider contextFor;

  /// Existing owners of the temporary files.
  final BackupStagingEngine staging;
  final MigrationPackageImporter imports;

  static final Set<String> _running = <String>{};

  String get _sep => Platform.pathSeparator;

  /// [importedPackage]: the package (B41) the staged session was prepared
  /// from, if it should be removed too. It must carry the plan's staged
  /// database digest.
  Future<MigrationCleanupResult> cleanup(
    String transactionId, {
    ImportedMigrationPackage? importedPackage,
  }) async {
    if (!_running.add(transactionId)) {
      return _refused(transactionId, MigrationCleanupCode.alreadyRunning);
    }
    try {
      // 1. Gate: fresh verification. Anything but `verified` stops here.
      final v = await verifier.verify(transactionId);
      if (v.status == ActivationVerificationStatus.failed) {
        return _refused(transactionId, MigrationCleanupCode.verificationFailed,
            v: v);
      }
      if (v.status != ActivationVerificationStatus.verified) {
        return _refused(transactionId, MigrationCleanupCode.activationUncertain,
            v: v);
      }
      // Defensive: every fact cleanup relies on must be positive.
      if (!v.isVerified ||
          !v.liveOpened ||
          !v.liveIntegrityOk ||
          !v.migrationDataVerified ||
          !v.journalActivated ||
          !v.recoveryFilesPreserved) {
        return _refused(transactionId, MigrationCleanupCode.verificationFailed,
            v: v);
      }
      final ctx = await contextFor(transactionId);
      if (ctx == null || ctx.plan.transactionId != transactionId) {
        return _refused(transactionId, MigrationCleanupCode.contextUnavailable,
            v: v);
      }
      final plan = ctx.plan;
      final protected = _protectedPaths(plan);

      // 2. Decide every target BEFORE deleting anything.
      final sessions = await staging.listStagedSessions();
      final session = sessions
          .where((s) => s.sessionId == plan.stagingSessionId)
          .firstOrNull;
      if (session != null) {
        if (session.databasePath != plan.stagedDatabasePath ||
            session.databaseSha256 != plan.stagedDatabaseSha256) {
          return _refused(transactionId, MigrationCleanupCode.notThisMigration,
              v: v);
        }
        if (_collides(session.sessionDirectory, protected)) {
          return _refused(transactionId, MigrationCleanupCode.protectedPath,
              v: v);
        }
      }
      if (importedPackage != null) {
        if (importedPackage.databaseSha256 != plan.stagedDatabaseSha256) {
          return _refused(transactionId, MigrationCleanupCode.notThisMigration,
              v: v);
        }
        if (_collides(importedPackage.directory, protected)) {
          return _refused(transactionId, MigrationCleanupCode.protectedPath,
              v: v);
        }
      }

      // 3. Remove, one owner at a time; stop at the first failure.
      var stagedRemoved = false;
      var importRemoved = false;
      var staleRemoved = 0;
      var failed = false;
      try {
        if (session != null) {
          stagedRemoved = await staging.discardStagedSession(session);
        }
        if (importedPackage != null) {
          importRemoved = await imports.discardImportedPackage(importedPackage);
        }
        staleRemoved = await staging.cleanupStaleTemporaryFiles() +
            await imports.cleanupStaleTemporaryFiles();
      } catch (_) {
        failed = true;
      }

      // 4. The preserved files must still be there, untouched.
      final preserved = await _preservedStillThere(plan);

      MigrationCleanupResult out(
              MigrationCleanupStatus s, MigrationCleanupCode c) =>
          MigrationCleanupResult._(
            transactionId: transactionId,
            status: s,
            code: c,
            verification: v,
            stagedSessionRemoved: stagedRemoved,
            importedPackageRemoved: importRemoved,
            staleTemporaryDirectoriesRemoved: staleRemoved,
            preservedFilesConfirmed: preserved,
          );

      if (failed) {
        return out(MigrationCleanupStatus.failed,
            MigrationCleanupCode.removalFailed);
      }
      if (!preserved) {
        return out(MigrationCleanupStatus.failed,
            MigrationCleanupCode.preservedFileCheckFailed);
      }
      final any = stagedRemoved || importRemoved || staleRemoved > 0;
      return out(
          any
              ? MigrationCleanupStatus.cleaned
              : MigrationCleanupStatus.nothingToRemove,
          MigrationCleanupCode.none);
    } catch (_) {
      return _refused(transactionId, MigrationCleanupCode.internalError);
    } finally {
      _running.remove(transactionId);
    }
  }

  MigrationCleanupResult _refused(String id, MigrationCleanupCode code,
          {ActivationVerificationResult? v}) =>
      MigrationCleanupResult._(
        transactionId: id,
        status: MigrationCleanupStatus.refused,
        code: code,
        verification: v,
      );

  /// Live, retired, pending, snapshot and the transaction directory (which
  /// holds the record, journal and stored plan).
  List<String> _protectedPaths(PreparedSwapPlan plan) {
    final snap = plan.snapshotPath;
    final cut = snap.lastIndexOf(_sep);
    return [
      plan.liveDatabasePath,
      plan.retiredPath,
      plan.pendingPath,
      snap,
      if (cut > 0) snap.substring(0, cut),
    ];
  }

  /// True when [target] is, contains, or lies inside any protected path.
  bool _collides(String target, List<String> protected) {
    final t = _normalize(target);
    for (final p in protected) {
      final n = _normalize(p);
      if (t == n || t.startsWith('$n$_sep') || n.startsWith('$t$_sep')) {
        return true;
      }
    }
    return false;
  }

  String _normalize(String p) {
    var s = File(p).absolute.path;
    while (s.length > 1 && s.endsWith(_sep)) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  /// Live, retired original and snapshot are still regular files.
  Future<bool> _preservedStillThere(PreparedSwapPlan plan) async {
    try {
      for (final p in [plan.liveDatabasePath, plan.retiredPath, plan.snapshotPath]) {
        if (await FileSystemEntity.type(p, followLinks: false) !=
            FileSystemEntityType.file) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}
