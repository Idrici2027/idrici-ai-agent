import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_zip.dart' show crc32Update;
import 'package:idrici_ai/brain/method_library.dart' show FileMethodRegistryStore;
import 'package:idrici_ai/methods/method_evaluator.dart';
import 'package:idrici_ai/nasiyah/release_zip_reader.dart';


Uint8List _u16(int v) => Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little);
Uint8List _u32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);

Uint8List _singleDeflateZip(String name, List<int> plain) {
  final compressed = ZLibEncoder(raw: true).convert(plain);
  final nameBytes = utf8.encode(name);
  final crc = crc32Update(0, plain);
  final local = BytesBuilder()
    ..add(_u32(0x04034b50))..add(_u16(20))..add(_u16(0))..add(_u16(8))
    ..add(_u16(0))..add(_u16(0x21))..add(_u32(crc))
    ..add(_u32(compressed.length))..add(_u32(plain.length))
    ..add(_u16(nameBytes.length))..add(_u16(0))..add(nameBytes)..add(compressed);
  final localBytes = local.takeBytes();
  final central = BytesBuilder()
    ..add(_u32(0x02014b50))..add(_u16(20))..add(_u16(20))..add(_u16(0))
    ..add(_u16(8))..add(_u16(0))..add(_u16(0x21))..add(_u32(crc))
    ..add(_u32(compressed.length))..add(_u32(plain.length))
    ..add(_u16(nameBytes.length))..add(_u16(0))..add(_u16(0))
    ..add(_u16(0))..add(_u16(0))..add(_u32(0))..add(_u32(0))..add(nameBytes);
  final centralBytes = central.takeBytes();
  final end = BytesBuilder()
    ..add(_u32(0x06054b50))..add(_u16(0))..add(_u16(0))
    ..add(_u16(1))..add(_u16(1))..add(_u32(centralBytes.length))
    ..add(_u32(localBytes.length))..add(_u16(0));
  return Uint8List.fromList([...localBytes, ...centralBytes, ...end.takeBytes()]);
}

void main() {
  const evaluator = MethodEvaluator();
  final results = <MethodEvaluationResult>[];

  setUp(() => results.clear());

  Future<void> record(String method, String test, Future<void> Function() body,
      List<String> limits) async {
    final result = await evaluator.measure(
      methodId: method, testId: test, check: body, constraints: limits,
    );
    results.add(result);
    expect(result.passed, isTrue, reason: '$method / $test: ${result.error}');
    expect(result.elapsedMicros, greaterThanOrEqualTo(0));
    expect(result.accuracy, 1.0);
  }

  test('SHA-256: known vector, empty input and UTF-8', () async {
    await record('builtin:sha-256 checksum', 'sha256-known-vector', () async {
      expect(sha256.convert(utf8.encode('abc')).toString(),
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
      expect(sha256.convert(const <int>[]).toString(),
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
      final arabic = sha256.convert(utf8.encode('إدريسي')).toString();
      expect(arabic.length, 64);
      expect(sha256.convert(utf8.encode('إدريسي')).toString(), arabic);
      expect(sha256.convert(utf8.encode('abc!')).toString(),
          isNot(sha256.convert(utf8.encode('abc')).toString()));
    }, ['مقارنة بمتجهات معروفة؛ لا يثبت هذا مقاومة العبث أو سلامة المصدر.']);
  });

  test('CRC-32: ZIP vector, chunking and invalid byte normalization', () async {
    await record('builtin:crc-32 integrity check', 'crc32-vectors-and-streaming', () async {
      final bytes = utf8.encode('123456789');
      expect(crc32Update(0, bytes), 0xCBF43926);
      final split = crc32Update(crc32Update(0, bytes.sublist(0, 4)), bytes.sublist(4));
      expect(split, 0xCBF43926);
      expect(crc32Update(0, const <int>[]), 0);
      expect(crc32Update(0, [-1, 256, 257]), crc32Update(0, [255, 0, 1]));
    }, ['CRC-32 غير تشفيري؛ 32 بت؛ لا يستخدم لمقاومة العبث.']);
  });

  test('raw DEFLATE reader: byte-exact output and invalid archive rejection', () async {
    final dir = await Directory.systemTemp.createTemp('c25_deflate_');
    try {
      final plain = utf8.encode('C25 small mobile fixture / إدريسي');
      final archive = File('${dir.path}/fixture.zip')
        ..writeAsBytesSync(_singleDeflateZip('repo/readme.txt', plain));
      await record('builtin:raw deflate inflate via dart:io zlibdecoder',
          'deflate-roundtrip-and-invalid-input', () async {
        final reader = await ReleaseZipReader.open(archive);
        final entry = reader.entry('repo/readme.txt');
        expect(entry, isNotNull);
        expect(await reader.readBytes(entry!), plain);
        expect(isSafeReleaseEntryName('../escape'), isFalse);
        final bad = File('${dir.path}/bad.zip')..writeAsBytesSync([1, 2, 3]);
        await expectLater(ReleaseZipReader.open(bad), throwsA(isA<ReleaseZipException>()));
      }, ['لا يدعم ZIP64 أو التشفير أو multi-disk أو طرقاً غير 0 و8؛ readBytes محدود الحجم.']);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('atomic registry write: complete round-trip and replacement', () async {
    final dir = await Directory.systemTemp.createTemp('c25_atomic_');
    try {
      final store = FileMethodRegistryStore(baseDirectory: () async => dir);
      await record('builtin:atomic file write (temp file then rename)',
          'atomic-write-roundtrip-replace', () async {
        expect(await store.read(), isNull);
        await store.write('{"v":1}');
        expect(await store.read(), '{"v":1}');
        await store.write('{"v":2,"small":true}');
        expect(await store.read(), '{"v":2,"small":true}');
        expect(await File('${dir.path}/${FileMethodRegistryStore.fileName}.tmp').exists(),
            isFalse);
      }, ['اختبار محلي على ملف صغير؛ لا يقيس fsync للمجلد أو انقطاع الطاقة أو تنافس الكتّاب.']);
    } finally {
      await dir.delete(recursive: true);
    }
  });

  test('evaluator preserves method/test identity and serializes actual measurements', () async {
    final r = await evaluator.measure(
      methodId: 'test:identity', testId: 'identity-roundtrip',
      check: () async => expect(2 + 2, 4), constraints: const [],
    );
    expect(r.methodId, 'test:identity');
    expect(r.testId, 'identity-roundtrip');
    expect(r.passed, isTrue);
    final json = evaluator.encodeJson([r]);
    expect(json, contains('identity-roundtrip'));
    expect(json, contains('elapsed_micros'));
    expect(json, contains('resource_note'));
  });
}
