import 'package:xchat/agent/workspace/task_manager.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/state/agent_conversation.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('explicit names, duplicate projects and scoped capabilities', () async {
    final app = await buildState();
    final a = AgentConversation(app, respond: (entry) async => '答复');
    await a.ready;
    final db = a.store!;
    final p = await db.linkProject('财务', app.paths.sessionsDir);
    Future<void> send() async {
      a.draft.text = '清点财务目录';
      await a.send();
      while (a.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(a.error, isNull);
    }

    await send();
    expect(db.timeline.first['projectId'], p);
    expect(db.timeline.first['capabilities'], isEmpty);
    await db.linkProject('财务', app.paths.projectsDir);
    await send();
    expect(db.timeline.last['text'], contains('选择具体目录'));
    expect(db.timeline.last['projectId'], isNull);
    a.select(db.projects.first);
    await send();
    expect(db.timeline.last['projectId'], p);
    a.dispose();
  });
  test('independent clauses share a receipt and isolate constraints', () async {
    final app = await buildState();
    late TaskManager manager;
    final a = AgentConversation(
      app,
      respond: (entry) async {
        final create = manager
            .tools(entry)
            .singleWhere((t) => t.name == 'create_task');
        final receipt = await create.call({});
        expect(await create.call({}), receipt);
        return receipt as String;
      },
    );
    await a.ready;
    final db = a.store!;
    manager = TaskManager(
      app,
      db,
      () {},
      worker: (task) async => task.constraints,
    );
    await db.linkProject('北区', app.paths.sessionsDir);
    await db.linkProject('南区', app.paths.projectsDir);
    Future<void> send(String goal) async {
      a.draft.text = goal;
      await a.send();
      for (
        var i = 0;
        i < 500 && (a.busy || db.tasks.any((t) => t.fields['result'] == null));
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    await send('分析北区和南区的代码');
    await send('分析北区代码；删除南区文档');
    expect(db.tasks, isEmpty);
    await send('分析北区代码；检索南区文档');
    final saved = await AgentStore.open(app.paths);
    expect(
      saved.tasks.map((t) => t.fields['result']),
      unorderedEquals(['分析北区代码', '检索南区文档']),
      reason: db.timeline.toString(),
    );
    expect(saved.tasks.map((t) => t.fields['requestId']).toSet(), hasLength(1));
    expect(saved.tasks.map((t) => t.sessionId).toSet(), hasLength(2));
    a.dispose();
  });
}
