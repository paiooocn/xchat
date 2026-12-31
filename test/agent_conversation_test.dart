import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/state/agent_conversation.dart';
import 'package:xchat/data/agent_store.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'busy sends retain order, failed request does not block following message',
    () async {
      final app = await buildState();
      final gate = Completer<void>();
      final calls = <String>[];
      final agent = AgentConversation(
        app,
        respond: (entry) async {
          final text = entry['text'] as String;
          calls.add(text);
          await gate.future;
          if (text == '2') throw StateError('模拟失败');
          return '答$text';
        },
      );
      await agent.ready;
      for (final text in ['1', '2', '3']) {
        agent.draft.text = text;
        await agent.send();
      }
      expect(calls, ['1']);
      gate.complete();
      while (agent.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(calls, ['1', '2', '3']);
      final db = await AgentStore.open(app.paths);
      expect(db.timeline.map((e) => e['delivery']), [
        'done',
        'failed',
        'done',
        'done',
        'done',
        'done',
      ]);
      expect(db.timeline.last['text'], '答3');
      agent.dispose();
    },
  );
  test('restart never replays claimed input', () async {
    final app = await buildState();
    final store = await AgentStore.open(app.paths);
    await store.claim(await store.append('input', 'user', '不要重放'));
    final a = AgentConversation(app, respond: (_) async => fail('replay'));
    await a.ready;
    while (a.busy) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(a.store!.timeline.last['text'], contains('中断'));
    a.dispose();
  });
}
