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
import 'nasiyah_code_health_scanner.dart';
import 'nasiyah_import_analysis.dart';
import 'nasiyah_model_connection.dart';
import 'nasiyah_self_evolution_core.dart';

/// واجهة «الناصية»: أيقونة شمس تفتح لوحة من ثلاثة أقسام متتابعة.
///
///  1. «حمّل كودي السابق»: زر اختيار ZIP من الهاتف ← فحص صلاحيته وتجهيزه في
///     مساحة عمل معزولة (تقدم حقيقي = نسبة الاستخراج الفعلية). عند النجاح يظهر
///     اسم الملف بعلامة صح خضراء وأيقونة صغيرة لحذفه وإفراغ الناصية.
///  2. «نفّذ التطوير»: معطّل حتى ينجح التجهيز. يعرض المراحل الفعلية التي تبلّغ
///     بها وحدة التطوير نفسها (التحليل، اكتشاف النواقص، اختيار التطوير،
///     التعديل، الاختبار، التحقق، إنشاء الملفات) وخط تقدم من نسب المراحل
///     الحقيقية فقط؛ لا تقدم وهمياً، والمرحلة التي لم تُنفَّذ (مثل الاختبار
///     حين لا تتوفر أدواته) تظهر بعلامة تنبيه لا بعلامة نجاح.
///  3. «حمّل كودي الجديد»: يظهر بعد نجاح التطوير وإنشاء ZIP وMD والتحقق منهما،
///     ويفتح نافذة مستقلة لحفظ الملفين إلى الهاتف (SAF) وزر رجوع.
///
/// حالة اللوحة في [NasiyahPanelController] (لا في الحوار)، فيستمر العمل ويُحدَّث
/// العرض حتى لو أُغلقت اللوحة وأُعيد فتحها. (إصلاح: كانت اللوحة القديمة حواراً
/// لا يُعاد بناؤه، فلا يتحدث تقدمه أبداً.)
///
/// ثوابت قديمة محفوظة لأن جرد الناصية (inventory_spec.json) يفحص هذا الملف:
/// [nasiyahLoadPreviousLabel] و[NasiyahAction].

const String nasiyahLoadPreviousLabel = 'حمّل كودي السابق';
const String nasiyahPickZipLabel = 'اختيار ZIP من الهاتف';
const String nasiyahDevelopLabel = 'نفّذ التطوير';
const String nasiyahNewCodeLabel = 'حمّل كودي الجديد';
const String nasiyahUpdateLabel = 'حدّثني لهذا الكود';

enum NasiyahAction { loadPrevious, update, develop }

/// ربط الإجراءات بتسمياتها (وثيقة ظاهرة؛ «حدّثني» القديم صار جزءاً من التطوير).
const Map<NasiyahAction, String> nasiyahActionLabels = {
  NasiyahAction.loadPrevious: nasiyahLoadPreviousLabel,
  NasiyahAction.update: nasiyahUpdateLabel,
  NasiyahAction.develop: nasiyahDevelopLabel,
};

/// مراحل التطوير كما تظهر للمستخدم، بالترتيب (المعرّف = ما تبلّغ به الوحدة).
const List<({String id, String title})> nasiyahStages = [
  (id: 'analysis', title: 'التحليل'),
  (id: 'gaps', title: 'اكتشاف النواقص'),
  (id: 'select', title: 'اختيار التطوير'),
  (id: 'edit', title: 'التعديل'),
  (id: 'test', title: 'الاختبار'),
  (id: 'verify', title: 'التحقق'),
  (id: 'files', title: 'إنشاء الملفات'),
];

typedef NasiyahPrepareRunner = Future<NasiyahPrepared> Function(
    void Function(NasiyahProgress) onProgress);
typedef NasiyahDiscardRunner = Future<bool> Function(String workspaceId);
typedef NasiyahPreparedDevelopRunner = Future<NasiyahLoadOutcome> Function(
    NasiyahPrepared prepared, void Function(NasiyahProgress) onProgress);

/// يحفظ ملفاً ناتجاً إلى الهاتف. يعيد null عند النجاح أو نص الخطأ.
typedef NasiyahFileSaver = Future<String?> Function(NasiyahOutputFile file);

enum NasiyahStageState { pending, active, done, skipped, failed }

/// حالة لوحة الناصية (تجهيز + تطوير). لا تعرض إلا ما أبلغت به الوحدات المنفِّذة.
class NasiyahPanelController extends ChangeNotifier {
  NasiyahPanelController({
    required this.prepareRunner,
    required this.discardRunner,
    required this.developRunner,
  }) {
    _resetStages();
  }

  final NasiyahPrepareRunner prepareRunner;
  final NasiyahDiscardRunner discardRunner;
  final NasiyahPreparedDevelopRunner developRunner;

  bool _disposed = false;

  // --- التجهيز ---
  bool preparing = false;
  double? prepareFraction;
  String prepareLabel = '';
  String? prepareError;
  NasiyahPrepared? prepared;

  // --- التطوير ---
  bool developing = false;
  double? developFraction;
  String developLabel = '';
  NasiyahLoadOutcome? outcome;
  final Map<String, NasiyahStageState> stages = {};
  String? _currentStage;

  bool get busy => preparing || developing;
  bool get isPrepared => prepared != null && prepared!.ok;
  bool get canDevelop => isPrepared && !busy && !developSucceeded;
  bool get developSucceeded => outcome?.isSuccess ?? false;

  /// ZIP وMD كلاهما موجود في النتيجة الناجحة (شرط ظهور «حمّل كودي الجديد»).
  bool get hasVerifiedArtifacts {
    final o = outcome;
    if (o == null || !o.isSuccess) return false;
    final kinds = {for (final a in o.artifacts) a.kind};
    return kinds.contains(NasiyahOutputKind.zip) &&
        kinds.contains(NasiyahOutputKind.markdown);
  }

  void _resetStages() {
    stages
      ..clear()
      ..addAll({for (final s in nasiyahStages) s.id: NasiyahStageState.pending});
    _currentStage = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> pickZip() async {
    if (busy || isPrepared) return;
    preparing = true;
    prepareError = null;
    prepareFraction = null; // غير قابل للقياس حتى يبدأ الاستخراج
    prepareLabel = 'جارٍ فتح مستعرض الملفات…';
    _notify();
    NasiyahPrepared result;
    try {
      result = await prepareRunner((p) {
        prepareFraction = p.fraction;
        prepareLabel = p.label;
        _notify();
      });
    } catch (e) {
      result = NasiyahPrepared.failed(
          NasiyahLoadOutcome(NasiyahLoadStatus.failed, 'خطأ غير متوقع: $e'));
    }
    preparing = false;
    if (result.ok) {
      prepared = result;
      prepareFraction = 1;
      prepareLabel = 'اكتمل التجهيز';
      outcome = null;
      developFraction = null;
      developLabel = '';
      _resetStages();
    } else {
      final f = result.failure;
      prepareFraction = null;
      prepareError =
          f == null || f.status == NasiyahLoadStatus.cancelled ? null : f.message;
    }
    _notify();
  }

  Future<void> develop() async {
    final p = prepared;
    if (p == null || !canDevelop) return;
    developing = true;
    outcome = null;
    developFraction = 0;
    developLabel = 'جارٍ البدء…';
    _resetStages();
    _notify();
    NasiyahLoadOutcome result;
    try {
      result = await developRunner(p, _onDevelopProgress);
    } catch (e) {
      result = NasiyahLoadOutcome(
          NasiyahLoadStatus.failed, 'خطأ غير متوقع: $e');
    }
    developing = false;
    outcome = result;
    if (result.isSuccess) {
      // نجح: كل مرحلة تُعدّ منجزة إلا ما صرّحت النتيجة بأنه لم يُنفَّذ.
      for (final s in nasiyahStages) {
        stages[s.id] = result.skippedStages.contains(s.id)
            ? NasiyahStageState.skipped
            : NasiyahStageState.done;
      }
      developFraction = 1;
    } else {
      final cur = _currentStage;
      if (cur != null && stages[cur] == NasiyahStageState.active) {
        stages[cur] = NasiyahStageState.failed;
      }
    }
    developLabel = result.message;
    _notify();
  }

  void _onDevelopProgress(NasiyahProgress p) {
    final stage = p.stage;
    if (stage != null && stages.containsKey(stage) && stage != _currentStage) {
      final cur = _currentStage;
      if (cur != null && stages[cur] == NasiyahStageState.active) {
        stages[cur] = NasiyahStageState.done;
      }
      stages[stage] = NasiyahStageState.active;
      _currentStage = stage;
    }
    final f = p.fraction;
    if (f != null && (developFraction == null || f > developFraction!)) {
      developFraction = f; // قيم حقيقية فقط؛ لا نعرض تراجعاً بين دورات النواقص
    }
    developLabel = p.label;
    _notify();
  }

  /// يحذف الملف المجهَّز ويفرغ الناصية. false عند تعذّر الحذف (تبقى الحالة).
  Future<bool> discard() async {
    if (busy) return false;
    final id = prepared?.workspaceId;
    if (id != null) {
      bool ok;
      try {
        ok = await discardRunner(id);
      } catch (_) {
        ok = false;
      }
      if (!ok) {
        prepareError = 'تعذّر حذف الملف المجهَّز؛ لم يُفرَّغ شيء.';
        _notify();
        return false;
      }
    }
    prepared = null;
    prepareError = null;
    prepareFraction = null;
    prepareLabel = '';
    outcome = null;
    developFraction = null;
    developLabel = '';
    _resetStages();
    _notify();
    return true;
  }
}

class NasiyahSunButton extends StatefulWidget {
  const NasiyahSunButton(
      {super.key,
      this.prepareRunner,
      this.discardRunner,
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

  /// للاختبار؛ الافتراضي [NasiyahManualZipLoader.prepareZip].
  final NasiyahPrepareRunner? prepareRunner;

  /// للاختبار؛ الافتراضي [NasiyahManualZipLoader.discardPrepared].
  final NasiyahDiscardRunner? discardRunner;

  /// للاختبار؛ الافتراضي [NasiyahManualZipLoader.developPrepared]: محرك F61
  /// (تعديل ملفات قائمة أو إنشاء جديدة) مع احتياط الوصفة الثابتة بلا نموذج.
  final NasiyahPreparedDevelopRunner? developRunner;

  /// للاختبار؛ الافتراضي حفظ عبر [SafService] في مجلد يختاره المستخدم.
  final NasiyahFileSaver? fileSaver;

  /// للاختبار؛ الافتراضي [SafService] الحقيقي.
  final SafService? saf;

  /// دليل الأساليب الحقيقي للتطبيق (مكتبة المستخدم)؛ يُمرَّر إلى التحليل كي
  /// لا تُقترح أساليب مسجَّلة أصلاً. null = الدليل الافتراضي (المدمج فقط).
  final MethodDirectory? methodDirectory;

  /// طابور التطور المشترك للتطبيق (نفسه الذي يغذّيه `UnifiedBrain`)؛ تدخله
  /// النواقص المكتشفة عند التحليل. null = طابور مؤقت لهذا التشغيل.
  final NasiyahSelfEvolutionCore? evolutionCore;

  static const Key buttonKey = Key('nasiyah_sun_button');
  static const Key panelKey = Key('nasiyah_panel');
  static const Key modelSettingsKey = Key('nasiyah_model_settings');
  static const Key modelTestKey = Key('nasiyah_model_test');
  static const Key modelStatusKey = Key('nasiyah_model_status');
  static const Key progressKey = Key('nasiyah_progress');
  static const Key resultKey = Key('nasiyah_result');
  static const Key pickKey = Key('nasiyah_pick_zip');
  static const Key preparedKey = Key('nasiyah_prepared');
  static const Key prepareProgressKey = Key('nasiyah_prepare_progress');
  static const Key prepareErrorKey = Key('nasiyah_prepare_error');
  static const Key deleteKey = Key('nasiyah_delete_zip');
  static const Key developKey = Key('nasiyah_develop');
  static const Key developProgressKey = Key('nasiyah_develop_progress');
  static const Key newCodeKey = Key('nasiyah_new_code');
  static const Key newCodeDialogKey = Key('nasiyah_new_code_dialog');
  static const Key backKey = Key('nasiyah_back');
  static Key stageKey(String id) => Key('nasiyah_stage_$id');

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
  final ValueNotifier<String> _modelStatus =
      ValueNotifier<String>('لم يُختبر الاتصال بالنموذج');
  late final NasiyahManualZipLoader _loader;
  late final NasiyahPanelController _controller;

  NasiyahSettingsStore get _settings =>
      widget.settingsStore ?? FileNasiyahSettingsStore();
  NasiyahSecretStore get _secrets =>
      widget.secretStore ?? FileNasiyahSecretStore();

  @override
  void initState() {
    super.initState();
    // فحص الكود مفعَّل: اكتشاف النواقص لا يقتصر على كتالوج ثابت.
    _loader = NasiyahManualZipLoader(
      analyzer: NasiyahImportAnalyzer(
          methods: widget.methodDirectory,
          evolution: widget.evolutionCore ?? NasiyahSelfEvolutionCore(),
          codeHealth: const NasiyahCodeHealthScanner()),
    );
    _controller = NasiyahPanelController(
      prepareRunner: widget.prepareRunner ?? _loader.prepareZip,
      discardRunner: widget.discardRunner ?? _loader.discardPrepared,
      developRunner: widget.developRunner ??
          (prepared, onProgress) => _loader.developPrepared(prepared, onProgress,
              settingsStore: _settings, secretStore: _secrets),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    _modelStatus.dispose();
    super.dispose();
  }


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
                        if (mounted) _modelStatus.value = text;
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
                    _modelStatus.value = 'حُفظت الإعدادات؛ لم يُختبر الاتصال.';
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

  void _openPanel() {
    Navigator.of(context).push(MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          key: NasiyahSunButton.panelKey,
          appBar: AppBar(title: const Text('الناصية — التطوير')),
          body: AnimatedBuilder(
            animation: Listenable.merge([_controller, _modelStatus]),
            builder: (ctx, _) => _panelBody(ctx),
          ),
        ),
      ),
    ));
  }

  Widget _card(List<Widget> children) => Card(
        margin: const EdgeInsets.only(bottom: 14),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
      );

  Widget _stateIcon(NasiyahStageState s, {double size = 22}) {
    switch (s) {
      case NasiyahStageState.active:
        return Icon(Icons.hourglass_top, size: size, color: IdriciColors.accent);
      case NasiyahStageState.done:
        return Icon(Icons.check_circle, size: size, color: Colors.green);
      case NasiyahStageState.skipped:
        return Icon(Icons.error_outline, size: size, color: Colors.amber.shade800);
      case NasiyahStageState.failed:
        return Icon(Icons.cancel, size: size, color: Colors.red);
      case NasiyahStageState.pending:
        return Icon(Icons.radio_button_unchecked, size: size, color: Colors.grey);
    }
  }

  Widget _panelBody(BuildContext context) {
    final c = _controller;
    final o = c.outcome;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // ------------------------------------------------ 1) حمّل كودي السابق
        _card([
          const Text(nasiyahLoadPreviousLabel,
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
          const SizedBox(height: 10),
          if (!c.isPrepared)
            ElevatedButton.icon(
              key: NasiyahSunButton.pickKey,
              onPressed: c.busy ? null : c.pickZip,
              icon: const Icon(Icons.folder_open),
              label: const Text(nasiyahPickZipLabel),
            ),
          if (c.preparing) ...[
            const SizedBox(height: 10),
            Row(children: [
              _stateIcon(NasiyahStageState.active),
              const SizedBox(width: 8),
              Expanded(child: Text(c.prepareLabel)),
            ]),
            const SizedBox(height: 6),
            LinearProgressIndicator(
                key: NasiyahSunButton.prepareProgressKey,
                value: c.prepareFraction),
            if (c.prepareFraction != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('${(c.prepareFraction! * 100).round()}%'),
              ),
          ],
          if (c.isPrepared)
            Row(key: NasiyahSunButton.preparedKey, children: [
              _stateIcon(NasiyahStageState.done),
              const SizedBox(width: 8),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(c.prepared!.label,
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text('جاهز للتطوير — ${c.prepared!.fileCount} ملفاً',
                      style: const TextStyle(fontSize: 12)),
                ]),
              ),
              IconButton(
                key: NasiyahSunButton.deleteKey,
                tooltip: 'حذف الملف وإفراغ الناصية',
                iconSize: 20,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.delete_outline),
                onPressed: c.busy ? null : () => c.discard(),
              ),
            ]),
          if (c.prepareError != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(c.prepareError!,
                  key: NasiyahSunButton.prepareErrorKey,
                  style: const TextStyle(color: Colors.red)),
            ),
        ]),

        // ----------------------------------------------------- 2) نفّذ التطوير
        _card([
          ElevatedButton(
            key: NasiyahSunButton.developKey,
            onPressed: c.canDevelop ? c.develop : null,
            child: const Text(nasiyahDevelopLabel),
          ),
          if (!c.isPrepared)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('جهّز ملف ZIP أولاً.', style: TextStyle(fontSize: 12)),
            ),
          if (c.developing || o != null) ...[
            const SizedBox(height: 10),
            for (final s in nasiyahStages)
              Padding(
                key: NasiyahSunButton.stageKey(s.id),
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  _stateIcon(c.stages[s.id] ?? NasiyahStageState.pending),
                  const SizedBox(width: 8),
                  Text(s.title),
                  if (c.stages[s.id] == NasiyahStageState.skipped)
                    const Text(' — لم يُنفَّذ (أداة غير متوفرة)',
                        style: TextStyle(fontSize: 12)),
                ]),
              ),
            const SizedBox(height: 8),
            LinearProgressIndicator(
                key: NasiyahSunButton.developProgressKey,
                value: c.developFraction),
            if (c.developFraction != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('${(c.developFraction! * 100).round()}%'),
              ),
            if (c.developing)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(c.developLabel,
                    maxLines: 6, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12)),
              ),
          ],
          if (o != null && !c.developing) ...[
            const SizedBox(height: 10),
            Text(o.message, key: NasiyahSunButton.resultKey),
            for (final w in o.warnings)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(Icons.warning_amber, size: 18, color: Colors.amber.shade800),
                  const SizedBox(width: 6),
                  Expanded(child: Text(w, style: const TextStyle(fontSize: 12))),
                ]),
              ),
            if (!o.isSuccess && o.artifacts.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final f in o.artifacts)
                _NasiyahArtifactTile(file: f, onSave: _saveToPhone),
            ],
          ],
        ]),

        // ------------------------------------------- 3) حمّل كودي الجديد
        if (c.hasVerifiedArtifacts)
          _card([
            FilledButton.icon(
              key: NasiyahSunButton.newCodeKey,
              onPressed: () => _openNewCode(context, o!),
              icon: const Icon(Icons.download),
              label: const Text(nasiyahNewCodeLabel),
            ),
          ]),

        OutlinedButton(
            onPressed: c.busy ? null : _openModelSettings,
            child: const Text('إعدادات النموذج')),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(_modelStatus.value,
              maxLines: 3, overflow: TextOverflow.ellipsis),
        ),
        const SizedBox(height: 12),
        const Text(
            '«نفّذ التطوير» يحلل المشروع ويفحص الكود نفسه (أعطال الربط، الملفات غير '
            'المرتبطة، الوظائف الناقصة) ثم يعدّل ملفات قائمة أو ينشئ ملفات جديدة عبر '
            'نموذج متصل داخل مساحة معزولة، ولا يُغلق نقصاً إلا بدليل. بلا نموذج: وصفة '
            'ثابتة آمنة إن انطبقت، وإلا تقرير تشخيصي بالسبب الحقيقي. الناتج مرشَّح '
            'للمراجعة وغير معتمد، ولا يُرفع إلى أي مكان تلقائياً.',
            style: TextStyle(fontSize: 12)),
      ],
    );
  }

  /// نافذة مستقلة: تنزيل ZIP للكود المحدَّث وMD للتقرير + رجوع.
  Future<void> _openNewCode(BuildContext context, NasiyahLoadOutcome o) {
    return showDialog<void>(
      context: context,
      builder: (dctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: NasiyahSunButton.newCodeDialogKey,
          title: const Text(nasiyahNewCodeLabel),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final f in o.artifacts)
                  _NasiyahArtifactTile(file: f, onSave: _saveToPhone),
                const SizedBox(height: 8),
                const Text('النسخة مرشَّحة للمراجعة فقط وغير معتمدة.',
                    style: TextStyle(fontSize: 12)),
                for (final w in o.warnings)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(w, style: const TextStyle(fontSize: 12)),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              key: NasiyahSunButton.backKey,
              onPressed: () => Navigator.of(dctx).pop(),
              child: const Text('رجوع'),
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
      return 'الملف لم يعد موجوداً داخل التطبيق؛ أعد تشغيل «$nasiyahDevelopLabel».';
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

  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: NasiyahSunButton.buttonKey,
      tooltip: 'الناصية',
      padding: EdgeInsets.zero,
      icon: const IdriciIcon(IdriciIcons.sun, size: 24, color: IdriciColors.accent),
      onPressed: _openPanel,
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
