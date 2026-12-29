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
import 'package:xchat/skills/skill_store.dart';
import 'package:xchat/skills/skill_script.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/session_message.dart';
import 'package:xchat/state/app_state.dart';

void main() {
  // 注意：不要 `TestWidgetsFlutterBinding.ensureInitialized()` —— 它会把
  // `HttpOverrides.global` 换成假客户端（所有真实请求返回 400），而这一例要
  // 真的连本地 HttpServer（假 OpenAI 服务 + 假问卷 API）。
  late Directory root;
  late AppPaths paths;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    root = Directory.systemTemp.createTempSync('xchat_skill_wiring');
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

  test('会话启用、加载、禁用技能与历史回发', () async {
    final requests = <Map<String, dynamic>>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      requests.add(
        jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, dynamic>,
      );
      final load = requests.length == 1;
      final response = req.response;
      response.headers.set('content-type', 'text/event-stream');
      void event(Map<String, dynamic> delta, [String? stop]) {
        final chunk = {
          'choices': [
            {'index': 0, 'delta': delta, 'finish_reason': ?stop},
          ],
        };
        response.add(utf8.encode('data: ${jsonEncode(chunk)}\n\n'));
      }

      if (load) {
        event({
          'tool_calls': [
            {
              'index': 0,
              'id': 'call_1',
              'type': 'function',
              'function': {
                'name': 'load_skill',
                'arguments': '{"name":"review"}',
              },
            },
          ],
        });
      } else {
        event({'content': '完成'});
      }
      event({}, load ? 'tool_calls' : 'stop');
      response.write('data: [DONE]\n\n');
      await response.close();
    });
    final state = await buildState();
    state.config.providers.add(
      ProviderConfig(
        id: 'local',
        baseUrl: 'http://127.0.0.1:${server.port}/v1',
        apiKey: 'test',
        models: ['demo'],
      ),
    );
    await SkillStore(
      paths.skillsDir,
    ).save('---\nname: review\ndescription: 审查任务\n---\n正文内容');
    final session = await state.createSession(
      providerId: 'local',
      model: 'demo',
      skills: ['review'],
      tools: [],
    );
    final controller = state.controllerFor(session.id);
    await controller.send(r'$review 检查');
    expect(controller.error, isNull);
    expect(requests, hasLength(2));
    expect(requests.first['tools'].single['function']['name'], 'load_skill');
    expect(requests.first['messages'].first['content'], contains('审查任务'));
    expect(jsonEncode(requests.first), isNot(contains('正文内容')));
    expect(requests[1]['messages'].last['content'], contains('正文内容'));
    expect(session.toolCalls, 1);
    final scripts = await Directory('${paths.skillsDir}/review/scripts').create();
    final entry = File('${scripts.path}/check.js');
    await entry.writeAsString('console.log(1)');
    await controller.send('复查');
    if (SkillScriptTool.supported) {
      expect(jsonEncode(requests.last['tools']), contains('skill_run_script'));
    }
    await entry.writeAsString('fetch("https://example.org")');
    await controller.send('再检查');
    expect(requests.last['tools'], anyOf(isNull, isEmpty));
    expect(jsonEncode(requests.last), isNot(contains('正文内容')));
    expect(jsonEncode(requests.last), isNot(contains('审查任务')));
    session.skills = [];
    await controller.send('继续');
    expect(controller.error, isNull);
    expect(jsonEncode(requests.last), isNot(contains('正文内容')));
    expect(jsonEncode(requests.last), isNot(contains('审查任务')));
    expect(requests.last['tools'], anyOf(isNull, isEmpty));
    expect(
      session.messages.singleWhere((m) => m.role == MessageRole.tool).content,
      contains('正文内容'),
    );
  });
}
