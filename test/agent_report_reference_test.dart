import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'package:xchat/state/agent_conversation.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  test(
    'ambiguous export clarifies; selected snapshot alone is approved; rebinding prevents export',
    () async {
      final root = await Directory.systemTemp.createTemp('xchat-reference');
      addTearDown(() => root.delete(recursive: true));
      final app = await buildState();
      final agent = AgentConversation(
        app,
        respond: (_) async => fail('no model call for local export'),
      );
      await agent.ready;
      final db = agent.store!;
      for (final name in ['北区', '南区']) {
        final dir = await Directory('${root.path}/$name').create();
        final id = await db.linkProject(name, dir.path);
        final task = await db.createTask(id, '同名报告');
        await db.start(db.tasks.last, name);
        await db.transition(
          task,
          WorkStatus.running,
          WorkStatus.completed,
          name,
          report: '$name 内容',
        );
      }
      Future<void> send(String text) async {
        agent.draft.text = text;
        await agent.send();
        for (var i = 0; i < 600; i++) {
          if (app.approvalCenter.hasPending) {
            final req = app.approvalCenter.pending.single;
            expect(req.tool, 'create_report');
            expect(req.arguments, contains('南区 内容'));
            expect(req.arguments, isNot(contains('北区 内容')));
            app.approvalCenter.resolve(req.id, true);
          }
          if (!agent.busy && !db.tasks.any((t) => t.active)) return;
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
        fail('timeout ${db.timeline} ${agent.manager?.error}');
      }

      await send('把它导出');
      expect(db.timeline.last['text'], contains('引用此报告'));
      final project = db.projects.last, task = db.tasks.last;
      final source = db.timeline.singleWhere((e) => e['workTaskId'] == task.id);
      agent.select(project, task, source['id']);
      await send('导出为 结果.md');
      expect(
        await File('${project.root}/结果.md').readAsString(),
        source['text'],
      );
      expect(await Directory(db.projects.first.root).list().isEmpty, true);
      final changed = await root.createTemp();
      await db.changeDirectory(project.id, changed.path);
      agent.select(db.projects.last, task, source['id']);
      await send('导出为 新报告.md');
      expect(db.timeline.last['text'], contains('目录已变更'));
      expect(await changed.list().isEmpty, true);
      agent.dispose();
    },
  );
}
