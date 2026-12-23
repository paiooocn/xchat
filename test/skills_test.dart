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
import 'package:xchat/data/xml/session_xml.dart';
import 'package:xchat/data/xml/template_xml.dart';
import 'package:xchat/llm/outbound_adapter.dart';
import 'package:xchat/models/catalog_index.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/session.dart';
import 'package:xchat/models/session_message.dart';
import 'package:xchat/models/session_template.dart';
import 'package:xchat/skills/skill_runtime.dart';
import 'package:xchat/skills/skill_store.dart';
import 'package:xchat/ui/pages/skills_page.dart';

const source = '''---
name: review
description: >
  审查
  代码
metadata:
  version: "1.0"
---
# 私有正文
---
正文结束''';

Session fresh() => Session(
  id: 's',
  sandbox: '/tmp',
  createdAt: DateTime(2025),
  updatedAt: DateTime(2025),
  skills: ['review'],
)..ensureSystem();

void main() {
  test('YAML, CRLF, body separators, invalid definitions', () {
    final skill = SkillDefinition.parse(source.replaceAll('\n', '\r\n'));
    expect(skill.metadata.description, '审查 代码');
    expect(skill.metadata.fields['metadata']['version'], '1.0');
    expect(skill.body, '# 私有正文\n---\n正文结束');
    for (final bad in [
      '',
      source.replaceFirst('review', '../escape'),
      '---\nname: a\n---\nx',
      source.split('#').first,
    ]) {
      expect(() => SkillDefinition.parse(bad), throwsFormatException);
    }
  });

  test('install, stable prompt, tool loading, resource permissions', () async {
    final root = await Directory.systemTemp.createTemp('xchat-skill-test');
    addTearDown(() => root.delete(recursive: true));
    final store = SkillStore('${root.path}/skills');
    final from = await Directory('${root.path}/from').create();
    await File('${from.path}/SKILL.md').writeAsString(source);
    await Directory('${from.path}/references').create();
    await File('${from.path}/references/a.md').writeAsString('资料');
    await store.importFolder(from.path);
    await expectLater(store.save(source), throwsFormatException);
    await store.save(source.replaceFirst('review', 'another'));
    final catalog = await store.scan(['review', 'missing', 'another']);
    expect(catalog.errors.keys, ['missing']);
    final note = skillNote(catalog.entries.values);
    expect(note, skillNote(catalog.entries.values.toList().reversed));
    expect(note, contains('审查 代码'));
    expect(note, isNot(contains('私有正文')));
    expect(skillNote([]), '');
    final tool = skillTool(store, {'review'});
    final body = await tool.call({'name': 'review'});
    expect(body, contains('私有正文'));
    expect(body, isNot(contains('description:')));
    expect(
      await tool.call({'name': 'review', 'resource': 'references/a.md'}),
      contains('资料'),
    );
    await expectLater(tool.call({'name': 'another'}), throwsFormatException);
    for (final path in [
      '../another/SKILL.md',
      '/etc/passwd',
      r'..\foo',
      'C:/tmp',
      'references/../SKILL.md',
    ]) {
      await expectLater(store.text('review', path), throwsFormatException);
    }
    if (!Platform.isWindows) {
      await Link('${store.root}/review/ref').create(from.path);
      await expectLater(
        store.text('review', 'ref/SKILL.md'),
        throwsFormatException,
      );
    }
    await store.save(source.replaceFirst('私有正文', '修改后'), editing: 'review');
    expect(await tool.call({'name': 'review'}), contains('修改后'));
  });

  test('XML, catalog, template round trip and old sessions', () {
    final session = fresh();
    Session roundtrip() =>
        SessionXml.decode(SessionXml.encode(session), filePath: '/tmp/s.xml');
    expect(roundtrip().skills, ['review']);
    expect(
      SessionIndexEntry.fromJson(
        SessionIndexEntry.fromSession(session).toJson(),
      ).toSession().skills,
      ['review'],
    );
    final template = SessionTemplate(id: 't', skills: ['review']);
    expect(TemplateXml.decode(TemplateXml.encode(template)).copyWith().skills, [
      'review',
    ]);
    session.skills.clear();
    expect(SessionXml.encode(session), isNot(contains('<skills>')));
    expect(roundtrip().skills, isEmpty);
  });

  test(
    'disabled tool body hidden only on outbound, call id preserved',
    () async {
      final session = fresh();
      session.messages.addAll([
        SessionMessage(role: MessageRole.user, content: r'$review'),
        SessionMessage(
          role: MessageRole.assistant,
          toolCalls: [
            ToolCallData(
              id: 'c',
              name: 'load_skill',
              arguments: '{"name":"review"}',
            ),
          ],
        ),
        SessionMessage(
          role: MessageRole.tool,
          toolCallId: 'c',
          toolName: 'load_skill',
          content: '指南正文',
        ),
      ]);
      final provider = ProviderConfig(id: 'test');
      final msgs = await buildChatMessages(
        session,
        provider: provider,
        systemNote: '技能目录',
      );
      expect(msgs.first.content, contains('技能目录'));
      expect(msgs.last.content, '指南正文');
      session.skills.clear();
      final filtered = await buildChatMessages(session, provider: provider);
      expect(filtered.last.content, isNot(contains('指南正文')));
      expect(filtered.last.toolCallId, 'c');
      expect(session.messages.last.content, '指南正文');
      expect(session.systemPrompt, isNot(contains('技能目录')));
    },
  );

  testWidgets(
    'cache warning only on real changes after conversation, cancel and accept',
    (tester) async {
      final session = fresh();
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final context = tester.element(find.byType(Scaffold));
      expect(await confirmSkillChange(context, session, []), isTrue);
      session.messages.add(
        SessionMessage(role: MessageRole.user, content: 'hi'),
      );
      expect(await confirmSkillChange(context, session, ['review']), isFalse);
      for (final yes in [false, true]) {
        final future = confirmSkillChange(context, session, ['another']);
        await tester.pumpAndSettle();
        expect(find.text('修改技能可能增加 Token 消耗'), findsOneWidget);
        expect(find.textContaining('首次发送消息前'), findsOneWidget);
        await tester.tap(find.text(yes ? '仍然修改' : '取消'));
        await tester.pumpAndSettle();
        expect(await future, yes);
        expect(session.skills, ['review']);
      }
    },
  );

  testWidgets('窄屏技能选择、搜索与应用', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late AppState app;
    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final tmp = Directory.systemTemp.createTempSync('xchat_wizard');
      addTearDown(() => tmp.delete(recursive: true));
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

      app = state;
      await SkillStore(paths.skillsDir).save(source);
    });
    List<String>? result;
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: app,
        child: MaterialApp(
          home: Scaffold(
            body: SkillPickerTile(
              selected: const [],
              limit: () => 1,
              onChanged: (value) => result = value,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(SkillPickerTile));
    await tester.pump();
    for (var i = 0; i < 100 && find.text('review').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(find.text('review'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pump();
    expect(find.text('review'), findsNothing);
    await tester.enterText(find.byType(TextField), '审查');
    await tester.pump();
    await tester.tap(find.text('review'));
    await tester.pump();
    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();
    expect(result, ['review']);
  });
}
