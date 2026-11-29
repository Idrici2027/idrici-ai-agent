import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import '../brain/brain_storage_location.dart' show InternalBrainLocationProvider;
import 'backup_destination.dart' show isNoSpaceError;
import 'backup_engine.dart' show BackupCancellationToken;
import 'backup_format.dart' show kDatabaseEntry;
import 'backup_migration_import.dart';
import 'backup_staged_verifier.dart';
import 'backup_staging.dart';
import 'backup_validator.dart' show isSupportedSchemaVersion;
import 'backup_zip.dart' show AccumulatorSink;

// Migration RESTORE PREPARATION.
//
// SCOPE: takes a package that [MigrationPackageImporter] already imported and
// verified (backup_migration_import.dart) and PREPARES its database for a
// later restore: an exact copy in an isolated staging session, opened
// read-only and checked. It does NOT activate, replace, migrate, swap or roll
// back anything, and it never opens, reads, creates or modifies the live Brain
// database. The imported package is only READ and stays intact.
//
// WORKFLOW (MigrationRestorePreparer.prepare)
//   1 checking    -> pure path guard (staging root separate from the live
//                    database directory and from the imported package), the
//                    import must be well formed (`imported-*` directory,
//                    constant database file name, import-session.json agrees,
//                    not activated, supported schema version), and the
//                    imported database must still have the size and SHA-256
//                    recorded by the import (detects alteration since).
//   2 copying     -> unique private work directory
//                    <root>/.tmp/staging-<id>/ (created atomically by the
//                    OS, same layout as BackupStagingEngine); the database is
//                    streamed to the CONSTANT file name
//                    [kStagedDatabaseFileName]; size and SHA-256 are
//                    recomputed while writing.
//   3 publishing  -> staging-session.json (the existing [StagedBackup]
//                    record) is written, then the work directory is renamed
//                    atomically to <root>/staged-<id>/ (never overwriting).
//   4 verifying   -> [StagedDatabaseVerifier] (REUSED, unchanged): header,
//                    read-only open, integrity_check, schema version, tables,
//                    indexes, definitions. Nothing is migrated. When it fails,
//                    the staged session created by THIS run is discarded.
//
// LOCATION: the existing <application support>/brain_restore_staging/ root,
// so the staged session is also found by BackupStagingEngine.listStagedSessions
// and removed by discardStagedSession. Finished sessions are never deleted
// automatically.
//
// The result always reports activated == false. Failure messages contain codes
// only; nothing is logged.

enum MigrationRestorePreparationStage {
  checking,
  copying,
  publishing,
  verifying,
  done,
}

enum MigrationRestorePreparationStatus { prepared, failed }

enum MigrationRestorePreparationCode {
  /// The staging root equals, contains or lies inside the live database
  /// directory (or contains/lies inside the imported package).
  unsafeStagingLocation,

  /// The import result/record is not a validated, imported package.
  packageNotImported,

  /// The imported database file does not exist or is not a regular file.
  importedDatabaseMissing,

  /// Size or SHA-256 of the imported database differs from the import record.
  importedDatabaseModified,
  unsupportedSchemaVersion,
  insufficientStorage,
  permissionDenied,
  copyFailed,
  interrupted,
  checksumMismatch,
  publishFailed,

  /// The staged copy could not be opened/checked safely; see
  /// [MigrationRestorePreparationResult.verificationCode].
  verificationFailed,
  internalError,
}

/// Outcome of [MigrationRestorePreparer.prepare]. Never thrown for a bad
/// package.
class MigrationRestorePreparationResult {
  const MigrationRestorePreparationResult.prepared({
    required StagedBackup this.staged,
    required StagedDatabaseBasicReport this.verification,
  })  : status = MigrationRestorePreparationStatus.prepared,
        code = null,
        message = null,
        failedStage = null,
        verificationCode = null,
        stagedSessionDiscarded = false;
  const MigrationRestorePreparationResult.failed({
    required MigrationRestorePreparationCode this.code,
    required String this.message,
    required MigrationRestorePreparationStage this.failedStage,
    this.verificationCode,
    this.stagedSessionDiscarded = false,
  })  : status = MigrationRestorePreparationStatus.failed,
        staged = null,
        verification = null;

  final MigrationRestorePreparationStatus status;

  /// The staged session (exact copy of the imported database). Set only when
  /// [isPrepared].
  final StagedBackup? staged;

  /// What the read-only verification established. Set only when [isPrepared].
  final StagedDatabaseBasicReport? verification;
  final MigrationRestorePreparationCode? code;
  final String? message;
  final MigrationRestorePreparationStage? failedStage;

  /// Set when [code] is [MigrationRestorePreparationCode.verificationFailed].
  final StagedVerificationCode? verificationCode;

  /// True when a staged session was created by this run and removed again
  /// because verification failed (nothing unverified is left behind).
  final bool stagedSessionDiscarded;

  bool get isPrepared => status == MigrationRestorePreparationStatus.prepared;

  /// Staged session directory (null on failure).
  String? get stagedDirectory => staged?.sessionDirectory;

  /// Staged database location (null on failure). Not the live database.
  String? get stagedDatabasePath => staged?.databasePath;

  /// Preparation NEVER activates or replaces the live database.
  bool get activated => false;
}

class _Fail implements Exception {
  _Fail(this.code, this.message, [this.verificationCode]);
  final MigrationRestorePreparationCode code;
  final String message;
  final StagedVerificationCode? verificationCode;
}

class MigrationRestorePreparer {
  MigrationRestorePreparer({
    required this.stagingRoot,
    required this.liveDatabaseDirectory,
    StagedDatabaseVerifier verifier = const StagedDatabaseVerifier(),
    this.availableBytes,
    this.onStage,
  }) : _verifier = verifier;

  /// `<application support>/brain_restore_staging`, checked against
  /// `<application support>/brain` (never opened or created).
  static Future<MigrationRestorePreparer> forInternalStorage({
    required Future<Directory> Function() baseDirectory,
    Future<int?> Function(Directory directory)? availableBytes,
    void Function(MigrationRestorePreparationStage stage)? onStage,
  }) async {
    final base = await baseDirectory();
    final sep = Platform.pathSeparator;
    return MigrationRestorePreparer(
      stagingRoot: Directory('${base.path}$sep$kStagingDirectoryName'),
      liveDatabaseDirectory: Directory(
          '${base.path}$sep${InternalBrainLocationProvider.directoryName}'),
      availableBytes: availableBytes,
      onStage: onStage,
    );
  }

  final Directory stagingRoot;

  /// Used only to refuse an unsafe staging root; never read or modified.
  final Directory liveDatabaseDirectory;
  final StagedDatabaseVerifier _verifier;
  final Future<int?> Function(Directory directory)? availableBytes;

  /// Progress callback; also the fault-injection point used by tests.
  final void Function(MigrationRestorePreparationStage stage)? onStage;

  int _activeRuns = 0;

  String get _sep => Platform.pathSeparator;
  String get _tmpPath => '${stagingRoot.path}$_sep$kStagingTmpDirectoryName';

  /// The existing staging engine, used only for its session housekeeping
  /// (discard of a failed session, stale work directories).
  BackupStagingEngine get _engine => BackupStagingEngine(
      stagingRoot: stagingRoot, liveDatabaseDirectory: liveDatabaseDirectory);

  /// Convenience for the importer's result; a failed import is refused.
  Future<MigrationRestorePreparationResult> prepareFromImport(
    MigrationImportResult import, {
    BackupCancellationToken? cancellation,
  }) {
    final imported = import.imported;
    if (imported == null) {
      return Future.value(const MigrationRestorePreparationResult.failed(
        code: MigrationRestorePreparationCode.packageNotImported,
        message: 'The migration package was not imported successfully',
        failedStage: MigrationRestorePreparationStage.checking,
      ));
    }
    return prepare(imported, cancellation: cancellation);
  }

  Future<MigrationRestorePreparationResult> prepare(
    ImportedMigrationPackage imported, {
    BackupCancellationToken? cancellation,
  }) async {
    final token = cancellation ?? BackupCancellationToken();
    var stage = MigrationRestorePreparationStage.checking;
    Directory? work;
    String? publishedDir;
    var cleanedUp = false;
    var done = false;
    _activeRuns++;

    void enter(MigrationRestorePreparationStage s) {
      stage = s;
      onStage?.call(s);
      if (token.isCancelled) {
        throw _Fail(MigrationRestorePreparationCode.interrupted,
            'Preparation was cancelled');
      }
    }

    try {
      // 1. Guards and re-check of the imported package (read-only).
      enter(MigrationRestorePreparationStage.checking);
      _guardLocation(imported);
      await _checkImported(imported);

      // 2. Unique private work directory, then an exact copy.
      enter(MigrationRestorePreparationStage.copying);
      await Directory(_tmpPath).create(recursive: true);
      work = await Directory(_tmpPath).createTemp(kStagingWorkPrefix);
      final sessionId =
          _baseName(work.path).substring(kStagingWorkPrefix.length);
      final need = imported.databaseSizeBytes + kStagingSpaceMarginBytes;
      final free = await availableBytes?.call(stagingRoot);
      if (free != null && free < need) {
        throw _Fail(MigrationRestorePreparationCode.insufficientStorage,
            'Not enough free space to prepare the restore (need $need bytes)');
      }
      await _copy(File(imported.databasePath),
          File('${work.path}$_sep$kStagedDatabaseFileName'), imported, token);

      // 3. Publish: session record, then atomic rename. Never overwrite.
      enter(MigrationRestorePreparationStage.publishing);
      final finalDir = '${stagingRoot.path}$_sep$kStagedPrefix$sessionId';
      final session = StagedBackup(
        sessionId: sessionId,
        sessionDirectory: finalDir,
        databasePath: '$finalDir$_sep$kStagedDatabaseFileName',
        backupId: imported.backupId,
        brainId: imported.brainId,
        sourceSchemaVersion: imported.schemaVersion,
        formatVersion: imported.backupFormatVersion,
        databaseSha256: imported.databaseSha256,
        databaseSizeBytes: imported.databaseSizeBytes,
        stagedAt: DateTime.now().toUtc().toIso8601String(),
      );
      await File('${work.path}$_sep$kStagingSessionFileName')
          .writeAsString(jsonEncode(session.toJson()), flush: true);
      if (await Directory(finalDir).exists()) {
        throw _Fail(MigrationRestorePreparationCode.publishFailed,
            'The staged session directory already exists');
      }
      await work.rename(finalDir);
      publishedDir = finalDir;

      // 4. Read-only open and basic verification (reused verifier).
      enter(MigrationRestorePreparationStage.verifying);
      final check = await _verifier.verify(session);
      if (!check.isBasicVerified) {
        throw _Fail(
            MigrationRestorePreparationCode.verificationFailed,
            'The staged database could not be verified '
            '(${check.code!.name}): ${check.message}',
            check.code);
      }
      done = true;
      stage = MigrationRestorePreparationStage.done;
      onStage?.call(MigrationRestorePreparationStage.done);
      return MigrationRestorePreparationResult.prepared(
          staged: session, verification: check.report!);
    } on _Fail catch (f) {
      cleanedUp = await _discardPublished(publishedDir);
      return MigrationRestorePreparationResult.failed(
          code: f.code,
          message: f.message,
          failedStage: stage,
          verificationCode: f.verificationCode,
          stagedSessionDiscarded: cleanedUp);
    } on FileSystemException catch (e) {
      final os = e.osError?.errorCode;
      final MigrationRestorePreparationCode code;
      if (isNoSpaceError(e)) {
        code = MigrationRestorePreparationCode.insufficientStorage;
      } else if (os == 13 || os == 1 || (Platform.isWindows && os == 5)) {
        code = MigrationRestorePreparationCode.permissionDenied;
      } else if (stage == MigrationRestorePreparationStage.publishing) {
        code = MigrationRestorePreparationCode.publishFailed;
      } else {
        code = MigrationRestorePreparationCode.copyFailed;
      }
      cleanedUp = await _discardPublished(publishedDir);
      return MigrationRestorePreparationResult.failed(
          code: code,
          message: 'A file operation failed while preparing (${code.name})',
          failedStage: stage,
          stagedSessionDiscarded: cleanedUp);
    } catch (_) {
      cleanedUp = await _discardPublished(publishedDir);
      return MigrationRestorePreparationResult.failed(
          code: MigrationRestorePreparationCode.internalError,
          message: 'Unexpected preparation error',
          failedStage: stage,
          stagedSessionDiscarded: cleanedUp);
    } finally {
      _activeRuns--;
      // The work directory only still exists when it was never published.
      if (work != null && publishedDir == null && !done) {
        try {
          await work.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// Removes `.tmp/staging-*` leftovers of KILLED runs (existing engine
  /// behaviour). Does nothing while a run of this preparer is active and
  /// never touches `staged-*` or the imported package.
  Future<int> cleanupStaleTemporaryFiles() async {
    if (_activeRuns > 0) return 0;
    return _engine.cleanupStaleTemporaryFiles();
  }

  // ---------------------------------------------------------- internals

  /// Pure path comparison, before any I/O.
  void _guardLocation(ImportedMigrationPackage imported) {
    final root = _normalize(stagingRoot.path);
    final live = _normalize(liveDatabaseDirectory.path);
    final pkg = _normalize(imported.directory);
    if (_within(root, live) ||
        _within(live, root) ||
        _within(root, pkg) ||
        _within(pkg, root) ||
        _within(pkg, live) ||
        _within(live, pkg)) {
      throw _Fail(MigrationRestorePreparationCode.unsafeStagingLocation,
          'The staging directory must be separate from the live database '
          'directory and from the imported package');
    }
  }

  /// The import must look exactly like a finished [MigrationPackageImporter]
  /// result, and its database must still be the one that was verified.
  Future<void> _checkImported(ImportedMigrationPackage imported) async {
    final expectedDb = '${imported.directory}$_sep$kDatabaseEntry';
    if (!_baseName(_normalize(imported.directory))
            .startsWith(kMigrationImportedPrefix) ||
        imported.databasePath != expectedDb ||
        imported.activated ||
        imported.databaseSizeBytes < 0 ||
        imported.databaseSha256.isEmpty) {
      throw _Fail(MigrationRestorePreparationCode.packageNotImported,
          'The package is not a validated imported migration package');
    }
    if (!isSupportedSchemaVersion(imported.schemaVersion)) {
      throw _Fail(MigrationRestorePreparationCode.unsupportedSchemaVersion,
          'Unsupported schema version ${imported.schemaVersion}; '
          'nothing is migrated by the preparation');
    }

    // import-session.json must agree with the in-memory record.
    try {
      final raw = jsonDecode(await File(
                  '${imported.directory}$_sep$kMigrationImportSessionFileName')
              .readAsString())
          as Map<String, dynamic>;
      if (raw['status'] != MigrationImportStatus.imported.name ||
          raw['activated'] != false ||
          raw['importId'] != imported.importId ||
          raw['databaseSha256'] != imported.databaseSha256 ||
          raw['databaseSizeBytes'] != imported.databaseSizeBytes) {
        throw _Fail(MigrationRestorePreparationCode.packageNotImported,
            'The import record does not match the imported package');
      }
    } on _Fail {
      rethrow;
    } catch (_) {
      throw _Fail(MigrationRestorePreparationCode.packageNotImported,
          'The import record is missing or unreadable');
    }

    final db = File(imported.databasePath);
    final type = await FileSystemEntity.type(db.path, followLinks: false);
    if (type != FileSystemEntityType.file) {
      throw _Fail(MigrationRestorePreparationCode.importedDatabaseMissing,
          'The imported database file is missing');
    }
    if (await db.length() != imported.databaseSizeBytes ||
        (await sha256.bind(db.openRead()).first).toString() !=
            imported.databaseSha256) {
      throw _Fail(MigrationRestorePreparationCode.importedDatabaseModified,
          'The imported database differs from the import record');
    }
  }

  /// Streams [source] to [dest] (exclusive create), re-digesting while
  /// writing. The source is opened for reading only.
  Future<void> _copy(File source, File dest, ImportedMigrationPackage imported,
      BackupCancellationToken token) async {
    await dest.create(exclusive: true);
    final raf = await dest.open(mode: FileMode.writeOnly);
    var seen = 0;
    final sink = AccumulatorSink();
    final conv = sha256.startChunkedConversion(sink);
    try {
      await for (final chunk in source.openRead()) {
        if (token.isCancelled) {
          throw _Fail(MigrationRestorePreparationCode.interrupted,
              'Preparation was cancelled');
        }
        await raf.writeFrom(chunk);
        conv.add(chunk);
        seen += chunk.length;
      }
      await raf.flush();
    } finally {
      await raf.close();
    }
    conv.close();
    if (seen != imported.databaseSizeBytes ||
        sink.events.single.toString() != imported.databaseSha256 ||
        await dest.length() != imported.databaseSizeBytes) {
      throw _Fail(MigrationRestorePreparationCode.checksumMismatch,
          'The staged copy differs from the imported database');
    }
  }

  /// Removes the session published by THIS run (never anything else).
  Future<bool> _discardPublished(String? publishedDir) async {
    if (publishedDir == null) return false;
    try {
      final dir = Directory(publishedDir);
      if (!await dir.exists()) return false;
      final sep = _sep;
      final name = _baseName(publishedDir);
      final id = name.substring(kStagedPrefix.length);
      return await _engine.discardStagedSession(StagedBackup(
        sessionId: id,
        sessionDirectory: publishedDir,
        databasePath: '$publishedDir$sep$kStagedDatabaseFileName',
        backupId: '',
        brainId: '',
        sourceSchemaVersion: 0,
        formatVersion: 0,
        databaseSha256: '',
        databaseSizeBytes: 0,
        stagedAt: '',
      ));
    } catch (_) {
      return false;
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
}
