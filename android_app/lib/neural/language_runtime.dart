import 'brain_context_adapter.dart';
import 'idrisi/evidence_graph.dart';
import 'idrisi/idrisi_prompt.dart';
import 'idrisi/local_answer_engine.dart';
import 'knowledge_adapter.dart';
import 'text_generator.dart';

/// C38 + مهمة a1: نقطة الاستدلال المحلي الواحدة. لا تتحول إلى خادم أبداً.
///
/// * [engine]: مسار إدريسي الفعلي (أدلة → ربط → نموذج عصبي → فحص تأسيس → بديل مُركَّب).
/// * [generator]: المولّد الأولي القديم؛ يبقى للتوافق مع [respond] فقط.
class LanguageRuntime {
  const LanguageRuntime({this.generator, this.brainContext, this.knowledge, this.engine})
      : assert(generator != null || engine != null,
            'يلزم generator أو engine.');

  final TextGenerationEngine? generator;
  final BrainContextAdapter? brainContext;
  final KnowledgeAdapter? knowledge;
  final LocalAnswerEngine? engine;

  bool get hasNeuralModel => engine?.neuralAvailable ?? false;

  /// جواب محلي كامل من أدلة جاهزة؛ يعمل دون إنترنت.
  LocalAnswer answer(String question,
      {List<EvidenceItem> evidence = const [], List<PromptTurn> history = const []}) {
    final e = engine;
    if (e == null) {
      throw StateError('محرك إدريسي المحلي غير مهيأ في LanguageRuntime.');
    }
    return e.answer(question: question, candidates: evidence, history: history);
  }

  /// المسار القديم (C38): يجمّع السياق نصاً ثم يمرره للمولّد. بموافقة صريحة لكل استدعاء.
  Future<String> respond(String prompt, {
    int maxNewTokens = 24,
    bool includeBrainContext = false,
    bool includeKnowledge = false,
  }) async {
    if (prompt.trim().isEmpty) throw ArgumentError('Prompt cannot be empty.');
    final gen = generator;
    if (gen == null) {
      // لا مولّد أولي: نمرّ عبر محرك إدريسي بأدلة السياق المطلوبة.
      final evidence = <EvidenceItem>[];
      if (includeBrainContext) {
        final adapter = brainContext;
        if (adapter == null) throw StateError('Brain context adapter is not configured.');
        final snapshot = await adapter.collect(consent: true);
        evidence.addAll(evidenceFromEntries(snapshot.textEntries));
      }
      if (includeKnowledge) {
        final adapter = knowledge;
        if (adapter == null) throw StateError('Knowledge adapter is not configured.');
        final snapshot = await adapter.collect(consent: true, query: prompt);
        evidence.addAll(evidenceFromEntries(snapshot.textEntries));
      }
      return answer(prompt.trim(), evidence: evidence).text;
    }
    final parts = <String>[prompt.trim()];
    if (includeBrainContext) {
      final adapter = brainContext;
      if (adapter == null) throw StateError('Brain context adapter is not configured.');
      final snapshot = await adapter.collect(consent: true);
      parts.addAll(snapshot.textEntries);
    }
    if (includeKnowledge) {
      final adapter = knowledge;
      if (adapter == null) throw StateError('Knowledge adapter is not configured.');
      final snapshot = await adapter.collect(consent: true, query: prompt);
      parts.addAll(snapshot.textEntries);
    }
    return gen.generate(parts.join('\n'), maxNewTokens: maxNewTokens);
  }

  /// يحوّل أسطر المحوّلات ('Memory: ...', 'Skill: ...', 'Knowledge: ...',
  /// 'Experience: ...') إلى أدلة مصنّفة. السطر بلا بادئة معروفة يُعدّ ذكرى.
  static List<EvidenceItem> evidenceFromEntries(Iterable<String> entries) {
    final out = <EvidenceItem>[];
    for (final raw in entries) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      EvidenceKind kind = EvidenceKind.memory;
      var text = line;
      const prefixes = <String, EvidenceKind>{
        'Memory:': EvidenceKind.memory,
        'Knowledge search:': EvidenceKind.knowledge,
        'Knowledge:': EvidenceKind.knowledge,
        'Experience:': EvidenceKind.experience,
        'Skill:': EvidenceKind.skill,
        'Method:': EvidenceKind.method,
      };
      for (final e in prefixes.entries) {
        if (line.startsWith(e.key)) {
          kind = e.value;
          text = line.substring(e.key.length).trim();
          break;
        }
      }
      if (text.isNotEmpty) out.add(EvidenceItem(kind, text));
    }
    return out;
  }
}
