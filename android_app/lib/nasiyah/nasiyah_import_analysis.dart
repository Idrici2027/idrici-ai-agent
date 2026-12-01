import 'dart:convert';
import 'dart:io';

import '../methods/method_directory.dart';
import 'nasiyah_attempt_analysis.dart';
import 'nasiyah_attempt_log.dart' show AttemptLogCode;
import 'nasiyah_capability_gap_detector.dart';
import 'nasiyah_code_health_scanner.dart';
import 'nasiyah_inventory.dart';
import 'nasiyah_lesson_advisor.dart';
import 'nasiyah_lessons.dart';
import 'nasiyah_method_suggester.dart';
import 'nasiyah_plan.dart';
import 'nasiyah_self_evolution_core.dart';
import 'nasiyah_workspace.dart';

/// توصيل استيراد ZIP المحلي بمسار الناصية الموجود (تكامل فقط، بلا محرك جديد).
///
/// الوحدة لا تحلل شيئاً بنفسها؛ تُسلسل وحدات الناصية القائمة بترتيبها الأصلي
/// فوق **نسخة العمل المعزولة** التي أنشأها [NasiyahWorkspaceManager.create]
/// (عبر `NasiyahManualZipLoader`):
///
///  1. [NasiyahWorkspaceManager.inspect]  — التحقق من سلامة نسخة العمل.
///  2. [NasiyahInventory.scan] (C9)       — القدرات الموجودة والناقصة ونقاط
///     الضعف، بمواصفات `inventory_spec.json` الموجودة داخل المشروع المستورد.
///  3. [NasiyahPlanner.build] (C10)       — الخطة المرتبة، بـ`plan_catalog.json`
///     الموجود داخل المشروع المستورد نفسه.
///  4. [NasiyahAttemptAnalyzer.analyzeAll] (C18) و[NasiyahLessonMiner.load]
///     (C19) — التجارب والدروس المسجَّلة سابقاً على هذا الجهاز (قراءة فقط).
///  5. [NasiyahCapabilityGapDetector.detect] (C20) — النواقص بأدلتها.
///  6. [MethodDirectory.suggest] (C21)    — اقتراحات الأساليب (استشارية).
///  7. [NasiyahLessonAdvisor.reviewPlan] (C19-B) — مراجعة الخطة بالدروس، دون
///     تغيير الخطة نفسها.
///  7ب. [NasiyahSelfEvolutionCore.observeGapReport] (C57) — إن مُرِّر `evolution`
///     تدخل النواقص المكتشفة (وأساليبها) طابور التطور نفسه: ما اختفى من تحليل
///     كامل لاحق يُغلق بدليل، وما تكرر في تحليل مختلف يُعدّ متكرراً. الكتابة
///     في الذاكرة فقط؛ لا ملف ولا سجل ولا أوزان.
///  8. [NasiyahWorkspaceManager.inspect] مرة ثانية — إثبات أن نسخة العمل لم
///     تتغير (لا ملف أُضيف ولا عُدّل ولا حُذف).
///
/// القواعد:
///  * قراءة فقط: لا كتابة في المشروع المستورد ولا في نسخة العمل ولا في سجل
///    المحاولات ولا في لقطة الدروس؛ لا تُنشأ محاولة تطوير، ولا يُحدَّث شيء.
///  * لا شبكة، ولا تنفيذ لأي كود من المشروع المستورد، ولا تثبيت اقتراحات.
///  * لا تُخترع نتائج: إن غاب `inventory_spec.json` أو `plan_catalog.json` في
///    المشروع المستورد يُصرَّح بذلك وتُترك الخطوات التي تعتمد عليهما بلا نتيجة.
///  * فشل أي مرحلة لا يُسقط البقية ولا يمسّ نسخة العمل؛ يُسجَّل في
///    [NasiyahImportAnalysis.notes].
class NasiyahImportAnalyzer {
  NasiyahImportAnalyzer({
    NasiyahWorkspaceManager? workspaces,
    NasiyahInventory? inventory,
    NasiyahPlanner? planner,
    NasiyahAttemptAnalyzer? attempts,
    NasiyahLessonMiner? lessons,
    NasiyahLessonAdvisor? advisor,
    NasiyahCapabilityGapDetector gapDetector =
        const NasiyahCapabilityGapDetector(),
    MethodDirectory? methods,
    NasiyahSelfEvolutionCore? evolution,
    NasiyahCodeHealthScanner? codeHealth,
  })  : _evolution = evolution,
        _codeHealth = codeHealth,
        _workspaces = workspaces ?? NasiyahWorkspaceManager(),
        _inventory = inventory ?? NasiyahInventory(),
        _planner = planner ?? NasiyahPlanner(),
        _attempts = attempts ?? NasiyahAttemptAnalyzer(),
        _lessons = lessons ?? NasiyahLessonMiner(),
        _advisor = advisor ?? NasiyahLessonAdvisor(),
        _gapDetector = gapDetector,
        _methods = methods ?? const MethodDirectory();

  final NasiyahWorkspaceManager _workspaces;
  final NasiyahInventory _inventory;
  final NasiyahPlanner _planner;
  final NasiyahAttemptAnalyzer _attempts;
  final NasiyahLessonMiner _lessons;
  final NasiyahLessonAdvisor _advisor;
  final NasiyahCapabilityGapDetector _gapDetector;
  final MethodDirectory _methods;
  final NasiyahSelfEvolutionCore? _evolution;

  /// فاحص صحة الكود (اختياري). حين يُمرَّر تُدمَج نواقصه (أعطال الربط والملفات
  /// غير المرتبطة والوظائف الناقصة) مع نواقص الكتالوج، فلا يتوقف اكتشاف النواقص
  /// على كتالوج ثابت. null = السلوك السابق حرفياً.
  final NasiyahCodeHealthScanner? _codeHealth;

  /// طابور التطور المشترك الذي يغذّيه هذا المحلل (C58: يقرؤه «حدّثني لهذا الكود»
  /// لاختيار التطوير من المقترحات نفسها). null إن لم يُمرَّر.
  NasiyahSelfEvolutionCore? get evolution => _evolution;

  static final String _sep = Platform.pathSeparator;

  /// ملفات الجرد والخطة كما تسميها C9/C10 (نسبة إلى مجلد التطبيق).
  static const String specRelativePath = 'lib/nasiyah/inventory_spec.json';
  static const String catalogRelativePath = 'lib/nasiyah/plan_catalog.json';

  /// يحلل نسخة العمل [workspaceId] (قراءة فقط). لا يرمي: الأخطاء تعود ضمن
  /// [NasiyahImportAnalysis.notes] أو [NasiyahImportAnalysis.failure].
  ///
  /// C58: [evidenceRef] يسمّي التحليل في طابور التطور (الافتراضي
  /// `import:<workspaceId>`؛ يمرّر «حدّثني» `update:<workspaceId>` لتحليل النسخة
  /// المطوَّرة فيُغلَق النقص بدليل تحليل لاحق). [expectPristine] = false لتحليل
  /// نسخة عمل عُدّلت عمداً: يُثبَت عندئذ أن **التحليل نفسه** لم يغيّر شيئاً (ملفاتها
  /// وبصماتها قبل التحليل وبعده متطابقة) بدل اشتراط خلوها من أي تعديل.
  Future<NasiyahImportAnalysis> analyze(String workspaceId,
      {String? evidenceRef, bool expectPristine = true}) async {
    final before = await _workspaces.inspect(workspaceId);
    if (!before.usable) {
      return NasiyahImportAnalysis.failed(workspaceId,
          'نسخة العمل غير صالحة للتحليل (${before.reason})؛ لم يُحلَّل شيء.');
    }
    final ws = before.workspace!;
    final notes = <String>[];

    final appRoot = _locateAppRoot(ws);
    if (appRoot == null) {
      return NasiyahImportAnalysis.failed(workspaceId,
          'لم يوجد pubspec.yaml في نسخة العمل (لا في الجذر ولا في android_app)؛ '
          'لم يُحلَّل شيء.');
    }

    // --- C9: الجرد (مواصفاته من المشروع المستورد نفسه) ---
    InventoryReport? inventory;
    final specFile = File('${appRoot.path}$_sep'
        '${specRelativePath.replaceAll('/', _sep)}');
    if (!await specFile.exists()) {
      notes.add('لا يحوي المشروع المستورد $specRelativePath؛ تعذّر الجرد ولم '
          'تُبنَ خطة ولا قائمة نواقص (لم يُخترع شيء).');
    } else {
      try {
        inventory = await _inventory.scan(appRoot);
      } catch (e) {
        notes.add('تعذّر الجرد: $e');
      }
    }

    // --- C10: الخطة (كتالوجها من المشروع المستورد نفسه) ---
    NasiyahPlan? plan;
    if (inventory != null) {
      final catalogFile = File('${appRoot.path}$_sep'
          '${catalogRelativePath.replaceAll('/', _sep)}');
      if (!await catalogFile.exists()) {
        notes.add('لا يحوي المشروع المستورد $catalogRelativePath؛ لم تُبنَ خطة.');
      } else {
        try {
          final catalog =
              jsonDecode(await catalogFile.readAsString()) as Map<String, dynamic>;
          plan = _planner.build(inventory.toJson(), catalog);
        } catch (e) {
          notes.add('تعذّر بناء الخطة: $e');
        }
      }
    }

    // --- C18/C19: التجارب والدروس المسجَّلة على هذا الجهاز (قراءة فقط) ---
    AttemptAnalysisReport? attemptReport;
    final analyses = <Map<String, Object?>>[];
    final attemptOutcome = await _attempts.analyzeAll();
    if (attemptOutcome.ok) {
      attemptReport = attemptOutcome.value;
      for (final f in attemptReport!.findings) {
        analyses.add(f.toJson());
      }
    } else {
      notes.add('تعذّرت قراءة سجل المحاولات: ${attemptOutcome.message}');
    }

    var lessons = const <Map<String, Object?>>[];
    final lessonsOutcome = await _lessons.load();
    if (lessonsOutcome.ok) {
      lessons = lessonsOutcome.value!.lessons;
    } else if (lessonsOutcome.code != AttemptLogCode.notFound) {
      notes.add('تعذّرت قراءة الدروس المحفوظة: ${lessonsOutcome.message}');
    }

    // --- C20: النواقص ---
    CapabilityGapReport? gaps;
    if (inventory != null && plan != null) {
      try {
        gaps = _gapDetector.detect(
          inventory: inventory.toJson(),
          plan: plan.toJson(),
          analyses: analyses,
          lessons: lessons,
        );
      } catch (e) {
        notes.add('تعذّر اكتشاف النواقص: $e');
      }
    }

    // --- فحص الكود: نواقص بدليل من الكود نفسه (لا من الكتالوج وحده) ---
    CodeHealthReport? health;
    final scanner = _codeHealth;
    if (scanner != null) {
      try {
        health = scanner.scan(appRoot);
        notes.add(health.summaryAr());
        notes.addAll(health.notes);
      } catch (e) {
        notes.add('تعذّر فحص صحة الكود: $e');
      }
    }
    final catalogGaps = gaps;

    // --- C21: الأساليب (استشارية) ---
    MethodSuggestionReport? methods;
    if (gaps != null) {
      try {
        methods = await _methods.suggest(gaps);
      } catch (e) {
        notes.add('تعذّر جلب اقتراحات الأساليب: $e');
      }
    }

    if (health != null) {
      final codeGaps = health.toGaps();
      if (catalogGaps == null) {
        notes.add('كتالوج الجرد/الخطة غير متاح في هذا المشروع؛ النواقص من فحص '
            'الكود وحده.');
      }
      final merged = <CapabilityGap>[...?catalogGaps?.gaps, ...codeGaps];
      final indexed = [for (var i = 0; i < merged.length; i++) (i, merged[i])]
        ..sort((a, b) {
          final r = a.$2.priority.index.compareTo(b.$2.priority.index);
          return r != 0 ? r : a.$1.compareTo(b.$1);
        });
      gaps = CapabilityGapReport([for (final e in indexed) e.$2]);
    }

    // --- C57: النقص المكتشف يدخل طابور التطور (ذاكرة فقط) ---
    GapSyncResult? evolutionSync;
    var evolutionProposals = const <EvolutionProposal>[];
    final evolutionCore = _evolution;
    if (evolutionCore != null && gaps != null) {
      try {
        evolutionSync = evolutionCore.observeGapReport(gaps,
            methods: methods, evidenceRef: evidenceRef ?? 'import:$workspaceId');
        evolutionProposals = evolutionCore
            .propose()
            .where((p) => p.gapId != null)
            .toList(growable: false);
      } catch (e) {
        notes.add('تعذّر إدخال النواقص في طابور التطور: $e');
      }
    }

    // --- C19-B: مراجعة الخطة بالدروس (لا تغيّر الخطة) ---
    PlanReview? review;
    if (plan != null && plan.steps.isNotEmpty) {
      try {
        review = await _advisor.reviewPlan(plan);
      } catch (e) {
        notes.add('تعذّرت مراجعة الخطة بالدروس: $e');
      }
    }

    // --- إثبات عدم تغيّر نسخة العمل ---
    final after = await _workspaces.inspect(workspaceId);
    final unchanged = after.usable &&
        after.workspace!.sourceFingerprint == ws.sourceFingerprint &&
        (expectPristine
            ? after.workspace!.changedFiles.isEmpty
            : _sameHashes(after.workspace!.current, ws.current));
    if (!unchanged) {
      notes.add('تحذير: لم يمكن إثبات بقاء نسخة العمل دون تغيير '
          '(${after.reason}).');
    }

    return NasiyahImportAnalysis(
      workspaceId: workspaceId,
      sourceLabel: ws.sourceLabel,
      fileCount: ws.fileCount,
      appRootRelative: _relative(ws.filesPath, appRoot.path),
      inventory: inventory,
      plan: plan,
      attempts: attemptReport,
      lessonCount: lessons.length,
      gaps: gaps,
      methods: methods,
      planReview: review,
      evolutionSync: evolutionSync,
      evolutionProposals: evolutionProposals,
      codeHealth: health,
      workspaceUnchanged: unchanged,
      notes: List.unmodifiable(notes),
    );
  }

  /// مجلد التطبيق داخل نسخة العمل: الجذر إن حوى pubspec.yaml، وإلا android_app
  /// (العلامتان نفسهما اللتان يقبلهما `NasiyahManualZipLoader.projectMarkers`).
  Directory? _locateAppRoot(NasiyahWorkspace ws) {
    final root = Directory(ws.filesPath);
    if (File('${root.path}${_sep}pubspec.yaml').existsSync()) return root;
    final nested = Directory('${root.path}${_sep}android_app');
    if (File('${nested.path}${_sep}pubspec.yaml').existsSync()) return nested;
    return null;
  }

  static bool _sameHashes(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  static String _relative(String base, String path) {
    if (path == base) return '.';
    if (path.startsWith('$base$_sep')) return path.substring(base.length + 1);
    return path;
  }
}

/// نتيجة التحليل: كل جزء null إن لم يتوفر دليله، مع سبب في [notes].
class NasiyahImportAnalysis {
  const NasiyahImportAnalysis({
    required this.workspaceId,
    required this.sourceLabel,
    required this.fileCount,
    required this.appRootRelative,
    required this.inventory,
    required this.plan,
    required this.attempts,
    required this.lessonCount,
    required this.gaps,
    required this.methods,
    required this.planReview,
    required this.workspaceUnchanged,
    required this.notes,
    this.evolutionSync,
    this.evolutionProposals = const [],
    this.codeHealth,
  }) : failure = null;

  const NasiyahImportAnalysis.failed(this.workspaceId, String this.failure)
      : sourceLabel = '',
        fileCount = 0,
        appRootRelative = '',
        inventory = null,
        plan = null,
        attempts = null,
        lessonCount = 0,
        gaps = null,
        methods = null,
        planReview = null,
        evolutionSync = null,
        evolutionProposals = const [],
        codeHealth = null,
        workspaceUnchanged = false,
        notes = const [];

  final String workspaceId;
  final String sourceLabel;
  final int fileCount;

  /// مجلد التطبيق نسبةً إلى مجلد ملفات نسخة العمل (`.` أو `android_app`).
  final String appRootRelative;

  final InventoryReport? inventory;
  final NasiyahPlan? plan;
  final AttemptAnalysisReport? attempts;
  final int lessonCount;
  final CapabilityGapReport? gaps;
  final MethodSuggestionReport? methods;
  final PlanReview? planReview;

  /// نتيجة فحص صحة الكود (null إن لم يُمرَّر الفاحص أو تعذّر).
  final CodeHealthReport? codeHealth;

  /// C57: نتيجة إدخال النواقص في طابور التطور (null إن لم يُمرَّر الطابور أو لم
  /// يكتمل اكتشاف النواقص) والمقترحات المفتوحة المرتبطة بالنواقص.
  final GapSyncResult? evolutionSync;
  final List<EvolutionProposal> evolutionProposals;

  /// صحيح فقط إن أثبت فحصٌ ثانٍ أن نسخة العمل بقيت كما أُنشئت.
  final bool workspaceUnchanged;
  final List<String> notes;

  /// نص الفشل الكلي (نسخة عمل غير صالحة…)، أو null.
  final String? failure;

  bool get failed => failure != null;

  Map<String, Object?> toJson() => {
        'format': 1,
        'workspace_id': workspaceId,
        'source_label': sourceLabel,
        'file_count': fileCount,
        'app_root': appRootRelative,
        'failure': failure,
        'read_only': true,
        'workspace_unchanged': workspaceUnchanged,
        'inventory': inventory?.toJson(),
        'plan': plan?.toJson(),
        'attempts': attempts?.toJson(),
        'lesson_count': lessonCount,
        'gaps': gaps?.toJson(),
        'methods': methods?.toJson(),
        'plan_review': planReview?.toJson(),
        'evolution': evolutionSync == null
            ? null
            : {
                'opened': evolutionSync!.opened,
                'recurring': evolutionSync!.recurring,
                'unchanged': evolutionSync!.unchanged,
                'resolved': evolutionSync!.resolved,
                'open_proposals': evolutionProposals.length,
              },
        'notes': notes,
      };

  /// ملخص عربي قصير للعرض بعد الاستيراد.
  String summaryAr() {
    if (failed) return failure!;
    final out = StringBuffer('تحليل المشروع المستورد (قراءة فقط):');
    final inv = inventory;
    if (inv != null) {
      out.writeln();
      out.writeln('• الجرد: ${inv.existing.length} قدرة موجودة، '
          '${inv.missingOrIncomplete.length} ناقصة أو غير مكتملة، '
          '${inv.weaknesses.length} نقطة ضعف.');
    }
    final p = plan;
    if (p != null) {
      out.writeln('• الخطة: ${p.steps.length} خطوة مرتبة'
          '${p.unmapped.isEmpty ? '' : '، و${p.unmapped.length} بلا مدخل في الكتالوج'}.');
      for (final s in p.steps.take(3)) {
        out.writeln('   ${s.order}. ${s.title}');
      }
    }
    final a = attempts;
    out.writeln(a == null
        ? '• التجارب: لم تُقرأ.'
        : '• التجارب المسجَّلة على هذا الجهاز: ${a.findings.length} محاولة محلَّلة، '
            '$lessonCount درساً محفوظاً.');
    final g = gaps;
    if (g != null) {
      out.writeln('• النواقص: ${g.gaps.length} (عالية الأولوية: ${g.highPriorityCount}).');
    }
    final m = methods;
    if (m != null) {
      out.writeln('• الأساليب المقترحة (استشارية): ${m.suggestionCount}، '
          'ومغطّاة بأسلوب موجود: '
          '${m.items.where((i) => i.status == GapSuggestionStatus.coveredByExisting).length}.');
    }
    final r = planReview;
    if (r != null) {
      out.writeln(r.reordered
          ? '• مراجعة الدروس تقترح ترتيباً مختلفاً للخطة (لم يُطبَّق شيء).'
          : '• مراجعة الدروس لم تقترح تغيير ترتيب الخطة.');
    }
    final e = evolutionSync;
    if (e != null) {
      out.writeln('• ربط النقص بالتطور: فُتح ${e.opened.length} نقص في طابور التطوير، '
          'تكرر ${e.recurring.length}، أُغلق ${e.resolved.length} بدليل تحليل لاحق؛ '
          'المقترحات المفتوحة: ${evolutionProposals.length} (لم يُنفَّذ شيء).');
      for (final prop in evolutionProposals.take(3)) {
        out.writeln('   - ${prop.gapId} (${prop.priority.name}): يُغلق حين لا يظهر في تحليل لاحق للكود المطوَّر.');
      }
    }
    for (final n in notes) {
      out.writeln('• ملاحظة: $n');
    }
    out.writeln(workspaceUnchanged
        ? '• مساحة العمل المعزولة بقيت دون أي تغيير؛ لم يبدأ أي تطوير.'
        : '• لم يُثبَّت بقاء مساحة العمل دون تغيير (انظر الملاحظات).');
    return out.toString().trimRight();
  }
}
