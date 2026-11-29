import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_journal_store.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_brain_restore.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_live_snapshot.dart';
import 'package:idrici_ai/backup/backup_preflight_foundation.dart';
import 'package:idrici_ai/backup/backup_preflight_readiness.dart';
import 'package:idrici_ai/backup/backup_restore_preflight.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';
import 'package:idrici_ai/backup/backup_staging.dart';
import 'package:idrici_ai/backup/backup_staging_workflow.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_deletion_tombstones.dart';
import 'package:idrici_ai/brain/brain_migrations.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:sqlite3/sqlite3.dart';

// Part 3C3-B2-2B — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The same scenarios run against real files, a real SQLite live database and
// real staged SQLite databases in tools/check_preflight_readiness.py (a
// transcription of backup_preflight_readiness.dart on top of the existing
// transcriptions). Fixture mutations (replacing the staged database, editing a
// metadata file) are SETUP done by the test, never by the preflight, which is
// read-only and never activates, replaces or rolls back anything.

const _ts = '2026-03-04T05:06:07.089Z';

String _digest(File f) => sha256.convert(f.readAsBytesSync()).toString();

void main() {
  late Directory root;
  late Directory liveDir;
  late Directory stagingRoot;
  late Directory snapshotRoot;
  late BrainStorage storage;
  late BrainDatabase live;
  late String session;
  var n = 0;

  RestoreStagingWorkflow newWorkflow() => RestoreStagingWorkflow(
      engine: BackupStagingEngine(
          stagingRoot: stagingRoot, liveDatabaseDirectory: liveDir),
      deletionApplier: BrainRestoreDeletionApplier(
          liveTombstones: BrainDeletionTombstoneLog(
              store: InMemoryBrainDeletionTombstoneStore())));
  LiveDatabaseSnapshotEngine newSnapshots() => LiveDatabaseSnapshotEngine(
        snapshotRoot: snapshotRoot,
        liveDatabaseDirectory: liveDir,
        stagingRoot: stagingRoot,
      );
  RestoreTransactionStore newTxStore() =>
      RestoreTransactionStore(root: snapshotRoot);
  FreshPreflight newPreflight() => FreshPreflight(
        foundation: PreflightFoundation(
          transactions: newTxStore(),
          journals: ActivationJournalStore(transactions: newTxStore()),
          snapshots: newSnapshots(),
          stagingRoot: stagingRoot,
          storage: storage,
        ),
        snapshots: newSnapshots(),
      );

  Future<String> prepareTransaction() async {
    final r = await RestoreTransactionPreparer(
      preflight: RestorePreflight(workflow: newWorkflow(), storage: storage),
      snapshots: newSnapshots(),
      store: newTxStore(),
      storage: storage,
    ).prepare(session);
    expect(r.isSuccess, isTrue, reason: r.message);
    return r.record!.transactionId;
  }

  String txnDir(String id) => '${snapshotRoot.path}/$kTransactionPrefix$id';
  File recordFile(String id) =>
      File('${txnDir(id)}/$kTransactionRecordFileName');
  File snapshotFile(String id) => File('${txnDir(id)}/$kLiveSnapshotFileName');
  String sessionDir() => '${stagingRoot.path}/$kStagedPrefix$session';
  File stagedFile() => File('${sessionDir()}/$kStagedDatabaseFileName');
  File stagedMeta() => File('${sessionDir()}/$kStagingSessionFileName');

  void rewriteJson(File f, void Function(Map<String, dynamic>) edit) {
    final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    edit(m);
    f.writeAsStringSync(jsonEncode(m));
  }

  Map<String, String> treeDigest(Directory d) {
    final out = <String, String>{};
    for (final e in d.listSync(recursive: true, followLinks: false)) {
      if (e is File) out[e.path.substring(d.path.length)] = _digest(e);
    }
    return out;
  }

  /// A database built from the REAL migrations (VACUUM INTO, single file).
  Uint8List dbBytes({
    int version = 2,
    void Function(Database)? mutate,
    int? userVersion,
  }) {
    final src = '${root.path}/fx-src-${n++}.sqlite';
    final out = '${root.path}/fx-out-${n++}.sqlite';
    final db = sqlite3.open(src);
    for (final m in brainMigrations) {
      if (m.version > version) break;
      for (final s in m.statements) {
        db.execute(s);
      }
      db.execute('PRAGMA user_version = ${m.version}');
    }
    mutate?.call(db);
    if (userVersion != null) db.execute('PRAGMA user_version = $userVersion');
    db.execute('VACUUM INTO ?', [out]);
    db.dispose();
    return File(out).readAsBytesSync();
  }

  /// Replaces the staged database and keeps the staging metadata AND the
  /// restore record consistent (so B2-2A still passes).
  void restage(String id, Uint8List data,
      {int version = 2, bool keepRecord = false}) {
    final sha = sha256.convert(data).toString();
    stagedFile().writeAsBytesSync(data);
    rewriteJson(stagedMeta(), (m) {
      m['databaseSha256'] = sha;
      m['databaseSizeBytes'] = data.length;
      m['sourceSchemaVersion'] = version;
    });
    if (!keepRecord) {
      rewriteJson(recordFile(id), (m) {
        m['stagedDatabaseSha256'] = sha;
        m['stagedSchemaVersion'] = version;
      });
    }
  }

  PreflightCheckEntry entry(PreflightReadinessDecision d, PreflightCheckId id) =>
      d.checks.firstWhere((c) => c.id == id);

  setUp(() async {
    root = Directory.systemTemp.createTempSync('idrici_readiness_');
    liveDir = Directory('${root.path}/brain');
    stagingRoot = Directory('${root.path}/brain_restore_staging');
    snapshotRoot = Directory('${root.path}/$kSnapshotRootDirectoryName');
    storage = BrainStorage(
        provider: InternalBrainLocationProvider(baseDirectory: () async => root));
    await storage.initialize();
    live = storage.database;
    live.raw.execute(
        "INSERT INTO memories(id,content,created_at,updated_at) VALUES('m1','SECRET-CONTENT',?,?)",
        [_ts, _ts]);
    final b = await BackupEngine(
            database: live,
            destination: LocalDirectoryBackupDestination(
                Directory('${root.path}/brain_backups')))
        .createBackup();
    final staged = await newWorkflow().stage(File(b.location));
    expect(staged.isSuccess, isTrue, reason: staged.failureMessage);
    session = staged.sessionId!;
  });
  tearDown(() {
    storage.close();
    root.deleteSync(recursive: true);
  });

  group('staged SQLite verification', () {
    test('successful read-only opening; nothing is created or modified',
        () async {
      final id = await prepareTransaction();
      final treeBefore = treeDigest(root);
      final mtime = stagedFile().lastModifiedSync();
      final d = await newPreflight().run(id);
      expect(entry(d, PreflightCheckId.sqliteAccess).isPassed, isTrue);
      expect(d.verdict, PreflightVerdict.ready);
      expect(treeDigest(root), treeBefore);
      expect(stagedFile().lastModifiedSync(), mtime);
      expect(
          Directory(sessionDir())
              .listSync()
              .any((e) => RegExp(r'-(wal|shm|journal)$').hasMatch(e.path)),
          isFalse);
    });

    test('an absent staged database is reported, not passed', () async {
      final id = await prepareTransaction();
      stagedFile().deleteSync();
      final d = await newPreflight().run(id);
      expect(d.verdict, PreflightVerdict.missingEvidence);
      expect(entry(d, PreflightCheckId.stagingFile).code, 'stagedFileMissing');
      expect(entry(d, PreflightCheckId.sqliteAccess).outcome,
          PreflightCheckOutcome.missingEvidence);
      expect(d.isReady, isFalse);
    });

    test('integrity_check success', () async {
      final id = await prepareTransaction();
      final d = await newPreflight().run(id);
      expect(entry(d, PreflightCheckId.sqliteIntegrity).isPassed, isTrue);
    });

    test('integrity_check failure is VERIFICATION_FAILED with a diagnostic',
        () async {
      final id = await prepareTransaction();
      final p = '${root.path}/corrupt-src.sqlite';
      final bytes = dbBytes(version: 2, mutate: (db) {
        for (var i = 0; i < 300; i++) {
          db.execute(
              "INSERT INTO memories(id,content,created_at,updated_at) VALUES('c$i','x',?,?)",
              [_ts, _ts]);
        }
      });
      File(p).writeAsBytesSync(bytes);
      final c = sqlite3.open(p, mode: OpenMode.readOnly);
      final rootPage = c
          .select("SELECT rootpage FROM sqlite_master WHERE name='idx_memories_status_updated'")
          .first
          .values
          .first as int;
      c.dispose();
      final b = Uint8List.fromList(bytes);
      final ps = (b[16] << 8) | b[17];
      final off = (rootPage - 1) * ps;
      for (var i = 0; i < 64; i++) {
        b[off + 8 + i] = 0xFF;
      }
      restage(id, b);
      final d = await newPreflight().run(id);
      expect(d.verdict, PreflightVerdict.verificationFailed);
      expect(entry(d, PreflightCheckId.sqliteIntegrity).code,
          'integrityCheckFailed');
      expect(entry(d, PreflightCheckId.schemaVersion).outcome,
          PreflightCheckOutcome.missingEvidence);
      expect(d.readiness!.rejectionReason,
          ActivationRejectionReason.stagedVerificationFailed);
      expect(d.isReady, isFalse);
    });

    test('schema version mismatch', () async {
      final id = await prepareTransaction();
      restage(id, dbBytes(version: 2, userVersion: 1), version: 2);
      final d = await newPreflight().run(id);
      expect(d.verdict, PreflightVerdict.verificationFailed);
      expect(entry(d, PreflightCheckId.schemaVersion).code,
          'schemaVersionMismatch');
    });

    test('record staged schema version disagrees with the database', () async {
      final id = await prepareTransaction();
      final bytes = dbBytes(version: 1);
      restage(id, bytes, version: 1);
      rewriteJson(recordFile(id), (m) => m['stagedSchemaVersion'] = 2);
      final d = await newPreflight().run(id);
      expect(entry(d, PreflightCheckId.schemaVersion).code,
          'schemaVersionRecordMismatch');
      expect(d.isReady, isFalse);
    });

    test('missing required table', () async {
      final id = await prepareTransaction();
      restage(id, dbBytes(mutate: (db) {
        db.execute('PRAGMA foreign_keys = OFF');
        db.execute('DROP TABLE skill_experiences');
      }));
      final d = await newPreflight().run(id);
      expect(d.verdict, PreflightVerdict.verificationFailed);
      expect(entry(d, PreflightCheckId.requiredTables).code, 'missingTables');
      expect(entry(d, PreflightCheckId.requiredTables).diagnostic,
          contains('skill_experiences'));
      expect(entry(d, PreflightCheckId.requiredIndexes).outcome,
          PreflightCheckOutcome.missingEvidence);
    });

    test('missing required index', () async {
      final id = await prepareTransaction();
      restage(id, dbBytes(mutate: (db) {
        db.execute('DROP INDEX idx_memories_status_updated');
      }));
      final d = await newPreflight().run(id);
      expect(d.verdict, PreflightVerdict.verificationFailed);
      expect(entry(d, PreflightCheckId.requiredTables).isPassed, isTrue);
      expect(entry(d, PreflightCheckId.requiredIndexes).code, 'missingIndexes');
    });

    test('foreign-key inconsistency', () async {
      final id = await prepareTransaction();
      restage(id, dbBytes(mutate: (db) {
        db.execute('PRAGMA foreign_keys = OFF');
        db.execute(
            "INSERT INTO knowledge_memories(knowledge_id,memory_id,created_at) VALUES('ghost','ghost2',?)",
            [_ts]);
      }));
      final before = _digest(stagedFile());
      final d = await newPreflight().run(id);
      expect(d.verdict, PreflightVerdict.verificationFailed);
      final r = entry(d, PreflightCheckId.relationships);
      expect(r.outcome, PreflightCheckOutcome.failed);
      expect(entry(d, PreflightCheckId.sqliteIntegrity).isPassed, isTrue);
      expect(_digest(stagedFile()), before, reason: 'nothing is repaired');
    });
  });

  group('fingerprints and live evidence', () {
    test('staged database fingerprint match', () async {
      final id = await prepareTransaction();
      final d = await newPreflight().run(id);
      expect(entry(d, PreflightCheckId.stagedFingerprint).isPassed, isTrue);
    });

    test('staged database fingerprint mismatch against the restore record',
        () async {
      final id = await prepareTransaction();
      rewriteJson(recordFile(id), (m) => m['stagedDatabaseSha256'] = '0' * 64);
      final d = await newPreflight().run(id);
      expect(d.verdict, PreflightVerdict.verificationFailed);
      expect(entry(d, PreflightCheckId.stagedFingerprint).code,
          'fingerprintRecordMismatch');
      expect(d.readiness!.rejectionReason,
          ActivationRejectionReason.fingerprintMismatch);
    });

    test('a staged file altered after staging (equal size) is detected',
        () async {
      final id = await prepareTransaction();
      final bytes = stagedFile().readAsBytesSync();
      bytes[bytes.length - 1] ^= 0xFF;
      stagedFile().writeAsBytesSync(bytes);
      final d = await newPreflight().run(id);
      expect(d.verdict, PreflightVerdict.verificationFailed);
      expect(entry(d, PreflightCheckId.stagedFingerprint).code, 'fileModified');
      expect(d.isReady, isFalse);
    });

    test('a safety snapshot altered after preparation is detected', () async {
      final id = await prepareTransaction();
      final bytes = snapshotFile(id).readAsBytesSync();
      bytes[bytes.length - 1] ^= 0xFF;
      snapshotFile(id).writeAsBytesSync(bytes);
      final d = await newPreflight().run(id);
      expect(d.verdict, PreflightVerdict.verificationFailed);
      expect(entry(d, PreflightCheckId.snapshotFingerprint).outcome,
          PreflightCheckOutcome.failed);
      expect(d.readiness!.rejectionReason,
          ActivationRejectionReason.snapshotVerificationFailed);
    });

    test('live database evidence mismatch against the snapshot evidence',
        () async {
      final id = await prepareTransaction();
      rewriteJson(recordFile(id), (m) => m['activeDatabaseSchemaVersion'] = 1);
      final d = await newPreflight().run(id);
      expect(d.verdict, PreflightVerdict.verificationFailed);
      expect(entry(d, PreflightCheckId.liveEvidence).code,
          'liveEvidenceMismatch');
    });

    test('the live database file is never modified', () async {
      final id = await prepareTransaction();
      final liveBefore = _digest(File(live.path!));
      await newPreflight().run(id);
      expect(_digest(File(live.path!)), liveBefore);
    });
  });

  group('readiness integration', () {
    test('all B2-2A checks integrated: READY with a valid B2-1 model',
        () async {
      final id = await prepareTransaction();
      final record = (await newTxStore().read(id)).record!;
      final d = await newPreflight().run(id);
      expect(d.verdict, PreflightVerdict.ready);
      expect(d.isReady, isTrue);
      expect(d.checks.map((c) => c.id).toList(), PreflightCheckId.values);
      expect(d.checks.every((c) => c.isPassed), isTrue);
      expect(d.transactionId, id);
      expect(d.readiness!.matchesRestoreRecord(record), isTrue);
      expect(d.readiness!.status, ActivationReadinessStatus.ready);
      expect(d.readiness!.rejectionReason, isNull);
      expect(d.modifiedAnything, isFalse);
      expect(d.activated, isFalse);
    });

    test('a failed B2-2A check prevents READY', () async {
      final id = await prepareTransaction();
      rewriteJson(recordFile(id), (m) => m['stagedDatabaseSha256'] = 'zz');
      final d = await newPreflight().run(id);
      expect(d.isReady, isFalse);
      expect(d.verdict, PreflightVerdict.verificationFailed);
      expect(entry(d, PreflightCheckId.transactionJournal).code,
          'transactionMetadataInvalid');
      expect(d.readiness, isNull);
      expect(d.transactionId, id);
    });

    test('missing evidence prevents READY', () async {
      final id = await prepareTransaction();
      snapshotFile(id).deleteSync();
      final d = await newPreflight().run(id);
      expect(d.verdict, PreflightVerdict.missingEvidence);
      expect(d.isReady, isFalse);
      expect(d.readiness!.rejectionReason,
          ActivationRejectionReason.snapshotNotVerified);
      expect(d.readiness!.snapshotVerification,
          ActivationVerificationStatus.notVerified);
      expect(d.missingEvidence, isNotEmpty);
    });

    test('an inconclusive required check prevents READY', () async {
      final id = await prepareTransaction();
      final record = (await newTxStore().read(id)).record!;
      final checks = [
        for (final c in PreflightCheckId.values)
          c == PreflightCheckId.relationships
              ? const PreflightCheckEntry(c, PreflightCheckOutcome.inconclusive,
                  code: 'foreignKeyCheckUnsupported')
              : PreflightCheckEntry.passed(c),
      ];
      final d = PreflightReadinessEvaluator.evaluate(
          transactionId: id, record: record, checks: checks);
      expect(d.verdict, PreflightVerdict.missingEvidence);
      expect(d.isReady, isFalse);
      expect(d.readiness!.status, ActivationReadinessStatus.rejected);
    });

    test('every single non-passed check prevents READY', () async {
      final id = await prepareTransaction();
      final record = (await newTxStore().read(id)).record!;
      const expected = {
        PreflightCheckOutcome.failed: PreflightVerdict.verificationFailed,
        PreflightCheckOutcome.missingEvidence: PreflightVerdict.missingEvidence,
        PreflightCheckOutcome.inconclusive: PreflightVerdict.missingEvidence,
        PreflightCheckOutcome.notPermitted: PreflightVerdict.notReady,
      };
      for (final bad in PreflightCheckId.values) {
        for (final o in expected.keys) {
          final d = PreflightReadinessEvaluator.evaluate(
            transactionId: id,
            record: record,
            checks: [
              for (final c in PreflightCheckId.values)
                c == bad
                    ? PreflightCheckEntry(c, o, code: 'x')
                    : PreflightCheckEntry.passed(c),
            ],
          );
          expect(d.verdict, expected[o], reason: '$bad $o');
          expect(d.isReady, isFalse, reason: '$bad $o');
          expect(d.readiness!.status, ActivationReadinessStatus.rejected);
        }
      }
    });

    test('an absent or duplicated required check never gives READY', () async {
      final id = await prepareTransaction();
      final record = (await newTxStore().read(id)).record!;
      final passed = [
        for (final c in PreflightCheckId.values) PreflightCheckEntry.passed(c)
      ];
      final absent = PreflightReadinessEvaluator.evaluate(
          transactionId: id,
          record: record,
          checks: passed.sublist(0, passed.length - 1));
      expect(absent.verdict, PreflightVerdict.missingEvidence);
      final dup = PreflightReadinessEvaluator.evaluate(
          transactionId: id,
          record: record,
          checks: [...passed, PreflightCheckEntry.passed(PreflightCheckId.liveEvidence)]);
      expect(dup.isReady, isFalse);
      final noRecord = PreflightReadinessEvaluator.evaluate(
          transactionId: id, record: null, checks: passed);
      expect(noRecord.isReady, isFalse);
      expect(noRecord.readiness, isNull);
    });

    test('repeated preflight execution gives the same decision and changes nothing',
        () async {
      final id = await prepareTransaction();
      final before = treeDigest(root);
      final liveBefore = _digest(File(live.path!));
      final a = await newPreflight().run(id);
      final b = await newPreflight().run(id);
      final c = await newPreflight().run(id);
      for (final d in [a, b, c]) {
        expect(d.verdict, PreflightVerdict.ready);
        expect(d.checks.map((e) => e.outcome).toList(),
            a.checks.map((e) => e.outcome).toList());
      }
      expect(treeDigest(root), before);
      expect(_digest(File(live.path!)), liveBefore);
    });

    test('verification does not modify database files', () async {
      final id = await prepareTransaction();
      restage(id, dbBytes(mutate: (db) {
        db.execute('PRAGMA foreign_keys = OFF');
        db.execute('DROP TABLE skill_experiences');
      }));
      final before = treeDigest(root);
      await newPreflight().run(id);
      await newPreflight().run(id);
      expect(treeDigest(root), before);
    });

    test('the source has no write, move, delete, SQL or activation call', () {
      final src = File('lib/backup/backup_preflight_readiness.dart')
          .readAsStringSync()
          .split('\n')
          .where((l) => !l.trim().startsWith('//'))
          .join('\n');
      expect(
          RegExp(r'\.(writeAs\w+|rename\w*|delete\w*|create\w*Sync|copy\w*|'
                  r'execute|prepare|setLastModified\w*)\(')
              .hasMatch(src),
          isFalse);
      expect(src.contains('sqlite3'), isFalse);
      expect(src.contains('BrainDatabase'), isFalse);
      expect(RegExp(r'\b(activate|rollback|swap|migrate)\w*\(').hasMatch(src),
          isFalse);
      expect(RegExp(r'\bprint\(|debugPrint').hasMatch(src), isFalse);
    });
  });
}
