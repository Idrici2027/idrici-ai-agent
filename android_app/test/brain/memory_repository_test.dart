import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_memory.dart';
import 'package:idrici_ai/brain/brain_migration.dart';
import 'package:idrici_ai/brain/memory_exceptions.dart';
import 'package:idrici_ai/brain/memory_repository.dart';

// Part 2C1-A tests for MemoryRepository.
// STATUS: written but NOT executed in the authoring environment (no Dart or
// Flutter SDK, no network). The same scenarios WERE executed against real
// SQLite by tools/check_memories_repository.py (SQL level only).

/// Controllable clock so ordering and updated_at are deterministic.
class FakeClock {
  DateTime now = DateTime.utc(2026, 11, 19, 20, 0, 0);
  DateTime call() => now;
  void tick([int ms = 1000]) => now = now.add(Duration(milliseconds: ms));
}

void main() {
  late BrainDatabase brain;
  late FakeClock clock;
  late MemoryRepository repo;

  void addProject(String id) => brain.raw
      .execute('INSERT INTO projects (id, name) VALUES (?, ?)', [id, 'P $id']);

  setUp(() {
    brain = BrainDatabase.openInMemory();
    clock = FakeClock();
    repo = MemoryRepository(brain, clock: clock.call);
  });

  tearDown(() => brain.close());

  group('create', () {
    test('trims content, normalises type, applies defaults', () {
      final m = repo.create(
        content: '  The user prefers Arabic  ',
        type: ' Preference ',
        metadata: {'k': [1, 2]},
      );
      expect(m.content, 'The user prefers Arabic');
      expect(m.type, 'preference');
      expect(m.status, MemoryStatus.active);
      expect(m.source, MemorySource.user);
      expect(m.metadata, {'k': [1, 2]});
      expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(m.id), isTrue);
      expect(m.createdAt, m.updatedAt);
      expect(m.createdAt.isUtc, isTrue);
    });

    test('stores UTC ISO-8601 timestamps with milliseconds', () {
      repo.create(content: 'x', id: 'a1');
      final raw = brain.raw
          .select('SELECT created_at FROM memories WHERE id = ?', ['a1'])
          .first['created_at'];
      expect(raw, '2026-11-19T20:00:00.000Z');
    });

    test('honours a caller-supplied id, project and source', () {
      addProject('p1');
      final m = repo.create(
        content: 'in project',
        id: 'custom-1',
        projectId: 'p1',
        source: MemorySource.extracted,
      );
      expect(m.id, 'custom-1');
      expect(m.projectId, 'p1');
      expect(m.source, MemorySource.extracted);
    });

    test('Arabic text round-trips', () {
      final m = repo.create(content: 'يفضل اللغة العربية');
      expect(repo.getById(m.id)!.content, 'يفضل اللغة العربية');
    });
  });

  group('read', () {
    test('by id, unknown id and blank id', () {
      repo.create(content: 'alpha', id: 'a1');
      expect(repo.getById('a1')!.content, 'alpha');
      expect(repo.getById('missing'), isNull);
      expect(() => repo.getRequired('missing'),
          throwsA(isA<MemoryNotFoundException>()));
      expect(() => repo.getById('  '),
          throwsA(isA<MemoryValidationException>()));
    });
  });

  group('list, sort and paging', () {
    setUp(() {
      for (var i = 0; i < 5; i++) {
        repo.create(content: 'item $i', id: 'm$i');
        clock.tick();
      }
    });

    List<String> ids(List<BrainMemory> l) => l.map((m) => m.id).toList();

    test('default order is updated_at DESC', () {
      expect(ids(repo.list()), ['m4', 'm3', 'm2', 'm1', 'm0']);
    });

    test('all four sort orders', () {
      expect(ids(repo.list(sort: MemorySort.updatedAsc)),
          ['m0', 'm1', 'm2', 'm3', 'm4']);
      expect(ids(repo.list(sort: MemorySort.createdDesc)),
          ['m4', 'm3', 'm2', 'm1', 'm0']);
      expect(ids(repo.list(sort: MemorySort.createdAsc)),
          ['m0', 'm1', 'm2', 'm3', 'm4']);
    });

    test('paging covers every row exactly once; count matches', () {
      final all = [
        ...repo.list(limit: 2),
        ...repo.list(limit: 2, offset: 2),
        ...repo.list(limit: 2, offset: 4),
      ];
      expect(ids(all), ['m4', 'm3', 'm2', 'm1', 'm0']);
      expect(repo.count(), 5);
    });

    test('identical timestamps are ordered deterministically by id', () {
      final b2 = BrainDatabase.openInMemory();
      final r2 = MemoryRepository(b2, clock: FakeClock().call);
      for (final i in ['c', 'a', 'b']) {
        r2.create(content: 'same-time $i', id: i);
      }
      expect(ids(r2.list()), ['a', 'b', 'c']);
      b2.close();
    });

    test('limit and offset bounds are enforced', () {
      expect(() => repo.list(limit: 0),
          throwsA(isA<MemoryValidationException>()));
      expect(() => repo.list(limit: 501),
          throwsA(isA<MemoryValidationException>()));
      expect(() => repo.list(offset: -1),
          throwsA(isA<MemoryValidationException>()));
    });
  });

  group('filter', () {
    setUp(() {
      addProject('p1');
      repo.create(content: 'fact one', id: 'f1', type: 'fact');
      repo.create(
          content: 'fact two',
          id: 'f2',
          type: 'fact',
          status: MemoryStatus.archived);
      repo.create(
          content: 'pref one', id: 'pm', type: 'preference', projectId: 'p1');
    });

    Set<String> ids(List<BrainMemory> l) => l.map((m) => m.id).toSet();

    test('by type (normalised like create)', () {
      expect(ids(repo.list(type: 'fact')), {'f1', 'f2'});
      expect(ids(repo.list(type: ' FACT ')), {'f1', 'f2'});
    });
    test('by status', () {
      expect(ids(repo.list(status: MemoryStatus.archived)), {'f2'});
    });
    test('by project', () {
      expect(ids(repo.list(projectId: 'p1')), {'pm'});
    });
    test('combined filters and count', () {
      expect(ids(repo.list(type: 'fact', status: MemoryStatus.active)), {'f1'});
      expect(repo.count(type: 'fact'), 2);
      expect(repo.count(status: MemoryStatus.active), 2);
    });
    test('no match is an empty list; invalid type is rejected', () {
      expect(repo.list(type: 'nothing'), isEmpty);
      expect(() => repo.list(type: 'bad type!'),
          throwsA(isA<MemoryValidationException>()));
    });
  });

  group('search', () {
    setUp(() {
      for (final e in {
        's1': 'The user lives in Algiers',
        's2': 'Prefers dark mode and Arabic',
        's3': '100% battery goal',
        's4': 'snake_case naming',
        's5': 'snakeXcase different',
        's6': r'path C:\temp',
        's7': 'يفضل اللغة العربية',
      }.entries) {
        repo.create(content: e.value, id: e.key);
      }
    });

    Set<String> ids(List<BrainMemory> l) => l.map((m) => m.id).toSet();

    test('case-insensitive, multi-term AND', () {
      expect(ids(repo.search('algiers')), {'s1'});
      expect(ids(repo.search('dark arabic')), {'s2'});
      expect(ids(repo.search('dark zzz')), isEmpty);
    });
    test('% _ and backslash are literal', () {
      expect(ids(repo.search('100%')), {'s3'});
      expect(ids(repo.search('%')), {'s3'});
      expect(ids(repo.search('snake_case')), {'s4'});
      expect(ids(repo.search(r'\temp')), {'s6'});
    });
    test('Arabic', () {
      expect(ids(repo.search('العربية')), {'s7'});
    });
    test('SQL-looking input is plain text', () {
      expect(ids(repo.search("'; DROP TABLE memories;--")), isEmpty);
      expect(repo.count(), 7);
    });
    test('empty query rejected; blank search in list means no filter', () {
      expect(() => repo.search('   '),
          throwsA(isA<MemoryValidationException>()));
      expect(repo.list(search: '   ').length, 7);
    });
    test('too many terms rejected; combines with filters', () {
      expect(() => repo.search('a b c d e f g h i'),
          throwsA(isA<MemoryValidationException>()));
      expect(ids(repo.search('dark', status: MemoryStatus.archived)), isEmpty);
    });
    test('escapeLike', () {
      expect(MemoryRepository.escapeLike(r'a%b_c\d'), r'a\%b\_c\\d');
    });
  });

  group('update', () {
    test('changes content, bumps updated_at, keeps created_at and source', () {
      final a = repo.create(content: 'original', id: 'u1');
      clock.tick();
      final b = repo.update('u1', content: 'changed');
      expect(b.content, 'changed');
      expect(b.updatedAt.isAfter(a.updatedAt), isTrue);
      expect(b.createdAt, a.createdAt);
      expect(b.source, MemorySource.user);
    });

    test('a no-op update does not touch updated_at', () {
      repo.create(content: 'same', id: 'u1');
      clock.tick();
      final b = repo.update('u1', content: 'same');
      expect(b.updatedAt, b.createdAt);
    });

    test('type and metadata', () {
      repo.create(content: 'x', id: 'u1');
      final d = repo.update('u1', type: 'Fact', metadata: {'a': 1});
      expect(d.type, 'fact');
      expect(d.metadata, {'a': 1});
    });

    test('rejects empty update, unknown id, blank content', () {
      repo.create(content: 'x', id: 'u1');
      expect(() => repo.update('u1'),
          throwsA(isA<MemoryValidationException>()));
      expect(() => repo.update('nope', content: 'x'),
          throwsA(isA<MemoryNotFoundException>()));
      expect(() => repo.update('u1', content: '   '),
          throwsA(isA<MemoryValidationException>()));
    });

    test('updated_at never moves backwards when the clock does', () {
      final a = repo.create(content: 'x', id: 'u1');
      clock.now = clock.now.subtract(const Duration(hours: 1));
      final b = repo.update('u1', content: 'after clock jump');
      expect(b.updatedAt.isAfter(a.updatedAt), isTrue);
    });

    test('expectedUpdatedAt: match succeeds, stale conflicts and writes nothing',
        () {
      final a = repo.create(content: 'x', id: 'u1');
      clock.tick();
      final b = repo.update('u1',
          content: 'optimistic', expectedUpdatedAt: a.updatedAt);
      expect(b.content, 'optimistic');
      expect(
        () => repo.update('u1',
            content: 'stale', expectedUpdatedAt: a.updatedAt),
        throwsA(isA<MemoryConflictException>()),
      );
      expect(repo.getById('u1')!.content, 'optimistic');
    });

    test('project: attach, unknown rejected, clear, set+clear rejected', () {
      addProject('p9');
      repo.create(content: 'x', id: 'u1');
      expect(repo.update('u1', projectId: 'p9').projectId, 'p9');
      expect(() => repo.update('u1', projectId: 'ghost'),
          throwsA(isA<MemoryValidationException>()));
      expect(repo.update('u1', clearProject: true).projectId, isNull);
      expect(() => repo.update('u1', projectId: 'p9', clearProject: true),
          throwsA(isA<MemoryValidationException>()));
    });
  });

  group('archive, restore and controlled deletion', () {
    test('delete needs confirm and an archived memory', () {
      repo.create(content: 'keep me', id: 'd1');
      expect(() => repo.delete('d1', confirm: false),
          throwsA(isA<MemoryDeletionRefusedException>()));
      expect(() => repo.delete('d1', confirm: true),
          throwsA(isA<MemoryDeletionRefusedException>()));
      expect(repo.getById('d1'), isNotNull);
    });

    test('archive and restore are reversible', () {
      repo.create(content: 'x', id: 'd1');
      clock.tick();
      expect(repo.archive('d1').status, MemoryStatus.archived);
      expect(repo.list(status: MemoryStatus.active), isEmpty);
      expect(repo.getById('d1'), isNotNull);
      clock.tick();
      expect(repo.restore('d1').status, MemoryStatus.active);
    });

    test('linked memory is protected; detachLinks removes only the links', () {
      repo.create(content: 'x', id: 'd1');
      repo.archive('d1');
      brain.raw.execute(
          "INSERT INTO knowledge (id, title, content) VALUES ('k1','K','kc')");
      brain.raw.execute(
          "INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES ('k1','d1')");
      expect(() => repo.delete('d1', confirm: true),
          throwsA(isA<MemoryDeletionRefusedException>()));
      expect(repo.getById('d1'), isNotNull);
      expect(repo.delete('d1', confirm: true, detachLinks: true), 1);
      expect(repo.getById('d1'), isNull);
      expect(
          brain.raw
              .select('SELECT COUNT(*) AS c FROM knowledge_memories')
              .first['c'],
          0);
      expect(brain.raw.select('SELECT COUNT(*) AS c FROM knowledge').first['c'],
          1);
    });

    test('archived + confirmed delete succeeds; twice -> not found', () {
      repo.create(content: 'plain', id: 'd2');
      repo.archive('d2');
      expect(repo.delete('d2', confirm: true), 0);
      expect(repo.getById('d2'), isNull);
      expect(() => repo.delete('d2', confirm: true),
          throwsA(isA<MemoryNotFoundException>()));
    });

    test('deleting a memory leaves its project', () {
      addProject('pp');
      repo.create(content: 'in proj', id: 'd3', projectId: 'pp');
      repo.archive('d3');
      repo.delete('d3', confirm: true);
      expect(brain.raw.select('SELECT COUNT(*) AS c FROM projects').first['c'],
          1);
    });
  });

  group('duplicates', () {
    test('duplicate id is rejected and nothing is overwritten', () {
      repo.create(content: 'first', id: 'dup');
      expect(() => repo.create(content: 'different', id: 'dup'),
          throwsA(isA<MemoryDuplicateIdException>()));
      expect(repo.count(), 1);
      expect(repo.getById('dup')!.content, 'first');
    });

    test('duplicate content: reject (default) or return existing', () {
      repo.create(content: 'Same Content', id: 'c1');
      expect(() => repo.create(content: '  same content  ', id: 'c2'),
          throwsA(isA<MemoryDuplicateContentException>()));
      final existing = repo.create(
          content: ' same content ',
          id: 'c3',
          onDuplicate: DuplicatePolicy.returnExisting);
      expect(existing.id, 'c1');
      expect(repo.count(), 1);
    });

    test('same content is allowed in another project', () {
      addProject('pa');
      repo.create(content: 'Same Content', id: 'c1');
      expect(repo.create(content: 'Same Content', id: 'c4', projectId: 'pa').id,
          'c4');
    });

    test('update cannot create a duplicate; own content is not a duplicate',
        () {
      repo.create(content: 'Same Content', id: 'c1');
      repo.create(content: 'other', id: 'c5');
      expect(() => repo.update('c5', content: 'same content'),
          throwsA(isA<MemoryDuplicateContentException>()));
      expect(repo.getById('c5')!.content, 'other');
      expect(repo.update('c1', content: 'Same Content').id, 'c1');
    });
  });

  group('invalid input', () {
    final cases = <String, void Function(MemoryRepository)>{
      'empty content': (r) => r.create(content: ''),
      'whitespace content': (r) => r.create(content: '   \n\t '),
      'oversize content': (r) => r.create(content: 'x' * 2001),
      'NUL in content': (r) => r.create(content: 'a\u0000b'),
      'empty type': (r) => r.create(content: 'x', type: '  '),
      'type > 40': (r) => r.create(content: 'x', type: 't' * 41),
      'type with space': (r) => r.create(content: 'x', type: 'bad type'),
      'empty id': (r) => r.create(content: 'x', id: '  '),
      'id with space': (r) => r.create(content: 'x', id: 'a b'),
      'id > 64': (r) => r.create(content: 'x', id: 'i' * 65),
      'id with quote': (r) => r.create(content: 'x', id: "a'b"),
      'unknown project': (r) => r.create(content: 'x', projectId: 'ghost'),
      'metadata not encodable': (r) =>
          r.create(content: 'x', metadata: {'k': Object()}),
      'metadata too large': (r) =>
          r.create(content: 'x', metadata: {'k': 'y' * 20000}),
    };
    cases.forEach((name, call) {
      test('rejected: $name', () {
        expect(() => call(repo), throwsA(isA<MemoryValidationException>()));
        expect(repo.count(), 0);
      });
    });

    test('boundaries are accepted', () {
      expect(repo.create(content: 'x' * 2000).id, isNotEmpty);
      expect(repo.create(content: 'y', type: 't' * 40).id, isNotEmpty);
    });
  });

  group('error reporting', () {
    test('a closed database raises BrainClosedException', () {
      final b = BrainDatabase.openInMemory();
      final r = MemoryRepository(b);
      b.close();
      expect(() => r.list(), throwsA(isA<BrainClosedException>()));
      expect(() => r.create(content: 'x'),
          throwsA(isA<BrainClosedException>()));
    });

    test('unreadable stored data is reported, not hidden', () {
      repo.create(content: 'x', id: 't1');
      brain.raw.execute("UPDATE memories SET updated_at = 'yesterday'");
      expect(() => repo.getById('t1'), throwsA(isA<MemoryDataException>()));
      brain.raw.execute(
          "UPDATE memories SET updated_at = '2026-01-01T00:00:00Z', metadata = '[1]'");
      expect(() => repo.getById('t1'), throwsA(isA<MemoryDataException>()));
    });

    test('schema-default dates (no milliseconds) parse as UTC; offsets rejected',
        () {
      expect(parseBrainTimestamp('2026-01-01T00:00:00Z'),
          DateTime.utc(2026, 1, 1));
      expect(() => parseBrainTimestamp('2026-01-01T00:00:00'),
          throwsFormatException);
      expect(() => parseBrainTimestamp('2026-01-01T00:00:00+02:00'),
          throwsFormatException);
    });

    test('a failed write leaves the connection usable and the data intact', () {
      repo.create(content: 'seed', id: 't1');
      expect(() => repo.update('t1', content: 'x', projectId: 'ghost'),
          throwsA(isA<MemoryValidationException>()));
      expect(repo.getById('t1')!.content, 'seed');
      expect(repo.create(content: 'after', id: 't3').id, 't3');
    });
  });

  group('persistence after reopening the database file', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('idrici_mem_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('created, updated, archived and deleted memories survive reopen', () {
      final path = '${tmp.path}${Platform.pathSeparator}brain.db';
      var b = BrainDatabase.openFile(path);
      final c = FakeClock();
      var r = MemoryRepository(b, clock: c.call);
      b.raw.execute("INSERT INTO projects (id, name) VALUES ('fp','FP')");
      r.create(
          content: 'persist me',
          id: 'pm1',
          type: 'fact',
          metadata: {'n': 1},
          projectId: 'fp');
      c.tick();
      r.create(content: 'archive me', id: 'pm2');
      r.archive('pm2');
      r.create(content: 'delete me', id: 'pm3');
      r.archive('pm3');
      r.delete('pm3', confirm: true);
      r.update('pm1', content: 'persist me (edited)');
      b.close();

      b = BrainDatabase.openFile(path);
      r = MemoryRepository(b);
      final got = r.getById('pm1')!;
      expect(got.content, 'persist me (edited)');
      expect(got.type, 'fact');
      expect(got.metadata, {'n': 1});
      expect(got.projectId, 'fp');
      expect(got.updatedAt.isAfter(got.createdAt), isTrue);
      expect(r.getById('pm2')!.status, MemoryStatus.archived);
      expect(r.getById('pm3'), isNull);
      expect(r.count(), 2);
      r.create(content: 'added after reopen', id: 'pm4');
      b.close();

      b = BrainDatabase.openFile(path);
      expect(MemoryRepository(b).count(), 3);
      b.close();
    });
  });
}
