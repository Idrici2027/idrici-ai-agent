import 'dart:convert';
import 'dart:io';

/// C10 — يحوّل نتائج جرد C9 **المحفوظة** إلى خطة تطوير مرتبة حسب الأولوية.
/// لا يعيد الجرد ولا ينفّذ أي إصلاح: يقرأ ملف النتائج و`plan_catalog.json` فقط.
/// لا يخترع نقائص: لا تُنتَج خطوة إلا لنتيجة موجودة في الجرد ولها مدخل في
/// الكتالوج؛ غير ذلك يُعرض في `unmapped`. الناتج يُحفظ JSON ليقرأه C11.

const _severityWeight = {'high': 3, 'medium': 2, 'low': 1};
const _statusBonus = {'missing': 2, 'placeholder': 1, 'partial': 1};

class PlanStep {
  const PlanStep({
    required this.order,
    required this.id,
    required this.title,
    required this.gap,
    required this.priorityReason,
    required this.filesModify,
    required this.filesCreate,
    required this.expected,
    required this.test,
    required this.dependsOn,
    required this.openQuestions,
    required this.score,
  });

  final int order;
  final String id;
  final String title;
  final String gap; // النقص الذي تعالجه
  final String priorityReason;
  final List<String> filesModify;
  final List<String> filesCreate;
  final String expected;
  final String test;
  final List<String> dependsOn;
  final List<String> openQuestions;
  final int score;

  Map<String, Object?> toJson() => {
        'order': order,
        'id': id,
        'title': title,
        'gap': gap,
        'priority_reason': priorityReason,
        'files_modify': filesModify,
        'files_create': filesCreate,
        'expected_result': expected,
        'success_test': test,
        'depends_on': dependsOn,
        'open_questions': openQuestions,
        'score': score,
      };
}

class NasiyahPlan {
  const NasiyahPlan(this.steps, this.unmapped);
  final List<PlanStep> steps;

  /// نتائج جرد بلا مدخل في الكتالوج: تحتاج مراجعة، ولا خطوة لها.
  final List<String> unmapped;

  Map<String, Object?> toJson() => {
        'plan_version': 1,
        'source': 'IDRICI_NASIYAH_INVENTORY_C9.json (saved results, not re-scanned)',
        'summary': {'steps': steps.length, 'unmapped': unmapped.length},
        'steps': steps.map((s) => s.toJson()).toList(),
        'unmapped': unmapped,
      };

  Future<File> save(File target) async {
    await target.parent.create(recursive: true);
    await target.writeAsString(
        const JsonEncoder.withIndent('  ').convert(toJson()),
        flush: true);
    return target;
  }
}

class NasiyahPlanner {
  /// [inventory] نتائج C9 المحفوظة، و[catalog] محتوى `plan_catalog.json`.
  NasiyahPlan build(Map<String, dynamic> inventory, Map<String, dynamic> catalog) {
    final entries = (catalog['entries'] as Map).cast<String, dynamic>();
    final items = <Map<String, dynamic>>[
      for (final k in const ['missing_or_incomplete', 'weaknesses'])
        for (final f in (inventory[k] as List? ?? const []))
          (f as Map).cast<String, dynamic>(),
    ];
    final nodes = <String, Map<String, dynamic>>{};
    final unmapped = <String>[];
    for (final f in items) {
      final id = f['id'] as String;
      if (entries.containsKey(id)) {
        nodes[id] = f;
      } else {
        unmapped.add(id);
      }
    }
    List<String> deps(String id) => [
          for (final d in ((entries[id]['depends_on'] as List?) ?? const []).cast<String>())
            if (nodes.containsKey(d)) d
        ];
    final unblocks = <String, int>{for (final id in nodes.keys) id: 0};
    for (final id in nodes.keys) {
      for (final d in deps(id)) {
        unblocks[d] = unblocks[d]! + 1;
      }
    }
    int score(String id) {
      final f = nodes[id]!;
      return (_severityWeight[f['severity']] ?? 2) * 10 +
          unblocks[id]! * 5 +
          (_statusBonus[f['status']] ?? 0);
    }

    final placed = <String>[];
    final remaining = nodes.keys.toSet();
    while (remaining.isNotEmpty) {
      final ready = remaining
          .where((id) => deps(id).every(placed.contains))
          .toList()
        ..sort((a, b) {
          final c = score(b).compareTo(score(a));
          return c != 0 ? c : a.compareTo(b);
        });
      // دورة تبعيات غير متوقعة: نضع الباقي بترتيب الدرجة بدل التعليق.
      final next = ready.isNotEmpty
          ? ready.first
          : (remaining.toList()..sort((a, b) => score(b).compareTo(score(a)))).first;
      placed.add(next);
      remaining.remove(next);
    }

    final steps = <PlanStep>[];
    for (var i = 0; i < placed.length; i++) {
      final id = placed[i];
      final f = nodes[id]!;
      final e = entries[id] as Map<String, dynamic>;
      final d = deps(id);
      final reasons = <String>[
        'الخطورة: ${f['severity']}',
        if ((f['impact'] as String?)?.isNotEmpty ?? false) 'الأثر: ${f['impact']}',
        if (unblocks[id]! > 0) 'يفتح ${unblocks[id]} خطوة لاحقة',
        if (d.isNotEmpty) 'يأتي بعد: ${d.join('، ')}',
      ];
      steps.add(PlanStep(
        order: i + 1,
        id: id,
        title: f['title'] as String,
        gap: '${f['status']}: ${f['title']}',
        priorityReason: reasons.join(' — '),
        filesModify: (e['files_modify'] as List).cast<String>(),
        filesCreate: (e['files_create'] as List).cast<String>(),
        expected: e['expected'] as String,
        test: e['test'] as String,
        dependsOn: d,
        openQuestions: ((e['open_questions'] as List?) ?? const []).cast<String>(),
        score: score(id),
      ));
    }
    return NasiyahPlan(steps, unmapped..sort());
  }

  /// يقرأ ملف الجرد المحفوظ وكتالوج الخطة من القرص (لا يعيد الفحص).
  Future<NasiyahPlan> buildFromFiles(File inventoryFile, File catalogFile) async {
    final inv = jsonDecode(await inventoryFile.readAsString()) as Map<String, dynamic>;
    final cat = jsonDecode(await catalogFile.readAsString()) as Map<String, dynamic>;
    return build(inv, cat);
  }
}
