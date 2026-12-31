import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/workspace/work_files.dart';
import 'package:xchat/models/expertise.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  final http = HttpOverrides.current;
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = http;
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('agent-focus');
  });
  tearDown(() => dir.delete(recursive: true));
  test('exclusive creation rejects traversal and links', () async {
    final files = WorkFiles(
      dir.path,
      valid: () => true,
      protected: [],
      before: (_) async {},
    );
    await files.createEntry('小说');
    const path = '小说/第一章.md';
    await files.createEntry(path, content: '月出');
    await expectLater(files.createEntry(path, content: '错误'), throwsStateError);
    expect(await files.execute('read_file', {'path': path}), contains('月出'));
    await expectLater(files.createEntry('../逃逸'), throwsFormatException);
    await expectLater(
      files.createEntry('a.sh', content: 'x'),
      throwsFormatException,
    );
    await Link('${dir.path}/alias').create('${dir.path}/小说');
    await expectLater(
      files.createEntry('alias/x.txt', content: 'x'),
      throwsFormatException,
    );
  });
  for (final (save, allow) in [(true, true), (true, false), (false, true)]) {
    test(
      'novel work session owns expertise, skills and scoped writes, save=$save approve=$allow',
      () async {
        final app = await buildState();
        addTearDown(app.dispose);
        app.expertises = [
          const Expertise(
            id: 'fiction',
            name: '作家',
            description: '长篇虚构叙事',
            prompt: '按人物视角叙事',
          ),
        ];
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        var loaded = false;
        var workCalls = 0;
        server.listen((req) async {
          final body = jsonDecode(await utf8.decoder.bind(req).join());
          final messages = body['messages'] as List;
          final names = (body['tools'] as List? ?? [])
              .map((t) => t['function']['name'])
              .toSet();
          final global = names.contains('create_task');
          final transcript = jsonEncode(messages);
          String? name;
          var args = <String, Object>{};
          if (names.contains('plan_work')) {
            name = 'plan_work';
            args = {
              'phase': '执行',
              'capabilities': [
                'expertise:fiction',
                'skill:task-planner',
                if (save) 'create_directory',
                if (save) 'create_text_file',
              ],
            };
          } else if (global) {
            expect(
              names,
              unorderedEquals([
                'list_projects',
                'list_tasks',
                'create_task',
                'get_task_result',
              ]),
            );
            expect(transcript, isNot(contains('按人物视角叙事')));
            if (messages.last['role'] != 'tool') {
              name = 'create_task';
              args = {'action': 'new'};
            }
          } else {
            expect(
              names,
              unorderedEquals([
                'request_capabilities',
                'set_phase',
                'load_skill',
                'list_dir',
                'read_file',
                if (save) 'create_directory',
                if (save) 'create_text_file',
              ]),
            );
            expect(transcript, contains('按人物视角叙事'));
            loaded = loaded || transcript.contains('# 任务规划');
            switch (workCalls++) {
              case 0:
                name = 'load_skill';
                args = {'name': 'task-planner'};
              case 1:
                if (!save) break;
                name = 'create_directory';
                args = {'path': '小说'};
              case 2:
                if (allow) {
                  name = 'create_text_file';
                  args = {'path': '小说/第一章.md', 'content': '月出'};
                }
            }
          }
          final res = req.response;
          res.headers.set('content-type', 'text/event-stream');
          void chunk(Map delta, String? finish) {
            final event = {
              'choices': [
                {'index': 0, 'delta': delta, 'finish_reason': finish},
              ],
            };
            res.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));
          }

          if (name != null) {
            chunk({
              'role': 'assistant',
              'tool_calls': [
                {
                  'index': 0,
                  'id': 'call_$name',
                  'type': 'function',
                  'function': {'name': name, 'arguments': jsonEncode(args)},
                },
              ],
            }, null);
            chunk({}, 'tool_calls');
          } else {
            chunk({'content': global ? '已派发' : '任务回复'}, null);
            chunk({}, 'stop');
          }
          res.add(utf8.encode('data: [DONE]\n\n'));
          await res.close();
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
        final a = app.agent;
        await a.ready;
        final db = a.store!;
        await db.linkProject('nsc', dir.path);
        a.select(db.projects.single);
        a.draft.text = save ? '新建小说目录，写小说并保存为 小说/第一章.md' : '帮我写一篇小说';
        await a.send();
        final approvals = <String>[];
        for (var i = 0; i < 500; i++) {
          if (app.approvalCenter.hasPending) {
            final req = app.approvalCenter.pending.single;
            expect(req.scope?.workTaskId, db.tasks.single.id);
            expect(req.sessionId, db.tasks.single.sessionId);
            approvals.add(req.tool);
            app.approvalCenter.resolve(req.id, allow);
          }
          if (!a.busy && !db.tasks.any((t) => t.active)) break;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(db.tasks, hasLength(1), reason: db.timeline.toString());
        final task = db.tasks.single;
        expect(
          task.status,
          allow ? WorkStatus.completed : WorkStatus.failed,
          reason: db.timeline.toString(),
        );
        expect(loaded, true);
        expect(approvals, [
          if (save) 'create_directory',
          if (save && allow) 'create_text_file',
        ]);
        if (!save) expect(task.fields['result'], '任务回复');
        expect(task.sessionId, isNot(db.global));
        expect((await db.read(task.sessionId)).sandbox, dir.path);
        expect((await db.read(db.global)).skills, isEmpty);
        if (allow && save) {
          expect(await File('${dir.path}/小说/第一章.md').readAsString(), '月出');
          expect(task.fields['result'], contains('小说/第一章.md'));
        } else {
          expect(await dir.list().length, 0);
        }
      },
    );
  }
}
