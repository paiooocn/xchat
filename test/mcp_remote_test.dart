import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/mcp/mcp_client.dart';

/// 起一个最小 Streamable HTTP MCP server（JSON 响应，不做 SSE），
/// 验证 `openRemoteSession` 的握手 / 列工具 / 调用 / Header 注入。
Future<HttpServer> _fakeRemoteServer({
  required Map<String, String?> seenHeaders,
  List<String>? seenMethods,
}) async {
  final methods = seenMethods ?? <String>[];
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    if (request.method == 'GET') {
      // 客户端可能尝试开 SSE 流：回 405 表示不支持（规范允许）。
      request.response.statusCode = 405;
      await request.response.close();
      return;
    }
    final body = await utf8.decoder.bind(request).join();
    seenHeaders['authorization'] = request.headers.value('authorization');
    final msg = body.trim().isEmpty
        ? <String, Object?>{}
        : (jsonDecode(body) as Map).cast<String, Object?>();
    final method = msg['method'];
    final id = msg['id'];
    if (method is String) methods.add(method);
    if (id == null) {
      // 通知（notifications/initialized 等）：202 空响应。
      request.response.statusCode = 202;
      await request.response.close();
      return;
    }
    Map<String, Object?>? result;
    if (method == 'initialize') {
      final params = (msg['params'] as Map?)?.cast<String, Object?>();
      result = <String, Object?>{
        'protocolVersion': params?['protocolVersion'] ?? '2025-03-26',
        'capabilities': <String, Object?>{'tools': <String, Object?>{}},
        'serverInfo': <String, Object?>{'name': 'http-fake', 'version': '0.1'},
      };
    } else if (method == 'tools/list') {
      result = <String, Object?>{
        'tools': <Object?>[
          <String, Object?>{
            'name': 'echo',
            'description': '回显',
            'inputSchema': <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{},
            },
          },
        ],
      };
    } else if (method == 'tools/call') {
      result = <String, Object?>{
        'content': <Object?>[
          <String, Object?>{'type': 'text', 'text': 'remote-ok'},
        ],
        'isError': false,
      };
    }
    request.response.headers.contentType = ContentType.json;
    if (result == null) {
      request.response.write(jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, Object?>{'code': -32601, 'message': 'method not found: $method'},
      }));
    } else {
      request.response.write(jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'result': result,
      }));
    }
    await request.response.close();
  });
  return server;
}

void main() {
  test('远程 MCP（Streamable HTTP）：握手、列工具、调用，且自定义 Header 送达', () async {
    final seenHeaders = <String, String?>{};
    final seenMethods = <String>[];
    final server = await _fakeRemoteServer(
      seenHeaders: seenHeaders,
      seenMethods: seenMethods,
    );
    addTearDown(() => server.close(force: true));

    final session = await openRemoteSession(
      url: 'http://127.0.0.1:${server.port}/mcp',
      headers: const <String, String>{'Authorization': 'Bearer test-token-123'},
      requestTimeout: const Duration(seconds: 10),
    );
    expect(session.isClosed, isFalse);
    expect(session.serverName, 'http-fake');

    final tools = await session.listTools();
    expect(tools.single['name'], 'echo');

    final outcome = await session.callTool('echo', const <String, Object?>{});
    expect(outcome.isError, isFalse);
    expect(flattenToolText(outcome), contains('remote-ok'));

    expect(seenHeaders['authorization'], 'Bearer test-token-123');
    expect(seenMethods, contains('tools/call'));

    await session.close();
    expect(session.isClosed, isTrue);
  });

  test('非法地址直接给人话错误（不发请求）', () async {
    await expectLater(
      openRemoteSession(url: 'not a url'),
      throwsA(isA<McpException>().having((e) => e.message, 'message', contains('服务地址不合法'))),
    );
    await expectLater(
      openRemoteSession(url: 'ftp://example.com/mcp'),
      throwsA(isA<McpException>().having((e) => e.message, 'message', contains('服务地址不合法'))),
    );
  });

  test('服务不可达 ⇒ 两条传输都失败后给出合并原因', () async {
    // 先占一个端口再关掉，保证连接被拒绝。
    final probe = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = probe.port;
    await probe.close(force: true);
    await expectLater(
      openRemoteSession(
        url: 'http://127.0.0.1:$port/mcp',
        requestTimeout: const Duration(seconds: 2),
      ),
      throwsA(
        isA<McpException>().having(
          (e) => e.message,
          'message',
          allOf(contains('连接远程 MCP 失败'), contains('Streamable HTTP')),
        ),
      ),
    );
  }, timeout: const Timeout(Duration(seconds: 40)));
}
