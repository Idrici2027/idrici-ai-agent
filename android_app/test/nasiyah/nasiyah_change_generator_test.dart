import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:idrici_ai/nasiyah/nasiyah_change_generator.dart';
import 'package:idrici_ai/nasiyah/nasiyah_code_editor.dart';

// F60: جسر نموذج الذكاء الاصطناعي لتوليد تغييرات برمجية (تحليل منظم + بديل محلي).
// STATUS: written but NOT executed in the authoring environment (no Flutter/Dart SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_change_generator_test.dart

class _ThrowingClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    throw Exception('offline');
  }
}

void main() {
  group('NasiyahChangeParser', () {
    final context = {
      'lib/a.dart': 'class Foo {}\n',
    };

    test('parses a valid structured response', () {
      final raw = jsonEncode({
        'rationale': 'add a test',
        'edits': [
          {
            'kind': 'create',
            'path': 'test/a_test.dart',
            'content': 'void main(){}'
          },
          {
            'kind': 'modify',
            'path': 'lib/a.dart',
            'original': 'class Foo {}',
            'new': 'class Foo { int x; }'
          },
        ],
      });
      final out = NasiyahChangeParser.parse(raw, context);
      expect(out.ok, isTrue);
      expect(out.edits.length, 2);
      expect(out.edits[0].kind, CodeEditKind.create);
      expect(out.edits[1].kind, CodeEditKind.modify);
      expect(out.usedExternalModel, isTrue);
    });

    test('rejects invalid JSON', () {
      expect(NasiyahChangeParser.parse('not json', context).ok, isFalse);
    });

    test('rejects missing rationale', () {
      final raw = jsonEncode({'edits': <Object>[]});
      expect(NasiyahChangeParser.parse(raw, context).ok, isFalse);
    });

    test('rejects empty edits', () {
      final raw = jsonEncode({'rationale': 'r', 'edits': <Object>[]});
      expect(NasiyahChangeParser.parse(raw, context).ok, isFalse);
    });

    test('rejects modify with original not in context', () {
      final raw = jsonEncode({
        'rationale': 'r',
        'edits': [
          {
            'kind': 'modify',
            'path': 'lib/a.dart',
            'original': 'nope',
            'new': 'x'
          },
        ],
      });
      expect(NasiyahChangeParser.parse(raw, context).ok, isFalse);
    });

    test('rejects create for an existing file', () {
      final raw = jsonEncode({
        'rationale': 'r',
        'edits': [
          {'kind': 'create', 'path': 'lib/a.dart', 'content': 'x'},
        ],
      });
      expect(NasiyahChangeParser.parse(raw, context).ok, isFalse);
    });

    test('rejects unsafe paths', () {
      final raw = jsonEncode({
        'rationale': 'r',
        'edits': [
          {'kind': 'create', 'path': '../evil', 'content': 'x'},
        ],
      });
      expect(NasiyahChangeParser.parse(raw, context).ok, isFalse);
    });

    test('rejects an unknown kind', () {
      final raw = jsonEncode({
        'rationale': 'r',
        'edits': [
          {'kind': 'delete', 'path': 'lib/a.dart'},
        ],
      });
      expect(NasiyahChangeParser.parse(raw, context).ok, isFalse);
    });
  });

  // F61: سبب تعديل هذه المجموعة (قرار معماري صحيح، لا لتجاوز فشل): المولّد
  // المحلي كان ينتج expect(true, isTrue) وملفات توثيق تُحتسب نجاحاً وهمياً،
  // وهو ما تمنعه F61 صراحة. الاختبارات القديمة (إنتاج اختبار/توثيق) صارت غير
  // صالحة؛ حلّ محلها اختبار أن المولّد المحلي لا ينتج تعديلاً ويقرّ بعدم التوفر.
  group('LocalRuleChangeGenerator (F61: fallback only, no fake development)', () {
    test('returns an explicit unavailable failure and no edits', () async {
      final out = await const LocalRuleChangeGenerator().generate(
        workspaceId: 'ws-1',
        problemId: 'missing-feature',
        problemTitle: 'Missing feature',
        problemImportance: 'high',
        appRootRelative: 'android_app',
        constraints: const [],
        contextFiles: const {'android_app/pubspec.yaml': 'name: x\n'},
      );
      expect(out.ok, isFalse);
      expect(out.edits, isEmpty);
      expect(out.error, LocalRuleChangeGenerator.unavailableMessage);
      expect(generatorProvidesLogicalDevelopment(const LocalRuleChangeGenerator()), isFalse);
    });

    test('never emits a placeholder test', () async {
      final out = await const LocalRuleChangeGenerator().generate(
        workspaceId: 'w', problemId: 'g', problemTitle: 'توثيق ناقص',
        problemImportance: 'low', appRootRelative: '.',
        constraints: const [], contextFiles: const {},
      );
      expect(out.edits.where((e) => e.newText.contains('expect(true')), isEmpty);
    });
  });

  group('NasiyahChangeParser (F61)', () {
    final ctx = {'lib/a.dart': 'class Foo {\n  int bar() {\n    return 1;\n  }\n}\n'};
    String raw(List<Map<String, Object?>> edits) =>
        jsonEncode({'rationale': 'r', 'edits': edits});

    test('extracts JSON from a fenced block with prose around it', () {
      final text = 'Here you go:\n```json\n${raw([
        {'kind': 'create', 'path': 'lib/b.dart', 'content': 'class B {}'}
      ])}\n```\nDone.';
      expect(NasiyahChangeParser.parse(text, ctx).ok, isTrue);
    });

    test('rejects truncated JSON', () {
      final full = raw([
        {'kind': 'create', 'path': 'lib/b.dart', 'content': 'class B {}'}
      ]);
      expect(NasiyahChangeParser.parse(full.substring(0, full.length - 5), ctx).ok, isFalse);
    });

    test('rejects protected paths and Nasiyah safety modules', () {
      for (final p in ['.github/workflows/x.yml', 'android/key.properties',
        'lib/nasiyah/nasiyah_workspace.dart', 'a/b.pem', '.env']) {
        final out = NasiyahChangeParser.parse(
            raw([{'kind': 'create', 'path': p, 'content': 'x'}]), ctx);
        expect(out.ok, isFalse, reason: p);
      }
    });

    test('rejects modifying an existing test file', () {
      final c = {'test/a_test.dart': 'void main(){}'};
      final out = NasiyahChangeParser.parse(
          raw([{'kind': 'modify', 'path': 'test/a_test.dart', 'original': 'void main(){}', 'new': 'void main(){ }'}]), c);
      expect(out.ok, isFalse);
    });

    test('rejects dropping an existing declaration', () {
      final out = NasiyahChangeParser.parse(
          raw([{'kind': 'modify', 'path': 'lib/a.dart',
            'original': '  int bar() {\n    return 1;\n  }\n', 'new': '  int baz = 1;\n'}]), ctx);
      expect(out.ok, isFalse);
      expect(out.error, contains('bar'));
    });

    test('ignores command fields with a warning and never executes them', () {
      final text = jsonEncode({
        'rationale': 'r', 'commands': ['rm -rf /'],
        'edits': [{'kind': 'create', 'path': 'lib/b.dart', 'content': 'class B {}'}],
      });
      final out = NasiyahChangeParser.parse(text, ctx);
      expect(out.ok, isTrue);
      expect(out.warnings.join(), contains('commands'));
    });

    test('rejects too many edits and duplicate creates', () {
      final many = [for (var i = 0; i < 13; i++) {'kind': 'create', 'path': 'lib/f$i.dart', 'content': 'class F$i {}'}];
      expect(NasiyahChangeParser.parse(raw(many), ctx).ok, isFalse);
      final dup = [
        {'kind': 'create', 'path': 'lib/b.dart', 'content': 'class B {}'},
        {'kind': 'create', 'path': 'lib/b.dart', 'content': 'class B2 {}'},
      ];
      expect(NasiyahChangeParser.parse(raw(dup), ctx).ok, isFalse);
    });
  });

  group('HttpChangeGenerator', () {
    test('returns failure when the endpoint is unreachable', () async {
      final gen = HttpChangeGenerator(
        endpoint: 'http://127.0.0.1:1/generate',
        client: _ThrowingClient(),
      );
      final out = await gen.generate(
        workspaceId: 'w',
        problemId: 'p',
        problemTitle: 't',
        problemImportance: 'i',
        appRootRelative: '.',
        constraints: const [],
        contextFiles: const {},
      );
      expect(out.ok, isFalse);
      expect(out.error, isNotNull);
    });
  });
}
