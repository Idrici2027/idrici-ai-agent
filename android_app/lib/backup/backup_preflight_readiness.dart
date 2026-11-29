import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'backup_activation_readiness.dart'
    show
        ActivationReadiness,
        ActivationReadinessStatus,
        ActivationRejectionReason,
        ActivationVerificationStatus;
import 'backup_live_snapshot.dart'
    show LiveDatabaseSnapshotEngine, LiveSnapshotCode;
import 'backup_preflight_foundation.dart'
    show
        PreflightCheckResult,
        PreflightCheckStatus,
        PreflightFoundation,
        PreflightFoundationCode,
        PreflightFoundationReport,
        PreflightSection,
        kMaxPreflightMetadataBytes;
import 'backup_restore_transaction.dart' show RestoreTransactionRecord;
import 'backup_staged_relationships.dart'
    show StagedRelationshipCode, StagedRelationshipVerifier;
import 'backup_staged_verifier.dart'
    show StagedDatabaseVerifier, StagedVerificationCode;
import 'backup_staging.dart' show StagedBackup, kStagingSessionFileName;

// Part 3C3-B2-2B — SQLite verification and READINESS integration of the fresh
// preflight.
//
// SCOPE: complete the fresh preflight that B2-2A started. B2-2A verified the
// transaction + journal, the staged FILE, the safety snapshot and the live
// database identification. This file adds, READ-ONLY:
//   * read-only opening of the staged SQLite file, `PRAGMA integrity_check`,
//     schema version, required tables, required indexes, stored definitions,
//     foreign-key / relationship consistency and the staged fingerprint;
//   * the fingerprint and metadata evidence of the safety snapshot and its
//     agreement with the live-database evidence;
//   * the final evaluation that turns every check into ONE decision, built on
//     the EXISTING B2-1 [ActivationReadiness] model.
//
// REUSED, NOT RECREATED
//   * `StagedDatabaseVerifier` (3C2-B2A): read-only open, integrity_check,
//     user_version (never migrated), required tables / indexes / stored
//     definitions, SHA-256 against the staging record. Called unchanged.
//   * `StagedRelationshipVerifier` (3C2-B2B1): relationships, orphans and
//     `PRAGMA foreign_key_check`. Called unchanged.
//   * `PreflightFoundation` (B2-2A): transaction, journal, staging file,
//     snapshot and live identification. Its report is consumed, not repeated.
//   * `LiveDatabaseSnapshotEngine.findSnapshot` / `verifySnapshot` (A1):
//     read-only snapshot fingerprint + integrity.
//   * `ActivationReadiness.create` / `matchesRestoreRecord` (B2-1): the ONLY
//     readiness model. No second model exists.
//
// READINESS CONTRACT AND MAPPING. B2-1 defines `ActivationReadinessStatus`
// {ready, rejected} plus `ActivationRejectionReason`; that contract is
// preserved unchanged. The four-way distinction asked for by B2-2B is a
// CLASSIFICATION of the same decision ([PreflightVerdict]), mapped onto B2-1:
//   READY               -> status ready,    no rejection reason
//   NOT_READY           -> status rejected, `transactionInvalid`
//   VERIFICATION_FAILED -> status rejected, `snapshotVerificationFailed`,
//                          `stagedVerificationFailed`, `fingerprintMismatch`,
//                          `activeDatabaseUnavailable` or `transactionInvalid`
//                          (reason of the FIRST failed check)
//   MISSING_EVIDENCE    -> status rejected, `snapshotNotVerified`,
//                          `stagedNotVerified`, `stagedDatabaseUnavailable`,
//                          `activeDatabaseUnavailable` or `transactionInvalid`
//                          (reason of the FIRST missing / inconclusive check)
// READY needs EVERY required check to be `passed`. A check that was skipped,
// is unavailable, or is inconclusive is never `passed`.
//
// SAFETY. Nothing here writes, renames, moves, replaces or deletes a file,
// runs a migration, activates a database or rolls back. The staged database
// is only opened through the reused read-only verifiers and hashed by
// streaming; the live database is never opened (only the B2-2A identification
// is consumed). `modifiedAnything` and `activated` are `false` on every
// result. Repeating a run is safe. Diagnostics carry codes, names and counts
// only, never row content, record ids or raw SQLite messages. Nothing is
// logged.
//
// NOT DONE HERE: B2-3 (activation), database swapping, rollback.

/// One required check of the complete preflight. Order = workflow order.
enum PreflightCheckId {
  // ---- B2-2A (consumed)
  transactionJournal,
  stagingFile,
  safetySnapshot,
  liveDatabase,
  // ---- B2-2B: live evidence against the recorded snapshot evidence
  snapshotFingerprint,
  liveEvidence,
  // ---- B2-2B: staged SQLite
  sqliteAccess,
  sqliteIntegrity,
  schemaVersion,
  requiredTables,
  requiredIndexes,
  schemaStructure,
  relationships,
  stagedFingerprint,
}

/// Outcome of one check. Only `passed` can contribute to READY.
enum PreflightCheckOutcome {
  passed,

  /// The check ran and found a defect.
  failed,

  /// The evidence does not exist or the check was skipped.
  missingEvidence,

  /// The check could not reach a conclusion (internal error, unsupported).
  inconclusive,

  /// The state of the transaction forbids activation (completed, closed...).
  notPermitted,
}

/// Four-way classification of the final decision (see the mapping above).
enum PreflightVerdict { ready, notReady, verificationFailed, missingEvidence }

/// Result of one check. Immutable. `diagnostic` is content-free.
class PreflightCheckEntry {
  const PreflightCheckEntry(this.id, this.outcome, {this.code, this.diagnostic});
  const PreflightCheckEntry.passed(this.id, {this.diagnostic})
      : outcome = PreflightCheckOutcome.passed,
        code = null;

  final PreflightCheckId id;
  final PreflightCheckOutcome outcome;

  /// Stable code name (`StagedVerificationCode.name`, ...). Null when passed.
  final String? code;
  final String? diagnostic;

  bool get isPassed => outcome == PreflightCheckOutcome.passed;
}

/// The final result of the complete preflight. Immutable.
class PreflightReadinessDecision {
  PreflightReadinessDecision({
    required this.transactionId,
    required this.verdict,
    required this.checks,
    required this.readiness,
    required this.diagnostics,
  });

  /// The transaction that was asked about.
  final String transactionId;
  final PreflightVerdict verdict;

  /// Exactly one entry per [PreflightCheckId], in workflow order.
  final List<PreflightCheckEntry> checks;

  /// The B2-1 model. Null when no valid restore record could be read or when
  /// the model refused the supplied results.
  final ActivationReadiness? readiness;

  /// Decision-level notes (never row content).
  final List<String> diagnostics;

  /// True only for `ready` AND a valid, record-matching B2-1 model.
  bool get isReady =>
      verdict == PreflightVerdict.ready && (readiness?.isReady ?? false);

  List<PreflightCheckEntry> get failureReasons => checks
      .where((c) =>
          c.outcome == PreflightCheckOutcome.failed ||
          c.outcome == PreflightCheckOutcome.notPermitted)
      .toList();

  List<PreflightCheckEntry> get missingEvidence => checks
      .where((c) =>
          c.outcome == PreflightCheckOutcome.missingEvidence ||
          c.outcome == PreflightCheckOutcome.inconclusive)
      .toList();

  bool get modifiedAnything => false;
  bool get activated => false;
}

// ---------------------------------------------------------------- classifiers

/// Outcome of a failed B2-2A code.
PreflightCheckOutcome classifyFoundationCode(PreflightFoundationCode code) {
  switch (code) {
    case PreflightFoundationCode.transactionCompleted:
    case PreflightFoundationCode.transactionClosed:
    case PreflightFoundationCode.transactionStateNotPermitted:
      return PreflightCheckOutcome.notPermitted;
    case PreflightFoundationCode.transactionMetadataMissing:
    case PreflightFoundationCode.stagedFileMissing:
    case PreflightFoundationCode.stagingMetadataMissing:
    case PreflightFoundationCode.snapshotMissing:
    case PreflightFoundationCode.snapshotMetadataMissing:
    case PreflightFoundationCode.liveDatabaseUnavailable:
    case PreflightFoundationCode.liveDatabaseMissing:
      return PreflightCheckOutcome.missingEvidence;
    case PreflightFoundationCode.internalError:
      return PreflightCheckOutcome.inconclusive;
    default:
      return PreflightCheckOutcome.failed;
  }
}

PreflightCheckId _idOfSection(PreflightSection s) {
  switch (s) {
    case PreflightSection.transaction:
      return PreflightCheckId.transactionJournal;
    case PreflightSection.staging:
      return PreflightCheckId.stagingFile;
    case PreflightSection.snapshot:
      return PreflightCheckId.safetySnapshot;
    case PreflightSection.liveDatabase:
      return PreflightCheckId.liveDatabase;
  }
}

/// Converts the B2-2A results into entries (reused results, not re-run).
List<PreflightCheckEntry> foundationEntries(PreflightFoundationReport report) {
  final out = <PreflightCheckEntry>[];
  for (final PreflightCheckResult r in report.results) {
    final id = _idOfSection(r.section);
    switch (r.status) {
      case PreflightCheckStatus.passed:
        out.add(PreflightCheckEntry.passed(id));
      case PreflightCheckStatus.notEvaluated:
        out.add(PreflightCheckEntry(id, PreflightCheckOutcome.missingEvidence,
            code: 'notEvaluated',
            diagnostic: 'Not evaluated: a prerequisite check produced no '
                'usable restore record'));
      case PreflightCheckStatus.failed:
        final c = r.code!;
        out.add(PreflightCheckEntry(id, classifyFoundationCode(c),
            code: c.name, diagnostic: 'B2-2A check failed: ${c.name}'));
    }
  }
  return out;
}

PreflightCheckEntry _skipped(PreflightCheckId id, String why) =>
    PreflightCheckEntry(id, PreflightCheckOutcome.missingEvidence,
        code: 'skipped', diagnostic: 'Skipped: $why');

// ------------------------------------------------------------- SQLite checks

const List<PreflightCheckId> _sqliteOrder = [
  PreflightCheckId.sqliteAccess,
  PreflightCheckId.sqliteIntegrity,
  PreflightCheckId.schemaVersion,
  PreflightCheckId.requiredTables,
  PreflightCheckId.requiredIndexes,
  PreflightCheckId.schemaStructure,
];

const List<PreflightCheckId> _stagedSqliteIds = [
  ..._sqliteOrder,
  PreflightCheckId.relationships,
  PreflightCheckId.stagedFingerprint,
];

/// Every staged-SQLite check as "skipped" (used when a prerequisite failed).
List<PreflightCheckEntry> skippedStagedSqliteChecks(String why) =>
    [for (final id in _stagedSqliteIds) _skipped(id, why)];

/// Content-free fingerprint of a file: size, modification time, SHA-256.
class _FileFingerprint {
  const _FileFingerprint(this.size, this.modified, this.sha);
  final int size;
  final DateTime modified;
  final String sha;
  bool sameAs(_FileFingerprint o) =>
      size == o.size && modified == o.modified && sha == o.sha;
}

Future<_FileFingerprint?> _fingerprint(String path) async {
  try {
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final f = File(path);
    final before = await f.lastModified();
    final digest = (await sha256.bind(f.openRead()).first).toString();
    return _FileFingerprint(await f.length(), before, digest);
  } catch (_) {
    return null;
  }
}

/// Read-only SQLite / fingerprint verification. Opens nothing for writing.
class PreflightSqliteVerifier {
  PreflightSqliteVerifier({
    this.basic = const StagedDatabaseVerifier(),
    this.relationships = const StagedRelationshipVerifier(),
  });

  final StagedDatabaseVerifier basic;
  final StagedRelationshipVerifier relationships;

  /// Index of the first basic check a [StagedVerificationCode] stops at.
  static int _failingIndex(StagedVerificationCode c) {
    switch (c) {
      case StagedVerificationCode.invalidSession:
      case StagedVerificationCode.databaseMissing:
      case StagedVerificationCode.databaseUnreadable:
      case StagedVerificationCode.fileModified:
      case StagedVerificationCode.databaseInvalid:
      case StagedVerificationCode.internalError:
        return 0;
      case StagedVerificationCode.integrityCheckFailed:
        return 1;
      case StagedVerificationCode.unsupportedSchemaVersion:
      case StagedVerificationCode.schemaVersionMismatch:
        return 2;
      case StagedVerificationCode.missingTables:
        return 3;
      case StagedVerificationCode.missingIndexes:
        return 4;
      case StagedVerificationCode.schemaStructureMismatch:
        return 5;
    }
  }

  static PreflightCheckOutcome _basicOutcome(StagedVerificationCode c) {
    switch (c) {
      case StagedVerificationCode.databaseMissing:
      case StagedVerificationCode.fileModified:
        return PreflightCheckOutcome.missingEvidence;
      case StagedVerificationCode.internalError:
        return PreflightCheckOutcome.inconclusive;
      default:
        return PreflightCheckOutcome.failed;
    }
  }

  /// The 8 staged-SQLite entries (access, integrity, version, tables,
  /// indexes, structure, relationships, fingerprint), in [_stagedSqliteIds]
  /// order. [record] supplies the expected staged fingerprint and schema
  /// version. The staged file is never modified.
  Future<List<PreflightCheckEntry>> verifyStaged(
      RestoreTransactionRecord record, StagedBackup session) async {
    try {
      // Fingerprint BEFORE any SQLite work (detects change during the run).
      final before = await _fingerprint(session.databasePath);
      final result = await basic.verify(session);

      if (!result.isBasicVerified) {
        final code = result.code!;
        final stop = _failingIndex(code);
        final out = <PreflightCheckEntry>[];
        for (var i = 0; i < _sqliteOrder.length; i++) {
          final id = _sqliteOrder[i];
          if (i < stop) {
            out.add(PreflightCheckEntry.passed(id));
          } else if (i == stop) {
            final skippedForFingerprint =
                code == StagedVerificationCode.fileModified;
            out.add(PreflightCheckEntry(id, _basicOutcome(code),
                code: skippedForFingerprint ? 'skipped' : code.name,
                diagnostic: skippedForFingerprint
                    ? 'Skipped: the staged file fingerprint differs'
                    : (result.message ?? code.name)));
          } else {
            out.add(_skipped(id, 'an earlier SQLite check did not pass'));
          }
        }
        out.add(_skipped(PreflightCheckId.relationships,
            'staged database verification did not pass'));
        out.add(code == StagedVerificationCode.fileModified
            ? PreflightCheckEntry(PreflightCheckId.stagedFingerprint,
                PreflightCheckOutcome.failed,
                code: code.name,
                diagnostic: result.message ?? code.name)
            : _skipped(PreflightCheckId.stagedFingerprint,
                'staged database verification did not pass'));
        return out;
      }

      final report = result.report!;
      final out = <PreflightCheckEntry>[];

      // A-D. basic checks passed.
      out.add(PreflightCheckEntry.passed(PreflightCheckId.sqliteAccess,
          diagnostic: 'Opened read-only'));
      out.add(PreflightCheckEntry.passed(PreflightCheckId.sqliteIntegrity,
          diagnostic: 'integrity_check returned ok'));
      // Schema version also has to equal the restore record's staged version.
      if (report.schemaVersion != record.stagedSchemaVersion) {
        out.add(PreflightCheckEntry(PreflightCheckId.schemaVersion,
            PreflightCheckOutcome.failed,
            code: 'schemaVersionRecordMismatch',
            diagnostic: 'Database version ${report.schemaVersion} differs '
                'from the restore record (${record.stagedSchemaVersion})'));
      } else {
        out.add(PreflightCheckEntry.passed(PreflightCheckId.schemaVersion,
            diagnostic: 'Schema version ${report.schemaVersion}'));
      }
      out.add(PreflightCheckEntry.passed(PreflightCheckId.requiredTables,
          diagnostic: '${report.tablesChecked} table(s) present'));
      out.add(PreflightCheckEntry.passed(PreflightCheckId.requiredIndexes,
          diagnostic: '${report.indexesChecked} index(es) present'));
      out.add(PreflightCheckEntry.passed(PreflightCheckId.schemaStructure,
          diagnostic: '${report.definitionsCompared} definition(s) match'));

      // E. relationships and foreign keys (separate read-only handle).
      out.add(await _relationshipEntry(session));

      // F. fingerprints.
      out.add(await _fingerprintEntry(record, report.databaseSha256, before,
          session.databasePath));
      return out;
    } catch (_) {
      return [
        const PreflightCheckEntry(
            PreflightCheckId.sqliteAccess, PreflightCheckOutcome.inconclusive,
            code: 'internalError',
            diagnostic: 'Unexpected SQLite verification error'),
        for (final id in _stagedSqliteIds.skip(1))
          _skipped(id, 'unexpected SQLite verification error'),
      ];
    }
  }

  Future<PreflightCheckEntry> _relationshipEntry(StagedBackup session) async {
    final r = await relationships.verify(session);
    if (r.isRelationshipVerified) {
      final rep = r.report!;
      if (rep.relationshipsApplicable && !rep.foreignKeys.supported) {
        return const PreflightCheckEntry(PreflightCheckId.relationships,
            PreflightCheckOutcome.inconclusive,
            code: 'foreignKeyCheckUnsupported',
            diagnostic: 'PRAGMA foreign_key_check could not be run');
      }
      return PreflightCheckEntry.passed(PreflightCheckId.relationships,
          diagnostic: rep.relationshipsApplicable
              ? '${rep.relationshipTypesChecked} relationship type(s), '
                  '0 foreign-key violation(s)'
              : 'No relationships in this schema version');
    }
    final first = r.failures.first;
    final failed = <StagedRelationshipCode>{
      StagedRelationshipCode.basicVerificationFailed,
      StagedRelationshipCode.missingRelationshipTables,
      StagedRelationshipCode.missingReferences,
      StagedRelationshipCode.orphanedRelationships,
      StagedRelationshipCode.foreignKeyCheckFailed,
      StagedRelationshipCode.recordsInaccessible,
      StagedRelationshipCode.recordIdsChanged,
      StagedRelationshipCode.countsChanged,
    }.contains(first.code);
    return PreflightCheckEntry(
        PreflightCheckId.relationships,
        failed
            ? PreflightCheckOutcome.failed
            : PreflightCheckOutcome.inconclusive,
        code: first.code.name,
        diagnostic: '${r.failures.length} relationship check(s) failed; '
            'first: ${first.message}');
  }

  Future<PreflightCheckEntry> _fingerprintEntry(
      RestoreTransactionRecord record,
      String sha,
      _FileFingerprint? before,
      String path) async {
    if (sha != record.stagedDatabaseSha256) {
      return const PreflightCheckEntry(PreflightCheckId.stagedFingerprint,
          PreflightCheckOutcome.failed,
          code: 'fingerprintRecordMismatch',
          diagnostic: 'The staged database fingerprint differs from the '
              'restore record');
    }
    final after = await _fingerprint(path);
    if (before == null || after == null) {
      return const PreflightCheckEntry(PreflightCheckId.stagedFingerprint,
          PreflightCheckOutcome.inconclusive,
          code: 'fingerprintUnreadable',
          diagnostic: 'The staged file could not be re-fingerprinted');
    }
    if (!before.sameAs(after) || after.sha != sha) {
      return const PreflightCheckEntry(PreflightCheckId.stagedFingerprint,
          PreflightCheckOutcome.failed,
          code: 'changedDuringVerification',
          diagnostic: 'The staged file changed while it was verified');
    }
    return PreflightCheckEntry.passed(PreflightCheckId.stagedFingerprint,
        diagnostic: 'Fingerprint equals staging metadata and restore record');
  }

  /// `snapshotFingerprint` and `liveEvidence` entries. [liveIdentification]
  /// is the B2-2A live check's file name (null when that check did not
  /// pass). Neither the live database nor the snapshot is modified.
  Future<List<PreflightCheckEntry>> verifySnapshotEvidence({
    required RestoreTransactionRecord record,
    required LiveDatabaseSnapshotEngine snapshots,
    required String? liveFileName,
  }) async {
    try {
      final snap = await snapshots.findSnapshot(record.transactionId);
      if (snap == null) {
        return [
          const PreflightCheckEntry(PreflightCheckId.snapshotFingerprint,
              PreflightCheckOutcome.missingEvidence,
              code: 'snapshotNotFound',
              diagnostic: 'The safety snapshot could not be found'),
          _skipped(PreflightCheckId.liveEvidence, 'no snapshot evidence'),
        ];
      }
      final v = await snapshots.verifySnapshot(snap);
      if (!v.isValid) {
        final c = v.code!;
        final outcome = c == LiveSnapshotCode.snapshotNotFound
            ? PreflightCheckOutcome.missingEvidence
            : c == LiveSnapshotCode.internalError
                ? PreflightCheckOutcome.inconclusive
                : PreflightCheckOutcome.failed;
        return [
          PreflightCheckEntry(PreflightCheckId.snapshotFingerprint, outcome,
              code: c.name, diagnostic: v.message ?? c.name),
          _skipped(PreflightCheckId.liveEvidence, 'snapshot did not verify'),
        ];
      }
      if (snap.sha256 != record.snapshotSha256 ||
          snap.sizeBytes != record.snapshotSizeBytes) {
        return [
          const PreflightCheckEntry(PreflightCheckId.snapshotFingerprint,
              PreflightCheckOutcome.failed,
              code: 'snapshotRecordFingerprintMismatch',
              diagnostic: 'The snapshot fingerprint or size differs from the '
                  'restore record'),
          _skipped(PreflightCheckId.liveEvidence, 'snapshot did not verify'),
        ];
      }
      final fp = PreflightCheckEntry.passed(PreflightCheckId.snapshotFingerprint,
          diagnostic: 'Snapshot fingerprint, size and integrity verified');
      if (liveFileName == null) {
        return [
          fp,
          _skipped(PreflightCheckId.liveEvidence,
              'the live database identification did not pass'),
        ];
      }
      if (liveFileName != record.activeDatabaseFileName ||
          snap.liveDatabaseFileName != record.activeDatabaseFileName ||
          snap.schemaVersion != record.activeDatabaseSchemaVersion ||
          snap.stagingSessionId != record.stagingSessionId) {
        return [
          fp,
          const PreflightCheckEntry(PreflightCheckId.liveEvidence,
              PreflightCheckOutcome.failed,
              code: 'liveEvidenceMismatch',
              diagnostic: 'The live database evidence differs from the '
                  'recorded safety snapshot evidence'),
        ];
      }
      return [
        fp,
        PreflightCheckEntry.passed(PreflightCheckId.liveEvidence,
            diagnostic: 'Live file name and schema version agree with the '
                'snapshot evidence'),
      ];
    } catch (_) {
      return const [
        PreflightCheckEntry(PreflightCheckId.snapshotFingerprint,
            PreflightCheckOutcome.inconclusive,
            code: 'internalError',
            diagnostic: 'Unexpected snapshot verification error'),
        PreflightCheckEntry(PreflightCheckId.liveEvidence,
            PreflightCheckOutcome.missingEvidence,
            code: 'skipped', diagnostic: 'Skipped: snapshot error'),
      ];
    }
  }
}

// ------------------------------------------------------------------ evaluator

const Set<PreflightCheckId> _snapshotIds = {
  PreflightCheckId.safetySnapshot,
  PreflightCheckId.snapshotFingerprint,
  PreflightCheckId.liveEvidence,
};

const Set<PreflightCheckId> _stagedIds = {
  PreflightCheckId.stagingFile,
  ..._stagedSqliteIds,
};

/// Pure, read-only decision logic. No I/O.
class PreflightReadinessEvaluator {
  const PreflightReadinessEvaluator._();

  /// Normalises [checks] to exactly one entry per [PreflightCheckId]: an
  /// absent required check is `missingEvidence`, a duplicated one
  /// `inconclusive`. Never throws.
  static List<PreflightCheckEntry> normalize(List<PreflightCheckEntry> checks) {
    return [
      for (final id in PreflightCheckId.values)
        _one(id, checks.where((c) => c.id == id).toList()),
    ];
  }

  static PreflightCheckEntry _one(
      PreflightCheckId id, List<PreflightCheckEntry> found) {
    if (found.isEmpty) {
      return PreflightCheckEntry(id, PreflightCheckOutcome.missingEvidence,
          code: 'checkNotRun',
          diagnostic: 'A required check produced no result');
    }
    if (found.length > 1) {
      return PreflightCheckEntry(id, PreflightCheckOutcome.inconclusive,
          code: 'duplicateCheck',
          diagnostic: 'A required check produced several results');
    }
    final c = found.first;
    // A non-passed entry always carries a code.
    if (!c.isPassed && c.code == null) {
      return PreflightCheckEntry(id, c.outcome,
          code: 'unspecified', diagnostic: c.diagnostic);
    }
    return c;
  }

  /// Verdict of normalised [checks]: notReady > verificationFailed >
  /// missingEvidence (inconclusive counts as missing) > ready.
  static PreflightVerdict verdictOf(List<PreflightCheckEntry> checks) {
    if (checks.any((c) => c.outcome == PreflightCheckOutcome.notPermitted)) {
      return PreflightVerdict.notReady;
    }
    if (checks.any((c) => c.outcome == PreflightCheckOutcome.failed)) {
      return PreflightVerdict.verificationFailed;
    }
    if (checks.any((c) => !c.isPassed)) return PreflightVerdict.missingEvidence;
    return PreflightVerdict.ready;
  }

  static ActivationVerificationStatus _statusOf(
      List<PreflightCheckEntry> checks, Set<PreflightCheckId> ids) {
    final mine = checks.where((c) => ids.contains(c.id)).toList();
    if (mine.any((c) => c.outcome == PreflightCheckOutcome.failed)) {
      return ActivationVerificationStatus.failed;
    }
    if (mine.every((c) => c.isPassed)) return ActivationVerificationStatus.verified;
    return ActivationVerificationStatus.notVerified;
  }

  static ActivationRejectionReason _reasonFor(
      PreflightVerdict verdict, List<PreflightCheckEntry> checks) {
    if (verdict == PreflightVerdict.notReady) {
      return ActivationRejectionReason.transactionInvalid;
    }
    final failedPhase = verdict == PreflightVerdict.verificationFailed;
    final c = checks.firstWhere((c) => failedPhase
        ? c.outcome == PreflightCheckOutcome.failed
        : !c.isPassed);
    if (c.id == PreflightCheckId.transactionJournal) {
      return ActivationRejectionReason.transactionInvalid;
    }
    if (c.id == PreflightCheckId.liveDatabase) {
      return ActivationRejectionReason.activeDatabaseUnavailable;
    }
    if (_snapshotIds.contains(c.id)) {
      return failedPhase
          ? ActivationRejectionReason.snapshotVerificationFailed
          : ActivationRejectionReason.snapshotNotVerified;
    }
    if (failedPhase) {
      return c.id == PreflightCheckId.stagedFingerprint
          ? ActivationRejectionReason.fingerprintMismatch
          : ActivationRejectionReason.stagedVerificationFailed;
    }
    return c.id == PreflightCheckId.stagingFile &&
            c.outcome == PreflightCheckOutcome.missingEvidence
        ? ActivationRejectionReason.stagedDatabaseUnavailable
        : ActivationRejectionReason.stagedNotVerified;
  }

  /// Builds the final decision. [record] is the restore record read by the
  /// B2-2A transaction check (null when there is none). Never throws and
  /// never reports `ready` unless every required check passed AND the B2-1
  /// model is valid and matches [record].
  static PreflightReadinessDecision evaluate({
    required String transactionId,
    required RestoreTransactionRecord? record,
    required List<PreflightCheckEntry> checks,
  }) {
    final all = normalize(checks);
    var verdict = verdictOf(all);
    final notes = <String>[];

    if (record == null) {
      if (verdict == PreflightVerdict.ready) {
        verdict = PreflightVerdict.missingEvidence;
        notes.add('recordUnavailable');
      }
      return PreflightReadinessDecision(
          transactionId: transactionId,
          verdict: verdict,
          checks: all,
          readiness: null,
          diagnostics: [...notes, 'No restore record: no readiness model']);
    }

    final isReady = verdict == PreflightVerdict.ready;
    final result = ActivationReadiness.create(
      transactionId: record.transactionId,
      stagingSessionId: record.stagingSessionId,
      activeDatabaseFileName: record.activeDatabaseFileName,
      snapshotSha256: record.snapshotSha256,
      activeSchemaVersion: record.activeDatabaseSchemaVersion,
      stagedSchemaVersion: record.stagedSchemaVersion,
      stagedDatabaseSha256: record.stagedDatabaseSha256,
      snapshotVerification: _statusOf(all, _snapshotIds),
      stagedVerification: _statusOf(all, _stagedIds),
      status: isReady
          ? ActivationReadinessStatus.ready
          : ActivationReadinessStatus.rejected,
      rejectionReason: isReady ? null : _reasonFor(verdict, all),
    );

    var readiness = result.readiness;
    if (readiness == null) {
      notes.add('readinessModelRejected:${result.problem!.name}');
    } else if (!readiness.matchesRestoreRecord(record) ||
        record.transactionId != transactionId) {
      notes.add('readinessModelDoesNotMatchRecord');
      readiness = null;
    }
    if (isReady && readiness == null) {
      // The model refused (e.g. unsupported schema) or disagrees with the
      // record: never READY.
      verdict = PreflightVerdict.verificationFailed;
    }
    return PreflightReadinessDecision(
        transactionId: transactionId,
        verdict: verdict,
        checks: all,
        readiness: readiness,
        diagnostics: notes);
  }
}

// ------------------------------------------------------------------- workflow

/// The complete, read-only, repeatable fresh preflight (Part 3C3-B2-2B):
///   1 transaction + journal   2 staging + snapshot   3 live evidence
///   4 staged SQLite access + integrity   5 schema, tables, indexes,
///   relationships   6 fingerprints   7 final Activation Readiness result.
class FreshPreflight {
  FreshPreflight({
    required this.foundation,
    required this.snapshots,
    PreflightSqliteVerifier? sqlite,
  }) : sqlite = sqlite ?? PreflightSqliteVerifier();

  /// B2-2A. Run unchanged.
  final PreflightFoundation foundation;

  /// A1 engine (same one the foundation uses). Only read.
  final LiveDatabaseSnapshotEngine snapshots;
  final PreflightSqliteVerifier sqlite;

  /// Runs every check for [transactionId]. Nothing is modified and nothing
  /// is activated; calling it again is safe.
  Future<PreflightReadinessDecision> run(String transactionId) async {
    try {
      // Steps 1-3 (B2-2A): transaction + journal, staging, snapshot, live.
      final report = await foundation.run(transactionId);
      final record = report.transaction.record;
      final txOk = report.transaction.isPassed && record != null;
      final checks = foundationEntries(report);

      // Step 3: live evidence against the recorded snapshot evidence.
      if (txOk && report.snapshot.isPassed) {
        checks.addAll(await sqlite.verifySnapshotEvidence(
          record: record,
          snapshots: snapshots,
          liveFileName: report.liveDatabase.isPassed
              ? report.liveDatabase.identification?.fileName
              : null,
        ));
      } else {
        checks.add(_skipped(PreflightCheckId.snapshotFingerprint,
            'transaction or snapshot check did not pass'));
        checks.add(_skipped(PreflightCheckId.liveEvidence,
            'transaction or snapshot check did not pass'));
      }

      // Steps 4-6: staged SQLite, schema, relationships, fingerprints.
      final stagedPath = report.staging.stagedDatabasePath;
      if (txOk && report.staging.isPassed && stagedPath != null) {
        final session = await _loadSession(stagedPath);
        if (session == null) {
          checks.add(const PreflightCheckEntry(PreflightCheckId.sqliteAccess,
              PreflightCheckOutcome.inconclusive,
              code: 'stagingSessionUnavailable',
              diagnostic: 'The staging session could not be re-read'));
          checks.addAll(skippedStagedSqliteChecks('no staging session')
              .skip(1));
        } else if (session.sessionId != record.stagingSessionId ||
            session.databasePath != stagedPath) {
          checks.add(const PreflightCheckEntry(PreflightCheckId.sqliteAccess,
              PreflightCheckOutcome.failed,
              code: 'stagingSessionMismatch',
              diagnostic: 'The staging session differs from the restore '
                  'record'));
          checks.addAll(skippedStagedSqliteChecks('staging session mismatch')
              .skip(1));
        } else {
          checks.addAll(await sqlite.verifyStaged(record, session));
        }
      } else {
        checks.addAll(skippedStagedSqliteChecks(
            'transaction or staging check did not pass'));
      }

      // Step 7: final readiness.
      return PreflightReadinessEvaluator.evaluate(
          transactionId: transactionId, record: record, checks: checks);
    } catch (_) {
      return PreflightReadinessEvaluator.evaluate(
        transactionId: transactionId,
        record: null,
        checks: const [
          PreflightCheckEntry(PreflightCheckId.transactionJournal,
              PreflightCheckOutcome.inconclusive,
              code: 'internalError',
              diagnostic: 'Unexpected preflight error'),
        ],
      );
    }
  }

  /// Re-reads `staging-session.json` (read-only, size-capped, no links).
  Future<StagedBackup?> _loadSession(String stagedDatabasePath) async {
    try {
      final dir = File(stagedDatabasePath).parent.path;
      final meta = '$dir${Platform.pathSeparator}$kStagingSessionFileName';
      if (await FileSystemEntity.type(meta, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      if (await File(meta).length() > kMaxPreflightMetadataBytes) return null;
      return StagedBackup.fromJson(
          jsonDecode(await File(meta).readAsString()), dir);
    } catch (_) {
      return null;
    }
  }
}
