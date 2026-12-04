import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

/// حدود المرفقات في التطبيق؛ تطابق حدود الخادم (backend/app/attachments.py).
abstract final class ChatAttachmentLimits {
  static const int maxFiles = 5;
  static const int maxFileBytes = 100 * 1024 * 1024;
  static const int maxTotalBytes = 100 * 1024 * 1024;

  /// يطابق MAX_IMAGES في الخادم (backend/app/attachments.py).
  static const int maxImages = 4;

  /// أكبر صورة نُبقيها كاملة في الذاكرة للمعاينة والإرسال؛ الأكبر تُقرأ من
  /// ملفها عند الحاجة فقط.
  static const int maxInMemoryImageBytes = 20 * 1024 * 1024;
}

/// سجل أخطاء المرفقات على الهاتف (آخر ٥٠ حدثاً) لتشخيص الاختيار والقراءة
/// والرفع. لا يحوي محتوى الملفات، بل المرحلة والاسم ونوع الخطأ فقط.
abstract final class AttachmentLog {
  static const int _max = 50;
  static final List<String> _entries = <String>[];

  static List<String> get entries => List<String>.unmodifiable(_entries);

  static void add(String stage, String message) {
    final line = '${DateTime.now().toIso8601String()} [$stage] $message';
    _entries.add(line);
    if (_entries.length > _max) _entries.removeAt(0);
    debugPrint('ATTACHMENT $line');
  }
}

/// صورة معروضة داخل فقاعة رسالة (معاينة مصغّرة، لا الأصل).
class MessageImage {
  const MessageImage(this.name, this.bytes);

  final String name;
  final Uint8List bytes;
}

bool _startsWith(List<int> b, List<int> sig, [int offset = 0]) {
  if (b.length < offset + sig.length) return false;
  for (var i = 0; i < sig.length; i++) {
    if (b[offset + i] != sig[i]) return false;
  }
  return true;
}

/// امتداد الصورة من محتواها الفعلي (أول البايتات)، أو null إن لم تكن صورة
/// معروفة. لا يعتمد على الاسم: بعض عناوين Android لا تحمل امتداداً.
String? imageExtensionFromBytes(List<int> b) {
  if (_startsWith(b, const [0xFF, 0xD8, 0xFF])) return 'jpg';
  if (_startsWith(b, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
    return 'png';
  }
  if (_startsWith(b, const [0x47, 0x49, 0x46, 0x38])) return 'gif';
  if (_startsWith(b, const [0x52, 0x49, 0x46, 0x46]) &&
      _startsWith(b, const [0x57, 0x45, 0x42, 0x50], 8)) {
    return 'webp';
  }
  if (_startsWith(b, const [0x42, 0x4D])) return 'bmp';
  return null;
}

/// HEIC/HEIF: يلتقطها بعض الهواتف لكن الخادم لا يفكّها.
bool isHeifBytes(List<int> b) {
  if (!_startsWith(b, const [0x66, 0x74, 0x79, 0x70], 4)) return false; // ftyp
  const brands = <String>{
    'heic', 'heix', 'hevc', 'hevx', 'mif1', 'msf1', 'heim', 'heis',
  };
  if (b.length < 12) return false;
  return brands.contains(String.fromCharCodes(b.sublist(8, 12)));
}

/// اسم صالح للخادم: إن غاب امتداد الصورة يُضاف من المحتوى الفعلي.
String nameWithImageExtension(String name, String ext) {
  final dot = name.lastIndexOf('.');
  final current = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  if (_imageExts.contains(current)) return name;
  return '${name.isEmpty ? 'image' : name}.$ext';
}

enum AttachmentKind { image, video, pdf, document, archive, other }

/// من أين يختار المستخدم (يحدد مرشّح منتقي الملفات الأصلي في Android).
enum AttachmentSource { image, video, pdf, document, archive, any }

const Set<String> _imageExts = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'};
const Set<String> _videoExts = {'mp4', 'mov', 'mkv', 'webm', '3gp', 'avi', 'm4v'};
const Set<String> _docExts = {
  'txt', 'md', 'csv', 'json', 'docx', 'xml', 'html', 'log', 'yaml', 'yml',
};

AttachmentKind attachmentKindFor(String name) {
  final dot = name.lastIndexOf('.');
  final ext = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
  if (_imageExts.contains(ext)) return AttachmentKind.image;
  if (_videoExts.contains(ext)) return AttachmentKind.video;
  if (ext == 'pdf') return AttachmentKind.pdf;
  if (ext == 'zip') return AttachmentKind.archive;
  if (_docExts.contains(ext)) return AttachmentKind.document;
  return AttachmentKind.other;
}

String formatBytes(int bytes) {
  if (bytes < 1024 * 1024) return '${(bytes / 1024).ceil()}KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';
}

/// مرفق مختار لم يُرسل بعد. لا يُقرأ محتواه إلا لحظة الإرسال.
class PendingAttachment {
  const PendingAttachment({
    required this.name,
    required this.path,
    this.bytes,
    required this.size,
    required this.kind,
  });

  final String name;
  final String path;
  final List<int>? bytes;
  final int size;
  final AttachmentKind kind;

  String get typeLabel {
    switch (kind) {
      case AttachmentKind.image:
        return 'صورة';
      case AttachmentKind.video:
        return 'فيديو';
      case AttachmentKind.pdf:
        return 'PDF';
      case AttachmentKind.document:
        return 'مستند';
      case AttachmentKind.archive:
        return 'ZIP';
      case AttachmentKind.other:
        return 'ملف';
    }
  }

  IconData get icon {
    switch (kind) {
      case AttachmentKind.image:
        return Icons.image_outlined;
      case AttachmentKind.video:
        return Icons.videocam_outlined;
      case AttachmentKind.pdf:
        return Icons.picture_as_pdf_outlined;
      case AttachmentKind.document:
        return Icons.description_outlined;
      case AttachmentKind.archive:
        return Icons.folder_zip_outlined;
      case AttachmentKind.other:
        return Icons.insert_drive_file_outlined;
    }
  }

  String get detail => '$typeLabel · ${formatBytes(size)}';

  bool get isImage => kind == AttachmentKind.image;

  /// بايتات الصورة إن كانت محفوظة في الذاكرة (للمعاينة)، وإلا null.
  Uint8List? get imageBytes {
    final b = bytes;
    if (b == null || b.isEmpty) return null;
    return b is Uint8List ? b : Uint8List.fromList(b);
  }

  /// بايتات الصورة للمعاينة: من الذاكرة أو من الملف. null إن تعذّرت القراءة
  /// أو كانت أكبر من حدّ الذاكرة (لا تُعرض صورة وهمية بدلها).
  Future<Uint8List?> readPreviewBytes() async {
    final mem = imageBytes;
    if (mem != null) return mem;
    if (path.isEmpty) return null;
    try {
      final file = File(path);
      if (await file.length() > ChatAttachmentLimits.maxInMemoryImageBytes) {
        return null;
      }
      return await file.readAsBytes();
    } catch (e) {
      AttachmentLog.add('preview', '«$name» ${e.runtimeType}');
      return null;
    }
  }

  /// الحجم الفعلي لحظة الإرسال (من الذاكرة أو من الملف الآن، لا القيمة التي
  /// أبلغها المنتقي): طول الطلب يُحسب منه، وأي فرق بينهما يفسد الرفع.
  /// يرمي إن فُقد الملف أو صار فارغاً.
  Future<int> resolveLength() async {
    final b = bytes;
    if (b != null) {
      if (b.isEmpty) throw StateError('الملف فارغ أو تعذّرت قراءته: $name');
      return b.length;
    }
    if (path.isEmpty) {
      throw StateError('لا يوجد مسار صالح لقراءة الملف: $name');
    }
    final file = File(path);
    if (!await file.exists()) {
      throw StateError('الملف لم يعد موجوداً على الهاتف: $name');
    }
    final n = await file.length();
    if (n <= 0) throw StateError('الملف فارغ أو تعذّرت قراءته: $name');
    return n;
  }

  /// المحتوى base64 للإرسال. يرمي إن تعذّرت القراءة (ملف حُذف مثلاً).
  /// مصدر القراءة المتدفق؛ لا يحمّل الملفات الكبيرة كاملة في ذاكرة الهاتف.
  Stream<List<int>> openRead() {
    if (bytes != null) return Stream<List<int>>.value(bytes!);
    if (path.isEmpty) {
      throw StateError('لا يوجد مسار صالح لقراءة الملف: $name');
    }
    return File(path).openRead();
  }

  /// يبقى متاحاً للملفات الصغيرة أو الاستعمالات القديمة فقط.
  Future<String> readBase64() async {
    if (bytes != null) {
      if (bytes!.isEmpty) throw StateError('الملف فارغ أو تعذّرت قراءته');
      return base64Encode(bytes!);
    }
    final data = await File(path).readAsBytes();
    if (data.isEmpty) throw StateError('الملف فارغ أو تعذّرت قراءته');
    return base64Encode(data);
  }
}

class AttachmentPickResult {
  const AttachmentPickResult(this.accepted, this.rejected);

  final List<PendingAttachment> accepted;

  /// أسباب رفض ملفات بعينها (حجم/عدد/تكرار) لتُعرض للمستخدم.
  final List<String> rejected;
}

/// يجمع بايتات ملف اختاره المنتقي بأي وسيلة أعادها Android: bytes مباشرة، أو
/// مساراً في ذاكرة التطبيق المؤقتة، أو تدفّقاً فقط (عنوان content:// بلا مسار).
/// يعيد null مع تسجيل السبب إن تعذّرت القراءة؛ لا يرمي.
Future<Uint8List?> _collectPickedBytes(PlatformFile file, int limit) async {
  final direct = file.bytes;
  if (direct != null && direct.isNotEmpty) return direct;

  final path = file.path;
  if (path != null && path.isNotEmpty) {
    try {
      final f = File(path);
      if (await f.exists() && await f.length() > 0) {
        if (await f.length() > limit) return null;
        return await f.readAsBytes();
      }
    } catch (e) {
      AttachmentLog.add('pick', '«${file.name}» قراءة المسار: ${e.runtimeType}');
    }
  }

  final stream = file.readStream;
  if (stream != null) {
    try {
      final builder = BytesBuilder(copy: false);
      await for (final chunk in stream) {
        builder.add(chunk);
        if (builder.length > limit) {
          AttachmentLog.add('pick', '«${file.name}» أكبر من حدّ القراءة');
          return null;
        }
      }
      if (builder.length > 0) return builder.takeBytes();
    } catch (e) {
      AttachmentLog.add('pick', '«${file.name}» قراءة التدفق: ${e.runtimeType}');
    }
  }
  AttachmentLog.add('pick', '«${file.name}» لا bytes ولا مسار ولا تدفق');
  return null;
}

/// يفتح منتقي الملفات الأصلي في Android ويعيد ما صلح للإرفاق فقط، مع مراعاة
/// ما اختير سابقاً [current] (العدد والحجم الكلي والتكرار).
Future<AttachmentPickResult> pickAttachments(
  AttachmentSource source,
  List<PendingAttachment> current,
) async {
  List<PlatformFile>? files;
  FilePickerResult? picked;

  switch (source) {
    case AttachmentSource.image:
      // منتقي الصور الأصلي أولاً: يعيد ملفات مقروءة فعلاً. إن فشل نعود إلى
      // file_picker بدل أن يضيع الاختيار.
      var usedFallback = false;
      try {
        final xfiles = await ImagePicker().pickMultiImage();
        final list = <PlatformFile>[];
        for (final x in xfiles) {
          final data = await x.readAsBytes();
          list.add(PlatformFile(
            name: x.name.isEmpty ? 'image' : x.name,
            size: data.length,
            path: x.path,
            bytes: data,
          ));
        }
        files = list;
      } catch (e) {
        AttachmentLog.add('pick', 'image_picker فشل (${e.runtimeType}): $e');
        usedFallback = true;
      }
      if (usedFallback) {
        picked = await FilePicker.platform.pickFiles(
          type: FileType.image,
          allowMultiple: true,
          withData: true,
        );
      }
      break;
    case AttachmentSource.video:
      picked = await FilePicker.platform
          .pickFiles(type: FileType.video, allowMultiple: true, withData: false);
      break;
    case AttachmentSource.pdf:
      picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
        allowMultiple: true,
        withData: false,
      );
      break;
    case AttachmentSource.document:
      picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: _docExts.toList(),
        allowMultiple: true,
        withData: false,
      );
      break;
    case AttachmentSource.archive:
      picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['zip'],
        allowMultiple: true,
        withData: false,
      );
      break;
    case AttachmentSource.any:
      picked = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: true,
        withData: false,
      );
      break;
  }

  files ??= picked?.files;
  if (files == null || files.isEmpty) {
    return const AttachmentPickResult([], []);
  }
  AttachmentLog.add('pick', 'اختير ${files.length} ملف/ملفات');

  final accepted = <PendingAttachment>[];
  final rejected = <String>[];
  var total = current.fold<int>(0, (sum, a) => sum + a.size);
  var count = current.length;
  var images = current.where((a) => a.isImage).length;

  for (final file in files) {
    final path = file.path ?? '';

    // ما اختير سابقاً (بالمسار، أو بالاسم والحجم إن لم يوجد مسار).
    bool sameAs(PendingAttachment a) => path.isNotEmpty
        ? a.path == path
        : (a.path.isEmpty && a.name == file.name && a.size == file.size);
    if (current.any(sameAs) || accepted.any(sameAs)) continue;

    if (count >= ChatAttachmentLimits.maxFiles) {
      rejected.add('الحدّ الأقصى ${ChatAttachmentLimits.maxFiles} مرفقات');
      break;
    }

    var name = file.name;
    var kind = attachmentKindFor(name);
    final fromImagePicker = source == AttachmentSource.image;

    List<int>? keepBytes;
    var size = file.size;

    if (fromImagePicker || kind == AttachmentKind.image) {
      // صورة: نقرأ المحتوى فعلاً ونتحقق أنه صورة سليمة، ونُبقيه للمعاينة.
      final data = await _collectPickedBytes(
        file,
        ChatAttachmentLimits.maxFileBytes,
      );
      if (data == null || data.isEmpty) {
        AttachmentLog.add('pick', '«$name» تعذّرت قراءة الصورة');
        rejected.add('«$name»: تعذّرت قراءة الصورة من الهاتف');
        continue;
      }
      if (isHeifBytes(data)) {
        rejected.add(
            '«$name»: صيغة HEIC/HEIF غير مدعومة؛ احفظها بصيغة JPEG أو PNG');
        continue;
      }
      final ext = imageExtensionFromBytes(data);
      if (ext == null) {
        AttachmentLog.add('pick', '«$name» ليست صورة سليمة (${data.length}B)');
        rejected.add('«$name»: الملف ليس صورة سليمة');
        continue;
      }
      if (images >= ChatAttachmentLimits.maxImages) {
        rejected.add('الحدّ الأقصى ${ChatAttachmentLimits.maxImages} صور '
            'في الرسالة الواحدة');
        continue;
      }
      name = nameWithImageExtension(name, ext);
      kind = AttachmentKind.image;
      size = data.length;
      // الصور المعقولة تبقى كاملة في الذاكرة (معاينة + إرسال بلا اعتماد على
      // مسار قد لا يكون قابلاً للقراءة لاحقاً).
      if (size <= ChatAttachmentLimits.maxInMemoryImageBytes) {
        keepBytes = data;
      } else if (path.isEmpty) {
        rejected.add('«$name»: أكبر من '
            '${formatBytes(ChatAttachmentLimits.maxInMemoryImageBytes)} '
            'ولا يتوفر مسار لقراءتها');
        continue;
      }
    } else {
      final bytes = file.bytes;
      if (path.isEmpty && (bytes == null || bytes.isEmpty)) {
        // لا مسار ولا bytes: نحاول التدفق (عنوان content:// فقط).
        final data = await _collectPickedBytes(
          file,
          ChatAttachmentLimits.maxInMemoryImageBytes,
        );
        if (data == null || data.isEmpty) {
          rejected.add('«$name»: تعذّر الوصول إلى الملف');
          continue;
        }
        keepBytes = data;
        size = data.length;
      } else {
        size = bytes?.length ?? file.size;
        if (path.isEmpty) keepBytes = bytes;
      }
    }

    if (size <= 0) {
      rejected.add('«$name»: الملف فارغ');
      continue;
    }
    if (size > ChatAttachmentLimits.maxFileBytes) {
      rejected.add(
        '«$name»: أكبر من ${formatBytes(ChatAttachmentLimits.maxFileBytes)}',
      );
      continue;
    }
    if (total + size > ChatAttachmentLimits.maxTotalBytes) {
      rejected.add(
        '«$name»: يتجاوز الحجم الكلي '
        '${formatBytes(ChatAttachmentLimits.maxTotalBytes)}',
      );
      continue;
    }
    total += size;
    count += 1;
    if (kind == AttachmentKind.image) images += 1;
    accepted.add(
      PendingAttachment(
        name: name,
        path: path,
        bytes: keepBytes,
        size: size,
        kind: kind,
      ),
    );
  }

  return AttachmentPickResult(accepted, rejected);
}
