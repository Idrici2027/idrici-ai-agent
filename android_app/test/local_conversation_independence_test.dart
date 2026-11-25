import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/chat_api.dart';
import 'package:idrici_ai/local_backup.dart';
import 'package:idrici_ai/local_conversation_ids.dart';

// اختبارات C5: استقلال المحادثة المحلية عن الإنترنت والخادم.
// الحالة: مكتوبة ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK).

/// خادم وهمي: يسجّل ما يُرسل إليه، ويمكن جعله «منقطعاً».
class _FakeApi extends ChatApi {
  _FakeApi({this.online = true});

  bool online;
  final List<String> serverIds = [];
  Map<String, dynamic> backupData = {};
  final List<Map<String, dynamic>> restored = [];

  void _gate() {
    if (!online) {
      throw ChatApiException('تعذر الاتصال بالخادم', offline: true);
    }
  }

  @override
  Future<List<SavedConversation>> listConversations() async {
    _gate();
    return [for (final id in serverIds) SavedConversation(id: id, title: id)];
  }

  @override
  Future<Map<String, dynamic>> backup({
    double? since,
    bool includeConversations = true,
  }) async {
    _gate();
    return backupData;
  }

  @override
  Future<Map<String, dynamic>> restore(Map<String, dynamic> data) async {
    _gate();
    final convs = data['conversations'];
    if (convs is List) {
      for (final c in convs) {
        final m = Map<String, dynamic>.from(c as Map);
        restored.add(jsonDecode(jsonEncode(m)) as Map<String, dynamic>);
        serverIds.add(m['id'].toString());
      }
    }
    return {};
  }
}

Future<LocalBackup> _open(Directory dir) async {
  final b = LocalBackup(
    baseDirectory: () async => dir,
    uploadConsent: () async => true, // C5B3
  );
  await b.load();
  return b;
}

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('c5_conv_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('المعرّف المحلي', () {
    test('الشكل يقبله الخادم ويُعرَف محلياً', () {
      final id = LocalConversationId.generate();
      expect(id.length, 36);
      expect(id.startsWith('loc-'), isTrue);
      expect(LocalConversationId.isLocal(id), isTrue);
      expect(LocalConversationId.isServerSafe(id), isTrue);
      expect(RegExp(r'^loc-[0-9a-f]{32}$').hasMatch(id), isTrue);
    });

    test('معرّفات مختلفة، وبذرة ثابتة تعطي نتيجة ثابتة', () {
      final ids = {for (var i = 0; i < 200; i++) LocalConversationId.generate()};
      expect(ids.length, 200);
      expect(LocalConversationId.generate(random: Random(7)),
          LocalConversationId.generate(random: Random(7)));
    });

    test('معرّف الخادم ليس محلياً، وغير الصالح مرفوض', () {
      expect(LocalConversationId.isLocal('a1b2c3d4e5f6'), isFalse);
      expect(LocalConversationId.isServerSafe('a b'), isFalse);
      expect(LocalConversationId.isServerSafe(''), isFalse);
      expect(LocalConversationId.isServerSafe('x' * 65), isFalse);
    });
  });

  group('تصنيف فشل الخادم', () {
    test('الانقطاع والمهلة و5xx = غير متاح', () {
      expect(
          ChatApi.isServerUnreachable(ChatApiException('x', offline: true)),
          isTrue);
      expect(
          ChatApi.isServerUnreachable(ChatApiException('x', statusCode: 503)),
          isTrue);
      expect(
          ChatApi.isServerUnreachable(ChatApiException('x', statusCode: 502)),
          isTrue);
    });

    test('رفض الخادم نفسه ليس انقطاعاً', () {
      expect(
          ChatApi.isServerUnreachable(ChatApiException('x', statusCode: 401)),
          isFalse);
      expect(
          ChatApi.isServerUnreachable(ChatApiException('x', statusCode: 422)),
          isFalse);
      expect(ChatApi.isServerUnreachable(StateError('x')), isFalse);
      expect(
          ChatApi.isServerUnreachable(
              ChatApiException('Conversation not found', statusCode: 404)),
          isFalse);
    });
  });

  group('رسالة معلّقة محلياً', () {
    test('محادثة جديدة بمعرّف محلي تُحفظ وتظهر بلا إنترنت', () async {
      final b = await _open(dir);
      final id = LocalConversationId.generate();

      expect(await b.recordPending(id, 'مرحبا'), isTrue);

      expect(b.has(id), isTrue);
      expect(b.hasPending(id), isTrue);
      final list = b.conversations();
      expect(list.length, 1);
      expect(list.first.id, id);
      expect(list.first.title, 'مرحبا');
      expect(list.first.messageCount, 1);

      final details = b.details(id)!;
      expect(details.messages.single.role, 'user');
      expect(details.messages.single.text, 'مرحبا');
      expect(details.messages.single.isPending, isTrue);
    });

    test('تبقى بعد إعادة تشغيل التطبيق', () async {
      final b = await _open(dir);
      final id = LocalConversationId.generate();
      await b.recordPending(id, 'سؤال');
      await b.flush();

      final again = await _open(dir);
      expect(again.hasPending(id), isTrue);
      expect(again.details(id)!.messages.single.text, 'سؤال');
    });

    test('نص فارغ أو معرّف فارغ لا يُحفظ', () async {
      final b = await _open(dir);
      expect(await b.recordPending('', 'x'), isFalse);
      expect(await b.recordPending('loc-1', '   '), isFalse);
      expect(b.conversations(), isEmpty);
    });

    test('المحادثة تستمر: معلّقة ثم دور ناجح بالترتيب', () async {
      final b = await _open(dir);
      final id = LocalConversationId.generate();
      await b.recordPending(id, 'الأولى');
      b.recordTurn(id, 'الثانية', 'ردّ');
      await b.flush();

      final texts = b.details(id)!.messages.map((m) => m.text).toList();
      expect(texts, ['الأولى', 'الثانية', 'ردّ']);
      expect(b.details(id)!.messages.first.isPending, isTrue);
      expect(b.details(id)!.messages[1].isPending, isFalse);
    });

    test('نسخة قديمة بلا علامة معلّقة تُحمَّل كما كانت', () async {
      File('${dir.path}/idrici_backup.json').writeAsStringSync(jsonEncode({
        'version': 1,
        'synced_at': 5,
        'conversations': {
          'old1': {
            'id': 'old1',
            'title': 'قديمة',
            'created': 1,
            'updated': 2,
            'messages': [
              {'role': 'user', 'content': 'س', 'created': 1},
              {'role': 'assistant', 'content': 'ج', 'created': 2},
            ],
          },
        },
        'memories': [],
        'experiences': [],
        'skills': [],
      }));

      final b = await _open(dir);
      expect(b.hasPending('old1'), isFalse);
      final d = b.details('old1')!;
      expect(d.messages.length, 2);
      expect(d.messages.every((m) => !m.isPending), isTrue);
    });

    test('المحادثات القديمة لا تتأثر بحفظ رسالة معلّقة في غيرها', () async {
      final b = await _open(dir);
      b.recordTurn('s1', 'سؤال', 'جواب');
      await b.recordPending(LocalConversationId.generate(), 'جديدة');
      await b.flush();

      expect(b.conversations().length, 2);
      expect(b.details('s1')!.messages.length, 2);
      expect(b.hasPending('s1'), isFalse);
    });
  });

  group('المزامنة عند عودة الخادم', () {
    test('restoreMissing ترفع المحلية بمعرّفها وبلا علامة معلّقة', () async {
      final b = await _open(dir);
      final id = LocalConversationId.generate();
      await b.recordPending(id, 'رسالة بلا إنترنت');

      final api = _FakeApi();
      await b.restoreMissing(api);

      expect(api.restored.length, 1);
      expect(api.restored.single['id'], id);
      final msgs = api.restored.single['messages'] as List;
      expect(msgs.single['content'], 'رسالة بلا إنترنت');
      expect(msgs.single.containsKey('pending'), isFalse);
      expect(b.hasPending(id), isFalse);
    });

    test('لا تُرفع ثانية محادثة صارت على الخادم', () async {
      final b = await _open(dir);
      final id = LocalConversationId.generate();
      await b.recordPending(id, 'س');

      final api = _FakeApi();
      await b.restoreMissing(api);
      await b.restoreMissing(api);

      expect(api.restored.length, 1);
    });

    test('الخادم المنقطع لا يمسّ النسخة المحلية ولا يرمي غير الاتصال', () async {
      final b = await _open(dir);
      final id = LocalConversationId.generate();
      await b.recordPending(id, 'س');

      final api = _FakeApi(online: false);
      await expectLater(b.restoreMissing(api),
          throwsA(isA<ChatApiException>()));

      expect(b.hasPending(id), isTrue);
      expect(b.details(id)!.messages.single.text, 'س');
    });

    test('pull لا تُضيّع الرسالة المعلّقة حين تحلّ نسخة الخادم', () async {
      final b = await _open(dir);
      b.recordTurn('s1', 'قديم', 'ردّ قديم');
      await b.recordPending('s1', 'بلا إنترنت');

      final api = _FakeApi()
        ..backupData = {
          'conversations': [
            {
              'id': 's1',
              'title': 'قديم',
              'created': 1.0,
              'updated': 2.0,
              'messages': [
                {'role': 'user', 'content': 'قديم', 'created': 1.0},
                {'role': 'assistant', 'content': 'ردّ قديم', 'created': 1.5},
              ],
            },
          ],
          'server_time': 100.0,
        };
      await b.pull(api);

      final texts = b.details('s1')!.messages.map((m) => m.text).toList();
      expect(texts, ['قديم', 'ردّ قديم', 'بلا إنترنت']);
      expect(b.hasPending('s1'), isTrue);
    });

    test('pull: ما وصل الخادم فعلاً لا يبقى معلّقاً ولا يتكرر', () async {
      final b = await _open(dir);
      await b.recordPending('s1', 'وصلت');

      final api = _FakeApi()
        ..backupData = {
          'conversations': [
            {
              'id': 's1',
              'title': 't',
              'created': 1.0,
              'updated': 2.0,
              'messages': [
                {'role': 'user', 'content': 'وصلت', 'created': 1.0},
                {'role': 'assistant', 'content': 'ردّ', 'created': 2.0},
              ],
            },
          ],
          'server_time': 100.0,
        };
      await b.pull(api);

      final d = b.details('s1')!;
      expect(d.messages.length, 2);
      expect(b.hasPending('s1'), isFalse);
    });

    test('restoreConversation (استرداد بعد فقد الخادم) تُنظّف العلامة', () async {
      final b = await _open(dir);
      b.recordTurn('s1', 'س', 'ج');
      await b.recordPending('s1', 'معلّقة');

      final api = _FakeApi();
      expect(await b.restoreConversation(api, 's1'), isTrue);

      final msgs = api.restored.single['messages'] as List;
      expect(msgs.length, 3);
      expect(msgs.every((m) => !(m as Map).containsKey('pending')), isTrue);
      expect(b.hasPending('s1'), isFalse);
      expect(await b.restoreConversation(api, 'unknown'), isFalse);
    });
  });

  group('الإرسال لا يحمل المعلّق', () {
    test('ChatMessage المعلّقة افتراضياً false', () {
      expect(const ChatMessage('user', 'x').isPending, isFalse);
      expect(const ChatMessage('user', 'x', isPending: true).isPending, isTrue);
    });
  });
}
