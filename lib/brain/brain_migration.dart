/// One step of the Idrici Brain schema history.
///
/// A migration is a list of single SQL statements (no `;`-joined scripts) that
/// takes the database from `version - 1` to `version`. Migrations are
/// append-only: once released, a migration is NEVER edited — a new one is
/// added instead.
class BrainMigration {
  const BrainMigration({
    required this.version,
    required this.description,
    required this.statements,
  });

  /// Target schema version (1, 2, 3 ...). Must be contiguous.
  final int version;

  /// Short human-readable description, stored in `schema_migrations`.
  final String description;

  /// SQL statements run in order, inside one transaction.
  final List<String> statements;
}

/// Base class for every error raised by the Brain storage layer.
class BrainStorageException implements Exception {
  const BrainStorageException(this.message);
  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// The database was written by a NEWER app version than the running one.
/// The app refuses to open it instead of risking silent data damage.
class BrainSchemaTooNewException extends BrainStorageException {
  const BrainSchemaTooNewException(this.found, this.supported)
      : super('Database schema v$found is newer than supported v$supported');
  final int found;
  final int supported;
}

/// A migration failed; its transaction was rolled back and the database
/// stays at the previous version.
class BrainMigrationException extends BrainStorageException {
  BrainMigrationException(this.version, this.cause)
      : super('Migration to v$version failed: $cause');
  final int version;
  final Object cause;
}

/// The migration list itself is invalid (gap, duplicate, empty step...).
class BrainMigrationPlanException extends BrainStorageException {
  const BrainMigrationPlanException(super.message);
}

/// The file has tables but no schema version: it is not an Idrici Brain
/// database (or it is corrupted). It is never touched.
class BrainForeignDatabaseException extends BrainStorageException {
  const BrainForeignDatabaseException()
      : super('Database has tables but no schema version; refusing to use it');
}

/// The database file could not be opened or configured (missing permission,
/// corrupted file, disk full...). Wraps the low-level cause.
class BrainOpenException extends BrainStorageException {
  BrainOpenException(this.path, this.cause)
      : super('Cannot open Brain database at ${path ?? ':memory:'}: $cause');
  final String? path;
  final Object cause;
}

/// A [BrainDatabase] was used after `close()`.
class BrainClosedException extends BrainStorageException {
  const BrainClosedException() : super('Brain database is closed');
}
