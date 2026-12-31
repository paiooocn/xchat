import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/workspace/agent_overview_model.dart';
import '../../models/agent_workspace.dart';
import '../../state/agent_conversation.dart';
import 'agent_records.dart';

/// A read-only monitor. Pushing a route leaves all conversation controllers
/// running and avoids consuming the overview's unread report counts.
Future<void> showAgentOverview(BuildContext context, AgentConversation agent) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => AgentOverviewPage(agent: agent)),
    );

enum _Filter { all, active, waiting, completed, issues, history, unread }

extension on _Filter {
  String get label => switch (this) {
    _Filter.all => '全部',
    _Filter.active => '执行中',
    _Filter.waiting => '等待 / 暂停',
    _Filter.completed => '已完成',
    _Filter.issues => '异常 / 终止',
    _Filter.history => '历史 / 归档',
    _Filter.unread => '有未读',
  };
}

String _taskStatus(WorkStatus? status) => switch (status) {
  WorkStatus.queued => '排队中',
  WorkStatus.running => '执行中',
  WorkStatus.waitingApproval => '等待审批',
  WorkStatus.waitingInput => '等待输入',
  WorkStatus.waitingResource => '等待资源',
  WorkStatus.paused => '已暂停',
  WorkStatus.interrupted => '执行中断',
  WorkStatus.completed => '已完成',
  WorkStatus.failed => '执行失败',
  WorkStatus.cancelled => '已取消',
  null => '',
};

bool _waiting(WorkStatus? status) => const {
  WorkStatus.queued,
  WorkStatus.waitingApproval,
  WorkStatus.waitingInput,
  WorkStatus.waitingResource,
  WorkStatus.paused,
}.contains(status);

bool _issue(WorkStatus? status) => const {
  WorkStatus.interrupted,
  WorkStatus.failed,
  WorkStatus.cancelled,
}.contains(status);

String _role(AgentOverviewNode node) => switch (node.role) {
  AgentRole.global => '统筹会话',
  AgentRole.work => '工作会话',
  AgentRole.child => '子会话',
  null => switch (node.kind) {
    AgentOverviewKind.coordinator => '智能体统筹',
    AgentOverviewKind.project => '工作项目',
    AgentOverviewKind.task => '工作任务',
    AgentOverviewKind.orphan => '孤立记录',
    AgentOverviewKind.session => '会话记录',
  },
};

String _short(String? id) =>
    id == null || id.isEmpty ? '—' : id.substring(0, id.length.clamp(0, 8));

String _time(DateTime? value) {
  if (value == null) return '—';
  final d = value.toLocal();
  String pad(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${pad(d.month)}-${pad(d.day)} ${pad(d.hour)}:${pad(d.minute)}:${pad(d.second)}';
}

class AgentOverviewPage extends StatefulWidget {
  const AgentOverviewPage({super.key, required this.agent});
  final AgentConversation agent;
  @override
  State<AgentOverviewPage> createState() => _AgentOverviewPageState();
}

class _AgentOverviewPageState extends State<AgentOverviewPage> {
  final _search = TextEditingController();
  final _treeScroll = ScrollController();
  final _metadata = <String, AgentOverviewSessionMetadata>{};
  final _readAt = <String, DateTime>{};
  final _pendingMetadata = <String>{};
  final _detailVersion = ValueNotifier<int>(0);
  final _expansion = <String, bool>{};
  final _filteredExpansion = <String, bool>{};
  AgentOverviewModel? _snapshot;
  _Filter _filter = _Filter.all;
  String? _selection;
  Set<String> _lastLive = {};
  Set<String> _activeBranches = {};
  Timer? _tick;
  Timer? _debounce;
  bool _reading = false;
  bool _closed = false;

  AgentConversation get _agent => widget.agent;
  String get _query => _search.text.trim().toLowerCase();
  bool get _filtered => _query.isNotEmpty || _filter != _Filter.all;

  @override
  void initState() {
    super.initState();
    _agent.addListener(_scheduleRefresh);
    _agent.app.approvalCenter.addListener(_scheduleRefresh);
    _snapshot = _buildSnapshot();
    _activeBranches = _activePath(_snapshot);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
    // Controllers and persisted phase records update independently; a small
    // periodic fallback observes disk metadata even during quiet tool calls.
    _tick = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  @override
  void dispose() {
    _closed = true;
    _tick?.cancel();
    _debounce?.cancel();
    _agent.removeListener(_scheduleRefresh);
    _agent.app.approvalCenter.removeListener(_scheduleRefresh);
    _pendingMetadata.clear();
    _detailVersion.dispose();
    _search.dispose();
    _treeScroll.dispose();
    super.dispose();
  }

  Set<String> _liveIds() => {
    ...?_agent.manager?.liveSessionIds,
    if (_agent.controller?.isRunning == true &&
        _agent.controller?.session?.id != null)
      _agent.controller!.session!.id,
  };

  AgentOverviewModel? _buildSnapshot() {
    final store = _agent.store;
    if (store == null) return null;
    final manager = _agent.manager;
    return AgentOverviewModel.build(
      store,
      liveSessionIds: _liveIds(),
      coordinatorBusy: _agent.busy,
      taskStatuses: {
        for (final t in store.tasks)
          t.id: manager?.visibleStatus(t) ?? t.status,
      },
      blockers: {
        for (final t in store.tasks)
          t.id: ?manager?.resourceWaitLabel(t),
      },
    );
  }

  void _scheduleRefresh() {
    if (_closed || _debounce?.isActive == true) return;
    _debounce = Timer(const Duration(milliseconds: 120), _refresh);
  }

  void _refresh({bool force = false}) {
    if (!mounted || _closed) return;
    final next = _buildSnapshot();
    final live = _liveIds();
    final becameHistorical = _lastLive.difference(live);
    _lastLive = live;
    final ids = <String>{
      ...live,
      ...becameHistorical,
      for (final n in next?.nodes ?? const <AgentOverviewNode>[])
        ?n.sessionId,
    };
    final now = DateTime.now();
    _metadata.removeWhere((id, _) => !ids.contains(id));
    _readAt.removeWhere((id, _) => !ids.contains(id));
    _pendingMetadata.removeWhere((id) => !ids.contains(id));
    for (final id in ids) {
      final last = _readAt[id];
      if (force ||
          last == null ||
          becameHistorical.contains(id) ||
          live.contains(id) &&
              now.difference(last) > const Duration(seconds: 1)) {
        _pendingMetadata.add(id);
      }
    }
    setState(() {
      _snapshot = next;
      _activeBranches = _activePath(next);
      // Do not reset expansion, selection, search, or scroll when data updates.
      if (_selection != null && next?.byKey(_selection!) == null) {
        _selection = null;
      }
    });
    _detailVersion.value++;
    unawaited(_drainMetadata());
  }

  Future<void> _drainMetadata() async {
    if (_reading || _closed || _agent.store == null) return;
    _reading = true;
    var done = 0;
    try {
      while (!_closed && _pendingMetadata.isNotEmpty) {
        final id = _pendingMetadata.first;
        _pendingMetadata.remove(id);
        // Stamp before awaiting so a notification in-flight cannot enqueue it
        // repeatedly, then refresh actual live records on the next interval.
        _readAt[id] = DateTime.now();
        try {
          final meta = await AgentOverviewModel.readSessionMetadata(
            _agent.store!,
            id,
          );
          if (_closed) break;
          _metadata[id] = meta;
        } catch (_) {
          // The tree still contains the link; do not expose an error path or
          // trigger a busy-loop on damaged historical XML.
        }
        if (mounted && (++done % 4 == 0 || _pendingMetadata.isEmpty)) {
          setState(() {});
          _detailVersion.value++;
        }
      }
    } finally {
      _reading = false;
      if (mounted && !_closed) {
        setState(() {});
        _detailVersion.value++;
      }
    }
  }

  AgentOverviewSessionMetadata? _meta(AgentOverviewNode node) =>
      _metadata[node.sessionId];

  String _modelName(AgentOverviewNode node) {
    final meta = _meta(node);
    if (meta == null || !meta.readable || (meta.model ?? '').isEmpty) return '';
    // The configured display label is optional. Never expose service URLs or keys.
    final provider = (meta.providerId ?? '').isEmpty
        ? null
        : _agent.app.config.providerById(meta.providerId!);
    final label = provider?.name.trim() ?? '';
    return label.isEmpty ? meta.model! : '$label · ${meta.model}';
  }

  List<String> _capabilities(AgentOverviewNode node) =>
      {...node.capabilityIds, ...?_meta(node)?.capabilityIds}.toList();

  String _status(AgentOverviewNode node) {
    if (node.damaged || _meta(node)?.readable == false) return '记录不可读';
    if (node.orphaned) return '关联异常';
    if (node.kind == AgentOverviewKind.coordinator) {
      return _agent.busy ? '统筹处理中' : '统筹空闲';
    }
    if (node.status != null) return _taskStatus(node.status);
    if (node.live) return '运行中';
    if (node.archived || _meta(node)?.archived == true) return '已归档';
    if (node.unlinked) return '已解除关联';
    if (node.kind == AgentOverviewKind.session) {
      return node.current ? '当前会话 · 空闲' : '历史会话';
    }
    return '';
  }

  DateTime? _updated(AgentOverviewNode node) {
    DateTime? latest = node.updatedAt;
    final stack = [node];
    while (stack.isNotEmpty) {
      final n = stack.removeLast();
      final time = _meta(n)?.updatedAt;
      if (time != null && (latest == null || time.isAfter(latest))) {
        latest = time;
      }
      if (node.kind == AgentOverviewKind.task) stack.addAll(n.children);
    }
    return latest;
  }

  bool _matchesQuery(AgentOverviewNode node) {
    if (_query.isEmpty) return true;
    final text = [
      node.searchText,
      _role(node),
      _status(node),
      _modelName(node),
      ..._capabilities(node),
      _short(node.sessionId),
      node.blocker ?? '',
      node.issue ?? '',
    ].join(' ').toLowerCase();
    return _query.split(RegExp(r'\s+')).every(text.contains);
  }

  bool _matchesFilter(AgentOverviewNode node) => switch (_filter) {
    _Filter.all => true,
    _Filter.active => node.status == WorkStatus.running || node.live,
    _Filter.waiting => _waiting(node.status),
    _Filter.completed => node.status == WorkStatus.completed,
    _Filter.issues =>
      _issue(node.status) ||
          node.damaged ||
          node.orphaned ||
          _meta(node)?.readable == false ||
          node.issue != null,
    _Filter.history =>
      node.archived ||
          node.unlinked ||
          node.history ||
          _meta(node)?.archived == true,
    _Filter.unread => node.unread > 0,
  };

  // Reveal current sessions even behind historical continuation segments.
  Set<String> _activePath(AgentOverviewModel? model) {
    final parent = <String, String>{};
    final result = <String>{};
    for (final node in model?.nodes ?? const <AgentOverviewNode>[]) {
      for (final child in node.children) {
        parent[child.key] = node.key;
      }
    }
    for (final node in model?.nodes ?? const <AgentOverviewNode>[]) {
      if (!node.live &&
          (!node.current ||
              node.role != AgentRole.global &&
                  const {
                    WorkStatus.completed,
                    WorkStatus.failed,
                    WorkStatus.cancelled,
                  }.contains(node.status))) {
        continue;
      }
      String? key = node.key;
      while (key != null && result.add(key)) {
        key = parent[key];
      }
    }
    return result;
  }

  bool _defaultExpanded(AgentOverviewNode n) =>
      _activeBranches.contains(n.key) ||
      n.kind == AgentOverviewKind.coordinator ||
      n.kind == AgentOverviewKind.project && !n.archived ||
      n.kind == AgentOverviewKind.task &&
          n.status != WorkStatus.completed &&
          !_issue(n.status) ||
      n.kind == AgentOverviewKind.session && (n.current || n.live);

  bool _expanded(AgentOverviewNode n) => _filtered
      ? _filteredExpansion[n.key] ?? true
      : _expansion[n.key] ?? _defaultExpanded(n);

  void _toggle(AgentOverviewNode n) => setState(() {
    final target = _filtered ? _filteredExpansion : _expansion;
    target[n.key] = !_expanded(n);
  });

  void _expandAll(bool expand) => setState(() {
    final target = _filtered ? _filteredExpansion : _expansion;
    for (final node in _snapshot?.nodes ?? const <AgentOverviewNode>[]) {
      if (node.children.isNotEmpty) target[node.key] = expand;
    }
  });

  List<({AgentOverviewNode node, int depth})> _rows(AgentOverviewModel model) {
    final shown = <String>{};
    // Iterative postorder supports years of continuation history.
    final stack =
        <
          ({
            AgentOverviewNode node,
            bool text,
            bool filter,
            bool expanded,
            bool ownVisible,
          })
        >[
          for (final n in model.roots.reversed)
            (
              node: n,
              text: false,
              filter: false,
              expanded: false,
              ownVisible: false,
            ),
        ];
    while (stack.isNotEmpty) {
      final frame = stack.removeLast();
      final n = frame.node;
      if (frame.expanded) {
        if (frame.ownVisible ||
            n.children.any((child) => shown.contains(child.key))) {
          shown.add(n.key);
        }
        continue;
      }
      final text = frame.text || _matchesQuery(n);
      final ownFilter = _matchesFilter(n);
      final inheritedFilter =
          frame.filter ||
          ownFilter &&
              (n.kind == AgentOverviewKind.task ||
                  _filter == _Filter.history && n.archived);
      stack.add((
        node: n,
        text: text,
        filter: inheritedFilter,
        expanded: true,
        ownVisible: text && (frame.filter || ownFilter),
      ));
      for (final c in n.children.reversed) {
        stack.add((
          node: c,
          text: text,
          filter: inheritedFilter,
          expanded: false,
          ownVisible: false,
        ));
      }
    }
    final rows = <({AgentOverviewNode node, int depth})>[];
    final traversal = <({AgentOverviewNode node, int depth})>[
      for (final n in model.roots.reversed) (node: n, depth: 0),
    ];
    while (traversal.isNotEmpty) {
      final row = traversal.removeLast();
      final n = row.node;
      if (!shown.contains(n.key)) continue;
      rows.add(row);
      if (_expanded(n)) {
        for (final c in n.children.reversed) {
          traversal.add((node: c, depth: row.depth + 1));
        }
      }
    }
    return rows;
  }

  void _setFilter(_Filter f) {
    setState(() {
      _filter = f;
      _filteredExpansion.clear();
    });
    if (_treeScroll.hasClients) _treeScroll.jumpTo(0);
  }

  IconData _icon(AgentOverviewNode node) => switch (node.kind) {
    AgentOverviewKind.coordinator => Icons.hub_outlined,
    AgentOverviewKind.project => Icons.folder_outlined,
    AgentOverviewKind.task => Icons.assignment_outlined,
    AgentOverviewKind.orphan => Icons.warning_amber_rounded,
    AgentOverviewKind.session => switch (node.role) {
      AgentRole.global => Icons.forum_outlined,
      AgentRole.work => Icons.work_outline,
      AgentRole.child => Icons.account_tree_outlined,
      null => Icons.chat_bubble_outline,
    },
  };

  Color _statusColor(BuildContext context, AgentOverviewNode n) {
    final c = Theme.of(context).colorScheme;
    if (n.damaged ||
        n.orphaned ||
        _issue(n.status) ||
        _meta(n)?.readable == false) {
      return c.error;
    }
    if (_waiting(n.status) || n.issue != null) return c.tertiary;
    if (n.live || n.status == WorkStatus.running) return c.primary;
    if (n.status == WorkStatus.completed) return c.secondary;
    return c.onSurfaceVariant;
  }

  void _openRecord(AgentOverviewNode n) {
    final store = _agent.store;
    if (store == null) return;
    if (n.sessionId case final id?) {
      unawaited(showAgentSessionRecord(context, store, id));
    } else if (n.taskId case final task?) {
      unawaited(showAgentRecords(context, store, taskId: task));
    }
  }

  bool _canLocate(AgentOverviewNode n) {
    if (n.kind != AgentOverviewKind.task &&
        n.kind != AgentOverviewKind.project) {
      return false;
    }
    final store = _agent.store;
    final project = store?.projects
        .where((p) => p.id == n.projectId)
        .firstOrNull;
    if (project == null || !project.linked || project.needsReauthorization) {
      return false;
    }
    if (n.kind == AgentOverviewKind.project) return true;
    final task = store?.tasks.where((t) => t.id == n.taskId).firstOrNull;
    return task != null && task.fields['version'] == project.version;
  }

  void _locate(AgentOverviewNode n) {
    if (!_canLocate(n)) return;
    final store = _agent.store!;
    final project = store.projects.singleWhere((p) => p.id == n.projectId);
    final task = store.tasks.where((t) => t.id == n.taskId).firstOrNull;
    _agent.select(project, task);
    Navigator.of(context).pop();
  }

  void _choose(AgentOverviewNode n, bool wide) {
    setState(() => _selection = n.key);
    if (!wide) {
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (_) => SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * .68,
            child: ValueListenableBuilder<int>(
              valueListenable: _detailVersion,
              builder: (_, _, _) =>
                  _inspector(_snapshot?.byKey(n.key), mobile: true),
            ),
          ),
        ),
      );
    }
  }

  Widget _badge(String label, Color color) => DecoratedBox(
    decoration: BoxDecoration(
      color: color.withValues(alpha: .10),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );

  Widget _metric(String label, int number, IconData icon, _Filter filter) {
    final colors = Theme.of(context).colorScheme;
    final selected = _filter == filter;
    return InkWell(
      key: ValueKey('overview-metric-${filter.name}'),
      onTap: () => _setFilter(filter),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        constraints: const BoxConstraints(minWidth: 96),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: selected
              ? colors.primaryContainer
              : colors.surfaceContainerLow,
          border: Border.all(
            color: selected ? colors.primary : colors.outlineVariant,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: colors.primary),
            const SizedBox(height: 5),
            Text(
              '$number',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            Text(label, style: Theme.of(context).textTheme.labelMedium),
          ],
        ),
      ),
    );
  }

  Widget _summary(AgentOverviewModel model) {
    final tasks = model.nodes
        .where((n) => n.kind == AgentOverviewKind.task)
        .toList();
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _metric(
                '工作任务',
                model.taskCount,
                Icons.assignment_outlined,
                _Filter.all,
              ),
              _metric(
                '执行中',
                tasks.where((n) => n.status == WorkStatus.running).length,
                Icons.play_circle_outline,
                _Filter.active,
              ),
              _metric(
                '等待 / 暂停',
                tasks.where((n) => _waiting(n.status)).length,
                Icons.hourglass_bottom,
                _Filter.waiting,
              ),
              _metric(
                '已完成',
                tasks.where((n) => n.status == WorkStatus.completed).length,
                Icons.task_alt,
                _Filter.completed,
              ),
              _metric(
                '异常 / 终止',
                tasks
                    .where(
                      (n) =>
                          _issue(n.status) ||
                          n.issue != null ||
                          n.damaged ||
                          n.orphaned,
                    )
                    .length,
                Icons.error_outline,
                _Filter.issues,
              ),
              _metric(
                '未读报告',
                model.unread,
                Icons.mark_chat_unread_outlined,
                _Filter.unread,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              Text(
                '${model.sessionCount} 个会话 · ${model.pending} 条待处理要求',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Text(
                '${model.nodes.where((n) => n.kind == AgentOverviewKind.project).length} 个项目',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Text(
                _agent.busy ? '● 统筹处理中' : '○ 统筹空闲',
                style: TextStyle(
                  color: _agent.busy ? colors.primary : colors.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
              if (_pendingMetadata.isNotEmpty || _reading)
                Text(
                  '正在读取会话元信息 · ${_metadata.length}/${model.sessionCount}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _filters() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          key: const ValueKey('overview-search'),
          controller: _search,
          onChanged: (_) {
            setState(() => _filteredExpansion.clear());
            if (_treeScroll.hasClients) _treeScroll.jumpTo(0);
          },
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.search),
            hintText: '搜索项目、任务、会话、模型或能力',
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    tooltip: '清除搜索',
                    onPressed: () => setState(() {
                      _search.clear();
                      _filteredExpansion.clear();
                    }),
                    icon: const Icon(Icons.clear),
                  ),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final f in _Filter.values)
              ChoiceChip(
                key: ValueKey('overview-filter-${f.name}'),
                label: Text(f.label),
                selected: _filter == f,
                onSelected: (_) => _setFilter(f),
              ),
            IconButton(
              key: const ValueKey('overview-expand-all'),
              tooltip: '展开全部',
              icon: const Icon(Icons.unfold_more),
              onPressed: () => _expandAll(true),
            ),
            IconButton(
              key: const ValueKey('overview-collapse-all'),
              tooltip: '收起全部',
              icon: const Icon(Icons.unfold_less),
              onPressed: () => _expandAll(false),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _row(AgentOverviewNode n, int depth, bool wide) {
    final colors = Theme.of(context).colorScheme;
    final selected = _selection == n.key;
    final canExpand = n.children.isNotEmpty;
    final status = _status(n);
    final model = _modelName(n);
    final updated = _updated(n);
    final caps = _capabilities(n);
    final details = [
      if (n.phase case final p?) '阶段 · $p',
      if (model.isNotEmpty) model,
      if (updated != null &&
          (n.sessionId != null || n.kind == AgentOverviewKind.task))
        '更新 ${_time(updated)}',
      if (caps.isNotEmpty)
        '能力 ${caps.take(3).join('、')}${caps.length > 3 ? ' +${caps.length - 3}' : ''}',
      ?n.blocker,
      ?n.issue,
    ].join(' · ');
    return Padding(
      padding: EdgeInsets.only(
        left: 8 + depth.clamp(0, 7) * (wide ? 18.0 : 12.0),
        right: 8,
        top: 2,
        bottom: 2,
      ),
      child: Material(
        key: ValueKey('overview-node-${n.key}'),
        color: selected
            ? colors.primaryContainer.withValues(alpha: .5)
            : colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(
            color: selected
                ? colors.primary.withValues(alpha: .5)
                : colors.outlineVariant.withValues(alpha: .45),
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _choose(n, wide),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (canExpand)
                  IconButton(
                    key: ValueKey('overview-expand-${n.key}'),
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 34,
                    ),
                    padding: EdgeInsets.zero,
                    tooltip: _expanded(n) ? '收起 ${n.title}' : '展开 ${n.title}',
                    icon: Icon(
                      _expanded(n) ? Icons.expand_more : Icons.chevron_right,
                    ),
                    onPressed: () => _toggle(n),
                  )
                else
                  const SizedBox(width: 34),
                Padding(
                  padding: const EdgeInsets.only(top: 7, right: 7),
                  child: Icon(
                    _icon(n),
                    size: 20,
                    color: _statusColor(context, n),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        n.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Wrap(
                        spacing: 5,
                        runSpacing: 3,
                        children: [
                          if (status.isNotEmpty)
                            _badge(status, _statusColor(context, n)),
                          if (n.current) _badge('当前', colors.primary),
                          if (n.previousSessionId != null)
                            _badge('接续', colors.onSurfaceVariant),
                          if (n.archived && status != '已归档')
                            _badge('归档', colors.onSurfaceVariant),
                          if (n.unlinked && !n.archived && status != '已解除关联')
                            _badge('已解除关联', colors.onSurfaceVariant),
                          if (n.unread > 0 &&
                              n.kind != AgentOverviewKind.session)
                            _badge('${n.unread} 未读', colors.primary),
                          if (n.kind == AgentOverviewKind.task ||
                              n.kind == AgentOverviewKind.project)
                            Text(
                              '${n.sessionCount} 会话',
                              style: Theme.of(context).textTheme.labelSmall,
                            ),
                        ],
                      ),
                      if (details.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          details,
                          maxLines: wide ? 3 : 4,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
                if (n.sessionId != null)
                  IconButton(
                    key: ValueKey('overview-record-${n.sessionId}'),
                    visualDensity: VisualDensity.compact,
                    tooltip: '查看原会话执行记录',
                    icon: const Icon(Icons.article_outlined, size: 20),
                    onPressed: () => _openRecord(n),
                  )
                else if (_canLocate(n))
                  IconButton(
                    key: ValueKey('overview-locate-${n.taskId ?? n.projectId}'),
                    tooltip: n.kind == AgentOverviewKind.task ? '定位任务' : '定位项目',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.my_location, size: 20),
                    onPressed: () => _locate(n),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _inspector(AgentOverviewNode? node, {bool mobile = false}) {
    if (node == null) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('选择树上的项目、任务或会话查看详细信息。'),
        ),
      );
    }
    final n = node;
    final meta = _meta(n);
    final task = _agent.store?.tasks.where((t) => t.id == n.taskId).firstOrNull;
    final caps = _capabilities(n);
    final parent = _agent.store?.links
        .where((l) => l.id == n.sessionId)
        .firstOrNull
        ?.parent;
    final approvals = _agent.app.approvalCenter.pending
        .where(
          (p) => n.sessionId != null
              ? p.sessionId == n.sessionId
              : n.taskId != null && p.scope?.workTaskId == n.taskId,
        )
        .length;
    Widget field(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.labelMedium),
          SelectableText(value.isEmpty ? '—' : value),
        ],
      ),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      children: [
        Text(_role(n), style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 5),
        Text(
          n.title,
          style: Theme.of(
            context,
          ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            if (_status(n).isNotEmpty)
              _badge(_status(n), _statusColor(context, n)),
            if (n.current)
              _badge('当前会话', Theme.of(context).colorScheme.primary),
            if (n.live) _badge('有实时执行者', Theme.of(context).colorScheme.primary),
            if (n.archived)
              _badge('历史 / 归档', Theme.of(context).colorScheme.onSurfaceVariant),
          ],
        ),
        const Divider(height: 24),
        if (n.blocker case final label?) field('阻塞 / 等待', label),
        if (n.issue case final issue?) field('验证或异常提示', issue),
        if (n.phase case final phase?) field('当前阶段', phase),
        if (n.projectId != null) field('项目 ID', n.projectId!),
        if (n.taskId != null) field('任务 ID', n.taskId!),
        if (n.sessionId != null) field('会话 ID', n.sessionId!),
        if (n.coordinatorOriginSessionId != null)
          field('发起统筹会话', n.coordinatorOriginSessionId!),
        if (n.previousSessionId != null) field('接续自会话', n.previousSessionId!),
        if (parent != null) field('委派父会话', parent),
        field('建立时间', _time(n.createdAt)),
        field('最近更新', _time(_updated(n))),
        if (n.kind != AgentOverviewKind.session)
          field(
            '会话数 / 未读报告 / 待处理',
            '${n.sessionCount} / ${n.unread} / ${n.pending}',
          ),
        if (approvals > 0) field('待审批请求', '$approvals 项（请使用原审批入口）'),
        if (n.sessionId != null) ...[
          field(
            '模型',
            meta == null
                ? '读取元信息中'
                : meta.readable
                ? _modelName(n)
                : '记录不可读',
          ),
          if (meta != null && meta.readable) ...[
            if (meta.providerId != null) field('记录的服务 ID', meta.providerId!),
            field('消息数 / 工具调用数', '${meta.messageCount} / ${meta.toolCalls}'),
            field('最近上下文 Tokens', meta.contextTokens?.toString() ?? '未报告'),
            field(
              '累计输入 / 输出 / 缓存 Tokens',
              '${meta.inputTokens ?? '未知'} / ${meta.outputTokens ?? '未知'} / ${meta.cacheTokens ?? '未知'}',
            ),
          ],
        ],
        if (n.kind == AgentOverviewKind.task && task != null)
          field(
            '累计调用 / 模型请求',
            '${task.fields['usedCalls'] ?? 0} / ${task.fields['modelRequests'] ?? 0}',
          ),
        const SizedBox(height: 6),
        Text('已记录能力', style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 6),
        if (caps.isEmpty)
          const Text('尚无能力元信息')
        else
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              for (final cap in caps)
                Chip(label: Text(cap), visualDensity: VisualDensity.compact),
            ],
          ),
        const SizedBox(height: 18),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (n.sessionId != null || n.taskId != null)
              FilledButton.tonalIcon(
                onPressed: () {
                  if (mobile) Navigator.of(context).pop();
                  _openRecord(n);
                },
                icon: const Icon(Icons.article_outlined),
                label: Text(n.sessionId != null ? '查看原会话记录' : '查看任务执行记录'),
              ),
            if (_canLocate(n))
              OutlinedButton.icon(
                onPressed: () {
                  if (mobile) Navigator.of(context).pop();
                  _locate(n);
                },
                icon: const Icon(Icons.my_location),
                label: Text(n.kind == AgentOverviewKind.task ? '定位任务' : '定位项目'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          '只显示状态和元信息；执行正文、参数及能力回执请查看原记录。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final model = _snapshot;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      key: const ValueKey('agent-overview-page'),
      appBar: AppBar(
        title: const Text('智能体全貌'),
        actions: [
          IconButton(
            key: const ValueKey('overview-refresh'),
            tooltip: '刷新元信息',
            icon: const Icon(Icons.refresh),
            onPressed: () => _refresh(force: true),
          ),
        ],
      ),
      body: model == null
          ? const Center(child: Text('智能体尚未就绪'))
          : LayoutBuilder(
              builder: (context, limits) {
                final wide = limits.maxWidth >= 1050;
                final rows = _rows(model);
                final tree = CustomScrollView(
                  controller: _treeScroll,
                  slivers: [
                    SliverToBoxAdapter(child: _summary(model)),
                    SliverToBoxAdapter(child: _filters()),
                    if (model.taskCount == 0 && !_filtered)
                      const SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
                          child: Text('尚无工作任务；在智能体对话里派发任务后，会自动出现在这里。'),
                        ),
                      ),
                    if (rows.isEmpty)
                      const SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: Text('没有匹配的会话或任务')),
                        ),
                      )
                    else
                      SliverList.builder(
                        itemCount: rows.length,
                        itemBuilder: (_, i) =>
                            _row(rows[i].node, rows[i].depth, wide),
                      ),
                    const SliverToBoxAdapter(child: SizedBox(height: 18)),
                  ],
                );
                final list = Scrollbar(controller: _treeScroll, child: tree);
                if (!wide) return SafeArea(child: list);
                return SafeArea(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 7, child: list),
                      VerticalDivider(width: 1, color: colors.outlineVariant),
                      Expanded(
                        flex: 4,
                        child: ColoredBox(
                          color: colors.surfaceContainerLow,
                          child: _inspector(
                            _selection == null
                                ? null
                                : model.byKey(_selection!),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}
