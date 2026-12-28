import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../llm/prompt_assistant.dart';
import '../../skills/skill_install.dart';
import '../../skills/skill_store.dart';
import '../../state/app_state.dart';

class SkillInstallPage extends StatefulWidget {
  const SkillInstallPage({super.key, required this.store});
  final SkillStore store;
  @override
  State<SkillInstallPage> createState() => _SkillInstallPageState();
}

class _SkillInstallPageState extends State<SkillInstallPage> {
  final input = TextEditingController();
  final scroll = ScrollController();
  final latest = GlobalKey();
  final messages = <(bool, String)>[];
  final selected = <InstallCandidate>{};
  List<InstallCandidate> items = [];
  Directory? temp;
  String? draft;
  String? busy;

  @override
  void dispose() {
    input.dispose();
    scroll.dispose();
    if (busy == null) _cleanup();
    super.dispose();
  }

  Future<void> _cleanup() async {
    final dir = temp;
    temp = null;
    if (dir != null && await dir.exists()) await dir.delete(recursive: true);
  }

  void _showLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = latest.currentContext;
      if (target != null) {
        Scrollable.ensureVisible(target, alignment: 0.25);
      } else if (scroll.hasClients) {
        scroll.jumpTo(scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _send() async {
    final request = input.text.trim();
    if (request.isEmpty || busy != null) return;
    input.clear();
    setState(() {
      messages.add((true, request));
      busy = '正在解析…';
    });
    _showLatest();
    try {
      final raw = request.startsWith('---\n') || request.startsWith('---\r\n');
      final repo = raw ? null : skillRepository(request);
      List<InstallCandidate> next;
      String reply;
      if (repo != null) {
        setState(() => busy = '正在从 GitHub 下载 $repo…');
        final bytes = await downloadSkills(repo);
        if (!mounted) return;
        final dir = await Directory.systemTemp.createTemp('xchat-skills-');
        try {
          next = await inspectSkills(bytes, dir.path);
          await _cleanup();
          temp = dir;
        } catch (_) {
          await dir.delete(recursive: true);
          rethrow;
        }
        draft = null;
        reply = '从 $repo 找到 ${next.length} 个技能。请展开查看内容，只安装信任的技能及其附带资源。';
      } else {
        var source = request;
        if (!raw) {
          final (provider, model) = context.read<AppState>().appFeatureTarget;
          if (model.isEmpty) throw const FormatException('请先在模型服务中选择模型');
          setState(() => busy = '正在用 $model 编写技能…');
          source = await generateSkill(
            provider: provider,
            model: model,
            request: request,
            draft: draft,
          );
        }
        next = [InstallCandidate(source)];
        await _cleanup();
        draft = source;
        reply = '草稿已准备好。展开查看全文，或继续输入修改要求。';
      }
      items = next;
      selected.clear();
      if (next.length == 1) selected.add(next.single);
      messages.add((false, reply));
    } catch (e) {
      messages.add((false, '解析失败：$e'));
      if (mounted) input.text = request;
    } finally {
      if (mounted) {
        setState(() => busy = null);
        _showLatest();
      } else {
        await _cleanup();
      }
    }
  }

  Future<void> _install() async {
    setState(() => busy = '正在安装…');
    final results = <String>[];
    for (final item in selected.toList()) {
      try {
        await widget.store.save(item.source, from: item.folder);
        results.add('已安装 ${item.metadata.name}');
        selected.remove(item);
        items.remove(item);
      } catch (e) {
        results.add('${item.metadata.name} 安装失败：$e');
      }
    }
    if (items.isEmpty) draft = null;
    if (!mounted) {
      await _cleanup();
      return;
    }
    setState(() {
      busy = null;
      messages.add((false, results.join('\n')));
    });
    _showLatest();
  }

  @override
  Widget build(BuildContext context) {
    final model = context.watch<AppState>().config.currentModel;
    return PopScope(
      canPop: busy != '正在安装…',
      child: Scaffold(
        appBar: AppBar(title: const Text('对话安装技能')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: Column(
                children: [
                  Expanded(
                    child: ListView(
                      controller: scroll,
                      padding: const EdgeInsets.all(16),
                      children: [
                        const SelectableText(
                          '粘贴公开 GitHub 仓库、安装命令或完整 SKILL.md。\n例如：npx skills add zenstory-ai/oh-story -y -g\n仅安装到 XChat，不执行命令，不自动启用。',
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '也可以描述需求，例如「帮我创建一个整理会议纪要的技能」。需求和后续修改将发送给${model.isEmpty ? "当前模型" : model}。',
                        ),
                        for (final (index, (user, text)) in messages.indexed)
                          Align(
                            key: index == messages.length - 1 ? latest : null,
                            alignment: user
                                ? Alignment.centerRight
                                : Alignment.centerLeft,
                            child: Card(
                              color: user
                                  ? Theme.of(
                                      context,
                                    ).colorScheme.secondaryContainer
                                  : null,
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: SelectableText(text),
                              ),
                            ),
                          ),
                        if (busy != null) ...[
                          const LinearProgressIndicator(),
                          Text(busy!),
                        ],
                        if (items.length > 1)
                          CheckboxListTile(
                            title: const Text('全选'),
                            value: selected.length == items.length,
                            onChanged: busy != null
                                ? null
                                : (v) => setState(() {
                                    selected.clear();
                                    if (v == true) selected.addAll(items);
                                  }),
                          ),
                        for (final item in items)
                          ExpansionTile(
                            key: ObjectKey(item),
                            leading: Checkbox(
                              value: selected.contains(item),
                              onChanged: busy != null
                                  ? null
                                  : (v) => setState(() {
                                      if (v == true) {
                                        selected.add(item);
                                      } else {
                                        selected.remove(item);
                                      }
                                    }),
                            ),
                            title: Text(item.metadata.name),
                            subtitle: Text(
                              item.metadata.description,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(12),
                                child: SelectableText(item.source),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                  if (items.isNotEmpty)
                    FilledButton(
                      onPressed: selected.isEmpty || busy != null
                          ? null
                          : _install,
                      child: Text('确认安装（${selected.length}）'),
                    ),
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: input,
                            enabled: busy == null,
                            minLines: 1,
                            maxLines: 4,
                            decoration: InputDecoration(
                              border: const OutlineInputBorder(),
                              hintText: draft == null
                                  ? '输入安装命令或技能需求'
                                  : '输入修改要求',
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '发送',
                          onPressed: busy == null ? _send : null,
                          icon: const Icon(Icons.send),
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
