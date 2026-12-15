/// 会话内的扩展可见性：
/// * [SessionExtensionsPill] —— 输入栏下部的「扩展应用」选择按钮：点开可**复选**本会话
///   要激活的扩展应用（写入 `session.tools`，唯一的会话级裁剪依据）；
/// * [SessionExtensionsNotice] —— 缺密钥 / 平台不支持时的「去配置」失败卡。
///
/// 激活的是**扩展**（= 它当前勾选启用的那些工具）；要按单个工具挑，用会话
/// 「更多操作 → 扩展应用工具」。
library;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../agent/mcp/extension_hub.dart';
import '../../models/extension_app.dart';
import '../../models/session.dart';
import '../../state/app_state.dart';
import '../pages/extensions_page.dart';
import '../theme/app_fonts.dart';
import 'input_area.dart';

/// 一条：扩展 + 工具 + 模型侧工具名。
typedef SessionExtensionEntry = ({ExtensionApp app, ExtensionToolState tool, String model});

/// 本会话选进了 `<tools>` 的扩展工具（含扩展 + 工具本身）。
List<SessionExtensionEntry> sessionExtensionTools(
  ExtensionHub hub,
  Session session,
) {
  final out = <SessionExtensionEntry>[];
  for (final app in hub.apps) {
    for (final tool in app.tools) {
      final model = app.modelToolName(tool.name);
      if (session.tools.contains(model)) {
        out.add((app: app, tool: tool, model: model));
      }
    }
  }
  return out;
}

/// 该扩展在本会话里激活了几个工具 / 一共几个可用工具。
({int selected, int offered}) sessionExtensionCounts(
  ExtensionApp app,
  Session session,
) {
  final offered = app.offeredModelToolNames;
  final selected = offered.where(session.tools.contains).length;
  return (selected: selected, offered: offered.length);
}

/// 输入栏下部的「扩展应用」按钮：点开复选本会话要激活的扩展。
class SessionExtensionsPill extends StatelessWidget {
  const SessionExtensionsPill({super.key, required this.session});

  final Session session;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final hub = state.extensionHub;
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        final enabled = hub.apps.where((app) => app.enabled).toList();
        if (enabled.isEmpty) return const SizedBox.shrink();
        final active = enabled
            .where((app) => sessionExtensionCounts(app, session).selected > 0)
            .length;
        return Tooltip(
          message: '选择本会话要激活的扩展应用（可复选；写入会话的工具名单）',
          child: InkWell(
            key: const Key('session-extensions-pill'),
            borderRadius: BorderRadius.circular(10),
            onTap: () => showSessionExtensionsPanel(context, state, session),
            child: ToolbarPill(
              icon: Icons.extension_outlined,
              label: active > 0 ? '扩展应用 $active' : '扩展应用',
              active: active > 0,
            ),
          ),
        );
      },
    );
  }
}

/// 「扩展应用」按钮点开的弹层：所有已启用的扩展，逐个复选激活（可再临时停用）。
Future<void> showSessionExtensionsPanel(
  BuildContext context,
  AppState state,
  Session session,
) async {
  await showDialog<void>(
    context: context,
    builder: (_) => _SessionExtensionsPanel(state: state, session: session),
  );
}

class _SessionExtensionsPanel extends StatefulWidget {
  const _SessionExtensionsPanel({required this.state, required this.session});

  final AppState state;
  final Session session;

  @override
  State<_SessionExtensionsPanel> createState() => _SessionExtensionsPanelState();
}

class _SessionExtensionsPanelState extends State<_SessionExtensionsPanel> {
  /// 落盘串行化：连续快速勾选几个扩展时**不能丢**（以前用一个 `_saving` 布尔挡，
  /// 前一次写盘还没回来时第二次点击会被直接忽略）。
  Future<void> _persistChain = Future<void>.value();

  AppState get state => widget.state;
  Session get session => widget.session;

  /// 勾选 = 把该扩展当前启用的工具全部写进 `session.tools`；取消 = 全部移除。
  /// （`<tools>` 仍是唯一裁剪依据，不新增字段。）
  Future<void> _toggleApp(ExtensionApp app, bool enable) async {
    final offered = app.offeredModelToolNames;
    setState(() {
      if (enable) {
        session.tools = <String>[
          ...session.tools,
          for (final model in offered)
            if (!session.tools.contains(model)) model,
        ];
      } else {
        final drop = offered.toSet();
        session.tools = session.tools.where((name) => !drop.contains(name)).toList();
      }
    });
    final next = _persistChain.then((_) => state.persistSession(session));
    _persistChain = next.catchError((_) {});
    try {
      await next;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('保存会话工具名单失败：$error')),
        );
      }
    }
  }

  void _toggleTempDisabled(ExtensionApp app, bool disable, List<String> offered) {
    for (final model in offered) {
      state.extensionHub.setSessionToolDisabled(session.id, model, disable);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final hub = state.extensionHub;
    return AlertDialog(
      key: const Key('session-extensions-panel'),
      title: const Text('扩展应用'),
      content: SizedBox(
        width: 600,
        child: ListenableBuilder(
          listenable: hub,
          builder: (context, _) {
            final apps = hub.apps.where((app) => app.enabled).toList();
            final activeCount = apps
                .where((app) => sessionExtensionCounts(app, session).selected > 0)
                .length;
            return SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '勾选后立即对本会话生效：把该扩展当前启用的工具加入会话工具名单（可复选）。'
                    '已激活 $activeCount 个扩展。'
                    '「临时停用」只在本次运行有效，不写配置也不写会话 XML。',
                    style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                  const SizedBox(height: 8),
                  if (apps.isEmpty)
                    const Text('还没有启用的扩展应用：先到「☰ 更多 → 扩展应用」里添加并启用。'),
                  for (final app in apps) _appRow(context, app),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.pop(context);
            Navigator.of(context, rootNavigator: true).push(
              MaterialPageRoute(builder: (_) => const ExtensionsPage()),
            );
          },
          child: const Text('管理扩展…'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('完成'),
        ),
      ],
    );
  }

  Widget _appRow(BuildContext context, ExtensionApp app) {
    final scheme = Theme.of(context).colorScheme;
    final hub = state.extensionHub;
    final offered = app.offeredModelToolNames;
    final counts = sessionExtensionCounts(app, session);
    final checked = counts.selected > 0;
    final status = hub.statusFor(app);
    final resolution = hub.resolve(app);
    final missing = resolution.missing;
    final tempDisabled = offered.isNotEmpty &&
        offered.every((model) => hub.isSessionToolDisabled(session.id, model));
    String? blockReason;
    if (app.kind == ExtensionKind.mcpRemote && app.url.trim().isEmpty) {
      blockReason = '未填写服务地址（URL）';
    } else if (app.kind == ExtensionKind.httpApi && !app.hasHttpEndpoint) {
      blockReason = '未声明任何接口';
    } else if (app.kind.needsSubprocess && !ExtensionHub.supportsSubprocess) {
      blockReason = '当前平台不支持本机进程（桌面端专用）';
    }
    final usable = hub.isUsable(app);

    // 注意：外层 Container 有背景色 ⇒ 内部不能用 CheckboxListTile / ListTile
    // （会触发「ink splashes may be invisible」断言，见 GOTCHAS §40）。
    return Container(
      key: Key('session-ext-app-${app.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(6, 8, 8, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Checkbox(
            key: Key('session-ext-enable-${app.id}'),
            value: checked,
            // 没有可用工具（没勾工具 / 缺密钥 / 平台不支持）时不给激活。
            onChanged: offered.isEmpty ? null : (value) => _toggleApp(app, value ?? false),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        app.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        '${app.kind.label} · ${status.label}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  offered.isEmpty
                      ? '该扩展还没有勾选工具：先到扩展页的工具表里勾选要启用的工具'
                      : '已激活 ${counts.selected}/${counts.offered} 个工具'
                            '${tempDisabled ? ' · 本次运行已临时停用' : ''}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: offered.isEmpty ? scheme.tertiary : scheme.onSurfaceVariant,
                  ),
                ),
                if (missing.isNotEmpty)
                  Text(
                    '缺环境变量：${missing.join(' / ')}（激活了也不会注入会话）',
                    style: TextStyle(fontSize: 11.5, color: scheme.error),
                  ),
                if (blockReason != null)
                  Text(
                    blockReason,
                    style: TextStyle(fontSize: 11.5, color: scheme.error),
                  ),
                if (!usable && offered.isNotEmpty && missing.isEmpty && blockReason == null)
                  Text(
                    '该扩展当前不可用',
                    style: TextStyle(fontSize: 11.5, color: scheme.error),
                  ),
                if (offered.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      children: [
                        for (final model in offered)
                          Text(
                            model,
                            style: TextStyle(
                              fontSize: 11,
                              fontFamily: AppFonts.mono,
                              fontFamilyFallback: AppFonts.monoFallback,
                              color: session.tools.contains(model)
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (!usable)
            TextButton(
              key: Key('session-ext-goto-config-${app.id}'),
              onPressed: () {
                Navigator.pop(context);
                Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute(
                    builder: (_) => ExtensionsPage(initialSelectedId: app.id),
                  ),
                );
              },
              child: const Text('去配置'),
            )
          else if (offered.isNotEmpty && checked)
            TextButton(
              key: Key('session-ext-temp-${app.id}'),
              onPressed: () => _toggleTempDisabled(app, !tempDisabled, offered),
              child: Text(tempDisabled ? '恢复' : '临时停用'),
            ),
        ],
      ),
    );
  }
}

/// 会话内「缺密钥 → 去配置」失败卡（只在本会话真的有相关工具时出现）。
class SessionExtensionsNotice extends StatelessWidget {
  const SessionExtensionsNotice({super.key, required this.session});

  final Session session;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = context.watch<AppState>();
    final hub = state.extensionHub;
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        final problems = <({ExtensionApp app, List<String> missing})>[];
        for (final app in hub.apps) {
          if (!app.enabled) continue;
          final hasTool = app.tools.any(
            (tool) => session.tools.contains(app.modelToolName(tool.name)),
          );
          if (!hasTool) continue;
          final resolution = hub.resolve(app);
          if (!resolution.isUsable) {
            problems.add((app: app, missing: resolution.missing));
            continue;
          }
          if (app.kind.needsSubprocess && !ExtensionHub.supportsSubprocess) {
            problems.add((app: app, missing: const <String>['当前平台不支持本机进程']));
            continue;
          }
          if (app.kind == ExtensionKind.mcpRemote && app.url.trim().isEmpty) {
            problems.add((app: app, missing: const <String>['未填写服务地址（URL）']));
            continue;
          }
          if (app.kind == ExtensionKind.httpApi && !app.hasHttpEndpoint) {
            problems.add((app: app, missing: const <String>['未声明任何接口']));
          }
        }
        if (problems.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Container(
            key: const Key('session-extensions-notice'),
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            decoration: BoxDecoration(
              color: scheme.errorContainer.withValues(alpha: 0.45),
              border: Border.all(color: scheme.outlineVariant),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Icon(Icons.warning_amber_rounded, size: 18, color: scheme.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final problem in problems)
                        Text(
                          '扩展「${problem.app.name}」缺少：${problem.missing.join(' / ')}'
                          '（相关工具暂不可调用）',
                          style: const TextStyle(fontSize: 12),
                        ),
                    ],
                  ),
                ),
                TextButton(
                  key: Key(
                    problems.length == 1
                        ? 'session-ext-goto-config-${problems.first.app.id}'
                        : 'session-ext-goto-config',
                  ),
                  onPressed: () {
                    Navigator.of(context, rootNavigator: true).push(
                      MaterialPageRoute(
                        builder: (_) => ExtensionsPage(
                          initialSelectedId: problems.first.app.id,
                        ),
                      ),
                    );
                  },
                  child: const Text('去配置'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
