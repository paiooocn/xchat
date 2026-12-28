import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/core/shared_folder.dart';
import 'package:xchat/ui/pages/private_projects_page.dart';

void main() {
  testWidgets(
    'delete private file then recycled directory, keeping project XML',
    (tester) async {
      final root = Directory.systemTemp.createTempSync();
      addTearDown(() => root.deleteSync(recursive: true));
      SharedFolder.instance.root = root.path;
      final folder = Directory('${root.path}/projects/_rec_demo')
        ..createSync(recursive: true);
      final file = File('${folder.path}/a.txt')..createSync();
      final xml = File('${folder.parent.path}/demo.xml')..createSync();
      await tester.pumpWidget(const MaterialApp(home: PrivateProjectsPage()));
      Future<void> waitFor(String name) async {
        for (var i = 0; i < 100 && find.text(name).evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect(find.text(name), findsOneWidget);
      }

      Future<void> remove() async {
        await tester.tap(find.byTooltip('永久删除'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.text('永久删除'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await waitFor('目录为空');
      }

      await waitFor('_rec_demo');
      await tester.tap(find.text('_rec_demo'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await waitFor('a.txt');
      await remove();
      expect(file.existsSync(), isFalse);
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await remove();
      expect(folder.existsSync(), isFalse);
      expect(xml.existsSync(), isTrue);
    },
  );
}
