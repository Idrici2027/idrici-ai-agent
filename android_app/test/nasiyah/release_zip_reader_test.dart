import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_zip.dart' show crc32Update;
import 'package:idrici_ai/nasiyah/release_zip_reader.dart';

// C12 — release_zip_reader tests. STATUS: written but NOT executed (no Dart/Flutter SDK).
// Run: cd android_app && flutter test test/nasiyah/release_zip_reader_test.dart

class _E {
  _E(this.name, this.data, {this.method = 8, this.rawData, this.crc, this.usize, this.flags = 0});
  final String name;
  final List<int> data;
  final int method;
  final List<int>? rawData; // bytes written as-is (overrides compression)
  final int? crc;
  final int? usize;
  final int flags;
}

Uint8List _zip(List<_E> entries, {int? count}) {
  final out = BytesBuilder();
  final cd = BytesBuilder();
  Uint8List u16(int v) => Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little);
  Uint8List u32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);
  for (final e in entries) {
    final comp = e.rawData ??
        (e.method == 8 ? ZLibEncoder(raw: true).convert(e.data) : e.data);
    final crc = e.crc ?? crc32Update(0, e.data);
    final usize = e.usize ?? e.data.length;
    final name = utf8.encode(e.name);
    final off = out.length;
    out
      ..add(u32(0x04034b50))..add(u16(20))..add(u16(e.flags))..add(u16(e.method))
      ..add(u16(0))..add(u16(0x21))..add(u32(crc))..add(u32(comp.length))
      ..add(u32(usize))..add(u16(name.length))..add(u16(0))..add(name)..add(comp);
    cd
      ..add(u32(0x02014b50))..add(u16(20))..add(u16(20))..add(u16(e.flags))..add(u16(e.method))
      ..add(u16(0))..add(u16(0x21))..add(u32(crc))..add(u32(comp.length))..add(u32(usize))
      ..add(u16(name.length))..add(u16(0))..add(u16(0))..add(u16(0))..add(u16(0))
      ..add(u32(0))..add(u32(off))..add(name);
  }
  final cdStart = out.length;
  final cdBytes = cd.takeBytes();
  out
    ..add(cdBytes)
    ..add(u32(0x06054b50))..add(u16(0))..add(u16(0))
    ..add(u16(count ?? entries.length))..add(u16(count ?? entries.length))
    ..add(u32(cdBytes.length))..add(u32(cdStart))..add(u16(0));
  return out.takeBytes();
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('idrici_rzip_'));
  tearDown(() => dir.deleteSync(recursive: true));

  Future<ReleaseZipReader> open(Uint8List bytes) async {
    final f = File('${dir.path}/a.zip')..writeAsBytesSync(bytes);
    return ReleaseZipReader.open(f);
  }

  final big = Uint8List.fromList(List.generate(100000, (i) => (i * 7) % 13)); // compressible
  final text = utf8.encode('name: idrici_ai\nversion: 0.3.0+3\n');

  test('deflated entries are listed and read back byte-exact (zipball layout)', () async {
    final r = await open(_zip([
      _E('owner-repo-abc123/', const [], method: 0),
      _E('owner-repo-abc123/pubspec.yaml', text),
      _E('owner-repo-abc123/data.bin', big),
    ]));
    expect(r.entries.map((e) => e.name),
        ['owner-repo-abc123/', 'owner-repo-abc123/pubspec.yaml', 'owner-repo-abc123/data.bin']);
    expect(r.entry('owner-repo-abc123/')!.isDirectory, isTrue);
    expect(r.entry('owner-repo-abc123/data.bin')!.isDeflated, isTrue);
    expect(r.entry('owner-repo-abc123/data.bin')!.compressedSize, lessThan(big.length));
    expect(await r.readBytes(r.entry('owner-repo-abc123/pubspec.yaml')!), text);
    expect(await r.readBytes(r.entry('owner-repo-abc123/data.bin')!), big);
  });

  test('stored entries are read too', () async {
    final r = await open(_zip([_E('a.txt', text, method: 0)]));
    expect(await r.readBytes(r.entry('a.txt')!), text);
  });

  test('empty deflated file reads as empty', () async {
    final r = await open(_zip([_E('empty.txt', const [])]));
    expect(await r.readBytes(r.entry('empty.txt')!), isEmpty);
  });

  test('corrupt deflate data fails', () async {
    final r = await open(_zip([
      _E('bad.bin', big, rawData: List<int>.filled(50, 0xFF)),
    ]));
    expect(() => r.readBytes(r.entry('bad.bin')!), throwsA(isA<ReleaseZipException>()));
  });

  test('CRC mismatch fails', () async {
    final r = await open(_zip([_E('c.txt', text, crc: 1)]));
    expect(() => r.readBytes(r.entry('c.txt')!), throwsA(isA<ReleaseZipException>()));
  });

  test('declared size smaller than real output fails (zip-bomb guard)', () async {
    final r = await open(_zip([_E('b.bin', big, usize: 10, crc: 0)]));
    expect(() => r.readBytes(r.entry('b.bin')!), throwsA(isA<ReleaseZipException>()));
  });

  test('declared size larger than real output fails', () async {
    final r = await open(_zip([_E('s.txt', text, usize: text.length + 5)]));
    expect(() => r.readBytes(r.entry('s.txt')!), throwsA(isA<ReleaseZipException>()));
  });

  test('maxBytes is enforced before decompressing', () async {
    final r = await open(_zip([_E('b.bin', big)]));
    expect(() => r.readBytes(r.entry('b.bin')!, maxBytes: 1000),
        throwsA(isA<ReleaseZipException>()));
  });

  test('truncated entry data fails to open or read', () async {
    final good = _zip([_E('a.bin', big)]);
    final f = File('${dir.path}/t.zip')..writeAsBytesSync(good.sublist(0, 40));
    expect(() => ReleaseZipReader.open(f), throwsA(isA<ReleaseZipException>()));
  });

  test('unsafe names are rejected', () async {
    for (final n in ['../evil.txt', 'a/../../evil.txt', '/abs.txt', 'C:/x.txt', 'a\\b.txt', './x', 'a//b']) {
      expect(isSafeReleaseEntryName(n), isFalse, reason: n);
      expect(() => open(_zip([_E(n, text)])), throwsA(isA<ReleaseZipException>()), reason: n);
    }
    expect(isSafeReleaseEntryName('repo-1/lib/main.dart'), isTrue);
    expect(isSafeReleaseEntryName('repo-1/lib/'), isTrue);
  });

  test('duplicate entry names are rejected', () async {
    expect(() => open(_zip([_E('a.txt', text), _E('a.txt', text)])),
        throwsA(isA<ReleaseZipException>()));
  });

  test('encrypted and unsupported-method entries are rejected', () async {
    expect(() => open(_zip([_E('a.txt', text, flags: 1)])), throwsA(isA<ReleaseZipException>()));
    expect(() => open(_zip([_E('a.txt', text, method: 12, rawData: text)])),
        throwsA(isA<ReleaseZipException>()));
  });

  test('not a zip / too small is rejected', () async {
    final f = File('${dir.path}/n.zip')..writeAsBytesSync(List<int>.filled(100, 7));
    expect(() => ReleaseZipReader.open(f), throwsA(isA<ReleaseZipException>()));
    final g = File('${dir.path}/s.zip')..writeAsBytesSync([1, 2, 3]);
    expect(() => ReleaseZipReader.open(g), throwsA(isA<ReleaseZipException>()));
  });

  test('reading a directory entry fails', () async {
    final r = await open(_zip([_E('d/', const [], method: 0)]));
    expect(() => r.readBytes(r.entry('d/')!), throwsA(isA<ReleaseZipException>()));
  });
}
