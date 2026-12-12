import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'chat_attachments.dart';

/// One message in the conversation.
class ChatMessage {
  const ChatMessage(
    this.role,
    this.text, {
    this.isError = false,
    this.withImage = false,
    this.isPending = false,
    this.isLocal = false,
    this.images = const <MessageImage>[],
  });

  final String role;
  final String text;
  final bool isError;

  /// لقطة الكاميرا الحية (غير صور المرفقات). لا علاقة لها بـ [images].
  final bool withImage;

  /// معاينات صور رفعها المستخدم مرفقةً بهذه الرسالة (تُعرض داخل الفقاعة).
  final List<MessageImage> images;

  /// نسخة من الرسالة بصور معاينة مرفقة (لا تغيّر شيئاً آخر).
  ChatMessage withImages(List<MessageImage> imgs, {String? text}) {
    return ChatMessage(
      role,
      text ?? this.text,
      isError: isError,
      withImage: withImage,
      isPending: isPending,
      isLocal: isLocal,
      images: imgs,
    );
  }

  /// C5: رسالة مستخدم محفوظة على الهاتف لم يصل بها الخادم بعد (انقطاع أو
  /// خادم نائم). لا ردّ عليها، ولا تدخل في السجل المرسل إلى الخادم.
  final bool isPending;

  /// a1: الرد ولّده نموذج إدريسي المحلي (الخادم غير متاح)، لا الخادم.
  final bool isLocal;
}

/// A saved conversation returned by the backend.
class SavedConversation {
  const SavedConversation({
    required this.id,
    required this.title,
    this.created,
    this.updated,
    this.messageCount = 0,
  });

  final String id;
  final String title;
  final double? created;
  final double? updated;
  final int messageCount;

  factory SavedConversation.fromJson(Map<String, dynamic> json) {
    return SavedConversation(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? 'محادثة جديدة',
      created: (json['created'] as num?)?.toDouble(),
      updated: (json['updated'] as num?)?.toDouble(),
      messageCount: (json['message_count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// A saved conversation and its messages.
class ConversationDetails {
  const ConversationDetails({
    required this.conversation,
    required this.messages,
  });

  final SavedConversation conversation;
  final List<ChatMessage> messages;
}

/// One saved memory (a fact the agent keeps; "learned" ones were added
/// automatically).
class SavedMemory {
  const SavedMemory({
    required this.id,
    required this.content,
    required this.category,
    this.createdAt,
  });

  final int id;
  final String content;
  final String category;

  /// تاريخ إنشاء الذكرى على الخادم (UTC) إن أعاده الخادم، وإلا null (B122).
  final DateTime? createdAt;

  bool get isLearned => category == 'learned';

  factory SavedMemory.fromJson(Map<String, dynamic> json) {
    return SavedMemory(
      id: (json['id'] as num?)?.toInt() ?? 0,
      content: json['content']?.toString() ?? '',
      category: json['category']?.toString() ?? 'note',
      createdAt: _epochSecondsToUtc(json['created']),
    );
  }
}

/// تجربة محفوظة على الخادم كما يعيدها `GET /experiences` (B123). نموذج قراءة
/// فقط بحقول الخادم نفسها؛ لا يُحوَّل إلى نموذج الهاتف ولا يُنسخ إليه.
class SavedExperience {
  const SavedExperience({
    required this.id,
    required this.title,
    required this.content,
    required this.category,
    required this.outcome,
    this.conversationId,
    this.createdAt,
    this.updatedAt,
  });

  /// معرّف الخادم (عدد صحيح)؛ لا يختلط بمعرّفات الهاتف النصية.
  final int id;
  final String title;
  final String content;

  /// حالة التجربة على الخادم: verified / proposed / failed / useful.
  final String category;

  /// نص النتيجة كما سجّله الخادم (قد يكون فارغاً).
  final String outcome;

  /// المحادثة التي نشأت منها التجربة (علاقتها الأصلية على الخادم) إن وُجدت.
  final String? conversationId;

  final DateTime? createdAt;
  final DateTime? updatedAt;

  factory SavedExperience.fromJson(Map<String, dynamic> json) {
    final conv = json['conversation_id']?.toString();
    return SavedExperience(
      id: (json['id'] as num?)?.toInt() ?? 0,
      title: json['title']?.toString() ?? '',
      content: json['content']?.toString() ?? '',
      category: json['category']?.toString() ?? 'proposed',
      outcome: json['outcome']?.toString() ?? '',
      conversationId: conv == null || conv.isEmpty ? null : conv,
      createdAt: _epochSecondsToUtc(json['created']),
      updatedAt: _epochSecondsToUtc(json['updated']),
    );
  }
}

/// مهارة محفوظة على الخادم كما يعيدها `GET /skills` (B124). نموذج قراءة فقط
/// بحقول الخادم نفسها؛ لا يُحوَّل إلى نموذج الهاتف ولا يُنسخ إليه. الخادم لا
/// يعيد هنا مصدر تعلّم ولا حالة تعطيل؛ الإصدارات والتشغيلات في نقاط منفصلة.
class SavedSkill {
  const SavedSkill({
    required this.id,
    required this.name,
    required this.description,
    required this.content,
    this.createdAt,
    this.updatedAt,
  });

  /// معرّف الخادم (عدد صحيح)؛ لا يختلط بمعرّفات الهاتف النصية.
  final int id;
  final String name;
  final String description;

  /// نص المهارة الحالي (خطتها) كما هو على الخادم.
  final String content;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  factory SavedSkill.fromJson(Map<String, dynamic> json) {
    return SavedSkill(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: json['name']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      content: json['content']?.toString() ?? '',
      createdAt: _epochSecondsToUtc(json['created']),
      updatedAt: _epochSecondsToUtc(json['updated']),
    );
  }
}

/// يحوّل ثواني العصر التي يخزّنها الخادم (`created REAL`) إلى وقت UTC،
/// أو null إن كانت القيمة غائبة أو غير صالحة.
DateTime? _epochSecondsToUtc(Object? raw) {
  if (raw is! num || !raw.isFinite || raw <= 0) return null;
  return DateTime.fromMillisecondsSinceEpoch((raw * 1000).round(), isUtc: true);
}

/// حالة التعلم التلقائي كما يعيدها الخادم (B119).
class LearningSettingsState {
  const LearningSettingsState({
    required this.autoLearn,
    required this.lockedByAdmin,
    required this.effective,
  });

  /// إعداد المستخدم المحفوظ: هل التعلم التلقائي مفعّل؟
  final bool autoLearn;

  /// قفل المسؤول على الخادم (IDRICI_AUTO_LEARN=0) يعلو إعداد المستخدم.
  final bool lockedByAdmin;

  /// هل يكتسب الوكيل معلومات جديدة فعلاً الآن؟
  final bool effective;

  factory LearningSettingsState.fromJson(Map<String, dynamic> json) {
    return LearningSettingsState(
      autoLearn: json['auto_learn'] != false,
      lockedByAdmin: json['locked_by_admin'] == true,
      effective: json['effective'] != false,
    );
  }
}

/// نموذج واحد قابل للاختيار كما يعيده `GET /chat/models` (مصدره سجل مزودي
/// الخادم؛ لا قائمة مكتوبة في التطبيق).
class ChatModelOption {
  const ChatModelOption({
    required this.provider,
    required this.model,
    required this.group,
    required this.available,
    required this.reason,
    required this.isDefault,
    this.vision,
    this.visionVia = '',
  });

  /// هل يحلّل هذا الاختيار الصور فعلاً؟ (من فهرس المزود في الخادم، لا افتراض).
  /// null = لا معلومة (خادم أقدم): لا نمنع الإرسال والخادم يتحقق.
  /// هذا دعم **تحليل** الصور فقط؛ ليس إنشاء صور.
  final bool? vision;

  /// اسم نموذج الرؤية الذي تُوجَّه إليه الصور إن اختلف عن النموذج المختار.
  final String visionVia;

  /// معرّف المزود المسجّل في الخادم (مثل groq / fortytwo / gemini).
  final String provider;
  final String model;

  /// اسم المزود للعرض.
  final String group;

  /// false = معطَّل أو مفتاحه غير مُعدّ في الخادم (لا يُختار).
  final bool available;

  /// disabled / not_configured / '' .
  final String reason;
  final bool isDefault;

  String get id => '$provider::$model';

  factory ChatModelOption.fromJson(Map<String, dynamic> json) {
    return ChatModelOption(
      provider: json['provider']?.toString() ?? '',
      model: json['model']?.toString() ?? '',
      group: json['group']?.toString() ?? json['provider']?.toString() ?? '',
      available: json['available'] == true,
      reason: json['reason']?.toString() ?? '',
      isDefault: json['is_default'] == true,
      vision: json['vision'] is bool ? json['vision'] as bool : null,
      visionVia: json['vision_via']?.toString() ?? '',
    );
  }
}

/// قائمة النماذج من الخادم مع الافتراضي (Groq عند عدم وجود اختيار سابق).
class ChatModelCatalog {
  const ChatModelCatalog({
    required this.models,
    this.defaultProvider,
    this.defaultModel,
  });

  final List<ChatModelOption> models;
  final String? defaultProvider;
  final String? defaultModel;

  ChatModelOption? find(String provider, String model) {
    for (final m in models) {
      if (m.provider == provider && m.model == model) return m;
    }
    return null;
  }

  /// النموذج الافتراضي المتاح، وإلا أول متاح.
  ChatModelOption? get defaultOption {
    final p = defaultProvider;
    final m = defaultModel;
    if (p != null && m != null) {
      final found = find(p, m);
      if (found != null && found.available) return found;
    }
    for (final o in models) {
      if (o.available) return o;
    }
    return null;
  }

  factory ChatModelCatalog.fromJson(Map<String, dynamic> json) {
    final raw = json['models'];
    final def = json['default'];
    return ChatModelCatalog(
      models: raw is List
          ? raw
              .whereType<Map<String, dynamic>>()
              .map(ChatModelOption.fromJson)
              .where((o) => o.provider.isNotEmpty && o.model.isNotEmpty)
              .toList()
          : const [],
      defaultProvider: def is Map ? def['provider']?.toString() : null,
      defaultModel: def is Map ? def['model']?.toString() : null,
    );
  }
}

/// ملف نُزّل من مكتبة العالم الدائمة مع البصمة التي أعلنها الخادم.
class WorldFileDownload {
  const WorldFileDownload(this.bytes, this.serverSha256);

  final List<int> bytes;
  final String? serverSha256;
}

class ChatApiException implements Exception {
  ChatApiException(this.message, {this.offline = false, this.statusCode});

  final String message;

  /// true حين تعذّر الوصول إلى الخادم أصلاً (انقطاع/مهلة)، لا حين ردّ برفض
  /// (B127B1). عليه يُسجَّل تغيير الحالة معلّقاً بدل عدّه فشلاً.
  final bool offline;

  /// رمز HTTP حين ردّ الخادم برفض (B127B2)، وإلا null.
  final int? statusCode;

  @override
  String toString() => message;
}

/// Talks to the Idrici backend.
class ChatApi {
  static const String _url = String.fromEnvironment(
    'IDRICI_URL',
    defaultValue: 'https://idrici-ai-agent.onrender.com/chat',
  );

  static const String _apiKey =
      String.fromEnvironment('IDRICI_API_KEY');

  static const int maxHistory = 20;

  Uri _endpoint(String path, {Map<String, String>? query}) {
    return Uri.parse(_url).replace(path: path, queryParameters: query);
  }

  /// True when the server answered "conversation not found" - which is what
  /// happens after the server lost its database.
  static bool isConversationMissing(Object error) {
    return error is ChatApiException &&
        error.message.toLowerCase().contains('conversation not found');
  }

  /// C5: هل فشل الطلب لأن الخادم غير متاح (انقطاع/مهلة/نوم أو خطأ 5xx)؟
  /// عندها تُحفظ رسالة المستخدم محلياً وتستمر المحادثة؛ أما رفض الخادم نفسه
  /// (مفتاح خاطئ، رسالة غير صالحة ...) فيبقى خطأً ظاهراً كما كان.
  static bool isServerUnreachable(Object error) {
    if (error is! ChatApiException) return false;
    if (error.offline) return true;
    final code = error.statusCode;
    return code != null && code >= 500;
  }

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (_apiKey.isNotEmpty) 'X-API-Key': _apiKey,
      };

  Future<Map<String, dynamic>> _request(
    String method,
    Uri uri, {
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 90),
    void Function(double progress)? onUploadProgress,
  }) async {
    late http.Response response;

    try {
      switch (method) {
        case 'GET':
          response = await http
              .get(uri, headers: _headers)
              .timeout(timeout);
          break;
        case 'POST':
          if (onUploadProgress == null) {
            response = await http.post(uri, headers: _headers,
                body: jsonEncode(body ?? {})).timeout(timeout);
          } else {
            final bytes = utf8.encode(jsonEncode(body ?? {}));
            final request = http.StreamedRequest('POST', uri)
              ..headers.addAll(_headers)
              ..contentLength = bytes.length;
            final client = http.Client();
            try {
              const chunkSize = 32 * 1024;
              var sent = 0;
              final pendingResponse = client.send(request).timeout(timeout);
              onUploadProgress(0);
              for (var offset = 0; offset < bytes.length; offset += chunkSize) {
                final end = (offset + chunkSize < bytes.length)
                    ? offset + chunkSize : bytes.length;
                request.sink.add(bytes.sublist(offset, end));
                sent = end;
                onUploadProgress(bytes.isEmpty ? 1 : sent / bytes.length);
              }
              await request.sink.close();
              response = await http.Response.fromStream(await pendingResponse);
            } finally {
              client.close();
            }
          }
          break;
        case 'PUT':
          response = await http
              .put(
                uri,
                headers: _headers,
                body: jsonEncode(body ?? {}),
              )
              .timeout(timeout);
          break;
        case 'PATCH':
          response = await http
              .patch(
                uri,
                headers: _headers,
                body: jsonEncode(body ?? {}),
              )
              .timeout(timeout);
          break;
        case 'DELETE':
          response = await http
              .delete(uri, headers: _headers)
              .timeout(timeout);
          break;
        default:
          throw ChatApiException('طريقة الطلب غير مدعومة.');
      }
    } catch (e) {
      if (e is ChatApiException) rethrow;
      throw ChatApiException('تعذر الاتصال بالخادم: $e', offline: true);
    }

    return _decodeResponse(response);
  }

  Map<String, dynamic> _decodeResponse(http.Response response) {
    final responseBody = utf8.decode(response.bodyBytes);
    Map<String, dynamic> data = {};
    try {
      final decoded = jsonDecode(responseBody);
      if (decoded is Map<String, dynamic>) data = decoded;
    } catch (_) {}
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final detail = data['detail']?.toString() ?? 'HTTP ${response.statusCode}';
      throw ChatApiException(detail, statusCode: response.statusCode);
    }
    return data;
  }

  /// يرسل JSON مع تدفّق Base64 من القرص مباشرةً؛ لا ينشئ نسخة ZIP كاملة
  /// ولا سلسلة Base64 ضخمة في RAM. يحافظ على عقد الخادم الحالي.
  ///
  /// الأحجام تُقاس لحظة الإرسال من المحتوى الفعلي (لا القيمة المخزّنة)، لأن
  /// أي فرق بين الطول المعلَن والمرسَل يُفسد الطلب فلا تصل الصورة.
  Future<Map<String, dynamic>> _requestWithAttachments(
    Uri uri,
    Map<String, dynamic> body,
    List<PendingAttachment> attachments, {
    Duration timeout = const Duration(seconds: 300),
    void Function(double progress)? onUploadProgress,
  }) async {
    final base = utf8.encode(jsonEncode(body));
    if (base.isEmpty || base.last != 125) {
      throw ChatApiException('تعذّر تجهيز بيانات الإرسال.');
    }

    // الأحجام الفعلية أولاً: أي ملف فُقد أو فرغ يُبلَّغ باسمه قبل أي اتصال.
    final lengths = <int>[];
    var totalBytes = 0;
    for (final a in attachments) {
      try {
        final n = await a.resolveLength();
        lengths.add(n);
        totalBytes += n;
      } catch (e) {
        AttachmentLog.add('upload', '«${a.name}» $e');
        throw ChatApiException('تعذّر قراءة المرفق «${a.name}»: $e');
      }
    }
    if (totalBytes > ChatAttachmentLimits.maxTotalBytes) {
      throw ChatApiException(
          'حجم المرفقات يتجاوز ${formatBytes(ChatAttachmentLimits.maxTotalBytes)}.');
    }

    final prefix = <int>[
      ...base.take(base.length - 1),
      ...utf8.encode(',"attachments":['),
    ];
    const suffix = '],"attachments_consent":true}';
    var contentLength = prefix.length + utf8.encode(suffix).length;
    for (var i = 0; i < attachments.length; i++) {
      final a = attachments[i];
      final itemPrefix = utf8
          .encode('${i == 0 ? '' : ','}{"name":${jsonEncode(a.name)},"data":"');
      contentLength += itemPrefix.length + (((lengths[i] + 2) ~/ 3) * 4) + 2;
    }

    final request = http.StreamedRequest('POST', uri)
      ..headers.addAll(_headers)
      ..contentLength = contentLength;
    final client = http.Client();
    final pendingResponse = client.send(request).timeout(timeout);
    // لا أخطاء غير ملتقطة إن انقطع الاتصال قبل أن نقرأ الرد.
    unawaited(pendingResponse.then<void>((_) {}, onError: (Object _) {}));
    try {
      var sent = 0;
      void write(List<int> chunk) {
        request.sink.add(chunk);
        sent += chunk.length;
        onUploadProgress?.call(
          (sent / contentLength).clamp(0.0, 1.0).toDouble());
      }

      onUploadProgress?.call(0);
      write(prefix);
      for (var i = 0; i < attachments.length; i++) {
        final a = attachments[i];
        write(utf8.encode(
            '${i == 0 ? '' : ','}{"name":${jsonEncode(a.name)},"data":"'));
        var carry = <int>[];
        var read = 0;
        try {
          await for (final chunk in a.openRead()) {
            if (chunk.isEmpty) continue;
            read += chunk.length;
            carry.addAll(chunk);
            final usable = carry.length - (carry.length % 3);
            if (usable > 0) {
              write(utf8.encode(base64.encode(carry.sublist(0, usable))));
              carry = carry.sublist(usable);
            }
          }
        } catch (e) {
          AttachmentLog.add('upload', '«${a.name}» فشلت القراءة: $e');
          throw ChatApiException('تعذّر قراءة المرفق «${a.name}»: $e');
        }
        if (read != lengths[i]) {
          AttachmentLog.add('upload',
              '«${a.name}» تغيّر الحجم أثناء القراءة ($read ≠ ${lengths[i]})');
          throw ChatApiException(
              'تغيّر حجم «${a.name}» أثناء الرفع؛ أعد المحاولة.');
        }
        if (carry.isNotEmpty) write(utf8.encode(base64.encode(carry)));
        write(utf8.encode('"}'));
      }
      write(utf8.encode(suffix));
      await request.sink.close();
      final response = await http.Response.fromStream(await pendingResponse);
      onUploadProgress?.call(1.0);
      return _decodeResponse(response);
    } catch (e) {
      try {
        await request.sink.close();
      } catch (_) {}
      if (e is ChatApiException) {
        if (e.statusCode != null) {
          AttachmentLog.add('upload', 'رفض الخادم ${e.statusCode}: ${e.message}');
        }
        rethrow;
      }
      // الخادم قد يرفض مبكراً (مثل 413) ويغلق الاتصال أثناء الكتابة: نقرأ
      // ردّه الفعلي بدل رسالة انقطاع مضلّلة.
      try {
        final early = await pendingResponse.timeout(const Duration(seconds: 5));
        final resp = await http.Response.fromStream(early);
        return _decodeResponse(resp);
      } on ChatApiException catch (server) {
        AttachmentLog.add(
            'upload', 'رفض الخادم ${server.statusCode}: ${server.message}');
        rethrow;
      } catch (_) {}
      AttachmentLog.add('upload', 'انقطاع الاتصال: ${e.runtimeType}');
      throw ChatApiException('تعذّر رفع المرفقات: $e', offline: true);
    } finally {
      client.close();
    }
  }

  /// Create a new saved conversation.
  Future<SavedConversation> createConversation({
    String title = 'محادثة جديدة',
  }) async {
    final data = await _request(
      'POST',
      _endpoint('/conversations'),
      body: {'title': title},
    );

    return SavedConversation.fromJson(data);
  }

  /// Return the saved conversations.
  Future<List<SavedConversation>> listConversations() async {
    final data = await _request(
      'GET',
      _endpoint('/conversations'),
    );

    final items = data['conversations'];
    if (items is! List) return [];

    return items
        .whereType<Map<String, dynamic>>()
        .map(SavedConversation.fromJson)
        .toList();
  }

  /// Load one conversation and its complete message history.
  Future<ConversationDetails> getConversation(
    String conversationId,
  ) async {
    final uri = _endpoint(
      '/conversations/${Uri.encodeComponent(conversationId)}',
    );

    final data = await _request('GET', uri);

    final conversationData = data['conversation'];
    if (conversationData is! Map<String, dynamic>) {
      throw ChatApiException('بيانات المحادثة غير صالحة.');
    }

    final rawMessages = data['messages'];
    final messages = <ChatMessage>[];

    if (rawMessages is List) {
      for (final item in rawMessages) {
        if (item is Map<String, dynamic>) {
          messages.add(
            ChatMessage(
              item['role']?.toString() ?? 'assistant',
              item['content']?.toString() ?? '',
            ),
          );
        }
      }
    }

    return ConversationDetails(
      conversation:
          SavedConversation.fromJson(conversationData),
      messages: messages,
    );
  }

  /// Delete one saved conversation.
  Future<void> deleteConversation(
    String conversationId,
  ) async {
    await _request(
      'DELETE',
      _endpoint(
        '/conversations/${Uri.encodeComponent(conversationId)}',
      ),
    );
  }

  /// Everything the server holds (used to refresh the on-device backup).
  /// [since] is a server timestamp: only newer conversations are returned.
  Future<Map<String, dynamic>> backup({
    double? since,
    bool includeConversations = true,
  }) {
    return _request(
      'GET',
      _endpoint('/backup', query: {
        if (since != null) 'since': since.toString(),
        'include_conversations': includeConversations.toString(),
      }),
    );
  }

  /// Gives the server data it lost (conversations, memories, ...).
  Future<Map<String, dynamic>> restore(Map<String, dynamic> data) {
    return _request('POST', _endpoint('/restore'), body: data);
  }

  /// الأسئلة المؤجلة (C5B4): يُنادى فقط من `DeferredLearningSync` بعد موافقة
  /// المستخدم الصريحة. الخادم يحفظها بمعرّفها الثابت بلا تكرار، وردّه نتيجة
  /// كل معرّف (`results`)؛ ليست معرفة ولا إجابات.
  Future<Map<String, dynamic>> syncDeferredQuestions(
    List<Map<String, Object?>> items,
  ) {
    return _request(
      'POST',
      _endpoint('/deferred-questions/sync'),
      body: {'items': items},
    );
  }

  /// Rename one saved conversation.
  Future<void> renameConversation(
    String conversationId,
    String title,
  ) async {
    await _request(
      'PATCH',
      _endpoint(
        '/conversations/${Uri.encodeComponent(conversationId)}',
      ),
      body: {'title': title},
    );
  }

  /// الجامعة الافتراضية: يطلب من خادم Idrici دروساً من الإنترنت لمواد محددة.
  /// كل درس يعود بمصدره (url) وتاريخ جلبه ودرجة ثقته (imported).
  Future<Map<String, dynamic>> fetchUniversityLessons(
      List<Map<String, dynamic>> subjects) {
    return _request('POST', _endpoint('/university/lessons'),
        body: {'subjects': subjects});
  }

  /// مخبر أبحاث العالم: خطوة مرحلة واحدة (يكتب المحتوى ويولّد الملف في الخادم).
  Future<Map<String, dynamic>> worldLabStage(Map<String, dynamic> request) {
    return _request('POST', _endpoint('/world/lab/stage'),
        body: request, timeout: const Duration(seconds: 150));
  }

  /// حوار قصير بين وكيلين في العالم (النص من النموذج، بلا أسرار).
  Future<Map<String, dynamic>> worldDialogue(Map<String, dynamic> request) {
    return _request('POST', _endpoint('/world/dialogue'),
        body: request, timeout: const Duration(seconds: 60));
  }

  // ---- الخادم الدائم للعالم (backend/world_server.py). المسارات الحقيقية فقط:
  // GET /world/server/state | GET /world/server/salaries | GET/POST /world/lab/jobs |
  // GET /world/lab/jobs/{id}/events | POST /world/lab/jobs/{id}/{pause|resume|stop} |
  // GET /world/library | GET /world/library/file | POST /world/library/upload.
  // (POST /world/server/tick يحتاج X-World-Worker-Key السري، فلا يستدعيه الهاتف أبداً: التحريك للعامل أو cron.)

  static final RegExp _worldJobId = RegExp(r'^[A-Za-z0-9_.:\-]{1,130}$');

  /// طلب JSON لنقاط الخادم الدائم. هذه النقاط ترد برفضها كـ {ok:false,error:{code,message}} مع 4xx،
  /// فنُرجع ذلك الجسم (مع httpStatus) بدل رميه كي لا يضيع الرمز (duplicate_product / job_conflict ...).
  /// أما 401/5xx وغيرها فتُرمى ChatApiException كبقية الطلبات.
  Future<Map<String, dynamic>> _worldJson(
    String method,
    Uri uri, {
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    late http.Response response;
    try {
      response = method == 'GET'
          ? await http.get(uri, headers: _headers).timeout(timeout)
          : await http
              .post(uri, headers: _headers, body: jsonEncode(body ?? {}))
              .timeout(timeout);
    } catch (e) {
      throw ChatApiException('تعذر الاتصال بالخادم: $e', offline: true);
    }
    Map<String, dynamic> data = {};
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, dynamic>) data = decoded;
    } catch (_) {}
    if (response.statusCode >= 200 && response.statusCode < 300) return data;
    if (data['ok'] == false && data['error'] is Map) {
      return {...data, 'httpStatus': response.statusCode};
    }
    throw ChatApiException(
      data['detail']?.toString() ?? 'HTTP ${response.statusCode}',
      statusCode: response.statusCode,
    );
  }

  /// ساعة العالم الخادمية + المحافظ + الرواتب + المهام + عمر آخر نبضة (state.server.tickAgeSeconds).
  Future<Map<String, dynamic>> worldServerState() =>
      _worldJson('GET', _endpoint('/world/server/state'),
          timeout: const Duration(seconds: 20));

  /// لقطة محاكاة العالم الخادمية: مكان/نشاط/مزاج/أهداف كل وكيل + آخر مباراة + cursor الأحداث.
  Future<Map<String, dynamic>> worldSimSnapshot() =>
      _worldJson('GET', _endpoint('/world/sim/snapshot'),
          timeout: const Duration(seconds: 20));

  /// أحداث المحاكاة بعد cursor (حوارات، قراءة، دراسة، مباراة، رواتب، منتجات...). idempotent بالمؤشر.
  Future<Map<String, dynamic>> worldSimEvents({int since = 0, int limit = 120}) =>
      _worldJson('GET',
          _endpoint('/world/sim/events', query: {'since': '$since', 'limit': '$limit'}),
          timeout: const Duration(seconds: 20));

  /// تشخيص الخادم الصادق (عامل/نبض/مزوّد AI/بحث/مهام/محاكاة).
  Future<Map<String, dynamic>> worldServerHealth() =>
      _worldJson('GET', _endpoint('/world/server/health'),
          timeout: const Duration(seconds: 20));

  static final RegExp _worldAgentId = RegExp(r'^[a-z]{2,12}$');

  /// حالة دار الثقافة (لكل وكيل: سقف، آخر نجاح/خطأ، عدد المصادر) والمزوّدات المهيّأة.
  Future<Map<String, dynamic>> worldCultureStatus() =>
      _worldJson('GET', _endpoint('/world/culture/status'),
          timeout: const Duration(seconds: 20));

  Future<Map<String, dynamic>> worldCultureSources(String agentId) {
    if (!_worldAgentId.hasMatch(agentId)) {
      throw ChatApiException('معرّف وكيل غير صالح.');
    }
    return _worldJson('GET',
        _endpoint('/world/culture/sources', query: {'agent': agentId, 'limit': '30'}),
        timeout: const Duration(seconds: 20));
  }

  /// بحث يدوي واحد (يخضع للسقف اليومي على الخادم؛ الجلب يتم من الخادم فقط).
  Future<Map<String, dynamic>> worldCultureSearch(String agentId, {String? query}) {
    if (!_worldAgentId.hasMatch(agentId)) {
      throw ChatApiException('معرّف وكيل غير صالح.');
    }
    return _worldJson('POST', _endpoint('/world/culture/search'),
        body: {'agentId': agentId, if (query != null) 'query': query},
        timeout: const Duration(seconds: 45));
  }

  /// يحوّل ما تعلّمه الوكيل إلى مشروع مخبر مرتبط بمصادره.
  Future<Map<String, dynamic>> worldCultureProject(String agentId) {
    if (!_worldAgentId.hasMatch(agentId)) {
      throw ChatApiException('معرّف وكيل غير صالح.');
    }
    return _worldJson('POST', _endpoint('/world/culture/project'),
        body: {'agentId': agentId}, timeout: const Duration(seconds: 20));
  }

  /// كل الرواتب المصروفة خادمياً (صف واحد لكل وكيل وفترة).
  Future<Map<String, dynamic>> worldServerSalaries() =>
      _worldJson('GET', _endpoint('/world/server/salaries'),
          timeout: const Duration(seconds: 20));

  /// مهام المخبر الدائمة (مُعرّف دائم لكل مهمة، تُستأنف بعد إغلاق التطبيق).
  Future<Map<String, dynamic>> worldLabJobs() =>
      _worldJson('GET', _endpoint('/world/lab/jobs'),
          timeout: const Duration(seconds: 20));

  /// يبدأ مهمة بمفتاح تكرار: إعادة الإرسال بالمفتاح نفسه لا تنشئ مهمة ثانية.
  Future<Map<String, dynamic>> worldLabStartJob({
    required String agentId,
    required String idempotencyKey,
    String? kind,
  }) =>
      _worldJson('POST', _endpoint('/world/lab/jobs'),
          body: {
            'agentId': agentId,
            'idempotencyKey': idempotencyKey,
            if (kind != null) 'kind': kind,
          },
          timeout: const Duration(seconds: 20));

  /// pause | resume | stop لمهمة موجودة (resume تعيد المهمة الفاشلة من آخر مرحلة دون فقد التقدم).
  Future<Map<String, dynamic>> worldLabJobAction(String jobId, String action) {
    if (!_worldJobId.hasMatch(jobId) ||
        !const {'pause', 'resume', 'stop'}.contains(action)) {
      throw ChatApiException('معرّف مهمة أو إجراء غير صالح.');
    }
    return _worldJson('POST', _endpoint('/world/lab/jobs/$jobId/$action'),
        timeout: const Duration(seconds: 20));
  }

  /// منتجات المكتبة الدائمة (بياناتها الوصفية وبصمات ملفاتها فقط؛ الملف نفسه عبر worldLibraryFile).
  Future<Map<String, dynamic>> worldLibrary({double since = 0}) =>
      _worldJson('GET', _endpoint('/world/library', query: {'since': '$since'}),
          timeout: const Duration(seconds: 40));

  /// رفع عمل محلي إلى المكتبة الدائمة (الخادم يعيد فحص SHA-256 والنوع، ويمنع التكرار بـ workId+version).
  Future<Map<String, dynamic>> worldLibraryUpload(Map<String, dynamic> product) =>
      _worldJson('POST', _endpoint('/world/library/upload'),
          body: product, timeout: const Duration(seconds: 120));

  /// ينزّل ملف منتج. يعيد البايتات والبصمة التي أعلنها الخادم (X-Content-SHA256)؛ التحقق منها على المستدعي.
  Future<WorldFileDownload> worldLibraryFile(String productId, String name) async {
    final uri = _endpoint('/world/library/file',
        query: {'product': productId, 'name': name});
    late http.Response response;
    try {
      response = await http
          .get(uri, headers: _headers)
          .timeout(const Duration(seconds: 120));
    } catch (e) {
      throw ChatApiException('تعذر الاتصال بالخادم: $e', offline: true);
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      var detail = 'HTTP ${response.statusCode}';
      try {
        final d = jsonDecode(utf8.decode(response.bodyBytes));
        if (d is Map && d['error'] is Map) {
          detail = '${(d['error'] as Map)['code']}';
        } else if (d is Map && d['detail'] != null) {
          detail = '${d['detail']}';
        }
      } catch (_) {}
      throw ChatApiException(detail, statusCode: response.statusCode);
    }
    return WorldFileDownload(
        response.bodyBytes, response.headers['x-content-sha256']);
  }

  /// Everything the agent remembers (saved + learned facts).
  Future<List<SavedMemory>> listMemories() async {
    final data = await _request('GET', _endpoint('/memories'));
    final items = data['memories'];
    if (items is! List) return [];
    return items
        .whereType<Map<String, dynamic>>()
        .map(SavedMemory.fromJson)
        .toList();
  }

  /// تجارب الخادم (B123): القراءة فقط عبر النقطة الموجودة `GET /experiences`.
  Future<List<SavedExperience>> listExperiences() async {
    final data = await _request('GET', _endpoint('/experiences'));
    final items = data['experiences'];
    if (items is! List) return [];
    return items
        .whereType<Map<String, dynamic>>()
        .map(SavedExperience.fromJson)
        .toList();
  }

  /// مهارات الخادم (B124): القراءة فقط عبر النقطة الموجودة `GET /skills`.
  Future<List<SavedSkill>> listSkills() async {
    final data = await _request('GET', _endpoint('/skills'));
    final items = data['skills'];
    if (items is! List) return [];
    return items
        .whereType<Map<String, dynamic>>()
        .map(SavedSkill.fromJson)
        .toList();
  }

  /// تاريخ مهارة الخادم: إصداراتها ونتائجها ومقترحاتها (قراءة فقط، B95).
  Future<Map<String, dynamic>> skillHistory(int id) =>
      _request('GET', _endpoint('/skills/$id/history'));

  /// تقييم مهارة الخادم من سجل تشغيلها وبؤر الإخفاق (قراءة فقط، B83).
  Future<Map<String, dynamic>> skillEvaluation(int id) =>
      _request('GET', _endpoint('/skills/$id/evaluation'));

  /// آخر تشغيلات مهارة الخادم بنتائجها وإخفاقاتها (قراءة فقط، B83).
  Future<Map<String, dynamic>> skillRuns(int id, {int limit = 20}) =>
      _request(
          'GET', _endpoint('/skills/$id/runs', query: {'limit': '$limit'}));

  /// سجل تفعيل مهارة الخادم ورجوعاتها (قراءة فقط، B94).
  Future<Map<String, dynamic>> skillActivations(int id, {int limit = 20}) =>
      _request('GET',
          _endpoint('/skills/$id/activations', query: {'limit': '$limit'}));

  // ---- مكتبة الأساليب (C3): نقاط الخادم /methods/* (انظر method_library.py)

  /// يبحث الخادم عن الأسلوب في مصادر حقيقية ويعيد حزمة معرفة موثَّقة. عند
  /// انقطاع المصادر يردّ 503 برمز offline فيُؤجَّل البحث ولا يضيع الاسم.
  Future<Map<String, dynamic>> researchMethod(
    String name, {
    Map<String, dynamic>? known,
    List<Map<String, dynamic>> history = const [],
    Map<String, dynamic>? clarification,
    bool havePack = false,
    bool refresh = false,
  }) =>
      _request('POST', _endpoint('/methods/research'), body: {
        'name': name,
        if (known != null) 'known': known,
        if (history.isNotEmpty) 'history': history,
        if (clarification != null) 'clarification': clarification,
        if (havePack) 'have_pack': true,
        if (refresh) 'refresh': true,
      });

  /// شرح بلغة مختارة، أو «تعمّق أكثر» عند تحديد [focus].
  Future<Map<String, dynamic>> explainMethod({
    required String name,
    required String lang,
    required Map<String, dynamic> pack,
    String? focus,
  }) =>
      _request('POST', _endpoint('/methods/explain'), body: {
        'name': name,
        'lang': lang,
        'pack': pack,
        if (focus != null) 'focus': focus,
      });

  /// امتحان بمستوى 1..6 دون تكرار الأسئلة [avoid].
  Future<Map<String, dynamic>> examMethod({
    required String name,
    required String lang,
    required int level,
    required Map<String, dynamic> pack,
    required List<String> avoid,
  }) =>
      _request('POST', _endpoint('/methods/exam'), body: {
        'name': name,
        'lang': lang,
        'level': level,
        'pack': pack,
        'avoid': avoid,
      });

  /// تصحيح إجابات امتحان (المجموع يُعاد حسابه على الخادم).
  Future<Map<String, dynamic>> gradeMethod({
    required Map<String, dynamic> exam,
    required Map<String, String> answers,
    required String lang,
  }) =>
      _request('POST', _endpoint('/methods/grade'),
          body: {'exam': exam, 'answers': answers, 'lang': lang});

  Future<void> deleteMemory(int id) async {
    await _request('DELETE', _endpoint('/memories/$id'));
  }

  /// حذف نهائي لعنصر على الخادم (B128A): `DELETE /<collection>/<id>`، مع
  /// `request_id` و`shared_id` اختياريين يُسجَّلان مع أثر الحذف. الخادم يعدّ
  /// تكرار الحذف نجاحاً (`already_deleted`). [collection] هو `memories` أو
  /// `experiences` أو `skills`. لا مسار حذف جديد في الخادم: النقاط الموجودة
  /// نفسها.
  ///
  /// B128A2: يعيد ردّ الخادم نفسه (`verified` و`already_deleted`)؛ لا يُعدّ
  /// الحذف مؤكَّداً إلا إذا أعاد الخادم `verified: true`.
  Future<Map<String, dynamic>> deleteServerItem(String collection, int id,
      {String? requestId, String? sharedId}) {
    final query = <String, String>{
      if (requestId != null && requestId.isNotEmpty) 'request_id': requestId,
      if (sharedId != null && sharedId.isNotEmpty) 'shared_id': sharedId,
    };
    return _request('DELETE',
        _endpoint('/$collection/$id', query: query.isEmpty ? null : query));
  }

  /// يضبط حالة عنصر عقل على الخادم: [state] هو `disabled` أو `active` (B127B2).
  /// [collection] هو `memories` أو `experiences` أو `skills`. لا حذف هنا.
  /// العقد المفترض: `PATCH /<collection>/<id>/state` بجسم
  /// `{"state": ..., "requested_at": <ISO UTC>}`؛ الخادم الذي يدعم الطابع
  /// يتجاهل الطلب الأقدم من حالته الحالية. 2xx هو التأكيد، وإن أعاد الخادم
  /// `state` فيجب أن يطابق المطلوب وإلا يُعدّ الطلب غير مؤكَّد.
  Future<void> setServerItemState(
      String collection, int id, String state, DateTime requestedAt) async {
    final data = await _request('PATCH', _endpoint('/$collection/$id/state'),
        body: {
          'state': state,
          'requested_at': requestedAt.toUtc().toIso8601String(),
        });
    final echoed = data['state'];
    if (echoed != null && echoed != state) {
      throw ChatApiException('الخادم لم يؤكد الحالة المطلوبة.');
    }
  }

  /// حالة التعلم التلقائي المحفوظة على الخادم (B119).
  Future<LearningSettingsState> getLearningSettings() async {
    final data = await _request('GET', _endpoint('/learning/settings'));
    return LearningSettingsState.fromJson(data);
  }

  /// يشغّل التعلم التلقائي أو يوقفه مؤقتاً؛ الخادم يحفظه بشكل دائم
  /// ويطبّقه على اكتساب المعلومات الجديدة فقط (B119).
  Future<LearningSettingsState> setAutoLearn(bool enabled) async {
    final data = await _request(
      'PUT',
      _endpoint('/learning/settings'),
      body: {'auto_learn': enabled},
    );
    return LearningSettingsState.fromJson(data);
  }

  /// المزودون والنماذج المتاحة للاختيار (من سجل مزودي الخادم).
  Future<ChatModelCatalog> fetchChatModels() async {
    final data = await _request('GET', _endpoint('/chat/models'));
    return ChatModelCatalog.fromJson(data);
  }

  /// Send a message and return the assistant reply.
  Future<String> send(
    String message,
    List<ChatMessage> previous, {
    String? imageBase64,
    bool fromVoice = false,
    String? conversationId,
    List<Map<String, Object?>>? localContext,
    // اختيار صريح من المستخدم؛ null = السلوك السابق (الافتراضي/التلقائي).
    String? provider,
    String? model,
    // مرفقات محلية تُقرأ وتُرسل بتدفق Base64 بعد موافقة المستخدم الصريحة.
    List<PendingAttachment>? attachments,
    // ملاحظات الخادم عمّا لم يُقرأ من المرفقات (وتجاهل الصور).
    void Function(List<String> notes)? onNotes,
    void Function(double progress)? onUploadProgress,
  }) async {
    // C5: رسائل الخطأ والرسائل المعلّقة (لم تصل الخادم) لا تدخل السجل.
    final real =
        previous.where((m) => !m.isError && !m.isPending).toList();

    final recent = real.length > maxHistory
        ? real.sublist(real.length - maxHistory)
        : real;

    final history = recent
        .map((m) => {
              'role': m.role,
              'content': m.text,
            })
        .toList();

    final body = <String, dynamic>{
      'message': message,
      'input_mode': fromVoice ? 'voice' : 'text',
      'history': history,
      if (conversationId != null)
        'conversation_id': conversationId,
      if (imageBase64 != null && imageBase64.isNotEmpty)
        'image': imageBase64,
      if (provider != null && provider.isNotEmpty && model != null) ...{
        'provider': provider,
        'model': model,
      },
      // B126: عناصر العقل المحلي. لا يُمرَّر هنا إلا ما أجازته بوابة الخصوصية
      // (BrainContextSharingPolicy)؛ القائمة الفارغة أو null = لا يُرسل شيء،
      // ولا حقل موافقة. الخادم يتجاهلها أصلاً بلا موافقة صريحة في الطلب.
      if (localContext != null && localContext.isNotEmpty) ...{
        'local_context': localContext,
        'local_context_consent': true,
      },
    };

    final hasFiles = attachments != null && attachments.isNotEmpty;
    final data = hasFiles
        ? await _requestWithAttachments(
            Uri.parse(_url), body, attachments!,
            timeout: const Duration(seconds: 300),
            onUploadProgress: onUploadProgress,
          )
        : await _request(
            'POST', Uri.parse(_url), body: body,
            timeout: const Duration(seconds: 90),
          );

    if (onNotes != null) {
      final notes = <String>[
        if (data['attachment_notes'] is List)
          for (final n in data['attachment_notes'] as List) n.toString(),
        if (data['image_ignored'] == true)
          'النموذج المختار لا يدعم الصور، فتم تجاهلها.',
      ];
      if (notes.isNotEmpty) onNotes(notes);
    }

    final reply = data['reply']?.toString();

    if (reply == null || reply.isEmpty) {
      throw ChatApiException('لم يصل رد من الخادم.');
    }

    return reply;
  }
}
