import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'backup_activation_journal.dart'
    show ActivationJournalState, parseActivationJournalTimestamp;
import 'backup_activation_journal_store.dart'
    show ActivationJournalStore, ActivationJournalStoreCode;
import 'backup_activation_readiness.dart' show ActivationReadiness;
import 'backup_live_snapshot.dart'
    show
        LiveDatabaseSnapshotEngine,
        isValidRestoreIdentifier,
        kLiveSnapshotFileName;
import 'backup_preflight_readiness.dart'
    show FreshPreflight, PreflightReadinessDecision;
import 'backup_restore_transaction.dart'
    show
        RestoreTransactionRecord,
        RestoreTransactionState,
        RestoreTransactionStore;
import 'backup_staging.dart' show StagedBackup, kStagedDatabaseFileName;

// Part 3C3-B3-A — Swap PREPARATION (plan only).
//
// SCOPE: turn ONE validated staged database plus its prepared restore
// transaction into an immutable, in-memory [PreparedSwapPlan] that a LATER
// part may execute. This file only READS. It does not move, copy, rename,
// replace, delete, open, close or activate any database file; it does not
// create the pending / retired files whose names it plans; it does not write
// the journal, the restore record or the readiness model; it does not roll
// back. `executed` and `activated` are `false` on every plan and result, and
// the live database is never touched (not even opened).
//
// REUSED, NOT DUPLICATED
//   * `FreshPreflight.run` (B2-2B)      — the complete read-only preflight;
//     its `PreflightReadinessDecision` / `ActivationReadiness` is the ONLY
//     readiness source. Nothing is re-verified here.
//   * `RestoreTransactionStore.read` (A2) — strict record reader.
//   * `ActivationJournalStore.read` (B1-B) — strict journal reader; the
//     journal must still be `prepared` (nothing started, nothing terminal).
//   * `StagedBackup` (3C2-B1)           — the validated staged database.
//   * `LiveDatabaseSnapshotEngine`      — only its `liveDatabaseDirectory`.
//   * `ActivationReadiness.matchesRestoreRecord` (B2-1).
//
// ORDER OF CHECKS (first failure wins, nothing throws):
//   1 transaction id  2 restore record  3 journal is `prepared`
//   4 fresh preflight is READY and its readiness matches the record
//   5 the staged session matches the record, the readiness and the file
//     on disk (name, regular file, no link, size)
//   6 the planned working names are plain file names and do not exist yet
//   7 build the plan.
//
// PRIVACY: identifiers, file names, paths, digests, sizes, schema versions
// and step labels only; never database content. Nothing is logged and the
// plan has no serialization (it is not persisted by this file).
//
// NOT DONE HERE: executing the plan (beyond the first step below),
// activation, journal transitions, rollback.
//
// Part 3C3-B3-B (bottom of this file) adds [SwapCopyEngine]: the FIRST
// execution step, `copyStagedToPending`.

/// Suffixes of the two working names the plan reserves next to the live
/// database. They are NAMES only: this file creates neither file.
const String kSwapPendingSuffix = 'pending';
const String kSwapRetiredSuffix = 'retired';

/// Stable, content-free reason a plan could not be prepared.
enum SwapPreparationCode {
  invalidTransactionId,

  /// No usable restore record (missing, malformed, wrong transaction, or the
  /// record itself is invalid).
  transactionRecordInvalid,

  /// The activation journal is missing or unreadable.
  journalUnavailable,

  /// The journal exists but is not `prepared` (activation already started,
  /// finished, or rolled back).
  journalNotPrepared,

  /// The fresh preflight did not return READY (any verdict but ready).
  preflightNotReady,

  /// The readiness model is missing, not ready, or does not describe the
  /// restore record.
  readinessMismatch,

  /// The staged session differs from the record / readiness (session id,
  /// digest, schema version, or file name).
  stagedSessionMismatch,

  /// The staged database file is missing, not a regular file, a link, or its
  /// size differs from the staged session.
  stagedFileInvalid,

  /// A planned working name is unusable or already exists on disk.
  workingNameUnavailable,

  /// An unexpected error. Never carries a message.
  internalError,
}

/// One action a LATER part would perform, in order. A label only: nothing in
/// this file performs it.
enum PlannedSwapStep {
  /// Copy the staged database to the planned pending name, in the live
  /// directory (so the final rename stays on one volume).
  copyStagedToPending,

  /// Verify the pending copy against the staged SHA-256.
  verifyPendingCopy,

  /// Rename the live database to the planned retired name.
  retireLiveDatabase,

  /// Rename the pending copy to the live database name.
  promotePending,

  /// Verify the promoted database (digest, integrity, schema version).
  verifyActivated,
}

/// The fixed order of [PlannedSwapStep]s of every plan.
const List<PlannedSwapStep> kPlannedSwapSteps = [
  PlannedSwapStep.copyStagedToPending,
  PlannedSwapStep.verifyPendingCopy,
  PlannedSwapStep.retireLiveDatabase,
  PlannedSwapStep.promotePending,
  PlannedSwapStep.verifyActivated,
];

/// Immutable description of a swap that is READY to be executed later.
/// Holds names, paths, digests, sizes and versions; never contents.
class PreparedSwapPlan {
  PreparedSwapPlan({
    required this.transactionId,
    required this.stagingSessionId,
    required this.activeDatabaseFileName,
    required this.activeSchemaVersion,
    required this.liveDatabasePath,
    required this.stagedDatabasePath,
    required this.stagedDatabaseSha256,
    required this.stagedDatabaseSizeBytes,
    required this.stagedSchemaVersion,
    required this.snapshotPath,
    required this.snapshotSha256,
    required this.pendingFileName,
    required this.pendingPath,
    required this.retiredFileName,
    required this.retiredPath,
    required this.readiness,
  }) : steps = List<PlannedSwapStep>.unmodifiable(kPlannedSwapSteps);

  final String transactionId;
  final String stagingSessionId;

  /// Live database: file name, schema version and where it is. The live file
  /// was not opened to build this plan.
  final String activeDatabaseFileName;
  final int activeSchemaVersion;
  final String liveDatabasePath;

  /// Staged database to be swapped in, with the digest and size it must keep.
  final String stagedDatabasePath;
  final String stagedDatabaseSha256;
  final int stagedDatabaseSizeBytes;
  final int stagedSchemaVersion;

  /// Safety snapshot that a later rollback would rely on.
  final String snapshotPath;
  final String snapshotSha256;

  /// Working names reserved in the live directory. Neither exists yet.
  final String pendingFileName;
  final String pendingPath;
  final String retiredFileName;
  final String retiredPath;

  /// The B2-1 readiness this plan was built from (ready, record-matching).
  final ActivationReadiness readiness;

  /// What a later part would do, in order. Never executed here.
  final List<PlannedSwapStep> steps;

  /// This file never executes a plan.
  bool get executed => false;

  /// This file never activates anything.
  bool get activated => false;
}

/// Outcome of [SwapPreparationEngine.prepare]. Never throws.
/// `plan` is non-null exactly when `code` is null.
class SwapPreparationResult {
  const SwapPreparationResult.prepared(PreparedSwapPlan this.plan)
      : code = null,
        preflight = null;
  const SwapPreparationResult.failed(SwapPreparationCode this.code,
      {this.preflight})
      : plan = null;

  final PreparedSwapPlan? plan;
  final SwapPreparationCode? code;

  /// Set when the failure came from the fresh preflight, so the caller can
  /// see which checks did not pass. Content-free.
  final PreflightReadinessDecision? preflight;

  bool get isPrepared => plan != null;
  bool get executed => false;
  bool get activated => false;
}

/// Builds a [PreparedSwapPlan]. Read-only and repeatable.
class SwapPreparationEngine {
  SwapPreparationEngine({
    required this.transactions,
    required this.journals,
    required this.snapshots,
    required this.preflight,
    this.runPreflight,
  });

  /// A2 store: strict record reader and safe transaction paths. Only read.
  final RestoreTransactionStore transactions;

  /// B1-B store: strict journal reader. Only `read` is called.
  final ActivationJournalStore journals;

  /// A1 engine: only `liveDatabaseDirectory` is used.
  final LiveDatabaseSnapshotEngine snapshots;

  /// B2-2B complete fresh preflight. Run unchanged.
  final FreshPreflight preflight;

  /// Test seam: replaces `preflight.run`.
  final Future<PreflightReadinessDecision> Function(String transactionId)?
      runPreflight;

  String get _sep => Platform.pathSeparator;

  /// Prepares the swap of the validated [staged] database for
  /// [transactionId]. Changes nothing on disk; nothing is activated.
  Future<SwapPreparationResult> prepare({
    required String transactionId,
    required StagedBackup staged,
  }) async {
    try {
      // 1. identifier
      if (!isValidRestoreIdentifier(transactionId)) {
        return const SwapPreparationResult.failed(
            SwapPreparationCode.invalidTransactionId);
      }

      // 2. restore record (strict read)
      final read = await transactions.read(transactionId);
      final record = read.record;
      if (read.state != RestoreTransactionState.valid ||
          record == null ||
          record.problem != null ||
          record.transactionId != transactionId) {
        return const SwapPreparationResult.failed(
            SwapPreparationCode.transactionRecordInvalid);
      }

      // 3. journal must exist and still be `prepared`
      final journal = await journals.read(transactionId);
      if (journal.journal == null) {
        return SwapPreparationResult.failed(
            journal.code == ActivationJournalStoreCode.invalidTransactionId
                ? SwapPreparationCode.invalidTransactionId
                : SwapPreparationCode.journalUnavailable);
      }
      if (journal.journal!.state != ActivationJournalState.prepared) {
        return const SwapPreparationResult.failed(
            SwapPreparationCode.journalNotPrepared);
      }

      // 4. fresh preflight must be READY and describe the record
      final decision = await (runPreflight ?? preflight.run)(transactionId);
      if (!decision.isReady) {
        return SwapPreparationResult.failed(
            SwapPreparationCode.preflightNotReady,
            preflight: decision);
      }
      final readiness = decision.readiness;
      if (readiness == null ||
          !readiness.isReady ||
          readiness.transactionId != transactionId ||
          !readiness.matchesRestoreRecord(record)) {
        return SwapPreparationResult.failed(
            SwapPreparationCode.readinessMismatch,
            preflight: decision);
      }

      // 5. staged session and staged file
      if (!_stagedMatches(staged, record, readiness)) {
        return const SwapPreparationResult.failed(
            SwapPreparationCode.stagedSessionMismatch);
      }
      if (!await _stagedFileIsValid(staged)) {
        return const SwapPreparationResult.failed(
            SwapPreparationCode.stagedFileInvalid);
      }

      // 6. planned working names
      final live = record.activeDatabaseFileName;
      final pending = '$live.restore-$transactionId.$kSwapPendingSuffix';
      final retired = '$live.restore-$transactionId.$kSwapRetiredSuffix';
      if (!_isPlainFileName(pending) ||
          !_isPlainFileName(retired) ||
          pending == retired ||
          pending == live ||
          retired == live) {
        return const SwapPreparationResult.failed(
            SwapPreparationCode.workingNameUnavailable);
      }
      final liveDir = snapshots.liveDatabaseDirectory.path;
      final pendingPath = '$liveDir$_sep$pending';
      final retiredPath = '$liveDir$_sep$retired';
      if (await _exists(pendingPath) || await _exists(retiredPath)) {
        return const SwapPreparationResult.failed(
            SwapPreparationCode.workingNameUnavailable);
      }

      // 7. the plan (data only)
      final txnDir = transactions.directoryFor(transactionId);
      if (txnDir == null) {
        return const SwapPreparationResult.failed(
            SwapPreparationCode.invalidTransactionId);
      }
      return SwapPreparationResult.prepared(PreparedSwapPlan(
        transactionId: transactionId,
        stagingSessionId: record.stagingSessionId,
        activeDatabaseFileName: live,
        activeSchemaVersion: record.activeDatabaseSchemaVersion,
        liveDatabasePath: '$liveDir$_sep$live',
        stagedDatabasePath: staged.databasePath,
        stagedDatabaseSha256: record.stagedDatabaseSha256,
        stagedDatabaseSizeBytes: staged.databaseSizeBytes,
        stagedSchemaVersion: record.stagedSchemaVersion,
        snapshotPath: '$txnDir$_sep$kLiveSnapshotFileName',
        snapshotSha256: record.snapshotSha256,
        pendingFileName: pending,
        pendingPath: pendingPath,
        retiredFileName: retired,
        retiredPath: retiredPath,
        readiness: readiness,
      ));
    } catch (_) {
      return const SwapPreparationResult.failed(
          SwapPreparationCode.internalError);
    }
  }

  /// The staged session must be the one the record and readiness describe.
  bool _stagedMatches(StagedBackup staged, RestoreTransactionRecord record,
          ActivationReadiness readiness) =>
      staged.sessionId == record.stagingSessionId &&
      staged.databaseSha256 == record.stagedDatabaseSha256 &&
      staged.databaseSha256 == readiness.stagedDatabaseSha256 &&
      staged.sourceSchemaVersion == record.stagedSchemaVersion &&
      readiness.stagedDatabaseFileName == kStagedDatabaseFileName &&
      _baseName(staged.databasePath) == kStagedDatabaseFileName &&
      staged.databaseSizeBytes >= 0;

  /// Read-only: a regular file (never a link) with the recorded size.
  Future<bool> _stagedFileIsValid(StagedBackup staged) async {
    try {
      final path = staged.databasePath;
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      return await File(path).length() == staged.databaseSizeBytes;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _exists(String path) async =>
      await FileSystemEntity.type(path, followLinks: false) !=
      FileSystemEntityType.notFound;

  String _baseName(String path) {
    final i = path.lastIndexOf(RegExp(r'[/\\]'));
    return i < 0 ? path : path.substring(i + 1);
  }

  // Same rule as the readiness / record file-name checks (private there).
  static bool _isPlainFileName(String s) =>
      s.isNotEmpty &&
      s.length <= 255 &&
      s != '.' &&
      s != '..' &&
      !s.contains('/') &&
      !s.contains('\\') &&
      !s.contains('\u0000');
}

// ===========================================================================
// Part 3C3-B3-B — FIRST execution step: copy the staged database to the
// planned pending path and verify the copy.
//
// SCOPE: ONLY `PlannedSwapStep.copyStagedToPending` and its verification
// (`verifyPendingCopy`). The live database is NEVER opened, read, renamed,
// replaced or deleted; the retired path is never created; nothing is
// promoted or activated; the journal and records are not written.
//
// SAFETY
//   * An existing pending entry of ANY kind (file, directory, link) is
//     rejected and left untouched; it is never overwritten or deleted.
//   * The pending file is created with an EXCLUSIVE create, so a file that
//     appears between the check and the create is also never overwritten.
//   * The copy streams the staged file (no whole-file read into memory).
//   * The copy is verified by size first, then SHA-256, against the PLAN.
//   * On any failure AFTER this operation created the pending file, ONLY
//     that file is deleted. A pending file this operation did not create is
//     never deleted.
//   * Results carry codes and booleans only: no contents, digests of user
//     data, paths or exception text.
// ===========================================================================

/// Stable, content-free outcome code of [SwapCopyEngine.copyStagedToPending].
enum SwapCopyCode {
  /// The copy exists at the pending path and matches the plan.
  success,

  /// The plan is internally inconsistent or unsafe (names, paths, digest).
  planInvalid,

  /// The staged source is missing, not a regular file, or a link.
  stagedSourceInvalid,

  /// The pending directory is missing or not a real directory.
  pendingDirectoryInvalid,

  /// Something already exists at the pending path. Left untouched.
  pendingAlreadyExists,

  /// Creating or writing the pending file failed.
  copyFailed,

  /// The copy's size differs from the plan.
  sizeMismatch,

  /// The copy's SHA-256 differs from the plan.
  hashMismatch,

  /// The copy could not be read back for verification.
  verificationFailed,

  /// An unexpected error.
  internalError,
}

/// Outcome of [SwapCopyEngine.copyStagedToPending]. Never throws.
class SwapCopyResult {
  const SwapCopyResult._(
    this.code, {
    this.pendingCreated = false,
    this.pendingRemoved = false,
    this.pendingCleanupFailed = false,
    this.copiedBytes,
  });

  final SwapCopyCode code;

  /// True when THIS operation created the pending file.
  final bool pendingCreated;

  /// True when this operation deleted its own incomplete pending file.
  final bool pendingRemoved;

  /// True when it tried to delete its own pending file and could not.
  final bool pendingCleanupFailed;

  /// Verified size on success; null otherwise.
  final int? copiedBytes;

  bool get isSuccess => code == SwapCopyCode.success;

  /// This operation never touches the live database.
  bool get liveDatabaseTouched => false;

  /// This operation never activates anything.
  bool get activated => false;
}

/// Executes the first step of a [PreparedSwapPlan].
class SwapCopyEngine {
  const SwapCopyEngine({this.copyBytes});

  /// Test seam for disk faults: how the bytes are written into the (already
  /// exclusively created) pending file. Default: streamed copy, flushed.
  final Future<void> Function(File source, File target)? copyBytes;

  static final RegExp _sha = RegExp(r'^[0-9a-f]{64}$');

  /// Copies `plan.stagedDatabasePath` to `plan.pendingPath` and verifies it.
  Future<SwapCopyResult> copyStagedToPending(PreparedSwapPlan plan) async {
    var created = false;
    final pendingPath = plan.pendingPath;
    try {
      if (!_planIsSafe(plan)) {
        return const SwapCopyResult._(SwapCopyCode.planInvalid);
      }

      // Staged source: a regular file, never a link.
      if (await FileSystemEntity.type(plan.stagedDatabasePath,
              followLinks: false) !=
          FileSystemEntityType.file) {
        return const SwapCopyResult._(SwapCopyCode.stagedSourceInvalid);
      }

      // Pending directory: a real directory, never a link.
      final parent = File(pendingPath).parent.path;
      if (await FileSystemEntity.type(parent, followLinks: false) !=
          FileSystemEntityType.directory) {
        return const SwapCopyResult._(SwapCopyCode.pendingDirectoryInvalid);
      }

      // Reject anything already at the pending path. Never overwrite.
      if (await FileSystemEntity.type(pendingPath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return const SwapCopyResult._(SwapCopyCode.pendingAlreadyExists);
      }

      // Exclusive create: fails if the name appeared in the meantime.
      final target = File(pendingPath);
      try {
        await target.create(exclusive: true);
      } on FileSystemException {
        // Not created by us (or not creatable): nothing of ours to remove.
        final now = await FileSystemEntity.type(pendingPath,
            followLinks: false);
        return SwapCopyResult._(now == FileSystemEntityType.notFound
            ? SwapCopyCode.copyFailed
            : SwapCopyCode.pendingAlreadyExists);
      }
      created = true;

      // Copy.
      try {
        await (copyBytes ?? _streamCopy)(File(plan.stagedDatabasePath), target);
      } catch (_) {
        return await _fail(SwapCopyCode.copyFailed, target);
      }

      // Verify: size first, then SHA-256, both against the PLAN.
      final int size;
      try {
        size = await target.length();
      } catch (_) {
        return await _fail(SwapCopyCode.verificationFailed, target);
      }
      if (size != plan.stagedDatabaseSizeBytes) {
        return await _fail(SwapCopyCode.sizeMismatch, target);
      }
      final String digest;
      try {
        digest = (await sha256.bind(target.openRead()).first).toString();
      } catch (_) {
        return await _fail(SwapCopyCode.verificationFailed, target);
      }
      if (digest != plan.stagedDatabaseSha256) {
        return await _fail(SwapCopyCode.hashMismatch, target);
      }

      return SwapCopyResult._(SwapCopyCode.success,
          pendingCreated: true, copiedBytes: size);
    } catch (_) {
      if (created) return await _fail(SwapCopyCode.internalError, File(pendingPath));
      return const SwapCopyResult._(SwapCopyCode.internalError);
    }
  }

  /// Removes ONLY the pending file this call created, then reports [code].
  Future<SwapCopyResult> _fail(SwapCopyCode code, File ours) async {
    var removed = false;
    var failed = false;
    try {
      if (await FileSystemEntity.type(ours.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await ours.delete();
      }
      removed = await FileSystemEntity.type(ours.path, followLinks: false) ==
          FileSystemEntityType.notFound;
      failed = !removed;
    } catch (_) {
      failed = true;
    }
    return SwapCopyResult._(code,
        pendingCreated: true,
        pendingRemoved: removed,
        pendingCleanupFailed: failed);
  }

  static Future<void> _streamCopy(File source, File target) async {
    final sink = target.openWrite();
    try {
      await sink.addStream(source.openRead());
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  /// The plan must be self-consistent and must not alias the live database.
  bool _planIsSafe(PreparedSwapPlan p) {
    if (!isValidRestoreIdentifier(p.transactionId) ||
        !_sha.hasMatch(p.stagedDatabaseSha256) ||
        p.stagedDatabaseSizeBytes < 0 ||
        p.executed ||
        p.activated ||
        !p.readiness.isReady) {
      return false;
    }
    final name = p.pendingFileName;
    if (!SwapPreparationEngine._isPlainFileName(name) ||
        name == p.activeDatabaseFileName ||
        name == p.retiredFileName ||
        !p.pendingPath.endsWith(name) ||
        p.pendingPath == p.liveDatabasePath ||
        p.pendingPath == p.retiredPath ||
        p.pendingPath == p.stagedDatabasePath ||
        p.pendingPath == p.snapshotPath ||
        p.stagedDatabasePath == p.liveDatabasePath) {
      return false;
    }
    // Pending must sit next to the live database (same directory).
    return File(p.pendingPath).parent.path ==
        File(p.liveDatabasePath).parent.path;
  }
}

// ===========================================================================
// Part 3C3-B4 — SECOND execution step: isolate (retire) the live database.
//
// SCOPE: ONLY `PlannedSwapStep.retireLiveDatabase`. The live database is
// moved to `plan.retiredPath` (same directory, so a same-volume rename, which
// is atomic where the platform supports it) and the moved file is verified
// against the size and SHA-256 the live file had BEFORE the move. The pending
// file and the staged database are never opened, modified or deleted;
// nothing is promoted or activated; the journal and records are not written.
//
// SAFETY
//   * Anything already at the retired path (file, directory, link) is
//     rejected and left untouched. Nothing is ever deleted or overwritten.
//   * The live file is only READ (size + SHA-256, streamed) before the move.
//   * If the move fails, the original live database is left where it is.
//   * If verification fails after the move, the moved file is renamed BACK to
//     the live path (never copied over anything, never deleted), only when
//     the live path is still free. [SwapRetireResult.liveRestored] and
//     [SwapRetireResult.liveMissing] report the outcome.
//   * Results carry codes and booleans only: no contents, paths or text.
//
// LIMIT: `File.rename` replaces an existing target on POSIX. The retired
// path is checked immediately before the move; a name created by another
// process within that instant cannot be excluded by the Dart IO API.
// ===========================================================================

/// Stable, content-free outcome code of [SwapRetireEngine.retireLiveDatabase].
enum SwapRetireCode {
  /// The live database now sits at the retired path and matches the original.
  success,

  /// The plan is inconsistent or unsafe (names, paths, flags).
  planInvalid,

  /// The live database is missing, not a regular file, or a link.
  liveDatabaseInvalid,

  /// The live directory is missing or not a real directory.
  liveDirectoryInvalid,

  /// Something already exists at the retired path. Left untouched.
  retiredAlreadyExists,

  /// The live database could not be read to record its size / SHA-256.
  liveUnreadable,

  /// The move failed. The original live database was not moved.
  moveFailed,

  /// The retired file is missing, not a regular file, or unreadable.
  verificationFailed,

  /// The retired file's size differs from the original live size.
  sizeMismatch,

  /// The retired file's SHA-256 differs from the original live SHA-256.
  hashMismatch,

  /// An unexpected error.
  internalError,
}

/// Outcome of [SwapRetireEngine.retireLiveDatabase]. Never throws.
class SwapRetireResult {
  const SwapRetireResult._(
    this.code, {
    this.moved = false,
    this.liveRestored = false,
    this.liveMissing = false,
    this.retiredBytes,
    this.retiredSha256,
    this.originalBytes,
    this.originalSha256,
  });

  final SwapRetireCode code;

  /// True when this operation moved the live file to the retired path.
  final bool moved;

  /// True when verification failed and the moved file was renamed back.
  final bool liveRestored;

  /// True when, at the end, no live database exists at the live path
  /// (the caller must treat this as an emergency: it sits at the retired
  /// path, or was lost by an external fault).
  final bool liveMissing;

  /// Verified size / digest of the retired file on success; null otherwise.
  final int? retiredBytes;
  final String? retiredSha256;

  /// Size / SHA-256 the live database had BEFORE it was moved, set whenever
  /// they were read (also on failures after that point). Null when the move
  /// was never reached. Used by [SwapIsolationRollbackHandler].
  final int? originalBytes;
  final String? originalSha256;

  bool get isSuccess => code == SwapRetireCode.success;

  /// This operation never activates anything.
  bool get activated => false;

  /// This operation never touches the pending or staged databases.
  bool get pendingOrStagedTouched => false;
}

/// Executes the `retireLiveDatabase` step of a [PreparedSwapPlan].
class SwapRetireEngine {
  const SwapRetireEngine({this.moveFile});

  /// Test seam for filesystem faults: how the live file is moved to the
  /// retired path. Default: `File(from).rename(to)`.
  final Future<void> Function(String from, String to)? moveFile;

  static final RegExp _sha = RegExp(r'^[0-9a-f]{64}$');

  Future<SwapRetireResult> retireLiveDatabase(PreparedSwapPlan plan) async {
    final livePath = plan.liveDatabasePath;
    final retiredPath = plan.retiredPath;
    var moved = false;
    int? origSize;
    String? origSha;
    try {
      if (!_planIsSafe(plan)) {
        return const SwapRetireResult._(SwapRetireCode.planInvalid);
      }

      final parent = File(livePath).parent.path;
      if (await FileSystemEntity.type(parent, followLinks: false) !=
          FileSystemEntityType.directory) {
        return const SwapRetireResult._(SwapRetireCode.liveDirectoryInvalid);
      }
      if (await FileSystemEntity.type(livePath, followLinks: false) !=
          FileSystemEntityType.file) {
        return const SwapRetireResult._(SwapRetireCode.liveDatabaseInvalid);
      }
      if (await FileSystemEntity.type(retiredPath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return const SwapRetireResult._(SwapRetireCode.retiredAlreadyExists);
      }

      // Record the original size and digest (read only, streamed).
      final int originalSize;
      final String originalSha;
      try {
        originalSize = await File(livePath).length();
        originalSha = await _digest(File(livePath));
        origSize = originalSize;
        origSha = originalSha;
      } catch (_) {
        return const SwapRetireResult._(SwapRetireCode.liveUnreadable);
      }

      // Last check right before the move, then the move itself.
      if (await FileSystemEntity.type(retiredPath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return const SwapRetireResult._(SwapRetireCode.retiredAlreadyExists);
      }
      try {
        await (moveFile ?? _rename)(livePath, retiredPath);
        moved = true;
      } catch (_) {
        // The original must still be in place; report if it is not.
        final liveStill = await _isFile(livePath);
        return SwapRetireResult._(SwapRetireCode.moveFailed,
            liveMissing: !liveStill,
            originalBytes: origSize,
            originalSha256: origSha);
      }

      // Verify the retired file against the ORIGINAL live size and digest.
      if (!await _isFile(retiredPath)) {
        return await _undo(SwapRetireCode.verificationFailed, plan,
            originalBytes: origSize, originalSha256: origSha);
      }
      final int size;
      try {
        size = await File(retiredPath).length();
      } catch (_) {
        return await _undo(SwapRetireCode.verificationFailed, plan,
            originalBytes: origSize, originalSha256: origSha);
      }
      if (size != originalSize) {
        return await _undo(SwapRetireCode.sizeMismatch, plan,
            originalBytes: origSize, originalSha256: origSha);
      }
      final String digest;
      try {
        digest = await _digest(File(retiredPath));
      } catch (_) {
        return await _undo(SwapRetireCode.verificationFailed, plan,
            originalBytes: origSize, originalSha256: origSha);
      }
      if (digest != originalSha) {
        return await _undo(SwapRetireCode.hashMismatch, plan,
            originalBytes: origSize, originalSha256: origSha);
      }

      return SwapRetireResult._(SwapRetireCode.success,
          moved: true,
          liveMissing: !await _isFile(livePath),
          retiredBytes: size,
          retiredSha256: digest,
          originalBytes: origSize,
          originalSha256: origSha);
    } catch (_) {
      if (moved) return await _undo(SwapRetireCode.internalError, plan,
            originalBytes: origSize, originalSha256: origSha);
      return const SwapRetireResult._(SwapRetireCode.internalError);
    }
  }

  /// Renames the moved file back to the live path. Never overwrites a file
  /// that is at the live path and never deletes anything.
  Future<SwapRetireResult> _undo(SwapRetireCode code, PreparedSwapPlan plan,
      {int? originalBytes, String? originalSha256}) async {
    var restored = false;
    try {
      if (await FileSystemEntity.type(plan.liveDatabasePath,
              followLinks: false) ==
          FileSystemEntityType.notFound) {
        await _rename(plan.retiredPath, plan.liveDatabasePath);
        restored = await _isFile(plan.liveDatabasePath);
      }
    } catch (_) {
      restored = false;
    }
    final liveMissing = !await _safeIsFile(plan.liveDatabasePath);
    return SwapRetireResult._(code,
        moved: true,
        liveRestored: restored,
        liveMissing: liveMissing,
        originalBytes: originalBytes,
        originalSha256: originalSha256);
  }

  Future<bool> _safeIsFile(String path) async {
    try {
      return await _isFile(path);
    } catch (_) {
      return false;
    }
  }

  Future<bool> _isFile(String path) async =>
      await FileSystemEntity.type(path, followLinks: false) ==
      FileSystemEntityType.file;

  static Future<void> _rename(String from, String to) async {
    await File(from).rename(to);
  }

  static Future<String> _digest(File f) async =>
      (await sha256.bind(f.openRead()).first).toString();

  /// The plan must be self-consistent; live, retired and the other files of
  /// the swap must be distinct, and retired must sit next to live.
  bool _planIsSafe(PreparedSwapPlan p) {
    if (!isValidRestoreIdentifier(p.transactionId) ||
        !_sha.hasMatch(p.stagedDatabaseSha256) ||
        p.executed ||
        p.activated ||
        !p.readiness.isReady) {
      return false;
    }
    final name = p.retiredFileName;
    if (!SwapPreparationEngine._isPlainFileName(name) ||
        !SwapPreparationEngine._isPlainFileName(p.activeDatabaseFileName) ||
        name == p.activeDatabaseFileName ||
        name == p.pendingFileName ||
        !p.retiredPath.endsWith(name) ||
        !p.liveDatabasePath.endsWith(p.activeDatabaseFileName) ||
        p.retiredPath == p.liveDatabasePath ||
        p.retiredPath == p.pendingPath ||
        p.retiredPath == p.stagedDatabasePath ||
        p.retiredPath == p.snapshotPath ||
        p.liveDatabasePath == p.pendingPath ||
        p.liveDatabasePath == p.stagedDatabasePath ||
        p.liveDatabasePath == p.snapshotPath) {
      return false;
    }
    return File(p.retiredPath).parent.path ==
        File(p.liveDatabasePath).parent.path;
  }
}

// ===========================================================================
// Part 3C3-B5 — THIRD execution step: promote the verified pending database
// to the live path (`PlannedSwapStep.promotePending`) and record the result
// in the existing activation journal.
//
// SCOPE: ONLY the promotion. The retired file, the staged database and the
// safety snapshot are never opened for writing, renamed or deleted. Nothing
// here deletes anything.
//
// PRECONDITIONS (checked in this order; failures before step 3 write nothing
// to the journal because nothing was attempted):
//   1 the isolation step reported success ([SwapRetireResult.isSuccess]) and
//     the retired file still exists with the size it was verified at;
//   2 the plan is self-consistent;
//   3 the journal exists, is valid and is `activationStarted` (the caller
//     writes that label BEFORE the live database is isolated).
// FROM HERE ON the live path is empty and recovery data is the retired file,
// so every failure is recorded as `verificationFailed` (which only allows a
// later rollback):
//   4 the live path is free (an existing live database is NEVER replaced);
//   5 pending is a regular file with the planned size and SHA-256;
//   6 rename pending -> live (atomic on one volume; free-path rechecked
//     immediately before);
//   7 the promoted live file is verified (size, SHA-256).
// Only then the journal is advanced to `activated`.
//
// FAILURE: nothing is deleted. If the promoted file fails verification it is
// renamed back to the pending path (only while that name is free) so the live
// path is empty again and the retired file is the recovery source.
//
// LIMITS: this verifies size and SHA-256 only. Integrity / schema verification
// of the promoted database is the later `verifyActivated` step, so `activated`
// here means "promoted and byte-identical to the verified pending file".
// `File.rename` replaces an existing target on POSIX; the live path is
// checked immediately before, but a file created by another process within
// that instant cannot be excluded by the Dart IO API.
// ===========================================================================

/// Stable, content-free outcome code of [SwapPromoteEngine.promotePendingToLive].
enum SwapPromoteCode {
  /// Promoted, verified, and the journal records `activated`.
  success,

  /// The isolation step did not succeed, or its retired file is gone/changed.
  retireNotCompleted,

  /// The plan is inconsistent or unsafe.
  planInvalid,

  /// The journal is missing/unreadable or not in `activationStarted`.
  journalNotReady,

  /// A live database (or anything else) already exists at the live path.
  liveAlreadyExists,

  /// The pending file is missing or not a regular file.
  pendingMissing,

  /// The pending file's size differs from the plan.
  pendingSizeMismatch,

  /// The pending file's SHA-256 differs from the plan.
  pendingHashMismatch,

  /// The pending file could not be read for verification.
  pendingUnreadable,

  /// The rename failed. Pending and retired are untouched.
  promotionFailed,

  /// The promoted live file is missing, unreadable, or has the wrong size.
  liveVerificationFailed,

  /// The promoted live file's SHA-256 differs from the plan.
  liveHashMismatch,

  /// The database was promoted and verified but the journal could not be
  /// updated to `activated`. The caller must reconcile (do not re-run).
  journalUpdateFailed,

  /// An unexpected error.
  internalError,
}

/// Outcome of [SwapPromoteEngine.promotePendingToLive]. Never throws.
class SwapPromoteResult {
  const SwapPromoteResult._(
    this.code, {
    this.promoted = false,
    this.promotionUndone = false,
    this.journalState,
    this.journalUpdated = false,
  });

  final SwapPromoteCode code;

  /// True when a verified database is at the live path now.
  final bool promoted;

  /// True when a promoted file failed verification and was renamed back to
  /// the pending path (live path empty again).
  final bool promotionUndone;

  /// Journal label after this call when the journal could be read; else null.
  final ActivationJournalState? journalState;

  /// True when this call wrote a new journal state.
  final bool journalUpdated;

  bool get isSuccess => code == SwapPromoteCode.success;

  /// This operation never deletes anything (retired included).
  bool get deletedAnything => false;
}

/// Executes the `promotePending` step of a [PreparedSwapPlan].
class SwapPromoteEngine {
  SwapPromoteEngine({
    required this.journals,
    this.promoteFile,
    this.clock,
  });

  /// B1-B journal store: only `read` and `advance` are used.
  final ActivationJournalStore journals;

  /// Test seam for filesystem faults. Default: `File(from).rename(to)`.
  final Future<void> Function(String from, String to)? promoteFile;

  /// Test seam for the journal timestamp. Default: `DateTime.now()`.
  final DateTime Function()? clock;

  static final RegExp _sha = RegExp(r'^[0-9a-f]{64}$');

  Future<SwapPromoteResult> promotePendingToLive(
    PreparedSwapPlan plan,
    SwapRetireResult retired,
  ) async {
    var attempted = false;
    try {
      // 1. isolation completed and recovery data still there
      if (!retired.isSuccess ||
          !retired.moved ||
          retired.retiredBytes == null) {
        return const SwapPromoteResult._(SwapPromoteCode.retireNotCompleted);
      }
      // 2. plan
      if (!_planIsSafe(plan)) {
        return const SwapPromoteResult._(SwapPromoteCode.planInvalid);
      }
      if (await FileSystemEntity.type(plan.retiredPath, followLinks: false) !=
              FileSystemEntityType.file ||
          await File(plan.retiredPath).length() != retired.retiredBytes) {
        return const SwapPromoteResult._(SwapPromoteCode.retireNotCompleted);
      }
      // 3. journal must be `activationStarted`
      final j = await journals.read(plan.transactionId);
      if (!j.isOk ||
          j.journal!.state != ActivationJournalState.activationStarted) {
        return SwapPromoteResult._(SwapPromoteCode.journalNotReady,
            journalState: j.state);
      }

      attempted = true;
      // 4. live path must be free
      if (await FileSystemEntity.type(plan.liveDatabasePath,
              followLinks: false) !=
          FileSystemEntityType.notFound) {
        return await _fail(plan, SwapPromoteCode.liveAlreadyExists);
      }

      // 5. pending verified against the plan
      if (await FileSystemEntity.type(plan.pendingPath, followLinks: false) !=
          FileSystemEntityType.file) {
        return await _fail(plan, SwapPromoteCode.pendingMissing);
      }
      try {
        if (await File(plan.pendingPath).length() !=
            plan.stagedDatabaseSizeBytes) {
          return await _fail(plan, SwapPromoteCode.pendingSizeMismatch);
        }
        if (await _digest(File(plan.pendingPath)) !=
            plan.stagedDatabaseSha256) {
          return await _fail(plan, SwapPromoteCode.pendingHashMismatch);
        }
      } catch (_) {
        return await _fail(plan, SwapPromoteCode.pendingUnreadable);
      }

      // 6. promote (never over an existing live path)
      if (await FileSystemEntity.type(plan.liveDatabasePath,
              followLinks: false) !=
          FileSystemEntityType.notFound) {
        return await _fail(plan, SwapPromoteCode.liveAlreadyExists);
      }
      try {
        await (promoteFile ?? _rename)(plan.pendingPath, plan.liveDatabasePath);
      } catch (_) {
        return await _fail(plan, SwapPromoteCode.promotionFailed);
      }

      // 7. verify the promoted live database
      try {
        if (await FileSystemEntity.type(plan.liveDatabasePath,
                followLinks: false) !=
            FileSystemEntityType.file) {
          return await _fail(plan, SwapPromoteCode.liveVerificationFailed);
        }
        if (await File(plan.liveDatabasePath).length() !=
            plan.stagedDatabaseSizeBytes) {
          return await _undoAndFail(
              plan, SwapPromoteCode.liveVerificationFailed);
        }
        if (await _digest(File(plan.liveDatabasePath)) !=
            plan.stagedDatabaseSha256) {
          return await _undoAndFail(plan, SwapPromoteCode.liveHashMismatch);
        }
      } catch (_) {
        return await _undoAndFail(
            plan, SwapPromoteCode.liveVerificationFailed);
      }

      // 8. journal: activationStarted -> activated
      final written =
          await _advance(plan, ActivationJournalState.activated);
      if (written == null) {
        return const SwapPromoteResult._(SwapPromoteCode.journalUpdateFailed,
            promoted: true);
      }
      return SwapPromoteResult._(SwapPromoteCode.success,
          promoted: true, journalState: written, journalUpdated: true);
    } catch (_) {
      if (attempted) return await _fail(plan, SwapPromoteCode.internalError);
      return const SwapPromoteResult._(SwapPromoteCode.internalError);
    }
  }

  /// Records `verificationFailed` (best effort) and reports [code]. Deletes
  /// nothing.
  Future<SwapPromoteResult> _fail(PreparedSwapPlan plan, SwapPromoteCode code,
      {bool undone = false}) async {
    ActivationJournalState? state;
    var updated = false;
    try {
      state = await _advance(plan, ActivationJournalState.verificationFailed);
      updated = state != null;
      state ??= (await journals.read(plan.transactionId)).state;
    } catch (_) {}
    return SwapPromoteResult._(code,
        promotionUndone: undone, journalState: state, journalUpdated: updated);
  }

  /// A promoted file failed verification: rename it back to the pending path
  /// (only while that name is free) so the live path is empty again.
  Future<SwapPromoteResult> _undoAndFail(
      PreparedSwapPlan plan, SwapPromoteCode code) async {
    var undone = false;
    try {
      if (await FileSystemEntity.type(plan.pendingPath, followLinks: false) ==
          FileSystemEntityType.notFound) {
        await _rename(plan.liveDatabasePath, plan.pendingPath);
        undone = await FileSystemEntity.type(plan.liveDatabasePath,
                followLinks: false) ==
            FileSystemEntityType.notFound;
      }
    } catch (_) {
      undone = false;
    }
    return await _fail(plan, code, undone: undone);
  }

  /// Advances the journal; the new state, or null when it could not be done.
  Future<ActivationJournalState?> _advance(
      PreparedSwapPlan plan, ActivationJournalState to) async {
    final current = await journals.read(plan.transactionId);
    if (!current.isOk) return null;
    var at = (clock ?? DateTime.now)().toUtc();
    final updated = parseActivationJournalTimestamp(current.journal!.updatedAt);
    if (updated != null && at.isBefore(updated)) at = updated;
    final r = await journals.advance(plan.transactionId, to,
        at: at.toIso8601String());
    return r.isOk ? r.state : null;
  }

  static Future<void> _rename(String from, String to) async {
    await File(from).rename(to);
  }

  static Future<String> _digest(File f) async =>
      (await sha256.bind(f.openRead()).first).toString();

  bool _planIsSafe(PreparedSwapPlan p) {
    if (!isValidRestoreIdentifier(p.transactionId) ||
        !_sha.hasMatch(p.stagedDatabaseSha256) ||
        p.stagedDatabaseSizeBytes < 0 ||
        p.executed ||
        p.activated ||
        !p.readiness.isReady) {
      return false;
    }
    final pendingName = p.pendingFileName;
    if (!SwapPreparationEngine._isPlainFileName(pendingName) ||
        !SwapPreparationEngine._isPlainFileName(p.activeDatabaseFileName) ||
        !SwapPreparationEngine._isPlainFileName(p.retiredFileName) ||
        pendingName == p.activeDatabaseFileName ||
        pendingName == p.retiredFileName ||
        !p.pendingPath.endsWith(pendingName) ||
        !p.liveDatabasePath.endsWith(p.activeDatabaseFileName) ||
        !p.retiredPath.endsWith(p.retiredFileName)) {
      return false;
    }
    final paths = {
      p.liveDatabasePath,
      p.pendingPath,
      p.retiredPath,
      p.stagedDatabasePath,
      p.snapshotPath,
    };
    if (paths.length != 5) return false;
    final dir = File(p.liveDatabasePath).parent.path;
    return File(p.pendingPath).parent.path == dir &&
        File(p.retiredPath).parent.path == dir;
  }
}

// ===========================================================================
// Part 3C3-B6 — SAFE ROLLBACK: restore the retired database to the live path.
//
// SCOPE: ONLY the rollback of a failed or incomplete activation. The pending
// file, the staged database, the safety snapshot and the retired file's
// content are never modified or deleted. Nothing here deletes anything.
//
// DETECTION (existing journal, B1-A/B1-B)
//   activationStarted  incomplete (crash / interrupted): moved to
//                      verificationFailed first (the graph requires it)
//   verificationFailed failed activation
//   rollbackStarted    interrupted rollback: RESUMED
//   rolledBack         already done: only verified, nothing written
//   prepared           nothing was started: nothing to roll back
//   activated          activation succeeded: refused
//   rollbackFailed     terminal in the journal model: refused
// `rollbackStarted` is written BEFORE any file is touched, so a crash is
// always detectable.
//
// EXPECTED FINGERPRINT: the journal does not carry the size / SHA-256 of the
// original live database, so the caller passes them (they are
// `SwapRetireResult.retiredBytes` / `retiredSha256` of the isolation step) and
// must pass the same values again when resuming after a restart.
//
// FILE LOGIC (idempotent; each call re-reads the disk)
//   live free,  retired file : verify retired (size, SHA-256) -> rename
//                              retired -> live (never over anything)
//   live file,  retired gone : an earlier attempt already renamed it: accept
//                              only if live matches the expected fingerprint
//   live file,  retired file : refused, nothing touched (live is never
//                              overwritten; retried after the caller moved
//                              the occupant away)
//   live free,  retired gone : recovery data missing -> rollbackFailed
// After the rename the live file is verified again; if it does not match, it
// is renamed back to the retired path (only while that name is free).
//
// JOURNAL RESULT: success -> `rolledBack`. Unrecoverable (retired missing /
// altered, restored file wrong) -> `rollbackFailed`. Retryable conditions
// (live occupied, rename or journal I/O failed) leave `rollbackStarted` so a
// repeat call can finish. If only the final journal write failed the files are
// already restored; the repeat call completes the journal.
//
// LIMIT: when the live path is occupied by a promoted database, this step
// does not move it away; that needs its own explicit operation.
// `File.rename` replaces an existing target on POSIX; the live path is
// checked immediately before, but a file created by another process within
// that instant cannot be excluded by the Dart IO API.
// ===========================================================================

/// Stable, content-free outcome code of [SwapRollbackEngine.rollback].
enum SwapRollbackCode {
  /// The retired database is the live database again, verified; journal
  /// records `rolledBack`.
  success,

  /// The journal already said `rolledBack`; the live file was verified.
  alreadyRolledBack,

  /// Journal is `prepared`: nothing was started, nothing to roll back.
  notRequired,

  /// Journal is `activated`: the activation succeeded; refused.
  activationSucceeded,

  /// The plan or the expected fingerprint is invalid.
  planInvalid,

  /// The journal is unreadable or in a terminal `rollbackFailed` state.
  journalNotReady,

  /// Something other than the original database occupies the live path.
  liveAlreadyExists,

  /// Neither a retired file nor an already restored live database exists.
  retiredMissing,
  retiredSizeMismatch,
  retiredHashMismatch,

  /// The retired file could not be read for verification.
  retiredUnreadable,

  /// The rename failed. Retired is untouched; retry is possible.
  restoreFailed,

  /// The restored live file is missing, unreadable or has the wrong size.
  liveVerificationFailed,

  /// The restored live file's SHA-256 differs from the expected one.
  liveHashMismatch,

  /// The journal could not be written. Files are as the code implies; a
  /// repeat call is safe.
  journalUpdateFailed,
  internalError,
}

/// Outcome of [SwapRollbackEngine.rollback]. Never throws.
class SwapRollbackResult {
  const SwapRollbackResult._(
    this.code, {
    this.restored = false,
    this.restoreUndone = false,
    this.journalState,
    this.journalUpdated = false,
  });

  final SwapRollbackCode code;

  /// True when a verified original database is at the live path now.
  final bool restored;

  /// True when a restored file failed verification and was renamed back to
  /// the retired path.
  final bool restoreUndone;

  /// Journal label after this call when it could be read; else null.
  final ActivationJournalState? journalState;

  /// True when this call wrote at least one new journal state.
  final bool journalUpdated;

  bool get isSuccess =>
      code == SwapRollbackCode.success ||
      code == SwapRollbackCode.alreadyRolledBack;

  /// This operation never deletes anything.
  bool get deletedAnything => false;

  /// This operation never touches the pending or staged databases.
  bool get pendingOrStagedTouched => false;
}

/// Rolls back a failed or incomplete swap of a [PreparedSwapPlan].
class SwapRollbackEngine {
  SwapRollbackEngine({
    required this.journals,
    this.restoreFile,
    this.clock,
  });

  /// B1-B journal store: only `read` and `advance` are used.
  final ActivationJournalStore journals;

  /// Test seam for filesystem faults. Default: `File(from).rename(to)`.
  final Future<void> Function(String from, String to)? restoreFile;

  /// Test seam for the journal timestamp. Default: `DateTime.now()`.
  final DateTime Function()? clock;

  static final RegExp _sha = RegExp(r'^[0-9a-f]{64}$');

  Future<SwapRollbackResult> rollback(
    PreparedSwapPlan plan, {
    required int expectedLiveBytes,
    required String expectedLiveSha256,
  }) async {
    var started = false;
    try {
      if (!_planIsSafe(plan) ||
          expectedLiveBytes < 0 ||
          !_sha.hasMatch(expectedLiveSha256)) {
        return const SwapRollbackResult._(SwapRollbackCode.planInvalid);
      }

      // 1. detect from the journal
      final j = await journals.read(plan.transactionId);
      if (!j.isOk) {
        return const SwapRollbackResult._(SwapRollbackCode.journalNotReady);
      }
      final state = j.journal!.state;
      switch (state) {
        case ActivationJournalState.prepared:
          return SwapRollbackResult._(SwapRollbackCode.notRequired,
              journalState: state);
        case ActivationJournalState.activated:
          return SwapRollbackResult._(SwapRollbackCode.activationSucceeded,
              journalState: state);
        case ActivationJournalState.rollbackFailed:
          return SwapRollbackResult._(SwapRollbackCode.journalNotReady,
              journalState: state);
        case ActivationJournalState.rolledBack:
          final ok = await _liveMatches(plan, expectedLiveBytes,
              expectedLiveSha256);
          return SwapRollbackResult._(
              ok
                  ? SwapRollbackCode.alreadyRolledBack
                  : SwapRollbackCode.liveVerificationFailed,
              restored: ok,
              journalState: state);
        case ActivationJournalState.activationStarted:
        case ActivationJournalState.verificationFailed:
        case ActivationJournalState.rollbackStarted:
          break;
      }

      // 2. journal first: rollbackStarted BEFORE any file is touched
      var wrote = false;
      if (state == ActivationJournalState.activationStarted) {
        if (await _advance(plan, ActivationJournalState.verificationFailed) ==
            null) {
          return const SwapRollbackResult._(
              SwapRollbackCode.journalUpdateFailed);
        }
        wrote = true;
      }
      if (state != ActivationJournalState.rollbackStarted) {
        if (await _advance(plan, ActivationJournalState.rollbackStarted) ==
            null) {
          return SwapRollbackResult._(SwapRollbackCode.journalUpdateFailed,
              journalUpdated: wrote);
        }
        wrote = true;
      }
      started = true;

      // 3. files (idempotent)
      final liveType =
          await FileSystemEntity.type(plan.liveDatabasePath, followLinks: false);
      final retiredType =
          await FileSystemEntity.type(plan.retiredPath, followLinks: false);
      final liveFree = liveType == FileSystemEntityType.notFound;
      final retiredFree = retiredType == FileSystemEntityType.notFound;

      if (!liveFree && retiredFree) {
        // Earlier attempt renamed already? Accept only the exact original.
        if (await _liveMatches(plan, expectedLiveBytes, expectedLiveSha256)) {
          return await _finish(plan, SwapRollbackCode.success,
              restored: true, wrote: wrote);
        }
        return await _finish(plan, SwapRollbackCode.retiredMissing,
            terminal: true, wrote: wrote);
      }
      if (!liveFree) {
        // Live occupied and retired still there: never overwrite.
        return await _finish(plan, SwapRollbackCode.liveAlreadyExists,
            wrote: wrote);
      }
      if (retiredFree) {
        return await _finish(plan, SwapRollbackCode.retiredMissing,
            terminal: true, wrote: wrote);
      }
      if (retiredType != FileSystemEntityType.file) {
        return await _finish(plan, SwapRollbackCode.retiredMissing,
            terminal: true, wrote: wrote);
      }

      // Verify the recovery file BEFORE moving it.
      try {
        if (await File(plan.retiredPath).length() != expectedLiveBytes) {
          return await _finish(plan, SwapRollbackCode.retiredSizeMismatch,
              terminal: true, wrote: wrote);
        }
        if (await _digest(File(plan.retiredPath)) != expectedLiveSha256) {
          return await _finish(plan, SwapRollbackCode.retiredHashMismatch,
              terminal: true, wrote: wrote);
        }
      } catch (_) {
        return await _finish(plan, SwapRollbackCode.retiredUnreadable,
            wrote: wrote);
      }

      // Restore (never over an existing live path).
      if (await FileSystemEntity.type(plan.liveDatabasePath,
              followLinks: false) !=
          FileSystemEntityType.notFound) {
        return await _finish(plan, SwapRollbackCode.liveAlreadyExists,
            wrote: wrote);
      }
      try {
        await (restoreFile ?? _rename)(plan.retiredPath, plan.liveDatabasePath);
      } catch (_) {
        return await _finish(plan, SwapRollbackCode.restoreFailed,
            wrote: wrote);
      }

      // Verify the restored database.
      try {
        if (await FileSystemEntity.type(plan.liveDatabasePath,
                followLinks: false) !=
            FileSystemEntityType.file) {
          return await _finish(plan, SwapRollbackCode.liveVerificationFailed,
              terminal: true, wrote: wrote);
        }
        if (await File(plan.liveDatabasePath).length() != expectedLiveBytes) {
          return await _undoAndFinish(
              plan, SwapRollbackCode.liveVerificationFailed, wrote);
        }
        if (await _digest(File(plan.liveDatabasePath)) !=
            expectedLiveSha256) {
          return await _undoAndFinish(
              plan, SwapRollbackCode.liveHashMismatch, wrote);
        }
      } catch (_) {
        return await _undoAndFinish(
            plan, SwapRollbackCode.liveVerificationFailed, wrote);
      }

      return await _finish(plan, SwapRollbackCode.success,
          restored: true, wrote: wrote);
    } catch (_) {
      if (started) {
        return await _finish(plan, SwapRollbackCode.internalError,
            wrote: true);
      }
      return const SwapRollbackResult._(SwapRollbackCode.internalError);
    }
  }

  /// Records the outcome in the journal and builds the result.
  /// success -> `rolledBack`; [terminal] -> `rollbackFailed`; otherwise the
  /// journal stays `rollbackStarted` so the call can be repeated.
  Future<SwapRollbackResult> _finish(
    PreparedSwapPlan plan,
    SwapRollbackCode code, {
    bool restored = false,
    bool terminal = false,
    bool undone = false,
    required bool wrote,
  }) async {
    ActivationJournalState? state;
    var updated = wrote;
    var resultCode = code;
    try {
      if (code == SwapRollbackCode.success) {
        state = await _advance(plan, ActivationJournalState.rolledBack);
        if (state == null) {
          resultCode = SwapRollbackCode.journalUpdateFailed;
        } else {
          updated = true;
        }
      } else if (terminal) {
        state = await _advance(plan, ActivationJournalState.rollbackFailed);
        if (state != null) updated = true;
      }
      state ??= (await journals.read(plan.transactionId)).state;
    } catch (_) {}
    return SwapRollbackResult._(resultCode,
        restored: restored,
        restoreUndone: undone,
        journalState: state,
        journalUpdated: updated);
  }

  /// The restored file failed verification: rename it back to the retired
  /// path (only while that name is free); never delete it.
  Future<SwapRollbackResult> _undoAndFinish(
      PreparedSwapPlan plan, SwapRollbackCode code, bool wrote) async {
    var undone = false;
    try {
      if (await FileSystemEntity.type(plan.retiredPath, followLinks: false) ==
          FileSystemEntityType.notFound) {
        await _rename(plan.liveDatabasePath, plan.retiredPath);
        undone = await FileSystemEntity.type(plan.liveDatabasePath,
                followLinks: false) ==
            FileSystemEntityType.notFound;
      }
    } catch (_) {
      undone = false;
    }
    return await _finish(plan, code,
        terminal: true, undone: undone, wrote: wrote);
  }

  Future<bool> _liveMatches(
      PreparedSwapPlan plan, int bytes, String sha) async {
    try {
      if (await FileSystemEntity.type(plan.liveDatabasePath,
              followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      final f = File(plan.liveDatabasePath);
      return await f.length() == bytes && await _digest(f) == sha;
    } catch (_) {
      return false;
    }
  }

  Future<ActivationJournalState?> _advance(
      PreparedSwapPlan plan, ActivationJournalState to) async {
    final current = await journals.read(plan.transactionId);
    if (!current.isOk) return null;
    var at = (clock ?? DateTime.now)().toUtc();
    final updated = parseActivationJournalTimestamp(current.journal!.updatedAt);
    if (updated != null && at.isBefore(updated)) at = updated;
    final r = await journals.advance(plan.transactionId, to,
        at: at.toIso8601String());
    return r.isOk ? r.state : null;
  }

  static Future<void> _rename(String from, String to) async {
    await File(from).rename(to);
  }

  static Future<String> _digest(File f) async =>
      (await sha256.bind(f.openRead()).first).toString();

  bool _planIsSafe(PreparedSwapPlan p) {
    if (!isValidRestoreIdentifier(p.transactionId) ||
        !_sha.hasMatch(p.stagedDatabaseSha256) ||
        p.executed ||
        p.activated ||
        !p.readiness.isReady) {
      return false;
    }
    if (!SwapPreparationEngine._isPlainFileName(p.activeDatabaseFileName) ||
        !SwapPreparationEngine._isPlainFileName(p.pendingFileName) ||
        !SwapPreparationEngine._isPlainFileName(p.retiredFileName) ||
        p.retiredFileName == p.activeDatabaseFileName ||
        p.retiredFileName == p.pendingFileName ||
        !p.liveDatabasePath.endsWith(p.activeDatabaseFileName) ||
        !p.retiredPath.endsWith(p.retiredFileName)) {
      return false;
    }
    final paths = {
      p.liveDatabasePath,
      p.pendingPath,
      p.retiredPath,
      p.stagedDatabasePath,
      p.snapshotPath,
    };
    if (paths.length != 5) return false;
    final dir = File(p.liveDatabasePath).parent.path;
    return File(p.pendingPath).parent.path == dir &&
        File(p.retiredPath).parent.path == dir;
  }
}

// ===========================================================================
// Part 3C3-B7 — LIVE DATABASE ISOLATION ROLLBACK HANDLER.
//
// SCOPE: ONLY the recovery of a PARTIALLY failed isolation
// (`SwapRetireEngine.retireLiveDatabase`). Nothing is promoted or activated;
// the pending file, the staged database and the safety snapshot are never
// touched; nothing here deletes or overwrites anything.
//
// 1 DETECT. The isolation result is a partial failure when it did not
//   succeed AND the live database was moved, was restored by the isolation
//   step itself, or is missing from the live path
//   ([SwapRetireResult.moved] / `liveRestored` / `liveMissing`). A failure
//   before the move (live untouched) and a success are `notRequired`.
// 2 FINGERPRINT. The original size / SHA-256 come from the isolation result
//   (`originalBytes` / `originalSha256`) or, when it has none, from the
//   caller. When neither is available the restore is still performed, but
//   WITHOUT byte verification and reported as such
//   ([SwapIsolationRecoveryResult.fingerprintVerified] == false).
// 3 RESTORE. With a fingerprint the existing [SwapRollbackEngine] does the
//   work (journal first, verify the retired file, rename it back only onto a
//   free live path, verify again). Without one, the same journal order and
//   the same never-overwrite rename are used, minus the byte checks.
// 4 JOURNAL. The existing activation journal records the final result:
//   `rolledBack` on success, `rollbackFailed` when recovery data is gone or
//   altered, and `rollbackStarted` (retryable) for transient conditions.
//
// IDEMPOTENT: every call re-reads the disk and the journal, so a repeat call
// after a crash or a failed journal write is safe.
// ===========================================================================

/// Stable, content-free outcome code of [SwapIsolationRollbackHandler.recover].
enum SwapIsolationRecoveryCode {
  /// Isolation succeeded or never moved the live database: nothing to do.
  notRequired,

  /// The original database is the live database again, verified against its
  /// SHA-256 and size; the journal records `rolledBack`.
  recovered,

  /// The original database is the live database again but no fingerprint was
  /// available to verify it; the journal records `rolledBack`.
  recoveredUnverified,

  /// Recovery did not finish. See [SwapIsolationRecoveryResult.rollbackCode]
  /// and `journalState` (`rollbackStarted` means a repeat call may finish).
  failed,

  /// The plan, the fingerprint or the isolation result is invalid.
  planInvalid,

  /// The journal is unreadable, terminal, or its state forbids a rollback.
  journalNotReady,

  /// An unexpected error.
  internalError,
}

/// Outcome of [SwapIsolationRollbackHandler.recover]. Never throws.
class SwapIsolationRecoveryResult {
  const SwapIsolationRecoveryResult._(
    this.code, {
    this.partialFailureDetected = false,
    this.restored = false,
    this.fingerprintVerified = false,
    this.rollbackCode,
    this.journalState,
    this.journalUpdated = false,
  });

  final SwapIsolationRecoveryCode code;

  /// True when the isolation result was classified as a partial failure.
  final bool partialFailureDetected;

  /// True when the original database is at the live path now.
  final bool restored;

  /// True when the restored file matched the original size and SHA-256.
  final bool fingerprintVerified;

  /// Detail from the underlying rollback, when one ran.
  final SwapRollbackCode? rollbackCode;

  /// Journal label after this call when it could be read; else null.
  final ActivationJournalState? journalState;

  /// True when this call wrote at least one new journal state.
  final bool journalUpdated;

  bool get isSuccess =>
      code == SwapIsolationRecoveryCode.recovered ||
      code == SwapIsolationRecoveryCode.recoveredUnverified;

  /// This operation never deletes anything.
  bool get deletedAnything => false;

  /// This operation never touches the pending or staged databases.
  bool get pendingOrStagedTouched => false;
}

/// Detects a partially failed isolation and restores the original live
/// database, recording the result in the existing activation journal.
class SwapIsolationRollbackHandler {
  SwapIsolationRollbackHandler({
    required this.journals,
    this.restoreFile,
    this.clock,
  });

  /// B1-B journal store: only `read` and `advance` are used.
  final ActivationJournalStore journals;

  /// Test seam for filesystem faults. Default: `File(from).rename(to)`.
  final Future<void> Function(String from, String to)? restoreFile;

  /// Test seam for the journal timestamp. Default: `DateTime.now()`.
  final DateTime Function()? clock;

  static final RegExp _sha = RegExp(r'^[0-9a-f]{64}$');

  /// True when [r] is a partial isolation failure that needs recovery.
  static bool isPartialIsolationFailure(SwapRetireResult r) =>
      !r.isSuccess && (r.moved || r.liveRestored || r.liveMissing);

  Future<SwapIsolationRecoveryResult> recover(
    PreparedSwapPlan plan,
    SwapRetireResult retired, {
    int? expectedLiveBytes,
    String? expectedLiveSha256,
  }) async {
    try {
      // 1. detect
      if (!isPartialIsolationFailure(retired)) {
        return const SwapIsolationRecoveryResult._(
            SwapIsolationRecoveryCode.notRequired);
      }

      // 2. fingerprint: the isolation result wins; a conflicting caller value
      // is refused rather than guessed.
      final bytes = retired.originalBytes ?? expectedLiveBytes;
      final sha = retired.originalSha256 ?? expectedLiveSha256;
      if ((retired.originalBytes != null &&
              expectedLiveBytes != null &&
              retired.originalBytes != expectedLiveBytes) ||
          (retired.originalSha256 != null &&
              expectedLiveSha256 != null &&
              retired.originalSha256 != expectedLiveSha256) ||
          (bytes != null && bytes < 0) ||
          (sha != null && !_sha.hasMatch(sha)) ||
          (bytes == null) != (sha == null) ||
          !SwapRollbackEngine(journals: journals)._planIsSafe(plan)) {
        return const SwapIsolationRecoveryResult._(
            SwapIsolationRecoveryCode.planInvalid,
            partialFailureDetected: true);
      }

      // 3. verified restore through the existing rollback engine
      if (bytes != null && sha != null) {
        final r = await SwapRollbackEngine(
          journals: journals,
          restoreFile: restoreFile,
          clock: clock,
        ).rollback(plan, expectedLiveBytes: bytes, expectedLiveSha256: sha);
        return _fromRollback(r);
      }
      return await _recoverUnverified(plan);
    } catch (_) {
      return const SwapIsolationRecoveryResult._(
          SwapIsolationRecoveryCode.internalError,
          partialFailureDetected: true);
    }
  }

  SwapIsolationRecoveryResult _fromRollback(SwapRollbackResult r) {
    final SwapIsolationRecoveryCode code;
    if (r.isSuccess) {
      code = SwapIsolationRecoveryCode.recovered;
    } else if (r.code == SwapRollbackCode.notRequired) {
      code = SwapIsolationRecoveryCode.notRequired;
    } else if (r.code == SwapRollbackCode.planInvalid) {
      code = SwapIsolationRecoveryCode.planInvalid;
    } else if (r.code == SwapRollbackCode.journalNotReady ||
        r.code == SwapRollbackCode.activationSucceeded) {
      code = SwapIsolationRecoveryCode.journalNotReady;
    } else if (r.code == SwapRollbackCode.internalError &&
        r.journalState == null) {
      code = SwapIsolationRecoveryCode.internalError;
    } else {
      code = SwapIsolationRecoveryCode.failed;
    }
    return SwapIsolationRecoveryResult._(code,
        partialFailureDetected: true,
        restored: r.restored,
        fingerprintVerified: r.restored,
        rollbackCode: r.code,
        journalState: r.journalState,
        journalUpdated: r.journalUpdated);
  }

  /// No fingerprint: same journal order and never-overwrite rename as
  /// [SwapRollbackEngine], without the byte checks.
  Future<SwapIsolationRecoveryResult> _recoverUnverified(
      PreparedSwapPlan plan) async {
    var wrote = false;
    ActivationJournalState? state;

    SwapIsolationRecoveryResult out(SwapIsolationRecoveryCode code,
            {bool restored = false}) =>
        SwapIsolationRecoveryResult._(code,
            partialFailureDetected: true,
            restored: restored,
            journalState: state,
            journalUpdated: wrote);

    final j = await journals.read(plan.transactionId);
    if (!j.isOk) return out(SwapIsolationRecoveryCode.journalNotReady);
    final cur = j.journal!.state;
    state = cur;
    switch (cur) {
      case ActivationJournalState.prepared:
        return out(SwapIsolationRecoveryCode.notRequired);
      case ActivationJournalState.activated:
      case ActivationJournalState.rollbackFailed:
        return out(SwapIsolationRecoveryCode.journalNotReady);
      case ActivationJournalState.rolledBack:
        // Already recorded; only report whether a live file is there.
        final there = await _isFile(plan.liveDatabasePath);
        return out(
            there
                ? SwapIsolationRecoveryCode.recoveredUnverified
                : SwapIsolationRecoveryCode.failed,
            restored: there);
      case ActivationJournalState.activationStarted:
      case ActivationJournalState.verificationFailed:
      case ActivationJournalState.rollbackStarted:
        break;
    }

    // journal first: rollbackStarted BEFORE any file is touched
    if (cur == ActivationJournalState.activationStarted) {
      final s = await _advance(plan, ActivationJournalState.verificationFailed);
      if (s == null) return out(SwapIsolationRecoveryCode.failed);
      state = s;
      wrote = true;
    }
    if (cur != ActivationJournalState.rollbackStarted) {
      final s = await _advance(plan, ActivationJournalState.rollbackStarted);
      if (s == null) return out(SwapIsolationRecoveryCode.failed);
      state = s;
      wrote = true;
    }

    final liveType =
        await FileSystemEntity.type(plan.liveDatabasePath, followLinks: false);
    final retiredType =
        await FileSystemEntity.type(plan.retiredPath, followLinks: false);
    final liveFree = liveType == FileSystemEntityType.notFound;
    final retiredFree = retiredType == FileSystemEntityType.notFound;

    var restored = false;
    if (!liveFree && retiredFree) {
      // The isolation step already renamed it back.
      restored = liveType == FileSystemEntityType.file;
    } else if (!liveFree) {
      // Live occupied while the retired file exists: never overwrite;
      // stays `rollbackStarted` so a repeat call can finish.
      return out(SwapIsolationRecoveryCode.failed);
    } else if (retiredType != FileSystemEntityType.file) {
      // nothing (usable) to restore from: recorded as rollbackFailed below
    } else {
      try {
        if (await FileSystemEntity.type(plan.liveDatabasePath,
                followLinks: false) !=
            FileSystemEntityType.notFound) {
          return out(SwapIsolationRecoveryCode.failed);
        }
        await (restoreFile ?? _rename)(plan.retiredPath, plan.liveDatabasePath);
      } catch (_) {
        return out(SwapIsolationRecoveryCode.failed); // retryable
      }
      restored = await _isFile(plan.liveDatabasePath);
    }

    final s = await _advance(
        plan,
        restored
            ? ActivationJournalState.rolledBack
            : ActivationJournalState.rollbackFailed);
    if (s != null) {
      state = s;
      wrote = true;
    }
    if (restored && s != null) {
      return out(SwapIsolationRecoveryCode.recoveredUnverified,
          restored: true);
    }
    // Journal write failed (files are restored; a repeat call completes it),
    // or recovery data is gone.
    return SwapIsolationRecoveryResult._(SwapIsolationRecoveryCode.failed,
        partialFailureDetected: true,
        restored: restored,
        journalState: state,
        journalUpdated: wrote);
  }

  Future<bool> _isFile(String path) async =>
      await FileSystemEntity.type(path, followLinks: false) ==
      FileSystemEntityType.file;

  Future<ActivationJournalState?> _advance(
      PreparedSwapPlan plan, ActivationJournalState to) async {
    final current = await journals.read(plan.transactionId);
    if (!current.isOk) return null;
    var at = (clock ?? DateTime.now)().toUtc();
    final updated = parseActivationJournalTimestamp(current.journal!.updatedAt);
    if (updated != null && at.isBefore(updated)) at = updated;
    final r = await journals.advance(plan.transactionId, to,
        at: at.toIso8601String());
    return r.isOk ? r.state : null;
  }

  static Future<void> _rename(String from, String to) async {
    await File(from).rename(to);
  }
}
