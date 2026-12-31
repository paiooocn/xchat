import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:xchat/state/app_state.dart';
import 'package:xchat/ui/pages/settings_page.dart';

import 'sidebar_tab_test.dart' show buildState, pumpUntilFound;

void main() {
  testWidgets('设置 → 智能体 → 系统提示词 loads the packaged role templates', (t) async {
    final state = (await t.runAsync(buildState))!;
    final directory = Directory(state.paths.root);
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });
    await t.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: state,
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    final tile = find.widgetWithText(ListTile, '系统提示词');
    await t.scrollUntilVisible(
      tile,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(tile);
    await t.pump(const Duration(milliseconds: 500));
    // Current configuration is loaded from a clean temporary data root through
    // the same asset bundle and navigation path as the desktop app.
    expect(
      await pumpUntilFound(t, find.byKey(const ValueKey('module:global'))),
      isTrue,
    );
    await t.tap(find.byKey(const ValueKey('module:global')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('你是全局协调助手'), findsWidgets);
    expect(find.text('当前生效内容（已保存）'), findsOneWidget);
  });
}
