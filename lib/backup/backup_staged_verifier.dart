import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:sqlite3/sqlite3.dart';

import '../brain/brain_migrations.dart';
import 'backup_sql.dart';
import 'backup_staging.dart'
    show StagedBackup, kStagedDatabaseFileName, kStagedPrefix;
import 'backup_validator.dart'
    show
        isSupportedSchemaVersion,
        kLatestSupportedSchemaVersion,
        kRequiredTablesBySchemaVersion;

// Part 3C2-B2A — Staged database opening and BASIC integrity verification.
//
// SCOPE: take the [StagedBackup] produced by 3C2-B1 ([BackupStagingEngine]),
// open its extracted `brain-staged.sqlite` as an INDEPENDENT, READ-ONLY SQLite
// handle and check basic structural soundness:
//   1 session     the session points at `<staged-*>/brain-staged.sqlite`
//   2 file        exists, is a regular file, readable, size and SHA-256 equal
//                 the values recorded by B1 (detects alteration since B1)
//   3 header      SQLite magic, non-WAL single-file database
//   4 open+read   sqlite3.open(readOnly) and a read of sqlite_master
//   5 integrity   PRAGMA integrity_check == exactly one row "ok"
//   6 version     PRAGMA user_version is a supported schema version
//                 (1..[kLatestSupportedSchemaVersion]) and equals the
//                 `sourceSchemaVersion` recorded by B1. NEVER migrated.
//   7 tables      every table of [kRequiredTablesBySchemaVersion][version]
//   8 indexes     every index created by `brainMigrations` up to that version
//   9 structure   the stored CREATE statement of every migration-defined
//                 table/index equals the migration's statement (whitespace
//                 normalised): columns, defaults, CHECK constraints, foreign
//                 keys, primary keys and WITHOUT ROWID are all covered.
// The first failing check stops the run; the result then carries a stable
// [StagedVerificationCode] and the staged database is NOT reported verified.
//
// NOT DONE HERE (Part 3C2-B2B): relationship verification between the four
// repositories, record/metadata preservation, foreign-key audit
// (PRAGMA foreign_key_check), brain_id policy, final staging result API,
// writing "verified" back into the session metadata. This file never changes
// [StagedBackup.verified], never writes the session metadata, never migrates,
// activates or replaces anything, and imports neither BrainDatabase nor
// BrainStorage: the application's active database handle and file are never
// reachable from here. The staged file is opened read-only and never written.
//
// Failure messages contain codes, table/index names and counts only; never
// row content or raw SQLite messages. Nothing is logged.

/// Why basic verification failed. Stable: 3C2-B2B and the UI can switch on it.
enum StagedVerificationCode {
  /// The session does not point at a B1-style staged database path.
  invalidSession,

  /// The staged database file does not exist.
  databaseMissing,

  /// Exists but cannot be read (directory, permission, I/O error).
  databaseUnreadable,

  /// Size or SHA-256 differs from what B1 recorded.
  fileModified,

  /// Not a usable single-file SQLite database (bad header, cannot open,
  /// schema unreadable).
  databaseInvalid,
  integrityCheckFailed,

  /// user_version is outside the supported range (no migration is attempted).
  unsupportedSchemaVersion,

  /// user_version differs from the version recorded by B1.
  schemaVersionMismatch,
  missingTables,
  missingIndexes,

  /// A table/index exists but its stored definition differs from the
  /// migration definition.
  schemaStructureMismatch,
  internalError,
}

/// What a successful basic verification established.
class StagedDatabaseBasicReport {
  const StagedDatabaseBasicReport({
    required this.schemaVersion,
    required this.tablesChecked,
    required this.indexesChecked,
    required this.definitionsCompared,
    required this.databaseSha256,
  });

  final int schemaVersion;
  final int tablesChecked;
  final int indexesChecked;

  /// Tables + indexes whose stored CREATE text matched the migration's.
  final int definitionsCompared;
  final String databaseSha256;
}

/// Outcome of [StagedDatabaseVerifier.verify]. Never throws for a bad file.
///
/// `isBasicVerified` means ONLY that the checks listed in this file passed.
/// It is not the final "verified" state of the staging pipeline (B2B).
class StagedDatabaseBasicResult {
  const StagedDatabaseBasicResult.passed(StagedDatabaseBasicReport this.report)
      : code = null,
        message = null;
  const StagedDatabaseBasicResult.failed({
    required StagedVerificationCode this.code,
    required String this.message,
  }) : report = null;

  final StagedDatabaseBasicReport? report;
  final StagedVerificationCode? code;
  final String? message;

  bool get isBasicVerified => report != null;
}

class _Reject implements Exception {
  _Reject(this.code, this.message);
  final StagedVerificationCode code;
  final String message;
}

/// SQL used only by this verifier (constants so tools/ can replay them).
class StagedVerifySql {
  /// Stored definitions of user tables and indexes. Auto-indexes
  /// (`sqlite_autoindex_*`, NULL sql) are excluded.
  static const String schemaObjects = "SELECT type, name, tbl_name, sql "
      "FROM sqlite_master WHERE type IN ('table', 'index') "
      "AND name NOT LIKE 'sqlite_%' ORDER BY type, name";
}

/// One table/index defined by the migrations.
class ExpectedSchemaObject {
  const ExpectedSchemaObject(this.type, this.name, this.table, this.sql);
  final String type; // 'table' | 'index'
  final String name;
  final String table;

  /// Whitespace-normalised CREATE statement exactly as in the migration.
  final String sql;
}

final RegExp _createRe = RegExp(
    r'^CREATE\s+(?:UNIQUE\s+)?(TABLE|INDEX)\s+(\w+)(?:\s+ON\s+(\w+))?',
    caseSensitive: false);

/// Collapses runs of whitespace; SQLite stores the CREATE text verbatim.
String normalizeSchemaSql(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ');

/// Tables and indexes created by `brainMigrations` up to [version], in
/// migration order. Derived from the real migration statements; nothing here
/// is hand-written.
List<ExpectedSchemaObject> expectedSchemaObjects(int version) {
  final out = <ExpectedSchemaObject>[];
  for (final m in brainMigrations) {
    if (m.version > version) break;
    for (final stmt in m.statements) {
      final match = _createRe.firstMatch(stmt.trim());
      if (match == null) continue; // INSERT etc.
      final type = match.group(1)!.toLowerCase();
      final name = match.group(2)!;
      out.add(ExpectedSchemaObject(
          type, name, type == 'table' ? name : match.group(3)!,
          normalizeSchemaSql(stmt)));
    }
  }
  return out;
}

/// Opens a staged database independently and runs the basic checks.
class StagedDatabaseVerifier {
  const StagedDatabaseVerifier();

  Future<StagedDatabaseBasicResult> verify(StagedBackup session) async {
    try {
      final file = _locate(session);
      final sha = await _checkFile(file, session);
      final report = _inspect(file, session, sha);
      return StagedDatabaseBasicResult.passed(report);
    } on _Reject catch (r) {
      return StagedDatabaseBasicResult.failed(code: r.code, message: r.message);
    } catch (_) {
      return const StagedDatabaseBasicResult.failed(
          code: StagedVerificationCode.internalError,
          message: 'Unexpected verification error');
    }
  }

  /// 1. The path must be `<...>/staged-<id>/brain-staged.sqlite` and equal
  /// the session's own directory + the constant B1 file name.
  File _locate(StagedBackup session) {
    final sep = Platform.pathSeparator;
    final expected = '${session.sessionDirectory}$sep$kStagedDatabaseFileName';
    final dirName = session.sessionDirectory.split(sep).where((s) => s.isNotEmpty).lastOrNull ?? '';
    if (session.databasePath != expected ||
        !dirName.startsWith(kStagedPrefix) ||
        session.databaseSizeBytes < 0) {
      throw _Reject(StagedVerificationCode.invalidSession,
          'The staging session does not describe a staged database');
    }
    return File(session.databasePath);
  }

  /// 2+3. Existence, readability, recorded size/SHA-256, SQLite header.
  Future<String> _checkFile(File file, StagedBackup session) async {
    try {
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        throw _Reject(StagedVerificationCode.databaseMissing,
            'The staged database file does not exist');
      }
      if (type != FileSystemEntityType.file) {
        throw _Reject(StagedVerificationCode.databaseUnreadable,
            'The staged database path is not a regular file');
      }
      final size = await file.length();
      if (size != session.databaseSizeBytes) {
        throw _Reject(StagedVerificationCode.fileModified,
            'The staged database size differs from the staging record');
      }
      final digest = (await sha256.bind(file.openRead()).first).toString();
      if (digest != session.databaseSha256) {
        throw _Reject(StagedVerificationCode.fileModified,
            'The staged database checksum differs from the staging record');
      }
      final raf = await file.open();
      try {
        final h = await raf.read(100);
        const magic = 'SQLite format 3\u0000';
        if (h.length < 100 || String.fromCharCodes(h.sublist(0, 16)) != magic) {
          throw _Reject(StagedVerificationCode.databaseInvalid,
              'The staged file is not a SQLite database');
        }
        // 1/1 = rollback-journal mode; 2 = WAL, which would need a -wal file.
        if (h[18] != 1 || h[19] != 1) {
          throw _Reject(StagedVerificationCode.databaseInvalid,
              'The staged database is not a single-file (non-WAL) database');
        }
      } finally {
        await raf.close();
      }
      return digest;
    } on FileSystemException {
      throw _Reject(StagedVerificationCode.databaseUnreadable,
          'The staged database file cannot be read');
    }
  }

  /// 4-9. One independent read-only handle, always disposed.
  StagedDatabaseBasicReport _inspect(
      File file, StagedBackup session, String sha) {
    final Database db;
    try {
      db = sqlite3.open(file.path, mode: OpenMode.readOnly);
    } catch (_) {
      throw _Reject(StagedVerificationCode.databaseInvalid,
          'The staged file cannot be opened as a database');
    }
    try {
      // 4. readability of the schema
      final ResultSet objects;
      try {
        objects = db.select(StagedVerifySql.schemaObjects);
      } on SqliteException {
        throw _Reject(StagedVerificationCode.databaseInvalid,
            'The staged database schema cannot be read');
      }

      // 5. integrity
      try {
        final integrity = db.select(BackupSql.integrityCheck);
        if (integrity.length != 1 || integrity.first.values.first != 'ok') {
          throw _Reject(StagedVerificationCode.integrityCheckFailed,
              'SQLite integrity_check failed '
              '(${integrity.length} problem(s) reported)');
        }
      } on SqliteException {
        throw _Reject(StagedVerificationCode.integrityCheckFailed,
            'SQLite could not complete the integrity check');
      }

      // 6. schema version (no migration, ever)
      final int version;
      try {
        version = db.select(BackupSql.userVersion).first.values.first as int;
      } on SqliteException {
        throw _Reject(StagedVerificationCode.databaseInvalid,
            'The staged database version cannot be read');
      }
      if (!isSupportedSchemaVersion(version)) {
        throw _Reject(
            StagedVerificationCode.unsupportedSchemaVersion,
            'Unsupported schema version $version '
            '(supported: 1..$kLatestSupportedSchemaVersion); '
            'the staged database is not migrated by this check');
      }
      if (version != session.sourceSchemaVersion) {
        throw _Reject(StagedVerificationCode.schemaVersionMismatch,
            'Database user_version $version differs from the staging record '
            '(${session.sourceSchemaVersion})');
      }

      final stored = <String, ({String table, String? sql})>{
        for (final r in objects)
          '${r['type']}:${r['name']}':
              (table: r['tbl_name'] as String, sql: r['sql'] as String?),
      };

      // 7. tables
      final requiredTables = kRequiredTablesBySchemaVersion[version]!;
      final missingTables = requiredTables
          .where((t) => !stored.containsKey('table:$t'))
          .toList()
        ..sort();
      if (missingTables.isNotEmpty) {
        throw _Reject(StagedVerificationCode.missingTables,
            'Required tables are missing: ${missingTables.join(', ')}');
      }

      // 8. indexes
      final expected = expectedSchemaObjects(version);
      final indexes = expected.where((o) => o.type == 'index').toList();
      final missingIndexes = indexes
          .where((o) => !stored.containsKey('index:${o.name}'))
          .map((o) => o.name)
          .toList()
        ..sort();
      if (missingIndexes.isNotEmpty) {
        throw _Reject(StagedVerificationCode.missingIndexes,
            'Expected indexes are missing: ${missingIndexes.join(', ')}');
      }

      // 9. stored definitions == migration definitions
      final mismatched = <String>[];
      for (final o in expected) {
        final s = stored['${o.type}:${o.name}'];
        if (s == null) {
          mismatched.add(o.name); // a migration table outside the required map
        } else if (s.sql == null ||
            normalizeSchemaSql(s.sql!) != o.sql ||
            s.table != o.table) {
          mismatched.add(o.name);
        }
      }
      if (mismatched.isNotEmpty) {
        mismatched.sort();
        throw _Reject(StagedVerificationCode.schemaStructureMismatch,
            'Definition differs from the schema for: ${mismatched.join(', ')}');
      }

      return StagedDatabaseBasicReport(
        schemaVersion: version,
        tablesChecked: requiredTables.length,
        indexesChecked: indexes.length,
        definitionsCompared: expected.length,
        databaseSha256: sha,
      );
    } finally {
      db.dispose();
    }
  }
}
