import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import '../brain/brain_storage_location.dart' show InternalBrainLocationProvider;
import 'backup_destination.dart' show isNoSpaceError;
import 'backup_engine.dart' show BackupCancellationToken;
import 'backup_format.dart';
import 'backup_migration_package.dart';
import 'backup_zip.dart';

// Migration package IMPORT.
//
// SCOPE: accepts a user-selected migration package (.idrici-migration, see
// backup_migration_package.dart) and extracts it safely into an isolated
// import directory. It does NOT open the database, restore, stage into the
// restore workflow, migrate, activate or replace anything, and it never
// touches the live Brain database. The selected package is only READ and is
// preserved byte-for-byte.
//
// WORKFLOW (MigrationPackageImporter.importPackage)
//   1 checking    -> pure path guard (import root must be separate from the
//                    live database directory), package must be a readable file.
//   2 verifying   -> StoredZipReader.open (rejects truncated/corrupt archives,
//                    unsafe or duplicate entry names, non-STORED entries) then
//                    MigrationPackagePreparer.verifyPackage (REUSED: exact entry
//                    set, SHA-256 and size of every entry, manifest
//                    compatibility, metadata/manifest agreement). Nothing is
//                    created on disk when this fails.
//   3 extracting  -> a unique private work directory
//                    <root>/.tmp/import-<id>/ (created atomically by the OS);
//                    each of the four known entries is streamed to a CONSTANT
//                    file name. No archive entry name ever builds a path.
//                    CRC-32, SHA-256 and size are recomputed while writing.
//   4 publishing  -> import-session.json is written, then the work directory is
//                    renamed atomically to <root>/imported-<id>/ (never
//                    overwriting). Failure/cancel removes the work directory.
//
// LOCATION: <application support>/brain_migration_imports/, a sibling of
// brain/, brain_backups/ and brain_restore_staging/. Finished imports are never
// deleted automatically. The result always reports activated == false.
//
// Failure messages contain codes only; nothing is logged.

const String kMigrationImportDirectoryName = 'brain_migration_imports';
const String kMigrationImportTmpDirectoryName = '.tmp';
const String kMigrationImportWorkPrefix = 'import-';
const String kMigrationImportedPrefix = 'imported-';
const String kMigrationImportSessionFileName = 'import-session.json';
const int kMigrationImportSessionFormatVersion = 1;
const int kMigrationImportSpaceMarginBytes = 1 << 20;

enum MigrationImportStage { checking, verifying, extracting, publishing, done }

enum MigrationImportStatus {
  /// Extracted and verified in the isolated import directory. Not activated.
  imported,
  failed,
}

enum MigrationImportCode {
  unsafeImportLocation,
  packageUnavailable,
  corruptedArchive,
  unsafeEntryPath,
  verificationFailed,
  insufficientStorage,
  permissionDenied,
  extractionFailed,
  checksumMismatch,
  interrupted,
  publishFailed,

  /// Replay protection: the package was already activated (or an earlier
  /// attempt is uncertain). Refused before anything was extracted.
  replayRejected,
  internalError,
}

/// A finished import: the extracted package files. Nothing here is live.
class ImportedMigrationPackage {
  const ImportedMigrationPackage({
    required this.importId,
    required this.directory,
    required this.metadataPath,
    required this.manifestPath,
    required this.checksumsPath,
    required this.databasePath,
    required this.backupId,
    required this.brainId,
    required this.schemaVersion,
    required this.backupFormatVersion,
    required this.databaseSha256,
    required this.databaseSizeBytes,
    required this.importedAt,
  });

  final String importId;

  /// <root>/imported-<id>/ : the imported package location.
  final String directory;
  final String metadataPath;
  final String manifestPath;
  final String checksumsPath;

  /// Extracted database file (exact bytes of the package entry). It has NOT
  /// been opened and is not the live database.
  final String databasePath;
  final String backupId;
  final String brainId;
  final int schemaVersion;
  final int backupFormatVersion;
  final String databaseSha256;
  final int databaseSizeBytes;
  final String importedAt;

  /// Importing NEVER activates anything.
  bool get activated => false;

  Map<String, Object?> toJson() => {
        'importFormatVersion': kMigrationImportSessionFormatVersion,
        'importId': importId,
        'backupId': backupId,
        'brainId': brainId,
        'backupFormatVersion': backupFormatVersion,
        'schemaVersion': schemaVersion,
        'databaseFile': kDatabaseEntry,
        'databaseSha256': databaseSha256,
        'databaseSizeBytes': databaseSizeBytes,
        'importedAt': importedAt,
        'status': MigrationImportStatus.imported.name,
        'activated': false,
      };
}

/// Outcome of [MigrationPackageImporter.importPackage]. Never thrown for a bad package.
class MigrationImportResult {
  const MigrationImportResult.imported(ImportedMigrationPackage this.imported)
      : status = MigrationImportStatus.imported,
        code = null,
        message = null,
        failedStage = null;
  const MigrationImportResult.failed({
    required MigrationImportCode this.code,
    required String this.message,
    required this.failedStage,
  })  : status = MigrationImportStatus.failed,
        imported = null;

  final MigrationImportStatus status;
  final ImportedMigrationPackage? imported;
  final MigrationImportCode? code;
  final String? message;
  final MigrationImportStage? failedStage;

  bool get isImported => imported != null;

  /// Imported package location (null on failure).
  String? get location => imported?.directory;

  /// The Live database is never activated or replaced by an import.
  bool get activated => false;
}

class _Fail implements Exception {
  _Fail(this.code, this.message);
  final MigrationImportCode code;
  final String message;
}

class MigrationPackageImporter {
  MigrationPackageImporter({
    required this.importRoot,
    required this.liveDatabaseDirectory,
    MigrationPackagePreparer verifier = const MigrationPackagePreparer(),
    this.availableBytes,
    this.onStage,
    this.allowPackage,
  }) : _verifier = verifier;

  /// `<application support>/brain_migration_imports`, checked against
  /// `<application support>/brain` (never opened or created).
  static Future<MigrationPackageImporter> forInternalStorage({
    required Future<Directory> Function() baseDirectory,
    Future<int?> Function(Directory directory)? availableBytes,
    void Function(MigrationImportStage stage)? onStage,
  }) async {
    final base = await baseDirectory();
    final sep = Platform.pathSeparator;
    return MigrationPackageImporter(
      importRoot:
          Directory('${base.path}$sep$kMigrationImportDirectoryName'),
      liveDatabaseDirectory: Directory(
          '${base.path}$sep${InternalBrainLocationProvider.directoryName}'),
      availableBytes: availableBytes,
      onStage: onStage,
    );
  }

  final Directory importRoot;

  /// Used only to refuse an unsafe import root; never read or modified.
  final Directory liveDatabaseDirectory;
  final MigrationPackagePreparer _verifier;
  final Future<int?> Function(Directory directory)? availableBytes;

  /// Replay protection (optional): receives the verified package database
  /// SHA-256 and returns whether the package may be imported (e.g. wired to
  /// `MigrationReplayGuard.checkDatabaseSha256(..).isAllowed`). Called after
  /// verification and BEFORE anything is extracted. `false` or a thrown error
  /// refuses the import (fail closed) as `replayRejected`.
  final Future<bool> Function(String databaseSha256)? allowPackage;

  /// Progress callback; also the fault-injection point used by tests.
  final void Function(MigrationImportStage stage)? onStage;

  int _activeRuns = 0;

  String get _sep => Platform.pathSeparator;
  String get _tmpPath =>
      '${importRoot.path}$_sep$kMigrationImportTmpDirectoryName';

  static const _entryNames = [
    kMigrationMetadataEntry,
    kManifestEntry,
    kChecksumsEntry,
    kDatabaseEntry,
  ];

  Future<MigrationImportResult> importPackage(
    File package, {
    BackupCancellationToken? cancellation,
  }) async {
    final token = cancellation ?? BackupCancellationToken();
    var stage = MigrationImportStage.checking;
    Directory? work;
    var published = false;
    _activeRuns++;

    void enter(MigrationImportStage s) {
      stage = s;
      onStage?.call(s);
      if (token.isCancelled) {
        throw _Fail(MigrationImportCode.interrupted, 'Import was cancelled');
      }
    }

    try {
      // 1. Location guard and source check (no disk change).
      enter(MigrationImportStage.checking);
      _guardLocation();
      if (!await package.exists()) {
        throw _Fail(MigrationImportCode.packageUnavailable,
            'The selected package is not available');
      }

      // 2. Structure and content verification (read-only, reused).
      enter(MigrationImportStage.verifying);
      final StoredZipReader reader;
      try {
        reader = await StoredZipReader.open(package);
      } catch (e) {
        final unsafe = e is Exception &&
            e.toString().contains('Unsafe entry name in archive');
        throw _Fail(
            unsafe
                ? MigrationImportCode.unsafeEntryPath
                : MigrationImportCode.corruptedArchive,
            unsafe
                ? 'The package contains an unsafe entry path'
                : 'The package is not a readable archive');
      }
      final names = reader.entries.map((e) => e.name).toList();
      if (names.length != _entryNames.length ||
          !_entryNames.every(names.contains)) {
        throw _Fail(MigrationImportCode.verificationFailed,
            'The package does not contain exactly the expected entries');
      }
      final problem = await _verifier.verifyPackage(package);
      if (problem != null) {
        throw _Fail(MigrationImportCode.verificationFailed,
            'The package failed verification');
      }
      final metaInfo = reader.entry(kMigrationMetadataEntry)!;
      final meta = jsonDecode(utf8.decode(await reader.readBytes(metaInfo)))
          as Map<String, dynamic>;
      final recorded = meta['entries'] as Map<String, dynamic>;
      final dbInfo = reader.entry(kDatabaseEntry)!;
      final dbSha = (recorded[kDatabaseEntry] as Map<String, dynamic>)['sha256']
          as String;
      final checksumsText = utf8.decode(
          await reader.readBytes(reader.entry(kChecksumsEntry)!));
      if (!checksumsText.contains(dbSha)) {
        throw _Fail(MigrationImportCode.verificationFailed,
            'The package checksums do not match its database');
      }

      // 2b. Replay protection, before anything is written.
      final gate = allowPackage;
      if (gate != null) {
        var allowed = false;
        try {
          allowed = await gate(dbSha);
        } catch (_) {}
        if (!allowed) {
          throw _Fail(MigrationImportCode.replayRejected,
              'The package was already activated or an earlier attempt is uncertain');
        }
      }

      // 3. Unique private work directory, then extraction.
      enter(MigrationImportStage.extracting);
      await Directory(_tmpPath).create(recursive: true);
      work = await Directory(_tmpPath).createTemp(kMigrationImportWorkPrefix);
      final importId =
          _baseName(work.path).substring(kMigrationImportWorkPrefix.length);
      final need = dbInfo.size + kMigrationImportSpaceMarginBytes;
      final free = await availableBytes?.call(importRoot);
      if (free != null && free < need) {
        throw _Fail(MigrationImportCode.insufficientStorage,
            'Not enough free space to import the package (need $need bytes)');
      }
      for (final name in _entryNames) {
        final info = reader.entry(name)!;
        final expected = name == kMigrationMetadataEntry
            ? null
            : recorded[name] as Map<String, dynamic>;
        await _extract(reader, info, File('${work.path}$_sep$name'),
            expectedSha: expected?['sha256'] as String?, token: token);
      }

      // 4. Publish: session metadata, then atomic rename. Never overwrite.
      enter(MigrationImportStage.publishing);
      final finalDir =
          '${importRoot.path}$_sep$kMigrationImportedPrefix$importId';
      final imported = ImportedMigrationPackage(
        importId: importId,
        directory: finalDir,
        metadataPath: '$finalDir$_sep$kMigrationMetadataEntry',
        manifestPath: '$finalDir$_sep$kManifestEntry',
        checksumsPath: '$finalDir$_sep$kChecksumsEntry',
        databasePath: '$finalDir$_sep$kDatabaseEntry',
        backupId: meta['backupId'] as String,
        brainId: meta['brainId'] as String,
        schemaVersion: meta['schemaVersion'] as int,
        backupFormatVersion: meta['backupFormatVersion'] as int,
        databaseSha256: dbSha,
        databaseSizeBytes: dbInfo.size,
        importedAt: DateTime.now().toUtc().toIso8601String(),
      );
      await File('${work.path}$_sep$kMigrationImportSessionFileName')
          .writeAsString(jsonEncode(imported.toJson()), flush: true);
      if (await Directory(finalDir).exists()) {
        throw _Fail(MigrationImportCode.publishFailed,
            'The import directory already exists');
      }
      await work.rename(finalDir);
      published = true;
      stage = MigrationImportStage.done;
      onStage?.call(MigrationImportStage.done);
      return MigrationImportResult.imported(imported);
    } on _Fail catch (f) {
      return MigrationImportResult.failed(
          code: f.code, message: f.message, failedStage: stage);
    } on FileSystemException catch (e) {
      final os = e.osError?.errorCode;
      final MigrationImportCode code;
      if (isNoSpaceError(e)) {
        code = MigrationImportCode.insufficientStorage;
      } else if (os == 13 || os == 1 || (Platform.isWindows && os == 5)) {
        code = MigrationImportCode.permissionDenied;
      } else if (stage == MigrationImportStage.publishing) {
        code = MigrationImportCode.publishFailed;
      } else {
        code = MigrationImportCode.extractionFailed;
      }
      return MigrationImportResult.failed(
          code: code,
          message: 'A file operation failed while importing (${code.name})',
          failedStage: stage);
    } catch (_) {
      return MigrationImportResult.failed(
          code: MigrationImportCode.internalError,
          message: 'Unexpected import error',
          failedStage: stage);
    } finally {
      _activeRuns--;
      if (work != null && !published) {
        try {
          await work.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// Explicitly removes ONE imported package (`imported-*`). Never called by
  /// the importer itself; reserved for the caller once the package is no
  /// longer needed (migration cleanup). Refuses anything that is not a real
  /// (non-link) direct `imported-*` child of the import root. Returns whether
  /// it was removed.
  Future<bool> discardImportedPackage(ImportedMigrationPackage package) async {
    final path = _normalize(package.directory);
    final cut = path.lastIndexOf(_sep);
    if (cut <= 0 ||
        !path.substring(cut + 1).startsWith(kMigrationImportedPrefix) ||
        path.substring(0, cut) != _normalize(importRoot.path)) {
      return false;
    }
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return false;
    }
    await Directory(path).delete(recursive: true);
    return true;
  }

  /// Removes `.tmp/import-*` leftovers of KILLED runs. Does nothing while a
  /// run of this importer is active and never touches `imported-*`.
  Future<int> cleanupStaleTemporaryFiles() async {
    if (_activeRuns > 0) return 0;
    var removed = 0;
    final tmp = Directory(_tmpPath);
    if (!await tmp.exists()) return 0;
    await for (final e in tmp.list(followLinks: false)) {
      if (e is Directory &&
          _baseName(e.path).startsWith(kMigrationImportWorkPrefix)) {
        try {
          await e.delete(recursive: true);
          removed++;
        } catch (_) {}
      }
    }
    return removed;
  }

  // ---------------------------------------------------------- internals

  /// Pure path comparison, before any I/O.
  void _guardLocation() {
    final root = _normalize(importRoot.path);
    final live = _normalize(liveDatabaseDirectory.path);
    if (_within(root, live) || _within(live, root)) {
      throw _Fail(MigrationImportCode.unsafeImportLocation,
          'The import directory must be separate from the live database '
          'directory');
    }
  }

  String _normalize(String p) {
    var s = Directory(p).absolute.path;
    while (s.length > 1 && s.endsWith(_sep)) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  bool _within(String child, String parent) =>
      child == parent || child.startsWith('$parent$_sep');

  String _baseName(String p) => p.substring(p.lastIndexOf(_sep) + 1);

  Future<void> _extract(
    StoredZipReader reader,
    ZipEntryInfo info,
    File dest, {
    required String? expectedSha,
    required BackupCancellationToken token,
  }) async {
    await dest.create(exclusive: true);
    final raf = await dest.open(mode: FileMode.writeOnly);
    var seen = 0;
    var crc = 0;
    final sink = AccumulatorSink();
    final conv = sha256.startChunkedConversion(sink);
    try {
      // التغيير: قراءة مدخل ZIP عبر readEntry بدلاً من open.
      await for (final chunk in reader.readEntry(info)) {
        if (token.isCancelled) {
          throw _Fail(MigrationImportCode.interrupted, 'Import was cancelled');
        }
        await raf.writeFrom(chunk);
        conv.add(chunk);
        crc = crc32Update(crc, chunk);
        seen = (seen + chunk.length).toInt();
      }
      await raf.flush();
    } finally {
      await raf.close();
    }
    conv.close();
    if (seen != info.size ||
        crc != info.crc32 ||
        await dest.length() != info.size ||
        (expectedSha != null && sink.events.single.toString() != expectedSha)) {
      throw _Fail(MigrationImportCode.checksumMismatch,
          'An extracted file differs from the package entry');
    }
  }
}
