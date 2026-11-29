import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_analysis.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_log.dart';
import 'package:idrici_ai/nasiyah/nasiyah_lesson_advisor.dart';
import 'package:idrici_ai/nasiyah/nasiyah_lessons.dart';
import 'package:idrici_ai/nasiyah/nasiyah_plan.dart';

// C19-B advisor tests. STATUS: written but NOT executed (no Flutter SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_lesson_advisor_test.dart

PlanStep step(String id, {List<String> dependsOn = const []}) => PlanStep(
      order: 1,
      id: id,
      title: 'title $id',
      gap: 'gap',
      priorityReason: 'r',
      filesModify: const [],
      filesCreate: ['android_app/lib/nasiyah/$id.dart'],
      expected: 'e',
      test: 't',
      dependsOn: dependsOn,
      openQuestions: const [],
      score: 10,
    );

void main() {
  group('the lessons change the decision (pure)', () {
    late LessonRecall withLessons;
    const none = LessonRecall.none();

    RecalledLesson lessonOf(List<RecalledLesson> all, LessonKind k, String key) =>
        all.firstWhere((l) => l.kind == k && l.key == key);

    setUp(() {
      // Lessons derived by the real C19-A code from a small synthetic history.
      withLessons = LessonRecall.ready(_derivedLessons());
    });

    test('same task, same environment: with the lessons the decision differs', () {
      const task = TaskProposal(
        id: 'apply-update',
        title: 'Apply update',
        filesCreate: ['android_app/lib/nasiyah/update_installer.dart'],
        plannedTests: ['menu'],
        requirements: {'sdk'},
      );
      const env = EnvironmentFacts(unavailable: {'sdk'});
      final before = NasiyahLessonAdvisor.decide(task, none, env: env);
      final after = NasiyahLessonAdvisor.decide(task, withLessons, env: env);
      expect(before.stance, DevelopmentStance.proceed);
      expect(before.uses, isEmpty);
      expect(before.precautions, isEmpty);
      expect(after.stance, DevelopmentStance.deferUntilResolved);
      expect(after.uses, isNotEmpty);
      expect(after.precautions, isNotEmpty);
      expect(after.deferReasons.single, contains('"sdk"'));
    });

    test('without the unavailable fact the same lesson only adds a precaution', () {
      const task = TaskProposal(
          id: 't', title: 't', plannedTests: ['x'], requirements: {'sdk'});
      final d = NasiyahLessonAdvisor.decide(task, withLessons);
      expect(d.stance, DevelopmentStance.proceedWithPrecautions);
      expect(d.deferReasons, isEmpty);
      expect(d.uses.map((u) => u.relevance).toSet(),
          {LessonRelevance.requirementNeeded});
      expect(d.precautions.single.text,
          NasiyahLessonMiner.actionCatalog['sdk-missing']);
    });

    test('a task without the requirement is not changed by the sdk lesson', () {
      const task = TaskProposal(id: 't', title: 't', plannedTests: ['x']);
      const env = EnvironmentFacts(unavailable: {'sdk'});
      final d = NasiyahLessonAdvisor.decide(task, withLessons, env: env);
      expect(d.stance, DevelopmentStance.proceed);
      expect(d.uses.where((u) => u.lesson.key.startsWith('environmentIssue')),
          isEmpty);
      expect(d.deferReasons, isEmpty);
    });

    test('a planned test that failed repeatedly adds its own recorded action', () {
      const task = TaskProposal(id: 't', title: 't', plannedTests: ['menu']);
      final d = NasiyahLessonAdvisor.decide(task, withLessons);
      final action = lessonOf(withLessons.lessons, LessonKind.avoidanceAction,
          'testFailure:menu');
      expect(d.precautions.map((p) => p.text), contains(action.action));
      expect(d.uses.map((u) => u.relevance),
          contains(LessonRelevance.recurringFailedTestPlanned));
      expect(d.stance, DevelopmentStance.proceedWithPrecautions);
    });

    test('test names are matched exactly: Menu is not menu', () {
      const task = TaskProposal(id: 't', title: 't', plannedTests: ['Menu']);
      final d = NasiyahLessonAdvisor.decide(task, withLessons);
      expect(d.uses.where((u) => u.lesson.key == 'testFailure:menu'), isEmpty);
    });

    test('each used lesson carries its sources from the log', () {
      const task = TaskProposal(
          id: 't',
          title: 't',
          plannedTests: ['menu'],
          requirements: {'sdk'});
      final d = NasiyahLessonAdvisor.decide(task, withLessons);
      expect(d.uses, isNotEmpty);
      for (final u in d.uses) {
        expect(u.lesson.sources.length, greaterThanOrEqualTo(2));
        expect(u.lesson.attempts.length, greaterThanOrEqualTo(2));
        for (final s in u.lesson.sources) {
          expect(s.entries, isNotEmpty);
          expect(s.entries.every((e) => e.hash.length == 64), isTrue);
        }
        expect(u.why, isNotEmpty);
      }
      final json = d.toJson();
      expect((json['uses'] as List).every((u) => (u as Map)['sources'] != null),
          isTrue);
      expect(json['autoChangesApplied'], isFalse);
      expect(json['causeEstablished'], isFalse);
      expect(d.summaryAr(), contains('المصدر'));
    });

    test('code lessons apply only when a Dart file is touched', () {
      final lessons = LessonRecall.ready(_derivedLessons(code: true));
      // A planned test keeps the unrelated «no test planned» success lesson out.
      const dart = TaskProposal(
          id: 'a',
          title: 'a',
          plannedTests: ['x'],
          filesCreate: ['android_app/lib/x.dart']);
      const yaml = TaskProposal(
          id: 'b',
          title: 'b',
          plannedTests: ['x'],
          filesCreate: ['.github/workflows/x.yml']);
      expect(
          NasiyahLessonAdvisor.decide(dart, lessons)
              .uses
              .map((u) => u.relevance),
          contains(LessonRelevance.codeFilesTouched));
      expect(NasiyahLessonAdvisor.decide(yaml, lessons).uses, isEmpty);
    });

    test('a success lesson is used only when it applies and adds a rule only without tests', () {
      final lessons = LessonRecall.ready(_derivedLessons());
      const noTests = TaskProposal(id: 'a', title: 'a');
      const proven = TaskProposal(id: 'b', title: 'b', plannedTests: ['u']);
      final a = NasiyahLessonAdvisor.decide(noTests, lessons);
      final b = NasiyahLessonAdvisor.decide(proven, lessons);
      expect(a.precautions.map((p) => p.text),
          contains(NasiyahLessonAdvisor.planATestRule));
      expect(b.precautions.map((p) => p.text),
          isNot(contains(NasiyahLessonAdvisor.planATestRule)));
      expect(b.uses.map((u) => u.relevance),
          contains(LessonRelevance.provenTestPlanned));
      expect(b.stance, DevelopmentStance.proceed);
    });

    test('a stale snapshot never changes the decision', () {
      const task = TaskProposal(
          id: 't', title: 't', plannedTests: ['menu'], requirements: {'sdk'});
      const env = EnvironmentFacts(unavailable: {'sdk'});
      final stale = LessonRecall.stale(_derivedLessons());
      final d = NasiyahLessonAdvisor.decide(task, stale, env: env);
      final base = NasiyahLessonAdvisor.decide(task, none, env: env);
      expect(d.stance, base.stance);
      expect(d.uses, isEmpty);
      expect(d.precautions, isEmpty);
      expect(d.recallStatus, LessonRecallStatus.stale);
      expect(d.notes.single, contains('not used'));
    });

    test('an unreadable snapshot never changes the decision', () {
      const task = TaskProposal(id: 't', title: 't', requirements: {'sdk'});
      final d = NasiyahLessonAdvisor.decide(
          task, const LessonRecall.unreadable('damaged'),
          env: const EnvironmentFacts(unavailable: {'sdk'}));
      expect(d.stance, DevelopmentStance.proceed);
      expect(d.uses, isEmpty);
      expect(d.notes.single, contains('damaged'));
    });

    test('a lesson whose pattern has no requirement mapping is never applied', () {
      const arab = RecalledLesson(
        id: 'L-arab',
        kind: LessonKind.failureReason,
        key: 'environmentIssue:arabic-environment',
        statement: 's',
        confidence: AnalysisConfidence.medium,
        attempts: [1, 2],
        contraryAttempts: [],
        sources: [],
      );
      const task = TaskProposal(id: 't', title: 't', requirements: {'sdk'});
      final d = NasiyahLessonAdvisor.decide(
          task, const LessonRecall.ready([arab]),
          env: const EnvironmentFacts(unavailable: {'sdk'}));
      expect(d.uses, isEmpty);
      expect(d.stance, DevelopmentStance.proceed);
      expect(d.unmatchedLessonIds, ['L-arab']);
    });

    test('a low-confidence lesson is never used', () {
      final low = RecalledLesson(
        id: 'L-low',
        kind: LessonKind.failureReason,
        key: 'environmentIssue:sdk-missing',
        statement: 's',
        confidence: AnalysisConfidence.low,
        attempts: const [1, 2],
        contraryAttempts: const [],
        sources: const [],
      );
      const task = TaskProposal(id: 't', title: 't', requirements: {'sdk'});
      final d = NasiyahLessonAdvisor.decide(
          task, LessonRecall.ready([low]),
          env: const EnvironmentFacts(unavailable: {'sdk'}));
      expect(d.uses, isEmpty);
      expect(d.stance, DevelopmentStance.proceed);
    });
  });

  group('plan review (pure)', () {
    test('a deferred step moves behind the others and drags its dependents', () {
      final lessons = LessonRecall.ready(_derivedLessons());
      final steps = [
        step('a'),
        step('b', dependsOn: const ['a']),
        step('c'),
        step('d', dependsOn: const ['b']),
      ];
      final review = NasiyahLessonAdvisor.reviewSteps(steps, lessons,
          requirements: {'a': {'sdk'}},
          env: const EnvironmentFacts(unavailable: {'sdk'}));
      expect(review.originalOrder, ['a', 'b', 'c', 'd']);
      expect(review.recommendedOrder, ['c', 'a', 'b', 'd']);
      expect(review.reordered, isTrue);
      final b = review.decisions.firstWhere((d) => d.taskId == 'b');
      expect(b.stance, DevelopmentStance.deferUntilResolved);
      expect(b.deferReasons.single, contains('"a"'));
      final base = NasiyahLessonAdvisor.reviewSteps(steps, const LessonRecall.none(),
          requirements: {'a': {'sdk'}},
          env: const EnvironmentFacts(unavailable: {'sdk'}));
      expect(base.recommendedOrder, ['a', 'b', 'c', 'd']);
      expect(base.reordered, isFalse);
    });

    test('no step is ever placed before a step it depends on', () {
      final lessons = LessonRecall.ready(_derivedLessons());
      final steps = [
        step('a'),
        step('c'),
        step('b', dependsOn: const ['a']),
        step('d', dependsOn: const ['c']),
      ];
      final review = NasiyahLessonAdvisor.reviewSteps(steps, lessons,
          requirements: {'c': {'sdk'}},
          env: const EnvironmentFacts(unavailable: {'sdk'}));
      final pos = {
        for (var i = 0; i < review.recommendedOrder.length; i++)
          review.recommendedOrder[i]: i
      };
      for (final s in steps) {
        for (final d in s.dependsOn) {
          expect(pos[d]!, lessThan(pos[s.id]!), reason: '${s.id} after $d');
        }
      }
    });
  });

  group('with saved lessons on disk (read only)', () {
    late Directory tmp;
    late Directory base;
    late int tick;

    NasiyahAttemptLog openLog() => NasiyahAttemptLog(
          baseDirectory: () async => base,
          clock: () => DateTime.utc(2026, 11, 24, 12, 0, tick++ % 60),
        );
    NasiyahLessonMiner miner() => NasiyahLessonMiner(
        baseDirectory: () async => base, clock: () => DateTime.utc(2026, 11, 24, 13));
    NasiyahLessonAdvisor advisor() =>
        NasiyahLessonAdvisor(baseDirectory: () async => base);

    Map<String, List<int>> snapshot(Directory d) => {
          for (final f in d.listSync(recursive: true).whereType<File>())
            f.path.substring(d.path.length): f.readAsBytesSync()
        };

    Future<void> seed() async {
      final log = openLog();
      const nr = AttemptTestResult(
          name: 'all',
          kind: AttemptTestKind.dart,
          status: AttemptTestStatus.notRun,
          detail: 'No SDK');
      for (var i = 0; i < 2; i++) {
        await log.begin(goal: 'env $i', reason: 'r');
        await log.finish(i + 1,
            outcome: AttemptOutcome.stopped,
            stopReason: 'No SDK available',
            tests: [nr]);
      }
    }

    setUp(() {
      tick = 0;
      tmp = Directory.systemTemp.createTempSync('c19b');
      base = Directory('${tmp.path}/base')..createSync();
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    const task = TaskProposal(id: 't', title: 't', requirements: {'sdk'});
    const env = EnvironmentFacts(unavailable: {'sdk'});

    test('nothing saved: the decision is the baseline and nothing is written', () async {
      await seed();
      final before = snapshot(base);
      final d = await advisor().advise(task, env: env);
      expect(d.recallStatus, LessonRecallStatus.none);
      expect(d.stance, DevelopmentStance.proceed);
      expect(snapshot(base).keys.toList()..sort(), before.keys.toList()..sort());
    });

    test('saved and current lessons defer the task, with sources from the real log', () async {
      await seed();
      await miner().refresh();
      final d = await advisor().advise(task, env: env);
      expect(d.recallStatus, LessonRecallStatus.ready);
      expect(d.stance, DevelopmentStance.deferUntilResolved);
      final cause = d.uses.firstWhere((u) => u.lesson.kind == LessonKind.failureReason);
      expect(cause.lesson.attempts, [1, 2]);
      expect(cause.lesson.sources.first.entries.map((e) => e.fileName),
          containsAll(['000001.json', '000002.json']));
    });

    test('advising writes nothing: lessons and log stay byte for byte unchanged', () async {
      await seed();
      await miner().refresh();
      final before = snapshot(base);
      await advisor().advise(task, env: env);
      await advisor().reviewPlan(NasiyahPlan([step('a')], const []),
          requirements: {'a': {'sdk'}}, env: env);
      final after = snapshot(base);
      expect(after.keys.toList()..sort(), before.keys.toList()..sort());
      for (final k in before.keys) {
        expect(after[k], before[k], reason: k);
      }
    });

    test('a new log entry makes the snapshot stale: no effect and no auto refresh', () async {
      await seed();
      await miner().refresh();
      await openLog().begin(goal: 'later', reason: 'r');
      final lessonsFile = File('${base.path}/nasiyah_lessons/lessons.json');
      final saved = lessonsFile.readAsBytesSync();
      final d = await advisor().advise(task, env: env);
      expect(d.recallStatus, LessonRecallStatus.stale);
      expect(d.stance, DevelopmentStance.proceed);
      expect(d.uses, isEmpty);
      expect(lessonsFile.readAsBytesSync(), saved);
    });

    test('a damaged lessons file is not used and not repaired', () async {
      await seed();
      await miner().refresh();
      final lessonsFile = File('${base.path}/nasiyah_lessons/lessons.json');
      lessonsFile.writeAsStringSync(
          lessonsFile.readAsStringSync().replaceFirst('"format": 1', '"format": 2'));
      final damaged = lessonsFile.readAsBytesSync();
      final d = await advisor().advise(task, env: env);
      expect(d.recallStatus, LessonRecallStatus.unreadable);
      expect(d.stance, DevelopmentStance.proceed);
      expect(lessonsFile.readAsBytesSync(), damaged);
    });
  });
}

/// دروس حقيقية من C19-A: تُشتق من سجل اصطناعي صغير بالدالة النقية نفسها.
List<RecalledLesson> _derivedLessons({bool code = false}) {
  AttemptExtract ex(int n, AttemptState result,
          {List<AttemptExtractedError> errors = const [],
          List<AttemptExtractedTest> tests = const []}) =>
      AttemptExtract(
          number: n, goal: 'goal $n', result: result, errors: errors, tests: tests);
  AttemptExtractedTest t(String name, AttemptTestStatus s,
          {String detail = '', AttemptTestKind kind = AttemptTestKind.real}) =>
      AttemptExtractedTest(name: name, kind: kind, status: s, detail: detail);
  AttemptLogEntryRef ref(int seq, String type, int attempt) => AttemptLogEntryRef(
      seq: seq,
      fileName: '${seq.toString().padLeft(6, '0')}.json',
      type: type,
      attempt: attempt,
      at: '2026-11-24T12:00:00.000Z',
      hash: seq.toString().padLeft(64, 'a'));

  final extracts = <AttemptExtract>[
    for (var n = 1; n <= 2; n++)
      ex(n, AttemptState.stopped,
          errors: [
            const AttemptExtractedError(
                source: AttemptErrorSource.stopReason, text: 'No SDK available')
          ],
          tests: [t('flutter test', AttemptTestStatus.notRun, detail: 'No SDK')]),
    for (var n = 3; n <= 4; n++)
      ex(n, AttemptState.failure,
          errors: [
            const AttemptExtractedError(
                source: AttemptErrorSource.failureReason, text: 'x'),
            const AttemptExtractedError(
                source: AttemptErrorSource.failedTest,
                text: 'Expected 3',
                testName: 'menu'),
          ],
          tests: [
            t('menu', AttemptTestStatus.failed,
                detail: 'Expected 3', kind: AttemptTestKind.dart)
          ]),
    for (var n = 5; n <= 6; n++)
      ex(n, AttemptState.success, tests: [t('u', AttemptTestStatus.passed)]),
    if (code)
      for (var n = 7; n <= 8; n++)
        ex(n, AttemptState.failure,
            errors: [
              const AttemptExtractedError(
                  source: AttemptErrorSource.failureReason,
                  text: 'compilation failed'),
              const AttemptExtractedError(
                  source: AttemptErrorSource.failureReason,
                  text: 'syntax error near line 3')
            ]),
  ];
  final findings = [
    for (final e in extracts)
      NasiyahAttemptAnalyzer.analyze(e, [
        ref((e.number - 1) * 3 + 1, 'started', e.number),
        ref((e.number - 1) * 3 + 2, 'finished', e.number),
      ])
  ];
  final set = NasiyahLessonMiner.derive(
      extracts: extracts,
      findings: findings,
      entryCount: extracts.length * 2,
      logFingerprint: 'f' * 64);
  return [for (final l in set.lessons) RecalledLesson.fromLesson(l)];
}
