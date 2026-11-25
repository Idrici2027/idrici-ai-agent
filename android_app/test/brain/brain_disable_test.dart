import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_disable.dart';
import 'package:idrici_ai/brain/brain_search.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/brain/skill_repository.dart';

// اختبارات B120: تعطيل المعلومات وإعادة تفعيلها.
// الحالة: كُتبت ولم تُشغَّل في بيئة الإعداد (لا Dart ولا Flutter SDK). الفحوص
// نفسها على مستوى SQL شُغّلت فعلياً بـ tools/check_brain_disable.py.

class FakeClock {
  DateTime now = DateTime.utc(2026, 11, 21, 10, 0, 0);
  DateTime call() => now;
  void tick([int ms = 1000]) => now = now.add(Duration(milliseconds: ms));
}

void main() {
  late BrainDatabase brain;
  late FakeClock clock;
  late MemoryRepository memories;
  late KnowledgeRepository knowledge;
  late ExperienceRepository experiences;
  late SkillRepository skills;
  late BrainSearchService search;

  setUp(() {
    brain = BrainDatabase.openInMemory();
    clock = FakeClock();
    memories = MemoryRepository(brain, clock: clock.call);
    knowledge = KnowledgeRepository(brain, clock: clock.call);
    experiences = ExperienceRepository(brain, clock: clock.call);
    skills = SkillRepository(brain, clock: clock.call);
    search = BrainSearchService(brain, clock: clock.call);
  });

  tearDown(() => brain.close());

  group('metadata helpers', () {
    test('only a map counts as disabled', () {
      expect(isBrainDisabled({}), isFalse);
      expect(isBrainDisabled({'disabled': true}), isFalse);
      expect(isBrainDisabled({'disabled': 'yes'}), isFalse);
      expect(isBrainDisabled({'disabled': null}), isFalse);
      expect(isBrainDisabled({'disabled': {'at': 'x'}}), isTrue);
    });

    test('with/without keep every other key', () {
      final on = metadataWithDisabled({'a': 1}, DateTime.utc(2026, 11, 21));
      expect(on['a'], 1);
      expect(isBrainDisabled(on), isTrue);
      expect(brainDisabledAt(on), DateTime.utc(2026, 11, 21));
      final off = metadataWithoutDisabled(on);
      expect(off, {'a': 1});
    });
  });

  group('disable / enable on every repository', () {
    test('memory', () {
      final m = memories.create(content: 'ذكرى اختبار', metadata: {'k': 1});
      clock.tick();
      final d = memories.disable(m.id);
      expect(d.isDisabled, isTrue);
      expect(d.metadata['k'], 1);
      expect(d.content, 'ذكرى اختبار');
      expect(memories.list(disabled: BrainDisabledFilter.enabledOnly), isEmpty);
      expect(memories.list(disabled: BrainDisabledFilter.disabledOnly).length, 1);
      expect(memories.list().length, 1);
      clock.tick();
      final e = memories.enable(m.id);
      expect(e.isDisabled, isFalse);
      expect(e.metadata, {'k': 1});
    });

    test('knowledge keeps status and links', () {
      final mem = memories.create(content: 'رابط');
      final k = knowledge.create(
          title: 'عنوان', content: 'محتوى', memoryIds: [mem.id]);
      clock.tick();
      final d = knowledge.disable(k.id);
      expect(d.isDisabled, isTrue);
      expect(d.status, k.status);
      expect(knowledge.linkedMemoryIds(k.id), [mem.id]);
      expect(knowledge.count(disabled: BrainDisabledFilter.enabledOnly), 0);
      expect(knowledge.count(disabled: BrainDisabledFilter.disabledOnly), 1);
      clock.tick();
      expect(knowledge.enable(k.id).isDisabled, isFalse);
    });

    test('experience status is untouched', () {
      final e = experiences.create(title: 'تجربة', content: 'نص');
      clock.tick();
      final d = experiences.disable(e.id);
      expect(d.isDisabled, isTrue);
      expect(d.status, e.status);
      expect(experiences.list(disabled: BrainDisabledFilter.enabledOnly), isEmpty);
      clock.tick();
      expect(experiences.enable(e.id).isDisabled, isFalse);
    });

    test('skill', () {
      final s = skills.create(name: 'مهارة', content: 'نص');
      clock.tick();
      expect(skills.disable(s.id).isDisabled, isTrue);
      expect(skills.list(disabled: BrainDisabledFilter.enabledOnly), isEmpty);
      clock.tick();
      expect(skills.enable(s.id).isDisabled, isFalse);
    });

    test('idempotent: second disable writes nothing', () {
      final k = knowledge.create(title: 'ت', content: 'م');
      clock.tick();
      final first = knowledge.disable(k.id);
      clock.tick();
      final second = knowledge.disable(k.id);
      expect(second.updatedAt, first.updatedAt);
      expect(knowledge.enable(k.id).isDisabled, isFalse);
      clock.tick();
      final again = knowledge.enable(k.id);
      expect(again.isDisabled, isFalse);
    });
  });

  group('retrieval excludes disabled items', () {
    test('BrainSearchService hides them unless includeDisabled', () {
      final a = knowledge.create(title: 'docker نشط', content: 'محتوى');
      final b = knowledge.create(title: 'docker معطل', content: 'محتوى');
      clock.tick();
      knowledge.disable(b.id);
      final ids = search.search('docker').map((r) => r.id).toList();
      expect(ids, [a.id]);
      final all = search
          .search('docker', includeDisabled: true)
          .map((r) => r.id)
          .toSet();
      expect(all, {a.id, b.id});
    });

    test('cache never serves a stale result after disable/enable', () {
      final cached = BrainSearchService(brain, cacheEnabled: true);
      final k = knowledge.create(title: 'redis', content: 'cache');
      expect(cached.search('redis').length, 1);
      clock.tick();
      knowledge.disable(k.id);
      expect(cached.search('redis'), isEmpty);
      clock.tick();
      knowledge.enable(k.id);
      expect(cached.search('redis').length, 1);
    });

    test('related items skip disabled knowledge', () {
      final mem = memories.create(content: 'git ذكرى');
      final k1 = knowledge.create(
          title: 'k1', content: 'c1', memoryIds: [mem.id]);
      final k2 = knowledge.create(
          title: 'k2', content: 'c2', memoryIds: [mem.id]);
      clock.tick();
      knowledge.disable(k2.id);
      final response = search.searchWithRelations('git',
          kinds: {BrainSearchKind.memory});
      final relatedIds = response.related.map((r) => r.id).toList();
      expect(relatedIds, [k1.id]);
    });
  });

  group('permanence', () {
    test('disable survives a new repository on the same database', () {
      final s = skills.create(name: 'دائمة', content: 'نص');
      clock.tick();
      skills.disable(s.id);
      final fresh = SkillRepository(brain, clock: clock.call);
      expect(fresh.getRequired(s.id).isDisabled, isTrue);
    });
  });
}
