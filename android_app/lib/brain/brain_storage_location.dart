import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'brain_migration.dart';

/// Where a Brain database lives. Part 3A only knows [internal]; later parts
/// may add other kinds, which is why the kind is an enum and not a flag.
enum BrainStorageKind { internal }

/// A resolved Brain database location. Pure value: creating one touches
/// nothing on disk.
class BrainStorageLocation {
  const BrainStorageLocation({
    required this.kind,
    required this.directoryPath,
    required this.databasePath,
  });

  final BrainStorageKind kind;

  /// Directory that holds the database file (and its WAL / backup siblings).
  final String directoryPath;

  /// Full path of the SQLite file.
  final String databasePath;

  @override
  bool operator ==(Object other) =>
      other is BrainStorageLocation &&
      other.kind == kind &&
      other.directoryPath == directoryPath &&
      other.databasePath == databasePath;

  @override
  int get hashCode => Object.hash(kind, directoryPath, databasePath);

  @override
  String toString() => 'BrainStorageLocation($kind, $databasePath)';
}

/// The storage location could not be resolved, created or written to.
class BrainStorageUnavailableException extends BrainStorageException {
  BrainStorageUnavailableException(String message, [this.cause])
      : super(cause == null ? message : '$message: $cause');
  final Object? cause;
}

/// Decides WHERE the database lives and whether that place is usable.
/// It never opens, moves, copies or deletes a database.
abstract class BrainLocationProvider {
  BrainStorageKind get kind;

  /// Computes the location. No side effects on disk.
  Future<BrainStorageLocation> resolve();

  /// Makes sure the location can be used (directory exists and is writable).
  /// Throws [BrainStorageUnavailableException] otherwise.
  Future<void> ensureAvailable(BrainStorageLocation location);
}

/// The app-private internal location used since Part 2A:
/// `<application support dir>/brain/idrici_brain.db`.
class InternalBrainLocationProvider implements BrainLocationProvider {
  /// [baseDirectory] defaults to `getApplicationSupportDirectory`; tests
  /// inject a temporary directory.
  InternalBrainLocationProvider({Future<Directory> Function()? baseDirectory})
      : _baseDirectory = baseDirectory ?? getApplicationSupportDirectory;

  /// Sub-directory of the base directory (unchanged from Part 2A).
  static const String directoryName = 'brain';

  /// Database file name (unchanged from Part 2A).
  static const String fileName = 'idrici_brain.db';

  final Future<Directory> Function() _baseDirectory;

  @override
  BrainStorageKind get kind => BrainStorageKind.internal;

  @override
  Future<BrainStorageLocation> resolve() async {
    final Directory base;
    try {
      base = await _baseDirectory();
    } catch (e) {
      throw BrainStorageUnavailableException(
          'Cannot resolve the internal storage directory', e);
    }
    final dir = '${base.path}${Platform.pathSeparator}$directoryName';
    return BrainStorageLocation(
      kind: kind,
      directoryPath: dir,
      databasePath: '$dir${Platform.pathSeparator}$fileName',
    );
  }

  @override
  Future<void> ensureAvailable(BrainStorageLocation location) async {
    try {
      final dir = Directory(location.directoryPath);
      await dir.create(recursive: true);
      // Write probe: a uniquely named file that is removed right away. It can
      // never collide with, or overwrite, the database or its siblings.
      final probe = File('${dir.path}${Platform.pathSeparator}'
          '.write_probe_${DateTime.now().microsecondsSinceEpoch}');
      try {
        await probe.writeAsString('ok', flush: true);
      } finally {
        if (await probe.exists()) await probe.delete();
      }
    } catch (e) {
      throw BrainStorageUnavailableException(
          'Storage directory is not usable (${location.directoryPath})', e);
    }
  }
}
