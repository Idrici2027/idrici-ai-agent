/// C20 — discovers capability gaps from the C9 inventory, C10 plan,
/// C18 analysis and C19 lessons. This unit is read-only and deterministic.
///
/// Historical evidence is attached only when a record explicitly names the
/// exact capability id or title. Similar wording is never treated as proof.
enum CapabilityGapPriority { high, medium, low, unknown }

class CapabilityGapEvidence {
  const CapabilityGapEvidence({
    required this.source,
    required this.reference,
    required this.detail,
  });

  final String source;
  final String reference;
  final String detail;

  Map<String, Object?> toJson() => {
        'source': source,
        'reference': reference,
        'detail': detail,
      };
}

class CapabilityGap {
  const CapabilityGap({
    required this.id,
    required this.title,
    required this.status,
    required this.priority,
    required this.importance,
    required this.evidence,
    this.planStepId,
  });

  final String id;
  final String title;
  final String status;
  final CapabilityGapPriority priority;
  final String importance;
  final List<CapabilityGapEvidence> evidence;
  final String? planStepId;

  bool get hasDirectHistoricalEvidence =>
      evidence.any((item) => item.source == 'C18' || item.source == 'C19');

  Map<String, Object?> toJson() => {
        'id': id,
        'title': title,
        'status': status,
        'priority': priority.name,
        'importance': importance,
        'plan_step_id': planStepId,
        'has_direct_historical_evidence': hasDirectHistoricalEvidence,
        'evidence': evidence.map((item) => item.toJson()).toList(),
      };
}

class CapabilityGapReport {
  CapabilityGapReport(Iterable<CapabilityGap> gaps)
      : gaps = List.unmodifiable(gaps);

  final List<CapabilityGap> gaps;

  int get highPriorityCount =>
      gaps.where((gap) => gap.priority == CapabilityGapPriority.high).length;

  Map<String, Object?> toJson() => {
        'format': 1,
        'source': 'C9 inventory + C10 plan + directly linked C18/C19 records',
        'summary': {
          'gaps': gaps.length,
          'high_priority': highPriorityCount,
        },
        'gaps': gaps.map((gap) => gap.toJson()).toList(),
      };
}

class NasiyahCapabilityGapDetector {
  const NasiyahCapabilityGapDetector();

  CapabilityGapReport detect({
    required Map<String, Object?> inventory,
    required Map<String, Object?> plan,
    List<Map<String, Object?>> analyses = const [],
    List<Map<String, Object?>> lessons = const [],
  }) {
    final planSteps = _maps(plan['steps']);
    final planById = <String, Map<String, Object?>>{
      for (final step in planSteps)
        if (_string(step['id']).isNotEmpty) _string(step['id']): step,
    };

    final candidates = _maps(inventory['missing_or_incomplete']);
    final seen = <String>{};
    final gaps = <CapabilityGap>[];

    for (final item in candidates) {
      final id = _string(item['id']);
      final title = _string(item['title']);
      final status = _string(item['status']);
      if (id.isEmpty || title.isEmpty || !seen.add(id)) continue;
      if (_string(item['kind']) != 'capability') continue;
      if (!const {'missing', 'partial', 'placeholder'}.contains(status)) {
        continue;
      }

      final evidence = <CapabilityGapEvidence>[
        CapabilityGapEvidence(
          source: 'C9',
          reference: id,
          detail: 'Inventory status=$status; matched=${_stringList(item['matched']).join(', ')}; unmatched=${_stringList(item['unmatched']).join(', ')}',
        ),
      ];

      final step = planById[id];
      if (step != null) {
        evidence.add(CapabilityGapEvidence(
          source: 'C10',
          reference: id,
          detail: 'Planned step ${_string(step['order'])}: ${_string(step['expected_result'])}',
        ));
      }

      _appendExactHistory(evidence, 'C18', id, title, analyses);
      _appendExactHistory(evidence, 'C19', id, title, lessons);

      gaps.add(CapabilityGap(
        id: id,
        title: title,
        status: status,
        priority: _priority(item['severity']),
        importance: _string(item['impact']),
        evidence: evidence,
        planStepId: step == null ? null : id,
      ));
    }

    gaps.sort((a, b) {
      final byPriority = _priorityRank(a.priority).compareTo(_priorityRank(b.priority));
      return byPriority != 0 ? byPriority : a.id.compareTo(b.id);
    });
    return CapabilityGapReport(gaps);
  }

  static void _appendExactHistory(
    List<CapabilityGapEvidence> output,
    String source,
    String id,
    String title,
    List<Map<String, Object?>> records,
  ) {
    for (final record in records) {
      final reference = _exactReference(record, id, title);
      if (reference == null) continue;
      output.add(CapabilityGapEvidence(
        source: source,
        reference: reference,
        detail: 'Direct exact reference to capability $id',
      ));
    }
  }

  static String? _exactReference(
    Map<String, Object?> record,
    String id,
    String title,
  ) {
    const referenceKeys = {
      'id',
      'gap_id',
      'capability_id',
      'target_id',
      'title',
      'goal',
      'task',
      'target',
      'signature',
    };
    for (final entry in record.entries) {
      if (!referenceKeys.contains(entry.key)) continue;
      final value = entry.value;
      if (value is String && (value == id || value == title)) {
        return value;
      }
    }
    return null;
  }

  static List<Map<String, Object?>> _maps(Object? value) {
    if (value is! List) return const [];
    return value
        .whereType<Map>()
        .map((item) => Map<String, Object?>.from(item))
        .toList(growable: false);
  }

  static List<String> _stringList(Object? value) {
    if (value is! List) return const [];
    return value.whereType<String>().toList(growable: false);
  }

  static String _string(Object? value) => value is String ? value : '';

  static CapabilityGapPriority _priority(Object? value) {
    switch (value) {
      case 'high':
        return CapabilityGapPriority.high;
      case 'medium':
        return CapabilityGapPriority.medium;
      case 'low':
        return CapabilityGapPriority.low;
      default:
        return CapabilityGapPriority.unknown;
    }
  }

  static int _priorityRank(CapabilityGapPriority value) {
    switch (value) {
      case CapabilityGapPriority.high:
        return 0;
      case CapabilityGapPriority.medium:
        return 1;
      case CapabilityGapPriority.low:
        return 2;
      case CapabilityGapPriority.unknown:
        return 3;
    }
  }
}
