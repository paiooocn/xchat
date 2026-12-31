import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:xchat/agent/workspace/qianwen_decision.dart';
import 'package:xchat/models/provider_config.dart';

void main() {
  final service = ProviderConfig(
    id: 'p',
    name: '千问',
    baseUrl: 'https://example.org/compatible-mode/v1/',
    apiKey: 'fixture',
  );
  final input = (
    goal: '检索文档',
    projects: {'abc': '财务'},
    tasks: <String, String>{},
    capabilities: {'read_file': '读取', 'glob': '匹配'},
  );
  QianwenDecision mock(Map answers) => QianwenDecision(
    service,
    clientFactory: () => MockClient((r) async {
      expect(r.url.path, '/compatible-mode/v1/systemone');
      expect(r.headers['Authorization'], 'Bearer fixture');
      expect(r.followRedirects, false);
      final body = jsonDecode(utf8.decode(r.bodyBytes));
      expect(body['model'], 'decision-model');
      expect(r.body, isNot(contains('fixture')));
      return http.Response(
        jsonEncode({
          'model': 'decision-model',
          'answers': answers,
          'usage': {'input_tokens': 24},
        }),
        200,
      );
    }),
  );
  test(
    'choice maps opaque IDs, independent noul thresholds and actual usage',
    () async {
      final q = mock({
        'project': {'type': 'choice', 'choice': 'c0', 'confidence': .9},
        'need0': {'type': 'noul', 'noul': .99},
        'need1': {'type': 'noul', 'noul': .1},
      });
      final result = await q.choose(input);
      expect(result.project, 'abc');
      expect(result.capabilities, {'read_file'});
      expect(result.inputTokens, 24);
    },
  );
  test('invalid, low confidence and other never select a project', () async {
    for (final key in ['c0', 'other', 'c9']) {
      await expectLater(
        mock({
          'project': {
            'type': 'choice',
            'choice': key,
            'confidence': key == 'c0' ? 0.4 : 1,
          },
        }).choose(input),
        throwsA(isA<DecisionFailure>()),
      );
    }
    expect(
      () => QianwenDecision.endpoint('http://example.org'),
      throwsA(isA<DecisionFailure>()),
    );
  });
  test('fixed probe validates all three question types', () async {
    await mock({
      'category': {'type': 'choice', 'choice': 'fruit', 'confidence': 1},
      'check': {'type': 'noul', 'noul': 1},
      'rank': {'type': 'score', 'score': 1.9},
    }).probe();
    await expectLater(mock({}).probe(), throwsA(isA<DecisionFailure>()));
  });
  test(
    'timeouts, redirects and server errors fail without disclosing credentials',
    () async {
      for (final status in [0, 302, 401]) {
        final q = QianwenDecision(
          service,
          timeout: const Duration(milliseconds: 20),
          clientFactory: () => MockClient((r) async {
            if (status == 0) {
              await Future<void>.delayed(const Duration(milliseconds: 70));
            }
            return http.Response('fixture', status == 0 ? 200 : status);
          }),
        );
        await expectLater(
          q.choose(input),
          throwsA(
            isA<DecisionFailure>().having(
              (e) => e.message,
              'safe message',
              isNot(contains('fixture')),
            ),
          ),
        );
      }
    },
  );
}
