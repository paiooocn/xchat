import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/data/config_repository.dart';
import 'package:xchat/data/index_repository.dart';
import 'package:xchat/data/project_repository.dart';
import 'package:xchat/data/session_repository.dart';
import 'package:xchat/data/template_repository.dart';
import 'package:xchat/models/extension_app.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/session_message.dart';
import 'package:xchat/state/app_state.dart';

/// 回归：`AppState.controllerFor` 忘了把 `extensionHub` 注入 `SessionController`
/// ⇒ `AgentEngine.extensions == null` ⇒ 会话 `<tools>` 里勾了扩展工具，模型也**看不到**、
/// 不会调用（用户实测：「输入『扩展应用:问卷web, 列出所有问卷』，模型没有触发工具调用」）。
///
/// 这里跑一整轮真链路（本地假 OpenAI 服务 + 本地假问卷 API）：
/// ① 模型请求里必须带扩展工具的 definition；② 模型发出 tool_call 后扩展真的被 HTTP 调用
/// （带注入的 `X-API-Key`）；③ 工具结果回给模型；④ 最终回答落进会话。
void main() {
  // 注意：不要 `TestWidgetsFlutterBinding.ensureInitialized()` —— 它会把
  // `HttpOverrides.global` 换成假客户端（所有真实请求返回 400），而这一例要
  // 真的连本地 HttpServer（假 OpenAI 服务 + 假问卷 API）。
  late Directory root;
  late AppPaths paths;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('xchat_ext_wiring');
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

  test('会话勾选的扩展工具真的注册给模型：模型请求带 tools → 调用扩展 → 结果回给模型', () async {
    const toolModelName = 'qua__admin_api_questionnaires';
    const secret = 'test-secret-key-123456';

    final llmTools = <Map<String, Object?>>[];
    var apiCalls = 0;
    String? seenApiKey;
    String? toolResultContent;

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      if (request.uri.path == '/v1/chat/completions') {
        final payload = (jsonDecode(body) as Map).cast<String, Object?>();
        final messages = (payload['messages'] as List? ?? const <Object?>[])
            .map((m) => (m as Map).cast<String, Object?>())
            .toList();
        final toolMessages = messages.where((m) => m['role'] == 'tool').toList();
        request.response.headers.set('content-type', 'text/event-stream');
        if (toolMessages.isEmpty) {
          llmTools
            ..clear()
            ..addAll(
              (payload['tools'] as List? ?? const <Object?>[])
                  .map((t) => (t as Map).cast<String, Object?>()),
            );
          // 第一轮：模型发出对扩展工具的调用
          request.response.add(utf8.encode('data: ${jsonEncode(<String, Object?>{
                'choices': <Object?>[
                  <String, Object?>{
                    'index': 0,
                    'delta': <String, Object?>{
                      'tool_calls': <Object?>[
                        <String, Object?>{
                          'index': 0,
                          'id': 'call_1',
                          'type': 'function',
                          'function': <String, Object?>{
                            'name': toolModelName,
                            'arguments': '{}',
                          },
                        },
                      ],
                    },
                  },
                ],
              })}\n\n'));
          request.response.add(utf8.encode('data: ${jsonEncode(<String, Object?>{
                'choices': <Object?>[
                  <String, Object?>{'index': 0, 'delta': <String, Object?>{}, 'finish_reason': 'tool_calls'},
                ],
              })}\n\n'));
        } else {
          toolResultContent = '${toolMessages.last['content'] ?? ''}';
          // 第二轮：模型看到工具结果后给最终答复
          request.response.add(utf8.encode('data: ${jsonEncode(<String, Object?>{
                'choices': <Object?>[
                  <String, Object?>{'index': 0, 'delta': <String, Object?>{'content': '共 1 份问卷：demo-1'}},
                ],
              })}\n\n'));
          request.response.add(utf8.encode('data: ${jsonEncode(<String, Object?>{
                'choices': <Object?>[
                  <String, Object?>{'index': 0, 'delta': <String, Object?>{}, 'finish_reason': 'stop'},
                ],
              })}\n\n'));
        }
        request.response.add(utf8.encode('data: [DONE]\n\n'));
        await request.response.close();
        return;
      }
      // 扩展的 HTTP 接口
      if (request.uri.path == '/admin/api/questionnaires') {
        apiCalls++;
        seenApiKey = request.headers.value('x-api-key');
        request.response.headers.contentType = ContentType.json;
        request.response.add(utf8.encode(jsonEncode(<String, Object?>{
          'questionnaires': <Object?>[
            <String, Object?>{'slug': 'demo-1', 'title': '测试问卷'},
          ],
        })));
        await request.response.close();
        return;
      }
      request.response.statusCode = 404;
      await request.response.close();
    });

    final state = await buildState();
    state.config.providers.add(ProviderConfig(
      id: 'p1',
      name: '本地假模型',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      apiKey: 'test',
      models: const <String>['m1'],
    ));
    state.config.currentProviderId = 'p1';
    state.config.currentModel = 'm1';

    await state.createExtension(ExtensionApp(
      id: 'qua-id',
      slug: 'qua',
      name: '问卷web',
      kind: ExtensionKind.httpApi,
      url: 'http://127.0.0.1:${server.port}',
      headers: const <String, String>{'X-API-Key': r'${QUA_API_KEY}'},
      slots: <EnvSlot>[EnvSlot(name: 'QUA_API_KEY')],
      tools: <ExtensionToolState>[
        ExtensionToolState(
          name: 'admin_api_questionnaires',
          description: '问卷列表',
          enabled: true,
          httpMethod: 'GET',
          urlTemplate: '/admin/api/questionnaires',
        ),
      ],
    ));
    await state.setExtensionSlotValue('QUA_API_KEY', secret);

    final session = await state.createSession(
      title: '试扩展',
      providerId: 'p1',
      model: 'm1',
      tools: const <String>[toolModelName],
    );
    final controller = state.controllerFor(session.id);

    // ★ 回归点：以前这里永远是 null（AppState 没注入），模型拿不到扩展工具
    expect(controller.extensions, isNotNull);
    expect(controller.extensions!.apps, hasLength(1));

    controller.approvalHandler = (tool, arguments, note) async => true;
    await controller.send('扩展应用:问卷web, 列出所有问卷');

    // ① 模型请求里带着扩展工具的 definition
    expect(llmTools, isNotEmpty, reason: 'LLM 请求里没有 tools（扩展工具没注册进去）');
    final fn = (llmTools.first['function'] as Map).cast<String, Object?>();
    expect(fn['name'], toolModelName);
    expect('${fn['description']}', contains('HTTP GET /admin/api/questionnaires'));
    expect('${fn['description']}', contains('问卷列表'));
    final properties = ((fn['parameters'] as Map)['properties'] as Map?) ?? const {};
    expect(properties.containsKey('api_key'), isFalse);

    // ② 扩展真的被 HTTP 调用，且鉴权头是宿主注入的（不是模型给的参数）
    expect(apiCalls, 1);
    expect(seenApiKey, secret);

    // ③ 工具结果回给模型 ④ 最终回答落进会话
    expect(toolResultContent, contains('demo-1'));
    expect(toolResultContent, isNot(contains(secret)));

    final last = session.messages.last;
    expect(last.role, MessageRole.assistant);
    expect(last.content, contains('共 1 份问卷：demo-1'));
    expect(session.toolCalls, 1);
    expect(controller.error, isNull);
  });
}
