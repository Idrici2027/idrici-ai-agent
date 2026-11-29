import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_analysis.dart';
import 'package:idrici_ai/nasiyah/nasiyah_import_analysis.dart';
import 'package:idrici_ai/nasiyah/nasiyah_lesson_advisor.dart';
import 'package:idrici_ai/nasiyah/nasiyah_lessons.dart';
import 'package:idrici_ai/nasiyah/nasiyah_workspace.dart';

// Import-analysis integration tests. STATUS: written but NOT executed in the
// authoring environment (no Flutter/Dart SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_import_analysis_test.dart

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late Directory source;
  late NasiyahWorkspaceManager mgr;
  late NasiyahImportAnalyzer analyzer;

  void write(String rel, String text) {
    final f = File('${source.path}/$rel');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(text);
  }

  Map<String, String> snapshot(String dir) => {
        for (final e in Directory(dir).listSync(recursive: true))
          if (e is File) e.path.substring(dir.length): e.readAsStringSync(),
      };

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('nasiyah_import_analysis_');
    source = Directory('${tmp.path}/src')..createSync();
    final base = Directory('${tmp.path}/app')..createSync();
    Future<Directory> baseDir() async => base;
    mgr = NasiyahWorkspaceManager(baseDirectory: baseDir);
    analyzer = NasiyahImportAnalyzer(
      workspaces: mgr,
      attempts: NasiyahAttemptAnalyzer(baseDirectory: baseDir),
      lessons: NasiyahLessonMiner(baseDirectory: baseDir),
      advisor: NasiyahLessonAdvisor(baseDirectory: baseDir),
    );
    write('android_app/pubspec.yaml', 'name: sample\n');
    write('android_app/lib/a.dart', 'class Foo {}\n');
    write(
      'android_app/lib/nasiyah/inventory_spec.json',
      jsonEncode({
        'checks': [
          {
            'id': 'cap-ok', 'kind': 'capability', 'title': 'Foo exists',
            'severity': 'high', 'impact': 'i',
            'files': ['lib/'], 'all': ['class Foo'],
          },
          {
            'id': 'cap-missing', 'kind': 'capability', 'title': 'Bar exists',
            'severity': 'high', 'impact': 'needed',
            'files': ['lib/'], 'all': ['class Bar'],
          },
          {
            'id': 'sg-none', 'kind': 'safeguard', 'title': 'No guard',
            'severity': 'low', 'impact': 'j',
            'files': ['lib/'], 'all': ['zzz'],
          },
        ],
      }),
    );
    write(
      'android_app/lib/nasiyah/plan_catalog.json',
      jsonEncode({
        'entries': {
          'cap-missing': {
            'files_modify': ['lib/a.dart'],
            'files_create': <String>[],
            'expected': 'Bar exists',
            'test': 'test bar',
          },
        },
      }),
    );
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  Future<NasiyahWorkspace> importProject() async {
    final created =
        await mgr.create(stableSource: source, sourceLabel: 'manual-zip:t.zip');
    expect(created.ok, isTrue, reason: created.message);
    return created.value!;
  }

  test('chains inventory, plan, gaps and methods over the isolated workspace',
      () async {
    final ws = await importProject();
    final r = await analyzer.analyze(ws.id);
    expect(r.failed, isFalse);
    expect(r.appRootRelative, 'android_app');
    expect(r.inventory!.existing.map((f) => f.id), ['cap-ok']);
    expect(r.inventory!.missingOrIncomplete.map((f) => f.id), ['cap-missing']);
    expect(r.inventory!.weaknesses.map((f) => f.id), ['sg-none']);
    expect(r.plan!.steps.map((s) => s.id), ['cap-missing']);
    expect(r.plan!.unmapped, ['sg-none']);
    expect(r.gaps!.gaps.map((g) => g.id), ['cap-missing']);
    expect(r.methods, isNotNull);
    expect(r.methods!.appliesChanges, isFalse);
    expect(r.workspaceUnchanged, isTrue);
    expect(r.summaryAr(), contains('قراءة فقط'));
    expect(() => jsonEncode(r.toJson()), returnsNormally);
    expect(r.toJson()['read_only'], isTrue);
  });

  test('changes no file of the workspace or of the stable source', () async {
    final ws = await importProject();
    final workspaceBefore = snapshot(ws.filesPath);
    final sourceBefore = snapshot(source.path);
    await analyzer.analyze(ws.id);
    expect(snapshot(ws.filesPath), workspaceBefore);
    expect(snapshot(source.path), sourceBefore);
    final reopened = await mgr.open(ws.id);
    expect(reopened.ok, isTrue);
    expect(reopened.value!.changedFiles, isEmpty);
  });

  test('missing inventory spec is stated, nothing is invented', () async {
    File('${source.path}/android_app/lib/nasiyah/inventory_spec.json')
        .deleteSync();
    final ws = await importProject();
    final r = await analyzer.analyze(ws.id);
    expect(r.failed, isFalse);
    expect(r.inventory, isNull);
    expect(r.plan, isNull);
    expect(r.gaps, isNull);
    expect(r.methods, isNull);
    expect(r.notes.any((n) => n.contains('inventory_spec.json')), isTrue);
    expect(r.workspaceUnchanged, isTrue);
  });

  test('missing plan catalog keeps the inventory but builds no plan', () async {
    File('${source.path}/android_app/lib/nasiyah/plan_catalog.json')
        .deleteSync();
    final ws = await importProject();
    final r = await analyzer.analyze(ws.id);
    expect(r.inventory, isNotNull);
    expect(r.plan, isNull);
    expect(r.gaps, isNull);
    expect(r.notes.any((n) => n.contains('plan_catalog.json')), isTrue);
  });

  test('project with pubspec at the root is analyzed from the root', () async {
    Directory('${source.path}/android_app').deleteSync(recursive: true);
    write('pubspec.yaml', 'name: sample\n');
    write('lib/a.dart', 'class Foo {}\n');
    write(
      'lib/nasiyah/inventory_spec.json',
      jsonEncode({
        'checks': [
          {
            'id': 'cap-ok', 'kind': 'capability', 'title': 'Foo exists',
            'files': ['lib/'], 'all': ['class Foo'],
          },
        ],
      }),
    );
    write('lib/nasiyah/plan_catalog.json', jsonEncode({'entries': {}}));
    final ws = await importProject();
    final r = await analyzer.analyze(ws.id);
    expect(r.appRootRelative, '.');
    expect(r.inventory!.existing.map((f) => f.id), ['cap-ok']);
  });

  test('unknown workspace id fails cleanly without throwing', () async {
    final r = await analyzer.analyze('does-not-exist');
    expect(r.failed, isTrue);
    expect(r.summaryAr(), contains('نسخة العمل'));
  });
}
