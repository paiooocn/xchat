import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/workspace/task_attachments.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'package:xchat/models/session_message.dart';
import 'package:xchat/models/provider_config.dart';
import 'sidebar_tab_test.dart' show buildState;
import 'work_plan_fixture.dart';

void main() {
  final old = HttpOverrides.current;
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = old;

  test(
    'composer delivers only selected recipient immutable text and image, without project writes or coordinator exposure',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final tmp = await Directory.systemTemp.createTemp('xchat-uploads');
      addTearDown(() => tmp.delete(recursive: true));
      final project = await tmp.createTemp('project');
      final text = await File(
        '${tmp.path}/report.txt',
      ).writeAsString('资料甲+PRIVATE-CONTENT');
      final pic = await File('${tmp.path}/file.png').writeAsBytes(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQI12NgYGBgAAAABQABpfZFQAAAAABJRU5ErkJggg==',
        ),
      );
      final agent = app.agent;
      await agent.ready;
      final db = agent.store!;
      final a = await db.linkProject('甲', project.path);
      final b = await db.linkProject('乙', (await tmp.createTemp('other')).path);
      final owner = db.projects.firstWhere((p) => p.id == a);
      agent.select(owner);
      agent.stageFiles(
        [text.path, pic.path],
        projectId: a,
        version: owner.version,
      );
      agent.select(db.projects.firstWhere((p) => p.id == b));
      expect(agent.draftFiles, isEmpty);
      expect(
        () =>
            agent.stageFiles([text.path], projectId: a, version: owner.version),
        throwsStateError,
      );
      agent.select(owner);
      agent.stageFiles(
        [text.path, pic.path],
        projectId: a,
        version: owner.version,
      );
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var sawImage = false, sawText = false, globalCalls = 0, reads = 0;
      server.listen((req) async {
        final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
        final defs = (body['tools'] as List? ?? [])
            .map((t) => t['function'])
            .toList();
        final transcript = jsonEncode(body['messages']);
        expect(transcript, isNot(contains(tmp.path)));
        if (defs.any((d) => d['name'] == 'list_projects')) globalCalls++;
        sawImage |= transcript.contains('data:image/png;base64,');
        if (await answerPlan(req, body, [])) return;
        final read = defs
            .where((d) => d['name'] == 'read_task_attachment')
            .singleOrNull;
        final Map<String, dynamic> delta;
        if (read != null && reads++ == 0) {
          final id = read['parameters']['properties']['id']['enum'].single;
          delta = {
            'tool_calls': [
              {
                'index': 0,
                'id': 'read',
                'type': 'function',
                'function': {
                  'name': 'read_task_attachment',
                  'arguments': jsonEncode({'id': id}),
                },
              },
            ],
          };
        } else {
          sawText |= transcript.contains('PRIVATE-CONTENT');
          delta = {'content': '已经核对材料。'};
        }
        req.response.headers.contentType = ContentType('text', 'event-stream');
        req.response.add(
          utf8.encode(
            'data: ${jsonEncode({
              'choices': [
                {'index': 0, 'delta': delta, 'finish_reason': delta.containsKey('content') ? 'stop' : 'tool_calls'},
              ],
            })}\n\ndata: [DONE]\n\n',
          ),
        );
        await req.response.close();
      });
      app.config.providers.add(
        ProviderConfig(
          id: 'local',
          name: 'local',
          baseUrl: 'http://127.0.0.1:${server.port}/v1',
          models: ['m'],
          apiKey: 'test',
        ),
      );
      app.config.currentProviderId = 'local';
      app.config.currentModel = 'm';
      agent.draft.text = '根据附件作答';
      await agent.send();
      await text.writeAsString('外部修改');
      await pic.delete();
      for (
        var i = 0;
        i < 500 &&
            (agent.busy || db.tasks.isEmpty || db.tasks.any((t) => t.active));
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final task = db.tasks.single;
      expect(task.status, WorkStatus.completed, reason: db.timeline.toString());
      expect([sawText, sawImage, globalCalls], [true, true, 0]);
      expect(await project.list().isEmpty, isTrue);
      expect(
        (await db.read(
          db.global,
        )).messages.where((m) => m.role != MessageRole.system),
        isEmpty,
      );
      final restored = await AgentStore.open(app.paths);
      final refs = restored.attachmentsFor(restored.tasks.single);
      expect(refs.map((r) => r['name']), ['report.txt', 'file.png']);
      final file = (await restored.read(
        task.sessionId,
      )).messages.expand((m) => m.attachments).single;
      expect(file.path, isNot(contains('${tmp.path}/file.png')));
      expect(
        (await restored.resolveUserImages(await restored.read(task.sessionId), [
          file,
        ])).single.data,
        isNotEmpty,
      );
      final other = await restored.createTask(b, '无附件');
      final otherTask = restored.tasks.singleWhere((t) => t.id == other);
      expect(restored.attachmentsFor(otherTask), isEmpty);
      await expectLater(
        restored.resolveUserImages(await restored.read(otherTask.sessionId), [
          file,
        ]),
        throwsFormatException,
      );
      final child = await restored.child(task.id);
      await expectLater(
        restored.resolveUserImages(await restored.read(child), [file]),
        throwsFormatException,
      );
      final path = File(
        '${app.paths.agentsDir}/${restored.id}/uploads/${refs.first['id']}',
      );
      await path.writeAsBytes(List.filled(refs.first['bytes'] as int, 65));
      await expectLater(
        restored.uploads.readText(refs.first, 0, 100),
        throwsFormatException,
      );
    },
  );

  test(
    'source must be explicit and at current project version; mixed invalid selection stays unpublished',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final dir = await Directory.systemTemp.createTemp('upload-limits');
      addTearDown(() => dir.delete(recursive: true));
      final f = await File('${dir.path}/f.txt').writeAsString('资料');
      final binary = await File(
        '${dir.path}/bin.zip',
      ).writeAsBytes([0, 1, 2, 3]);
      final db = await AgentStore.open(app.paths);
      final pid = await db.linkProject('项目', dir.path);
      await expectLater(
        db.append('a', 'user', '订阅', attachmentPaths: [f.path]),
        throwsFormatException,
      );
      await expectLater(
        db.append(
          'a',
          'user',
          '资料',
          projectId: pid,
          attachmentProjectVersion: 0,
          attachmentPaths: [f.path],
        ),
        throwsFormatException,
      );
      await expectLater(
        db.append(
          'a',
          'user',
          '资料',
          projectId: pid,
          attachmentProjectVersion: 1,
          attachmentPaths: [f.path, binary.path],
        ),
        throwsFormatException,
      );
      final dirUploads = Directory('${app.paths.agentsDir}/${db.id}/uploads');
      expect(await dirUploads.list().isEmpty, true);
      expect(db.timeline, isEmpty);
      final id = await db.append(
        'a',
        'user',
        '资料',
        projectId: pid,
        attachmentProjectVersion: 1,
        attachmentPaths: [f.path],
      );
      expect(
        await db.append(
          'a',
          'user',
          '资料',
          projectId: pid,
          attachmentProjectVersion: 1,
          attachmentPaths: [f.path],
        ),
        id,
      );
      expect(await dirUploads.list().length, 1);
      final ref = TaskAttachments.refs(db.timeline.single).single;
      expect(jsonDecode(await db.uploads.readText(ref, 1, 1))['text'], '料');
      await expectLater(
        db.uploads.readText({...ref, 'id': '../other'}, 0, 1),
        throwsFormatException,
      );
    },
  );
}
