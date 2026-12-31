import 'package:flutter_test/flutter_test.dart';
import 'package:llm_api/llm_api.dart' as llm;
import 'package:xchat/agent/workspace/request_budget.dart';

void main() {
  test(
    'trims complete historical tool groups and keeps latest receipts paired; archive is unchanged',
    () {
      llm.ChatMessage call(String id) => llm.ChatMessage.assistant(
        toolCalls: [llm.ToolCall(id: id, name: 'read_file', arguments: '{}')],
      );
      llm.ChatMessage result(String id) => llm.ChatMessage.tool(
        toolCallId: id,
        name: 'read_file',
        content: '开头${"日志正文" * 4000}结尾',
      );
      final request = llm.ChatRequest(
        model: 'test',
        messages: [
          llm.ChatMessage.system('系统规则不裁剪'),
          llm.ChatMessage.user('目前任务与约束'),
          call('older'),
          result('older'),
          call('latest'),
          result('latest'),
        ],
      );
      final view = budgetWorkRequest(
        request,
        sessionId: 's',
        window: 4000,
        reservedOutput: 1000,
      );
      expect(view.messages.first.content, request.messages.first.content);
      expect(view.messages[1].content, request.messages[1].content);
      expect(view.messages[2].content, contains('s/older'));
      expect(view.messages[2].toolCalls, isEmpty);
      expect(view.messages[3].toolCalls.single.id, 'latest');
      expect(view.messages.last.toolCallId, 'latest');
      expect(view.messages.last.content, contains('完整回执 s/latest'));
      expect(view.messages.last.content, startsWith('开头'));
      expect(view.messages.last.content, endsWith('结尾'));
      expect(request.messages.last.content, isNot(contains('完整回执')));
      expect(
        request.messages.last.content!.length,
        greaterThan(view.messages.last.content!.length),
      );
    },
  );
  test(
    'preserves small request identity and rejects oversized tool definitions or user input',
    () {
      final req = llm.ChatRequest(
        model: 'm',
        messages: [llm.ChatMessage.user('好')],
      );
      expect(
        identical(
          budgetWorkRequest(
            req,
            sessionId: 's',
            window: 1000,
            reservedOutput: 200,
          ),
          req,
        ),
        isTrue,
      );
      expect(
        () => budgetWorkRequest(
          req.copyWith(
            tools: [
              llm.ToolDefinition(name: 'read_file', description: '长定义' * 500),
            ],
          ),
          sessionId: 's',
          window: 1000,
          reservedOutput: 200,
        ),
        throwsStateError,
      );
      expect(
        () => budgetWorkRequest(
          req.copyWith(messages: [llm.ChatMessage.user('不许改写的输入' * 500)]),
          sessionId: 's',
          window: 1000,
          reservedOutput: 200,
        ),
        throwsStateError,
      );
    },
  );
}
