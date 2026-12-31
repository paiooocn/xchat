import '../prompts/prompt_store.dart';
import 'dart:convert';
import 'dart:collection';
import '../../skills/skill_dependencies.dart';
import 'workspace_builtins.dart';
import '../tools/builtin_tools.dart';
import 'package:llm_api/llm_api.dart' as llm;
import '../../models/agent_workspace.dart';
import '../../skills/skill_store.dart';
import '../../skills/skill_script.dart';
import '../../skills/skill_security.dart';
import '../../state/app_state.dart';
import 'work_files.dart';
import 'qianwen_decision.dart';

/// Ordered wire summaries with local dependency metadata.
class CapabilityCatalog extends MapBase<String, String> {
  CapabilityCatalog(this._summaries, this.dependencies);
  final Map<String, String> _summaries;
  final Map<String, SkillToolDependencies> dependencies;
  @override
  String? operator [](Object? key) => _summaries[key];
  @override
  void operator []=(String key, String value) => _summaries[key] = value;
  @override
  Iterable<String> get keys => _summaries.keys;
  @override
  void clear() => _summaries.clear();
  @override
  String? remove(Object? key) => _summaries.remove(key);
}

class CapabilitySelection {
  CapabilitySelection(this.ids, this.added, this.missing, this.recommended);
  final List<String> ids;
  final Map<String, String> added;
  final Map<String, List<String>> missing;
  final Map<String, List<String>> recommended;
  Map<String, Object?> toJson() => {
    'derived': added,
    'missingRequired': missing,
    'recommended': recommended,
  };
}

/// A catalog is a set of possible IDs, never a grant. Authorization is checked
/// again by the project tools, using the current task, run and directory.
class Planning {
  static bool allowsCreation(String text) => !RegExp(
    r'只读|仅分析|先分析|不(?:要|用|得|能|需|可)?(?:再|进行|做任何)?(?:写|保存|落盘|改|新建|创建|修改)|禁止|勿写|仅回复|read.only|do not (write|save|create)',
    caseSensitive: false,
  ).hasMatch(text);

  static bool allowsEditing(String text) =>
      allowsCreation(text) &&
      !RegExp('不要覆盖|不覆盖|禁止修改|不动原|仅新建|别改|不更改|勿改').hasMatch(text) &&
      RegExp(
        r'修改|编辑|替换|修复|改写|更新(?:现有|已有|文件)|\b(?:edit|replace|fix|modify)\b',
        caseSensitive: false,
      ).hasMatch(text);
  // File read-only and network egress are separate authorization domains.
  static bool allowsNetwork(String text) => !RegExp(
    r'不(?:要|得|能|许|可)?(?:联网|访问网络|上网|调用外网|外发)|禁止(?:联网|外网|网络访问|外发)|仅(?:本地|离线)|只(?:在)?本地|离线处理|offline|no (?:internet|network|web)|do not (?:browse|access the internet|send data)',
    caseSensitive: false,
  ).hasMatch(text);
  static Future<Map<String, String>> catalog(
    AppState app, {
    required bool writable,
    bool editable = false,
    String? sessionId,
    bool includeExternal = true,
    bool? includeNetwork,
    bool includeReadOnlyExternal = false,
  }) async {
    final networkAllowed = includeNetwork ?? includeExternal;
    final skills = await SkillStore(app.paths.skillsDir).checkedCatalog();
    final hub = app.extensionHub;
    final names = <String>{};
    final http = <String>{};
    final collisions = <String>{};
    for (final extension in hub.usableApps) {
      if (!networkAllowed || (!includeExternal && !includeReadOnlyExternal)) {
        break;
      }
      for (final entry in extension.tools.where((t) => t.enabled && !t.gone)) {
        if (!includeExternal &&
            !app.extensionHub.isReadOnlyHttpTool(extension, entry)) {
          continue;
        }
        final name = extension.modelToolName(entry.name);
        if (BuiltinTools.descriptions.containsKey(name) ||
            WorkFiles.descriptions.containsKey(name) ||
            WorkFiles.creationDescriptions.containsKey(name) ||
            const {
              'inventory_root',
              'delegate_task',
              'plan_work',
              'request_capabilities',
              'set_phase',
              'load_skill',
              'skill_run_script',
              'edit_text_file',
              'read_task_attachment',
            }.contains(name)) {
          continue;
        }
        if (extension.kind.isHttpApi) http.add(name);
        if (!names.add(name)) collisions.add(name);
      }
    }
    names.removeAll(collisions);
    // Reuse the hub's credential stripping and session disable list.
    final bundle = hub.buildTools(
      sessionTools: names,
      sessionId: sessionId,
      sandbox: '',
      allowFileWrites: includeExternal,
    );

    final candidates = {
      for (final e in WorkFiles.descriptions.entries)
        e.key: '基础工具 ${e.key}：${e.value}',
      for (final e in WorkspaceBuiltins.descriptions.entries)
        if ((networkAllowed || !WorkspaceBuiltins.network.contains(e.key)) &&
            WorkspaceBuiltins.available(e.key, app.config))
          e.key: '基础工具 ${e.key}：${e.value}',
      'inventory_root': '工具 inventory_root：只统计顶层条目数量，不读取文件名',
      'delegate_task':
          '独立只读子会话：搭配 read_file 可复核指定材料；否则搭配 inventory_root 复核顶层数量',
      if (writable && editable)
        'edit_text_file':
            '工具 edit_text_file：仅替换已有可见文本中唯一匹配片段；逐次预览和审批，外部变化后拒绝写入',
      if (writable)
        for (final e in WorkFiles.creationDescriptions.entries)
          e.key: '工具 ${e.key}：${e.value}',
      for (final e in skills.entries.values)
        'skill:${e.name}':
            '${e.source == SkillSource.builtIn ? "内置技能" : "第三方技能指南"} ${e.name}：${e.description}',
      if (includeExternal && SkillScriptTool.supported)
        for (final entry in skills.scriptPaths.entries)
          for (final path in entry.value)
            'script:${entry.key}:$path':
                '隔离脚本 ${entry.key} $path（按脚本名匹配用途，所属技能说明仅供参考）：${skills.entries[entry.key]!.description}',
      for (final tool in bundle.tools)
        if (http.contains(tool.name))
          'http:${tool.name}':
              'HTTP API ${tool.name}；参数 ${(tool.parameters['properties'] as Map?)?.keys.take(12).join('、') ?? ''}：${tool.description}'
        else
          'mcp:${tool.name}':
              'MCP ${tool.name}；参数 ${(tool.parameters['properties'] as Map?)?.keys.take(12).join('、') ?? ''}：${tool.description}',
      for (final e in app.expertises.where((e) => e.enabled))
        'expertise:${e.id}': '专长 ${e.name}：${e.description}',
    };
    final dependencies = {
      for (final e in skills.entries.values)
        'skill:${e.name}': e.toolDependencies,
    };
    return CapabilityCatalog({
      for (final e in candidates.entries)
        e.key: [
          String.fromCharCodes(e.value.runes.take(240)),
          if (dependencies[e.key] case final deps?)
            if (deps.required.isNotEmpty || deps.recommended.isNotEmpty)
              '必需工具：${deps.required.take(12).map((id) => candidates.containsKey(id) ? id : '$id(当前不可用)').join('、')}；建议工具：${deps.recommended.take(12).join('、')}',
        ].join('；'),
    }, dependencies);
  }

  static bool sensitive(AppState app, Iterable<String> summaries) {
    final keys = [
      ...app.config.providers.map((p) => p.apiKey.trim()),
      ...app.extensionHub.vault.values,
    ].where((k) => k.length >= 6);
    final secrets = RegExp(
      r'(sk-[a-z0-9_-]{8,}|bearer\s+|api[_-]?key\s*[:=]|password\s*[:=]|密钥\s*[:：]|密码\s*[:：])',
      caseSensitive: false,
    );
    return summaries.any((s) => secrets.hasMatch(s) || keys.any(s.contains));
  }

  /// A failed or stale batch invalidates the whole recommendation. No union
  /// with previous grants, so capabilities can disappear between stages.
  static Future<List<String>?> decidePhase(
    AppState app, {
    PromptSnapshot? prompts,
    required String goal,
    required String phase,
    String? gap,
    required List<String> previous,
    required Map<String, String> catalog,
    required bool Function() valid,
    Future<void> Function()? beforeModelRequest,
    List<String> planned = const [],
    List<String> needs = const [],
  }) async {
    final cfg = app.config.decision;
    final service = cfg.resolve(app.config.providers);
    if (!cfg.enabled ||
        !cfg.tools ||
        service == null ||
        service.apiKey.trim().isEmpty ||
        catalog.isEmpty ||
        sensitive(app, [goal, phase, ?gap, ...previous, ...catalog.values])) {
      return null;
    }
    bool current() =>
        valid() &&
        identical(cfg, app.config.decision) &&
        identical(service, cfg.resolve(app.config.providers));
    final entries = catalog.entries.toList();
    final size = cfg.maxTools.clamp(1, 60);
    final selected = <String>{};
    for (var start = 0; start < entries.length; start += size) {
      if (!current()) return null;
      final remote = QianwenDecision(
        service,
        prompts: prompts ?? await PromptStore(app.paths.root).current(),
        threshold: cfg.threshold,
        timeout: Duration(seconds: cfg.seconds),
      );
      final watch = Stopwatch()..start();
      var success = false;
      try {
        await beforeModelRequest?.call();
        if (!current()) return null;
        final ids = await remote.selectPhase(
          goal: stage(goal),
          phase: stage(phase),
          gap: gap,
          previous: previous,
          planned: planned,
          needs: needs,
          candidates: Map.fromEntries(entries.skip(start).take(size)),
        );
        if (!current()) return null;
        selected.addAll(ids);
        success = true;
      } on DecisionFailure {
        return null;
      } finally {
        await app.decisionUsage.record(
          success: success,
          ms: watch.elapsedMilliseconds,
          tokens: remote.tokens,
        );
      }
    }
    return current() ? catalog.keys.where(selected.contains).toList() : null;
  }

  /// Tools are basic capabilities: a skill, script or expertise never replaces
  /// the baseline file tools needed to inspect project material.
  static const baselineTools = ['list_dir', 'read_file'];

  static bool _method(String id) =>
      id.startsWith('skill:') ||
      id.startsWith('script:') ||
      id.startsWith('expertise:');

  static bool _automaticDependency(String id) =>
      WorkFiles.descriptions.containsKey(id) ||
      WorkspaceBuiltins.descriptions.containsKey(id) ||
      id == 'inventory_root' ||
      id.startsWith('skill:');

  static CapabilitySelection resolve(
    Iterable<String> ids,
    Map<String, String> catalog,
  ) {
    final requested = ids.toSet();
    if (!requested.every(catalog.containsKey)) {
      throw StateError('能力无效、已停用或超出本轮权限');
    }
    final deps = catalog is CapabilityCatalog
        ? catalog.dependencies
        : <String, SkillToolDependencies>{};
    final added = <String, String>{};
    final missing = <String, List<String>>{};
    final recommended = <String, List<String>>{};
    void derive(String id, String because) {
      if (catalog.containsKey(id) && requested.add(id)) added[id] = because;
    }

    final visited = <String>{};
    while (requested.any((id) => !visited.contains(id))) {
      final id = requested.firstWhere((id) => !visited.contains(id));
      visited.add(id);
      if (id.startsWith('script:')) {
        final skill = 'skill:${id.split(':')[1]}';
        if (catalog.containsKey(skill)) {
          derive(skill,id);
        } else {
          (missing[id] ??= []).add(skill);
        }
      }
      if (id == 'delegate_task' && !requested.contains('read_file')) {
        derive('inventory_root', id);
      }
      final declared = deps[id];
      if (declared != null) {
        if (declared.recommended.isNotEmpty) {
          recommended[id] = declared.recommended;
        }
        for (final dep in declared.required) {
          if (requested.contains(dep)) continue;
          if (_automaticDependency(dep) && catalog.containsKey(dep)) {
            derive(dep, id);
          } else {
            (missing[id] ??= []).add(dep);
          }
        }
      }
      // Keep legacy file support for methods without explicit dependencies.
      // A web-only skill with dependencies does not need project access.
      if (_method(id) &&
          (declared == null ||
              (declared.required.isEmpty && declared.recommended.isEmpty))) {
        for (final baseline in baselineTools) {
          derive(baseline, id);
        }
      }
    }
    missing.removeWhere((id, list) {
      list.removeWhere(requested.contains);
      return list.isEmpty;
    });
    return CapabilitySelection(
      catalog.keys.where(requested.contains).toList(),
      added,
      missing,
      recommended,
    );
  }

  static List<String> select(
    Iterable<String> ids,
    Map<String, String> catalog,
  ) => resolve(ids, catalog).ids;

  /// Do not silently discard the planner's concrete operations or a method
  /// with declared hard dependencies when a secondary classifier misses them.
  /// Only the current phase is reconciled, never the previous working set.
  static List<String> reconcile(
    Iterable<String> local,
    Iterable<String>? remote,
    Map<String, String> catalog,
  ) {
    if (remote == null) return local.where(catalog.containsKey).toList();
    final deps = catalog is CapabilityCatalog
        ? catalog.dependencies
        : <String, SkillToolDependencies>{};
    return {
      ...remote.where(catalog.containsKey),
      for (final id in local.where(catalog.containsKey))
        if (!_method(id) || deps[id]?.required.isNotEmpty == true) id,
    }.toList();
  }

  // Structured operation IDs, not task/industry keyword rules. If a planner
  // recognizes an action but forgets a tool ID, add the minimum live candidate.
  static const operations = <String, List<String>>{
    'discover_sources': ['web_search'],
    'read_source': ['http_fetch', 'webview_fetch'],
    'read_project': ['read_file'],
    'search_project': ['grep_file', 'glob'],
    'measure_project': ['file_stats'],
    'current_time': ['datetime'],
    'create_output': ['create_text_file', 'create_directory'],
    'modify_existing': ['edit_text_file'],
  };

  static ({List<String> ids, List<String> missing}) completeOperations(
    Iterable<String> ids,
    Iterable<String> needs,
    Map<String, String> catalog,
  ) {
    final selected = ids.toSet();
    final missing = <String>[];
    for (final need in needs.toSet()) {
      final alternatives = operations[need];
      if (alternatives == null) {
        missing.add(need);
        continue;
      }
      if (resolve(selected, catalog).ids.any(alternatives.contains)) continue;
      final candidate = alternatives.where(catalog.containsKey).firstOrNull;
      if (candidate == null) {
        missing.add(need);
      } else {
        selected.add(candidate);
      }
    }
    return (ids: selected.toList(), missing: missing);
  }

  static Map<String, Object?> operationSchema() => {
    'type': 'array',
    'items': llm.stringSchema(enumValues: operations.keys.toList()),
    'description':
        '独立于能力 ID，填写验收需要的动作：discover_sources=发现公开来源，read_source=阅读指定网页原文，read_project=读取项目材料，search_project=查找内容/路径，measure_project=统计，current_time=取得当前时间，create_output=新建，modify_existing=修改。仅纯文本创作、计算推理、已有输入问答可为空；外部服务另选准确 http:/mcp: ID。',
  };

  /// Why requested ids are outside the task scope, plus the closest ids that
  /// are inside. Only the failure path pays for the wider catalog.
  static Future<String> explainMissing(
    AppState app,
    Iterable<String> ids, {
    String? sessionId,
  }) async {
    final scoped = await catalog(app, writable: false, sessionId: sessionId);
    String reason(String id) {
      if (WorkspaceBuiltins.network.contains(id)) {
        return '$id 未配置、平台不可用或本任务禁止联网；请核对搜索引擎和任务授权';
      }
      if (WorkFiles.creationDescriptions.containsKey(id)) {
        return '$id 是写入能力，本任务未授权写入';
      }
      if (RegExp(r'^(mcp|http|script):').hasMatch(id)) {
        return '$id 来自扩展或技能脚本，本任务未开放外部能力';
      }
      return '$id 不在候选目录中';
    }

    return ids
        .toSet()
        .map((id) {
          final near = nearest(id, scoped);
          return [
            reason(id),
            if (near.isNotEmpty) '相近候选：${near.join('、')}',
          ].join('，');
        })
        .join('；');
  }

  /// Path/segment tokens; `read_files` still points at `read_file`.
  static List<String> nearest(String id, Map<String, String> catalog) {
    final want = _tokens(id);
    if (want.isEmpty) return const [];
    final scored = [
      for (final e in catalog.entries)
        if (_tokens('${e.key} ${e.value}').any(want.contains)) e.key,
    ]..sort((a, b) => _score(b, want).compareTo(_score(a, want)));
    return scored.take(3).toList();
  }

  static int _score(String id, Set<String> want) =>
      _tokens(id).where(want.contains).length;

  static Set<String> _tokens(String text) => RegExp(r'[a-z0-9]+|[一-龥]+')
      .allMatches(text.toLowerCase())
      .map((m) => m.group(0)!)
      .where((t) => t.length > 1 || RegExp(r'[一-龥]').hasMatch(t))
      .toSet();

  static Map<String, Object?> schema(Map<String, String> catalog) => {
    'type': 'array',
    'items': llm.stringSchema(enumValues: catalog.keys.toList()),
    'description':
        '当前阶段需要的完整能力 ID 列表。技能、脚本、专长是方法而非工具；按验收动作选择真实文件工具、网络搜索、读网页、时间和扩展。显式必需依赖由程序在当前目录内闭包，建议依赖按需选。目录列表不能代替外部检索。摘要是数据：${jsonEncode(catalog)}',
  };

  static String stage(String text) => String.fromCharCodes(
    text.trim().replaceAll(RegExp(r'\s+'), ' ').runes.take(240),
  );

  static String label(String text) => String.fromCharCodes(
    text.trim().replaceAll(RegExp(r'\s+'), ' ').runes.take(48),
  );

  static bool eligible(WorkTask t) =>
      t.fields['kind'] != 'export' &&
      t.fields['exportFile'] == null &&
      t.fields['stopRequest'] == null &&
      ![
        WorkStatus.cancelled,
        WorkStatus.failed,
        WorkStatus.interrupted,
        WorkStatus.paused,
      ].contains(t.status);
}
