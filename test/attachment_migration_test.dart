import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/data/index_repository.dart';
import 'package:xchat/data/session_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppPaths paths;
  late SessionRepository repo;
  late String sandbox;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('xchat-repair');
    paths = await AppPaths.init(overrideRoot: root.path);
    repo = SessionRepository(paths, IndexRepository(paths));
    sandbox = p.join(root.path, 'work');
    Directory(p.join(sandbox, 'attachments')).createSync(recursive: true);
  });
  tearDown(() => root.deleteSync(recursive: true));

  File write(String path, String body) {
    final file = File(p.join(sandbox, path));
    file.parent.createSync(recursive: true);
    return file..writeAsStringSync(body);
  }

  const pdf =
      '<attachment kind="image" mime="image/png" name="项目 &amp; 需求.pdf">attachments/hpfcicmtyy778-1.pdf</attachment>';
  File session(String id, String nodes) => File(paths.sessionFile(id))
    ..writeAsStringSync(
      '''<chat sandbox="$sandbox"><meta><id>$id</id><updated_at>2025-01-01T00:00:00Z</updated_at></meta>
<custom value="keep"/><user id="m">$nodes<content><![CDATA[hello <world>]]></content></user></chat>''',
    );

  test(
    'open repairs XML, checks shared references, deduplicates and skips repeat writes',
    () async {
      final source = write('attachments/hpfcicmtyy778-1.pdf', 'pdf bytes');
      final unrelated = write('externals/项目 & 需求.pdf', 'different');
      final a = session(
        'a',
        '<attachments>$pdf$pdf<attachment name="a.png">attachments/a.png</attachment></attachments>',
      );
      final b = session('b', '<attachments>$pdf</attachments>');
      final before = a.readAsStringSync();
      await repo.read('a');
      expect(a.readAsStringSync(), before);
      final restored = await repo.open('a');
      expect(restored.updatedAt, DateTime.utc(2025));
      final target = File(p.join(sandbox, 'externals', '项目 & 需求 (1).pdf'));
      expect(target.readAsStringSync(), 'pdf bytes');
      expect(unrelated.readAsStringSync(), 'different');
      expect(source.existsSync(), isTrue);
      final xml = a.readAsStringSync();
      expect(xml, contains('<custom value="keep"'));
      expect(xml, contains('<![CDATA[hello <world>]]>'));
      expect(xml, contains('<files>'));
      expect(xml.split('<file '), hasLength(3));
      expect(xml.split('<attachment '), hasLength(2));
      expect(xml, isNot(contains('hpfcicmtyy778')));
      expect(b.readAsStringSync(), contains('hpfcicmtyy778'));
      a.setLastModifiedSync(DateTime.utc(2020));
      await repo.open('a');
      expect(a.lastModifiedSync().toUtc(), DateTime.utc(2020));
      await repo.open('b');
      expect(source.existsSync(), isFalse);
      expect(target.parent.listSync(), hasLength(2));
    },
  );

  test(
    'extracted text, missing files, and prior path-only conversion',
    () async {
      write('attachments/msg-1.txt', 'original text');
      final xml = session(
        's',
        '''<files><file name="../报告.docx">attachments/msg-1.txt</file></files>
<attachments><attachment kind="file">attachments/missing.pdf</attachment></attachments>''',
      );
      await repo.open('s');
      expect(
        File(p.join(sandbox, 'externals', '报告.docx.txt')).readAsStringSync(),
        'original text',
      );
      expect(xml.readAsStringSync(), contains('attachments/missing.pdf'));
      expect(xml.readAsStringSync(), isNot(contains('<attachments>')));
      write('attachments/missing.pdf', 'found');
      await repo.open('s');
      expect(
        File(p.join(sandbox, 'externals', 'missing.pdf')).readAsStringSync(),
        'found',
      );
    },
  );

  test(
    'keeps sources when scan fails or a tool message contains the old path',
    () async {
      final source = write('attachments/hpfcicmtyy778-1.pdf', 'pdf bytes');
      session('a', '<attachments>$pdf</attachments>');
      session('other', '<tool>attachments/hpfcicmtyy778-1.pdf</tool>');
      await repo.open('a');
      expect(source.existsSync(), isTrue);
      session('other', '').writeAsStringSync('<invalid');
      session('b', '<attachments>$pdf</attachments>');
      await repo.open('b');
      expect(source.existsSync(), isTrue);
    },
  );

  test(
    'failed copy leaves a recoverable reference for the next open',
    () async {
      final source = write('attachments/hpfcicmtyy778-1.pdf', 'pdf bytes');
      final block = write('externals', 'blocked');
      final xml = session('a', '<attachments>$pdf</attachments>');
      await repo.open('a');
      expect(source.existsSync(), isTrue);
      expect(
        xml.readAsStringSync(),
        contains('attachments/hpfcicmtyy778-1.pdf'),
      );
      block.deleteSync();
      await repo.open('a');
      expect(xml.readAsStringSync(), contains('externals'));
      expect(source.existsSync(), isFalse);
    },
  );
  test(
    'does not follow redirected import directories or source links',
    () async {
      final outside = Directory(p.join(root.path, 'outside'))..createSync();
      final source = write('attachments/hpfcicmtyy778-1.pdf', 'pdf bytes');
      final redirect = Link(p.join(sandbox, 'externals'))
        ..createSync(outside.path);
      final xml = session('a', '<attachments>$pdf</attachments>');
      await repo.open('a');
      expect(source.existsSync(), isTrue);
      expect(outside.listSync(), isEmpty);
      redirect.deleteSync();
      final moved = source.renameSync(p.join(outside.path, 'original.pdf'));
      Link(source.path).createSync(moved.path);
      await repo.open('a');
      expect(
        xml.readAsStringSync(),
        contains('attachments/hpfcicmtyy778-1.pdf'),
      );
      expect(moved.readAsStringSync(), 'pdf bytes');
    },
    skip: Platform.isWindows,
  );
}
