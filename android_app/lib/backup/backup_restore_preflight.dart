import 'dart:io';

import '../brain/brain_database.dart' show BrainDatabase;
import '../brain/brain_storage.dart';
import 'backup_live_snapshot.dart' show isValidRestoreIdentifier;
import 'backup_staged_relationships.dart' show StagedRelationshipCode;
import 'backup_staging.dart'
    show StagedBackup, kStagedDatabaseFileName, kStagedPrefix;
import 'backup_staging_workflow.dart';
import 'backup_validator.dart' show kRequiredTablesBySchemaVersion;

// Part 3C3-A1 — Restore preflight (pre-activation inspection).
//
// SCOPE: decide, WITHOUT changing anything, whether a retained staging
// session is fit to be restored later. It activates nothing, replaces
// nothing, closes nothing and never changes the active database path.
//
// Checks (in order; the first failure stops the preflight):
//   1 session id is well formed (never used as a path unchecked)
//   2 the session exists                  RestoreStagingWorkflow.inspectSession
//   3 the session is the one requested, and its directory/database are the
//     real, un-linked `<stagingRoot>/staged-<id>/brain-staged.sqlite`
//   4 FRESH verification of the staged database ON DISK (reuses the 3C2
//     verifiers through inspectSession: SHA-256, SQLite open, integrity,
//     schema, tables, relationships, record accessibility)
//   4b (B129C) no row covered by a final-deletion tombstone is present in the
//     staged database now (read-only check against the backup's embedded
//     tombstones and the live tombstone log; unreadable log = refusal)
//   5 `staging-result.json` reports success. It is NEVER sufficient alone:
//     step 4 is always required too; a recorded success that the fresh
//     verification contradicts is a failure, and a missing/false record is a
//     failure as well.
//   6 the schema version is supported and consistent
//   7 the staged file can be opened and read
//   8 the active database can be identified (BrainStorage state, path and
//     open connection) and is separate from the staging area. The path is
//     read before and after and must be identical.
//
// The live database is neither opened by a new handle nor written: only
// BrainStorage's status and `BrainDatabase.path`/`isOpen` are read.
// Nothing is logged; messages carry codes only.

/// Why a preflight failed. Stable: 3C3-A2 switches on it.
enum RestorePreflightCode {
  invalidSessionId,
  sessionNotFound,
  sessionMismatch,
  unsafeSessionLocation,
  stagedVerificationFailed,

  /// B129C: the staged database passed verification but a row covered by a
  /// final-deletion tombstone is present (deletions not applied, registered
  /// after they were applied), or the deletion log / foundation could not be
  /// read. Restoring it could bring a deleted item back, so it is refused.
  stagedDeletionsNotApplied,
  stagingResultNotSuccessful,
  unsupportedSchemaVersion,
  stagedDatabaseUnreadable,
  activeDatabaseUnavailable,
  activeDatabaseUnsafe,
  internalError,
}

/// Result of [RestorePreflight.run]. Never throws for a bad session.
class RestorePreflightResult {
  const RestorePreflightResult._({
    required this.sessionId,
    required this.code,
    required this.message,
    required this.staged,
    required this.schemaVersion,
    required this.databaseSha256,
    required this.databaseSizeBytes,
    required this.activeDatabasePath,
    required this.freshlyVerified,
    required this.recordedSuccess,
    required this.verificationCodes,
  });

  const RestorePreflightResult.ready({
    required String this.sessionId,
    required StagedBackup this.staged,
    required int this.schemaVersion,
    required String this.databaseSha256,
    required int this.databaseSizeBytes,
    required String this.activeDatabasePath,
    required bool? this.recordedSuccess,
  })  : code = null,
        message = null,
        freshlyVerified = true,
        verificationCodes = const [];

  const RestorePreflightResult.rejected({
    required this.sessionId,
    required RestorePreflightCode this.code,
    required String this.message,
    this.freshlyVerified = false,
    this.recordedSuccess,
    this.verificationCodes = const [],
  })  : staged = null,
        schemaVersion = null,
        databaseSha256 = null,
        databaseSizeBytes = null,
        activeDatabasePath = null;

  /// The id that was asked about (null only if none could be read).
  final String? sessionId;
  final RestorePreflightCode? code;
  final String? message;

  /// Non-null ONLY when [isReady].
  final StagedBackup? staged;
  final int? schemaVersion;
  final String? databaseSha256;
  final int? databaseSizeBytes;

  /// Path of the active database as identified (unchanged by the preflight).
  final String? activeDatabasePath;

  /// The staged database was re-verified from disk during this preflight.
  final bool freshlyVerified;

  /// What `staging-result.json` said (informational; never trusted alone).
  final bool? recordedSuccess;

  /// Codes of the 3C2 relationship verifier when step 4 failed.
  final List<StagedRelationshipCode> verificationCodes;

  /// All checks passed. This is "ready for a later activation step", not
  /// "activated".
  bool get isReady => code == null && staged != null;

  /// A preflight NEVER activates anything.
  bool get activated => false;
}

/// Pre-activation inspection of a retained staging session.
class RestorePreflight {
  RestorePreflight({required this.workflow, required this.storage});

  /// The existing staging workflow (reused; its engine owns the staging root).
  final RestoreStagingWorkflow workflow;

  /// Owner of the live database connection. Only read: `status`, `database`.
  final BrainStorage storage;

  String get _sep => Platform.pathSeparator;

  Future<RestorePreflightResult> run(String sessionId) async {
    try {
      // 1. Id.
      if (!isValidRestoreIdentifier(sessionId)) {
        return RestorePreflightResult.rejected(
            sessionId: null,
            code: RestorePreflightCode.invalidSessionId,
            message: 'The session id is not valid');
      }

      // 2. Existence + 4. fresh verification (the workflow re-verifies the
      // database on disk; recordedSuccess is only a hint).
      final inspection = await workflow.inspectSession(sessionId);
      if (inspection == null) {
        return RestorePreflightResult.rejected(
            sessionId: sessionId,
            code: RestorePreflightCode.sessionNotFound,
            message: 'No retained staging session has this id');
      }
      final staged = inspection.staged;

      // 3. Session identity and location (pure + link-aware).
      final locationProblem = await _checkSessionLocation(sessionId, staged);
      if (locationProblem != null) {
        return RestorePreflightResult.rejected(
            sessionId: sessionId,
            code: locationProblem.$1,
            message: locationProblem.$2,
            recordedSuccess: inspection.recordedSuccess);
      }

      // B129C: verified database, but the final deletions are not (or cannot
      // be shown to be) applied: fail closed, no activation.
      if (inspection.verification.isRelationshipVerified &&
          !inspection.deletionCheck.isClean) {
        return RestorePreflightResult.rejected(
          sessionId: sessionId,
          code: RestorePreflightCode.stagedDeletionsNotApplied,
          message: 'The staged database is not free of deleted items '
              '(${inspection.deletionCheck.code.name})',
          freshlyVerified: true,
          recordedSuccess: inspection.recordedSuccess,
        );
      }

      if (!inspection.isVerified) {
        return RestorePreflightResult.rejected(
          sessionId: sessionId,
          code: RestorePreflightCode.stagedVerificationFailed,
          message: 'The staged database failed fresh verification',
          recordedSuccess: inspection.recordedSuccess,
          verificationCodes: [
            for (final f in inspection.verification.failures) f.code,
          ],
        );
      }
      final report = inspection.verification.report!;

      // 5. The staging result must report success (and never alone).
      if (inspection.recordedSuccess != true) {
        return RestorePreflightResult.rejected(
            sessionId: sessionId,
            code: RestorePreflightCode.stagingResultNotSuccessful,
            message: 'The staging result does not report success',
            freshlyVerified: true,
            recordedSuccess: inspection.recordedSuccess);
      }

      // 6. Schema version supported and consistent.
      if (!kRequiredTablesBySchemaVersion.containsKey(report.schemaVersion) ||
          report.schemaVersion != staged.sourceSchemaVersion ||
          report.databaseSha256 != staged.databaseSha256) {
        return RestorePreflightResult.rejected(
            sessionId: sessionId,
            code: RestorePreflightCode.unsupportedSchemaVersion,
            message: 'The staged schema version is not supported',
            freshlyVerified: true,
            recordedSuccess: inspection.recordedSuccess);
      }

      // 7. Readable.
      if (!_canRead(staged.databasePath)) {
        return RestorePreflightResult.rejected(
            sessionId: sessionId,
            code: RestorePreflightCode.stagedDatabaseUnreadable,
            message: 'The staged database cannot be read',
            freshlyVerified: true,
            recordedSuccess: inspection.recordedSuccess);
      }

      // 8. Active database identification (read-only, path must not move).
      final before = _activePath();
      if (before.$1 != null) {
        return RestorePreflightResult.rejected(
            sessionId: sessionId,
            code: before.$1!,
            message: before.$2!,
            freshlyVerified: true,
            recordedSuccess: inspection.recordedSuccess);
      }
      final activePath = before.$3!;
      if (_isInside(activePath, workflow.engine.stagingRoot.path) ||
          _same(activePath, staged.databasePath)) {
        return RestorePreflightResult.rejected(
            sessionId: sessionId,
            code: RestorePreflightCode.activeDatabaseUnsafe,
            message: 'The active database is inside the staging area',
            freshlyVerified: true,
            recordedSuccess: inspection.recordedSuccess);
      }
      final after = _activePath();
      if (after.$3 != activePath) {
        return RestorePreflightResult.rejected(
            sessionId: sessionId,
            code: RestorePreflightCode.activeDatabaseUnavailable,
            message: 'The active database path changed during the preflight',
            freshlyVerified: true,
            recordedSuccess: inspection.recordedSuccess);
      }

      return RestorePreflightResult.ready(
        sessionId: sessionId,
        staged: staged,
        schemaVersion: report.schemaVersion,
        databaseSha256: staged.databaseSha256,
        databaseSizeBytes: staged.databaseSizeBytes,
        activeDatabasePath: activePath,
        recordedSuccess: inspection.recordedSuccess,
      );
    } catch (_) {
      return RestorePreflightResult.rejected(
          sessionId: isValidRestoreIdentifier(sessionId) ? sessionId : null,
          code: RestorePreflightCode.internalError,
          message: 'Unexpected preflight error');
    }
  }

  // ---------------------------------------------------------- internals

  /// (code, message) when the session is not exactly
  /// `<stagingRoot>/staged-<id>/brain-staged.sqlite`, or is a link.
  Future<(RestorePreflightCode, String)?> _checkSessionLocation(
      String sessionId, StagedBackup staged) async {
    final root = _normalize(workflow.engine.stagingRoot.path);
    final dir = '$root$_sep$kStagedPrefix$sessionId';
    if (staged.sessionId != sessionId) {
      return (
        RestorePreflightCode.sessionMismatch,
        'The session record does not belong to the requested id'
      );
    }
    if (_normalize(staged.sessionDirectory) != dir ||
        staged.databasePath != '${staged.sessionDirectory}$_sep'
            '$kStagedDatabaseFileName') {
      return (
        RestorePreflightCode.unsafeSessionLocation,
        'The staged database is not in its own session directory'
      );
    }
    if (await FileSystemEntity.type(staged.sessionDirectory,
                followLinks: false) !=
            FileSystemEntityType.directory ||
        await FileSystemEntity.type(staged.databasePath, followLinks: false) !=
            FileSystemEntityType.file) {
      return (
        RestorePreflightCode.unsafeSessionLocation,
        'The staged session contains a link or a non-regular file'
      );
    }
    // A link anywhere above the session (e.g. the root itself) would let the
    // staged data live elsewhere: the resolved path must still be the session.
    final resolved = await Directory(staged.sessionDirectory)
        .resolveSymbolicLinks();
    final resolvedRoot =
        await workflow.engine.stagingRoot.resolveSymbolicLinks();
    if (_normalize(resolved) !=
        _normalize('$resolvedRoot$_sep$kStagedPrefix$sessionId')) {
      return (
        RestorePreflightCode.unsafeSessionLocation,
        'The staged session resolves outside the staging area'
      );
    }
    return null;
  }

  bool _canRead(String path) {
    try {
      final raf = File(path).openSync();
      try {
        return raf.readSync(16).length == 16;
      } finally {
        raf.closeSync();
      }
    } catch (_) {
      return false;
    }
  }

  /// (failure code, message, path). Reads only BrainStorage state.
  (RestorePreflightCode?, String?, String?) _activePath() {
    final status = storage.status;
    final path = status.databasePath;
    if (!status.isInitialized || path == null) {
      return (
        RestorePreflightCode.activeDatabaseUnavailable,
        'The active database is not ready',
        null
      );
    }
    final BrainDatabase db;
    try {
      db = storage.database;
    } catch (_) {
      return (
        RestorePreflightCode.activeDatabaseUnavailable,
        'The active database connection is not open',
        null
      );
    }
    if (!db.isOpen || db.path == null || db.path != path) {
      return (
        RestorePreflightCode.activeDatabaseUnavailable,
        'The active database connection does not match its storage path',
        null
      );
    }
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.file) {
      return (
        RestorePreflightCode.activeDatabaseUnavailable,
        'The active database file is missing',
        null
      );
    }
    return (null, null, path);
  }

  String _normalize(String p) {
    var s = Directory(p).absolute.path;
    while (s.length > 1 && s.endsWith(_sep)) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  bool _same(String a, String b) => _normalize(a) == _normalize(b);

  bool _isInside(String child, String parent) {
    final c = _normalize(child);
    final p = _normalize(parent);
    return c == p || c.startsWith('$p$_sep');
  }
}
