import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'chat_api.dart';
import 'chat_attachments.dart';

/// معاينات صور المستخدم المرسلة، محفوظة على هذا الهاتف فقط، لتظهر داخل فقاعة
/// الرسالة بعد إعادة فتح المحادثة.
///
/// - لا تُرسل إلى الخادم ولا تدخل نسخة المحادثات الاحتياطية؛ المحادثة نفسها
///   (نصاً وسجلاً) لا تتغير، فالرسائل القديمة تعمل كما كانت.
/// - الربط بين الرسالة وصورها بنص الرسالة (مُطبَّعاً) وترتيبها، لأن سجل
///   المحادثات الحالي نصّي (دور ومحتوى) ولا معرّف ثابت للرسالة فيه.
/// - كل العمليات آمنة: أي فشل في القراءة أو الكتابة يعني «لا معاينة» لا
///   انهيار ولا صورة وهمية.
abstract final class ChatImageStore {
  static const int thumbWidth = 480;

  /// صورة أصغر من هذا الحد تُحفظ كما هي دون إعادة ترميز.
  static const int keepSourceUnder = 150 * 1024;

  static const String dirName = 'chat_images';

  /// للاختبار فقط.
  static Directory? debugDirectory;

  // ---------------------------------------------------------------- مفاتيح

  /// يزيل أسطر المرفقات التي يضيفها التطبيق (📎) أو الخادم ([مرفقات: ...]).
  static String stripAttachmentMarker(String text) {
    final lines = text.split('\n');
    while (lines.isNotEmpty) {
      final last = lines.last.trim();
      if (last.startsWith('📎') || last.startsWith('[مرفقات:')) {
        lines.removeLast();
      } else {
        break;
      }
    }
    return lines.join('\n').trim();
  }

  static String messageKey(String text) {
    final normalized =
        stripAttachmentMarker(text).replaceAll(RegExp(r'\s+'), ' ').trim();
    return sha256.convert(utf8.encode(normalized)).toString().substring(0, 16);
  }

  static String _safeId(String id) =>
      id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  static Future<Directory> _dir() async {
    final base = debugDirectory ?? await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}$dirName');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static File _indexFile(Directory dir, String conversationId) => File(
      '${dir.path}${Platform.pathSeparator}${_safeId(conversationId)}.json');

  // ---------------------------------------------------------------- مصغّرات

  /// معاينة مصغّرة (PNG بعرض ≤ 480) من الصورة الأصلية، أو null إن لم تُفكّ.
  static Future<MessageImage?> makeThumbnail(
    String name,
    Uint8List bytes,
  ) async {
    if (bytes.isEmpty) return null;
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        try {
          if (bytes.length <= keepSourceUnder) {
            return MessageImage(name, bytes);
          }
          final codec = await descriptor.instantiateCodec(
            targetWidth: descriptor.width > thumbWidth ? thumbWidth : null,
          );
          try {
            final frame = await codec.getNextFrame();
            final data =
                await frame.image.toByteData(format: ui.ImageByteFormat.png);
            frame.image.dispose();
            if (data == null) return null;
            return MessageImage(name, data.buffer.asUint8List());
          } finally {
            codec.dispose();
          }
        } finally {
          descriptor.dispose();
        }
      } finally {
        buffer.dispose();
      }
    } catch (e) {
      AttachmentLog.add('thumb', '«$name» تعذّر فكّ الصورة: ${e.runtimeType}');
      return null;
    }
  }

  /// معاينات صور المرفقات لعرضها في الفقاعة. الصورة التي لا تُفكّ لا تُعرض
  /// (لا بديل وهمياً)، ويُسجَّل السبب.
  static Future<List<MessageImage>> previewsFor(
    List<PendingAttachment> attachments,
  ) async {
    final out = <MessageImage>[];
    for (final a in attachments) {
      if (!a.isImage) continue;
      final bytes = await a.readPreviewBytes();
      if (bytes == null) {
        AttachmentLog.add('thumb', '«${a.name}» لا بايتات للمعاينة');
        continue;
      }
      final thumb = await makeThumbnail(a.name, bytes);
      if (thumb != null) out.add(thumb);
    }
    return out;
  }

  // ---------------------------------------------------------------- حفظ

  static Future<List<Map<String, dynamic>>> _readIndex(
    Directory dir,
    String conversationId,
  ) async {
    try {
      final file = _indexFile(dir, conversationId);
      if (!await file.exists()) return [];
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return [];
      return decoded.whereType<Map<String, dynamic>>().toList();
    } catch (_) {
      return [];
    }
  }

  /// يحفظ معاينات رسالة أُرسلت بنجاح. true عند النجاح.
  static Future<bool> save(
    String conversationId,
    String text,
    List<MessageImage> images,
  ) async {
    if (conversationId.isEmpty || images.isEmpty) return false;
    try {
      final dir = await _dir();
      final entries = await _readIndex(dir, conversationId);
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final files = <String>[];
      final names = <String>[];
      for (var i = 0; i < images.length; i++) {
        final fileName = '${_safeId(conversationId)}_${stamp}_$i.img';
        await File('${dir.path}${Platform.pathSeparator}$fileName')
            .writeAsBytes(images[i].bytes, flush: true);
        files.add(fileName);
        names.add(images[i].name);
      }
      entries.add({'k': messageKey(text), 'f': files, 'n': names});
      await _indexFile(dir, conversationId)
          .writeAsString(jsonEncode(entries), flush: true);
      return true;
    } catch (e) {
      AttachmentLog.add('store', 'تعذّر حفظ المعاينات: ${e.runtimeType}');
      return false;
    }
  }

  // ---------------------------------------------------------------- استرجاع

  /// يُرجع الرسائل نفسها مع إلحاق معاينات الصور بمن أُرسلت معها. الرسائل بلا
  /// صور محفوظة (ومنها كل الرسائل القديمة) تعود كما هي دون أي تغيير.
  static Future<List<ChatMessage>> decorate(
    String conversationId,
    List<ChatMessage> messages,
  ) async {
    try {
      final dir = await _dir();
      final entries = await _readIndex(dir, conversationId);
      if (entries.isEmpty) return messages;

      final used = List<bool>.filled(entries.length, false);
      final out = <ChatMessage>[];
      for (final m in messages) {
        if (m.role != 'user' || m.images.isNotEmpty) {
          out.add(m);
          continue;
        }
        final key = messageKey(m.text);
        var found = -1;
        for (var i = 0; i < entries.length; i++) {
          if (!used[i] && entries[i]['k'] == key) {
            found = i;
            break;
          }
        }
        if (found < 0) {
          out.add(m);
          continue;
        }
        used[found] = true;
        final images = await _load(dir, entries[found]);
        if (images.isEmpty) {
          out.add(m);
        } else {
          out.add(m.withImages(images, text: stripAttachmentMarker(m.text)));
        }
      }
      return out;
    } catch (e) {
      AttachmentLog.add('store', 'تعذّر استرجاع المعاينات: ${e.runtimeType}');
      return messages;
    }
  }

  static Future<List<MessageImage>> _load(
    Directory dir,
    Map<String, dynamic> entry,
  ) async {
    final files = entry['f'];
    final names = entry['n'];
    if (files is! List) return const [];
    final out = <MessageImage>[];
    for (var i = 0; i < files.length; i++) {
      try {
        final name = files[i].toString();
        // لا مسارات: اسم ملف مباشر داخل المجلد فقط.
        if (name.contains('/') || name.contains('\\') || name.contains('..')) {
          continue;
        }
        final file = File('${dir.path}${Platform.pathSeparator}$name');
        if (!await file.exists()) continue;
        final label = names is List && i < names.length
            ? names[i].toString()
            : 'image';
        out.add(MessageImage(label, await file.readAsBytes()));
      } catch (_) {
        continue;
      }
    }
    return out;
  }

  /// يحذف معاينات محادثة (عند حذفها) حتى لا تبقى صورها على الهاتف.
  static Future<void> deleteConversation(String conversationId) async {
    try {
      final dir = await _dir();
      final entries = await _readIndex(dir, conversationId);
      for (final entry in entries) {
        final files = entry['f'];
        if (files is! List) continue;
        for (final f in files) {
          final name = f.toString();
          if (name.contains('/') || name.contains('\\')) continue;
          final file = File('${dir.path}${Platform.pathSeparator}$name');
          if (await file.exists()) await file.delete();
        }
      }
      final index = _indexFile(dir, conversationId);
      if (await index.exists()) await index.delete();
    } catch (e) {
      AttachmentLog.add('store', 'تعذّر حذف المعاينات: ${e.runtimeType}');
    }
  }
}
