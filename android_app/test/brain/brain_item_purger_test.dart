import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_experience.dart';
import 'package:idrici_ai/brain/brain_item_purger.dart';
import 'package:idrici_ai/brain/brain_search.dart';
import 'package:idrici_ai/brain/brain_storage.dart';
import 'package:idrici_ai/brain/brain_storage_location.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/brain/skill_repository.dart';

// اختبارات B121: الحذف النهائي لمعلومات العقل.
// الحالة: كُتبت ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK). الفحوص
// نفسها على مستوى SQL شُغّلت فعلياً بـ tools/check_brain_purge.py.
// للتشغيل: cd android_app && flutter test test/brain/brain_item_purger_test.dart

const String secret = 'رمز-سري-فريد-لا-يتكرر-9f3a';

void main() {
  late Directory tmp;
  late BrainStorage storage;
  late MemoryRepository memories;
  late KnowledgeRepository knowledge;
  late ExperienceRepository experiences;
  late SkillRepository skills;
  late BrainItemPurger purger;
  var notified = 0;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('idrici_purge_');
    storage = BrainStorage(
      provider: InternalBrainLocationProvider(baseDirectory: () async => tmp),
    );
    await storage.initialize();
    final db = storage.database;
    memories = MemoryRepository(db);
    knowledge = KnowledgeRepository(db);
    experiences = ExperienceRepository(db);
    skills = SkillRepository(db);
    notified = 0;
    purger = BrainItemPurger(
      storage: storage,
      onDataChanged: [() => notified++],
    );
  });

  tearDown(() {
    storage.close();
    tmp.deleteSync(recursive: true);
  });

  void addTask(String id, String status) => storage.database.raw.execute(
      'INSERT INTO tasks (id, title, status) VALUES (?, ?, ?)',
      [id, 'مهمة $id', status]);

  group('تأكيد وأنواع مدعومة', () {
    test('بلا confirm لا يُحذف شيء', () async {
      final m = memories.create(content: 'ذكرى');
      expect(
        () => purger.purge(BrainPurgeKind.memory, m.id, confirm: false),
        throwsA(isA<BrainPurgeRefusedException>()),
      );
      expect(memories.getById(m.id), isNotNull);
    });

    test('الأنواع الأربعة مدعومة', () {
      expect(BrainItemPurger.supportedKinds, BrainPurgeKind.values.toSet());
    });

    test('معلومة غير موجودة: رفض notFound', () async {
      expect(
        () => purger.plan(BrainPurgeKind.skill, 'nope'),
        throwsA(isA<BrainPurgeRefusedException>()),
      );
    });
  });

  group('الحذف من المستودع الأصلي', () {
    test('ذكرى نشطة مرتبطة بمعرفة: تُحذف والرابط فقط يُزال', () async {
      final m = memories.create(content: 'ذكرى $secret');
      final k = knowledge.create(
          title: 'معرفة', content: 'نص', memoryIds: [m.id]);
      final r = await purger.purge(BrainPurgeKind.memory, m.id, confirm: true);
      expect(r.removedLinks, 1);
      expect(memories.getById(m.id), isNull);
      expect(knowledge.getById(k.id), isNotNull);
      expect(knowledge.linkedMemoryIds(k.id), isEmpty);
    });

    test('تجربة verified (محمية) تُحذف بعد خفض مؤقت', () async {
      final e = experiences.create(
          title: 'تجربة', content: 'نص', status: ExperienceStatus.verified);
      await purger.purge(BrainPurgeKind.experience, e.id, confirm: true);
      expect(experiences.getById(e.id), isNull);
    });

    test('مهارة نشطة مرتبطة تُحذف وروابطها', () async {
      final k = knowledge.create(title: 'معرفة', content: 'نص');
      final s = skills.create(name: 'مهارة', content: 'خطوات');
      skills.linkKnowledge(s.id, k.id);
      final r = await purger.purge(BrainPurgeKind.skill, s.id, confirm: true);
      expect(r.removedLinks, 1);
      expect(skills.getById(s.id), isNull);
      expect(knowledge.getById(k.id), isNotNull);
    });

    test('بعد الحذف تُبلَّغ مستمعات الذاكرة المؤقتة', () async {
      final m = memories.create(content: 'ذكرى');
      await purger.purge(BrainPurgeKind.memory, m.id, confirm: true);
      expect(notified, 1);
    });
  });

  group('البحث والاسترجاع', () {
    test('المحذوف لا يظهر في البحث حتى مع الكاش المفعّل', () async {
      final db = storage.database;
      final search = BrainSearchService(db, cacheEnabled: true);
      final k = knowledge.create(title: 'عنوان $secret', content: 'نص');
      expect(search.search(secret), isNotEmpty);
      await purger.purge(BrainPurgeKind.knowledge, k.id, confirm: true);
      expect(search.search(secret), isEmpty);
    });
  });

  group('المشتقات والمراجع', () {
    test('حذف تجربة بلا includeDerived: تبقى المعرفة المشتقة بلا مرجع معلّق',
        () async {
      final e = experiences.create(title: 'تجربة', content: 'نص');
      final k = knowledge.create(title: 'درس', content: 'نص', metadata: {
        'origin': {'kind': 'experience', 'experienceId': e.id},
      });
      final r = await purger.purge(BrainPurgeKind.experience, e.id,
          confirm: true);
      expect(r.cleanedReferences, 1);
      final left = knowledge.getRequired(k.id);
      expect((left.metadata['origin'] as Map).containsKey('experienceId'),
          isFalse);
      expect((left.metadata['origin'] as Map)['removed'], isTrue);
    });

    test('includeDerived يحذف المعرفة والمهارات المشتقة', () async {
      final e = experiences.create(title: 'تجربة', content: 'نص');
      final k = knowledge.create(title: 'درس', content: 'نص', metadata: {
        'origin': {'kind': 'experience', 'experienceId': e.id},
      });
      final s = skills.create(name: 'مهارة', metadata: {
        'origin': {'kind': 'experience', 'experienceId': e.id},
      });
      final r = await purger.purge(BrainPurgeKind.experience, e.id,
          confirm: true, includeDerived: true);
      expect(r.purgedItems.length, 3);
      expect(knowledge.getById(k.id), isNull);
      expect(skills.getById(s.id), isNull);
    });

    test('حذف معرفة يزيل معرّفها من lessonKnowledgeIds', () async {
      final k = knowledge.create(title: 'درس', content: 'نص');
      final e = experiences.create(title: 'تجربة', content: 'نص', metadata: {
        'learning': {
          'lessonKnowledgeIds': [k.id, 'other'],
        },
      });
      await purger.purge(BrainPurgeKind.knowledge, k.id, confirm: true);
      final after = experiences.getRequired(e.id);
      expect((after.metadata['learning'] as Map)['lessonKnowledgeIds'],
          ['other']);
    });
  });

  group('سلامة العمليات النشطة', () {
    test('تجربة مرتبطة بمهمة in_progress: رفض ولا يُحذف شيء', () async {
      addTask('t1', 'in_progress');
      final e = experiences.create(
          title: 'تجربة', content: 'نص', taskId: 't1',
          status: ExperienceStatus.verified);
      await expectLater(
        purger.purge(BrainPurgeKind.experience, e.id, confirm: true),
        throwsA(isA<BrainPurgeRefusedException>()),
      );
      final still = experiences.getRequired(e.id);
      expect(still.status, ExperienceStatus.verified); // لم تُخفض حالتها
    });

    test('مهارة مرتبطة بتجربة لمهمة نشطة: رفض', () async {
      addTask('t1', 'in_progress');
      final e = experiences.create(title: 'تجربة', content: 'نص', taskId: 't1');
      final s = skills.create(name: 'مهارة');
      skills.linkExperience(s.id, e.id);
      final plan = await purger.plan(BrainPurgeKind.skill, s.id);
      expect(plan.isBlocked, isTrue);
      expect(
        () => purger.purge(BrainPurgeKind.skill, s.id, confirm: true),
        throwsA(isA<BrainPurgeRefusedException>()),
      );
      expect(skills.getById(s.id), isNotNull);
    });

    test('مهمة منتهية لا تمنع', () async {
      addTask('t2', 'done');
      final e = experiences.create(title: 'تجربة', content: 'نص', taskId: 't2');
      await purger.purge(BrainPurgeKind.experience, e.id, confirm: true);
      expect(experiences.getById(e.id), isNull);
    });

    test('الفحص الخارجي يمنع الحذف', () async {
      final guarded = BrainItemPurger(
        storage: storage,
        executionProbe: (kind, id) async => 'عملية نسخ جارية',
      );
      final m = memories.create(content: 'ذكرى');
      await expectLater(
        guarded.purge(BrainPurgeKind.memory, m.id, confirm: true),
        throwsA(isA<BrainPurgeRefusedException>()),
      );
      expect(memories.getById(m.id), isNotNull);
    });
  });

  group('بقايا المحتوى في الملف', () {
    test('لا يبقى المحتوى المحذوف في ملف القاعدة ولا في WAL', () async {
      final m = memories.create(content: 'ذكرى $secret');
      await purger.purge(BrainPurgeKind.memory, m.id, confirm: true);
      final loc = storage.status.location!;
      final bytes = File(loc.databasePath).readAsBytesSync();
      expect(utf8.decode(bytes, allowMalformed: true).contains(secret), isFalse);
      final wal = File('${loc.databasePath}-wal');
      if (wal.existsSync()) {
        expect(
            utf8
                .decode(wal.readAsBytesSync(), allowMalformed: true)
                .contains(secret),
            isFalse);
      }
    });
  });
}
