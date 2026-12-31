import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/workspace/context_manager.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/session_message.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  final http = HttpOverrides.current;
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = http;
  test(
    'reply is published before summary and next send uses new coordinator',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final a = app.agent;
      await a.ready;
      final db = a.store!;
      final before = db.global;
      app.config.providers.add(
        ProviderConfig(
          id: 'local',
          name: 'local',
          baseUrl: 'http://127.0.0.1:${server.port}/v1',
          apiKey: 'test',
          models: ['m1'],
        ),
      );
      app.config.currentProviderId = 'local';
      app.config.currentModel = 'm1';
      final requests = <String>[];
      final counts = <int>[];
      server.listen((request) async {
        requests.add(await utf8.decoder.bind(request).join());
        counts.add(db.timeline.length);
        final i = requests.length;
        final response = request.response;
        response.headers.set('content-type', 'text/event-stream');
        void chunk(Map event) =>
            response.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));
        chunk({
          'choices': [
            {
              'index': 0,
              'delta': {
                'role': 'assistant',
                'content': i == 2 ? '保留待办' : '回复$i',
              },
              'finish_reason': null,
            },
          ],
        });
        final n = i == 1 ? 262144 : 30;
        chunk({
          'choices': [
            {'index': 0, 'delta': {}, 'finish_reason': 'stop'},
          ],
          'usage': {
            'prompt_tokens': n,
            'completion_tokens': 1,
            'total_tokens': n + 1,
          },
        });
        response.write('data: [DONE]\n\n');
        await response.close();
      });
      Future<void> send(String message) async {
        a.draft.text = message;
        await a.send();
        for (var i = 0; i < 300 && a.busy; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(a.busy, isFalse);
      }

      await send('第一条消息');
      expect(counts, [1, 2], reason: db.timeline.map((e) => e['text']).join());
      expect(db.global, isNot(before));
      final next = db.global;
      await send('第二条消息');
      expect(counts, [1, 2, 3]);
      expect(requests.last, contains('保留待办'));
      expect(db.timeline.map((e) => e['coordinatorId']), [
        before,
        before,
        next,
        next,
      ]);
      expect(db.timeline.map((e) => e['text']), [
        '第一条消息',
        '回复1',
        '第二条消息',
        '回复3',
      ]);
    },
  );
  test(
    'coordinator switches at exactly 256K, after reply only, and once on a new day',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final db = await AgentStore.open(app.paths);
      final p = await db.linkProject('项目', app.paths.projectsDir);
      await db.createTask(p, '独立任务');
      final worker = db.tasks.single.sessionId;
      final old = await db.read(db.global);
      old.systemPrompt = '统筹';
      old.messages.add(
        SessionMessage(role: MessageRole.user, content: '前一个要求'),
      );
      final provider = ProviderConfig(id: 'test');
      var calls = 0;
      final manager = ContextManager(
        db,
        summarize: (s) async {
          calls++;
          await db.append('queued-$calls', 'user', '排队请求');
          return '交接$calls';
        },
      );
      old.contextTokens = 256 * 1024;
      await db.write(old);
      expect(
        (await manager.coordinator(provider, 'm', afterReply: true)).id,
        old.id,
      );
      old.messages.add(
        SessionMessage(role: MessageRole.assistant, content: '已答复'),
      );
      old.contextTokens = 256 * 1024 - 1;
      await db.write(old);
      expect(
        (await manager.coordinator(provider, 'm', afterReply: true)).id,
        old.id,
      );
      old.contextTokens = 256 * 1024;
      await db.write(old);
      final next = await manager.coordinator(provider, 'm', afterReply: true);
      expect(next.id, isNot(old.id));
      expect(next.messages.last.content, contains('交接1'));
      expect((await db.read(old.id)).messages.last.content, '已答复');
      final tomorrow = DateTime.now().add(const Duration(days: 1));
      next.messages.addAll([
        SessionMessage(role: MessageRole.user, content: '继续'),
        SessionMessage(role: MessageRole.assistant, content: '进度'),
      ]);
      await db.write(next);
      expect(
        (await manager.coordinator(
          provider,
          'm',
          now: tomorrow,
          afterReply: true,
        )).id,
        next.id,
      );
      final day = await manager.coordinator(provider, 'm', now: tomorrow);
      expect(day.id, isNot(next.id));
      expect(
        (await manager.coordinator(provider, 'm', now: tomorrow)).id,
        day.id,
      );
      expect(calls, 2);
      final restored = await AgentStore.open(app.paths);
      expect(restored.global, day.id);
      expect(restored.tasks.single.sessionId, worker);
      expect(restored.timeline.map((e) => e['delivery']), [
        'pending',
        'pending',
      ]);
    },
  );
  test(
    'legacy timeline migrates by local day with cross-day references intact',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      final db = await AgentStore.open(app.paths);
      final state = File(db.statePath);
      final manifest = jsonDecode(await state.readAsString());
      final legacy = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
      manifest.remove('timelineDays');
      manifest['timeline'] = [
        {
          'id': legacy,
          'schemaVersion': 1,
          'seq': 1,
          'source': 'legacy',
          'author': 'user',
          'delivery': 'pending',
          'text': '旧消息',
          'createdAt': DateTime(2022, 1, 1, 23).toUtc().toIso8601String(),
        },
      ];
      await state.writeAsString(jsonEncode(manifest));
      final loaded = await AgentStore.open(app.paths);
      await loaded.claim(legacy);
      await loaded.append(
        'reply',
        'assistant',
        '答复',
        replyTo: legacy,
        createdAt: DateTime(2022, 1, 2, 1),
      );
      final disk = jsonDecode(await state.readAsString());
      expect(disk.containsKey('timeline'), false);
      expect(
        disk['timelineDays'].keys,
        unorderedEquals(['2022-01-01', '2022-01-02']),
      );
      final reopened = await AgentStore.open(app.paths);
      expect(reopened.timeline.first['delivery'], 'done');
      expect(reopened.timeline.last['replyTo'], legacy);
    },
  );
}
