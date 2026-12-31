import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/models/decision_config.dart';
import 'package:xchat/models/expertise.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/state/agent_conversation.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  test(
    'focused project without tasks sends no catalog or planning request',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var calls = 0;
      server.listen((req) async {
        calls++;
        final text = await utf8.decoder.bind(req).join();
        final questions = jsonDecode(text)['questions'] as Map;
        expect(questions.containsKey('project'), false);
        expect(questions.containsKey('task'), false);
        expect(text, isNot(contains('保密项目名')));
        expect(text, isNot(contains('保密专长正文')));
        final answers = {
          for (final e in questions.entries)
            e.key: {
              'type': 'noul',
              'noul':
                  (e.value['instructions'].toString().contains('叙事') ||
                      e.value['instructions'].toString().contains('新建 .md'))
                  ? .98
                  : .01,
            },
        };
        req.response.write(
          jsonEncode({'model': 'decision-model', 'answers': answers}),
        );
        await req.response.close();
      });
      app.expertises = [
        const Expertise(
          id: 'writer',
          name: '文学',
          description: '长篇叙事',
          prompt: '保密专长正文',
        ),
      ];
      app.config.providers.add(
        ProviderConfig(
          id: 'decision',
          name: 'test',
          apiKey: 'demo',
          baseUrl: 'http://127.0.0.1:${server.port}',
        ),
      );
      app.config.decision = const DecisionConfig(
        enabled: true,
        providerId: 'decision',
        focused: true,
      );
      final a = AgentConversation(app, respond: (_) async => 'ok');
      addTearDown(a.dispose);
      await a.ready;
      final db = a.store!;
      final project = await db.linkProject('保密项目名', app.paths.projectsDir);
      a.select(db.projects.single);
      a.draft.text = '写小说并保存为 第一章.md';
      await a.send();
      while (a.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final entry = db.timeline.first;
      expect(calls, 0);
      expect(entry['projectId'], project);
      expect(entry['capabilities'], isEmpty);
    },
  );
  test(
    'live config, scoped HTTP request, local fast paths, failure fallback and usage',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var calls = 0;
      server.listen((req) async {
        calls++;
        final text = await utf8.decoder.bind(req).join();
        final body = jsonDecode(text);
        expect(req.uri.path, '/compatible-mode/v1/systemone');
        expect(req.headers.value('authorization'), 'Bearer demo');
        expect(body['questions']['project']['criteria']['c0'], '开发');
        expect(body['questions'].containsKey('need0'), false);
        expect(text, isNot(contains('sessions/')));
        if (calls == 2) {
          req.response.statusCode = 503;
        } else {
          req.response.write(
            jsonEncode({
              'model': 'decision-model',
              'answers': {
                'project': {
                  'type': 'choice',
                  'choice': 'c0',
                  'confidence': calls == 3 ? 0.4 : 0.95,
                },
                if (calls == 4)
                  'task': {'type': 'choice', 'choice': 'c0', 'confidence': .98},
                'need0': {'type': 'noul', 'noul': .98},
              },
              'usage': {'input_tokens': 33},
            }),
          );
        }
        await req.response.close();
      });
      final app = await buildState();
      app.config.providers.add(
        ProviderConfig(
          id: 'decision',
          name: 'test',
          apiKey: 'demo',
          baseUrl: 'http://127.0.0.1:${server.port}',
        ),
      );
      final agent = AgentConversation(app, respond: (_) async => 'ok');
      await agent.ready;
      final db = agent.store!;
      final p = await db.linkProject('开发', app.paths.sessionsDir);
      await db.linkProject('财务', app.paths.projectsDir);
      Future<Map> send(String text) async {
        agent.draft.text = text;
        await agent.send();
        for (var i = 0; i < 500 && agent.busy; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(agent.busy, false);
        return db.timeline.where((e) => e['author'] == 'user').last;
      }

      await send('分析代码');
      app.config.decision = const DecisionConfig(
        enabled: true,
        providerId: 'decision',
      );
      await app.saveConfig();
      expect((await app.configRepository.load()).decision.enabled, true);
      await send('你好 api_key=secret');
      await send('检索文档 api_key=abcdef');
      await send('分析开发代码');
      agent.select(db.projects.first);
      await send('分析代码');
      agent.select(null);
      expect(calls, 0);
      final routed = await send('分析代码');
      expect(routed['projectId'], p, reason: db.timeline.last.toString());
      expect(routed['capabilities'], isEmpty);
      expect(routed['decisionInputTokens'], 33);
      for (var i = 0; i < 2; i++) {
        expect((await send('分析代码'))['projectId'], isNull);
        expect(db.timeline.last['text'], contains('选择具体目录'));
      }
      expect(app.decisionUsage['requests'], 3);
      expect(app.decisionUsage['fallback'], 2);
      expect(app.decisionUsage['tokens'], 66);
      expect(app.decisionUsage['unknown'], 1);
      final task = await db.createTask(p, '排查刷新问题');
      final continuation = await send('接着刚才的那个任务');
      expect(continuation['suggestedTaskId'], task);
      expect(db.pendingFor(task), isEmpty);
      await app.removeProvider('decision');
      expect(app.config.decision.enabled, false);
      await send('分析代码');
      expect(calls, 4);
      agent.dispose();
    },
  );
}
