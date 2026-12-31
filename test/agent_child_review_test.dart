import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/workspace/child_review.dart';
import 'package:xchat/agent/workspace/context_manager.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/session_message.dart';

import 'sidebar_tab_test.dart' show buildState;
import 'work_plan_fixture.dart';

void main() {
  final http = HttpOverrides.current;
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = http;

  test(
    'a child only sees named materials; the parent gets a bounded receipt, not its raw logs',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final dir = await Directory.systemTemp.createTemp('xchat-child-review');
      addTearDown(() => dir.delete(recursive: true));
      final log = '材料内文仅限子会话-RAW' * 4000;
      await File('${dir.path}/audit.log').writeAsString('第一行\n$log\n第三行');
      await File('${dir.path}/other.log').writeAsString('其他材料不可见');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final childPayloads = <String>[], parentPayloads = <String>[];
      Map? receipt;
      var serial = 0;
      server.listen((req) async {
        final b = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
        if (await answerPlan(req, b, ['read_file', 'delegate_task'])) return;
        final tools = (b['tools'] as List)
            .map((v) => v['function']['name'])
            .toSet();
        final m = b['messages'] as List;
        final text = jsonEncode(m);
        String? name;
        var args = <String, Object>{};
        var answer = '';
        if (tools.contains('create_task')) {
          if (m.last['role'] == 'tool') {
            answer = '已受理';
          } else {
            name = 'create_task';
            args = {'action': 'new'};
          }
        } else if (tools.contains('delegate_task')) {
          parentPayloads.add(text);
          if ((m.last['tool_call_id'] ?? '').toString().startsWith(
            'delegate_task',
          )) {
            receipt = jsonDecode(m.last['content'] as String) as Map;
            answer = '已按子会话所列证据核对。';
          } else {
            name = 'delegate_task';
            args = {
              'goal': '查核日志第 2 行',
              'paths': ['audit.log'],
              'maxReads': 3,
            };
          }
        } else {
          expect(tools, {'read_file'});
          childPayloads.add(text);
          if (childPayloads.length <= 2) {
            name = 'read_file';
            args = {
              'path': childPayloads.length == 1 ? 'other.log' : 'audit.log',
              'start_line': 2,
              'end_line': 2,
            };
          } else {
            answer = '第二行包含重复日志，已核对该行。';
          }
        }
        req.response.headers.set('content-type', 'text/event-stream');
        void emit(Map delta, String? finish) {
          req.response.add(
            utf8.encode(
              'data: ${jsonEncode({
                'choices': [
                  {'index': 0, 'delta': delta, 'finish_reason': finish},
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
                'id': '${name}_${serial++}',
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
        req.response.add(utf8.encode('data: [DONE]\n\n'));
        await req.response.close();
      });
      app.config.providers.add(
        ProviderConfig(
          id: 'local',
          name: 'local',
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
      await db.linkProject('审阅', dir.path);
      a.select(db.projects.single);
      a.draft.text = '只读核对 audit.log 的第二行';
      await a.send();
      for (var i = 0; i < 1800; i++) {
        for (final r in app.approvalCenter.pending.toList()) {
          app.approvalCenter.resolve(r.id, true);
        }
        if (!a.busy &&
            db.tasks.isNotEmpty &&
            db.tasks.every((t) => !t.active)) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        db.tasks.single.status,
        WorkStatus.completed,
        reason: '${db.timeline} ${a.manager?.error}',
      );
      final id = db.links.singleWhere((l) => l.role == AgentRole.child).id;
      expect(receipt?['sessionId'], id);
      expect(receipt?['status'], 'reviewed');
      expect(receipt?['evidence'], ['audit.log:2']);
      expect(receipt?['changedFiles'], isEmpty);
      expect(childPayloads.last, contains('材料内文仅限子会话-RAW'));
      expect(childPayloads.last, isNot(contains('其他材料不可见')));
      expect(childPayloads[1], contains('文件不在本次材料清单中'));
      expect(parentPayloads.join(''), isNot(contains('材料内文仅限子会话-RAW')));
      expect(
        (await db.read(
          id,
        )).messages.any((m) => m.role == MessageRole.tool && m.isError),
        isTrue,
      );
      expect(db.tasks.single.fields['usedCalls'], 2);
      expect(await dir.list().length, 2);
    },
  );
  test('file delegation cannot grant a missing capability or call budget', () {
    expect(
      () => ChildReview.parse(
        {
          'goal': 'check',
          'paths': ['a.log'],
        },
        ['delegate_task'],
      ),
      throwsStateError,
    );
    expect(
      () => ChildReview.parse(
        {
          'goal': 'check',
          'paths': ['a.log', 'b.log'],
          'maxReads': 1,
        },
        ['read_file'],
      ),
      throwsFormatException,
    );
    expect(
      () => ChildReview.parse(
        {
          'goal': 'check',
          'paths': ['a.log'],
          'tools': ['shell'],
        },
        ['read_file'],
      ),
      throwsStateError,
    );
  });
  test(
    'compact child tools to immutable receipt references without replacing active work or summarizing raw data',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final db = await AgentStore.open(app.paths);
      final p = await db.linkProject('P', app.paths.sessionsDir);
      final t = await db.createTask(p, '核对', constraints: '只读');
      await db.start(db.tasks.single, 'run');
      final work = db.tasks.single.sessionId;
      final old = await db.child(t, runId: 'run');
      final child = await db.read(old);
      child.messages.addAll([
        SessionMessage(role: MessageRole.user, content: '证据在哪？'),
        SessionMessage(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCallData(
              id: 'call1',
              name: 'read_file',
              arguments: '{"path":"a.log"}',
            ),
          ],
        ),
        SessionMessage(
          role: MessageRole.tool,
          toolCallId: 'call1',
          toolName: 'read_file',
          content: '仅旧 XML 的数据' * 1800,
        ),
        SessionMessage(role: MessageRole.assistant, content: '在 a.log:2。'),
      ]);
      await db.write(child);
      final mgr = ContextManager(
        db,
        summarize: (_) => throw StateError('不应发送摘要请求'),
      );
      final next = await mgr.prepare(
        old,
        ProviderConfig(id: 'local'),
        'm',
        '再核对',
        inputBudget: 1800,
      );
      expect(db.tasks.single.sessionId, work);
      expect(db.links.singleWhere((l) => l.id == next.id).parent, work);
      expect(next.conversation.single.content, contains('$old#2-3'));
      expect(next.conversation.single.content, contains('在 a.log:2。'));
      expect(next.conversation.single.content, isNot(contains('仅旧 XML 的数据')));
      expect(
        (await db.read(
          old,
        )).messages.singleWhere((m) => m.role == MessageRole.tool).content,
        contains('仅旧 XML 的数据'),
      );
      await expectLater(
        db.continueSession(old, 'duplicate'),
        throwsFormatException,
      );
    },
  );
  test('bad tool pairing is rejected even if ids balance eventually', () async {
    final app = await buildState();
    addTearDown(app.dispose);
    final db = await AgentStore.open(app.paths);
    final s = await db.read(db.global);
    s.messages.addAll([
      SessionMessage(
        role: MessageRole.assistant,
        toolCalls: [ToolCallData(id: 'id', name: 'read_file', arguments: '{}')],
      ),
      SessionMessage(role: MessageRole.user, content: '新的输入' * 1000),
      SessionMessage(
        role: MessageRole.tool,
        toolCallId: 'id',
        toolName: 'read_file',
        content: '错位结果',
      ),
      SessionMessage(role: MessageRole.assistant, content: '结束'),
    ]);
    await db.write(s);
    await expectLater(
      ContextManager(db).prepare(
        s.id,
        ProviderConfig(id: 'local'),
        'm',
        '后续',
        inputBudget: 1200,
      ),
      throwsStateError,
    );
    expect(db.global, s.id);
  });
}
