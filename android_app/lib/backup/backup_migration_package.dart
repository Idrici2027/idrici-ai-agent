import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

import 'backup_device_compatibility.dart';
import 'backup_format.dart';
import 'backup_validator.dart';
import 'backup_zip.dart';

// Device migration package preparation.
//
// SCOPE: turns an EXISTING, VALIDATED backup archive (.idrici) into a
// portable migration package that another device can later inspect. It does
// NOT restore, stage, activate, replace or migrate any database and never
// touches the live Brain database. The source archive is only read.
//
// PACKAGE LAYOUT (STORED zip, written with the existing writeStoredZip):
//   migration.json      package metadata (below)
//   manifest.json       the backup manifest, BYTE-IDENTICAL to the source
//   checksums.sha256    the backup checksums, BYTE-IDENTICAL to the source
//   brain.sqlite        the database snapshot, BYTE-IDENTICAL to the source
// Nothing is re-encoded, so every existing checksum stays valid; the
// package is verified after writing by re-digesting each entry.
//
// PORTABILITY: migration.json holds only versions, ids, sizes and SHA-256
// digests. No absolute path, directory, file name of the source, device name
// or timestamp of preparation is ever written, so the package is
// deterministic and independent of the source device.
//
// REUSE: [BackupValidator] (full validation first), [DeviceCompatibilityValidator]
// (formats/schema understood), [writeStoredZip] / [StoredZipReader].
//
// TEMP FILES: the database is streamed once to a scratch file inside a
// private sub-directory of the caller's [workDirectory] (never the live
// database directory), always deleted. The package is written to a `.part`
// file in [outputDirectory], verified, then published by rename; a failure
// removes the `.part`. An existing package is never overwritten.

const String kMigrationPackageFormatName = 'idrici-migration-package';
const int kMigrationPackageFormatVersion = 1;
const String kMigrationPackageFileExtension = 'idrici-migration';
const String kMigrationMetadataEntry = 'migration.json';

enum MigrationPackageCode {
  sourceInvalid,
  incompatible,
  workDirectoryUnavailable,
  outputUnavailable,
  outputExists,
  writeFailed,
  verificationFailed,
}

class MigrationPackageInfo {
  const MigrationPackageInfo({
    required this.file,
    required this.backupId,
    required this.backupFormatVersion,
    required this.schemaVersion,
    required this.appVersion,
    required this.brainId,
    required this.databaseSha256,
    required this.sizeBytes,
  });
  final File file;
  final String backupId;
  final int backupFormatVersion;
  final int schemaVersion;
  final String appVersion;
  final String brainId;
  final String databaseSha256;
  final int sizeBytes;
}

/// Never thrown for a bad source: failures are values.
class MigrationPackageResult {
  const MigrationPackageResult.success(MigrationPackageInfo this.package)
      : code = null,
        message = null,
        detail = const [];
  const MigrationPackageResult.failure(
      MigrationPackageCode this.code, String this.message,
      {this.detail = const []})
      : package = null;

  final MigrationPackageInfo? package;
  final MigrationPackageCode? code;
  final String? message;

  /// Validator/compatibility failure reasons when relevant (codes only).
  final List<String> detail;

  bool get isSuccess => package != null;
}

class MigrationPackagePreparer {
  const MigrationPackagePreparer({
    BackupValidator validator = const BackupValidator(),
    DeviceCompatibilityValidator compatibility =
        const DeviceCompatibilityValidator(),
  })  : _validator = validator,
        _compat = compatibility;

  final BackupValidator _validator;
  final DeviceCompatibilityValidator _compat;

  Future<MigrationPackageResult> prepare(
    File backupArchive, {
    required Directory workDirectory,
    required Directory outputDirectory,
  }) async {
    Directory? scratch;
    File? part;
    try {
      // 1. The source must be a fully valid backup (reused validator).
      try {
        await workDirectory.create(recursive: true);
      } catch (_) {
        return const MigrationPackageResult.failure(
            MigrationPackageCode.workDirectoryUnavailable,
            'The work directory is not available');
      }
      final validation = await _validator.validate(backupArchive,
          scratchDirectory: workDirectory);
      if (!validation.isValid) {
        return MigrationPackageResult.failure(MigrationPackageCode.sourceInvalid,
            'The backup did not pass validation',
            detail: [validation.code!.name]);
      }
      final report = validation.report!;

      // 2. The backup must be understood by this build.
      final compat = await _compat.checkArchive(backupArchive);
      if (!compat.isCompatible) {
        return MigrationPackageResult.failure(
            MigrationPackageCode.incompatible, compat.failureSummary,
            detail: [for (final c in compat.codes) c.name]);
      }

      // 3. Output location (never overwrite).
      try {
        await outputDirectory.create(recursive: true);
      } catch (_) {
        return const MigrationPackageResult.failure(
            MigrationPackageCode.outputUnavailable,
            'The output directory is not available');
      }
      final safeId =
          report.backupId.replaceAll(RegExp(r'[^A-Za-z0-9-]'), '');
      final stem = safeId.length >= 8 ? safeId.substring(0, 8) : 'package';
      final sep = Platform.pathSeparator;
      final finalFile = File(
          '${outputDirectory.path}$sep$stem.$kMigrationPackageFileExtension');
      if (await finalFile.exists()) {
        return const MigrationPackageResult.failure(
            MigrationPackageCode.outputExists,
            'A migration package with this name already exists');
      }
      part = File('${finalFile.path}.part');

      // 4. Read the original entries (read-only).
      final reader = await StoredZipReader.open(backupArchive);
      ZipEntryInfo entry(String n) =>
          reader.entries.firstWhere((e) => e.name == n);
      final manifestInfo = entry(kManifestEntry);
      final checksumsInfo = entry(kChecksumsEntry);
      final dbInfo = entry(kDatabaseEntry);
      final manifestBytes = await reader.readBytes(manifestInfo);
      final checksumsBytes = await reader.readBytes(checksumsInfo);

      scratch = await workDirectory.createTemp('migration-prep-');
      final dbCopy = File('${scratch.path}${sep}brain.sqlite');
      final sink = dbCopy.openWrite();
      try {
        await sink.addStream(reader.readEntry(dbInfo));
      } finally {
        await sink.close();
      }

      // 5. Package metadata: versions, ids, sizes, digests. No paths.
      final dbDigest = report.databaseSha256;
      final meta = <String, Object?>{
        'packageFormat': kMigrationPackageFormatName,
        'packageFormatVersion': kMigrationPackageFormatVersion,
        'backupFormat': kBackupFormatName,
        'backupFormatVersion': report.formatVersion,
        'schemaVersion': report.schemaVersion,
        'appVersion': report.appVersion,
        'backupId': report.backupId,
        'brainId': report.brainId,
        'createdAt': report.createdAt,
        'entries': {
          kManifestEntry: _entryMeta(manifestBytes),
          kChecksumsEntry: _entryMeta(checksumsBytes),
          kDatabaseEntry: {
            'size': report.databaseSizeBytes,
            'sha256': dbDigest,
          },
        },
      };
      final metaBytes = Uint8List.fromList(utf8.encode(
          '${const JsonEncoder.withIndent('  ').convert(meta)}\n'));

      // 6. Write, verify, publish.
      try {
        await writeStoredZip(part, [
          ZipSource.bytes(kMigrationMetadataEntry, metaBytes),
          ZipSource.bytes(kManifestEntry, Uint8List.fromList(manifestBytes)),
          ZipSource.bytes(kChecksumsEntry, Uint8List.fromList(checksumsBytes)),
          ZipSource.file(kDatabaseEntry, dbCopy),
        ]);
      } catch (_) {
        await _quietDelete(part);
        return const MigrationPackageResult.failure(
            MigrationPackageCode.writeFailed,
            'The migration package could not be written');
      }
      final problem = await verifyPackage(part);
      if (problem != null) {
        await _quietDelete(part);
        return MigrationPackageResult.failure(
            MigrationPackageCode.verificationFailed, problem);
      }
      try {
        await part.rename(finalFile.path);
      } catch (_) {
        await _quietDelete(part);
        return const MigrationPackageResult.failure(
            MigrationPackageCode.outputUnavailable,
            'The migration package could not be published');
      }
      return MigrationPackageResult.success(MigrationPackageInfo(
        file: finalFile,
        backupId: report.backupId,
        backupFormatVersion: report.formatVersion,
        schemaVersion: report.schemaVersion,
        appVersion: report.appVersion,
        brainId: report.brainId,
        databaseSha256: dbDigest,
        sizeBytes: await finalFile.length(),
      ));
    } catch (_) {
      if (part != null) await _quietDelete(part);
      return const MigrationPackageResult.failure(
          MigrationPackageCode.writeFailed, 'Unexpected preparation error');
    } finally {
      if (scratch != null) {
        try {
          await scratch.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// Re-reads a package (read-only) and checks that its entries match
  /// `migration.json`, that the manifest is compatible and that the metadata
  /// agrees with it. Returns null when sound, otherwise a short reason.
  Future<String?> verifyPackage(File package) async {
    try {
      final reader = await StoredZipReader.open(package);
      final names = reader.entries.map((e) => e.name).toList();
      const expected = [
        kMigrationMetadataEntry,
        kManifestEntry,
        kChecksumsEntry,
        kDatabaseEntry,
      ];
      if (names.length != expected.length || !expected.every(names.contains)) {
        return 'The package does not contain exactly the expected entries';
      }
      ZipEntryInfo entry(String n) =>
          reader.entries.firstWhere((e) => e.name == n);
      final meta = jsonDecode(
          utf8.decode(await reader.readBytes(entry(kMigrationMetadataEntry))));
      if (meta is! Map<String, dynamic> ||
          meta['packageFormat'] != kMigrationPackageFormatName ||
          meta['packageFormatVersion'] != kMigrationPackageFormatVersion) {
        return 'Unsupported or malformed package metadata';
      }
      final entries = meta['entries'];
      if (entries is! Map<String, dynamic>) {
        return 'Package metadata has no entry digests';
      }
      for (final n in [kManifestEntry, kChecksumsEntry, kDatabaseEntry]) {
        final m = entries[n];
        final d = await reader.digest(entry(n));
        final size = entry(n).size;
        if (m is! Map<String, dynamic> ||
            m['sha256'] != d.sha256 ||
            m['size'] != size) {
          return 'Entry $n does not match its recorded digest';
        }
      }
      final compat = _compat.checkManifestBytes(
          await reader.readBytes(entry(kManifestEntry)));
      if (!compat.isCompatible) return compat.failureSummary;
      if (meta['schemaVersion'] != compat.schemaVersion ||
          meta['backupFormatVersion'] != compat.formatVersion ||
          meta['appVersion'] != compat.appVersion) {
        return 'Package metadata disagrees with the manifest';
      }
      return null;
    } catch (_) {
      return 'The package could not be read back';
    }
  }

  static Map<String, Object?> _entryMeta(List<int> bytes) {
    // sha256 of in-memory bytes.
    return {'size': bytes.length, 'sha256': _sha256Hex(bytes)};
  }

  static Future<void> _quietDelete(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

String _sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();
