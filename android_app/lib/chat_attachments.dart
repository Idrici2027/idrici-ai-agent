import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

/// حدود المرفقات في التطبيق؛ تطابق حدود الخادم (backend/app/attachments.py).
abstract final class ChatAttachmentLimits {
  static const int maxFiles = 5;
  static const int maxFileBytes = 100 * 1024 * 1024;
  static const int maxTotalBytes = 100 * 1024 * 1024;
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

  /// المحتوى base64 للإرسال. يرمي إن تعذّرت القراءة (ملف حُذف مثلاً).
  /// مصدر القراءة المتدفق؛ لا يحمّل الملفات الكبيرة كاملة في ذاكرة الهاتف.
  Stream<List<int>> openRead() {
    if (bytes != null) return Stream<List<int>>.value(bytes!);
    if (path.isEmpty) {
      throw StateError('لا يوجد مسار صالح لقراءة الملف: $name');
    }
    return File(path).openRead(0, size);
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

/// يفتح منتقي الملفات الأصلي في Android ويعيد ما صلح للإرفاق فقط، مع مراعاة
/// ما اختير سابقاً [current] (العدد والحجم الكلي والتكرار).
Future<AttachmentPickResult> pickAttachments(
  AttachmentSource source,
  List<PendingAttachment> current,
) async {
  FilePickerResult? picked;

  switch (source) {
    case AttachmentSource.image:
      picked = await FilePicker.platform
          .pickFiles(type: FileType.image, allowMultiple: true, withData: true);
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
      picked = await FilePicker.platform
          .pickFiles(type: FileType.any, allowMultiple: true, withData: false);
      break;
  }

  if (picked == null) return const AttachmentPickResult([], []);

  final accepted = <PendingAttachment>[];
  final rejected = <String>[];
  var total = current.fold<int>(0, (sum, a) => sum + a.size);
  var count = current.length;

  for (final file in picked.files) {
    final path = file.path ?? '';
    final bytes = file.bytes;
    if ((path.isEmpty && (bytes == null || bytes.isEmpty))) {
      rejected.add('«${file.name}»: تعذّر الوصول إلى الملف');
      continue;
    }
    if ((path.isNotEmpty && current.any((a) => a.path == path)) ||
        (path.isNotEmpty && accepted.any((a) => a.path == path))) {
      continue;
    }
    if (count >= ChatAttachmentLimits.maxFiles) {
      rejected.add('الحدّ الأقصى ${ChatAttachmentLimits.maxFiles} مرفقات');
      break;
    }
    final size = bytes?.length ?? file.size;
    if (size <= 0) {
      rejected.add('«${file.name}»: الملف فارغ');
      continue;
    }
    if (size > ChatAttachmentLimits.maxFileBytes) {
      rejected.add(
        '«${file.name}»: أكبر من ${formatBytes(ChatAttachmentLimits.maxFileBytes)}',
      );
      continue;
    }
    if (total + size > ChatAttachmentLimits.maxTotalBytes) {
      rejected.add(
        '«${file.name}»: يتجاوز الحجم الكلي '
        '${formatBytes(ChatAttachmentLimits.maxTotalBytes)}',
      );
      continue;
    }
    total += size;
    count += 1;
    accepted.add(
      PendingAttachment(
        name: file.name,
        path: path,
        // بعض منتقيات Android تعيد bytes دون مسار؛ لا نفقد الصورة المختارة.
        bytes: path.isEmpty ? bytes : null,
        size: size,
        kind: attachmentKindFor(file.name),
      ),
    );
  }

  return AttachmentPickResult(accepted, rejected);
}
