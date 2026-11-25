import 'brain_migration.dart';

/// Errors raised by `MemoryRepository`. All extend [BrainStorageException] so
/// callers can catch the whole storage layer at once, or one case precisely.
/// Nothing in the repository swallows a database error: it is either mapped to
/// one of these or wrapped in [MemoryStorageException] with its cause.

/// Input rejected before touching the database.
class MemoryValidationException extends BrainStorageException {
  MemoryValidationException(this.field, String problem)
      : super('Invalid $field: $problem');
  final String field;
}

/// No memory with this id.
class MemoryNotFoundException extends BrainStorageException {
  MemoryNotFoundException(this.id) : super('Memory "$id" does not exist');
  final String id;
}

/// A memory with this id already exists; nothing was written.
class MemoryDuplicateIdException extends BrainStorageException {
  MemoryDuplicateIdException(this.id)
      : super('A memory with id "$id" already exists');
  final String id;
}

/// A memory with the same content (same project) already exists.
class MemoryDuplicateContentException extends BrainStorageException {
  MemoryDuplicateContentException(this.existingId)
      : super('A memory with identical content already exists '
            '(id "$existingId")');
  final String existingId;
}

/// The memory changed since the caller read it (`expectedUpdatedAt` differs).
class MemoryConflictException extends BrainStorageException {
  MemoryConflictException(this.id, this.expected, this.actual)
      : super('Memory "$id" was modified concurrently '
            '(expected updated_at $expected, found $actual)');
  final String id;
  final String expected;
  final String actual;
}

/// A hard delete was refused to protect data (not confirmed, not archived,
/// or still linked to knowledge).
class MemoryDeletionRefusedException extends BrainStorageException {
  MemoryDeletionRefusedException(this.id, String reason)
      : super('Deletion of memory "$id" refused: $reason');
  final String id;
}

/// A stored row could not be read back (corrupted date / metadata / value).
class MemoryDataException extends BrainStorageException {
  MemoryDataException(this.id, String detail)
      : super('Memory "$id" holds unreadable data: $detail');
  final String id;
}

/// An unexpected database failure. [cause] is the original error.
class MemoryStorageException extends BrainStorageException {
  MemoryStorageException(this.operation, this.cause)
      : super('Memory $operation failed: $cause');
  final String operation;
  final Object cause;
}
