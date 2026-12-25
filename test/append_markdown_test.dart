import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/ui/widgets/project_markdown.dart';

void main() {
  testWidgets('追加菜单可取消，仅向选中的 Markdown 追加原文', (tester) async {
    final root = Directory.systemTemp.createTempSync('append_markdown');
    addTearDown(() => root.deleteSync(recursive: true));
    final dir = Directory('${root.path}/.saved')..createSync();
    final a = File('${dir.path}/a.md')..writeAsStringSync('A');
    final b = File('${dir.path}/b.md')..writeAsStringSync('B');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Center(child: AppendMarkdownButton(root.path, '**原文**'))),
    ));
    Future<void> openMenu() async {
      await tester.runAsync(() async {
        await tester.tap(find.byTooltip('追加'));
        for (var i = 0; i < 100 && find.text('b.md').evaluate().isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      expect(find.text('a.md'), findsOneWidget);
      expect(find.text('b.md'), findsOneWidget);
    }

    await openMenu();
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(b.readAsStringSync(), 'B');
    await openMenu();
    await tester.runAsync(() async {
      await tester.tap(find.text('b.md'));
      await tester.pump();
      for (var i = 0; i < 100 && !b.readAsStringSync().contains('原文'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(a.readAsStringSync(), 'A');
    expect(b.readAsStringSync(), 'B\n\n**原文**');
  });
}
