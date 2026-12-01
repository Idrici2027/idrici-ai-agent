import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_capability_gap_detector.dart';
import 'package:idrici_ai/nasiyah/nasiyah_code_health_scanner.dart';

// STATUS: written but NOT executed in the authoring environment (no Flutter/Dart SDK).

void _write(Directory root, String rel, String text) {
  final f = File('${root.path}/$rel');
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(text);
}

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('nasiyah_health_');
    _write(root, 'pubspec.yaml',
        'name: demo\nflutter:\n  assets:\n    - assets/ok.txt\n    - assets/missing.txt\n');
    _write(root, 'assets/ok.txt', 'x');
    _write(root, 'lib/main.dart',
        "import 'package:demo/linked.dart';\nvoid main() {}\n");
    _write(root, 'lib/linked.dart', 'class Linked {}\n');
    _write(root, 'lib/orphan.dart', 'class Orphan {}\n');
    _write(root, 'lib/tested_only.dart', 'class TestedOnly {}\n');
    _write(root, 'lib/broken.dart', "import 'gone.dart';\nclass B {}\n");
    _write(root, 'lib/todo.dart', '// TODO: finish\nclass T {}\n');
    _write(root, 'test/tested_only_test.dart',
        "import 'package:demo/tested_only.dart';\nvoid main() {}\n");
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('finds real defects with evidence and leaves linked code alone', () {
    final report = const NasiyahCodeHealthScanner(maxGaps: 50).scan(root);
    final ids = {for (final f in report.findings) f.gapId};
    expect(ids, contains('code:broken-import:lib/broken.dart'));
    expect(ids, contains('code:missing-asset:assets/missing.txt'));
    expect(ids, contains('code:unlinked:lib/orphan.dart'));
    expect(ids, contains('code:test-only:lib/tested_only.dart'));
    expect(ids, contains('code:incomplete:lib/todo.dart'));
    expect(ids.any((i) => i.contains('lib/linked.dart')), isFalse);
    expect(ids.any((i) => i.contains('assets/ok.txt')), isFalse);
    expect(report.hasEntryPoint, isTrue);
  });

  test('broken imports are high priority and sorted first', () {
    final report = const NasiyahCodeHealthScanner(maxGaps: 50).scan(root);
    expect(report.findings.first.priority, CapabilityGapPriority.high);
  });

  test('maxGaps caps the merged list and notes the remainder', () {
    final report = const NasiyahCodeHealthScanner(maxGaps: 2).scan(root);
    expect(report.findings.length, 2);
    expect(report.notes.join(' '), contains('تشغيل لاحق'));
  });

  test('toGaps yields code: ids whose evidence names the file', () {
    final gaps = const NasiyahCodeHealthScanner(maxGaps: 50).scan(root).toGaps();
    final g = gaps.firstWhere((g) => g.id == 'code:unlinked:lib/orphan.dart');
    expect(g.evidence.single.detail, contains('lib/orphan.dart'));
  });

  test('scan is read-only', () {
    String snap() => (root
            .listSync(recursive: true)
            .whereType<File>()
            .map((f) => '${f.path}:${f.lengthSync()}')
            .toList()
          ..sort())
        .join('|');
    final before = snap();
    const NasiyahCodeHealthScanner().scan(root);
    expect(snap(), before);
  });

  group('NasiyahStaticVerifier.bracketProblem', () {
    test('balanced code with strings, interpolation and comments passes', () {
      const code = r'''
// ( not code
void f() {
  final s = 'a ) ${ {1: [2]}.length } b';
  final r = r'raw ) { ';
  /* [ nested /* ( */ */
  print("""multi ( line""");
}
''';
      expect(NasiyahStaticVerifier.bracketProblem(code), isNull);
    });

    test('detects an unclosed brace', () {
      expect(NasiyahStaticVerifier.bracketProblem('void f() {'), isNotNull);
    });

    test('detects a mismatched bracket', () {
      expect(NasiyahStaticVerifier.bracketProblem('void f() { (] }'), isNotNull);
    });

    test('detects an unterminated string', () {
      expect(NasiyahStaticVerifier.bracketProblem("var s = 'abc;\n"), isNotNull);
    });
  });

  group('NasiyahStaticVerifier.problemsFor', () {
    const pubspec = 'name: demo\ndependencies:\n  http: ^1.0.0\n';
    bool exists(String p) => {'lib/a.dart', 'lib/b.dart'}.contains(p);

    test('flags a missing relative import and an undeclared package', () {
      final problems = const NasiyahStaticVerifier().problemsFor(
          'lib/a.dart',
          "import 'missing.dart';\nimport 'package:invented/x.dart';\n"
              "import 'package:http/http.dart';\nimport 'b.dart';\n",
          appRootRelative: '.',
          exists: exists,
          pubspec: pubspec);
      expect(problems.length, 2);
      expect(problems.join(' '), contains('missing.dart'));
      expect(problems.join(' '), contains('invented'));
    });

    test('handles a nested app root', () {
      final problems = const NasiyahStaticVerifier().problemsFor(
          'android_app/lib/a.dart', "import 'b.dart';\n",
          appRootRelative: 'android_app', exists: exists, pubspec: pubspec);
      expect(problems, isEmpty);
    });
  });
}
