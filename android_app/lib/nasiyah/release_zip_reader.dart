import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import '../backup/backup_zip.dart' show crc32Update;

/// C12 — قارئ ZIP لأرشيفات إصدارات GitHub (zipball): يدعم العناصر المضغوطة
/// بـ deflate (طريقة 8) والمخزّنة (طريقة 0)، ويرفض المسارات غير الآمنة.
///
/// هذا هو التعديل 3 من خطة C10 (`zip-extract-deflate`). يقرأ فقط: لا يستخرج
/// ملفات إلى القرص ولا يكتب ولا يستخدم الشبكة. [StoredZipReader] الموجود في
/// `backup/backup_zip.dart` لم يُمسّ، ويُعاد استخدام `crc32Update` منه.
///
/// الفك عبر `ZLibDecoder(raw: true)` من dart:io، فلا اعتماد جديداً في pubspec.
///
/// الحدود (تُرفض صراحةً بدل أن تُقرأ خطأً): ZIP64، التشفير، أرشيف متعدد
/// الأقراص، وطرق ضغط غير 0 و8.

const int _sigLocal = 0x04034b50;
const int _sigCentral = 0x02014b50;
const int _sigEnd = 0x06054b50;
const int _methodStored = 0;
const int _methodDeflate = 8;
const int _flagEncrypted = 0x0001;
const int _max32 = 0xFFFFFFFF;
const int _maxEntries = 50000;
const int _maxNameBytes = 1024;

class ReleaseZipException implements Exception {
  const ReleaseZipException(this.message);
  final String message;

  @override
  String toString() => 'ReleaseZipException: $message';
}

/// هل اسم العنصر آمن؟ مسار نسبي بفواصل `/` فقط، بلا `..` ولا `.` ولا مطلق
/// ولا `\` ولا حرف قرص ولا NUL. اللاحقة `/` تعني مجلداً وهي مسموحة.
bool isSafeReleaseEntryName(String name) {
  if (name.isEmpty || utf8.encode(name).length > _maxNameBytes) return false;
  if (name.contains('\\') || name.contains('\u0000')) return false;
  if (name.startsWith('/') || RegExp(r'^[A-Za-z]:').hasMatch(name)) return false;
  final trimmed = name.endsWith('/') ? name.substring(0, name.length - 1) : name;
  if (trimmed.isEmpty) return false;
  for (final seg in trimmed.split('/')) {
    if (seg.isEmpty || seg == '.' || seg == '..') return false;
  }
  return true;
}

class ReleaseZipEntry {
  const ReleaseZipEntry({
    required this.name,
    required this.method,
    required this.crc32,
    required this.compressedSize,
    required this.size,
    required this.localOffset,
  });

  final String name;
  final int method;
  final int crc32;
  final int compressedSize;
  final int size;
  final int localOffset;

  bool get isDirectory => name.endsWith('/');
  bool get isDeflated => method == _methodDeflate;
}

class ReleaseZipReader {
  ReleaseZipReader._(this._file, this.entries, this._cdOffset);

  final File _file;
  final List<ReleaseZipEntry> entries;
  final int _cdOffset;

  /// يفتح الأرشيف ويتحقق من الدليل المركزي فقط (لا يقرأ بيانات العناصر).
  static Future<ReleaseZipReader> open(File file) async {
    final length = await file.length();
    if (length < 22) {
      throw const ReleaseZipException('Archive is too small to be a ZIP');
    }
    final raf = await file.open();
    try {
      final tail = length < 65557 ? length : 65557;
      await raf.setPosition(length - tail);
      final buf = await raf.read(tail);
      final bd = ByteData.sublistView(buf);

      var eocd = -1;
      for (var i = buf.length - 22; i >= 0; i--) {
        if (bd.getUint32(i, Endian.little) == _sigEnd &&
            i + 22 + bd.getUint16(i + 20, Endian.little) == buf.length) {
          eocd = i;
          break;
        }
      }
      if (eocd < 0) throw const ReleaseZipException('ZIP end record not found');

      final diskNo = bd.getUint16(eocd + 4, Endian.little);
      final cdDisk = bd.getUint16(eocd + 6, Endian.little);
      final count = bd.getUint16(eocd + 10, Endian.little);
      final cdSize = bd.getUint32(eocd + 12, Endian.little);
      final cdOffset = bd.getUint32(eocd + 16, Endian.little);
      if (diskNo != 0 || cdDisk != 0) {
        throw const ReleaseZipException('Multi-disk ZIP is not supported');
      }
      if (count == 0xFFFF || cdSize == _max32 || cdOffset == _max32) {
        throw const ReleaseZipException('ZIP64 archives are not supported');
      }
      if (count > _maxEntries) {
        throw const ReleaseZipException('Too many entries in archive');
      }
      if (cdOffset + cdSize > length) {
        throw const ReleaseZipException('ZIP central directory is out of range');
      }

      await raf.setPosition(cdOffset);
      final cd = await raf.read(cdSize);
      if (cd.length != cdSize) {
        throw const ReleaseZipException('ZIP central directory truncated');
      }
      final cb = ByteData.sublistView(cd);
      final entries = <ReleaseZipEntry>[];
      final seen = <String>{};

      var p = 0;
      for (var n = 0; n < count; n++) {
        if (p + 46 > cd.length || cb.getUint32(p, Endian.little) != _sigCentral) {
          throw const ReleaseZipException('Corrupt ZIP central directory');
        }
        final flags = cb.getUint16(p + 8, Endian.little);
        final method = cb.getUint16(p + 10, Endian.little);
        final crc = cb.getUint32(p + 16, Endian.little);
        final csize = cb.getUint32(p + 20, Endian.little);
        final usize = cb.getUint32(p + 24, Endian.little);
        final nlen = cb.getUint16(p + 28, Endian.little);
        final xlen = cb.getUint16(p + 30, Endian.little);
        final clen = cb.getUint16(p + 32, Endian.little);
        final off = cb.getUint32(p + 42, Endian.little);

        if (p + 46 + nlen + xlen + clen > cd.length) {
          throw const ReleaseZipException('Corrupt ZIP entry header');
        }
        final String name;
        try {
          name = utf8.decode(cd.sublist(p + 46, p + 46 + nlen));
        } on FormatException {
          throw const ReleaseZipException('Entry name is not valid UTF-8');
        }
        if (!isSafeReleaseEntryName(name)) {
          throw ReleaseZipException('Unsafe entry name in archive: $name');
        }
        if (!seen.add(name)) {
          throw ReleaseZipException('Duplicate entry in archive: $name');
        }
        if ((flags & _flagEncrypted) != 0) {
          throw ReleaseZipException('Encrypted entry is not supported: $name');
        }
        if (method != _methodStored && method != _methodDeflate) {
          throw ReleaseZipException(
              'Unsupported compression method $method: $name');
        }
        if (csize == _max32 || usize == _max32 || off == _max32) {
          throw ReleaseZipException('ZIP64 entry is not supported: $name');
        }
        if (method == _methodStored && csize != usize) {
          throw ReleaseZipException('Corrupt STORED entry sizes: $name');
        }
        if (name.endsWith('/') && usize != 0) {
          throw ReleaseZipException('Directory entry has data: $name');
        }
        if (off >= cdOffset) {
          throw ReleaseZipException('Entry offset is out of range: $name');
        }
        entries.add(ReleaseZipEntry(
          name: name,
          method: method,
          crc32: crc,
          compressedSize: csize,
          size: usize,
          localOffset: off,
        ));
        p += 46 + nlen + xlen + clen;
      }
      return ReleaseZipReader._(file, List.unmodifiable(entries), cdOffset);
    } finally {
      await raf.close();
    }
  }

  ReleaseZipEntry? entry(String name) {
    for (final e in entries) {
      if (e.name == name) return e;
    }
    return null;
  }

  /// بداية بيانات العنصر المضغوطة بعد التحقق من رأسه المحلي.
  Future<int> _dataStart(ReleaseZipEntry e) async {
    final raf = await _file.open();
    try {
      await raf.setPosition(e.localOffset);
      final h = await raf.read(30);
      if (h.length != 30) {
        throw ReleaseZipException('Truncated local header: ${e.name}');
      }
      final bd = ByteData.sublistView(h);
      if (bd.getUint32(0, Endian.little) != _sigLocal) {
        throw ReleaseZipException('Bad local header: ${e.name}');
      }
      final nlen = bd.getUint16(26, Endian.little);
      final xlen = bd.getUint16(28, Endian.little);
      final nameBytes = await raf.read(nlen);
      final expected = utf8.encode(e.name);
      var same = nameBytes.length == expected.length;
      for (var i = 0; same && i < expected.length; i++) {
        same = nameBytes[i] == expected[i];
      }
      if (!same) {
        throw ReleaseZipException('Local header name mismatch: ${e.name}');
      }
      final start = e.localOffset + 30 + nlen + xlen;
      if (start + e.compressedSize > _cdOffset) {
        throw ReleaseZipException('Entry data truncated: ${e.name}');
      }
      return start;
    } finally {
      await raf.close();
    }
  }

  /// يبثّ المحتوى بعد الفك. يتحقق من الحجم المعلن و CRC-32 عند نهاية البث،
  /// ويفشل (ReleaseZipException) إن زاد الناتج عن الحجم المعلن أو لم يطابق.
  Stream<List<int>> readEntry(ReleaseZipEntry e) async* {
    if (e.isDirectory) {
      throw ReleaseZipException('Entry is a directory: ${e.name}');
    }
    final start = await _dataStart(e);
    Stream<List<int>> raw = _file.openRead(start, start + e.compressedSize);
    if (e.isDeflated) raw = raw.transform(ZLibDecoder(raw: true));

    var total = 0;
    var crc = 0;
    try {
      await for (final chunk in raw) {
        total += chunk.length;
        if (total > e.size) {
          throw ReleaseZipException('Entry is larger than declared: ${e.name}');
        }
        crc = crc32Update(crc, chunk);
        yield chunk;
      }
    } on ReleaseZipException {
      rethrow;
    } catch (err) {
      throw ReleaseZipException('Corrupt compressed data: ${e.name} ($err)');
    }
    if (total != e.size) {
      throw ReleaseZipException('Entry is shorter than declared: ${e.name}');
    }
    if (crc != e.crc32) {
      throw ReleaseZipException('CRC-32 mismatch: ${e.name}');
    }
  }

  /// يقرأ العنصر كاملاً ضمن حد [maxBytes] (يُفحص الحجم المعلن قبل الفك).
  Future<Uint8List> readBytes(ReleaseZipEntry e, {int maxBytes = 8 << 20}) async {
    if (e.size > maxBytes) {
      throw ReleaseZipException('Entry ${e.name} is larger than $maxBytes bytes');
    }
    final b = BytesBuilder(copy: false);
    await for (final c in readEntry(e)) {
      b.add(c);
    }
    return b.takeBytes();
  }
}
