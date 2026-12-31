import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/agent/workspace/agent_overview_model.dart';
import 'package:xchat/core/app_paths.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/agent_workspace.dart';
import 'package:xchat/models/session_message.dart';

WorkProject project(String id, {bool archived = false}) => WorkProject({
  'id': id,
  'name': '项目 $id',
  'linked': !archived,
  'version': 1,
  'root': '/private/project/path',
  'canonical': '/private/project/path',
  'memory': 'HIDDEN_MEMORY',
  if (archived) 'archivedAt': '2026-12-31T02:11:00Z',
});
WorkTask task(
  String id,
  String pid,
  String current, {
  String status = 'completed',
  Map<String, dynamic> extra = const {},
}) => WorkTask({
  'id': id,
  'projectId': pid,
  'goal': '任务 $id',
  'sessionId': current,
  'constraints': 'HIDDEN_CONSTRAINT',
  'root': '/private/project/path',
  'status': status,
  'result': 'HIDDEN_RESULT',
  'runId': 'run',
  'requestId': 'request-$id',
  'updatedAt': '2026-12-31T02:11:00Z',
  ...extra,
});
AgentSessionLink link(
  String id,
  AgentRole role, {
  String? taskId,
  String? parent,
  String? previous,
  int n = 0,
}) => AgentSessionLink({
  'id': id,
  'role': role.name,
  'workTaskId': taskId,
  'parent': parent,
  'previous': previous,
  'createdAt': DateTime.utc(2026, 12, 31, 0, n).toIso8601String(),
  'handoff': 'HIDDEN_HANDOFF',
});
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'coordinator/work continuations and child records remain under verified parent, count once',
    () {
      final m = AgentOverviewModel.fromRecords(
        globalId: 'g2',
        projects: [project('p'), project('archived', archived: true)],
        tasks: [
          task('a', 'p', 'w2', status: 'running'),
          task('b', 'archived', 'wb'),
        ],
        links: [
          link('g2', AgentRole.global, previous: 'g1', n: 3),
          link('g1', AgentRole.global),
          link('w2', AgentRole.work, taskId: 'a', previous: 'w1', n: 4),
          link('w1', AgentRole.work, taskId: 'a'),
          link('child-old', AgentRole.child, taskId: 'a', parent: 'w1', n: 1),
          link(
            'child-next',
            AgentRole.child,
            taskId: 'a',
            parent: 'w1',
            previous: 'child-old',
            n: 2,
          ),
          link('child-new', AgentRole.child, taskId: 'a', parent: 'w2', n: 5),
          link('wb', AgentRole.work, taskId: 'b'),
        ],
        timeline: [
          {
            'id': 'request-a',
            'author': 'user',
            'workTaskId': 'a',
            'coordinatorId': 'g1',
            'delivery': 'done',
            'text': 'HIDDEN_INPUT',
          },
          {
            'author': 'system',
            'workTaskId': 'a',
            'seq': 1,
            'text': 'HIDDEN_REPORT',
          },
          {
            'author': 'system',
            'workTaskId': 'a',
            'seq': 2,
            'text': 'HIDDEN_REPORT',
          },
          {
            'author': 'user',
            'workTaskId': 'a',
            'delivery': 'pending',
            'taskDelivery': 'pending',
            'text': 'HIDDEN_PENDING',
          },
        ],
        seenReportSeq: 1,
        liveSessionIds: {'w2', 'child-new'},
        taskStatuses: {'a': WorkStatus.waitingResource},
        blockers: {'a': '等待共享资源'},
        damagedSessionIds: {'child-old'},
      );
      final g = m.byKey('session:g1')!,
          t = m.byKey('task:a')!,
          w1 = m.byKey('session:w1')!,
          w2 = m.byKey('session:w2')!;
      expect(g.children.single.sessionId, 'g2');
      expect(g.children.single.current, isTrue);
      expect(w1.children.map((e) => e.sessionId), ['child-old', 'w2']);
      expect(w1.children.first.children.single.sessionId, 'child-next');
      expect(w2.children.single.sessionId, 'child-new');
      expect(w2.status, WorkStatus.waitingResource);
      expect(w2.live, isTrue);
      expect(w1.children.first.damaged, isTrue);
      expect(t.blocker, '等待共享资源');
      expect(t.unread, 1);
      expect(t.pending, 1);
      expect(t.coordinatorOriginSessionId, 'g1');
      expect(m.unread, 1);
      expect(m.pending, 1);
      expect(m.byKey('task:b')!.archived, isTrue);
      expect(m.sessionCount, 8);
      expect(m.nodes.map((e) => e.key).toSet(), hasLength(m.nodes.length));
      expect(
        m.nodes.map((e) => e.searchText).join(' '),
        isNot(contains('hidden_')),
      );
      expect(
        m.nodes.map((e) => e.searchText).join(' '),
        isNot(contains('/private/')),
      );
    },
  );
  test(
    'orphaned records and continuation cycles remain visible without guessed parent',
    () {
      final m = AgentOverviewModel.fromRecords(
        globalId: 'g',
        projects: [project('p')],
        tasks: [
          task('a', 'p', 'w1'),
          task('b', 'missing-project', 'missing-work'),
        ],
        links: [
          link('w1', AgentRole.work, taskId: 'a', previous: 'w2'),
          link('w2', AgentRole.work, taskId: 'a', previous: 'w1'),
          link(
            'badChild',
            AgentRole.child,
            taskId: 'a',
            parent: 'missing-parent',
          ),
          link('unknown', AgentRole.work, taskId: 'missing-task'),
        ],
      );
      expect(m.byKey('session:g')!.damaged, isTrue);
      expect(m.byKey('session:missing-work')!.damaged, isTrue);
      expect(m.byKey('session:w1')!.orphaned, isTrue);
      expect(m.byKey('session:w2')!.orphaned, isTrue);
      expect(m.byKey('task:a')!.children.map((e) => e.sessionId).toSet(), {
        'w1',
        'w2',
      });
      expect(m.byKey('orphan')!.children.map((e) => e.key).toSet(), {
        'task:b',
        'session:badChild',
        'session:unknown',
      });
      expect(m.sessionCount, 6);
    },
  );
  test(
    'failure explanation uses actual latest run receipts and no free-form result',
    () {
      final t = task(
        'a',
        'p',
        'w',
        status: 'failed',
        extra: {
          'dependsOn': 'b',
          'waitReason': 'directory',
          'phases': [
            {
              'runId': 'earlier',
              'selection': {
                'missingRequired': {
                  'skill:s': ['old_tool'],
                },
              },
              'capabilities': [],
            },
            {
              'runId': 'run',
              'sessionId': 'w',
              'selection': {
                'needs': ['discover_sources', 'read_source'],
                'missingRequired': {
                  'skill:deep-research': ['webview_fetch'],
                },
                'missingOperations': ['read_source'],
              },
              'capabilities': ['web_search'],
              'verifiedCapabilities': [],
            },
          ],
        },
      );
      final m = AgentOverviewModel.fromRecords(
        globalId: 'g',
        projects: [project('p')],
        tasks: [
          t,
          task('b', 'p', 'wb', status: 'failed'),
        ],
        links: [
          link('g', AgentRole.global),
          link('w', AgentRole.work, taskId: 'a'),
          link('wb', AgentRole.work, taskId: 'b'),
        ],
      );
      final n = m.byKey('task:a')!;
      expect(n.issue, contains('缺少必要联网检索/读取证据'));
      expect(n.issue, contains('webview_fetch'));
      expect(n.issue, isNot(contains('old_tool')));
      expect(n.issue, isNot(contains('HIDDEN_RESULT')));
      expect(n.blocker, contains('前置任务 b'));
      expect(n.blocker, contains('等待项目目录'));
      expect(m.byKey('task:b')!.issue, contains('打开执行记录'));
      final active = AgentOverviewModel.fromRecords(
        globalId: 'g',
        projects: [project('p')],
        tasks: [
          WorkTask({...t.fields, 'status': 'running'}),
        ],
        links: [
          link('g', AgentRole.global),
          link('w', AgentRole.work, taskId: 'a'),
        ],
      ).byKey('task:a')!;
      expect(active.issue, contains('缺少必需工具：webview_fetch'));
      // An ongoing run is not falsely declared a failed search merely
      // because its tools have not returned evidence yet.
      expect(active.issue, isNot(contains('未取得动作成功回执')));
    },
  );
  test(
    'on-demand metadata does not change storage/read markers and hides unreadable record',
    () async {
      SharedPreferences.setMockInitialValues({});
      final dir = await Directory.systemTemp.createTemp('xchat-overview-test');
      addTearDown(() => dir.delete(recursive: true));
      final paths = await AppPaths.init(overrideRoot: dir.path);
      final db = await AgentStore.open(paths);
      final session = await db.read(db.global);
      session.model = 'm1';
      session.provider = 'p1';
      session.toolCalls = 2;
      session.contextTokens = 42;
      session.tools.add('web_search');
      session.skills.add('deep-research');
      session.messages.add(
        SessionMessage(role: MessageRole.user, content: 'private body'),
      );
      await db.write(session);
      final before = await File(db.statePath).readAsString();
      final meta = await AgentOverviewModel.readSessionMetadata(db, db.global);
      expect(meta.readable, isTrue);
      expect(meta.messageCount, 1);
      expect(meta.model, 'm1');
      expect(meta.providerId, 'p1');
      expect(meta.toolCalls, 2);
      expect(meta.contextTokens, 42);
      expect(meta.capabilityIds, ['web_search', 'skill:deep-research']);
      expect(await File(db.statePath).readAsString(), before);
      expect(
        (await AgentOverviewModel.readSessionMetadata(db, 'unknown')).readable,
        isFalse,
      );
      final path = '${db.directory}/${db.id}/sessions/${db.global}.xml';
      final old = await File(path).rename('$path.original');
      await Link(path).create(old.path);
      expect(
        (await AgentOverviewModel.readSessionMetadata(db, db.global)).readable,
        isFalse,
      );
      expect(await File(db.statePath).readAsString(), before);
    },
  );
}
