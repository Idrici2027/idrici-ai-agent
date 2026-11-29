import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// F61 — الاتصال الفعلي بنموذج ذكاء اصطناعي لتوليد التغييرات البرمجية.
///
/// لماذا وحدة جديدة؟ الفحص أثبت أن `ChatApi` الموجود يتحدث فقط مع خادم Idrici
/// (محادثة وذاكرة ومهارات) ولا يملك نقطة نهاية لطلب تعديلات كود، فلا يصلح
/// لتنفيذ تعديلات برمجية. لذلك أُضيف عميل مباشر صغير داخل الناصية نفسها، يدعم
/// ثلاثة أنماط شائعة: متوافق مع OpenAI (يشمل Groq وOpenRouter وOllama...)،
/// Anthropic Messages، وGemini generateContent.
///
/// القواعد:
///  * العنوان والنموذج والمزود وحدود المحاولات قابلة للتهيئة وتُحفظ في ملف
///    إعدادات **بلا مفتاح** داخل مجلد دعم التطبيق (خارج المشروع ومساحة العمل).
///  * المفتاح يُحفظ بمعزل في ملف خاص بالتطبيق (مجلد التطبيق الخاص في Android)
///    عبر [NasiyahSecretStore]. لم تُضف حزمة تخزين مشفّر لأن إضافة اعتماد غير
///    مُتحقَّق منه بلا شبكة مخاطرة؛ لذلك المفتاح غير مشفّر على القرص (محمي
///    بعزل التطبيق فقط) وهذا قيد موثّق.
///  * لا يُكتب المفتاح في أي سجل أو تقرير أو رسالة خطأ ([redactSecrets]).
///  * لا يُرسل المفتاح عبر HTTP غير المشفّر إلى مضيف بعيد (يُسمح بـ HTTP فقط
///    لمضيف محلي/شبكة خاصة، لنماذج محلية مثل Ollama).
///  * مهلة، إعادة محاولة محدودة (انتهاء مهلة، انقطاع، 429، 5xx)، احترام
///    Retry-After بسقف، ولا إعادة محاولة لرفض الطلب (400/401/403/404).
///  * إلغاء الطلب عبر [NasiyahCancelToken].
enum NasiyahModelProvider { openaiCompatible, anthropic, gemini }

extension NasiyahModelProviderInfo on NasiyahModelProvider {
  String get label {
    switch (this) {
      case NasiyahModelProvider.openaiCompatible:
        return 'متوافق مع OpenAI';
      case NasiyahModelProvider.anthropic:
        return 'Anthropic';
      case NasiyahModelProvider.gemini:
        return 'Gemini';
    }
  }

  String get defaultBaseUrl {
    switch (this) {
      case NasiyahModelProvider.openaiCompatible:
        return 'https://api.openai.com/v1';
      case NasiyahModelProvider.anthropic:
        return 'https://api.anthropic.com';
      case NasiyahModelProvider.gemini:
        return 'https://generativelanguage.googleapis.com';
    }
  }
}

/// حدود الإعدادات الآمنة (تُقيَّد القيم المُدخلة داخلها).
class NasiyahModelBounds {
  static const int minTimeoutSeconds = 10;
  static const int maxTimeoutSeconds = 300;
  static const int maxRetriesCap = 4;
  static const int minMaxTokens = 256;
  static const int maxMaxTokens = 32000;
  static const int maxRetryAfterSeconds = 30;
}

class NasiyahModelSettings {
  const NasiyahModelSettings({
    this.provider = NasiyahModelProvider.openaiCompatible,
    this.baseUrl = '',
    this.model = '',
    this.timeoutSeconds = 90,
    this.maxRetries = 2,
    this.maxTokens = 8000,
  });

  final NasiyahModelProvider provider;

  /// فارغ = العنوان الافتراضي للمزود.
  final String baseUrl;
  final String model;
  final int timeoutSeconds;
  final int maxRetries;
  final int maxTokens;

  String get effectiveBaseUrl {
    final raw = baseUrl.trim().isEmpty ? provider.defaultBaseUrl : baseUrl.trim();
    return raw.endsWith('/') ? raw.substring(0, raw.length - 1) : raw;
  }

  /// نسخة مقيَّدة بالحدود الآمنة.
  NasiyahModelSettings clamped() => NasiyahModelSettings(
        provider: provider,
        baseUrl: baseUrl.trim(),
        model: model.trim(),
        timeoutSeconds: timeoutSeconds.clamp(
            NasiyahModelBounds.minTimeoutSeconds,
            NasiyahModelBounds.maxTimeoutSeconds),
        maxRetries: maxRetries.clamp(0, NasiyahModelBounds.maxRetriesCap),
        maxTokens: maxTokens.clamp(
            NasiyahModelBounds.minMaxTokens, NasiyahModelBounds.maxMaxTokens),
      );

  /// هل يمكن إرسال المفتاح إلى هذا العنوان بأمان؟ HTTPS دائماً، أو HTTP لمضيف
  /// محلي/خاص فقط.
  static bool isLocalHost(String host) {
    final h = host.toLowerCase();
    if (h == 'localhost' || h == '127.0.0.1' || h == '::1' || h == '10.0.2.2') {
      return true;
    }
    if (h.startsWith('10.') || h.startsWith('192.168.')) return true;
    final m = RegExp(r'^172\.(\d{1,3})\.').firstMatch(h);
    if (m != null) {
      final second = int.tryParse(m.group(1)!) ?? 0;
      return second >= 16 && second <= 31;
    }
    return false;
  }

  /// رسالة خطأ إن كانت الإعدادات غير صالحة، وإلا null.
  String? validate() {
    if (model.trim().isEmpty) return 'اسم النموذج غير محدد.';
    final uri = Uri.tryParse(effectiveBaseUrl);
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) {
      return 'عنوان API غير صالح.';
    }
    if (uri.scheme != 'https' && uri.scheme != 'http') {
      return 'عنوان API يجب أن يبدأ بـ https:// (أو http:// لمضيف محلي).';
    }
    if (uri.scheme == 'http' && !isLocalHost(uri.host)) {
      return 'HTTP غير المشفّر مسموح لمضيف محلي فقط؛ استخدم https://.';
    }
    return null;
  }

  Map<String, Object?> toJson() => {
        'format': 1,
        'provider': provider.name,
        'base_url': baseUrl,
        'model': model,
        'timeout_seconds': timeoutSeconds,
        'max_retries': maxRetries,
        'max_tokens': maxTokens,
      };

  static NasiyahModelSettings fromJson(Object? decoded) {
    if (decoded is! Map) return const NasiyahModelSettings();
    NasiyahModelProvider provider = NasiyahModelProvider.openaiCompatible;
    for (final p in NasiyahModelProvider.values) {
      if (p.name == decoded['provider']) provider = p;
    }
    int intOf(Object? v, int fallback) => v is int ? v : fallback;
    return NasiyahModelSettings(
      provider: provider,
      baseUrl: decoded['base_url'] is String ? decoded['base_url'] as String : '',
      model: decoded['model'] is String ? decoded['model'] as String : '',
      timeoutSeconds: intOf(decoded['timeout_seconds'], 90),
      maxRetries: intOf(decoded['max_retries'], 2),
      maxTokens: intOf(decoded['max_tokens'], 8000),
    ).clamped();
  }
}

/// تخزين المفتاح (منفصل عن الإعدادات وعن المشروع).
abstract class NasiyahSecretStore {
  Future<String?> read();
  Future<void> write(String secret);
  Future<void> clear();
}

class MemoryNasiyahSecretStore implements NasiyahSecretStore {
  MemoryNasiyahSecretStore([this._secret]);
  String? _secret;

  @override
  Future<String?> read() async => _secret;
  @override
  Future<void> write(String secret) async => _secret = secret;
  @override
  Future<void> clear() async => _secret = null;
}

/// ملف خاص بالتطبيق داخل مجلد دعم التطبيق (`getApplicationSupportDirectory`)،
/// خارج المشروع المستورد ومساحة العمل ولا يدخل أي ZIP أو تقرير.
class FileNasiyahSecretStore implements NasiyahSecretStore {
  FileNasiyahSecretStore({Future<Directory> Function()? baseDirectory})
      : _base = baseDirectory ?? getApplicationSupportDirectory;
  final Future<Directory> Function() _base;
  static const String fileName = 'nasiyah_model_secret.txt';

  Future<File> _file() async {
    final d = await _base();
    await d.create(recursive: true);
    return File('${d.path}${Platform.pathSeparator}$fileName');
  }

  @override
  Future<String?> read() async {
    try {
      final f = await _file();
      if (!await f.exists()) return null;
      final v = (await f.readAsString()).trim();
      return v.isEmpty ? null : v;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String secret) async {
    final f = await _file();
    await f.writeAsString(secret.trim(), flush: true);
  }

  @override
  Future<void> clear() async {
    try {
      final f = await _file();
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}

/// تخزين الإعدادات (بلا مفتاح).
abstract class NasiyahSettingsStore {
  Future<NasiyahModelSettings> load();
  Future<void> save(NasiyahModelSettings settings);
}

class MemoryNasiyahSettingsStore implements NasiyahSettingsStore {
  MemoryNasiyahSettingsStore([NasiyahModelSettings? initial])
      : _value = initial ?? const NasiyahModelSettings();
  NasiyahModelSettings _value;
  @override
  Future<NasiyahModelSettings> load() async => _value;
  @override
  Future<void> save(NasiyahModelSettings settings) async =>
      _value = settings.clamped();
}

class FileNasiyahSettingsStore implements NasiyahSettingsStore {
  FileNasiyahSettingsStore({Future<Directory> Function()? baseDirectory})
      : _base = baseDirectory ?? getApplicationSupportDirectory;
  final Future<Directory> Function() _base;
  static const String fileName = 'nasiyah_model_settings.json';

  Future<File> _file() async {
    final d = await _base();
    await d.create(recursive: true);
    return File('${d.path}${Platform.pathSeparator}$fileName');
  }

  @override
  Future<NasiyahModelSettings> load() async {
    try {
      final f = await _file();
      if (!await f.exists()) return const NasiyahModelSettings();
      return NasiyahModelSettings.fromJson(jsonDecode(await f.readAsString()));
    } catch (_) {
      return const NasiyahModelSettings();
    }
  }

  @override
  Future<void> save(NasiyahModelSettings settings) async {
    final f = await _file();
    await f.writeAsString(jsonEncode(settings.clamped().toJson()), flush: true);
  }
}

/// يحجب الأسرار من أي نص يُسجَّل أو يُعرض.
String redactSecrets(String text, {String? secret}) {
  var out = text;
  final s = secret?.trim() ?? '';
  if (s.length >= 4) out = out.replaceAll(s, '***');
  out = out.replaceAllMapped(
      RegExp(r'(Bearer\s+)[A-Za-z0-9._\-]{8,}', caseSensitive: false),
      (m) => '${m.group(1)}***');
  out = out.replaceAll(RegExp(r'sk-[A-Za-z0-9_\-]{8,}'), 'sk-***');
  out = out.replaceAll(RegExp(r'AIza[A-Za-z0-9_\-]{20,}'), 'AIza***');
  out = out.replaceAllMapped(
      RegExp(r'((?:api[_-]?key|x-api-key|key)["\x27]?\s*[:=]\s*["\x27]?)[A-Za-z0-9._\-]{8,}',
          caseSensitive: false),
      (m) => '${m.group(1)}***');
  return out;
}

/// أنواع فشل الاتصال بالنموذج.
enum NasiyahModelFailure {
  notConfigured,
  noKey,
  timeout,
  rateLimited,
  network,
  refused,
  serverError,
  truncated,
  emptyReply,
  badResponse,
  cancelled,
}

class NasiyahModelReply {
  const NasiyahModelReply.ok(this.text, {this.attempts = 1})
      : failure = null,
        message = '';
  const NasiyahModelReply.fail(this.failure, this.message, {this.attempts = 1})
      : text = '';

  final String text;
  final NasiyahModelFailure? failure;
  final String message;
  final int attempts;

  bool get ok => failure == null;
}

/// رمز إلغاء بسيط.
class NasiyahCancelToken {
  final Completer<void> _completer = Completer<void>();
  bool get isCancelled => _completer.isCompleted;
  Future<void> get whenCancelled => _completer.future;
  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }
}

/// حالة الاتصال المعروضة للمستخدم.
enum NasiyahConnectionPhase {
  notConfigured,
  ready,
  requesting,
  retrying,
  connected,
  failed,
}

class NasiyahConnectionStatus {
  const NasiyahConnectionStatus(this.phase, this.message);
  final NasiyahConnectionPhase phase;
  final String message;
}

/// عميل النموذج.
class NasiyahModelClient {
  NasiyahModelClient({
    required this.settings,
    required this.secrets,
    http.Client? client,
    Future<void> Function(Duration)? sleep,
    this.onStatus,
  })  : _client = client ?? http.Client(),
        _sleep = sleep ?? Future<void>.delayed;

  final NasiyahModelSettings settings;
  final NasiyahSecretStore secrets;
  final http.Client _client;
  final Future<void> Function(Duration) _sleep;
  final void Function(NasiyahConnectionStatus)? onStatus;

  /// عدد الطلبات المُرسلة فعلياً (محاولات الشبكة، تشمل إعادة المحاولة).
  int requestsSent = 0;

  void _status(NasiyahConnectionPhase p, String m) =>
      onStatus?.call(NasiyahConnectionStatus(p, m));

  /// هل الإعدادات مكتملة (لا يتحقق من الشبكة).
  Future<String?> configurationError() async {
    final s = settings.clamped();
    final v = s.validate();
    if (v != null) return v;
    final key = (await secrets.read()) ?? '';
    final uri = Uri.parse(s.effectiveBaseUrl);
    final local = NasiyahModelSettings.isLocalHost(uri.host);
    if (key.isEmpty && !local) {
      return 'مفتاح API غير محدد لهذا المزود.';
    }
    return null;
  }

  /// اختبار اتصال حقيقي بطلب صغير.
  Future<NasiyahModelReply> testConnection({NasiyahCancelToken? cancel}) async {
    _status(NasiyahConnectionPhase.requesting, 'جارٍ اختبار الاتصال…');
    final reply = await complete(
      system: 'You are a connectivity probe. Reply with the single word OK.',
      user: 'ping',
      maxTokensOverride: 64,
      cancel: cancel,
    );
    if (reply.ok) {
      _status(NasiyahConnectionPhase.connected, 'متصل بالنموذج ${settings.model}.');
    } else {
      _status(NasiyahConnectionPhase.failed, reply.message);
    }
    return reply;
  }

  Future<NasiyahModelReply> complete({
    required String system,
    required String user,
    int? maxTokensOverride,
    NasiyahCancelToken? cancel,
  }) async {
    final s = settings.clamped();
    final cfgError = await configurationError();
    if (cfgError != null) {
      final noKey = cfgError.startsWith('مفتاح');
      _status(NasiyahConnectionPhase.notConfigured, cfgError);
      return NasiyahModelReply.fail(
          noKey ? NasiyahModelFailure.noKey : NasiyahModelFailure.notConfigured,
          cfgError,
          attempts: 0);
    }
    final key = (await secrets.read()) ?? '';
    final maxAttempts = 1 + s.maxRetries;
    var lastFailure = NasiyahModelFailure.network;
    var lastMessage = 'تعذّر الاتصال بالنموذج.';
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      if (cancel?.isCancelled ?? false) {
        return NasiyahModelReply.fail(
            NasiyahModelFailure.cancelled, 'أُلغي الطلب.',
            attempts: attempt - 1);
      }
      _status(
          attempt == 1
              ? NasiyahConnectionPhase.requesting
              : NasiyahConnectionPhase.retrying,
          attempt == 1
              ? 'جارٍ إرسال الطلب إلى النموذج…'
              : 'إعادة المحاولة $attempt/$maxAttempts…');
      final one = await _once(s, key, system, user,
          maxTokensOverride ?? s.maxTokens, cancel);
      if (one.ok) {
        return NasiyahModelReply.ok(one.text, attempts: attempt);
      }
      lastFailure = one.failure!;
      lastMessage = one.message;
      final retryable = lastFailure == NasiyahModelFailure.timeout ||
          lastFailure == NasiyahModelFailure.network ||
          lastFailure == NasiyahModelFailure.rateLimited ||
          lastFailure == NasiyahModelFailure.serverError;
      if (!retryable || attempt == maxAttempts) {
        return NasiyahModelReply.fail(lastFailure, lastMessage,
            attempts: attempt);
      }
      final wait = _retryDelay(attempt, one.retryAfter);
      final cancelledDuringWait = await _waitOrCancel(wait, cancel);
      if (cancelledDuringWait) {
        return NasiyahModelReply.fail(
            NasiyahModelFailure.cancelled, 'أُلغي الطلب.',
            attempts: attempt);
      }
    }
    return NasiyahModelReply.fail(lastFailure, lastMessage,
        attempts: maxAttempts);
  }

  static Duration _retryDelay(int attempt, Duration? retryAfter) {
    if (retryAfter != null) {
      final cap = Duration(seconds: NasiyahModelBounds.maxRetryAfterSeconds);
      return retryAfter > cap ? cap : retryAfter;
    }
    return Duration(seconds: attempt * 2);
  }

  Future<bool> _waitOrCancel(Duration d, NasiyahCancelToken? cancel) async {
    if (cancel == null) {
      await _sleep(d);
      return false;
    }
    var cancelled = false;
    await Future.any<void>([
      _sleep(d),
      cancel.whenCancelled.then((_) => cancelled = true),
    ]);
    return cancelled || cancel.isCancelled;
  }

  Future<_One> _once(NasiyahModelSettings s, String key, String system,
      String user, int maxTokens, NasiyahCancelToken? cancel) async {
    final http.Request req;
    try {
      req = _buildRequest(s, key, system, user, maxTokens);
    } catch (e) {
      return _One.fail(NasiyahModelFailure.notConfigured,
          redactSecrets('تعذّر بناء الطلب: $e', secret: key));
    }
    requestsSent++;
    final Future<http.Response> call = _client
        .send(req)
        .then(http.Response.fromStream)
        .timeout(Duration(seconds: s.timeoutSeconds));
    http.Response resp;
    try {
      if (cancel != null) {
        final raced = await Future.any<Object>([
          call,
          cancel.whenCancelled.then((_) => 'cancelled'),
        ]);
        if (raced is! http.Response) {
          // تجاهل الرد المتأخر دون رفع أخطاء غير معالجة.
          call.then((_) {}, onError: (Object _) {});
          return _One.fail(NasiyahModelFailure.cancelled, 'أُلغي الطلب.');
        }
        resp = raced;
      } else {
        resp = await call;
      }
    } on TimeoutException {
      return _One.fail(NasiyahModelFailure.timeout,
          'انتهت مهلة الاتصال بالنموذج (${s.timeoutSeconds} ثانية).');
    } catch (e) {
      return _One.fail(NasiyahModelFailure.network,
          redactSecrets('انقطع الاتصال بالنموذج: $e', secret: key));
    }
    return _interpret(s, key, resp);
  }

  http.Request _buildRequest(NasiyahModelSettings s, String key, String system,
      String user, int maxTokens) {
    final base = s.effectiveBaseUrl;
    late Uri uri;
    final headers = <String, String>{'Content-Type': 'application/json'};
    late Map<String, Object?> body;
    switch (s.provider) {
      case NasiyahModelProvider.openaiCompatible:
        uri = Uri.parse(base.endsWith('/chat/completions')
            ? base
            : '$base/chat/completions');
        if (key.isNotEmpty) headers['Authorization'] = 'Bearer $key';
        body = {
          'model': s.model,
          'temperature': 0.2,
          'max_tokens': maxTokens,
          'messages': [
            {'role': 'system', 'content': system},
            {'role': 'user', 'content': user},
          ],
        };
        break;
      case NasiyahModelProvider.anthropic:
        uri = Uri.parse(base.endsWith('/v1/messages') ? base : '$base/v1/messages');
        if (key.isNotEmpty) headers['x-api-key'] = key;
        headers['anthropic-version'] = '2023-06-01';
        body = {
          'model': s.model,
          'max_tokens': maxTokens,
          'temperature': 0.2,
          'system': system,
          'messages': [
            {'role': 'user', 'content': user},
          ],
        };
        break;
      case NasiyahModelProvider.gemini:
        uri = Uri.parse('$base/v1beta/models/${s.model}:generateContent');
        if (key.isNotEmpty) headers['x-goog-api-key'] = key;
        body = {
          'systemInstruction': {
            'parts': [
              {'text': system}
            ]
          },
          'contents': [
            {
              'role': 'user',
              'parts': [
                {'text': user}
              ]
            }
          ],
          'generationConfig': {'temperature': 0.2, 'maxOutputTokens': maxTokens},
        };
        break;
    }
    final r = http.Request('POST', uri);
    r.headers.addAll(headers);
    r.bodyBytes = utf8.encode(jsonEncode(body));
    return r;
  }

  _One _interpret(NasiyahModelSettings s, String key, http.Response resp) {
    final code = resp.statusCode;
    final snippet = redactSecrets(
        utf8.decode(resp.bodyBytes, allowMalformed: true).trim(),
        secret: key);
    final short = snippet.length > 200 ? '${snippet.substring(0, 200)}…' : snippet;
    if (code == 429) {
      final ra = int.tryParse(resp.headers['retry-after'] ?? '');
      return _One.fail(NasiyahModelFailure.rateLimited,
          'تجاوز حد الطلبات لدى المزود (HTTP 429).',
          retryAfter: ra == null ? null : Duration(seconds: ra < 0 ? 0 : ra));
    }
    if (code >= 500) {
      return _One.fail(NasiyahModelFailure.serverError,
          'خطأ من خادم النموذج (HTTP $code).');
    }
    if (code < 200 || code >= 300) {
      return _One.fail(NasiyahModelFailure.refused,
          'رفض المزود الطلب (HTTP $code): $short');
    }
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    } catch (_) {
      return _One.fail(NasiyahModelFailure.badResponse,
          'ردّ المزود ليس JSON صالحاً (غالباً ردّ مقطوع).');
    }
    if (decoded is! Map) {
      return _One.fail(NasiyahModelFailure.badResponse, 'ردّ المزود غير متوقع.');
    }
    return _extract(s, decoded);
  }

  _One _extract(NasiyahModelSettings s, Map decoded) {
    String text = '';
    var truncated = false;
    var blocked = false;
    switch (s.provider) {
      case NasiyahModelProvider.openaiCompatible:
        final choices = decoded['choices'];
        if (choices is List && choices.isNotEmpty && choices.first is Map) {
          final c = choices.first as Map;
          final msg = c['message'];
          if (msg is Map && msg['content'] is String) {
            text = msg['content'] as String;
          }
          final fr = c['finish_reason'];
          truncated = fr == 'length';
          blocked = fr == 'content_filter';
        }
        break;
      case NasiyahModelProvider.anthropic:
        final content = decoded['content'];
        if (content is List) {
          final b = StringBuffer();
          for (final part in content) {
            if (part is Map && part['type'] == 'text' && part['text'] is String) {
              b.write(part['text'] as String);
            }
          }
          text = b.toString();
        }
        truncated = decoded['stop_reason'] == 'max_tokens';
        blocked = decoded['stop_reason'] == 'refusal';
        break;
      case NasiyahModelProvider.gemini:
        final cands = decoded['candidates'];
        if (cands is List && cands.isNotEmpty && cands.first is Map) {
          final c = cands.first as Map;
          final content = c['content'];
          if (content is Map && content['parts'] is List) {
            final b = StringBuffer();
            for (final part in content['parts'] as List) {
              if (part is Map && part['text'] is String) {
                b.write(part['text'] as String);
              }
            }
            text = b.toString();
          }
          final fr = c['finishReason'];
          truncated = fr == 'MAX_TOKENS';
          blocked = fr == 'SAFETY' || fr == 'RECITATION';
        } else if (decoded['promptFeedback'] is Map) {
          blocked = true;
        }
        break;
    }
    if (blocked) {
      return _One.fail(NasiyahModelFailure.refused,
          'رفض النموذج توليد الرد (سياسة المزود).');
    }
    if (truncated) {
      return _One.fail(NasiyahModelFailure.truncated,
          'الرد غير مكتمل (بلغ حد الرموز)؛ لا يُقبل ردّ مقطوع.');
    }
    if (text.trim().isEmpty) {
      return _One.fail(NasiyahModelFailure.emptyReply, 'ردّ النموذج فارغ.');
    }
    return _One.ok(text);
  }
}

class _One {
  _One.ok(this.text)
      : failure = null,
        message = '',
        retryAfter = null;
  _One.fail(NasiyahModelFailure this.failure, this.message, {this.retryAfter})
      : text = '';
  final String text;
  final NasiyahModelFailure? failure;
  final String message;
  final Duration? retryAfter;
  bool get ok => failure == null;
}
