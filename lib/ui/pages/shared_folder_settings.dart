import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/shared_folder.dart';
import '../../state/app_state.dart';
import 'private_projects_page.dart';

class SharedFolderSettings extends StatelessWidget {
  const SharedFolderSettings({super.key});

  Future<void> _import(BuildContext context) async {
    final state = context.read<AppState>();
    bool config = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('导入本地数据'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '请选择可信的备份目录。旧版请选择内部存储下的 com.yimo.xchat/data。仅导入勾选的类别，同名文件跳过。技能和项目可能包含脚本，请确认来源。',
                ),
                CheckboxListTile(
                  value: config,
                  onChanged: (v) => update(() => config = v!),
                  title: const Text('同时恢复旧版 config.json'),
                  subtitle: const Text('将备份并替换本机配置，可能包含 API 密钥。'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('选择来源'),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    await SharedFolder.instance.restore(() async {
      await state.indexRepository.rebuild();
      await state.load();
    }, legacy: config);
  }

  @override
  Widget build(BuildContext context) {
    final service = SharedFolder.instance;
    return ListenableBuilder(
      listenable: service,
      builder: (context, _) {
        final enabled = service.ready && !service.busy;
        final selected = service.tree != null;
        final canSync = enabled && selected && service.groups.isNotEmpty;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 8),
            const Text(
              '主数据保存在应用内部，卸载前请先导出。旧版用户请先导入 com.yimo.xchat/data，再选择新的空目录存放副本。',
            ),
            const SizedBox(height: 8),
            Text(
              selected
                  ? '共享目录  ${Uri.parse(service.tree!).pathSegments.last}'
                  : '尚未授权共享目录',
            ),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: enabled ? () => service.select() : null,
                  child: Text(selected ? '更换目录' : '选择共享目录'),
                ),
                if (selected)
                  TextButton(
                    onPressed: enabled
                        ? () => service.select(disconnect: true)
                        : null,
                    child: const Text('解除授权'),
                  ),
              ],
            ),
            OutlinedButton(
              onPressed: enabled
                  ? () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const PrivateProjectsPage(),
                      ),
                    )
                  : null,
              child: const Text('管理私有项目工作目录'),
            ),
            const Text('同步与导入范围'),
            Wrap(
              spacing: 6,
              children: [
                for (final entry in shareGroups.entries)
                  FilterChip(
                    label: Text(entry.value),
                    selected: service.groups.contains(entry.key),
                    onSelected: enabled
                        ? (_) => service.toggle(entry.key)
                        : null,
                  ),
              ],
            ),
            const Text(
              '共享端新增或修改的文件会写回本机，请仅选择可信目录。会话和工作文件可能含敏感内容。应用配置、扩展密钥、运行日志不导出。',
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('自动双向同步'),
              subtitle: const Text('前台每 30 秒检查两端变化，切换应用时也会尝试同步。不会同步删除。'),
              value: service.automatic,
              onChanged: (canSync || enabled && service.automatic)
                  ? service.setAuto
                  : null,
            ),
            if (service.last != null)
              Text('上次检查  ${service.last.toString().split(".").first}'),
            if (service.busy) const LinearProgressIndicator(),
            if (service.status.isNotEmpty) Text(service.status),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: canSync ? service.sync : null,
                  child: const Text('立即同步'),
                ),
                OutlinedButton(
                  onPressed: enabled ? () => _import(context) : null,
                  child: const Text('从目录导入 / 旧版迁移'),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}
