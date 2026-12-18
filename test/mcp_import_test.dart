import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/models/extension_app.dart';
import 'package:xchat/models/mcp_config_import.dart';

void main() {
  group('mcp.json 解析：stdio', () {
    const key = 'amap-secret-0123456789abcdef';
    final config = jsonEncode(<String, Object?>{
      'mcpServers': <String, Object?>{
        'amap': <String, Object?>{
          'command': 'npx',
          'args': <String>[
            '-y',
            '@amap/amap-maps-mcp-server',
            '--api-key=$key',
            '--token',
            'tok-9876543210-fedcba',
            '--region',
            'cn',
          ],
          'env': <String, Object?>{
            'AMAP_MAPS_API_KEY': key,
            'NODE_ENV': 'production',
            'QUOTA_TOKEN': 'quota-token-0123456789',
          },
        },
      },
    });

    test('env / 参数里的明文密钥被提取为槽位，原位置变成 \${VAR}', () {
      final result = parseMcpJson(config);
      expect(result.ok, isTrue, reason: result.error);
      final entry = result.entries.single;
      expect(entry.serverName, 'amap');
      expect(entry.kind, ExtensionKind.mcpStdio);
      final names = entry.secrets.map((s) => s.varName).toList();
      expect(names, containsAll(<String>[
        'AMAP_MAPS_API_KEY',
        'NODE_ENV',
        'QUOTA_TOKEN',
        'API_KEY',
        'TOKEN',
      ].where((n) => n != 'NODE_ENV')));
      // 非密钥项不被提取
      expect(names.contains('NODE_ENV'), isFalse);

      final extracted = entry.extracted;
      expect(extracted.executable, 'npx');
      expect(extracted.env['AMAP_MAPS_API_KEY'], r'${AMAP_MAPS_API_KEY}');
      expect(extracted.env['NODE_ENV'], 'production');
      expect(extracted.args.join(' ').contains(key), isFalse);
      expect(extracted.args.join(' ').contains(r'--api-key=${API_KEY}'), isTrue);
      // 两段式 `--token value` 保持两个 arg，只把值换成 ${VAR}
      expect(extracted.args.join(' ').contains(r'--token ${TOKEN}'), isTrue);
      expect(extracted.args[extracted.args.length - 2], '--region');
      expect(extracted.args.last, 'cn');

      // 槽位声明：密钥 + 必需
      final slotNames = extracted.slots.map((slot) => slot.name).toSet();
      expect(slotNames, contains('AMAP_MAPS_API_KEY'));
      expect(extracted.slots.every((slot) => slot.isSecret), isTrue);

      // 明文定义保留原样（用户取消勾选「提取为槽位」时用）
      expect(entry.literal.env['AMAP_MAPS_API_KEY'], key);
      expect(entry.literal.args.join(' ').contains(key), isTrue);
      // 预览只给掩码尾巴
      expect(entry.secrets.first.maskedTail.contains('••••••••'), isTrue);
    });
  });

  group('mcp.json 解析：远程（url / headers）', () {
    test('URL 查询串与 Header 里的密钥都被提取（Bearer 只取 token）', () {
      const queryKey = 'tvly-3x0123456789abcdef';
      const headerToken = 'ghp-0123456789abcdef0123';
      final config = jsonEncode(<String, Object?>{
        'mcpServers': <String, Object?>{
          'tavily': <String, Object?>{
            'url': 'https://mcp.tavily.com/search?tavilyApiKey=$queryKey&limit=5',
            'headers': <String, Object?>{
              'Authorization': 'Bearer $headerToken',
              'X-Trace-Id': 'trace-1',
            },
          },
        },
      });
      final result = parseMcpJson(config);
      expect(result.ok, isTrue, reason: result.error);
      final entry = result.entries.single;
      expect(entry.kind, ExtensionKind.mcpRemote);
      final extracted = entry.extracted;
      expect(extracted.url.contains(queryKey), isFalse);
      expect(extracted.url.contains(r'tavilyApiKey=${TAVILY_TAVILY_API_KEY}'), isTrue);
      expect(extracted.url.contains('limit=5'), isTrue);
      expect(extracted.headers['Authorization'], r'Bearer ${TAVILY_AUTHORIZATION}');
      // 非密钥 Header 原样保留
      expect(extracted.headers['X-Trace-Id'], 'trace-1');
      final auth = entry.secrets.firstWhere((s) => s.varName == 'TAVILY_AUTHORIZATION');
      // Bearer 前缀不进槽位值
      expect(auth.value, headerToken);
      final summary = entry.summary;
      expect(summary.contains(queryKey), isFalse);
      // literal 原样
      expect(entry.literal.url.contains(queryKey), isTrue);
      expect(entry.literal.headers['Authorization'], 'Bearer $headerToken');
    });
  });

  group('解析容错', () {
    test('空文本 / 坏 JSON / 没有可用 server 都给明确错误', () {
      expect(parseMcpJson('   ').error, contains('没有内容'));
      expect(parseMcpJson('{ not json').error, contains('不是合法 JSON'));
      expect(parseMcpJson('{"mcpServers": {}}').error, contains('没找到可导入的 server'));
      expect(parseMcpJson('{"mcpServers": {"x": {"foo": 1}}}').error, contains('没找到'));
    });

    test('顶层直接是 server 映射也能解析', () {
      final result = parseMcpJson(jsonEncode(<String, Object?>{
        'demo': <String, Object?>{'command': 'uvx', 'args': <String>['mcp-server-fetch']},
      }));
      expect(result.ok, isTrue);
      expect(result.entries.single.serverName, 'demo');
    });
  });

  test('snakeUpper：Header / camelCase / kebab 都转成大写下划线', () {
    expect(snakeUpper('X-Api-Key'), 'X_API_KEY');
    expect(snakeUpper('tavilyApiKey'), 'TAVILY_API_KEY');
    expect(snakeUpper('api-key'), 'API_KEY');
    expect(snakeUpper('1abc'), 'V_1ABC');
  });

  group('Agent 输出容错（代码围栏 / 前后说明）', () {
    test('Markdown 代码围栏包着的 JSON 也能解析', () {
      final result = parseMcpJson('''
```
{"mcpServers": {"demo": {"command": "npx", "args": ["-y", "demo-mcp"]}}}
```
''');
      expect(result.ok, isTrue, reason: result.error);
      expect(result.entries.single.serverName, 'demo');
      expect(result.entries.single.kind, ExtensionKind.mcpStdio);
    });

    test('前后带解释文字时自动挑出 JSON 块', () {
      final result = parseMcpJson(
        '好的，这是配置（请把 KEY 换成真实值）：\n'
        '{"mcpServers": {"remote": {"url": "https://mcp.example.com/mcp", '
        '"headers": {"Authorization": "Bearer REPLACE_WITH_YOUR_TOKEN"}}}}\n'
        '导入后记得填槽位。',
      );
      expect(result.ok, isTrue, reason: result.error);
      final entry = result.entries.single;
      expect(entry.kind, ExtensionKind.mcpRemote);
      expect(entry.extracted.url, 'https://mcp.example.com/mcp');
    });
  });

  group('给 Agent 的 MCP 配置编写提示词', () {
    test('本地 MCP 提示词内嵌示例能被 parseMcpJson 一次解析成功', () {
      expect(kMcpStdioAgentPrompt, contains(kMcpStdioAgentPromptExample));
      expect(kMcpStdioAgentPrompt, contains('command'));
      expect(kMcpStdioAgentPrompt, contains('mcpServers'));
      final result = parseMcpJson(kMcpStdioAgentPromptExample);
      expect(result.ok, isTrue, reason: result.error);
      final entry = result.entries.single;
      expect(entry.kind, ExtensionKind.mcpStdio);
      expect(entry.serverName, 'amap');
      expect(entry.extracted.executable, 'npx');
      expect(entry.extracted.args, contains('@amap/amap-maps-mcp-server'));
      // 占位密钥被提成槽位（值只进保管库）
      expect(entry.extracted.env['AMAP_MAPS_API_KEY'], r'${AMAP_MAPS_API_KEY}');
      expect(entry.secrets.single.varName, 'AMAP_MAPS_API_KEY');
    });

    test('远程 MCP 提示词内嵌示例能被 parseMcpJson 一次解析成功', () {
      expect(kMcpRemoteAgentPrompt, contains(kMcpRemoteAgentPromptExample));
      expect(kMcpRemoteAgentPrompt, contains('url'));
      final result = parseMcpJson(kMcpRemoteAgentPromptExample);
      expect(result.ok, isTrue, reason: result.error);
      final entry = result.entries.single;
      expect(entry.kind, ExtensionKind.mcpRemote);
      expect(entry.extracted.url, 'https://mcp.example.com/mcp');
      expect(entry.extracted.headers['Authorization'], startsWith('Bearer '));
      expect(entry.extracted.headers['Authorization'], contains(r'${'));
      expect(entry.secrets.single.where, 'headers.Authorization');
    });
  });
}
