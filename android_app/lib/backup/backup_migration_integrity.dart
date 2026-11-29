import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'backup_format.dart';
import 'backup_migration_manifest_validation.dart';
import 'backup_migration_package.dart' show kMigrationMetadataEntry;

// Migration package INTEGRITY verification.
//
// SCOPE: for an already IMPORTED package directory (<root>/imported-<id>/),
// recomputes the SHA-256 and size of every package file and compares them
// with ALL recorded values: migration.json, manifest.json and
// checksums.sha256. Corrupted or inconsistent packages are rejected with an
// explicit per-file report and every failure reason.
//
// REUSE: structure, required files, metadata and manifest rules come from
// [MigrationManifestValidator] (B40, run first; integrity is only computed
// for a structurally valid package). Checksum file parsing is the existing
// [parseChecksums].
//
// READ-ONLY: files are only read (the database is streamed, never loaded
// whole and never opened as SQLite). Nothing is modified, moved, deleted,
// restored, staged or activated; `activated` is always false.
//
// Results carry codes, file names and booleans only — no digests, ids or paths.

enum MigrationIntegrityStatus { verified, failed }

enum MigrationIntegrityCode {
  structureInvalid,
  checksumsMalformed,
  checksumsEntrySetInvalid,
  sizeMismatch,
  checksumMismatch,
  unreadable,
  internalError,
}

class MigrationIntegrityIssue {
  const MigrationIntegrityIssue(this.code, this.message, {this.file});
  final MigrationIntegrityCode code;
  final String message;
  final String? file;
}

/// Verification outcome for one package file.
class MigrationFileIntegrity {
  const MigrationFileIntegrity(this.name,
      {required this.sizeOk, required this.sha256Ok});
  final String name;
  final bool sizeOk;
  final bool sha256Ok;
  bool get ok => sizeOk && sha256Ok;
}

/// Never thrown for a bad package.
class MigrationIntegrityResult {
  const MigrationIntegrityResult(
      {required this.issues,
      this.files = const [],
      this.validation});

  final List<MigrationIntegrityIssue> issues;

  /// Per-file results (empty when the structure check failed first).
  final List<MigrationFileIntegrity> files;

  /// The reused B40 validation result (null only on an internal error).
  final MigrationValidationResult? validation;

  bool get isVerified => issues.isEmpty;
  MigrationIntegrityStatus get status => isVerified
      ? MigrationIntegrityStatus.verified
      : MigrationIntegrityStatus.failed;
  List<MigrationIntegrityCode> get codes => [for (final i in issues) i.code];
  List<String> get reasons => [for (final i in issues) i.message];
  String get failureSummary => reasons.join('; ');

  /// Verification never restores or activates anything.
  bool get activated => false;
}

class MigrationIntegrityVerifier {
  const MigrationIntegrityVerifier({
    MigrationManifestValidator validator = const MigrationManifestValidator(),
  }) : _validator = validator;

  final MigrationManifestValidator _validator;

  static const _hashed = [kManifestEntry, kChecksumsEntry, kDatabaseEntry];

  Future<MigrationIntegrityResult> verifyDirectory(Directory dir) async {
    final issues = <MigrationIntegrityIssue>[];
    void add(MigrationIntegrityCode c, String m, [String? file]) =>
        issues.add(MigrationIntegrityIssue(c, m, file: file));
    MigrationValidationResult? validation;
    try {
      // 1. Reused structure/metadata/manifest validation.
      validation = await _validator.validateDirectory(dir);
      if (!validation.isValid) {
        for (final i in validation.issues) {
          add(MigrationIntegrityCode.structureInvalid, i.message, i.field);
        }
        return MigrationIntegrityResult(issues: issues, validation: validation);
      }
      final sep = Platform.pathSeparator;
      File file(String n) => File('${dir.path}$sep$n');
      final meta = jsonDecode(
              utf8.decode(await file(kMigrationMetadataEntry).readAsBytes()))
          as Map<String, dynamic>;
      final recorded = meta['entries'] as Map<String, dynamic>;
      final manifest = jsonDecode(
              utf8.decode(await file(kManifestEntry).readAsBytes()))
          as Map<String, dynamic>;
      final dbInfo = manifest['database'] as Map<String, dynamic>;

      // 2. checksums.sha256: exactly manifest.json and brain.sqlite.
      Map<String, String>? listed;
      try {
        listed = parseChecksums(
            utf8.decode(await file(kChecksumsEntry).readAsBytes()));
      } catch (_) {
        add(MigrationIntegrityCode.checksumsMalformed,
            'checksums.sha256 is malformed', kChecksumsEntry);
      }
      if (listed != null &&
          (listed.length != 2 ||
              !listed.containsKey(kManifestEntry) ||
              !listed.containsKey(kDatabaseEntry))) {
        add(MigrationIntegrityCode.checksumsEntrySetInvalid,
            'checksums.sha256 must list manifest.json and brain.sqlite',
            kChecksumsEntry);
        listed = null;
      }

      // 3. Recompute size + SHA-256 and compare with every recorded value.
      final results = <MigrationFileIntegrity>[];
      for (final name in _hashed) {
        final rec = recorded[name] as Map<String, dynamic>;
        final expectedSizes = <int>{rec['size'] as int};
        final expectedShas = <String>{rec['sha256'] as String};
        if (name == kDatabaseEntry) {
          expectedSizes.add(dbInfo['sizeBytes'] as int);
          expectedShas.add(dbInfo['sha256'] as String);
        }
        final fromList = listed?[name];
        if (fromList != null) expectedShas.add(fromList);

        int size;
        String digest;
        try {
          size = await file(name).length();
          digest = (await sha256.bind(file(name).openRead()).first).toString();
        } catch (_) {
          add(MigrationIntegrityCode.unreadable,
              'File $name could not be read', name);
          results.add(MigrationFileIntegrity(name, sizeOk: false, sha256Ok: false));
          continue;
        }
        final sizeOk = expectedSizes.length == 1 && expectedSizes.first == size;
        final shaOk = expectedShas.length == 1 && expectedShas.first == digest;
        if (!sizeOk) {
          add(MigrationIntegrityCode.sizeMismatch,
              'File $name size does not match the recorded size', name);
        }
        if (!shaOk) {
          add(MigrationIntegrityCode.checksumMismatch,
              'File $name SHA-256 does not match the recorded checksum', name);
        }
        results.add(MigrationFileIntegrity(name, sizeOk: sizeOk, sha256Ok: shaOk));
      }
      return MigrationIntegrityResult(
          issues: issues, files: results, validation: validation);
    } catch (_) {
      add(MigrationIntegrityCode.internalError,
          'Unexpected error while verifying the package');
      return MigrationIntegrityResult(issues: issues, validation: validation);
    }
  }
}
