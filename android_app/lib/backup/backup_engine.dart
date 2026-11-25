import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:sqlite3/sqlite3.dart';

import '../brain/brain_backup_foundation.dart' show BrainBackupSnapshot;
import '../brain/brain_database.dart';
import '../brain/brain_migration.dart';
import 'backup_brain_foundation.dart';
import 'backup_destination.dart';
import 'backup_exceptions.dart';
import 'backup_format.dart';
import 'backup_sql.dart';
import 'backup_zip.dart';

/// Stages of one backup run, reported through [BackupEngine.onStage].
enum BackupStage {
  preparing,
  snapshot,

  /// B129: تجميع لقطة العقل الموحدة وتضمينها. **لا تُبلَّغ** إلا إن مُرّر
  /// [BackupEngine.foundationProvider]، فلا يتغير تسلسل المراحل للمستدعين
  /// القدامى.
  foundation,
  verifyingSnapshot,
  writingArchive,
  verifyingArchive,
  publishing,
  done,
}

/// Cooperative cancellation. Checked between stages and between file chunks.
class BackupCancellationToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
  void throwIfCancelled() {
    if (_cancelled) throw const BackupInterruptedException('Backup cancelled');
  }
}

class BackupResult {
  const BackupResult({
    required this.location,
    required this.fileName,
    required this.sizeBytes,
    required this.archiveSha256,
    required this.manifest,
  });

  /// Final path (or URI) of the archive.
  final String location;
  final String fileName;
  final int sizeBytes;

  /// SHA-256 of the whole archive file (informational; not stored inside it).
  final String archiveSha256;
  final BackupManifest manifest;
}

/// Outcome of [BackupVerifier.verify].
class BackupVerificationReport {
  const BackupVerificationReport(this.manifest, this.databaseSha256);
  final BackupManifest manifest;
  final String databaseSha256;
}

/// Verifies an archive written by [BackupEngine]. It checks structure,
/// manifest, per-entry CRC-32 and SHA-256 against `checksums.sha256` and the
/// manifest. It extracts nothing and never touches a live database
/// (restoring is a later part).
class BackupVerifier {
  static Future<BackupVerificationReport> verify(File archive) async {
    if (!await archive.exists()) {
      throw BackupVerificationException('Archive not found: ${archive.path}');
    }
    final zip = await StoredZipReader.open(archive);
    final names = zip.entries.map((e) => e.name).toSet();
    final expected = {kManifestEntry, kChecksumsEntry, kDatabaseEntry};
    if (names.length != zip.entries.length ||
        names.length != expected.length ||
        !names.containsAll(expected)) {
      throw BackupVerificationException(
          'Unexpected archive entries: ${zip.entries.map((e) => e.name).toList()}');
    }

    final manifestEntry = zip.entry(kManifestEntry)!;
    final manifestBytes = await zip.readBytes(manifestEntry);
    final checksums = parseChecksums(String.fromCharCodes(
        await zip.readBytes(zip.entry(kChecksumsEntry)!)));
    if (checksums.length != 2 ||
        !checksums.containsKey(kManifestEntry) ||
        !checksums.containsKey(kDatabaseEntry)) {
      throw const BackupVerificationException(
          'checksums.sha256 must list manifest.json and brain.sqlite');
    }

    final manifestHash = sha256.convert(manifestBytes).toString();
    if (manifestHash != checksums[kManifestEntry]) {
      throw const BackupVerificationException('manifest.json checksum mismatch');
    }
    final manifest = BackupManifest.parse(manifestBytes);
    if (manifest.database.entry != kDatabaseEntry) {
      throw const BackupVerificationException('Manifest names an unknown database entry');
    }

    final db = zip.entry(kDatabaseEntry)!;
    if (db.size != manifest.database.sizeBytes) {
      throw const BackupVerificationException('brain.sqlite size mismatch');
    }
    final d = await zip.digest(db);
    if (d.crc32 != db.crc32) {
      throw const BackupVerificationException('brain.sqlite CRC-32 mismatch');
    }
    if (d.sha256 != checksums[kDatabaseEntry] ||
        d.sha256 != manifest.database.sha256) {
      throw const BackupVerificationException('brain.sqlite SHA-256 mismatch');
    }
    return BackupVerificationReport(manifest, d.sha256);
  }
}

/// Part 3C1 backup engine: writes a complete, consistent, portable backup of
/// the live Brain database into a versioned archive (docs/BACKUP_FORMAT.md).
///
/// Safety rules implemented here:
///  * the live database file is NEVER copied: a consistent snapshot is taken
///    with SQLite `VACUUM INTO` (reads one consistent view including committed
///    WAL frames, does not block writers, never modifies the source);
///  * the engine opens NO second long-lived database: the snapshot is opened
///    read-only for a moment to inspect it, then released;
///  * everything is built in a private temporary directory, verified, and only
///    then published; any failure or cancellation removes the temporary files;
///  * an existing backup file is never overwritten;
///  * nothing here restores, rolls back or migrates anything.
class BackupEngine {
  BackupEngine({
    required this.database,
    required this.destination,
    this.appVersion = '0.3.0+3',
    this.onStage,
    this.availableBytes,
    this.foundationProvider,
    this.foundationEmbedder = const BrainFoundationEmbedder(),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  /// B129: يجمع لقطة العقل الموحدة (فهرس الهوية والمصدر والمكان والحالة
  /// والإصدار والعلاقات + علامات الحذف النهائي) من الأنظمة الموجودة، عادةً
  /// `BrainBackupFoundation.collect`. تُستدعى **بعد** أخذ لقطة القاعدة مباشرة
  /// كي تُقرأ علامات الحذف في أحدث وقت ممكن. تُضمَّن اللقطة في `brain_meta`
  /// لنسخة اللقطة المؤقتة (لا القاعدة الحيّة) وبصمتها في المانيفست.
  ///
  /// **الفشل مغلق:** إن رمى المزوّد (سجل آثار غير مقروء مثلاً) فشل النسخ كله
  /// ولا يُنتَج أرشيف بلا علامات حذف، لأنه قد يُعيد عنصراً محذوفاً نهائياً.
  /// null: سلوك ما قبل B129 (بلا لقطة).
  final Future<BrainBackupSnapshot> Function()? foundationProvider;
  final BrainFoundationEmbedder foundationEmbedder;

  final BrainDatabase database;
  final BackupDestination destination;
  final String appVersion;

  /// Progress hook, called when a stage starts. If it throws, the backup
  /// fails and temporary files are cleaned (used by tests to simulate
  /// interruptions and disk errors).
  final void Function(BackupStage stage)? onStage;

  /// Optional free-space probe (Dart has no portable one). Return null when
  /// unknown. When it reports less than the estimate, the backup is refused
  /// before any work.
  final Future<int?> Function(Directory directory)? availableBytes;

  final DateTime Function() _clock;

  static const String tempPrefix = '.tmp-backup-';
  static bool _busy = false;

  /// Creates a backup. See the class comment for the guarantees.
  Future<BackupResult> createBackup({BackupCancellationToken? cancel}) async {
    if (_busy) throw const BackupBusyException();
    _busy = true;
    Directory? work;
    try {
      void step(BackupStage s) {
        cancel?.throwIfCancelled();
        onStage?.call(s);
        cancel?.throwIfCancelled();
      }

      step(BackupStage.preparing);
      final db = database.raw; // throws BrainClosedException when closed
      // Pure path comparison, BEFORE any I/O: a bad destination must not even
      // create a directory next to the live database.
      _rejectLiveDatabaseDirectory();
      await destination.ensureAvailable();

      final root = destination.stagingRoot;
      try {
        await root.create(recursive: true);
      } on FileSystemException catch (e) {
        throw isNoSpaceError(e)
            ? BackupInsufficientStorageException('No space left', e)
            : BackupDestinationUnavailableException(
                'Cannot create staging directory', e);
      }
      await cleanupStaleTemporaryFiles(alreadyLocked: true);

      final logicalSize = _logicalDatabaseSize(db);
      final needed = logicalSize * 2 + (1 << 20); // snapshot + archive copy
      final free = await availableBytes?.call(root);
      if (free != null && free < needed) {
        throw BackupInsufficientStorageException(
            'Not enough free space: need about $needed bytes, have $free');
      }

      final backupId = _randomHex(16);
      final now = _clock().toUtc();
      work = Directory('${root.path}${Platform.pathSeparator}$tempPrefix$backupId');
      try {
        await work.create(recursive: true);
      } on FileSystemException catch (e) {
        throw isNoSpaceError(e)
            ? BackupInsufficientStorageException('No space left', e)
            : BackupWriteException('Cannot create temporary directory', e);
      }
      final snapFile = File('${work.path}${Platform.pathSeparator}$kDatabaseEntry');

      // 1. Consistent snapshot of the live database.
      step(BackupStage.snapshot);
      final liveVersion = database.schemaVersion;
      try {
        db.execute(BackupSql.snapshot, [snapFile.path]);
      } on SqliteException catch (e) {
        // SQLITE_FULL = 13
        if (e.resultCode == 13) {
          throw BackupInsufficientStorageException('Disk full while snapshotting', e);
        }
        throw BackupSnapshotException('SQLite snapshot failed', e);
      } on FileSystemException catch (e) {
        throw isNoSpaceError(e)
            ? BackupInsufficientStorageException('No space left', e)
            : BackupSnapshotException('Snapshot file error', e);
      }

      // 1b. B129: لقطة العقل الموحدة تُضمَّن في نسخة اللقطة المؤقتة فقط.
      BrainFoundationEmbedding? embedding;
      final provider = foundationProvider;
      if (provider != null) {
        step(BackupStage.foundation);
        final BrainBackupSnapshot collected;
        try {
          collected = await provider();
        } on BackupException {
          rethrow;
        } catch (e) {
          throw BackupSnapshotException(
              'Brain foundation could not be collected (no partial backup)', e);
        }
        embedding = foundationEmbedder.prepare(collected);
        foundationEmbedder.embed(snapFile, embedding);
      }

      // 2. Inspect the snapshot (never the live file).
      step(BackupStage.verifyingSnapshot);
      final info = _inspectSnapshot(snapFile, liveVersion, database.brainId);
      final dbSha = (await sha256.bind(snapFile.openRead()).first).toString();
      final dbSize = await snapFile.length();

      // 3. Manifest, checksums, archive.
      step(BackupStage.writingArchive);
      final manifest = BackupManifest(
        backupId: backupId,
        createdAt: _isoMillis(now),
        appVersion: appVersion,
        database: BackupDatabaseInfo(
          entry: kDatabaseEntry,
          sizeBytes: dbSize,
          sha256: dbSha,
          schemaVersion: info.schemaVersion,
          tableCounts: info.tableCounts,
          brainId: info.brainId,
          brainCreatedAt: info.createdAt,
        ),
        brainFoundation: embedding?.info,
      );
      final manifestBytes = Uint8List.fromList(manifest.encode());
      final checksumBytes = Uint8List.fromList(formatChecksums({
        kManifestEntry: sha256.convert(manifestBytes).toString(),
        kDatabaseEntry: dbSha,
      }).codeUnits);
      final part = File('${work.path}${Platform.pathSeparator}archive.part');
      try {
        await writeStoredZip(
          part,
          [
            ZipSource.bytes(kManifestEntry, manifestBytes),
            ZipSource.bytes(kChecksumsEntry, checksumBytes),
            ZipSource.file(kDatabaseEntry, snapFile),
          ],
          checkCancelled: cancel?.throwIfCancelled,
        );
      } on FileSystemException catch (e) {
        throw isNoSpaceError(e)
            ? BackupInsufficientStorageException('No space left', e)
            : BackupWriteException('Cannot write archive', e);
      }

      // 4. Read the staged archive back and verify it.
      step(BackupStage.verifyingArchive);
      final report = await BackupVerifier.verify(part);
      if (report.databaseSha256 != dbSha) {
        throw const BackupVerificationException('Archive does not match snapshot');
      }
      final archiveSize = await part.length();
      final archiveSha = (await sha256.bind(part.openRead()).first).toString();

      // 5. Publish (atomic rename for local destinations).
      step(BackupStage.publishing);
      final fileName = 'idrici-brain-backup-${_compact(now)}-'
          '${backupId.substring(0, 8)}.$kBackupFileExtension';
      final location = await destination.publish(part, fileName);
      onStage?.call(BackupStage.done);
      return BackupResult(
        location: location,
        fileName: fileName,
        sizeBytes: archiveSize,
        archiveSha256: archiveSha,
        manifest: manifest,
      );
    } catch (e) {
      throw _classify(e);
    } finally {
      if (work != null) await _deleteQuietly(work);
      _busy = false;
    }
  }

  /// Removes temporary backup directories left by an interrupted run (for
  /// example after the process was killed). Touches only directories named
  /// `.tmp-backup-*` inside this destination's staging root. Returns how many
  /// were removed. Refuses to run while a backup is in progress.
  Future<int> cleanupStaleTemporaryFiles({bool alreadyLocked = false}) async {
    if (!alreadyLocked) {
      if (_busy) throw const BackupBusyException();
      _busy = true;
    }
    try {
      final root = destination.stagingRoot;
      if (!await root.exists()) return 0;
      var removed = 0;
      await for (final e in root.list(followLinks: false)) {
        final name = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (e is Directory && name.startsWith(tempPrefix)) {
          if (await _deleteQuietly(e)) removed++;
        }
      }
      return removed;
    } finally {
      if (!alreadyLocked) _busy = false;
    }
  }

  // ---------------------------------------------------------------- helpers

  void _rejectLiveDatabaseDirectory() {
    final p = database.path;
    if (p == null) return;
    final liveDir = File(p).absolute.parent.path;
    final stage = destination.stagingRoot.absolute.path;
    if (stage == liveDir || stage.startsWith('$liveDir${Platform.pathSeparator}')) {
      throw BackupDestinationUnavailableException(
          'The backup destination must not be inside the live database '
          'directory ($liveDir)');
    }
  }

  int _logicalDatabaseSize(Database db) {
    final pages = db.select(BackupSql.pageCount).first.values.first as int;
    final size = db.select(BackupSql.pageSize).first.values.first as int;
    return pages * size;
  }

  _SnapshotInfo _inspectSnapshot(File file, int expectedVersion, String brainId) {
    final Database snap;
    try {
      snap = sqlite3.open(file.path, mode: OpenMode.readOnly);
    } catch (e) {
      throw BackupVerificationException('Snapshot cannot be opened: $e');
    }
    try {
      final integrity = snap.select(BackupSql.integrityCheck);
      if (integrity.length != 1 || integrity.first.values.first != 'ok') {
        throw BackupVerificationException(
            'Snapshot failed integrity_check: ${integrity.map((r) => r.values.first).join('; ')}');
      }
      final fk = snap.select(BackupSql.foreignKeyCheck);
      if (fk.isNotEmpty) {
        throw BackupVerificationException(
            'Snapshot has ${fk.length} foreign key violation(s)');
      }
      final version = snap.select(BackupSql.userVersion).first.values.first as int;
      if (version != expectedVersion) {
        throw BackupVerificationException(
            'Snapshot schema v$version differs from live v$expectedVersion');
      }
      String meta(String key) {
        final r = snap.select(BackupSql.metaValue, [key]);
        if (r.isEmpty) {
          throw BackupVerificationException('brain_meta.$key missing in snapshot');
        }
        return r.first['value'] as String;
      }

      final snapId = meta('brain_id');
      if (snapId != brainId) {
        throw const BackupVerificationException('Snapshot brain_id differs from live');
      }
      final counts = <String, int>{};
      for (final row in snap.select(BackupSql.listTables)) {
        final t = row['name'] as String;
        counts[t] = snap.select(BackupSql.countRows(t)).first['n'] as int;
      }
      return _SnapshotInfo(version, counts, snapId, meta('created_at'));
    } finally {
      snap.dispose();
    }
  }

  BackupException _classify(Object e) {
    if (e is BackupException) return e;
    if (e is BrainStorageException) {
      // e.g. BrainClosedException: surface unchanged semantics, wrapped.
      return BackupSnapshotException('Brain database not usable', e);
    }
    if (e is FileSystemException) {
      if (isNoSpaceError(e)) {
        return BackupInsufficientStorageException('No space left', e);
      }
      return BackupWriteException('File error', e);
    }
    return BackupWriteException('Unexpected backup failure', e);
  }

  static Future<bool> _deleteQuietly(FileSystemEntity e) async {
    try {
      if (await e.exists()) await e.delete(recursive: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  static String _randomHex(int bytes) {
    final r = Random.secure();
    return List.generate(bytes, (_) => r.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static String _two(int v) => v.toString().padLeft(2, '0');
  static String _compact(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}${_two(t.month)}${_two(t.day)}'
      'T${_two(t.hour)}${_two(t.minute)}${_two(t.second)}Z';
  static String _isoMillis(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${_two(t.month)}-${_two(t.day)}'
      'T${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}.'
      '${t.millisecond.toString().padLeft(3, '0')}Z';
}

class _SnapshotInfo {
  const _SnapshotInfo(this.schemaVersion, this.tableCounts, this.brainId, this.createdAt);
  final int schemaVersion;
  final Map<String, int> tableCounts;
  final String brainId;
  final String createdAt;
}
