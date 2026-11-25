import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'backup_activation_journal.dart'
    show
        ActivationJournalProblem,
        ActivationJournalState,
        parseActivationJournalTimestamp;
import 'backup_activation_journal_store.dart'
    show ActivationJournalStore, ActivationJournalStoreCode;
import 'backup_crash_recovery.dart'
    show
        CrashRecovery,
        CrashRecoveryContextProvider,
        CrashRecoveryEntry,
        CrashRecoveryStatus;
import 'backup_migration_activation.dart'
    show MigrationActivationExecutor, MigrationActivationResult;
import 'backup_migration_import.dart' show ImportedMigrationPackage;
import 'backup_migration_activation_verification.dart'
    show ActivationVerificationStatus, MigrationActivationVerifier;
import 'backup_restore_transaction.dart' show RestoreTransactionStore;

// Migration COMPLETION STATE recording.
//
// SCOPE: after a migration database was activated (B44) AND verified (B45),
// record that the migration is COMPLETED, once, in
// `<transactions root>/txn-<id>/migration-completion.json`.
//
// A migration is recorded as completed only when, at the moment of recording,
//   1 [MigrationActivationVerifier.verify] (B45, re-run here, read-only)
//     returns `verified` (Live is the migrated database, integrity and data
//     checks pass, recovery files are preserved), AND
//   2 the EXISTING activation journal reads strictly and is `activated`.
// `failed`, `unverifiable` (uncertain), `rolledBack`, `recoveryRequired` or
// anything unreadable is NEVER recorded as completed: nothing is written.
//
// RECORDED (identifiers, timestamp, version only; no paths, no content)
//   transactionId, stagingSessionId  - same ids as the journal / plan.
//   sourceDeviceId                   - optional, caller supplied (e.g. the
//                                      imported package `brainId`); omitted
//                                      when not available.
//   completedAt                      - ISO-8601 UTC, same strict format the
//                                      journal timestamps use.
//   databaseVersion                  - `user_version` of the verified Live
//                                      database, when available.
//
// REUSED, NOT DUPLICATED: [MigrationActivationVerifier] (verification),
// [ActivationJournalStore] (journal read), [RestoreTransactionStore] (the
// transaction directory), the journal's timestamp parser and state enum.
//
// NOTHING ELSE IS TOUCHED: the activation journal (no transition is written),
// the restore record, the stored activation plan, the retired original
// database, the safety snapshot, pending/staged files and every recovery file
// stay exactly as they are. Nothing is deleted or renamed. The completion
// file is written atomically (exclusive temp file -> flush -> exclusive
// placeholder -> rename) and never overwritten.

const String kMigrationCompletionFileName = 'migration-completion.json';
const String kMigrationCompletionTempSuffix = '.tmp';
const int kMigrationCompletionFormatVersion = 1;
const int kMaxMigrationCompletionBytes = 4 * 1024;

final RegExp _kSourceDeviceId = RegExp(r'^[A-Za-z0-9._:\-]{1,128}$');

enum MigrationCompletionStatus {
  /// Recorded now.
  recorded,

  /// A valid completion record already existed; left unchanged.
  alreadyRecorded,

  /// Not recorded: activation is failed, uncertain or not verified. Nothing
  /// was written.
  notRecorded,

  /// Verified, but the record could not be written. Nothing was left behind.
  failed,
}

enum MigrationCompletionCode {
  none,
  invalidTransactionId,
  invalidSourceDeviceId,

  /// Verification returned `failed` (contradicts a successful activation).
  verificationFailed,

  /// Verification returned `unverifiable` (uncertain).
  activationUncertain,
  journalNotActivated,
  recordUnreadable,
  storeFailed,
  internalError,
}

/// The stored completion record.
class MigrationCompletionRecord {
  const MigrationCompletionRecord({
    required this.transactionId,
    required this.stagingSessionId,
    required this.completedAt,
    this.sourceDeviceId,
    this.databaseVersion,
  });

  final String transactionId;
  final String stagingSessionId;
  final String? sourceDeviceId;

  /// ISO-8601 UTC.
  final String completedAt;
  final int? databaseVersion;

  Map<String, Object?> toJson() => {
        'completionFormatVersion': kMigrationCompletionFormatVersion,
        'transactionId': transactionId,
        'stagingSessionId': stagingSessionId,
        if (sourceDeviceId != null) 'sourceDeviceId': sourceDeviceId,
        'completedAt': completedAt,
        if (databaseVersion != null) 'databaseVersion': databaseVersion,
        'completed': true,
      };

  /// Strict decode; null for anything not exactly this record.
  static MigrationCompletionRecord? fromJson(Object? raw, String transactionId) {
    if (raw is! Map<String, dynamic>) return null;
    const allowed = {
      'completionFormatVersion',
      'transactionId',
      'stagingSessionId',
      'sourceDeviceId',
      'completedAt',
      'databaseVersion',
      'completed',
    };
    if (!raw.keys.every(allowed.contains) ||
        raw['completionFormatVersion'] != kMigrationCompletionFormatVersion ||
        raw['completed'] != true ||
        raw['transactionId'] != transactionId) {
      return null;
    }
    final session = raw['stagingSessionId'];
    final at = raw['completedAt'];
    final device = raw['sourceDeviceId'];
    final version = raw['databaseVersion'];
    if (session is! String ||
        session.isEmpty ||
        at is! String ||
        parseActivationJournalTimestamp(at) == null ||
        (raw.containsKey('sourceDeviceId') &&
            (device is! String || !_kSourceDeviceId.hasMatch(device))) ||
        (raw.containsKey('databaseVersion') && (version is! int || version < 0))) {
      return null;
    }
    return MigrationCompletionRecord(
      transactionId: transactionId,
      stagingSessionId: session,
      completedAt: at,
      sourceDeviceId: device as String?,
      databaseVersion: version as int?,
    );
  }
}

class MigrationCompletionResult {
  const MigrationCompletionResult._(this.status, this.code, {this.record});

  final MigrationCompletionStatus status;
  final MigrationCompletionCode code;

  /// Set for `recorded` and `alreadyRecorded`.
  final MigrationCompletionRecord? record;

  bool get isCompleted =>
      status == MigrationCompletionStatus.recorded ||
      status == MigrationCompletionStatus.alreadyRecorded;

  /// Recovery / rollback records are never modified or deleted.
  bool get modifiedRecoveryRecords => false;
  bool get deletedAnything => false;
}

class MigrationCompletionRecorder {
  MigrationCompletionRecorder({
    required this.verifier,
    required this.journals,
    required this.transactions,
    DateTime Function()? clock,
    this.writeTemp,
  }) : _clock = clock ?? DateTime.now;

  /// B45 verifier, used unchanged (read-only).
  final MigrationActivationVerifier verifier;

  /// Existing journal store: only `read` is used.
  final ActivationJournalStore journals;
  final RestoreTransactionStore transactions;
  final DateTime Function() _clock;

  /// Test seam for disk faults. Default: `writeAsString(flush: true)`.
  final Future<void> Function(File file, String text)? writeTemp;

  String get _sep => Platform.pathSeparator;

  /// `<root>/txn-<id>/migration-completion.json`; null for an invalid id.
  String? recordPathFor(String transactionId) {
    final d = transactions.directoryFor(transactionId);
    return d == null ? null : '$d$_sep$kMigrationCompletionFileName';
  }

  /// Strict read of a stored completion record; null when missing or invalid.
  Future<MigrationCompletionRecord?> read(String transactionId) =>
      readMigrationCompletionRecord(transactions, transactionId);

  /// Records [transactionId] as completed, only if it is verified now.
  /// [sourceDeviceId] is optional (omitted from the record when null).
  Future<MigrationCompletionResult> record(String transactionId,
      {String? sourceDeviceId}) async {
    try {
      final path = recordPathFor(transactionId);
      if (path == null) return _no(MigrationCompletionCode.invalidTransactionId);
      if (sourceDeviceId != null && !_kSourceDeviceId.hasMatch(sourceDeviceId)) {
        return _no(MigrationCompletionCode.invalidSourceDeviceId);
      }

      // Existing record: keep it (never overwritten).
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type != FileSystemEntityType.notFound) {
        final existing = await read(transactionId);
        if (existing == null) {
          return _no(MigrationCompletionCode.recordUnreadable);
        }
        return MigrationCompletionResult._(
            MigrationCompletionStatus.alreadyRecorded,
            MigrationCompletionCode.none,
            record: existing);
      }

      // 1. Verified activation, re-checked now. Uncertain is not success.
      final v = await verifier.verify(transactionId);
      switch (v.status) {
        case ActivationVerificationStatus.verified:
          break;
        case ActivationVerificationStatus.failed:
          return _no(MigrationCompletionCode.verificationFailed);
        case ActivationVerificationStatus.unverifiable:
          return _no(MigrationCompletionCode.activationUncertain);
      }
      if (!v.journalActivated) {
        return _no(MigrationCompletionCode.journalNotActivated);
      }

      // 2. The existing journal itself must say `activated`.
      final j = await journals.read(transactionId);
      final journal = j.journal;
      if (!j.isOk ||
          journal == null ||
          journal.state != ActivationJournalState.activated ||
          journal.transactionId != transactionId) {
        return _no(MigrationCompletionCode.journalNotActivated);
      }

      // 3. Record (atomic, never overwriting).
      final rec = MigrationCompletionRecord(
        transactionId: transactionId,
        stagingSessionId: journal.stagingSessionId,
        sourceDeviceId: sourceDeviceId,
        completedAt: _clock().toUtc().toIso8601String(),
        databaseVersion: v.schemaVersion,
      );
      if (!await _store(path, rec)) {
        return const MigrationCompletionResult._(
            MigrationCompletionStatus.failed, MigrationCompletionCode.storeFailed);
      }
      return MigrationCompletionResult._(MigrationCompletionStatus.recorded,
          MigrationCompletionCode.none,
          record: rec);
    } catch (_) {
      return const MigrationCompletionResult._(
          MigrationCompletionStatus.failed, MigrationCompletionCode.internalError);
    }
  }

  MigrationCompletionResult _no(MigrationCompletionCode code) =>
      MigrationCompletionResult._(MigrationCompletionStatus.notRecorded, code);

  /// Atomic, never overwriting. True only when the file reads back identical.
  Future<bool> _store(String path, MigrationCompletionRecord rec) async {
    final text = jsonEncode(rec.toJson());
    if (text.length > kMaxMigrationCompletionBytes ||
        parseActivationJournalTimestamp(rec.completedAt) == null) {
      return false;
    }
    final tmp = File('$path$kMigrationCompletionTempSuffix');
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
      final back = MigrationCompletionRecord.fromJson(
          jsonDecode(await dest.readAsString()), rec.transactionId);
      if (back != null && jsonEncode(back.toJson()) == text) return true;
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

/// Strict, read-only read of `txn-<id>/migration-completion.json`; null when
/// missing, oversized, malformed or not describing [transactionId].
Future<MigrationCompletionRecord?> readMigrationCompletionRecord(
    RestoreTransactionStore transactions, String transactionId) async {
  try {
    final d = transactions.directoryFor(transactionId);
    if (d == null) return null;
    final path = '$d${Platform.pathSeparator}$kMigrationCompletionFileName';
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final f = File(path);
    if (await f.length() > kMaxMigrationCompletionBytes) return null;
    return MigrationCompletionRecord.fromJson(
        jsonDecode(await f.readAsString()), transactionId);
  } catch (_) {
    return null;
  }
}

// ---------------------------------------------------------------------------
// Migration STATUS retrieval (READ-ONLY).
//
// Answers "what is the status of the latest migration?" from the EXISTING
// activation journal (and, for a completed migration, the completion record
// above). Nothing is written, repaired, verified against the live database,
// activated, rolled back or deleted; no migration operation is triggered.
//
//   completed  journal `activated` AND a valid completion record for the same
//              transaction/session. Carries completion timestamp, source
//              device id and database version when recorded.
//   failed     journal `verificationFailed`, `rollbackStarted`, `rolledBack`
//              or `rollbackFailed`: the migration did not complete.
//   pending    journal `prepared` / `activationStarted`, or `activated` with
//              no completion recorded yet (not yet verified/recorded).
//   unknown    journal missing/unreadable, a completion record that
//              contradicts the journal or is unreadable, or no migration
//              found. Never reported as completed.
//
// HISTORY: [MigrationStatusReader.history] lists every migration with the same
// status model, newest first.
//
// "Latest" = the readable journal with the newest `updatedAt` (ties: larger
// transaction id).

enum MigrationStatus { completed, failed, pending, unknown }

enum MigrationStatusCode {
  none,
  invalidTransactionId,
  noMigrationFound,
  journalUnreadable,

  /// Journal `activated` and nothing recorded yet.
  completionNotRecorded,

  /// Journal `prepared` / `activationStarted`.
  inProgress,

  /// A completion record exists but the journal is not `activated`, or the
  /// record is unreadable / belongs to another session.
  completionInconsistent,
}

class MigrationStatusResult {
  const MigrationStatusResult._(this.status, this.code,
      {this.transactionId,
      this.journalState,
      this.timestamp,
      this.sourceDeviceId,
      this.databaseVersion});

  final MigrationStatus status;
  final MigrationStatusCode code;
  final String? transactionId;
  final ActivationJournalState? journalState;

  /// ISO-8601 UTC: `completedAt` when completed, otherwise the journal's
  /// `updatedAt` (when the journal was read).
  final String? timestamp;

  /// Only when completed and recorded.
  final String? sourceDeviceId;
  final int? databaseVersion;

  bool get isCompleted => status == MigrationStatus.completed;

  /// Retrieval never modifies or triggers anything.
  bool get modifiedAnything => false;
}

class MigrationStatusReader {
  MigrationStatusReader({required this.journals, required this.transactions});

  /// Existing journal store: only `read` is used.
  final ActivationJournalStore journals;
  final RestoreTransactionStore transactions;

  /// Status of the latest migration (see the header for "latest").
  Future<MigrationStatusResult> latest() async {
    try {
      final ids = await transactions.listTransactionIds();
      String? bestId;
      DateTime? bestAt;
      for (final id in ids) {
        final r = await journals.read(id);
        final at = r.isOk ? parseActivationJournalTimestamp(r.journal!.updatedAt) : null;
        if (at == null) continue;
        if (bestAt == null ||
            at.isAfter(bestAt) ||
            (at == bestAt && id.compareTo(bestId!) > 0)) {
          bestAt = at;
          bestId = id;
        }
      }
      if (bestId != null) return await forTransaction(bestId);
      return _unknown(ids.isEmpty
          ? MigrationStatusCode.noMigrationFound
          : MigrationStatusCode.journalUnreadable);
    } catch (_) {
      return _unknown(MigrationStatusCode.journalUnreadable);
    }
  }

  /// Every known migration, NEWEST first (read-only history).
  ///
  /// Order: by the result's [MigrationStatusResult.timestamp] (completion
  /// time when completed, else the journal's `updatedAt`), descending; ties
  /// and entries without a readable timestamp (journal missing/unreadable,
  /// reported as `unknown`) follow, by transaction id descending. [limit]
  /// keeps only the first N after ordering. No journal or record is
  /// modified or deleted.
  Future<List<MigrationStatusResult>> history({int? limit}) async {
    try {
      if (limit != null && limit <= 0) return const [];
      final ids = await transactions.listTransactionIds();
      final items = <(DateTime?, MigrationStatusResult)>[];
      for (final id in ids) {
        final r = await forTransaction(id);
        items.add((parseActivationJournalTimestamp(r.timestamp), r));
      }
      items.sort((a, b) {
        final ta = a.$1, tb = b.$1;
        if (ta != null && tb != null) {
          final c = tb.compareTo(ta);
          if (c != 0) return c;
        } else if (ta != null) {
          return -1;
        } else if (tb != null) {
          return 1;
        }
        return (b.$2.transactionId ?? '').compareTo(a.$2.transactionId ?? '');
      });
      final out = [for (final e in items) e.$2];
      return List.unmodifiable(
          limit == null || limit >= out.length ? out : out.sublist(0, limit));
    } catch (_) {
      return const [];
    }
  }

  /// Status of one migration transaction.
  Future<MigrationStatusResult> forTransaction(String transactionId) async {
    try {
      if (transactions.directoryFor(transactionId) == null) {
        return _unknown(MigrationStatusCode.invalidTransactionId);
      }
      final r = await journals.read(transactionId);
      final j = r.journal;
      if (!r.isOk || j == null || j.transactionId != transactionId) {
        return _unknown(MigrationStatusCode.journalUnreadable,
            id: transactionId);
      }
      final completion =
          await readMigrationCompletionRecord(transactions, transactionId);
      final recordPresent = await FileSystemEntity.type(
              '${transactions.directoryFor(transactionId)}'
              '${Platform.pathSeparator}$kMigrationCompletionFileName',
              followLinks: false) !=
          FileSystemEntityType.notFound;

      MigrationStatusResult make(MigrationStatus s, MigrationStatusCode c) =>
          MigrationStatusResult._(s, c,
              transactionId: transactionId,
              journalState: j.state,
              timestamp: j.updatedAt);

      switch (j.state) {
        case ActivationJournalState.activated:
          if (completion != null &&
              completion.stagingSessionId == j.stagingSessionId) {
            return MigrationStatusResult._(
                MigrationStatus.completed, MigrationStatusCode.none,
                transactionId: transactionId,
                journalState: j.state,
                timestamp: completion.completedAt,
                sourceDeviceId: completion.sourceDeviceId,
                databaseVersion: completion.databaseVersion);
          }
          if (recordPresent) {
            return make(MigrationStatus.unknown,
                MigrationStatusCode.completionInconsistent);
          }
          return make(
              MigrationStatus.pending, MigrationStatusCode.completionNotRecorded);
        case ActivationJournalState.prepared:
        case ActivationJournalState.activationStarted:
          return make(recordPresent ? MigrationStatus.unknown : MigrationStatus.pending,
              recordPresent
                  ? MigrationStatusCode.completionInconsistent
                  : MigrationStatusCode.inProgress);
        case ActivationJournalState.verificationFailed:
        case ActivationJournalState.rollbackStarted:
        case ActivationJournalState.rolledBack:
        case ActivationJournalState.rollbackFailed:
          return make(recordPresent ? MigrationStatus.unknown : MigrationStatus.failed,
              recordPresent
                  ? MigrationStatusCode.completionInconsistent
                  : MigrationStatusCode.none);
      }
    } catch (_) {
      return _unknown(MigrationStatusCode.journalUnreadable, id: transactionId);
    }
  }

  MigrationStatusResult _unknown(MigrationStatusCode code, {String? id}) =>
      MigrationStatusResult._(MigrationStatus.unknown, code, transactionId: id);
}

// ---------------------------------------------------------------------------
// Migration package REPLAY PROTECTION (READ-ONLY).
//
// Decides whether an imported migration package may be prepared/activated
// again, from the EXISTING records only. A package is recognised by its
// database SHA-256 (`ImportedMigrationPackage.databaseSha256`): the staged
// database of every earlier attempt is a byte-copy of the package database,
// so the journal's (and restore record's) `stagedDatabaseSha256` equals it.
// Identical database content is treated as the same package.
//
//   rejected (alreadyActivated)   an earlier attempt's journal is `activated`
//                                 (completion recorded or not): the package
//                                 was successfully activated.
//   rejected (uncertainAttempt)   an earlier attempt matches but its status
//                                 is `unknown` (contradictory records); not
//                                 treated as retryable.
//   allowed                       no earlier attempt, or every earlier
//                                 attempt failed (`verificationFailed`,
//                                 rollback states) or never completed
//                                 (`prepared`, `activationStarted`).
//
// An unreadable journal is matched through its restore record's staged
// digest; if that also cannot be read, it cannot be attributed to a package
// and is ignored. The Live database is never opened or touched, and no
// journal, record, plan or file is written, modified or deleted.

enum MigrationReplayDecision { allowed, rejected }

enum MigrationReplayCode {
  none,
  invalidPackage,
  alreadyActivated,
  uncertainAttempt,
  internalError,
}

class MigrationReplayResult {
  const MigrationReplayResult._(this.decision, this.code,
      {this.previousAttempts = const [], this.blockingTransactionId});

  final MigrationReplayDecision decision;
  final MigrationReplayCode code;

  /// Transaction ids of every earlier attempt of this package (newest id
  /// first), for the caller's information.
  final List<String> previousAttempts;

  /// The attempt that caused a rejection.
  final String? blockingTransactionId;

  bool get isAllowed => decision == MigrationReplayDecision.allowed;

  /// The check never modifies the Live database or any record.
  bool get modifiedAnything => false;
}

class MigrationReplayGuard {
  MigrationReplayGuard({required this.journals, required this.transactions})
      : _status =
            MigrationStatusReader(journals: journals, transactions: transactions);

  /// Existing journal store: only `read` is used.
  final ActivationJournalStore journals;
  final RestoreTransactionStore transactions;
  final MigrationStatusReader _status;

  static final RegExp _sha = RegExp(r'^[0-9a-f]{64}$');

  Future<MigrationReplayResult> check(ImportedMigrationPackage package) =>
      checkDatabaseSha256(package.databaseSha256);

  /// Same decision from the package database SHA-256 alone, so it can run
  /// BEFORE the package is extracted (the digest is read from the verified
  /// archive metadata).
  Future<MigrationReplayResult> checkDatabaseSha256(String sha) async {
    try {
      if (!_sha.hasMatch(sha)) {
        return const MigrationReplayResult._(
            MigrationReplayDecision.rejected, MigrationReplayCode.invalidPackage);
      }
      final ids = (await transactions.listTransactionIds())
        ..sort((a, b) => b.compareTo(a));
      final attempts = <String>[];
      String? activated;
      String? uncertain;
      for (final id in ids) {
        if (!await _matches(id, sha)) continue;
        attempts.add(id);
        final st = await _status.forTransaction(id);
        if (st.journalState == ActivationJournalState.activated ||
            st.status == MigrationStatus.completed) {
          activated ??= id;
        } else if (st.status == MigrationStatus.unknown) {
          uncertain ??= id;
        }
      }
      if (activated != null) {
        return MigrationReplayResult._(MigrationReplayDecision.rejected,
            MigrationReplayCode.alreadyActivated,
            previousAttempts: List.unmodifiable(attempts),
            blockingTransactionId: activated);
      }
      if (uncertain != null) {
        return MigrationReplayResult._(MigrationReplayDecision.rejected,
            MigrationReplayCode.uncertainAttempt,
            previousAttempts: List.unmodifiable(attempts),
            blockingTransactionId: uncertain);
      }
      return MigrationReplayResult._(
          MigrationReplayDecision.allowed, MigrationReplayCode.none,
          previousAttempts: List.unmodifiable(attempts));
    } catch (_) {
      return const MigrationReplayResult._(
          MigrationReplayDecision.rejected, MigrationReplayCode.internalError);
    }
  }

  /// Journal first; the restore record when the journal is unreadable.
  Future<bool> _matches(String id, String sha) async {
    final j = await journals.read(id);
    if (j.isOk && j.journal != null) {
      return j.journal!.stagedDatabaseSha256 == sha;
    }
    final rec = await transactions.read(id);
    return rec.record?.stagedDatabaseSha256 == sha;
  }
}

// ---------------------------------------------------------------------------
// Migration JOURNAL CONSISTENCY validation (READ-ONLY).
//
// Checks one migration transaction (or all of them) and returns EVERY
// problem found as explicit codes. Nothing is repaired, rewritten, moved or
// deleted: journal, restore record, plan, completion record, retired
// database, snapshot and recovery files are only read.
//
// REUSED: [ActivationJournalStore.read] already enforces the journal data
// model strictly (format, state machine, history chain, timestamps) and its
// agreement with the restore record and transaction; its failure code and
// model problem are reported as they are. On top of that:
//
//   completion record without a successful activation
//       a `migration-completion.json` exists but the journal is not
//       `activated`, or its history is not exactly
//       created -> activationStarted -> activated (so a failed, rolled-back
//       or still-running migration can never look completed).
//   completion record contradicting the journal / restore record
//       unreadable or invalid record, other staging session, completion
//       time before the journal's `activated` entry, or a database version
//       different from the migrated (staged) schema version.
//   activated but not completed
//       reported as `activatedWithoutCompletion` (verification not recorded;
//       informational for a migration that is still being finished).
//   verification result (optional)
//       when a [MigrationActivationVerifier] is supplied, a completed
//       migration must still verify (`verified`). That check reads the live
//       database and, like B45, is only meaningful right after activation;
//       it is off by default. The stored completion record itself exists
//       only because verification succeeded when it was written (B47).

enum MigrationJournalIssue {
  invalidTransactionId,

  // Journal / record (from the existing store and model)
  journalMissing,
  journalMalformed,
  journalUnsupportedVersion,
  journalTransactionMismatch,
  journalRecordMismatch,
  restoreRecordInvalid,
  journalUnreadable,

  // Completion record
  completionRecordInvalid,
  completionWithoutActivation,
  activatedHistoryInvalid,
  completionSessionMismatch,
  completionBeforeActivation,
  completionVersionMismatch,

  /// Journal `activated`, no completion record (not an error by itself).
  activatedWithoutCompletion,

  /// Optional verifier did not report `verified` for a completed migration.
  completedNotVerified,
}

class MigrationJournalValidation {
  const MigrationJournalValidation._(this.transactionId, this.issues,
      {this.journalState, this.storeCode, this.journalProblem});

  final String transactionId;

  /// Every issue found, in check order. Empty when consistent.
  final List<MigrationJournalIssue> issues;
  final ActivationJournalState? journalState;

  /// The store's failure code when the journal could not be read.
  final ActivationJournalStoreCode? storeCode;

  /// The data-model problem behind a malformed journal, if any.
  final ActivationJournalProblem? journalProblem;

  /// True when no issue other than the informational
  /// `activatedWithoutCompletion` was found.
  bool get isConsistent => issues.every(
      (i) => i == MigrationJournalIssue.activatedWithoutCompletion);

  /// Validation never modifies or deletes anything.
  bool get modifiedAnything => false;
}

class MigrationJournalValidator {
  MigrationJournalValidator({
    required this.journals,
    required this.transactions,
    this.verifier,
  });

  /// Existing journal store: only `read` is used.
  final ActivationJournalStore journals;
  final RestoreTransactionStore transactions;

  /// Optional deep check of completed migrations (reads the live database;
  /// only meaningful right after activation).
  final MigrationActivationVerifier? verifier;

  /// Validates every known transaction, newest id first.
  Future<List<MigrationJournalValidation>> validateAll() async {
    try {
      final ids = (await transactions.listTransactionIds())
        ..sort((a, b) => b.compareTo(a));
      return List.unmodifiable([for (final id in ids) await validate(id)]);
    } catch (_) {
      return const [];
    }
  }

  Future<MigrationJournalValidation> validate(String transactionId) async {
    final issues = <MigrationJournalIssue>[];
    try {
      final dir = transactions.directoryFor(transactionId);
      if (dir == null) {
        return MigrationJournalValidation._(
            transactionId, const [MigrationJournalIssue.invalidTransactionId]);
      }
      final completionPath =
          '$dir${Platform.pathSeparator}$kMigrationCompletionFileName';
      final recordPresent = await FileSystemEntity.type(completionPath,
              followLinks: false) !=
          FileSystemEntityType.notFound;
      final completion = recordPresent
          ? await readMigrationCompletionRecord(transactions, transactionId)
          : null;
      if (recordPresent && completion == null) {
        issues.add(MigrationJournalIssue.completionRecordInvalid);
      }

      final r = await journals.read(transactionId);
      final j = r.journal;
      if (!r.isOk || j == null) {
        issues.add(switch (r.code) {
          ActivationJournalStoreCode.journalNotFound =>
            MigrationJournalIssue.journalMissing,
          ActivationJournalStoreCode.journalMalformed =>
            MigrationJournalIssue.journalMalformed,
          ActivationJournalStoreCode.journalUnsupportedVersion =>
            MigrationJournalIssue.journalUnsupportedVersion,
          ActivationJournalStoreCode.journalTransactionMismatch =>
            MigrationJournalIssue.journalTransactionMismatch,
          ActivationJournalStoreCode.journalRecordMismatch =>
            MigrationJournalIssue.journalRecordMismatch,
          ActivationJournalStoreCode.transactionNotFound ||
          ActivationJournalStoreCode.transactionRecordInvalid ||
          ActivationJournalStoreCode.snapshotInvalid =>
            MigrationJournalIssue.restoreRecordInvalid,
          _ => MigrationJournalIssue.journalUnreadable,
        });
        // A completion record with no readable journal cannot be backed.
        if (completion != null) {
          issues.add(MigrationJournalIssue.completionWithoutActivation);
        }
        return MigrationJournalValidation._(
            transactionId, List.unmodifiable(issues),
            storeCode: r.code, journalProblem: r.problem);
      }

      final activated = j.state == ActivationJournalState.activated;
      final h = j.history;
      final historyOk = activated &&
          j.previousState == ActivationJournalState.activationStarted &&
          h.length == 3 &&
          h[0].from == null &&
          h[0].to == ActivationJournalState.prepared &&
          h[1].from == ActivationJournalState.prepared &&
          h[1].to == ActivationJournalState.activationStarted &&
          h[2].from == ActivationJournalState.activationStarted &&
          h[2].to == ActivationJournalState.activated;

      if (recordPresent && !activated) {
        issues.add(MigrationJournalIssue.completionWithoutActivation);
      } else if (activated && !historyOk) {
        // `activated` must come straight from `activationStarted`; any
        // other history contradicts a successful activation.
        issues.add(MigrationJournalIssue.activatedHistoryInvalid);
      }

      if (completion != null && activated) {
        if (completion.stagingSessionId != j.stagingSessionId) {
          issues.add(MigrationJournalIssue.completionSessionMismatch);
        }
        final done = parseActivationJournalTimestamp(completion.completedAt);
        final at = parseActivationJournalTimestamp(
            h.isEmpty ? null : h.last.at);
        if (done != null && at != null && done.isBefore(at)) {
          issues.add(MigrationJournalIssue.completionBeforeActivation);
        }
        final rec = (await transactions.read(transactionId)).record;
        if (completion.databaseVersion != null &&
            rec != null &&
            completion.databaseVersion != rec.stagedSchemaVersion) {
          issues.add(MigrationJournalIssue.completionVersionMismatch);
        }
        if (verifier != null && issues.isEmpty) {
          final v = await verifier!.verify(transactionId);
          if (v.status != ActivationVerificationStatus.verified) {
            issues.add(MigrationJournalIssue.completedNotVerified);
          }
        }
      } else if (activated && !recordPresent) {
        issues.add(MigrationJournalIssue.activatedWithoutCompletion);
      }

      return MigrationJournalValidation._(
          transactionId, List.unmodifiable(issues),
          journalState: j.state);
    } catch (_) {
      return MigrationJournalValidation._(transactionId,
          List.unmodifiable([...issues, MigrationJournalIssue.journalUnreadable]));
    }
  }
}

// ---------------------------------------------------------------------------
// INCOMPLETE migration detection (READ-ONLY).
//
// Finds migrations that were interrupted or never finished, from the EXISTING
// activation journal, names the last recorded stage and RECOMMENDS what
// should happen next. It executes nothing: no recovery, no rollback, no
// journal transition, no write. The only extra read is a size + SHA-256
// fingerprint of the Live file (never opened as a database), and only for an
// `activationStarted` journal, to apply the same rule as the existing crash
// recovery (B34).
//
// RECOMMENDATIONS (the rules mirror `CrashRecovery`; running them stays with
// that component and the existing rollback engine)
//   prepared            resumeActivation   nothing was touched: safe to start.
//   activationStarted   live == staged     rollForward   (only the journal
//                                           label is missing; safe).
//                       live != staged / missing
//                                           rollback      (needs rollback).
//                       live unreadable or no recovery context
//                                           manualAttention.
//   verificationFailed  rollback
//   rollbackStarted     resumeRollback     (the rollback is resumed).
//   rollbackFailed      manualAttention    (terminal; never silently reset).
//   activated, no completion record
//                       verifyAndRecordCompletion (activation done; verify,
//                                           then record B47. No rollback).
//   journal unreadable  manualAttention.
// `rolledBack` and completed migrations are NOT incomplete.

enum IncompleteMigrationRecommendation {
  none,
  resumeActivation,
  rollForward,
  rollback,
  resumeRollback,
  verifyAndRecordCompletion,
  manualAttention,
}

enum IncompleteMigrationReason {
  none,
  journalUnreadable,
  recoveryContextUnavailable,
  liveUnreadable,
  rollbackFailedTerminal,
}

class IncompleteMigration {
  const IncompleteMigration._(this.transactionId, this.recommendation,
      {this.lastStage,
      this.lastStageAt,
      this.reason = IncompleteMigrationReason.none});

  final String transactionId;

  /// Last recorded journal stage; null when the journal is unreadable.
  final ActivationJournalState? lastStage;

  /// ISO-8601 UTC of that stage (journal `updatedAt`).
  final String? lastStageAt;
  final IncompleteMigrationRecommendation recommendation;
  final IncompleteMigrationReason reason;

  bool get isIncomplete => recommendation != IncompleteMigrationRecommendation.none;

  /// Safe to carry on forward without undoing anything.
  bool get canResumeSafely =>
      recommendation == IncompleteMigrationRecommendation.resumeActivation ||
      recommendation == IncompleteMigrationRecommendation.rollForward ||
      recommendation ==
          IncompleteMigrationRecommendation.verifyAndRecordCompletion;

  /// A rollback (new or resumed) is what the records call for.
  bool get requiresRollback =>
      recommendation == IncompleteMigrationRecommendation.rollback ||
      recommendation == IncompleteMigrationRecommendation.resumeRollback;

  /// Detection never executes recovery or modifies any record.
  bool get executedAnything => false;
}

class IncompleteMigrationDetector {
  IncompleteMigrationDetector({
    required this.journals,
    required this.transactions,
    required this.contextFor,
  });

  /// Existing journal store: only `read` is used.
  final ActivationJournalStore journals;
  final RestoreTransactionStore transactions;

  /// Same provider the startup crash recovery uses (plan + original
  /// fingerprint); needed only to judge `activationStarted`.
  final CrashRecoveryContextProvider contextFor;

  /// Every incomplete migration, newest stage first (entries without a
  /// readable timestamp last, by id descending).
  Future<List<IncompleteMigration>> detect() async {
    try {
      final ids = await transactions.listTransactionIds();
      final out = <IncompleteMigration>[];
      for (final id in ids) {
        final r = await inspect(id);
        if (r.isIncomplete) out.add(r);
      }
      out.sort((a, b) {
        final ta = parseActivationJournalTimestamp(a.lastStageAt);
        final tb = parseActivationJournalTimestamp(b.lastStageAt);
        if (ta != null && tb != null) {
          final c = tb.compareTo(ta);
          if (c != 0) return c;
        } else if (ta != null) {
          return -1;
        } else if (tb != null) {
          return 1;
        }
        return b.transactionId.compareTo(a.transactionId);
      });
      return List.unmodifiable(out);
    } catch (_) {
      return const [];
    }
  }

  /// One transaction. `none` means not incomplete (finished, rolled back or
  /// completed).
  Future<IncompleteMigration> inspect(String transactionId) async {
    IncompleteMigration manual(IncompleteMigrationReason why,
            {ActivationJournalState? stage, String? at}) =>
        IncompleteMigration._(
            transactionId, IncompleteMigrationRecommendation.manualAttention,
            lastStage: stage, lastStageAt: at, reason: why);
    try {
      final r = await journals.read(transactionId);
      final j = r.journal;
      if (!r.isOk || j == null) {
        return manual(IncompleteMigrationReason.journalUnreadable);
      }
      final stage = j.state;
      final at = j.updatedAt;
      IncompleteMigration rec(IncompleteMigrationRecommendation x) =>
          IncompleteMigration._(transactionId, x,
              lastStage: stage, lastStageAt: at);

      switch (stage) {
        case ActivationJournalState.prepared:
          return rec(IncompleteMigrationRecommendation.resumeActivation);
        case ActivationJournalState.verificationFailed:
          return rec(IncompleteMigrationRecommendation.rollback);
        case ActivationJournalState.rollbackStarted:
          return rec(IncompleteMigrationRecommendation.resumeRollback);
        case ActivationJournalState.rollbackFailed:
          return manual(IncompleteMigrationReason.rollbackFailedTerminal,
              stage: stage, at: at);
        case ActivationJournalState.rolledBack:
          return rec(IncompleteMigrationRecommendation.none);
        case ActivationJournalState.activated:
          final done =
              await readMigrationCompletionRecord(transactions, transactionId);
          return rec(done != null && done.stagingSessionId == j.stagingSessionId
              ? IncompleteMigrationRecommendation.none
              : IncompleteMigrationRecommendation.verifyAndRecordCompletion);
        case ActivationJournalState.activationStarted:
          final ctx = await contextFor(transactionId);
          if (ctx == null || ctx.plan.transactionId != transactionId) {
            return manual(IncompleteMigrationReason.recoveryContextUnavailable,
                stage: stage, at: at);
          }
          final live = await _liveMatches(ctx.plan.liveDatabasePath,
              ctx.plan.stagedDatabaseSizeBytes, ctx.plan.stagedDatabaseSha256);
          if (live == null) {
            return manual(IncompleteMigrationReason.liveUnreadable,
                stage: stage, at: at);
          }
          return rec(live
              ? IncompleteMigrationRecommendation.rollForward
              : IncompleteMigrationRecommendation.rollback);
      }
    } catch (_) {
      return manual(IncompleteMigrationReason.journalUnreadable);
    }
  }

  /// true = Live is the staged database; false = it is not (different or
  /// missing); null = it could not be read. Read-only.
  Future<bool?> _liveMatches(String path, int bytes, String sha) =>
      _fileMatches(path, bytes, sha);
}

/// Read-only: true = regular file with that size and SHA-256; false = missing,
/// not a regular file or different; null = could not be read.
Future<bool?> _fileMatches(String path, int bytes, String sha) async {
  try {
    final t = await FileSystemEntity.type(path, followLinks: false);
    if (t != FileSystemEntityType.file) return false;
    final f = File(path);
    if (await f.length() != bytes) return false;
    return (await sha256.bind(f.openRead()).first).toString() == sha;
  } catch (_) {
    return null;
  }
}

// ---------------------------------------------------------------------------
// SAFE migration RESUME.
//
// Resumes ONE interrupted migration, only when the existing recovery analysis
// ([IncompleteMigrationDetector], above) says it is safe to carry on FORWARD,
// and only from the last recorded stage. This adds no activation, copy,
// rename, rollback or recovery logic: every step is done by an existing
// component, which keeps its own protections (journal-first ordering,
// stop-on-first-failure, fingerprint verification, single rollback).
//
//   recommendation          action taken (existing component)
//   resumeActivation        `MigrationActivationExecutor.activate`: the
//   (journal `prepared`)    journal is `prepared`, so nothing destructive ran
//                           yet; it requires `prepared` itself.
//   rollForward             `CrashRecovery.recoverTransaction`: the promotion
//   (`activationStarted`,   already happened (Live == staged); only the
//   Live == staged)         journal label is added after the live
//                           fingerprint is verified. Copy, isolation and
//                           promotion are NOT run again.
//   verifyAndRecordCompletion
//   (`activated`)           `MigrationCompletionRecorder.record`: re-verifies
//                           (B45) and records B47. Nothing destructive.
//
// REFUSED, nothing executed
//   rollback / resumeRollback   a rollback is not a resume. `rollbackRequired`
//                               is returned; the existing crash recovery /
//                               rollback engine performs it.
//   manualAttention             uncertain (journal or Live unreadable, no
//                               recovery context, terminal rollback failure):
//                               `refusedUncertain`.
//   none                        `nothingToResume` (finished or completed).
//
// The analysis is read right before acting and the result of the action is
// checked: only the expected outcome counts as `resumed`; anything else is
// `failed` with the sub-result attached. One resume per transaction at a
// time in this process (`alreadyRunning`). Nothing is deleted.

enum SafeResumeStatus {
  resumed,
  nothingToResume,

  /// The records call for a rollback, not a resume. Not executed.
  rollbackRequired,

  /// State is uncertain. Not executed.
  refusedUncertain,

  /// The action ran (or was attempted) but did not reach the expected result.
  failed,
  alreadyRunning,
}

enum SafeResumeAction { none, activation, rollForward, completionRecording }

class SafeResumeResult {
  const SafeResumeResult._(this.transactionId, this.status,
      {this.action = SafeResumeAction.none,
      this.analysis,
      this.activation,
      this.recovery,
      this.completion});

  final String transactionId;
  final SafeResumeStatus status;
  final SafeResumeAction action;

  /// The recovery analysis the decision was based on.
  final IncompleteMigration? analysis;

  /// Sub-results of the existing components, when they were called.
  final MigrationActivationResult? activation;
  final CrashRecoveryEntry? recovery;
  final MigrationCompletionResult? completion;

  bool get isResumed => status == SafeResumeStatus.resumed;
}

class SafeMigrationResumer {
  SafeMigrationResumer({
    required this.detector,
    required this.executor,
    required this.crashRecovery,
    required this.completion,
  });

  final IncompleteMigrationDetector detector;
  final MigrationActivationExecutor executor;
  final CrashRecovery crashRecovery;
  final MigrationCompletionRecorder completion;

  final Set<String> _running = <String>{};

  Future<SafeResumeResult> resume(String transactionId,
      {String? sourceDeviceId}) async {
    if (!_running.add(transactionId)) {
      return SafeResumeResult._(transactionId, SafeResumeStatus.alreadyRunning);
    }
    IncompleteMigration? a;
    try {
      a = await detector.inspect(transactionId);
      SafeResumeResult done(SafeResumeStatus s,
              {SafeResumeAction action = SafeResumeAction.none,
              MigrationActivationResult? activation,
              CrashRecoveryEntry? recovery,
              MigrationCompletionResult? completionResult}) =>
          SafeResumeResult._(transactionId, s,
              action: action,
              analysis: a,
              activation: activation,
              recovery: recovery,
              completion: completionResult);

      switch (a.recommendation) {
        case IncompleteMigrationRecommendation.none:
          return done(SafeResumeStatus.nothingToResume);
        case IncompleteMigrationRecommendation.rollback:
        case IncompleteMigrationRecommendation.resumeRollback:
          return done(SafeResumeStatus.rollbackRequired);
        case IncompleteMigrationRecommendation.manualAttention:
          return done(SafeResumeStatus.refusedUncertain);

        case IncompleteMigrationRecommendation.resumeActivation:
          final r = await executor.activate(transactionId);
          return done(
              r.isActivated ? SafeResumeStatus.resumed : SafeResumeStatus.failed,
              action: SafeResumeAction.activation,
              activation: r);

        case IncompleteMigrationRecommendation.rollForward:
          final e = await crashRecovery.recoverTransaction(transactionId);
          return done(
              e.status == CrashRecoveryStatus.rolledForward && e.fingerprintVerified
                  ? SafeResumeStatus.resumed
                  : SafeResumeStatus.failed,
              action: SafeResumeAction.rollForward,
              recovery: e);

        case IncompleteMigrationRecommendation.verifyAndRecordCompletion:
          final c = await completion.record(transactionId,
              sourceDeviceId: sourceDeviceId);
          return done(
              c.isCompleted ? SafeResumeStatus.resumed : SafeResumeStatus.failed,
              action: SafeResumeAction.completionRecording,
              completionResult: c);
      }
    } catch (_) {
      return SafeResumeResult._(transactionId, SafeResumeStatus.failed,
          analysis: a);
    } finally {
      _running.remove(transactionId);
    }
  }
}

// ---------------------------------------------------------------------------
// AUTOMATIC migration RECOVERY.
//
// Recovers interrupted migrations that can NOT safely resume, i.e. those the
// recovery analysis ([IncompleteMigrationDetector]) says need a ROLLBACK:
// `activationStarted` with a Live file that is not the staged database,
// `verificationFailed`, and an interrupted `rollbackStarted`. The previous
// Live database is restored by the EXISTING crash recovery, which drives the
// EXISTING rollback engine (journal `rollbackStarted` before any file is
// touched, retired original verified before it is moved back, live path
// never overwritten) and the existing migration journal. This adds no
// rollback, copy, rename or journal logic.
//
// RECOVERED only after verification. After the existing recovery reports
// `rolledBack` with a verified fingerprint, this file independently checks,
// read-only, that
//   1 the journal now reads `rolledBack`, and
//   2 the Live file equals the ORIGINAL database (size + SHA-256 from the
//     recovery context).
// Only then is the result `recovered`; the `rolledBack` journal label written
// by the rollback engine is the "recovered" mark (no extra record is
// invented). Anything else is `failed`.
//
// NOT RECOVERED HERE (nothing executed): migrations that can resume forward
// (`safeToResume`: use [SafeMigrationResumer]), uncertain ones
// (`refusedUncertain`) and finished ones (`nothingToRecover`).
//
// FAILURE KEEPS EVERYTHING: nothing is deleted by this file or by the
// components it calls; if a step fails the journal stays as the engines wrote
// it (retried by the next startup/recovery), and the result reports whether
// the safety snapshot is still present and intact in size terms
// (`snapshotPreserved`).

enum MigrationRecoveryStatus {
  /// Rolled back AND verified (journal `rolledBack`, Live == original).
  recovered,
  nothingToRecover,

  /// A forward resume is possible; recovery (rollback) was not run.
  safeToResume,

  /// State uncertain; nothing executed.
  refusedUncertain,

  /// Recovery ran (or was attempted) but completion was not verified.
  failed,
  alreadyRunning,
}

enum MigrationRecoveryCode {
  none,
  unexpectedOutcome,
  journalNotRolledBack,
  liveNotOriginal,
  verificationUnavailable,
  internalError,
}

class MigrationRecoveryResult {
  const MigrationRecoveryResult._(this.transactionId, this.status,
      {this.code = MigrationRecoveryCode.none,
      this.analysis,
      this.recovery,
      this.snapshotPreserved});

  final String transactionId;
  final MigrationRecoveryStatus status;
  final MigrationRecoveryCode code;
  final IncompleteMigration? analysis;

  /// The existing crash recovery's own entry, when it ran.
  final CrashRecoveryEntry? recovery;

  /// Read-only: the safety snapshot is still a file (reported after a
  /// failure; null when not checked).
  final bool? snapshotPreserved;

  bool get isRecovered => status == MigrationRecoveryStatus.recovered;

  /// Recovery files are never deleted by this component.
  bool get deletedAnything => false;
}

class AutomaticMigrationRecovery {
  AutomaticMigrationRecovery({
    required this.detector,
    required this.crashRecovery,
    required this.journals,
    required this.contextFor,
  });

  final IncompleteMigrationDetector detector;

  /// Existing crash recovery (drives the existing rollback engine).
  final CrashRecovery crashRecovery;

  /// Existing journal store: only `read` is used here.
  final ActivationJournalStore journals;
  final CrashRecoveryContextProvider contextFor;

  final Set<String> _running = <String>{};

  /// Recovers every migration that needs a rollback, one after another.
  Future<List<MigrationRecoveryResult>> recoverAll() async {
    final out = <MigrationRecoveryResult>[];
    try {
      for (final m in await detector.detect()) {
        if (m.requiresRollback) out.add(await recover(m.transactionId));
      }
    } catch (_) {}
    return List.unmodifiable(out);
  }

  Future<MigrationRecoveryResult> recover(String transactionId) async {
    if (!_running.add(transactionId)) {
      return MigrationRecoveryResult._(
          transactionId, MigrationRecoveryStatus.alreadyRunning);
    }
    IncompleteMigration? a;
    try {
      a = await detector.inspect(transactionId);
      switch (a.recommendation) {
        case IncompleteMigrationRecommendation.none:
          return MigrationRecoveryResult._(
              transactionId, MigrationRecoveryStatus.nothingToRecover,
              analysis: a);
        case IncompleteMigrationRecommendation.manualAttention:
          return MigrationRecoveryResult._(
              transactionId, MigrationRecoveryStatus.refusedUncertain,
              analysis: a);
        case IncompleteMigrationRecommendation.resumeActivation:
        case IncompleteMigrationRecommendation.rollForward:
        case IncompleteMigrationRecommendation.verifyAndRecordCompletion:
          return MigrationRecoveryResult._(
              transactionId, MigrationRecoveryStatus.safeToResume,
              analysis: a);
        case IncompleteMigrationRecommendation.rollback:
        case IncompleteMigrationRecommendation.resumeRollback:
          break;
      }

      // Existing recovery + rollback engine do the work.
      final e = await crashRecovery.recoverTransaction(transactionId);
      if (e.status != CrashRecoveryStatus.rolledBack || !e.fingerprintVerified) {
        return await _failed(transactionId, a, e,
            MigrationRecoveryCode.unexpectedOutcome);
      }

      // Independent, read-only completion check.
      final j = await journals.read(transactionId);
      if (!j.isOk || j.state != ActivationJournalState.rolledBack) {
        return await _failed(
            transactionId, a, e, MigrationRecoveryCode.journalNotRolledBack);
      }
      final ctx = await contextFor(transactionId);
      if (ctx == null || ctx.plan.transactionId != transactionId) {
        return await _failed(
            transactionId, a, e, MigrationRecoveryCode.verificationUnavailable);
      }
      final live = await _fileMatches(
          ctx.plan.liveDatabasePath, ctx.originalBytes, ctx.originalSha256);
      if (live == null) {
        return await _failed(
            transactionId, a, e, MigrationRecoveryCode.verificationUnavailable);
      }
      if (!live) {
        return await _failed(
            transactionId, a, e, MigrationRecoveryCode.liveNotOriginal);
      }
      return MigrationRecoveryResult._(
          transactionId, MigrationRecoveryStatus.recovered,
          analysis: a, recovery: e);
    } catch (_) {
      return MigrationRecoveryResult._(
          transactionId, MigrationRecoveryStatus.failed,
          code: MigrationRecoveryCode.internalError, analysis: a);
    } finally {
      _running.remove(transactionId);
    }
  }

  Future<MigrationRecoveryResult> _failed(String id, IncompleteMigration a,
      CrashRecoveryEntry e, MigrationRecoveryCode code) async {
    bool? snap;
    try {
      final ctx = await contextFor(id);
      if (ctx != null) {
        snap = await FileSystemEntity.type(ctx.plan.snapshotPath,
                followLinks: false) ==
            FileSystemEntityType.file;
      }
    } catch (_) {}
    return MigrationRecoveryResult._(id, MigrationRecoveryStatus.failed,
        code: code, analysis: a, recovery: e, snapshotPreserved: snap);
  }
}
