import 'dart:async';

/// ما الذي أطلق المزامنة (C5B3).
enum SyncTrigger {
  /// بدء التطبيق.
  startup,

  /// عودة التطبيق من الخلفية.
  resumed,

  /// عودة الاتصال (إشارة من نظام التشغيل إن وُصلت، أو نجاح محاولة إعادة).
  connectivity,

  /// إعادة محاولة بعد فشل شبكة (من المجدول نفسه).
  retry,

  /// طلب آخر من التطبيق (فتح محادثة، قائمة المحادثات، موافقة جديدة ...).
  manual,
}

/// نتيجة محاولة مزامنة واحدة، كما يُبلغها المنفّذ للمجدول.
enum SyncOutcome {
  /// انتهت المحاولة (أو لا شيء ينتظر): لا حاجة لإعادة تلقائية.
  done,

  /// فشلت بسبب الشبكة/الخادم وما زال في الانتظار شيء لم يصل: أعد المحاولة
  /// بتراجع متصاعد.
  retryLater,
}

typedef SyncRunner = Future<SyncOutcome> Function(SyncTrigger trigger);
typedef SyncTimerFactory = Timer Function(Duration delay, void Function() fn);

/// مجدول المزامنة: **محاولة واحدة جارية في كل وقت**، وطلبات تصل أثناءها تُدمج
/// في محاولة تالية واحدة (لا تُسقَط ولا تتراكم). عند [SyncOutcome.retryLater]
/// يعيد المحاولة بتراجع متصاعد محدود السقف، وأي إطلاق جديد (استئناف، عودة
/// اتصال) يلغي الانتظار ويحاول فوراً.
///
/// لا يلمس البيانات بنفسه: ما يُرفع وكيف لا يتكرر مسؤولية `LocalBackup`
/// (معرّف ثابت لكل رسالة + لقطة ما أُرسل). المجدول يقرر **متى** فقط.
class SyncScheduler {
  SyncScheduler({
    required SyncRunner run,
    List<Duration>? backoff,
    this.minResumeGap = const Duration(seconds: 15),
    SyncTimerFactory? timer,
    DateTime Function()? clock,
  })  : _run = run,
        _backoff = backoff ?? defaultBackoff,
        _timer = timer ?? Timer.new,
        _clock = clock ?? DateTime.now;

  /// 5 ث ← 15 ← 30 ← 60 ← 120 (السقف). السقف قصير عمداً: عودة الاتصال تُكتشف
  /// بنجاح المحاولة التالية خلال دقيقتين على الأكثر دون أي إضافة للتطبيق.
  static const List<Duration> defaultBackoff = [
    Duration(seconds: 5),
    Duration(seconds: 15),
    Duration(seconds: 30),
    Duration(seconds: 60),
    Duration(seconds: 120),
  ];

  /// أقل فاصل بين مزامنتين ناجحتين لإطلاق «الاستئناف» وحده (لا يُطبَّق على
  /// البدء ولا على الطلب اليدوي ولا على إعادة المحاولة).
  final Duration minResumeGap;

  final SyncRunner _run;
  final List<Duration> _backoff;
  final SyncTimerFactory _timer;
  final DateTime Function() _clock;

  bool _running = false;
  bool _again = false;
  bool _disposed = false;
  int _failures = 0;
  Timer? _pending;
  DateTime? _lastDone;

  /// للاختبارات والواجهة: هل محاولة جارية الآن؟
  bool get isRunning => _running;

  /// عدد الإخفاقات المتتالية الحالية.
  int get consecutiveFailures => _failures;

  /// هل إعادة محاولة مجدولة بانتظار موعدها؟
  bool get hasScheduledRetry => _pending != null;

  /// المهلة التي ستُنتظر قبل إعادة المحاولة بعد [failures] إخفاقاً متتالياً.
  Duration delayFor(int failures) {
    final i = failures <= 0 ? 0 : failures - 1;
    return _backoff[i >= _backoff.length ? _backoff.length - 1 : i];
  }

  /// يطلب مزامنة. آمن للنداء في أي وقت ومن أي مكان.
  void request(SyncTrigger trigger) {
    if (_disposed) return;

    if (trigger == SyncTrigger.resumed && !_running && _pending == null) {
      final last = _lastDone;
      if (last != null && _clock().difference(last) < minResumeGap) return;
    }

    if (_running) {
      _again = true; // تُدمج كل الطلبات الواصلة أثناء المحاولة في محاولة واحدة.
      return;
    }

    _cancelPending();
    unawaited(_attempt(trigger));
  }

  Future<void> _attempt(SyncTrigger trigger) async {
    _running = true;
    SyncOutcome outcome;
    try {
      outcome = await _run(trigger);
    } catch (_) {
      // المنفّذ مسؤول عن تصنيف أخطائه؛ ما يتسرب هنا لا يُفقد ولا يوقف المجدول.
      outcome = SyncOutcome.retryLater;
    }
    _running = false;
    if (_disposed) return;

    if (outcome == SyncOutcome.done) {
      _failures = 0;
      _lastDone = _clock();
      if (_again) {
        _again = false;
        unawaited(_attempt(SyncTrigger.manual));
      }
      return;
    }

    // فشل شبكة: لا نعيد فوراً حتى لو وصل طلب أثناء المحاولة (لا مطرقة على
    // خادم نائم)؛ ننتظر التراجع، ويُلغى الانتظار بأي إطلاق جديد.
    _again = false;
    _failures++;
    _pending = _timer(delayFor(_failures), () {
      _pending = null;
      if (_disposed || _running) return;
      unawaited(_attempt(SyncTrigger.retry));
    });
  }

  void _cancelPending() {
    _pending?.cancel();
    _pending = null;
  }

  void dispose() {
    _disposed = true;
    _cancelPending();
  }
}
