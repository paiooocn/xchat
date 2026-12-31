import 'dart:convert';
import 'dart:io';
import 'package:xchat/skills/skill_script.dart';
import 'package:xchat/agent/workspace/planning.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/models/decision_config.dart';
import 'package:xchat/models/extension_app.dart';
import 'package:xchat/agent/mcp/mcp_client.dart';
import 'package:xchat/models/expertise.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  final originalHttp = HttpOverrides.current;
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = originalHttp;
  test(
    'sensitive goals stay local and incomplete batches discard prior selections',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      app.config.providers.add(
        ProviderConfig(
          id: 'mock',
          name: 'mock',
          baseUrl: 'http://127.0.0.1:${server.port}',
          apiKey: 'test-token',
        ),
      );
      app.config.decision = const DecisionConfig(
        enabled: true,
        providerId: 'mock',
        maxTools: 1,
      );
      var count = 0;
      server.listen((request) async {
        await request.drain();
        request.response.write(
          jsonEncode({
            'model': 'decision-model',
            'answers': ++count == 1
                ? {
                    'need0': {'type': 'noul', 'noul': 1},
                  }
                : {},
          }),
        );
        await request.response.close();
      });
      Future<List<String>?> select(String goal) => Planning.decidePhase(
        app,
        goal: goal,
        phase: '开始',
        previous: [],
        catalog: {'a': '甲', 'b': '乙'},
        valid: () => true,
      );
      expect(await select('请核对 test-token'), isNull);
      expect(count, 0);
      expect(await select('初步分析'), isNull);
      expect(count, 2);
    },
  );
  test('unknown capability ids explain the scope and point at neighbours', () async {
    final app = await buildState();
    addTearDown(app.dispose);
    expect(
      Planning.nearest('read_files', {
        'read_file': '读取',
        'glob': '搜索',
        'skill:task-planner': '规划',
      }),
      ['read_file'],
    );
    expect(Planning.nearest('zzz', {'read_file': '读取'}), isEmpty);
    expect(
      await Planning.explainMissing(app, ['write_file']),
      contains('不在候选目录中'),
    );
    expect(
      await Planning.explainMissing(app, ['create_text_file']),
      contains('未授权写入'),
    );
    expect(
      await Planning.explainMissing(app, ['mcp:x__y']),
      contains('未开放外部能力'),
    );
  });
  test('skills, scripts and expertise still bring the baseline tools', () {
    final catalog = {
      'list_dir': '基础工具 list_dir：列出目录',
      'read_file': '基础工具 read_file：读取文件',
      'glob': '基础工具 glob：搜索路径',
      'create_text_file': '工具 create_text_file：新建文本',
      'inventory_root': '工具 inventory_root：清点',
      'delegate_task': '工具 delegate_task：复核',
      'skill:task-planner': '内置技能 task-planner：规划',
      'skill:tool': '第三方技能指南 tool：检测',
      'script:tool:scripts/a.py': '隔离脚本 tool scripts/a.py',
      'expertise:office': '专长 办公与写作：写作',
      'mcp:calendar__x': 'MCP calendar__x：日历',
      'http:calendar__y': 'HTTP API calendar__y：日历',
    };
    List<String> pick(List<String> ids) => Planning.select(ids, catalog);
    expect(pick(['expertise:office']), [
      'list_dir',
      'read_file',
      'expertise:office',
    ]);
    expect(pick(['skill:task-planner']), [
      'list_dir',
      'read_file',
      'skill:task-planner',
    ]);
    expect(pick(['script:tool:scripts/a.py']), [
      'list_dir',
      'read_file',
      'skill:tool',
      'script:tool:scripts/a.py',
    ]);
    // Pure external work and plain tools never pull file tools in.
    expect(pick(['mcp:calendar__x']), ['mcp:calendar__x']);
    expect(pick(['http:calendar__y']), ['http:calendar__y']);
    expect(pick(['glob']), ['glob']);
    expect(pick(['inventory_root', 'delegate_task']), [
      'inventory_root',
      'delegate_task',
    ]);
    // Missing baseline ids are simply not added.
    expect(
      Planning.select(['expertise:office'], {
        'expertise:office': '专长 办公与写作：写作',
      }),
      ['expertise:office'],
    );
  });
  test(
    'Qianwen selects individual scripts and HTTP tools then replaces them with MCP',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      app.expertises = [
        const Expertise(
          id: 'first',
          name: '甲',
          description: '第一阶段',
          prompt: 'FIRST_ONLY',
        ),
        const Expertise(
          id: 'second',
          name: '乙',
          description: '第二阶段',
          prompt: 'SECOND_ONLY',
        ),
      ];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final a = app.agent;
      await a.ready;
      final db = a.store!;
      final dir = await Directory.systemTemp.createTemp('phase-test');
      addTearDown(() => dir.delete(recursive: true));
      await db.linkProject('示例', dir.path);
      a.select(db.projects.single);
      final python =
          SkillScriptTool.supported &&
          Directory('third_party/python').existsSync();
      var work = -3;
      var global = 0;
      const initial = '为三所学校拟定交换日程';

      final decisions = <Map>[], rounds = <Map>[];
      final folder = await Directory(
        '${app.paths.skillsDir}/my-guide',
      ).create(recursive: true);
      await File('${folder.path}/SKILL.md').writeAsString(
        '---\nname: my-guide\ndescription: Test guide\n---\nGUIDE_ONLY',
      );
      final scripts = await Directory('${folder.path}/scripts').create();
      await File('${scripts.path}/plan.py').writeAsString('print("BODY_ONLY")');
      await File('${scripts.path}/other.js').writeAsString('console.log(1)');
      final api = ExtensionApp(
        id: 'h1',
        slug: 'calendar',
        name: 'Calendar',
        kind: ExtensionKind.httpApi,
        url: 'http://127.0.0.1:${server.port}',
        tools: [
          ExtensionToolState(
            name: 'available',
            enabled: true,
            urlTemplate: '/available',
            description: 'HTTP_TEST',
          ),
          ExtensionToolState(
            name: 'blocked',
            enabled: true,
            urlTemplate: '/blocked',
            description: 'HTTP_TEST',
          ),
        ],
      );
      final httpName = api.modelToolName('available'),
          blocked = api.modelToolName('blocked');
      final ext = ExtensionApp(
        id: 'r1',
        slug: 'lookup',
        name: 'Lookup',
        kind: ExtensionKind.mcpRemote,
        url: 'https://example.com/mcp',
        tools: [
          ExtensionToolState(
            name: 'search',
            enabled: true,
            description: 'MCP_TEST',
          ),
          ExtensionToolState(
            name: 'hidden',
            enabled: false,
            description: 'NOT_OFFERED',
          ),
        ],
      );
      final model = ext.offeredModelToolNames.single;
      final calls = <String>[];
      final fake = _FakeSession(calls);
      app.extensionHub.apps = [ext, api];
      app.extensionHub.sessionFactory = (a, b) async => fake;
      app.config.decision = const DecisionConfig(
        enabled: true,
        providerId: 'local',
        maxTools: 5,
      );

      server.listen((request) async {
        if (request.method == 'GET') {
          calls.add(request.uri.path);
          request.response.write('AVAILABLE_RESULT');
          await request.response.close();
          return;
        }
        final body = jsonDecode(await utf8.decoder.bind(request).join());

        if (request.uri.path.endsWith('systemone')) {
          decisions.add(body);
          final first = body['state']['phase'] == '初排';
          final answers = <String, Object>{};
          (body['questions'] as Map).forEach((k, v) {
            if (k == 'primary') {
              final options = v['criteria'] as Map;
              final role = options.keys.firstWhere(
                (id) => first && options[id].contains('第一阶段'),
                orElse: () => 'other',
              );
              answers[k] = {
                'type': 'choice',
                'choice': role,
                'confidence': 0.98,
              };
              return;
            }
            final text = v['instructions'] as String;
            final use = body['state']['missing'] != null
                ? text.contains('用 glob 搜索') || text.contains('第二阶段')
                : first
                ? (text.contains('scripts/plan.py') ||
                      (!SkillScriptTool.supported &&
                          text.contains('my-guide')) ||
                      text.contains('HTTP_TEST'))
                : text.contains('MCP_TEST');
            answers[k] = {'type': 'noul', 'noul': use ? 0.99 : 0.01};
          });
          request.response.add(
            utf8.encode(
              jsonEncode({'model': 'decision-model', 'answers': answers}),
            ),
          );
          await request.response.close();
          return;
        }
        final names = (body['tools'] as List)
            .map((e) => e['function']['name'])
            .toSet();
        final messages = body['messages'] as List;

        String? name;
        var args = <String, Object>{};
        String answer = '已派发';
        if (names.contains('plan_work')) {
          name = 'plan_work';
          args = {
            'phase': '初排',
            'capabilities': ['expertise:first', 'skill:task-planner'],
          };
        } else if (names.contains('list_tasks')) {
          expect(jsonEncode(body['tools']), isNot(contains('capabilities')));
          expect(jsonEncode(body['tools']), isNot(contains('remaining')));

          if (messages.last['role'] == 'user') {
            switch (global++) {
              case 0:
                name = 'create_task';
                args = {'action': 'new', 'title': '校际交流'};
            }
          }
        } else {
          rounds.add(body);
          final step = work++;
          switch (python && step > 3 ? step - 1 : step) {
            case -3:
            case -2:
              name = 'glob';
              args = {'pattern': '*.md'};
            case -1:
              name = 'request_capabilities';
              args = {
                'ids': ['expertise:second'],
                'reason': '独立核对',
              };
            case 0:
              name = 'load_skill';
              args = {'name': 'my-guide'};
            case 1:
              name = blocked;
            case 2:
              name = httpName;
            case 3 when SkillScriptTool.supported:
              name = 'skill_run_script';
              args = {
                'skill': 'my-guide',
                'script': 'scripts/plan.py',
                'args': <String>[step == 3 ? 'denied' : 'permitted'],
              };
            case 3:
            case 4 when SkillScriptTool.supported:
              name = 'set_phase';
              args = {'phase': '复核'};
            case 4:
            case 5:
              name = model;
            default:
              answer = '完成';
          }
        }
        final response = request.response;
        response.headers.set('content-type', 'text/event-stream');
        void emit(Map delta, String? reason) {
          response.add(
            utf8.encode(
              'data: ${jsonEncode({
                'choices': [
                  {'index': 0, 'delta': delta, 'finish_reason': reason},
                ],
              })}\n\n',
            ),
          );
        }

        if (name != null) {
          emit({
            'role': 'assistant',
            'tool_calls': [
              {
                'index': 0,
                'id': 'id_${global}_$work',
                'type': 'function',
                'function': {'name': name, 'arguments': jsonEncode(args)},
              },
            ],
          }, null);
          emit({}, 'tool_calls');
        } else {
          emit({'content': answer}, null);
          emit({}, 'stop');
        }
        response.add(utf8.encode('data: [DONE]\n\n'));
        await response.close();
      });
      app.config.providers.add(
        ProviderConfig(
          id: 'local',
          name: 'local',
          baseUrl: 'http://127.0.0.1:${server.port}/v1',
          apiKey: 'test',
          models: ['m1'],
        ),
      );
      app.config.currentProviderId = 'local';
      app.config.currentModel = 'm1';
      Future<void> send(String text) async {
        a.draft.text = text;
        await a.send();
        for (var n = 0; n < 500; n++) {
          if (app.approvalCenter.hasPending) {
            final r = app.approvalCenter.pending.single;
            final allowed =
                r.tool != blocked &&
                (r.tool != 'skill_run_script' ||
                    calls.contains('deny:skill_run_script'));
            calls.add('${allowed ? "approve" : "deny"}:${r.tool}');
            app.approvalCenter.resolve(r.id, allowed);
          }
          if (!a.busy && !db.tasks.any((t) => t.active)) break;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(a.error, isNull);
        expect(
          db.tasks.every((t) => t.status == WorkStatus.completed),
          true,
          reason: db.timeline.toString(),
        );
      }

      await send(initial);
      expect(calls.where((e) => e == 'approve:glob'), hasLength(1));
      expect(
        calls,
        containsAllInOrder(['approve:project_read', 'approve:glob']),
      );
      expect(jsonEncode(rounds[3]['messages']), contains('SECOND_ONLY'));
      final phases = db.tasks.single.fields['phases'] as List;
      expect(phases, hasLength(2));
      final repairs = phases.first['supplements'] as List;
      expect(repairs.map((r) => r['added']), [
        ['glob'],
        ['expertise:second'],
      ]);
      expect(
        jsonEncode(rounds.last['tools']),
        isNot(contains('"name":"glob"')),
      );
      expect(jsonEncode(rounds[1]['messages']), contains('当前阶段未注册 glob'));
      expect(decisions.length, greaterThan(2));
      expect(jsonEncode(decisions), isNot(contains('BODY_ONLY')));
      expect(
        calls,
        containsAllInOrder([
          'deny:$blocked',
          'approve:$httpName',
          '/available',
        ]),
      );
      expect(calls, isNot(contains('/blocked')));
      expect(jsonEncode(rounds[6]['messages']), contains('AVAILABLE_RESULT'));
      if (SkillScriptTool.supported) {
        expect(calls, contains('deny:skill_run_script'));
        expect(jsonEncode(rounds[7]['messages']), isNot(contains('BODY_ONLY')));
        if (python) {
          expect(calls, contains('approve:skill_run_script'));
          expect(jsonEncode(rounds[8]['messages']), contains('BODY_ONLY'));
        }
        final tool = (rounds.first['tools'] as List).singleWhere(
          (t) => t['function']['name'] == 'skill_run_script',
        );
        expect(tool['function']['parameters']['properties']['script']['enum'], [
          'scripts/plan.py',
        ]);
      }
      expect(
        jsonEncode(rounds.last['tools']),
        isNot(contains('"name":"skill_run_script"')),
      );
      expect(
        jsonEncode(rounds.last['tools']),
        isNot(contains('"name":"$httpName"')),
      );
      expect(jsonEncode(decisions), isNot(contains('NOT_OFFERED')));
      expect(jsonEncode(decisions), isNot(contains('FIRST_ONLY')));
      expect(jsonEncode(decisions), isNot(contains('GUIDE_ONLY')));
      expect(jsonEncode(rounds.first['messages']), contains('FIRST_ONLY'));
      expect(jsonEncode(rounds[4]['messages']), contains('GUIDE_ONLY'));
      expect(
        jsonEncode(rounds.first['tools']),
        isNot(contains('"name":"$model"')),
      );
      expect(
        jsonEncode(rounds.last['tools']),
        isNot(contains('"name":"load_skill"')),
      );
      expect(jsonEncode(rounds.last['tools']), contains('"name":"$model"'));
      expect(db.tasks.single.fields['capabilities'], ['mcp:$model']);
      expect(
        calls,
        containsAllInOrder(['approve:load_skill', 'approve:$model', 'search']),
      );
    },
  );
}

class _FakeSession implements McpSession {
  _FakeSession(this.calls);
  final List<String> calls;
  @override
  bool get isClosed => false;
  @override
  String get serverName => 'mock';
  @override
  int? get pid => null;
  @override
  String get diagnosticsText => '';
  @override
  Future<void> close() async {}
  @override
  Future<void> ping() async {}
  @override
  Future<List<Map<String, Object?>>> listTools() async => [];
  @override
  Future<McpToolOutcome> callTool(
    String name,
    Map<String, Object?> arguments, {
    Duration? timeout,
  }) async {
    calls.add(name);
    return McpToolOutcome(
      isError: false,
      contents: [McpContent(kind: 'text', text: 'verified')],
    );
  }
}
