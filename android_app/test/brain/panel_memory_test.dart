import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_disable.dart';
import 'package:idrici_ai/brain/brain_item_disabler.dart';
import 'package:idrici_ai/brain/brain_item_purger.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/memory_reader.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/brain/panel_memory.dart';
import 'package:idrici_ai/chat_api.dart';

// اختبارات B122: دمج ذكريات الهاتف المحلية في قسم «الذكريات» بلوحة «مخ الوكيل».
// الحالة: كُتبت ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK). الفحوص
// نفسها على مستوى SQL شُغّلت فعلياً بـ tools/check_panel_memories.py.
// للتشغيل: cd android_app && flutter test test/brain/panel_memory_test.dart

void main() {
  late Directory tmp;
  late BrainStorage storage;
  late MemoryRepository memories;
  late MemoryReader reader;
  late BrainItemDisabler disabler;
  late BrainItemPurger purger;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('idrici_panel_mem_');
    storage = BrainStorage(
      provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
    );
    await storage.initialize();
    memories = MemoryRepository(storage.database);
    reader = MemoryReader(storage: storage);
    disabler = BrainItemDisabler(storage: storage);
    purger = BrainItemPurger(storage: storage);
  });

  tearDown(() {
    storage.close();
    tmp.deleteSync(recursive: true);
  });

  group('MemoryReader', () {
    test('يجلب النشطة والمعطلة معاً ويستثني المؤرشفة', () async {
      final a = memories.create(content: 'ذكرى نشطة');
      final b = memories.create(content: 'ذكرى معطلة');
      final c = memories.create(content: 'ذكرى مؤرشفة');
      memories.disable(b.id);
      memories.archive(c.id);

      final snap = await reader.loadManageable();
      final ids = snap.items.map((m) => m.id).toSet();
      expect(ids, {a.id, b.id});
      expect(snap.total, 2);
      expect(snap.items.firstWhere((m) => m.id == b.id).isDisabled, isTrue);
      expect(snap.items.firstWhere((m) => m.id == a.id).isDisabled, isFalse);
    });

    test('لا يكتب شيئاً: العدد نفسه بعد القراءة مرتين', () async {
      memories.create(content: 'واحدة');
      await reader.loadManageable();
      await reader.loadManageable();
      expect(memories.count(), 1);
    });

    test('يرمي الخطأ الفعلي إن تعذّر فتح القاعدة (لا قائمة فارغة)', () async {
      final failing = BrainStorage(
        provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
        opener: (_) => throw StateError('فشل مفتعل في الفتح'),
      );
      await expectLater(
        MemoryReader(storage: failing).loadManageable(),
        throwsA(isA<StateError>()),
      );
      failing.close();
    });
  });

  group('PanelMemory.merge', () {
    const server = SavedMemory(
      id: 7,
      content: 'ذكرى خادم',
      category: 'learned',
    );

    test('يميّز المصدر ويفصل المعرّفات المتطابقة نصاً', () {
      final local = memories.create(content: 'ذكرى هاتف', id: '7');
      final out = PanelMemory.merge(server: [server], local: [local]);
      expect(out.length, 2);
      expect(out.map((e) => e.key).toSet(), {'server:7', 'phone:7'});
      final s = out.firstWhere((e) => e.isServer);
      final p = out.firstWhere((e) => e.isPhone);
      expect(s.origin.arabicLabel, 'الخادم');
      expect(p.origin.arabicLabel, 'الهاتف');
      expect(s.serverId, 7);
      expect(s.localId, isNull);
      expect(p.localId, '7');
      expect(p.serverId, isNull);
    });

    test('لا يكرر العنصر نفسه عند تمرير المدخلات مرتين', () {
      final local = memories.create(content: 'هاتف');
      final out = PanelMemory.merge(
        server: [server, server],
        local: [local, local],
      );
      expect(out.length, 2);
    });

    test('نصّان متطابقان في مصدرين يبقيان عنصرين مستقلين', () {
      final local = memories.create(content: 'ذكرى خادم');
      final out = PanelMemory.merge(server: [server], local: [local]);
      expect(out.length, 2);
    });

    test('الحالة والنوع والمصدر حسب المتوفر', () {
      final m = memories.create(content: 'x', type: 'preference');
      memories.disable(m.id);
      final fresh = memories.getRequired(m.id);
      final p = PanelMemory.fromLocal(fresh);
      expect(p.activity, BrainItemActivity.disabled);
      expect(p.typeLabel, 'تفضيل');
      expect(p.provenanceLabel, 'أضفتَها أنت');
      expect(p.createdAt, isNotNull);

      final s = PanelMemory.fromServer(server);
      expect(s.activity, isNull);
      expect(s.createdAt, isNull);
      expect(s.typeLabel, 'متعلَّمة');
    });
  });

  group('التعطيل والحذف عبر الخدمتين الحاليتين', () {
    test('تعطيل ثم إعادة تفعيل ثم حذف نهائي', () async {
      final m = memories.create(content: 'للإدارة');

      await disabler.disable(BrainDisableKind.memory, m.id);
      var snap = await reader.loadManageable();
      expect(snap.items.single.isDisabled, isTrue);

      await disabler.enable(BrainDisableKind.memory, m.id);
      snap = await reader.loadManageable();
      expect(snap.items.single.isDisabled, isFalse);

      final plan = await purger.plan(BrainPurgeKind.memory, m.id);
      expect(plan.isBlocked, isFalse);
      await purger.purge(BrainPurgeKind.memory, m.id, confirm: true);
      snap = await reader.loadManageable();
      expect(snap.items, isEmpty);
      expect(memories.getById(m.id), isNull);
    });

    test('الحذف بلا تأكيد مرفوض ولا يحذف شيئاً', () async {
      final m = memories.create(content: 'باقية');
      await expectLater(
        purger.purge(BrainPurgeKind.memory, m.id, confirm: false),
        throwsA(isA<BrainPurgeRefusedException>()),
      );
      expect(memories.getById(m.id), isNotNull);
    });
  });
}
