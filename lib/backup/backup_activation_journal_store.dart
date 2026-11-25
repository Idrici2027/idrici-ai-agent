import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'backup_activation_journal.dart';
import 'backup_live_snapshot.dart'
    show
        LiveDatabaseSnapshotEngine,
        isValidRestoreIdentifier,
        kTransactionPrefix;
import 'backup_restore_transaction.dart'
    show RestoreTransactionRecord, RestoreTransactionState, RestoreTransactionStore;

/// Lock file inside an existing transaction directory (write exclusion across
/// processes). Never deleted.
const String kActivationJournalLockFileName = 'activation-journal.lock';

/// Migration-wide lock file, directly under the transactions root.
const String kMigrationOperationLockFileName = 'migration-operation.lock';
const int kJournalLockAttempts = 10;
const Duration kJournalLockRetryDelay = Duration(milliseconds: 20);

// Part 3C3-B1-B — PERSISTENT storage of the activation journal.
//
// SCOPE: save, read, inspect and advance (through the B1-A state machine) the
// journal of ONE existing restore transaction, in a SEPARATE file inside that
// transaction's directory. It does NOT activate, replace, rename, close or
// delete the live database, does not switch connections, does not restore the
// safety snapshot, does not execute a rollback and does not recover anything.
// A state such as `activated` is a LABEL written to a file, never an action.
// This file does not import BrainStorage / BrainDatabase / the preflight and
// has no API that deletes a journal, a record or a snapshot.
//
// LAYOUT (the directory is owned by the A1/A2 code; this file only adds one
// file to an EXISTING transaction directory):
//   <application support>/brain_restore_transactions/txn-<id>/
//       live-snapshot.sqlite      (A1, never touched here)
//       live-snapshot.json        (A1, never touched here)
//       restore-transaction.json  (A2, version 1, only READ here)
//       activation-journal.json   (this file; created atomically, replaced
//                                  atomically on each validated transition)
//       activation-journal.json.tmp (transient; only while a write runs, or
//                                  left behind by a crash)
//
// WRITE MECHANISM
//   create : tmp (exclusive) -> write + flush -> re-read tmp and compare ->
//            exclusive creation of the final name (fails if anything is
//            there) -> rename tmp over the placeholder -> read-back.
//   update : tmp (exclusive) -> write + flush -> re-read tmp and compare ->
//            compare the CURRENT file with the bytes the update was computed
//            from -> rename tmp over the journal (replace) -> read-back.
//   Success is reported only after the read-back parses, validates, agrees
//   with the restore record and equals the requested journal (state included).
//
// PRIVACY: the journal holds identifiers, state names, timestamps and two
// digests (B1-A). Nothing is logged; results carry stable codes, never paths
// or contents.

const String kActivationJournalFileName = 'activation-journal.json';
const String kActivationJournalTempSuffix = '.tmp';

/// Why a store operation was refused or failed. Stable; never carries content.
enum ActivationJournalStoreCode {
  invalidTransactionId,

  /// A link, a non-directory, or a directory that is not directly
  /// `<root>/txn-<id>` where a real one was required, or the journal path is a
  /// link / not a regular file.
  unsafeLocation,
  transactionNotFound,

  /// `restore-transaction.json` is missing, malformed, not version 1, or names
  /// another transaction; or the journal does not describe it.
  transactionRecordInvalid,

  /// Only when a snapshot engine was supplied: snapshot missing, altered or
  /// inconsistent with the record.
  snapshotInvalid,
  journalAlreadyExists,
  journalNotFound,

  /// Empty, oversized, undecodable, not strictly valid, or an invalid history.
  journalMalformed,
  journalUnsupportedVersion,

  /// The journal names another transaction than the directory it is in (or
  /// than the caller asked for).
  journalTransactionMismatch,

  /// The journal is valid but no longer describes the restore record
  /// (session or digests differ).
  journalRecordMismatch,

  /// A journal given to [ActivationJournalStore.createFrom] is not a fresh
  /// `prepared` journal.
  initialStateInvalid,
  invalidTransition,
  invalidTimestamp,

  /// The journal file changed between reading it and replacing it.
  concurrentModification,
  writeFailed,

  /// The file written could not be read back as exactly what was requested.
  verificationFailed,
  internalError,
}

/// Outcome of a store operation. Never throws. `journal` is non-null exactly
/// when `code` is null.
class ActivationJournalStoreResult {
  const ActivationJournalStoreResult.ok(ActivationJournal this.journal)
      : code = null,
        problem = null;
  const ActivationJournalStoreResult.failed(
    ActivationJournalStoreCode this.code, {
    this.problem,
  }) : journal = null;

  final ActivationJournal? journal;
  final ActivationJournalStoreCode? code;

  /// The B1-A validation problem behind a malformed/transition failure, if any.
  final ActivationJournalProblem? problem;

  bool get isOk => code == null;

  /// The journal state on success, null otherwise.
  ActivationJournalState? get state => journal?.state;

  /// This store only writes labels: it never executes activation or rollback.
  bool get executedActivationOrRollback => false;
}

/// Reads and writes `activation-journal.json` inside existing transaction
/// directories.
class ActivationJournalStore {
  ActivationJournalStore({
    required this.transactions,
    this.snapshots,
    this.writeTemp,
    this.afterWrite,
  });

  /// The A2 store: gives the root, the strict record reader and the safe
  /// path builder. It is only READ from; nothing of it is modified.
  final RestoreTransactionStore transactions;

  /// Optional. When given, every operation also verifies the safety snapshot
  /// of the transaction (existence, fresh verification, agreement with the
  /// record). It is never modified.
  final LiveDatabaseSnapshotEngine? snapshots;

  /// Test seam for disk faults: how the (already exclusively created)
  /// temporary file is written. Default: `writeAsString(flush: true)`.
  final Future<void> Function(File file, String text)? writeTemp;

  /// Test seam: called with the final journal file right after the rename and
  /// BEFORE the read-after-write verification (to prove that a file that is
  /// not what was requested is never reported as success).
  final Future<void> Function(File file)? afterWrite;

  Directory get root => transactions.root;

  String get _sep => Platform.pathSeparator;

  /// Per-journal queue, shared by EVERY store instance of this process (keyed
  /// by root path + transaction id), so two instances over the same root can
  /// no longer interleave their read-modify-write on one journal.
  static final Map<String, Future<void>> _tails = <String, Future<void>>{};

  /// `<root>/txn-<id>/activation-journal.json`; null when [transactionId] is
  /// not a valid identifier, so no traversal text can reach a path.
  String? journalPathFor(String transactionId) {
    final d = transactions.directoryFor(transactionId);
    return d == null ? null : '$d$_sep$kActivationJournalFileName';
  }

  String? _tempPathFor(String transactionId) {
    final p = journalPathFor(transactionId);
    return p == null ? null : '$p$kActivationJournalTempSuffix';
  }

  /// True when a file-system entry named like the journal exists (valid or
  /// not, link or not). Never follows links.
  Future<bool> journalExists(String transactionId) async {
    final p = journalPathFor(transactionId);
    if (p == null) return false;
    try {
      return await FileSystemEntity.type(p, followLinks: false) !=
          FileSystemEntityType.notFound;
    } catch (_) {
      return false;
    }
  }

  /// True when a temporary journal file exists (a write is running or one was
  /// interrupted). Informational: the journal itself is unaffected.
  Future<bool> hasIncompleteTemp(String transactionId) async {
    final p = _tempPathFor(transactionId);
    if (p == null) return false;
    try {
      return await FileSystemEntity.type(p, followLinks: false) !=
          FileSystemEntityType.notFound;
    } catch (_) {
      return false;
    }
  }

  // ------------------------------------------------------------------ create

  /// Creates the initial journal (`prepared`) of an existing, valid restore
  /// transaction. Refused when ANY entry named like the journal exists, valid
  /// or not: an existing journal is never overwritten and a corrupted one is
  /// never silently reset.
  Future<ActivationJournalStoreResult> create(
    String transactionId, {
    required String createdAt,
  }) =>
      _serializedWrite(transactionId, () async {
        try {
          final tx = await _verifyTransaction(transactionId);
          if (tx.code != null) return ActivationJournalStoreResult.failed(tx.code!);
          final built =
              ActivationJournal.fromRestoreRecord(tx.record!, createdAt: createdAt);
          if (!built.isOk) {
            final p = built.problem!;
            return ActivationJournalStoreResult.failed(
                p == ActivationJournalProblem.invalidTimestamp
                    ? ActivationJournalStoreCode.invalidTimestamp
                    : ActivationJournalStoreCode.transactionRecordInvalid,
                problem: p);
          }
          return await _writeNew(transactionId, built.journal!);
        } catch (_) {
          return const ActivationJournalStoreResult.failed(
              ActivationJournalStoreCode.internalError);
        }
      });

  /// Like [create], but saves a journal the caller built. It must be valid,
  /// belong to [transactionId], be a fresh one-entry `prepared` journal and
  /// describe the stored restore record.
  Future<ActivationJournalStoreResult> createFrom(
    String transactionId,
    ActivationJournal journal,
  ) =>
      _serializedWrite(transactionId, () async {
        try {
          final tx = await _verifyTransaction(transactionId);
          if (tx.code != null) return ActivationJournalStoreResult.failed(tx.code!);
          final p = journal.problem;
          if (p != null) {
            return ActivationJournalStoreResult.failed(
                ActivationJournalStoreCode.journalMalformed,
                problem: p);
          }
          if (journal.transactionId != transactionId) {
            return const ActivationJournalStoreResult.failed(
                ActivationJournalStoreCode.journalTransactionMismatch);
          }
          if (journal.state != ActivationJournalState.prepared ||
              journal.history.length != 1) {
            return const ActivationJournalStoreResult.failed(
                ActivationJournalStoreCode.initialStateInvalid);
          }
          if (!journal.matchesRestoreRecord(tx.record!)) {
            return const ActivationJournalStoreResult.failed(
                ActivationJournalStoreCode.journalRecordMismatch);
          }
          return await _writeNew(transactionId, journal);
        } catch (_) {
          return const ActivationJournalStoreResult.failed(
              ActivationJournalStoreCode.internalError);
        }
      });

  // -------------------------------------------------------------------- read

  /// Strict read of the journal of [transactionId], after verifying the
  /// restore record (and the snapshot, if an engine was supplied). Changes
  /// nothing on disk.
  Future<ActivationJournalStoreResult> read(String transactionId) =>
      _serialized(transactionId, () async {
        try {
          final tx = await _verifyTransaction(transactionId);
          if (tx.code != null) return ActivationJournalStoreResult.failed(tx.code!);
          final file = await _readJournalFile(transactionId);
          if (file.code != null) {
            return ActivationJournalStoreResult.failed(file.code!,
                problem: file.problem);
          }
          if (!file.journal!.matchesRestoreRecord(tx.record!)) {
            return const ActivationJournalStoreResult.failed(
                ActivationJournalStoreCode.journalRecordMismatch);
          }
          return ActivationJournalStoreResult.ok(file.journal!);
        } catch (_) {
          return const ActivationJournalStoreResult.failed(
              ActivationJournalStoreCode.internalError);
        }
      });

  /// The current state of the journal (same checks as [read]); the result's
  /// `state` is the label recorded in the file, not something this store did.
  Future<ActivationJournalStoreResult> inspect(String transactionId) =>
      read(transactionId);

  // ----------------------------------------------------------------- advance

  /// Moves the journal to [to] through the B1-A state machine
  /// (`ActivationJournal.advance`), stamped [at], and persists it atomically.
  /// Only the label changes: nothing is activated or rolled back.
  /// [expectedLiveSizeBytes] (only for `activationStarted`) records the
  /// expected live database fingerprint, see `ActivationJournal.advance`.
  /// [expectedFrom] (optional) rejects the call as `concurrentModification`
  /// when the journal is no longer in that state.
  Future<ActivationJournalStoreResult> advance(
    String transactionId,
    ActivationJournalState to, {
    required String at,
    int? expectedLiveSizeBytes,
    ActivationJournalState? expectedFrom,
  }) =>
      _serializedWrite(transactionId, () async {
        try {
          final tx = await _verifyTransaction(transactionId);
          if (tx.code != null) return ActivationJournalStoreResult.failed(tx.code!);
          final current = await _readJournalFile(transactionId);
          if (current.code != null) {
            return ActivationJournalStoreResult.failed(current.code!,
                problem: current.problem);
          }
          if (!current.journal!.matchesRestoreRecord(tx.record!)) {
            return const ActivationJournalStoreResult.failed(
                ActivationJournalStoreCode.journalRecordMismatch);
          }
          // Optional compare-and-set: the caller decided on [expectedFrom];
          // if another operation moved the journal since, reject instead of
          // applying a transition the caller did not intend.
          if (expectedFrom != null && current.journal!.state != expectedFrom) {
            return const ActivationJournalStoreResult.failed(
                ActivationJournalStoreCode.concurrentModification);
          }
          final next = current.journal!
              .advance(to, at: at, expectedLiveSizeBytes: expectedLiveSizeBytes);
          if (!next.isOk) {
            final p = next.problem!;
            final timeProblem = p == ActivationJournalProblem.invalidTimestamp ||
                p == ActivationJournalProblem.timestampOrder;
            return ActivationJournalStoreResult.failed(
                p == ActivationJournalProblem.invalidTransition
                    ? ActivationJournalStoreCode.invalidTransition
                    : timeProblem
                        ? ActivationJournalStoreCode.invalidTimestamp
                        : ActivationJournalStoreCode.journalMalformed,
                problem: p);
          }
          return await _replace(
              transactionId, current.bytes!, next.journal!, to);
        } catch (_) {
          return const ActivationJournalStoreResult.failed(
              ActivationJournalStoreCode.internalError);
        }
      });

  // -------------------------------------------------------- live file check

  /// Records [check] (the result of comparing the live database file with the
  /// journal's expected fingerprint) in the existing journal, atomically and
  /// with the same read-back as a transition. State, history and `updatedAt`
  /// are unchanged. Only a result is stored: nothing is activated, repaired
  /// or rolled back.
  Future<ActivationJournalStoreResult> recordLiveCheck(
    String transactionId,
    ActivationLiveCheck check,
  ) =>
      _serializedWrite(transactionId, () async {
        try {
          final tx = await _verifyTransaction(transactionId);
          if (tx.code != null) return ActivationJournalStoreResult.failed(tx.code!);
          final current = await _readJournalFile(transactionId);
          if (current.code != null) {
            return ActivationJournalStoreResult.failed(current.code!,
                problem: current.problem);
          }
          if (!current.journal!.matchesRestoreRecord(tx.record!)) {
            return const ActivationJournalStoreResult.failed(
                ActivationJournalStoreCode.journalRecordMismatch);
          }
          final next = current.journal!.withLiveCheck(check);
          if (!next.isOk) {
            final p = next.problem!;
            final timeProblem = p == ActivationJournalProblem.invalidTimestamp ||
                p == ActivationJournalProblem.timestampOrder;
            return ActivationJournalStoreResult.failed(
                p == ActivationJournalProblem.invalidTransition
                    ? ActivationJournalStoreCode.invalidTransition
                    : timeProblem
                        ? ActivationJournalStoreCode.invalidTimestamp
                        : ActivationJournalStoreCode.journalMalformed,
                problem: p);
          }
          return await _replace(transactionId, current.bytes!, next.journal!,
              current.journal!.state);
        } catch (_) {
          return const ActivationJournalStoreResult.failed(
              ActivationJournalStoreCode.internalError);
        }
      });

  // ---------------------------------------------------------------- internals

  /// Serializes operations on the same transaction inside this process, for
  /// every store instance over the same root (see [_tails]). Another process
  /// or isolate is excluded for WRITES by [_serializedWrite]'s file lock.
  Future<T> _serialized<T>(String key, Future<T> Function() body) async {
    final k = '${transactions.root.path}\u0000$key';
    final previous = _tails[k] ?? Future<void>.value();
    final done = Completer<void>();
    final mine = done.future;
    _tails[k] = mine;
    try {
      await previous;
      return await body();
    } finally {
      done.complete();
      if (identical(_tails[k], mine)) _tails.remove(k);
    }
  }

  /// [_serialized] plus an exclusive OS advisory lock on
  /// `txn-<id>/activation-journal.lock` held for the whole read-modify-write.
  /// Contention that does not clear within a short bounded wait is REJECTED
  /// as [ActivationJournalStoreCode.concurrentModification] without touching
  /// the journal. The lock is always released (unlock + close in `finally`),
  /// also when the body fails or throws; the lock file itself is left in
  /// place (never deleted: removing a lock file races with other holders).
  /// When the transaction directory does not exist, no lock file is created
  /// and the body reports its normal error.
  Future<ActivationJournalStoreResult> _serializedWrite(String id,
          Future<ActivationJournalStoreResult> Function() body) =>
      _serialized(id, () async {
        RandomAccessFile? lock;
        try {
          final dir = transactions.directoryFor(id);
          if (dir != null &&
              await FileSystemEntity.type(dir, followLinks: false) ==
                  FileSystemEntityType.directory) {
            lock = await _acquireFileLock('$dir$_sep$kActivationJournalLockFileName');
            if (lock == null) {
              return const ActivationJournalStoreResult.failed(
                  ActivationJournalStoreCode.concurrentModification);
            }
          }
          return await body();
        } catch (_) {
          return const ActivationJournalStoreResult.failed(
              ActivationJournalStoreCode.internalError);
        } finally {
          final l = lock;
          if (l != null) {
            try {
              await l.unlock();
            } catch (_) {}
            try {
              await l.close();
            } catch (_) {}
          }
        }
      });

  /// Runs [body] as THE one migration operation for this transactions root.
  /// Reuses the journal's own protections: the process-wide queue map
  /// ([_tails], here used to REJECT instead of queue) and the same bounded
  /// exclusive OS advisory lock ([_acquireFileLock]), on
  /// `<root>/migration-operation.lock`. Returns null, without running
  /// [body], when another migration holds it (same process, other process or
  /// isolate) or the lock cannot be taken. The lock is always released; the
  /// lock file is never deleted. Journals, transactions and recovery files
  /// are not touched; the per-journal locks inside [body] are unaffected.
  Future<T?> withMigrationOperationLock<T>(Future<T> Function() body) async {
    final key = '${root.path}\u0000\u0001migration-operation';
    if (_tails.containsKey(key)) return null;
    return _serialized<T?>('\u0001migration-operation', () async {
      RandomAccessFile? lock;
      try {
        if (await FileSystemEntity.type(root.path, followLinks: false) !=
            FileSystemEntityType.directory) {
          await root.create(recursive: true);
        }
        lock = await _acquireFileLock('${root.path}$_sep$kMigrationOperationLockFileName');
        if (lock == null) return null;
        return await body();
      } finally {
        final l = lock;
        if (l != null) {
          try {
            await l.unlock();
          } catch (_) {}
          try {
            await l.close();
          } catch (_) {}
        }
      }
    });
  }

  /// Non-blocking exclusive lock with a bounded retry; null when it could not
  /// be taken (held elsewhere, or the lock path is a link / non-file).
  Future<RandomAccessFile?> _acquireFileLock(String path) async {
    RandomAccessFile? raf;
    try {
      final t = await FileSystemEntity.type(path, followLinks: false);
      if (t != FileSystemEntityType.notFound && t != FileSystemEntityType.file) {
        return null;
      }
      raf = await File(path).open(mode: FileMode.append);
      for (var i = 0; i < kJournalLockAttempts; i++) {
        try {
          await raf.lock(FileLock.exclusive);
          return raf;
        } on FileSystemException {
          await Future<void>.delayed(kJournalLockRetryDelay);
        }
      }
    } catch (_) {}
    try {
      await raf?.close();
    } catch (_) {}
    return null;
  }

  /// Transaction checks: valid id; real (non-link) root and transaction
  /// directory located directly under the root; strictly valid
  /// `restore-transaction.json` v1 naming this transaction; optionally the
  /// snapshot. Only reads.
  Future<({ActivationJournalStoreCode? code, RestoreTransactionRecord? record})>
      _verifyTransaction(String id) async {
    if (!isValidRestoreIdentifier(id)) {
      return (
        code: ActivationJournalStoreCode.invalidTransactionId,
        record: null
      );
    }
    final dir = transactions.directoryFor(id)!;
    final rootType =
        await FileSystemEntity.type(root.path, followLinks: false);
    if (rootType == FileSystemEntityType.notFound) {
      return (
        code: ActivationJournalStoreCode.transactionNotFound,
        record: null
      );
    }
    if (rootType != FileSystemEntityType.directory) {
      return (code: ActivationJournalStoreCode.unsafeLocation, record: null);
    }
    final dirType = await FileSystemEntity.type(dir, followLinks: false);
    if (dirType == FileSystemEntityType.notFound) {
      return (
        code: ActivationJournalStoreCode.transactionNotFound,
        record: null
      );
    }
    if (dirType != FileSystemEntityType.directory) {
      return (code: ActivationJournalStoreCode.unsafeLocation, record: null);
    }
    // The canonical location must be exactly <root>/txn-<id>.
    final resolvedRoot = await root.resolveSymbolicLinks();
    final resolvedDir = await Directory(dir).resolveSymbolicLinks();
    if (resolvedDir != '$resolvedRoot$_sep$kTransactionPrefix$id') {
      return (code: ActivationJournalStoreCode.unsafeLocation, record: null);
    }

    final rec = await transactions.read(id);
    if (rec.record == null) {
      return (
        code: rec.state == RestoreTransactionState.notFound
            ? ActivationJournalStoreCode.transactionNotFound
            : ActivationJournalStoreCode.transactionRecordInvalid,
        record: null
      );
    }
    final record = rec.record!;

    final engine = snapshots;
    if (engine != null) {
      final snap = await engine.findSnapshot(id);
      if (snap == null) {
        return (code: ActivationJournalStoreCode.snapshotInvalid, record: null);
      }
      final v = await engine.verifySnapshot(snap);
      if (!v.isValid ||
          snap.transactionId != record.transactionId ||
          snap.stagingSessionId != record.stagingSessionId ||
          snap.sha256 != record.snapshotSha256 ||
          snap.sizeBytes != record.snapshotSizeBytes) {
        return (code: ActivationJournalStoreCode.snapshotInvalid, record: null);
      }
    }
    return (code: null, record: record);
  }

  /// Strict read of the journal FILE (no record comparison). Never follows a
  /// link; size-capped before reading; strict UTF-8; B1-A parse/validation.
  Future<
      ({
        ActivationJournalStoreCode? code,
        ActivationJournalProblem? problem,
        ActivationJournal? journal,
        List<int>? bytes,
      })> _readJournalFile(String id) async {
    ({
      ActivationJournalStoreCode? code,
      ActivationJournalProblem? problem,
      ActivationJournal? journal,
      List<int>? bytes,
    }) fail(ActivationJournalStoreCode c, [ActivationJournalProblem? p]) =>
        (code: c, problem: p, journal: null, bytes: null);
    try {
      final path = journalPathFor(id);
      if (path == null) return fail(ActivationJournalStoreCode.invalidTransactionId);
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        return fail(ActivationJournalStoreCode.journalNotFound);
      }
      if (type != FileSystemEntityType.file) {
        return fail(ActivationJournalStoreCode.unsafeLocation);
      }
      final f = File(path);
      final length = await f.length();
      if (length == 0 || length > kMaxActivationJournalBytes) {
        return fail(ActivationJournalStoreCode.journalMalformed,
            ActivationJournalProblem.malformed);
      }
      final bytes = await f.readAsBytes();
      final String text;
      try {
        text = utf8.decode(bytes);
      } catch (_) {
        return fail(ActivationJournalStoreCode.journalMalformed,
            ActivationJournalProblem.malformed);
      }
      final parsed = ActivationJournal.fromJsonString(text);
      if (!parsed.isOk) {
        final p = parsed.problem!;
        return fail(
            p == ActivationJournalProblem.unsupportedVersion
                ? ActivationJournalStoreCode.journalUnsupportedVersion
                : ActivationJournalStoreCode.journalMalformed,
            p);
      }
      if (parsed.journal!.transactionId != id) {
        return fail(ActivationJournalStoreCode.journalTransactionMismatch);
      }
      return (
        code: null,
        problem: null,
        journal: parsed.journal,
        bytes: bytes,
      );
    } catch (_) {
      return fail(ActivationJournalStoreCode.journalMalformed,
          ActivationJournalProblem.malformed);
    }
  }

  /// Prepares the temporary file: refuses a link or non-file at that name,
  /// removes a stale regular file left by an interrupted write (it is this
  /// store's own transient file), then creates it EXCLUSIVELY, writes, flushes
  /// and re-reads it. Returns the temp file or a failure code.
  Future<({ActivationJournalStoreCode? code, File? tmp})> _prepareTemp(
      String id, String text) async {
    final tmpPath = _tempPathFor(id)!;
    final type = await FileSystemEntity.type(tmpPath, followLinks: false);
    if (type == FileSystemEntityType.file) {
      await File(tmpPath).delete();
    } else if (type != FileSystemEntityType.notFound) {
      return (code: ActivationJournalStoreCode.unsafeLocation, tmp: null);
    }
    final tmp = File(tmpPath);
    try {
      await tmp.create(exclusive: true);
    } on FileSystemException {
      return (code: ActivationJournalStoreCode.writeFailed, tmp: null);
    }
    try {
      if (writeTemp != null) {
        await writeTemp!(tmp, text);
      } else {
        await tmp.writeAsString(text, flush: true);
      }
      final onDisk = await tmp.readAsBytes();
      if (!_sameBytes(onDisk, utf8.encode(text))) {
        await _quietDelete(tmp);
        return (code: ActivationJournalStoreCode.writeFailed, tmp: null);
      }
    } catch (_) {
      await _quietDelete(tmp);
      return (code: ActivationJournalStoreCode.writeFailed, tmp: null);
    }
    return (code: null, tmp: tmp);
  }

  Future<ActivationJournalStoreResult> _writeNew(
      String id, ActivationJournal journal) async {
    File? tmp;
    var reserved = false;
    final finalPath = journalPathFor(id)!;
    try {
      if (await FileSystemEntity.type(finalPath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return const ActivationJournalStoreResult.failed(
            ActivationJournalStoreCode.journalAlreadyExists);
      }
      final text = journal.toJsonString();
      final prepared = await _prepareTemp(id, text);
      if (prepared.code != null) {
        return ActivationJournalStoreResult.failed(prepared.code!);
      }
      tmp = prepared.tmp;
      try {
        // Atomic "create if absent": fails when another writer got there.
        await File(finalPath).create(exclusive: true);
        reserved = true;
      } on FileSystemException {
        await _quietDelete(tmp!);
        return const ActivationJournalStoreResult.failed(
            ActivationJournalStoreCode.journalAlreadyExists);
      }
      await tmp!.rename(finalPath);
      reserved = false;
      if (afterWrite != null) await afterWrite!(File(finalPath));
      return await _verifyWritten(id, journal, journal.state);
    } catch (_) {
      if (tmp != null) await _quietDelete(tmp);
      if (reserved) {
        // Only the empty placeholder this call created is removed.
        try {
          final f = File(finalPath);
          if (await f.exists() && await f.length() == 0) await f.delete();
        } catch (_) {}
      }
      return const ActivationJournalStoreResult.failed(
          ActivationJournalStoreCode.writeFailed);
    }
  }

  Future<ActivationJournalStoreResult> _replace(
    String id,
    List<int> bytesComputedFrom,
    ActivationJournal next,
    ActivationJournalState requested,
  ) async {
    File? tmp;
    final finalPath = journalPathFor(id)!;
    try {
      final text = next.toJsonString();
      final prepared = await _prepareTemp(id, text);
      if (prepared.code != null) {
        return ActivationJournalStoreResult.failed(prepared.code!);
      }
      tmp = prepared.tmp;
      // The file must still be the regular file the update was computed from.
      final type = await FileSystemEntity.type(finalPath, followLinks: false);
      if (type != FileSystemEntityType.file ||
          !_sameBytes(await File(finalPath).readAsBytes(), bytesComputedFrom)) {
        await _quietDelete(tmp!);
        return const ActivationJournalStoreResult.failed(
            ActivationJournalStoreCode.concurrentModification);
      }
      // POSIX rename(2) replaces the previous journal atomically.
      await tmp!.rename(finalPath);
      if (afterWrite != null) await afterWrite!(File(finalPath));
      return await _verifyWritten(id, next, requested);
    } catch (_) {
      if (tmp != null) await _quietDelete(tmp);
      return const ActivationJournalStoreResult.failed(
          ActivationJournalStoreCode.writeFailed);
    }
  }

  /// Read-after-write: the file must parse, validate, belong to [id], agree
  /// with the restore record, equal [expected] and be in [requested] state.
  Future<ActivationJournalStoreResult> _verifyWritten(
    String id,
    ActivationJournal expected,
    ActivationJournalState requested,
  ) async {
    const failed = ActivationJournalStoreResult.failed(
        ActivationJournalStoreCode.verificationFailed);
    final tx = await _verifyTransaction(id);
    if (tx.code != null) return failed;
    final back = await _readJournalFile(id);
    if (back.code != null || back.journal == null) return failed;
    final j = back.journal!;
    if (!j.matchesRestoreRecord(tx.record!) ||
        j.state != requested ||
        jsonEncode(j.toJson()) != jsonEncode(expected.toJson())) {
      return failed;
    }
    return ActivationJournalStoreResult.ok(j);
  }

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<void> _quietDelete(File f) async {
    try {
      if (await FileSystemEntity.type(f.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await f.delete();
      }
    } catch (_) {}
  }
}
