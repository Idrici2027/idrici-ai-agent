import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_knowledge.dart';
import 'package:idrici_ai/brain/brain_memory.dart';
import 'package:idrici_ai/brain/brain_migration.dart';
import 'package:idrici_ai/brain/knowledge_exceptions.dart';
import 'package:idrici_ai/brain/knowledge_repository.dart';
import 'package:idrici_ai/brain/memory_repository.dart';

// Part 2C1-B tests for KnowledgeRepository.
// STATUS: written but NOT executed in the authoring environment (no Dart or
// Flutter SDK, no network). The same scenarios WERE executed against real
// SQLite by tools/check_knowledge_repository.py (SQL level only).

class FakeClock {
  DateTime now = DateTime.utc(2026, 11, 19, 20, 0, 0);
  DateTime call() => now;
  void tick([int ms = 1000]) => now = now.add(Duration(milliseconds: ms));
}

void main() {
  late BrainDatabase brain;
  late FakeClock clock;
  late KnowledgeRepository repo;
  late MemoryRepository memories;

  List<String> ids(List<BrainKnowledge> l) => l.map((k) => k.id).toList();

  setUp(() {
    brain = BrainDatabase.openInMemory();
    clock = FakeClock();
    repo = KnowledgeRepository(brain, clock: clock.call);
    // SAME BrainDatabase instance for both repositories.
    memories = MemoryRepository(brain, clock: clock.call);
  });

  tearDown(() => brain.close());

  group('create', () {
    test('trims, normalises type, applies defaults', () {
      final k = repo.create(
        title: '  Arabic tips  ',
        content: '  Use RTL layouts  ',
        type: ' Guide ',
        metadata: {'k': [1, 2]},
      );
      expect(k.title, 'Arabic tips');
      expect(k.content, 'Use RTL layouts');
      expect(k.type, 'guide');
      expect(k.status, KnowledgeStatus.active);
      expect(k.source, KnowledgeSource.user);
      expect(k.metadata, {'k': [1, 2]});
      expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(k.id), isTrue);
      expect(k.createdAt, k.updatedAt);
      expect(k.createdAt.isUtc, isTrue);
    });

    test('stores UTC ISO-8601 timestamps with milliseconds', () {
      repo.create(title: 't', content: 'c', id: 'a1');
      final raw = brain.raw
          .select('SELECT created_at FROM knowledge WHERE id = ?', ['a1'])
          .first['created_at'];
      expect(raw, '2026-11-19T20:00:00.000Z');
    });

    test('Arabic text round-trips', () {
      final k = repo.create(title: 'عنوان', content: 'محتوى عربي');
      expect(repo.getById(k.id)!.title, 'عنوان');
    });

    test('links memories in the same transaction (trimmed, de-duplicated)', () {
      final m1 = memories.create(content: 'm one', id: 'm1');
      memories.create(content: 'm two', id: 'm2');
      final k = repo.create(
          title: 'K', content: 'kc', memoryIds: [m1.id, ' m2 ', 'm1']);
      expect(repo.linkedMemoryIds(k.id), ['m1', 'm2']);
    });

    test('a missing memory aborts the whole create', () {
      memories.create(content: 'm one', id: 'm1');
      expect(
          () => repo.create(
              title: 'K', content: 'kc', id: 'k1', memoryIds: ['m1', 'ghost']),
          throwsA(isA<KnowledgeLinkException>()));
      expect(repo.getById('k1'), isNull);
      expect(
          brain.raw
              .select('SELECT COUNT(*) AS c FROM knowledge_memories')
              .first['c'],
          0);
    });
  });

  group('read', () {
    test('by id, unknown id, blank id', () {
      repo.create(title: 'alpha', content: 'first', id: 'a1');
      expect(repo.getById('a1')!.title, 'alpha');
      expect(repo.getById('missing'), isNull);
      expect(() => repo.getRequired('missing'),
          throwsA(isA<KnowledgeNotFoundException>()));
      expect(() => repo.getById('  '),
          throwsA(isA<KnowledgeValidationException>()));
    });
  });

  group('list, sort and paging', () {
    setUp(() {
      for (final e in {
        'k0': 'delta',
        'k1': 'Alpha',
        'k2': 'charlie',
        'k3': 'bravo',
        'k4': 'echo'
      }.entries) {
        repo.create(title: e.value, content: 'body ${e.key}', id: e.key);
        clock.tick();
      }
    });

    test('sort orders', () {
      expect(ids(repo.list()), ['k4', 'k3', 'k2', 'k1', 'k0']);
      expect(ids(repo.list(sort: KnowledgeSort.updatedAsc)),
          ['k0', 'k1', 'k2', 'k3', 'k4']);
      expect(ids(repo.list(sort: KnowledgeSort.createdDesc)),
          ['k4', 'k3', 'k2', 'k1', 'k0']);
      expect(ids(repo.list(sort: KnowledgeSort.createdAsc)),
          ['k0', 'k1', 'k2', 'k3', 'k4']);
      expect(repo.list(sort: KnowledgeSort.titleAsc).map((k) => k.title),
          ['Alpha', 'bravo', 'charlie', 'delta', 'echo']);
    });

    test('paging covers every row once; count matches', () {
      final all = [
        ...repo.list(limit: 2),
        ...repo.list(limit: 2, offset: 2),
        ...repo.list(limit: 2, offset: 4),
      ];
      expect(ids(all), ['k4', 'k3', 'k2', 'k1', 'k0']);
      expect(repo.count(), 5);
      expect(repo.list(limit: 2, offset: 10), isEmpty);
    });

    test('bounds are enforced', () {
      expect(() => repo.list(limit: 0),
          throwsA(isA<KnowledgeValidationException>()));
      expect(() => repo.list(limit: 501),
          throwsA(isA<KnowledgeValidationException>()));
      expect(() => repo.list(offset: -1),
          throwsA(isA<KnowledgeValidationException>()));
    });
  });

  group('filters', () {
    setUp(() {
      memories.create(content: 'm one', id: 'm1');
      memories.create(content: 'm two', id: 'm2');
      repo.create(title: 'g1', content: 'guide one', id: 'g1', type: 'guide');
      repo.create(
          title: 'g2',
          content: 'guide two',
          id: 'g2',
          type: 'guide',
          status: KnowledgeStatus.archived);
      repo.create(
          title: 'f1',
          content: 'fact one',
          id: 'f1',
          type: 'fact',
          memoryIds: ['m1']);
      repo.create(
          title: 'f2',
          content: 'fact two',
          id: 'f2',
          type: 'fact',
          status: KnowledgeStatus.archived,
          memoryIds: ['m1', 'm2']);
    });

    test('by type, status, both, and linked memory', () {
      expect(ids(repo.list(type: ' GUIDE ')).toSet(), {'g1', 'g2'});
      expect(ids(repo.list(status: KnowledgeStatus.archived)).toSet(),
          {'g2', 'f2'});
      expect(ids(repo.list(type: 'fact', status: KnowledgeStatus.active)),
          ['f1']);
      expect(ids(repo.list(memoryId: 'm1')).toSet(), {'f1', 'f2'});
      expect(ids(repo.list(memoryId: 'm2')), ['f2']);
      expect(repo.list(type: 'nothing'), isEmpty);
      expect(repo.count(type: 'guide'), 2);
    });

    test('invalid type filter is rejected', () {
      expect(() => repo.list(type: 'bad type'),
          throwsA(isA<KnowledgeValidationException>()));
    });
  });

  group('search', () {
    setUp(() {
      repo.create(title: 'Flutter basics', content: 'Widgets are immutable', id: 's1');
      clock.tick();
      repo.create(
          title: 'SQLite tips',
          content: 'Use WAL for concurrency; 100% safe_ish',
          id: 's2');
      clock.tick();
      repo.create(title: 'Misc', content: 'Flutter and SQLite together', id: 's3');
      clock.tick();
      repo.create(title: 'دليل', content: 'كيفية استخدام الذاكرة', id: 's4');
      clock.tick();
      repo.create(title: 'Path', content: r'C:\temp\file', id: 's5');
    });

    test('matches title OR content, terms are ANDed', () {
      expect(ids(repo.search('flutter')).toSet(), {'s1', 's3'});
      expect(ids(repo.search('flutter sqlite')), ['s3']);
      expect(ids(repo.search('sqlite concurrency')), ['s2']);
      expect(ids(repo.search('الذاكرة')), ['s4']);
    });

    test('%, _ and backslash are literal', () {
      expect(ids(repo.search('100%')), ['s2']);
      expect(ids(repo.search('%')), ['s2']);
      expect(ids(repo.search('safe_ish')), ['s2']);
      expect(repo.search('safe_i_h'), isEmpty);
      expect(ids(repo.search(r'\temp')), ['s5']);
    });

    test('injection text is only text', () {
      expect(repo.search("x' OR '1'='1"), isEmpty);
      expect(repo.count(), 5);
    });

    test('invalid queries are rejected', () {
      expect(() => repo.search('   '),
          throwsA(isA<KnowledgeValidationException>()));
      expect(() => repo.search('a b c d e f g h i'),
          throwsA(isA<KnowledgeValidationException>()));
      expect(() => repo.search('x' * 201),
          throwsA(isA<KnowledgeValidationException>()));
    });

    test('supports limit and count', () {
      expect(repo.search('flutter', limit: 1), hasLength(1));
      expect(repo.count(search: 'flutter'), 2);
    });
  });

  group('update', () {
    test('partial update moves updated_at only', () {
      final k = repo.create(title: 'Title', content: 'Body', id: 'u1');
      clock.tick();
      final u = repo.update('u1', title: ' New title ');
      expect(u.title, 'New title');
      expect(u.content, 'Body');
      expect(u.updatedAt.isAfter(k.updatedAt), isTrue);
      expect(u.createdAt, k.createdAt);
      expect(u.source, KnowledgeSource.user);
    });

    test('no real change writes nothing', () {
      repo.create(title: 'Title', content: 'Body', id: 'u1');
      final before = repo.getById('u1')!;
      clock.tick();
      final same = repo.update('u1', title: 'Title', status: KnowledgeStatus.active);
      expect(same.updatedAt, before.updatedAt);
    });

    test('metadata replaces; type changes', () {
      repo.create(title: 'T', content: 'C', id: 'u1', metadata: {'a': 1});
      repo.update('u1', type: 'fact', metadata: {'b': 2});
      final g = repo.getById('u1')!;
      expect(g.type, 'fact');
      expect(g.metadata, {'b': 2});
    });

    test('rejections', () {
      repo.create(title: 'T', content: 'C', id: 'u1');
      expect(() => repo.update('u1'),
          throwsA(isA<KnowledgeValidationException>()));
      expect(() => repo.update('u1', title: '  '),
          throwsA(isA<KnowledgeValidationException>()));
      expect(() => repo.update('ghost', title: 'x'),
          throwsA(isA<KnowledgeNotFoundException>()));
    });

    test('updated_at never moves backwards', () {
      repo.create(title: 'T', content: 'C', id: 'u1');
      final before = repo.getById('u1')!;
      clock.now = clock.now.subtract(const Duration(hours: 1));
      repo.update('u1', title: 'clock back');
      expect(repo.getById('u1')!.updatedAt.isAfter(before.updatedAt), isTrue);
    });

    test('optimistic concurrency', () {
      repo.create(title: 'T', content: 'C', id: 'u1');
      final cur = repo.getById('u1')!;
      clock.tick();
      repo.update('u1', title: 'first');
      expect(
          () => repo.update('u1',
              title: 'second', expectedUpdatedAt: cur.updatedAt),
          throwsA(isA<KnowledgeConflictException>()));
      expect(repo.getById('u1')!.title, 'first');
    });

    test('update cannot create a duplicate title+content', () {
      repo.create(title: 'Same', content: 'Body', id: 'u1');
      repo.create(title: 'Other', content: 'Body', id: 'u2');
      expect(() => repo.update('u2', title: 'Same'),
          throwsA(isA<KnowledgeDuplicateContentException>()));
      expect(repo.getById('u2')!.title, 'Other');
    });

    test('archive and restore', () {
      repo.create(title: 'T', content: 'C', id: 'u1');
      expect(repo.archive('u1').status, KnowledgeStatus.archived);
      expect(repo.restore('u1').status, KnowledgeStatus.active);
    });
  });

  group('duplicates', () {
    test('duplicate id is refused and nothing is overwritten', () {
      repo.create(title: 'T', content: 'C', id: 'd1');
      expect(() => repo.create(title: 'T2', content: 'C2', id: 'd1'),
          throwsA(isA<KnowledgeDuplicateIdException>()));
      expect(repo.getById('d1')!.title, 'T');
      expect(repo.count(), 1);
    });

    test('same title+content: reject, or return the existing one', () {
      repo.create(title: 'T', content: 'C', id: 'd1');
      expect(
          () => repo.create(title: '  t ', content: '  c  '),
          throwsA(isA<KnowledgeDuplicateContentException>()
              .having((e) => e.existingId, 'existingId', 'd1')));
      final again = repo.create(
          title: 'T',
          content: 'C',
          onDuplicate: DuplicatePolicy.returnExisting);
      expect(again.id, 'd1');
      expect(repo.count(), 1);
    });

    test('same title with other content is allowed; archived items count', () {
      repo.create(title: 'T', content: 'C', id: 'd1');
      expect(repo.create(title: 'T', content: 'other').id, isNot('d1'));
      repo.archive('d1');
      expect(() => repo.create(title: 'T', content: 'C'),
          throwsA(isA<KnowledgeDuplicateContentException>()));
    });
  });

  group('invalid input', () {
    final cases = <String, void Function(KnowledgeRepository)>{
      'blank title': (r) => r.create(title: '  ', content: 'c'),
      'title > 120': (r) => r.create(title: 'x' * 121, content: 'c'),
      'title with newline': (r) => r.create(title: 'a\nb', content: 'c'),
      'title with NUL': (r) => r.create(title: 'a\u0000b', content: 'c'),
      'blank content': (r) => r.create(title: 't', content: '   '),
      'content > 4000': (r) => r.create(title: 't', content: 'x' * 4001),
      'content with NUL': (r) => r.create(title: 't', content: 'a\u0000b'),
      'blank type': (r) => r.create(title: 't', content: 'c', type: ' '),
      'type with space': (r) => r.create(title: 't', content: 'c', type: 'two words'),
      'type > 40': (r) => r.create(title: 't', content: 'c', type: 'a' * 41),
      'id with space': (r) => r.create(title: 't', content: 'c', id: 'a b'),
      'id > 64': (r) => r.create(title: 't', content: 'c', id: 'a' * 65),
      'metadata not encodable': (r) =>
          r.create(title: 't', content: 'c', metadata: {'x': Object()}),
      'metadata > 16KB': (r) =>
          r.create(title: 't', content: 'c', metadata: {'x': 'y' * 17000}),
      '101 links': (r) => r.create(
          title: 't', content: 'c', memoryIds: [for (var i = 0; i < 101; i++) 'm$i']),
    };
    cases.forEach((name, body) {
      test('rejects $name', () {
        expect(() => body(repo), throwsA(isA<KnowledgeValidationException>()));
        expect(repo.count(), 0);
      });
    });

    test('exact limits are accepted; tab/newline allowed in content', () {
      expect(repo.create(title: 't' * 120, content: 'c' * 4000).id, isNotEmpty);
      expect(repo.create(title: 'a b', content: 'l1\nl2\tx').content, 'l1\nl2\tx');
    });
  });

  group('relationships', () {
    setUp(() {
      memories.create(content: 'm one', id: 'm1');
      memories.create(content: 'm two', id: 'm2');
      repo.create(title: 'K', content: 'kc', id: 'k1');
    });

    test('link, re-link, unlink, reverse lookup', () {
      expect(repo.linkMemory('k1', 'm1'), isTrue);
      expect(repo.linkMemory('k1', 'm1'), isFalse);
      expect(repo.linkMemory('k1', 'm2'), isTrue);
      expect(repo.linkedMemoryIds('k1'), ['m1', 'm2']);
      expect(repo.knowledgeIdsForMemory('m1'), ['k1']);
      expect(repo.unlinkMemory('k1', 'm2'), isTrue);
      expect(repo.unlinkMemory('k1', 'm2'), isFalse);
      expect(repo.linkedMemoryIds('k1'), ['m1']);
      expect(memories.getById('m2'), isNotNull);
      expect(repo.getById('k1'), isNotNull);
    });

    test('unknown ends are refused', () {
      expect(() => repo.linkMemory('k1', 'ghost'),
          throwsA(isA<KnowledgeLinkException>()));
      expect(() => repo.linkMemory('ghost', 'm1'),
          throwsA(isA<KnowledgeNotFoundException>()));
      expect(() => repo.linkedMemoryIds('ghost'),
          throwsA(isA<KnowledgeNotFoundException>()));
    });

    test('deleting a memory (Memories repository) drops only the link', () {
      repo.linkMemory('k1', 'm1');
      memories.archive('m1');
      memories.delete('m1', confirm: true, detachLinks: true);
      expect(repo.getById('k1'), isNotNull);
      expect(repo.linkedMemoryIds('k1'), isEmpty);
    });
  });

  group('controlled deletion', () {
    test('needs confirm and archived state', () {
      repo.create(title: 'D', content: 'dc', id: 'x1');
      expect(() => repo.delete('x1', confirm: false),
          throwsA(isA<KnowledgeDeletionRefusedException>()));
      expect(() => repo.delete('x1', confirm: true),
          throwsA(isA<KnowledgeDeletionRefusedException>()));
      expect(repo.getById('x1'), isNotNull);
      repo.archive('x1');
      expect(repo.delete('x1', confirm: true), 0);
      expect(repo.getById('x1'), isNull);
      expect(() => repo.delete('x1', confirm: true),
          throwsA(isA<KnowledgeNotFoundException>()));
    });

    test('linked item is protected unless detachLinks; memory survives', () {
      memories.create(content: 'm one', id: 'm1');
      repo.create(title: 'L', content: 'lc', id: 'x2', memoryIds: ['m1']);
      repo.archive('x2');
      expect(() => repo.delete('x2', confirm: true),
          throwsA(isA<KnowledgeDeletionRefusedException>()));
      expect(repo.linkedMemoryIds('x2'), ['m1']);
      expect(repo.delete('x2', confirm: true, detachLinks: true), 1);
      expect(memories.getById('m1'), isNotNull);
    });

    test('item linked to a skill is protected', () {
      brain.raw.execute(
          "INSERT INTO skills (id, name, content) VALUES ('s1', 'Skill', 'c')");
      repo.create(title: 'S', content: 'sc', id: 'x3');
      repo.archive('x3');
      brain.raw.execute(
          "INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES ('s1', 'x3')");
      expect(() => repo.delete('x3', confirm: true),
          throwsA(isA<KnowledgeDeletionRefusedException>()));
      expect(repo.delete('x3', confirm: true, detachLinks: true), 1);
      expect(brain.raw.select('SELECT COUNT(*) AS c FROM skills').first['c'], 1);
    });
  });

  group('transactions and shared database', () {
    test('a failed create leaves no partial rows and the repo keeps working', () {
      memories.create(content: 'm one', id: 'm1');
      expect(
          () => repo.create(
              title: 'K', content: 'kc', id: 'k1', memoryIds: ['m1', 'ghost']),
          throwsA(isA<BrainStorageException>()));
      expect(repo.getById('k1'), isNull);
      expect(repo.create(title: 'ok', content: 'ok', id: 'k2').id, 'k2');
    });

    test('Memories and Knowledge use the same connection and file', () {
      expect(identical(brain.raw, brain.raw), isTrue);
      memories.create(content: 'shared', id: 'm1');
      repo.create(title: 'K', content: 'kc', id: 'k1', memoryIds: ['m1']);
      expect(brain.raw.select('PRAGMA database_list'), hasLength(1));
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
      brain.raw.execute("UPDATE knowledge SET updated_at = 'yesterday' WHERE id = 't1'");
      expect(() => repo.getById('t1'), throwsA(isA<KnowledgeDataException>()));
    });
  });

  group('persistence after reopening', () {
    test('items, links, archive state and deletions survive', () {
      final dir = Directory.systemTemp.createTempSync('idrici_kn_');
      final path = '${dir.path}${Platform.pathSeparator}idrici_brain.db';
      try {
        var b = BrainDatabase.openFile(path);
        var clk = FakeClock();
        var m = MemoryRepository(b, clock: clk.call);
        var r = KnowledgeRepository(b, clock: clk.call);
        m.create(content: 'fm1', id: 'fm1');
        r.create(
            title: 'persist me',
            content: 'persist body',
            id: 'pk1',
            type: 'guide',
            metadata: {'n': 1},
            memoryIds: ['fm1']);
        clk.tick();
        r.create(title: 'archive me', content: 'archive body', id: 'pk2');
        r.archive('pk2');
        r.create(title: 'delete me', content: 'delete body', id: 'pk3');
        r.archive('pk3');
        r.delete('pk3', confirm: true);
        r.update('pk1', content: 'persist body (edited)');
        b.close();

        b = BrainDatabase.openFile(path);
        clk = FakeClock();
        m = MemoryRepository(b, clock: clk.call);
        r = KnowledgeRepository(b, clock: clk.call);
        final got = r.getById('pk1')!;
        expect(got.content, 'persist body (edited)');
        expect(got.type, 'guide');
        expect(got.metadata, {'n': 1});
        expect(r.linkedMemoryIds('pk1'), ['fm1']);
        expect(m.getById('fm1'), isNotNull);
        expect(r.getById('pk2')!.status, KnowledgeStatus.archived);
        expect(r.getById('pk3'), isNull);
        expect(r.count(), 2);
        expect(got.updatedAt.isAfter(got.createdAt), isTrue);
        b.close();
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });
}
