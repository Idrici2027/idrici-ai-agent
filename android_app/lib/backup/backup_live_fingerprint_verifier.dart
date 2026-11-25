import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import 'backup_activation_journal.dart';
import 'backup_activation_journal_store.dart';

// Part 3C3-B3-A — Post-crash LIVE database fingerprint verification.
//
// SCOPE: after a crash or restart, compare the live database FILE with the
// expected fingerprint (SHA-256 + size) stored in the activation journal, and
// record the outcome in that same journal (`liveCheck`). The file is only
// READ (type, size, streamed SHA-256). Nothing is opened as SQLite, written,
// renamed, moved, repaired, restored or deleted; the journal state is NOT
// changed (a check is a recorded result, not a transition); no rollback or
// other recovery is performed or decided here.
//
// WHEN: the journal must be `activationStarted`, `activated` or
// `verificationFailed` (the states in which the live file is expected to be
// the activated database). Other states are refused as `invalidTransition`.
//
// OUTCOMES (ActivationLiveCheckStatus): matched, missing, notRegularFile,
// unreadable, sizeMismatch, sha256Mismatch, expectedFingerprintMissing.
// Size is compared first; the digest is computed only when sizes agree.
//
// LIMITS: a SQLite `-wal` / `-shm` sibling is not considered (the database is
// not open after a crash); a file changed while it is being hashed is
// reported as a digest mismatch or, at worst, `unreadable`.
//
// PRIVACY: the record holds a status, a timestamp and, for mismatches, the
// observed size / digest. No path, no content, no logging.

/// Outcome of [LiveDatabaseFingerprintVerifier.verify]. Never throws.
class LiveFingerprintVerification {
  const LiveFingerprintVerification.recorded(
      ActivationLiveCheck this.check, ActivationJournal this.journal)
      : code = null;

  /// The check could not be made or recorded. [check] is set when it was made
  /// but writing it to the journal failed.
  const LiveFingerprintVerification.failed(ActivationJournalStoreCode this.code,
      {this.check})
      : journal = null;

  final ActivationLiveCheck? check;

  /// The journal as re-read after recording; null on failure.
  final ActivationJournal? journal;
  final ActivationJournalStoreCode? code;

  /// True when the result was written to the journal.
  bool get isRecorded => code == null;

  /// True only when recorded and the live file matched the fingerprint.
  bool get matched =>
      isRecorded && check?.status == ActivationLiveCheckStatus.matched;

  /// Missing, non-file, unreadable or mismatching file (recorded).
  bool get detectedProblem =>
      isRecorded && check?.status != ActivationLiveCheckStatus.matched;

  /// This verifier never activates, repairs or rolls back anything.
  bool get executedActivationOrRollback => false;
}

class LiveDatabaseFingerprintVerifier {
  LiveDatabaseFingerprintVerifier({
    required this.journals,
    required this.liveDatabasePath,
    this.clock,
  });

  /// Read from and written to (journal file only).
  final ActivationJournalStore journals;

  /// Full path of the live database file. Only read; never serialized.
  final String liveDatabasePath;

  /// Test seam; default `DateTime.now`.
  final DateTime Function()? clock;

  Future<LiveFingerprintVerification> verify(String transactionId) async {
    try {
      final read = await journals.read(transactionId);
      if (!read.isOk) return LiveFingerprintVerification.failed(read.code!);
      final journal = read.journal!;
      final s = journal.state;
      if (s != ActivationJournalState.activationStarted &&
          s != ActivationJournalState.activated &&
          s != ActivationJournalState.verificationFailed) {
        return const LiveFingerprintVerification.failed(
            ActivationJournalStoreCode.invalidTransition);
      }
      var at = (clock ?? DateTime.now)().toUtc();
      final updated = parseActivationJournalTimestamp(journal.updatedAt);
      if (updated != null && at.isBefore(updated)) at = updated;
      final check = await _inspect(journal, at.toIso8601String());
      final rec = await journals.recordLiveCheck(transactionId, check);
      if (!rec.isOk) {
        return LiveFingerprintVerification.failed(rec.code!, check: check);
      }
      return LiveFingerprintVerification.recorded(check, rec.journal!);
    } catch (_) {
      return const LiveFingerprintVerification.failed(
          ActivationJournalStoreCode.internalError);
    }
  }

  Future<ActivationLiveCheck> _inspect(
      ActivationJournal journal, String checkedAt) async {
    ActivationLiveCheck result(ActivationLiveCheckStatus status,
            {String? sha, int? size}) =>
        ActivationLiveCheck(
            status: status,
            checkedAt: checkedAt,
            actualSha256: sha,
            actualSizeBytes: size);

    final expected = journal.expectedLiveFingerprint;
    if (expected == null) {
      return result(ActivationLiveCheckStatus.expectedFingerprintMissing);
    }
    try {
      final type =
          await FileSystemEntity.type(liveDatabasePath, followLinks: false);
      if (type == FileSystemEntityType.notFound) {
        return result(ActivationLiveCheckStatus.missing);
      }
      if (type != FileSystemEntityType.file) {
        return result(ActivationLiveCheckStatus.notRegularFile);
      }
      final file = File(liveDatabasePath);
      final size = await file.length();
      if (size != expected.sizeBytes) {
        return result(ActivationLiveCheckStatus.sizeMismatch, size: size);
      }
      final digest = (await sha256.bind(file.openRead()).first).toString();
      if (digest != expected.sha256) {
        return result(ActivationLiveCheckStatus.sha256Mismatch,
            sha: digest, size: size);
      }
      return result(ActivationLiveCheckStatus.matched,
          sha: digest, size: size);
    } catch (_) {
      // Removed between the type check and the read, or not readable.
      try {
        if (await FileSystemEntity.type(liveDatabasePath,
                followLinks: false) ==
            FileSystemEntityType.notFound) {
          return result(ActivationLiveCheckStatus.missing);
        }
      } catch (_) {}
      return result(ActivationLiveCheckStatus.unreadable);
    }
  }
}
