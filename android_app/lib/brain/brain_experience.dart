import 'dart:convert';

import 'brain_memory.dart' show formatBrainTimestamp;

/// Lifecycle of an experience (matches the `experiences.status` CHECK).
///
/// `proposed` is the default: an experience is never `verified` unless a
/// caller explicitly says so (same rule as the backend's `learning.py`).
enum ExperienceStatus {
  proposed('proposed'),
  verified('verified'),
  useful('useful'),
  failed('failed');

  const ExperienceStatus(this.dbValue);
  final String dbValue;

  static ExperienceStatus? fromDb(String value) {
    for (final s in ExperienceStatus.values) {
      if (s.dbValue == value) return s;
    }
    return null;
  }

  /// `verified` and `useful` experiences are protected from hard deletion.
  bool get isProtected =>
      this == ExperienceStatus.verified || this == ExperienceStatus.useful;
}

/// Provenance of an experience (matches the `experiences.source` CHECK).
enum ExperienceSource {
  user('user'),
  extracted('extracted'),
  importedData('import'),
  system('system');

  const ExperienceSource(this.dbValue);
  final String dbValue;

  static ExperienceSource? fromDb(String value) {
    for (final s in ExperienceSource.values) {
      if (s.dbValue == value) return s;
    }
    return null;
  }
}

/// Sort order for listings. Whitelisted: never built from user text.
enum ExperienceSort { updatedDesc, updatedAsc, createdDesc, createdAsc, titleAsc }

/// One row of the `experiences` table. Immutable. Dates are UTC.
/// (Timestamps use `formatBrainTimestamp` / `parseBrainTimestamp` from
/// `brain_memory.dart`, shared with the other repositories.)
class BrainExperience {
  const BrainExperience({
    required this.id,
    required this.title,
    required this.content,
    required this.outcome,
    required this.type,
    required this.source,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    required this.metadata,
    this.projectId,
    this.taskId,
  });

  final String id;
  final String? projectId;
  final String? taskId;
  final String title;
  final String content;
  final String outcome;
  final String type;
  final ExperienceSource source;
  final ExperienceStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final Map<String, dynamic> metadata;

  Map<String, dynamic> toJson() => {
        'id': id,
        'project_id': projectId,
        'task_id': taskId,
        'title': title,
        'content': content,
        'outcome': outcome,
        'type': type,
        'source': source.dbValue,
        'status': status.dbValue,
        'created_at': formatBrainTimestamp(createdAt),
        'updated_at': formatBrainTimestamp(updatedAt),
        'metadata': metadata,
      };

  @override
  String toString() => 'BrainExperience(${jsonEncode(toJson())})';
}
