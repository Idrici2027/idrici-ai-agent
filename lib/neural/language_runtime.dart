import 'text_generator.dart';
import 'brain_context_adapter.dart';
import 'knowledge_adapter.dart';

/// C38: one local inference entry point. It never silently switches to a server.
class LanguageRuntime {
  const LanguageRuntime({required this.generator, this.brainContext, this.knowledge});
  final TextGenerator generator;
  final BrainContextAdapter? brainContext;
  final KnowledgeAdapter? knowledge;

  Future<String> respond(String prompt, {
    int maxNewTokens = 24,
    bool includeBrainContext = false,
    bool includeKnowledge = false,
  }) async {
    if (prompt.trim().isEmpty) throw ArgumentError('Prompt cannot be empty.');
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
    return generator.generate(parts.join('\n'), maxNewTokens: maxNewTokens);
  }
}
