import 'package:xchat/llm/outbound_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/workspace/context_manager.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/session_message.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'only previous project and task queries expire on focus change',
    () async {
      final db = await AgentStore.open((await buildState()).paths);
      final session = await db.read(db.global);
      void query(String name, String id, String result) {
        session.messages.addAll([
          SessionMessage(
            role: MessageRole.assistant,
            toolCalls: [ToolCallData(id: id, name: name, arguments: '{}')],
          ),
          SessionMessage(
            role: MessageRole.tool,
            toolName: name,
            toolCallId: id,
            content: result,
          ),
        ]);
      }

      session.messages.add(
        SessionMessage(role: MessageRole.user, content: '有哪些项目'),
      );
      query('list_projects', 'a', '{"selected":null}');
      query('list_tasks', 'b', '[]');
      session.messages.add(
        SessionMessage(role: MessageRole.user, content: '现在呢'),
      );
      query('list_projects', 'c', '{"selected":"p"}');
      final messages = await buildChatMessages(
        session,
        provider: ProviderConfig(id: 'fake'),
        agentScope: '{"selected":"p","tools":["create_task"]}',
      );
      final contents = messages.map((m) => m.content).toList();
      expect(contents, isNot(contains('{"selected":null}')));
      expect(contents, isNot(contains('[]')));
      expect(
        contents,
        contains('【本轮状态】{"selected":"p","tools":["create_task"]}\n现在呢'),
      );
      expect(contents.last, '{"selected":"p"}');
      expect(
        session.messages.lastWhere((m) => m.toolCallId == 'a').content,
        '{"selected":null}',
      );
    },
  );

  for (final work in [true, false]) {
    test('handoff retains original, queue and budget work=$work', () async {
      final app = await buildState();
      final db = await AgentStore.open(app.paths);
      if (work) {
        final p = await db.linkProject('P', app.paths.sessionsDir);
        await db.createTask(p, '目标', constraints: '只读');
        await db.start(db.tasks.single, 'run');
        await db.spend(db.tasks.single.id, 'run');
      }
      final old = work ? db.tasks.single.sessionId : db.global;
      final session = await db.read(old);
      session.messages.addAll([
        SessionMessage(role: MessageRole.user, content: '长记录' * 500),
        SessionMessage(role: MessageRole.assistant, content: '结论'),
      ]);
      await db.write(session);
      final provider = ProviderConfig(id: 'fake');
      await expectLater(
        ContextManager(
          db,
          summarize: (_) async => '',
        ).prepare(old, provider, 'm', '下一条', inputBudget: 1200),
        throwsStateError,
      );
      expect(work ? db.tasks.single.sessionId : db.global, old);
      final next = await ContextManager(
        db,
        summarize: (_) async {
          await db.append(
            'late',
            'user',
            '新要求',
            projectId: work ? db.projects.single.id : null,
            taskId: work ? db.tasks.single.id : null,
          );
          return '已核对';
        },
      ).prepare(old, provider, 'm', '下一条', inputBudget: 1200);
      final reloaded = await AgentStore.open(app.paths);
      expect(next.id, isNot(old));
      expect(reloaded.timeline.single['delivery'], 'pending');
      expect(
        (await reloaded.read(old)).conversation.first.content,
        '长记录' * 500,
      );
      expect(next.conversation.last.content, contains('已核对'));
      expect(reloaded.links.last.previous, old);
      if (work) {
        expect(next.sandbox, session.sandbox);
        expect(reloaded.tasks.single.fields['usedCalls'], 1);
        expect(reloaded.tasks.single.constraints, '只读');
        expect(reloaded.pendingFor(db.tasks.single.id), hasLength(1));
      } else {
        expect(reloaded.global, next.id);
      }
    });
  }
}
