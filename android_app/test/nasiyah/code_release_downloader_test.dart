import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:idrici_ai/nasiyah/code_release_downloader.dart';
import 'package:idrici_ai/saf/saf_selection_store.dart';
import 'package:idrici_ai/saf/saf_service.dart';

// C8 tests. STATUS: written but NOT executed in the authoring environment
// (no Flutter SDK). Run: cd android_app && flutter test test/nasiyah

const _zip = 'https://api.github.com/repos/Idrici2027/idrici-ai-agent/zipball/';
const _tree = 'content://com.android.externalstorage.documents/tree/A%3AB';

Map<String, Object?> _rel(String tag,
        {bool draft = false, bool pre = false, String? zip}) =>
    {
      'tag_name': tag,
      'draft': draft,
      'prerelease': pre,
      'zipball_url': zip ?? '$_zip$tag',
    };

/// ZIP صالح بملف واحد (stored) مبني يدوياً.
Uint8List _validZip() {
  final name = utf8.encode('a.txt');
  final data = utf8.encode('hi');
  final b = BytesBuilder();
  void u16(int v) => b.add([v & 255, v >> 8]);
  void u32(int v) => b.add([v & 255, (v >> 8) & 255, (v >> 16) & 255, v >> 24]);
  b.add([0x50, 0x4B, 3, 4]);
  u16(20); u16(0); u16(0); u16(0); u16(0); u32(0); u32(2); u32(2);
  u16(name.length); u16(0); b.add(name); b.add(data);
  final cdOff = b.length;
  b.add([0x50, 0x4B, 1, 2]);
  u16(20); u16(20); u16(0); u16(0); u16(0); u16(0); u32(0); u32(2); u32(2);
  u16(name.length); u16(0); u16(0); u16(0); u16(0); u32(0); u32(0);
  b.add(name);
  final cdSize = b.length - cdOff;
  b.add([0x50, 0x4B, 5, 6]);
  u16(0); u16(0); u16(1); u16(1); u32(cdSize); u32(cdOff); u16(0);
  return b.toBytes();
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('c8'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('pickStableRelease', () {
    test('skips drafts and prereleases', () {
      final r = pickStableRelease([
        _rel('v3', draft: true),
        _rel('v2-rc', pre: true),
        _rel('v1'),
      ]);
      expect(r?.tag, 'v1');
    });
    test('none when only draft/prerelease or empty or malformed', () {
      expect(pickStableRelease([_rel('a', draft: true), _rel('b', pre: true)]),
          isNull);
      expect(pickStableRelease([]), isNull);
      expect(pickStableRelease({'message': 'Not Found'}), isNull);
    });
    test('rejects foreign zip url', () {
      expect(pickStableRelease([_rel('v1', zip: 'https://evil.example/x.zip')]),
          isNull);
    });
  });

  group('isValidZipFile', () {
    test('accepts a valid zip', () {
      final f = File('${tmp.path}/ok.zip')..writeAsBytesSync(_validZip());
      expect(isValidZipFile(f), isTrue);
    });
    test('rejects html, truncated and empty', () {
      final h = File('${tmp.path}/h.zip')..writeAsStringSync('<html></html>');
      final z = _validZip();
      final t = File('${tmp.path}/t.zip')
        ..writeAsBytesSync(z.sublist(0, z.length - 10));
      final e = File('${tmp.path}/e.zip')..writeAsBytesSync([]);
      expect(isValidZipFile(h), isFalse);
      expect(isValidZipFile(t), isFalse);
      expect(isValidZipFile(e), isFalse);
    });
  });

  group('NasiyahCodeLoader', () {
    MethodChannel channel() => const MethodChannel(SafService.channelName);
    Map<String, Object?>? written;

    SafService saf({String pick = 'selected', bool writeOk = true}) {
      written = null;
      TestWidgetsFlutterBinding.ensureInitialized();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel(), (call) async {
        switch (call.method) {
          case 'pickFolder':
            return pick == 'cancelled'
                ? {'result': 'cancelled'}
                : {
                    'result': 'selected',
                    'uri': _tree,
                    'folderSelected': true,
                    'hasPersistedPermission': true,
                    'accessible': true,
                    'canRead': true,
                    'canWrite': true,
                    'status': 'ok',
                    'message': 'ok',
                  };
          case 'getPersistedPermissions':
            return [
              {
                'uri': _tree,
                'canRead': true,
                'canWrite': true,
                'persistedTimeMillis': 1
              }
            ];
          case 'getStatus':
            return {
              'uri': _tree,
              'folderSelected': true,
              'hasPersistedPermission': true,
              'accessible': true,
              'canRead': true,
              'canWrite': true,
              'status': 'ok',
              'message': 'ok',
            };
          case 'writeFile':
            written = Map<String, Object?>.from(call.arguments as Map);
            return writeOk
                ? {'written': true, 'documentUri': '$_tree/document/x'}
                : throw PlatformException(code: 'STORAGE_UNAVAILABLE', message: 'full');
        }
        return null;
      });
      return SafService(
          store: InMemorySafSelectionStore(), isAndroid: true);
    }

    NasiyahCodeLoader loader(http.Client c, SafService s) => NasiyahCodeLoader(
        client: c, saf: s, tempDirectory: () async => tmp);

    MockClient client({
      Object? releases,
      int relStatus = 200,
      List<int>? zip,
      int zipStatus = 200,
    }) =>
        MockClient.streaming((req, _) async {
          if (req.url.path.endsWith('/releases')) {
            final body = utf8.encode(jsonEncode(releases ?? []));
            return http.StreamedResponse(Stream.value(body), relStatus);
          }
          final z = zip ?? _validZip();
          return http.StreamedResponse(Stream.value(z), zipStatus,
              contentLength: z.length);
        });

    test('success: downloads, validates, writes via SAF, cleans temp',
        () async {
      final o = await loader(client(releases: [_rel('v1.2.0')]), saf())
          .loadPreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.success);
      expect(written?['fileName'], 'idrici-ai-agent-v1.2.0.zip');
      expect(written?['uri'], _tree);
      expect(tmp.listSync(), isEmpty);
    });

    test('reports progress', () async {
      final seen = <double?>[];
      await loader(client(releases: [_rel('v1')]), saf())
          .loadPreviousCode((p) => seen.add(p.fraction));
      expect(seen.contains(1.0), isTrue);
    });

    test('no stable release: no download, no write', () async {
      final o = await loader(
              client(releases: [_rel('a', draft: true), _rel('b', pre: true)]),
              saf())
          .loadPreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.noStableRelease);
      expect(written, isNull);
    });

    test('invalid zip is refused and not written', () async {
      final o = await loader(
              client(releases: [_rel('v1')], zip: utf8.encode('<html>')), saf())
          .loadPreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.failed);
      expect(written, isNull);
    });

    test('HTTP error on listing and on download', () async {
      var o = await loader(client(relStatus: 403), saf())
          .loadPreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.failed);
      o = await loader(client(releases: [_rel('v1')], zipStatus: 404), saf())
          .loadPreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.failed);
      expect(written, isNull);
    });

    test('network exception becomes failure', () async {
      final c = MockClient((_) async => throw const SocketException('x'));
      final o = await loader(c, saf()).loadPreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.failed);
    });

    test('folder picker cancelled: not saved', () async {
      final o = await loader(
              client(releases: [_rel('v1')]), saf(pick: 'cancelled'))
          .loadPreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.cancelled);
      expect(written, isNull);
    });

    test('SAF write failure is reported, not success', () async {
      final o = await loader(
              client(releases: [_rel('v1')]), saf(writeOk: false))
          .loadPreviousCode((_) {});
      expect(o.status, NasiyahLoadStatus.failed);
      expect(o.message, contains('STORAGE_UNAVAILABLE'));
    });
  });
}
