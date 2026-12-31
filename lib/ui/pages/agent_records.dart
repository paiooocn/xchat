import 'package:flutter/material.dart';
import '../../data/agent_store.dart';
import '../../agent/prompts/prompt_store.dart';
import 'agent_prompt_diagnostics.dart';
import '../../models/agent_workspace.dart';
import '../../models/session.dart';

Future<void> editAgentMemory(
  BuildContext context,
  AgentStore store, {
  WorkProject? project,
  WorkTask? task,
}) async {
  var value = store.memory(projectId: project?.id, taskId: task?.id);
  final title = task != null
      ? '任务备注 · ${task.goal}'
      : project != null
      ? '项目记忆 · ${project.name}'
      : '全局记忆';
  final result = await showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              project == null
                  ? '用于后续全局对话和工作任务。'
                  : '仅用于该范围内后续工作。更换或解除目录关联会清除项目记忆。',
            ),
            const Text('内容会随请求发送给所选聊天模型，请勿填写密钥。'),
            TextFormField(
              initialValue: value,
              onChanged: (text) => value = text,
              maxLength: 1500,
              minLines: 3,
              maxLines: 8,
              decoration: const InputDecoration(hintText: '记录偏好或工作约定'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, ''),
          child: const Text('清除'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, value),
          child: const Text('保存'),
        ),
      ],
    ),
  );
  if (result == null) return;
  try {
    await store.saveMemory(
      result,
      projectId: project?.id,
      taskId: task?.id,
      version: project?.version,
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('记忆未保存：$e')));
    }
  }
}

Future<void> showAgentRecords(
  BuildContext context,
  AgentStore store, {
  String? taskId,
  String? sessionId,
}) async {
  final links = store.links
      .where(
        (l) =>
            (taskId == null || l.taskId == taskId) &&
            (sessionId == null || l.id == sessionId),
      )
      .toList()
      .reversed
      .toList();
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('执行记录'),
      content: SizedBox(
        width: 560,
        height: 480,
        child: ListView.builder(
          itemCount: links.length,
          itemBuilder: (context, i) {
            final link = links[i];
            final task = store.tasks
                .where((t) => t.id == link.taskId)
                .firstOrNull;
            final project = store.projects
                .where((p) => p.id == task?.projectId)
                .firstOrNull;
            final name = _recordName(link, task, project);
            return ListTile(
              title: Text(name),
              subtitle: Text(
                '${link.role == AgentRole.child
                    ? "子会话"
                    : link.previous != null
                    ? "接续会话"
                    : "原始会话"} · ${link.id.substring(0, 8)}\n${DateTime.parse(link.fields["createdAt"] as String).toLocal()}',
              ),
              onTap: () => showAgentSessionRecord(context, store, link.id),
            );
          },
        ),
      ),
      actions: [
        if (taskId != null)
          TextButton(
            onPressed: () => showPromptDiagnostics(
              context,
              PromptStore(store.paths.root).diagnostics(taskId),
            ),
            child: const Text('任务提示词版本'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

String _recordName(
  AgentSessionLink link,
  WorkTask? task,
  WorkProject? project,
) => task == null
    ? (link.role == AgentRole.global ? '全局对话' : '孤立会话')
    : '${project?.name ?? "未找到项目"} · ${task.goal} · ${task.id.substring(0, 6)}';

/// Opens an exact physical session without a second session-picker dialog.
Future<void> showAgentSessionRecord(
  BuildContext context,
  AgentStore store,
  String sessionId,
) async {
  final link = store.links.where((l) => l.id == sessionId).firstOrNull;
  if (link == null) return;
  final task = store.tasks.where((t) => t.id == link.taskId).firstOrNull;
  final project = store.projects
      .where((p) => p.id == task?.projectId)
      .firstOrNull;
  final name = _recordName(link, task, project);
  final record = store.read(link.id);
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      key: ValueKey('agent-record-detail-${link.id}'),
      title: Text('执行记录 · $name'),
      content: SizedBox(
        width: 600,
        height: 480,
        child: FutureBuilder<Session>(
          future: record,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const Text('无法读取此会话记录，原件已保留。');
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final phases = (task?.fields['phases'] as List? ?? const [])
                .where((p) => p['sessionId'] == link.id)
                .toList();
            final messages = snapshot.data!.conversation;
            if (messages.isEmpty && phases.isEmpty) return const Text('尚无执行消息');
            return ListView.builder(
              itemCount: messages.length + phases.length,
              itemBuilder: (context, j) {
                if (j < phases.length) {
                  final phase = phases[j];
                  final ids = (phase['capabilities'] as List).cast<String>();
                  final selection = phase['selection'] as Map?;
                  return ListTile(
                    leading: const Icon(Icons.account_tree_outlined),
                    title: Text('阶段 ${j + 1} · ${phase["phase"]}'),
                    subtitle: SelectableText(
                      [
                        if (phase['source'] != null) phase['source'],
                        ids.isEmpty ? '无附加能力' : ids.join('、'),
                        if (selection != null) ...[
                          '规划：${(selection['planner'] as List? ?? []).join('、')}',
                          if (selection['decision'] is List)
                            '决策：${(selection['decision'] as List).join('、')}',
                          if ((selection['derived'] as Map? ?? {}).isNotEmpty)
                            '自动派生：${(selection['derived'] as Map).entries.map((e) => "${e.key} ← ${e.value}").join('、')}',
                          if ((selection['missingRequired'] as Map? ?? {})
                              .isNotEmpty)
                            '缺少必需依赖：${(selection['missingRequired'] as Map).entries.map((e) => "${e.key}: ${(e.value as List).join('、')}").join('；')}',
                          if ((selection['missingOperations'] as List? ?? [])
                              .isNotEmpty)
                            '缺少操作能力：${(selection['missingOperations'] as List).join('、')}',
                          '实际成功回执：${(phase['verifiedCapabilities'] as List? ?? []).isEmpty ? "无" : (phase['verifiedCapabilities'] as List).join("、")}',
                        ],
                        for (final update
                            in (phase['supplements'] as List? ?? const []))
                          '\n${update["source"]}复核 ${(update["requested"] as List).join("、")} · ${(update["added"] as List).isEmpty ? "未新增" : "新增 ${(update["added"] as List).join("、")}"}',
                      ].join(' · '),
                    ),
                  );
                }
                final m = messages[j - phases.length];
                return ListTile(
                  title: Text(m.toolName ?? m.role.name),
                  subtitle: SelectableText(
                    [
                      ?m.content,
                      for (final call in m.toolCalls)
                        '${call.name} ${call.arguments}',
                    ].join('\n'),
                  ),
                );
              },
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => showPromptDiagnostics(
            context,
            PromptStore(store.paths.root).diagnostics(link.taskId ?? link.id),
            sessionId: link.id,
          ),
          child: const Text('提示词版本'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('返回'),
        ),
      ],
    ),
  );
}
