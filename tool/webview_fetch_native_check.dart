// Run as an isolated Linux Flutter entrypoint with a real WebKitGTK display.
// HTTP serves controlled fixtures and a fake LLM endpoint. All page extraction
// uses the actual offscreen WebView; no HTTP response is used as page evidence.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:llm_api/llm_api.dart' as llm;
import 'package:xchat/agent/tools/builtin_tools.dart';
import 'package:xchat/agent/tools/webview_extractor.dart';
import 'package:xchat/agent/tools/webview_tools.dart';
import 'package:xchat/agent/workspace/workspace_builtins.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/core/ids.dart';
import 'package:xchat/data/index_repository.dart';
import 'package:xchat/data/config_repository.dart';
import 'package:xchat/data/project_repository.dart';
import 'package:xchat/data/template_repository.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'package:xchat/state/app_state.dart';
import 'package:xchat/data/session_repository.dart';
import 'package:xchat/models/app_config.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/session.dart';
import 'package:xchat/models/session_message.dart';
import 'package:xchat/session/session_controller.dart';

const dynamicMarker = 'JS 渲染独有标记 4c62-93f1';
const dynamicPage = '''
<!doctype html><html><head><title>动态样例</title></head><body>
<main id="loading">载入中</main>
<script>setTimeout(function(){const e=document.createElement("article");
e.id="ready";e.textContent=["JS","渲染独有标记","4c62-93f1"].join(" ");
document.body.appendChild(e)}, 500)</script></body></html>''';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.expand());
  await WidgetsBinding.instance.endOfFrame;
  final dir = await Directory.systemTemp.createTemp('xchat-webview-native-');
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final host = 'http://127.0.0.1:${server.port}';
  final hits = <String>[];
  final receivedByModel = <Map>[];
  var modelHasTool = false;
  var modelRequests = 0;
  var workPlans = 0;
  var workToolRegistered = false;
  final workSink = <Map>[];

  server.listen((request) async {
    final path = request.uri.path;
    hits.add(path);
    final response = request.response;
    if (path == '/v1/chat/completions') {
      try {
        final input =
            jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        if (input['model'] == 'fixture-work') {
          final names = (input['tools'] as List? ?? [])
              .map((t) => t['function']?['name'])
              .toSet();
          final messages = (input['messages'] as List).whereType<Map>();
          final last = messages.last;
          String? callName;
          String callId = '';
          Map<String, Object?> args = {};
          if (names.contains('plan_work')) {
            workPlans++;
            callName = 'plan_work';
            callId = 'work-plan';
            args = {
              'phase': '读取并核对公开网页',
              'capabilities': ['webview_fetch'],
              'needs': ['read_source'],
            };
          } else if (names.contains('create_task')) {
            if (last['role'] == 'user') {
              callName = 'create_task';
              callId = 'work-dispatch';
              args = {'action': 'new', 'title': '真实网页读取测试'};
            }
          } else if (names.contains('webview_fetch')) {
            workToolRegistered = true;
            final returned = messages.where(
              (m) =>
                  m['role'] == 'tool' &&
                  m['tool_call_id'] == 'work-native-fetch',
            );
            if (returned.isEmpty) {
              callName = 'webview_fetch';
              callId = 'work-native-fetch';
              args = {'url': 'https://example.com/', 'mode': 'text'};
            } else {
              workSink.addAll(returned);
            }
          }
          response.headers.set(
            'content-type',
            'text/event-stream; charset=utf-8',
          );
          void emit(Map delta, String? finish) => response.add(
            utf8.encode(
              'data: ${jsonEncode({
                'choices': [
                  {'index': 0, 'delta': delta, 'finish_reason': finish},
                ],
              })}\n\n',
            ),
          );
          if (callName != null) {
            emit({
              'role': 'assistant',
              'tool_calls': [
                {
                  'index': 0,
                  'id': callId,
                  'type': 'function',
                  'function': {'name': callName, 'arguments': jsonEncode(args)},
                },
              ],
            }, null);
            emit({}, 'tool_calls');
          } else {
            emit({'role': 'assistant', 'content': '模拟模型收到实际工具结果'}, null);
            emit({}, 'stop');
          }
          response.write('data: [DONE]\n\n');
          await response.close();
          return;
        }
        modelRequests++;
        modelHasTool |= (input['tools'] as List? ?? []).any(
          (t) => t['function']?['name'] == 'webview_fetch',
        );
        receivedByModel.addAll(
          (input['messages'] as List).whereType<Map>().where(
            (m) => m['role'] == 'tool',
          ),
        );
        response.headers.set(
          'content-type',
          'text/event-stream; charset=utf-8',
        );
        void chunk(Map delta, String? finish) => response.write(
          'data: ${jsonEncode({
            'choices': [
              {'index': 0, 'delta': delta, 'finish_reason': finish},
            ],
          })}\n\n',
        );
        if (receivedByModel.isEmpty) {
          chunk({
            'role': 'assistant',
            'tool_calls': [
              {
                'index': 0,
                'id': 'native-fetch',
                'type': 'function',
                'function': {
                  'name': 'webview_fetch',
                  'arguments': jsonEncode({
                    'url': '$host/dynamic',
                    'selector': '#ready',
                    'wait_selector': '#ready',
                  }),
                },
              },
            ],
          }, null);
          chunk({}, 'tool_calls');
        } else {
          chunk({'role': 'assistant', 'content': '模拟模型已收到工具消息'}, null);
          chunk({}, 'stop');
        }
        response.write('data: [DONE]\n\n');
      } catch (e) {
        response.statusCode = 500;
        response.write('fixture error: $e');
      }
      await response.close();
      return;
    }

    response.headers.set('content-type', 'text/html; charset=utf-8');
    switch (path) {
      case '/static':
        response.write(
          '<!doctype html><html><head><title>静态样例</title></head><body><main id="article">静态正文 &amp; emoji 😀</main><script>var privateScript = "不可作为正文";</script></body></html>',
        );
      case '/dynamic':
        response.write(dynamicPage);
      case '/redirect':
        response.statusCode = 302;
        response.headers.set('location', '/static');
      case '/denied-redirect':
        response.statusCode = 302;
        response.headers.set('location', '/forbidden');
      case '/forbidden':
        response.write('<html><body>不得读取</body></html>');
      case '/not-found':
      case '/not-found-image':
        response.statusCode = 404;
        response.write('<html><body>HTTP 404 错误正文</body></html>');
      case '/with-broken-image':
        response.write(
          '<html><body>正文仍然有效<img src="/not-found-image"></body></html>',
        );
      case '/hidden':
        response.write(
          '<html><body><p id="hidden" style="display:none">隐藏内容</p><p>可见正文</p></body></html>',
        );
      case '/empty':
        response.write('<html><body></body></html>');
      case '/download':
        response.headers.set(
          'content-disposition',
          'attachment; filename="fixture.txt"',
        );
        response.write('不可保存为文件');
      case '/blocked':
        response.write(
          '<html><body><form id="challenge-form">请验证您是真人</form></body></html>',
        );
      case '/hang':
        await Future<void>.delayed(const Duration(seconds: 8));
        response.write('<html><body>迟到的正文</body></html>');
      case '/large':
        response.write(
          '<html><body><article>${List.filled(18000, '&quot;').join()}😀结尾</article></body></html>',
        );
      default:
        response.statusCode = 500;
    }
    try {
      await response.close();
    } catch (_) {}
  });
  final ordinary = llm.ToolRegistry(
    BuiltinTools.build(sandbox: dir.path, enabled: ['webview_fetch']),
  );
  final constrained = llm.ToolRegistry([
    WebViewTools.build(
      allowNavigation: (uri) =>
          uri != null &&
          uri.host == '127.0.0.1' &&
          uri.port == server.port &&
          uri.path != '/forbidden',
    ).first,
  ]);
  final dnsGuard = llm.ToolRegistry([
    WebViewTools.build(
      allowNavigation: (uri) => uri?.host == '127.0.0.1',
      verifyNavigation: (uri) async {
        if (uri.path == '/forbidden') {
          throw StateError('fixture redirect denied');
        }
      },
    ).first,
  ]);
  var callId = 0;
  Future<llm.ToolResult> call(
    llm.ToolRegistry registry,
    Map<String, Object?> args, {
    llm.CancelToken? cancel,
  }) => registry.invoke(
    llm.ToolCall(
      id: 'native-${++callId}',
      name: 'webview_fetch',
      arguments: jsonEncode(args),
    ),
    cancel: cancel,
  );
  final failures = <String>[];
  var count = 0;
  Future<void> check(
    String name,
    Future<Object?> Function() run,
    bool Function(Object?) accept,
  ) async {
    count++;
    try {
      final watch = Stopwatch()..start();
      final result = await run().timeout(const Duration(seconds: 55));
      final text = result is llm.ToolResult
          ? result.content
          : result.toString();
      final good = accept(result);
      stdout.writeln(
        '${good ? "PASS" : "FAIL"} $name ${watch.elapsedMilliseconds}ms ${text.substring(0, text.length.clamp(0, 450))}',
      );
      if (!good) failures.add(name);
    } catch (e) {
      stdout.writeln('FAIL $name $e');
      failures.add(name);
    }
  }

  Object? decoded(Object? result) {
    try {
      return jsonDecode(
        result is llm.ToolResult ? result.content : result as String,
      );
    } catch (_) {
      return null;
    }
  }

  bool content(Object? result, String field, String expected) {
    if (result is llm.ToolResult && result.isError) return false;
    final data = decoded(result);
    return data is Map &&
        data[field] is String &&
        (data[field] as String).contains(expected);
  }

  bool error(Object? result) => result is llm.ToolResult
      ? result.isError
      : result is String && result.startsWith('ERROR:');

  try {
    await check(
      'ordinary text Unicode',
      () => call(ordinary, {'url': '$host/static', 'mode': 'text'}),
      (r) =>
          content(r, 'text', '静态正文 & emoji 😀') &&
          !(r as llm.ToolResult).content.contains('不可作为正文'),
    );
    await check(
      'ordinary default text',
      () => call(ordinary, {'url': '$host/static'}),
      (r) => content(r, 'text', '静态正文'),
    );
    await check(
      'rendered dynamic selector',
      () => call(constrained, {
        'url': '$host/dynamic',
        'mode': 'text',
        'selector': '#ready',
        'wait_selector': '#ready',
      }),
      (r) =>
          !dynamicPage.contains(dynamicMarker) &&
          content(r, 'text', dynamicMarker),
    );
    await check(
      'redirect final URL',
      () => call(constrained, {'url': '$host/redirect', 'mode': 'text'}),
      (r) =>
          content(r, 'text', '静态正文') &&
          decoded(r) is Map &&
          (decoded(r) as Map)['url'] == '$host/static',
    );
    await check(
      'scoped redirect denied before request',
      () => call(constrained, {'url': '$host/denied-redirect', 'mode': 'text'}),
      (r) => error(r) && !hits.contains('/forbidden'),
    );
    await check(
      'async verification denies redirect before request',
      () => call(dnsGuard, {'url': '$host/denied-redirect'}),
      (r) => error(r) && !hits.contains('/forbidden'),
    );
    await check(
      'HTTP 404 must fail',
      () => call(constrained, {'url': '$host/not-found', 'mode': 'text'}),
      error,
    );
    await check(
      'subresource 404 is not main page failure',
      () => call(constrained, {'url': '$host/with-broken-image'}),
      (r) => content(r, 'text', '正文仍然有效'),
    );
    await check(
      'challenge must fail',
      () => call(constrained, {'url': '$host/blocked', 'mode': 'text'}),
      error,
    );
    await check(
      'invalid selector must fail',
      () => call(constrained, {
        'url': '$host/static',
        'mode': 'text',
        'selector': '[[[',
      }),
      error,
    );
    await check(
      'missing extraction selector',
      () => call(constrained, {
        'url': '$host/static',
        'mode': 'html',
        'selector': '#absent',
      }),
      error,
    );
    await check(
      'outline has structure not body evidence',
      () => call(ordinary, {'url': '$host/static', 'mode': 'outline'}),
      (r) =>
          decoded(r) is Map &&
          content(r, 'outline', 'main#article') &&
          !(WebViewTools.hasBodyEvidence(decoded(r) as Map)),
    );
    await check(
      'HTML selector returns rendered markup and text evidence',
      () => call(ordinary, {
        'url': '$host/static',
        'mode': 'html',
        'selector': '#article',
      }),
      (r) =>
          content(r, 'html', '<main id="article">') &&
          decoded(r) is Map &&
          WebViewTools.hasBodyEvidence(decoded(r) as Map),
    );
    await check(
      'hidden selected text does not return evidence',
      () => call(ordinary, {'url': '$host/hidden', 'selector': '#hidden'}),
      error,
    );
    await check(
      'hidden selected HTML is structure only',
      () => call(ordinary, {
        'url': '$host/hidden',
        'selector': '#hidden',
        'mode': 'html',
      }),
      (r) =>
          decoded(r) is Map && !WebViewTools.hasBodyEvidence(decoded(r) as Map),
    );
    await check(
      'empty body is an error',
      () => call(ordinary, {'url': '$host/empty'}),
      error,
    );
    await check(
      'download navigation rejected',
      () => call(ordinary, {'url': '$host/download'}),
      error,
    );
    final unused = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final unreachable = 'http://127.0.0.1:${unused.port}/no-listener';
    await unused.close(force: true);
    await check(
      'network failure cannot accept prior document',
      () => call(ordinary, {'url': unreachable}),
      error,
    );
    await check('timeout does not accept stale page', () async {
      try {
        await WebViewExtractor.shared.evaluate(
          Uri.parse('$host/hang'),
          textProbeScript('', 1000),
          timeout: const Duration(seconds: 2),
        );
        return 'accepted';
      } catch (e) {
        return 'ERROR: $e';
      }
    }, error);
    await check(
      'cancel queued call before navigation',
      () async {
        final first = WebViewExtractor.shared
            .evaluate(
              Uri.parse('$host/hang'),
              textProbeScript('', 1000),
              timeout: const Duration(seconds: 2),
            )
            .then<Object?>((r) => r, onError: (Object e) => e);
        final token = llm.CancelToken();
        final waiting = call(ordinary, {
          'url': '$host/cancelled',
        }, cancel: token).then<Object?>((r) => r, onError: (Object e) => e);
        token.cancel('fixture cancelled');
        final outcome = await waiting;
        await first;
        return outcome;
      },
      (r) => r is llm.RequestCancelledException && !hits.contains('/cancelled'),
    );
    await check(
      'recovery after timeout and cancellation',
      () => call(ordinary, {'url': '$host/static', 'mode': 'text'}),
      (r) => content(r, 'text', '静态正文'),
    );
    await check(
      'bounded JSON result through real registry',
      () => call(ordinary, {
        'url': '$host/large',
        'mode': 'text',
        'max_chars': 20000,
      }),
      (r) =>
          r is llm.ToolResult &&
          !r.isError &&
          decoded(r) is Map &&
          r.content.length <= 24000 &&
          (decoded(r) as Map)['truncated'] == true,
    );
    await check(
      'non-HTTP scheme rejected',
      () => call(ordinary, {'url': 'file://${dir.path}/not-allowed'}),
      error,
    );

    await check(
      'ordinary SessionController → native WebView → fake LLM sink',
      () async {
        final paths = await AppPaths.init(
          overrideRoot: '${dir.path}/session-state',
        );
        final repo = SessionRepository(paths, IndexRepository(paths));
        final provider = ProviderConfig(
          id: 'native-fixture',
          name: 'fixture',
          baseUrl: '$host/v1',
          apiKey: 'fixture',
          models: ['fixture-local'],
        );
        final config = AppConfig(
          providers: [provider],
          currentProviderId: provider.id,
          currentModel: 'fixture-local',
          toolApprovals: {'webview_fetch': 0},
        );
        final time = DateTime.now();
        final session = Session(
          id: newId(),
          sandbox: dir.path,
          createdAt: time,
          updatedAt: time,
          provider: provider.id,
          model: 'fixture-local',
          toolCallsLimit: 4,
          tools: ['webview_fetch'],
          webSearchEnabled: false,
        );
        final controller = SessionController(
          repository: repo,
          config: config,
          providerResolver: (_) => provider,
        );
        try {
          controller.open(session);
          await controller.send('用网页工具读取动态样例的渲染内容');
          final tool = session.messages
              .where((m) => m.role == MessageRole.tool)
              .singleOrNull;
          final sink = receivedByModel.singleOrNull;
          return {
            'controller_error': controller.error,
            'model_requests': modelRequests,
            'model_has_tool': modelHasTool,
            'tool_error': tool?.isError,
            'tool_content': tool?.content,
            'sink_content': sink?['content'],
            'sink_call_id': sink?['tool_call_id'],
            'same_result': tool?.content == sink?['content'],
          };
        } finally {
          controller.dispose();
        }
      },
      (r) =>
          r is Map &&
          !dynamicPage.contains(dynamicMarker) &&
          r['controller_error'] == null &&
          r['model_requests'] == 2 &&
          r['model_has_tool'] == true &&
          r['tool_error'] == false &&
          r['tool_content'].toString().contains(dynamicMarker) &&
          r['sink_content'].toString().contains(dynamicMarker) &&
          r['sink_call_id'] == 'native-fetch' &&
          r['same_result'] == true,
    );

    if (Platform.environment['XCHAT_WEBVIEW_PUBLIC_SMOKE'] == '1') {
      // Optional live public HTTPS integration: no injected builtin factory.
      // The simulated model asks the real Agent manager for the real WebView.
      // Network reachability cannot invalidate the deterministic local suite.
      AppState? app;
      try {
        final paths = await AppPaths.init(
          overrideRoot: '${dir.path}/agent-state',
        );
        final index = IndexRepository(paths);
        final repo = SessionRepository(paths, index);
        app = AppState(
          paths: paths,
          configRepository: ConfigRepository(paths),
          sessionRepository: repo,
          templateRepository: TemplateRepository(paths),
          projectRepository: ProjectRepository(paths, index),
          indexRepository: index,
        );
        await app.load();
        final provider = ProviderConfig(
          id: 'native-work-fixture',
          name: 'fixture',
          baseUrl: '$host/v1',
          apiKey: 'fixture',
          models: ['fixture-work'],
        );
        app.config.providers
          ..clear()
          ..add(provider);
        app.config.currentProviderId = provider.id;
        app.config.currentModel = 'fixture-work';
        final agent = app.agent;
        await agent.ready;
        final db = agent.store!;
        final projectDir = await Directory('${dir.path}/project').create();
        final pid = await db.linkProject('网页测试', projectDir.path);
        agent.select(db.projects.singleWhere((p) => p.id == pid));
        agent.draft.text = '请读取 https://example.com/ 的网页正文，核对标题，只读，不创建文件。';
        await agent.send();
        final approvals = <String>[];
        final deadline = DateTime.now().add(const Duration(seconds: 65));
        while (DateTime.now().isBefore(deadline)) {
          for (final q in app.approvalCenter.pending) {
            approvals.add(q.tool);
            app.approvalCenter.resolve(q.id, q.tool == 'webview_fetch');
          }
          if (!agent.busy && db.tasks.isNotEmpty && !db.tasks.single.active) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        final task = db.tasks.singleOrNull;
        final phases = (task?.fields['phases'] as List? ?? []).cast<Map>();
        final verified = phases
            .expand((p) => (p['verifiedCapabilities'] as List? ?? []))
            .toSet();
        final stored = task == null
            ? null
            : (await db.read(task.sessionId)).messages
                  .where((m) => m.toolCallId == 'work-native-fetch')
                  .singleOrNull;
        final sink = workSink.firstOrNull;
        final body = stored?.content ?? '';
        final success =
            task?.status == WorkStatus.completed &&
            workPlans > 0 &&
            workToolRegistered &&
            approvals.contains('webview_fetch') &&
            verified.contains('webview_fetch') &&
            stored?.isError == false &&
            WorkspaceBuiltins.successful('webview_fetch', body) &&
            decoded(body) is Map &&
            (decoded(body) as Map)['url'] == 'https://example.com/' &&
            sink?['tool_call_id'] == 'work-native-fetch' &&
            sink?['content'] == body;
        stdout.writeln(
          'PUBLIC HTTPS Agent smoke: ${success ? "PASS" : "FAILED_OR_UNAVAILABLE"} status=${task?.status.name} planned=$workPlans registered=$workToolRegistered approvals=$approvals verified=$verified sinkMatch=${sink?['content'] == body} result=${body.substring(0, body.length.clamp(0, 400))} managerError=${agent.manager?.error}',
        );
      } catch (e) {
        stdout.writeln('PUBLIC HTTPS Agent smoke: FAILED_OR_UNAVAILABLE $e');
      } finally {
        app?.dispose();
      }
    }
  } finally {
    stdout.writeln('Native fixture hits: ${hits.join(",")}');
    stdout.writeln(
      'Native tests: ${count - failures.length}/$count passed; failures: $failures',
    );
    await WebViewExtractor.shared.close();
    await server.close(force: true);
    await dir.delete(recursive: true);
    exit(failures.isEmpty ? 0 : 1);
  }
}
