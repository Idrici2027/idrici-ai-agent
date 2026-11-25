import '../brain/experience_learning.dart';
import '../brain/brain_knowledge.dart';
import '../brain/brain_experience.dart';

/// C41: read/reuse lessons from the existing ExperienceLearningEngine.
/// Recording and extracting lessons are explicit write operations; this
/// adapter never turns a proposed/failed experience into verified evidence.
class ExperienceLearningAdapter {
  const ExperienceLearningAdapter(this.engine);
  final ExperienceLearningEngine engine;

  List<SimilarExperience> retrieve(String goal, {int limit = 5}) =>
      engine.findSimilar(goal, limit: limit, includeFailed: true);

  String briefing(String goal, {int limit = 5}) =>
      engine.formatBriefing(retrieve(goal, limit: limit));

  BrainExperience record({
    required String goal,
    required List<ExperienceStep> steps,
    String? sourceRef,
    required bool userApproved,
  }) {
    if (!userApproved) throw StateError('User approval is required to persist an experience.');
    return engine.record(goal: goal, steps: steps, sourceRef: sourceRef);
  }

  BrainExperience complete({
    required String experienceId,
    required RunOutcome outcome,
    String summary = '',
    List<String> worked = const [],
    List<String> failed = const [],
    bool verified = false,
    required bool userApproved,
  }) {
    if (!userApproved) throw StateError('User approval is required to save experience results.');
    return engine.complete(experienceId, outcome: outcome, summary: summary,
        worked: worked, failed: failed, verified: verified);
  }

  List<BrainKnowledge> extractLessons(String experienceId, {
    List<String> lessons = const [],
    required bool userApproved,
  }) {
    if (!userApproved) throw StateError('User approval is required to persist lessons.');
    return engine.extractLessons(experienceId, lessons: lessons);
  }
}
