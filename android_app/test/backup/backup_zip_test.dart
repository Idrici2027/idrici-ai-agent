import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/backup/backup_exceptions.dart';
import 'package:idrici_ai/backup/backup_format.dart';
import 'package:idrici_ai/backup/backup_zip.dart';

// Part 3C1 — WRITTEN, NOT EXECUTED (no Dart/Flutter SDK was available).
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('idrici_zip_'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('crc32 reference value', () {
    expect(crc32Update(0, '123456789'.codeUnits), 0xCBF43926);
  });

  test('crc32 can be fed in chunks', () {
    final a = crc32Update(crc32Update(0, [1, 2, 3]), [4, 5]);
    expect(a, crc32Update(0, [1, 2, 3, 4, 5]));
  });

  test('write then read back bytes and file entries', () async {
    final src = File('${dir.path}/src.bin')
      ..writeAsBytesSync(Uint8List.fromList(List.generate(200000, (i) => i % 251)));
    final out = File('${dir.path}/a.zip');
    await writeStoredZip(out, [
      ZipSource.bytes('manifest.json', Uint8List.fromList('{"a":1}'.codeUnits)),
      ZipSource.file('brain.sqlite', src),
    ]);
    final r = await StoredZipReader.open(out);
    expect(r.entries.map((e) => e.name), ['manifest.json', 'brain.sqlite']);
    final m = await r.readBytes(r.entry('manifest.json')!);
    expect(String.fromCharCodes(m), '{"a":1}');
    final d = await r.digest(r.entry('brain.sqlite')!);
    expect(d.crc32, r.entry('brain.sqlite')!.crc32);
    expect(r.entry('brain.sqlite')!.size, 200000);
  });

  test('writer is deterministic', () async {
    final a = File('${dir.path}/a.zip');
    final b = File('${dir.path}/b.zip');
    final s = [ZipSource.bytes('x', Uint8List.fromList([1, 2, 3]))];
    await writeStoredZip(a, s);
    await writeStoredZip(b, s);
    expect(a.readAsBytesSync(), b.readAsBytesSync());
  });

  test('unsafe and duplicate names are rejected', () async {
    for (final bad in ['../x', 'a/b', r'a\b', '', '..']) {
      expect(
        () => writeStoredZip(File('${dir.path}/z.zip'),
            [ZipSource.bytes(bad, Uint8List(1))]),
        throwsA(isA<BackupWriteException>()),
        reason: bad,
      );
    }
    expect(
      () => writeStoredZip(File('${dir.path}/z.zip'),
          [ZipSource.bytes('a', Uint8List(1)), ZipSource.bytes('a', Uint8List(1))]),
      throwsA(isA<BackupWriteException>()),
    );
  });

  test('truncated archive is rejected by the reader', () async {
    final out = File('${dir.path}/a.zip');
    await writeStoredZip(out, [ZipSource.bytes('x', Uint8List(100))]);
    final bytes = out.readAsBytesSync();
    final cut = File('${dir.path}/cut.zip')
      ..writeAsBytesSync(bytes.sublist(0, bytes.length - 10));
    expect(() => StoredZipReader.open(cut),
        throwsA(isA<BackupVerificationException>()));
  });

  test('checksums format round-trips and rejects malformed lines', () {
    final h = 'a' * 64;
    final text = formatChecksums({'brain.sqlite': h, 'manifest.json': 'b' * 64});
    expect(parseChecksums(text), {'brain.sqlite': h, 'manifest.json': 'b' * 64});
    expect(() => parseChecksums('nothex  brain.sqlite\n'),
        throwsA(isA<BackupVerificationException>()));
    expect(() => parseChecksums('$h  ../evil\n'),
        throwsA(isA<BackupVerificationException>()));
  });

  test('manifest rejects unknown format version', () {
    final bad = '{"format":"$kBackupFormatName","formatVersion":99}'.codeUnits;
    expect(() => BackupManifest.parse(bad),
        throwsA(isA<BackupVerificationException>()));
  });
}
