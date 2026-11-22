import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_experience.dart';
import 'package:idrici_ai/brain/brain_memory.dart';
import 'package:idrici_ai/brain/brain_migration.dart';
import 'package:idrici_ai/brain/experience_exceptions.dart';
import 'package:idrici_ai/brain/experience_repository.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/memory_repository.dart';

// Part 2C2-A tests for ExperienceRepository.
// STATUS: written but NOT executed in the authoring environment (no Dart or
// Flutter SDK, no network). The same scenarios WERE executed against real
// SQLite by tools/check_experiences_repository.py (SQL level only).

class FakeClock {
  DateTime now = DateTime.utc(2026, 11, 19, 20, 0, 0);
  DateTime call() => now;
  void tick([int ms = 1000]) => now = now.add(Duration(milliseconds: ms));
}

void main() {
  late BrainDatabase brain;
  late FakeClock clock;
  late ExperienceRepository repo;

  List<String> ids(List<BrainExperience> l) => l.map((e) => e.id).toList();

  void addProject(String id) => brain.raw
      .execute('INSERT INTO projects (id, name) VALUES (?, ?)', [id, 'P $id']);
  void addTask(String id, String? projectId) => brain.raw.execute(
      'INSERT INTO tasks (id, project_id, title) VALUES (?, ?, ?)',
      [id, projectId, 'T $id']);
  void addSkill(String id) => brain.raw.execute(
      'INSERT INTO skills (id, name, content) VALUES (?, ?, ?)',
      [id, 'Skill $id', 'c']);
  void linkSkill(String skillId, String experienceId) => brain.raw.execute(
      'INSERT INTO skill_experiences (skill_id, experience_id) VALUES (?, ?)',
      [skillId, experienceId]);
  int rows(String sql) => brain.raw.select(sql).first['c'] as int;

  setUp(() {
    brain = BrainDatabase.openInMemory();
    clock = FakeClock();
    repo = ExperienceRepository(brain, clock: clock.call);
  });

  tearDown(() => brain.close());

  group('create', () {
    test('trims, normalises type, applies defaults', () {
      final e = repo.create(
        title: '  Retry on 503  ',
        content: '  Back off exponentially  ',
        outcome: '  worked  ',
        type: ' Lesson ',
        metadata: {'k': [1, 2]},
      );
      expect(e.title, 'Retry on 503');
      expect(e.content, 'Back off exponentially');
      expect(e.outcome, 'worked');
      expect(e.type, 'lesson');
      expect(e.status, ExperienceStatus.proposed);
      expect(e.source, ExperienceSource.user);
      expect(e.projectId, isNull);
      expect(e.taskId, isNull);
      expect(e.metadata, {'k': [1, 2]});
      expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(e.id), isTrue);
      expect(e.createdAt, e.updatedAt);
      expect(e.createdAt.isUtc, isTrue);
    });

    test('default status is proposed, never verified', () {
      expect(repo.create(title: 'T', content: 'C').status,
          ExperienceStatus.proposed);
    });

    test('stores UTC ISO-8601 timestamps with milliseconds', () {
      repo.create(title: 'T', content: 'C', id: 't1');
      final raw = brain.raw
          .select('SELECT created_at FROM experiences WHERE id = ?', ['t1'])
          .first['created_at'];
      expect(raw, '2026-11-19T20:00:00.000Z');
    });

    test('honours id, explicit status and Arabic text; outcome is optional', () {
      expect(repo.create(title: 'T', content: 'C', id: 'custom-1').id,
          'custom-1');
      expect(
          repo
              .create(title: 'V', content: 'verified one', status: ExperienceStatus.verified)
              .status,
          ExperienceStatus.verified);
      final ar = repo.create(title: 'عنوان', content: 'محتوى عربي', outcome: 'نجح');
      expect(ar.outcome, 'نجح');
      expect(repo.create(title: 'O', content: 'no outcome').outcome, '');
    });

    test('an extracted experience can only start as proposed', () {
      expect(
          repo
              .create(title: 'E', content: 'extracted', source: ExperienceSource.extracted)
              .status,
          ExperienceStatus.proposed);
      for (final s in [
        ExperienceStatus.verified,
        ExperienceStatus.useful,
        ExperienceStatus.failed,
      ]) {
        expect(
            () => repo.create(
                title: 'E$s', content: 'c', source: ExperienceSource.extracted, status: s),
            throwsA(isA<ExperienceValidationException>()));
      }
    });
  });

  group('read', () {
    test('getById, null for unknown, getRequired throws', () {
      repo.create(title: 'alpha', content: 'first', id: 'a1');
      expect(repo.getById('a1')!.title, 'alpha');
      expect(repo.getById('missing'), isNull);
      expect(() => repo.getRequired('missing'),
          throwsA(isA<ExperienceNotFoundException>()));
      expect(() => repo.getById('  '),
          throwsA(isA<ExperienceValidationException>()));
    });
  });

  group('list, sort, paging', () {
    setUp(() {
      for (final t in ['delta', 'Alpha', 'charlie', 'bravo', 'echo']) {
        final i = ['delta', 'Alpha', 'charlie', 'bravo', 'echo'].indexOf(t);
        repo.create(title: t, content: 'body $i', id: 'k$i');
        clock.tick();
      }
    });

    test('default order is updated_at DESC; every sort works', () {
      expect(ids(repo.list()), ['k4', 'k3', 'k2', 'k1', 'k0']);
      expect(ids(repo.list(sort: ExperienceSort.updatedAsc)),
          ['k0', 'k1', 'k2', 'k3', 'k4']);
      expect(ids(repo.list(sort: ExperienceSort.createdDesc)),
          ['k4', 'k3', 'k2', 'k1', 'k0']);
      expect(ids(repo.list(sort: ExperienceSort.createdAsc)),
          ['k0', 'k1', 'k2', 'k3', 'k4']);
      expect(
          repo.list(sort: ExperienceSort.titleAsc).map((e) => e.title).toList(),
          ['Alpha', 'bravo', 'charlie', 'delta', 'echo']);
    });

    test('paging covers every row exactly once; offset past the end is empty', () {
      final paged = [
        ...repo.list(limit: 2),
        ...repo.list(limit: 2, offset: 2),
        ...repo.list(limit: 2, offset: 4),
      ];
      expect(ids(paged), ['k4', 'k3', 'k2', 'k1', 'k0']);
      expect(repo.count(), 5);
      expect(repo.list(limit: 2, offset: 10), isEmpty);
    });

    test('invalid limit / offset are rejected', () {
      expect(() => repo.list(limit: 0), throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.list(limit: 501), throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.list(offset: -1), throwsA(isA<ExperienceValidationException>()));
      expect(repo.list(limit: 500), hasLength(5));
    });

    test('identical timestamps are ordered deterministically by id', () {
      final b2 = BrainDatabase.openInMemory();
      final c2 = FakeClock();
      final r2 = ExperienceRepository(b2, clock: c2.call);
      for (final i in ['c', 'a', 'b']) {
        r2.create(title: 'same $i', content: 'x', id: i);
      }
      expect(ids(r2.list()), ['a', 'b', 'c']);
      b2.close();
    });
  });

  group('filters', () {
    setUp(() {
      addProject('p1');
      addProject('p2');
      addTask('t1', 'p1');
      addTask('t2', 'p2');
      repo.create(title: 'l1', content: 'lesson one', id: 'l1', type: 'lesson');
      clock.tick();
      repo.create(
          title: 'l2',
          content: 'lesson two',
          id: 'l2',
          type: 'lesson',
          status: ExperienceStatus.verified);
      clock.tick();
      repo.create(
          title: 'w1',
          content: 'warning one',
          id: 'w1',
          type: 'warning',
          status: ExperienceStatus.failed,
          projectId: 'p1');
      clock.tick();
      repo.create(
          title: 'w2',
          content: 'warning two',
          id: 'w2',
          type: 'warning',
          status: ExperienceStatus.useful,
          projectId: 'p1',
          taskId: 't1');
      clock.tick();
      repo.create(
          title: 'w3',
          content: 'warning three',
          id: 'w3',
          type: 'warning',
          projectId: 'p2',
          taskId: 't2');
    });

    test('by type (normalised like create)', () {
      expect(ids(repo.list(type: 'lesson')).toSet(), {'l1', 'l2'});
      expect(ids(repo.list(type: ' LESSON ')).toSet(), {'l1', 'l2'});
      expect(repo.list(type: 'nothing'), isEmpty);
      expect(() => repo.list(type: 'bad type'),
          throwsA(isA<ExperienceValidationException>()));
    });

    test('by status', () {
      expect(ids(repo.list(status: ExperienceStatus.verified)), ['l2']);
      expect(ids(repo.list(status: ExperienceStatus.proposed)).toSet(), {'l1', 'w3'});
      expect(ids(repo.list(status: ExperienceStatus.failed)), ['w1']);
      expect(ids(repo.list(status: ExperienceStatus.useful)), ['w2']);
    });

    test('by project, by task and combined filters', () {
      expect(ids(repo.list(projectId: 'p1')).toSet(), {'w1', 'w2'});
      expect(ids(repo.list(taskId: 't2')), ['w3']);
      expect(ids(repo.list(projectId: 'p1', taskId: 't1')), ['w2']);
      expect(ids(repo.list(type: 'warning', status: ExperienceStatus.useful)), ['w2']);
      expect(repo.list(projectId: 'ghost'), isEmpty);
      expect(() => repo.list(projectId: 'bad id'),
          throwsA(isA<ExperienceValidationException>()));
    });

    test('count honours the same filters', () {
      expect(repo.count(type: 'warning'), 3);
      expect(repo.count(status: ExperienceStatus.proposed), 2);
      expect(repo.count(projectId: 'p1'), 2);
      expect(repo.count(taskId: 't1'), 1);
      expect(repo.count(type: 'warning', projectId: 'p1', search: 'two'), 1);
    });
  });

  group('search', () {
    setUp(() {
      repo.create(title: 'Flutter basics', content: 'Widgets are immutable', outcome: 'shipped', id: 's1');
      clock.tick();
      repo.create(title: 'SQLite tips', content: 'Use WAL for concurrency; 100% safe_ish', id: 's2');
      clock.tick();
      repo.create(title: 'Misc', content: 'Flutter and SQLite together', outcome: 'needed a rollback', id: 's3');
      clock.tick();
      repo.create(title: 'دليل', content: 'كيفية استخدام الذاكرة', outcome: 'نتيجة جيدة', id: 's4');
      clock.tick();
      repo.create(title: 'Path', content: r'C:\temp\file', id: 's5');
    });

    test('matches title, content or outcome; terms are ANDed', () {
      expect(ids(repo.search('flutter')).toSet(), {'s1', 's3'});
      expect(ids(repo.search('flutter sqlite')), ['s3']);
      expect(ids(repo.search('rollback')), ['s3']);
      expect(ids(repo.search('shipped')), ['s1']);
      expect(ids(repo.search('sqlite concurrency')), ['s2']);
    });

    test('%, _ and backslash are literal', () {
      expect(ids(repo.search('100%')), ['s2']);
      expect(ids(repo.search('%')), ['s2']);
      expect(ids(repo.search('safe_ish')), ['s2']);
      expect(ids(repo.search('safe-ish')), isEmpty);
      expect(ids(repo.search(r'\temp')), ['s5']);
    });

    test('Arabic text and SQL-injection text', () {
      expect(ids(repo.search('الذاكرة')), ['s4']);
      expect(ids(repo.search('نتيجة')), ['s4']);
      expect(ids(repo.search("x' OR '1'='1")), isEmpty);
      expect(ids(repo.search("'; DROP TABLE experiences; --")), isEmpty);
      expect(repo.count(), 5);
    });

    test('empty, oversized and over-long queries are rejected', () {
      expect(() => repo.search('   '), throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.search('a ' * 9), throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.search('a' * 201), throwsA(isA<ExperienceValidationException>()));
    });

    test('search honours sort and pagination', () {
      expect(ids(repo.search('flutter', sort: ExperienceSort.createdAsc)), ['s1', 's3']);
      expect(ids(repo.search('flutter', limit: 1)), ['s3']);
      expect(ids(repo.search('flutter', limit: 1, offset: 1)), ['s1']);
    });
  });

  group('update', () {
    setUp(() {
      addProject('p1');
      addProject('p2');
      addTask('t1', 'p1');
      addTask('t0', null);
    });

    test('partial update trims and keeps the other fields', () {
      final e = repo.create(title: 'orig', content: 'orig body', id: 'u1', metadata: {'a': 1});
      clock.tick();
      final u = repo.update('u1', title: '  new title ', content: ' new body ', outcome: ' ok ', type: 'Warning');
      expect(u.title, 'new title');
      expect(u.content, 'new body');
      expect(u.outcome, 'ok');
      expect(u.type, 'warning');
      expect(u.updatedAt.isAfter(e.updatedAt), isTrue);
      expect(u.createdAt, e.createdAt);
      expect(u.source, ExperienceSource.user);
      expect(u.metadata, {'a': 1});
    });

    test('status can be promoted and demoted; metadata replaces; outcome can be cleared', () {
      repo.create(title: 'T', content: 'C', id: 'u1', outcome: 'x');
      clock.tick();
      expect(repo.update('u1', status: ExperienceStatus.verified).status, ExperienceStatus.verified);
      clock.tick();
      expect(repo.setStatus('u1', ExperienceStatus.useful).status, ExperienceStatus.useful);
      clock.tick();
      expect(repo.setStatus('u1', ExperienceStatus.proposed).status, ExperienceStatus.proposed);
      clock.tick();
      expect(repo.update('u1', metadata: {'b': 2}).metadata, {'b': 2});
      clock.tick();
      expect(repo.update('u1', outcome: '').outcome, '');
    });

    test('a no-op update writes nothing and keeps updated_at', () {
      repo.create(title: 'T', content: 'C', id: 'u1');
      final before = repo.getById('u1')!;
      clock.tick();
      expect(repo.update('u1', title: 'T').updatedAt, before.updatedAt);
    });

    test('project and task can be attached and cleared', () {
      repo.create(title: 'T', content: 'C', id: 'u1');
      clock.tick();
      expect(repo.update('u1', projectId: 'p1').projectId, 'p1');
      clock.tick();
      final withTask = repo.update('u1', taskId: 't1');
      expect(withTask.taskId, 't1');
      expect(withTask.projectId, 'p1');
      clock.tick();
      expect(repo.update('u1', clearTask: true).taskId, isNull);
      clock.tick();
      expect(repo.update('u1', clearProject: true).projectId, isNull);
      clock.tick();
      expect(repo.update('u1', taskId: 't0').taskId, 't0');
      clock.tick();
      expect(repo.update('u1', projectId: 'p2').projectId, 'p2');
    });

    test('invalid updates are rejected and write nothing', () {
      repo.create(title: 'T', content: 'C', id: 'u1');
      expect(() => repo.update('u1'), throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.update('nope', title: 'x'), throwsA(isA<ExperienceNotFoundException>()));
      expect(() => repo.update('u1', title: ' '), throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.update('u1', content: 'x' * 4001), throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.update('u1', outcome: 'x' * 1001), throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.update('u1', type: 'bad type'), throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.update('u1', projectId: 'p1', clearProject: true),
          throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.update('u1', taskId: 't1', clearTask: true),
          throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.update('u1', projectId: 'ghost'), throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.update('u1', taskId: 'ghost'), throwsA(isA<ExperienceValidationException>()));
      expect(repo.getById('u1')!.title, 'T');
    });

    test('expectedUpdatedAt detects a concurrent change', () {
      repo.create(title: 'T', content: 'C', id: 'u1');
      final seen = repo.getById('u1')!;
      clock.tick();
      repo.update('u1', title: 'changed elsewhere');
      expect(() => repo.update('u1', title: 'stale', expectedUpdatedAt: seen.updatedAt),
          throwsA(isA<ExperienceConflictException>()));
      expect(repo.getById('u1')!.title, 'changed elsewhere');
      final fresh = repo.getById('u1')!;
      clock.tick();
      expect(repo.update('u1', title: 'ok', expectedUpdatedAt: fresh.updatedAt).title, 'ok');
    });

    test('updated_at never moves backwards when the clock does', () {
      repo.create(title: 'T', content: 'C', id: 'u1');
      final before = repo.getById('u1')!;
      clock.now = clock.now.subtract(const Duration(days: 1));
      final after = repo.update('u1', content: 'clock went back');
      expect(after.updatedAt, before.updatedAt.add(const Duration(milliseconds: 1)));
    });
  });

  group('relationships', () {
    setUp(() {
      addProject('pA');
      addProject('pB');
      addTask('tA', 'pA');
      addTask('tNone', null);
    });

    test('unknown project / task are rejected with a clear error', () {
      expect(() => repo.create(title: 't', content: 'c', projectId: 'ghost'),
          throwsA(isA<ExperienceValidationException>()));
      expect(() => repo.create(title: 't', content: 'c', taskId: 'ghost'),
          throwsA(isA<ExperienceValidationException>()));
      expect(repo.count(), 0);
    });

    test('a task of project A cannot be attached to project B', () {
      expect(
          () => repo.create(title: 't', content: 'c', projectId: 'pB', taskId: 'tA'),
          throwsA(isA<ExperienceRelationException>()));
      expect(repo.count(), 0);
    });

    test('consistent combinations are accepted; the project is not silently inferred', () {
      final e1 = repo.create(title: 'ok', content: 'task+project', id: 'e1', projectId: 'pA', taskId: 'tA');
      expect(e1.projectId, 'pA');
      expect(e1.taskId, 'tA');
      final e2 = repo.create(title: 'task only', content: 'no project', id: 'e2', taskId: 'tA');
      expect(e2.projectId, isNull);
      final e3 = repo.create(title: 'none', content: 'project-less task', id: 'e3', projectId: 'pB', taskId: 'tNone');
      expect(e3.projectId, 'pB');
    });

    test('update refuses a project that conflicts with the task', () {
      repo.create(title: 'task only', content: 'no project', id: 'e2', taskId: 'tA');
      expect(() => repo.update('e2', projectId: 'pB'),
          throwsA(isA<ExperienceRelationException>()));
      expect(repo.getById('e2')!.projectId, isNull);
      expect(repo.update('e2', projectId: 'pA').projectId, 'pA');
    });

    test('deleting a project or a task keeps the experience (SET NULL)', () {
      repo.create(title: 'a', content: 'b', id: 'e1', projectId: 'pA', taskId: 'tA');
      brain.raw.execute('DELETE FROM tasks WHERE id = ?', ['tA']);
      var e = repo.getById('e1')!;
      expect(e.taskId, isNull);
      expect(e.projectId, 'pA');
      brain.raw.execute('DELETE FROM projects WHERE id = ?', ['pA']);
      e = repo.getById('e1')!;
      expect(e.projectId, isNull);
      expect(repo.count(), 1);
    });

    test('linkedSkillIds is read-only information', () {
      repo.create(title: 'linked', content: 'to skills', id: 'lk');
      addSkill('sk1');
      addSkill('sk2');
      linkSkill('sk2', 'lk');
      clock.tick();
      linkSkill('sk1', 'lk');
      expect(repo.linkedSkillIds('lk').toSet(), {'sk1', 'sk2'});
      expect(repo.linkedSkillIds('lk'), hasLength(2));
      repo.create(title: 'free', content: 'no links', id: 'fr');
      expect(repo.linkedSkillIds('fr'), isEmpty);
      expect(() => repo.linkedSkillIds('ghost'),
          throwsA(isA<ExperienceNotFoundException>()));
    });
  });

  group('duplicates', () {
    setUp(() {
      addProject('p1');
      addTask('t1', 'p1');
      repo.create(title: 'Same', content: 'Same body', id: 'd1');
    });

    test('duplicate id never overwrites', () {
      expect(() => repo.create(title: 'Other', content: 'Other body', id: 'd1'),
          throwsA(isA<ExperienceDuplicateIdException>()));
      expect(() => repo.create(title: 'Other', content: 'Other body', id: '  d1  '),
          throwsA(isA<ExperienceDuplicateIdException>()));
      expect(repo.getById('d1')!.title, 'Same');
      expect(repo.count(), 1);
    });

    test('same title+content is a duplicate (case/space-insensitive), carries the id', () {
      expect(() => repo.create(title: 'same', content: 'SAME BODY'),
          throwsA(isA<ExperienceDuplicateContentException>()));
      expect(() => repo.create(title: '  Same ', content: '  Same body  '),
          throwsA(isA<ExperienceDuplicateContentException>()
              .having((e) => e.existingId, 'existingId', 'd1')));
    });

    test('returnExisting returns the stored row and writes nothing', () {
      final e = repo.create(
          title: 'Same', content: 'Same body', onDuplicate: DuplicatePolicy.returnExisting);
      expect(e.id, 'd1');
      expect(repo.count(), 1);
    });

    test('different text, project or task is not a duplicate', () {
      expect(repo.create(title: 'Same', content: 'different body').id, isNot('d1'));
      expect(repo.create(title: 'Different', content: 'Same body').id, isNot('d1'));
      expect(repo.create(title: 'Same', content: 'Same body', projectId: 'p1').projectId, 'p1');
      expect(() => repo.create(title: 'Same', content: 'Same body', projectId: 'p1'),
          throwsA(isA<ExperienceDuplicateContentException>()));
      expect(repo.create(title: 'Same', content: 'Same body', projectId: 'p1', taskId: 't1').taskId, 't1');
      expect(() => repo.create(title: 'Same', content: 'Same body', projectId: 'p1', taskId: 't1'),
          throwsA(isA<ExperienceDuplicateContentException>()));
    });

    test('update into a duplicate is refused; own text is not a duplicate of itself', () {
      repo.create(title: 'Other', content: 'Other body', id: 'd2');
      expect(() => repo.update('d2', title: 'Same', content: 'Same body'),
          throwsA(isA<ExperienceDuplicateContentException>()));
      expect(repo.getById('d2')!.title, 'Other');
      expect(repo.update('d1', title: 'Same').title, 'Same');
    });

    test('raw SQL duplicate id is rejected by the primary key', () {
      expect(
          () => brain.raw.execute(
              "INSERT INTO experiences (id, title, content) VALUES ('d1','x','y')"),
          throwsA(anything));
    });
  });

  group('invalid input', () {
    final cases = <String, void Function(ExperienceRepository)>{
      'blank title': (r) => r.create(title: '   ', content: 'c'),
      'title > 120': (r) => r.create(title: 't' * 121, content: 'c'),
      'title with newline': (r) => r.create(title: 'a\nb', content: 'c'),
      'title with NUL': (r) => r.create(title: 'a\u0000b', content: 'c'),
      'blank content': (r) => r.create(title: 't', content: '   '),
      'content > 4000': (r) => r.create(title: 't', content: 'x' * 4001),
      'content with NUL': (r) => r.create(title: 't', content: 'a\u0000b'),
      'outcome > 1000': (r) => r.create(title: 't', content: 'c', outcome: 'o' * 1001),
      'outcome with NUL': (r) => r.create(title: 't', content: 'c', outcome: 'a\u0000'),
      'blank type': (r) => r.create(title: 't', content: 'c', type: ' '),
      'type with space': (r) => r.create(title: 't', content: 'c', type: 'two words'),
      'type > 40': (r) => r.create(title: 't', content: 'c', type: 'a' * 41),
      'id with space': (r) => r.create(title: 't', content: 'c', id: 'a b'),
      'id with slash': (r) => r.create(title: 't', content: 'c', id: 'a/b'),
      'id > 64': (r) => r.create(title: 't', content: 'c', id: 'a' * 65),
      'invalid projectId': (r) => r.create(title: 't', content: 'c', projectId: 'bad id'),
      'invalid taskId': (r) => r.create(title: 't', content: 'c', taskId: 'bad/id'),
      'metadata not encodable': (r) =>
          r.create(title: 't', content: 'c', metadata: {'x': Object()}),
      'metadata > 16KB': (r) =>
          r.create(title: 't', content: 'c', metadata: {'x': 'y' * 17000}),
    };
    cases.forEach((name, body) {
      test('rejects $name', () {
        expect(() => body(repo), throwsA(isA<ExperienceValidationException>()));
        expect(repo.count(), 0);
      });
    });

    test('exact maximum lengths and tab/newline in content are accepted', () {
      final e = repo.create(
          title: 't' * 120,
          content: 'c' * 4000,
          outcome: 'o' * 1000,
          id: 'i' * 64,
          type: 'z' * 40);
      expect(e.id, 'i' * 64);
      expect(repo.create(title: 'plain', content: 'line1\nline2\ttab', id: 'ok2').content,
          'line1\nline2\ttab');
    });

    test('database CHECK constraints are a second line of defence', () {
      expect(
          () => brain.raw.execute(
              "INSERT INTO experiences (id, title, content, status) VALUES ('r1','t','c','active')"),
          throwsA(anything));
      expect(
          () => brain.raw.execute(
              "INSERT INTO experiences (id, title, content, metadata) VALUES ('r2','t','c','{bad')"),
          throwsA(anything));
    });
  });

  group('controlled deletion', () {
    setUp(() {
      repo.create(title: 'p', content: 'proposed', id: 'x-p');
      repo.create(title: 'f', content: 'failed', id: 'x-f', status: ExperienceStatus.failed);
      repo.create(title: 'v', content: 'verified', id: 'x-v', status: ExperienceStatus.verified);
      repo.create(title: 'u', content: 'useful', id: 'x-u', status: ExperienceStatus.useful);
    });

    test('requires confirm: true', () {
      expect(() => repo.delete('x-p', confirm: false),
          throwsA(isA<ExperienceDeletionRefusedException>()));
      expect(repo.getById('x-p'), isNotNull);
    });

    test('verified and useful experiences are protected until demoted', () {
      expect(() => repo.delete('x-v', confirm: true),
          throwsA(isA<ExperienceDeletionRefusedException>()));
      expect(() => repo.delete('x-u', confirm: true),
          throwsA(isA<ExperienceDeletionRefusedException>()));
      expect(repo.getById('x-v'), isNotNull);
      repo.update('x-v', status: ExperienceStatus.proposed);
      expect(repo.delete('x-v', confirm: true), 0);
      expect(repo.getById('x-v'), isNull);
    });

    test('proposed and failed experiences can be deleted', () {
      expect(repo.delete('x-f', confirm: true), 0);
      expect(repo.getById('x-f'), isNull);
      expect(repo.getById('x-u'), isNotNull);
    });

    test('unknown or blank id', () {
      expect(() => repo.delete('ghost', confirm: true),
          throwsA(isA<ExperienceNotFoundException>()));
      expect(() => repo.delete(' ', confirm: true),
          throwsA(isA<ExperienceValidationException>()));
    });

    test('linked to skills: refused, unless detachLinks (links only)', () {
      addSkill('sk1');
      addSkill('sk2');
      linkSkill('sk1', 'x-p');
      linkSkill('sk2', 'x-p');
      expect(() => repo.delete('x-p', confirm: true),
          throwsA(isA<ExperienceDeletionRefusedException>()));
      expect(repo.getById('x-p'), isNotNull);
      expect(rows('SELECT COUNT(*) AS c FROM skill_experiences'), 2);
      expect(repo.delete('x-p', confirm: true, detachLinks: true), 2);
      expect(repo.getById('x-p'), isNull);
      expect(rows('SELECT COUNT(*) AS c FROM skill_experiences'), 0);
      expect(rows('SELECT COUNT(*) AS c FROM skills'), 2);
    });

    test('detachLinks does not bypass the protected-status rule', () {
      expect(() => repo.delete('x-u', confirm: true, detachLinks: true),
          throwsA(isA<ExperienceDeletionRefusedException>()));
    });

    test('deleting an experience never touches its project', () {
      addProject('pp');
      repo.create(title: 'ep', content: 'has project', id: 'x-pp', projectId: 'pp');
      repo.delete('x-pp', confirm: true);
      expect(rows("SELECT COUNT(*) AS c FROM projects WHERE id = 'pp'"), 1);
    });
  });

  group('transactions, rollback and shared database', () {
    test('a failed create leaves nothing behind and the repo keeps working', () {
      addProject('pz');
      expect(
          () => repo.create(
              title: 'a', content: 'b', id: 'atom', projectId: 'pz', taskId: 'ghost'),
          throwsA(isA<BrainStorageException>()));
      expect(repo.getById('atom'), isNull);
      expect(repo.count(), 0);
      expect(repo.create(title: 'ok', content: 'ok', id: 'k2').id, 'k2');
    });

    test('a failed update changes nothing', () {
      addProject('pA');
      addProject('pB');
      addTask('tA', 'pA');
      repo.create(title: 'T', content: 'C', id: 'e1', taskId: 'tA');
      final before = repo.getById('e1')!;
      expect(() => repo.update('e1', title: 'half', projectId: 'pB'),
          throwsA(isA<ExperienceRelationException>()));
      final after = repo.getById('e1')!;
      expect(after.title, 'T');
      expect(after.updatedAt, before.updatedAt);
    });

    test('Memories, Knowledge and Experiences share one connection and database', () {
      final memories = MemoryRepository(brain, clock: clock.call);
      final knowledge = KnowledgeRepository(brain, clock: clock.call);
      memories.create(content: 'a memory', id: 'm1');
      knowledge.create(title: 'K', content: 'kc', id: 'k1', memoryIds: ['m1']);
      repo.create(title: 'E', content: 'ec', id: 'e1');
      expect(identical(brain.raw, brain.raw), isTrue);
      expect(brain.raw.select('PRAGMA database_list'), hasLength(1));
      expect(memories.getById('m1'), isNotNull);
      expect(knowledge.getById('k1'), isNotNull);
      expect(repo.getById('e1'), isNotNull);
      expect(memories.count(), 1);
      expect(knowledge.count(), 1);
    });

    test('a project shared with memories is detached from both when deleted', () {
      final memories = MemoryRepository(brain, clock: clock.call);
      addProject('shared');
      memories.create(content: 'm', id: 'm1', projectId: 'shared');
      repo.create(title: 'E', content: 'ec', id: 'e1', projectId: 'shared');
      brain.raw.execute('DELETE FROM projects WHERE id = ?', ['shared']);
      expect(memories.getById('m1')!.projectId, isNull);
      expect(repo.getById('e1')!.projectId, isNull);
      expect(memories.count(), 1);
      expect(repo.count(), 1);
    });

    test('closed database raises BrainClosedException', () {
      brain.close();
      expect(() => repo.getById('a1'), throwsA(isA<BrainClosedException>()));
      expect(() => repo.create(title: 't', content: 'c'),
          throwsA(isA<BrainClosedException>()));
      // tearDown closes again: safe.
    });

    test('unreadable stored date is reported, not hidden', () {
      repo.create(title: 'T', content: 'C', id: 't1');
      brain.raw.execute("UPDATE experiences SET updated_at = 'yesterday' WHERE id = 't1'");
      expect(() => repo.getById('t1'), throwsA(isA<ExperienceDataException>()));
    });
  });

  group('persistence after reopening', () {
    test('experiences, relations, status changes and deletions survive', () {
      final dir = Directory.systemTemp.createTempSync('idrici_exp_');
      final path = '${dir.path}${Platform.pathSeparator}idrici_brain.db';
      try {
        var b = BrainDatabase.openFile(path);
        var clk = FakeClock();
        var r = ExperienceRepository(b, clock: clk.call);
        b.raw.execute("INSERT INTO projects (id, name) VALUES ('fp','FP')");
        b.raw.execute("INSERT INTO tasks (id, project_id, title) VALUES ('ft','fp','FT')");
        b.raw.execute("INSERT INTO skills (id, name, content) VALUES ('fs','File skill','c')");
        r.create(
            title: 'persist me',
            content: 'persist body',
            outcome: 'persisted',
            id: 'pk1',
            metadata: {'n': 1},
            projectId: 'fp',
            taskId: 'ft');
        clk.tick();
        r.create(title: 'status me', content: 'status body', id: 'pk2');
        r.update('pk2', status: ExperienceStatus.verified);
        r.create(title: 'delete me', content: 'delete body', id: 'pk3');
        r.delete('pk3', confirm: true);
        r.create(title: 'linked', content: 'linked body', id: 'pk5');
        b.raw.execute("INSERT INTO skill_experiences (skill_id, experience_id) VALUES ('fs','pk5')");
        clk.tick();
        r.update('pk1', content: 'persist body (edited)');
        final brainId = b.brainId;
        b.close();

        b = BrainDatabase.openFile(path);
        clk = FakeClock();
        r = ExperienceRepository(b, clock: clk.call);
        final got = r.getById('pk1')!;
        expect(got.content, 'persist body (edited)');
        expect(got.outcome, 'persisted');
        expect(got.metadata, {'n': 1});
        expect(got.projectId, 'fp');
        expect(got.taskId, 'ft');
        expect(r.getById('pk2')!.status, ExperienceStatus.verified);
        expect(r.getById('pk3'), isNull);
        expect(r.linkedSkillIds('pk5'), ['fs']);
        expect(r.count(), 3);
        expect(got.updatedAt.isAfter(got.createdAt), isTrue);
        expect(ids(r.search('persisted')), ['pk1']);
        expect(ids(r.list(projectId: 'fp')), ['pk1']);
        expect(b.brainId, brainId);
        b.close();
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });
}
