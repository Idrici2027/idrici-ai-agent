/// C44: bounded planning envelope. Decomposition is supplied by a trusted
/// planner callback or by the user; this class does not invent tool actions.
class PlannedStep {
  const PlannedStep({required this.id, required this.description, this.toolId});
  final String id;
  final String description;
  final String? toolId;
}

class ReasoningPlan {
  const ReasoningPlan({required this.goal, required this.steps, this.notes = const []});
  final String goal;
  final List<PlannedStep> steps;
  final List<String> notes;
}

typedef PlanDecomposer = List<PlannedStep> Function(String goal);
typedef ApprovedTool = Future<Object?> Function(String input);

class ReasoningPlanner {
  const ReasoningPlanner({this.decomposer});
  final PlanDecomposer? decomposer;

  ReasoningPlan plan(String goal, {List<PlannedStep>? userSteps}) {
    final clean = goal.trim();
    if (clean.isEmpty || clean.length > 1000) throw ArgumentError('Goal must contain 1..1000 characters.');
    final proposed = userSteps ?? decomposer?.call(clean) ?? const <PlannedStep>[];
    if (proposed.length > 12) throw ArgumentError('A plan may contain at most 12 steps.');
    final seen = <String>{};
    for (final step in proposed) {
      if (step.id.trim().isEmpty || step.description.trim().isEmpty || !seen.add(step.id)) {
        throw ArgumentError('Plan steps need unique IDs and non-empty descriptions.');
      }
    }
    return ReasoningPlan(goal: clean, steps: List.unmodifiable(proposed),
      notes: proposed.isEmpty ? const ['No trusted decomposition supplied; no steps invented.'] : const []);
  }

  /// Tools are invoked only when the caller explicitly approves execution.
  Future<List<Object?>> execute(ReasoningPlan plan, Map<String, ApprovedTool> tools,
      {required bool userApproved, Map<String, String> inputs = const {}}) async {
    if (!userApproved) throw StateError('Execution requires explicit user approval.');
    final results = <Object?>[];
    for (final step in plan.steps) {
      final toolId = step.toolId;
      if (toolId == null) { results.add(null); continue; }
      final tool = tools[toolId];
      if (tool == null) throw StateError('Tool is not registered: $toolId');
      results.add(await tool(inputs[step.id] ?? step.description));
    }
    return List.unmodifiable(results);
  }
}
