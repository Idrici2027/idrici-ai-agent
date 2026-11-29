import 'math_logic_adapter.dart';

enum VerificationStatus { verified, calculated, uncertain, rejected }

class VerificationResult {
  const VerificationResult({required this.status, required this.summary, this.expected, this.actual});
  final VerificationStatus status;
  final String summary;
  final Object? expected;
  final Object? actual;
  bool get accepted => status == VerificationStatus.verified || status == VerificationStatus.calculated;
}

class ToolEvidence {
  const ToolEvidence({required this.toolId, required this.success, this.expected, this.actual, this.note = ''});
  final String toolId;
  final bool success;
  final Object? expected;
  final Object? actual;
  final String note;
}

/// C47: separates deterministic checks from unsupported claims.
class AnswerVerifier {
  const AnswerVerifier({this.math = const MathLogicAdapter()});
  final MathLogicAdapter math;

  VerificationResult verifyArithmetic(String expression, {required double claimedValue, double tolerance = 1e-9}) {
    try {
      final actual = math.calculate(expression).value;
      final ok = (actual - claimedValue).abs() <= tolerance * (1 + actual.abs());
      return VerificationResult(status: ok ? VerificationStatus.calculated : VerificationStatus.rejected,
        summary: ok ? 'Arithmetic independently recalculated.' : 'Claimed result differs from calculation.',
        expected: actual, actual: claimedValue);
    } on Object catch (e) {
      return VerificationResult(status: VerificationStatus.uncertain, summary: 'Arithmetic could not be verified: $e');
    }
  }

  VerificationResult verifyTool(ToolEvidence evidence) {
    if (!evidence.success) return VerificationResult(status: VerificationStatus.rejected,
      summary: 'Tool ${evidence.toolId} reported failure: ${evidence.note}', expected: evidence.expected, actual: evidence.actual);
    if (evidence.expected != null && evidence.actual != evidence.expected) {
      return VerificationResult(status: VerificationStatus.rejected,
        summary: 'Tool output does not match expected value.', expected: evidence.expected, actual: evidence.actual);
    }
    if (evidence.expected == null) return VerificationResult(status: VerificationStatus.uncertain,
      summary: 'Tool reported success, but no independent expected value was supplied.', actual: evidence.actual);
    return VerificationResult(status: VerificationStatus.verified,
      summary: 'Tool output matches the supplied expected value.', expected: evidence.expected, actual: evidence.actual);
  }

  VerificationResult classifyClaim({required bool hasEvidence, required bool independentlyChecked, String note = ''}) {
    if (independentlyChecked) return VerificationResult(status: VerificationStatus.verified, summary: note.isEmpty ? 'Independently checked.' : note);
    if (hasEvidence) return VerificationResult(status: VerificationStatus.uncertain, summary: note.isEmpty ? 'Evidence exists but is not independently verified.' : note);
    return const VerificationResult(status: VerificationStatus.uncertain, summary: 'No supporting evidence supplied; treat as unverified.');
  }
}
