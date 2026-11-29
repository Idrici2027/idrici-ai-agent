import 'dart:convert' show utf8;
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart' show sha256;
import 'package:sqlite3/sqlite3.dart';

import 'backup_sql.dart';
import 'backup_staged_verifier.dart'
    show StagedDatabaseVerifier, StagedVerificationCode;
import 'backup_staging.dart' show StagedBackup;
import 'backup_validator.dart' show kRequiredTablesBySchemaVersion;

// Part 3C2-B2B1 — Relationship and record-integrity verification of a STAGED
// database.
//
// SCOPE: given the [StagedBackup] produced by 3C2-B1, run the 3C2-B2A basic
// verification ([StagedDatabaseVerifier], reused unchanged, always first), then
// open `brain-staged.sqlite` as an INDEPENDENT, READ-ONLY SQLite handle and
// verify the relationships between Memories, Knowledge, Experiences and
// Skills:
//   1 tables        every table taking part in a relationship exists
//   2 queryable     every relationship can be queried (count + join)
//   3 references    referenced records exist (record -> project / task)
//   4 orphans       no link row points at a missing record
//   5 foreign keys  PRAGMA foreign_key_check reports nothing (when supported)
//   6 accessible    every record's id, timestamps and metadata are readable
//                   and well formed
//   7 preservation  (only when a baseline is supplied) table counts,
//                   relationship counts and record IDs equal the baseline
//
// The relationship graph is DERIVED from the staged database's own schema
// (`PRAGMA foreign_key_list` / `table_info`), restricted to foreign keys that
// touch one of the four entity tables. No relationship table or column name
// is written by hand here. (B2A already proved that the stored schema equals
// the migrations' schema.)
//
// ALL checks run; every failure is collected. The result is "verified" only
// when no mandatory check failed. Nothing is repaired: the database is never
// written, no record is modified to make a check pass.
//
// NOT DONE HERE (Part 3C2-B2B2 and later): wiring into the staging workflow,
// session lifecycle, writing "verified" into the session metadata,
// brain_id policy, migration, activation, replacement of the live database,
// rollback, device migration, cloud sync. This file imports neither
// BrainDatabase nor BrainStorage: the application's active database is never
// reachable from here. It never writes a file, never logs, and never
// changes [StagedBackup.verified].
//
// Messages and reports carry codes, table/column names and counts only; never
// row content, record ids or raw SQLite messages.

/// Tables whose relationships are verified (Memories, Knowledge, Experiences,
/// Skills). Foreign keys that touch none of them (e.g. tasks -> projects) are
/// still covered by the database-wide foreign_key_check, not by edge checks.
const Set<String> kRelationshipEntityTables = {
  'memories',
  'knowledge',
  'experiences',
  'skills',
};

/// Why relationship verification failed. Stable: B2B2 and the UI can switch on it.
enum StagedRelationshipCode {
  /// The 3C2-B2A basic verification failed; see `basicCode`.
  basicVerificationFailed,

  /// The staged file could not be opened read-only after basic verification.
  databaseUnavailable,

  /// A table needed by a relationship is missing.
  missingRelationshipTables,

  /// A relationship could not be queried.
  relationshipQueryFailed,

  /// A record points at a project/task/... record that does not exist.
  missingReferences,

  /// A link row points at a record that does not exist.
  orphanedRelationships,

  /// PRAGMA foreign_key_check reported violations.
  foreignKeyCheckFailed,

  /// A record's id, timestamp or metadata is missing or malformed.
  recordsInaccessible,

  /// Record IDs differ from the baseline.
  recordIdsChanged,

  /// Table or relationship counts differ from the baseline.
  countsChanged,
  internalError,
}

/// 'link' = a table whose primary key is made of foreign keys (many-to-many
/// link table); 'reference' = an ordinary nullable/required foreign key on a
/// record table.
enum StagedRelationshipKind { link, reference }

/// One relationship type found in the staged schema.
class StagedRelationshipEdge {
  const StagedRelationshipEdge({
    required this.kind,
    required this.childTable,
    required this.childColumns,
    required this.parentTable,
    required this.parentColumns,
  });

  final StagedRelationshipKind kind;
  final String childTable;
  final List<String> childColumns;
  final String parentTable;
  final List<String> parentColumns;

  /// Stable key, e.g. `knowledge_memories.knowledge_id->knowledge`.
  String get key => '$childTable.${childColumns.join('+')}->$parentTable';
}

/// Per-relationship numbers.
class StagedRelationshipEdgeReport {
  const StagedRelationshipEdgeReport({
    required this.edge,
    required this.rows,
    required this.dangling,
    required this.joined,
    required this.queryable,
  });

  final StagedRelationshipEdge edge;

  /// Rows of the child table that carry this relationship (all key columns not NULL).
  final int rows;

  /// Rows whose referenced record does not exist. For a 'link' edge these
  /// are orphaned relationships; for a 'reference' edge, missing references.
  final int dangling;

  /// Rows that join to an existing referenced record.
  final int joined;
  final bool queryable;
}

class StagedForeignKeyResult {
  const StagedForeignKeyResult({
    required this.supported,
    required this.violations,
    required this.violationsByTable,
  });

  /// False when SQLite could not run PRAGMA foreign_key_check.
  final bool supported;
  final int violations;
  final Map<String, int> violationsByTable;
}

class StagedTableAccessibility {
  const StagedTableAccessibility({
    required this.table,
    required this.rows,
    required this.inaccessibleRows,
  });
  final String table;
  final int rows;

  /// Rows with an empty/non-text id, a non-date timestamp or invalid metadata.
  final int inaccessibleRows;
}

/// Values a later stage knows from OUTSIDE the staged file (e.g. the backup
/// manifest's `tableCounts`, or a capture of the source database). Without a
/// baseline, the preservation checks are not run and the report says so.
class StagedRelationshipBaseline {
  const StagedRelationshipBaseline({
    required this.tableCounts,
    this.relationshipCounts,
    this.recordIdDigests,
  });

  /// table name -> row count (the manifest's `database.tableCounts`).
  final Map<String, int> tableCounts;

  /// [StagedRelationshipEdge.key] -> number of rows carrying the relationship.
  final Map<String, int>? relationshipCounts;

  /// table name -> SHA-256 over its sorted primary-key values.
  final Map<String, String>? recordIdDigests;
}

/// What relationship verification established (also produced on failure,
/// as far as the checks got).
class StagedRelationshipReport {
  const StagedRelationshipReport({
    required this.schemaVersion,
    required this.relationshipsApplicable,
    required this.tablesChecked,
    required this.relationships,
    required this.foreignKeys,
    required this.accessibility,
    required this.baselineCompared,
    required this.recordIdDigests,
    required this.databaseSha256,
  });

  final int schemaVersion;

  /// False for a schema without the entity tables (v1): nothing to verify.
  final bool relationshipsApplicable;
  final List<String> tablesChecked;
  final List<StagedRelationshipEdgeReport> relationships;
  final StagedForeignKeyResult foreignKeys;
  final List<StagedTableAccessibility> accessibility;

  /// True only when a baseline was supplied and compared.
  final bool baselineCompared;

  /// table -> digest of its sorted primary-key values (hashes only).
  final Map<String, String> recordIdDigests;
  final String databaseSha256;

  int get relationshipTypesChecked => relationships.length;
  int get missingReferenceCount => relationships
      .where((r) => r.edge.kind == StagedRelationshipKind.reference)
      .fold(0, (a, r) => a + r.dangling);
  int get orphanedRelationshipCount => relationships
      .where((r) => r.edge.kind == StagedRelationshipKind.link)
      .fold(0, (a, r) => a + r.dangling);
}

class StagedRelationshipFailure {
  const StagedRelationshipFailure(this.code, this.message);
  final StagedRelationshipCode code;
  final String message;
}

/// Outcome of [StagedRelationshipVerifier.verify]. Never throws for a bad file.
///
/// `isRelationshipVerified` means ONLY that the checks listed in this file
/// passed. It is not the final "verified" state of the staging pipeline.
class StagedRelationshipResult {
  const StagedRelationshipResult._({
    required this.report,
    required this.failures,
    this.basicCode,
  });

  const StagedRelationshipResult.passed(StagedRelationshipReport this.report)
      : failures = const [],
        basicCode = null;

  const StagedRelationshipResult.basicFailed({
    required StagedVerificationCode this.basicCode,
    required String message,
  })  : report = null,
        failures = const [
          StagedRelationshipFailure(
              StagedRelationshipCode.basicVerificationFailed,
              'Basic staged-database verification failed'),
        ];

  const StagedRelationshipResult.failed({
    required StagedRelationshipReport? this.report,
    required List<StagedRelationshipFailure> this.failures,
  }) : basicCode = null;

  /// Present when the staged database was inspected, also on failure.
  final StagedRelationshipReport? report;

  /// Every failed mandatory check, in check order. Empty only on success.
  final List<StagedRelationshipFailure> failures;

  /// Set only when [StagedRelationshipCode.basicVerificationFailed].
  final StagedVerificationCode? basicCode;

  bool get isRelationshipVerified => failures.isEmpty && report != null;

  /// The first failure's code (null on success).
  StagedRelationshipCode? get code => failures.isEmpty ? null : failures.first.code;
}

/// SQL used only by this verifier (templates so tools/ can replay them).
class StagedRelationshipSql {
  static String foreignKeyList(String table) =>
      'PRAGMA foreign_key_list(${quote(table)})';
  static String tableInfo(String table) => 'PRAGMA table_info(${quote(table)})';

  static String quote(String id) => '"${id.replaceAll('"', '""')}"';

  /// Rows of [child] that carry the relationship.
  static String edgeRows(String child, List<String> cols) =>
      'SELECT COUNT(*) AS n FROM ${quote(child)} WHERE '
      '${cols.map((c) => '${quote(c)} IS NOT NULL').join(' AND ')}';

  /// Rows that join to an existing referenced record.
  static String edgeJoined(
          String child, List<String> cols, String parent, List<String> pcols) =>
      'SELECT COUNT(*) AS n FROM ${quote(child)} AS c JOIN ${quote(parent)} AS p ON '
      '${[for (var i = 0; i < cols.length; i++) 'c.${quote(cols[i])} = p.${quote(pcols[i])}'].join(' AND ')}';

  /// Rows whose referenced record does not exist.
  static String edgeDangling(
          String child, List<String> cols, String parent, List<String> pcols) =>
      'SELECT COUNT(*) AS n FROM ${quote(child)} AS c WHERE '
      '${cols.map((x) => 'c.${quote(x)} IS NOT NULL').join(' AND ')} AND NOT EXISTS ('
      'SELECT 1 FROM ${quote(parent)} AS p WHERE '
      '${[for (var i = 0; i < cols.length; i++) 'p.${quote(pcols[i])} = c.${quote(cols[i])}'].join(' AND ')})';

  /// Rows of [table] whose id / timestamps / metadata are not usable.
  /// [conditions] are built from the table's real columns.
  static String inaccessible(String table, List<String> conditions) =>
      'SELECT COUNT(*) AS n FROM ${quote(table)} WHERE '
      '${conditions.map((c) => '($c)').join(' OR ')}';

  static String idRows(String table, List<String> pk) =>
      'SELECT ${pk.map(quote).join(', ')} FROM ${quote(table)} '
      'ORDER BY ${pk.map(quote).join(', ')}';
}

class _Column {
  const _Column(this.name, this.pk);
  final String name;
  final int pk; // 0 = not part of the primary key, else 1-based position
}

List<_Column> _columns(Database db, String table) => [
      for (final r in db.select(StagedRelationshipSql.tableInfo(table)))
        _Column(r['name'] as String, r['pk'] as int),
    ];

List<String> _primaryKey(Database db, String table) {
  final pk = _columns(db, table).where((c) => c.pk > 0).toList()
    ..sort((a, b) => a.pk.compareTo(b.pk));
  return pk.map((c) => c.name).toList();
}

/// Relationship types of the staged schema that touch an entity table.
List<StagedRelationshipEdge> _discoverEdges(Database db, Set<String> tables) {
  final edges = <StagedRelationshipEdge>[];
  for (final child in (tables.toList()..sort())) {
    final byId = <int, List<Row>>{};
    for (final r in db.select(StagedRelationshipSql.foreignKeyList(child))) {
      byId.putIfAbsent(r['id'] as int, () => []).add(r);
    }
    if (byId.isEmpty) continue;
    final pkCols = _primaryKey(db, child).toSet();
    final fkChildCols = {
      for (final rows in byId.values)
        for (final r in rows) r['from'] as String,
    };
    // A link table: >= 2 foreign keys and its whole primary key is made of them.
    final isLink =
        byId.length >= 2 && pkCols.isNotEmpty && pkCols.every(fkChildCols.contains);
    final ids = byId.keys.toList()..sort();
    for (final id in ids) {
      final rows = byId[id]!..sort((a, b) => (a['seq'] as int).compareTo(b['seq'] as int));
      final parent = rows.first['table'] as String;
      if (!kRelationshipEntityTables.contains(child) &&
          !kRelationshipEntityTables.contains(parent)) {
        continue;
      }
      final from = [for (final r in rows) r['from'] as String];
      final List<String> to;
      if (rows.every((r) => r['to'] != null)) {
        to = [for (final r in rows) r['to'] as String];
      } else {
        to = tables.contains(parent) ? _primaryKey(db, parent) : <String>[];
      }
      edges.add(StagedRelationshipEdge(
        kind: isLink ? StagedRelationshipKind.link : StagedRelationshipKind.reference,
        childTable: child,
        childColumns: from,
        parentTable: parent,
        parentColumns: to,
      ));
    }
  }
  return edges;
}

/// SHA-256 over the sorted primary-key values of [table] (record ids only
/// ever leave this function as a hash).
String _idDigest(Database db, String table) {
  final pk = _primaryKey(db, table);
  final bytes = BytesBuilder(copy: false);
  for (final r in db.select(StagedRelationshipSql.idRows(table, pk))) {
    bytes.add(utf8.encode('${[for (final c in pk) '${r[c]}'].join('\u0000')}\n'));
  }
  return sha256.convert(bytes.takeBytes()).toString();
}

/// Opens a staged database independently and verifies its relationships.
class StagedRelationshipVerifier {
  const StagedRelationshipVerifier(
      {this.basicVerifier = const StagedDatabaseVerifier()});

  final StagedDatabaseVerifier basicVerifier;

  Future<StagedRelationshipResult> verify(
    StagedBackup session, {
    StagedRelationshipBaseline? baseline,
  }) async {
    try {
      final basic = await basicVerifier.verify(session);
      if (!basic.isBasicVerified) {
        return StagedRelationshipResult.basicFailed(
            basicCode: basic.code!, message: basic.message!);
      }
      return _inspect(session, basic.report!.schemaVersion,
          basic.report!.databaseSha256, baseline);
    } catch (_) {
      return const StagedRelationshipResult.failed(report: null, failures: [
        StagedRelationshipFailure(StagedRelationshipCode.internalError,
            'Unexpected relationship verification error'),
      ]);
    }
  }

  /// Captures baseline values from a database handle (read-only SELECTs
  /// only). Intended for a SNAPSHOT or a staged copy, never for the live
  /// database. Used by tests and by later stages that hold the source file.
  static StagedRelationshipBaseline captureBaseline(Database db) {
    final version = db.select(BackupSql.userVersion).first.values.first as int;
    final required = kRequiredTablesBySchemaVersion[version] ?? <String>{};
    final present = {
      for (final r in db.select(BackupSql.listTables)) r['name'] as String,
    };
    final counts = <String, int>{
      for (final t in present)
        t: db.select(BackupSql.countRows(t)).first['n'] as int,
    };
    final applicable = required.containsAll(kRelationshipEntityTables);
    final edges = applicable
        ? _discoverEdges(db, required.where(present.contains).toSet())
        : <StagedRelationshipEdge>[];
    return StagedRelationshipBaseline(
      tableCounts: counts,
      relationshipCounts: {
        for (final e in edges)
          e.key: db
              .select(StagedRelationshipSql.edgeRows(e.childTable, e.childColumns))
              .first['n'] as int,
      },
      recordIdDigests: {
        for (final t in _scopeTables(edges)) t: _idDigest(db, t),
      },
    );
  }

  static Set<String> _scopeTables(List<StagedRelationshipEdge> edges) => {
        ...kRelationshipEntityTables,
        for (final e in edges) ...[e.childTable, e.parentTable],
      };

  StagedRelationshipResult _inspect(StagedBackup session, int version,
      String sha, StagedRelationshipBaseline? baseline) {
    final Database db;
    try {
      db = sqlite3.open(session.databasePath, mode: OpenMode.readOnly);
    } catch (_) {
      return const StagedRelationshipResult.failed(report: null, failures: [
        StagedRelationshipFailure(StagedRelationshipCode.databaseUnavailable,
            'The staged database cannot be opened for relationship verification'),
      ]);
    }
    try {
      final failures = <StagedRelationshipFailure>[];
      final required = kRequiredTablesBySchemaVersion[version] ?? <String>{};
      final present = {
        for (final r in db.select(BackupSql.listTables)) r['name'] as String,
      };

      // A schema without the entity tables (v1) has no relationships.
      if (!required.containsAll(kRelationshipEntityTables)) {
        return StagedRelationshipResult.passed(StagedRelationshipReport(
          schemaVersion: version,
          relationshipsApplicable: false,
          tablesChecked: const [],
          relationships: const [],
          foreignKeys: _foreignKeyAudit(db),
          accessibility: const [],
          baselineCompared: false,
          recordIdDigests: const {},
          databaseSha256: sha,
        ));
      }

      // 1. tables taking part in relationships
      final edges = _discoverEdges(db, required.where(present.contains).toSet());
      final scope = _scopeTables(edges);
      final missing = scope.where((t) => !present.contains(t)).toList()..sort();
      if (missing.isNotEmpty) {
        failures.add(StagedRelationshipFailure(
            StagedRelationshipCode.missingRelationshipTables,
            'Relationship tables are missing: ${missing.join(', ')}'));
      }

      // 2-4. queryability, missing references, orphans
      final reports = <StagedRelationshipEdgeReport>[];
      final unqueryable = <String>[];
      for (final e in edges) {
        var rows = 0, dangling = 0, joined = 0;
        var ok = e.parentColumns.length == e.childColumns.length &&
            present.contains(e.childTable) &&
            present.contains(e.parentTable);
        if (ok) {
          try {
            rows = db
                .select(StagedRelationshipSql.edgeRows(e.childTable, e.childColumns))
                .first['n'] as int;
            joined = db
                .select(StagedRelationshipSql.edgeJoined(
                    e.childTable, e.childColumns, e.parentTable, e.parentColumns))
                .first['n'] as int;
            dangling = db
                .select(StagedRelationshipSql.edgeDangling(
                    e.childTable, e.childColumns, e.parentTable, e.parentColumns))
                .first['n'] as int;
          } on SqliteException {
            ok = false;
          }
        }
        if (!ok) unqueryable.add(e.key);
        reports.add(StagedRelationshipEdgeReport(
            edge: e, rows: rows, dangling: dangling, joined: joined, queryable: ok));
      }
      if (unqueryable.isNotEmpty) {
        failures.add(StagedRelationshipFailure(
            StagedRelationshipCode.relationshipQueryFailed,
            'Relationships cannot be queried: ${unqueryable.join(', ')}'));
      }
      final refs = reports
          .where((r) => r.queryable && r.edge.kind == StagedRelationshipKind.reference && r.dangling > 0);
      if (refs.isNotEmpty) {
        failures.add(StagedRelationshipFailure(
            StagedRelationshipCode.missingReferences,
            'Referenced records are missing: '
            '${refs.map((r) => '${r.edge.key} (${r.dangling})').join(', ')}'));
      }
      final orphans = reports
          .where((r) => r.queryable && r.edge.kind == StagedRelationshipKind.link && r.dangling > 0);
      if (orphans.isNotEmpty) {
        failures.add(StagedRelationshipFailure(
            StagedRelationshipCode.orphanedRelationships,
            'Orphaned relationships: '
            '${orphans.map((r) => '${r.edge.key} (${r.dangling})').join(', ')}'));
      }

      // 5. foreign-key audit
      final fk = _foreignKeyAudit(db);
      if (fk.supported && fk.violations > 0) {
        failures.add(StagedRelationshipFailure(
            StagedRelationshipCode.foreignKeyCheckFailed,
            'foreign_key_check reported ${fk.violations} violation(s) in: '
            '${(fk.violationsByTable.keys.toList()..sort()).join(', ')}'));
      }

      // 6. record accessibility (id, timestamps, metadata)
      final access = <StagedTableAccessibility>[];
      final inaccessible = <String>[];
      for (final t in (scope.where(present.contains).toList()..sort())) {
        final cols = _columns(db, t);
        final names = {for (final c in cols) c.name};
        final conditions = <String>[];
        for (final c in cols.where((c) => c.pk > 0)) {
          final q = StagedRelationshipSql.quote(c.name);
          conditions.add("$q IS NULL OR typeof($q) != 'text' OR length($q) = 0");
        }
        for (final n in const ['created_at', 'updated_at']) {
          if (!names.contains(n)) continue;
          final q = StagedRelationshipSql.quote(n);
          conditions.add("typeof($q) != 'text' OR strftime('%s', $q) IS NULL");
        }
        if (names.contains('metadata')) {
          const q = '"metadata"';
          conditions.add("typeof($q) != 'text' OR NOT json_valid($q)");
        }
        final total = db.select(BackupSql.countRows(t)).first['n'] as int;
        var bad = 0;
        if (conditions.isNotEmpty) {
          try {
            bad = db.select(StagedRelationshipSql.inaccessible(t, conditions)).first['n'] as int;
          } on SqliteException {
            bad = total; // the columns cannot even be read
          }
        }
        if (bad > 0) inaccessible.add('$t ($bad)');
        access.add(StagedTableAccessibility(table: t, rows: total, inaccessibleRows: bad));
      }
      if (inaccessible.isNotEmpty) {
        failures.add(StagedRelationshipFailure(
            StagedRelationshipCode.recordsInaccessible,
            'Records with unreadable id/timestamp/metadata: ${inaccessible.join(', ')}'));
      }

      // 7. preservation against the baseline (only when one was supplied)
      final digests = <String, String>{
        for (final t in (scope.where(present.contains).toList()..sort()))
          t: _idDigest(db, t),
      };
      if (baseline != null) {
        final badCounts = <String>[];
        for (final entry in baseline.tableCounts.entries) {
          if (!present.contains(entry.key)) {
            badCounts.add('${entry.key} (expected ${entry.value}, table absent)');
            continue;
          }
          final n = db.select(BackupSql.countRows(entry.key)).first['n'] as int;
          if (n != entry.value) badCounts.add('${entry.key} (expected ${entry.value}, found $n)');
        }
        final rc = baseline.relationshipCounts;
        if (rc != null) {
          final actual = {for (final r in reports) r.edge.key: r.rows};
          for (final entry in rc.entries) {
            final n = actual[entry.key];
            if (n != entry.value) {
              badCounts.add('${entry.key} (expected ${entry.value}, found ${n ?? 'absent'})');
            }
          }
        }
        if (badCounts.isNotEmpty) {
          failures.add(StagedRelationshipFailure(StagedRelationshipCode.countsChanged,
              'Counts differ from the baseline: ${badCounts.join(', ')}'));
        }
        final bd = baseline.recordIdDigests;
        if (bd != null) {
          final badIds = <String>[
            for (final entry in bd.entries)
              if (digests[entry.key] != entry.value) entry.key,
          ]..sort();
          if (badIds.isNotEmpty) {
            failures.add(StagedRelationshipFailure(StagedRelationshipCode.recordIdsChanged,
                'Record IDs differ from the baseline in: ${badIds.join(', ')}'));
          }
        }
      }

      final report = StagedRelationshipReport(
        schemaVersion: version,
        relationshipsApplicable: true,
        tablesChecked: scope.where(present.contains).toList()..sort(),
        relationships: reports,
        foreignKeys: fk,
        accessibility: access,
        baselineCompared: baseline != null,
        recordIdDigests: digests,
        databaseSha256: sha,
      );
      return failures.isEmpty
          ? StagedRelationshipResult.passed(report)
          : StagedRelationshipResult.failed(report: report, failures: failures);
    } on SqliteException {
      return const StagedRelationshipResult.failed(report: null, failures: [
        StagedRelationshipFailure(StagedRelationshipCode.relationshipQueryFailed,
            'The staged database could not be queried'),
      ]);
    } finally {
      db.dispose();
    }
  }

  StagedForeignKeyResult _foreignKeyAudit(Database db) {
    try {
      final rows = db.select(BackupSql.foreignKeyCheck);
      final by = <String, int>{};
      for (final r in rows) {
        by.update(r['table'] as String, (n) => n + 1, ifAbsent: () => 1);
      }
      return StagedForeignKeyResult(
          supported: true, violations: rows.length, violationsByTable: by);
    } on SqliteException {
      return const StagedForeignKeyResult(
          supported: false, violations: 0, violationsByTable: {});
    }
  }
}
