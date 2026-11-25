import 'dart:convert';
import 'dart:io';

import 'backup_brain_restore.dart'
    show
        BrainRestoreDeletionApplier,
        BrainRestoreDeletionCheck,
        BrainRestoreDeletionPlan,
        BrainRestoreDeletionResult,
        BrainRestoreDeletionStatus;
import 'backup_engine.dart' show BackupCancellationToken;
import 'backup_staged_relationships.dart';
import 'backup_staged_verifier.dart' show StagedVerificationCode;
import 'backup_staging.dart';
import 'backup_validator.dart'
    show
        BackupValidationCode,
        BackupValidationReport,
        kRequiredTablesBySchemaVersion;

// Part 3C2-B2B2 — Staging workflow integration and completion.
//
// SCOPE: one coherent, gated workflow that chains the components of the
// earlier parts WITHOUT re-implementing any of them:
//
//   1 validate backup      BackupValidator          (3C2-A, run by the engine)
//   2 workspace            BackupStagingEngine      (3C2-B1, unique work dir)
//   3 extract              BackupStagingEngine      (3C2-B1, brain.sqlite only)
//   4 open independently   StagedDatabaseVerifier   (3C2-B2A, read-only handle)
//   5 SQLite integrity     StagedDatabaseVerifier   (3C2-B2A)
//   6 schema + tables      StagedDatabaseVerifier   (3C2-B2A)
//   7 relationships        StagedRelationshipVerifier (3C2-B2B1; it runs 4-6
//                          itself first, so 4-7 are ONE call and nothing is
//                          computed twice)
//   8 record accessibility StagedRelationshipVerifier (3C2-B2B1)
//   9 deletions            BrainRestoreDeletionApplier (B129, B129C): the
//                          final-deletion tombstones (the ones embedded in
//                          the backup + the live tombstone log) are applied
//                          to the staged database BEFORE it is reported
//                          usable. Fail closed: an unreadable live log or a
//                          failed application discards the session and the
//                          restore is refused.
//  10 re-verification      StagedRelationshipVerifier again on the NEW staged
//                          database (only when rows were actually removed;
//                          when nothing was applied the file is byte-for-byte
//                          the one step 7-8 just verified). The baseline is
//                          the manifest's counts minus the deliberate
//                          removals.
//  11 result               RestoreStagingResult
//
// B129C: this is the DIRECT restore path. The migration path
// (MigrationRestoreWorkflow) never goes through [stage]: it applies the same
// applier once to its own upgraded session. [inspectSession], which both
// paths reach through RestorePreflight, only READS: it re-checks that no
// deleted row is present in the session now (see [deletionApplier]).
//
// A step is only attempted when every earlier step passed. Success means ALL
// mandatory checks passed; any failure yields a failed result, and the failed
// session is removed (unless `keepFailedSessions`), never reported as usable.
//
// SESSION LIFECYCLE
//   * A successful session stays in `<root>/staged-<id>/` until
//     [RestoreStagingWorkflow.cleanupSession] is called explicitly (it is
//     retained for Part 3C3). Nothing here deletes it automatically.
//   * A session that fails after extraction is deleted at once (its directory
//     name is checked by the engine: only a direct `staged-*` child of the
//     staging root can be removed).
//   * Each session has its own random directory (BackupStagingEngine), so
//     sessions are isolated and cannot overwrite each other.
//   * A small `staging-result.json` (codes and counts only, no record content)
//     is written next to a successful session. It is a convenience record,
//     NEVER trusted: [inspectSession] re-verifies the database from disk.
//
// NOT DONE HERE: activation, replacing/renaming/opening the live database,
// switching connections, rollback, device migration, brain_id policy,
// migration v1 -> v2 (Part 3C3 and later). This file imports neither
// BrainDatabase nor BrainStorage. Nothing is logged; messages carry codes,
// table names and counts only.

const String kStagingResultFileName = 'staging-result.json';
const int kStagingResultFormatVersion = 1;

/// Outcome of one mandatory step.
enum StagingStepStatus {
  /// The step ran and succeeded.
  passed,

  /// The step ran and failed.
  failed,

  /// An earlier step failed, so this step was not attempted.
  notRun,

  /// The step has nothing to check for this backup (e.g. relationships in a
  /// schema without the entity tables).
  notApplicable,
}

/// The step that stopped the workflow.
enum RestoreStagingStep {
  backupValidation,
  extraction,
  databaseOpening,
  sqliteIntegrity,
  schemaVersion,
  requiredTables,
  relationships,
  recordAccessibility,

  /// B129C: the final-deletion tombstones could not be applied to the staged
  /// database (unreadable live log, rejected foundation, failed application).
  deletionApplication,

  /// B129C: the staged database failed verification AFTER the deletions were
  /// applied.
  postDeletionVerification,
}

enum StagingCleanupStatus {
  /// Nothing to clean (success, or no session directory was ever published).
  notNeeded,

  /// The failed session directory was removed.
  removed,

  /// Removal was attempted and did not succeed.
  failed,

  /// Failed session deliberately kept (`keepFailedSessions`).
  kept,
}

/// Complete result of [RestoreStagingWorkflow.stage].
///
/// `isSuccess` is DERIVED from the step statuses: it cannot be true while a
/// mandatory step failed or was not run.
class RestoreStagingResult {
  const RestoreStagingResult._({
    required this.sessionId,
    required this.backupValidation,
    required this.extraction,
    required this.databaseOpening,
    required this.sqliteIntegrity,
    required this.schemaVersionCheck,
    required this.requiredTablesCheck,
    required this.relationships,
    required this.recordAccessibility,
    required this.deletions,
    required this.deletionResult,
    required this.schemaVersion,
    required this.requiredTables,
    required this.staged,
    required this.relationshipReport,
    required this.cleanup,
    required this.failedStep,
    required this.failureCode,
    required this.failureMessage,
    required this.stagingCode,
    required this.validationCode,
    required this.basicCode,
    required this.relationshipCodes,
    required this.countsBaselineCompared,
    required this.resultRecordWritten,
  });

  /// Session id. Null only when no session was ever created (backup rejected
  /// before the workspace existed).
  final String? sessionId;

  final StagingStepStatus backupValidation;
  final StagingStepStatus extraction;
  final StagingStepStatus databaseOpening;
  final StagingStepStatus sqliteIntegrity;
  final StagingStepStatus schemaVersionCheck;
  final StagingStepStatus requiredTablesCheck;
  final StagingStepStatus relationships;
  final StagingStepStatus recordAccessibility;

  /// B129C: final-deletion tombstones applied to the staged database, and the
  /// staged database re-verified afterwards. `passed` also when no row was
  /// covered by a tombstone (see [deletionsRemovedCount]).
  final StagingStepStatus deletions;

  /// B129C: what the existing applier reported (null = step not reached).
  final BrainRestoreDeletionResult? deletionResult;

  /// Rows removed from the staged database by the final-deletion step.
  int get deletionsRemovedCount => deletionResult?.removedCount ?? 0;

  /// Schema version of the staged database (set once it was read).
  final int? schemaVersion;

  /// Names of the tables required for [schemaVersion] (set once the required
  /// table check passed).
  final List<String> requiredTables;

  /// The staged database reference. Non-null ONLY when [isSuccess]: a failed
  /// session is never handed out, even if its files were kept.
  final StagedBackup? staged;

  /// Detailed 3C2-B2B1 report, present whenever relationships were inspected.
  final StagedRelationshipReport? relationshipReport;

  final StagingCleanupStatus cleanup;

  final RestoreStagingStep? failedStep;

  /// Stable name of the first failing code (e.g. `integrityCheckFailed`).
  final String? failureCode;
  final String? failureMessage;

  /// Underlying codes of the reused components (at most one of the first
  /// three is set).
  final BackupStagingCode? stagingCode;
  final BackupValidationCode? validationCode;
  final StagedVerificationCode? basicCode;
  final List<StagedRelationshipCode> relationshipCodes;

  /// True when the manifest-independent row counts measured by 3C2-A on the
  /// archived database were compared with the staged database.
  final bool countsBaselineCompared;

  /// Whether `staging-result.json` was written (success only; best effort).
  final bool resultRecordWritten;

  /// True only when EVERY mandatory step passed (or was not applicable) and a
  /// retained staged database exists.
  bool get isSuccess =>
      staged != null &&
      failedStep == null &&
      _ok(backupValidation) &&
      _ok(extraction) &&
      _ok(databaseOpening) &&
      _ok(sqliteIntegrity) &&
      _ok(schemaVersionCheck) &&
      _ok(requiredTablesCheck) &&
      _ok(relationships) &&
      _ok(recordAccessibility) &&
      _ok(deletions);

  RestoreStagingResult _withRecordWritten(bool written) =>
      RestoreStagingResult._(
        sessionId: sessionId,
        backupValidation: backupValidation,
        extraction: extraction,
        databaseOpening: databaseOpening,
        sqliteIntegrity: sqliteIntegrity,
        schemaVersionCheck: schemaVersionCheck,
        requiredTablesCheck: requiredTablesCheck,
        relationships: relationships,
        recordAccessibility: recordAccessibility,
        deletions: deletions,
        deletionResult: deletionResult,
        schemaVersion: schemaVersion,
        requiredTables: requiredTables,
        staged: staged,
        relationshipReport: relationshipReport,
        cleanup: cleanup,
        failedStep: failedStep,
        failureCode: failureCode,
        failureMessage: failureMessage,
        stagingCode: stagingCode,
        validationCode: validationCode,
        basicCode: basicCode,
        relationshipCodes: relationshipCodes,
        countsBaselineCompared: countsBaselineCompared,
        resultRecordWritten: written,
      );

  /// Same as [isSuccess]; the staged database passed every mandatory check.
  bool get verified => isSuccess;

  /// Staging NEVER activates anything.
  bool get activated => false;

  /// Location of the retained staged database (null unless [isSuccess]).
  String? get stagedDatabasePath => staged?.databasePath;

  static bool _ok(StagingStepStatus s) =>
      s == StagingStepStatus.passed || s == StagingStepStatus.notApplicable;

  /// Content-free summary (codes, statuses, counts).
  Map<String, Object?> toJson() => {
        'resultFormatVersion': kStagingResultFormatVersion,
        'sessionId': sessionId,
        'success': isSuccess,
        'backupValidation': backupValidation.name,
        'extraction': extraction.name,
        'databaseOpening': databaseOpening.name,
        'sqliteIntegrity': sqliteIntegrity.name,
        'schemaVersionCheck': schemaVersionCheck.name,
        'requiredTablesCheck': requiredTablesCheck.name,
        'relationships': relationships.name,
        'recordAccessibility': recordAccessibility.name,
        'deletions': deletions.name,
        'deletionsRemovedCount': deletionsRemovedCount,
        'deletionsMergedTombstones': deletionResult?.mergedTombstones ?? 0,
        'schemaVersion': schemaVersion,
        'requiredTableCount': requiredTables.length,
        'countsBaselineCompared': countsBaselineCompared,
        'failedStep': failedStep?.name,
        'failureCode': failureCode,
        'activated': false,
      };
}

/// What [RestoreStagingWorkflow.inspectSession] reports for a retained session.
class StagingSessionInspection {
  const StagingSessionInspection({
    required this.staged,
    required this.verification,
    required this.recordedSuccess,
    required this.deletionCheck,
  });

  final StagedBackup staged;

  /// FRESH read-only verification of the database currently on disk.
  final StagedRelationshipResult verification;

  /// What `staging-result.json` recorded (null if absent/unreadable). Never
  /// trusted: only [verification] decides.
  final bool? recordedSuccess;

  /// B129C: FRESH read-only check that no row covered by a final-deletion
  /// tombstone (backup's or live log's) is present in the session now.
  final BrainRestoreDeletionCheck deletionCheck;

  /// The database passed fresh verification AND no deleted row is present.
  /// Anything uncertain (unreadable live log, unreadable foundation) is not
  /// verified.
  bool get isVerified =>
      verification.isRelationshipVerified && deletionCheck.isClean;
  bool get activated => false;
}

/// Runs the complete staging workflow and manages staged sessions.
class RestoreStagingWorkflow {
  RestoreStagingWorkflow({
    required this.engine,

    /// B129C: required on purpose (same as MigrationRestoreWorkflow). A
    /// workflow that could not apply the final-deletion tombstones could hand
    /// out a staged database that brings a deleted item back.
    required this.deletionApplier,
    this.relationshipVerifier = const StagedRelationshipVerifier(),
    this.keepFailedSessions = false,
  });

  final BackupStagingEngine engine;

  /// The EXISTING B129 applier (and, through it, the live tombstone log).
  final BrainRestoreDeletionApplier deletionApplier;
  final StagedRelationshipVerifier relationshipVerifier;

  /// Keep the files of a session that failed verification (diagnostics only).
  /// Default false: failed staging data is removed.
  final bool keepFailedSessions;

  /// Session ids are the random suffix of `Directory.createTemp`; this check
  /// keeps an id from ever being used as a path.
  static final RegExp _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

  /// Validate -> stage -> open -> integrity -> schema -> tables ->
  /// relationships -> accessibility. Never throws for a bad backup.
  Future<RestoreStagingResult> stage(
    File archive, {
    BackupCancellationToken? cancellation,
  }) async {
    final BackupStagingResult staging;
    try {
      staging = await engine.stage(archive, cancellation: cancellation);
    } catch (_) {
      return _failure(
        step: RestoreStagingStep.extraction,
        code: 'internalError',
        message: 'Unexpected staging error',
        validation: StagingStepStatus.notRun,
        extraction: StagingStepStatus.failed,
      );
    }

    // Steps 1-3 (reused engine): validation, workspace, extraction.
    if (!staging.isStaged) return _fromStagingFailure(staging);
    final staged = staging.staged!;
    final report = staging.validationReport;

    // Steps 4-8 (reused verifiers). A baseline is only supplied when the
    // validator's measured row counts are available.
    final baseline = report == null
        ? null
        : StagedRelationshipBaseline(tableCounts: report.tableCounts);
    final StagedRelationshipResult rel;
    try {
      rel = await relationshipVerifier.verify(staged, baseline: baseline);
    } catch (_) {
      return _discardAndFail(
        staged,
        step: RestoreStagingStep.databaseOpening,
        code: 'internalError',
        message: 'Unexpected verification error',
        baselineCompared: false,
      );
    }
    return _fromVerification(staged, rel, baseline != null, report);
  }

  /// Retained sessions (read-only listing). Survives an app restart.
  Future<List<StagedBackup>> listSessions() => engine.listStagedSessions();

  /// Looks a retained session up by id. Null for an unknown or malformed id.
  Future<StagedBackup?> findSession(String sessionId) async {
    if (!_idPattern.hasMatch(sessionId)) return null;
    for (final s in await engine.listStagedSessions()) {
      if (s.sessionId == sessionId) return s;
    }
    return null;
  }

  /// Re-verifies a retained session from disk (read-only). Never modifies the
  /// session and never activates it. Null when the session does not exist.
  Future<StagingSessionInspection?> inspectSession(String sessionId) async {
    final staged = await findSession(sessionId);
    if (staged == null) return null;
    final verification = await relationshipVerifier.verify(staged);
    // B129C: read-only; never writes, merges or applies anything.
    final deletionCheck = await deletionApplier.checkStaged(staged);
    return StagingSessionInspection(
      staged: staged,
      verification: verification,
      recordedSuccess: await _readRecordedSuccess(staged),
      deletionCheck: deletionCheck,
    );
  }

  /// Explicit cleanup of ONE retained session. Returns whether it was removed.
  /// Never called automatically for a successful session.
  Future<bool> cleanupSession(String sessionId) async {
    if (!_idPattern.hasMatch(sessionId)) return false;
    try {
      final staged = await findSession(sessionId);
      if (staged != null) return await engine.discardStagedSession(staged);
      // A damaged session (unreadable metadata, wrong size) is not listed but
      // must still be removable. Only a REAL directory (not a link) directly
      // under the staging root, with the staged- prefix, is considered; the
      // engine re-checks the location before deleting.
      final dir = '${engine.stagingRoot.path}${Platform.pathSeparator}'
          '$kStagedPrefix$sessionId';
      if (await FileSystemEntity.type(dir, followLinks: false) !=
          FileSystemEntityType.directory) {
        return false;
      }
      return await engine.discardStagedSession(StagedBackup(
        sessionId: sessionId,
        sessionDirectory: dir,
        databasePath: '$dir${Platform.pathSeparator}$kStagedDatabaseFileName',
        backupId: '',
        brainId: '',
        sourceSchemaVersion: 0,
        formatVersion: 0,
        databaseSha256: '',
        databaseSizeBytes: 0,
        stagedAt: '',
      ));
    } catch (_) {
      return false;
    }
  }

  /// Removes leftovers of killed runs (never `staged-*`). See the engine.
  Future<int> cleanupStaleTemporaryFiles() =>
      engine.cleanupStaleTemporaryFiles();

  // ---------------------------------------------------------- internals

  RestoreStagingResult _fromStagingFailure(BackupStagingResult s) {
    final validated = s.validationPassed;
    final validationFailed = s.code == BackupStagingCode.validationFailed;
    final StagingStepStatus validation = validationFailed
        ? StagingStepStatus.failed
        : validated
            ? StagingStepStatus.passed
            : StagingStepStatus.notRun;
    final RestoreStagingStep step;
    final StagingStepStatus extraction;
    if (validationFailed) {
      step = RestoreStagingStep.backupValidation;
      extraction = StagingStepStatus.notRun;
    } else if (validated) {
      step = RestoreStagingStep.extraction;
      extraction = StagingStepStatus.failed;
    } else {
      // Rejected before the backup was judged (unsafe/unavailable staging
      // area, cancellation, internal error): validation did not complete.
      step = RestoreStagingStep.backupValidation;
      extraction = StagingStepStatus.notRun;
    }
    return _failure(
      step: step,
      code: s.code!.name,
      message: s.message!,
      validation: validation,
      extraction: extraction,
      stagingCode: s.code,
      validationCode: s.validationCode,
    );
  }

  Future<RestoreStagingResult> _fromVerification(
    StagedBackup staged,
    StagedRelationshipResult rel,
    bool baselineCompared,
    BackupValidationReport? validation,
  ) async {
    if (rel.isRelationshipVerified) {
      return _applyDeletionsAndFinish(staged, rel, validation);
    }

    final codes = [for (final f in rel.failures) f.code];
    final first = rel.failures.first;
    final basic = rel.basicCode;
    if (basic != null) {
      return _discardAndFail(
        staged,
        step: _stepForBasic(basic),
        code: basic.name,
        message: 'Staged database verification failed (${basic.name})',
        basicCode: basic,
        baselineCompared: false,
        schemaVersion: _versionAfterBasic(basic) ? staged.sourceSchemaVersion : null,
      );
    }
    final onlyOpening = first.code == StagedRelationshipCode.databaseUnavailable;
    final onlyInternal = first.code == StagedRelationshipCode.internalError;
    return _discardAndFail(
      staged,
      step: (onlyOpening || onlyInternal)
          ? RestoreStagingStep.databaseOpening
          : _stepForRelationship(codes),
      code: first.code.name,
      message: first.message,
      relationshipCodes: codes,
      relationshipReport: rel.report,
      baselineCompared: rel.report?.baselineCompared ?? false,
      schemaVersion: rel.report?.schemaVersion,
      // Past B2A: opening, integrity, schema and tables all passed.
      pastBasic: !(onlyOpening || onlyInternal),
    );
  }

  // ------------------------------------------------ B129C: final deletions

  /// Tables whose rows disappear by `ON DELETE CASCADE` when an entity row is
  /// removed. Their expected count after a removal is not derivable from the
  /// manifest, so it is not part of the after-deletion baseline (their
  /// consistency is still covered by the foreign-key and relationship checks
  /// of the re-verification).
  static const Set<String> _cascadeTables = {
    'knowledge_memories',
    'skill_knowledge',
    'skill_experiences',
  };

  /// Manifest counts minus the deliberate removals (entity tables only).
  /// Null when the validator's measured counts are not available.
  static StagedRelationshipBaseline? _afterDeletionBaseline(
      BackupValidationReport? validation, BrainRestoreDeletionPlan? plan) {
    if (validation == null) return null;
    final removed = plan?.removedIds ?? const <String, List<String>>{};
    final counts = <String, int>{};
    for (final e in validation.tableCounts.entries) {
      if (removed.isNotEmpty && _cascadeTables.contains(e.key)) continue;
      counts[e.key] = e.value - (removed[e.key]?.length ?? 0);
    }
    return StagedRelationshipBaseline(tableCounts: counts);
  }

  /// Step 9-11: applies the final-deletion tombstones to the verified staged
  /// session (the EXISTING [BrainRestoreDeletionApplier]), re-verifies the
  /// resulting database, and only then records success. Any failure discards
  /// the session: a staged database that still holds (or may hold) a deleted
  /// item is never handed out.
  Future<RestoreStagingResult> _applyDeletionsAndFinish(
    StagedBackup staged,
    StagedRelationshipResult first,
    BackupValidationReport? validation,
  ) async {
    final firstReport = first.report!;
    final BrainRestoreDeletionResult removal;
    try {
      removal = await deletionApplier.applyStaged(staged,
          expectedFoundationSha256: validation?.brainFoundationSha256);
    } catch (_) {
      // applyStaged never throws; a throw is still a refusal.
      return _discardAfterDeletions(staged, firstReport,
          step: RestoreStagingStep.deletionApplication,
          code: 'internalError',
          message: 'Unexpected error applying the final deletions');
    }
    final applied = removal.staged;
    if (!removal.isSuccess || applied == null) {
      return _discardAfterDeletions(staged, firstReport,
          step: RestoreStagingStep.deletionApplication,
          code: removal.code.name,
          message: 'Final deletions could not be applied to the staged '
              'database (${removal.code.name})',
          deletionResult: removal);
    }

    var report = firstReport;
    if (removal.status == BrainRestoreDeletionStatus.applied) {
      // Rows were removed: the database on disk is a NEW file. Re-verify it
      // from scratch (read-only) against the manifest counts minus the
      // deliberate removals.
      final StagedRelationshipResult again;
      try {
        again = await relationshipVerifier.verify(applied,
            baseline: _afterDeletionBaseline(validation, removal.plan));
      } catch (_) {
        return _discardAfterDeletions(staged, firstReport,
            step: RestoreStagingStep.postDeletionVerification,
            code: 'internalError',
            message: 'Unexpected error verifying the database after the '
                'final deletions',
            deletionResult: removal);
      }
      if (!again.isRelationshipVerified || again.report == null) {
        final code = again.basicCode?.name ??
            (again.failures.isEmpty
                ? 'verificationFailed'
                : again.failures.first.code.name);
        return _discardAfterDeletions(staged, firstReport,
            step: RestoreStagingStep.postDeletionVerification,
            code: code,
            message: 'The staged database failed verification after the '
                'final deletions ($code)',
            deletionResult: removal,
            relationshipCodes: [for (final f in again.failures) f.code]);
      }
      report = again.report!;
    }

    final required =
        (kRequiredTablesBySchemaVersion[report.schemaVersion] ?? <String>{})
            .toList()
          ..sort();
    final ok = report.relationshipsApplicable
        ? StagingStepStatus.passed
        : StagingStepStatus.notApplicable;
    final record = RestoreStagingResult._(
      sessionId: applied.sessionId,
      backupValidation: StagingStepStatus.passed,
      extraction: StagingStepStatus.passed,
      databaseOpening: StagingStepStatus.passed,
      sqliteIntegrity: StagingStepStatus.passed,
      schemaVersionCheck: StagingStepStatus.passed,
      requiredTablesCheck: StagingStepStatus.passed,
      relationships: ok,
      recordAccessibility: ok,
      deletions: StagingStepStatus.passed,
      deletionResult: removal,
      schemaVersion: report.schemaVersion,
      requiredTables: required,
      staged: applied,
      relationshipReport: report,
      cleanup: StagingCleanupStatus.notNeeded,
      failedStep: null,
      failureCode: null,
      failureMessage: null,
      stagingCode: null,
      validationCode: null,
      basicCode: null,
      relationshipCodes: const [],
      countsBaselineCompared: report.baselineCompared,
      resultRecordWritten: false,
    );
    final written = await _writeRecord(applied, record);
    return written ? record._withRecordWritten(true) : record;
  }

  /// Failure of the final-deletion step (or of the re-verification after it).
  /// Every step up to accessibility had passed before this point. The session
  /// directory (the same one whatever file is in it) is discarded unless
  /// `keepFailedSessions`; a kept failed session has no success record, so the
  /// preflight refuses it.
  Future<RestoreStagingResult> _discardAfterDeletions(
    StagedBackup staged,
    StagedRelationshipReport verified, {
    required RestoreStagingStep step,
    required String code,
    required String message,
    BrainRestoreDeletionResult? deletionResult,
    List<StagedRelationshipCode> relationshipCodes = const [],
  }) async {
    var cleanup = StagingCleanupStatus.kept;
    var finalMessage = message;
    if (!keepFailedSessions) {
      var removed = false;
      try {
        removed = await engine.discardStagedSession(staged);
      } catch (_) {
        removed = false;
      }
      cleanup =
          removed ? StagingCleanupStatus.removed : StagingCleanupStatus.failed;
      if (!removed) {
        finalMessage = '$message (cleanup of the failed session did not '
            'succeed)';
      }
    }
    final required =
        (kRequiredTablesBySchemaVersion[verified.schemaVersion] ?? <String>{})
            .toList()
          ..sort();
    final ok = verified.relationshipsApplicable
        ? StagingStepStatus.passed
        : StagingStepStatus.notApplicable;
    return RestoreStagingResult._(
      sessionId: staged.sessionId,
      backupValidation: StagingStepStatus.passed,
      extraction: StagingStepStatus.passed,
      databaseOpening: StagingStepStatus.passed,
      sqliteIntegrity: StagingStepStatus.passed,
      schemaVersionCheck: StagingStepStatus.passed,
      requiredTablesCheck: StagingStepStatus.passed,
      relationships: ok,
      recordAccessibility: ok,
      deletions: StagingStepStatus.failed,
      deletionResult: deletionResult,
      schemaVersion: verified.schemaVersion,
      requiredTables: required,
      staged: null, // a session with unapplied deletions is never handed out
      relationshipReport: verified,
      cleanup: cleanup,
      failedStep: step,
      failureCode: code,
      failureMessage: finalMessage,
      stagingCode: null,
      validationCode: null,
      basicCode: null,
      relationshipCodes: relationshipCodes,
      countsBaselineCompared: verified.baselineCompared,
      resultRecordWritten: false,
    );
  }

  /// Which earlier steps had passed when the basic verifier stopped at [c].
  /// B2A order: file/open -> integrity -> version -> tables(+indexes,structure).
  static RestoreStagingStep _stepForBasic(StagedVerificationCode c) {
    switch (c) {
      case StagedVerificationCode.integrityCheckFailed:
        return RestoreStagingStep.sqliteIntegrity;
      case StagedVerificationCode.unsupportedSchemaVersion:
      case StagedVerificationCode.schemaVersionMismatch:
        return RestoreStagingStep.schemaVersion;
      case StagedVerificationCode.missingTables:
      case StagedVerificationCode.missingIndexes:
      case StagedVerificationCode.schemaStructureMismatch:
        return RestoreStagingStep.requiredTables;
      default:
        return RestoreStagingStep.databaseOpening;
    }
  }

  static bool _versionAfterBasic(StagedVerificationCode c) =>
      c == StagedVerificationCode.missingTables ||
      c == StagedVerificationCode.missingIndexes ||
      c == StagedVerificationCode.schemaStructureMismatch;

  /// Relationship failure -> first failing relationship-level step.
  static RestoreStagingStep _stepForRelationship(
      List<StagedRelationshipCode> codes) {
    final accessibilityOnly = codes.every((c) =>
        c == StagedRelationshipCode.recordsInaccessible);
    return accessibilityOnly
        ? RestoreStagingStep.recordAccessibility
        : RestoreStagingStep.relationships;
  }

  /// Statuses for a failure that stopped at [step] inside verification.
  static List<StagingStepStatus> _statuses(RestoreStagingStep step,
      {required bool pastBasic, List<StagedRelationshipCode>? relCodes}) {
    // order: opening, integrity, schema, tables, relationships, accessibility
    const order = [
      RestoreStagingStep.databaseOpening,
      RestoreStagingStep.sqliteIntegrity,
      RestoreStagingStep.schemaVersion,
      RestoreStagingStep.requiredTables,
      RestoreStagingStep.relationships,
      RestoreStagingStep.recordAccessibility,
    ];
    final at = order.indexOf(step);
    final out = <StagingStepStatus>[];
    for (var i = 0; i < order.length; i++) {
      if (i < at) {
        out.add(StagingStepStatus.passed);
      } else if (i == at) {
        out.add(StagingStepStatus.failed);
      } else {
        out.add(StagingStepStatus.notRun);
      }
    }
    if (pastBasic && relCodes != null) {
      // Relationship verification runs ALL its checks: report both levels.
      final accessFailed =
          relCodes.contains(StagedRelationshipCode.recordsInaccessible);
      final relFailed = relCodes.any(
          (c) => c != StagedRelationshipCode.recordsInaccessible);
      out[4] = relFailed ? StagingStepStatus.failed : StagingStepStatus.passed;
      out[5] = accessFailed ? StagingStepStatus.failed : StagingStepStatus.passed;
    }
    return out;
  }

  Future<RestoreStagingResult> _discardAndFail(
    StagedBackup staged, {
    required RestoreStagingStep step,
    required String code,
    required String message,
    StagedVerificationCode? basicCode,
    List<StagedRelationshipCode> relationshipCodes = const [],
    StagedRelationshipReport? relationshipReport,
    required bool baselineCompared,
    int? schemaVersion,
    bool pastBasic = false,
  }) async {
    final s = _statuses(step,
        pastBasic: pastBasic,
        relCodes: pastBasic ? relationshipCodes : null);
    var cleanup = StagingCleanupStatus.kept;
    var finalMessage = message;
    if (!keepFailedSessions) {
      var removed = false;
      try {
        removed = await engine.discardStagedSession(staged);
      } catch (_) {
        removed = false;
      }
      cleanup = removed
          ? StagingCleanupStatus.removed
          : StagingCleanupStatus.failed;
      if (!removed) {
        // The verification failure stays the reported failure; the leftover
        // is reported separately, never hidden.
        finalMessage = '$message (cleanup of the failed session did not '
            'succeed)';
      }
    }
    final required = schemaVersion == null
        ? <String>[]
        : ((kRequiredTablesBySchemaVersion[schemaVersion] ?? <String>{})
            .toList()
          ..sort());
    final tablesPassed = s[3] == StagingStepStatus.passed;
    return RestoreStagingResult._(
      sessionId: staged.sessionId,
      backupValidation: StagingStepStatus.passed,
      extraction: StagingStepStatus.passed,
      databaseOpening: s[0],
      sqliteIntegrity: s[1],
      schemaVersionCheck: s[2],
      requiredTablesCheck: s[3],
      relationships: s[4],
      recordAccessibility: s[5],
      deletions: StagingStepStatus.notRun,
      deletionResult: null,
      schemaVersion: schemaVersion,
      requiredTables: tablesPassed ? required : const [],
      staged: null, // a failed session is never handed out
      relationshipReport: relationshipReport,
      cleanup: cleanup,
      failedStep: step,
      failureCode: code,
      failureMessage: finalMessage,
      stagingCode: null,
      validationCode: null,
      basicCode: basicCode,
      relationshipCodes: relationshipCodes,
      countsBaselineCompared: baselineCompared,
      resultRecordWritten: false,
    );
  }

  RestoreStagingResult _failure({
    required RestoreStagingStep step,
    required String code,
    required String message,
    required StagingStepStatus validation,
    required StagingStepStatus extraction,
    BackupStagingCode? stagingCode,
    BackupValidationCode? validationCode,
  }) {
    return RestoreStagingResult._(
      sessionId: null,
      backupValidation: validation,
      extraction: extraction,
      databaseOpening: StagingStepStatus.notRun,
      sqliteIntegrity: StagingStepStatus.notRun,
      schemaVersionCheck: StagingStepStatus.notRun,
      requiredTablesCheck: StagingStepStatus.notRun,
      relationships: StagingStepStatus.notRun,
      recordAccessibility: StagingStepStatus.notRun,
      deletions: StagingStepStatus.notRun,
      deletionResult: null,
      schemaVersion: null,
      requiredTables: const [],
      staged: null,
      relationshipReport: null,
      cleanup: StagingCleanupStatus.notNeeded,
      failedStep: step,
      failureCode: code,
      failureMessage: message,
      stagingCode: stagingCode,
      validationCode: validationCode,
      basicCode: null,
      relationshipCodes: const [],
      countsBaselineCompared: false,
      resultRecordWritten: false,
    );
  }

  /// Writes `staging-result.json` atomically (temp file + rename). Best
  /// effort: a failure here does not change the verification outcome.
  Future<bool> _writeRecord(
      StagedBackup staged, RestoreStagingResult result) async {
    final sep = Platform.pathSeparator;
    final target = '${staged.sessionDirectory}$sep$kStagingResultFileName';
    final tmp = File('$target.tmp');
    try {
      await tmp.writeAsString(jsonEncode(result.toJson()), flush: true);
      await tmp.rename(target);
      return true;
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      return false;
    }
  }

  Future<bool?> _readRecordedSuccess(StagedBackup staged) async {
    try {
      final sep = Platform.pathSeparator;
      final f =
          File('${staged.sessionDirectory}$sep$kStagingResultFileName');
      if (!await f.exists()) return null;
      final j = jsonDecode(await f.readAsString());
      if (j is! Map<String, dynamic>) return null;
      final v = j['success'];
      return v is bool ? v : null;
    } catch (_) {
      return null;
    }
  }
}
