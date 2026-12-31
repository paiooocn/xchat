import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/agent/mcp/extension_hub.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/data/extension_repository.dart';
import 'package:xchat/models/extension_app.dart';

void main() {
  late Directory root;
  late ExtensionHub hub;
  late HttpServer server;
  late ExtensionApp app;
  late List<String> requested;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('xchat-readonly-grants');
    hub = ExtensionHub(repository: ExtensionRepository(
      await AppPaths.init(overrideRoot: root.path),
    ));
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    requested = [];
    server.listen((request) async {
      requested.add('${request.method} ${request.uri.path}');
      final response = request.response;
      if (request.uri.path == '/redirect') {
        await response.redirect(Uri.parse('/image'));
        return;
      }
      if (request.uri.path == '/binary' || request.uri.path == '/image') {
        response.headers.contentType = ContentType.binary;
        response.add([0xff, 0x01, 0x00]);
      } else {
        response.headers.contentType = ContentType.json;
        if (request.method != 'HEAD') {
          response.write('{"image":"http://127.0.0.1:${server.port}/image","ok":true}');
        }
      }
      await response.close();
    });
    app = ExtensionApp(
      id: 'http', slug: 'query', name: '查询',
      kind: ExtensionKind.httpApi,
      url: 'http://127.0.0.1:${server.port}',
      tools: [
        ExtensionToolState(
          name: 'text', enabled: true, urlTemplate: '/text',
          imageResultPaths: ['image'],
        ),
        ExtensionToolState(
          name: 'binary', enabled: true, urlTemplate: '/binary',
        ),
        ExtensionToolState(
          name: 'head', enabled: true, urlTemplate: '/text',
          httpMethod: 'HEAD',
        ),
        ExtensionToolState(
          name: 'redirect', enabled: true, urlTemplate: '/redirect',
        ),
        ExtensionToolState(
          name: 'post', enabled: true, urlTemplate: '/post',
          httpMethod: 'POST',
        ),
        ExtensionToolState(
          name: 'template', enabled: true, urlTemplate: '/text',
          bodyTemplate: '{"x":1}',
        ),
        ExtensionToolState(
          name: 'body_param', enabled: true, urlTemplate: '/text',
          params: [HttpParamSpec(name: 'x', location: kHttpParamBody)],
        ),
        ExtensionToolState(
          name: 'script', enabled: true, urlTemplate: '/text',
          execMode: kExtExecScript,
        ),
      ],
    );
    hub.apps = [app];
  });

  tearDown(() async {
    hub.dispose();
    await server.close(force: true);
    await root.delete(recursive: true);
  });

  ExtensionToolBundle build({bool restricted = true}) => hub.buildTools(
    sessionTools: [
      for (final extension in hub.apps) ...extension.offeredModelToolNames,
    ],
    sandbox: root.path,
    sessionId: 'worker',
    allowFileWrites: !restricted,
  );

  Future<String> invoke(ExtensionToolBundle bundle, String name) async =>
      (await bundle.tools.singleWhere(
        (tool) => tool.name == app.modelToolName(name),
      ).call(<String, Object?>{})) as String;

  test('read-only registry admits only ordinary body-free GET/HEAD', () async {
    hub.apps.add(ExtensionApp(
      id: 'remote', slug: 'remote', name: 'Remote',
      kind: ExtensionKind.mcpRemote,
      url: 'http://127.0.0.1:${server.port}/mcp',
      tools: [ExtensionToolState(name: 'find', enabled: true)],
    ));
    final restricted = build();
    expect(
      restricted.tools.map((t) => t.name),
      unorderedEquals([
        for (final name in ['text', 'binary', 'head', 'redirect'])
          app.modelToolName(name),
      ]),
    );
    expect(build(restricted: false).tools, hasLength(9));
    // A textual GET result is usable, but no secondary image fetch or save.
    expect(await invoke(restricted, 'text'), contains('"ok":true'));
    expect(await invoke(restricted, 'text'), contains('"ok":true'));
    // Usage counters do not invalidate an otherwise unchanged registration.
    expect(app.tools.first.calls, 2);
    expect(await invoke(restricted, 'head'), isEmpty);
    expect(await invoke(restricted, 'binary'), contains('不允许保存二进制响应'));
    expect(await invoke(restricted, 'redirect'), contains('调用失败（HTTP'));
    expect(requested, [
      'GET /text', 'GET /text', 'HEAD /text', 'GET /binary', 'GET /redirect',
    ]);
    expect(restricted.takeImages(), isEmpty);
    expect(await Directory('${root.path}/downloads').exists(), isFalse);

    // Ordinary chat retains automatic binary saving by default.
    final ordinary = build(restricted: false);
    expect(await invoke(ordinary, 'binary'), contains('已保存二进制响应'));
    expect(await Directory('${root.path}/downloads').exists(), isTrue);
  });

  test('registered handler fails closed when app, tool or session changes', () async {
    Future<void> check(void Function() change, void Function() restore) async {
      final old = build();
      change();
      try {
        expect(await invoke(old, 'text'), contains('定义或授权已改变'));
        expect(requested, isEmpty);
      } finally {
        restore();
      }
    }
    final tool = app.tools.first;
    await check(() => app.enabled = false, () => app.enabled = true);
    await check(() => tool.enabled = false, () => tool.enabled = true);
    await check(() => tool.gone = true, () => tool.gone = false);
    await check(() => tool.httpMethod = 'POST', () => tool.httpMethod = 'GET');
    await check(() => tool.urlTemplate = '/new', () => tool.urlTemplate = '/text');
    await check(
      () => hub.setSessionToolDisabled('worker', app.modelToolName('text'), true),
      () => hub.setSessionToolDisabled('worker', app.modelToolName('text'), false),
    );
    await check(
      () => hub.apps = [ExtensionApp.fromJson(app.toJson())!],
      () => hub.apps = [app],
    );
    await check(() => app.tools.remove(tool), () => app.tools.insert(0, tool));
    expect(await invoke(build(), 'text'), contains('"ok":true'));
    expect(requested, ['GET /text']);
  });
}
