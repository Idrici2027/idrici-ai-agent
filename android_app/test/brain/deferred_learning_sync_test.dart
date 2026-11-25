import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/deferred_learning_queue.dart';
import 'package:idrici_ai/brain/deferred_learning_sync.dart';
import 'package:idrici_ai/sync_consent.dart';

// اختبارات C5B4: مزامنة قائمة التعلم المؤجلة مع الخادم.
// الحالة: مكتوبة ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK).
// شغّلها: flutter test test/brain/deferred_learning_sync_test.dart
//
// الخادم هنا وهمي يحاكي سلوك الخادم الحقيقي (`deferred_questions.py`): هوية
// بالمعرّف لكل مالك، `accepted` للجديد و`duplicate` لما وصل، ودمج العدّاد
// بالأكبر. المنطق الحقيقي للخادم مُختبَر في
// backend/tests/test_deferred_questions_c5b4.py.

class _NetworkDown implements Exception {}

class _FakeServer {
  final Map<String, Map<String, Object?>> rows = {};
  int calls = 0;
  bool down = false;

  /// يعالج الطلب ثم يضيّع الردّ (الخادم حفظ والهاتف لم يعرف).
  bool dropNextAck = false;

  /// معرّفات لا يذكرها في النتائج (ردّ ناقص).
  final Set<String> omitFromAck = {};

  /// معرّفات يرفضها.
  final Set<String> reject = {};

  /// يُنادى بعد معالجة الطلب وقبل الردّ (لمحاكاة حدث أثناء الإرسال).
  Future<void> Function()? duringRequest;

  List<List<String>> batches = [];

  Future<Map<String, dynamic>> handle(List<Map<String, Object?>> items) async {
    calls++;
    if (down) throw _NetworkDown();
    batches.add([for (final i in items) i['id'] as String]);
    final results = <String, Object?>{};
    for (final it in items) {
      final id = it['id'] as String;
      if (reject.contains(id)) {
        results[id] = {'result': 'rejected', 'reason': 'secret'};
        continue;
      }
      final had = rows.containsKey(id);
      final seen = it['seenCount'] as int;
      if (had) {
        final old = rows[id]!['seenCount'] as int;
        rows[id]!['seenCount'] = seen > old ? seen : old;
      } else {
        rows[id] = Map<String, Object?>.of(it);
      }
      if (!omitFromAck.contains(id)) {
        results[id] = {'result': had ? 'duplicate' : 'accepted'};
      }
    }
    if (duringRequest != null) await duringRequest!();
    if (dropNextAck) {
      dropNextAck = false;
      throw _NetworkDown();
    }
    return {'results': results};
  }
}

DeferredLearningCandidate _cand(String q, List<String> terms,
        {String conv = 'c1', DeferredLearningReason reason =
            DeferredLearningReason.noLocalMatch}) =>
    DeferredLearningCandidate(
      question: q,
      conversationId: conv,
      reason: reason,
      terms: terms,
      omitted: const {'weakMatch': 0},
      retrievalSkip: null,
      recent: const [DeferredContextTurn('user', 'مرحبا')],
      serverOutcome: DeferredServerOutcome.unreachable,
    );

void main() {
  late Directory dir;
  late DeferredLearningQueue queue;
  late _FakeServer server;
  late DeferredLearningSync sync;
  var allowed = true;
  var consentThrows = false;
  var batchSize = DeferredLearningSync.defaultBatchSize;

  DeferredLearningSync build() => DeferredLearningSync(
        queue: queue,
        isAllowed: () async {
          if (consentThrows) throw StateError('unreadable');
          return allowed;
        },
        send: server.handle,
        isNetworkFailure: (e) => e is _NetworkDown,
        batchSize: batchSize,
      );

  File file() => File('${dir.path}/${DeferredLearningQueue.fileName}');

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('deferred_c5b4_');
    queue = DeferredLearningQueue(file: () async => file());
    server = _FakeServer();
    allowed = true;
    consentThrows = false;
    batchSize = DeferredLearningSync.defaultBatchSize;
    sync = build();
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<List<String>> seed(int n) async {
    for (var i = 0; i < n; i++) {
      await queue.record(_cand('سؤال رقم $i؟', ['سؤال$i', 'رقم$i']));
    }
    return [for (final i in await queue.readAll()) i.id];
  }

  group('الموافقة', () {
    test('بلا موافقة: لا قراءة ولا شبكة ولا تغيير في الملف', () async {
      await seed(2);
      final before = await file().readAsString();
      allowed = false;
      final r = await sync.sync();
      expect(r.status, DeferredSyncStatus.blockedByConsent);
      expect(server.calls, 0);
      expect(await file().readAsString(), before);
    });

    test('بوابة ترمي = لا إرسال (تفشل مغلقة)', () async {
      await seed(1);
      consentThrows = true;
      final r = await sync.sync();
      expect(r.status, DeferredSyncStatus.blockedByConsent);
      expect(server.calls, 0);
      expect(await sync.hasWorkToDo(), isFalse);
    });

    test('الموافقة لاحقاً ترسل ما تراكم دون فقد', () async {
      await seed(3);
      allowed = false;
      await sync.sync();
      allowed = true;
      final r = await sync.sync();
      expect(r.status, DeferredSyncStatus.synced);
      expect(server.rows.length, 3);
    });

    test('تُسحب الموافقة بين دفعتين: لا دفعة بعد السحب', () async {
      batchSize = 2;
      sync = build();
      await seed(5);
      server.duringRequest = () async => allowed = false;
      final r = await sync.sync();
      expect(r.status, DeferredSyncStatus.blockedByConsent);
      expect(server.batches.length, 1);
      expect((await queue.pendingSync()).length, 3);
    });

    test('موافقة المحادثات وموافقة الأسئلة ملفان مستقلان', () async {
      final a = SyncConsentStore(
          file: () async => File('${dir.path}/a.json'));
      final b = SyncConsentStore(
          file: () async => File('${dir.path}/b.json'));
      await a.write(SyncConsent.granted);
      expect(await b.isGranted(), isFalse);
      expect(SyncConsentStore.deferredFileName,
          isNot(SyncConsentStore.fileName));
    });
  });

  group('المزامنة', () {
    test('ترسل كل شيء مرة، وتحفظ الهوية والسياق والسبب', () async {
      final ids = await seed(3);
      final before = await queue.readAll();
      final r = await sync.sync();
      expect(r.status, DeferredSyncStatus.synced);
      expect(r.accepted, 3);
      expect(server.rows.keys.toSet(), ids.toSet());
      for (final item in before) {
        final row = server.rows[item.id]!;
        expect(row['question'], item.question);
        expect(row['conversationId'], item.conversationId);
        expect(row['reason'], item.reasonCode);
        expect(row['recent'], [
          {'role': 'user', 'text': 'مرحبا'}
        ]);
      }
      expect(await queue.pendingSync(), isEmpty);
    });

    test('المزامنة الثانية لا ترسل شيئاً', () async {
      await seed(2);
      await sync.sync();
      final calls = server.calls;
      final r = await sync.sync();
      expect(r.status, DeferredSyncStatus.nothingToSend);
      expect(server.calls, calls);
    });

    test('بقاء المعرّف والعنصر كما هو بعد المزامنة (ليس معرفة)', () async {
      final ids = await seed(1);
      final before = (await queue.readAll()).single;
      await sync.sync();
      final after = (await queue.readAll()).single;
      expect(after.id, ids.single);
      expect(after.question, before.question);
      expect(after.status, 'deferred');
      expect(after.isKnowledge, isFalse);
      expect(jsonEncode(after.toSyncJson()), jsonEncode(before.toSyncJson()));
    });

    test('الحمولة بلا إجابة ولا حالة مزامنة محلية', () async {
      await seed(1);
      Map<String, Object?>? sent;
      final s = DeferredLearningSync(
        queue: queue,
        isAllowed: () async => true,
        send: (items) async {
          sent = items.single;
          return server.handle(items);
        },
      );
      await s.sync();
      expect(sent, isNotNull);
      expect(sent!.containsKey('answer'), isFalse);
      expect(sent!.containsKey('syncedSeenCount'), isFalse);
      expect(sent!.containsKey('syncedAt'), isFalse);
      expect(sent!['isKnowledge'], false);
      expect(sent!['status'], 'deferred');
    });

    test('حقل answer مزروع في الملف لا يخرج ولا يُحفظ', () async {
      await seed(1);
      final json = jsonDecode(await file().readAsString()) as Map;
      (json['items'] as List).first['answer'] = 'باريس';
      await file().writeAsString(jsonEncode(json));
      await sync.sync();
      expect(jsonEncode(server.rows), isNot(contains('باريس')));
    });

    test('سؤال يشبه سراً لا يُرسل ويبقى محلياً', () async {
      await queue.record(_cand('ما هي كلمة المرور password: hunter2؟',
          ['كلمه', 'المرور', 'hunter2']));
      await queue.record(_cand('ما عاصمة فرنسا؟', ['عاصمه', 'فرنسا']));
      final r = await sync.sync();
      expect(r.skippedSensitive, 1);
      expect(server.rows.length, 1);
      expect(await queue.count(), 2);
    });
  });

  group('الانقطاع وعودة الاتصال', () {
    test('الانقطاع: لا يضيع شيء ويُوصَف بأنه يستحق إعادة', () async {
      await seed(3);
      server.down = true;
      final r = await sync.sync();
      expect(r.status, DeferredSyncStatus.failedNetwork);
      expect(r.shouldRetry, isTrue);
      expect((await queue.pendingSync()).length, 3);
      expect(await queue.count(), 3);
    });

    test('عودة الاتصال: ترسل مرة واحدة بلا تكرار', () async {
      await seed(3);
      server.down = true;
      await sync.sync();
      await sync.sync();
      server.down = false;
      final r = await sync.sync();
      expect(r.status, DeferredSyncStatus.synced);
      expect(server.rows.length, 3);
      expect((await sync.sync()).status, DeferredSyncStatus.nothingToSend);
    });

    test('ضياع الردّ بعد معالجة الخادم: إعادة الإرسال duplicate لا صف جديد',
        () async {
      await seed(2);
      server.dropNextAck = true;
      final first = await sync.sync();
      expect(first.status, DeferredSyncStatus.failedNetwork);
      expect(server.rows.length, 2);
      expect((await queue.pendingSync()).length, 2);

      final second = await sync.sync();
      expect(second.status, DeferredSyncStatus.synced);
      expect(second.duplicates, 2);
      expect(second.accepted, 0);
      expect(server.rows.length, 2);
    });

    test('فشل الدفعة الثانية لا يُفقد تأكيد الأولى', () async {
      batchSize = 2;
      sync = build();
      await seed(5);
      var n = 0;
      final s = DeferredLearningSync(
        queue: queue,
        isAllowed: () async => true,
        batchSize: 2,
        isNetworkFailure: (e) => e is _NetworkDown,
        send: (items) async {
          n++;
          if (n == 2) throw _NetworkDown();
          return server.handle(items);
        },
      );
      final r = await s.sync();
      expect(r.status, DeferredSyncStatus.failedNetwork);
      expect(server.rows.length, 2);
      expect((await queue.pendingSync()).length, 3);
      final again = await sync.sync();
      expect(again.status, DeferredSyncStatus.synced);
      expect(server.rows.length, 5);
    });

    test('خطأ غير شبكي لا يُعاد تلقائياً', () async {
      await seed(1);
      final s = DeferredLearningSync(
        queue: queue,
        isAllowed: () async => true,
        isNetworkFailure: (e) => e is _NetworkDown,
        send: (_) async => throw StateError('400'),
      );
      final r = await s.sync();
      expect(r.status, DeferredSyncStatus.failedOther);
      expect(r.shouldRetry, isFalse);
      expect(await queue.pendingSync(), isNotEmpty);
    });
  });

  group('لا فقد ولا تكرار مع التغيّر أثناء الإرسال', () {
    test('سؤال يعود (يزيد عدّاده) أثناء الإرسال يبقى معلّقاً ثم يندمج', () async {
      await seed(1);
      server.duringRequest = () async {
        await queue.record(_cand('سؤال رقم 0؟', ['سؤال0', 'رقم0']));
      };
      await sync.sync();
      server.duringRequest = null;
      final pending = await queue.pendingSync();
      expect(pending.length, 1);
      expect(pending.single.seenCount, 2);
      final r = await sync.sync();
      expect(r.status, DeferredSyncStatus.synced);
      expect(server.rows.length, 1);
      expect(server.rows.values.single['seenCount'], 2);
    });

    test('سؤال جديد أثناء الإرسال لا يُعدّ واصلاً', () async {
      await seed(1);
      server.duringRequest = () async {
        await queue.record(_cand('سؤال آخر؟', ['اخر', 'سؤال']));
      };
      await sync.sync();
      server.duringRequest = null;
      expect((await queue.pendingSync()).length, 1);
      await sync.sync();
      expect(server.rows.length, 2);
    });

    test('عنصر حُذف أثناء الإرسال لا يعود', () async {
      final ids = await seed(2);
      server.duringRequest = () async => queue.remove(ids.first);
      await sync.sync();
      final left = await queue.readAll();
      expect(left.map((e) => e.id), [ids.last]);
    });

    test('معرّف غائب من الردّ لا يُعدّ واصلاً', () async {
      final ids = await seed(2);
      server.omitFromAck.add(ids.first);
      final r = await sync.sync();
      expect(r.status, DeferredSyncStatus.partial);
      expect(r.unacknowledged, 1);
      final pending = await queue.pendingSync();
      expect(pending.map((e) => e.id), [ids.first]);
    });

    test('عنصر رفضه الخادم يبقى محلياً غير واصل', () async {
      final ids = await seed(2);
      server.reject.add(ids.last);
      final r = await sync.sync();
      expect(r.status, DeferredSyncStatus.partial);
      expect(r.rejected, 1);
      expect(await queue.count(), 2);
      expect((await queue.pendingSync()).map((e) => e.id), [ids.last]);
    });

    test('بعد إعادة فتح الملف حالة المزامنة باقية فلا يُعاد الإرسال', () async {
      await seed(2);
      await sync.sync();
      final reopened =
          DeferredLearningQueue(file: () async => file());
      expect(await reopened.pendingSync(), isEmpty);
      final items = await reopened.readAll();
      expect(items.every((e) => e.syncedSeenCount == 1), isTrue);
    });

    test('ملف قديم بلا حقول المزامنة يُرسل مرة بعد الموافقة', () async {
      await seed(1);
      final json = jsonDecode(await file().readAsString()) as Map;
      for (final i in json['items'] as List) {
        (i as Map).remove('syncedSeenCount');
        i.remove('syncedAt');
      }
      await file().writeAsString(jsonEncode(json));
      expect((await queue.pendingSync()).length, 1);
      await sync.sync();
      expect(server.rows.length, 1);
    });
  });

  test('محاولتان متزامنتان: الثانية busy ولا طلب مكرر', () async {
    await seed(1);
    final a = sync.sync();
    final b = sync.sync();
    final rb = await b;
    final ra = await a;
    expect(rb.status, DeferredSyncStatus.busy);
    expect(ra.status, DeferredSyncStatus.synced);
    expect(server.calls, 1);
  });
}
