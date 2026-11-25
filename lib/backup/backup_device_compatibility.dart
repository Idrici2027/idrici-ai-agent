import 'dart:convert';
import 'dart:io';

import '../brain/brain_migration.dart'
    show BrainMigration, BrainMigrationPlanException;
import '../brain/brain_migrations.dart' show brainMigrations;
import '../brain/brain_migrator.dart' show BrainMigrator;
import 'backup_format.dart';
import 'backup_validator.dart'
    show
        kLatestSupportedSchemaVersion,
        kRequiredTablesBySchemaVersion,
        kSupportedBackupFormatVersions;
import 'backup_zip.dart' show StoredZipReader;

// Device migration compatibility validation.
//
// SCOPE: answers one question — "can THIS build accept a backup whose
// manifest says X?" — from the manifest alone. It is strictly READ-ONLY:
// it never opens, restores, stages, copies, moves or modifies any database,
// and it never touches the live Brain. The only file it may read is the
// `manifest.json` entry of an archive (bounded to [kMaxManifestBytes]-style
// 1 MiB), via the existing [StoredZipReader].
//
// It does NOT replace [BackupValidator] (checksums, SQLite integrity, row
// counts): a "compatible" result here means only that formats and versions
// are understood and the required metadata is present. Run the validator
// before staging.
//
// REUSE: format constants from backup_format.dart; supported format
// versions, newest schema and required tables from backup_validator.dart.
// Nothing is duplicated.
//
// Results carry codes, field names and version numbers only — never manifest
// values such as ids or paths. Nothing is logged.

/// Stable reason codes; the UI and later restore steps can switch on them.
enum DeviceCompatibilityCode {
  manifestMissing,
  manifestUnreadable,
  manifestMalformed,
  unsupportedFormat,
  formatVersionMissing,
  unsupportedFormatVersion,
  requiredMetadataMissing,
  schemaVersionMissing,
  unsupportedSchemaVersion,
  schemaNewerThanDevice,
  tableCountsMissing,
  requiredTablesMissing,
}

/// One failure. [field] is the manifest key involved, when there is one.
class DeviceCompatibilityIssue {
  const DeviceCompatibilityIssue(this.code, this.message, {this.field});
  final DeviceCompatibilityCode code;
  final String message;
  final String? field;
}

/// Outcome. Never thrown; a bad manifest yields `isCompatible == false`
/// with EVERY detected reason in [issues] (not just the first).
class DeviceCompatibilityResult {
  const DeviceCompatibilityResult({
    required this.issues,
    this.formatVersion,
    this.schemaVersion,
    this.targetSchemaVersion,
    this.appVersion,
  });

  final List<DeviceCompatibilityIssue> issues;

  /// Values read from the manifest (null when absent or unusable).
  final int? formatVersion;
  final int? schemaVersion;
  final String? appVersion;

  /// Newest schema the checking device supports.
  final int? targetSchemaVersion;

  bool get isCompatible => issues.isEmpty;

  /// True when compatible but the backup's schema is older than the device's:
  /// a forward migration will be needed after restore (not performed here).
  bool get requiresMigration =>
      isCompatible &&
      schemaVersion != null &&
      targetSchemaVersion != null &&
      schemaVersion! < targetSchemaVersion!;

  List<DeviceCompatibilityCode> get codes =>
      [for (final i in issues) i.code];

  /// Human-readable summary of every failure (empty when compatible).
  String get failureSummary => issues.map((i) => i.message).join('; ');
}

/// Outcome of [DeviceCompatibilityValidator.checkSchemaVersion].
enum SchemaCompatibilityStatus {
  /// Same version as this build: no migration needed.
  current,

  /// Older, recognised, and an existing migration path reaches this build's
  /// version (to be run later by the existing migrator; not run here).
  migrationRequired,

  /// Newer than this build supports: refused (update the app).
  unsupportedNewer,

  /// Not a recognised schema version (below 1, unknown, or missing).
  unsupportedVersion,

  /// Older and recognised, but the existing migrations do not cover the way
  /// up to this build's version.
  noMigrationPath,
}

class SchemaVersionCompatibility {
  const SchemaVersionCompatibility._(this.status,
      {required this.importedVersion,
      required this.supportedVersion,
      required this.requiredMigrationVersion,
      required this.migrationSteps});

  final SchemaCompatibilityStatus status;
  final int? importedVersion;

  /// Newest schema version this build supports.
  final int supportedVersion;

  /// The version the database must be migrated to; null when no migration is
  /// needed or possible.
  final int? requiredMigrationVersion;

  /// Migration versions that would run, in order (empty unless
  /// [SchemaCompatibilityStatus.migrationRequired]).
  final List<int> migrationSteps;

  /// Can this build take the database (as is or after migration).
  bool get isAccepted =>
      status == SchemaCompatibilityStatus.current ||
      status == SchemaCompatibilityStatus.migrationRequired;
  bool get requiresMigration =>
      status == SchemaCompatibilityStatus.migrationRequired;
  bool get isNewerThanSupported =>
      status == SchemaCompatibilityStatus.unsupportedNewer;
  bool get migrationPathAvailable => requiresMigration;

  /// Checking never modifies, migrates or activates a database.
  bool get modifiedAnything => false;
}

const int _kMaxManifestBytes = 1 << 20;
final RegExp _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

class DeviceCompatibilityValidator {
  const DeviceCompatibilityValidator({
    Set<int>? supportedFormatVersions,
    int? latestSchemaVersion,
    Map<int, Set<String>>? requiredTablesBySchema,
    List<BrainMigration>? migrations,
  })  : _formats = supportedFormatVersions,
        _latest = latestSchemaVersion,
        _tables = requiredTablesBySchema,
        _migrations = migrations;

  // Overridable for tests / future devices; default to this build.
  final Set<int>? _formats;
  final int? _latest;
  final Map<int, Set<String>>? _tables;
  final List<BrainMigration>? _migrations;

  Set<int> get _supportedFormats => _formats ?? kSupportedBackupFormatVersions;
  int get _latestSchema => _latest ?? kLatestSupportedSchemaVersion;
  List<BrainMigration> get _migrationList => _migrations ?? brainMigrations;
  Map<int, Set<String>> get _requiredTables =>
      _tables ?? kRequiredTablesBySchemaVersion;

  /// Reads ONLY `manifest.json` from [archive] (read-only) and checks it.
  Future<DeviceCompatibilityResult> checkArchive(File archive) async {
    try {
      if (!await archive.exists()) {
        return _fail(DeviceCompatibilityCode.manifestUnreadable,
            'The archive could not be found');
      }
      final reader = await StoredZipReader.open(archive);
      final matches = reader.entries.where((e) => e.name == kManifestEntry);
      if (matches.isEmpty) {
        return _fail(DeviceCompatibilityCode.manifestMissing,
            'The archive has no manifest.json');
      }
      if (matches.length > 1) {
        return _fail(DeviceCompatibilityCode.manifestMalformed,
            'The archive has more than one manifest.json');
      }
      final bytes =
          await reader.readBytes(matches.first, maxBytes: _kMaxManifestBytes);
      return checkManifestBytes(bytes);
    } catch (_) {
      // Never leak details (they could include file contents).
      return _fail(DeviceCompatibilityCode.manifestUnreadable,
          'The archive manifest could not be read');
    }
  }

  /// Checks raw `manifest.json` bytes.
  DeviceCompatibilityResult checkManifestBytes(List<int> bytes) {
    final Object? root;
    try {
      root = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      return _fail(DeviceCompatibilityCode.manifestMalformed,
          'manifest.json is not valid UTF-8 JSON');
    }
    if (root is! Map<String, dynamic>) {
      return _fail(DeviceCompatibilityCode.manifestMalformed,
          'manifest.json is not a JSON object');
    }
    return checkManifest(root);
  }

  /// Schema-version compatibility of an imported database at
  /// [importedSchemaVersion] (`PRAGMA user_version` / manifest
  /// `database.schemaVersion`) against THIS build. Pure computation over the
  /// existing schema tables and the existing `brainMigrations` list (checked
  /// with the existing [BrainMigrator] plan validation): no database is
  /// opened, migrated, modified or activated.
  SchemaVersionCompatibility checkSchemaVersion(int? importedSchemaVersion) {
    final latest = _latestSchema;
    SchemaVersionCompatibility r(SchemaCompatibilityStatus s,
            {int? required, List<int> steps = const []}) =>
        SchemaVersionCompatibility._(s,
            importedVersion: importedSchemaVersion,
            supportedVersion: latest,
            requiredMigrationVersion: required,
            migrationSteps: List.unmodifiable(steps));

    final v = importedSchemaVersion;
    if (v == null || v < 1) {
      return r(SchemaCompatibilityStatus.unsupportedVersion);
    }
    if (v > latest) return r(SchemaCompatibilityStatus.unsupportedNewer);
    if (!_requiredTables.containsKey(v)) {
      return r(SchemaCompatibilityStatus.unsupportedVersion);
    }
    if (v == latest) return r(SchemaCompatibilityStatus.current);

    // Older and recognised: is there an existing migration path v -> latest?
    try {
      final migrator = BrainMigrator(_migrationList); // validates the plan
      final have = {for (final m in migrator.migrations) m.version};
      final steps = [for (var i = v + 1; i <= latest; i++) i];
      if (steps.every(have.contains)) {
        return r(SchemaCompatibilityStatus.migrationRequired,
            required: latest, steps: steps);
      }
    } on BrainMigrationPlanException {
      // an invalid plan offers no usable path
    }
    return r(SchemaCompatibilityStatus.noMigrationPath);
  }

  /// Checks a decoded manifest. Collects every problem it can find.
  DeviceCompatibilityResult checkManifest(Map<String, dynamic> m) {
    final issues = <DeviceCompatibilityIssue>[];
    void add(DeviceCompatibilityCode c, String msg, [String? field]) =>
        issues.add(DeviceCompatibilityIssue(c, msg, field: field));

    // --- backup format -----------------------------------------------------
    final format = m['format'];
    if (format != kBackupFormatName) {
      add(DeviceCompatibilityCode.unsupportedFormat,
          format == null
              ? 'Manifest field "format" is missing'
              : 'Not an Idrici Brain backup',
          'format');
    }
    final fv = m['formatVersion'];
    int? formatVersion;
    if (fv is! int) {
      add(DeviceCompatibilityCode.formatVersionMissing,
          'Manifest field "formatVersion" is missing or not an integer',
          'formatVersion');
    } else {
      formatVersion = fv;
      if (!_supportedFormats.contains(fv)) {
        final newer = _supportedFormats.isNotEmpty &&
            fv > _supportedFormats.reduce((a, b) => a > b ? a : b);
        add(
            DeviceCompatibilityCode.unsupportedFormatVersion,
            'Unsupported backup format version $fv (supported: '
            '${(_supportedFormats.toList()..sort()).join(', ')})'
            '${newer ? '; the backup is newer than this app' : ''}',
            'formatVersion');
      }
    }

    // --- required top-level metadata ---------------------------------------
    for (final k in const ['backupId', 'createdAt', 'appVersion']) {
      final v = m[k];
      if (v is! String || v.isEmpty) {
        add(DeviceCompatibilityCode.requiredMetadataMissing,
            'Manifest field "$k" is missing or not a string', k);
      }
    }
    final appVersionRaw = m['appVersion'];
    final appVersion =
        appVersionRaw is String && appVersionRaw.isNotEmpty ? appVersionRaw : null;

    // --- database section --------------------------------------------------
    int? schemaVersion;
    final db = m['database'];
    if (db is! Map<String, dynamic>) {
      add(DeviceCompatibilityCode.requiredMetadataMissing,
          'Manifest section "database" is missing', 'database');
    } else {
      final entry = db['entry'];
      if (entry is! String || entry.isEmpty) {
        add(DeviceCompatibilityCode.requiredMetadataMissing,
            'Manifest field "database.entry" is missing or not a string',
            'database.entry');
      } else if (entry != kDatabaseEntry) {
        add(DeviceCompatibilityCode.requiredMetadataMissing,
            'Manifest field "database.entry" does not name the database entry',
            'database.entry');
      }
      for (final k in const ['brainId', 'brainCreatedAt']) {
        final v = db[k];
        if (v is! String || v.isEmpty) {
          add(DeviceCompatibilityCode.requiredMetadataMissing,
              'Manifest field "database.$k" is missing or not a string',
              'database.$k');
        }
      }
      final size = db['sizeBytes'];
      if (size is! int || size <= 0) {
        add(DeviceCompatibilityCode.requiredMetadataMissing,
            'Manifest field "database.sizeBytes" is missing or not a positive integer',
            'database.sizeBytes');
      }
      final sha = db['sha256'];
      if (sha is! String || !_sha256Hex.hasMatch(sha)) {
        add(DeviceCompatibilityCode.requiredMetadataMissing,
            'Manifest field "database.sha256" is missing or not a SHA-256 digest',
            'database.sha256');
      }

      // --- schema compatibility -------------------------------------------
      final sv = db['schemaVersion'];
      if (sv is! int) {
        add(DeviceCompatibilityCode.schemaVersionMissing,
            'Manifest field "database.schemaVersion" is missing or not an integer',
            'database.schemaVersion');
      } else {
        schemaVersion = sv;
        if (sv > _latestSchema) {
          add(
              DeviceCompatibilityCode.schemaNewerThanDevice,
              'Backup schema version $sv is newer than this app supports '
              '(up to $_latestSchema); update the app to restore it',
              'database.schemaVersion');
        } else if (sv < 1 || !_requiredTables.containsKey(sv)) {
          add(DeviceCompatibilityCode.unsupportedSchemaVersion,
              'Unsupported database schema version $sv',
              'database.schemaVersion');
        }
      }

      // --- table list vs. required tables of that schema -------------------
      final counts = db['tableCounts'];
      if (counts is! Map<String, dynamic>) {
        add(DeviceCompatibilityCode.tableCountsMissing,
            'Manifest field "database.tableCounts" is missing',
            'database.tableCounts');
      } else {
        final bad = counts.entries.where((e) => e.value is! int || (e.value as int) < 0);
        if (bad.isNotEmpty) {
          add(DeviceCompatibilityCode.manifestMalformed,
              'database.tableCounts has a non-integer or negative value',
              'database.tableCounts');
        }
        final required = schemaVersion == null ? null : _requiredTables[schemaVersion];
        if (required != null) {
          final missing = required.where((t) => !counts.containsKey(t)).toList()
            ..sort();
          if (missing.isNotEmpty) {
            add(
                DeviceCompatibilityCode.requiredTablesMissing,
                'Manifest tableCounts lacks tables required by schema '
                '$schemaVersion: ${missing.join(', ')}',
                'database.tableCounts');
          }
        }
      }
    }

    return DeviceCompatibilityResult(
      issues: List.unmodifiable(issues),
      formatVersion: formatVersion,
      schemaVersion: schemaVersion,
      targetSchemaVersion: _latestSchema,
      appVersion: appVersion,
    );
  }

  DeviceCompatibilityResult _fail(DeviceCompatibilityCode c, String msg) =>
      DeviceCompatibilityResult(
        issues: [DeviceCompatibilityIssue(c, msg)],
        targetSchemaVersion: _latestSchema,
      );
}
