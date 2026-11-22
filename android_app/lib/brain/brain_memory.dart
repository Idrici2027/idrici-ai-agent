import 'dart:convert';

/// Lifecycle of a memory (matches the `memories.status` CHECK).
enum MemoryStatus {
  active('active'),
  archived('archived');

  const MemoryStatus(this.dbValue);
  final String dbValue;

  static MemoryStatus? fromDb(String value) {
    for (final s in MemoryStatus.values) {
      if (s.dbValue == value) return s;
    }
    return null;
  }
}

/// Provenance of a memory (matches the `memories.source` CHECK).
enum MemorySource {
  user('user'),
  extracted('extracted'),
  importedData('import'),
  system('system');

  const MemorySource(this.dbValue);
  final String dbValue;

  static MemorySource? fromDb(String value) {
    for (final s in MemorySource.values) {
      if (s.dbValue == value) return s;
    }
    return null;
  }
}

/// Sort order for listings. Whitelisted: never built from user text.
enum MemorySort { updatedDesc, updatedAsc, createdDesc, createdAsc }

/// What `create` does when identical content already exists.
enum DuplicatePolicy {
  /// Throw `MemoryDuplicateContentException` (default; nothing is written).
  reject,

  /// Return the existing memory unchanged (nothing is written).
  returnExisting,
}

/// One row of the `memories` table. Immutable. Dates are UTC.
class BrainMemory {
  const BrainMemory({
    required this.id,
    required this.content,
    required this.type,
    required this.source,
    required this.status,
    required this.createdAt,
    required this.updatedAt,
    required this.metadata,
    this.projectId,
  });

  final String id;
  final String? projectId;
  final String content;
  final String type;
  final MemorySource source;
  final MemoryStatus status;
  final DateTime createdAt;
  final DateTime updatedAt;
  final Map<String, dynamic> metadata;

  bool get isArchived => status == MemoryStatus.archived;

  Map<String, dynamic> toJson() => {
        'id': id,
        'project_id': projectId,
        'content': content,
        'type': type,
        'source': source.dbValue,
        'status': status.dbValue,
        'created_at': formatBrainTimestamp(createdAt),
        'updated_at': formatBrainTimestamp(updatedAt),
        'metadata': metadata,
      };

  @override
  String toString() => 'BrainMemory(${jsonEncode(toJson())})';
}

/// Timestamp format written by the repositories: ISO-8601 UTC with
/// milliseconds, e.g. `2026-11-19T20:02:03.456Z`. (Lexicographic order equals
/// chronological order because the format is fixed-width.)
String formatBrainTimestamp(DateTime t) {
  final u = t.toUtc();
  String p(int v, int w) => v.toString().padLeft(w, '0');
  return '${p(u.year, 4)}-${p(u.month, 2)}-${p(u.day, 2)}'
      'T${p(u.hour, 2)}:${p(u.minute, 2)}:${p(u.second, 2)}'
      '.${p(u.millisecond, 3)}Z';
}

/// Parses a stored timestamp. Accepts both the repository format (with
/// milliseconds) and the schema default (`...SSZ`). Returns a UTC [DateTime];
/// throws [FormatException] for anything else (including values without a
/// timezone designator, which would be ambiguous).
DateTime parseBrainTimestamp(String s) {
  final ok = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,6})?Z$');
  if (!ok.hasMatch(s)) {
    throw FormatException('Not an ISO-8601 UTC timestamp', s);
  }
  return DateTime.parse(s).toUtc();
}
