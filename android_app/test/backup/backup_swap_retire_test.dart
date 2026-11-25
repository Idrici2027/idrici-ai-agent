import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_swap_engine.dart';

// Part 3C3-B4 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// Focused tests of SwapRetireEngine.retireLiveDatabase. Temporary directory
// only; the files are plain bytes, no database is opened.

const _txn = 'txn_1-A';
const _liveName = 'idrici_brain.db';
const _stagedName = 'brain-staged.sqlite';
final _stagedBytes = List<int>.generate(4096, (i) => (i * 7 + 3) % 251);
final _liveBytes = List<int>.generate(2048, (i) => (i * 13 + 1) % 241);
final _pendingBytes = List<int>.generate(4096, (i) => (i * 5 + 9) % 251);

String _hex(List<int> b) => sha256.convert(b).toString();

class _Fixture {
  _Fixture(this.root, this.liveDir, this.stagedDir);
  final Directory root;
  final Directory liveDir;
  final Directory stagedDir;

  String get livePath => '${liveDir.path}/$_liveName';
  String get stagedPath => '${stagedDir.path}/$_stagedName';
  String get pendingName => '$_liveName.restore-$_txn.pending';
  String get retiredName => '$_liveName.restore-$_txn.retired';
  String get pendingPath => '${liveDir.path}/$pendingName';
  String get retiredPath => '${liveDir.path}/$retiredName';

  PreparedSwapPlan plan() {
    final stagedSha = _hex(_stagedBytes);
    final r = ActivationReadiness.create(
      transactionId: _txn,
      stagingSessionId: 'session-1',
      activeDatabaseFileName: _liveName,
      snapshotSha256: 'a' * 64,
      activeSchemaVersion: 2,
      stagedSchemaVersion: 2,
      stagedDatabaseSha256: stagedSha,
      snapshotVerification: ActivationVerificationStatus.verified,
      stagedVerification: ActivationVerificationStatus.verified,
      status: ActivationReadinessStatus.ready,
    );
    expect(r.problem, isNull);
    return PreparedSwapPlan(
      transactionId: _txn,
      stagingSessionId: 'session-1',
      activeDatabaseFileName: _liveName,
      activeSchemaVersion: 2,
      liveDatabasePath: livePath,
      stagedDatabasePath: stagedPath,
      stagedDatabaseSha256: stagedSha,
      stagedDatabaseSizeBytes: _stagedBytes.length,
      stagedSchemaVersion: 2,
      snapshotPath: '${root.path}/txn/live-snapshot.sqlite',
      snapshotSha256: 'a' * 64,
      pendingFileName: pendingName,
      pendingPath: pendingPath,
      retiredFileName: retiredName,
      retiredPath: retiredPath,
      readiness: r.readiness!,
    );
  }

  /// Staged and pending files are exactly as created.
  void expectOthersUntouched() {
    expect(File(stagedPath).readAsBytesSync(), _stagedBytes);
    expect(File(pendingPath).readAsBytesSync(), _pendingBytes);
  }
}

void main() {
  late _Fixture fx;

  setUp(() {
    final root = Directory.systemTemp.createTempSync('swap_retire_test_');
    final live = Directory('${root.path}/live')..createSync();
    final staged = Directory('${root.path}/staged')..createSync();
    fx = _Fixture(root, live, staged);
    File(fx.livePath).writeAsBytesSync(_liveBytes);
    File(fx.stagedPath).writeAsBytesSync(_stagedBytes);
    File(fx.pendingPath).writeAsBytesSync(_pendingBytes);
  });

  tearDown(() {
    if (fx.root.existsSync()) fx.root.deleteSync(recursive: true);
  });

  test('success: live moved to retired, verified; pending/staged untouched',
      () async {
    final r = await const SwapRetireEngine().retireLiveDatabase(fx.plan());
    expect(r.code, SwapRetireCode.success);
    expect(r.isSuccess, isTrue);
    expect(r.moved, isTrue);
    expect(r.liveRestored, isFalse);
    expect(r.liveMissing, isTrue); // live name is free after the move
    expect(r.retiredBytes, _liveBytes.length);
    expect(r.retiredSha256, _hex(_liveBytes));
    expect(r.activated, isFalse);
    expect(File(fx.retiredPath).readAsBytesSync(), _liveBytes);
    expect(File(fx.livePath).existsSync(), isFalse);
    fx.expectOthersUntouched();
  });

  test('existing retired file is rejected, never overwritten or deleted',
      () async {
    final precious = [9, 8, 7, 6];
    File(fx.retiredPath).writeAsBytesSync(precious);
    final r = await const SwapRetireEngine().retireLiveDatabase(fx.plan());
    expect(r.code, SwapRetireCode.retiredAlreadyExists);
    expect(r.moved, isFalse);
    expect(File(fx.retiredPath).readAsBytesSync(), precious);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    fx.expectOthersUntouched();
  });

  test('existing retired DIRECTORY is rejected and left in place', () async {
    Directory(fx.retiredPath).createSync();
    final r = await const SwapRetireEngine().retireLiveDatabase(fx.plan());
    expect(r.code, SwapRetireCode.retiredAlreadyExists);
    expect(Directory(fx.retiredPath).existsSync(), isTrue);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
  });

  test('hash mismatch after move: file renamed back, live preserved',
      () async {
    final engine = SwapRetireEngine(moveFile: (from, to) async {
      await File(from).rename(to);
      // Same size, different content: simulates silent corruption.
      File(to).writeAsBytesSync(List<int>.filled(_liveBytes.length, 0x5a));
    });
    final r = await engine.retireLiveDatabase(fx.plan());
    expect(r.code, SwapRetireCode.hashMismatch);
    expect(r.isSuccess, isFalse);
    expect(r.moved, isTrue);
    expect(r.liveRestored, isTrue);
    expect(r.liveMissing, isFalse);
    expect(File(fx.livePath).existsSync(), isTrue);
    expect(File(fx.retiredPath).existsSync(), isFalse);
    fx.expectOthersUntouched();
  });

  test('size mismatch after move: reported, file renamed back', () async {
    final engine = SwapRetireEngine(moveFile: (from, to) async {
      await File(from).rename(to);
      File(to).writeAsBytesSync([1, 2, 3]);
    });
    final r = await engine.retireLiveDatabase(fx.plan());
    expect(r.code, SwapRetireCode.sizeMismatch);
    expect(r.liveRestored, isTrue);
    expect(File(fx.livePath).existsSync(), isTrue);
    expect(File(fx.retiredPath).existsSync(), isFalse);
  });

  test('filesystem failure on move: original live database preserved',
      () async {
    final engine = SwapRetireEngine(moveFile: (from, to) async {
      throw const FileSystemException('simulated rename failure');
    });
    final r = await engine.retireLiveDatabase(fx.plan());
    expect(r.code, SwapRetireCode.moveFailed);
    expect(r.isSuccess, isFalse);
    expect(r.moved, isFalse);
    expect(r.liveMissing, isFalse);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(File(fx.retiredPath).existsSync(), isFalse);
    fx.expectOthersUntouched();
  });

  test('missing live database -> failure, nothing created', () async {
    File(fx.livePath).deleteSync();
    final r = await const SwapRetireEngine().retireLiveDatabase(fx.plan());
    expect(r.code, SwapRetireCode.liveDatabaseInvalid);
    expect(File(fx.retiredPath).existsSync(), isFalse);
    fx.expectOthersUntouched();
  });
}
