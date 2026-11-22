import 'dart:convert';

import 'brain_memory.dart' show formatBrainTimestamp;

/// Lifecycle of a skill (matches the `skills.status` CHECK).
enum SkillStatus {
  active('active'),
  archived('archived');

  const SkillStatus(this.dbValue);
  final String dbValue;

  static SkillStatus? fromDb(String value) {
    for (final s in SkillStatus.values) {
      if (s.dbValue == value) return s;
    }
    return null;
  }
}

/// Provenance of a skill (matches the `skills.source` CHECK).
enum SkillSource {
  user('user'),
  extracted('extracted'),
  importedData('import'),
  system('system');

  const SkillSource(this.dbValue);
  final String dbValue;

  static SkillSource? fromDb(String value) {
    for (final s in SkillSource.values) {
      if (s.dbValue == value) return s;
    }
    return null;
  }
}

/// Sort order for listings. Whitelisted: never built from user text.
enum SkillSort { updatedDesc, updatedAsc, createdDesc, createdAsc, nameAsc }

/// One row of the `skills` table. Immutable. Dates are UTC.
class BrainSkill {
  const BrainSkill({
    required this.id,
    required this.name,
    required this.description,
    required this.content,
    required this.type,
    required this.source,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    required this.metadata,
  });

  final String id;
  final String name;
  final String description;
  final String content;
  final String type;
  final SkillSource source;
  final SkillStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final Map<String, dynamic> metadata;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'content': content,
        'type': type,
        'source': source.dbValue,
        'status': status.dbValue,
        'created_at': formatBrainTimestamp(createdAt),
        'updated_at': formatBrainTimestamp(updatedAt),
        'metadata': metadata,
      };

  @override
  String toString() => 'BrainSkill(${jsonEncode(toJson())})';
}
