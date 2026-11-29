import 'dart:convert';

import 'backup_live_snapshot.dart'
    show isValidRestoreIdentifier, kLiveSnapshotFileName;
import 'backup_restore_transaction.dart' show RestoreTransactionRecord;
import 'backup_staging.dart' show kStagedDatabaseFileName;
import 'backup_validator.dart' show isSupportedSchemaVersion;

// Part 3C3-B2-1 — Activation READINESS model, validation and serialization.
//
// SCOPE: a pure, immutable, in-memory description of whether ONE prepared
// restore transaction (Part 3C3-A2) may, in a later part, be activated. It
// is DATA ONLY. It reads no file, opens no database, runs no preflight,
// verifies nothing by itself, activates / replaces / switches / rolls back
// nothing, and has no `dart:io` dependency. A later part (B2-2) will produce
// instances from a fresh preflight; here an instance only RECORDS the
// outcome that its caller supplies and refuses to be self-contradictory.
//
// REUSED, NOT DUPLICATED
//   * identifiers      — `isValidRestoreIdentifier` (A1)
//   * snapshot name    — `kLiveSnapshotFileName` (A1)
//   * staged DB name   — `kStagedDatabaseFileName` (3C2-B1)
//   * schema versions  — `isSupportedSchemaVersion` (3C2-A)
//   * restore record   — `RestoreTransactionRecord` (A2); only READ by
//     [ActivationReadiness.matchesRestoreRecord], and
//     `restore-transaction.json` (format version 1) is NOT changed.
//
// A NEW verification enum exists on purpose: `RestoreVerificationStatus`
// (A2) only has `notVerified` / `verified` and cannot say "verification was
// run and FAILED". Extending it would alter the restore-record format, which
// this part must not do.
//
// REFERENCES are file NAMES and digests, never paths. The model holds
// identifiers, names, integers, statuses and two SHA-256 digests; it never
// holds database contents or user records. Nothing is logged.
//
// ERRORS: nothing throws. Validation returns a stable
// [ActivationReadinessProblem] (no content); parsing returns an
// [ActivationReadinessResult].
//
// SERIALIZATION: exactly 14 keys (see `_keys`), `readinessFormatVersion` 1,
// <= 16 KiB. Not written to disk by this file; there is no store yet.

/// Format version of the serialized readiness model.
const int kActivationReadinessFormatVersion = 1;

/// Serialized text larger than this is refused without being parsed.
const int kMaxActivationReadinessBytes = 16 * 1024;

final RegExp _kReadinessSha256 = RegExp(r'^[0-9a-f]{64}$');

/// Result of a verification that a LATER part performs. This model does not
/// perform it.
enum ActivationVerificationStatus {
  /// Not verified (missing or not run). Never compatible with `ready`.
  notVerified,

  /// Verified successfully.
  verified,

  /// Verification was run and failed. Never compatible with `ready`.
  failed,
}

/// Readiness outcome.
enum ActivationReadinessStatus {
  /// Every required check passed. Requires no rejection reason.
  ready,

  /// Not ready. Requires a rejection reason.
  rejected,
}

/// Why a model is `rejected`. Stable, content-free.
enum ActivationRejectionReason {
  /// The restore transaction record is missing, malformed or inconsistent.
  transactionInvalid,

  /// The live database reference is missing or unusable.
  activeDatabaseUnavailable,

  /// The staged database reference is missing or unusable.
  stagedDatabaseUnavailable,

  /// Requires `snapshotVerification == notVerified`.
  snapshotNotVerified,

  /// Requires `snapshotVerification == failed`.
  snapshotVerificationFailed,

  /// Requires `stagedVerification == notVerified`.
  stagedNotVerified,

  /// Requires `stagedVerification == failed`.
  stagedVerificationFailed,

  /// Requires at least one schema version that is not supported.
  unsupportedSchemaVersion,

  /// The staged database fingerprint differs from the expected one.
  fingerprintMismatch,
}

/// Why a model or a parse was refused. Stable; never carries content.
enum ActivationReadinessProblem {
  /// Not a JSON object, wrong/missing/extra keys, wrong value types,
  /// oversized or undecodable text.
  malformed,

  /// `readinessFormatVersion` is an integer other than the supported one.
  unsupportedVersion,
  invalidTransactionId,
  invalidSessionId,

  /// A file-name reference is not a plain file name, is not the fixed name
  /// of its kind, or two references collide.
  invalidReference,

  /// A schema version is not a positive integer.
  invalidSchemaVersion,

  /// A SHA-256 digest is not 64 lower-case hex characters.
  invalidFingerprint,

  /// A status or reason name that is not a known value.
  invalidStatus,

  /// A rejection reason disagrees with the verification results.
  inconsistentVerification,

  /// `ready` with a missing/failed verification, an unsupported schema
  /// version, or a rejection reason.
  invalidReadiness,

  /// `rejected` without a reason.
  invalidRejection,

  /// The model does not describe the given restore transaction record.
  restoreRecordMismatch,
}

/// Outcome of building or parsing a model. Never throws. `readiness` is
/// non-null exactly when `problem` is null.
class ActivationReadinessResult {
  const ActivationReadinessResult.ok(ActivationReadiness this.readiness)
      : problem = null;
  const ActivationReadinessResult.failed(
      ActivationReadinessProblem this.problem)
      : readiness = null;

  final ActivationReadiness? readiness;
  final ActivationReadinessProblem? problem;
  bool get isOk => problem == null;
}

/// Strict status-name parsers: null for a non-string or unknown name (names
/// are case-sensitive; no trimming, no aliases).
ActivationVerificationStatus? parseActivationVerificationStatus(Object? name) {
  if (name is! String) return null;
  for (final s in ActivationVerificationStatus.values) {
    if (s.name == name) return s;
  }
  return null;
}

ActivationReadinessStatus? parseActivationReadinessStatus(Object? name) {
  if (name is! String) return null;
  for (final s in ActivationReadinessStatus.values) {
    if (s.name == name) return s;
  }
  return null;
}

ActivationRejectionReason? parseActivationRejectionReason(Object? name) {
  if (name is! String) return null;
  for (final s in ActivationRejectionReason.values) {
    if (s.name == name) return s;
  }
  return null;
}

/// Readiness of ONE prepared restore transaction. Immutable.
class ActivationReadiness {
  const ActivationReadiness({
    required this.transactionId,
    required this.stagingSessionId,
    required this.activeDatabaseFileName,
    required this.stagedDatabaseFileName,
    required this.snapshotFileName,
    required this.snapshotSha256,
    required this.activeSchemaVersion,
    required this.stagedSchemaVersion,
    required this.stagedDatabaseSha256,
    required this.snapshotVerification,
    required this.stagedVerification,
    required this.status,
    required this.rejectionReason,
  });

  /// Always [kActivationReadinessFormatVersion] for a model built here.
  int get readinessFormatVersion => kActivationReadinessFormatVersion;

  /// Same identifiers as the restore transaction and staging session.
  final String transactionId;
  final String stagingSessionId;

  /// Active (live) database reference: file name only, never a path.
  final String activeDatabaseFileName;

  /// Staged database reference: always [kStagedDatabaseFileName].
  final String stagedDatabaseFileName;

  /// Safety snapshot reference: always [kLiveSnapshotFileName], located by
  /// `transactionId`, plus the digest it must still have.
  final String snapshotFileName;
  final String snapshotSha256;

  final int activeSchemaVersion;
  final int stagedSchemaVersion;

  /// Fingerprint (lower-case hex SHA-256) of the staged database.
  final String stagedDatabaseSha256;

  final ActivationVerificationStatus snapshotVerification;
  final ActivationVerificationStatus stagedVerification;

  final ActivationReadinessStatus status;

  /// Null exactly when [status] is `ready`.
  final ActivationRejectionReason? rejectionReason;

  bool get isReady => status == ActivationReadinessStatus.ready && isValid;

  /// Builds a validated model. Never throws.
  static ActivationReadinessResult create({
    required String transactionId,
    required String stagingSessionId,
    required String activeDatabaseFileName,
    required String snapshotSha256,
    required int activeSchemaVersion,
    required int stagedSchemaVersion,
    required String stagedDatabaseSha256,
    required ActivationVerificationStatus snapshotVerification,
    required ActivationVerificationStatus stagedVerification,
    required ActivationReadinessStatus status,
    ActivationRejectionReason? rejectionReason,
  }) {
    final r = ActivationReadiness(
      transactionId: transactionId,
      stagingSessionId: stagingSessionId,
      activeDatabaseFileName: activeDatabaseFileName,
      stagedDatabaseFileName: kStagedDatabaseFileName,
      snapshotFileName: kLiveSnapshotFileName,
      snapshotSha256: snapshotSha256,
      activeSchemaVersion: activeSchemaVersion,
      stagedSchemaVersion: stagedSchemaVersion,
      stagedDatabaseSha256: stagedDatabaseSha256,
      snapshotVerification: snapshotVerification,
      stagedVerification: stagedVerification,
      status: status,
      rejectionReason: rejectionReason,
    );
    final p = r.problem;
    return p == null
        ? ActivationReadinessResult.ok(r)
        : ActivationReadinessResult.failed(p);
  }

  /// True when this model describes [record]: same transaction, session,
  /// active file name and schema version, snapshot digest, staged digest and
  /// staged schema version. The record is only read.
  bool matchesRestoreRecord(RestoreTransactionRecord record) =>
      record.problem == null &&
      record.transactionId == transactionId &&
      record.stagingSessionId == stagingSessionId &&
      record.activeDatabaseFileName == activeDatabaseFileName &&
      record.activeDatabaseSchemaVersion == activeSchemaVersion &&
      record.snapshotFileName == snapshotFileName &&
      record.snapshotSha256 == snapshotSha256 &&
      record.stagedDatabaseSha256 == stagedDatabaseSha256 &&
      record.stagedSchemaVersion == stagedSchemaVersion;

  /// Null when the model is fully valid; otherwise the first problem found.
  /// Order: identifiers, references, schema-version representation,
  /// fingerprints, then status combinations (rejection reason against the
  /// verification results, then readiness requirements).
  ActivationReadinessProblem? get problem {
    if (!isValidRestoreIdentifier(transactionId)) {
      return ActivationReadinessProblem.invalidTransactionId;
    }
    if (!isValidRestoreIdentifier(stagingSessionId)) {
      return ActivationReadinessProblem.invalidSessionId;
    }
    if (!_isPlainFileName(activeDatabaseFileName) ||
        stagedDatabaseFileName != kStagedDatabaseFileName ||
        snapshotFileName != kLiveSnapshotFileName ||
        activeDatabaseFileName == stagedDatabaseFileName ||
        activeDatabaseFileName == snapshotFileName) {
      return ActivationReadinessProblem.invalidReference;
    }
    if (activeSchemaVersion < 1 || stagedSchemaVersion < 1) {
      return ActivationReadinessProblem.invalidSchemaVersion;
    }
    if (!_kReadinessSha256.hasMatch(snapshotSha256) ||
        !_kReadinessSha256.hasMatch(stagedDatabaseSha256)) {
      return ActivationReadinessProblem.invalidFingerprint;
    }

    final reason = rejectionReason;
    final schemasSupported = isSupportedSchemaVersion(activeSchemaVersion) &&
        isSupportedSchemaVersion(stagedSchemaVersion);
    final allVerified =
        snapshotVerification == ActivationVerificationStatus.verified &&
            stagedVerification == ActivationVerificationStatus.verified;

    if (status == ActivationReadinessStatus.ready) {
      if (reason != null) return ActivationReadinessProblem.invalidReadiness;
      if (!allVerified || !schemasSupported) {
        return ActivationReadinessProblem.invalidReadiness;
      }
      return null;
    }

    // rejected
    if (reason == null) return ActivationReadinessProblem.invalidRejection;
    final consistent = switch (reason) {
      ActivationRejectionReason.snapshotNotVerified =>
        snapshotVerification == ActivationVerificationStatus.notVerified,
      ActivationRejectionReason.snapshotVerificationFailed =>
        snapshotVerification == ActivationVerificationStatus.failed,
      ActivationRejectionReason.stagedNotVerified =>
        stagedVerification == ActivationVerificationStatus.notVerified,
      ActivationRejectionReason.stagedVerificationFailed =>
        stagedVerification == ActivationVerificationStatus.failed,
      ActivationRejectionReason.unsupportedSchemaVersion => !schemasSupported,
      _ => true,
    };
    if (!consistent) return ActivationReadinessProblem.inconsistentVerification;
    return null;
  }

  bool get isValid => problem == null;

  static const Set<String> _keys = {
    'readinessFormatVersion',
    'transactionId',
    'stagingSessionId',
    'activeDatabaseFileName',
    'stagedDatabaseFileName',
    'snapshotFileName',
    'snapshotSha256',
    'activeSchemaVersion',
    'stagedSchemaVersion',
    'stagedDatabaseSha256',
    'snapshotVerification',
    'stagedVerification',
    'readinessStatus',
    'rejectionReason',
  };

  Map<String, Object?> toJson() => {
        'readinessFormatVersion': kActivationReadinessFormatVersion,
        'transactionId': transactionId,
        'stagingSessionId': stagingSessionId,
        'activeDatabaseFileName': activeDatabaseFileName,
        'stagedDatabaseFileName': stagedDatabaseFileName,
        'snapshotFileName': snapshotFileName,
        'snapshotSha256': snapshotSha256,
        'activeSchemaVersion': activeSchemaVersion,
        'stagedSchemaVersion': stagedSchemaVersion,
        'stagedDatabaseSha256': stagedDatabaseSha256,
        'snapshotVerification': snapshotVerification.name,
        'stagedVerification': stagedVerification.name,
        'readinessStatus': status.name,
        'rejectionReason': rejectionReason?.name,
      };

  /// Compact JSON text of [toJson]. Not written anywhere by this model.
  String toJsonString() => jsonEncode(toJson());

  /// Strict parse of an already decoded JSON value: an integer
  /// `readinessFormatVersion` is read first (a different integer is
  /// `unsupportedVersion`, never accepted), then exactly the known keys,
  /// exact types, known status names, then the full [problem] validation.
  /// A missing key, a wrong type or an unknown status never yields a model.
  static ActivationReadinessResult fromJson(Object? json) {
    const bad =
        ActivationReadinessResult.failed(ActivationReadinessProblem.malformed);
    try {
      if (json is! Map<String, dynamic>) return bad;
      final version = json['readinessFormatVersion'];
      if (version is! int) return bad;
      if (version != kActivationReadinessFormatVersion) {
        return const ActivationReadinessResult.failed(
            ActivationReadinessProblem.unsupportedVersion);
      }
      if (json.length != _keys.length || !json.keys.every(_keys.contains)) {
        return bad;
      }
      for (final k in const [
        'transactionId',
        'stagingSessionId',
        'activeDatabaseFileName',
        'stagedDatabaseFileName',
        'snapshotFileName',
        'snapshotSha256',
        'stagedDatabaseSha256',
        'snapshotVerification',
        'stagedVerification',
        'readinessStatus',
      ]) {
        if (json[k] is! String) return bad;
      }
      final activeVersion = json['activeSchemaVersion'];
      final stagedVersion = json['stagedSchemaVersion'];
      if (activeVersion is! int || stagedVersion is! int) return bad;
      final rawReason = json['rejectionReason'];
      if (rawReason != null && rawReason is! String) return bad;

      final snapshotVerification =
          parseActivationVerificationStatus(json['snapshotVerification']);
      final stagedVerification =
          parseActivationVerificationStatus(json['stagedVerification']);
      final status = parseActivationReadinessStatus(json['readinessStatus']);
      final reason = rawReason == null
          ? null
          : parseActivationRejectionReason(rawReason);
      if (snapshotVerification == null ||
          stagedVerification == null ||
          status == null ||
          (rawReason != null && reason == null)) {
        return const ActivationReadinessResult.failed(
            ActivationReadinessProblem.invalidStatus);
      }
      final readiness = ActivationReadiness(
        transactionId: json['transactionId'] as String,
        stagingSessionId: json['stagingSessionId'] as String,
        activeDatabaseFileName: json['activeDatabaseFileName'] as String,
        stagedDatabaseFileName: json['stagedDatabaseFileName'] as String,
        snapshotFileName: json['snapshotFileName'] as String,
        snapshotSha256: json['snapshotSha256'] as String,
        activeSchemaVersion: activeVersion,
        stagedSchemaVersion: stagedVersion,
        stagedDatabaseSha256: json['stagedDatabaseSha256'] as String,
        snapshotVerification: snapshotVerification,
        stagedVerification: stagedVerification,
        status: status,
        rejectionReason: reason,
      );
      final p = readiness.problem;
      return p == null
          ? ActivationReadinessResult.ok(readiness)
          : ActivationReadinessResult.failed(p);
    } catch (_) {
      return bad;
    }
  }

  /// Parses JSON text (<= [kMaxActivationReadinessBytes] bytes) then
  /// [fromJson]. Undecodable or oversized text is `malformed`. Reads no file.
  static ActivationReadinessResult fromJsonString(String text) {
    const bad =
        ActivationReadinessResult.failed(ActivationReadinessProblem.malformed);
    try {
      if (utf8.encode(text).length > kMaxActivationReadinessBytes) return bad;
      return fromJson(jsonDecode(text));
    } catch (_) {
      return bad;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ActivationReadiness &&
      other.transactionId == transactionId &&
      other.stagingSessionId == stagingSessionId &&
      other.activeDatabaseFileName == activeDatabaseFileName &&
      other.stagedDatabaseFileName == stagedDatabaseFileName &&
      other.snapshotFileName == snapshotFileName &&
      other.snapshotSha256 == snapshotSha256 &&
      other.activeSchemaVersion == activeSchemaVersion &&
      other.stagedSchemaVersion == stagedSchemaVersion &&
      other.stagedDatabaseSha256 == stagedDatabaseSha256 &&
      other.snapshotVerification == snapshotVerification &&
      other.stagedVerification == stagedVerification &&
      other.status == status &&
      other.rejectionReason == rejectionReason;

  @override
  int get hashCode => Object.hash(
        transactionId,
        stagingSessionId,
        activeDatabaseFileName,
        stagedDatabaseFileName,
        snapshotFileName,
        snapshotSha256,
        activeSchemaVersion,
        stagedSchemaVersion,
        stagedDatabaseSha256,
        snapshotVerification,
        stagedVerification,
        status,
        rejectionReason,
      );

  // Same rule as RestoreTransactionRecord's private file-name check (which
  // cannot be imported); kept identical so references stay interchangeable.
  static bool _isPlainFileName(String s) =>
      s.isNotEmpty &&
      s.length <= 255 &&
      s != '.' &&
      s != '..' &&
      !s.contains('/') &&
      !s.contains('\\') &&
      !s.contains('\u0000');
}
