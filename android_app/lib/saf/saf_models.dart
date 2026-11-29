/// Part 3B2 — Dart-side data types for the native SAF channel `idrici/saf`.
///
/// Contract source of truth: android_app/native/README.md (Part 3B1).
/// SAF is only an optional external-folder mechanism for FUTURE backup files.
/// Nothing here touches SQLite or the Brain database.
library;

/// Structured outcome of every SAF operation. Never thrown: always returned.
enum SafStorageState {
  /// No external folder has been chosen yet.
  noFolderSelected,

  /// A folder is selected, permission persisted, readable and writable.
  selected,

  /// The user closed the picker without choosing a folder.
  cancelled,

  /// Android refused to grant/persist the permission.
  permissionDenied,

  /// A folder was chosen before, but the permission is gone.
  permissionRevoked,

  /// The stored value is not a usable folder (invalid URI).
  folderInaccessible,

  /// Folder/volume/provider unreachable (e.g. SD card removed).
  storageUnavailable,

  /// Folder is reachable but read-only (write access failed).
  readWriteFailure,

  /// Not running on Android: the native channel is not called.
  unsupportedPlatform,

  /// Platform-channel failure (missing plugin, malformed reply, native error).
  channelError,
}

/// Strings of the native `status` key (README: "status values").
class SafNativeStatus {
  static const String ok = 'ok';
  static const String readOnly = 'read_only';
  static const String noFolder = 'no_folder';
  static const String invalidUri = 'invalid_uri';
  static const String notPersisted = 'not_persisted';
  static const String revoked = 'revoked';
  static const String unavailable = 'unavailable';

  static const List<String> all = [
    ok,
    readOnly,
    noFolder,
    invalidUri,
    notPersisted,
    revoked,
    unavailable,
  ];
}

/// `PlatformException.code` values of the native layer (README: "Error codes").
class SafErrorCodes {
  static const String invalidArgument = 'INVALID_ARGUMENT';
  static const String invalidUri = 'INVALID_URI';
  static const String noActivity = 'NO_ACTIVITY';
  static const String pickerBusy = 'PICKER_BUSY';
  static const String pickerUnavailable = 'PICKER_UNAVAILABLE';
  static const String permissionDenied = 'PERMISSION_DENIED';
  static const String storageUnavailable = 'STORAGE_UNAVAILABLE';
  static const String activityDestroyed = 'ACTIVITY_DESTROYED';
  static const String unexpected = 'UNEXPECTED';

  /// Dart-side codes (never sent by native code).
  static const String missingPlugin = 'MISSING_PLUGIN';
  static const String malformedResponse = 'MALFORMED_RESPONSE';
  static const String unsupportedPlatform = 'UNSUPPORTED_PLATFORM';
  static const String unknown = 'UNKNOWN';
}

/// Result of a select / status / check operation.
class SafStatusResult {
  const SafStatusResult({
    required this.state,
    this.uri,
    this.hasPersistedPermission = false,
    this.accessible = false,
    this.canRead = false,
    this.canWrite = false,
    this.nativeStatus,
    this.errorCode,
    this.message = '',
    this.warning,
  });

  final SafStorageState state;

  /// The folder URI, exactly as returned by native code.
  final String? uri;
  final bool hasPersistedPermission;
  final bool accessible;
  final bool canRead;
  final bool canWrite;

  /// Raw native `status` string, when one was received.
  final String? nativeStatus;

  /// Native `PlatformException.code` or a Dart-side code, when an error occurred.
  final String? errorCode;

  /// English text for logs. UI shows its own localized wording.
  final String message;

  /// Non-fatal problem (e.g. the selection could not be remembered).
  final String? warning;

  /// Folder selected and fully usable (read + write).
  bool get isUsable => state == SafStorageState.selected && accessible && canWrite;

  @override
  String toString() => 'SafStatusResult(${state.name}, uri: $uri, '
      'native: $nativeStatus, code: $errorCode, message: $message)';
}

/// Result of [SafService.releaseAccess].
class SafReleaseResult {
  const SafReleaseResult({
    required this.released,
    required this.state,
    this.uri,
    this.errorCode,
    this.message = '',
  });

  /// Native confirmed a persisted permission was released now.
  final bool released;

  /// [SafStorageState.noFolderSelected] after a successful release (or when
  /// nothing was selected); an error state when the release failed.
  final SafStorageState state;
  final String? uri;
  final String? errorCode;
  final String message;

  /// The app no longer holds a selection after this call.
  bool get selectionCleared => state == SafStorageState.noFolderSelected;

  @override
  String toString() =>
      'SafReleaseResult(released: $released, ${state.name}, uri: $uri)';
}

/// One entry of `getPersistedPermissions`.
class SafPersistedPermission {
  const SafPersistedPermission({
    required this.uri,
    required this.canRead,
    required this.canWrite,
    required this.persistedTimeMillis,
  });

  final String uri;
  final bool canRead;
  final bool canWrite;
  final int persistedTimeMillis;
}

/// Result of [SafService.getPersistedPermissions].
class SafPermissionsResult {
  const SafPermissionsResult({
    required this.state,
    this.permissions = const [],
    this.errorCode,
    this.message = '',
  });

  /// [SafStorageState.selected] when the list was read (it may be empty),
  /// otherwise an error state ([unsupportedPlatform] / [channelError]).
  final SafStorageState state;
  final List<SafPersistedPermission> permissions;
  final String? errorCode;
  final String message;

  bool get ok => state == SafStorageState.selected;
}

/// Native `getInfo` reply.
class SafChannelInfo {
  const SafChannelInfo({required this.channelVersion, required this.apiLevel});
  final int channelVersion;
  final int apiLevel;
}

/// Result of [SafService.pickZipFile]: the user's manually chosen project ZIP,
/// already copied by native code into the app cache at [path].
class SafPickedFileResult {
  const SafPickedFileResult({
    required this.state,
    this.path,
    this.displayName,
    this.size = 0,
    this.errorCode,
    this.message = '',
  });

  /// [SafStorageState.selected] when a file was chosen and copied,
  /// [SafStorageState.cancelled] when the picker was closed, anything else is a failure.
  final SafStorageState state;
  final String? path;
  final String? displayName;
  final int size;
  final String? errorCode;
  final String message;

  bool get ok => state == SafStorageState.selected && path != null;
}
