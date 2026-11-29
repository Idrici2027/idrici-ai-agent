import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_activation_journal.dart';
import 'package:idrici_ai/backup/backup_restore_transaction.dart';

// Part 3C3-B1-A — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
// The same scenarios run in tools/check_activation_journal.py (a
// transcription of backup_activation_journal.dart). These tests are pure:
// no files, no database, no I/O of any kind.

const _t0 = '2026-03-04T05:06:07.089Z';
const _t1 = '2026-03-04T05:06:08.000Z';
const _t2 = '2026-03-04T05:06:09Z';
const _t3 = '2026-03-04T05:06:10Z';
const _t4 = '2026-03-04T05:06:11Z';
final _sha1 = 'a' * 64;
final _sha2 = 'b' * 64;

ActivationJournal _fresh() {
  final r = ActivationJournal.create(
    transactionId: 'txn_1-A',
    stagingSessionId: 'session-1',
    snapshotSha256: _sha1,
    stagedDatabaseSha256: _sha2,
    createdAt: _t0,
  );
  expect(r.problem, isNull);
  return r.journal!;
}

ActivationJournal _step(ActivationJournal j, ActivationJournalState to, String at) {
  final r = j.advance(to, at: at);
  expect(r.problem, isNull, reason: 'advance to ${to.name}');
  return r.journal!;
}

Map<String, dynamic> _json(ActivationJournal j) =>
    jsonDecode(j.toJsonString()) as Map<String, dynamic>;

/// prepared -> activationStarted -> activated -> rollbackStarted -> rolledBack
ActivationJournal _full() {
  var j = _fresh();
  j = _step(j, ActivationJournalState.activationStarted, _t1);
  j = _step(j, ActivationJournalState.activated, _t2);
  j = _step(j, ActivationJournalState.rollbackStarted, _t3);
  return _step(j, ActivationJournalState.rolledBack, _t4);
}

void main() {
  group('creation', () {
    test('valid journal creation', () {
      final j = _fresh();
      expect(j.journalFormatVersion, 1);
      expect(j.state, ActivationJournalState.prepared);
      expect(j.previousState, isNull);
      expect(j.createdAt, _t0);
      expect(j.updatedAt, _t0);
      expect(j.history, hasLength(1));
      expect(j.history.first.from, isNull);
      expect(j.history.first.to, ActivationJournalState.prepared);
      expect(j.isValid, isTrue);
      expect(j.isTerminal, isFalse);
    });

    test('history is unmodifiable', () {
      final j = _fresh();
      expect(
          () => j.history.add(const ActivationJournalTransition(
              from: null, to: ActivationJournalState.prepared, at: _t0)),
          throwsUnsupportedError);
    });

    test('references the restore transaction without modifying its format', () {
      final record = RestoreTransactionRecord(
        transactionId: 'txn_1-A',
        stagingSessionId: 'session-1',
        createdAt: _t0,
        activeDatabaseFileName: 'brain.sqlite',
        activeDatabaseSchemaVersion: 2,
        snapshotFileName: 'live-snapshot.sqlite',
        snapshotSha256: _sha1,
        snapshotSizeBytes: 10,
        snapshotVerification: RestoreVerificationStatus.verified,
        stagedDatabaseSha256: _sha2,
        stagedSchemaVersion: 2,
        stagedVerification: RestoreVerificationStatus.verified,
        preparation: RestorePreparationStatus.prepared,
      );
      final r = ActivationJournal.fromRestoreRecord(record, createdAt: _t1);
      expect(r.problem, isNull);
      expect(r.journal!.matchesRestoreRecord(record), isTrue);
      expect(r.journal!.restoreRecordFormatVersion, 1);
      expect(kTransactionRecordFormatVersion, 1);
      expect(record.toJson()['activated'], false);
      expect(record.toJson().containsKey('state'), isFalse);

      final other = RestoreTransactionRecord(
        transactionId: 'txn_1-A',
        stagingSessionId: 'session-1',
        createdAt: _t0,
        activeDatabaseFileName: 'brain.sqlite',
        activeDatabaseSchemaVersion: 2,
        snapshotFileName: 'live-snapshot.sqlite',
        snapshotSha256: _sha2,
        snapshotSizeBytes: 10,
        snapshotVerification: RestoreVerificationStatus.verified,
        stagedDatabaseSha256: _sha2,
        stagedSchemaVersion: 2,
        stagedVerification: RestoreVerificationStatus.verified,
        preparation: RestorePreparationStatus.prepared,
      );
      expect(r.journal!.matchesRestoreRecord(other), isFalse);
    });
  });

  group('serialization', () {
    test('round trip of every reachable state', () {
      var j = _fresh();
      final seen = <ActivationJournal>[j];
      j = _step(j, ActivationJournalState.activationStarted, _t1);
      seen.add(j);
      j = _step(j, ActivationJournalState.verificationFailed, _t2);
      seen.add(j);
      j = _step(j, ActivationJournalState.rollbackStarted, _t3);
      seen.add(j);
      j = _step(j, ActivationJournalState.rollbackFailed, _t4);
      seen.add(j);
      seen.add(_full());
      for (final s in seen) {
        final back = ActivationJournal.fromJsonString(s.toJsonString());
        expect(back.problem, isNull);
        expect(back.journal!.toJson(), s.toJson());
        expect(back.journal!.state, s.state);
        expect(back.journal!.history, s.history);
      }
    });

    test('JSON has exactly the documented keys and no content', () {
      final m = _json(_full());
      expect(
          m.keys.toSet(),
          {
            'journalFormatVersion',
            'transactionId',
            'stagingSessionId',
            'restoreRecordFormatVersion',
            'snapshotSha256',
            'stagedDatabaseSha256',
            'createdAt',
            'updatedAt',
            'state',
            'previousState',
            'history',
          });
      expect(m['journalFormatVersion'], 1);
      expect(m['state'], 'rolledBack');
      expect(m['previousState'], 'rollbackStarted');
    });

    test('oversized and undecodable text is malformed', () {
      expect(ActivationJournal.fromJsonString('{{{').problem,
          ActivationJournalProblem.malformed);
      expect(ActivationJournal.fromJsonString('[]').problem,
          ActivationJournalProblem.malformed);
      expect(ActivationJournal.fromJsonString(' ' * (kMaxActivationJournalBytes + 1)).problem,
          ActivationJournalProblem.malformed);
    });
  });

  group('states', () {
    test('exactly the seven documented states, parsed strictly', () {
      expect(ActivationJournalState.values.map((s) => s.name).toList(), [
        'prepared',
        'activationStarted',
        'activated',
        'verificationFailed',
        'rollbackStarted',
        'rolledBack',
        'rollbackFailed',
      ]);
      for (final s in ActivationJournalState.values) {
        expect(parseActivationJournalState(s.name), s);
      }
      for (final bad in <Object?>[null, 3, 'Prepared', ' prepared', 'done', '']) {
        expect(parseActivationJournalState(bad), isNull);
      }
    });

    test('unknown states are rejected in state, previousState and history', () {
      final base = _json(_full());
      final a = Map<String, dynamic>.from(base)..['state'] = 'archived';
      expect(ActivationJournal.fromJson(a).problem,
          ActivationJournalProblem.unknownState);
      final b = Map<String, dynamic>.from(base)..['previousState'] = 'oops';
      expect(ActivationJournal.fromJson(b).problem,
          ActivationJournalProblem.unknownState);
      final c = _json(_full());
      ((c['history'] as List<dynamic>)[2] as Map<String, dynamic>)['to'] = 'zzz';
      expect(ActivationJournal.fromJson(c).problem,
          ActivationJournalProblem.unknownState);
      final d = _json(_full());
      ((d['history'] as List<dynamic>)[2] as Map<String, dynamic>)['from'] = 'zzz';
      expect(ActivationJournal.fromJson(d).problem,
          ActivationJournalProblem.unknownState);
    });
  });

  group('identifiers, timestamps, versions', () {
    test('invalid transaction ids are rejected', () {
      for (final id in ['', '../x', 'a/b', r'a\b', 'a b', 'a.b', 'x' * 65, 'é']) {
        final r = ActivationJournal.create(
          transactionId: id,
          stagingSessionId: 'session-1',
          snapshotSha256: _sha1,
          stagedDatabaseSha256: _sha2,
          createdAt: _t0,
        );
        expect(r.problem, ActivationJournalProblem.invalidTransactionId,
            reason: id);
      }
      final bad = ActivationJournal.create(
        transactionId: 'ok',
        stagingSessionId: '../s',
        snapshotSha256: _sha1,
        stagedDatabaseSha256: _sha2,
        createdAt: _t0,
      );
      expect(bad.problem, ActivationJournalProblem.invalidSessionId);
    });

    test('invalid timestamps are rejected', () {
      for (final ts in [
        '',
        'yesterday',
        '2026-03-04',
        '2026-03-04T05:06:07',
        '2026-03-04T05:06:07+01:00',
        '2026-03-04 05:06:07Z',
        '2026-13-04T05:06:07Z',
        '2026-02-31T05:06:07Z',
        '2026-03-04T25:06:07Z',
        '2026-03-04T05:61:07Z',
        '2026-03-04T05:06:60Z',
      ]) {
        final r = ActivationJournal.create(
          transactionId: 'ok',
          stagingSessionId: 'ok',
          snapshotSha256: _sha1,
          stagedDatabaseSha256: _sha2,
          createdAt: ts,
        );
        expect(r.problem, ActivationJournalProblem.invalidTimestamp,
            reason: ts);
      }
    });

    test('updatedAt before createdAt and backwards history are rejected', () {
      final m = _json(_full());
      m['updatedAt'] = '2026-03-04T05:06:00Z';
      expect(ActivationJournal.fromJson(m).problem,
          ActivationJournalProblem.timestampOrder);
      final h = _json(_full());
      ((h['history'] as List<dynamic>)[2] as Map<String, dynamic>)['at'] =
          '2026-03-04T05:06:00Z';
      expect(ActivationJournal.fromJson(h).problem,
          ActivationJournalProblem.timestampOrder);
    });

    test('unsupported journal versions are rejected', () {
      for (final v in <Object?>[0, 2, 99, -1]) {
        final m = _json(_fresh())..['journalFormatVersion'] = v;
        expect(ActivationJournal.fromJson(m).problem,
            ActivationJournalProblem.unsupportedVersion,
            reason: '$v');
      }
      // a future version may have other keys: still "unsupported", not accepted
      final future = <String, dynamic>{'journalFormatVersion': 2, 'x': 1};
      expect(ActivationJournal.fromJson(future).problem,
          ActivationJournalProblem.unsupportedVersion);
      for (final v in <Object?>['1', 1.5, null, true]) {
        final m = _json(_fresh())..['journalFormatVersion'] = v;
        expect(ActivationJournal.fromJson(m).problem,
            ActivationJournalProblem.malformed,
            reason: '$v');
      }
      final missing = _json(_fresh())..remove('journalFormatVersion');
      expect(ActivationJournal.fromJson(missing).problem,
          ActivationJournalProblem.malformed);
    });
  });

  group('transitions', () {
    test('the allowed table is exactly the documented one', () {
      const s = ActivationJournalState.values;
      final allowed = <String>{};
      for (final a in s) {
        for (final b in s) {
          if (isAllowedActivationTransition(a, b)) allowed.add('${a.name}>${b.name}');
        }
      }
      expect(allowed, {
        'prepared>activationStarted',
        'activationStarted>activated',
        'activationStarted>verificationFailed',
        'activated>rollbackStarted',
        'verificationFailed>rollbackStarted',
        'rollbackStarted>rolledBack',
        'rollbackStarted>rollbackFailed',
      });
      expect(isTerminalActivationState(ActivationJournalState.rolledBack), isTrue);
      expect(isTerminalActivationState(ActivationJournalState.rollbackFailed), isTrue);
      expect(isTerminalActivationState(ActivationJournalState.activated), isFalse);
    });

    test('valid sequences', () {
      final done = _full();
      expect(done.state, ActivationJournalState.rolledBack);
      expect(done.previousState, ActivationJournalState.rollbackStarted);
      expect(done.history.map((e) => e.to.name).toList(), [
        'prepared',
        'activationStarted',
        'activated',
        'rollbackStarted',
        'rolledBack',
      ]);
      expect(done.isTerminal, isTrue);

      var j = _fresh();
      j = _step(j, ActivationJournalState.activationStarted, _t1);
      j = _step(j, ActivationJournalState.verificationFailed, _t2);
      j = _step(j, ActivationJournalState.rollbackStarted, _t3);
      j = _step(j, ActivationJournalState.rollbackFailed, _t4);
      expect(j.state, ActivationJournalState.rollbackFailed);
      expect(j.isTerminal, isTrue);
    });

    test('every disallowed transition is refused and changes nothing', () {
      for (final from in ActivationJournalState.values) {
        for (final to in ActivationJournalState.values) {
          if (isAllowedActivationTransition(from, to)) continue;
          final j = _journalIn(from);
          final r = j.advance(to, at: '2030-01-01T00:00:00Z');
          expect(r.isOk, isFalse, reason: '${from.name} -> ${to.name}');
          expect(r.problem, ActivationJournalProblem.invalidTransition);
          expect(r.journal, isNull);
          expect(j.state, from);
        }
      }
    });

    test('a rolled back transaction never returns to activated; terminal states never reset', () {
      final done = _full();
      for (final to in ActivationJournalState.values) {
        expect(done.advance(to, at: '2030-01-01T00:00:00Z').isOk, isFalse);
      }
      final failed = _journalIn(ActivationJournalState.rollbackFailed);
      for (final to in ActivationJournalState.values) {
        expect(failed.advance(to, at: '2030-01-01T00:00:00Z').isOk, isFalse);
      }
      expect(failed.state, ActivationJournalState.rollbackFailed);
    });

    test('advance rejects bad or earlier timestamps', () {
      final j = _fresh();
      expect(j.advance(ActivationJournalState.activationStarted, at: 'nope').problem,
          ActivationJournalProblem.invalidTimestamp);
      expect(
          j.advance(ActivationJournalState.activationStarted,
              at: '2026-03-04T05:00:00Z').problem,
          ActivationJournalProblem.timestampOrder);
      // same instant is allowed
      expect(j.advance(ActivationJournalState.activationStarted, at: _t0).isOk, isTrue);
    });

    test('advance does not mutate the original', () {
      final j = _fresh();
      final before = j.toJsonString();
      _step(j, ActivationJournalState.activationStarted, _t1);
      expect(j.toJsonString(), before);
    });

    test('a hand-built history with an invalid step is rejected on parse', () {
      final m = _json(_full());
      final h = m['history'] as List<dynamic>;
      // prepared -> activated directly
      (h[1] as Map<String, dynamic>)['to'] = 'activated';
      (h[2] as Map<String, dynamic>)['from'] = 'activated';
      (h[2] as Map<String, dynamic>)['to'] = 'rollbackStarted';
      expect(ActivationJournal.fromJson(m).problem,
          ActivationJournalProblem.invalidTransition);
      // rolledBack -> activated appended
      final r = _json(_full());
      (r['history'] as List<dynamic>).add(
          {'from': 'rolledBack', 'to': 'activated', 'at': '2030-01-01T00:00:00Z'});
      r['state'] = 'activated';
      r['previousState'] = 'rolledBack';
      r['updatedAt'] = '2030-01-01T00:00:00Z';
      expect(ActivationJournal.fromJson(r).problem,
          ActivationJournalProblem.invalidTransition);
    });
  });

  group('consistency', () {
    test('previous-state consistency', () {
      final a = _json(_full())..['previousState'] = 'activated';
      expect(ActivationJournal.fromJson(a).problem,
          ActivationJournalProblem.inconsistentPreviousState);
      final b = _json(_full())..['previousState'] = null;
      expect(ActivationJournal.fromJson(b).problem,
          ActivationJournalProblem.inconsistentPreviousState);
      final c = _json(_fresh())..['previousState'] = 'prepared';
      expect(ActivationJournal.fromJson(c).problem,
          ActivationJournalProblem.inconsistentPreviousState);
    });

    test('history consistency', () {
      // state disagrees with last entry
      final a = _json(_full())..['state'] = 'activated';
      expect(ActivationJournal.fromJson(a).problem,
          ActivationJournalProblem.inconsistentHistory);
      // empty history
      final b = _json(_full())..['history'] = <dynamic>[];
      expect(ActivationJournal.fromJson(b).problem,
          ActivationJournalProblem.inconsistentHistory);
      // first entry not the creation entry
      final c = _json(_full());
      ((c['history'] as List<dynamic>)[0] as Map<String, dynamic>)['from'] = 'prepared';
      expect(ActivationJournal.fromJson(c).problem,
          ActivationJournalProblem.inconsistentHistory);
      // broken chain
      final d = _json(_full());
      ((d['history'] as List<dynamic>)[3] as Map<String, dynamic>)['from'] = 'verificationFailed';
      expect(ActivationJournal.fromJson(d).problem,
          ActivationJournalProblem.inconsistentHistory);
      // updatedAt differs from last entry time
      final e = _json(_full())..['updatedAt'] = '2030-01-01T00:00:00Z';
      expect(ActivationJournal.fromJson(e).problem,
          ActivationJournalProblem.inconsistentHistory);
      // createdAt differs from first entry time
      final f = _json(_full())..['createdAt'] = '2026-03-04T05:00:00Z';
      expect(ActivationJournal.fromJson(f).problem,
          ActivationJournalProblem.inconsistentHistory);
      // too long
      final g = _json(_full());
      g['history'] = List<dynamic>.filled(
          kMaxActivationJournalHistory + 1, (g['history'] as List<dynamic>).first);
      expect(ActivationJournal.fromJson(g).problem,
          ActivationJournalProblem.inconsistentHistory);
    });
  });

  group('malformed metadata', () {
    test('wrong shape, missing, extra and mistyped fields', () {
      final cases = <String, void Function(Map<String, dynamic>)>{
        'extra key': (m) => m['extra'] = 1,
        'missing transactionId': (m) => m.remove('transactionId'),
        'missing history': (m) => m.remove('history'),
        'missing previousState': (m) => m.remove('previousState'),
        'transactionId int': (m) => m['transactionId'] = 5,
        'sessionId null': (m) => m['stagingSessionId'] = null,
        'createdAt int': (m) => m['createdAt'] = 5,
        'state null': (m) => m['state'] = null,
        'history not list': (m) => m['history'] = 'x',
        'history entry not map': (m) => m['history'] = [1],
        'history entry extra key': (m) =>
            (m['history'] as List<dynamic>)[0]['x'] = 1,
        'history entry missing at': (m) =>
            (m['history'] as List<dynamic>)[0].remove('at'),
        'history at int': (m) => (m['history'] as List<dynamic>)[0]['at'] = 1,
        'history to int': (m) => (m['history'] as List<dynamic>)[0]['to'] = 1,
        'recordVersion string': (m) => m['restoreRecordFormatVersion'] = '1',
        'recordVersion double': (m) => m['restoreRecordFormatVersion'] = 1.0,
      };
      cases.forEach((label, mutate) {
        final m = _json(_fresh());
        mutate(m);
        expect(ActivationJournal.fromJson(m).problem,
            ActivationJournalProblem.malformed,
            reason: label);
      });
      expect(ActivationJournal.fromJson(null).problem,
          ActivationJournalProblem.malformed);
      expect(ActivationJournal.fromJson('x').problem,
          ActivationJournalProblem.malformed);
    });

    test('invalid ids, digests and record version inside valid-shaped JSON', () {
      final a = _json(_fresh())..['transactionId'] = '../x';
      expect(ActivationJournal.fromJson(a).problem,
          ActivationJournalProblem.invalidTransactionId);
      final b = _json(_fresh())..['stagingSessionId'] = 'a/b';
      expect(ActivationJournal.fromJson(b).problem,
          ActivationJournalProblem.invalidSessionId);
      for (final k in ['snapshotSha256', 'stagedDatabaseSha256']) {
        for (final v in ['', 'abc', 'A' * 64, 'g' * 64, 'a' * 63, 'a' * 65]) {
          final m = _json(_fresh())..[k] = v;
          expect(ActivationJournal.fromJson(m).problem,
              ActivationJournalProblem.invalidMetadata,
              reason: '$k=$v');
        }
      }
      final c = _json(_fresh())..['restoreRecordFormatVersion'] = 2;
      expect(ActivationJournal.fromJson(c).problem,
          ActivationJournalProblem.invalidMetadata);
    });
  });

  group('boundary', () {
    test('the model has no I/O dependency and no activation/rollback API', () {
      final src = File('lib/backup/backup_activation_journal.dart').readAsStringSync();
      final code = src.split('\n').where((l) => !l.trimLeft().startsWith('//')).join('\n');
      expect(code.contains('dart:io'), isFalse);
      expect(code.contains('writeAsString'), isFalse);
      expect(code.contains('rename('), isFalse);
      expect(code.contains('BrainDatabase'), isFalse);
      expect(RegExp(r'\b(activate|rollback|restore)\s*\(').hasMatch(code), isFalse);
    });
  });
}

/// A valid journal sitting in [target], reached through allowed transitions.
ActivationJournal _journalIn(ActivationJournalState target) {
  const paths = <ActivationJournalState, List<ActivationJournalState>>{
    ActivationJournalState.prepared: [],
    ActivationJournalState.activationStarted: [
      ActivationJournalState.activationStarted,
    ],
    ActivationJournalState.activated: [
      ActivationJournalState.activationStarted,
      ActivationJournalState.activated,
    ],
    ActivationJournalState.verificationFailed: [
      ActivationJournalState.activationStarted,
      ActivationJournalState.verificationFailed,
    ],
    ActivationJournalState.rollbackStarted: [
      ActivationJournalState.activationStarted,
      ActivationJournalState.activated,
      ActivationJournalState.rollbackStarted,
    ],
    ActivationJournalState.rolledBack: [
      ActivationJournalState.activationStarted,
      ActivationJournalState.activated,
      ActivationJournalState.rollbackStarted,
      ActivationJournalState.rolledBack,
    ],
    ActivationJournalState.rollbackFailed: [
      ActivationJournalState.activationStarted,
      ActivationJournalState.activated,
      ActivationJournalState.rollbackStarted,
      ActivationJournalState.rollbackFailed,
    ],
  };
  const times = [_t1, _t2, _t3, _t4];
  var j = _fresh();
  final p = paths[target]!;
  for (var i = 0; i < p.length; i++) {
    j = _step(j, p[i], times[i]);
  }
  return j;
}
