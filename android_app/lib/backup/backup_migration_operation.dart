import 'backup_activation_journal_store.dart' show ActivationJournalStore;
import 'backup_migration_import.dart'
    show MigrationImportResult, MigrationPackageImporter;
import 'backup_migration_restore_preparation.dart'
    show MigrationRestorePreparationResult, MigrationRestorePreparer;
import 'backup_migration_restore_workflow.dart'
    show MigrationRestoreWorkflow, MigrationRestoreWorkflowResult;
import 'dart:io' show File;

// COMPLETE MIGRATION OPERATION (wiring only).
//
// Runs ONE whole migration, in order, under the EXISTING journal store's
// concurrency protection (`ActivationJournalStore.withMigrationOperationLock`,
// which reuses the journal's process-wide queue map and its bounded exclusive
// OS file lock):
//   1 import       `MigrationPackageImporter.importPackage` (its optional
//                  `allowPackage` hook is the B65 replay protection: wire it
//                  to `MigrationReplayGuard.checkDatabaseSha256`; a package
//                  already activated is refused before extraction)
//   2 preparation  `MigrationRestorePreparer.prepareFromImport` (B42)
//   3 workflow     `MigrationRestoreWorkflow.run` (B63/B64: version check
//                  before the upgrade, upgrade, transaction, journal, plan,
//                  activation, verification, completion)
// The first failing step stops the run. A second migration started while one
// is running (same process or another) is NOT queued: it is refused as
// `concurrentMigration` before anything is imported or touched. The lock is
// held for the whole operation and always released. Activation, rollback and
// crash recovery are the existing ones, unchanged; nothing is deleted.

enum MigrationOperationStatus {
  /// The workflow ran; see [MigrationOperationResult.workflow].
  ran,

  /// Another migration is running: nothing was imported or touched.
  concurrentMigration,

  /// Import failed or was refused (including replay protection).
  importFailed,

  /// Preparation (staging) failed.
  preparationFailed,
}

class MigrationOperationResult {
  const MigrationOperationResult._(this.status,
      {this.import, this.preparation, this.workflow});

  final MigrationOperationStatus status;
  final MigrationImportResult? import;
  final MigrationRestorePreparationResult? preparation;
  final MigrationRestoreWorkflowResult? workflow;

  bool get isCompleted => workflow?.isCompleted ?? false;
  bool get deletedAnything => false;
}

class MigrationOperation {
  MigrationOperation({
    required this.journals,
    required this.importer,
    required this.preparer,
    required this.workflow,
  });

  final ActivationJournalStore journals;
  final MigrationPackageImporter importer;
  final MigrationRestorePreparer preparer;
  final MigrationRestoreWorkflow workflow;

  Future<MigrationOperationResult> run(File package) async {
    final r = await journals.withMigrationOperationLock<MigrationOperationResult>(
        () async {
      final imported = await importer.importPackage(package);
      final original = imported.imported;
      if (original == null) {
        return MigrationOperationResult._(
            MigrationOperationStatus.importFailed,
            import: imported);
      }
      final prepared = await preparer.prepareFromImport(imported);
      if (!prepared.isPrepared) {
        return MigrationOperationResult._(
            MigrationOperationStatus.preparationFailed,
            import: imported,
            preparation: prepared);
      }
      final w = await workflow.run(preparation: prepared, imported: original);
      return MigrationOperationResult._(MigrationOperationStatus.ran,
          import: imported, preparation: prepared, workflow: w);
    });
    return r ??
        const MigrationOperationResult._(
            MigrationOperationStatus.concurrentMigration);
  }
}
