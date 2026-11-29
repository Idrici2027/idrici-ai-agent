import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_swap_engine.dart';

// Part 3C3-B3-B — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// Focused tests of SwapCopyEngine.copyStagedToPending. They use a temporary
// directory only; no database is opened, and the "live" file is plain bytes
// that every test proves unchanged.

const _txn = 'txn_1-A';
const _liveName = 'idrici_brain.db';
const _stagedName = 'brain-staged.sqlite';
final _stagedBytes = List<int>.generate(4096, (i) => (i * 7 + 3) % 251);
final _liveBytes = List<int>.generate(2048, (i) => (i * 13 + 1) % 241);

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

  PreparedSwapPlan plan({String? sha, int? size}) {
    final stagedSha = sha ?? _hex(_stagedBytes);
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
      stagedDatabaseSizeBytes: size ?? _stagedBytes.length,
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

  /// The live database and the staged source are exactly as created, and no
  /// retired file exists.
  void expectLiveAndSourceUntouched() {
    expect(File(livePath).readAsBytesSync(), _liveBytes);
    expect(File(stagedPath).readAsBytesSync(), _stagedBytes);
    expect(File(retiredPath).existsSync(), isFalse);
    final names = liveDir.listSync().map((e) => e.path.split('/').last).toSet();
    expect(names.difference({_liveName, pendingName}), isEmpty);
  }
}

void main() {
  late _Fixture fx;

  setUp(() {
    final root = Directory.systemTemp.createTempSync('swap_copy_test_');
    final live = Directory('${root.path}/live')..createSync();
    final staged = Directory('${root.path}/staged')..createSync();
    fx = _Fixture(root, live, staged);
    File(fx.livePath).writeAsBytesSync(_liveBytes);
    File(fx.stagedPath).writeAsBytesSync(_stagedBytes);
  });

  tearDown(() {
    if (fx.root.existsSync()) fx.root.deleteSync(recursive: true);
  });

  test('success: pending is an exact verified copy; live is untouched',
      () async {
    final r = await const SwapCopyEngine().copyStagedToPending(fx.plan());
    expect(r.code, SwapCopyCode.success);
    expect(r.isSuccess, isTrue);
    expect(r.pendingCreated, isTrue);
    expect(r.pendingRemoved, isFalse);
    expect(r.copiedBytes, _stagedBytes.length);
    expect(r.liveDatabaseTouched, isFalse);
    expect(r.activated, isFalse);
    expect(File(fx.pendingPath).readAsBytesSync(), _stagedBytes);
    fx.expectLiveAndSourceUntouched();
  });

  test('hash mismatch: same size, wrong digest -> failure, pending removed',
      () async {
    final r = await const SwapCopyEngine()
        .copyStagedToPending(fx.plan(sha: 'c' * 64));
    expect(r.code, SwapCopyCode.hashMismatch);
    expect(r.isSuccess, isFalse);
    expect(r.pendingCreated, isTrue);
    expect(r.pendingRemoved, isTrue);
    expect(r.pendingCleanupFailed, isFalse);
    expect(File(fx.pendingPath).existsSync(), isFalse);
    fx.expectLiveAndSourceUntouched();
  });

  test('size mismatch: wrong planned size -> failure, pending removed',
      () async {
    final r = await const SwapCopyEngine()
        .copyStagedToPending(fx.plan(size: _stagedBytes.length + 1));
    expect(r.code, SwapCopyCode.sizeMismatch);
    expect(r.pendingRemoved, isTrue);
    expect(File(fx.pendingPath).existsSync(), isFalse);
    fx.expectLiveAndSourceUntouched();
  });

  test('existing pending file is rejected, never overwritten or deleted',
      () async {
    final precious = [1, 2, 3, 4, 5];
    File(fx.pendingPath).writeAsBytesSync(precious);
    final r = await const SwapCopyEngine().copyStagedToPending(fx.plan());
    expect(r.code, SwapCopyCode.pendingAlreadyExists);
    expect(r.pendingCreated, isFalse);
    expect(r.pendingRemoved, isFalse);
    expect(File(fx.pendingPath).readAsBytesSync(), precious);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
    expect(File(fx.stagedPath).readAsBytesSync(), _stagedBytes);
  });

  test('existing pending DIRECTORY is rejected and left in place', () async {
    Directory(fx.pendingPath).createSync();
    final r = await const SwapCopyEngine().copyStagedToPending(fx.plan());
    expect(r.code, SwapCopyCode.pendingAlreadyExists);
    expect(r.pendingRemoved, isFalse);
    expect(Directory(fx.pendingPath).existsSync(), isTrue);
    expect(File(fx.livePath).readAsBytesSync(), _liveBytes);
  });

  test('copy failure mid-write: only the incomplete pending file is removed',
      () async {
    final engine = SwapCopyEngine(copyBytes: (source, target) async {
      await target.writeAsBytes(_stagedBytes.sublist(0, 100));
      throw const FileSystemException('simulated disk failure');
    });
    final r = await engine.copyStagedToPending(fx.plan());
    expect(r.code, SwapCopyCode.copyFailed);
    expect(r.pendingCreated, isTrue);
    expect(r.pendingRemoved, isTrue);
    expect(r.pendingCleanupFailed, isFalse);
    expect(File(fx.pendingPath).existsSync(), isFalse);
    fx.expectLiveAndSourceUntouched();
  });
}
