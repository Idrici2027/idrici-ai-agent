import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_disable.dart';
import 'package:idrici_ai/brain/brain_experience.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/experience_reader.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/panel_experience.dart';
import 'package:idrici_ai/chat_api.dart';

// اختبارات B123: توحيد عرض تجارب الخادم والهاتف في قسم «التجارب».
// الحالة: كُتبت ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK). الفحوص
// نفسها على مستوى SQL شُغّلت فعلياً بـ tools/check_panel_experiences.py.
// للتشغيل: cd android_app && flutter test test/brain/panel_experience_test.dart

SavedExperience server(int id,
        {String category = 'useful', double created = 1790000000}) =>
    SavedExperience.fromJson({
      'id': id,
      'title': 'خادم $id',
      'content': 'محتوى',
      'category': category,
      'outcome': 'نجحت',
      'conversation_id': null,
      'created': created,
      'updated': created,
    });

void main() {
  late Directory tmp;
  late BrainStorage storage;
  late ExperienceRepository experiences;
  late ExperienceReader reader;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('idrici_panel_exp_');
    storage = BrainStorage(
      provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
    );
    await storage.initialize();
    experiences = ExperienceRepository(storage.database);
    reader = ExperienceReader(storage: storage);
  });

  tearDown(() {
    storage.close();
    tmp.deleteSync(recursive: true);
  });

  group('SavedExperience.fromJson', () {
    test('يقرأ حقول الخادم كما هي', () {
      final e = SavedExperience.fromJson({
        'id': 7,
        'title': 'ع',
        'content': 'م',
        'category': 'failed',
        'outcome': 'فشلت',
        'conversation_id': 'c-1',
        'created': 1790000000.5,
        'updated': 1790000100.0,
      });
      expect(e.id, 7);
      expect(e.category, 'failed');
      expect(e.outcome, 'فشلت');
      expect(e.conversationId, 'c-1');
      expect(e.createdAt!.isUtc, isTrue);
      expect(e.updatedAt!.isAfter(e.createdAt!), isTrue);
    });

    test('الحقول الغائبة لا تنهار: التاريخ null والحالة الافتراضية مقترحة', () {
      final e = SavedExperience.fromJson({'id': 1, 'title': 'ع', 'content': 'م'});
      expect(e.createdAt, isNull);
      expect(e.category, 'proposed');
      expect(e.conversationId, isNull);
    });
  });

  group('PanelExperience.merge', () {
    test('تجربة الخادم والهاتف عنصران مستقلان بمعرّفين منفصلين', () async {
      final p = experiences.create(title: 'هاتف', content: 'محتوى');
      final view = (await reader.loadRecent()).items.single;
      final merged = PanelExperience.merge(
        server: [server(1)],
        phone: [view],
      );
      expect(merged.length, 2);
      final s = merged.firstWhere((x) => x.isServer);
      final ph = merged.firstWhere((x) => x.isPhone);
      expect(s.serverId, 1);
      expect(s.localId, isNull);
      expect(ph.localId, p.id);
      expect(ph.serverId, isNull);
      expect(s.key, 'server:1');
      expect(ph.key, 'phone:${p.id}');
    });

    test('معرّف هاتف نصّه «1» لا يتصادم مع معرّف خادم 1', () async {
      experiences.create(id: '1', title: 'هاتف', content: 'محتوى');
      final view = (await reader.loadRecent()).items.single;
      final merged = PanelExperience.merge(server: [server(1)], phone: [view]);
      expect(merged.map((x) => x.key).toSet(), {'server:1', 'phone:1'});
    });

    test('تكرار القراءة نفسها لا يكرر العرض', () async {
      experiences.create(title: 'هاتف', content: 'محتوى');
      final view = (await reader.loadRecent()).items.single;
      final merged = PanelExperience.merge(
        server: [server(1), server(1)],
        phone: [view, view],
      );
      expect(merged.length, 2);
    });

    test('يحتفظ بمصدر التعلم الأصلي للهاتف دون تخمين للخادم', () async {
      experiences.create(
        title: 'مستخلصة',
        content: 'محتوى',
        source: ExperienceSource.extracted,
      );
      final view = (await reader.loadRecent()).items.single;
      final merged = PanelExperience.merge(server: [server(1)], phone: [view]);
      expect(merged.firstWhere((x) => x.isPhone).learningSource,
          ExperienceSource.extracted);
      expect(merged.firstWhere((x) => x.isServer).learningSource, isNull);
    });

    test('النشطة والمعطلة: الهاتف يحمل الحالة والخادم بلا تعطيل', () async {
      final a = experiences.create(title: 'نشطة', content: 'محتوى أ');
      final b = experiences.create(title: 'معطلة', content: 'محتوى ب');
      experiences.disable(b.id);
      final snap = await reader.loadRecent();
      final merged = PanelExperience.merge(
        server: [server(1)],
        phone: snap.items,
      );
      expect(
        merged.firstWhere((x) => x.localId == a.id).activity,
        BrainItemActivity.active,
      );
      expect(
        merged.firstWhere((x) => x.localId == b.id).activity,
        BrainItemActivity.disabled,
      );
      expect(merged.firstWhere((x) => x.isServer).activity, isNull);
    });

    test('حالة الخادم غير المعروفة تبقى null ولا تُخمَّن', () {
      final merged = PanelExperience.merge(
        server: [server(1, category: 'مجهولة')],
        phone: const [],
      );
      expect(merged.single.status, isNull);
    });

    test('الترتيب: الأحدث أولاً عبر المصدرين، وثابت عند التعادل', () async {
      experiences.create(title: 'هاتف', content: 'محتوى');
      final view = (await reader.loadRecent()).items.single;
      final future = server(2, created: 4000000000);
      final past = server(3, created: 1000000000);
      final merged = PanelExperience.merge(
        server: [past, future],
        phone: [view],
      );
      expect(merged.first.key, 'server:2');
      expect(merged.last.key, 'server:3');
    });

    test('انقطاع أحد المصدرين يُبقي الآخر كاملاً', () async {
      experiences.create(title: 'هاتف', content: 'محتوى');
      final view = (await reader.loadRecent()).items.single;
      expect(PanelExperience.merge(server: const [], phone: [view]).length, 1);
      expect(
        PanelExperience.merge(server: [server(1)], phone: const []).length,
        1,
      );
    });

    test('الدمج لا يكتب في مستودع الهاتف', () async {
      experiences.create(title: 'هاتف', content: 'محتوى');
      final view = (await reader.loadRecent()).items.single;
      PanelExperience.merge(server: [server(1)], phone: [view]);
      expect(experiences.count(), 1);
    });
  });
}
