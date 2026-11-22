import 'dart:convert';
import 'dart:io';

import 'backup_activation_readiness.dart' show ActivationReadiness;
import 'backup_live_snapshot.dart'
    show isValidRestoreIdentifier, kLiveSnapshotFileName;
import 'backup_brain_restore.dart' show BrainRestoreDeletionPlan;
import 'backup_migration_data_preservation.dart'
    show DataPreservationResult, MigrationDataPreservationValidator;
import 'backup_migration_import.dart' show ImportedMigrationPackage;
import 'backup_migration_restore_preparation.dart'
    show MigrationRestorePreparationResult;
import 'backup_migration_schema_upgrade.dart'
    show MigrationSchemaUpgrader, SchemaUpgradeResult;
import 'backup_migration_upgrade_verification.dart'
    show PostUpgradeVerification, UpgradedDatabaseVerifier;
import 'backup_restore_transaction.dart'
    show RestoreTransactionState, RestoreTransactionStore;
import 'backup_staged_verifier.dart' show StagedDatabaseVerifier;
import 'backup_staging.dart'
    show StagedBackup, kStagedDatabaseFileName, kStagedPrefix;
import 'backup_swap_engine.dart'
    show
        PreparedSwapPlan,
        SwapPreparationCode,
        SwapPreparationEngine,
        kSwapPendingSuffix,
        kSwapRetiredSuffix;

// Migration ACTIVATION PLAN PREPARATION.
//
// SCOPE: takes the staged database that [MigrationRestorePreparer] (B42)
// prepared, checks that it is eligible for activation, builds the activation
// plan with the EXISTING [SwapPreparationEngine] and STORES that plan as a
// file. It does NOT execute anything: no copy, no isolation, no promotion, no
// journal transition, no rollback. `ActivationWorkflow` is not called. The
// live database is never opened, created, renamed or written; its file
// fingerprint (existence, size, modification time) is compared before and
// after and a change is reported as [MigrationActivationPlanCode.liveChanged].
//
// ORDER (B60). Before any plan is built the staged database goes through, in
// this order, the existing components:
//   1. `MigrationSchemaUpgrader.upgrade`          (B57, staging copy only)
//   2. `UpgradedDatabaseVerifier.verifyUpgrade`   (B58)
//   3. `MigrationDataPreservationValidator.validateUpgrade` (B59: original
//      imported database vs upgraded staged database)
// The plan is created ONLY when all three succeed; any failure refuses plan
// preparation (nothing stored) and carries the failing step's result. The
// plan is built from the FINAL upgraded session (`SchemaUpgradeResult.staged`:
// new SHA-256, size and schema version), never from the pre-upgrade one; the
// built plan is compared with that session. The imported original and the
// live database are never modified (the live fingerprint is compared across
// the WHOLE preparation; the original is proven unchanged by B58/B59).
// The restore transaction record is never overwritten, so a record written
// from the PRE-upgrade session cannot describe the upgraded database: that is
// refused as `transactionRecordStale`. The upgrade is kept in staging, so
// create the transaction from the upgraded session and call `prepare` again
// (the upgrade is then `notNeeded` and the checks run on the same bytes).
//
// REUSED, NOT DUPLICATED
//   * `StagedDatabaseVerifier`  - fresh read-only verification of the staged
//     database (header, integrity_check, schema, size and SHA-256).
//   * `SwapPreparationEngine`   - restore record, `prepared` journal, fresh
//     preflight/readiness, staged-session match and the planned working
//     names. Its [PreparedSwapPlan] is the plan that is stored.
//   * `ActivationReadiness.toJson/fromJson` - serialization of the readiness.
//   * `RestoreTransactionStore` - the transaction directory and record.
//
// STORAGE: `<transactions root>/txn-<id>/activation-plan.json`, written
// atomically (exclusive temp file -> flush -> exclusive placeholder for the
// final name -> rename). An existing plan is never overwritten. The file holds
// identifiers, names, paths, digests, sizes and versions; never contents.
// Nothing is logged; failures carry stable codes only.

const String kActivationPlanFileName = 'activation-plan.json';
const String kActivationPlanTempSuffix = '.tmp';
const int kActivationPlanFormatVersion = 1;
const int kMaxActivationPlanBytes = 64 * 1024;

enum MigrationActivationPlanCode {
  /// The B42 result is not a prepared staged session.
  notPrepared,

  /// The staged session is not a published `staged-<id>` session.
  stagedSessionInvalid,

  /// Step 1 (B57): the schema upgrade failed; see
  /// [MigrationActivationPlanResult.upgrade].
  upgradeFailed,

  /// Step 2 (B58): the upgraded database did not verify; see
  /// [MigrationActivationPlanResult.verification].
  upgradeVerificationFailed,

  /// Step 3 (B59): records were not preserved; see
  /// [MigrationActivationPlanResult.preservation].
  dataNotPreserved,

  /// The transaction record describes another (pre-upgrade) staged database.
  transactionRecordStale,

  /// The built plan does not describe the final upgraded database.
  planMetadataMismatch,

  /// Fresh read-only verification of the staged database failed.
  stagedNotEligible,

  /// The existing swap preparation refused; see
  /// [MigrationActivationPlanResult.swapCode].
  planRefused,

  /// A plan is already stored for this transaction (never overwritten).
  alreadyStored,

  /// The plan could not be written or did not read back identically.
  storeFailed,

  /// The live database fingerprint changed while preparing.
  liveChanged,

  /// A stored plan is missing, malformed or does not match the record.
  planInvalid,
  internalError,
}

class MigrationActivationPlanResult {
  const MigrationActivationPlanResult.stored(PreparedSwapPlan this.plan,
      String this.planPath,
      {this.upgrade, this.verification, this.preservation})
      : code = null,
        swapCode = null;
  const MigrationActivationPlanResult.failed(MigrationActivationPlanCode this.code,
      {this.swapCode, this.upgrade, this.verification, this.preservation})
      : plan = null,
        planPath = null;

  /// Step results, as far as the preparation got (null = step not reached).
  final SchemaUpgradeResult? upgrade;
  final PostUpgradeVerification? verification;
  final DataPreservationResult? preservation;

  /// Set only when the plan was prepared AND stored.
  final PreparedSwapPlan? plan;
  final String? planPath;
  final MigrationActivationPlanCode? code;

  /// Set when [code] is `planRefused`.
  final SwapPreparationCode? swapCode;

  bool get isStored => plan != null;

  /// Plan preparation never executes the plan.
  bool get executed => false;

  /// Plan preparation never activates anything.
  bool get activated => false;

  /// The live database is never modified.
  bool get liveDatabaseModified => false;
}

class MigrationActivationPlanPreparer {
  MigrationActivationPlanPreparer({
    required this.swapPreparation,
    required this.transactions,
    StagedDatabaseVerifier verifier = const StagedDatabaseVerifier(),
    MigrationSchemaUpgrader? upgrader,
    UpgradedDatabaseVerifier? upgradeVerifier,
    MigrationDataPreservationValidator? preservationValidator,
    this.writeTemp,
  })  : _verifier = verifier,
        _upgrader = upgrader ?? MigrationSchemaUpgrader(verifier: verifier),
        _upgradeVerifier =
            upgradeVerifier ?? UpgradedDatabaseVerifier(verifier: verifier),
        _preservation = preservationValidator ??
            MigrationDataPreservationValidator(
                postUpgradeVerifier:
                    upgradeVerifier ?? UpgradedDatabaseVerifier(verifier: verifier));

  final SwapPreparationEngine swapPreparation;
  final RestoreTransactionStore transactions;
  final StagedDatabaseVerifier _verifier;
  final MigrationSchemaUpgrader _upgrader;
  final UpgradedDatabaseVerifier _upgradeVerifier;
  final MigrationDataPreservationValidator _preservation;

  /// Test seam for disk faults. Default: `writeAsString(flush: true)`.
  final Future<void> Function(File file, String text)? writeTemp;

  String get _sep => Platform.pathSeparator;

  /// `<root>/txn-<id>/activation-plan.json`; null for an invalid identifier.
  String? planPathFor(String transactionId) {
    final d = transactions.directoryFor(transactionId);
    return d == null ? null : '$d$_sep$kActivationPlanFileName';
  }

  /// Upgrades, verifies and checks data preservation of the staged database in
  /// [preparation] (B57 -> B58 -> B59, in that order), then prepares and
  /// stores the activation plan for the existing restore transaction
  /// [transactionId]. [imported] is the original package database ("before").
  /// The plan is created only when all three steps succeed.
  Future<MigrationActivationPlanResult> prepare({
    required String transactionId,
    required MigrationRestorePreparationResult preparation,
    required ImportedMigrationPackage imported,
    BrainRestoreDeletionPlan? deletions,
  }) async {
    SchemaUpgradeResult? up;
    PostUpgradeVerification? pv;
    DataPreservationResult? pres;
    MigrationActivationPlanResult fail(MigrationActivationPlanCode c,
            {SwapPreparationCode? swapCode}) =>
        MigrationActivationPlanResult.failed(c,
            swapCode: swapCode,
            upgrade: up,
            verification: pv,
            preservation: pres);
    try {
      // 0. B42 result must be a prepared staged session (nothing mutated yet).
      final prepared = preparation.staged;
      if (!preparation.isPrepared || prepared == null) {
        return fail(MigrationActivationPlanCode.notPrepared);
      }
      final path = planPathFor(transactionId);
      if (path == null) {
        return fail(MigrationActivationPlanCode.planRefused,
            swapCode: SwapPreparationCode.invalidTransactionId);
      }
      if (!_isPublishedSession(prepared)) {
        return fail(MigrationActivationPlanCode.stagedSessionInvalid);
      }
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return fail(MigrationActivationPlanCode.alreadyStored);
      }

      // Live fingerprint for the WHOLE preparation (never opened).
      final before = await _liveFingerprint(transactionId);

      // 1. Upgrade the staged database (staging copy only).
      final upgrade = await _upgrader.upgrade(preparation);
      up = upgrade;
      final staged = upgrade.staged;
      if (!upgrade.isSuccess || staged == null) {
        return fail(MigrationActivationPlanCode.upgradeFailed);
      }

      // 2. Verify the upgraded database.
      final verified = await _upgradeVerifier.verifyUpgrade(upgrade, imported);
      pv = verified;
      if (!verified.isVerified) {
        return fail(MigrationActivationPlanCode.upgradeVerificationFailed);
      }

      // 3. Original records must be preserved in the upgraded database.
      final preserved = await _preservation.validateUpgrade(upgrade, imported,
          deletions: deletions);
      pres = preserved;
      if (!preserved.isPreserved) {
        return fail(MigrationActivationPlanCode.dataNotPreserved);
      }

      // 4. From here on ONLY the final upgraded session is used.
      if (!_isPublishedSession(staged)) {
        return fail(MigrationActivationPlanCode.stagedSessionInvalid);
      }
      final check = await _verifier.verify(staged);
      if (!check.isBasicVerified) {
        return fail(MigrationActivationPlanCode.stagedNotEligible);
      }
      final rec = await transactions.read(transactionId);
      final record = rec.record;
      if (rec.state == RestoreTransactionState.valid &&
          record != null &&
          (record.stagedDatabaseSha256 != staged.databaseSha256 ||
              record.stagedSchemaVersion != staged.sourceSchemaVersion)) {
        return fail(MigrationActivationPlanCode.transactionRecordStale);
      }
      final swap = await swapPreparation.prepare(
          transactionId: transactionId, staged: staged);
      final plan = swap.plan;
      if (plan == null) {
        return fail(MigrationActivationPlanCode.planRefused,
            swapCode: swap.code);
      }
      if (plan.stagedDatabaseSha256 != staged.databaseSha256 ||
          plan.stagedDatabaseSizeBytes != staged.databaseSizeBytes ||
          plan.stagedSchemaVersion != staged.sourceSchemaVersion ||
          plan.stagedDatabasePath != staged.databasePath ||
          plan.stagingSessionId != staged.sessionId) {
        return fail(MigrationActivationPlanCode.planMetadataMismatch);
      }

      // 5. Store (never overwrite), then verify the live file is unchanged.
      final stored = await _store(path, plan);
      if (!stored) {
        return fail(MigrationActivationPlanCode.storeFailed);
      }
      if (await _fingerprintOf(plan.liveDatabasePath) != before) {
        return fail(MigrationActivationPlanCode.liveChanged);
      }
      return MigrationActivationPlanResult.stored(plan, path,
          upgrade: upgrade, verification: verified, preservation: preserved);
    } catch (_) {
      return fail(MigrationActivationPlanCode.internalError);
    }
  }

  /// Strict read of the stored plan; null when missing, malformed or not
  /// describing the transaction's restore record. Changes nothing.
  Future<PreparedSwapPlan?> read(String transactionId) async {
    try {
      final path = planPathFor(transactionId);
      if (path == null) return null;
      final file = File(path);
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      if (await file.length() > kMaxActivationPlanBytes) return null;
      final plan = _decode(await file.readAsString(), transactionId);
      if (plan == null) return null;
      final rec = await transactions.read(transactionId);
      final record = rec.record;
      if (rec.state != RestoreTransactionState.valid ||
          record == null ||
          record.problem != null ||
          !plan.readiness.matchesRestoreRecord(record) ||
          plan.stagingSessionId != record.stagingSessionId ||
          plan.activeDatabaseFileName != record.activeDatabaseFileName ||
          plan.stagedDatabaseSha256 != record.stagedDatabaseSha256 ||
          plan.snapshotSha256 != record.snapshotSha256) {
        return null;
      }
      return plan;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------- internals

  bool _isPublishedSession(StagedBackup s) {
    final dir = s.sessionDirectory
        .split(_sep)
        .where((e) => e.isNotEmpty)
        .lastOrNull;
    return dir != null &&
        dir == '$kStagedPrefix${s.sessionId}' &&
        s.databasePath == '${s.sessionDirectory}$_sep$kStagedDatabaseFileName';
  }

  /// existence + size + modification time of the live database file, read
  /// from the file system only (never opened). 'unknown' when the record is
  /// unusable (the swap preparation then refuses anyway).
  Future<String> _liveFingerprint(String transactionId) async {
    final read = await transactions.read(transactionId);
    final name = read.record?.activeDatabaseFileName;
    if (name == null) return 'unknown';
    return _fingerprintOf(
        '${swapPreparation.snapshots.liveDatabaseDirectory.path}$_sep$name');
  }

  Future<String> _fingerprintOf(String path) async {
    final t = await FileSystemEntity.type(path, followLinks: false);
    if (t != FileSystemEntityType.file) return 'absent:${t.toString()}';
    final st = await File(path).stat();
    return 'file:${st.size}:${st.modified.microsecondsSinceEpoch}';
  }

  Map<String, Object?> _encode(PreparedSwapPlan p) => {
        'planFormatVersion': kActivationPlanFormatVersion,
        'transactionId': p.transactionId,
        'stagingSessionId': p.stagingSessionId,
        'activeDatabaseFileName': p.activeDatabaseFileName,
        'activeSchemaVersion': p.activeSchemaVersion,
        'liveDatabasePath': p.liveDatabasePath,
        'stagedDatabasePath': p.stagedDatabasePath,
        'stagedDatabaseSha256': p.stagedDatabaseSha256,
        'stagedDatabaseSizeBytes': p.stagedDatabaseSizeBytes,
        'stagedSchemaVersion': p.stagedSchemaVersion,
        'snapshotPath': p.snapshotPath,
        'snapshotSha256': p.snapshotSha256,
        'pendingFileName': p.pendingFileName,
        'pendingPath': p.pendingPath,
        'retiredFileName': p.retiredFileName,
        'retiredPath': p.retiredPath,
        'readiness': p.readiness.toJson(),
        'steps': p.steps.map((s) => s.name).toList(),
        'executed': false,
        'activated': false,
      };

  PreparedSwapPlan? _decode(String text, String transactionId) {
    final raw = jsonDecode(text);
    if (raw is! Map<String, dynamic> ||
        raw['planFormatVersion'] != kActivationPlanFormatVersion ||
        raw['executed'] != false ||
        raw['activated'] != false ||
        raw['transactionId'] != transactionId) {
      return null;
    }
    String? s(String k) => raw[k] is String ? raw[k] as String : null;
    int? i(String k) => raw[k] is int ? raw[k] as int : null;
    final txnDir = transactions.directoryFor(transactionId);
    final readiness = ActivationReadiness.fromJson(raw['readiness']);
    final r = readiness.readiness;
    final live = s('activeDatabaseFileName');
    final pending = s('pendingFileName');
    final retired = s('retiredFileName');
    final snapshotPath = s('snapshotPath');
    final stagedPath = s('stagedDatabasePath');
    final sha = s('stagedDatabaseSha256');
    final snapSha = s('snapshotSha256');
    final session = s('stagingSessionId');
    final liveSchema = i('activeSchemaVersion');
    final stagedSchema = i('stagedSchemaVersion');
    final size = i('stagedDatabaseSizeBytes');
    final livePath = s('liveDatabasePath');
    final pendingPath = s('pendingPath');
    final retiredPath = s('retiredPath');
    if (txnDir == null ||
        r == null ||
        !r.isReady ||
        live == null ||
        pending == null ||
        retired == null ||
        snapshotPath == null ||
        stagedPath == null ||
        sha == null ||
        snapSha == null ||
        session == null ||
        liveSchema == null ||
        stagedSchema == null ||
        size == null ||
        size < 0 ||
        livePath == null ||
        pendingPath == null ||
        retiredPath == null) {
      return null;
    }
    // The stored plan must keep the exact shape the engine builds.
    final liveDir = livePath.substring(
        0, livePath.length > live.length ? livePath.length - live.length - 1 : 0);
    if (!isValidRestoreIdentifier(session) ||
        pending != '$live.restore-$transactionId.$kSwapPendingSuffix' ||
        retired != '$live.restore-$transactionId.$kSwapRetiredSuffix' ||
        livePath != '$liveDir$_sep$live' ||
        pendingPath != '$liveDir$_sep$pending' ||
        retiredPath != '$liveDir$_sep$retired' ||
        snapshotPath != '$txnDir$_sep$kLiveSnapshotFileName' ||
        !stagedPath.endsWith('$_sep$kStagedDatabaseFileName') ||
        r.transactionId != transactionId ||
        r.stagingSessionId != session ||
        r.activeDatabaseFileName != live ||
        r.activeSchemaVersion != liveSchema ||
        r.stagedSchemaVersion != stagedSchema ||
        r.stagedDatabaseSha256 != sha ||
        r.snapshotSha256 != snapSha) {
      return null;
    }
    return PreparedSwapPlan(
      transactionId: transactionId,
      stagingSessionId: session,
      activeDatabaseFileName: live,
      activeSchemaVersion: liveSchema,
      liveDatabasePath: livePath,
      stagedDatabasePath: stagedPath,
      stagedDatabaseSha256: sha,
      stagedDatabaseSizeBytes: size,
      stagedSchemaVersion: stagedSchema,
      snapshotPath: snapshotPath,
      snapshotSha256: snapSha,
      pendingFileName: pending,
      pendingPath: pendingPath,
      retiredFileName: retired,
      retiredPath: retiredPath,
      readiness: r,
    );
  }

  /// Atomic, never overwriting. True only when the file reads back as the
  /// same plan.
  Future<bool> _store(String path, PreparedSwapPlan plan) async {
    final text = jsonEncode(_encode(plan));
    if (text.length > kMaxActivationPlanBytes) return false;
    final tmp = File('$path$kActivationPlanTempSuffix');
    final dest = File(path);
    var tmpCreated = false;
    var destCreated = false;
    try {
      await tmp.create(exclusive: true);
      tmpCreated = true;
      await (writeTemp ?? _defaultWrite)(tmp, text);
      if (await tmp.readAsString() != text) throw const FormatException();
      await dest.create(exclusive: true);
      destCreated = true;
      await tmp.rename(path);
      tmpCreated = false;
      final back = _decode(await dest.readAsString(), plan.transactionId);
      if (back != null && jsonEncode(_encode(back)) == text) return true;
      throw const FormatException();
    } catch (_) {
      // Remove only what THIS call created.
      try {
        if (destCreated) await dest.delete();
      } catch (_) {}
      try {
        if (tmpCreated) await tmp.delete();
      } catch (_) {}
      return false;
    }
  }

  static Future<void> _defaultWrite(File f, String text) =>
      f.writeAsString(text, flush: true);
}
