import '../prompts/prompt_store.dart';
import 'qianwen_decision.dart';
import 'planning.dart';
import '../../data/agent_store.dart';
import '../../models/agent_workspace.dart';
import '../../state/app_state.dart';
import 'decision_provider.dart';

class AgentRouter {
  AgentRouter(this.app, this.store, this.provider, {required this.allowRemote});
  final AppState app;
  final AgentStore store;
  final DecisionProvider provider;
  final bool allowRemote;

  Future<AgentJson> route(AgentJson entry) async {
    final explicit = entry['projectId'] as String?;
    final goal = entry['text'] as String;
    final projects = store.projects
        .where((p) => p.linked && (explicit == null || p.id == explicit))
        .toList();
    final clarify = {...entry, 'clarify': true};
    if (projects.isEmpty) return explicit == null ? entry : clarify;
    final matches = projects.where((p) => goal.contains(p.name)).toList();
    // Only split unambiguous, independent, explicitly named read-only scopes.
    if (explicit == null && matches.length > 1) {
      final clauses = goal
          .split(RegExp(r'[;；\n]'))
          .map((s) => s.trim())
          .toList();
      if (clauses.length != matches.length ||
          clauses.length > 6 ||
          entry['projectVersions'] == null ||
          RegExp(
            '不要|禁止|取消|暂停|无需|不用|别|不必|修改|删除|写入|保存|导出|新建|创建|依赖|根据上|是否|能否|[?？]',
          ).hasMatch(goal)) {
        return clarify;
      }
      final seen = <String>{};
      final parts = <AgentJson>[];
      for (final text in clauses) {
        final p = matches.where((p) => text.contains(p.name)).singleOrNull;
        if (p == null || !seen.add(p.id)) return clarify;
        // An explicit sequence is only a scheduling edge: never share material
        // or grant access between projects. Ambiguous dependencies need input.
        final ordered = RegExp(
          r'^(?:然后|随后|(?:上一步|前一项|前项)完成后)[，,：:\s]*',
        ).firstMatch(text);
        final rest = ordered == null ? text : text.substring(ordered.end);
        if (RegExp(r'然后|随后|完成后|其结果|该结果|上(?:一|述)项目').hasMatch(rest) ||
            (ordered != null && parts.isEmpty)) {
          return clarify;
        }
        parts.add({
          'projectId': p.id,
          'text': text,
          if (ordered != null) 'afterPrevious': true,
          'kind': 'work',
          'goal': Planning.label(text),
          'capabilities': <String>[],
        });
      }
      return {...entry, 'parts': parts};
    }

    final cfg = app.config.decision;
    final service = cfg.resolve(app.config.providers);
    final fixed = explicit ?? matches.singleOrNull?.id;
    final tasks = store.tasks
        .toList()
        .reversed
        .where(
          (t) =>
              Planning.eligible(t) &&
              (entry['workTaskId'] == null || entry['workTaskId'] == t.id) &&
              projects.any(
                (p) =>
                    p.id == t.projectId &&
                    p.version == t.fields['version'] &&
                    (fixed == null || fixed == p.id),
              ),
        )
        .take(20)
        .toList();
    final input = (
      goal: goal,
      projects: {
        for (final p
            in projects
                .where((p) => fixed == null || p.id == fixed)
                .take(cfg.maxProjects))
          p.id: p.name,
      },
      tasks: {
        for (final t in tasks)
          t.id: '${t.goal} · ${t.fields["phase"] ?? ""} · ${t.status.name}',
      },
      capabilities: const <String, String>{},
    );
    final owners = {for (final t in tasks) t.id: t.projectId};
    final summaries = [goal, ...input.projects.values, ...input.tasks.values];
    final taskIds = owners.keys.toSet();
    final privateMaterial = store.timeline.any(
      (e) =>
          taskIds.contains(e['workTaskId']) &&
          (e['attachments'] as List? ?? const []).isNotEmpty,
    );
    final useCloud =
        !privateMaterial &&
        Planning.allowsNetwork(goal) &&
        provider is LocalDecision &&
        allowRemote &&
        cfg.enabled &&
        service != null &&
        service.apiKey.trim().isNotEmpty &&
        (fixed == null ||
            explicit != null && cfg.focused && tasks.isNotEmpty) &&
        projects.length <= cfg.maxProjects &&
        goal.length <= 2000 &&
        !Planning.sensitive(app, summaries) &&
        identical(cfg, app.config.decision) &&
        identical(service, cfg.resolve(app.config.providers));
    Decision? result;
    if (useCloud) {
      final remote = QianwenDecision(
        service,
        prompts: await PromptStore(app.paths.root).current(),
        owners: owners,
        threshold: cfg.threshold,
        timeout: Duration(seconds: cfg.seconds),
        selectTools: false,
        fixedProject: explicit,
      );
      final watch = Stopwatch()..start();
      result = await decide(
        remote,
        input,
        allowRemote: true,
        taskProjects: owners,
        timeout: Duration(seconds: cfg.seconds + 1),
      );
      if (!identical(cfg, app.config.decision) ||
          !identical(service, cfg.resolve(app.config.providers))) {
        result = null;
      }
      await app.decisionUsage.record(
        success: result != null,
        ms: watch.elapsedMilliseconds,
        tokens: remote.tokens,
      );
    }
    if (result == null && (fixed != null || provider is! LocalDecision)) {
      result = await decide(
        provider,
        input,
        allowRemote: allowRemote && !privateMaterial && Planning.allowsNetwork(goal),
        taskProjects: owners,
      );
    }
    final pid = fixed ?? result?.project;
    if (pid == null) {
      if (useCloud) return clarify;
      return {
        ...entry,

        'taskChoices': <String, String>{
          for (final t in tasks.where((t) => AgentStore.scheduled(t.fields)))
            t.id: '${input.projects[t.projectId]} · ${input.tasks[t.id]}',
        },
      };
    }
    final project = projects.singleWhere((p) => p.id == pid);
    if (explicit == null &&
        projects.where((p) => p.name == project.name).length != 1) {
      return clarify;
    }
    final bound = await store.bindDecision(
      entry['id'] as String,
      project,
      result?.task,
      const <String>{},
      result?.inputTokens,
    );
    return {
      ...bound,

      'taskChoices': <String, String>{
        for (final t in tasks.where(
          (t) => t.projectId == pid && AgentStore.scheduled(t.fields),
        ))
          t.id: '${input.tasks[t.id]}',
      },
    };
  }
}
