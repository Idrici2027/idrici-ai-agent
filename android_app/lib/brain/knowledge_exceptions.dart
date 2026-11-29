import 'brain_migration.dart';

/// Errors raised by `KnowledgeRepository`. All extend [BrainStorageException]
/// so callers can catch the whole storage layer at once, or one case
/// precisely. Nothing in the repository swallows a database error: it is
/// either mapped to one of these or wrapped in [KnowledgeStorageException]
/// with its cause.

/// Input rejected before touching the database.
class KnowledgeValidationException extends BrainStorageException {
  KnowledgeValidationException(this.field, String problem)
      : super('Invalid $field: $problem');
  final String field;
}

/// No knowledge item with this id.
class KnowledgeNotFoundException extends BrainStorageException {
  KnowledgeNotFoundException(this.id)
      : super('Knowledge "$id" does not exist');
  final String id;
}

/// A knowledge item with this id already exists; nothing was written.
class KnowledgeDuplicateIdException extends BrainStorageException {
  KnowledgeDuplicateIdException(this.id)
      : super('A knowledge item with id "$id" already exists');
  final String id;
}

/// A knowledge item with the same title and content already exists.
class KnowledgeDuplicateContentException extends BrainStorageException {
  KnowledgeDuplicateContentException(this.existingId)
      : super('A knowledge item with identical title and content already '
            'exists (id "$existingId")');
  final String existingId;
}

/// The item changed since the caller read it (`expectedUpdatedAt` differs).
class KnowledgeConflictException extends BrainStorageException {
  KnowledgeConflictException(this.id, this.expected, this.actual)
      : super('Knowledge "$id" was modified concurrently '
            '(expected updated_at $expected, found $actual)');
  final String id;
  final String expected;
  final String actual;
}

/// A hard delete was refused to protect data (not confirmed, not archived,
/// or still linked to memories / skills).
class KnowledgeDeletionRefusedException extends BrainStorageException {
  KnowledgeDeletionRefusedException(this.id, String reason)
      : super('Deletion of knowledge "$id" refused: $reason');
  final String id;
}

/// A relationship operation was refused (link already present, missing link,
/// unknown memory...).
class KnowledgeLinkException extends BrainStorageException {
  KnowledgeLinkException(this.knowledgeId, this.memoryId, String problem)
      : super('Link knowledge "$knowledgeId" <-> memory "$memoryId": $problem');
  final String knowledgeId;
  final String memoryId;
}

/// A stored row could not be read back (corrupted date / metadata / value).
class KnowledgeDataException extends BrainStorageException {
  KnowledgeDataException(this.id, String detail)
      : super('Knowledge "$id" holds unreadable data: $detail');
  final String id;
}

/// An unexpected database failure. [cause] is the original error.
class KnowledgeStorageException extends BrainStorageException {
  KnowledgeStorageException(this.operation, this.cause)
      : super('Knowledge $operation failed: $cause');
  final String operation;
  final Object cause;
}
