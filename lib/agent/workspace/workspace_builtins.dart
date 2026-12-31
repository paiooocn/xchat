import 'dart:convert';
import 'dart:io';

import 'package:html/parser.dart' as html_parser;
import 'package:llm_api/llm_api.dart' as llm;

import '../../models/app_config.dart';
import '../../models/proxy_config.dart';
import '../tools/builtin_tools.dart';
import '../tools/browser_session.dart';
import '../tools/webview_extractor.dart';
import '../tools/webview_tools.dart';

/// Native capabilities considered safe enough to *offer* to a scoped work
/// session. Network invocation still needs explicit approval for its arguments.
class WorkspaceBuiltins {
  static const descriptions = <String, String>{
    'datetime': '本地时间：确定今天、日期及时间范围，不访问网络',
    'web_search': '公网搜索：使用已启用的搜索引擎取得真实标题、链接和摘要；摘要只是线索，不等于读过来源',
    'webview_fetch': '公网阅读：读取指定 HTTP(S) 网页的渲染正文或结构，适合 JS 动态站点和核对原始证据',
    'http_fetch': '公网阅读：直接 GET 指定 HTTP(S) 的文本/网页，支持普通页面及公开 JSON 接口',
  };
  static const network = {'web_search', 'webview_fetch', 'http_fetch'};

  static bool available(String id, AppConfig config) => switch (id) {
    'datetime' || 'http_fetch' => true,
    'webview_fetch' => WebViewExtractor.shared.available,
    'web_search' =>
      WebViewExtractor.shared.available &&
          config.searchEngines.any(
            (e) =>
                e.enabled &&
                e.isReady &&
                publicUri(
                  Uri.tryParse(e.urlTemplate.replaceAll('{query}', 'sample')),
                ),
          ),
    _ => false,
  };

  /// Do not let an untrusted web page/skill silently turn a public web task
  /// into filesystem or private-network access. An exact loopback URL from
  /// the user's original request is allowed for explicitly scoped local GET.
  static bool publicUri(Uri? uri) {
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return false;
    }
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
    if (host == 'localhost' ||
        !host.contains('.') && !host.contains(':') ||
        host.endsWith('.localhost') ||
        host.endsWith('.local') ||
        host.endsWith('.internal')) {
      return false;
    }
    final address = InternetAddress.tryParse(host);
    return address == null || _publicAddress(address);
  }

  static bool _publicAddress(InternetAddress address) {
    if (address.isLoopback ||
        address.isLinkLocal ||
        address.isMulticast ||
        address.rawAddress.every((byte) => byte == 0)) {
      return false;
    }
    final bytes = address.rawAddress;
    if (bytes.length == 4) {
      return bytes[0] != 10 &&
          bytes[0] != 127 &&
          bytes[0] != 0 &&
          !(bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) &&
          !(bytes[0] == 192 && bytes[1] == 168) &&
          !(bytes[0] == 169 && bytes[1] == 254) &&
          !(bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127) &&
          bytes[0] < 224;
    }
    // IPv6 public unicast; mapped/private addresses are rejected.
    return bytes.length == 16 && (bytes[0] & 0xe0) == 0x20;
  }

  static Uri target(
    String raw,
    String constraints, {
    bool explicitLocal = false,
  }) {
    final uri = Uri.tryParse(raw.trim());
    if (publicUri(uri)) return uri!;
    if (explicitLocal &&
        uri != null &&
        uri.scheme == 'http' &&
        uri.userInfo.isEmpty &&
        {'127.0.0.1', 'localhost', '::1'}.contains(uri.host) &&
        constraints.contains(uri.toString())) {
      return uri;
    }
    throw const FormatException('仅允许公开 HTTP(S) URL；本地 GET 必须是用户原文明确给出的 URL');
  }

  static Future<void> verifyTarget(Uri uri, {bool local = false}) async {
    if (local && {'127.0.0.1', 'localhost', '::1'}.contains(uri.host)) return;
    if (!publicUri(uri)) throw const FormatException('目标不是公开 HTTP(S) URL');
    final ips = await InternetAddress.lookup(
      uri.host,
    ).timeout(const Duration(seconds: 8));
    if (ips.isEmpty || ips.any((ip) => !_publicAddress(ip))) {
      throw const FormatException('目标解析到非公开地址，未访问');
    }
  }

  static List<llm.LlmTool> build(
    AppConfig config,
    String sandbox,
    String constraints,
    Iterable<String> ids,
  ) {
    final wanted = ids.where((id) => available(id, config)).toSet();
    final engines = config.searchEngines
        .where(
          (e) =>
              e.enabled &&
              e.isReady &&
              publicUri(
                Uri.tryParse(e.urlTemplate.replaceAll('{query}', 'sample')),
              ),
        )
        .toList();
    return [
      ...BuiltinTools.build(
        sandbox: sandbox,
        enabled: wanted.where((id) => id == 'datetime' || id == 'web_search'),
        searchEngines: engines,
        shellEnabled: false,
        networkNavigation: publicUri,
        networkTargetCheck: verifyTarget,
      ),
      if (wanted.contains('webview_fetch'))
        WebViewTools.build(
          allowNavigation: publicUri,
          verifyNavigation: verifyTarget,
        ).singleWhere((t) => t.name == 'webview_fetch'),
      if (wanted.contains('http_fetch'))
        llm.FunctionTool(
          name: 'http_fetch',
          description: descriptions['http_fetch']!,
          parameters: llm.objectSchema(
            properties: {
              'url': llm.stringSchema(description: '明确的 HTTP(S) URL'),
              'max_chars': llm.integerSchema(minimum: 1, maximum: 24000),
            },
            required: ['url'],
          ),
          handler: (args) => _fetch(config, constraints, args),
        ),
    ];
  }

  static Future<String> _fetch(
    AppConfig config,
    String constraints,
    Map<String, Object?> args,
  ) async {
    var uri = target(args['url'] as String, constraints, explicitLocal: true);
    final local = !publicUri(uri);
    final client = buildProxiedHttpClient(
      config.proxy.applyToHttpFetch ? config.proxy : ProxyConfig(),
    );
    client.connectionTimeout = const Duration(seconds: 12);
    try {
      for (var redirects = 0; redirects <= 5; redirects++) {
        await verifyTarget(
          uri,
          local: local && constraints.contains(uri.toString()),
        );
        final req = await client.getUrl(uri);
        req.followRedirects = false;
        req.headers.set(
          'accept',
          'text/html,text/plain,application/json,*/*;q=0.5',
        );
        final res = await req.close().timeout(const Duration(seconds: 20));
        if ({301, 302, 303, 307, 308}.contains(res.statusCode)) {
          final location = res.headers.value(HttpHeaders.locationHeader);
          if (location == null || redirects == 5) throw StateError('重定向不可用');
          await res.drain<void>();
          uri = target(
            uri.resolve(location).toString(),
            constraints,
            explicitLocal: local,
          );
          continue;
        }
        if (res.statusCode < 200 || res.statusCode >= 300) {
          return 'ERROR: HTTP ${res.statusCode}';
        }
        final bytes = <int>[];
        await for (final chunk in res.timeout(const Duration(seconds: 20))) {
          if (bytes.length + chunk.length > 2 * 1024 * 1024) {
            throw StateError('网页超过 2 MiB');
          }
          bytes.addAll(chunk);
        }
        var body = utf8.decode(bytes, allowMalformed: true);
        final mime = res.headers.contentType?.mimeType;
        if (mime != null && !mime.startsWith('text/') &&
            !mime.contains('json') && !mime.contains('xml')) {
          return 'ERROR: 非文本响应，未保存文件';
        }
        if (BrowserSession.looksBlocked(body)) return 'ERROR: 页面需要验证或被拦截，未取得原文';
        if (mime == 'text/html') {
          body = html_parser.parse(body).body?.text ?? '';
        }
        final max = ((args['max_chars'] as num?)?.toInt() ?? 20000).clamp(
          1,
          24000,
        );
        return body.length <= max
            ? body
            : '${body.substring(0, max)}\n…[truncated]';
      }
      throw StateError('重定向次数超限');
    } finally {
      client.close(force: true);
    }
  }

  /// A string "ERROR:" is a builtin failure even when the transport returned
  /// a normal tool message. Empty webview pages/results are not evidence.
  static bool successful(String id, Object? result) {
    if (result == null) return false;
    final text = result is String ? result.trim() : jsonEncode(result);
    if (text.isEmpty ||
        text.startsWith('ERROR:') ||
        text.startsWith('扩展「') && text.contains('调用失败') ||
        RegExp(r'^HTTP [45]\d\d\b').hasMatch(text) ||
        text.startsWith('Tool "') && text.contains(' failed:')) {
      return false;
    }
    if (id == 'web_search' || id == 'webview_fetch') {
      try {
        final data = jsonDecode(text);
        if (data is! Map) return false;
        if (id == 'web_search') {
          return data['results'] is List && (data['results'] as List).any((item) =>
              item is Map && item['title'] is String &&
              (item['title'] as String).trim().isNotEmpty &&
              publicUri(Uri.tryParse(item['url']?.toString() ?? '')));
        }
        return WebViewTools.hasBodyEvidence(data) &&
            publicUri(Uri.tryParse(data['requested_url']?.toString() ?? '')) &&
            publicUri(Uri.tryParse(data['url']?.toString() ?? ''));
      } catch (_) {
        return false;
      }
    }
    return true;
  }
}
