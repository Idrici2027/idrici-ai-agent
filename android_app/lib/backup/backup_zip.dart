import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Digest, sha256;

import 'backup_exceptions.dart';

/// حاوية ZIP بسيطة تدعم PKZIP 2.0 وطريقة STORED دون ضغط.
const int _sigLocal = 0x04034b50;
const int _sigCentral = 0x02014b50;
const int _sigEnd = 0x06054b50;
const int _flagUtf8 = 0x0800;
const int _dosTime = 0;
const int _dosDate = (0 << 9) | (1 << 5) | 1;
const int _maxZip32 = 0xFFFFFFFF;

final List<int> _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1);
  }
  return c;
}, growable: false);

/// تحديث CRC-32.
int crc32Update(int crc, List<int> data) {
  var c = crc ^ 0xFFFFFFFF;
  for (final b in data) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

/// التحقق من أمان اسم العنصر داخل الأرشيف.
bool isSafeEntryName(String name) =>
    name.isNotEmpty &&
    name.length <= 255 &&
    name != '.' &&
    name != '..' &&
    !name.contains('/') &&
    !name.contains('\\') &&
    !name.contains('\u0000');

/// C58: اسم عنصر متداخل آمن (مسار نسبي بفواصل `/`) لأرشيفات المشاريع. يرفض
/// المطلق و`..` و`.` والقطع الفارغة و`\` وحرف القرص وNUL، ويقبل حتى 1024 بايت.
/// لا تستعمله النسخ الاحتياطية: [isSafeEntryName] (بلا `/`) هو الافتراضي.
bool isSafeNestedEntryName(String name) {
  if (name.isEmpty || utf8.encode(name).length > 1024) return false;
  if (name.contains('\\') || name.contains('\u0000')) return false;
  if (name.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(name)) return false;
  if (name.endsWith('/')) return false;
  for (final seg in name.split('/')) {
    if (seg.isEmpty || seg == '.' || seg == '..') return false;
  }
  return true;
}

/// مصدر عنصر ZIP.
class ZipSource {
  ZipSource.bytes(this.name, Uint8List this.bytes) : file = null;
  ZipSource.file(this.name, File this.file) : bytes = null;

  final String name;
  final Uint8List? bytes;
  final File? file;
}

/// معلومات عنصر ZIP.
class ZipEntryInfo {
  const ZipEntryInfo(this.name, this.crc32, this.size, this.localOffset);

  final String name;
  final int crc32;
  final int size;
  final int localOffset;
}

Uint8List _u16(int v) =>
    Uint8List(2)..buffer.asByteData().setUint16(0, v, Endian.little);

Uint8List _u32(int v) =>
    Uint8List(4)..buffer.asByteData().setUint32(0, v, Endian.little);

/// كتابة أرشيف ZIP بطريقة STORED.
///
/// [allowNestedPaths] (C58، الافتراضي false = السلوك السابق حرفياً): يسمح بأسماء
/// مسارات متداخلة آمنة (`a/b/c.txt`) لتصدير مشروع كامل؛ تبقى المسارات الخطرة
/// (`..` والمطلقة…) مرفوضة في الحالتين.
Future<List<ZipEntryInfo>> writeStoredZip(
  File out,
  List<ZipSource> sources, {
  void Function()? checkCancelled,
  bool allowNestedPaths = false,
}) async {
  final names = <String>{};

  for (final s in sources) {
    final safe = allowNestedPaths
        ? isSafeNestedEntryName(s.name)
        : isSafeEntryName(s.name);
    if (!safe) {
      throw BackupWriteException('Unsafe archive entry name: ${s.name}');
    }
    if (!names.add(s.name)) {
      throw BackupWriteException('Duplicate archive entry: ${s.name}');
    }
  }

  final raf = await out.open(mode: FileMode.write);
  final infos = <ZipEntryInfo>[];
  var offset = 0;

  try {
    Future<void> put(List<int> data) async {
      await raf.writeFrom(data);
      offset += data.length;
    }

    for (final s in sources) {
      checkCancelled?.call();

      var crc = 0;
      var size = 0;

      if (s.bytes != null) {
        crc = crc32Update(0, s.bytes!);
        size = s.bytes!.length;
      } else {
        await for (final chunk in s.file!.openRead()) {
          checkCancelled?.call();
          crc = crc32Update(crc, chunk);
          size += chunk.length;
        }
      }

      if (size > _maxZip32 || offset > _maxZip32) {
        throw BackupWriteException('Entry too large for ZIP32: ${s.name}');
      }

      final nameBytes = _utf8(s.name);
      infos.add(ZipEntryInfo(s.name, crc, size, offset));

      await put(_u32(_sigLocal));
      await put(_u16(20));
      await put(_u16(_flagUtf8));
      await put(_u16(0));
      await put(_u16(_dosTime));
      await put(_u16(_dosDate));
      await put(_u32(crc));
      await put(_u32(size));
      await put(_u32(size));
      await put(_u16(nameBytes.length));
      await put(_u16(0));
      await put(nameBytes);

      if (s.bytes != null) {
        await put(s.bytes!);
      } else {
        var written = 0;

        await for (final chunk in s.file!.openRead()) {
          checkCancelled?.call();
          await put(chunk);
          written += chunk.length;
        }

        if (written != size) {
          throw BackupWriteException(
            'Source file ${s.name} changed while it was being archived',
          );
        }
      }
    }

    final cdStart = offset;

    for (final i in infos) {
      final nameBytes = _utf8(i.name);

      await put(_u32(_sigCentral));
      await put(_u16(20));
      await put(_u16(20));
      await put(_u16(_flagUtf8));
      await put(_u16(0));
      await put(_u16(_dosTime));
      await put(_u16(_dosDate));
      await put(_u32(i.crc32));
      await put(_u32(i.size));
      await put(_u32(i.size));
      await put(_u16(nameBytes.length));
      await put(_u16(0));
      await put(_u16(0));
      await put(_u16(0));
      await put(_u16(0));
      await put(_u32(0));
      await put(_u32(i.localOffset));
      await put(nameBytes);
    }

    final cdSize = offset - cdStart;

    await put(_u32(_sigEnd));
    await put(_u16(0));
    await put(_u16(0));
    await put(_u16(infos.length));
    await put(_u16(infos.length));
    await put(_u32(cdSize));
    await put(_u32(cdStart));
    await put(_u16(0));

    await raf.flush();
  } finally {
    await raf.close();
  }

  return infos;
}

List<int> _utf8(String s) => utf8.encode(s);

/// قارئ ZIP للقراءة والتحقق دون استخراج الملفات.
class StoredZipReader {
  StoredZipReader._(this._file, this.entries);

  final File _file;
  final List<ZipEntryInfo> entries;

  /// فتح ملف ZIP نفسه.
  static Future<StoredZipReader> open(File file) async {
    final length = await file.length();

    if (length < 22) {
      throw const BackupVerificationException(
        'Archive is too small to be a ZIP',
      );
    }

    final raf = await file.open();

    try {
      final tail = length < 65557 ? length : 65557;

      await raf.setPosition(length - tail);

      final buf = await raf.read(tail);
      final bd = ByteData.sublistView(buf);

      var eocd = -1;

      for (var i = buf.length - 22; i >= 0; i--) {
        if (bd.getUint32(i, Endian.little) == _sigEnd) {
          eocd = i;
          break;
        }
      }

      if (eocd < 0) {
        throw const BackupVerificationException(
          'ZIP end record not found',
        );
      }

      final count = bd.getUint16(eocd + 10, Endian.little);
      final cdSize = bd.getUint32(eocd + 12, Endian.little);
      final cdOffset = bd.getUint32(eocd + 16, Endian.little);

      if (cdOffset + cdSize > length) {
        throw const BackupVerificationException(
          'ZIP central directory is out of range',
        );
      }

      await raf.setPosition(cdOffset);

      final cd = await raf.read(cdSize);

      if (cd.length != cdSize) {
        throw const BackupVerificationException(
          'ZIP central directory truncated',
        );
      }

      final cb = ByteData.sublistView(cd);
      final entries = <ZipEntryInfo>[];
      final seen = <String>{};

      var p = 0;

      for (var n = 0; n < count; n++) {
        if (p + 46 > cd.length ||
            cb.getUint32(p, Endian.little) != _sigCentral) {
          throw const BackupVerificationException(
            'Corrupt ZIP central directory',
          );
        }

        final method = cb.getUint16(p + 10, Endian.little);
        final crc = cb.getUint32(p + 16, Endian.little);
        final csize = cb.getUint32(p + 20, Endian.little);
        final usize = cb.getUint32(p + 24, Endian.little);
        final nlen = cb.getUint16(p + 28, Endian.little);
        final xlen = cb.getUint16(p + 30, Endian.little);
        final clen = cb.getUint16(p + 32, Endian.little);
        final off = cb.getUint32(p + 42, Endian.little);

        if (p + 46 + nlen > cd.length) {
          throw const BackupVerificationException(
            'Corrupt ZIP entry name',
          );
        }

        final name = utf8.decode(
          cd.sublist(p + 46, p + 46 + nlen),
          allowMalformed: true,
        );

        if (method != 0 || csize != usize) {
          throw BackupVerificationException('Entry $name is not STORED');
        }

        if (!isSafeEntryName(name)) {
          throw BackupVerificationException(
            'Unsafe entry name in archive: $name',
          );
        }

        if (!seen.add(name)) {
          throw BackupVerificationException(
            'Duplicate entry in archive: $name',
          );
        }

        entries.add(ZipEntryInfo(name, crc, usize, off));
        p += 46 + nlen + xlen + clen;
      }

      return StoredZipReader._(file, entries);
    } finally {
      await raf.close();
    }
  }

  /// البحث عن عنصر بالاسم.
  ZipEntryInfo? entry(String name) {
    for (final e in entries) {
      if (e.name == name) return e;
    }
    return null;
  }

  /// تحديد نطاق بيانات العنصر داخل الأرشيف.
  Future<(int start, int end)> _range(ZipEntryInfo e) async {
    final raf = await _file.open();

    try {
      await raf.setPosition(e.localOffset);

      final h = await raf.read(30);

      if (h.length != 30) {
        throw BackupVerificationException(
          'Truncated local header: ${e.name}',
        );
      }

      final bd = ByteData.sublistView(h);

      if (bd.getUint32(0, Endian.little) != _sigLocal) {
        throw BackupVerificationException(
          'Bad local header: ${e.name}',
        );
      }

      final nlen = bd.getUint16(26, Endian.little);
      final xlen = bd.getUint16(28, Endian.little);
      final nameBytes = await raf.read(nlen);

      if (utf8.decode(nameBytes, allowMalformed: true) != e.name) {
        throw BackupVerificationException(
          'Local header name mismatch: ${e.name}',
        );
      }

      final start = e.localOffset + 30 + nlen + xlen;
      final end = start + e.size;

      if (end > await _file.length()) {
        throw BackupVerificationException(
          'Entry data truncated: ${e.name}',
        );
      }

      return (start, end);
    } finally {
      await raf.close();
    }
  }

  /// قراءة محتوى عنصر ZIP.
  Stream<List<int>> readEntry(ZipEntryInfo e) async* {
    final (start, end) = await _range(e);
    yield* _file.openRead(start, end);
  }

  /// قراءة العنصر كاملاً ضمن حد الحجم المحدد.
  Future<Uint8List> readBytes(
    ZipEntryInfo e, {
    int maxBytes = 1 << 20,
  }) async {
    if (e.size > maxBytes) {
      throw BackupVerificationException(
        'Entry ${e.name} is unexpectedly large',
      );
    }

    final b = BytesBuilder(copy: false);

    await for (final c in readEntry(e)) {
      b.add(c);
    }

    return b.takeBytes();
  }

  /// حساب CRC-32 و SHA-256 للعنصر.
  Future<({int crc32, String sha256})> digest(
    ZipEntryInfo e,
  ) async {
    var crc = 0;

    final out = AccumulatorSink();
    final conv = sha256.startChunkedConversion(out);

    await for (final c in readEntry(e)) {
      crc = crc32Update(crc, c);
      conv.add(c);
    }

    conv.close();

    return (
      crc32: crc,
      sha256: out.events.single.toString(),
    );
  }
}

/// استقبال نتيجة SHA-256.
class AccumulatorSink implements Sink<Digest> {
  final List<Digest> events = [];

  @override
  void add(Digest data) => events.add(data);

  @override
  void close() {}
}
