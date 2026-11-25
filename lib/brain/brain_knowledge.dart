import 'dart:convert';

import 'brain_memory.dart' show formatBrainTimestamp;

/// Lifecycle of a knowledge item (matches the `knowledge.status` CHECK).
enum KnowledgeStatus {
  active('active'),
  archived('archived');

  const KnowledgeStatus(this.dbValue);
  final String dbValue;

  static KnowledgeStatus? fromDb(String value) {
    for (final s in KnowledgeStatus.values) {
      if (s.dbValue == value) return s;
    }
    return null;
  }
}

/// Provenance of a knowledge item (matches the `knowledge.source` CHECK).
enum KnowledgeSource {
  user('user'),
  extracted('extracted'),
  importedData('import'),
  system('system');

  const KnowledgeSource(this.dbValue);
  final String dbValue;

  static KnowledgeSource? fromDb(String value) {
    for (final s in KnowledgeSource.values) {
      if (s.dbValue == value) return s;
    }
    return null;
  }
}

/// Sort order for listings. Whitelisted: never built from user text.
enum KnowledgeSort {
  updatedDesc,
  updatedAsc,
  createdDesc,
  createdAsc,
  titleAsc,
}

/// One row of the `knowledge` table. Immutable. Dates are UTC.
/// (Timestamps use `formatBrainTimestamp` / `parseBrainTimestamp` from
/// `brain_memory.dart`, shared with the Memories repository.)
class BrainKnowledge {
  const BrainKnowledge({
    required this.id,
    required this.title,
    required this.content,
    required this.type,
    required this.source,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    required this.metadata,
  });

  final String id;
  final String title;
  final String content;
  final String type;
  final KnowledgeSource source;
  final KnowledgeStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final Map<String, dynamic> metadata;

  bool get isArchived => status == KnowledgeStatus.archived;

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'content': content,
        'type': type,
        'source': source.dbValue,
        'status': status.dbValue,
        'created_at': formatBrainTimestamp(createdAt),
        'updated_at': formatBrainTimestamp(updatedAt),
        'metadata': metadata,
      };

  @override
  String toString() => 'BrainKnowledge(${jsonEncode(toJson())})';
}
