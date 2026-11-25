import '../brain/brain_migration.dart';

/// Base class of every Part 3C1 (backup) error. The live database is never
/// modified by a failing backup; these errors only describe why no (valid)
/// archive was produced.
class BackupException extends BrainStorageException {
  const BackupException(super.message);
}

/// The destination does not exist, is not a directory, or cannot be written.
class BackupDestinationUnavailableException extends BackupException {
  BackupDestinationUnavailableException(String message, [this.cause])
      : super(cause == null ? message : '$message: $cause');
  final Object? cause;
}

/// The destination permission was revoked or refused (SAF).
class BackupPermissionException extends BackupException {
  const BackupPermissionException(super.message);
}

/// The destination kind cannot receive a backup in this version of the app
/// (SAF file writing is not part of the native channel v1).
class BackupDestinationUnsupportedException extends BackupException {
  const BackupDestinationUnsupportedException(super.message);
}

/// Not enough free space (preflight estimate or an ENOSPC / SQLITE_FULL error).
class BackupInsufficientStorageException extends BackupException {
  BackupInsufficientStorageException(String message, [this.cause])
      : super(cause == null ? message : '$message: $cause');
  final Object? cause;
}

/// The SQLite snapshot could not be produced.
class BackupSnapshotException extends BackupException {
  BackupSnapshotException(String message, [this.cause])
      : super(cause == null ? message : '$message: $cause');
  final Object? cause;
}

/// A produced or inspected backup failed an integrity check (checksum, size,
/// manifest, SQLite integrity, row counts, archive structure).
class BackupVerificationException extends BackupException {
  const BackupVerificationException(super.message);
}

/// The operation was cancelled or interrupted. Temporary files were removed.
class BackupInterruptedException extends BackupException {
  const BackupInterruptedException([super.message = 'Backup was interrupted']);
}

/// Another backup is already running.
class BackupBusyException extends BackupException {
  const BackupBusyException() : super('A backup is already running');
}

/// Any other I/O failure while writing or publishing the archive.
class BackupWriteException extends BackupException {
  BackupWriteException(String message, [this.cause])
      : super(cause == null ? message : '$message: $cause');
  final Object? cause;
}
