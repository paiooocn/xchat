/// MCP 会话：对 [`mcp_dart`](https://pub.dev/packages/mcp_dart) 的一层薄封装。
///
/// **协议本身不在这里** —— 握手、JSON-RPC 分帧、翻页、错误码都由 `mcp_dart` 负责；
/// 本文件只做三件事：
/// 1. 把 SDK 的类型收窄成上层真正需要的 [McpSession]（`abstract`，便于测试塞假会话）；
/// 2. 把 SDK 的异常翻成人话（[McpException]）并附上 stderr 尾部；
/// 3. 把 `Tool` / `Content` 转成本仓库到处在用的 `Map<String, Object?>`，
///    省得 UI 与存档层依赖 SDK 类型。
///
/// 密钥纪律：**这里不做脱敏**（不持有密钥表）。上层 `ExtensionHub` 拿到文本后一律
/// 过 `redactSecrets` 再进消息 / 日志 / 弹层（见设计文档 I3）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:mcp_dart/mcp_dart.dart' as mcp;

import '../../core/node_runtime.dart';
import '../../core/app_brand.dart';
import '../../core/app_version.dart';
import '../../core/json_utils.dart';

/// 一条 MCP 会话向上层暴露的最小面。
abstract class McpSession {
  bool get isClosed;

  /// 子进程号；SDK 不暴露时为 null（UI 只在非空时显示）。
  int? get pid;

  /// server 自报的名字（握手信息），用于详情页显示。
  String get serverName;

  /// stderr 尾部（未脱敏，展示前必须过 `redactSecrets`）。
  String get diagnosticsText;

  /// 工具清单，元素是 wire 形态的 `{name, description, inputSchema}`。
  Future<List<Map<String, Object?>>> listTools();

  Future<McpToolOutcome> callTool(
    String name,
    Map<String, Object?> arguments, {
    Duration? timeout,
  });

  Future<void> ping();

  Future<void> close();
}

/// 一条内容块（E1 只取 text；image / resource 降级成说明）。
class McpContent {
  McpContent({required this.kind, this.text = '', this.mimeType = '', this.base64Data = ''});

  final String kind;
  final String text;
  final String mimeType;
  final String base64Data;

  bool get isText => kind == 'text';
  bool get isImage => kind == 'image';
}

/// `tools/call` 的结果。
class McpToolOutcome {
  McpToolOutcome({required this.contents, this.isError = false});

  final List<McpContent> contents;
  final bool isError;
}

/// 协议 / 连接层错误（`detail` 里是 stderr 尾部，展示前需脱敏）。
class McpException implements Exception {
  McpException(this.message, {this.detail = ''});

  final String message;
  final String detail;

  String get display => detail.isEmpty ? message : '$message\nstderr: $detail';

  @override
  String toString() => 'McpException: $display';
}

/// 用 stdio 传输起一个 MCP server 并握手。
///
/// [environment] 与父进程环境**合并**注入（`PATH` 得留着，`npx`/`uvx` 才找得到），
/// 所以密钥只在解析后的这张表里，不落在扩展定义文件中。
Future<McpSession> openStdioSession({
  required String executable,
  required List<String> arguments,
  required Map<String, String> environment,
  String? workingDirectory,
  Duration requestTimeout = const Duration(seconds: 60),
}) async {
  final node = NodeRuntime.active;
  if (node != null) {
    (executable, arguments) = node.resolve(executable, arguments);
    environment = node.environment(environment);
  }
  final transport = mcp.StdioClientTransport(
    mcp.StdioServerParameters(
      command: executable,
      args: arguments,
      environment: environment,
      includeParentEnvironment: true,
      // normal 才有得捕获；inheritStdio 会把 server 的噪声直接打进我们的控制台。
      stderrMode: io.ProcessStartMode.normal,
      workingDirectory: workingDirectory,
    ),
  );
  final stderrTail = <String>[];
  StreamSubscription<Object?>? stderrSub;
  final stream = transport.stderr;
  if (stream != null) {
    stderrSub = stream
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
      stderrTail.add(line);
      if (stderrTail.length > 40) stderrTail.removeAt(0);
    });
  }
  return _connect(
    transport,
    requestTimeout,
    stderrTail: stderrTail,
    stderrSub: stderrSub,
  );
}

/// 用远程传输连一个 MCP server 并握手。
///
/// 顺序：**Streamable HTTP**（现行规范）→ 失败回落 **legacy SSE**
/// （老 server 只实现 HTTP+SSE 时也能接上）。[headers] 已由上层解析
/// `${VAR}`（鉴权头只在内存里，不落盘不进日志）。
Future<McpSession> openRemoteSession({
  required String url,
  Map<String, String> headers = const <String, String>{},
  Duration requestTimeout = const Duration(seconds: 60),
}) async {
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw McpException('服务地址不合法（需要 http:// 或 https:// 开头）：$trimmed');
  }
  final errors = <String>[];
  try {
    final transport = mcp.StreamableHttpClientTransport(
      uri,
      opts: mcp.StreamableHttpClientTransportOptions(
        requestInit: <String, dynamic>{
          'headers': Map<String, String>.of(headers),
        },
      ),
    );
    return await _connect(transport, requestTimeout);
  } on Object catch (error) {
    errors.add('Streamable HTTP：${_oneLine(error)}');
  }
  try {
    // ignore: deprecated_member_use
    final transport = mcp.SseClientTransport(
      uri,
      // ignore: deprecated_member_use
      opts: mcp.SseClientTransportOptions(headers: Map<String, String>.of(headers)),
    );
    return await _connect(transport, requestTimeout);
  } on Object catch (error) {
    errors.add('SSE：${_oneLine(error)}');
  }
  throw McpException('连接远程 MCP 失败\n${errors.join('\n')}');
}

Future<McpSession> _connect(
  mcp.Transport transport,
  Duration requestTimeout, {
  List<String>? stderrTail,
  StreamSubscription<Object?>? stderrSub,
}) async {
  final tail = stderrTail ?? <String>[];
  final client = mcp.McpClient(
    mcp.Implementation(name: kAppBrandName, version: kAppVersion),
    options: mcp.McpClientOptions(
      capabilities: const mcp.ClientCapabilities(),
      // stable：优先新协议，遇到老 server 自动回落 initialize 老流程。
    ),
  );
  final session = _McpDartSession(client, tail, stderrSub, requestTimeout);
  try {
    // connect() 内部完成 initialize + notifications/initialized。
    await client.connect(transport).timeout(
      requestTimeout,
      onTimeout: () => throw McpException('握手超时（${requestTimeout.inSeconds}s）'),
    );
  } on Object catch (error) {
    await session.close();
    throw _translate(error, tail);
  }
  return session;
}

String _oneLine(Object error) {
  final text = error is McpException ? error.display : '$error';
  final line = text.split('\n').first.trim();
  return line.length <= 240 ? line : '${line.substring(0, 240)}…';
}

class _McpDartSession implements McpSession {
  _McpDartSession(
    this._client,
    this._stderrTail,
    this._stderrSub,
    this._requestTimeout,
  );

  final mcp.McpClient _client;
  final List<String> _stderrTail;
  final StreamSubscription<Object?>? _stderrSub;
  final Duration _requestTimeout;

  @override
  bool get isClosed => _client.transport == null;

  @override
  int? get pid => null; // mcp_dart 不暴露 pid（只写日志）

  @override
  String get serverName => _client.getServerVersion()?.name ?? '';

  @override
  String get diagnosticsText => _tail(_stderrTail);

  @override
  Future<List<Map<String, Object?>>> listTools() async {
    final all = <Map<String, Object?>>[];
    String? cursor;
    // 一期最多 10 页，防坏 cursor 把循环卡死。
    for (var page = 0; page < 10; page++) {
      final result = await _guard(
        () => _client.listTools(
          params: cursor == null ? null : mcp.ListToolsRequest(cursor: cursor),
          options: mcp.RequestOptions(timeout: _requestTimeout),
        ),
      );
      all.addAll([
        for (final tool in result.tools) _toolJson(tool),
      ]);
      cursor = result.nextCursor;
      if (cursor == null || cursor.isEmpty) break;
    }
    return all;
  }

  @override
  Future<McpToolOutcome> callTool(
    String name,
    Map<String, Object?> arguments, {
    Duration? timeout,
  }) async {
    final result = await _guard(
      () => _client.callTool(
        mcp.CallToolRequest(name: name, arguments: arguments),
        options: mcp.RequestOptions(timeout: timeout ?? _requestTimeout),
      ),
    );
    return McpToolOutcome(
      isError: result.isError,
      contents: [
        for (final content in result.content)
          McpContent(
            kind: (asMap(content.toJson())['type'] ?? content.type).toString(),
            text: content is mcp.TextContent ? content.text : '',
            mimeType: content is mcp.ImageContent ? content.mimeType : '',
            base64Data: content is mcp.ImageContent ? content.data : '',
          ),
      ],
    );
  }

  @override
  Future<void> ping() => _guard(() => _client.ping());

  @override
  Future<void> close() async {
    await _stderrSub?.cancel();
    try {
      await _client.close();
    } on Object catch (_) {
      // 关闭失败不影响收尾：子进程已由 transport 处理。
    }
  }

  Map<String, Object?> _toolJson(mcp.Tool tool) {
    final json = asMap(tool.toJson());
    return <String, Object?>{
      'name': json['name'],
      'description': json['description'] ?? '',
      'inputSchema': asMap(json['inputSchema']),
    };
  }

  /// SDK 抛的 McpError / TimeoutException / ProcessException → 人话 + stderr 尾部。
  Future<T> _guard<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on Object catch (error) {
      throw _translate(error, _stderrTail);
    }
  }
}

McpException _translate(Object error, List<String> stderrTail) {
  final detail = _tail(stderrTail);
  if (error is McpException) return error;
  if (error is mcp.McpError) {
    return McpException('server 返回错误（${error.code}）：${error.message}', detail: detail);
  }
  if (error is TimeoutException) {
    return McpException('等待 server 响应超时', detail: detail);
  }
  if (error is io.ProcessException) {
    return McpException(
      '无法启动「${error.executable}」：${error.message}',
      detail: detail,
    );
  }
  return McpException('$error', detail: detail);
}

String _tail(List<String> lines, [int count = 8]) {
  if (lines.isEmpty) return '';
  final from = lines.length <= count ? 0 : lines.length - count;
  return lines.sublist(from).join('\n');
}

/// 把工具结果拼成回给模型的文本：文本原样，图片/资源降级成一行说明。
///
/// [inlineImages] = false 时图片不进文本（由调用侧作为图像附件挂到工具消息上，
/// 见 `ExtensionHub` 的 image outbox + `AgentEngine._attachToolImage`）。
String flattenToolText(McpToolOutcome outcome, {bool inlineImages = true}) {
  final parts = <String>[];
  for (final content in outcome.contents) {
    if (content.isText) {
      if (content.text.trim().isNotEmpty) parts.add(content.text);
    } else if (content.isImage) {
      if (!inlineImages) continue;
      parts.add('[图片内容 ${content.mimeType.isEmpty ? 'unknown' : content.mimeType}]');
    } else {
      parts.add('[${content.kind} 内容：本版本未支持]');
    }
  }
  if (parts.isEmpty) return outcome.isError ? '(server 未给出内容)' : '(空结果)';
  return parts.join('\n');
}

/// 从工具定义里取 inputSchema（缺省给一个空 object schema）。
Map<String, Object?> toolInputSchema(Map<String, Object?> toolJson) {
  final schema = asMap(toolJson['inputSchema']);
  if (schema.isEmpty) {
    return const <String, Object?>{
      'type': 'object',
      'properties': <String, Object?>{},
    };
  }
  return schema;
}
