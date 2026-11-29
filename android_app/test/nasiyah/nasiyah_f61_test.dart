import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:idrici_ai/nasiyah/nasiyah_change_generator.dart';
import 'package:idrici_ai/nasiyah/nasiyah_code_editor.dart';
import 'package:idrici_ai/nasiyah/nasiyah_developer.dart';
import 'package:idrici_ai/nasiyah/nasiyah_model_connection.dart';
import 'package:idrici_ai/nasiyah/nasiyah_test_runner.dart';
import 'package:idrici_ai/nasiyah/nasiyah_workspace.dart';

// F61: اتصال النموذج، حماية المحرك والمساحة، مشغّل الاختبارات، أدلة الإغلاق.
// STATUS: written but NOT executed in the authoring environment (no Flutter/Dart SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_f61_test.dart

const _secret = 'sk-SECRETKEY1234567890';

NasiyahModelClient _client(http.Client c,
    {NasiyahModelProvider provider = NasiyahModelProvider.openaiCompatible,
    String base = 'https://api.example.com/v1',
    int retries = 2,
    String key = _secret,
    List<Duration>? sleeps}) {
  return NasiyahModelClient(
    settings: NasiyahModelSettings(
        provider: provider, baseUrl: base, model: 'm', maxRetries: retries,
        timeoutSeconds: 10),
    secrets: MemoryNasiyahSecretStore(key),
    client: c,
    sleep: (d) async => sleeps?.add(d),
  );
}

http.Response _openai(String text, {String finish = 'stop'}) => http.Response(
    jsonEncode({'choices': [{'message': {'content': text}, 'finish_reason': finish}]}),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'});

void main() {
  group('settings and secrets', () {
    test('clamps limits to safe bounds', () {
      final s = const NasiyahModelSettings(maxRetries: 99, timeoutSeconds: 1, maxTokens: 10).clamped();
      expect(s.maxRetries, NasiyahModelBounds.maxRetriesCap);
      expect(s.timeoutSeconds, NasiyahModelBounds.minTimeoutSeconds);
      expect(s.maxTokens, NasiyahModelBounds.minMaxTokens);
    });

    test('rejects plain http to a remote host, allows localhost', () {
      expect(const NasiyahModelSettings(baseUrl: 'http://evil.com/v1', model: 'm').validate(), isNotNull);
      expect(const NasiyahModelSettings(baseUrl: 'http://localhost:11434/v1', model: 'm').validate(), isNull);
      expect(const NasiyahModelSettings(baseUrl: 'https://a.com', model: '').validate(), isNotNull);
    });

    test('settings file never contains the key; key lives in a separate file', () async {
      final d = Directory.systemTemp.createTempSync('nasiyah_cfg_');
      addTearDown(() => d.deleteSync(recursive: true));
      final store = FileNasiyahSettingsStore(baseDirectory: () async => d);
      final secrets = FileNasiyahSecretStore(baseDirectory: () async => d);
      await store.save(const NasiyahModelSettings(model: 'm', baseUrl: 'https://a.com'));
      await secrets.write(_secret);
      expect(File('${d.path}/${FileNasiyahSettingsStore.fileName}').readAsStringSync(), isNot(contains(_secret)));
      expect(await secrets.read(), _secret);
      await secrets.clear();
      expect(await secrets.read(), isNull);
    });

    test('redactSecrets hides keys, bearer tokens and key params', () {
      final out = redactSecrets('Authorization: Bearer abcdefghijkl sk-ABCDEFGHIJ1234 key=ZZZZZZZZZZ', secret: 'abcdefghijkl');
      expect(out, isNot(contains('abcdefghijkl')));
      expect(out, isNot(contains('sk-ABCDEFGHIJ1234')));
      expect(out, isNot(contains('ZZZZZZZZZZ')));
    });
  });

  group('NasiyahModelClient', () {
    test('openai-compatible success sends bearer header and parses content', () async {
      late http.BaseRequest seen;
      final c = _client(MockClient((req) async {
        seen = req;
        return _openai('{"ok":1}');
      }));
      final r = await c.complete(system: 's', user: 'u');
      expect(r.ok, isTrue);
      expect(r.text, '{"ok":1}');
      expect(seen.headers['Authorization'], 'Bearer $_secret');
      expect(seen.url.toString(), 'https://api.example.com/v1/chat/completions');
    });

    test('anthropic and gemini request shapes and parsing', () async {
      final a = _client(MockClient((req) async {
        expect(req.headers['x-api-key'], _secret);
        expect(req.headers['anthropic-version'], isNotNull);
        return http.Response(jsonEncode({'content': [{'type': 'text', 'text': 'hi'}], 'stop_reason': 'end_turn'}), 200);
      }), provider: NasiyahModelProvider.anthropic, base: 'https://api.anthropic.com');
      expect((await a.complete(system: 's', user: 'u')).text, 'hi');
      final g = _client(MockClient((req) async {
        expect(req.headers['x-goog-api-key'], _secret);
        expect(req.url.toString(), isNot(contains(_secret)));
        return http.Response(jsonEncode({'candidates': [{'content': {'parts': [{'text': 'yo'}]}, 'finishReason': 'STOP'}]}), 200);
      }), provider: NasiyahModelProvider.gemini, base: 'https://generativelanguage.googleapis.com');
      expect((await g.complete(system: 's', user: 'u')).text, 'yo');
    });

    test('429 is retried (Retry-After capped) then succeeds', () async {
      var n = 0;
      final sleeps = <Duration>[];
      final c = _client(MockClient((req) async {
        n++;
        if (n < 3) return http.Response('slow down', 429, headers: {'retry-after': '999'});
        return _openai('done');
      }), sleeps: sleeps);
      final r = await c.complete(system: 's', user: 'u');
      expect(r.ok, isTrue);
      expect(r.attempts, 3);
      expect(sleeps.every((d) => d.inSeconds <= NasiyahModelBounds.maxRetryAfterSeconds), isTrue);
    });

    test('rate limit persists: bounded retries then rateLimited failure', () async {
      var n = 0;
      final c = _client(MockClient((req) async { n++; return http.Response('x', 429); }), retries: 2);
      final r = await c.complete(system: 's', user: 'u');
      expect(r.failure, NasiyahModelFailure.rateLimited);
      expect(n, 3);
    });

    test('401 is not retried and the key never appears in the message', () async {
      var n = 0;
      final c = _client(MockClient((req) async { n++; return http.Response('bad key $_secret', 401); }));
      final r = await c.complete(system: 's', user: 'u');
      expect(r.failure, NasiyahModelFailure.refused);
      expect(n, 1);
      expect(r.message, isNot(contains(_secret)));
    });

    test('network error is retried then reported without the key', () async {
      var n = 0;
      final c = _client(MockClient((req) async { n++; throw SocketException('down $_secret'); }), retries: 1);
      final r = await c.complete(system: 's', user: 'u');
      expect(r.failure, NasiyahModelFailure.network);
      expect(n, 2);
      expect(r.message, isNot(contains(_secret)));
    });

    test('truncated, empty, non-JSON and content-filter replies are failures', () async {
      expect((await _client(MockClient((_) async => _openai('part', finish: 'length')), retries: 0)
          .complete(system: 's', user: 'u')).failure, NasiyahModelFailure.truncated);
      expect((await _client(MockClient((_) async => _openai('  ')), retries: 0)
          .complete(system: 's', user: 'u')).failure, NasiyahModelFailure.emptyReply);
      expect((await _client(MockClient((_) async => http.Response('<html>', 200)), retries: 0)
          .complete(system: 's', user: 'u')).failure, NasiyahModelFailure.badResponse);
      expect((await _client(MockClient((_) async => _openai('x', finish: 'content_filter')), retries: 0)
          .complete(system: 's', user: 'u')).failure, NasiyahModelFailure.refused);
    });

    test('missing key for a remote host is reported before any request', () async {
      var n = 0;
      final c = _client(MockClient((_) async { n++; return _openai('x'); }), key: '');
      final r = await c.complete(system: 's', user: 'u');
      expect(r.failure, NasiyahModelFailure.noKey);
      expect(n, 0);
    });

    test('cancel stops a pending request', () async {
      final never = Completer<http.Response>();
      final c = _client(MockClient((_) => never.future), retries: 0);
      final token = NasiyahCancelToken();
      final f = c.complete(system: 's', user: 'u', cancel: token);
      token.cancel();
      expect((await f).failure, NasiyahModelFailure.cancelled);
    });

    test('testConnection reports status updates', () async {
      final seen = <NasiyahConnectionPhase>[];
      final c = NasiyahModelClient(
        settings: const NasiyahModelSettings(baseUrl: 'https://a.com/v1', model: 'm'),
        secrets: MemoryNasiyahSecretStore('k1234567'),
        client: MockClient((_) async => _openai('OK')),
        onStatus: (s) => seen.add(s.phase),
      );
      expect((await c.testConnection()).ok, isTrue);
      expect(seen.last, NasiyahConnectionPhase.connected);
    });
  });

  group('LlmChangeGenerator', () {
    test('turns a model reply into validated edits; invalid reply is a failure', () async {
      final good = jsonEncode({'rationale': 'r', 'edits': [
        {'kind': 'create', 'path': 'lib/b.dart', 'content': 'class B {}'}]});
      final gen = LlmChangeGenerator(client: _client(MockClient((_) async => _openai(good))));
      final req = const NasiyahChangeRequest(
          workspaceId: 'w', projectDescription: 'p', problemId: 'g', problemTitle: 't',
          problemImportance: 'i', goal: 'goal', appRootRelative: '.', constraints: ['c'],
          successCriteria: ['s'], contextFiles: {'lib/a.dart': 'class A {}'});
      final ok = await gen.generateFor(req);
      expect(ok.ok, isTrue);
      final bad = await LlmChangeGenerator(client: _client(MockClient((_) async => _openai('not json'))))
          .generateFor(req);
      expect(bad.ok, isFalse);
      expect(bad.failure, isNull);
    });

    test('prompt carries the required sections and never any key', () {
      final req = const NasiyahChangeRequest(
          workspaceId: 'w', projectDescription: 'desc', problemId: 'g1', problemTitle: 'T',
          problemImportance: 'high', goal: 'close it', appRootRelative: 'android_app',
          constraints: ['do not leave workspace'], successCriteria: ['new test passes'],
          contextFiles: {'lib/a.dart': 'class A {}'}, relatedTests: ['test/a_test.dart']);
      final u = NasiyahPromptBuilder.buildUser(req);
      for (final part in ['desc', 'g1', 'close it', 'do not leave workspace', 'new test passes',
        'lib/a.dart', 'class A {}', 'test/a_test.dart']) {
        expect(u, contains(part));
      }
      expect(NasiyahPromptBuilder.systemPrompt, contains('never delete'));
      expect(NasiyahPromptBuilder.systemPrompt, contains('expect(true, isTrue)'));
    });
  });

  group('evidence helpers', () {
    test('shallow test detection', () {
      expect(NasiyahEvidence.shallowTestReason("void main(){ expect(true, isTrue); }", 'p'), isNotNull);
      expect(NasiyahEvidence.shallowTestReason("import 'package:p/a.dart';\nvoid main(){ test('t',(){ expect(A().x, 1); }); }", 'p'), isNull);
      expect(NasiyahEvidence.shallowTestReason("void main(){ test('t',(){ expect(1+1, 2); }); }", 'p'), isNotNull);
    });

    test('lost declarations are detected unless re-declared elsewhere', () {
      final lost = NasiyahEvidence.lostDeclarations(
          {'a.dart': 'class Foo {}\nint helper() {\n  return 1;\n}\n'},
          {'a.dart': 'class Foo {}\n'});
      expect(lost['a.dart'], contains('helper'));
      final moved = NasiyahEvidence.lostDeclarations(
          {'a.dart': 'int helper() {\n  return 1;\n}\n'},
          {'a.dart': 'class Z {}\n', 'b.dart': 'int helper() {\n  return 1;\n}\n'});
      expect(moved, isEmpty);
    });

    test('limits are clamped to hard ceilings', () {
      final l = const NasiyahDevelopLimits(maxChanges: 999, maxRepairAttempts: 99, maxModelRequests: 9999,
          maxDuration: Duration(days: 9)).clamped();
      expect(l.maxChanges, 10);
      expect(l.maxRepairAttempts, 5);
      expect(l.maxModelRequests, 80);
      expect(l.maxDuration.inSeconds, 7200);
    });
  });

  group('test runner', () {
    late Directory tmp;
    late NasiyahWorkspaceManager mgr;
    late NasiyahWorkspace ws;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('nasiyah_runner_');
      final src = Directory('${tmp.path}/src')..createSync();
      File('${src.path}/pubspec.yaml').writeAsStringSync('name: p\ndependencies:\n  flutter:\n    sdk: flutter\n');
      Directory('${src.path}/test').createSync();
      File('${src.path}/test/a_test.dart').writeAsStringSync('void main(){}');
      mgr = NasiyahWorkspaceManager(baseDirectory: () async => Directory('${tmp.path}/app')..createSync());
      ws = (await mgr.create(stableSource: src, sourceLabel: 'x')).value!;
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('classification', () {
      NasiyahTestRun r(int? code, String out, {bool executed = true, bool timedOut = false}) =>
          NasiyahTestRun(command: 'c', exitCode: code, output: out, executed: executed, timedOut: timedOut);
      expect(classifyTestFailure(r(0, 'All tests passed!')), NasiyahTestFailureKind.none);
      expect(classifyTestFailure(r(null, '', executed: false)), NasiyahTestFailureKind.notExecuted);
      expect(classifyTestFailure(r(null, '', timedOut: true)), NasiyahTestFailureKind.timeout);
      expect(classifyTestFailure(r(1, 'Compilation failed')), NasiyahTestFailureKind.compile);
      expect(classifyTestFailure(r(1, 'Expected: <1>')), NasiyahTestFailureKind.assertion);
      expect(classifyTestFailure(r(1, 'No tests ran')), NasiyahTestFailureKind.noTests);
      expect(r(null, '', executed: false).passed, isFalse);
    });

    test('refuses unsafe or non-test paths and never starts a process', () async {
      var started = 0;
      final runner = FlutterTestRunner(starter: (e, a, {workingDirectory}) async { started++; throw 'no'; });
      for (final p in ['../x_test.dart', '/abs_test.dart', '-d_test.dart', 'lib/a.dart', 'test/a_test.dart; rm', 'test/a.dart']) {
        final r = await runner.run(ws: ws, testPaths: [p]);
        expect(r.executed, isFalse, reason: p);
      }
      expect((await runner.run(ws: ws, testPaths: const [])).executed, isFalse);
      expect(started, 0);
    });

    test('runs only flutter/dart test with the given paths; missing tool is not a pass', () async {
      String? exe;
      List<String>? args;
      final runner = FlutterTestRunner(starter: (e, a, {workingDirectory}) async {
        exe = e; args = a; throw const ProcessException('flutter', [], 'not found');
      });
      final r = await runner.run(ws: ws, testPaths: ['test/a_test.dart']);
      expect(exe, 'flutter');
      expect(args, ['test', 'test/a_test.dart']);
      expect(r.executed, isFalse);
      expect(r.passed, isFalse);
    });
  });

  group('editor protections', () {
    late Directory tmp;
    late NasiyahWorkspaceManager mgr;
    late NasiyahWorkspace ws;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('nasiyah_editor_');
      final src = Directory('${tmp.path}/src')..createSync();
      Directory('${src.path}/lib').createSync();
      File('${src.path}/lib/a.dart').writeAsStringSync('class Foo {}\n');
      File('${src.path}/lib/c.dart').writeAsStringSync('class Cee {}\n');
      mgr = NasiyahWorkspaceManager(baseDirectory: () async => Directory('${tmp.path}/app')..createSync());
      ws = (await mgr.create(stableSource: src, sourceLabel: 'x')).value!;
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('protected paths are refused by the plan', () async {
      final editor = NasiyahCodeEditor(mgr);
      for (final p in ['.git/config', '.github/x.yml', 'android/key.properties', 'a/secrets.json',
        'lib/nasiyah/nasiyah_code_editor.dart', 'x/y.jks']) {
        final plan = await editor.plan(ws.id, [CodeEdit.create(p, 'x')]);
        expect(plan.ok, isFalse, reason: p);
      }
    });

    test('sequential simulation catches a second edit that depends on the first', () async {
      final editor = NasiyahCodeEditor(mgr);
      final plan = await editor.plan(ws.id, [
        CodeEdit.modify('lib/a.dart', 'class Foo {}', 'class Foo { int x = 1; }'),
        CodeEdit.modify('lib/a.dart', 'class Foo {}', 'class Foo { int y = 1; }'),
      ]);
      expect(plan.ok, isFalse);
    });

    test('failed write rolls back and the rollback is verified', () async {
      final editor = NasiyahCodeEditor(mgr);
      // الثاني يخرج عن المساحة عبر رابط رمزي: يُرفض أثناء التخطيط/الكتابة.
      final outside = Directory('${tmp.path}/outside')..createSync();
      Link('${ws.filesPath}/lib/evil').createSync(outside.path);
      final r = await editor.apply(ws.id, [
        CodeEdit.modify('lib/a.dart', 'class Foo {}', 'class Foo { int x = 1; }'),
        CodeEdit.create('lib/evil/pwn.dart', 'class P {}'),
      ]);
      expect(r.ok, isFalse);
      expect(File('${outside.path}/pwn.dart').existsSync(), isFalse);
      final now = (await mgr.open(ws.id)).value;
      // الملف الأول إما لم يُطبَّق أصلاً أو استُرجع؛ لا شيء يخرج.
      expect(File('${ws.filesPath}/lib/a.dart').readAsStringSync(), 'class Foo {}\n');
      expect(now, isNotNull);
    });

    test('writeFile itself refuses symlinked parents at write time', () async {
      final outside = Directory('${tmp.path}/outside2')..createSync();
      Link('${ws.filesPath}/lib/lnk').createSync(outside.path);
      final w = await mgr.writeFile(ws.id, 'lib/lnk/x.txt', utf8.encode('x'));
      expect(w.ok, isFalse);
      expect(File('${outside.path}/x.txt').existsSync(), isFalse);
    });

    test('snapshot rollback restores modified files, removes created ones, and verifies', () async {
      final editor = NasiyahCodeEditor(mgr);
      final r = await editor.apply(ws.id, [
        CodeEdit.modify('lib/a.dart', 'class Foo {}', 'class Foo { int x = 1; }'),
        CodeEdit.create('lib/new.dart', 'class N {}'),
      ]);
      expect(r.ok, isTrue);
      final snap = r.snapshot!;
      final report = await editor.rollbackSnapshot(ws.id, snap);
      expect(report.ok, isTrue, reason: report.problems.join());
      final after = (await mgr.open(ws.id)).value!;
      expect(after.changedFiles, isEmpty);
      expect(File('${after.filesPath}/lib/new.dart').existsSync(), isFalse);
    });

    test('snapshots merge keeping the earliest original', () {
      final a = NasiyahEditSnapshot()..originals['x'] = [1];
      final b = NasiyahEditSnapshot()..originals['x'] = [2]..created.add('n');
      a.merge(b);
      expect(a.originals['x'], [1]);
      expect(a.created, ['n']);
    });

    test('original source directory is untouched after edits', () async {
      final editor = NasiyahCodeEditor(mgr);
      await editor.apply(ws.id, [CodeEdit.modify('lib/a.dart', 'class Foo {}', 'class Foo { int x = 1; }')]);
      expect(File('${tmp.path}/src/lib/a.dart').readAsStringSync(), 'class Foo {}\n');
      expect((await mgr.verifySourceUnchanged(ws.id)).value, isTrue);
    });
  });
}
