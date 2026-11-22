import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_readiness.dart';
import 'package:idrici_ai/backup/backup_live_snapshot.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';
import 'package:idrici_ai/backup/backup_staging.dart';

// Part 3C3-B2-1 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The same scenarios run in tools/check_activation_readiness.py (a
// transcription of backup_activation_readiness.dart). Pure tests: no files
// are written, no database is opened.

final _sha1 = 'a' * 64;
final _sha2 = 'b' * 64;
const _ok = ActivationVerificationStatus.verified;

ActivationReadiness _ready() {
  final r = ActivationReadiness.create(
    transactionId: 'txn_1-A',
    stagingSessionId: 'session-1',
    activeDatabaseFileName: 'idrici_brain.db',
    snapshotSha256: _sha1,
    activeSchemaVersion: 2,
    stagedSchemaVersion: 2,
    stagedDatabaseSha256: _sha2,
    snapshotVerification: _ok,
    stagedVerification: _ok,
    status: ActivationReadinessStatus.ready,
  );
  expect(r.problem, isNull);
  return r.readiness!;
}

ActivationReadinessResult _rejected({
  ActivationVerificationStatus snapshot = _ok,
  ActivationVerificationStatus staged = _ok,
  int active = 2,
  int stagedVersion = 2,
  ActivationRejectionReason? reason,
}) =>
    ActivationReadiness.create(
      transactionId: 'txn_1-A',
      stagingSessionId: 'session-1',
      activeDatabaseFileName: 'idrici_brain.db',
      snapshotSha256: _sha1,
      activeSchemaVersion: active,
      stagedSchemaVersion: stagedVersion,
      stagedDatabaseSha256: _sha2,
      snapshotVerification: snapshot,
      stagedVerification: staged,
      status: ActivationReadinessStatus.rejected,
      rejectionReason: reason,
    );

Map<String, dynamic> _json(ActivationReadiness r) =>
    jsonDecode(r.toJsonString()) as Map<String, dynamic>;

void main() {
  group('valid model', () {
    test('a fully verified ready model is valid', () {
      final r = _ready();
      expect(r.isValid, isTrue);
      expect(r.isReady, isTrue);
      expect(r.rejectionReason, isNull);
      expect(r.readinessFormatVersion, 1);
      expect(r.stagedDatabaseFileName, kStagedDatabaseFileName);
      expect(r.snapshotFileName, kLiveSnapshotFileName);
    });

    test('a rejected model with a consistent reason is valid, not ready', () {
      final r = _rejected(
        staged: ActivationVerificationStatus.failed,
        reason: ActivationRejectionReason.stagedVerificationFailed,
      );
      expect(r.problem, isNull);
      expect(r.readiness!.isReady, isFalse);
    });

    test('matchesRestoreRecord compares the shared metadata', () {
      final r = _ready();
      final rec = RestoreTransactionRecord(
        transactionId: 'txn_1-A',
        stagingSessionId: 'session-1',
        createdAt: '2026-03-04T05:06:07Z',
        activeDatabaseFileName: 'idrici_brain.db',
        activeDatabaseSchemaVersion: 2,
        snapshotFileName: kLiveSnapshotFileName,
        snapshotSha256: _sha1,
        snapshotSizeBytes: 10,
        snapshotVerification: RestoreVerificationStatus.verified,
        stagedDatabaseSha256: _sha2,
        stagedSchemaVersion: 2,
        stagedVerification: RestoreVerificationStatus.verified,
        preparation: RestorePreparationStatus.prepared,
      );
      expect(r.matchesRestoreRecord(rec), isTrue);
      final other = ActivationReadiness.create(
        transactionId: 'txn_2',
        stagingSessionId: 'session-1',
        activeDatabaseFileName: 'idrici_brain.db',
        snapshotSha256: _sha1,
        activeSchemaVersion: 2,
        stagedSchemaVersion: 2,
        stagedDatabaseSha256: _sha2,
        snapshotVerification: _ok,
        stagedVerification: _ok,
        status: ActivationReadinessStatus.ready,
      ).readiness!;
      expect(other.matchesRestoreRecord(rec), isFalse);
    });
  });

  group('identifiers and references', () {
    test('invalid transaction id', () {
      for (final id in ['', 'a/b', '..', 'a b', 'x' * 65, 'é']) {
        final r = ActivationReadiness.create(
          transactionId: id,
          stagingSessionId: 'session-1',
          activeDatabaseFileName: 'idrici_brain.db',
          snapshotSha256: _sha1,
          activeSchemaVersion: 2,
          stagedSchemaVersion: 2,
          stagedDatabaseSha256: _sha2,
          snapshotVerification: _ok,
          stagedVerification: _ok,
          status: ActivationReadinessStatus.ready,
        );
        expect(r.problem, ActivationReadinessProblem.invalidTransactionId,
            reason: 'id "$id"');
      }
    });

    test('invalid session id', () {
      final r = ActivationReadiness.create(
        transactionId: 'txn_1-A',
        stagingSessionId: '../x',
        activeDatabaseFileName: 'idrici_brain.db',
        snapshotSha256: _sha1,
        activeSchemaVersion: 2,
        stagedSchemaVersion: 2,
        stagedDatabaseSha256: _sha2,
        snapshotVerification: _ok,
        stagedVerification: _ok,
        status: ActivationReadinessStatus.ready,
      );
      expect(r.problem, ActivationReadinessProblem.invalidSessionId);
    });

    test('invalid references are refused', () {
      for (final name in [
        '',
        '.',
        '..',
        'a/b.db',
        r'a\b.db',
        'a\u0000b',
        kStagedDatabaseFileName,
        kLiveSnapshotFileName,
        'x' * 256,
      ]) {
        final r = ActivationReadiness.create(
          transactionId: 'txn_1-A',
          stagingSessionId: 'session-1',
          activeDatabaseFileName: name,
          snapshotSha256: _sha1,
          activeSchemaVersion: 2,
          stagedSchemaVersion: 2,
          stagedDatabaseSha256: _sha2,
          snapshotVerification: _ok,
          stagedVerification: _ok,
          status: ActivationReadinessStatus.ready,
        );
        expect(r.problem, ActivationReadinessProblem.invalidReference,
            reason: 'name "$name"');
      }
    });

    test('invalid schema version representation and fingerprints', () {
      for (final v in [0, -1]) {
        expect(_rejected(active: v, reason: ActivationRejectionReason.transactionInvalid).problem,
            ActivationReadinessProblem.invalidSchemaVersion);
        expect(_rejected(stagedVersion: v, reason: ActivationRejectionReason.transactionInvalid).problem,
            ActivationReadinessProblem.invalidSchemaVersion);
      }
      for (final bad in ['', 'A' * 64, 'a' * 63, 'a' * 65, 'g' * 64]) {
        final r = ActivationReadiness.create(
          transactionId: 'txn_1-A',
          stagingSessionId: 'session-1',
          activeDatabaseFileName: 'idrici_brain.db',
          snapshotSha256: _sha1,
          activeSchemaVersion: 2,
          stagedSchemaVersion: 2,
          stagedDatabaseSha256: bad,
          snapshotVerification: _ok,
          stagedVerification: _ok,
          status: ActivationReadinessStatus.ready,
        );
        expect(r.problem, ActivationReadinessProblem.invalidFingerprint);
      }
    });
  });

  group('status combinations', () {
    test('ready is refused when a verification is missing or failed', () {
      for (final snap in ActivationVerificationStatus.values) {
        for (final staged in ActivationVerificationStatus.values) {
          final r = ActivationReadiness.create(
            transactionId: 'txn_1-A',
            stagingSessionId: 'session-1',
            activeDatabaseFileName: 'idrici_brain.db',
            snapshotSha256: _sha1,
            activeSchemaVersion: 2,
            stagedSchemaVersion: 2,
            stagedDatabaseSha256: _sha2,
            snapshotVerification: snap,
            stagedVerification: staged,
            status: ActivationReadinessStatus.ready,
          );
          if (snap == _ok && staged == _ok) {
            expect(r.problem, isNull);
          } else {
            expect(r.problem, ActivationReadinessProblem.invalidReadiness,
                reason: '${snap.name}/${staged.name}');
          }
        }
      }
    });

    test('ready is refused with a rejection reason', () {
      final r = ActivationReadiness.create(
        transactionId: 'txn_1-A',
        stagingSessionId: 'session-1',
        activeDatabaseFileName: 'idrici_brain.db',
        snapshotSha256: _sha1,
        activeSchemaVersion: 2,
        stagedSchemaVersion: 2,
        stagedDatabaseSha256: _sha2,
        snapshotVerification: _ok,
        stagedVerification: _ok,
        status: ActivationReadinessStatus.ready,
        rejectionReason: ActivationRejectionReason.transactionInvalid,
      );
      expect(r.problem, ActivationReadinessProblem.invalidReadiness);
    });

    test('ready is refused with an unsupported schema version', () {
      for (final v in [3, 99]) {
        final r = ActivationReadiness.create(
          transactionId: 'txn_1-A',
          stagingSessionId: 'session-1',
          activeDatabaseFileName: 'idrici_brain.db',
          snapshotSha256: _sha1,
          activeSchemaVersion: 2,
          stagedSchemaVersion: v,
          stagedDatabaseSha256: _sha2,
          snapshotVerification: _ok,
          stagedVerification: _ok,
          status: ActivationReadinessStatus.ready,
        );
        expect(r.problem, ActivationReadinessProblem.invalidReadiness);
      }
    });

    test('rejected without a reason is refused', () {
      expect(_rejected().problem, ActivationReadinessProblem.invalidRejection);
    });

    test('rejection reasons must agree with the verification results', () {
      expect(
          _rejected(reason: ActivationRejectionReason.snapshotVerificationFailed).problem,
          ActivationReadinessProblem.inconsistentVerification);
      expect(
          _rejected(reason: ActivationRejectionReason.stagedVerificationFailed).problem,
          ActivationReadinessProblem.inconsistentVerification);
      expect(
          _rejected(reason: ActivationRejectionReason.snapshotNotVerified).problem,
          ActivationReadinessProblem.inconsistentVerification);
      expect(
          _rejected(
            snapshot: ActivationVerificationStatus.failed,
            reason: ActivationRejectionReason.snapshotNotVerified,
          ).problem,
          ActivationReadinessProblem.inconsistentVerification);
      expect(
          _rejected(reason: ActivationRejectionReason.unsupportedSchemaVersion).problem,
          ActivationReadinessProblem.inconsistentVerification);
      expect(
          _rejected(
            stagedVersion: 99,
            reason: ActivationRejectionReason.unsupportedSchemaVersion,
          ).problem,
          isNull);
    });
  });

  group('serialization', () {
    test('toJson has exactly the 14 stable keys', () {
      final j = _json(_ready());
      expect(j.keys.toSet(), {
        'readinessFormatVersion',
        'transactionId',
        'stagingSessionId',
        'activeDatabaseFileName',
        'stagedDatabaseFileName',
        'snapshotFileName',
        'snapshotSha256',
        'activeSchemaVersion',
        'stagedSchemaVersion',
        'stagedDatabaseSha256',
        'snapshotVerification',
        'stagedVerification',
        'readinessStatus',
        'rejectionReason',
      });
      expect(j['readinessFormatVersion'], 1);
      expect(j['readinessStatus'], 'ready');
      expect(j['rejectionReason'], isNull);
      expect(j['snapshotVerification'], 'verified');
    });

    test('a rejected model serializes its reason name', () {
      final r = _rejected(
        snapshot: ActivationVerificationStatus.failed,
        reason: ActivationRejectionReason.snapshotVerificationFailed,
      ).readiness!;
      final j = _json(r);
      expect(j['readinessStatus'], 'rejected');
      expect(j['rejectionReason'], 'snapshotVerificationFailed');
      expect(j['snapshotVerification'], 'failed');
    });

    test('contains no content, no path', () {
      final text = _ready().toJsonString();
      expect(text.contains('/'), isFalse);
      expect(text.contains(r'\'), isFalse);
    });
  });

  group('deserialization', () {
    test('valid JSON text is accepted', () {
      final r = ActivationReadiness.fromJsonString(_ready().toJsonString());
      expect(r.problem, isNull);
      expect(r.readiness!.isReady, isTrue);
    });

    test('missing required fields are malformed', () {
      final base = _json(_ready());
      for (final k in base.keys) {
        final j = Map<String, dynamic>.from(base)..remove(k);
        final r = ActivationReadiness.fromJson(j);
        expect(r.problem, isNotNull, reason: 'missing $k');
        expect(r.readiness, isNull);
      }
    });

    test('extra keys and wrong types are malformed', () {
      final base = _json(_ready());
      expect(
          ActivationReadiness.fromJson({...base, 'extra': 1}).problem,
          ActivationReadinessProblem.malformed);
      for (final entry in <String, Object?>{
        'transactionId': 5,
        'stagingSessionId': null,
        'activeDatabaseFileName': true,
        'snapshotSha256': 1,
        'activeSchemaVersion': '2',
        'stagedSchemaVersion': 2.0,
        'stagedDatabaseSha256': <int>[],
        'snapshotVerification': 1,
        'readinessStatus': null,
        'rejectionReason': 3,
        'readinessFormatVersion': '1',
      }.entries) {
        final j = Map<String, dynamic>.from(base)..[entry.key] = entry.value;
        expect(ActivationReadiness.fromJson(j).problem,
            ActivationReadinessProblem.malformed,
            reason: entry.key);
      }
    });

    test('invalid status or reason names are refused', () {
      final base = _json(_ready());
      for (final k in [
        'snapshotVerification',
        'stagedVerification',
        'readinessStatus',
      ]) {
        for (final bad in ['', 'Ready', 'READY', 'unknown', ' verified']) {
          final j = Map<String, dynamic>.from(base)..[k] = bad;
          expect(ActivationReadiness.fromJson(j).problem,
              ActivationReadinessProblem.invalidStatus,
              reason: '$k=$bad');
        }
      }
      final j = Map<String, dynamic>.from(base)..['rejectionReason'] = 'bogus';
      expect(ActivationReadiness.fromJson(j).problem,
          ActivationReadinessProblem.invalidStatus);
    });

    test('forged contradictory data is refused', () {
      final base = _json(_ready());
      final failedButReady = Map<String, dynamic>.from(base)
        ..['stagedVerification'] = 'failed';
      expect(ActivationReadiness.fromJson(failedButReady).problem,
          ActivationReadinessProblem.invalidReadiness);
      final notVerifiedButReady = Map<String, dynamic>.from(base)
        ..['snapshotVerification'] = 'notVerified';
      expect(ActivationReadiness.fromJson(notVerifiedButReady).problem,
          ActivationReadinessProblem.invalidReadiness);
      final readyWithReason = Map<String, dynamic>.from(base)
        ..['rejectionReason'] = 'transactionInvalid';
      expect(ActivationReadiness.fromJson(readyWithReason).problem,
          ActivationReadinessProblem.invalidReadiness);
      final rejectedNoReason = Map<String, dynamic>.from(base)
        ..['readinessStatus'] = 'rejected';
      expect(ActivationReadiness.fromJson(rejectedNoReason).problem,
          ActivationReadinessProblem.invalidRejection);
      final wrongStagedName = Map<String, dynamic>.from(base)
        ..['stagedDatabaseFileName'] = 'other.sqlite';
      expect(ActivationReadiness.fromJson(wrongStagedName).problem,
          ActivationReadinessProblem.invalidReference);
    });

    test('unsupported format version is refused before anything else', () {
      for (final v in [0, 2, 99, -1]) {
        final j = <String, dynamic>{'readinessFormatVersion': v};
        expect(ActivationReadiness.fromJson(j).problem,
            ActivationReadinessProblem.unsupportedVersion);
        final full = Map<String, dynamic>.from(_json(_ready()))
          ..['readinessFormatVersion'] = v;
        expect(ActivationReadiness.fromJson(full).problem,
            ActivationReadinessProblem.unsupportedVersion);
      }
    });

    test('malformed serialized data never throws and never yields a model', () {
      final cases = <String>[
        '',
        'null',
        '[]',
        '42',
        '"text"',
        '{',
        '{}',
        '{"readinessFormatVersion":1}',
        'not json',
        '[{"readinessFormatVersion":1}]',
        '\u0000',
      ];
      for (final text in cases) {
        final r = ActivationReadiness.fromJsonString(text);
        expect(r.isOk, isFalse, reason: 'input: $text');
        expect(r.readiness, isNull);
      }
      expect(ActivationReadiness.fromJson(null).problem,
          ActivationReadinessProblem.malformed);
      expect(ActivationReadiness.fromJson('x').problem,
          ActivationReadinessProblem.malformed);
    });

    test('oversized text is refused without being parsed', () {
      final text = jsonEncode({
        ..._json(_ready()),
        'transactionId': 'a' * (kMaxActivationReadinessBytes + 1),
      });
      expect(ActivationReadiness.fromJsonString(text).problem,
          ActivationReadinessProblem.malformed);
    });
  });

  group('round trip', () {
    test('ready model round-trips to an equal model', () {
      final a = _ready();
      final b = ActivationReadiness.fromJsonString(a.toJsonString()).readiness!;
      expect(b, a);
      expect(b.hashCode, a.hashCode);
      expect(b.toJsonString(), a.toJsonString());
    });

    test('every valid rejection reason round-trips', () {
      final cases = <ActivationReadinessResult>[
        _rejected(reason: ActivationRejectionReason.transactionInvalid),
        _rejected(reason: ActivationRejectionReason.activeDatabaseUnavailable),
        _rejected(reason: ActivationRejectionReason.stagedDatabaseUnavailable),
        _rejected(reason: ActivationRejectionReason.fingerprintMismatch),
        _rejected(
            snapshot: ActivationVerificationStatus.notVerified,
            reason: ActivationRejectionReason.snapshotNotVerified),
        _rejected(
            snapshot: ActivationVerificationStatus.failed,
            reason: ActivationRejectionReason.snapshotVerificationFailed),
        _rejected(
            staged: ActivationVerificationStatus.notVerified,
            reason: ActivationRejectionReason.stagedNotVerified),
        _rejected(
            staged: ActivationVerificationStatus.failed,
            reason: ActivationRejectionReason.stagedVerificationFailed),
        _rejected(
            stagedVersion: 99,
            reason: ActivationRejectionReason.unsupportedSchemaVersion),
      ];
      for (final c in cases) {
        expect(c.problem, isNull);
        final a = c.readiness!;
        final b =
            ActivationReadiness.fromJsonString(a.toJsonString()).readiness!;
        expect(b, a);
        expect(b.rejectionReason, a.rejectionReason);
      }
    });
  });

  group('scope', () {
    test('the model file is pure: no I/O, no activation, no database', () {
      final src =
          File('lib/backup/backup_activation_readiness.dart').readAsStringSync();
      final code = src
          .split('\n')
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      expect(code.contains("import 'dart:io'"), isFalse);
      expect(code.contains('BrainDatabase'), isFalse);
      expect(code.contains('BrainStorage'), isFalse);
      expect(code.contains('sqlite3'), isFalse);
      expect(RegExp(r'\b(rename|delete|writeAs|openRead)\b').hasMatch(code),
          isFalse);
    });
  });
}
