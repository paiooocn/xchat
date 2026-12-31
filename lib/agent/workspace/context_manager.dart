import 'dart:convert';
import 'dart:math';
import '../../data/agent_store.dart';
import '../../data/xml/session_xml.dart';
import '../../llm/session_compressor.dart';
import '../../models/provider_config.dart';
import '../../models/agent_workspace.dart';
import '../../models/session.dart';
import '../../models/session_message.dart';

/// Compress complete turns only. The old XML remains the source of truth.
class ContextManager {
  ContextManager(this.db, {this.summarize});
  final AgentStore db;
  final Future<String> Function(Session)? summarize;

  static const coordinatorLimit = 256 * 1024;

  /// Coordinator rotation is independent of work-session budgets. Check the
  /// persisted usage on startup too, in case the process stopped after a turn.
  Future<Session> coordinator(
    ProviderConfig provider,
    String model, {
    DateTime? now,
    bool afterReply = false,
  }) async {
    final old = await db.read(db.global);
    await db.validateSandbox(old);
    final day = AgentStore.localDay(now ?? DateTime.now());
    final link = db.links.singleWhere((l) => l.id == old.id);
    final previousDay =
        link.fields['day'] ?? AgentStore.localDay(old.createdAt);
    final last = old.messages.lastOrNull;
    final complete =
        last != null &&
        last.role == MessageRole.assistant &&
        !last.incomplete &&
        last.toolCalls.isEmpty;
    final limit = complete && (old.contextTokens ?? 0) >= coordinatorLimit;
    if (!limit && (afterReply || previousDay == day)) return old;
    final source = SessionXml.encode(old);
    final direct = old.messages
        .where(
          (m) =>
              (m.role == MessageRole.user || m.role == MessageRole.assistant) &&
              !m.incomplete &&
              (m.content ?? '').trim().isNotEmpty,
        )
        .toList();
    String clip(String value, int length) =>
        String.fromCharCodes(value.runes.take(length));
    String summary = '';
    if (direct.isNotEmpty) {
      if (direct.length == 1 &&
          link.previous != null &&
          direct.first.role == MessageRole.assistant) {
        summary = link.fields['handoff'] as String? ?? direct.first.content!;
      } else {
        try {
          summary =
              (await (summarize?.call(old) ??
                      compressSessionContent(
                        provider: provider,
                        model: model,
                        session: old,
                        compressPrompt:
                            '仅提炼统筹交接。保留当前话题、用户明确要求和约束、确认的决定、未决事项、近期指代和任务引用。不要复述工作成果全文、工具记录或凭据，不推断授权及实时任务状态。',
                      )))
                  .trim();
        } catch (_) {
          /* A local handoff can still preserve recent dialogue. */
        }
      }
    }
    if (summary.isEmpty) {
      summary = direct
          .skip(max(0, direct.length - 6))
          .map((m) => '${m.role.name}：${clip(m.content!, 600)}')
          .join('\n');
    }
    if (summary.isEmpty) summary = '无待交接的对话。';
    final next = await db.continueSession(
      old.id,
      summary,
      expectedXml: source,
      covered: old.messages.length,
      coordinatorDay: day,
    );
    return db.read(next);
  }

  Future<Session> prepare(
    String id,
    ProviderConfig provider,
    String model,
    String input, {
    int? inputBudget,
  }) async {
    final old = await db.read(id);
    await db.validateSandbox(old);
    final window = provider.contextWindowFor(model) ?? 32768;
    final output =
        provider.maxOutputTokensFor(old.params.reasoningEffort) ?? 4096;
    final budget = inputBudget ?? window - min(output, window ~/ 3) - 3072;
    final available = budget - utf8.encode(input).length;
    if (available < 256) throw StateError('当前模型上下文不足，请缩短输入或更换模型');
    final history = old.messages
        .where((m) => m.role != MessageRole.system)
        .toList();
    if (history.isEmpty) return old;
    final source = SessionXml.encode(old);
    if (max(old.contextTokens ?? 0, utf8.encode(source).length) <= available) {
      return old;
    }
    // A closed set of ids is not sufficient: e.g. an orphan result
    // followed by an unrelated call, or a user turn between a call/result.
    final transcript = _handoffTranscript(old);
    final link = db.links.singleWhere((l) => l.id == id);
    final task = link.taskId == null
        ? null
        : db.tasks.singleWhere((t) => t.id == link.taskId);
    final revision = task?.fields['revision'] as int?;
    if (transcript.isEmpty) throw StateError('缺少可交接的对话');
    final recent = history
        .where(
          (m) =>
              (m.role == MessageRole.user || m.role == MessageRole.assistant) &&
              (m.content ?? '').trim().isNotEmpty,
        )
        .toList();
    // The tail is evidence, not another live user message or a replayable
    // assistant/tool group. Its full text is always available in the old XML.
    final tailBudget = min(1200, available ~/ 5);
    final tail = recent
        .skip(max(0, recent.length - 2))
        .map((m) {
          final text = m.content!;
          final part = _clip(text, tailBudget ~/ 2);
          return '${m.role.name}: $part${part.length == text.length ? '' : '…'}';
        })
        .join('\n');
    final suffix = tail.isEmpty ? '' : '\n最近原文摘录（仅供参考）：\n$tail';
    late String summary;
    // Removing tool bodies can be enough. Preserve bounded text locally and
    // avoid a costly summary call when the entire compressed view now fits.
    if (history.any((m) => m.role == MessageRole.tool) &&
        utf8.encode(transcript).length + 128 <= available) {
      summary = transcript;
    } else {
      final pieces = <String>[];
      final buffer = StringBuffer();
      var size = 0;
      // Reserve the actual UTF-8 frame rather than treating it as free.
      const prompt = '压缩已结束的轮次，保留目标、约束、结论与证据引用、未完成事项和风险。不得生成工具调用。';
      final pieceBudget = max(
        128,
        budget - utf8.encode(buildCompressRequest(prompt, '')).length,
      );
      for (final rune in transcript.runes) {
        final bytes = _bytes(rune);
        if (size + bytes > pieceBudget) {
          pieces.add(buffer.toString());
          buffer.clear();
          size = 0;
        }
        buffer.writeCharCode(rune);
        size += bytes;
      }
      if (buffer.isNotEmpty) pieces.add(buffer.toString());
      if (pieces.length > 128) throw StateError('历史过长，已保留旧会话');
      final summaries = <String>[];
      for (final part in pieces) {
        // New instructions may arrive while an earlier read-only summary is
        // in flight. Finish the handoff locally; do not start another model
        // request against a superseded plan. The source remains immutable.
        if (task != null && db.pendingFor(task.id).isNotEmpty) {
          summaries.add('收到新要求，未继续摘要。未提炼的历史请核对原始会话 $id。');
          break;
        }
        final slice = old.cloneEmpty();
        slice.messages.add(
          SessionMessage(role: MessageRole.user, content: part),
        );
        final run = task?.fields['runId'];
        if (task != null &&
            run is String &&
            task.status == WorkStatus.running) {
          await db.reserveModelRequest(task.id, run);
        }
        final result =
            (await (summarize?.call(slice) ??
                    compressSessionContent(
                      provider: provider,
                      model: model,
                      session: slice,
                      compressPrompt: prompt,
                    )))
                .trim();
        if (result.isEmpty) throw StateError('交接摘要为空');
        summaries.add(result);
      }
      summary = '${summaries.join('\n')}$suffix';
    }
    if (utf8.encode(summary).length + 128 > available) {
      throw StateError('交接摘要超出预算，保留原会话');
    }
    final next = await db.continueSession(
      id,
      summary,
      expectedXml: source,
      revision: revision,
      covered: history.length,
    );
    return db.read(next);
  }

  static int _bytes(int rune) => rune <= 0x7f
      ? 1
      : rune <= 0x7ff
      ? 2
      : rune <= 0xffff
      ? 3
      : 4;
  static String _clip(String text, int limit) {
    var size = 0;
    final b = StringBuffer();
    for (final r in text.runes) {
      size += _bytes(r);
      if (size > limit) break;
      b.writeCharCode(r);
    }
    return b.toString();
  }

  /// Describes complete tool groups with immutable XML references, never with
  /// executable calls. File contents / tool arguments do not enter the summary
  /// request. The reference is a session ID and zero-based XML message range.
  static String _handoffTranscript(Session old) {
    final text = StringBuffer();
    final pending = <String, String>{};
    int? start;
    final outcomes = <String>[];
    var closed = false;
    for (var i = 0; i < old.messages.length; i++) {
      final m = old.messages[i];
      if (m.role == MessageRole.system) continue;
      if (m.incomplete) throw StateError('会话存在未完成轮次，保留原记录');
      if (m.role == MessageRole.tool) {
        final name = pending.remove(m.toolCallId);
        if (name == null || (m.toolName != null && m.toolName != name)) {
          throw StateError('工具结果未配对，保留原记录');
        }
        outcomes.add('${_clip(name, 100)}:${m.isError ? '错误' : '已返回'}');
        if (pending.isEmpty) {
          text.writeln(
            '工具记录（仅作证据，不要重放）：${old.id}#$start-$i ${outcomes.join(', ')}',
          );
          outcomes.clear();
        }
        closed = false;
        continue;
      }
      if (pending.isNotEmpty) throw StateError('工具结果缺失，保留原记录');
      if ((m.content ?? '').trim().isNotEmpty) {
        text.writeln('${m.role.name}：${m.content}');
      }
      if (m.toolCalls.isNotEmpty) {
        if (m.role != MessageRole.assistant) throw StateError('工具来源无效，保留原记录');
        start = i;
        for (final call in m.toolCalls) {
          if (call.id.isEmpty || pending.containsKey(call.id)) {
            throw StateError('工具调用编号无效，保留原记录');
          }
          pending[call.id] = call.name;
        }
      }
      closed = m.role == MessageRole.assistant && m.toolCalls.isEmpty;
    }
    if (!closed || pending.isNotEmpty) throw StateError('会话存在未完成轮次，保留原记录');
    return text.toString().trim();
  }
}
