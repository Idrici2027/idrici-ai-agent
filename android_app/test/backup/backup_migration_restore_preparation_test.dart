import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_migration_import.dart';
import 'package:idrici_ai/backup/backup_migration_package.dart';
import 'package:idrici_ai/backup/backup_migration_restore_preparation.dart';
import 'package:idrici_ai/backup/backup_staged_verifier.dart';
import 'package:idrici_ai/backup/backup_staging.dart';
import 'package:idrici_ai/brain/brain_database.dart';

// WRITTEN, NOT EXECUTED (no Dart/Flutter SDK available). The preparation
// logic is exercised against real files and real SQLite by
// tools/check_migration_restore_preparation.py (a transcription).
// Fixture: real backup -> real migration package -> real import (as in
// backup_migration_import_test.dart).
Future<ImportedMigrationPackage> importedPackage(Directory dir) async {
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
    return r.imported!;
  } finally {
    live.close();
  }
}

MigrationRestorePreparer preparer(Directory root,
        {void Function(MigrationRestorePreparationStage)? onStage,
        Future<int?> Function(Directory)? availableBytes}) =>
    MigrationRestorePreparer(
      stagingRoot: Directory('${root.path}/brain_restore_staging'),
      liveDatabaseDirectory: Directory('${root.path}/live'),
      onStage: onStage,
      availableBytes: availableBytes,
    );

List<String> stagedDirs(Directory root) {
  final d = Directory('${root.path}/brain_restore_staging');
  if (!d.existsSync()) return [];
  return d
      .listSync()
      .map((e) => e.path.split('/').last)
      .where((n) => n.startsWith(kStagedPrefix))
      .toList();
}

List<String> workDirs(Directory root) {
  final d = Directory('${root.path}/brain_restore_staging/.tmp');
  if (!d.existsSync()) return [];
  return d.listSync().map((e) => e.path).toList();
}

/// A hand-made import record around [bytes] (for databases that the real
/// pipeline would refuse earlier).
Future<ImportedMigrationPackage> fakeImport(Directory root, List<int> bytes,
    {int schemaVersion = 2}) async {
  final dir = Directory('${root.path}/imports/imported-fake')
    ..createSync(recursive: true);
  File('${dir.path}/brain.sqlite').writeAsBytesSync(bytes);
  final sha = sha256.convert(bytes).toString();
  final imp = ImportedMigrationPackage(
    importId: 'fake',
    directory: dir.path,
    metadataPath: '${dir.path}/migration.json',
    manifestPath: '${dir.path}/manifest.json',
    checksumsPath: '${dir.path}/checksums.sha256',
    databasePath: '${dir.path}/brain.sqlite',
    backupId: 'b',
    brainId: 'brain',
    schemaVersion: schemaVersion,
    backupFormatVersion: 1,
    databaseSha256: sha,
    databaseSizeBytes: bytes.length,
    importedAt: '2026-01-01T00:00:00.000Z',
  );
  File('${dir.path}/import-session.json')
      .writeAsStringSync(jsonEncode(imp.toJson()));
  return imp;
}

void main() {
  test('prepares an isolated verified staged copy; live and import untouched',
      () async {
    final root = await Directory.systemTemp.createTemp('migprep');
    try {
      final imp = await importedPackage(root);
      final liveFile = File('${root.path}/live/idrici_brain.db');
      final liveBefore = await liveFile.readAsBytes();
      final dbBefore = await File(imp.databasePath).readAsBytes();
      final r = await preparer(root).prepare(imp);
      expect(r.isPrepared, isTrue, reason: r.message);
      expect(r.activated, isFalse);
      expect(r.staged!.activated, isFalse);
      expect(
          r.stagedDatabasePath!
              .startsWith('${root.path}/brain_restore_staging/staged-'),
          isTrue);
      expect(r.stagedDatabasePath!.endsWith(kStagedDatabaseFileName), isTrue);
      expect(await File(r.stagedDatabasePath!).readAsBytes(), dbBefore);
      expect(r.verification!.databaseSha256, imp.databaseSha256);
      expect(await liveFile.readAsBytes(), liveBefore);
      expect(await File(imp.databasePath).readAsBytes(), dbBefore);
      expect(workDirs(root), isEmpty);
      // The existing staging engine sees the session and can discard it.
      final engine = BackupStagingEngine(
          stagingRoot: Directory('${root.path}/brain_restore_staging'),
          liveDatabaseDirectory: Directory('${root.path}/live'));
      expect((await engine.listStagedSessions()).single.sessionId,
          r.staged!.sessionId);
      // A second preparation never overwrites the first.
      final again = await preparer(root).prepare(imp);
      expect(again.isPrepared, isTrue);
      expect(again.stagedDirectory, isNot(r.stagedDirectory));
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('refuses a failed import result and an unsafe staging root', () async {
    final root = await Directory.systemTemp.createTemp('migprep');
    try {
      final failed = await preparer(root).prepareFromImport(
          const MigrationImportResult.failed(
              code: MigrationImportCode.verificationFailed,
              message: 'x',
              failedStage: MigrationImportStage.verifying));
      expect(failed.code, MigrationRestorePreparationCode.packageNotImported);
      final imp = await importedPackage(root);
      final unsafe = await MigrationRestorePreparer(
        stagingRoot: Directory('${root.path}/live/staging'),
        liveDatabaseDirectory: Directory('${root.path}/live'),
      ).prepare(imp);
      expect(unsafe.code, MigrationRestorePreparationCode.unsafeStagingLocation);
      expect(Directory('${root.path}/live/staging').existsSync(), isFalse);
      expect(stagedDirs(root), isEmpty);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('refuses an imported database altered after the import', () async {
    final root = await Directory.systemTemp.createTemp('migprep');
    try {
      final imp = await importedPackage(root);
      final f = File(imp.databasePath);
      final bytes = await f.readAsBytes();
      await f.writeAsBytes([...bytes, 0]);
      final r = await preparer(root).prepare(imp);
      expect(r.code, MigrationRestorePreparationCode.importedDatabaseModified);
      expect(stagedDirs(root), isEmpty);
      expect(workDirs(root), isEmpty);
      await f.delete();
      final missing = await preparer(root).prepare(imp);
      expect(missing.code,
          MigrationRestorePreparationCode.importedDatabaseMissing);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('a database that cannot be opened safely leaves no staged session',
      () async {
    final root = await Directory.systemTemp.createTemp('migprep');
    try {
      final imp = await fakeImport(root, utf8.encode('not sqlite ' * 400));
      final r = await preparer(root).prepare(imp);
      expect(r.isPrepared, isFalse);
      expect(r.code, MigrationRestorePreparationCode.verificationFailed);
      expect(r.verificationCode, StagedVerificationCode.databaseInvalid);
      expect(r.failedStage, MigrationRestorePreparationStage.verifying);
      expect(r.stagedSessionDiscarded, isTrue);
      expect(r.stagedDatabasePath, isNull);
      expect(stagedDirs(root), isEmpty);
      expect(File(imp.databasePath).existsSync(), isTrue);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('unsupported schema version is refused, never migrated', () async {
    final root = await Directory.systemTemp.createTemp('migprep');
    try {
      final imp =
          await fakeImport(root, utf8.encode('x' * 100), schemaVersion: 99);
      final r = await preparer(root).prepare(imp);
      expect(r.code, MigrationRestorePreparationCode.unsupportedSchemaVersion);
      expect(stagedDirs(root), isEmpty);
    } finally {
      await root.delete(recursive: true);
    }
  });

  test('insufficient storage and cancellation leave nothing behind', () async {
    final root = await Directory.systemTemp.createTemp('migprep');
    try {
      final imp = await importedPackage(root);
      final low = await preparer(root, availableBytes: (_) async => 1)
          .prepare(imp);
      expect(low.code, MigrationRestorePreparationCode.insufficientStorage);
      final token = BackupCancellationToken();
      final cancelled = await preparer(root, onStage: (s) {
        if (s == MigrationRestorePreparationStage.copying) token.cancel();
      }).prepare(imp, cancellation: token);
      expect(cancelled.code, MigrationRestorePreparationCode.interrupted);
      final late = BackupCancellationToken();
      final afterPublish = await preparer(root, onStage: (s) {
        if (s == MigrationRestorePreparationStage.verifying) late.cancel();
      }).prepare(imp, cancellation: late);
      expect(afterPublish.code, MigrationRestorePreparationCode.interrupted);
      expect(afterPublish.stagedSessionDiscarded, isTrue);
      expect(stagedDirs(root), isEmpty);
      expect(workDirs(root), isEmpty);
    } finally {
      await root.delete(recursive: true);
    }
  });
}
