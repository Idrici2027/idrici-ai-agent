import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_journal.dart';
import 'package:idrici_ai/backup/backup_activation_journal_store.dart';
import 'package:idrici_ai/backup/backup_live_fingerprint_verifier.dart';
import 'package:idrici_ai/backup/backup_live_snapshot.dart'
    show kLiveSnapshotFileName, kTransactionPrefix;
import 'package:idrici_ai/backup/backup_restore_transaction.dart';

// Part 3C3-B3-A — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The tests use a hand-written restore record and a plain file standing in for
// the live database: the verifier only reads the file (size + SHA-256), so no
// SQLite is needed. Nothing here activates, repairs or rolls back anything.

const _t0 = '2026-03-04T05:06:07.089Z';
const _t1 = '2026-03-04T05:06:08.000Z';
const _t2 = '2026-03-04T05:06:09Z';
const _id = 'txn1';

final List<int> _expectedBytes = utf8.encode('STAGED-DATABASE-CONTENT');
final String _expectedSha = sha256.convert(_expectedBytes).toString();

String _shaOf(List<int> b) => sha256.convert(b).toString();

void main() {
  late Directory root;
  late Directory snapshotRoot;
  late Directory liveDir;
  late File liveFile;
  late ActivationJournalStore store;

  File journalFile() => File(
      '${snapshotRoot.path}/$kTransactionPrefix$_id/$kActivationJournalFileName');

  LiveDatabaseFingerprintVerifier newVerifier() =>
      LiveDatabaseFingerprintVerifier(
        journals: store,
        liveDatabasePath: liveFile.path,
        clock: () => DateTime.utc(2026, 3, 4, 5, 6, 20),
      );

  Map<String, dynamic> journalJson() =>
      jsonDecode(journalFile().readAsStringSync()) as Map<String, dynamic>;

  /// Creates the journal and moves it to `activationStarted` with the
  /// expected fingerprint (size defaults to the expected content length).
  Future<void> startActivation({int? size, bool withSize = true}) async {
    final created = await store.create(_id, createdAt: _t0);
    expect(created.isOk, isTrue, reason: '${created.code}');
    final started = await store.advance(
        _id, ActivationJournalState.activationStarted,
        at: _t1,
        expectedLiveSizeBytes:
            withSize ? (size ?? _expectedBytes.length) : null);
    expect(started.isOk, isTrue, reason: '${started.code}');
  }

  List<String> liveDirNames() =>
      liveDir.listSync().map((e) => e.path).toList()..sort();

  setUp(() {
    root = Directory.systemTemp.createTempSync('idrici_livefp_');
    snapshotRoot = Directory('${root.path}/brain_restore_transactions')
      ..createSync();
    Directory('${snapshotRoot.path}/$kTransactionPrefix$_id').createSync();
    liveDir = Directory('${root.path}/brain')..createSync();
    liveFile = File('${liveDir.path}/idrici_brain.sqlite');

    final record = RestoreTransactionRecord(
      transactionId: _id,
      stagingSessionId: 'session1',
      createdAt: _t0,
      activeDatabaseFileName: 'idrici_brain.sqlite',
      activeDatabaseSchemaVersion: 2,
      snapshotFileName: kLiveSnapshotFileName,
      snapshotSha256: 'a' * 64,
      snapshotSizeBytes: 10,
      snapshotVerification: RestoreVerificationStatus.verified,
      stagedDatabaseSha256: _expectedSha,
      stagedSchemaVersion: 2,
      stagedVerification: RestoreVerificationStatus.verified,
      preparation: RestorePreparationStatus.prepared,
    );
    expect(record.problem, isNull);
    File('${snapshotRoot.path}/$kTransactionPrefix$_id/$kTransactionRecordFileName')
        .writeAsStringSync(jsonEncode(record.toJson()));
    store = ActivationJournalStore(
        transactions: RestoreTransactionStore(root: snapshotRoot));
  });

  tearDown(() => root.deleteSync(recursive: true));

  group('verification outcomes', () {
    test('success: live file matches the expected fingerprint', () async {
      await startActivation();
      liveFile.writeAsBytesSync(_expectedBytes);
      final before = journalFile().readAsStringSync();

      final r = await newVerifier().verify(_id);

      expect(r.isRecorded, isTrue, reason: '${r.code}');
      expect(r.matched, isTrue);
      expect(r.detectedProblem, isFalse);
      expect(r.executedActivationOrRollback, isFalse);
      expect(r.check!.status, ActivationLiveCheckStatus.matched);
      expect(r.check!.actualSha256, _expectedSha);
      expect(r.check!.actualSizeBytes, _expectedBytes.length);

      // Recorded in the existing journal file.
      final j = journalJson();
      expect(j['liveCheck']['status'], 'matched');
      expect(j['liveCheck']['checkedAt'], '2026-03-04T05:06:20.000Z');
      expect(journalFile().readAsStringSync(), isNot(before));
      final read = await store.read(_id);
      expect(read.journal!.liveCheck!.status, ActivationLiveCheckStatus.matched);
    });

    test('success keeps state, history and timestamps; live file untouched',
        () async {
      await startActivation();
      liveFile.writeAsBytesSync(_expectedBytes);
      final namesBefore = liveDirNames();
      final stateBefore = (await store.read(_id)).journal!;

      await newVerifier().verify(_id);

      final after = (await store.read(_id)).journal!;
      expect(after.state, ActivationJournalState.activationStarted);
      expect(after.previousState, ActivationJournalState.prepared);
      expect(after.updatedAt, stateBefore.updatedAt);
      expect(jsonEncode(after.history.map((e) => e.toJson()).toList()),
          jsonEncode(stateBefore.history.map((e) => e.toJson()).toList()));
      expect(after.expectedLiveFingerprint,
          stateBefore.expectedLiveFingerprint);
      expect(after.snapshotSha256, stateBefore.snapshotSha256);
      expect(liveFile.readAsBytesSync(), _expectedBytes);
      expect(liveDirNames(), namesBefore);
      expect(journalFile().existsSync(), isTrue);
      expect(File('${journalFile().path}$kActivationJournalTempSuffix')
          .existsSync(), isFalse);
    });

    test('also verifies an activated journal and keeps that state', () async {
      await startActivation();
      await store.advance(_id, ActivationJournalState.activated, at: _t2);
      liveFile.writeAsBytesSync(_expectedBytes);
      final r = await newVerifier().verify(_id);
      expect(r.matched, isTrue, reason: '${r.code}');
      expect((await store.read(_id)).journal!.state,
          ActivationJournalState.activated);
    });

    test('missing live file is detected and recorded', () async {
      await startActivation();
      expect(liveFile.existsSync(), isFalse);

      final r = await newVerifier().verify(_id);

      expect(r.isRecorded, isTrue, reason: '${r.code}');
      expect(r.matched, isFalse);
      expect(r.detectedProblem, isTrue);
      expect(r.check!.status, ActivationLiveCheckStatus.missing);
      expect(r.check!.actualSha256, isNull);
      expect(r.check!.actualSizeBytes, isNull);
      expect(journalJson()['liveCheck']['status'], 'missing');
      expect(liveFile.existsSync(), isFalse, reason: 'nothing is recreated');
      expect((await store.read(_id)).journal!.state,
          ActivationJournalState.activationStarted);
    });

    test('same size but different content: sha256 mismatch', () async {
      await startActivation();
      final other = List<int>.of(_expectedBytes)..[0] ^= 0x01;
      liveFile.writeAsBytesSync(other);

      final r = await newVerifier().verify(_id);

      expect(r.detectedProblem, isTrue);
      expect(r.check!.status, ActivationLiveCheckStatus.sha256Mismatch);
      expect(r.check!.actualSizeBytes, _expectedBytes.length);
      expect(r.check!.actualSha256, _shaOf(other));
      expect(r.check!.actualSha256, isNot(_expectedSha));
      expect(journalJson()['liveCheck']['status'], 'sha256Mismatch');
      expect(liveFile.readAsBytesSync(), other, reason: 'never modified');
    });

    test('different size: size mismatch (digest not computed)', () async {
      await startActivation();
      final longer = [..._expectedBytes, 0];
      liveFile.writeAsBytesSync(longer);

      final r = await newVerifier().verify(_id);

      expect(r.detectedProblem, isTrue);
      expect(r.check!.status, ActivationLiveCheckStatus.sizeMismatch);
      expect(r.check!.actualSizeBytes, longer.length);
      expect(r.check!.actualSha256, isNull);
      expect(journalJson()['liveCheck']['status'], 'sizeMismatch');
      expect(liveFile.readAsBytesSync(), longer);
    });

    test('a directory at the live path is not a regular file', () async {
      await startActivation();
      Directory(liveFile.path).createSync();
      final r = await newVerifier().verify(_id);
      expect(r.check!.status, ActivationLiveCheckStatus.notRegularFile);
      expect(Directory(liveFile.path).existsSync(), isTrue);
    });

    test('a journal without an expected fingerprint is reported, not guessed',
        () async {
      await startActivation(withSize: false);
      liveFile.writeAsBytesSync(_expectedBytes);
      final r = await newVerifier().verify(_id);
      expect(r.isRecorded, isTrue, reason: '${r.code}');
      expect(r.matched, isFalse);
      expect(r.check!.status,
          ActivationLiveCheckStatus.expectedFingerprintMissing);
    });

    test('a later check replaces the earlier result', () async {
      await startActivation();
      await newVerifier().verify(_id);
      expect((await store.read(_id)).journal!.liveCheck!.status,
          ActivationLiveCheckStatus.missing);
      liveFile.writeAsBytesSync(_expectedBytes);
      final r = await newVerifier().verify(_id);
      expect(r.matched, isTrue);
      expect((await store.read(_id)).journal!.liveCheck!.status,
          ActivationLiveCheckStatus.matched);
    });
  });

  group('refusals', () {
    test('a prepared journal is not verified and nothing is recorded',
        () async {
      await store.create(_id, createdAt: _t0);
      liveFile.writeAsBytesSync(_expectedBytes);
      final before = journalFile().readAsStringSync();
      final r = await newVerifier().verify(_id);
      expect(r.isRecorded, isFalse);
      expect(r.code, ActivationJournalStoreCode.invalidTransition);
      expect(journalFile().readAsStringSync(), before);
    });

    test('a journal past activation (rollback started) is not verified', () async {
      await startActivation();
      await store.advance(_id, ActivationJournalState.verificationFailed,
          at: _t2);
      await store.advance(_id, ActivationJournalState.rollbackStarted,
          at: '2026-03-04T05:06:10Z');
      final r = await newVerifier().verify(_id);
      expect(r.code, ActivationJournalStoreCode.invalidTransition);
    });

    test('missing journal is reported without creating one', () async {
      final r = await newVerifier().verify(_id);
      expect(r.isRecorded, isFalse);
      expect(r.code, ActivationJournalStoreCode.journalNotFound);
      expect(journalFile().existsSync(), isFalse);
    });

    test('unknown transaction id is refused', () async {
      final r = await newVerifier().verify('../evil');
      expect(r.code, ActivationJournalStoreCode.invalidTransactionId);
    });
  });

  group('journal model compatibility', () {
    test('a journal without the new fields serializes exactly as before', () {
      final j = ActivationJournal.create(
              transactionId: _id,
              stagingSessionId: 'session1',
              snapshotSha256: 'a' * 64,
              stagedDatabaseSha256: _expectedSha,
              createdAt: _t0)
          .journal!;
      final json = j.toJson();
      expect(json.containsKey('expectedLiveFingerprint'), isFalse);
      expect(json.containsKey('liveCheck'), isFalse);
      expect(json.length, 11);
      final back = ActivationJournal.fromJsonString(j.toJsonString());
      expect(back.isOk, isTrue);
      expect(back.journal!.toJsonString(), j.toJsonString());
    });

    test('the fingerprint can only be set when activation starts', () {
      final j = ActivationJournal.create(
              transactionId: _id,
              stagingSessionId: 'session1',
              snapshotSha256: 'a' * 64,
              stagedDatabaseSha256: _expectedSha,
              createdAt: _t0)
          .journal!;
      final started = j.advance(ActivationJournalState.activationStarted,
          at: _t1, expectedLiveSizeBytes: 12);
      expect(started.isOk, isTrue);
      expect(started.journal!.expectedLiveFingerprint,
          ActivationLiveFingerprint(sha256: _expectedSha, sizeBytes: 12));
      final done = started.journal!
          .advance(ActivationJournalState.activated, at: _t2);
      expect(done.journal!.expectedLiveFingerprint,
          started.journal!.expectedLiveFingerprint);
      final bad = started.journal!.advance(ActivationJournalState.activated,
          at: _t2, expectedLiveSizeBytes: 12);
      expect(bad.problem, ActivationJournalProblem.invalidMetadata);
      final negative = j.advance(ActivationJournalState.activationStarted,
          at: _t1, expectedLiveSizeBytes: -1);
      expect(negative.problem, ActivationJournalProblem.invalidMetadata);
    });

    test('a live check that contradicts the fingerprint is refused', () {
      final started = ActivationJournal.create(
              transactionId: _id,
              stagingSessionId: 'session1',
              snapshotSha256: 'a' * 64,
              stagedDatabaseSha256: _expectedSha,
              createdAt: _t0)
          .journal!
          .advance(ActivationJournalState.activationStarted,
              at: _t1, expectedLiveSizeBytes: 12)
          .journal!;
      final lying = started.withLiveCheck(ActivationLiveCheck(
          status: ActivationLiveCheckStatus.matched,
          checkedAt: _t2,
          actualSha256: 'b' * 64,
          actualSizeBytes: 12));
      expect(lying.problem, ActivationJournalProblem.invalidMetadata);
      final early = started.withLiveCheck(const ActivationLiveCheck(
          status: ActivationLiveCheckStatus.missing,
          checkedAt: '2026-03-04T05:06:07Z'));
      expect(early.problem, ActivationJournalProblem.timestampOrder);
    });

    test('unknown keys inside the new fields are malformed', () {
      final started = ActivationJournal.create(
              transactionId: _id,
              stagingSessionId: 'session1',
              snapshotSha256: 'a' * 64,
              stagedDatabaseSha256: _expectedSha,
              createdAt: _t0)
          .journal!
          .advance(ActivationJournalState.activationStarted,
              at: _t1, expectedLiveSizeBytes: 12)
          .journal!;
      final json = jsonDecode(started.toJsonString()) as Map<String, dynamic>;
      (json['expectedLiveFingerprint'] as Map<String, dynamic>)['path'] = 'x';
      expect(ActivationJournal.fromJson(json).problem,
          ActivationJournalProblem.malformed);
    });
  });
}
