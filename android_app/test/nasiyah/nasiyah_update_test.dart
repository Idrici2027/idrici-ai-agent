import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_exceptions.dart';
import 'package:idrici_ai/backup/backup_zip.dart';
import 'package:idrici_ai/nasiyah/code_release_downloader.dart'
    show NasiyahLoadStatus, NasiyahOutputKind;
import 'package:idrici_ai/nasiyah/manual_zip_loader.dart';
import 'package:idrici_ai/nasiyah/nasiyah_attempt_analysis.dart';
import 'package:idrici_ai/nasiyah/nasiyah_capability_gap_detector.dart';
import 'package:idrici_ai/nasiyah/nasiyah_import_analysis.dart';
import 'package:idrici_ai/nasiyah/nasiyah_lesson_advisor.dart';
import 'package:idrici_ai/nasiyah/nasiyah_lessons.dart';
import 'package:idrici_ai/nasiyah/nasiyah_self_evolution_core.dart';
import 'package:idrici_ai/nasiyah/nasiyah_workspace.dart';
import 'package:idrici_ai/nasiyah/release_zip_reader.dart';
import 'package:idrici_ai/saf/saf_selection_store.dart';
import 'package:idrici_ai/saf/saf_service.dart';

// C58: «حدّثني لهذا الكود» على الوحدات القائمة.
// STATUS: written but NOT executed in the authoring environment (no Flutter/Dart SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_update_test.dart

CapabilityGap gap(String id, CapabilityGapPriority priority) => CapabilityGap(
    id: id,
    title: 'Title $id',
    status: 'missing',
    priority: priority,
    importance: 'needed $id',
    evidence: const [
      CapabilityGapEvidence(source: 'C9', reference: 'x', detail: 'd')
    ]);

/// ZIP stored مبني يدوياً (كما في manual_zip_loader_test).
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

  group('nextZipFileName', () {
    test('increments a trailing number, keeping zero padding', () {
      expect(nextZipFileName('a1.zip'), 'a2.zip');
      expect(nextZipFileName('a9.zip'), 'a10.zip');
      expect(nextZipFileName('a09.zip'), 'a10.zip');
      expect(nextZipFileName('a009.zip'), 'a010.zip');
      expect(nextZipFileName('project-v2.1.zip'), 'project-v2.2.zip');
      expect(nextZipFileName('A7.ZIP'), 'A8.zip');
    });

    test('an unnumbered name counts as the first version', () {
      expect(nextZipFileName('d.zip'), 'd2.zip');
      expect(nextZipFileName('project.zip'), 'project2.zip');
      expect(nextZipFileName('d'), 'd2.zip');
    });

    test('ignores browser copy suffixes and unsafe characters', () {
      expect(nextZipFileName('a1 (1).zip'), 'a2.zip');
      expect(nextZipFileName('/storage/emulated/0/Download/a3.zip'), 'a4.zip');
      expect(nextZipFileName('we:ird*name1.zip'), 'we_ird_name2.zip');
      expect(nextZipFileName('.zip'), 'project2.zip');
    });

    test('handles very long numbers without overflow', () {
      expect(nextZipFileName('a99999999999999999999.zip'),
          'a100000000000000000000.zip');
    });
  });

  group('writeStoredZip nested paths (C58)', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('nested_zip_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('default stays flat-only; nested only with the explicit option', () async {
      final out = File('${dir.path}/x.zip');
      final src = [ZipSource.bytes('a/b.txt', Uint8List.fromList([1, 2, 3]))];
      await expectLater(
          writeStoredZip(out, src), throwsA(isA<BackupWriteException>()));
      await writeStoredZip(out, src, allowNestedPaths: true);
      final reader = await ReleaseZipReader.open(out);
      expect(reader.entries.map((e) => e.name), ['a/b.txt']);
      final bytes = <int>[];
      await for (final c in reader.readEntry(reader.entries.single)) {
        bytes.addAll(c);
      }
      expect(bytes, [1, 2, 3]);
    });

    test('traversal and absolute names stay refused even when nested is allowed',
        () async {
      for (final bad in ['../x', 'a/../x', '/abs', 'a/' '/b', 'a\\b', 'C:x', 'a/']) {
        await expectLater(
            writeStoredZip(File('${dir.path}/y.zip'),
                [ZipSource.bytes(bad, Uint8List(1))], allowNestedPaths: true),
            throwsA(isA<BackupWriteException>()),
            reason: bad);
      }
    });
  });

  group('core.selectDevelopment', () {
    String? fs(Map<String, String> files, String path) => files[path];

    NasiyahSelfEvolutionCore queued(List<CapabilityGap> gaps) {
      final core = NasiyahSelfEvolutionCore();
      core.observeGapReport(CapabilityGapReport(gaps), evidenceRef: 'import:ws-1');
      return core;
    }

    final okFiles = {
      '.github/workflows/build-android.yml': 'on:\n  workflow_call:\n',
    };

    test('picks the developable gap even when a higher-priority gap has no recipe',
        () {
      final core = queued([
        gap('update-action', CapabilityGapPriority.high),
        gap('release-publishing', CapabilityGapPriority.medium),
      ]);
      final sel = core.selectDevelopment(builtInEvolutionRecipes,
          readText: (p) => fs(okFiles, p));
      expect(sel.hasChoice, isTrue);
      expect(sel.proposal!.gapId, 'release-publishing');
      expect(sel.recipe!.files.keys, ['.github/workflows/release-android.yml']);
      expect(sel.skipped.map((s) => s.gapId), ['update-action']);
      expect(sel.skipped.single.reason, contains('استشاري'));
      final text = sel.justification.join('\n');
      expect(text, contains('release-publishing'));
      expect(text, contains('متوسطة'));
      expect(text, contains('import:ws-1'));
      expect(text, contains('دون تعديل أو حذف'));
      expect(text, contains('شرط الإغلاق'));
    });

    test('one development per run: a second developable gap is deferred', () {
      const second = EvolutionDevelopmentRecipe(
          gapId: 'other',
          title: 't',
          rationale: 'r',
          files: {'x.txt': 'x'},
          requiredMarkers: {},
          verification: 'v');
      final core = queued([
        gap('release-publishing', CapabilityGapPriority.high),
        gap('other', CapabilityGapPriority.low),
      ]);
      final sel = core.selectDevelopment([...builtInEvolutionRecipes, second],
          readText: (p) => fs(okFiles, p));
      expect(sel.proposal!.gapId, 'release-publishing');
      expect(sel.skipped.single.gapId, 'other');
      expect(sel.skipped.single.reason, contains('مؤجَّل'));
    });

    test('never overwrites an existing file', () {
      final core = queued([gap('release-publishing', CapabilityGapPriority.high)]);
      final sel = core.selectDevelopment(builtInEvolutionRecipes,
          readText: (p) => fs({
                ...okFiles,
                '.github/workflows/release-android.yml': 'user content',
              }, p));
      expect(sel.hasChoice, isFalse);
      expect(sel.skipped.single.reason, contains('موجود أصلاً'));
    });

    test('an unmet prerequisite blocks the development with its reason', () {
      final core = queued([gap('release-publishing', CapabilityGapPriority.high)]);
      final missing = core.selectDevelopment(builtInEvolutionRecipes,
          readText: (_) => null);
      expect(missing.hasChoice, isFalse);
      expect(missing.skipped.single.reason, contains('شرط مسبق غائب'));
      final noCall = core.selectDevelopment(builtInEvolutionRecipes,
          readText: (p) => fs({
                '.github/workflows/build-android.yml': 'on: push\n',
              }, p));
      expect(noCall.hasChoice, isFalse);
      expect(noCall.skipped.single.reason, contains('workflow_call'));
    });

    test('an empty queue selects nothing and performs no I/O', () {
      var reads = 0;
      final sel = NasiyahSelfEvolutionCore().selectDevelopment(
          builtInEvolutionRecipes, readText: (_) {
        reads++;
        return null;
      });
      expect(sel.hasChoice, isFalse);
      expect(sel.skipped, isEmpty);
      expect(reads, 0);
    });

    test('built-in recipes are create-only and carry their own content gates', () {
      for (final r in builtInEvolutionRecipes) {
        expect(r.files, isNotEmpty);
        for (final entry in r.files.entries) {
          expect(entry.key.startsWith('/'), isFalse);
          expect(entry.key.contains('..'), isFalse);
          for (final marker in r.requiredMarkers[entry.key] ?? const <String>[]) {
            expect(entry.value, contains(marker));
          }
        }
      }
    });
  });

  group('loader.updatePreviousCode (end to end on an isolated workspace)', () {
    late Directory tmp;
    late Directory base;
    late NasiyahWorkspaceManager mgr;
    late NasiyahSelfEvolutionCore core;
    var pickCalls = 0;

    Map<String, String> project({bool buildReusable = true, bool hasRelease = false}) => {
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
                'id': 'release-publishing', 'kind': 'capability',
                'title': 'Release publishing', 'severity': 'high',
                'impact': 'publishes releases',
                'files': ['../.github/workflows/'],
                'all': ['softprops/action-gh-release|gh release create|actions/create-release'],
              },
            ],
          }),
          'repo/android_app/lib/nasiyah/plan_catalog.json': jsonEncode({
            'entries': {
              'release-publishing': {
                'files_modify': <String>[],
                'files_create': ['.github/workflows/release-android.yml'],
                'expected': 'a release is published',
                'test': 'push a tag',
              },
            },
          }),
          'repo/.github/workflows/build-android.yml':
              buildReusable ? 'on:\n  workflow_call:\n' : 'on:\n  push:\n',
          if (hasRelease)
            'repo/.github/workflows/old.yml': 'run: gh release create v1\n',
          'repo/README.md': 'hello\n',
        };

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('nasiyah_update_');
      base = Directory('${tmp.path}/app')..createSync();
      mgr = NasiyahWorkspaceManager(baseDirectory: () async => base);
      core = NasiyahSelfEvolutionCore();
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
          evolution: core,
        ),
      );
    }

    test('adds one development, closes the gap by a later analysis, exports a2.zip + MD',
        () async {
      final files = project();
      final l = loader(files);
      final o = await l.updatePreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.success, reason: o.message);
      expect(pickCalls, 1);

      // الملفان الناتجان
      expect(o.artifacts.map((a) => a.kind),
          [NasiyahOutputKind.zip, NasiyahOutputKind.markdown]);
      expect(o.artifacts.map((a) => a.fileName), ['a2.zip', 'a2_report.md']);
      for (final a in o.artifacts) {
        expect(File(a.path).existsSync(), isTrue);
        expect(a.sizeBytes, File(a.path).lengthSync());
      }
      expect(o.artifacts[0].mimeType, 'application/zip');
      expect(o.artifacts[1].mimeType, 'text/markdown');

      // نسخة العمل: الأصل كما هو والإضافة وحدها
      final ws = (await mgr.open(o.tag!)).value!;
      expect(ws.changedFiles, ['.github/workflows/release-android.yml']);
      for (final e in files.entries) {
        final rel = e.key.substring('repo/'.length);
        expect(ws.baseline[rel], sha256.convert(utf8.encode(e.value)).toString());
        expect(ws.current[rel], ws.baseline[rel]);
      }
      expect(ws.archiveRoot, 'repo');

      // الإغلاق بدليل تحليل لاحق
      expect(core.resolutions.single.gapId, 'release-publishing');
      expect(core.resolutions.single.closedByEvidenceRef, 'update:${ws.id}');
      expect(core.propose().where((p) => p.gapId != null), isEmpty);

      // ZIP: كل ملفات الأصل + الإضافة تحت الجذر الأصلي، بمحتوى مطابق
      final reader = await ReleaseZipReader.open(File(o.artifacts[0].path));
      final names = reader.entries.map((e) => e.name).toSet();
      expect(names,
          {...files.keys, 'repo/.github/workflows/release-android.yml'});
      final added = reader.entries
          .firstWhere((e) => e.name == 'repo/.github/workflows/release-android.yml');
      final addedBytes = <int>[];
      await for (final c in reader.readEntry(added)) {
        addedBytes.addAll(c);
      }
      final content = utf8.decode(addedBytes);
      expect(content, builtInEvolutionRecipes.single.files.values.single);
      expect(content, contains('gh release create'));

      // التقرير
      final md = File(o.artifacts[1].path).readAsStringSync();
      expect(md, contains('# تقرير التطوير — a2.zip'));
      expect(md, contains('`a1.zip`'));
      expect(md, contains('release-publishing'));
      expect(md, contains('2026-11-26T09:00:00.000Z'));
      expect(md, contains('✓'));
      expect(md, isNot(contains('✗')));
      expect(md, contains('لم يُحذف أو يُعدَّل أي ملف'));
    });

    test('reuses the previously imported workspace without asking for the file again',
        () async {
      final l = loader(project());
      final imported = await l.loadPreviousCode((_) {});
      expect(imported.status, NasiyahLoadStatus.success);
      expect(pickCalls, 1);
      expect(core.propose().single.gapId, 'release-publishing');

      final o = await l.updatePreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.success, reason: o.message);
      expect(pickCalls, 1); // لم يُطلب الملف ثانية
      expect(o.tag, imported.tag);
      expect(o.artifacts.map((a) => a.fileName), ['a2.zip', 'a2_report.md']);
    });

    test('a modified workspace is not reused: the next update asks for a ZIP again',
        () async {
      final l = loader(project());
      await l.updatePreviousCode((_) {});
      expect(pickCalls, 1);
      final again = loader(project(), displayName: 'a2.zip');
      final o = await again.updatePreviousCode((_) {});
      expect(pickCalls, 2);
      expect(o.artifacts.map((a) => a.fileName), ['a3.zip', 'a3_report.md']);
    });

    test('no developable gap: nothing is written and no ZIP is produced', () async {
      final l = loader(project(hasRelease: true));
      final o = await l.updatePreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.noDevelopment);
      expect(o.artifacts, isEmpty);
      final ws = (await mgr.open(o.tag!)).value!;
      expect(ws.changedFiles, isEmpty);
      expect(Directory('${ws.rootPath}/outputs').existsSync(), isFalse);
    });

    test('an unmet prerequisite is reported and nothing is changed', () async {
      final l = loader(project(buildReusable: false));
      final o = await l.updatePreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.noDevelopment);
      expect(o.message, contains('workflow_call'));
      expect(o.artifacts, isEmpty);
      expect((await mgr.open(o.tag!)).value!.changedFiles, isEmpty);
    });

    test('requires the shared analyzer and queue', () async {
      final bare = NasiyahManualZipLoader(
          saf: SafService(store: InMemorySafSelectionStore(), isAndroid: true),
          workspaces: mgr,
          tempDirectory: () async => tmp);
      final o = await bare.updatePreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.failed);
      expect(pickCalls, 0);
    });

    test('a cancelled picker changes nothing', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel(SafService.channelName),
              (call) async => {'result': 'cancelled'});
      Future<Directory> baseDir() async => base;
      final l = NasiyahManualZipLoader(
        saf: SafService(store: InMemorySafSelectionStore(), isAndroid: true),
        workspaces: mgr,
        tempDirectory: () async => tmp,
        analyzer: NasiyahImportAnalyzer(
            workspaces: mgr,
            attempts: NasiyahAttemptAnalyzer(baseDirectory: baseDir),
            lessons: NasiyahLessonMiner(baseDirectory: baseDir),
            advisor: NasiyahLessonAdvisor(baseDirectory: baseDir),
            evolution: core),
      );
      final o = await l.updatePreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.cancelled);
      expect(o.artifacts, isEmpty);
    });
  });

  group('workspace archive root (C58)', () {
    test('is remembered in the record and survives writeFile; unsafe values are dropped',
        () async {
      final tmp = Directory.systemTemp.createTempSync('ws_root_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final src = Directory('${tmp.path}/src')..createSync();
      File('${src.path}/a.txt').writeAsStringSync('a');
      final mgr = NasiyahWorkspaceManager(
          baseDirectory: () async => Directory('${tmp.path}/app')..createSync());
      final ok = await mgr.create(
          stableSource: src, sourceLabel: 'l', archiveRoot: 'repo-main');
      expect(ok.value!.archiveRoot, 'repo-main');
      await mgr.writeFile(ok.value!.id, 'b.txt', utf8.encode('b'));
      expect((await mgr.open(ok.value!.id)).value!.archiveRoot, 'repo-main');
      final bad = await mgr.create(
          stableSource: src, sourceLabel: 'l', archiveRoot: '../evil');
      expect(bad.value!.archiveRoot, isNull);
    });
  });
}
