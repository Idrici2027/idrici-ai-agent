import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/chat_api.dart';
import 'package:idrici_ai/local_backup.dart';

// اختبارات C5B1: معرّف ثابت فريد وحالة مزامنة مستقلة لكل رسالة معلّقة.
// الحالة: مكتوبة ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK).

/// خادم وهمي: يسجّل ما يُرسل إليه، ويمكن إفشال الرفع أو تعليقه.
class _FakeApi extends ChatApi {
  final List<String> serverIds = [];
  Map<String, dynamic> backupData = {};
  final List<Map<String, dynamic>> restored = [];
  bool failRestore = false;
  Completer<void>? restoreGate;

  @override
  Future<List<SavedConversation>> listConversations() async =>
      [for (final id in serverIds) SavedConversation(id: id, title: id)];

  @override
  Future<Map<String, dynamic>> backup({
    double? since,
    bool includeConversations = true,
  }) async =>
      backupData;

  @override
  Future<Map<String, dynamic>> restore(Map<String, dynamic> data) async {
    final gate = restoreGate;
    if (gate != null) await gate.future;
    if (failRestore) {
      throw ChatApiException('تعذر الاتصال بالخادم', offline: true);
    }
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

Future<LocalBackup> _open(Directory dir, {Random? idRandom}) async {
  final b = LocalBackup(
    baseDirectory: () async => dir,
    idRandom: idRandom,
    uploadConsent: () async => true, // C5B3: هذه الاختبارات بعد الموافقة
  );
  await b.load();
  return b;
}

Map<String, dynamic> _readFile(Directory dir) =>
    jsonDecode(File('${dir.path}/idrici_backup.json').readAsStringSync())
        as Map<String, dynamic>;

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('c5b1_pending_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('المعرّف الثابت الفريد', () {
    test('لكل رسالة معرّف msg- + 32 خانة وحالة معلّقة', () async {
      final b = await _open(dir);
      final saved = await b.recordPendingMessage('loc-1', 'مرحبا');

      expect(saved, isNotNull);
      expect(saved!.persisted, isTrue);
      expect(RegExp(r'^msg-[0-9a-f]{32}$').hasMatch(saved.localId), isTrue);
      final p = b.pendingMessages('loc-1').single;
      expect(p.localId, saved.localId);
      expect(p.text, 'مرحبا');
      expect(p.state, PendingSyncState.pending);
      expect(p.attempts, 0);
      expect(b.syncStateOf('loc-1', saved.localId), PendingSyncState.pending);
    });

    test('معرّفات مختلفة عبر المحادثات، حتى مع بذرة ثابتة', () async {
      final b = await _open(dir, idRandom: Random(7));
      final ids = <String>{};
      for (var i = 0; i < 100; i++) {
        final saved = await b.recordPendingMessage('c${i % 5}', 'نص');
        ids.add(saved!.localId);
      }
      expect(ids.length, 100);
    });

    test('المعرّف والحالة يبقيان بعد إعادة التشغيل', () async {
      final b = await _open(dir);
      final saved = await b.recordPendingMessage('loc-1', 'سؤال');
      await b.flush();

      final again = await _open(dir);
      final p = again.pendingMessages('loc-1').single;
      expect(p.localId, saved!.localId);
      expect(p.state, PendingSyncState.pending);
      expect(again.hasPending('loc-1'), isTrue);
    });

    test('localId مُمرَّر: إعادة المحاولة لا تكرّر الرسالة', () async {
      final b = await _open(dir);
      final first = await b.recordPendingMessage('c1', 'س', localId: 'my-1');
      final again = await b.recordPendingMessage('c1', 'س', localId: 'my-1');

      expect(first!.localId, 'my-1');
      expect(again!.localId, 'my-1');
      expect(b.pendingMessages('c1').length, 1);
    });

    test('معرّف موجود في محادثة أخرى أو شكله غير صالح يُرفض', () async {
      final b = await _open(dir);
      await b.recordPendingMessage('c1', 'س', localId: 'my-1');

      expect(await b.recordPendingMessage('c2', 'ص', localId: 'my-1'), isNull);
      expect(await b.recordPendingMessage('c2', 'ص', localId: 'a b'), isNull);
      expect(b.has('c2'), isFalse);
    });

    test('recordPending القديمة تعمل كما كانت وتنشئ معرّفاً', () async {
      final b = await _open(dir);
      expect(await b.recordPending('c1', 'س'), isTrue);
      expect(await b.recordPending('', 'س'), isFalse);
      expect(await b.recordPending('c1', '  '), isFalse);
      expect(b.pendingMessages('c1').single.localId.startsWith('msg-'), isTrue);
    });
  });

  group('الحمل من ملف قديم أو متضرر', () {
    test('معلّقة قديمة بلا معرّف تأخذ معرّفاً يُثبَّت في الملف', () async {
      File('${dir.path}/idrici_backup.json').writeAsStringSync(jsonEncode({
        'version': 1,
        'synced_at': 1,
        'conversations': {
          'loc-1': {
            'id': 'loc-1',
            'title': 't',
            'created': 1,
            'updated': 1,
            'messages': [
              {'role': 'user', 'content': 'قديمة', 'created': 1, 'pending': true},
            ],
          },
        },
        'memories': [],
        'experiences': [],
        'skills': [],
      }));

      final b = await _open(dir);
      final id = b.pendingMessages('loc-1').single.localId;
      expect(id.startsWith('msg-'), isTrue);

      final onDisk = (_readFile(dir)['conversations']['loc-1']['messages']
          as List)
          .single as Map;
      expect(onDisk['local_id'], id);
      expect(onDisk['sync'], 'pending');

      final again = await _open(dir);
      expect(again.pendingMessages('loc-1').single.localId, id);
    });

    test('«جارٍ الرفع» المحفوظة تعود معلّقة (وصولها غير مؤكد)', () async {
      File('${dir.path}/idrici_backup.json').writeAsStringSync(jsonEncode({
        'version': 1,
        'synced_at': 1,
        'conversations': {
          'c1': {
            'id': 'c1',
            'title': 't',
            'created': 1,
            'updated': 1,
            'messages': [
              {
                'role': 'user',
                'content': 'س',
                'created': 1,
                'pending': true,
                'sync': 'syncing',
                'local_id': 'msg-a',
              },
            ],
          },
        },
        'memories': [],
        'experiences': [],
        'skills': [],
      }));

      final b = await _open(dir);
      expect(b.syncStateOf('c1', 'msg-a'), PendingSyncState.pending);
      expect(b.hasPending('c1'), isTrue);
    });

    test('معرّف مكرر في الملف يصير فريداً دون فقد رسالة', () async {
      Map<String, dynamic> msg(String text) => {
            'role': 'user',
            'content': text,
            'created': 1,
            'pending': true,
            'sync': 'pending',
            'local_id': 'msg-dup',
          };
      File('${dir.path}/idrici_backup.json').writeAsStringSync(jsonEncode({
        'version': 1,
        'synced_at': 1,
        'conversations': {
          'c1': {
            'id': 'c1',
            'title': 't',
            'created': 1,
            'updated': 1,
            'messages': [msg('أ'), msg('ب')],
          },
        },
        'memories': [],
        'experiences': [],
        'skills': [],
      }));

      final b = await _open(dir);
      final list = b.pendingMessages('c1');
      expect(list.map((p) => p.text).toList(), ['أ', 'ب']);
      expect({for (final p in list) p.localId}.length, 2);
    });

    test('ملف تالف يُحفظ جانباً ولا تُكتب فوقه نسخة فارغة', () async {
      final file = File('${dir.path}/idrici_backup.json');
      file.writeAsStringSync('{ not json');

      final b = await _open(dir);
      await b.recordPendingMessage('c1', 'جديدة');
      await b.flush();

      final aside = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.contains('idrici_backup.json.corrupt-'))
          .toList();
      expect(aside.length, 1);
      expect(aside.single.readAsStringSync(), '{ not json');
      expect(b.hasPending('c1'), isTrue);
      expect(_readFile(dir)['conversations'], isA<Map>());
    });
  });

  group('حالة المزامنة المستقلة', () {
    test('النجاح: مؤكدة، وما يُرسل للخادم بلا مفاتيح محلية عدا local_id', () async {
      final b = await _open(dir);
      final first = await b.recordPendingMessage('loc-1', 'الأولى');
      await b.recordPendingMessage('loc-1', 'الثانية');

      final api = _FakeApi();
      await b.restoreMissing(api);

      final msgs = api.restored.single['messages'] as List;
      expect(msgs.length, 2);
      for (final m in msgs.cast<Map>()) {
        // C5B3: local_id وحده يخرج (الخادم يمنع به التكرار)؛ الباقي محلي.
        for (final k in ['pending', 'sync', 'attempts']) {
          expect(m.containsKey(k), isFalse);
        }
        expect(m['local_id'], matches(RegExp(r'^msg-[0-9a-f]{32}$')));
      }
      expect(b.hasPending('loc-1'), isFalse);
      expect(b.syncStateOf('loc-1', first!.localId), PendingSyncState.synced);
      expect(b.details('loc-1')!.messages.every((m) => !m.isPending), isTrue);
    });

    test('فشل الرفع: «فشل» مع عدّ المحاولة، وتبقى محفوظة، ثم تنجح لاحقاً',
        () async {
      final b = await _open(dir);
      final saved = await b.recordPendingMessage('loc-1', 'س');

      final api = _FakeApi()..failRestore = true;
      await expectLater(
          b.restoreMissing(api), throwsA(isA<ChatApiException>()));

      final p = b.pendingMessages('loc-1').single;
      expect(p.localId, saved!.localId);
      expect(p.state, PendingSyncState.failed);
      expect(p.attempts, 1);
      expect(b.hasPending('loc-1'), isTrue);

      await b.flush();
      final again = await _open(dir);
      expect(again.pendingMessages('loc-1').single.state,
          PendingSyncState.failed);

      api.failRestore = false;
      await b.restoreMissing(api);
      expect(b.syncStateOf('loc-1', saved.localId), PendingSyncState.synced);
      expect(b.hasPending('loc-1'), isFalse);
    });

    test('رسالة أُضيفت أثناء الرفع تبقى معلّقة ولا تُعدّ واصلة', () async {
      final b = await _open(dir);
      final first = await b.recordPendingMessage('loc-1', 'قبل الرفع');

      final api = _FakeApi()..restoreGate = Completer<void>();
      final sync = b.restoreMissing(api);
      await _settle();
      expect(b.syncStateOf('loc-1', first!.localId), PendingSyncState.syncing);

      final during = await b.recordPendingMessage('loc-1', 'أثناء الرفع');
      api.restoreGate!.complete();
      await sync;

      expect(b.syncStateOf('loc-1', first.localId), PendingSyncState.synced);
      expect(b.syncStateOf('loc-1', during!.localId),
          PendingSyncState.pending);
      expect(b.hasPending('loc-1'), isTrue);
      final sentTexts = (api.restored.single['messages'] as List)
          .map((m) => (m as Map)['content'])
          .toList();
      expect(sentTexts, ['قبل الرفع']);
    });

    test('restoreConversation: الرسالة المضافة أثناء الرفع لا تضيع', () async {
      final b = await _open(dir);
      b.recordTurn('s1', 'س', 'ج');
      final first = await b.recordPendingMessage('s1', 'معلّقة');

      final api = _FakeApi()..restoreGate = Completer<void>();
      final done = b.restoreConversation(api, 's1');
      await _settle();
      final during = await b.recordPendingMessage('s1', 'لاحقة');
      api.restoreGate!.complete();
      expect(await done, isTrue);

      expect(b.syncStateOf('s1', first!.localId), PendingSyncState.synced);
      expect(b.syncStateOf('s1', during!.localId), PendingSyncState.pending);
    });

    test('restoreConversation الفاشلة تُبقي الرسالة «فشل» لا «مؤكدة»', () async {
      final b = await _open(dir);
      final saved = await b.recordPendingMessage('s1', 'س');

      final api = _FakeApi()..failRestore = true;
      await expectLater(
          b.restoreConversation(api, 's1'), throwsA(isA<ChatApiException>()));
      expect(b.syncStateOf('s1', saved!.localId), PendingSyncState.failed);
    });

    test('حالة كل رسالة مستقلة عن جاراتها', () async {
      final b = await _open(dir);
      final a = await b.recordPendingMessage('c1', 'أ');
      final fail = _FakeApi()..failRestore = true;
      await expectLater(
          b.restoreMissing(fail), throwsA(isA<ChatApiException>()));
      final c = await b.recordPendingMessage('c1', 'ب');

      expect(b.syncStateOf('c1', a!.localId), PendingSyncState.failed);
      expect(b.syncStateOf('c1', c!.localId), PendingSyncState.pending);
    });
  });

  group('pull لا تُضيّع المعلّق', () {
    Map<String, dynamic> serverConv(List<Map<String, dynamic>> messages) => {
          'conversations': [
            {
              'id': 's1',
              'title': 't',
              'created': 1.0,
              'updated': 2.0,
              'messages': messages,
            },
          ],
          'server_time': 100.0,
        };

    test('نص سبق إرساله ونجح لا يُسقط معلّقة جديدة بالنص نفسه', () async {
      final b = await _open(dir);
      b.recordTurn('s1', 'هلا', 'ردّ');
      final pending = await b.recordPendingMessage('s1', 'هلا');

      final api = _FakeApi()
        ..backupData = serverConv([
          {'role': 'user', 'content': 'هلا', 'created': 1.0},
          {'role': 'assistant', 'content': 'ردّ', 'created': 1.5},
        ]);
      await b.pull(api);

      final texts = b.details('s1')!.messages.map((m) => m.text).toList();
      expect(texts, ['هلا', 'ردّ', 'هلا']);
      expect(b.syncStateOf('s1', pending!.localId), PendingSyncState.pending);
    });

    test('نسخة واحدة عند الخادم تطابق معلّقة واحدة فقط', () async {
      final b = await _open(dir);
      await b.recordPendingMessage('s1', 'س');
      await b.recordPendingMessage('s1', 'س');

      final api = _FakeApi()
        ..backupData = serverConv([
          {'role': 'user', 'content': 'س', 'created': 1.0},
        ]);
      await b.pull(api);

      expect(b.pendingMessages('s1').length, 1);
      expect(b.details('s1')!.messages.length, 2);
    });

    test('ما وصل الخادم فعلاً لا يبقى معلّقاً ولا يتكرر', () async {
      final b = await _open(dir);
      await b.recordPendingMessage('s1', 'وصلت');

      final api = _FakeApi()
        ..backupData = serverConv([
          {'role': 'user', 'content': 'وصلت', 'created': 1.0},
          {'role': 'assistant', 'content': 'ردّ', 'created': 2.0},
        ]);
      await b.pull(api);

      expect(b.details('s1')!.messages.length, 2);
      expect(b.hasPending('s1'), isFalse);
    });

    test('المعرّف والحالة يبقيان للمعلّقة بعد حلول نسخة الخادم', () async {
      final b = await _open(dir);
      b.recordTurn('s1', 'قديم', 'ردّ');
      final pending = await b.recordPendingMessage('s1', 'بلا إنترنت');

      final api = _FakeApi()
        ..backupData = serverConv([
          {'role': 'user', 'content': 'قديم', 'created': 1.0},
          {'role': 'assistant', 'content': 'ردّ', 'created': 1.5},
        ]);
      await b.pull(api);

      final p = b.pendingMessages('s1').single;
      expect(p.localId, pending!.localId);
      expect(p.text, 'بلا إنترنت');
    });
  });
}
