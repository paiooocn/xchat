import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:xchat/state/app_state.dart';
import 'package:xchat/ui/pages/home_page.dart';
import 'package:xchat/ui/theme/app_theme.dart';
import 'sidebar_search_test.dart' show buildState;

void main() {
  for (final theme in [AppTheme.light(), AppTheme.dark()]) {
    testWidgets('桌面 ${theme.brightness}：折叠、搜索、切换工作区与草稿保留', (tester) async {
      tester.view.physicalSize = const Size(960, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final state = (await tester.runAsync(buildState))!;
      await tester.pumpWidget(
        ChangeNotifierProvider<AppState>.value(
          value: state,
          child: MaterialApp(
            theme: theme.copyWith(
              platform: TargetPlatform.linux,
              splashFactory: InkRipple.splashFactory,
            ),
            home: const HomePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FilterChip), findsWidgets);
      expect(find.byKey(const Key('sidebar-search')), findsNothing);
      await tester.tap(find.byTooltip('收起侧边栏'));
      await tester.pumpAndSettle();
      expect(find.text('全局会话'), findsNothing);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('全局会话'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byKey(const Key('sidebar-search'))).focusNode!.hasFocus,
        isTrue,
      );
      final draft = find.descendant(
        of: find.byKey(const Key('welcome-input')),
        matching: find.byType(TextField),
      );
      await tester.enterText(draft, '还没发送的草稿');
      await tester.tap(find.text('笔记'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('会话'));
      await tester.pumpAndSettle();
      expect(find.text('还没发送的草稿'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
