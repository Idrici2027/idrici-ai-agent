import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_workspace.dart';

// C11 workspace tests. STATUS: written but NOT executed (no Flutter SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_workspace_test.dart

/// لقطة كاملة (مسار → محتوى) لمجلد، لمقارنة المصدر قبل/بعد.
Map<String, String> snapshot(Directory d) {
  final out = <String, String>{};
  for (final e in d.listSync(recursive: true, followLinks: false)) {
    if (e is File) {
      out[e.path.substring(d.path.length)] = base64.encode(e.readAsBytesSync());
    }
  }
  return out;
}

void main() {
  late Directory tmp, src, base;
  late NasiyahWorkspaceManager mgr;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('c11');
    src = Directory('${tmp.path}/stable')..createSync();
    File('${src.path}/a.txt').writeAsStringSync('alpha');
    Directory('${src.path}/lib').createSync();
    File('${src.path}/lib/b.dart').writeAsStringSync('beta');
    base = Directory('${tmp.path}/base')..createSync();
    mgr = NasiyahWorkspaceManager(baseDirectory: () async => base);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<NasiyahWorkspace> make([String id = 'w1']) async {
    final r = await mgr.create(
        stableSource: src, sourceLabel: 'stable v1', id: id);
    expect(r.ok, isTrue, reason: r.message);
    return r.value!;
  }

  group('isolation', () {
    test('create copies files and records source', () async {
      final ws = await make();
      expect(File('${ws.filesPath}/a.txt').readAsStringSync(), 'alpha');
      expect(File('${ws.filesPath}/lib/b.dart').readAsStringSync(), 'beta');
      expect(ws.sourceLabel, 'stable v1');
      expect(ws.fileCount, 2);
      final record = jsonDecode(
          File('${ws.rootPath}/workspace.json').readAsStringSync()) as Map;
      expect(record['source']['label'], 'stable v1');
      expect(record['source']['fingerprint'], ws.sourceFingerprint);
    });

    test('stable source is unchanged by create, edit and discard', () async {
      final before = snapshot(src);
      await make();
      expect((await mgr.writeFile('w1', 'a.txt', utf8.encode('CHANGED'))).ok, isTrue);
      expect((await mgr.writeFile('w1', 'new/c.txt', utf8.encode('new'))).ok, isTrue);
      expect(snapshot(src), before);
      expect((await mgr.discard('w1')).ok, isTrue);
      expect(snapshot(src), before);
      expect(src.existsSync(), isTrue);
    });

    test('editing the workspace does not touch the source and is tracked', () async {
      await make();
      final r = await mgr.writeFile('w1', 'a.txt', utf8.encode('edited'));
      expect(r.ok, isTrue);
      expect(File('${src.path}/a.txt').readAsStringSync(), 'alpha');
      expect(r.value!.changedFiles, ['a.txt']);
      expect((await mgr.open('w1')).ok, isTrue); // still consistent after an edit
      expect((await mgr.verifySourceUnchanged('w1')).ok, isTrue);
    });

    test('unsafe write paths are refused (cannot reach the stable copy)', () async {
      await make();
      final before = snapshot(src);
      for (final p in [
        '../x.txt', '../../stable/a.txt', '/abs.txt', 'a/../../x',
        '', 'a//b', r'a\b', './a', 'C:/x',
      ]) {
        final r = await mgr.writeFile('w1', p, [1]);
        expect(r.code, WorkspaceCode.unsafePath, reason: p);
      }
      expect(snapshot(src), before);
    });

    test('workspace area overlapping the source is refused', () async {
      final inside = NasiyahWorkspaceManager(
          baseDirectory: () async => Directory('${src.path}/inner')..createSync());
      final r = await inside.create(stableSource: src, sourceLabel: 'x', id: 'o1');
      expect(r.code, WorkspaceCode.sourceOverlap);
      expect(Directory('${src.path}/inner/nasiyah_workspaces').existsSync(), isFalse);
    });
  });

  group('integrity', () {
    test('tampered file is detected and the workspace refused', () async {
      final ws = await make();
      File('${ws.filesPath}/a.txt').writeAsStringSync('tampered');
      final i = await mgr.inspect('w1');
      expect(i.status, WorkspaceStatus.corrupt);
      expect((await mgr.open('w1')).code, WorkspaceCode.corrupt);
      expect((await mgr.writeFile('w1', 'a.txt', [1])).ok, isFalse);
    });

    test('missing and extra files make it corrupt', () async {
      final ws = await make();
      File('${ws.filesPath}/lib/b.dart').deleteSync();
      expect((await mgr.inspect('w1')).status, WorkspaceStatus.corrupt);
      await mgr.discard('w1');
      final ws2 = await make('w2');
      File('${ws2.filesPath}/extra.txt').writeAsStringSync('x');
      expect((await mgr.inspect('w2')).status, WorkspaceStatus.corrupt);
    });

    test('missing record is incomplete; broken record is corrupt', () async {
      final ws = await make();
      final rec = File('${ws.rootPath}/workspace.json');
      final text = rec.readAsStringSync();
      rec.writeAsStringSync(text.substring(0, text.length ~/ 2)); // truncated
      expect((await mgr.inspect('w1')).status, WorkspaceStatus.corrupt);
      rec.deleteSync();
      expect((await mgr.inspect('w1')).status, WorkspaceStatus.incomplete);
      expect((await mgr.open('w1')).code, WorkspaceCode.incomplete);
    });

    test('record with wrong id or state is corrupt', () async {
      final ws = await make();
      final rec = File('${ws.rootPath}/workspace.json');
      final m = jsonDecode(rec.readAsStringSync()) as Map<String, dynamic>;
      rec.writeAsStringSync(jsonEncode({...m, 'state': 'building'}));
      expect((await mgr.inspect('w1')).status, WorkspaceStatus.corrupt);
      rec.writeAsStringSync(jsonEncode({...m, 'id': 'other'}));
      expect((await mgr.inspect('w1')).status, WorkspaceStatus.corrupt);
    });

    test('verifySourceUnchanged detects a modified stable copy', () async {
      await make();
      File('${src.path}/a.txt').writeAsStringSync('someone edited stable');
      final r = await mgr.verifySourceUnchanged('w1');
      expect(r.code, WorkspaceCode.sourceChanged);
    });
  });

  group('failure', () {
    test('failure before finalize leaves no workspace and no partial', () async {
      final failing = NasiyahWorkspaceManager(
          baseDirectory: () async => base,
          beforeFinalize: () async => throw StateError('boom'));
      final before = snapshot(src);
      final r = await failing.create(stableSource: src, sourceLabel: 'x', id: 'f1');
      expect(r.ok, isFalse);
      expect(r.code, WorkspaceCode.ioFailure);
      expect((await mgr.list()), isEmpty);
      expect(snapshot(src), before);
    });

    test('leftover .partial is incomplete, refused, and cleaned up', () async {
      Directory('${base.path}/nasiyah_workspaces/p1.partial/source')
          .createSync(recursive: true);
      final all = await mgr.list();
      expect(all.single.status, WorkspaceStatus.incomplete);
      expect((await mgr.open('p1')).ok, isFalse);
      await make('keep');
      expect(await mgr.cleanupIncomplete(), 1);
      expect((await mgr.list()).map((i) => i.id), ['keep']);
      expect((await mgr.open('keep')).ok, isTrue);
    });

    test('invalid sources: missing, empty, symlink, bad id, duplicate', () async {
      expect((await mgr.create(
              stableSource: Directory('${tmp.path}/nope'), sourceLabel: 'x', id: 'a'))
          .code, WorkspaceCode.invalidSource);
      final empty = Directory('${tmp.path}/empty')..createSync();
      expect((await mgr.create(stableSource: empty, sourceLabel: 'x', id: 'a')).code,
          WorkspaceCode.invalidSource);
      Link('${src.path}/link').createSync('${src.path}/a.txt');
      expect((await mgr.create(stableSource: src, sourceLabel: 'x', id: 'a')).code,
          WorkspaceCode.invalidSource);
      Link('${src.path}/link').deleteSync();
      expect((await mgr.create(stableSource: src, sourceLabel: 'x', id: '../evil')).code,
          WorkspaceCode.invalidId);
      await make('dup');
      expect((await mgr.create(stableSource: src, sourceLabel: 'x', id: 'dup')).code,
          WorkspaceCode.alreadyExists);
      expect((await mgr.list()).where((i) => i.id == 'a'), isEmpty);
    });

    test('open/inspect of unknown or malicious id fails safely', () async {
      expect((await mgr.open('ghost')).code, WorkspaceCode.notFound);
      expect((await mgr.open('../stable')).ok, isFalse);
      expect((await mgr.discard('../stable')).code, WorkspaceCode.invalidId);
      expect(src.existsSync(), isTrue);
    });
  });

  group('discard', () {
    test('removes only that workspace, also when corrupt', () async {
      final a = await make('a');
      await make('b');
      File('${a.filesPath}/a.txt').writeAsStringSync('broken');
      expect((await mgr.discard('a')).ok, isTrue);
      expect(Directory(a.rootPath).existsSync(), isFalse);
      expect((await mgr.open('b')).ok, isTrue);
      expect(File('${src.path}/a.txt').readAsStringSync(), 'alpha');
      expect((await mgr.discard('a')).code, WorkspaceCode.notFound);
    });
  });
}
