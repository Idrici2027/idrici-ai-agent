import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_classifier.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_extractor.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_log.dart';

// C18-B classifier tests. STATUS: written but NOT executed (no Flutter SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_attempt_classifier_test.dart

AttemptExtractedTest t(String name, AttemptTestStatus status,
        {String detail = '', AttemptTestKind kind = AttemptTestKind.dart}) =>
    AttemptExtractedTest(name: name, kind: kind, status: status, detail: detail);

AttemptExtract ex({
  required AttemptState result,
  List<AttemptExtractedError> errors = const [],
  List<AttemptExtractedTest> tests = const [],
}) =>
    AttemptExtract(
        number: 1, goal: 'g', result: result, errors: errors, tests: tests);

AttemptExtractedError failure(String text) => AttemptExtractedError(
    source: AttemptErrorSource.failureReason, text: text);
AttemptExtractedError stop(String text) =>
    AttemptExtractedError(source: AttemptErrorSource.stopReason, text: text);
AttemptExtractedError failedTestErr(String name, String detail) =>
    AttemptExtractedError(
        source: AttemptErrorSource.failedTest, text: detail, testName: name);

AttemptCategory cat(AttemptExtract e) =>
    NasiyahAttemptClassifier.classify(e).category;

void main() {
  group('success', () {
    test('success with passed tests is success, with evidence', () {
      final c = NasiyahAttemptClassifier.classify(ex(
          result: AttemptState.success,
          tests: [t('a', AttemptTestStatus.passed, detail: 'ok')]));
      expect(c.category, AttemptCategory.success);
      expect(c.evidence.single.source, AttemptEvidenceSource.result);
    });

    test('a record that says success but has a failed or not-run test is not success', () {
      for (final status in [AttemptTestStatus.failed, AttemptTestStatus.notRun]) {
        final c = NasiyahAttemptClassifier.classify(ex(
            result: AttemptState.success, tests: [t('a', status)]));
        expect(c.category, AttemptCategory.insufficientData);
      }
      expect(cat(ex(result: AttemptState.success)), AttemptCategory.insufficientData);
    });
  });

  group('explicit evidence', () {
    test('a failed test is a test failure', () {
      final c = NasiyahAttemptClassifier.classify(ex(
          result: AttemptState.failure,
          errors: [
            failure('Menu test failed'),
            failedTestErr('menu', 'Expected: 3 Actual: 2'),
          ],
          tests: [t('menu', AttemptTestStatus.failed, detail: 'Expected: 3 Actual: 2')]));
      expect(c.category, AttemptCategory.testFailure);
      expect(c.candidates, [AttemptCategory.testFailure]);
      expect(c.evidence.first.testName, 'menu');
    });

    test('an explicit compile or exception text is a code failure', () {
      for (final text in [
        'Compilation failed: lib/a.dart:12:5: Error: Expected ;',
        'syntax error near token',
        'NoSuchMethodError: the getter x was called on null',
        "type 'int' is not a subtype of type 'String'",
        'خطأ في الترجمة',
      ]) {
        expect(cat(ex(result: AttemptState.failure, errors: [failure(text)])),
            AttemptCategory.codeFailure,
            reason: text);
      }
    });

    test('an explicit missing SDK, tool, network or permission is an environment issue', () {
      for (final text in [
        'No SDK available',
        'flutter: command not found',
        'Connection refused',
        'permission denied',
        'no space left on device',
        'لا يوجد SDK',
      ]) {
        expect(cat(ex(result: AttemptState.stopped, errors: [stop(text)])),
            AttemptCategory.environmentIssue,
            reason: text);
      }
    });

    test('environment evidence in a not-run test detail counts', () {
      final c = NasiyahAttemptClassifier.classify(ex(
          result: AttemptState.stopped,
          errors: [stop('Stopped')],
          tests: [t('flutter test', AttemptTestStatus.notRun, detail: 'No SDK')]));
      expect(c.category, AttemptCategory.environmentIssue);
      expect(c.evidence.single.source, AttemptEvidenceSource.notRunTest);
    });
  });

  group('no guessing', () {
    test('a failure with an unrecognised reason and no tests is insufficient data', () {
      final c = NasiyahAttemptClassifier.classify(ex(
          result: AttemptState.failure, errors: [failure('It did not work')]));
      expect(c.category, AttemptCategory.insufficientData);
      expect(c.evidence, isEmpty);
      expect(c.candidates, isEmpty);
    });

    test('a stop that names no cause is insufficient data', () {
      expect(cat(ex(result: AttemptState.stopped, errors: [stop('Stopped by the user')])),
          AttemptCategory.insufficientData);
    });

    test('an attempt that did not finish is insufficient data, never success', () {
      final c = NasiyahAttemptClassifier.classify(ex(result: AttemptState.inProgress));
      expect(c.category, AttemptCategory.insufficientData);
      expect(c.category, isNot(AttemptCategory.success));
    });

    test('a failure text that only says "test failed" without a failed test record is insufficient', () {
      expect(cat(ex(result: AttemptState.failure, errors: [failure('Menu test failed')])),
          AttemptCategory.insufficientData);
    });

    test('ambiguous words alone (timeout, error, no such file) are not evidence', () {
      for (final text in ['timeout', 'error', 'No such file or directory', 'out of memory']) {
        expect(cat(ex(result: AttemptState.failure, errors: [failure(text)])),
            AttemptCategory.insufficientData,
            reason: text);
      }
    });

    test('conflicting evidence is not resolved by guessing', () {
      final c = NasiyahAttemptClassifier.classify(ex(
          result: AttemptState.failure,
          errors: [
            failure('Connection refused'),
            failedTestErr('api', 'Expected 200'),
          ],
          tests: [t('api', AttemptTestStatus.failed, detail: 'Expected 200')]));
      expect(c.category, AttemptCategory.insufficientData);
      expect(c.candidates,
          [AttemptCategory.testFailure, AttemptCategory.environmentIssue]);
      expect(c.evidence.length, greaterThanOrEqualTo(2));
    });

    test('the goal and passed-test details are never used as evidence', () {
      final e = AttemptExtract(
          number: 1,
          goal: 'Fix the compilation error and the missing SDK problem',
          result: AttemptState.failure,
          errors: [failure('It did not work')],
          tests: [t('a', AttemptTestStatus.passed, detail: 'syntax error handled ok')]);
      expect(NasiyahAttemptClassifier.classify(e).category,
          AttemptCategory.insufficientData);
    });
  });

  group('with a real log (read only)', () {
    late Directory tmp, base, logDir;

    NasiyahAttemptLog open() {
      var tick = 0;
      return NasiyahAttemptLog(
        baseDirectory: () async => base,
        clock: () => DateTime.utc(2026, 11, 24, 12, 0, tick++),
      );
    }

    Map<String, String> snapshot() => {
          for (final f in logDir.listSync(recursive: true))
            if (f is File) f.path.substring(logDir.path.length): f.readAsStringSync()
        };

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('c18b');
      base = Directory('${tmp.path}/base')..createSync();
      logDir = Directory('${base.path}/nasiyah_attempt_log');
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('classifies every attempt and leaves the log byte-identical', () async {
      final log = open();
      const ok = AttemptTestResult(
          name: 'u', kind: AttemptTestKind.real, status: AttemptTestStatus.passed);
      const bad = AttemptTestResult(
          name: 'menu',
          kind: AttemptTestKind.dart,
          status: AttemptTestStatus.failed,
          detail: 'Expected: 3 Actual: 2');
      const nr = AttemptTestResult(
          name: 'all',
          kind: AttemptTestKind.dart,
          status: AttemptTestStatus.notRun,
          detail: 'No SDK');
      await log.begin(goal: 'g1', reason: 'r');
      await log.finish(1, outcome: AttemptOutcome.success, tests: [ok]);
      await log.begin(goal: 'g2', reason: 'r');
      await log.finish(2,
          outcome: AttemptOutcome.failure, failureReason: 'x', tests: [ok, bad]);
      await log.begin(goal: 'g3', reason: 'r');
      await log.finish(3,
          outcome: AttemptOutcome.stopped, stopReason: 'Stopped', tests: [nr]);
      await log.begin(goal: 'g4', reason: 'r');
      await log.begin(goal: 'g5', reason: 'r');
      await log.finish(5, outcome: AttemptOutcome.failure, failureReason: 'unclear');

      final before = snapshot();
      final r = await NasiyahAttemptClassifier.classifyAll(open());
      expect(r.ok, isTrue, reason: r.message);
      expect(r.value!.map((c) => c.category).toList(), [
        AttemptCategory.success,
        AttemptCategory.testFailure,
        AttemptCategory.environmentIssue,
        AttemptCategory.insufficientData,
        AttemptCategory.insufficientData,
      ]);
      final one = await NasiyahAttemptClassifier.classifyOne(open(), 2);
      expect(one.value!.category, AttemptCategory.testFailure);
      expect((await NasiyahAttemptClassifier.classifyOne(open(), 99)).code,
          AttemptLogCode.notFound);
      expect(snapshot(), before);
      final top = base.listSync().map((e) => e.path.split(Platform.pathSeparator).last).toList();
      expect(top, [NasiyahAttemptLog.folderName]);
    });

    test('a damaged log is refused as corrupt with no partial result', () async {
      final log = open();
      await log.begin(goal: 'g1', reason: 'r');
      await log.finish(1,
          outcome: AttemptOutcome.failure, failureReason: 'x');
      final entry = File('${logDir.path}/entries/000002.json');
      entry.writeAsStringSync(
          entry.readAsStringSync().replaceFirst('"outcome', '"outcomX'));
      final before = snapshot();
      final r = await NasiyahAttemptClassifier.classifyAll(open());
      expect(r.ok, isFalse);
      expect(r.code, AttemptLogCode.corrupt);
      expect(r.value, isNull);
      expect(snapshot(), before);
    });
  });

  test('toJson carries category, reason, candidates and evidence', () {
    final c = NasiyahAttemptClassifier.classify(ex(
        result: AttemptState.failure,
        errors: [failure('flutter: command not found')]));
    final json = jsonDecode(jsonEncode(c.toJson())) as Map<String, dynamic>;
    expect(json.keys.toSet(),
        {'number', 'goal', 'category', 'reason', 'candidates', 'evidence'});
    expect(json['category'], 'environmentIssue');
    expect((json['evidence'] as List).single['pattern'], 'command-not-found');
  });
}
