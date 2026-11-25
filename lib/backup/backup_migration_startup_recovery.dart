import 'backup_activation_journal_store.dart' show ActivationJournalStore;
import 'backup_migration_final_status.dart'
    show MigrationFinalStatusChecker, MigrationFinalStatusResult;
import 'backup_migration_completion.dart'
    show
        AutomaticMigrationRecovery,
        IncompleteMigration,
        IncompleteMigrationDetector,
        IncompleteMigrationRecommendation,
        MigrationRecoveryResult,
        SafeMigrationResumer,
        SafeResumeResult;

// MIGRATION STARTUP RECOVERY (wiring only).
//
// Run once at application startup, BEFORE the application uses the Live
// database. It connects EXISTING components; it adds no resume, activation,
// rollback, verification or journal logic.
//
//   1 detect    `IncompleteMigrationDetector.detect` (reads the existing
//               activation journals; Live is only fingerprinted).
//   2 act, per incomplete migration, by the detector's recommendation:
//     - rollback / resumeRollback (cannot safely resume):
//         `AutomaticMigrationRecovery.recover` -> existing crash recovery and
//         rollback engine (journal `rollbackStarted` first, retired original
//         verified before moving back), then its own independent check that
//         the journal reads `rolledBack` and Live equals the ORIGINAL
//         database. Only then `recovered`.
//     - rollForward / verifyAndRecordCompletion (safely resumable, the new
//       database is already in place): `SafeMigrationResumer.resume`.
//     - resumeActivation (journal `prepared`, nothing touched):
//         `SafeMigrationResumer.resume` -> `MigrationActivationExecutor`
//         (integrity gate, swap engine). This is the ONLY action that puts a
//         database into service, so it runs only when Live is certain.
//     - manualAttention (uncertain): nothing is executed.
//
// NEVER ACTIVATE AN UNCERTAIN DATABASE: rollbacks run first (they restore the
// known-good original), then forward steps, then activations. A new
// activation is skipped (`skippedLiveUncertain`) when any migration needs
// manual attention or any rollback / forward step failed or was refused,
// because the state of Live is then not certain. Skipped entries stay
// incomplete and are retried by the next startup.
//
// FINAL STATUS (B67, optional `finalStatus`): after the actions above, the
// unified read-only check (`MigrationFinalStatusChecker`) reports whether the
// latest migration is completed and safe, rolled back, or still needs resume
// / rollback / attention. It is READ-ONLY and runs after, never instead of,
// the recovery: a settled migration (completed or rolled back, nothing
// incomplete) triggers NO recovery operation, so nothing is repeated and a
// healthy Live database is only opened read-only.
//
// CONCURRENCY: the whole run holds the existing migration operation lock
// (`ActivationJournalStore.withMigrationOperationLock`); if a migration is
// running it returns `migrationInProgress` and touches nothing.
//
// NOTHING IS DELETED: on any failure journals, plans, snapshots, retired and
// staged databases and all recovery files are left as the engines wrote them.
// Never throws.

enum MigrationStartupAction {
  rolledBack,
  resumed,
  activated,
  refusedUncertain,
  failed,
  skippedLiveUncertain,
}

class MigrationStartupEntry {
  const MigrationStartupEntry._(this.transactionId, this.recommendation,
      this.action, {this.recovery, this.resume});

  final String transactionId;
  final IncompleteMigrationRecommendation recommendation;
  final MigrationStartupAction action;

  /// Sub-results of the existing components, when they ran.
  final MigrationRecoveryResult? recovery;
  final SafeResumeResult? resume;

  bool get succeeded =>
      action == MigrationStartupAction.rolledBack ||
      action == MigrationStartupAction.resumed ||
      action == MigrationStartupAction.activated;
}

enum MigrationStartupStatus {
  /// Nothing incomplete.
  clear,

  /// Every incomplete migration was resolved.
  recovered,

  /// At least one was refused, failed or skipped; files preserved.
  attentionRequired,

  /// Another migration holds the operation lock; nothing was touched.
  migrationInProgress,
}

class MigrationStartupReport {
  const MigrationStartupReport._(this.status, this.entries, {this.finalStatus});
  final MigrationStartupStatus status;
  final List<MigrationStartupEntry> entries;

  /// B67: unified final status of the latest migration (null when no checker
  /// was supplied).
  final MigrationFinalStatusResult? finalStatus;
  bool get deletedAnything => false;
}

class MigrationStartupRecovery {
  MigrationStartupRecovery({
    required this.journals,
    required this.detector,
    required this.resumer,
    required this.recovery,
    this.finalStatus,
  });

  /// Optional B67 unified final check (read-only).
  final MigrationFinalStatusChecker? finalStatus;

  final ActivationJournalStore journals;
  final IncompleteMigrationDetector detector;
  final SafeMigrationResumer resumer;
  final AutomaticMigrationRecovery recovery;

  Future<MigrationStartupReport> run() async {
    try {
      final r = await journals.withMigrationOperationLock<MigrationStartupReport>(
          () async {
        final base = await _recoverAll();
        final c = finalStatus;
        if (c == null) return base;
        final f = await c.check();
        return MigrationStartupReport._(base.status, base.entries,
            finalStatus: f);
      });
      return r ??
          const MigrationStartupReport._(
              MigrationStartupStatus.migrationInProgress, []);
    } catch (_) {
      return const MigrationStartupReport._(
          MigrationStartupStatus.attentionRequired, []);
    }
  }

  static int _priority(IncompleteMigration m) {
    switch (m.recommendation) {
      case IncompleteMigrationRecommendation.rollback:
      case IncompleteMigrationRecommendation.resumeRollback:
        return 0;
      case IncompleteMigrationRecommendation.rollForward:
      case IncompleteMigrationRecommendation.verifyAndRecordCompletion:
        return 1;
      case IncompleteMigrationRecommendation.resumeActivation:
        return 2;
      case IncompleteMigrationRecommendation.manualAttention:
      case IncompleteMigrationRecommendation.none:
        return 3;
    }
  }

  Future<MigrationStartupReport> _recoverAll() async {
    final found = (await detector.detect()).toList()
      ..sort((a, b) => _priority(a).compareTo(_priority(b)));
    if (found.isEmpty) {
      return const MigrationStartupReport._(MigrationStartupStatus.clear, []);
    }
    final out = <MigrationStartupEntry>[];
    var uncertain = found.any((m) =>
        m.recommendation == IncompleteMigrationRecommendation.manualAttention);
    for (final m in found) {
      final id = m.transactionId;
      final rec = m.recommendation;
      MigrationStartupEntry entry;
      switch (rec) {
        case IncompleteMigrationRecommendation.rollback:
        case IncompleteMigrationRecommendation.resumeRollback:
          final r = await recovery.recover(id);
          entry = MigrationStartupEntry._(id, rec,
              r.isRecovered
                  ? MigrationStartupAction.rolledBack
                  : MigrationStartupAction.failed,
              recovery: r);
        case IncompleteMigrationRecommendation.rollForward:
        case IncompleteMigrationRecommendation.verifyAndRecordCompletion:
          final r = await resumer.resume(id);
          entry = MigrationStartupEntry._(id, rec,
              r.isResumed
                  ? MigrationStartupAction.resumed
                  : MigrationStartupAction.failed,
              resume: r);
        case IncompleteMigrationRecommendation.resumeActivation:
          if (uncertain) {
            entry = MigrationStartupEntry._(
                id, rec, MigrationStartupAction.skippedLiveUncertain);
          } else {
            final r = await resumer.resume(id);
            entry = MigrationStartupEntry._(id, rec,
                r.isResumed
                    ? MigrationStartupAction.activated
                    : MigrationStartupAction.failed,
                resume: r);
          }
        case IncompleteMigrationRecommendation.manualAttention:
        case IncompleteMigrationRecommendation.none:
          entry = MigrationStartupEntry._(
              id, rec, MigrationStartupAction.refusedUncertain);
      }
      if (!entry.succeeded) uncertain = true;
      out.add(entry);
    }
    return MigrationStartupReport._(
        out.every((e) => e.succeeded)
            ? MigrationStartupStatus.recovered
            : MigrationStartupStatus.attentionRequired,
        List.unmodifiable(out));
  }
}
