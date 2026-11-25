import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../saf/saf_models.dart';
import 'backup_exceptions.dart';

/// Where a finished backup archive is delivered.
///
/// The engine always builds the archive in a LOCAL staging directory
/// ([stagingRoot]) and only then asks the destination to [publish] it.
abstract class BackupDestination {
  /// Human-readable description for logs and error messages.
  String get label;

  /// Local directory where temporary files are created. For a destination on
  /// the same file system as the final location, [publish] can then be an
  /// atomic rename.
  Directory get stagingRoot;

  /// Verifies the destination is usable NOW. Throws a [BackupException]
  /// subtype describing the problem. Must not create backup content.
  Future<void> ensureAvailable();

  /// Moves/copies the finished, verified archive to its final place and
  /// returns the final location (path or URI). Never overwrites an existing
  /// file. The staged file is consumed on success.
  Future<String> publish(File stagedArchive, String fileName);
}

/// A directory on the local file system (app-private internal storage, or any
/// plain directory path). This is the destination fully supported in 3C1.
class LocalDirectoryBackupDestination implements BackupDestination {
  LocalDirectoryBackupDestination(this.directory);

  /// Directory name of the default internal backup location, a SIBLING of the
  /// live `brain/` directory (never inside it).
  static const String internalDirectoryName = 'brain_backups';

  /// `<application support>/brain_backups`.
  static Future<LocalDirectoryBackupDestination> internal({
    Future<Directory> Function()? baseDirectory,
  }) async {
    final Directory base;
    try {
      base = await (baseDirectory ?? getApplicationSupportDirectory)();
    } catch (e) {
      throw BackupDestinationUnavailableException(
          'Cannot resolve the internal storage directory', e);
    }
    return LocalDirectoryBackupDestination(
        Directory('${base.path}${Platform.pathSeparator}$internalDirectoryName'));
  }

  final Directory directory;

  @override
  String get label => 'directory ${directory.path}';

  @override
  Directory get stagingRoot =>
      Directory('${directory.path}${Platform.pathSeparator}.tmp');

  @override
  Future<void> ensureAvailable() async {
    try {
      await directory.create(recursive: true);
      final probe = File('${directory.path}${Platform.pathSeparator}'
          '.write_probe_${DateTime.now().microsecondsSinceEpoch}');
      try {
        await probe.writeAsString('ok', flush: true);
      } finally {
        if (await probe.exists()) await probe.delete();
      }
    } on FileSystemException catch (e) {
      if (isNoSpaceError(e)) {
        throw BackupInsufficientStorageException(
            'No space left at ${directory.path}', e);
      }
      throw BackupDestinationUnavailableException(
          'Backup directory is not usable (${directory.path})', e);
    } catch (e) {
      throw BackupDestinationUnavailableException(
          'Backup directory is not usable (${directory.path})', e);
    }
  }

  @override
  Future<String> publish(File stagedArchive, String fileName) async {
    final target = File('${directory.path}${Platform.pathSeparator}$fileName');
    if (await target.exists()) {
      // Never overwrite an existing backup.
      throw BackupWriteException('Backup file already exists: ${target.path}');
    }
    try {
      await stagedArchive.rename(target.path);
    } on FileSystemException catch (e) {
      if (isNoSpaceError(e)) {
        throw BackupInsufficientStorageException('No space left', e);
      }
      throw BackupWriteException('Cannot publish backup to ${target.path}', e);
    }
    return target.path;
  }
}

/// Writes a finished archive into a SAF folder. The native channel `idrici/saf`
/// v1 (Part 3B) has NO file-write operation, so no implementation exists yet.
/// A future part provides one; the signature below is what the engine needs.
typedef SafArchiveWriter = Future<String> Function(
    String folderUri, String fileName, File stagedArchive);

/// SAF-selected destination. It reports the real SAF state (revoked,
/// unavailable, read-only...) using the existing Part 3B service, and can
/// deliver an archive only when a [SafArchiveWriter] is supplied. Without one
/// it fails EARLY with [BackupDestinationUnsupportedException] (before any
/// snapshot work), so no usable backup is ever silently skipped.
class SafBackupDestination implements BackupDestination {
  SafBackupDestination({
    required this.getStatus,
    required Directory stagingDirectory,
    this.writer,
  }) : _staging = stagingDirectory;

  /// Typically `safService.getStatus`.
  final Future<SafStatusResult> Function() getStatus;
  final SafArchiveWriter? writer;
  final Directory _staging;
  String? _uri;

  @override
  String get label => 'SAF folder ${_uri ?? '(unresolved)'}';

  @override
  Directory get stagingRoot => _staging;

  @override
  Future<void> ensureAvailable() async {
    final SafStatusResult s;
    try {
      s = await getStatus();
    } catch (e) {
      throw BackupDestinationUnavailableException('SAF status check failed', e);
    }
    _uri = s.uri;
    switch (s.state) {
      case SafStorageState.selected:
        if (!s.isUsable) {
          throw BackupPermissionException(
              'SAF folder is not writable: ${s.message}');
        }
        if (writer == null || s.uri == null) {
          throw const BackupDestinationUnsupportedException(
              'SAF file writing is not available in native channel v1 '
              '(Part 3B). Use the internal destination.');
        }
        return;
      case SafStorageState.permissionRevoked:
      case SafStorageState.permissionDenied:
        throw BackupPermissionException(
            'SAF permission was revoked or refused: ${s.message}');
      case SafStorageState.readWriteFailure:
        throw BackupPermissionException(
            'SAF folder is read-only: ${s.message}');
      case SafStorageState.noFolderSelected:
      case SafStorageState.cancelled:
        throw BackupDestinationUnavailableException(
            'No SAF folder is selected');
      case SafStorageState.storageUnavailable:
      case SafStorageState.folderInaccessible:
        throw BackupDestinationUnavailableException(
            'SAF folder is unavailable: ${s.message}');
      case SafStorageState.unsupportedPlatform:
      case SafStorageState.channelError:
        throw BackupDestinationUnavailableException(
            'SAF is not usable (${s.errorCode ?? s.state.name}): ${s.message}');
    }
  }

  @override
  Future<String> publish(File stagedArchive, String fileName) async {
    final w = writer;
    final uri = _uri;
    if (w == null || uri == null) {
      throw const BackupDestinationUnsupportedException(
          'SAF file writing is not available in native channel v1');
    }
    try {
      return await w(uri, fileName, stagedArchive);
    } on BackupException {
      rethrow;
    } catch (e) {
      throw BackupWriteException('SAF write failed', e);
    }
  }
}

/// ENOSPC (28, Linux/Android) or EDQUOT (122): the disk or quota is full.
bool isNoSpaceError(Object e) {
  if (e is FileSystemException) {
    final code = e.osError?.errorCode;
    return code == 28 || code == 122;
  }
  return false;
}
