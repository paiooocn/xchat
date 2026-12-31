import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../agent/tools/builtin_tools.dart';
import '../../core/app_brand.dart';
import '../../core/app_paths.dart';
import '../../core/app_version.dart';
import '../../core/window_prefs.dart';
import '../../models/app_config.dart';
import '../../models/search_engine_config.dart';
import '../../models/session_params.dart';
import '../../state/app_state.dart';
import 'shared_folder_settings.dart';
import 'agent_prompts_page.dart';
import 'compress_prompts_page.dart';
import 'font_test_page.dart';
import 'templates_page.dart';
import '../../util/editor_launcher.dart';
import '../widgets/confirm_dialog.dart';

/// Global application settings.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _editor = TextEditingController();
  final _limit = TextEditingController();
  final _recentSessions = TextEditingController();
  final _maxAttachment = TextEditingController();
  final _maxFileAttachment = TextEditingController();
  final _noteAutoSave = TextEditingController();
  final _continuePrompt = TextEditingController();
  final _root = TextEditingController();
  final _httpProxy = TextEditingController();
  final _httpsProxy = TextEditingController();
  final _noProxy = TextEditingController();
  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    final config = context.read<AppState>().config;
    _editor.text = config.editorCommand;
    _limit.text = config.defaultToolCallsLimit.toString();
    _recentSessions.text = config.recentSessionCount.toString();
    _maxAttachment.text = _mbText(config.maxAttachmentBytes);
    _maxFileAttachment.text = _mbText(config.maxFileAttachmentBytes);
    _noteAutoSave.text = config.noteAutoSaveSeconds.toString();
    _continuePrompt.text = config.continuePrompt;
    _root.text = AppPaths.instance.root;
    _httpProxy.text = config.proxy.httpProxy;
    _httpsProxy.text = config.proxy.httpsProxy;
    _noProxy.text = config.proxy.noProxy;
    _loaded = true;
  }

  @override
  void dispose() {
    _editor.dispose();
    _limit.dispose();
    _recentSessions.dispose();
    _maxAttachment.dispose();
    _maxFileAttachment.dispose();
    _noteAutoSave.dispose();
    _continuePrompt.dispose();
    _root.dispose();
    _httpProxy.dispose();
    _httpsProxy.dispose();
    _noProxy.dispose();
    super.dispose();
  }

  /// bytes → the MB string shown in a cap field (whole MB prints without `.0`).
  String _mbText(int bytes) =>
      (bytes / (1024 * 1024)).toStringAsFixed(bytes % (1024 * 1024) == 0 ? 0 : 1);

  /// MB text → bytes, clamped to [cap]; empty / unparsable falls back to
  /// [fallback], `0` or negative means "no limit".
  int _parseMb(String text, {required int fallback, required int cap}) {
    final mb = double.tryParse(text.trim());
    if (mb == null) return fallback;
    if (mb <= 0) return 0;
    return (mb * 1024 * 1024).round().clamp(0, cap);
  }

  Future<void> _save(AppState state) async {
    final config = state.config;
    config.editorCommand = _editor.text.trim();
    config.defaultToolCallsLimit = int.tryParse(_limit.text.trim()) ?? 0;
    config.recentSessionCount =
        (int.tryParse(_recentSessions.text.trim()) ?? kDefaultRecentSessionCount)
            .clamp(kMinRecentSessionCount, kMaxRecentSessionCount);
    config.maxAttachmentBytes = _parseMb(
      _maxAttachment.text,
      fallback: kDefaultMaxAttachmentBytes,
      cap: kMaxAttachmentBytesCap,
    );
    config.maxFileAttachmentBytes = _parseMb(
      _maxFileAttachment.text,
      fallback: kDefaultMaxFileAttachmentBytes,
      cap: kMaxFileAttachmentBytesCap,
    );
    config.noteAutoSaveSeconds = (int.tryParse(_noteAutoSave.text.trim()) ??
            kDefaultNoteAutoSaveSeconds)
        .clamp(kMinNoteAutoSaveSeconds, kMaxNoteAutoSaveSeconds);
    config.continuePrompt = _continuePrompt.text;
    config.proxy
      ..httpProxy = _httpProxy.text.trim()
      ..httpsProxy = _httpsProxy.text.trim()
      ..noProxy = _noProxy.text.trim();
    await state.saveConfig();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('已保存')));
    }
  }

  /// 升级用户一键把续判提示词同步成新默认（默认文案变过，老配置里还是旧的）。
  Future<void> _resetContinuePrompt(AppState state) async {
    setState(() => _continuePrompt.text = kDefaultContinuePrompt);
    state.config.continuePrompt = kDefaultContinuePrompt;
    await state.saveConfig();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已把自动续判提示词设为默认')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final config = state.config;
    return Scaffold(
      appBar: AppBar(
        title: const Text('设置'),
        actions: [TextButton(onPressed: () => _save(state), child: const Text('保存'))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _section('数据目录'),
          Text(PathsSection.label(PathsSection.current)),
          if (Platform.isAndroid)
            const SharedFolderSettings()
          else ...[
            TextField(
              controller: _root,
              decoration: const InputDecoration(labelText: '$kAppBrandName 根目录'),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: () async {
                    try {
                      await AppPaths.setRoot(_root.text.trim());
                    } catch (error) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('目录不可用，未保存: $error')),
                        );
                      }
                      return;
                    }
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('已保存。请在当前任务结束后重启 XChat 切换目录；本次运行仍使用原目录。')),
                      );
                    }
                  },
                  child: const Text('保存目录（重启生效）'),
                ),
                OutlinedButton(
                  onPressed: () => openInEditor(AppPaths.instance.configFile, config.editorCommand),
                  child: const Text('打开 config.json'),
                ),
              ],
            ),
          ],
          _section('项目记忆索引'),
          Text(
            '项目的记忆索引在工作目录下的 .memory/（README / STATE / ARCHITECTURE / '
            'GOTCHAS / MAP / PROMPT）。没有 .memory/ 的项目可以在这里一次性补齐，'
            '补齐后该项目的新会话会自动注入记忆协议；已有的文件不会被覆盖。',
            style: const TextStyle(fontSize: 12, color: Colors.grey),
          ),
          const SizedBox(height: 8),
          Text(
            '共 ${state.projects.length + state.archivedProjects.length} 个项目，'
            '其中 ${state.projectsWithoutMemory().length} 个缺少 .memory/',
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              OutlinedButton(
                onPressed: () async {
                  final count = await state.backfillProjectMemory();
                  if (!context.mounted) return;
                  setState(() {});
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('已补齐 $count 个项目的记忆索引')),
                  );
                },
                child: const Text('一键补齐全部项目'),
              ),
            ],
          ),
          _section('智能体'),
          ListTile(
            leading: const Icon(Icons.tune),
            title: const Text('系统提示词'),
            subtitle: const Text('配置智能体角色、预览模拟请求和管理版本'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => AgentPromptsPage.forRoot(state.paths.root),
              ),
            ),
          ),
          _section('压缩会话'),
          Row(
            children: [
              OutlinedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const CompressPromptsPage()),
                ),
                child: const Text('维护预置压缩提示词'),
              ),
            ],
          ),
          _section('会话模板'),
          _defaultTemplatePicker(state, config),
          _section('默认参数'),
          TextField(
            controller: _limit,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '默认工具调用上限（0=不允许调用工具）'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _recentSessions,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: '侧栏「最近会话」数量（0=不显示）',
              helperText: '边栏「全局会话」上方的下拉菜单列出最近使用的 n 个会话'
                  '（含全局与项目会话；默认 5，可填 0–50）',
              helperMaxLines: 2,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _maxAttachment,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: '单张图片体积上限（MB，0=不限制）',
              helperText: '图片以 base64 内联进请求体，超限的图片会被拒绝'
                  '（用户选图与 Agent 附加图片共用此上限）',
              helperMaxLines: 2,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _maxFileAttachment,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: '单个非图片文件体积上限（MB，0=不限制）',
              helperText: '非图片文件仅向模型提供路径。沙箱内文件直接引用，'
                  '沙箱外文件复制到 externals/，同名时自动加序号。',
              helperMaxLines: 3,
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<ThinkingSwitch>(
            initialValue: config.defaultParams.thinking,
            decoration: const InputDecoration(labelText: '默认思考开关'),
            items: const [
              DropdownMenuItem(value: ThinkingSwitch.auto, child: Text('auto')),
              DropdownMenuItem(value: ThinkingSwitch.on, child: Text('on')),
              DropdownMenuItem(value: ThinkingSwitch.off, child: Text('off')),
            ],
            onChanged: (value) async {
              config.defaultParams.thinking = value ?? ThinkingSwitch.auto;
              await state.saveConfig();
            },
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<ContinueMode>(
            initialValue: config.continueMode,
            decoration: const InputDecoration(labelText: '达到工具上限后的处理'),
            items: const [
              DropdownMenuItem(value: ContinueMode.model, child: Text('模型自判（默认）')),
              DropdownMenuItem(value: ContinueMode.ask, child: Text('询问用户')),
              DropdownMenuItem(value: ContinueMode.stop, child: Text('直接结束')),
            ],
            onChanged: (value) async {
              config.continueMode = value ?? ContinueMode.model;
              await state.saveConfig();
            },
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _continuePrompt,
            minLines: 3,
            maxLines: 6,
            decoration: const InputDecoration(
              labelText: '自动续判提示词（{n} = 累计工具调用次数）',
            ),
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => _resetContinuePrompt(state),
              icon: const Icon(Icons.restart_alt, size: 18),
              label: const Text('设为默认自动续判提示词'),
            ),
          ),
          _section('首页专长会话工具'),
          _expertiseToolsPicker(state, config),
          _section('笔记'),
          TextField(
            controller: _noteAutoSave,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: '笔记自动保存间隔（秒，停止输入后）',
              helperText: '停止输入这么久后自动落盘；默认 10 秒，可填 1–3600',
            ),
          ),
          _section('搜索引擎（按顺序依次回退）'),
          for (var i = 0; i < config.searchEngines.length; i++)
            Builder(builder: (context) {
              final engine = config.searchEngines[i];
              return Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: Column(
                  children: [
                    ListTile(
                      title: Text(engine.name),
                      subtitle: Text(_engineSubtitle(engine)),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: '上移',
                            iconSize: 18,
                            icon: const Icon(Icons.arrow_upward),
                            onPressed: i == 0 ? null : () => _moveEngine(state, i, -1),
                          ),
                          IconButton(
                            tooltip: '下移',
                            iconSize: 18,
                            icon: const Icon(Icons.arrow_downward),
                            onPressed: i == config.searchEngines.length - 1
                                ? null
                                : () => _moveEngine(state, i, 1),
                          ),
                          IconButton(
                            tooltip: '编辑',
                            iconSize: 18,
                            icon: const Icon(Icons.edit_outlined),
                            onPressed: () => _editEngine(state, i),
                          ),
                          IconButton(
                            tooltip: '删除',
                            iconSize: 18,
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => _removeEngine(state, i),
                          ),
                        ],
                      ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: SwitchListTile(
                            dense: true,
                            value: engine.enabled,
                            title: const Text('启用'),
                            onChanged: (value) async {
                              engine.enabled = value;
                              await state.saveConfig();
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => _editEngine(state, -1),
              icon: const Icon(Icons.add),
              label: const Text('添加搜索引擎'),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _httpProxy,
            decoration: const InputDecoration(
              labelText: 'http_proxy（如 http://127.0.0.1:7890，留空直连）',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _httpsProxy,
            decoration: const InputDecoration(labelText: 'https_proxy'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _noProxy,
            decoration: const InputDecoration(
              labelText: 'no_proxy（如 localhost,127.0.0.1,::1,192.168.0.0/16,10.0.0.0/8,172.16.0.0/12）',
            ),
          ),
          SwitchListTile(
            value: config.proxy.applyToHttpFetch,
            title: const Text('在 http_fetch 上启用代理'),
            onChanged: (value) async {
              config.proxy.applyToHttpFetch = value;
              setState(() {});
              await state.saveConfig();
            },
          ),
          _section('外观与编辑'),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'system', label: Text('跟随系统')),
              ButtonSegment(value: 'light', label: Text('亮')),
              ButtonSegment(value: 'dark', label: Text('暗')),
            ],
            selected: {config.themeMode},
            onSelectionChanged: (value) async {
              config.themeMode = value.first;
              await state.saveConfig();
            },
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: Text('窗口尺寸（桌面端）'),
          ),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            segments: [
              for (final size in kWindowSizes)
                ButtonSegment(value: size, label: Text(size)),
            ],
            selected: {config.windowSize},
            onSelectionChanged: (value) async {
              config.windowSize = value.first;
              final messenger = ScaffoldMessenger.of(context);
              await state.saveConfig();
              var text = '窗口尺寸已设为 ${value.first}';
              if (isDesktopWindow) {
                // Apply immediately; `applyWindowSize` is idempotent so the
                // startup re-apply stays harmless.
                await applyWindowSize(value.first);
                text += '，已生效';
              } else {
                text += '，下次启动生效';
              }
              messenger.showSnackBar(SnackBar(content: Text(text)));
            },
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _editor,
            decoration: const InputDecoration(
              labelText: '外部编辑器命令（{file} 占位，如 code --goto {file}）',
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => showFontTestDialog(context),
              icon: const Icon(Icons.text_fields),
              label: const Text('字体显示测试'),
            ),
          ),
          _section('关于'),
          const Text('$kAppBrandName · Flutter · ReAct Agent · XML 会话'),
          _section('本机信息'),
          SelectableText(
            _machineInfo(),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  /// 默认会话模板下拉：首页未指定模板时按它建会话。
  Widget _defaultTemplatePicker(AppState state, AppConfig config) {
    final templates = state.templates;
    // The configured template may have been deleted — fall back to "unset".
    final current = templates.any((t) => t.id == config.defaultTemplateId)
        ? config.defaultTemplateId
        : '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownButtonFormField<String>(
          key: ValueKey('default_template_$current'),
          initialValue: current,
          decoration: const InputDecoration(
            labelText: '默认会话模板',
            helperText: '首页未指定会话模板时按此模板建会话；留空则需先选择模板',
          ),
          items: [
            const DropdownMenuItem(value: '', child: Text('（未指定）')),
            for (final template in templates)
              DropdownMenuItem(
                value: template.id,
                child: Text(
                  template.name.isEmpty ? '(未命名模板)' : template.name,
                ),
              ),
          ],
          onChanged: (value) async {
            config.defaultTemplateId = value ?? '';
            await state.saveConfig();
          },
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const TemplatesPage()),
            ),
            icon: const Icon(Icons.dashboard_customize_outlined),
            label: const Text('管理会话模板'),
          ),
        ),
      ],
    );
  }

  Future<void> _moveEngine(AppState state, int index, int delta) async {
    final list = state.config.searchEngines;
    final target = index + delta;
    if (target < 0 || target >= list.length) return;
    final item = list.removeAt(index);
    list.insert(target, item);
    await state.saveConfig();
  }

  Future<void> _removeEngine(AppState state, int index) async {
    final name = state.config.searchEngines[index].name;
    final ok = await confirmDelete(context, '搜索引擎「$name」');
    if (!ok) return;
    state.config.searchEngines.removeAt(index);
    await state.saveConfig();
  }

  Future<void> _editEngine(AppState state, int index) async {
    final existing = index >= 0 ? state.config.searchEngines[index] : null;
    final engine = existing ??
        SearchEngineConfig(id: 'engine_${state.config.searchEngines.length}', name: '新引擎');
    final name = TextEditingController(text: engine.name);
    final url = TextEditingController(text: engine.urlTemplate);
    final result = TextEditingController(text: engine.resultSelector);
    final title = TextEditingController(text: engine.titleSelector);
    final link = TextEditingController(text: engine.linkSelector);
    final snippet = TextEditingController(text: engine.snippetSelector);
    final readySelector = TextEditingController(text: engine.readySelector);
    final nextSelector = TextEditingController(text: engine.nextSelector);
    final pages = TextEditingController(text: '${engine.pages}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
        title: Text(existing == null ? '添加搜索引擎' : '编辑搜索引擎'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (existing == null) ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final preset in SearchEngineConfig.defaults())
                        ActionChip(
                          label: Text(preset.name),
                          onPressed: () {
                            name.text = preset.name;
                            url.text = preset.urlTemplate;
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(controller: name, decoration: const InputDecoration(labelText: '名称')),
                const SizedBox(height: 12),
                TextField(
                  controller: url,
                  decoration: const InputDecoration(
                    labelText: '搜索 URL 模板（{query} 占位，如 https://example.com/search?q={query}）',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(controller: result, decoration: const InputDecoration(labelText: '结果条目选择器（CSS）')),
                const SizedBox(height: 12),
                TextField(controller: title, decoration: const InputDecoration(labelText: '标题选择器（CSS）')),
                const SizedBox(height: 12),
                TextField(controller: link, decoration: const InputDecoration(labelText: '链接选择器（CSS）')),
                const SizedBox(height: 12),
                TextField(controller: snippet, decoration: const InputDecoration(labelText: '摘要选择器（CSS）')),
                const SizedBox(height: 12),
                TextField(
                  controller: readySelector,
                  decoration: const InputDecoration(labelText: '就绪选择器（CSS，等待其出现再解析，可空）'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nextSelector,
                  decoration: const InputDecoration(
                    labelText: '下一页选择器（CSS，用于聚合多页结果；空=只取第 1 页）',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: pages,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '聚合页数（1–10，多页结果合并成一个列表）',
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          FilledButton(
            onPressed: () {
              // Without a {query} placeholder every search would fetch the
              // same fixed page — reject it up front.
              if (!url.text.trim().contains('{query}')) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('搜索 URL 模板必须包含 {query} 占位符')),
                );
                return;
              }
              Navigator.pop(context, true);
            },
            child: const Text('确定'),
          ),
        ],
        ),
      ),
    );
    if (ok != true) return;
    engine
      ..name = name.text.trim().isEmpty ? '新引擎' : name.text.trim()
      ..urlTemplate = url.text.trim()
      ..resultSelector = result.text.trim()
      ..titleSelector = title.text.trim()
      ..linkSelector = link.text.trim()
      ..snippetSelector = snippet.text.trim()
      ..readySelector = readySelector.text.trim()
      ..nextSelector = nextSelector.text.trim()
      ..pages = (int.tryParse(pages.text.trim()) ?? 1).clamp(1, 10);
    if (existing == null) state.config.searchEngines.add(engine);
    await state.saveConfig();
  }

  String _engineSubtitle(SearchEngineConfig engine) =>
      '${engine.label} · ${engine.urlTemplate}';

  /// Local machine info shown at the bottom of the settings page.
  String _machineInfo() {
    String safe(String Function() read) {
      try {
        return read();
      } catch (_) {
        return '未知';
      }
    }

    final lines = <String>[
      '应用版本: $kAppVersionFull',
      '操作系统: ${safe(() => Platform.operatingSystem)} '
          '${safe(() => Platform.operatingSystemVersion)}',
      '主机名: ${safe(() => Platform.localHostname)}',
      '逻辑处理器: ${safe(() => '${Platform.numberOfProcessors} 核')}',
      '数据目录: ${AppPaths.isReady ? AppPaths.instance.root : '未初始化'}',
    ];
    return lines.join('\n');
  }

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 8),
        child: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
      );

  /// 首页用 AI专长开启会话时搭配的工具（点选即保存）。
  ///
  /// 只列内置工具：扩展应用工具只能在会话页（「扩展应用」/「更多操作 →
  /// 扩展应用工具」）里选。
  Widget _expertiseToolsPicker(AppState state, AppConfig config) {
    final catalog = BuiltinTools.descriptions;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '首页用 AI专长开启会话时默认搭配的工具（点选即保存；默认 '
          '${kDefaultExpertiseTools.length} 个）',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final entry in catalog.entries)
              Tooltip(
                message: entry.value,
                child: FilterChip(
                  key: Key('expertise-tool-${entry.key}'),
                  label: Text(entry.key),
                  selected: config.expertiseTools.contains(entry.key),
                  onSelected: (selected) async {
                    setState(() {
                      final next = List<String>.of(config.expertiseTools);
                      if (selected) {
                        if (!next.contains(entry.key)) next.add(entry.key);
                      } else {
                        next.remove(entry.key);
                      }
                      config.expertiseTools = next;
                    });
                    await state.saveConfig();
                  },
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Helper to display platform-ish directory labels.
class PathsSection {
  const PathsSection._();

  static final String current = AppPaths.isReady ? AppPaths.instance.root : '';

  static String label(String value) => value;
}
