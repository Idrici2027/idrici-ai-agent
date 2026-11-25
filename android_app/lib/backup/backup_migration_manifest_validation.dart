import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'backup_device_compatibility.dart';
import 'backup_format.dart';
import 'backup_migration_package.dart';

// Migration MANIFEST VALIDATION.
//
// SCOPE: validates an already IMPORTED migration package directory
// (<root>/imported-<id>/, see backup_migration_import.dart). It checks that the
// required files exist, that migration.json and manifest.json are well formed
// with all required metadata, and that the two agree. It returns an explicit
// status plus EVERY failure reason found.
//
// It is strictly READ-ONLY: it never modifies, moves or deletes anything in
// the package, never opens or hashes the database file (only its length is
// read), and never restores, stages, migrates or activates a database.
//
// REUSE: manifest structure/version/schema rules come from
// [DeviceCompatibilityValidator]; file names and format constants from
// backup_format.dart / backup_migration_package.dart. Nothing is duplicated.
//
// Results carry codes, field names and short messages only — never ids, paths
// or file contents. Nothing is logged.

const int kMigrationValidationMaxJsonBytes = 1 << 20;
final RegExp _hex64 = RegExp(r'^[0-9a-f]{64}$');

enum MigrationValidationStatus { valid, invalid }

enum MigrationValidationCode {
  directoryMissing,
  requiredFileMissing,
  requiredFileInvalid,
  metadataUnreadable,
  metadataMalformed,
  metadataFieldInvalid,
  manifestIncompatible,
  entryDigestMismatch,
  metadataManifestMismatch,
  internalError,
}

class MigrationValidationIssue {
  const MigrationValidationIssue(this.code, this.message, {this.field});
  final MigrationValidationCode code;
  final String message;

  /// File name or metadata key involved, when there is one.
  final String? field;
}

/// Outcome of [MigrationManifestValidator.validateDirectory]. Never thrown.
class MigrationValidationResult {
  const MigrationValidationResult({required this.issues, this.compatibility});

  final List<MigrationValidationIssue> issues;

  /// Result of the reused manifest compatibility check (null when the
  /// manifest could not be read).
  final DeviceCompatibilityResult? compatibility;

  bool get isValid => issues.isEmpty;
  MigrationValidationStatus get status => isValid
      ? MigrationValidationStatus.valid
      : MigrationValidationStatus.invalid;
  List<MigrationValidationCode> get codes => [for (final i in issues) i.code];
  List<String> get reasons => [for (final i in issues) i.message];
  String get failureSummary => reasons.join('; ');

  /// Validation never activates or restores anything.
  bool get activated => false;
}

class MigrationManifestValidator {
  const MigrationManifestValidator({
    DeviceCompatibilityValidator compatibility =
        const DeviceCompatibilityValidator(),
  }) : _compat = compatibility;

  final DeviceCompatibilityValidator _compat;

  static const _requiredFiles = [
    kMigrationMetadataEntry,
    kManifestEntry,
    kChecksumsEntry,
    kDatabaseEntry,
  ];

  Future<MigrationValidationResult> validateDirectory(Directory dir) async {
    final issues = <MigrationValidationIssue>[];
    void add(MigrationValidationCode c, String m, [String? field]) =>
        issues.add(MigrationValidationIssue(c, m, field: field));
    DeviceCompatibilityResult? compat;
    try {
      if (!await dir.exists()) {
        add(MigrationValidationCode.directoryMissing,
            'The imported package directory does not exist');
        return MigrationValidationResult(issues: issues);
      }
      final sep = Platform.pathSeparator;

      // 1. Required files: must exist as regular, non-empty files.
      final sizes = <String, int>{};
      for (final name in _requiredFiles) {
        final path = '${dir.path}$sep$name';
        final type = await FileSystemEntity.type(path, followLinks: false);
        if (type == FileSystemEntityType.notFound) {
          add(MigrationValidationCode.requiredFileMissing,
              'Required file $name is missing', name);
          continue;
        }
        if (type != FileSystemEntityType.file) {
          add(MigrationValidationCode.requiredFileInvalid,
              'Required entry $name is not a regular file', name);
          continue;
        }
        final len = await File(path).length();
        if (len == 0) {
          add(MigrationValidationCode.requiredFileInvalid,
              'Required file $name is empty', name);
          continue;
        }
        sizes[name] = len;
      }

      // 2. migration.json structure and required metadata.
      Map<String, dynamic>? meta;
      List<int>? manifestBytes;
      List<int>? checksumsBytes;
      if (sizes.containsKey(kMigrationMetadataEntry)) {
        meta = await _readMetadata(dir, sizes, add);
      }
      if (sizes.containsKey(kManifestEntry)) {
        manifestBytes = await _readBounded(dir, kManifestEntry, sizes, add);
      }
      if (sizes.containsKey(kChecksumsEntry)) {
        checksumsBytes = await _readBounded(dir, kChecksumsEntry, sizes, add);
      }
      if (meta != null) _checkMetadata(meta, add);

      // 3. manifest.json via the REUSED compatibility validator.
      if (manifestBytes != null) {
        compat = _compat.checkManifestBytes(manifestBytes);
        for (final i in compat.issues) {
          add(MigrationValidationCode.manifestIncompatible, i.message,
              i.field ?? kManifestEntry);
        }
      }

      // 4. Recorded digests/sizes and metadata <-> manifest agreement.
      if (meta != null) {
        final entries = meta['entries'];
        if (entries is Map<String, dynamic>) {
          _checkDigest(entries, kManifestEntry, manifestBytes, sizes, add);
          _checkDigest(entries, kChecksumsEntry, checksumsBytes, sizes, add);
          final db = entries[kDatabaseEntry];
          if (db is Map<String, dynamic> &&
              sizes.containsKey(kDatabaseEntry) &&
              db['size'] is int &&
              db['size'] != sizes[kDatabaseEntry]) {
            add(MigrationValidationCode.entryDigestMismatch,
                'Entry $kDatabaseEntry does not match its recorded size',
                kDatabaseEntry);
          }
        }
        if (compat != null && compat.isCompatible) {
          _checkAgreement(meta, manifestBytes!, compat, add);
        }
      }
      return MigrationValidationResult(issues: issues, compatibility: compat);
    } catch (_) {
      add(MigrationValidationCode.internalError,
          'Unexpected error while validating the package');
      return MigrationValidationResult(issues: issues, compatibility: compat);
    }
  }

  Future<List<int>?> _readBounded(
      Directory dir,
      String name,
      Map<String, int> sizes,
      void Function(MigrationValidationCode, String, [String?]) add) async {
    if (sizes[name]! > kMigrationValidationMaxJsonBytes) {
      add(MigrationValidationCode.requiredFileInvalid,
          'Required file $name is unreasonably large', name);
      return null;
    }
    try {
      return await File('${dir.path}${Platform.pathSeparator}$name')
          .readAsBytes();
    } catch (_) {
      add(MigrationValidationCode.requiredFileInvalid,
          'Required file $name could not be read', name);
      return null;
    }
  }

  Future<Map<String, dynamic>?> _readMetadata(
      Directory dir,
      Map<String, int> sizes,
      void Function(MigrationValidationCode, String, [String?]) add) async {
    final bytes = await _readBounded(dir, kMigrationMetadataEntry, sizes, add);
    if (bytes == null) return null;
    final Object? root;
    try {
      root = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      add(MigrationValidationCode.metadataUnreadable,
          'migration.json is not valid UTF-8 JSON', kMigrationMetadataEntry);
      return null;
    }
    if (root is! Map<String, dynamic>) {
      add(MigrationValidationCode.metadataMalformed,
          'migration.json is not a JSON object', kMigrationMetadataEntry);
      return null;
    }
    return root;
  }

  void _checkMetadata(Map<String, dynamic> m,
      void Function(MigrationValidationCode, String, [String?]) add) {
    void bad(String k, String what) => add(
        MigrationValidationCode.metadataFieldInvalid,
        'Metadata field "$k" $what',
        k);
    if (m['packageFormat'] != kMigrationPackageFormatName) {
      bad('packageFormat', 'is missing or not an Idrici migration package');
    }
    if (m['packageFormatVersion'] is! int) {
      bad('packageFormatVersion', 'is missing or not an integer');
    } else if (m['packageFormatVersion'] != kMigrationPackageFormatVersion) {
      bad('packageFormatVersion', 'is not a supported version');
    }
    if (m['backupFormat'] != kBackupFormatName) {
      bad('backupFormat', 'is missing or not an Idrici Brain backup');
    }
    for (final k in const ['backupFormatVersion', 'schemaVersion']) {
      final v = m[k];
      if (v is! int || v < 1) bad(k, 'is missing or not a positive integer');
    }
    for (final k in const ['appVersion', 'backupId', 'brainId', 'createdAt']) {
      final v = m[k];
      if (v is! String || v.isEmpty) bad(k, 'is missing or not a string');
    }
    final entries = m['entries'];
    if (entries is! Map<String, dynamic>) {
      bad('entries', 'is missing or not an object');
      return;
    }
    for (final n in const [kManifestEntry, kChecksumsEntry, kDatabaseEntry]) {
      final e = entries[n];
      if (e is! Map<String, dynamic>) {
        bad('entries.$n', 'is missing');
        continue;
      }
      final size = e['size'];
      if (size is! int || size <= 0) {
        bad('entries.$n.size', 'is missing or not a positive integer');
      }
      final sha = e['sha256'];
      if (sha is! String || !_hex64.hasMatch(sha)) {
        bad('entries.$n.sha256', 'is missing or not a SHA-256 digest');
      }
    }
  }

  void _checkDigest(
      Map<String, dynamic> entries,
      String name,
      List<int>? bytes,
      Map<String, int> sizes,
      void Function(MigrationValidationCode, String, [String?]) add) {
    final e = entries[name];
    if (bytes == null || e is! Map<String, dynamic>) return;
    if (e['size'] != bytes.length ||
        e['sha256'] != sha256.convert(bytes).toString()) {
      add(MigrationValidationCode.entryDigestMismatch,
          'Entry $name does not match its recorded digest', name);
    }
  }

  void _checkAgreement(
      Map<String, dynamic> meta,
      List<int> manifestBytes,
      DeviceCompatibilityResult compat,
      void Function(MigrationValidationCode, String, [String?]) add) {
    void differ(String k) => add(MigrationValidationCode.metadataManifestMismatch,
        'Metadata field "$k" disagrees with the manifest', k);
    final man = jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>;
    final db = man['database'] as Map<String, dynamic>;
    if (meta['schemaVersion'] != compat.schemaVersion) differ('schemaVersion');
    if (meta['backupFormatVersion'] != compat.formatVersion) {
      differ('backupFormatVersion');
    }
    if (meta['appVersion'] != compat.appVersion) differ('appVersion');
    if (meta['backupId'] != man['backupId']) differ('backupId');
    if (meta['createdAt'] != man['createdAt']) differ('createdAt');
    if (meta['brainId'] != db['brainId']) differ('brainId');
    final rec = meta['entries'];
    final dbRec = rec is Map<String, dynamic> ? rec[kDatabaseEntry] : null;
    if (dbRec is Map<String, dynamic>) {
      if (dbRec['sha256'] != db['sha256']) {
        add(MigrationValidationCode.metadataManifestMismatch,
            'Database digest in metadata disagrees with the manifest',
            'entries.$kDatabaseEntry.sha256');
      }
      if (dbRec['size'] != db['sizeBytes']) {
        add(MigrationValidationCode.metadataManifestMismatch,
            'Database size in metadata disagrees with the manifest',
            'entries.$kDatabaseEntry.size');
      }
    }
  }
}
