import 'work_plan_fixture.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/workspace/work_files.dart';
import 'package:xchat/models/decision_config.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  test('export names require explicit plain filenames', () {
    for (final text in [
      '保存为 ../x.md',
      '不要保存为 x.txt',
      '保存为 CON.txt',
      '保存为 x.md 以及 y.txt',
      '生成 x.md',
      '保存为 .env.txt',
      '保存为 a/b.md',
    ]) {
      expect(WorkFiles.reportName(text), isNull);
    }
    expect(WorkFiles.reportName('分析代码，导出为 结果.md'), '结果.md');
  });
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('work-files');
    await Directory('${dir.path}/lib').create();
    await File(
      '${dir.path}/lib/main.dart',
    ).writeAsString('void refresh() {}\n');
    await File('${dir.path}/README.md').writeAsString('章节\n退款单列\n退款\n');
  });
  tearDown(() => dir.delete(recursive: true));
  test(
    'read tools return data, exclude hidden files and reject links',
    () async {
      final f = WorkFiles(
        dir.path,
        valid: () => true,
        before: (_) async {},
        protected: [],
      );
      await File('${dir.path}/.env.txt').writeAsString('private');
      expect(
        await f.execute('glob', {'pattern': '**/*.dart'}),
        contains('lib/main.dart'),
      );
      expect(
        await f.execute('grep_file', {'query': '退款'}),
        contains('README.md:2'),
      );
      expect(
        await f.execute('read_file', {'path': 'lib/main.dart'}),
        contains('refresh'),
      );
      final result = jsonDecode(
        await f.execute('file_stats', {'pattern': '**/*.md', 'query': '退款'}),
      );
      expect(result, {
        'files': 1,
        'lines': 3,
        'characters': 11,
        'bytes': 27,
        'occurrences': 2,
      });
      for (final key in ['.env.txt', '../outside.md', '/tmp/x.txt']) {
        await expectLater(
          f.execute('read_file', {'path': key}),
          throwsFormatException,
        );
      }
      if (!Platform.isWindows) {
        await Link('${dir.path}/alias').create('${dir.path}/lib');
        await expectLater(
          f.execute('read_file', {'path': 'alias/main.dart'}),
          throwsFormatException,
        );
      }
    },
  );
  Future<void> modelReads(
    String goal,
    String tool,
    Map<String, Object> args,
    String needle, {
    ProviderConfig? decision,
  }) async {
    final app = await buildState();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var observed = false;
    final dynamicGrant = goal.startsWith('梳理');
    final allow = goal != '梳理目录';
    server.listen((request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
      if (await answerPlan(request, body, [
        dynamicGrant ? 'read_file' : tool,
      ])) {
        return;
      }
      final names = (body['tools'] as List)
          .map((e) => e['function']['name'])
          .toSet();
      final global = names.contains('create_task');
      final last = body['messages'].last;
      final again =
          last['role'] == 'tool' && last['tool_call_id'] != 'planning';
      final grant = !global && dynamicGrant && !again;
      final afterGrant =
          !global &&
          dynamicGrant &&
          again &&
          (body['messages'] as List)
                  .where(
                    (m) =>
                        m['role'] == 'tool' && m['tool_call_id'] != 'planning',
                  )
                  .length ==
              1;
      if (!global) {
        if (dynamicGrant) {
          expect(names.contains('file_stats'), !grant && allow);
        }
        if (!grant) expect(names, contains(tool));
        expect(
          names.intersection({'shell', 'write_file', 'edit_file'}),
          isEmpty,
        );
        if (again) observed = last['content'].toString().contains(needle);
      }
      final response = request.response;
      response.headers.set('content-type', 'text/event-stream');
      void chunk(Map<String, dynamic> delta, String? finish) {
        final event = {
          'choices': [
            {'index': 0, 'delta': delta, 'finish_reason': finish},
          ],
        };
        response.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));
      }

      if (again && !afterGrant) {
        chunk({'content': global ? '已提交' : '结论'}, null);
        chunk({}, 'stop');
      } else {
        chunk({
          'role': 'assistant',
          'tool_calls': [
            {
              'index': 0,
              'id': afterGrant ? 'call_2' : 'call_1',
              'type': 'function',
              'function': {
                'name': global
                    ? 'create_task'
                    : grant
                    ? 'request_capabilities'
                    : tool,
                'arguments': global
                    ? jsonEncode({'action': 'new'})
                    : grant
                    ? jsonEncode({
                        'ids': ['file_stats'],
                        'reason': '核对行数',
                      })
                    : jsonEncode(args),
              },
            },
          ],
        }, null);
        chunk({}, 'tool_calls');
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
    if (decision != null) {
      app.config.providers.add(decision);
      app.config.decision = DecisionConfig(
        enabled: true,
        providerId: decision.id,
      );
    }
    final a = app.agent;
    await a.ready;
    final db = a.store!;
    await db.linkProject('样本', dir.path);
    a.select(db.projects.single);
    a.draft.text = goal;
    await a.send();
    for (var i = 0; i < 500; i++) {
      if (app.approvalCenter.hasPending) {
        final req = app.approvalCenter.pending.single;
        expect(
          req.tool,
          anyOf('project_read', 'request_capabilities', 'create_report'),
        );
        if (req.tool == 'create_report' && goal.endsWith('changed.md')) {
          await File('${dir.path}/lib/main.dart').writeAsString('changed');
        }
        app.approvalCenter.resolve(
          req.id,
          req.tool == 'project_read' || (allow && !goal.endsWith('deny.txt')),
        );
      }
      if (!a.busy && !db.tasks.any((t) => t.active)) break;
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    expect(
      db.tasks.singleOrNull?.status,
      goal.contains('保存为') && !goal.endsWith('ok.md')
          ? WorkStatus.failed
          : WorkStatus.completed,
      reason: '${db.timeline} ${a.manager?.error}',
    );
    expect(observed, isTrue);
    if (dynamicGrant) {
      expect(
        (db.tasks.single.fields['capabilities'] as List).contains('file_stats'),
        allow,
      );
    }
    expect(db.tasks.single.fields['result'], contains('依据'));
    if (decision != null) {
      final task = db.tasks.single;
      expect((task.fields['phases'] as List).first['supplements'], [
        {
          'requested': ['file_stats'],
          'added': ['file_stats'],
          'source': '本地',
        },
      ]);
      // Asking for a capability is not work: only file_stats was spent.
      expect(task.fields['usedCalls'], 1);
    }
    final saved = goal.endsWith('ok.md');
    expect(await dir.list().length, saved ? 3 : 2);
    if (saved) {
      expect(await File('${dir.path}/ok.md').readAsString(), contains('依据'));
      expect(db.tasks.single.fields['exportSaved'], true);
    }
    expect(await File('${dir.path}/README.md').readAsString(), contains('退款'));
    app.dispose();
  }

  for (final (goal, tool, args, needle) in [
    for (final file in ['ok.md', 'deny.txt', 'changed.md', 'README.md'])
      ('分析代码并保存为 $file', 'read_file', {'path': 'lib/main.dart'}, 'refresh'),
    ('分析代码', 'read_file', {'path': 'lib/main.dart'}, 'refresh'),
    ('检索文档', 'grep_file', {'query': '退款'}, 'README.md:2'),
    ('统计文件字数', 'file_stats', {'path': 'README.md'}, 'characters'),
    ('理解项目架构', 'read_file', {'path': 'README.md'}, '章节'),
    ('梳理项目', 'file_stats', {'path': 'README.md'}, 'characters'),
    ('梳理目录', 'read_file', {'path': 'README.md'}, '章节'),
  ]) {
    test(
      'model reads real project: $goal',
      () => modelReads(goal, tool, args, needle),
    );
  }
  test(
    'an unavailable decision model still grants the requested capability',
    () => modelReads(
      '梳理项目',
      'file_stats',
      {'path': 'README.md'},
      'characters',
      decision: ProviderConfig(
        id: 'down',
        name: 'down',
        baseUrl: 'http://127.0.0.1:9',
        apiKey: 'x',
      ),
    ),
  );
}
