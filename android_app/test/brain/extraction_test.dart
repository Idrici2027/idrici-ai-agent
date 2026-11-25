import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_experience.dart';
import 'package:idrici_ai/brain/brain_knowledge.dart';
import 'package:idrici_ai/brain/brain_memory.dart';
import 'package:idrici_ai/brain/brain_skill.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/extraction_engine.dart';
import 'package:idrici_ai/brain/extraction_models.dart';
import 'package:idrici_ai/brain/extraction_persister.dart';
import 'package:idrici_ai/brain/extraction_service.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/brain/skill_repository.dart';

// Tests for conversation knowledge extraction (EXTRACT policy).
// STATUS: written but NOT executed in the authoring environment (no Dart or
// Flutter SDK).

ConversationInput convo(String id, List<ConversationMessage> m) =>
    ConversationInput(conversationId: id, messages: m);

ConversationMessage user(String t) =>
    ConversationMessage(role: ConversationRole.user, text: t);
ConversationMessage bot(String t) =>
    ConversationMessage(role: ConversationRole.assistant, text: t);

void main() {
  final engine =
      KnowledgeExtractionEngine(clock: () => DateTime.utc(2026, 11, 20));

  final sample = convo('c1', [
    user('My name is Ahmed and I live in Cairo. Thanks!'),
    user('I prefer dark mode for all my apps.'),
    user('My password is hunter2 please remember it.'),
    bot('SQLite is a lightweight embedded database engine.'),
    bot('The problem was that the migration ran twice, '
        'and adding a lock fixed it.'),
    bot('Docker is a tool for running containers.\n'
        'How to start one:\n1. Install Docker\n2. Run the image\n'
        '3. Check the logs'),
  ]);

  group('engine', () {
    test('classifies into the four categories', () {
      final r = engine.extract(sample);
      expect(r.of(ExtractionCategory.memory).length, greaterThanOrEqualTo(2));
      expect(r.of(ExtractionCategory.knowledge), isNotEmpty);
      expect(r.of(ExtractionCategory.experience), isNotEmpty);
      expect(r.of(ExtractionCategory.skill), isNotEmpty);
    });

    test('rejects secrets, short and low-value text', () {
      final r = engine.extract(sample);
      expect(r.rejected[ExtractionRejection.sensitive], 1);
      expect(r.items.any((i) => i.content.contains('hunter2')), isFalse);
    });

    test('EXTRACT policy: the result holds no conversation', () {
      final r = engine.extract(sample);
      expect(r.policy, ExtractionPolicy.extractOnly);
      expect(r.storesFullConversation, isFalse);
      final json = r.toString();
      expect(json.contains('hunter2'), isFalse);
      expect(json.contains('Thanks!'), isFalse);
    });

    test('experiences start as proposed material, skills keep the steps', () {
      final r = engine.extract(sample);
      final skill = r.of(ExtractionCategory.skill).first;
      expect(skill.content, contains('Install Docker'));
      expect(skill.type, 'procedure');
      expect(r.of(ExtractionCategory.experience).first.outcome, 'success');
    });

    test('relations come from the same message', () {
      final r = engine.extract(sample);
      expect(
          r.relations.any(
              (x) => x.kind == ExtractionRelationKind.skillUsesKnowledge),
          isTrue);
    });

    test('similar items merge and keep every source', () {
      final r = engine.extract(convo('c2', [
        user('I prefer dark mode for all my apps.'),
        user('I really prefer dark mode for all my apps.'),
      ]));
      expect(r.of(ExtractionCategory.memory).length, 1);
      expect(r.mergedDuplicates, 1);
      expect(r.items.first.sources.length, 2);
      expect(r.items.first.mergedCount, 2);
    });
  });

  group('persistence', () {
    late BrainDatabase brain;
    late MemoryRepository memories;
    late KnowledgeRepository knowledge;
    late ExperienceRepository experiences;
    late SkillRepository skills;
    late ConversationExtractionService service;

    setUp(() {
      brain = BrainDatabase.openInMemory();
      memories = MemoryRepository(brain);
      knowledge = KnowledgeRepository(brain);
      experiences = ExperienceRepository(brain);
      skills = SkillRepository(brain);
      service = ConversationExtractionService(
        engine: engine,
        persister: ExtractionPersister(
            memories: memories,
            knowledge: knowledge,
            experiences: experiences,
            skills: skills),
      );
    });

    tearDown(() => brain.close());

    test('saves extracted rows with source "extracted" and links', () {
      final o = service.process(sample);
      expect(o.persistence.failed, 0);
      expect(o.persistence.created, o.extraction.items.length);
      expect(memories.list().every((m) => m.source == MemorySource.extracted),
          isTrue);
      expect(
          knowledge.list().every((k) => k.source == KnowledgeSource.extracted),
          isTrue);
      expect(
          experiences.list().every((e) =>
              e.source == ExperienceSource.extracted &&
              e.status == ExperienceStatus.proposed),
          isTrue);
      expect(skills.list().every((s) => s.source == SkillSource.extracted),
          isTrue);
      expect(o.persistence.linksCreated, greaterThanOrEqualTo(1));
      final skill = skills.list().first;
      expect(skills.linkedKnowledgeIds(skill.id), isNotEmpty);
    });

    test('same conversation again creates nothing new', () {
      service.process(sample);
      final before = memories.list().length +
          knowledge.list().length +
          experiences.list().length +
          skills.list().length;
      final o = service.process(sample);
      final after = memories.list().length +
          knowledge.list().length +
          experiences.list().length +
          skills.list().length;
      expect(after, before);
      expect(o.persistence.created, 0);
      expect(o.persistence.merged, o.extraction.items.length);
    });

    test('another conversation adds its source, keeps content', () {
      service.process(sample);
      final original = memories.list().first;
      service.process(convo('c9', [
        user('My name is Ahmed and I live in Cairo.'),
      ]));
      final again = memories.getRequired(original.id);
      expect(again.content, original.content);
      final sources = (again.metadata['extraction'] as Map)['sources'] as List;
      expect(sources.map((s) => (s as Map)['conversationId']).toSet(),
          containsAll(<String>{'c1', 'c9'}));
    });

    test('no table stores conversations', () {
      service.process(sample);
      final tables = brain.raw
          .select("SELECT name FROM sqlite_master WHERE type='table'")
          .map((r) => r['name'] as String)
          .toList();
      expect(tables.any((t) => t.contains('conversation') ||
          t.contains('message')), isFalse);
    });

    test('approve filter skips items without writing', () {
      final o = service.process(sample, approve: (_) => false);
      expect(o.persistence.created, 0);
      expect(memories.list(), isEmpty);
    });
  });
}
