import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/node_runtime.dart';
import '../../models/session.dart';
import '../../models/session_message.dart';
import '../../skills/skill_runtime.dart';
import '../../skills/skill_store.dart';
import '../../skills/skill_security.dart';
import '../../skills/skill_zip.dart';
import '../../state/app_state.dart';
import '../../util/editor_launcher.dart';
import 'node_runtime_page.dart';
import 'skill_install_page.dart';

void _notify(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

Future<bool> _confirm(
  BuildContext context,
  String title,
  String body,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

Future<bool> confirmSkillChange(
  BuildContext context,
  Session session,
  List<String> next,
) async {
  final old = session.skills.toSet();
  final selected = next.toSet();
  if (setEquals(old, selected)) return false;
  if (!session.messages.any(
    (m) => m.role == MessageRole.user || m.role == MessageRole.assistant,
  )) {
    return true;
  }
  final tokens = session.contextTokens;
  return _confirm(
    context,
    '修改技能可能增加 Token 消耗',
    [
      '启用或禁用技能会修改系统提示词，可能导致已有的上下文缓存无法复用。下一次发送消息时，模型可能需要重新处理大量历史内容，增加输入费用和等待时间。',
      if (tokens != null && tokens > 0) '上次上下文约 $tokens Tokens',
      for (final name in selected.difference(old)) '＋ $name',
      for (final name in old.difference(selected)) '− $name',
      '建议在新建会话后、首次发送消息前设置好需要的技能。',
      '修改不会删除聊天记录，也不会自动发送消息。',
    ].join('\n\n'),
    '仍然修改',
  );
}

Future<void> configureSkills(
  BuildContext context,
  AppState app,
  String id,
) async {
  try {
    final session = await app.loadFullSession(id);
    if (!context.mounted) return;
    final provider = app.providerById(session.provider);
    final next = await pickSkills(
      context,
      session.skills,
      provider.specFor(session.model)?.toolCall == false
          ? 0
          : session.toolCallsLimit,
    );
    if (next == null ||
        !context.mounted ||
        !await confirmSkillChange(context, session, next)) {
      return;
    }
    if (!context.mounted) return;
    if (app.runningSessionIds.contains(id)) {
      _notify(context, '请等待当前回复完成后再修改技能');
      return;
    }
    final old = session.skills;
    session.skills = next;
    try {
      await app.persistSession(session);
    } catch (_) {
      session.skills = old;
      rethrow;
    }
    if (context.mounted) _notify(context, '已启用 ${next.length} 个技能，下次发送时生效');
  } catch (e) {
    if (context.mounted) _notify(context, '无法配置技能：$e');
  }
}

Future<List<String>?> pickSkills(
  BuildContext context,
  List<String> selected,
  int limit,
) => Navigator.push<List<String>>(
  context,
  MaterialPageRoute(
    builder: (_) => SkillsPage(initial: selected, limit: limit),
  ),
);

class SkillPickerTile extends StatelessWidget {
  const SkillPickerTile({
    super.key,
    required this.selected,
    required this.limit,
    required this.onChanged,
  });
  final List<String> selected;
  final int Function() limit;
  final ValueChanged<List<String>> onChanged;
  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: const Icon(Icons.auto_awesome_outlined),
    title: Text('技能 · 已选 ${selected.length}'),
    subtitle: Text(
      selected.isEmpty ? '按需加载操作指南' : selected.join('、'),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    ),
    trailing: const Icon(Icons.chevron_right),
    onTap: () async {
      final result = await pickSkills(context, selected, limit());
      if (result != null && context.mounted) onChanged(result);
    },
  );
}

class SkillsPage extends StatefulWidget {
  const SkillsPage({super.key, this.initial, this.limit});
  final List<String>? initial;
  final int? limit;
  @override
  State<SkillsPage> createState() => _SkillsPageState();
}

class _SkillsPageState extends State<SkillsPage> {
  late final store = SkillStore(context.read<AppState>().paths.skillsDir);
  late final selected = {...?widget.initial};
  bool get picking => widget.initial != null;
  SkillCatalog? catalog;
  String query = '';
  String? error;
  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final data = await store.checkedCatalog();
      if (mounted) {
        setState(() {
          catalog = data;
          error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> _action(String action, [String? id]) async {
    try {
      switch (action) {
        case 'audit':
          final result = await store.audit(id!);
          if (!mounted) return;
          await showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: Text('安全扫描 · $id'),
              content: SingleChildScrollView(child: SelectableText(result.report)),
              actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭'))],
            ),
          );
        case 'install':
          await Navigator.push<void>(
            context,
            MaterialPageRoute(builder: (_) => SkillInstallPage(store: store)),
          );
        case 'manage':
          await Navigator.push<void>(
            context,
            MaterialPageRoute(builder: (_) => const SkillsPage()),
          );
        case 'view':
        case 'copy':
        case 'new':
        case 'edit':
          final source = id == null
              ? '---\nname: my-skill\ndescription: 请说明技能用途和使用时机\n---\n\n# 操作指南\n'
              : await store.text(id);
          if (!mounted) return;
          await Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => _Editor(
                store: store,
                id: action == 'copy' ? null : id,
                readOnly: action == 'view',
                source: action == 'copy'
                    ? source.replaceFirst('name: $id', 'name: my-$id')
                    : source,
              ),
            ),
          );
        case 'zip':
          final picked = (await FilePicker.pickFiles(
            type: FileType.custom,
            allowedExtensions: ['zip'],
            dialogTitle: '导入技能 ZIP',
          )).firstOrNull;
          if (picked == null) return;
          if ((await picked.length() ?? 0) > maxSkillZipBytes) {
            throw const FormatException('技能包超过 32 MiB');
          }
          final name = await store.importZip(await picked.readAsBytes());
          if (mounted) _notify(context, '已导入技能 $name');
        case 'export':
          final bytes = await store.exportZip(id!);
          final uri = await FilePicker.saveFile(
            fileName: '$id.zip',
            bytes: bytes,
            mimeType: 'application/zip',
            dialogTitle: '导出技能及全部资源',
          );
          if (uri != null && mounted) _notify(context, '已导出 $id.zip');
          return;
        case 'file':
          final file = (await FilePicker.pickFiles()).firstOrNull?.path;
          if (file != null) await store.save(await File(file).readAsString());
        case 'folder':
          final path = await FilePicker.getDirectoryPath();
          if (path != null) await store.importFolder(path);
        case 'open':
          final dir = id == null ? store.root : (await store.folder(id)).path;
          final result = await openDirectory(dir);
          if (!result.ok && mounted) _notify(context, result.message);
        case 'delete':
          final app = context.read<AppState>();
          final count = [
            ...app.sessions,
            ...app.archivedSessions,
          ].where((s) => s.skills.contains(id)).length;
          final templates = app.templates
              .where((t) => t.skills.contains(id))
              .length;
          if (!await _confirm(
            context,
            '删除 $id？',
            '将永久删除整个技能目录及其资源。$count 个会话和 $templates 个模板引用了它，删除后${SkillStore.builtIns.contains(id) ? '将使用同名内置技能' : '会显示缺失'}。已有对话的缓存可能无法复用。',
            '删除',
          )) {
            return;
          }
          await (await store.folder(id!)).delete(recursive: true);
      }
      await _refresh();
    } catch (e) {
      if (mounted) _notify(context, e.toString());
    }
  }

  Widget _row(String id, SkillCatalog data) {
    final meta = data.entries[id];
    final description =
        meta?.description ?? data.errors[id] ?? '技能缺失，请重新导入或取消选择';
    final builtin = meta?.source == SkillSource.builtIn;
    final title = Text(builtin ? '$id · 内置' : id);
    final checked = selected.contains(id);
    if (picking) {
      return CheckboxListTile(
        value: checked,
        title: title,
        subtitle: Text(description),
        onChanged: !checked && (meta == null || widget.limit == 0)
            ? null
            : (v) => setState(() {
                if (v == true) {
                  selected.add(id);
                } else {
                  selected.remove(id);
                }
              }),
      );
    }
    return ListTile(
      leading: Icon(
        meta == null ? Icons.warning_amber : Icons.auto_awesome_outlined,
      ),
      title: title,
      subtitle: Text(description, maxLines: 3, overflow: TextOverflow.ellipsis),
      onTap: () => _action(builtin ? 'view' : 'edit', id),
      trailing: PopupMenuButton<String>(
        onSelected: (value) => _action(value, id),
        itemBuilder: (_) => builtin
            ? const [
                PopupMenuItem(value: 'view', child: Text('查看源码')),
                PopupMenuItem(value: 'copy', child: Text('复制为新技能')),
                PopupMenuItem(value: 'export', child: Text('导出 ZIP')),
              ]
            : const [
                PopupMenuItem(value: 'audit', child: Text('安全扫描')),
                PopupMenuItem(value: 'edit', child: Text('查看 / 编辑')),
                PopupMenuItem(value: 'export', child: Text('导出 ZIP')),
                PopupMenuItem(value: 'open', child: Text('打开目录')),
                PopupMenuItem(value: 'delete', child: Text('删除')),
              ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = catalog ?? SkillCatalog();
    final ids = {...?widget.initial, ...data.entries.keys, ...data.errors.keys}
        .where(
          (id) => '$id ${data.entries[id]?.description}'.toLowerCase().contains(
            query,
          ),
        )
        .toList();
    final note = skillNote(
      data.entries.values.where((m) => selected.contains(m.name)),
    );
    final estimate = note.runes.fold<int>(0, (n, c) => n + (c < 128 ? 1 : 4));
    return Scaffold(
      appBar: AppBar(
        title: Text(picking ? '会话技能' : '技能管理'),
        actions: [
          if (!picking && NodeRuntime.target != null)
            IconButton(
              icon: const Icon(Icons.terminal),
              tooltip: 'Node.js 工具',
              onPressed: () => Navigator.push<void>(
                context,
                MaterialPageRoute(builder: (_) => const NodeRuntimePage()),
              ),
            ),
          if (!picking)
            TextButton.icon(
              onPressed: () => _action('install'),
              icon: const Icon(Icons.chat_outlined),
              label: const Text('对话安装'),
            ),
          IconButton(
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
          ),
          if (picking)
            TextButton(
              onPressed: () => _action('manage'),
              child: const Text('管理技能'),
            )
          else
            PopupMenuButton<String>(
              onSelected: _action,
              tooltip: '导入与目录',
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'zip', child: Text('导入技能 ZIP')),
                PopupMenuItem(value: 'folder', child: Text('导入技能文件夹')),
                PopupMenuItem(value: 'file', child: Text('导入 SKILL.md')),
                PopupMenuItem(value: 'open', child: Text('打开技能目录')),
              ],
            ),
        ],
      ),
      floatingActionButton: picking
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _action('new'),
              icon: const Icon(Icons.add),
              label: const Text('新建技能'),
            ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: '搜索名称或描述',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) =>
                        setState(() => query = v.trim().toLowerCase()),
                  ),
                ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.only(bottom: 96),
                    children: [
                      if (widget.limit == 0)
                        const ListTile(
                          leading: Icon(Icons.info_outline),
                          title: Text('当前模型不支持工具调用或调用上限为 0。请切换模型或开启工具调用。'),
                        ),
                      if (error != null)
                        Text(error!)
                      else if (catalog == null)
                        const LinearProgressIndicator()
                      else if (ids.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            query.isNotEmpty
                                ? '没有匹配的技能'
                                : picking
                                ? '尚未安装技能，请先打开「管理技能」。'
                                : '新建技能，或从右上角菜单导入 ZIP、SKILL.md 或技能文件夹。',
                          ),
                        )
                      else
                        for (final id in ids) _row(id, data),
                    ],
                  ),
                ),
                if (picking && MediaQuery.viewInsetsOf(context).bottom == 0)
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '已选 ${selected.length} 个 · 提示词约 ${(estimate / 4).ceil()} Tokens\n正文按需加载，建议首次发送前设置',
                          ),
                        ),
                        TextButton(
                          onPressed: () => Navigator.pop(context),
                          child: const Text('取消'),
                        ),
                        FilledButton(
                          onPressed: () =>
                              Navigator.pop(context, selected.toList()..sort()),
                          child: const Text('应用'),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Editor extends StatefulWidget {
  const _Editor({
    required this.store,
    required this.id,
    required this.source,
    this.readOnly = false,
  });
  final bool readOnly;
  final SkillStore store;
  final String? id;
  final String source;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final controller = TextEditingController(text: widget.source);
  bool saving = false;
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => saving = true);
    try {
      final source = controller.text;
      SkillDefinition.parse(source);
      if (widget.id != null &&
          source != widget.source &&
          !await _confirm(
            context,
            '保存技能修改？',
            '修改描述会改变引用该技能的会话提示词，可能增加 Token 费用。已加载的正文仍保留在对话历史中。',
            '保存',
          )) {
        return;
      }
      await widget.store.save(source, editing: widget.id);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) _notify(context, e.toString());
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.id ?? '新建技能'),
      actions: [
        if (!widget.readOnly)
          TextButton(onPressed: saving ? null : _save, child: const Text('保存')),
      ],
    ),
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: TextField(
          readOnly: widget.readOnly,
          controller: controller,
          expands: true,
          minLines: null,
          maxLines: null,
          textAlignVertical: TextAlignVertical.top,
          decoration: const InputDecoration(
            labelText: 'SKILL.md',
            alignLabelWithHint: true,
            border: OutlineInputBorder(),
          ),
        ),
      ),
    ),
  );
}
