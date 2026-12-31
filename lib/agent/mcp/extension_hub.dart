/// 扩展应用的运行时：**连接管理 + 把扩展工具注册成 Agent 工具**。
///
/// 这一层是"密钥只活在内存与子进程 env 里"的执行点，四条硬规则都在此落地：
/// * 解析不到必需槽位 ⇒ **不注入工具**（宁可不给模型），调用侧再兜一道硬失败；
/// * 发给模型的 schema 去掉鉴权字段、arguments 里的鉴权字段丢弃；
/// * server 回来的文本、错误信息、stderr 一律过 `redactSecrets` 才向上冒（I3）；
/// * 连接是 stdio 子进程（`mcp_dart`）⇒ 移动端直接标「本机不可用」，不尝试 spawn。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:llm_api/llm_api.dart' as llm;
import 'package:path/path.dart' as p;

import '../../core/python_runtime.dart';
import '../../data/extension_repository.dart';
import '../../models/extension_app.dart';
import '../../models/extension_http.dart';
import '../../models/extension_script.dart';
import '../../models/proxy_config.dart';
import 'extension_script_runner.dart';
import 'mcp_client.dart';

/// 一次扩展工具调用的记录（详情面板「最近调用」）。
class ExtensionCallRecord {
  ExtensionCallRecord({
    required this.at,
    required this.tool,
    required this.ok,
    required this.detail,
    required this.millis,
    required this.redacted,
  });

  final DateTime at;

  /// 人话名（`扩展名 · 工具名`）。
  final String tool;
  final bool ok;

  /// 已脱敏的一行摘要。
  final String detail;
  final int millis;

  /// 本次结果里被脱敏掉的处数（让用户看见"确实脱敏过"）。
  final int redacted;
}

/// 某个扩展的实时状态（列表徽标 + 详情状态条）。
class ExtensionLive {
  ExtensionLive(this.status);

  ExtensionStatus status = ExtensionStatus.disabled;
  String error = '';
  DateTime? connectedAt;
  int? pid;
  String serverName = '';

  bool get isConnected => connectedAt != null;

  void fail(String message) {
    status = ExtensionStatus.error;
    error = message;
    pid = null;
    connectedAt = null;
  }
}

/// 交给 `AgentEngine` 的一包扩展工具与其审批元数据。
class ExtensionToolBundle {
  final List<llm.LlmTool> tools = <llm.LlmTool>[];

  /// 模型侧工具名 → 未显式设置时该用的审批等级（P3：默认 2）。
  final Map<String, int> approvalDefaults = <String, int>{};

  /// 模型侧工具名 → 审批弹窗里给的原因。
  final Map<String, String> approvalNotes = <String, String>{};

  /// MCP 返回的图片（E3 图像通道）：工具 handler 写入，引擎在本次调用后取走并
  /// 挂成工具消息的附件（`_storeAttachments` 写进沙箱 `attachments/`）。
  final List<McpContent> _pendingImages = <McpContent>[];

  void addImages(Iterable<McpContent> images) {
    for (final image in images) {
      if (image.isImage && image.base64Data.trim().isNotEmpty) {
        _pendingImages.add(image);
      }
    }
  }

  /// 取走并清空当前待附加的图片（一次工具调用后立即取）。
  List<McpContent> takeImages() {
    if (_pendingImages.isEmpty) return const <McpContent>[];
    final out = List<McpContent>.of(_pendingImages);
    _pendingImages.clear();
    return out;
  }

  /// 脚本化接口（`preprocess` / `script`）运行脚本所需的 Python 运行时与 pip 配置。
  PythonRuntime? pythonRuntime;
  ProxyConfig? proxy;
  List<String> pipIndexes = const <String>[];
  List<String> pythonExtraPaths = const <String>[];
  String? pipCacheDir;

  bool get isEmpty => tools.isEmpty;
}

/// 同步工具清单的结果。
class ExtensionSyncResult {
  ExtensionSyncResult({required this.added, required this.gone, required this.total});

  final int added;
  final int gone;
  final int total;

  String get message => total == 0
      ? 'server 未上报任何工具（一期只支持 tools 通道）'
      : '共 $total 个工具：新增 $added、下线 $gone';
}

class _Connection {
  _Connection(this.session);

  final McpSession session;
  Timer? idle;

  bool get closed => session.isClosed;
}

/// 应用级单例：所有会话共享同一批扩展连接（每扩展一条，调用串行）。
class ExtensionHub extends ChangeNotifier {
  ExtensionHub({required this.repository, Map<String, String>? env})
      : env = env == null
            ? Map<String, String>.of(Platform.environment)
            : Map<String, String>.of(env);

  final ExtensionRepository repository;

  /// 系统环境变量。测试里可以塞假值（真机 Android/iOS 上基本是空表）。
  Map<String, String> env;

  List<ExtensionApp> apps = <ExtensionApp>[];
  Map<String, String> vault = <String, String>{};

  /// 定义有变更时回调（AppState 负责落盘）。
  Future<void> Function()? onDirty;

  final Map<String, ExtensionLive> _live = <String, ExtensionLive>{};
  final Map<String, _Connection> _conns = <String, _Connection>{};
  final Map<String, List<ExtensionCallRecord>> _calls =
      <String, List<ExtensionCallRecord>>{};

  /// 会话级**临时停用**（E3）：`会话 id → 模型侧工具名`。只在内存里，
  /// 不写全局配置、不写会话 XML，重启即清。
  final Map<String, Set<String>> _sessionDisabled = <String, Set<String>>{};

  static const int _callLogLimit = 12;

  /// stdio 需要 spawn 子进程 ⇒ Android / iOS 上不可用。
  static bool get supportsSubprocess => !Platform.isAndroid && !Platform.isIOS;

  /// **测试注入点**：给一个假 [McpSession] 就不必真的起进程。
  @visibleForTesting
  Future<McpSession> Function(ExtensionApp app, Map<String, String> values)?
      sessionFactory;

  // ------------------------------------------------------------- 装载

  Future<void> refresh() async {
    final store = await repository.load();
    apps = store.apps;
    vault = store.vault;
    for (final app in apps) {
      // 换定义时把旧连接作废：命令/参数可能已改。
      if (_conns.containsKey(app.id)) await disconnect(app);
      liveOf(app);
    }
    notifyListeners();
  }

  Future<void> saveVaultValue(String name, String value) async {
    vault[name] = value;
    await repository.saveVault(vault);
    notifyListeners();
  }

  Future<void> clearVaultValue(String name) async {
    vault.remove(name);
    await repository.clearVaultValue(name);
    notifyListeners();
  }

  /// 外部（AppState）改过定义后广播一次。
  void notifyChanged() => notifyListeners();

  // ------------------------------------------------------------- 状态

  ExtensionLive liveOf(ExtensionApp app) =>
      _live.putIfAbsent(app.id, () => ExtensionLive(statusFor(app)));

  ExtensionStatus statusFor(ExtensionApp app) {
    if (!app.enabled) return ExtensionStatus.disabled;
    if (!app.kind.isImplemented) return ExtensionStatus.unsupported;
    if (app.kind.needsSubprocess && !supportsSubprocess) {
      return ExtensionStatus.unsupported;
    }
    if (app.kind == ExtensionKind.mcpRemote && app.url.trim().isEmpty) {
      return ExtensionStatus.error;
    }
    if (app.kind == ExtensionKind.httpApi && !app.hasHttpEndpoint) {
      return ExtensionStatus.error;
    }
    if (!resolve(app).isUsable) return ExtensionStatus.missingSlots;
    final live = _live[app.id];
    if (live == null) return ExtensionStatus.ready;
    switch (live.status) {
      case ExtensionStatus.running:
        return live.isConnected && !_connClosed(app)
            ? ExtensionStatus.running
            : ExtensionStatus.ready;
      case ExtensionStatus.connecting:
        return ExtensionStatus.connecting;
      case ExtensionStatus.error:
        return ExtensionStatus.error;
      default:
        return ExtensionStatus.ready;
    }
  }

  bool _connClosed(ExtensionApp app) => _conns[app.id]?.closed ?? true;

  void _setStatus(ExtensionApp app, ExtensionStatus status, {String error = ''}) {
    final live = liveOf(app);
    live.status = status;
    live.error = error;
    if (status != ExtensionStatus.running) live.pid = null;
    notifyListeners();
  }

  /// 一个扩展的槽位解析结果（值只在内存里，别写盘别打日志）。
  SlotResolution resolve(ExtensionApp app) =>
      resolveSlots(app: app, vault: vault, env: env);

  /// 可被会话使用的扩展（已启用、类型可用、槽位齐）。
  List<ExtensionApp> get usableApps => apps.where(isUsable).toList();

  bool isUsable(ExtensionApp app) {
    if (!app.enabled || !app.kind.isImplemented) return false;
    if (app.kind.needsSubprocess && !supportsSubprocess) return false;
    if (app.kind == ExtensionKind.mcpRemote && app.url.trim().isEmpty) return false;
    if (app.kind == ExtensionKind.httpApi && !app.hasHttpEndpoint) return false;
    return resolve(app).isUsable;
  }

  /// 会话级临时停用（不写全局配置）：[model] 是模型侧工具名。
  void setSessionToolDisabled(String sessionId, String model, bool disabled) {
    if (sessionId.isEmpty || model.isEmpty) return;
    final set = _sessionDisabled.putIfAbsent(sessionId, () => <String>{});
    if (disabled) {
      set.add(model);
    } else {
      set.remove(model);
      if (set.isEmpty) _sessionDisabled.remove(sessionId);
    }
    notifyListeners();
  }

  bool isSessionToolDisabled(String sessionId, String model) =>
      _sessionDisabled[sessionId]?.contains(model) ?? false;

  /// 该会话里被临时停用的工具集合（UI 渲染开关用）。
  Set<String> sessionDisabledTools(String sessionId) =>
      Set<String>.unmodifiable(_sessionDisabled[sessionId] ?? const <String>{});

  /// 会话级停用的工具数（徽标提示用）。
  int sessionDisabledCount(String sessionId) => _sessionDisabled[sessionId]?.length ?? 0;

  List<ExtensionCallRecord> callsOf(ExtensionApp app) =>
      _calls[app.id] ?? const <ExtensionCallRecord>[];

  // ------------------------------------------------------------- 连接

  /// 拿到（必要时新建）某个扩展的会话。连不上就抛 [McpException]，
  /// 文案已翻成人话并带上 stderr 尾部（**未脱敏**，展示前调用方负责）。
  Future<McpSession> sessionFor(ExtensionApp app, {required String sandbox}) async {
    final existing = _conns[app.id];
    if (existing != null && !existing.closed) {
      _armIdle(app, existing);
      return existing.session;
    }
    if (existing != null) _conns.remove(app.id);

    if (!app.kind.isImplemented) {
      throw McpException('${app.kind.label} 类型尚未接通');
    }
    if (app.kind == ExtensionKind.httpApi) {
      throw McpException('HTTP API 封装不使用长连接：每次工具调用就是一次 HTTP 请求');
    }
    if (app.kind.needsSubprocess && !supportsSubprocess) {
      throw McpException('本机进程类型需要桌面操作系统（移动端请用远程或 HTTP 封装类型）');
    }
    final resolution = resolve(app);
    if (!resolution.isUsable) {
      final missing = ExtensionVarMissing(resolution.missing);
      liveOf(app).fail(missing.messageFor(app.name));
      notifyListeners();
      throw McpException(missing.messageFor(app.name));
    }
    if (app.kind == ExtensionKind.mcpRemote) {
      final rawUrl = app.url.trim();
      if (rawUrl.isEmpty) {
        liveOf(app).fail('未填写服务地址（URL）');
        notifyListeners();
        throw McpException('扩展「${app.name}」未填写服务地址（URL）');
      }
    }
    final executable = app.executable.trim();
    if (app.kind == ExtensionKind.mcpStdio && executable.isEmpty) {
      liveOf(app).fail('未填写可执行文件');
      notifyListeners();
      throw McpException('扩展「${app.name}」未填写可执行文件');
    }

    _setStatus(app, ExtensionStatus.connecting);
    final args = <String>[
      for (final arg in app.args) applyVarTemplate(arg, resolution.values).trim(),
    ]..removeWhere((arg) => arg.isEmpty);
    McpSession session;
    try {
      final factory = sessionFactory;
      if (factory != null) {
        session = await factory(app, resolution.values);
      } else if (app.kind == ExtensionKind.mcpRemote) {
        final url = applyVarTemplate(app.url.trim(), resolution.values).trim();
        final headers = resolveHttpHeaders(app, resolution.values);
        session = await openRemoteSession(
          url: url,
          headers: headers,
          requestTimeout: Duration(seconds: app.connectTimeoutSeconds),
        );
      } else {
        session = await openStdioSession(
          executable: applyVarTemplate(executable, resolution.values).trim(),
          arguments: args,
          environment: _childEnvironment(app, resolution),
          workingDirectory: await _workingDirectory(app, resolution, sandbox),
          requestTimeout: Duration(seconds: app.connectTimeoutSeconds),
        );
      }
    } on Object catch (error) {
      final message = _friendlyFailure(app, error);
      liveOf(app).fail(message);
      notifyListeners();
      throw error is McpException ? McpException(message) : McpException(message);
    }
    final connection = _Connection(session);
    _conns[app.id] = connection;
    _armIdle(app, connection);
    final live = liveOf(app);
    live.status = ExtensionStatus.running;
    live.error = '';
    live.connectedAt = DateTime.now();
    live.pid = session.pid;
    live.serverName = session.serverName;
    notifyListeners();
    return session;
  }

  /// 断连（保留定义与工具清单）。
  Future<void> disconnect(ExtensionApp app) async {
    final connection = _conns.remove(app.id);
    connection?.idle?.cancel();
    await connection?.session.close();
    final live = _live[app.id];
    if (live != null) {
      live.connectedAt = null;
      live.pid = null;
      live.serverName = '';
      if (live.status == ExtensionStatus.running) live.status = statusFor(app);
    }
    notifyListeners();
  }

  Future<void> shutdownAll() async {
    for (final id in _conns.keys.toList()) {
      final match = apps.where((app) => app.id == id).toList();
      if (match.isEmpty) {
        final connection = _conns.remove(id);
        connection?.idle?.cancel();
        await connection?.session.close();
        continue;
      }
      await disconnect(match.first);
    }
  }

  /// 详情页第「同步工具清单」：跑一次 `tools/list` 并合并。
  ///
  /// HTTP API 封装的接口由用户在编辑器里声明，没有 server 侧清单 ⇒ 直接返回。
  Future<ExtensionSyncResult> syncTools(ExtensionApp app, {String sandbox = ''}) async {
    if (app.kind == ExtensionKind.httpApi) {
      return ExtensionSyncResult(
        added: 0,
        gone: 0,
        total: app.tools.where((tool) => !tool.gone && tool.isHttpEndpoint).length,
      );
    }
    final session = await sessionFor(app, sandbox: sandbox);
    final listed = await session.listTools();
    final secrets = _secretsOf(app, resolve(app));
    var added = 0;
    var gone = 0;
    final byName = <String, ExtensionToolState>{
      for (final tool in app.tools) tool.name: tool,
    };
    final next = <ExtensionToolState>[];
    for (final item in listed) {
      final name = (item['name'] ?? '').toString();
      if (name.isEmpty) continue;
      final serverDescription = (item['description'] ?? '').toString().trim();
      var state = byName.remove(name);
      if (state == null) {
        state = ExtensionToolState(name: name);
        added++;
      }
      state.gone = false;
      // 用户改过的说明不被 server 覆盖（否则改一次同步就丢）。
      if (!state.custom && state.description != serverDescription) {
        state.description = serverDescription;
      }
      state.inputSchema = toolInputSchema(item);
      // I1：server 描述里回显了已知密钥 ⇒ 入库前先脱敏。
      state.description = redactSecrets(state.description, secrets);
      final schema = stripSecretFields(state.inputSchema);
      state.strippedFields = schema.removed;
      next.add(state);
    }
    // 服务端不再上报的：标 gone（**保留条目**，历史会话的 toolName 要能对上）。
    for (final leftover in byName.values) {
      if (!leftover.gone) gone++;
      leftover.gone = true;
      next.add(leftover);
    }
    app.tools = next;
    await _persist();
    notifyListeners();
    return ExtensionSyncResult(added: added, gone: gone, total: listed.length);
  }

  // ------------------------------------------------------------- 注册

  /// A GET/HEAD may still have server-side effects, so normal per-call
  /// approval is required. This only classifies which configured HTTP tools
  /// can run without allowing the host to write into the work directory.
  bool isReadOnlyHttpTool(ExtensionApp app, ExtensionToolState tool) =>
      app.kind == ExtensionKind.httpApi &&
      (app.url.trim().isNotEmpty || tool.urlTemplate.trim().isNotEmpty) &&
      tool.execMode == kExtExecHttp &&
      const {'GET', 'HEAD'}.contains(tool.httpMethod.trim().toUpperCase()) &&
      tool.bodyTemplate.trim().isEmpty &&
      !tool.params.any((param) => param.isBody);

  // Keep the definition, not credentials, as the in-memory registration
  // snapshot. Usage counters are mutable receipts, not part of a grant.
  static String _registrationSignature(ExtensionApp app) {
    final definition = app.toJson();
    definition['tools'] = [
      for (final tool in app.tools) (tool.toJson()..remove('calls')),
    ];
    return jsonEncode(definition);
  }

  /// 为一次会话构建扩展工具（`session.tools` 是唯一裁剪依据）。
  ///
  /// 缺密钥 / 配置不全 / 移动端跑不了子进程 ⇒ **一个工具都不注入**：
  /// 给了模型也必挂，还白占上下文。原因在扩展详情页显示。
  ///
  /// [sessionId] 用于**会话级临时停用**（E3，只在本进程内存里生效）。
  ExtensionToolBundle buildTools({
    required Iterable<String> sessionTools,
    required String sandbox,
    String? sessionId,
    bool allowFileWrites = true,
    PythonRuntime? pythonRuntime,
    ProxyConfig? proxy,
    List<String> pipIndexes = const <String>[],
    List<String> pythonExtraPaths = const <String>[],
    String? pipCacheDir,
  }) {
    final bundle = ExtensionToolBundle()
      ..pythonRuntime = pythonRuntime
      ..proxy = proxy
      ..pipIndexes = pipIndexes
      ..pythonExtraPaths = pythonExtraPaths
      ..pipCacheDir = pipCacheDir;
    final wanted = sessionTools.toSet();
    for (final app in apps) {
      if (!isUsable(app)) continue;
      for (final tool in app.tools) {
        if (!tool.enabled || tool.gone) continue;
        if (!allowFileWrites && !isReadOnlyHttpTool(app, tool)) continue;
        final model = app.modelToolName(tool.name);
        if (!wanted.contains(model)) continue;
        if (sessionId != null && isSessionToolDisabled(sessionId, model)) continue;
        bundle.tools.add(_makeTool(app, tool, model, sandbox, bundle,
          sessionId: sessionId, allowFileWrites: allowFileWrites));
        // A6：脚本化接口与普通接口一样，跟随工具审批等级（tool.approvalLevel ?? 扩展默认）。
        bundle.approvalDefaults[model] = tool.approvalLevel ?? app.approvalDefault;
        bundle.approvalNotes[model] = '来自扩展「${app.name}」（${app.kind.label}）· '
            '${app.kind.isHttpApi && !tool.isScripted ? "HTTP ${tool.httpMethod}。${allowFileWrites ? '返回的文件可能保存到会话目录 downloads/。' : '只返回文本；禁止文件和自动图片下载。'}" : ""}'
            '该调用会访问外部服务。鉴权由宿主注入：'
            '密钥不在参数里、不进会话记录、也不发给模型。'
            '${app.kind == ExtensionKind.httpApi && tool.isScripted ? '该工具会运行本地 Python 脚本（脚本可读写会话沙箱）。' : ''}';
      }
    }
    return bundle;
  }

  llm.LlmTool _makeTool(
    ExtensionApp app,
    ExtensionToolState tool,
    String model,
    String sandbox,
    ExtensionToolBundle bundle, {
    required String? sessionId,
    required bool allowFileWrites,
  }) {
    final signature = _registrationSignature(app);
    bool unchanged() => apps.any((candidate) => identical(candidate, app)) &&
        app.tools.any((candidate) => identical(candidate, tool)) &&
        app.enabled && tool.enabled && !tool.gone &&
        app.modelToolName(tool.name) == model &&
        (sessionId == null || !isSessionToolDisabled(sessionId, model)) &&
        (allowFileWrites || isReadOnlyHttpTool(app, tool)) &&
        _registrationSignature(app) == signature;
    const invalidRegistration = '调用失败：扩展工具定义或授权已改变，请刷新能力后重试。';
    final rawSchema = effectiveToolSchema(app, tool);
    final stripped = stripSecretFields(rawSchema);
    // 说明与「查看发给 Agent 的说明」弹窗共用同一个纯函数（模型看到的就是它）。
    return llm.FunctionTool(
      name: model,
      // I1：说明文本本身也过一次脱敏（防历史存档里存着没脱敏的旧文本）。
      description: redactSecrets(
        extensionToolModelDescription(app, tool),
        _secretsOf(app, resolve(app)),
      ),
      parameters: stripped.schema,
      handler: (arguments) async {
        if (!unchanged()) return invalidRegistration;
        final current = resolve(app);
        final secrets = _secretsOf(app, current);
        if (!current.isUsable) {
          // I7 + 硬失败：不用空值继续请求。
          return ExtensionVarMissing(current.missing).messageFor(app.name);
        }
        if (!isUsable(app)) return invalidRegistration;
        // Recheck after asynchronous setup, before invoking an existing MCP
        // connection or starting a script. Do not reuse cleared/changed slots.
        bool stillCurrent() {
          if (!unchanged() || !isUsable(app)) return false;
          return mapEquals(current.values, resolve(app).values);
        }
        final dropped = dropSecretArguments(arguments);
        final started = DateTime.now();
        if (app.kind == ExtensionKind.httpApi) {
          if (tool.isScripted) {
            return _callHttpScript(
              app: app,
              tool: tool,
              arguments: dropped,
              resolution: current,
              secrets: secrets,
              started: started,
              sandbox: sandbox,
              bundle: bundle,
              stillCurrent: stillCurrent,
            );
          }
          return _callHttp(
            app: app,
            tool: tool,
            arguments: dropped,
            resolution: current,
            secrets: secrets,
            started: started,
            sandbox: sandbox,
            bundle: bundle,
            allowFileWrites: allowFileWrites,
          );
        }
        try {
          final session = await sessionFor(app, sandbox: sandbox);
          if (!stillCurrent()) return invalidRegistration;
          final outcome = await session.callTool(
            tool.name,
            dropped,
            timeout: Duration(seconds: app.callTimeoutSeconds),
          );
          // E3 图像通道：图片进 bundle 的 outbox（引擎挂成工具消息附件），
          // 文本里只留一行说明，不再把 base64 塞进上下文。
          final images = <McpContent>[
            for (final content in outcome.contents)
              if (content.isImage && content.base64Data.trim().isNotEmpty) content,
          ];
          if (images.isNotEmpty) bundle.addImages(images);
          final raw = flattenToolText(outcome, inlineImages: false);
          final imageNote = images.isEmpty
              ? ''
              : '\n[图片内容 ${images.map((c) => c.mimeType.isEmpty ? 'image/png' : c.mimeType).join(' / ')}'
                  '：已作为图像附件附带 ${images.length} 张]';
          final text = redactSecrets('$raw$imageNote', secrets);
          tool.calls += 1;
          _record(
            app,
            '${app.name} · ${tool.name}',
            !outcome.isError,
            text,
            started,
            _countRedactions(raw, text, secrets),
            secrets,
          );
          await _persist();
          return outcome.isError ? '调用失败：$text' : text;
        } on McpException catch (error) {
          final message = redactSecrets(error.display, secrets);
          _record(app, '${app.name} · ${tool.name}', false, message, started, 0, secrets);
          return '扩展「${app.name}」调用失败：$message';
        } catch (error) {
          final message = redactSecrets('$error', secrets);
          _record(app, '${app.name} · ${tool.name}', false, message, started, 0, secrets);
          return '扩展「${app.name}」调用失败：$message';
        }
      },
    );
  }

  /// HTTP API 封装的一次调用：构建请求（纯逻辑校验 I6/参数）→ 发请求 → 脱敏入库。
  ///
  /// 响应是**二进制**（xlsx / png / pdf …，如导出答卷、生成海报）时不硬解成文本，
  /// 直接存进会话沙箱的 `downloads/` 并回相对路径（模型可用 read_file/attach_image 等）。
  Future<String> _callHttp({
    required ExtensionApp app,
    required ExtensionToolState tool,
    required Map<String, Object?> arguments,
    required SlotResolution resolution,
    required Map<String, String> secrets,
    required DateTime started,
    required String sandbox,
    required ExtensionToolBundle bundle,
    bool allowFileWrites = true,
  }) async {
    final client = http.Client();
    try {
      final spec = buildHttpRequestSpec(
        app: app,
        tool: tool,
        arguments: arguments,
        values: resolution.values,
      );
      if (!allowFileWrites &&
          (!const {'GET', 'HEAD'}.contains(spec.method) || spec.body != null)) {
        throw HttpApiException('当前只读授权仅允许无请求体的 GET/HEAD');
      }
      final request = http.Request(spec.method, spec.uri);
      // The configured endpoint was the one approved. Do not follow a
      // redirect to another endpoint under a restricted authorization.
      if (!allowFileWrites) request.followRedirects = false;
      request.headers.addAll(spec.headers);
      if (spec.body != null) {
        request.headers.putIfAbsent('Content-Type', () => 'application/json; charset=utf-8');
        request.body = jsonEncode(spec.body);
      }
      final streamed = await client
          .send(request)
          .timeout(Duration(seconds: app.callTimeoutSeconds));
      final response = await http.Response.fromStream(streamed);
      final ok = response.statusCode >= 200 && response.statusCode < 300;
      final contentType = response.headers['content-type'] ?? '';
      if (ok && _isBinaryContentType(contentType) && response.bodyBytes.isNotEmpty) {
        if (!allowFileWrites) {
          const message = '调用失败：只读任务不允许保存二进制响应。';
          tool.calls += 1;
          _record(app, '${app.name} · ${tool.name}', false, message, started, 0, secrets);
          await _persist();
          return message;
        }
        final saved = await _saveBinaryResponse(
          sandbox: sandbox,
          toolName: tool.name,
          contentType: contentType,
          bytes: response.bodyBytes,
        );
        tool.calls += 1;
        final summary = saved == null
            ? 'HTTP ${response.statusCode} · 二进制响应 ${response.bodyBytes.length} 字节（保存失败）'
            : 'HTTP ${response.statusCode} · 已保存 $saved（${response.bodyBytes.length} 字节）';
        _record(app, '${app.name} · ${tool.name}', saved != null, summary, started, 0, secrets);
        await _persist();
        return saved == null
            ? '扩展「${app.name}」调用失败：二进制响应保存失败'
            : '[已保存二进制响应 $contentType：$saved（${response.bodyBytes.length} 字节）]';
      }
      final raw = utf8.decode(response.bodyBytes, allowMalformed: true);
      // JSON 响应里的图片结果（生图接口的 URL / base64）：宿主直接下载进沙箱
      // `downloads/`，并放进图像附件通道（引擎挂到工具消息上）。
      final imageNote = ok && allowFileWrites
          ? await _downloadResponseImages(
              app: app,
              tool: tool,
              responseText: raw,
              sandbox: sandbox,
              client: client,
              bundle: bundle,
              secrets: secrets,
            )
          : '';
      final combined = imageNote.isEmpty ? raw : '$imageNote\n$raw';
      final text = redactSecrets(combined, secrets);
      tool.calls += 1;
      _record(
        app,
        '${app.name} · ${tool.name}',
        ok,
        'HTTP ${response.statusCode} · ${spec.method} ${spec.uri.host}${spec.uri.path}\n$text',
        started,
        _countRedactions(raw, text, secrets),
        secrets,
      );
      await _persist();
      final trimmed = text.length > 20000 ? '${text.substring(0, 20000)}\n…[已截断]' : text;
      return ok ? trimmed : '调用失败（HTTP ${response.statusCode}）：$trimmed';
    } on ExtensionVarMissing catch (error) {
      final message = error.messageFor(app.name);
      _record(app, '${app.name} · ${tool.name}', false, message, started, 0, secrets);
      return message;
    } on HttpApiException catch (error) {
      final message = redactSecrets(error.message, secrets);
      _record(app, '${app.name} · ${tool.name}', false, message, started, 0, secrets);
      return '扩展「${app.name}」调用失败：$message';
    } on TimeoutException {
      final message = '等待接口响应超时（${app.callTimeoutSeconds}s）';
      _record(app, '${app.name} · ${tool.name}', false, message, started, 0, secrets);
      return '扩展「${app.name}」调用失败：$message';
    } catch (error) {
      final message = redactSecrets('$error', secrets);
      _record(app, '${app.name} · ${tool.name}', false, message, started, 0, secrets);
      return '扩展「${app.name}」调用失败：$message';
    } finally {
      client.close();
    }
  }

  /// 脚本化 HTTP 接口（A1–A6）：`preprocess` 脚本只变换参数（宿主仍按
  /// `buildHttpRequestSpec` 校验 + allowlist + 发请求）；`script` 脚本自己完成调用
  /// （可多步 / 轮询）。密钥只经环境变量注入、输出一律脱敏；审批等级跟随工具配置。
  Future<String> _callHttpScript({
    required ExtensionApp app,
    required ExtensionToolState tool,
    required Map<String, Object?> arguments,
    required SlotResolution resolution,
    required Map<String, String> secrets,
    required DateTime started,
    required String sandbox,
    required ExtensionToolBundle bundle,
    required bool Function() stillCurrent,
  }) async {
    final label = '${app.name} · ${tool.name}';
    final runtime = bundle.pythonRuntime;
    if (runtime == null) {
      const message = '未检测到可用的 Python 3 解释器，无法执行脚本化接口（内置 Python 仅桌面端提供）';
      _record(app, label, false, message, started, 0, secrets);
      return '扩展「${app.name}」调用失败：$message';
    }
    try {
      final libDir = await repository.ensureScriptLib();
      final scriptName = extensionToolScriptFileName(tool);
      final source = await repository.readScript(app.id, scriptName);
      if (source == null || source.trim().isEmpty) {
        final message = '找不到脚本文件 extensions/scripts/${app.id}/$scriptName'
            '（请在扩展编辑器里填写并保存脚本）';
        _record(app, label, false, message, started, 0, secrets);
        return '扩展「${app.name}」调用失败：$message';
      }
      final env = runtime.childEnvironment(
        proxy: bundle.proxy,
        pipIndexes: bundle.pipIndexes,
        extraPaths: <String>[libDir, ...bundle.pythonExtraPaths],
        pipCacheDir: bundle.pipCacheDir,
      )..addAll(extensionScriptEnvVars(
          app: app,
          tool: tool,
          resolution: resolution,
          sandbox: sandbox,
        ));
      if (!stillCurrent()) return '调用失败：扩展工具定义或授权已改变，请刷新能力后重试。';
      final run = await runExtensionScript(
        python: runtime,
        scriptSource: source,
        args: arguments,
        environment: env,
        workingDirectory: sandbox,
        timeout: Duration(seconds: app.callTimeoutSeconds),
      );
      if (run.timedOut) {
        final message = '脚本执行超时（${app.callTimeoutSeconds}s）';
        _record(app, label, false, message, started, 0, secrets);
        return '扩展「${app.name}」脚本执行失败：$message';
      }
      if (run.startError.isNotEmpty) {
        final message = redactSecrets(run.startError, secrets);
        _record(app, label, false, message, started, 0, secrets);
        return '扩展「${app.name}」脚本执行失败：$message';
      }
      if (run.exitCode != 0) {
        final tail = _clipScriptOutput(
          run.stderr.trim().isNotEmpty ? run.stderr : run.stdout,
        );
        final raw = '脚本退出码 ${run.exitCode}${tail.isEmpty ? '' : '：$tail'}';
        final message = redactSecrets(raw, secrets);
        _record(app, label, false, message, started, _countRedactions(raw, message, secrets), secrets);
        return '扩展「${app.name}」脚本执行失败：$message';
      }
      if (tool.execMode == kExtExecPreprocess) {
        final Map<String, Object?> mapped;
        try {
          mapped = parsePreprocessScriptOutput(run.stdout);
        } catch (error) {
          final message = redactSecrets('$error', secrets);
          _record(app, label, false, message, started, 0, secrets);
          return '扩展「${app.name}」调用失败：$message';
        }
        // A2：预处理后的参数沿用同一套校验 / allowlist / 请求构建（宿主发请求）。
        if (!stillCurrent()) return '调用失败：扩展工具定义或授权已改变，请刷新能力后重试。';
        return await _callHttp(
          app: app,
          tool: tool,
          arguments: mapped,
          resolution: resolution,
          secrets: secrets,
          started: started,
          sandbox: sandbox,
          bundle: bundle,
        );
      }
      // script 直调：解析协议输出（text / images / files）。
      final out = parseScriptToolOutput(run.stdout);
      final images = <McpContent>[];
      for (final image in out.images) {
        images.add(McpContent(
          kind: 'image',
          mimeType: image.mimeType,
          base64Data: image.base64Data,
        ));
      }
      if (images.isNotEmpty) bundle.addImages(images);
      final savedFiles = <String>[];
      final fileFailures = <String>[];
      for (final file in out.files) {
        try {
          final bytes = base64Decode(file.base64Data.replaceAll(RegExp(r'\s+'), ''));
          final saved = await _saveScriptFile(
            sandbox: sandbox,
            name: file.name,
            bytes: bytes,
          );
          if (saved == null) {
            fileFailures.add('${file.name}（保存失败）');
          } else {
            savedFiles.add('- $saved（${bytes.length} 字节）');
          }
        } catch (error) {
          fileFailures.add('${file.name}（${redactSecrets('$error', secrets)}）');
        }
      }
      final buffer = StringBuffer();
      if (out.text.trim().isNotEmpty) buffer.writeln(out.text.trim());
      if (images.isNotEmpty) buffer.writeln('[图片 ${images.length} 张：已作为图像附件附带]');
      if (savedFiles.isNotEmpty) {
        buffer.writeln('[已保存文件 ${savedFiles.length} 个]');
        for (final line in savedFiles) {
          buffer.writeln(line);
        }
      }
      if (fileFailures.isNotEmpty) {
        buffer.writeln('[文件保存失败 ${fileFailures.length} 个：${fileFailures.join('；')}]');
      }
      if (buffer.isEmpty) buffer.writeln('（脚本没有返回内容）');
      final raw = buffer.toString().trim();
      final text = redactSecrets(raw, secrets);
      tool.calls += 1;
      _record(
        app,
        label,
        true,
        '${tool.execMode} 脚本 · ${tool.name}\n$text',
        started,
        _countRedactions(raw, text, secrets),
        secrets,
      );
      await _persist();
      final trimmed = text.length > 20000 ? '${text.substring(0, 20000)}\n…[已截断]' : text;
      return trimmed;
    } on ExtensionVarMissing catch (error) {
      final message = error.messageFor(app.name);
      _record(app, label, false, message, started, 0, secrets);
      return message;
    } catch (error) {
      final message = redactSecrets('$error', secrets);
      _record(app, label, false, message, started, 0, secrets);
      return '扩展「${app.name}」脚本执行失败：$message';
    }
  }

  static String _clipScriptOutput(String text, [int max = 600]) {
    final single = text.trim();
    if (single.isEmpty) return '';
    return single.length <= max ? single : '${single.substring(0, max)}…';
  }

  Future<Directory> _downloadDirectory(String sandbox) async {
    final root = await Directory(sandbox).resolveSymbolicLinks();
    final dir = Directory(p.join(root, 'downloads'));
    await dir.create();
    if (await dir.resolveSymbolicLinks() != dir.path) {
      throw const FileSystemException('下载目录不能指向项目外部');
    }
    return dir;
  }

  /// 把脚本输出的文件（base64 已解）存进 `<sandbox>/downloads/`，返回相对路径。
  Future<String?> _saveScriptFile({
    required String sandbox,
    required String name,
    required List<int> bytes,
  }) async {
    try {
      final dir = await _downloadDirectory(sandbox);
      final base = p.basename(name.trim().replaceAll('\\', '/'));
      final clean = base
          .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_')
          .replaceAll(RegExp(r'^\.+'), '');
      final safe = clean.isEmpty ? 'file.bin' : clean;
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final file = File(p.join(dir.path, '$stamp-$safe'));
      await file.create(exclusive: true);
      await file.writeAsBytes(bytes, flush: true);
      return 'downloads/${p.basename(file.path)}';
    } catch (_) {
      return null;
    }
  }

  /// 是不是「不该当文本读」的响应类型（xlsx / png / pdf / octet-stream …）。
  ///
  /// 文本类判据用**精确/后缀**匹配：Office 的 MIME 里带 `openxmlformats`（含 `xml`
  /// 子串），用 `contains('xml')` 会把 xlsx 误判成文本。
  static bool _isBinaryContentType(String contentType) {
    final type = contentType.toLowerCase().split(';').first.trim();
    if (type.isEmpty) return false;
    if (type.startsWith('text/')) return false;
    if (type == 'application/json' || type.endsWith('+json')) return false;
    if (type == 'application/xml' || type.endsWith('+xml')) return false;
    if (type == 'application/javascript') return false;
    if (type == 'application/x-www-form-urlencoded') return false;
    return true;
  }

  static String _extensionForContentType(String contentType) {
    final type = contentType.toLowerCase().split(';').first.trim();
    if (type.contains('spreadsheetml') || type.contains('excel') || type.contains('ms-excel')) {
      return 'xlsx';
    }
    if (type.contains('wordprocessingml')) return 'docx';
    if (type.contains('presentationml')) return 'pptx';
    if (type == 'image/png') return 'png';
    if (type == 'image/jpeg' || type == 'image/jpg') return 'jpg';
    if (type == 'image/webp') return 'webp';
    if (type == 'image/gif') return 'gif';
    if (type == 'image/bmp') return 'bmp';
    if (type == 'image/avif') return 'avif';
    if (type == 'image/svg+xml') return 'svg';
    if (type == 'application/pdf') return 'pdf';
    if (type.contains('zip')) return 'zip';
    if (type.contains('csv')) return 'csv';
    return 'bin';
  }

  /// 响应 JSON 里的图片结果：URL / data URI / base64 → 下载到 `downloads/` +
  /// 放进 [ExtensionToolBundle] 的图像 outbox。返回给模型的一行摘要（无图返回空串）。
  Future<String> _downloadResponseImages({
    required ExtensionApp app,
    required ExtensionToolState tool,
    required String responseText,
    required String sandbox,
    required http.Client client,
    required ExtensionToolBundle bundle,
    required Map<String, String> secrets,
  }) async {
    final refs = extractHttpImageRefs(responseText, paths: tool.imageResultPaths);
    if (refs.isEmpty) return '';
    final saved = <String>[];
    final failures = <String>[];
    var seq = 0;
    for (final ref in refs) {
      seq++;
      final sourceLabel = ref.isBase64
          ? 'base64'
          : (Uri.tryParse(ref.value)?.host ?? 'URL');
      try {
        List<int>? bytes;
        var mime = ref.mimeType;
        if (ref.isBase64) {
          bytes = base64Decode(ref.value);
        } else {
          final uri = Uri.tryParse(ref.value);
          if (uri == null || !_isAllowedImageUrl(app, uri)) {
            failures.add('${_clipForNote(ref.value)}（主机不允许或地址无效）');
            continue;
          }
          final resp = await client
              .get(uri)
              .timeout(Duration(seconds: app.callTimeoutSeconds));
          if (resp.statusCode < 200 || resp.statusCode >= 300) {
            failures.add('${_clipForNote(ref.value)}（HTTP ${resp.statusCode}）');
            continue;
          }
          bytes = resp.bodyBytes;
          final contentType = (resp.headers['content-type'] ?? '').split(';').first.trim();
          if (contentType.isNotEmpty) mime = contentType;
        }
        if (bytes.isEmpty) {
          failures.add('${_clipForNote(ref.value)}（空内容）');
          continue;
        }
        mime = _normalizeImageMime(mime, bytes, ref.isBase64 ? '' : ref.value);
        if (mime.isEmpty) {
          failures.add('${_clipForNote(ref.value)}（不是图片）');
          continue;
        }
        final rel = await _saveBinaryResponse(
          sandbox: sandbox,
          toolName: '${tool.name}-image',
          contentType: mime,
          bytes: bytes,
          seq: seq,
        );
        if (rel == null) {
          failures.add('${_clipForNote(ref.value)}（保存失败）');
          continue;
        }
        saved.add('- $rel（$mime，${bytes.length} 字节，来源 $sourceLabel）');
        bundle.addImages(<McpContent>[
          McpContent(
            kind: 'image',
            mimeType: mime,
            base64Data: base64Encode(bytes),
          ),
        ]);
      } catch (error) {
        failures.add(
          '${_clipForNote(ref.isBase64 ? 'base64 图片' : ref.value)}'
          '（${redactSecrets('$error', secrets)}）',
        );
      }
    }
    if (saved.isEmpty && failures.isEmpty) return '';
    final buffer = StringBuffer();
    if (saved.isNotEmpty) {
      buffer.writeln('[图片结果已下载 ${saved.length} 张（已作为图像附件附带）]');
      for (final line in saved) {
        buffer.writeln(line);
      }
    }
    if (failures.isNotEmpty) {
      buffer.writeln('[图片下载失败 ${failures.length} 张：${failures.join('；')}]');
    }
    return buffer.toString().trim();
  }

  static String _clipForNote(String value) {
    final text = value.trim();
    return text.length <= 100 ? text : '${text.substring(0, 100)}…';
  }

  /// 图片下载只允许 http/https；允许 allowlist 内主机（含本地测试服务器），
  /// 其余主机拒绝 loopback / 私网 / link-local（挡 SSRF）。
  static bool _isAllowedImageUrl(ExtensionApp app, Uri uri) {
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;
    if (httpHostAllowlist(app).contains(host)) return true;
    if (host == 'localhost' || host == '::1' || host.endsWith('.localhost')) return false;
    if (host.contains(':')) {
      if (host.startsWith('fc') || host.startsWith('fd') || host.startsWith('fe80')) {
        return false;
      }
      return true;
    }
    final parts = host.split('.');
    if (parts.length == 4) {
      final nums = <int>[];
      for (final part in parts) {
        final n = int.tryParse(part);
        if (n == null || n < 0 || n > 255) return true; // 不是 IPv4 字面量
        nums.add(n);
      }
      final a = nums[0];
      final b = nums[1];
      if (a == 0 || a == 10 || a == 127) return false;
      if (a == 169 && b == 254) return false;
      if (a == 192 && b == 168) return false;
      if (a == 172 && b >= 16 && b <= 31) return false;
    }
    return true;
  }

  static String _imageMimeFromMagic(List<int> bytes) {
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return 'image/jpeg';
    }
    if (bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      return 'image/gif';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    if (bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return 'image/bmp';
    }
    return '';
  }

  static String _normalizeImageMime(String mime, List<int> bytes, String url) {
    final magic = _imageMimeFromMagic(bytes);
    if (magic.isNotEmpty) return magic;
    final lowered = mime.trim().toLowerCase();
    if (lowered.startsWith('image/')) return lowered;
    const byExt = <String, String>{
      'png': 'image/png',
      'jpg': 'image/jpeg',
      'jpeg': 'image/jpeg',
      'webp': 'image/webp',
      'gif': 'image/gif',
      'bmp': 'image/bmp',
      'svg': 'image/svg+xml',
      'avif': 'image/avif',
    };
    final uri = Uri.tryParse(url);
    final path = uri?.path ?? '';
    final dot = path.lastIndexOf('.');
    if (dot < 0) return '';
    return byExt[path.substring(dot + 1).toLowerCase()] ?? '';
  }

  /// 把二进制响应存进 `<sandbox>/downloads/`，返回沙箱相对路径（失败返回 null）。
  Future<String?> _saveBinaryResponse({
    required String sandbox,
    required String toolName,
    required String contentType,
    required List<int> bytes,
    int seq = 0,
  }) async {
    try {
      final dir = await _downloadDirectory(sandbox);
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final safeName = toolName.replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
      final suffix = seq > 0 ? '-$seq' : '';
      final file = File(
        p.join(
          dir.path,
          '$safeName-$stamp$suffix.${_extensionForContentType(contentType)}',
        ),
      );
      await file.create(exclusive: true);
      await file.writeAsBytes(bytes, flush: true);
      return 'downloads/${p.basename(file.path)}';
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------------------- 自检

  Future<ExtensionLeakReport> selfCheck() async {
    final secrets = await repository.secretValues(env: env, apps: apps);
    return repository.scanLeaks(secrets);
  }

  @override
  void dispose() {
    for (final connection in _conns.values) {
      connection.idle?.cancel();
      unawaited(connection.session.close());
    }
    _conns.clear();
    super.dispose();
  }

  // ------------------------------------------------------------- 内部

  /// 参与脱敏的变量名：声明为密钥的 + 引用了但没登记的（宁可多脱敏，不可漏）。
  Map<String, String> _secretsOf(ExtensionApp app, SlotResolution resolution) {
    final names = <String>{
      for (final slot in app.slots)
        if (slot.isSecret) slot.name,
      ...app.varRefs.where((name) => app.slot(name) == null),
    };
    return resolution.secretsFor(names);
  }

  /// 子进程环境：**所有**解析出的槽位值都注入（现成 server 多半直接读自身 env），
  /// 再加上定义里显式声明的 `env` 行（模板值解析后覆盖）。
  Map<String, String> _childEnvironment(ExtensionApp app, SlotResolution resolution) {
    final out = <String, String>{};
    resolution.values.forEach((name, value) {
      if (RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) out[name] = value;
    });
    app.env.forEach((name, template) {
      final key = name.trim();
      if (key.isEmpty) return;
      try {
        out[key] = applyVarTemplate(template, resolution.values);
      } on ExtensionVarMissing catch (_) {
        // 模板引用了未解析的变量：跳过这行（调用前还有一道硬失败兜着）。
      }
    });
    return out;
  }

  Future<String> _workingDirectory(
    ExtensionApp app,
    SlotResolution resolution,
    String sandbox,
  ) async {
    // 空目录（没会话 sandbox、没声明）落到系统临时目录，避免子进程 cwd 无效。
    final declared = app.workingDirectory.trim();
    var target = declared.isEmpty ? sandbox : applyVarTemplate(declared, resolution.values);
    if (target.trim().isEmpty) target = Directory.systemTemp.path;
    try {
      await Directory(target).create(recursive: true);
    } catch (_) {
      // 建不出来就让子进程自己报错，别在这里吞掉真实原因。
    }
    return target;
  }

  void _armIdle(ExtensionApp app, _Connection connection) {
    connection.idle?.cancel();
    if (app.keepAlive || app.idleRecycleMinutes <= 0) return;
    connection.idle = Timer(Duration(minutes: app.idleRecycleMinutes), () {
      unawaited(disconnect(app));
    });
  }

  String _friendlyFailure(ExtensionApp app, Object error) {
    final secrets = _secretsOf(app, resolve(app));
    final base = error is McpException ? error.display : '$error';
    var message = redactSecrets(base, secrets);
    if (message.contains('No such file or directory') ||
        message.contains('cannot find the file') ||
        error is ProcessException) {
      message = '找不到可执行文件「${app.executable}」'
          '（未安装 node/npx？或在「端点与高级」里填完整路径）\n$message';
    }
    return message;
  }

  int _countRedactions(String raw, String redacted, Map<String, String> secrets) {
    if (raw == redacted) return 0;
    var count = 0;
    for (final entry in secrets.entries) {
      if (entry.value.trim().length < kExtRedactMinLength) continue;
      count += raw.split(entry.value).length - 1;
    }
    return count;
  }

  void _record(
    ExtensionApp app,
    String tool,
    bool ok,
    String detail,
    DateTime started,
    int redacted,
    Map<String, String> secrets,
  ) {
    final list = _calls.putIfAbsent(app.id, () => <ExtensionCallRecord>[]);
    // 记录本身存脱敏后的文本（日志页直接显示）。
    final safe = redactSecrets(detail, secrets);
    list.insert(
      0,
      ExtensionCallRecord(
        at: started,
        tool: tool,
        ok: ok,
        detail: safe.length > 160 ? '${safe.substring(0, 160)}…' : safe,
        millis: DateTime.now().difference(started).inMilliseconds,
        redacted: redacted,
      ),
    );
    while (list.length > _callLogLimit) {
      list.removeLast();
    }
    notifyListeners();
  }

  Future<void> _persist() async {
    final dirty = onDirty;
    if (dirty != null) await dirty();
  }
}
