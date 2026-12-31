import 'package:xchat/ui/pages/agent_thread.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'sidebar_tab_test.dart' show buildState, pumpHome;

void main() {
  testWidgets('narrow agent thread shows copy actions for reply and code', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final state = (await tester.runAsync(buildState))!;
    await tester.runAsync(() async {
      await state.agent.ready;
      final store = state.agent.store!;
      await store.append(
        'past',
        'system',
        '旧日记录',
        createdAt: DateTime(2022, 3, 5, 8),
      );
      final id = await store.append('mock', 'user', '示例问题');
      await store.claim(id);
      await store.append(
        'answer',
        'assistant',
        '## 示例回复\n\n```dart\nprint(1);\n```',
        replyTo: id,
      );
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgentThread(agent: state.agent, store: state.agent.store!),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('示例问题'), findsOneWidget);
    expect(find.byTooltip('复制代码'), findsOneWidget);
    expect(find.byTooltip('复制回复'), findsOneWidget);
    expect(find.text('旧日记录'), findsNothing);
    final active = state.agent.store!.global;
    await tester.tap(find.text('历史消息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2022-03-05'));
    await tester.pumpAndSettle();
    expect(find.text('旧日记录'), findsOneWidget);
    expect(find.text('示例问题'), findsNothing);
    expect(state.agent.store!.global, active);
    await tester.tap(find.text('回到今天'));
    await tester.pumpAndSettle();
    expect(find.text('示例问题'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('flip and restore draft across notes and resize', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await tester.runAsync(() => state.agent.ready);
    await tester.runAsync(
      () => state.agent.store!.linkProject('测试项目', state.paths.sessionsDir),
    );
    await tester.runAsync(
      () => state.agent.store!.linkProject('另一项目', state.paths.projectsDir),
    );
    await pumpHome(tester, state);
    Future<void> tap(String label) async {
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('全局对话'), findsOneWidget);
    await tap('智能体');
    await tap('会话');
    expect(find.text('全局对话'), findsOneWidget);
    Future<void> check(String label) async {
      await tester.tap(find.byTooltip(label));
      await tester.pumpAndSettle();
    }

    await check('选中项目：测试项目');
    expect(find.text('项目记忆'), findsNothing);
    expect(find.widgetWithText(InputChip, '测试项目'), findsOneWidget);
    await check('选中项目：另一项目');
    expect(find.byTooltip('选中项目：测试项目'), findsOneWidget);
    expect(find.widgetWithText(InputChip, '另一项目'), findsOneWidget);
    await check('取消选中项目：另一项目');
    expect(find.byType(InputChip), findsNothing);
    expect(state.agent.project, isNull);
    await tap('测试项目');
    expect(find.text('项目记忆'), findsOneWidget);
    expect(state.agent.project, isNull);
    await tap('测试项目');
    await check('选中项目：测试项目');
    await tap('全局对话');
    expect(find.byType(InputChip), findsNothing);
    await tap('执行记录');
    expect(find.textContaining('原始会话'), findsOneWidget);
    await tap('关闭');
    await tap('全局记忆');
    expect(find.text('清除'), findsOneWidget);
    await tap('取消');
    await tester.enterText(find.byType(TextField).last, '草稿');
    await tap('笔记');
    await tap('智能体');
    expect(find.text('草稿'), findsOneWidget);
    tester.view.physicalSize = const Size(400, 800);
    await tester.pumpAndSettle();
    await tap('首页');
    await tap('智能体');
    expect(find.text('草稿'), findsOneWidget);
    await tap('智能体');
    expect(find.text('会话'), findsWidgets);
  });
}
