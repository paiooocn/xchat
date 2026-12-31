import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/models/agent_workspace.dart';

import 'sidebar_tab_test.dart' show buildState, pumpHome, pumpUntilFound;

void main() {
  testWidgets(
    'completion timing appears live in the global Agent conversation',
    (tester) async {
      final app = (await tester.runAsync(buildState))!;
      final agent = (await tester.runAsync(() async {
        await app.agent.ready;
        return app.agent;
      }))!;
      late String task;
      await tester.runAsync(() async {
        final db = agent.store!;
        final project = await db.linkProject('计时项目', app.paths.projectsDir);
        task = await db.createTask(project, '实际工作任务');
        await db.start(db.tasks.single, 'work');
      });
      await pumpHome(tester, app);
      await tester.tap(find.text('会话').last);
      await tester.pumpAndSettle();
      expect(find.text('全局对话'), findsOneWidget);
      final start = find.textContaining('开始时间：', findRichText: true);
      expect(start, findsNothing);
      await tester.runAsync(() async {
        await agent.store!.transition(
          task,
          WorkStatus.running,
          WorkStatus.completed,
          'work',
          report: '真实任务完成报告',
        );
        agent.refresh();
      });
      expect(await pumpUntilFound(tester, start), isTrue);
      expect(find.textContaining('结束时间：', findRichText: true), findsOneWidget);
      expect(find.textContaining('总耗时：', findRichText: true), findsOneWidget);
      expect(
        find.textContaining('真实任务完成报告', findRichText: true),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        app.dispose();
      });
    },
  );
}
