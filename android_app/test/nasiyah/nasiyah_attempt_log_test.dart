import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_log.dart';
import 'package:idrici_ai/nasiyah/nasiyah_workspace.dart';

// C17 attempt-log tests. STATUS: written but NOT executed (no Flutter SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_attempt_log_test.dart
// The Python model (C17_tools/attempt_log_model.py) of the same rules WAS executed (C17_tests/c17_tests.py).

/// سجل مولَّد بالنموذج البايثوني (بصمات حُسبت بشكل مستقل عن Dart): 3 محاولات —
/// نجاح بتقرير وZIP، فشل، وقيد التنفيذ.
const Map<String, String> pythonFixture = {
  'entries/000001.json': r'''{
  "format": 1,
  "seq": 1,
  "prev": "0000000000000000000000000000000000000000000000000000000000000000",
  "body": "{\"type\":\"started\",\"attempt\":1,\"at\":\"2026-11-24T12:01:00.000Z\",\"goal\":\"Add deflate zip reader\",\"reason\":\"First step without dependencies\",\"stepId\":\"zip-extract-deflate\",\"workspaceId\":\"ws-1\"}",
  "hash": "6481bd0954192f73477826908884407d6021c4142d1e3689ac7a9e064a8ccf67"
}''',
  'entries/000002.json': r'''{
  "format": 1,
  "seq": 2,
  "prev": "6481bd0954192f73477826908884407d6021c4142d1e3689ac7a9e064a8ccf67",
  "body": "{\"type\":\"finished\",\"attempt\":1,\"at\":\"2026-11-24T12:02:00.000Z\",\"outcome\":\"success\",\"changedFiles\":[{\"path\":\"android_app/lib/nasiyah/release_zip_reader.dart\",\"change\":\"added\"}],\"tests\":[{\"name\":\"unit: reads deflate\",\"kind\":\"real\",\"status\":\"passed\",\"detail\":\"ok\"}],\"failureReason\":null,\"stopReason\":null}",
  "hash": "3d52d52f5dbdb324a08280d00cf1256f9a7ff0cfff93ecf8b8b04b2279da1c40"
}''',
  'entries/000003.json': r'''{
  "format": 1,
  "seq": 3,
  "prev": "3d52d52f5dbdb324a08280d00cf1256f9a7ff0cfff93ecf8b8b04b2279da1c40",
  "body": "{\"type\":\"linked\",\"attempt\":1,\"at\":\"2026-11-24T12:03:00.000Z\",\"linkKind\":\"report\",\"path\":\"C17_REPORT.md\",\"sha256\":\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"}",
  "hash": "b2604af20c361fad51e294c7b6700f5608b328db91d9731daa53e00600293ee8"
}''',
  'entries/000004.json': r'''{
  "format": 1,
  "seq": 4,
  "prev": "b2604af20c361fad51e294c7b6700f5608b328db91d9731daa53e00600293ee8",
  "body": "{\"type\":\"linked\",\"attempt\":1,\"at\":\"2026-11-24T12:04:00.000Z\",\"linkKind\":\"package\",\"path\":\"C17.zip\",\"sha256\":null}",
  "hash": "38a96555b3d3fb220afa4b4e7db142313f4a9d1685cdb76f7a9598a6ac189e5c"
}''',
  'entries/000005.json': r'''{
  "format": 1,
  "seq": 5,
  "prev": "38a96555b3d3fb220afa4b4e7db142313f4a9d1685cdb76f7a9598a6ac189e5c",
  "body": "{\"type\":\"started\",\"attempt\":2,\"at\":\"2026-11-24T12:05:00.000Z\",\"goal\":\"Wire reader into menu\",\"reason\":\"Step 5\",\"stepId\":null,\"workspaceId\":null}",
  "hash": "8066fbcf92861b20f4c7b254cb3c9b486b6bd46b5e47df64a14551f81006f4e5"
}''',
  'entries/000006.json': r'''{
  "format": 1,
  "seq": 6,
  "prev": "8066fbcf92861b20f4c7b254cb3c9b486b6bd46b5e47df64a14551f81006f4e5",
  "body": "{\"type\":\"finished\",\"attempt\":2,\"at\":\"2026-11-24T12:06:00.000Z\",\"outcome\":\"failure\",\"changedFiles\":[],\"tests\":[{\"name\":\"flutter test\",\"kind\":\"dart\",\"status\":\"failed\",\"detail\":\"x\"}],\"failureReason\":\"Menu test failed\",\"stopReason\":null}",
  "hash": "944d42511f3982988f916d180d87b125d470d6628c45b4a72703aa046d6ac559"
}''',
  'entries/000007.json': r'''{
  "format": 1,
  "seq": 7,
  "prev": "944d42511f3982988f916d180d87b125d470d6628c45b4a72703aa046d6ac559",
  "body": "{\"type\":\"started\",\"attempt\":3,\"at\":\"2026-11-24T12:07:00.000Z\",\"goal\":\"Unfinished attempt\",\"reason\":\"Third\",\"stepId\":null,\"workspaceId\":null}",
  "hash": "c6056c096d4bde3262cec8a35f06300c1d959d779df7071ae35e9c7ce9bb20a6"
}''',
  'head.json': r'''{"format":1,"seq":7,"hash":"c6056c096d4bde3262cec8a35f06300c1d959d779df7071ae35e9c7ce9bb20a6"}''',
};

const okTest = AttemptTestResult(
    name: 'unit', kind: AttemptTestKind.real, status: AttemptTestStatus.passed, detail: 'ok');
const failedTest = AttemptTestResult(
    name: 'flutter test', kind: AttemptTestKind.dart, status: AttemptTestStatus.failed, detail: 'boom');
const notRunTest = AttemptTestResult(
    name: 'flutter test', kind: AttemptTestKind.dart, status: AttemptTestStatus.notRun, detail: 'no sdk');
const changed = [
  AttemptChangedFile('android_app/lib/nasiyah/a.dart', AttemptFileChange.added),
  AttemptChangedFile('android_app/lib/nasiyah/b.dart', AttemptFileChange.modified),
];

String entryHash(String prev, int seq, String body) =>
    sha256.convert(utf8.encode('$prev\n$seq\n$body')).toString();

DateTime Function() ticking() {
  var t = DateTime.utc(2026, 11, 24, 12);
  return () {
    t = t.add(const Duration(minutes: 1));
    return t;
  };
}

void main() {
  late Directory tmp, base, logDir;

  NasiyahAttemptLog open({void Function()? hook}) => NasiyahAttemptLog(
        baseDirectory: () async => base,
        clock: ticking(),
        beforeHeadWrite: hook == null ? null : () async => hook(),
      );

  File entry(int n) =>
      File('${logDir.path}/entries/${n.toString().padLeft(6, '0')}.json');

  Map<String, String> snapshot() => {
        for (final e in logDir.listSync(recursive: true))
          if (e is File) e.path.substring(logDir.path.length): e.readAsStringSync()
      };

  Future<NasiyahAttemptLog> seeded() async {
    final log = open();
    expect((await log.begin(goal: 'g1', reason: 'r1')).ok, isTrue);
    expect((await log.finish(1, outcome: AttemptOutcome.success, tests: [okTest])).ok, isTrue);
    expect((await log.begin(goal: 'g2', reason: 'r2')).ok, isTrue);
    expect((await log.finish(2, outcome: AttemptOutcome.failure, failureReason: 'x', tests: [failedTest])).ok, isTrue);
    expect((await log.begin(goal: 'g3', reason: 'r3')).ok, isTrue);
    return log;
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('c17');
    base = Directory('${tmp.path}/base')..createSync();
    logDir = Directory('${base.path}/nasiyah_attempt_log');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  group('save and retrieve', () {
    test('a started attempt survives reopening and is in progress, not success', () async {
      final r = await open().begin(
          goal: 'Add reader', reason: 'No dependencies', stepId: 'zip-extract-deflate', workspaceId: 'ws-1');
      expect(r.ok, isTrue, reason: r.message);
      final back = await open().attempt(1);
      expect(back.ok, isTrue);
      final a = back.value!;
      expect(a.number, 1);
      expect(a.goal, 'Add reader');
      expect(a.reason, 'No dependencies');
      expect(a.stepId, 'zip-extract-deflate');
      expect(a.workspaceId, 'ws-1');
      expect(a.state, AttemptState.inProgress);
      expect(a.isSuccess, isFalse);
      expect(a.isFinished, isFalse);
      expect(a.startedAt, '2026-11-24T12:01:00.000Z');
    });

    test('a finished attempt round-trips files, tests, reasons and dates', () async {
      final log = open();
      await log.begin(goal: 'g', reason: 'r');
      final f = await log.finish(1,
          outcome: AttemptOutcome.success, changedFiles: changed, tests: [okTest]);
      expect(f.ok, isTrue, reason: f.message);
      final a = (await open().attempt(1)).value!;
      expect(a.state, AttemptState.success);
      expect(a.isSuccess, isTrue);
      expect(a.finishedAt, '2026-11-24T12:02:00.000Z');
      expect(a.changedFiles.map((c) => '${c.path}:${c.change.name}').toList(),
          ['android_app/lib/nasiyah/a.dart:added', 'android_app/lib/nasiyah/b.dart:modified']);
      expect(a.tests.single.name, 'unit');
      expect(a.tests.single.kind, AttemptTestKind.real);
      expect(a.tests.single.status, AttemptTestStatus.passed);
      expect(a.tests.single.detail, 'ok');
      expect(a.failureReason, isNull);
    });

    test('failure and stopped keep their reasons and failed tests', () async {
      final log = open();
      await log.begin(goal: 'g1', reason: 'r');
      await log.finish(1, outcome: AttemptOutcome.failure, failureReason: 'compile error', tests: [failedTest]);
      await log.begin(goal: 'g2', reason: 'r');
      await log.finish(2, outcome: AttemptOutcome.stopped, stopReason: 'user cancelled');
      final all = (await open().attempts()).value!;
      expect(all[0].state, AttemptState.failure);
      expect(all[0].failureReason, 'compile error');
      expect(all[0].tests.single.status, AttemptTestStatus.failed);
      expect(all[1].state, AttemptState.stopped);
      expect(all[1].stopReason, 'user cancelled');
    });

    test('links to the report and the ZIP persist; linkFile records the real SHA-256', () async {
      final log = open();
      await log.begin(goal: 'g', reason: 'r');
      final zip = File('${tmp.path}/C17.zip')..writeAsBytesSync([1, 2, 3, 4]);
      expect((await log.link(1, kind: AttemptLinkKind.report, path: 'C17_REPORT.md')).ok, isTrue);
      final l = await log.linkFile(1,
          kind: AttemptLinkKind.package, relativePath: 'C17.zip', file: zip);
      expect(l.ok, isTrue, reason: l.message);
      final a = (await open().attempt(1)).value!;
      expect(a.links.map((x) => x.kind), [AttemptLinkKind.report, AttemptLinkKind.package]);
      expect(a.links[0].sha256, isNull);
      expect(a.links[1].path, 'C17.zip');
      expect(a.links[1].sha256, sha256.convert([1, 2, 3, 4]).toString());
    });

    test('linkFile refuses a missing file', () async {
      final log = open();
      await log.begin(goal: 'g', reason: 'r');
      final r = await log.linkFile(1,
          kind: AttemptLinkKind.package, relativePath: 'C17.zip', file: File('${tmp.path}/none.zip'));
      expect(r.code, AttemptLogCode.invalidInput);
    });

    test('notes are appended and the original record is unchanged', () async {
      final log = open();
      await log.begin(goal: 'g', reason: 'r');
      await log.finish(1, outcome: AttemptOutcome.failure, failureReason: 'bad');
      final before = entry(2).readAsStringSync();
      expect((await log.addNote(1, 'Correction: the failure was in the test setup')).ok, isTrue);
      final a = (await open().attempt(1)).value!;
      expect(a.failureReason, 'bad');
      expect(a.state, AttemptState.failure);
      expect(a.notes.single.text, 'Correction: the failure was in the test setup');
      expect(entry(2).readAsStringSync(), before);
    });

    test('attempts are returned in numeric order and an unknown number is notFound', () async {
      await seeded();
      final all = (await open().attempts()).value!;
      expect(all.map((a) => a.number).toList(), [1, 2, 3]);
      expect((await open().attempt(99)).code, AttemptLogCode.notFound);
    });

    test('an empty log reads as an empty list', () async {
      final r = await open().attempts();
      expect(r.ok, isTrue);
      expect(r.value, isEmpty);
      expect((await open().verify()).ok, isTrue);
    });
  });

  group('continuity', () {
    test('numbering continues after reopening and failed numbers are never reused', () async {
      await seeded();
      final next = await open().begin(goal: 'g4', reason: 'r4');
      expect(next.value!.number, 4);
      expect((await open().attempts()).value!.map((a) => a.state).toList(),
          [AttemptState.success, AttemptState.failure, AttemptState.inProgress, AttemptState.inProgress]);
    });

    test('earlier entries stay byte-identical when later ones are appended', () async {
      final log = await seeded();
      final before = {for (var i = 1; i <= 5; i++) i: entry(i).readAsStringSync()};
      await log.finish(3, outcome: AttemptOutcome.stopped, stopReason: 'x');
      await log.link(3, kind: AttemptLinkKind.report, path: 'R.md');
      await log.addNote(1, 'n');
      await open().begin(goal: 'g4', reason: 'r4');
      for (var i = 1; i <= 5; i++) {
        expect(entry(i).readAsStringSync(), before[i], reason: 'entry $i changed');
      }
      expect(entry(9).existsSync(), isTrue);
      expect((await open().verify()).entryCount, 9);
    });

    test('an attempt that never finished is closed as stopped, never as success', () async {
      await seeded();
      final r = await open().closeInterrupted();
      expect(r.ok, isTrue, reason: r.message);
      expect(r.value!.single.number, 3);
      final a = (await open().attempt(3)).value!;
      expect(a.state, AttemptState.stopped);
      expect(a.isSuccess, isFalse);
      expect(a.stopReason, contains('Interrupted'));
      expect((await open().closeInterrupted()).value, isEmpty);
    });

    test('a crash between the entry and the head pointer keeps the entry and heals later', () async {
      final log = open(hook: () => throw StateError('crash'));
      final r = await log.begin(goal: 'g', reason: 'r');
      expect(r.ok, isFalse);
      final v = await open().verify();
      expect(v.ok, isTrue, reason: v.problems.join('; '));
      expect(v.headStale, isTrue);
      expect((await open().attempts()).value!.single.goal, 'g');
      expect((await open().begin(goal: 'g2', reason: 'r2')).value!.number, 2);
      final healed = await open().verify();
      expect(healed.ok, isTrue);
      expect(healed.headStale, isFalse);
    });

    test('a missing head pointer is rebuilt on the next append', () async {
      await seeded();
      File('${logDir.path}/head.json').deleteSync();
      final v = await open().verify();
      expect(v.ok, isTrue);
      expect(v.headStale, isTrue);
      await open().begin(goal: 'g4', reason: 'r4');
      expect((await open().verify()).headStale, isFalse);
    });

    test('leftover .tmp files from an interrupted write are ignored', () async {
      await seeded();
      File('${logDir.path}/entries/000006.json.tmp').writeAsStringSync('half');
      expect((await open().verify()).ok, isTrue);
      expect((await open().begin(goal: 'g4', reason: 'r4')).value!.number, 4);
    });

    test('concurrent appends from one instance are serialised without losing any', () async {
      final log = open();
      final rs = await Future.wait([
        for (var i = 0; i < 8; i++) log.begin(goal: 'g$i', reason: 'r$i'),
      ]);
      expect(rs.every((r) => r.ok), isTrue);
      expect(rs.map((r) => r.value!.number).toSet().length, 8);
      final v = await open().verify();
      expect(v.ok, isTrue, reason: v.problems.join('; '));
      expect(v.entryCount, 8);
    });
  });

  group('honest outcomes', () {
    test('success is refused with no tests, a failed test or a test that was not run', () async {
      final log = open();
      await log.begin(goal: 'g', reason: 'r');
      expect((await log.finish(1, outcome: AttemptOutcome.success)).code, AttemptLogCode.successRejected);
      expect((await log.finish(1, outcome: AttemptOutcome.success, tests: [okTest, failedTest])).code,
          AttemptLogCode.successRejected);
      expect((await log.finish(1, outcome: AttemptOutcome.success, tests: [okTest, notRunTest])).code,
          AttemptLogCode.successRejected);
      final a = (await open().attempt(1)).value!;
      expect(a.state, AttemptState.inProgress);
      expect(a.isSuccess, isFalse);
      expect((await open().verify()).entryCount, 1);
    });

    test('failure needs a reason, stopped needs a reason, success carries none', () async {
      final log = open();
      await log.begin(goal: 'g', reason: 'r');
      expect((await log.finish(1, outcome: AttemptOutcome.failure)).code, AttemptLogCode.invalidInput);
      expect((await log.finish(1, outcome: AttemptOutcome.failure, failureReason: '  ')).code,
          AttemptLogCode.invalidInput);
      expect((await log.finish(1, outcome: AttemptOutcome.stopped)).code, AttemptLogCode.invalidInput);
      expect((await log.finish(1, outcome: AttemptOutcome.stopped, failureReason: 'x', stopReason: 'y')).code,
          AttemptLogCode.invalidInput);
      expect((await log.finish(1, outcome: AttemptOutcome.success, tests: [okTest], failureReason: 'x')).code,
          AttemptLogCode.invalidInput);
      expect((await open().verify()).entryCount, 1);
    });

    test('the result is recorded once; a later change is refused and the first stays', () async {
      final log = open();
      await log.begin(goal: 'g', reason: 'r');
      await log.finish(1, outcome: AttemptOutcome.failure, failureReason: 'bad');
      final again = await log.finish(1, outcome: AttemptOutcome.success, tests: [okTest]);
      expect(again.code, AttemptLogCode.alreadyFinished);
      final a = (await open().attempt(1)).value!;
      expect(a.state, AttemptState.failure);
      expect(a.failureReason, 'bad');
    });

    test('unknown attempts, blank goal or reason and bad outcomes are refused', () async {
      final log = open();
      expect((await log.finish(1, outcome: AttemptOutcome.stopped, stopReason: 'x')).code, AttemptLogCode.notFound);
      expect((await log.link(1, kind: AttemptLinkKind.report, path: 'R.md')).code, AttemptLogCode.notFound);
      expect((await log.addNote(1, 'n')).code, AttemptLogCode.notFound);
      expect((await log.begin(goal: ' ', reason: 'r')).code, AttemptLogCode.invalidInput);
      expect((await log.begin(goal: 'g', reason: '')).code, AttemptLogCode.invalidInput);
      expect((await log.addNote(1, ' ')).code, AttemptLogCode.notFound);
      expect(logDir.existsSync() ? (await open().verify()).entryCount : 0, 0);
    });

    test('unsafe or malformed links and file paths are refused', () async {
      final log = open();
      await log.begin(goal: 'g', reason: 'r');
      for (final p in ['../x.zip', '/abs.zip', 'a\\b.zip', 'C:/x.zip', 'a//b', './x', '']) {
        expect((await log.link(1, kind: AttemptLinkKind.package, path: p)).code,
            AttemptLogCode.invalidInput, reason: 'path "$p"');
      }
      expect((await log.link(1, kind: AttemptLinkKind.package, path: 'C17.zip', sha256: 'XYZ')).code,
          AttemptLogCode.invalidInput);
      expect((await log.link(1, kind: AttemptLinkKind.package, path: 'C17.zip', sha256: 'A' * 64)).code,
          AttemptLogCode.invalidInput);
      final bad = await log.finish(1,
          outcome: AttemptOutcome.failure,
          failureReason: 'x',
          changedFiles: const [AttemptChangedFile('../outside.dart', AttemptFileChange.added)]);
      expect(bad.code, AttemptLogCode.invalidInput);
      expect((await open().verify()).entryCount, 1);
    });
  });

  group('tamper detection (nothing is silently changed)', () {
    Future<void> expectRefused(String why) async {
      final v = await open().verify();
      expect(v.ok, isFalse, reason: why);
      final before = snapshot();
      expect((await open().attempts()).code, AttemptLogCode.corrupt, reason: why);
      expect((await open().begin(goal: 'x', reason: 'y')).code, AttemptLogCode.corrupt, reason: why);
      expect((await open().closeInterrupted()).code, AttemptLogCode.corrupt, reason: why);
      expect(snapshot(), before, reason: 'a refused operation must not touch the log');
    }

    test('editing the text of an entry is detected', () async {
      await seeded();
      final m = jsonDecode(entry(1).readAsStringSync()) as Map<String, dynamic>;
      m['body'] = (m['body'] as String).replaceFirst('g1', 'G1');
      entry(1).writeAsStringSync(jsonEncode(m));
      await expectRefused('edited body');
    });

    test('turning a failure into a success is detected', () async {
      await seeded();
      final m = jsonDecode(entry(4).readAsStringSync()) as Map<String, dynamic>;
      m['body'] = (m['body'] as String).replaceFirst('"failure"', '"success"');
      entry(4).writeAsStringSync(jsonEncode(m));
      await expectRefused('flipped outcome');
    });

    test('rewriting an entry with its own new fingerprint still breaks the chain', () async {
      await seeded();
      final m = jsonDecode(entry(1).readAsStringSync()) as Map<String, dynamic>;
      final body = (m['body'] as String).replaceFirst('g1', 'G1');
      m['body'] = body;
      m['hash'] = entryHash(NasiyahAttemptLog.genesis, 1, body);
      entry(1).writeAsStringSync(jsonEncode(m));
      // entry 1 is now self-consistent, but entry 2 no longer follows it.
      await expectRefused('rehashed single entry');
    });

    /// يضيف مدخلاً مزوَّراً لكنه سليم السلسلة والبصمة والمؤشر (كأن أحداً أعاد بناء السلسلة).
    void appendForged(Map<String, Object?> body) {
      final files = Directory('${logDir.path}/entries').listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList();
      final seq = files.length + 1;
      final last = jsonDecode(entry(seq - 1).readAsStringSync()) as Map<String, dynamic>;
      final text = jsonEncode(body);
      final h = entryHash(last['hash'] as String, seq, text);
      entry(seq).writeAsStringSync(jsonEncode(
          {'format': 1, 'seq': seq, 'prev': last['hash'], 'body': text, 'hash': h}));
      File('${logDir.path}/head.json')
          .writeAsStringSync(jsonEncode({'format': 1, 'seq': seq, 'hash': h}));
    }

    test('a forged but fully re-chained entry that breaks the rules is refused', () async {
      final log = open();
      await log.begin(goal: 'g', reason: 'r');
      appendForged({
        'type': 'finished',
        'attempt': 1,
        'at': '2026-11-24T13:00:00.000Z',
        'outcome': 'success',
        'changedFiles': <Object>[],
        'tests': [
          {'name': 'flutter test', 'kind': 'dart', 'status': 'failed', 'detail': ''}
        ],
        'failureReason': null,
        'stopReason': null,
      });
      await expectRefused('forged success');
    });

    test('a re-chained entry that skips an attempt number is refused', () async {
      final log = open();
      await log.begin(goal: 'g', reason: 'r');
      appendForged({
        'type': 'started',
        'attempt': 5,
        'at': '2026-11-24T13:00:00.000Z',
        'goal': 'g5',
        'reason': 'r5',
        'stepId': null,
        'workspaceId': null,
      });
      await expectRefused('skipped attempt number');
    });

    test('changing only the prev field of an entry is detected', () async {
      await seeded();
      final m = jsonDecode(entry(2).readAsStringSync()) as Map<String, dynamic>;
      m['prev'] = 'f' * 64;
      entry(2).writeAsStringSync(jsonEncode(m));
      await expectRefused('edited prev field');
    });

    test('deleting an entry in the middle is detected', () async {
      await seeded();
      entry(3).deleteSync();
      await expectRefused('missing middle entry');
    });

    test('deleting the last entry is detected as truncation', () async {
      await seeded();
      entry(5).deleteSync();
      await expectRefused('truncated tail');
    });

    test('swapping two entries is detected', () async {
      await seeded();
      final a = entry(2).readAsStringSync();
      final b = entry(3).readAsStringSync();
      entry(2).writeAsStringSync(b);
      entry(3).writeAsStringSync(a);
      await expectRefused('reordered entries');
    });

    test('an unexpected file, an unreadable entry or a bad head is refused', () async {
      await seeded();
      File('${logDir.path}/entries/notes.txt').writeAsStringSync('hi');
      await expectRefused('stray file');
      File('${logDir.path}/entries/notes.txt').deleteSync();
      expect((await open().verify()).ok, isTrue);
      entry(5).writeAsStringSync('not json');
      await expectRefused('unreadable entry');
    });

    test('a head pointer that disagrees with the chain is refused', () async {
      await seeded();
      File('${logDir.path}/head.json')
          .writeAsStringSync(jsonEncode({'format': 1, 'seq': 3, 'hash': 'f' * 64}));
      await expectRefused('wrong head');
    });
  });

  group('compatibility and isolation', () {
    test('a log written by the Python model verifies and reads back correctly', () async {
      for (final e in pythonFixture.entries) {
        final f = File('${logDir.path}/${e.key}');
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(e.value);
      }
      final v = await open().verify();
      expect(v.ok, isTrue, reason: v.problems.join('; '));
      expect(v.entryCount, 7);
      final all = (await open().attempts()).value!;
      expect(all.map((a) => a.state).toList(),
          [AttemptState.success, AttemptState.failure, AttemptState.inProgress]);
      expect(all[0].goal, 'Add deflate zip reader');
      expect(all[0].stepId, 'zip-extract-deflate');
      expect(all[0].links.map((l) => l.kind), [AttemptLinkKind.report, AttemptLinkKind.package]);
      expect(all[0].links.first.sha256, 'a' * 64);
      expect(all[1].failureReason, 'Menu test failed');
      expect(all[1].tests.single.status, AttemptTestStatus.failed);
      // and Dart can keep appending to it
      expect((await open().begin(goal: 'next', reason: 'r')).value!.number, 4);
      expect((await open().verify()).ok, isTrue);
    });

    test('the log lives beside nasiyah_workspaces and never shows up as a workspace', () async {
      await seeded();
      expect(Directory('${base.path}/nasiyah_workspaces').existsSync(), isFalse);
      final mgr = NasiyahWorkspaceManager(baseDirectory: () async => base);
      expect(await mgr.list(), isEmpty);
      expect(logDir.path.contains('nasiyah_workspaces'), isFalse);
    });

    test('the log writes only inside its own folder', () async {
      await seeded();
      final top = base.listSync().map((e) => e.path.split(Platform.pathSeparator).last).toList();
      expect(top, [NasiyahAttemptLog.folderName]);
    });
  });
}
