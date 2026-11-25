import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:sqlite3/sqlite3.dart';

import '../brain/brain_database.dart';
import '../brain/brain_storage_location.dart' show InternalBrainLocationProvider;
import 'backup_destination.dart' show isNoSpaceError;
import 'backup_sql.dart' show BackupSql;
import 'backup_staging.dart' show kStagingDirectoryName;
import 'backup_validator.dart' show kRequiredTablesBySchemaVersion;

// Part 3C3-A1 — Live database safety snapshot.
//
// SCOPE: create ONE consistent, verified, independent copy of the live Brain
// database (the "return point" that Part 3C3-A2 / 3C3-B will rely on before
// any activation). It does NOT replace, rename, close or switch the live
// database, does not roll back and does not write transaction metadata.
//
// MECHANISM — `VACUUM INTO ?` (the SAME statement the 3C1 backup engine
// already uses: `BackupSql.snapshot`), executed on the application's OWN live
// connection (the shared [BrainDatabase]):
//   * It runs inside one SQLite read transaction, so the output is a single
//     transactionally consistent image of the database. In WAL mode the image
//     includes committed pages that still live only in the `-wal` file; no
//     raw file copy of the main database is ever made (a plain copy of
//     `idrici_brain.db` while it is changing, or without its `-wal`, would be
//     inconsistent or stale).
//   * The live database is only READ: no checkpoint, no journal-mode change,
//     no write. The connection stays open and operational.
//   * The output is a brand-new, standalone, rollback-journal (non-WAL)
//     single file, with the same `user_version`. SQLite refuses to write over
//     an existing file, so a snapshot can never overwrite another one.
//   * Requires SQLite >= 3.27 (checked at run time, before anything is
//     written). `sqlite3_flutter_libs` bundles a newer SQLite.
//   * It cannot run inside an open transaction: that is reported as
//     [LiveSnapshotCode.liveDatabaseBusy] and nothing is left behind.
//
// ISOLATION
//   <application support>/brain_restore_transactions/txn-<random>/
//       live-snapshot.sqlite   the snapshot (created as .partial, verified,
//                              then renamed)
//       live-snapshot.json     size, SHA-256, schema version (no content)
//   * `txn-<random>` is created atomically and uniquely by
//     `Directory.createTemp`; it must be empty and a direct child of the root.
//   * The root is refused when it equals, contains or lies inside the live
//     Brain directory or the staging root (pure path check AND symbolic-link
//     resolved check).
//   * The live database must live directly in the configured live directory.
//
// PRESERVATION: a snapshot that passed every check is NEVER deleted by this
// file (there is no delete API). Only a transaction directory created by the
// failing call itself, whose snapshot did not verify, is removed.
//
// VERIFICATION (independent read-only handle on the snapshot file only):
// header says single-file/non-WAL; `PRAGMA integrity_check` == ok;
// `user_version` equals the live schema version; required tables exist;
// then size and SHA-256 are measured on the final file.
//
// Nothing is logged. Messages carry codes and counts only; no record content
// is ever read.

const String kSnapshotRootDirectoryName = 'brain_restore_transactions';
const String kTransactionPrefix = 'txn-';
const String kLiveSnapshotFileName = 'live-snapshot.sqlite';
const String kLiveSnapshotPartialFileName = 'live-snapshot.sqlite.partial';
const String kLiveSnapshotMetadataFileName = 'live-snapshot.json';
const int kLiveSnapshotFormatVersion = 1;

/// `VACUUM INTO` appeared in SQLite 3.27.0.
const List<int> kMinimumSqliteVersionForSnapshot = [3, 27, 0];

/// Same shape as a staging session id; never used as a path unchecked.
final RegExp _kIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');
final RegExp _kSha256Pattern = RegExp(r'^[0-9a-f]{64}$');

/// True when [id] may be used as a session / transaction identifier.
bool isValidRestoreIdentifier(String id) => _kIdPattern.hasMatch(id);

/// Why a snapshot could not be created or verified. Stable: 3C3-A2 switches
/// on it.
enum LiveSnapshotCode {
  liveDatabaseUnavailable,
  invalidSessionId,
  unsafeSnapshotLocation,
  snapshotUnavailable,
  transactionCollision,
  unsupportedSqliteVersion,
  liveDatabaseBusy,
  insufficientStorage,
  snapshotFailed,
  snapshotUnreadable,
  snapshotIntegrityFailed,
  snapshotSchemaMismatch,
  metadataWriteFailed,
  invalidTransactionId,
  snapshotNotFound,
  snapshotModified,
  internalError,
}

/// A verified snapshot of the live database, kept for 3C3-A2 / 3C3-B.
class LiveDatabaseSnapshot {
  const LiveDatabaseSnapshot({
    required this.transactionId,
    required this.transactionDirectory,
    required this.snapshotPath,
    required this.metadataPath,
    required this.sizeBytes,
    required this.sha256,
    required this.schemaVersion,
    required this.sqliteVersion,
    required this.createdAt,
    required this.liveDatabaseFileName,
    required this.stagingSessionId,
  });

  final String transactionId;
  final String transactionDirectory;
  final String snapshotPath;
  final String metadataPath;
  final int sizeBytes;

  /// Lower-case hex SHA-256 of the snapshot file.
  final String sha256;
  final int schemaVersion;
  final String sqliteVersion;

  /// ISO-8601 UTC.
  final String createdAt;

  /// File name only (never a path) of the live database it was taken from.
  final String liveDatabaseFileName;

  /// Optional staging session this snapshot was taken for.
  final String? stagingSessionId;

  /// A stored snapshot passed `integrity_check` when it was written.
  String get integrityCheck => 'ok';

  /// A snapshot is a return point only; it never activates anything.
  bool get activated => false;

  Map<String, Object?> toJson() => {
        'snapshotFormatVersion': kLiveSnapshotFormatVersion,
        'transactionId': transactionId,
        'snapshotFile': kLiveSnapshotFileName,
        'sizeBytes': sizeBytes,
        'sha256': sha256,
        'schemaVersion': schemaVersion,
        'sqliteVersion': sqliteVersion,
        'createdAt': createdAt,
        'liveDatabaseFileName': liveDatabaseFileName,
        'stagingSessionId': stagingSessionId,
        'integrityCheck': 'ok',
        'verified': true,
        'activated': false,
      };

  /// Strict parse of `live-snapshot.json`; null when it is not a record
  /// written by this engine for exactly this directory.
  static LiveDatabaseSnapshot? fromJson(
      Object? json, String transactionDirectory) {
    try {
      if (json is! Map<String, dynamic>) return null;
      if (json['snapshotFormatVersion'] != kLiveSnapshotFormatVersion ||
          json['snapshotFile'] != kLiveSnapshotFileName ||
          json['integrityCheck'] != 'ok' ||
          json['verified'] != true ||
          json['activated'] != false) {
        return null;
      }
      final sep = Platform.pathSeparator;
      final id = json['transactionId'] as String;
      final dirName = transactionDirectory
          .split(sep)
          .where((s) => s.isNotEmpty)
          .last;
      if (!isValidRestoreIdentifier(id) || dirName != '$kTransactionPrefix$id') {
        return null;
      }
      final digest = json['sha256'] as String;
      final size = json['sizeBytes'] as int;
      final version = json['schemaVersion'] as int;
      if (!_kSha256Pattern.hasMatch(digest) || size < 0 || version < 0) {
        return null;
      }
      final session = json['stagingSessionId'];
      if (session != null &&
          (session is! String || !isValidRestoreIdentifier(session))) {
        return null;
      }
      return LiveDatabaseSnapshot(
        transactionId: id,
        transactionDirectory: transactionDirectory,
        snapshotPath: '$transactionDirectory$sep$kLiveSnapshotFileName',
        metadataPath: '$transactionDirectory$sep$kLiveSnapshotMetadataFileName',
        sizeBytes: size,
        sha256: digest,
        schemaVersion: version,
        sqliteVersion: json['sqliteVersion'] as String,
        createdAt: json['createdAt'] as String,
        liveDatabaseFileName: json['liveDatabaseFileName'] as String,
        stagingSessionId: session as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Outcome of [LiveDatabaseSnapshotEngine.createSnapshot]. Never throws.
class LiveSnapshotResult {
  const LiveSnapshotResult.success(LiveDatabaseSnapshot this.snapshot)
      : code = null,
        message = null,
        failedTransactionCleaned = false;
  const LiveSnapshotResult.failure({
    required LiveSnapshotCode this.code,
    required String this.message,
    this.failedTransactionCleaned = false,
  }) : snapshot = null;

  final LiveDatabaseSnapshot? snapshot;
  final LiveSnapshotCode? code;
  final String? message;

  /// True when a transaction directory created by the FAILED call was removed.
  final bool failedTransactionCleaned;

  bool get isSuccess => snapshot != null;
}

/// Outcome of [LiveDatabaseSnapshotEngine.verifySnapshot].
class LiveSnapshotVerification {
  const LiveSnapshotVerification.valid()
      : code = null,
        message = null;
  const LiveSnapshotVerification.invalid({
    required LiveSnapshotCode this.code,
    required String this.message,
  });

  final LiveSnapshotCode? code;
  final String? message;
  bool get isValid => code == null;
}

class _Fail implements Exception {
  const _Fail(this.code, this.message);
  final LiveSnapshotCode code;
  final String message;
}

/// Creates, finds and re-verifies safety snapshots of the live database.
class LiveDatabaseSnapshotEngine {
  LiveDatabaseSnapshotEngine({
    required this.snapshotRoot,
    required this.liveDatabaseDirectory,
    this.stagingRoot,
    this.createTransactionDirectory,
    this.now,
  });

  /// `<application support>/brain_restore_transactions`, checked against
  /// `<application support>/brain` (live) and `brain_restore_staging`.
  static Future<LiveDatabaseSnapshotEngine> forInternalStorage({
    required Future<Directory> Function() baseDirectory,
  }) async {
    final base = await baseDirectory();
    final sep = Platform.pathSeparator;
    return LiveDatabaseSnapshotEngine(
      snapshotRoot: Directory('${base.path}$sep$kSnapshotRootDirectoryName'),
      liveDatabaseDirectory: Directory(
          '${base.path}$sep${InternalBrainLocationProvider.directoryName}'),
      stagingRoot: Directory('${base.path}$sep$kStagingDirectoryName'),
    );
  }

  final Directory snapshotRoot;

  /// Directory that must contain the live database. Never created or modified.
  final Directory liveDatabaseDirectory;

  /// Staging root (optional extra separation check).
  final Directory? stagingRoot;

  /// Test seam: how a transaction directory is made. Default is
  /// `Directory.createTemp` under the root. Whatever it returns is validated
  /// (direct child, `txn-` prefix, real directory, EMPTY).
  final Future<Directory> Function(Directory root)? createTransactionDirectory;

  /// Test seam for the clock.
  final DateTime Function()? now;

  String get _sep => Platform.pathSeparator;

  // ------------------------------------------------------------ create

  /// Takes a consistent snapshot of [live]. [live] stays open and unchanged.
  /// [stagingSessionId] optionally records which staging session this return
  /// point was taken for.
  Future<LiveSnapshotResult> createSnapshot(
    BrainDatabase live, {
    String? stagingSessionId,
  }) async {
    Directory? transaction;
    try {
      // 1. Identify the live database (no path change, nothing opened).
      if (stagingSessionId != null && !isValidRestoreIdentifier(stagingSessionId)) {
        throw const _Fail(LiveSnapshotCode.invalidSessionId,
            'The staging session id is not valid');
      }
      final livePath = _identifyLive(live);
      _guardLocation();
      await _guardResolvedLocation();

      // 2. SQLite capability and live schema version (read-only).
      final sqliteVersion = _sqliteVersion(live);
      final schemaVersion = live.schemaVersion;

      // 3. Unique, isolated, empty transaction directory.
      transaction = await _makeTransactionDirectory();
      final txnPath = transaction.path;
      final partial = '$txnPath$_sep$kLiveSnapshotPartialFileName';
      final finalPath = '$txnPath$_sep$kLiveSnapshotFileName';
      if (await FileSystemEntity.type(partial, followLinks: false) !=
              FileSystemEntityType.notFound ||
          await FileSystemEntity.type(finalPath, followLinks: false) !=
              FileSystemEntityType.notFound) {
        throw const _Fail(LiveSnapshotCode.transactionCollision,
            'The transaction directory already holds a snapshot');
      }

      // 4. Consistent snapshot through SQLite (read-only on the live file).
      try {
        live.raw.execute(BackupSql.snapshot, [partial]);
      } on SqliteException catch (e) {
        throw _mapSqlite(e);
      } catch (e) {
        if (isNoSpaceError(e)) {
          throw const _Fail(LiveSnapshotCode.insufficientStorage,
              'Not enough free space for the snapshot');
        }
        throw const _Fail(
            LiveSnapshotCode.snapshotFailed, 'The snapshot could not be created');
      }

      // 5. Publish under the final name (never over an existing file).
      if (await FileSystemEntity.type(finalPath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw const _Fail(LiveSnapshotCode.transactionCollision,
            'A snapshot file already exists in the transaction directory');
      }
      await File(partial).rename(finalPath);

      // 6. Independent verification of the FINAL file.
      _verifyFile(finalPath, expectedSchemaVersion: schemaVersion);
      final size = await File(finalPath).length();
      final digest = (await sha256.bind(File(finalPath).openRead()).first).toString();

      final snapshot = LiveDatabaseSnapshot(
        transactionId: _baseName(txnPath).substring(kTransactionPrefix.length),
        transactionDirectory: txnPath,
        snapshotPath: finalPath,
        metadataPath: '$txnPath$_sep$kLiveSnapshotMetadataFileName',
        sizeBytes: size,
        sha256: digest,
        schemaVersion: schemaVersion,
        sqliteVersion: sqliteVersion,
        createdAt: (now ?? DateTime.now)().toUtc().toIso8601String(),
        liveDatabaseFileName: _baseName(livePath),
        stagingSessionId: stagingSessionId,
      );

      // 7. Metadata (temp file + rename).
      await _writeMetadata(snapshot);
      return LiveSnapshotResult.success(snapshot);
    } on _Fail catch (f) {
      return LiveSnapshotResult.failure(
        code: f.code,
        message: f.message,
        failedTransactionCleaned: await _discardFailed(transaction),
      );
    } catch (_) {
      return LiveSnapshotResult.failure(
        code: LiveSnapshotCode.internalError,
        message: 'Unexpected snapshot error',
        failedTransactionCleaned: await _discardFailed(transaction),
      );
    }
  }

  // ----------------------------------------------------- find / verify

  /// A retained snapshot by transaction id (null when unknown, malformed or
  /// not a complete snapshot). Read-only.
  Future<LiveDatabaseSnapshot?> findSnapshot(String transactionId) async {
    if (!isValidRestoreIdentifier(transactionId)) return null;
    try {
      final dir = '${snapshotRoot.path}$_sep$kTransactionPrefix$transactionId';
      if (await FileSystemEntity.type(dir, followLinks: false) !=
          FileSystemEntityType.directory) {
        return null;
      }
      final meta = File('$dir$_sep$kLiveSnapshotMetadataFileName');
      if (await FileSystemEntity.type(meta.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final s = LiveDatabaseSnapshot.fromJson(
          jsonDecode(await meta.readAsString()), dir);
      if (s == null || s.transactionId != transactionId) return null;
      final db = File(s.snapshotPath);
      if (await FileSystemEntity.type(db.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await db.length() != s.sizeBytes) {
        return null;
      }
      return s;
    } catch (_) {
      return null;
    }
  }

  /// All retained snapshots (read-only), oldest first.
  Future<List<LiveDatabaseSnapshot>> listSnapshots() async {
    final out = <LiveDatabaseSnapshot>[];
    try {
      if (!await snapshotRoot.exists()) return out;
      await for (final e in snapshotRoot.list(followLinks: false)) {
        if (e is! Directory) continue;
        final name = _baseName(e.path);
        if (!name.startsWith(kTransactionPrefix)) continue;
        final s = await findSnapshot(name.substring(kTransactionPrefix.length));
        if (s != null) out.add(s);
      }
    } catch (_) {
      return out;
    }
    out.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return out;
  }

  /// Fresh verification of a retained snapshot (read-only): location, regular
  /// file, size, SHA-256, header, `integrity_check`, schema version, tables.
  /// Never modifies the snapshot and never needs the live database.
  Future<LiveSnapshotVerification> verifySnapshot(
      LiveDatabaseSnapshot snapshot) async {
    try {
      if (!isValidRestoreIdentifier(snapshot.transactionId)) {
        throw const _Fail(LiveSnapshotCode.invalidTransactionId,
            'The transaction id is not valid');
      }
      final dir =
          '${snapshotRoot.path}$_sep$kTransactionPrefix${snapshot.transactionId}';
      if (_normalize(snapshot.transactionDirectory) != _normalize(dir) ||
          snapshot.snapshotPath != '$dir$_sep$kLiveSnapshotFileName') {
        throw const _Fail(LiveSnapshotCode.unsafeSnapshotLocation,
            'The snapshot is not inside its own transaction directory');
      }
      if (await FileSystemEntity.type(dir, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const _Fail(
            LiveSnapshotCode.snapshotNotFound, 'The transaction does not exist');
      }
      final type =
          await FileSystemEntity.type(snapshot.snapshotPath, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        throw const _Fail(
            LiveSnapshotCode.snapshotNotFound, 'The snapshot file is missing');
      }
      if (type != FileSystemEntityType.file) {
        throw const _Fail(LiveSnapshotCode.snapshotUnreadable,
            'The snapshot path is not a regular file');
      }
      final file = File(snapshot.snapshotPath);
      if (await file.length() != snapshot.sizeBytes) {
        throw const _Fail(LiveSnapshotCode.snapshotModified,
            'The snapshot size differs from its record');
      }
      final digest = (await sha256.bind(file.openRead()).first).toString();
      if (digest != snapshot.sha256) {
        throw const _Fail(LiveSnapshotCode.snapshotModified,
            'The snapshot checksum differs from its record');
      }
      _verifyFile(snapshot.snapshotPath,
          expectedSchemaVersion: snapshot.schemaVersion);
      return const LiveSnapshotVerification.valid();
    } on _Fail catch (f) {
      return LiveSnapshotVerification.invalid(code: f.code, message: f.message);
    } on FileSystemException {
      return const LiveSnapshotVerification.invalid(
          code: LiveSnapshotCode.snapshotUnreadable,
          message: 'The snapshot cannot be read');
    } catch (_) {
      return const LiveSnapshotVerification.invalid(
          code: LiveSnapshotCode.internalError,
          message: 'Unexpected verification error');
    }
  }

  // ---------------------------------------------------------- internals

  /// The live database must be an open, file-backed database located directly
  /// in the configured live directory. Nothing is opened or changed.
  String _identifyLive(BrainDatabase live) {
    if (!live.isOpen) {
      throw const _Fail(LiveSnapshotCode.liveDatabaseUnavailable,
          'The live database is not open');
    }
    final path = live.path;
    if (path == null) {
      throw const _Fail(LiveSnapshotCode.liveDatabaseUnavailable,
          'The live database is not file-backed');
    }
    if (_normalize(_parent(path)) != _normalize(liveDatabaseDirectory.path) ||
        FileSystemEntity.typeSync(path, followLinks: false) !=
            FileSystemEntityType.file) {
      throw const _Fail(LiveSnapshotCode.unsafeSnapshotLocation,
          'The live database is not at the expected location');
    }
    return path;
  }

  String _sqliteVersion(BrainDatabase live) {
    final String v;
    try {
      v = live.raw.select('SELECT sqlite_version() AS v').first['v'] as String;
    } catch (_) {
      throw const _Fail(LiveSnapshotCode.liveDatabaseUnavailable,
          'The live database cannot be queried');
    }
    final parts = v.split('.').map((p) => int.tryParse(p) ?? 0).toList();
    while (parts.length < 3) {
      parts.add(0);
    }
    for (var i = 0; i < 3; i++) {
      if (parts[i] > kMinimumSqliteVersionForSnapshot[i]) return v;
      if (parts[i] < kMinimumSqliteVersionForSnapshot[i]) {
        throw const _Fail(LiveSnapshotCode.unsupportedSqliteVersion,
            'SQLite is too old for consistent snapshots (>= 3.27 required)');
      }
    }
    return v;
  }

  _Fail _mapSqlite(SqliteException e) {
    final text = e.message.toLowerCase();
    if (text.contains('within a transaction')) {
      return const _Fail(LiveSnapshotCode.liveDatabaseBusy,
          'The live database is inside a transaction; try again later');
    }
    // SQLITE_BUSY = 5, SQLITE_LOCKED = 6.
    if (e.resultCode == 5 || e.resultCode == 6) {
      return const _Fail(LiveSnapshotCode.liveDatabaseBusy,
          'The live database is busy; try again later');
    }
    // SQLITE_FULL = 13.
    if (e.resultCode == 13 || isNoSpaceError(e)) {
      return const _Fail(LiveSnapshotCode.insufficientStorage,
          'Not enough free space for the snapshot');
    }
    return const _Fail(
        LiveSnapshotCode.snapshotFailed, 'The snapshot could not be created');
  }

  /// Pure path comparison before any disk access.
  void _guardLocation() {
    final root = _normalize(snapshotRoot.path);
    final protected = <String>[
      _normalize(liveDatabaseDirectory.path),
      if (stagingRoot != null) _normalize(stagingRoot!.path),
    ];
    for (final p in protected) {
      if (_within(root, p) || _within(p, root)) {
        throw const _Fail(LiveSnapshotCode.unsafeSnapshotLocation,
            'The snapshot directory must be separate from the live and '
            'staging directories');
      }
    }
  }

  /// Same comparison after resolving symbolic links of the root.
  Future<void> _guardResolvedLocation() async {
    try {
      if (!await snapshotRoot.exists()) return;
      final root = _normalize(await snapshotRoot.resolveSymbolicLinks());
      final candidates = <Directory>[
        liveDatabaseDirectory,
        if (stagingRoot != null) stagingRoot!,
      ];
      for (final c in candidates) {
        if (!await c.exists()) continue;
        final p = _normalize(await c.resolveSymbolicLinks());
        if (_within(root, p) || _within(p, root)) {
          throw const _Fail(LiveSnapshotCode.unsafeSnapshotLocation,
              'The snapshot directory resolves into a protected directory');
        }
      }
    } on _Fail {
      rethrow;
    } catch (_) {
      throw const _Fail(LiveSnapshotCode.snapshotUnavailable,
          'The snapshot directory cannot be inspected');
    }
  }

  Future<Directory> _makeTransactionDirectory() async {
    final Directory dir;
    try {
      await snapshotRoot.create(recursive: true);
      dir = createTransactionDirectory != null
          ? await createTransactionDirectory!(snapshotRoot)
          : await snapshotRoot.createTemp(kTransactionPrefix);
    } catch (e) {
      if (isNoSpaceError(e)) {
        throw const _Fail(LiveSnapshotCode.insufficientStorage,
            'Not enough free space for the snapshot');
      }
      throw const _Fail(LiveSnapshotCode.snapshotUnavailable,
          'The snapshot directory cannot be created');
    }
    final name = _baseName(dir.path);
    final id = name.startsWith(kTransactionPrefix)
        ? name.substring(kTransactionPrefix.length)
        : '';
    if (_normalize(_parent(dir.path)) != _normalize(snapshotRoot.path) ||
        !isValidRestoreIdentifier(id) ||
        await FileSystemEntity.type(dir.path, followLinks: false) !=
            FileSystemEntityType.directory) {
      throw const _Fail(LiveSnapshotCode.unsafeSnapshotLocation,
          'The transaction directory is not a direct child of the root');
    }
    if (!await dir.list(followLinks: false).isEmpty) {
      // Someone else's transaction: never touched, never cleaned.
      throw const _Fail(LiveSnapshotCode.transactionCollision,
          'The transaction directory is not empty');
    }
    return dir;
  }

  /// Opens ONLY [path] read-only and checks it. Throws [_Fail].
  void _verifyFile(String path, {required int expectedSchemaVersion}) {
    try {
      final raf = File(path).openSync();
      try {
        final h = raf.readSync(100);
        const magic = 'SQLite format 3\u0000';
        if (h.length < 100 || String.fromCharCodes(h.sublist(0, 16)) != magic) {
          throw const _Fail(LiveSnapshotCode.snapshotIntegrityFailed,
              'The snapshot is not a SQLite database');
        }
        // 1/1 = rollback-journal: standalone, needs no -wal / -shm file.
        if (h[18] != 1 || h[19] != 1) {
          throw const _Fail(LiveSnapshotCode.snapshotIntegrityFailed,
              'The snapshot is not a single-file (non-WAL) database');
        }
      } finally {
        raf.closeSync();
      }
    } on FileSystemException {
      throw const _Fail(
          LiveSnapshotCode.snapshotUnreadable, 'The snapshot cannot be read');
    }

    final Database db;
    try {
      db = sqlite3.open(path, mode: OpenMode.readOnly);
    } catch (_) {
      throw const _Fail(LiveSnapshotCode.snapshotUnreadable,
          'The snapshot cannot be opened');
    }
    try {
      final rows = db.select('PRAGMA integrity_check');
      if (rows.length != 1 || rows.first.values.first != 'ok') {
        throw const _Fail(LiveSnapshotCode.snapshotIntegrityFailed,
            'The snapshot failed the SQLite integrity check');
      }
      if (db.userVersion != expectedSchemaVersion) {
        throw const _Fail(LiveSnapshotCode.snapshotSchemaMismatch,
            'The snapshot schema version differs from the expected one');
      }
      final required = kRequiredTablesBySchemaVersion[expectedSchemaVersion];
      if (required != null) {
        final names = {
          for (final r in db.select(
              "SELECT name FROM sqlite_master WHERE type = 'table'"))
            r['name'] as String,
        };
        final missing = required.where((t) => !names.contains(t)).toList()
          ..sort();
        if (missing.isNotEmpty) {
          throw _Fail(LiveSnapshotCode.snapshotSchemaMismatch,
              'The snapshot lacks required tables: ${missing.join(', ')}');
        }
      }
    } on _Fail {
      rethrow;
    } catch (_) {
      throw const _Fail(LiveSnapshotCode.snapshotUnreadable,
          'The snapshot could not be inspected');
    } finally {
      db.dispose();
    }
  }

  Future<void> _writeMetadata(LiveDatabaseSnapshot s) async {
    final tmp = File('${s.metadataPath}.tmp');
    try {
      await tmp.writeAsString(jsonEncode(s.toJson()), flush: true);
      await tmp.rename(s.metadataPath);
    } catch (e) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      if (isNoSpaceError(e)) {
        throw const _Fail(LiveSnapshotCode.insufficientStorage,
            'Not enough free space for the snapshot record');
      }
      throw const _Fail(LiveSnapshotCode.metadataWriteFailed,
          'The snapshot record could not be written');
    }
  }

  /// Removes the directory created by THIS failed call. A directory that was
  /// rejected as non-empty/foreign is never passed here with content of a
  /// valid snapshot: [_makeTransactionDirectory] only returns empty ones, and
  /// a collision is reported before [transaction] is assigned.
  Future<bool> _discardFailed(Directory? transaction) async {
    if (transaction == null) return false;
    try {
      final name = _baseName(transaction.path);
      if (!name.startsWith(kTransactionPrefix) ||
          _normalize(_parent(transaction.path)) !=
              _normalize(snapshotRoot.path) ||
          await FileSystemEntity.type(transaction.path, followLinks: false) !=
              FileSystemEntityType.directory) {
        return false;
      }
      await transaction.delete(recursive: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  String _normalize(String p) {
    var s = Directory(p).absolute.path;
    while (s.length > 1 && s.endsWith(_sep)) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  bool _within(String child, String parent) =>
      child == parent || child.startsWith('$parent$_sep');

  String _baseName(String p) => p.substring(p.lastIndexOf(_sep) + 1);
  String _parent(String p) => p.substring(0, p.lastIndexOf(_sep));
}
