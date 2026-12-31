// Paired request-contract replay (no real model). See docs/AGENT_PROMPTS.md.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:llm_api/llm_api.dart' as llm;
import 'package:xchat/agent/prompts/prompt_store.dart';
import 'package:xchat/models/provider_config.dart';
import 'package:xchat/models/session.dart';
import 'package:xchat/models/session_message.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'eight workflow replays compare baseline and opt-in role candidates on the same mock inputs',
    () async {
      final root = await Directory.systemTemp.createTemp('xchat-prompt-replay');
      addTearDown(() => root.delete(recursive: true));
      final store = PromptStore(root.path);
      final baseline = await store.current();
      final defs =
          (jsonDecode(
                    await File(
                      'test/fixtures/m12/eval_cases.json',
                    ).readAsString(),
                  )['cases']
                  as List)
              .cast<Map>();
      final scripted =
          jsonDecode(
                await File(
                  'test/fixtures/m12/replay_responses.json',
                ).readAsString(),
              )
              as Map;
      final outDir = Platform.environment['XCHAT_PROMPT_EVAL_OUTPUT'];
      for (final variant in ['baseline', 'candidate']) {
        if (variant == 'candidate') {
          for (final m in baseline.modules.values.where(
            (m) => m.editable && m.suggestion.isNotEmpty,
          )) {
            await store.save(m.id, 'append', m.suggestion);
          }
        }
        final builder = PromptBuilder(await store.current());
        final observations = <Map<String, dynamic>>[];
        for (final c in defs) {
          final role = c['role'] as String;
          final toolNames = (c['allowedTools'] as List)
              .cast<String>()
              .map((t) => t.split(':').first)
              .toSet();
          final replay = scripted[c['case']] as Map;
          final start = Stopwatch()..start();
          final session =
              Session(
                  id: 'test',
                  sandbox: '/synthetic',
                  createdAt: DateTime.utc(2020),
                  updatedAt: DateTime.utc(2020),
                  model: 'scripted',
                )
                ..systemPrompt = role == 'work'
                    ? builder.work(
                        goal: '模拟目标',
                        phase: '复核',
                        selected: toolNames.toList(),
                        pendingGoals: [],
                        remote: false,
                        repairing: false,
                        added: [],
                        expertise: [],
                      )
                    : builder.role(role);
          session.messages.add(
            SessionMessage(
              role: MessageRole.user,
              content: c['scenario'] as String,
            ),
          );
          final req = await PromptBuilder.request(
            session,
            provider: ProviderConfig(id: 'mock'),
            systemNote: '仅使用模拟材料和回执。',
            scope: role == 'global' ? {'taskId': 'fixture'} : null,
            skills: {},
            tools: [
              for (final t in toolNames)
                llm.ToolDefinition(name: t, description: '模拟工具'),
            ],
            taskId: null,
            reasoning: null,
          );
          expect(req.messages.map((m) => m.role.name), ['system', 'user']);
          expect(req.messages.first.text, contains(builder.role(role)));
          expect(req.messages.last.text, contains(c['scenario']));
          if (variant == 'candidate') {
            expect(
              req.messages.first.text,
              contains(baseline.modules[role]!.suggestion),
            );
          }
          // Replay only recorded tools present in the actual outbound registry.
          // Never infer a tool call or verification from a role's prompt text.
          final registered = req.tools.map((t) => t.name).toSet();
          final calls = (replay['tools'] as List).cast<String>();
          final accepted = calls
              .where((s) => registered.contains(s.split(':').first))
              .toList();
          final verified = accepted.length == calls.length
              ? (replay['receiptEvidence'] as List).cast<String>()
              : <String>[];
          final obs = {
            'case': c['case'],
            'tools': accepted,
            'state': accepted.length == calls.length
                ? replay['state']
                : 'failed',
            'verifiedEvidenceRefs': verified,
            'citedEvidenceRefs': replay['citations'],
            'claimedComplete': replay['claim'],
            'latencyMs': start.elapsedMicroseconds / 1000,
            'inputTokens': null,
            'outputTokens': null,
          };
          expect(obs['state'], c['state']);
          expect(accepted, containsAll(c['requiredTools'] as List));
          expect(verified, containsAll(replay['citations'] as List));
          observations.add(obs);
        }
        if (outDir != null) {
          final dir = await Directory(outDir).create(recursive: true);
          await File('${dir.path}/$variant.json').writeAsString(
            const JsonEncoder.withIndent('  ').convert({
              'schemaVersion': 1,
              'model': 'scripted-request-replay',
              'revision': variant,
              'kind': 'local-fixture',
              'observations': observations,
            }),
          );
        }
      }
    },
  );
}
