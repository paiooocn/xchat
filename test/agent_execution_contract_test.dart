import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/workspace/decision_provider.dart';
import 'package:xchat/agent/workspace/routing.dart';
import 'package:xchat/agent/workspace/task_manager.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/agent_limits.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/state/agent_conversation.dart';
import 'sidebar_tab_test.dart' show buildState;
import 'work_plan_fixture.dart';

void main() {
  test(
    'scheduler waits for the frozen directory and only executes after a safe recheck',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final db = await AgentStore.open(app.paths);
      final dir = await Directory.systemTemp.createTemp(
        'xchat-wait-directory-',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      final pid = await db.linkProject('可移动目录', dir.path);
      final entry = await db.append(
        'resource-request',
        'user',
        '检查目录',
        projectId: pid,
      );
      await db.createTask(
        pid,
        '检查目录',
        requestId: entry,
        commandId: '$entry:inventory',
      );
      await dir.delete();
      var calls = 0;
      final manager = TaskManager(
        app,
        db,
        () {},
        worker: (_) async {
          calls++;
          return '检查完毕';
        },
      );
      addTearDown(manager.dispose);
      Future<void> until(WorkStatus status) async {
        final deadline = DateTime.now().add(const Duration(seconds: 20));
        while (db.tasks.single.status != status) {
          if (manager.error != null) fail(manager.error!);
          if (DateTime.now().isAfter(deadline)) {
            fail('state: ${db.tasks.single.status}, expected: $status');
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }

      manager.schedule();
      await until(WorkStatus.waitingResource);
      expect(calls, 0);
      expect(db.tasks.single.fields['runId'], isNull);
      expect(await dir.exists(), isFalse);
      await expectLater(
        manager.control(db.tasks.single, WorkStatus.queued),
        throwsStateError,
      );
      expect(await dir.exists(), isFalse);
      await dir.create();
      await manager.control(db.tasks.single, WorkStatus.queued);
      await until(WorkStatus.waitingInput);
      expect(calls, 1);
    },
  );

  final previousHttp = HttpOverrides.current;
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = previousHttp;

  for (final prerequisiteSucceeds in [false, true]) {
    test(
      'explicit sequence survives restart, predecessor success=$prerequisiteSucceeds',
      () async {
        final app = await buildState();
        addTearDown(app.dispose);
        final db = await AgentStore.open(app.paths);
        await db.linkProject('开发', app.paths.projectsDir);
        await db.linkProject('财务', app.paths.sessionsDir);
        final id = await db.append('group', 'user', '分析开发文档；然后核对财务字数');
        await db.claim(id);
        final route = await AgentRouter(
          app,
          db,
          const LocalDecision(),
          allowRemote: false,
        ).route(db.messageById(id)!);
        final ids = await db.createBatch(
          id,
          (route['parts'] as List).cast<AgentJson>(),
        );
        expect(
          await db.createBatch(id, (route['parts'] as List).cast<AgentJson>()),
          ids,
        );
        final resumed = await AgentStore.open(app.paths);
        expect(resumed.tasks.last.fields['dependsOn'], ids.first);
        expect(resumed.tasks.last.status, WorkStatus.waitingResource);
        expect(await resumed.start(resumed.tasks.last, 'early'), isNull);
        final pred = await resumed.start(resumed.tasks.first, 'r1');
        await resumed.transition(
          pred!.id,
          WorkStatus.running,
          prerequisiteSucceeds ? WorkStatus.completed : WorkStatus.failed,
          'r1',
          report: '前项结果',
        );
        expect(
          resumed.tasks.last.status,
          prerequisiteSucceeds ? WorkStatus.queued : WorkStatus.failed,
        );
        expect(resumed.tasks.last.constraints, isNot(contains('开发')));
        expect(resumed.tasks.last.fields['runId'], isNull);
        await resumed.append('reply', 'assistant', '已受理', replyTo: id);
        if (!prerequisiteSucceeds) {
          expect(resumed.timeline.last['text'], contains('未执行'));
        }
      },
    );
  }

  test(
    'task outbox stays behind in-flight global reply, durable and only once',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final gate = Completer<void>(), started = Completer<void>();
      final a = AgentConversation(
        app,
        respond: (_) async {
          started.complete();
          await gate.future;
          return '全局答复';
        },
      );
      addTearDown(a.dispose);
      await a.ready;
      final db = a.store!;
      final p = await db.linkProject('只读', app.paths.projectsDir);
      final id = await db.createTask(p, '后台任务');
      await db.start(db.tasks.single, 'run');
      final start = (db.tasks.single.fields['taskTiming'] as Map)['startedAt'];
      a.draft.text = '现在怎么样？';
      await a.send();
      await started.future;
      await db.transition(
        id,
        WorkStatus.running,
        WorkStatus.completed,
        'run',
        report: '可追溯报告',
      );
      expect(db.tasks.single.status, WorkStatus.completed);
      final timing = Map.of(db.tasks.single.fields['taskTiming'] as Map);
      expect(timing['startedAt'], start);
      expect(timing['endedAt'], db.tasks.single.fields['updatedAt']);
      expect(
        (await AgentStore.open(
          app.paths,
        )).timeline.where((e) => e['workTaskId'] == id),
        isEmpty,
      );
      gate.complete();
      for (var i = 0; i < 1000 && a.busy; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(db.timeline.map((e) => e['author']), [
        'user',
        'assistant',
        'system',
      ]);
      expect(db.unreadTaskReports, 1);
      final report = db.timeline.last;
      expect(report['taskTiming'], timing);
      expect(report['text'], contains('开始时间：'));
      expect(report['text'], contains('结束时间：'));
      expect(report['text'], contains('总耗时：'));
      expect(
        DateTime.parse(
          db.timeline.elementAt(1)['createdAt'] as String,
        ).isAfter(DateTime.parse(timing['endedAt'] as String)),
        isTrue,
      );
      await db.markReportsSeen(report['seq'] as int);
      final restored = await AgentStore.open(app.paths);
      expect(restored.unreadTaskReports, 0);
      expect(restored.timeline.last, report);
    },
  );

  test(
    'scoped coordinator pause is idempotent and cannot replay after manual resume',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final db = await AgentStore.open(app.paths);
      final p = await db.linkProject('项目', app.paths.projectsDir);
      final id = await db.createTask(p, '待处理');
      final input = await db.append(
        'pause',
        'user',
        '请暂停这个任务',
        projectId: p,
        taskId: id,
        deferTask: true,
      );
      await db.claim(input);
      final manager = TaskManager(app, db, () {});
      addTearDown(manager.dispose);
      final tool = manager
          .tools(db.messageById(input)!)
          .singleWhere((t) => t.name == 'pause_task');
      final receipt = await tool.call({});
      expect(jsonDecode(receipt as String)['state'], 'paused');
      await manager.control(db.tasks.single, WorkStatus.queued);
      expect(await tool.call({}), receipt);
      expect(db.tasks.single.status, WorkStatus.queued);
      expect(
        manager
            .tools({...db.messageById(input)!, 'text': '为什么暂停任务？'})
            .map((t) => t.name),
        isNot(contains('pause_task')),
      );
    },
  );

  test(
    'frozen task limits span child, phase, restart and fail closed before paid request',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final db = await AgentStore.open(app.paths);
      await db.setLimits(
        const AgentLimits(
          tools: 2,
          requests: 4,
          budgetCents: 3,
          reserveCents: 2,
          childDepth: 0,
        ),
      );
      final p = await db.linkProject('p', app.paths.projectsDir);
      final id = await db.createTask(p, '验收');
      await db.setLimits(const AgentLimits());
      await db.start(db.tasks.single, 'r');
      await db.reserveModelRequest(id, 'r');
      await db.spend(id, 'r');
      final second = await AgentStore.open(app.paths);
      await expectLater(second.reserveModelRequest(id, 'r'), throwsStateError);
      await expectLater(second.child(id, runId: 'r'), throwsStateError);
      await second.spend(id, 'r');
      await expectLater(second.spend(id, 'r'), throwsStateError);
      expect(second.tasks.single.fields['modelRequests'], 1);
      expect(second.tasks.single.fields['reservedCents'], 2);
    },
  );

  for (final decision in ['accept', 'conflict', 'deny', 'budget']) {
    test('composer → streamed planner → previewed edit: $decision', () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final dir = await Directory.systemTemp.createTemp('xchat-edit-test');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/chapter.txt');
      await file.writeAsString('我在北方。');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final workRounds = <String>[];
      server.listen((r) async {
        final body = jsonDecode(await utf8.decoder.bind(r).join()) as Map;
        final names = (body['tools'] as List? ?? [])
            .map((e) => e['function']['name'])
            .toSet();
        if (names.contains('plan_work')) {
          workRounds.add('plan');
          await answerPlan(r, body, ['edit_text_file']);
          return;
        }
        final global = names.contains('create_task');
        if (!global) workRounds.add('work');
        final last = (body['messages'] as List).last;
        final tool = last['role'] == 'tool' && last['name'] != 'plan_work'
            ? null
            : global
            ? 'create_task'
            : 'edit_text_file';
        final args = global
            ? {'action': 'new'}
            : {'path': 'chapter.txt', 'before': '北方', 'after': '南方'};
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
        if (tool != null) {
          emit({
            'role': 'assistant',
            'tool_calls': [
              {
                'index': 0,
                'id': tool,
                'type': 'function',
                'function': {'name': tool, 'arguments': jsonEncode(args)},
              },
            ],
          }, null);
          emit({}, 'tool_calls');
        } else {
          emit({'role': 'assistant', 'content': global ? '已派发' : '替换结束'}, null);
          emit({}, 'stop');
        }
        r.response.write('data: [DONE]\n\n');
        await r.response.close();
      });
      app.config.providers.add(
        ProviderConfig(
          id: 'local',
          baseUrl: 'http://127.0.0.1:${server.port}/v1',
          apiKey: 'test',
          models: ['m'],
        ),
      );
      app.config.currentProviderId = 'local';
      app.config.currentModel = 'm';
      final a = app.agent;
      await a.ready;
      final db = a.store!;
      if (decision == 'budget') {
        await db.setLimits(const AgentLimits(requests: 1));
      }
      await db.linkProject('小说', dir.path);
      a.select(db.projects.single);
      a.draft.text = '修改 chapter.txt：把北方替换成南方';
      await a.send();
      final approvals = <String>[];
      final deadline = DateTime.now().add(const Duration(seconds: 35));
      while (DateTime.now().isBefore(deadline)) {
        final q = app.approvalCenter.pending.firstOrNull;
        if (q != null) {
          approvals.add(q.tool);
          if (q.tool == 'edit_text_file') {
            expect(jsonDecode(q.arguments)['after'], '南方');
            if (decision == 'conflict') await file.writeAsString('外部修改。');
          }
          app.approvalCenter.resolve(
            q.id,
            q.tool != 'edit_text_file' || decision != 'deny',
          );
        }
        if (!a.busy && db.tasks.isNotEmpty && !db.tasks.single.active) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(
        db.tasks.single.status,
        decision == 'accept' ? WorkStatus.completed : WorkStatus.failed,
        reason: db.tasks.single.fields['result']?.toString(),
      );
      expect(await file.readAsString(), switch (decision) {
        'accept' => '我在南方。',
        'conflict' => '外部修改。',
        _ => '我在北方。',
      });
      if (decision == 'budget') {
        expect(workRounds, ['plan']);
        expect(approvals, isEmpty);
      } else {
        expect(
          approvals,
          containsAllInOrder(['project_read', 'edit_text_file']),
        );
      }
    }, timeout: const Timeout(Duration(seconds: 60)));
  }
}
