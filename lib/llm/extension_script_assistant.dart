/// 扩展应用「脚本化接口」的 AI 脚本草稿生成（编辑器里「AI 生成草稿」按钮用）。
///
/// 复用 `AppState.appFeatureTarget` 的模型（与笔记助手 / 提示词助手同一套调用方式）。
library;

import 'package:llm_api/llm_api.dart' as llm;

import '../models/extension_app.dart';
import '../models/extension_script.dart';
import '../models/provider_config.dart';
import 'llm_factory.dart';

/// 流式生成脚本草稿；[onProgress] 给增量文本；返回去掉代码围栏后的脚本正文。
Future<String> generateExtensionScriptDraft({
  required ProviderConfig provider,
  required String model,
  required ExtensionApp app,
  required ExtensionToolState tool,
  String docExcerpt = '',
  void Function(String partialText)? onProgress,
  llm.CancelToken? cancel,
}) async {
  final prompt = httpScriptToolAgentPrompt(
    app: app,
    tool: tool,
    docExcerpt: docExcerpt,
  );
  final llmProvider = createProvider(provider);
  try {
    final buffer = StringBuffer();
    final events = llmProvider.stream(
      llm.ChatRequest(
        model: model,
        temperature: 0.2,
        messages: [
          llm.ChatMessage.system(
            '你是 XChat 扩展应用的 Python 脚本编写助手。'
            '只输出可直接运行的 Python 3 脚本正文，不要解释、不要用代码围栏包起来。',
          ),
          llm.ChatMessage.user(prompt),
        ],
      ),
      cancel: cancel,
    );
    await for (final event in events) {
      if (event is llm.ContentDelta) {
        buffer.write(event.text);
        onProgress?.call(buffer.toString());
      }
    }
    final text = _unwrapScript(buffer.toString());
    if (text.isEmpty) throw StateError('模型未返回有效脚本');
    return text;
  } finally {
    llmProvider.close();
  }
}

/// 去掉 Markdown 代码围栏（```python … ```）与前后的说明文字前缀。
String _unwrapScript(String raw) {
  var text = raw.trim();
  final fenced = RegExp(r'^```[a-zA-Z0-9_]*\n([\s\S]*?)\n?```$');
  final match = fenced.firstMatch(text);
  if (match != null) text = match.group(1)!.trim();
  return text.trim();
}
