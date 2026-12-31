import '../../core/ids.dart';
import '../../models/decision_config.dart';
import '../widgets/decision_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../llm/llm_factory.dart';
import '../../models/models_dev.dart';
import '../../models/provider_config.dart';
import '../../models/session_message.dart';
import '../../state/app_state.dart';
import '../widgets/confirm_dialog.dart';

/// Manages OpenAI-compatible provider endpoints.
class ProvidersPage extends StatelessWidget {
  const ProvidersPage({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(
        title: const Text('模型服务'),
        actions: [
          IconButton(
            tooltip: '从 models.dev 一键更新服务/模型信息',
            icon: const Icon(Icons.sync),
            onPressed: () => _sync(context, state),
          ),
        ],
      ),
      body: RadioGroup<String>(
        groupValue: state.config.currentProviderId,
        onChanged: (value) async {
          if (value == null) return;
          state.config.currentProviderId = value;
          // 切换服务后，应用功能模型需属于该服务。
          final models = state.providerById(value).models;
          if (!models.contains(state.config.currentModel)) {
            state.config.currentModel = models.isNotEmpty ? models.first : '';
          }
          await state.saveConfig();
        },
        child: ListView(
          padding: const EdgeInsets.only(bottom: 88),
          children: [
            _FeatureModelBanner(state: state),
            const DecisionSettings(),
            for (final provider in state.config.providers)
              ListTile(
                leading: Radio<String>(value: provider.id),
              title: Text(provider.name),
              subtitle: Text(
                '${provider.baseUrl} · ${provider.models.length} models',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: '测试连接',
                    icon: const Icon(Icons.wifi_tethering),
                    onPressed: () => _test(context, provider),
                  ),
                  IconButton(
                    tooltip: '编辑',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () => _edit(context, state, provider),
                  ),
                  IconButton(
                    tooltip: '删除',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      final ok = await confirmDelete(context, '模型服务「${provider.name}」');
                      if (ok) await state.removeProvider(provider.id);
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _add(context, state),
        icon: const Icon(Icons.add),
        label: const Text('添加'),
      ),
    );
  }

  /// Add flow: from the models.dev catalog (wizard) or a blank custom entry.
  Future<void> _add(BuildContext context, AppState state) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.cloud_download_outlined),
              title: const Text('从 models.dev 添加'),
              subtitle: const Text('挑选提供商与模型，自动填充端点与参数'),
              onTap: () => Navigator.of(context).pop('catalog'),
            ),
            ListTile(
              leading: const Icon(Icons.account_tree_outlined),
              title: const Text('千问决策服务'),
              subtitle: const Text('预填北京地域地址，保存后到智能体决策模型中选择'),
              onTap: () => Navigator.of(context).pop('qianwen'),
            ),
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('空白自定义'),
              subtitle: const Text('手动填写端点、模型与参数'),
              onTap: () => Navigator.of(context).pop('custom'),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted || choice == null) return;
    if (choice == 'qianwen') {
      await _edit(context, state, ProviderConfig(
        id: 'qianwen_${newId()}',
        name: '千问决策服务',
        baseUrl: 'https://cn-beijing.maas.qianwenaiapi.com/compatible-mode/v1',
      ));
    } else if (choice == 'catalog') {
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const _ModelsDevWizardPage()),
      );
    } else {
      await _edit(context, state, null);
    }
  }

  /// One-click refresh of every configured provider from the models.dev
  /// catalog (model lists, per-model parameters, untouched endpoints).
  Future<void> _sync(BuildContext context, AppState state) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(const SnackBar(content: Text('正在从 models.dev 更新…')));
    try {
      final result = await state.syncModelsDev();
      messenger.clearSnackBars();
      messenger.showSnackBar(SnackBar(content: Text(result.summary)));
    } catch (error) {
      messenger.clearSnackBars();
      messenger.showSnackBar(SnackBar(content: Text('models.dev 更新失败：$error')));
    }
  }

  Future<void> _test(BuildContext context, ProviderConfig provider) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(const SnackBar(content: Text('测试中…')));
    try {
      final result = await testProvider(provider);
      messenger.showSnackBar(SnackBar(content: Text(result)));
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('失败：$error')));
    }
  }

  Future<void> _edit(BuildContext context, AppState state, ProviderConfig? existing) async {
    final provider = existing ?? ProviderConfig(id: 'custom_${state.config.providers.length}', name: '自定义');
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => _ProviderEditorPage(provider: provider)),
    );
  }
}

/// Prominent notice + picker: the selected service/model is the
/// 「应用功能调用模型」 — the model app features call (the manual「AI 自动命名」
/// menu, prompt generation/polish, …).
class _FeatureModelBanner extends StatelessWidget {
  const _FeatureModelBanner({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (provider, model) = state.appFeatureTarget;
    final options = <String>{
      ...provider.models,
      if (state.config.currentModel.isNotEmpty) state.config.currentModel,
    }.toList();
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.primary, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.tips_and_updates, size: 18, color: scheme.onPrimaryContainer),
              const SizedBox(width: 6),
              Text(
                '应用功能调用模型',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: scheme.onPrimaryContainer,
                    ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '在此选中的服务与模型即「应用功能调用模型」：会话「更多」菜单的 AI 自动命名、'
            '模板提示词生成/润色等应用功能都会调用它。'
            '（对话与第一轮结束后的自动命名使用会话/模板选定的模型）',
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.onPrimaryContainer),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            key: ValueKey('feature_model_${provider.id}'),
            initialValue: options.contains(model) ? model : null,
            decoration: InputDecoration(
              labelText: '当前生效：${provider.name} · ${model.isEmpty ? '(未选模型)' : model}',
              border: const OutlineInputBorder(),
              filled: true,
              fillColor: scheme.surface,
            ),
            items: [
              for (final id in options)
                DropdownMenuItem(value: id, child: Text(id)),
            ],
            onChanged: (value) async {
              state.config.currentModel = value ?? '';
              await state.saveConfig();
            },
          ),
        ],
      ),
    );
  }
}

class _ProviderEditorPage extends StatefulWidget {
  const _ProviderEditorPage({required this.provider});

  final ProviderConfig provider;

  @override
  State<_ProviderEditorPage> createState() => _ProviderEditorPageState();
}

class _ProviderEditorPageState extends State<_ProviderEditorPage> {
  final _id = TextEditingController();
  final _name = TextEditingController();
  final _baseUrl = TextEditingController();
  final _apiKey = TextEditingController();
  final _models = TextEditingController();
  final _contextWindow = TextEditingController();
  final _maxOutputTokens = TextEditingController();
  late String _preset;
  late String _reasoningSource;
  late String _reasoningStyle;

  /// Allowed values of the three fixed dropdowns below.
  static const _presetValues = <String>[
    'custom',
    'openai',
    'deepseek',
    'moonshot',
    'zhipu',
    'qwen',
    'mimo',
    'minimax',
    'openrouter',
  ];
  static const _reasoningSourceValues = <String>[
    'auto',
    'field',
    'inline',
    'none',
  ];
  static const _reasoningStyleValues = <String>[
    'none',
    'reasoning_effort',
    'enable_thinking',
    'thinking_budget',
    'reasoning_max_tokens',
  ];
  bool _useMaxCompletionTokens = false;
  /// 同步思考强度：开启后每模型的 `reasoning_effort` 候选值来自 models.dev。
  bool _syncReasoningEffort = false;
  Map<String, List<String>> _reasoningEfforts = <String, List<String>>{};
  Map<String, ModelSpec> _specs = <String, ModelSpec>{};

  /// Focus of the API Key field. Android only lets an app read the clipboard
  /// while it holds window focus, so the paste button grabs focus first.
  final FocusNode _apiKeyFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    final provider = widget.provider;
    _id.text = provider.id;
    _name.text = provider.name;
    _baseUrl.text = provider.baseUrl;
    _apiKey.text = provider.apiKey;
    _models.text = provider.models.join(', ');
    _contextWindow.text = provider.contextWindow?.toString() ?? '';
    _maxOutputTokens.text = provider.maxOutputTokensByEffort ??
        provider.maxOutputTokens?.toString() ??
        '';
    _preset = provider.preset;
    _reasoningSource = provider.reasoningSource;
    _reasoningStyle = provider.reasoningStyle;
    _useMaxCompletionTokens = provider.useMaxCompletionTokens;
    _syncReasoningEffort = provider.syncReasoningEffort;
    _reasoningEfforts = <String, List<String>>{
      for (final entry in provider.reasoningEfforts.entries)
        entry.key: List<String>.of(entry.value),
    };
    _specs = Map<String, ModelSpec>.of(provider.modelSpecs);
  }

  @override
  void dispose() {
    _id.dispose();
    _name.dispose();
    _baseUrl.dispose();
    _apiKey.dispose();
    _apiKeyFocus.dispose();
    _models.dispose();
    _contextWindow.dispose();
    _maxOutputTokens.dispose();
    super.dispose();
  }

  List<String> get _modelList => _models.text
      .split(',')
      .map((m) => m.trim())
      .where((m) => m.isNotEmpty)
      .toList();

  /// 解析「最大输出 tokens」输入：
  ///
  /// - 空 = 不限制；
  /// - 纯数字 = 固定上限（如 `4096`）；
  /// - `{档位}:{长度}` 用 `/` 分隔 = 按思考档位分别设置
  ///   （如 `low:1280/medium:2560/high:3840/xhigh:5120`）。
  ///
  /// 非法内容按不限制处理。
  ({int? plain, String? spec}) _parseMaxOutputTokens() {
    final raw = _maxOutputTokens.text.trim();
    if (raw.isEmpty) return (plain: null, spec: null);
    if (raw.contains(':')) {
      final table = parseMaxTokensByEffort(raw);
      if (table.isEmpty) return (plain: null, spec: null);
      return (
        plain: null,
        spec: table.entries.map((entry) => '${entry.key}:${entry.value}').join('/'),
      );
    }
    final value = int.tryParse(raw);
    if (value == null || value <= 0) return (plain: null, spec: null);
    return (plain: value, spec: null);
  }

  /// Writes the form fields onto [target]; per-model specs are pruned to the
  /// models currently in the list.
  ProviderConfig _applyTo(ProviderConfig target) {
    final models = _modelList;
    final cap = _parseMaxOutputTokens();
    return target
      ..id = _id.text.trim()
      ..name = _name.text.trim()
      ..baseUrl = _baseUrl.text.trim()
      ..apiKey = _apiKey.text.trim()
      ..preset = _preset
      ..reasoningSource = _reasoningSource
      ..reasoningStyle = _reasoningStyle
      ..useMaxCompletionTokens = _useMaxCompletionTokens
      ..contextWindow = int.tryParse(_contextWindow.text.trim())
      ..maxOutputTokens = cap.plain
      ..maxOutputTokensByEffort = cap.spec
      ..syncReasoningEffort = _syncReasoningEffort
      ..models = models
      ..modelSpecs = <String, ModelSpec>{
        for (final id in models) if (_specs[id] != null) id: _specs[id]!,
      }
      ..reasoningEfforts = _syncReasoningEffort
          ? <String, List<String>>{
              for (final entry in _reasoningEfforts.entries)
                if (entry.value.isNotEmpty)
                  entry.key: List<String>.of(entry.value),
            }
          : <String, List<String>>{};
  }

  Future<void> _save() async {
    final state = context.read<AppState>();
    final previous = widget.provider;
    final decision = state.config.decision;
    if (decision.providerId == previous.id &&
        (_id.text.trim() != previous.id || _baseUrl.text.trim() != previous.baseUrl)) {
      // Consent to one endpoint must never transfer to a different address.
      state.config.decision = const DecisionConfig();
    }
    _applyTo(widget.provider);
    await state.upsertProvider(widget.provider);
    if (mounted) Navigator.of(context).pop();
  }

  /// Fills the form from the matching models.dev entry (endpoint, model list,
  /// per-model parameters, reasoning style). The user reviews and saves.
  Future<void> _fillFromModelsDev() async {
    final messenger = ScaffoldMessenger.of(context);
    final state = context.read<AppState>();
    messenger.showSnackBar(const SnackBar(content: Text('正在读取 models.dev…')));
    try {
      final filled = await state.fillFromModelsDev(_applyTo(widget.provider.copyWith()));
      if (!mounted) return;
      if (filled == null) {
        messenger.clearSnackBars();
        messenger.showSnackBar(const SnackBar(
            content: Text('未在 models.dev 匹配到该服务（请先填写正确的 ID 或 Base URL）')));
        return;
      }
      setState(() {
        _name.text = filled.name;
        _baseUrl.text = filled.baseUrl;
        _models.text = filled.models.join(', ');
        _contextWindow.text = filled.contextWindow?.toString() ?? '';
        _reasoningSource = filled.reasoningSource;
        _reasoningStyle = filled.reasoningStyle;
        _specs = Map<String, ModelSpec>.of(filled.modelSpecs);
        _reasoningEfforts = <String, List<String>>{
          for (final entry in filled.reasoningEfforts.entries)
            entry.key: List<String>.of(entry.value),
        };
      });
      messenger.clearSnackBars();
      messenger.showSnackBar(SnackBar(
          content: Text('已按 models.dev「${filled.name}」填充 ${filled.models.length} 个模型，请核对后保存')));
    } catch (error) {
      messenger.clearSnackBars();
      messenger.showSnackBar(SnackBar(content: Text('models.dev 读取失败：$error')));
    }
  }

  /// 打开「同步思考强度」时立刻从 models.dev 目录（缓存 / 网络 / 内置）拉一次
  /// 每模型候选值，让用户当场看到会用作选项的档位。
  Future<void> _setSyncReasoningEffort(bool value) async {
    setState(() => _syncReasoningEffort = value);
    if (!value) return;
    final messenger = ScaffoldMessenger.of(context);
    final state = context.read<AppState>();
    try {
      final catalog = await state.loadModelsDev();
      if (!mounted) return;
      final draft = _applyTo(widget.provider.copyWith());
      final source = catalog.matchFor(draft);
      if (source == null) {
        messenger.showSnackBar(const SnackBar(
            content: Text('未在 models.dev 匹配到该服务；保存后可执行「一键更新」再同步')));
        return;
      }
      setState(() {
        applyModelsDev(draft, source);
        _reasoningEfforts = <String, List<String>>{
          for (final entry in draft.reasoningEfforts.entries)
            entry.key: List<String>.of(entry.value),
        };
      });
      messenger.showSnackBar(SnackBar(
        content: Text(_reasoningEfforts.isEmpty
            ? 'models.dev 未提供该服务的思考强度档位'
            : '已同步 ${_reasoningEfforts.length} 个模型的思考强度（${_effortsSummary()}）'),
      ));
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('models.dev 读取失败：$error')));
    }
  }

  /// 同步结果的一行摘要（最多列 3 个模型）。
  String _effortsSummary() {
    final entries = _reasoningEfforts.entries.take(3);
    final more = _reasoningEfforts.length > 3 ? ' 等' : '';
    return entries.map((e) => '${e.key}：${e.value.join('/')}').join('，') + more;
  }

  /// Pastes the clipboard content into the API Key field.
  ///
  /// The field is masked (a password-type input), so some Android IMEs do not
  /// offer their own「粘贴」there — this button reads the clipboard directly.
  /// Note the two are **different paths**: `Clipboard.getData` needs the app to
  /// be allowed to read the clipboard (per-app permission / ROM policy), while
  /// the keyboard's own paste commits text through the input connection and is
  /// not affected by that permission. A failure therefore means the system
  /// denied the read, and the message says so instead of「剪贴板为空」.
  Future<void> _pasteApiKey() async {
    final messenger = ScaffoldMessenger.of(context);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      messenger.showSnackBar(
        const SnackBar(content: Text('应用不在前台，读不到剪贴板：请回到应用再试')),
      );
      return;
    }

    String? text;
    Object? error;
    var sawNull = false;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final data = await Clipboard.getData(Clipboard.kTextPlain);
        if (data == null) {
          sawNull = true;
        } else {
          final value = (data.text ?? '').trim();
          if (value.isNotEmpty) {
            text = value;
            break;
          }
        }
      } catch (e) {
        error = e;
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    if (!mounted) return;
    // Focus afterwards: the field should be ready to accept typing / system
    // paste whichever way the clipboard read went.
    _apiKeyFocus.requestFocus();

    if (text == null) {
      final message = error != null
          ? '读取剪贴板失败：$error'
          : sawNull
              ? '读不到剪贴板：系统没给 XChat「读取剪贴板」权限，请到系统设置里开启'
              : '剪贴板为空，或系统没给 XChat「读取剪贴板」权限，请到系统设置里检查';
      messenger.showSnackBar(SnackBar(content: Text(message)));
      return;
    }

    _insertIntoApiKey(text);
    messenger.showSnackBar(
      SnackBar(content: Text('已从剪贴板粘贴 ${text.length} 个字符')),
    );
  }

  /// Inserts [text] at the caret of the API Key field (replaces the selection).
  void _insertIntoApiKey(String text) {
    final value = _apiKey.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    _apiKey.value = value.copyWith(
      text: value.text.replaceRange(start, end, text),
      selection: TextSelection.collapsed(offset: start + text.length),
      composing: TextRange.empty,
    );
  }

  Future<void> _fetchModels() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final models = await fetchModels(widget.provider);
      setState(() => _models.text = models.join(', '));
      messenger.showSnackBar(SnackBar(content: Text('获取到 ${models.length} 个模型')));
    } catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('失败：$error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('服务编辑'),
        actions: [
          IconButton(
            tooltip: '从 models.dev 填充',
            icon: const Icon(Icons.auto_fix_high),
            onPressed: _fillFromModelsDev,
          ),
          TextButton(onPressed: _save, child: const Text('保存')),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(controller: _id, decoration: const InputDecoration(labelText: 'ID（唯一）')),
          const SizedBox(height: 12),
          TextField(controller: _name, decoration: const InputDecoration(labelText: '名称')),
          const SizedBox(height: 12),
          TextField(controller: _baseUrl, decoration: const InputDecoration(labelText: 'Base URL')),
          const SizedBox(height: 12),
          TextField(
            controller: _apiKey,
            focusNode: _apiKeyFocus,
            // Kept identical to novelwriter's API Key field: masked, and no
            // `autocorrect` / `keyboardType` / `enableSuggestions` overrides —
            // extra input-type flags make some Android IMEs treat the field as
            // "no suggestions" and drop the clipboard strip altogether.
            obscureText: true,
            decoration: InputDecoration(
              labelText: 'API Key',
              suffixIcon: IconButton(
                tooltip: '从剪贴板粘贴',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(width: 40, height: 40),
                icon: const Icon(Icons.content_paste, size: 18),
                onPressed: _pasteApiKey,
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _contextWindow,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '上下文窗口（tokens，可选）'),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: ValueKey('preset-$_preset'),
            initialValue: _preset,
            decoration: const InputDecoration(labelText: '预设（决定思考读取/回发）'),
            items: [
              for (final value in _presetValues)
                DropdownMenuItem(value: value, child: Text(value)),
              if (!_presetValues.contains(_preset))
                DropdownMenuItem(
                  value: _preset,
                  child: Text('$_preset（自定义）'),
                ),
            ],
            onChanged: (value) => setState(() => _preset = value ?? 'custom'),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: ValueKey('source-$_reasoningSource'),
            initialValue: _reasoningSource,
            decoration: const InputDecoration(labelText: '思考读取来源'),
            items: [
              for (final value in _reasoningSourceValues)
                DropdownMenuItem(value: value, child: Text(value)),
              if (!_reasoningSourceValues.contains(_reasoningSource))
                DropdownMenuItem(
                  value: _reasoningSource,
                  child: Text('$_reasoningSource（自定义）'),
                ),
            ],
            onChanged: (value) => setState(() => _reasoningSource = value ?? 'auto'),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: ValueKey('style-$_reasoningStyle'),
            initialValue: _reasoningStyle,
            decoration: const InputDecoration(labelText: '思考请求方式'),
            items: [
              for (final value in _reasoningStyleValues)
                DropdownMenuItem(value: value, child: Text(value)),
              if (!_reasoningStyleValues.contains(_reasoningStyle))
                DropdownMenuItem(
                  value: _reasoningStyle,
                  child: Text('$_reasoningStyle（自定义）'),
                ),
            ],
            onChanged: (value) => setState(() => _reasoningStyle = value ?? 'none'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _maxOutputTokens,
            keyboardType: TextInputType.text,
            decoration: const InputDecoration(
              labelText: '最大输出 tokens（max_tokens / max_completion_tokens）',
              helperText: '本次回复的输出上限，会作为请求参数传给 LLM；'
                  '留空 = 不限制。可填固定值（如 4096），也可按思考档位分别设置：'
                  'low:1280/medium:2560/high:3840/xhigh:5120'
                  '（没有匹配的档位 = 不限制）。'
                  '会话参数 max_tokens 有值时以会话为准',
              helperMaxLines: 4,
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: ValueKey('max-tokens-key-$_useMaxCompletionTokens'),
            initialValue: _useMaxCompletionTokens ? 'max_completion_tokens' : 'max_tokens',
            decoration: const InputDecoration(
              labelText: '输出上限参数名',
              helperText: 'max_tokens：通用；max_completion_tokens：'
                  'OpenAI o 系列 / gpt-5 只接受这个参数名',
              helperMaxLines: 2,
            ),
            items: const [
              DropdownMenuItem(value: 'max_tokens', child: Text('max_tokens')),
              DropdownMenuItem(
                value: 'max_completion_tokens',
                child: Text('max_completion_tokens'),
              ),
            ],
            onChanged: (value) => setState(
              () => _useMaxCompletionTokens = value == 'max_completion_tokens',
            ),
          ),
          SwitchListTile(
            value: _syncReasoningEffort,
            title: const Text('同步思考强度（models.dev）'),
            subtitle: Text(
              !_syncReasoningEffort
                  ? '关闭：思考强度选项用会话模板 reasoning_effort 的全部候选值'
                  : _reasoningEfforts.isEmpty
                      ? '开启但尚未同步到档位，保存后执行「一键更新」或重新打开本开关'
                      : '开启：已同步 ${_reasoningEfforts.length} 个模型（${_effortsSummary()}）',
            ),
            onChanged: _setSyncReasoningEffort,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _models,
            maxLines: 3,
            decoration: InputDecoration(
              labelText: '模型列表（逗号分隔）',
              suffixIcon: IconButton(
                icon: const Icon(Icons.download),
                tooltip: '从服务获取',
                onPressed: _fetchModels,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Adds a provider from the models.dev catalog: pick the provider, pick the
/// models, then review the prefilled entry in the editor (API key) and save.
class _ModelsDevWizardPage extends StatefulWidget {
  const _ModelsDevWizardPage();

  @override
  State<_ModelsDevWizardPage> createState() => _ModelsDevWizardPageState();
}

class _ModelsDevWizardPageState extends State<_ModelsDevWizardPage> {
  final _search = TextEditingController();
  late Future<ModelsDevCatalog> _future;
  String _query = '';
  ModelsDevProvider? _provider;
  List<ModelsDevModel> _models = const <ModelsDevModel>[];
  final Set<String> _selected = <String>{};

  /// How many newest tool-capable models are preselected per provider.
  static const int _preselect = 10;

  @override
  void initState() {
    super.initState();
    _future = context.read<AppState>().loadModelsDev();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _reload() => setState(() => _future = context.read<AppState>().loadModelsDev());

  void _setQuery(String value) => setState(() {
        _query = value;
      });

  void _clearQuery() {
    _search.clear();
    _setQuery('');
  }

  /// Step 1 → 2: keep the newest tool-capable models preselected.
  void _pickProvider(ModelsDevProvider provider) {
    final models = provider.models.values.where((m) => m.usable).toList()
      ..sort(compareModelsDevNewestFirst);
    setState(() {
      _provider = provider;
      _models = models;
      _selected
        ..clear()
        ..addAll(
          models.where((m) => m.agentUsable).take(_preselect).map((m) => m.id),
        );
      _clearQuery();
    });
  }

  void _back() => setState(() {
        _provider = null;
        _models = const <ModelsDevModel>[];
        _selected.clear();
        _clearQuery();
      });

  /// Builds the prefilled provider and hands it to the editor for review.
  void _create() {
    final state = context.read<AppState>();
    final source = _provider!;
    final preset = modelsDevPresetFor(source.id);
    final config = ProviderConfig(
      id: _uniqueId(state, source.id),
      name: source.name.isEmpty ? source.id : source.name,
      preset: preset,
      defaultThinkingReplyMode:
          preset == 'minimax' ? ThinkingReplyMode.thinkTag : ThinkingReplyMode.auto,
      models: [for (final model in _models) if (_selected.contains(model.id)) model.id],
    );
    applyModelsDev(config, source, full: true, appendNew: false);
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => _ProviderEditorPage(provider: config)),
    );
  }

  String _uniqueId(AppState state, String base) {
    var id = base;
    var n = 2;
    while (state.config.providerById(id) != null) {
      id = '$base-${n++}';
    }
    return id;
  }

  @override
  Widget build(BuildContext context) {
    final pickingModels = _provider != null;
    return Scaffold(
      appBar: AppBar(
        leading: pickingModels
            ? IconButton(icon: const Icon(Icons.arrow_back), onPressed: _back)
            : null,
        title: Text(pickingModels
            ? '选择模型（${_selected.length}）· ${_provider!.name}'
            : '从 models.dev 添加'),
        actions: [
          if (pickingModels)
            TextButton(
              onPressed: _selected.isEmpty ? null : _create,
              child: const Text('创建'),
            ),
        ],
      ),
      body: FutureBuilder<ModelsDevCatalog>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return _ErrorView(error: '${snapshot.error}', onRetry: _reload);
          }
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          return pickingModels ? _modelList() : _providerList(snapshot.data!);
        },
      ),
    );
  }

  Widget _providerList(ModelsDevCatalog catalog) {
    final query = _query.trim().toLowerCase();
    final providers = catalog.providers
        .where((p) =>
            query.isEmpty ||
            p.id.toLowerCase().contains(query) ||
            p.name.toLowerCase().contains(query))
        .toList(growable: false);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: TextField(
            controller: _search,
            onChanged: _setQuery,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: '搜索提供商（名称 / ID）',
              suffixIcon: query.isEmpty
                  ? null
                  : IconButton(icon: const Icon(Icons.clear), onPressed: _clearQuery),
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: providers.length,
            itemBuilder: (context, index) {
              final provider = providers[index];
              final endpoint = provider.openAiCompatible
                  ? (_hostOf(provider.api) ?? '未提供端点')
                  : '非 OpenAI 兼容协议';
              return ListTile(
                title: Text(provider.name.isEmpty ? provider.id : provider.name),
                subtitle: Text(
                  '$endpoint · ${provider.id} · ${provider.models.length} 个模型',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _pickProvider(provider),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _modelList() {
    final query = _query.trim().toLowerCase();
    final models = _models
        .where((m) =>
            query.isEmpty ||
            m.id.toLowerCase().contains(query) ||
            m.name.toLowerCase().contains(query) ||
            m.description.toLowerCase().contains(query))
        .toList(growable: false);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: TextField(
            controller: _search,
            onChanged: _setQuery,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: '搜索模型（默认选中最新 $_preselect 个支持工具的模型）',
              suffixIcon: query.isEmpty
                  ? null
                  : IconButton(icon: const Icon(Icons.clear), onPressed: _clearQuery),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              TextButton(
                onPressed: () => setState(() {
                  _selected.addAll(_models.where((m) => m.agentUsable).map((m) => m.id));
                }),
                child: const Text('全选（支持工具）'),
              ),
              TextButton(
                onPressed: () => setState(_selected.clear),
                child: const Text('清空'),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            itemCount: models.length,
            itemBuilder: (context, index) {
              final model = models[index];
              final tags = <String>[
                if (model.reasoning) '思考',
                if (model.toolCall) '工具',
                if (model.attachment) '附件',
                if (model.status == 'beta') 'beta',
              ];
              return CheckboxListTile(
                value: _selected.contains(model.id),
                onChanged: (checked) => setState(() {
                  if (checked ?? false) {
                    _selected.add(model.id);
                  } else {
                    _selected.remove(model.id);
                  }
                }),
                title: Text(model.name.isEmpty ? model.id : model.name),
                isThreeLine: model.description.isNotEmpty,
                subtitle: Text(
                  '${model.id} · 上下文 ${_fmtLimit(model.context)} · 输出 ${_fmtLimit(model.maxOutput)}'
                  '${tags.isEmpty ? '' : ' · ${tags.join(' / ')}'}'
                  '${model.description.isEmpty ? '' : '\n${model.description}'}',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.error, required this.onRetry});

  final String error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text('models.dev 读取失败：$error', textAlign: TextAlign.center),
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

String? _hostOf(String? url) {
  final host = Uri.tryParse(url?.trim() ?? '')?.host ?? '';
  return host.isEmpty ? null : host;
}

/// `1048576` → `1M`, `65536` → `65.5K` (limit labels only).
String _fmtLimit(int? value) {
  if (value == null || value <= 0) return '—';
  if (value >= 1000000) {
    final v = value / 1000000;
    return '${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 1)}M';
  }
  if (value >= 1000) {
    final v = value / 1000;
    return '${v.toStringAsFixed(v == v.roundToDouble() ? 0 : 1)}K';
  }
  return '$value';
}
