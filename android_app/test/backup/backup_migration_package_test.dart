import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_format.dart';
import 'package:idrici_ai/backup/backup_migration_package.dart';
import 'package:idrici_ai/backup/backup_zip.dart';
import 'package:idrici_ai/brain/brain_database.dart';

// WRITTEN, NOT EXECUTED (no Dart/Flutter SDK available). The package logic is
// exercised by tools/check_migration_package.py (a transcription).
// Fixture: a real backup produced by BackupEngine, as in
// backup_validator_test.dart.
Future<File> makeBackup(Directory dir) async {
  final live = BrainDatabase.openFile('${dir.path}/live/idrici_brain.db');
  try {
    final made = await BackupEngine(
      database: live,
      destination: LocalDirectoryBackupDestination(Directory('${dir.path}/src')),
    ).createBackup();
    return File(made.location);
  } finally {
    live.close();
  }
}

void main() {
  const preparer = MigrationPackagePreparer();

  test('prepares a verified, path-free package with identical entries', () async {
    final root = await Directory.systemTemp.createTemp('migpkg');
    try {
      final backup = await makeBackup(root);
      final before = await backup.readAsBytes();
      final r = await preparer.prepare(backup,
          workDirectory: Directory('${root.path}/work'),
          outputDirectory: Directory('${root.path}/out'));
      expect(r.isSuccess, isTrue, reason: r.message);
      expect(await backup.readAsBytes(), before); // source untouched

      final src = await StoredZipReader.open(backup);
      final pkg = await StoredZipReader.open(r.package!.file);
      for (final n in [kManifestEntry, kChecksumsEntry, kDatabaseEntry]) {
        final a = await src.digest(src.entries.firstWhere((e) => e.name == n));
        final b = await pkg.digest(pkg.entries.firstWhere((e) => e.name == n));
        expect(b.sha256, a.sha256);
      }
      final meta = utf8.decode(await pkg.readBytes(
          pkg.entries.firstWhere((e) => e.name == kMigrationMetadataEntry)));
      expect(meta.contains(root.path), isFalse);
      expect(await preparer.verifyPackage(r.package!.file), isNull);
      expect(Directory('${root.path}/work').listSync(), isEmpty);
      expect(Directory('${root.path}/out').listSync().length, 1);

      final again = await preparer.prepare(backup,
          workDirectory: Directory('${root.path}/work'),
          outputDirectory: Directory('${root.path}/out'));
      expect(again.code, MigrationPackageCode.outputExists);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('invalid source is rejected and nothing is written', () async {
    final root = await Directory.systemTemp.createTemp('migpkg');
    try {
      final bad = File('${root.path}/bad.idrici')..writeAsBytesSync([1, 2, 3]);
      final r = await preparer.prepare(bad,
          workDirectory: Directory('${root.path}/work'),
          outputDirectory: Directory('${root.path}/out'));
      expect(r.code, MigrationPackageCode.sourceInvalid);
      expect(Directory('${root.path}/out').existsSync(), isFalse);
    } finally {
      await root.delete(recursive: true);
    }
  });
}
