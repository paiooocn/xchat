import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import '../../state/app_state.dart';
import 'agent_records.dart';
import 'agent_overview_page.dart';
import '../widgets/agent_limits_settings.dart';
import 'agent_thread.dart';
import '../../models/agent_workspace.dart';

class AgentPanel extends StatelessWidget {
  const AgentPanel({super.key, this.sidebar = false});
  final bool sidebar;
  @override
  Widget build(BuildContext context) {
    final agent = context.read<AppState>().agent;
    return ListenableBuilder(
      listenable: agent,
      builder: (context, _) {
        final store = agent.store;
        if (store == null) {
          return Center(
            child: agent.error == null
                ? const CircularProgressIndicator()
                : Text(agent.error!),
          );
        }
        Future<void> directory({String? id, bool unlink = false}) async {
          try {
            final path = unlink
                ? null
                : await FilePicker.getDirectoryPath(dialogTitle: '关联已有工作目录');
            if (!unlink && path == null) return;
            if (id == null) {
              await store.linkProject(p.basename(path!), path);
            } else {
              await store.changeDirectory(id, path);
            }
            agent.select();
          } catch (e) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text('无法更改关联：$e')));
            }
          }
        }

        Future<void> addManaged() async {
          String name = '';
          final label = await showDialog<String>(
            context: context,
            builder: (dialog) => AlertDialog(
              title: const Text('新建托管项目'),
              content: TextField(
                autofocus: true,
                maxLength: 120,
                onChanged: (text) => name = text,
                decoration: const InputDecoration(
                  labelText: '项目名称',
                  helperText: '在 XChat 数据目录创建独立工作区；解除关联不会删除文件。',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, name.trim()),
                  child: const Text('创建'),
                ),
              ],
            ),
          );
          if (label == null || !context.mounted) return;
          try {
            final id = await store.createManagedProject(label);
            agent.select(
              store.projects.singleWhere((project) => project.id == id),
            );
          } catch (e) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text('未创建托管项目：$e')));
            }
          }
        }

        Future<void> archiveManaged(
          WorkProject project, {
          bool restore = false,
        }) async {
          final app = context.read<AppState>();
          final ok = await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
              title: Text(restore ? '恢复托管项目' : '归档托管项目'),
              content: SelectableText(
                '${project.name}\n${project.root}\n'
                '${store.tasks.where((task) => task.projectId == project.id).length} 项工作记录\n'
                '${restore ? "恢复项目入口，不会重新执行任务。" : "隐藏该项目入口，保留原目录、成果和历史；存在活动任务或其他引用时不能归档。"}',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: Text(restore ? '恢复' : '确认归档'),
                ),
              ],
            ),
          );
          if (ok != true || !context.mounted) return;
          try {
            await store.archiveManaged(
              project.id,
              expectedVersion: project.version,
              restore: restore,
              otherRoots: [
                for (final p in [...app.projects, ...app.archivedProjects])
                  p.sandbox,
                for (final s in [...app.sessions, ...app.archivedSessions])
                  s.sandbox,
              ],
            );
            agent.select();
          } catch (e) {
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(SnackBar(content: Text('操作未完成：$e')));
            }
          }
        }

        final projects = store.projects.where((p) => p.linked);
        final active = store.tasks.where((t) => t.active);
        if (sidebar) {
          final checkedId = agent.task == null ? agent.project?.id : null;
          final q = agent.sidebarSearch.text.trim().toLowerCase();
          bool found(String? text) => (text ?? '').toLowerCase().contains(q);
          final matchingProjects = q.isEmpty
              ? <WorkProject>[]
              : projects.where((p) => found(p.name) || found(p.root)).toList();
          final matchingTasks = q.isEmpty
              ? <WorkTask>[]
              : store.tasks
                    .where(
                      (t) =>
                          found(t.goal) ||
                          found(t.id) ||
                          found(t.fields['phase'] as String?) ||
                          found(t.fields['result'] as String?),
                    )
                    .toList();
          final Iterable<AgentJson> matchingRecords = q.isEmpty
              ? const <AgentJson>[]
              : store.timeline
                    .where(
                      (e) =>
                          e['workTaskId'] != null &&
                          e['author'] == 'system' &&
                          found(e['text'] as String?),
                    )
                    .toList()
                    .reversed;
          return ListView(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: TextField(
                  controller: agent.sidebarSearch,
                  onChanged: (_) => agent.refresh(),
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search),
                    hintText: '搜索项目、任务、工作记录',
                    suffixIcon: q.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清除智能体搜索',
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              agent.sidebarSearch.clear();
                              agent.refresh();
                            },
                          ),
                  ),
                ),
              ),
              if (q.isNotEmpty) ...[
                if (matchingProjects.isEmpty &&
                    matchingTasks.isEmpty &&
                    matchingRecords.isEmpty)
                  const ListTile(title: Text('没有匹配的项目、任务或工作记录')),
                for (final project in matchingProjects)
                  ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: Text(project.name),
                    subtitle: Text(project.root),
                    onTap: () => agent.select(project),
                  ),
                for (final t in matchingTasks)
                  ListTile(
                    leading: const Icon(Icons.task_alt),
                    title: Text(t.goal),
                    subtitle: Text(
                      '${store.projects.firstWhere((p) => p.id == t.projectId).name} · ${t.id.substring(0, 6)}',
                    ),
                    onTap: () => showAgentRecords(context, store, taskId: t.id),
                  ),
                for (final e in matchingRecords)
                  ListTile(
                    leading: const Icon(Icons.history),
                    title: Text(
                      e['text'] as String,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => showAgentRecords(
                      context,
                      store,
                      taskId: e['workTaskId'] as String,
                    ),
                  ),
              ] else ...[
                ListTile(
                  leading: const Icon(Icons.forum_outlined),
                  title: const Text('全局对话'),
                  selected: agent.project == null,
                  onTap: () => agent.select(),
                ),
                ListTile(
                  key: const ValueKey('agent-overview-entry-sidebar'),
                  leading: const Icon(Icons.account_tree_outlined),
                  title: const Text('智能体全貌'),
                  subtitle: const Text('会话树 · 任务状态'),
                  onTap: () => showAgentOverview(context, agent),
                ),
                if (store.damagedSessions.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.warning_amber),
                    title: Text('${store.damagedSessions.length} 份会话记录不可读'),
                    subtitle: const Text('原件已保留，可在执行记录中查看。'),
                    onTap: () => showAgentRecords(context, store),
                  ),
                ListTile(
                  leading: const Icon(Icons.history),
                  title: const Text('执行记录'),
                  onTap: () => showAgentRecords(context, store),
                ),
                ListTile(
                  leading: const Icon(Icons.bookmark_outline),
                  title: const Text('全局记忆'),
                  onTap: () => editAgentMemory(context, store),
                ),
                ListTile(
                  leading: const Icon(Icons.speed),
                  title: const Text('运行限额'),
                  onTap: () async {
                    await editAgentLimits(context, store);
                    agent.manager?.schedule();
                    agent.refresh();
                  },
                ),
                if (active.isNotEmpty) const ListTile(title: Text('正在进行')),
                for (final t in active)
                  Builder(
                    builder: (_) {
                      final p = store.projects.singleWhere(
                        (p) => p.id == t.projectId,
                      );
                      return ListTile(
                        title: Text('${p.name} · ${t.goal}'),
                        subtitle: Text(
                          agent.manager?.resourceWaitLabel(t) ??
                              (switch (t.status) {
                                WorkStatus.waitingApproval => '等待审批',
                                WorkStatus.running =>
                                  t.fields['phase'] == null
                                      ? '执行中'
                                      : '执行中 · ${t.fields["phase"]}',
                                WorkStatus.queued => '排队中',
                                WorkStatus.waitingResource =>
                                  t.fields['waitReason'] == 'directory'
                                      ? '等待原目录恢复'
                                      : t.fields['dependsOn'] == null
                                      ? '等待资源'
                                      : '等待前置任务 ${(t.fields['dependsOn'] as String).substring(0, 6)}',
                                WorkStatus.interrupted => '执行中断',
                                WorkStatus.paused => '已暂停',
                                WorkStatus.waitingInput => '等待确认',
                                _ => t.status.name,
                              }),
                        ),
                        trailing: PopupMenuButton<WorkStatus>(
                          tooltip: '任务操作',
                          itemBuilder: (_) => [
                            if (t.status == WorkStatus.waitingResource &&
                                t.fields['waitReason'] == 'directory')
                              const PopupMenuItem(
                                value: WorkStatus.queued,
                                child: Text('重新检查目录'),
                              ),
                            if ([
                              WorkStatus.running,
                              WorkStatus.queued,
                              WorkStatus.waitingResource,
                              WorkStatus.waitingApproval,
                            ].contains(t.status))
                              const PopupMenuItem(
                                value: WorkStatus.paused,
                                child: Text('暂停'),
                              )
                            else
                              const PopupMenuItem(
                                value: WorkStatus.queued,
                                child: Text('恢复'),
                              ),
                            const PopupMenuItem(
                              value: WorkStatus.cancelled,
                              child: Text('取消任务'),
                            ),
                          ],
                          onSelected: (action) async {
                            try {
                              String? nextStep;
                              if (action == WorkStatus.queued &&
                                  t.needsEffectReview) {
                                var input = '';
                                nextStep = await showDialog<String>(
                                  context: context,
                                  builder: (ctx) => AlertDialog(
                                    title: const Text('核对上次操作'),
                                    content: TextField(
                                      maxLength: 1600,
                                      decoration: const InputDecoration(
                                        labelText: '核对实际结果后，请填写下一步（不重放旧操作）',
                                      ),
                                      onChanged: (s) => input = s,
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(ctx),
                                        child: const Text('暂不恢复'),
                                      ),
                                      FilledButton(
                                        onPressed: () =>
                                            Navigator.pop(ctx, input.trim()),
                                        child: const Text('按新要求恢复'),
                                      ),
                                    ],
                                  ),
                                );
                                if (nextStep == null || nextStep.isEmpty) {
                                  return;
                                }
                              }
                              await agent.manager?.control(
                                t,
                                action,
                                reviewedNextStep: nextStep,
                              );
                            } catch (e) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(
                                  context,
                                ).showSnackBar(SnackBar(content: Text('$e')));
                              }
                            }
                          },
                        ),
                        onTap: () => agent.select(p, t),
                      );
                    },
                  ),
                ListTile(
                  title: const Text('工作项目'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: '新建托管项目',
                        onPressed: addManaged,
                        icon: const Icon(Icons.create_new_folder_outlined),
                      ),
                      IconButton(
                        tooltip: '关联已有工作目录',
                        onPressed: () => directory(),
                        icon: const Icon(Icons.add_link),
                      ),
                    ],
                  ),
                ),
                for (final p in projects)
                  ExpansionTile(
                    key: ValueKey(p.id),
                    leading: IconButton(
                      tooltip: checkedId == p.id
                          ? '取消选中项目：${p.name}'
                          : '选中项目：${p.name}',
                      isSelected: checkedId == p.id,
                      icon: const Icon(Icons.check_circle_outline),
                      selectedIcon: Icon(
                        Icons.check_circle,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                      onPressed: () =>
                          agent.select(checkedId == p.id ? null : p),
                    ),
                    title: Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(
                      p.root,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    children: [
                      ListTile(
                        title: const Text('项目记忆'),
                        onTap: () =>
                            editAgentMemory(context, store, project: p),
                      ),
                      ListTile(
                        title: Text(
                          p.needsReauthorization
                              ? '重新确认目录授权'
                              : p.managed
                              ? 'XChat 托管目录'
                              : '重新定位',
                        ),
                        subtitle: p.managed ? SelectableText(p.root) : null,
                        onTap: p.managed ? null : () => directory(id: p.id),
                      ),
                      if (p.managed)
                        ListTile(
                          title: const Text('归档托管项目（保留文件）'),
                          onTap: () => archiveManaged(p),
                        )
                      else
                        ListTile(
                          title: const Text('解除关联（保留文件）'),
                          onTap: () => directory(id: p.id, unlink: true),
                        ),
                      for (final t in store.tasks.where(
                        (t) => t.projectId == p.id,
                      ))
                        ListTile(
                          title: Text('${t.goal} · ${t.id.substring(0, 6)}'),
                          subtitle: t.fields['phase'] == null
                              ? null
                              : Text(
                                  '阶段 · ${t.fields["phase"]}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                          trailing: IconButton(
                            tooltip: '任务备注',
                            icon: const Icon(Icons.edit_note),
                            onPressed: () => editAgentMemory(
                              context,
                              store,
                              project: p,
                              task: t,
                            ),
                          ),
                          onTap: () => agent.select(p, t),
                        ),
                    ],
                  ),
                if (store.projects.any(
                  (p) =>
                      p.managed && !p.linked && p.fields['archivedAt'] != null,
                ))
                  const ListTile(title: Text('已归档托管项目')),
                for (final p in store.projects.where(
                  (p) =>
                      p.managed && !p.linked && p.fields['archivedAt'] != null,
                ))
                  ListTile(
                    title: Text(p.name),
                    subtitle: Text(p.root),
                    trailing: TextButton(
                      onPressed: () => archiveManaged(p, restore: true),
                      child: const Text('恢复项目'),
                    ),
                  ),
              ],
            ],
          );
        }
        return AgentThread(agent: agent, store: store);
      },
    );
  }
}
