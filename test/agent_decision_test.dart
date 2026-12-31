import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/agent/workspace/decision_provider.dart';

class FakeDecision implements DecisionProvider {
  @override
  bool remote = true;
  int calls = 0;
  Future<Decision> Function()? reply;
  @override
  Future<Decision> choose(DecisionInput input) {
    calls++;
    return reply!();
  }
}

void main() {
  test(
    'deny outbound, wrong ownership, unknown capability and timeout',
    () async {
      final fake = FakeDecision();
      Future<Decision?> run({bool remote = true}) => decide(
        fake,
        (
          goal: '退款单列',
          projects: {'p': '财务'},
          tasks: {'t': '开支'},
          capabilities: {'read': '读取'},
        ),
        allowRemote: remote,
        taskProjects: {'t': 'p'},
        timeout: const Duration(milliseconds: 10),
      );
      expect(await run(remote: false), isNull);
      expect(fake.calls, 0);
      fake.reply = () => Completer<Decision>().future;
      expect(await run(), isNull);
      fake.remote = false;
      for (final tool in ['shell', 'read']) {
        fake.reply = () async => (
          project: 'p',
          task: 't',
          capabilities: {tool},
          confidence: 0.9,
          inputTokens: null,
        );
        expect((await run(remote: false))?.task, tool == 'read' ? 't' : null);
      }
      fake.reply = () async => (
        project: 'wrong',
        task: 't',
        capabilities: <String>{},
        confidence: 1.0,
        inputTokens: null,
      );
      expect(await run(), isNull);
    },
  );
}
