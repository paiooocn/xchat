import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/workspace/planning.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/expertise.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  final originalHttp = HttpOverrides.current;
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = originalHttp;
  test(
    'model dispatch, replacement across phases, query and completed-task continuation',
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
      var work = 0;
      var global = 0;
      const initial = '为三所学校拟定交换日程';
      const follow = '乙校改在周四，其他安排保留';
      server.listen((request) async {
        final body = jsonDecode(await utf8.decoder.bind(request).join());
        final names = (body['tools'] as List)
            .map((e) => e['function']['name'])
            .toSet();
        final messages = body['messages'] as List;
        final system = messages.first['content'].toString();
        String? name;
        var args = <String, Object>{};
        String answer = '已派发';
        if (names.contains('plan_work')) {
          name = 'plan_work';
          args = {
            'phase': '初排',
            'capabilities': ['expertise:first', 'skill:task-planner'],
          };
          if (global == 3) {
            args = {
              'phase': '修订',
              'capabilities': ['expertise:first'],
            };
          }
          if (global == 4) {
            args = {
              'phase': '估算',
              'remaining': ['复算预算'],
              'capabilities': [],
              'answer_only': true,
            };
          }
        } else if (names.contains('list_tasks')) {
          expect(jsonEncode(body['tools']), isNot(contains('capabilities')));
          expect(jsonEncode(body['tools']), isNot(contains('remaining')));

          if (messages.last['role'] == 'user') {
            switch (global++) {
              case 0:
                name = 'create_task';
                args = {'action': 'new', 'title': '校际交流'};
              case 1:
                answer = '进度查询';
              case 2:
                expect(messages.last['content'], contains(db.tasks.single.id));
                name = 'create_task';
                args = {'action': 'continue', 'taskId': db.tasks.single.id};
              case 3:
                name = 'create_task';
                args = {'action': 'new', 'title': '独立事项'};
            }
          }
        } else {
          expect(names, contains('set_phase'));
          final users = messages
              .where((m) => m['role'] == 'user')
              .map((m) => m['content'])
              .toList();
          switch (work++) {
            case 0:
              expect(users, [initial]);
              expect(system, contains('FIRST_ONLY'));
              expect(names, contains('load_skill'));
              name = 'set_phase';
              args = {
                'phase': '复核',
                'capabilities': ['expertise:second', 'list_dir'],
              };
            case 1:
              expect(users, [initial]);
              expect(messages.last['role'], 'tool');
              expect(system, contains('SECOND_ONLY'));
              expect(system, isNot(contains('FIRST_ONLY')));
              expect(names, isNot(contains('load_skill')));
              expect(names, contains('list_dir'));
              name = 'list_dir';
            case 2:
              answer = '周三集合';
            case 3:
              expect(users, [initial, follow]);
              expect(system, contains('FIRST_ONLY'));
              expect(system, isNot(contains('SECOND_ONLY')));
              expect(jsonEncode(messages), contains('周三集合'));
              answer = '乙校周四集合';
            case 4:
              expect(users, ['再给我一份预算']);
              answer = '初步估算';
            case 5:
              expect(users, ['再给我一份预算']);
              expect(system, contains('复算预算'));
              expect(jsonEncode(messages), contains('初步估算'));
              answer = '独立结果';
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
            expect(r.tool, 'project_read');
            app.approvalCenter.resolve(r.id, true);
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
      final t = db.tasks.single;
      expect(t.fields['phase'], '复核');
      expect(
        t.fields['capabilities'],
        unorderedEquals(['expertise:second', 'list_dir', 'read_file']),
      );
      a.select(db.projects.single, t);
      await send('情况如何？');
      expect(work, 3);
      expect(db.pendingFor(t.id), isEmpty);
      a.select();
      await send(follow);
      final saved = await AgentStore.open(app.paths);
      expect(saved.tasks.single.id, t.id);
      expect(saved.tasks.single.sessionId, t.sessionId);
      expect(saved.tasks.single.fields['result'], contains('乙校周四'));
      expect(
        (saved.tasks.single.fields['phases'] as List).map((m) => m['phase']),
        ['初排', '复核', '修订'],
      );
      a.select(db.projects.single);
      await send('再给我一份预算');
      expect(db.tasks, hasLength(2));
      expect(work, 6);
      final budget = db.tasks.singleWhere((task) => task.id != t.id);
      expect(budget.fields['remaining'], isEmpty);
      expect((budget.fields['phases'] as List).map((p) => p['phase']), [
        '估算',
        '复算预算',
      ]);
    },
  );
  test(
    'candidate validation excludes missing or disallowed capabilities',
    () async {
      final app = await buildState();
      final choices = await Planning.catalog(
        app,
        writable: Planning.allowsCreation('先分析，不改文件'),
      );
      expect(
        () => Planning.select(['create_text_file'], choices),
        throwsStateError,
      );
      expect(
        () => Planning.select(['expertise:missing'], choices),
        throwsStateError,
      );
      expect(() => Planning.select(['shell'], choices), throwsStateError);
      expect(Planning.select(['delegate_task'], choices), [
        'inventory_root',
        'delegate_task',
      ]);
    },
  );
}
