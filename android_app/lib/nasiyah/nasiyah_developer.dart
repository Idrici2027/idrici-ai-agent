import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import '../backup/backup_zip.dart' show ZipSource, writeStoredZip;
import 'code_release_downloader.dart'
    show
        NasiyahLoadOutcome,
        NasiyahLoadStatus,
        NasiyahOutputFile,
        NasiyahOutputKind,
        NasiyahProgress,
        isValidZipFile;
import 'manual_zip_loader.dart' show NasiyahDevelopmentGate, nextZipFileName;
import 'nasiyah_capability_gap_detector.dart';
import 'nasiyah_change_generator.dart';
import 'nasiyah_code_editor.dart';
import 'nasiyah_code_health_scanner.dart';
import 'nasiyah_import_analysis.dart';
import 'nasiyah_model_connection.dart';
import 'nasiyah_test_runner.dart';
import 'nasiyah_workspace.dart';
import 'release_zip_reader.dart';

/// F61 — دورة تطوير حقيقية ومتتابعة للكود المستورد داخل مساحة عمل معزولة.
///
/// تُكمل F60 (لا محرك موازٍ): تستعمل [NasiyahCodeEditor] و[NasiyahWorkspaceManager]
/// و[NasiyahTestRunner] و[NasiyahImportAnalyzer] القائمة، وتضيف التنسيق:
///
///  A الاستقبال ← B التحليل ← C التخطيط ← D التوليد ← E التطبيق ← F التحقق ←
///  G الإصلاح ← H إعادة التحليل ← I الإنهاء.
///
/// قواعد الصدق (جوهر F61):
///  * لا تطوير منطقي بلا مولّد نموذج حقيقي ([NasiyahModelChangeGenerator]).
///    مع [LocalRuleChangeGenerator] أو نموذج غير متصل: تحليل وتقرير تشخيصي
///    فقط، ولا تعديل ولا ZIP مرشَّح.
///  * لا يُعدّ نقص مغلقاً إلا بدليل كامل: اختبار جديد غير شكلي نُفِّذ ونجح،
///    والنقص غاب من التحليل اللاحق، ولا قدرة فُقدت، ولا نقص جديد ظهر، ولا
///    تصريح (دالة/صنف) قائم حُذف، وسلامة نسخة العمل وبصمات الأصل.
///  * أي دورة لا تُغلق نقصها تُسترجع بالكامل (تراجع متحقَّق منه) ولا يُعاد
///    اختيار نقصها في التشغيل نفسه.
///  * اختبار لم يُنفَّذ (لا SDK) ليس نجاحاً: لا إغلاق ولا ZIP مرشَّح.
///  * حدود صريحة قابلة للتهيئة ([NasiyahDevelopLimits]) على التغييرات والإصلاح
///    وطلبات النموذج والوقت وحجم السياق.
///  * لا شبكة غير طلبات النموذج، ولا نشر، ولا رفع، ولا اعتماد تلقائي: الناتج
///    «مرشح للمراجعة فقط».
class NasiyahDevelopLimits {
  const NasiyahDevelopLimits({
    this.maxChanges = 3,
    this.maxRepairAttempts = 3,
    this.maxGenerationRetries = 2,
    this.maxModelRequests = 24,
    this.maxDuration = const Duration(minutes: 30),
    this.maxContextFiles = 40,
    this.maxContextBytes = 300 * 1024,
    this.allowUnexecutedTests = false,
  });

  /// أقصى عدد تطويرات مقبولة (نواقص مغلقة) في التشغيل الواحد.
  final int maxChanges;

  /// أقصى محاولات إصلاح بعد فشل الاختبار لكل نقص.
  final int maxRepairAttempts;

  /// أقصى إعادات توليد بعد رفض تغيير غير صالح لكل نقص.
  final int maxGenerationRetries;
  final int maxModelRequests;
  final Duration maxDuration;
  final int maxContextFiles;
  final int maxContextBytes;

  /// حين تتعذّر أدوات الاختبار أصلاً (لا Flutter SDK، كحال الهاتف) يُقبل الإغلاق
  /// ببديل **ساكن حقيقي** ([NasiyahStaticVerifier]: توازن الأقواس، الاستيراد
  /// المكسور، الحزم غير المُعلنة) مع إبقاء بقية الأدلة (النقص غاب، لا قدرة
  /// فُقدت، لا تصريح حُذف…). لا يُسجَّل ذلك نجاح اختبارات: يُعلَن في التقرير
  /// والواجهة أن الاختبارات **لم تُنفَّذ**. الافتراضي false (السلوك الصارم السابق).
  final bool allowUnexecutedTests;

  /// نسخة مقيَّدة بالسقوف الآمنة (لا تُتجاوز مهما أُدخل).
  NasiyahDevelopLimits clamped() => NasiyahDevelopLimits(
        maxChanges: maxChanges.clamp(1, 10),
        maxRepairAttempts: maxRepairAttempts.clamp(0, 5),
        maxGenerationRetries: maxGenerationRetries.clamp(0, 3),
        maxModelRequests: maxModelRequests.clamp(1, 80),
        maxDuration:
            Duration(seconds: maxDuration.inSeconds.clamp(60, 7200)),
        maxContextFiles: maxContextFiles.clamp(1, 80),
        maxContextBytes: maxContextBytes.clamp(8 * 1024, 1024 * 1024),
        allowUnexecutedTests: allowUnexecutedTests,
      );
}

/// الحالة المعروضة للمستخدم أثناء الدورة (بلا نجاح وهمي).
class NasiyahDevelopStatus {
  String phase = '';
  String project = '';
  String connection = '';
  String gap = '';
  List<String> files = const [];
  String tests = 'لم تُشغَّل';
  int repairAttempt = 0;
  int repairMax = 0;
  String verification = 'لم يبدأ';
  int? remainingGaps;
  String zip = 'لم يُنشأ';
  String detail = '';

  String toLabel() {
    final b = StringBuffer();
    if (phase.isNotEmpty) b.writeln('المرحلة: $phase');
    if (detail.isNotEmpty) b.writeln(detail);
    if (project.isNotEmpty) b.writeln('المشروع: $project');
    if (connection.isNotEmpty) b.writeln('النموذج: $connection');
    if (gap.isNotEmpty) b.writeln('النقص المستهدف: $gap');
    if (files.isNotEmpty) {
      final shown = files.take(4).join('، ');
      b.writeln('الملفات: $shown${files.length > 4 ? ' …(+${files.length - 4})' : ''}');
    }
    b.writeln('الاختبارات: $tests');
    if (repairMax > 0) b.writeln('محاولات الإصلاح: $repairAttempt/$repairMax');
    b.writeln('التحقق: $verification');
    if (remainingGaps != null) b.writeln('النواقص المتبقية: $remainingGaps');
    b.write('ZIP: $zip');
    return b.toString();
  }
}

/// سجل محاولة إصلاح واحدة.
class NasiyahRepairRecord {
  const NasiyahRepairRecord(
      {required this.attempt,
      required this.failureKind,
      required this.summary,
      required this.applied,
      required this.outcome});
  final int attempt;
  final String failureKind;
  final String summary;
  final bool applied;
  final String outcome;
}

/// سجل دورة نقص واحد.
class NasiyahCycleRecord {
  NasiyahCycleRecord(this.gapId, this.gapTitle, this.priority);
  final String gapId;
  final String gapTitle;
  final String priority;
  final List<String> plan = [];
  String status = 'لم تبدأ';
  bool closed = false;
  String? reason;
  List<String> filesChanged = [];
  List<String> filesCreated = [];
  String? rationale;
  NasiyahTestRun? testRun;
  final List<NasiyahRepairRecord> repairs = [];
  final List<NasiyahDevelopmentGate> evidence = [];
  bool rolledBack = false;
  bool rollbackVerified = false;
  int modelCalls = 0;

  /// false = أُغلق النقص ببديل ساكن لأن أدوات الاختبار لم تتوفر.
  bool testsExecuted = true;

  /// وصف التعديلات الفعلية (نوع + مسار + حجم) لتقرير MD.
  final List<String> editLog = [];
}

/// مساعدات إثبات الإغلاق (ساكنة وقابلة للاختبار).
class NasiyahEvidence {
  /// سبب كون الاختبار شكلياً، أو null إن بدا اختباراً حقيقياً.
  static String? shallowTestReason(String content, String? packageName) {
    final squashed = content.replaceAll(RegExp(r'\s+'), '');
    if (squashed.contains('expect(true,isTrue)') ||
        squashed.contains('expect(true,equals(true))') ||
        squashed.contains('expect(1,1)') ||
        squashed.contains('expect(true)')) {
      return 'يحوي تأكيداً شكلياً (expect(true, isTrue))';
    }
    if (!RegExp(r'\bexpect(Later)?\s*\(').hasMatch(content)) {
      return 'لا يحوي أي expect';
    }
    final importsProject = (packageName != null &&
            content.contains("package:$packageName/")) ||
        RegExp(r'''import\s+['"](?:\.\./)+lib/''').hasMatch(content) ||
        RegExp(r'''import\s+['"]\.\./''').hasMatch(content);
    if (!importsProject) {
      return 'لا يستورد أي ملف من المشروع فلا يقيس تغييره';
    }
    return null;
  }

  /// اسم الحزمة من pubspec.yaml (name:) أو null.
  static String? packageName(String pubspec) {
    final m = RegExp(r'^name:\s*([A-Za-z0-9_]+)\s*$', multiLine: true)
        .firstMatch(pubspec);
    return m?.group(1);
  }

  /// تصريحات سابقة فُقدت: (ملف ← أسماء) من مقارنة أصول اللقطة بالمحتوى الحالي،
  /// مع استثناء ما أُعيد تعريفه في أي ملف تغيّر في الدورة.
  static Map<String, Set<String>> lostDeclarations(
      Map<String, String> before, Map<String, String> afterAll) {
    final nowDeclared = <String>{};
    for (final t in afterAll.values) {
      nowDeclared.addAll(NasiyahChangeParser.declaredNames(t));
    }
    final lost = <String, Set<String>>{};
    for (final e in before.entries) {
      final after = afterAll[e.key] ?? '';
      final dropped =
          NasiyahChangeParser.droppedDeclarations(e.value, after)
              .difference(nowDeclared);
      if (dropped.isNotEmpty) lost[e.key] = dropped;
    }
    return lost;
  }
}

class NasiyahDeveloper {
  NasiyahDeveloper({
    required this.workspaces,
    required this.analyzer,
    this.generator = const LocalRuleChangeGenerator(),
    this.testRunner = const FlutterTestRunner(),
    DateTime Function()? clock,
    this.limits = const NasiyahDevelopLimits(),
    this.cancel,
    this.onStatus,
  }) : _clock = clock ?? DateTime.now;

  final NasiyahWorkspaceManager workspaces;
  final NasiyahImportAnalyzer analyzer;
  final NasiyahChangeGenerator generator;
  final NasiyahTestRunner testRunner;
  final DateTime Function() _clock;
  final NasiyahDevelopLimits limits;
  final NasiyahCancelToken? cancel;
  final void Function(NasiyahDevelopStatus)? onStatus;

  static final String _sep = Platform.pathSeparator;
  static const String outputsFolder = 'outputs';

  /// ينفّذ دورة التطوير على نسخة عمل موجودة [ws]. لا يرمي.
  Future<NasiyahLoadOutcome> develop(
      NasiyahWorkspace ws, String importedName,
      void Function(NasiyahProgress) onProgress) async {
    final lim = limits.clamped();
    final run = _Run(ws, importedName, lim, _clock, onProgress, onStatus);
    try {
      return await _develop(run);
    } catch (e) {
      return NasiyahLoadOutcome(NasiyahLoadStatus.failed,
          'خطأ غير متوقع: ${redactSecrets(e.toString())}',
          tag: ws.id);
    }
  }

  Future<NasiyahLoadOutcome> _develop(_Run run) async {
    final ws = run.ws;
    final st = run.status;
    final lim = run.limits;
    final model = generator is NasiyahModelChangeGenerator
        ? generator as NasiyahModelChangeGenerator
        : null;
    run.startRequests = model?.requestsSent ?? 0;

    // ---------------------------------------------------------- A الاستقبال
    run.report('A — الاستقبال', 0.03, detail: 'جارٍ التحقق من نسخة العمل…');
    final insp = await workspaces.inspect(ws.id);
    if (!insp.usable) {
      return NasiyahLoadOutcome(NasiyahLoadStatus.failed,
          'نسخة العمل غير صالحة: ${insp.reason}',
          tag: ws.id);
    }
    st.project = '${run.importedName} (${ws.baseline.length} ملفاً، خط أساس مسجَّل)';
    if (model != null) {
      final cfg = await model.availabilityError();
      st.connection = cfg == null ? 'مهيّأ — ${model.label}' : 'غير مهيّأ ($cfg)';
    } else if (!generatorProvidesLogicalDevelopment(generator)) {
      st.connection = 'غير متصل — التطوير المنطقي غير متاح';
    } else {
      st.connection = 'مولّد مخصّص';
    }

    // ------------------------------------------------------------ B التحليل
    run.report('B — التحليل', 0.08, detail: 'جارٍ تحليل المشروع واكتشاف النواقص…');
    var analysis = await analyzer.analyze(ws.id,
        evidenceRef: 'develop:${ws.id}:0',
        expectPristine: ws.changedFiles.isEmpty);
    if (analysis.failed) {
      return NasiyahLoadOutcome(NasiyahLoadStatus.failed,
          'تعذّر التحليل: ${analysis.failure!}',
          tag: ws.id);
    }
    // فشل اكتشاف النواقص ليس «لا نقص»: نفصل الحالتين صراحةً.
    final gapReport = analysis.gaps;
    if (gapReport == null) {
      return NasiyahLoadOutcome(
          NasiyahLoadStatus.failed,
          'تعذّر اكتشاف النواقص في «${run.importedName}» (فشل التحليل، وليس غياب '
          'النواقص). لم يُعدَّل شيء ولم يُنشأ ZIP.'
          '${_notesText(analysis.notes)}',
          tag: ws.id);
    }
    final initialGaps = gapReport.gaps;
    run.initialGaps = initialGaps;
    run.initialGapIds = {for (final g in initialGaps) g.id};
    st.remainingGaps = initialGaps.length;
    run.analysisLines
      ..add('الملفات في خط الأساس: ${ws.baseline.length}')
      ..add(analysis.codeHealth?.summaryAr() ??
          'فحص الكود غير مفعَّل في هذا التشغيل (نواقص الكتالوج فقط).')
      ..add('نواقص مكتشفة: ${initialGaps.length} '
          '(من الكتالوج: ${initialGaps.where((g) => !g.id.startsWith('code:')).length}'
          '، من فحص الكود: ${initialGaps.where((g) => g.id.startsWith('code:')).length})');
    run.report('B — اكتشاف النواقص', 0.12,
        detail: 'اكتُشف ${initialGaps.length} نقصاً', stage: 'gaps');
    if (initialGaps.isEmpty) {
      return NasiyahLoadOutcome(
          NasiyahLoadStatus.noDevelopment,
          'لا نواقص مكتشفة في «${run.importedName}» بعد تحليل كامل للكتالوج '
          'وفحص الكود؛ لم يُعدَّل شيء ولم يُنشأ ZIP.'
          '${_notesText(analysis.notes)}',
          tag: ws.id);
    }

    // لا نموذج حقيقي ← تشخيص فقط (لا ادعاء تطوير).
    if (!generatorProvidesLogicalDevelopment(generator)) {
      return _diagnosticOutcome(run, analysis,
          LocalRuleChangeGenerator.unavailableMessage);
    }
    if (model != null) {
      final cfg = await model.availabilityError();
      if (cfg != null) {
        return _diagnosticOutcome(run, analysis,
            'التطوير المنطقي الحقيقي غير متاح: إعداد النموذج ناقص ($cfg).');
      }
    }

    // ------------------------------------------------ حلقة النواقص المتتابعة
    String? stopReason;
    while (true) {
      final over = run.overBudget(model);
      if (over != null) {
        stopReason = over;
        break;
      }
      if (run.accepted >= lim.maxChanges) {
        stopReason = 'بلغ حد التغييرات المقبولة (${lim.maxChanges}).';
        break;
      }
      final candidates = _prioritize(
          analysis.gaps?.gaps ?? const <CapabilityGap>[], run.blocked);
      st.remainingGaps = candidates.length;
      if (candidates.isEmpty) {
        stopReason = 'لا نواقص أخرى مناسبة للتطوير.';
        break;
      }
      final gap = candidates.first;
      final rec = NasiyahCycleRecord(gap.id, gap.title, gap.priority.name);
      run.cycles.add(rec);
      run.blocked.add(gap.id); // لا يُعاد اختياره في هذا التشغيل أياً كانت النتيجة
      final stop = await _cycle(run, analysis, gap, rec, model);
      if (stop != null) {
        stopReason = stop;
        break;
      }
      if (rec.closed) {
        run.accepted++;
        run.closedIds.add(gap.id);
        // ----------------------------------------------- H إعادة التحليل
        run.report('H — إعادة التحليل', 0.85,
            detail: 'جارٍ إعادة تحليل المشروع بعد النقص ${gap.id}…');
        analysis = await analyzer.analyze(ws.id,
            evidenceRef: 'develop:${ws.id}:${run.accepted}',
            expectPristine: false);
        if (analysis.failed) {
          stopReason = 'تعذّرت إعادة التحليل: ${analysis.failure}';
          break;
        }
      } else {
        // الدورة استُرجعت؛ التحليل الحالي ما زال صحيحاً (المشروع كما كان).
        // التحقق من أن الاسترجاع أعاد التحليل نفسه لا يلزم؛ بصمات متحقَّقة.
      }
    }

    // ------------------------------------------------------------- I الإنهاء
    return _finish(run, analysis, stopReason);
  }

  // ----------------------------------------------------------------- الدورة

  /// يعيد null للاستمرار، أو نص سبب إيقاف التشغيل كله.
  Future<String?> _cycle(_Run run, NasiyahImportAnalysis analysis,
      CapabilityGap gap, NasiyahCycleRecord rec,
      NasiyahModelChangeGenerator? model) async {
    final ws = run.ws;
    final st = run.status;
    final lim = run.limits;
    final editor = NasiyahCodeEditor(workspaces);
    final snapshot = NasiyahEditSnapshot();
    final callsBefore = run.modelCalls;
    st.gap = '${gap.id} — ${gap.title}';
    st.files = const [];
    st.tests = 'لم تُشغَّل';
    st.repairAttempt = 0;
    st.repairMax = lim.maxRepairAttempts;
    st.verification = 'قيد التنفيذ';

    // -------------------------------------------------------- C التخطيط
    run.report('C — التخطيط', 0.15, detail: 'تحديد الهدف والملفات والاختبارات والمخاطر…');
    final cur = await workspaces.inspect(ws.id);
    if (!cur.usable || cur.workspace == null) {
      rec.status = 'متوقفة';
      rec.reason = 'نسخة العمل غير صالحة: ${cur.reason}';
      return 'نسخة العمل غير صالحة: ${cur.reason}';
    }
    final curWs = cur.workspace!;
    final context = await _collectContext(curWs, analysis.appRootRelative, gap, lim);
    final relatedTests = _relatedTests(curWs, analysis.appRootRelative, context);
    final pubspecText = context['${_base(analysis.appRootRelative)}pubspec.yaml'] ?? '';
    final package = NasiyahEvidence.packageName(pubspecText);
    final request = NasiyahChangeRequest(
      workspaceId: ws.id,
      projectDescription: _describeProject(run, pubspecText, curWs),
      problemId: gap.id,
      problemTitle: gap.title,
      problemImportance: gap.importance,
      goal: 'أغلق النقص ${gap.id} («${gap.title}») بكود حقيقي، وأضف اختباراً '
          'جديداً غير شكلي يقيس هذا التغيير ويفشل قبله ويجتاز بعده، دون حذف أي '
          'وظيفة قائمة.',
      appRootRelative: analysis.appRootRelative,
      constraints: _constraints(gap),
      successCriteria: [
        'يغيب النقص ${gap.id} من التحليل اللاحق للمشروع.',
        'يوجد ملف اختبار جديد يستورد كود المشروع ويحوي expect حقيقياً وينجح عند التشغيل.',
        'لا تُحذف أو تُعاد تسمية أي دالة أو صنف قائم، ولا يظهر نقص جديد.',
        'كل المسارات نسبية داخل المشروع، بلا ملفات محمية.',
      ],
      contextFiles: context,
      relatedTests: relatedTests,
      evidence: [
        for (final ev in gap.evidence)
          '${ev.source}/${ev.reference}: ${_shorten(ev.detail, 300)}'
      ],
    );
    rec.plan
      ..add('الهدف: إغلاق ${gap.id} — ${gap.title}')
      ..add('الملفات المرسلة للنموذج: ${context.length} (حد ${lim.maxContextFiles})')
      ..add('اختبارات ذات صلة: ${relatedTests.isEmpty ? 'لا شيء' : relatedTests.join('، ')}')
      ..add('المخاطر: أولوية ${gap.priority.name}؛ تغيير يمسّ ملفات حقيقية داخل نسخة معزولة، '
          'ويُسترجع كله إن لم يثبت الإغلاق')
      ..add('شرط النجاح: اختبار جديد ناجح + غياب النقص + عدم فقدان قدرة أو تصريح');

    // -------------------------------------------------------- D التوليد
    var edits = <CodeEdit>[];
    String rationale = '';
    String? previousError;
    var generated = false;
    final attemptsMax = 1 + (model == null ? 0 : lim.maxGenerationRetries);
    for (var g = 1; g <= attemptsMax; g++) {
      final over = run.overBudget(model);
      if (over != null) {
        rec.status = 'متوقفة';
        rec.reason = over;
        return over;
      }
      run.report('D — التوليد', 0.25,
          detail: g == 1
              ? 'إرسال السياق إلى النموذج…'
              : 'إعادة التوليد ($g/$attemptsMax) بعد رفض التغيير السابق…');
      run.modelCalls++;
      final NasiyahGenerationOutcome gen;
      if (model != null) {
        gen = await model.generateFor(
            previousError == null ? request : request.withPreviousError(previousError),
            cancel: cancel);
      } else {
        gen = await generator.generate(
          workspaceId: ws.id,
          problemId: gap.id,
          problemTitle: gap.title,
          problemImportance: gap.importance,
          appRootRelative: analysis.appRootRelative,
          constraints: request.constraints,
          contextFiles: context,
        );
      }
      if (!gen.ok) {
        if (gen.failure != null) {
          // فشل اتصال/نموذج (لا فشل تحقق): لا جدوى من متابعة النواقص الأخرى.
          rec.status = 'فشل التوليد';
          rec.reason = gen.error;
          return 'النموذج غير متاح أثناء التوليد: ${gen.error}';
        }
        previousError = gen.error;
        rec.plan.add('رُفض ردّ النموذج (محاولة $g): ${_shorten(gen.error ?? '', 300)}');
        continue;
      }
      // التحقق من الصلاحية على نسخة العمل الفعلية + اختبار غير شكلي موجود.
      final checked = await _validateGenerated(editor, ws.id, gen.edits, package);
      if (checked != null) {
        previousError = checked;
        rec.plan.add('رُفض التغيير (محاولة $g): ${_shorten(checked, 300)}');
        continue;
      }
      edits = List<CodeEdit>.of(gen.edits);
      rationale = gen.rationale;
      generated = true;
      break;
    }
    rec.modelCalls = run.modelCalls - callsBefore;
    if (!generated) {
      rec.status = 'لم يُولَّد تغيير صالح';
      rec.reason = previousError ?? 'لا ردّ صالح من النموذج';
      return null; // نقص فاشل؛ ننتقل للنقص التالي (لا تعديل لُمس).
    }
    rec.rationale = rationale;

    // -------------------------------------------------------- E التطبيق
    run.report('E — التطبيق', 0.4, detail: 'تطبيق ${edits.length} تعديل داخل مساحة العمل…');
    st.files = [for (final e in edits) e.path];
    final applied = await editor.apply(ws.id, edits);
    if (!applied.ok) {
      rec.status = 'فشل التطبيق';
      rec.reason = applied.error;
      rec.rolledBack = applied.rolledBack;
      rec.rollbackVerified = applied.rollbackVerified;
      if (applied.rolledBack && !applied.rollbackVerified) {
        return 'تعذّر التحقق من التراجع بعد فشل التطبيق؛ توقّف التطوير حفاظاً على سلامة المشروع.';
      }
      return null;
    }
    if (applied.snapshot != null) snapshot.merge(applied.snapshot!);
    for (final e in edits) {
      final lines = '\n'.allMatches(e.newText).length + 1;
      rec.editLog.add(e.kind == CodeEditKind.create
          ? 'إنشاء `${e.path}` ($lines سطراً)'
          : 'تعديل `${e.path}` (استبدال مقطع بـ $lines سطراً)');
    }

    // ------------------------------------------- F التحقق + G الإصلاح
    var testPaths = _testPathsFor(edits, relatedTests);
    NasiyahTestRun? lastRun;
    var repairAttempt = 0;
    int? prevFailed;
    var abortRepair = false;
    while (true) {
      run.report('F — الاختبار', 0.55, detail: 'تشغيل الاختبارات…', stage: 'test');
      st.tests = 'قيد التشغيل…';
      lastRun = await testRunner.run(ws: (await _fresh(ws.id)) ?? curWs, testPaths: testPaths);
      rec.testRun = lastRun;
      final kind = classifyTestFailure(lastRun);
      st.tests = describeTestFailureKind(kind);
      if (lastRun.passed) break;
      if (!lastRun.executed) {
        break; // لا إصلاح لاختبار لم يُنفَّذ؛ الإغلاق مستحيل بلا تنفيذ.
      }
      if (abortRepair ||
          repairAttempt >= lim.maxRepairAttempts ||
          model == null ||
          kind == NasiyahTestFailureKind.timeout ||
          kind == NasiyahTestFailureKind.noTests) {
        break;
      }
      final over = run.overBudget(model);
      if (over != null) {
        rec.plan.add('توقف الإصلاح: $over');
        break;
      }
      repairAttempt++;
      st.repairAttempt = repairAttempt;
      run.report('G — الإصلاح', 0.65,
          detail: 'محاولة إصلاح $repairAttempt/${lim.maxRepairAttempts} (${describeTestFailureKind(kind)})');
      final failed = lastRun.failedCount;
      if (prevFailed != null && failed != null && failed > prevFailed) {
        rec.repairs.add(NasiyahRepairRecord(
            attempt: repairAttempt,
            failureKind: describeTestFailureKind(kind),
            summary: 'زاد عدد الاختبارات الفاشلة من $prevFailed إلى $failed',
            applied: false,
            outcome: 'تراجع غير مقبول؛ أُوقف الإصلاح'));
        break;
      }
      prevFailed = failed ?? prevFailed;
      final touched = {...snapshot.originals.keys, ...snapshot.created};
      final repairFiles = await _filesForRepair(ws.id, touched, lastRun.output, lim);
      run.modelCalls++;
      final fix = await model.repair(
          NasiyahRepairRequest(
            base: request,
            attempt: repairAttempt,
            maxAttempts: lim.maxRepairAttempts,
            failureKind: describeTestFailureKind(kind),
            failureOutput: lastRun.output,
            currentFiles: repairFiles,
            previousRationale: rationale,
          ),
          cancel: cancel);
      rec.modelCalls = run.modelCalls - callsBefore;
      if (!fix.ok) {
        rec.repairs.add(NasiyahRepairRecord(
            attempt: repairAttempt,
            failureKind: describeTestFailureKind(kind),
            summary: _shorten(fix.error ?? '', 300),
            applied: false,
            outcome: 'لم يُستلم إصلاح صالح'));
        if (fix.failure != null) break; // النموذج غير متاح
        continue;
      }
      final unrelated = [
        for (final e in fix.edits)
          if (!_relatedToFailure(e.path, touched, lastRun.output)) e.path
      ];
      if (unrelated.isNotEmpty) {
        rec.repairs.add(NasiyahRepairRecord(
            attempt: repairAttempt,
            failureKind: describeTestFailureKind(kind),
            summary: 'تعديلات غير مرتبطة بالخطأ: ${unrelated.join('، ')}',
            applied: false,
            outcome: 'رُفض الإصلاح'));
        continue;
      }
      final fixCheck = await _validateGenerated(editor, ws.id, fix.edits, package,
          requireNewTest: false);
      if (fixCheck != null) {
        rec.repairs.add(NasiyahRepairRecord(
            attempt: repairAttempt,
            failureKind: describeTestFailureKind(kind),
            summary: _shorten(fixCheck, 300),
            applied: false,
            outcome: 'رُفض الإصلاح'));
        continue;
      }
      final fixApplied = await editor.apply(ws.id, fix.edits);
      if (!fixApplied.ok) {
        rec.repairs.add(NasiyahRepairRecord(
            attempt: repairAttempt,
            failureKind: describeTestFailureKind(kind),
            summary: _shorten(fixApplied.error ?? '', 300),
            applied: false,
            outcome: fixApplied.rolledBack
                ? 'فشل التطبيق (استُرجع، تحقق=${fixApplied.rollbackVerified})'
                : 'فشل التحقق قبل التطبيق'));
        if (fixApplied.rolledBack && !fixApplied.rollbackVerified) abortRepair = true;
        continue;
      }
      if (fixApplied.snapshot != null) snapshot.merge(fixApplied.snapshot!);
      edits = [...edits, ...fix.edits];
      for (final e in fix.edits) {
        rec.editLog.add('إصلاح: ${e.kind == CodeEditKind.create ? 'إنشاء' : 'تعديل'} `${e.path}`');
      }
      rationale = fix.rationale;
      testPaths = _testPathsFor(edits, relatedTests);
      st.files = {...st.files, for (final e in fix.edits) e.path}.toList();
      rec.repairs.add(NasiyahRepairRecord(
          attempt: repairAttempt,
          failureKind: describeTestFailureKind(kind),
          summary: _shorten(fix.rationale, 300),
          applied: true,
          outcome: 'طُبّق؛ إعادة تشغيل الاختبارات'));
    }
    rec.testRun = lastRun;
    rec.filesChanged = snapshot.originals.keys.toList()..sort();
    rec.filesCreated = List<String>.of(snapshot.created)..sort();

    // ------------------------------------------------ إثبات الإغلاق
    run.report('F — التحقق', 0.75,
        detail: 'جمع أدلة إغلاق النقص ${gap.id}…', stage: 'verify');
    final evidence = await _closureEvidence(
        run, analysis, gap, snapshot, rec, edits, package, lastRun);
    rec.evidence
      ..clear()
      ..addAll(evidence.gates);
    final allPassed = evidence.gates.every((g) => g.passed);
    if (allPassed) {
      rec.closed = true;
      rec.status = 'أُغلق بدليل';
      st.verification = 'أُغلق ${gap.id} بدليل كامل';
      run.acceptedTouched.addAll({...snapshot.originals.keys, ...snapshot.created});
      return null;
    }

    // لم يُغلق: تراجع كامل متحقَّق منه.
    final failedGates = evidence.gates.where((g) => !g.passed).map((g) => g.name).join('؛ ');
    rec.status = 'لم يُغلق — استُرجعت التغييرات';
    rec.reason = failedGates;
    st.verification = 'لم يُغلق ${gap.id}: $failedGates';
    run.report('I — إنهاء الدورة', 0.8, detail: 'تراجع عن تغييرات النقص ${gap.id}…');
    final rb = await editor.rollbackSnapshot(ws.id, snapshot);
    rec.rolledBack = true;
    rec.rollbackVerified = rb.ok;
    if (!rb.ok) {
      rec.plan.add('مشاكل التراجع: ${rb.problems.join('؛ ')}');
      return 'تعذّر التحقق من نجاح التراجع (${rb.problems.join('؛ ')})؛ توقّف التطوير.';
    }
    return null;
  }

  // --------------------------------------------------------------- الأدلة

  Future<_Evidence> _closureEvidence(
      _Run run,
      NasiyahImportAnalysis before,
      CapabilityGap gap,
      NasiyahEditSnapshot snapshot,
      NasiyahCycleRecord rec,
      List<CodeEdit> edits,
      String? package,
      NasiyahTestRun? testRun) async {
    final ws = run.ws;
    final gates = <NasiyahDevelopmentGate>[];

    final after = await workspaces.inspect(ws.id);
    gates.add(NasiyahDevelopmentGate('سلامة نسخة العمل بعد التعديل', after.usable,
        after.usable ? 'بصمات كل الملفات مطابقة' : after.reason));
    if (!after.usable || after.workspace == null) return _Evidence(gates);
    final dev = after.workspace!;

    // حماية الأصل
    final declared = {...run.acceptedTouched, ...snapshot.originals.keys, ...snapshot.created};
    gates.addAll(_originGates(ws, dev, declared));

    // الاختبار: جديد، غير شكلي، نُفِّذ، نجح.
    final newTests = [
      for (final e in edits)
        if (e.kind == CodeEditKind.create &&
            NasiyahCodeEditor.isTestPath(e.path) &&
            e.path.endsWith('_test.dart'))
          e.path
    ];
    gates.add(NasiyahDevelopmentGate(
        'يوجد اختبار جديد مرتبط بالنقص',
        newTests.isNotEmpty,
        newTests.isEmpty ? 'لم يُنشأ أي اختبار جديد' : newTests.join('، ')));
    final shallow = <String>[];
    for (final t in newTests) {
      final text = NasiyahCodeEditor.readWorkspaceText(dev, t) ?? '';
      final why = NasiyahEvidence.shallowTestReason(text, package);
      if (why != null) shallow.add('$t ($why)');
    }
    gates.add(NasiyahDevelopmentGate('الاختبار الجديد غير شكلي', shallow.isEmpty,
        shallow.isEmpty ? 'يستورد كود المشروع ويحوي expect حقيقياً' : shallow.join('؛ ')));
    final executed = testRun != null && testRun.executed;
    // أدوات الاختبار غير متوفرة أصلاً (لا SDK): لا رفض أمر ولا مهلة.
    final toolsUnavailable = testRun != null &&
        !testRun.executed &&
        testRun.refusal == null &&
        !testRun.timedOut;
    final staticFallback = toolsUnavailable && run.limits.allowUnexecutedTests;
    if (staticFallback) {
      rec.testsExecuted = false;
      run.unexecutedTests = true;
      gates.add(NasiyahDevelopmentGate(
          'أدوات الاختبار لم تتوفر — الاختبارات لم تُنفَّذ (لا ادعاء نجاح)',
          true,
          'لا Flutter/Dart SDK في هذه البيئة: ${_shorten(testRun!.output, 160)}؛ '
              'استُبدل بالتحقق الساكن أدناه، والاختبار الجديد جاهز لتشغيله في بيئة تطوير'));
      final dev0 = dev;
      final base0 = _base(before.appRootRelative);
      final pubText = NasiyahCodeEditor.readWorkspaceText(dev0, '${base0}pubspec.yaml') ?? '';
      final problems = <String>[];
      for (final path in {...snapshot.originals.keys, ...snapshot.created}) {
        if (!path.endsWith('.dart')) continue;
        final text = NasiyahCodeEditor.readWorkspaceText(dev0, path);
        if (text == null) {
          problems.add('$path: تعذّرت قراءة الملف بعد التعديل');
          continue;
        }
        problems.addAll(const NasiyahStaticVerifier().problemsFor(path, text,
            appRootRelative: before.appRootRelative,
            exists: (rel) => dev0.current.containsKey('$base0$rel'),
            pubspec: pubText));
      }
      gates.add(NasiyahDevelopmentGate(
          'التحقق الساكن لملفات Dart المتغيّرة (أقواس، استيراد، حزم)',
          problems.isEmpty,
          problems.isEmpty
              ? 'لا مشاكل بنيوية في الملفات المتغيّرة'
              : problems.take(6).join('؛ ')));
    } else {
      gates.add(NasiyahDevelopmentGate(
          'الاختبارات نُفِّذت فعلاً',
          executed,
          executed
              ? 'الأمر: ${testRun!.command}'
              : 'لم تُنفَّذ (${testRun == null ? 'لم تُشغَّل' : _shorten(testRun.output, 160)}) — لا يُعدّ ذلك نجاحاً'));
      final passed = testRun != null && testRun.passed;
      gates.add(NasiyahDevelopmentGate(
          'الاختبارات نجحت',
          passed,
          passed
              ? 'exit=0${testRun!.passedCount == null ? '' : '، ناجح=${testRun.passedCount}'}'
              : (testRun == null
                  ? 'لا نتيجة'
                  : 'التصنيف: ${describeTestFailureKind(classifyTestFailure(testRun))}')));
    }

    // عدم حذف تصريحات سابقة
    final beforeTexts = <String, String>{};
    for (final entry in snapshot.originals.entries) {
      beforeTexts[entry.key] = utf8.decode(entry.value, allowMalformed: true);
    }
    final afterTexts = <String, String>{};
    for (final path in {...snapshot.originals.keys, ...snapshot.created}) {
      final t = NasiyahCodeEditor.readWorkspaceText(dev, path);
      if (t != null) afterTexts[path] = t;
    }
    final lost = NasiyahEvidence.lostDeclarations(beforeTexts, afterTexts);
    gates.add(NasiyahDevelopmentGate(
        'لم تُحذف وظائف أو أصناف سابقة',
        lost.isEmpty,
        lost.isEmpty
            ? 'كل تصريحات الملفات المعدلة باقية'
            : lost.entries.map((e) => '${e.key}: ${e.value.join('، ')}').join('؛ ')));

    // التحليل اللاحق
    final post = await analyzer.analyze(ws.id,
        evidenceRef: 'develop:${ws.id}:verify:${gap.id}', expectPristine: false);
    final postGaps = post.gaps;
    final postInv = post.inventory;
    if (post.failed || postGaps == null) {
      gates.add(NasiyahDevelopmentGate('التحليل اللاحق اكتمل', false,
          post.failed ? post.failure! : 'لم يكتمل اكتشاف النواقص'));
      return _Evidence(gates);
    }
    final preIds = {for (final g in before.gaps?.gaps ?? const <CapabilityGap>[]) g.id};
    final postIds = {for (final g in postGaps.gaps) g.id};
    final sync = post.evolutionSync;
    final absent = !postIds.contains(gap.id);
    final syncOk = sync == null || sync.resolved.contains(gap.id);
    gates.add(NasiyahDevelopmentGate(
        'النقص ${gap.id} غاب من التحليل اللاحق',
        absent && syncOk,
        absent
            ? (syncOk ? 'أُغلق بدليل تحليل لاحق' : 'غاب لكن طابور التطور لم يسجّل الإغلاق')
            : 'ما زال ظاهراً بعد التعديل'));
    final newGaps = postIds.difference(preIds);
    gates.add(NasiyahDevelopmentGate('لم يظهر نقص جديد', newGaps.isEmpty,
        newGaps.isEmpty ? 'لا نواقص جديدة' : 'ظهر: ${newGaps.join('، ')}'));
    if (postInv == null || before.inventory == null) {
      gates.add(const NasiyahDevelopmentGate('لا قدرة كانت موجودة فُقدت', true,
          'لا جرد قدرات (inventory_spec.json) في هذا المشروع؛ اعتُمد فحص الكود '
              'وبقاء التصريحات بدلاً منه'));
    } else {
      final presentBefore = {for (final f in before.inventory!.existing) f.id};
      final presentAfter = {for (final f in postInv.existing) f.id};
      final lostCaps = presentBefore.difference(presentAfter);
      gates.add(NasiyahDevelopmentGate('لا قدرة كانت موجودة فُقدت', lostCaps.isEmpty,
          lostCaps.isEmpty
              ? '${presentBefore.length} قدرة بقيت موجودة'
              : 'فُقدت: ${lostCaps.join('، ')}'));
    }
    return _Evidence(gates);
  }

  List<NasiyahDevelopmentGate> _originGates(
      NasiyahWorkspace before, NasiyahWorkspace after, Set<String> declared) {
    final baselineSame = after.baseline.length == before.baseline.length &&
        before.baseline.entries.every((e) => after.baseline[e.key] == e.value) &&
        after.sourceFingerprint == before.sourceFingerprint;
    final changed = after.changedFiles;
    final undeclared = [for (final c in changed) if (!declared.contains(c)) c];
    return [
      NasiyahDevelopmentGate(
          'الأصل المسجَّل لم يتغير (البصمة والملفات الأساسية)',
          baselineSame,
          baselineSame
              ? '${before.baseline.length} ملفاً بصمتها كما استُوردت'
              : 'سجل الأصل لا يطابق ما استُورد'),
      NasiyahDevelopmentGate(
          'المتغيّر هو ما أعلنته الدورة فقط',
          undeclared.isEmpty,
          undeclared.isEmpty
              ? (changed.isEmpty ? 'لا تغييرات' : changed.join('، '))
              : 'تغيّر خارج الإعلان: ${undeclared.join('، ')}'),
    ];
  }

  // ------------------------------------------------------------ مساعدات

  Future<NasiyahWorkspace?> _fresh(String id) async {
    final i = await workspaces.inspect(id);
    return i.usable ? i.workspace : null;
  }

  /// يتحقق من تغييرات مولَّدة على نسخة العمل الفعلية. يعيد سبب الرفض أو null.
  Future<String?> _validateGenerated(NasiyahCodeEditor editor, String wsId,
      List<CodeEdit> edits, String? package,
      {bool requireNewTest = true}) async {
    if (edits.isEmpty) return 'لا تعديلات';
    final plan = await editor.plan(wsId, edits);
    if (!plan.ok) {
      return plan.issues.map((i) => 'تعديل ${i.editIndex}: ${i.message}').join('؛ ');
    }
    final newTests = [
      for (final e in edits)
        if (e.kind == CodeEditKind.create &&
            NasiyahCodeEditor.isTestPath(e.path) &&
            e.path.endsWith('_test.dart'))
          e
    ];
    if (requireNewTest) {
      if (newTests.isEmpty) {
        return 'لا اختبار جديد: أضف ملف اختبار جديداً (…_test.dart تحت test/) '
            'يقيس التغيير';
      }
      for (final t in newTests) {
        final why = NasiyahEvidence.shallowTestReason(t.newText, package);
        if (why != null) return 'اختبار شكلي مرفوض (${t.path}): $why';
      }
    } else {
      for (final t in newTests) {
        final why = NasiyahEvidence.shallowTestReason(t.newText, package);
        if (why != null) return 'اختبار شكلي مرفوض (${t.path}): $why';
      }
    }
    return null;
  }

  List<String> _testPathsFor(List<CodeEdit> edits, List<String> related) {
    final out = <String>[];
    for (final e in edits) {
      if (e.kind == CodeEditKind.create &&
          NasiyahCodeEditor.isTestPath(e.path) &&
          e.path.endsWith('_test.dart') &&
          !out.contains(e.path)) {
        out.add(e.path);
      }
    }
    for (final r in related) {
      if (r.endsWith('_test.dart') && !out.contains(r)) out.add(r);
    }
    return out;
  }

  bool _relatedToFailure(String path, Set<String> touched, String output) {
    if (touched.contains(path)) return true;
    final name = path.split('/').last;
    return name.isNotEmpty && output.contains(name);
  }

  Future<Map<String, String>> _filesForRepair(String wsId, Set<String> touched,
      String failureOutput, NasiyahDevelopLimits lim) async {
    final cur = await _fresh(wsId);
    final out = <String, String>{};
    if (cur == null) return out;
    var total = 0;
    final wanted = <String>{...touched};
    for (final key in cur.current.keys) {
      final name = key.split('/').last;
      if (name.endsWith('.dart') && failureOutput.contains(name)) wanted.add(key);
    }
    for (final path in wanted) {
      if (out.length >= lim.maxContextFiles) break;
      final t = NasiyahCodeEditor.readWorkspaceText(cur, path);
      if (t == null) continue;
      final bytes = utf8.encode(t).length;
      if (total + bytes > lim.maxContextBytes) continue;
      out[path] = t;
      total += bytes;
    }
    return out;
  }

  /// ترتيب النواقص: الأولوية، ثم الدليل التاريخي المباشر، ثم المعرّف (ثابت).
  List<CapabilityGap> _prioritize(List<CapabilityGap> gaps, Set<String> blocked) {
    int rank(CapabilityGapPriority p) {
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

    final list = [for (final g in gaps) if (!blocked.contains(g.id)) g];
    list.sort((a, b) {
      final r = rank(a.priority).compareTo(rank(b.priority));
      if (r != 0) return r;
      final ea = a.hasDirectHistoricalEvidence ? 0 : 1;
      final eb = b.hasDirectHistoricalEvidence ? 0 : 1;
      if (ea != eb) return ea.compareTo(eb);
      return a.id.compareTo(b.id);
    });
    return list;
  }

  static String _base(String appRootRelative) =>
      appRootRelative == '.' ? '' : '$appRootRelative/';

  List<String> _relatedTests(NasiyahWorkspace ws, String appRootRelative,
      Map<String, String> context) {
    final out = <String>[];
    final testFiles = [
      for (final k in ws.current.keys)
        if (k.endsWith('_test.dart')) k
    ]..sort();
    final stems = {
      for (final k in context.keys)
        if (k.endsWith('.dart') && !NasiyahCodeEditor.isTestPath(k))
          k.split('/').last.replaceAll('.dart', '')
    };
    for (final t in testFiles) {
      final name = t.split('/').last.replaceAll('_test.dart', '');
      if (stems.contains(name) && out.length < 8) out.add(t);
    }
    return out;
  }

  String _describeProject(_Run run, String pubspec, NasiyahWorkspace ws) {
    final name = NasiyahEvidence.packageName(pubspec) ?? run.importedName;
    final d = RegExp(r'^description:\s*(.+)$', multiLine: true)
        .firstMatch(pubspec)
        ?.group(1)
        ?.trim();
    return 'مشروع «$name»${d == null ? '' : ' — $d'}؛ ${ws.baseline.length} ملفاً في خط الأساس، '
        'والعمل داخل نسخة معزولة منه.';
  }

  Future<Map<String, String>> _collectContext(NasiyahWorkspace ws,
      String appRootRelative, CapabilityGap gap, NasiyahDevelopLimits lim) async {
    final result = <String, String>{};
    var total = 0;
    final base = _base(appRootRelative);
    final candidates = <String>[];

    void add(String rel) {
      if (!candidates.contains(rel)) candidates.add(rel);
    }

    add('${base}pubspec.yaml');
    for (final ev in gap.evidence) {
      for (final token in ev.detail.split(RegExp(r'[\s,;]+'))) {
        final cleaned = token.trim();
        if (cleaned.isEmpty) continue;
        if (cleaned.startsWith('lib/') ||
            cleaned.startsWith('android_app/') ||
            cleaned.startsWith('test/') ||
            cleaned.endsWith('.dart') ||
            cleaned.endsWith('.yaml')) {
          add(cleaned.startsWith(base) || base.isEmpty ? cleaned : '$base$cleaned');
          add(cleaned);
        }
      }
    }
    final libPrefix = '${base}lib/';
    final libFiles = [
      for (final k in ws.current.keys)
        if (k.startsWith(libPrefix) && k.endsWith('.dart')) k
    ]..sort();
    for (final f in libFiles) {
      add(f);
    }
    for (final rel in candidates) {
      if (result.length >= lim.maxContextFiles) break;
      if (NasiyahCodeEditor.pathError(rel) != null) continue;
      if (NasiyahCodeEditor.protectedReason(rel) != null) continue;
      final text = NasiyahCodeEditor.readWorkspaceText(ws, rel);
      if (text == null) continue;
      final bytes = utf8.encode(text).length;
      if (total + bytes > lim.maxContextBytes) continue;
      result[rel] = text;
      total += bytes;
    }
    return result;
  }

  List<String> _constraints(CapabilityGap gap) => [
        'لا تعدّل المشروع الأصلي؛ التعديل داخل مساحة العمل المعزولة فقط.',
        'لا تحذف أو تعدّل أي ملف قائم خارج التعديلات اللازمة للنقص.',
        'لا تحذف أو تعيد تسمية أي دالة أو صنف قائم.',
        'المسارات نسبية وآمنة (بلا .. ولا مطلقة) وبلا ملفات محمية.',
        'لا تكشف مفاتيح أو أسراراً ولا تكتب أوامر طرفية.',
        'الهدف: إغلاق النقص ${gap.id} دون كسر الوظائف القائمة.',
        if (gap.id.startsWith('code:'))
          'هذا نقص اكتُشف من فحص الكود نفسه: أغلقه بإصلاح السبب في الملف المذكور '
              '(ربط ملف غير مرتبط باستيراد حقيقي من نقطة الدخول أو شاشته، تصحيح '
              'استيراد مكسور، أو إكمال دالة ناقصة) ولا تُنشئ ملف lib جديداً غير مرتبط.',
      ];

  static String _shorten(String s, int max) {
    final one = redactSecrets(s).replaceAll(RegExp(r'\s+'), ' ').trim();
    return one.length <= max ? one : '${one.substring(0, max)}…';
  }

  static String _notesText(List<String> notes) =>
      notes.isEmpty ? '' : '\n${notes.map((n) => '• $n').join('\n')}';

  // ------------------------------------------------------------ الإنهاء

  /// تقرير تشخيصي فقط (لا تعديل، لا ZIP مرشَّح).
  Future<NasiyahLoadOutcome> _diagnosticOutcome(
      _Run run, NasiyahImportAnalysis analysis, String why) async {
    final ws = run.ws;
    run.status.verification = 'تشخيص فقط — لا تطوير';
    run.status.zip = 'لم يُنشأ (لا نسخة مرشَّحة)';
    run.report('I — إنهاء الدورة', 0.95, detail: 'بناء التقرير التشخيصي…');
    final gaps = analysis.gaps?.gaps ?? const <CapabilityGap>[];
    final b = StringBuffer()
      ..writeln('# تقرير تشخيصي — ${run.importedName}')
      ..writeln()
      ..writeln('- الحالة: **تشخيص فقط — لم يُنفَّذ أي تطوير ولم يُعدَّل أي ملف.**')
      ..writeln('- السبب: $why')
      ..writeln('- التاريخ (UTC): ${_clock().toUtc().toIso8601String()}')
      ..writeln('- مساحة العمل: `${ws.id}`')
      ..writeln()
      ..writeln('## النواقص المكتشفة (${gaps.length})')
      ..writeln();
    for (final g in _prioritize(gaps, const {})) {
      b.writeln(LocalRuleChangeGenerator.diagnosticLine(g.id, g.title, g.importance));
    }
    b
      ..writeln()
      ..writeln('## ملاحظات التحليل')
      ..writeln();
    if (analysis.notes.isEmpty) {
      b.writeln('- لا شيء.');
    } else {
      for (final n in analysis.notes) {
        b.writeln('- $n');
      }
    }
    b
      ..writeln()
      ..writeln('## ما المطلوب')
      ..writeln()
      ..writeln('- إعداد نموذج ذكاء اصطناعي متصل من إعدادات الناصية '
          '(المزود، العنوان، النموذج، المفتاح) ثم اختبار الاتصال وإعادة «طوّر الكود».');
    final zipName = nextZipFileName(run.importedName);
    final baseName = zipName.substring(0, zipName.length - 4);
    final reportName = '${baseName}_diagnostic.md';
    final outDir = Directory('${ws.rootPath}$_sep$outputsFolder');
    await outDir.create(recursive: true);
    final file = File('${outDir.path}$_sep$reportName');
    await file.writeAsString(b.toString(), flush: true);
    run.status.detail = 'تقرير تشخيصي جاهز';
    return NasiyahLoadOutcome(
        NasiyahLoadStatus.failed,
        '$why\n'
        'اكتُشف ${gaps.length} نقصاً؛ لم يُعدَّل شيء ولم يُنشأ ZIP مرشَّح.\n'
        'أُنشئ تقرير تشخيصي فقط: $reportName',
        tag: ws.id,
        savedTo: outDir.path,
        artifacts: [
          NasiyahOutputFile(
              kind: NasiyahOutputKind.markdown,
              fileName: reportName,
              path: file.path,
              sizeBytes: await file.length()),
        ]);
  }

  Future<NasiyahLoadOutcome> _finish(
      _Run run, NasiyahImportAnalysis analysis, String? stopReason) async {
    final ws = run.ws;
    final st = run.status;
    run.report('I — إنهاء الدورة', 0.9, detail: 'التحقق النهائي من سلامة الملفات…');
    final gaps = analysis.gaps?.gaps ?? const <CapabilityGap>[];
    final remaining = [for (final g in gaps) if (!run.closedIds.contains(g.id)) g];
    st.remainingGaps = remaining.length;

    final zipName = nextZipFileName(run.importedName);
    final baseName = zipName.substring(0, zipName.length - 4);
    final outDir = Directory('${ws.rootPath}$_sep$outputsFolder');
    await outDir.create(recursive: true);

    if (run.accepted == 0) {
      // لا نقص أُغلق بدليل: لا ZIP مرشَّح، تقرير تشخيصي فقط.
      final reportName = '${baseName}_diagnostic.md';
      final md = _buildF61ReportMd(
        run: run,
        title: 'تقرير تشخيصي — ${run.importedName}',
        candidateZip: null,
        zipBytes: 0,
        stopReason: stopReason,
        remaining: remaining,
        generatedAtUtc: _clock().toUtc().toIso8601String(),
        modelLabel: _modelLabel(),
      );
      final file = File('${outDir.path}$_sep$reportName');
      await file.writeAsString(md, flush: true);
      st.zip = 'لم يُنشأ (لا نقص أُغلق بدليل)';
      final lines = [for (final c in run.cycles) '• ${c.gapId}: ${c.status}'
          '${c.reason == null ? '' : ' — ${_shorten(c.reason!, 160)}'}'];
      return NasiyahLoadOutcome(
          NasiyahLoadStatus.failed,
          'لم يُغلق أي نقص بدليل؛ لم يُنشأ ZIP مرشَّح وأُرجعت كل التغييرات غير المثبتة.\n'
          '${lines.join('\n')}\n'
          '${stopReason == null ? '' : 'سبب التوقف: $stopReason\n'}'
          'أُنشئ تقرير تشخيصي: $reportName',
          tag: ws.id,
          savedTo: outDir.path,
          artifacts: [
            NasiyahOutputFile(
                kind: NasiyahOutputKind.markdown,
                fileName: reportName,
                path: file.path,
                sizeBytes: await file.length()),
          ]);
    }

    // نهائي: سلامة الملفات + لا تغييرات غير متحقق منها + تصدير ZIP.
    final fin = await workspaces.inspect(ws.id);
    final finalGates = <NasiyahDevelopmentGate>[
      NasiyahDevelopmentGate('سلامة نسخة العمل النهائية', fin.usable,
          fin.usable ? 'بصمات كل الملفات مطابقة' : fin.reason),
    ];
    if (fin.usable && fin.workspace != null) {
      finalGates.addAll(_originGates(ws, fin.workspace!, run.acceptedTouched));
      final verified = fin.workspace!.changedFiles
          .every((c) => run.acceptedTouched.contains(c));
      finalGates.add(NasiyahDevelopmentGate(
          'لا تغييرات غير متحقق منها',
          verified,
          verified
              ? 'كل ملف متغيّر ينتمي إلى دورة أُغلق نقصها بدليل'
              : 'ملفات متغيّرة بلا دليل'));
      final srcCheck = await workspaces.verifySourceUnchanged(ws.id);
      finalGates.add(NasiyahDevelopmentGate(
          'المشروع الأصلي المستورد لم يُمسّ',
          srcCheck.ok && srcCheck.value == true,
          srcCheck.ok ? 'البصمة مطابقة' : srcCheck.message));
    }
    run.finalGates.addAll(finalGates);
    if (finalGates.any((g) => !g.passed)) {
      final reportName = '${baseName}_diagnostic.md';
      final md = _buildF61ReportMd(
        run: run,
        title: 'تقرير تشخيصي — فشل التحقق النهائي — ${run.importedName}',
        candidateZip: null,
        zipBytes: 0,
        stopReason: 'فشل التحقق النهائي',
        remaining: remaining,
        generatedAtUtc: _clock().toUtc().toIso8601String(),
        modelLabel: _modelLabel(),
      );
      final file = File('${outDir.path}$_sep$reportName');
      await file.writeAsString(md, flush: true);
      st.zip = 'أُوقف (فشل التحقق النهائي)';
      return NasiyahLoadOutcome(
          NasiyahLoadStatus.failed,
          'فشل التحقق النهائي، فلم يُنشأ ZIP مرشَّح:\n'
          '${[for (final g in finalGates) '${g.passed ? '✓' : '✗'} ${g.name}: ${g.detail}'].join('\n')}',
          tag: ws.id,
          savedTo: outDir.path,
          artifacts: [
            NasiyahOutputFile(
                kind: NasiyahOutputKind.markdown,
                fileName: reportName,
                path: file.path,
                sizeBytes: await file.length()),
          ]);
    }

    run.report('I — إنهاء الدورة', 0.95, detail: 'بناء ZIP النسخة المرشَّحة…');
    final reportName = '${baseName}_report.md';
    final zipFile = File('${outDir.path}$_sep$zipName');
    final reportFile = File('${outDir.path}$_sep$reportName');
    final exportGate = await _exportAndVerify(fin.workspace!, zipFile);
    run.finalGates.add(exportGate);
    if (!exportGate.passed) {
      await _deleteQuietly(zipFile);
      st.zip = 'فشل التصدير';
      return NasiyahLoadOutcome(NasiyahLoadStatus.failed,
          'فشل تصدير ZIP: ${exportGate.detail}',
          tag: ws.id);
    }
    final zipBytes = await zipFile.length();
    st.zip = 'جاهز — مرشَّح للمراجعة فقط (غير معتمد)';
    final md = _buildF61ReportMd(
      run: run,
      title: 'تقرير التطوير — $zipName',
      candidateZip: zipName,
      zipBytes: zipBytes,
      stopReason: stopReason,
      remaining: remaining,
      generatedAtUtc: _clock().toUtc().toIso8601String(),
      modelLabel: _modelLabel(),
    );
    await reportFile.writeAsString(md, flush: true);
    final closedLines = [
      for (final c in run.cycles)
        '• ${c.gapId}: ${c.closed ? 'أُغلق بدليل' : c.status}'
    ];
    final out = StringBuffer()
      ..writeln('اكتمل تطوير «${run.importedName}» داخل مساحة معزولة: '
          '${run.accepted} نقصاً أُغلق بدليل من ${run.cycles.length} محاولة.')
      ..writeln(closedLines.join('\n'))
      ..writeln('النواقص المتبقية: ${remaining.length}.')
      ..writeln(stopReason == null ? '' : 'سبب التوقف: $stopReason')
      ..writeln(run.unexecutedTests
          ? 'تنبيه: الاختبارات لم تُنفَّذ (لا Flutter SDK)؛ التحقق ساكن بديل فقط.'
          : '')
      ..writeln('النسخة: $zipName — **مرشَّحة للمراجعة فقط وليست معتمدة** — التقرير: $reportName')
      ..write('لم يُمسّ ملفك الأصلي؛ احفظ الملفين إلى الهاتف من الأيقونتين أدناه.');
    run.report('I — إنهاء الدورة', 1.0, detail: 'اكتمل التحقق والتصدير');
    return NasiyahLoadOutcome(NasiyahLoadStatus.success, out.toString(),
        tag: ws.id,
        warnings: [
          if (run.unexecutedTests)
            'الاختبارات لم تُنفَّذ (أدوات الاختبار غير متوفرة هنا)؛ اعتُمد '
                'تحقق ساكن بديل. شغّل flutter test على النسخة قبل اعتمادها.',
        ],
        skippedStages: [if (run.unexecutedTests) 'test'],
        savedTo: outDir.path,
        artifacts: [
          NasiyahOutputFile(
              kind: NasiyahOutputKind.zip,
              fileName: zipName,
              path: zipFile.path,
              sizeBytes: zipBytes),
          NasiyahOutputFile(
              kind: NasiyahOutputKind.markdown,
              fileName: reportName,
              path: reportFile.path,
              sizeBytes: await reportFile.length()),
        ]);
  }

  String _modelLabel() {
    final g = generator;
    if (g is NasiyahModelChangeGenerator) return g.label;
    if (!generatorProvidesLogicalDevelopment(g)) return 'لا نموذج (مولّد محلي احتياطي)';
    return 'مولّد مخصّص';
  }

  // ------------------------------------------------------------- التصدير

  Future<NasiyahDevelopmentGate> _exportAndVerify(
      NasiyahWorkspace ws, File out) async {
    const name = 'ZIP المُصدَّر سليم ويطابق نسخة العمل';
    try {
      final keys = ws.current.keys.toList()..sort();
      final prefix = ws.archiveRoot == null ? '' : '${ws.archiveRoot}/';
      final sources = <ZipSource>[
        for (final key in keys)
          ZipSource.file('$prefix$key',
              File('${ws.filesPath}$_sep${key.replaceAll('/', _sep)}')),
      ];
      await writeStoredZip(out, sources, allowNestedPaths: true);
      if (!isValidZipFile(out)) {
        return const NasiyahDevelopmentGate(name, false, 'ZIP غير صالح بعد الكتابة');
      }
      final reader = await ReleaseZipReader.open(out);
      final entries = [for (final e in reader.entries) if (!e.isDirectory) e];
      final expected = {for (final key in keys) '$prefix$key'};
      final actual = {for (final e in entries) e.name};
      if (entries.length != expected.length ||
          actual.length != expected.length ||
          !actual.containsAll(expected)) {
        return NasiyahDevelopmentGate(name, false,
            'عدد العناصر ${entries.length} لا يطابق ${expected.length}');
      }
      for (final e in entries) {
        final rel = e.name.substring(prefix.length);
        final digest = (await sha256.bind(reader.readEntry(e)).first).toString();
        if (digest != ws.current[rel]) {
          return NasiyahDevelopmentGate(name, false, 'بصمة $rel لا تطابق');
        }
      }
      return NasiyahDevelopmentGate(name, true,
          '${entries.length} عنصراً بصمة كلٍّ منها مطابقة (CRC-32 وSHA-256)');
    } on ReleaseZipException catch (e) {
      return NasiyahDevelopmentGate(name, false, e.message);
    } catch (e) {
      return NasiyahDevelopmentGate(name, false, '$e');
    }
  }

  Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

class _Evidence {
  const _Evidence(this.gates);
  final List<NasiyahDevelopmentGate> gates;
}

/// حالة تشغيل واحد (عدادات وسجلات وميزانية).
class _Run {
  _Run(this.ws, this.importedName, this.limits, DateTime Function() clock,
      this._onProgress, this._onStatus)
      : _clock = clock,
        startedAt = clock();

  final NasiyahWorkspace ws;
  final String importedName;
  final NasiyahDevelopLimits limits;
  final DateTime Function() _clock;
  final void Function(NasiyahProgress) _onProgress;
  final void Function(NasiyahDevelopStatus)? _onStatus;
  final DateTime startedAt;

  final NasiyahDevelopStatus status = NasiyahDevelopStatus();
  final List<NasiyahCycleRecord> cycles = [];
  final List<NasiyahDevelopmentGate> finalGates = [];
  final Set<String> blocked = {};
  final Set<String> closedIds = {};
  final Set<String> acceptedTouched = {};
  Set<String> initialGapIds = {};
  List<CapabilityGap> initialGaps = const [];
  final List<String> analysisLines = [];
  bool unexecutedTests = false;
  int accepted = 0;
  int modelCalls = 0;
  int startRequests = 0;

  /// سبب تجاوز الميزانية/الإلغاء، أو null.
  String? overBudget(NasiyahModelChangeGenerator? model) {
    if (limits.maxModelRequests <= 0) return 'ميزانية الطلبات صفر.';
    if (_clock().difference(startedAt) > limits.maxDuration) {
      return 'استُنفد وقت التطوير (${limits.maxDuration.inMinutes} دقيقة).';
    }
    final net = model == null ? 0 : model.requestsSent - startRequests;
    final used = net > modelCalls ? net : modelCalls;
    if (used >= limits.maxModelRequests) {
      return 'استُنفدت ميزانية طلبات النموذج (${limits.maxModelRequests}).';
    }
    return null;
  }

  void report(String phase, double fraction,
      {String detail = '', String? stage}) {
    status.phase = phase;
    status.detail = detail;
    _onStatus?.call(status);
    _onProgress(NasiyahProgress(status.toLabel(),
        stageFraction: fraction.clamp(0.0, 1.0),
        stage: stage ?? _stageFor(phase)));
  }

  /// مرحلة العرض للمستخدم من حرف المرحلة الداخلية (A…I).
  static String? _stageFor(String phase) {
    if (phase.isEmpty) return null;
    switch (phase[0]) {
      case 'A':
      case 'B':
        return 'analysis';
      case 'C':
        return 'select';
      case 'D':
      case 'E':
      case 'G':
        return 'edit';
      case 'F':
        return 'test';
      case 'H':
        return 'verify';
      case 'I':
        return 'files';
    }
    return null;
  }
}

/// تقرير F61 (يُكتب مع ZIP المرشَّح أو وحده كتشخيص).
String _buildF61ReportMd({
  required _Run run,
  required String title,
  required String? candidateZip,
  required int zipBytes,
  required String? stopReason,
  required List<CapabilityGap> remaining,
  required String generatedAtUtc,
  required String modelLabel,
}) {
  String s(String t) => redactSecrets(t);
  final b = StringBuffer();
  b.writeln('# ${s(title)}');
  b.writeln();
  b.writeln('- الأصل المستورد: `${s(run.importedName)}`');
  b.writeln('- التاريخ (UTC): $generatedAtUtc');
  b.writeln('- مساحة العمل المعزولة: `${run.ws.id}`');
  b.writeln('- مصدر التغييرات: ${s(modelLabel)} (لا تُسجَّل مفاتيح API)');
  if (candidateZip != null) {
    b.writeln('- النسخة: `$candidateZip` (${_kb(zipBytes)}) — **مرشَّحة للمراجعة فقط، غير معتمدة**');
  } else {
    b.writeln('- لا نسخة مرشَّحة: **تقرير تشخيصي فقط**');
  }
  b.writeln();
  b.writeln('## ملخص تحليل المشروع');
  b.writeln();
  if (run.analysisLines.isEmpty) {
    b.writeln('- لم يكتمل التحليل.');
  } else {
    for (final line in run.analysisLines) {
      b.writeln('- ${s(line)}');
    }
  }
  b.writeln();
  b.writeln('## النواقص المكتشفة (${run.initialGaps.length})');
  b.writeln();
  if (run.initialGaps.isEmpty) {
    b.writeln('- لا شيء.');
  } else {
    for (final g in run.initialGaps) {
      final src = g.id.startsWith('code:') ? 'فحص الكود' : 'الكتالوج';
      b.writeln('- `${g.id}` — ${s(g.title)} [${g.priority.name}؛ المصدر: $src]');
      if (g.importance.isNotEmpty) b.writeln('  - الدليل/السبب: ${s(g.importance)}');
    }
  }
  b.writeln();
  b.writeln('## الحدود المستعملة');
  b.writeln();
  final l = run.limits;
  b.writeln('- أقصى تغييرات مقبولة: ${l.maxChanges}؛ أقصى محاولات إصلاح: ${l.maxRepairAttempts}؛ '
      'إعادة التوليد: ${l.maxGenerationRetries}');
  b.writeln('- أقصى طلبات نموذج: ${l.maxModelRequests} (المستخدم: ${run.modelCalls})؛ '
      'الوقت: ${l.maxDuration.inMinutes} دقيقة؛ السياق: ${l.maxContextFiles} ملفاً / ${l.maxContextBytes} بايت');
  if (stopReason != null) b.writeln('- سبب التوقف: ${s(stopReason)}');
  b.writeln();
  b.writeln('## ملخص الدورات');
  b.writeln();
  b.writeln('| النقص | الأولوية | النتيجة | إصلاحات | طلبات نموذج |');
  b.writeln('|---|---|---|---|---|');
  for (final c in run.cycles) {
    b.writeln('| `${c.gapId}` | ${c.priority} | ${c.closed ? 'أُغلق بدليل' : s(c.status)} | ${c.repairs.length} | ${c.modelCalls} |');
  }
  for (final c in run.cycles) {
    b.writeln();
    b.writeln('### ${c.gapId} — ${s(c.gapTitle)}');
    b.writeln();
    b.writeln('- الحالة: ${c.closed ? '**أُغلق بدليل**' : '**لم يُغلق** — ${s(c.reason ?? c.status)}'}');
    b.writeln('- سبب اختيار هذا التطوير: الأعلى أولوية (${c.priority}) بين النواقص '
        'غير المحجوبة، مع تفضيل ما له دليل تاريخي مباشر.');
    for (final p in c.plan) {
      b.writeln('- ${s(p)}');
    }
    if (c.editLog.isNotEmpty) {
      b.writeln('- التغييرات الفعلية المطبَّقة:');
      for (final e in c.editLog) {
        b.writeln('  - ${s(e)}');
      }
    }
    if (!c.testsExecuted) {
      b.writeln('- **تنبيه: الاختبارات لم تُنفَّذ** (أدوات الاختبار غير متوفرة)؛ '
          'اعتُمد تحقق ساكن بديل، ولا يُعدّ ذلك نجاح اختبارات.');
    }
    if (c.rationale != null) b.writeln('- تبرير النموذج: ${s(c.rationale!)}');
    if (c.filesChanged.isNotEmpty) b.writeln('- ملفات معدّلة: ${c.filesChanged.map((e) => '`$e`').join('، ')}');
    if (c.filesCreated.isNotEmpty) b.writeln('- ملفات جديدة: ${c.filesCreated.map((e) => '`$e`').join('، ')}');
    final t = c.testRun;
    if (t != null) {
      b.writeln('- الاختبارات: ${t.executed ? (t.passed ? 'نجحت' : 'فشلت (${describeTestFailureKind(classifyTestFailure(t))})') : 'لم تُنفَّذ'} — `${s(t.command)}`');
      if (!t.passed && t.output.trim().isNotEmpty) {
        final out = s(t.output.trim());
        b.writeln('```');
        b.writeln(out.length > 1500 ? '…${out.substring(out.length - 1500)}' : out);
        b.writeln('```');
      }
    }
    if (c.repairs.isNotEmpty) {
      b.writeln('- محاولات الإصلاح:');
      for (final r in c.repairs) {
        b.writeln('  - #${r.attempt} (${r.failureKind}): ${s(r.summary)} → ${r.outcome}');
      }
    }
    if (c.evidence.isNotEmpty) {
      b.writeln('- أدلة الإغلاق:');
      for (final g in c.evidence) {
        b.writeln('  - ${g.passed ? '✓' : '✗'} ${g.name} — ${s(g.detail)}');
      }
    }
    if (c.rolledBack) {
      b.writeln('- التراجع: نُفِّذ، التحقق: ${c.rollbackVerified ? 'نجح' : 'فشل'}');
    }
  }
  b.writeln();
  b.writeln('## النواقص المتبقية (${remaining.length})');
  b.writeln();
  if (remaining.isEmpty) {
    b.writeln('- لا شيء.');
  } else {
    for (final g in remaining) {
      final tried = run.cycles.where((c) => c.gapId == g.id);
      final why = tried.isNotEmpty
          ? 'حوولت ولم تُغلق: ${s(tried.first.reason ?? tried.first.status)}'
          : (stopReason != null
              ? 'لم تُحاوَل: ${s(stopReason)}'
              : 'لم تُحاوَل في هذا التشغيل');
      b.writeln('- `${g.id}` — ${s(g.title)} (${g.priority.name}) — $why');
    }
  }
  if (run.finalGates.isNotEmpty) {
    b.writeln();
    b.writeln('## التحقق النهائي');
    b.writeln();
    for (final g in run.finalGates) {
      b.writeln('- ${g.passed ? '✓' : '✗'} ${g.name} — ${s(g.detail)}');
    }
  }
  b.writeln();
  b.writeln('## الأدوات التي لم تتوفر');
  b.writeln();
  final missing = <String>[];
  if (run.unexecutedTests ||
      run.cycles.any((c) => c.testRun != null && !c.testRun!.executed)) {
    missing.add('Flutter/Dart SDK: لم تُنفَّذ الاختبارات ولا `flutter analyze` في هذه البيئة.');
  }
  if (modelLabel.startsWith('لا نموذج')) {
    missing.add('نموذج ذكاء اصطناعي متصل: لا تطوير منطقي بدونه.');
  }
  if (missing.isEmpty) {
    b.writeln('- لا شيء: كل الأدوات اللازمة توفرت.');
  } else {
    for (final m in missing) {
      b.writeln('- $m');
    }
  }
  b.writeln();
  b.writeln('## الحالة النهائية');
  b.writeln();
  if (candidateZip != null) {
    b.writeln('- **نسخة مرشَّحة للمراجعة**: ${run.accepted} نقصاً أُغلق بدليل، '
        '${remaining.length} متبقٍ.'
        '${run.unexecutedTests ? ' الاختبارات لم تُنفَّذ (تحقق ساكن بديل).' : ''}');
  } else {
    b.writeln('- **لم يُنتج تطوير**: ${s(stopReason ?? 'لم يُغلق أي نقص بدليل')}');
  }
  b.writeln();
  b.writeln('## حدود صريحة');
  b.writeln();
  b.writeln('- لا اعتماد تلقائي ولا رفع ولا نشر؛ النسخة تحتاج مراجعتك.');
  b.writeln('- الاختبار غير المنفَّذ ليس نجاحاً؛ بلا Flutter/Dart SDK لا يُغلق نقص إلا ببديل ساكن معلَن صراحةً (allowUnexecutedTests).');
  b.writeln('- فحوص «عدم حذف الوظائف» تقريبية (نمطية)، ولم يُشغَّل `flutter analyze`.');
  return b.toString();
}

/// تقرير التطوير (F60) المرافق للـZIP الجديد.
String buildDevelopReportMd({
  required String importedName,
  required String newZipName,
  required String workspaceId,
  required String generatedAtUtc,
  required CapabilityGap gap,
  required List<CodeEdit> edits,
  required List<NasiyahAppliedEdit> applied,
  required List<NasiyahDevelopmentGate> gates,
  required List<String> notes,
  required bool usedExternalModel,
  required String rationale,
  required List<String> warnings,
  required NasiyahTestRun? testRun,
  required int originalFileCount,
  required int zipBytes,
  required List<String> closedGaps,
  String? archiveRoot,
}) {
  final b = StringBuffer();
  b.writeln('# تقرير التطوير — $newZipName');
  b.writeln();
  b.writeln('- الأصل المستورد: `$importedName`');
  b.writeln('- النسخة الجديدة: `$newZipName` (${_kb(zipBytes)})');
  b.writeln('- التاريخ (UTC): $generatedAtUtc');
  b.writeln('- مساحة العمل المعزولة: `$workspaceId`');
  if (archiveRoot != null) b.writeln('- المجلد الجذري في الأرشيف: `$archiveRoot/`');
  b.writeln();
  b.writeln('## الخلاصة');
  b.writeln();
  b.writeln('طُوّر الكود المستورد داخل مساحة معزولة: ${gap.title}.');
  b.writeln('- النقص المعالَج: `${gap.id}` (الأولوية: ${gap.priority.name}، الحالة: ${gap.status}).');
  b.writeln('- مصدر التغييرات: ${usedExternalModel ? 'نموذج خارجي' : 'مولّد محلي (بلا شبكة)'}.');
  b.writeln('- التبرير: $rationale');
  b.writeln('- أُطبّق ${applied.length} تعديل على ${edits.length} ملفاً؛ لم يُمسّ الأصل ($originalFileCount ملفاً).');
  if (closedGaps.contains(gap.id)) {
    b.writeln('- النقص أُغلق بدليل تحليل لاحق.');
  } else {
    b.writeln('- النقص ما زال ظاهراً بعد التطوير؛ يتطلب تطويراً إضافياً.');
  }
  b.writeln();
  b.writeln('## التعديلات المطبَّقة');
  b.writeln();
  b.writeln('| النوع | الملف | بصمة قبل | بصمة بعد |');
  b.writeln('|---|---|---|---|');
  for (final a in applied) {
    b.writeln('| ${a.edit.kind.name} | `${a.edit.path}` | `${a.beforeHash}` | `${a.afterHash}` |');
  }
  b.writeln();
  b.writeln('## الاختبارات وبوابات التحقق');
  b.writeln();
  for (final g in gates) {
    b.writeln('- ${g.passed ? '✓' : '✗'} ${g.name} — ${g.detail}');
  }
  if (testRun != null) {
    b.writeln('- تشغيل الاختبارات: ${testRun.executed ? (testRun.passed ? 'نجحت (exit=0)' : 'فشلت (exit=${testRun.exitCode})') : 'لم تُشغَّل (لا Flutter SDK)'}');
    b.writeln('  - الأمر: `${testRun.command}`');
    if (testRun.output.trim().isNotEmpty) {
      b.writeln('  - المخرجات:');
      b.writeln('```');
      b.writeln(testRun.output.trim());
      b.writeln('```');
    }
  }
  b.writeln();
  b.writeln('## ملاحظات');
  b.writeln();
  if (notes.isEmpty) {
    b.writeln('- لا شيء.');
  } else {
    for (final n in notes) {
      b.writeln('- $n');
    }
  }
  for (final w in warnings) {
    b.writeln('- تحذير: $w');
  }
  b.writeln();
  b.writeln('## حماية الأصل');
  b.writeln();
  b.writeln('- ملفك الأصلي لم يُقرأ إلا عبر نسخة مؤقتة حُذفت بعد الاستيراد؛ لا مسار كتابة إليه.');
  b.writeln('- كل التعديل جرى داخل نسخة عمل معزولة عبر `writeFile` الوحيد المسموح، وبصمات الأصل المسجَّلة قُورنت بعد التطوير.');
  b.writeln('- محرك التعديل يرفض المسارات غير الآمنة ويمنع الكتابة خارج مساحة العمل ويستطيع التراجع عند الفشل.');
  b.writeln();
  b.writeln('## حدود صريحة');
  b.writeln();
  b.writeln('- فحوص التطبيق نصّية وبصمات وتحليل لاحق بوحدات الناصية نفسها؛ لم يُشغَّل `flutter analyze` على النسخة الجديدة في بيئة التنفيذ هذه.');
  b.writeln('- تشغيل الاختبارات يتطلب بيئة تطوير فيها Flutter SDK؛ إن لم تتوفر سُجّل ذلك بصدق ولم يُدَّع النجاح.');
  b.writeln('- المولّد المحلي يولّد اختباراً توثيقياً آمناً؛ التعديلات الأعمق على الكود القائم تتطلب نموذجاً خارجياً (HttpChangeGenerator).');
  b.writeln('- ZIP الناتج مخزَّن بلا ضغط فحجمه أكبر من الأصل المضغوط؛ محتواه مطابق.');
  b.writeln();
  b.writeln('## الخطوة التالية');
  b.writeln();
  b.writeln('1. ارفع محتوى `$newZipName` إلى مستودع تجريبي أو فرع قبل المستودع الرئيسي.');
  b.writeln('2. شغّل `flutter test` في بيئة تطوير على الاختبارات المولَّدة وراجع النتيجة.');
  b.writeln('3. شغّل «طوّر الكود» على `$newZipName` لتحليل النتيجة واختيار التطوير التالي.');
  return b.toString();
}

String _kb(int bytes) => bytes < 1024 * 1024
    ? '${(bytes / 1024).toStringAsFixed(1)} KB'
    : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
