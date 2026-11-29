import 'dart:io';

import 'package:flutter/material.dart';

import 'code_release_downloader.dart'
    show
        NasiyahLoadOutcome,
        NasiyahLoadStatus,
        NasiyahOutputFile,
        NasiyahOutputKind,
        NasiyahProgress;
import '../idrici_design.dart' show IdriciColors;
import '../idrici_icons.dart';
import '../methods/method_directory.dart';
import '../saf/saf_models.dart';
import '../saf/saf_service.dart';
import 'manual_zip_loader.dart';
import 'nasiyah_import_analysis.dart';
import 'nasiyah_model_connection.dart';
import 'nasiyah_self_evolution_core.dart';

/// واجهة «الناصية»: أيقونة شمس (من محرك الأيقونات) وقائمة بزرين.
/// «حمّل كودي السابق» يفتح مستعرض ملفات Android لاختيار ZIP المشروع يدوياً،
/// يتحقق منه ثم يمرره إلى قارئ المشروع ومساحة العمل المعزولة (بلا GitHub)، ثم
/// يحلل النسخة المعزولة للقراءة فقط عبر وحدات الناصية القائمة (الجرد، الخطة،
/// التجارب، النواقص، الأساليب) ويعرض الملخص.
/// «حدّثني لهذا الكود» (C58): يستهلك النقص المكتشف في طابور التطور ويطبّق تطويراً
/// واحداً مبرَّراً داخل نسخة العمل المعزولة عبر `NasiyahManualZipLoader.updatePreviousCode`،
/// ثم تعرض النتيجة أيقونة ZIP للنسخة الجديدة وأيقونة MD لتقرير التطوير، ولكل
/// منهما زر حفظ إلى الهاتف (SAF).

const String nasiyahLoadPreviousLabel = 'حمّل كودي السابق';
const String nasiyahUpdateLabel = 'حدّثني لهذا الكود';
const String nasiyahDevelopLabel = 'طوّر الكود';

enum NasiyahAction { loadPrevious, update, develop }

typedef NasiyahLoadRunner = Future<NasiyahLoadOutcome> Function(
    void Function(NasiyahProgress) onProgress);

/// يحفظ ملفاً ناتجاً إلى الهاتف. يعيد null عند النجاح أو نص الخطأ.
typedef NasiyahFileSaver = Future<String?> Function(NasiyahOutputFile file);

class NasiyahSunButton extends StatefulWidget {
  const NasiyahSunButton(
      {super.key,
      this.loadRunner,
      this.updateRunner,
      this.developRunner,
      this.fileSaver,
      this.saf,
      this.methodDirectory,
      this.evolutionCore,
      this.settingsStore,
      this.secretStore,
      this.connectionClient});

  /// F61: تخزين إعدادات النموذج (بلا مفتاح) والمفتاح؛ الافتراضي ملفات خاصة
  /// بالتطبيق. [connectionClient] للاختبار (يُحقن عميل بعميل HTTP مزيف).
  final NasiyahSettingsStore? settingsStore;
  final NasiyahSecretStore? secretStore;
  final NasiyahModelClient Function(
      NasiyahModelSettings, NasiyahSecretStore)? connectionClient;

  /// للاختبار؛ الافتراضي [NasiyahManualZipLoader.loadPreviousCode] مع محلل
  /// الاستيراد [NasiyahImportAnalyzer].
  final NasiyahLoadRunner? loadRunner;

  /// للاختبار؛ الافتراضي [NasiyahManualZipLoader.updatePreviousCode] مع محلل
  /// الاستيراد وطابور التطور المشترك.
  final NasiyahLoadRunner? updateRunner;

  /// للاختبار؛ الافتراضي [NasiyahManualZipLoader.developPreviousCode] (F60):
  /// دورة تطوير عامة عبر محرك التعديل ومولّد التغييرات.
  final NasiyahLoadRunner? developRunner;

  /// للاختبار؛ الافتراضي حفظ عبر [SafService] في مجلد يختاره المستخدم.
  final NasiyahFileSaver? fileSaver;

  /// للاختبار؛ الافتراضي [SafService] الحقيقي.
  final SafService? saf;

  /// دليل الأساليب الحقيقي للتطبيق (مكتبة المستخدم)؛ يُمرَّر إلى التحليل كي
  /// لا تُقترح أساليب مسجَّلة أصلاً. null = الدليل الافتراضي (المدمج فقط).
  final MethodDirectory? methodDirectory;

  /// طابور التطور المشترك للتطبيق (نفسه الذي يغذّيه `UnifiedBrain`)؛ تدخله
  /// النواقص المكتشفة عند الاستيراد ويستهلكه «حدّثني». null = لا ربط في الاستيراد
  /// (السلوك السابق)، و«حدّثني» يستعمل طابوراً مؤقتاً لتشغيله وحده.
  final NasiyahSelfEvolutionCore? evolutionCore;

  static const Key buttonKey = Key('nasiyah_sun_button');
  static const Key modelSettingsKey = Key('nasiyah_model_settings');
  static const Key modelTestKey = Key('nasiyah_model_test');
  static const Key modelStatusKey = Key('nasiyah_model_status');
  static const Key progressKey = Key('nasiyah_progress');
  static const Key resultKey = Key('nasiyah_result');

  /// مفاتيح صفّي الملفين الناتجين (`zip` / `md`) وأيقونتيهما وزرّي حفظهما.
  static Key artifactKey(NasiyahOutputKind kind) =>
      Key('nasiyah_artifact_${_tag(kind)}');
  static Key iconKey(NasiyahOutputKind kind) => Key('nasiyah_icon_${_tag(kind)}');
  static Key saveKey(NasiyahOutputKind kind) => Key('nasiyah_save_${_tag(kind)}');

  static String _tag(NasiyahOutputKind kind) =>
      kind == NasiyahOutputKind.zip ? 'zip' : 'md';

  @override
  State<NasiyahSunButton> createState() => _NasiyahSunButtonState();
}

class _NasiyahSunButtonState extends State<NasiyahSunButton> {
  bool _busy = false;
  double? _loadFraction;
  double? _updateFraction;
  double? _developFraction;
  String _loadStatus = 'لم يتم تحميل كود';
  String _updateStatus = 'لم يبدأ التطوير';
  String _developStatus = 'لم يبدأ التطوير';
  String _modelStatus = 'لم يُختبر الاتصال بالنموذج';

  NasiyahSettingsStore get _settings =>
      widget.settingsStore ?? FileNasiyahSettingsStore();
  NasiyahSecretStore get _secrets =>
      widget.secretStore ?? FileNasiyahSecretStore();

  /// حوار إعدادات النموذج: المزود، العنوان، النموذج، المفتاح، المحاولات،
  /// المهلة، واختبار الاتصال. لا يُعرض المفتاح المحفوظ أبداً.
  Future<void> _openModelSettings() async {
    final current = await _settings.load();
    final hasKey = (await _secrets.read() ?? '').isNotEmpty;
    if (!mounted) return;
    var provider = current.provider;
    final url = TextEditingController(text: current.baseUrl);
    final model = TextEditingController(text: current.model);
    final key = TextEditingController();
    final retries = TextEditingController(text: '${current.maxRetries}');
    final timeout = TextEditingController(text: '${current.timeoutSeconds}');
    var dialogStatus =
        hasKey ? 'مفتاح محفوظ (لا يُعرض).' : 'لا مفتاح محفوظ.';
    var testing = false;
    NasiyahModelSettings build() => NasiyahModelSettings(
          provider: provider,
          baseUrl: url.text,
          model: model.text,
          maxRetries: int.tryParse(retries.text) ?? current.maxRetries,
          timeoutSeconds: int.tryParse(timeout.text) ?? current.timeoutSeconds,
        ).clamped();
    Future<void> save() async {
      await _settings.save(build());
      final k = key.text.trim();
      if (k.isNotEmpty) await _secrets.write(k);
    }

    await showDialog<void>(
      context: context,
      builder: (dctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, setD) => AlertDialog(
            key: NasiyahSunButton.modelSettingsKey,
            title: const Text('إعدادات نموذج الناصية'),
            content: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                DropdownButton<NasiyahModelProvider>(
                  isExpanded: true,
                  value: provider,
                  items: [
                    for (final p in NasiyahModelProvider.values)
                      DropdownMenuItem(value: p, child: Text(p.label)),
                  ],
                  onChanged: (v) => setD(() => provider = v ?? provider),
                ),
                TextField(
                    controller: url,
                    textDirection: TextDirection.ltr,
                    decoration: InputDecoration(
                        labelText: 'عنوان API',
                        hintText: provider.defaultBaseUrl)),
                TextField(
                    controller: model,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(labelText: 'النموذج')),
                TextField(
                    controller: key,
                    obscureText: true,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(
                        labelText: 'مفتاح API (اتركه فارغاً للإبقاء)')),
                TextField(
                    controller: retries,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: 'محاولات إعادة الاتصال (0–4)')),
                TextField(
                    controller: timeout,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: 'مهلة الطلب بالثواني (10–300)')),
                const SizedBox(height: 8),
                Text(dialogStatus, key: NasiyahSunButton.modelStatusKey),
              ]),
            ),
            actions: [
              TextButton(
                key: NasiyahSunButton.modelTestKey,
                onPressed: testing
                    ? null
                    : () async {
                        setD(() {
                          testing = true;
                          dialogStatus = 'جارٍ اختبار الاتصال…';
                        });
                        await save();
                        final s = build();
                        final client = widget.connectionClient != null
                            ? widget.connectionClient!(s, _secrets)
                            : NasiyahModelClient(settings: s, secrets: _secrets);
                        final r = await client.testConnection();
                        final text = r.ok
                            ? 'متصل بالنموذج ${s.model}.'
                            : 'فشل الاتصال: ${r.message}';
                        if (mounted) setState(() => _modelStatus = text);
                        setD(() {
                          testing = false;
                          dialogStatus = text;
                        });
                      },
                child: const Text('اختبار الاتصال'),
              ),
              TextButton(
                onPressed: () async {
                  await save();
                  if (mounted) {
                    setState(() => _modelStatus = 'حُفظت الإعدادات؛ لم يُختبر الاتصال.');
                  }
                  if (dctx.mounted) Navigator.of(dctx).pop();
                },
                child: const Text('حفظ'),
              ),
              TextButton(
                onPressed: () => Navigator.of(dctx).pop(),
                child: const Text('إغلاق'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _loadPrevious() {
    final runner = widget.loadRunner ??
        NasiyahManualZipLoader(
          analyzer: NasiyahImportAnalyzer(
              methods: widget.methodDirectory, evolution: widget.evolutionCore),
        ).loadPreviousCode;
    return _runWithDialogs(
        title: nasiyahLoadPreviousLabel,
        successTitle: 'تم بنجاح',
        runner: runner);
  }

  Future<void> _update() {
    final runner = widget.updateRunner ??
        NasiyahManualZipLoader(
          analyzer: NasiyahImportAnalyzer(
              methods: widget.methodDirectory,
              evolution: widget.evolutionCore ?? NasiyahSelfEvolutionCore()),
        ).updatePreviousCode;
    return _runWithDialogs(
        title: nasiyahUpdateLabel,
        successTitle: 'تم التطوير بنجاح',
        runner: runner);
  }

  Future<void> _develop() {
    final NasiyahLoadRunner runner = widget.developRunner ??
        (onProgress) => NasiyahManualZipLoader(
              analyzer: NasiyahImportAnalyzer(
                  methods: widget.methodDirectory,
                  evolution: widget.evolutionCore ?? NasiyahSelfEvolutionCore()),
            ).developPreviousCode(onProgress,
                settingsStore: _settings, secretStore: _secrets);
    return _runWithDialogs(
        title: nasiyahDevelopLabel,
        successTitle: 'اكتمل التطوير — نسخة مرشَّحة للمراجعة فقط',
        runner: runner);
  }

  Future<void> _runWithDialogs({
    required String title,
    required String successTitle,
    required NasiyahLoadRunner runner,
  }) async {
    if (_busy) return;
    _busy = true;
    final progress = ValueNotifier<NasiyahProgress>(
        const NasiyahProgress('جارٍ البدء…'));
    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            key: NasiyahSunButton.progressKey,
            title: Text(title),
            content: ValueListenableBuilder<NasiyahProgress>(
              valueListenable: progress,
              builder: (_, p, __) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(p.label),
                  const SizedBox(height: 12),
                  LinearProgressIndicator(value: p.fraction),
                  if (p.fraction != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('${(p.fraction! * 100).round()}%'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    NasiyahLoadOutcome outcome;
    try {
      outcome = await runner((p) {
        progress.value = p;
        if (mounted) setState(() {
          if (title == nasiyahLoadPreviousLabel) { _loadFraction = p.fraction; _loadStatus = p.label; }
          else if (title == nasiyahDevelopLabel) { _developFraction = p.fraction; _developStatus = p.label; }
          else { _updateFraction = p.fraction; _updateStatus = p.label; }
        });
      });
    } catch (e) {
      outcome = NasiyahLoadOutcome(
          NasiyahLoadStatus.failed, 'خطأ غير متوقع: $e');
    }
    progress.dispose();
    _busy = false;
    if (mounted) setState(() {
      if (title == nasiyahLoadPreviousLabel) { _loadFraction = outcome.isSuccess ? 1 : null; _loadStatus = outcome.message; }
      else if (title == nasiyahDevelopLabel) { _developFraction = outcome.isSuccess ? 1 : null; _developStatus = outcome.message; }
      else { _updateFraction = outcome.isSuccess ? 1 : null; _updateStatus = outcome.message; }
    });
    if (!mounted) return;
    navigator.pop(); // إغلاق نافذة التقدم
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: NasiyahSunButton.resultKey,
          title: Text(outcome.isSuccess ? successTitle : 'لم يكتمل'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(outcome.message),
                if (outcome.artifacts.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  for (final file in outcome.artifacts)
                    _NasiyahArtifactTile(file: file, onSave: _saveToPhone),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('حسناً'),
            ),
          ],
        ),
      ),
    );
  }

  /// يحفظ [file] إلى الهاتف: المجلد المختار سابقاً إن بقي صالحاً، وإلا يُطلب من
  /// المستخدم اختيار مجلد (مرة واحدة تكفي للملفين). يعيد null عند النجاح.
  Future<String?> _saveToPhone(NasiyahOutputFile file) async {
    final custom = widget.fileSaver;
    if (custom != null) return custom(file);
    if (!File(file.path).existsSync()) {
      return 'الملف لم يعد موجوداً داخل التطبيق؛ أعد تشغيل «$nasiyahUpdateLabel».';
    }
    final saf = widget.saf ?? SafService();
    String? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      String? uri;
      if (attempt == 0) {
        final status = await saf.getStatus();
        if (status.isUsable) uri = status.uri;
      }
      if (uri == null) {
        final pick = await saf.selectFolder();
        if (pick.state == SafStorageState.cancelled) {
          return 'أُلغي اختيار المجلد؛ لم يُحفظ الملف.';
        }
        if (pick.state != SafStorageState.selected || pick.uri == null) {
          return 'تعذّر اختيار المجلد: ${pick.message}';
        }
        uri = pick.uri;
      }
      final target = uri;
      if (target == null) return 'تعذّر اختيار المجلد.';
      final written = await saf.writeFile(target, file.fileName, file.path,
          mimeType: file.mimeType);
      if (written.ok) return null;
      lastError = 'تعذّر حفظ الملف: ${written.message}';
    }
    return lastError;
  }

  Widget _progressSection(String heading, String status, double? fraction, {required bool enabled, required VoidCallback action}) {
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ElevatedButton(onPressed: enabled ? action : null, child: Text(heading)),
      const SizedBox(height: 8),
      Text(status, maxLines: 3, overflow: TextOverflow.ellipsis),
      const SizedBox(height: 6),
      LinearProgressIndicator(value: fraction),
      if (fraction != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text('${(fraction * 100).round()}%')),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: NasiyahSunButton.buttonKey,
      tooltip: 'الناصية',
      padding: EdgeInsets.zero,
      icon: const IdriciIcon(IdriciIcons.sun, size: 24, color: IdriciColors.accent),
      onPressed: () => showDialog<void>(
        context: context,
        builder: (panelContext) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('الناصية — التطوير'),
            content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
              _progressSection(nasiyahLoadPreviousLabel, _loadStatus, _loadFraction, enabled: !_busy, action: _loadPrevious),
              const SizedBox(height: 20),
              _progressSection('نفّذ تطوير', _updateStatus, _updateFraction, enabled: !_busy, action: _update),
              const SizedBox(height: 20),
              _progressSection(nasiyahDevelopLabel, _developStatus, _developFraction, enabled: !_busy, action: _develop),
              const SizedBox(height: 12),
              OutlinedButton(
                  onPressed: _busy ? null : _openModelSettings,
                  child: const Text('إعدادات النموذج')),
              Text(_modelStatus, maxLines: 3, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 12),
              const Text('«طوّر الكود» يحلل المشروع ويطلب من نموذج حقيقي تعديلاً لكل نقص، ويطبّقه داخل مساحة معزولة، ويشغّل الاختبارات ويصلح الفشل ضمن حدود، ولا يُغلق نقصاً إلا بدليل. بلا نموذج متصل: تقرير تشخيصي فقط. الناتج مرشَّح للمراجعة وغير معتمد.'),
            ])),
            actions: [TextButton(onPressed: () => Navigator.of(panelContext).pop(), child: const Text('إغلاق'))],
          ),
        ),
      ),
    );
  }

}

/// صفّ ملف ناتج: أيقونة ZIP للنسخة الجديدة أو MD للتقرير، واسم الملف وحجمه، وزر
/// حفظ إلى الهاتف تظهر عليه علامة ✓ بعد النجاح أو سبب الفشل.
class _NasiyahArtifactTile extends StatefulWidget {
  const _NasiyahArtifactTile({required this.file, required this.onSave});

  final NasiyahOutputFile file;
  final NasiyahFileSaver onSave;

  @override
  State<_NasiyahArtifactTile> createState() => _NasiyahArtifactTileState();
}

class _NasiyahArtifactTileState extends State<_NasiyahArtifactTile> {
  bool _saving = false;
  bool _saved = false;
  String? _error;

  Future<void> _save() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    String? error;
    try {
      error = await widget.onSave(widget.file);
    } catch (e) {
      error = 'خطأ غير متوقع: $e';
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _saved = error == null;
      _error = error;
    });
  }

  static String _size(int bytes) => bytes < 1024 * 1024
      ? '${(bytes / 1024).toStringAsFixed(1)} KB'
      : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  @override
  Widget build(BuildContext context) {
    final kind = widget.file.kind;
    final isZip = kind == NasiyahOutputKind.zip;
    return ListTile(
      key: NasiyahSunButton.artifactKey(kind),
      contentPadding: EdgeInsets.zero,
      leading: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IdriciIcon(isZip ? IdriciIcons.folderZip : IdriciIcons.document,
              key: NasiyahSunButton.iconKey(kind),
              size: 30,
              color: IdriciColors.accent),
          Text(isZip ? 'ZIP' : 'MD',
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
        ],
      ),
      title: Text(widget.file.fileName,
          textDirection: TextDirection.ltr, textAlign: TextAlign.start),
      subtitle: Text(_error ??
          (_saved
              ? 'تم الحفظ إلى الهاتف'
              : '${isZip ? 'النسخة الجديدة' : 'تقرير التطوير'} — ${_size(widget.file.sizeBytes)}')),
      trailing: _saving
          ? const SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : IconButton(
              key: NasiyahSunButton.saveKey(kind),
              tooltip: 'حفظ إلى الهاتف',
              icon: IdriciIcon(
                  _saved ? IdriciIcons.checkCircleFilled : IdriciIcons.download,
                  color: _saved ? IdriciColors.ok : null),
              onPressed: _save,
            ),
    );
  }
}
