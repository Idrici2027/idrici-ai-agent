import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_brain_restore.dart';
import 'package:idrici_ai/backup/backup_destination.dart';
import 'package:idrici_ai/backup/backup_engine.dart';
import 'package:idrici_ai/backup/backup_live_snapshot.dart';
import 'package:idrici_ai/backup/backup_restore_preflight.dart';
import 'package:idrici_ai/backup/backup_staging.dart';
import 'package:idrici_ai/backup/backup_staging_workflow.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_deletion_tombstones.dart';
import 'package:idrici_ai/brain/brain_item_disabler.dart' show BrainDisableKind;
import 'package:idrici_ai/brain/brain_item_identity.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:sqlite3/sqlite3.dart';

// Part 3C3-A1 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The same scenarios run against real staged sessions and real SQLite in
// tools/check_restore_preflight_snapshot.py (a transcription of
// backup_restore_preflight.dart on top of the existing 3C2 transcriptions).

const _ts = '2026-03-04T05:06:07.089Z';

String _digest(File f) => sha256.convert(f.readAsBytesSync()).toString();

/// Live tombstone store whose reads can be made to fail (B129C).
class _FlakyTombstoneStore implements BrainDeletionTombstoneStore {
  final InMemoryBrainDeletionTombstoneStore inner =
      InMemoryBrainDeletionTombstoneStore();
  bool failReads = false;
  @override
  Future<List<BrainDeletionTombstone>> readAll() async {
    if (failReads) throw BrainDeletionStoreException('unreadable');
    return inner.readAll();
  }

  @override
  Future<void> writeAll(List<BrainDeletionTombstone> items) =>
      inner.writeAll(items);
}

Map<String, String> _state(Directory d) => {
      for (final e in d.listSync(recursive: true, followLinks: false))
        e.path.substring(d.path.length): e is File
            ? '${e.lengthSync()}:${e.lastModifiedSync().microsecondsSinceEpoch}:${_digest(e)}'
            : 'dir'
    };

void main() {
  late Directory root;
  late Directory liveDir;
  late Directory stagingRoot;
  late BrainStorage storage;
  late BrainDatabase live;
  late File goodArchive;
  late _FlakyTombstoneStore tombStore;

  RestoreStagingWorkflow newWorkflow() => RestoreStagingWorkflow(
      engine: BackupStagingEngine(
          stagingRoot: stagingRoot, liveDatabaseDirectory: liveDir),
      deletionApplier: BrainRestoreDeletionApplier(
          liveTombstones: BrainDeletionTombstoneLog(store: tombStore)));

  RestorePreflight newPreflight([BrainStorage? s]) =>
      RestorePreflight(workflow: newWorkflow(), storage: s ?? storage);

  Future<String> stageGood() async {
    final r = await newWorkflow().stage(goodArchive);
    expect(r.isSuccess, isTrue, reason: r.failureMessage);
    return r.sessionId!;
  }

  File stagedDb(String id) =>
      File('${stagingRoot.path}/$kStagedPrefix$id/$kStagedDatabaseFileName');
  File recordOf(String id) =>
      File('${stagingRoot.path}/$kStagedPrefix$id/$kStagingResultFileName');

  setUp(() async {
    tombStore = _FlakyTombstoneStore();
    root = Directory.systemTemp.createTempSync('idrici_preflight_');
    liveDir = Directory('${root.path}/brain');
    stagingRoot = Directory('${root.path}/brain_restore_staging');
    storage = BrainStorage(
        provider: InternalBrainLocationProvider(baseDirectory: () async => root));
    await storage.initialize();
    live = storage.database;
    live.raw.execute('INSERT INTO projects(id,name,created_at,updated_at) VALUES(?,?,?,?)', ['p1', 'P', _ts, _ts]);
    live.raw.execute("INSERT INTO memories(id,project_id,content,created_at,updated_at) VALUES('m1','p1','SECRET-CONTENT',?,?)", [_ts, _ts]);
    final r = await BackupEngine(
            database: live,
            destination: LocalDirectoryBackupDestination(
                Directory('${root.path}/brain_backups')))
        .createBackup();
    goodArchive = File(r.location);
  });
  tearDown(() {
    storage.close();
    root.deleteSync(recursive: true);
  });

  test('a valid, retained staging session passes the preflight', () async {
    final id = await stageGood();
    final r = await newPreflight().run(id);
    expect(r.isReady, isTrue, reason: r.message);
    expect(r.code, isNull);
    expect(r.activated, isFalse);
    expect(r.freshlyVerified, isTrue);
    expect(r.recordedSuccess, isTrue);
    expect(r.sessionId, id);
    expect(r.staged!.sessionId, id);
    expect(r.schemaVersion, 2);
    expect(r.databaseSha256, _digest(stagedDb(id)));
    expect(r.databaseSizeBytes, stagedDb(id).lengthSync());
  });

  test('the active database is identified by its existing path and not changed', () async {
    final id = await stageGood();
    final pathBefore = storage.status.databasePath;
    final r = await newPreflight().run(id);
    expect(r.activeDatabasePath, pathBefore);
    expect(storage.status.databasePath, pathBefore);
    expect(identical(storage.database, live), isTrue);
    expect(live.isOpen, isTrue);
  });

  test('the preflight is read-only: staged session, live directory and tree unchanged', () async {
    final id = await stageGood();
    final session = Directory('${stagingRoot.path}/$kStagedPrefix$id');
    final sessionBefore = _state(session);
    final liveMain = File('${liveDir.path}/idrici_brain.db').readAsBytesSync();
    final rootBefore = root.listSync().map((e) => e.path).toList()..sort();
    await newPreflight().run(id);
    await newPreflight().run(id);
    expect(_state(session), sessionBefore);
    expect(File('${liveDir.path}/idrici_brain.db').readAsBytesSync(), liveMain);
    expect(root.listSync().map((e) => e.path).toList()..sort(), rootBefore);
    expect(Directory('${root.path}/$kSnapshotRootDirectoryName').existsSync(), isFalse);
  });

  test('invalid session ids are rejected before anything is read', () async {
    for (final bad in ['../etc/passwd', 'a/b', '', 'x' * 65, '..', 'a b', r'a\b']) {
      final r = await newPreflight().run(bad);
      expect(r.isReady, isFalse, reason: bad);
      expect(r.code, RestorePreflightCode.invalidSessionId, reason: bad);
      expect(r.staged, isNull);
    }
  });

  test('a missing staging session is rejected', () async {
    final r = await newPreflight().run('doesNotExist123');
    expect(r.isReady, isFalse);
    expect(r.code, RestorePreflightCode.sessionNotFound);
    expect(r.staged, isNull);
  });

  test('after a failed staging there is nothing to preflight', () async {
    final junk = File('${root.path}/junk.idrici')..writeAsBytesSync(List.filled(500, 7));
    final staged = await newWorkflow().stage(junk);
    expect(staged.isSuccess, isFalse);
    expect(staged.sessionId, isNull);
    final r = await newPreflight().run('Anything123');
    expect(r.isReady, isFalse);
  });

  // ---- B129C: the preflight is the gate before any activation -------------

  test('a deletion registered AFTER staging blocks the preflight', () async {
    final id = await stageGood();
    expect((await newPreflight().run(id)).isReady, isTrue);
    await BrainDeletionTombstoneLog(store: tombStore).register(
      kind: BrainDisableKind.memory,
      refs: [BrainStoreRef.phone(BrainDisableKind.memory, 'm1')],
    );
    final r = await newPreflight().run(id);
    expect(r.isReady, isFalse);
    expect(r.code, RestorePreflightCode.stagedDeletionsNotApplied);
    expect(r.staged, isNull);
    expect(r.freshlyVerified, isTrue);
  });

  test('an unreadable deletion log blocks the preflight (fail closed)', () async {
    final id = await stageGood();
    tombStore.failReads = true;
    final r = await newPreflight().run(id);
    expect(r.isReady, isFalse);
    expect(r.code, RestorePreflightCode.stagedDeletionsNotApplied);
    tombStore.failReads = false;
    expect((await newPreflight().run(id)).isReady, isTrue);
  });

  test('a corrupted staged database is rejected although the record says success', () async {
    final id = await stageGood();
    final f = stagedDb(id);
    final b = f.readAsBytesSync();
    b[b.length - 1] ^= 0xFF;
    f.writeAsBytesSync(b);
    expect(jsonDecode(recordOf(id).readAsStringSync())['success'], isTrue);
    final r = await newPreflight().run(id);
    expect(r.isReady, isFalse);
    expect(r.code, RestorePreflightCode.stagedVerificationFailed);
    expect(r.staged, isNull);
  });

  test('a truncated or replaced staged database is rejected', () async {
    final id = await stageGood();
    final f = stagedDb(id);
    f.writeAsBytesSync(f.readAsBytesSync().sublist(0, f.lengthSync() - 100));
    expect((await newPreflight().run(id)).isReady, isFalse);
    f.writeAsBytesSync(List.filled(4000, 9));
    expect((await newPreflight().run(id)).isReady, isFalse);
    f.deleteSync();
    expect((await newPreflight().run(id)).isReady, isFalse);
  });

  test('forged but self-consistent metadata with a broken relationship fails FRESH verification', () async {
    final id = await stageGood();
    final f = stagedDb(id);
    final db = sqlite3.open(f.path);
    db.execute('PRAGMA foreign_keys = OFF');
    db.execute("INSERT INTO knowledge_memories(knowledge_id, memory_id, created_at) VALUES('ghostK','ghostM',?)", [_ts]);
    db.dispose();
    final metaFile = File('${f.parent.path}/$kStagingSessionFileName');
    final meta = jsonDecode(metaFile.readAsStringSync()) as Map<String, dynamic>;
    meta['databaseSha256'] = _digest(f);
    meta['databaseSizeBytes'] = f.lengthSync();
    metaFile.writeAsStringSync(jsonEncode(meta));
    expect(jsonDecode(recordOf(id).readAsStringSync())['success'], isTrue);
    final r = await newPreflight().run(id);
    expect(r.isReady, isFalse);
    expect(r.code, RestorePreflightCode.stagedVerificationFailed);
    expect(r.verificationCodes, isNotEmpty);
  });

  test('a staging result that does not report success is rejected', () async {
    final id = await stageGood();
    recordOf(id).writeAsStringSync(jsonEncode({'success': false}));
    var r = await newPreflight().run(id);
    expect(r.code, RestorePreflightCode.stagingResultNotSuccessful);
    expect(r.freshlyVerified, isTrue);

    recordOf(id).writeAsStringSync(jsonEncode({'success': 'true'}));
    expect((await newPreflight().run(id)).code, RestorePreflightCode.stagingResultNotSuccessful);

    recordOf(id).writeAsStringSync('{broken');
    expect((await newPreflight().run(id)).code, RestorePreflightCode.stagingResultNotSuccessful);

    recordOf(id).deleteSync();
    r = await newPreflight().run(id);
    expect(r.isReady, isFalse);
    expect(r.code, RestorePreflightCode.stagingResultNotSuccessful);
  });

  test('a session directory replaced by a symbolic link is rejected', () async {
    final id = await stageGood();
    final dir = Directory('${stagingRoot.path}/$kStagedPrefix$id');
    final moved = Directory('${root.path}/moved');
    dir.renameSync(moved.path);
    Link(dir.path).createSync(moved.path);
    final r = await newPreflight().run(id);
    expect(r.isReady, isFalse);
    expect(r.staged, isNull);
  });

  test('a staged database replaced by a symbolic link is rejected', () async {
    final id = await stageGood();
    final f = stagedDb(id);
    final real = File('${root.path}/real.sqlite')..writeAsBytesSync(f.readAsBytesSync());
    f.deleteSync();
    Link(f.path).createSync(real.path);
    final r = await newPreflight().run(id);
    expect(r.isReady, isFalse);
    expect(r.staged, isNull);
  });

  test('an uninitialized storage means the active database cannot be identified', () async {
    final id = await stageGood();
    final other = BrainStorage(
        provider: InternalBrainLocationProvider(baseDirectory: () async => root));
    final r = await newPreflight(other).run(id);
    expect(r.isReady, isFalse);
    expect(r.code, RestorePreflightCode.activeDatabaseUnavailable);
  });

  test('a closed storage means the active database cannot be identified', () async {
    final id = await stageGood();
    storage.close();
    final r = await newPreflight().run(id);
    expect(r.isReady, isFalse);
    expect(r.code, RestorePreflightCode.activeDatabaseUnavailable);
  });

  test('an active database located inside the staging area is refused', () async {
    final id = await stageGood();
    final inside = Directory('${stagingRoot.path}/fake-live')..createSync(recursive: true);
    final custom = BrainStorage(provider: _FixedProvider('${inside.path}/idrici_brain.db'));
    await custom.initialize();
    final r = await newPreflight(custom).run(id);
    expect(r.isReady, isFalse);
    expect(r.code, RestorePreflightCode.activeDatabaseUnsafe);
    custom.close();
  });

  test('nothing is activated, replaced or switched', () async {
    final id = await stageGood();
    final r = await newPreflight().run(id);
    expect(r.activated, isFalse);
    expect(r.staged!.activated, isFalse);
    expect(File('${liveDir.path}/idrici_brain.db').existsSync(), isTrue);
    expect(live.raw.select("SELECT content FROM memories WHERE id='m1'").first['content'], 'SECRET-CONTENT');
    expect(stagedDb(id).existsSync(), isTrue);
  });

  test('preflight and snapshot work on the same session without touching it', () async {
    final id = await stageGood();
    final pre = await newPreflight().run(id);
    expect(pre.isReady, isTrue, reason: pre.message);
    final stagedBefore = _digest(stagedDb(id));
    final snaps = LiveDatabaseSnapshotEngine(
        snapshotRoot: Directory('${root.path}/$kSnapshotRootDirectoryName'),
        liveDatabaseDirectory: liveDir,
        stagingRoot: stagingRoot);
    final s = await snaps.createSnapshot(live, stagingSessionId: pre.sessionId);
    expect(s.isSuccess, isTrue, reason: s.message);
    expect(s.snapshot!.stagingSessionId, id);
    expect(_digest(stagedDb(id)), stagedBefore);
    expect(await newWorkflow().findSession(id), isNotNull);
    expect(pre.activated, isFalse);
  });

  test('the preflight keeps no state: after a rejection a good request still passes', () async {
    final id = await stageGood();
    expect((await newPreflight().run('nope')).isReady, isFalse);
    expect((await newPreflight().run(id)).isReady, isTrue);
  });
}

/// A location provider that returns a fixed database path (test helper).
class _FixedProvider implements BrainLocationProvider {
  _FixedProvider(this.databasePath);
  final String databasePath;

  @override
  BrainStorageKind get kind => BrainStorageKind.internal;

  @override
  Future<BrainStorageLocation> resolve() async => BrainStorageLocation(
      kind: kind,
      directoryPath: File(databasePath).parent.path,
      databasePath: databasePath);

  @override
  Future<void> ensureAvailable(BrainStorageLocation location) async {
    Directory(location.directoryPath).createSync(recursive: true);
  }
}
