import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:sqlite3/sqlite3.dart';

import 'backup_activation_integrity.dart'
    show
        ActivationIntegrityReason,
        ActivationIntegrityStatus,
        ActivationIntegrityVerifier,
        DatabaseFileState;
import 'backup_activation_journal.dart'
    show ActivationJournal, ActivationJournalState;
import 'backup_activation_journal_store.dart' show ActivationJournalStore;
import 'backup_crash_recovery.dart' show CrashRecoveryContextProvider;
import 'backup_sql.dart';
import 'backup_staged_verifier.dart'
    show StagedVerifySql, expectedSchemaObjects, normalizeSchemaSql;
import 'backup_swap_engine.dart' show PreparedSwapPlan;
import 'backup_validator.dart'
    show isSupportedSchemaVersion, kRequiredTablesBySchemaVersion;

// Post-migration ACTIVATION VERIFICATION.
//
// SCOPE: READ-ONLY. After [MigrationActivationExecutor] (B44) reported
// `activated`, answer one question with ONE explicit result: "is the Live
// database that is now in place the migrated database, and does the journal
// say so?". Nothing is activated, repaired, moved, renamed, copied, rolled
// back or deleted here. No journal transition is written. The activation
// engine (workflow, executor, swap, rollback, crash recovery) is not
// modified and not called; this file only reads.
//
// WHAT IS VERIFIED (all checks run; every failure is collected)
//   1 live opens     the Live path is a regular file (links not followed),
//                    has the SQLite header of a single-file database, and
//                    opens as an independent READ-ONLY handle.
//   2 integrity      PRAGMA integrity_check is exactly one row "ok".
//     + data         user_version == the migrated (staged) schema version;
//                    every required table and migration index exists with
//                    the migration's stored definition; every table can be
//                    counted; PRAGMA foreign_key_check reports nothing; and
//                    the Live file is byte-identical to the migrated
//                    database (size + SHA-256 recorded in the plan).
//   3 journal        the EXISTING activation journal reads strictly, its
//                    state is `activated`, its history is exactly
//                    created -> activationStarted -> activated (no failure
//                    or rollback entry), and it agrees with the plan
//                    (transaction, staging session, staged and snapshot
//                    digests).
//   4 files          the EXISTING [ActivationIntegrityVerifier] (B35)
//                    confirms Live == staged, Retired == original database,
//                    Pending absent. The retired original and the safety
//                    snapshot are the rollback / recovery files; they are
//                    only fingerprinted, reported as preserved or not, and
//                    never touched.
//
// RESULT: [ActivationVerificationStatus]
//   verified      every check passed.
//   failed        at least one check contradicts a successful activation.
//   unverifiable  nothing contradicts it but something could not be read
//                 (no recovery context, journal or a file unreadable). Never
//                 reported as verified.
//
// LIMIT: like B35, this must run right after activation / at startup,
// before the application writes to the Live database. A later run reports
// `failed` (Live no longer equals the migrated database).
//
// PRIVACY: codes, names of tables/indexes and counts only. No paths, no row
// content, no raw SQLite messages. Nothing is logged.

enum ActivationVerificationStatus { verified, failed, unverifiable }

/// Why verification did not pass. Stable; never carries content.
enum ActivationVerificationCode {
  // Context
  contextUnavailable,

  // 1 live opens
  liveMissing,
  liveNotRegularFile,
  liveUnreadable,
  liveHeaderInvalid,
  liveOpenFailed,

  // 2 integrity + expected migration data
  integrityCheckFailed,
  schemaVersionMismatch,
  missingTables,
  missingIndexes,
  schemaStructureMismatch,
  rowCountFailed,
  foreignKeyViolations,
  liveFingerprintMismatch,
  liveQueryFailed,

  // 3 journal
  journalUnavailable,
  journalNotActivated,
  journalHistoryInvalid,
  journalPlanMismatch,

  // 4 files (B35)
  filesInconsistent,
  filesUnverifiable,
  internalError,
}

/// Final, explicit outcome. Never thrown.
class ActivationVerificationResult {
  const ActivationVerificationResult._({
    required this.transactionId,
    required this.status,
    required this.codes,
    this.liveExists = false,
    this.liveOpened = false,
    this.liveIntegrityOk = false,
    this.migrationDataVerified = false,
    this.journalActivated = false,
    this.recoveryFilesPreserved = false,
    this.snapshotPreserved = false,
    this.schemaVersion,
    this.tableCounts = const {},
    this.journalState,
    this.integrityStatus,
    this.integrityReason,
  });

  final String transactionId;
  final ActivationVerificationStatus status;

  /// Every reason found, in check order. Empty exactly when verified.
  final List<ActivationVerificationCode> codes;

  /// 1: regular Live file present.
  final bool liveExists;

  /// 1: Live opened read-only as a SQLite database.
  final bool liveOpened;

  /// 2: `PRAGMA integrity_check` returned exactly "ok".
  final bool liveIntegrityOk;

  /// 2: schema version, structure, counts, foreign keys and the byte
  /// fingerprint all match the migrated database.
  final bool migrationDataVerified;

  /// 3: journal state `activated` with the expected history and plan.
  final bool journalActivated;

  /// 4: retired original database matches its original fingerprint (the
  /// file a rollback needs).
  final bool recoveryFilesPreserved;

  /// 4: the safety snapshot is present and matches the plan's digest.
  /// Informational: it does not change [status].
  final bool snapshotPreserved;

  /// `user_version` of Live, when it could be read.
  final int? schemaVersion;

  /// table name -> row count of Live (counts only).
  final Map<String, int> tableCounts;
  final ActivationJournalState? journalState;
  final ActivationIntegrityStatus? integrityStatus;
  final ActivationIntegrityReason? integrityReason;

  bool get isVerified => status == ActivationVerificationStatus.verified;

  /// This verification never writes, renames, repairs or deletes anything;
  /// rollback and recovery files are left exactly as they were.
  bool get modifiedAnything => false;
  bool get deletedAnything => false;
}

class MigrationActivationVerifier {
  MigrationActivationVerifier({
    required this.journals,
    required this.contextFor,
  }) : _integrity = ActivationIntegrityVerifier(
            journals: journals, contextFor: contextFor);

  /// Existing journal store: only `read` is used.
  final ActivationJournalStore journals;

  /// The context registered by B44 before activation (plan + original
  /// database fingerprint).
  final CrashRecoveryContextProvider contextFor;
  final ActivationIntegrityVerifier _integrity;

  Future<ActivationVerificationResult> verify(String transactionId) async {
    final codes = <ActivationVerificationCode>[];
    var unverifiable = false;
    try {
      final ctx = await contextFor(transactionId);
      if (ctx == null || ctx.plan.transactionId != transactionId) {
        return ActivationVerificationResult._(
          transactionId: transactionId,
          status: ActivationVerificationStatus.unverifiable,
          codes: const [ActivationVerificationCode.contextUnavailable],
        );
      }
      final plan = ctx.plan;

      // 4 (first, because the fingerprint check of 2 relies on it).
      final integrity = await _integrity.verify(transactionId);
      final liveMatchesStaged = integrity.live == DatabaseFileState.matchesStaged;

      // 1 + 2 on the Live database.
      final live = await _inspectLive(plan, codes);
      if (live.unreadable) unverifiable = true;

      if (live.opened && !liveMatchesStaged) {
        // Distinguish "could not read" from "differs".
        if (integrity.live == DatabaseFileState.unreadable) {
          unverifiable = true;
        } else {
          codes.add(ActivationVerificationCode.liveFingerprintMismatch);
        }
      }

      // 3 journal.
      final journalOk = await _checkJournal(transactionId, plan, codes,
          onUnavailable: () => unverifiable = true);

      // 4 files.
      switch (integrity.status) {
        case ActivationIntegrityStatus.verified:
          break;
        case ActivationIntegrityStatus.unverifiable:
          unverifiable = true;
          codes.add(ActivationVerificationCode.filesUnverifiable);
        case ActivationIntegrityStatus.rolledBackVerified:
        case ActivationIntegrityStatus.incomplete:
        case ActivationIntegrityStatus.inconsistent:
          codes.add(ActivationVerificationCode.filesInconsistent);
      }
      final snapshotOk = await _snapshotPreserved(plan);

      final dataOk = live.dataOk && liveMatchesStaged;
      final failed = codes.any(_isHardFailure);
      final status = failed
          ? ActivationVerificationStatus.failed
          : (unverifiable || codes.isNotEmpty)
              ? ActivationVerificationStatus.unverifiable
              : ActivationVerificationStatus.verified;
      return ActivationVerificationResult._(
        transactionId: transactionId,
        status: status,
        codes: List.unmodifiable(codes),
        liveExists: live.exists,
        liveOpened: live.opened,
        liveIntegrityOk: live.integrityOk,
        migrationDataVerified: dataOk,
        journalActivated: journalOk,
        recoveryFilesPreserved: integrity.retired == DatabaseFileState.matchesOriginal,
        snapshotPreserved: snapshotOk,
        schemaVersion: live.schemaVersion,
        tableCounts: Map.unmodifiable(live.tableCounts),
        journalState: integrity.journalState,
        integrityStatus: integrity.status,
        integrityReason: integrity.reason,
      );
    } catch (_) {
      return ActivationVerificationResult._(
        transactionId: transactionId,
        status: ActivationVerificationStatus.unverifiable,
        codes: const [ActivationVerificationCode.internalError],
      );
    }
  }

  /// Read-only check of a migration that is ALREADY IN USE (B67, startup).
  /// Same live-database checks as [verify] (opens, integrity_check, migrated
  /// schema/structure, counts, foreign keys) and the same journal check, but
  /// WITHOUT the byte-for-byte comparison of Live with the migrated file and
  /// the retired-file check: once the application has written to Live those
  /// no longer hold, and must not make a healthy Live look broken.
  Future<ActivationVerificationResult> verifyInUse(String transactionId) async {
    final codes = <ActivationVerificationCode>[];
    var unverifiable = false;
    try {
      final ctx = await contextFor(transactionId);
      if (ctx == null || ctx.plan.transactionId != transactionId) {
        return ActivationVerificationResult._(
          transactionId: transactionId,
          status: ActivationVerificationStatus.unverifiable,
          codes: const [ActivationVerificationCode.contextUnavailable],
        );
      }
      final plan = ctx.plan;
      final live = await _inspectLive(plan, codes);
      if (live.unreadable) unverifiable = true;
      final journalOk = await _checkJournal(transactionId, plan, codes,
          onUnavailable: () => unverifiable = true);
      final snapshotOk = await _snapshotPreserved(plan);
      final failed = codes.any(_isHardFailure);
      final status = failed
          ? ActivationVerificationStatus.failed
          : (unverifiable || codes.isNotEmpty)
              ? ActivationVerificationStatus.unverifiable
              : ActivationVerificationStatus.verified;
      return ActivationVerificationResult._(
        transactionId: transactionId,
        status: status,
        codes: List.unmodifiable(codes),
        liveExists: live.exists,
        liveOpened: live.opened,
        liveIntegrityOk: live.integrityOk,
        migrationDataVerified: live.dataOk,
        journalActivated: journalOk,
        snapshotPreserved: snapshotOk,
        schemaVersion: live.schemaVersion,
        tableCounts: Map.unmodifiable(live.tableCounts),
      );
    } catch (_) {
      return ActivationVerificationResult._(
        transactionId: transactionId,
        status: ActivationVerificationStatus.unverifiable,
        codes: const [ActivationVerificationCode.internalError],
      );
    }
  }

  /// Codes that mean "contradicts a successful activation". The remaining
  /// ones (context / journal / file unreadable) only make it unverifiable.
  static bool _isHardFailure(ActivationVerificationCode c) {
    switch (c) {
      case ActivationVerificationCode.contextUnavailable:
      case ActivationVerificationCode.liveUnreadable:
      case ActivationVerificationCode.journalUnavailable:
      case ActivationVerificationCode.filesUnverifiable:
      case ActivationVerificationCode.internalError:
        return false;
      default:
        return true;
    }
  }

  // ------------------------------------------------------------- 1 + 2

  Future<_LiveFacts> _inspectLive(
      PreparedSwapPlan plan, List<ActivationVerificationCode> codes) async {
    final facts = _LiveFacts();
    final path = plan.liveDatabasePath;
    try {
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        codes.add(ActivationVerificationCode.liveMissing);
        return facts;
      }
      if (type != FileSystemEntityType.file) {
        codes.add(ActivationVerificationCode.liveNotRegularFile);
        return facts;
      }
      facts.exists = true;

      // Header: SQLite magic, single-file (non-WAL) database.
      final raf = await File(path).open();
      List<int> header;
      try {
        header = await raf.read(100);
      } finally {
        await raf.close();
      }
      const magic = 'SQLite format 3\u0000';
      if (header.length < 100 ||
          String.fromCharCodes(header.sublist(0, 16)) != magic ||
          header[18] != 1 ||
          header[19] != 1) {
        codes.add(ActivationVerificationCode.liveHeaderInvalid);
        return facts;
      }
    } on FileSystemException {
      codes.add(ActivationVerificationCode.liveUnreadable);
      facts.unreadable = true;
      return facts;
    } catch (_) {
      codes.add(ActivationVerificationCode.liveUnreadable);
      facts.unreadable = true;
      return facts;
    }

    final Database db;
    try {
      db = sqlite3.open(path, mode: OpenMode.readOnly);
    } catch (_) {
      codes.add(ActivationVerificationCode.liveOpenFailed);
      return facts;
    }
    try {
      // The schema must be readable for the database to count as opened.
      final ResultSet objects;
      try {
        objects = db.select(StagedVerifySql.schemaObjects);
      } on SqliteException {
        codes.add(ActivationVerificationCode.liveOpenFailed);
        return facts;
      }
      facts.opened = true;

      var dataOk = true;

      // 2a integrity_check == exactly one row "ok".
      try {
        final r = db.select(BackupSql.integrityCheck);
        facts.integrityOk = r.length == 1 && r.first.values.first == 'ok';
      } on SqliteException {
        facts.integrityOk = false;
      }
      if (!facts.integrityOk) {
        codes.add(ActivationVerificationCode.integrityCheckFailed);
        dataOk = false;
      }

      // 2b schema version == migrated (staged) schema version.
      int? version;
      try {
        version = db.select(BackupSql.userVersion).first.values.first as int;
      } on SqliteException {
        version = null;
      }
      facts.schemaVersion = version;
      if (version == null ||
          version != plan.stagedSchemaVersion ||
          !isSupportedSchemaVersion(version)) {
        codes.add(ActivationVerificationCode.schemaVersionMismatch);
        facts.dataOk = false;
        return facts; // tables / indexes depend on a known version
      }

      final stored = <String, ({String table, String? sql})>{
        for (final r in objects)
          '${r['type']}:${r['name']}':
              (table: r['tbl_name'] as String, sql: r['sql'] as String?),
      };

      // 2c required tables.
      final requiredTables =
          kRequiredTablesBySchemaVersion[version] ?? const <String>{};
      final missingTables = requiredTables
          .where((t) => !stored.containsKey('table:$t'))
          .toList();
      if (missingTables.isNotEmpty) {
        codes.add(ActivationVerificationCode.missingTables);
        dataOk = false;
      }

      // 2d migration indexes and stored definitions.
      final expected = expectedSchemaObjects(version);
      final missingIndexes = expected
          .where((o) => o.type == 'index' && !stored.containsKey('index:${o.name}'))
          .toList();
      if (missingIndexes.isNotEmpty) {
        codes.add(ActivationVerificationCode.missingIndexes);
        dataOk = false;
      }
      var structureOk = true;
      for (final o in expected) {
        final s = stored['${o.type}:${o.name}'];
        if (s == null) continue; // reported as missing above when required
        if (s.sql == null ||
            normalizeSchemaSql(s.sql!) != o.sql ||
            s.table != o.table) {
          structureOk = false;
        }
      }
      if (!structureOk) {
        codes.add(ActivationVerificationCode.schemaStructureMismatch);
        dataOk = false;
      }

      // 2e every user table can be counted (counts only are kept).
      try {
        final names = [
          for (final r in db.select(BackupSql.listTables)) r['name'] as String
        ];
        for (final n in names) {
          facts.tableCounts[n] =
              db.select(BackupSql.countRows(n)).first['n'] as int;
        }
      } on SqliteException {
        codes.add(ActivationVerificationCode.rowCountFailed);
        dataOk = false;
      }

      // 2f foreign keys.
      try {
        if (db.select(BackupSql.foreignKeyCheck).isNotEmpty) {
          codes.add(ActivationVerificationCode.foreignKeyViolations);
          dataOk = false;
        }
      } on SqliteException {
        codes.add(ActivationVerificationCode.liveQueryFailed);
        dataOk = false;
      }

      facts.dataOk = dataOk;
      return facts;
    } catch (_) {
      codes.add(ActivationVerificationCode.liveQueryFailed);
      facts.dataOk = false;
      return facts;
    } finally {
      db.dispose();
    }
  }

  // --------------------------------------------------------------- 3

  Future<bool> _checkJournal(
    String transactionId,
    PreparedSwapPlan plan,
    List<ActivationVerificationCode> codes, {
    required void Function() onUnavailable,
  }) async {
    final read = await journals.read(transactionId);
    if (!read.isOk || read.journal == null) {
      codes.add(ActivationVerificationCode.journalUnavailable);
      onUnavailable();
      return false;
    }
    final ActivationJournal j = read.journal!;
    var ok = true;

    if (j.state != ActivationJournalState.activated) {
      codes.add(ActivationVerificationCode.journalNotActivated);
      ok = false;
    } else {
      // created -> activationStarted -> activated, nothing else.
      final h = j.history;
      final historyOk = j.previousState == ActivationJournalState.activationStarted &&
          h.length == 3 &&
          h[0].from == null &&
          h[0].to == ActivationJournalState.prepared &&
          h[1].from == ActivationJournalState.prepared &&
          h[1].to == ActivationJournalState.activationStarted &&
          h[2].from == ActivationJournalState.activationStarted &&
          h[2].to == ActivationJournalState.activated;
      if (!historyOk) {
        codes.add(ActivationVerificationCode.journalHistoryInvalid);
        ok = false;
      }
    }

    final fp = j.expectedLiveFingerprint;
    if (j.transactionId != transactionId ||
        j.stagingSessionId != plan.stagingSessionId ||
        j.stagedDatabaseSha256 != plan.stagedDatabaseSha256 ||
        j.snapshotSha256 != plan.snapshotSha256 ||
        (fp != null &&
            (fp.sha256 != plan.stagedDatabaseSha256 ||
                fp.sizeBytes != plan.stagedDatabaseSizeBytes))) {
      codes.add(ActivationVerificationCode.journalPlanMismatch);
      ok = false;
    }
    return ok;
  }

  // --------------------------------------------------------------- 4

  /// Read-only: the safety snapshot exists and still has the planned digest.
  Future<bool> _snapshotPreserved(PreparedSwapPlan plan) async {
    try {
      final path = plan.snapshotPath;
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      final digest = (await sha256.bind(File(path).openRead()).first).toString();
      return digest == plan.snapshotSha256;
    } catch (_) {
      return false;
    }
  }
}

class _LiveFacts {
  bool exists = false;
  bool opened = false;
  bool integrityOk = false;
  bool dataOk = false;
  bool unreadable = false;
  int? schemaVersion;
  final Map<String, int> tableCounts = {};
}
