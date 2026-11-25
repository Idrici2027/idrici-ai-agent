import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_disable.dart';
import 'package:idrici_ai/brain/brain_item_disabler.dart';
import 'package:idrici_ai/brain/brain_item_identity.dart';
import 'package:idrici_ai/brain/brain_pending_state.dart';
import 'package:idrici_ai/brain/brain_state_coordinator.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/memory_repository.dart';

// اختبارات B127B1 (التعطيل) وB127B2 (إعادة التفعيل ومزامنة الحالة).
// الحالة: كُتبت ولم تُشغَّل (لا Dart ولا Flutter SDK في بيئة الإعداد).
// للتشغيل: cd android_app && flutter test test/brain/brain_state_coordinator_test.dart

const _mem = BrainDisableKind.memory;

class _OfflineError implements Exception {}

class _GoneError implements Exception {}

class _Call {
  _Call(this.op, this.ref, this.at);
  final String op;
  final BrainStoreRef ref;
  final DateTime at;
}

class _FakeServer implements BrainServerStateSender {
  bool online = true;
  bool reject = false;
  bool gone = false;

  /// ردّ ناجح بلا تحقق من الخادم (B128A2).
  bool unverified = false;
  void Function()? onCall;
  final List<_Call> calls = [];

  Future<void> _do(String op, BrainStoreRef ref, DateTime at) async {
    if (!online) throw _OfflineError();
    if (gone) throw _GoneError();
    if (reject) throw StateError('rejected');
    onCall?.call();
    calls.add(_Call(op, ref, at));
  }

  @override
  Future<void> disable(BrainStoreRef ref, {required DateTime requestedAt}) =>
      _do('disabled', ref, requestedAt);

  @override
  Future<void> enable(BrainStoreRef ref, {required DateTime requestedAt}) =>
      _do('active', ref, requestedAt);

  @override
  Future<BrainServerPurgeResult> purge(BrainStoreRef ref,
      {String? requestId, String? sharedId}) async {
    await _do('purged', ref, DateTime.utc(2026));
    return BrainServerPurgeResult(verified: !unverified);
  }

  @override
  bool isOffline(Object error) => error is _OfflineError;

  @override
  bool isGone(Object error) => error is _GoneError;
}

void main() {
  late Directory tmp;
  late BrainStorage storage;
  late MemoryRepository memories;
  late InMemoryBrainPendingStore store;
  late BrainPendingStateLog log;
  late _FakeServer server;
  late BrainStateCoordinator coordinator;
  final server7 = BrainStoreRef.server(_mem, 7);

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('idrici_coord_');
    storage = BrainStorage(
      provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
    );
    await storage.initialize();
    memories = MemoryRepository(storage.database);
    store = InMemoryBrainPendingStore();
    var tick = 0;
    log = BrainPendingStateLog(
      store: store,
      serverSupportsStateChange: true,
      clock: () => DateTime.utc(2026, 11, 21).add(Duration(seconds: tick++)),
    );
    server = _FakeServer();
    coordinator = BrainStateCoordinator(
      disabler: BrainItemDisabler(storage: storage),
      log: log,
      server: server,
    );
  });
  tearDown(() {
    storage.close();
    tmp.deleteSync(recursive: true);
  });

  BrainItemActivity phone(String id) => memories.getRequired(id).activity;

  group('التعطيل (B127B1)', () {
    test('متصل: يعطّل الهاتف فوراً ثم يؤكَّد الخادم دون تعليق', () async {
      final m = memories.create(content: 'ذكرى');
      final out = await coordinator.disable(_mem, phoneId: m.id, serverId: 7);
      expect(out, BrainStateOutcome.serverApplied);
      expect(phone(m.id), BrainItemActivity.disabled);
      expect(server.calls.single.ref, server7);
      expect(await log.pending(), isEmpty);
    });

    test('منقطع: الهاتف معطّل والعملية معلّقة ثم تُعاد عند عودة الاتصال',
        () async {
      final m = memories.create(content: 'ذكرى');
      server.online = false;
      final out = await coordinator.disable(_mem, phoneId: m.id, serverId: 7);
      expect(out, BrainStateOutcome.serverPending);
      expect(phone(m.id), BrainItemActivity.disabled);
      expect((await log.pending()).single.ref, server7);

      expect(await coordinator.flushPending(), 0);
      expect((await log.pending()).length, 1);

      server.online = true;
      expect(await coordinator.flushPending(), 1);
      expect(server.calls.single.op, 'disabled');
      expect(await log.pending(), isEmpty);
    });

    test('رفض الخادم يُرمى ولا يبقى معلّقاً', () async {
      server.reject = true;
      await expectLater(
          coordinator.disable(_mem, serverId: 7),
          throwsA(isA<BrainStateSyncException>().having(
              (e) => e.failure, 'failure', BrainStateFailure.serverRejected)));
      expect(await log.pending(), isEmpty);
    });

    test('المعرفة لا تملك نقطة خادم: يُرفض دون تسجيل', () async {
      await expectLater(
          coordinator.disable(BrainDisableKind.knowledge, serverId: 3),
          throwsA(isA<BrainPendingRefusedException>()));
      expect(await log.pending(), isEmpty);
    });

    test('نسخة هاتف فقط: لا إرسال للخادم', () async {
      final m = memories.create(content: 'ذكرى');
      expect(await coordinator.disable(_mem, phoneId: m.id),
          BrainStateOutcome.phoneOnly);
      expect(server.calls, isEmpty);
    });
  });

  group('إعادة التفعيل (B127B2)', () {
    test('متصل: الخادم أولاً (الهاتف ما زال معطّلاً وقتها) ثم الهاتف', () async {
      final m = memories.create(content: 'ذكرى');
      await coordinator.disable(_mem, phoneId: m.id, serverId: 7);
      server.calls.clear();
      BrainItemActivity? phoneAtServerCall;
      server.onCall = () => phoneAtServerCall = phone(m.id);

      final out = await coordinator.enable(_mem, phoneId: m.id, serverId: 7);
      expect(out, BrainStateOutcome.serverApplied);
      expect(phoneAtServerCall, BrainItemActivity.disabled);
      expect(phone(m.id), BrainItemActivity.active);
      expect(server.calls.single.op, 'active');
      expect(await log.pending(), isEmpty);
      final st = (await coordinator.serverStates())['memory:7']!;
      expect(st.target, BrainPendingTarget.active);
      expect(st.isPending, isFalse);
    });

    test('منقطع: الهاتف مفعّل لكن النتيجة معلّقة (ليست نجاحاً كاملاً) ثم تُرسل',
        () async {
      final m = memories.create(content: 'ذكرى');
      await coordinator.disable(_mem, phoneId: m.id, serverId: 7);
      server.calls.clear();
      server.online = false;

      final out = await coordinator.enable(_mem, phoneId: m.id, serverId: 7);
      expect(out, BrainStateOutcome.serverPending);
      expect(phone(m.id), BrainItemActivity.active);
      expect((await coordinator.serverStates())['memory:7']!.isPending, isTrue);

      server.online = true;
      expect(await coordinator.flushPending(), 1);
      expect(server.calls.single.op, 'active');
      expect(await log.pending(), isEmpty);
    });

    test('عنصر الخادم محذوف نهائياً: يُرفض والهاتف يبقى معطّلاً بلا تعليق',
        () async {
      final m = memories.create(content: 'ذكرى');
      await coordinator.disable(_mem, phoneId: m.id, serverId: 7);
      server.gone = true;

      await expectLater(
          coordinator.enable(_mem, phoneId: m.id, serverId: 7),
          throwsA(isA<BrainStateSyncException>().having(
              (e) => e.failure, 'failure', BrainStateFailure.itemDeleted)));
      expect(phone(m.id), BrainItemActivity.disabled);
      expect(await log.pending(), isEmpty);
    });

    test('نسخة الهاتف محذوفة نهائياً: يُرفض قبل أي إرسال للخادم', () async {
      final m = memories.create(content: 'ذكرى');
      await coordinator.disable(_mem, phoneId: m.id);
      memories.delete(m.id, confirm: true, detachLinks: true);

      await expectLater(
          coordinator.enable(_mem, phoneId: m.id, serverId: 7),
          throwsA(isA<BrainStateSyncException>().having(
              (e) => e.failure, 'failure', BrainStateFailure.itemDeleted)));
      expect(server.calls, isEmpty);
      expect(await log.all(), isEmpty);
    });

    test('رفض الخادم: لا نجاح كاملاً ولا يُفعَّل الهاتف', () async {
      final m = memories.create(content: 'ذكرى');
      await coordinator.disable(_mem, phoneId: m.id, serverId: 7);
      server.reject = true;

      await expectLater(
          coordinator.enable(_mem, phoneId: m.id, serverId: 7),
          throwsA(isA<BrainStateSyncException>()
              .having((e) => e.failure, 'failure',
                  BrainStateFailure.serverRejected)
              .having((e) => e.phoneApplied, 'phoneApplied', isFalse)));
      expect(phone(m.id), BrainItemActivity.disabled);
    });

    test('المحذوف نهائياً أثناء الانقطاع: إعادة الإرسال تعلّمه failed', () async {
      server.online = false;
      await coordinator.enable(_mem, serverId: 7);
      server
        ..online = true
        ..gone = true;

      expect(await coordinator.flushPending(), 0);
      expect(await log.pending(), isEmpty);
      final all = await log.all();
      expect(all.single.status, BrainPendingStatus.failed);
      expect(all.single.lastError, 'deleted');
      expect(await coordinator.serverStates(), isEmpty);
    });
  });

  group('منع الحالة القديمة من الكتابة فوق الأحدث (B127B2)', () {
    test('إعادة تفعيل معلّقة ثم تعطيل متصل: القديم يُستبدل ولا يُرسل', () async {
      server.online = false;
      await coordinator.enable(_mem, serverId: 7); // معلّق (أقدم)
      server.online = true;
      await coordinator.disable(_mem, serverId: 7); // أحدث ومؤكَّد

      expect(await log.pending(), isEmpty);
      expect(await coordinator.flushPending(), 0);
      expect(server.calls.map((c) => c.op).toList(), ['disabled']);
      final st = (await coordinator.serverStates())['memory:7']!;
      expect(st.target, BrainPendingTarget.disabled);
    });

    test('تعطيل معلّق ثم إعادة تفعيل معلّقة: يبقى الأحدث وحده ويُرسل', () async {
      server.online = false;
      await coordinator.disable(_mem, serverId: 7);
      await coordinator.enable(_mem, serverId: 7);
      expect((await log.pending()).single.target, BrainPendingTarget.active);

      server.online = true;
      expect(await coordinator.flushPending(), 1);
      expect(server.calls.map((c) => c.op).toList(), ['active']);
    });

    test('الإرسال المتأخر يحمل وقت النيّة الأصلي لا وقت الإرسال', () async {
      server.online = false;
      await coordinator.disable(_mem, serverId: 7);
      final intentAt = (await log.pending()).single.requestedAt;
      server.online = true;
      await coordinator.flushPending();
      expect(server.calls.single.at, intentAt);
    });

    test('عمليتان متزامنتان تُنفَّذان بالتسلسل والأحدث يحكم', () async {
      server.online = false;
      final a = coordinator.disable(_mem, serverId: 7);
      final b = coordinator.enable(_mem, serverId: 7);
      await Future.wait([a, b]);
      expect((await log.pending()).single.target, BrainPendingTarget.active);
    });
  });

  group('سجل الحالة', () {
    test('القصّ يضبط الحجم ولا يمسّ المعلّق', () async {
      for (var i = 1; i <= BrainPendingStateLog.maxStored + 20; i++) {
        final c = await log.record(BrainStoreRef.server(_mem, i),
            BrainPendingTarget.disabled);
        await log.markApplied(c.changeId);
      }
      final pendingRef = BrainStoreRef.server(_mem, 99999);
      await log.record(pendingRef, BrainPendingTarget.disabled);
      final all = await log.all();
      expect(all.length <= BrainPendingStateLog.maxStored, isTrue);
      expect((await log.pending()).single.ref, pendingRef);
    });
  });
}
