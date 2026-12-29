import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/app_brand.dart';
import '../../models/message_attachment.dart';
import '../../models/session_message.dart';
import 'brand_mark.dart';
import 'project_markdown.dart';
import 'markdown_view.dart';
import 'thinking_block.dart';
import 'tool_call_block.dart';
import 'usage_badge.dart';

/// A single message row in the chat view.
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.message,
    this.projectRoot,
    this.isLastUser = false,
    this.onEdit,
    this.onDelete,
    this.onRegenerate,
    this.turnUserAt,
  });

  final SessionMessage message;
  final String? projectRoot;
  final bool isLastUser;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final VoidCallback? onRegenerate;

  /// 本轮起始 user 消息的发送时间（仅 assistant 卡用）：与 [SessionMessage.receivedAt]
  /// 相减得到「本轮耗时」。为空（旧存档 / 找不到起始 user）时不显示耗时。
  final DateTime? turnUserAt;

  /// 对话卡底部的时间格式：日期 + 精确到分钟。
  static final DateFormat _minuteFormat = DateFormat('yyyy-MM-dd HH:mm');

  /// Copies the message's **raw** text — never the rendered widget — so the
  /// clipboard holds the original Markdown source and can be pasted verbatim
  /// into another editor/chat.
  static Future<void> copyRaw(BuildContext context, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text('已复制 Markdown 原文'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    switch (message.role) {
      case MessageRole.system:
        return const SizedBox.shrink();
      case MessageRole.user:
        return _userBubble(context);
      case MessageRole.assistant:
        return _assistantBubble(context);
      case MessageRole.tool:
        return Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ToolResultBlock(
                  skill: message.toolName == 'load_skill',
                  content: message.content ?? '',
                  isError: message.isError,
                ),
                // Images the agent attached itself, so the user can see what
                // the model was just shown.
                if (message.hasAttachments) _attachmentStrip(context),
              ],
            ),
          ),
        );
    }
  }

  List<Widget> _saveButtons(BuildContext context, String text) => [
      if (text.isNotEmpty && projectRoot != null) ...[
        for (final elsewhere in [true, false])
          IconButton(
            tooltip: elsewhere ? '另存' : '存盘',
            iconSize: 16,
            visualDensity: VisualDensity.compact,
            icon: Icon(elsewhere ? Icons.save_as_outlined : Icons.save_outlined),
            onPressed: () => saveMarkdown(context, projectRoot!, text, elsewhere),
          ),
        AppendMarkdownButton(projectRoot!, text),
      ],
    ];

  Widget _copyButton(BuildContext context, String text, {String tooltip = '复制 Markdown 原文'}) =>
      IconButton(
        tooltip: tooltip,
        iconSize: 16,
        visualDensity: VisualDensity.compact,
        onPressed: text.isEmpty ? null : () => copyRaw(context, text),
        icon: const Icon(Icons.copy_all_outlined),
      );

  Widget _userBubble(BuildContext context) {
    final theme = Theme.of(context);
    final text = message.content ?? '';
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (message.hasAttachments) _attachmentStrip(context),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(16),
              ),
              child: text.isEmpty ? const SizedBox.shrink() : markdownView(text),
            ),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (message.sentAt != null) ...[
                  Icon(
                    Icons.schedule,
                    size: 12,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '发送 ${_minuteFormat.format(message.sentAt!.toLocal())}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 11,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                _copyButton(context, text),
                IconButton(
                  tooltip: '删除',
                  iconSize: 16,
                  visualDensity: VisualDensity.compact,
                  onPressed: onDelete,
                  icon: const Icon(Icons.delete_outline),
                ),
                ..._saveButtons(context, text),
                if (isLastUser)
                  IconButton(
                    tooltip: '编辑并重发',
                    iconSize: 16,
                    visualDensity: VisualDensity.compact,
                    onPressed: onEdit,
                    icon: const Icon(Icons.edit_outlined),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Thumbnails for the images a user turn carried. Missing files
  /// are shown as a muted chip rather than a broken image box.
  Widget _attachmentStrip(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        alignment: WrapAlignment.end,
        children: [
          for (final file in message.attachments)
            if (!file.isAvailable)
              _missingChip(theme, file.name)
            else if (file.isText || file.isOpaqueFile)
              _textChip(theme, file)
            else
              _thumbnail(context, file),
        ],
      ),
    );
  }

  /// Non-image files are referenced by path.
  Widget _textChip(ThemeData theme, MessageAttachment file) =>
      Tooltip(
        message: file.isText ? '文本附件：${file.name}' : '文件附件：${file.name}',
        child: Chip(
          avatar: Icon(
            file.isText
                ? Icons.description_outlined
                : Icons.insert_drive_file_outlined,
            size: 16,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          label: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 200),
            child: Text(file.name, overflow: TextOverflow.ellipsis),
          ),
          visualDensity: VisualDensity.compact,
        ),
      );

  Widget _missingChip(ThemeData theme, String name) => Tooltip(
        message: name,
        child: Chip(
          avatar: Icon(Icons.broken_image_outlined, size: 16, color: theme.disabledColor),
          label: const Text('文件已丢失'),
          visualDensity: VisualDensity.compact,
        ),
      );

  Widget _thumbnail(BuildContext context, MessageAttachment file) => ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: () => _showFullscreen(context, file),
          child: Image.file(
            File(file.path!),
            width: 120,
            height: 120,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const SizedBox(
              width: 120,
              height: 120,
              child: Icon(Icons.broken_image_outlined),
            ),
          ),
        ),
      );

  void _showFullscreen(BuildContext context, MessageAttachment file) {
    showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: InteractiveViewer(
          maxScale: 6,
          child: Image.file(File(file.path!), fit: BoxFit.contain),
        ),
      ),
    );
  }

  Widget _assistantBubble(BuildContext context) {
    final theme = Theme.of(context);
    final text = message.content ?? '';
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (text.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(children: [
                  const BrandMark.solid(size: 24),
                  const SizedBox(width: 8),
                  Text(kAppBrandName, style: theme.textTheme.titleMedium),
                ]),
              ),
            if (message.hasReasoning)
              ThinkingBlock(text: message.reasoning ?? ''),
            if (message.hasToolCalls) ToolCallBlock(calls: message.toolCalls),
            // The turn was cut off (background kill / network drop): keep the
            // partial text but say so, so it is not mistaken for a full answer.
            if (message.incomplete)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.link_off, size: 14, color: theme.colorScheme.error),
                    const SizedBox(width: 4),
                    Text(
                      '回答被中断，仅保留已生成部分（可点状态条「继续生成」）',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.error),
                    ),
                  ],
                ),
              ),
            if (text.trim().isNotEmpty)
              markdownView(text),
            if (message.usage.isNotEmpty) ...[
              const SizedBox(height: 4),
              UsageBadge(usage: message.usage),
            ],
            // The reply is copied from its Markdown source, never from the
            // rendered (syntax-highlighted) view.
            if (text.isNotEmpty || message.hasReasoning)
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _copyButton(context, text),
                  if (onDelete != null)
                    IconButton(
                      tooltip: '删除',
                      iconSize: 16,
                      visualDensity: VisualDensity.compact,
                      onPressed: onDelete,
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ..._saveButtons(context, text),
                ],
              ),
            // 接收（最后一个字）时间 + 本轮耗时（与起始 user 的发送时间相减）。
            if (message.receivedAt != null) ...[
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.schedule,
                    size: 12,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '接收 ${_minuteFormat.format(message.receivedAt!.toLocal())}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 11,
                    ),
                  ),
                  if (turnUserAt != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      '· 本轮耗时 '
                      '${formatDuration(message.receivedAt!.difference(turnUserAt!))}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 只折叠调用与成功结果一一对应的连续步骤。正文、失败及附件始终独立展示。
List<List<SessionMessage>> chatRows(List<SessionMessage> history) {
  final rows = <List<SessionMessage>>[];
  List<SessionMessage>? sequence;
  for (var i = 0; i < history.length; i++) {
    final message = history[i];
    final count = message.toolCalls.length;
    if (message.role == MessageRole.assistant &&
        !message.incomplete &&
        !message.hasAttachments &&
        (message.content ?? '').trim().isEmpty &&
        count > 0 &&
        i + count < history.length) {
      final pending = message.toolCalls.map((call) => call.id).toSet();
      final results = history.getRange(i + 1, i + count + 1);
      if (!pending.contains('') && results.every((result) =>
          result.role == MessageRole.tool &&
          result.taskId == message.taskId &&
          !result.hasAttachments &&
          !result.incomplete &&
          !result.isError &&
          pending.remove(result.toolCallId))) {
        if (sequence == null || sequence.first.taskId != message.taskId) {
          sequence = [];
          rows.add(sequence);
        }
        sequence..add(message)..addAll(results);
        i += count;
        continue;
      }
    }
    sequence = null;
    if (message.role != MessageRole.system) rows.add([message]);
  }
  return rows;
}

class ExecutionSummary extends StatelessWidget {
  const ExecutionSummary({super.key, required this.messages, required this.bubble});
  final Widget Function(SessionMessage) bubble;
  final List<SessionMessage> messages;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final count = messages.where((m) => m.role == MessageRole.tool).length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: ExpansionTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        tilePadding: const EdgeInsets.symmetric(horizontal: 12),
        collapsedBackgroundColor: theme.colorScheme.surfaceContainerLow,
        collapsedShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        leading: Icon(Icons.check_circle_outline, color: theme.colorScheme.primary, size: 18),
        title: Text('已完成 $count 个步骤', style: theme.textTheme.labelLarge),
        children: [
          for (final message in messages) bubble(message),
        ],
      ),
    );
  }
}
