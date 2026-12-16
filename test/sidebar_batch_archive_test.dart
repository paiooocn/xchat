import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/data/config_repository.dart';
import 'package:xchat/data/index_repository.dart';
import 'package:xchat/data/project_repository.dart';
import 'package:xchat/data/session_repository.dart';
import 'package:xchat/data/template_repository.dart';
import 'package:xchat/models/project.dart';
import 'package:xchat/state/app_state.dart';
import 'package:xchat/ui/pages/home_page.dart';
import 'helpers/test_theme.dart';

const Color kBatchBlue = Color(0xFF1565C0);
const Color kBatchRed = Color(0xFFC62828);

Future<AppState> buildState() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final tmp = Directory.systemTemp.createTempSync('xchat_batch_archive');
  final paths = await AppPaths.init(overrideRoot: tmp.path);
  final index = IndexRepository(paths);
  final state = AppState(
    paths: paths,
    configRepository: ConfigRepository(paths),
    sessionRepository: SessionRepository(paths, index),
    templateRepository: TemplateRepository(paths),
    projectRepository: ProjectRepository(paths, index),
    indexRepository: index,
  );
  await state.load();

  final alpha = await state.createProject(name: 'Alpha');
  final beta = await state.createProject(name: 'Beta');
  await state.createSession(title: 'G1');
  await state.createSession(title: 'G2');
  await state.createSession(title: 'A1', projectId: alpha.id);
  await state.createSession(title: 'A2', projectId: alpha.id);
  await state.createSession(title: 'B1', projectId: beta.id);
  return state;
}

Future<Project> projectByTitle(AppState state, String name) async =>
    state.projects.firstWhere((p) => p.name == name);

Future<void> pumpHome(WidgetTester tester, AppState state) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppState>.value(
      value: state,
      child: MaterialApp(theme: testTheme(), home: HomePage()),
    ),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

Color? iconColor(WidgetTester tester, Key key) => tester
    .widget<Icon>(
      find.descendant(
        of: find.byKey(key),
        matching: find.byIcon(Icons.archive_outlined),
      ),
    )
    .color;

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  fail('等待超时');
}

void main() {
  testWidgets('全局会话批量归档：三态颜色 + 复选框 + 归档选中项', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    const scopeKey = Key('batch-archive-global');

    // 未开启：灰色、无复选框。
    expect(iconColor(tester, scopeKey), isNot(kBatchBlue));
    expect(iconColor(tester, scopeKey), isNot(kBatchRed));
    expect(find.byType(Checkbox), findsNothing);

    // 点一次：开启批量归档（深蓝），全局会话行出现复选框（运行中的除外）。
    await tester.tap(find.byKey(scopeKey));
    await tester.pumpAndSettle();
    expect(iconColor(tester, scopeKey), kBatchBlue);
    expect(find.byType(Checkbox), findsNWidgets(2));

    // 勾选 G1 → 深红 + tooltip 带数量。
    await tester.tap(find.widgetWithText(ListTile, 'G1'));
    await tester.pumpAndSettle();
    expect(iconColor(tester, scopeKey), kBatchRed);
    expect(find.byTooltip('归档选中的 1 个会话'), findsOneWidget);

    // 再点图标：归档 G1（G2 不受影响），退出批量模式（回灰、复选框消失）。
    await tester.tap(find.byKey(scopeKey));
    await pumpUntil(
      tester,
      () => state.sessions.every((s) => s.title != 'G1'),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Checkbox), findsNothing);
    expect(iconColor(tester, scopeKey), isNot(kBatchBlue));
    expect(iconColor(tester, scopeKey), isNot(kBatchRed));
    expect(state.sessions.any((s) => s.title == 'G2'), isTrue);
    expect(state.archivedSessions.any((s) => s.title == 'G1'), isTrue);
    expect(find.text('已归档 1 个会话'), findsOneWidget);
  });

  testWidgets('项目批量归档只作用于目标项目的会话', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    final alpha = await tester.runAsync(() => projectByTitle(state, 'Alpha'));
    final beta = await tester.runAsync(() => projectByTitle(state, 'Beta'));
    await pumpHome(tester, state);

    final alphaKey = Key('batch-archive-project-${alpha!.id}');
    final betaKey = Key('batch-archive-project-${beta!.id}');

    // 展开 Alpha（Beta 保持折叠）。
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();

    // 开启 Alpha 的批量归档：只有 Alpha 的两行出现复选框。
    await tester.tap(find.byKey(alphaKey));
    await tester.pumpAndSettle();
    expect(iconColor(tester, alphaKey), kBatchBlue);
    expect(iconColor(tester, betaKey), isNot(kBatchBlue));
    expect(find.byType(Checkbox), findsNWidgets(2));

    await tester.tap(find.widgetWithText(ListTile, 'A1'));
    await tester.pumpAndSettle();
    expect(iconColor(tester, alphaKey), kBatchRed);

    // 归档：只归档 A1，Beta 的 B1 与 A2 仍在。
    await tester.tap(find.byKey(alphaKey));
    await pumpUntil(
      tester,
      () => state.sessions.every((s) => s.title != 'A1'),
    );
    await tester.pumpAndSettle();
    expect(state.archivedSessions.any((s) => s.title == 'A1'), isTrue);
    expect(state.sessions.any((s) => s.title == 'A2'), isTrue);
    expect(state.sessions.any((s) => s.title == 'B1'), isTrue);
    expect(state.archivedSessions.any((s) => s.title == 'B1'), isFalse);
    expect(find.byType(Checkbox), findsNothing);
  });

  testWidgets('未勾选时再点图标 = 退出批量归档', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    const scopeKey = Key('batch-archive-global');

    await tester.tap(find.byKey(scopeKey));
    await tester.pumpAndSettle();
    expect(iconColor(tester, scopeKey), kBatchBlue);
    expect(find.byType(Checkbox), findsNWidgets(2));

    await tester.tap(find.byKey(scopeKey));
    await tester.pumpAndSettle();
    expect(iconColor(tester, scopeKey), isNot(kBatchBlue));
    expect(find.byType(Checkbox), findsNothing);
    // 什么都没被归档。
    expect(state.archivedSessions, isEmpty);
  });
}
