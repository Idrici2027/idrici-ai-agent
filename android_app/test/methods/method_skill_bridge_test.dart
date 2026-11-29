import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/methods/method_entry.dart';
import 'package:idrici_ai/methods/method_skill_bridge.dart';
import 'package:idrici_ai/methods/method_evaluator.dart';
import 'package:idrici_ai/nasiyah/nasiyah_method_suggester.dart';

void main() {
  const bridge = MethodSkillBridge();
  final method = MethodEntry.fromRegistered(const RegisteredMethod(name: 'SHA-256', where: 'test fixture'));
  const skill = MethodSkill(id: 'skill:integrity', name: 'Integrity');
  test('links a method, skill and matching experiment', () {
    final experiment = MethodExperiment(id: 'exp:1', methodId: method.id, skillId: skill.id, objective: 'Check known vector');
    final link = bridge.link(method: method, skill: skill, experiment: experiment);
    expect(bridge.toJson(link)['experiment_id'], 'exp:1');
  });
  test('rejects mismatched references', () {
    const experiment = MethodExperiment(id: 'exp:2', methodId: 'wrong', skillId: 'skill:integrity', objective: 'x');
    expect(() => bridge.link(method: method, skill: skill, experiment: experiment), throwsArgumentError);
  });
  test('evaluation result remains attached to experiment', () {
    final result = MethodEvaluationResult(methodId: method.id, testId: 't1', passed: true, elapsedMicros: 3, resourceNote: 'n/a', accuracy: 1, constraints: const []);
    final experiment = MethodExperiment(id: 'exp:3', methodId: method.id, skillId: skill.id, objective: 'x', result: result);
    expect(bridge.toJson(bridge.link(method: method, skill: skill, experiment: experiment))['evaluation'], isNotNull);
  });
}
