import 'package:sqlite3/sqlite3.dart';

import 'brain_migration.dart';

/// Applies [BrainMigration]s to a SQLite [Database] using
/// `PRAGMA user_version` as the single source of truth.
///
/// Guarantees:
///  * each migration runs in its own `BEGIN IMMEDIATE` transaction; on any
///    error it is rolled back and the version does not change;
///  * a database newer than the app is refused, never modified;
///  * a non-empty database with version 0 is refused, never modified;
///  * running it again on an up-to-date database does nothing.
class BrainMigrator {
  BrainMigrator(List<BrainMigration> migrations)
      : migrations = List.unmodifiable(
          [...migrations]..sort((a, b) => a.version.compareTo(b.version)),
        ) {
    _validatePlan();
  }

  final List<BrainMigration> migrations;

  int get latestVersion => migrations.isEmpty ? 0 : migrations.last.version;

  /// Number of migrations that would run on a database at [currentVersion].
  int pendingCount(int currentVersion) =>
      migrations.where((m) => m.version > currentVersion).length;

  /// Brings [db] to [latestVersion]. Returns the final version.
  int migrate(Database db) {
    var current = db.userVersion;

    if (current > latestVersion) {
      throw BrainSchemaTooNewException(current, latestVersion);
    }
    if (current == 0 && _hasUserTables(db)) {
      throw const BrainForeignDatabaseException();
    }

    for (final m in migrations) {
      if (m.version <= current) continue;
      _apply(db, m);
      current = m.version;
    }
    return current;
  }

  void _apply(Database db, BrainMigration m) {
    db.execute('BEGIN IMMEDIATE');
    try {
      for (final sql in m.statements) {
        db.execute(sql);
      }
      db.execute(
        'INSERT INTO schema_migrations (version, description, applied_at) '
        'VALUES (?, ?, ?)',
        [m.version, m.description, DateTime.now().toUtc().toIso8601String()],
      );
      // user_version is part of the transaction: rolled back on failure.
      db.userVersion = m.version;
      db.execute('COMMIT');
    } catch (e) {
      try {
        db.execute('ROLLBACK');
      } catch (_) {
        // Transaction already gone; nothing more to undo.
      }
      throw BrainMigrationException(m.version, e);
    }
  }

  bool _hasUserTables(Database db) {
    final rows = db.select(
      "SELECT 1 FROM sqlite_master "
      "WHERE type = 'table' AND name NOT LIKE 'sqlite_%' LIMIT 1",
    );
    return rows.isNotEmpty;
  }

  void _validatePlan() {
    var expected = 1;
    for (final m in migrations) {
      if (m.version != expected) {
        throw BrainMigrationPlanException(
          'Migration versions must be contiguous from 1: '
          'expected v$expected, found v${m.version}',
        );
      }
      if (m.statements.isEmpty) {
        throw BrainMigrationPlanException('Migration v${m.version} is empty');
      }
      expected++;
    }
  }
}
