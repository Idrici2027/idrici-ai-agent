import 'dart:convert';
import 'dart:io';

import '../brain/brain_database.dart' show BrainDatabase;
import '../brain/brain_storage.dart';
import 'backup_live_snapshot.dart';
import 'backup_restore_preflight.dart';

// Part 3C3-A2 — Restore transaction metadata and preparation workflow.
//
// SCOPE: link the A1 pieces (restore preflight + live safety snapshot) into
// ONE preparation operation and persist a small, strictly validated
// transaction record. It does NOT activate the staged database, replace /
// rename / close / delete the live database, switch connections, roll back or
// migrate. `activated` is `false` and `rollbackStatus` is `notStarted` in
// every record and every result produced by this file; a record that says
// otherwise is rejected as malformed.
//
// LAYOUT (the transaction directory is the one the snapshot engine owns):
//   <application support>/brain_restore_transactions/txn-<id>/
//       live-snapshot.sqlite     (A1)
//       live-snapshot.json       (A1)
//       restore-transaction.json (this file; written atomically, never over
//                                 an existing record)
//
// The record holds identifiers, file NAMES, SHA-256 digests, sizes, schema
// versions, statuses and a timestamp. It never holds record contents, full
// paths or any user data. Nothing is logged; messages carry codes only.
//
// PRESERVATION: this file has no API that deletes a snapshot or a record.
// A snapshot that was created or reused stays on disk even when a later step
// (verification, metadata write) fails, so a retry can reuse it with the
// same transaction id.

const String kTransactionRecordFileName = 'restore-transaction.json';
const int kTransactionRecordFormatVersion = 1;

/// Records larger than this are treated as malformed without being parsed.
const int kMaxTransactionRecordBytes = 16 * 1024;

final RegExp _kSha256 = RegExp(r'^[0-9a-f]{64}$');

/// Why a preparation or a record operation failed. Stable.
enum RestoreTransactionCode {
  invalidSessionId,
  invalidTransactionId,
  unsafeTransactionLocation,
  transactionAlreadyExists,
  transactionNotFound,
  transactionRecordMalformed,
  preflightFailed,
  snapshotUnavailable,
  snapshotSessionMismatch,
  snapshotVerificationFailed,
  activeDatabaseChanged,
  metadataWriteFailed,
  internalError,
}

enum RestoreVerificationStatus { notVerified, verified }

enum RestorePreparationStatus { notPrepared, prepared }

/// Only `notStarted` exists in this part; rollback is Part 3C3-B.
enum RestoreRollbackStatus { notStarted }

/// The persisted description of a PREPARED (never activated) restore.
class RestoreTransactionRecord {
  const RestoreTransactionRecord({
    required this.transactionId,
    required this.stagingSessionId,
    required this.createdAt,
    required this.activeDatabaseFileName,
    required this.activeDatabaseSchemaVersion,
    required this.snapshotFileName,
    required this.snapshotSha256,
    required this.snapshotSizeBytes,
    required this.snapshotVerification,
    required this.stagedDatabaseSha256,
    required this.stagedSchemaVersion,
    required this.stagedVerification,
    required this.preparation,
  });

  final String transactionId;
  final String stagingSessionId;

  /// ISO-8601 UTC.
  final String createdAt;

  /// File name only (never a path) of the live database at preparation time.
  final String activeDatabaseFileName;
  final int activeDatabaseSchemaVersion;

  /// File name only of the safety snapshot inside the transaction directory.
  final String snapshotFileName;
  final String snapshotSha256;
  final int snapshotSizeBytes;
  final RestoreVerificationStatus snapshotVerification;

  final String stagedDatabaseSha256;
  final int stagedSchemaVersion;
  final RestoreVerificationStatus stagedVerification;

  final RestorePreparationStatus preparation;

  /// Always false in this part: nothing is ever activated here.
  bool get activated => false;

  /// Always `notStarted` in this part.
  RestoreRollbackStatus get rollbackStatus => RestoreRollbackStatus.notStarted;

  /// Null when the record is internally valid; otherwise a short reason
  /// (never content). A record is only persisted when this is null.
  String? get problem {
    if (!isValidRestoreIdentifier(transactionId)) return 'transactionId';
    if (!isValidRestoreIdentifier(stagingSessionId)) return 'stagingSessionId';
    if (DateTime.tryParse(createdAt) == null) return 'createdAt';
    if (!_isFileName(activeDatabaseFileName)) return 'activeDatabaseFileName';
    if (activeDatabaseSchemaVersion < 0) return 'activeDatabaseSchemaVersion';
    if (snapshotFileName != kLiveSnapshotFileName) return 'snapshotFileName';
    if (!_kSha256.hasMatch(snapshotSha256)) return 'snapshotSha256';
    if (snapshotSizeBytes < 0) return 'snapshotSizeBytes';
    if (!_kSha256.hasMatch(stagedDatabaseSha256)) return 'stagedDatabaseSha256';
    if (stagedSchemaVersion < 0) return 'stagedSchemaVersion';
    if (snapshotVerification != RestoreVerificationStatus.verified) {
      return 'snapshotVerification';
    }
    if (stagedVerification != RestoreVerificationStatus.verified) {
      return 'stagedVerification';
    }
    if (preparation != RestorePreparationStatus.prepared) return 'preparation';
    return null;
  }

  Map<String, Object?> toJson() => {
        'recordFormatVersion': kTransactionRecordFormatVersion,
        'transactionId': transactionId,
        'stagingSessionId': stagingSessionId,
        'createdAt': createdAt,
        'activeDatabaseFileName': activeDatabaseFileName,
        'activeDatabaseSchemaVersion': activeDatabaseSchemaVersion,
        'snapshotFileName': snapshotFileName,
        'snapshotSha256': snapshotSha256,
        'snapshotSizeBytes': snapshotSizeBytes,
        'snapshotVerification': snapshotVerification.name,
        'stagedDatabaseSha256': stagedDatabaseSha256,
        'stagedSchemaVersion': stagedSchemaVersion,
        'stagedVerification': stagedVerification.name,
        'preparationStatus': preparation.name,
        'activated': false,
        'rollbackStatus': RestoreRollbackStatus.notStarted.name,
      };

  static const Set<String> _keys = {
    'recordFormatVersion',
    'transactionId',
    'stagingSessionId',
    'createdAt',
    'activeDatabaseFileName',
    'activeDatabaseSchemaVersion',
    'snapshotFileName',
    'snapshotSha256',
    'snapshotSizeBytes',
    'snapshotVerification',
    'stagedDatabaseSha256',
    'stagedSchemaVersion',
    'stagedVerification',
    'preparationStatus',
    'activated',
    'rollbackStatus',
  };

  /// Strict parse: exactly the known keys, exact types, `activated == false`,
  /// `rollbackStatus == notStarted`, statuses `verified` / `prepared`.
  /// Null for anything else.
  static RestoreTransactionRecord? fromJson(Object? json) {
    try {
      if (json is! Map<String, dynamic>) return null;
      if (json.length != _keys.length || !json.keys.every(_keys.contains)) {
        return null;
      }
      if (json['recordFormatVersion'] != kTransactionRecordFormatVersion ||
          json['activated'] != false ||
          json['rollbackStatus'] != RestoreRollbackStatus.notStarted.name ||
          json['snapshotVerification'] !=
              RestoreVerificationStatus.verified.name ||
          json['stagedVerification'] !=
              RestoreVerificationStatus.verified.name ||
          json['preparationStatus'] != RestorePreparationStatus.prepared.name) {
        return null;
      }
      final r = RestoreTransactionRecord(
        transactionId: json['transactionId'] as String,
        stagingSessionId: json['stagingSessionId'] as String,
        createdAt: json['createdAt'] as String,
        activeDatabaseFileName: json['activeDatabaseFileName'] as String,
        activeDatabaseSchemaVersion: json['activeDatabaseSchemaVersion'] as int,
        snapshotFileName: json['snapshotFileName'] as String,
        snapshotSha256: json['snapshotSha256'] as String,
        snapshotSizeBytes: json['snapshotSizeBytes'] as int,
        snapshotVerification: RestoreVerificationStatus.verified,
        stagedDatabaseSha256: json['stagedDatabaseSha256'] as String,
        stagedSchemaVersion: json['stagedSchemaVersion'] as int,
        stagedVerification: RestoreVerificationStatus.verified,
        preparation: RestorePreparationStatus.prepared,
      );
      return r.problem == null ? r : null;
    } catch (_) {
      return null;
    }
  }

  static bool _isFileName(String s) =>
      s.isNotEmpty &&
      s.length <= 255 &&
      s != '.' &&
      s != '..' &&
      !s.contains('/') &&
      !s.contains('\\') &&
      !s.contains('\u0000');
}

/// Outcome of [RestoreTransactionStore.persist]. Never throws.
class RestoreTransactionWriteResult {
  const RestoreTransactionWriteResult.written()
      : code = null,
        message = null;
  const RestoreTransactionWriteResult.failed({
    required RestoreTransactionCode this.code,
    required String this.message,
  });

  final RestoreTransactionCode? code;
  final String? message;
  bool get isWritten => code == null;
}

enum RestoreTransactionState {
  /// The id is not a valid identifier.
  invalidId,

  /// No transaction directory, or no record in it.
  notFound,

  /// A record file exists but is empty, oversized, not JSON, not strictly
  /// valid, a link, or names another transaction.
  malformed,

  /// The record is valid but the snapshot it refers to is missing, altered
  /// or fails verification.
  snapshotInvalid,

  /// The record and the snapshot metadata disagree (session or digest).
  inconsistent,

  /// Record valid, snapshot verified, they agree.
  valid,
}

/// Read-only view of a transaction. Never exposes record contents.
class RestoreTransactionInspection {
  const RestoreTransactionInspection({
    required this.state,
    this.record,
    this.snapshotCode,
  });

  final RestoreTransactionState state;

  /// Non-null when the record could be parsed (state: snapshotInvalid,
  /// inconsistent or valid).
  final RestoreTransactionRecord? record;
  final LiveSnapshotCode? snapshotCode;

  bool get isValid => state == RestoreTransactionState.valid;
  bool get activated => false;
}

/// Reads and writes `restore-transaction.json` inside existing transaction
/// directories of the snapshot root.
class RestoreTransactionStore {
  RestoreTransactionStore({required this.root, this.writeTemp});

  /// `<application support>/brain_restore_transactions`
  final Directory root;

  /// Test seam for disk faults: how the temporary file is written. Default:
  /// `writeAsString(flush: true)`.
  final Future<void> Function(File file, String text)? writeTemp;

  String get _sep => Platform.pathSeparator;

  /// `<root>/txn-<id>`; null when [transactionId] is not a valid identifier,
  /// so no traversal text can ever reach a path.
  String? directoryFor(String transactionId) {
    if (!isValidRestoreIdentifier(transactionId)) return null;
    return '${root.path}$_sep$kTransactionPrefix$transactionId';
  }

  String? recordPathFor(String transactionId) {
    final d = directoryFor(transactionId);
    return d == null ? null : '$d$_sep$kTransactionRecordFileName';
  }

  /// True when a file system entry named like the record exists (valid or
  /// not): a transaction with one is never overwritten.
  Future<bool> recordExists(String transactionId) async {
    final p = recordPathFor(transactionId);
    if (p == null) return false;
    return await FileSystemEntity.type(p, followLinks: false) !=
        FileSystemEntityType.notFound;
  }

  /// Writes [record] atomically and NEVER over an existing record:
  /// temporary file -> exclusive creation of the final name -> rename ->
  /// read-back. A crash leaves at worst a `.tmp` file or an empty record
  /// (reported as malformed later, never silently replaced).
  Future<RestoreTransactionWriteResult> persist(
      RestoreTransactionRecord record) async {
    File? tmp;
    var reserved = false;
    String? finalPath;
    try {
      if (!isValidRestoreIdentifier(record.transactionId)) {
        return const RestoreTransactionWriteResult.failed(
            code: RestoreTransactionCode.invalidTransactionId,
            message: 'The transaction id is not valid');
      }
      if (!isValidRestoreIdentifier(record.stagingSessionId)) {
        return const RestoreTransactionWriteResult.failed(
            code: RestoreTransactionCode.invalidSessionId,
            message: 'The staging session id is not valid');
      }
      if (record.problem != null) {
        return const RestoreTransactionWriteResult.failed(
            code: RestoreTransactionCode.transactionRecordMalformed,
            message: 'The transaction record is not valid');
      }
      final dir = directoryFor(record.transactionId)!;
      if (await FileSystemEntity.type(root.path, followLinks: false) !=
              FileSystemEntityType.directory ||
          await FileSystemEntity.type(dir, followLinks: false) !=
              FileSystemEntityType.directory) {
        return const RestoreTransactionWriteResult.failed(
            code: RestoreTransactionCode.transactionNotFound,
            message: 'The transaction directory does not exist');
      }
      finalPath = '$dir$_sep$kTransactionRecordFileName';
      if (await FileSystemEntity.type(finalPath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return const RestoreTransactionWriteResult.failed(
            code: RestoreTransactionCode.transactionAlreadyExists,
            message: 'A transaction record already exists');
      }
      tmp = File('$finalPath.tmp');
      final text = jsonEncode(record.toJson());
      if (writeTemp != null) {
        await writeTemp!(tmp, text);
      } else {
        await tmp.writeAsString(text, flush: true);
      }
      try {
        // Atomic "create if absent": fails when another writer got there.
        await File(finalPath).create(exclusive: true);
        reserved = true;
      } on FileSystemException {
        await _quietDelete(tmp);
        return const RestoreTransactionWriteResult.failed(
            code: RestoreTransactionCode.transactionAlreadyExists,
            message: 'A transaction record already exists');
      }
      await tmp.rename(finalPath);
      reserved = false;

      // Read-back: what is on disk must parse to the same record.
      final back = await read(record.transactionId);
      if (back.record == null ||
          jsonEncode(back.record!.toJson()) != jsonEncode(record.toJson())) {
        return const RestoreTransactionWriteResult.failed(
            code: RestoreTransactionCode.metadataWriteFailed,
            message: 'The transaction record could not be read back');
      }
      return const RestoreTransactionWriteResult.written();
    } catch (_) {
      if (tmp != null) await _quietDelete(tmp);
      if (reserved && finalPath != null) {
        // Only the empty placeholder this call created is removed.
        try {
          final f = File(finalPath);
          if (await f.exists() && await f.length() == 0) await f.delete();
        } catch (_) {}
      }
      return const RestoreTransactionWriteResult.failed(
          code: RestoreTransactionCode.metadataWriteFailed,
          message: 'The transaction record could not be written');
    }
  }

  /// Safe read. `record` is null when the id is invalid, nothing exists or
  /// the file is malformed; [state] says which.
  Future<({RestoreTransactionState state, RestoreTransactionRecord? record})>
      read(String transactionId) async {
    final dir = directoryFor(transactionId);
    if (dir == null) {
      return (state: RestoreTransactionState.invalidId, record: null);
    }
    try {
      final p = recordPathFor(transactionId)!;
      if (await FileSystemEntity.type(dir, followLinks: false) !=
          FileSystemEntityType.directory) {
        return (state: RestoreTransactionState.notFound, record: null);
      }
      final type = await FileSystemEntity.type(p, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        return (state: RestoreTransactionState.notFound, record: null);
      }
      if (type != FileSystemEntityType.file) {
        return (state: RestoreTransactionState.malformed, record: null);
      }
      final f = File(p);
      final length = await f.length();
      if (length == 0 || length > kMaxTransactionRecordBytes) {
        return (state: RestoreTransactionState.malformed, record: null);
      }
      final r = RestoreTransactionRecord.fromJson(
          jsonDecode(await f.readAsString()));
      if (r == null || r.transactionId != transactionId) {
        return (state: RestoreTransactionState.malformed, record: null);
      }
      return (state: RestoreTransactionState.valid, record: r);
    } catch (_) {
      return (state: RestoreTransactionState.malformed, record: null);
    }
  }

  /// Ids of every transaction directory that holds a record file entry
  /// (valid or not). Read-only.
  Future<List<String>> listTransactionIds() async {
    final out = <String>[];
    try {
      if (!await root.exists()) return out;
      await for (final e in root.list(followLinks: false)) {
        if (e is! Directory) continue;
        final name = e.path.substring(e.path.lastIndexOf(_sep) + 1);
        if (!name.startsWith(kTransactionPrefix)) continue;
        final id = name.substring(kTransactionPrefix.length);
        if (isValidRestoreIdentifier(id) && await recordExists(id)) out.add(id);
      }
    } catch (_) {
      return out;
    }
    out.sort();
    return out;
  }

  Future<void> _quietDelete(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

/// Result of [RestoreTransactionPreparer.prepare]. Never throws.
class RestoreTransactionPreparationResult {
  const RestoreTransactionPreparationResult.prepared(
      RestoreTransactionRecord this.record)
      : code = null,
        message = null,
        transactionId = null,
        preflightCode = null,
        snapshotCode = null,
        snapshotPreserved = true;
  const RestoreTransactionPreparationResult.failed({
    required RestoreTransactionCode this.code,
    required String this.message,
    this.transactionId,
    this.preflightCode,
    this.snapshotCode,
    this.snapshotPreserved = false,
  }) : record = null;

  /// Non-null ONLY on success.
  final RestoreTransactionRecord? record;
  final RestoreTransactionCode? code;
  final String? message;

  /// On failure: the transaction whose snapshot exists on disk (if any), so a
  /// retry can reuse it.
  final String? transactionId;
  final RestorePreflightCode? preflightCode;
  final LiveSnapshotCode? snapshotCode;

  /// A snapshot exists for this attempt and was kept.
  final bool snapshotPreserved;

  /// Success exists only with a persisted, valid, non-activated record.
  bool get isSuccess =>
      record != null && code == null && record!.problem == null;

  String? get preparedTransactionId => record?.transactionId;

  /// Preparation never activates anything.
  bool get activated => false;
}

/// The single preparation operation of Part 3C3-A2.
class RestoreTransactionPreparer {
  RestoreTransactionPreparer({
    required this.preflight,
    required this.snapshots,
    required this.store,
    required this.storage,
    this.now,
  });

  final RestorePreflight preflight;
  final LiveDatabaseSnapshotEngine snapshots;
  final RestoreTransactionStore store;

  /// Owner of the live database. Only READ (`status`, `database`).
  final BrainStorage storage;
  final DateTime Function()? now;

  /// Steps (the first failure stops; nothing is activated):
  ///  1 validate the session id (and the optional transaction id)
  ///  2 refuse when a record already exists for that transaction
  ///  3 fresh preflight (A1): staged database re-verified on disk
  ///  4 identify the live database (path and connection read, not changed)
  ///  5 create a new snapshot, or reuse the retained one of [transactionId]
  ///    only if it belongs to THIS staging session
  ///  6 fresh verification of the snapshot
  ///  7 the live path is unchanged
  ///  8 persist the record atomically (never over another record)
  Future<RestoreTransactionPreparationResult> prepare(
    String stagingSessionId, {
    String? transactionId,
  }) async {
    String? knownTransaction;
    var preserved = false;
    try {
      // 1.
      if (!isValidRestoreIdentifier(stagingSessionId)) {
        return const RestoreTransactionPreparationResult.failed(
            code: RestoreTransactionCode.invalidSessionId,
            message: 'The staging session id is not valid');
      }
      if (transactionId != null && !isValidRestoreIdentifier(transactionId)) {
        return const RestoreTransactionPreparationResult.failed(
            code: RestoreTransactionCode.invalidTransactionId,
            message: 'The transaction id is not valid');
      }
      // 2.
      if (transactionId != null && await store.recordExists(transactionId)) {
        return RestoreTransactionPreparationResult.failed(
            code: RestoreTransactionCode.transactionAlreadyExists,
            message: 'A transaction record already exists for this id',
            transactionId: transactionId);
      }

      // 3. Fresh preflight; success is never assumed from an earlier run.
      final pre = await preflight.run(stagingSessionId);
      if (!pre.isReady || pre.staged == null) {
        return RestoreTransactionPreparationResult.failed(
            code: RestoreTransactionCode.preflightFailed,
            message: 'The restore preflight did not pass',
            preflightCode: pre.code);
      }
      final staged = pre.staged!;
      final activePath = pre.activeDatabasePath!;

      // 4. Live database (read only).
      final BrainDatabase live;
      try {
        live = storage.database;
      } catch (_) {
        return const RestoreTransactionPreparationResult.failed(
            code: RestoreTransactionCode.activeDatabaseChanged,
            message: 'The active database is not available');
      }
      if (!live.isOpen || live.path != activePath) {
        return const RestoreTransactionPreparationResult.failed(
            code: RestoreTransactionCode.activeDatabaseChanged,
            message: 'The active database does not match the preflight');
      }

      // 5. Snapshot: reuse (same transaction AND same session) or create.
      final LiveDatabaseSnapshot snapshot;
      if (transactionId != null) {
        final existing = await snapshots.findSnapshot(transactionId);
        if (existing == null) {
          return RestoreTransactionPreparationResult.failed(
              code: RestoreTransactionCode.snapshotUnavailable,
              message: 'No retained snapshot belongs to this transaction',
              transactionId: transactionId);
        }
        knownTransaction = existing.transactionId;
        preserved = true;
        if (existing.stagingSessionId != stagingSessionId) {
          return RestoreTransactionPreparationResult.failed(
              code: RestoreTransactionCode.snapshotSessionMismatch,
              message: 'The snapshot was taken for another staging session',
              transactionId: knownTransaction,
              snapshotPreserved: true);
        }
        snapshot = existing;
      } else {
        final made =
            await snapshots.createSnapshot(live, stagingSessionId: stagingSessionId);
        if (!made.isSuccess) {
          return RestoreTransactionPreparationResult.failed(
              code: RestoreTransactionCode.snapshotUnavailable,
              message: 'The safety snapshot could not be created',
              snapshotCode: made.code);
        }
        snapshot = made.snapshot!;
        knownTransaction = snapshot.transactionId;
        preserved = true;
        // A freshly created id must not already have a record.
        if (await store.recordExists(snapshot.transactionId)) {
          return RestoreTransactionPreparationResult.failed(
              code: RestoreTransactionCode.transactionAlreadyExists,
              message: 'A transaction record already exists for this id',
              transactionId: knownTransaction,
              snapshotPreserved: true);
        }
      }

      // 6. Fresh verification of the snapshot (reused or new).
      final verification = await snapshots.verifySnapshot(snapshot);
      if (!verification.isValid) {
        return RestoreTransactionPreparationResult.failed(
            code: RestoreTransactionCode.snapshotVerificationFailed,
            message: 'The safety snapshot did not pass verification',
            transactionId: knownTransaction,
            snapshotCode: verification.code,
            snapshotPreserved: true);
      }

      // 7. The live path must still be the one the preflight identified.
      if (storage.status.databasePath != activePath ||
          !live.isOpen ||
          live.path != activePath) {
        return RestoreTransactionPreparationResult.failed(
            code: RestoreTransactionCode.activeDatabaseChanged,
            message: 'The active database changed during preparation',
            transactionId: knownTransaction,
            snapshotPreserved: true);
      }

      // 8. Persist. Success is reported only after the record is on disk.
      final record = RestoreTransactionRecord(
        transactionId: snapshot.transactionId,
        stagingSessionId: stagingSessionId,
        createdAt: (now ?? DateTime.now)().toUtc().toIso8601String(),
        activeDatabaseFileName: snapshot.liveDatabaseFileName,
        activeDatabaseSchemaVersion: snapshot.schemaVersion,
        snapshotFileName: kLiveSnapshotFileName,
        snapshotSha256: snapshot.sha256,
        snapshotSizeBytes: snapshot.sizeBytes,
        snapshotVerification: RestoreVerificationStatus.verified,
        stagedDatabaseSha256: staged.databaseSha256,
        stagedSchemaVersion: pre.schemaVersion!,
        stagedVerification: RestoreVerificationStatus.verified,
        preparation: RestorePreparationStatus.prepared,
      );
      final written = await store.persist(record);
      if (!written.isWritten) {
        return RestoreTransactionPreparationResult.failed(
            code: written.code!,
            message: written.message!,
            transactionId: knownTransaction,
            snapshotPreserved: true);
      }
      return RestoreTransactionPreparationResult.prepared(record);
    } catch (_) {
      return RestoreTransactionPreparationResult.failed(
          code: RestoreTransactionCode.internalError,
          message: 'Unexpected preparation error',
          transactionId: knownTransaction,
          snapshotPreserved: preserved);
    }
  }

  /// Safe, read-only inspection of one transaction: record (strict parse),
  /// snapshot (fresh verification) and their agreement. Never modifies
  /// anything and never needs the live database.
  Future<RestoreTransactionInspection> inspect(String transactionId) async {
    try {
      final r = await store.read(transactionId);
      if (r.record == null) {
        return RestoreTransactionInspection(state: r.state);
      }
      final record = r.record!;
      final snap = await snapshots.findSnapshot(transactionId);
      if (snap == null) {
        return RestoreTransactionInspection(
            state: RestoreTransactionState.snapshotInvalid,
            record: record,
            snapshotCode: LiveSnapshotCode.snapshotNotFound);
      }
      final v = await snapshots.verifySnapshot(snap);
      if (!v.isValid) {
        return RestoreTransactionInspection(
            state: RestoreTransactionState.snapshotInvalid,
            record: record,
            snapshotCode: v.code);
      }
      if (snap.stagingSessionId != record.stagingSessionId ||
          snap.sha256 != record.snapshotSha256 ||
          snap.sizeBytes != record.snapshotSizeBytes ||
          snap.transactionId != record.transactionId) {
        return RestoreTransactionInspection(
            state: RestoreTransactionState.inconsistent, record: record);
      }
      return RestoreTransactionInspection(
          state: RestoreTransactionState.valid, record: record);
    } catch (_) {
      return const RestoreTransactionInspection(
          state: RestoreTransactionState.malformed);
    }
  }
}
