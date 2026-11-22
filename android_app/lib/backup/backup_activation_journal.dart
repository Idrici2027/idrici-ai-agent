import 'dart:convert';

import 'backup_live_snapshot.dart' show isValidRestoreIdentifier;
import 'backup_restore_transaction.dart'
    show RestoreTransactionRecord, kTransactionRecordFormatVersion;

// Part 3C3-B1-A — Activation journal MODEL, state machine and validation.
//
// SCOPE: a pure, in-memory data model. It describes the life of ONE restore
// transaction after it was prepared (Part 3C3-A2): prepared -> activation
// started -> activated / verification failed -> rollback started -> rolled
// back / rollback failed. It does NOT read or write any file, does NOT touch
// the live database, does NOT activate, replace, roll back or restore
// anything, and has no `dart:io` dependency. Persistence (atomic journal
// file, Part 3C3-B1-B), activation and rollback (later parts) will USE this
// model; nothing here performs them. A state name such as `activated` is a
// LABEL in a record, never an action.
//
// RELATION TO THE RESTORE TRANSACTION: the journal is a SEPARATE record. The
// `restore-transaction.json` (format version 1) is untouched and still says
// `activated:false`. The journal references the same transaction by
// `transactionId`, `stagingSessionId`, the restore-record format version
// and the two SHA-256 digests (snapshot, staged database) so that a later
// part can detect a journal that no longer belongs to its restore record.
//
// PRIVACY: identifiers, state names, timestamps and two digests only. No
// database contents, conversations, memories, passwords, API keys or paths.
//
// POST-CRASH LIVE FINGERPRINT (Part 3C3-B3-A, additive): a journal may carry
// two OPTIONAL fields. `expectedLiveFingerprint` (SHA-256 + size of the
// database the live file must be once the staged database is in place) is
// recorded when activation starts; `liveCheck` is the latest result of
// comparing the live file with it. Both are omitted from the JSON while
// absent, so every journal written before this part parses and serializes
// byte-for-byte as before. They are labels: nothing here reads the live file.
//
// ERRORS: nothing throws. Validation returns a stable [ActivationJournalProblem]
// code (no content); parsing returns an [ActivationJournalResult].

/// Journal format version written by this model. Any other value is refused
/// as [ActivationJournalProblem.unsupportedVersion].
const int kActivationJournalFormatVersion = 1;

/// Serialized journals larger than this are refused without being parsed.
const int kMaxActivationJournalBytes = 16 * 1024;

/// Upper bound on history entries. The transition graph is acyclic, so a
/// valid history can never exceed 6 entries; this is a defensive bound.
const int kMaxActivationJournalHistory = 16;

final RegExp _kJournalSha256 = RegExp(r'^[0-9a-f]{64}$');

final RegExp _kJournalTimestamp = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(\.\d{1,6})?Z$');

/// States of an activation journal.
///
/// - [prepared]: the restore transaction is prepared; nothing was started.
/// - [activationStarted]: activation was started (the journal is written
///   BEFORE the live database is touched, so a crash can be detected).
/// - [activated]: the staged database was activated and verified.
/// - [verificationFailed]: activation ran but the verification failed.
/// - [rollbackStarted]: a rollback was started (from [activated] or
///   [verificationFailed]).
/// - [rolledBack]: the rollback completed. TERMINAL.
/// - [rollbackFailed]: the rollback failed. TERMINAL in this model: it is
///   never silently reset; a retry would need an explicit new transition that
///   B1-A deliberately does not define.
enum ActivationJournalState {
  prepared,
  activationStarted,
  activated,
  verificationFailed,
  rollbackStarted,
  rolledBack,
  rollbackFailed,
}

/// Explicit allowed transitions. Anything not listed is refused. There is no
/// transition INTO [ActivationJournalState.prepared] (only creation yields
/// it), none out of the terminal states, and none from `rolledBack` to
/// `activated`. The graph has no cycle.
const Map<ActivationJournalState, Set<ActivationJournalState>>
    kActivationJournalTransitions = {
  ActivationJournalState.prepared: {ActivationJournalState.activationStarted},
  ActivationJournalState.activationStarted: {
    ActivationJournalState.activated,
    ActivationJournalState.verificationFailed,
  },
  ActivationJournalState.activated: {ActivationJournalState.rollbackStarted},
  ActivationJournalState.verificationFailed: {
    ActivationJournalState.rollbackStarted,
  },
  ActivationJournalState.rollbackStarted: {
    ActivationJournalState.rolledBack,
    ActivationJournalState.rollbackFailed,
  },
  ActivationJournalState.rolledBack: <ActivationJournalState>{},
  ActivationJournalState.rollbackFailed: <ActivationJournalState>{},
};

/// True when [from] -> [to] is an allowed transition.
bool isAllowedActivationTransition(
        ActivationJournalState from, ActivationJournalState to) =>
    kActivationJournalTransitions[from]?.contains(to) ?? false;

/// True for states with no outgoing transition.
bool isTerminalActivationState(ActivationJournalState state) =>
    (kActivationJournalTransitions[state] ?? const <ActivationJournalState>{})
        .isEmpty;

/// Strict state-name parse. Null for a non-string or an unknown name (names
/// are case-sensitive; no trimming, no aliases).
ActivationJournalState? parseActivationJournalState(Object? name) {
  if (name is! String) return null;
  for (final s in ActivationJournalState.values) {
    if (s.name == name) return s;
  }
  return null;
}

/// Strict UTC timestamp parse: `YYYY-MM-DDTHH:MM:SS[.f{1,6}]Z` that is also a
/// real calendar instant (2026-02-31 and 25:00 are refused instead of being
/// normalised). Null otherwise.
DateTime? parseActivationJournalTimestamp(Object? value) {
  if (value is! String) return null;
  final m = _kJournalTimestamp.firstMatch(value);
  if (m == null) return null;
  final parsed = DateTime.tryParse(value);
  if (parsed == null || !parsed.isUtc) return null;
  if (parsed.year != int.parse(m.group(1)!) ||
      parsed.month != int.parse(m.group(2)!) ||
      parsed.day != int.parse(m.group(3)!) ||
      parsed.hour != int.parse(m.group(4)!) ||
      parsed.minute != int.parse(m.group(5)!) ||
      parsed.second != int.parse(m.group(6)!)) {
    return null;
  }
  return parsed;
}

/// Why a journal or an operation on it was refused. Stable; never carries
/// content.
enum ActivationJournalProblem {
  /// Not a JSON object, wrong/missing/extra keys, wrong value types,
  /// oversized or undecodable text.
  malformed,

  /// `journalFormatVersion` is an integer other than the supported one.
  unsupportedVersion,
  invalidTransactionId,
  invalidSessionId,

  /// A digest, or the restore-record format version, is invalid.
  invalidMetadata,
  invalidTimestamp,

  /// `updatedAt` before `createdAt`, or history timestamps going backwards.
  timestampOrder,

  /// A state name that is not one of [ActivationJournalState].
  unknownState,

  /// `previousState` disagrees with the history.
  inconsistentPreviousState,

  /// Empty/overlong history, wrong first entry, broken chain, or the
  /// current state / timestamps disagreeing with the last entry.
  inconsistentHistory,

  /// A step of the history (or a requested step) is not an allowed
  /// transition.
  invalidTransition,

  /// The journal does not describe the given restore transaction record.
  restoreRecordMismatch,
}

/// One history entry. `from` is null only for the creation entry
/// (-> `prepared`).
class ActivationJournalTransition {
  const ActivationJournalTransition({
    required this.from,
    required this.to,
    required this.at,
  });

  final ActivationJournalState? from;
  final ActivationJournalState to;

  /// ISO-8601 UTC.
  final String at;

  Map<String, Object?> toJson() => {
        'from': from?.name,
        'to': to.name,
        'at': at,
      };

  @override
  bool operator ==(Object other) =>
      other is ActivationJournalTransition &&
      other.from == from &&
      other.to == to &&
      other.at == at;

  @override
  int get hashCode => Object.hash(from, to, at);
}

/// Expected identity of the live database file after activation. The digest
/// is always the staged database digest already stored in the journal.
class ActivationLiveFingerprint {
  const ActivationLiveFingerprint({
    required this.sha256,
    required this.sizeBytes,
  });

  final String sha256;
  final int sizeBytes;

  Map<String, Object?> toJson() => {'sha256': sha256, 'sizeBytes': sizeBytes};

  @override
  bool operator ==(Object other) =>
      other is ActivationLiveFingerprint &&
      other.sha256 == sha256 &&
      other.sizeBytes == sizeBytes;

  @override
  int get hashCode => Object.hash(sha256, sizeBytes);
}

/// Result of comparing the live database file with the expected fingerprint.
///
/// - [matched]: regular file, same size, same SHA-256.
/// - [missing]: no file at the live path.
/// - [notRegularFile]: a directory, link or other non-file at the live path.
/// - [unreadable]: the file exists but could not be inspected.
/// - [sizeMismatch]: size differs (SHA-256 not computed).
/// - [sha256Mismatch]: size equal, SHA-256 differs.
/// - [expectedFingerprintMissing]: the journal has no expected fingerprint
///   (it was advanced without a size), so nothing could be compared.
enum ActivationLiveCheckStatus {
  matched,
  missing,
  notRegularFile,
  unreadable,
  sizeMismatch,
  sha256Mismatch,
  expectedFingerprintMissing,
}

ActivationLiveCheckStatus? parseActivationLiveCheckStatus(Object? name) {
  if (name is! String) return null;
  for (final s in ActivationLiveCheckStatus.values) {
    if (s.name == name) return s;
  }
  return null;
}

/// One recorded live-file check. Holds a status, a timestamp and, only where
/// meaningful, the observed size / digest. Never a path or file content.
class ActivationLiveCheck {
  const ActivationLiveCheck({
    required this.status,
    required this.checkedAt,
    this.actualSha256,
    this.actualSizeBytes,
  });

  final ActivationLiveCheckStatus status;

  /// ISO-8601 UTC.
  final String checkedAt;
  final String? actualSha256;
  final int? actualSizeBytes;

  Map<String, Object?> toJson() => {
        'status': status.name,
        'checkedAt': checkedAt,
        if (actualSha256 != null) 'actualSha256': actualSha256,
        if (actualSizeBytes != null) 'actualSizeBytes': actualSizeBytes,
      };

  @override
  bool operator ==(Object other) =>
      other is ActivationLiveCheck &&
      other.status == status &&
      other.checkedAt == checkedAt &&
      other.actualSha256 == actualSha256 &&
      other.actualSizeBytes == actualSizeBytes;

  @override
  int get hashCode =>
      Object.hash(status, checkedAt, actualSha256, actualSizeBytes);
}

/// Outcome of creating, parsing or advancing a journal. Never throws.
/// `journal` is non-null exactly when `problem` is null.
class ActivationJournalResult {
  const ActivationJournalResult.ok(ActivationJournal this.journal)
      : problem = null;
  const ActivationJournalResult.failed(
      ActivationJournalProblem this.problem)
      : journal = null;

  final ActivationJournal? journal;
  final ActivationJournalProblem? problem;
  bool get isOk => problem == null;
}

/// The journal of ONE restore transaction. Immutable: [advance] returns a new
/// value and changes nothing in place. Pure data: it never performs I/O and
/// no method activates or rolls back anything.
class ActivationJournal {
  ActivationJournal({
    required this.transactionId,
    required this.stagingSessionId,
    required this.restoreRecordFormatVersion,
    required this.snapshotSha256,
    required this.stagedDatabaseSha256,
    required this.createdAt,
    required this.updatedAt,
    required this.state,
    required this.previousState,
    required List<ActivationJournalTransition> history,
    this.expectedLiveFingerprint,
    this.liveCheck,
  }) : history = List<ActivationJournalTransition>.unmodifiable(history);

  /// Always [kActivationJournalFormatVersion] for a journal built here.
  int get journalFormatVersion => kActivationJournalFormatVersion;

  /// Same identifier as the restore transaction it belongs to.
  final String transactionId;
  final String stagingSessionId;

  /// `recordFormatVersion` of the referenced `restore-transaction.json`
  /// (1 today). The restore record itself is not modified or embedded.
  final int restoreRecordFormatVersion;
  final String snapshotSha256;
  final String stagedDatabaseSha256;

  /// ISO-8601 UTC.
  final String createdAt;
  final String updatedAt;

  final ActivationJournalState state;

  /// The state before [state]; null only while the journal is `prepared`.
  final ActivationJournalState? previousState;

  /// Creation entry first, current transition last.
  final List<ActivationJournalTransition> history;

  /// Optional. Set when activation starts (see [advance]); null in journals
  /// written before it existed.
  final ActivationLiveFingerprint? expectedLiveFingerprint;

  /// Optional. The latest live-file check recorded by [withLiveCheck].
  final ActivationLiveCheck? liveCheck;

  bool get isTerminal => isTerminalActivationState(state);

  /// New journal in state `prepared` with a one-entry history. Validated.
  static ActivationJournalResult create({
    required String transactionId,
    required String stagingSessionId,
    required String snapshotSha256,
    required String stagedDatabaseSha256,
    required String createdAt,
    int restoreRecordFormatVersion = kTransactionRecordFormatVersion,
  }) {
    final j = ActivationJournal(
      transactionId: transactionId,
      stagingSessionId: stagingSessionId,
      restoreRecordFormatVersion: restoreRecordFormatVersion,
      snapshotSha256: snapshotSha256,
      stagedDatabaseSha256: stagedDatabaseSha256,
      createdAt: createdAt,
      updatedAt: createdAt,
      state: ActivationJournalState.prepared,
      previousState: null,
      history: [
        ActivationJournalTransition(
          from: null,
          to: ActivationJournalState.prepared,
          at: createdAt,
        ),
      ],
    );
    final p = j.problem;
    return p == null
        ? ActivationJournalResult.ok(j)
        : ActivationJournalResult.failed(p);
  }

  /// Journal for an already validated [RestoreTransactionRecord] (A2). The
  /// record is only read. Refused with [restoreRecordMismatch] when the
  /// record is itself invalid.
  static ActivationJournalResult fromRestoreRecord(
    RestoreTransactionRecord record, {
    required String createdAt,
  }) {
    if (record.problem != null) {
      return const ActivationJournalResult.failed(
          ActivationJournalProblem.restoreRecordMismatch);
    }
    return create(
      transactionId: record.transactionId,
      stagingSessionId: record.stagingSessionId,
      snapshotSha256: record.snapshotSha256,
      stagedDatabaseSha256: record.stagedDatabaseSha256,
      createdAt: createdAt,
    );
  }

  /// True when this journal describes [record]: same transaction, session,
  /// digests, and the restore-record format version this model knows.
  bool matchesRestoreRecord(RestoreTransactionRecord record) =>
      record.problem == null &&
      record.transactionId == transactionId &&
      record.stagingSessionId == stagingSessionId &&
      record.snapshotSha256 == snapshotSha256 &&
      record.stagedDatabaseSha256 == stagedDatabaseSha256 &&
      restoreRecordFormatVersion == kTransactionRecordFormatVersion;

  /// Null when the journal is fully valid; otherwise the first problem found.
  /// Checks, in order: identifiers, metadata, timestamps, history (first
  /// entry, chain, allowed transitions, timestamp order), current state and
  /// previous state against the history.
  ActivationJournalProblem? get problem {
    if (!isValidRestoreIdentifier(transactionId)) {
      return ActivationJournalProblem.invalidTransactionId;
    }
    if (!isValidRestoreIdentifier(stagingSessionId)) {
      return ActivationJournalProblem.invalidSessionId;
    }
    if (restoreRecordFormatVersion != kTransactionRecordFormatVersion ||
        !_kJournalSha256.hasMatch(snapshotSha256) ||
        !_kJournalSha256.hasMatch(stagedDatabaseSha256)) {
      return ActivationJournalProblem.invalidMetadata;
    }
    final created = parseActivationJournalTimestamp(createdAt);
    final updated = parseActivationJournalTimestamp(updatedAt);
    if (created == null || updated == null) {
      return ActivationJournalProblem.invalidTimestamp;
    }
    if (updated.isBefore(created)) return ActivationJournalProblem.timestampOrder;

    if (history.isEmpty || history.length > kMaxActivationJournalHistory) {
      return ActivationJournalProblem.inconsistentHistory;
    }
    final first = history.first;
    if (first.from != null ||
        first.to != ActivationJournalState.prepared ||
        first.at != createdAt) {
      return ActivationJournalProblem.inconsistentHistory;
    }
    var lastTime = created;
    for (var i = 0; i < history.length; i++) {
      final entry = history[i];
      final at = parseActivationJournalTimestamp(entry.at);
      if (at == null) return ActivationJournalProblem.invalidTimestamp;
      if (at.isBefore(lastTime)) return ActivationJournalProblem.timestampOrder;
      lastTime = at;
      if (i == 0) continue;
      final prev = history[i - 1];
      if (entry.from != prev.to) {
        return ActivationJournalProblem.inconsistentHistory;
      }
      if (!isAllowedActivationTransition(prev.to, entry.to)) {
        return ActivationJournalProblem.invalidTransition;
      }
    }
    final last = history.last;
    if (last.at != updatedAt || last.to != state) {
      return ActivationJournalProblem.inconsistentHistory;
    }
    if (previousState != last.from) {
      return ActivationJournalProblem.inconsistentPreviousState;
    }
    return _liveProblem(created);
  }

  bool get _wasStarted =>
      history.any((e) => e.to == ActivationJournalState.activationStarted);

  /// Checks of the optional fingerprint / live check (after the core checks).
  ActivationJournalProblem? _liveProblem(DateTime created) {
    final fp = expectedLiveFingerprint;
    final check = liveCheck;
    if (fp != null &&
        (!_wasStarted ||
            !_kJournalSha256.hasMatch(fp.sha256) ||
            fp.sha256 != stagedDatabaseSha256 ||
            fp.sizeBytes < 0)) {
      return ActivationJournalProblem.invalidMetadata;
    }
    if (check != null) {
      if (!_wasStarted) return ActivationJournalProblem.invalidMetadata;
      final at = parseActivationJournalTimestamp(check.checkedAt);
      if (at == null) return ActivationJournalProblem.invalidTimestamp;
      if (at.isBefore(created)) return ActivationJournalProblem.timestampOrder;
      if (!_liveCheckIsConsistent(check, fp)) {
        return ActivationJournalProblem.invalidMetadata;
      }
    }
    return null;
  }

  static bool _liveCheckIsConsistent(
      ActivationLiveCheck c, ActivationLiveFingerprint? fp) {
    final sha = c.actualSha256;
    final size = c.actualSizeBytes;
    if (sha != null && !_kJournalSha256.hasMatch(sha)) return false;
    if (size != null && size < 0) return false;
    switch (c.status) {
      case ActivationLiveCheckStatus.expectedFingerprintMissing:
        return fp == null && sha == null && size == null;
      case ActivationLiveCheckStatus.missing:
      case ActivationLiveCheckStatus.notRegularFile:
      case ActivationLiveCheckStatus.unreadable:
        return fp != null && sha == null && size == null;
      case ActivationLiveCheckStatus.sizeMismatch:
        return fp != null &&
            sha == null &&
            size != null &&
            size != fp.sizeBytes;
      case ActivationLiveCheckStatus.sha256Mismatch:
        return fp != null &&
            size == fp.sizeBytes &&
            sha != null &&
            sha != fp.sha256;
      case ActivationLiveCheckStatus.matched:
        return fp != null && size == fp.sizeBytes && sha == fp.sha256;
    }
  }

  bool get isValid => problem == null;

  /// Pure state change: a NEW journal in state [to] stamped [at], with the
  /// current state as `previousState` and one more history entry. Refused (and
  /// nothing changes) when this journal is invalid, the transition is not
  /// allowed (including every transition out of a terminal state), or [at] is
  /// not a valid UTC timestamp not before `updatedAt`. It records a label; it
  /// does not activate or roll back anything.
  ///
  /// [expectedLiveSizeBytes] may be given ONLY when moving to
  /// `activationStarted`: it records the expected live fingerprint (that size
  /// plus [stagedDatabaseSha256]). Any other use is refused as
  /// `invalidMetadata`. Without it an existing fingerprint is carried over.
  ActivationJournalResult advance(ActivationJournalState to,
      {required String at, int? expectedLiveSizeBytes}) {
    final own = problem;
    if (own != null) return ActivationJournalResult.failed(own);
    if (expectedLiveSizeBytes != null &&
        (to != ActivationJournalState.activationStarted ||
            expectedLiveSizeBytes < 0)) {
      return const ActivationJournalResult.failed(
          ActivationJournalProblem.invalidMetadata);
    }
    if (!isAllowedActivationTransition(state, to)) {
      return const ActivationJournalResult.failed(
          ActivationJournalProblem.invalidTransition);
    }
    final when = parseActivationJournalTimestamp(at);
    if (when == null) {
      return const ActivationJournalResult.failed(
          ActivationJournalProblem.invalidTimestamp);
    }
    if (when.isBefore(parseActivationJournalTimestamp(updatedAt)!)) {
      return const ActivationJournalResult.failed(
          ActivationJournalProblem.timestampOrder);
    }
    final next = ActivationJournal(
      transactionId: transactionId,
      stagingSessionId: stagingSessionId,
      restoreRecordFormatVersion: restoreRecordFormatVersion,
      snapshotSha256: snapshotSha256,
      stagedDatabaseSha256: stagedDatabaseSha256,
      createdAt: createdAt,
      updatedAt: at,
      state: to,
      previousState: state,
      history: [
        ...history,
        ActivationJournalTransition(from: state, to: to, at: at),
      ],
      expectedLiveFingerprint: expectedLiveSizeBytes == null
          ? expectedLiveFingerprint
          : ActivationLiveFingerprint(
              sha256: stagedDatabaseSha256, sizeBytes: expectedLiveSizeBytes),
      liveCheck: liveCheck,
    );
    final p = next.problem;
    return p == null
        ? ActivationJournalResult.ok(next)
        : ActivationJournalResult.failed(p);
  }

  /// Pure: a NEW journal with [check] recorded as the latest live check.
  /// State, history and `updatedAt` are unchanged (a check is not a
  /// transition). Allowed only while `activationStarted`, `activated` or
  /// `verificationFailed`, with `checkedAt` not before `updatedAt`, and a
  /// check consistent with the expected fingerprint. Records a result; it does
  /// not activate, repair or roll back anything.
  ActivationJournalResult withLiveCheck(ActivationLiveCheck check) {
    final own = problem;
    if (own != null) return ActivationJournalResult.failed(own);
    if (state != ActivationJournalState.activationStarted &&
        state != ActivationJournalState.activated &&
        state != ActivationJournalState.verificationFailed) {
      return const ActivationJournalResult.failed(
          ActivationJournalProblem.invalidTransition);
    }
    final when = parseActivationJournalTimestamp(check.checkedAt);
    if (when == null) {
      return const ActivationJournalResult.failed(
          ActivationJournalProblem.invalidTimestamp);
    }
    if (when.isBefore(parseActivationJournalTimestamp(updatedAt)!)) {
      return const ActivationJournalResult.failed(
          ActivationJournalProblem.timestampOrder);
    }
    final next = ActivationJournal(
      transactionId: transactionId,
      stagingSessionId: stagingSessionId,
      restoreRecordFormatVersion: restoreRecordFormatVersion,
      snapshotSha256: snapshotSha256,
      stagedDatabaseSha256: stagedDatabaseSha256,
      createdAt: createdAt,
      updatedAt: updatedAt,
      state: state,
      previousState: previousState,
      history: history,
      expectedLiveFingerprint: expectedLiveFingerprint,
      liveCheck: check,
    );
    final p = next.problem;
    return p == null
        ? ActivationJournalResult.ok(next)
        : ActivationJournalResult.failed(p);
  }

  static const Set<String> _keys = {
    'journalFormatVersion',
    'transactionId',
    'stagingSessionId',
    'restoreRecordFormatVersion',
    'snapshotSha256',
    'stagedDatabaseSha256',
    'createdAt',
    'updatedAt',
    'state',
    'previousState',
    'history',
  };

  static const Set<String> _optionalKeys = {
    'expectedLiveFingerprint',
    'liveCheck',
  };

  static const Set<String> _entryKeys = {'from', 'to', 'at'};
  static const Set<String> _fingerprintKeys = {'sha256', 'sizeBytes'};
  static const Set<String> _checkRequiredKeys = {'status', 'checkedAt'};
  static const Set<String> _checkKeys = {
    'status',
    'checkedAt',
    'actualSha256',
    'actualSizeBytes',
  };

  Map<String, Object?> toJson() => {
        'journalFormatVersion': kActivationJournalFormatVersion,
        'transactionId': transactionId,
        'stagingSessionId': stagingSessionId,
        'restoreRecordFormatVersion': restoreRecordFormatVersion,
        'snapshotSha256': snapshotSha256,
        'stagedDatabaseSha256': stagedDatabaseSha256,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
        'state': state.name,
        'previousState': previousState?.name,
        'history': history.map((e) => e.toJson()).toList(),
        if (expectedLiveFingerprint != null)
          'expectedLiveFingerprint': expectedLiveFingerprint!.toJson(),
        if (liveCheck != null) 'liveCheck': liveCheck!.toJson(),
      };

  /// Compact JSON text of [toJson]. Not written anywhere by this model.
  String toJsonString() => jsonEncode(toJson());

  /// Strict parse of an already decoded JSON value: exactly the known keys,
  /// exact types, known state names, then the full [problem] validation.
  /// A different integer `journalFormatVersion` is reported as
  /// [ActivationJournalProblem.unsupportedVersion] before anything else, so a
  /// newer journal is never misread as malformed or accepted.
  static ActivationJournalResult fromJson(Object? json) {
    const bad = ActivationJournalResult.failed(ActivationJournalProblem.malformed);
    try {
      if (json is! Map<String, dynamic>) return bad;
      final version = json['journalFormatVersion'];
      if (version is! int) return bad;
      if (version != kActivationJournalFormatVersion) {
        return const ActivationJournalResult.failed(
            ActivationJournalProblem.unsupportedVersion);
      }
      if (!_keys.every(json.containsKey) ||
          !json.keys.every((k) => _keys.contains(k) || _optionalKeys.contains(k))) {
        return bad;
      }
      for (final k in const [
        'transactionId',
        'stagingSessionId',
        'snapshotSha256',
        'stagedDatabaseSha256',
        'createdAt',
        'updatedAt',
        'state',
      ]) {
        if (json[k] is! String) return bad;
      }
      final recordVersion = json['restoreRecordFormatVersion'];
      if (recordVersion is! int) return bad;
      final rawHistory = json['history'];
      if (rawHistory is! List<dynamic>) return bad;

      final state = parseActivationJournalState(json['state']);
      if (state == null) {
        return const ActivationJournalResult.failed(
            ActivationJournalProblem.unknownState);
      }
      final rawPrevious = json['previousState'];
      ActivationJournalState? previous;
      if (rawPrevious != null) {
        previous = parseActivationJournalState(rawPrevious);
        if (previous == null) {
          return rawPrevious is String
              ? const ActivationJournalResult.failed(
                  ActivationJournalProblem.unknownState)
              : bad;
        }
      }
      if (rawHistory.length > kMaxActivationJournalHistory) {
        return const ActivationJournalResult.failed(
            ActivationJournalProblem.inconsistentHistory);
      }
      final entries = <ActivationJournalTransition>[];
      for (final raw in rawHistory) {
        if (raw is! Map<String, dynamic>) return bad;
        if (raw.length != _entryKeys.length ||
            !raw.keys.every(_entryKeys.contains)) {
          return bad;
        }
        final rawFrom = raw['from'];
        final rawTo = raw['to'];
        final rawAt = raw['at'];
        if (rawAt is! String || rawTo is! String) return bad;
        if (rawFrom != null && rawFrom is! String) return bad;
        final to = parseActivationJournalState(rawTo);
        ActivationJournalState? from;
        if (rawFrom != null) from = parseActivationJournalState(rawFrom);
        if (to == null || (rawFrom != null && from == null)) {
          return const ActivationJournalResult.failed(
              ActivationJournalProblem.unknownState);
        }
        entries.add(ActivationJournalTransition(from: from, to: to, at: rawAt));
      }
      ActivationLiveFingerprint? fingerprint;
      if (json.containsKey('expectedLiveFingerprint')) {
        final raw = json['expectedLiveFingerprint'];
        if (raw is! Map<String, dynamic> ||
            raw.length != _fingerprintKeys.length ||
            !raw.keys.every(_fingerprintKeys.contains) ||
            raw['sha256'] is! String ||
            raw['sizeBytes'] is! int) {
          return bad;
        }
        fingerprint = ActivationLiveFingerprint(
            sha256: raw['sha256'] as String,
            sizeBytes: raw['sizeBytes'] as int);
      }
      ActivationLiveCheck? check;
      if (json.containsKey('liveCheck')) {
        final raw = json['liveCheck'];
        if (raw is! Map<String, dynamic> ||
            !_checkRequiredKeys.every(raw.containsKey) ||
            !raw.keys.every(_checkKeys.contains)) {
          return bad;
        }
        final status = parseActivationLiveCheckStatus(raw['status']);
        final rawSha = raw['actualSha256'];
        final rawSize = raw['actualSizeBytes'];
        if (status == null ||
            raw['checkedAt'] is! String ||
            (raw.containsKey('actualSha256') && rawSha is! String) ||
            (raw.containsKey('actualSizeBytes') && rawSize is! int)) {
          return bad;
        }
        check = ActivationLiveCheck(
            status: status,
            checkedAt: raw['checkedAt'] as String,
            actualSha256: rawSha as String?,
            actualSizeBytes: rawSize as int?);
      }
      final journal = ActivationJournal(
        transactionId: json['transactionId'] as String,
        stagingSessionId: json['stagingSessionId'] as String,
        restoreRecordFormatVersion: recordVersion,
        snapshotSha256: json['snapshotSha256'] as String,
        stagedDatabaseSha256: json['stagedDatabaseSha256'] as String,
        createdAt: json['createdAt'] as String,
        updatedAt: json['updatedAt'] as String,
        state: state,
        previousState: previous,
        history: entries,
        expectedLiveFingerprint: fingerprint,
        liveCheck: check,
      );
      final p = journal.problem;
      return p == null
          ? ActivationJournalResult.ok(journal)
          : ActivationJournalResult.failed(p);
    } catch (_) {
      return bad;
    }
  }

  /// Parses JSON text (<= [kMaxActivationJournalBytes] bytes) then [fromJson].
  /// Undecodable or oversized text is `malformed`. Reads no file.
  static ActivationJournalResult fromJsonString(String text) {
    const bad = ActivationJournalResult.failed(ActivationJournalProblem.malformed);
    try {
      if (utf8.encode(text).length > kMaxActivationJournalBytes) return bad;
      return fromJson(jsonDecode(text));
    } catch (_) {
      return bad;
    }
  }
}
