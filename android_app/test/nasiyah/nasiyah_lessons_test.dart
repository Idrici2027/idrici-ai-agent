import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_analysis.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_classifier.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_extractor.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_log.dart';
import 'package:idrici_ai/nasiyah/nasiyah_lessons.dart';

// C19-A lessons tests. STATUS: written but NOT executed (no Flutter SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_lessons_test.dart

AttemptExtractedTest t(String name, AttemptTestStatus status,
        {String detail = '', AttemptTestKind kind = AttemptTestKind.real}) =>
    AttemptExtractedTest(name: name, kind: kind, status: status, detail: detail);

AttemptExtract ex({
  required int number,
  required AttemptState result,
  List<AttemptExtractedError> errors = const [],
  List<AttemptExtractedTest> tests = const [],
}) =>
    AttemptExtract(
        number: number,
        goal: 'goal $number',
        result: result,
        errors: errors,
        tests: tests);

AttemptExtractedError failure(String s) => AttemptExtractedError(
    source: AttemptErrorSource.failureReason, text: s);
AttemptExtractedError stop(String s) =>
    AttemptExtractedError(source: AttemptErrorSource.stopReason, text: s);
AttemptExtractedError failedErr(String n, String d) => AttemptExtractedError(
    source: AttemptErrorSource.failedTest, text: d, testName: n);

AttemptLogEntryRef ref(int seq, String type, int attempt) => AttemptLogEntryRef(
    seq: seq,
    fileName: '${seq.toString().padLeft(6, '0')}.json',
    type: type,
    attempt: attempt,
    at: '2026-11-24T12:00:00.000Z',
    hash: seq.toString().padLeft(64, 'a'));

AttemptFinding finding(AttemptExtract e, {bool note = false}) {
  final base = (e.number - 1) * 3;
  return NasiyahAttemptAnalyzer.analyze(e, [
    ref(base + 1, 'started', e.number),
    if (e.result != AttemptState.inProgress) ref(base + 2, 'finished', e.number),
    if (note) ref(base + 3, 'note', e.number),
  ]);
}

LessonSet derive(List<AttemptExtract> es, {Set<int> notes = const {}}) =>
    NasiyahLessonMiner.derive(
      extracts: es,
      findings: [for (final e in es) finding(e, note: notes.contains(e.number))],
      entryCount: es.length * 2,
      logFingerprint: 'f' * 64,
    );

Lesson? lessonOf(LessonSet s, LessonKind kind, String key) {
  for (final l in s.lessons) {
    if (l.kind == kind && l.key == key) return l;
  }
  return null;
}

AttemptExtract envAttempt(int n) => ex(
    number: n,
    result: AttemptState.stopped,
    errors: [stop('No SDK available')],
    tests: [t('flutter test', AttemptTestStatus.notRun, detail: 'No SDK')]);

AttemptExtract envAttemptOneSource(int n) => ex(
    number: n,
    result: AttemptState.stopped,
    errors: [stop('No SDK available')]);

AttemptExtract menuFail(int n) => ex(
    number: n,
    result: AttemptState.failure,
    errors: [failure('x'), failedErr('menu', 'Expected 3')],
    tests: [
      t('menu', AttemptTestStatus.failed,
          detail: 'Expected 3', kind: AttemptTestKind.dart)
    ]);

AttemptExtract pass(int n,
        {String name = 'u', AttemptTestKind kind = AttemptTestKind.real}) =>
    ex(
        number: n,
        result: AttemptState.success,
        tests: [t(name, AttemptTestStatus.passed, kind: kind)]);

void main() {
  group('failure reasons and avoidance actions (pure)', () {
    test('a signature in two attempts becomes a lesson linked to its sources', () {
      final s = derive([envAttempt(1), envAttempt(2)]);
      final l = lessonOf(s, LessonKind.failureReason, 'environmentIssue:sdk-missing');
      expect(l, isNotNull);
      expect(l!.attemptNumbers, [1, 2]);
      expect(l.confidence, AnalysisConfidence.medium);
      expect(l.causeEstablished, isFalse);
      expect(l.statement, contains('does not establish a cause'));
      expect(l.sources[0].supportingEntries.map((e) => e.seq), [1, 2]);
      expect(l.sources[1].supportingEntries.map((e) => e.seq), [4, 5]);
      expect(l.sources[0].goal, 'goal 1');
      expect(l.sources[0].evidence, isNotEmpty);
      expect(l.sources.every((x) => x.evidence.every((e) => e.pattern == 'sdk-missing')),
          isTrue);
    });

    test('the action is derived from the lesson, from the catalog, capped at medium', () {
      final s = derive([envAttempt(1), envAttempt(2), envAttempt(3)]);
      final cause = lessonOf(s, LessonKind.failureReason, 'environmentIssue:sdk-missing')!;
      final action = lessonOf(s, LessonKind.avoidanceAction, 'environmentIssue:sdk-missing');
      expect(action, isNotNull);
      expect(action!.derivedFrom, cause.id);
      expect(action.action, NasiyahLessonMiner.actionCatalog['sdk-missing']);
      expect(action.confidence, AnalysisConfidence.medium);
      expect(action.attemptNumbers, cause.attemptNumbers);
      expect(action.statement, contains('no record shows'));
    });

    test('a signature in one attempt is not a lesson and is listed as skipped', () {
      final s = derive([envAttempt(1), pass(2)]);
      expect(s.lessons.where((l) => l.kind != LessonKind.successPattern), isEmpty);
      final k = s.skipped.where((x) => x.key == 'environmentIssue:sdk-missing').single;
      expect(k.reason, LessonSkipReason.singleAttempt);
      expect(k.attempts, [1]);
    });

    test('low-confidence evidence never forms a lesson', () {
      final s = derive([envAttemptOneSource(1), envAttemptOneSource(2)]);
      expect(s.lessons, isEmpty);
      final k = s.skipped.single;
      expect(k.reason, LessonSkipReason.onlyLowConfidence);
      expect(k.attempts, [1, 2]);
    });

    test('a low-confidence attempt is excluded from a lesson others support', () {
      final s = derive([envAttempt(1), envAttempt(2), envAttemptOneSource(3)]);
      final l = lessonOf(s, LessonKind.failureReason, 'environmentIssue:sdk-missing')!;
      expect(l.attemptNumbers, [1, 2]);
      expect(l.excludedLowConfidenceAttempts, [3]);
    });

    test('insufficient, conflicting and unfinished attempts give no lesson', () {
      final conflict = ex(
          number: 1,
          result: AttemptState.failure,
          errors: [failure('Connection refused'), failedErr('m', 'x')],
          tests: [t('m', AttemptTestStatus.failed, detail: 'x')]);
      final conflict2 = ex(
          number: 2,
          result: AttemptState.failure,
          errors: [failure('Connection refused'), failedErr('m', 'x')],
          tests: [t('m', AttemptTestStatus.failed, detail: 'x')]);
      final unclear = ex(number: 3, result: AttemptState.failure, errors: [failure('unclear')]);
      final unclear2 = ex(number: 4, result: AttemptState.failure, errors: [failure('unclear')]);
      final open = ex(number: 5, result: AttemptState.inProgress);
      final open2 = ex(number: 6, result: AttemptState.inProgress);
      final s = derive([conflict, conflict2, unclear, unclear2, open, open2]);
      expect(s.lessons, isEmpty);
      expect(s.skipped, isEmpty);
    });

    test('a recurring failed test: two attempts are medium, three are high', () {
      final two = derive([menuFail(1), menuFail(2)]);
      final l2 = lessonOf(two, LessonKind.failureReason, 'testFailure:menu')!;
      expect(l2.confidence, AnalysisConfidence.medium);
      expect(l2.confidenceReasons.length, 2);
      final three = derive([menuFail(1), menuFail(2), menuFail(3)]);
      final l3 = lessonOf(three, LessonKind.failureReason, 'testFailure:menu')!;
      expect(l3.confidence, AnalysisConfidence.high);
      expect(l3.sources.first.matchedTests.single.name, 'menu');
      expect(lessonOf(three, LessonKind.avoidanceAction, 'testFailure:menu')!.action,
          contains('"menu"'));
    });

    test('an action is capped at medium even when its failure lesson is high', () {
      final s = derive([menuFail(1), menuFail(2), menuFail(3)]);
      expect(lessonOf(s, LessonKind.failureReason, 'testFailure:menu')!.confidence,
          AnalysisConfidence.high);
      final action = lessonOf(s, LessonKind.avoidanceAction, 'testFailure:menu')!;
      expect(action.confidence, AnalysisConfidence.medium);
      expect(action.confidenceReasons.last, contains('capped at medium'));
    });

    test('a note on one source lowers the lesson to its weakest source', () {
      final s = derive([menuFail(1), menuFail(2), menuFail(3)], notes: {2});
      final l = lessonOf(s, LessonKind.failureReason, 'testFailure:menu')!;
      expect(l.confidence, AnalysisConfidence.medium);
    });

    test('contrary attempts list where the same test passed', () {
      final s = derive([menuFail(1), menuFail(2), pass(3, name: 'menu')]);
      final l = lessonOf(s, LessonKind.failureReason, 'testFailure:menu')!;
      expect(l.contraryAttempts, [3]);
    });
  });

  group('success patterns (pure)', () {
    test('two successes with a real test give verified-by and passed-test lessons', () {
      final s = derive([pass(1), pass(2)]);
      final v = lessonOf(s, LessonKind.successPattern, 'verified-by:real')!;
      expect(v.attemptNumbers, [1, 2]);
      expect(v.confidence, AnalysisConfidence.medium); // high capped: only two
      expect(lessonOf(s, LessonKind.successPattern, 'passed-test:real:u'), isNotNull);
    });

    test('three high successes are high', () {
      final s = derive([pass(1), pass(2), pass(3)]);
      expect(lessonOf(s, LessonKind.successPattern, 'verified-by:real')!.confidence,
          AnalysisConfidence.high);
    });

    test('model-only successes are never a verified-by pattern', () {
      final s = derive([
        pass(1, name: 'sim', kind: AttemptTestKind.model),
        pass(2, name: 'sim', kind: AttemptTestKind.model),
      ]);
      expect(lessonOf(s, LessonKind.successPattern, 'verified-by:model'), isNull);
      final p = lessonOf(s, LessonKind.successPattern, 'passed-test:model:sim')!;
      expect(p.confidence, AnalysisConfidence.medium);
    });

    test('a test that failed elsewhere is listed as contrary', () {
      final s = derive([pass(1, name: 'menu'), pass(2, name: 'menu'), menuFail(3)]);
      final p = lessonOf(s, LessonKind.successPattern, 'passed-test:real:menu')!;
      expect(p.contraryAttempts, [3]);
    });

    test('a success with no passed test (inconsistent) gives no pattern', () {
      final bad = ex(number: 1, result: AttemptState.success);
      final bad2 = ex(number: 2, result: AttemptState.success);
      expect(derive([bad, bad2]).lessons, isEmpty);
    });

    test('success patterns produce no avoidance action', () {
      final s = derive([pass(1), pass(2), pass(3)]);
      expect(s.lessons.where((l) => l.kind == LessonKind.avoidanceAction), isEmpty);
    });
  });

  group('invariants (pure)', () {
    test('no lesson without sources, a cause or fewer than two attempts', () {
      final s = derive([
        pass(1), pass(2), pass(3), envAttempt(4), envAttempt(5),
        menuFail(6), menuFail(7), envAttemptOneSource(8),
      ]);
      expect(s.lessons, isNotEmpty);
      for (final l in s.lessons) {
        expect(l.sources.length, greaterThanOrEqualTo(2), reason: l.key);
        expect(l.causeEstablished, isFalse);
        expect(l.confidence, isNot(AnalysisConfidence.low));
        for (final src in l.sources) {
          expect(src.supportingEntries, isNotEmpty, reason: l.key);
          expect(src.confidence, isNot(AnalysisConfidence.low));
        }
        expect(l.toJson()['causeEstablished'], isFalse);
      }
    });

    test('ids are stable, unique and independent of input order', () {
      final a = derive([envAttempt(1), envAttempt(2), pass(3), pass(4)]);
      final b = derive([envAttempt(1), envAttempt(2), pass(3), pass(4)]);
      expect(a.lessons.map((l) => l.id).toList(), b.lessons.map((l) => l.id).toList());
      expect(a.lessons.map((l) => l.id).toSet().length, a.lessons.length);
      expect(jsonEncode(a.toJson()), jsonEncode(b.toJson()));
    });

    test('an empty input gives an empty set', () {
      final s = derive([]);
      expect(s.lessons, isEmpty);
      expect(s.skipped, isEmpty);
      expect(s.attemptCount, 0);
    });
  });

  group('with a real log (read only) and saved lessons', () {
    late Directory tmp;
    late Directory base;
    late int tick;

    NasiyahAttemptLog openLog() => NasiyahAttemptLog(
          baseDirectory: () async => base,
          clock: () => DateTime.utc(2026, 11, 24, 12, 0, tick++ % 60),
        );

    NasiyahLessonMiner miner() => NasiyahLessonMiner(
          baseDirectory: () async => base,
          clock: () => DateTime.utc(2026, 11, 24, 13),
        );

    File lessonsFile() => File('${base.path}/nasiyah_lessons/lessons.json');

    Map<String, List<int>> snapshot(Directory d) => {
          for (final f in d.listSync(recursive: true).whereType<File>())
            f.path.substring(d.path.length): f.readAsBytesSync()
        };

    Future<void> seed() async {
      final log = openLog();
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
      for (var i = 0; i < 2; i++) {
        await log.begin(goal: 'pass $i', reason: 'r');
        await log.finish(i + 1, outcome: AttemptOutcome.success, tests: [ok]);
      }
      for (var i = 0; i < 2; i++) {
        await log.begin(goal: 'env $i', reason: 'r');
        await log.finish(i + 3,
            outcome: AttemptOutcome.stopped,
            stopReason: 'No SDK available',
            tests: [nr]);
      }
      for (var i = 0; i < 2; i++) {
        await log.begin(goal: 'menu $i', reason: 'r');
        await log.finish(i + 5,
            outcome: AttemptOutcome.failure,
            failureReason: 'x',
            tests: [ok, bad]);
      }
    }

    setUp(() {
      tick = 0;
      tmp = Directory.systemTemp.createTempSync('c19a');
      base = Directory('${tmp.path}/base')..createSync();
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('loading before anything is saved is notFound', () async {
      final r = await miner().load();
      expect(r.ok, isFalse);
      expect(r.code, AttemptLogCode.notFound);
    });

    test('refresh derives, saves and the saved lessons can be read back', () async {
      await seed();
      final r = await miner().refresh();
      expect(r.ok, isTrue, reason: r.message);
      expect(r.value!.written, isTrue);
      expect(lessonsFile().existsSync(), isTrue);
      final keys = r.value!.lessonSet.lessons.map((l) => '${l.kind.name}|${l.key}').toSet();
      expect(keys, containsAll([
        'successPattern|verified-by:real',
        'failureReason|environmentIssue:sdk-missing',
        'avoidanceAction|environmentIssue:sdk-missing',
        'failureReason|testFailure:menu',
        'avoidanceAction|testFailure:menu',
      ]));
      final loaded = await miner().load();
      expect(loaded.ok, isTrue, reason: loaded.message);
      expect(loaded.value!.hash, r.value!.hash);
      expect(loaded.value!.logFingerprint, r.value!.lessonSet.logFingerprint);
      expect(loaded.value!.lessons.length, r.value!.lessonSet.lessons.length);
      expect(loaded.value!.lessonsOfKind(LessonKind.avoidanceAction), isNotEmpty);
      expect(loaded.value!.generatedAt, '2026-11-24T13:00:00.000Z');
      for (final l in loaded.value!.lessons) {
        expect(l['causeEstablished'], isFalse);
        expect((l['sources'] as List), isNotEmpty);
      }
    });

    test('every saved source entry matches the real log file', () async {
      await seed();
      await miner().refresh();
      final loaded = (await miner().load()).value!;
      for (final l in loaded.lessons) {
        for (final s in (l['sources'] as List).cast<Map>()) {
          for (final e in (s['supportingEntries'] as List).cast<Map>()) {
            final raw = jsonDecode(File(
                        '${base.path}/nasiyah_attempt_log/entries/${e['fileName']}')
                    .readAsStringSync())
                as Map<String, dynamic>;
            expect(raw['hash'], e['hash']);
            expect(raw['seq'], e['seq']);
            final body = jsonDecode(raw['body'] as String) as Map<String, dynamic>;
            expect(body['attempt'], s['attempt']);
          }
        }
      }
    });

    test('refresh leaves the attempt log byte for byte unchanged', () async {
      await seed();
      final logDir = Directory('${base.path}/nasiyah_attempt_log');
      final before = snapshot(logDir);
      await miner().refresh();
      await miner().refresh();
      final after = snapshot(logDir);
      expect(after.keys.toList()..sort(), before.keys.toList()..sort());
      for (final k in before.keys) {
        expect(after[k], before[k], reason: k);
      }
    });

    test('a second refresh with nothing new writes nothing', () async {
      await seed();
      await miner().refresh();
      final first = lessonsFile().readAsBytesSync();
      final r = await miner().refresh();
      expect(r.ok, isTrue);
      expect(r.value!.written, isFalse);
      expect(lessonsFile().readAsBytesSync(), first);
      expect((await miner().isCurrent()).value, isTrue);
    });

    test('a new attempt makes the saved lessons stale until refreshed', () async {
      await seed();
      await miner().refresh();
      final log = openLog();
      await log.begin(goal: 'later', reason: 'r');
      expect((await miner().isCurrent()).value, isFalse);
      final r = await miner().refresh();
      expect(r.value!.written, isTrue);
      expect((await miner().isCurrent()).value, isTrue);
    });

    test('a damaged lessons file is rejected and never overwritten', () async {
      await seed();
      await miner().refresh();
      final text = lessonsFile().readAsStringSync();
      lessonsFile().writeAsStringSync(text.replaceFirst('causeEstablished', 'causeEstablishedX'));
      final damaged = lessonsFile().readAsBytesSync();
      final loaded = await miner().load();
      expect(loaded.ok, isFalse);
      expect(loaded.code, AttemptLogCode.corrupt);
      final r = await miner().refresh();
      expect(r.ok, isFalse);
      expect(r.code, AttemptLogCode.corrupt);
      expect(lessonsFile().readAsBytesSync(), damaged);
    });

    test('a damaged attempt log is rejected and no lessons file is created', () async {
      await seed();
      final entry = File('${base.path}/nasiyah_attempt_log/entries/000002.json');
      entry.writeAsStringSync(entry.readAsStringSync().replaceFirst('success', 'failure'));
      final r = await miner().refresh();
      expect(r.ok, isFalse);
      expect(r.code, AttemptLogCode.corrupt);
      expect(lessonsFile().existsSync(), isFalse);
    });

    test('an empty log saves an empty set with the genesis fingerprint', () async {
      final r = await miner().refresh();
      expect(r.ok, isTrue, reason: r.message);
      expect(r.value!.lessonSet.lessons, isEmpty);
      expect(r.value!.lessonSet.logFingerprint, NasiyahAttemptLog.genesis);
    });
  });
}
