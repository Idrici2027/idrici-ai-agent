/// All SQL used by the backup engine, as constants so that
/// tools/check_backup_engine.py can extract and replay them verbatim.
class BackupSql {
  /// Consistent snapshot of the live database into a NEW file. The target
  /// path is a bound parameter. SQLite reads one consistent view (including
  /// committed WAL frames), does not block writers in WAL mode, refuses an
  /// existing target and refuses to run inside a transaction.
  static const String snapshot = 'VACUUM INTO ?';

  /// User tables of a snapshot (internal sqlite_* tables excluded).
  static const String listTables = "SELECT name FROM sqlite_master "
      "WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name";

  static const String integrityCheck = 'PRAGMA integrity_check';
  static const String foreignKeyCheck = 'PRAGMA foreign_key_check';
  static const String pageCount = 'PRAGMA page_count';
  static const String pageSize = 'PRAGMA page_size';
  static const String userVersion = 'PRAGMA user_version';
  static const String metaValue = 'SELECT value FROM brain_meta WHERE key = ?';

  /// Table names come from sqlite_master, never from user input; they are
  /// additionally quoted by [countRows].
  static String countRows(String table) =>
      'SELECT COUNT(*) AS n FROM "${table.replaceAll('"', '""')}"';
}
