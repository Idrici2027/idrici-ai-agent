import '../training/model_evaluator.dart';
import 'nasiyah_capability_gap_detector.dart';
import 'nasiyah_method_suggester.dart';

/// C49: observation/proposal core for Idrici Self-Evolution.
/// It has no file, Git, network, or model-weight write capability.
///
/// C57 (gap -> evolution link): the capability gaps that C20 discovers (and the
/// C21 method suggestions attached to them) now enter this same queue through
/// [NasiyahSelfEvolutionCore.observeGapReport]. A gap stays open until a LATER
/// analysis no longer lists it (closure by evidence, never by assertion), and a
/// gap that a later, different analysis lists again is counted as recurring.
/// Nothing here edits code, weights or files; proposals are still advisory.
///
/// C58 (queue -> ONE justified development): [NasiyahSelfEvolutionCore.selectDevelopment]
/// reads the same ordered proposals and picks at most one development for which a
/// CREATE-ONLY recipe exists ([EvolutionDevelopmentRecipe]). It still performs no I/O:
/// the caller supplies a file reader, applies the recipe through the isolated
/// workspace, and closure still comes only from a later analysis (observeGapReport).
enum EvolutionSignalType { evaluation, taskFailure, latency, missingCapability, regression }

class EvolutionObservation {
  const EvolutionObservation({required this.id, required this.type,
    required this.summary, required this.evidenceRef, this.baseline, this.observed,
    this.gapId, this.priority = CapabilityGapPriority.unknown,
    this.occurrences = 1, this.moreEvidence = const [], this.methodRefs = const []});
  final String id;
  final EvolutionSignalType type;
  final String summary;
  final String evidenceRef;
  final double? baseline;
  final double? observed;

  /// C20 capability id when this observation came from a discovered gap.
  final String? gapId;
  final CapabilityGapPriority priority;

  /// How many distinct observations (calls) were folded into this entry.
  final int occurrences;

  /// Extra evidence references (for gaps: the C9/C10/C18/C19 evidence items).
  final List<String> moreEvidence;

  /// C21 references: `method:<suggestion id>` or `existing-method:<name>`.
  final List<String> methodRefs;

  EvolutionObservation withOccurrences(int count) => EvolutionObservation(
      id: id, type: type, summary: summary, evidenceRef: evidenceRef,
      baseline: baseline, observed: observed, gapId: gapId, priority: priority,
      occurrences: count, moreEvidence: moreEvidence, methodRefs: methodRefs);
}

class EvolutionProposal {
  const EvolutionProposal({required this.id, required this.title,
    required this.reason, required this.evidenceRefs, required this.expectedBenefit,
    this.requiresTraining = false, this.gapId,
    this.priority = CapabilityGapPriority.unknown, this.occurrences = 1,
    this.methodRefs = const []});
  final String id;
  final String title;
  final String reason;
  final List<String> evidenceRefs;
  final String expectedBenefit;
  final bool requiresTraining;
  final String? gapId;
  final CapabilityGapPriority priority;
  final int occurrences;
  final List<String> methodRefs;
}

/// A gap that a later analysis no longer lists: the closure evidence.
class EvolutionResolution {
  const EvolutionResolution({required this.gapId, required this.observationId,
    required this.summary, required this.closedByEvidenceRef,
    required this.occurrencesBeforeClosure});
  final String gapId;
  final String observationId;
  final String summary;
  final String closedByEvidenceRef;
  final int occurrencesBeforeClosure;
}

/// Outcome of folding one gap report into the queue.
class GapSyncResult {
  GapSyncResult({required Iterable<String> opened, required Iterable<String> recurring,
    required Iterable<String> unchanged, required Iterable<String> resolved})
      : opened = List.unmodifiable(opened),
        recurring = List.unmodifiable(recurring),
        unchanged = List.unmodifiable(unchanged),
        resolved = List.unmodifiable(resolved);

  /// Gap ids newly queued.
  final List<String> opened;

  /// Gap ids queued before and listed again by a different analysis.
  final List<String> recurring;

  /// Gap ids already recorded from this very analysis (idempotent re-sync).
  final List<String> unchanged;

  /// Gap ids that disappeared from this complete report (closed by evidence).
  final List<String> resolved;
}

/// C58: a development the queue can apply for one discovered gap. CREATE-ONLY by
/// design: it adds new files and never edits, replaces or deletes an existing one,
/// so no existing feature can be lost. Content is data written by hand in this file.
class EvolutionDevelopmentRecipe {
  const EvolutionDevelopmentRecipe({required this.gapId, required this.title,
    required this.rationale, required this.files, required this.requiredMarkers,
    required this.verification, this.prerequisites = const {}});

  /// C20 capability id this development closes.
  final String gapId;
  final String title;

  /// Why adding these files is the right development (Arabic, for the report).
  final String rationale;

  /// Repository-root-relative path -> full content. Every path must NOT exist yet.
  final Map<String, String> files;

  /// path -> strings the generated content must contain (content gate).
  final Map<String, List<String>> requiredMarkers;

  /// Existing file path -> text it must contain for the development to make sense.
  final Map<String, String> prerequisites;

  /// How closure is proven (Arabic): always a later analysis, never an assertion.
  final String verification;
}

/// Why a gap was not developed in this run.
class EvolutionDevelopmentSkip {
  const EvolutionDevelopmentSkip(this.gapId, this.reason);
  final String gapId;
  final String reason;
}

/// Result of [NasiyahSelfEvolutionCore.selectDevelopment]: the single chosen
/// development with its justification, and every other gap with the reason it was
/// not chosen. [recipe] and [proposal] are both null when nothing is developable.
class EvolutionDevelopmentSelection {
  const EvolutionDevelopmentSelection({this.recipe, this.proposal,
    this.justification = const [], this.skipped = const []});
  final EvolutionDevelopmentRecipe? recipe;
  final EvolutionProposal? proposal;
  final List<String> justification;
  final List<EvolutionDevelopmentSkip> skipped;
  bool get hasChoice => recipe != null && proposal != null;
}

/// C58: built-in create-only developments, keyed by C9/C20 capability id.
/// `release-publishing` (C10 catalog entry): a tag-triggered workflow that reuses the
/// project's own build-android.yml (workflow_call) and publishes a non-draft,
/// non-prerelease GitHub Release with the APK and its SHA-256 file.
const List<EvolutionDevelopmentRecipe> builtInEvolutionRecipes = [
  EvolutionDevelopmentRecipe(
    gapId: 'release-publishing',
    title: 'نشر إصدار GitHub تلقائياً عند وسم نسخة مستقرة',
    rationale: 'الجرد (C9) لم يجد أي workflow ينشئ إصداراً على GitHub، وخطة C10 '
        'تسمّي الملف .github/workflows/release-android.yml. الملف جديد بالكامل '
        'ويعيد استعمال بناء build-android.yml الموجود (workflow_call) بدل تكرار '
        'خطواته، فلا يغيّر أي سلوك قائم.',
    files: {
      '.github/workflows/release-android.yml': _releaseAndroidWorkflow,
    },
    requiredMarkers: {
      '.github/workflows/release-android.yml': [
        'gh release create',
        'tags:',
        'build-android.yml',
        'sha256sum',
        'contents: write',
        'secrets: inherit',
      ],
    },
    prerequisites: {
      '.github/workflows/build-android.yml': 'workflow_call',
    },
    verification: 'لا يظهر release-publishing في تحليل لاحق للنسخة المطوَّرة '
        '(يبحث الجرد عن gh release create أو ما يعادله داخل .github/workflows).',
  ),
];

const String _releaseAndroidWorkflow = r'''name: Release Idrici AI Android APK

# C58: added by the Nasiyah development for the `release-publishing` gap.
# Pushing a stable version tag (vMAJOR.MINOR.PATCH, e.g. v1.2.3) builds the APK with
# the project's existing build-android.yml and publishes a GitHub Release that is
# neither a draft nor a pre-release, carrying the APK and its SHA-256 file.
# Tags such as v1.2.3-rc1 do not match the filter, so they are never published.

on:
  push:
    tags:
      - 'v[0-9]+.[0-9]+.[0-9]+'

permissions:
  contents: read

jobs:
  build:
    uses: ./.github/workflows/build-android.yml
    secrets: inherit

  publish:
    needs: build
    runs-on: ubuntu-latest
    permissions:
      contents: write
    steps:
      - name: Download the APK built by build-android.yml
        uses: actions/download-artifact@v4
        with:
          name: Idrici-AI-APK
          path: dist

      - name: Name the APK and write its SHA-256
        run: |
          set -euo pipefail
          apk="idrici-ai-${GITHUB_REF_NAME}.apk"
          mv dist/app-release.apk "dist/${apk}"
          (cd dist && sha256sum "${apk}" > "${apk}.sha256")
          cat "dist/${apk}.sha256"

      - name: Publish the GitHub Release (not a draft, not a pre-release)
        env:
          GH_TOKEN: ${{ github.token }}
        run: |
          gh release create "${GITHUB_REF_NAME}" dist/*.apk dist/*.sha256 \
            --repo "${GITHUB_REPOSITORY}" \
            --title "Idrici AI ${GITHUB_REF_NAME}" \
            --generate-notes \
            --verify-tag
''';

class _Ranked {
  _Ranked(this.proposal, this.rank, this.occurrences, this.index);
  final EvolutionProposal proposal;
  final int rank;
  final int occurrences;
  final int index;
}

class NasiyahSelfEvolutionCore {
  NasiyahSelfEvolutionCore({this.maxObservations = 200}) {
    if (maxObservations < 1 || maxObservations > 2000) throw ArgumentError('maxObservations must be 1..2000.');
  }
  final int maxObservations;
  final List<EvolutionObservation> _observations = [];
  final List<EvolutionResolution> _resolutions = [];
  List<EvolutionObservation> get observations => List.unmodifiable(_observations);

  /// Gaps closed by a later analysis (most recent last).
  List<EvolutionResolution> get resolutions => List.unmodifiable(_resolutions);

  EvolutionObservation? _find(String id) {
    for (final o in _observations) {
      if (o.id == id) return o;
    }
    return null;
  }

  void observe(EvolutionObservation observation) {
    if (observation.id.trim().isEmpty || observation.summary.trim().isEmpty || observation.evidenceRef.trim().isEmpty) {
      throw ArgumentError('Evolution observations require an ID, summary, and evidence reference.');
    }
    final index = _observations.indexWhere((o) => o.id == observation.id);
    var stored = observation;
    if (index >= 0) {
      stored = observation.withOccurrences(_observations[index].occurrences + 1);
      _observations.removeAt(index);
    }
    _observations.add(stored);
    // Capacity: per-turn verification signals are evicted before discovered
    // capability gaps, so chat noise can never push a known gap out of the queue.
    while (_observations.length > maxObservations) {
      final victim = _observations.indexWhere((o) => o.gapId == null);
      _observations.removeAt(victim >= 0 ? victim : 0);
    }
  }

  void observeEvaluation(String id, ModelEvaluation evaluation, String evidenceRef) {
    observe(EvolutionObservation(id: id, type: EvolutionSignalType.evaluation,
      summary: 'Held-out evaluation: loss=${evaluation.meanLoss}, top1=${evaluation.top1Accuracy}, samples=${evaluation.samples}.',
      evidenceRef: evidenceRef, observed: evaluation.meanLoss));
  }

  /// Folds a COMPLETE C20 gap report (and optionally its C21 suggestions) into
  /// the queue. [evidenceRef] names the analysis the report came from.
  ///
  ///  * a gap not queued yet -> opened;
  ///  * a gap queued from a different analysis -> recurring (occurrences + 1);
  ///  * a gap queued from this same analysis -> unchanged (idempotent);
  ///  * a queued gap that this report no longer lists -> resolved, removed from
  ///    the queue and kept in [resolutions] with this analysis as its evidence.
  ///
  /// Call it only with a report that came from a successful full analysis; a
  /// missing or partial report must not be passed (it would falsely close gaps).
  GapSyncResult observeGapReport(CapabilityGapReport report,
      {MethodSuggestionReport? methods, required String evidenceRef}) {
    if (evidenceRef.trim().isEmpty) {
      throw ArgumentError('A gap report requires an evidence reference.');
    }
    final methodRefsByGap = <String, List<String>>{};
    if (methods != null) {
      for (final item in methods.items) {
        final refs = <String>[for (final s in item.suggestions) 'method:${s.id}'];
        final covered = item.coveredBy;
        if (covered != null) refs.add('existing-method:${covered.name}');
        methodRefsByGap[item.gap.id] = refs;
      }
    }

    final opened = <String>[];
    final recurring = <String>[];
    final unchanged = <String>[];
    final current = <String>{};
    for (final gap in report.gaps) {
      current.add(gap.id);
      final id = 'gap:${gap.id}';
      final prior = _find(id);
      if (prior != null && prior.evidenceRef == evidenceRef) {
        unchanged.add(gap.id);
        continue;
      }
      final more = <String>[];
      for (final e in gap.evidence) {
        final ref = '${e.source}:${e.reference}';
        if (!more.contains(ref)) more.add(ref);
      }
      final importance = gap.importance.trim();
      observe(EvolutionObservation(id: id, type: EvolutionSignalType.missingCapability,
        summary: '${gap.title} [${gap.status}]${importance.isEmpty ? '' : ': $importance'}',
        evidenceRef: evidenceRef, gapId: gap.id, priority: gap.priority,
        moreEvidence: more, methodRefs: methodRefsByGap[gap.id] ?? const []));
      (prior == null ? opened : recurring).add(gap.id);
    }

    final resolved = <String>[];
    for (final o in List<EvolutionObservation>.of(_observations)) {
      final gapId = o.gapId;
      if (gapId == null || current.contains(gapId)) continue;
      _observations.removeWhere((x) => x.id == o.id);
      _resolutions.add(EvolutionResolution(gapId: gapId, observationId: o.id,
        summary: o.summary, closedByEvidenceRef: evidenceRef,
        occurrencesBeforeClosure: o.occurrences));
      resolved.add(gapId);
    }
    while (_resolutions.length > maxObservations) {
      _resolutions.removeAt(0);
    }
    return GapSyncResult(opened: opened, recurring: recurring,
        unchanged: unchanged, resolved: resolved);
  }

  /// C58: chooses ONE development from the ordered proposals ([propose]) for which
  /// a recipe in [recipes] is applicable, and explains the choice. A gap is skipped
  /// (with its reason) when it has no recipe, when a file the recipe would create
  /// already exists (never overwritten), or when a prerequisite is not met. Lower
  /// ranked developable gaps are deferred: one development per run.
  ///
  /// [readText] returns the text of a repository-root-relative path, or null when
  /// the file does not exist. The core stays free of I/O: the caller reads files.
  EvolutionDevelopmentSelection selectDevelopment(
      Iterable<EvolutionDevelopmentRecipe> recipes,
      {required String? Function(String path) readText}) {
    EvolutionDevelopmentRecipe? chosen;
    EvolutionProposal? chosenProposal;
    final skipped = <EvolutionDevelopmentSkip>[];
    final catalog = List<EvolutionDevelopmentRecipe>.of(recipes);
    for (final proposal in propose()) {
      final gapId = proposal.gapId;
      if (gapId == null) continue;
      final matching = [
        for (final r in catalog)
          if (r.gapId == gapId) r
      ];
      if (matching.isEmpty) {
        skipped.add(EvolutionDevelopmentSkip(gapId,
            'لا توجد وصفة تطوير تضيف الحل دون تعديل أو حذف كود قائم؛ يبقى مقترحاً استشارياً.'));
        continue;
      }
      EvolutionDevelopmentRecipe? usable;
      String? blocker;
      for (final r in matching) {
        final why = _developmentBlocker(r, readText);
        if (why == null) {
          usable = r;
          break;
        }
        blocker = why;
      }
      if (usable == null) {
        skipped.add(EvolutionDevelopmentSkip(
            gapId, blocker ?? 'الوصفة غير قابلة للتطبيق على هذا الكود.'));
        continue;
      }
      if (chosen != null) {
        skipped.add(EvolutionDevelopmentSkip(gapId,
            'مؤجَّل: يُنفَّذ تطوير واحد في كل تشغيل وهذا النقص أقل ترتيباً.'));
        continue;
      }
      chosen = usable;
      chosenProposal = proposal;
    }
    final recipe = chosen;
    final proposal = chosenProposal;
    if (recipe == null || proposal == null) {
      return EvolutionDevelopmentSelection(skipped: List.unmodifiable(skipped));
    }
    final justification = <String>[
      'النقص: ${proposal.gapId} — ${proposal.reason}',
      'الأولوية: ${_priorityAr(proposal.priority)}، مرات الظهور: ${proposal.occurrences}.',
      'الأدلة: ${proposal.evidenceRefs.join('، ')}',
      if (proposal.methodRefs.isNotEmpty)
        'مراجع الأساليب المقترحة: ${proposal.methodRefs.join('، ')}',
      'الاختيار: أعلى المقترحات ترتيباً (أولوية ثم تكرار ثم أسبقية) التي تملك '
          'وصفة قابلة للتطبيق.',
      'السبب: ${recipe.rationale}',
      'الأثر على الكود القائم: إضافة ${recipe.files.length} ملف جديد فقط، دون تعديل '
          'أو حذف أي ملف قائم.',
      'شرط الإغلاق: ${recipe.verification}',
    ];
    return EvolutionDevelopmentSelection(
        recipe: recipe,
        proposal: proposal,
        justification: List.unmodifiable(justification),
        skipped: List.unmodifiable(skipped));
  }

  static String? _developmentBlocker(EvolutionDevelopmentRecipe recipe,
      String? Function(String path) readText) {
    for (final path in recipe.files.keys) {
      if (readText(path) != null) {
        return 'الملف $path موجود أصلاً؛ لا يُكتب فوق ملف قائم.';
      }
    }
    for (final item in recipe.prerequisites.entries) {
      final text = readText(item.key);
      if (text == null) {
        return 'شرط مسبق غائب: الملف ${item.key} غير موجود.';
      }
      if (!text.contains(item.value)) {
        return 'شرط مسبق غير متحقق: ${item.key} لا يحوي «${item.value}».';
      }
    }
    return null;
  }

  static String _priorityAr(CapabilityGapPriority p) {
    switch (p) {
      case CapabilityGapPriority.high:
        return 'عالية';
      case CapabilityGapPriority.medium:
        return 'متوسطة';
      case CapabilityGapPriority.low:
        return 'منخفضة';
      case CapabilityGapPriority.unknown:
        return 'غير محددة';
    }
  }

  static int _rank(CapabilityGapPriority p) {
    switch (p) {
      case CapabilityGapPriority.high:
        return 0;
      case CapabilityGapPriority.medium:
        return 1;
      case CapabilityGapPriority.low:
        return 2;
      case CapabilityGapPriority.unknown:
        return 3;
    }
  }

  /// Proposals ordered by priority (regressions count as high), then by how
  /// often the signal recurred, then by arrival order.
  List<EvolutionProposal> propose() {
    final ranked = <_Ranked>[];
    for (var i = 0; i < _observations.length; i++) {
      final item = _observations[i];
      final regression = item.type == EvolutionSignalType.regression ||
          (item.baseline != null && item.observed != null && item.observed! > item.baseline!);
      final effective = regression ? CapabilityGapPriority.high : item.priority;
      EvolutionProposal? proposal;
      if (item.gapId != null) {
        final refs = <String>[item.evidenceRef];
        for (final r in item.moreEvidence) {
          if (!refs.contains(r)) refs.add(r);
        }
        proposal = EvolutionProposal(id: 'proposal:${item.id}',
          title: 'Close capability gap: ${item.gapId}', reason: item.summary,
          evidenceRefs: refs,
          expectedBenefit: 'The gap closes only when a later analysis of the evolved code no longer lists it.',
          gapId: item.gapId, priority: effective, occurrences: item.occurrences,
          methodRefs: item.methodRefs);
      } else if (regression) {
        proposal = EvolutionProposal(id: 'proposal:${item.id}',
          title: 'Investigate regression: ${item.id}',
          reason: item.summary, evidenceRefs: [item.evidenceRef],
          expectedBenefit: 'Restore or preserve the prior capability before promotion.',
          priority: effective, occurrences: item.occurrences);
      } else if (item.type == EvolutionSignalType.taskFailure || item.type == EvolutionSignalType.missingCapability) {
        proposal = EvolutionProposal(id: 'proposal:${item.id}',
          title: 'Review capability gap: ${item.id}', reason: item.summary,
          evidenceRefs: [item.evidenceRef],
          expectedBenefit: 'Address the recorded gap after a reproducible evaluation.',
          priority: effective, occurrences: item.occurrences);
      }
      if (proposal != null) {
        ranked.add(_Ranked(proposal, _rank(effective), item.occurrences, i));
      }
    }
    ranked.sort((a, b) {
      final byRank = a.rank.compareTo(b.rank);
      if (byRank != 0) return byRank;
      final byOccurrences = b.occurrences.compareTo(a.occurrences);
      return byOccurrences != 0 ? byOccurrences : a.index.compareTo(b.index);
    });
    return List.unmodifiable([for (final r in ranked) r.proposal]);
  }
}
