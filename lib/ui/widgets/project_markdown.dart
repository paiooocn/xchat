import 'package:flutter/material.dart';

import '../../data/project_files.dart';

Future<String?> _chooseSavedFile(
  BuildContext context,
  ProjectFiles files,
) async {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final names = await files.prompts();
  if (!context.mounted) return null;
  if (names.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('.saved 中暂无 Markdown 文件')));
    return null;
  }
  final box = context.findRenderObject()! as RenderBox;
  return showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(
      box.localToGlobal(box.size.bottomLeft(Offset.zero), ancestor: overlay) &
          Size(box.size.width, 0),
      Offset.zero & overlay.size,
    ),
    items: [for (final n in names) PopupMenuItem(value: n, child: Text(n))],
  );
}

class AppendMarkdownButton extends StatelessWidget {
  const AppendMarkdownButton(this.root, this.text, {super.key});
  final String root;
  final String text;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: '追加',
    iconSize: 16,
    visualDensity: VisualDensity.compact,
    icon: const Icon(Icons.note_add_outlined),
    onPressed: () async {
      final files = ProjectFiles(root);
      try {
        final name = await _chooseSavedFile(context, files);
        if (name == null || !context.mounted) return;
        await files.append(name, text);
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('已追加到 .saved/$name')));
        }
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('追加失败：$e')));
        }
      }
    },
  );
}

class PromptMenu extends StatelessWidget {
  const PromptMenu(this.root, this.target, {super.key});
  final String? root;
  final TextEditingController target;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: root == null ? '请先选择项目' : '从 .saved 加载 Markdown',
      icon: const Icon(Icons.arrow_drop_down),
      onPressed: root == null
          ? null
          : () async {
              final files = ProjectFiles(root!);
              try {
                final name = await _chooseSavedFile(context, files);
                if (name == null || !context.mounted) return;
                final text = await files.read(name);
                if (!context.mounted) return;
                if (target.text.isNotEmpty && target.text != text) {
                  final replace = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('替换已有内容？'),
                      content: Text('加载 $name 将替换当前输入框的内容。'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('取消'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('替换'),
                        ),
                      ],
                    ),
                  );
                  if (replace != true || !context.mounted) return;
                }
                target.text = text;
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(SnackBar(content: Text('加载失败：$e')));
                }
              }
            },
    );
  }
}

Future<void> saveMarkdown(
  BuildContext context,
  String root,
  String text,
  bool elsewhere,
) async {
  var name = '消息-${DateTime.now().millisecondsSinceEpoch}.md';
  var folder = elsewhere ? '' : '.saved';
  String? error;
  var saving = false;
  final path = await showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => AlertDialog(
        title: Text(elsewhere ? '另存 Markdown' : '存盘到 .saved'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (elsewhere)
              TextField(
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '项目子目录（不存在时自动创建）',
                  hintText: '文档/草稿',
                ),
                onChanged: (s) => folder = s.trim(),
              ),
            TextFormField(
              initialValue: name,
              decoration: const InputDecoration(labelText: '文件名'),
              onChanged: (s) => name = s.trim(),
            ),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: saving ? null : () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: saving
                ? null
                : () async {
                    update(() => saving = true);
                    try {
                      final result = await ProjectFiles(
                        root,
                      ).save(folder, name, text);
                      if (ctx.mounted) Navigator.pop(ctx, result);
                    } catch (e) {
                      if (ctx.mounted) {
                        update(() {
                          saving = false;
                          error = e is FormatException ? e.message : '保存失败：$e';
                        });
                      }
                    }
                  },
            child: const Text('保存'),
          ),
        ],
      ),
    ),
  );
  if (context.mounted && path != null) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('已保存到 $path')));
  }
}
