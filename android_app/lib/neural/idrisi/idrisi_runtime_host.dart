import '../language_runtime.dart';
import 'idrisi_model_store.dart';
import 'local_answer_engine.dart';

/// يحمّل نموذج إدريسي مرة واحدة ويقدّم [LanguageRuntime] جاهزاً دائماً.
/// لا يرمي أبداً: إن تعذر تحميل الأوزان يُقدَّم محرك مُركِّب حتمي (بلا نموذج عصبي)
/// ويُسجَّل السبب في [lastError]، فلا يبقى `localRuntime` غير مهيأ.
class IdrisiRuntimeHost {
  IdrisiRuntimeHost({IdrisiModelStore? store}) : store = store ?? IdrisiModelStore();

  final IdrisiModelStore store;
  LanguageRuntime? _runtime;
  Future<LanguageRuntime>? _loading;

  /// 'installed' | 'bundled' | 'none' (مُركِّب فقط).
  String source = 'none';
  Object? lastError;

  /// جاهز فقط بعد اكتمال [ensureReady]؛ قبلها null.
  LanguageRuntime? get runtime => _runtime;

  /// وقت التشغيل الحالي أو محرك مُركِّب مؤقت إن لم يكتمل التحميل بعد.
  LanguageRuntime get runtimeOrFallback =>
      _runtime ?? const LanguageRuntime(engine: LocalAnswerEngine());

  Future<LanguageRuntime> ensureReady() => _loading ??= _load();

  Future<LanguageRuntime> _load() async {
    try {
      final loaded = await store.load();
      source = loaded.source;
      _runtime = LanguageRuntime(
          engine: LocalAnswerEngine(
              model: loaded.model,
              tokenizer: loaded.tokenizer,
              templateWords: loaded.templateWords));
    } on Object catch (e) {
      lastError = e;
      source = 'none';
      _runtime = const LanguageRuntime(engine: LocalAnswerEngine());
    }
    return _runtime!;
  }

  /// يعيد التحميل بعد تثبيت أوزان جديدة أو تراجع.
  Future<LanguageRuntime> reload() {
    _loading = null;
    _runtime = null;
    return ensureReady();
  }
}
