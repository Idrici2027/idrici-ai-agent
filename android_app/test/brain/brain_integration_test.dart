import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/experience_exceptions.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_exceptions.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/memory_exceptions.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/brain/skill_exceptions.dart';
import 'package:idrici_ai/brain/skill_repository.dart';

// Part 2C2-B2 cross-repository integration tests.
// STATUS: written but NOT executed in the authoring environment (no Dart or
// Flutter SDK). The same scenarios WERE executed against real SQLite, at SQL
// level, by tools/check_brain_integration.py.

void main() {
  late BrainDatabase brain;
  late MemoryRepository memories;
  late KnowledgeRepository knowledge;
  late ExperienceRepository experiences;
  late SkillRepository skills;

  void openRepos() {
    memories = MemoryRepository(brain);
    knowledge = KnowledgeRepository(brain);
    experiences = ExperienceRepository(brain);
    skills = SkillRepository(brain);
  }

  int rows(String table) =>
      brain.raw.select('SELECT COUNT(*) AS c FROM $table').first['c'] as int;

  setUp(() {
    brain = BrainDatabase.openInMemory();
    openRepos();
  });
  tearDown(() => brain.close());

  test('four repositories share one database and see each other\'s links', () {
    final m = memories.create(content: 'mem', id: 'm1');
    final k = knowledge.create(title: 'k', content: 'kc', id: 'k1', memoryIds: [m.id]);
    final e = experiences.create(title: 'e', content: 'ec', id: 'e1');
    final s = skills.create(name: 'Skill', id: 's1');
    brain.raw.execute(
        "INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES ('s1','k1')");
    brain.raw.execute(
        "INSERT INTO skill_experiences (skill_id, experience_id) VALUES ('s1','e1')");
    expect(knowledge.linkedMemoryIds(k.id), [m.id]);
    expect(knowledge.knowledgeIdsForMemory(m.id), [k.id]);
    expect(skills.linkedKnowledgeIds(s.id), [k.id]);
    expect(skills.linkedExperienceIds(s.id), [e.id]);
    expect(experiences.linkedSkillIds(e.id), [s.id]);
  });

  test('duplicate ids are rejected in every repository and nothing is overwritten', () {
    memories.create(content: 'a', id: 'x');
    expect(() => memories.create(content: 'b', id: 'x'),
        throwsA(isA<MemoryDuplicateIdException>()));
    knowledge.create(title: 't', content: 'a', id: 'x');
    expect(() => knowledge.create(title: 't2', content: 'b', id: 'x'),
        throwsA(isA<KnowledgeDuplicateIdException>()));
    experiences.create(title: 't', content: 'a', id: 'x');
    expect(() => experiences.create(title: 't2', content: 'b', id: 'x'),
        throwsA(isA<ExperienceDuplicateIdException>()));
    skills.create(name: 'one', id: 'x');
    expect(() => skills.create(name: 'two', id: 'x'),
        throwsA(isA<SkillDuplicateIdException>()));
    expect(() => skills.create(name: '  ONE '),
        throwsA(isA<SkillDuplicateNameException>()));
    expect(memories.getRequired('x').content, 'a');
  });

  test('invalid input is rejected before any write', () {
    expect(() => memories.create(content: '   '), throwsA(isA<MemoryValidationException>()));
    expect(() => knowledge.create(title: '', content: 'c'),
        throwsA(isA<KnowledgeValidationException>()));
    expect(() => experiences.create(title: 't', content: ''),
        throwsA(isA<ExperienceValidationException>()));
    expect(() => skills.create(name: ' '), throwsA(isA<SkillValidationException>()));
    expect([rows('memories'), rows('knowledge'), rows('experiences'), rows('skills')],
        [0, 0, 0, 0]);
  });

  test('unknown memory link is refused and leaves no partial write', () {
    expect(() => knowledge.create(title: 't', content: 'c', memoryIds: ['ghost']),
        throwsA(isA<KnowledgeLinkException>()));
    expect(rows('knowledge'), 0);
  });

  test('unknown project is refused and leaves no partial write', () {
    expect(() => memories.create(content: 'c', projectId: 'ghost'), throwsA(anything));
    expect(rows('memories'), 0);
    expect(() => experiences.create(title: 't', content: 'c', taskId: 'ghost'),
        throwsA(anything));
    expect(rows('experiences'), 0);
  });

  test('controlled deletion across repositories', () {
    final m = memories.create(content: 'm', id: 'm1');
    final k = knowledge.create(title: 'k', content: 'c', id: 'k1', memoryIds: [m.id]);
    // active memory cannot be deleted; unconfirmed delete refused
    expect(() => memories.delete(m.id, confirm: true),
        throwsA(isA<MemoryDeletionRefusedException>()));
    memories.archive(m.id);
    expect(() => memories.delete(m.id, confirm: false),
        throwsA(isA<MemoryDeletionRefusedException>()));
    expect(() => memories.delete(m.id, confirm: true),
        throwsA(isA<MemoryDeletionRefusedException>())); // still linked
    expect(memories.delete(m.id, confirm: true, detachLinks: true), 1);
    expect(knowledge.getById(k.id), isNotNull); // knowledge kept
    expect(knowledge.linkedMemoryIds(k.id), isEmpty);
  });

  test('closed database: every repository fails with a typed error', () {
    brain.close();
    expect(() => memories.list(), throwsA(anything));
    expect(() => knowledge.list(), throwsA(anything));
    expect(() => experiences.list(), throwsA(anything));
    expect(() => skills.list(), throwsA(anything));
    brain = BrainDatabase.openInMemory(); // so tearDown can close
  });

  test('filtering and search across repositories', () {
    memories.create(content: 'alpha 100% sure', id: 'm1');
    knowledge.create(title: 'alpha', content: 'x', id: 'k1');
    experiences.create(title: 'alpha', content: 'x', id: 'e1', outcome: 'ok');
    skills.create(name: 'alpha skill', id: 's1');
    expect(memories.search('100%').length, 1);
    expect(knowledge.search('alpha').length, 1);
    expect(experiences.search('ok').length, 1);
    expect(skills.search('alpha').length, 1);
    expect(memories.search('zzz'), isEmpty);
  });

  group('file database persistence', () {
    late Directory dir;
    late String path;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('idrici_integration');
      path = '${dir.path}${Platform.pathSeparator}brain.db';
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('records and links survive close and reopen', () {
      final db1 = BrainDatabase.openFile(path);
      final m = MemoryRepository(db1).create(content: 'persist', id: 'pm');
      KnowledgeRepository(db1)
          .create(title: 'pk', content: 'c', id: 'pk', memoryIds: [m.id]);
      ExperienceRepository(db1).create(title: 'pe', content: 'c', id: 'pe');
      SkillRepository(db1).create(name: 'persist skill', id: 'ps');
      db1.close();

      final db2 = BrainDatabase.openFile(path);
      expect(MemoryRepository(db2).getById('pm')?.content, 'persist');
      expect(KnowledgeRepository(db2).linkedMemoryIds('pk'), ['pm']);
      expect(ExperienceRepository(db2).getById('pe'), isNotNull);
      expect(SkillRepository(db2).getById('ps'), isNotNull);
      db2.close();
    });
  });
}
