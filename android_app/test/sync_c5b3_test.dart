import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/chat_api.dart';
import 'package:idrici_ai/local_backup.dart';
import 'package:idrici_ai/sync_consent.dart';
import 'package:idrici_ai/sync_scheduler.dart';

// اختبارات C5B3: ربط الطابور المحلي بالمزامنة (موافقة صريحة، رفض يبقي البيانات
// محلية، إعادة محاولة بلا فقد ولا تكرار، مجدول البدء/الاستئناف/عودة الاتصال).
// الحالة: مكتوبة ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK).
// تغطي مسارات C5B3 المعدّلة فقط؛ بقية المجموعة لم تُمسّ.

/// خادم وهمي يحاكي سلوك الخادم الحقيقي منذ C5B2: محادثة جديدة تُنشأ برسائلها،
/// وفي محادثة موجودة تُلحَق الرسائل ذات `local_id` الجديد وحدها (INSERT OR
/// IGNORE على (محادثة، local_id)) ولا يتكرر شيء.
class _FakeServer extends ChatApi {
  final Map<String, List<Map<String, dynamic>>> convs = {};
  final List<Map<String, dynamic>> requests = [];
  bool offline = false;

  /// القائمة تعمل والرفع وحده يفشل (فيدخل الرسائل حالة «فشل»).
  bool failRestore = false;

  /// يطبّق الطلب على الخادم ثم يضيع الردّ (انقطاع بعد المعالجة).
  bool loseNextResponse = false;
  int listCalls = 0;

  @override
  Future<List<SavedConversation>> listConversations() async {
    listCalls++;
    if (offline) {
      throw ChatApiException('تعذر الاتصال بالخادم', offline: true);
    }
    return [for (final id in convs.keys) SavedConversation(id: id, title: id)];
  }

  @override
  Future<Map<String, dynamic>> backup({
    double? since,
    bool includeConversations = true,
  }) async {
    if (offline) {
      throw ChatApiException('تعذر الاتصال بالخادم', offline: true);
    }
    return {};
  }

  @override
  Future<Map<String, dynamic>> restore(Map<String, dynamic> data) async {
    if (offline || failRestore) {
      throw ChatApiException('تعذر الاتصال بالخادم', offline: true);
    }
    requests.add(jsonDecode(jsonEncode(data)) as Map<String, dynamic>);
    final list = data['conversations'];
    if (list is List) {
      for (final raw in list) {
        final c = Map<String, dynamic>.from(raw as Map);
        final id = c['id'].toString();
        final msgs = [
          for (final m in (c['messages'] as List))
            Map<String, dynamic>.from(m as Map),
        ];
        final existing = convs[id];
        if (existing == null) {
          final seen = <String>{};
          convs[id] = [
            for (final m in msgs)
              if (m['local_id'] == null || seen.add(m['local_id'].toString()))
                m,
          ];
        } else {
          for (final m in msgs) {
            final lid = m['local_id']?.toString();
            if (lid == null) continue;
            if (existing.any((e) => e['local_id']?.toString() == lid)) continue;
            existing.add(m);
          }
        }
      }
    }
    if (loseNextResponse) {
      loseNextResponse = false;
      throw ChatApiException('تعذر الاتصال بالخادم', offline: true);
    }
    return {};
  }
}

Future<LocalBackup> _open(
  Directory dir, {
  Future<bool> Function()? consent,
}) async {
  final b = LocalBackup(baseDirectory: () async => dir, uploadConsent: consent);
  await b.load();
  return b;
}

Future<bool> _yes() async => true;
Future<bool> _no() async => false;

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('c5b3_sync_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  // ------------------------------------------------------------ الموافقة

  group('SyncConsentStore: لا موافقة بالافتراض', () {
    SyncConsentStore store() => SyncConsentStore(
        file: () async => File('${dir.path}/${SyncConsentStore.fileName}'));

    test('الملف المفقود = لم يُسأل، وليس موافقة', () async {
      final s = store();
      expect(await s.read(), SyncConsent.unasked);
      expect(await s.isGranted(), isFalse);
    });

    test('الموافقة والرفض يبقيان بعد إعادة الفتح', () async {
      expect(await store().write(SyncConsent.granted), isTrue);
      expect(await store().read(), SyncConsent.granted);
      expect(await store().isGranted(), isTrue);

      expect(await store().write(SyncConsent.declined), isTrue);
      expect(await store().read(), SyncConsent.declined);
      expect(await store().isGranted(), isFalse);
    });

    test('unasked ليس اختياراً ولا يُكتب', () async {
      final s = store();
      expect(await s.write(SyncConsent.unasked), isFalse);
      expect(File('${dir.path}/${SyncConsentStore.fileName}').existsSync(),
          isFalse);
    });

    test('ملف تالف أو بقيمة غريبة = لم يُسأل (لا موافقة)', () async {
      final f = File('${dir.path}/${SyncConsentStore.fileName}');
      for (final text in ['{not json', '[]', '{"consent":"yes"}', '{"consent":true}']) {
        f.writeAsStringSync(text);
        expect(await store().read(), SyncConsent.unasked, reason: text);
        expect(await store().isGranted(), isFalse, reason: text);
      }
    });

    test('تعذّر الكتابة: الاختيار الصريح يبقى سارياً في الجلسة', () async {
      final blocker = File('${dir.path}/blocker')..writeAsStringSync('x');
      final s = SyncConsentStore(
          file: () async => File('${blocker.path}/consent.json'));
      expect(await s.write(SyncConsent.granted), isFalse);
      expect(await s.isGranted(), isTrue); // الجلسة
      expect(await SyncConsentStore(
              file: () async => File('${blocker.path}/consent.json'))
          .isGranted(), isFalse); // جلسة جديدة: لا أثر ← يُسأل من جديد
    });
  });

  // ------------------------------------------------- بوابة الرفع في LocalBackup

  group('لا إرسال دون موافقة، والرفض يُبقي البيانات محلية', () {
    for (final entry in <String, Future<bool> Function()?>{
      'بلا بوابة': null,
      'رفض': _no,
    }.entries) {
      test('${entry.key}: restoreMissing لا ترسل ولا تتصل ولا تغيّر الحالة',
          () async {
        final b = await _open(dir, consent: entry.value);
        final saved = await b.recordPendingMessage('loc-1', 'رسالة بلا إنترنت');

        final api = _FakeServer();
        final report = await b.restoreMissing(api);

        expect(report.blockedByConsent, isTrue);
        expect(api.requests, isEmpty);
        expect(api.listCalls, 0);
        final p = b.pendingMessages('loc-1').single;
        expect(p.localId, saved!.localId);
        expect(p.state, PendingSyncState.pending); // لم تُحاوَل أصلاً
        expect(p.attempts, 0);
        expect(b.details('loc-1')!.messages.single.text, 'رسالة بلا إنترنت');

        await b.flush();
        final again = await _open(dir, consent: entry.value);
        expect(again.pendingMessages('loc-1').single.text, 'رسالة بلا إنترنت');
      });

      test('${entry.key}: restoreConversation تعيد false ولا ترسل', () async {
        final b = await _open(dir, consent: entry.value);
        b.recordTurn('s1', 'س', 'ج');
        final api = _FakeServer();
        expect(await b.restoreConversation(api, 's1'), isFalse);
        expect(api.requests, isEmpty);
        expect(b.details('s1')!.messages.length, 2);
      });
    }

    test('بوابة ترمي = لا إرسال', () async {
      final b = await _open(dir, consent: () async => throw StateError('x'));
      await b.recordPendingMessage('loc-1', 'س');
      final api = _FakeServer();
      expect((await b.restoreMissing(api)).blockedByConsent, isTrue);
      expect(api.requests, isEmpty);
    });

    test('الموافقة لاحقاً تُرسل ما بقي محفوظاً دون فقد', () async {
      var granted = false;
      final b = await _open(dir, consent: () async => granted);
      await b.recordPendingMessage('loc-1', 'الأولى');
      await b.recordPendingMessage('loc-1', 'الثانية');

      final api = _FakeServer();
      expect((await b.restoreMissing(api)).blockedByConsent, isTrue);
      expect(api.convs, isEmpty);

      granted = true;
      final report = await b.restoreMissing(api);
      expect(report.blockedByConsent, isFalse);
      expect(report.messagesSent, 2);
      expect([for (final m in api.convs['loc-1']!) m['content']],
          ['الأولى', 'الثانية']);
      expect(b.hasUnsyncedMessages, isFalse);
    });

    test('hasUploadableData: لا يُسأل من لا شيء عنده', () async {
      final b = await _open(dir, consent: _yes);
      expect(b.hasUploadableData, isFalse);
      b.recordTurn('s1', 'س', 'ج');
      expect(b.hasUploadableData, isTrue);
    });
  });

  // ---------------------------------------- رسائل معلّقة في محادثة موجودة

  group('رسائل معلّقة في محادثة موجودة عند الخادم (مع local_id)', () {
    test('تُرفع الرسائل غير المؤكدة وحدها بمعرّفاتها وتصير مؤكدة', () async {
      final b = await _open(dir, consent: _yes);
      final api = _FakeServer();
      // محادثة موجودة عند الخادم برسائل مؤكدة.
      api.convs['s1'] = [
        {'role': 'user', 'content': 'قديمة', 'created': 1.0},
        {'role': 'assistant', 'content': 'ردّ قديم', 'created': 1.0},
      ];
      b.recordTurn('s1', 'قديمة', 'ردّ قديم');
      final saved = await b.recordPendingMessage('s1', 'جديدة بلا إنترنت');

      final report = await b.restoreMissing(api);

      expect(report.messagesSent, 1);
      final sent = api.requests.single['conversations'] as List;
      final msgs = (sent.single as Map)['messages'] as List;
      expect(msgs.length, 1); // غير المؤكدة وحدها
      expect(msgs.single['content'], 'جديدة بلا إنترنت');
      expect(msgs.single['local_id'], saved!.localId);
      for (final k in ['sync', 'pending', 'attempts']) {
        expect(msgs.single.containsKey(k), isFalse);
      }
      expect(api.convs['s1']!.length, 3);
      expect(api.convs['s1']!.first['content'], 'قديمة'); // لا إعادة ترتيب
      expect(b.syncStateOf('s1', saved.localId), PendingSyncState.synced);
    });

    test('محادثة جديدة عند الخادم تُرفع كاملة وتحمل local_id لرسائلها', () async {
      final b = await _open(dir, consent: _yes);
      final a = await b.recordPendingMessage('loc-1', 'أ');
      final api = _FakeServer();
      await b.restoreMissing(api);
      final sent = (api.requests.single['conversations'] as List).single as Map;
      expect((sent['messages'] as List).single['local_id'], a!.localId);
      expect(api.convs.containsKey('loc-1'), isTrue);
    });

    test('محادثة مؤكدة كلها وموجودة عند الخادم لا تُرسل أبداً', () async {
      final b = await _open(dir, consent: _yes);
      b.recordTurn('s1', 'س', 'ج');
      final api = _FakeServer()..convs['s1'] = [];
      await b.restoreMissing(api);
      expect(api.requests, isEmpty);
    });
  });

  // ------------------------------------------ فشل الشبكة: لا فقد ولا تكرار

  group('إعادة المحاولة بلا فقد ولا تكرار', () {
    test('انقطاع كامل (القائمة فشلت): تبقى «معلّقة» بلا عدّ محاولة', () async {
      final b = await _open(dir, consent: _yes);
      await b.recordPendingMessage('loc-1', 'س');
      final api = _FakeServer()..offline = true;

      await expectLater(
          b.restoreMissing(api), throwsA(isA<ChatApiException>()));
      final p = b.pendingMessages('loc-1').single;
      expect(p.state, PendingSyncState.pending);
      expect(p.attempts, 0);
      expect(api.requests, isEmpty);
    });

    test('فشل طلب الرفع: «فشل» محفوظة ثم تصل مرة واحدة', () async {
      final b = await _open(dir, consent: _yes);
      final saved = await b.recordPendingMessage('loc-1', 'س');
      final api = _FakeServer()..failRestore = true;

      await expectLater(
          b.restoreMissing(api), throwsA(isA<ChatApiException>()));
      final p = b.pendingMessages('loc-1').single;
      expect(p.state, PendingSyncState.failed);
      expect(p.attempts, 1);

      // إعادة التشغيل لا تُفقدها.
      await b.flush();
      final again = await _open(dir, consent: _yes);
      expect(again.pendingMessages('loc-1').single.localId, saved!.localId);

      api.failRestore = false;
      await again.restoreMissing(api);
      expect(api.convs['loc-1']!.length, 1);
      expect(again.hasUnsyncedMessages, isFalse);
    });

    test('الردّ ضاع بعد أن عالج الخادم الطلب: إعادة الإرسال لا تكرّر', () async {
      final b = await _open(dir, consent: _yes);
      await b.recordPendingMessage('loc-1', 'أ');
      final api = _FakeServer()..loseNextResponse = true;

      await expectLater(
          b.restoreMissing(api), throwsA(isA<ChatApiException>()));
      // الخادم استلمها فعلاً، والهاتف لا يعرف: «فشل» محفوظة.
      expect(api.convs['loc-1']!.length, 1);
      expect(b.pendingMessages('loc-1').single.state, PendingSyncState.failed);

      // المحاولة التالية: المحادثة موجودة الآن عند الخادم ← حمولة الرسائل
      // غير المؤكدة وحدها بالمعرّف نفسه ← لا تتكرر.
      await b.restoreMissing(api);
      expect(api.convs['loc-1']!.length, 1);
      expect(b.hasUnsyncedMessages, isFalse);
    });

    test('الردّ ضاع في محادثة موجودة مسبقاً: لا تكرار أيضاً', () async {
      final b = await _open(dir, consent: _yes);
      final api = _FakeServer()..convs['s1'] = [];
      b.recordTurn('s1', 'قديمة', 'ردّ');
      api.convs['s1'] = [
        {'role': 'user', 'content': 'قديمة'},
        {'role': 'assistant', 'content': 'ردّ'},
      ];
      await b.recordPendingMessage('s1', 'جديدة');
      api.loseNextResponse = true;

      await expectLater(
          b.restoreMissing(api), throwsA(isA<ChatApiException>()));
      expect(api.convs['s1']!.length, 3);

      await b.restoreMissing(api);
      await b.restoreMissing(api); // وثالثة بلا شيء جديد
      expect(api.convs['s1']!.length, 3);
      expect(b.hasUnsyncedMessages, isFalse);
    });

    test('رسالة كُتبت أثناء الرفع لا تضيع ولا تُعدّ واصلة', () async {
      final b = await _open(dir, consent: _yes);
      await b.recordPendingMessage('loc-1', 'الأولى');
      final api = _GatedServer();

      final sync = b.restoreMissing(api);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final during = await b.recordPendingMessage('loc-1', 'أثناء الرفع');
      api.gate.complete();
      await sync;

      expect(b.pendingMessages('loc-1').single.localId, during!.localId);
      // وتصل في المزامنة التالية دون تكرار الأولى.
      await b.restoreMissing(api);
      expect([for (final m in api.convs['loc-1']!) m['content']],
          ['الأولى', 'أثناء الرفع']);
    });
  });

  // ------------------------------------------------------------- المجدول

  group('SyncScheduler', () {
    late List<_FakeTimer> timers;
    late DateTime now;

    SyncScheduler make(SyncRunner run, {Duration gap = const Duration(seconds: 15)}) =>
        SyncScheduler(
          run: run,
          minResumeGap: gap,
          clock: () => now,
          timer: (d, fn) {
            final t = _FakeTimer(d, fn);
            timers.add(t);
            return t;
          },
        );

    setUp(() {
      timers = [];
      now = DateTime(2026, 1, 1, 12);
    });

    Future<void> pump() => Future<void>.delayed(const Duration(milliseconds: 5));

    test('البدء يشغّل محاولة واحدة', () async {
      final seen = <SyncTrigger>[];
      final s = make((t) async {
        seen.add(t);
        return SyncOutcome.done;
      });
      s.request(SyncTrigger.startup);
      await pump();
      expect(seen, [SyncTrigger.startup]);
      expect(timers, isEmpty);
    });

    test('طلبات أثناء المحاولة تُدمج في محاولة تالية واحدة', () async {
      final gate = Completer<void>();
      var runs = 0;
      final s = make((t) async {
        runs++;
        if (runs == 1) await gate.future;
        return SyncOutcome.done;
      });
      s.request(SyncTrigger.startup);
      await pump();
      s.request(SyncTrigger.manual);
      s.request(SyncTrigger.connectivity);
      s.request(SyncTrigger.manual);
      expect(s.isRunning, isTrue);
      expect(runs, 1);
      gate.complete();
      await pump();
      expect(runs, 2); // لا ثلاث ولا أربع
    });

    test('فشل الشبكة: تراجع متصاعد 5/15/30/60/120 ثم يثبت السقف', () async {
      final s = make((t) async => SyncOutcome.retryLater);
      s.request(SyncTrigger.startup);
      await pump();
      final delays = <Duration>[];
      for (var i = 0; i < 7; i++) {
        delays.add(timers.last.delay);
        timers.last.fire();
        await pump();
      }
      expect(delays.map((d) => d.inSeconds).toList(),
          [5, 15, 30, 60, 120, 120, 120]);
      expect(s.consecutiveFailures, 8);
    });

    test('الإعادة من المؤقّت تحمل trigger=retry', () async {
      final seen = <SyncTrigger>[];
      final s = make((t) async {
        seen.add(t);
        return seen.length < 2 ? SyncOutcome.retryLater : SyncOutcome.done;
      });
      s.request(SyncTrigger.startup);
      await pump();
      timers.single.fire();
      await pump();
      expect(seen, [SyncTrigger.startup, SyncTrigger.retry]);
      expect(s.consecutiveFailures, 0); // النجاح يصفّر العدّاد
      expect(s.hasScheduledRetry, isFalse);
    });

    test('عودة الاتصال أو الاستئناف تلغي الانتظار وتحاول فوراً', () async {
      var runs = 0;
      final s = make((t) async {
        runs++;
        return runs == 1 ? SyncOutcome.retryLater : SyncOutcome.done;
      });
      s.request(SyncTrigger.startup);
      await pump();
      expect(s.hasScheduledRetry, isTrue);
      final waiting = timers.single;

      s.request(SyncTrigger.connectivity);
      await pump();
      expect(waiting.cancelled, isTrue);
      expect(runs, 2);
      expect(s.hasScheduledRetry, isFalse);
    });

    test('الاستئناف المتكرر بعد نجاح قريب لا يعيد المزامنة', () async {
      var runs = 0;
      final s = make((t) async {
        runs++;
        return SyncOutcome.done;
      });
      s.request(SyncTrigger.startup);
      await pump();
      now = now.add(const Duration(seconds: 5));
      s.request(SyncTrigger.resumed);
      await pump();
      expect(runs, 1);

      now = now.add(const Duration(seconds: 30));
      s.request(SyncTrigger.resumed);
      await pump();
      expect(runs, 2);
    });

    test('الاستئناف أثناء انتظار إعادة محاولة يحاول فوراً ولو قرب الفشل', () async {
      var runs = 0;
      final s = make((t) async {
        runs++;
        return runs == 1 ? SyncOutcome.retryLater : SyncOutcome.done;
      });
      s.request(SyncTrigger.startup);
      await pump();
      s.request(SyncTrigger.resumed);
      await pump();
      expect(runs, 2);
    });

    test('استثناء المنفّذ لا يوقف المجدول ويُعاد بتراجع', () async {
      var runs = 0;
      final s = make((t) async {
        runs++;
        if (runs == 1) throw StateError('x');
        return SyncOutcome.done;
      });
      s.request(SyncTrigger.startup);
      await pump();
      expect(s.hasScheduledRetry, isTrue);
      timers.single.fire();
      await pump();
      expect(runs, 2);
    });

    test('dispose يلغي الانتظار ويمنع أي محاولة', () async {
      var runs = 0;
      final s = make((t) async {
        runs++;
        return SyncOutcome.retryLater;
      });
      s.request(SyncTrigger.startup);
      await pump();
      final waiting = timers.single;
      s.dispose();
      expect(waiting.cancelled, isTrue);
      s.request(SyncTrigger.manual);
      await pump();
      expect(runs, 1);
    });
  });
}

/// خادم يعلّق الرفع حتى يُحرَّر [gate].
class _GatedServer extends _FakeServer {
  final Completer<void> gate = Completer<void>();
  bool _first = true;

  @override
  Future<Map<String, dynamic>> restore(Map<String, dynamic> data) async {
    if (_first) {
      _first = false;
      await gate.future;
    }
    return super.restore(data);
  }
}

class _FakeTimer implements Timer {
  _FakeTimer(this.delay, this._fn);

  final Duration delay;
  final void Function() _fn;
  bool cancelled = false;
  bool fired = false;

  void fire() {
    if (cancelled || fired) return;
    fired = true;
    _fn();
  }

  @override
  void cancel() => cancelled = true;

  @override
  bool get isActive => !cancelled && !fired;

  @override
  int get tick => fired ? 1 : 0;
}
