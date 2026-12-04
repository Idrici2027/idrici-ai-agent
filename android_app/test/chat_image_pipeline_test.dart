// اختبارات منطق الصور (لم تُشغَّل في بيئة التسليم: لا يوجد Flutter SDK).
// تشغيلها: cd android_app && flutter test test/chat_image_pipeline_test.dart
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/chat_api.dart';
import 'package:idrici_ai/chat_attachments.dart';
import 'package:idrici_ai/chat_image_store.dart';

void main() {
  test('magic bytes detection', () {
    expect(imageExtensionFromBytes([0xFF, 0xD8, 0xFF, 0xE0]), 'jpg');
    expect(
        imageExtensionFromBytes(
            [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]),
        'png');
    expect(imageExtensionFromBytes([1, 2, 3, 4]), isNull);
    expect(
        isHeifBytes([0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63]),
        isTrue);
  });

  test('name gets extension from content', () {
    expect(nameWithImageExtension('photo', 'jpg'), 'photo.jpg');
    expect(nameWithImageExtension('a.png', 'png'), 'a.png');
  });

  test('marker stripping and key stability', () {
    expect(ChatImageStore.stripAttachmentMarker('hi\n[مرفقات: a.jpg]'), 'hi');
    expect(ChatImageStore.messageKey('hi\n📎 a.jpg'),
        ChatImageStore.messageKey('hi'));
  });

  test('store roundtrip decorates the matching user message only', () async {
    final tmp = await Directory.systemTemp.createTemp('imgstore');
    ChatImageStore.debugDirectory = tmp;
    final img = MessageImage('a.jpg', Uint8List.fromList([1, 2, 3]));
    expect(await ChatImageStore.save('c1', 'hello', [img]), isTrue);
    final out = await ChatImageStore.decorate('c1', [
      const ChatMessage('user', 'old'),
      const ChatMessage('user', 'hello\n[مرفقات: a.jpg]'),
    ]);
    expect(out[0].images, isEmpty);
    expect(out[1].images.length, 1);
    expect(out[1].text, 'hello');
    await tmp.delete(recursive: true);
  });
}
