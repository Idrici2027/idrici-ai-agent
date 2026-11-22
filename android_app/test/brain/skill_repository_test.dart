import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_memory.dart';
import 'package:idrici_ai/brain/brain_migration.dart';
import 'package:idrici_ai/brain/brain_skill.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/memory_repository.dart';
import 'package:idrici_ai/brain/skill_exceptions.dart';
import 'package:idrici_ai/brain/skill_repository.dart';

// Part 2C2-B1 tests for SkillRepository.
// STATUS: written but NOT executed in the authoring environment (no Dart or
// Flutter SDK). The same scenarios WERE executed against real SQLite by
// tools/check_skills_repository.py (SQL level only).

class FakeClock {
  DateTime now = DateTime.utc(2026, 11, 19, 20, 0, 0);
  DateTime call() => now;
  void tick([int ms = 1000]) => now = now.add(Duration(milliseconds: ms));
}

void main() {
  late BrainDatabase brain;
  late FakeClock clock;
  late SkillRepository repo;

  List<String> ids(List<BrainSkill> l) => l.map((e) => e.id).toList();

  setUp(() {
    brain = BrainDatabase.openInMemory();
    clock = FakeClock();
    repo = SkillRepository(brain, clock: clock.call);
  });
  tearDown(() => brain.close());

  group('create / read', () {
    test('trims, normalises type, applies defaults', () {
      final s = repo.create(
          name: '  Deploy app  ', description: ' d ', content: ' c ', type: ' Procedure ');
      expect(s.name, 'Deploy app');
      expect(s.description, 'd');
      expect(s.content, 'c');
      expect(s.type, 'procedure');
      expect(s.status, SkillStatus.active);
      expect(s.source, SkillSource.user);
      expect(s.createdAt, s.updatedAt);
      expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(s.id), isTrue);
    });

    test('description and content are optional', () {
      final s = repo.create(name: 'Bare');
      expect(s.description, '');
      expect(s.content, '');
    });

    test('read by id, missing id', () {
      final s = repo.create(name: 'A', id: 'a1');
      expect(repo.getById('a1')!.name, s.name);
      expect(repo.getById('nope'), isNull);
      expect(() => repo.getRequired('nope'),
          throwsA(isA<SkillNotFoundException>()));
    });
  });

  group('duplicates', () {
    test('duplicate id is rejected and nothing is overwritten', () {
      repo.create(name: 'One', id: 'x1', content: 'orig');
      expect(() => repo.create(name: 'Two', id: 'x1'),
          throwsA(isA<SkillDuplicateIdException>()));
      expect(repo.getById('x1')!.content, 'orig');
      expect(repo.count(), 1);
    });

    test('duplicate name (case/space-insensitive) is rejected', () {
      final first = repo.create(name: 'Deploy');
      expect(() => repo.create(name: '  deploy '),
          throwsA(isA<SkillDuplicateNameException>()
              .having((e) => e.existingId, 'existingId', first.id)));
    });

    test('returnExisting policy returns the existing skill', () {
      final first = repo.create(name: 'Deploy');
      final again = repo.create(
          name: 'DEPLOY', onDuplicate: DuplicatePolicy.returnExisting);
      expect(again.id, first.id);
      expect(repo.count(), 1);
    });

    test('rename to an existing name is rejected', () {
      repo.create(name: 'A', id: 'a');
      repo.create(name: 'B', id: 'b');
      expect(() => repo.update('b', name: 'a'),
          throwsA(isA<SkillDuplicateNameException>()));
    });
  });

  group('invalid input', () {
    test('rejects bad values before touching the database', () {
      final bad = <void Function()>[
        () => repo.create(name: ''),
        () => repo.create(name: '   '),
        () => repo.create(name: 'x' * 81),
        () => repo.create(name: 'a\nb'),
        () => repo.create(name: 'ok', description: 'd' * 301),
        () => repo.create(name: 'ok', content: 'c' * 4001),
        () => repo.create(name: 'ok', content: 'a\u0000b'),
        () => repo.create(name: 'ok', type: ''),
        () => repo.create(name: 'ok', type: 'has space'),
        () => repo.create(name: 'ok', type: 'x' * 41),
        () => repo.create(name: 'ok', id: ''),
        () => repo.create(name: 'ok', id: 'bad id'),
        () => repo.create(name: 'ok', id: 'i' * 65),
        () => repo.create(name: 'ok', metadata: {'k': Object()}),
        () => repo.list(limit: 0),
        () => repo.list(limit: 501),
        () => repo.list(offset: -1),
        () => repo.search('   '),
        () => repo.update('a1'),
      ];
      for (final f in bad) {
        expect(f, throwsA(isA<SkillValidationException>()));
      }
      expect(repo.count(), 0);
    });
  });

  group('list / filter / search / paging', () {
    setUp(() {
      repo.create(name: 'Alpha', id: 'a', type: 'procedure', content: 'deploy the app');
      clock.tick();
      repo.create(name: 'Beta', id: 'b', type: 'checklist', description: '100% done');
      clock.tick();
      repo.create(name: 'Gamma', id: 'c', type: 'procedure', status: SkillStatus.archived);
    });

    test('default order is newest update first', () {
      expect(ids(repo.list()), ['c', 'b', 'a']);
    });
    test('filter by type and status', () {
      expect(ids(repo.list(type: 'procedure', sort: SkillSort.nameAsc)), ['a', 'c']);
      expect(ids(repo.list(status: SkillStatus.archived)), ['c']);
      expect(ids(repo.list(type: 'PROCEDURE', status: SkillStatus.active)), ['a']);
    });
    test('search matches name, description, content; AND of terms', () {
      expect(ids(repo.search('deploy')), ['a']);
      expect(ids(repo.search('beta')), ['b']);
      expect(ids(repo.search('deploy app')), ['a']);
      expect(ids(repo.search('deploy nothing')), isEmpty);
    });
    test('search treats % and _ literally', () {
      expect(ids(repo.search('100%')), ['b']);
      expect(repo.search('%'), hasLength(1));
      expect(repo.search('_'), isEmpty);
    });
    test('pagination is deterministic and count matches', () {
      expect(ids(repo.list(limit: 2)), ['c', 'b']);
      expect(ids(repo.list(limit: 2, offset: 2)), ['a']);
      expect(repo.count(), 3);
      expect(repo.count(type: 'procedure'), 2);
    });
  });

  group('update', () {
    test('partial update changes only given fields and moves updated_at', () {
      final s = repo.create(name: 'A', id: 'a', content: 'c1');
      clock.tick();
      final u = repo.update('a', content: 'c2');
      expect(u.content, 'c2');
      expect(u.name, 'A');
      expect(u.updatedAt.isAfter(s.updatedAt), isTrue);
      expect(u.createdAt, s.createdAt);
    });
    test('no real change writes nothing', () {
      final s = repo.create(name: 'A', id: 'a');
      clock.tick();
      expect(repo.update('a', name: 'A').updatedAt, s.updatedAt);
    });
    test('updated_at never goes backwards', () {
      final s = repo.create(name: 'A', id: 'a');
      clock.now = clock.now.subtract(const Duration(hours: 1));
      expect(repo.update('a', content: 'x').updatedAt.isAfter(s.updatedAt), isTrue);
    });
    test('can clear description; metadata replaces', () {
      repo.create(name: 'A', id: 'a', description: 'd', metadata: {'k': 1});
      clock.tick();
      final u = repo.update('a', description: '', metadata: {'z': 2});
      expect(u.description, '');
      expect(u.metadata, {'z': 2});
    });
    test('archive and reactivate', () {
      repo.create(name: 'A', id: 'a');
      clock.tick();
      expect(repo.setStatus('a', SkillStatus.archived).status, SkillStatus.archived);
      clock.tick();
      expect(repo.setStatus('a', SkillStatus.active).status, SkillStatus.active);
    });
    test('missing id and stale expectedUpdatedAt', () {
      expect(() => repo.update('zz', content: 'x'),
          throwsA(isA<SkillNotFoundException>()));
      final s = repo.create(name: 'A', id: 'a');
      clock.tick();
      repo.update('a', content: 'x');
      expect(() => repo.update('a', content: 'y', expectedUpdatedAt: s.updatedAt),
          throwsA(isA<SkillConflictException>()));
    });
  });

  group('controlled deletion', () {
    test('requires confirm and an archived skill', () {
      repo.create(name: 'A', id: 'a');
      expect(() => repo.delete('a', confirm: false),
          throwsA(isA<SkillDeletionRefusedException>()));
      expect(() => repo.delete('a', confirm: true),
          throwsA(isA<SkillDeletionRefusedException>()));
      expect(repo.getById('a'), isNotNull);
      repo.setStatus('a', SkillStatus.archived);
      expect(repo.delete('a', confirm: true), 0);
      expect(repo.getById('a'), isNull);
      expect(() => repo.delete('a', confirm: true),
          throwsA(isA<SkillNotFoundException>()));
    });

    test('linked skill refused unless detachLinks; linked rows survive', () {
      final k = KnowledgeRepository(brain, clock: clock.call);
      final x = ExperienceRepository(brain, clock: clock.call);
      final kn = k.create(title: 'K', content: 'kc');
      final ex = x.create(title: 'E', content: 'ec');
      repo.create(name: 'A', id: 'a', status: SkillStatus.archived);
      brain.raw.execute(
          'INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES (?, ?)',
          ['a', kn.id]);
      brain.raw.execute(
          'INSERT INTO skill_experiences (skill_id, experience_id) VALUES (?, ?)',
          ['a', ex.id]);
      expect(repo.linkedKnowledgeIds('a'), [kn.id]);
      expect(repo.linkedExperienceIds('a'), [ex.id]);
      expect(() => repo.delete('a', confirm: true),
          throwsA(isA<SkillDeletionRefusedException>()));
      expect(repo.delete('a', confirm: true, detachLinks: true), 2);
      expect(repo.getById('a'), isNull);
      expect(k.getById(kn.id), isNotNull);
      expect(x.getById(ex.id), isNotNull);
    });
  });

  group('shared database', () {
    test('uses the same connection as the other repositories', () {
      final m = MemoryRepository(brain, clock: clock.call);
      final mem = m.create(content: 'a memory');
      repo.create(name: 'S', id: 's1');
      expect(m.getById(mem.id), isNotNull);
      expect(repo.getById('s1'), isNotNull);
    });
    test('closed database raises BrainClosedException', () {
      final b = BrainDatabase.openInMemory();
      final r = SkillRepository(b);
      b.close();
      expect(() => r.create(name: 'x'), throwsA(isA<BrainClosedException>()));
      expect(() => r.list(), throwsA(isA<BrainClosedException>()));
    });
  });

  group('persistence after reopening', () {
    test('skills, status changes and deletions survive', () {
      final dir = Directory.systemTemp.createTempSync('idrici_skill_');
      final path = '${dir.path}${Platform.pathSeparator}idrici_brain.db';
      try {
        var b = BrainDatabase.openFile(path);
        var clk = FakeClock();
        var r = SkillRepository(b, clock: clk.call);
        r.create(name: 'Keep', id: 'k1', content: 'body', metadata: {'n': 1});
        clk.tick();
        r.create(name: 'Gone', id: 'k2', status: SkillStatus.archived);
        r.delete('k2', confirm: true);
        clk.tick();
        r.update('k1', content: 'body (edited)');
        final brainId = b.brainId;
        b.close();

        b = BrainDatabase.openFile(path);
        r = SkillRepository(b, clock: FakeClock().call);
        final got = r.getById('k1')!;
        expect(got.content, 'body (edited)');
        expect(got.metadata, {'n': 1});
        expect(r.getById('k2'), isNull);
        expect(r.count(), 1);
        expect(ids(r.search('edited')), ['k1']);
        expect(b.brainId, brainId);
        b.close();
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });
}
