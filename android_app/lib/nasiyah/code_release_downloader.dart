import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../saf/saf_models.dart';
import '../saf/saf_service.dart';

/// C8 — تنزيل ZIP آخر إصدار GitHub مستقر من مستودع Idrici AI وحفظه عبر SAF.
/// يعيد استخدام حزمة http و[SafService] الموجودتين.

const String nasiyahRepoOwner = 'Idrici2027';
const String nasiyahRepoName = 'idrici-ai-agent';
const String nasiyahReleasesUrl =
    'https://api.github.com/repos/$nasiyahRepoOwner/$nasiyahRepoName/releases?per_page=30';
const String _zipballPrefix =
    'https://api.github.com/repos/$nasiyahRepoOwner/$nasiyahRepoName/zipball/';

class StableRelease {
  const StableRelease({required this.tag, required this.zipUrl});
  final String tag;
  final String zipUrl;
}

/// [noDevelopment] (C58): التحليل اكتمل لكن لا يوجد نقص له تطوير آمن قابل للتطبيق.
enum NasiyahLoadStatus { success, noStableRelease, cancelled, failed, noDevelopment }

/// نوع ملف ناتج عن «حدّثني لهذا الكود» (C58).
enum NasiyahOutputKind { zip, markdown }

/// ملف ناتج محفوظ داخل التطبيق (في مجلد outputs/ لنسخة العمل) يستطيع المستخدم
/// حفظه إلى الهاتف عبر SAF.
class NasiyahOutputFile {
  const NasiyahOutputFile({
    required this.kind,
    required this.fileName,
    required this.path,
    required this.sizeBytes,
  });
  final NasiyahOutputKind kind;
  final String fileName;
  final String path;
  final int sizeBytes;

  /// نوع MIME عند الحفظ عبر SAF (يمنع إلحاق امتداد خاطئ باسم الملف).
  String get mimeType =>
      kind == NasiyahOutputKind.zip ? 'application/zip' : 'text/markdown';
}

class NasiyahLoadOutcome {
  const NasiyahLoadOutcome(this.status, this.message,
      {this.tag,
      this.savedTo,
      this.artifacts = const [],
      this.warnings = const [],
      this.skippedStages = const []});
  final NasiyahLoadStatus status;
  final String message;
  final String? tag;
  final String? savedTo;

  /// C58: ملفات ناتجة (ZIP النسخة الجديدة وتقرير MD)؛ فارغة في كل مسار آخر.
  final List<NasiyahOutputFile> artifacts;

  /// تنبيهات صادقة تُعرض مع النتيجة (مثل: الاختبارات لم تُنفَّذ لعدم توفر أداتها).
  final List<String> warnings;

  /// معرّفات مراحل لم تُنفَّذ فعلاً (مثل `test`) فلا تُعرض بعلامة نجاح.
  final List<String> skippedStages;
  bool get isSuccess => status == NasiyahLoadStatus.success;
}

class NasiyahProgress {
  const NasiyahProgress(this.label,
      {this.received = 0, this.total, this.stageFraction, this.stage});
  final String label;
  final int received;
  final int? total;
  /// نسبة مرحلة/عملية موثوقة يحددها المنفذ بعد إتمام خطوات ملموسة.
  final double? stageFraction;

  /// معرّف مرحلة التطوير الجارية: analysis | gaps | select | edit | test |
  /// verify | files (null خارج التطوير). تحدده الوحدة المنفذة لا الواجهة.
  final String? stage;

  /// تقدم نقل فعلي أو تقدم مراحل موثق؛ null عند تعذر قياسه.
  double? get fraction => stageFraction ??
      ((total != null && total! > 0) ? (received / total!).clamp(0.0, 1.0) : null);
}

/// يختار أول إصدار منشور (ليس مسودة ولا تجريبياً) من استجابة قائمة الإصدارات.
/// يعيد null إن لم يوجد. لا يخترع رابطاً: يقبل فقط zipball الرسمي للمستودع.
StableRelease? pickStableRelease(Object? decoded) {
  if (decoded is! List) return null;
  for (final item in decoded) {
    if (item is! Map) continue;
    if (item['draft'] != false || item['prerelease'] != false) continue;
    final tag = item['tag_name'];
    final zip = item['zipball_url'];
    if (tag is! String || tag.isEmpty) continue;
    if (zip is! String || !zip.startsWith(_zipballPrefix)) continue;
    return StableRelease(tag: tag, zipUrl: zip);
  }
  return null;
}

/// فحص سلامة ZIP: توقيع PK المحلي + سجل نهاية الدليل المركزي + اتساع الدليل.
bool isValidZipFile(File file) {
  RandomAccessFile? raf;
  try {
    final length = file.lengthSync();
    if (length < 22) return false;
    raf = file.openSync();
    final head = raf.readSync(4);
    if (head.length < 4 ||
        head[0] != 0x50 || head[1] != 0x4B || head[2] != 0x03 || head[3] != 0x04) {
      return false;
    }
    final tailLen = length < 66000 ? length : 66000;
    raf.setPositionSync(length - tailLen);
    final tail = Uint8List.fromList(raf.readSync(tailLen));
    for (var i = tail.length - 22; i >= 0; i--) {
      if (tail[i] == 0x50 && tail[i + 1] == 0x4B &&
          tail[i + 2] == 0x05 && tail[i + 3] == 0x06) {
        final bd = ByteData.sublistView(tail);
        final entries = bd.getUint16(i + 10, Endian.little);
        final cdSize = bd.getUint32(i + 12, Endian.little);
        final cdOffset = bd.getUint32(i + 16, Endian.little);
        final eocdPos = length - tailLen + i;
        if (entries == 0 || cdOffset + cdSize > eocdPos) return false;
        raf.setPositionSync(cdOffset);
        final cd = raf.readSync(4);
        return cd.length == 4 &&
            cd[0] == 0x50 && cd[1] == 0x4B && cd[2] == 0x01 && cd[3] == 0x02;
      }
    }
    return false;
  } catch (_) {
    return false;
  } finally {
    raf?.closeSync();
  }
}

class NasiyahCodeLoader {
  NasiyahCodeLoader({
    http.Client? client,
    SafService? saf,
    Future<Directory> Function()? tempDirectory,
  })  : _client = client ?? http.Client(),
        _saf = saf ?? SafService(),
        _tempDirectory = tempDirectory ?? (() async => Directory.systemTemp);

  final http.Client _client;
  final SafService _saf;
  final Future<Directory> Function() _tempDirectory;

  static const _headers = {
    'Accept': 'application/vnd.github+json',
    'User-Agent': 'idrici-ai-android',
  };

  Future<NasiyahLoadOutcome> loadPreviousCode(
      void Function(NasiyahProgress) onProgress) async {
    File? temp;
    try {
      onProgress(const NasiyahProgress('جارٍ البحث عن آخر إصدار مستقر…'));
      final listing = await _client
          .get(Uri.parse(nasiyahReleasesUrl), headers: _headers)
          .timeout(const Duration(seconds: 30));
      if (listing.statusCode != 200) {
        return NasiyahLoadOutcome(NasiyahLoadStatus.failed,
            'تعذّر جلب قائمة الإصدارات (رمز الاستجابة ${listing.statusCode}).');
      }
      final Object? decoded;
      try {
        decoded = jsonDecode(utf8.decode(listing.bodyBytes));
      } catch (_) {
        return const NasiyahLoadOutcome(
            NasiyahLoadStatus.failed, 'استجابة GitHub غير مفهومة.');
      }
      final release = pickStableRelease(decoded);
      if (release == null) {
        return const NasiyahLoadOutcome(NasiyahLoadStatus.noStableRelease,
            'لا يوجد إصدار مستقر منشور في مستودع Idrici AI على GitHub، لذلك لم يُنزَّل أي ملف.');
      }

      final dir = await _tempDirectory();
      final fileName = _safeName(release.tag);
      temp = File('${dir.path}/$fileName');
      final err = await _download(release, temp, onProgress);
      if (err != null) {
        return NasiyahLoadOutcome(NasiyahLoadStatus.failed, err,
            tag: release.tag);
      }
      onProgress(NasiyahProgress('جارٍ التحقق من ملف ZIP…',
          received: 1, total: 1));
      if (!isValidZipFile(temp)) {
        return NasiyahLoadOutcome(NasiyahLoadStatus.failed,
            'الملف المنزَّل ليس ZIP صالحاً ولم يُحفظ.',
            tag: release.tag);
      }

      onProgress(const NasiyahProgress('اختر المجلد الذي سيُحفظ فيه الملف…'));
      final pick = await _saf.selectFolder();
      if (pick.state == SafStorageState.cancelled) {
        return NasiyahLoadOutcome(NasiyahLoadStatus.cancelled,
            'أُلغي اختيار المجلد؛ لم يُحفظ الملف.',
            tag: release.tag);
      }
      if (pick.state != SafStorageState.selected || pick.uri == null) {
        return NasiyahLoadOutcome(
            NasiyahLoadStatus.failed, 'تعذّر اختيار المجلد: ${pick.message}',
            tag: release.tag);
      }
      onProgress(const NasiyahProgress('جارٍ حفظ الملف في المجلد…'));
      final w = await _saf.writeFile(pick.uri!, fileName, temp.path);
      if (!w.ok) {
        return NasiyahLoadOutcome(
            NasiyahLoadStatus.failed, 'تعذّر حفظ الملف: ${w.message}',
            tag: release.tag);
      }
      return NasiyahLoadOutcome(NasiyahLoadStatus.success,
          'تم تنزيل الإصدار ${release.tag} والتحقق منه وحفظه باسم $fileName.',
          tag: release.tag, savedTo: w.uri);
    } on TimeoutException {
      return const NasiyahLoadOutcome(
          NasiyahLoadStatus.failed, 'انتهت مهلة الاتصال بـ GitHub.');
    } on SocketException {
      return const NasiyahLoadOutcome(
          NasiyahLoadStatus.failed, 'لا يوجد اتصال بالإنترنت.');
    } on http.ClientException catch (e) {
      return NasiyahLoadOutcome(
          NasiyahLoadStatus.failed, 'خطأ في الشبكة: ${e.message}');
    } catch (e) {
      return NasiyahLoadOutcome(NasiyahLoadStatus.failed, 'خطأ غير متوقع: $e');
    } finally {
      try {
        if (temp != null && temp.existsSync()) temp.deleteSync();
      } catch (_) {}
    }
  }

  /// يعيد null عند النجاح أو نص الخطأ.
  Future<String?> _download(StableRelease r, File out,
      void Function(NasiyahProgress) onProgress) async {
    final req = http.Request('GET', Uri.parse(r.zipUrl))
      ..headers.addAll(_headers);
    final resp = await _client.send(req).timeout(const Duration(seconds: 30));
    if (resp.statusCode != 200) {
      return 'فشل التنزيل (رمز الاستجابة ${resp.statusCode}).';
    }
    final total = resp.contentLength;
    var received = 0;
    final sink = out.openWrite();
    try {
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        received += chunk.length;
        onProgress(NasiyahProgress('جارٍ تنزيل ${r.tag}…',
            received: received, total: total));
      }
    } finally {
      await sink.close();
    }
    if (received == 0) return 'الاستجابة فارغة.';
    if (total != null && total > 0 && received != total) {
      return 'التنزيل غير مكتمل ($received من $total بايت).';
    }
    return null;
  }

  static String _safeName(String tag) =>
      'idrici-ai-agent-${tag.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}.zip';
}
