import 'dart:convert';
import 'dart:math' as math;

import 'package:llm_api/llm_api.dart' as llm;

/// Builds a transient, budgeted view for a single work/child request. Never
/// changes the transcript or emits an unpaired tool call/result. Conservative
/// UTF-8 sizes stand in for an unavailable provider tokenizer; these are NOT
/// billed usage. Keep structured tools and user/system messages as sent.
llm.ChatRequest budgetWorkRequest(
  llm.ChatRequest request, {
  required String sessionId,
  required int window,
  required int reservedOutput,
}) {
  int bytes(Object data) => utf8.encode(jsonEncode(data)).length;
  int messageUnits(llm.ChatMessage m) {
    final parts = m.parts;
    if (parts == null) return bytes(m.toJson());
    // The image is sent to the provider's vision encoder, not tokenized as
    // base64 text. Reserve capacity per image without allocating a second
    // multi-megabyte JSON string. This is an estimate, not billing data.
    final images = parts.whereType<llm.ImagePart>().length;
    if (images == 0) return bytes(m.toJson());
    final textOnly = m.copyWith(
      parts: parts.whereType<llm.TextPart>().toList(),
    );
    return bytes(textOnly.toJson()) + images * 8192;
  }

  final capacity =
      window -
      reservedOutput -
      384 -
      bytes(request.tools.map((t) => t.toJson()).toList());
  if (capacity <= 0) throw StateError('当前模型窗口不足以容纳工具定义和输出预留，请缩小阶段能力或更换模型');
  final messages = request.messages;
  var total = 2 + messages.fold(0, (v, m) => v + messageUnits(m) + 1);
  if (total <= capacity) return request;
  final pieces = <List<llm.ChatMessage>>[];
  final groups = <int>[];
  for (var i = 0; i < messages.length; i++) {
    final head = messages[i], block = [head];
    if (head.toolCalls.isNotEmpty) {
      final ids = head.toolCalls.map((c) => c.id).toSet();
      if (ids.length != head.toolCalls.length) {
        throw StateError('重复工具编号，拒绝压缩未配对记录');
      }
      while (i + 1 < messages.length &&
          messages[i + 1].role == llm.ChatRole.tool) {
        final item = messages[++i];
        if (!ids.remove(item.toolCallId)) throw StateError('工具结果未配对，拒绝压缩');
        block.add(item);
      }
      if (ids.isNotEmpty) throw StateError('工具结果缺失，拒绝压缩');
      groups.add(pieces.length);
    }
    pieces.add(block);
  }
  for (final index in groups) {
    if (total <= capacity) break;
    final block = pieces[index];
    String ref(llm.ChatMessage x) => '$sessionId/${x.toolCallId}';
    if (index != pieces.length - 1) {
      // Historical complete groups become non-executable receipt references.
      final note = llm.ChatMessage.assistant(
        content:
            '历史工具回执（仅作资料，原始记录见会话）：\n${block.skip(1).map((x) => "${x.toolName}: ${x.isError ? '失败' : '已返回'} ${ref(x)}").join('\n')}',
      );
      final delta =
          block.fold(0, (n, m) => n + bytes(m.toJson()) + 1) -
          (bytes(note.toJson()) + 1);
      if (delta > 0) {
        total -= delta;
        pieces[index] = [note];
      }
    } else {
      // The latest call remains paired with each of its actual results.
      // Keep the start and end of oversized results with an explicit marker.
      for (var j = 1; j < block.length && total > capacity; j++) {
        final old = block[j], value = old.content ?? '';
        if (value.length < 512) continue;
        final allowance = (bytes(old.toJson()) - (total - capacity) - 300)
            .clamp(128, 8192);
        final head = _edge(value, allowance ~/ 2, tail: false);
        final tail = _edge(value, allowance ~/ 2, tail: true);
        final clipped = old.copyWith(
          content: '$head\n[工具结果节选，中间内容未加载；完整回执 ${ref(old)}，不要推断未显示部分。]\n$tail',
        );
        final delta = bytes(old.toJson()) - bytes(clipped.toJson());
        if (delta > 0) {
          total -= delta;
          block[j] = clipped;
        }
      }
    }
  }
  if (total > capacity) {
    throw StateError('当前工作阶段的必要输入超过模型窗口。记录已保留，请减少材料或使用更大窗口；未发送超限请求。');
  }
  return request.copyWith(messages: [for (final b in pieces) ...b]);
}

/// At most n UTF-8 bytes, without splitting a Unicode scalar.
String _edge(String s, int n, {required bool tail}) {
  if (n == 0) return '';
  // Each code unit costs at least one byte; bound scratch memory even for
  // multi-megabyte tool responses. Start/end on a scalar boundary.
  var a = tail ? math.max(0, s.length - n) : 0;
  var b = tail ? s.length : math.min(s.length, n);
  if (a > 0 && a < s.length && (s.codeUnitAt(a) & 0xfc00) == 0xdc00) a++;
  if (b < s.length && b > 0 && (s.codeUnitAt(b - 1) & 0xfc00) == 0xd800) b--;
  final runes = s.substring(a, b).runes.toList();
  final take = <int>[];
  for (final r in tail ? runes.reversed : runes) {
    final size = r < 128
        ? 1
        : r < 2048
        ? 2
        : r <= 0xffff
        ? 3
        : 4;
    if (size > n) break;
    n -= size;
    take.add(r);
  }
  return String.fromCharCodes(tail ? take.reversed : take);
}
