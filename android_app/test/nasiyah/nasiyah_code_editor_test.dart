import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_code_editor.dart';
import 'package:idrici_ai/nasiyah/nasiyah_workspace.dart';

// F60: محرك تعديل الكود العام (إنشاء/تعديل مع تحقق وتراجع).
// STATUS: written but NOT executed in the authoring environment (no Flutter/Dart SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_code_editor_test.dart

void main() {
  group('NasiyahCodeEditor.pathError', () {
    test('accepts safe relative paths', () {
      expect(NasiyahCodeEditor.pathError('lib/a.dart'), isNull);
      expect(NasiyahCodeEditor.pathError('a/b/c.txt'), isNull);
      expect(NasiyahCodeEditor.pathError('test/x_test.dart'), isNull);
      expect(NasiyahCodeEditor.pathError('android_app/lib/a.dart'), isNull);
    });

    test('rejects unsafe paths', () {
      expect(NasiyahCodeEditor.pathError(''), isNotNull);
      expect(NasiyahCodeEditor.pathError('/abs'), isNotNull);
      expect(NasiyahCodeEditor.pathError('../x'), isNotNull);
      expect(NasiyahCodeEditor.pathError('a/../b'), isNotNull);
      expect(NasiyahCodeEditor.pathError('a\\b'), isNotNull);
      expect(NasiyahCodeEditor.pathError('C:x'), isNotNull);
      expect(NasiyahCodeEditor.pathError('a//b'), isNotNull);
    });
  });

  group('NasiyahCodeEditor apply', () {
    late Directory tmp;
    late Directory src;
    late NasiyahWorkspaceManager mgr;

    Future<NasiyahWorkspace> makeWorkspace(Map<String, String> files,
        {String label = 'manual-zip:x.zip'}) async {
      final d = Directory('${tmp.path}/src_${files.hashCode}')..createSync();
      files.forEach((rel, content) {
        final f = File('${d.path}/$rel');
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(content);
      });
      final created = await mgr.create(stableSource: d, sourceLabel: label);
      return created.value!;
    }

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('editor_');
      src = Directory('${tmp.path}/src')..createSync();
      File('${src.path}/lib/a.dart').writeAsStringSync('class Foo {}\n');
      File('${src.path}/README.md').writeAsStringSync('# Project\nHello\n');
      mgr = NasiyahWorkspaceManager(
          baseDirectory: () async => Directory('${tmp.path}/app')..createSync());
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    test('creates a new file and modifies an existing one', () async {
      final ws = await makeWorkspace({
        'lib/a.dart': 'class Foo {}\n',
        'README.md': '# Project\nHello\n',
      });
      final editor = NasiyahCodeEditor(mgr);
      final result = await editor.apply(ws.id, [
        const CodeEdit.create('lib/b.dart', 'class B {}\n'),
        const CodeEdit.modify('README.md', 'Hello', 'Hello World'),
      ]);
      expect(result.ok, isTrue);
      expect(result.applied.length, 2);
      final after = (await mgr.open(ws.id)).value!;
      expect(after.changedFiles, ['README.md', 'lib/b.dart']);
      expect(File('${after.filesPath}/lib/b.dart').readAsStringSync(),
          'class B {}\n');
      expect(File('${after.filesPath}/README.md').readAsStringSync(),
          '# Project\nHello World\n');
    });

    test('rejects unsafe paths before writing anything', () async {
      final ws = await makeWorkspace({'lib/a.dart': 'x\n'});
      final editor = NasiyahCodeEditor(mgr);
      final result = await editor.apply(ws.id, [
        const CodeEdit.create('../evil.txt', 'x'),
      ]);
      expect(result.ok, isFalse);
      expect((await mgr.open(ws.id)).value!.changedFiles, isEmpty);
    });

    test('rejects creating over an existing file', () async {
      final ws = await makeWorkspace({'README.md': 'x\n'});
      final editor = NasiyahCodeEditor(mgr);
      final result = await editor.apply(ws.id, [
        const CodeEdit.create('README.md', 'y'),
      ]);
      expect(result.ok, isFalse);
      expect((await mgr.open(ws.id)).value!.changedFiles, isEmpty);
    });

    test('rejects modifying a missing file', () async {
      final ws = await makeWorkspace({'lib/a.dart': 'x\n'});
      final editor = NasiyahCodeEditor(mgr);
      final result = await editor.apply(ws.id, [
        const CodeEdit.modify('lib/zzz.dart', 'a', 'b'),
      ]);
      expect(result.ok, isFalse);
      expect((await mgr.open(ws.id)).value!.changedFiles, isEmpty);
    });

    test('rejects a non-unique original text', () async {
      final ws = await makeWorkspace({'dup.txt': 'same\nsame\n'});
      final editor = NasiyahCodeEditor(mgr);
      final result = await editor.apply(ws.id, [
        const CodeEdit.modify('dup.txt', 'same', 'other'),
      ]);
      expect(result.ok, isFalse);
      expect((await mgr.open(ws.id)).value!.changedFiles, isEmpty);
    });

    test('an invalid edit aborts the whole batch without writing', () async {
      final ws = await makeWorkspace({
        'lib/a.dart': 'class Foo {}\n',
        'README.md': '# Project\nHello\n',
      });
      final editor = NasiyahCodeEditor(mgr);
      final result = await editor.apply(ws.id, [
        const CodeEdit.create('lib/b.dart', 'class B {}\n'),
        const CodeEdit.modify('README.md', 'does-not-exist', 'x'),
      ]);
      expect(result.ok, isFalse);
      expect((await mgr.open(ws.id)).value!.changedFiles, isEmpty);
    });

    test('deleteFile removes only created files and refuses originals', () async {
      final ws = await makeWorkspace({
        'README.md': 'x\n',
      });
      final editor = NasiyahCodeEditor(mgr);
      await editor.apply(ws.id, [const CodeEdit.create('lib/new.dart', 'x')]);
      final delCreated = await mgr.deleteFile(ws.id, 'lib/new.dart');
      expect(delCreated.ok, isTrue);
      final delOriginal = await mgr.deleteFile(ws.id, 'README.md');
      expect(delOriginal.ok, isFalse);
      expect((await mgr.open(ws.id)).value!.changedFiles, isEmpty);
    });
  });
}
