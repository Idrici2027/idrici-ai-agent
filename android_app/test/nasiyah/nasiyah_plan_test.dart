import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_plan.dart';

// C10 plan tests. STATUS: written but NOT executed (no Flutter SDK).
// Run: cd android_app && flutter test test/nasiyah/nasiyah_plan_test.dart

Map<String, dynamic> _f(String id, String sev, [String st = 'missing']) =>
    {'id': id, 'title': id, 'status': st, 'severity': sev, 'impact': 'i'};

Map<String, dynamic> _cat(Map<String, List<String>> deps) => {
      'entries': {
        for (final e in deps.entries)
          e.key: {
            'depends_on': e.value,
            'files_modify': ['m'],
            'files_create': ['c'],
            'expected': 'e',
            'test': 't',
          }
      }
    };

void main() {
  final cat = _cat({'a': [], 'b': ['a'], 'c': [], 'd': ['zz']});
  final inv = {
    'missing_or_incomplete': [_f('b', 'high'), _f('a', 'low'), _f('x', 'high')],
    'weaknesses': [_f('c', 'medium'), _f('d', 'low')],
  };

  test('ordered by priority and dependencies', () {
    final p = NasiyahPlanner().build(inv, cat);
    expect(p.steps.map((s) => s.id), ['c', 'a', 'b', 'd']);
    expect(p.steps.map((s) => s.order), [1, 2, 3, 4]);
  });

  test('unknown inventory id is unmapped, not invented', () {
    final p = NasiyahPlanner().build(inv, cat);
    expect(p.unmapped, ['x']);
    expect(p.steps.any((s) => s.id == 'x'), isFalse);
  });

  test('dependency outside the inventory is ignored', () {
    final p = NasiyahPlanner().build(inv, cat);
    expect(p.steps.firstWhere((s) => s.id == 'd').dependsOn, isEmpty);
  });

  test('every step carries gap, reason, files, expected, test', () {
    for (final s in NasiyahPlanner().build(inv, cat).steps) {
      expect(s.gap, isNotEmpty);
      expect(s.priorityReason, contains('الخطورة'));
      expect(s.filesModify, isNotEmpty);
      expect(s.expected, isNotEmpty);
      expect(s.test, isNotEmpty);
    }
  });

  test('empty inventory gives empty plan', () {
    expect(NasiyahPlanner().build({}, cat).steps, isEmpty);
  });

  test('buildFromFiles reads saved files and save round-trips', () async {
    final d = Directory.systemTemp.createTempSync('c10');
    addTearDown(() => d.deleteSync(recursive: true));
    final i = File('${d.path}/inv.json')..writeAsStringSync(jsonEncode(inv));
    final c = File('${d.path}/cat.json')..writeAsStringSync(jsonEncode(cat));
    final p = await NasiyahPlanner().buildFromFiles(i, c);
    final out = await p.save(File('${d.path}/out/plan.json'));
    final j = jsonDecode(out.readAsStringSync()) as Map<String, dynamic>;
    expect(j['summary']['steps'], 4);
    expect((j['steps'] as List).first['id'], 'c');
  });
}
