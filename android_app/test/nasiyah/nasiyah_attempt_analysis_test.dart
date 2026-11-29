import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_analysis.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_classifier.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_extractor.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_log.dart';

// C18-C analyzer tests. STATUS: written but NOT executed (no Flutter SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_attempt_analysis_test.dart

AttemptExtractedTest t(String name, AttemptTestStatus status,
        {String detail = '', AttemptTestKind kind = AttemptTestKind.real}) =>
    AttemptExtractedTest(name: name, kind: kind, status: status, detail: detail);

AttemptExtract ex({
  int number = 1,
  required AttemptState result,
  List<AttemptExtractedError> errors = const [],
  List<AttemptExtractedTest> tests = const [],
}) =>
    AttemptExtract(
        number: number, goal: 'g', result: result, errors: errors, tests: tests);

AttemptExtractedError failure(String s) => AttemptExtractedError(
    source: AttemptErrorSource.failureReason, text: s);
AttemptExtractedError stop(String s) =>
    AttemptExtractedError(source: AttemptErrorSource.stopReason, text: s);
AttemptExtractedError failedErr(String n, String d) => AttemptExtractedError(
    source: AttemptErrorSource.failedTest, text: d, testName: n);

AttemptLogEntryRef ref(int seq, String type, {int attempt = 1}) =>
    AttemptLogEntryRef(
        seq: seq,
        fileName: '${seq.toString().padLeft(6, '0')}.json',
        type: type,
        attempt: attempt,
        at: '2026-11-24T12:00:00.000Z',
        hash: seq.toString().padLeft(64, 'a'));

AttemptFinding run(AttemptExtract e,
        [List<AttemptLogEntryRef> entries = const []]) =>
    NasiyahAttemptAnalyzer.analyze(e, entries);

void main() {
  group('confidence rules (pure)', () {
    test('success proven by a real or dart test is high', () {
      for (final kind in [AttemptTestKind.real, AttemptTestKind.dart]) {
        final f = run(ex(
            result: AttemptState.success,
            tests: [t('a', AttemptTestStatus.passed, kind: kind)]));
        expect(f.category, AttemptCategory.success);
        expect(f.confidence, AnalysisConfidence.high);
        expect(f.evidenceSufficient, isTrue);
        expect(f.insufficiency, isNull);
      }
    });

    test('success proven only by model or other tests is medium', () {
      for (final kind in [AttemptTestKind.model, AttemptTestKind.other]) {
        final f = run(ex(
            result: AttemptState.success,
            tests: [t('a', AttemptTestStatus.passed, kind: kind)]));
        expect(f.confidence, AnalysisConfidence.medium);
      }
    });

    test('a recorded failed test is high', () {
      final f = run(ex(
          result: AttemptState.failure,
          errors: [failure('x'), failedErr('menu', 'Expected 3')],
          tests: [t('menu', AttemptTestStatus.failed, detail: 'Expected 3')]));
      expect(f.category, AttemptCategory.testFailure);
      expect(f.confidence, AnalysisConfidence.high);
    });

    test('free text alone is never high; one source is low', () {
      for (final text in ['flutter: command not found', 'syntax error here']) {
        final f = run(ex(result: AttemptState.failure, errors: [failure(text)]));
        expect(f.evidenceSufficient, isTrue);
        expect(f.confidence, AnalysisConfidence.low, reason: text);
      }
    });

    test('two independent sources for the same category give medium, never high', () {
      final f = run(ex(
          result: AttemptState.stopped,
          errors: [stop('No SDK available')],
          tests: [t('flutter test', AttemptTestStatus.notRun, detail: 'No SDK')]));
      expect(f.category, AttemptCategory.environmentIssue);
      expect(f.confidence, AnalysisConfidence.medium);
    });

    test('a not-run test detail counts as text plus its structured status (medium)', () {
      final f = run(ex(
          result: AttemptState.stopped,
          errors: [stop('Stopped')],
          tests: [t('flutter test', AttemptTestStatus.notRun, detail: 'No SDK')]));
      expect(f.confidence, AnalysisConfidence.medium);
    });

    test('a note on the attempt caps high at medium and lists the note as related', () {
      final f = run(
          ex(
              result: AttemptState.success,
              tests: [t('a', AttemptTestStatus.passed)]),
          [ref(1, 'started'), ref(2, 'finished'), ref(3, 'note')]);
      expect(f.confidence, AnalysisConfidence.medium);
      expect(f.confidenceReasons.join(' '), contains('note'));
      expect(f.relatedEntries.map((r) => r.type), ['note']);
      expect(f.supportingEntries.map((r) => r.type), ['started', 'finished']);
    });
  });

  group('insufficient evidence is declared', () {
    test('an unfinished attempt', () {
      final f = run(ex(result: AttemptState.inProgress));
      expect(f.category, AttemptCategory.insufficientData);
      expect(f.evidenceSufficient, isFalse);
      expect(f.insufficiency, AttemptInsufficiency.notFinished);
      expect(f.confidence, AnalysisConfidence.low);
    });

    test('a failure with no explicit evidence', () {
      final f = run(ex(result: AttemptState.failure, errors: [failure('It did not work')]));
      expect(f.insufficiency, AttemptInsufficiency.noExplicitEvidence);
      expect(f.evidenceSufficient, isFalse);
      expect(f.confidence, AnalysisConfidence.low);
    });

    test('a stop that names no cause', () {
      final f = run(ex(result: AttemptState.stopped, errors: [stop('Stopped by the user')]));
      expect(f.insufficiency, AttemptInsufficiency.noExplicitEvidence);
    });

    test('conflicting evidence lists the candidates and prefers none', () {
      final f = run(ex(
          result: AttemptState.failure,
          errors: [failure('Connection refused'), failedErr('api', 'Expected 200')],
          tests: [t('api', AttemptTestStatus.failed, detail: 'Expected 200')]));
      expect(f.category, AttemptCategory.insufficientData);
      expect(f.insufficiency, AttemptInsufficiency.conflictingEvidence);
      expect(f.candidates,
          [AttemptCategory.testFailure, AttemptCategory.environmentIssue]);
      expect(f.confidence, AnalysisConfidence.low);
    });

    test('a success contradicted by its own tests is an inconsistent record', () {
      final f = run(ex(
          result: AttemptState.success,
          tests: [t('a', AttemptTestStatus.failed)]));
      expect(f.insufficiency, AttemptInsufficiency.inconsistentRecord);
      expect(f.category, isNot(AttemptCategory.success));
    });
  });

  group('association is never a cause', () {
    test('causeEstablished is false and the note is present for every kind of finding', () {
      final all = [
        ex(result: AttemptState.success, tests: [t('a', AttemptTestStatus.passed)]),
        ex(result: AttemptState.failure, errors: [failure('syntax error')]),
        ex(result: AttemptState.inProgress),
        ex(
            result: AttemptState.failure,
            errors: [failedErr('m', 'x')],
            tests: [t('m', AttemptTestStatus.failed, detail: 'x')]),
      ];
      for (final e in all) {
        final f = run(e);
        expect(f.causeEstablished, isFalse);
        expect(f.summary, contains('does not establish a cause'));
        final j = f.toJson();
        expect(j['causeEstablished'], isFalse);
        expect(j['note'], AttemptFinding.causeNote);
      }
    });
  });

  group('entry links (pure)', () {
    test('only entries of the same attempt are linked, in sequence order', () {
      final f = run(
          ex(number: 2, result: AttemptState.failure, errors: [failure('x')]),
          [
            ref(1, 'started', attempt: 1),
            ref(2, 'finished', attempt: 1),
            ref(4, 'finished', attempt: 2),
            ref(3, 'started', attempt: 2),
            ref(5, 'linked', attempt: 2),
          ]);
      expect(f.supportingEntries.map((r) => r.seq), [3, 4]);
      expect(f.relatedEntries.map((r) => r.seq), [5]);
      expect(f.supportingEntries.every((r) => r.attempt == 2), isTrue);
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

    NasiyahAttemptAnalyzer analyzer() =>
        NasiyahAttemptAnalyzer(baseDirectory: () async => base);

    Map<String, String> snapshot() => {
          for (final f in logDir.listSync(recursive: true))
            if (f is File) f.path.substring(logDir.path.length): f.readAsStringSync()
        };

    Future<void> seed() async {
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
      await log.begin(goal: 'g1', reason: 'r'); // seq 1
      await log.finish(1, outcome: AttemptOutcome.success, tests: [ok]); // 2
      await log.begin(goal: 'g2', reason: 'r'); // 3
      await log.finish(2,
          outcome: AttemptOutcome.failure, failureReason: 'x', tests: [ok, bad]); // 4
      await log.begin(goal: 'g3', reason: 'r'); // 5
      await log.finish(3,
          outcome: AttemptOutcome.stopped, stopReason: 'Stopped', tests: [nr]); // 6
      await log.begin(goal: 'g4', reason: 'r'); // 7 (never finished)
      await log.begin(goal: 'g5', reason: 'r'); // 8
      await log.finish(5, outcome: AttemptOutcome.failure, failureReason: 'unclear'); // 9
    }

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('c18c');
      base = Directory('${tmp.path}/base')..createSync();
      logDir = Directory('${base.path}/nasiyah_attempt_log');
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('an empty log gives an empty report with the genesis fingerprint', () async {
      final r = await analyzer().analyzeAll();
      expect(r.ok, isTrue, reason: r.message);
      expect(r.value!.findings, isEmpty);
      expect(r.value!.entryCount, 0);
      expect(r.value!.logFingerprint, NasiyahAttemptLog.genesis);
    });

    test('each finding is linked to the exact entries that carry its evidence', () async {
      await seed();
      final r = await analyzer().analyzeAll();
      expect(r.ok, isTrue, reason: r.message);
      final fs = r.value!.findings;
      expect(fs.map((f) => f.category).toList(), [
        AttemptCategory.success,
        AttemptCategory.testFailure,
        AttemptCategory.environmentIssue,
        AttemptCategory.insufficientData,
        AttemptCategory.insufficientData,
      ]);
      expect(fs.map((f) => f.confidence).toList(), [
        AnalysisConfidence.high,
        AnalysisConfidence.high,
        AnalysisConfidence.medium,
        AnalysisConfidence.low,
        AnalysisConfidence.low,
      ]);
      expect(fs[0].supportingEntries.map((e) => e.seq), [1, 2]);
      expect(fs[1].supportingEntries.map((e) => e.seq), [3, 4]);
      expect(fs[2].supportingEntries.map((e) => e.seq), [5, 6]);
      expect(fs[3].supportingEntries.map((e) => e.seq), [7]);
      expect(fs[4].supportingEntries.map((e) => e.seq), [8, 9]);
      expect(fs[3].insufficiency, AttemptInsufficiency.notFinished);
      expect(fs[4].insufficiency, AttemptInsufficiency.noExplicitEvidence);
      expect(r.value!.entryCount, 9);
    });

    test('every linked entry matches the real file: seq, type, attempt and hash', () async {
      await seed();
      final r = await analyzer().analyzeAll();
      for (final f in r.value!.findings) {
        for (final e in [...f.supportingEntries, ...f.relatedEntries]) {
          final raw = jsonDecode(
                  File('${logDir.path}/entries/${e.fileName}').readAsStringSync())
              as Map<String, dynamic>;
          expect(raw['seq'], e.seq);
          expect(raw['hash'], e.hash);
          final body = jsonDecode(raw['body'] as String) as Map<String, dynamic>;
          expect(body['type'], e.type);
          expect(body['attempt'], e.attempt);
          expect(body['attempt'], f.number);
        }
      }
      final last = jsonDecode(File('${logDir.path}/entries/000009.json')
          .readAsStringSync()) as Map<String, dynamic>;
      expect(r.value!.logFingerprint, last['hash']);
    });

    test('linked and note entries are related, and a note caps high at medium', () async {
      await seed();
      final log = open();
      await log.link(1,
          kind: AttemptLinkKind.report, path: 'C17_REPORT.md'); // 10
      await log.addNote(2, 'The first reason was imprecise.'); // 11
      final fs = (await analyzer().analyzeAll()).value!.findings;
      expect(fs[0].relatedEntries.map((e) => e.type), ['linked']);
      expect(fs[0].confidence, AnalysisConfidence.high);
      expect(fs[1].relatedEntries.map((e) => e.type), ['note']);
      expect(fs[1].confidence, AnalysisConfidence.medium);
      expect(fs[1].supportingEntries.map((e) => e.seq), [3, 4]);
    });

    test('analyzing leaves every byte of the log unchanged and creates nothing', () async {
      await seed();
      final before = snapshot();
      await analyzer().analyzeAll();
      await analyzer().analyzeOne(2);
      expect(snapshot(), before);
      final top = base
          .listSync()
          .map((e) => e.path.split(Platform.pathSeparator).last)
          .toList();
      expect(top, [NasiyahAttemptLog.folderName]);
    });

    test('analyzeOne returns one finding and notFound for an unknown number', () async {
      await seed();
      final one = await analyzer().analyzeOne(2);
      expect(one.ok, isTrue);
      expect(one.value!.category, AttemptCategory.testFailure);
      final missing = await analyzer().analyzeOne(99);
      expect(missing.code, AttemptLogCode.notFound);
    });

    test('a tampered entry is refused as corrupt: no findings, nothing changed', () async {
      await seed();
      final f = File('${logDir.path}/entries/000002.json');
      f.writeAsStringSync(f.readAsStringSync().replaceFirst('"outcome', '"outcomX'));
      final before = snapshot();
      final r = await analyzer().analyzeAll();
      expect(r.ok, isFalse);
      expect(r.code, AttemptLogCode.corrupt);
      expect(r.value, isNull);
      expect(snapshot(), before);
    });

    test('a stray file or a missing middle entry is refused as corrupt', () async {
      await seed();
      File('${logDir.path}/entries/notes.txt').writeAsStringSync('hi');
      expect((await analyzer().analyzeAll()).code, AttemptLogCode.corrupt);
      File('${logDir.path}/entries/notes.txt').deleteSync();
      File('${logDir.path}/entries/000003.json').deleteSync();
      expect((await analyzer().analyzeAll()).code, AttemptLogCode.corrupt);
    });

    test('a leftover .tmp file from an interrupted write is ignored', () async {
      await seed();
      File('${logDir.path}/entries/000010.json.tmp').writeAsStringSync('partial');
      final r = await analyzer().analyzeAll();
      expect(r.ok, isTrue, reason: r.message);
      expect(r.value!.entryCount, 9);
    });
  });

  test('the report serialises with the fingerprint and the findings', () {
    final f = run(ex(result: AttemptState.inProgress), [ref(1, 'started')]);
    final report = AttemptAnalysisReport(
        entryCount: 1, logFingerprint: 'a' * 64, findings: [f]);
    final j = jsonDecode(jsonEncode(report.toJson())) as Map<String, dynamic>;
    expect(j.keys.toSet(), {'entryCount', 'logFingerprint', 'findings'});
    final fj = (j['findings'] as List).single as Map<String, dynamic>;
    expect(fj['insufficiency'], 'notFinished');
    expect((fj['supportingEntries'] as List).single['fileName'], '000001.json');
  });
}
