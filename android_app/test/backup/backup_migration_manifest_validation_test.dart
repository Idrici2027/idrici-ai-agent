import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_migration_import.dart';
import 'package:idrici_ai/backup/backup_migration_manifest_validation.dart';
import 'package:idrici_ai/backup/backup_migration_package.dart';
import 'package:idrici_ai/brain/brain_database.dart';

// WRITTEN, NOT EXECUTED (no Dart/Flutter SDK available). The logic is
// exercised by tools/check_migration_manifest_validation.py (a transcription).
// Fixture: real backup -> real package -> real import directory.
Future<Directory> importedDir(Directory dir) async {
  final live = BrainDatabase.openFile('${dir.path}/live/idrici_brain.db');
  try {
    final made = await BackupEngine(
      database: live,
      destination: LocalDirectoryBackupDestination(Directory('${dir.path}/src')),
    ).createBackup();
    final p = await const MigrationPackagePreparer().prepare(File(made.location),
        workDirectory: Directory('${dir.path}/work'),
        outputDirectory: Directory('${dir.path}/pkg'));
    final r = await MigrationPackageImporter(
      importRoot: Directory('${dir.path}/imports'),
      liveDatabaseDirectory: Directory('${dir.path}/live'),
    ).importPackage(p.package!.file);
    return Directory(r.location!);
  } finally {
    live.close();
  }
}

Future<Map<String, List<int>>> snapshot(Directory d) async => {
      for (final f in d.listSync().whereType<File>())
        f.path: await f.readAsBytes(),
    };

void main() {
  const validator = MigrationManifestValidator();

  test('valid imported package passes and is not modified', () async {
    final root = await Directory.systemTemp.createTemp('migval');
    try {
      final dir = await importedDir(root);
      final before = await snapshot(dir);
      final r = await validator.validateDirectory(dir);
      expect(r.isValid, isTrue, reason: r.failureSummary);
      expect(r.status, MigrationValidationStatus.valid);
      expect(r.reasons, isEmpty);
      expect(r.activated, isFalse);
      expect(await snapshot(dir), before);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('missing directory and missing files are reported', () async {
    final root = await Directory.systemTemp.createTemp('migval');
    try {
      var r = await validator.validateDirectory(Directory('${root.path}/nope'));
      expect(r.codes, [MigrationValidationCode.directoryMissing]);
      final dir = await importedDir(root);
      await File('${dir.path}/manifest.json').delete();
      await File('${dir.path}/brain.sqlite').delete();
      r = await validator.validateDirectory(dir);
      expect(r.status, MigrationValidationStatus.invalid);
      expect(
          r.issues
              .where((i) => i.code == MigrationValidationCode.requiredFileMissing)
              .map((i) => i.field),
          containsAll(['manifest.json', 'brain.sqlite']));
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('invalid or missing metadata is rejected with every reason', () async {
    final root = await Directory.systemTemp.createTemp('migval');
    try {
      final dir = await importedDir(root);
      final f = File('${dir.path}/migration.json');
      final meta = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      meta.remove('brainId');
      meta['schemaVersion'] = 'two';
      meta['packageFormat'] = 'other';
      await f.writeAsString(jsonEncode(meta));
      final r = await validator.validateDirectory(dir);
      expect(r.isValid, isFalse);
      expect(
          r.issues.map((i) => i.field),
          containsAll(['brainId', 'schemaVersion', 'packageFormat']));
      await f.writeAsString('not json');
      final r2 = await validator.validateDirectory(dir);
      expect(r2.codes, contains(MigrationValidationCode.metadataUnreadable));
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('tampered or incompatible manifest is rejected', () async {
    final root = await Directory.systemTemp.createTemp('migval');
    try {
      final dir = await importedDir(root);
      final f = File('${dir.path}/manifest.json');
      final man = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      man['formatVersion'] = 999;
      await f.writeAsString(jsonEncode(man));
      final r = await validator.validateDirectory(dir);
      expect(r.codes, contains(MigrationValidationCode.manifestIncompatible));
      expect(r.codes, contains(MigrationValidationCode.entryDigestMismatch));
    } finally {
      await root.delete(recursive: true);
    }
  });
}
