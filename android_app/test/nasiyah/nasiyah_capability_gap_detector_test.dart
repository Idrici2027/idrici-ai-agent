import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_capability_gap_detector.dart';

void main() {
  const detector = NasiyahCapabilityGapDetector();

  Map<String, Object?> inventory(List<Map<String, Object?>> items) => {
        'missing_or_incomplete': items,
      };

  Map<String, Object?> gap({
    String id = 'zip-gap',
    String status = 'missing',
    String severity = 'high',
    String kind = 'capability',
  }) =>
      {
        'id': id,
        'kind': kind,
        'title': 'ZIP extraction',
        'status': status,
        'severity': severity,
        'impact': 'Required to open compressed releases',
        'matched': <String>[],
        'unmatched': ['ZLibDecoder'],
      };

  test('reports missing capability and links the matching C10 plan step', () {
    final report = detector.detect(
      inventory: inventory([gap()]),
      plan: {
        'steps': [
          {'id': 'zip-gap', 'order': 2, 'expected_result': 'Read deflate ZIPs'}
        ]
      },
    );
    expect(report.gaps, hasLength(1));
    expect(report.gaps.single.status, 'missing');
    expect(report.gaps.single.planStepId, 'zip-gap');
    expect(report.gaps.single.priority, CapabilityGapPriority.high);
  });

  test('ignores present, safeguard and duplicate entries', () {
    final report = detector.detect(
      inventory: inventory([
        gap(status: 'present'),
        gap(kind: 'safeguard'),
        gap(),
        gap(),
      ]),
      plan: const {},
    );
    expect(report.gaps, hasLength(1));
  });

  test('does not infer historical evidence from similar wording', () {
    final report = detector.detect(
      inventory: inventory([gap()]),
      plan: const {},
      analyses: [
        {'goal': 'ZIP extraction was discussed'}
      ],
      lessons: [
        {'title': 'Improve ZIP extraction'}
      ],
    );
    expect(report.gaps.single.hasDirectHistoricalEvidence, isFalse);
    expect(report.gaps.single.evidence.map((e) => e.source), ['C9']);
  });

  test('attaches C18 and C19 only on exact id or title references', () {
    final report = detector.detect(
      inventory: inventory([gap()]),
      plan: const {},
      analyses: [
        {'capability_id': 'zip-gap'}
      ],
      lessons: [
        {'target': 'ZIP extraction'}
      ],
    );
    expect(report.gaps.single.hasDirectHistoricalEvidence, isTrue);
    expect(report.gaps.single.evidence.map((e) => e.source), ['C9', 'C18', 'C19']);
  });

  test('orders high before medium and low without inventing missing records', () {
    final report = detector.detect(
      inventory: inventory([
        gap(id: 'low', severity: 'low'),
        gap(id: 'high', severity: 'high'),
        gap(id: 'medium', severity: 'medium'),
      ]),
      plan: const {},
    );
    expect(report.gaps.map((e) => e.id), ['high', 'medium', 'low']);
  });
}
