import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/brain/brain_database.dart';
import 'package:idrici_ai/brain/brain_search.dart';

void main() {
  late BrainDatabase brain;
  late BrainSearchService search;

  setUp(() {
    brain = BrainDatabase.openInMemory();
    search = BrainSearchService(brain);
    final db = brain.raw;
    db.execute("INSERT INTO memories (content) VALUES ('I use docker daily')");
    db.execute("INSERT INTO knowledge (title, content) VALUES ('Docker basics', 'containers and images')");
    db.execute("INSERT INTO experiences (title, content) VALUES ('Build failed', 'docker build ran out of disk')");
    db.execute("INSERT INTO skills (name, description, content) VALUES ('Docker deploy', 'ship containers', 'steps')");
    db.execute("INSERT INTO memories (content, status) VALUES ('old docker note', 'archived')");
  });

  tearDown(() => brain.close());

  test('searches all four sources, ranked by score, archived excluded', () {
    final r = search.search('docker');
    expect(r.map((e) => e.kind).toSet(), BrainSearchKind.values.toSet());
    expect(r.length, 4);
    for (var i = 1; i < r.length; i++) {
      expect(r[i - 1].score >= r[i].score, isTrue);
    }
    // Title/name matches outrank content-only matches.
    expect(r.first.kind, isNot(BrainSearchKind.memory));
    expect(r.last.score, lessThan(r.first.score));
  });

  test('kinds filter, limit and validation', () {
    expect(search.search('docker', kinds: {BrainSearchKind.skill}).single.title, 'Docker deploy');
    expect(search.search('docker', limit: 2).length, 2);
    expect(search.search('docker', includeArchived: true).length, 5);
    expect(() => search.search('  '), throwsA(isA<BrainSearchValidationException>()));
  });

  test('all terms must match; LIKE wildcards are literal', () {
    expect(search.search('docker disk', requireAllTerms: true).single.kind,
        BrainSearchKind.experience);
    expect(search.search('100%'), isEmpty);
  });

  test('query normalisation: case, whitespace, punctuation, duplicates', () {
    expect(BrainSearchService.normalizeQueryTerms('  DOCKER \t\n Basics,  docker  '),
        ['docker', 'basics']);
    expect(BrainSearchService.normalizeQueryTerms('\u200B"(docker)"\u0000'), ['docker']);
    expect(BrainSearchService.normalizeQueryTerms(' ,; \u200B \u064B '), isEmpty);
    expect(search.search('  DOCKER   basics ').first.title, 'Docker basics');
    expect(search.search('docker, docker').length, 4);
  });

  test('noise-only or invalid input fails safely with a typed error', () {
    expect(() => search.search(',;: \u200B'), throwsA(isA<BrainSearchValidationException>()));
    expect(() => search.search('docker', limit: 0), throwsA(isA<BrainSearchValidationException>()));
    expect(() => search.search('a ' * 101), throwsA(isA<BrainSearchValidationException>()));
    expect(search.search('docker\u0000\uD800').length, 4);
  });

  test('Arabic folding and diacritics match on both sides', () {
    brain.raw.execute("INSERT INTO memories (content) VALUES ('أُحِبُّ القَهْوَة العربيّة')");
    expect(search.search('احب القهوه').single.kind, BrainSearchKind.memory);
    expect(search.search('القَهوة').length, 1);
  });

  test('whole-word match outranks substring match, order otherwise kept', () {
    brain.raw.execute("INSERT INTO memories (content) VALUES ('dockerized pipeline')");
    final r = search.search('docker', kinds: {BrainSearchKind.memory});
    expect(r.first.snippet, 'I use docker daily');
    expect(r.last.snippet, 'dockerized pipeline');
    expect(r.first.score, greaterThan(r.last.score));
  });

  test('multi-word: full matches first, partial matches allowed after', () {
    final r = search.search('docker disk');
    // Experience has both words; the other docker rows match partially.
    expect(r.first.kind, BrainSearchKind.experience);
    expect(r.first.isFullMatch, isTrue);
    expect(r.first.score, greaterThan(0.5));
    expect(r.length, 4);
    for (final p in r.skip(1)) {
      expect(p.isFullMatch, isFalse);
      expect(p.matchedTerms, 1);
      expect(p.totalTerms, 2);
      expect(p.score, lessThan(0.5));
    }
  });

  test('a full match in a weak field still beats a partial one in a strong field', () {
    final db = brain.raw;
    db.execute("INSERT INTO knowledge (title, content) VALUES ('Alpha notes', 'nothing')");
    db.execute("INSERT INTO knowledge (title, content) VALUES ('misc', 'alpha beta together')");
    final r = search.search('alpha beta', kinds: {BrainSearchKind.knowledge});
    expect(r.map((e) => e.title), ['misc', 'Alpha notes']);
    expect(r.first.score, greaterThan(r.last.score));
  });

  test('no partial results when nothing matches, and no duplicates', () {
    expect(search.search('zzzz qqqq'), isEmpty);
    // 'docker' hits title AND content of this row: still one result.
    brain.raw.execute("INSERT INTO knowledge (title, content) VALUES ('Docker again', 'docker docker')");
    final r = search.search('docker again');
    final keys = r.map((e) => '${e.kind.label}:${e.id}').toList();
    expect(keys.toSet().length, keys.length);
  });

  test('type filter: one, several, or none (null/empty = all)', () {
    expect(search.search('docker', kinds: {BrainSearchKind.memory}).single.kind,
        BrainSearchKind.memory);
    final two = search.search('docker',
        kinds: {BrainSearchKind.knowledge, BrainSearchKind.experience});
    expect(two.map((e) => e.kind).toSet(),
        {BrainSearchKind.knowledge, BrainSearchKind.experience});
    expect(search.search('docker', kinds: <BrainSearchKind>{}).length, 4);
    expect(search.search('docker').length, 4);
  });

  test('paging: offset pages follow the ranking, no overlap, no gaps', () {
    final all = search.search('docker').map((e) => e.id).toList();
    final p1 = search.search('docker', limit: 2).map((e) => e.id).toList();
    final p2 = search.search('docker', limit: 2, offset: 2).map((e) => e.id).toList();
    expect([...p1, ...p2], all);
    expect(search.search('docker', limit: 2, offset: 3).length, 1);
    expect(search.search('docker', offset: 4), isEmpty);
    expect(search.search('docker', offset: 1000), isEmpty);
  });

  test('invalid offset fails with a typed error', () {
    expect(() => search.search('docker', offset: -1),
        throwsA(isA<BrainSearchValidationException>()));
    expect(() => search.search('docker', offset: BrainSearchService.maxOffset + 1),
        throwsA(isA<BrainSearchValidationException>()));
  });

  group('relations', () {
    String idOf(String table, String col, String val) =>
        brain.raw.select('SELECT id FROM $table WHERE $col = ?', [val]).first['id'] as String;

    late String mem, know, skill;
    setUp(() {
      mem = idOf('memories', 'content', 'I use docker daily');
      know = idOf('knowledge', 'title', 'Docker basics');
      skill = idOf('skills', 'name', 'Docker deploy');
      brain.raw.execute('INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES (?, ?)', [know, mem]);
      brain.raw.execute('INSERT INTO skill_knowledge (skill_id, knowledge_id) VALUES (?, ?)', [skill, know]);
    });

    BrainSearchHit hit(BrainSearchResponse r, BrainSearchKind k) =>
        r.hits.firstWhere((h) => h.result.kind == k);

    test('direct links, deduplicated, with original references', () {
      final r = search.searchWithRelations('docker');
      expect(r.hits.length, 4);
      expect(hit(r, BrainSearchKind.memory).related.single.id, know);
      expect(hit(r, BrainSearchKind.knowledge).related.single.id, mem);
      expect(hit(r, BrainSearchKind.skill).related.single.id, know);
      expect(hit(r, BrainSearchKind.experience).related, isEmpty);
      // Page level: knowledge reached from memory AND skill, listed once.
      expect(r.related.length, 2);
      final k = r.related.firstWhere((e) => e.id == know);
      expect(k.references.map((e) => e.key).toSet(), {'memory:$mem', 'skill:$skill'});
      expect(r.related.firstWhere((e) => e.id == mem).references.single.key, 'knowledge:$know');
    });

    test('level none skips relations; ranking is unchanged', () {
      final plain = search.search('docker').map((e) => e.id).toList();
      final none = search.searchWithRelations('docker', relations: BrainRelationLevel.none);
      expect(none.hits.every((h) => h.related.isEmpty), isTrue);
      expect(none.related, isEmpty);
      expect(none.hits.map((h) => h.result.id).toList(), plain);
      expect(search.searchWithRelations('docker').hits.map((h) => h.result.id).toList(), plain);
    });

    test('archived related items follow includeArchived', () {
      brain.raw.execute("UPDATE knowledge SET status = 'archived' WHERE id = ?", [know]);
      final r = search.searchWithRelations('docker', kinds: {BrainSearchKind.memory});
      expect(r.hits.single.related, isEmpty);
      final all = search.searchWithRelations('docker',
          kinds: {BrainSearchKind.memory}, includeArchived: true);
      expect(all.hits.firstWhere((h) => h.result.id == mem).related.single.id, know);
    });
  });

  group('cache', () {
    late BrainSearchService cached;
    setUp(() => cached = BrainSearchService(brain, cacheEnabled: true));

    test('disabled by default: always queries SQLite', () {
      search.search('docker');
      search.search('docker');
      expect(search.cacheHits, 0);
      expect(search.cacheSize, 0);
    });

    test('repeated and equivalent queries are served from cache', () {
      final a = cached.search('docker');
      final b = cached.search('  DOCKER ');
      expect(cached.cacheHits, 1);
      expect(identical(a, b), isTrue);
      expect(b.map((e) => e.id), search.search('docker').map((e) => e.id));
      cached.search('docker', limit: 2); // different key
      expect(cached.cacheHits, 1);
      expect(cached.cacheSize, 2);
    });

    test('data changes invalidate: memories, knowledge, relations', () {
      expect(cached.search('docker').length, 4);
      brain.raw.execute("INSERT INTO memories (content) VALUES ('another docker memory')");
      expect(cached.search('docker').length, 5);
      brain.raw.execute("UPDATE knowledge SET title = 'Podman basics', content = 'x'");
      expect(cached.search('docker').length, 4);
      expect(cached.cacheHits, 0);

      String idOf(String t, String c, String v) =>
          brain.raw.select('SELECT id FROM $t WHERE $c = ?', [v]).first['id'] as String;
      final mem = idOf('memories', 'content', 'I use docker daily');
      final know = idOf('knowledge', 'title', 'Podman basics');
      final before = cached.searchWithRelations('docker', kinds: {BrainSearchKind.memory});
      expect(before.related, isEmpty);
      brain.raw.execute('INSERT INTO knowledge_memories (knowledge_id, memory_id) VALUES (?, ?)', [know, mem]);
      final after = cached.searchWithRelations('docker', kinds: {BrainSearchKind.memory});
      expect(after.related.single.id, know);
    });

    test('errors are not cached; disabling or clearing empties the cache', () {
      expect(() => cached.search(' ,; '), throwsA(isA<BrainSearchValidationException>()));
      expect(cached.cacheSize, 0);
      cached.search('docker');
      cached.clearCache();
      expect(cached.cacheSize, 0);
      cached.search('docker');
      cached.cacheEnabled = false;
      expect(cached.cacheSize, 0);
      brain.raw.execute("INSERT INTO memories (content) VALUES ('docker again')");
      expect(cached.search('docker').length, 5);
    });
  });

  group('importance ordering', () {
    const high = '{"extraction":{"importance":0.9,"confidence":0.9}}';
    const low = '{"extraction":{"importance":0.1,"confidence":0.2}}';

    test('importance and confidence order otherwise equal matches', () {
      final db = brain.raw;
      db.execute("INSERT INTO knowledge (title, content, metadata) VALUES ('Rank topic', 'same', ?)", [low]);
      db.execute("INSERT INTO knowledge (title, content, metadata) VALUES ('Rank topic', 'same', ?)", [high]);
      final r = search.search('rank topic', kinds: {BrainSearchKind.knowledge});
      expect(r.length, 2);
      expect(r.first.rank.importance, 0.9);
      expect(r.first.rank.confidence, 0.9);
      expect(r.first.score, greaterThan(r.last.score));
      expect(r.first.rank.relevance, r.last.rank.relevance);
    });

    test('verified experience outranks failed one with the same text', () {
      final db = brain.raw;
      db.execute("INSERT INTO experiences (title, content, status) VALUES ('Retry plan', 'same', 'failed')");
      db.execute("INSERT INTO experiences (title, content, status) VALUES ('Retry plan', 'same', 'verified')");
      final r = search.search('retry plan', kinds: {BrainSearchKind.experience});
      expect(r.first.status, 'verified');
      expect(r.first.rank.confidence, 1.0);
      expect(r.last.rank.confidence, 0.3);
    });

    test('recency refines the order but old items stay and keep their band', () {
      final db = brain.raw;
      db.execute("INSERT INTO knowledge (title, content, updated_at) VALUES ('Age topic', 'same', '2019-01-01T00:00:00Z')");
      db.execute("INSERT INTO knowledge (title, content) VALUES ('Age topic', 'same')");
      db.execute("INSERT INTO knowledge (title, content) VALUES ('Age only', 'x')");
      final r = search.search('age topic', kinds: {BrainSearchKind.knowledge});
      expect(r.length, 3);
      expect(r[0].rank.recency, greaterThan(r[1].rank.recency));
      expect(r[1].rank.recency, greaterThan(0));
      expect(r[0].isFullMatch && r[1].isFullMatch, isTrue);
      expect(r[2].isFullMatch, isFalse); // old full match still beats partial
    });

    test('each result explains its rank', () {
      final r = search.search('docker basics', kinds: {BrainSearchKind.knowledge}).first;
      expect(r.rank.relevance, inInclusiveRange(0.0, 1.0));
      expect(r.rank.reasons, contains('all terms matched'));
      expect(r.rank.reasons.any((e) => e.startsWith('importance 0.50')), isTrue);
      expect(r.rank.reasons.any((e) => e.startsWith('confidence 1.00')), isTrue);
      expect(r.rank.reasons.any((e) => e.startsWith('recency')), isTrue);
    });
  });
}
