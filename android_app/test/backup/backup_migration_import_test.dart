import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_migration_import.dart';
import 'package:idrici_ai/backup/backup_migration_package.dart';
import 'package:idrici_ai/backup/backup_zip.dart';
import 'package:idrici_ai/brain/brain_database.dart';

// WRITTEN, NOT EXECUTED (no Dart/Flutter SDK available). The import logic is
// exercised by tools/check_migration_import.py (a transcription).
// Fixture: a real backup -> real migration package (as in
// backup_migration_package_test.dart).
Future<File> makePackage(Directory dir) async {
  final live = BrainDatabase.openFile('${dir.path}/live/idrici_brain.db');
  try {
    final made = await BackupEngine(
      database: live,
      destination: LocalDirectoryBackupDestination(Directory('${dir.path}/src')),
    ).createBackup();
    final r = await const MigrationPackagePreparer().prepare(File(made.location),
        workDirectory: Directory('${dir.path}/work'),
        outputDirectory: Directory('${dir.path}/pkg'));
    return r.package!.file;
  } finally {
    live.close();
  }
}

MigrationPackageImporter importer(Directory root,
        {void Function(MigrationImportStage)? onStage}) =>
    MigrationPackageImporter(
      importRoot: Directory('${root.path}/imports'),
      liveDatabaseDirectory: Directory('${root.path}/live'),
      onStage: onStage,
    );

void main() {
  test('imports into an isolated directory, original preserved, not activated',
      () async {
    final root = await Directory.systemTemp.createTemp('migimp');
    try {
      final pkg = await makePackage(root);
      final before = await pkg.readAsBytes();
      final liveBefore = await File('${root.path}/live/idrici_brain.db').readAsBytes();
      final r = await importer(root).importPackage(pkg);
      expect(r.isImported, isTrue, reason: r.message);
      expect(r.status, MigrationImportStatus.imported);
      expect(r.activated, isFalse);
      expect(r.imported!.activated, isFalse);
      expect(Directory(r.location!).existsSync(), isTrue);
      expect(r.location!.startsWith('${root.path}/imports/imported-'), isTrue);
      expect(await pkg.readAsBytes(), before);
      expect(await File('${root.path}/live/idrici_brain.db').readAsBytes(),
          liveBefore);
      final reader = await StoredZipReader.open(pkg);
      final db = reader.entries.firstWhere((e) => e.name == 'brain.sqlite');
      expect((await reader.digest(db)).sha256, r.imported!.databaseSha256);
      expect(File(r.imported!.databasePath).lengthSync(), db.size);
      expect(Directory('${root.path}/imports/.tmp').listSync(), isEmpty);
      // A second import never overwrites the first.
      final again = await importer(root).importPackage(pkg);
      expect(again.isImported, isTrue);
      expect(again.location, isNot(r.location));
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('rejects a corrupted archive and leaves nothing behind', () async {
    final root = await Directory.systemTemp.createTemp('migimp');
    try {
      final pkg = await makePackage(root);
      final bytes = await pkg.readAsBytes();
      final flipped = File('${root.path}/flipped.idrici-migration')
        ..writeAsBytesSync([...bytes]..[bytes.length ~/ 2] ^= 1);
      final truncated = File('${root.path}/cut.idrici-migration')
        ..writeAsBytesSync(bytes.sublist(0, bytes.length - 40));
      final junk = File('${root.path}/junk.idrici-migration')
        ..writeAsBytesSync(List.filled(64, 7));
      for (final f in [flipped, truncated, junk]) {
        final r = await importer(root).importPackage(f);
        expect(r.isImported, isFalse);
        expect(r.status, MigrationImportStatus.failed);
      }
      final imports = Directory('${root.path}/imports');
      final left = imports.existsSync()
          ? imports.listSync().where((e) => e.path.contains('imported-'))
          : const <FileSystemEntity>[];
      expect(left, isEmpty);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('rejects unsafe entry paths and unexpected entries', () async {
    final root = await Directory.systemTemp.createTemp('migimp');
    try {
      final evil = File('${root.path}/evil.idrici-migration');
      await writeStoredZip(evil, [
        ZipSource.bytes('migration.json', Uint8List.fromList([123, 125])),
      ]);
      final r1 = await importer(root).importPackage(evil);
      expect(r1.isImported, isFalse);
      expect(r1.code, MigrationImportCode.verificationFailed);
      // writeStoredZip itself refuses traversal names.
      expect(
          () => writeStoredZip(File('${root.path}/x.zip'),
              [ZipSource.bytes('../x', Uint8List(1))]),
          throwsA(anything));
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('refuses an import root that overlaps the live directory', () async {
    final root = await Directory.systemTemp.createTemp('migimp');
    try {
      final pkg = await makePackage(root);
      final bad = MigrationPackageImporter(
        importRoot: Directory('${root.path}/live/imports'),
        liveDatabaseDirectory: Directory('${root.path}/live'),
      );
      final r = await bad.importPackage(pkg);
      expect(r.code, MigrationImportCode.unsafeImportLocation);
      expect(Directory('${root.path}/live/imports').existsSync(), isFalse);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('missing package, cancellation and injected faults clean up', () async {
    final root = await Directory.systemTemp.createTemp('migimp');
    try {
      final pkg = await makePackage(root);
      final missing = await importer(root)
          .importPackage(File('${root.path}/nope.idrici-migration'));
      expect(missing.code, MigrationImportCode.packageUnavailable);

      final token = BackupCancellationToken()..cancel();
      final cancelled =
          await importer(root).importPackage(pkg, cancellation: token);
      expect(cancelled.code, MigrationImportCode.interrupted);

      final fault = await importer(root, onStage: (s) {
        if (s == MigrationImportStage.publishing) {
          throw const FileSystemException('boom');
        }
      }).importPackage(pkg);
      expect(fault.isImported, isFalse);
      final tmp = Directory('${root.path}/imports/.tmp');
      expect(tmp.existsSync() ? tmp.listSync() : const [], isEmpty);
    } finally {
      await root.delete(recursive: true);
    }
  });
}
