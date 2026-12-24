import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/skills/skill_store.dart';
import 'package:xchat/skills/skill_runtime.dart';
import 'package:xchat/skills/skill_zip.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SkillStore store;
  setUp(() {
    store = SkillStore(Directory.systemTemp.createTempSync('builtin-').path);
  });
  tearDown(() => Directory(store.root).deleteSync(recursive: true));
  test('built-ins are bundled, read-only and session scoped', () async {
    final catalog = await store.scan();
    expect(catalog.errors, isEmpty);
    expect(
      catalog.entries.keys,
      unorderedEquals([
        'deep-research',
        'handoff',
        'task-planner',
        'html-visualization',
        'skill-creator',
      ]),
    );
    for (final meta in catalog.entries.values) {
      expect(meta.source, SkillSource.builtIn);
      final id = meta.name;
      final source = await store.text(id);
      expect(
        await skillTool(store, {id}).call({'name': id}),
        contains((await store.read(id)).body),
      );
      await expectLater(store.save(source), throwsFormatException);
      await expectLater(store.save(source, editing: id), throwsFormatException);
      await expectLater(store.text(id, '../SKILL.md'), throwsFormatException);
    }
    expect(Directory(store.root).listSync(), isEmpty);
    expect((await store.scan(['handoff'])).entries.keys, ['handoff']);
    await expectLater(
      skillTool(store, {'handoff'}).call({'name': 'task-planner'}),
      throwsFormatException,
    );
    final zip = ZipDecoder().decodeBytes(await store.exportZip('handoff'));
    expect(zip.single.name, 'handoff/SKILL.md');
  });
  test('existing user skill shadows bundled skill even when invalid', () async {
    final dir = await store.folder('handoff')
      ..createSync();
    final file = File('${dir.path}/SKILL.md');
    await file.writeAsString('invalid');
    expect((await store.scan()).errors, contains('handoff'));
    final source = '---\nname: handoff\ndescription: custom\n---\nmy body';
    await store.save(source, editing: 'handoff');
    expect((await store.read('handoff')).metadata.source, SkillSource.user);
    expect(await store.text('handoff'), source);
  });
}
