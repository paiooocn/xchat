import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/skills/skill_install.dart';
import 'package:xchat/skills/skill_store.dart';

void main() {
  test('commands and prompts', () {
    for (final text in [
      'npx skills add zenstory-ai/oh-story -y -g',
      '请帮我安装 zenstory-ai/oh-story 的技能',
      'https://github.com/zenstory-ai/oh-story/',
    ]) {
      expect(skillRepository(text), 'zenstory-ai/oh-story');
    }
    expect(skillRepository('帮我写一个周报技能'), isNull);
    expect(
      () => skillRepository('npx skills add foo/bar && echo bad'),
      throwsFormatException,
    );
  });
  test('install selected skill with resources', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final archive = Archive();
    for (final id in ['first', 'second']) {
      archive.addFile(
        ArchiveFile.string(
          'repo/skills/$id/SKILL.md',
          '---\nname: $id\ndescription: test\n---\nDo it',
        ),
      );
      archive.addFile(ArchiveFile.string('repo/skills/$id/docs/info.txt', id));
    }
    final items = await inspectSkills(
      ZipEncoder().encodeBytes(archive),
      '${dir.path}/repo',
    );
    expect(items.length, 2);
    final store = SkillStore('${dir.path}/library');
    await store.save(items.first.source, from: items.first.folder);
    await expectLater(store.save(items.first.source), throwsFormatException);
    expect(await store.text('first', 'docs/info.txt'), 'first');
    expect((await store.scan()).entries.containsKey('second'), false);
  });
}
