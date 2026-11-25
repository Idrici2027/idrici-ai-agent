import 'dart:convert';
import 'dart:io';

/// C25: نتيجة اختبار مرتبطة بالأسلوب ومعرّف الحالة.
class MethodEvaluationResult {
  const MethodEvaluationResult({
    required this.methodId,
    required this.testId,
    required this.passed,
    required this.elapsedMicros,
    required this.resourceNote,
    required this.accuracy,
    required this.constraints,
    this.error,
  });

  final String methodId;
  final String testId;
  final bool passed;
  final int elapsedMicros;
  /// لا توفر dart:io قياساً محمولاً لذاكرة العملية على Android؛ يصرّح بذلك.
  final String resourceNote;
  /// نسبة تحقق المخرجات من المرجع المستقل، من 0 إلى 1.
  final double accuracy;
  final List<String> constraints;
  final String? error;

  Map<String, Object?> toJson() => {
        'method_id': methodId,
        'test_id': testId,
        'passed': passed,
        'elapsed_micros': elapsedMicros,
        'resource_note': resourceNote,
        'accuracy': accuracy,
        'constraints': constraints,
        'error': error,
      };
}

/// مشغّل قياس صغير مناسب للهاتف. لا يغيّر أي خوارزمية ولا يختار خوارزمية بديلة.
class MethodEvaluator {
  const MethodEvaluator();

  Future<MethodEvaluationResult> measure({
    required String methodId,
    required String testId,
    required Future<void> Function() check,
    required List<String> constraints,
  }) async {
    final watch = Stopwatch()..start();
    String? error;
    try {
      await check();
    } catch (e) {
      error = '$e';
    } finally {
      watch.stop();
    }
    return MethodEvaluationResult(
      methodId: methodId,
      testId: testId,
      passed: error == null,
      elapsedMicros: watch.elapsedMicroseconds,
      resourceNote: 'قياس الزمن فقط؛ قياس RAM/CPU غير متاح عبر واجهة Dart المحمولة.',
      accuracy: error == null ? 1.0 : 0.0,
      constraints: List.unmodifiable(constraints),
      error: error,
    );
  }

  String encodeJson(List<MethodEvaluationResult> results) =>
      const JsonEncoder.withIndent('  ').convert({
        'format': 'idrici-method-evaluation',
        'version': 1,
        'result_count': results.length,
        'passed': results.where((r) => r.passed).length,
        'failed': results.where((r) => !r.passed).length,
        'results': [for (final r in results) r.toJson()],
      });
}
