import 'extraction_engine.dart';
import 'extraction_models.dart';
import 'extraction_persister.dart';

// One call from a conversation to the saved Brain (steps 1-5 together).
//
//   KnowledgeExtractionEngine.extract  -> extract / score / classify / merge
//   ExtractionPersister.persist        -> save through the existing
//                                         repositories
//
// EXTRACT ONLY: the conversation is passed to the engine and then dropped;
// only the extracted items (and source references) reach the database.

class ConversationExtractionOutcome {
  const ConversationExtractionOutcome(this.extraction, this.persistence);
  final ExtractionResult extraction;
  final ExtractionPersistReport persistence;
}

class ConversationExtractionService {
  ConversationExtractionService(
      {required this.engine, required this.persister});

  final KnowledgeExtractionEngine engine;
  final ExtractionPersister persister;

  ConversationExtractionOutcome process(ConversationInput input,
      {bool Function(ExtractedItem item)? approve}) {
    final result = engine.extract(input);
    return ConversationExtractionOutcome(
        result, persister.persist(result, approve: approve));
  }
}
