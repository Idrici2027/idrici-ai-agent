import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show Digest, sha256;

import '../brain/brain_storage_location.dart' show InternalBrainLocationProvider;
import 'backup_destination.dart' show isNoSpaceError;
import 'backup_engine.dart' show BackupCancellationToken;
import 'backup_format.dart';
import 'backup_validator.dart';
import 'backup_zip.dart' show StoredZipReader;

// Part 3C2-B1 — Safe staging workspace and secure database extraction.
//
// SCOPE: take a backup that the 3C2-A [BackupValidator] accepted and extract
// its `brain.sqlite` byte-for-byte into a unique, isolated staging directory.
// It does NOT open the extracted file as a database, run integrity checks on
// it, verify records/relationships, migrate, activate, replace the live
// database or roll back. Those belong to Part 3C2-B2 / 3C3. This file does
// not import sqlite3, BrainDatabase or BrainStorage, and never touches the
// live database.
//
// WORKFLOW (BackupStagingEngine.stage)
//   1 validating -> BackupValidator.validate (3C2-A, reused unchanged). A
//                   rejection is returned at once; no workspace is created.
//   2 preparing  -> unique work directory <root>/.tmp/staging-<id>/ created
//                   atomically by the OS (Directory.createTemp); optional
//                   free-space probe.
//   3 extracting -> ONLY the `brain.sqlite` entry is read (located by the
//                   constant name in the 3C1 archive layout) and streamed to
//                   the CONSTANT file name [kStagedDatabaseFileName]. No
//                   archive entry name ever builds a path. SHA-256 and size
//                   are recomputed while writing and compared with the
//                   validated report (the archive could change after
//                   validation). Cancellation is checked between chunks.
//   4 publishing -> staging-session.json is written, then the work directory
//                   is renamed atomically to <root>/staged-<id>/ (never
//                   overwriting). The result is retained for 3C2-B2.
//
// LIFECYCLE / LOCATION  (<application support>/brain_restore_staging/, a
// sibling of brain/ and brain_backups/)
//   .tmp/staging-<id>/   incomplete work; removed on failure/cancel; leftovers
//                        of a killed process removed by
//                        cleanupStaleTemporaryFiles()
//   staged-<id>/         finished session: brain-staged.sqlite (exact copy of
//                        the archive entry) + staging-session.json. NEVER
//                        deleted automatically; only discardStagedSession().
// The root is refused if it equals, contains or lies inside the live Brain
// directory (pure path comparison, before any disk access).
//
// Failure messages contain codes and counts only. Nothing is logged.

const String kStagingDirectoryName = 'brain_restore_staging';
const String kStagingTmpDirectoryName = '.tmp';
const String kStagingWorkPrefix = 'staging-';
const String kStagedPrefix = 'staged-';
const String kStagedDatabaseFileName = 'brain-staged.sqlite';
const String kStagingSessionFileName = 'staging-session.json';
const String kStagingValidationScratchName = 'validation';
const int kStagingSessionFormatVersion = 1;

/// Spare bytes required on top of the database size.
const int kStagingSpaceMarginBytes = 1 << 20;

enum BackupStagingStage { validating, preparing, extracting, publishing, done }

/// Why staging failed. Stable: 3C2-B2 and the UI can switch on it.
enum BackupStagingCode {
  /// 3C2-A rejected the archive; see [BackupStagingResult.validationCode].
  validationFailed,
  unsafeStagingLocation,
  stagingUnavailable,
  insufficientStorage,
  permissionDenied,
  extractionFailed,
  interrupted,
  checksumMismatch,
  publishFailed,
  internalError,
}

/// A finished staging session: the extracted, UNVERIFIED database file.
class StagedBackup {
  const StagedBackup({
    required this.sessionId,
    required this.sessionDirectory,
    required this.databasePath,
    required this.backupId,
    required this.brainId,
    required this.sourceSchemaVersion,
    required this.formatVersion,
    required this.databaseSha256,
    required this.databaseSizeBytes,
    required this.stagedAt,
  });

  final String sessionId;
  final String sessionDirectory;

  /// The extracted database file (exact bytes of the archive entry). It has
  /// NOT been opened, checked or migrated; it is not the live database.
  final String databasePath;
  final String backupId;
  final String brainId;

  /// `schemaVersion` the manifest declared (confirmed by 3C2-A validation).
  final int sourceSchemaVersion;
  final int formatVersion;

  /// SHA-256 of the extracted file (== the archive entry's).
  final String databaseSha256;
  final int databaseSizeBytes;
  final String stagedAt;

  /// Staging in 3C2-B1 never opens or checks the extracted file.
  bool get verified => false;

  /// Staging NEVER activates anything.
  bool get activated => false;

  Map<String, Object?> toJson() => {
        'stagingFormatVersion': kStagingSessionFormatVersion,
        'sessionId': sessionId,
        'backupId': backupId,
        'brainId': brainId,
        'formatVersion': formatVersion,
        'sourceSchemaVersion': sourceSchemaVersion,
        'databaseFile': kStagedDatabaseFileName,
        'databaseSha256': databaseSha256,
        'databaseSizeBytes': databaseSizeBytes,
        'stagedAt': stagedAt,
        'verified': false,
        'activated': false,
      };

  /// Strict parse; null when the JSON is not a session written by this engine.
  static StagedBackup? fromJson(Object? json, String sessionDirectory) {
    try {
      if (json is! Map<String, dynamic>) return null;
      if (json['stagingFormatVersion'] != kStagingSessionFormatVersion ||
          json['databaseFile'] != kStagedDatabaseFileName ||
          json['activated'] != false) {
        return null;
      }
      return StagedBackup(
        sessionId: json['sessionId'] as String,
        sessionDirectory: sessionDirectory,
        databasePath:
            '$sessionDirectory${Platform.pathSeparator}$kStagedDatabaseFileName',
        backupId: json['backupId'] as String,
        brainId: json['brainId'] as String,
        sourceSchemaVersion: json['sourceSchemaVersion'] as int,
        formatVersion: json['formatVersion'] as int,
        databaseSha256: json['databaseSha256'] as String,
        databaseSizeBytes: json['databaseSizeBytes'] as int,
        stagedAt: json['stagedAt'] as String,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Outcome of [BackupStagingEngine.stage]. Never throws for a bad backup.
class BackupStagingResult {
  const BackupStagingResult.staged(StagedBackup this.staged,
      {BackupValidationReport? this.validationReport})
      : code = null,
        message = null,
        failedStage = null,
        validationCode = null,
        validationPassed = true;
  const BackupStagingResult.failed({
    required BackupStagingCode this.code,
    required String this.message,
    required BackupStagingStage this.failedStage,
    this.validationCode,
    this.validationPassed = false,
  })  : staged = null,
        validationReport = null;

  final StagedBackup? staged;
  final BackupStagingCode? code;
  final String? message;
  final BackupStagingStage? failedStage;

  /// Set when [code] is [BackupStagingCode.validationFailed].
  final BackupValidationCode? validationCode;

  /// Part 3C2-B2B2 (additive): true once the 3C2-A validator accepted the
  /// archive, whatever happened afterwards (so a later extraction failure can
  /// be told apart from a rejected backup). False when validation was
  /// rejected or never reached.
  final bool validationPassed;

  /// Part 3C2-B2B2 (additive): the validator's report (row counts measured on
  /// the archived database). Set only when [isStaged].
  final BackupValidationReport? validationReport;

  bool get isStaged => staged != null;
}

class _Fail implements Exception {
  _Fail(this.code, this.message);
  final BackupStagingCode code;
  final String message;
}

/// Stages validated backups. One instance can run several sessions; each has
/// its own random directory, so sessions never share a path.
class BackupStagingEngine {
  BackupStagingEngine({
    required this.stagingRoot,
    required this.liveDatabaseDirectory,
    this.validator = const BackupValidator(),
    this.availableBytes,
    this.onStage,
  });

  /// `<application support>/brain_restore_staging`, checked against
  /// `<application support>/brain` (the live directory), which is never
  /// opened or created.
  static Future<BackupStagingEngine> forInternalStorage({
    required Future<Directory> Function() baseDirectory,
    Future<int?> Function(Directory directory)? availableBytes,
    void Function(BackupStagingStage stage)? onStage,
  }) async {
    final base = await baseDirectory();
    final sep = Platform.pathSeparator;
    return BackupStagingEngine(
      stagingRoot: Directory('${base.path}$sep$kStagingDirectoryName'),
      liveDatabaseDirectory: Directory(
          '${base.path}$sep${InternalBrainLocationProvider.directoryName}'),
      availableBytes: availableBytes,
      onStage: onStage,
    );
  }

  final Directory stagingRoot;

  /// Directory of the LIVE database. Used only to refuse an unsafe staging
  /// root; nothing in it is ever read, created or modified.
  final Directory liveDatabaseDirectory;

  /// The 3C2-A validator that gates extraction (injectable for tests).
  final BackupValidator validator;

  /// Free-space probe (Dart has no portable one). null = unknown.
  final Future<int?> Function(Directory directory)? availableBytes;

  /// Progress callback; also the fault-injection point used by tests (an
  /// exception thrown here is handled like a real I/O failure).
  final void Function(BackupStagingStage stage)? onStage;

  int _activeRuns = 0;

  String get _sep => Platform.pathSeparator;
  String get _tmpPath => '${stagingRoot.path}$_sep$kStagingTmpDirectoryName';

  Future<BackupStagingResult> stage(
    File archive, {
    BackupCancellationToken? cancellation,
  }) async {
    final token = cancellation ?? BackupCancellationToken();
    var stage = BackupStagingStage.validating;
    Directory? work;
    var published = false;
    var validated = false; // 3C2-B2B2: set once the 3C2-A validator accepted
    _activeRuns++;

    void enter(BackupStagingStage s) {
      stage = s;
      onStage?.call(s);
      if (token.isCancelled) {
        throw _Fail(BackupStagingCode.interrupted, 'Staging was cancelled');
      }
    }

    try {
      _guardLocation();

      // 1. Validation (3C2-A). Rejection => return at once, nothing created.
      enter(BackupStagingStage.validating);
      final validation = await validator.validate(
        archive,
        scratchDirectory:
            Directory('$_tmpPath$_sep$kStagingValidationScratchName'),
      );
      if (!validation.isValid) {
        if (validation.code == BackupValidationCode.scratchUnavailable) {
          // The backup was not judged; the staging area itself is unusable.
          return BackupStagingResult.failed(
            code: BackupStagingCode.stagingUnavailable,
            message: 'The staging directory is not writable',
            failedStage: stage,
          );
        }
        return BackupStagingResult.failed(
          code: BackupStagingCode.validationFailed,
          message: 'Backup validation failed (${validation.code!.name}): '
              '${validation.message}',
          failedStage: stage,
          validationCode: validation.code,
        );
      }
      final report = validation.report!;
      validated = true;
      if (token.isCancelled) {
        throw _Fail(BackupStagingCode.interrupted, 'Staging was cancelled');
      }

      // 2. Unique private work directory (created atomically by the OS).
      enter(BackupStagingStage.preparing);
      await Directory(_tmpPath).create(recursive: true);
      work = await Directory(_tmpPath).createTemp(kStagingWorkPrefix);
      final sessionId =
          _baseName(work.path).substring(kStagingWorkPrefix.length);
      final need = report.databaseSizeBytes + kStagingSpaceMarginBytes;
      final free = await availableBytes?.call(stagingRoot);
      if (free != null && free < need) {
        throw _Fail(BackupStagingCode.insufficientStorage,
            'Not enough free space to stage the backup (need $need bytes)');
      }

      // 3. Extraction of brain.sqlite only, to a constant file name.
      enter(BackupStagingStage.extracting);
      await _extract(
          archive, File('${work.path}$_sep$kStagedDatabaseFileName'), report,
          token);

      // 4. Publish: metadata, then atomic rename. Never overwrite.
      enter(BackupStagingStage.publishing);
      final finalDir = '${stagingRoot.path}$_sep$kStagedPrefix$sessionId';
      final session = StagedBackup(
        sessionId: sessionId,
        sessionDirectory: finalDir,
        databasePath: '$finalDir$_sep$kStagedDatabaseFileName',
        backupId: report.backupId,
        brainId: report.brainId,
        sourceSchemaVersion: report.schemaVersion,
        formatVersion: report.formatVersion,
        databaseSha256: report.databaseSha256,
        databaseSizeBytes: report.databaseSizeBytes,
        stagedAt: DateTime.now().toUtc().toIso8601String(),
      );
      await File('${work.path}$_sep$kStagingSessionFileName')
          .writeAsString(jsonEncode(session.toJson()), flush: true);
      if (await Directory(finalDir).exists()) {
        throw _Fail(BackupStagingCode.publishFailed,
            'The staged session directory already exists');
      }
      await work.rename(finalDir);
      published = true;
      stage = BackupStagingStage.done;
      onStage?.call(BackupStagingStage.done);
      return BackupStagingResult.staged(session, validationReport: report);
    } on _Fail catch (f) {
      return BackupStagingResult.failed(
          code: f.code,
          message: f.message,
          failedStage: stage,
          validationPassed: validated);
    } on FileSystemException catch (e) {
      final os = e.osError?.errorCode;
      final BackupStagingCode code;
      if (isNoSpaceError(e)) {
        code = BackupStagingCode.insufficientStorage;
      } else if (os == 13 || os == 1 || (Platform.isWindows && os == 5)) {
        // POSIX: EACCES / EPERM. errno 5 is EIO on POSIX, so it only means
        // "access denied" on Windows.
        code = BackupStagingCode.permissionDenied;
      } else if (stage == BackupStagingStage.extracting) {
        code = BackupStagingCode.extractionFailed;
      } else if (stage == BackupStagingStage.publishing) {
        code = BackupStagingCode.publishFailed;
      } else {
        code = BackupStagingCode.stagingUnavailable;
      }
      return BackupStagingResult.failed(
          code: code,
          message: 'A file operation failed while staging (${code.name})',
          failedStage: stage,
          validationPassed: validated);
    } catch (_) {
      return BackupStagingResult.failed(
          code: BackupStagingCode.internalError,
          message: 'Unexpected staging error',
          failedStage: stage,
          validationPassed: validated);
    } finally {
      _activeRuns--;
      if (work != null && !published) {
        try {
          await work.delete(recursive: true);
        } catch (_) {
          // Best effort; cleanupStaleTemporaryFiles() removes leftovers.
        }
      }
    }
  }

  /// Finished sessions on disk (survives an app restart). Listed only if the
  /// metadata parses and the database file has the recorded size. Read-only.
  Future<List<StagedBackup>> listStagedSessions() async {
    final out = <StagedBackup>[];
    if (!await stagingRoot.exists()) return out;
    await for (final e in stagingRoot.list(followLinks: false)) {
      if (e is! Directory || !_baseName(e.path).startsWith(kStagedPrefix)) {
        continue;
      }
      try {
        final meta = File('${e.path}$_sep$kStagingSessionFileName');
        final s = StagedBackup.fromJson(
            jsonDecode(await meta.readAsString()), e.path);
        if (s == null) continue;
        final db = File(s.databasePath);
        if (!await db.exists() || await db.length() != s.databaseSizeBytes) {
          continue;
        }
        out.add(s);
      } catch (_) {
        continue;
      }
    }
    out.sort((a, b) => a.stagedAt.compareTo(b.stagedAt));
    return out;
  }

  /// Explicitly removes ONE finished session. Never called by the engine;
  /// reserved for the caller (3C2-B2 / 3C3) once a session is no longer
  /// needed. Refuses anything that is not a direct `staged-*` child of the
  /// staging root. Returns whether it was removed.
  Future<bool> discardStagedSession(StagedBackup session) async {
    final dir = Directory(session.sessionDirectory);
    if (!_baseName(dir.path).startsWith(kStagedPrefix) ||
        _normalize(_parent(dir.path)) != _normalize(stagingRoot.path)) {
      return false;
    }
    if (!await dir.exists()) return false;
    await dir.delete(recursive: true);
    return true;
  }

  /// Removes leftovers of KILLED runs: `.tmp/staging-*` work directories and
  /// leftover validator scratch directories. Does nothing while a run of this
  /// engine is active and never touches `staged-*`. Returns the number of
  /// directories removed.
  Future<int> cleanupStaleTemporaryFiles() async {
    if (_activeRuns > 0) return 0;
    var removed = 0;
    final tmp = Directory(_tmpPath);
    if (!await tmp.exists()) return 0;
    await for (final e in tmp.list(followLinks: false)) {
      if (e is! Directory) continue;
      final name = _baseName(e.path);
      if (name.startsWith(kStagingWorkPrefix)) {
        try {
          await e.delete(recursive: true);
          removed++;
        } catch (_) {}
      } else if (name == kStagingValidationScratchName) {
        await for (final c in e.list(followLinks: false)) {
          if (c is Directory &&
              _baseName(c.path).startsWith('idrici-validate-')) {
            try {
              await c.delete(recursive: true);
              removed++;
            } catch (_) {}
          }
        }
      }
    }
    return removed;
  }

  // ---------------------------------------------------------- internals

  /// Pure path comparison, before any I/O: the staging root must be neither
  /// the live directory, nor inside it, nor contain it.
  void _guardLocation() {
    final root = _normalize(stagingRoot.path);
    final live = _normalize(liveDatabaseDirectory.path);
    if (_within(root, live) || _within(live, root)) {
      throw _Fail(BackupStagingCode.unsafeStagingLocation,
          'The staging directory must be separate from the live database '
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
  String _parent(String p) => p.substring(0, p.lastIndexOf(_sep));

  Future<void> _extract(File archive, File dest, BackupValidationReport report,
      BackupCancellationToken token) async {
    final StoredZipReader reader;
    try {
      reader = await StoredZipReader.open(archive);
    } catch (_) {
      throw _Fail(BackupStagingCode.extractionFailed,
          'The archive could not be opened for extraction');
    }
    // Only the known database entry; located by its constant name.
    final entry = reader.entry(kDatabaseEntry);
    if (entry == null || entry.size != report.databaseSizeBytes) {
      throw _Fail(BackupStagingCode.extractionFailed,
          'The archive no longer matches the validated backup');
    }
    await dest.create(exclusive: true);
    final raf = await dest.open(mode: FileMode.writeOnly);
    var seen = 0;
    final sink = _DigestSink();
    final conv = sha256.startChunkedConversion(sink);
    try {
      await for (final chunk in reader.readEntry(entry)) {
        if (token.isCancelled) {
          throw _Fail(BackupStagingCode.interrupted, 'Staging was cancelled');
        }
        await raf.writeFrom(chunk);
        conv.add(chunk);
        seen = (seen + chunk.length).toInt();
      }
      await raf.flush();
    } finally {
      await raf.close();
    }
    conv.close();
    if (seen != report.databaseSizeBytes ||
        sink.value.toString() != report.databaseSha256 ||
        await dest.length() != report.databaseSizeBytes) {
      throw _Fail(BackupStagingCode.checksumMismatch,
          'The extracted file differs from the validated backup entry');
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? _value;
  Digest get value => _value!;
  @override
  void add(Digest data) => _value = data;
  @override
  void close() {}
}
