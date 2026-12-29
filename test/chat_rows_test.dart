import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/models/session_message.dart';
import 'package:xchat/ui/widgets/message_bubble.dart';

void main() {
  SessionMessage call(String id) => SessionMessage(
    role: MessageRole.assistant,
    toolCalls: [ToolCallData(id: id, name: 'read', arguments: '{}')],
  );
  SessionMessage result(String id) => SessionMessage(role: MessageRole.tool, toolCallId: id);
  test('合并连续成功步骤，保留消息和顺序', () {
    final steps = [call('a'), result('a'), call('b'), result('b')];
    final reply = SessionMessage(role: MessageRole.assistant, content: '回答');
    expect(chatRows([...steps, reply]), [
      steps,
      [reply],
    ]);
  });
  test('错误、缺失、错配、含正文的步骤不隐藏', () {
    expect(chatRows([call('a'), result('a')..isError = true]), hasLength(2));
    expect(chatRows([call('a')]).single, hasLength(1));
    expect(chatRows([call('a'), result('b')]), hasLength(2));
    expect(chatRows([call('a')..content = '重要提示', result('a')]), hasLength(2));
  });
}
