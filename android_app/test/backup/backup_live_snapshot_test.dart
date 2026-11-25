import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_live_snapshot.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:sqlite3/sqlite3.dart';

// Part 3C3-A1 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The same scenarios run against real files and real WAL-mode SQLite in
// tools/check_restore_preflight_snapshot.py (a transcription of
// backup_live_snapshot.dart).

const _ts = '2026-03-04T05:06:07.089Z';

String _digest(File f) => sha256.convert(f.readAsBytesSync()).toString();

List<String> _rows(String path) {
  final db = sqlite3.open(path, mode: OpenMode.readOnly);
  try {
    return [
      for (final r in db.select('SELECT id, content FROM memories ORDER BY id'))
        '${r['id']}|${r['content']}',
    ];
  } finally {
    db.dispose();
  }
}

void main() {
  late Directory root;
  late Directory liveDir;
  late Directory stagingRoot;
  late Directory snapshotRoot;
  late BrainDatabase live;
  late String livePath;

  LiveDatabaseSnapshotEngine newEngine({
    Directory? snapshots,
    Directory? liveDirectory,
    Future<Directory> Function(Directory)? makeDir,
  }) =>
      LiveDatabaseSnapshotEngine(
        snapshotRoot: snapshots ?? snapshotRoot,
        liveDatabaseDirectory: liveDirectory ?? liveDir,
        stagingRoot: stagingRoot,
        createTransactionDirectory: makeDir,
      );

  void insert(String id, String content) => live.raw.execute(
      'INSERT INTO memories(id, content, created_at, updated_at) VALUES(?,?,?,?)',
      [id, content, _ts, _ts]);

  setUp(() {
    root = Directory.systemTemp.createTempSync('idrici_snapshot_');
    liveDir = Directory('${root.path}/brain')..createSync();
    stagingRoot = Directory('${root.path}/brain_restore_staging');
    snapshotRoot = Directory('${root.path}/$kSnapshotRootDirectoryName');
    livePath = '${liveDir.path}/idrici_brain.db';
    live = BrainDatabase.openFile(livePath);
    // Keep committed rows in the -wal file: a raw copy of the main file
    // would miss them.
    live.raw.execute('PRAGMA wal_autocheckpoint = 0');
    for (var i = 0; i < 5; i++) {
      insert('wal$i', 'WAL-ONLY-SECRET-$i');
    }
  });
  tearDown(() {
    live.close();
    root.deleteSync(recursive: true);
  });

  test('creates a verified snapshot with size, SHA-256 and schema version', () async {
    final r = await newEngine().createSnapshot(live, stagingSessionId: 'Abc_123-x');
    expect(r.isSuccess, isTrue, reason: r.message);
    final s = r.snapshot!;
    expect(s.activated, isFalse);
    expect(s.integrityCheck, 'ok');
    expect(s.schemaVersion, live.schemaVersion);
    expect(s.sizeBytes, File(s.snapshotPath).lengthSync());
    expect(s.sizeBytes, greaterThan(0));
    expect(s.sha256, _digest(File(s.snapshotPath)));
    expect(s.stagingSessionId, 'Abc_123-x');
    expect(Directory(s.transactionDirectory).parent.path, snapshotRoot.path);
    expect(s.transactionDirectory.split(Platform.pathSeparator).last,
        '$kTransactionPrefix${s.transactionId}');
    final names = Directory(s.transactionDirectory)
        .listSync()
        .map((e) => e.path.split(Platform.pathSeparator).last)
        .toList()
      ..sort();
    expect(names, [kLiveSnapshotMetadataFileName, kLiveSnapshotFileName]..sort());
  });

  test('WAL consistency: rows that exist only in the -wal file are in the snapshot', () async {
    final before = _rows(livePath);
    expect(before.where((r) => r.startsWith('wal')).length, 5);
    final r = await newEngine().createSnapshot(live);
    expect(r.isSuccess, isTrue, reason: r.message);
    expect(_rows(r.snapshot!.snapshotPath), before);
  });

  test('the snapshot passes integrity_check and preserves the schema', () async {
    final r = await newEngine().createSnapshot(live);
    final snap = sqlite3.open(r.snapshot!.snapshotPath, mode: OpenMode.readOnly);
    try {
      expect(snap.select('PRAGMA integrity_check').single.values.first, 'ok');
      expect(snap.userVersion, live.schemaVersion);
      const q = "SELECT sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY name";
      expect([for (final x in snap.select(q)) x['sql']],
          [for (final x in live.raw.select(q)) x['sql']]);
      expect(snap.select('PRAGMA foreign_key_check'), isEmpty);
    } finally {
      snap.dispose();
    }
  });

  test('the snapshot is a standalone single-file (non-WAL) database', () async {
    final r = await newEngine().createSnapshot(live);
    final header = File(r.snapshot!.snapshotPath).readAsBytesSync().sublist(0, 100);
    expect(header[18], 1);
    expect(header[19], 1);
    final dir = Directory(r.snapshot!.transactionDirectory);
    expect(dir.listSync().any((e) => e.path.endsWith('-wal') || e.path.endsWith('-shm')), isFalse);
  });

  test('independence: later live changes and a closed live database do not affect it', () async {
    final before = _rows(livePath);
    final r = await newEngine().createSnapshot(live);
    final s = r.snapshot!;
    live.raw.execute("DELETE FROM memories WHERE id LIKE 'wal%'");
    live.raw.execute('PRAGMA wal_checkpoint(TRUNCATE)');
    insert('later', 'L');
    expect(_digest(File(s.snapshotPath)), s.sha256);
    expect(_rows(s.snapshotPath), before);
    live.close();
    expect((await newEngine().verifySnapshot(s)).isValid, isTrue);
    expect(_rows(s.snapshotPath), before);
  });

  test('the live database stays unchanged, open and writable', () async {
    final mainBefore = File(livePath).readAsBytesSync();
    final rowsBefore = _rows(livePath);
    final listing = liveDir.listSync().map((e) => e.path).toList()..sort();
    final r = await newEngine().createSnapshot(live);
    expect(r.isSuccess, isTrue, reason: r.message);
    expect(File(livePath).readAsBytesSync(), mainBefore);
    expect(_rows(livePath), rowsBefore);
    expect(liveDir.listSync().map((e) => e.path).toList()..sort(), listing);
    expect(live.isOpen, isTrue);
    expect(live.path, livePath);
    insert('after', 'A');
    expect(live.raw.select("SELECT COUNT(*) AS n FROM memories WHERE id = 'after'").first['n'], 1);
  });

  test('the active database path is not switched (BrainStorage keeps its instance)', () async {
    final storage = BrainStorage(
        provider: InternalBrainLocationProvider(baseDirectory: () async => root));
    // Same file as `live`; BrainStorage opens its own shared connection.
    await storage.initialize();
    final db = storage.database;
    final pathBefore = storage.status.databasePath;
    final r = await newEngine().createSnapshot(db);
    expect(r.isSuccess, isTrue, reason: r.message);
    expect(storage.status.databasePath, pathBefore);
    expect(identical(storage.database, db), isTrue);
    expect(db.isOpen, isTrue);
    expect(db.path, pathBefore);
    storage.close();
  });

  test('every snapshot gets its own transaction directory and never overwrites another', () async {
    final e = newEngine();
    final results = [for (var i = 0; i < 4; i++) await e.createSnapshot(live)];
    expect(results.every((r) => r.isSuccess), isTrue);
    final ids = results.map((r) => r.snapshot!.transactionId).toSet();
    expect(ids.length, 4);
    for (final r in results) {
      expect(_digest(File(r.snapshot!.snapshotPath)), r.snapshot!.sha256);
    }
    insert('later', 'L');
    final fifth = await e.createSnapshot(live);
    expect(_digest(File(results.first.snapshot!.snapshotPath)), results.first.snapshot!.sha256);
    expect(_rows(fifth.snapshot!.snapshotPath), isNot(_rows(results.first.snapshot!.snapshotPath)));
  });

  test("a collision with another transaction's directory is refused and nothing is deleted", () async {
    final first = (await newEngine().createSnapshot(live)).snapshot!;
    final digest = _digest(File(first.snapshotPath));
    final dup = newEngine(makeDir: (_) async => Directory(first.transactionDirectory));
    final r = await dup.createSnapshot(live);
    expect(r.isSuccess, isFalse);
    expect(r.code, LiveSnapshotCode.transactionCollision);
    expect(r.failedTransactionCleaned, isFalse);
    expect(_digest(File(first.snapshotPath)), digest);
    expect((await newEngine().verifySnapshot(first)).isValid, isTrue);
  });

  test('a transaction directory outside the root, without prefix, or a link is refused', () async {
    final outside = Directory('${root.path}/elsewhere')..createSync();
    File('${outside.path}/keep').writeAsStringSync('x');
    var r = await newEngine(makeDir: (_) async => outside).createSnapshot(live);
    expect(r.code, LiveSnapshotCode.unsafeSnapshotLocation);
    expect(File('${outside.path}/keep').existsSync(), isTrue);

    final noPrefix = Directory('${snapshotRoot.path}/notxn')..createSync(recursive: true);
    r = await newEngine(makeDir: (_) async => noPrefix).createSnapshot(live);
    expect(r.code, LiveSnapshotCode.unsafeSnapshotLocation);
    expect(noPrefix.existsSync(), isTrue);

    final link = Link('${snapshotRoot.path}/${kTransactionPrefix}link')..createSync(outside.path);
    r = await newEngine(makeDir: (_) async => Directory(link.path)).createSnapshot(live);
    expect(r.code, LiveSnapshotCode.unsafeSnapshotLocation);
    expect(File('${outside.path}/keep').existsSync(), isTrue);
  });

  test('a snapshot root equal to, inside or containing the live or staging directory is refused', () async {
    final before = liveDir.listSync(recursive: true).map((e) => e.path).toList()..sort();
    for (final bad in [
      liveDir,
      Directory('${liveDir.path}/snaps'),
      root,
      Directory('${stagingRoot.path}/snaps'),
      stagingRoot,
    ]) {
      final r = await newEngine(snapshots: bad).createSnapshot(live);
      expect(r.isSuccess, isFalse, reason: bad.path);
      expect(r.code, LiveSnapshotCode.unsafeSnapshotLocation, reason: bad.path);
    }
    expect(liveDir.listSync(recursive: true).map((e) => e.path).toList()..sort(), before);
    expect(Directory('${liveDir.path}/snaps').existsSync(), isFalse);
  });

  test('a snapshot root that is a symbolic link into the live directory is refused', () async {
    final link = Link('${root.path}/linkroot')..createSync(liveDir.path);
    final before = liveDir.listSync(recursive: true).map((e) => e.path).toList()..sort();
    final r = await newEngine(snapshots: Directory(link.path)).createSnapshot(live);
    expect(r.code, LiveSnapshotCode.unsafeSnapshotLocation);
    expect(liveDir.listSync(recursive: true).map((e) => e.path).toList()..sort(), before);
  });

  test('a live database outside the expected live directory is refused', () async {
    final other = Directory('${root.path}/other-brain')..createSync();
    final r = await newEngine(liveDirectory: other).createSnapshot(live);
    expect(r.code, LiveSnapshotCode.unsafeSnapshotLocation);
    expect(snapshotRoot.existsSync(), isFalse);
  });

  test('in-memory and closed live databases are refused', () async {
    final mem = BrainDatabase.openInMemory();
    var r = await newEngine().createSnapshot(mem);
    expect(r.code, LiveSnapshotCode.liveDatabaseUnavailable);
    mem.close();
    final closed = BrainDatabase.openFile('${liveDir.path}/closed.db')..close();
    r = await newEngine().createSnapshot(closed);
    expect(r.code, LiveSnapshotCode.liveDatabaseUnavailable);
    expect(snapshotRoot.existsSync(), isFalse);
  });

  test('invalid staging session ids are refused and nothing is created', () async {
    for (final bad in ['../etc', 'a/b', '', 'a b', 'x' * 65, '..']) {
      final r = await newEngine().createSnapshot(live, stagingSessionId: bad);
      expect(r.code, LiveSnapshotCode.invalidSessionId, reason: bad);
    }
    expect(snapshotRoot.existsSync(), isFalse);
  });

  test('an open transaction on the live connection is reported and leaves nothing behind', () async {
    final ok = (await newEngine().createSnapshot(live)).snapshot!;
    live.raw.execute('BEGIN');
    final r = await newEngine().createSnapshot(live);
    live.raw.execute('ROLLBACK');
    expect(r.isSuccess, isFalse);
    expect(r.code, LiveSnapshotCode.liveDatabaseBusy);
    expect(r.failedTransactionCleaned, isTrue);
    final dirs = snapshotRoot.listSync().map((e) => e.path.split(Platform.pathSeparator).last).toList();
    expect(dirs, ['$kTransactionPrefix${ok.transactionId}']);
  });

  test('find, list and verify: valid snapshots are found, malformed ids are not', () async {
    final e = newEngine();
    final a = (await e.createSnapshot(live)).snapshot!;
    final b = (await e.createSnapshot(live)).snapshot!;
    Directory('${snapshotRoot.path}/txn-junk').createSync();
    Directory('${snapshotRoot.path}/txn-nometa').createSync();
    File('${snapshotRoot.path}/stray.txt').writeAsStringSync('x');
    for (final bad in ['../x', '', 'a/b', 'nope', 'x' * 65]) {
      expect(await e.findSnapshot(bad), isNull, reason: bad);
    }
    expect((await e.findSnapshot(a.transactionId))!.sha256, a.sha256);
    expect((await e.listSnapshots()).map((s) => s.transactionId), [a.transactionId, b.transactionId]);
    expect((await e.verifySnapshot(a)).isValid, isTrue);
  });

  test('verifySnapshot detects a modified, truncated, missing or linked snapshot', () async {
    final e = newEngine();
    final a = (await e.createSnapshot(live)).snapshot!;
    final f = File(a.snapshotPath);
    final original = f.readAsBytesSync();

    final flipped = List<int>.from(original)..[200] ^= 1;
    f.writeAsBytesSync(flipped);
    expect((await e.verifySnapshot(a)).code, LiveSnapshotCode.snapshotModified);

    f.writeAsBytesSync(original.sublist(0, original.length - 10));
    expect((await e.verifySnapshot(a)).code, LiveSnapshotCode.snapshotModified);
    expect(await e.findSnapshot(a.transactionId), isNull);

    f.deleteSync();
    expect((await e.verifySnapshot(a)).code, LiveSnapshotCode.snapshotNotFound);

    final b = (await e.createSnapshot(live)).snapshot!;
    Link(a.snapshotPath).createSync(b.snapshotPath);
    expect((await e.verifySnapshot(a)).isValid, isFalse);
    expect(await e.findSnapshot(a.transactionId), isNull);
  });

  test('a record that points outside its own transaction directory is refused', () async {
    final e = newEngine();
    final a = (await e.createSnapshot(live)).snapshot!;
    final b = (await e.createSnapshot(live)).snapshot!;
    final other = LiveDatabaseSnapshot(
      transactionId: a.transactionId,
      transactionDirectory: a.transactionDirectory,
      snapshotPath: b.snapshotPath,
      metadataPath: a.metadataPath,
      sizeBytes: a.sizeBytes,
      sha256: a.sha256,
      schemaVersion: a.schemaVersion,
      sqliteVersion: a.sqliteVersion,
      createdAt: a.createdAt,
      liveDatabaseFileName: a.liveDatabaseFileName,
      stagingSessionId: null,
    );
    expect((await e.verifySnapshot(other)).code, LiveSnapshotCode.unsafeSnapshotLocation);
    final bad = LiveDatabaseSnapshot(
      transactionId: '../x',
      transactionDirectory: a.transactionDirectory,
      snapshotPath: a.snapshotPath,
      metadataPath: a.metadataPath,
      sizeBytes: a.sizeBytes,
      sha256: a.sha256,
      schemaVersion: a.schemaVersion,
      sqliteVersion: a.sqliteVersion,
      createdAt: a.createdAt,
      liveDatabaseFileName: a.liveDatabaseFileName,
      stagingSessionId: null,
    );
    expect((await e.verifySnapshot(bad)).code, LiveSnapshotCode.invalidTransactionId);
  });

  test('tampered metadata is not accepted', () async {
    final e = newEngine();
    final a = (await e.createSnapshot(live)).snapshot!;
    final meta = File(a.metadataPath);
    final good = meta.readAsStringSync();
    final mutations = <void Function(Map<String, dynamic>)>[
      (j) => j['verified'] = false,
      (j) => j['activated'] = true,
      (j) => j['sha256'] = 'zz',
      (j) => j['snapshotFile'] = '../x.sqlite',
      (j) => j['stagingSessionId'] = '../x',
      (j) => j['integrityCheck'] = 'bad',
      (j) => j['transactionId'] = 'someoneElse',
    ];
    for (final m in mutations) {
      final j = jsonDecode(good) as Map<String, dynamic>;
      m(j);
      meta.writeAsStringSync(jsonEncode(j));
      expect(await e.findSnapshot(a.transactionId), isNull);
    }
    meta.writeAsStringSync('{not json');
    expect(await e.findSnapshot(a.transactionId), isNull);
    meta.writeAsStringSync(good);
    expect(await e.findSnapshot(a.transactionId), isNotNull);
  });

  test('metadata and results contain no record content', () async {
    final a = (await newEngine().createSnapshot(live, stagingSessionId: 'sess1')).snapshot!;
    final text = File(a.metadataPath).readAsStringSync() + jsonEncode(a.toJson());
    expect(text.contains('SECRET'), isFalse);
    expect(text.contains('wal0'), isFalse);
  });

  test('find, list and verify never modify a snapshot', () async {
    final e = newEngine();
    final a = (await e.createSnapshot(live)).snapshot!;
    final before = [_digest(File(a.snapshotPath)), _digest(File(a.metadataPath))];
    await e.verifySnapshot(a);
    await e.findSnapshot(a.transactionId);
    await e.listSnapshots();
    expect([_digest(File(a.snapshotPath)), _digest(File(a.metadataPath))], before);
  });

  test('a retained snapshot is found again by a new engine instance', () async {
    final a = (await newEngine().createSnapshot(live)).snapshot!;
    final again = await newEngine().findSnapshot(a.transactionId);
    expect(again, isNotNull);
    expect(again!.sha256, a.sha256);
    expect(again.sizeBytes, a.sizeBytes);
    expect(again.schemaVersion, a.schemaVersion);
  });
}
