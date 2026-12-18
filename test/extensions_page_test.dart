import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/agent/mcp/mcp_client.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/data/config_repository.dart';
import 'package:xchat/data/index_repository.dart';
import 'package:xchat/data/project_repository.dart';
import 'package:xchat/data/session_repository.dart';
import 'package:xchat/data/template_repository.dart';
import 'package:xchat/models/extension_app.dart';
import 'package:xchat/models/extension_import_prompt.dart';
import 'package:xchat/models/http_api_doc_import.dart';
import 'package:xchat/models/mcp_config_import.dart';
import 'package:xchat/state/app_state.dart';
import 'package:xchat/ui/pages/extensions_page.dart';

import 'helpers/test_theme.dart';

const String _var = 'AMAP_MAPS_API_KEY';
const String _secret = 'sk-page-secret-value-9999';
const String _toolModelName = 'amap__maps_geo';

/// 假 MCP 会话：不 spawn 进程，直接实现 [McpSession]（mcp_dart 的协议层不参与）。
class _FakeSession implements McpSession {
  @override
  bool get isClosed => false;

  @override
  int? get pid => 4242;

  @override
  String get serverName => 'fake-amap';

  @override
  String get diagnosticsText => '';

  @override
  Future<List<Map<String, Object?>>> listTools() async => <Map<String, Object?>>[
        <String, Object?>{
          'name': 'maps_geo',
          'description': '地址转经纬度',
          'inputSchema': <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'address': const <String, Object?>{'type': 'string'},
              'api_key': const <String, Object?>{'type': 'string'},
            },
            'required': <Object?>['address', 'api_key'],
          },
        },
      ];

  @override
  Future<McpToolOutcome> callTool(String name, Map<String, Object?> arguments,
          {Duration? timeout}) async =>
      McpToolOutcome(contents: <McpContent>[
        McpContent(kind: 'text', text: 'geo $arguments'),
      ]);

  @override
  Future<void> ping() async {}

  @override
  Future<void> close() async {}
}

/// 点一下后**交替推进假时钟与真实事件循环**（GOTCHAS §14）：
/// 只用 pumpAndSettle 会停在「还在等 I/O」的那一帧上。
Future<void> tapIO(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  for (var round = 0; round < 12; round++) {
    await tester.pump(const Duration(milliseconds: 60));
    await tester.runAsync(() async {
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }
    });
  }
  await tester.pumpAndSettle();
}

void main() {
  late Directory root;
  late AppPaths paths;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('xchat_ext_page');
    paths = await AppPaths.init(overrideRoot: root.path);
  });

  tearDown(() {
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<AppState> buildState() async {
    final index = IndexRepository(paths);
    final state = AppState(
      paths: paths,
      configRepository: ConfigRepository(paths),
      sessionRepository: SessionRepository(paths, index),
      templateRepository: TemplateRepository(paths),
      projectRepository: ProjectRepository(paths, index),
      indexRepository: index,
    );
    await state.load();
    return state;
  }

  Future<void> pageWith(WidgetTester tester, AppState state) async {
    // 双栏断点要 ≥1100：默认 800×600 的画布只有列表，详情与状态徽标都不渲染。
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(theme: testTheme(), home: const ExtensionsPage()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('引用了未解析的变量 ⇒ 列表与详情都标缺密钥；填值后翻成就绪且值只进保管库', (tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await buildState();
      await state.createExtension(
        ExtensionApp(
          id: 'a1',
          slug: 'amap',
          name: '高德地图',
          executable: 'npx',
          args: const <String>['-y', 'srv', '-k', '\${$_var}'],
          slots: <EnvSlot>[EnvSlot(name: _var)],
        ),
      );
    });
    await pageWith(tester, state);

    expect(find.byKey(const Key('ext-row-a1')), findsOneWidget);
    expect(find.text('缺密钥'), findsWidgets);

    // 填写密钥
    await tapIO(tester, find.byKey(const Key('slot-fill-$_var')));
    await tester.enterText(find.byKey(const Key('slot-value-field')), _secret);
    await tapIO(tester, find.byKey(const Key('slot-save')));

    expect(state.extensionVault[_var], _secret);
    expect(File(paths.extensionVaultFile).existsSync(), isTrue);
    final apps = File(paths.extensionAppsFile).readAsStringSync();
    expect(apps.contains(_secret), isFalse, reason: '定义文件绝不能带密钥值');
    expect(apps.contains('\${$_var}'), isTrue);

    // 界面上只有掩码 + 来源，不再有「缺密钥」
    expect(find.textContaining(_secret), findsNothing);
    expect(find.textContaining('••••••••'), findsWidgets);
    expect(find.text('缺密钥'), findsNothing);
  });

  testWidgets('同步工具清单：默认不启用、说明里剔掉鉴权字段、勾选后落盘', (tester) async {
    late AppState state;
    late ExtensionApp app;
    await tester.runAsync(() async {
      state = await buildState();
      app = await state.createExtension(
        ExtensionApp(
          id: 'a2',
          slug: 'amap',
          name: '高德',
          executable: 'npx',
          slots: <EnvSlot>[EnvSlot(name: _var)],
        ),
      );
      await state.setExtensionSlotValue(_var, _secret);
    });
    state.extensionHub.sessionFactory =
        (ExtensionApp app, Map<String, String> values) async => _FakeSession();
    await pageWith(tester, state);

    await tapIO(tester, find.byKey(const Key('ext-sync-tools')));

    expect(app.tools.map((tool) => tool.name), contains('maps_geo'));
    // P4：拉下来的工具默认一个都不启用
    expect(app.tools.single.enabled, isFalse);
    expect(find.byKey(const Key('tool-enable-$_toolModelName')), findsOneWidget);

    // 「查看发给 Agent 的说明」：没有 api_key 字段、没有密钥值
    await tapIO(tester, find.byKey(const Key('tool-spec-$_toolModelName')));
    final dialog = find.byKey(Key('tool-spec-dialog-$_toolModelName'));
    expect(dialog, findsOneWidget);
    final text = <String>[
      // 正文是 SelectableText，底部说明是普通 Text —— 两边都要看。
      for (final widget in tester.widgetList<SelectableText>(
        find.descendant(of: dialog, matching: find.byType(SelectableText)),
      ))
        widget.data ?? '',
      for (final widget in tester.widgetList<Text>(
        find.descendant(of: dialog, matching: find.byType(Text)),
      ))
        widget.data ?? '',
    ].join('\n');
    // schema 里不再有这个属性（JSON 里以 "api_key": 形式出现）；
    // 结尾的说明句会**点名**被剔除的字段，那是给人看的，不是发给模型的 schema。
    expect(text.contains('"api_key"'), isFalse);
    expect(text.contains(_secret), isFalse);
    expect(text.contains('已从模型可见的 schema 中剔除：api_key'), isTrue);
    await tapIO(tester, find.widgetWithText(TextButton, '关闭'));

    // 勾选启用 → 写盘
    await tapIO(tester, find.byKey(const Key('tool-enable-$_toolModelName')));
    expect(app.tools.single.enabled, isTrue);
    final persisted = File(paths.extensionAppsFile).readAsStringSync();
    expect(RegExp('"enabled"\\s*:\\s*true').hasMatch(persisted), isTrue);
    // 模板/向导用的工具目录里也该有这个名字
    expect(state.agentToolCatalog.containsKey(_toolModelName), isTrue);

    // 收尾：断开会取消空闲回收定时器，否则测试结束时会剩一个 5 分钟的 pending timer。
    await tester.runAsync(() => state.extensionHub.disconnect(app));
    expect(state.extensionHub.liveOf(app).pid, isNull);
  });

  testWidgets('从 mcp.json 导入：明文密钥提成槽位，定义文件里只剩 \${VAR}', (tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await buildState();
    });
    await pageWith(tester, state);

    await tester.tap(find.byKey(const Key('extension-import-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从 MCP 配置导入（mcp.json）'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mcp-import-dialog')), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('mcp-import-text')),
      jsonEncode(<String, Object?>{
        'mcpServers': <String, Object?>{
          'amap': <String, Object?>{
            'command': 'npx',
            'args': <String>['-y', '@amap/amap-maps-mcp-server'],
            'env': <String, Object?>{_var: _secret},
          },
        },
      }),
    );
    await tapIO(tester, find.byKey(const Key('mcp-import-parse')));
    expect(find.byKey(const Key('mcp-import-entry-amap')), findsOneWidget);

    await tapIO(tester, find.byKey(const Key('mcp-import-apply')));

    expect(state.extensions, hasLength(1));
    final app = state.extensions.single;
    expect(app.kind, ExtensionKind.mcpStdio);
    expect(app.env[_var], '\${$_var}');
    expect(app.slots.map((slot) => slot.name), contains(_var));
    expect(state.extensionVault[_var], _secret);
    final appsText = File(paths.extensionAppsFile).readAsStringSync();
    expect(appsText.contains(_secret), isFalse);
    expect(appsText.contains('\${$_var}'), isTrue);
  });

  testWidgets('从接口文档创建 HTTP API 封装：解析文档 → 创建扩展，密钥只进保管库', (tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await buildState();
    });
    await pageWith(tester, state);

    await tester.tap(find.byKey(const Key('extension-import-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从接口文档创建（HTTP API 封装）'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('http-doc-dialog')), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('http-doc-text')),
      '应用地址：https://qua.kmmbkj.cn/\n'
      'API Key：$_secret\n'
      '鉴权：所有请求带请求头 X-API-Key: $_secret\n'
      '- 问卷列表：GET https://qua.kmmbkj.cn/admin/api/questionnaires\n'
      '- 上传新问卷：POST https://qua.kmmbkj.cn/admin/import\n'
      '  body: {"slug": "<标识>", "content": "<整份 md>"}\n',
    );
    await tapIO(tester, find.byKey(const Key('http-doc-parse')));
    expect(find.byKey(const Key('http-doc-preview')), findsOneWidget);
    expect(find.textContaining('接口（2 个'), findsOneWidget);

    await tapIO(tester, find.byKey(const Key('http-doc-apply')));

    expect(state.extensions, hasLength(1));
    final app = state.extensions.single;
    expect(app.kind, ExtensionKind.httpApi);
    expect(app.url, 'https://qua.kmmbkj.cn/');
    expect(app.headers['X-API-Key'], r'${QUA_API_KEY}');
    expect(app.slots.single.name, 'QUA_API_KEY');
    expect(app.tools.map((tool) => tool.name),
        <String>['admin_api_questionnaires', 'admin_import']);
    expect(app.tools.every((tool) => !tool.enabled), isTrue, reason: 'P4：默认不启用');
    expect(state.extensionVault['QUA_API_KEY'], _secret);

    final appsText = File(paths.extensionAppsFile).readAsStringSync();
    expect(appsText.contains(_secret), isFalse);
    expect(appsText.contains(r'${QUA_API_KEY}'), isTrue);
    expect(appsText.contains('"method": "POST"'), isTrue);
  });

  testWidgets('给 Agent 的接入文档编写提示词：可查看 / 复制', (tester) async {
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    late AppState state;
    await tester.runAsync(() async {
      state = await buildState();
    });
    await pageWith(tester, state);

    await tester.tap(find.byKey(const Key('extension-prompt-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('HTTP API 接入文档编写提示词'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('http-doc-prompt-dialog')), findsOneWidget);
    final body = tester.widget<SelectableText>(find.byKey(const Key('http-doc-prompt-text')));
    expect(body.data, kHttpApiDocAgentPrompt);
    expect(body.data, contains('应用地址：'));

    await tester.tap(find.byKey(const Key('http-doc-prompt-copy')));
    await tester.pumpAndSettle();
    expect(copied, kHttpApiDocAgentPrompt);
    expect(find.byKey(const Key('http-doc-prompt-dialog')), findsNothing);
    expect(find.text('已复制接口接入文档编写提示词'), findsOneWidget);
  });

  testWidgets('从接口文档创建弹窗里也能打开编写提示词', (tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await buildState();
    });
    await pageWith(tester, state);

    await tester.tap(find.byKey(const Key('extension-import-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从接口文档创建（HTTP API 封装）'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('http-doc-dialog')), findsOneWidget);

    await tester.tap(find.byKey(const Key('http-doc-prompt-open')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('http-doc-prompt-dialog')), findsOneWidget);
    expect(find.byKey(const Key('http-doc-prompt-text')), findsOneWidget);
  });

  testWidgets('给 Agent 的 MCP 配置编写提示词：本地 / 远程两个 Tab 可查看 / 复制', (tester) async {
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    late AppState state;
    await tester.runAsync(() async {
      state = await buildState();
    });
    await pageWith(tester, state);

    await tester.tap(find.byKey(const Key('extension-prompt-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('本地 MCP 配置编写提示词'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mcp-prompt-dialog')), findsOneWidget);
    var body = tester.widget<SelectableText>(find.byKey(const Key('mcp-prompt-text')));
    expect(body.data, kMcpStdioAgentPrompt);

    // 切到远程 MCP
    await tester.tap(find.byKey(const Key('mcp-prompt-tab-remote')));
    await tester.pumpAndSettle();
    body = tester.widget<SelectableText>(find.byKey(const Key('mcp-prompt-text')));
    expect(body.data, kMcpRemoteAgentPrompt);

    await tester.tap(find.byKey(const Key('mcp-prompt-copy')));
    await tester.pumpAndSettle();
    expect(copied, kMcpRemoteAgentPrompt);
    expect(find.byKey(const Key('mcp-prompt-dialog')), findsNothing);
    expect(find.text('已复制 MCP 配置编写提示词'), findsOneWidget);
  });

  testWidgets('生成扩展应用导入提示词的系统提示词：可查看 / 复制', (tester) async {
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    late AppState state;
    await tester.runAsync(() async {
      state = await buildState();
    });
    await pageWith(tester, state);

    await tester.tap(find.byKey(const Key('extension-prompt-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('生成导入提示词的系统提示词'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ext-import-system-prompt-dialog')), findsOneWidget);
    final body = tester.widget<SelectableText>(
      find.byKey(const Key('ext-import-system-prompt-text')),
    );
    expect(body.data, kExtensionAgentImportSystemPrompt);
    expect(body.data, contains('mcpServers'));
    expect(body.data, contains('典型流程'));

    await tester.tap(find.byKey(const Key('ext-import-system-prompt-copy')));
    await tester.pumpAndSettle();
    expect(copied, kExtensionAgentImportSystemPrompt);
    expect(find.text('已复制生成扩展应用导入提示词的系统提示词'), findsOneWidget);
  });

  testWidgets('mcp.json 导入弹窗可打开编写提示词；「导入并部署」会同步工具清单并启用', (tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await buildState();
    });
    state.extensionHub.sessionFactory =
        (ExtensionApp app, Map<String, String> values) async => _FakeSession();
    await pageWith(tester, state);

    await tester.tap(find.byKey(const Key('extension-import-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('从 MCP 配置导入（mcp.json）'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mcp-import-dialog')), findsOneWidget);

    await tester.tap(find.byKey(const Key('mcp-prompt-open')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mcp-prompt-dialog')), findsOneWidget);
    await tester.tap(find.byKey(const Key('mcp-prompt-close')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('mcp-import-text')),
      kMcpStdioAgentPromptExample,
    );
    await tapIO(tester, find.byKey(const Key('mcp-import-parse')));
    expect(find.byKey(const Key('mcp-import-entry-amap')), findsOneWidget);

    // 「导入并部署」链式真实 I/O（建扩展 → 写保管库 → 同步工具 → 写盘）：
    // 按结果轮询推进假时钟 + 真实事件循环，比固定轮数稳。
    await tester.tap(find.byKey(const Key('mcp-import-deploy')));
    for (var round = 0; round < 40; round++) {
      await tester.pump(const Duration(milliseconds: 60));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      if (state.extensions.isNotEmpty &&
          state.extensions.single.tools.any((tool) => tool.enabled)) {
        break;
      }
    }
    await tester.pumpAndSettle();

    expect(state.extensions, hasLength(1));
    final app = state.extensions.single;
    expect(app.tools.map((tool) => tool.name), contains('maps_geo'));
    expect(app.tools.single.enabled, isTrue, reason: '部署后工具应启用');
    // 收尾：断开会取消空闲回收定时器。
    await tester.runAsync(() => state.extensionHub.disconnect(app));
  });

  testWidgets('HTTP API 编辑器：从接口文档一键填充后不报错（无 ListTile 断言 / 无 RenderFlex 溢出）', (tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await buildState();
    });
    // 窄一点的窗口：固定宽度的行会在这里 RenderFlex 溢出（回归点）。
    tester.view.physicalSize = const Size(640, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: MaterialApp(theme: testTheme(), home: const ExtensionEditorPage()),
      ),
    );
    await tester.pumpAndSettle();

    // 切到 HTTP API 封装
    await tester.tap(find.text('HTTP API 封装'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('ext-http-doc-fill')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('http-doc-text')),
      '应用地址：https://qua.kmmbkj.cn/\n'
      'API Key：$_secret\n'
      '鉴权：所有请求带请求头 X-API-Key: $_secret\n'
      '- 问卷列表：GET https://qua.kmmbkj.cn/admin/api/questionnaires\n'
      '- 单份问卷：GET https://qua.kmmbkj.cn/admin/api/questionnaires/{slug}\n'
      '- 上传新问卷：POST https://qua.kmmbkj.cn/admin/import\n'
      '  body: {"slug": "<标识>", "content": "<整份 md，含 YAML front matter>"}\n',
    );
    await tester.tap(find.byKey(const Key('http-doc-parse')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('http-doc-apply')));
    // 填充里有保管库写入（真实 I/O）：假时钟与真实事件循环交替推进。
    for (var round = 0; round < 8; round++) {
      await tester.pump(const Duration(milliseconds: 40));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
    }
    await tester.pumpAndSettle();

    // 填充到位
    expect(state.extensionVault['QUA_API_KEY'], _secret);
    expect(find.byKey(const Key('endpoint-name-0')), findsOneWidget);
    // 帧内异常：既没有 ListTile 断言，也没有 RenderFlex 溢出
    expect(tester.takeException(), isNull);

    // 往下滚：把后两个接口卡与槽位卡都建出来再看一次异常
    for (var i = 0; i < 4; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '滚动第 $i 屏出现异常');
    }
    expect(find.byKey(const Key('slot-secret-QUA_API_KEY')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('「发给 Agent 的说明（全部）」弹窗：HTTP 接口说明 / 使用说明 / schema / 密钥脱敏', (tester) async {
    late AppState state;
    await tester.runAsync(() async {
      state = await buildState();
      await state.createExtension(
        ExtensionApp(
          id: 's1',
          slug: 'demo',
          name: '演示 API',
          guide: '先查列表 → 再上传',
          kind: ExtensionKind.httpApi,
          url: 'https://api.example.com',
          headers: const <String, String>{'X-API-Key': '\${$_var}'},
          slots: <EnvSlot>[EnvSlot(name: _var)],
          tools: <ExtensionToolState>[
            ExtensionToolState(
              name: 'list',
              description: '问卷列表（回显 key=$_secret）',
              enabled: true,
              httpMethod: 'GET',
              urlTemplate: '/v1/list',
            ),
            ExtensionToolState(
              name: 'upload',
              description: '上传问卷',
              enabled: true,
              httpMethod: 'POST',
              urlTemplate: '/v1/import/{slug}',
              params: <HttpParamSpec>[
                HttpParamSpec(name: 'slug', location: kHttpParamPath, description: '标识'),
                HttpParamSpec(name: 'api_key', location: kHttpParamQuery, required: false),
              ],
            ),
          ],
        ),
      );
      await state.setExtensionSlotValue(_var, _secret);
      state.extensionHub.notifyChanged();
    });
    await pageWith(tester, state);

    expect(find.byKey(const Key('ext-tools-spec-all')), findsOneWidget);
    await tapIO(tester, find.byKey(const Key('ext-tools-spec-all')));

    final dialog = find.byKey(const Key('tools-spec-all-dialog'));
    expect(dialog, findsOneWidget);
    final text = <String>[
      for (final widget in tester.widgetList<SelectableText>(
        find.descendant(of: dialog, matching: find.byType(SelectableText)),
      ))
        widget.data ?? '',
      for (final widget in tester.widgetList<Text>(
        find.descendant(of: dialog, matching: find.byType(Text)),
      ))
        widget.data ?? '',
    ].join('\n');
    // 工具名 + 最终说明（含 HTTP 行）+ 使用说明 + schema
    expect(text, contains('demo__list'));
    expect(text, contains('demo__upload'));
    expect(text, contains('HTTP GET /v1/list'));
    expect(text, contains('HTTP POST /v1/import/{slug}'));
    expect(text, contains('上传问卷'));
    // 使用说明在弹窗顶部只显示一次（每个工具的说明里也会带上它）
    expect(text, contains('使用说明（随每个工具一起发）'));
    expect(text, contains('先查列表 → 再上传'));
    expect(text, contains('"slug"'));
    expect(text, contains('标识'));
    // 鉴权字段从 schema 剔除；说明里回显的密钥被脱敏
    expect(text.contains('"api_key"'), isFalse);
    expect(text.contains(_secret), isFalse);
    expect(text, contains('‹已脱敏:$_var›'));
    expect(text, contains('已从模型可见的 schema 中剔除：api_key'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('HTTP API 封装：详情页显示接口行与「编辑接口」，没有「同步工具清单」', (tester) async {
    late AppState state;
    late ExtensionApp app;
    await tester.runAsync(() async {
      state = await buildState();
      app = await state.createExtension(
        ExtensionApp(
          id: 'h9',
          slug: 'demo',
          name: '演示 API',
          kind: ExtensionKind.httpApi,
          url: 'https://api.example.com',
          tools: <ExtensionToolState>[
            ExtensionToolState(
              name: 'geo',
              description: '地址转经纬度',
              enabled: true,
              httpMethod: 'GET',
              urlTemplate: '/v1/geo/{city}',
              params: <HttpParamSpec>[
                HttpParamSpec(name: 'city', location: kHttpParamPath),
              ],
            ),
          ],
        ),
      );
      state.extensionHub.notifyChanged();
    });
    await pageWith(tester, state);
    expect(find.byKey(const Key('ext-row-h9')), findsOneWidget);
    // 选中该行（唯一一条，默认已选中）
    expect(find.textContaining('GET /v1/geo/{city}'), findsOneWidget);
    expect(find.byKey(const Key('ext-edit-endpoints')), findsOneWidget);
    expect(find.byKey(const Key('ext-sync-tools')), findsNothing);
    expect(app.kind, ExtensionKind.httpApi);
  });
}
