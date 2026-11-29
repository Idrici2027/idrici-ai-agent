import 'evidence_graph.dart';
import 'idrisi_prompt.dart';

/// مُركِّب الجواب الحتمي (بديل آمن عن النموذج العصبي). يصوغ جواباً عربياً
/// مترابطاً من الخطة نفسها دون اختلاق أي معلومة: كل ما يقوله مأخوذ من الأدلة.
class AnswerComposer {
  const AnswerComposer();

  static const List<String> connectors = [
    'وبناءً على ذلك',
    'وفي هذا السياق',
    'وللتوضيح',
  ];

  static const String unknownText =
      'لا أملك في ذاكرتي ما يكفي للإجابة عن هذا بدقة. إن أخبرتني بالمزيد فسأحفظه وأستفيد منه.';

  String compose(AnswerPlan plan, String question, List<PromptTurn> history) {
    switch (plan.intent) {
      case 'chat':
        return _chat(plan.chatKind, history);
      case 'unknown':
        return unknownText;
    }
    if (plan.evidence.isEmpty) {
      final h = plan.historySupport;
      if (h != null) return 'قلتَ لي سابقاً: ${_sentence(h)}';
      return unknownText;
    }
    final parts = <String>[];
    var connector = 0;
    for (var i = 0; i < plan.evidence.length; i++) {
      final p = plan.evidence[i];
      final line = _render(p.item, plan.intent, first: i == 0);
      if (p.related && i > 0) {
        parts.add('${connectors[connector % connectors.length]}: $line');
        connector++;
      } else {
        parts.add(line);
      }
    }
    return parts.join(' ');
  }

  String _render(EvidenceItem item, String intent, {required bool first}) {
    final text = _sentence(item.text);
    switch (item.kind) {
      case EvidenceKind.memory:
        return 'أذكر أن $text';
      case EvidenceKind.knowledge:
        return text;
      case EvidenceKind.experience:
        return 'بحسب تجربة سابقة: $text';
      case EvidenceKind.skill:
        return first && intent == 'howto' ? 'للقيام بذلك — $text' : 'والمهارة المناسبة: $text';
      case EvidenceKind.method:
        return 'الأسلوب المقترح: $text';
    }
  }

  String _sentence(String t) {
    final s = t.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (s.isEmpty) return s;
    return RegExp(r'[.!؟?]$').hasMatch(s) ? s : '$s.';
  }

  String _chat(String? kind, List<PromptTurn> history) {
    switch (kind) {
      case 'greet':
        return 'أهلاً بك! أنا إدريسي، كيف أستطيع مساعدتك؟';
      case 'how':
        return 'أنا بخير والحمد لله، شكراً لسؤالك. كيف أخدمك؟';
      case 'who':
        return 'أنا إدريسي، مساعدك الشخصي. أعمل على هاتفك، وأستطيع الإجابة دون إنترنت بالاعتماد على ذاكرتي ومعرفتي المحفوظة.';
      case 'cap':
        return 'أستطيع تذكر ما تخبرني به، والإجابة من معرفتي وتجاربي ومهاراتي المحفوظة، وأعمل دون إنترنت لكن بقدرات محدودة.';
      case 'offline':
        return 'نعم، أعمل دون إنترنت بنموذجي المحلي على الهاتف، لكن قدراتي أبسط من الخادم وأعتمد على ما حفظته.';
      case 'thanks':
        return 'العفو، يسعدني أن أساعدك.';
      case 'bye':
        return 'مع السلامة! أراك قريباً.';
      case 'repeat':
        for (var i = history.length - 1; i >= 0; i--) {
          if (history[i].role == 'b' && history[i].text.trim().isNotEmpty) {
            return 'قلت لك: ${history[i].text.trim()}';
          }
        }
        return 'لا أجد في هذه المحادثة شيئاً سابقاً أكرره.';
    }
    return unknownText;
  }
}
