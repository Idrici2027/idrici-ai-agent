import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data' show BytesBuilder, ByteData;

import 'package:crypto/crypto.dart' show sha256;
import 'package:sqlite3/sqlite3.dart';

import '../brain/experience_sql.dart' show ExperienceSql;
import '../brain/knowledge_sql.dart' show KnowledgeSql;
import '../brain/memory_sql.dart' show MemorySql;
import '../brain/skill_sql.dart' show SkillSql;
import 'backup_brain_restore.dart' show BrainRestoreDeletionPlan;
import 'backup_migration_import.dart' show ImportedMigrationPackage;
import 'backup_migration_schema_upgrade.dart' show SchemaUpgradeResult;
import 'backup_migration_upgrade_verification.dart'
    show PostUpgradeVerification, UpgradedDatabaseVerifier;
import 'backup_sql.dart';
import 'backup_staged_relationships.dart'
    show
        StagedRelationshipBaseline,
        StagedRelationshipResult,
        StagedRelationshipSql,
        StagedRelationshipVerifier,
        kRelationshipEntityTables;
import 'backup_staging.dart' show StagedBackup;

// MIGRATION DATA PRESERVATION validation (READ-ONLY).
//
// SCOPE: after [MigrationSchemaUpgrader] (B57) upgraded the staged database
// and [UpgradedDatabaseVerifier] (B58) found it sound, answer with ONE
// explicit result whether the critical records of the ORIGINAL database (the
// imported package's database, i.e. "before") are all still present and
// unchanged in the MIGRATED database (the staged session, i.e. "after").
// Nothing is opened for writing, repaired, migrated, copied, moved,
// activated or deleted; the Live database is never touched.
//
// COMPARED, per table (memories, knowledge, experiences and skills are the
// core tables; their link tables, projects, tasks and brain_meta are compared
// the same way because those records reference each other):
//   * the table exists in the migrated database;
//   * every column of the original table still exists (a dropped column is
//     lost data); columns ADDED by the migration are ignored; the columns the
//     repositories read ([MemorySql.columns], [KnowledgeSql.columns],
//     [ExperienceSql.columns], [SkillSql.columns]) must all exist;
//   * every original record (matched by primary key) exists in the migrated
//     table  -> otherwise MISSING;
//   * every value of every original column equals the original value, type
//     included (one SHA-256 over a canonical encoding of the row)
//     -> otherwise ALTERED;
//   * the migrated table holds no record the original did not have
//     -> otherwise ADDED (a schema migration never invents records).
// A table that does not exist in the original schema (e.g. an older version
// before the entity tables) has nothing to preserve: `notApplicable`.
// `schema_migrations` is an audit log that a migration legitimately extends;
// it is not compared.
//
// REUSED: [UpgradedDatabaseVerifier] (B58) runs first as the gate (staged
// database sound, imported database still the imported bytes); no record is
// compared when it fails. [StagedRelationshipVerifier] (B2B1) then checks the
// migrated database's relationships and, through its existing baseline
// (`captureBaseline`, taken read-only from the original), table counts,
// relationship counts and record-id digests. The repositories' own column
// lists are reused (see above). The repositories themselves are not opened:
// they need a read-write `BrainDatabase` that migrates on open.
//
// READ-ONLY PROOF: both files are opened with `OpenMode.readOnly` and
// `PRAGMA query_only`; afterwards their size and SHA-256 are recomputed and
// compared with the recorded ones (`originalUnchanged`, `migratedUnchanged`).
//
// PRIVACY: codes, table/column names and counts only. Record ids are
// returned only when [recordIdLimit] > 0 (up to that many per table and
// kind); record content is never returned.
//
// MEMORY: the original's rows are held as key -> 64-char digest (not content).
//
// Not wired into any flow (out of scope).

/// Core tables whose records must be preserved.
const List<String> kPreservationCoreTables = [
  'memories',
  'knowledge',
  'experiences',
  'skills',
];

enum DataPreservationStatus { preserved, failed }

enum TablePreservationStatus { preserved, notApplicable, failed }

enum DataPreservationIssueCode {
  /// The given [SchemaUpgradeResult] is not a success / has no session.
  upgradeNotSuccessful,

  /// B58 verification failed: nothing was compared.
  postUpgradeVerificationFailed,
  originalUnavailable,
  migratedUnavailable,

  /// The original's `user_version` is not the imported package's version.
  originalSchemaMismatch,

  /// The migrated schema version is lower than the original's.
  schemaVersionRegressed,

  /// A table of the original is absent from the migrated database.
  tableMissing,

  /// Columns of the original table are absent from the migrated table.
  columnsMissing,

  /// Columns the repositories read are absent from the migrated table.
  repositoryColumnsMissing,
  recordsMissing,
  recordsAltered,
  recordsAdded,

  /// Relationship verification of the migrated database failed.
  relationshipVerificationFailed,

  /// The original / migrated file no longer has its recorded size+SHA-256.
  originalModified,
  migratedModified,
  internalError,
}

class DataPreservationIssue {
  const DataPreservationIssue(this.code, this.message,
      {this.table, this.count});
  final DataPreservationIssueCode code;
  final String message;
  final String? table;
  final int? count;
}

/// Outcome for one table.
class TablePreservation {
  const TablePreservation({
    required this.table,
    required this.core,
    required this.status,
    this.beforeRows = 0,
    this.afterRows = 0,
    this.preservedRows = 0,
    this.missingRows = 0,
    this.alteredRows = 0,
    this.addedRows = 0,
    this.columnsCompared = 0,
    this.recordsCompared = false,
    this.missingColumns = const [],
    this.missingRepositoryColumns = const [],
    this.missingIds = const [],
    this.alteredIds = const [],
    this.addedIds = const [],
  });

  final String table;

  /// One of [kPreservationCoreTables].
  final bool core;
  final TablePreservationStatus status;

  /// Records in the original / migrated table.
  final int beforeRows;
  final int afterRows;

  /// Original records present and identical in the migrated table.
  final int preservedRows;
  final int missingRows;
  final int alteredRows;

  /// Migrated records the original did not have.
  final int addedRows;
  final int columnsCompared;

  /// False when records could not be matched (table or key column absent).
  final bool recordsCompared;
  final List<String> missingColumns;
  final List<String> missingRepositoryColumns;

  /// Only filled when the validator's `recordIdLimit` > 0 (capped).
  final List<String> missingIds;
  final List<String> alteredIds;
  final List<String> addedIds;

  bool get isPreserved => status != TablePreservationStatus.failed;
}

class DataPreservationResult {
  const DataPreservationResult._({
    required this.status,
    required this.issues,
    this.tables = const [],
    this.comparisonPerformed = false,
    this.originalSchemaVersion,
    this.migratedSchemaVersion,
    this.originalUnchanged,
    this.migratedUnchanged,
    this.postUpgrade,
    this.relationships,
  });

  final DataPreservationStatus status;

  /// Every problem found, in check order. Empty exactly when preserved.
  final List<DataPreservationIssue> issues;

  /// One entry per compared table, core tables first.
  final List<TablePreservation> tables;

  /// False when the gate or opening failed before any record was compared.
  final bool comparisonPerformed;
  final int? originalSchemaVersion;
  final int? migratedSchemaVersion;

  /// Size + SHA-256 recomputed after the comparison equal the recorded ones
  /// (null when not checked).
  final bool? originalUnchanged;
  final bool? migratedUnchanged;

  /// The reused B58 verification (null only when it was not reached).
  final PostUpgradeVerification? postUpgrade;

  /// The reused relationship verification of the migrated database.
  final StagedRelationshipResult? relationships;

  bool get isPreserved => status == DataPreservationStatus.preserved;
  List<DataPreservationIssueCode> get codes => [for (final i in issues) i.code];
  String get failureSummary => issues.map((i) => i.message).join('; ');

  TablePreservation? table(String name) {
    for (final t in tables) {
      if (t.table == name) return t;
    }
    return null;
  }

  TablePreservation? get memories => table('memories');
  TablePreservation? get knowledge => table('knowledge');
  TablePreservation? get experiences => table('experiences');
  TablePreservation? get skills => table('skills');

  int get missingRecords => tables.fold(0, (a, t) => a + t.missingRows);
  int get alteredRecords => tables.fold(0, (a, t) => a + t.alteredRows);
  int get addedRecords => tables.fold(0, (a, t) => a + t.addedRows);
  int get preservedRecords => tables.fold(0, (a, t) => a + t.preservedRows);

  /// Validation never modifies, repairs, activates or deletes anything.
  bool get activated => false;
}

class _Spec {
  const _Spec(this.table, {this.core = false, this.repositoryColumns = const []});
  final String table;
  final bool core;

  /// Columns the repository of this table reads.
  final List<String> repositoryColumns;
}

List<String> _split(String columns) =>
    [for (final c in columns.split(',')) c.trim()];

class MigrationDataPreservationValidator {
  MigrationDataPreservationValidator({
    UpgradedDatabaseVerifier? postUpgradeVerifier,
    StagedRelationshipVerifier relationshipVerifier =
        const StagedRelationshipVerifier(),
    this.recordIdLimit = 0,
  })  : _post = postUpgradeVerifier ?? UpgradedDatabaseVerifier(),
        _relationships = relationshipVerifier;

  final UpgradedDatabaseVerifier _post;
  final StagedRelationshipVerifier _relationships;

  /// Max record ids returned per table and kind (missing/altered/added).
  /// 0 (default): counts only, no ids leave the validator.
  final int recordIdLimit;

  static final List<_Spec> _specs = [
    _Spec('memories', core: true, repositoryColumns: _split(MemorySql.columns)),
    _Spec('knowledge',
        core: true, repositoryColumns: _split(KnowledgeSql.columns)),
    _Spec('experiences',
        core: true, repositoryColumns: _split(ExperienceSql.columns)),
    _Spec('skills', core: true, repositoryColumns: _split(SkillSql.columns)),
    const _Spec('knowledge_memories'),
    const _Spec('skill_knowledge'),
    const _Spec('skill_experiences'),
    const _Spec('projects'),
    const _Spec('tasks'),
    const _Spec('brain_meta'),
  ];

  /// Validates the session of a finished upgrade. A failed upgrade is not
  /// validated (nothing is compared).
  Future<DataPreservationResult> validateUpgrade(
      SchemaUpgradeResult upgrade, ImportedMigrationPackage original,
      {BrainRestoreDeletionPlan? deletions}) async {
    final staged = upgrade.staged;
    if (!upgrade.isSuccess || staged == null) {
      return DataPreservationResult._(
          status: DataPreservationStatus.failed,
          issues: const [
            DataPreservationIssue(DataPreservationIssueCode.upgradeNotSuccessful,
                'The schema upgrade did not succeed; nothing was compared')
          ]);
    }
    return validate(staged, original, deletions: deletions);
  }

  /// Compares the original database ([original], "before") with the migrated
  /// staged database ([migrated], "after"). Never throws.
  ///
  /// B129: [deletions] (الخطة التي طبّقتها `BrainRestoreDeletionApplier` على
  /// [migrated]) تعني أن الاستعادة حذفت **عمداً** عناصر مغطاة بعلامات حذف
  /// نهائي. «قبل» حينئذ ليس الأصل حرفياً بل **الأصل مطبَّقاً عليه الخطة نفسها**
  /// (نسخة مؤقتة خاصة داخل جلسة المرحلة، بالدالة نفسها `applyTo`)، فيبقى كل
  /// فحص كما هو (مفقود/معدَّل/مضاف، والأعداد، والعلاقات)، ولا يُعفى أي صف إلا
  /// ما ثبت أنه محذوف بعلامة. الملف الأصلي لا يُمسّ ويُتحقَّق من بصمته كما كان.
  Future<DataPreservationResult> validate(
      StagedBackup migrated, ImportedMigrationPackage original,
      {BrainRestoreDeletionPlan? deletions}) async {
    File? expectedCopy;
    final issues = <DataPreservationIssue>[];
    PostUpgradeVerification? gate;
    try {
      // 1. Gate (B58): migrated database sound, original still the import.
      gate = await _post.verify(migrated, original);
      if (!gate.isVerified) {
        issues.add(DataPreservationIssue(
            DataPreservationIssueCode.postUpgradeVerificationFailed,
            'Post-upgrade verification failed; no record was compared',
            count: gate.issues.length));
        return DataPreservationResult._(
            status: DataPreservationStatus.failed,
            issues: List.unmodifiable(issues),
            postUpgrade: gate);
      }

      // 2. Open both databases read-only.
      Database? before;
      Database? after;
      try {
        try {
          var beforePath = original.databasePath;
          if (deletions != null && deletions.hasEffect) {
            expectedCopy = File('${migrated.sessionDirectory}'
                '${Platform.pathSeparator}expected-original.sqlite');
            await File(original.databasePath).copy(expectedCopy.path);
            final copy = sqlite3.open(expectedCopy.path);
            try {
              deletions.applyTo(copy);
            } finally {
              copy.dispose();
            }
            beforePath = expectedCopy.path;
          }
          before = sqlite3.open(beforePath, mode: OpenMode.readOnly);
          before.execute('PRAGMA query_only = ON');
        } catch (_) {
          issues.add(const DataPreservationIssue(
              DataPreservationIssueCode.originalUnavailable,
              'The original database could not be opened read-only'));
          return _failed(issues, gate);
        }
        try {
          after = sqlite3.open(migrated.databasePath, mode: OpenMode.readOnly);
          after.execute('PRAGMA query_only = ON');
        } catch (_) {
          issues.add(const DataPreservationIssue(
              DataPreservationIssueCode.migratedUnavailable,
              'The migrated database could not be opened read-only'));
          return _failed(issues, gate);
        }

        final b = before!;
        final a = after!;
        final beforeVersion = _version(b);
        final afterVersion = _version(a);
        if (beforeVersion != original.schemaVersion) {
          issues.add(const DataPreservationIssue(
              DataPreservationIssueCode.originalSchemaMismatch,
              'The original database version differs from the imported record'));
        }
        if (afterVersion < beforeVersion) {
          issues.add(const DataPreservationIssue(
              DataPreservationIssueCode.schemaVersionRegressed,
              'The migrated schema version is lower than the original'));
        }

        // 3. Record-level comparison, table by table.
        final presentBefore = _tables(b);
        final presentAfter = _tables(a);
        final tables = <TablePreservation>[];
        for (final spec in _specs) {
          final t = _compareTable(
              b, a, spec, presentBefore, presentAfter, issues);
          tables.add(t);
        }

        // 4. Baseline for the reused relationship verifier: counts,
        //    relationship counts and id digests of the original, restricted
        //    to the compared tables (the migration log legitimately grows).
        StagedRelationshipBaseline? baseline;
        if (presentBefore.containsAll(kRelationshipEntityTables)) {
          final full = StagedRelationshipVerifier.captureBaseline(b);
          final names = {for (final s in _specs) s.table};
          baseline = StagedRelationshipBaseline(
            tableCounts: {
              for (final e in full.tableCounts.entries)
                if (names.contains(e.key)) e.key: e.value,
            },
            relationshipCounts: full.relationshipCounts,
            recordIdDigests: full.recordIdDigests,
          );
        }
        b.dispose();
        before = null;
        a.dispose();
        after = null;

        final rel = await _relationships.verify(migrated, baseline: baseline);
        if (!rel.isRelationshipVerified) {
          issues.add(DataPreservationIssue(
              DataPreservationIssueCode.relationshipVerificationFailed,
              'Relationship verification of the migrated database failed',
              count: rel.failures.length));
        }

        // 5. Read-only proof: both files still have their recorded bytes.
        final origOk = await _matches(
            original.databasePath, original.databaseSizeBytes, original.databaseSha256);
        final migOk = await _matches(
            migrated.databasePath, migrated.databaseSizeBytes, migrated.databaseSha256);
        if (!origOk) {
          issues.add(const DataPreservationIssue(
              DataPreservationIssueCode.originalModified,
              'The original database no longer has its recorded size/SHA-256'));
        }
        if (!migOk) {
          issues.add(const DataPreservationIssue(
              DataPreservationIssueCode.migratedModified,
              'The migrated database no longer has its recorded size/SHA-256'));
        }

        return DataPreservationResult._(
          status: issues.isEmpty
              ? DataPreservationStatus.preserved
              : DataPreservationStatus.failed,
          issues: List.unmodifiable(issues),
          tables: List.unmodifiable(tables),
          comparisonPerformed: true,
          originalSchemaVersion: beforeVersion,
          migratedSchemaVersion: afterVersion,
          originalUnchanged: origOk,
          migratedUnchanged: migOk,
          postUpgrade: gate,
          relationships: rel,
        );
      } finally {
        try {
          before?.dispose();
        } catch (_) {}
        try {
          after?.dispose();
        } catch (_) {}
        await _removeExpectedCopy(expectedCopy);
      }
    } catch (_) {
      return DataPreservationResult._(
          status: DataPreservationStatus.failed,
          issues: List.unmodifiable([
            ...issues,
            const DataPreservationIssue(DataPreservationIssueCode.internalError,
                'Unexpected error while validating data preservation'),
          ]),
          postUpgrade: gate);
    }
  }

  /// يحذف نسخة «الأصل المتوقَّع» المؤقتة وملفات SQLite الجانبية لها فقط.
  static Future<void> _removeExpectedCopy(File? copy) async {
    if (copy == null) return;
    for (final p in [copy.path, '${copy.path}-journal', '${copy.path}-wal', '${copy.path}-shm']) {
      try {
        if (await FileSystemEntity.type(p, followLinks: false) ==
            FileSystemEntityType.file) {
          await File(p).delete();
        }
      } catch (_) {}
    }
  }

  DataPreservationResult _failed(
          List<DataPreservationIssue> issues, PostUpgradeVerification? gate) =>
      DataPreservationResult._(
          status: DataPreservationStatus.failed,
          issues: List.unmodifiable(issues),
          postUpgrade: gate);

  static int _version(Database db) =>
      db.select(BackupSql.userVersion).first.values.first as int;

  static Set<String> _tables(Database db) =>
      {for (final r in db.select(BackupSql.listTables)) r['name'] as String};

  static String _q(String id) => StagedRelationshipSql.quote(id);

  /// (name, pk position) per column, in table order.
  static List<(String, int)> _columns(Database db, String table) => [
        for (final r in db.select(StagedRelationshipSql.tableInfo(table)))
          (r['name'] as String, r['pk'] as int),
      ];

  TablePreservation _compareTable(
      Database before,
      Database after,
      _Spec spec,
      Set<String> presentBefore,
      Set<String> presentAfter,
      List<DataPreservationIssue> issues) {
    final table = spec.table;
    if (!presentBefore.contains(table)) {
      // Not in the original schema: nothing to preserve.
      return TablePreservation(
          table: table,
          core: spec.core,
          status: TablePreservationStatus.notApplicable);
    }
    final beforeCount =
        before.select(BackupSql.countRows(table)).first['n'] as int;
    if (!presentAfter.contains(table)) {
      issues.add(DataPreservationIssue(DataPreservationIssueCode.tableMissing,
          'Table $table is missing from the migrated database',
          table: table, count: beforeCount));
      return TablePreservation(
          table: table,
          core: spec.core,
          status: TablePreservationStatus.failed,
          beforeRows: beforeCount,
          missingRows: beforeCount,
          missingColumns: [for (final c in _columns(before, table)) c.$1]);
    }

    final beforeCols = _columns(before, table);
    final afterNames = {for (final c in _columns(after, table)) c.$1};
    final common = [
      for (final c in beforeCols)
        if (afterNames.contains(c.$1)) c
    ];
    final missingCols = [
      for (final c in beforeCols)
        if (!afterNames.contains(c.$1)) c.$1
    ];
    final missingRepoCols = [
      for (final c in spec.repositoryColumns)
        if (!afterNames.contains(c)) c
    ];
    if (missingCols.isNotEmpty) {
      issues.add(DataPreservationIssue(DataPreservationIssueCode.columnsMissing,
          'Table $table lost columns: ${missingCols.join(', ')}',
          table: table, count: missingCols.length));
    }
    if (missingRepoCols.isNotEmpty) {
      issues.add(DataPreservationIssue(
          DataPreservationIssueCode.repositoryColumnsMissing,
          'Table $table lacks repository columns: ${missingRepoCols.join(', ')}',
          table: table,
          count: missingRepoCols.length));
    }

    // Records can be matched only when every key column survived.
    final keyNames = [
      for (final c in beforeCols)
        if (c.$2 > 0) c
    ]..sort((a, b) => a.$2.compareTo(b.$2));
    final keyLost = keyNames.any((c) => !afterNames.contains(c.$1));
    if (keyLost || common.isEmpty) {
      return TablePreservation(
          table: table,
          core: spec.core,
          status: TablePreservationStatus.failed,
          beforeRows: beforeCount,
          columnsCompared: common.length,
          missingColumns: missingCols,
          missingRepositoryColumns: missingRepoCols);
    }
    final names = [for (final c in common) c.$1];
    final keyIdx = [
      for (final k in keyNames) names.indexOf(k.$1),
    ];
    final sql = 'SELECT ${names.map(_q).join(', ')} FROM ${_q(table)}';

    // Original: key -> row digest.
    final expected = <String, String>{};
    _scan(before, sql, keyIdx, (key, digest, _) => expected[key] = digest);

    // Migrated: stream and compare.
    var afterCount = 0, altered = 0, added = 0;
    final alteredIds = <String>[], addedIds = <String>[];
    _scan(after, sql, keyIdx, (key, digest, label) {
      afterCount++;
      final want = expected.remove(key);
      if (want == null) {
        added++;
        if (addedIds.length < recordIdLimit) addedIds.add(label);
      } else if (want != digest) {
        altered++;
        if (alteredIds.length < recordIdLimit) alteredIds.add(label);
      }
    });
    final missing = expected.length;
    final missingIds = <String>[];
    if (recordIdLimit > 0 && missing > 0) {
      _scan(before, sql, keyIdx, (key, _, label) {
        if (missingIds.length < recordIdLimit && expected.containsKey(key)) {
          missingIds.add(label);
        }
      });
    }

    if (missing > 0) {
      issues.add(DataPreservationIssue(DataPreservationIssueCode.recordsMissing,
          'Table $table lost $missing record(s)',
          table: table, count: missing));
    }
    if (altered > 0) {
      issues.add(DataPreservationIssue(DataPreservationIssueCode.recordsAltered,
          'Table $table has $altered altered record(s)',
          table: table, count: altered));
    }
    if (added > 0) {
      issues.add(DataPreservationIssue(DataPreservationIssueCode.recordsAdded,
          'Table $table gained $added unexpected record(s)',
          table: table, count: added));
    }
    final ok = missing == 0 &&
        altered == 0 &&
        added == 0 &&
        missingCols.isEmpty &&
        missingRepoCols.isEmpty;
    return TablePreservation(
      table: table,
      core: spec.core,
      status:
          ok ? TablePreservationStatus.preserved : TablePreservationStatus.failed,
      beforeRows: beforeCount,
      afterRows: afterCount,
      preservedRows: beforeCount - missing - altered,
      missingRows: missing,
      alteredRows: altered,
      addedRows: added,
      columnsCompared: names.length,
      recordsCompared: true,
      missingColumns: missingCols,
      missingRepositoryColumns: missingRepoCols,
      missingIds: missingIds,
      alteredIds: alteredIds,
      addedIds: addedIds,
    );
  }

  /// Streams [sql] and reports (key, row digest, id label) per row. The key is
  /// the canonical primary key (the row digest itself for a table without one).
  static void _scan(Database db, String sql, List<int> keyIdx,
      void Function(String key, String digest, String label) onRow) {
    final stmt = db.prepare(sql);
    try {
      final cursor = stmt.selectCursor();
      while (cursor.moveNext()) {
        final values = cursor.current.values;
        final b = BytesBuilder(copy: false);
        for (final v in values) {
          _write(b, v);
        }
        final digest = sha256.convert(b.takeBytes()).toString();
        final String key;
        final String label;
        if (keyIdx.isEmpty) {
          key = digest;
          label = digest;
        } else {
          key = [for (final i in keyIdx) _keyPart(values[i])].join('\u0000');
          label = [for (final i in keyIdx) '${values[i]}'].join(' | ');
        }
        onRow(key, digest, label);
      }
    } finally {
      stmt.dispose();
    }
  }

  static String _keyPart(Object? v) {
    if (v == null) return 'n';
    if (v is int) return 'i$v';
    if (v is double) return 'd$v';
    if (v is String) return 's${v.length}:$v';
    if (v is List<int>) return 'b${v.length}:${v.join(',')}';
    return 'o$v';
  }

  /// Canonical, type-tagged, length-prefixed encoding of one value.
  static void _write(BytesBuilder b, Object? v) {
    if (v == null) {
      b.addByte(0);
    } else if (v is int) {
      b.addByte(1);
      _text(b, v.toString());
    } else if (v is double) {
      b.addByte(2);
      _text(b, v.toString());
    } else if (v is String) {
      b.addByte(3);
      _text(b, v);
    } else if (v is List<int>) {
      b.addByte(4);
      _len(b, v.length);
      b.add(v);
    } else {
      b.addByte(5);
      _text(b, v.toString());
    }
  }

  static void _text(BytesBuilder b, String s) {
    final u = utf8.encode(s);
    _len(b, u.length);
    b.add(u);
  }

  static void _len(BytesBuilder b, int n) {
    final d = ByteData(8)..setUint64(0, n);
    b.add(d.buffer.asUint8List());
  }

  static Future<bool> _matches(String path, int size, String sha) async {
    try {
      final f = File(path);
      if (await f.length() != size) return false;
      return (await sha256.bind(f.openRead()).first).toString() == sha;
    } catch (_) {
      return false;
    }
  }
}
