
import 'package:flutter/material.dart';

import '../chat_api.dart';
import '../idrici_design.dart';
import '../idrici_icons.dart';
import '../learning/learning_hub.dart';
import '../learning/dialogue_learning.dart';

/// شاشة حوار مستقل تقوده Idrici مع النموذج الخلفي.
class DialogueScreen extends StatefulWidget {
  const DialogueScreen({super.key, required this.api, required this.hub});

  final ChatApi api;
  final LearningHub hub;

  @override
  State<DialogueScreen> createState() => _DialogueScreenState();
}

class _DialogueScreenState extends State<DialogueScreen> {
  final TextEditingController _input = TextEditingController();
  final TextEditingController _topicInput = TextEditingController();
  final ScrollController _scroll = ScrollController();

  DialogueSessionState _state = DialogueSessionState.idle;
  String? _topic;
  final List<_DialogueTurn> _turns = <_DialogueTurn>[];
  bool _sending = false;
  DialogueReport? _report;

  late final DialogueLearningSession _session = DialogueLearningSession(
    api: widget.api,
    hub: widget.hub,
    onTurn: _onTurn,
    onComplete: _onComplete,
  );

  @override
  void dispose() {
    _input.dispose();
    _topicInput.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onTurn({required String speaker, required String text}) {
    if (!mounted) return;
    setState(() {
      _turns.add(_DialogueTurn(speaker: speaker, text: text));
    });
    _scrollToBottom();
  }

  void _onComplete(DialogueReport report) {
    if (!mounted) return;
    setState(() {
      _report = report;
      _state = DialogueSessionState.completed;
      _sending = false;
    });
  }

  Future<void> _startDialogue(String topic) async {
    final cleanTopic = topic.trim();
    if (cleanTopic.isEmpty || _sending || _session.isActive) return;

    setState(() {
      _topic = cleanTopic;
      _turns.clear();
      _report = null;
      _state = DialogueSessionState.active;
      _sending = true;
    });

    try {
      await _session.start(topic: cleanTopic);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _state = DialogueSessionState.idle;
        _sending = false;
      });
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
        });
      }
    }
  }

  Future<void> _sendUserMessage() async {
    final text = _input.text.trim();
    if (text.isEmpty || !_session.isActive || _sending) return;

    _input.clear();

    setState(() {
      _sending = true;
    });

    try {
      await _session.userSays(text);
    } catch (_) {
      if (mounted) {
        _onTurn(
          speaker: 'إدريسي',
          text: 'حدث خطأ أثناء معالجة الرسالة. حاول مجدداً.',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
        });
      }
    }
  }

  Future<void> _endDialogue() async {
    if (!_session.isActive || _sending) return;

    setState(() {
      _sending = true;
    });

    try {
      await _session.end();
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
        });
      }
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;

      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _state == DialogueSessionState.idle
              ? 'حوار مستقل'
              : _report != null
                  ? 'انتهى الحوار'
                  : 'الحوار مع إدريسي',
        ),
      ),
      body: _state == DialogueSessionState.idle
          ? _buildTopicPicker()
          : _buildDialogue(),
    );
  }

  Widget _buildTopicPicker() {
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const IdriciIcon(
              IdriciIcons.bulb,
              size: 64,
              color: IdriciColors.accent,
            ),
            const SizedBox(height: 24),
            const Text(
              'حوار مستقل مع إدريسي',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                'يدير إدريسي هذا الحوار معك: يختار الموضوع، '
                'يطرح الأسئلة، يتابع الإجابات، ويستخلص التعلم.',
                textAlign: TextAlign.center,
                style: TextStyle(color: IdriciColors.textDim),
              ),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: 320,
              child: TextField(
                controller: _topicInput,
                enabled: !_sending,
                decoration: const InputDecoration(
                  labelText: 'موضوع الحوار',
                  hintText: 'مثلاً: البرمجة، التاريخ، اللغة العربية...',
                  border: OutlineInputBorder(),
                ),
                onChanged: (value) {
                  setState(() {
                    _topic = value.trim();
                  });
                },
                onSubmitted: _startDialogue,
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: !_sending && (_topic?.trim().isNotEmpty ?? false)
                  ? () => _startDialogue(_topic!)
                  : null,
              icon: const IdriciIcon(IdriciIcons.bulb, size: 20),
              label: Text(_sending ? 'جارٍ بدء الحوار...' : 'بدء الحوار'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDialogue() {
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.all(16),
            itemCount: _turns.length,
            itemBuilder: (context, index) {
              final turn = _turns[index];
              final isIdri = turn.speaker == 'إدريسي';

              return _DialogueBubble(
                speaker: turn.speaker,
                text: turn.text,
                isIdri: isIdri,
              );
            },
          ),
        ),
        if (_sending)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: LinearProgressIndicator(),
          ),
        if (_report != null) _buildReportCard(),
        _buildInputArea(),
      ],
    );
  }

  Widget _buildReportCard() {
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'تقرير الحوار',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            const SizedBox(height: 8),
            Text('الموضوع: ${_report!.topic}'),
            Text('عدد الأدوار: ${_report!.turns}'),
            Text(
              'حالة الإكمال: ${_report!.completed ? 'مكتمل' : 'غير مكتمل'}',
            ),
            if (_report!.conversationId != null)
              Text('معرف المحادثة: ${_report!.conversationId}'),
            const SizedBox(height: 12),
            const Text(
              'تم استخلاص التعلم من هذا الحوار وتخزينه في أنظمة العقل الحالية.',
              style: TextStyle(
                fontSize: 13,
                color: IdriciColors.textDim,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInputArea() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).scaffoldBackgroundColor,
        border: Border(top: BorderSide(color: IdriciColors.line)),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _input,
              enabled: _session.isActive && !_sending,
              decoration: const InputDecoration(
                hintText: 'اكتب ردك على إدريسي...',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => _sendUserMessage(),
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            onPressed: _session.isActive && !_sending
                ? _sendUserMessage
                : null,
            icon: const IdriciIcon(IdriciIcons.send, size: 20),
            tooltip: 'إرسال',
          ),
          const SizedBox(width: 8),
          if (_session.isActive)
            IconButton(
              onPressed: !_sending ? _endDialogue : null,
              icon: const IdriciIcon(IdriciIcons.close, size: 20),
              tooltip: 'إنهاء الحوار',
            ),
        ],
      ),
    );
  }
}

/// دور واحد في الحوار.
class _DialogueTurn {
  const _DialogueTurn({
    required this.speaker,
    required this.text,
  });

  final String speaker;
  final String text;
}

/// فقاعة حديث واحدة.
class _DialogueBubble extends StatelessWidget {
  const _DialogueBubble({
    required this.speaker,
    required this.text,
    required this.isIdri,
  });

  final String speaker;
  final String text;
  final bool isIdri;

  @override
  Widget build(BuildContext context) {
    final color = isIdri ? IdriciColors.accent : Colors.blueGrey;

    return Align(
      alignment: isIdri ? Alignment.centerLeft : Alignment.centerRight,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(12),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.85,
        ),
        decoration: BoxDecoration(
          color: color.withOpacity(0.1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              speaker,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: color,
              ),
            ),
            const SizedBox(height: 4),
            Text(text, style: const TextStyle(fontSize: 14)),
          ],
        ),
      ),
    );
  }
}
