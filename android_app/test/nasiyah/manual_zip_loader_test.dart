import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_zip.dart' show crc32Update;
import 'package:idrici_ai/nasiyah/code_release_downloader.dart'
    show NasiyahLoadStatus;
import 'package:idrici_ai/nasiyah/manual_zip_loader.dart';
import 'package:idrici_ai/nasiyah/nasiyah_workspace.dart';
import 'package:idrici_ai/saf/saf_selection_store.dart';
import 'package:idrici_ai/saf/saf_service.dart';

// Manual ZIP picker tests. STATUS: written but NOT executed in the authoring
// environment (no Flutter SDK). Run: cd android_app && flutter test test/nasiyah/manual_zip_loader_test.dart

/// ZIP مبني يدوياً بعناصر stored. القيمة null في [files] تعني مجلداً.
Uint8List _zip(Map<String, String?> files) {
  final b = BytesBuilder();
  void u16(int v) => b.add([v & 255, (v >> 8) & 255]);
  void u32(int v) =>
      b.add([v & 255, (v >> 8) & 255, (v >> 16) & 255, (v >> 24) & 255]);
  final central = <List<int>>[];
  final offsets = <int>[];
  final crcs = <int>[];
  final sizes = <int>[];
  for (final e in files.entries) {
    final name = utf8.encode(e.key);
    final data = e.value == null ? <int>[] : utf8.encode(e.value!);
    final crc = crc32Update(0, data);
    offsets.add(b.length);
    crcs.add(crc);
    sizes.add(data.length);
    central.add(name);
    b.add([0x50, 0x4B, 3, 4]);
    u16(20); u16(0); u16(0); u16(0); u16(0);
    u32(crc); u32(data.length); u32(data.length);
    u16(name.length); u16(0);
    b.add(name);
    b.add(data);
  }
  final cdOff = b.length;
  for (var i = 0; i < central.length; i++) {
    b.add([0x50, 0x4B, 1, 2]);
    u16(20); u16(20); u16(0); u16(0); u16(0); u16(0);
    u32(crcs[i]); u32(sizes[i]); u32(sizes[i]);
    u16(central[i].length); u16(0); u16(0); u16(0); u16(0);
    u32(0); u32(offsets[i]);
    b.add(central[i]);
  }
  final cdSize = b.length - cdOff;
  b.add([0x50, 0x4B, 5, 6]);
  u16(0); u16(0); u16(central.length); u16(central.length);
  u32(cdSize); u32(cdOff); u16(0);
  return b.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late Directory base;
  late NasiyahWorkspaceManager mgr;
  var pickCalls = 0;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('manual_zip_test_');
    base = Directory('${tmp.path}/app')..createSync();
    mgr = NasiyahWorkspaceManager(baseDirectory: () async => base);
    pickCalls = 0;
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel(SafService.channelName), null);
    tmp.deleteSync(recursive: true);
  });

  /// يحاكي قناة pickZip: يكتب [bytes] في ملف مؤقت ويعيد مساره، أو يلغي.
  NasiyahManualZipLoader loader({
    Uint8List? bytes,
    bool cancel = false,
    PlatformException? error,
  }) {
    final picked = File('${tmp.path}/picked.zip');
    if (bytes != null) picked.writeAsBytesSync(bytes);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(SafService.channelName),
            (call) async {
      if (call.method != 'pickZip') return null;
      pickCalls++;
      if (error != null) throw error;
      if (cancel) return {'result': 'cancelled'};
      return {
        'result': 'selected',
        'path': picked.path,
        'displayName': 'old-code.zip',
        'size': bytes?.length ?? 0,
      };
    });
    return NasiyahManualZipLoader(
      saf: SafService(store: InMemorySafSelectionStore(), isAndroid: true),
      workspaces: mgr,
      tempDirectory: () async => tmp,
    );
  }

  int workspaceCount() {
    final root = Directory('${base.path}/${NasiyahWorkspaceManager.rootFolderName}');
    return root.existsSync() ? root.listSync().length : 0;
  }

  test('success: validates, reads and creates an isolated workspace', () async {
    final l = loader(
        bytes: _zip({
      'repo-abc/': null,
      'repo-abc/android_app/pubspec.yaml': 'name: idrici_ai\n',
      'repo-abc/android_app/lib/main.dart': 'void main() {}\n',
      'repo-abc/README.md': 'hi',
    }));
    final o = await l.loadPreviousCode((_) {});
    expect(o.status, NasiyahLoadStatus.success, reason: o.message);
    expect(pickCalls, 1);
    final opened = await mgr.open(o.tag!);
    expect(opened.ok, isTrue);
    final ws = opened.value!;
    expect(ws.fileCount, 3);
    expect(ws.baseline.keys,
        containsAll(['android_app/pubspec.yaml', 'android_app/lib/main.dart']));
    expect(ws.changedFiles, isEmpty); // لا تعديل ولا بدء تطوير
    expect(ws.sourceLabel, 'manual-zip:old-code.zip');
  });

  test('success without a single root folder (pubspec at root)', () async {
    final o = await loader(
        bytes: _zip({'pubspec.yaml': 'name: x\n', 'lib/a.dart': 'a'}))
        .loadPreviousCode((_) {});
    expect(o.status, NasiyahLoadStatus.success, reason: o.message);
  });

  test('cleans the picked copy and the staging folder', () async {
    final l = loader(bytes: _zip({'pubspec.yaml': 'name: x\n'}));
    await l.loadPreviousCode((_) {});
    expect(File('${tmp.path}/picked.zip').existsSync(), isFalse);
    expect(
        tmp.listSync().where((e) => e.path.contains('nasiyah_import_')), isEmpty);
  });

  test('cancelled picker: nothing created', () async {
    final o = await loader(cancel: true).loadPreviousCode((_) {});
    expect(o.status, NasiyahLoadStatus.cancelled);
    expect(workspaceCount(), 0);
  });

  test('native picker error is reported as failure', () async {
    final o = await loader(
            error: PlatformException(code: 'PICKER_UNAVAILABLE', message: 'none'))
        .loadPreviousCode((_) {});
    expect(o.status, NasiyahLoadStatus.failed);
    expect(o.message, contains('PICKER_UNAVAILABLE'));
    expect(workspaceCount(), 0);
  });

  test('a non-ZIP file is refused before the workspace', () async {
    final o = await loader(bytes: Uint8List.fromList(utf8.encode('<html>nope')))
        .loadPreviousCode((_) {});
    expect(o.status, NasiyahLoadStatus.failed);
    expect(workspaceCount(), 0);
  });

  test('empty ZIP and ZIP of only directories are refused', () async {
    final o = await loader(bytes: _zip({'a/': null})).loadPreviousCode((_) {});
    expect(o.status, NasiyahLoadStatus.failed);
    expect(workspaceCount(), 0);
  });

  test('ZIP that is not an Idrici project is refused', () async {
    final o = await loader(bytes: _zip({'photos/a.txt': 'x'}))
        .loadPreviousCode((_) {});
    expect(o.status, NasiyahLoadStatus.failed);
    expect(o.message, contains('pubspec.yaml'));
    expect(workspaceCount(), 0);
  });

  test('unsafe entry names (path traversal) are refused', () async {
    final o = await loader(
        bytes: _zip({'pubspec.yaml': 'x', '../evil.txt': 'bad'}))
        .loadPreviousCode((_) {});
    expect(o.status, NasiyahLoadStatus.failed);
    expect(workspaceCount(), 0);
    expect(File('${tmp.path}/evil.txt').existsSync(), isFalse);
  });

  test('corrupt entry data (CRC mismatch) is refused', () async {
    final bytes = _zip({'pubspec.yaml': 'name: x\n'});
    bytes[30 + 'pubspec.yaml'.length] ^= 0xFF; // يفسد أول بايت من البيانات
    final o = await loader(bytes: bytes).loadPreviousCode((_) {});
    expect(o.status, NasiyahLoadStatus.failed);
    expect(workspaceCount(), 0);
  });

  test('extracted-size limit refuses a zip bomb', () async {
    final picked = File('${tmp.path}/picked.zip')
      ..writeAsBytesSync(_zip({'pubspec.yaml': 'name: x\n'}));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(SafService.channelName),
            (call) async => {
                  'result': 'selected',
                  'path': picked.path,
                  'displayName': 'b.zip',
                  'size': 1,
                });
    final l = NasiyahManualZipLoader(
      saf: SafService(store: InMemorySafSelectionStore(), isAndroid: true),
      workspaces: mgr,
      tempDirectory: () async => tmp,
      maxExtractedBytes: 3,
    );
    final o = await l.loadPreviousCode((_) {});
    expect(o.status, NasiyahLoadStatus.failed);
    expect(workspaceCount(), 0);
  });

  test('does not touch the network: no http client involved', () {
    // البناء بلا http؛ أي محاولة شبكة تتطلب استيراد dart:io HttpClient أو http.
    final src =
        File('lib/nasiyah/manual_zip_loader.dart').readAsStringSync();
    expect(src.contains('package:http'), isFalse);
    expect(src.contains('github'), isFalse);
    expect(src.contains('HttpClient'), isFalse);
  });
}
