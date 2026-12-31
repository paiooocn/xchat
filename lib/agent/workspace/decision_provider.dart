/// Candidate IDs and short summaries only. Never pass Session or credentials.
typedef DecisionInput = ({
  String goal,
  Map<String, String> projects,
  Map<String, String> tasks,
  Map<String, String> capabilities,
});
typedef Decision = ({
  String? project,
  String? task,
  Set<String> capabilities,
  double confidence,
  int? inputTokens,
});

abstract interface class DecisionProvider {
  bool get remote;
  Future<Decision> choose(DecisionInput input);
}

/// A decision is advisory. The caller supplies already authorized candidates.
Future<Decision?> decide(
  DecisionProvider provider,
  DecisionInput input, {
  required bool allowRemote,
  required Map<String, String> taskProjects,
  Duration timeout = const Duration(seconds: 5),
}) async {
  if (provider.remote && !allowRemote) return null;
  final candidates = (
    goal: input.goal,
    projects: Map<String, String>.unmodifiable(input.projects),
    tasks: Map<String, String>.unmodifiable(input.tasks),
    capabilities: Map<String, String>.unmodifiable(input.capabilities),
  );
  try {
    final result = await provider.choose(candidates).timeout(timeout);
    if (!result.confidence.isFinite ||
        result.confidence < 0.8 ||
        result.confidence > 1) {
      return null;
    }
    if (result.project == null ||
        !candidates.projects.containsKey(result.project)) {
      return null;
    }
    if (result.task != null &&
        (!candidates.tasks.containsKey(result.task) ||
            taskProjects[result.task] != result.project)) {
      return null;
    }
    if (!result.capabilities.every(candidates.capabilities.containsKey)) {
      return null;
    }
    return (
      project: result.project,
      task: result.task,
      capabilities: Set<String>.unmodifiable(
        candidates.capabilities.keys.where(result.capabilities.contains),
      ),
      confidence: result.confidence,
      inputTokens: result.inputTokens,
    );
  } catch (_) {
    return null;
  }
}

/// Offline fallback deliberately understands only explicit names and IDs.
class LocalDecision implements DecisionProvider {
  const LocalDecision();
  @override
  bool get remote => false;
  @override
  Future<Decision> choose(DecisionInput input) async {
    final matches = input.projects.entries
        .where((p) => input.goal.contains(p.value))
        .toList();
    final selected = matches.length == 1
        ? matches.single.key
        : input.projects.length == 1
        ? input.projects.keys.single
        : null;
    final tasks = input.tasks.keys.where(input.goal.contains).toList();
    return (
      project: selected,
      task: tasks.length == 1 ? tasks.single : null,
      capabilities: {
        for (final e in input.capabilities.entries)
          if (e.key.startsWith('expertise:') &&
              input.goal.contains(
                e.value.split('：').first.replaceFirst('专长 ', ''),
              ))
            e.key,
        for (final id in input.capabilities.keys)
          if (id.startsWith('skill:') &&
              input.goal.contains('\$${id.substring(6)}'))
            id,
      },
      confidence: selected == null ? 0.0 : 1.0,
      inputTokens: null,
    );
  }
}
