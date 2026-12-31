import 'dart:convert';
import 'dart:io';

Future<bool> answerPlan(HttpRequest request, Map body, List<String> ids) async {
  final tools = body['tools'] as List;
  if (!tools.any((e) => e['function']['name'] == 'plan_work')) return false;
  final response = request.response;
  response.headers.set('content-type', 'text/event-stream');
  final call = {
    'index': 0,
    'id': 'planning',
    'type': 'function',
    'function': {
      'name': 'plan_work',
      'arguments': jsonEncode({
        'phase': '执行',
        'capabilities': ids,
        if (ids.isEmpty) 'answer_only': true,
      }),
    },
  };
  final chunk = {
    'choices': [
      {
        'index': 0,
        'delta': {
          'role': 'assistant',
          'tool_calls': [call],
        },
        'finish_reason': 'tool_calls',
      },
    ],
  };
  response.add(utf8.encode('data: ${jsonEncode(chunk)}\n\ndata: [DONE]\n\n'));
  await response.close();
  return true;
}
