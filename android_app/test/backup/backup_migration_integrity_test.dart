import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_migration_import.dart';
import 'package:idrici_ai/backup/backup_migration_integrity.dart';
import 'package:idrici_ai/backup/backup_migration_package.dart';
import 'package:idrici_ai/brain/brain_database.dart';

// WRITTEN, NOT EXECUTED (no Dart/Flutter SDK available). The logic is
// exercised by tools/check_migration_integrity.py (a transcription).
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
  const verifier = MigrationIntegrityVerifier();

  test('intact package is verified and left unchanged', () async {
    final root = await Directory.systemTemp.createTemp('miginteg');
    try {
      final dir = await importedDir(root);
      final before = await snapshot(dir);
      final r = await verifier.verifyDirectory(dir);
      expect(r.isVerified, isTrue, reason: r.failureSummary);
      expect(r.status, MigrationIntegrityStatus.verified);
      expect(r.files.map((f) => f.name),
          ['manifest.json', 'checksums.sha256', 'brain.sqlite']);
      expect(r.files.every((f) => f.ok), isTrue);
      expect(r.activated, isFalse);
      expect(await snapshot(dir), before);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('corrupted database (same size) fails SHA-256', () async {
    final root = await Directory.systemTemp.createTemp('miginteg');
    try {
      final dir = await importedDir(root);
      final f = File('${dir.path}/brain.sqlite');
      final b = await f.readAsBytes();
      b[b.length - 1] ^= 0xff;
      await f.writeAsBytes(b);
      final r = await verifier.verifyDirectory(dir);
      expect(r.status, MigrationIntegrityStatus.failed);
      expect(r.codes, [MigrationIntegrityCode.checksumMismatch]);
      expect(r.files.last.sizeOk, isTrue);
      expect(r.files.last.sha256Ok, isFalse);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('truncated database fails size and SHA-256', () async {
    final root = await Directory.systemTemp.createTemp('miginteg');
    try {
      final dir = await importedDir(root);
      final f = File('${dir.path}/brain.sqlite');
      final b = await f.readAsBytes();
      await f.writeAsBytes(b.sublist(0, b.length - 1));
      final r = await verifier.verifyDirectory(dir);
      expect(r.codes, containsAll([MigrationIntegrityCode.sizeMismatch, MigrationIntegrityCode.checksumMismatch]));
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('inconsistent checksums.sha256 is rejected', () async {
    final root = await Directory.systemTemp.createTemp('miginteg');
    try {
      final dir = await importedDir(root);
      final f = File('${dir.path}/checksums.sha256');
      await f.writeAsString(
          '${'0' * 64}  manifest.json\n${'0' * 64}  brain.sqlite\n');
      final r = await verifier.verifyDirectory(dir);
      expect(r.isVerified, isFalse);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('structurally invalid package is rejected via B40 validation', () async {
    final root = await Directory.systemTemp.createTemp('miginteg');
    try {
      final dir = await importedDir(root);
      await File('${dir.path}/manifest.json').delete();
      final r = await verifier.verifyDirectory(dir);
      expect(r.codes, contains(MigrationIntegrityCode.structureInvalid));
      expect(r.files, isEmpty);
    } finally {
      await root.delete(recursive: true);
    }
  });
}
