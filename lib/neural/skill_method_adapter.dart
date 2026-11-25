import '../brain/skills_engine.dart';
import '../brain/brain_disable.dart';
import '../methods/method_directory.dart';
import '../methods/method_selector.dart';
import '../methods/method_skill_bridge.dart';

/// C42: uses the existing skill engine and documented method selector.
/// Suggestions remain advisory; this class does not execute arbitrary methods.
class SkillMethodAdapter {
  const SkillMethodAdapter({required this.skills, this.methods = const MethodDirectory()});
  final SkillsEngine skills;
  final MethodDirectory methods;

  List<SkillMatch> retrieveSkills(String task, {int limit = 3}) =>
      skills.retrieveForTask(task, limit: limit);

  String skillBriefing(String task, {int limit = 3}) =>
      skills.formatBriefing(retrieveSkills(task, limit: limit));

  MethodSelection selectMethod(MethodTask task) => selectMethodFor(task);

  Future<List<String>> availableMethodNames() async =>
      (await methods.existing()).map((e) => e.name).toList(growable: false);

  Future<MethodSkillLink> linkExperiment({
    required String methodId,
    required String skillId,
    required String experimentId,
    required String objective,
  }) async {
    final method = await methods.findById(methodId);
    if (method == null) throw ArgumentError.value(methodId, 'methodId', 'Unknown method.');
    final skillView = skills.getView(skillId);
    if (skillView.skill.isDisabled || skillView.skill.status.dbValue != 'active') {
      throw StateError('Disabled or inactive skills cannot be linked for use.');
    }
    return const MethodSkillBridge().link(
      method: method,
      skill: MethodSkill(id: skillView.skill.id, name: skillView.skill.name,
          description: skillView.skill.description),
      experiment: MethodExperiment(id: experimentId, methodId: methodId,
          skillId: skillId, objective: objective),
    );
  }
}
