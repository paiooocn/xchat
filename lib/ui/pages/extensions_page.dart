import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:provider/provider.dart';

import '../../agent/mcp/extension_hub.dart';
import '../../models/extension_app.dart';
import '../../models/extension_http.dart';
import '../../models/http_api_doc_import.dart';
import '../../models/mcp_config_import.dart';
import '../../models/session.dart';
import '../../state/app_state.dart';
import '../theme/app_fonts.dart';
import '../widgets/confirm_dialog.dart';

/// 「扩展应用」管理页：外部 API / MCP 的接入点。
///
/// 一页回答三个问题：**接了什么**（列表）、**怎么鉴权**（环境变量槽位）、
/// **给了模型什么**（工具表 + 发给 Agent 的说明）。设计正文
/// `docs/EXTENSION_APPS_DESIGN.md`，画板 `docs/mockups/extension_apps.html`。
///
/// 密钥纪律（本页只碰名字，永不碰值）：
/// * 值一律掩码显示，复制按钮复制的是**变量名**；
/// * 导出只带定义（`${VAR}` 引用），不含任何值；
/// * 「同步工具清单」拿到的说明也先过一遍脱敏再存盘。
class ExtensionsPage extends StatefulWidget {
  const ExtensionsPage({super.key, this.initialSelectedId});

  /// 从会话「去配置」等入口进来时预选中的扩展。
  final String? initialSelectedId;

  @override
  State<ExtensionsPage> createState() => _ExtensionsPageState();
}

class _ExtensionsPageState extends State<ExtensionsPage> {
  final TextEditingController _search = TextEditingController();
  String _filter = 'all';
  String? _selectedId;

  /// 窄屏（<1100）没有常驻右栏：点行进 push 的详情页。
  static const double _splitMinWidth = 1100;

  @override
  void initState() {
    super.initState();
    _selectedId = widget.initialSelectedId;
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<ExtensionApp> _visible(List<ExtensionApp> apps) {
    final query = _search.text.trim().toLowerCase();
    return apps.where((app) {
      if (_filter == 'enabled' && !app.enabled) return false;
      if (_filter == 'http' && app.kind != ExtensionKind.httpApi) return false;
      if (_filter == 'mcp' && app.kind == ExtensionKind.httpApi) return false;
      if (query.isEmpty) return true;
      if (app.name.toLowerCase().contains(query)) return true;
      if (app.slug.toLowerCase().contains(query)) return true;
      return app.tools.any((tool) => tool.name.toLowerCase().contains(query));
    }).toList();
  }

  /// 导出前的脱敏说明弹窗（I5）：「N 个密钥值不会被导出」。
  Future<void> _confirmExport(AppState state) async {
    final secretSlots = <String>{
      for (final app in state.extensions)
        for (final slot in app.slots)
          if (slot.isSecret) slot.name,
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('ext-export-dialog'),
        title: const Text('导出扩展定义'),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '将导出 ${state.extensions.length} 个扩展定义（工具清单 / 槽位声明 / '
                'URL 与 Header 模板）。',
              ),
              const SizedBox(height: 8),
              Text(
                '${secretSlots.length} 个密钥槽位只有名称与 \${VAR} 引用，'
                '**不会导出任何值**（值只在本机保管库或系统环境变量里）。',
                key: const Key('ext-export-note'),
                style: const TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 6),
              Text(
                secretSlots.isEmpty ? '当前没有密钥槽位。' : '密钥槽位：${secretSlots.join(' / ')}',
                style: const TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const Key('ext-export-cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('ext-export-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('导出'),
          ),
        ],
      ),
    );
    if (ok == true && mounted) await _export(state);
  }

  /// 从 `mcp.json` 导入（含明文密钥提取向导）。
  Future<void> _importMcpJson(AppState state) async {
    final imported = await showDialog<int>(
      context: context,
      builder: (_) => _McpImportDialog(state: state),
    );
    if (imported != null && imported > 0 && mounted) {
      setState(() {});
    }
  }

  /// 从「给 Agent 的接口接入文档」创建 HTTP API 封装（E3 补）。
  Future<void> _importHttpDoc(AppState state) async {
    final doc = await showDialog<HttpApiDocImport>(
      context: context,
      builder: (_) => const _HttpDocImportDialog(),
    );
    if (doc == null || !mounted) return;
    final created = await state.createExtension(doc.toApp());
    for (final secret in doc.secrets) {
      await state.setExtensionSlotValue(secret.varName, secret.value);
    }
    if (!mounted) return;
    setState(() => _selectedId = created.id);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已创建扩展「${created.name}」：${doc.tools.length} 个接口（默认不启用，去工具表勾选）'
          '${doc.secrets.isEmpty ? '' : '；${doc.secrets.length} 个密钥已存入本机保管库'}',
        ),
      ),
    );
  }

  Future<void> _openEditor([ExtensionApp? existing]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => ExtensionEditorPage(existing: existing)),
    );
    if (saved == true && existing != null && mounted) {
      setState(() => _selectedId = existing.id);
    }
  }

  Future<void> _export(AppState state) async {
    try {
      final payload = extensionExportPayload(state.extensions);
      final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(payload));
      final slotCount = state.extensions
          .expand((app) => app.slots.where((slot) => slot.isSecret))
          .length;
      final uri = await FilePicker.saveFile(
        fileName: 'xchat-extensions.json',
        bytes: bytes,
        mimeType: 'application/json',
        dialogTitle: '导出扩展定义（不含任何密钥值）',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            uri == null
                ? '已取消导出'
                : '已导出 ${uri.path}（只含 \${VAR} 引用，$slotCount 个密钥值未被导出）',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('导出失败：$error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final hub = state.extensionHub;
    return ChangeNotifierProvider<ExtensionHub>.value(
      value: hub,
      child: Scaffold(
        key: const Key('extensions-page'),
        appBar: AppBar(
          title: const Text('扩展应用'),
          actions: [
            IconButton(
              key: const Key('extension-http-doc-prompt'),
              tooltip: '给 Agent 的接口接入文档编写提示词',
              icon: const Icon(Icons.article_outlined),
              onPressed: () => showHttpApiDocAgentPromptDialog(context),
            ),
            PopupMenuButton<String>(
              key: const Key('extension-import-menu'),
              tooltip: '导入',
              icon: const Icon(Icons.file_upload_outlined),
              onSelected: (value) {
                if (value == 'mcp_json') _importMcpJson(state);
                if (value == 'http_doc') _importHttpDoc(state);
              },
              itemBuilder: (_) => const [
                PopupMenuItem(
                  value: 'mcp_json',
                  child: Text('从 MCP 配置导入（mcp.json）'),
                ),
                PopupMenuItem(
                  value: 'http_doc',
                  child: Text('从接口文档创建（HTTP API 封装）'),
                ),
              ],
            ),
            IconButton(
              key: const Key('extension-export'),
              tooltip: '导出扩展定义（不含密钥值）',
              icon: const Icon(Icons.download_outlined),
              onPressed: state.extensions.isEmpty ? null : () => _confirmExport(state),
            ),
            IconButton(
              key: const Key('extension-new'),
              tooltip: '新建扩展应用',
              icon: const Icon(Icons.add),
              onPressed: () => _openEditor(),
            ),
          ],
        ),
        body: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= _splitMinWidth;
            final apps = _visible(hub.apps);
            final keeps =
                _selectedId != null && hub.apps.any((app) => app.id == _selectedId);
            final currentId = keeps ? _selectedId : (apps.isEmpty ? null : apps.first.id);
            final selected = currentId == null
                ? <ExtensionApp>[]
                : hub.apps.where((app) => app.id == currentId).toList();
            final detail = selected.isEmpty
                ? _EmptyPane(onCreate: () => _openEditor())
                : ExtensionDetailView(
                    key: ValueKey(selected.first.id),
                    app: selected.first,
                  );
            final list = _ExtensionList(
              apps: apps,
              all: hub.apps,
              hidden: apps.length != hub.apps.length,
              compact: !wide,
              search: _search,
              filter: _filter,
              selectedId: wide ? (selected.isEmpty ? null : selected.first.id) : null,
              onSearch: () => setState(() {}),
              onFilter: (value) => setState(() => _filter = value),
              onTap: (app) {
                if (wide) {
                  setState(() => _selectedId = app.id);
                } else {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ChangeNotifierProvider<ExtensionHub>.value(
                        value: hub,
                        child: ExtensionDetailPage(app: app),
                      ),
                    ),
                  );
                }
              },
            );
            if (!wide) return list;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 300, child: list),
                const VerticalDivider(width: 1),
                Expanded(child: detail),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 左列：搜索 + 筛选 chips + 扩展行。
class _ExtensionList extends StatelessWidget {
  const _ExtensionList({
    required this.apps,
    required this.all,
    required this.hidden,
    required this.compact,
    required this.search,
    required this.filter,
    required this.selectedId,
    required this.onSearch,
    required this.onFilter,
    required this.onTap,
  });

  final List<ExtensionApp> apps;
  final List<ExtensionApp> all;
  final bool hidden;
  final bool compact;
  final TextEditingController search;
  final String filter;
  final String? selectedId;
  final VoidCallback onSearch;
  final ValueChanged<String> onFilter;
  final ValueChanged<ExtensionApp> onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hub = context.watch<ExtensionHub>();
    final missing = all
        .where((app) => hub.statusFor(app) == ExtensionStatus.missingSlots)
        .length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: TextField(
            key: const Key('ext-search'),
            controller: search,
            style: Theme.of(context).textTheme.bodyMedium,
            decoration: InputDecoration(
              isDense: true,
              hintText: '搜索扩展 / 工具名',
              prefixIcon: const Icon(Icons.search, size: 18),
              filled: true,
              fillColor: scheme.surfaceContainer,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide.none,
              ),
            ),
            onChanged: (_) => onSearch(),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final entry in const <String, String>{
                'all': '全部',
                'mcp': 'MCP',
                'http': 'HTTP API',
                'enabled': '已启用',
              }.entries)
                FilterChip(
                  label: Text(entry.value),
                  selected: filter == entry.key,
                  onSelected: (_) => onFilter(entry.key),
                ),
              if (missing > 0)
                Chip(
                  label: Text('缺密钥 $missing'),
                  visualDensity: VisualDensity.compact,
                  backgroundColor: scheme.errorContainer,
                  labelStyle: TextStyle(color: scheme.onErrorContainer, fontSize: 12),
                ),
            ],
          ),
        ),
        Expanded(
          child: apps.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      hidden ? '没有匹配的扩展' : '还没有扩展应用\n点右上角 ＋ 接入外部 API 或 MCP 服务',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13),
                    ),
                  ),
                )
              : ListView.builder(
                  itemCount: apps.length,
                  itemBuilder: (context, index) {
                    final app = apps[index];
                    return _ExtensionRow(
                      app: app,
                      status: hub.statusFor(app),
                      live: hub.liveOf(app),
                      selected: app.id == selectedId,
                      compact: compact,
                      onTap: () => onTap(app),
                    );
                  },
                ),
        ),
        if (!compact && !ExtensionHub.supportsSubprocess)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            child: Text(
              '本机进程类型在当前平台不可用（需要桌面系统）',
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          ),
      ],
    );
  }
}

class _ExtensionRow extends StatelessWidget {
  const _ExtensionRow({
    required this.app,
    required this.status,
    required this.live,
    required this.selected,
    required this.compact,
    required this.onTap,
  });

  final ExtensionApp app;
  final ExtensionStatus status;
  final ExtensionLive live;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      key: Key('ext-row-${app.id}'),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        color: selected ? scheme.surfaceContainerHigh : null,
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: app.enabled
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                _kindIcon(app.kind, outlined: true),
                size: 18,
                color: app.enabled ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    app.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${app.slug} · ${app.kind.label} · '
                    '${app.tools.where((tool) => tool.enabled).length}/${app.tools.length} 工具',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            if (!compact) _StatusChip(status: status, error: live.error),
          ],
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status, this.error = ''});

  final ExtensionStatus status;
  final String error;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (Color bg, Color fg) = switch (status) {
      ExtensionStatus.running => (scheme.primaryContainer, scheme.onPrimaryContainer),
      ExtensionStatus.ready => (scheme.surfaceContainerHighest, scheme.onSurfaceVariant),
      ExtensionStatus.connecting => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
      ),
      ExtensionStatus.missingSlots => (scheme.errorContainer, scheme.onErrorContainer),
      ExtensionStatus.error => (scheme.errorContainer, scheme.onErrorContainer),
      ExtensionStatus.unsupported => (
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
      ),
      ExtensionStatus.disabled => (scheme.surfaceContainer, scheme.onSurfaceVariant),
    };
    return Tooltip(
      message: error.isEmpty ? status.label : '${status.label}：$error',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Text(status.label, style: TextStyle(fontSize: 11, color: fg)),
          ],
        ),
      ),
    );
  }
}

class _EmptyPane extends StatelessWidget {
  const _EmptyPane({required this.onCreate});

  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.extension_outlined, size: 40, color: scheme.onSurfaceVariant),
          const SizedBox(height: 10),
          Text('还没有扩展应用', style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(height: 4),
          Text(
            '一个扩展 = 工具清单 + 环境变量槽位；密钥不进对话消息',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: onCreate,
            icon: const Icon(Icons.add),
            label: const Text('新建扩展应用'),
          ),
        ],
      ),
    );
  }
}

IconData _kindIcon(ExtensionKind kind, {bool outlined = false}) => switch (kind) {
      ExtensionKind.mcpStdio => outlined ? Icons.terminal_outlined : Icons.terminal,
      ExtensionKind.mcpRemote => outlined ? Icons.cloud_outlined : Icons.cloud,
      ExtensionKind.httpApi => outlined ? Icons.api_outlined : Icons.api,
    };

/// 详情视图（桌面右栏 / 移动端整页共用）。
class ExtensionDetailView extends StatelessWidget {
  const ExtensionDetailView({super.key, required this.app});

  final ExtensionApp app;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final hub = context.watch<ExtensionHub>();
    final live = hub.liveOf(app);
    final resolution = hub.resolve(app);
    final slots = <EnvSlot>[
      ...app.slots,
      for (final name in app.varRefs)
        if (app.slot(name) == null)
          EnvSlot(name: name, label: '配置里引用的变量', required: true),
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
      children: [
        _Head(
          app: app,
          status: hub.statusFor(app),
          live: live,
          onToggle: (value) => state.setExtensionEnabled(app.id, value),
          onReconnect: () => _reconnect(context, state, hub),
          onDelete: () => _delete(context, state),
        ),
        const SizedBox(height: 12),
        _StatusBar(app: app, live: live, resolution: resolution),
        const SizedBox(height: 12),
        _Section(
          icon: Icons.key_outlined,
          title: '密钥与环境',
          trailing: TextButton.icon(
            key: const Key('ext-add-slot'),
            onPressed: () => _addSlot(context, state),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('添加槽位'),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _InfoBanner(
                icon: Icons.shield_outlined,
                text:
                    '真实值只在本机解析：不进对话消息、不进工具参数、'
                    '不进会话 XML 与日志、不参与导出与同步。可复制的只有变量名。',
              ),
              const SizedBox(height: 8),
              for (final slot in slots)
                _SlotRow(
                  app: app,
                  slot: slot,
                  resolution: resolution,
                  declared: app.slot(slot.name) != null,
                ),
              if (slots.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    '还没有环境变量槽位：在参数 / Header 里写 \${NAME} 就会自动登记。',
                    style: TextStyle(fontSize: 12.5),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _Section(
          icon: Icons.extension_outlined,
          title: '工具',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                key: const Key('ext-tools-spec-all'),
                tooltip: '查看发给 Agent 的工具说明（全部）',
                iconSize: 18,
                icon: const Icon(Icons.description_outlined),
                onPressed: app.tools.isEmpty
                    ? null
                    : () => _showAllToolsSpec(context, hub),
              ),
              if (app.kind == ExtensionKind.httpApi)
                TextButton(
                  key: const Key('ext-edit-endpoints'),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => ExtensionEditorPage(existing: app),
                    ),
                  ),
                  child: const Text('编辑接口'),
                )
              else
                TextButton(
                  key: const Key('ext-sync-tools'),
                  onPressed: () => _sync(context, state, hub),
                  child: const Text('同步工具清单'),
                ),
              TextButton(
                onPressed: () => _setAll(context, state, true),
                child: const Text('全选'),
              ),
              TextButton(
                onPressed: () => _setAll(context, state, false),
                child: const Text('全不选'),
              ),
            ],
          ),
          child: app.tools.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    app.kind == ExtensionKind.httpApi
                        ? '还没有接口：点「编辑接口」添加（method / URL 模板 / 参数表）。'
                        : '还没有工具清单：点「同步工具清单」从 server 拉取。',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                )
              : Column(
                  children: [
                    for (final tool in app.tools) _ToolRow(app: app, tool: tool),
                    const SizedBox(height: 6),
                    Text(
                      '已启用 ${app.tools.where((tool) => tool.enabled && !tool.gone).length}'
                      '/${app.tools.length} · 只有勾选的工具才会注入会话与模型上下文',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
        ),
        const SizedBox(height: 12),
        _AdvancedSection(app: app),
        const SizedBox(height: 12),
        _CallsSection(app: app, hub: hub),
      ],
    );
  }

  // ------------------------------------------------------------ 动作

  Future<void> _reconnect(BuildContext context, AppState state, ExtensionHub hub) async {
    await hub.disconnect(app);
    try {
      final session = await hub.sessionFor(app, sandbox: state.paths.root);
      final listed = await session.listTools();
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('已连接：server 上报 ${listed.length} 个工具')));
      }
    } on Object catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('连接失败：$error')));
      }
    }
  }

  Future<void> _sync(BuildContext context, AppState state, ExtensionHub hub) async {
    try {
      final result = await hub.syncTools(app, sandbox: state.paths.root);
      await state.touchExtensions();
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(result.message)));
      }
    } on Object catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('同步失败：$error')));
      }
    }
  }

  Future<void> _setAll(BuildContext context, AppState state, bool value) async {
    for (final tool in app.tools) {
      if (!tool.gone) tool.enabled = value;
    }
    await state.touchExtensions();
  }

  /// 「查看发给 Agent 的说明（全部工具）」：LLM 看到的每个工具的说明 + 参数 schema。
  Future<void> _showAllToolsSpec(BuildContext context, ExtensionHub hub) async {
    final secrets = _appSecretValues(app, hub);
    final scheme = Theme.of(context).colorScheme;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('tools-spec-all-dialog'),
        title: Text('${app.name} · 发给 Agent 的工具说明'),
        content: SizedBox(
          width: 680,
          height: 520,
          child: ListView(
            children: [
              Text(
                'LLM 看到的每个工具 = 工具名 + 下面的说明（description）+ 参数 JSON Schema。'
                '鉴权由宿主在请求头 / URL 模板里注入：密钥不在说明里，也不在参数里。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 10),
              if (app.guide.trim().isNotEmpty) ...[
                const Text(
                  '使用说明（随每个工具一起发）',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 4),
                SelectableText(
                  redactSecrets(app.guide.trim(), secrets),
                  style: const TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 8),
              ],
              if (app.tools.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Text('还没有工具（或接口）。'),
                ),
              for (final tool in app.tools)
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SelectableText(
                        app.modelToolName(tool.name),
                        style: TextStyle(
                          fontFamily: AppFonts.mono,
                          fontFamilyFallback: AppFonts.monoFallback,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      _ToolSpecBody(
                        app: app,
                        tool: tool,
                        secrets: secrets,
                        includeGuide: false,
                      ),
                      const Divider(height: 20),
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        ],
      ),
    );
  }

  Future<void> _delete(BuildContext context, AppState state) async {
    final ok = await confirmDelete(context, '扩展「${app.name}」及其工具清单');
    if (!ok) return;
    await state.deleteExtension(app.id);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已删除扩展')));
    }
  }

  Future<void> _addSlot(BuildContext context, AppState state) async {
    final name = await _promptSlotName(context);
    if (name == null || name.isEmpty) return;
    await state.createExtensionSlot(app, name);
  }

  Future<String?> _promptSlotName(BuildContext context) async {
    final controller = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('添加环境变量槽位'),
        content: TextField(
          key: const Key('slot-name-field'),
          controller: controller,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(
            labelText: '变量名',
            hintText: 'AMAP_MAPS_API_KEY',
            helperText: '大写字母 / 数字 / 下划线；配置里用 \${NAME} 引用',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    if (ok != true) return null;
    return controller.text.trim().toUpperCase();
  }

}

/// 移动端整页包装。
class ExtensionDetailPage extends StatelessWidget {
  const ExtensionDetailPage({super.key, required this.app});

  final ExtensionApp app;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(app.name)),
      body: ExtensionDetailView(key: ValueKey(app.id), app: app),
    );
  }
}

// ---------------------------------------------------------------- 详情分段

class _Head extends StatelessWidget {
  const _Head({
    required this.app,
    required this.status,
    required this.live,
    required this.onToggle,
    required this.onReconnect,
    required this.onDelete,
  });

  final ExtensionApp app;
  final ExtensionStatus status;
  final ExtensionLive live;
  final ValueChanged<bool> onToggle;
  final VoidCallback onReconnect;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: scheme.primary,
            borderRadius: BorderRadius.circular(13),
          ),
          child: Icon(
            _kindIcon(app.kind),
            color: scheme.onPrimary,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    app.name,
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                  ),
                  _StatusChip(status: status, error: live.error),
                  Text(
                    app.slug,
                    style: TextStyle(
                      fontFamily: AppFonts.mono,
                      fontFamilyFallback: AppFonts.monoFallback,
                      fontSize: 11.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              if (app.description.trim().isNotEmpty)
                Text(
                  app.description.trim(),
                  style: TextStyle(fontSize: 12.5, color: scheme.onSurfaceVariant),
                ),
            ],
          ),
        ),
        IconButton(
          key: const Key('ext-edit'),
          tooltip: '编辑',
          icon: const Icon(Icons.edit_outlined),
          onPressed: () => Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => ExtensionEditorPage(existing: app))),
        ),
        IconButton(
          key: const Key('ext-delete'),
          tooltip: '删除',
          icon: const Icon(Icons.delete_outline),
          onPressed: onDelete,
        ),
        const SizedBox(width: 4),
        TextButton.icon(
          key: const Key('ext-reconnect'),
          onPressed: onReconnect,
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('重连'),
        ),
        Switch(key: const Key('ext-enable'), value: app.enabled, onChanged: onToggle),
      ],
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.app, required this.live, required this.resolution});

  final ExtensionApp app;
  final ExtensionLive live;
  final SlotResolution resolution;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = app.tools.where((tool) => tool.enabled && !tool.gone).length;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Wrap(
        spacing: 14,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('工具 $enabled/${app.tools.length}', style: const TextStyle(fontSize: 12.5)),
          if (live.connectedAt != null)
            Text(
              '上次连接 ${_formatTime(live.connectedAt!)}',
              style: const TextStyle(fontSize: 12.5),
            ),
          if (live.pid != null)
            Text(
              'PID ${live.pid}',
              style: TextStyle(
                fontSize: 12.5,
                fontFamily: AppFonts.mono,
                fontFamilyFallback: AppFonts.monoFallback,
              ),
            ),
          if (live.serverName.isNotEmpty)
            Text(live.serverName, style: const TextStyle(fontSize: 12.5)),
          if (resolution.missing.isNotEmpty)
            Text(
              '未解析：${resolution.missing.join(' / ')}',
              style: TextStyle(fontSize: 12.5, color: scheme.error),
            ),
          const SizedBox(width: 4),
          TextButton.icon(
            key: const Key('ext-leak-check'),
            onPressed: () => _selfCheck(context),
            icon: const Icon(Icons.verified_user_outlined, size: 18),
            label: const Text('密钥泄漏自检'),
          ),
        ],
      ),
    );
  }

  Future<void> _selfCheck(BuildContext context) async {
    final hub = context.read<ExtensionHub>();
    final report = await hub.selfCheck();
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('ext-leak-dialog'),
        title: const Text('密钥泄漏自检'),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(report.summary),
              const SizedBox(height: 4),
              Text(
                '扫描会话 XML、日志与扩展定义里的密钥明文；'
                '${report.skipped > 0 ? '另有 ${report.skipped} 个超大文件被跳过。' : ''}'
                '本工具只报告变量名与位置，不回显值。',
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              if (!report.isClean) const SizedBox(height: 10),
              for (final hit in report.hits)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        size: 16,
                        color: Theme.of(context).colorScheme.error,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${hit.category} · ${hit.location} → ${hit.varNames.join(' / ')}',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.icon,
    required this.title,
    required this.child,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final Widget child;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(13, 8, 13, 8),
            child: Row(
              children: [
                Icon(icon, size: 18, color: scheme.primary),
                const SizedBox(width: 9),
                Text(
                  title,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                ?trailing,
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(padding: const EdgeInsets.fromLTRB(13, 10, 13, 12), child: child),
        ],
      ),
    );
  }
}

class _InfoBanner extends StatelessWidget {
  const _InfoBanner({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: scheme.primary),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12, height: 1.45))),
        ],
      ),
    );
  }
}

/// 一行槽位：变量名 / 来源 / 掩码值 / 必需 / 操作。
class _SlotRow extends StatelessWidget {
  const _SlotRow({
    required this.app,
    required this.slot,
    required this.resolution,
    required this.declared,
  });

  final ExtensionApp app;
  final EnvSlot slot;
  final SlotResolution resolution;
  final bool declared;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = context.read<AppState>();
    final hub = context.read<ExtensionHub>();
    final source = resolution.sources[slot.name] ?? kExtSourceMissing;
    final value = resolution.values[slot.name];
    final configured = slotValueIsConfigured(value);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 7),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  slot.name,
                  style: TextStyle(
                    fontFamily: AppFonts.mono,
                    fontFamilyFallback: AppFonts.monoFallback,
                    fontSize: 12.5,
                    color: scheme.primary,
                  ),
                ),
                if (slot.label.trim().isNotEmpty || !declared)
                  Text(
                    declared ? slot.label : '配置里引用但未登记',
                    style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          Expanded(
            flex: 4,
            child: _SourceLabel(
              source: source,
              configured: configured,
              secret: slot.isSecret,
            ),
          ),
          Expanded(
            flex: 5,
            child: Text(
              configured ? (slot.isSecret ? maskSecret(value!) : value!) : '—— 未解析 ——',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontFamily: AppFonts.mono,
                fontFamilyFallback: AppFonts.monoFallback,
                color: configured ? scheme.onSurface : scheme.error,
              ),
            ),
          ),
          SizedBox(
            width: 52,
            child: Text(
              slot.required ? '必需' : '可选',
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          ),
          IconButton(
            key: Key('slot-fill-${slot.name}'),
            tooltip: '填写',
            iconSize: 18,
            icon: const Icon(Icons.edit_outlined),
            onPressed: () => _fill(context, state, hub, slot),
          ),
          IconButton(
            tooltip: '复制变量名（不含值）',
            iconSize: 18,
            icon: const Icon(Icons.copy),
            onPressed: () => _copyName(context, slot.name),
          ),
          IconButton(
            key: Key('slot-clear-${slot.name}'),
            tooltip: '清除本机值',
            iconSize: 18,
            icon: const Icon(Icons.close),
            onPressed: configured ? () => _clear(context, state, hub, slot.name) : null,
          ),
        ],
      ),
    );
  }

  Future<void> _copyName(BuildContext context, String name) async {
    await Clipboard.setData(ClipboardData(text: name));
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('已复制变量名 $name（值不会被复制）')));
    }
  }

  Future<void> _clear(
    BuildContext context,
    AppState state,
    ExtensionHub hub,
    String name,
  ) async {
    await hub.clearVaultValue(name);
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('已清除本机保管库里的值')));
    }
  }

  Future<void> _fill(
    BuildContext context,
    AppState state,
    ExtensionHub hub,
    EnvSlot slot,
  ) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) =>
          _SlotEditDialog(app: app, slot: slot, current: hub.vault[slot.name] ?? ''),
    );
    if (saved == true && context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('已保存 ${slot.name}（掩码显示）')));
    }
  }
}

class _SourceLabel extends StatelessWidget {
  const _SourceLabel({
    required this.source,
    required this.configured,
    required this.secret,
  });

  final String source;
  final bool configured;
  final bool secret;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (IconData icon, Color color) = !configured
        ? (Icons.error_outline, scheme.error)
        : source == kExtSourceSystemEnv
        ? (Icons.computer_outlined, scheme.primary)
        : source == kExtSourceVault
        ? (Icons.lock_outline, scheme.tertiary)
        : (Icons.info_outline, scheme.onSurfaceVariant);
    return Row(
      children: [
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            configured ? source : '未解析',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: color),
          ),
        ),
        if (configured && secret)
          Icon(Icons.visibility_off_outlined, size: 14, color: scheme.onSurfaceVariant),
      ],
    );
  }
}

/// 密钥填写弹层：恒遮挡 + 剪贴板两条路径（见 GOTCHAS §27）。
class _SlotEditDialog extends StatefulWidget {
  const _SlotEditDialog({required this.app, required this.slot, required this.current});

  final ExtensionApp app;
  final EnvSlot slot;
  final String current;

  @override
  State<_SlotEditDialog> createState() => _SlotEditDialogState();
}

class _SlotEditDialogState extends State<_SlotEditDialog> {
  late final TextEditingController _value = TextEditingController(text: widget.current);
  late final FocusNode _focus = FocusNode();
  bool _required = true;
  bool _secret = true;

  @override
  void initState() {
    super.initState();
    _required = widget.slot.required;
    _secret = widget.slot.isSecret;
  }

  @override
  void dispose() {
    _value.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    // 先读剪贴板再抢焦点：软键盘窗口可能把焦点抢走导致读空。
    String? text;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      text = data?.text;
    } catch (_) {
      text = null;
    }
    if (!mounted) return;
    if (text == null || text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            '读不到剪贴板：系统没给应用「读取剪贴板」权限，'
            '或剪贴板为空。请长按输入框粘贴，或点「粘贴到明文框」。',
          ),
        ),
      );
      return;
    }
    _focus.unfocus();
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    _value.value = TextEditingValue(
      text: text.trim(),
      selection: TextSelection.collapsed(offset: text.trim().length),
    );
  }

  Future<void> _save() async {
    final state = context.read<AppState>();
    final value = _value.text;
    if (value.trim().isEmpty) {
      await state.clearExtensionSlotValue(widget.slot.name);
    } else {
      await state.setExtensionSlotValue(widget.slot.name, value);
    }
    if (!mounted) return;
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      key: Key('slot-dialog-${widget.slot.name}'),
      title: Text('填写 ${widget.slot.name}'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _InfoBanner(
                icon: Icons.shield_outlined,
                text: '这个值不会进入对话，也不会发给模型。保存后页面只显示掩码。',
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('slot-value-field'),
                controller: _value,
                focusNode: _focus,
                obscureText: _secret,
                autocorrect: false,
                maxLines: _secret ? 1 : 3,
                decoration: InputDecoration(
                  labelText: widget.slot.label.isEmpty ? '值' : widget.slot.label,
                  helperText: widget.slot.help.isEmpty
                      ? null
                      : '去哪儿拿：${widget.slot.help}',
                  suffixIcon: IconButton(
                    key: const Key('slot-paste'),
                    tooltip: '从剪贴板粘贴',
                    icon: const Icon(Icons.content_paste_search_outlined),
                    onPressed: _paste,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _secret,
                title: const Text('这是密钥（恒掩码、无默认值）'),
                onChanged: (value) => setState(() => _secret = value),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _required,
                title: const Text('必需（未解析则工具不注入会话）'),
                onChanged: (value) => setState(() => _required = value),
              ),
              Text(
                '想让值不落 XChat 磁盘：在终端 export 同名变量后重启应用，'
                '系统环境变量的优先级更高。',
                style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('slot-save'),
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

/// 一行工具。
class _ToolRow extends StatelessWidget {
  const _ToolRow({required this.app, required this.tool});

  final ExtensionApp app;
  final ExtensionToolState tool;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = context.read<AppState>();
    final model = app.modelToolName(tool.name);
    final level = tool.approvalLevel ?? app.approvalDefault;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Row(
        children: [
          Checkbox(
            key: Key('tool-enable-$model'),
            value: tool.enabled && !tool.gone,
            onChanged: tool.gone
                ? null
                : (value) async {
                    tool.enabled = value ?? false;
                    await state.touchExtensions();
                  },
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  model,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AppFonts.mono,
                    fontFamilyFallback: AppFonts.monoFallback,
                    fontSize: 12,
                    decoration: tool.gone ? TextDecoration.lineThrough : null,
                  ),
                ),
                if (app.kind == ExtensionKind.httpApi && tool.isHttpEndpoint)
                  Text(
                    '${tool.httpMethod.toUpperCase()} ${tool.urlTemplate}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontFamily: AppFonts.mono,
                      fontFamilyFallback: AppFonts.monoFallback,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                Text(
                  tool.gone
                      ? '已从 server 下线（保留名字供历史会话对齐）'
                      : (tool.description.isEmpty
                            ? (app.kind == ExtensionKind.httpApi ? '（未填说明）' : '（server 未给说明）')
                            : tool.description),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
                ),
                if (tool.strippedFields.isNotEmpty)
                  Text(
                    '已剔除鉴权字段：${tool.strippedFields.join(' / ')}',
                    style: TextStyle(fontSize: 11, color: scheme.tertiary),
                  ),
                if (tool.calls > 0)
                  Text(
                    '已调用 ${tool.calls} 次',
                    key: Key('tool-calls-$model'),
                    style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          // 审批等级：只写数字 + tooltip 释义，长文案会把这一行撑溢出。
          SizedBox(
            width: 96,
            child: Tooltip(
              message: '审批等级：${_levelTail(level)}（0 从不 · 1 普通 · 2 普通/自动 · 3 总是）',
              child: DropdownButtonFormField<int>(
                key: Key('tool-approval-$model'),
                isDense: true,
                initialValue: level.clamp(0, 3),
                decoration: const InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                ),
                items: [
                  for (var value = 0; value <= 3; value++)
                    DropdownMenuItem(value: value, child: Text('$value 级')),
                ],
                onChanged: tool.gone
                    ? null
                    : (value) async {
                        tool.approvalLevel = value ?? app.approvalDefault;
                        await state.touchExtensions();
                      },
              ),
            ),
          ),
          IconButton(
            key: Key('tool-spec-$model'),
            tooltip: '查看发给 Agent 的说明',
            iconSize: 18,
            icon: const Icon(Icons.description_outlined),
            onPressed: () => _showSpec(context, model),
          ),
        ],
      ),
    );
  }

  static String _levelTail(int level) => switch (level) {
    0 => '从不审批',
    1 => '普通审批',
    2 => '普通/自动审批',
    _ => '总是审批',
  };

  Future<void> _showSpec(BuildContext context, String model) async {
    final secrets = _appSecretValues(app, context.read<ExtensionHub>());
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        key: Key('tool-spec-dialog-$model'),
        title: Text('$model · 发给 Agent 的工具说明'),
        content: SizedBox(
          width: 640,
          height: 460,
          child: SingleChildScrollView(
            child: _ToolSpecBody(app: app, tool: tool, secrets: secrets),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        ],
      ),
    );
  }
}

/// 单个工具「发给 Agent 的说明」正文：与 [ExtensionHub] 注册工具时**同一个**
/// `extensionToolModelDescription` + `effectiveToolSchema`（看到什么就是模型看到什么）。
class _ToolSpecBody extends StatelessWidget {
  const _ToolSpecBody({
    required this.app,
    required this.tool,
    required this.secrets,
    this.includeGuide = true,
  });

  final ExtensionApp app;
  final ExtensionToolState tool;

  /// 已解析的密钥值（只用于把说明里可能回显的值脱敏，绝不显示到 UI）。
  final Map<String, String> secrets;

  /// 全部工具弹窗里「使用说明」只在顶部显示一次，这里传 false 避免重复。
  final bool includeGuide;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final stripped = stripSecretFields(effectiveToolSchema(app, tool));
    final schema = const JsonEncoder.withIndent('  ').convert(stripped.schema);
    final description = redactSecrets(
      extensionToolModelDescription(app, tool, includeGuide: includeGuide),
      secrets,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '说明（description）',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
        ),
        const SizedBox(height: 6),
        SelectableText(description, style: const TextStyle(fontSize: 12)),
        const SizedBox(height: 16),
        const Text(
          '参数（JSON Schema，已剔除鉴权字段）',
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
        ),
        const SizedBox(height: 6),
        SelectableText(
          schema,
          style: TextStyle(
            fontFamily: AppFonts.mono,
            fontFamilyFallback: AppFonts.monoFallback,
            fontSize: 11,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          stripped.removed.isEmpty
              ? '这个工具的参数里没有看起来像密钥的字段。'
              : '已从模型可见的 schema 中剔除：${stripped.removed.join(' / ')}'
                    '（调用时若模型仍传这些字段，宿主会丢弃）。',
          style: const TextStyle(fontSize: 11.5),
        ),
        if (tool.gone)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '（该工具已从 server 下线，保留名字供历史会话对齐）',
              style: TextStyle(fontSize: 11.5, color: scheme.error),
            ),
          ),
      ],
    );
  }
}

/// 该扩展已解析的**密钥**值（= `ExtensionHub._secretsOf` 的口径），只用于弹窗里脱敏。
Map<String, String> _appSecretValues(ExtensionApp app, ExtensionHub hub) {
  final resolution = hub.resolve(app);
  final names = <String>{
    for (final slot in app.slots)
      if (slot.isSecret) slot.name,
    ...app.varRefs.where((name) => app.slot(name) == null),
  };
  return resolution.secretsFor(names);
}

class _AdvancedSection extends StatelessWidget {
  const _AdvancedSection({required this.app});

  final ExtensionApp app;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = TextStyle(
      fontFamily: AppFonts.mono,
      fontFamilyFallback: AppFonts.monoFallback,
      fontSize: 12,
    );
    final hostAllow = app.kind == ExtensionKind.httpApi ? httpHostAllowlist(app) : const <String>[];
    return _Section(
      icon: Icons.tune,
      title: '端点与高级',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (app.kind == ExtensionKind.mcpStdio) ...[
            _kv(context, '可执行文件', app.executable.isEmpty ? '（未填写）' : app.executable, mono),
            _kv(context, '参数', app.args.isEmpty ? '（无）' : app.args.join('  '), mono),
            if (app.env.isNotEmpty)
              _kv(
                context,
                '注入 env',
                app.env.entries.map((e) => '${e.key}=${e.value}').join('  '),
                mono,
              ),
            _kv(
              context,
              '工作目录',
              app.workingDirectory.trim().isEmpty ? '会话 sandbox（默认）' : app.workingDirectory,
              mono,
            ),
          ] else ...[
            _kv(
              context,
              app.kind == ExtensionKind.httpApi ? '服务地址' : '服务地址（URL）',
              app.url.trim().isEmpty
                  ? (app.kind == ExtensionKind.httpApi ? '（无，接口使用绝对 URL）' : '（未填写）')
                  : app.url,
              mono,
            ),
            if (app.headers.isNotEmpty)
              _kv(
                context,
                '请求头',
                app.headers.entries.map((e) => '${e.key}: ${e.value}').join('\n'),
                mono,
              ),
            if (app.kind == ExtensionKind.httpApi)
              _kv(
                context,
                '允许的主机',
                hostAllow.isEmpty ? '（还没有可用的 URL）' : hostAllow.join('\n'),
                mono,
              ),
          ],
          _kv(
            context,
            '超时',
            app.kind == ExtensionKind.httpApi
                ? '单调用 ${app.callTimeoutSeconds}s'
                : '握手 ${app.connectTimeoutSeconds}s · 单调用 ${app.callTimeoutSeconds}s',
            null,
          ),
          if (app.kind != ExtensionKind.httpApi)
            _kv(
              context,
              '生命周期',
              app.keepAlive ? '常驻（不自动回收）' : '空闲 ${app.idleRecycleMinutes} 分钟后断开',
              null,
            ),
          _kv(context, '默认审批等级', '${app.approvalDefault}（可在工具表里逐项覆盖）', null),
          if (app.kind == ExtensionKind.httpApi)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'HTTP API 封装：模型只能填参数表里声明过的参数位，'
                '主机与路径由 URL 模板决定（I6）。',
                style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ),
    );
  }

  Widget _kv(BuildContext context, String key, String value, TextStyle? style) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(
              key,
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(value, style: style ?? const TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }
}

class _CallsSection extends StatelessWidget {
  const _CallsSection({required this.app, required this.hub});

  final ExtensionApp app;
  final ExtensionHub hub;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final calls = hub.callsOf(app);
    return _Section(
      icon: Icons.history,
      title: '最近调用',
      child: calls.isEmpty
          ? Text(
              '还没有调用记录（只在本机内存里，重启即清）。',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final call in calls)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          call.ok ? Icons.check_circle_outline : Icons.error_outline,
                          size: 15,
                          color: call.ok ? scheme.primary : scheme.error,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: SelectableText(
                            '${_formatTime(call.at)}  ${call.tool} · ${call.millis}ms'
                            '${call.redacted > 0 ? ' · 已脱敏 ${call.redacted} 处' : ''}\n'
                            '${call.detail}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontFamily: AppFonts.mono,
                              fontFamilyFallback: AppFonts.monoFallback,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

String _formatTime(DateTime time) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
}

// ---------------------------------------------------------------- 编辑器

/// 新建 / 编辑扩展应用。右侧常驻 `${VAR}` 检测：
/// 写完命令 / 参数就自动列出引用到的变量，不必先想"要声明哪些槽位"。
class ExtensionEditorPage extends StatefulWidget {
  const ExtensionEditorPage({super.key, this.existing});

  final ExtensionApp? existing;

  @override
  State<ExtensionEditorPage> createState() => _ExtensionEditorPageState();
}

class _ExtensionEditorPageState extends State<ExtensionEditorPage> {
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late final TextEditingController _slug = TextEditingController(
    text: widget.existing?.slug ?? '',
  );
  late final TextEditingController _desc = TextEditingController(
    text: widget.existing?.description ?? '',
  );
  late final TextEditingController _guide = TextEditingController(
    text: widget.existing?.guide ?? '',
  );
  late final TextEditingController _exe = TextEditingController(
    text: widget.existing?.executable ?? '',
  );
  late final TextEditingController _url = TextEditingController(
    text: widget.existing?.url ?? '',
  );
  late final TextEditingController _cwd = TextEditingController(
    text: widget.existing?.workingDirectory ?? '',
  );
  late final TextEditingController _connect = TextEditingController(
    text: '${widget.existing?.connectTimeoutSeconds ?? 90}',
  );
  late final TextEditingController _call = TextEditingController(
    text: '${widget.existing?.callTimeoutSeconds ?? 60}',
  );
  late final List<TextEditingController> _args = [
    for (final arg in widget.existing?.args ?? const <String>[])
      TextEditingController(text: arg),
  ];
  late final Map<String, String> _env = Map<String, String>.of(
    widget.existing?.env ?? const {},
  );
  late final Map<String, String> _headers = Map<String, String>.of(
    widget.existing?.headers ?? const <String, String>{},
  );
  late final List<ExtensionToolState> _tools = [
    for (final tool in widget.existing?.tools ?? const <ExtensionToolState>[])
      tool.copyWith(params: [for (final param in tool.params) param.copyWith()]),
  ];
  late final List<EnvSlot> _slots = [
    for (final slot in widget.existing?.slots ?? const <EnvSlot>[]) slot.copyWith(),
  ];
  late ExtensionKind _kind = widget.existing?.kind ?? ExtensionKind.mcpStdio;
  late bool _enabled = widget.existing?.enabled ?? true;
  late bool _keepAlive = widget.existing?.keepAlive ?? false;
  late int _approval = widget.existing?.approvalDefault ?? 2;
  late final int _idle = widget.existing?.idleRecycleMinutes ?? 5;

  @override
  void dispose() {
    for (final controller in <TextEditingController>[
      _name,
      _slug,
      _desc,
      _guide,
      _exe,
      _url,
      _cwd,
      _connect,
      _call,
      ..._args,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  ExtensionApp _draft() => ExtensionApp(
    id: widget.existing?.id ?? '',
    slug: sanitizeExtensionSlug(_slug.text),
    name: _name.text,
    description: _desc.text,
    guide: _guide.text,
    kind: _kind,
    executable: _exe.text.trim(),
    args: _args
        .map((controller) => controller.text.trim())
        .where((arg) => arg.isNotEmpty)
        .toList(),
    env: _env,
    url: _url.text.trim(),
    headers: _headers,
    workingDirectory: _cwd.text.trim(),
    connectTimeoutSeconds: (int.tryParse(_connect.text.trim()) ?? 90).clamp(5, 600),
    callTimeoutSeconds: (int.tryParse(_call.text.trim()) ?? 60).clamp(5, 600),
    idleRecycleMinutes: _idle,
    keepAlive: _keepAlive,
    approvalDefault: _approval,
    enabled: _enabled,
    slots: _slots,
    tools: _tools,
  );

  /// 引用但未登记的变量（右侧面板列的就是这些 + 已登记的）。
  List<String> get _refs => _draft().varRefs;

  /// 保存前校验；返回非空 = 人话错误原因。
  String? _validateDraft(ExtensionApp draft) {
    if (draft.name.trim().isEmpty) return '请填名称';
    if (draft.kind == ExtensionKind.mcpStdio && draft.executable.trim().isEmpty) {
      return '请填可执行文件（如 npx / uvx / 完整路径）';
    }
    if (draft.kind == ExtensionKind.mcpRemote) {
      final url = draft.url.trim();
      if (url.isEmpty) return '请填服务地址（https://…/mcp）';
      if (!url.startsWith('http://') && !url.startsWith('https://')) {
        return '服务地址需要以 http:// 或 https:// 开头';
      }
    }
    if (draft.kind == ExtensionKind.httpApi) {
      if (draft.tools.isEmpty) return '至少声明一个接口（工具名 + URL 模板）';
      for (final tool in draft.tools) {
        if (tool.name.trim().isEmpty) return '有接口没填工具名';
        if (tool.urlTemplate.trim().isEmpty && draft.url.trim().isEmpty) {
          return '接口「${tool.name}」没填 URL 模板（扩展也没填服务地址）';
        }
        if (tool.isHttpEndpoint &&
            !tool.urlTemplate.trim().startsWith('http://') &&
            !tool.urlTemplate.trim().startsWith('https://') &&
            draft.url.trim().isEmpty) {
          return '接口「${tool.name}」的 URL 模板是相对路径，需要先在扩展里填服务地址';
        }
        final seen = <String>{};
        for (final param in tool.params) {
          if (param.name.trim().isEmpty) return '接口「${tool.name}」有参数没填名字';
          if (!param.hasValidName) {
            return '接口「${tool.name}」的参数名不合法：${param.name}（只允许字母/数字/下划线）';
          }
          if (!seen.add(param.name.trim())) {
            return '接口「${tool.name}」的参数名重复：${param.name}';
          }
        }
      }
    }
    final badName = draft.slots.where((slot) => !slot.hasValidName).toList();
    if (badName.isNotEmpty) {
      return '变量名不合法：${badName.map((slot) => slot.name).join(' / ')}';
    }
    return null;
  }

  Future<void> _save() async {
    final state = context.read<AppState>();
    final draft = _draft();
    final problem = _validateDraft(draft);
    if (problem != null) {
      _toast(problem);
      return;
    }
    if (widget.existing == null) {
      final created = await state.createExtension(draft);
      if (!mounted) return;
      Navigator.pop(context, true);
      _toast('已创建扩展「${created.name}」，请补环境变量后同步工具清单');
    } else {
      await state.updateExtension(draft);
      if (!mounted) return;
      Navigator.pop(context, true);
      _toast('已保存');
    }
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = context.watch<AppState>();
    final draft = _draft();
    final resolution = resolveSlots(
      app: draft,
      vault: state.extensionVault,
      env: state.systemEnv,
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.existing == null ? '新建扩展应用' : '编辑扩展应用'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('ext-save'),
            onPressed: _save,
            child: const Text('保存'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('类型', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          SegmentedButton<ExtensionKind>(
            key: const Key('ext-kind'),
            segments: [
              for (final kind in ExtensionKind.values)
                ButtonSegment(value: kind, label: Text(kind.label)),
            ],
            selected: {_kind},
            onSelectionChanged: (value) => setState(() => _kind = value.first),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('ext-name-field'),
                  controller: _name,
                  decoration: const InputDecoration(labelText: '名称（界面与审批弹窗里显示）'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 160,
                child: TextField(
                  key: const Key('ext-slug-field'),
                  controller: _slug,
                  decoration: const InputDecoration(
                    labelText: 'slug',
                    helperText: '工具名前缀',
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _desc,
            maxLines: 2,
            decoration: const InputDecoration(labelText: '说明（只给人看，不会发给模型）'),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('ext-guide-field'),
            controller: _guide,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: '使用说明 / 典型流程（会拼进每个工具的说明发给模型，可留空）',
              helperText: '例如：先 GET 文档 → 再上传 → 最后导出（500 字内）。'
                  '这里是给模型看的文字，不要写密钥真值',
            ),
          ),
          const SizedBox(height: 12),
          if (_kind == ExtensionKind.mcpStdio) ...[
          TextField(
            key: const Key('ext-executable-field'),
            controller: _exe,
            style: TextStyle(
              fontFamily: AppFonts.mono,
              fontFamilyFallback: AppFonts.monoFallback,
              fontSize: 12.5,
            ),
            decoration: InputDecoration(
              labelText: '可执行文件',
              hintText: 'npx / uvx / /usr/local/bin/npx',
              helperText: ExtensionHub.supportsSubprocess
                  ? '未检测到时可填完整路径'
                  : '当前平台无法启动子进程（桌面端专用）',
              helperStyle: ExtensionHub.supportsSubprocess
                  ? null
                  : TextStyle(color: scheme.error),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          Text('参数（逐项，避免引号歧义）', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 6),
          for (var index = 0; index < _args.length; index++)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 24,
                    child: Text(
                      '${index + 1}',
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ),
                  Expanded(
                    child: TextField(
                      key: Key('ext-arg-$index'),
                      controller: _args[index],
                      style: TextStyle(
                        fontFamily: AppFonts.mono,
                        fontFamilyFallback: AppFonts.monoFallback,
                        fontSize: 12.5,
                      ),
                      decoration: const InputDecoration(isDense: true),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  IconButton(
                    tooltip: '删除参数',
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: () => setState(() => _args.removeAt(index).dispose()),
                  ),
                ],
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              key: const Key('ext-arg-add'),
              onPressed: () => setState(() => _args.add(TextEditingController())),
              icon: const Icon(Icons.add, size: 16),
              label: const Text('新增参数'),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '注入子进程的环境变量（除下面这些，检测到的槽位也会自动注入）',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(height: 6),
          for (final entry in _env.entries.toList())
            Row(
              children: [
                SizedBox(
                  width: 240,
                  child: Text(
                    entry.key,
                    style: TextStyle(
                      fontFamily: AppFonts.mono,
                      fontFamilyFallback: AppFonts.monoFallback,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    entry.value,
                    style: TextStyle(
                      fontFamily: AppFonts.mono,
                      fontFamilyFallback: AppFonts.monoFallback,
                      fontSize: 12.5,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '删除',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(() => _env.remove(entry.key)),
                ),
              ],
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () async {
                final name = await _askEnvName(context);
                if (name != null && name.isNotEmpty) {
                  setState(() => _env[name] = '\${$name}');
                }
              },
              icon: const Icon(Icons.add, size: 16),
              label: const Text('新增注入项'),
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _cwd,
            style: TextStyle(
              fontFamily: AppFonts.mono,
              fontFamilyFallback: AppFonts.monoFallback,
              fontSize: 12.5,
            ),
            decoration: const InputDecoration(labelText: '工作目录（留空 = 跟随会话 sandbox）'),
          ),
          ] else ...[
            TextField(
              key: const Key('ext-url-field'),
              controller: _url,
              style: TextStyle(
                fontFamily: AppFonts.mono,
                fontFamilyFallback: AppFonts.monoFallback,
                fontSize: 12.5,
              ),
              decoration: InputDecoration(
                labelText: _kind == ExtensionKind.httpApi
                    ? '服务地址（可留空；接口 URL 模板也可写绝对地址）'
                    : '服务地址（URL）',
                hintText: 'https://mcp.example.com/mcp',
                helperText: '可写 \${VAR} 引用槽位（如域名/路径参数）',
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 14),
            _headersEditor(context),
            if (_kind == ExtensionKind.httpApi) ...[
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const Key('ext-http-doc-fill'),
                  onPressed: _fillFromHttpDoc,
                  icon: const Icon(Icons.auto_fix_high_outlined, size: 16),
                  label: const Text('从接口文档解析填充（给 Agent 的那份说明）'),
                ),
              ),
              const SizedBox(height: 10),
              _endpointsEditor(context),
            ],
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              if (_kind != ExtensionKind.httpApi) ...[
                SizedBox(
                  width: 130,
                  child: TextField(
                    controller: _connect,
                    decoration: const InputDecoration(labelText: '握手超时（秒）'),
                  ),
                ),
                const SizedBox(width: 12),
              ],
              SizedBox(
                width: 130,
                child: TextField(
                  controller: _call,
                  decoration: const InputDecoration(labelText: '调用超时（秒）'),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 120,
                child: DropdownButtonFormField<int>(
                  initialValue: _approval,
                  decoration: const InputDecoration(labelText: '默认审批'),
                  items: [
                    for (var value = 0; value <= 3; value++)
                      DropdownMenuItem(value: value, child: Text('$value 级')),
                  ],
                  onChanged: (value) => setState(() => _approval = value ?? 2),
                ),
              ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            value: _enabled,
            title: const Text('启用这个扩展'),
            onChanged: (value) => setState(() => _enabled = value),
          ),
          if (_kind != ExtensionKind.httpApi)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _keepAlive,
              title: const Text('保持常驻（否则空闲后自动断开）'),
              onChanged: (value) => setState(() => _keepAlive = value),
            ),

          const SizedBox(height: 18),
          Text('环境变量槽位', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            '配置里写 \${NAME} 就会被自动登记；这里可以调整是否密钥 / 是否必需。',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 8),
          for (final name in <String>{..._slots.map((slot) => slot.name), ..._refs})
            _SlotEditor(
              key: ValueKey('editor-$name'),
              name: name,
              slot: _slots.firstWhere(
                (slot) => slot.name == name,
                orElse: () => EnvSlot(name: name),
              ),
              registered: _slots.any((slot) => slot.name == name),
              source: resolution.sources[name] ?? kExtSourceMissing,
              configured: slotValueIsConfigured(resolution.values[name]),
              onChange: (slot) => setState(() {
                final index = _slots.indexWhere((item) => item.name == slot.name);
                if (index < 0) {
                  _slots.add(slot);
                } else {
                  _slots[index] = slot;
                }
              }),
              onRemove: () =>
                  setState(() => _slots.removeWhere((slot) => slot.name == name)),
            ),
          const SizedBox(height: 14),
          Text(
            '保存不会写入任何密钥值：值只进保管库。导出的定义里只有 \${NAME} 引用。',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Future<String?> _askEnvName(BuildContext context) async {
    final controller = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('新增注入项'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '变量名'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (ok != true) return null;
    return controller.text.trim().toUpperCase();
  }

  /// 从「给 Agent 的接口接入文档」解析并填充当前表单（密钥值进保管库）。
  Future<void> _fillFromHttpDoc() async {
    final doc = await showDialog<HttpApiDocImport>(
      context: context,
      builder: (_) => const _HttpDocImportDialog(applyLabel: '填充到表单'),
    );
    if (doc == null || !mounted) return;
    final state = context.read<AppState>();
    setState(() {
      _kind = ExtensionKind.httpApi;
      _name.text = doc.name;
      _slug.text = doc.slug;
      _url.text = doc.baseUrl;
      if (doc.guide.isNotEmpty) _guide.text = doc.guide;
      _headers
        ..clear()
        ..addAll(doc.headers);
      _tools
        ..clear()
        ..addAll(<ExtensionToolState>[
          for (final tool in doc.tools)
            tool.copyWith(params: <HttpParamSpec>[
              for (final param in tool.params) param.copyWith(),
            ]),
        ]);
      final known = _slots.map((slot) => slot.name).toSet();
      for (final slot in doc.slots) {
        if (known.add(slot.name)) _slots.add(slot.copyWith());
      }
    });
    for (final secret in doc.secrets) {
      await state.setExtensionSlotValue(secret.varName, secret.value);
    }
    if (!mounted) return;
    _toast(
      '已按文档填充 ${doc.tools.length} 个接口（默认不启用）'
      '${doc.secrets.isEmpty ? '' : '，API Key 已存入本机保管库'}',
    );
  }

  // ---------------------------------------------------------- 请求头 / 接口

  Widget _headersEditor(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = TextStyle(
      fontFamily: AppFonts.mono,
      fontFamilyFallback: AppFonts.monoFallback,
      fontSize: 12.5,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '请求头（值里可写 \${VAR}；密钥同样只住在槽位里）',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 6),
        for (final entry in _headers.entries.toList())
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                SizedBox(
                  width: 200,
                  child: SelectableText(entry.key, style: mono),
                ),
                Expanded(child: SelectableText(entry.value, style: mono)),
                IconButton(
                  tooltip: '删除请求头',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => setState(() => _headers.remove(entry.key)),
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const Key('ext-header-add'),
            onPressed: () => _addHeader(context),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('新增请求头'),
          ),
        ),
        if (_headers.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '示例：Authorization → Bearer \${TAVILY_API_KEY}',
              style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          ),
      ],
    );
  }

  Future<void> _addHeader(BuildContext context) async {
    final name = TextEditingController();
    final value = TextEditingController(text: r'Bearer ${API_KEY}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('ext-header-dialog'),
        title: const Text('新增请求头'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const Key('ext-header-name-field'),
                controller: name,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Header 名',
                  hintText: 'Authorization',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('ext-header-value-field'),
                controller: value,
                decoration: const InputDecoration(
                  labelText: '值模板（可写 \${VAR}）',
                  helperText: '密钥请写成 \${变量名}，不要在这里粘贴真值',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('ext-header-save'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    final key = name.text.trim();
    final template = value.text.trim();
    name.dispose();
    value.dispose();
    if (ok != true || key.isEmpty) return;
    setState(() => _headers[key] = template);
  }

  Widget _endpointsEditor(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final allow = httpHostAllowlist(_draft());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('接口（工具）', style: Theme.of(context).textTheme.titleSmall),
            const Spacer(),
            OutlinedButton.icon(
              key: const Key('ext-endpoint-add'),
              onPressed: () => setState(() {
                _tools.add(ExtensionToolState(
                  name: 'new_api',
                  httpMethod: 'GET',
                  enabled: true,
                  urlTemplate: '',
                ));
              }),
              icon: const Icon(Icons.add, size: 16),
              label: const Text('新增接口'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '允许的主机：${allow.isEmpty ? '（填了 URL 模板后自动带出）' : allow.join(' / ')}'
          ' · 模型只能填参数表里声明的参数位（I6）',
          key: const Key('ext-http-allowlist'),
          style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        if (_tools.isEmpty)
          Text(
            '还没有接口：点「新增接口」声明 method / URL 模板 / 参数表。',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        for (var index = 0; index < _tools.length; index++)
          _endpointCard(context, index),
      ],
    );
  }

  Widget _endpointCard(BuildContext context, int index) {
    final scheme = Theme.of(context).colorScheme;
    final tool = _tools[index];
    final mono = TextStyle(
      fontFamily: AppFonts.mono,
      fontFamilyFallback: AppFonts.monoFallback,
      fontSize: 12.5,
    );
    final method = kHttpMethods.contains(tool.httpMethod) ? tool.httpMethod : 'GET';
    final needsBody = method != 'GET' && method != 'HEAD';
    return Container(
      key: ObjectKey(tool),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 窄窗口也不能溢出：工具名列吃弹性宽度，其余控件按内容收缩。
          // 这里不能用 SwitchListTile（Container 有背景色，ListTile 会触发
          // 「ink splashes may be invisible」断言），用 Text + Switch 就行。
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  key: Key('endpoint-name-$index'),
                  initialValue: tool.name,
                  style: mono,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: '工具名',
                  ),
                  onChanged: (value) => tool.name = value.trim(),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 96,
                child: DropdownButtonFormField<String>(
                  key: Key('endpoint-method-$index'),
                  initialValue: method,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(isDense: true, labelText: '方法'),
                  items: [
                    for (final item in kHttpMethods)
                      DropdownMenuItem(value: item, child: Text(item)),
                  ],
                  onChanged: (value) => setState(() {
                    tool.httpMethod = value ?? 'GET';
                  }),
                ),
              ),
              const SizedBox(width: 8),
              const Text('启用', style: TextStyle(fontSize: 12.5)),
              Switch(
                key: Key('endpoint-enable-$index'),
                value: tool.enabled && !tool.gone,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: (value) => setState(() {
                  tool.enabled = value;
                  tool.gone = false;
                }),
              ),
              IconButton(
                key: Key('endpoint-remove-$index'),
                tooltip: '删除接口',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                iconSize: 18,
                icon: const Icon(Icons.delete_outline),
                onPressed: () => setState(() => _tools.removeAt(index)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextFormField(
            key: Key('endpoint-url-$index'),
            initialValue: tool.urlTemplate,
            style: mono,
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'URL 模板',
              hintText: 'https://api.example.com/geo/{city}?lang={lang}  或  /v1/geo/{city}',
              helperText: '主机与路径固定写在这里；{参数} 由模型填写，\${VAR} 由宿主注入',
            ),
            onChanged: (value) => setState(() => tool.urlTemplate = value.trim()),
          ),
          const SizedBox(height: 8),
          TextFormField(
            key: Key('endpoint-desc-$index'),
            initialValue: tool.description,
            style: const TextStyle(fontSize: 12.5),
            decoration: const InputDecoration(
              isDense: true,
              labelText: '说明（发给模型）',
            ),
            onChanged: (value) => tool.description = value.trim(),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  '参数表（模型只能填这里的参数）',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                ),
              ),
              TextButton.icon(
                key: Key('param-add-$index'),
                onPressed: () => setState(() {
                  tool.params.add(HttpParamSpec(name: 'param${tool.params.length + 1}'));
                }),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('新增参数'),
              ),
            ],
          ),
          for (var p = 0; p < tool.params.length; p++)
            _paramRow(context, tool, index, p),
          if (needsBody) ...[
            const SizedBox(height: 6),
            TextFormField(
              key: Key('endpoint-body-$index'),
              initialValue: tool.bodyTemplate,
              maxLines: 2,
              style: mono,
              decoration: const InputDecoration(
                isDense: true,
                labelText: '固定 body 模板（JSON 对象，可写 \${VAR}；可留空）',
                hintText: '{"fixed": 1}',
              ),
              onChanged: (value) => tool.bodyTemplate = value.trim(),
            ),
          ],
          const SizedBox(height: 6),
          TextFormField(
            key: Key('endpoint-image-paths-$index'),
            initialValue: tool.imageResultPaths.join('\n'),
            maxLines: 2,
            style: mono,
            decoration: const InputDecoration(
              isDense: true,
              labelText: '图片结果路径（可空 = 自动识别；一行一个）',
              hintText: 'output.choices[].message.content[].image',
              helperText: '响应 JSON 里的图片 URL / base64 路径；命中后自动下载到 downloads/ 并作为图像附件附带',
            ),
            onChanged: (value) => setState(() {
              tool.imageResultPaths = value
                  .split(RegExp(r'[\n,，]'))
                  .map((item) => item.trim())
                  .where((item) => item.isNotEmpty)
                  .toList();
            }),
          ),
        ],
      ),
    );
  }

  Widget _paramRow(BuildContext context, ExtensionToolState tool, int index, int p) {
    final param = tool.params[p];
    return Padding(
      key: ValueKey('param-$index-$p-${param.name}'),
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        children: [
          // 三列都吃弹性宽度（固定宽 + 下拉在窄窗口里会 RenderFlex 溢出）。
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextFormField(
                  key: Key('param-name-$index-$p'),
                  initialValue: param.name,
                  style: const TextStyle(fontSize: 12),
                  decoration: const InputDecoration(isDense: true, labelText: '参数名'),
                  onChanged: (value) => param.name = value.trim(),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 2,
                child: DropdownButtonFormField<String>(
                  key: Key('param-location-$index-$p'),
                  initialValue: kHttpParamLocations.contains(param.location)
                      ? param.location
                      : kHttpParamQuery,
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(isDense: true, labelText: '位置'),
                  items: [
                    for (final item in kHttpParamLocations)
                      DropdownMenuItem(value: item, child: Text(item)),
                  ],
                  onChanged: (value) =>
                      setState(() => param.location = value ?? kHttpParamQuery),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 2,
                child: DropdownButtonFormField<String>(
                  key: Key('param-type-$index-$p'),
                  initialValue: kHttpParamTypes.contains(param.type) ? param.type : 'string',
                  isDense: true,
                  isExpanded: true,
                  decoration: const InputDecoration(isDense: true, labelText: '类型'),
                  items: [
                    for (final item in kHttpParamTypes)
                      DropdownMenuItem(value: item, child: Text(item)),
                  ],
                  onChanged: (value) => setState(() => param.type = value ?? 'string'),
                ),
              ),
              const SizedBox(width: 2),
              Tooltip(
                message: '必填',
                child: Checkbox(
                  key: Key('param-required-$index-$p'),
                  value: param.required,
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: (value) => setState(() => param.required = value ?? false),
                ),
              ),
              IconButton(
                key: Key('param-remove-$index-$p'),
                tooltip: '删除参数',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                iconSize: 18,
                icon: const Icon(Icons.close),
                onPressed: () => setState(() => tool.params.removeAt(p)),
              ),
            ],
          ),
          const SizedBox(height: 2),
          TextFormField(
            initialValue: param.enumValues.join(','),
            style: const TextStyle(fontSize: 12),
            decoration: const InputDecoration(
              isDense: true,
              labelText: '枚举（逗号分隔，可空）',
            ),
            onChanged: (value) {
              param.enumValues = value
                  .split(RegExp(r'[,，]'))
                  .map((item) => item.trim())
                  .where((item) => item.isNotEmpty)
                  .toList();
            },
          ),
        ],
      ),
    );
  }
}

/// 编辑器里的槽位行：登记 / 切密钥 / 切必需。
class _SlotEditor extends StatelessWidget {
  const _SlotEditor({
    super.key,
    required this.name,
    required this.slot,
    required this.registered,
    required this.source,
    required this.configured,
    required this.onChange,
    required this.onRemove,
  });

  final String name;
  final EnvSlot slot;
  final bool registered;
  final String source;
  final bool configured;
  final ValueChanged<EnvSlot> onChange;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = configured ? scheme.primary : scheme.error;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  '\${$name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AppFonts.mono,
                    fontFamilyFallback: AppFonts.monoFallback,
                    fontSize: 12.5,
                    color: scheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Icon(
                configured ? Icons.check_circle_outline : Icons.error_outline,
                size: 15,
                color: color,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  configured ? source : '未解析',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: color),
                ),
              ),
              const Spacer(),
              if (!registered)
                FilledButton.tonal(
                  key: Key('slot-register-$name'),
                  onPressed: () => onChange(EnvSlot(name: name)),
                  child: const Text('登记为槽位'),
                )
              else
                TextButton(
                  key: Key('slot-unregister-$name'),
                  onPressed: onRemove,
                  child: const Text('取消登记'),
                ),
            ],
          ),
          if (registered)
            // 不能在这里用 SwitchListTile：外层 Container 有背景色，ListTile 会
            // 触发「ink splashes may be invisible」断言（与导入弹窗同一个坑）。
            Wrap(
              spacing: 16,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('密钥', style: TextStyle(fontSize: 12.5)),
                    Switch(
                      key: Key('slot-secret-$name'),
                      value: slot.isSecret,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onChanged: (value) => onChange(slot.copyWith(isSecret: value)),
                    ),
                  ],
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('必需', style: TextStyle(fontSize: 12.5)),
                    Switch(
                      key: Key('slot-required-$name'),
                      value: slot.required,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onChanged: (value) =>
                          onChange(slot.copyWith(required: value)),
                    ),
                  ],
                ),
              ],
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- 会话侧

/// 会话「更多操作 → 扩展应用工具」：把启用的扩展工具写进 `session.tools`。
///
/// 会话级裁剪仍然只看 `<tools>`（不变量：它是唯一依据），这里只是给它一个入口。
Future<void> showExtensionToolsDialog(
  BuildContext context,
  AppState state,
  Session session,
) async {
  final hub = state.extensionHub;
  await showDialog<void>(
    context: context,
    builder: (context) => ChangeNotifierProvider<ExtensionHub>.value(
      value: hub,
      child: _SessionExtensionsDialog(state: state, session: session),
    ),
  );
}

class _SessionExtensionsDialog extends StatelessWidget {
  const _SessionExtensionsDialog({required this.state, required this.session});

  final AppState state;
  final Session session;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hub = context.watch<ExtensionHub>();
    final apps = state.extensions.where((app) => app.enabled).toList();
    return AlertDialog(
      key: const Key('session-extensions-dialog'),
      title: const Text('本会话可用的扩展工具'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '勾选后立即对本会话生效（写入会话的工具名单）。'
                '缺密钥或类型未接通的扩展不会出现在这里。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 10),
              if (apps.isEmpty) const Text('还没有启用任何扩展应用。'),
              for (final app in apps)
                () {
                  final status = hub.statusFor(app);
                  final usable = hub.isUsable(app);
                  final offered = app.tools
                      .where((tool) => tool.enabled && !tool.gone)
                      .toList();
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              app.name,
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 8),
                            _StatusChip(status: status, error: hub.liveOf(app).error),
                          ],
                        ),
                        if (!usable)
                          Text(
                            status == ExtensionStatus.missingSlots
                                ? '缺环境变量：${hub.resolve(app).missing.join(' / ')}'
                                : '${app.kind.label} 当前不可用',
                            style: TextStyle(fontSize: 11.5, color: scheme.error),
                          )
                        else if (offered.isEmpty)
                          Text(
                            '该扩展还没有勾选工具',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: scheme.onSurfaceVariant,
                            ),
                          )
                        else
                          Wrap(
                            spacing: 14,
                            runSpacing: 2,
                            children: [
                              for (final tool in offered)
                                () {
                                  final model = app.modelToolName(tool.name);
                                  final checked = session.tools.contains(model);
                                  return CheckboxListTile(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    controlAffinity: ListTileControlAffinity.leading,
                                    value: checked,
                                    title: Text(
                                      '${tool.name}\n$model',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontFamily: AppFonts.mono,
                                        fontFamilyFallback: AppFonts.monoFallback,
                                      ),
                                    ),
                                    onChanged: (value) async {
                                      if (value ?? false) {
                                        if (!session.tools.contains(model)) {
                                          session.tools = [...session.tools, model];
                                        }
                                      } else {
                                        session.tools = session.tools
                                            .where((name) => name != model)
                                            .toList();
                                      }
                                      await state.persistSession(session);
                                      if (context.mounted) Navigator.pop(context);
                                    },
                                  );
                                }(),
                            ],
                          ),
                      ],
                    ),
                  );
                }(),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
        TextButton(
          onPressed: () {
            Navigator.pop(context);
            Navigator.of(
              context,
              rootNavigator: true,
            ).push(MaterialPageRoute(builder: (_) => const ExtensionsPage()));
          },
          child: const Text('管理扩展…'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- mcp.json 导入

/// `mcp.json` 导入向导（E2）：粘贴或选文件 → 解析 → 预览（明文密钥提取）→ 导入。
class _McpImportDialog extends StatefulWidget {
  const _McpImportDialog({required this.state});

  final AppState state;

  @override
  State<_McpImportDialog> createState() => _McpImportDialogState();
}

class _McpImportDialogState extends State<_McpImportDialog> {
  final TextEditingController _text = TextEditingController();
  McpImportResult? _result;
  final Set<int> _selected = <int>{};
  bool _extract = true;
  bool _busy = false;
  String _message = '';

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _parse() {
    final result = parseMcpJson(_text.text);
    setState(() {
      _result = result;
      _selected
        ..clear()
        ..addAll(<int>[
          for (var i = 0; i < result.entries.length; i++) i,
        ]);
      _message = result.error;
    });
  }

  Future<void> _pickFile() async {
    try {
      final picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const <String>['json'],
        dialogTitle: '选择 mcp.json',
      );
      final bytes = picked.isNotEmpty ? await picked.first.readAsBytes() : null;
      if (bytes == null) return;
      _text.text = utf8.decode(bytes, allowMalformed: true);
      _parse();
    } catch (error) {
      if (mounted) setState(() => _message = '读取文件失败：$error');
    }
  }

  Future<void> _apply() async {
    final result = _result;
    if (result == null || _selected.isEmpty || _busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    var imported = 0;
    var secrets = 0;
    for (final index in _selected.toList()..sort()) {
      final entry = result.entries[index];
      await widget.state.createExtension(entry.buildApp(extractSecrets: _extract));
      imported++;
      if (_extract) {
        for (final secret in entry.secrets) {
          await widget.state.setExtensionSlotValue(secret.varName, secret.value);
          secrets++;
        }
      }
    }
    if (!mounted) return;
    Navigator.pop(context, imported);
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          '已导入 $imported 个扩展'
          '${secrets > 0 ? '；$secrets 个密钥已存入本机保管库（值不进定义文件；建议改用系统环境变量）' : ''}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final result = _result;
    final mono = TextStyle(
      fontFamily: AppFonts.mono,
      fontFamilyFallback: AppFonts.monoFallback,
      fontSize: 11.5,
    );
    return AlertDialog(
      key: const Key('mcp-import-dialog'),
      title: const Text('从 MCP 配置导入'),
      content: SizedBox(
        width: 660,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '粘贴 Claude Desktop / Cursor 的 mcp.json（{"mcpServers": {…}}），'
                '或选择文件。导入时会把明文密钥提取成环境变量槽位：定义里只留 \${VAR}，'
                '值写进本机保管库。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton.icon(
                    key: const Key('mcp-import-file'),
                    onPressed: _pickFile,
                    icon: const Icon(Icons.upload_file, size: 16),
                    label: const Text('选择文件…'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.tonal(
                    key: const Key('mcp-import-parse'),
                    onPressed: _parse,
                    child: const Text('解析'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('mcp-import-text'),
                controller: _text,
                maxLines: 6,
                style: mono,
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '{"mcpServers": {"amap": {"command": "npx", "args": [...]}}}',
                  border: OutlineInputBorder(),
                ),
              ),
              if (_message.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _message,
                    key: const Key('mcp-import-message'),
                    style: TextStyle(fontSize: 12.5, color: scheme.error),
                  ),
                ),
              if (result != null && result.ok) ...[
                const SizedBox(height: 10),
                SwitchListTile(
                  key: const Key('mcp-import-extract'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: _extract,
                  title: const Text('提取明文密钥为环境变量槽位（推荐）'),
                  subtitle: const Text(
                    '原位置替换为 \${VAR}；取消勾选则密钥会留在定义文件里',
                    style: TextStyle(fontSize: 11.5),
                  ),
                  onChanged: (value) => setState(() => _extract = value),
                ),
                for (var i = 0; i < result.entries.length; i++)
                  _entryCard(result.entries[i], i),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('mcp-import-cancel'),
          onPressed: () => Navigator.pop(context, 0),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('mcp-import-apply'),
          onPressed: result == null || _selected.isEmpty || _busy ? null : _apply,
          child: Text(_selected.isEmpty ? '导入' : '导入所选（${_selected.length}）'),
        ),
      ],
    );
  }

  Widget _entryCard(McpImportEntry entry, int index) {
    final scheme = Theme.of(context).colorScheme;
    final mono = TextStyle(
      fontFamily: AppFonts.mono,
      fontFamilyFallback: AppFonts.monoFallback,
      fontSize: 11.5,
    );
    final checked = _selected.contains(index);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ListTile 会往最近的 Material 上画水波，容器有背景色时必须自己套一层
          // Material（否则 debug 断言报「background color or ink splashes may be invisible」）。
          Material(
            color: Colors.transparent,
            child: CheckboxListTile(
              key: Key('mcp-import-entry-${entry.serverName}'),
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              value: checked,
              title: Text(
                '${entry.serverName}  ·  ${entry.kind.label}',
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              subtitle: SelectableText(entry.summary, style: mono),
              onChanged: (value) => setState(() {
                if (value ?? false) {
                  _selected.add(index);
                } else {
                  _selected.remove(index);
                }
              }),
            ),
          ),
          if (entry.secrets.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '⚠ 检测到 ${entry.secrets.length} 处明文密钥'
                    '${_extract ? '（将提取为槽位）' : '（不会提取，会留在定义里！）'}',
                    style: TextStyle(
                      fontSize: 12,
                      color: _extract ? scheme.tertiary : scheme.error,
                    ),
                  ),
                  const SizedBox(height: 2),
                  for (final secret in entry.secrets)
                    Text(
                      '${secret.where} → \${${secret.varName}}  （${secret.maskedTail}）',
                      style: mono,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- 接口文档导入

/// 「给 Agent 的接口接入文档编写提示词」弹窗（可查看 / 复制）。
///
/// 两个入口共用：扩展页顶栏的图标按钮，以及「从接口文档创建」弹窗里的
/// 「查看给 Agent 的编写提示词」。文案来自 [kHttpApiDocAgentPrompt]。
Future<void> showHttpApiDocAgentPromptDialog(BuildContext context) async {
  final copied = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final scheme = Theme.of(dialogContext).colorScheme;
      return AlertDialog(
        key: const Key('http-doc-prompt-dialog'),
        title: const Text('给 Agent 的接口接入文档编写提示词'),
        content: SizedBox(
          width: 680,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '把这段提示词发给 Agent（例如本应用的会话），让它按格式写出接口接入文档；'
                '再把 Agent 输出的文档贴进「导入 ▾ → 从接口文档创建」。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    border: Border.all(color: scheme.outlineVariant),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      kHttpApiDocAgentPrompt,
                      key: const Key('http-doc-prompt-text'),
                      style: TextStyle(
                        fontFamily: AppFonts.mono,
                        fontFamilyFallback: AppFonts.monoFallback,
                        fontSize: 11.5,
                        height: 1.45,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const Key('http-doc-prompt-copy'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('复制提示词'),
          ),
          FilledButton(
            key: const Key('http-doc-prompt-close'),
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('关闭'),
          ),
        ],
      );
    },
  );
  if (copied != true || !context.mounted) return;
  await Clipboard.setData(const ClipboardData(text: kHttpApiDocAgentPrompt));
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(const SnackBar(content: Text('已复制接口接入文档编写提示词')));
}

/// 从「给 Agent 的接口接入文档」解析并预览，返回解析结果（`null` = 取消）。
///
/// 两个入口共用：扩展页「导入 ▾ → 从接口文档创建」，以及 HTTP API 封装编辑器的
/// 「从接口文档解析填充」。
class _HttpDocImportDialog extends StatefulWidget {
  const _HttpDocImportDialog({this.applyLabel = '创建扩展'});

  final String applyLabel;

  @override
  State<_HttpDocImportDialog> createState() => _HttpDocImportDialogState();
}

class _HttpDocImportDialogState extends State<_HttpDocImportDialog> {
  final TextEditingController _text = TextEditingController();
  HttpApiDocImport? _doc;
  String _message = '';

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _parse() {
    final doc = parseHttpApiDoc(_text.text);
    setState(() {
      _doc = doc.ok ? doc : null;
      _message = doc.ok ? '' : doc.error;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final doc = _doc;
    final mono = TextStyle(
      fontFamily: AppFonts.mono,
      fontFamilyFallback: AppFonts.monoFallback,
      fontSize: 11.5,
    );
    return AlertDialog(
      key: const Key('http-doc-dialog'),
      title: const Text('从接口文档创建（HTTP API 封装）'),
      content: SizedBox(
        width: 680,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '把「给 Agent 的接入说明」整段贴进来（应用地址 / API Key / 鉴权头 / 端点列表）。'
                '解析后 API Key 会提成环境变量槽位：定义里只留 \${VAR}，值存进本机保管库。'
                '导入的接口默认不启用，请在工具表里勾选。',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('http-doc-text'),
                controller: _text,
                maxLines: 8,
                style: mono,
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '应用地址：https://example.com/\n'
                      'API Key：xxxx\n'
                      '鉴权：所有请求带请求头 X-API-Key: xxxx\n'
                      '- 问卷列表：GET https://example.com/admin/api/questionnaires\n'
                      '- 上传问卷：POST https://example.com/admin/import\n'
                      '  body: {"slug": "<标识>", "content": "<整份 md>"}',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  FilledButton.tonal(
                    key: const Key('http-doc-parse'),
                    onPressed: _parse,
                    child: const Text('解析文档'),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    key: const Key('http-doc-prompt-open'),
                    onPressed: () => showHttpApiDocAgentPromptDialog(context),
                    child: const Text('查看给 Agent 的编写提示词'),
                  ),
                ],
              ),
              if (_message.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _message,
                    key: const Key('http-doc-message'),
                    style: TextStyle(fontSize: 12.5, color: scheme.error),
                  ),
                ),
              if (doc != null) ...[
                const SizedBox(height: 10),
                Container(
                  key: const Key('http-doc-preview'),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    border: Border.all(color: scheme.outlineVariant),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${doc.name}  ·  slug ${doc.slug}',
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      if (doc.baseUrl.isNotEmpty)
                        SelectableText('服务地址：${doc.baseUrl}', style: mono),
                      if (doc.headers.isNotEmpty)
                        SelectableText(
                          '请求头：${doc.headers.entries.map((e) => '${e.key}: ${e.value}').join('  ')}',
                          style: mono,
                        ),
                      for (final secret in doc.secrets)
                        Text(
                          '密钥：\${${secret.varName}}  （${secret.maskedTail}，来自 ${secret.where}）',
                          style: mono,
                        ),
                      if (doc.guide.isNotEmpty)
                        Text(
                          '使用说明（会发给模型）：${doc.guide}',
                          key: const Key('http-doc-guide'),
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      for (final note in doc.notes)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '⚠ $note',
                            style: TextStyle(fontSize: 11.5, color: scheme.tertiary),
                          ),
                        ),
                      const SizedBox(height: 6),
                      Text(
                        '接口（${doc.tools.length} 个，默认不启用）',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                      for (final tool in doc.tools)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SelectableText(
                                '${tool.httpMethod} ${tool.urlTemplate}    # ${tool.name}',
                                style: mono,
                              ),
                              if (tool.description.isNotEmpty)
                                Text(
                                  tool.description,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              if (tool.params.isNotEmpty)
                                Text(
                                  '参数：${tool.params.map((p) => '${p.name}(${p.location}${p.type == 'string' ? '' : '·${p.type}'})').join('  ')}',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('http-doc-cancel'),
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('http-doc-apply'),
          onPressed: doc == null ? null : () => Navigator.pop(context, doc),
          child: Text(doc == null ? widget.applyLabel : '${widget.applyLabel}（${doc.tools.length} 个接口）'),
        ),
      ],
    );
  }
}
