import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/saf/saf_models.dart';
import 'package:idrici_ai/saf/saf_selection_store.dart';
import 'package:idrici_ai/saf/saf_service.dart';

// Part 3B2 — Dart SAF service tests. The native side is replaced by a mock
// handler on the REAL channel name; replies copy the shapes documented in
// android_app/native/README.md and produced by SafCoordinator.kt.
// STATUS: written but NOT executed in the authoring environment (no Flutter
// SDK). Run: cd android_app && flutter test test/saf

const String _treeA =
    'content://com.android.externalstorage.documents/tree/ABCD-1234%3AIdrici';
const String _treeB =
    'content://com.android.externalstorage.documents/tree/WXYZ-9876%3ABackup';

Map<String, Object?> _status({
  String? uri = _treeA,
  bool folderSelected = true,
  bool hasPersisted = true,
  bool accessible = true,
  bool canRead = true,
  bool canWrite = true,
  String status = 'ok',
  String message = 'native message',
}) =>
    {
      'uri': uri,
      'folderSelected': folderSelected,
      'hasPersistedPermission': hasPersisted,
      'accessible': accessible,
      'canRead': canRead,
      'canWrite': canWrite,
      'status': status,
      'message': message,
      'persistedCount': hasPersisted ? 1 : 0,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(SafService.channelName);
  late InMemorySafSelectionStore store;
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall) native;

  SafService service({bool isAndroid = true, SafSelectionStore? s}) =>
      SafService(channel: channel, store: s ?? store, isAndroid: isAndroid);

  setUp(() {
    store = InMemorySafSelectionStore();
    calls = [];
    native = (call) async => throw MissingPluginException();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) {
      calls.add(call);
      return native(call);
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  group('contract', () {
    test('channel name and version match Part 3B1', () {
      expect(SafService.channelName, 'idrici/saf');
      expect(SafService.expectedChannelVersion, 1);
    });

    test('getInfo is read and checked', () async {
      native = (_) async => {'channelVersion': 1, 'apiLevel': 27};
      final s = service();
      expect(await s.isChannelCompatible(), isTrue);
      expect((await s.getChannelInfo())!.apiLevel, 27);
      expect(calls.single.method, 'getInfo');
    });

    test('a different channel version is reported incompatible', () async {
      native = (_) async => {'channelVersion': 2, 'apiLevel': 27};
      expect(await service().isChannelCompatible(), isFalse);
    });
  });

  group('1. successful folder selection', () {
    test('returns selected, remembers the URI, persists nothing else',
        () async {
      native = (c) async => {'result': 'selected', ..._status()};
      final r = await service().selectFolder();
      expect(calls.single.method, 'pickFolder');
      expect(r.state, SafStorageState.selected);
      expect(r.uri, _treeA);
      expect(r.hasPersistedPermission, isTrue);
      expect(r.canRead && r.canWrite && r.accessible, isTrue);
      expect(r.isUsable, isTrue);
      expect(await store.read(), _treeA);
    });

    test('URI is stored exactly as returned', () async {
      native = (c) async => {'result': 'selected', ..._status(uri: _treeB)};
      await service().selectFolder();
      expect(await store.read(), _treeB);
    });

    test('previously selected folder is retrievable', () async {
      native = (c) async => {'result': 'selected', ..._status()};
      final s = service();
      await s.selectFolder();
      expect(await s.getSelectedFolderUri(), _treeA);
    });

    test('a store that cannot save adds a warning but still succeeds',
        () async {
      native = (c) async => {'result': 'selected', ..._status()};
      final r = await service(s: _FailingStore()).selectFolder();
      expect(r.state, SafStorageState.selected);
      expect(r.warning, isNotNull);
    });
  });

  group('2. user cancellation', () {
    test('cancelled is a result, not an error, and keeps the old selection',
        () async {
      await store.write(_treeA);
      native = (c) async => {'result': 'cancelled'};
      final r = await service().selectFolder();
      expect(r.state, SafStorageState.cancelled);
      expect(r.errorCode, isNull);
      expect(await store.read(), _treeA);
    });
  });

  group('3. permission denial', () {
    test('PERMISSION_DENIED maps to permissionDenied, nothing stored',
        () async {
      native = (c) async => throw PlatformException(
          code: 'PERMISSION_DENIED', message: 'Android refused');
      final r = await service().selectFolder();
      expect(r.state, SafStorageState.permissionDenied);
      expect(r.errorCode, 'PERMISSION_DENIED');
      expect(await store.read(), isNull);
    });
  });

  group('4. persisted permission availability', () {
    test('getPersistedPermissions parses the native list', () async {
      native = (c) async => [
            {
              'uri': _treeA,
              'canRead': true,
              'canWrite': true,
              'persistedTimeMillis': 1000
            },
            {
              'uri': _treeB,
              'canRead': true,
              'canWrite': false,
              'persistedTimeMillis': 2000
            },
          ];
      final r = await service().getPersistedPermissions();
      expect(r.ok, isTrue);
      expect(r.permissions.map((p) => p.uri), [_treeA, _treeB]);
      expect(r.permissions[1].canWrite, isFalse);
      expect(r.permissions[1].persistedTimeMillis, 2000);
    });

    test('hasPersistedPermission is true when Android lists the folder',
        () async {
      await store.write(_treeA);
      native = (c) async => [
            {
              'uri': _treeA,
              'canRead': true,
              'canWrite': true,
              'persistedTimeMillis': 1
            }
          ];
      expect(await service().hasPersistedPermission(), isTrue);
    });

    test('hasPersistedPermission is false when nothing is selected', () async {
      native = (c) async => <Object?>[];
      expect(await service().hasPersistedPermission(), isFalse);
    });

    test('empty store falls back to the most recent native permission',
        () async {
      native = (c) async => [
            {
              'uri': _treeA,
              'canRead': true,
              'canWrite': true,
              'persistedTimeMillis': 1000
            },
            {
              'uri': _treeB,
              'canRead': true,
              'canWrite': true,
              'persistedTimeMillis': 5000
            },
          ];
      expect(await service().getSelectedFolderUri(), _treeB);
      expect(await store.read(), _treeB);
    });

    test('malformed permission list becomes channelError', () async {
      native = (c) async => 'nope';
      final r = await service().getPersistedPermissions();
      expect(r.state, SafStorageState.channelError);
      expect(r.errorCode, 'MALFORMED_RESPONSE');
    });
  });

  group('5. revoked permission', () {
    test('native "revoked" maps to permissionRevoked', () async {
      await store.write(_treeA);
      native = (c) async => _status(
          accessible: false,
          canRead: false,
          canWrite: false,
          status: 'revoked');
      final r = await service().getStatus();
      expect(r.state, SafStorageState.permissionRevoked);
      expect(r.uri, _treeA);
      expect(r.accessible, isFalse);
    });

    test('native "not_persisted" for a stored folder is also revoked',
        () async {
      await store.write(_treeA);
      native = (c) async => _status(
          hasPersisted: false,
          accessible: false,
          canRead: false,
          canWrite: false,
          status: 'not_persisted');
      final r = await service().getStatus();
      expect(r.state, SafStorageState.permissionRevoked);
      expect(r.hasPersistedPermission, isFalse);
    });

    test('status query sends the stored URI unchanged', () async {
      await store.write(_treeA);
      native = (c) async => _status();
      await service().getStatus();
      expect(calls.single.method, 'getStatus');
      expect((calls.single.arguments as Map)['uri'], _treeA);
    });
  });

  group('6. missing or inaccessible folder', () {
    test('no folder selected', () async {
      native = (c) async => _status(
          uri: null,
          folderSelected: false,
          hasPersisted: false,
          accessible: false,
          canRead: false,
          canWrite: false,
          status: 'no_folder');
      final r = await service().getStatus();
      expect(r.state, SafStorageState.noFolderSelected);
      expect(r.uri, isNull);
      expect(r.hasPersistedPermission, isFalse);
    });

    test('SD card removed: native "unavailable" -> storageUnavailable',
        () async {
      await store.write(_treeA);
      native = (c) async => _status(
          accessible: false,
          canRead: false,
          canWrite: false,
          status: 'unavailable');
      final r = await service().checkAccess();
      expect(r.state, SafStorageState.storageUnavailable);
      expect(r.accessible, isFalse);
    });

    test('invalid URI -> folderInaccessible', () async {
      await store.write('content://bad');
      native = (c) async => _status(
          uri: 'content://bad',
          hasPersisted: false,
          accessible: false,
          canRead: false,
          canWrite: false,
          status: 'invalid_uri');
      final r = await service().getStatus();
      expect(r.state, SafStorageState.folderInaccessible);
    });

    test('read-only folder -> readWriteFailure', () async {
      await store.write(_treeA);
      native = (c) async => _status(canWrite: false, status: 'read_only');
      final r = await service().getStatus();
      expect(r.state, SafStorageState.readWriteFailure);
      expect(r.canRead, isTrue);
      expect(r.canWrite, isFalse);
      expect(r.isUsable, isFalse);
    });

    test('STORAGE_UNAVAILABLE error code -> storageUnavailable', () async {
      await store.write(_treeA);
      native = (c) async => throw PlatformException(
          code: 'STORAGE_UNAVAILABLE', message: 'gone');
      final r = await service().getStatus();
      expect(r.state, SafStorageState.storageUnavailable);
    });
  });

  group('7. native platform-channel errors', () {
    for (final code in const [
      'INVALID_ARGUMENT',
      'NO_ACTIVITY',
      'PICKER_BUSY',
      'PICKER_UNAVAILABLE',
      'ACTIVITY_DESTROYED',
      'UNEXPECTED',
    ]) {
      test('$code -> channelError carrying the code', () async {
        native = (c) async => throw PlatformException(code: code, message: 'x');
        final r = await service().selectFolder();
        expect(r.state, SafStorageState.channelError);
        expect(r.errorCode, code);
      });
    }

    test('missing native plugin -> channelError MISSING_PLUGIN', () async {
      native = (c) async => throw MissingPluginException();
      final r = await service().getStatus();
      expect(r.state, SafStorageState.channelError);
      expect(r.errorCode, 'MISSING_PLUGIN');
    });

    test('unknown native status string -> channelError', () async {
      await store.write(_treeA);
      native = (c) async => _status(status: 'something_new');
      final r = await service().getStatus();
      expect(r.state, SafStorageState.channelError);
      expect(r.errorCode, 'MALFORMED_RESPONSE');
    });

    test('non-map reply -> channelError, never an exception', () async {
      native = (c) async => 42;
      expect((await service().selectFolder()).state,
          SafStorageState.channelError);
      expect((await service().getStatus()).state, SafStorageState.channelError);
    });

    test('unexpected pickFolder result value -> channelError', () async {
      native = (c) async => {'result': 'maybe'};
      expect((await service().selectFolder()).state,
          SafStorageState.channelError);
    });
  });

  group('8. unsupported platforms', () {
    test('no operation calls the native channel', () async {
      final s = service(isAndroid: false);
      expect(s.isSupported, isFalse);
      expect((await s.selectFolder()).state,
          SafStorageState.unsupportedPlatform);
      expect((await s.getStatus()).state, SafStorageState.unsupportedPlatform);
      expect((await s.checkAccess()).state,
          SafStorageState.unsupportedPlatform);
      expect((await s.getPersistedPermissions()).state,
          SafStorageState.unsupportedPlatform);
      final rel = await s.releaseAccess();
      expect(rel.state, SafStorageState.unsupportedPlatform);
      expect(rel.released, isFalse);
      expect(await s.hasPersistedPermission(), isFalse);
      expect(await s.getSelectedFolderUri(), isNull);
      expect(await s.getChannelInfo(), isNull);
      expect(calls, isEmpty);
    });
  });

  group('release', () {
    test('explicit release clears the selection', () async {
      await store.write(_treeA);
      native = (c) async =>
          {'uri': _treeA, 'released': true, 'status': 'not_persisted'};
      final r = await service().releaseAccess();
      expect(calls.single.method, 'releasePermission');
      expect((calls.single.arguments as Map)['uri'], _treeA);
      expect(r.released, isTrue);
      expect(r.selectionCleared, isTrue);
      expect(await store.read(), isNull);
    });

    test('release with nothing selected is harmless and calls no release',
        () async {
      native = (c) async => <Object?>[]; // fallback lookup finds nothing
      final r = await service().releaseAccess();
      expect(r.released, isFalse);
      expect(r.state, SafStorageState.noFolderSelected);
      expect(calls.any((c) => c.method == 'releasePermission'), isFalse);
    });

    test('already released natively (released=false) still clears', () async {
      await store.write(_treeA);
      native = (c) async =>
          {'uri': _treeA, 'released': false, 'status': 'not_persisted'};
      final r = await service().releaseAccess();
      expect(r.released, isFalse);
      expect(r.selectionCleared, isTrue);
      expect(await store.read(), isNull);
    });

    test('a native failure keeps the selection', () async {
      await store.write(_treeA);
      native = (c) async =>
          throw PlatformException(code: 'UNEXPECTED', message: 'boom');
      final r = await service().releaseAccess();
      expect(r.released, isFalse);
      expect(r.state, SafStorageState.channelError);
      expect(await store.read(), _treeA);
    });

    test('INVALID_URI on a stored value drops the unusable selection',
        () async {
      await store.write('content://bad');
      native = (c) async =>
          throw PlatformException(code: 'INVALID_URI', message: 'not a tree');
      final r = await service().releaseAccess();
      expect(r.selectionCleared, isTrue);
      expect(await store.read(), isNull);
    });
  });

  group('9. storage status reporting', () {
    test('every native status maps to one stable state', () async {
      await store.write(_treeA);
      final expected = <String, SafStorageState>{
        'ok': SafStorageState.selected,
        'read_only': SafStorageState.readWriteFailure,
        'no_folder': SafStorageState.noFolderSelected,
        'invalid_uri': SafStorageState.folderInaccessible,
        'not_persisted': SafStorageState.permissionRevoked,
        'revoked': SafStorageState.permissionRevoked,
        'unavailable': SafStorageState.storageUnavailable,
      };
      expect(expected.keys.toSet(), SafNativeStatus.all.toSet());
      for (final e in expected.entries) {
        native = (c) async => _status(status: e.key);
        expect((await service().getStatus()).state, e.value,
            reason: 'native status ${e.key}');
      }
    });

    test('all required states exist', () {
      expect(SafStorageState.values.map((s) => s.name), containsAll([
        'noFolderSelected',
        'selected',
        'cancelled',
        'permissionDenied',
        'permissionRevoked',
        'folderInaccessible',
        'storageUnavailable',
        'readWriteFailure',
        'unsupportedPlatform',
        'channelError',
      ]));
    });

    test('concurrent selectFolder calls share one picker', () async {
      native = (c) async => {'result': 'cancelled'};
      final s = service();
      final a = s.selectFolder();
      final b = s.selectFolder();
      await Future.wait([a, b]);
      expect(calls.where((c) => c.method == 'pickFolder').length, 1);
    });
  });

  group('file selection store', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('idrici_saf_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('write, read, clear round trip', () async {
      final s = FileSafSelectionStore(baseDirectory: () async => tmp);
      expect(await s.read(), isNull);
      expect(await s.write(_treeA), isTrue);
      expect(await s.read(), _treeA);
      expect(await s.clear(), isTrue);
      expect(await s.read(), isNull);
    });

    test('a damaged file reads as "nothing stored"', () async {
      File('${tmp.path}${Platform.pathSeparator}${FileSafSelectionStore.fileName}')
          .writeAsStringSync('{not json');
      final s = FileSafSelectionStore(baseDirectory: () async => tmp);
      expect(await s.read(), isNull);
    });

    test('an unusable directory never throws', () async {
      final s = FileSafSelectionStore(
          baseDirectory: () async => throw StateError('no dir'));
      expect(await s.read(), isNull);
      expect(await s.write(_treeA), isFalse);
      expect(await s.clear(), isFalse);
    });
  });

  group('10. internal SQLite stays operational when SAF fails', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('idrici_saf_db_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('database works while every SAF call fails', () async {
      final storage = BrainStorage(
        provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
      );
      final status = await storage.initialize();
      expect(status.isInitialized, isTrue);
      final dbFile = storage.status.databasePath!;
      expect(dbFile.startsWith(tmp.path), isTrue); // internal location

      native = (c) async =>
          throw PlatformException(code: 'UNEXPECTED', message: 'SD gone');
      final saf = service();
      expect((await saf.selectFolder()).state, SafStorageState.channelError);
      expect((await saf.getStatus()).state, SafStorageState.channelError);
      expect((await saf.releaseAccess()).released, isFalse);

      final repo = MemoryRepository(storage.database);
      final m = repo.create(content: 'still works');
      expect(repo.count(), 1);
      expect(repo.list().first.id, m.id);
      expect(storage.database.schemaVersion, 2);
      expect(storage.status.databasePath, dbFile); // not moved
      expect(File(dbFile).existsSync(), isTrue);
      storage.close();
    });

    test('database works with SAF unsupported and with SD card unavailable',
        () async {
      final brain = BrainDatabase.openInMemory();
      final repo = MemoryRepository(brain);

      final unsupported = service(isAndroid: false);
      await unsupported.selectFolder();
      repo.create(content: 'a');

      await store.write(_treeA);
      native = (c) async => _status(
          accessible: false,
          canRead: false,
          canWrite: false,
          status: 'unavailable');
      final r = await service().checkAccess();
      expect(r.state, SafStorageState.storageUnavailable);
      repo.create(content: 'b');

      expect(repo.count(), 2);
      expect(brain.schemaVersion, 2);
      brain.close();
    });

    test('SAF service holds no reference to the Brain layer', () {
      for (final f in const [
        'lib/saf/saf_service.dart',
        'lib/saf/saf_models.dart',
        'lib/saf/saf_selection_store.dart',
      ]) {
        final imports = File(f)
            .readAsLinesSync()
            .where((l) => l.trimLeft().startsWith('import '));
        for (final line in imports) {
          expect(line.contains('brain'), isFalse, reason: '$f: $line');
          expect(line.contains('sqlite'), isFalse, reason: '$f: $line');
        }
      }
    });
  });
}

class _FailingStore implements SafSelectionStore {
  @override
  Future<String?> read() async => null;
  @override
  Future<bool> write(String uri) async => false;
  @override
  Future<bool> clear() async => false;
}
