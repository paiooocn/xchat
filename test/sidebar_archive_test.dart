import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/data/config_repository.dart';
import 'package:xchat/data/index_repository.dart';
import 'package:xchat/data/project_repository.dart';
import 'package:xchat/data/session_repository.dart';
import 'package:xchat/data/template_repository.dart';
import 'package:xchat/state/app_state.dart';
import 'package:xchat/ui/pages/home_page.dart';
import 'package:xchat/ui/theme/app_theme.dart';
import 'helpers/test_theme.dart';

Future<AppState> buildState() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final tmp = Directory.systemTemp.createTempSync('xchat_sidebar_archive');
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

Future<void> pumpHome(
  WidgetTester tester,
  AppState state, {
  bool desktop = false,
  bool dark = false,
}) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppState>.value(
      value: state,
      child: MaterialApp(
        theme: desktop
            ? (dark ? AppTheme.dark() : AppTheme.light()).copyWith(
                platform: TargetPlatform.linux,
                splashFactory: InkRipple.splashFactory,
              )
            : testTheme(),
        home: HomePage(),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 20));
    if (condition()) return;
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
  }
  fail('等待超时');
}

Future<void> mouseClick(WidgetTester tester, TestGesture mouse, Finder target) async {
  final point = tester.getCenter(target);
  await mouse.moveTo(point);
  await tester.pumpAndSettle();
  await mouse.down(point);
  await mouse.up();
  await tester.pumpAndSettle();
}

void main() {
  for (final (name, action, title) in [
    ('Alpha', '编辑标签', '编辑项目标签（逗号分隔）'),
    ('G1', '重命名', '重命名'),
    ('G2', '重命名', '重命名'),
    ('A1', '编辑标签', '编辑标签（逗号分隔）'),
  ]) {
    final selected = name == 'G2';
    final dark = selected || name == 'A1';
    testWidgets('桌面鼠标移入${selected ? "已选中" : ""}$name 的更多菜单后仍能执行$action', (tester) async {
      final state = (await tester.runAsync(buildState))!;
      await pumpHome(tester, state, desktop: true, dark: dark);
      await tester.pumpAndSettle();
      if (name == 'A1') {
        await tester.tap(find.text('Alpha'));
        await tester.pumpAndSettle();
      }
      final row = name == 'Alpha'
          ? find.widgetWithText(ExpansionTile, name)
          : find.byKey(
              ValueKey('session-row-${state.sessions.firstWhere((s) => s.title == name).id}'),
            );
      if (selected) {
        await tester.tap(row);
        await pumpUntil(tester, () => tester.widget<ListTile>(row).selected);
        await tester.pumpAndSettle();
      }
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: tester.getCenter(row));
      await tester.pumpAndSettle();
      final more = find.descendant(of: row, matching: find.byIcon(Icons.more_vert));
      await mouseClick(tester, mouse, more);
      await mouseClick(tester, mouse, find.text(action));
      await pumpUntil(tester, () => find.byType(AlertDialog).evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AlertDialog, title), findsOneWidget);
      expect(more, selected ? findsOneWidget : findsNothing);
    });
  }

  testWidgets('桌面点击空白或按 Escape 取消更多菜单后恢复悬停显示', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state, desktop: true);
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    const outside = Offset(900, 40);
    await mouse.addPointer(location: outside);
    for (final name in ['Alpha', 'G1']) {
      await mouse.moveTo(tester.getCenter(find.text(name).last));
      await tester.pumpAndSettle();
      final more = find.byIcon(Icons.more_vert);
      await mouseClick(tester, mouse, more);
      await mouse.moveTo(outside);
      await tester.pumpAndSettle();
      expect(more, findsOneWidget);
      expect(find.text('编辑标签'), findsOneWidget);
      if (name == 'Alpha') {
        await mouse.down(outside);
        await mouse.up();
      } else {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      }
      await tester.pumpAndSettle();
      expect(find.text('编辑标签'), findsNothing);
      expect(more, findsNothing);
    }
  });

  testWidgets('滚动项目列表时最近会话、全局会话和项目标题的位置不变', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);
    tester.view.physicalSize = const Size(1120, 600);
    await tester.pumpAndSettle();
    final recent = find.byKey(const PageStorageKey('sidebar-recent-sessions'));
    await tester.tap(find.descendant(of: recent, matching: find.text('最近会话')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();
    final headers = [
      find.descendant(of: recent, matching: find.text('最近会话')),
      find.text('全局会话'),
      find.text('项目'),
    ];
    final positions = headers.map(tester.getTopLeft).toList();
    final before = tester.getTopLeft(find.text('Alpha')).dy;
    await tester.drag(
      find.byKey(const PageStorageKey('sidebar-project-scroll')),
      const Offset(0, -120),
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Alpha')).dy, lessThan(before));
    expect(headers.map(tester.getTopLeft).toList(), positions);
    for (final header in headers) {
      expect(header.hitTestable(), findsOneWidget);
    }
  });

  testWidgets('桌面悬停显示归档和更多，移开后隐藏', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state, desktop: true);
    final id = state.sessions.firstWhere((s) => s.title == 'G1').id;
    final row = find.byKey(ValueKey('session-row-$id'));
    final archive = find.byKey(ValueKey('archive-$id'));
    expect(archive, findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(row));
    await tester.pumpAndSettle();
    expect(archive.hitTestable(), findsOneWidget);
    await mouse.moveTo(const Offset(500, 10));
    await tester.pumpAndSettle();
    expect(archive, findsNothing);
  });

  for (final name in ['G1', 'A1']) {
    testWidgets('$name 单条归档后能撤销且保留原分组', (tester) async {
      final state = (await tester.runAsync(buildState))!;
      await pumpHome(tester, state);
      final session = state.sessions.firstWhere((s) => s.title == name);
      final projectId = session.projectId;
      if (projectId.isNotEmpty) {
        await tester.tap(find.text('Alpha'));
        await tester.pumpAndSettle();
      }
      final row = find.byKey(ValueKey('session-row-${session.id}'));
      expect(tester.widget<ListTile>(row).leading, isNull);
      expect(find.byType(Checkbox), findsNothing);
      final archive = find.byKey(ValueKey('archive-${session.id}'));
      final menu = find.descendant(of: row, matching: find.byIcon(Icons.more_vert));
      expect(tester.getCenter(archive).dx, lessThan(tester.getCenter(menu).dx));
      await tester.tap(archive);
      await pumpUntil(tester, () => find.text('撤销').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(row, findsNothing);
      expect(state.archivedSessions.single.id, session.id);
      expect(state.sessions.length, 4);
      await tester.tap(find.text('撤销'));
      await pumpUntil(tester, () => row.evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(state.archivedSessions, isEmpty);
      expect(state.sessions.firstWhere((s) => s.id == session.id).projectId, projectId);
    });
  }

  for (final name in ['G1', 'B1']) {
    testWidgets('从最近会话定位 $name 后立即打开该会话', (tester) async {
      final state = (await tester.runAsync(buildState))!;
      await pumpHome(tester, state);
      if (name == 'G1') {
        await tester.tap(find.text('全局会话'));
        await tester.pumpAndSettle();
      }
      tester.view.physicalSize = const Size(1120, 600);
      await tester.pumpAndSettle();
      await tester.tap(find.text('最近会话').first);
      await tester.pumpAndSettle();
      final id = state.sessions.firstWhere((s) => s.title == name).id;
      final original = find.byKey(ValueKey('session-row-$id'));
      expect(original, findsNothing);
      final recent = find.byKey(ValueKey('recent-session-$id'));
      expect(tester.widget<ListTile>(recent).leading, isNull);
      final button = find.byKey(ValueKey('locate-$id'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 260));
      await tester.pumpAndSettle();
      expect(original.hitTestable(), findsOneWidget);
      expect(tester.widget<ListTile>(original).selected, isTrue);
      // 最近会话行只反映实际选中状态，不受原始行临时高亮影响。
      await pumpUntil(tester, () => tester.widget<ListTile>(recent).selected);
      expect(find.byKey(const Key('welcome-input')), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(original).selected, isTrue);
    });
  }
}
