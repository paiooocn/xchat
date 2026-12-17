import '../core/json_utils.dart';
import '../core/python_runtime.dart';
import 'proxy_config.dart';
import 'provider_config.dart';
import 'search_engine_config.dart';
import 'session_message.dart';
import 'session_params.dart';
import 'shell_policy.dart';
import 'shell_exec.dart';

/// Preset desktop window sizes (`宽x高`), applied on the next launch.
const kWindowSizes = <String>['1280x720', '1280x850', '1440x960'];

/// Default window size (matches the native runner default).
const kDefaultWindowSize = '1280x720';

/// Default character budget for one note when building an AI prompt.
const int kDefaultNotesContextCharLimit = 12000;

/// 笔记自动保存的静默秒数：停止输入这么久后落盘（设置页可改）。
const int kDefaultNoteAutoSaveSeconds = 10;

/// 自动保存间隔的上下限（秒），防止填 0 / 负数 / 天文数字。
const int kMinNoteAutoSaveSeconds = 1;
const int kMaxNoteAutoSaveSeconds = 3600;

/// `shell` 未登记命令的基础审批等级：默认 2，可设为 3。
const int kShellBaseLevelDefault = 2;
const int kShellBaseLevelMin = 2;
const int kShellBaseLevelMax = 3;

/// 可在「工具管理」里选择的 shell 基础等级（升序）。
const List<int> kShellBaseLevels = <int>[kShellBaseLevelMin, kShellBaseLevelMax];

/// 把任意等级夹到 shell 基础等级的合法范围 `[2, 3]`。
int clampShellBaseLevel(int level) {
  if (level < kShellBaseLevelMin) return kShellBaseLevelMin;
  if (level > kShellBaseLevelMax) return kShellBaseLevelMax;
  return level;
}

/// Parses a `宽x高` window-size string; returns `null` when malformed.
({int width, int height})? parseWindowSize(String value) {
  final parts = value.split('x');
  if (parts.length != 2) return null;
  final width = int.tryParse(parts[0]);
  final height = int.tryParse(parts[1]);
  if (width == null || height == null || width <= 0 || height <= 0) return null;
  return (width: width, height: height);
}

/// Default auto-continue message sent when a session hits its tool budget.
///
/// 占位符只有 `{n}`（累计工具次数）；`{limit}` 仍会被替换，但默认文案不用它。
const kDefaultContinuePrompt =
    '本轮对话已累计调用工具 {n} 次，若任务已完成请直接输出最终答复，不要再调用工具；'
    '若任务仍需继续，请发起对话继续调用工具。';

/// 侧栏「最近会话」下拉菜单显示的会话数（默认 5，设置页可改；0 = 不显示）。
const int kDefaultRecentSessionCount = 5;
const int kMinRecentSessionCount = 0;
const int kMaxRecentSessionCount = 50;

/// 首页用 AI专长开启的会话默认搭配的工具（设置页「首页专长会话工具」可改）。
///
/// 与 [AppConfig.defaultTools]（新建会话向导用的默认工具集，默认为空）分开：
/// 首页的「发送即建会话」走专长提示词，没有逐项勾工具的机会，需要一份
/// 开箱即用的工具搭配。
const List<String> kDefaultExpertiseTools = <String>[
  'read_file',
  'write_file',
  'edit_file',
  'glob',
  'mv_file',
  'grep_file',
  'http_fetch',
  'datetime',
  'attach_image',
  'web_search',
];

/// What happens when a session hits its tool-call budget.
enum ContinueMode {
  /// Ask the model to decide (append a user-side message).
  model,

  /// Ask the user via a dialog.
  ask,

  /// Stop immediately.
  stop;

  static ContinueMode parse(String? value) => switch (value) {
        'ask' => ContinueMode.ask,
        'stop' => ContinueMode.stop,
        _ => ContinueMode.model,
      };

  String get wire => name;
}

/// Global application configuration (`Documents/XChat/config.json`).
/// Default per-image transfer cap: 5 MB. Images ride along base64-inline in
/// the request body (~33% larger), so this is a transport guard, not a
/// token budget — the token cost is whatever the provider reports in `usage`.
const kDefaultMaxAttachmentBytes = 5 * 1024 * 1024;

/// Sanity ceiling for the setting (64 MB), so a typo cannot disable the guard
/// in a way that silently produces unsendable requests.
const kMaxAttachmentBytesCap = 64 * 1024 * 1024;

/// Default per-file cap for **non-image** attachments: 25 MB.
///
/// These never ride base64-inline in the request: readable text is inlined (and
/// truncated by the text budget), everything else is copied into the session
/// sandbox and merely *referenced* by path for the tools to read. So this is a
/// disk/patience guard, not a transport one — hence a much higher ceiling than
/// the image cap.
const kDefaultMaxFileAttachmentBytes = 25 * 1024 * 1024;

/// Sanity ceiling for the non-image cap (512 MB).
const kMaxFileAttachmentBytesCap = 512 * 1024 * 1024;

class AppConfig {
  AppConfig({
    this.currentProviderId = '',
    this.currentModel = '',
    List<ProviderConfig>? providers,
    SessionParams? defaultParams,
    this.editorCommand = '',
    this.themeMode = 'system',
    this.windowSize = kDefaultWindowSize,
    this.continueMode = ContinueMode.model,
    this.defaultToolCallsLimit = 20,
    this.recentSessionCount = kDefaultRecentSessionCount,
    List<String>? defaultTools,
    List<String>? expertiseTools,
    this.continuePrompt = kDefaultContinuePrompt,
    this.maxToolCallsPerTurn = 0,
    this.maxAttachmentBytes = kDefaultMaxAttachmentBytes,
    this.maxFileAttachmentBytes = kDefaultMaxFileAttachmentBytes,
    List<SearchEngineConfig>? searchEngines,
    ProxyConfig? proxy,
    Map<String, int>? toolApprovals,
    this.shellExecutable = '',
    this.shellArgs = '',
    List<String>? shellLevel1Commands,
    List<String>? shellLevel2Commands,
    List<String>? shellDeniedCommands,
    List<String>? compressPrompts,
    this.pythonSource = 'auto',
    this.pythonPath = '',
    List<String>? pythonExtraPaths,
    List<String>? pipIndexUrls,
    this.pythonTimeoutSeconds = 300,
    this.defaultTemplateId = '',
    this.notesContextCharLimit = kDefaultNotesContextCharLimit,
    this.noteAutoSaveSeconds = kDefaultNoteAutoSaveSeconds,
  })  : providers = providers ?? defaultProviders(),
        defaultParams = defaultParams ?? SessionParams(),
        defaultTools = defaultTools ?? <String>[],
        expertiseTools = expertiseTools ?? List<String>.of(kDefaultExpertiseTools),
        searchEngines = searchEngines ?? SearchEngineConfig.defaults(),
        proxy = proxy ?? ProxyConfig(),
        toolApprovals = toolApprovals ?? defaultToolApprovals(),
        shellLevel1Commands = shellLevel1Commands ?? defaultShellLevel1Commands(),
        shellLevel2Commands = shellLevel2Commands ?? defaultShellLevel2Commands(),
        shellDeniedCommands = shellDeniedCommands ?? defaultShellDeniedCommands(),
        compressPrompts = compressPrompts ?? defaultCompressPrompts(),
        pythonExtraPaths = pythonExtraPaths ?? <String>[],
        pipIndexUrls = pipIndexUrls ?? kDefaultPipIndexUrls;

  String currentProviderId;
  String currentModel;
  List<ProviderConfig> providers;
  SessionParams defaultParams;

  /// External editor command template; `{file}` is replaced with the path.
  String editorCommand;

  /// system | light | dark
  String themeMode;

  /// Desktop window size preset (`宽x高`), applied on the next launch.
  String windowSize;

  ContinueMode continueMode;
  int defaultToolCallsLimit;

  /// 侧栏「最近会话」下拉菜单显示的会话数（0 = 不显示）。
  int recentSessionCount;
  List<String> defaultTools;

  /// 首页用 AI专长开启的会话搭配的工具（设置页可调整；空 = 不带任何工具）。
  List<String> expertiseTools;

  /// Template for the auto-continue message (`{n}` / `{limit}` placeholders).
  String continuePrompt;

  /// Optional guard for a single turn's tool rounds; 0 = derive from budget.
  int maxToolCallsPerTurn;

  /// Per-image transfer cap in bytes; 0 = no limit. Applies both to images the
  /// user picks and to images the agent attaches via `attach_image`.
  int maxAttachmentBytes;

  /// Per-file cap in bytes for non-image attachments (dropped documents, logs,
  /// archives …); 0 = no limit. Independent of [maxAttachmentBytes] on purpose:
  /// images go out base64-inline, other files stay on disk and are only
  /// referenced, so the two limits answer different questions.
  int maxFileAttachmentBytes;

  /// Search engines, in fallback order, with enable toggles.
  List<SearchEngineConfig> searchEngines;

  /// HTTP(S) proxy + bypass list for the network tools.
  ProxyConfig proxy;

  /// Per-tool approval level (0..3) used by the session approval flow.
  Map<String, int> toolApprovals;

  /// Shell command allow/deny lists (matched as command tokens / basenames).
  /// * level1 → approval level 1
  /// * level2 → approval level 2
  /// * denied → never executed (F级)
  /// Shell launcher for the `shell` tool. Empty = platform default
  /// (`cmd` on Windows, `/bin/bash` elsewhere). See `models/shell_exec.dart`.
  String shellExecutable;

  /// Argument template for [shellExecutable]; `{command}` marks where the
  /// command string goes. Empty = derived from the executable's basename.
  String shellArgs;

  List<String> shellLevel1Commands;
  List<String> shellLevel2Commands;
  List<String> shellDeniedCommands;

  /// Preset "compress session" prompts the user can pick from.
  List<String> compressPrompts;

  /// Python 解释器来源：`auto`（内置优先，回落系统）/ `builtin` / `system` /
  /// `custom`（用 [pythonPath] 指定的解释器）。
  String pythonSource;

  /// 自定义解释器路径（`pythonSource == 'custom'` 时生效）。
  String pythonPath;

  /// 追加到 PYTHONPATH 的目录。
  List<String> pythonExtraPaths;

  /// pip 镜像链（按顺序回退）：清华 → 阿里 → 官方。
  List<String> pipIndexUrls;

  /// pip 安装/卸载的超时秒数。
  int pythonTimeoutSeconds;

  /// 默认会话模板 ID（首页未指定模板时按它建会话）；空 = 未配置。
  String defaultTemplateId;

  /// AI 助手里单篇笔记的上下文字符上限；正文超过它就降级为「标题 + 大纲 +
  /// 选区 + 命中段落」，并在界面上提示已裁剪。
  int notesContextCharLimit;

  /// 笔记停止输入后多少秒自动保存（1–3600）。
  int noteAutoSaveSeconds;

  /// Enabled engines in configured order.
  List<SearchEngineConfig> get enabledSearchEngines =>
      searchEngines.where((e) => e.enabled).toList(growable: false);

  /// Whether every shell command list is non-empty. If any of the 1级/2级/F级
  /// lists is empty the shell tool is disabled entirely.
  /// Launcher settings for the `shell` tool (raw, unresolved).
  ShellExecConfig get shellExec =>
      ShellExecConfig(executable: shellExecutable, argsTemplate: shellArgs);

  bool get shellCommandsConfigured =>
      shellLevel1Commands.any((e) => e.trim().isNotEmpty) &&
      shellLevel2Commands.any((e) => e.trim().isNotEmpty) &&
      shellDeniedCommands.any((e) => e.trim().isNotEmpty);

  /// 工具的审批等级（0..3）。
  ///
  /// [fallback] 是「用户没显式设过」时的默认值 —— 内置工具是 0（从不审批），
  /// 扩展应用工具按 P3 默认 **2**（普通/自动都要确认），由 `ExtensionHub` 传入。
  int toolApprovalLevel(String tool, {int fallback = 0}) => toolApprovals[tool] ?? fallback;

  /// 本轮**实际生效**的 shell 基础等级（未登记命令用）。
  ///
  /// 清理 / 删除类任务（`isCleanupDeleteTask`：消息里同时出现「清理/删除」动作词
  /// 与「文件/文件夹/目录/邮件/邮箱」对象词）在基础等级为 2 时，**这一轮**临时
  /// 提到 3 级；调用方只把结果用于本次 `AgentEngine`，不要写回配置。
  int shellBaseLevelFor(String? userText) {
    final base = shellBaseLevel;
    if (base >= kShellBaseLevelMax) return base;
    return isCleanupDeleteTask(userText) ? kShellBaseLevelMax : base;
  }

  /// `shell` 未登记命令的基础审批等级：默认 2 级，可设为 3 级。
  ///
  /// 只对**未命中任何名单**的命令生效（命中名单按 F > 2 > 1 取等级）。
  /// 用户在「清理/删除 文件/文件夹/目录/邮件/邮箱」类任务里发消息时，这一轮
  /// 会临时提到 3 级（见 `AgentEngine.run`），轮次结束自然回落。
  int get shellBaseLevel => clampShellBaseLevel(toolApprovalLevel('shell'));

  ProviderConfig? providerById(String id) {
    for (final provider in providers) {
      if (provider.id == id) return provider;
    }
    return null;
  }

  ProviderConfig? get currentProvider =>
      currentProviderId.isEmpty ? null : providerById(currentProviderId);

  Map<String, Object?> toJson() => <String, Object?>{
        'current_provider': currentProviderId,
        'current_model': currentModel,
        'providers': providers.map((p) => p.toJson()).toList(),
        'default_params': defaultParams.toJson(),
        'editor_command': editorCommand,
        'theme_mode': themeMode,
        'window_size': windowSize,
        'continue_mode': continueMode.wire,
        'default_tool_calls_limit': defaultToolCallsLimit,
        'recent_session_count': recentSessionCount,
        'default_tools': defaultTools,
        'expertise_tools': expertiseTools,
        'continue_prompt': continuePrompt,
        'max_tool_calls_per_turn': maxToolCallsPerTurn,
        'max_attachment_bytes': maxAttachmentBytes,
        'max_file_attachment_bytes': maxFileAttachmentBytes,
        'search_engines': searchEngines.map((e) => e.toJson()).toList(),
        'proxy': proxy.toJson(),
        'tool_approvals': toolApprovals,
        'shell_executable': shellExecutable,
        'shell_args': shellArgs,
        'shell_level1_commands': shellLevel1Commands,
        'shell_level2_commands': shellLevel2Commands,
        'shell_denied_commands': shellDeniedCommands,
        'compress_prompts': compressPrompts,
        'python_source': pythonSource,
        'python_path': pythonPath,
        'python_extra_paths': pythonExtraPaths,
        'pip_index_urls': pipIndexUrls,
        'python_timeout_seconds': pythonTimeoutSeconds,
        'default_template_id': defaultTemplateId,
        'notes_context_char_limit': notesContextCharLimit,
        'note_auto_save_seconds': noteAutoSaveSeconds,
      };

  factory AppConfig.fromJson(Object? value) {
    final json = asMap(value);
    final providers = asList(json['providers']).map(ProviderConfig.fromJson).toList();
    final config = AppConfig(
      currentProviderId: asString(json['current_provider']) ?? '',
      currentModel: asString(json['current_model']) ?? '',
      providers: providers.isEmpty ? defaultProviders() : providers,
      defaultParams: SessionParams.fromJson(json['default_params']),
      editorCommand: asString(json['editor_command']) ?? '',
      themeMode: asString(json['theme_mode']) ?? 'system',
      windowSize: parseWindowSize(asString(json['window_size']) ?? '') == null
          ? kDefaultWindowSize
          : asString(json['window_size'])!,
      continueMode: ContinueMode.parse(asString(json['continue_mode'])),
      defaultToolCallsLimit: asInt(json['default_tool_calls_limit']) ?? 20,
      recentSessionCount: (asInt(json['recent_session_count']) ??
              kDefaultRecentSessionCount)
          .clamp(kMinRecentSessionCount, kMaxRecentSessionCount),
      defaultTools: asStringList(json['default_tools']),
      expertiseTools: json.containsKey('expertise_tools')
          ? asStringList(json['expertise_tools'])
          : List<String>.of(kDefaultExpertiseTools),
      continuePrompt: asString(json['continue_prompt']) ?? kDefaultContinuePrompt,
      maxToolCallsPerTurn: asInt(json['max_tool_calls_per_turn']) ?? 0,
      maxAttachmentBytes:
          (asInt(json['max_attachment_bytes']) ?? kDefaultMaxAttachmentBytes)
              .clamp(0, kMaxAttachmentBytesCap),
      maxFileAttachmentBytes: (asInt(json['max_file_attachment_bytes']) ??
              kDefaultMaxFileAttachmentBytes)
          .clamp(0, kMaxFileAttachmentBytesCap),
      searchEngines: _decodeSearchEngines(json),
      proxy: _decodeProxy(json),
      toolApprovals: _decodeApprovals(json['tool_approvals']),
      shellExecutable: asString(json['shell_executable']) ?? '',
      shellArgs: asString(json['shell_args']) ?? '',
      shellLevel1Commands: json.containsKey('shell_level1_commands')
          ? asStringList(json['shell_level1_commands'])
          : defaultShellLevel1Commands(),
      shellLevel2Commands: json.containsKey('shell_level2_commands')
          ? asStringList(json['shell_level2_commands'])
          : defaultShellLevel2Commands(),
      shellDeniedCommands: json.containsKey('shell_denied_commands')
          ? asStringList(json['shell_denied_commands'])
          : defaultShellDeniedCommands(),
      compressPrompts: json.containsKey('compress_prompts') &&
              asStringList(json['compress_prompts']).isNotEmpty
          ? asStringList(json['compress_prompts'])
          : defaultCompressPrompts(),
      pythonSource: asString(json['python_source']) ?? 'auto',
      pythonPath: asString(json['python_path']) ?? '',
      pythonExtraPaths: asStringList(json['python_extra_paths']),
      pipIndexUrls: json.containsKey('pip_index_urls') &&
              asStringList(json['pip_index_urls']).isNotEmpty
          ? asStringList(json['pip_index_urls'])
          : kDefaultPipIndexUrls,
      pythonTimeoutSeconds:
          (asInt(json['python_timeout_seconds']) ?? 300).clamp(30, 3600),
      defaultTemplateId: asString(json['default_template_id']) ?? '',
      notesContextCharLimit: (asInt(json['notes_context_char_limit']) ??
              kDefaultNotesContextCharLimit)
          .clamp(1000, 200000),
      noteAutoSaveSeconds: (asInt(json['note_auto_save_seconds']) ??
              kDefaultNoteAutoSaveSeconds)
          .clamp(kMinNoteAutoSaveSeconds, kMaxNoteAutoSaveSeconds),
    );
    if (config.currentProviderId.isEmpty && config.providers.isNotEmpty) {
      config.currentProviderId = config.providers.first.id;
    }
    return config;
  }

  static List<SearchEngineConfig> _decodeSearchEngines(Map<String, Object?> json) {
    final list = asList(json['search_engines']);
    if (list.isNotEmpty) {
      // Engines without a browsable SERP (`{query}` template) are leftovers of
      // the removed direct-request mode — drop them, keeping the order.
      final engines =
          list.map(SearchEngineConfig.fromJson).where((e) => e.isReady).toList();
      if (engines.isNotEmpty) return _withChineseEngines(engines);
    }
    // Migrate the legacy single-engine field.
    final legacy = (asString(json['search_engine']) ?? '').trim();
    final defaults = SearchEngineConfig.defaults();
    if (legacy.isEmpty) return defaults;
    for (final engine in defaults) {
      engine.enabled = engine.id == legacy || engine.name == legacy;
    }
    if (defaults.every((e) => !e.enabled)) return defaults;
    return defaults;
  }

  /// Appends the built-in Chinese engines (百度/搜狗) when a persisted config is
  /// missing them: they segment queries server-side (no client fingerprint
  /// involved) and double as the fallback when a WebView session is served a
  /// degraded SERP. Older configs predate these built-ins; users can disable
  /// (rather than delete) them to keep the list short.
  static List<SearchEngineConfig> _withChineseEngines(
      List<SearchEngineConfig> engines) {
    const ids = {'baidu', 'sogou'};
    final missing = SearchEngineConfig.defaults()
        .where((e) => ids.contains(e.id) && !engines.any((x) => x.id == e.id))
        .toList();
    return missing.isEmpty ? engines : [...engines, ...missing];
  }

  static ProxyConfig _decodeProxy(Map<String, Object?> json) {
    final raw = json['proxy'];
    if (raw is Map) return ProxyConfig.fromJson(raw);
    final legacy = (asString(json['proxy_url']) ?? '').trim();
    if (legacy.isNotEmpty) {
      return ProxyConfig(httpProxy: legacy, httpsProxy: legacy);
    }
    return ProxyConfig();
  }

  static Map<String, int> _decodeApprovals(Object? value) {
    final map = asMap(value);
    final out = defaultToolApprovals();
    map.forEach((key, v) {
      final level = asInt(v);
      if (level != null) out[key] = level.clamp(0, 3);
    });
    // `shell` 的基础等级只允许 2/3（旧配置里可能是 0/1 或越界值）。
    out['shell'] = clampShellBaseLevel(out['shell'] ?? kShellBaseLevelDefault);
    return out;
  }

  /// Default preset prompts for the "compress session" feature.
  ///
  /// Each one names what is being compressed (the conversation transcript
  /// appended after it) and what the output must be: a self-contained Markdown
  /// context summary — never a reply to the user.
  static List<String> defaultCompressPrompts() => <String>[
        '把上面的对话记录压缩为一份简洁的上下文摘要。保留：任务目标与用户明确要求、'
            '关键结论、已做出的决定、重要的文件路径/代码标识/命令参数、待办事项。'
            '摘要会作为后续对话的唯一上下文，请确保脱离原文也能读懂；直接输出摘要正文。',
        '把上面的对话记录压缩为结构化 Markdown 摘要，分节输出：'
            '1) 用户意图与目标；2) 关键讨论与结论；3) 涉及的文件、代码与命令要点；'
            '4) 未完成事项与下一步。不要复述指令、不要解释、不要提问，直接输出摘要。',
        '对上面的多轮对话做无损要点压缩，输出一份上下文摘要：逐条保留技术细节、命令、参数、'
            '路径与决定，删除寒暄和重复内容，摘要要能让人直接接续对话（Markdown），只输出摘要。',
      ];

  /// Default approval levels: read-only / network tools run unattended; file
  /// writes ask in 普通/自动 mode; `mv_file` (rename/move) asks in 普通 mode
  /// only; `shell` 未登记命令默认 2 级（普通/自动审批），可设为 3 级。
  static Map<String, int> defaultToolApprovals() => <String, int>{
        'read_file': 0,
        'list_dir': 0,
        'glob': 0,
        'grep_file': 0,
        'mv_file': 1,
        'datetime': 0,
        'http_fetch': 0,
        'web_search': 0,
        'webview_fetch': 0,
        'webview_extract': 0,
        'webview_script_list': 0,
        'webview_script_mount': 1,
        'webview_script_unmount': 1,
        'write_file': 2,
        'edit_file': 2,
        'shell': kShellBaseLevelDefault,
      };

  /// Suggested default shell command lists (applied with one click).
  ///
  /// Each entry is a case-insensitive **regular expression** matched against the
  /// whole command. Use `\b…\b` to match a command word (robust against flags
  /// and paths).
  /// * F级 (deny) — never executed;
  /// * 2级 — high-impact commands needing 普通/自动-mode approval;
  /// * 1级 — side-effecting everyday commands needing 普通-mode approval.
  static List<String> defaultShellLevel1Commands() => <String>[
        r'\bgit\b',
        r'\bnpm\b',
        r'\bpnpm\b',
        r'\byarn\b',
        r'\bpip3?\b',
        r'\bpoetry\b',
        r'\bcargo\b',
        r'\bmake\b',
        r'\bdocker\b',
        r'\bcurl\b',
        r'\bwget\b',
      ];

  static List<String> defaultShellLevel2Commands() => <String>[
        r'\brm\b',
        r'\brmdir\b',
        r'\bmv\b',
        r'\bcp\b',
        r'\btruncate\b',
        r'\bkill(all)?\b',
        r'\bpkill\b',
        r'\bchmod\b',
        r'\bchown\b',
        r'\bchgrp\b',
        r'\btar\b',
        r'\bun?zip\b',
      ];

  static List<String> defaultShellDeniedCommands() => <String>[
        r'\bsudo\b',
        r'\bsu\b',
        r'\bdoas\b',
        r'\bmkfs(\.\w+)?\b',
        r'\bfdisk\b',
        r'\bparted\b',
        r'\bshutdown\b',
        r'\breboot\b',
        r'\bpoweroff\b',
        r'\bhalt\b',
        r'\bdd\b',
        // rm -rf / (and any -rf/-fr flag combination targeting the root).
        r'\brm\s+-\w*r\w*f\w*\s+/',
        r'\brm\s+-\w*f\w*r\w*\s+/',
        // Classic fork bomb.
        r':\(\)\s*\{',
      ];

  /// Built-in provider presets (api keys empty until the user fills them in).
  static List<ProviderConfig> defaultProviders() => <ProviderConfig>[
        ProviderConfig(
          id: 'deepseek',
          name: 'DeepSeek',
          baseUrl: 'https://api.deepseek.com/v1',
          preset: 'deepseek',
          reasoningSource: 'auto',
          reasoningStyle: 'none',
          models: <String>['deepseek-chat', 'deepseek-reasoner'],
          contextWindow: 65536,
        ),
        ProviderConfig(
          id: 'moonshot',
          name: 'Moonshot / Kimi',
          baseUrl: 'https://api.moonshot.cn/v1',
          preset: 'moonshot',
          reasoningSource: 'auto',
          reasoningStyle: 'none',
          models: <String>['kimi-k2-0905-preview', 'kimi-k2-thinking'],
          contextWindow: 262144,
        ),
        ProviderConfig(
          id: 'zhipu',
          name: 'Zhipu GLM',
          baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
          preset: 'zhipu',
          reasoningSource: 'auto',
          reasoningStyle: 'thinking_budget',
          models: <String>['glm-4.6', 'glm-4.5'],
          contextWindow: 131072,
        ),
        ProviderConfig(
          id: 'qwen',
          name: 'Qwen (DashScope)',
          baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
          preset: 'qwen',
          reasoningSource: 'auto',
          reasoningStyle: 'enable_thinking',
          models: <String>['qwen3-max', 'qwen-plus'],
          contextWindow: 131072,
        ),
        ProviderConfig(
          id: 'minimax',
          name: 'MiniMax (think tag)',
          preset: 'minimax',
          reasoningSource: 'auto',
          reasoningStyle: 'none',
          defaultThinkingReplyMode: ThinkingReplyMode.thinkTag,
          models: <String>['MiniMax-M2', 'abab6.5s-chat'],
          contextWindow: 204800,
        ),
        ProviderConfig(
          id: 'mimo',
          name: 'MiMo',
          baseUrl: 'https://api.xiaomimimo.com/v1',
          preset: 'mimo',
          reasoningSource: 'auto',
          reasoningStyle: 'none',
          models: <String>['mimo-v2.6-pro', 'mimo-v2.6-flash'],
          contextWindow: 262144,
        ),
        ProviderConfig(
          id: 'openai',
          name: 'OpenAI',
          baseUrl: 'https://api.openai.com/v1',
          preset: 'openai',
          reasoningSource: 'auto',
          reasoningStyle: 'reasoning_effort',
          useMaxCompletionTokens: true,
          models: <String>['gpt-4o', 'gpt-4o-mini', 'o4-mini'],
          contextWindow: 128000,
        ),
        ProviderConfig(
          id: 'openrouter',
          name: 'OpenRouter',
          baseUrl: 'https://openrouter.ai/api/v1',
          preset: 'openrouter',
          reasoningSource: 'auto',
          reasoningStyle: 'reasoning_max_tokens',
          models: <String>[],
          contextWindow: 128000,
        ),
      ];
}
