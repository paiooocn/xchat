part of 'prompt_store.dart';

/// Renders template text only. Capabilities, scope, messages, memory and tool
/// definitions remain structurally separate and are resolved from live state.
class PromptBuilder {
  const PromptBuilder(this.snapshot);
  final PromptSnapshot snapshot;

  /// Execution policy, deliberately never read from template files or imports.
  static int toolLimit(String role, {int? approvedReads}) => switch (role) {
    'global' => 8,
    'plan' => 3,
    'work' => 12,
    'inventory' => 2,
    'review'
        when approvedReads != null &&
            approvedReads >= 1 &&
            approvedReads <= 6 =>
      approvedReads + 1,
    _ => throw ArgumentError.value(role, 'role'),
  };

  String role(String id) {
    final ids = switch (id) {
      'global' => ['global', 'global.boundary'],
      'plan' => ['plan', 'plan.boundary'],
      'inventory' => ['inventory', 'inventory.boundary'],
      'review' => ['review', 'review.boundary', 'review.report'],
      'work' => ['work', 'work.boundary'],
      _ => throw ArgumentError.value(id, 'role'),
    };
    return ids.map((id) => snapshot.render(id)).join();
  }

  List<MapEntry<String, String>> _workParts({
    required String goal,
    required String phase,
    required List<String> selected,
    required List<String> pendingGoals,
    required bool remote,
    required bool repairing,
    required List<String> added,
    required Iterable<String> expertise,
  }) {
    MapEntry<String, String> render(
      String id, [
      Map<String, String> values = const {},
    ]) => MapEntry(id, snapshot.render(id, values));
    return [
      MapEntry('work + work.boundary', role('work')),
      if (pendingGoals.isNotEmpty)
        render('work.pending', {'pending': jsonEncode(pendingGoals)})
      else
        render('work.final'),
      render(remote ? 'work.remote' : 'work.local'),
      render('work.tools'),
      render('work.gap'),
      if (selected.contains('edit_text_file') &&
          snapshot.modules.containsKey('work.edit'))
        render('work.edit'),
      if (repairing) render('work.recover', {'added': jsonEncode(added)}),
      render('work.state', {
        'plan': jsonEncode({
          'goal': goal,
          'phase': phase,
          'capabilities': selected,
        }),
      }),
      for (final e in expertise) MapEntry('L3 专长', e),
    ];
  }

  String work({
    required String goal,
    required String phase,
    required List<String> selected,
    required List<String> pendingGoals,
    required bool remote,
    required bool repairing,
    required List<String> added,
    required Iterable<String> expertise,
  }) => _workParts(
    goal: goal,
    phase: phase,
    selected: selected,
    pendingGoals: pendingGoals,
    remote: remote,
    repairing: repairing,
    added: added,
    expertise: expertise,
  ).map((p) => p.value).join('\n');

  /// Preserve the model-facing ordering and protocol of the shared adapter.
  /// L3/L4 are notes, L5 scopes just the latest user input, L6 definitions
  /// are typed request fields and come only from the live registry.
  static Future<llm.ChatRequest> request(
    Session session, {
    required ProviderConfig provider,
    required String systemNote,
    required Map<String, Object?>? scope,
    required Set<String> skills,
    required List<llm.ToolDefinition> tools,
    required String? taskId,
    required llm.ReasoningConfig? reasoning,
  }) async => llm.ChatRequest(
    model: session.model,
    messages: await buildChatMessages(
      session,
      provider: provider,
      systemNote: systemNote,
      agentScope: scope == null
          ? null
          : jsonEncode({
              ...scope,
              'tools': tools.map((t) => t.name).toList(),
              'skills': skills.toList(),
            }),
      activeSkills: skills,
      taskId: taskId,
    ),
    tools: tools,
    temperature: session.params.temperature,
    topP: session.params.topP,
    maxTokens: session.params.maxTokens,
    reasoning: reasoning,
  );
  static String runtimeNote(Iterable<String?> sources) =>
      sources.nonNulls.join('\n\n');
  List<MapEntry<String, String>> preview(
    String id, {
    bool pending = false,
    bool remote = false,
    bool repairing = false,
  }) {
    final result = <MapEntry<String, String>>[];
    if (id == 'work') {
      result.addAll(
        _workParts(
          goal: '核对示例文档',
          phase: '检查示例',
          selected: ['read_file'],
          pendingGoals: pending ? ['汇总证据'] : [],
          remote: remote,
          repairing: repairing,
          added: ['read_file'],
          expertise: const ['[模拟专长] 以证据区分事实与推断。'],
        ),
      );
    } else {
      final ids = switch (id) {
        'global' => ['global', 'global.boundary'],
        'plan' => ['plan', 'plan.boundary'],
        'inventory' => ['inventory', 'inventory.boundary'],
        'review' => ['review', 'review.boundary', 'review.report'],
        _ => throw ArgumentError.value(id, 'role'),
      };
      for (final k in ids) {
        result.add(
          MapEntry('${snapshot.modules[k]!.layer} $k', snapshot.render(k)),
        );
      }
    }
    result.addAll([
      const MapEntry('L4 模拟记忆（动态）', '[示例项目约定] 仅返回核对结果。'),
      const MapEntry('L5 模拟用户状态（动态）', '模拟任务；历史记录不产生授权。'),
      MapEntry('L6 模拟工具定义（结构化，不是系统指令）', switch (id) {
        'global' => 'list_projects / list_tasks',
        'inventory' => 'inventory_root',
        'plan' => 'plan_work',
        'review' => 'read_file',
        _ => 'read_file',
      }),
    ]);
    return result;
  }
}
