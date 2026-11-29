import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_extractor.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_log.dart';

// C18-A extractor tests. STATUS: written but NOT executed (no Flutter SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_attempt_extractor_test.dart

void main() {
  late Directory tmp, base, logDir;

  NasiyahAttemptLog open() {
    var tick = 0;
    return NasiyahAttemptLog(
      baseDirectory: () async => base,
      clock: () => DateTime.utc(2026, 11, 24, 12, 0, tick++),
    );
  }

  Map<String, String> snapshot() => {
        for (final e in logDir.listSync(recursive: true))
          if (e is File) e.path.substring(logDir.path.length): e.readAsStringSync()
      };

  const okTest = AttemptTestResult(
      name: 'unit: reads deflate',
      kind: AttemptTestKind.real,
      status: AttemptTestStatus.passed,
      detail: 'ok');
  const failedTest = AttemptTestResult(
      name: 'flutter test menu',
      kind: AttemptTestKind.dart,
      status: AttemptTestStatus.failed,
      detail: 'Expected: 3 Actual: 2');
  const notRunTest = AttemptTestResult(
      name: 'flutter test all',
      kind: AttemptTestKind.dart,
      status: AttemptTestStatus.notRun,
      detail: 'No SDK');

  Future<NasiyahAttemptLog> seeded() async {
    final log = open();
    await log.begin(goal: 'g1', reason: 'r1');
    await log.finish(1, outcome: AttemptOutcome.success, tests: [okTest]);
    await log.begin(goal: 'g2', reason: 'r2');
    await log.finish(2,
        outcome: AttemptOutcome.failure,
        failureReason: 'Menu test failed',
        tests: [okTest, failedTest]);
    await log.begin(goal: 'g3', reason: 'r3');
    await log.finish(3,
        outcome: AttemptOutcome.stopped,
        stopReason: 'Stopped by the user',
        tests: [notRunTest]);
    await log.begin(goal: 'g4', reason: 'r4'); // never finished
    return log;
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('c18a');
    base = Directory('${tmp.path}/base')..createSync();
    logDir = Directory('${base.path}/nasiyah_attempt_log');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  group('extractAll', () {
    test('an empty log gives an empty list', () async {
      final r = await NasiyahAttemptExtractor.extractAll(open());
      expect(r.ok, isTrue, reason: r.message);
      expect(r.value, isEmpty);
    });

    test('returns goal, result, errors and tests of every attempt in order', () async {
      await seeded();
      final r = await NasiyahAttemptExtractor.extractAll(open());
      expect(r.ok, isTrue, reason: r.message);
      final all = r.value!;
      expect(all.map((a) => a.number).toList(), [1, 2, 3, 4]);
      expect(all.map((a) => a.goal).toList(), ['g1', 'g2', 'g3', 'g4']);
      expect(all.map((a) => a.result).toList(), [
        AttemptState.success,
        AttemptState.failure,
        AttemptState.stopped,
        AttemptState.inProgress,
      ]);
    });

    test('a success has tests and no errors', () async {
      await seeded();
      final a = (await NasiyahAttemptExtractor.extractAll(open())).value![0];
      expect(a.errors, isEmpty);
      expect(a.tests.single.name, 'unit: reads deflate');
      expect(a.tests.single.kind, AttemptTestKind.real);
      expect(a.tests.single.status, AttemptTestStatus.passed);
      expect(a.tests.single.detail, 'ok');
    });

    test('a failure carries its reason and its failed test as errors, verbatim', () async {
      await seeded();
      final a = (await NasiyahAttemptExtractor.extractAll(open())).value![1];
      expect(a.errors.map((e) => e.source).toList(),
          [AttemptErrorSource.failureReason, AttemptErrorSource.failedTest]);
      expect(a.errors[0].text, 'Menu test failed');
      expect(a.errors[1].text, 'Expected: 3 Actual: 2');
      expect(a.errors[1].testName, 'flutter test menu');
      expect(a.tests.map((t) => t.status).toList(),
          [AttemptTestStatus.passed, AttemptTestStatus.failed]);
    });

    test('a stopped attempt carries its stop reason; a not-run test is not an error', () async {
      await seeded();
      final a = (await NasiyahAttemptExtractor.extractAll(open())).value![2];
      expect(a.errors.single.source, AttemptErrorSource.stopReason);
      expect(a.errors.single.text, 'Stopped by the user');
      expect(a.tests.single.status, AttemptTestStatus.notRun);
    });

    test('an unfinished attempt stays in progress with no errors and no tests', () async {
      await seeded();
      final a = (await NasiyahAttemptExtractor.extractAll(open())).value![3];
      expect(a.result, AttemptState.inProgress);
      expect(a.errors, isEmpty);
      expect(a.tests, isEmpty);
    });
  });

  group('extractOne', () {
    test('returns one attempt by number and notFound for an unknown number', () async {
      await seeded();
      final ok = await NasiyahAttemptExtractor.extractOne(open(), 2);
      expect(ok.ok, isTrue);
      expect(ok.value!.goal, 'g2');
      final missing = await NasiyahAttemptExtractor.extractOne(open(), 99);
      expect(missing.ok, isFalse);
      expect(missing.code, AttemptLogCode.notFound);
    });
  });

  group('toJson', () {
    test('has exactly the requested fields', () async {
      await seeded();
      final a = (await NasiyahAttemptExtractor.extractAll(open())).value![1];
      final json = jsonDecode(jsonEncode(a.toJson())) as Map<String, dynamic>;
      expect(json.keys.toSet(), {'number', 'goal', 'result', 'errors', 'tests'});
      expect(json['result'], 'failure');
      expect((json['errors'] as List).length, 2);
      expect((json['tests'] as List).length, 2);
    });
  });

  group('read only and honest', () {
    test('extracting does not change a single byte of the log', () async {
      await seeded();
      final before = snapshot();
      await NasiyahAttemptExtractor.extractAll(open());
      await NasiyahAttemptExtractor.extractOne(open(), 1);
      expect(snapshot(), before);
    });

    test('extracting creates nothing outside the log folder', () async {
      await seeded();
      await NasiyahAttemptExtractor.extractAll(open());
      final top = base
          .listSync()
          .map((e) => e.path.split(Platform.pathSeparator).last)
          .toList();
      expect(top, [NasiyahAttemptLog.folderName]);
    });

    test('a damaged log is refused as corrupt, with no partial result and no repair', () async {
      await seeded();
      final entry = File('${logDir.path}/entries/000002.json');
      entry.writeAsStringSync(
          entry.readAsStringSync().replaceFirst('"outcome', '"outcomX'));
      final before = snapshot();
      final r = await NasiyahAttemptExtractor.extractAll(open());
      expect(r.ok, isFalse);
      expect(r.code, AttemptLogCode.corrupt);
      expect(r.value, isNull);
      expect(snapshot(), before);
    });
  });
}
