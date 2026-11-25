import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/extraction_conflicts.dart';
import 'package:idrici_ai/brain/extraction_engine.dart';
import 'package:idrici_ai/brain/extraction_models.dart';
import 'package:idrici_ai/brain/extraction_persister.dart';
import 'package:idrici_ai/brain/extraction_relations.dart';
import 'package:idrici_ai/brain/extraction_service.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/brain/skill_repository.dart';

// Tests for B69: goals / decisions / projects, uncertainty, source dates,
// topic relations, and contradictions refused but logged for review.
// STATUS: written but NOT executed in the authoring environment (no Dart or
// Flutter SDK). tools/check_extraction_conflicts.py replays the same
// scenarios with the Dart regular expressions and a Python transcription.

ConversationInput convo(String id, List<ConversationMessage> m) =>
    ConversationInput(conversationId: id, messages: m);
ConversationMessage user(String t, {DateTime? at}) =>
    ConversationMessage(role: ConversationRole.user, text: t, timestamp: at);
ConversationMessage bot(String t) =>
    ConversationMessage(role: ConversationRole.assistant, text: t);

void main() {
  final engine =
      KnowledgeExtractionEngine(clock: () => DateTime.utc(2026, 11, 20));
  const detector = ExtractionConflictDetector();

  group('preferences, goals, decisions, projects', () {
    test('become memory items with their own types', () {
      final r = engine.extract(convo('c1', [
        user('I prefer dark mode for all my apps.'),
        user('My goal is to ship the first beta before December.'),
        user('We decided to use SQLite as the main database.'),
        user("I'm working on a Flutter app called Idrici Brain."),
      ]));
      expect(r.items.every((i) => i.category == ExtractionCategory.memory),
          isTrue);
      expect(r.items.map((i) => i.type).toSet(),
          {'preference', 'goal', 'decision', 'project'});
    });

    test('a goal that contains "how to" is still a goal', () {
      final r = engine.extract(
          convo('c1', [user('My goal is to learn how to swim this year.')]));
      expect(r.items.single.type, 'goal');
    });
  });

  group('importance, confidence, source date', () {
    test('the message date becomes the source date', () {
      final r = engine.extract(convo('c1', [
        user('We decided to use SQLite as the main database.',
            at: DateTime.utc(2026, 11, 3, 10)),
      ]));
      final item = r.items.single;
      expect(item.importance, inInclusiveRange(0, 1));
      expect(item.confidence, inInclusiveRange(0, 1));
      expect(item.sources.single.sourceDate, '2026-11-03T10:00:00.000Z');
      expect(item.sourceDate, '2026-11-03T10:00:00.000Z');
    });

    test('without a message date the extraction time is used', () {
      final r = engine.extract(
          convo('c1', [user('I prefer dark mode for all my apps.')]));
      expect(r.items.single.sources.single.sourceDate, isNull);
      expect(r.items.single.sourceDate, '2026-11-20T00:00:00.000Z');
    });
  });

  group('unconfirmed information is rejected', () {
    test('hedged statements are not extracted', () {
      for (final t in [
        'Maybe I prefer dark mode for all my apps.',
        'I think my project is called Idrici Brain.',
        'Apparently the migration always runs twice on this phone.',
      ]) {
        final r = engine.extract(convo('c2', [user(t)]));
        expect(r.items, isEmpty, reason: t);
        expect(r.rejected[ExtractionRejection.uncertain], 1, reason: t);
      }
    });
  });

  group('detector', () {
    test('finds negation, opposite words and a changed value', () {
      expect(
          detector.check('I like dark mode for the app.',
              "I don't like dark mode for the app."),
          ExtractionConflictReason.negation);
      expect(
          detector.check('I prefer dark mode in all apps.',
              'I prefer light mode in all apps.'),
          ExtractionConflictReason.opposite);
      expect(detector.check('I live in Cairo.', 'I live in Dubai.'),
          ExtractionConflictReason.valueChange);
      expect(
          detector.check('My name is Ahmed and I live in Cairo.',
              'My name is Omar and I live in Cairo.'),
          ExtractionConflictReason.valueChange);
    });

    test('does not flag more detail, repeats or unrelated statements', () {
      expect(detector.check('My name is Ahmed.', 'My name is Ahmed Ali.'),
          isNull);
      expect(
          detector.check('I prefer dark mode in all apps.',
              'I prefer dark mode in all apps.'),
          isNull);
      expect(
          detector.check('SQLite is a lightweight embedded database engine.',
              'Docker is a tool for running containers.'),
          isNull);
    });
  });

  group('contradiction inside one conversation', () {
    test('keeps one item, rejects the other, never merges them', () {
      final r = engine.extract(convo('c3', [
        user('I like dark mode for all my apps.'),
        user("I don't like dark mode for all my apps."),
      ]));
      expect(r.items.length, 1);
      expect(r.rejected[ExtractionRejection.contradiction], 1);
      expect(r.mergedDuplicates, 0);
      expect(r.conflicts.single.reason, ExtractionConflictReason.negation);
      expect(r.conflicts.single.keptKey, r.items.single.key);
    });

    test('real duplicates still merge', () {
      final r = engine.extract(convo('c3', [
        user('I prefer dark mode for all my apps.'),
        user('I really prefer dark mode for all my apps.'),
      ]));
      expect(r.items.length, 1);
      expect(r.mergedDuplicates, 1);
      expect(r.conflicts, isEmpty);
    });
  });

  group('contradiction with stored rows', () {
    late BrainDatabase brain;
    late MemoryRepository memories;
    late KnowledgeRepository knowledge;
    late ExperienceRepository experiences;
    late SkillRepository skills;
    late ConversationExtractionService service;
    var now = DateTime.utc(2026, 11, 20, 1);

    setUp(() {
      now = DateTime.utc(2026, 11, 20, 1);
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
            skills: skills,
            clock: () => now),
      );
    });

    tearDown(() => brain.close());

    final first = convo('c1', [
      user('My name is Ahmed and I live in Cairo.'),
      user('I like dark mode for all my apps.'),
    ]);
    final later = convo('c2', [
      user('My name is Omar and I live in Cairo.'),
      user("I don't like dark mode for all my apps."),
    ]);

    test('refused, stored rows untouched, conflicts logged as open', () {
      service.process(first);
      final before = {for (final m in memories.list()) m.id: m.content};
      final o = service.process(later);

      expect(o.persistence.created, 0);
      expect(o.persistence.conflicts, 2);
      expect(o.persistence.failed, 0);
      final after = {for (final m in memories.list()) m.id: m.content};
      expect(after, before);

      final records = [
        for (final m in memories.list()) ...readExtractionConflicts(m.metadata)
      ];
      expect(records.length, 2);
      expect(records.every((r) => r.isOpen), isTrue);
      expect(records.map((r) => r.reason).toSet(), {
        ExtractionConflictReason.valueChange,
        ExtractionConflictReason.negation,
      });
      expect(records.every((r) => r.candidateText.isNotEmpty), isTrue);
    });

    test('the same source logs the same conflict once', () {
      service.process(first);
      service.process(later);
      service.process(later);
      final records = [
        for (final m in memories.list()) ...readExtractionConflicts(m.metadata)
      ];
      expect(records.length, 2);
    });

    test('review lists open conflicts and settles them without edits', () {
      service.process(first);
      service.process(later);
      final review =
          ExtractionConflictReview(memories: memories, knowledge: knowledge);
      final open = review.listOpen();
      expect(open.length, 2);

      final before = memories.getRequired(open.first.rowId).content;
      expect(
          review.resolve(open.first.category, open.first.rowId,
              open.first.record.id, ExtractionConflictStatus.keptExisting),
          isTrue);
      expect(memories.getRequired(open.first.rowId).content, before);
      expect(review.listOpen().length, 1);
      // Already settled: nothing happens the second time.
      expect(
          review.resolve(open.first.category, open.first.rowId,
              open.first.record.id, ExtractionConflictStatus.dismissed),
          isFalse);
    });

    test('a stored source date is kept and the latest one wins on merge', () {
      service.process(convo('c1', [
        user('I like dark mode for all my apps.',
            at: DateTime.utc(2026, 11, 3)),
      ]));
      service.process(convo('c5', [
        user('I like dark mode for all my apps.',
            at: DateTime.utc(2026, 11, 10)),
      ]));
      final m = memories.list().single;
      expect((m.metadata['extraction'] as Map)['sourceDate'],
          '2026-11-10T00:00:00.000Z');
    });
  });

  group('relations by topic', () {
    test('finder relates texts about the same thing only', () {
      const f = ExtractionRelationFinder();
      expect(
          f.score(
              'Idrici Brain is a local Android memory system',
              'Remember that the Idrici Brain local database is the source of truth'),
          greaterThan(0));
      expect(f.score('alpha beta gamma delta', 'epsilon zeta eta theta'), 0);
    });

    test('engine relates items of different messages', () {
      final r = engine.extract(convo('c4', [
        user("I'm working on the Idrici Brain project, a local Android memory system."),
        bot('Idrici Brain is a local Android memory system that stores knowledge in a SQLite database on the phone.'),
        user('Remember that the Idrici Brain local SQLite database is the single source of truth.'),
      ]));
      expect(
          r.relations.any((x) =>
              x.kind == ExtractionRelationKind.knowledgeFromMemory &&
              x.basis == ExtractionRelationBasis.sharedTopic),
          isTrue);
    });
  });
}
