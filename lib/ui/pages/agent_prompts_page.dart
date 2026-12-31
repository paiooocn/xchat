import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/prompts/prompt_store.dart';

/// Views only template metadata and synthetic previews. The page never reads
/// work sessions, memory, provider settings, or the user's project files.
class AgentPromptsPage extends StatefulWidget {
  const AgentPromptsPage({super.key, required this.store});

  factory AgentPromptsPage.forRoot(String root) =>
      AgentPromptsPage(store: PromptStore(root));

  final PromptStore store;

  @override
  State<AgentPromptsPage> createState() => _AgentPromptsPageState();
}

const _modes = {'builtin': '使用内置', 'append': '追加自定义', 'replace': '替换模块'};
const _roles = {
  'global': '全局协调',
  'plan': '工作规划',
  'work': '工作执行',
  'inventory': '目录清点',
  'review': '独立复核',
};

String _label(String id) {
  final role = _roles[id];
  if (role != null) return role;
  final parts = id.split('.');
  if (parts.length == 2 && parts.last == 'boundary') {
    return '${_roles[parts.first] ?? parts.first} · 授权边界';
  }
  return const {
        'review.report': '复核报告',
        'work.pending': '后续阶段',
        'work.final': '末阶段验收',
        'work.remote': '远程能力决策',
        'work.local': '本地能力决策',
        'work.tools': '工具选择',
        'work.gap': '能力缺口',
        'work.recover': '异常接续',
        'work.state': '运行状态',
        'decision.project': '决策 · 项目选择',
        'decision.task': '决策 · 任务匹配',
        'decision.need': '决策 · 能力需求',
        'decision.primary': '决策 · 主专长',
        'decision.expertise': '决策 · 专长匹配',
        'decision.skill': '决策 · 技能与脚本',
        'decision.external': '决策 · 扩展能力',
        'decision.tool': '决策 · 工具匹配',
      }[id] ??
      id;
}

String _size(String value) {
  final chars = value.runes.length;
  final tokens = (utf8.encode(value).length / 3).ceil();
  return '$chars 字符 · 约 $tokens Token';
}

/// A bounded line diff: skip identical edges; show just the changed span.
String _diff(String before, String after) {
  if (before == after) return '内容相同';
  final a = before.isEmpty ? <String>[] : before.split('\n');
  final b = after.isEmpty ? <String>[] : after.split('\n');
  var i = 0, j = a.length, k = b.length;
  while (i < j && i < k && a[i] == b[i]) {
    i++;
  }
  while (j > i && k > i && a[j - 1] == b[k - 1]) {
    j--;
    k--;
  }
  return [
    '从第 ${i + 1} 行起：',
    for (final line in a.getRange(i, j)) '− $line',
    for (final line in b.getRange(i, k)) '+ $line',
  ].join('\n');
}

class _AgentPromptsPageState extends State<AgentPromptsPage> {
  late Future<(PromptSnapshot, List<String>)> _data;
  String _role = 'global';
  bool _pending = false, _remote = false, _repairing = false;
  bool _operating = false;

  Future<(PromptSnapshot, List<String>)> _load() async =>
      (await widget.store.current(), await widget.store.history());

  @override
  void initState() {
    super.initState();
    _data = _load();
  }

  Future<void> _action(Future<void> Function() operation) async {
    if (_operating) return;
    setState(() => _operating = true);
    try {
      await operation();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('操作失败：$error')));
      }
    } finally {
      if (mounted) setState(() => _operating = false);
    }
  }

  void _refresh() {
    if (mounted) {
      setState(() {
        _data = _load();
      });
    }
  }

  Future<void> _edit(PromptModule m, String? warning) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) =>
            _ModulePage(module: m, warning: warning, save: widget.store.save),
      ),
    );
    if (saved == true) _refresh();
  }

  Future<void> _transfer(bool importing) => _action(() async {
    final json = importing ? '' : await widget.store.exportConfig();
    if (!mounted) return;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _TransferPage(
          importing: importing,
          json: json,
          import: widget.store.importConfig,
        ),
      ),
    );
    if (saved == true) _refresh();
  });

  Future<void> _compare(String id, PromptSnapshot current) => _action(() async {
    final previous = await widget.store.revision(id);
    if (!mounted) return;
    final restore = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => _ComparePage(previous: previous, current: current),
      ),
    );
    if (restore == true) {
      await widget.store.rollback(id);
      _refresh();
    }
  });

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 3,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('系统提示词'),
        actions: [
          PopupMenuButton<String>(
            tooltip: '导入或导出配置',
            enabled: !_operating,
            onSelected: (s) => _transfer(s == 'import'),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'export', child: Text('导出配置 JSON')),
              PopupMenuItem(value: 'import', child: Text('导入配置 JSON')),
            ],
          ),
        ],
        bottom: const TabBar(
          tabs: [
            Tab(text: '模块'),
            Tab(text: '模拟预览'),
            Tab(text: '版本历史'),
          ],
        ),
      ),
      body: FutureBuilder<(PromptSnapshot, List<String>)>(
        future: _data,
        builder: (context, result) {
          if (result.hasError) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('读取提示词失败：${result.error}'),
                  TextButton(onPressed: _refresh, child: const Text('重试')),
                ],
              ),
            );
          }
          if (!result.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final (s, history) = result.requireData;
          return TabBarView(
            children: [
              ListView(
                children: [
                  ListTile(
                    title: Text('资源包 ${s.packageVersion}'),
                    subtitle: Text('当前版本：${s.revision}'),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Text('建议追加自定义。更改适用于新任务；提示词不会扩大工具或目录权限。'),
                  ),
                  for (final w in s.warnings.entries)
                    ListTile(
                      leading: const Icon(Icons.warning_amber_outlined),
                      title: Text(w.key),
                      subtitle: Text(w.value),
                    ),
                  for (final m in s.modules.values)
                    ListTile(
                      key: ValueKey('module:${m.id}'),
                      title: Text(_label(m.id)),
                      subtitle: Text(
                        '${m.id} · ${m.layer} · v${m.version} · ${m.editable ? _modes[m.mode] ?? m.mode : "内置只读"}',
                      ),
                      trailing: Icon(
                        m.editable ? Icons.edit_outlined : Icons.lock_outline,
                      ),
                      onTap: () => _edit(m, s.warnings[m.id]),
                    ),
                ],
              ),
              _preview(s),
              ListView(
                children: [
                  const ListTile(
                    title: Text('保存的配置版本'),
                    subtitle: Text('选择一个版本，与当前定制比较后可回退。不会改变已启动任务的固定版本。'),
                  ),
                  if (history.isEmpty) const ListTile(title: Text('暂无历史版本')),
                  for (final id in history)
                    ListTile(
                      title: Text(id),
                      subtitle: id == s.revision ? const Text('当前版本') : null,
                      trailing: const Icon(Icons.compare_arrows),
                      onTap: _operating ? null : () => _compare(id, s),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    ),
  );

  Widget _preview(PromptSnapshot s) {
    final parts = s.preview(
      _role,
      pending: _pending,
      remote: _remote,
      repairing: _repairing,
    );
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          '模拟上下文（本地预览，不发送请求）',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        const Text('仅使用示例值，不读取真实项目、记忆或凭据。Token 为按文本长度计算的近似值。'),
        DropdownButton<String>(
          value: _role,
          isExpanded: true,
          onChanged: (r) {
            if (r != null) setState(() => _role = r);
          },
          items: [
            for (final r in _roles.entries)
              DropdownMenuItem(value: r.key, child: Text(r.value)),
          ],
        ),
        if (_role == 'work')
          Wrap(
            spacing: 6,
            children: [
              FilterChip(
                label: const Text('有后续阶段'),
                selected: _pending,
                onSelected: (v) => setState(() => _pending = v),
              ),
              FilterChip(
                label: const Text('远程决策'),
                selected: _remote,
                onSelected: (v) => setState(() => _remote = v),
              ),
              FilterChip(
                label: const Text('能力补充'),
                selected: _repairing,
                onSelected: (v) => setState(() => _repairing = v),
              ),
            ],
          ),
        const Divider(),
        Text('组合预览 · ${_size(parts.map((e) => e.value).join('\n'))}'),
        for (final e in parts)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(e.key),
            subtitle: SelectableText(e.value),
          ),
      ],
    );
  }
}

class _ModulePage extends StatefulWidget {
  const _ModulePage({
    required this.module,
    required this.warning,
    required this.save,
  });
  final PromptModule module;
  final String? warning;
  final Future<void> Function(String id, String mode, String text) save;
  @override
  State<_ModulePage> createState() => _ModulePageState();
}

class _ModulePageState extends State<_ModulePage> {
  late String mode = _modes.containsKey(widget.module.mode)
      ? widget.module.mode
      : 'builtin';
  late final _editor = TextEditingController(text: widget.module.custom);
  String get draft => _editor.text;
  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  void _trySuggestion() {
    final suggestion = widget.module.suggestion;
    if (suggestion.isEmpty) return;
    setState(() {
      mode = 'append';
      if (!draft.contains(suggestion)) {
        final next = draft.isEmpty ? suggestion : '$draft\n$suggestion';
        _editor.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: next.length),
        );
      }
    });
  }

  bool saving = false;
  String? error;
  Future<void> _submit(String newMode) async {
    if (saving) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.save(
        widget.module.id,
        newMode,
        newMode == 'builtin' ? '' : draft,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e.toString();
          saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.module;
    return Scaffold(
      appBar: AppBar(title: Text(m.id)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('${m.layer} · 内置 v${m.version} · ${m.editable ? "可定制" : "只读"}'),
          Text('可用变量：${m.variables.isEmpty ? "无" : m.variables.join("、")}'),
          if (widget.warning != null)
            Text(
              widget.warning!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ExpansionTile(
            title: const Text('当前内置原文'),
            initiallyExpanded: !m.editable,
            children: [SelectableText(m.text)],
          ),
          if (m.mode != 'builtin' && m.baseText != m.text)
            ExpansionTile(
              title: const Text('内置版本更新：查看上游差异'),
              children: [SelectableText(_diff(m.baseText, m.text))],
            ),
          if (m.editable) ...[
            if (m.suggestion.isNotEmpty)
              OutlinedButton.icon(
                onPressed: saving ? null : _trySuggestion,
                icon: const Icon(Icons.lightbulb_outline),
                label: const Text('试用建议追加（保存后生效）'),
              ),
            DropdownButton<String>(
              value: mode,
              items: [
                for (final e in _modes.entries)
                  DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
              onChanged: saving
                  ? null
                  : (v) {
                      if (v != null) setState(() => mode = v);
                    },
            ),
            if (mode != 'builtin')
              TextFormField(
                controller: _editor,
                minLines: 5,
                maxLines: 12,
                decoration: const InputDecoration(
                  labelText: '自定义模板（勿填入凭据或项目资料）',
                ),
                enabled: !saving,
                onChanged: (_) => setState(() {}),
              ),
            if (mode != 'builtin') Text(_size(draft)),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: saving ? null : () => _submit(mode),
                  child: const Text('保存'),
                ),
                if (m.mode != 'builtin')
                  TextButton(
                    onPressed: saving ? null : () => _submit('builtin'),
                    child: const Text('恢复默认'),
                  ),
              ],
            ),
          ],
          const Divider(),
          const Text('当前生效内容（已保存）'),
          SelectableText(m.effective),
        ],
      ),
    );
  }
}

class _TransferPage extends StatefulWidget {
  const _TransferPage({
    required this.importing,
    required this.json,
    required this.import,
  });
  final bool importing;
  final String json;
  final Future<void> Function(String) import;
  @override
  State<_TransferPage> createState() => _TransferPageState();
}

class _TransferPageState extends State<_TransferPage> {
  String draft = '';
  String? error;
  bool saving = false;
  Future<void> _apply() async {
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.import(draft);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.importing ? '导入配置 JSON' : '导出配置 JSON')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('仅交换自定义模板配置，不含任务、记忆、凭据或完整模型请求。分享前请检查自定义文本。'),
        if (widget.importing) ...[
          const Text('应用后将替换当前数据目录的定制配置。可在版本历史中回退。'),
          TextField(
            minLines: 6,
            maxLines: 15,
            enabled: !saving,
            decoration: const InputDecoration(labelText: '粘贴配置 JSON'),
            onChanged: (v) => setState(() => draft = v),
          ),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          FilledButton(
            onPressed: saving || draft.trim().isEmpty ? null : _apply,
            child: const Text('校验并应用配置'),
          ),
        ] else ...[
          SelectableText(widget.json),
          OutlinedButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: widget.json));
              if (context.mounted) {
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(const SnackBar(content: Text('已复制配置')));
              }
            },
            child: const Text('复制配置 JSON'),
          ),
        ],
      ],
    ),
  );
}

class _ComparePage extends StatelessWidget {
  const _ComparePage({required this.previous, required this.current});
  final PromptSnapshot previous, current;
  @override
  Widget build(BuildContext context) {
    final ids = {...previous.modules.keys, ...current.modules.keys};
    final changed = ids.where((id) {
      final old = previous.modules[id], now = current.modules[id];
      return old?.mode != now?.mode ||
          old?.effective != now?.effective ||
          old?.custom != now?.custom;
    }).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('版本差异')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('历史：${previous.revision}\n当前：${current.revision}'),
          const Text('以下按「当前 → 选定历史版本」比较已保存的内容。回退会恢复历史定制；内置模板仍随当前资源包更新。'),
          if (changed.isEmpty) const ListTile(title: Text('没有模块差异')),
          for (final id in changed)
            ExpansionTile(
              title: Text(id),
              subtitle: Text(
                '${_modes[current.modules[id]?.mode] ?? "无"} → ${_modes[previous.modules[id]?.mode] ?? "无"}',
              ),
              children: [
                SelectableText(
                  _diff(
                    current.modules[id]?.effective ?? '',
                    previous.modules[id]?.effective ?? '',
                  ),
                ),
              ],
            ),
          FilledButton(
            onPressed: previous.revision == current.revision
                ? null
                : () => Navigator.pop(context, true),
            child: const Text('回退到此版本'),
          ),
        ],
      ),
    );
  }
}
