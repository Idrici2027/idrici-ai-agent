import 'dart:io';

import 'brain_database.dart';
import 'brain_migration.dart';
import 'brain_storage_location.dart';

/// Opens the database at a path. Injectable so tests can simulate failures.
typedef BrainDatabaseOpener = BrainDatabase Function(String path);

enum BrainStorageState { uninitialized, initializing, ready, error, closed }

/// A [BrainStorage.database] was requested while storage is not ready.
class BrainStorageNotReadyException extends BrainStorageException {
  BrainStorageNotReadyException(BrainStorageState state, [this.cause])
      : super(cause == null
            ? 'Brain storage is not ready (state: ${state.name})'
            : 'Brain storage is not ready (state: ${state.name}): $cause');
  final Object? cause;
}

/// Immutable snapshot answering: where is the storage, is it available, does
/// the database exist, did initialization succeed, did an error occur.
class BrainStorageStatus {
  const BrainStorageStatus({
    required this.state,
    required this.kind,
    required this.location,
    required this.isAvailable,
    required this.databaseExists,
    required this.error,
  });

  final BrainStorageState state;
  final BrainStorageKind kind;

  /// Null until the location has been resolved.
  final BrainStorageLocation? location;

  /// The storage directory exists and is writable (checked at initialization).
  final bool isAvailable;

  /// The database file exists on disk right now.
  final bool databaseExists;

  /// The last initialization error, or null.
  final Object? error;

  bool get isInitialized => state == BrainStorageState.ready;
  bool get hasError => error != null;
  String? get errorMessage => error?.toString();
  String? get databasePath => location?.databasePath;

  @override
  String toString() => 'BrainStorageStatus(state: ${state.name}, '
      'path: $databasePath, available: $isAvailable, '
      'dbExists: $databaseExists, error: $errorMessage)';
}

/// Single owner of the Brain database connection.
///
///  * database location comes from a [BrainLocationProvider];
///  * the database is opened once; every caller of [database] gets the SAME
///    [BrainDatabase], so all repositories share one connection;
///  * concurrent [initialize] calls share one attempt (no duplicate opens);
///  * errors never throw out of [initialize]; they are recorded in [status];
///  * nothing here deletes, overwrites or moves a database file. Schema and
///    migrations stay entirely in [BrainDatabase].
///
/// After [reopen] or [close], previously created repositories hold a closed
/// connection and must be recreated from the new [database].
class BrainStorage {
  BrainStorage({
    BrainLocationProvider? provider,
    BrainDatabaseOpener? opener,
  })  : _provider = provider ?? InternalBrainLocationProvider(),
        _opener = opener ?? BrainDatabase.openFile;

  final BrainLocationProvider _provider;
  final BrainDatabaseOpener _opener;

  BrainStorageState _state = BrainStorageState.uninitialized;
  BrainStorageLocation? _location;
  BrainDatabase? _db;
  Object? _error;
  bool _available = false;
  Future<BrainStorageStatus>? _initializing;

  /// Opens the database if needed. Safe to call repeatedly and concurrently.
  /// After a failure it can be called again to retry.
  Future<BrainStorageStatus> initialize() {
    final db = _db;
    if (_state == BrainStorageState.ready && db != null && db.isOpen) {
      return Future.value(status);
    }
    final running = _initializing;
    if (running != null) return running;
    final attempt = _doInitialize();
    _initializing = attempt;
    return attempt.whenComplete(() => _initializing = null);
  }

  Future<BrainStorageStatus> _doInitialize() async {
    _state = BrainStorageState.initializing;
    _error = null;
    _available = false;
    _db = null;
    try {
      final location = await _provider.resolve();
      _location = location;
      await _provider.ensureAvailable(location);
      _available = true;
      _db = _opener(location.databasePath);
      _state = BrainStorageState.ready;
    } catch (e) {
      _db = null;
      _error = e;
      _state = BrainStorageState.error;
    }
    return status;
  }

  /// The shared database. Throws [BrainStorageNotReadyException] unless
  /// [initialize] succeeded and the database has not been closed.
  BrainDatabase get database {
    final db = _db;
    if (_state == BrainStorageState.ready && db != null && db.isOpen) {
      return db;
    }
    throw BrainStorageNotReadyException(_state, _error);
  }

  /// Current snapshot (the file-exists check is live).
  BrainStorageStatus get status {
    final location = _location;
    return BrainStorageStatus(
      state: _state,
      kind: _provider.kind,
      location: location,
      isAvailable: _available,
      databaseExists:
          location != null && File(location.databasePath).existsSync(),
      error: _error,
    );
  }

  /// Closes the connection and opens it again on the same file.
  Future<BrainStorageStatus> reopen() async {
    final pending = _initializing;
    if (pending != null) await pending;
    close();
    return initialize();
  }

  /// Closes the database. Safe to call more than once. The file is kept.
  void close() {
    _db?.close();
    _db = null;
    if (_state != BrainStorageState.error) {
      _state = BrainStorageState.closed;
    }
  }
}
