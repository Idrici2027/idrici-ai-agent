import 'dart:convert';
import 'dart:io';

import '../brain/brain_storage.dart' show BrainStorage;
import 'backup_activation_journal.dart' show ActivationJournalState;
import 'backup_activation_journal_store.dart'
    show ActivationJournalStore, ActivationJournalStoreCode;
import 'backup_activation_readiness.dart' show ActivationRejectionReason;
import 'backup_live_snapshot.dart'
    show
        LiveDatabaseSnapshotEngine,
        isValidRestoreIdentifier,
        kLiveSnapshotFileName,
        kLiveSnapshotMetadataFileName,
        kTransactionPrefix;
import 'backup_restore_transaction.dart'
    show RestoreTransactionRecord, RestoreTransactionState, RestoreTransactionStore;
import 'backup_staging.dart'
    show
        StagedBackup,
        kStagedDatabaseFileName,
        kStagedPrefix,
        kStagingSessionFileName;

// Part 3C3-B2-2A — Fresh preflight FOUNDATION: transaction metadata, staging
// file, safety snapshot and live database IDENTIFICATION.
//
// SCOPE: the first half of the fresh preflight. Every check here is READ-ONLY
// evidence gathering about ONE prepared restore transaction. Nothing is
// activated, replaced, renamed, moved, deleted, rolled back or migrated;
// no transaction record, journal, staging file, snapshot or database file is
// written; nothing is created (not even a temporary file).
//
// NOT IN THIS FILE (Part 3C3-B2-2B): SQLite integrity checks, schema checks,
// opening any database, hashing any file, comparing database fingerprints,
// and the final Activation Readiness evaluation. This file does not import
// sqlite3, BrainDatabase, the preflight, the staging workflow or the readiness
// builder and performs no SQL. `ActivationRejectionReason` is imported only so
// that a failed section can SUGGEST which existing rejection reason B2-2B
// should use; no readiness model is built here.
//
// REUSED, NOT DUPLICATED
//   * identifiers      — `isValidRestoreIdentifier` (A1)
//   * transaction rec. — `RestoreTransactionStore.read` / `directoryFor` (A2)
//   * journal          — `ActivationJournalStore.read` (B1-B; which itself
//                        applies the B1-A validation and the record match)
//   * snapshot         — `LiveDatabaseSnapshotEngine.findSnapshot` (A1) and
//                        its `snapshotRoot` / `liveDatabaseDirectory`
//   * staging          — `StagedBackup.fromJson`, `kStagedPrefix`,
//                        `kStagedDatabaseFileName`, `kStagingSessionFileName`
//   * live database    — `BrainStorage.status` / `.database` (read only)
//
// SECURITY
//   * Every path is derived from a validated identifier or checked by
//     [PreflightPathGuard] against its APPROVED directory: absolute, no `..`
//     or NUL, strictly inside the root, no link on any component below the
//     root, correct entry type, and the fully resolved location must equal
//     the root's resolved location plus the same relative path.
//   * The approved directories are the ones the existing engines already own:
//     staging root (`stagingRoot`), snapshot root (`snapshots.snapshotRoot`),
//     live directory (`snapshots.liveDatabaseDirectory`).
//   * Nothing is logged. Results carry stable codes, never file contents.
//     Paths in a report are in-memory evidence for B2-2B and must not be
//     serialized or logged.
//
// TRANSACTION STATES: the project has no "cancelled" state. The closest
// existing equivalents are the terminal journal states `rolledBack` and
// `rollbackFailed` (reported as [PreflightFoundationCode.transactionClosed]).
// `activated` is reported as `transactionCompleted`. A restore record is
// always `prepared` and `activated:false` (A2 refuses anything else), so it
// can never be "invalid state" by itself; invalid records are `metadataInvalid`.
//
// JOURNAL: the journal file is optional evidence. A prepared transaction with
// NO journal passes (`journalPresent == false`); a journal that exists must be
// valid, belong to this transaction, agree with the record and be `prepared`.
//
// LIMITS (honest): digests are neither computed nor compared here (B2-2B);
// size and identifier consistency of recorded metadata is. Path comparison is
// segment-wise and case-sensitive (Android). If the supplied
// `ActivationJournalStore` was built WITH a snapshot engine, its `read` also
// runs the engine's fresh snapshot verification (read-only, but SQLite-based);
// pass a store built without one to keep this part SQLite-free.

/// Metadata files larger than this are refused without being parsed.
const int kMaxPreflightMetadataBytes = 16 * 1024;

/// Why a path was accepted or refused by [PreflightPathGuard].
enum PreflightPathVerdict {
  ok,

  /// Empty, relative, contains NUL, or the approved root itself is unusable.
  invalidPath,

  /// A `..` segment is present anywhere in the path.
  traversal,

  /// Lexically not strictly inside the approved root.
  outsideApproved,

  /// A component below the root is a symbolic link (never followed).
  linkNotAllowed,
  notFound,

  /// An entry exists but is not of the expected type.
  wrongType,

  /// The resolved location differs from root + relative path.
  resolvesOutside,
  error,
}

enum PreflightExpectedType { file, directory }

/// Read-only validation of a path against ONE approved directory. Pure
/// string checks come first; the file system is only queried with
/// `followLinks: false` and `resolveSymbolicLinks`. Never creates, changes or
/// deletes anything.
class PreflightPathGuard {
  const PreflightPathGuard();

  static final RegExp _splitter = RegExp(Platform.isWindows ? r'[\\/]' : '/');

  static String get _sep => Platform.pathSeparator;

  /// Normalised segments of an ABSOLUTE [path] (empty and `.` segments
  /// dropped), or the reason it is refused. A `..` segment is never resolved:
  /// it is refused as [PreflightPathVerdict.traversal].
  ({List<String>? segments, PreflightPathVerdict? problem}) split(String path) {
    if (path.isEmpty || path.contains('\u0000') || !File(path).isAbsolute) {
      return (segments: null, problem: PreflightPathVerdict.invalidPath);
    }
    final out = <String>[];
    for (final s in path.split(_splitter)) {
      if (s.isEmpty || s == '.') continue;
      if (s == '..') {
        return (segments: null, problem: PreflightPathVerdict.traversal);
      }
      out.add(s);
    }
    if (out.isEmpty) {
      return (segments: null, problem: PreflightPathVerdict.invalidPath);
    }
    return (segments: out, problem: null);
  }

  static String _join(List<String> segments) =>
      Platform.isWindows ? segments.join('\\') : '/${segments.join('/')}';

  static bool _strictlyInside(List<String> root, List<String> child) {
    if (child.length <= root.length) return false;
    for (var i = 0; i < root.length; i++) {
      if (root[i] != child[i]) return false;
    }
    return true;
  }

  /// Normalised segments of [approvedRoot] (made absolute), or null.
  List<String>? rootSegments(String approvedRoot) =>
      split(Directory(approvedRoot).absolute.path).segments;

  /// Pure check, no disk access: [candidate] is an absolute path without `..`
  /// that lies strictly inside [approvedRoot].
  PreflightPathVerdict checkLexical(String approvedRoot, String candidate) {
    final root = rootSegments(approvedRoot);
    if (root == null) return PreflightPathVerdict.invalidPath;
    final c = split(candidate);
    if (c.segments == null) return c.problem!;
    return _strictlyInside(root, c.segments!)
        ? PreflightPathVerdict.ok
        : PreflightPathVerdict.outsideApproved;
  }

  /// Full read-only check. [PreflightPathVerdict.ok] means: lexically inside
  /// the approved root, the root is a real directory (not a link), every
  /// component below it is a real directory (the last one of [expected]
  /// type), and the resolved location is root + the same relative path.
  Future<PreflightPathVerdict> check(
    String approvedRoot,
    String candidate, {
    required PreflightExpectedType expected,
  }) async {
    try {
      final lexical = checkLexical(approvedRoot, candidate);
      if (lexical != PreflightPathVerdict.ok) return lexical;
      final rootSegs = rootSegments(approvedRoot)!;
      final candSegs = split(candidate).segments!;
      final rootPath = _join(rootSegs);

      final rootType = await FileSystemEntity.type(rootPath, followLinks: false);
      if (rootType == FileSystemEntityType.notFound) {
        return PreflightPathVerdict.notFound;
      }
      if (rootType == FileSystemEntityType.link) {
        return PreflightPathVerdict.linkNotAllowed;
      }
      if (rootType != FileSystemEntityType.directory) {
        return PreflightPathVerdict.wrongType;
      }
      for (var i = rootSegs.length + 1; i <= candSegs.length; i++) {
        final p = _join(candSegs.sublist(0, i));
        final t = await FileSystemEntity.type(p, followLinks: false);
        if (t == FileSystemEntityType.notFound) {
          return PreflightPathVerdict.notFound;
        }
        if (t == FileSystemEntityType.link) {
          return PreflightPathVerdict.linkNotAllowed;
        }
        final last = i == candSegs.length;
        final wanted = last && expected == PreflightExpectedType.file
            ? FileSystemEntityType.file
            : FileSystemEntityType.directory;
        if (t != wanted) return PreflightPathVerdict.wrongType;
      }
      final resolvedRoot = await Directory(rootPath).resolveSymbolicLinks();
      final leaf = _join(candSegs);
      final resolvedLeaf = expected == PreflightExpectedType.file
          ? await File(leaf).resolveSymbolicLinks()
          : await Directory(leaf).resolveSymbolicLinks();
      final relative = candSegs.sublist(rootSegs.length).join(_sep);
      if (resolvedLeaf != '$resolvedRoot$_sep$relative') {
        return PreflightPathVerdict.resolvesOutside;
      }
      return PreflightPathVerdict.ok;
    } catch (_) {
      return PreflightPathVerdict.error;
    }
  }
}

/// The four sections of the foundation.
enum PreflightSection { transaction, staging, snapshot, liveDatabase }

enum PreflightCheckStatus {
  passed,
  failed,

  /// Not evaluated because a section it depends on produced no usable
  /// restore record.
  notEvaluated,
}

/// Stable, content-free reasons. One enum for all sections.
enum PreflightFoundationCode {
  // ---- transaction metadata + journal
  invalidTransactionId,

  /// The transaction directory is a link, a non-directory, resolves outside
  /// the snapshot root, or the root is unusable.
  transactionPathUnsafe,
  transactionMetadataMissing,

  /// `restore-transaction.json` is malformed, oversized, not version 1, or
  /// names another transaction.
  transactionMetadataInvalid,

  /// Journal state `activated`.
  transactionCompleted,

  /// Journal state `rolledBack` / `rollbackFailed` (closest existing
  /// equivalent of "cancelled").
  transactionClosed,

  /// Journal state `activationStarted`, `verificationFailed` or
  /// `rollbackStarted`: preflight is not permitted now.
  transactionStateNotPermitted,
  journalInvalid,

  /// The journal belongs to another transaction or no longer describes the
  /// restore record.
  journalInconsistent,
  journalPathUnsafe,

  // ---- staging file
  stagingSessionInvalid,

  /// Traversal, outside the approved staging directory, not the exact
  /// `<stagingRoot>/staged-<session>/brain-staged.sqlite`, or a link.
  stagingPathUnauthorized,
  stagedFileMissing,
  stagedFileNotRegular,
  stagedFileUnreadable,
  stagingMetadataMissing,
  stagingMetadataInvalid,

  /// Metadata names another session or another size than the file on disk.
  stagingMetadataMismatch,

  // ---- safety snapshot
  snapshotPathUnauthorized,
  snapshotMissing,
  snapshotFileInvalid,
  snapshotMetadataMissing,
  snapshotMetadataInvalid,

  /// The snapshot metadata names another transaction.
  snapshotTransactionMismatch,

  /// The snapshot was taken for another staging session.
  snapshotSessionMismatch,

  /// Snapshot size or live file name disagrees with the restore record.
  snapshotRecordMismatch,

  // ---- live database
  liveDatabaseUnavailable,
  liveDatabasePathInvalid,
  liveDatabasePathUnauthorized,
  liveDatabaseMissing,
  liveDatabaseUnreadable,

  /// The live file name differs from the recorded one, or the storage path
  /// moved while the check ran.
  liveDatabaseChanged,

  internalError,
}

/// Outcome of ONE section. Immutable. Subclasses add that section's evidence.
class PreflightCheckResult {
  const PreflightCheckResult.passed(this.section)
      : status = PreflightCheckStatus.passed,
        code = null;
  const PreflightCheckResult.failed(this.section,
      PreflightFoundationCode this.code)
      : status = PreflightCheckStatus.failed;
  const PreflightCheckResult.notEvaluated(this.section)
      : status = PreflightCheckStatus.notEvaluated,
        code = null;

  final PreflightSection section;
  final PreflightCheckStatus status;

  /// Non-null exactly when [status] is `failed`.
  final PreflightFoundationCode? code;

  bool get isPassed => status == PreflightCheckStatus.passed;

  /// The existing B2-1 rejection reason B2-2B should use for a failed section
  /// (null when not failed). A hint only; no readiness model is built here.
  /// `snapshotNotVerified`: missing/invalid snapshot evidence means the
  /// snapshot could not be verified.
  ActivationRejectionReason? get suggestedRejectionReason {
    if (status != PreflightCheckStatus.failed) return null;
    switch (section) {
      case PreflightSection.transaction:
        return ActivationRejectionReason.transactionInvalid;
      case PreflightSection.staging:
        return ActivationRejectionReason.stagedDatabaseUnavailable;
      case PreflightSection.snapshot:
        return ActivationRejectionReason.snapshotNotVerified;
      case PreflightSection.liveDatabase:
        return ActivationRejectionReason.activeDatabaseUnavailable;
    }
  }

  /// No check in this file changes anything.
  bool get modifiedAnything => false;

  /// No check in this file activates anything.
  bool get activated => false;
}

/// Transaction metadata + journal consistency.
class TransactionMetadataCheck extends PreflightCheckResult {
  const TransactionMetadataCheck.passed({
    required RestoreTransactionRecord this.record,
    required this.journalPresent,
    this.journalState,
    this.journalTempPresent = false,
  }) : super.passed(PreflightSection.transaction);
  const TransactionMetadataCheck.failed(
    PreflightFoundationCode code, {
    this.record,
    this.journalPresent = false,
    this.journalState,
    this.journalTempPresent = false,
  }) : super.failed(PreflightSection.transaction, code);

  /// Non-null when the restore record itself was valid (also on some
  /// failures, e.g. a completed transaction).
  final RestoreTransactionRecord? record;
  final bool journalPresent;

  /// State label recorded in a valid journal; null when absent or invalid.
  final ActivationJournalState? journalState;

  /// An interrupted journal write left a `.tmp` file (informational only).
  final bool journalTempPresent;
}

/// Staged database file evidence.
class StagingFileCheck extends PreflightCheckResult {
  const StagingFileCheck.passed({
    required String this.stagedDatabasePath,
    required int this.stagedSizeBytes,
  }) : super.passed(PreflightSection.staging);
  const StagingFileCheck.failed(PreflightFoundationCode code)
      : stagedDatabasePath = null,
        stagedSizeBytes = null,
        super.failed(PreflightSection.staging, code);
  const StagingFileCheck.notEvaluated()
      : stagedDatabasePath = null,
        stagedSizeBytes = null,
        super.notEvaluated(PreflightSection.staging);

  /// In-memory evidence for B2-2B; never serialize or log.
  final String? stagedDatabasePath;
  final int? stagedSizeBytes;
}

/// Safety snapshot evidence.
class SafetySnapshotCheck extends PreflightCheckResult {
  const SafetySnapshotCheck.passed({
    required String this.snapshotPath,
    required int this.snapshotSizeBytes,
  }) : super.passed(PreflightSection.snapshot);
  const SafetySnapshotCheck.failed(PreflightFoundationCode code)
      : snapshotPath = null,
        snapshotSizeBytes = null,
        super.failed(PreflightSection.snapshot, code);
  const SafetySnapshotCheck.notEvaluated()
      : snapshotPath = null,
        snapshotSizeBytes = null,
        super.notEvaluated(PreflightSection.snapshot);

  final String? snapshotPath;
  final int? snapshotSizeBytes;
}

/// What could be read about the live database without opening it.
class LiveDatabaseIdentification {
  const LiveDatabaseIdentification({
    required this.path,
    required this.fileName,
    required this.sizeBytes,
    required this.modifiedAtUtc,
  });

  /// In-memory evidence; never serialize or log.
  final String path;
  final String fileName;
  final int sizeBytes;

  /// ISO-8601 UTC modification time reported by the file system.
  final String modifiedAtUtc;
}

class LiveDatabaseCheck extends PreflightCheckResult {
  const LiveDatabaseCheck.passed(LiveDatabaseIdentification this.identification)
      : super.passed(PreflightSection.liveDatabase);
  const LiveDatabaseCheck.failed(PreflightFoundationCode code)
      : identification = null,
        super.failed(PreflightSection.liveDatabase, code);

  final LiveDatabaseIdentification? identification;
}

/// Combined outcome of [PreflightFoundation.run]. Never throws.
class PreflightFoundationReport {
  const PreflightFoundationReport({
    required this.transactionId,
    required this.transaction,
    required this.staging,
    required this.snapshot,
    required this.liveDatabase,
  });

  /// The id that was asked about.
  final String transactionId;
  final TransactionMetadataCheck transaction;
  final StagingFileCheck staging;
  final SafetySnapshotCheck snapshot;
  final LiveDatabaseCheck liveDatabase;

  List<PreflightCheckResult> get results =>
      [transaction, staging, snapshot, liveDatabase];

  /// Every foundation check passed. This is NOT "ready to activate": the
  /// SQLite, schema and fingerprint verification (B2-2B) is still required.
  bool get foundationPassed => results.every((r) => r.isPassed);

  List<PreflightCheckResult> get failures =>
      results.where((r) => r.status == PreflightCheckStatus.failed).toList();

  /// The foundation never writes anything.
  bool get modifiedAnything => false;

  /// The foundation never activates anything.
  bool get activated => false;
}

/// Read-only foundation of the fresh preflight (Part 3C3-B2-2A).
class PreflightFoundation {
  PreflightFoundation({
    required this.transactions,
    required this.journals,
    required this.snapshots,
    required this.stagingRoot,
    required this.storage,
    this.guard = const PreflightPathGuard(),
  });

  /// A2 store: approved snapshot root, strict record reader. Only read.
  final RestoreTransactionStore transactions;

  /// B1-B store: strict journal reader. Only `read` and the two `exists`
  /// probes are called. See the LIMITS note about passing a snapshot engine.
  final ActivationJournalStore journals;

  /// A1 engine: snapshot root, live directory, `findSnapshot`. Only read.
  final LiveDatabaseSnapshotEngine snapshots;

  /// Approved staging directory (the staging engine's root).
  final Directory stagingRoot;

  /// Owner of the live database. Only `status` and `database` are read.
  final BrainStorage storage;
  final PreflightPathGuard guard;

  String get _sep => Platform.pathSeparator;

  /// Runs the four checks for [transactionId]. Staging and snapshot are only
  /// evaluated when a valid restore record could be read; the live database
  /// check always runs (and uses the record, when there is one, for the
  /// recorded-name comparison). Nothing is modified.
  Future<PreflightFoundationReport> run(String transactionId) async {
    final tx = await checkTransactionMetadata(transactionId);
    final record = tx.record;
    final StagingFileCheck staging;
    final SafetySnapshotCheck snapshot;
    if (record == null) {
      staging = const StagingFileCheck.notEvaluated();
      snapshot = const SafetySnapshotCheck.notEvaluated();
    } else {
      staging = await checkStagingFile(record);
      snapshot = await checkSafetySnapshot(record);
    }
    final live = await identifyLiveDatabase(record: record);
    return PreflightFoundationReport(
      transactionId: transactionId,
      transaction: tx,
      staging: staging,
      snapshot: snapshot,
      liveDatabase: live,
    );
  }

  // ------------------------------------------------------------ A. transaction

  /// Transaction metadata (restore record) and consistency with the journal.
  Future<TransactionMetadataCheck> checkTransactionMetadata(
      String transactionId) async {
    try {
      if (!isValidRestoreIdentifier(transactionId)) {
        return const TransactionMetadataCheck.failed(
            PreflightFoundationCode.invalidTransactionId);
      }
      final dir = File(transactions.directoryFor(transactionId)!).absolute.path;
      final location = await guard.check(transactions.root.path, dir,
          expected: PreflightExpectedType.directory);
      if (location == PreflightPathVerdict.notFound) {
        return const TransactionMetadataCheck.failed(
            PreflightFoundationCode.transactionMetadataMissing);
      }
      if (location != PreflightPathVerdict.ok) {
        return const TransactionMetadataCheck.failed(
            PreflightFoundationCode.transactionPathUnsafe);
      }

      final read = await transactions.read(transactionId);
      final record = read.record;
      if (record == null) {
        switch (read.state) {
          case RestoreTransactionState.invalidId:
            return const TransactionMetadataCheck.failed(
                PreflightFoundationCode.invalidTransactionId);
          case RestoreTransactionState.notFound:
            return const TransactionMetadataCheck.failed(
                PreflightFoundationCode.transactionMetadataMissing);
          default:
            return const TransactionMetadataCheck.failed(
                PreflightFoundationCode.transactionMetadataInvalid);
        }
      }
      if (record.problem != null || record.transactionId != transactionId) {
        return const TransactionMetadataCheck.failed(
            PreflightFoundationCode.transactionMetadataInvalid);
      }

      final tempPresent = await journals.hasIncompleteTemp(transactionId);
      final journal = await journals.read(transactionId);
      if (!journal.isOk) {
        switch (journal.code!) {
          case ActivationJournalStoreCode.journalNotFound:
            // No journal yet: a freshly prepared transaction. Allowed.
            return TransactionMetadataCheck.passed(
                record: record,
                journalPresent: false,
                journalTempPresent: tempPresent);
          case ActivationJournalStoreCode.unsafeLocation:
            return TransactionMetadataCheck.failed(
                PreflightFoundationCode.journalPathUnsafe,
                record: record,
                journalTempPresent: tempPresent);
          case ActivationJournalStoreCode.journalMalformed:
          case ActivationJournalStoreCode.journalUnsupportedVersion:
            return TransactionMetadataCheck.failed(
                PreflightFoundationCode.journalInvalid,
                record: record,
                journalPresent: true,
                journalTempPresent: tempPresent);
          case ActivationJournalStoreCode.journalTransactionMismatch:
          case ActivationJournalStoreCode.journalRecordMismatch:
            return TransactionMetadataCheck.failed(
                PreflightFoundationCode.journalInconsistent,
                record: record,
                journalPresent: true,
                journalTempPresent: tempPresent);
          default:
            // Record/transaction/snapshot problems seen by the journal store.
            return TransactionMetadataCheck.failed(
                PreflightFoundationCode.transactionMetadataInvalid,
                journalTempPresent: tempPresent);
        }
      }

      final state = journal.journal!.state;
      final PreflightFoundationCode? blocked;
      switch (state) {
        case ActivationJournalState.prepared:
          blocked = null;
        case ActivationJournalState.activated:
          blocked = PreflightFoundationCode.transactionCompleted;
        case ActivationJournalState.rolledBack:
        case ActivationJournalState.rollbackFailed:
          blocked = PreflightFoundationCode.transactionClosed;
        case ActivationJournalState.activationStarted:
        case ActivationJournalState.verificationFailed:
        case ActivationJournalState.rollbackStarted:
          blocked = PreflightFoundationCode.transactionStateNotPermitted;
      }
      if (blocked != null) {
        return TransactionMetadataCheck.failed(blocked,
            record: record,
            journalPresent: true,
            journalState: state,
            journalTempPresent: tempPresent);
      }
      return TransactionMetadataCheck.passed(
          record: record,
          journalPresent: true,
          journalState: state,
          journalTempPresent: tempPresent);
    } catch (_) {
      return const TransactionMetadataCheck.failed(
          PreflightFoundationCode.internalError);
    }
  }

  // --------------------------------------------------------------- B. staging

  /// The staged database file of [record]'s staging session. [candidatePath]
  /// (for example a path a caller was handed) is validated against the
  /// approved staging directory and must be EXACTLY
  /// `<stagingRoot>/staged-<session>/brain-staged.sqlite`; by default that
  /// path is derived from the record. The file is only opened for reading
  /// (16 bytes) and its `staging-session.json` is only read.
  Future<StagingFileCheck> checkStagingFile(
    RestoreTransactionRecord record, {
    String? candidatePath,
  }) async {
    try {
      final sessionId = record.stagingSessionId;
      if (!isValidRestoreIdentifier(sessionId)) {
        return const StagingFileCheck.failed(
            PreflightFoundationCode.stagingSessionInvalid);
      }
      final rootSegs = guard.rootSegments(stagingRoot.path);
      if (rootSegs == null) {
        return const StagingFileCheck.failed(
            PreflightFoundationCode.stagingPathUnauthorized);
      }
      final root = Directory(stagingRoot.path).absolute.path;
      final sessionDir = '${_trim(root)}$_sep$kStagedPrefix$sessionId';
      final expected = '$sessionDir$_sep$kStagedDatabaseFileName';
      final candidate = candidatePath ?? expected;

      // Approved-directory validation first (traversal, outside, links).
      final lexical = guard.checkLexical(stagingRoot.path, candidate);
      if (lexical != PreflightPathVerdict.ok) {
        return const StagingFileCheck.failed(
            PreflightFoundationCode.stagingPathUnauthorized);
      }
      final candSegs = guard.split(candidate).segments!;
      final expectedSegs = guard.split(expected).segments!;
      if (candSegs.length != expectedSegs.length ||
          !_sameSegments(candSegs, expectedSegs)) {
        return const StagingFileCheck.failed(
            PreflightFoundationCode.stagingPathUnauthorized);
      }
      final verdict = await guard.check(stagingRoot.path, expected,
          expected: PreflightExpectedType.file);
      switch (verdict) {
        case PreflightPathVerdict.ok:
          break;
        case PreflightPathVerdict.notFound:
          return const StagingFileCheck.failed(
              PreflightFoundationCode.stagedFileMissing);
        case PreflightPathVerdict.wrongType:
          return const StagingFileCheck.failed(
              PreflightFoundationCode.stagedFileNotRegular);
        default:
          return const StagingFileCheck.failed(
              PreflightFoundationCode.stagingPathUnauthorized);
      }

      if (!_canRead(expected)) {
        return const StagingFileCheck.failed(
            PreflightFoundationCode.stagedFileUnreadable);
      }
      final size = await File(expected).length();

      // Existing staging metadata (read only).
      final metaPath = '$sessionDir$_sep$kStagingSessionFileName';
      final metaVerdict = await guard.check(stagingRoot.path, metaPath,
          expected: PreflightExpectedType.file);
      switch (metaVerdict) {
        case PreflightPathVerdict.ok:
          break;
        case PreflightPathVerdict.notFound:
          return const StagingFileCheck.failed(
              PreflightFoundationCode.stagingMetadataMissing);
        case PreflightPathVerdict.wrongType:
          return const StagingFileCheck.failed(
              PreflightFoundationCode.stagingMetadataInvalid);
        default:
          return const StagingFileCheck.failed(
              PreflightFoundationCode.stagingPathUnauthorized);
      }
      final StagedBackup? meta;
      try {
        meta = StagedBackup.fromJson(await _readJson(metaPath), sessionDir);
      } catch (_) {
        return const StagingFileCheck.failed(
            PreflightFoundationCode.stagingMetadataInvalid);
      }
      if (meta == null) {
        return const StagingFileCheck.failed(
            PreflightFoundationCode.stagingMetadataInvalid);
      }
      if (meta.sessionId != sessionId || meta.databaseSizeBytes != size) {
        return const StagingFileCheck.failed(
            PreflightFoundationCode.stagingMetadataMismatch);
      }
      return StagingFileCheck.passed(
          stagedDatabasePath: expected, stagedSizeBytes: size);
    } catch (_) {
      return const StagingFileCheck.failed(PreflightFoundationCode.internalError);
    }
  }

  // -------------------------------------------------------------- C. snapshot

  /// The safety snapshot of [record]'s transaction: location inside the
  /// approved snapshot directory, existence, metadata, and that the metadata
  /// belongs to THIS transaction (id, staging session, size, live file name).
  /// The snapshot file is not opened, hashed or verified with SQLite (B2-2B).
  Future<SafetySnapshotCheck> checkSafetySnapshot(
      RestoreTransactionRecord record) async {
    try {
      final id = record.transactionId;
      if (!isValidRestoreIdentifier(id)) {
        return const SafetySnapshotCheck.failed(
            PreflightFoundationCode.snapshotMetadataInvalid);
      }
      final root = snapshots.snapshotRoot.path;
      // The record store and the snapshot engine must agree on the root.
      final a = guard.rootSegments(root);
      final b = guard.rootSegments(transactions.root.path);
      if (a == null || b == null || !_sameSegments(a, b)) {
        return const SafetySnapshotCheck.failed(
            PreflightFoundationCode.snapshotPathUnauthorized);
      }
      final base = Directory(root).absolute.path;
      final dir = '${_trim(base)}$_sep$kTransactionPrefix$id';
      final snapFile = '$dir$_sep$kLiveSnapshotFileName';
      final metaFile = '$dir$_sep$kLiveSnapshotMetadataFileName';

      final dirVerdict = await guard.check(root, dir,
          expected: PreflightExpectedType.directory);
      if (dirVerdict == PreflightPathVerdict.notFound) {
        return const SafetySnapshotCheck.failed(
            PreflightFoundationCode.snapshotMissing);
      }
      if (dirVerdict != PreflightPathVerdict.ok) {
        return const SafetySnapshotCheck.failed(
            PreflightFoundationCode.snapshotPathUnauthorized);
      }
      final fileVerdict = await guard.check(root, snapFile,
          expected: PreflightExpectedType.file);
      switch (fileVerdict) {
        case PreflightPathVerdict.ok:
          break;
        case PreflightPathVerdict.notFound:
          return const SafetySnapshotCheck.failed(
              PreflightFoundationCode.snapshotMissing);
        case PreflightPathVerdict.wrongType:
          return const SafetySnapshotCheck.failed(
              PreflightFoundationCode.snapshotFileInvalid);
        default:
          return const SafetySnapshotCheck.failed(
              PreflightFoundationCode.snapshotPathUnauthorized);
      }
      final metaVerdict = await guard.check(root, metaFile,
          expected: PreflightExpectedType.file);
      switch (metaVerdict) {
        case PreflightPathVerdict.ok:
          break;
        case PreflightPathVerdict.notFound:
          return const SafetySnapshotCheck.failed(
              PreflightFoundationCode.snapshotMetadataMissing);
        case PreflightPathVerdict.wrongType:
          return const SafetySnapshotCheck.failed(
              PreflightFoundationCode.snapshotMetadataInvalid);
        default:
          return const SafetySnapshotCheck.failed(
              PreflightFoundationCode.snapshotPathUnauthorized);
      }

      // Peek at the declared transaction id so a snapshot that names another
      // transaction is reported as such (the strict parse below would only
      // say "invalid").
      final Object? raw;
      try {
        raw = await _readJson(metaFile);
      } catch (_) {
        return const SafetySnapshotCheck.failed(
            PreflightFoundationCode.snapshotMetadataInvalid);
      }
      if (raw is Map<String, dynamic>) {
        final declared = raw['transactionId'];
        if (declared is String && declared != id) {
          return const SafetySnapshotCheck.failed(
              PreflightFoundationCode.snapshotTransactionMismatch);
        }
      }
      final found = await snapshots.findSnapshot(id);
      if (found == null) {
        return const SafetySnapshotCheck.failed(
            PreflightFoundationCode.snapshotMetadataInvalid);
      }
      if (found.transactionId != id) {
        return const SafetySnapshotCheck.failed(
            PreflightFoundationCode.snapshotTransactionMismatch);
      }
      if (found.stagingSessionId != record.stagingSessionId) {
        return const SafetySnapshotCheck.failed(
            PreflightFoundationCode.snapshotSessionMismatch);
      }
      if (found.sizeBytes != record.snapshotSizeBytes ||
          found.liveDatabaseFileName != record.activeDatabaseFileName) {
        return const SafetySnapshotCheck.failed(
            PreflightFoundationCode.snapshotRecordMismatch);
      }
      return SafetySnapshotCheck.passed(
          snapshotPath: snapFile, snapshotSizeBytes: found.sizeBytes);
    } catch (_) {
      return const SafetySnapshotCheck.failed(
          PreflightFoundationCode.internalError);
    }
  }

  // ---------------------------------------------------------- D. live database

  /// Identifies the live database through [storage] (never opened by a new
  /// handle, never changed): storage ready, connection open and on the storage
  /// path, path a regular, un-linked file DIRECTLY inside the approved live
  /// directory and outside the staging and snapshot directories, readable,
  /// metadata read (size, modification time), and — when [record] is given —
  /// the file name still the recorded one. The path is read before and after
  /// and must not move.
  Future<LiveDatabaseCheck> identifyLiveDatabase({
    RestoreTransactionRecord? record,
  }) async {
    try {
      final before = storage.status;
      final path = before.databasePath;
      if (!before.isInitialized || path == null) {
        return const LiveDatabaseCheck.failed(
            PreflightFoundationCode.liveDatabaseUnavailable);
      }
      final bool open;
      final String? connectionPath;
      try {
        final db = storage.database;
        open = db.isOpen;
        connectionPath = db.path;
      } catch (_) {
        return const LiveDatabaseCheck.failed(
            PreflightFoundationCode.liveDatabaseUnavailable);
      }
      if (!open || connectionPath == null || connectionPath != path) {
        return const LiveDatabaseCheck.failed(
            PreflightFoundationCode.liveDatabaseUnavailable);
      }

      final liveDir = snapshots.liveDatabaseDirectory.path;
      final lexical = guard.checkLexical(liveDir, path);
      if (lexical == PreflightPathVerdict.invalidPath ||
          lexical == PreflightPathVerdict.traversal) {
        return const LiveDatabaseCheck.failed(
            PreflightFoundationCode.liveDatabasePathInvalid);
      }
      if (lexical != PreflightPathVerdict.ok) {
        return const LiveDatabaseCheck.failed(
            PreflightFoundationCode.liveDatabasePathUnauthorized);
      }
      final rootSegs = guard.rootSegments(liveDir)!;
      final pathSegs = guard.split(path).segments!;
      if (pathSegs.length != rootSegs.length + 1) {
        // Must be a direct child of the live directory (same rule as A1).
        return const LiveDatabaseCheck.failed(
            PreflightFoundationCode.liveDatabasePathUnauthorized);
      }
      if (guard.checkLexical(stagingRoot.path, path) ==
              PreflightPathVerdict.ok ||
          guard.checkLexical(snapshots.snapshotRoot.path, path) ==
              PreflightPathVerdict.ok) {
        return const LiveDatabaseCheck.failed(
            PreflightFoundationCode.liveDatabasePathUnauthorized);
      }
      final verdict = await guard.check(liveDir, path,
          expected: PreflightExpectedType.file);
      switch (verdict) {
        case PreflightPathVerdict.ok:
          break;
        case PreflightPathVerdict.notFound:
          return const LiveDatabaseCheck.failed(
              PreflightFoundationCode.liveDatabaseMissing);
        case PreflightPathVerdict.wrongType:
          return const LiveDatabaseCheck.failed(
              PreflightFoundationCode.liveDatabasePathInvalid);
        default:
          return const LiveDatabaseCheck.failed(
              PreflightFoundationCode.liveDatabasePathUnauthorized);
      }
      if (!_canRead(path)) {
        return const LiveDatabaseCheck.failed(
            PreflightFoundationCode.liveDatabaseUnreadable);
      }

      final fileName = pathSegs.last;
      if (record != null && record.activeDatabaseFileName != fileName) {
        return const LiveDatabaseCheck.failed(
            PreflightFoundationCode.liveDatabaseChanged);
      }
      final stat = await File(path).stat();
      final after = storage.status;
      if (after.databasePath != path) {
        return const LiveDatabaseCheck.failed(
            PreflightFoundationCode.liveDatabaseChanged);
      }
      return LiveDatabaseCheck.passed(LiveDatabaseIdentification(
        path: path,
        fileName: fileName,
        sizeBytes: stat.size,
        modifiedAtUtc: stat.modified.toUtc().toIso8601String(),
      ));
    } catch (_) {
      return const LiveDatabaseCheck.failed(
          PreflightFoundationCode.internalError);
    }
  }

  // ---------------------------------------------------------------- internals

  /// Reads at most [kMaxPreflightMetadataBytes] of a JSON file (strict UTF-8).
  /// The caller has validated the path. Throws on any problem.
  Future<Object?> _readJson(String path) async {
    final f = File(path);
    final length = await f.length();
    if (length == 0 || length > kMaxPreflightMetadataBytes) {
      throw const FormatException('size');
    }
    return jsonDecode(utf8.decode(await f.readAsBytes()));
  }

  /// True when 16 bytes can be read (read-only open).
  bool _canRead(String path) {
    RandomAccessFile? raf;
    try {
      raf = File(path).openSync();
      return raf.readSync(16).length == 16;
    } catch (_) {
      return false;
    } finally {
      try {
        raf?.closeSync();
      } catch (_) {}
    }
  }

  static String _trim(String p) {
    var s = p;
    while (s.length > 1 && s.endsWith(Platform.pathSeparator)) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  static bool _sameSegments(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
