import 'dart:async';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import '../../agent/workspace/task_attachments.dart';
import 'package:flutter/services.dart';

import '../../data/agent_store.dart';
import '../../models/agent_workspace.dart';
import '../../state/agent_conversation.dart';
import '../widgets/markdown_view.dart';
import 'agent_records.dart';
import 'agent_overview_page.dart';

class AgentThread extends StatefulWidget {
  const AgentThread({super.key, required this.agent, required this.store});
  final AgentConversation agent;
  final AgentStore store;
  @override
  State<AgentThread> createState() => _AgentThreadState();
}

class _AgentThreadState extends State<AgentThread> {
  final scroll = ScrollController();
  final input = FocusNode();
  bool away = false;
  int lastSeenRequest = 0;

  String? viewing;
  Timer? midnight;

  void watchDay() {
    final now = DateTime.now();
    midnight = Timer(
      DateTime(now.year, now.month, now.day + 1).difference(now),
      () {
        if (!mounted) return;
        setState(() {});
        watchDay();
      },
    );
  }

  void changeDay(String? day) {
    if (scroll.hasClients) scroll.jumpTo(0);
    setState(() {
      viewing = day;
      away = false;
    });
  }

  Future<void> pickDay(Map<String, int> counts, String today) async {
    final days = counts.keys.toList()..sort((a, b) => b.compareTo(a));
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(title: Text('按日期查看')),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: days.length,
                itemBuilder: (context, i) {
                  final day = days[i];
                  return ListTile(
                    leading: const Icon(Icons.calendar_today_outlined),
                    title: Text(day == today ? '今天 · $day' : day),
                    selected: day == (viewing ?? today),
                    trailing: Text('${counts[day]} 条消息'),
                    onTap: () => Navigator.pop(context, day),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    if (mounted && picked != null) changeDay(picked == today ? null : picked);
  }

  @override
  void initState() {
    super.initState();
    watchDay();
    scroll.addListener(() {
      final show = scroll.offset > 160;
      if (mounted && away != show) setState(() => away = show);
    });
  }

  @override
  void dispose() {
    midnight?.cancel();
    scroll.dispose();
    input.dispose();
    super.dispose();
  }

  void latest() {
    if (scroll.hasClients) {
      scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 230),
        curve: Curves.easeOut,
      );
    }
  }

  Future<void> pickFiles() async {
    final agent = widget.agent,
        project = widget.agent.project,
        task = widget.agent.task;
    if (project == null) return;
    try {
      final picked = await FilePicker.pickFiles(dialogTitle: '为所选任务添加附件');
      if (!mounted || picked.isEmpty) return;
      final paths = picked.map((f) => f.path).whereType<String>().toList();
      if (paths.length != picked.length) throw StateError('部分文件没有可读取的本地路径');
      agent.stageFiles(
        paths,
        projectId: project.id,
        version: project.version,
        taskId: task?.id,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('附件未添加：$e')));
      }
    }
  }

  void send() {
    if (widget.agent.draft.text.trim().isEmpty) return;
    if (viewing != null) changeDay(null);
    widget.agent.send();
    input.requestFocus();
    latest();
  }

  @override
  Widget build(BuildContext context) {
    final agent = widget.agent, store = widget.store;
    final colors = Theme.of(context).colorScheme;
    final today = AgentStore.localDay(DateTime.now());
    final day = viewing ?? today;
    final items = store.messagesForDay(day);
    if (viewing == null &&
        !away &&
        items.isNotEmpty &&
        store.unreadTaskReports > 0 &&
        (ModalRoute.of(context)?.isCurrent ?? true)) {
      final seq = items.last['seq'] as int;
      if (seq > lastSeenRequest) {
        lastSeenRequest = seq;
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted ||
              viewing != null ||
              away ||
              !(ModalRoute.of(context)?.isCurrent ?? true)) {
            lastSeenRequest = 0;
            return;
          }
          try {
            await store.markReportsSeen(seq);
            if (mounted) agent.refresh();
          } catch (e) {
            // Wait for another report instead of spinning on failed storage.
            if (mounted) {
              agent.error = '$e';
              agent.refresh();
            }
          }
        });
      }
    }

    void showHistory() => pickDay({today: 0, ...store.dayCounts}, today);
    final streaming = agent.busy && viewing == null;
    final tasks = {for (final t in store.tasks) t.id: t};
    final projects = {
      for (final p in store.projects.where((p) => p.linked)) p.id: p,
    };
    final stream = agent.controller?.streamContent ?? '';
    final issue = agent.error ?? agent.manager?.error;
    final focus = agent.project;
    return ColoredBox(
      color: colors.surface,
      child: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 824),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: MediaQuery.sizeOf(context).width < 600 ? 12 : 24,
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      TextButton.icon(
                        onPressed: showHistory,
                        icon: const Icon(
                          Icons.calendar_month_outlined,
                          size: 18,
                        ),
                        label: Text(viewing ?? '今天'),
                      ),
                      const Spacer(),
                      IconButton(
                        key: const ValueKey('agent-overview-entry-thread'),
                        tooltip: '智能体全貌',
                        onPressed: () => showAgentOverview(context, agent),
                        icon: const Icon(Icons.account_tree_outlined, size: 20),
                      ),
                      if (viewing != null)
                        TextButton.icon(
                          onPressed: () => changeDay(null),
                          icon: const Icon(Icons.today_outlined, size: 16),
                          label: const Text('回到今天'),
                        )
                      else
                        TextButton(
                          onPressed: showHistory,
                          child: const Text('历史消息'),
                        ),
                    ],
                  ),
                  Expanded(
                    child: Stack(
                      alignment: Alignment.bottomCenter,
                      children: [
                        if (items.isEmpty && !streaming)
                          Center(
                            child: Text(
                              '今天想聊什么？',
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                          )
                        else
                          ListView.builder(
                            controller: scroll,
                            reverse: true,
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            itemCount: items.length + (streaming ? 1 : 0),
                            itemBuilder: (context, i) {
                              if (streaming && i == 0) {
                                return stream.isEmpty
                                    ? Row(
                                        children: [
                                          const SizedBox.square(
                                            dimension: 14,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 1.6,
                                            ),
                                          ),
                                          const SizedBox(width: 10),
                                          Text(
                                            '正在回复…',
                                            style: TextStyle(
                                              color: colors.onSurfaceVariant,
                                            ),
                                          ),
                                        ],
                                      )
                                    : markdownView(stream, codeToolbar: true);
                              }
                              final e =
                                  items[items.length -
                                      1 -
                                      i +
                                      (streaming ? 1 : 0)];
                              final task = tasks[e['workTaskId']];
                              final project = projects[e['projectId']];
                              final source = store.messageById(
                                e['replyTo'] as String?,
                              );
                              final start = DateTime.tryParse(
                                source?['createdAt'] as String? ?? '',
                              );
                              final end = DateTime.tryParse(
                                e['createdAt'] as String? ?? '',
                              );
                              final elapsed = start == null || end == null
                                  ? null
                                  : end.difference(start);
                              return _Message(
                                key: ValueKey(e['id']),
                                entry: e,
                                elapsed: elapsed,
                                onRecords: () => showAgentRecords(
                                  context,
                                  store,
                                  taskId: task?.id,
                                  sessionId: task == null
                                      ? e['coordinatorId'] as String?
                                      : null,
                                ),
                                onQuote:
                                    task != null &&
                                        project != null &&
                                        e['author'] == 'system'
                                    ? () => agent.select(
                                        project,
                                        task,
                                        e['id'] as String,
                                      )
                                    : null,
                              );
                            },
                          ),
                        if (away)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Material(
                              elevation: 2,
                              shape: CircleBorder(
                                side: BorderSide(color: colors.outlineVariant),
                              ),
                              color: colors.surface,
                              child: IconButton(
                                tooltip: '回到最新消息',
                                icon: const Icon(
                                  Icons.arrow_downward,
                                  size: 20,
                                ),
                                onPressed: latest,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (issue != null)
                    Text(
                      issue,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colors.error),
                    ),
                  Container(
                    margin: const EdgeInsets.only(top: 4, bottom: 14),
                    padding: const EdgeInsets.fromLTRB(14, 9, 9, 9),
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: colors.outlineVariant),
                      boxShadow: [
                        BoxShadow(
                          color: colors.shadow.withValues(alpha: .06),
                          blurRadius: 16,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (focus != null)
                          InputChip(
                            avatar: Icon(
                              agent.task == null
                                  ? Icons.folder_outlined
                                  : Icons.task_alt,
                              size: 16,
                            ),
                            label: Text(
                              agent.task == null
                                  ? focus.name
                                  : '${focus.name} · ${agent.task!.goal} · ${agent.task!.id.substring(0, 6)}',
                              overflow: TextOverflow.ellipsis,
                            ),
                            onDeleted: () => agent.select(),
                          ),
                        if (agent.draftFiles.isNotEmpty) ...[
                          Text(
                            '附件仅交给${agent.task == null ? '本项目的新任务' : '所选任务'}及其聊天模型，不写入项目目录。支持 UTF-8 文本（每份 512 KiB）和图片（每张 4 MiB）。',
                          ),
                          Wrap(
                            children: [
                              for (final file in agent.draftFiles)
                                InputChip(
                                  avatar: const Icon(
                                    Icons.attach_file,
                                    size: 14,
                                  ),
                                  label: Text(p.basename(file)),
                                  onDeleted: () => agent.removeFile(file),
                                ),
                            ],
                          ),
                        ],
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            IconButton(
                              tooltip: focus == null
                                  ? '选择项目或任务后添加附件'
                                  : '添加任务附件',
                              icon: const Icon(Icons.attach_file),
                              onPressed: focus == null ? null : pickFiles,
                            ),
                            Expanded(
                              child: Focus(
                                onKeyEvent: (_, event) {
                                  if (event is! KeyDownEvent ||
                                      event.logicalKey !=
                                          LogicalKeyboardKey.enter ||
                                      HardwareKeyboard
                                          .instance
                                          .isShiftPressed ||
                                      agent.draft.value.composing.isValid) {
                                    return KeyEventResult.ignored;
                                  }
                                  send();
                                  return KeyEventResult.handled;
                                },
                                child: TextField(
                                  controller: agent.draft,
                                  focusNode: input,
                                  minLines: 1,
                                  maxLines: 6,
                                  keyboardType: TextInputType.multiline,
                                  decoration: InputDecoration(
                                    border: InputBorder.none,
                                    enabledBorder: InputBorder.none,
                                    focusedBorder: InputBorder.none,
                                    filled: false,
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                      vertical: 11,
                                    ),
                                    isDense: true,
                                    hintText: focus == null
                                        ? '发送给智能体'
                                        : '发送到当前${agent.task == null ? "项目" : "任务"}',
                                  ),
                                ),
                              ),
                            ),
                            ValueListenableBuilder<TextEditingValue>(
                              valueListenable: agent.draft,
                              builder: (_, value, _) => IconButton.filled(
                                style: IconButton.styleFrom(
                                  backgroundColor: colors.onSurface,
                                  foregroundColor: colors.surface,
                                ),
                                onPressed: value.text.trim().isEmpty
                                    ? null
                                    : send,
                                tooltip: '发送给智能体',
                                icon: const Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 21,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({
    super.key,
    required this.entry,
    required this.elapsed,
    required this.onRecords,
    this.onQuote,
  });
  final AgentJson entry;
  final Duration? elapsed;
  final VoidCallback onRecords;
  final VoidCallback? onQuote;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dark = colors.brightness == Brightness.dark;
    final text = entry['text'] as String;
    if (entry['author'] == 'user') {
      return LayoutBuilder(
        builder: (_, size) => Align(
          alignment: Alignment.centerRight,
          child: Container(
            constraints: BoxConstraints(
              maxWidth: size.maxWidth * (size.maxWidth < 500 ? 0.88 : 0.72),
            ),
            margin: const EdgeInsets.only(top: 16, bottom: 28),
            decoration: BoxDecoration(
              color: dark ? const Color(0xff213e50) : const Color(0xffe6f3f9),
              borderRadius: BorderRadius.circular(21),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final ref in TaskAttachments.refs(entry))
                  Text(
                    '📎 ${ref['name']}',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                SelectableText(
                  text,
                  style: TextStyle(
                    fontSize: 15.5,
                    height: 1.55,
                    color: dark
                        ? const Color(0xffe3f3ff)
                        : const Color(0xff1d3449),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final seconds = elapsed?.inSeconds ?? 0;
    final status = entry['author'] == 'system'
        ? (onQuote == null ? '系统通知' : '任务报告')
        : seconds < 1
        ? '查看执行记录'
        : '用时 ${seconds >= 60 ? "${seconds ~/ 60}分" : ""}${seconds % 60}秒';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton(
            onPressed: onRecords,
            style: TextButton.styleFrom(
              foregroundColor: colors.onSurfaceVariant,
              padding: EdgeInsets.zero,
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(status, style: const TextStyle(fontSize: 13)),
                const Icon(Icons.chevron_right, size: 16),
              ],
            ),
          ),
          const SizedBox(height: 6),
          markdownView(
            text,
            codeToolbar: true,
            codeBackground: dark
                ? colors.surfaceContainerHigh
                : const Color(0xfff4f4f3),
          ),
          Row(
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                tooltip: '复制回复',
                color: colors.onSurfaceVariant,
                icon: const Icon(Icons.copy_outlined),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: text));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('已复制回复'),
                        duration: Duration(seconds: 1),
                      ),
                    );
                  }
                },
              ),
              if (onQuote != null)
                TextButton.icon(
                  onPressed: onQuote,
                  icon: const Icon(Icons.reply, size: 17),
                  label: const Text('引用此报告'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
