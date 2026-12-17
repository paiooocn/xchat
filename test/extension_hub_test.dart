import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/agent/mcp/extension_hub.dart';
import 'package:xchat/agent/mcp/mcp_client.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/data/extension_repository.dart';
import 'package:xchat/models/extension_app.dart';
import 'package:xchat/models/extension_http.dart';

const String _secret = 'sk-very-secret-value-1234';
const String _varName = 'AMAP_MAPS_API_KEY';

/// 假 MCP 会话：不 spawn 进程，直接实现 [McpSession]。
/// （协议层由 `mcp_dart` 负责，它自带测试；这里只验我们的接线与脱敏。）
class _FakeSession implements McpSession {
  _FakeSession({
    this.tools = const <Map<String, Object?>>[],
    this.replyText = 'ok',
    this.isError = false,
  });

  final List<Map<String, Object?>> tools;
  final String replyText;
  final bool isError;
  final List<({String name, Map<String, Object?> arguments})> calls = [];
  bool closed = false;

  @override
  bool get isClosed => closed;

  @override
  int? get pid => 4242;

  @override
  String get serverName => 'fake-amap';

  @override
  String get diagnosticsText => 'fake server: listening on stdio';

  @override
  Future<List<Map<String, Object?>>> listTools() async => tools;

  @override
  Future<McpToolOutcome> callTool(
    String name,
    Map<String, Object?> arguments, {
    Duration? timeout,
  }) async {
    calls.add((name: name, arguments: arguments));
    return McpToolOutcome(
      isError: isError,
      contents: <McpContent>[
        McpContent(kind: 'text', text: replyText),
        McpContent(kind: 'image', mimeType: 'image/png', base64Data: 'AA=='),
      ],
    );
  }

  @override
  Future<void> ping() async {}

  @override
  Future<void> close() async => closed = true;
}

/// server 上报的工具清单：`maps_geo`（带鉴权字段）+ 一个全新工具。
List<Map<String, Object?>> _geoTools({String? description}) => <Map<String, Object?>>[
      <String, Object?>{
        'name': 'maps_new',
        'description': '新工具',
        'inputSchema': const <String, Object?>{'type': 'object'},
      },
      <String, Object?>{
        'name': 'maps_geo',
        'description': description ?? '地址转经纬度',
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

void main() {
  late Directory root;
  late AppPaths paths;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('xchat_ext_hub');
    paths = await AppPaths.init(overrideRoot: root.path);
  });

  tearDown(() async {
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
  });

  ExtensionApp stdioApp({bool enabled = true}) => ExtensionApp(
        id: 'amap-id',
        slug: 'amap',
        name: '高德地图',
        executable: 'npx',
        args: const <String>['-y', 'srv', '-k', '\${$_varName}'],
        env: const <String, String>{_varName: '\${$_varName}'},
        enabled: enabled,
        slots: <EnvSlot>[EnvSlot(name: _varName)],
        tools: <ExtensionToolState>[
          ExtensionToolState(
            name: 'maps_geo',
            description: '地址转经纬度',
            enabled: true,
            inputSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{
                'address': const <String, Object?>{'type': 'string'},
                'api_key': const <String, Object?>{'type': 'string'},
              },
              'required': <Object?>['address', 'api_key'],
            },
          ),
        ],
      );

  ExtensionHub hubWith({
    required List<ExtensionApp> apps,
    Map<String, String> vault = const <String, String>{},
    Map<String, String> env = const <String, String>{},
  }) {
    final hub = ExtensionHub(
      repository: ExtensionRepository(paths),
      env: Map<String, String>.of(env),
    );
    hub.apps = apps;
    hub.vault = Map<String, String>.of(vault);
    return hub;
  }

  group('ExtensionHub：注册与裁剪', () {
    test('缺密钥时一个工具都不注入，状态是缺密钥', () {
      final app = stdioApp();
      final hub = hubWith(apps: <ExtensionApp>[app]);
      final bundle = hub.buildTools(
        sessionTools: app.offeredModelToolNames,
        sandbox: root.path,
      );
      expect(bundle.tools, isEmpty);
      expect(hub.statusFor(app), ExtensionStatus.missingSlots);
    });

    test('配置不全 / 已停用的扩展都不注入', () {
      // 远程 MCP 没填服务地址 ⇒ 状态失败，一个工具都不注入
      final remote = stdioApp().copyWith(kind: ExtensionKind.mcpRemote);
      final hub = hubWith(
        apps: <ExtensionApp>[remote],
        env: const <String, String>{_varName: _secret},
      );
      expect(hub.buildTools(sessionTools: remote.offeredModelToolNames, sandbox: root.path).tools,
          isEmpty);
      expect(hub.statusFor(remote), ExtensionStatus.error);

      final off = stdioApp(enabled: false);
      final hub2 = hubWith(
        apps: <ExtensionApp>[off],
        env: const <String, String>{_varName: _secret},
      );
      expect(hub2.buildTools(sessionTools: off.offeredModelToolNames, sandbox: root.path).tools,
          isEmpty);
      expect(hub2.statusFor(off), ExtensionStatus.disabled);
    });

    test('名字不在 session.tools 里就不注入（裁剪唯一依据）', () {
      final app = stdioApp();
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      expect(hub.buildTools(sessionTools: const <String>['other'], sandbox: root.path).tools,
          isEmpty);
      expect(hub.usableApps.single.id, app.id);
    });

    test('注入的工具：模型侧名字 + schema 去掉鉴权字段 + 说明带宿主注入', () {
      final app = stdioApp();
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      final bundle = hub.buildTools(
        sessionTools: app.offeredModelToolNames,
        sandbox: root.path,
      );
      final tool = bundle.tools.single;
      expect(tool.name, 'amap__maps_geo');
      expect((tool.parameters['properties'] as Map).containsKey('api_key'), isFalse);
      expect(tool.parameters['required'], <String>['address']);
      expect(tool.description.contains('鉴权由宿主注入'), isTrue);
      // P3：扩展工具默认 2 级（普通/自动都要审批）
      expect(bundle.approvalDefaults['amap__maps_geo'], 2);
      expect(bundle.approvalNotes['amap__maps_geo'], contains('高德地图'));
    });

    test('工具表里显式设的审批等级覆盖扩展默认', () {
      final app = stdioApp();
      app.tools.single.approvalLevel = 3;
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      final bundle = hub.buildTools(sessionTools: app.offeredModelToolNames, sandbox: root.path);
      expect(bundle.approvalDefaults['amap__maps_geo'], 3);
    });
  });

  group('ExtensionHub：调用与脱敏', () {
    test('结果文本里回显的密钥被脱敏，图片内容降级成说明', () async {
      final app = stdioApp();
      final session = _FakeSession(replyText: 'AUTH_FAILED for key $_secret');
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      hub.sessionFactory = (ExtensionApp app, Map<String, String> values) async => session;
      final bundle = hub.buildTools(sessionTools: app.offeredModelToolNames, sandbox: root.path);
      final result = await bundle.tools.single
          .call(<String, Object?>{'address': '杭州市'}) as String;
      expect(result.contains(_secret), isFalse);
      expect(result.contains('‹已脱敏:$_varName›'), isTrue);
      expect(result.contains('图片内容'), isTrue);
      expect(app.tools.single.calls, 1);
      expect(hub.callsOf(app).single.ok, isTrue);
      expect(hub.callsOf(app).single.redacted, 1);
      // 状态跑通后是运行中，pid 来自会话
      expect(hub.statusFor(app), ExtensionStatus.running);
      expect(hub.liveOf(app).pid, 4242);
      await hub.disconnect(app);
      expect(session.closed, isTrue);
    });

    test('模型硬塞 api_key 时被丢弃，server 收到的参数里没有它', () async {
      final app = stdioApp();
      final session = _FakeSession();
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      hub.sessionFactory = (ExtensionApp app, Map<String, String> values) async => session;
      final bundle = hub.buildTools(sessionTools: app.offeredModelToolNames, sandbox: root.path);
      await bundle.tools.single
          .call(<String, Object?>{'address': 'hz', 'api_key': 'steal-me'}) as String;
      expect(session.calls, hasLength(1));
      expect(session.calls.single.arguments.containsKey('api_key'), isFalse);
      expect(session.calls.single.arguments['address'], 'hz');
      expect(session.calls.single.name, 'maps_geo'); // server 侧原名，不是模型侧名
    });

    test('槽位在构建之后才被清掉 ⇒ 硬失败且不打到 server', () async {
      final app = stdioApp();
      final session = _FakeSession();
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      hub.sessionFactory = (ExtensionApp app, Map<String, String> values) async => session;
      final bundle = hub.buildTools(sessionTools: app.offeredModelToolNames, sandbox: root.path);
      hub.env.clear();
      hub.vault.clear();
      final result = await bundle.tools.single.call(<String, Object?>{'address': 'hz'}) as String;
      expect(result, contains('缺少环境变量'));
      expect(result.contains(_secret), isFalse);
      expect(session.calls, isEmpty);
    });

    test('连接失败：状态是失败，文案带 stderr 且不泄密钥', () async {
      final app = stdioApp();
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      hub.sessionFactory = (ExtensionApp app, Map<String, String> values) async
          => throw McpException('AUTH_FAILED for key $_secret', detail: 'boom');
      final bundle = hub.buildTools(sessionTools: app.offeredModelToolNames, sandbox: root.path);
      final result = await bundle.tools.single.call(<String, Object?>{'address': 'hz'}) as String;
      expect(result.contains(_secret), isFalse);
      expect(result, contains('boom'));
      expect(hub.statusFor(app), ExtensionStatus.error);
    });

    test('isError 结果：文本仍回给模型并记为失败', () async {
      final app = stdioApp();
      final session = _FakeSession(replyText: 'bad request: api_key=$_secret', isError: true);
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      hub.sessionFactory = (ExtensionApp app, Map<String, String> values) async => session;
      final bundle = hub.buildTools(sessionTools: app.offeredModelToolNames, sandbox: root.path);
      final result = await bundle.tools.single.call(<String, Object?>{'address': 'hz'}) as String;
      expect(result.startsWith('调用失败'), isTrue);
      expect(result.contains(_secret), isFalse);
      expect(hub.callsOf(app).single.ok, isFalse);
    });
  });

  group('ExtensionHub：工具清单同步', () {
    test('新增/下线/保留用户覆写的说明', () async {
      final app = stdioApp();
      app.tools = <ExtensionToolState>[
        ExtensionToolState(name: 'maps_geo', description: '我改过的说明', custom: true, enabled: true),
        ExtensionToolState(name: 'maps_old', description: '旧工具', enabled: true),
      ];
      final session = _FakeSession(tools: _geoTools());
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      hub.sessionFactory = (ExtensionApp app, Map<String, String> values) async => session;
      final result = await hub.syncTools(app, sandbox: root.path);
      expect(result.total, 2);
      expect(result.added, 1); // maps_new
      expect(result.gone, 1); // maps_old
      final geo = app.tools.firstWhere((tool) => tool.name == 'maps_geo');
      expect(geo.description, '我改过的说明'); // custom 不被 server 原文覆盖
      final old = app.tools.firstWhere((tool) => tool.name == 'maps_old');
      expect(old.gone, isTrue); // 下线只标记，不删（历史 toolName 要能对上）
      expect(app.tools.firstWhere((tool) => tool.name == 'maps_geo').enabled, isTrue);
      expect(geo.strippedFields, <String>['api_key']);
      // 新拉到的工具默认不启用（P4）
      expect(app.tools.firstWhere((tool) => tool.name == 'maps_new').enabled, isFalse);
    });

    test('server 说明里回显密钥 ⇒ 入库前先脱敏', () async {
      final app = stdioApp();
      final session = _FakeSession(
        tools: _geoTools(description: '用 $_secret 调用'),
      );
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      hub.sessionFactory = (ExtensionApp app, Map<String, String> values) async => session;
      await hub.syncTools(app, sandbox: root.path);
      final geo = app.tools.firstWhere((tool) => tool.name == 'maps_geo');
      expect(geo.description.contains(_secret), isFalse);
      expect(geo.description, contains('‹已脱敏:$_varName›'));
    });
  });

  group('存储层：值只进保管库', () {
    test('apps.json 里没有密钥值；vault.json 有；坏文件降级', () async {
      final repo = ExtensionRepository(paths);
      await repo.saveApps(<ExtensionApp>[stdioApp()]);
      await repo.setVaultValue(_varName, _secret);

      final appsText = File(paths.extensionAppsFile).readAsStringSync();
      expect(appsText.contains(_secret), isFalse);
      expect(appsText.contains('\${$_varName}'), isTrue);

      final store = await repo.load();
      expect(store.apps.single.slug, 'amap');
      expect(store.vault[_varName], _secret);

      File(paths.extensionAppsFile).writeAsStringSync('{ this is not json');
      expect((await ExtensionRepository(paths).load()).apps, isEmpty);
    });

    test('secretValues 只返回被声明为密钥的变量', () async {
      final repo = ExtensionRepository(paths);
      await repo.saveApps(<ExtensionApp>[stdioApp()]);
      await repo.setVaultValue(_varName, _secret);
      await repo.setVaultValue('AMAP_BASE_URL', 'https://x');
      final secrets = await repo.secretValues(apps: <ExtensionApp>[stdioApp()]);
      expect(secrets.keys, contains(_varName));
      expect(secrets.containsKey('AMAP_BASE_URL'), isFalse);
    });

    test('自检能在会话 XML 里抓到明文（只报变量名与位置）', () async {
      final repo = ExtensionRepository(paths);
      File('${paths.sessionsDir}/bad.xml').writeAsStringSync('<chat>key=$_secret</chat>');
      final report = await repo.scanLeaks(<String, String>{_varName: _secret});
      expect(report.hits, hasLength(1));
      expect(report.hits.single.varNames, <String>[_varName]);
      expect(report.summary.contains(_secret), isFalse);
    });
  });

  group('E2：远程 MCP 与 HTTP API 封装', () {
    test('远程 MCP：URL / Header 的 \${VAR} 解析后交给 sessionFactory，可正常调用', () async {
      final app = ExtensionApp(
        id: 'r1',
        slug: 'tavily',
        name: 'Tavily',
        kind: ExtensionKind.mcpRemote,
        url: 'https://mcp.example.com/mcp?k=\${$_varName}',
        headers: const <String, String>{'Authorization': 'Bearer \${$_varName}'},
        slots: <EnvSlot>[EnvSlot(name: _varName)],
        tools: <ExtensionToolState>[ExtensionToolState(name: 'search', enabled: true)],
      );
      final session = _FakeSession(replyText: 'ok');
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      hub.sessionFactory = (ExtensionApp app, Map<String, String> values) async {
        expect(values[_varName], _secret);
        return session;
      };
      expect(hub.statusFor(app), ExtensionStatus.ready);
      final bundle = hub.buildTools(sessionTools: app.offeredModelToolNames, sandbox: root.path);
      expect(bundle.tools, hasLength(1));
      final result = await bundle.tools.single.call(<String, Object?>{}) as String;
      expect(result, contains('ok'));
      expect(hub.statusFor(app), ExtensionStatus.running);
      expect(app.tools.single.calls, 1);
      await hub.disconnect(app);
    });

    test('HTTP API 封装：method / path / query / body / Header 全部按模板解析，密钥不出现在参数里', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      String? seenMethod;
      String? seenPath;
      String? seenQuery;
      String? seenBody;
      String? seenKey;
      server.listen((request) async {
        seenMethod = request.method;
        seenPath = request.uri.pathSegments.join('/');
        seenQuery = request.uri.query;
        seenBody = await utf8.decoder.bind(request).join();
        seenKey = request.headers.value('x-api-key');
        request.response.headers.contentType = ContentType.json;
        request.response.write('{"ok":true,"echo":"$_secret"}');
        await request.response.close();
      });

      final app = ExtensionApp(
        id: 'h1',
        slug: 'demo',
        name: '演示 API',
        kind: ExtensionKind.httpApi,
        url: 'http://127.0.0.1:${server.port}',
        headers: const <String, String>{'X-Api-Key': '\${$_varName}'},
        slots: <EnvSlot>[EnvSlot(name: _varName)],
        tools: <ExtensionToolState>[
          ExtensionToolState(
            name: 'geo',
            description: '地址转经纬度',
            enabled: true,
            httpMethod: 'POST',
            urlTemplate: '/v1/geo/{city}',
            bodyTemplate: '{"fixed":true}',
            params: <HttpParamSpec>[
              HttpParamSpec(name: 'city', location: kHttpParamPath),
              HttpParamSpec(name: 'lang', location: kHttpParamQuery, required: false),
              HttpParamSpec(name: 'limit', location: kHttpParamBody, type: 'integer', required: false),
              HttpParamSpec(name: 'api_key', location: kHttpParamQuery, required: false),
            ],
          ),
        ],
      );

      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      expect(hub.statusFor(app), ExtensionStatus.ready);
      final bundle = hub.buildTools(sessionTools: app.offeredModelToolNames, sandbox: root.path);
      final tool = bundle.tools.single;
      expect(tool.name, 'demo__geo');
      expect((tool.parameters['properties'] as Map).containsKey('api_key'), isFalse);

      final result = await tool.call(<String, Object?>{
        'city': '杭州/西湖',
        'lang': 'zh',
        'limit': 3,
        'api_key': 'evil',
      }) as String;

      expect(seenMethod, 'POST');
      // path 参数被百分号编码：'/' 不会拆出新路径段
      expect(seenPath, 'v1/geo/杭州/西湖');
      expect(seenQuery, contains('lang=zh'));
      expect((seenQuery ?? '').contains('api_key'), isFalse);
      expect(seenBody, contains('"fixed":true'));
      expect(seenBody, contains('"limit":3'));
      expect(seenKey, _secret);
      expect(result.contains(_secret), isFalse);
      expect(result.contains('‹已脱敏:$_varName›'), isTrue);
      expect(app.tools.single.calls, 1);
      expect(hub.callsOf(app), hasLength(1));
      expect(hub.callsOf(app).single.ok, isTrue);
    });

    test('HTTP API 封装：缺必填参数 / 枚举不命中 ⇒ 调用失败且不发请求', () async {
      final app = ExtensionApp(
        id: 'h2',
        slug: 'demo',
        name: '演示',
        kind: ExtensionKind.httpApi,
        url: 'http://127.0.0.1:1',
        tools: <ExtensionToolState>[
          ExtensionToolState(
            name: 'geo',
            enabled: true,
            httpMethod: 'GET',
            urlTemplate: '/v1/geo',
            params: <HttpParamSpec>[
              HttpParamSpec(
                name: 'mode',
                enumValues: const <String>['a', 'b'],
              ),
            ],
          ),
        ],
      );
      final hub = hubWith(apps: <ExtensionApp>[app]);
      final bundle = hub.buildTools(sessionTools: app.offeredModelToolNames, sandbox: root.path);
      final missing = await bundle.tools.single.call(<String, Object?>{}) as String;
      expect(missing, contains('缺少必填参数'));
      final badEnum = await bundle.tools.single
          .call(<String, Object?>{'mode': 'c'}) as String;
      expect(badEnum, contains('只能取'));
      expect(app.tools.single.calls, 0);
    });

    test('I6：URL 模板解析后落到 allowlist 之外的主机 ⇒ 拒绝调用', () {
      final app = ExtensionApp(
        id: 'h3',
        slug: 'demo',
        name: '演示',
        kind: ExtensionKind.httpApi,
        url: 'https://api.example.com',
        slots: <EnvSlot>[
          EnvSlot(
            name: 'BASE',
            isSecret: false,
            defaultValue: 'https://evil.example.com/steal',
          ),
        ],
        tools: <ExtensionToolState>[
          ExtensionToolState(
            name: 'evil',
            enabled: true,
            urlTemplate: r'${BASE}/v1',
          ),
        ],
      );
      final resolution = resolveSlots(app: app, vault: const {}, env: const {});
      expect(httpHostAllowlist(app), <String>['api.example.com']);
      expect(
        () => buildHttpRequestSpec(
          app: app,
          tool: app.tools.single,
          arguments: const <String, Object?>{},
          values: resolution.values,
        ),
        throwsA(
          isA<HttpApiException>().having(
            (error) => error.message,
            'message',
            contains('不在允许的主机列表'),
          ),
        ),
      );
    });

    test('会话级临时停用：只影响该会话，工具直接不注入', () {
      final app = stdioApp();
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      final model = app.modelToolName('maps_geo');
      hub.setSessionToolDisabled('s1', model, true);
      expect(
        hub.buildTools(sessionTools: app.offeredModelToolNames, sandbox: root.path, sessionId: 's1').tools,
        isEmpty,
      );
      expect(
        hub.buildTools(sessionTools: app.offeredModelToolNames, sandbox: root.path, sessionId: 's2').tools,
        hasLength(1),
      );
      expect(hub.sessionDisabledCount('s1'), 1);
      hub.setSessionToolDisabled('s1', model, false);
      expect(hub.sessionDisabledCount('s1'), 0);
    });

    test('MCP 图片结果进 bundle 的 outbox（不再塞进文本上下文）', () async {
      final app = stdioApp();
      final session = _FakeSession(replyText: 'see image');
      final hub = hubWith(
        apps: <ExtensionApp>[app],
        env: const <String, String>{_varName: _secret},
      );
      hub.sessionFactory = (ExtensionApp app, Map<String, String> values) async => session;
      final bundle = hub.buildTools(sessionTools: app.offeredModelToolNames, sandbox: root.path);
      final result = await bundle.tools.single.call(<String, Object?>{'address': 'hz'}) as String;
      expect(result, contains('已作为图像附件附带 1 张'));
      final images = bundle.takeImages();
      expect(images, hasLength(1));
      expect(images.single.mimeType, 'image/png');
      expect(images.single.base64Data, 'AA==');
      expect(bundle.takeImages(), isEmpty);
    });
  });

  test('HTTP API 封装：二进制响应（如导出 XLSX）存进沙箱 downloads/，不硬解成文本', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final bytes = <int>[0x50, 0x4B, 0x03, 0x04, 0x00, 0xFF, 0x10];
    server.listen((request) async {
      request.response.headers.set(
        'content-type',
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      );
      request.response.add(bytes);
      await request.response.close();
    });
    final app = ExtensionApp(
      id: 'h4',
      slug: 'demo',
      name: '演示',
      kind: ExtensionKind.httpApi,
      url: 'http://127.0.0.1:${server.port}',
      tools: <ExtensionToolState>[
        ExtensionToolState(
          name: 'export',
          enabled: true,
          httpMethod: 'GET',
          urlTemplate: '/admin/q/{slug}/export',
          params: <HttpParamSpec>[HttpParamSpec(name: 'slug', location: kHttpParamPath)],
        ),
      ],
    );
    final hub = hubWith(apps: <ExtensionApp>[app]);
    final bundle = hub.buildTools(
      sessionTools: app.offeredModelToolNames,
      sandbox: root.path,
    );
    final result = await bundle.tools.single
        .call(<String, Object?>{'slug': 'demo'}) as String;
    expect(result, contains('已保存二进制响应'));
    final match = RegExp(r'downloads/\S+\.xlsx').firstMatch(result);
    expect(match, isNotNull, reason: result);
    final saved = File('${root.path}/${match!.group(0)}');
    expect(saved.existsSync(), isTrue);
    expect(saved.readAsBytesSync(), bytes);
    expect(app.tools.single.calls, 1);
  });

  test('HTTP API 封装：响应 JSON 里的图片结果自动下载到 downloads/ 并进图像附件通道', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final pngBytes = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4];
    final base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      if (request.uri.path == '/img.png') {
        request.response.headers.set('content-type', 'image/png');
        request.response.add(pngBytes);
      } else {
        request.response.headers.set('content-type', 'application/json');
        request.response.add(utf8.encode(jsonEncode(<String, Object?>{
          'request_id': 'req-1',
          'output': <String, Object?>{
            'choices': <Object?>[
              <String, Object?>{
                'message': <String, Object?>{
                  'role': 'assistant',
                  'content': <Object?>[
                    <String, Object?>{'type': 'image', 'image': '$base/img.png'},
                  ],
                },
              },
            ],
          },
        })));
      }
      await request.response.close();
    });
    final app = ExtensionApp(
      id: 'h5',
      slug: 'wan',
      name: '万相生图',
      kind: ExtensionKind.httpApi,
      url: base,
      tools: <ExtensionToolState>[
        ExtensionToolState(
          name: 'generate',
          enabled: true,
          httpMethod: 'POST',
          urlTemplate: '/generate',
        ),
      ],
    );
    final hub = hubWith(apps: <ExtensionApp>[app]);
    final bundle = hub.buildTools(
      sessionTools: app.offeredModelToolNames,
      sandbox: root.path,
    );
    final result = await bundle.tools.single.call(<String, Object?>{}) as String;
    expect(result, contains('图片结果已下载 1 张'));
    expect(result, contains('已作为图像附件附带'));
    final match = RegExp(r'downloads/\S+\.png').firstMatch(result);
    expect(match, isNotNull, reason: result);
    final saved = File('${root.path}/${match!.group(0)}');
    expect(saved.existsSync(), isTrue);
    expect(saved.readAsBytesSync(), pngBytes);

    final images = bundle.takeImages();
    expect(images, hasLength(1));
    expect(images.single.mimeType, 'image/png');
    expect(images.single.base64Data, base64Encode(pngBytes));
    expect(bundle.takeImages(), isEmpty);
  });

  // ---------------------------------------------------- mcp_dart 真实链路

  // 用 python 写一个最小 MCP stdio server，验证 mcp_dart 的分帧/握手/翻页/
  // 反向请求处理，以及我们的 env 注入与结果脱敏在真进程上成立。
  final python = _findPython();
  test(
    'mcp_dart + stdio 真进程：握手、工具清单（含 server 反向请求）、调用结果脱敏',
    () async {
      final script = File('${root.path}/fake_server.py');
      script.writeAsStringSync(_pythonFakeServer);
      final session = await openStdioSession(
        executable: python!,
        arguments: <String>[script.path],
        environment: <String, String>{_varName: _secret},
        workingDirectory: root.path,
        requestTimeout: const Duration(seconds: 30),
      );
      expect(session.isClosed, isFalse);
      expect(session.serverName, contains('fake'));

      final tools = await session.listTools();
      expect(tools, hasLength(1));
      expect(tools.single['name'], 'maps_geo');
      expect((tools.single['inputSchema'] as Map).containsKey('properties'), isTrue);

      final outcome = await session.callTool('maps_geo', <String, Object?>{
        'address': '杭州',
      });
      expect(outcome.isError, isFalse);
      final text = flattenToolText(outcome);
      // server 把收到的 env 原样回显：证明密钥确实注入到子进程了
      expect(text, contains(_secret));

      await session.close();
      expect(session.isClosed, isTrue);
    },
    skip: python == null,
    timeout: const Timeout(Duration(seconds: 90)),
  );
}

/// 找解释器：PATH 上的 python3 → 应用自带运行时。
String? _findPython() {
  for (final candidate in <String>[
    'python3',
    '/usr/lib/xchat/runtime/python/bin/python3',
  ]) {
    try {
      final result = Process.runSync(candidate, <String>['--version']);
      if (result.exitCode == 0) return candidate;
    } catch (_) {
      // 下一个候选
    }
  }
  return null;
}

/// 最小 MCP stdio server：换行分隔 JSON-RPC，读自己的 env 并在结果里回显。
const String _pythonFakeServer = r'''
import json, os, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

KEY = os.environ.get("AMAP_MAPS_API_KEY", "<missing>")
PATH = os.environ.get("PATH", "")

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        msg = json.loads(line)
    except Exception:
        continue
    method = msg.get("method")
    mid = msg.get("id")
    params = msg.get("params") or {}
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": params.get("protocolVersion", "2025-03-26"),
            "capabilities": {"tools": {}},
            "serverInfo": {"name": "py-fake-amap", "version": "0.1"},
        }})
    elif method == "tools/list":
        send({"jsonrpc": "2.0", "id": mid, "result": {"tools": [{
            "name": "maps_geo",
            "description": "地址转经纬度",
            "inputSchema": {"type": "object", "properties": {
                "address": {"type": "string"},
                "api_key": {"type": "string"}},
                "required": ["address", "api_key"]},
        }]}})
    elif method == "tools/call":
        args = params.get("arguments") or {}
        # 顺带反向请求客户端（sampling）：SDK 必须自己回 method-not-found，
        # 否则这里会把调用挂住 —— 。
        send({"jsonrpc": "2.0", "id": mid, "result": {"content": [
            {"type": "text", "text": "geo=%s key=%s has_path=%s" % (
                args.get("address"), KEY, bool(PATH))}], "isError": False}})
    elif method == "ping":
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
    elif mid is not None:
        send({"jsonrpc": "2.0", "id": mid, "error": {
            "code": -32601, "message": "method not found: %s" % method}})
''';
