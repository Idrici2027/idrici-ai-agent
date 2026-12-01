import 'dart:io';

import 'nasiyah_capability_gap_detector.dart';

/// فاحص صحة الكود (قراءة فقط) — يسدّ فجوة جذرية في اكتشاف النواقص.
///
/// قبل هذه الوحدة كان اكتشاف النواقص يعتمد **حصراً** على كتالوج ثابت
/// (`inventory_spec.json` + `plan_catalog.json`): إذا كانت كل قدرات الكتالوج
/// «موجودة» (أو غاب الكتالوجان من المشروع) كانت النواقص صفراً، فتتوقف الناصية
/// برسالة «لا يوجد نقص آمن قابل للتطبيق» مهما كان في الكود من أعطال أو
/// ملفات غير مرتبطة. هذا الفاحص يقرأ **الكود نفسه** ويستخرج نواقص بدليل
/// قابل للتحقق، ثم يدمجها المحلل مع نواقص الكتالوج في تقرير واحد.
///
/// ما يفحصه (كل نتيجة لها دليل نصي محدد، ولا يُخترع شيء):
///  * [CodeHealthKind.brokenImport] — `import`/`export`/`part` يشير إلى ملف
///    غير موجود في المشروع (عطل، أولوية عالية).
///  * [CodeHealthKind.missingAsset] — أصل مُعلَن في `pubspec.yaml` (assets) غير موجود.
///  * [CodeHealthKind.unlinked] — ملف في `lib/` لا يصل إليه `lib/main.dart` ولا
///    يستورده أي ملف آخر في `lib/` (وظيفة غير مرتبطة).
///  * [CodeHealthKind.testOnly] — ملف في `lib/` لا يصل إليه التطبيق ولا يستورده
///    إلا الاختبارات (وظيفة مكتملة لكنها غير موصولة بالتطبيق).
///  * [CodeHealthKind.incomplete] — `UnimplementedError` أو `TODO`/`FIXME` في `lib/`.
///
/// الوظائف المكتملة والمرتبطة (يصل إليها `main.dart`) تُحصى ولا تُعدّ نقصاً.
/// الفحص نصّي (لا ينفّذ كوداً ولا يكتب ملفاً)، وقد يخطئ في حالات نادرة
/// (استيراد مُولَّد ديناميكياً مثلاً)؛ لذلك يُغلق النقص فقط بإعادة الفحص بعد
/// التعديل مع بقية بوابات التحقق.
enum CodeHealthKind { brokenImport, missingAsset, unlinked, testOnly, incomplete }

String codeHealthKindAr(CodeHealthKind k) {
  switch (k) {
    case CodeHealthKind.brokenImport:
      return 'عطل: استيراد مكسور';
    case CodeHealthKind.missingAsset:
      return 'عطل: أصل مُعلَن غير موجود';
    case CodeHealthKind.unlinked:
      return 'وظيفة غير مرتبطة بالتطبيق';
    case CodeHealthKind.testOnly:
      return 'وظيفة موصولة بالاختبارات فقط';
    case CodeHealthKind.incomplete:
      return 'وظيفة ناقصة (علامة إكمال)';
  }
}

String _kindSlug(CodeHealthKind k) {
  switch (k) {
    case CodeHealthKind.brokenImport:
      return 'broken-import';
    case CodeHealthKind.missingAsset:
      return 'missing-asset';
    case CodeHealthKind.unlinked:
      return 'unlinked';
    case CodeHealthKind.testOnly:
      return 'test-only';
    case CodeHealthKind.incomplete:
      return 'incomplete';
  }
}

class CodeHealthFinding {
  const CodeHealthFinding({
    required this.kind,
    required this.path,
    required this.detail,
    required this.priority,
  });

  final CodeHealthKind kind;

  /// مسار نسبي إلى مجلد التطبيق (فواصل `/`).
  final String path;
  final String detail;
  final CapabilityGapPriority priority;

  /// معرّف مستقر: يغيب فقط حين يزول سببه فعلاً.
  String get gapId => 'code:${_kindSlug(kind)}:$path';

  Map<String, Object?> toJson() => {
        'id': gapId,
        'kind': _kindSlug(kind),
        'path': path,
        'detail': detail,
        'priority': priority.name,
      };
}

class CodeHealthReport {
  CodeHealthReport({
    required this.libFileCount,
    required this.testFileCount,
    required this.reachableCount,
    required this.hasEntryPoint,
    required Iterable<CodeHealthFinding> findings,
    this.notes = const [],
  }) : findings = List.unmodifiable(findings);

  final int libFileCount;
  final int testFileCount;

  /// ملفات `lib/` التي يصل إليها `lib/main.dart` (مكتملة ومرتبطة).
  final int reachableCount;
  final bool hasEntryPoint;
  final List<CodeHealthFinding> findings;
  final List<String> notes;

  int count(CodeHealthKind k) => findings.where((f) => f.kind == k).length;

  /// نواقص قابلة للتطوير مأخوذة من الفحص (المعرّف يبدأ بـ `code:`).
  List<CapabilityGap> toGaps() => [
        for (final f in findings)
          CapabilityGap(
            id: f.gapId,
            title: '${codeHealthKindAr(f.kind)} — ${f.path}',
            status: _kindSlug(f.kind),
            priority: f.priority,
            importance: f.detail,
            evidence: [
              CapabilityGapEvidence(
                source: 'CODE',
                reference: f.path,
                detail: '${f.path} ${f.detail}',
              ),
            ],
          ),
      ];

  String summaryAr() {
    final b = StringBuffer()
      ..write('فحص الكود: $libFileCount ملفاً في lib و$testFileCount ملف اختبار');
    if (hasEntryPoint) {
      b.write('؛ $reachableCount منها مرتبط بالتطبيق من main.dart');
    }
    b.write('. الأعطال: ${count(CodeHealthKind.brokenImport) + count(CodeHealthKind.missingAsset)}'
        '، غير المرتبطة: ${count(CodeHealthKind.unlinked)}'
        '، الموصولة بالاختبارات فقط: ${count(CodeHealthKind.testOnly)}'
        '، الناقصة: ${count(CodeHealthKind.incomplete)}.');
    return b.toString();
  }

  Map<String, Object?> toJson() => {
        'lib_files': libFileCount,
        'test_files': testFileCount,
        'reachable_from_main': reachableCount,
        'has_entry_point': hasEntryPoint,
        'findings': [for (final f in findings) f.toJson()],
        'notes': notes,
      };
}

class NasiyahCodeHealthScanner {
  /// [maxGaps] سقف النواقص المدمجة (الأعلى أولوية أولاً) كي لا يُغرق الفحص
  /// طابور التطوير؛ الباقي يُذكر في الملاحظات ويُعالج في تشغيل لاحق.
  const NasiyahCodeHealthScanner({this.maxGaps = 12, this.maxFileBytes = 600 * 1024});

  final int maxGaps;
  final int maxFileBytes;

  static final RegExp _directive =
      RegExp(r'''^\s*(?:import|export|part)\s+['"][^;]*;''', multiLine: true);
  static final RegExp _quoted = RegExp(r'''['"]([^'"]+)['"]''');
  static final RegExp _incompleteMarker =
      RegExp(r'UnimplementedError\s*\(|//\s*(?:TODO|FIXME)\b');

  /// يفحص مجلد التطبيق (الذي فيه `pubspec.yaml`). قراءة فقط. لا يرمي لأخطاء
  /// الملفات المفردة؛ ما تعذّرت قراءته يُسجَّل في [CodeHealthReport.notes].
  CodeHealthReport scan(Directory appRoot) {
    final notes = <String>[];
    final root = appRoot.path;
    final sep = Platform.pathSeparator;

    final texts = <String, String>{};
    for (final folder in const ['lib', 'test']) {
      final dir = Directory('$root$sep$folder');
      if (!dir.existsSync()) continue;
      for (final e in dir.listSync(recursive: true, followLinks: false)) {
        if (e is! File || !e.path.endsWith('.dart')) continue;
        final rel = _rel(root, e.path);
        try {
          if (e.lengthSync() > maxFileBytes) {
            notes.add('تخطّى الفحص $rel (أكبر من $maxFileBytes بايت).');
            continue;
          }
          texts[rel] = e.readAsStringSync();
        } catch (_) {
          notes.add('تعذّرت قراءة $rel.');
        }
      }
    }

    var pkg = '';
    var pubspec = '';
    try {
      pubspec = File('$root${sep}pubspec.yaml').readAsStringSync();
      pkg = RegExp(r'^name:\s*([A-Za-z0-9_]+)\s*$', multiLine: true)
              .firstMatch(pubspec)
              ?.group(1) ??
          '';
    } catch (_) {
      notes.add('تعذّرت قراءة pubspec.yaml.');
    }

    final edges = <String, Set<String>>{};
    final inbound = <String, Set<String>>{};
    final brokenByFile = <String, List<String>>{};
    for (final entry in texts.entries) {
      final from = entry.key;
      for (final m in _directive.allMatches(entry.value)) {
        for (final q in _quoted.allMatches(m.group(0)!)) {
          final target = q.group(1)!;
          final resolved = resolveDirective(from, target, pkg);
          if (resolved == null) continue;
          if (texts.containsKey(resolved)) {
            edges.putIfAbsent(from, () => {}).add(resolved);
            inbound.putIfAbsent(resolved, () => {}).add(from);
          } else if (!File('$root$sep${resolved.replaceAll('/', sep)}').existsSync()) {
            brokenByFile.putIfAbsent(from, () => []).add(target);
          }
        }
      }
    }

    final libs = [for (final k in texts.keys) if (k.startsWith('lib/')) k]..sort();
    final tests = [for (final k in texts.keys) if (k.startsWith('test/')) k];
    final hasMain = texts.containsKey('lib/main.dart');
    final reachable = <String>{};
    if (hasMain) {
      final stack = ['lib/main.dart'];
      reachable.add('lib/main.dart');
      while (stack.isNotEmpty) {
        final cur = stack.removeLast();
        for (final n in edges[cur] ?? const <String>{}) {
          if (reachable.add(n)) stack.add(n);
        }
      }
    } else {
      notes.add('لا يوجد lib/main.dart؛ لم يُحكم على الارتباط بالتطبيق.');
    }

    final all = <CodeHealthFinding>[];

    for (final e in brokenByFile.entries) {
      if (e.key.startsWith('test/')) continue;
      final targets = e.value.toSet().toList()..sort();
      all.add(CodeHealthFinding(
        kind: CodeHealthKind.brokenImport,
        path: e.key,
        detail: 'يستورد ملفات غير موجودة: ${targets.join(' ')}',
        priority: CapabilityGapPriority.high,
      ));
    }

    for (final asset in _declaredAssets(pubspec)) {
      final p = '$root$sep${asset.replaceAll('/', sep)}';
      if (!File(p).existsSync() && !Directory(p).existsSync()) {
        all.add(CodeHealthFinding(
          kind: CodeHealthKind.missingAsset,
          path: asset,
          detail: 'مُعلَن في pubspec.yaml (assets) وغير موجود في المشروع.',
          priority: CapabilityGapPriority.high,
        ));
      }
    }

    if (hasMain) {
      for (final lib in libs) {
        if (reachable.contains(lib) || _isGenerated(lib)) continue;
        final text = texts[lib] ?? '';
        if (RegExp(r'\bvoid\s+main\s*\(').hasMatch(text)) continue;
        final ins = inbound[lib] ?? const <String>{};
        final fromLib = [for (final i in ins) if (i.startsWith('lib/')) i];
        if (fromLib.isNotEmpty) continue; // جزء من سلسلة غير مرتبطة؛ يُعالج جذرها
        if (ins.isEmpty) {
          all.add(CodeHealthFinding(
            kind: CodeHealthKind.unlinked,
            path: lib,
            detail: 'لا يصل إليه main.dart ولا يستورده أي ملف في lib أو test.',
            priority: CapabilityGapPriority.medium,
          ));
        } else {
          final names = ins.toList()..sort();
          all.add(CodeHealthFinding(
            kind: CodeHealthKind.testOnly,
            path: lib,
            detail: 'لا يصل إليه main.dart، ويستورده الاختبار فقط: '
                '${names.take(3).join(' ')}',
            priority: CapabilityGapPriority.low,
          ));
        }
      }
    }

    for (final lib in libs) {
      final text = texts[lib] ?? '';
      final hits = _incompleteMarker.allMatches(text).length;
      if (hits == 0) continue;
      final hard = RegExp(r'UnimplementedError\s*\(').hasMatch(text);
      all.add(CodeHealthFinding(
        kind: CodeHealthKind.incomplete,
        path: lib,
        detail: 'يحوي $hits علامة إكمال (UnimplementedError أو TODO أو FIXME).',
        priority: hard ? CapabilityGapPriority.medium : CapabilityGapPriority.low,
      ));
    }

    int rank(CapabilityGapPriority p) => p.index;
    all.sort((a, b) {
      final r = rank(a.priority).compareTo(rank(b.priority));
      return r != 0 ? r : a.gapId.compareTo(b.gapId);
    });
    final kept = all.take(maxGaps).toList();
    if (all.length > kept.length) {
      notes.add('اكتُشف ${all.length} بند في فحص الكود؛ دُمج الأعلى أولوية '
          '(${kept.length}) والباقي يُعالج في تشغيل لاحق.');
    }

    return CodeHealthReport(
      libFileCount: libs.length,
      testFileCount: tests.length,
      reachableCount: reachable.where((p) => p.startsWith('lib/')).length,
      hasEntryPoint: hasMain,
      findings: kept,
      notes: notes,
    );
  }

  static bool _isGenerated(String p) =>
      p.endsWith('.g.dart') || p.endsWith('.freezed.dart');

  static String _rel(String root, String path) {
    final sep = Platform.pathSeparator;
    var r = path.startsWith('$root$sep') ? path.substring(root.length + 1) : path;
    r = r.replaceAll('\\', '/');
    return r;
  }

  /// يحوّل هدف import/export/part إلى مسار نسبي لمجلد التطبيق، أو null إن كان
  /// `dart:` أو حزمة خارجية. عام لأن محقق التغييرات يستعمله أيضاً.
  static String? resolveDirective(String from, String target, String pkg) {
    if (target.startsWith('dart:')) return null;
    if (target.startsWith('package:')) {
      if (pkg.isNotEmpty && target.startsWith('package:$pkg/')) {
        return 'lib/${target.substring('package:$pkg/'.length)}';
      }
      return null;
    }
    if (target.contains(r'$')) return null; // سلسلة مركّبة لا مسار
    final parts = from.split('/')..removeLast();
    for (final seg in target.split('/')) {
      if (seg == '.' || seg.isEmpty) continue;
      if (seg == '..') {
        if (parts.isEmpty) return target;
        parts.removeLast();
      } else {
        parts.add(seg);
      }
    }
    return parts.join('/');
  }

  /// مسارات assets المُعلَنة تحت `flutter:` في pubspec.yaml.
  static List<String> _declaredAssets(String pubspec) {
    final out = <String>[];
    final lines = pubspec.split('\n');
    var inAssets = false;
    int? indent;
    for (final raw in lines) {
      final line = raw.replaceAll('\r', '');
      if (!inAssets) {
        if (RegExp(r'^\s{2}assets:\s*$').hasMatch(line)) {
          inAssets = true;
          indent = null;
        }
        continue;
      }
      final item = RegExp(r'^(\s+)-\s+(\S.*?)\s*$').firstMatch(line);
      if (item != null) {
        indent ??= item.group(1)!.length;
        var v = item.group(2)!;
        if (v.startsWith('#')) continue;
        v = v.replaceAll('"', '').replaceAll("'", '');
        if (v.isNotEmpty) out.add(v);
        continue;
      }
      if (line.trim().isEmpty || line.trim().startsWith('#')) continue;
      break; // خرجنا من قائمة assets
    }
    return out;
  }
}

/// محقق ساكن لتغييرات Dart حين لا تتوفر أدوات الاختبار (لا Flutter SDK على
/// الهاتف). لا يحلّ محل `flutter test`؛ يلتقط فقط أخطاء بنيوية حقيقية:
/// أقواس/سلاسل غير متوازنة، استيراد ملف غير موجود، أو حزمة غير مُعلنة.
class NasiyahStaticVerifier {
  const NasiyahStaticVerifier();

  /// مشاكل ملف Dart واحد؛ قائمة فارغة = لا مشاكل مكتشفة.
  /// [exists] يتحقق من وجود مسار نسبي لجذر مجلد التطبيق، و[pubspec] نص pubspec.
  List<String> problemsFor(String path, String text,
      {required String appRootRelative,
      required bool Function(String appRelativePath) exists,
      required String pubspec}) {
    final problems = <String>[];
    final bracket = bracketProblem(text);
    if (bracket != null) problems.add('$path: $bracket');

    final base = appRootRelative == '.' ? '' : '$appRootRelative/';
    final from = path.startsWith(base) ? path.substring(base.length) : path;
    final pkg = RegExp(r'^name:\s*([A-Za-z0-9_]+)\s*$', multiLine: true)
            .firstMatch(pubspec)
            ?.group(1) ??
        '';
    for (final m in NasiyahCodeHealthScanner._directive.allMatches(text)) {
      for (final q in NasiyahCodeHealthScanner._quoted.allMatches(m.group(0)!)) {
        final target = q.group(1)!;
        if (target.startsWith('package:') &&
            !(pkg.isNotEmpty && target.startsWith('package:$pkg/'))) {
          final name = target.substring('package:'.length).split('/').first;
          final declared = RegExp('^\\s+$name:', multiLine: true).hasMatch(pubspec);
          if (!declared) {
            problems.add('$path: يستورد الحزمة $name وهي غير مُعلَنة في pubspec.yaml');
          }
          continue;
        }
        final resolved =
            NasiyahCodeHealthScanner.resolveDirective(from, target, pkg);
        if (resolved != null && !exists(resolved)) {
          problems.add('$path: الاستيراد $target يشير إلى ملف غير موجود');
        }
      }
    }
    return problems;
  }

  /// يتحقق من توازن الأقواس مع مراعاة التعليقات والسلاسل (بما فيها الخام
  /// والثلاثية و`${}`). يعيد وصف المشكلة أو null.
  static String? bracketProblem(String s) {
    final stack = <String>[];
    final outer = <List<Object>>[];
    String? quote;
    var raw = false;
    var i = 0;
    final n = s.length;
    bool isIdent(String c) => RegExp(r'[A-Za-z0-9_$]').hasMatch(c);
    while (i < n) {
      final c = s[i];
      if (quote != null) {
        if (!raw && c == '\\') {
          i += 2;
          continue;
        }
        if (!raw && c == r'$' && i + 1 < n && s[i + 1] == '{') {
          outer.add([quote, raw]);
          stack.add(r'$');
          quote = null;
          i += 2;
          continue;
        }
        if (s.startsWith(quote, i)) {
          i += quote.length;
          quote = null;
          continue;
        }
        if (quote.length == 1 && c == '\n') return 'سلسلة نصية غير مغلقة';
        i++;
        continue;
      }
      final next = i + 1 < n ? s[i + 1] : '';
      if (c == '/' && next == '/') {
        while (i < n && s[i] != '\n') {
          i++;
        }
        continue;
      }
      if (c == '/' && next == '*') {
        var depth = 1;
        i += 2;
        while (i < n && depth > 0) {
          if (s.startsWith('/*', i)) {
            depth++;
            i += 2;
          } else if (s.startsWith('*/', i)) {
            depth--;
            i += 2;
          } else {
            i++;
          }
        }
        if (depth > 0) return 'تعليق متعدد الأسطر غير مغلق';
        continue;
      }
      if (c == "'" || c == '"') {
        final triple = s.startsWith(c * 3, i);
        raw = i > 0 && s[i - 1] == 'r' && (i < 2 || !isIdent(s[i - 2]));
        quote = triple ? c * 3 : c;
        i += quote.length;
        continue;
      }
      if (c == '(' || c == '[' || c == '{') {
        stack.add(c);
      } else if (c == ')' || c == ']' || c == '}') {
        if (stack.isEmpty) return 'قوس إغلاق زائد «$c»';
        final top = stack.removeLast();
        if (top == r'$') {
          if (c != '}') return 'قوس غير متطابق داخل تعبير سلسلة';
          final o = outer.removeLast();
          quote = o[0] as String;
          raw = o[1] as bool;
        } else if (!((top == '(' && c == ')') ||
            (top == '[' && c == ']') ||
            (top == '{' && c == '}'))) {
          return 'قوسان غير متطابقين «$top» و«$c»';
        }
      }
      i++;
    }
    if (quote != null) return 'سلسلة نصية غير مغلقة';
    if (stack.isNotEmpty) return 'أقواس غير مغلقة (${stack.length})';
    return null;
  }
}
