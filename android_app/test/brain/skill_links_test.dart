import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_migration.dart';
import 'package:idrici_ai/brain/brain_skill.dart';
import 'package:idrici_ai/brain/experience_exceptions.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_exceptions.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/skill_exceptions.dart';
import 'package:idrici_ai/brain/skill_repository.dart';

// Part 2D-A tests: SkillRepository relationship operations
// (skill_knowledge / skill_experiences).
// STATUS: written but NOT executed in the authoring environment (no Dart or
// Flutter SDK). The same scenarios WERE executed against real SQLite by
// tools/check_skill_links.py (SQL level only).

class FakeClock {
  DateTime now = DateTime.utc(2026, 11, 19, 20, 0, 0);
  DateTime call() => now;
  void tick([int ms = 1000]) => now = now.add(Duration(milliseconds: ms));
}

void main() {
  late BrainDatabase brain;
  late FakeClock clock;
  late SkillRepository skills;
  late KnowledgeRepository knowledge;
  late ExperienceRepository experiences;

  int count(String table) =>
      brain.raw.select('SELECT COUNT(*) AS c FROM $table').first['c'] as int;
  List<String> ids(List<BrainSkill> l) => l.map((e) => e.id).toList();

  setUp(() {
    brain = BrainDatabase.openInMemory();
    clock = FakeClock();
    skills = SkillRepository(brain, clock: clock.call);
    knowledge = KnowledgeRepository(brain, clock: clock.call);
    experiences = ExperienceRepository(brain, clock: clock.call);
    skills.create(name: 'One', id: 's1');
    skills.create(name: 'Two', id: 's2');
    skills.create(name: 'Three', id: 's3');
    knowledge.create(title: 'K1', content: 'kc1', id: 'k1');
    knowledge.create(title: 'K2', content: 'kc2', id: 'k2');
    experiences.create(title: 'E1', content: 'ec1', id: 'e1');
    experiences.create(title: 'E2', content: 'ec2', id: 'e2');
  });
  tearDown(() => brain.close());

  group('linking and unlinking', () {
    test('link and unlink knowledge', () {
      expect(skills.linkKnowledge('s1', 'k1'), isTrue);
      expect(skills.linkedKnowledgeIds('s1'), ['k1']);
      expect(ids(skills.skillsForKnowledge('k1')), ['s1']);
      expect(skills.unlinkKnowledge('s1', 'k1'), isTrue);
      expect(skills.linkedKnowledgeIds('s1'), isEmpty);
      expect(skills.skillsForKnowledge('k1'), isEmpty);
    });

    test('link and unlink experience', () {
      expect(skills.linkExperience('s1', 'e1'), isTrue);
      expect(skills.linkedExperienceIds('s1'), ['e1']);
      expect(ids(skills.skillsForExperience('e1')), ['s1']);
      expect(skills.unlinkExperience('s1', 'e1'), isTrue);
      expect(skills.skillsForExperience('e1'), isEmpty);
    });

    test('unlinking never deletes skill, knowledge or experience', () {
      skills.linkKnowledge('s1', 'k1');
      skills.linkExperience('s1', 'e1');
      skills.unlinkKnowledge('s1', 'k1');
      skills.unlinkExperience('s1', 'e1');
      expect(skills.getById('s1'), isNotNull);
      expect(knowledge.getById('k1'), isNotNull);
      expect(experiences.getById('e1'), isNotNull);
      expect(count('skills'), 3);
    });

    test('linking does not modify the linked records', () {
      final before = [
        skills.getRequired('s1').updatedAt,
        knowledge.getRequired('k1').updatedAt,
        experiences.getRequired('e1').updatedAt,
      ];
      clock.tick(60000);
      skills.linkKnowledge('s1', 'k1');
      skills.linkExperience('s1', 'e1');
      skills.unlinkKnowledge('s1', 'k1');
      expect([
        skills.getRequired('s1').updatedAt,
        knowledge.getRequired('k1').updatedAt,
        experiences.getRequired('e1').updatedAt,
      ], before);
    });

    test('many-to-many and ordering (oldest link first)', () {
      skills.linkKnowledge('s2', 'k1');
      clock.tick();
      skills.linkKnowledge('s1', 'k1');
      clock.tick();
      skills.linkKnowledge('s3', 'k1');
      skills.linkKnowledge('s1', 'k2');
      expect(ids(skills.skillsForKnowledge('k1')), ['s2', 's1', 's3']);
      expect(ids(skills.skillsForKnowledge('k2')), ['s1']);
      skills.unlinkKnowledge('s1', 'k1');
      expect(ids(skills.skillsForKnowledge('k1')), ['s2', 's3']);
      expect(ids(skills.skillsForKnowledge('k2')), ['s1']);
    });

    test('listing returns full skills and includes archived ones', () {
      skills.setStatus('s2', SkillStatus.archived);
      expect(skills.linkExperience('s2', 'e1'), isTrue);
      final got = skills.skillsForExperience('e1');
      expect(got.single.id, 's2');
      expect(got.single.name, 'Two');
      expect(got.single.status, SkillStatus.archived);
    });

    test('existing item without skills lists an empty result', () {
      expect(skills.skillsForKnowledge('k2'), isEmpty);
      expect(skills.skillsForExperience('e2'), isEmpty);
    });

    test('ids are trimmed', () {
      expect(skills.linkKnowledge('  s1 ', ' k1  '), isTrue);
      expect(skills.linkedKnowledgeIds('s1'), ['k1']);
    });
  });

  group('duplicates and repeated linking', () {
    test('repeated linkKnowledge is idempotent', () {
      expect(skills.linkKnowledge('s1', 'k1'), isTrue);
      expect(skills.linkKnowledge('s1', 'k1'), isFalse);
      expect(skills.linkKnowledge('s1', 'k1'), isFalse);
      expect(count('skill_knowledge'), 1);
    });

    test('repeated linkExperience is idempotent', () {
      expect(skills.linkExperience('s1', 'e1'), isTrue);
      expect(skills.linkExperience('s1', 'e1'), isFalse);
      expect(count('skill_experiences'), 1);
    });

    test('re-linking keeps the original link timestamp', () {
      skills.linkKnowledge('s1', 'k1');
      final first = brain.raw
          .select('SELECT created_at FROM skill_knowledge')
          .first['created_at'];
      clock.tick(5000);
      skills.linkKnowledge('s1', 'k1');
      final second = brain.raw
          .select('SELECT created_at FROM skill_knowledge')
          .first['created_at'];
      expect(second, first);
    });

    test('repeated unlink returns false without error', () {
      skills.linkKnowledge('s1', 'k1');
      expect(skills.unlinkKnowledge('s1', 'k1'), isTrue);
      expect(skills.unlinkKnowledge('s1', 'k1'), isFalse);
      expect(skills.unlinkKnowledge('s2', 'k2'), isFalse);
      skills.linkExperience('s1', 'e1');
      expect(skills.unlinkExperience('s1', 'e1'), isTrue);
      expect(skills.unlinkExperience('s1', 'e1'), isFalse);
    });
  });

  group('missing records', () {
    test('missing skill', () {
      expect(() => skills.linkKnowledge('nope', 'k1'),
          throwsA(isA<SkillNotFoundException>()));
      expect(() => skills.linkExperience('nope', 'e1'),
          throwsA(isA<SkillNotFoundException>()));
      expect(() => skills.unlinkKnowledge('nope', 'k1'),
          throwsA(isA<SkillNotFoundException>()));
      expect(() => skills.unlinkExperience('nope', 'e1'),
          throwsA(isA<SkillNotFoundException>()));
    });

    test('missing knowledge', () {
      expect(
          () => skills.linkKnowledge('s1', 'nope'),
          throwsA(isA<SkillLinkTargetNotFoundException>()
              .having((e) => e.kind, 'kind', 'knowledge')
              .having((e) => e.id, 'id', 'nope')));
      expect(() => skills.unlinkKnowledge('s1', 'nope'),
          throwsA(isA<SkillLinkTargetNotFoundException>()));
      expect(() => skills.skillsForKnowledge('nope'),
          throwsA(isA<SkillLinkTargetNotFoundException>()));
    });

    test('missing experience', () {
      expect(
          () => skills.linkExperience('s1', 'nope'),
          throwsA(isA<SkillLinkTargetNotFoundException>()
              .having((e) => e.kind, 'kind', 'experience')));
      expect(() => skills.unlinkExperience('s1', 'nope'),
          throwsA(isA<SkillLinkTargetNotFoundException>()));
      expect(() => skills.skillsForExperience('nope'),
          throwsA(isA<SkillLinkTargetNotFoundException>()));
    });

    test('both missing reports the skill first; nothing is written', () {
      expect(() => skills.linkKnowledge('nope', 'nope'),
          throwsA(isA<SkillNotFoundException>()));
      expect(count('skill_knowledge'), 0);
      expect(count('skill_experiences'), 0);
    });

    test('invalid ids are rejected before touching the database', () {
      for (final bad in ['', '   ', 'a b', 'x/y', 'a' * 65, '-x']) {
        expect(() => skills.linkKnowledge(bad, 'k1'),
            throwsA(isA<SkillValidationException>()),
            reason: 'skill id "$bad"');
        expect(() => skills.unlinkExperience('s1', bad),
            throwsA(isA<SkillValidationException>()),
            reason: 'experience id "$bad"');
      }
      expect(() => skills.skillsForKnowledge(''),
          throwsA(isA<SkillValidationException>()));
      expect(() => skills.skillsForExperience(' '),
          throwsA(isA<SkillValidationException>()));
    });

    test('injection-style id is rejected as invalid; tables stay intact', () {
      expect(() => skills.linkKnowledge('s1', "k1'; DROP TABLE skills; --"),
          throwsA(isA<SkillValidationException>()));
      expect(count('skills'), 3);
    });
  });

  group('cascade and foreign keys', () {
    test('deleting knowledge / experience via SQL removes links only', () {
      skills.linkKnowledge('s1', 'k1');
      skills.linkKnowledge('s2', 'k1');
      skills.linkExperience('s1', 'e1');
      brain.raw.execute('DELETE FROM knowledge WHERE id = ?', ['k1']);
      brain.raw.execute('DELETE FROM experiences WHERE id = ?', ['e1']);
      expect(count('skill_knowledge'), 0);
      expect(count('skill_experiences'), 0);
      expect(count('skills'), 3);
    });

    test('deleting a skill via SQL removes links only', () {
      skills.linkKnowledge('s1', 'k1');
      skills.linkExperience('s1', 'e1');
      brain.raw.execute('DELETE FROM skills WHERE id = ?', ['s1']);
      expect(count('skill_knowledge'), 0);
      expect(count('skill_experiences'), 0);
      expect(count('knowledge'), 2);
      expect(count('experiences'), 2);
    });

    test('raw insert of a link to a missing row is refused by SQLite', () {
      expect(
          () => brain.raw.execute(
              'INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES (?, ?)',
              ['s1', 'ghost']),
          throwsA(anything));
    });
  });

  group('transactions and rollback', () {
    test('a failing insert is rolled back and the repository keeps working',
        () {
      skills.linkKnowledge('s1', 'k1');
      // Test-only fault injection; it is NOT part of the schema/migrations.
      brain.raw.execute('CREATE TRIGGER t_fail BEFORE INSERT ON skill_experiences '
          "BEGIN SELECT RAISE(ABORT, 'forced'); END");
      expect(() => skills.linkExperience('s1', 'e1'),
          throwsA(isA<SkillStorageException>()));
      expect(count('skill_experiences'), 0);
      expect(count('skill_knowledge'), 1); // earlier commit intact
      brain.raw.execute('DROP TRIGGER t_fail');
      expect(skills.linkExperience('s1', 'e1'), isTrue);
    });

    test('a failing unlink is rolled back and the link is kept', () {
      skills.linkKnowledge('s1', 'k1');
      brain.raw.execute('CREATE TRIGGER t_fail BEFORE DELETE ON skill_knowledge '
          "BEGIN SELECT RAISE(ABORT, 'forced'); END");
      expect(() => skills.unlinkKnowledge('s1', 'k1'),
          throwsA(isA<SkillStorageException>()));
      expect(count('skill_knowledge'), 1);
      brain.raw.execute('DROP TRIGGER t_fail');
      expect(skills.unlinkKnowledge('s1', 'k1'), isTrue);
    });

    test('closed database raises BrainClosedException', () {
      final b = BrainDatabase.openInMemory();
      final r = SkillRepository(b);
      b.close();
      expect(() => r.linkKnowledge('s1', 'k1'),
          throwsA(isA<BrainClosedException>()));
      expect(() => r.skillsForExperience('e1'),
          throwsA(isA<BrainClosedException>()));
    });
  });

  group('cross-repository consistency', () {
    test('knowledge deletion guard sees skill links until unlinked', () {
      skills.linkKnowledge('s1', 'k1');
      knowledge.archive('k1');
      expect(() => knowledge.delete('k1', confirm: true),
          throwsA(isA<KnowledgeDeletionRefusedException>()));
      skills.unlinkKnowledge('s1', 'k1');
      expect(knowledge.delete('k1', confirm: true), 0);
      expect(skills.getById('s1'), isNotNull);
    });

    test('experience deletion guard sees skill links; detachLinks keeps skills', () {
      skills.linkExperience('s1', 'e1');
      expect(() => experiences.delete('e1', confirm: true),
          throwsA(isA<ExperienceDeletionRefusedException>()));
      expect(experiences.linkedSkillIds('e1'), ['s1']);
      expect(experiences.delete('e1', confirm: true, detachLinks: true), 1);
      expect(skills.getById('s1'), isNotNull);
      expect(skills.linkedExperienceIds('s1'), isEmpty);
    });

    test('skill deletion with detachLinks removes only link rows', () {
      skills.linkKnowledge('s1', 'k1');
      skills.linkExperience('s1', 'e1');
      skills.setStatus('s1', SkillStatus.archived);
      expect(() => skills.delete('s1', confirm: true),
          throwsA(isA<SkillDeletionRefusedException>()));
      expect(skills.delete('s1', confirm: true, detachLinks: true), 2);
      expect(knowledge.getById('k1'), isNotNull);
      expect(experiences.getById('e1'), isNotNull);
    });

    test('knowledge_memories is untouched by skill links', () {
      skills.linkKnowledge('s1', 'k1');
      expect(count('knowledge_memories'), 0);
    });
  });

  group('persistence after reopening', () {
    test('links and unlinks survive close/reopen; schema stays v2', () {
      final dir = Directory.systemTemp.createTempSync('idrici_links_');
      final path = '${dir.path}${Platform.pathSeparator}idrici_brain.db';
      try {
        var b = BrainDatabase.openFile(path);
        var clk = FakeClock();
        var s = SkillRepository(b, clock: clk.call);
        final k = KnowledgeRepository(b, clock: clk.call);
        final x = ExperienceRepository(b, clock: clk.call);
        s.create(name: 'A', id: 'a');
        s.create(name: 'B', id: 'b');
        k.create(title: 'K', content: 'kc', id: 'k');
        x.create(title: 'E', content: 'ec', id: 'e');
        s.linkKnowledge('a', 'k');
        s.linkKnowledge('b', 'k');
        s.linkExperience('a', 'e');
        s.unlinkKnowledge('b', 'k');
        b.close();

        b = BrainDatabase.openFile(path);
        s = SkillRepository(b, clock: FakeClock().call);
        expect(s.skillsForKnowledge('k').map((e) => e.id), ['a']);
        expect(s.skillsForExperience('e').map((e) => e.id), ['a']);
        expect(s.linkKnowledge('a', 'k'), isFalse); // still idempotent
        expect(b.schemaVersion, 2);
        b.close();
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });
}
