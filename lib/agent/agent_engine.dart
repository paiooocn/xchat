import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:llm_api/llm_api.dart' as llm;
import 'package:path/path.dart' as p;

import '../core/app_activity.dart';
import '../core/app_paths.dart';
import '../core/keep_alive.dart';
import '../core/python_runtime.dart';
import '../data/session_repository.dart';
import '../llm/llm_factory.dart';
import '../llm/outbound_adapter.dart';
import '../models/agent_mode.dart';
import '../models/app_config.dart';
import '../models/message_attachment.dart';
import '../models/provider_config.dart';
import '../models/session.dart';
import '../models/session_message.dart';
import '../models/session_params.dart';
import '../models/shell_policy.dart';
import '../models/token_usage.dart';
import 'agent_events.dart';
import 'mcp/extension_hub.dart';
import '../skills/skill_store.dart';
import '../skills/skill_runtime.dart';
import 'tools/builtin_tools.dart';
import 'tools/file_ops.dart';
import 'tools/image_attach.dart';
import 'tools/path_guard.dart';

/// Drives a ReAct turn for one session: model → tools → model … with a
/// tool-call budget and an automatic continue-decision when the budget is hit.
class AgentEngine {
  AgentEngine({
    required this.session,
    required this.providerConfig,
    required this.config,
    required this.repository,
    this.onApproval,
    this.taskId,
    this.shellBaseLevelOverride,
    this.extensions,
  });

  final Session session;
  final ProviderConfig providerConfig;
  final AppConfig config;
  final SessionRepository repository;

  /// Task item the turn belongs to (task-style session); every message this
  /// turn produces is tagged with it so the task view can show just its own
  /// conversation. `null` for a normal session. Also scopes isolated history.
  final String? taskId;

  /// 本轮 shell「未登记命令」的基础等级。由 `SessionController` 用
  /// `AppConfig.shellBaseLevelFor(本轮用户消息)` 算好后传进来（清理/删除类任务
  /// 在 2 级时临时提到 3 级）；`null` = 直接用配置值。**不要**写回配置。
  final int? shellBaseLevelOverride;

  /// 扩展应用（外部 API / MCP）运行时；`null` = 本会话没有扩展能力。
  /// 只有「已启用 + 类型已接通 + 槽位齐全」的扩展工具会被注册。
  final ExtensionHub? extensions;

  /// Optional user-consent hook. Returns `true` to run the tool, `false` to
  /// deny it. Invoked for tools whose approval level demands it under the
  /// session's current [Session.mode]. [note] carries an optional human-readable
  /// reason (e.g. which shell list decided the level) for the UI to display.
  final Future<bool> Function(String tool, String arguments, String? note)? onApproval;

  llm.CancelToken? _cancel;
  bool get isRunning => _cancel != null;

  /// Hard safety cap on model round-trips within one turn.
  static const _hardRoundCap = 200;

  void stop() {
    _cancel?.cancel('user stopped');
  }

  Future<void> _persist() async {
    session.updatedAt = DateTime.now();
    await repository.write(session);
  }

  /// Locates the Python 3 interpreter (bundled first, then the system one).
  /// Returns `null` when no interpreter is available — the shell tool then
  /// simply runs without the Python additions.
  Future<PythonRuntime?> _locatePython() async {
    if (!AppPaths.isReady) return null;
    try {
      return await PythonRuntimeLocator.locate(
        source: config.pythonSource,
        customPath: config.pythonPath,
        packagesDir: AppPaths.instance.pythonPackagesDir,
      );
    } catch (error) {
      debugPrint('AgentEngine: Python 解释器定位失败: $error');
      return null;
    }
  }

  /// Runs a turn. When [userText] is provided it is appended as a new user
  /// message first (a plain send); otherwise the existing history is used
  /// (a resend after editing the last user message).
  Stream<AgentEvent> run({String? userText, List<MessageAttachment>? attachments}) async* {
    if (isRunning) {
      yield const AgentError('a turn is already running');
      return;
    }
    final token = llm.CancelToken();
    _cancel = token;
    // The thinking level selects the per-effort output cap (if any).
    final provider = createProvider(providerConfig,
        reasoningEffort: session.params.reasoningEffort);
    // Make sure the session/project sandbox exists before tools run.
    try {
      await Directory(session.sandbox).create(recursive: true);
    } catch (_) {
      // Ignore; tools will report their own errors.
    }
    // `toolCallsLimit == 0` means tools are disabled for the session.
    // `web_search` is further gated by the per-session manual switch.
    final enabledTools = session.toolCallsLimit == 0
        ? const <String>[]
        : session.tools
            .where((t) => t != 'web_search' || session.webSearchEnabled)
            .toList();
    final pythonRuntime = await _locatePython();
    final pipCacheDir = AppPaths.isReady ? AppPaths.instance.pipCacheDir : null;
    final registry = llm.ToolRegistry(BuiltinTools.build(
      sandbox: session.sandbox,
      enabled: enabledTools,
      searchEngines: config.searchEngines,
      proxy: config.proxy,
      shellEnabled: config.shellCommandsConfigured,
      shellExec: config.shellExec,
      pythonRuntime: pythonRuntime,
      pipIndexes: config.pipIndexUrls,
      pythonExtraPaths: config.pythonExtraPaths,
      pipCacheDir: pipCacheDir,
      maxAttachmentBytes: config.maxAttachmentBytes,
    ));
    // `read_file` 的批量预算（200k 字符）远高于 ToolRegistry 默认的 24000 字符
    // 结果上限——不在这里单独放开，读 20K 以上的文件就会被 registry 这层再
    // 截一刀（这正是大文件读不全的根因）。
    registry.resultCharacterLimits['read_file'] = kReadFileMaxResultChars;

    // 扩展应用：会话勾选过的扩展工具并进同一个 registry，于是审批、
    // 截断、错误回传、消息落盘全部复用既有链路（不另开一条通道）。
    final extBundle = extensions?.buildTools(
          sessionTools: enabledTools,
          sandbox: session.sandbox,
          sessionId: session.id,
          pythonRuntime: pythonRuntime,
          proxy: config.proxy,
          pipIndexes: config.pipIndexUrls,
          pythonExtraPaths: config.pythonExtraPaths,
          pipCacheDir: pipCacheDir,
        ) ??
        ExtensionToolBundle();
    if (!extBundle.isEmpty) {
      registry.registerAll(extBundle.tools);
    }

    // B1：只有本会话**真的启用了 shell 工具**时才在系统消息里追加「运行环境」
    // 段（内置 Python 路径 / 优先用它）——普通会话不注入，避免模型以为可以执行
    // 命令。该段每轮动态生成、不写回会话 XML（路径随机器与安装位置而变）。
    final shellActive = enabledTools.contains('shell') &&
        config.shellCommandsConfigured &&
        (Platform.isLinux || Platform.isMacOS || Platform.isWindows);
    final runtimeNote = shellActive
        ? agentRuntimeEnvironmentNote(
            python: pythonRuntime,
            isWindows: Platform.isWindows,
          )
        : null;

    final turnStartedAt = DateTime.now();
    // shell「未登记命令」的基础等级：默认取配置（2 级，可设 3 级）；清理/删除
    // 类任务由调用方（SessionController）算好 override 传进来，本轮临时 3 级。
    // 只存活于这一次 run（engine 每轮重建），本轮结束后即回落到配置值。
    final shellBaseLevel = shellBaseLevelOverride ?? config.shellBaseLevel;
    // Aggregator of the round currently streaming — kept outside the loop so a
    // mid-stream failure can still salvage what the model already produced.
    llm.ChatStreamAggregator? inflight;
    try {
      // Keeps the process alive in the background while this turn streams (a
      // foreground service on Android); no-op elsewhere.
      await KeepAlive.begin();
      if (userText != null || (attachments?.isNotEmpty ?? false)) {
        final id = _shortId();
        session.messages.add(SessionMessage(
          role: MessageRole.user,
          id: id,
          content: userText,
          attachments: await _storeAttachments(id, attachments ?? const []),
          taskId: taskId,
          // 任务标注在写入时定稿（此后冻结，见 SessionMessage.premark）。
          premark: session.taskById(taskId)?.premark,
          sentAt: DateTime.now(),
        ));
        await _persist();
      }

      final store = SkillStore(repository.paths.skillsDir);
      final catalog = session.toolCallsLimit != 0 && session.skills.isNotEmpty &&
              providerConfig.specFor(session.model)?.toolCall != false
          ? await store.scan(session.skills)
          : SkillCatalog();
      final activeSkills = catalog.entries.keys.toSet();
      if (activeSkills.isNotEmpty) {
        registry.register(skillTool(store, activeSkills));
        registry.resultCharacterLimits['load_skill'] = 1024 * 1024 + 128;
      }
      final systemNote = [
        ?runtimeNote,
        if (activeSkills.isNotEmpty) skillNote(catalog.entries.values),
      ].join('\n\n');

      var budgetRound = 0;
      var round = 0;
      var stopReason = 'stop';

      while (true) {
        token.throwIfCancelled();
        round++;
        if (round > _hardRoundCap) {
          stopReason = 'round_limit';
          break;
        }
        yield AgentRoundStarted(round);

        final request = llm.ChatRequest(
          model: session.model,
          messages: await buildChatMessages(
            session,
            provider: providerConfig,
            systemNote: systemNote,
            activeSkills: activeSkills,
            taskId: taskId,
          ),
          tools: registry.definitions,
          temperature: session.params.temperature,
          topP: session.params.topP,
          maxTokens: session.params.maxTokens,
          reasoning: _reasoningConfig(),
        );

        final aggregator = llm.ChatStreamAggregator(model: session.model);
        inflight = aggregator;
        await for (final event in provider.stream(request, cancel: token)) {
          aggregator.feed(event);
          final mapped = _mapStreamEvent(event);
          if (mapped != null) yield mapped;
        }
        final response = aggregator.build();

        final assistant = SessionMessage(
          role: MessageRole.assistant,
          id: _shortId(),
          taskId: taskId,
          content: response.message.content,
          reasoning: response.message.reasoningContent,
          reasoningMode: _reasoningModeLabel(),
          toolCalls: response.message.toolCalls
              .map((call) => ToolCallData(
                    id: call.id,
                    name: call.name,
                    arguments: call.arguments,
                  ))
              .toList(),
          usage: _mapUsage(response.usage),
          // 最后一个字到达的时刻（本轮耗时由此与起始 user 的 sentAt 相减）。
          receivedAt: DateTime.now(),
        );
        session.messages.add(assistant);
        if (assistant.usage.isNotEmpty) {
          session.cumulativeUsage = session.cumulativeUsage.merge(assistant.usage);
          session.contextTokens = assistant.usage.contextTotal;
        }
        await _persist();
        inflight = null;
        yield AgentAssistantCompleted(assistant);
        yield AgentUsageUpdated(
          cumulative: session.cumulativeUsage,
          context: session.contextTokens,
        );

        final calls = assistant.toolCalls;
        if (calls.isEmpty || registry.isEmpty) {
          stopReason = response.finishReason.name;
          break;
        }

        for (final call in calls) {
          token.throwIfCancelled();
          // 未登记命令（未命中任何名单）按 [shellBaseLevel] 处理。
          final baseLevel = call.name == 'shell'
              ? shellBaseLevel
              : config.toolApprovalLevel(
                  call.name,
                  fallback: extBundle.approvalDefaults[call.name] ?? 0,
                );
          var level = baseLevel;
          var forcedDeny = false;
          String? approvalNote;
          if (call.name == 'shell') {
            final command = _shellCommand(call.arguments);
            final classification = classifyShellCommand(
              command,
              level1: config.shellLevel1Commands,
              level2: config.shellLevel2Commands,
              denied: config.shellDeniedCommands,
              baseLevel: baseLevel,
            );
            forcedDeny = classification.denied;
            level = classification.level;
            approvalNote = switch (classification.match) {
              ShellMatch.deny => null,
              ShellMatch.level2 => '该命令命中 Shell「2级」名单（高影响命令）。',
              ShellMatch.level1 => '该命令命中 Shell「1级」名单。',
              ShellMatch.base =>
                '该命令未命中任何 Shell 名单，按未登记命令的基础审批等级'
                    '（shell=$baseLevel'
                    '${shellBaseLevel > config.shellBaseLevel ? '，本轮因「清理/删除」类任务临时提到 3 级' : ''}'
                    '）处理。\n'
                    '如需更精细控制，可在「工具管理」将该命令追加到 1级/2级名单。',
            };
            // 调试版留痕：说明这条命令为什么（不）需要审批，排查「为什么直接
            // 执行了」时看这一行——match 是命中来源，base 是本轮基础等级。
            if (kDebugMode) {
              debugPrint('[shell] level=$level match=${classification.match.name} '
                  'base=$shellBaseLevel mode=${session.mode.label} '
                  '${requiresApproval(level, session.mode) ? '需审批' : '免审批'}');
            }
          }
          var denied = forcedDeny;
          // 扩展工具的审批说明（说明密钥不在参数里）。
          approvalNote ??= extBundle.approvalNotes[call.name];
          String? denyReason;
          if (!forcedDeny && requiresApproval(level, session.mode)) {
            if (onApproval == null) {
              // fail-closed：需要审批却没有审批入口（例如没有接审批中心的
              // 后台轮次）时**不执行**，绝不静默放行高危命令。
              denied = true;
              denyReason = 'No approval handler is attached, so "${call.name}" '
                  '(approval level $level, mode ${session.mode.label}) was not executed.';
            } else {
              final approved =
                  await _awaitApproval(call.name, call.arguments, approvalNote, token);
              denied = !approved;
            }
          }
          final result = denied
              ? llm.ToolResult.error(
                  call.id,
                  forcedDeny
                      ? 'Command refused: it matches the F级 deny list and is never executed.'
                      : denyReason ??
                          'User denied execution of "${call.name}" (approval level $level, mode ${session.mode.label}).',
                  name: call.name,
                )
              : await registry.invoke(
                  llm.ToolCall(id: call.id, name: call.name, arguments: call.arguments),
                  cancel: token,
                );
          // An image the model cannot see on its own (`attach_image`, or
          // `read_file` on a picture): copy it into the sandbox and hang it
          // off this tool message, so the outbound adapter can send it as an
          // image part next turn.
          final toolId = _shortId();
          // 扩展（MCP）返回的图片（E3 图像通道）：先取走再连同路径图片一起存。
          final extImages = <MessageAttachment>[
            for (final image in extBundle.takeImages())
              MessageAttachment(
                kind: AttachmentKind.image,
                mimeType: image.mimeType.isEmpty ? 'image/png' : image.mimeType,
                name: '扩展图片',
                data: image.base64Data,
              ),
          ];
          final attached = await _attachToolImage(toolId, call, extra: extImages);
          // 部分图片没附加成功时，把原因**追加**在正文后面（不能替换正文，
          // 否则整批的文字结果会一起消失）。
          final toolContent = attached.error != null
              ? attached.error!
              : (attached.notes.isEmpty
                  ? result.content
                  : '${result.content}\n\n${attached.notes}');
          session.messages.add(SessionMessage(
            role: MessageRole.tool,
            id: toolId,
            taskId: taskId,
            toolCallId: call.id,
            toolName: call.name,
            content: toolContent,
            isError: result.isError || attached.error != null,
            attachments: attached.stored,
          ));
          session.toolCalls += 1;
          yield AgentToolResult(
            callId: call.id,
            name: call.name,
            content: result.content,
            isError: result.isError,
          );
        }
        budgetRound += calls.length;
        await _persist();

        final limit = session.toolCallsLimit;
        if (limit > 0 && budgetRound >= limit) {
          final mode = config.continueMode;
          if (mode == ContinueMode.stop) {
            stopReason = 'tool_limit';
            break;
          }
          yield AgentContinueDecision(cumulative: session.toolCalls, limit: limit);
          final prompt = config.continuePrompt
              .replaceAll('{n}', '${session.toolCalls}')
              .replaceAll('{limit}', '$limit');
          session.messages.add(SessionMessage(
            role: MessageRole.user,
            id: _shortId(),
            content: prompt,
            taskId: taskId,
            // 同一次 turn 的合成 user 消息，标注与首条一致。
            premark: session.taskById(taskId)?.premark,
            sentAt: DateTime.now(),
          ));
          await _persist();
          budgetRound = 0;
        }
      }

      yield AgentFinished(reason: stopReason, rounds: round);
    } on llm.RequestCancelledException {
      yield const AgentStopped();
    } catch (error) {
      // Salvage the half-streamed answer instead of dropping it: the text only
      // lives in memory otherwise, and a background kill would look like the
      // message never existed. Tool calls are dropped — a partial argument set
      // would break the tool protocol (invariant 5).
      final partial = _partialAssistant(inflight);
      if (partial != null) {
        session.messages.add(partial);
        try {
          await _persist();
        } catch (persistError) {
          debugPrint('AgentEngine: 保存中断回答失败: $persistError');
        }
        inflight = null;
        yield AgentAssistantCompleted(partial);
      }
      yield AgentError(_describeFailure(error, turnStartedAt));
    } finally {
      provider.close();
      _cancel = null;
      unawaited(KeepAlive.end());
    }
  }

  /// Builds the "answer so far" message for a stream that failed mid-way.
  ///
  /// Returns `null` when nothing usable arrived (then there is nothing to keep).
  SessionMessage? _partialAssistant(llm.ChatStreamAggregator? aggregator) {
    if (aggregator == null) return null;
    final content = aggregator.content;
    final reasoning = aggregator.reasoning;
    if (content.trim().isEmpty) return null;
    return SessionMessage(
      role: MessageRole.assistant,
      id: _shortId(),
      taskId: taskId,
      content: content,
      reasoning: reasoning.isEmpty ? null : reasoning,
      reasoningMode: reasoning.isEmpty ? null : _reasoningModeLabel(),
      incomplete: true,
      receivedAt: DateTime.now(),
    );
  }

  /// Turns a transport failure into something the user can act on.
  ///
  /// The most common cause on mobile is the app being backgrounded: the system
  /// freezes/kills the process and the SSE socket dies. Say that instead of
  /// dumping `TransportException: … SocketException …` on the user.
  String _describeFailure(Object error, DateTime startedAt) {
    final activity = AppActivity.instance;
    final raw = '$error';
    final detail = _firstLine(raw);
    if (activity.wasBackgroundedSince(startedAt)) {
      final away = _formatSpan(activity.backgroundSince(startedAt));
      return '应用在后台时被系统中断（后台约 $away），本次回答已保留到中断处。\n'
          '点「重发」可从断点继续；长期后台生成请允许本应用「后台运行 / 关闭电池优化」。\n'
          '原因：$detail';
    }
    if (raw.contains('stream stalled')) {
      return '连接长时间没有收到数据，已中断：$detail\n点「重发」可重试。';
    }
    return '请求失败：$raw';
  }

  static String _firstLine(String text) {
    final line = text.split('\n').first.trim();
    return line.length <= 300 ? line : '${line.substring(0, 300)}…';
  }

  static String _formatSpan(Duration span) {
    if (span.inMinutes < 1) return '${span.inSeconds} 秒';
    if (span.inHours < 1) return '${span.inMinutes} 分钟';
    return '${span.inHours} 小时 ${span.inMinutes % 60} 分钟';
  }

  /// Waits for the user's tool approval but aborts immediately when the turn
  /// is stopped, so a pending dialog can't pin the agent.
  Future<bool> _awaitApproval(
    String tool,
    String arguments,
    String? note,
    llm.CancelToken token,
  ) {
    final approval = onApproval!.call(tool, arguments, note);
    return Future.any<bool>([
      approval,
      token.whenCancelled.then<bool>(
        (_) => throw llm.RequestCancelledException(token.reason?.toString()),
      ),
    ]);
  }

  llm.ReasoningConfig? _reasoningConfig() {
    final echo = resolveEchoMode(session, providerConfig) == ThinkingReplyMode.reasoningContent;
    final enabled = switch (session.params.thinking) {
      ThinkingSwitch.on => true,
      ThinkingSwitch.off => false,
      ThinkingSwitch.auto => null,
    };
    return llm.ReasoningConfig(
      enabled: enabled,
      effort: llm.ReasoningEffort.parse(session.params.reasoningEffort),
      effortName: session.params.reasoningEffort,
      budgetTokens: session.params.reasoningBudget,
      includeInHistory: session.params.thinkingEnabled && echo,
    );
  }

  String _reasoningModeLabel() => switch (providerConfig.reasoningSource) {
        'inline' => 'think_tag',
        _ => 'reasoning_content',
      };

  TokenUsage _mapUsage(llm.TokenUsage usage) => TokenUsage(
        input: usage.inputTokens,
        output: usage.outputTokens,
        cache: usage.cachedInputTokens,
      );

  AgentEvent? _mapStreamEvent(llm.ChatEvent event) {
    switch (event) {
      case llm.ReasoningDelta(:final text):
        return AgentReasoningDelta(text);
      case llm.ContentDelta(:final text):
        return AgentContentDelta(text);
      case llm.ToolCallStarted(:final index, :final id, :final name):
        final callId = id ?? '';
        final callName = name ?? '';
        // Drop empty placeholder fragments some gateways stream (id and name
        // both blank) so they can't surface as blank tool-call boxes.
        if (callId.isEmpty && callName.isEmpty) return null;
        return AgentToolCallStarted(index: index, id: callId, name: callName);
      case llm.ToolCallArgumentsDelta(:final index, :final fragment):
        return AgentToolCallArgumentsDelta(index: index, fragment: fragment);
      default:
        return null;
    }
  }

  /// Extracts the `command` argument from a shell tool call's raw JSON.
  String _shellCommand(String arguments) {
    try {
      final decoded = jsonDecode(arguments);
      if (decoded is Map && decoded['command'] is String) {
        return decoded['command'] as String;
      }
    } catch (_) {
      // Fall through to empty → falls back to the tool's base level.
    }
    return '';
  }

  /// Resolves the images an image-carrying tool call asks for (`attach_image`,
  /// or `read_file` — including a batched `paths` list with several pictures)
  /// and stores them in the session sandbox. Re-validated here (not trusted
  /// from the tool) so a refused image can never end up silently attached with
  /// an "ok" result.
  ///
  /// Partial failure is *not* fatal: the images that validate are attached and
  /// the rest are reported through [ToolImageAttachment.notes], so one bad path
  /// cannot swallow the whole batch's text result.
  Future<ToolImageAttachment> _attachToolImage(
    String messageId,
    ToolCallData call, {
    List<MessageAttachment> extra = const <MessageAttachment>[],
  }) async {
    final raws = toolImagePaths(call.name, call.arguments);
    if (raws.isEmpty && extra.isEmpty) {
      return const ToolImageAttachment(<MessageAttachment>[], null);
    }
    final guard = PathGuard(session.sandbox);
    final picked = <MessageAttachment>[];
    final failures = <String>[];
    for (final raw in raws) {
      final result = await resolveAttachableImage(
        guard: guard,
        maxBytes: config.maxAttachmentBytes,
        rawPath: raw,
      );
      if (!result.ok) {
        failures.add(result.error ?? 'ERROR: 图片未能附加: $raw');
        continue;
      }
      picked.add(result.attachment!);
    }
    // 扩展返回的内联图片（base64 data）—— 和路径图片走同一次 _storeAttachments，
    // 保证编号不撞名、体积上限与落盘位置一致。
    picked.addAll(extra);
    if (picked.isEmpty) {
      return ToolImageAttachment(const <MessageAttachment>[], failures.join('\n'));
    }
    // 一次交给 _storeAttachments，让它按同一 messageId 顺序编号（分批调用会
    // 撞名覆盖）。
    final stored = await _storeAttachments(messageId, picked);
    if (stored.isEmpty) {
      return const ToolImageAttachment(<MessageAttachment>[], 'ERROR: 图片读取失败，未能附加');
    }
    if (stored.length < picked.length) {
      failures.add('ERROR: 有 ${picked.length - stored.length} 张图片未能附加'
          '（读取失败或体积超限）');
    }
    return ToolImageAttachment(stored, null, notes: failures.join('\n'));
  }

  /// Copies the picked files into `<sandbox>/attachments/` and returns the
  /// attachments pointing at their new sandbox-relative home. Copying (rather
  /// than referencing the original path) keeps the session self-contained when
  /// the XML is moved or the source file is deleted. Files over the configured
  /// size cap are dropped: the payload goes out base64-inline, so an oversized
  /// image is a transport problem, not a token one.
  ///
  /// **Exception:** a file that already lives inside this session's sandbox is
  /// referenced in place instead of copied. That is the normal case for a file
  /// dragged out of the project tree — it is already session-owned, and a copy
  /// would both duplicate the bytes and hide later edits to the original.
  Future<List<MessageAttachment>> _storeAttachments(
    String messageId,
    List<MessageAttachment> picked,
  ) async {
    if (picked.isEmpty) return const [];
    final dir = Directory(p.join(session.sandbox, 'attachments'));
    final stored = <MessageAttachment>[];
    var index = 0;
    for (final file in picked) {
      index++;
      final inside = _sandboxPath(file);
      if (inside != null) {
        stored.add(file.copyWith(path: inside));
        continue;
      }
      // The extension follows the *source file* — an extracted Word document is
      // staged as a `.txt` temp file but displayed (and named) as `报告.docx`.
      final sourcePath = file.path;
      final extension = sourcePath != null && p.extension(sourcePath).isNotEmpty
          ? p.extension(sourcePath)
          : (p.extension(file.name).isNotEmpty
              ? p.extension(file.name)
              : _extensionForMime(file.mimeType));
      final target = p.join(dir.path, '$messageId-$index$extension');
      try {
        await dir.create(recursive: true);
        final bytes = await file.readBytes();
        if (bytes == null) continue; // source vanished between pick and send
        // Two independent caps: images ride base64-inline in the request, every
        // other file just stays on disk and is referenced by path.
        final cap = file.kind == AttachmentKind.image
            ? config.maxAttachmentBytes
            : config.maxFileAttachmentBytes;
        if (cap > 0 && bytes.length > cap) continue;
        await File(target).writeAsBytes(bytes, flush: true);
        stored.add(file.copyWith(path: target));
      } catch (_) {
        // A single unreadable file must not sink the whole message; skip it.
        continue;
      }
    }
    return stored;
  }

  /// The canonical absolute path of [file] when it already sits inside this
  /// session's sandbox, else `null`.
  String? _sandboxPath(MessageAttachment file) {
    final source = file.path;
    if (source == null || source.isEmpty) return null;
    final root = p.canonicalize(session.sandbox);
    final absolute = p.canonicalize(source);
    if (absolute == root || !p.isWithin(root, absolute)) return null;
    return absolute;
  }

  static String _extensionForMime(String mimeType) => switch (mimeType) {
        'image/png' => '.png',
        'image/jpeg' => '.jpg',
        'image/webp' => '.webp',
        'image/gif' => '.gif',
        'image/bmp' => '.bmp',
        _ => '.bin',
      };

  String _shortId() =>
      DateTime.now().microsecondsSinceEpoch.toRadixString(36) +
      (DateTime.now().microsecond % 1000).toString();
}
