import 'backup_activation_journal.dart' show ActivationJournalState;
import 'backup_migration_activation_verification.dart'
    show
        ActivationVerificationResult,
        ActivationVerificationStatus,
        MigrationActivationVerifier;
import 'backup_migration_completion.dart'
    show
        IncompleteMigration,
        IncompleteMigrationDetector,
        IncompleteMigrationRecommendation,
        MigrationCompletionRecord,
        MigrationJournalValidation,
        MigrationJournalValidator,
        MigrationStatusCode,
        MigrationStatusReader,
        readMigrationCompletionRecord;
import 'backup_restore_transaction.dart' show RestoreTransactionStore;

// UNIFIED FINAL MIGRATION STATUS CHECK (B67, READ-ONLY).
//
// One call that gathers, from EXISTING components only, everything needed to
// say whether a migration is finished and safe:
//   journal      `MigrationJournalValidator` (journal model, history chain,
//                completion record agreement)  +  `MigrationStatusReader`.
//   recovery     `IncompleteMigrationDetector` (same rules as the crash
//                recovery): the recommended next step.
//   database     `MigrationActivationVerifier.verifyInUse`: Live opens
//                read-only, integrity_check, migrated schema / structure /
//                row counts / foreign keys. Run only for an activated and
//                completed migration (no byte comparison with the staged file:
//                the application may legitimately have written to Live since).
//
// FINAL VERDICT ([MigrationFinalVerdict])
//   completedSafe   journal `activated` with a valid completion record, the
//                   journal is consistent and the Live database passed.
//   rolledBackSafe  the migration was rolled back (journal `rolledBack`): the
//                   previous Live database is in service; not completed.
//   needsResume     safely resumable forward (prepared, activationStarted with
//                   Live == staged, activated without completion record).
//   needsRollback   interrupted and cannot resume: rollback required.
//   uncertain       anything not decidable or contradictory (journal or Live
//                   unreadable / inconsistent, rollback failed, no recovery
//                   context). NEVER reported as safe; manual attention.
//   noMigration     no migration recorded.
//
// This only REPORTS. It never resumes, rolls back, activates, repairs, writes
// or deletes; a healthy Live database is never touched (only opened
// read-only). Recovery stays with the existing resumer / recovery components.

enum MigrationFinalVerdict {
  completedSafe,
  rolledBackSafe,
  needsResume,
  needsRollback,
  uncertain,
  noMigration,
}

enum MigrationFinalReason {
  none,
  noMigrationFound,
  journalInconsistent,
  completionRecordMissing,
  databaseCheckFailed,
  databaseNotChecked,
  recoveryRequired,
  resumePending,
  uncertainState,
}

class MigrationFinalStatusResult {
  const MigrationFinalStatusResult._(this.verdict,
      {this.transactionId,
      this.reasons = const [],
      this.journalState,
      this.recommendation,
      this.journalValidation,
      this.databaseVerification,
      this.completion,
      this.journalConsistent = false,
      this.databaseIntegrityOk = false,
      this.dataVerified = false});

  final MigrationFinalVerdict verdict;
  final String? transactionId;
  final List<MigrationFinalReason> reasons;
  final ActivationJournalState? journalState;
  final IncompleteMigrationRecommendation? recommendation;

  /// Sub-results of the existing components (null = not run).
  final MigrationJournalValidation? journalValidation;
  final ActivationVerificationResult? databaseVerification;
  final MigrationCompletionRecord? completion;

  /// Collected facts. The database flags are false when the database was not
  /// checked (only checked for a completed migration).
  final bool journalConsistent;
  final bool databaseIntegrityOk;
  final bool dataVerified;

  bool get isCompletedAndSafe => verdict == MigrationFinalVerdict.completedSafe;
  bool get needsResume => verdict == MigrationFinalVerdict.needsResume;
  bool get needsRollback => verdict == MigrationFinalVerdict.needsRollback;

  /// Completed, or rolled back with the previous Live database in service:
  /// nothing to do.
  bool get isSettled =>
      verdict == MigrationFinalVerdict.completedSafe ||
      verdict == MigrationFinalVerdict.rolledBackSafe ||
      verdict == MigrationFinalVerdict.noMigration;

  /// The check never modifies or deletes anything.
  bool get modifiedAnything => false;
}

class MigrationFinalStatusChecker {
  MigrationFinalStatusChecker({
    required this.transactions,
    required this.journalValidator,
    required this.detector,
    required this.verifier,
    required this.status,
  });

  final RestoreTransactionStore transactions;
  final MigrationJournalValidator journalValidator;
  final IncompleteMigrationDetector detector;
  final MigrationActivationVerifier verifier;
  final MigrationStatusReader status;

  /// Final status of [transactionId], or of the latest migration when null.
  /// Never throws.
  Future<MigrationFinalStatusResult> check({String? transactionId}) async {
    MigrationFinalStatusResult unsure(String? id,
            [List<MigrationFinalReason> why = const [
              MigrationFinalReason.uncertainState
            ]]) =>
        MigrationFinalStatusResult._(MigrationFinalVerdict.uncertain,
            transactionId: id, reasons: why);
    String? id = transactionId;
    try {
      if (id == null) {
        final latest = await status.latest();
        id = latest.transactionId;
        if (id == null) {
          return latest.code == MigrationStatusCode.noMigrationFound
              ? const MigrationFinalStatusResult._(
                  MigrationFinalVerdict.noMigration,
                  reasons: [MigrationFinalReason.noMigrationFound])
              : unsure(null);
        }
      }

      final validation = await journalValidator.validate(id);
      final inc = await detector.inspect(id);
      final consistent = validation.isConsistent;

      MigrationFinalStatusResult make(MigrationFinalVerdict v,
              List<MigrationFinalReason> why,
              {MigrationCompletionRecord? completion,
              ActivationVerificationResult? db}) =>
          MigrationFinalStatusResult._(v,
              transactionId: id,
              reasons: why,
              journalState: validation.journalState ?? inc.lastStage,
              recommendation: inc.recommendation,
              journalValidation: validation,
              databaseVerification: db,
              completion: completion,
              journalConsistent: consistent,
              databaseIntegrityOk: db?.liveIntegrityOk ?? false,
              dataVerified: db?.migrationDataVerified ?? false);

      final extra = [
        if (!consistent) MigrationFinalReason.journalInconsistent,
      ];
      switch (inc.recommendation) {
        case IncompleteMigrationRecommendation.rollback:
        case IncompleteMigrationRecommendation.resumeRollback:
          return make(MigrationFinalVerdict.needsRollback,
              [MigrationFinalReason.recoveryRequired, ...extra]);
        case IncompleteMigrationRecommendation.resumeActivation:
        case IncompleteMigrationRecommendation.rollForward:
        case IncompleteMigrationRecommendation.verifyAndRecordCompletion:
          return make(MigrationFinalVerdict.needsResume,
              [MigrationFinalReason.resumePending, ...extra]);
        case IncompleteMigrationRecommendation.manualAttention:
          return make(MigrationFinalVerdict.uncertain,
              [MigrationFinalReason.uncertainState, ...extra]);
        case IncompleteMigrationRecommendation.none:
          break;
      }

      // Not incomplete: rolled back, or activated with a completion record.
      if (inc.lastStage == ActivationJournalState.rolledBack) {
        return consistent
            ? make(MigrationFinalVerdict.rolledBackSafe, const [])
            : make(MigrationFinalVerdict.uncertain, extra);
      }
      if (inc.lastStage != ActivationJournalState.activated) {
        return make(MigrationFinalVerdict.uncertain,
            [MigrationFinalReason.uncertainState, ...extra]);
      }

      final done = await readMigrationCompletionRecord(transactions, id);
      if (done == null) {
        return make(MigrationFinalVerdict.uncertain,
            [MigrationFinalReason.completionRecordMissing, ...extra]);
      }
      final db = await verifier.verifyInUse(id);
      final why = <MigrationFinalReason>[
        ...extra,
        if (db.status == ActivationVerificationStatus.failed)
          MigrationFinalReason.databaseCheckFailed
        else if (db.status == ActivationVerificationStatus.unverifiable)
          MigrationFinalReason.databaseNotChecked,
      ];
      // A failed database check after completion is NOT a rollback case (the
      // application may have used Live since): reported, never acted on.
      return make(
          why.isEmpty
              ? MigrationFinalVerdict.completedSafe
              : MigrationFinalVerdict.uncertain,
          why,
          completion: done,
          db: db);
    } catch (_) {
      return unsure(id);
    }
  }
}
