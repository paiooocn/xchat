import '../../data/agent_store.dart';
import '../../models/agent_workspace.dart';
import 'planning.dart';
import 'workspace_builtins.dart';

/// Read-only overview view. Never project raw records, paths, message/result
/// bodies, prompts, memory, credentials, approval arguments or tool outputs.
enum AgentOverviewKind { coordinator, project, task, session, orphan }

class AgentOverviewNode {
  AgentOverviewNode({
    required this.key,
    required this.kind,
    required this.title,
    required List<AgentOverviewNode> children,
    this.projectId,
    this.taskId,
    this.sessionId,
    this.role,
    this.previousSessionId,
    this.status,
    this.phase,
    this.current = false,
    this.live = false,
    this.archived = false,
    this.unlinked = false,
    this.damaged = false,
    this.orphaned = false,
    this.blocker,
    this.issue,
    this.coordinatorOriginSessionId,
    this.createdAt,
    this.updatedAt,
    List<String> capabilityIds = const [],
    int ownUnread = 0,
    int ownPending = 0,
    this.history = false,
  }) : children = List.unmodifiable(children),
       capabilityIds = List.unmodifiable(capabilityIds),
       unread = ownUnread + children.fold(0, (v, n) => v + n.unread),
       pending = ownPending + children.fold(0, (v, n) => v + n.pending),
       sessionCount =
           (kind == AgentOverviewKind.session ? 1 : 0) +
           children.fold(0, (v, n) => v + n.sessionCount);

  final String key, title;
  final AgentOverviewKind kind;
  final String? projectId,
      taskId,
      sessionId,
      previousSessionId,
      phase,
      blocker,
      issue,
      coordinatorOriginSessionId;
  final AgentRole? role;
  final WorkStatus? status;
  final bool current, live, archived, unlinked, damaged, orphaned, history;
  final int unread, pending, sessionCount;
  final DateTime? createdAt, updatedAt;
  final List<String> capabilityIds;
  final List<AgentOverviewNode> children;

  bool get blocked =>
      damaged ||
      blocker != null ||
      [
        WorkStatus.waitingApproval,
        WorkStatus.waitingInput,
        WorkStatus.waitingResource,
        WorkStatus.paused,
        WorkStatus.interrupted,
      ].contains(status);

  static String statusLabel(WorkStatus s) => switch (s) {
    WorkStatus.queued => '排队',
    WorkStatus.running => '运行中',
    WorkStatus.waitingApproval => '等待审批',
    WorkStatus.waitingInput => '等待输入',
    WorkStatus.waitingResource => '等待资源',
    WorkStatus.paused => '已暂停',
    WorkStatus.interrupted => '已中断',
    WorkStatus.completed => '已完成',
    WorkStatus.failed => '失败',
    WorkStatus.cancelled => '已取消',
  };

  String get subtitle => [
    if (status != null) statusLabel(status!),
    if (current) '当前会话',
    if (live) '已挂载运行控制器',
    if (history) '历史记录',
    if (archived) '已归档' else if (unlinked) '已解除关联',
    if (damaged) '记录不可读',
    if (orphaned) '关联异常',
    if (phase != null && phase!.isNotEmpty) phase!,
    if (blocker != null && blocker!.isNotEmpty) blocker!,
    if (issue != null && issue!.isNotEmpty) issue!,
    if (unread > 0) '$unread 条未读汇报',
    if (pending > 0) '$pending 条待处理',
  ].join(' · ');

  /// Only the node's own metadata. Parent/descendant matches are a UI concern.
  String get searchText => [
    key,
    title,
    subtitle,
    ?projectId,
    ?taskId,
    ?sessionId,
    ?previousSessionId,
    ?coordinatorOriginSessionId,
    ?role?.name,
    ?status?.name,
    ...capabilityIds,
  ].join(' ').toLowerCase();
}

/// Thin on-demand snapshot, suitable for a details panel or tree-row cache.
/// A missing record is deliberately distinguished from a readable empty one.
class AgentOverviewSessionMetadata {
  AgentOverviewSessionMetadata({
    required this.readable,
    this.providerId,
    this.model,
    this.messageCount = 0,
    this.toolCalls = 0,
    this.contextTokens,
    this.updatedAt,
    this.archived = false,
    this.inputTokens,
    this.outputTokens,
    this.cacheTokens,
    List<String> capabilityIds = const [],
  }) : capabilityIds = List.unmodifiable(capabilityIds);
  final bool readable, archived;
  final String? providerId, model;
  final int messageCount, toolCalls;
  final int? contextTokens, inputTokens, outputTokens, cacheTokens;
  final DateTime? updatedAt;
  final List<String> capabilityIds;
}

class AgentOverviewModel {
  AgentOverviewModel._(this.roots, this._index);
  final List<AgentOverviewNode> roots;
  final Map<String, AgentOverviewNode> _index;
  Iterable<AgentOverviewNode> get nodes => _index.values;
  AgentOverviewNode? byKey(String key) => _index[key];
  int get sessionCount => roots.fold(0, (n, e) => n + e.sessionCount);
  int get taskCount =>
      nodes.where((e) => e.kind == AgentOverviewKind.task).length;
  int get unread => roots.fold(0, (n, e) => n + e.unread);
  int get pending => roots.fold(0, (n, e) => n + e.pending);
  int get activeTasks => nodes
      .where(
        (e) =>
            e.kind == AgentOverviewKind.task &&
            e.status != null &&
            ![
              WorkStatus.completed,
              WorkStatus.failed,
              WorkStatus.cancelled,
            ].contains(e.status),
      )
      .length;
  int get blockedTasks =>
      nodes.where((e) => e.kind == AgentOverviewKind.task && e.blocked).length;

  static AgentOverviewModel build(
    AgentStore store, {
    Set<String> liveSessionIds = const {},
    Map<String, WorkStatus> taskStatuses = const {},
    Map<String, String> blockers = const {},
    bool coordinatorBusy = false,
  }) => fromRecords(
    globalId: store.global,
    projects: store.projects,
    tasks: store.tasks,
    links: store.links,
    timeline: store.timeline,
    seenReportSeq: store.seenReportSeq,
    damagedSessionIds: store.damagedSessions,
    liveSessionIds: liveSessionIds,
    taskStatuses: taskStatuses,
    blockers: blockers,
    coordinatorBusy: coordinatorBusy,
  );

  /// Pure projection for testing recovery cases. No data-root access.
  static AgentOverviewModel fromRecords({
    required String globalId,
    required Iterable<WorkProject> projects,
    required Iterable<WorkTask> tasks,
    required Iterable<AgentSessionLink> links,
    Iterable<AgentJson> timeline = const [],
    int seenReportSeq = 0,
    Set<String> damagedSessionIds = const {},
    Set<String> liveSessionIds = const {},
    Map<String, WorkStatus> taskStatuses = const {},
    Map<String, String> blockers = const {},
    bool coordinatorBusy = false,
  }) {
    final projectRows = {for (final p in projects) p.id: p};
    final taskRows = {for (final t in tasks) t.id: t};
    final linkRows = {for (final l in links) l.id: l};
    final unread = <String, int>{}, pending = <String, int>{};
    final requestOrigins = <String, String>{};
    var globalPending = 0;
    for (final e in timeline) {
      final id = e['workTaskId'];
      final source = e['coordinatorId'];
      if (e['author'] == 'user' &&
          e['id'] is String &&
          source is String &&
          linkRows[source]?.role == AgentRole.global) {
        requestOrigins[e['id'] as String] = source;
      }
      if (e['author'] == 'user' &&
          ['pending', 'running'].contains(e['delivery']) &&
          e['taskDelivery'] != 'pending') {
        globalPending++;
      }
      if (id is! String || !taskRows.containsKey(id)) continue;
      if (e['author'] == 'system' &&
          e['seq'] is int &&
          (e['seq'] as int) > seenReportSeq) {
        unread.update(id, (n) => n + 1, ifAbsent: () => 1);
      }
      if (e['author'] == 'user' && e['taskDelivery'] == 'pending') {
        pending.update(id, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    DateTime? date(AgentRecord record) =>
        DateTime.tryParse(record.fields['createdAt'] as String? ?? '');
    List<String> ids(Object? values) => values is List
        ? values
              .whereType<String>()
              .where(_capabilityId.hasMatch)
              .toSet()
              .toList()
        : const [];
    WorkStatus statusFor(WorkTask t) => taskStatuses[t.id] ?? t.status;
    String? origin(WorkTask? t) => requestOrigins[t?.fields['requestId']];
    DateTime? updated(AgentRecord r) =>
        DateTime.tryParse(r.fields['updatedAt'] as String? ?? '');
    String? blockerFor(WorkTask t) {
      if (blockers[t.id] != null) return blockers[t.id];
      final reason = <String>[];
      final dep = t.fields['dependsOn'];
      if (dep is String && taskRows[dep]?.status != WorkStatus.completed) {
        final short = dep.length > 8 ? dep.substring(0, 8) : dep;
        final status = taskRows[dep]?.status;
        reason.add(
          '前置任务 $short${status == null ? '（记录缺失）' : ' · ${AgentOverviewNode.statusLabel(status)}'}',
        );
      }
      if (t.fields['waitReason'] == 'directory') reason.add('等待项目目录可用或重新授权');
      if (t.needsEffectReview) reason.add('需先核对未知外部效果');
      return reason.isEmpty ? null : reason.join('；');
    }

    // The run's structured capability history is the source of truth. Never
    // parse free-form result/error or tool bodies for diagnosis.
    String? issueFor(WorkTask t) {
      if (t.status == WorkStatus.completed ||
          t.status == WorkStatus.cancelled) {
        return null;
      }
      final terminalIssue =
          t.status == WorkStatus.failed || t.status == WorkStatus.interrupted;
      final run = t.fields['runId'];
      final phases = (t.fields['phases'] as List? ?? const [])
          .whereType<Map>()
          .where(
            (p) => run != null && p['runId'] == run && p['selection'] is Map,
          );
      if (phases.isEmpty) {
        return terminalIssue ? '未保存结构化失败原因，请打开执行记录核对' : null;
      }
      final selected = <String>{},
          verified = <String>{},
          missing = <String>{},
          operations = <String>{},
          missingOps = <String>{};
      for (final phase in phases) {
        final selection = phase['selection'] as Map;
        selected.addAll(ids(phase['capabilities']));
        verified.addAll(ids(phase['verifiedCapabilities']));
        final req = selection['missingRequired'];
        if (req is Map) {
          for (final values in req.values) {
            missing.addAll(ids(values));
          }
        }
        operations.addAll(ids(selection['needs']));
        missingOps.addAll(ids(selection['missingOperations']));
      }
      missing.removeAll(selected);
      final unresolved = operations
          .where(
            (id) =>
                !(Planning.operations[id] ?? const []).any(verified.contains),
          )
          .toSet();
      missingOps.removeWhere(
        (id) => (Planning.operations[id] ?? const []).any(selected.contains),
      );
      final uncovered = selected
          .intersection(WorkspaceBuiltins.network)
          .difference(verified);
      final problem = <String>[
        if (missing.isNotEmpty) '缺少必需工具：${missing.join('、')}',
        if (missingOps.isNotEmpty) '缺少操作能力：${missingOps.join('、')}',
        if (terminalIssue && unresolved.isNotEmpty)
          '未取得动作成功回执：${unresolved.join('、')}',
        if (terminalIssue &&
            (unresolved.contains('discover_sources') ||
                unresolved.contains('read_source') ||
                missing.intersection(WorkspaceBuiltins.network).isNotEmpty ||
                uncovered.isNotEmpty &&
                    verified.intersection(WorkspaceBuiltins.network).isEmpty))
          '缺少必要联网检索/读取证据'
        else if (terminalIssue && uncovered.isNotEmpty)
          '已选联网能力尚无相应成功回执：${uncovered.join('、')}',
      ];
      return problem.isEmpty
          ? (terminalIssue ? '未保存结构化失败原因，请打开执行记录核对' : null)
          : problem.join('；');
    }

    String pkey(String id) => 'project:$id';
    String tkey(String id) => 'task:$id';
    String skey(String id) => 'session:$id';

    final rows = <String, _NodeRow>{};
    final rootKeys = <String>['coordinator'];
    rows['coordinator'] = _NodeRow(
      key: 'coordinator',
      kind: AgentOverviewKind.coordinator,
      title: '统筹会话',
      status: coordinatorBusy ? WorkStatus.running : null,
      live: coordinatorBusy,
      ownPending: globalPending,
    );
    rows['orphan'] = _NodeRow(
      key: 'orphan',
      kind: AgentOverviewKind.orphan,
      title: '孤立记录',
      orphaned: true,
    );

    bool archived(WorkProject? p) => p?.fields['archivedAt'] != null;
    for (final p in projectRows.values) {
      final k = pkey(p.id);
      rootKeys.add(k);
      rows[k] = _NodeRow(
        key: k,
        kind: AgentOverviewKind.project,
        title: p.name,
        projectId: p.id,
        archived: archived(p),
        unlinked: !p.linked,
        blocker: p.needsReauthorization ? '需要重新授权目录' : null,
        createdAt: date(p),
      );
    }
    for (final t in taskRows.values) {
      final project = projectRows[t.projectId], k = tkey(t.id);
      rows[k] = _NodeRow(
        key: k,
        kind: AgentOverviewKind.task,
        title: t.goal,
        projectId: t.projectId,
        taskId: t.id,
        previousSessionId: null,
        status: statusFor(t),
        phase: t.fields['phase'] as String?,
        capabilityIds: ids(t.fields['capabilities']),
        ownUnread: unread[t.id] ?? 0,
        ownPending: pending[t.id] ?? 0,
        archived: archived(project),
        unlinked: project?.linked == false,
        damaged: damagedSessionIds.contains(t.sessionId),
        orphaned: project == null,
        blocker: blockerFor(t),
        issue: issueFor(t),
        coordinatorOriginSessionId: origin(t),
        updatedAt: updated(t),
        createdAt: date(t),
        parentKey: project == null ? 'orphan' : pkey(project.id),
      );
    }

    // Each session appears once. A continuation belongs to its verified
    // predecessor; a child belongs only to its recorded parent work segment.
    for (final link in linkRows.values) {
      final key = skey(link.id), task = taskRows[link.taskId];
      final project = projectRows[task?.projectId];
      final isGlobal = link.role == AgentRole.global;
      final current = isGlobal
          ? link.id == globalId
          : link.role == AgentRole.work && task?.sessionId == link.id;
      final live =
          liveSessionIds.contains(link.id) ||
          (isGlobal && current && coordinatorBusy);
      String owner = 'orphan';
      var orphaned = false;
      if (isGlobal && link.taskId == null && link.parent == null) {
        owner = 'coordinator';
      } else if (link.role == AgentRole.work &&
          task != null &&
          link.parent == null) {
        owner = tkey(task.id);
      } else if (link.role == AgentRole.child && task != null) {
        final parent = linkRows[link.parent];
        if (parent != null &&
            parent.role == AgentRole.work &&
            parent.taskId == task.id) {
          owner = skey(parent.id);
        }
      }
      if (owner == 'orphan') orphaned = true;
      var parentKey = owner;
      final previous = linkRows[link.previous];
      if (link.previous != null) {
        final valid =
            owner != 'orphan' &&
            previous != null &&
            previous.id != link.id &&
            previous.role == link.role &&
            previous.taskId == link.taskId &&
            previous.parent == link.parent;
        if (valid) {
          parentKey = skey(previous.id);
        } else {
          orphaned = true;
        }
      }
      final phaseRows = (task?.fields['phases'] as List? ?? const [])
          .whereType<Map>()
          .where((p) => p['sessionId'] == link.id);
      final lastPhase = phaseRows.lastOrNull;
      final phase = lastPhase?['phase'] as String?;
      final historicalIds = ids(lastPhase?['capabilities']);
      final chosenIds = link.role == AgentRole.work && current
          ? ids(task?.fields['capabilities'])
          : historicalIds;
      final day = link.fields['day'];
      final baseTitle = switch (link.role) {
        AgentRole.global => '统筹会话',
        AgentRole.work => '工作会话段',
        AgentRole.child => '子会话',
      };
      rows[key] = _NodeRow(
        key: key,
        kind: AgentOverviewKind.session,
        title: [
          baseTitle,
          if (link.previous != null) '接续',
          if (isGlobal && day is String && _day.hasMatch(day)) day,
          link.id.length > 8 ? link.id.substring(0, 8) : link.id,
        ].join(' · '),
        projectId: task?.projectId,
        taskId: task?.id,
        sessionId: link.id,
        role: link.role,
        previousSessionId: link.previous,
        status: (current || live)
            ? (task == null
                  ? (coordinatorBusy ? WorkStatus.running : null)
                  : statusFor(task))
            : null,
        phase: link.role == AgentRole.work && current
            ? task?.fields['phase'] as String?
            : phase,
        capabilityIds: chosenIds,
        current: current,
        live: live,
        history: !current && !live,
        archived: archived(project),
        unlinked: project?.linked == false,
        damaged: damagedSessionIds.contains(link.id),
        orphaned: orphaned,
        blocker: task != null && (current || live) ? blockerFor(task) : null,
        issue: task != null && current ? issueFor(task) : null,
        coordinatorOriginSessionId: origin(task),
        createdAt: date(link),
        parentKey: parentKey,
        fallbackOwner: owner,
      );
    }
    void missing(String id, AgentRole role, String owner, {WorkTask? task}) {
      if (linkRows.containsKey(id)) return;
      final k = skey(id);
      rows[k] = _NodeRow(
        key: k,
        kind: AgentOverviewKind.session,
        title: '当前会话记录缺失',
        sessionId: id,
        role: role,
        taskId: task?.id,
        projectId: task?.projectId,
        current: true,
        damaged: true,
        orphaned: true,
        parentKey: owner,
        status: task == null ? null : statusFor(task),
      );
    }

    missing(globalId, AgentRole.global, 'coordinator');
    for (final t in taskRows.values) {
      missing(t.sessionId, AgentRole.work, tkey(t.id), task: t);
    }

    // A damaged continuation can contain a cycle. Break only offending edges
    // and keep the physical records visible under their natural owners.
    final done = <String>{};
    for (final key in rows.keys) {
      if (done.contains(key)) continue;
      final chain = <String>[];
      final seen = <String, int>{};
      String? next = key;
      while (next != null && !done.contains(next)) {
        final item = rows[next];
        if (item == null) break;
        final index = seen[next];
        if (index != null) {
          for (final member in chain.skip(index)) {
            final row = rows[member]!;
            row.parentKey = row.fallbackOwner ?? 'orphan';
            row.orphaned = true;
          }
          break;
        }
        seen[next] = chain.length;
        chain.add(next);
        next = item.parentKey;
      }
      done.addAll(chain);
    }
    final childKeys = <String, List<String>>{};
    for (final row in rows.values) {
      if (row.parentKey != null) {
        (childKeys[row.parentKey!] ??= []).add(row.key);
      }
    }
    // Keep old segments chronological, even if persisted array order changed.
    int order(String a, String b) {
      final time = rows[a]!.createdAt, other = rows[b]!.createdAt;
      final cmp = (time ?? DateTime.fromMillisecondsSinceEpoch(0)).compareTo(
        other ?? DateTime.fromMillisecondsSinceEpoch(0),
      );
      return cmp != 0 ? cmp : a.compareTo(b);
    }

    for (final keys in childKeys.values) {
      keys.sort(order);
    }
    if ((childKeys['orphan'] ?? const []).isNotEmpty) rootKeys.add('orphan');

    final index = <String, AgentOverviewNode>{};
    // Iterative postorder avoids recursive stack overflow on long
    // work/coordinator continuation histories.
    final stack = <({String key, bool expanded})>[
      for (final k in rootKeys.reversed) (key: k, expanded: false),
    ];
    while (stack.isNotEmpty) {
      final item = stack.removeLast();
      if (!item.expanded) {
        stack.add((key: item.key, expanded: true));
        for (final child
            in (childKeys[item.key] ?? const <String>[]).reversed) {
          stack.add((key: child, expanded: false));
        }
      } else {
        index[item.key] = rows[item.key]!.freeze([
          for (final child in childKeys[item.key] ?? const <String>[])
            index[child]!,
        ]);
      }
    }
    return AgentOverviewModel._(
      List.unmodifiable(rootKeys.map((k) => index[k]!)),
      Map.unmodifiable(index),
    );
  }

  static final _capabilityId = RegExp(r'^[a-zA-Z0-9_][a-zA-Z0-9_.:/-]{0,255}$');
  static final _day = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// Never modify read markers, session/view state, current focus or storage.
  /// Bad/hidden/symlink records are reported generically without paths/errors.
  static Future<AgentOverviewSessionMetadata> readSessionMetadata(
    AgentStore store,
    String sessionId,
  ) async {
    try {
      final s = await store.readForOverview(sessionId);
      String? label(String value) => value.isEmpty ? null : value;
      return AgentOverviewSessionMetadata(
        readable: true,
        providerId: label(s.provider),
        model: label(s.model),
        messageCount: s.messageCount,
        toolCalls: s.toolCalls,
        contextTokens: s.contextTokens,
        updatedAt: s.updatedAt,
        archived: s.archived,
        inputTokens: s.inputTokens,
        outputTokens: s.outputTokens,
        cacheTokens: s.cacheTokens,
        capabilityIds: [
          ...s.tools.where(_capabilityId.hasMatch),
          ...s.skills
              .map((name) => 'skill:$name')
              .where(_capabilityId.hasMatch),
        ],
      );
    } catch (_) {
      return AgentOverviewSessionMetadata(readable: false);
    }
  }
}

class _NodeRow {
  _NodeRow({
    required this.key,
    required this.kind,
    required this.title,
    this.projectId,
    this.taskId,
    this.sessionId,
    this.role,
    this.previousSessionId,
    this.status,
    this.phase,
    this.blocker,
    this.issue,
    this.coordinatorOriginSessionId,
    this.updatedAt,
    this.current = false,
    this.live = false,
    this.archived = false,
    this.unlinked = false,
    this.damaged = false,
    this.orphaned = false,
    this.history = false,
    this.createdAt,
    this.capabilityIds = const [],
    this.ownUnread = 0,
    this.ownPending = 0,
    this.parentKey,
    this.fallbackOwner,
  });
  final String key, title;
  final AgentOverviewKind kind;
  final String? projectId,
      taskId,
      sessionId,
      previousSessionId,
      phase,
      blocker,
      fallbackOwner,
      issue,
      coordinatorOriginSessionId;
  final AgentRole? role;
  final WorkStatus? status;
  final bool current, live, archived, unlinked, damaged, history;
  bool orphaned;
  final int ownUnread, ownPending;
  final DateTime? createdAt, updatedAt;
  final List<String> capabilityIds;
  String? parentKey;
  AgentOverviewNode freeze(List<AgentOverviewNode> children) =>
      AgentOverviewNode(
        key: key,
        kind: kind,
        title: title,
        children: children,
        projectId: projectId,
        taskId: taskId,
        sessionId: sessionId,
        role: role,
        previousSessionId: previousSessionId,
        status: status,
        phase: phase,
        blocker: blocker,
        issue: issue,
        coordinatorOriginSessionId: coordinatorOriginSessionId,
        updatedAt: updatedAt,
        current: current,
        live: live,
        archived: archived,
        unlinked: unlinked,
        damaged: damaged,
        orphaned: orphaned,
        history: history,
        createdAt: createdAt,
        capabilityIds: capabilityIds,
        ownUnread: ownUnread,
        ownPending: ownPending,
      );
}
