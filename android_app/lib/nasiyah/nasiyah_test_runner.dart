import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'nasiyah_code_editor.dart';
import 'nasiyah_workspace.dart';

/// F60/F61 — تشغيل اختبارات التغيير المولَّد.
///
/// على جهاز Android لا يتوفر `flutter test`؛ لذلك يُحقن مشغّل اختبارات.
/// الافتراضي [FlutterTestRunner] يشغّل `flutter test` (أو `dart test` لمشروع
/// Dart صرف) في بيئة تطوير فيها SDK. إن تعذّر التشغيل يُسجَّل ذلك بصدق
/// (`executed=false`) ولا يُدَّعى النجاح ولا تُخترع نتائج.
///
/// F61 يضيف:
///  * قائمة سماح صارمة للأوامر: `flutter test <مسارات>` أو `dart test <مسارات>`
///    فقط، بلا shell، والمسارات تُتحقق (نسبية، داخل `test/`، تنتهي بـ
///    `_test.dart`، لا تبدأ بـ `-`). لا يُنفَّذ أي أمر يرسله النموذج.
///  * مهلة حقيقية مع إيقاف العملية (kill) عند انتهائها.
///  * قطع المخرجات الطويلة (يُحتفظ بذيلها).
///  * تصنيف الفشل وقراءة الأعداد (نجح/فشل) من المخرجات.
enum NasiyahTestFailureKind {
  none,
  notExecuted,
  compile,
  assertion,
  timeout,
  noTests,
  unknown,
}

class NasiyahTestRun {
  const NasiyahTestRun({
    required this.command,
    required this.exitCode,
    required this.output,
    required this.executed,
    this.timedOut = false,
    this.durationMs = 0,
    this.refusal,
  });

  final String command;

  /// null إذا لم يمكن تشغيل الأدوات أصلاً.
  final int? exitCode;
  final String output;

  /// false = لم يمكن تشغيل الاختبارات (لا SDK / أمر مرفوض / بيئة غير مناسبة).
  final bool executed;

  /// انتهت المهلة وأُوقفت العملية.
  final bool timedOut;
  final int durationMs;

  /// سبب رفض الأمر قبل التشغيل (قائمة السماح).
  final String? refusal;

  /// نجاح حقيقي: نُفِّذ، لم تنتهِ المهلة، ورمز الخروج 0، ولم يُقل «لا اختبارات».
  bool get passed =>
      executed && !timedOut && exitCode == 0 && classifyTestFailure(this) == NasiyahTestFailureKind.none;

  /// عدد الاختبارات الناجحة/الفاشلة كما في مخرجات `flutter test` (null إن تعذّر).
  int? get passedCount => _lastCounter(RegExp(r'\+(\d+)'));
  int? get failedCount => _lastCounter(RegExp(r'-(\d+)'));

  int? _lastCounter(RegExp re) {
    int? last;
    for (final m in re.allMatches(output)) {
      last = int.tryParse(m.group(1)!);
    }
    return last;
  }
}

/// يصنّف نتيجة تشغيل (none = نجاح فعلي).
NasiyahTestFailureKind classifyTestFailure(NasiyahTestRun run) {
  if (!run.executed) return NasiyahTestFailureKind.notExecuted;
  if (run.timedOut) return NasiyahTestFailureKind.timeout;
  final out = run.output;
  final noTests = out.contains('No tests ran') ||
      out.contains('Test directory') && out.contains('not found') ||
      out.contains('Could not find') && out.contains('test');
  if (noTests) return NasiyahTestFailureKind.noTests;
  if (run.exitCode == 0) return NasiyahTestFailureKind.none;
  if (out.contains('Compilation failed') ||
      out.contains('Failed to load') ||
      RegExp(r"\.dart:\d+:\d+: Error").hasMatch(out) ||
      out.contains("isn't defined") ||
      out.contains('Error: ')) {
    return NasiyahTestFailureKind.compile;
  }
  if (out.contains('Expected:') ||
      out.contains('Test failed') ||
      out.contains('Some tests failed') ||
      out.contains('[E]')) {
    return NasiyahTestFailureKind.assertion;
  }
  return NasiyahTestFailureKind.unknown;
}

String describeTestFailureKind(NasiyahTestFailureKind k) {
  switch (k) {
    case NasiyahTestFailureKind.none:
      return 'نجاح';
    case NasiyahTestFailureKind.notExecuted:
      return 'لم تُنفَّذ';
    case NasiyahTestFailureKind.compile:
      return 'خطأ ترجمة/تحميل';
    case NasiyahTestFailureKind.assertion:
      return 'فشل تأكيد';
    case NasiyahTestFailureKind.timeout:
      return 'انتهت المهلة';
    case NasiyahTestFailureKind.noTests:
      return 'لا اختبارات نُفِّذت';
    case NasiyahTestFailureKind.unknown:
      return 'فشل غير مصنَّف';
  }
}

/// واجهة مشغّل الاختبارات (توقيعها ثابت منذ F60).
abstract class NasiyahTestRunner {
  Future<NasiyahTestRun> run({
    required NasiyahWorkspace ws,
    required List<String> testPaths,
  });
}

typedef NasiyahProcessStarter = Future<Process> Function(
    String executable, List<String> arguments,
    {String? workingDirectory});

/// يشغّل `flutter test` / `dart test` بقائمة سماح صارمة.
class FlutterTestRunner implements NasiyahTestRunner {
  const FlutterTestRunner({
    this.flutterBin = 'flutter',
    this.dartBin = 'dart',
    this.timeout = const Duration(minutes: 10),
    this.starter,
    this.maxOutputChars = 200000,
  });

  final String flutterBin;
  final String dartBin;
  final Duration timeout;
  final NasiyahProcessStarter? starter;
  final int maxOutputChars;

  static final RegExp _safeTestPath = RegExp(r'^[A-Za-z0-9_./\-]+_test\.dart$');

  /// يتحقق من مسار اختبار واحد. يعيد سبب الرفض أو null.
  static String? testPathError(String path) {
    final bad = NasiyahCodeEditor.pathError(path);
    if (bad != null) return '$bad: $path';
    if (path.startsWith('-')) return 'مسار يبدأ بـ - مرفوض: $path';
    if (!_safeTestPath.hasMatch(path)) return 'مسار اختبار غير مسموح: $path';
    if (!NasiyahCodeEditor.isTestPath(path)) {
      return 'الاختبار يجب أن يكون تحت test/: $path';
    }
    return null;
  }

  /// مجلد التطبيق (الذي فيه pubspec.yaml) نسبةً إلى `source/`.
  static String? appRootRelative(NasiyahWorkspace ws) {
    final sep = Platform.pathSeparator;
    if (File('${ws.filesPath}${sep}pubspec.yaml').existsSync()) return '.';
    if (File('${ws.filesPath}${sep}android_app${sep}pubspec.yaml').existsSync()) {
      return 'android_app';
    }
    return null;
  }

  @override
  Future<NasiyahTestRun> run({
    required NasiyahWorkspace ws,
    required List<String> testPaths,
  }) async {
    final started = DateTime.now();
    int elapsed() => DateTime.now().difference(started).inMilliseconds;

    if (testPaths.isEmpty) {
      return NasiyahTestRun(
          command: '(لا اختبارات)',
          exitCode: null,
          output: 'لا توجد اختبارات لتشغيلها؛ لا يُعدّ ذلك نجاحاً.',
          executed: false,
          refusal: 'قائمة الاختبارات فارغة');
    }
    for (final p in testPaths) {
      final bad = testPathError(p);
      if (bad != null) {
        return NasiyahTestRun(
            command: '(مرفوض)',
            exitCode: null,
            output: 'رُفض التشغيل: $bad',
            executed: false,
            refusal: bad);
      }
    }
    final rootRel = appRootRelative(ws);
    if (rootRel == null) {
      return const NasiyahTestRun(
          command: '(بلا pubspec.yaml)',
          exitCode: null,
          output: 'لم يوجد pubspec.yaml في نسخة العمل؛ لا يمكن تشغيل الاختبارات.',
          executed: false);
    }
    final sep = Platform.pathSeparator;
    final workDir = rootRel == '.'
        ? ws.filesPath
        : '${ws.filesPath}$sep$rootRel';
    // مسارات الاختبار نسبةً إلى جذر المستودع؛ تُحوَّل إلى نسبية لمجلد التطبيق.
    final rel = <String>[];
    for (final p in testPaths) {
      if (rootRel != '.' && p.startsWith('$rootRel/')) {
        rel.add(p.substring(rootRel.length + 1));
      } else if (rootRel != '.') {
        return NasiyahTestRun(
            command: '(مرفوض)',
            exitCode: null,
            output: 'اختبار خارج مجلد التطبيق: $p',
            executed: false,
            refusal: 'اختبار خارج مجلد التطبيق');
      } else {
        rel.add(p);
      }
    }
    String pubspec = '';
    try {
      pubspec = File('$workDir${sep}pubspec.yaml').readAsStringSync();
    } catch (_) {}
    final isFlutter = RegExp(r'sdk:\s*flutter').hasMatch(pubspec);
    final exe = isFlutter ? flutterBin : dartBin;
    final args = <String>['test', ...rel];
    final command = '$exe ${args.join(' ')}';

    // قائمة السماح: الملف التنفيذي والأمر الفرعي ثابتان.
    final exeName = exe.split(RegExp(r'[\\/]')).last;
    if (!(exeName == 'flutter' || exeName == 'dart' ||
        exeName == 'flutter.bat' || exeName == 'dart.bat') ||
        args.first != 'test') {
      return NasiyahTestRun(
          command: command,
          exitCode: null,
          output: 'أمر غير مسموح: $command',
          executed: false,
          refusal: 'أمر خارج قائمة السماح');
    }

    final Process proc;
    try {
      final start = starter ??
          (String e, List<String> a, {String? workingDirectory}) =>
              Process.start(e, a, workingDirectory: workingDirectory);
      proc = await start(exe, args, workingDirectory: workDir);
    } catch (e) {
      return NasiyahTestRun(
        command: command,
        exitCode: null,
        output: 'تعذّر تشغيل $exe (غير متاح في هذه البيئة): $e',
        executed: false,
        durationMs: elapsed(),
      );
    }

    final out = StringBuffer();
    const dec = Utf8Decoder(allowMalformed: true);
    final subs = <StreamSubscription<String>>[
      proc.stdout.transform(dec).listen(out.write),
      proc.stderr.transform(dec).listen(out.write),
    ];
    var timedOut = false;
    int? code;
    try {
      code = await proc.exitCode.timeout(timeout);
    } on TimeoutException {
      timedOut = true;
      proc.kill(ProcessSignal.sigkill);
    }
    try {
      await Future.wait(subs.map((s) => s.asFuture<void>()))
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      for (final s in subs) {
        await s.cancel();
      }
    }
    var text = out.toString();
    if (text.length > maxOutputChars) {
      text = '…(قُطع)…\n${text.substring(text.length - maxOutputChars)}';
    }
    if (timedOut) {
      text = '$text\nانتهت المهلة (${timeout.inSeconds} ث) وأُوقفت العملية.';
    }
    return NasiyahTestRun(
      command: command,
      exitCode: timedOut ? null : code,
      output: text,
      executed: true,
      timedOut: timedOut,
      durationMs: elapsed(),
    );
  }
}
