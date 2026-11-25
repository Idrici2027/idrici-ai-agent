import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/chat_api.dart';
import 'package:idrici_ai/local_backup.dart';
import 'package:idrici_ai/brain/brain_deletion_requests.dart';
import 'package:idrici_ai/brain/brain_deletion_tombstones.dart';
import 'package:idrici_ai/brain/brain_item_disabler.dart';
import 'package:idrici_ai/brain/brain_item_identity.dart';
import 'package:idrici_ai/brain/brain_item_purger.dart';
import 'package:idrici_ai/brain/brain_pending_state.dart';
import 'package:idrici_ai/brain/brain_state_coordinator.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/memory_repository.dart';

// اختبارات B128A: أساس الحذف النهائي (أثر الحذف، تسجيل الطلب، المعلّق، تكرار آمن).
// الحالة: كُتبت ولم تُشغَّل (لا Dart ولا Flutter SDK في بيئة الإعداد).
// للتشغيل: cd android_app && flutter test test/brain/brain_deletion_foundation_test.dart

const _mem = BrainDisableKind.memory;
const _skill = BrainDisableKind.skill;

class _OfflineError implements Exception {}

class _GoneError implements Exception {}

class _FakeServer implements BrainServerStateSender {
  bool online = true;
  bool gone = false;
  bool reject = false;

  /// ردّ ناجح بلا تحقق من الخادم (B128A2).
  bool unverified = false;
  final List<String> purges = [];
  final List<String?> requestIds = [];
  final List<String?> sharedIds = [];
  final List<String> others = [];

  @override
  Future<BrainServerPurgeResult> purge(BrainStoreRef ref,
      {String? requestId, String? sharedId}) async {
    if (!online) throw _OfflineError();
    if (gone) throw _GoneError();
    if (reject) throw StateError('rejected');
    purges.add('${ref.kind.name}/${ref.key}');
    requestIds.add(requestId);
    sharedIds.add(sharedId);
    return BrainServerPurgeResult(verified: !unverified);
  }

  @override
  Future<void> disable(BrainStoreRef ref, {required DateTime requestedAt}) async {
    if (!online) throw _OfflineError();
    others.add('disabled ${ref.key}');
  }

  @override
  Future<void> enable(BrainStoreRef ref, {required DateTime requestedAt}) async {
    if (!online) throw _OfflineError();
    others.add('active ${ref.key}');
  }

  @override
  bool isOffline(Object error) => error is _OfflineError;

  @override
  bool isGone(Object error) => error is _GoneError;
}

class _FakePhone implements BrainDeletionPhoneGateway {
  String? blocked;
  bool exists = true;
  final List<String> purged = [];

  @override
  Future<String?> blockedReason(BrainDisableKind kind, String id) async =>
      exists ? blocked : null;

  @override
  Future<BrainPurgeResult?> purge(BrainDisableKind kind, String id,
      {bool includeDerived = false}) async {
    if (!exists) return null;
    exists = false;
    purged.add(id);
    return BrainPurgeResult(
      kind: BrainPurgeKind.values.byName(kind.name),
      id: id,
      removedLinks: 0,
      purgedItems: ['${kind.name}:$id'],
      cleanedReferences: 0,
      referenceCleanupError: null,
    );
  }
}

void main() {
  final server7 = BrainStoreRef.server(_mem, 7);

  group('سجل أثر الحذف (BrainDeletionTombstoneLog)', () {
    late InMemoryBrainDeletionTombstoneStore store;
    late BrainDeletionTombstoneLog log;
    setUp(() {
      store = InMemoryBrainDeletionTombstoneStore();
      var tick = 0;
      log = BrainDeletionTombstoneLog(
        store: store,
        clock: () => DateTime.utc(2026, 11, 21).add(Duration(seconds: tick++)),
      );
    });

    test('يسجّل أثراً بمرجع الهاتف والخادم والهوية المشتركة', () async {
      final r = await log.register(
        kind: _mem,
        refs: [BrainStoreRef.phone(_mem, 'p1'), server7],
        sharedId: 'idn-1',
      );
      expect(r.created, isTrue);
      expect(await log.isDeleted(_mem, refs: [server7]), isTrue);
      expect(
          await log.isDeleted(_mem, refs: [BrainStoreRef.phone(_mem, 'p1')]),
          isTrue);
      expect(await log.isDeleted(_mem, sharedId: 'idn-1'), isTrue);
    });

    test('لا يخلط الأنواع ولا الأماكن ولا المعرّفات', () async {
      await log.register(kind: _mem, refs: [server7]);
      expect(await log.isDeleted(_skill, refs: [BrainStoreRef.server(_skill, 7)]),
          isFalse);
      expect(await log.isDeleted(_mem, refs: [BrainStoreRef.server(_mem, 8)]),
          isFalse);
      expect(await log.isDeleted(_mem, refs: [BrainStoreRef.phone(_mem, '7')]),
          isFalse);
      expect(await log.isDeleted(_mem, sharedId: 'idn-x'), isFalse);
    });

    test('الطلب المكرّر لا ينشئ أثراً ثانياً ويستكمل المراجع فقط', () async {
      final first = await log.register(kind: _mem, refs: [server7]);
      final second = await log.register(kind: _mem, refs: [server7]);
      expect(second.created, isFalse);
      expect(second.tombstone.tombstoneId, first.tombstone.tombstoneId);
      final third = await log.register(
          kind: _mem,
          refs: [server7, BrainStoreRef.phone(_mem, 'p1')],
          sharedId: 'idn-1');
      expect(third.created, isFalse);
      expect(third.tombstone.refs.length, 2);
      expect(third.tombstone.sharedIds, ['idn-1']);
      expect((await log.all()).length, 1);
      // الأقدم يحكم
      expect(third.tombstone.requestId, first.tombstone.requestId);
      expect(third.tombstone.deletedAt, first.tombstone.deletedAt);
    });

    test('معرّف الطلب نفسه هو الطلب المكرّر نفسه', () async {
      await log.register(kind: _mem, refs: [server7], requestId: 'r1');
      final again = await log.register(
          kind: _mem, refs: [BrainStoreRef.server(_mem, 9)], requestId: 'r1');
      expect(again.created, isFalse);
      expect((await log.all()).length, 1);
    });

    test('طلب يجسّر أثرين يدمجهما في الأقدم', () async {
      await log.register(kind: _mem, refs: [server7]);
      await log.register(
          kind: _mem,
          refs: [BrainStoreRef.phone(_mem, 'p1')],
          sharedId: 'idn-1');
      expect((await log.all()).length, 2);
      final merged = await log.register(
          kind: _mem,
          refs: [server7, BrainStoreRef.phone(_mem, 'p1')],
          sharedId: 'idn-1');
      expect(merged.created, isFalse);
      expect((await log.all()).length, 1);
      expect(merged.tombstone.refs.length, 2);
    });

    test('assertNotDeleted يرمي للمحذوف فقط', () async {
      await log.register(kind: _mem, refs: [server7], sharedId: 'idn-1');
      await expectLater(
          log.assertNotDeleted(_mem, refs: [server7]),
          throwsA(isA<BrainItemDeletedException>()));
      await expectLater(
          log.assertNotDeleted(_mem, sharedId: 'idn-1'),
          throwsA(isA<BrainItemDeletedException>()));
      await log.assertNotDeleted(_mem,
          refs: [BrainStoreRef.server(_mem, 8)], sharedId: 'idn-2');
    });

    test('تسجيل متزامن لا ينتج أثرين', () async {
      final rs = await Future.wait([
        log.register(kind: _mem, refs: [server7]),
        log.register(kind: _mem, refs: [server7]),
        log.register(kind: _mem, refs: [server7]),
      ]);
      expect(rs.where((r) => r.created).length, 1);
      expect((await log.all()).length, 1);
    });

    test('مراجع فارغة أو من نوع آخر أو معرّف غير صالح تُرفض', () async {
      expect(() => log.register(kind: _mem, refs: []), throwsArgumentError);
      expect(
          () => log.register(
              kind: _mem, refs: [BrainStoreRef.server(_skill, 1)]),
          throwsArgumentError);
      expect(() => log.register(kind: _mem, refs: [server7], sharedId: ' '),
          throwsArgumentError);
    });

    test('لا يُحفظ أي محتوى؛ JSON يحوي المعرّفات فقط', () async {
      final r = await log.register(
          kind: _mem, refs: [BrainStoreRef.phone(_mem, 'p1')], sharedId: 'idn-1');
      final json = r.tombstone.toJson();
      expect(json.keys.toSet(), {
        'tombstoneId',
        'kind',
        'refs',
        'sharedIds',
        'requestId',
        'deletedAt'
      });
    });
  });

  group('ملف الأثر (FileBrainDeletionTombstoneStore)', () {
    late Directory tmp;
    late FileBrainDeletionTombstoneStore file;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('idrici_tomb_');
      file = FileBrainDeletionTombstoneStore(baseDirectory: () async => tmp);
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('يصمد لإعادة الفتح ويحفظ المعرّفات الأصلية', () async {
      await BrainDeletionTombstoneLog(store: file).register(
          kind: _mem,
          refs: [BrainStoreRef.phone(_mem, 'p1'), server7],
          sharedId: 'idn-1');
      final reopened = BrainDeletionTombstoneLog(
          store: FileBrainDeletionTombstoneStore(baseDirectory: () async => tmp));
      final t = (await reopened.all()).single;
      expect(t.refs.map((r) => r.key), ['phone:p1', 'server:7']);
      expect(t.sharedIds, ['idn-1']);
      expect(await reopened.isDeleted(_mem, refs: [server7]), isTrue);
    });

    test('الملف التالف يرمي ولا يُعدّ غير محذوف (فشل مغلق)', () async {
      File('${tmp.path}${Platform.pathSeparator}'
              '${FileBrainDeletionTombstoneStore.fileName}')
          .writeAsStringSync('{ not json');
      final log = BrainDeletionTombstoneLog(store: file);
      await expectLater(log.isDeleted(_mem, refs: [server7]),
          throwsA(isA<BrainDeletionStoreException>()));
    });

    test('سجل غير مقروء داخل ملف سليم يرمي ولا يُتجاهل', () async {
      File('${tmp.path}${Platform.pathSeparator}'
              '${FileBrainDeletionTombstoneStore.fileName}')
          .writeAsStringSync('{"version":1,"items":[{"tombstoneId":"x"}]}');
      await expectLater(file.readAll(),
          throwsA(isA<BrainDeletionStoreException>()));
    });
  });

  group('السجل المعلّق: هدف الحذف (BrainPendingStateLog)', () {
    late BrainPendingStateLog log;
    setUp(() {
      var tick = 0;
      log = BrainPendingStateLog(
        store: InMemoryBrainPendingStore(),
        serverSupportsStateChange: true,
        clock: () => DateTime.utc(2026, 11, 21).add(Duration(seconds: tick++)),
      );
    });

    test('الحذف يستبدل تعطيلاً معلّقاً للنسخة نفسها', () async {
      await log.record(server7, BrainPendingTarget.disabled);
      final purge = await log.record(server7, BrainPendingTarget.purged);
      expect((await log.pending()).single.changeId, purge.changeId);
    });

    test('لا تعطيل ولا تفعيل بعد حذف معلّق أو مؤكَّد', () async {
      final purge = await log.record(server7, BrainPendingTarget.purged);
      for (final t in [BrainPendingTarget.disabled, BrainPendingTarget.active]) {
        await expectLater(
            log.record(server7, t),
            throwsA(isA<BrainPendingRefusedException>().having(
                (e) => e.refusal, 'refusal', BrainPendingRefusal.itemDeleted)));
      }
      await log.markApplied(purge.changeId);
      await expectLater(log.record(server7, BrainPendingTarget.active),
          throwsA(isA<BrainPendingRefusedException>()));
      expect((await log.pending()), isEmpty);
    });

    test('الحذف الفاشل لا يمنع إعادة الطلب', () async {
      final p = await log.record(server7, BrainPendingTarget.purged);
      await log.markFailed(p.changeId, 'x');
      await log.record(server7, BrainPendingTarget.purged, changeId: 'again');
      expect((await log.pending()).single.changeId, 'again');
    });
  });

  group('المنسّق: حذف نسخة الخادم', () {
    late Directory tmp;
    late BrainStorage storage;
    late MemoryRepository memories;
    late BrainPendingStateLog pending;
    late BrainDeletionTombstoneLog tombs;
    late _FakeServer server;
    late BrainStateCoordinator coordinator;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('idrici_del_');
      storage = BrainStorage(
        provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
      );
      await storage.initialize();
      memories = MemoryRepository(storage.database);
      var tick = 0;
      DateTime clock() =>
          DateTime.utc(2026, 11, 21).add(Duration(seconds: tick++));
      pending = BrainPendingStateLog(
        store: InMemoryBrainPendingStore(),
        serverSupportsStateChange: true,
        clock: clock,
      );
      tombs = BrainDeletionTombstoneLog(
          store: InMemoryBrainDeletionTombstoneStore(), clock: clock);
      server = _FakeServer();
      coordinator = BrainStateCoordinator(
        disabler: BrainItemDisabler(storage: storage),
        log: pending,
        server: server,
        tombstones: tombs,
      );
    });
    tearDown(() {
      storage.close();
      tmp.deleteSync(recursive: true);
    });

    test('متصل: يُرسل مرة ويُعلَّم مؤكَّداً', () async {
      await tombs.register(kind: _mem, refs: [server7], sharedId: 'idn-1');
      expect(await coordinator.requestServerPurge(_mem, 7),
          BrainStateOutcome.serverApplied);
      expect(server.purges, ['memory/server:7']);
      expect(server.requestIds.single, (await tombs.all()).single.requestId);
      expect(server.sharedIds.single, 'idn-1');
      expect(await pending.pending(), isEmpty);
    });

    test('منقطع: معلّق ثم يُرسل عند عودة الاتصال بمعرّف الطلب نفسه', () async {
      await tombs.register(kind: _mem, refs: [server7]);
      server.online = false;
      expect(await coordinator.requestServerPurge(_mem, 7),
          BrainStateOutcome.serverPending);
      expect((await pending.pending()).single.target,
          BrainPendingTarget.purged);
      expect(await coordinator.flushPending(), 0);
      server.online = true;
      expect(await coordinator.flushPending(), 1);
      expect(server.purges.length, 1);
      expect(await pending.pending(), isEmpty);
    });

    test('تكرار الطلب بعد التأكيد لا يرسل ولا ينشئ سجلاً', () async {
      await coordinator.requestServerPurge(_mem, 7);
      final before = (await pending.all()).length;
      expect(await coordinator.requestServerPurge(_mem, 7),
          BrainStateOutcome.serverApplied);
      expect(server.purges.length, 1);
      expect((await pending.all()).length, before);
    });

    test('تكرار الطلب أثناء التعليق لا ينشئ سجلاً ثانياً', () async {
      server.online = false;
      await coordinator.requestServerPurge(_mem, 7);
      await coordinator.requestServerPurge(_mem, 7);
      expect((await pending.pending()).length, 1);
      expect((await pending.all()).length, 1);
    });

    test('ردّ «محذوف/غير موجود» نجاح لا فشل (الحذف المكرر)', () async {
      server.gone = true;
      expect(await coordinator.requestServerPurge(_mem, 7),
          BrainStateOutcome.serverApplied);
      expect(await pending.pending(), isEmpty);
    });

    test('المعلّق الذي يردّ الخادم بأنه غير موجود يُعلَّم مؤكَّداً', () async {
      server.online = false;
      await coordinator.requestServerPurge(_mem, 7);
      server.online = true;
      server.gone = true;
      expect(await coordinator.flushPending(), 1);
      expect(await pending.pending(), isEmpty);
    });

    test('رفض الخادم يفشل ويُسجَّل فاشلاً، وإعادة الطلب تسجّل محاولة جديدة',
        () async {
      server.reject = true;
      await expectLater(
          coordinator.requestServerPurge(_mem, 7, phoneDeleted: true),
          throwsA(isA<BrainStateSyncException>()
              .having((e) => e.failure, 'failure',
                  BrainStateFailure.serverRejected)
              .having((e) => e.phoneApplied, 'phoneApplied', true)));
      expect(await pending.pending(), isEmpty);
      server.reject = false;
      expect(await coordinator.requestServerPurge(_mem, 7),
          BrainStateOutcome.serverApplied);
      expect(server.purges.length, 1);
    });

    test('المعرفة ليس لها نسخة خادم', () {
      expect(
          () => coordinator.requestServerPurge(BrainDisableKind.knowledge, 1),
          throwsA(isA<BrainPendingRefusedException>()));
    });

    test('لا تعطيل ولا تفعيل لعنصر محذوف (هاتف أو خادم)', () async {
      final m = memories.create(content: 'ذكرى');
      await tombs.register(
          kind: _mem, refs: [BrainStoreRef.phone(_mem, m.id), server7]);
      for (final enable in [false, true]) {
        await expectLater(
            enable
                ? coordinator.enable(_mem, phoneId: m.id, serverId: 7)
                : coordinator.disable(_mem, phoneId: m.id, serverId: 7),
            throwsA(isA<BrainStateSyncException>().having((e) => e.failure,
                'failure', BrainStateFailure.itemDeleted)));
      }
      await expectLater(coordinator.enable(_mem, serverId: 7),
          throwsA(isA<BrainStateSyncException>()));
      expect(server.others, isEmpty);
      expect(await pending.all(), isEmpty);
    });

    test('تعطيل معلّق سبق الحذف لا يُرسل بعد صيرورة العنصر محذوفاً', () async {
      server.online = false;
      await coordinator.disable(_mem, serverId: 7);
      expect((await pending.pending()).length, 1);
      await tombs.register(kind: _mem, refs: [server7]);
      server.online = true;
      expect(await coordinator.flushPending(), 0);
      expect(server.others, isEmpty);
      expect(await pending.pending(), isEmpty);
    });
  });

  group('خدمة تسجيل الطلب (BrainDeletionRequestService)', () {
    late Directory tmp;
    late BrainStorage storage;
    late MemoryRepository memories;
    late BrainPendingStateLog pending;
    late BrainDeletionTombstoneLog tombs;
    late _FakeServer server;
    late BrainStateCoordinator coordinator;
    late BrainIdentityLinker linker;

    BrainDeletionRequestService service(BrainDeletionPhoneGateway phone,
            {BrainBackupRemover? backupRemover}) =>
        BrainDeletionRequestService(
          tombstones: tombs,
          coordinator: coordinator,
          phone: phone,
          linkReader: linker.readLink,
          phoneCopyLookup: linker.phoneCopiesClaiming,
          backupRemover: backupRemover,
        );

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('idrici_svc_');
      storage = BrainStorage(
        provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
      );
      await storage.initialize();
      memories = MemoryRepository(storage.database);
      var tick = 0;
      DateTime clock() =>
          DateTime.utc(2026, 11, 21).add(Duration(seconds: tick++));
      pending = BrainPendingStateLog(
        store: InMemoryBrainPendingStore(),
        serverSupportsStateChange: true,
        clock: clock,
      );
      tombs = BrainDeletionTombstoneLog(
          store: InMemoryBrainDeletionTombstoneStore(), clock: clock);
      server = _FakeServer();
      coordinator = BrainStateCoordinator(
        disabler: BrainItemDisabler(storage: storage),
        log: pending,
        server: server,
        tombstones: tombs,
      );
      linker = BrainIdentityLinker(
        storage: storage,
        deletedCheck: (k, refs, s) =>
            tombs.isDeleted(k, refs: refs, sharedId: s),
      );
    });
    tearDown(() {
      storage.close();
      tmp.deleteSync(recursive: true);
    });

    test('نسخة هاتف مرتبطة صراحةً: أثر + حذف الهاتف فعلياً + حذف الخادم',
        () async {
      final m = memories.create(content: 'ذكرى سرية فريدة');
      final link = await linker.linkToServer(_mem, m.id, 7, sharedId: 'idn-1');
      final svc = service(BrainItemPurgerGateway(BrainItemPurger(storage: storage)));
      final r = await svc.request(_mem, phoneId: m.id);

      expect(r.createdTombstone, isTrue);
      expect(r.phoneDeleted, isTrue);
      expect(r.serverOutcome, BrainStateOutcome.serverApplied);
      expect(r.tombstone.sharedIds, [link.sharedId]);
      expect(r.tombstone.refs.map((x) => x.key), ['phone:${m.id}', 'server:7']);
      expect(memories.getById(m.id), isNull);
      expect(server.purges, ['memory/server:7']);
      expect(server.sharedIds.single, 'idn-1');
    });

    test('من نسخة الخادم: تُحذف نسخة الهاتف المرتبطة الوحيدة معها', () async {
      final m = memories.create(content: 'ذكرى');
      await linker.linkToServer(_mem, m.id, 7, sharedId: 'idn-1');
      final svc = service(BrainItemPurgerGateway(BrainItemPurger(storage: storage)));
      final r = await svc.request(_mem, serverId: 7);
      expect(r.phoneDeleted, isTrue);
      expect(memories.getById(m.id), isNull);
      expect(r.tombstone.refs.length, 2);
    });

    test('نسختا هاتف تدّعيان الخادم نفسه: لا يُحذف أي منهما تلقائياً', () async {
      final a = memories.create(content: 'أ');
      final b = memories.create(content: 'ب');
      await linker.linkToServer(_mem, a.id, 7, sharedId: 'idn-a');
      // ادّعاء مكرر بكتابة العلامة مباشرة (الـlinker يرفضه)
      memories.update(b.id, metadata: {
        'identity': {
          'sharedId': 'idn-b',
          'links': [
            {'store': 'server', 'id': '7'}
          ]
        }
      }, expectedUpdatedAt: memories.getRequired(b.id).updatedAt);
      final svc = service(BrainItemPurgerGateway(BrainItemPurger(storage: storage)));
      final r = await svc.request(_mem, serverId: 7);
      expect(r.phoneDeleted, isFalse);
      expect(memories.getById(a.id), isNotNull);
      expect(memories.getById(b.id), isNotNull);
      expect(server.purges.length, 1);
    });

    test('تعارض بين serverId المعطى والرابط يُرفض قبل أي تسجيل', () async {
      final m = memories.create(content: 'ذكرى');
      await linker.linkToServer(_mem, m.id, 7);
      final svc = service(BrainItemPurgerGateway(BrainItemPurger(storage: storage)));
      await expectLater(svc.request(_mem, phoneId: m.id, serverId: 8),
          throwsA(isA<BrainDeletionRefusedException>()));
      expect(await tombs.all(), isEmpty);
      expect(memories.getById(m.id), isNotNull);
      expect(server.purges, isEmpty);
    });

    test('المنع بمهمة نشطة يُرفض قبل تسجيل الأثر', () async {
      final phone = _FakePhone()..blocked = 'مرتبطة بمهمة قيد التنفيذ';
      final svc = service(phone);
      await expectLater(svc.request(_mem, phoneId: 'p1'),
          throwsA(isA<BrainDeletionRefusedException>()));
      expect(await tombs.all(), isEmpty);
      expect(phone.purged, isEmpty);
    });

    test('منقطع: الأثر والهاتف يُنفَّذان والخادم معلّق ثم يُرسل', () async {
      final phone = _FakePhone();
      final svc = service(phone);
      server.online = false;
      final r = await svc.request(_mem, phoneId: 'p1', serverId: 7);
      expect(r.isServerPending, isTrue);
      expect(r.phoneDeleted, isTrue);
      expect((await pending.pending()).single.target,
          BrainPendingTarget.purged);
      server.online = true;
      expect(await coordinator.flushPending(), 1);
      expect(server.purges.length, 1);
    });

    test('الطلب المكرر آمن: لا أثر ثانٍ ولا إرسال ثانٍ ولا فشل', () async {
      final phone = _FakePhone();
      final svc = service(phone);
      final first = await svc.request(_mem, phoneId: 'p1', serverId: 7);
      final again = await svc.request(_mem, phoneId: 'p1', serverId: 7);
      expect(first.isDuplicate, isFalse);
      expect(again.isDuplicate, isTrue);
      expect(again.createdTombstone, isFalse);
      expect(again.tombstone.tombstoneId, first.tombstone.tombstoneId);
      expect((await tombs.all()).length, 1);
      expect(server.purges.length, 1);
      expect(phone.purged, ['p1']);
    });

    test('المكرر أثناء التعليق لا يضاعف المعلّق', () async {
      final svc = service(_FakePhone());
      server.online = false;
      await svc.request(_mem, phoneId: 'p1', serverId: 7);
      final again = await svc.request(_mem, phoneId: 'p1', serverId: 7);
      expect(again.isServerPending, isTrue);
      expect((await pending.pending()).length, 1);
    });

    test('بعد الحذف لا يُربط ولا يُفعَّل عنصر بديل بالهوية نفسها', () async {
      final m = memories.create(content: 'ذكرى');
      await linker.linkToServer(_mem, m.id, 7, sharedId: 'idn-1');
      await service(BrainItemPurgerGateway(BrainItemPurger(storage: storage)))
          .request(_mem, phoneId: m.id);

      // عنصر جديد بالمحتوى نفسه ليس محذوفاً (معرّف جديد)، لكنه لا يُربط بالمحذوف.
      final fresh = memories.create(content: 'ذكرى');
      expect(fresh.id, isNot(m.id));
      await expectLater(
          linker.linkToServer(_mem, fresh.id, 7),
          throwsA(isA<BrainIdentityLinkException>().having((e) => e.refusal,
              'refusal', BrainIdentityLinkRefusal.itemDeleted)));
      await expectLater(
          linker.linkToServer(_mem, fresh.id, 9, sharedId: 'idn-1'),
          throwsA(isA<BrainIdentityLinkException>()));
      await expectLater(coordinator.enable(_mem, serverId: 7),
          throwsA(isA<BrainStateSyncException>()));
      // ربط آخر غير محذوف يعمل كالمعتاد
      await linker.linkToServer(_mem, fresh.id, 9);
    });

    test('المعرفة: هاتف فقط ولا طلب خادم', () async {
      final svc = service(_FakePhone());
      final r = await svc.request(BrainDisableKind.knowledge, phoneId: 'k1');
      expect(r.serverOutcome, isNull);
      expect(server.purges, isEmpty);
      await expectLater(
          svc.request(BrainDisableKind.knowledge, serverId: 1),
          throwsA(isA<BrainPendingRefusedException>()));
    });

    test('بلا معرّفات يُرفض', () {
      expect(() => service(_FakePhone()).request(_mem), throwsArgumentError);
    });

    test('هاتف غير موجود أصلاً يُعدّ محذوفاً (المحذوف سابقاً)', () async {
      final phone = _FakePhone()..exists = false;
      final r = await service(phone).request(_mem, phoneId: 'gone');
      expect(r.phoneDeleted, isFalse);
      expect(r.createdTombstone, isTrue);
    });

    // ------------------------------------------------ B128A2: حالة كل مصدر

    test('اتصال سليم وتأكيد الخادم: «حُذف نهائياً» وكل المصادر مؤكَّدة', () async {
      final removed = <int?>[];
      final svc = service(_FakePhone(), backupRemover: (k,
          {serverId, sharedId}) async {
        removed.add(serverId);
        return true;
      });
      final r = await svc.request(_mem, phoneId: 'p1', serverId: 7);
      expect(r.phoneStatus, BrainSourceStatus.confirmed);
      expect(r.serverStatus, BrainSourceStatus.confirmed);
      expect(r.backupStatus, BrainSourceStatus.confirmed);
      expect(r.serverResult?.verified, isTrue);
      expect(r.pendingSources, isEmpty);
      expect(r.isFullyDeleted, isTrue);
      expect(r.headline, 'حُذف نهائياً');
      expect(removed, [7]);
    });

    test('انقطاع: الهاتف والنسخة الاحتياطية فوراً والخادم معلّق، بلا «حُذف نهائياً»',
        () async {
      server.online = false;
      final svc = service(_FakePhone(),
          backupRemover: (k, {serverId, sharedId}) async => true);
      final r = await svc.request(_mem, phoneId: 'p1', serverId: 7);
      expect(r.phoneStatus, BrainSourceStatus.confirmed);
      expect(r.backupStatus, BrainSourceStatus.confirmed);
      expect(r.serverStatus, BrainSourceStatus.pending);
      expect(r.pendingSources, [BrainDeletionSource.server]);
      expect(r.isFullyDeleted, isFalse);
      expect(r.headline, isNot(contains('حُذف نهائياً')));
      expect(r.headline, contains('الخادم'));
      expect(r.statusLine, contains('الخادم: معلّق'));
      expect((await pending.pending()).single.target, BrainPendingTarget.purged);

      // عودة الاتصال: يُعاد إرسال المعلّق ويؤكّده الخادم.
      server.online = true;
      expect(await coordinator.flushPending(), 1);
      expect(await pending.pending(), isEmpty);
      expect(server.purges, ['memory/server:7']);
    });

    test('فشل كتابة النسخة الاحتياطية يُبقي ذلك المصدر معلّقاً', () async {
      final svc = service(_FakePhone(),
          backupRemover: (k, {serverId, sharedId}) async => false);
      final r = await svc.request(_mem, phoneId: 'p1', serverId: 7);
      expect(r.pendingSources, [BrainDeletionSource.backup]);
      expect(r.isFullyDeleted, isFalse);
    });

    test('خادم ردّ بنجاح بلا verified: لا تأكيد ولا «حُذف نهائياً»', () async {
      server.unverified = true;
      final svc = service(_FakePhone());
      await expectLater(svc.request(_mem, phoneId: 'p1', serverId: 7),
          throwsA(isA<BrainStateSyncException>()));
      expect(await pending.pending(), isEmpty);
      expect(await coordinator.serverStates(), isEmpty); // failed لا يُحسب
      // إعادة المحاولة بعد أن يؤكّد الخادم تنجح بمحاولة جديدة.
      server.unverified = false;
      final r = await svc.request(_mem, serverId: 7);
      expect(r.serverStatus, BrainSourceStatus.confirmed);
      expect(r.serverResult?.verified, isTrue);
    });

    test('إعادة الإرسال المعلّقة تتحقق من تأكيد الخادم', () async {
      server.online = false;
      final svc = service(_FakePhone());
      await svc.request(_mem, serverId: 7);
      server.online = true;
      server.unverified = true;
      expect(await coordinator.flushPending(), 0);
      expect(await pending.pending(), isEmpty); // failed: لا يُعدّ مؤكَّداً
      final states = await coordinator.serverStates();
      expect(states, isEmpty);
    });

    test('نتيجة الخادم الفعلية تُعاد من المنسّق', () async {
      final report = await coordinator.requestServerPurgeReport(_mem, 7);
      expect(report.outcome, BrainStateOutcome.serverApplied);
      expect(report.result?.verified, isTrue);
    });

    test('بلا نسخة هاتف ولا نسخة احتياطية: مصادر «لا نسخة» لا تمنع الاكتمال',
        () async {
      final r = await service(_FakePhone()).request(_mem, serverId: 7);
      expect(r.phoneStatus, BrainSourceStatus.notApplicable);
      expect(r.backupStatus, BrainSourceStatus.notApplicable);
      expect(r.isFullyDeleted, isTrue);
    });
  });

  group('LocalBackup.restoreMissing لا يستعيد المحذوف (B128A2)', () {
    late Directory tmp;
    late BrainDeletionTombstoneLog tombs;
    late _FakeBackupApi api;
    late LocalBackup backup;

    Map<String, dynamic> item(int id, String text, {String? shared}) => {
          'id': id,
          'content': text,
          if (shared != null) 'shared_id': shared,
        };

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('idrici_bk_');
      tombs = BrainDeletionTombstoneLog(
          store: InMemoryBrainDeletionTombstoneStore());
      api = _FakeBackupApi();
      LocalBackup make() => LocalBackup(
            baseDirectory: () async => tmp,
        uploadConsent: () async => true, // C5B3
        brainUploadConsent: () async => true, // C5B5
            deletedCheck: (kind, {serverId, sharedId}) => tombs.isDeleted(
              kind,
              refs: [
                if (serverId != null) BrainStoreRef.server(kind, serverId)
              ],
              sharedId: sharedId,
            ),
          );
      // نسخة قديمة فيها ذكريات 1 و2 (2 ستُحذف لاحقاً) وهوية مشتركة للمهارة.
      api.backupData = {
        'conversations': [],
        'memories': [item(1, 'باقية'), item(2, 'محذوفة')],
        'experiences': [item(5, 'تجربة', shared: 'idn-x')],
        'skills': [item(9, 'مهارة')],
        'server_time': 100.0,
      };
      backup = make();
      await backup.pull(api);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      api.backupData = {
        'conversations': [],
        'memories': [],
        'experiences': [],
        'skills': [],
      };
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('خادم فارغ + نسخة قديمة: يُستعاد غير المحذوف فقط', () async {
      await tombs.register(
          kind: _mem, refs: [BrainStoreRef.server(_mem, 2)]);
      await backup.restoreMissing(api);
      final restored = api.restored.single;
      expect((restored['memories'] as List).map((m) => (m as Map)['id']), [1]);
      expect(restored['skills'], isNotNull);
    });

    test('الهوية المشتركة تكفي لمنع الاستعادة (بلا تشابه نصي)', () async {
      await tombs.register(
          kind: BrainDisableKind.experience,
          refs: [BrainStoreRef.server(BrainDisableKind.experience, 77)],
          sharedId: 'idn-x');
      await backup.restoreMissing(api);
      expect(api.restored.single.containsKey('experiences'), isFalse);
    });

    test('حذف معلّق على الخادم (أثر مسجَّل) يمنع الاستعادة أيضاً', () async {
      await tombs.register(
          kind: BrainDisableKind.skill,
          refs: [BrainStoreRef.server(BrainDisableKind.skill, 9)]);
      await backup.restoreMissing(api);
      expect(api.restored.single.containsKey('skills'), isFalse);
    });

    test('نص مطابق بمعرّف آخر ليس هو المحذوف (الهوية لا النص)', () async {
      await tombs.register(
          kind: _mem, refs: [BrainStoreRef.server(_mem, 99)]);
      await backup.restoreMissing(api);
      expect((api.restored.single['memories'] as List).length, 2);
    });

    test('removeDeletedItem يزيلها من الملف نفسه فلا تعود بعد إعادة التحميل',
        () async {
      expect(await backup.removeDeletedItem(_mem, serverId: 2), isTrue);
      await tombs.register(
          kind: _mem, refs: [BrainStoreRef.server(_mem, 2)]);
      final fresh = LocalBackup(
        baseDirectory: () async => tmp,
        uploadConsent: () async => true, // C5B3
        brainUploadConsent: () async => true, // C5B5
        deletedCheck: (kind, {serverId, sharedId}) => tombs.isDeleted(kind,
            refs: [if (serverId != null) BrainStoreRef.server(kind, serverId)]),
      );
      await fresh.load();
      await fresh.restoreMissing(api);
      final ids = (api.restored.single['memories'] as List)
          .map((m) => (m as Map)['id'])
          .toList();
      expect(ids, [1]);
    });

    test('سجل آثار غير مقروء: يفشل مغلقاً ولا يُرسل شيء', () async {
      final broken = LocalBackup(
        baseDirectory: () async => tmp,
        uploadConsent: () async => true, // C5B3
        brainUploadConsent: () async => true, // C5B5
        deletedCheck: (kind, {serverId, sharedId}) async =>
            throw BrainDeletionStoreException('corrupt'),
      );
      await broken.load();
      await expectLater(broken.restoreMissing(api),
          throwsA(isA<BrainDeletionStoreException>()));
      expect(api.restored, isEmpty);
    });

    test('pull لا يُعيد محذوفاً ما زال الخادم يعرضه (حذف معلّق)', () async {
      await tombs.register(
          kind: _mem, refs: [BrainStoreRef.server(_mem, 2)]);
      api.backupData = {
        'conversations': [],
        'memories': [item(1, 'باقية'), item(2, 'محذوفة')],
        'server_time': 200.0,
      };
      await backup.pull(api);
      api.backupData = {'conversations': [], 'memories': []};
      await backup.restoreMissing(api);
      final ids = (api.restored.single['memories'] as List)
          .map((m) => (m as Map)['id'])
          .toList();
      expect(ids, [1]);
    });
  });
}

class _FakeBackupApi extends Fake implements ChatApi {
  Map<String, dynamic> backupData = {};
  final List<Map<String, dynamic>> restored = [];

  @override
  Future<List<SavedConversation>> listConversations() async => [];

  @override
  Future<Map<String, dynamic>> backup({
    double? since,
    bool includeConversations = true,
  }) async =>
      Map<String, dynamic>.from(backupData);

  @override
  Future<Map<String, dynamic>> restore(Map<String, dynamic> data) async {
    restored.add(data);
    return {};
  }
}
