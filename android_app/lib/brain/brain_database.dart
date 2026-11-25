import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'brain_migration.dart';
import 'brain_migrations.dart';
import 'brain_migrator.dart';
import 'brain_storage_location.dart';

/// The local Idrici Brain database (SQLite, embedded via sqlite3_flutter_libs).
///
/// Part 2A scope: open, configure, migrate, close. No repositories and no
/// domain tables yet. Nothing in the app calls this class yet.
class BrainDatabase {
  BrainDatabase._(this._db, this.path);

  static const String fileName = InternalBrainLocationProvider.fileName;

  final Database _db;
  bool _closed = false;

  /// File path, or null for an in-memory database (tests).
  final String? path;

  /// Raw handle for the repositories added in later parts. Not for UI code.
  Database get raw {
    _ensureOpen();
    return _db;
  }

  /// False once [close] has been called.
  bool get isOpen => !_closed;

  /// Opens (creating if needed) the Brain at its standard internal location,
  /// resolved by [InternalBrainLocationProvider] (same path as before Part 3A).
  /// Prefer `BrainStorage`, which owns the single shared instance.
  static Future<BrainDatabase> openDefault() async {
    final provider = InternalBrainLocationProvider();
    final location = await provider.resolve();
    await provider.ensureAvailable(location);
    return openFile(location.databasePath);
  }

  /// Opens the database file at [path] and migrates it to the latest schema.
  ///
  /// Before applying pending migrations to an EXISTING database, a copy is
  /// written next to it as `<path>.pre-v<N>.bak`.
  static BrainDatabase openFile(
    String path, {
    List<BrainMigration>? migrations,
  }) {
    final migrator = BrainMigrator(migrations ?? brainMigrations);
    final Database db;
    try {
      db = sqlite3.open(path);
    } catch (e) {
      throw BrainOpenException(path, e);
    }
    try {
      _configure(db, inMemory: false);
      final current = db.userVersion;
      if (current > 0 && migrator.pendingCount(current) > 0) {
        _backupBeforeMigration(db, path, current);
      }
      migrator.migrate(db);
      return BrainDatabase._(db, path);
    } on BrainStorageException {
      db.dispose();
      rethrow;
    } catch (e) {
      db.dispose();
      throw BrainOpenException(path, e);
    }
  }

  /// In-memory database, migrated to the latest schema (unit tests).
  static BrainDatabase openInMemory({List<BrainMigration>? migrations}) {
    final migrator = BrainMigrator(migrations ?? brainMigrations);
    final db = sqlite3.openInMemory();
    try {
      _configure(db, inMemory: true);
      migrator.migrate(db);
      return BrainDatabase._(db, null);
    } on BrainStorageException {
      db.dispose();
      rethrow;
    } catch (e) {
      db.dispose();
      throw BrainOpenException(null, e);
    }
  }

  /// Current schema version (`PRAGMA user_version`).
  int get schemaVersion {
    _ensureOpen();
    return _db.userVersion;
  }

  /// Reads the schema version of the database file at [path] WITHOUT
  /// creating, migrating or modifying it (read-only open).
  /// Returns 0 if the file does not exist or has never been versioned.
  static int detectVersion(String path) {
    if (!File(path).existsSync()) return 0;
    final Database db;
    try {
      db = sqlite3.open(path, mode: OpenMode.readOnly);
    } catch (e) {
      throw BrainOpenException(path, e);
    }
    try {
      return db.userVersion;
    } catch (e) {
      throw BrainOpenException(path, e);
    } finally {
      db.dispose();
    }
  }

  /// Stable random identifier of this brain, created once with the database.
  String get brainId => _meta('brain_id');

  /// ISO-8601 UTC creation time of this brain.
  String get createdAt => _meta('created_at');

  /// Closes the database. Safe to call more than once.
  void close() {
    if (_closed) return;
    _closed = true;
    _db.dispose();
  }

  void _ensureOpen() {
    if (_closed) throw const BrainClosedException();
  }

  String _meta(String key) {
    _ensureOpen();
    final rows = _db.select('SELECT value FROM brain_meta WHERE key = ?', [key]);
    return rows.first['value'] as String;
  }

  static void _configure(Database db, {required bool inMemory}) {
    db.execute('PRAGMA foreign_keys = ON');
    db.execute('PRAGMA busy_timeout = 5000');
    if (!inMemory) {
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA synchronous = NORMAL');
    }
  }

  static void _backupBeforeMigration(Database db, String path, int version) {
    // Fold the WAL into the main file so a plain file copy is complete.
    db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    File(path).copySync('$path.pre-v$version.bak');
  }
}
