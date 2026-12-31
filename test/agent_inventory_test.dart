import 'work_plan_fixture.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  test(
    'global creates read-only inventory and receives attributed report',
    () async {
      final app = await buildState();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final seen = <Set<String>>[];
      server.listen((request) async {
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        if (await answerPlan(request, body, [
          'inventory_root',
          'delegate_task',
        ])) {
          return;
        }
        final names = (body['tools'] as List)
            .map((e) => e['function']['name'] as String)
            .toSet();
        seen.add(names);
        final work = names.contains('inventory_root');
        final last = (body['messages'] as List).last;
        final again =
            last['role'] == 'tool' && last['tool_call_id'] != 'planning';
        final delegate =
            names.contains('delegate_task') &&
            again &&
            (body['messages'] as List)
                    .where(
                      (m) =>
                          m['role'] == 'tool' &&
                          m['tool_call_id'] != 'planning',
                    )
                    .length ==
                1;
        final name = delegate
            ? 'delegate_task'
            : work
            ? 'inventory_root'
            : 'create_task';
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

        if (again && !delegate) {
          chunk({'content': work ? '清点完成' : '已提交'}, null);
          chunk({}, 'stop');
        } else {
          chunk({
            'role': 'assistant',
            'tool_calls': [
              {
                'index': 0,
                'id': delegate ? 'call_2' : 'call_1',
                'type': 'function',
                'function': {
                  'name': name,
                  'arguments': work ? '{}' : jsonEncode({'action': 'new'}),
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
      app.config.toolApprovals['inventory_root'] = 3;
      final a = app.agent;
      await a.ready;
      final db = a.store!;
      final dir = await Directory(app.paths.root).createTemp();
      await File('${dir.path}/example').writeAsString('keep');
      await db.linkProject('测试', dir.path);
      a.select(db.projects.single);
      a.draft.text = '清点顶层目录';
      await a.send();
      Future<void> waitApproval() async {
        for (var i = 0; i < 300 && !app.approvalCenter.hasPending; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
      }

      await waitApproval();
      final approval = app.approvalCenter.pending.single;
      expect(approval.scope!.workTaskId, db.tasks.single.id);
      expect(approval.scope!.root, dir.path);
      expect(db.tasks.single.status, WorkStatus.waitingApproval);
      app.approvalCenter.resolve(approval.id, true);
      await waitApproval();
      final sub = app.approvalCenter.pending.single;
      expect(sub.sessionId, isNot(approval.sessionId));
      expect(sub.scope, approval.scope);
      app.approvalCenter.resolve(sub.id, true);
      for (var i = 0; i < 300; i++) {
        if (!a.busy && !db.tasks.any((t) => t.active)) break;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(
        db.tasks.singleOrNull?.status,
        WorkStatus.completed,
        reason: '${db.timeline} ${a.error} ${a.manager?.error}',
      );
      expect(
        seen
            .where((s) => s.contains('inventory_root'))
            .any((s) => s.length == 1),
        isTrue,
      );
      expect(
        seen.first,
        unorderedEquals([
          'list_projects',
          'list_tasks',
          'get_task_result',
          'create_task',
        ]),
      );
      final child = db.links.singleWhere((l) => l.role == AgentRole.child);
      expect(child.parent, db.tasks.single.sessionId);
      expect((await db.read(child.id)).sandbox, dir.path);
      expect(db.tasks.single.fields['usedCalls'], 3);
      expect(db.tasks.single.fields['result'], contains('顶层 1 项'));
      expect(await dir.list().length, 1);
      expect(
        db.timeline.where((e) => e['author'] == 'assistant').single['text'],
        '已提交',
      );
      a.draft.text = '重新清点';
      await a.send();
      await waitApproval();
      final secondParent = app.approvalCenter.pending.single;
      app.approvalCenter.resolve(secondParent.id, true);
      await waitApproval();
      final stale = app.approvalCenter.pending.single;
      expect(stale.scope!.runId, secondParent.scope!.runId);
      expect(stale.sessionId, isNot(secondParent.sessionId));
      await a.manager!.control(db.tasks.last, WorkStatus.cancelled);
      app.approvalCenter.resolve(stale.id, true);
      for (var i = 0; i < 300 && (a.busy || db.tasks.last.active); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      expect(db.tasks.last.status, WorkStatus.cancelled);
      expect(app.approvalCenter.hasPending, isFalse);
      app.dispose();
    },
  );
}
