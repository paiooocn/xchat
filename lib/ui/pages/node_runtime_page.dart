import 'package:flutter/material.dart';

import '../../core/node_runtime.dart';

class NodeRuntimePage extends StatefulWidget {
  const NodeRuntimePage({super.key});
  @override
  State<NodeRuntimePage> createState() => _NodeRuntimePageState();
}

class _NodeRuntimePageState extends State<NodeRuntimePage> {
  String status = '检测中…';
  bool busy = true;
  bool official = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    setState(() {
      busy = true;
      error = null;
      status = '检测中…';
    });
    try {
      final runtime = NodeRuntime.active;
      if (runtime != null) {
        status = await runtime.verify();
      } else {
        try {
          final version = await NodeRuntime.probe('node', ['--version']);
          status = '已检测到系统 Node.js $version';
        } catch (_) {
          status = '未检测到可用的系统 Node.js';
        }
      }
    } catch (e) {
      status = 'XChat 的 Node.js 不可用';
      error = e.toString();
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _install() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await NodeRuntime.managed.install((message) {
        if (mounted) setState(() => status = message);
      }, officialOnly: official);
      if (mounted) await _check();
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          status = '安装失败，请重试';
          error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final installed = NodeRuntime.active != null;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Node.js 工具'),
          actions: [
            IconButton(
              onPressed: busy ? null : _check,
              tooltip: '重新检测',
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Text(status, style: Theme.of(context).textTheme.titleMedium),
                  if (busy)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: LinearProgressIndicator(),
                    ),
                  if (error != null)
                    SelectableText(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  const SizedBox(height: 20),
                  const Text(
                    'XChat 专用 Node.js ${NodeRuntime.version}（含 npm 和 npx）',
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '安装后，XChat 新启动的命令行和本地 MCP 服务会优先使用此版本。已有服务请重新连接。不会修改系统 PATH 或个人 npm 配置。',
                  ),
                  const SizedBox(height: 16),
                  const SelectableText('npm 国内镜像\n${NodeRuntime.registry}'),
                  const SizedBox(height: 16),
                  SelectableText('安装位置\n${NodeRuntime.managed.root}'),
                  if (!installed) ...[
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('仅从 Node.js 官网下载'),
                      subtitle: const Text('默认优先使用国内镜像，失败后自动切换官网。'),
                      value: official,
                      onChanged: busy
                          ? null
                          : (v) => setState(() => official = v),
                    ),
                    FilledButton.icon(
                      onPressed: busy ? null : _install,
                      icon: const Icon(Icons.download),
                      label: const Text('安装 Node.js 并配置 npm 镜像'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
