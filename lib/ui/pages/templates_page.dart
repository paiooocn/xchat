import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../agent/tools/builtin_tools.dart';
import '../../core/ids.dart';
import '../../models/expertise.dart';
import '../../models/provider_config.dart';
import '../../models/session_message.dart';
import '../../models/session_params.dart';
import '../../models/session_template.dart';
import '../../state/app_state.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/system_prompt_config.dart';
import 'template_wizard_page.dart';

/// Lists, edits and creates session templates.
class TemplatesPage extends StatelessWidget {
  const TemplatesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('会话模板')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _create(context, state),
        icon: const Icon(Icons.add),
        label: const Text('新建模板'),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 88),
        children: [
          for (final template in state.templates)
            ListTile(
              // 已启用快捷会话的模板：整行底色 + 前置闪电徽标，状态一眼可见。
              tileColor: template.quickEnabled
                  ? scheme.primary.withValues(alpha: 0.10)
                  : null,
              shape: template.quickEnabled
                  ? RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(
                        color: scheme.primary.withValues(alpha: 0.45),
                      ),
                    )
                  : null,
              leading: template.quickEnabled
                  ? Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.bolt,
                        size: 20,
                        color: scheme.onPrimary,
                      ),
                    )
                  : null,
              title: Text(template.name.isEmpty ? '(未命名模板)' : template.name),
              subtitle: Text(
                '${template.provider} · ${template.model} · '
                'limit=${template.toolCallsLimit} · tools=${template.tools.length}'
                '${template.quickEnabled ? ' · 快捷会话' : ''}'
                '${template.promptMode == SystemPromptMode.expertise ? ' · AI专长 ${template.expertiseIds.length}' : ''}'
                '${template.id == state.config.defaultTemplateId ? ' · 默认模板' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: template.quickEnabled ? '取消快捷会话' : '启用快捷会话',
                    iconSize: 20,
                    visualDensity: VisualDensity.compact,
                    style: IconButton.styleFrom(
                      backgroundColor:
                          template.quickEnabled ? scheme.primary : null,
                      foregroundColor:
                          template.quickEnabled ? scheme.onPrimary : null,
                    ),
                    icon: Icon(
                      template.quickEnabled
                          ? Icons.bolt
                          : Icons.bolt_outlined,
                    ),
                    onPressed: () => state.setTemplateQuickEnabled(
                      template.id,
                      !template.quickEnabled,
                    ),
                  ),
                  IconButton(
                    tooltip: '复制',
                    icon: const Icon(Icons.copy),
                    onPressed: () => state.saveTemplate(template.copyWith(id: newId(), name: '${template.name} 副本')),
                  ),
                  IconButton(
                    tooltip: '编辑',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () => _edit(context, state, template),
                  ),
                  IconButton(
                    tooltip: '删除',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      final ok = await confirmDelete(
                        context,
                        '模板「${template.name.isEmpty ? template.id : template.name}」',
                      );
                      if (ok) await state.deleteTemplate(template.id);
                    },
                  ),
                ],
              ),
              onTap: () => _edit(context, state, template),
            ),
          if (state.templates.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: Text('还没有模板')),
            ),
        ],
      ),
    );
  }

  /// New-template entry: guided wizard (LLM prompt generation) or the plain
  /// editor.
  Future<void> _create(BuildContext context, AppState state) async {
    final useWizard = await showModalBottomSheet<bool>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.auto_awesome),
              title: const Text('向导模式'),
              subtitle: const Text('LLM 生成/润色系统提示词，预置场景一键生成'),
              onTap: () => Navigator.of(context).pop(true),
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('直接编辑'),
              subtitle: const Text('手动填写全部配置'),
              onTap: () => Navigator.of(context).pop(false),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (useWizard == null || !context.mounted) return;
    if (useWizard) {
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const TemplateWizardPage()),
      );
      return;
    }
    await _edit(context, state, null);
  }

  Future<void> _edit(BuildContext context, AppState state, SessionTemplate? existing) async {
    final template = existing ??
        SessionTemplate(
          id: newId(),
          name: '新模板',
          toolCallsLimit: state.config.defaultToolCallsLimit,
        );
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _TemplateEditorPage(template: template),
      ),
    );
  }
}

class _TemplateEditorPage extends StatefulWidget {
  const _TemplateEditorPage({required this.template});

  final SessionTemplate template;

  @override
  State<_TemplateEditorPage> createState() => _TemplateEditorPageState();
}

class _TemplateEditorPageState extends State<_TemplateEditorPage> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _system = TextEditingController();
  final _model = TextEditingController();
  final _limit = TextEditingController();
  final _maxTokens = TextEditingController();
  final Set<String> _tools = <String>{};

  /// 系统提示词配置方式（文本输入 / AI专长），与已选专长。
  SystemPromptMode _promptMode = SystemPromptMode.text;
  final Set<String> _expertiseIds = <String>{};

  late String _providerId;
  ThinkingSwitch _thinking = ThinkingSwitch.auto;
  ThinkingReplyMode _replyMode = ThinkingReplyMode.auto;

  /// '' = not sent; otherwise a verbatim `reasoning_effort` value.
  String _effort = '';

  @override
  void initState() {
    super.initState();
    final template = widget.template;
    final state = context.read<AppState>();
    _name.text = template.name;
    _description.text = template.description;
    // 旧模板没有 manual_prompt：文本模式下 systemPrompt 就是手动内容。
    _system.text = template.manualPrompt.isNotEmpty
        ? template.manualPrompt
        : (template.promptMode == SystemPromptMode.text ? template.systemPrompt : '');
    _promptMode = template.promptMode;
    _expertiseIds.addAll(template.expertiseIds);
    _model.text = template.model;
    _limit.text = template.toolCallsLimit.toString();
    _maxTokens.text = template.params.maxTokens?.toString() ?? '';
    _tools.addAll(template.tools);
    _providerId = template.provider.isNotEmpty ? template.provider : state.config.currentProviderId;
    _thinking = template.params.thinking;
    _replyMode = template.thinkingReplyMode;
    _effort = template.params.reasoningEffort ?? '';
  }

  List<String> _modelOptions(AppState state) {
    final provider = state.providerById(_providerId);
    return <String>{
      ...provider.models,
      if (_model.text.trim().isNotEmpty) _model.text.trim(),
    }.toList();
  }

  /// 思考强度候选值：服务开了「同步思考强度」就用同步档位，否则用模板完整
  /// 候选列表；已保存但不在候选里的值也保留一项，避免下拉框找不到当前值。
  List<String> _effortOptions(AppState state) {
    final values = reasoningEffortOptionsFor(
      state.config.providerById(_providerId),
      _model.text.trim(),
    );
    return <String>[
      '',
      ...values,
      if (_effort.isNotEmpty && !values.contains(_effort)) _effort,
    ];
  }

  /// 解析「最大输出 tokens」：空 = 不限制（用模型服务配置）；非法或 ≤0 也按
  /// 不限制处理。
  int? _parseMaxTokens() {
    final raw = _maxTokens.text.trim();
    if (raw.isEmpty) return null;
    final value = int.tryParse(raw);
    if (value == null || value <= 0) return null;
    return value;
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _system.dispose();
    _model.dispose();
    _limit.dispose();
    _maxTokens.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final state = context.read<AppState>();
    if (_promptMode == SystemPromptMode.expertise &&
        !hasUsableExpertiseSelection(_expertiseIds, state.expertises)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(SystemPromptConfig.emptySelectionText)),
      );
      return;
    }
    // 最终系统提示词只由当前启用模式生成；另一侧内容原样保留。
    final systemPrompt = _promptMode == SystemPromptMode.expertise
        ? composeExpertisePrompt(_expertiseIds, state.expertises)
        : _system.text;
    final template = widget.template
      ..name = _name.text.trim()
      ..description = _description.text.trim()
      ..systemPrompt = systemPrompt
      ..manualPrompt = _system.text
      ..promptMode = _promptMode
      ..expertiseIds = _expertiseIds.toList()
      ..provider = _providerId
      ..model = _model.text.trim()
      ..toolCallsLimit = int.tryParse(_limit.text.trim()) ?? 0
      ..thinkingReplyMode = _replyMode
      ..params = (widget.template.params
        ..thinking = _thinking
        ..reasoningEffort = _effort.isEmpty ? null : _effort
        ..maxTokens = _parseMaxTokens())
      ..tools = _tools.toList();
    await state.saveTemplate(template);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('模板编辑'),
        actions: [TextButton(onPressed: _save, child: const Text('保存'))],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(controller: _name, decoration: const InputDecoration(labelText: '名称')),
          const SizedBox(height: 12),
          TextField(controller: _description, decoration: const InputDecoration(labelText: '说明')),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _providerId.isEmpty ? null : _providerId,
            decoration: const InputDecoration(labelText: 'Provider'),
            items: [
              for (final provider in state.config.providers)
                DropdownMenuItem(value: provider.id, child: Text(provider.name)),
            ],
            onChanged: (value) => setState(() {
              _providerId = value ?? _providerId;
              final models = state.providerById(_providerId).models;
              _model.text = models.isNotEmpty ? models.first : '';
            }),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: ValueKey('template_model_$_providerId'),
            initialValue: _modelOptions(state).contains(_model.text) ? _model.text : null,
            decoration: const InputDecoration(labelText: 'Model（从提供商列表选择）'),
            items: [
              for (final model in _modelOptions(state))
                DropdownMenuItem(value: model, child: Text(model)),
            ],
            onChanged: (value) => setState(() => _model.text = value ?? ''),
          ),
          const SizedBox(height: 12),
          SystemPromptConfig(
            mode: _promptMode,
            onModeChanged: (mode) => setState(() => _promptMode = mode),
            controller: _system,
            expertises: state.expertises,
            selectedIds: _expertiseIds,
            onToggleExpertise: (id) => setState(() {
              if (!_expertiseIds.remove(id)) _expertiseIds.add(id);
            }),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _limit,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '工具调用上限（0=不允许调用工具）'),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<ThinkingSwitch>(
            initialValue: _thinking,
            decoration: const InputDecoration(labelText: '思考'),
            items: const [
              DropdownMenuItem(value: ThinkingSwitch.auto, child: Text('auto')),
              DropdownMenuItem(value: ThinkingSwitch.on, child: Text('on')),
              DropdownMenuItem(value: ThinkingSwitch.off, child: Text('off')),
            ],
            onChanged: (value) => setState(() => _thinking = value ?? ThinkingSwitch.auto),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: ValueKey('template_effort_$_effort'),
            initialValue: _effortOptions(state).contains(_effort) ? _effort : null,
            decoration: const InputDecoration(labelText: '思考强度'),
            items: [
              for (final value in _effortOptions(state))
                DropdownMenuItem(
                  value: value,
                  child: Text(value.isEmpty ? '（不传入）' : value),
                ),
            ],
            onChanged: (value) => setState(() => _effort = value ?? ''),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _maxTokens,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: '最大输出 tokens（留空 = 用模型服务配置）',
              helperText: '显式填写的值优先于模型服务的输出上限；'
                  '留空则用服务配置（服务里可按思考档位分别设置）',
              helperMaxLines: 2,
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<ThinkingReplyMode>(
            initialValue: _replyMode,
            decoration: const InputDecoration(labelText: '思考回发方式'),
            items: const [
              DropdownMenuItem(value: ThinkingReplyMode.auto, child: Text('auto')),
              DropdownMenuItem(value: ThinkingReplyMode.reasoningContent, child: Text('reasoning_content')),
              DropdownMenuItem(value: ThinkingReplyMode.thinkTag, child: Text('think_tag')),
            ],
            onChanged: (value) => setState(() => _replyMode = value ?? ThinkingReplyMode.auto),
          ),
          const SizedBox(height: 12),
          const Text('默认工具：'),
          Wrap(
            spacing: 8,
            children: [
              for (final name in BuiltinTools.descriptions.keys)
                FilterChip(
                  label: Text(name),
                  selected: _tools.contains(name),
                  onSelected: (selected) => setState(() {
                    if (selected) {
                      _tools.add(name);
                    } else {
                      _tools.remove(name);
                    }
                  }),
                ),
            ],
          ),
          // 扩展应用（外部 API / MCP）提供的工具：名字就是写进 <tools> 的名字。
          if (_extensionToolNames(state).isNotEmpty) ...[
            const SizedBox(height: 10),
            const Text('扩展应用工具：'),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              children: [
                for (final name in _extensionToolNames(state))
                  FilterChip(
                    label: Text(name),
                    selected: _tools.contains(name),
                    onSelected: (selected) => setState(() {
                      if (selected) {
                        _tools.add(name);
                      } else {
                        _tools.remove(name);
                      }
                    }),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 扩展应用提供的工具名（不属于内置工具的那部分目录项）。
List<String> _extensionToolNames(AppState state) => state.agentToolCatalog.keys
    .where((name) => !BuiltinTools.descriptions.containsKey(name))
    .toList(growable: false);
