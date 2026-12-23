import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/skills/skill_store.dart';
import 'package:xchat/skills/skill_zip.dart';
import 'package:xchat/ui/widgets/input_area.dart';
import 'package:xchat/ui/widgets/skill_suggestions.dart';
import 'helpers/test_theme.dart';

String source(String name) =>
    '---\nname: $name\ndescription: 用途 $name\n---\n\n操作指南';
Uint8List zip(List<String> names) {
  final contents = Archive();
  for (final n in names) {
    contents.add(ArchiveFile.string(n, source('review')));
  }
  return ZipEncoder().encodeBytes(contents);
}

void main() {
  late Directory tmp;
  late SkillStore store;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('xchat-v2-');
    store = SkillStore('${tmp.path}/skills');
  });
  tearDown(() => tmp.deleteSync(recursive: true));
  test('ZIP roundtrip including nested binary and empty directory', () async {
    await store.save(source('review'));
    final dir = await store.folder('review');
    await Directory('${dir.path}/assets/empty').create(recursive: true);
    await File('${dir.path}/assets/示例.bin').writeAsBytes([0, 255, 7]);
    final bytes = await store.exportZip('review');
    final dest = SkillStore('${tmp.path}/dest');
    expect(await dest.importZip(bytes), 'review');
    expect(await dest.text('review'), source('review'));
    expect(await File('${dest.root}/review/assets/示例.bin').readAsBytes(), [
      0,
      255,
      7,
    ]);
    expect(
      await Directory('${dest.root}/review/assets/empty').exists(),
      isTrue,
    );
    await expectLater(dest.importZip(bytes), throwsFormatException);
  });
  test(
    'accept root SKILL.md and reject unsafe, invalid and ambiguous archives',
    () async {
      for (final names in [
        ['SKILL.md', '../out'],
        ['SKILL.md', '/out'],
        ['SKILL.md', r'..\out'],
        ['a/SKILL.md', 'b/SKILL.md'],
        ['a/SKILL.md', 'other.txt'],
        ['missing'],
        ['SKILL.md', 'x', 'X'],
        ['SKILL.md', for (var i = 0; i < 1024; i++) 'a$i'],
      ]) {
        await expectLater(
          store.importZip(zip(names)),
          throwsA(anything),
          reason: names.first,
        );
        expect(Directory(store.root).listSync(), isEmpty);
      }
      expect(await store.importZip(zip(['SKILL.md'])), 'review');
    },
  );
  test(
    'ignore escaped references, variables, double dollars and incomplete mentions',
    () {
      expect(
        mentionedSkills(
          r'使用$review $git-commit $foo_bar abc$code \$skip $$ignore $',
        ),
        {'review', 'git-commit'},
      );
    },
  );

  testWidgets(
    'dollar completion filters, navigates, escapes, taps and preserves text',
    (tester) async {
      await tester.runAsync(() async {
        for (final id in ['review', 'read', 'hidden']) {
          await store.save(source(id));
        }
      });
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final sent = <String>[];
      final picked = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: testTheme(),
          home: Scaffold(
            body: InputArea(
              running: false,
              skillsRoot: store.root,
              enabledSkills: const ['review', 'read'],
              onSkillPicked: picked.add,
              onStop: () {},
              onSend: (text, _) async {
                sent.add(text);
                return true;
              },
            ),
          ),
        ),
      );
      final field = find.byType(TextField);
      final controller = tester.widget<TextField>(field).controller!;
      Future<void> waitForMatches() async {
        for (
          var i = 0;
          i < 100 && find.text('用途 review').evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(find.text('用途 review'), findsOneWidget);
      }

      await tester.enterText(field, r'请用 $');
      await waitForMatches();
      expect(find.text('用途 hidden'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(sent, isEmpty);
      expect(controller.text, r'请用 $review ');
      expect(picked, ['review']);
      await tester.enterText(field, r'$rev');
      await waitForMatches();
      expect(find.text('用途 read'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.text('用途 review'), findsNothing);
      controller.value = const TextEditingValue(
        text: r'请 $rev 后续',
        selection: TextSelection.collapsed(offset: 6),
      );
      await waitForMatches();
      await tester.tap(find.text('用途 review'));
      await tester.pump();
      expect(controller.text, r'请 $review 后续');
      expect(controller.selection.extentOffset, 10);
      await tester.enterText(field, r'$re');
      await waitForMatches();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(controller.text, r'$read ');
      await tester.enterText(field, r'$review 后续');
      await tester.pump();
      expect(find.text('用途 review'), findsNothing);
    },
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.linux,
      TargetPlatform.android,
    }),
  );
}
