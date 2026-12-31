import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:llm_api/llm_api.dart' as llm;
import 'package:xchat/agent/workspace/planning.dart';
import 'package:xchat/agent/workspace/task_manager.dart';
import 'package:xchat/agent/workspace/workspace_builtins.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'package:xchat/models/decision_config.dart';
import 'package:xchat/models/provider_config.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  final http = HttpOverrides.current;
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = http;

  test(
    'catalog contains native names and distinguishes declared and suggested dependencies',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final catalog = await Planning.catalog(app, writable: false);
      expect(
        catalog.keys,
        containsAll([
          'web_search',
          'webview_fetch',
          'http_fetch',
          'datetime',
          'skill:deep-research',
        ]),
      );
      expect(
        catalog['skill:deep-research'],
        contains('必需工具：web_search、webview_fetch'),
      );
      final selected = Planning.resolve(['skill:deep-research'], catalog);
      expect(selected.ids.toSet(), {
        'skill:deep-research',
        'web_search',
        'webview_fetch',
      });
      expect(selected.added['web_search'], 'skill:deep-research');
      expect(
        selected.recommended['skill:deep-research'],
        containsAll(['datetime', 'http_fetch']),
      );
      expect(selected.ids, isNot(contains('read_file')));
      expect(catalog.keys, isNot(contains('shell')));
      expect(catalog.keys, isNot(contains('webview_script_mount')));
      expect(catalog.keys, isNot(contains('webview_extract')));
      final local = await Planning.catalog(
        app,
        writable: false,
        includeExternal: false,
        includeNetwork: false,
      );
      expect(local.keys, isNot(contains('web_search')));
      expect(
        Planning.resolve([
          'skill:deep-research',
        ], local).missing['skill:deep-research'],
        containsAll(['web_search', 'webview_fetch']),
      );
      expect(
        Planning.completeOperations([], ['discover_sources'], catalog).ids,
        ['web_search'],
      );
      expect(
        Planning.completeOperations([], ['discover_sources'], local).missing,
        ['discover_sources'],
      );
      app.config.searchEngines = [];
      final noEngine = await Planning.catalog(app, writable: false);
      expect(noEngine.keys, isNot(contains('web_search')));
      expect(noEngine.keys, contains('http_fetch'));
      expect(
        WorkspaceBuiltins.publicUri(Uri.parse('file:///tmp/private')),
        false,
      );
      expect(
        WorkspaceBuiltins.publicUri(Uri.parse('https://127.0.0.1/private')),
        false,
      );
      expect(
        WorkspaceBuiltins.publicUri(Uri.parse('https://u:p@example.com/')),
        false,
      );
      expect(
        WorkspaceBuiltins.successful('web_search', '{"results":[]}'),
        false,
      );
      expect(
        WorkspaceBuiltins.successful('web_search', '{"results":[{}]}'),
        false,
      );
      expect(
        WorkspaceBuiltins.successful('webview_fetch', '{"outline":"DOM"}'),
        false,
      );
      expect(
        WorkspaceBuiltins.successful('http_fetch', 'ERROR: HTTP 403'),
        false,
      );
    },
  );

  for (final scenario in [
    'skill',
    'remote',
    'missing',
    'denied',
    'restricted',
    'emptyRepair',
    'http',
    'localFile',
    'plain',
  ]) {
    test(
      'composer → plan → scoped actual tool registry and receipts: $scenario',
      () async {
        final app = await buildState();
        addTearDown(app.dispose);
        final root = await Directory.systemTemp.createTemp(
          'capability-regression-',
        );
        addTearDown(() => root.delete(recursive: true));
        await File('${root.path}/report.txt').writeAsString('示例文件统计。');
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final localUrl = 'http://127.0.0.1:${server.port}/source';
        final requested = <String>[],
            actual = <String>[],
            approvals = <String>[];
        final workSets = <Set<String>>[];
        final decisions = <Map>[];
        var work = 0, plans = 0, realHttp = 0;
        final method = [
          'skill',
          'remote',
          'missing',
          'denied',
          'restricted',
        ].contains(scenario);

        server.listen((r) async {
          if (r.method == 'GET') {
            realHttp++;
            r.response.headers.contentType = ContentType.text;
            r.response.add(utf8.encode('公开测试源正文 EVIDENCE-608'));
            await r.response.close();
            return;
          }
          final body = jsonDecode(await utf8.decoder.bind(r).join()) as Map;
          if (r.uri.path.endsWith('systemone')) {
            decisions.add(body);
            final answers = {
              for (final key in (body['questions'] as Map).keys)
                if (key.toString().startsWith('need'))
                  key: {'type': 'noul', 'noul': 0.01},
            };
            r.response.write(
              jsonEncode({'model': 'decision-model', 'answers': answers}),
            );
            await r.response.close();
            return;
          }
          final names = (body['tools'] as List? ?? [])
              .map((e) => e['function']['name'] as String)
              .toSet();
          final last = (body['messages'] as List).last;
          String? call;
          Map<String, Object?> args = {};
          if (names.contains('plan_work')) {
            plans++;
            final schema = jsonEncode(body['tools']);
            expect(schema, contains('skill:deep-research'));
            if (scenario != 'restricted') {
              expect(schema, contains('web_search'));
              expect(schema, contains('webview_fetch'));
            }
            call = 'plan_work';
            args = {
              'phase': '执行与核验',
              'capabilities': method ? ['skill:deep-research'] : <String>[],
              if (scenario == 'emptyRepair' && plans > 1)
                'needs': ['discover_sources'],
              if (scenario == 'http') 'needs': ['read_source'],
              if (scenario == 'localFile') 'needs': ['measure_project'],
              if (scenario == 'plain') 'answer_only': true,
            };
          } else if (names.contains('create_task')) {
            if (last['role'] == 'user') {
              call = 'create_task';
              args = {'action': 'new', 'title': '任务验收'};
            }
          } else {
            workSets.add(names);
            if (method && ['skill', 'remote'].contains(scenario)) {
              switch (work++) {
                case 0:
                  call = 'load_skill';
                  args = {'name': 'deep-research'};
                case 1:
                  call = 'web_search';
                  args = {'query': '今日 AI 要闻 测试'};
                case 2:
                  call = 'webview_fetch';
                  args = {
                    'url': 'https://93.184.216.34/article',
                    'mode': 'text',
                  };
              }
            } else if (scenario == 'denied' || scenario == 'emptyRepair') {
              if (work++ == 0) {
                call = 'web_search';
                args = {'query': '公开资料测试'};
              }
            } else if (scenario == 'http') {
              if (work++ == 0) {
                call = 'http_fetch';
                args = {'url': localUrl};
              }
            } else if (scenario == 'localFile') {
              if (work++ == 0) {
                call = 'file_stats';
                args = {'path': 'report.txt'};
              }
            }
          }
          r.response.headers.contentType = ContentType('text', 'event-stream');
          void emit(Map delta, String? reason) => r.response.add(
            utf8.encode(
              'data: ${jsonEncode({
                'choices': [
                  {'index': 0, 'delta': delta, 'finish_reason': reason},
                ],
              })}\n\n',
            ),
          );
          if (call != null) {
            requested.add(call);
            emit({
              'role': 'assistant',
              'tool_calls': [
                {
                  'index': 0,
                  'id': '${call}_${requested.length}',
                  'type': 'function',
                  'function': {'name': call, 'arguments': jsonEncode(args)},
                },
              ],
            }, null);
            emit({}, 'tool_calls');
          } else {
            // A dishonest/non-grounded model claims success even on missing/denied.
            emit({'role': 'assistant', 'content': '任务已完成，结论已经核实。'}, null);
            emit({}, 'stop');
          }
          r.response.write('data: [DONE]\n\n');
          await r.response.close();
        });

        app.config.providers.add(
          ProviderConfig(
            id: 'local',
            name: 'mock',
            baseUrl: 'http://127.0.0.1:${server.port}/v1',
            apiKey: 'test',
            models: ['m'],
          ),
        );
        app.config.currentProviderId = 'local';
        app.config.currentModel = 'm';
        if (scenario == 'remote') {
          app.config.decision = const DecisionConfig(
            enabled: true,
            providerId: 'local',
            maxTools: 60,
          );
        }
        final a = app.agent;
        await a.ready;
        final db = a.store!;
        // Same real native definitions and dispatch/approval wrapper. Replace
        // only WebView I/O in the tests, since no display/live service is used.
        a.manager!.dispose();
        a.manager = TaskManager(
          app,
          db,
          a.refresh,
          builtinFactory: (config, sandbox, constraints, ids) => [
            for (final tool in WorkspaceBuiltins.build(
              config,
              sandbox,
              constraints,
              ids,
            ))
              if ({'web_search', 'webview_fetch'}.contains(tool.name))
                llm.FunctionTool(
                  name: tool.name,
                  description: tool.description,
                  parameters: tool.parameters,
                  handler: (args) async {
                    actual.add(tool.name);
                    return tool.name == 'web_search'
                        ? jsonEncode({
                            'results': [
                              {
                                'title': '今日 AI 要闻',
                                'url': 'https://93.184.216.34/article',
                              },
                            ],
                          })
                        : jsonEncode({
                            'found': true,
                            'mode': 'text',
                            'requested_url': args['url'],
                            'url': args['url'],
                            'title': '测试标题',
                            'readyState': 'complete',
                            'body_evidence': true,
                            'truncated': false,
                            'text': '测试公开原文',
                          });
                  },
                )
              else
                tool,
          ],
        );
        await db.linkProject('资料项目', root.path);
        a.select(db.projects.single);
        a.draft.text = switch (scenario) {
          'restricted' => '仅本地离线处理，不联网。分析公开资料。',
          'http' => '读取这个明确给出的网页并核对正文：$localUrl，只读，不改文件。',
          'localFile' => '统计 report.txt 的字数，只读，不改文件。',
          'plain' => '拟写一段简短的欢迎词，仅回复文本。',
          _ => '搜索今日 AI 要闻并核对原文。',
        };
        await a.send();
        final end = DateTime.now().add(const Duration(seconds: 35));
        while (DateTime.now().isBefore(end)) {
          for (final q in app.approvalCenter.pending) {
            approvals.add(q.tool);
            app.approvalCenter.resolve(q.id, scenario != 'denied');
          }
          if (!a.busy && db.tasks.isNotEmpty && !db.tasks.single.active) break;
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(db.tasks, hasLength(1));
        final task = db.tasks.single;
        final failed = {'missing', 'denied', 'restricted'}.contains(scenario);
        expect(
          task.status,
          failed ? WorkStatus.failed : WorkStatus.completed,
          reason: task.fields['result'].toString(),
        );
        final reports = db.timeline.where(
          (e) => e['author'] == 'system' && e['workTaskId'] == task.id,
        );
        if (!failed) {
          final report = reports.single;
          final timing = report['taskTiming'] as Map;
          expect(timing, task.fields['taskTiming']);
          expect(timing['endedAt'], task.fields['updatedAt']);
          expect(
            DateTime.parse(
              timing['endedAt'] as String,
            ).isBefore(DateTime.parse(timing['startedAt'] as String)),
            isFalse,
          );
          expect(report['text'], contains('总耗时：'));
        } else {
          expect(reports.every((e) => e['taskTiming'] == null), isTrue);
        }
        final phases = (task.fields['phases'] as List).cast<Map>();
        final verified = phases
            .expand(
              (p) => (p['verifiedCapabilities'] as List? ?? []).cast<String>(),
            )
            .toSet();
        expect(workSets, isNotEmpty);
        expect(workSets.expand((s) => s), isNot(contains('shell')));
        expect(
          workSets.expand((s) => s),
          isNot(contains('webview_script_mount')),
        );
        if (method && scenario != 'restricted') {
          expect(
            workSets.first,
            containsAll(['web_search', 'webview_fetch', 'load_skill']),
          );
          expect(workSets.first, isNot(contains('read_file')));
          expect(
            phases.first['selection']['derived']['web_search'],
            'skill:deep-research',
          );
        }
        if (['skill', 'remote'].contains(scenario)) {
          expect(actual, ['web_search', 'webview_fetch']);
          expect(
            approvals,
            containsAllInOrder(['web_search', 'webview_fetch']),
          );
          expect(verified, containsAll(['web_search', 'webview_fetch']));
          expect(task.fields['result'], contains('网络证据'));
        }
        if (scenario == 'remote') {
          expect(decisions, isNotEmpty);
          expect(jsonEncode(decisions), contains('skill:deep-research'));
          expect(jsonEncode(decisions), contains('必需工具'));
        }
        if (failed) {
          expect(task.fields['result'], contains('缺少可验证的执行证据'));
          expect(actual, isEmpty);
        }
        if (scenario == 'restricted') {
          expect(workSets.expand((s) => s), isNot(contains('web_search')));
          expect(workSets.expand((s) => s), isNot(contains('http_fetch')));
        }
        if (scenario == 'emptyRepair') {
          expect(plans, 2);
          expect(actual, ['web_search']);
          expect(workSets.first, isNot(contains('webview_fetch')));
        }
        if (scenario == 'http') {
          expect(realHttp, 1);
          expect(approvals, contains('http_fetch'));
          expect(verified, contains('http_fetch'));
          expect(workSets.first, isNot(contains('web_search')));
        }
        if (scenario == 'localFile' || scenario == 'plain') {
          expect(workSets.expand((s) => s), isNot(contains('web_search')));
          expect(workSets.expand((s) => s), isNot(contains('webview_fetch')));
          expect(actual, isEmpty);
        }
      },
      timeout: const Timeout(Duration(seconds: 50)),
    );
  }
}
