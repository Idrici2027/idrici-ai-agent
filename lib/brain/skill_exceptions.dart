import 'brain_migration.dart';

/// Errors raised by `SkillRepository`. All extend [BrainStorageException].
/// Nothing in the repository swallows a database error: it is either mapped to
/// one of these or wrapped in [SkillStorageException] with its cause.

/// Input rejected before touching the database.
class SkillValidationException extends BrainStorageException {
  SkillValidationException(this.field, String problem)
      : super('Invalid $field: $problem');
  final String field;
}

/// No skill with this id.
class SkillNotFoundException extends BrainStorageException {
  SkillNotFoundException(this.id) : super('Skill "$id" does not exist');
  final String id;
}

/// A skill with this id already exists; nothing was written.
class SkillDuplicateIdException extends BrainStorageException {
  SkillDuplicateIdException(this.id)
      : super('A skill with id "$id" already exists');
  final String id;
}

/// A skill with the same name (trimmed, case-insensitive) already exists.
class SkillDuplicateNameException extends BrainStorageException {
  SkillDuplicateNameException(this.existingId)
      : super('A skill with the same name already exists (id "$existingId")');
  final String existingId;
}

/// The skill changed since the caller read it (`expectedUpdatedAt`).
class SkillConflictException extends BrainStorageException {
  SkillConflictException(this.id, this.expected, this.actual)
      : super('Skill "$id" was modified concurrently '
            '(expected updated_at $expected, found $actual)');
  final String id;
  final String expected;
  final String actual;
}

/// A hard delete was refused to protect data (not confirmed, still active,
/// or still linked to knowledge / experiences).
class SkillDeletionRefusedException extends BrainStorageException {
  SkillDeletionRefusedException(this.id, String reason)
      : super('Deletion of skill "$id" refused: $reason');
  final String id;
}

/// A stored row could not be read back (corrupted date / metadata / value).
class SkillDataException extends BrainStorageException {
  SkillDataException(this.id, String detail)
      : super('Skill "$id" holds unreadable data: $detail');
  final String id;
}

/// An unexpected database failure. [cause] is the original error.
class SkillStorageException extends BrainStorageException {
  SkillStorageException(this.operation, this.cause)
      : super('Skill $operation failed: $cause');
  final String operation;
  final Object cause;
}

/// The knowledge item / experience a skill should be (un)linked to does not
/// exist. [kind] is `knowledge` or `experience`. Nothing was written.
class SkillLinkTargetNotFoundException extends BrainStorageException {
  SkillLinkTargetNotFoundException(this.kind, this.id)
      : super('Cannot link: $kind "$id" does not exist');
  final String kind;
  final String id;
}
