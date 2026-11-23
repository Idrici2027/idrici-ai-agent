import 'dart:convert';
import 'dart:math' as math;

import 'package:sqlite3/sqlite3.dart';

import 'brain_database.dart';
import 'brain_disable.dart';
import 'brain_migration.dart';
/// تحويل الطابع الزمني المخزن في قاعدة البيانات إلى UTC.
DateTime parseBrainTimestamp(String value) {
  return DateTime.parse(value).toUtc();
}

/// Local text search over memories, knowledge, experiences and skills
/// (Part: search foundation).
///
/// Reuses the existing [BrainDatabase] connection and the v2 tables. No new
/// tables, no FTS index: candidates are selected with parameterised
/// `LIKE ... ESCAPE` (user input never becomes SQL text) and ranked in Dart.

/// Which Brain table a result comes from.
enum BrainSearchKind {
  memory('memory'),
  knowledge('knowledge'),
  experience('experience'),
  skill('skill');

  const BrainSearchKind(this.label);
  final String label;
}

/// Why a result ranks where it does. Every factor is in 0..1.
///
/// composite = 0.70 relevance + 0.12 importance + 0.10 confidence
///           + 0.08 recency
/// (see [BrainSearchService] for where each value comes from).
class BrainRankExplanation {
  const BrainRankExplanation({
    required this.relevance,
    required this.importance,
    required this.confidence,
    required this.recency,
    required this.reasons,
  });

  /// Text-match quality: matched terms, field weights, whole words, phrase.
  final double relevance;
  final double importance;
  final double confidence;
  final double recency;

  /// Short human-readable reasons, strongest first.
  final List<String> reasons;
}

/// One ranked hit. [score] is in (0, 1]. A result containing EVERY query
/// term scores in (0.5, 1]; a partial result (some terms missing) scores in
/// (0, 0.5), so full matches always rank above partial ones. Within a band
/// the order comes from [rank] (relevance, importance, confidence, recency).
class BrainSearchResult {
  const BrainSearchResult({
    required this.kind,
    required this.id,
    required this.title,
    required this.snippet,
    required this.score,
    required this.rank,
    required this.matchedTerms,
    required this.totalTerms,
    required this.status,
    required this.updatedAt,
  });

  final BrainSearchKind kind;
  final String id;

  /// Title / name; for memories (no title) the start of the content.
  final String title;

  /// Short excerpt of the content around the first match.
  final String snippet;
  final double score;

  /// Breakdown and reasons behind [score].
  final BrainRankExplanation rank;

  /// How many of the query's distinct terms were found, out of [totalTerms].
  final int matchedTerms;
  final int totalTerms;
  final String status;
  final DateTime updatedAt;

  /// True when every query term was found.
  bool get isFullMatch => matchedTerms == totalTerms;

  @override
  String toString() =>
      'BrainSearchResult(${kind.label}:$id, score: ${score.toStringAsFixed(3)}, '
      '$matchedTerms/$totalTerms, $title)';
}

/// Input rejected before touching the database.
class BrainSearchValidationException extends BrainStorageException {
  BrainSearchValidationException(this.field, String problem)
      : super('Invalid $field: $problem');
  final String field;
}

/// How far [BrainSearchService.searchWithRelations] follows link tables.
enum BrainRelationLevel {
  /// Plain search results, no relation lookup.
  none,

  /// Items linked DIRECTLY (one link-table row) to a result, limited to
  /// knowledge and memories:
  ///  * knowledge -> its memories      (`knowledge_memories`)
  ///  * memory    -> its knowledge     (`knowledge_memories`)
  ///  * skill     -> its knowledge     (`skill_knowledge`)
  /// Experiences link only to skills, so they have no direct knowledge or
  /// memory relations.
  direct,
}

/// Stable reference to one Brain row.
class BrainItemRef {
  const BrainItemRef(this.kind, this.id);
  final BrainSearchKind kind;
  final String id;

  String get key => '${kind.label}:$id';

  @override
  bool operator ==(Object other) =>
      other is BrainItemRef && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);

  @override
  String toString() => key;
}

/// A knowledge item or memory reached through a link table.
class BrainRelatedItem {
  const BrainRelatedItem({
    required this.kind,
    required this.id,
    required this.title,
    required this.snippet,
    required this.status,
    required this.updatedAt,
    required this.references,
  });

  final BrainSearchKind kind;
  final String id;
  final String title;
  final String snippet;
  final String status;
  final DateTime updatedAt;

  /// The original search results this item is linked from (no duplicates).
  final List<BrainItemRef> references;

  BrainItemRef get ref => BrainItemRef(kind, id);

  @override
  String toString() => 'BrainRelatedItem(${ref.key} <- $references)';
}

/// One search result with its direct relations (each related item once).
class BrainSearchHit {
  const BrainSearchHit({required this.result, required this.related});
  final BrainSearchResult result;
  final List<BrainRelatedItem> related;

  BrainItemRef get ref => BrainItemRef(result.kind, result.id);
}

/// Unified response of [BrainSearchService.searchWithRelations].
class BrainSearchResponse {
  const BrainSearchResponse({
    required this.hits,
    required this.related,
    required this.level,
    required this.offset,
    required this.limit,
  });

  /// The requested page, in relevance order.
  final List<BrainSearchHit> hits;

  /// Every related item of the page exactly once; [BrainRelatedItem.references]
  /// lists all hits it was reached from.
  final List<BrainRelatedItem> related;
  final BrainRelationLevel level;
  final int offset;
  final int limit;
}

/// Simple Dart entry point: `await`-free, returns ranked results.
class BrainSearchService {
  /// [cacheEnabled] turns the optional in-memory result cache on (default
  /// off: every call then queries SQLite as before). [maxCacheEntries] bounds
  /// it (least recently used entries are dropped first).
  BrainSearchService(
    this._brain, {
    bool cacheEnabled = false,
    int maxCacheEntries = 64,
    DateTime Function()? clock,
  })  : _clock = clock ?? DateTime.now,
        _cacheEnabled = cacheEnabled,
        _maxCacheEntries = maxCacheEntries < 1 ? 1 : maxCacheEntries;

  final BrainDatabase _brain;
  final DateTime Function() _clock;

  // ---- optional result cache ------------------------------------------
  //
  // Local, in memory, owned by this service (no extra database). Freshness
  // is tied to the data itself: every cache lookup compares a fingerprint of
  // the shared SQLite connection (`total_changes()` = rows written through
  // it by ANY repository, links included; `PRAGMA data_version` = commits by
  // other connections). When it differs the whole cache is dropped before
  // anything is served, so a stale result can never be returned. Writes to
  // unrelated tables also invalidate (cheap and always safe).
  bool _cacheEnabled;
  final int _maxCacheEntries;
  final Map<String, Object> _cache = <String, Object>{};
  String? _cacheFingerprint;
  int _cacheHits = 0;

  bool get cacheEnabled => _cacheEnabled;

  /// Turning the cache off also empties it.
  set cacheEnabled(bool value) {
    _cacheEnabled = value;
    if (!value) clearCache();
  }

  int get cacheSize => _cache.length;

  /// Number of calls answered from the cache since creation.
  int get cacheHits => _cacheHits;

  /// Explicit clear, for callers that want to force fresh results. Normally
  /// unnecessary: data changes invalidate the cache automatically.
  void clearCache() {
    _cache.clear();
    _cacheFingerprint = null;
  }

  String _fingerprint() {
    final db = _brain.raw;
    final changes = db.select('SELECT total_changes() AS c').first['c'];
    final version = db.select('PRAGMA data_version').first.columnAt(0);
    return '$changes:$version';
  }

  T _cached<T extends Object>(String key, T Function() compute) {
    final fp = _fingerprint();
    if (fp != _cacheFingerprint) {
      _cache.clear();
      _cacheFingerprint = fp;
    }
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit; // refresh LRU position
      _cacheHits++;
      return hit as T;
    }
    final value = compute(); // throws -> nothing is cached
    _cache[key] = value;
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    return value;
  }

  /// Cache key from the NORMALISED query, so "  Docker " and "docker" share
  /// an entry. Everything that affects the answer is part of the key.
  String _cacheKey(
    String tag,
    String query,
    Set<BrainSearchKind>? kinds,
    int limit,
    int offset,
    bool includeArchived,
    bool includeDisabled,
    bool requireAllTerms,
    BrainRelationLevel? relations,
  ) {
    final k = (kinds == null || kinds.isEmpty)
        ? 'all'
        : (kinds.map((e) => e.label).toList()..sort()).join(',');
    return [
      tag,
      normalizeQueryTerms(query).join('\u0001'),
      k,
      limit,
      offset,
      includeArchived,
      includeDisabled,
      requireAllTerms,
      relations?.name ?? '',
    ].join('|');
  }

  static const int maxQueryChars = 200;
  static const int maxTerms = 8;
  static const int defaultLimit = 20;
  static const int maxLimit = 200;
  static const int maxOffset = 1000;

  /// Per-source cap on rows pulled from SQLite before ranking.
  static const int _candidateCap = 500;

  /// Searches the selected [kinds] (null or empty = all four) and returns results
  /// sorted by descending score (ties: newest first, then id).
  ///
  /// The query is normalised first (case, extra whitespace, control and
  /// zero-width characters, edge punctuation, Arabic letter variants and
  /// diacritics, duplicate words); text is folded the same way on the SQL
  /// side, so both sides agree.
  ///
  /// Every term is matched independently: a row qualifies when ANY term
  /// appears in at least one of its searchable fields. Rows containing ALL
  /// terms rank first, partial matches follow (ordered by how much matched).
  /// Pass [requireAllTerms] to drop partial matches. Each (kind, id) appears
  /// at most once. Archived memories/knowledge/skills are excluded unless
  /// [includeArchived] is true. المعلومات المعطلة (B120) مستبعدة دائماً ما لم تكن
  /// [includeDisabled] true؛ فلا تدخل في الاسترجاع ولا سياق الوكيل.
  ///
  /// Throws [BrainSearchValidationException] for a query with no searchable
  /// word, one that is too long or has too many terms, or a bad [limit] or
  /// [offset].
  ///
  /// Paging: results are ranked across ALL selected kinds first, then the
  /// page `[offset, offset + limit)` of that ranking is returned, so pages
  /// never overlap or skip. At most [_candidateCap] rows per kind are ranked.
  ///
  /// With the cache enabled, repeated identical searches are answered from
  /// memory (as unmodifiable lists) until the data changes; errors are never
  /// cached. With it disabled this always queries SQLite.
  List<BrainSearchResult> search(
    String query, {
    Set<BrainSearchKind>? kinds,
    int limit = defaultLimit,
    int offset = 0,
    bool includeArchived = false,
    bool includeDisabled = false,
    bool requireAllTerms = false,
  }) {
    List<BrainSearchResult> run() => _search(query,
        kinds: kinds,
        limit: limit,
        offset: offset,
        includeArchived: includeArchived,
        includeDisabled: includeDisabled,
        requireAllTerms: requireAllTerms);
    if (!_cacheEnabled || query.runes.length > maxQueryChars) return run();
    final key = _cacheKey('s', query, kinds, limit, offset, includeArchived,
        includeDisabled, requireAllTerms, null);
    return _cached(key, () => List<BrainSearchResult>.unmodifiable(run()));
  }

  List<BrainSearchResult> _search(
    String query, {
    Set<BrainSearchKind>? kinds,
    int limit = defaultLimit,
    int offset = 0,
    bool includeArchived = false,
    bool includeDisabled = false,
    bool requireAllTerms = false,
  }) {
    if (query.runes.length > maxQueryChars) {
      throw BrainSearchValidationException(
          'query', 'maximum is $maxQueryChars characters');
    }
    final terms = normalizeQueryTerms(query);
    if (terms.isEmpty) {
      throw BrainSearchValidationException(
          'query', 'must contain at least one searchable word');
    }
    if (terms.length > maxTerms) {
      throw BrainSearchValidationException(
          'query', 'maximum is $maxTerms terms');
    }
    if (limit < 1 || limit > maxLimit) {
      throw BrainSearchValidationException(
          'limit', 'must be between 1 and $maxLimit');
    }

    if (offset < 0 || offset > maxOffset) {
      throw BrainSearchValidationException(
          'offset', 'must be between 0 and $maxOffset');
    }

    final wanted = (kinds == null || kinds.isEmpty)
        ? BrainSearchKind.values.toSet()
        : kinds;
    final db = _brain.raw;
    final phrase = terms.join(' ');
    final now = _clock().toUtc();
    // One entry per (kind, id): a row reachable through several terms or
    // fields is returned once, keeping its best score.
    final found = <String, BrainSearchResult>{};

    for (final spec in _specs) {
      if (!wanted.contains(spec.kind)) continue;
      final termConds = <String>[];
      final whereArgs = <Object?>[];
      for (final t in terms) {
        final pattern = '%${_escapeLike(t)}%';
        final likes = spec.fields
            .map((f) => "${_sqlFold(f.column)} LIKE ? ESCAPE '\\'")
            .join(' OR ');
        termConds.add('($likes)');
        whereArgs.addAll(List.filled(spec.fields.length, pattern));
      }
      // Any term qualifies (all terms with requireAllTerms).
      final joiner = requireAllTerms ? ' AND ' : ' OR ';
      final where = <String>['(${termConds.join(joiner)})'];
      final args = <Object?>[...whereArgs];
      if (!includeArchived && spec.archivedValue != null) {
        where.add('status <> ?');
        args.add(spec.archivedValue);
      }
      // B120: المعلومات المعطلة لا تظهر في نتائج البحث إلا بطلب صريح.
      if (!includeDisabled) {
        where.add(BrainDisableSql.whereEnabled);
      }
      // The candidate cap keeps the rows matching the MOST terms, so full
      // matches are never cut off by partial ones.
      final matchCount =
          termConds.map((c) => 'CASE WHEN $c THEN 1 ELSE 0 END').join(' + ');
      args.addAll(whereArgs);
      final sql = 'SELECT ${spec.select} FROM ${spec.table} '
          'WHERE ${where.join(' AND ')} '
          'ORDER BY ($matchCount) DESC, updated_at DESC, id ASC '
          'LIMIT $_candidateCap';
      final ResultSet rows = db.select(sql, args);
      for (final row in rows) {
        final scored = _score(spec, row, terms, phrase, now);
        if (scored.matched == 0) continue;
        if (requireAllTerms && scored.matched < terms.length) continue;
        final id = row['id'] as String;
        final result = BrainSearchResult(
          kind: spec.kind,
          id: id,
          title: _titleOf(spec, row),
          snippet: _snippet(row['content'] as String? ?? '', terms),
          score: scored.score,
          rank: scored.rank!,
          matchedTerms: scored.matched,
          totalTerms: terms.length,
          status: row['status'] as String,
          updatedAt: parseBrainTimestamp(row['updated_at'] as String),
        );
        final key = '${spec.kind.label}:$id';
        final existing = found[key];
        if (existing == null || result.score > existing.score) {
          found[key] = result;
        }
      }
    }

    final results = found.values.toList();
    results.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final byDate = b.updatedAt.compareTo(a.updatedAt);
      if (byDate != 0) return byDate;
      return a.id.compareTo(b.id);
    });
    if (offset >= results.length) return const <BrainSearchResult>[];
    final end = offset + limit;
    return results.sublist(offset, end > results.length ? results.length : end);
  }

  /// [search] plus the knowledge / memories linked to each result, in one
  /// response. Ranking, filtering and paging are exactly those of [search]
  /// (same parameters); [relations] chooses whether links are followed.
  ///
  /// Relations are read only from the existing link tables. Related items
  /// follow [includeArchived] like results do, are deduplicated per hit and
  /// across the page, and are capped at [maxRelatedPerHit] per hit.
  BrainSearchResponse searchWithRelations(
    String query, {
    Set<BrainSearchKind>? kinds,
    int limit = defaultLimit,
    int offset = 0,
    bool includeArchived = false,
    bool includeDisabled = false,
    bool requireAllTerms = false,
    BrainRelationLevel relations = BrainRelationLevel.direct,
  }) {
    BrainSearchResponse run() => _searchWithRelations(query,
        kinds: kinds,
        limit: limit,
        offset: offset,
        includeArchived: includeArchived,
        includeDisabled: includeDisabled,
        requireAllTerms: requireAllTerms,
        relations: relations);
    // Same cache and invalidation as [search]: links are rows too, so a
    // change to a relation table invalidates cached responses.
    if (!_cacheEnabled || query.runes.length > maxQueryChars) return run();
    final key = _cacheKey('r', query, kinds, limit, offset, includeArchived,
        includeDisabled, requireAllTerms, relations);
    return _cached(key, run);
  }

  BrainSearchResponse _searchWithRelations(
    String query, {
    Set<BrainSearchKind>? kinds,
    int limit = defaultLimit,
    int offset = 0,
    bool includeArchived = false,
    bool includeDisabled = false,
    bool requireAllTerms = false,
    BrainRelationLevel relations = BrainRelationLevel.direct,
  }) {
    final results = _search(
      query,
      kinds: kinds,
      limit: limit,
      offset: offset,
      includeArchived: includeArchived,
      includeDisabled: includeDisabled,
      requireAllTerms: requireAllTerms,
    );
    final byHit = relations == BrainRelationLevel.none
        ? const <String, List<BrainRelatedItem>>{}
        : _directRelations(results, includeArchived, includeDisabled);

    final hits = <BrainSearchHit>[
      for (final r in results)
        BrainSearchHit(
            result: r, related: byHit['${r.kind.label}:${r.id}'] ?? const []),
    ];

    // Page-level list: each related item once, with every originating hit.
    final merged = <String, BrainRelatedItem>{};
    for (final h in hits) {
      for (final item in h.related) {
        final existing = merged[item.ref.key];
        if (existing == null) {
          merged[item.ref.key] = _copyWithRefs(item, [h.ref]);
        } else if (!existing.references.contains(h.ref)) {
          merged[item.ref.key] =
              _copyWithRefs(existing, [...existing.references, h.ref]);
        }
      }
    }
    return BrainSearchResponse(
      hits: hits,
      related: merged.values.toList(),
      level: relations,
      offset: offset,
      limit: limit,
    );
  }

  static const int maxRelatedPerHit = 50;

  static BrainRelatedItem _copyWithRefs(
          BrainRelatedItem i, List<BrainItemRef> refs) =>
      BrainRelatedItem(
        kind: i.kind,
        id: i.id,
        title: i.title,
        snippet: i.snippet,
        status: i.status,
        updatedAt: i.updatedAt,
        references: List.unmodifiable(refs),
      );

  /// Direct links for [results], keyed by `kind:id` of the result.
  Map<String, List<BrainRelatedItem>> _directRelations(
    List<BrainSearchResult> results,
    bool includeArchived,
    bool includeDisabled,
  ) {
    final db = _brain.raw;
    final out = <String, Map<String, BrainRelatedItem>>{};
    for (final link in _links) {
      final ids = [
        for (final r in results)
          if (r.kind == link.sourceKind) r.id,
      ];
      if (ids.isEmpty) continue;
      final spec = _specs.firstWhere((s) => s.kind == link.targetKind);
      final sql = '${link.select} WHERE ${link.sourceColumn} IN '
          '(${List.filled(ids.length, '?').join(',')})'
          '${includeArchived ? '' : ' AND ${link.statusColumn} <> ?'}'
          '${includeDisabled ? '' : ' AND ${BrainDisableSql.enabledFor('t.metadata')}'} '
          'ORDER BY ${link.orderBy}';
      final args = <Object?>[...ids, if (!includeArchived) 'archived'];
      final ResultSet rows = db.select(sql, args);
      for (final row in rows) {
        final srcKey = '${link.sourceKind.label}:${row['src']}';
        final bucket = out.putIfAbsent(srcKey, () => <String, BrainRelatedItem>{});
        final id = row['id'] as String;
        final key = '${link.targetKind.label}:$id';
        if (bucket.containsKey(key) || bucket.length >= maxRelatedPerHit) {
          continue;
        }
        bucket[key] = BrainRelatedItem(
          kind: link.targetKind,
          id: id,
          title: _titleOf(spec, row),
          snippet: _snippet(row['content'] as String? ?? '', const []),
          status: row['status'] as String,
          updatedAt: parseBrainTimestamp(row['updated_at'] as String),
          references: List.unmodifiable([
            BrainItemRef(
                link.sourceKind, row['src'] as String),
          ]),
        );
      }
    }
    return {for (final e in out.entries) e.key: e.value.values.toList()};
  }

  static const List<_Link> _links = [
    _Link(
      sourceKind: BrainSearchKind.knowledge,
      targetKind: BrainSearchKind.memory,
      select: 'SELECT l.knowledge_id AS src, t.id AS id, t.content AS content, '
          't.status AS status, t.updated_at AS updated_at '
          'FROM knowledge_memories l JOIN memories t ON t.id = l.memory_id',
      sourceColumn: 'l.knowledge_id',
      statusColumn: 't.status',
      orderBy: 't.updated_at DESC, t.id ASC',
    ),
    _Link(
      sourceKind: BrainSearchKind.memory,
      targetKind: BrainSearchKind.knowledge,
      select: 'SELECT l.memory_id AS src, t.id AS id, t.title AS title, '
          't.content AS content, t.status AS status, t.updated_at AS updated_at '
          'FROM knowledge_memories l JOIN knowledge t ON t.id = l.knowledge_id',
      sourceColumn: 'l.memory_id',
      statusColumn: 't.status',
      orderBy: 't.updated_at DESC, t.id ASC',
    ),
    _Link(
      sourceKind: BrainSearchKind.skill,
      targetKind: BrainSearchKind.knowledge,
      select: 'SELECT l.skill_id AS src, t.id AS id, t.title AS title, '
          't.content AS content, t.status AS status, t.updated_at AS updated_at '
          'FROM skill_knowledge l JOIN knowledge t ON t.id = l.knowledge_id',
      sourceColumn: 'l.skill_id',
      statusColumn: 't.status',
      orderBy: 't.updated_at DESC, t.id ASC',
    ),
  ];

  // ---- query normalisation -------------------------------------------

  /// Turns raw user input into distinct, matchable terms (possibly empty).
  ///
  /// Lower-cases, folds Arabic variants, collapses every kind of whitespace,
  /// drops control / zero-width / lone-surrogate characters, trims edge
  /// punctuation from each word and removes duplicates (order kept).
  /// Never throws. Public so callers and tests can see exactly what is used.
  static List<String> normalizeQueryTerms(String query) {
    final text = _foldToString(_cleanRunes(query.toLowerCase()));
    final terms = <String>[];
    for (final word in text.split(' ')) {
      final t = _trimEdgePunctuation(word);
      if (t.isNotEmpty && !terms.contains(t)) terms.add(t);
    }
    return terms;
  }

  /// Same normalisation for stored text (no punctuation trimming).
  static String _normalizeText(String s) =>
      _foldToString(_cleanRunes(s.toLowerCase()));

  /// Whitespace -> single space (trimmed); control, zero-width and lone
  /// surrogate code points removed.
  static List<int> _cleanRunes(String s) {
    final out = <int>[];
    var pendingSpace = false;
    for (final r in s.runes) {
      if (_isSpace(r)) {
        pendingSpace = out.isNotEmpty;
        continue;
      }
      if (_isDropped(r)) continue;
      if (pendingSpace) {
        out.add(0x20);
        pendingSpace = false;
      }
      out.add(r);
    }
    return out;
  }

  static bool _isSpace(int r) =>
      r == 0x20 ||
      (r >= 0x09 && r <= 0x0D) ||
      r == 0xA0 ||
      r == 0x1680 ||
      (r >= 0x2000 && r <= 0x200A) ||
      r == 0x2028 ||
      r == 0x2029 ||
      r == 0x202F ||
      r == 0x205F ||
      r == 0x3000;

  static bool _isDropped(int r) =>
      r < 0x20 ||
      (r >= 0x7F && r <= 0x9F) ||
      (r >= 0x200B && r <= 0x200F) ||
      (r >= 0x202A && r <= 0x202E) ||
      r == 0x2060 ||
      r == 0xFEFF ||
      (r >= 0xD800 && r <= 0xDFFF) ||
      r == 0xFFFD;

  // Arabic folding: removed marks and mapped letters. ONE table feeds both
  // the Dart side and the SQL side so they can never disagree.
  static const List<int> _foldRemove = [
    0x0640, // tatweel
    0x064B, 0x064C, 0x064D, 0x064E, 0x064F, 0x0650, 0x0651, 0x0652,
    0x0670, // dagger alef
  ];
  static const Map<int, int> _foldMap = {
    0x0622: 0x0627, // آ -> ا
    0x0623: 0x0627, // أ -> ا
    0x0625: 0x0627, // إ -> ا
    0x0649: 0x064A, // ى -> ي
    0x0629: 0x0647, // ة -> ه
  };

  static String _foldToString(List<int> runes) {
    final out = <int>[];
    for (final r in runes) {
      if (_foldRemove.contains(r)) continue;
      out.add(_foldMap[r] ?? r);
    }
    return String.fromCharCodes(out);
  }

  /// SQL expression that applies the same folding to [column].
  static String _sqlFold(String column) {
    var e = column;
    for (final r in _foldRemove) {
      e = "replace($e, '${String.fromCharCode(r)}', '')";
    }
    _foldMap.forEach((from, to) {
      e = "replace($e, '${String.fromCharCode(from)}', '${String.fromCharCode(to)}')";
    });
    return e;
  }

  static const String _edgePunctuation = ',;:!?"\'()[]{}<>«»،؛؟…';

  static String _trimEdgePunctuation(String w) {
    final runes = w.runes.toList();
    var start = 0;
    var end = runes.length;
    while (start < end && _edgePunctuation.runes.contains(runes[start])) {
      start++;
    }
    while (end > start && _edgePunctuation.runes.contains(runes[end - 1])) {
      end--;
    }
    return String.fromCharCodes(runes.sublist(start, end));
  }

  // ---- ranking --------------------------------------------------------

  /// A whole-word hit counts fully, a mere substring hit this fraction.
  static const double _partialFactor = 0.75;
  static const double _phraseBonus = 0.5;
  static const double _exactBonus = 0.5;

  // Composite ranking weights (sum 1). Relevance dominates; importance,
  // confidence and recency refine the order inside a coverage band.
  static const double _wRelevance = 0.70;
  static const double _wImportance = 0.12;
  static const double _wConfidence = 0.10;
  static const double _wRecency = 0.08;

  /// Neutral importance when a row carries none.
  static const double _defaultImportance = 0.5;

  /// Recency halves every this many days but never reaches 0, and it only
  /// carries [_wRecency], so old information stays findable and can still
  /// outrank newer, weaker matches.
  static const double _recencyHalfLifeDays = 180;

  /// relevance = sum over matched terms of the best field weight, plus
  /// phrase bonuses, divided by the maximum attainable (0..1). The composite
  /// adds importance, confidence and recency (see [BrainRankExplanation]).
  /// The final score maps it by coverage: all terms found -> 0.5 + c/2
  /// (in (0.5, 1]); some missing -> c/2 * matched/total (never above 0.5), so
  /// full matches always win.
  _Scored _score(
    _Spec spec,
    Row row,
    List<String> terms,
    String phrase,
    DateTime now,
  ) {
    final values = <String>[
      for (final f in spec.fields) _normalizeText(row[f.alias] as String? ?? ''),
    ];
    final topWeight = spec.fields.first.weight;
    var earned = 0.0;
    var matched = 0;
    var whole = 0;
    final hitFields = <String>[];
    for (final t in terms) {
      var best = 0.0;
      var bestIdx = -1;
      var bestWhole = false;
      for (var i = 0; i < values.length; i++) {
        if (!values[i].contains(t)) continue;
        final isWhole = _containsWord(values[i], t);
        final w = spec.fields[i].weight * (isWhole ? 1.0 : _partialFactor);
        if (w > best) {
          best = w;
          bestIdx = i;
          bestWhole = isWhole;
        }
      }
      earned += best;
      if (best > 0) {
        matched++;
        if (bestWhole) whole++;
        final name = spec.fields[bestIdx].alias;
        if (!hitFields.contains(name)) hitFields.add(name);
      }
    }
    if (matched == 0) return const _Scored.none();
    var max = topWeight * terms.length;
    var phraseHit = false;
    for (var i = 0; i < values.length; i++) {
      if (values[i].contains(phrase)) {
        earned += spec.fields[i].weight * _phraseBonus;
        phraseHit = true;
        break;
      }
    }
    max += topWeight * _phraseBonus;
    final exact = values.first == phrase;
    if (exact) earned += topWeight * _exactBonus;
    max += topWeight * _exactBonus;
    var relevance = earned / max;
    if (relevance > 1) relevance = 1;

    // ---- importance / confidence / recency from EXISTING fields only ----
    final ext = _extraction(row);
    final metaImportance = _unit(ext?['importance']);
    final importance = metaImportance ?? _defaultImportance;

    double confidence;
    String confidenceNote;
    final status = row['status'] as String? ?? '';
    final source = row['source'] as String? ?? '';
    final metaConfidence = _unit(ext?['confidence']);
    if (spec.kind == BrainSearchKind.experience && status == 'verified') {
      confidence = 1.0;
      confidenceNote = 'status verified';
    } else if (spec.kind == BrainSearchKind.experience && status == 'useful') {
      confidence = 0.9;
      confidenceNote = 'status useful';
    } else if (spec.kind == BrainSearchKind.experience && status == 'failed') {
      confidence = 0.3;
      confidenceNote = 'status failed';
    } else if (metaConfidence != null) {
      confidence = metaConfidence;
      confidenceNote = 'extraction metadata';
    } else {
      confidence = switch (source) {
        'user' => 1.0,
        'system' => 0.8,
        'import' => 0.7,
        _ => 0.5,
      };
      confidenceNote = 'source $source';
    }

    final updated = parseBrainTimestamp(row['updated_at'] as String);
    final sourceDateRaw = ext?['sourceDate'];
    final sourceDate =
        sourceDateRaw is String ? DateTime.tryParse(sourceDateRaw) : null;
    final basis = (sourceDate ?? updated).toUtc();
    var ageDays = now.difference(basis).inSeconds / 86400.0;
    if (ageDays < 0) ageDays = 0;
    final recency = math.pow(0.5, ageDays / _recencyHalfLifeDays).toDouble();

    final composite = (_wRelevance * relevance +
            _wImportance * importance +
            _wConfidence * confidence +
            _wRecency * recency)
        .clamp(0.0, 1.0)
        .toDouble();
    final score = matched == terms.length
        ? 0.5 + composite / 2
        : composite * matched / terms.length / 2;

    String f2(double v) => v.toStringAsFixed(2);
    final reasons = <String>[
      matched == terms.length
          ? 'all terms matched'
          : '$matched of ${terms.length} terms matched',
      'found in: ${hitFields.join(', ')}',
      'whole-word matches: $whole of $matched',
      if (exact) 'exact match of the ${spec.fields.first.alias}',
      if (phraseHit && terms.length > 1) 'exact phrase present',
      'relevance ${f2(relevance)}',
      'importance ${f2(importance)}'
          '${metaImportance == null ? ' (default)' : ''}',
      'confidence ${f2(confidence)} ($confidenceNote)',
      'recency ${f2(recency)} (${ageDays.floor()} days old)',
    ];
    return _Scored(
      score,
      matched,
      BrainRankExplanation(
        relevance: relevance,
        importance: importance,
        confidence: confidence,
        recency: recency,
        reasons: List.unmodifiable(reasons),
      ),
    );
  }

  /// `metadata.extraction` written by the extraction persister, if any.
  static Map<String, dynamic>? _extraction(Row row) {
    final raw = row['metadata'];
    if (raw is! String) return null;
    try {
      final d = jsonDecode(raw);
      if (d is Map && d['extraction'] is Map) {
        return Map<String, dynamic>.from(d['extraction'] as Map);
      }
    } catch (_) {}
    return null;
  }

  /// A finite number clamped to 0..1, or null.
  static double? _unit(Object? v) =>
      v is num && v.isFinite ? v.toDouble().clamp(0.0, 1.0).toDouble() : null;

  /// True when [term] occurs in [text] bounded by non-word characters (or
  /// the ends). Plain indexOf scan, no regular expressions.
  static bool _containsWord(String text, String term) {
    var from = 0;
    while (true) {
      final i = text.indexOf(term, from);
      if (i < 0) return false;
      final before = i == 0 ? -1 : text.codeUnitAt(i - 1);
      final afterAt = i + term.length;
      final after = afterAt >= text.length ? -1 : text.codeUnitAt(afterAt);
      if (!_isWordUnit(before) && !_isWordUnit(after)) return true;
      from = i + 1;
    }
  }

  static bool _isWordUnit(int u) {
    if (u < 0) return false;
    if ((u >= 0x30 && u <= 0x39) ||
        (u >= 0x41 && u <= 0x5A) ||
        (u >= 0x61 && u <= 0x7A) ||
        u == 0x5F) {
      return true;
    }
    if (u < 0x80) return false;
    // Latin-1 / general / CJK punctuation and Arabic punctuation marks.
    if ((u >= 0x80 && u <= 0xBF && u != 0xAA && u != 0xB5 && u != 0xBA) ||
        u == 0xD7 ||
        u == 0xF7 ||
        (u >= 0x2010 && u <= 0x2027) ||
        (u >= 0x2030 && u <= 0x205E) ||
        (u >= 0x3000 && u <= 0x303F) ||
        u == 0x060C ||
        u == 0x061B ||
        u == 0x061F) {
      return false;
    }
    return true;
  }

  String _titleOf(_Spec spec, Row row) {
    final raw = String.fromCharCodes(
        _cleanRunes(row[spec.fields.first.alias] as String? ?? ''));
    return raw.length <= 80 ? raw : '${raw.substring(0, 80)}…';
  }

  /// ~140-char excerpt starting near the first matching term. Works on the
  /// original text (so the excerpt is shown as written) while matching on
  /// the folded form, keeping an index map between the two.
  String _snippet(String content, List<String> terms) {
    final orig = _cleanRunes(content);
    if (orig.length <= 140) return String.fromCharCodes(orig);

    final folded = StringBuffer();
    final unitToOrig = <int>[];
    for (var i = 0; i < orig.length; i++) {
      var r = orig[i];
      final lower = String.fromCharCode(r).toLowerCase().runes.toList();
      if (lower.length == 1) r = lower.first;
      if (_foldRemove.contains(r)) continue;
      r = _foldMap[r] ?? r;
      final piece = String.fromCharCode(r);
      folded.write(piece);
      for (var k = 0; k < piece.length; k++) {
        unitToOrig.add(i);
      }
    }
    final text = folded.toString();
    var at = -1;
    for (final t in terms) {
      final i = text.indexOf(t);
      if (i >= 0 && (at < 0 || i < at)) at = i;
    }
    var start = at < 0 ? 0 : unitToOrig[at] - 40;
    if (start < 0) start = 0;
    var end = start + 140;
    if (end > orig.length) {
      end = orig.length;
      start = end - 140 < 0 ? 0 : end - 140;
    }
    return '${start > 0 ? '…' : ''}'
        '${String.fromCharCodes(orig.sublist(start, end))}'
        '${end < orig.length ? '…' : ''}';
  }

  static String _escapeLike(String term) => term
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');

  // ---- per-table definitions -----------------------------------------

  static const List<_Spec> _specs = [
    _Spec(
      kind: BrainSearchKind.memory,
      table: 'memories',
      select: 'id, content, status, source, metadata, updated_at',
      archivedValue: 'archived',
      fields: [_Field('content', 'content', 1.0)],
    ),
    _Spec(
      kind: BrainSearchKind.knowledge,
      table: 'knowledge',
      select: 'id, title, content, status, source, metadata, updated_at',
      archivedValue: 'archived',
      fields: [
        _Field('title', 'title', 3.0),
        _Field('content', 'content', 1.0),
      ],
    ),
    _Spec(
      kind: BrainSearchKind.experience,
      table: 'experiences',
      select: 'id, title, content, outcome, status, source, metadata, updated_at',
      archivedValue: null,
      fields: [
        _Field('title', 'title', 3.0),
        _Field('content', 'content', 1.0),
        _Field('outcome', 'outcome', 1.0),
      ],
    ),
    _Spec(
      kind: BrainSearchKind.skill,
      table: 'skills',
      select: 'id, name, description, content, status, source, metadata, updated_at',
      archivedValue: 'archived',
      fields: [
        _Field('name', 'name', 3.0),
        _Field('description', 'description', 2.0),
        _Field('content', 'content', 1.0),
      ],
    ),
  ];
}

class _Link {
  const _Link({
    required this.sourceKind,
    required this.targetKind,
    required this.select,
    required this.sourceColumn,
    required this.statusColumn,
    required this.orderBy,
  });
  final BrainSearchKind sourceKind;
  final BrainSearchKind targetKind;
  final String select;
  final String sourceColumn;
  final String statusColumn;
  final String orderBy;
}

class _Scored {
  const _Scored(this.score, this.matched, this.rank);
  const _Scored.none()
      : score = 0,
        matched = 0,
        rank = null;
  final double score;
  final int matched;
  final BrainRankExplanation? rank;
}

class _Field {
  const _Field(this.column, this.alias, this.weight);
  final String column;
  final String alias;
  final double weight;
}

class _Spec {
  const _Spec({
    required this.kind,
    required this.table,
    required this.select,
    required this.fields,
    required this.archivedValue,
  });
  final BrainSearchKind kind;
  final String table;
  final String select;

  /// First field is the primary (title-like) field; it carries the title.
  final List<_Field> fields;
  final String? archivedValue;
}
