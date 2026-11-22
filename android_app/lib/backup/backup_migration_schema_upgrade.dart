import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:sqlite3/sqlite3.dart';

import '../brain/brain_migration.dart'
    show BrainMigration, BrainStorageException;
import '../brain/brain_migrations.dart' show brainMigrations;
import '../brain/brain_migrator.dart' show BrainMigrator;
import 'backup_device_compatibility.dart'
    show DeviceCompatibilityValidator, SchemaCompatibilityStatus;
import 'backup_migration_restore_preparation.dart'
    show MigrationRestorePreparationResult;
import 'backup_sql.dart';
import 'backup_staged_verifier.dart'
    show StagedDatabaseBasicReport, StagedDatabaseVerifier;
import 'backup_staging.dart'
    show
        StagedBackup,
        kStagedDatabaseFileName,
        kStagedPrefix,
        kStagingSessionFileName;

// Imported database SCHEMA MIGRATION (staging only).
//
// SCOPE: upgrades the staged database of a prepared migration (B42,
// `MigrationRestorePreparationResult`) from its older schema version to this
// build's version, with the EXISTING migrations. It never opens, reads or
// modifies the imported package (the staged database is already an exact
// copy of it) and never touches the Live database; nothing is activated.
//
// REUSED, NOT DUPLICATED
//   * `DeviceCompatibilityValidator.checkSchemaVersion` (B56) decides whether
//     a migration is needed and a path exists (newer / unknown / no path ->
//     refused before anything is copied).
//   * `BrainMigrator` + `brainMigrations`: every step is the existing
//     migration, applied sequentially from the database's current version,
//     each in its own `BEGIN IMMEDIATE` transaction (rolled back on error).
//   * `StagedDatabaseVerifier`: the staged session is verified before the
//     upgrade and again, unchanged, after it.
//
// HOW (all inside the isolated `staged-<id>/` directory)
//   1 verify      the staged session verifies as it was recorded.
//   2 copy        brain-staged.sqlite -> brain-migrating.sqlite (work copy).
//   3 migrate     the migrator runs on the WORK COPY only; integrity_check
//                 must be "ok" and user_version the expected final version.
//   4 swap        staged file moved aside, work copy moved into place,
//                 `staging-session.json` rewritten atomically with the new
//                 size / SHA-256 / schema version (the recorded
//                 `sourceSchemaVersion` is the schema the staged database
//                 now has, which is what the later plan and restore record
//                 read).
//   5 verify      StagedDatabaseVerifier on the new record. If it fails, the
//                 swap is undone (original staged database and record put
//                 back).
// A failure at any point removes the work copy and leaves the staged session
// as it was (reported as `stagedIntact`, verified with the same verifier).
// Only the aside copy of the old staged file is deleted, and only after
// success; nothing outside the staged session directory is touched.
//
// Interrupted run: stale work/aside files are never overwritten or guessed
// at; the next run reports `staleWorkFiles` and changes nothing. Discard the
// staged session and prepare it again (the imported package is intact).
//
// Failure messages are codes only; nothing is logged.

const String kMigratingDatabaseFileName = 'brain-migrating.sqlite';
const String kPreMigrationSuffix = '.pre-migration';

enum SchemaUpgradeStatus {
  /// Migrated and verified.
  upgraded,

  /// Already at this build's version; nothing changed.
  notNeeded,
  failed,
}

enum SchemaUpgradeCode {
  none,
  notPrepared,
  stagedSessionInvalid,
  stagedNotEligible,
  schemaNewerThanSupported,
  unsupportedSchemaVersion,
  noMigrationPath,
  staleWorkFiles,
  copyFailed,
  migrationFailed,
  integrityFailed,
  swapFailed,
  verificationFailed,
  internalError,
}

class SchemaUpgradeResult {
  const SchemaUpgradeResult._(this.status, this.code,
      {this.fromVersion,
      this.resultingSchemaVersion,
      this.appliedMigrations = const [],
      this.staged,
      this.verification,
      this.stagedIntact});

  final SchemaUpgradeStatus status;
  final SchemaUpgradeCode code;

  /// Schema version of the staged database before the upgrade.
  final int? fromVersion;

  /// Schema version of the staged database now: the new one after
  /// `upgraded`, the unchanged one otherwise.
  final int? resultingSchemaVersion;

  /// Migration versions applied, in order.
  final List<int> appliedMigrations;

  /// The staged session record to use from now on (updated after `upgraded`,
  /// the original otherwise). Null only when there was nothing to read.
  final StagedBackup? staged;

  /// Fresh read-only verification of [staged] (upgraded / notNeeded).
  final StagedDatabaseBasicReport? verification;

  /// After a failure: the original staged session still verifies as before.
  final bool? stagedIntact;

  bool get isSuccess =>
      status == SchemaUpgradeStatus.upgraded ||
      status == SchemaUpgradeStatus.notNeeded;

  /// The Live database and the imported package are never touched.
  bool get liveDatabaseModified => false;
  bool get activated => false;
}

class MigrationSchemaUpgrader {
  MigrationSchemaUpgrader({
    List<BrainMigration>? migrations,
    StagedDatabaseVerifier verifier = const StagedDatabaseVerifier(),
  })  : _migrations = migrations ?? brainMigrations,
        _verifier = verifier,
        _compat = DeviceCompatibilityValidator(
            migrations: migrations ?? brainMigrations,
            latestSchemaVersion: _latestOf(migrations ?? brainMigrations));

  final List<BrainMigration> _migrations;
  final StagedDatabaseVerifier _verifier;
  final DeviceCompatibilityValidator _compat;

  static int _latestOf(List<BrainMigration> m) =>
      m.isEmpty ? 0 : (m.map((e) => e.version).reduce((a, b) => a > b ? a : b));

  String get _sep => Platform.pathSeparator;

  Future<SchemaUpgradeResult> upgrade(
      MigrationRestorePreparationResult preparation) async {
    final staged = preparation.staged;
    if (!preparation.isPrepared || staged == null) {
      return const SchemaUpgradeResult._(
          SchemaUpgradeStatus.failed, SchemaUpgradeCode.notPrepared);
    }
    return upgradeStaged(staged);
  }

  Future<SchemaUpgradeResult> upgradeStaged(StagedBackup staged) async {
    final from = staged.sourceSchemaVersion;
    SchemaUpgradeResult fail(SchemaUpgradeCode c, {bool? intact}) =>
        SchemaUpgradeResult._(SchemaUpgradeStatus.failed, c,
            fromVersion: from,
            resultingSchemaVersion: from,
            staged: staged,
            stagedIntact: intact);

    final dir = staged.sessionDirectory;
    final stagedPath = '$dir$_sep$kStagedDatabaseFileName';
    final migPath = '$dir$_sep$kMigratingDatabaseFileName';
    final asidePath = '$stagedPath$kPreMigrationSuffix';
    final jsonPath = '$dir$_sep$kStagingSessionFileName';
    var workTouched = false;
    var phase = 0; // 1 staged moved aside, 2 work copy in place, 3 json written
    String? originalJson;

    try {
      // 0. Shape of the session.
      final dirName =
          dir.split(_sep).where((e) => e.isNotEmpty).lastOrNull ?? '';
      if (!dirName.startsWith(kStagedPrefix) ||
          staged.databasePath != stagedPath ||
          await FileSystemEntity.type(dir, followLinks: false) !=
              FileSystemEntityType.directory) {
        return fail(SchemaUpgradeCode.stagedSessionInvalid);
      }

      // 1. Is an upgrade needed, and is there a path? (B56)
      final c = _compat.checkSchemaVersion(from);
      switch (c.status) {
        case SchemaCompatibilityStatus.current:
          final v = await _verifier.verify(staged);
          if (!v.isBasicVerified) return fail(SchemaUpgradeCode.stagedNotEligible);
          return SchemaUpgradeResult._(
              SchemaUpgradeStatus.notNeeded, SchemaUpgradeCode.none,
              fromVersion: from,
              resultingSchemaVersion: from,
              staged: staged,
              verification: v.report);
        case SchemaCompatibilityStatus.unsupportedNewer:
          return fail(SchemaUpgradeCode.schemaNewerThanSupported);
        case SchemaCompatibilityStatus.unsupportedVersion:
          return fail(SchemaUpgradeCode.unsupportedSchemaVersion);
        case SchemaCompatibilityStatus.noMigrationPath:
          return fail(SchemaUpgradeCode.noMigrationPath);
        case SchemaCompatibilityStatus.migrationRequired:
          break;
      }
      final target = c.requiredMigrationVersion!;

      // 2. The staged session must verify as recorded; no stale leftovers.
      final before = await _verifier.verify(staged);
      if (!before.isBasicVerified) {
        return fail(SchemaUpgradeCode.stagedNotEligible);
      }
      for (final p in [migPath, asidePath, '$migPath-journal', '$migPath-wal', '$migPath-shm']) {
        if (await FileSystemEntity.type(p, followLinks: false) !=
            FileSystemEntityType.notFound) {
          return fail(SchemaUpgradeCode.staleWorkFiles);
        }
      }
      originalJson = await File(jsonPath).readAsString();

      // 3. Work copy (the staged file is only read).
      workTouched = true;
      try {
        await File(stagedPath).copy(migPath);
      } catch (_) {
        await _removeWork(migPath);
        return fail(SchemaUpgradeCode.copyFailed, intact: await _intact(staged));
      }

      // 4. Migrate the WORK COPY with the existing migrator.
      final int finalVersion;
      try {
        final db = sqlite3.open(migPath);
        try {
          finalVersion = BrainMigrator(_migrations).migrate(db);
          final r = db.select(BackupSql.integrityCheck);
          final ok = r.length == 1 && r.first.values.first == 'ok';
          if (!ok || finalVersion != target || db.userVersion != target) {
            db.dispose();
            await _removeWork(migPath);
            return fail(SchemaUpgradeCode.integrityFailed,
                intact: await _intact(staged));
          }
        } finally {
          try {
            db.dispose();
          } catch (_) {}
        }
      } on BrainStorageException {
        await _removeWork(migPath);
        return fail(SchemaUpgradeCode.migrationFailed,
            intact: await _intact(staged));
      } catch (_) {
        await _removeWork(migPath);
        return fail(SchemaUpgradeCode.migrationFailed,
            intact: await _intact(staged));
      }
      // Single-file result: no journal / wal left next to the work copy.
      for (final p in ['$migPath-journal', '$migPath-wal', '$migPath-shm']) {
        if (await FileSystemEntity.type(p, followLinks: false) !=
            FileSystemEntityType.notFound) {
          await _removeWork(migPath);
          return fail(SchemaUpgradeCode.integrityFailed,
              intact: await _intact(staged));
        }
      }
      final f = File(migPath);
      final size = await f.length();
      final digest = (await sha256.bind(f.openRead()).first).toString();
      final migrated = StagedBackup(
        sessionId: staged.sessionId,
        sessionDirectory: staged.sessionDirectory,
        databasePath: stagedPath,
        backupId: staged.backupId,
        brainId: staged.brainId,
        sourceSchemaVersion: target,
        formatVersion: staged.formatVersion,
        databaseSha256: digest,
        databaseSizeBytes: size,
        stagedAt: staged.stagedAt,
      );

      // 5. Swap inside the staged directory, then rewrite the record.
      try {
        await File(stagedPath).rename(asidePath);
        phase = 1;
        await File(migPath).rename(stagedPath);
        phase = 2;
        workTouched = false;
        if (!await _writeText(jsonPath, jsonEncode(migrated.toJson()))) {
          throw const FormatException();
        }
        phase = 3;
      } catch (_) {
        await _undo(stagedPath, asidePath, jsonPath, originalJson, phase);
        await _removeWork(migPath);
        return fail(SchemaUpgradeCode.swapFailed, intact: await _intact(staged));
      }

      // 6. Verify the upgraded session; undo the swap if it does not verify.
      final after = await _verifier.verify(migrated);
      if (!after.isBasicVerified || after.report?.schemaVersion != target) {
        await _undo(stagedPath, asidePath, jsonPath, originalJson, phase);
        return fail(SchemaUpgradeCode.verificationFailed,
            intact: await _intact(staged));
      }
      // Success: only now is the aside copy of the old staged file removed.
      try {
        await File(asidePath).delete();
      } catch (_) {}
      return SchemaUpgradeResult._(
          SchemaUpgradeStatus.upgraded, SchemaUpgradeCode.none,
          fromVersion: from,
          resultingSchemaVersion: target,
          appliedMigrations: c.migrationSteps,
          staged: migrated,
          verification: after.report);
    } catch (_) {
      if (workTouched) await _removeWork(migPath);
      if (phase > 0 && originalJson != null) {
        await _undo(stagedPath, asidePath, jsonPath, originalJson, phase);
      }
      return fail(SchemaUpgradeCode.internalError);
    }
  }

  /// Puts the original staged database and record back after a failed swap.
  Future<void> _undo(String stagedPath, String asidePath, String jsonPath,
      String? originalJson, int phase) async {
    try {
      if (phase >= 2) {
        // The migrated file is in place: remove it, restore the original.
        try {
          if (await FileSystemEntity.type(stagedPath, followLinks: false) ==
              FileSystemEntityType.file) {
            await File(stagedPath).delete();
          }
        } catch (_) {}
      }
      if (phase >= 1 &&
          await FileSystemEntity.type(asidePath, followLinks: false) ==
              FileSystemEntityType.file) {
        await File(asidePath).rename(stagedPath);
      }
      if (phase >= 3 && originalJson != null) {
        await _writeText(jsonPath, originalJson);
      }
    } catch (_) {}
  }

  Future<bool> _intact(StagedBackup original) async {
    try {
      return (await _verifier.verify(original)).isBasicVerified;
    } catch (_) {
      return false;
    }
  }

  /// Removes only the work copy and its SQLite side files.
  Future<void> _removeWork(String migPath) async {
    for (final p in [migPath, '$migPath-journal', '$migPath-wal', '$migPath-shm']) {
      try {
        if (await FileSystemEntity.type(p, followLinks: false) ==
            FileSystemEntityType.file) {
          await File(p).delete();
        }
      } catch (_) {}
    }
  }

  /// Atomic replace of [path] (temp file in the same directory -> rename).
  Future<bool> _writeText(String path, String text) async {
    final tmp = File('$path.tmp');
    try {
      if (await FileSystemEntity.type(tmp.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await tmp.delete();
      }
      await tmp.writeAsString(text, flush: true);
      await tmp.rename(path);
      return true;
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return false;
    }
  }
}
