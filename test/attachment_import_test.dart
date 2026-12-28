import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:llm_api/llm_api.dart' as llm;
import 'package:path/path.dart' as p;
import 'package:xchat/data/attachment_intake.dart';
import 'package:xchat/data/attachment_store.dart';
import 'package:xchat/data/xml/session_xml.dart';
import 'package:xchat/llm/outbound_adapter.dart';
import 'package:xchat/models/message_attachment.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/session.dart';
import 'package:xchat/models/session_message.dart';
import 'package:xchat/models/session_params.dart';

void main() {
  late Directory tmp;
  late String sandbox;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('xchat-import');
    sandbox = (Directory(p.join(tmp.path, 'work'))..createSync()).path;
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  String write(String name, [String body = 'private text']) {
    final file = File(p.join(tmp.path, name));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(body);
    return file.path;
  }

  Future<List<MessageAttachment>> stage(List<String> files) async {
    final intake = await collectAttachments(
      files,
      maxImageBytes: 0,
      maxFileBytes: 0,
    );
    expect(intake.note, isNull);
    return storeAttachments(
      intake.staged,
      sandbox: sandbox,
      messageId: 'm',
      maxImageBytes: 0,
      maxFileBytes: 0,
    );
  }

  String encode(List<MessageAttachment> files) => SessionXml.encode(
    Session(
      id: 's',
      sandbox: sandbox,
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
      params: SessionParams(),
      messages: [
        SessionMessage(
          role: MessageRole.user,
          id: 'm',
          content: 'read',
          attachments: files,
        ),
      ],
    ),
  );

  Session decode(String xml) =>
      SessionXml.decode(xml, filePath: p.join(sandbox, 's.xml'));
  Future<List<llm.ContentPart>> parts(Session session) async {
    final messages = await buildChatMessages(
      session,
      provider: ProviderConfig(id: 'p', baseUrl: 'https://example.com'),
    );
    return messages.last.parts!;
  }

  test(
    'imports originals, separates XML and sends only paths plus images',
    () async {
      final files = await stage([
        write('shot.png'),
        write('需求 & 说明.docx'),
        write('notes.txt'),
        write('work/src/main.dart'),
        write('work/local.jpg'),
      ]);
      expect(files, hasLength(5));
      expect(files[3].path, p.join(sandbox, 'src', 'main.dart'));
      expect(files[4].path, p.join(sandbox, 'local.jpg'));
      expect(Directory(p.join(sandbox, 'attachments')).listSync().length, 1);
      expect(Directory(p.join(sandbox, 'externals')).listSync().length, 2);
      expect(File(files[1].path!).readAsStringSync(), 'private text');
      final xml = encode(files);
      expect(xml, contains('<files>'));
      expect(xml, contains('externals${p.separator}需求 &amp; 说明.docx'));
      expect(xml, isNot(contains('kind="file"')));
      expect(xml.split('<attachment '), hasLength(3));
      final restored = decode(xml);
      final result = await parts(restored);
      expect(result.whereType<llm.ImagePart>(), hasLength(2));
      expect(result.whereType<llm.TextPart>().map((part) => part.text), [
        '[文件路径] ${p.join("externals", "需求 & 说明.docx")}',
        '[文件路径] ${p.join("externals", "notes.txt")}',
        '[文件路径] ${p.join("src", "main.dart")}',
        'read',
      ]);
    },
  );

  test(
    'concurrent imports preserve existing copies and number before extension',
    () async {
      final original = write('work/externals/report.pdf', 'edited');
      final copies = await Future.wait([
        stage([write('a/report.pdf', 'a')]),
        stage([write('b/report.pdf', 'b')]),
      ]);
      expect(File(original).readAsStringSync(), 'edited');
      expect(
        copies.map((c) => c.single.name),
        unorderedEquals(['report (1).pdf', 'report (2).pdf']),
      );
      expect(
        copies.map((c) => File(c.single.path!).readAsStringSync()),
        unorderedEquals(['a', 'b']),
      );
    },
  );

  test(
    'legacy mixed XML keeps paths without inlining or moving old files',
    () async {
      write('work/attachments/old.txt');
      final old = encode([]).replaceFirst('</user>', '''
      <attachments>
        <attachment kind="text" mime="text/plain">attachments/old.txt</attachment>
        <attachment kind="file">attachments/old.pdf</attachment>
        <attachment kind="image" mime="application/octet-stream">attachments/bad.pdf</attachment>
        <attachment>attachments/old.png</attachment>
      </attachments></user>''');
      final restored = decode(old);
      final entries = restored.messages.last.attachments;
      expect(entries.map((e) => e.kind), [
        AttachmentKind.file,
        AttachmentKind.file,
        AttachmentKind.file,
        AttachmentKind.image,
      ]);
      final result = await parts(restored);
      expect(
        (result.first as llm.TextPart).text,
        '[文件路径] ${p.join("attachments", "old.txt")}',
      );
      final saved = SessionXml.encode(restored);
      expect(saved.split('<file '), hasLength(4));
      expect(saved.split('<attachment '), hasLength(2));
      expect(
        decode(saved).messages.last.attachments.map((e) => e.path),
        unorderedEquals(entries.map((e) => e.path)),
      );
    },
  );
}
