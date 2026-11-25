import 'method_entry.dart';
import 'method_evaluator.dart';

/// C26: ربط سجل الأساليب بمهارات قابلة للتتبع وتجارب موثقة.
/// لا ينفذ الأسلوب ولا يغير سجل MethodDirectory.
class MethodSkill {
  const MethodSkill({required this.id, required this.name, this.description = ''});
  final String id;
  final String name;
  final String description;
}

class MethodExperiment {
  const MethodExperiment({
    required this.id,
    required this.methodId,
    required this.skillId,
    required this.objective,
    this.result,
  });
  final String id;
  final String methodId;
  final String skillId;
  final String objective;
  final MethodEvaluationResult? result;
}

class MethodSkillLink {
  const MethodSkillLink({required this.method, required this.skill, required this.experiment});
  final MethodEntry method;
  final MethodSkill skill;
  final MethodExperiment experiment;
}

class MethodSkillBridge {
  const MethodSkillBridge();

  MethodSkillLink link({
    required MethodEntry method,
    required MethodSkill skill,
    required MethodExperiment experiment,
  }) {
    if (method.id.trim().isEmpty || skill.id.trim().isEmpty || experiment.id.trim().isEmpty) {
      throw ArgumentError('معرّفات الأسلوب والمهارة والتجربة مطلوبة.');
    }
    if (experiment.methodId != method.id || experiment.skillId != skill.id) {
      throw ArgumentError('التجربة لا تشير إلى الأسلوب والمهارة المحددين.');
    }
    if (method.kind.name == 'suggested' && experiment.result != null) {
      throw ArgumentError('لا يجوز إسناد نتيجة تنفيذ إلى اقتراح غير منفّذ.');
    }
    return MethodSkillLink(method: method, skill: skill, experiment: experiment);
  }

  Map<String, Object?> toJson(MethodSkillLink link) => {
    'method_id': link.method.id, 'method_name': link.method.name,
    'method_kind': link.method.kind.name, 'method_origin': link.method.origin,
    'skill_id': link.skill.id, 'skill_name': link.skill.name,
    'experiment_id': link.experiment.id, 'objective': link.experiment.objective,
    'evaluation': link.experiment.result?.toJson(),
  };
}
