import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import 'saf_models.dart';
import 'saf_selection_store.dart';

/// Part 3B2 — Dart side of the native SAF channel `idrici/saf` (Part 3B1).
///
/// Contract (android_app/native/README.md, channelVersion 1): getInfo,
/// pickFolder, getPersistedPermissions, getStatus, releasePermission.
///
/// Rules:
///  * Never throws: every failure is returned as a structured result.
///  * Independent of the four Brain repositories, [BrainStorage] and SQLite.
///    It never opens, moves or copies the database. Failing or absent SAF has
///    no effect on the internal database.
///  * Releasing access deletes nothing inside the user's folder.
///  * Reads/writes no files in the selected folder (backup comes later).
class SafService {
  SafService({
    MethodChannel? channel,
    SafSelectionStore? store,
    bool? isAndroid,
  })  : _channel = channel ?? const MethodChannel(channelName),
        _store = store ?? FileSafSelectionStore(),
        _isAndroid = isAndroid ?? _detectAndroid();

  /// Must equal `SafChannelHandler.CHANNEL` in Kotlin.
  static const String channelName = 'idrici/saf';

  /// Must equal `SafCoordinator.CHANNEL_VERSION` in Kotlin.
  static const int expectedChannelVersion = 1;

  final MethodChannel _channel;
  final SafSelectionStore _store;
  final bool _isAndroid;

  Future<SafStatusResult>? _picking;
  Future<SafPickedFileResult>? _pickingZip;

  static bool _detectAndroid() {
    try {
      return Platform.isAndroid;
    } catch (_) {
      return false; // e.g. web: dart:io Platform is unavailable
    }
  }

  /// False off Android; native code is then never called.
  bool get isSupported => _isAndroid;

  // ------------------------------------------------------------ select

  /// Opens the Android folder picker. The permission is persisted natively
  /// before the result arrives. Cancellation is [SafStorageState.cancelled].
  /// A second call while the picker is open returns the same pending result.
  Future<SafStatusResult> selectFolder() {
    final running = _picking;
    if (running != null) return running;
    final attempt = _doSelect();
    _picking = attempt;
    return attempt.whenComplete(() => _picking = null);
  }

  Future<SafStatusResult> _doSelect() async {
    if (!_isAndroid) return _unsupported();
    try {
      final raw = await _channel.invokeMethod<Object?>('pickFolder');
      final map = _asMap(raw);
      if (map == null) return _malformed('pickFolder returned no map');
      final outcome = map['result'];
      if (outcome == 'cancelled') {
        return const SafStatusResult(
          state: SafStorageState.cancelled,
          message: 'The user cancelled the folder selection.',
        );
      }
      if (outcome != 'selected') {
        return _malformed('pickFolder returned result=$outcome');
      }
      final status = _fromStatusMap(map);
      final uri = status.uri;
      if (uri != null && uri.isNotEmpty && status.hasPersistedPermission) {
        final saved = await _store.write(uri);
        if (!saved) {
          return _copyWith(status,
              warning: 'The selected folder could not be remembered.');
        }
      }
      return status;
    } on PlatformException catch (e) {
      return _fromPlatformException(e);
    } on MissingPluginException {
      return _missingPlugin();
    } catch (e) {
      return _unknown(e);
    }
  }

  // ---------------------------------------------------- manual ZIP

  /// Opens Android's file browser so the user picks one project ZIP by hand.
  /// Native code copies it into the app cache and returns its local path.
  /// No network is used. Cancellation is [SafStorageState.cancelled]; a second
  /// call while the picker is open returns the same pending result. Never throws.
  Future<SafPickedFileResult> pickZipFile() {
    final running = _pickingZip;
    if (running != null) return running;
    final attempt = _doPickZip();
    _pickingZip = attempt;
    return attempt.whenComplete(() => _pickingZip = null);
  }

  Future<SafPickedFileResult> _doPickZip() async {
    SafPickedFileResult failure(SafStatusResult s) => SafPickedFileResult(
        state: s.state, errorCode: s.errorCode, message: s.message);
    if (!_isAndroid) return failure(_unsupported());
    try {
      final raw = await _channel.invokeMethod<Object?>('pickZip');
      final map = _asMap(raw);
      if (map == null) return failure(_malformed('pickZip returned no map'));
      final outcome = map['result'];
      if (outcome == 'cancelled') {
        return const SafPickedFileResult(
          state: SafStorageState.cancelled,
          message: 'The user cancelled the file selection.',
        );
      }
      final path = map['path'];
      if (outcome != 'selected' || path is! String || path.isEmpty) {
        return failure(_malformed('pickZip returned result=$outcome'));
      }
      final name = map['displayName'];
      final size = map['size'];
      return SafPickedFileResult(
        state: SafStorageState.selected,
        path: path,
        displayName: name is String && name.isNotEmpty ? name : 'project.zip',
        size: size is num ? size.toInt() : 0,
        message: 'File selected.',
      );
    } on PlatformException catch (e) {
      return failure(_fromPlatformException(e));
    } on MissingPluginException {
      return failure(_missingPlugin());
    } catch (e) {
      return failure(_unknown(e));
    }
  }

  // ---------------------------------------------------- previous folder

  /// The previously selected folder URI: the stored selection, or — when the
  /// store is empty — the most recent folder permission Android still holds.
  /// Null when there is none. Never throws.
  Future<String?> getSelectedFolderUri() async {
    try {
      final stored = await _store.read();
      if (stored != null && stored.trim().isNotEmpty) return stored;
      if (!_isAndroid) return null;
      final perms = await getPersistedPermissions();
      if (!perms.ok || perms.permissions.isEmpty) return null;
      final sorted = [...perms.permissions]..sort(
          (a, b) => b.persistedTimeMillis.compareTo(a.persistedTimeMillis));
      final uri = sorted.first.uri;
      await _store.write(uri);
      return uri;
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------- permissions

  /// Folder permissions Android still holds for this app.
  Future<SafPermissionsResult> getPersistedPermissions() async {
    if (!_isAndroid) {
      return const SafPermissionsResult(
        state: SafStorageState.unsupportedPlatform,
        errorCode: SafErrorCodes.unsupportedPlatform,
        message: 'SAF is only available on Android.',
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('getPersistedPermissions');
      if (raw is! List) {
        return const SafPermissionsResult(
          state: SafStorageState.channelError,
          errorCode: SafErrorCodes.malformedResponse,
          message: 'getPersistedPermissions returned no list.',
        );
      }
      final list = <SafPersistedPermission>[];
      for (final item in raw) {
        final m = _asMap(item);
        final uri = m?['uri'];
        if (m == null || uri is! String || uri.isEmpty) {
          return const SafPermissionsResult(
            state: SafStorageState.channelError,
            errorCode: SafErrorCodes.malformedResponse,
            message: 'getPersistedPermissions returned a malformed entry.',
          );
        }
        final time = m['persistedTimeMillis'];
        list.add(SafPersistedPermission(
          uri: uri,
          canRead: m['canRead'] == true,
          canWrite: m['canWrite'] == true,
          persistedTimeMillis: time is num ? time.toInt() : 0,
        ));
      }
      return SafPermissionsResult(
        state: SafStorageState.selected,
        permissions: List.unmodifiable(list),
        message: '${list.length} persisted folder permission(s).',
      );
    } on PlatformException catch (e) {
      final s = _fromPlatformException(e);
      return SafPermissionsResult(
          state: s.state, errorCode: s.errorCode, message: s.message);
    } on MissingPluginException {
      final s = _missingPlugin();
      return SafPermissionsResult(
          state: s.state, errorCode: s.errorCode, message: s.message);
    } catch (e) {
      final s = _unknown(e);
      return SafPermissionsResult(
          state: s.state, errorCode: s.errorCode, message: s.message);
    }
  }

  /// True when Android still holds a readable persisted permission for the
  /// selected folder. False when nothing is selected or the check failed.
  Future<bool> hasPersistedPermission() async {
    final uri = await getSelectedFolderUri();
    if (uri == null) return false;
    final perms = await getPersistedPermissions();
    if (!perms.ok) return false;
    return perms.permissions.any((p) => p.uri == uri && p.canRead);
  }

  // ---------------------------------------------------- status

  /// Status of the selected folder (permission + live accessibility).
  /// No selection → [SafStorageState.noFolderSelected].
  Future<SafStatusResult> getStatus() async {
    if (!_isAndroid) return _unsupported();
    try {
      final uri = await getSelectedFolderUri();
      final raw = await _channel.invokeMethod<Object?>(
        'getStatus',
        <String, Object?>{'uri': uri},
      );
      final map = _asMap(raw);
      if (map == null) return _malformed('getStatus returned no map');
      return _fromStatusMap(map);
    } on PlatformException catch (e) {
      return _fromPlatformException(e);
    } on MissingPluginException {
      return _missingPlugin();
    } catch (e) {
      return _unknown(e);
    }
  }

  /// Re-checks that the selected folder is still accessible. Same as
  /// [getStatus]; named for call sites that mean "verify now".
  Future<SafStatusResult> checkAccess() => getStatus();

  // ---------------------------------------------------- release

  /// Releases the persisted permission of the selected folder, on explicit
  /// request only. Deletes nothing in the folder. On success the stored
  /// selection is cleared. On failure the selection is kept.
  Future<SafReleaseResult> releaseAccess() async {
    if (!_isAndroid) {
      return const SafReleaseResult(
        released: false,
        state: SafStorageState.unsupportedPlatform,
        errorCode: SafErrorCodes.unsupportedPlatform,
        message: 'SAF is only available on Android.',
      );
    }
    String? uri;
    try {
      uri = await getSelectedFolderUri();
      if (uri == null) {
        return const SafReleaseResult(
          released: false,
          state: SafStorageState.noFolderSelected,
          message: 'No folder is selected.',
        );
      }
      final raw = await _channel.invokeMethod<Object?>(
        'releasePermission',
        <String, Object?>{'uri': uri},
      );
      final map = _asMap(raw);
      if (map == null || map['released'] is! bool) {
        return SafReleaseResult(
          released: false,
          state: SafStorageState.channelError,
          uri: uri,
          errorCode: SafErrorCodes.malformedResponse,
          message: 'releasePermission returned a malformed reply.',
        );
      }
      final cleared = await _store.clear();
      return SafReleaseResult(
        released: map['released'] == true,
        state: SafStorageState.noFolderSelected,
        uri: uri,
        message: cleared
            ? 'Folder access released.'
            : 'Folder access released, but the stored selection could not be cleared.',
      );
    } on PlatformException catch (e) {
      if (e.code == SafErrorCodes.invalidUri) {
        // The stored value can never be released natively: drop it so the
        // user is not stuck with an unusable selection.
        await _store.clear();
        return SafReleaseResult(
          released: false,
          state: SafStorageState.noFolderSelected,
          uri: uri,
          errorCode: e.code,
          message: 'The stored value was not a folder URI; selection cleared.',
        );
      }
      final s = _fromPlatformException(e);
      return SafReleaseResult(
          released: false,
          state: s.state,
          uri: uri,
          errorCode: s.errorCode,
          message: s.message);
    } on MissingPluginException {
      final s = _missingPlugin();
      return SafReleaseResult(
          released: false,
          state: s.state,
          uri: uri,
          errorCode: s.errorCode,
          message: s.message);
    } catch (e) {
      final s = _unknown(e);
      return SafReleaseResult(
          released: false,
          state: s.state,
          uri: uri,
          errorCode: s.errorCode,
          message: s.message);
    }
  }

  // ---------------------------------------------------- channel info

  /// Native `getInfo`, or null when unsupported / failed / malformed.
  Future<SafChannelInfo?> getChannelInfo() async {
    if (!_isAndroid) return null;
    try {
      final map = _asMap(await _channel.invokeMethod<Object?>('getInfo'));
      final version = map?['channelVersion'];
      final api = map?['apiLevel'];
      if (version is! num || api is! num) return null;
      return SafChannelInfo(
          channelVersion: version.toInt(), apiLevel: api.toInt());
    } catch (_) {
      return null;
    }
  }

  /// True when native reports the channel version this Dart code was written for.
  Future<bool> isChannelCompatible() async {
    final info = await getChannelInfo();
    return info != null && info.channelVersion == expectedChannelVersion;
  }

  // ---------------------------------------------------- mapping

  static Map<Object?, Object?>? _asMap(Object? raw) =>
      raw is Map ? Map<Object?, Object?>.from(raw) : null;

  SafStatusResult _fromStatusMap(Map<Object?, Object?> m) {
    final status = m['status'];
    if (status is! String || !SafNativeStatus.all.contains(status)) {
      return _malformed('unknown native status: $status');
    }
    final uriValue = m['uri'];
    final uri = uriValue is String && uriValue.isNotEmpty ? uriValue : null;
    final message = m['message'] is String ? m['message'] as String : '';
    final canRead = m['canRead'] == true;
    final canWrite = m['canWrite'] == true;
    final accessible = m['accessible'] == true;
    final hasPerm = m['hasPersistedPermission'] == true;

    final SafStorageState state;
    switch (status) {
      case SafNativeStatus.ok:
        state = SafStorageState.selected;
        break;
      case SafNativeStatus.readOnly:
        state = SafStorageState.readWriteFailure;
        break;
      case SafNativeStatus.noFolder:
        state = SafStorageState.noFolderSelected;
        break;
      case SafNativeStatus.invalidUri:
        state = SafStorageState.folderInaccessible;
        break;
      case SafNativeStatus.notPersisted:
      case SafNativeStatus.revoked:
        state = SafStorageState.permissionRevoked;
        break;
      default: // unavailable
        state = SafStorageState.storageUnavailable;
    }
    return SafStatusResult(
      state: state,
      uri: state == SafStorageState.noFolderSelected ? null : uri,
      // For "no folder" the native flag means "some grant exists", not
      // "the selected folder has a permission".
      hasPersistedPermission:
          state == SafStorageState.noFolderSelected ? false : hasPerm,
      accessible: accessible,
      canRead: canRead,
      canWrite: canWrite,
      nativeStatus: status,
      message: message,
    );
  }

  // ------------------------------------------------------------ write

  /// C8: copies the local file [sourcePath] into the selected folder tree
  /// [folderUri] as [fileName] through the native `writeFile` method.
  /// Never throws; failures are returned in [SafWriteResult].
  ///
  /// C58: [mimeType] اختياري (الافتراضي `application/zip` = السلوك السابق)؛
  /// يلزم لملفات غير ZIP كي لا يُلحق المزوّد امتداداً خاطئاً باسم الملف.
  Future<SafWriteResult> writeFile(
      String folderUri, String fileName, String sourcePath,
      {String mimeType = 'application/zip'}) async {
    if (!_isAndroid) {
      return const SafWriteResult(
          ok: false, message: 'SAF is only available on Android.');
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'writeFile',
        <String, Object?>{
          'uri': folderUri,
          'fileName': fileName,
          'sourcePath': sourcePath,
          'mimeType': mimeType,
        },
      );
      final map = _asMap(raw);
      if (map == null || map['written'] != true) {
        return SafWriteResult(
            ok: false,
            message: map?['message']?.toString() ??
                'writeFile returned a malformed reply.');
      }
      return SafWriteResult(
          ok: true,
          uri: map['documentUri']?.toString(),
          message: 'File written.');
    } on PlatformException catch (e) {
      return SafWriteResult(
          ok: false, message: '${e.code}: ${e.message ?? ''}');
    } on MissingPluginException {
      return const SafWriteResult(
          ok: false,
          message: 'The native SAF channel is not installed in this build.');
    } catch (e) {
      return SafWriteResult(ok: false, message: 'Unexpected SAF error: $e');
    }
  }

  SafStatusResult _fromPlatformException(PlatformException e) {
    final text = '${e.code}: ${e.message ?? ''}';
    switch (e.code) {
      case SafErrorCodes.permissionDenied:
        return SafStatusResult(
          state: SafStorageState.permissionDenied,
          errorCode: e.code,
          message: text,
        );
      case SafErrorCodes.storageUnavailable:
        return SafStatusResult(
          state: SafStorageState.storageUnavailable,
          errorCode: e.code,
          message: text,
        );
      case SafErrorCodes.invalidUri:
        return SafStatusResult(
          state: SafStorageState.folderInaccessible,
          errorCode: e.code,
          message: text,
        );
      default:
        // INVALID_ARGUMENT, NO_ACTIVITY, PICKER_BUSY, PICKER_UNAVAILABLE,
        // ACTIVITY_DESTROYED, UNEXPECTED and any future code.
        return SafStatusResult(
          state: SafStorageState.channelError,
          errorCode: e.code,
          message: text,
        );
    }
  }

  SafStatusResult _unsupported() => const SafStatusResult(
        state: SafStorageState.unsupportedPlatform,
        errorCode: SafErrorCodes.unsupportedPlatform,
        message: 'SAF is only available on Android.',
      );

  SafStatusResult _missingPlugin() => const SafStatusResult(
        state: SafStorageState.channelError,
        errorCode: SafErrorCodes.missingPlugin,
        message: 'The native SAF channel is not installed in this build.',
      );

  SafStatusResult _malformed(String detail) => SafStatusResult(
        state: SafStorageState.channelError,
        errorCode: SafErrorCodes.malformedResponse,
        message: 'Malformed native reply: $detail',
      );

  SafStatusResult _unknown(Object e) => SafStatusResult(
        state: SafStorageState.channelError,
        errorCode: SafErrorCodes.unknown,
        message: 'Unexpected SAF error: $e',
      );

  SafStatusResult _copyWith(SafStatusResult s, {String? warning}) =>
      SafStatusResult(
        state: s.state,
        uri: s.uri,
        hasPersistedPermission: s.hasPersistedPermission,
        accessible: s.accessible,
        canRead: s.canRead,
        canWrite: s.canWrite,
        nativeStatus: s.nativeStatus,
        errorCode: s.errorCode,
        message: s.message,
        warning: warning ?? s.warning,
      );
}

/// Result of [SafService.writeFile].
class SafWriteResult {
  const SafWriteResult({required this.ok, required this.message, this.uri});
  final bool ok;
  final String message;
  final String? uri;
}
