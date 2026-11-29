import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/nasiyah/nasiyah_capability_gap_detector.dart';
import 'package:idrici_ai/nasiyah/nasiyah_method_suggester.dart';

void main() {
  const detector = NasiyahCapabilityGapDetector();
  const suggester = NasiyahMethodSuggester();

  // القدرات الخمس التي اكتشفها C20 على جرد C9 المحفوظ (معرّفاتها الحقيقية).
  Map<String, Object?> gap(String id, String status) => {
        'id': id,
        'kind': 'capability',
        'title': 'title of $id',
        'status': status,
        'severity': 'high',
        'impact': 'impact of $id',
        'matched': <String>[],
        'unmatched': <String>['x'],
      };

  CapabilityGapReport c20Report([List<String>? only]) {
    final all = <String, String>{
      'update-action': 'placeholder',
      'zip-extract-deflate': 'missing',
      'installed-version': 'missing',
      'apply-update': 'partial',
      'release-publishing': 'missing',
    };
    return detector.detect(
      inventory: {
        'missing_or_incomplete': [
          for (final e in all.entries)
            if (only == null || only.contains(e.key)) gap(e.key, e.value),
        ],
      },
      plan: const {},
    );
  }

  MethodSuggestionReport suggest({
    CapabilityGapReport? report,
    List<String> library = const [],
    Map<String, List<MethodSuggestion>>? catalog,
  }) =>
      suggester.suggest(
        gapReport: report ?? c20Report(),
        libraryMethodNames: library,
        catalog: catalog ?? methodSuggestionCatalog,
      );

  test('every suggestion has the six required fields, a source and alternatives', () {
    final report = suggest();
    expect(report.suggestionCount, greaterThan(0));
    for (final item in report.items) {
      for (final s in item.suggestions) {
        expect(s.hasAllRequiredFields, isTrue, reason: s.id);
        expect(s.sources.first.url, startsWith('https://'));
      }
    }
  });

  test('covers the open C20 gaps and marks zip-extract-deflate as already covered', () {
    final report = suggest();
    GapSuggestions of(String id) => report.items.firstWhere((i) => i.gap.id == id);
    expect(of('zip-extract-deflate').status, GapSuggestionStatus.coveredByExisting);
    expect(of('zip-extract-deflate').suggestions, isEmpty);
    for (final id in ['release-publishing', 'installed-version', 'apply-update', 'update-action']) {
      expect(of(id).status, GapSuggestionStatus.suggested, reason: id);
    }
  });

  test('a method already in the method library is skipped with its reason', () {
    final report = suggest(library: ['  SEMVER   precedence ']);
    final installed = report.items.firstWhere((i) => i.gap.id == 'installed-version');
    expect(installed.suggestions.map((s) => s.id), isNot(contains('c21-semver-precedence')));
    expect(installed.skipped.single.reason, SuggestionSkipReason.libraryRegistered);
    expect(installed.skipped.single.matchedName, '  SEMVER   precedence ');
    expect(installed.suggestions.map((s) => s.id), contains('c21-build-time-version-define'));
  });

  test('registration matching is exact after normalization: similar wording is not a match', () {
    final report = suggest(library: ['semantic versions', 'release workflow', 'state machine']);
    expect(report.skippedCount, 0);
  });

  test('built-in registered methods are never proposed again', () {
    final builtInKeys = {for (final m in builtInRegisteredMethods) ...m.keys};
    for (final entries in methodSuggestionCatalog.values) {
      for (final s in entries) {
        expect(s.nameKeys.intersection(builtInKeys), isEmpty, reason: s.id);
      }
    }
    final custom = MethodSuggestion(
      id: 'dup',
      gapId: 'release-publishing',
      methodName: 'SHA256',
      algorithmName: 'x',
      problem: 'p',
      howItWorks: 'h',
      benefit: 'b',
      whyChosen: 'w',
      alternatives: const [MethodAlternative(name: 'a', whyNotChosen: 'n')],
      sources: const [
        MethodSource(
          title: 't',
          publisher: 'p',
          url: 'https://example.org',
          kind: MethodSourceKind.standard,
          supports: 's',
          checkedOn: '2026-11-24',
        ),
      ],
      howToVerify: 'v',
    );
    final report = suggest(
      report: c20Report(['release-publishing']),
      catalog: {'release-publishing': [custom]},
    );
    final item = report.items.single;
    expect(item.suggestions, isEmpty);
    expect(item.skipped.single.reason, SuggestionSkipReason.builtInRegistered);
    expect(item.status, GapSuggestionStatus.allAlreadyRegistered);
  });

  test('a gap without a catalog entry gets nothing invented', () {
    final report = suggest(
      report: c20Report(['release-publishing']),
      catalog: const {},
    );
    expect(report.items.single.status, GapSuggestionStatus.noCatalogEntry);
    expect(report.suggestionCount, 0);
  });

  test('the same method is not suggested twice in one report', () {
    final shared = methodSuggestionCatalog['installed-version']!.first;
    final report = suggest(
      report: c20Report(['installed-version', 'release-publishing']),
      catalog: {
        'installed-version': [shared],
        'release-publishing': [shared],
      },
    );
    final skipped = report.items.expand((i) => i.skipped).single;
    expect(skipped.reason, SuggestionSkipReason.alreadySuggestedInReport);
  });

  test('catalog ids and method names are unique and every gap id is a real C20 id', () {
    final ids = <String>{};
    final keys = <String>{};
    const realGapIds = {
      'update-action',
      'zip-extract-deflate',
      'installed-version',
      'apply-update',
      'release-publishing',
    };
    for (final entry in methodSuggestionCatalog.entries) {
      expect(realGapIds, contains(entry.key));
      for (final s in entry.value) {
        expect(s.gapId, entry.key);
        expect(ids.add(s.id), isTrue, reason: 'duplicate id ${s.id}');
        for (final key in s.nameKeys) {
          expect(keys.add(key), isTrue, reason: 'duplicate name $key');
        }
      }
    }
  });

  test('the report is advisory only and follows the order of the C20 report', () {
    final gaps = c20Report();
    final report = suggest(report: gaps);
    expect(report.items.map((i) => i.gap.id), gaps.gaps.map((g) => g.id));
    expect(report.appliesChanges, isFalse);
    expect(report.installsAnything, isFalse);
    expect(report.fetchesExternalCode, isFalse);
    expect(report.toJson()['advisory_only'], isTrue);
  });

  test('an empty C20 report gives an empty suggestion report', () {
    final report = suggest(report: c20Report(const []));
    expect(report.items, isEmpty);
    expect(report.suggestionCount, 0);
  });

  test('json and Arabic summary expose the six fields and the source', () {
    final report = suggest();
    final json = report.toJson();
    final firstGap = (json['gaps'] as List).cast<Map<String, Object?>>().firstWhere(
          (g) => (g['suggestions'] as List).isNotEmpty,
        );
    final first = (firstGap['suggestions'] as List).first as Map<String, Object?>;
    for (final key in [
      'method_name',
      'algorithm_name',
      'problem',
      'how_it_works',
      'benefit_for_idrisi',
      'why_chosen',
      'alternatives',
      'sources',
    ]) {
      expect(first.containsKey(key), isTrue, reason: key);
    }
    expect(first['applied'], isFalse);
    final text = report.summaryAr();
    expect(text, contains('المصدر:'));
    expect(text, contains('https://'));
  });
}
