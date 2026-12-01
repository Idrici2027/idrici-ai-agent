import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;

import '../backup/backup_zip.dart' show ZipSource, writeStoredZip;
import '../saf/saf_models.dart';
import '../saf/saf_service.dart';
import 'code_release_downloader.dart'
    show
        NasiyahLoadOutcome,
        NasiyahLoadStatus,
        NasiyahOutputFile,
        NasiyahOutputKind,
        NasiyahProgress,
        isValidZipFile;
import 'nasiyah_change_generator.dart';
import 'nasiyah_code_health_scanner.dart';
import 'nasiyah_developer.dart';
import 'nasiyah_import_analysis.dart';
import 'nasiyah_model_connection.dart';
import 'nasiyah_self_evolution_core.dart';
import 'nasiyah_test_runner.dart';
import 'nasiyah_workspace.dart';
import 'release_zip_reader.dart';

/// «حمّل كودي السابق» — اختيار يدوي لملف ZIP للمشروع.
///
/// المسار: منتقي ملفات Android (قناة SAF `pickZip`) ← فحص سلامة ZIP ←
/// [ReleaseZipReader] (قارئ المشروع الموجود) لقراءة الدليل المركزي واستخراج
/// آمن إلى مجلد مرحلي مؤقت ← [NasiyahWorkspaceManager.create] (مساحة العمل
/// المعزولة الموجودة) التي تنسخ المجلد المرحلي إلى نسخة عمل منفصلة.
///
/// القواعد:
///  * لا شبكة ولا GitHub Releases: المصدر الوحيد ملف يختاره المستخدم بيده.
///  * لا بدء للتطوير ولا تعديل لأي ملف: تنتهي العملية عند إنشاء نسخة العمل،
///    ثم (إن حُقن [NasiyahImportAnalyzer]) تحليلها للقراءة فقط عبر وحدات
///    الناصية الموجودة (الجرد والخطة والتجارب والنواقص والأساليب).
///  * الملف المنسوخ في الذاكرة المؤقتة والمجلد المرحلي يُحذفان دائماً في النهاية.
///  * ZIP غير صالح، أو غير آمن، أو لا يبدو مشروع إدريسي، يُرفض قبل أن يُكتب
///    أي شيء في مساحة العمل.
///
/// C58 — «حدّثني لهذا الكود» ([updatePreviousCode]) على الوحدات نفسها:
///  1. نسخة العمل: آخر نسخة مستوردة سليمة لم تُعدَّل، وإلا يُستورد ZIP بالمسار
///     أعلاه نفسه ([_acquireWorkspace]).
///  2. [NasiyahImportAnalyzer.analyze] يكتشف النواقص ويُدخلها طابور
///     [NasiyahSelfEvolutionCore] (C57).
///  3. [NasiyahSelfEvolutionCore.selectDevelopment] يختار تطويراً **واحداً**
///     مبرَّراً من المقترحات المرتبة (وصفة «إنشاء فقط»: لا تعديل ولا حذف).
///  4. التطبيق **حصراً** عبر [NasiyahWorkspaceManager.writeFile] داخل نسخة العمل.
///  5. بوابات تحقق (الأصل لم يُمسّ، لا حذف ولا تعديل لملف قائم، المحتوى المتوقع،
///     تحليل لاحق يُغلق النقص ولا يُنتج تراجعاً)؛ أي فشل = لا ZIP ولا تقرير.
///  6. تصدير ZIP بكاتب ZIP الموجود ([writeStoredZip]) باسم متسلسل
///     ([nextZipFileName])، والتحقق منه بقارئ ZIP الموجود ([ReleaseZipReader])،
///     وكتابة تقرير MD مرافق. الملفان في `outputs/` داخل نسخة العمل.
/// لا شبكة، ولا تنفيذ لأي كود من المشروع، ولا كتابة في الملف الأصلي للمستخدم.
class NasiyahManualZipLoader {
  NasiyahManualZipLoader({
    SafService? saf,
    NasiyahWorkspaceManager? workspaces,
    NasiyahImportAnalyzer? analyzer,
    Future<Directory> Function()? tempDirectory,
    DateTime Function()? clock,
    this.maxExtractedBytes = 512 * 1024 * 1024,
    this.maxFiles = 20000,
  })  : _saf = saf ?? SafService(),
        _workspaces = workspaces ?? NasiyahWorkspaceManager(),
        _analyzer = analyzer,
        _clock = clock ?? DateTime.now,
        _tempDirectory = tempDirectory ?? (() async => Directory.systemTemp);

  final DateTime Function() _clock;

  /// بادئة وسم المصدر في سجل نسخة العمل (`manual-zip:<اسم الملف>`).
  static const String labelPrefix = 'manual-zip:';

  /// مجلد الملفات الناتجة داخل نسخة العمل (خارج `source/` فلا يدخل بصمتها).
  static const String outputsFolder = 'outputs';

  static final String _sep = Platform.pathSeparator;

  final SafService _saf;
  final NasiyahWorkspaceManager _workspaces;

  /// اختياري: التحليل بعد الاستيراد. null (الافتراضي) = تنتهي العملية عند إنشاء
  /// نسخة العمل كما كانت. فشل التحليل لا يلغي نسخة العمل الناجحة.
  final NasiyahImportAnalyzer? _analyzer;
  final Future<Directory> Function() _tempDirectory;

  /// حدّ مجموع أحجام الملفات المعلنة بعد الفك (حماية من قنبلة الضغط).
  final int maxExtractedBytes;
  final int maxFiles;

  /// ملفات تدل على جذر المشروع (في الجذر أو داخل `android_app/`).
  static const List<String> projectMarkers = [
    'pubspec.yaml',
    'android_app/pubspec.yaml',
  ];

  Future<NasiyahLoadOutcome> loadPreviousCode(
      void Function(NasiyahProgress) onProgress) async {
    final imported = await _importWorkspace(onProgress);
    final failure = imported.outcome;
    if (failure != null) return failure;
    final ws = imported.workspace!;
    final label = imported.label;
    try {
      var message =
          'تم التحقق من «$label» (${ws.fileCount} ملفاً) وتجهيز مساحة عمل معزولة. '
          'لم يبدأ أي تطوير ولم يُعدَّل الكود الأصلي.';
      final analyzer = _analyzer;
      if (analyzer != null) {
        onProgress(const NasiyahProgress(
            'جارٍ تحليل المشروع المستورد (قراءة فقط)…'));
        try {
          message = '$message\n\n${(await analyzer.analyze(ws.id)).summaryAr()}';
        } catch (e) {
          message = '$message\n\nتعذّر إكمال التحليل ($e)؛ بقيت مساحة العمل '
              'المعزولة كما هي.';
        }
      }
      return NasiyahLoadOutcome(
        NasiyahLoadStatus.success,
        message,
        tag: ws.id,
        savedTo: ws.rootPath,
      );
    } catch (e) {
      return NasiyahLoadOutcome(NasiyahLoadStatus.failed, 'خطأ غير متوقع: $e');
    }
  }

  /// اختيار ZIP يدوياً ← فحص ← استخراج مرحلي ← نسخة عمل معزولة. يحذف الملف
  /// المنسوخ والمجلد المرحلي دائماً. يعيد إما نسخة العمل أو نتيجة الفشل/الإلغاء.
  Future<_Imported> _importWorkspace(
      void Function(NasiyahProgress) onProgress) async {
    File? picked;
    Directory? staging;
    try {
      onProgress(const NasiyahProgress('اختر ملف ZIP للمشروع من مستعرض الملفات…', stageFraction: 0.02));
      final pick = await _saf.pickZipFile();
      if (pick.state == SafStorageState.cancelled) {
        return _Imported.failure(const NasiyahLoadOutcome(
            NasiyahLoadStatus.cancelled, 'أُلغي اختيار الملف؛ لم يُنفَّذ شيء.'));
      }
      if (!pick.ok) {
        return _Imported.failure(NasiyahLoadOutcome(NasiyahLoadStatus.failed,
            'تعذّر فتح الملف المختار: ${pick.message}'));
      }
      picked = File(pick.path!);
      final label = pick.displayName ?? 'project.zip';

      onProgress(const NasiyahProgress('جارٍ التحقق من ملف ZIP…', stageFraction: 0.12));
      if (!isValidZipFile(picked)) {
        return _Imported.failure(NasiyahLoadOutcome(NasiyahLoadStatus.failed,
            'الملف «$label» ليس ZIP صالحاً أو أنه تالف؛ لم يُستخدم.'));
      }
      final ReleaseZipReader reader;
      try {
        reader = await ReleaseZipReader.open(picked);
      } on ReleaseZipException catch (e) {
        return _Imported.failure(NasiyahLoadOutcome(NasiyahLoadStatus.failed,
            'الملف «$label» لا يجتاز فحص ZIP: ${e.message}'));
      }

      final plan = _plan(reader);
      if (plan.error != null) {
        return _Imported.failure(
            NasiyahLoadOutcome(NasiyahLoadStatus.failed, plan.error!));
      }

      final tmp = await _tempDirectory();
      staging = await tmp.createTemp('nasiyah_import_');
      final root = Directory('${staging.path}${Platform.pathSeparator}project');
      await root.create();
      final extractError = await _extract(reader, plan, root, onProgress);
      if (extractError != null) {
        return _Imported.failure(
            NasiyahLoadOutcome(NasiyahLoadStatus.failed, extractError));
      }

      onProgress(const NasiyahProgress('جارٍ إنشاء مساحة العمل المعزولة…', stageFraction: 0.82));
      final created = await _workspaces.create(
          stableSource: root,
          sourceLabel: '$labelPrefix$label',
          archiveRoot: plan.rootFolder);
      if (!created.ok || created.value == null) {
        return _Imported.failure(NasiyahLoadOutcome(NasiyahLoadStatus.failed,
            'تعذّر إنشاء مساحة العمل المعزولة: ${created.message}'));
      }
      return _Imported.ok(created.value!, label);
    } catch (e) {
      return _Imported.failure(
          NasiyahLoadOutcome(NasiyahLoadStatus.failed, 'خطأ غير متوقع: $e'));
    } finally {
      await _deleteQuietly(staging);
      try {
        if (picked != null && picked.existsSync()) picked.deleteSync();
      } catch (_) {}
    }
  }

  // ------------------------------------------------------------ C58: update

  /// «حدّثني لهذا الكود»: يستهلك النقص المكتشف ويطبّق تطويراً واحداً مبرَّراً على
  /// نسخة العمل المعزولة ثم يصدّر ZIP متسلسلاً وتقرير MD (انظر وصف الصنف).
  /// لا يرمي. عند أي فشل لا يُنشأ ZIP ولا تقرير (`artifacts` فارغة).
  Future<NasiyahLoadOutcome> updatePreviousCode(
      void Function(NasiyahProgress) onProgress) async {
    final analyzer = _analyzer;
    final core = analyzer?.evolution;
    if (analyzer == null || core == null) {
      return const NasiyahLoadOutcome(NasiyahLoadStatus.failed,
          'التطوير يحتاج محلل الاستيراد وطابور التطور المشترك؛ لم يُنفَّذ شيء.');
    }
    try {
      // 1) نسخة العمل
      final acquired = await _acquireWorkspace(onProgress);
      final stop = acquired.outcome;
      if (stop != null) return stop;
      return await _updateOnWorkspace(acquired.workspace!, acquired.label,
          acquired.reused, analyzer, core, onProgress);
    } catch (e) {
      return NasiyahLoadOutcome(NasiyahLoadStatus.failed, 'خطأ غير متوقع: $e');
    }
  }

  /// خطوات «حدّثني» (2…7) على نسخة عمل جاهزة. فُصلت عن الاستحواذ ليعمل المسار
  /// نفسه على نسخة جهّزها المستخدم عبر [prepareZip] (احتياطي حين لا يتوفر نموذج).
  Future<NasiyahLoadOutcome> _updateOnWorkspace(
      NasiyahWorkspace ws,
      String importedName,
      bool reused,
      NasiyahImportAnalyzer analyzer,
      NasiyahSelfEvolutionCore core,
      void Function(NasiyahProgress) onProgress) async {
    try {
      // 2) الاكتشاف (يغذّي الطابور المشترك)
      onProgress(const NasiyahProgress('جارٍ اكتشاف النواقص (قراءة فقط)…', stageFraction: 0.22));
      final pre = await analyzer.analyze(ws.id);
      if (pre.failed) {
        return NasiyahLoadOutcome(NasiyahLoadStatus.failed, pre.failure!,
            tag: ws.id);
      }
      final preGaps = pre.gaps;
      if (preGaps == null) {
        return NasiyahLoadOutcome(
            NasiyahLoadStatus.failed,
            'تعذّر اكتشاف النواقص (الجرد أو الخطة غير متاحين) فلا أساس لاختيار '
            'تطوير؛ لم يُعدَّل شيء.${_notesText(pre.notes)}',
            tag: ws.id);
      }

      // 3) اختيار تطوير واحد مبرَّر
      onProgress(const NasiyahProgress('جارٍ اختيار التطوير…', stageFraction: 0.36));
      final selection = core.selectDevelopment(builtInEvolutionRecipes,
          readText: (rel) => _readWorkspaceText(ws, rel));
      final recipe = selection.recipe;
      final proposal = selection.proposal;
      if (!selection.hasChoice || recipe == null || proposal == null) {
        return NasiyahLoadOutcome(
            NasiyahLoadStatus.noDevelopment,
            'لا يوجد نقص له تطوير آمن قابل للتطبيق على «$importedName»؛ لم يُعدَّل '
            'شيء ولم يُنشأ ZIP.${_skippedText(selection.skipped)}',
            tag: ws.id);
      }

      // 4) التطبيق عبر الطريق الوحيد المسموح (writeFile) داخل نسخة العمل
      onProgress(NasiyahProgress('جارٍ تطبيق: ${recipe.title}…', stageFraction: 0.52));
      for (final item in recipe.files.entries) {
        final written = await _workspaces.writeFile(
            ws.id, item.key, utf8.encode(item.value));
        if (!written.ok) {
          final check = await _workspaces.inspect(ws.id);
          if (!check.usable) await _workspaces.discard(ws.id);
          return NasiyahLoadOutcome(
              NasiyahLoadStatus.failed,
              'تعذّر كتابة ${item.key} في مساحة العمل المعزولة: ${written.message}'
              '${check.usable ? '' : ' (حُذفت نسخة العمل غير السليمة؛ استورد الكود من جديد)'}',
              tag: ws.id);
        }
      }

      // 5) البوابات: الأصل والمحتوى ثم التحليل اللاحق
      onProgress(const NasiyahProgress('جارٍ التحقق من النتيجة…', stageFraction: 0.72));
      final gates = <NasiyahDevelopmentGate>[];
      final after = await _workspaces.inspect(ws.id);
      final developed = after.workspace;
      gates.add(NasiyahDevelopmentGate('سلامة نسخة العمل بعد التطوير',
          after.usable, after.usable ? 'بصمات كل الملفات مطابقة' : after.reason));
      if (!after.usable || developed == null) {
        return _gateFailure(ws.id, gates);
      }
      gates.addAll(_originGates(ws, developed, recipe));
      gates.add(_contentGate(developed, recipe));

      final post = await analyzer.analyze(ws.id,
          evidenceRef: 'update:${ws.id}', expectPristine: false);
      gates.addAll(_analysisGates(pre, post, recipe.gapId));
      if (gates.any((g) => !g.passed)) return _gateFailure(ws.id, gates);

      // 6) التصدير والتحقق منه
      onProgress(const NasiyahProgress('جارٍ بناء ZIP النسخة الجديدة…', stageFraction: 0.88));
      final zipName = nextZipFileName(importedName);
      final reportName = '${zipName.substring(0, zipName.length - 4)}_report.md';
      final outDir = Directory('${ws.rootPath}$_sep$outputsFolder');
      await outDir.create(recursive: true);
      final zipFile = File('${outDir.path}$_sep$zipName');
      final reportFile = File('${outDir.path}$_sep$reportName');
      final exportGate = await _exportAndVerify(developed, zipFile);
      gates.add(exportGate);
      if (!exportGate.passed) {
        await _deleteFileQuietly(zipFile);
        return _gateFailure(ws.id, gates);
      }

      // 7) تقرير MD المرافق
      final addedHashes = <String, String>{
        for (final key in recipe.files.keys) key: developed.current[key] ?? '',
      };
      final zipBytes = await zipFile.length();
      final report = buildDevelopmentReportMd(
        importedName: importedName,
        newZipName: zipName,
        workspaceId: ws.id,
        generatedAtUtc: _clock().toUtc().toIso8601String(),
        reusedWorkspace: reused,
        selection: selection,
        gates: gates,
        addedFileHashes: addedHashes,
        addedFileBytes: {
          for (final item in recipe.files.entries)
            item.key: utf8.encode(item.value).length,
        },
        originalFileCount: ws.baseline.length,
        zipBytes: zipBytes,
        closedGaps: post.evolutionSync?.resolved ?? const <String>[],
        archiveRoot: ws.archiveRoot,
      );
      await reportFile.writeAsString(report, flush: true);

      final artifacts = <NasiyahOutputFile>[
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
      ];
      final out = StringBuffer()
        ..writeln('تم تطبيق تطوير واحد على «$importedName» داخل مساحة معزولة: '
            '${recipe.title}.')
        ..writeln('النقص المستهلك: ${recipe.gapId} '
            '(أُغلق بتحليل لاحق للنسخة المطوَّرة).')
        ..writeln('أُضيف ${recipe.files.length} ملف جديد، ولم يُحذف أو يُعدَّل أي '
            'ملف من الأصل (${ws.baseline.length} ملفاً).')
        ..writeln('اجتازت ${gates.length} بوابات تحقق.')
        ..writeln('النسخة الجديدة: $zipName — التقرير: $reportName')
        ..write('لم يُمسّ ملفك الأصلي؛ احفظ الملفين إلى الهاتف من الأيقونتين أدناه.');
      onProgress(const NasiyahProgress('اكتمل التطوير والتحقق والتصدير', stageFraction: 1.0));
      return NasiyahLoadOutcome(NasiyahLoadStatus.success, out.toString(),
          tag: ws.id, savedTo: outDir.path, artifacts: artifacts);
    } catch (e) {
      return NasiyahLoadOutcome(NasiyahLoadStatus.failed, 'خطأ غير متوقع: $e');
    }
  }

  // ------------------------------------------------- واجهة التجهيز المنفصل

  /// يختار المستخدم ZIP ويجهّزه فقط (فحص ← استخراج مرحلي ← نسخة عمل معزولة)
  /// دون أي تطوير. تقدّمه حقيقي (نسبة الاستخراج الفعلية). لا يرمي.
  Future<NasiyahPrepared> prepareZip(
      void Function(NasiyahProgress) onProgress) async {
    final imported = await _importWorkspace(onProgress);
    final out = imported.outcome;
    if (out != null || imported.workspace == null) {
      return NasiyahPrepared.failed(out ??
          const NasiyahLoadOutcome(
              NasiyahLoadStatus.failed, 'تعذّر تجهيز الملف.'));
    }
    onProgress(const NasiyahProgress('اكتمل تجهيز الملف', stageFraction: 1.0));
    return NasiyahPrepared.ok(imported.workspace!.id, imported.label,
        fileCount: imported.workspace!.baseline.length);
  }

  /// يحذف نسخة العمل المجهَّزة (إفراغ الناصية). يعيد true عند النجاح.
  Future<bool> discardPrepared(String workspaceId) async {
    try {
      final r = await _workspaces.discard(workspaceId);
      return r.ok;
    } catch (_) {
      return false;
    }
  }

  /// «نفّذ التطوير» على نسخة جهّزتها [prepareZip]. مسار واحد موحَّد:
  ///  * نموذج مهيّأ ← محرك F61 الكامل (تحليل + فحص كود + تعديل ملفات قائمة أو
  ///    إنشاء جديدة + اختبار/تحقق + ZIP وMD).
  ///  * لا نموذج ← وصفة ثابتة آمنة إن وُجد نقص لها (C58)؛ وإلا تقرير تشخيصي
  ///    يفصل السبب الحقيقي (لا نقص / لا نموذج / فشل تحليل) بدل رسالة عامة.
  /// حين لا تتوفر أدوات الاختبار يُقبل بديل ساكن معلَن ([limits] الافتراضية).
  Future<NasiyahLoadOutcome> developPrepared(
      NasiyahPrepared prepared, void Function(NasiyahProgress) onProgress,
      {NasiyahChangeGenerator? generator,
      NasiyahTestRunner? testRunner,
      NasiyahDevelopLimits? limits,
      NasiyahSettingsStore? settingsStore,
      NasiyahSecretStore? secretStore,
      NasiyahCancelToken? cancel,
      void Function(NasiyahConnectionStatus)? onConnection}) async {
    try {
      final wsId = prepared.workspaceId;
      if (wsId == null) {
        return const NasiyahLoadOutcome(NasiyahLoadStatus.failed,
            'لا ملف مجهَّز؛ اختر ZIP أولاً.');
      }
      final insp = await _workspaces.inspect(wsId);
      if (!insp.usable || insp.workspace == null) {
        return NasiyahLoadOutcome(NasiyahLoadStatus.failed,
            'نسخة العمل المجهَّزة لم تعد صالحة (${insp.reason}); أعد تجهيز الملف.',
            tag: wsId);
      }
      final ws = insp.workspace!;

      NasiyahChangeGenerator gen;
      if (generator != null) {
        gen = generator;
      } else {
        final settings =
            await (settingsStore ?? FileNasiyahSettingsStore()).load();
        final client = NasiyahModelClient(
          settings: settings,
          secrets: secretStore ?? FileNasiyahSecretStore(),
          onStatus: onConnection,
        );
        gen = await client.configurationError() == null
            ? LlmChangeGenerator(client: client)
            : const LocalRuleChangeGenerator();
      }
      final core = _analyzer?.evolution ?? NasiyahSelfEvolutionCore();
      final analyzer = NasiyahImportAnalyzer(
        workspaces: _workspaces,
        evolution: core,
        codeHealth: const NasiyahCodeHealthScanner(),
      );
      final developer = NasiyahDeveloper(
        workspaces: _workspaces,
        analyzer: analyzer,
        generator: gen,
        testRunner: testRunner ?? const FlutterTestRunner(),
        clock: _clock,
        limits: limits ?? const NasiyahDevelopLimits(allowUnexecutedTests: true),
        cancel: cancel,
      );

      if (generatorProvidesLogicalDevelopment(gen)) {
        return await developer.develop(ws, prepared.label, onProgress);
      }

      // لا نموذج: جرّب الوصفة الثابتة الآمنة أولاً (محرك C58 القائم).
      final recipeOutcome = await _updateOnWorkspace(
          ws, prepared.label, true, analyzer, core, onProgress);
      if (recipeOutcome.isSuccess) {
        return NasiyahLoadOutcome(recipeOutcome.status, recipeOutcome.message,
            tag: recipeOutcome.tag,
            savedTo: recipeOutcome.savedTo,
            artifacts: recipeOutcome.artifacts,
            warnings: [
              ...recipeOutcome.warnings,
              'تطوير بوصفة ثابتة (إنشاء ملفات فقط): تحقق بالبوابات والتحليل '
                  'اللاحق، ولم تُشغَّل اختبارات. اربط نموذجاً للتطوير المنطقي.',
            ],
            skippedStages: const ['test']);
      }
      if (recipeOutcome.status != NasiyahLoadStatus.noDevelopment) {
        return recipeOutcome;
      }
      // لا وصفة تنطبق: تقرير تشخيصي حقيقي بالنواقص المكتشفة وسبب عدم التطوير.
      final diag = await developer.develop(ws, prepared.label, onProgress);
      return NasiyahLoadOutcome(diag.status,
          'لا توجد وصفة ثابتة آمنة تنطبق، ولا نموذج مهيّأ للتطوير المنطقي.\n'
          '${diag.message}',
          tag: diag.tag,
          savedTo: diag.savedTo,
          artifacts: diag.artifacts,
          warnings: diag.warnings,
          skippedStages: diag.skippedStages);
    } catch (e) {
      return NasiyahLoadOutcome(
          NasiyahLoadStatus.failed, 'خطأ غير متوقع: ${redactSecrets(e.toString())}');
    }
  }

  /// F60 — «طوّر الكود»: دورة تطوير عامة وحقيقية عبر محرك التعديل
  /// ([NasiyahCodeEditor]) ومولّد التغييرات ([NasiyahChangeGenerator]) ومشغّل
  /// الاختبارات ([NasiyahTestRunner]). على عكس «حدّثني» (C58) الذي يطبّق وصفة
  /// «إنشاء فقط» ثابتة، يكتشف النقص ويقرأ سياق الملفات ويولّد تعديلات (إنشاء/
  /// تعديل) ويطبّقها داخل مساحة العمل المعزولة ويتحقق منها ويولّد اختباراً ويصدّر
  /// ZIP كاملاً وتقريراً. لا يرمي.
  Future<NasiyahLoadOutcome> developPreviousCode(
      void Function(NasiyahProgress) onProgress,
      {NasiyahChangeGenerator? generator,
      NasiyahTestRunner? testRunner,
      NasiyahDevelopLimits limits = const NasiyahDevelopLimits(),
      NasiyahSettingsStore? settingsStore,
      NasiyahSecretStore? secretStore,
      NasiyahCancelToken? cancel,
      void Function(NasiyahConnectionStatus)? onConnection}) async {
    // F61: المسار الافتراضي يستعمل نموذجاً حقيقياً إن كانت إعداداته مكتملة،
    // وإلا المولّد المحلي الذي يعيد «التطوير غير متاح» (تشخيص فقط).
    NasiyahChangeGenerator gen;
    if (generator != null) {
      gen = generator;
    } else {
      final settings =
          await (settingsStore ?? FileNasiyahSettingsStore()).load();
      final client = NasiyahModelClient(
        settings: settings,
        secrets: secretStore ?? FileNasiyahSecretStore(),
        onStatus: onConnection,
      );
      gen = await client.configurationError() == null
          ? LlmChangeGenerator(client: client)
          : const LocalRuleChangeGenerator();
    }
    final developer = NasiyahDeveloper(
      workspaces: _workspaces,
      analyzer: _analyzer ?? NasiyahImportAnalyzer(),
      generator: gen,
      testRunner: testRunner ?? const FlutterTestRunner(),
      clock: _clock,
      limits: limits,
      cancel: cancel,
    );
    final acquired = await _acquireWorkspace(onProgress);
    final stop = acquired.outcome;
    if (stop != null) return stop;
    return developer.develop(acquired.workspace!, acquired.label, onProgress);
  }

  /// آخر نسخة عمل مستوردة يدوياً وسليمة ولم تُعدَّل (تُستعمل دون إعادة اختيار
  /// الملف)، وإلا يُستورد ZIP جديد بالمسار المعتاد.
  Future<_Acquired> _acquireWorkspace(
      void Function(NasiyahProgress) onProgress) async {
    onProgress(const NasiyahProgress('جارٍ البحث عن نسخة العمل المستوردة…', stageFraction: 0.04));
    NasiyahWorkspace? best;
    for (final item in await _workspaces.list()) {
      final w = item.workspace;
      if (!item.usable || w == null) continue;
      if (!w.sourceLabel.startsWith(labelPrefix)) continue;
      if (w.changedFiles.isNotEmpty) continue;
      if (best == null || w.createdAt.compareTo(best.createdAt) > 0) best = w;
    }
    if (best != null) {
      final name = best.sourceLabel.substring(labelPrefix.length);
      return _Acquired(best, name.isEmpty ? 'project.zip' : name, true, null);
    }
    final imported = await _importWorkspace(onProgress);
    if (imported.outcome != null) {
      return _Acquired(null, '', false, imported.outcome);
    }
    return _Acquired(imported.workspace, imported.label, false, null);
  }

  /// نص الملف النسبي إلى جذر المستودع داخل نسخة العمل؛ null إن لم يكن موجوداً.
  /// موجود لكن غير مقروء كنص ← '' (يُعدّ موجوداً فلا يُكتب فوقه أبداً).
  String? _readWorkspaceText(NasiyahWorkspace ws, String rel) {
    final path = '${ws.filesPath}$_sep${rel.replaceAll('/', _sep)}';
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return null;
    }
    try {
      return File(path).readAsStringSync();
    } catch (_) {
      return '';
    }
  }

  /// بوابات حماية الأصل: الأصل المسجَّل لم يتغير، لا حذف ولا تعديل لأي ملف قائم،
  /// والمتغيّر هو الملفات الجديدة المعلنة فقط.
  List<NasiyahDevelopmentGate> _originGates(NasiyahWorkspace before,
      NasiyahWorkspace after, EvolutionDevelopmentRecipe recipe) {
    final baselineSame = after.baseline.length == before.baseline.length &&
        before.baseline.entries.every((e) => after.baseline[e.key] == e.value) &&
        after.sourceFingerprint == before.sourceFingerprint;
    final removed = <String>[];
    final altered = <String>[];
    for (final e in before.baseline.entries) {
      final now = after.current[e.key];
      if (now == null) {
        removed.add(e.key);
      } else if (now != e.value) {
        altered.add(e.key);
      }
    }
    final changed = after.changedFiles;
    final declared = recipe.files.keys.toList()..sort();
    final onlyDeclared = changed.length == declared.length &&
        List.generate(changed.length, (i) => changed[i] == declared[i])
            .every((same) => same) &&
        declared.every((p) => !before.baseline.containsKey(p));
    return [
      NasiyahDevelopmentGate(
          'الأصل المسجَّل لم يتغير (البصمة والملفات الأساسية)',
          baselineSame,
          baselineSame
              ? '${before.baseline.length} ملفاً بصمتها كما استُوردت'
              : 'سجل الأصل في نسخة العمل لا يطابق ما استُورد'),
      NasiyahDevelopmentGate(
          'لا حذف ولا تعديل لأي ملف قائم',
          removed.isEmpty && altered.isEmpty,
          removed.isEmpty && altered.isEmpty
              ? 'كل ملفات الأصل باقية بمحتواها'
              : 'حُذف: ${removed.join('، ')}؛ عُدّل: ${altered.join('، ')}'),
      NasiyahDevelopmentGate(
          'المتغيّر هو الملفات الجديدة المعلنة فقط',
          onlyDeclared,
          onlyDeclared ? declared.join('، ') : 'تغيّر: ${changed.join('، ')}'),
    ];
  }

  /// محتوى الملفات المكتوبة يطابق الوصفة حرفياً ويحوي علاماتها المطلوبة.
  NasiyahDevelopmentGate _contentGate(
      NasiyahWorkspace ws, EvolutionDevelopmentRecipe recipe) {
    final problems = <String>[];
    for (final item in recipe.files.entries) {
      String? text;
      try {
        text = File('${ws.filesPath}$_sep${item.key.replaceAll('/', _sep)}')
            .readAsStringSync();
      } catch (_) {}
      if (text == null) {
        problems.add('${item.key}: غير مقروء');
        continue;
      }
      if (text != item.value) problems.add('${item.key}: المحتوى لا يطابق الوصفة');
      for (final marker in recipe.requiredMarkers[item.key] ?? const <String>[]) {
        if (!text.contains(marker)) problems.add('${item.key}: ينقصه «$marker»');
      }
    }
    return NasiyahDevelopmentGate(
        'محتوى الملفات المولَّدة مطابق للوصفة وعلاماتها',
        problems.isEmpty,
        problems.isEmpty ? '${recipe.files.length} ملف' : problems.join('؛ '));
  }

  /// بوابات التحليل اللاحق: النقص أُغلق، لا قدرة موجودة فُقدت، لا نقص جديد.
  List<NasiyahDevelopmentGate> _analysisGates(NasiyahImportAnalysis pre,
      NasiyahImportAnalysis post, String gapId) {
    final postGaps = post.gaps;
    final postInventory = post.inventory;
    if (post.failed || postGaps == null || postInventory == null) {
      return [
        NasiyahDevelopmentGate(
            'التحليل اللاحق للنسخة المطوَّرة اكتمل',
            false,
            post.failed
                ? post.failure!
                : 'لم يكتمل الجرد أو اكتشاف النواقص بعد التطوير')
      ];
    }
    final preGapIds = {for (final g in pre.gaps!.gaps) g.id};
    final postGapIds = {for (final g in postGaps.gaps) g.id};
    final closed = !postGapIds.contains(gapId) &&
        (post.evolutionSync?.resolved.contains(gapId) ?? false);
    final newGaps = postGapIds.difference(preGapIds);
    final presentBefore = {for (final f in pre.inventory!.existing) f.id};
    final presentAfter = {for (final f in postInventory.existing) f.id};
    final lost = presentBefore.difference(presentAfter);
    return [
      NasiyahDevelopmentGate(
          'تحليل لاحق: النقص $gapId أُغلق بدليل',
          closed,
          closed
              ? 'غاب من تقرير النواقص وسُجّل إغلاقه بالدليل update:${post.workspaceId}'
              : 'ما زال النقص ظاهراً أو لم يُسجَّل إغلاقه'),
      NasiyahDevelopmentGate(
          'لا قدرة كانت موجودة فُقدت',
          lost.isEmpty,
          lost.isEmpty
              ? '${presentBefore.length} قدرة موجودة بقيت موجودة'
              : 'فُقدت: ${lost.join('، ')}'),
      NasiyahDevelopmentGate(
          'لم يظهر نقص جديد بعد التطوير',
          newGaps.isEmpty,
          newGaps.isEmpty ? 'لا نواقص جديدة' : 'ظهر: ${newGaps.join('، ')}'),
    ];
  }

  /// يبني ZIP من ملفات نسخة العمل الحالية (مع الجذر الأصلي للأرشيف إن وُجد) ثم
  /// يعيد فتحه بقارئ ZIP الموجود ويقارن كل عنصر ببصمة SHA-256 المسجَّلة.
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

  NasiyahLoadOutcome _gateFailure(
      String workspaceId, List<NasiyahDevelopmentGate> gates) {
    final failed = gates.where((g) => !g.passed).toList();
    final lines = [
      for (final g in gates) '${g.passed ? '✓' : '✗'} ${g.name}: ${g.detail}'
    ];
    return NasiyahLoadOutcome(
        NasiyahLoadStatus.failed,
        'لم يجتز التطوير ${failed.length} من ${gates.length} بوابات تحقق، فلم يُنشأ '
        'ZIP ولا تقرير. نسخة العمل المعزولة محفوظة للفحص ولم يُمسّ الأصل.\n'
        '${lines.join('\n')}',
        tag: workspaceId);
  }

  static String _notesText(List<String> notes) =>
      notes.isEmpty ? '' : '\n${notes.map((n) => '• $n').join('\n')}';

  static String _skippedText(List<EvolutionDevelopmentSkip> skipped) => skipped
          .isEmpty
      ? '\nلم تُكتشف نواقص في هذا الكود.'
      : '\n${skipped.map((s) => '• ${s.gapId}: ${s.reason}').join('\n')}';

  Future<void> _deleteFileQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// يحدد الملفات التي ستُستخرج ومسارها النسبي بعد إزالة المجلد الجذري الواحد
  /// (كما في أرشيفات zipball) وتجاهل `__MACOSX/`. لا يكتب شيئاً.
  _ExtractPlan _plan(ReleaseZipReader reader) {
    final files = <ReleaseZipEntry>[];
    for (final e in reader.entries) {
      if (e.name.startsWith('__MACOSX/')) continue;
      if (e.isDirectory) continue;
      files.add(e);
    }
    if (files.isEmpty) {
      return const _ExtractPlan.error('ملف ZIP فارغ: لا يحوي أي ملف.');
    }
    if (files.length > maxFiles) {
      return _ExtractPlan.error(
          'ملف ZIP يحوي ${files.length} ملفاً، وهو أكثر من الحد المسموح ($maxFiles).');
    }
    var total = 0;
    for (final e in files) {
      total += e.size;
      if (total > maxExtractedBytes) {
        return const _ExtractPlan.error(
            'حجم محتوى ZIP بعد الفك يتجاوز الحد المسموح؛ لم يُستخرج شيء.');
      }
    }
    // مجلد جذري واحد يضم كل الملفات؟ يُزال.
    final firstSegments = {for (final e in files) e.name.split('/').first};
    final strip = firstSegments.length == 1 &&
        files.every((e) => e.name.contains('/'));
    final prefix = strip ? '${firstSegments.first}/' : '';
    final mapped = <ReleaseZipEntry, String>{
      for (final e in files) e: e.name.substring(prefix.length),
    };
    final names = mapped.values.toSet();
    if (!projectMarkers.any(names.contains)) {
      return const _ExtractPlan.error(
          'هذا الملف لا يبدو مشروع إدريسي: لم يوجد pubspec.yaml (في الجذر أو '
          'داخل android_app). اختر ZIP المشروع الصحيح.');
    }
    return _ExtractPlan(mapped, total, strip ? firstSegments.first : null);
  }

  /// يستخرج عبر [ReleaseZipReader.readEntry] (يتحقق من الحجم و CRC-32). يعيد
  /// null عند النجاح أو نص الخطأ.
  Future<String?> _extract(ReleaseZipReader reader, _ExtractPlan plan,
      Directory root, void Function(NasiyahProgress) onProgress) async {
    final sep = Platform.pathSeparator;
    var done = 0;
    try {
      for (final item in plan.files.entries) {
        final entry = item.key;
        final rel = item.value;
        final out = File('${root.path}$sep${rel.replaceAll('/', sep)}');
        await out.parent.create(recursive: true);
        final sink = out.openWrite();
        try {
          await for (final chunk in reader.readEntry(entry)) {
            sink.add(chunk);
            done += chunk.length;
            onProgress(NasiyahProgress('جارٍ قراءة المشروع…',
                received: done, total: plan.totalBytes,
                stageFraction: plan.totalBytes <= 0 ? 0.65 :
                    (0.22 + (done / plan.totalBytes).clamp(0.0, 1.0) * 0.55)));
          }
        } finally {
          await sink.close();
        }
      }
    } on ReleaseZipException catch (e) {
      return 'ملف ZIP تالف أو غير آمن: ${e.message}';
    } on FileSystemException catch (e) {
      return 'تعذّر تجهيز ملفات المشروع: ${e.message}';
    }
    return null;
  }

  Future<void> _deleteQuietly(Directory? d) async {
    try {
      if (d != null && await d.exists()) await d.delete(recursive: true);
    } catch (_) {}
  }
}

class _ExtractPlan {
  const _ExtractPlan(this.files, this.totalBytes, this.rootFolder) : error = null;
  const _ExtractPlan.error(this.error)
      : files = const {},
        totalBytes = 0,
        rootFolder = null;

  final Map<ReleaseZipEntry, String> files;
  final int totalBytes;
  final String? error;

  /// المجلد الجذري الواحد الذي أُزيل عند الاستخراج (null إن لم يوجد).
  final String? rootFolder;
}

/// ملف ZIP جهّزه المستخدم (نسخة عمل معزولة جاهزة) أو سبب فشل التجهيز.
class NasiyahPrepared {
  const NasiyahPrepared.ok(String this.workspaceId, this.label,
      {this.fileCount = 0})
      : failure = null;
  const NasiyahPrepared.failed(NasiyahLoadOutcome this.failure)
      : workspaceId = null,
        label = '',
        fileCount = 0;

  /// معرّف نسخة العمل المعزولة (null عند فشل التجهيز).
  final String? workspaceId;

  /// اسم ملف ZIP كما اختاره المستخدم.
  final String label;
  final int fileCount;
  final NasiyahLoadOutcome? failure;
  bool get ok => workspaceId != null;
}

class _Imported {
  _Imported.ok(this.workspace, this.label) : outcome = null;
  _Imported.failure(this.outcome)
      : workspace = null,
        label = '';
  final NasiyahWorkspace? workspace;
  final String label;
  final NasiyahLoadOutcome? outcome;
}

class _Acquired {
  _Acquired(this.workspace, this.label, this.reused, this.outcome);
  final NasiyahWorkspace? workspace;
  final String label;
  final bool reused;
  final NasiyahLoadOutcome? outcome;
}

/// بوابة تحقق واحدة (اسمها ونتيجتها وتفصيلها) تُعرض في التقرير.
class NasiyahDevelopmentGate {
  const NasiyahDevelopmentGate(this.name, this.passed, this.detail);
  final String name;
  final bool passed;
  final String detail;
}

/// C58: اسم ZIP التالي بحسب اسم الملف المستورد: a1→a2، a9→a10، a09→a10، d→d2،
/// project.zip→project2.zip. يُعامَل الاسم بلا رقم نسخةً أولى. يُزال لاحق النسخ
/// المتصفح « (1)»، ويُستبدل ما لا يصلح في اسم ملف.
String nextZipFileName(String importedName) {
  var stem = importedName.trim();
  final slash = stem.lastIndexOf(RegExp(r'[\\/]'));
  if (slash >= 0) stem = stem.substring(slash + 1);
  if (stem.toLowerCase().endsWith('.zip')) {
    stem = stem.substring(0, stem.length - 4);
  }
  stem = stem.replaceAll(RegExp(r'\s*\(\d+\)$'), '').trim();
  stem = stem.replaceAll(RegExp(r'[\u0000-\u001f:*?"<>|]'), '_');
  if (stem.isEmpty) stem = 'project';
  final match = RegExp(r'^(.*?)(\d+)$').firstMatch(stem);
  if (match == null) return '${stem}2.zip';
  final digits = match.group(2)!;
  final next =
      (BigInt.parse(digits) + BigInt.one).toString().padLeft(digits.length, '0');
  return '${match.group(1)}$next.zip';
}

/// C58: تقرير التطوير (Markdown عربي) المرافق للـZIP الجديد. نصٌّ نقي بلا قرص.
String buildDevelopmentReportMd({
  required String importedName,
  required String newZipName,
  required String workspaceId,
  required String generatedAtUtc,
  required bool reusedWorkspace,
  required EvolutionDevelopmentSelection selection,
  required List<NasiyahDevelopmentGate> gates,
  required Map<String, String> addedFileHashes,
  required Map<String, int> addedFileBytes,
  required int originalFileCount,
  required int zipBytes,
  required List<String> closedGaps,
  String? archiveRoot,
}) {
  final recipe = selection.recipe;
  final b = StringBuffer();
  b.writeln('# تقرير التطوير — $newZipName');
  b.writeln();
  b.writeln('- الأصل المستورد: `$importedName`');
  b.writeln('- النسخة الجديدة: `$newZipName` (${_kb(zipBytes)})');
  b.writeln('- التاريخ (UTC): $generatedAtUtc');
  b.writeln('- مساحة العمل المعزولة: `$workspaceId`'
      '${reusedWorkspace ? ' (استُعملت نسخة العمل المستوردة سابقاً)' : ''}');
  if (archiveRoot != null) b.writeln('- المجلد الجذري في الأرشيف: `$archiveRoot/`');
  b.writeln();
  b.writeln('## الخلاصة');
  b.writeln();
  if (recipe == null) {
    b.writeln('لم يُطبَّق تطوير.');
  } else {
    b.writeln('طُبّق تطوير **واحد**: ${recipe.title}. '
        'أُضيف ${recipe.files.length} ملف جديد، ولم يُحذف أو يُعدَّل أي ملف من '
        'الأصل ($originalFileCount ملفاً).');
  }
  b.writeln();
  b.writeln('## النقص المستهلك ولماذا اختير');
  b.writeln();
  for (final line in selection.justification) {
    b.writeln('- $line');
  }
  if (closedGaps.isNotEmpty) {
    b.writeln('- أُغلق بدليل تحليل لاحق: ${closedGaps.join('، ')}');
  }
  b.writeln();
  b.writeln('## ما أُضيف');
  b.writeln();
  b.writeln('| الملف | الحجم (بايت) | SHA-256 |');
  b.writeln('|---|---|---|');
  for (final e in addedFileHashes.entries) {
    b.writeln('| `${e.key}` | ${addedFileBytes[e.key] ?? 0} | `${e.value}` |');
  }
  b.writeln();
  b.writeln('## الاختبارات وبوابات التحقق');
  b.writeln();
  for (final g in gates) {
    b.writeln('- ${g.passed ? '✓' : '✗'} ${g.name} — ${g.detail}');
  }
  b.writeln();
  b.writeln('## نواقص لم تُعالَج في هذا التشغيل');
  b.writeln();
  if (selection.skipped.isEmpty) {
    b.writeln('- لا شيء.');
  } else {
    for (final s in selection.skipped) {
      b.writeln('- `${s.gapId}`: ${s.reason}');
    }
  }
  b.writeln();
  b.writeln('## حماية الأصل');
  b.writeln();
  b.writeln('- ملفك الأصلي لم يُقرأ إلا عبر نسخة مؤقتة حُذفت بعد الاستيراد؛ لا مسار كتابة إليه.');
  b.writeln('- كل التعديل جرى داخل نسخة عمل معزولة، عبر `writeFile` الوحيد المسموح، '
      'وبصمات ملفات الأصل المسجَّلة تُقارَن ببصماتها بعد التطوير.');
  b.writeln('- التطوير «إنشاء فقط»: لا يكتب فوق ملف قائم ولا يحذف شيئاً.');
  b.writeln();
  b.writeln('## حدود صريحة');
  b.writeln();
  b.writeln('- فحوص التطبيق نصّية وبصمات وتحليل لاحق بوحدات الناصية نفسها؛ لم يُشغَّل '
      '`flutter analyze` ولا `flutter test` على النسخة الجديدة ولم يُبنَ APK.');
  b.writeln('- الملفات المضافة لا تُنفَّذ إلا على GitHub (مثل workflow الإصدار)؛ لم تُجرَّب هناك.');
  b.writeln('- ZIP الناتج مخزَّن بلا ضغط فحجمه أكبر من الأصل المضغوط؛ محتواه مطابق.');
  b.writeln();
  b.writeln('## الخطوة التالية');
  b.writeln();
  b.writeln('1. ارفع محتوى `$newZipName` إلى مستودع تجريبي أو فرع قبل المستودع الرئيسي.');
  b.writeln('2. اختبر الإضافة فعلياً (مثلاً: وسم تجريبي `v0.0.1` على المستودع التجريبي) '
      'وراجع النتيجة قبل الاعتماد.');
  b.writeln('3. شغّل «حدّثني لهذا الكود» على `$newZipName` لتحليل النتيجة واختيار التطوير التالي.');
  return b.toString();
}

String _kb(int bytes) => bytes < 1024 * 1024
    ? '${(bytes / 1024).toStringAsFixed(1)} KB'
    : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
