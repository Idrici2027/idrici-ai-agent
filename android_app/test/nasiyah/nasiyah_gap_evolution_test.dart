import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_analysis.dart';
import 'package:idrici_ai/nasiyah/nasiyah_capability_gap_detector.dart';
import 'package:idrici_ai/nasiyah/nasiyah_import_analysis.dart';
import 'package:idrici_ai/nasiyah/nasiyah_lesson_advisor.dart';
import 'package:idrici_ai/nasiyah/nasiyah_lessons.dart';
import 'package:idrici_ai/nasiyah/nasiyah_method_suggester.dart';
import 'package:idrici_ai/nasiyah/nasiyah_model_evolution_coordinator.dart';
import 'package:idrici_ai/nasiyah/nasiyah_self_evolution_core.dart';
import 'package:idrici_ai/nasiyah/nasiyah_workspace.dart';

// C57: the discovered capability gap now reaches the existing evolution queue.
// STATUS: written but NOT executed in the authoring environment (no Flutter/Dart SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_gap_evolution_test.dart

CapabilityGap gap(String id, CapabilityGapPriority priority,
        {List<CapabilityGapEvidence> evidence = const []}) =>
    CapabilityGap(
        id: id, title: 'Title $id', status: 'missing', priority: priority,
        importance: 'needed $id', evidence: evidence);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('core: gap report -> evolution queue', () {
    test('opens one gap observation and proposal per gap, high priority first', () {
      final core = NasiyahSelfEvolutionCore();
      final result = core.observeGapReport(
          CapabilityGapReport([
            gap('low-1', CapabilityGapPriority.low),
            gap('high-1', CapabilityGapPriority.high, evidence: const [
              CapabilityGapEvidence(source: 'C9', reference: 'high-1', detail: 'd'),
              CapabilityGapEvidence(source: 'C18', reference: 'high-1', detail: 'd'),
            ]),
          ]),
          evidenceRef: 'import:ws-1');
      expect(result.opened, ['low-1', 'high-1']);
      expect(result.recurring, isEmpty);
      expect(result.resolved, isEmpty);
      final proposals = core.propose();
      expect(proposals.map((p) => p.gapId), ['high-1', 'low-1']);
      expect(proposals.first.priority, CapabilityGapPriority.high);
      expect(proposals.first.evidenceRefs, ['import:ws-1', 'C9:high-1', 'C18:high-1']);
      expect(proposals.first.title, 'Close capability gap: high-1');
    });

    test('attaches C21 suggestions and existing covering methods as references', () {
      final report = CapabilityGapReport([
        gap('g-suggested', CapabilityGapPriority.high),
        gap('g-covered', CapabilityGapPriority.medium),
      ]);
      final methods = const NasiyahMethodSuggester().suggest(
        gapReport: report,
        builtInMethods: const [
          RegisteredMethod(name: 'Existing M', where: 'lib/x.dart', solvesGapIds: ['g-covered']),
        ],
        catalog: const {
          'g-suggested': [
            MethodSuggestion(
              id: 'sugg-1', gapId: 'g-suggested', methodName: 'Method A',
              algorithmName: 'Algo A', problem: 'p', howItWorks: 'h', benefit: 'b',
              whyChosen: 'w', alternatives: [],
              sources: [
                MethodSource(title: 't', publisher: 'p', url: 'https://example.org',
                    kind: MethodSourceKind.officialDoc, supports: 's', checkedOn: '2026-11-24'),
              ],
              howToVerify: 'v'),
          ],
        },
      );
      final core = NasiyahSelfEvolutionCore();
      core.observeGapReport(report, methods: methods, evidenceRef: 'import:ws-1');
      final byGap = {for (final p in core.propose()) p.gapId!: p};
      expect(byGap['g-suggested']!.methodRefs, ['method:sugg-1']);
      expect(byGap['g-covered']!.methodRefs, ['existing-method:Existing M']);
    });

    test('same analysis is idempotent; a different analysis makes the gap recurring', () {
      final core = NasiyahSelfEvolutionCore();
      final report = CapabilityGapReport([gap('g', CapabilityGapPriority.medium)]);
      core.observeGapReport(report, evidenceRef: 'import:ws-1');
      final again = core.observeGapReport(report, evidenceRef: 'import:ws-1');
      expect(again.unchanged, ['g']);
      expect(core.propose().single.occurrences, 1);
      final later = core.observeGapReport(report, evidenceRef: 'import:ws-2');
      expect(later.recurring, ['g']);
      expect(later.opened, isEmpty);
      expect(core.propose().single.occurrences, 2);
      expect(core.observations, hasLength(1));
    });

    test('a gap missing from a later full report is closed with that analysis as evidence', () {
      final core = NasiyahSelfEvolutionCore();
      core.observeGapReport(
          CapabilityGapReport([
            gap('fixed', CapabilityGapPriority.high),
            gap('still', CapabilityGapPriority.high),
          ]),
          evidenceRef: 'import:ws-1');
      final result = core.observeGapReport(
          CapabilityGapReport([gap('still', CapabilityGapPriority.high)]),
          evidenceRef: 'import:ws-2');
      expect(result.resolved, ['fixed']);
      expect(result.recurring, ['still']);
      expect(core.propose().map((p) => p.gapId), ['still']);
      final closed = core.resolutions.single;
      expect(closed.gapId, 'fixed');
      expect(closed.closedByEvidenceRef, 'import:ws-2');
      expect(closed.occurrencesBeforeClosure, 1);
    });

    test('closure never touches non-gap observations', () {
      final core = NasiyahSelfEvolutionCore();
      core.observe(const EvolutionObservation(id: 'task-1', type: EvolutionSignalType.taskFailure,
          summary: 'Tool failed validation', evidenceRef: 'experience:task-1'));
      core.observeGapReport(CapabilityGapReport(const []), evidenceRef: 'import:ws-1');
      expect(core.observations.map((o) => o.id), ['task-1']);
      expect(core.propose().single.title, 'Review capability gap: task-1');
    });

    test('per-turn signals are evicted before discovered gaps', () {
      final core = NasiyahSelfEvolutionCore(maxObservations: 3);
      core.observeGapReport(
          CapabilityGapReport([gap('g', CapabilityGapPriority.high)]),
          evidenceRef: 'import:ws-1');
      for (var i = 0; i < 10; i++) {
        core.observe(EvolutionObservation(id: 'turn-$i',
            type: EvolutionSignalType.missingCapability,
            summary: 'Response verification status: uncertain.',
            evidenceRef: 'verification:turn-$i'));
      }
      expect(core.observations, hasLength(3));
      expect(core.observations.any((o) => o.gapId == 'g'), isTrue);
    });

    test('an empty evidence reference is rejected', () {
      expect(() => NasiyahSelfEvolutionCore().observeGapReport(
          CapabilityGapReport(const []), evidenceRef: ' '), throwsArgumentError);
    });

    test('the existing coordinator delegates to the same core', () {
      final core = NasiyahSelfEvolutionCore();
      final coordinator = NasiyahModelEvolutionCoordinator(core: core);
      coordinator.recordGapReport(
          CapabilityGapReport([gap('g', CapabilityGapPriority.high)]),
          evidenceRef: 'import:ws-1');
      expect(coordinator.pendingProposals().single.gapId, 'g');
      coordinator.recordGapReport(CapabilityGapReport(const []), evidenceRef: 'import:ws-2');
      expect(coordinator.pendingProposals(), isEmpty);
      expect(coordinator.closedGaps().single.gapId, 'g');
    });
  });

  group('import analysis feeds the shared queue', () {
    late Directory tmp;
    late Directory source;
    late NasiyahWorkspaceManager mgr;
    late NasiyahSelfEvolutionCore core;
    late NasiyahImportAnalyzer analyzer;

    void write(String rel, String text) {
      final f = File('${source.path}/$rel');
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(text);
    }

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('nasiyah_gap_evolution_');
      source = Directory('${tmp.path}/src')..createSync();
      final base = Directory('${tmp.path}/app')..createSync();
      Future<Directory> baseDir() async => base;
      mgr = NasiyahWorkspaceManager(baseDirectory: baseDir);
      core = NasiyahSelfEvolutionCore();
      analyzer = NasiyahImportAnalyzer(
        workspaces: mgr,
        attempts: NasiyahAttemptAnalyzer(baseDirectory: baseDir),
        lessons: NasiyahLessonMiner(baseDirectory: baseDir),
        advisor: NasiyahLessonAdvisor(baseDirectory: baseDir),
        evolution: core,
      );
      write('android_app/pubspec.yaml', 'name: sample\n');
      write('android_app/lib/a.dart', 'class Foo {}\n');
      write('android_app/lib/nasiyah/inventory_spec.json', jsonEncode({
        'checks': [
          {'id': 'cap-missing', 'kind': 'capability', 'title': 'Bar exists',
           'severity': 'high', 'impact': 'needed', 'files': ['lib/'], 'all': ['class Bar']},
        ],
      }));
      write('android_app/lib/nasiyah/plan_catalog.json', jsonEncode({
        'entries': {
          'cap-missing': {'files_modify': ['lib/a.dart'], 'files_create': <String>[],
            'expected': 'Bar exists', 'test': 'test bar'},
        },
      }));
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    Future<NasiyahWorkspace> importProject(String label) async {
      final created = await mgr.create(stableSource: source, sourceLabel: label);
      expect(created.ok, isTrue, reason: created.message);
      return created.value!;
    }

    test('the discovered gap is queued; after the code is evolved the next analysis closes it', () async {
      final first = await analyzer.analyze((await importProject('manual-zip:v1.zip')).id);
      expect(first.evolutionSync!.opened, ['cap-missing']);
      expect(first.evolutionProposals.single.gapId, 'cap-missing');
      expect(first.summaryAr(), contains('ربط النقص بالتطور'));
      expect(() => jsonEncode(first.toJson()), returnsNormally);
      expect((first.toJson()['evolution'] as Map)['open_proposals'], 1);

      write('android_app/lib/a.dart', 'class Foo {}\nclass Bar {}\n');
      final second = await analyzer.analyze((await importProject('manual-zip:v2.zip')).id);
      expect(second.evolutionSync!.resolved, ['cap-missing']);
      expect(second.evolutionProposals, isEmpty);
      expect(core.resolutions.single.gapId, 'cap-missing');
      expect(second.workspaceUnchanged, isTrue);
    });

    test('without the shared queue nothing is recorded and behaviour is unchanged', () async {
      final base = Directory('${tmp.path}/app2')..createSync();
      Future<Directory> baseDir() async => base;
      final plain = NasiyahImportAnalyzer(
        workspaces: NasiyahWorkspaceManager(baseDirectory: baseDir),
        attempts: NasiyahAttemptAnalyzer(baseDirectory: baseDir),
        lessons: NasiyahLessonMiner(baseDirectory: baseDir),
        advisor: NasiyahLessonAdvisor(baseDirectory: baseDir),
      );
      final ws = await NasiyahWorkspaceManager(baseDirectory: baseDir)
          .create(stableSource: source, sourceLabel: 'manual-zip:v1.zip');
      final r = await plain.analyze(ws.value!.id);
      expect(r.evolutionSync, isNull);
      expect(r.evolutionProposals, isEmpty);
      expect(r.toJson()['evolution'], isNull);
      expect(r.summaryAr(), isNot(contains('ربط النقص بالتطور')));
    });

    test('a missing inventory spec records nothing and closes nothing', () async {
      await analyzer.analyze((await importProject('manual-zip:v1.zip')).id);
      File('${source.path}/android_app/lib/nasiyah/inventory_spec.json').deleteSync();
      final r = await analyzer.analyze((await importProject('manual-zip:v2.zip')).id);
      expect(r.gaps, isNull);
      expect(r.evolutionSync, isNull);
      expect(core.resolutions, isEmpty);
      expect(core.propose().single.gapId, 'cap-missing');
    });
  });
}
