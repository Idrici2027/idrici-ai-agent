import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_zip.dart' show crc32Update;
import 'package:idrici_ai/nasiyah/code_release_downloader.dart'
    show NasiyahLoadStatus, NasiyahOutputKind;
import 'package:idrici_ai/nasiyah/manual_zip_loader.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_analysis.dart';
import 'package:idrici_ai/nasiyah/nasiyah_change_generator.dart';
import 'package:idrici_ai/nasiyah/nasiyah_code_editor.dart';
import 'package:idrici_ai/nasiyah/nasiyah_developer.dart';
import 'package:idrici_ai/nasiyah/nasiyah_model_connection.dart';
import 'package:idrici_ai/nasiyah/nasiyah_import_analysis.dart';
import 'package:idrici_ai/nasiyah/nasiyah_lesson_advisor.dart';
import 'package:idrici_ai/nasiyah/nasiyah_lessons.dart';
import 'package:idrici_ai/nasiyah/nasiyah_test_runner.dart';
import 'package:idrici_ai/nasiyah/nasiyah_workspace.dart';
import 'package:idrici_ai/nasiyah/release_zip_reader.dart';
import 'package:idrici_ai/saf/saf_selection_store.dart';
import 'package:idrici_ai/saf/saf_service.dart';

// F60: دورة تطوير عامة («طوّر الكود») على نسخة عمل معزولة: اكتشاف نقص، توليد
// تعديل (محلي)، تطبيق عبر محرك التعديل، بوابات تحقق، تشغيل اختبارات، تصدير ZIP.
// STATUS: written but NOT executed in the authoring environment (no Flutter/Dart SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_develop_test.dart

// F61: سبب إعادة كتابة هذا الملف: دورة «طوّر الكود» لم تعد تقبل المولّد المحلي
// ولا اختباراً شكلياً ولا تعتبر اختباراً غير مُنفَّذ نجاحاً. اختبارات F60 الثلاثة
// (نجاح بمولّد محلي، فشل اختبار، لا نقص) استُبدلت بما يقابلها في السلوك الجديد.
// تنبيه صدق: مشغّل الاختبارات أدناه **مزيف للتجارب** (يقرأ ملفات نسخة العمل
// ويحكم)، فهو يثبت منطق الدورة لا تشغيل Flutter الحقيقي.

/// مشغّل مزيف: ينجح فقط إن وُجد lib/feature_*.dart يحوي القيمة الصحيحة.
class _FakeTestRunner implements NasiyahTestRunner {
  _FakeTestRunner({this.executed = true});
  final bool executed;
  int calls = 0;

  @override
  Future<NasiyahTestRun> run({
    required NasiyahWorkspace ws,
    required List<String> testPaths,
  }) async {
    calls++;
    if (!executed) {
      return const NasiyahTestRun(
          command: 'flutter test', exitCode: null,
          output: 'تعذّر تشغيل flutter', executed: false);
    }
    var ok = testPaths.isNotEmpty;
    for (final t in testPaths) {
      final f = File('${ws.filesPath}/$t');
      if (!f.existsSync()) ok = false;
    }
    final lib = Directory('${ws.filesPath}/android_app/lib');
    for (final e in lib.listSync(recursive: true)) {
      if (e is File && e.path.contains('feature_') && e.path.endsWith('.dart')) {
        if (!e.readAsStringSync().contains('=> 42')) ok = false;
      }
    }
    return NasiyahTestRun(
      command: 'flutter test ${testPaths.join(' ')}',
      exitCode: ok ? 0 : 1,
      output: ok ? 'All tests passed!' : 'Expected: <42>\n  Actual: <0>\nSome tests failed.',
      executed: true,
    );
  }
}

/// نموذج مزيف مبرمج: يعيد ردوداً محددة لكل طلب (لا شبكة).
class _ScriptedModel implements NasiyahModelChangeGenerator {
  _ScriptedModel(this.onGenerate, [this.onRepair]);
  final NasiyahGenerationOutcome Function(NasiyahChangeRequest, int) onGenerate;
  final NasiyahGenerationOutcome Function(NasiyahRepairRequest, int)? onRepair;
  int generateCalls = 0;
  int repairCalls = 0;
  String? configError;

  @override
  String get label => 'scripted/fake';
  @override
  int get requestsSent => generateCalls + repairCalls;
  @override
  Future<String?> availabilityError() async => configError;

  @override
  Future<NasiyahGenerationOutcome> generateFor(NasiyahChangeRequest request,
      {NasiyahCancelToken? cancel}) async =>
      onGenerate(request, ++generateCalls);

  @override
  Future<NasiyahGenerationOutcome> repair(NasiyahRepairRequest request,
      {NasiyahCancelToken? cancel}) async {
    final r = onRepair;
    if (r == null) {
      return const NasiyahGenerationOutcome.failure('no repair scripted');
    }
    return r(request, ++repairCalls);
  }

  @override
  Future<NasiyahGenerationOutcome> generate({
    required String workspaceId, required String problemId,
    required String problemTitle, required String problemImportance,
    required String appRootRelative, required List<String> constraints,
    required Map<String, String> contextFiles,
  }) async => const NasiyahGenerationOutcome.failure('unused');
}

String _featureLib(String cls, String value) => 'class $cls {\n  int value() => $value;\n}\n';
String _featureTest(String cls, String file, String expected) =>
    "import 'package:flutter_test/flutter_test.dart';\n"
    "import 'package:sample/$file.dart';\n"
    "void main() {\n  test('$cls value', () {\n    expect($cls().value(), $expected);\n  });\n}\n";

NasiyahGenerationOutcome _okFeature(String cls, String file, {String value = '42'}) =>
    NasiyahGenerationOutcome.ok([
      CodeEdit.create('android_app/lib/$file.dart', _featureLib(cls, value)),
      CodeEdit.create('android_app/test/${file}_test.dart', _featureTest(cls, file, '42')),
    ], 'adds $cls', usedExternalModel: true);

Uint8List zipOf(Map<String, String> files) {
  final b = BytesBuilder();
  void u16(int v) => b.add([v & 255, (v >> 8) & 255]);
  void u32(int v) =>
      b.add([v & 255, (v >> 8) & 255, (v >> 16) & 255, (v >> 24) & 255]);
  final names = <List<int>>[];
  final offsets = <int>[];
  final crcs = <int>[];
  final sizes = <int>[];
  for (final e in files.entries) {
    final name = utf8.encode(e.key);
    final data = utf8.encode(e.value);
    final crc = crc32Update(0, data);
    offsets.add(b.length);
    crcs.add(crc);
    sizes.add(data.length);
    names.add(name);
    b.add([0x50, 0x4B, 3, 4]);
    u16(20); u16(0); u16(0); u16(0); u16(0);
    u32(crc); u32(data.length); u32(data.length);
    u16(name.length); u16(0);
    b.add(name);
    b.add(data);
  }
  final cdOff = b.length;
  for (var i = 0; i < names.length; i++) {
    b.add([0x50, 0x4B, 1, 2]);
    u16(20); u16(20); u16(0); u16(0); u16(0); u16(0);
    u32(crcs[i]); u32(sizes[i]); u32(sizes[i]);
    u16(names[i].length); u16(0); u16(0); u16(0); u16(0);
    u32(0); u32(offsets[i]);
    b.add(names[i]);
  }
  final cdSize = b.length - cdOff;
  b.add([0x50, 0x4B, 5, 6]);
  u16(0); u16(0); u16(names.length); u16(names.length);
  u32(cdSize); u32(cdOff); u16(0);
  return b.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('loader.developPreviousCode (F60 end to end)', () {
    late Directory tmp;
    late Directory base;
    late NasiyahWorkspaceManager mgr;
    var pickCalls = 0;

    Map<String, String> project() => {
          'repo/android_app/pubspec.yaml': 'name: sample\n',
          'repo/android_app/lib/a.dart': 'class Foo {}\n',
          'repo/android_app/lib/nasiyah/inventory_spec.json': jsonEncode({
            'checks': [
              {
                'id': 'cap-ok', 'kind': 'capability', 'title': 'Foo exists',
                'severity': 'high', 'impact': 'i',
                'files': ['lib/'], 'all': ['class Foo'],
              },
              {
                'id': 'gap-x', 'kind': 'capability', 'title': 'Feature X',
                'severity': 'medium', 'impact': 'needed',
                'files': ['lib/'], 'all': ['FeatureX'],
              },
            ],
          }),
          'repo/android_app/lib/nasiyah/plan_catalog.json': jsonEncode({
            'entries': {
              'gap-x': {
                'files_modify': <String>[],
                'files_create': ['test/nasiyah/generated/gap_x_test.dart'],
                'expected': 'feature x',
                'test': 'unit',
              },
            },
          }),
          'repo/README.md': 'hello\n',
        };

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('nasiyah_develop_');
      base = Directory('${tmp.path}/app')..createSync();
      mgr = NasiyahWorkspaceManager(baseDirectory: () async => base);
      pickCalls = 0;
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel(SafService.channelName), null);
      tmp.deleteSync(recursive: true);
    });

    NasiyahManualZipLoader loader(Map<String, String> files,
        {String displayName = 'a1.zip'}) {
      final picked = File('${tmp.path}/picked.zip')
        ..writeAsBytesSync(zipOf(files));
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(SafService.channelName),
              (call) async {
        if (call.method != 'pickZip') return null;
        pickCalls++;
        return {
          'result': 'selected',
          'path': picked.path,
          'displayName': displayName,
          'size': picked.lengthSync(),
        };
      });
      Future<Directory> baseDir() async => base;
      return NasiyahManualZipLoader(
        saf: SafService(store: InMemorySafSelectionStore(), isAndroid: true),
        workspaces: mgr,
        tempDirectory: () async => tmp,
        clock: () => DateTime.utc(2026, 11, 26, 9, 0),
        analyzer: NasiyahImportAnalyzer(
          workspaces: mgr,
          attempts: NasiyahAttemptAnalyzer(baseDirectory: baseDir),
          lessons: NasiyahLessonMiner(baseDirectory: baseDir),
          advisor: NasiyahLessonAdvisor(baseDirectory: baseDir),
        ),
      );
    }

    Future<NasiyahLoadOutcome> develop(NasiyahManualZipLoader l,
        NasiyahChangeGenerator g, NasiyahTestRunner r,
        {NasiyahDevelopLimits limits = const NasiyahDevelopLimits()}) =>
        l.developPreviousCode((_) {}, generator: g, testRunner: r, limits: limits);

    test('real model edit closes gap-x with evidence and exports a2.zip + MD', () async {
      final l = loader(project());
      final model = _ScriptedModel((req, n) => _okFeature('FeatureX', 'feature_x'));
      final runner = _FakeTestRunner();
      final o = await develop(l, model, runner);
      expect(o.status, NasiyahLoadStatus.success, reason: o.message);
      expect(o.artifacts.map((a) => a.fileName), ['a2.zip', 'a2_report.md']);
      final ws = (await mgr.open(o.tag!)).value!;
      expect(ws.changedFiles, [
        'android_app/lib/feature_x.dart',
        'android_app/test/feature_x_test.dart',
      ]);
      for (final e in project().entries) {
        final rel = e.key.substring('repo/'.length);
        expect(ws.current[rel], ws.baseline[rel]);
      }
      final md = File(o.artifacts[1].path).readAsStringSync();
      expect(md, contains('مرشَّحة للمراجعة فقط'));
      expect(md, contains('gap-x'));
      expect(md, contains('أُغلق بدليل'));
      expect(md, isNot(contains('✗')));
      expect(model.generateCalls, 1);
    });

    test('local generator: diagnostic report only, nothing changed, no zip', () async {
      final l = loader(project());
      final o = await develop(l, const LocalRuleChangeGenerator(), _FakeTestRunner());
      expect(o.status, NasiyahLoadStatus.failed);
      expect(o.message, contains('غير متاح'));
      expect(o.artifacts.map((a) => a.kind), [NasiyahOutputKind.markdown]);
      final ws = (await mgr.open(o.tag!)).value!;
      expect(ws.changedFiles, isEmpty);
    });

    test('no gap: nothing is written and no ZIP is produced', () async {
      final full = project();
      full['repo/android_app/lib/a.dart'] = 'class Foo {}\nclass FeatureX {}\n';
      final o = await develop(loader(full), _ScriptedModel((r, n) => _okFeature('X', 'x')), _FakeTestRunner());
      expect(o.status, NasiyahLoadStatus.noDevelopment);
      expect(o.artifacts, isEmpty);
    });

    test('repair loop: failing test -> model repair -> passes -> closed', () async {
      final l = loader(project());
      final model = _ScriptedModel(
        (req, n) => _okFeature('FeatureX', 'feature_x', value: '0'),
        (req, n) => NasiyahGenerationOutcome.ok([
          CodeEdit.modify('android_app/lib/feature_x.dart', 'int value() => 0;', 'int value() => 42;'),
        ], 'fix value', usedExternalModel: true),
      );
      final runner = _FakeTestRunner();
      final o = await develop(l, model, runner);
      expect(o.status, NasiyahLoadStatus.success, reason: o.message);
      expect(model.repairCalls, 1);
      expect(runner.calls, 2);
      expect(File(o.artifacts[1].path).readAsStringSync(), contains('#1'));
    });

    test('repair limit exceeded: everything is rolled back, no zip', () async {
      final l = loader(project());
      final model = _ScriptedModel(
        (req, n) => _okFeature('FeatureX', 'feature_x', value: '0'),
        (req, n) => NasiyahGenerationOutcome.ok([
          CodeEdit.modify('android_app/lib/feature_x.dart',
              n == 1 ? 'int value() => 0;' : 'int value() => 0;', 'int value() => 0; // try $n'),
        ], 'still wrong', usedExternalModel: true),
      );
      final o = await develop(l, model, _FakeTestRunner(),
          limits: const NasiyahDevelopLimits(maxRepairAttempts: 2));
      expect(o.status, NasiyahLoadStatus.failed);
      expect(o.artifacts.map((a) => a.kind), [NasiyahOutputKind.markdown]);
      expect(model.repairCalls, lessThanOrEqualTo(2));
      final ws = (await mgr.open(o.tag!)).value!;
      expect(ws.changedFiles, isEmpty, reason: 'rollback must restore baseline');
      expect(File('${ws.filesPath}/android_app/lib/feature_x.dart').existsSync(), isFalse);
    });

    test('tests that did not execute never count as success', () async {
      final l = loader(project());
      final o = await develop(l,
          _ScriptedModel((r, n) => _okFeature('FeatureX', 'feature_x')),
          _FakeTestRunner(executed: false));
      expect(o.status, NasiyahLoadStatus.failed);
      expect(o.artifacts.every((a) => a.kind == NasiyahOutputKind.markdown), isTrue);
      expect((await mgr.open(o.tag!)).value!.changedFiles, isEmpty);
    });

    test('no test tools + allowUnexecutedTests: closes via static verification, '
        'declares tests were NOT executed', () async {
      final files = project()
        ..['repo/android_app/pubspec.yaml'] =
            'name: sample\ndev_dependencies:\n  flutter_test:\n    sdk: flutter\n';
      final l = loader(files);
      final o = await develop(
          l,
          _ScriptedModel((r, n) => _okFeature('FeatureX', 'feature_x')),
          _FakeTestRunner(executed: false),
          limits: const NasiyahDevelopLimits(allowUnexecutedTests: true));
      expect(o.status, NasiyahLoadStatus.success, reason: o.message);
      expect(o.skippedStages, ['test']);
      expect(o.warnings.join(' '), contains('لم تُنفَّذ'));
      final md = File(o.artifacts[1].path).readAsStringSync();
      expect(md, contains('الاختبارات لم تُنفَّذ'));
      expect(md, contains('التحقق الساكن'));
      expect(md, isNot(contains('الاختبارات نجحت')));
    });

    test('analysis that cannot discover gaps is a failure, not "no gaps"', () async {
      final files = project()
        ..remove('repo/android_app/lib/nasiyah/inventory_spec.json');
      final o = await develop(loader(files),
          _ScriptedModel((r, n) => _okFeature('FeatureX', 'feature_x')),
          _FakeTestRunner());
      expect(o.status, NasiyahLoadStatus.failed);
      expect(o.message, contains('فشل التحليل'));
      expect(o.artifacts, isEmpty);
    });

    test('model unavailable: stops, changes nothing', () async {
      final l = loader(project());
      final model = _ScriptedModel((r, n) => const NasiyahGenerationOutcome.failure(
          'تعذّر الاتصال', failure: NasiyahModelFailure.network));
      final o = await develop(l, model, _FakeTestRunner());
      expect(o.status, NasiyahLoadStatus.failed);
      expect((await mgr.open(o.tag!)).value!.changedFiles, isEmpty);
      expect(model.generateCalls, 1);
    });

    test('invalid model answer is retried with the rejection reason, then accepted', () async {
      final l = loader(project());
      String? seenPrevious;
      final model = _ScriptedModel((req, n) {
        if (n == 1) return const NasiyahGenerationOutcome.failure('الرد ليس JSON صالحاً.');
        seenPrevious = req.previousError;
        return _okFeature('FeatureX', 'feature_x');
      });
      final o = await develop(l, model, _FakeTestRunner());
      expect(o.status, NasiyahLoadStatus.success, reason: o.message);
      expect(seenPrevious, contains('JSON'));
    });

    test('placeholder test is rejected and cannot close a gap', () async {
      final l = loader(project());
      final shallow = NasiyahGenerationOutcome.ok([
        CodeEdit.create('android_app/lib/feature_x.dart', _featureLib('FeatureX', '42')),
        CodeEdit.create('android_app/test/feature_x_test.dart',
            "import 'package:flutter_test/flutter_test.dart';\nvoid main(){ test('t', (){ expect(true, isTrue); }); }\n"),
      ], 'shallow', usedExternalModel: true);
      final o = await develop(l, _ScriptedModel((r, n) => shallow), _FakeTestRunner());
      expect(o.status, NasiyahLoadStatus.failed);
      expect((await mgr.open(o.tag!)).value!.changedFiles, isEmpty);
    });

    test('model request budget is enforced', () async {
      final l = loader(project());
      final model = _ScriptedModel((r, n) => const NasiyahGenerationOutcome.failure('bad'));
      final o = await develop(l, model, _FakeTestRunner(),
          limits: const NasiyahDevelopLimits(maxModelRequests: 2, maxGenerationRetries: 3));
      expect(o.status, NasiyahLoadStatus.failed);
      expect(model.generateCalls, lessThanOrEqualTo(2));
    });

    test('sequential gaps: closes gap-x then re-analyzes and closes gap-y', () async {
      final files = project();
      final spec = jsonDecode(files['repo/android_app/lib/nasiyah/inventory_spec.json']!) as Map;
      (spec['checks'] as List).add({
        'id': 'gap-y', 'kind': 'capability', 'title': 'Feature Y',
        'severity': 'low', 'impact': 'needed', 'files': ['lib/'], 'all': ['FeatureY'],
      });
      files['repo/android_app/lib/nasiyah/inventory_spec.json'] = jsonEncode(spec);
      final cat = jsonDecode(files['repo/android_app/lib/nasiyah/plan_catalog.json']!) as Map;
      (cat['entries'] as Map)['gap-y'] = {
        'files_modify': <String>[],
        'files_create': ['test/nasiyah/generated/gap_y_test.dart'],
        'expected': 'feature y', 'test': 'unit',
      };
      files['repo/android_app/lib/nasiyah/plan_catalog.json'] = jsonEncode(cat);
      final order = <String>[];
      final model = _ScriptedModel((req, n) {
        order.add(req.problemId);
        return req.problemId == 'gap-x'
            ? _okFeature('FeatureX', 'feature_x')
            : _okFeature('FeatureY', 'feature_y');
      });
      final o = await develop(loader(files), model, _FakeTestRunner());
      expect(o.status, NasiyahLoadStatus.success, reason: o.message);
      expect(order, ['gap-x', 'gap-y']);
      final ws = (await mgr.open(o.tag!)).value!;
      expect(ws.changedFiles.length, 4);
    });

    test('original picked zip is never modified', () async {
      final l = loader(project());
      final before = File('${tmp.path}/picked.zip').readAsBytesSync();
      await develop(l, _ScriptedModel((r, n) => _okFeature('FeatureX', 'feature_x')), _FakeTestRunner());
      expect(File('${tmp.path}/picked.zip').readAsBytesSync(), before);
    });
  });
}

