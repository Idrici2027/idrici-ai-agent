import 'dart:convert';
import 'dart:io';

/// C9 — جرد الناصية: يفحص ملفات المشروع الفعلية (لا الأسماء) ويحدد القدرات
/// الموجودة والناقصة ونقاط الضعف. قراءة فقط: لا يعدّل أي ملف مشروع، ولا يُصلح
/// شيئاً. القواعد في `inventory_spec.json` (المصدر الوحيد، يقرؤه أيضاً
/// `tools/check_nasiyah_inventory_c9.py` بالمنطق نفسه). النتيجة تُحفظ JSON ليقرأه C10.
///
/// يعمل على شجرة مصدر (بيئة التطوير/CI) لا على هاتف؛ يُمرَّر له مجلد android_app.

enum InventoryStatus { present, placeholder, partial, missing }

const _extensions = ['.dart', '.kt', '.yml', '.yaml', '.py', '.md'];
const _skipFiles = ['nasiyah_inventory.dart'];

class InventoryFinding {
  const InventoryFinding({
    required this.id,
    required this.kind,
    required this.title,
    required this.status,
    required this.severity,
    required this.impact,
    required this.matched,
    required this.unmatched,
    required this.filesScanned,
  });

  final String id;
  final String kind; // capability | safeguard
  final String title;
  final InventoryStatus status;
  final String severity;
  final String impact;
  final List<String> matched;
  final List<String> unmatched;
  final int filesScanned;

  Map<String, Object?> toJson() => {
        'id': id,
        'kind': kind,
        'title': title,
        'status': status.name,
        'severity': severity,
        'impact': impact,
        'matched': matched,
        'unmatched': unmatched,
        'files_scanned': filesScanned,
      };
}

class InventoryReport {
  const InventoryReport(this.findings);
  final List<InventoryFinding> findings;

  List<InventoryFinding> get existing => findings
      .where((f) => f.kind == 'capability' && f.status == InventoryStatus.present)
      .toList();

  /// ناقصة أو غير مكتملة: غائبة أو جزئية أو مجرد واجهة بلا وظيفة.
  List<InventoryFinding> get missingOrIncomplete => findings
      .where((f) => f.kind == 'capability' && f.status != InventoryStatus.present)
      .toList();

  /// نقاط ضعف: حماية غائبة أو جزئية.
  List<InventoryFinding> get weaknesses => findings
      .where((f) => f.kind == 'safeguard' && f.status != InventoryStatus.present)
      .toList();

  Map<String, Object?> toJson() => {
        'inventory_version': 1,
        'summary': {
          'existing': existing.length,
          'missing_or_incomplete': missingOrIncomplete.length,
          'weaknesses': weaknesses.length,
        },
        'existing': existing.map((f) => f.toJson()).toList(),
        'missing_or_incomplete':
            missingOrIncomplete.map((f) => f.toJson()).toList(),
        'weaknesses': weaknesses.map((f) => f.toJson()).toList(),
      };

  /// يحفظ النتائج (JSON) لتُقرأ لاحقاً؛ يعيد الملف.
  Future<File> save(File target) async {
    await target.parent.create(recursive: true);
    await target.writeAsString(
        const JsonEncoder.withIndent('  ').convert(toJson()),
        flush: true);
    return target;
  }
}

class NasiyahInventory {
  NasiyahInventory({this.specPath = 'lib/nasiyah/inventory_spec.json'});

  final String specPath;

  /// [appRoot] هو مجلد android_app. لا يرمي عند غياب ملف: يُعدّ غائباً.
  Future<InventoryReport> scan(Directory appRoot) async {
    final specFile = File('${appRoot.path}/$specPath');
    final spec = jsonDecode(await specFile.readAsString()) as Map<String, dynamic>;
    final out = <InventoryFinding>[];
    for (final raw in spec['checks'] as List) {
      final c = raw as Map<String, dynamic>;
      final files = await _collect(appRoot, (c['files'] as List).cast<String>());
      final text = StringBuffer();
      for (final f in files) {
        try {
          text.writeln(await f.readAsString());
        } catch (_) {
          // ملف غير قابل للقراءة كنص: يُتجاهل ولا يُعدّ دليلاً.
        }
      }
      final content = text.toString();
      final all = (c['all'] as List).cast<String>();
      final matched = <String>[];
      final unmatched = <String>[];
      for (final p in all) {
        (RegExp(p).hasMatch(content) ? matched : unmatched).add(p);
      }
      final placeholders = ((c['placeholder'] as List?) ?? const []).cast<String>();
      final isPlaceholder = placeholders.any((p) => RegExp(p).hasMatch(content));
      final InventoryStatus status;
      if (matched.isEmpty) {
        status = InventoryStatus.missing;
      } else if (isPlaceholder) {
        status = InventoryStatus.placeholder;
      } else if (unmatched.isEmpty) {
        status = InventoryStatus.present;
      } else {
        status = InventoryStatus.partial;
      }
      out.add(InventoryFinding(
        id: c['id'] as String,
        kind: c['kind'] as String,
        title: c['title'] as String,
        status: status,
        severity: (c['severity'] as String?) ?? 'medium',
        impact: (c['impact'] as String?) ?? '',
        matched: matched,
        unmatched: unmatched,
        filesScanned: files.length,
      ));
    }
    return InventoryReport(out);
  }

  Future<List<File>> _collect(Directory root, List<String> entries) async {
    final result = <File>[];
    for (final e in entries) {
      final path = '${root.path}/$e';
      if (e.endsWith('/')) {
        final dir = Directory(path);
        if (!await dir.exists()) continue;
        await for (final ent in dir.list(recursive: true, followLinks: false)) {
          if (ent is File && _wanted(ent.path)) result.add(ent);
        }
      } else {
        final f = File(path);
        if (await f.exists()) result.add(f);
      }
    }
    return result;
  }

  bool _wanted(String path) =>
      _extensions.any(path.endsWith) && !_skipFiles.any(path.endsWith);
}
