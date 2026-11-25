import 'brain_migration.dart';

/// Errors raised by `ExperienceRepository`. All extend [BrainStorageException]
/// so callers can catch the whole storage layer at once, or one case
/// precisely. Nothing in the repository swallows a database error: it is
/// either mapped to one of these or wrapped in [ExperienceStorageException]
/// with its cause.

/// Input rejected before touching the database.
class ExperienceValidationException extends BrainStorageException {
  ExperienceValidationException(this.field, String problem)
      : super('Invalid $field: $problem');
  final String field;
}

/// No experience with this id.
class ExperienceNotFoundException extends BrainStorageException {
  ExperienceNotFoundException(this.id)
      : super('Experience "$id" does not exist');
  final String id;
}

/// An experience with this id already exists; nothing was written.
class ExperienceDuplicateIdException extends BrainStorageException {
  ExperienceDuplicateIdException(this.id)
      : super('An experience with id "$id" already exists');
  final String id;
}

/// An experience with the same title, content, project and task exists.
class ExperienceDuplicateContentException extends BrainStorageException {
  ExperienceDuplicateContentException(this.existingId)
      : super('An experience with identical title, content, project and task '
            'already exists (id "$existingId")');
  final String existingId;
}

/// The experience changed since the caller read it (`expectedUpdatedAt`).
class ExperienceConflictException extends BrainStorageException {
  ExperienceConflictException(this.id, this.expected, this.actual)
      : super('Experience "$id" was modified concurrently '
            '(expected updated_at $expected, found $actual)');
  final String id;
  final String expected;
  final String actual;
}

/// A hard delete was refused to protect data (not confirmed, protected
/// status, or still linked to skills).
class ExperienceDeletionRefusedException extends BrainStorageException {
  ExperienceDeletionRefusedException(this.id, String reason)
      : super('Deletion of experience "$id" refused: $reason');
  final String id;
}

/// The project / task combination is inconsistent (for example the task
/// belongs to another project).
class ExperienceRelationException extends BrainStorageException {
  ExperienceRelationException(this.field, String problem)
      : super('Invalid relation ($field): $problem');
  final String field;
}

/// A stored row could not be read back (corrupted date / metadata / value).
class ExperienceDataException extends BrainStorageException {
  ExperienceDataException(this.id, String detail)
      : super('Experience "$id" holds unreadable data: $detail');
  final String id;
}

/// An unexpected database failure. [cause] is the original error.
class ExperienceStorageException extends BrainStorageException {
  ExperienceStorageException(this.operation, this.cause)
      : super('Experience $operation failed: $cause');
  final String operation;
  final Object cause;
}
