import 'backup_activation_journal.dart' show ActivationJournalState;
import 'backup_activation_journal_store.dart' show ActivationJournalStore;
import 'backup_swap_engine.dart'
    show
        PreparedSwapPlan,
        SwapPromoteEngine,
        SwapPromoteResult,
        SwapRetireResult,
        SwapRollbackEngine,
        SwapRollbackResult;

// Recovery error-handling wrapper.
//
// SCOPE: run ONE activation or recovery operation and turn any exception it
// throws into an explicit [RecoveryError] result. It performs no file
// operation, writes no journal state, and adds no rollback logic of its own:
// the wrapped operation (for example `SwapRollbackEngine.rollback`) does all
// the work. The guard only observes.
//
// REUSED, NOT DUPLICATED
//   * `ActivationJournalStore.read` — read-only, used to record the journal
//     state at the moment of failure (the "operation state").
//   * `SwapPromoteEngine` / `SwapRollbackEngine` — wrapped as they are.
//
// BEHAVIOUR
//   * The operation's own result (success OR its stable failure code) is
//     passed through unchanged in [RecoveryGuardResult.value].
//   * A thrown exception or error (also a synchronous throw and an
//     `Error`) becomes [RecoveryGuardResult.error]. The original object is
//     kept in [RecoveryError.cause] and its stack trace in
//     [RecoveryError.stackTrace]; nothing is rethrown.
//   * The journal state is read best-effort AFTER the failure; if that read
//     fails or throws, [RecoveryError.journalState] is null and
//     [RecoveryError.journalStateUnavailable] is true. This never throws.
//
// PRIVACY: operation kind, transaction id, exception type name, journal
// label only. The cause object is kept for the caller but never rendered
// into [RecoveryError.toString].

/// Which kind of operation the guard was running.
enum RecoveryOperationKind { activation, rollback }

/// Explicit description of an operation that threw.
class RecoveryError {
  const RecoveryError({
    required this.operation,
    required this.transactionId,
    required this.cause,
    required this.stackTrace,
    required this.journalState,
    required this.journalStateUnavailable,
  });

  final RecoveryOperationKind operation;
  final String transactionId;

  /// The original thrown object, unchanged.
  final Object cause;
  final StackTrace stackTrace;

  /// Journal label observed after the failure, or null when unknown.
  final ActivationJournalState? journalState;

  /// True when the journal state could not be read after the failure.
  final bool journalStateUnavailable;

  /// Runtime type name of [cause] (content-free).
  String get causeType => cause.runtimeType.toString();

  @override
  String toString() => 'RecoveryError(${operation.name}, '
      'transaction: $transactionId, cause: $causeType, '
      'journal: ${journalState?.name ?? 'unknown'})';
}

/// Result of a guarded operation. Exactly one of [value] / [error] is set.
class RecoveryGuardResult<T> {
  const RecoveryGuardResult.completed(T this.value) : error = null;
  const RecoveryGuardResult.failed(RecoveryError this.error) : value = null;

  /// The wrapped operation's own result (it may itself describe a failure
  /// through its stable code).
  final T? value;

  /// Set when the operation threw.
  final RecoveryError? error;

  bool get completed => error == null;
  bool get hasError => error != null;
}

/// Runs activation and recovery operations without letting an exception
/// escape.
class RecoveryGuard {
  const RecoveryGuard({required this.journals});

  /// B1-B journal store: only `read` is used.
  final ActivationJournalStore journals;

  /// Runs [operation]; never throws.
  Future<RecoveryGuardResult<T>> run<T>(
    RecoveryOperationKind kind,
    String transactionId,
    Future<T> Function() operation,
  ) async {
    try {
      final value = await Future<T>.sync(operation);
      return RecoveryGuardResult<T>.completed(value);
    } catch (cause, stack) {
      return RecoveryGuardResult<T>.failed(
        await _describe(kind, transactionId, cause, stack),
      );
    }
  }

  /// Guarded `SwapPromoteEngine.promotePendingToLive` (activation).
  Future<RecoveryGuardResult<SwapPromoteResult>> promote(
    SwapPromoteEngine engine,
    PreparedSwapPlan plan,
    SwapRetireResult retired,
  ) =>
      run(
        RecoveryOperationKind.activation,
        plan.transactionId,
        () => engine.promotePendingToLive(plan, retired),
      );

  /// Guarded `SwapRollbackEngine.rollback` (recovery).
  Future<RecoveryGuardResult<SwapRollbackResult>> rollback(
    SwapRollbackEngine engine,
    PreparedSwapPlan plan, {
    required int expectedLiveBytes,
    required String expectedLiveSha256,
  }) =>
      run(
        RecoveryOperationKind.rollback,
        plan.transactionId,
        () => engine.rollback(
          plan,
          expectedLiveBytes: expectedLiveBytes,
          expectedLiveSha256: expectedLiveSha256,
        ),
      );

  Future<RecoveryError> _describe(
    RecoveryOperationKind kind,
    String transactionId,
    Object cause,
    StackTrace stack,
  ) async {
    ActivationJournalState? state;
    try {
      state = (await journals.read(transactionId)).state;
    } catch (_) {
      state = null;
    }
    return RecoveryError(
      operation: kind,
      transactionId: transactionId,
      cause: cause,
      stackTrace: stack,
      journalState: state,
      journalStateUnavailable: state == null,
    );
  }
}
