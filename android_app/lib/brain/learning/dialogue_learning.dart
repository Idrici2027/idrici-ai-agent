import 'dart:async';
import '../../chat_api.dart';
import '../conversation_learning.dart';
import 'learning_hub.dart';

/// جلسة حوار مستقل تقوده Idrici مع النموذج الخلفي (Groq عبر ChatApi).
///
/// الغرض:让 Idrici تختار موضوعاً، وتطرح أسئلة، وتتابع الحوار، وتُحلل الإجابات،
/// وتُستخلص منها التعلم عبر [ConversationLearningCoordinator] القائم، وتُخزَّن
/// النتائج في المستودعات الموجودة (ذكريات، معرفة، تجارب، مهارات) دون إنشاء
/// نظام موازٍ.
///
/// يعيد استخدام [ChatApi] الحالي و[ConversationLearningCoordinator] الحالي؛
/// لا يُنشئ نموذجاً أو محادثة خلفية جديدة.
class DialogueLearningSession {
  DialogueLearningSession({
    required this.api,
    required this.hub,
    this.onTurn,
    this.onComplete,
  });

  final ChatApi api;
  final LearningHub hub;

  /// يُستدعى بعد كل دور حوار (المسؤول، Idrici).
  final void Function({required String speaker, required String text})? onTurn;

  /// يُستدعى عند انتهاء الجلسة بالتقرير النهائي.
  final void Function(DialogueReport report)? onComplete;

  /// حالة الجلسة.
  DialogueSessionState _state = DialogueSessionState.idle;

  /// معرف المحادثة الحالية (يُنشأ عند البدء).
  String? _conversationId;

  /// عدد الأدوار المنفذة.
  int _turnIndex = 0;

  /// الموضوع المختار للحوار.
  String? _topic;

  /// سجل الرسائل لبناء السياق لكل طلب.
  final List<ChatMessage> _history = <ChatMessage>[];

  /// هل الجلسة جارية؟
  bool get isActive => _state == DialogueSessionState.active;

  /// يبدأ حواراً جديداً بالموضوع المحدد.
  Future<void> start({required String topic}) async {
    if (isActive) return;
    _topic = topic;
    _turnIndex = 0;
    _history.clear();
    _state = DialogueSessionState.active;

    try {
      final saved = await api.createConversation(title: 'حوار: $_topic');
      _conversationId = saved.id;
    } catch (_) {
      _conversationId = 'local-dialogue-${DateTime.now().millisecondsSinceEpoch}';
    }

    // Idrici تبدأ الحوار بتقديم الموضوع.
    await _idriSpeaks(
        'مرحباً! لنبدأ حوارنا حول موضوع: $_topic. أنا إدريسي، وسأقود هذا الحوار بطرح الأسئلة ومناقشة الأفكار معك. ما الذي ترغب في معرفته أولاً؟');
  }

  /// يُرسل رسالة من المستخدم ويُستقبل رد Idrici، ثم يُستخلص التعلم.
  Future<void> userSays(String text) async {
    if (!isActive || text.trim().isEmpty) return;

    _turnIndex++;
    _history.add(ChatMessage('user', text));

    // عرض رسالة المستخدم.
    onTurn?.call(speaker: 'المستخدم', text: text);

    // إرسال الرسالة للخادم واستقبال الرد.
    String assistantText;
    try {
      assistantText = await api.send(
        text,
        _history,
        conversationId: _conversationId,
      );
    } catch (e) {
      assistantText =
          'عذراً، تعذّر التواصل مع النموذج الآن. يمكننا المتابعة لاحقاً.';
    }

    _history.add(ChatMessage('assistant', assistantText));

    // عرض رد Idrici.
    onTurn?.call(speaker: 'إدريسي', text: assistantText);

    // استخلاص التعلم من الدور.
    await hub.learnFromTurn(
      conversationId: _conversationId!,
      turnIndex: _turnIndex,
      userText: text,
      assistantText: assistantText,
    );
  }

  /// Idrici تتابع الحوار بسؤال جديد بناءً على الموضوع والإجابات السابقة.
  Future<void> idriFollowsUp({required String question}) async {
    if (!isActive) return;
    _turnIndex++;
    await _idriSpeaks(question);
  }

  /// ينهي الحوار ويُعيد التقرير النهائي.
  Future<DialogueReport> end() async {
    if (!isActive) {
      return const DialogueReport(
        topic: '',
        turns: 0,
        learningCreated: 0,
        completed: false,
      );
    }

    _state = DialogueSessionState.completed;
    final report = DialogueReport(
      topic: _topic ?? '',
      turns: _turnIndex,
      learningCreated: 0,
      completed: true,
      conversationId: _conversationId ?? '',
    );
    onComplete?.call(report);
    return report;
  }

  /// Idrici تتحدث (تُرسل رسالة كرد أولي أو متابعة).
  Future<void> _idriSpeaks(String text) async {
    onTurn?.call(speaker: 'إدريسي', text: text);

    // تُسجَّل رسالة Idrici في السجل المحلي لبناء السياق، ولكن لا تُرسل إلى
    // الخادم حتى يرد المستخدم؛ يُرسل الزوج (السؤال + الرد) عند userSays.
    _history.add(ChatMessage('assistant', text));
  }
}

/// حالة جلسة الحوار.
enum DialogueSessionState {
  idle,
  active,
  completed,
}

/// تقرير جلسة الحوار.
class DialogueReport {
  const DialogueReport({
    required this.topic,
    required this.turns,
    required this.learningCreated,
    required this.completed,
    this.conversationId,
  });

  final String topic;
  final int turns;
  final int learningCreated;
  final bool completed;
  final String? conversationId;
}

/// واجهة إرسال الرسائل المستخدمة من الجلسة (مجردة للاختبار).
abstract class DialogueChatApi {
  Future<String> createConversation({required String title});
  Future<String> sendMessage({required String conversationId, required String text});
}
