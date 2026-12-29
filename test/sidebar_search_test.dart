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
import 'package:xchat/state/app_state.dart';
import 'package:xchat/ui/pages/home_page.dart';
import 'package:xchat/ui/widgets/tag_filter_chip.dart';
import 'helpers/test_theme.dart';

Future<AppState> buildState() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  final tmp = Directory.systemTemp.createTempSync('xchat_sidebar_search');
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
  final gamma = await state.createProject(name: 'Gamma');
  await state.setProjectTags(alpha.id, <String>['t-alpha']);
  await state.setProjectTags(beta.id, <String>['t-beta']);
  await state.setProjectTags(gamma.id, <String>['t-gamma']);

  await state.createSession(
    title: 'GlobalOne',
    tags: <String>['t-global'],
  );
  await state.createSession(
    title: 'Inner',
    projectId: alpha.id,
    tags: <String>['t-inner'],
  );
  await state.createSession(
    title: 'Member',
    projectId: beta.id,
    tags: <String>['t-beta'],
  );
  // 只有项目标签、自身无标签的会话（靠继承参与筛选）。
  await state.createSession(title: 'PlainInGamma', projectId: gamma.id);
  // 自身无标签的全局会话（任何标签筛选都该把它筛掉）。
  await state.createSession(title: 'LooseOne');
  return state;
}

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

Future<void> openSearch(WidgetTester tester) async {
  if (find.byKey(const Key('sidebar-search')).evaluate().isEmpty) {
    await tester.tap(find.byKey(const Key('sidebar-toggle-search')));
    await tester.pumpAndSettle();
  }
}

Future<void> search(WidgetTester tester, String text) async {
  await openSearch(tester);
  await tester.enterText(find.byKey(const Key('sidebar-search')), text);
  await tester.pumpAndSettle();
}

/// 交替推进假时钟与真实事件循环（落盘是真实 I/O，见 GOTCHAS §14）。
Future<void> pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 20));
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  fail('等待超时：$finder');
}

void main() {
  testWidgets('会话 Tab 有搜索框，标签 badge 展示在会话/项目行上', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    expect(find.byKey(const Key('sidebar-search')), findsNothing);
    expect(find.widgetWithText(FilterChip, 't-alpha'), findsOneWidget);
    // 项目名与全局会话标题默认可见。
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Beta'), findsOneWidget);
    expect(find.text('GlobalOne'), findsOneWidget);
    // 筛选浮层关闭时，项目行仍显示标签。
    expect(find.text('t-alpha'), findsWidgets);
    expect(find.text('t-beta'), findsWidgets);
  });

  testWidgets('纯文本搜索项目：只显示命中的项目', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    await search(tester, 'Alpha');
    expect(find.widgetWithText(ExpansionTile, 'Alpha'), findsOneWidget);
    expect(find.widgetWithText(ExpansionTile, 'Beta'), findsNothing);
    expect(find.widgetWithText(ListTile, 'GlobalOne'), findsNothing);
  });

  testWidgets(r'$文本搜索全局会话：只显示命中的全局会话', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    await search(tester, r'$Global');
    expect(find.widgetWithText(ListTile, 'GlobalOne'), findsOneWidget);
    expect(find.widgetWithText(ExpansionTile, 'Alpha'), findsNothing);
    expect(find.widgetWithText(ExpansionTile, 'Beta'), findsNothing);
  });

  testWidgets('#文本搜索标签：项目与会话都按标签过滤', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    await search(tester, '#t-beta');
    expect(find.widgetWithText(ExpansionTile, 'Beta'), findsOneWidget);
    expect(find.widgetWithText(ExpansionTile, 'Alpha'), findsNothing);
    expect(find.widgetWithText(ListTile, 'GlobalOne'), findsNothing);
  });

  testWidgets('点标签 chip 筛选：项目与全局会话都收敛', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    await tester.tap(find.widgetWithText(FilterChip, 't-beta'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ExpansionTile, 'Beta'), findsOneWidget);
    expect(find.widgetWithText(ExpansionTile, 'Alpha'), findsNothing);
    expect(find.widgetWithText(ListTile, 'GlobalOne'), findsNothing);
  });

  testWidgets('项目行「编辑标签」：保存后 badge / chip 更新', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    final tile = find.widgetWithText(ExpansionTile, 'Alpha');
    await tester.tap(
      find.descendant(of: tile, matching: find.byIcon(Icons.more_vert)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑标签'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      't-new',
    );
    await tester.tap(find.text('确定'));
    await pumpUntilFound(tester, find.descendant(of: find.byType(ExpansionTile), matching: find.text('t-new')));
    await tester.pumpAndSettle();

    // 新标签同时出现在筛选 chip 与项目行 badge 上。
    expect(find.widgetWithText(FilterChip, 't-new'), findsOneWidget);
    expect(find.text('t-new'), findsWidgets);
  });

  testWidgets('项目标签 chip 命中归属会话（自身无标签也留下）', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    await tester.ensureVisible(find.widgetWithText(FilterChip, 't-gamma'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, 't-gamma'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ExpansionTile, 'Gamma'), findsOneWidget);
    expect(find.widgetWithText(ExpansionTile, 'Alpha'), findsNothing);
    // 无标签的全局会话被筛掉。
    expect(find.widgetWithText(ListTile, 'LooseOne'), findsNothing);

    await search(tester, 'Alpha');
    await tester.tap(find.byKey(const Key('sidebar-toggle-search')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('sidebar-search')), findsNothing);
    expect(find.widgetWithText(ExpansionTile, 'Gamma'), findsOneWidget);
    expect(find.widgetWithText(ExpansionTile, 'Alpha'), findsNothing);
    // 展开项目：靠继承命中的会话仍在项目分组里（而不是变成孤儿）。
    final gamma = find.widgetWithText(ExpansionTile, 'Gamma');
    expect(find.descendant(of: gamma, matching: find.byKey(const ValueKey('folder-closed'))), findsOneWidget);
    await tester.tap(find.text('Gamma'));
    await tester.pumpAndSettle();
    expect(find.descendant(of: gamma, matching: find.byKey(const ValueKey('folder-open'))), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'PlainInGamma'), findsOneWidget);
    expect(find.byIcon(Icons.folder_off_outlined), findsNothing);

    // 继承不写回会话自身标签。
    final plain = state.sessions.firstWhere((s) => s.title == 'PlainInGamma');
    expect(plain.tags, isEmpty);
  });

  testWidgets('#项目标签 同样命中归属会话', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    await search(tester, '#t-gamma');
    expect(find.widgetWithText(ExpansionTile, 'Gamma'), findsOneWidget);
    expect(find.widgetWithText(ExpansionTile, 'Beta'), findsNothing);
    expect(find.widgetWithText(ListTile, 'GlobalOne'), findsNothing);
  });

  testWidgets('搜索框样式与笔记 Tab 一致（填充式、无边框）', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    await openSearch(tester);
    final decoration = tester
        .widget<TextField>(find.byKey(const Key('sidebar-search')))
        .decoration!;
    expect(decoration.filled, isTrue);
    final border = decoration.border! as OutlineInputBorder;
    expect(border.borderSide.style, BorderStyle.none);
    expect(border.borderRadius, const BorderRadius.all(Radius.circular(10)));
    // 右侧依次是（有输入时的）清空按钮 + 搜索语法提示按钮。
    expect(
      find.descendant(
        of: find.byKey(const Key('sidebar-search')),
        matching: find.byKey(const Key('sidebar-search-syntax')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('sidebar-search')),
        matching: find.byIcon(Icons.close),
      ),
      findsNothing,
    );

    await search(tester, '#t-gamma');
    final clear = find.descendant(
      of: find.byKey(const Key('sidebar-search')),
      matching: find.byIcon(Icons.close),
    );
    expect(clear, findsOneWidget);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byKey(const Key('sidebar-search'))).controller!.text,
      isEmpty,
    );
    expect(find.widgetWithText(ExpansionTile, 'Alpha'), findsOneWidget);
  });

  testWidgets('搜索语法：图标按钮弹框，看完关闭', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    await openSearch(tester);
    await tester.tap(
      find.descendant(
        of: find.byKey(const Key('sidebar-search')),
        matching: find.byKey(const Key('sidebar-search-syntax')),
      ),
    );
    await tester.pumpAndSettle();

    final dialog = find.byKey(const Key('sidebar-search-syntax-dialog'));
    expect(dialog, findsOneWidget);
    expect(find.text('会话搜索语法'), findsOneWidget);
    expect(find.text('文本'), findsOneWidget);
    expect(find.text(r'$文本'), findsOneWidget);
    expect(find.text('#文本'), findsOneWidget);
    // 说明里带上刚做的继承规则。
    expect(find.textContaining('继承项目标签'), findsOneWidget);

    await tester.tap(find.byKey(const Key('sidebar-search-syntax-close')));
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
  });

  testWidgets('标签选中：无对钩，换成蓝色填充', (tester) async {
    final state = (await tester.runAsync(buildState))!;
    await pumpHome(tester, state);

    final chip = find.widgetWithText(FilterChip, 't-gamma');
    await tester.ensureVisible(chip);
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();

    final selected = tester.widget<FilterChip>(chip);
    expect(selected.selected, isTrue);
    expect(selected.showCheckmark, isFalse);
    expect(selected.selectedColor, TagFilterChip.selectedColor);
    expect(
      find.descendant(of: chip, matching: find.byIcon(Icons.check)),
      findsNothing,
    );
    // 仍然是有效的筛选（再点一次取消）。
    expect(find.widgetWithText(ExpansionTile, 'Alpha'), findsNothing);
    await tester.ensureVisible(chip);
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ExpansionTile, 'Alpha'), findsOneWidget);
  });
}
