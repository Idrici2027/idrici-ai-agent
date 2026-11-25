import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'backup_migration_import.dart' show ImportedMigrationPackage;
import 'backup_migration_schema_upgrade.dart' show SchemaUpgradeResult;
import 'backup_staged_verifier.dart'
    show StagedDatabaseVerifier, StagedVerificationCode;
import 'backup_staging.dart' show StagedBackup;
import 'backup_validator.dart' show kLatestSupportedSchemaVersion;

// POST-UPGRADE database VERIFICATION (READ-ONLY).
//
// SCOPE: after [MigrationSchemaUpgrader] (B57) upgraded the staged database,
// answer with ONE explicit result whether it is sound and the imported
// package is untouched. Nothing is opened for writing, repaired, migrated,
// moved, copied, activated or deleted; the Live database is never touched.
//
// REUSED: [StagedDatabaseVerifier] does every database check on the staged
// file, unchanged: regular file with the recorded size / SHA-256, SQLite
// header, OPENS read-only, `PRAGMA integrity_check`, `user_version` equal to
// the record's version, required tables, migration indexes and their stored
// definitions. This file adds only
//   * the EXPECTED version: the upgraded schema version must be
//     [expectedSchemaVersion] (default: this build's newest version);
//   * the imported package check: its database file still exists, is a
//     regular file and has the size and SHA-256 recorded by the import
//     (so it is the same bytes that were imported), and is not the staged
//     file;
//   * the explicit issue list.
// The two groups of checks both run, so one result lists every problem.
//
// LIMIT: the staged session must be the one the upgrade just wrote (the
// verifier compares the file with `staging-session.json`'s record); run it
// before the staged database is used for activation.
//
// PRIVACY: codes, names and counts only; no paths, content or raw messages.

enum PostUpgradeStatus { verified, failed }

enum PostUpgradeIssue {
  /// The given [SchemaUpgradeResult] is not a success / has no session.
  upgradeNotSuccessful,

  // staged database (from the existing verifier)
  stagedSessionInvalid,
  stagedDatabaseMissing,
  stagedDatabaseUnreadable,
  stagedFileModified,
  stagedDatabaseNotOpenable,
  integrityCheckFailed,
  unsupportedSchemaVersion,
  schemaVersionMismatch,
  missingTables,
  missingIndexes,
  schemaStructureMismatch,

  // imported package
  importedDatabaseMissing,
  importedDatabaseUnreadable,
  importedDatabaseModified,

  /// The staged session is not derived from this package (other backup /
  /// brain id) or points at the package's own file.
  importedPackageMismatch,
  internalError,
}

class PostUpgradeVerification {
  const PostUpgradeVerification._({
    required this.status,
    required this.issues,
    this.stagedOpened = false,
    this.integrityOk = false,
    this.schemaVersionOk = false,
    this.tablesAndIndexesOk = false,
    this.importedUnchanged = false,
    this.schemaVersion,
    this.tablesChecked,
    this.indexesChecked,
    this.definitionsCompared,
  });

  final PostUpgradeStatus status;

  /// Every problem found, in check order. Empty exactly when verified.
  final List<PostUpgradeIssue> issues;

  /// The upgraded staged database opened read-only.
  final bool stagedOpened;

  /// `PRAGMA integrity_check` passed.
  final bool integrityOk;

  /// `user_version` is the expected, recorded version.
  final bool schemaVersionOk;

  /// Required tables, migration indexes and their definitions exist.
  final bool tablesAndIndexesOk;

  /// The imported package database still has its recorded size and SHA-256.
  final bool importedUnchanged;

  final int? schemaVersion;
  final int? tablesChecked;
  final int? indexesChecked;
  final int? definitionsCompared;

  bool get isVerified => status == PostUpgradeStatus.verified;

  /// Verification never modifies, repairs, activates or deletes anything.
  bool get modifiedAnything => false;
  bool get activated => false;
}

class UpgradedDatabaseVerifier {
  UpgradedDatabaseVerifier({
    StagedDatabaseVerifier verifier = const StagedDatabaseVerifier(),
    int? expectedSchemaVersion,
  })  : _verifier = verifier,
        _expected = expectedSchemaVersion;

  final StagedDatabaseVerifier _verifier;
  final int? _expected;

  int get expectedSchemaVersion => _expected ?? kLatestSupportedSchemaVersion;

  /// Verifies the session of a finished upgrade. A failed upgrade is not
  /// verified (nothing is checked beyond reporting that).
  Future<PostUpgradeVerification> verifyUpgrade(
      SchemaUpgradeResult upgrade, ImportedMigrationPackage imported) async {
    final staged = upgrade.staged;
    if (!upgrade.isSuccess || staged == null) {
      return const PostUpgradeVerification._(
          status: PostUpgradeStatus.failed,
          issues: [PostUpgradeIssue.upgradeNotSuccessful]);
    }
    return verify(staged, imported);
  }

  Future<PostUpgradeVerification> verify(
      StagedBackup staged, ImportedMigrationPackage imported) async {
    final issues = <PostUpgradeIssue>[];
    try {
      // Staged database: the existing verifier.
      final r = await _verifier.verify(staged);
      var opened = false,
          integrity = false,
          versionOk = false,
          structureOk = false;
      final rep = r.report;
      if (rep != null) {
        opened = integrity = versionOk = structureOk = true;
        if (rep.schemaVersion != expectedSchemaVersion ||
            staged.sourceSchemaVersion != expectedSchemaVersion) {
          versionOk = false;
          issues.add(PostUpgradeIssue.schemaVersionMismatch);
        }
      } else {
        final code = r.code ?? StagedVerificationCode.internalError;
        issues.add(_issueOf(code));
        // The verifier stops at the first failing check, in this order.
        final rank = _rank(code);
        opened = rank >= _rank(StagedVerificationCode.integrityCheckFailed) &&
            code != StagedVerificationCode.internalError;
        integrity = opened && rank > _rank(StagedVerificationCode.integrityCheckFailed);
        versionOk = integrity &&
            rank > _rank(StagedVerificationCode.schemaVersionMismatch);
        structureOk = versionOk &&
            rank > _rank(StagedVerificationCode.schemaStructureMismatch);
      }

      // Imported package: unchanged, and the source of this session.
      final importedOk = await _checkImported(staged, imported, issues);

      return PostUpgradeVerification._(
        status:
            issues.isEmpty ? PostUpgradeStatus.verified : PostUpgradeStatus.failed,
        issues: List.unmodifiable(issues),
        stagedOpened: opened,
        integrityOk: integrity,
        schemaVersionOk: versionOk,
        tablesAndIndexesOk: structureOk,
        importedUnchanged: importedOk,
        schemaVersion: rep?.schemaVersion,
        tablesChecked: rep?.tablesChecked,
        indexesChecked: rep?.indexesChecked,
        definitionsCompared: rep?.definitionsCompared,
      );
    } catch (_) {
      return PostUpgradeVerification._(
          status: PostUpgradeStatus.failed,
          issues: List.unmodifiable([...issues, PostUpgradeIssue.internalError]));
    }
  }

  /// Read-only size + SHA-256 of the imported database against the import
  /// record. Adds issues; returns true only when unchanged and linked.
  Future<bool> _checkImported(StagedBackup staged, ImportedMigrationPackage p,
      List<PostUpgradeIssue> issues) async {
    var ok = true;
    if (staged.backupId != p.backupId ||
        staged.brainId != p.brainId ||
        staged.databasePath == p.databasePath) {
      issues.add(PostUpgradeIssue.importedPackageMismatch);
      ok = false;
    }
    try {
      final t = await FileSystemEntity.type(p.databasePath, followLinks: false);
      if (t == FileSystemEntityType.notFound) {
        issues.add(PostUpgradeIssue.importedDatabaseMissing);
        return false;
      }
      if (t != FileSystemEntityType.file) {
        issues.add(PostUpgradeIssue.importedDatabaseUnreadable);
        return false;
      }
      final f = File(p.databasePath);
      if (await f.length() != p.databaseSizeBytes ||
          (await sha256.bind(f.openRead()).first).toString() !=
              p.databaseSha256) {
        issues.add(PostUpgradeIssue.importedDatabaseModified);
        return false;
      }
    } catch (_) {
      issues.add(PostUpgradeIssue.importedDatabaseUnreadable);
      return false;
    }
    return ok;
  }

  static PostUpgradeIssue _issueOf(StagedVerificationCode c) => switch (c) {
        StagedVerificationCode.invalidSession =>
          PostUpgradeIssue.stagedSessionInvalid,
        StagedVerificationCode.databaseMissing =>
          PostUpgradeIssue.stagedDatabaseMissing,
        StagedVerificationCode.databaseUnreadable =>
          PostUpgradeIssue.stagedDatabaseUnreadable,
        StagedVerificationCode.fileModified =>
          PostUpgradeIssue.stagedFileModified,
        StagedVerificationCode.databaseInvalid =>
          PostUpgradeIssue.stagedDatabaseNotOpenable,
        StagedVerificationCode.integrityCheckFailed =>
          PostUpgradeIssue.integrityCheckFailed,
        StagedVerificationCode.unsupportedSchemaVersion =>
          PostUpgradeIssue.unsupportedSchemaVersion,
        StagedVerificationCode.schemaVersionMismatch =>
          PostUpgradeIssue.schemaVersionMismatch,
        StagedVerificationCode.missingTables => PostUpgradeIssue.missingTables,
        StagedVerificationCode.missingIndexes => PostUpgradeIssue.missingIndexes,
        StagedVerificationCode.schemaStructureMismatch =>
          PostUpgradeIssue.schemaStructureMismatch,
        StagedVerificationCode.internalError => PostUpgradeIssue.internalError,
      };

  /// Position of a code in the verifier's fixed check order.
  static int _rank(StagedVerificationCode c) => c.index;
}
