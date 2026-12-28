import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/shared_folder.dart';

class PrivateProjectsPage extends StatefulWidget {
  const PrivateProjectsPage({super.key, this.folder});
  final Directory? folder;

  @override
  State<PrivateProjectsPage> createState() => _PrivateProjectsPageState();
}

class _PrivateProjectsPageState extends State<PrivateProjectsPage> {
  final service = SharedFolder.instance;
  late final root = Directory(p.join(service.root, 'projects'));
  late final dir = widget.folder ?? root;
  late Future<List<FileSystemEntity>> entries = scan();

  Future<List<FileSystemEntity>> scan() async {
    if (!await dir.exists()) return [];
    if (await dir.resolveSymbolicLinks() != dir.absolute.path) {
      throw StateError('无法访问链接目录');
    }
    final items = await dir
        .list(followLinks: false)
        .where((e) => e is Directory || (widget.folder != null && e is File))
        .toList();
    return items..sort((a, b) => a.path.compareTo(b.path));
  }

  Future<void> remove(FileSystemEntity item) async {
    final label = p.relative(item.path, from: root.path);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('永久删除私有数据？'),
        content: Text(
          '将删除「$label」${item is Directory ? '及其中全部文件' : ''}。保留项目记录和共享副本。仍在使用的项目可能重新创建工作目录。此操作无法撤销。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('永久删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      if (service.busy) throw StateError('正在同步或导入，请稍后再试');
      if (await item.resolveSymbolicLinks() != item.absolute.path ||
          !p.isWithin(root.path, item.path)) {
        throw StateError('目录已变化');
      }
      await item.delete(recursive: item is Directory);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('删除失败 $e')));
      }
    }
    if (mounted) {
      setState(() {
        entries = scan();
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.folder == null ? '私有项目工作目录' : p.basename(dir.path)),
    ),
    body: FutureBuilder<List<FileSystemEntity>>(
      future: entries,
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('${snapshot.error}'));
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final items = snapshot.data!;
        if (items.isEmpty) return const Center(child: Text('目录为空'));
        return ListView.builder(
          itemCount: items.length,
          itemBuilder: (context, i) {
            final item = items[i];
            return ListTile(
              leading: Icon(
                item is Directory
                    ? Icons.folder_outlined
                    : Icons.description_outlined,
              ),
              title: Text(p.basename(item.path)),
              onTap: item is Directory
                  ? () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => PrivateProjectsPage(folder: item),
                      ),
                    )
                  : null,
              trailing: IconButton(
                tooltip: '永久删除',
                icon: const Icon(Icons.delete_outline),
                onPressed: () => remove(item),
              ),
            );
          },
        );
      },
    ),
  );
}
